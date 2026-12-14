import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:pdfium_dart/pdfium_dart.dart' as pdfium;
import 'package:pdfrx/pdfrx.dart' hide PdfPoint;

import '../models/annotation_model.dart';
import '../utils/page_range.dart';
import 'pdf_engine_service.dart';

typedef _OutlineFileWriteCallable = NativeCallable<
    Int Function(Pointer<pdfium.FPDF_FILEWRITE>, Pointer<Void>, UnsignedLong)>;

class PdfOutlineWriteResult {
  const PdfOutlineWriteResult({
    this.bytes,
    this.needsNormalize = false,
    this.error,
  });

  final Uint8List? bytes;
  final bool needsNormalize;
  final String? error;
}

class PdfOutlineService {
  PdfOutlineService._();

  // ---------------------------------------------------------------------------
  // 纯函数书签树不可变编辑工具（路径 List<int> 为逐层索引）
  // ---------------------------------------------------------------------------
  static List<PdfOutlineNode> cloneNodes(List<PdfOutlineNode> nodes) => [
    for (final n in nodes)
      PdfOutlineNode(
        title: n.title,
        dest: n.dest,
        children: cloneNodes(n.children),
      ),
  ];

  static PdfOutlineNode? nodeAtPath(List<PdfOutlineNode> nodes, List<int> path) {
    if (path.isEmpty) return null;
    var list = nodes;
    for (var i = 0; i < path.length; i++) {
      final idx = path[i];
      if (idx < 0 || idx >= list.length) return null;
      if (i == path.length - 1) return list[idx];
      list = list[idx].children;
    }
    return null;
  }

  static List<PdfOutlineNode> _updateListAt(
    List<PdfOutlineNode> nodes,
    List<int> parentPath,
    List<PdfOutlineNode> Function(List<PdfOutlineNode> list) fn,
  ) {
    if (parentPath.isEmpty) {
      return fn(List<PdfOutlineNode>.from(nodes));
    }
    final head = parentPath.first;
    if (head < 0 || head >= nodes.length) return nodes;
    final tail = parentPath.sublist(1);
    final updatedChild = _updateListAt(nodes[head].children, tail, fn);
    final out = List<PdfOutlineNode>.from(nodes);
    out[head] = PdfOutlineNode(
      title: out[head].title,
      dest: out[head].dest,
      children: updatedChild,
    );
    return out;
  }

  static List<PdfOutlineNode> addNode(
    List<PdfOutlineNode> nodes, {
    List<int> parentPath = const [],
    required String title,
    required int pageNumber,
  }) {
    final newNode = PdfOutlineNode(
      title: title.trim().isEmpty ? '第 $pageNumber 页' : title.trim(),
      dest: PdfDest(pageNumber, PdfDestCommand.xyz, const [0, 792, 0]),
      children: const [],
    );
    return _updateListAt(nodes, parentPath, (list) => [...list, newNode]);
  }

  static List<PdfOutlineNode> renameNode(
    List<PdfOutlineNode> nodes,
    List<int> path, {
    required String title,
    int? pageNumber,
  }) {
    if (path.isEmpty) return nodes;
    final parentPath = path.sublist(0, path.length - 1);
    final idx = path.last;
    return _updateListAt(nodes, parentPath, (list) {
      if (idx < 0 || idx >= list.length) return list;
      final cur = list[idx];
      final nextDest = pageNumber != null
          ? PdfDest(pageNumber, PdfDestCommand.xyz, const [0, 792, 0])
          : cur.dest;
      list[idx] = PdfOutlineNode(
        title: title.trim().isEmpty ? cur.title : title.trim(),
        dest: nextDest,
        children: cur.children,
      );
      return list;
    });
  }

  static List<PdfOutlineNode> deleteNode(
    List<PdfOutlineNode> nodes,
    List<int> path,
  ) {
    if (path.isEmpty) return nodes;
    final parentPath = path.sublist(0, path.length - 1);
    final idx = path.last;
    return _updateListAt(nodes, parentPath, (list) {
      if (idx < 0 || idx >= list.length) return list;
      list.removeAt(idx);
      return list;
    });
  }

  static List<PdfOutlineNode> moveSibling(
    List<PdfOutlineNode> nodes,
    List<int> path,
    int delta,
  ) {
    if (path.isEmpty) return nodes;
    final parentPath = path.sublist(0, path.length - 1);
    final idx = path.last;
    return _updateListAt(nodes, parentPath, (list) {
      final target = idx + delta;
      if (idx < 0 || idx >= list.length || target < 0 || target >= list.length) {
        return list;
      }
      final item = list.removeAt(idx);
      list.insert(target, item);
      return list;
    });
  }

  /// 将子节点提升为父节点之后的同级节点（向左反缩进）
  static List<PdfOutlineNode> promoteNode(
    List<PdfOutlineNode> nodes,
    List<int> path,
  ) {
    if (path.length < 2) return nodes;
    final item = nodeAtPath(nodes, path);
    if (item == null) return nodes;
    final parentPath = path.sublist(0, path.length - 1);
    final grandPath = parentPath.sublist(0, parentPath.length - 1);
    final parentIdx = parentPath.last;
    final removed = deleteNode(nodes, path);
    return _updateListAt(removed, grandPath, (list) {
      final insertIdx = (parentIdx + 1).clamp(0, list.length);
      list.insert(insertIdx, item);
      return list;
    });
  }

  /// 将节点降级为前一兄弟节点的最后一个子节点（向右缩进）
  static List<PdfOutlineNode> demoteNode(
    List<PdfOutlineNode> nodes,
    List<int> path,
  ) {
    if (path.isEmpty || path.last <= 0) return nodes;
    final item = nodeAtPath(nodes, path);
    if (item == null) return nodes;
    final prevSiblingPath = [...path.sublist(0, path.length - 1), path.last - 1];
    final removed = deleteNode(nodes, path);
    return _updateListAt(removed, prevSiblingPath, (list) => [...list, item]);
  }

  // ---------------------------------------------------------------------------
  // 侧车 / JSON 序列化支持（供加密 PDF 与 OFD 书签持久化）
  // ---------------------------------------------------------------------------
  static List<Map<String, dynamic>> outlinesToJson(List<PdfOutlineNode> nodes) => [
    for (final n in nodes)
      {
        'title': n.title,
        if (n.dest != null) ...{
          'pageNumber': n.dest!.pageNumber,
          'command': n.dest!.command.name,
          'params': n.dest!.params,
        },
        if (n.children.isNotEmpty) 'children': outlinesToJson(n.children),
      },
  ];

  static List<PdfOutlineNode> outlinesFromJson(Object? raw) {
    if (raw is! List) return const [];
    final out = <PdfOutlineNode>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final title = item['title'] as String? ?? '';
      final pageNum = (item['pageNumber'] as num?)?.toInt();
      final command = item['command'];
      final params = item['params'];
      final dest = command is String
          ? PdfDest(
              pageNum ?? 1,
              PdfDestCommand.parse(command),
              params is List
                  ? [for (final v in params) v is num ? v.toDouble() : null]
                  : null,
            )
          : PdfDest(pageNum ?? 1, PdfDestCommand.xyz, const [0, 792, 0]);
      out.add(
        PdfOutlineNode(
          title: title,
          dest: pageNum != null && pageNum >= 1 ? dest : null,
          children: outlinesFromJson(item['children']),
        ),
      );
    }
    return out;
  }

  // ---------------------------------------------------------------------------
  // PDF COS 增量更新写入 /Outlines（含 XRef Stream 自动规范化降级）
  // ---------------------------------------------------------------------------
  static Future<PdfOpSaveResult> writeOutlinesToPdf({
    required String sourcePath,
    required String targetPath,
    required List<PdfOutlineNode> outlines,
    String? password,
  }) async {
    return PdfrxEntryFunctions.instance.compute(
      (msg) => _writeOutlinesSync(msg),
      (
        sourcePath: sourcePath,
        targetPath: targetPath,
        outlines: outlinesToJson(outlines),
        password: password,
      ),
    );
  }

  static PdfOpSaveResult _writeOutlinesSync(
    ({
      String sourcePath,
      String targetPath,
      List<Map<String, dynamic>> outlines,
      String? password,
    }) msg,
  ) {
    final nodes = outlinesFromJson(msg.outlines);
    try {
      var srcBytes = File(msg.sourcePath).readAsBytesSync();
      var res = writeOutlinesToBytesSync(
        sourceBytes: srcBytes,
        outlines: nodes,
      );

      if (res.needsNormalize) {
        final normTmp = '${msg.targetPath}.norm.pdf';
        final fp = pdfium.getPdfium();
        final normOk = using((arena) {
          final doc = fp.FPDF_LoadDocument(
            msg.sourcePath.toNativeUtf8(allocator: arena).cast<Char>(),
            msg.password == null
                ? nullptr.cast<Char>()
                : msg.password!.toNativeUtf8(allocator: arena).cast<Char>(),
          );
          if (doc == nullptr) return false;
          try {
            return _saveRawDocWithPdfium(fp, doc, normTmp, arena);
          } finally {
            fp.FPDF_CloseDocument(doc);
          }
        });
        if (!normOk || !File(normTmp).existsSync()) {
          if (File(normTmp).existsSync()) {
            File(normTmp).deleteSync();
          }
          return const PdfOpSaveResult(
            ok: false,
            error: '无法将压缩交叉引用流规范化以写入书签',
          );
        }
        try {
          srcBytes = File(normTmp).readAsBytesSync();
        } finally {
          if (File(normTmp).existsSync()) {
            File(normTmp).deleteSync();
          }
        }
        res = writeOutlinesToBytesSync(
          sourceBytes: srcBytes,
          outlines: nodes,
        );
      }

      if (res.bytes == null) {
        return PdfOpSaveResult(
          ok: false,
          error: res.error ?? '写入 PDF 书签大纲失败',
        );
      }
      final tmpOut = '${msg.targetPath}.outlines.tmp';
      final staged = File(tmpOut);
      try {
        staged.writeAsBytesSync(res.bytes!, flush: true);
        staged.renameSync(msg.targetPath);
      } finally {
        if (staged.existsSync()) staged.deleteSync();
      }
      return const PdfOpSaveResult(ok: true);
    } catch (e) {
      return PdfOpSaveResult(ok: false, error: '写入大纲失败：$e');
    }
  }

  static bool _saveRawDocWithPdfium(
    pdfium.PDFium fp,
    pdfium.FPDF_DOCUMENT doc,
    String targetPath,
    Arena arena,
  ) {
    final raf = File(targetPath).openSync(mode: FileMode.writeOnly);
    var writeError = false;
    late final _OutlineFileWriteCallable writeCallable;
    writeCallable = _OutlineFileWriteCallable.isolateLocal(
      (Pointer<pdfium.FPDF_FILEWRITE> pThis, Pointer<Void> pData, int size) {
        if (writeError) return 0;
        try {
          if (size > 0 && pData != nullptr) {
            final view = pData.cast<Uint8>().asTypedList(size);
            raf.writeFromSync(view);
          }
          return 1;
        } catch (_) {
          writeError = true;
          return 0;
        }
      },
      exceptionalReturn: 0,
    );
    try {
      final fw = arena<pdfium.FPDF_FILEWRITE>();
      fw.ref.version = 1;
      fw.ref.WriteBlock = writeCallable.nativeFunction;
      final saved = fp.FPDF_SaveAsCopy(doc, fw, pdfium.FPDF_NO_INCREMENTAL);
      return saved != 0 && !writeError;
    } finally {
      raf.closeSync();
      writeCallable.close();
    }
  }

  /// 纯 Dart PDF COS 增量更新写入 `/Outlines` 书签对象树
  static PdfOutlineWriteResult writeOutlinesToBytesSync({
    required Uint8List sourceBytes,
    required List<PdfOutlineNode> outlines,
  }) {
    if (sourceBytes.length < 32) {
      return const PdfOutlineWriteResult(error: '无效 PDF 字节长度');
    }

    final text = latin1.decode(sourceBytes, allowInvalid: true);
    final tailStart = math.max(0, text.length - 4096);
    final tail = text.substring(tailStart);
    final sxMatch = RegExp(r'startxref\s+(\d+)\s+%%EOF').allMatches(tail).lastOrNull;
    if (sxMatch == null) {
      return const PdfOutlineWriteResult(needsNormalize: true);
    }
    final prevStartXref = int.tryParse(sxMatch.group(1)!);
    if (prevStartXref == null || prevStartXref >= text.length) {
      return const PdfOutlineWriteResult(needsNormalize: true);
    }

    // 解析从最新 xref 开始的交叉引用链与所有历史对象的偏移量
    final objOffsets = <int, int>{};
    int? prevSize;
    ({int objNum, int gen})? rootRef;
    String? infoRefRaw;
    String? idArrRaw;

    var cursorXref = prevStartXref;
    final visited = <int>{};
    while (cursorXref >= 0 && cursorXref < text.length && visited.add(cursorXref)) {
      final snippet = text.substring(
        cursorXref,
        math.min(text.length, cursorXref + 128),
      );
      if (!snippet.trimLeft().startsWith('xref')) {
        // PDF 1.5+ /Type /XRef 交叉引用流
        return const PdfOutlineWriteResult(needsNormalize: true);
      }

      final trailerKeyword = text.indexOf('trailer', cursorXref);
      if (trailerKeyword < 0) {
        return const PdfOutlineWriteResult(needsNormalize: true);
      }

      // 解析此 xref 段落内的对象偏移
      final xrefBody = text.substring(cursorXref + 4, trailerKeyword);
      _parseClassicXrefSection(xrefBody, objOffsets);

      final dictSpan = _extractDictSpan(text, trailerKeyword);
      if (dictSpan == null) {
        return const PdfOutlineWriteResult(needsNormalize: true);
      }
      final entries = _splitTopLevelDictEntries(dictSpan.inner);
      prevSize ??= int.tryParse((entries['/Size'] ?? '').trim());
      if (rootRef == null && entries.containsKey('/Root')) {
        rootRef = _parseIndirectRef(entries['/Root']!);
      }
      infoRefRaw ??= entries['/Info']?.trim();
      idArrRaw ??= entries['/ID']?.trim();

      final prevStr = entries['/Prev'];
      if (prevStr != null) {
        cursorXref = int.tryParse(prevStr.trim()) ?? -1;
      } else {
        break;
      }
    }

    if (prevSize == null || rootRef == null) {
      return const PdfOutlineWriteResult(needsNormalize: true);
    }

    final rootBody = _readIndirectDict(text, objOffsets, rootRef.objNum);
    if (rootBody == null) {
      return const PdfOutlineWriteResult(needsNormalize: true);
    }
    final rootEntries = _splitTopLevelDictEntries(rootBody);
    final pagesRefStr = rootEntries['/Pages'];
    final pagesRef = pagesRefStr == null ? null : _parseIndirectRef(pagesRefStr);
    if (pagesRef == null) {
      return const PdfOutlineWriteResult(needsNormalize: true);
    }

    final pageObjNums = <int>[];
    final pagesOk = _collectPageObjectIds(
      text,
      objOffsets,
      pagesRef.objNum,
      pageObjNums,
      <int>{},
    );
    if (!pagesOk) {
      return const PdfOutlineWriteResult(needsNormalize: true);
    }

    // 分配新对象编号：Catalog 重写自身编号；书签根与所有节点从 prevSize 开始编号
    var nextId = math.max(prevSize, rootRef.objNum + 1);
    final flat = <_FlatOutlineItem>[];
    int? outlinesRootId;

    if (outlines.isNotEmpty) {
      outlinesRootId = nextId++;
      int allocateTree(
        List<PdfOutlineNode> siblings,
        int parentId,
      ) {
        final myIds = <int>[for (var i = 0; i < siblings.length; i++) nextId++];
        var subtreeTotal = 0;
        for (var i = 0; i < siblings.length; i++) {
          final node = siblings[i];
          final objId = myIds[i];
          final childIdx = flat.length;
          flat.add(
            _FlatOutlineItem(
              objId: objId,
              parentId: parentId,
              prevId: i > 0 ? myIds[i - 1] : null,
              nextId: i + 1 < myIds.length ? myIds[i + 1] : null,
              node: node,
            ),
          );
          if (node.children.isNotEmpty) {
            final childFirstIdx = flat.length;
            final childDescCount = allocateTree(node.children, objId);
            final directChildIds = [
              for (var k = childFirstIdx; k < flat.length; k++)
                if (flat[k].parentId == objId) flat[k].objId,
            ];
            flat[childIdx].firstChildId = directChildIds.first;
            flat[childIdx].lastChildId = directChildIds.last;
            flat[childIdx].visibleCount = directChildIds.length + childDescCount;
            subtreeTotal += directChildIds.length + childDescCount;
          }
        }
        return subtreeTotal;
      }

      allocateTree(outlines, outlinesRootId);
    }

    // 更新 /Catalog 字典，保留其余所有键（/AcroForm /Metadata /Names 等）
    final nextCatalogEntries = Map<String, String>.from(rootEntries);
    if (outlinesRootId != null) {
      nextCatalogEntries['/Outlines'] = '$outlinesRootId 0 R';
      nextCatalogEntries['/PageMode'] = '/UseOutlines';
    } else {
      nextCatalogEntries.remove('/Outlines');
    }

    final out = BytesBuilder(copy: false);
    out.add(sourceBytes);
    if (sourceBytes.last != 0x0A) {
      out.addByte(0x0A);
    }

    final writtenOffsets = <int, ({int offset, int gen})>{};

    // 1. 写入更新后的 /Catalog
    writtenOffsets[rootRef.objNum] = (offset: out.length, gen: rootRef.gen);
    final catBuf = StringBuffer('${rootRef.objNum} ${rootRef.gen} obj\n<<\n');
    for (final e in nextCatalogEntries.entries) {
      catBuf.writeln('${e.key} ${e.value}');
    }
    catBuf.writeln('>>\nendobj');
    out.add(latin1.encode(catBuf.toString()));

    // 2. 写入 /Outlines 根与各个书签项对象
    if (outlinesRootId != null) {
      final topItems = flat.where((f) => f.parentId == outlinesRootId).toList();
      final totalVisible =
          topItems.length + topItems.fold<int>(0, (s, x) => s + x.visibleCount);
      writtenOffsets[outlinesRootId] = (offset: out.length, gen: 0);
      final rootOutBuf = StringBuffer('$outlinesRootId 0 obj\n<<\n');
      rootOutBuf.writeln('/Type /Outlines');
      rootOutBuf.writeln('/First ${topItems.first.objId} 0 R');
      rootOutBuf.writeln('/Last ${topItems.last.objId} 0 R');
      rootOutBuf.writeln('/Count $totalVisible');
      rootOutBuf.writeln('>>\nendobj');
      out.add(latin1.encode(rootOutBuf.toString()));

      for (final item in flat) {
        writtenOffsets[item.objId] = (offset: out.length, gen: 0);
        final itemBuf = StringBuffer('${item.objId} 0 obj\n<<\n');
        itemBuf.writeln('/Title ${_encodeUtf16BeHex(item.node.title)}');
        itemBuf.writeln('/Parent ${item.parentId} 0 R');
        if (item.prevId != null) itemBuf.writeln('/Prev ${item.prevId} 0 R');
        if (item.nextId != null) itemBuf.writeln('/Next ${item.nextId} 0 R');
        if (item.firstChildId != null && item.lastChildId != null) {
          itemBuf.writeln('/First ${item.firstChildId} 0 R');
          itemBuf.writeln('/Last ${item.lastChildId} 0 R');
          itemBuf.writeln('/Count ${item.visibleCount}');
        }
        final dest = item.node.dest;
        if (dest != null &&
            dest.pageNumber >= 1 &&
            dest.pageNumber <= pageObjNums.length) {
          final pObjId = pageObjNums[dest.pageNumber - 1];
          itemBuf.writeln('/Dest [$pObjId 0 R ${_formatDestCommand(dest)}]');
        }
        itemBuf.writeln('>>\nendobj');
        out.add(latin1.encode(itemBuf.toString()));
      }
    }

    // 3. 按 contiguous subsections 写出经典 xref 与 trailer
    final xrefOffset = out.length;
    final sortedIds = writtenOffsets.keys.toList()..sort();
    final xrefBuf = StringBuffer('xref\n');
    // Subsection 0 (required by some viewers) only if not already covering 0
    if (!sortedIds.contains(0)) {
      xrefBuf.write('0 1\n0000000000 65535 f \n');
    }
    var i = 0;
    while (i < sortedIds.length) {
      final start = sortedIds[i];
      var end = start;
      while (i + 1 < sortedIds.length && sortedIds[i + 1] == end + 1) {
        i++;
        end = sortedIds[i];
      }
      final count = end - start + 1;
      xrefBuf.writeln('$start $count');
      for (var id = start; id <= end; id++) {
        final info = writtenOffsets[id]!;
        final offStr = info.offset.toString().padLeft(10, '0');
        final genStr = info.gen.toString().padLeft(5, '0');
        xrefBuf.write('$offStr $genStr n \n');
      }
      i++;
    }

    final newSize = math.max(prevSize, nextId);
    xrefBuf.writeln('trailer');
    xrefBuf.writeln('<<');
    xrefBuf.writeln('/Size $newSize');
    xrefBuf.writeln('/Root ${rootRef.objNum} ${rootRef.gen} R');
    xrefBuf.writeln('/Prev $prevStartXref');
    if (infoRefRaw != null) xrefBuf.writeln('/Info $infoRefRaw');
    if (idArrRaw != null) xrefBuf.writeln('/ID $idArrRaw');
    xrefBuf.writeln('>>');
    xrefBuf.writeln('startxref');
    xrefBuf.writeln('$xrefOffset');
    xrefBuf.writeln('%%EOF');
    out.add(latin1.encode(xrefBuf.toString()));

    return PdfOutlineWriteResult(bytes: out.takeBytes());
  }

  static String _formatDestCommand(PdfDest dest) {
    final p = dest.params;
    return switch (dest.command) {
      PdfDestCommand.xyz when p != null && p.length >= 2 =>
        '/XYZ ${p[0]?.toStringAsFixed(2) ?? "null"} ${p[1]?.toStringAsFixed(2) ?? "null"} ${p.length >= 3 && p[2] != null ? p[2]!.toStringAsFixed(2) : "null"}',
      PdfDestCommand.fitH when p != null && p.isNotEmpty =>
        '/FitH ${p[0]?.toStringAsFixed(2) ?? "null"}',
      PdfDestCommand.fitV when p != null && p.isNotEmpty =>
        '/FitV ${p[0]?.toStringAsFixed(2) ?? "null"}',
        PdfDestCommand.fitR when p != null && p.length >= 4 =>
          '/FitR ${p.take(4).map((v) => v?.toStringAsFixed(2) ?? "0").join(" ")}',
        PdfDestCommand.fitB => '/FitB',
        PdfDestCommand.fitBH when p != null && p.isNotEmpty =>
          '/FitBH ${p[0]?.toStringAsFixed(2) ?? "null"}',
        PdfDestCommand.fitBV when p != null && p.isNotEmpty =>
          '/FitBV ${p[0]?.toStringAsFixed(2) ?? "null"}',
      _ => '/Fit',
    };
  }

  static String _encodeUtf16BeHex(String value) {
    final buf = StringBuffer('<FEFF');
    for (final unit in value.codeUnits) {
      buf.write(((unit >> 8) & 0xFF).toRadixString(16).padLeft(2, '0').toUpperCase());
      buf.write((unit & 0xFF).toRadixString(16).padLeft(2, '0').toUpperCase());
    }
    buf.write('>');
    return buf.toString();
  }

  static void _parseClassicXrefSection(
    String xrefBody,
    Map<int, int> outOffsets,
  ) {
    final lines = LineSplitter.split(xrefBody).map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
    var idx = 0;
    while (idx < lines.length) {
      final headerParts = lines[idx].split(RegExp(r'\s+'));
      if (headerParts.length != 2) {
        idx++;
        continue;
      }
      final startObj = int.tryParse(headerParts[0]);
      final count = int.tryParse(headerParts[1]);
      if (startObj == null || count == null) {
        idx++;
        continue;
      }
      idx++;
      for (var k = 0; k < count && idx < lines.length; k++, idx++) {
        final parts = lines[idx].split(RegExp(r'\s+'));
        if (parts.length >= 3 && parts[2] == 'n') {
          final off = int.tryParse(parts[0]);
          if (off != null && off > 0) {
            outOffsets.putIfAbsent(startObj + k, () => off);
          }
        }
      }
    }
  }

  static String? _readIndirectDict(
    String text,
    Map<int, int> objOffsets,
    int objNum,
  ) {
    final off = objOffsets[objNum];
    if (off == null || off < 0 || off >= text.length) return null;
    final headerMatch = RegExp(r'^\s*\d+\s+\d+\s+obj').firstMatch(
      text.substring(off, math.min(text.length, off + 64)),
    );
    if (headerMatch == null) return null;
    final dictSpan = _extractDictSpan(text, off + headerMatch.end);
    return dictSpan?.inner;
  }

  static bool _collectPageObjectIds(
    String text,
    Map<int, int> objOffsets,
    int objNum,
    List<int> outPages,
    Set<int> visited,
  ) {
    if (!visited.add(objNum)) return true;
    final dict = _readIndirectDict(text, objOffsets, objNum);
    if (dict == null) return false;
    final entries = _splitTopLevelDictEntries(dict);
    final kidsStr = entries['/Kids'];
    if (kidsStr != null) {
      for (final m in RegExp(r'(\d+)\s+\d+\s+R').allMatches(kidsStr)) {
        final childId = int.parse(m.group(1)!);
        if (!_collectPageObjectIds(text, objOffsets, childId, outPages, visited)) {
          return false;
        }
      }
      return true;
    }
    final type = (entries['/Type'] ?? '').trim();
    if (type == '/Page' || entries.containsKey('/Contents') || entries.containsKey('/MediaBox')) {
      outPages.add(objNum);
      return true;
    }
    return false;
  }

  static ({int objNum, int gen})? _parseIndirectRef(String raw) {
    final m = RegExp(r'(\d+)\s+(\d+)\s+R').firstMatch(raw);
    if (m == null) return null;
    return (objNum: int.parse(m.group(1)!), gen: int.parse(m.group(2)!));
  }

  static ({int start, int end, String inner})? _extractDictSpan(
    String text,
    int searchFrom,
  ) {
    final open = text.indexOf('<<', searchFrom);
    if (open < 0) return null;
    var depth = 0;
    var i = open;
    while (i < text.length) {
      final ch = text.codeUnitAt(i);
      if (ch == 0x28 /* '(' */) {
        i = _skipLiteralString(text, i);
        continue;
      }
      if (ch == 0x25 /* '%' */) {
        final nl = text.indexOf('\n', i);
        i = nl < 0 ? text.length : nl + 1;
        continue;
      }
      if (i + 1 < text.length && ch == 0x3C && text.codeUnitAt(i + 1) == 0x3C) {
        depth++;
        i += 2;
        continue;
      }
      if (i + 1 < text.length && ch == 0x3E && text.codeUnitAt(i + 1) == 0x3E) {
        depth--;
        i += 2;
        if (depth == 0) {
          return (start: open, end: i, inner: text.substring(open + 2, i - 2));
        }
        continue;
      }
      i++;
    }
    return null;
  }

  static int _skipLiteralString(String text, int startParen) {
    var depth = 0;
    var i = startParen;
    while (i < text.length) {
      final ch = text.codeUnitAt(i);
      if (ch == 0x5C /* '\\' */) {
        i += 2;
        continue;
      }
      if (ch == 0x28 /* '(' */) {
        depth++;
      } else if (ch == 0x29 /* ')' */) {
        depth--;
        if (depth == 0) return i + 1;
      }
      i++;
    }
    return text.length;
  }

  static Map<String, String> _splitTopLevelDictEntries(String inner) {
    final map = <String, String>{};
    var i = 0;
    void skipWsAndComments() {
      while (i < inner.length) {
        final c = inner.codeUnitAt(i);
        if (c == 0x25 /* '%' */) {
          final nl = inner.indexOf('\n', i);
          i = nl < 0 ? inner.length : nl + 1;
        } else if (c <= 0x20) {
          i++;
        } else {
          break;
        }
      }
    }

    String readTokenOrComposite() {
      skipWsAndComments();
      final start = i;
      if (i >= inner.length) return '';
      final ch = inner.codeUnitAt(i);
      if (ch == 0x2F /* '/' */) {
        i++;
        while (i < inner.length && !_isDelimiterOrWs(inner.codeUnitAt(i))) {
          i++;
        }
        return inner.substring(start, i);
      }
      if (ch == 0x28 /* '(' */) {
        i = _skipLiteralString(inner, i);
        return inner.substring(start, i);
      }
      if (ch == 0x5B /* '[' */) {
        var d = 0;
        while (i < inner.length) {
          final c = inner.codeUnitAt(i);
          if (c == 0x28) {
            i = _skipLiteralString(inner, i);
            continue;
          }
          if (c == 0x5B) d++;
          if (c == 0x5D) {
            d--;
            i++;
            if (d == 0) break;
            continue;
          }
          i++;
        }
        return inner.substring(start, i);
      }
      if (i + 1 < inner.length && ch == 0x3C && inner.codeUnitAt(i + 1) == 0x3C) {
        final span = _extractDictSpan(inner, i);
        if (span != null) {
          i = span.end;
          return inner.substring(start, i);
        }
      }
      if (ch == 0x3C /* '<' hex */) {
        final close = inner.indexOf('>', i + 1);
        i = close < 0 ? inner.length : close + 1;
        return inner.substring(start, i);
      }
      // 可能是普通 token，或 `N G R` 间接引用！
      while (i < inner.length && !_isDelimiterOrWs(inner.codeUnitAt(i))) {
        i++;
      }
      final saved = i;
      skipWsAndComments();
      final m = RegExp(r'^\d+\s+R\b').firstMatch(inner.substring(i));
      if (int.tryParse(inner.substring(start, saved)) != null && m != null) {
        i += m.end;
      } else {
        i = saved;
      }
      return inner.substring(start, i);
    }

    while (i < inner.length) {
      skipWsAndComments();
      if (i >= inner.length) break;
      if (inner.codeUnitAt(i) != 0x2F /* '/' */) {
        i++;
        continue;
      }
      final key = readTokenOrComposite();
      final val = readTokenOrComposite();
      if (key.isNotEmpty) {
        map[key] = val;
      }
    }
    return map;
  }

  static bool _isDelimiterOrWs(int c) =>
      c <= 0x20 ||
      c == 0x28 ||
      c == 0x29 ||
      c == 0x3C ||
      c == 0x3E ||
      c == 0x5B ||
      c == 0x5D ||
      c == 0x7B ||
      c == 0x7D ||
      c == 0x2F ||
      c == 0x25;

  // ---------------------------------------------------------------------------
  // 批注导出与搜索格式化工具
  // ---------------------------------------------------------------------------
  static String formatAnnotationsExport({
    required String documentName,
    required List<PdfAnnotationItem> annotations,
    required bool asMarkdown,
  }) {
    final sorted = [...annotations]
      ..sort((a, b) {
        final pCmp = a.page.compareTo(b.page);
        return pCmp != 0 ? pCmp : a.createdAt.compareTo(b.createdAt);
      });
    final now = DateTime.now();
    final nowStr =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')} '
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    final buf = StringBuffer();

    if (asMarkdown) {
      buf.writeln('# $documentName · 批注导出');
      buf.writeln();
      buf.writeln('> 导出时间：$nowStr · 共 ${sorted.length} 条批注');
      buf.writeln();
      int? lastPage;
      for (final ann in sorted) {
        if (lastPage != ann.page) {
          lastPage = ann.page;
          buf.writeln('## 第 ${ann.page + 1} 页');
          buf.writeln();
        }
        final detail = _describeAnnotationDetail(ann);
        buf.writeln(
          '- **[${ann.kind.label}]** $detail `(${ann.color.toUpperCase()})`',
        );
      }
    } else {
      buf.writeln('$documentName · 批注导出');
      buf.writeln('导出时间：$nowStr | 共 ${sorted.length} 条批注');
      buf.writeln('=' * 48);
      int? lastPage;
      for (final ann in sorted) {
        if (lastPage != ann.page) {
          lastPage = ann.page;
          buf.writeln('\n[第 ${ann.page + 1} 页]');
        }
        buf.writeln(
          '• [${ann.kind.label}] ${_describeAnnotationDetail(ann)} (${ann.color.toUpperCase()})',
        );
      }
    }
    return buf.toString();
  }

  static String _describeAnnotationDetail(PdfAnnotationItem ann) {
    if (ann.kind == AnnotationKind.measure) {
      final p1 = ann.from ?? PdfPoint(ann.bbox.x, ann.bbox.y);
      final p2 = ann.to ?? PdfPoint(ann.bbox.right, ann.bbox.top);
      final dist = formatMeasurementDistance(
        hypot(p2.x - p1.x, p2.y - p1.y),
        unit: ann.unit,
        scaleRatio: ann.measureScaleRatio,
      );
      return '测量距离 $dist';
    }
    if (ann.text.trim().isNotEmpty) {
      return ann.text.trim().replaceAll('\n', ' / ');
    }
    if (ann.label.trim().isNotEmpty) {
      return ann.label.trim();
    }
    return ann.summary;
  }
}

class _FlatOutlineItem {
  _FlatOutlineItem({
    required this.objId,
    required this.parentId,
    required this.prevId,
    required this.nextId,
    required this.node,
  });

  final int objId;
  final int parentId;
  final int? prevId;
  final int? nextId;
  final PdfOutlineNode node;
  int? firstChildId;
  int? lastChildId;
  int visibleCount = 0;
}
