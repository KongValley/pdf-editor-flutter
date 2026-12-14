import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:pdfium_dart/pdfium_dart.dart' as pdfium;
import 'package:pdfrx_engine/pdfrx_engine.dart' show PdfrxEntryFunctions;

import '../models/annotation_model.dart';
import '../models/document_models.dart';
import '../utils/page_range.dart';
import 'pdf_font_fallback_service.dart';
import 'recent_and_log_service.dart';
import 'system_fonts_service.dart';

typedef _NativeFileWriteCallable = NativeCallable<
    Int Function(Pointer<pdfium.FPDF_FILEWRITE>, Pointer<Void>, UnsignedLong)>;
typedef _NativeFileGetBlockCallable = NativeCallable<
    Int Function(
      Pointer<Void>,
      UnsignedLong,
      Pointer<UnsignedChar>,
      UnsignedLong,
    )>;

class PdfInspectResult {
  const PdfInspectResult({
    required this.ok,
    this.passwordRequired = false,
    this.error,
    this.pageCount = 0,
    this.pageSizes = const [],
    this.pageRotations = const [],
    this.annotations = const [],
    this.annotationImages = const {},
    this.permissions = -1,
    this.securityRevision = -1,
  });

  final bool ok;
  final bool passwordRequired;
  final String? error;
  final int pageCount;
  final List<({double w, double h})> pageSizes;
  final List<int> pageRotations;
  final List<PdfAnnotationItem> annotations;
  final Map<String, Uint8List> annotationImages;
  final int permissions;
  final int securityRevision;
}

class PdfOpSaveResult {
  const PdfOpSaveResult({
    required this.ok,
    this.error,
    this.warnings = const [],
    this.pageCount = 0,
  });

  final bool ok;
  final String? error;
  final List<String> warnings;
  final int pageCount;
}

class PdfRedactResult {
  const PdfRedactResult({
    required this.ok,
    this.redactedPages = 0,
    this.vectorPages = 0,
    this.rasterFallbackPages = 0,
    this.removedObjects = 0,
    this.error,
  });

  final bool ok;
  final int redactedPages;
  final int vectorPages;
  final int rasterFallbackPages;
  final int removedObjects;
  final String? error;
}

class PdfCompressResult {
  const PdfCompressResult({
    required this.ok,
    this.originalBytes = 0,
    this.compressedBytes = 0,
    this.imagesOptimized = 0,
    this.error,
  });

  final bool ok;
  final int originalBytes;
  final int compressedBytes;
  final int imagesOptimized;
  final String? error;
}

class SplitTaskInput {
  const SplitTaskInput({
    required this.path,
    required this.chunks,
    this.chunkLabels,
    this.fileNameTemplate,
    this.password,
    this.annotations,
    this.isCurrentDoc = false,
    this.outputStem,
  });

  final String path;
  final List<List<int>> chunks; // each chunk is list of 0-based pages
  final List<String?>? chunkLabels;
  final String? fileNameTemplate;
  final String? password;
  final List<PdfAnnotationItem>? annotations;
  final bool isCurrentDoc;
  final String? outputStem;
}

class SplitTaskOutcome {
  const SplitTaskOutcome({
    required this.path,
    required this.ok,
    this.outputs = const [],
    this.error,
  });

  final String path;
  final bool ok;
  final List<String> outputs;
  final String? error;
}

class PdfEngineService {
  PdfEngineService._();

  static pdfium.PDFium? _workerPdfium;
  static pdfium.PDFium _getPdfium() => _workerPdfium ??= pdfium.getPdfium();

  static Future<PdfInspectResult> inspectDocument(
    String filePath, {
    String? password,
    bool loadAnnotationImages = false,
  }) {
    return PdfrxEntryFunctions.instance.compute(
      (msg) => _inspectDocumentSync(msg.path, msg.password, msg.images),
      (path: filePath, password: password, images: loadAnnotationImages),
    );
  }

  static PdfInspectResult _inspectDocumentSync(
    String filePath,
    String? password,
    bool loadAnnotationImages,
  ) {
    final fp = _getPdfium();
    return using((arena) {
      final pathPtr = filePath.toNativeUtf8(allocator: arena).cast<Char>();
      final pwPtr = password == null
          ? nullptr.cast<Char>()
          : password.toNativeUtf8(allocator: arena).cast<Char>();
      final doc = fp.FPDF_LoadDocument(pathPtr, pwPtr);
      if (doc == nullptr) {
        final err = fp.FPDF_GetLastError();
        if (err == pdfium.FPDF_ERR_PASSWORD) {
          return const PdfInspectResult(
            ok: false,
            passwordRequired: true,
            error: '文档已加密，需要输入密码',
          );
        }
        return PdfInspectResult(
          ok: false,
          error: '无法打开 PDF（错误码 $err）',
        );
      }
      try {
        final count = fp.FPDF_GetPageCount(doc);
        final sizes = <({double w, double h})>[];
        final rotations = <int>[];
        final annots = <PdfAnnotationItem>[];
        final images = <String, Uint8List>{};
        final wPtr = arena<Double>();
        final hPtr = arena<Double>();

        for (var i = 0; i < count; i++) {
          if (fp.FPDF_GetPageSizeByIndex(doc, i, wPtr, hPtr) != 0) {
            sizes.add((w: wPtr.value, h: hPtr.value));
          } else {
            sizes.add((w: 595.28, h: 841.89));
          }

          final page = fp.FPDF_LoadPage(doc, i);
          if (page == nullptr) {
            rotations.add(0);
            continue;
          }
          try {
            final rawRot = fp.FPDFPage_GetRotation(page);
            rotations.add((rawRot < 0 ? 0 : rawRot % 4) * 90);
            final annotCount = fp.FPDFPage_GetAnnotCount(page);
            for (var ai = 0; ai < annotCount; ai++) {
              final annot = fp.FPDFPage_GetAnnot(page, ai);
              if (annot == nullptr) continue;
              try {
                final keyPtr = 'PdEditorData'.toNativeUtf8(allocator: arena).cast<Char>();
                if (fp.FPDFAnnot_HasKey(annot, keyPtr) == 0) continue;
                final rawBytes = _readAnnotRawWchars(fp, annot, keyPtr);
                final parsed = _decodePdEditorData(rawBytes, i);
                if (parsed == null) continue;
                annots.add(parsed);
                if (loadAnnotationImages &&
                    parsed.kind == AnnotationKind.image &&
                    !images.containsKey(parsed.imgId)) {
                  final bytes = _readAnnotationImage(fp, doc, page, annot);
                  if (bytes != null) images[parsed.imgId] = bytes;
                }
              } finally {
                fp.FPDFPage_CloseAnnot(annot);
              }
            }
          } finally {
            fp.FPDF_ClosePage(page);
          }
        }
        final permissions = fp.FPDF_GetDocPermissions(doc);
        final securityRevision = fp.FPDF_GetSecurityHandlerRevision(doc);
        return PdfInspectResult(
          ok: true,
          pageCount: count,
          pageSizes: sizes,
          pageRotations: rotations,
          annotations: annots,
          annotationImages: images,
          permissions: permissions,
          securityRevision: securityRevision,
        );
      } finally {
        fp.FPDF_CloseDocument(doc);
      }
    });
  }

  // 在只参与检查的 PDF 句柄上按原始像素尺寸读取图片，透明蒙版由 PDFium 合成。
  // 绘制时会重新应用批注的旋转、位置与缩放，因此这里去除外观矩阵。
  static Uint8List? _readAnnotationImage(
    pdfium.PDFium fp,
    pdfium.FPDF_DOCUMENT doc,
    pdfium.FPDF_PAGE page,
    pdfium.FPDF_ANNOTATION annot,
  ) {
    final count = fp.FPDFAnnot_GetObjectCount(annot);
    for (var i = 0; i < count; i++) {
      final object = fp.FPDFAnnot_GetObject(annot, i);
      if (object == nullptr ||
          fp.FPDFPageObj_GetType(object) != pdfium.FPDF_PAGEOBJ_IMAGE) {
        continue;
      }
      return using((arena) {
        final w = arena<UnsignedInt>();
        final h = arena<UnsignedInt>();
        if (fp.FPDFImageObj_GetImagePixelSize(object, w, h) == 0 ||
            w.value == 0 || h.value == 0 ||
            w.value * h.value > 32000000) {
          return null;
        }
        final matrix = arena<pdfium.FS_MATRIX>();
        matrix.ref.a = w.value.toDouble();
        matrix.ref.d = h.value.toDouble();
        if (fp.FPDFPageObj_SetMatrix(object, matrix) == 0) return null;
        final bmp = fp.FPDFImageObj_GetRenderedBitmap(doc, page, object);
        if (bmp == nullptr) return null;
        try {
          final width = fp.FPDFBitmap_GetWidth(bmp);
          final height = fp.FPDFBitmap_GetHeight(bmp);
          final stride = fp.FPDFBitmap_GetStride(bmp);
          final pixels = fp.FPDFBitmap_GetBuffer(bmp).cast<Uint8>();
          if (pixels == nullptr || fp.FPDFBitmap_GetFormat(bmp) != pdfium.FPDFBitmap_BGRA) {
            return null;
          }
          final image = img.Image.fromBytes(
            width: width,
            height: height,
            bytes: pixels.asTypedList(stride * height).buffer,
            rowStride: stride,
            order: img.ChannelOrder.bgra,
          );
          return img.encodePng(image, level: 1);
        } finally {
          fp.FPDFBitmap_Destroy(bmp);
        }
      });
    }
    return null;
  }

  /// 读取 PDFium 注解字符串字段原始 UTF-16 code units
  static List<int> _readAnnotRawWchars(
    pdfium.PDFium fp,
    pdfium.FPDF_ANNOTATION annot,
    Pointer<Char> keyPtr,
  ) {
    final lenBytes = fp.FPDFAnnot_GetStringValue(annot, keyPtr, nullptr, 0);
    if (lenBytes <= 2) return const [];
    return using((arena) {
      final buf = arena<Uint16>(lenBytes ~/ 2);
      final actual = fp.FPDFAnnot_GetStringValue(
        annot,
        keyPtr,
        buf.cast<pdfium.FPDF_WCHAR>(),
        lenBytes,
      );
      if (actual <= 2) return const [];
      final count = (actual ~/ 2) - 1; // 去掉末尾 NUL
      return List<int>.generate(count, (i) => buf[i]);
    });
  }

  static const Map<int, int> _pdfDocUnicodeToByte = {
    0x02D8: 0x18,
    0x02C7: 0x19,
    0x02C6: 0x1A,
    0x02D9: 0x1B,
    0x02DD: 0x1C,
    0x02DB: 0x1D,
    0x02DA: 0x1E,
    0x02DC: 0x1F,
    0x2022: 0x80,
    0x2020: 0x81,
    0x2021: 0x82,
    0x2026: 0x83,
    0x2014: 0x84,
    0x2013: 0x85,
    0x0192: 0x86,
    0x2044: 0x87,
    0x2039: 0x88,
    0x203A: 0x89,
    0x2212: 0x8A,
    0x2030: 0x8B,
    0x201E: 0x8C,
    0x201C: 0x8D,
    0x201D: 0x8E,
    0x2018: 0x8F,
    0x2019: 0x90,
    0x201A: 0x91,
    0x2122: 0x92,
    0xFB01: 0x93,
    0xFB02: 0x94,
    0x0141: 0x95,
    0x0152: 0x96,
    0x0160: 0x97,
    0x0178: 0x98,
    0x017D: 0x99,
    0x0131: 0x9A,
    0x0142: 0x9B,
    0x0153: 0x9C,
    0x0161: 0x9D,
    0x017E: 0x9E,
    0x20AC: 0xA0,
  };

  static List<int>? _tryPdfDocUnitsToBytes(List<int> units) {
    final bytes = <int>[];
    for (final u in units) {
      if (u >= 0 && u <= 0xFF) {
        bytes.add(u);
      } else {
        final mapped = _pdfDocUnicodeToByte[u];
        if (mapped == null) return null;
        bytes.add(mapped);
      }
    }
    return bytes;
  }

  /// 解码 Electron/Flutter 写入的 `/PdEditorData` 内容（供测试与内部解析共用）
  static PdfAnnotationItem? decodePdEditorDataUnits(
    List<int> units,
    int pageIndex,
  ) =>
      _decodePdEditorData(units, pageIndex);

  static PdfAnnotationItem? _decodePdEditorData(List<int> units, int pageIndex) {
    if (units.isEmpty) return null;
    try {
      String jsonText;
      final str = String.fromCharCodes(units).trim();
      final docBytes = _tryPdfDocUnitsToBytes(units);
      if (str.startsWith('{')) {
        jsonText = str;
        // Electron 以无 BOM UTF-8 写入时，PDFium 会按 PDFDocEncoding 逐字节解成单字节码位。
        // 仅当所有码位都在 PDFDocEncoding 范围内、存在高位字节且严格 UTF-8 解码成功时优先还原为 UTF-8。
        if (docBytes != null && docBytes.any((b) => b >= 0x80)) {
          try {
            final recovered = utf8.decode(docBytes, allowMalformed: false).trim();
            if (recovered.startsWith('{')) {
              jsonText = recovered;
            }
          } catch (_) {}
        }
      } else {
        final rawBytes = Uint8List.fromList(
          docBytes ?? units.map((u) => u & 0xFF).toList(),
        );
        if (rawBytes.length >= 2 && rawBytes[0] == 0xFE && rawBytes[1] == 0xFF) {
          final u16 = <int>[];
          for (var i = 2; i + 1 < rawBytes.length; i += 2) {
            u16.add((rawBytes[i] << 8) | rawBytes[i + 1]);
          }
          jsonText = String.fromCharCodes(u16);
        } else if (rawBytes.length >= 3 &&
            rawBytes[0] == 0xEF &&
            rawBytes[1] == 0xBB &&
            rawBytes[2] == 0xBF) {
          jsonText = utf8.decode(rawBytes.sublist(3), allowMalformed: true);
        } else {
          jsonText = utf8.decode(rawBytes, allowMalformed: true);
        }
      }
      final decoded = jsonDecode(jsonText);
      final item = PdfAnnotationItem.tryFromJson(decoded);
      return item?.copyWith(page: pageIndex);
    } catch (_) {
      return null;
    }
  }

  /// 保存带注释的新 PDF 副本（在 worker isolate 执行）
  static Future<PdfOpSaveResult> saveWithAnnotations({
    required String sourcePath,
    required String targetPath,
    required List<PdfAnnotationItem> annotations,
    String? password,
    Map<String, Uint8List> resolvedImages = const {},
  }) async {
    // 主 isolate 预先解析所需系统字体字节与默认中文字体，避免 isolate 内跨静态缓存
    final fontBytesByFamily = <String, Uint8List>{};
    final warnings = <String>[];
    final needsTextFont = annotations.any((a) =>
        a.kind == AnnotationKind.measure ||
        (a.kind == AnnotationKind.stamp && a.label.trim().isNotEmpty) ||
        (a.kind == AnnotationKind.text && a.text.trim().isNotEmpty));

    Uint8List? defaultCjkBytes;
    if (needsTextFont) {
      defaultCjkBytes = await SystemFontsService.readDefaultCjkFontBytes();
      for (final ann in annotations) {
        final fam = ann.fontFamily?.trim() ?? '';
        if (fam.isEmpty) continue;
        final key = fam.toLowerCase();
        if (fontBytesByFamily.containsKey(key)) continue;
        final face = await SystemFontsService.findFont(fam);
        if (face == null) {
          warnings.add('未找到系统字体「$fam」，已回退默认字体');
          continue;
        }
        try {
          final bytes = await SystemFontsService.readFaceBytes(face);
          fontBytesByFamily[key] = bytes;
        } catch (e) {
          warnings.add('读取字体「$fam」失败，已回退默认字体：$e');
        }
      }
    }

    // 预解码图片注释为 BGRA 以便 PDFium FPDFImageObj_SetBitmap 直接写入
    final decodedImages = <String, ({int w, int h, Uint8List bgra})>{};
    for (final ann in annotations) {
      if (ann.kind != AnnotationKind.image) continue;
      final cacheKey = ann.imgId.isNotEmpty ? ann.imgId : ann.refPath;
      if (decodedImages.containsKey(cacheKey)) continue;
      Uint8List? raw = resolvedImages[ann.imgId];
      if (raw == null && ann.refPath.isNotEmpty) {
        final f = File(ann.refPath);
        if (f.existsSync()) {
          raw = await f.readAsBytes();
        }
      }
      if (raw == null) {
        return PdfOpSaveResult(ok: false, error: '找不到第 ${ann.page + 1} 页的图片批注，请重新插入图片');
      }
      final decoded = img.decodeImage(raw);
      if (decoded == null) {
        return PdfOpSaveResult(ok: false, error: '无法解码第 ${ann.page + 1} 页的图片批注');
      }
      final rgba = decoded.convert(numChannels: 4);
      final bgra = Uint8List(rgba.width * rgba.height * 4);
      var idx = 0;
      for (final pixel in rgba) {
        bgra[idx++] = pixel.b.toInt();
        bgra[idx++] = pixel.g.toInt();
        bgra[idx++] = pixel.r.toInt();
        bgra[idx++] = pixel.a.toInt();
      }
      decodedImages[cacheKey] = (w: rgba.width, h: rgba.height, bgra: bgra);
    }

    // 读取源文件字节到临时备份（防止 sourcePath == targetPath 时源句柄与写冲突）
    final tmpDir = Directory.systemTemp;
    final tmpSource = p.join(
      tmpDir.path,
      'pdf_ed_src_${DateTime.now().microsecondsSinceEpoch}.pdf',
    );
    await File(sourcePath).copy(tmpSource);
    final tmpOut =
        '$targetPath.${DateTime.now().microsecondsSinceEpoch}.tmp';

    try {
      final result = await PdfrxEntryFunctions.instance.compute(
        (msg) => _saveWithAnnotationsSync(
          sourcePath: msg.sourcePath,
          tmpOutPath: msg.tmpOutPath,
          password: msg.password,
          annotations: msg.annotations,
          defaultCjkBytes: msg.defaultCjkBytes,
          fontBytesByFamily: msg.fontBytesByFamily,
          decodedImages: msg.decodedImages,
          initialWarnings: msg.warnings,
        ),
        (
          sourcePath: tmpSource,
          tmpOutPath: tmpOut,
          password: password,
          annotations: annotations,
          defaultCjkBytes: defaultCjkBytes,
          fontBytesByFamily: fontBytesByFamily,
          decodedImages: decodedImages,
          warnings: warnings,
        ),
      );
      if (!result.ok) {
        await File(tmpOut).delete().catchError((_) => File(tmpOut));
        return result;
      }
      final targetParent = File(targetPath).parent;
      if (!targetParent.existsSync()) {
        targetParent.createSync(recursive: true);
      }
      final outFile = File(tmpOut);
      try {
        await outFile.rename(targetPath);
      } catch (_) {
        await outFile.copy(targetPath);
        await outFile.delete().catchError((_) => outFile);
      }
      return result;
    } finally {
      await File(tmpSource).delete().catchError((_) => File(tmpSource));
      await File(tmpOut).delete().catchError((_) => File(tmpOut));
    }
  }

  static PdfOpSaveResult _saveWithAnnotationsSync({
    required String sourcePath,
    required String tmpOutPath,
    required String? password,
    required List<PdfAnnotationItem> annotations,
    required Uint8List? defaultCjkBytes,
    required Map<String, Uint8List> fontBytesByFamily,
    required Map<String, ({int w, int h, Uint8List bgra})> decodedImages,
    required List<String> initialWarnings,
  }) {
    final fp = _getPdfium();
    final warnings = [...initialWarnings];

    return using((arena) {
      final pathPtr = sourcePath.toNativeUtf8(allocator: arena).cast<Char>();
      final pwPtr = password == null
          ? nullptr.cast<Char>()
          : password.toNativeUtf8(allocator: arena).cast<Char>();
      final doc = fp.FPDF_LoadDocument(pathPtr, pwPtr);
      if (doc == nullptr) {
        return PdfOpSaveResult(
          ok: false,
          error: '加载 PDF 失败（错误码 ${fp.FPDF_GetLastError()}）',
        );
      }

      final loadedFonts = <pdfium.FPDF_FONT>[];
      var docClosed = false;
      try {
        final pageCount = fp.FPDF_GetPageCount(doc);
        // 加载字体供文字/图章/测量外观使用
        pdfium.FPDF_FONT? defaultFont;
        if (defaultCjkBytes != null) {
          defaultFont = _loadTtfFont(fp, doc, defaultCjkBytes, arena);
        }
        final helvFont = fp.FPDFText_LoadStandardFont(
          doc,
          'Helvetica'.toNativeUtf8(allocator: arena).cast<Char>(),
        );
        if (helvFont != nullptr) loadedFonts.add(helvFont);
        if (defaultFont != null) loadedFonts.add(defaultFont);

        final customFontHandles = <String, pdfium.FPDF_FONT>{};
        pdfium.FPDF_FONT? resolveDocFont(String? family, String text) {
          final hasNonAscii = RegExp(r'[^\x00-\x7F]').hasMatch(text);
          final famKey = (family ?? '').trim().toLowerCase();
          if (famKey.isNotEmpty) {
            final bytes = fontBytesByFamily[famKey];
            if (bytes != null) {
              if (SystemFontsService.fontCoversText(bytes, text)) {
                var handle = customFontHandles[famKey];
                if (handle == null) {
                  handle = _loadTtfFont(fp, doc, bytes, arena);
                  if (handle != null) {
                    customFontHandles[famKey] = handle;
                    loadedFonts.add(handle);
                  }
                }
                if (handle != null) return handle;
              } else {
                warnings.add('字体「$family」缺少部分字符，已自动改用默认字体');
              }
            }
          }
          if (defaultFont != null) return defaultFont;
          if (!hasNonAscii && helvFont != nullptr) return helvFont;
          return null;
        }

        // 检查是否有需要写中文但系统无中文字体的情况
        if (defaultFont == null) {
          for (final ann in annotations) {
            final text = ann.kind == AnnotationKind.text
                ? ann.text
                : ann.kind == AnnotationKind.stamp
                    ? ann.label
                    : '';
            if (RegExp(r'[^\x00-\x7F]').hasMatch(text)) {
              final fam = ann.fontFamily?.trim().toLowerCase();
              final customBytes = fam != null ? fontBytesByFamily[fam] : null;
              if (customBytes == null ||
                  !SystemFontsService.fontCoversText(customBytes, text)) {
                return const PdfOpSaveResult(
                  ok: false,
                  error: '系统缺少可嵌入的中文字体（黑体/楷体/雅黑），无法保存中文批注内容',
                );
              }
            }
          }
        }

        // 按页分组批注，并清理已有 /PdEditorData 批注
        final byPage = <int, List<PdfAnnotationItem>>{};
        for (final ann in annotations) {
          if (ann.page < 0 || ann.page >= pageCount) {
            warnings.add('注释所在页不存在（第 ${ann.page + 1} 页）');
            continue;
          }
          byPage.putIfAbsent(ann.page, () => []).add(ann);
        }

        final bboxPtr = arena<pdfium.FS_RECTF>();
        for (var pi = 0; pi < pageCount; pi++) {
          final page = fp.FPDF_LoadPage(doc, pi);
          if (page == nullptr) continue;
          try {
            var bbLeft = 0.0;
            var bbBottom = 0.0;
            if (fp.FPDF_GetPageBoundingBox(page, bboxPtr) != 0) {
              bbLeft = bboxPtr.ref.left;
              bbBottom = bboxPtr.ref.bottom;
            }
            // 剥离历史 /PdEditorData 批注（保留外来批注和表单 Widget）
            final keyPtr =
                'PdEditorData'.toNativeUtf8(allocator: arena).cast<Char>();
            final existingCount = fp.FPDFPage_GetAnnotCount(page);
            for (var ai = existingCount - 1; ai >= 0; ai--) {
              final annot = fp.FPDFPage_GetAnnot(page, ai);
              if (annot == nullptr) continue;
              final hasOwn = fp.FPDFAnnot_HasKey(annot, keyPtr) != 0;
              fp.FPDFPage_CloseAnnot(annot);
              if (hasOwn) {
                fp.FPDFPage_RemoveAnnot(page, ai);
              }
            }

            final pageAnnots = byPage[pi];
            if (pageAnnots != null) {
              for (final ann in pageAnnots) {
                _appendAnnotationToPage(
                  fp: fp,
                  doc: doc,
                  page: page,
                  ann: ann,
                  arena: arena,
                  resolveFont: resolveDocFont,
                  decodedImages: decodedImages,
                  warnings: warnings,
                  bbLeft: bbLeft,
                  bbBottom: bbBottom,
                );
              }
            }
            fp.FPDFPage_GenerateContent(page);
          } finally {
            fp.FPDF_ClosePage(page);
          }
        }

        final savedOk = _saveDocToFile(
          fp,
          doc,
          tmpOutPath,
          arena,
          beforeReplace: () {
            for (final f in loadedFonts) {
              fp.FPDFFont_Close(f);
            }
            loadedFonts.clear();
            if (!docClosed) {
              fp.FPDF_CloseDocument(doc);
              docClosed = true;
            }
          },
        );
        if (!savedOk) {
          return const PdfOpSaveResult(
            ok: false,
            error: 'PDF 写入磁盘失败',
          );
        }
        return PdfOpSaveResult(
          ok: true,
          warnings: warnings,
          pageCount: pageCount,
        );
      } finally {
        for (final f in loadedFonts) {
          fp.FPDFFont_Close(f);
        }
        if (!docClosed) {
          fp.FPDF_CloseDocument(doc);
        }
      }
    });
  }

  static pdfium.FPDF_FONT? _loadTtfFont(
    pdfium.PDFium fp,
    pdfium.FPDF_DOCUMENT doc,
    Uint8List fontBytes,
    Arena arena,
  ) {
    final buf = arena<Uint8>(fontBytes.length);
    buf.asTypedList(fontBytes.length).setAll(0, fontBytes);
    final handle = fp.FPDFText_LoadFont(
      doc,
      buf,
      fontBytes.length,
      pdfium.FPDF_FONT_TRUETYPE,
      1, // cid = true 支持 Unicode/CJK
    );
    return handle == nullptr ? null : handle;
  }

  static String _jsonEncodeAsciiSafe(Map<String, dynamic> map) {
    final raw = jsonEncode(map);
    final sb = StringBuffer();
    for (final unit in raw.codeUnits) {
      if (unit < 0x80) {
        sb.writeCharCode(unit);
      } else {
        sb.write('\\u${unit.toRadixString(16).padLeft(4, '0')}');
      }
    }
    return sb.toString();
  }

  static Pointer<Uint16> _toUtf16Ptr(String text, Arena arena) {
    final units = text.codeUnits;
    final ptr = arena<Uint16>(units.length + 1);
    for (var i = 0; i < units.length; i++) {
      ptr[i] = units[i];
    }
    ptr[units.length] = 0;
    return ptr;
  }

  static double _annotPadForKind(PdfAnnotationItem ann) {
    switch (ann.kind) {
      case AnnotationKind.arrow:
        final from = ann.from ?? PdfPoint(ann.bbox.x, ann.bbox.y);
        final to = ann.to ?? PdfPoint(ann.bbox.right, ann.bbox.top);
        final len = math.max(hypot(to.x - from.x, to.y - from.y), 1.0);
        final wing = math.max(4.0, len * 0.14);
        return math.max(6.0, wing + ann.thickness);
      case AnnotationKind.measure:
        return math.max(24.0, ann.thickness + 18.0);
      case AnnotationKind.ink:
      case AnnotationKind.rect:
      case AnnotationKind.ellipse:
        return math.max(3.0, ann.thickness);
      case AnnotationKind.stamp:
      case AnnotationKind.signature:
        return math.max(4.0, ann.thickness * 1.5);
      case AnnotationKind.highlight:
      case AnnotationKind.underline:
      case AnnotationKind.strikeout:
      case AnnotationKind.squiggly:
      case AnnotationKind.text:
      case AnnotationKind.note:
      case AnnotationKind.image:
      case AnnotationKind.redact:
        return 3.0;
    }
  }

  static void _setAnnotRect(
    pdfium.PDFium fp,
    pdfium.FPDF_ANNOTATION annot,
    PdfRectBox box,
    Arena arena, {
    double pad = 3.0,
    double bbLeft = 0.0,
    double bbBottom = 0.0,
  }) {
    final rect = arena<pdfium.FS_RECTF>();
    rect.ref.left = bbLeft + box.x - pad;
    rect.ref.bottom = bbBottom + box.y - pad;
    rect.ref.right = bbLeft + box.x + box.w + pad;
    rect.ref.top = bbBottom + box.y + box.h + pad;
    fp.FPDFAnnot_SetRect(annot, rect);
  }

  static void _appendAnnotationToPage({
    required pdfium.PDFium fp,
    required pdfium.FPDF_DOCUMENT doc,
    required pdfium.FPDF_PAGE page,
    required PdfAnnotationItem ann,
    required Arena arena,
    required pdfium.FPDF_FONT? Function(String? family, String text) resolveFont,
    required Map<String, ({int w, int h, Uint8List bgra})> decodedImages,
    required List<String> warnings,
    double bbLeft = 0.0,
    double bbBottom = 0.0,
  }) {
    final color = hexToColor(ann.color, opacity: ann.opacity);
    final r = (color.r * 255).round().clamp(0, 255);
    final g = (color.g * 255).round().clamp(0, 255);
    final b = (color.b * 255).round().clamp(0, 255);
    final a = (ann.opacity * 255).round().clamp(1, 255);

    final subtype = switch (ann.kind) {
      AnnotationKind.highlight => pdfium.FPDF_ANNOT_HIGHLIGHT,
      AnnotationKind.underline => pdfium.FPDF_ANNOT_UNDERLINE,
      AnnotationKind.strikeout => pdfium.FPDF_ANNOT_STRIKEOUT,
      AnnotationKind.squiggly => pdfium.FPDF_ANNOT_SQUIGGLY,
      AnnotationKind.rect => pdfium.FPDF_ANNOT_SQUARE,
      AnnotationKind.redact => pdfium.FPDF_ANNOT_SQUARE,
      AnnotationKind.ellipse => pdfium.FPDF_ANNOT_CIRCLE,
      AnnotationKind.ink => pdfium.FPDF_ANNOT_INK,
      AnnotationKind.note => pdfium.FPDF_ANNOT_TEXT,
      // arrow / measure / text / stamp / signature / image 用 STAMP 承载矢量/文字/图片外观对象，
      // 确保所有 PDF 阅读器 100% 一致渲染，且通过 PdEditorData 完整还原语义。
      AnnotationKind.arrow ||
      AnnotationKind.measure ||
      AnnotationKind.text ||
      AnnotationKind.stamp ||
      AnnotationKind.signature ||
      AnnotationKind.image =>
        pdfium.FPDF_ANNOT_STAMP,
    };

    final annot = fp.FPDFPage_CreateAnnot(page, subtype);
    if (annot == nullptr) {
      warnings.add('创建批注对象失败：${ann.kind.label}');
      return;
    }

    try {
      fp.FPDFAnnot_SetFlags(annot, pdfium.FPDF_ANNOT_FLAG_PRINT);
      final bounds = ann.effectiveBounds;
      _setAnnotRect(
        fp,
        annot,
        bounds,
        arena,
        pad: _annotPadForKind(ann),
        bbLeft: bbLeft,
        bbBottom: bbBottom,
      );

      // 写入 NM 与 PdEditorData（纯 ASCII JSON，与原 Electron 互认）
      final nmKey = 'NM'.toNativeUtf8(allocator: arena).cast<Char>();
      fp.FPDFAnnot_SetStringValue(
        annot,
        nmKey,
        _toUtf16Ptr(ann.id, arena).cast<pdfium.FPDF_WCHAR>(),
      );
      final dataKey = 'PdEditorData'.toNativeUtf8(allocator: arena).cast<Char>();
      final asciiJson = _jsonEncodeAsciiSafe(ann.toJson());
      fp.FPDFAnnot_SetStringValue(
        annot,
        dataKey,
        _toUtf16Ptr(asciiJson, arena).cast<pdfium.FPDF_WCHAR>(),
      );

      switch (ann.kind) {
        case AnnotationKind.highlight:
        case AnnotationKind.underline:
        case AnnotationKind.strikeout:
        case AnnotationKind.squiggly:
          fp.FPDFAnnot_SetColor(
            annot,
            pdfium.FPDFANNOT_COLORTYPE.FPDFANNOT_COLORTYPE_Color,
            r,
            g,
            b,
            a,
          );
          if (ann.kind != AnnotationKind.highlight) {
            fp.FPDFAnnot_SetBorder(annot, 0, 0, ann.thickness);
          }
          final qp = arena<pdfium.FS_QUADPOINTSF>();
          qp.ref.x1 = bbLeft + ann.bbox.x;
          qp.ref.y1 = bbBottom + ann.bbox.top;
          qp.ref.x2 = bbLeft + ann.bbox.right;
          qp.ref.y2 = bbBottom + ann.bbox.top;
          qp.ref.x3 = bbLeft + ann.bbox.x;
          qp.ref.y3 = bbBottom + ann.bbox.y;
          qp.ref.x4 = bbLeft + ann.bbox.right;
          qp.ref.y4 = bbBottom + ann.bbox.y;
          fp.FPDFAnnot_AppendAttachmentPoints(annot, qp);
          break;

        case AnnotationKind.rect:
        case AnnotationKind.ellipse:
          fp.FPDFAnnot_SetColor(
            annot,
            pdfium.FPDFANNOT_COLORTYPE.FPDFANNOT_COLORTYPE_Color,
            r,
            g,
            b,
            a,
          );
          fp.FPDFAnnot_SetBorder(annot, 0, 0, ann.thickness);
          break;

        case AnnotationKind.redact:
          fp.FPDFAnnot_SetColor(
            annot,
            pdfium.FPDFANNOT_COLORTYPE.FPDFANNOT_COLORTYPE_InteriorColor,
            r,
            g,
            b,
            a,
          );
          fp.FPDFAnnot_SetColor(
            annot,
            pdfium.FPDFANNOT_COLORTYPE.FPDFANNOT_COLORTYPE_Color,
            224,
            49,
            49,
            255,
          );
          fp.FPDFAnnot_SetBorder(annot, 0, 0, 1.5);
          break;

        case AnnotationKind.ink:
          fp.FPDFAnnot_SetColor(
            annot,
            pdfium.FPDFANNOT_COLORTYPE.FPDFANNOT_COLORTYPE_Color,
            r,
            g,
            b,
            a,
          );
          fp.FPDFAnnot_SetBorder(annot, 0, 0, ann.thickness);
          if (ann.points.isNotEmpty) {
            final ptsPtr = arena<pdfium.FS_POINTF>(ann.points.length);
            for (var i = 0; i < ann.points.length; i++) {
              ptsPtr[i].x = bbLeft + ann.points[i].x;
              ptsPtr[i].y = bbBottom + ann.points[i].y;
            }
            fp.FPDFAnnot_AddInkStroke(annot, ptsPtr, ann.points.length);
            if (ann.points.length >= 2) {
              final pathObj = fp.FPDFPageObj_CreateNewPath(
                bbLeft + ann.points.first.x,
                bbBottom + ann.points.first.y,
              );
              if (pathObj != nullptr) {
                for (var i = 1; i < ann.points.length; i++) {
                  fp.FPDFPath_LineTo(
                    pathObj,
                    bbLeft + ann.points[i].x,
                    bbBottom + ann.points[i].y,
                  );
                }
                fp.FPDFPageObj_SetStrokeColor(pathObj, r, g, b, a);
                fp.FPDFPageObj_SetStrokeWidth(pathObj, ann.thickness);
                fp.FPDFPageObj_SetLineCap(pathObj, pdfium.FPDF_LINECAP_ROUND);
                fp.FPDFPath_SetDrawMode(pathObj, pdfium.FPDF_FILLMODE_NONE, 1);
                if (fp.FPDFAnnot_AppendObject(annot, pathObj) == 0) {
                  fp.FPDFPageObj_Destroy(pathObj);
                }
              }
            }
          }
          break;

        case AnnotationKind.note:
          fp.FPDFAnnot_SetColor(
            annot,
            pdfium.FPDFANNOT_COLORTYPE.FPDFANNOT_COLORTYPE_Color,
            r,
            g,
            b,
            a,
          );
          fp.FPDFAnnot_SetStringValue(
            annot,
            'Name'.toNativeUtf8(allocator: arena).cast<Char>(),
            _toUtf16Ptr('Note', arena).cast<pdfium.FPDF_WCHAR>(),
          );
          fp.FPDFAnnot_SetStringValue(
            annot,
            'Contents'.toNativeUtf8(allocator: arena).cast<Char>(),
            _toUtf16Ptr(ann.text, arena).cast<pdfium.FPDF_WCHAR>(),
          );
          break;

        case AnnotationKind.arrow:
          final fromRaw = ann.from ?? PdfPoint(ann.bbox.x, ann.bbox.y);
          final toRaw = ann.to ?? PdfPoint(ann.bbox.right, ann.bbox.top);
          final fromX = bbLeft + fromRaw.x;
          final fromY = bbBottom + fromRaw.y;
          final toX = bbLeft + toRaw.x;
          final toY = bbBottom + toRaw.y;
          final shaft = fp.FPDFPageObj_CreateNewPath(fromX, fromY);
          if (shaft != nullptr) {
            fp.FPDFPath_LineTo(shaft, toX, toY);
            final dx = toX - fromX;
            final dy = toY - fromY;
            final length = math.max(hypot(dx, dy), 1.0);
            final wing = math.max(4.0, length * 0.14);
            final angle = math.atan2(dy, dx);
            const spread = 0.45;
            for (final sign in [1.0, -1.0]) {
              fp.FPDFPath_MoveTo(shaft, toX, toY);
              fp.FPDFPath_LineTo(
                shaft,
                toX - wing * math.cos(angle - sign * spread),
                toY - wing * math.sin(angle - sign * spread),
              );
            }
            fp.FPDFPageObj_SetStrokeColor(shaft, r, g, b, a);
            fp.FPDFPageObj_SetStrokeWidth(shaft, ann.thickness);
            fp.FPDFPageObj_SetLineCap(shaft, pdfium.FPDF_LINECAP_ROUND);
            fp.FPDFPath_SetDrawMode(shaft, pdfium.FPDF_FILLMODE_NONE, 1);
            if (fp.FPDFAnnot_AppendObject(annot, shaft) == 0) {
              fp.FPDFPageObj_Destroy(shaft);
            }
          }
          break;

        case AnnotationKind.measure:
          final fromRaw = ann.from ?? PdfPoint(ann.bbox.x, ann.bbox.y);
          final toRaw = ann.to ?? PdfPoint(ann.bbox.right, ann.bbox.top);
          final fromX = bbLeft + fromRaw.x;
          final fromY = bbBottom + fromRaw.y;
          final toX = bbLeft + toRaw.x;
          final toY = bbBottom + toRaw.y;
          final dx = toX - fromX;
          final dy = toY - fromY;
          final lineLen = hypot(dx, dy);
          final line = fp.FPDFPageObj_CreateNewPath(fromX, fromY);
          if (line != nullptr) {
            fp.FPDFPath_LineTo(line, toX, toY);
            if (lineLen > 1.0) {
              final nx = -dy / lineLen * 4.5;
              final ny = dx / lineLen * 4.5;
              fp.FPDFPath_MoveTo(line, fromX - nx, fromY - ny);
              fp.FPDFPath_LineTo(line, fromX + nx, fromY + ny);
              fp.FPDFPath_MoveTo(line, toX - nx, toY - ny);
              fp.FPDFPath_LineTo(line, toX + nx, toY + ny);
            }
            fp.FPDFPageObj_SetStrokeColor(line, r, g, b, a);
            fp.FPDFPageObj_SetStrokeWidth(line, ann.thickness);
            fp.FPDFPageObj_SetLineCap(line, pdfium.FPDF_LINECAP_ROUND);
            fp.FPDFPath_SetDrawMode(line, pdfium.FPDF_FILLMODE_NONE, 1);
            if (fp.FPDFAnnot_AppendObject(annot, line) == 0) {
              fp.FPDFPageObj_Destroy(line);
            }
          }
          final labelText = formatMeasurementDistance(
            lineLen,
            unit: ann.unit,
            scaleRatio: ann.measureScaleRatio,
          );
          final mFont = resolveFont(null, labelText);
          if (mFont != null) {
            final textObj = fp.FPDFPageObj_CreateTextObj(doc, mFont, 10.0);
            if (textObj != nullptr) {
              fp.FPDFText_SetText(
                textObj,
                _toUtf16Ptr(labelText, arena).cast<pdfium.FPDF_WCHAR>(),
              );
              fp.FPDFPageObj_SetFillColor(textObj, r, g, b, a);
              var labelW = labelText.length * 5.5;
              final l = arena<Float>();
              final b2 = arena<Float>();
              final r2 = arena<Float>();
              final t2 = arena<Float>();
              if (fp.FPDFPageObj_GetBounds(textObj, l, b2, r2, t2) != 0) {
                labelW = math.max(0, r2.value - l.value);
              }
              var angleRad = lineLen > 1e-3 ? math.atan2(dy, dx) : 0.0;
              if (angleRad > math.pi / 2 || angleRad < -math.pi / 2) {
                angleRad += math.pi;
              }
              final cosA = math.cos(angleRad);
              final sinA = math.sin(angleRad);
              final midX = (fromX + toX) / 2;
              final midY = (fromY + toY) / 2;
              const offsetPerp = 4.0;
              final originX =
                  midX - (labelW / 2) * cosA - offsetPerp * sinA;
              final originY =
                  midY - (labelW / 2) * sinA + offsetPerp * cosA;
              _setTextMatrix(
                fp,
                textObj,
                arena,
                x: originX,
                y: originY,
                deg: angleRad * 180.0 / math.pi,
              );
              if (fp.FPDFAnnot_AppendObject(annot, textObj) == 0) {
                fp.FPDFPageObj_Destroy(textObj);
              }
            }
          }
          break;

        case AnnotationKind.text:
          fp.FPDFAnnot_SetStringValue(
            annot,
            'Contents'.toNativeUtf8(allocator: arena).cast<Char>(),
            _toUtf16Ptr(ann.text, arena).cast<pdfium.FPDF_WCHAR>(),
          );
          if ((ann.fillColor != null && ann.fillColor!.isNotEmpty) ||
              (ann.borderColor != null && ann.borderWidth > 0)) {
            final bgObj = fp.FPDFPageObj_CreateNewRect(
              bbLeft + ann.bbox.x,
              bbBottom + ann.bbox.y,
              ann.bbox.w,
              ann.bbox.h,
            );
            if (bgObj != nullptr) {
              final hasFill =
                  ann.fillColor != null && ann.fillColor!.isNotEmpty;
              final hasStroke =
                  ann.borderColor != null &&
                  ann.borderColor!.isNotEmpty &&
                  ann.borderWidth > 0;
              if (hasFill) {
                final fc = hexToColor(ann.fillColor!, opacity: ann.opacity);
                fp.FPDFPageObj_SetFillColor(
                  bgObj,
                  (fc.r * 255).round().clamp(0, 255),
                  (fc.g * 255).round().clamp(0, 255),
                  (fc.b * 255).round().clamp(0, 255),
                  a,
                );
              }
              if (hasStroke) {
                final sc = hexToColor(ann.borderColor!, opacity: ann.opacity);
                fp.FPDFPageObj_SetStrokeColor(
                  bgObj,
                  (sc.r * 255).round().clamp(0, 255),
                  (sc.g * 255).round().clamp(0, 255),
                  (sc.b * 255).round().clamp(0, 255),
                  a,
                );
                fp.FPDFPageObj_SetStrokeWidth(bgObj, ann.borderWidth);
              }
              fp.FPDFPath_SetDrawMode(
                bgObj,
                hasFill
                    ? pdfium.FPDF_FILLMODE_WINDING
                    : pdfium.FPDF_FILLMODE_NONE,
                hasStroke ? 1 : 0,
              );
              if (fp.FPDFAnnot_AppendObject(annot, bgObj) == 0) {
                fp.FPDFPageObj_Destroy(bgObj);
              }
            }
          }
          if (ann.text.trim().isNotEmpty) {
            final tFont = resolveFont(ann.fontFamily, ann.text);
            if (tFont != null) {
              final frame = textBlockFrame(ann.bbox, ann.rotate);
              double measureWidth(String s) {
                if (s.isEmpty) return 0;
                final probe =
                    fp.FPDFPageObj_CreateTextObj(doc, tFont, ann.fontSize);
                if (probe == nullptr) return s.length * ann.fontSize * 0.6;
                try {
                  fp.FPDFText_SetText(
                    probe,
                    _toUtf16Ptr(s, arena).cast<pdfium.FPDF_WCHAR>(),
                  );
                  final l = arena<Float>();
                  final b2 = arena<Float>();
                  final r2 = arena<Float>();
                  final t2 = arena<Float>();
                  if (fp.FPDFPageObj_GetBounds(probe, l, b2, r2, t2) != 0) {
                    return math.max(0, r2.value - l.value);
                  }
                  return s.length * ann.fontSize * 0.6;
                } finally {
                  fp.FPDFPageObj_Destroy(probe);
                }
              }

              final usableRun = math.max(frame.run - 4.0, 8.0);
              final lines = wrapText(
                ann.text,
                usableRun,
                measureWidth,
              );
              final lineHeight = ann.fontSize * 1.2;
              for (var li = 0; li < lines.length; li++) {
                final lineStr = lines[li];
                if (lineStr.isEmpty) continue;
                final lw = measureWidth(lineStr);
                final alignShift = switch (ann.textAlign) {
                  'center' => math.max(0.0, (frame.run - lw) / 2.0),
                  'right' => math.max(0.0, frame.run - lw - 2.0),
                  _ => 2.0,
                };
                final baseline = textLocalToPdf(
                  ann.bbox,
                  ann.rotate,
                  alignShift,
                  ann.fontSize + li * lineHeight,
                );
                final textObj =
                    fp.FPDFPageObj_CreateTextObj(doc, tFont, ann.fontSize);
                if (textObj != nullptr) {
                  fp.FPDFText_SetText(
                    textObj,
                    _toUtf16Ptr(lineStr, arena).cast<pdfium.FPDF_WCHAR>(),
                  );
                  fp.FPDFPageObj_SetFillColor(textObj, r, g, b, a);
                  _setTextMatrix(
                    fp,
                    textObj,
                    arena,
                    x: bbLeft + baseline.x,
                    y: bbBottom + baseline.y,
                    deg: ann.rotate.toDouble(),
                  );
                  if (fp.FPDFAnnot_AppendObject(annot, textObj) == 0) {
                    fp.FPDFPageObj_Destroy(textObj);
                  }
                }
              }
            }
          }
          break;

        case AnnotationKind.stamp:
          final borderRect = fp.FPDFPageObj_CreateNewRect(
            bbLeft + ann.bbox.x,
            bbBottom + ann.bbox.y,
            ann.bbox.w,
            ann.bbox.h,
          );
          if (borderRect != nullptr) {
            fp.FPDFPageObj_SetStrokeColor(borderRect, r, g, b, a);
            fp.FPDFPageObj_SetStrokeWidth(borderRect, 2.0);
            fp.FPDFPageObj_SetFillColor(
              borderRect,
              r,
              g,
              b,
              (0.08 * a).round().clamp(1, 255),
            );
            fp.FPDFPath_SetDrawMode(
              borderRect,
              pdfium.FPDF_FILLMODE_WINDING,
              1,
            );
            if (fp.FPDFAnnot_AppendObject(annot, borderRect) == 0) {
              fp.FPDFPageObj_Destroy(borderRect);
            }
          }
          if (ann.stampShape == 'doubleBox' &&
              ann.bbox.w > 12 &&
              ann.bbox.h > 12) {
            final innerRect = fp.FPDFPageObj_CreateNewRect(
              bbLeft + ann.bbox.x + 3.0,
              bbBottom + ann.bbox.y + 3.0,
              ann.bbox.w - 6.0,
              ann.bbox.h - 6.0,
            );
            if (innerRect != nullptr) {
              fp.FPDFPageObj_SetStrokeColor(innerRect, r, g, b, a);
              fp.FPDFPageObj_SetStrokeWidth(innerRect, 1.0);
              fp.FPDFPath_SetDrawMode(innerRect, pdfium.FPDF_FILLMODE_NONE, 1);
              if (fp.FPDFAnnot_AppendObject(annot, innerRect) == 0) {
                fp.FPDFPageObj_Destroy(innerRect);
              }
            }
          }
          if (ann.label.trim().isNotEmpty) {
            final sFont = resolveFont(ann.fontFamily, ann.label);
            if (sFont != null) {
              final frame = textBlockFrame(ann.bbox, ann.rotate);
              double measureStamp(String s, double size) {
                final probe = fp.FPDFPageObj_CreateTextObj(doc, sFont, size);
                if (probe == nullptr) return s.length * size * 0.8;
                try {
                  fp.FPDFText_SetText(
                    probe,
                    _toUtf16Ptr(s, arena).cast<pdfium.FPDF_WCHAR>(),
                  );
                  final l = arena<Float>();
                  final b2 = arena<Float>();
                  final r2 = arena<Float>();
                  final t2 = arena<Float>();
                  if (fp.FPDFPageObj_GetBounds(probe, l, b2, r2, t2) != 0) {
                    return math.max(0, r2.value - l.value);
                  }
                  return s.length * size * 0.8;
                } finally {
                  fp.FPDFPageObj_Destroy(probe);
                }
              }

              final fontSize = fitStampFontSize(
                ann.label,
                frame.run,
                frame.stack,
                measureStamp,
              );
              final labelW = measureStamp(ann.label, fontSize);
              final baseline = textLocalToPdf(
                ann.bbox,
                ann.rotate,
                (frame.run - labelW) / 2,
                frame.stack / 2 + fontSize * 0.35,
              );
              final textObj = fp.FPDFPageObj_CreateTextObj(doc, sFont, fontSize);
              if (textObj != nullptr) {
                fp.FPDFText_SetText(
                  textObj,
                  _toUtf16Ptr(ann.label, arena).cast<pdfium.FPDF_WCHAR>(),
                );
                fp.FPDFPageObj_SetFillColor(textObj, r, g, b, a);
                _setTextMatrix(
                  fp,
                  textObj,
                  arena,
                  x: bbLeft + baseline.x,
                  y: bbBottom + baseline.y,
                  deg: ann.rotate.toDouble(),
                );
                if (fp.FPDFAnnot_AppendObject(annot, textObj) == 0) {
                  fp.FPDFPageObj_Destroy(textObj);
                }
              }
            }
          }
          break;

        case AnnotationKind.signature:
          for (final stroke in ann.strokeGroups) {
            if (stroke.length < 2) continue;
            final pathObj = fp.FPDFPageObj_CreateNewPath(
              bbLeft + stroke.first.x,
              bbBottom + stroke.first.y,
            );
            if (pathObj != nullptr) {
              for (var i = 1; i < stroke.length; i++) {
                fp.FPDFPath_LineTo(
                  pathObj,
                  bbLeft + stroke[i].x,
                  bbBottom + stroke[i].y,
                );
              }
              fp.FPDFPageObj_SetStrokeColor(pathObj, r, g, b, a);
              fp.FPDFPageObj_SetStrokeWidth(pathObj, ann.thickness);
              fp.FPDFPageObj_SetLineCap(pathObj, pdfium.FPDF_LINECAP_ROUND);
              fp.FPDFPath_SetDrawMode(pathObj, pdfium.FPDF_FILLMODE_NONE, 1);
              if (fp.FPDFAnnot_AppendObject(annot, pathObj) == 0) {
                fp.FPDFPageObj_Destroy(pathObj);
              }
            }
          }
          break;

        case AnnotationKind.image:
          final cacheKey = ann.imgId.isNotEmpty ? ann.imgId : ann.refPath;
          final imgInfo = decodedImages[cacheKey];
          if (imgInfo == null) break;
          using((imgArena) {
            final imgObj = fp.FPDFPageObj_NewImageObj(doc);
            if (imgObj == nullptr) return;
            final pixelPtr = imgArena<Uint8>(imgInfo.bgra.length);
            pixelPtr.asTypedList(imgInfo.bgra.length).setAll(0, imgInfo.bgra);
            final bmp = fp.FPDFBitmap_CreateEx(
              imgInfo.w,
              imgInfo.h,
              pdfium.FPDFBitmap_BGRA,
              pixelPtr.cast<Void>(),
              imgInfo.w * 4,
            );
            if (bmp == nullptr) {
              fp.FPDFPageObj_Destroy(imgObj);
              return;
            }
            var attached = false;
            try {
              final pageArr = imgArena<pdfium.FPDF_PAGE>(1);
              pageArr[0] = page;
              if (fp.FPDFImageObj_SetBitmap(pageArr, 1, imgObj, bmp) == 0) {
                return;
              }
              final rotDeg = ((ann.rotate % 360) + 360) % 360;
              final swapped = rotDeg == 90 || rotDeg == 270;
              final drawW = swapped ? ann.bbox.h : ann.bbox.w;
              final drawH = swapped ? ann.bbox.w : ann.bbox.h;
              final rad = rotDeg * math.pi / 180.0;
              final cosA = math.cos(rad);
              final sinA = math.sin(rad);
              final aCoeff = drawW * cosA;
              final bCoeff = drawW * sinA;
              final cCoeff = -drawH * sinA;
              final dCoeff = drawH * cosA;
              final cx = bbLeft + ann.bbox.x + ann.bbox.w / 2.0;
              final cy = bbBottom + ann.bbox.y + ann.bbox.h / 2.0;
              final matrix = imgArena<pdfium.FS_MATRIX>();
              matrix.ref.a = aCoeff;
              matrix.ref.b = bCoeff;
              matrix.ref.c = cCoeff;
              matrix.ref.d = dCoeff;
              matrix.ref.e = cx - 0.5 * (aCoeff + cCoeff);
              matrix.ref.f = cy - 0.5 * (bCoeff + dCoeff);
              fp.FPDFPageObj_SetMatrix(imgObj, matrix);
              attached = fp.FPDFAnnot_AppendObject(annot, imgObj) != 0;
            } finally {
              fp.FPDFBitmap_Destroy(bmp);
              if (!attached) {
                fp.FPDFPageObj_Destroy(imgObj);
              }
            }
          });
          break;
      }
    } finally {
      fp.FPDFPage_CloseAnnot(annot);
    }
  }

  static void _setTextMatrix(
    pdfium.PDFium fp,
    pdfium.FPDF_PAGEOBJECT textObj,
    Arena arena, {
    required double x,
    required double y,
    required double deg,
  }) {
    final rad = deg * math.pi / 180.0;
    final cosA = math.cos(rad);
    final sinA = math.sin(rad);
    final matrix = arena<pdfium.FS_MATRIX>();
    matrix.ref.a = cosA;
    matrix.ref.b = sinA;
    matrix.ref.c = -sinA;
    matrix.ref.d = cosA;
    matrix.ref.e = x;
    matrix.ref.f = y;
    fp.FPDFPageObj_SetMatrix(textObj, matrix);
  }

  static int _saveTmpSeq = 0;

  static bool _saveDocToFile(
    pdfium.PDFium fp,
    pdfium.FPDF_DOCUMENT doc,
    String outputPath,
    Arena arena, {
    void Function()? beforeReplace,
  }) {
    final file = File(outputPath);
    if (!file.parent.existsSync()) file.parent.createSync(recursive: true);
    final tmpPath =
        '$outputPath.${pid}_${DateTime.now().microsecondsSinceEpoch}_${_saveTmpSeq++}.tmp';
    final tmpFile = File(tmpPath);
    RandomAccessFile? raf = tmpFile.openSync(mode: FileMode.writeOnly);
    int writeBlock(
      Pointer<pdfium.FPDF_FILEWRITE> pThis,
      Pointer<Void> pData,
      int size,
    ) {
      if (size <= 0) return 1;
      try {
        raf!.writeFromSync(pData.cast<Uint8>().asTypedList(size));
        return 1;
      } catch (_) {
        return 0;
      }
    }

    final callable = _NativeFileWriteCallable.isolateLocal(
      writeBlock,
      exceptionalReturn: 0,
    );
    var saved = false;
    try {
      final fw = arena<pdfium.FPDF_FILEWRITE>();
      fw.ref.version = 1;
      fw.ref.WriteBlock = callable.nativeFunction;
      saved = fp.FPDF_SaveAsCopy(doc, fw, pdfium.FPDF_NO_INCREMENTAL) != 0;
    } finally {
      callable.close();
      try {
        raf.closeSync();
      } catch (_) {}
      raf = null;
    }

    try {
      if (!saved) return false;
      beforeReplace?.call();
      try {
        tmpFile.renameSync(outputPath);
      } catch (_) {
        tmpFile.copySync(outputPath);
      }
      return true;
    } finally {
      if (tmpFile.existsSync()) {
        try {
          tmpFile.deleteSync();
        } catch (_) {}
      }
    }
  }

  // =========================================================================
  // 页面操作（全部在 PDFium worker isolate 执行，写入到 targetPath）
  // =========================================================================

  static Future<PdfOpSaveResult> deletePages({
    required String sourcePath,
    required String targetPath,
    required List<int> pagesZeroBased,
    String? password,
  }) {
    return PdfrxEntryFunctions.instance.compute(
      (msg) => _deletePagesSync(
        msg.sourcePath,
        msg.targetPath,
        msg.pages,
        msg.password,
      ),
      (
        sourcePath: sourcePath,
        targetPath: targetPath,
        pages: pagesZeroBased,
        password: password,
      ),
    );
  }

  static PdfOpSaveResult _deletePagesSync(
    String sourcePath,
    String targetPath,
    List<int> pages,
    String? password,
  ) {
    final fp = _getPdfium();
    return using((arena) {
      final doc = fp.FPDF_LoadDocument(
        sourcePath.toNativeUtf8(allocator: arena).cast<Char>(),
        password == null
            ? nullptr.cast<Char>()
            : password.toNativeUtf8(allocator: arena).cast<Char>(),
      );
      if (doc == nullptr) {
        return const PdfOpSaveResult(ok: false, error: '无法打开文档');
      }
      try {
        final count = fp.FPDF_GetPageCount(doc);
        final targets = pages.where((p) => p >= 0 && p < count).toSet().toList()
          ..sort((a, b) => b.compareTo(a));
        if (targets.isEmpty) {
          return const PdfOpSaveResult(ok: false, error: '未指定要删除的页面');
        }
        if (targets.length >= count) {
          return const PdfOpSaveResult(ok: false, error: '不能删除全部页面');
        }
        var docClosed = false;
        try {
          for (final idx in targets) {
            fp.FPDFPage_Delete(doc, idx);
          }
          final ok = _saveDocToFile(
            fp,
            doc,
            targetPath,
            arena,
            beforeReplace: () {
              if (!docClosed) {
                fp.FPDF_CloseDocument(doc);
                docClosed = true;
              }
            },
          );
          return PdfOpSaveResult(
            ok: ok,
            error: ok ? null : '写入失败',
            pageCount: ok ? count - targets.length : 0,
          );
        } finally {
          if (!docClosed) fp.FPDF_CloseDocument(doc);
        }
      } catch (_) {
        fp.FPDF_CloseDocument(doc);
        rethrow;
      }
    });
  }

  static Future<PdfOpSaveResult> rotatePages({
    required String sourcePath,
    required String targetPath,
    required Map<int, int> deltasByPage,
    String? password,
  }) {
    return PdfrxEntryFunctions.instance.compute(
      (msg) => _rotatePagesSync(
        msg.sourcePath,
        msg.targetPath,
        msg.deltas,
        msg.password,
      ),
      (
        sourcePath: sourcePath,
        targetPath: targetPath,
        deltas: deltasByPage,
        password: password,
      ),
    );
  }

  static PdfOpSaveResult _rotatePagesSync(
    String sourcePath,
    String targetPath,
    Map<int, int> deltas,
    String? password,
  ) {
    final fp = _getPdfium();
    return using((arena) {
      final doc = fp.FPDF_LoadDocument(
        sourcePath.toNativeUtf8(allocator: arena).cast<Char>(),
        password == null
            ? nullptr.cast<Char>()
            : password.toNativeUtf8(allocator: arena).cast<Char>(),
      );
      if (doc == nullptr) {
        return const PdfOpSaveResult(ok: false, error: '无法打开文档');
      }
      var docClosed = false;
      try {
        final count = fp.FPDF_GetPageCount(doc);
        for (final entry in deltas.entries) {
          if (entry.key < 0 || entry.key >= count) continue;
          final steps = ((entry.value ~/ 90) % 4 + 4) % 4;
          if (steps == 0) continue;
          final page = fp.FPDF_LoadPage(doc, entry.key);
          if (page == nullptr) continue;
          try {
            final rawRot = fp.FPDFPage_GetRotation(page);
            final cur = rawRot < 0 ? 0 : rawRot % 4;
            fp.FPDFPage_SetRotation(page, (cur + steps) % 4);
          } finally {
            fp.FPDF_ClosePage(page);
          }
        }
        final ok = _saveDocToFile(
          fp,
          doc,
          targetPath,
          arena,
          beforeReplace: () {
            if (!docClosed) {
              fp.FPDF_CloseDocument(doc);
              docClosed = true;
            }
          },
        );
        return PdfOpSaveResult(
          ok: ok,
          error: ok ? null : '写入失败',
          pageCount: count,
        );
      } finally {
        if (!docClosed) fp.FPDF_CloseDocument(doc);
      }
    });
  }

  static Future<PdfOpSaveResult> insertBlankPage({
    required String sourcePath,
    required String targetPath,
    required int afterIndex,
    String? password,
  }) {
    return PdfrxEntryFunctions.instance.compute(
      (msg) => _insertBlankSync(
        msg.sourcePath,
        msg.targetPath,
        msg.afterIndex,
        msg.password,
      ),
      (
        sourcePath: sourcePath,
        targetPath: targetPath,
        afterIndex: afterIndex,
        password: password,
      ),
    );
  }

  static PdfOpSaveResult _insertBlankSync(
    String sourcePath,
    String targetPath,
    int afterIndex,
    String? password,
  ) {
    final fp = _getPdfium();
    return using((arena) {
      final doc = fp.FPDF_LoadDocument(
        sourcePath.toNativeUtf8(allocator: arena).cast<Char>(),
        password == null
            ? nullptr.cast<Char>()
            : password.toNativeUtf8(allocator: arena).cast<Char>(),
      );
      if (doc == nullptr) {
        return const PdfOpSaveResult(ok: false, error: '无法打开文档');
      }
      var docClosed = false;
      try {
        final count = fp.FPDF_GetPageCount(doc);
        final insertAt = (afterIndex + 1).clamp(0, count);
        final refIndex =
            (insertAt - 1).clamp(0, math.max<int>(0, count - 1)).toInt();
        var width = 595.28;
        var height = 841.89;
        if (count > 0) {
          final wPtr = arena<Double>();
          final hPtr = arena<Double>();
          if (fp.FPDF_GetPageSizeByIndex(doc, refIndex, wPtr, hPtr) != 0) {
            width = wPtr.value;
            height = hPtr.value;
          }
        }
        final newPage = fp.FPDFPage_New(doc, insertAt, width, height);
        if (newPage == nullptr) {
          return const PdfOpSaveResult(ok: false, error: '新建空白页失败');
        }
        fp.FPDFPage_GenerateContent(newPage);
        fp.FPDF_ClosePage(newPage);
        final outCount = fp.FPDF_GetPageCount(doc);
        final ok = _saveDocToFile(
          fp,
          doc,
          targetPath,
          arena,
          beforeReplace: () {
            if (!docClosed) {
              fp.FPDF_CloseDocument(doc);
              docClosed = true;
            }
          },
        );
        return PdfOpSaveResult(
          ok: ok,
          error: ok ? null : '写入失败',
          pageCount: outCount,
        );
      } finally {
        if (!docClosed) fp.FPDF_CloseDocument(doc);
      }
    });
  }

  static Future<PdfOpSaveResult> movePage({
    required String sourcePath,
    required String targetPath,
    required int fromIndex,
    required int toIndex,
    String? password,
  }) {
    return PdfrxEntryFunctions.instance.compute(
      (msg) => _movePageSync(
        msg.sourcePath,
        msg.targetPath,
        msg.fromIndex,
        msg.toIndex,
        msg.password,
      ),
      (
        sourcePath: sourcePath,
        targetPath: targetPath,
        fromIndex: fromIndex,
        toIndex: toIndex,
        password: password,
      ),
    );
  }

  static PdfOpSaveResult _movePageSync(
    String sourcePath,
    String targetPath,
    int fromIndex,
    int toIndex,
    String? password,
  ) {
    final fp = _getPdfium();
    return using((arena) {
      final doc = fp.FPDF_LoadDocument(
        sourcePath.toNativeUtf8(allocator: arena).cast<Char>(),
        password == null
            ? nullptr.cast<Char>()
            : password.toNativeUtf8(allocator: arena).cast<Char>(),
      );
      if (doc == nullptr) {
        return const PdfOpSaveResult(ok: false, error: '无法打开文档');
      }
      var docClosed = false;
      try {
        final count = fp.FPDF_GetPageCount(doc);
        if (fromIndex < 0 ||
            fromIndex >= count ||
            toIndex < 0 ||
            toIndex >= count ||
            fromIndex == toIndex) {
          return const PdfOpSaveResult(ok: false, error: '目标页位置无效');
        }
        final dest = toIndex;
        final idxPtr = arena<Int>(1);
        idxPtr[0] = fromIndex;
        if (fp.FPDF_MovePages(doc, idxPtr, 1, dest) == 0) {
          return const PdfOpSaveResult(ok: false, error: '移动页面失败');
        }
        final ok = _saveDocToFile(
          fp,
          doc,
          targetPath,
          arena,
          beforeReplace: () {
            if (!docClosed) {
              fp.FPDF_CloseDocument(doc);
              docClosed = true;
            }
          },
        );
        return PdfOpSaveResult(
          ok: ok,
          error: ok ? null : '写入失败',
          pageCount: count,
        );
      } finally {
        if (!docClosed) fp.FPDF_CloseDocument(doc);
      }
    });
  }

  static Future<PdfOpSaveResult> mergePdfs({
    required List<({String path, List<int>? pages, String? password})> specs,
    required String targetPath,
  }) {
    return PdfrxEntryFunctions.instance.compute(
      (msg) => _mergePdfsSync(msg.specs, msg.targetPath),
      (specs: specs, targetPath: targetPath),
    );
  }

  static PdfOpSaveResult _mergePdfsSync(
    List<({String path, List<int>? pages, String? password})> specs,
    String targetPath,
  ) {
    final fp = _getPdfium();
    return using((arena) {
      final outDoc = fp.FPDF_CreateNewDocument();
      if (outDoc == nullptr) {
        return const PdfOpSaveResult(ok: false, error: '无法创建输出文档');
      }
      try {
        var insertAt = 0;
        for (final spec in specs) {
          final src = fp.FPDF_LoadDocument(
            spec.path.toNativeUtf8(allocator: arena).cast<Char>(),
            spec.password == null
                ? nullptr.cast<Char>()
                : spec.password!.toNativeUtf8(allocator: arena).cast<Char>(),
          );
          if (src == nullptr) {
            return PdfOpSaveResult(
              ok: false,
              error: '无法打开待合并文件：${p.basename(spec.path)}',
            );
          }
          try {
            final srcCount = fp.FPDF_GetPageCount(src);
            final pages = spec.pages ?? List<int>.generate(srcCount, (i) => i);
            final valid =
                pages.where((idx) => idx >= 0 && idx < srcCount).toList();
            if (valid.isNotEmpty) {
              final idxPtr = arena<Int>(valid.length);
              for (var i = 0; i < valid.length; i++) {
                idxPtr[i] = valid[i];
              }
              if (fp.FPDF_ImportPagesByIndex(
                    outDoc,
                    src,
                    idxPtr,
                    valid.length,
                    insertAt,
                  ) ==
                  0) {
                return PdfOpSaveResult(
                  ok: false,
                  error: '导入页面失败：${p.basename(spec.path)}',
                );
              }
              insertAt += valid.length;
            }
          } finally {
            fp.FPDF_CloseDocument(src);
          }
        }
        final ok = _saveDocToFile(fp, outDoc, targetPath, arena);
        return PdfOpSaveResult(
          ok: ok,
          error: ok ? null : '保存合并文件失败',
          pageCount: insertAt,
        );
      } finally {
        fp.FPDF_CloseDocument(outDoc);
      }
    });
  }

  /// 提取 / 导出指定页为新 PDF
  static Future<PdfOpSaveResult> exportPdfPages({
    required String sourcePath,
    required String targetPath,
    required List<int> pagesZeroBased,
    required bool includeAnnotations,
    List<PdfAnnotationItem> annotations = const [],
    String? password,
    Map<String, Uint8List> resolvedImages = const {},
  }) async {
    final tmpExtract = p.join(
      Directory.systemTemp.path,
      'pdf_ed_ext_${DateTime.now().microsecondsSinceEpoch}.pdf',
    );
    final extRes = await PdfrxEntryFunctions.instance.compute(
      (msg) => _extractPagesRawSync(
        msg.sourcePath,
        msg.tmpExtract,
        msg.pages,
        msg.includeAnnotations,
        msg.password,
      ),
      (
        sourcePath: sourcePath,
        tmpExtract: tmpExtract,
        pages: pagesZeroBased,
        includeAnnotations: includeAnnotations,
        password: password,
      ),
    );
    if (!extRes.ok) {
      await File(tmpExtract).delete().catchError((_) => File(tmpExtract));
      return extRes;
    }

    try {
      if (!includeAnnotations) {
        final outFile = File(tmpExtract);
        final parent = File(targetPath).parent;
        if (!parent.existsSync()) parent.createSync(recursive: true);
        try {
          try {
            await outFile.rename(targetPath);
          } catch (_) {
            await outFile.copy(targetPath);
          }
          return extRes;
        } catch (e) {
          return PdfOpSaveResult(ok: false, error: '写入导出文件失败: $e');
        }
      }

      // 将当前模型中的注释按输出页序映射后写入新文件
      final pageIndexMap = <int, int>{};
      for (var i = 0; i < pagesZeroBased.length; i++) {
        pageIndexMap[pagesZeroBased[i]] = i;
      }
      final mapped = <PdfAnnotationItem>[];
      for (final ann in annotations) {
        final newPage = pageIndexMap[ann.page];
        if (newPage != null) {
          mapped.add(ann.copyWith(page: newPage));
        }
      }
      return await saveWithAnnotations(
        sourcePath: tmpExtract,
        targetPath: targetPath,
        annotations: mapped,
        resolvedImages: resolvedImages,
      );
    } finally {
      await File(tmpExtract).delete().catchError((_) => File(tmpExtract));
    }
  }

  static PdfOpSaveResult _extractPagesRawSync(
    String sourcePath,
    String targetPath,
    List<int> pages,
    bool includeAnnotations,
    String? password,
  ) {
    final fp = _getPdfium();
    return using((arena) {
      final src = fp.FPDF_LoadDocument(
        sourcePath.toNativeUtf8(allocator: arena).cast<Char>(),
        password == null
            ? nullptr.cast<Char>()
            : password.toNativeUtf8(allocator: arena).cast<Char>(),
      );
      if (src == nullptr) {
        return const PdfOpSaveResult(ok: false, error: '无法打开源文件');
      }
      final outDoc = fp.FPDF_CreateNewDocument();
      if (outDoc == nullptr) {
        fp.FPDF_CloseDocument(src);
        return const PdfOpSaveResult(ok: false, error: '无法创建导出文档');
      }
      try {
        final count = fp.FPDF_GetPageCount(src);
        final valid = pages.where((i) => i >= 0 && i < count).toList();
        if (valid.isEmpty) {
          return const PdfOpSaveResult(ok: false, error: '导出页码为空');
        }
        final idxPtr = arena<Int>(valid.length);
        for (var i = 0; i < valid.length; i++) {
          idxPtr[i] = valid[i];
        }
        if (fp.FPDF_ImportPagesByIndex(outDoc, src, idxPtr, valid.length, 0) ==
            0) {
          return const PdfOpSaveResult(ok: false, error: '提取页面失败');
        }
        if (!includeAnnotations) {
          for (var i = 0; i < valid.length; i++) {
            final pHandle = fp.FPDF_LoadPage(outDoc, i);
            if (pHandle == nullptr) continue;
            try {
              final ac = fp.FPDFPage_GetAnnotCount(pHandle);
              for (var ai = ac - 1; ai >= 0; ai--) {
                fp.FPDFPage_RemoveAnnot(pHandle, ai);
              }
              fp.FPDFPage_GenerateContent(pHandle);
            } finally {
              fp.FPDF_ClosePage(pHandle);
            }
          }
        }
        final ok = _saveDocToFile(fp, outDoc, targetPath, arena);
        return PdfOpSaveResult(
          ok: ok,
          error: ok ? null : '导出写入失败',
          pageCount: valid.length,
        );
      } finally {
        fp.FPDF_CloseDocument(outDoc);
        fp.FPDF_CloseDocument(src);
      }
    });
  }

  static Future<PdfOpSaveResult> applyPageNumbers({
    required String sourcePath,
    required String targetPath,
    required List<int> pagesZeroBased,
    required PageNumberFormat format,
    required int startNumber,
    required PageNumberPosition position,
    required double fontSize,
    required double marginPt,
    String? password,
  }) async {
    Uint8List? cjkBytes;
    if (format.needsCjk) {
      cjkBytes = await SystemFontsService.readDefaultCjkFontBytes();
      if (cjkBytes == null) {
        return const PdfOpSaveResult(
          ok: false,
          error: '系统缺少可嵌入的中文字体，无法写入中文页码格式',
        );
      }
    }
    return PdfrxEntryFunctions.instance.compute(
      (msg) => _applyPageNumbersSync(msg),
      (
        sourcePath: sourcePath,
        targetPath: targetPath,
        pages: pagesZeroBased,
        format: format,
        startNumber: startNumber,
        position: position,
        fontSize: fontSize,
        marginPt: marginPt,
        password: password,
        cjkBytes: cjkBytes,
      ),
    );
  }

  static ({double x, double y}) _visualToPdfPoint({
    required double visX,
    required double visY,
    required double rawW,
    required double rawH,
    required int pageRotSteps,
    double bbLeft = 0.0,
    double bbBottom = 0.0,
  }) {
    final (ux, uy) = switch (pageRotSteps % 4) {
      1 => (rawW - visY, visX),
      2 => (rawW - visX, rawH - visY),
      3 => (visY, rawH - visX),
      _ => (visX, visY),
    };
    return (x: bbLeft + ux, y: bbBottom + uy);
  }

  /// 为非加密 PDF 剥离已有 /PdEditorData 批注到副本，防止实时画布叠加重影。
  static Future<PdfOpSaveResult> stripPdEditorAnnotations({
    required String sourcePath,
    required String targetPath,
    String? password,
  }) =>
      PdfrxEntryFunctions.instance.compute(
        (msg) => _stripPdEditorAnnotationsSync(
          msg.sourcePath,
          msg.targetPath,
          msg.password,
        ),
        (
          sourcePath: sourcePath,
          targetPath: targetPath,
          password: password,
        ),
      );

  static PdfOpSaveResult _stripPdEditorAnnotationsSync(
    String sourcePath,
    String targetPath,
    String? password,
  ) {
    final fp = _getPdfium();
    return using((arena) {
      final doc = fp.FPDF_LoadDocument(
        sourcePath.toNativeUtf8(allocator: arena).cast<Char>(),
        password == null
            ? nullptr.cast<Char>()
            : password.toNativeUtf8(allocator: arena).cast<Char>(),
      );
      if (doc == nullptr) {
        return const PdfOpSaveResult(ok: false, error: '无法打开文档');
      }
      var docClosed = false;
      try {
        final count = fp.FPDF_GetPageCount(doc);
        final keyPtr =
            'PdEditorData'.toNativeUtf8(allocator: arena).cast<Char>();
        for (var pi = 0; pi < count; pi++) {
          final page = fp.FPDF_LoadPage(doc, pi);
          if (page == nullptr) continue;
          try {
            var changed = false;
            final existingCount = fp.FPDFPage_GetAnnotCount(page);
            for (var ai = existingCount - 1; ai >= 0; ai--) {
              final annot = fp.FPDFPage_GetAnnot(page, ai);
              if (annot == nullptr) continue;
              final hasOwn = fp.FPDFAnnot_HasKey(annot, keyPtr) != 0;
              fp.FPDFPage_CloseAnnot(annot);
              if (hasOwn) {
                fp.FPDFPage_RemoveAnnot(page, ai);
                changed = true;
              }
            }
            if (changed) {
              fp.FPDFPage_GenerateContent(page);
            }
          } finally {
            fp.FPDF_ClosePage(page);
          }
        }
        final ok = _saveDocToFile(
          fp,
          doc,
          targetPath,
          arena,
          beforeReplace: () {
            if (!docClosed) {
              fp.FPDF_CloseDocument(doc);
              docClosed = true;
            }
          },
        );
        return PdfOpSaveResult(
          ok: ok,
          error: ok ? null : '剥离批注副本失败',
          pageCount: count,
        );
      } finally {
        if (!docClosed) fp.FPDF_CloseDocument(doc);
      }
    });
  }

  static PdfOpSaveResult _applyPageNumbersSync(
    ({
      String sourcePath,
      String targetPath,
      List<int> pages,
      PageNumberFormat format,
      int startNumber,
      PageNumberPosition position,
      double fontSize,
      double marginPt,
      String? password,
      Uint8List? cjkBytes,
    }) msg,
  ) {
    final fp = _getPdfium();
    return using((arena) {
      final doc = fp.FPDF_LoadDocument(
        msg.sourcePath.toNativeUtf8(allocator: arena).cast<Char>(),
        msg.password == null
            ? nullptr.cast<Char>()
            : msg.password!.toNativeUtf8(allocator: arena).cast<Char>(),
      );
      if (doc == nullptr) {
        return const PdfOpSaveResult(ok: false, error: '无法打开文档');
      }
      pdfium.FPDF_FONT? font;
      var docClosed = false;
      try {
        final count = fp.FPDF_GetPageCount(doc);
        font = msg.cjkBytes != null
            ? _loadTtfFont(fp, doc, msg.cjkBytes!, arena)
            : fp.FPDFText_LoadStandardFont(
                doc,
                'Helvetica'.toNativeUtf8(allocator: arena).cast<Char>(),
              );
        if (font == null || font == nullptr) {
          return const PdfOpSaveResult(ok: false, error: '加载页码字体失败');
        }
        final targetPages = msg.pages.isEmpty
            ? List<int>.generate(count, (i) => i)
            : msg.pages.where((i) => i >= 0 && i < count).toList();
        final totalLabel = msg.startNumber + targetPages.length - 1;
        final wPtr = arena<Double>();
        final hPtr = arena<Double>();
        final bboxPtr = arena<pdfium.FS_RECTF>();

        for (var idx = 0; idx < targetPages.length; idx++) {
          final pi = targetPages[idx];
          if (fp.FPDF_GetPageSizeByIndex(doc, pi, wPtr, hPtr) == 0) continue;
          final visW = wPtr.value;
          final visH = hPtr.value;
          final page = fp.FPDF_LoadPage(doc, pi);
          if (page == nullptr) continue;
          try {
            final rawRot = fp.FPDFPage_GetRotation(page);
            final pageRot = rawRot < 0 ? 0 : rawRot % 4;
            var bbLeft = 0.0;
            var bbBottom = 0.0;
            var rawW = pageRot.isOdd ? visH : visW;
            var rawH = pageRot.isOdd ? visW : visH;
            if (fp.FPDF_GetPageBoundingBox(page, bboxPtr) != 0) {
              bbLeft = bboxPtr.ref.left;
              bbBottom = bboxPtr.ref.bottom;
              final bw = bboxPtr.ref.right - bboxPtr.ref.left;
              final bh = bboxPtr.ref.top - bboxPtr.ref.bottom;
              if (bw > 0 && bh > 0) {
                rawW = bw;
                rawH = bh;
              }
            }
            final effVisW = pageRot.isOdd ? rawH : rawW;
            final effVisH = pageRot.isOdd ? rawW : rawH;
            final label =
                msg.format.format(msg.startNumber + idx, totalLabel);
            final textObj =
                fp.FPDFPageObj_CreateTextObj(doc, font, msg.fontSize);
            if (textObj == nullptr) continue;
            fp.FPDFText_SetText(
              textObj,
              _toUtf16Ptr(label, arena).cast<pdfium.FPDF_WCHAR>(),
            );
            fp.FPDFPageObj_SetFillColor(textObj, 33, 37, 41, 255);
            final l = arena<Float>();
            final b = arena<Float>();
            final r = arena<Float>();
            final t = arena<Float>();
            var textW = label.length * msg.fontSize * 0.55;
            if (fp.FPDFPageObj_GetBounds(textObj, l, b, r, t) != 0) {
              textW = math.max(0, r.value - l.value);
            }
            final vx = switch (msg.position) {
              PageNumberPosition.bottomCenter ||
              PageNumberPosition.topCenter =>
                (effVisW - textW) / 2,
              PageNumberPosition.bottomRight ||
              PageNumberPosition.topRight =>
                math.max(msg.marginPt, effVisW - msg.marginPt - textW),
            };
            final vy = switch (msg.position) {
              PageNumberPosition.bottomCenter ||
              PageNumberPosition.bottomRight =>
                msg.marginPt,
              PageNumberPosition.topCenter ||
              PageNumberPosition.topRight =>
                math.max(msg.marginPt, effVisH - msg.marginPt - msg.fontSize),
            };
            final pt = _visualToPdfPoint(
              visX: vx,
              visY: vy,
              rawW: rawW,
              rawH: rawH,
              pageRotSteps: pageRot,
              bbLeft: bbLeft,
              bbBottom: bbBottom,
            );
            _setTextMatrix(
              fp,
              textObj,
              arena,
              x: pt.x,
              y: pt.y,
              deg: pageRot * 90.0,
            );
            fp.FPDFPage_InsertObject(page, textObj);
            fp.FPDFPage_GenerateContent(page);
          } finally {
            fp.FPDF_ClosePage(page);
          }
        }
        final ok = _saveDocToFile(
          fp,
          doc,
          msg.targetPath,
          arena,
          beforeReplace: () {
            if (font != null && font != nullptr) {
              fp.FPDFFont_Close(font!);
              font = null;
            }
            if (!docClosed) {
              fp.FPDF_CloseDocument(doc);
              docClosed = true;
            }
          },
        );
        return PdfOpSaveResult(
          ok: ok,
          error: ok ? null : '写入页码失败',
          pageCount: count,
        );
      } finally {
        if (font != null && font != nullptr) fp.FPDFFont_Close(font!);
        if (!docClosed) fp.FPDF_CloseDocument(doc);
      }
    });
  }

  static Future<PdfOpSaveResult> applyWatermark({
    required String sourcePath,
    required String targetPath,
    required List<int> pagesZeroBased,
    required String text,
    required double fontSize,
    required double opacity,
    required double rotationDeg,
    required bool tile,
    required String colorHex,
    Uint8List? imageBytes,
    double imageScale = 0.25,
    double? spacingX,
    double? spacingY,
    String? password,
  }) async {
    Uint8List? cjkBytes;
    if (imageBytes == null && RegExp(r'[^\x00-\x7F]').hasMatch(text)) {
      cjkBytes = await SystemFontsService.readDefaultCjkFontBytes();
      if (cjkBytes == null) {
        return const PdfOpSaveResult(
          ok: false,
          error: '系统缺少可嵌入的中文字体，无法写入中文水印',
        );
      }
    }
    return PdfrxEntryFunctions.instance.compute(
      (msg) => _applyWatermarkSync(msg),
      (
        sourcePath: sourcePath,
        targetPath: targetPath,
        pages: pagesZeroBased,
        text: text,
        fontSize: fontSize,
        opacity: opacity,
        rotationDeg: rotationDeg,
        tile: tile,
        colorHex: colorHex,
        imageBytes: imageBytes,
        imageScale: imageScale,
        spacingX: spacingX,
        spacingY: spacingY,
        password: password,
        cjkBytes: cjkBytes,
      ),
    );
  }

  static PdfOpSaveResult _applyWatermarkSync(
    ({
      String sourcePath,
      String targetPath,
      List<int> pages,
      String text,
      double fontSize,
      double opacity,
      double rotationDeg,
      bool tile,
      String colorHex,
      Uint8List? imageBytes,
      double imageScale,
      double? spacingX,
      double? spacingY,
      String? password,
      Uint8List? cjkBytes,
    }) msg,
  ) {
    final fp = _getPdfium();
    return using((arena) {
      final doc = fp.FPDF_LoadDocument(
        msg.sourcePath.toNativeUtf8(allocator: arena).cast<Char>(),
        msg.password == null
            ? nullptr.cast<Char>()
            : msg.password!.toNativeUtf8(allocator: arena).cast<Char>(),
      );
      if (doc == nullptr) {
        return const PdfOpSaveResult(ok: false, error: '无法打开文档');
      }
      pdfium.FPDF_FONT? font;
      try {
        final count = fp.FPDF_GetPageCount(doc);
        Uint8List? logoBgra;
        var logoW = 0;
        var logoH = 0;
        if (msg.imageBytes != null) {
          final decoded = img.decodeImage(msg.imageBytes!);
          if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
            return const PdfOpSaveResult(ok: false, error: '无法解码水印图片');
          }
          logoW = decoded.width;
          logoH = decoded.height;
          final out = Uint8List(logoW * logoH * 4);
          var off = 0;
          for (var y = 0; y < logoH; y++) {
            for (var x = 0; x < logoW; x++) {
              final px = decoded.getPixel(x, y);
              out[off++] = px.b.toInt().clamp(0, 255);
              out[off++] = px.g.toInt().clamp(0, 255);
              out[off++] = px.r.toInt().clamp(0, 255);
              out[off++] =
                  (px.a.toDouble() * msg.opacity).round().clamp(0, 255);
            }
          }
          logoBgra = out;
        } else {
          font = msg.cjkBytes != null
              ? _loadTtfFont(fp, doc, msg.cjkBytes!, arena)
              : fp.FPDFText_LoadStandardFont(
                  doc,
                  'Helvetica'.toNativeUtf8(allocator: arena).cast<Char>(),
                );
          if (font == null || font == nullptr) {
            return const PdfOpSaveResult(ok: false, error: '加载水印字体失败');
          }
        }
        final col = hexToColor(msg.colorHex);
        final r = (col.r * 255).round().clamp(0, 255);
        final g = (col.g * 255).round().clamp(0, 255);
        final b = (col.b * 255).round().clamp(0, 255);
        final a = (msg.opacity * 255).round().clamp(1, 255);

        // 测量一次文字尺寸
        var textW = msg.text.length * msg.fontSize * 0.6;
        if (font != null) {
          final probe = fp.FPDFPageObj_CreateTextObj(doc, font, msg.fontSize);
          if (probe != nullptr) {
            fp.FPDFText_SetText(
              probe,
              _toUtf16Ptr(msg.text, arena).cast<pdfium.FPDF_WCHAR>(),
            );
            final l = arena<Float>();
            final b2 = arena<Float>();
            final r2 = arena<Float>();
            final t2 = arena<Float>();
            if (fp.FPDFPageObj_GetBounds(probe, l, b2, r2, t2) != 0) {
              textW = math.max(8, r2.value - l.value);
            }
            fp.FPDFPageObj_Destroy(probe);
          }
        }

        final targetPages = msg.pages.isEmpty
            ? List<int>.generate(count, (i) => i)
            : msg.pages.where((i) => i >= 0 && i < count).toList();
        final wPtr = arena<Double>();
        final hPtr = arena<Double>();
        final bboxPtr = arena<pdfium.FS_RECTF>();

        for (final pi in targetPages) {
          if (fp.FPDF_GetPageSizeByIndex(doc, pi, wPtr, hPtr) == 0) continue;
          final visW = wPtr.value;
          final visH = hPtr.value;
          final page = fp.FPDF_LoadPage(doc, pi);
          if (page == nullptr) continue;
          try {
            final rawRot = fp.FPDFPage_GetRotation(page);
            final pageRot = rawRot < 0 ? 0 : rawRot % 4;
            var bbLeft = 0.0;
            var bbBottom = 0.0;
            var rawW = pageRot.isOdd ? visH : visW;
            var rawH = pageRot.isOdd ? visW : visH;
            if (fp.FPDF_GetPageBoundingBox(page, bboxPtr) != 0) {
              bbLeft = bboxPtr.ref.left;
              bbBottom = bboxPtr.ref.bottom;
              final bw = bboxPtr.ref.right - bboxPtr.ref.left;
              final bh = bboxPtr.ref.top - bboxPtr.ref.bottom;
              if (bw > 0 && bh > 0) {
                rawW = bw;
                rawH = bh;
              }
            }
            final effVisW = pageRot.isOdd ? rawH : rawW;
            final effVisH = pageRot.isOdd ? rawW : rawH;
            final rad = (msg.rotationDeg + pageRot * 90.0) * math.pi / 180.0;
            final cosA = math.cos(rad);
            final sinA = math.sin(rad);

            var wmW = textW;
            var wmH = msg.fontSize;
            if (logoBgra != null) {
              wmW = (effVisW * msg.imageScale).clamp(24.0, effVisW * 0.9);
              wmH = wmW * (logoH / math.max(logoW, 1));
            }
            final spots = watermarkPlacements(
              pageWidth: effVisW,
              pageHeight: effVisH,
              textWidth: wmW,
              textHeight: wmH,
              tile: msg.tile,
              spacingX: msg.spacingX,
              spacingY: msg.spacingY,
            );
            for (final spot in spots) {
              final centerPdf = _visualToPdfPoint(
                visX: spot.x,
                visY: spot.y,
                rawW: rawW,
                rawH: rawH,
                pageRotSteps: pageRot,
                bbLeft: bbLeft,
                bbBottom: bbBottom,
              );
              final bgra = logoBgra;
              if (bgra != null) {
                using((wmArena) {
                  final imgObj = fp.FPDFPageObj_NewImageObj(doc);
                  if (imgObj == nullptr) return;
                  final pxPtr = wmArena<Uint8>(bgra.length);
                  pxPtr.asTypedList(bgra.length).setAll(0, bgra);
                  final bmp = fp.FPDFBitmap_CreateEx(
                    logoW,
                    logoH,
                    pdfium.FPDFBitmap_BGRA,
                    pxPtr.cast<Void>(),
                    logoW * 4,
                  );
                  if (bmp == nullptr) {
                    fp.FPDFPageObj_Destroy(imgObj);
                    return;
                  }
                  var inserted = false;
                  try {
                    final pageArr = wmArena<pdfium.FPDF_PAGE>(1);
                    pageArr[0] = page;
                    if (fp.FPDFImageObj_SetBitmap(pageArr, 1, imgObj, bmp) == 0) {
                      return;
                    }
                    final aCoeff = wmW * cosA;
                    final bCoeff = wmW * sinA;
                    final cCoeff = -wmH * sinA;
                    final dCoeff = wmH * cosA;
                    final matrix = wmArena<pdfium.FS_MATRIX>();
                    matrix.ref.a = aCoeff;
                    matrix.ref.b = bCoeff;
                    matrix.ref.c = cCoeff;
                    matrix.ref.d = dCoeff;
                    matrix.ref.e = centerPdf.x - 0.5 * (aCoeff + cCoeff);
                    matrix.ref.f = centerPdf.y - 0.5 * (bCoeff + dCoeff);
                    fp.FPDFPageObj_SetMatrix(imgObj, matrix);
                    fp.FPDFPage_InsertObject(page, imgObj);
                    inserted = true;
                  } finally {
                    fp.FPDFBitmap_Destroy(bmp);
                    if (!inserted) {
                      fp.FPDFPageObj_Destroy(imgObj);
                    }
                  }
                });
              } else {
                final textObj =
                    fp.FPDFPageObj_CreateTextObj(doc, font!, msg.fontSize);
                if (textObj == nullptr) continue;
                fp.FPDFText_SetText(
                  textObj,
                  _toUtf16Ptr(msg.text, arena).cast<pdfium.FPDF_WCHAR>(),
                );
                fp.FPDFPageObj_SetFillColor(textObj, r, g, b, a);
                // 围绕中心旋转再平移到映射后的 PDF 坐标
                final cx = textW / 2;
                final cy = msg.fontSize * 0.35;
                final e = centerPdf.x - (cx * cosA - cy * sinA);
                final f = centerPdf.y - (cx * sinA + cy * cosA);
                final matrix = arena<pdfium.FS_MATRIX>();
                matrix.ref.a = cosA;
                matrix.ref.b = sinA;
                matrix.ref.c = -sinA;
                matrix.ref.d = cosA;
                matrix.ref.e = e;
                matrix.ref.f = f;
                fp.FPDFPageObj_SetMatrix(textObj, matrix);
                fp.FPDFPage_InsertObject(page, textObj);
              }
            }
            fp.FPDFPage_GenerateContent(page);
          } finally {
            fp.FPDF_ClosePage(page);
          }
        }
        final ok = _saveDocToFile(fp, doc, msg.targetPath, arena);
        return PdfOpSaveResult(
          ok: ok,
          error: ok ? null : '写入水印失败',
          pageCount: count,
        );
      } finally {
        if (font != null && font != nullptr) fp.FPDFFont_Close(font);
        fp.FPDF_CloseDocument(doc);
      }
    });
  }

  static Future<PdfOpSaveResult> cropPages({
    required String sourcePath,
    required String targetPath,
    required List<({int pageIndex, double left, double bottom, double right, double top})>
        crops,
    String? password,
  }) =>
      PdfrxEntryFunctions.instance.compute(
        (msg) => _cropPagesSync(msg),
        (sourcePath: sourcePath, targetPath: targetPath, crops: crops, password: password),
      );

  static PdfOpSaveResult _cropPagesSync(
    ({
      String sourcePath,
      String targetPath,
      List<({int pageIndex, double left, double bottom, double right, double top})>
          crops,
      String? password,
    }) msg,
  ) {
    final fp = _getPdfium();
    return using((arena) {
      final doc = fp.FPDF_LoadDocument(
        msg.sourcePath.toNativeUtf8(allocator: arena).cast<Char>(),
        msg.password == null
            ? nullptr.cast<Char>()
            : msg.password!.toNativeUtf8(allocator: arena).cast<Char>(),
      );
      if (doc == nullptr) {
        return const PdfOpSaveResult(ok: false, error: '无法打开文档');
      }
      var docClosed = false;
      try {
        final count = fp.FPDF_GetPageCount(doc);
        final ml = arena<Float>();
        final mb = arena<Float>();
        final mr = arena<Float>();
        final mt = arena<Float>();

        for (final c in msg.crops) {
          if (c.pageIndex < 0 || c.pageIndex >= count) continue;
          final page = fp.FPDF_LoadPage(doc, c.pageIndex);
          if (page == nullptr) continue;
          try {
            double minX = 0, minY = 0;
            double maxX = fp.FPDF_GetPageWidth(page);
            double maxY = fp.FPDF_GetPageHeight(page);
            if (fp.FPDFPage_GetMediaBox(page, ml, mb, mr, mt) != 0) {
              minX = ml.value;
              minY = mb.value;
              maxX = mr.value;
              maxY = mt.value;
            }
            final cl = c.left.clamp(minX, maxX - 12.0).toDouble();
            final cb = c.bottom.clamp(minY, maxY - 12.0).toDouble();
            final cr = c.right.clamp(cl + 12.0, maxX).toDouble();
            final ct = c.top.clamp(cb + 12.0, maxY).toDouble();
            fp.FPDFPage_SetCropBox(page, cl, cb, cr, ct);
          } finally {
            fp.FPDF_ClosePage(page);
          }
        }

        final ok = _saveDocToFile(
          fp,
          doc,
          msg.targetPath,
          arena,
          beforeReplace: () {
            if (!docClosed) {
              fp.FPDF_CloseDocument(doc);
              docClosed = true;
            }
          },
        );
        return PdfOpSaveResult(
          ok: ok,
          error: ok ? null : '写入裁剪结果失败',
          pageCount: count,
        );
      } finally {
        if (!docClosed) fp.FPDF_CloseDocument(doc);
      }
    });
  }

  /// 读取页面 MediaBox 与当前 CropBox（供裁剪对话框显示边距/尺寸）
  static Future<
      Map<
          int,
          ({
            double mediaLeft,
            double mediaBottom,
            double mediaRight,
            double mediaTop,
            double cropLeft,
            double cropBottom,
            double cropRight,
            double cropTop,
          })>> getPageBoxes({
    required String sourcePath,
    required List<int> pagesZeroBased,
    String? password,
  }) =>
      PdfrxEntryFunctions.instance.compute(
        (msg) => _getPageBoxesSync(msg.sourcePath, msg.pages, msg.password),
        (sourcePath: sourcePath, pages: pagesZeroBased, password: password),
      );

  static Map<
      int,
      ({
        double mediaLeft,
        double mediaBottom,
        double mediaRight,
        double mediaTop,
        double cropLeft,
        double cropBottom,
        double cropRight,
        double cropTop,
      })> _getPageBoxesSync(
    String sourcePath,
    List<int> pagesZeroBased,
    String? password,
  ) {
    final fp = _getPdfium();
    final out = <
        int,
        ({
          double mediaLeft,
          double mediaBottom,
          double mediaRight,
          double mediaTop,
          double cropLeft,
          double cropBottom,
          double cropRight,
          double cropTop,
        })>{};
    return using((arena) {
      final doc = fp.FPDF_LoadDocument(
        sourcePath.toNativeUtf8(allocator: arena).cast<Char>(),
        password == null
            ? nullptr.cast<Char>()
            : password.toNativeUtf8(allocator: arena).cast<Char>(),
      );
      if (doc == nullptr) return out;
      try {
        final count = fp.FPDF_GetPageCount(doc);
        final ml = arena<Float>();
        final mb = arena<Float>();
        final mr = arena<Float>();
        final mt = arena<Float>();
        for (final pi in pagesZeroBased) {
          if (pi < 0 || pi >= count) continue;
          final page = fp.FPDF_LoadPage(doc, pi);
          if (page == nullptr) continue;
          try {
            double mediaL = 0, mediaB = 0;
            double mediaR = fp.FPDF_GetPageWidth(page);
            double mediaT = fp.FPDF_GetPageHeight(page);
            if (fp.FPDFPage_GetMediaBox(page, ml, mb, mr, mt) != 0) {
              mediaL = ml.value;
              mediaB = mb.value;
              mediaR = mr.value;
              mediaT = mt.value;
            }
            var cropL = mediaL, cropB = mediaB, cropR = mediaR, cropT = mediaT;
            if (fp.FPDFPage_GetCropBox(page, ml, mb, mr, mt) != 0) {
              cropL = ml.value;
              cropB = mb.value;
              cropR = mr.value;
              cropT = mt.value;
            }
            out[pi] = (
              mediaLeft: mediaL,
              mediaBottom: mediaB,
              mediaRight: mediaR,
              mediaTop: mediaT,
              cropLeft: cropL,
              cropBottom: cropB,
              cropRight: cropR,
              cropTop: cropT,
            );
          } finally {
            fp.FPDF_ClosePage(page);
          }
        }
        return out;
      } finally {
        fp.FPDF_CloseDocument(doc);
      }
    });
  }

  /// 一键智能检测白边并返回建议裁剪盒
  static Future<
          Map<int, ({double left, double bottom, double right, double top})>>
      autoDetectWhiteCropBoxes({
    required String sourcePath,
    required List<int> pagesZeroBased,
    double paddingPt = 8.0,
    String? password,
  }) =>
          PdfrxEntryFunctions.instance.compute(
            (msg) => _autoDetectWhiteCropBoxesSync(
              msg.sourcePath,
              msg.pages,
              msg.paddingPt,
              msg.password,
            ),
            (
              sourcePath: sourcePath,
              pages: pagesZeroBased,
              paddingPt: paddingPt,
              password: password,
            ),
          );

  static Map<int, ({double left, double bottom, double right, double top})>
      _autoDetectWhiteCropBoxesSync(
    String sourcePath,
    List<int> pagesZeroBased,
    double paddingPt,
    String? password,
  ) {
    final fp = _getPdfium();
    final out =
        <int, ({double left, double bottom, double right, double top})>{};
    return using((arena) {
      final doc = fp.FPDF_LoadDocument(
        sourcePath.toNativeUtf8(allocator: arena).cast<Char>(),
        password == null
            ? nullptr.cast<Char>()
            : password.toNativeUtf8(allocator: arena).cast<Char>(),
      );
      if (doc == nullptr) return out;
      try {
        final count = fp.FPDF_GetPageCount(doc);
        final ml = arena<Float>();
        final mb = arena<Float>();
        final mr = arena<Float>();
        final mt = arena<Float>();

        for (final pi in pagesZeroBased) {
          if (pi < 0 || pi >= count) continue;
          final page = fp.FPDF_LoadPage(doc, pi);
          if (page == nullptr) continue;
          try {
            double mediaL = 0, mediaB = 0;
            double mediaR = fp.FPDF_GetPageWidth(page);
            double mediaT = fp.FPDF_GetPageHeight(page);
            if (fp.FPDFPage_GetMediaBox(page, ml, mb, mr, mt) != 0) {
              mediaL = ml.value;
              mediaB = mb.value;
              mediaR = mr.value;
              mediaT = mt.value;
            }
            final mw = math.max(1.0, mediaR - mediaL);
            final mh = math.max(1.0, mediaT - mediaB);
            final bmpW = mw.round().clamp(64, 900);
            final bmpH = mh.round().clamp(64, 1200);
            final bmp = fp.FPDFBitmap_Create(bmpW, bmpH, 0);
            if (bmp == nullptr) continue;
            try {
              fp.FPDFBitmap_FillRect(bmp, 0, 0, bmpW, bmpH, 0xFFFFFFFF);
              fp.FPDF_RenderPageBitmap(bmp, page, 0, 0, bmpW, bmpH, 0, 0);
              final bufPtr = fp.FPDFBitmap_GetBuffer(bmp).cast<Uint8>();
              final stride = fp.FPDFBitmap_GetStride(bmp);
              var minX = bmpW;
              var maxX = -1;
              var minY = bmpH;
              var maxY = -1;
              for (var y = 0; y < bmpH; y++) {
                final row = bufPtr.asTypedList(stride * bmpH);
                final rowOff = y * stride;
                for (var x = 0; x < bmpW; x++) {
                  final off = rowOff + x * 4;
                  final b = row[off];
                  final g = row[off + 1];
                  final r = row[off + 2];
                  if (r < 245 || g < 245 || b < 245) {
                    if (x < minX) minX = x;
                    if (x > maxX) maxX = x;
                    if (y < minY) minY = y;
                    if (y > maxY) maxY = y;
                  }
                }
              }
              if (maxX < minX || maxY < minY) continue;
              final cl = (mediaL + (minX / bmpW) * mw - paddingPt)
                  .clamp(mediaL, mediaR - 12.0)
                  .toDouble();
              final cr = (mediaL + ((maxX + 1) / bmpW) * mw + paddingPt)
                  .clamp(cl + 12.0, mediaR)
                  .toDouble();
              final ct = (mediaT - (minY / bmpH) * mh + paddingPt)
                  .clamp(mediaB + 12.0, mediaT)
                  .toDouble();
              final cb = (mediaT - ((maxY + 1) / bmpH) * mh - paddingPt)
                  .clamp(mediaB, ct - 12.0)
                  .toDouble();
              out[pi] = (left: cl, bottom: cb, right: cr, top: ct);
            } finally {
              fp.FPDFBitmap_Destroy(bmp);
            }
          } finally {
            fp.FPDF_ClosePage(page);
          }
        }
        return out;
      } finally {
        fp.FPDF_CloseDocument(doc);
      }
    });
  }

  /// 页面重排 / 倒序 / 复制所选页（按指定 0-based 页面顺序重建文档）
  static Future<PdfOpSaveResult> rebuildPagesInOrder({
    required String sourcePath,
    required String targetPath,
    required List<int> pageOrderZeroBased,
    String? password,
  }) =>
      PdfrxEntryFunctions.instance.compute(
        (msg) => _rebuildPagesInOrderSync(
          msg.sourcePath,
          msg.targetPath,
          msg.order,
          msg.password,
        ),
        (
          sourcePath: sourcePath,
          targetPath: targetPath,
          order: pageOrderZeroBased,
          password: password,
        ),
      );

  static PdfOpSaveResult _rebuildPagesInOrderSync(
    String sourcePath,
    String targetPath,
    List<int> pageOrder,
    String? password,
  ) {
    if (pageOrder.isEmpty) {
      return const PdfOpSaveResult(ok: false, error: '目标页码序列为空');
    }
    final fp = _getPdfium();
    return using((arena) {
      final src = fp.FPDF_LoadDocument(
        sourcePath.toNativeUtf8(allocator: arena).cast<Char>(),
        password == null
            ? nullptr.cast<Char>()
            : password.toNativeUtf8(allocator: arena).cast<Char>(),
      );
      if (src == nullptr) {
        return const PdfOpSaveResult(ok: false, error: '无法打开源文件');
      }
      final outDoc = fp.FPDF_CreateNewDocument();
      if (outDoc == nullptr) {
        fp.FPDF_CloseDocument(src);
        return const PdfOpSaveResult(ok: false, error: '无法创建目标文档');
      }
      var closedOut = false;
      var closedSrc = false;
      try {
        final count = fp.FPDF_GetPageCount(src);
        final valid = pageOrder.where((i) => i >= 0 && i < count).toList();
        if (valid.isEmpty) {
          return const PdfOpSaveResult(ok: false, error: '没有有效页码');
        }
        final hasDupes = valid.toSet().length != valid.length;
        if (!hasDupes) {
          final idxPtr = arena<Int>(valid.length);
          for (var i = 0; i < valid.length; i++) {
            idxPtr[i] = valid[i];
          }
          if (fp.FPDF_ImportPagesByIndex(outDoc, src, idxPtr, valid.length, 0) ==
              0) {
            return const PdfOpSaveResult(ok: false, error: '重组页面失败');
          }
        } else {
          final one = arena<Int>(1);
          for (var outIdx = 0; outIdx < valid.length; outIdx++) {
            one[0] = valid[outIdx];
            if (fp.FPDF_ImportPagesByIndex(outDoc, src, one, 1, outIdx) == 0) {
              return const PdfOpSaveResult(ok: false, error: '复制页面失败');
            }
          }
        }
        final ok = _saveDocToFile(
          fp,
          outDoc,
          targetPath,
          arena,
          beforeReplace: () {
            if (!closedSrc) {
              fp.FPDF_CloseDocument(src);
              closedSrc = true;
            }
            if (!closedOut) {
              fp.FPDF_CloseDocument(outDoc);
              closedOut = true;
            }
          },
        );
        return PdfOpSaveResult(
          ok: ok,
          error: ok ? null : '保存重组文档失败',
          pageCount: valid.length,
        );
      } finally {
        if (!closedOut) fp.FPDF_CloseDocument(outDoc);
        if (!closedSrc) fp.FPDF_CloseDocument(src);
      }
    });
  }

  /// 提取指定页纯文本（供 TXT 导出）
  static Future<String?> extractTextForPages({
    required String sourcePath,
    required List<int> pagesZeroBased,
    String? password,
  }) =>
      PdfrxEntryFunctions.instance.compute(
        (msg) => _extractTextForPagesSync(msg.sourcePath, msg.pages, msg.password),
        (sourcePath: sourcePath, pages: pagesZeroBased, password: password),
      );

  static String? _extractTextForPagesSync(
    String sourcePath,
    List<int> pagesZeroBased,
    String? password,
  ) {
    final fp = _getPdfium();
    return using((arena) {
      final doc = fp.FPDF_LoadDocument(
        sourcePath.toNativeUtf8(allocator: arena).cast<Char>(),
        password == null
            ? nullptr.cast<Char>()
            : password.toNativeUtf8(allocator: arena).cast<Char>(),
      );
      if (doc == nullptr) return null;
      try {
        final count = fp.FPDF_GetPageCount(doc);
        final buf = StringBuffer();
        for (final pi in pagesZeroBased) {
          if (pi < 0 || pi >= count) continue;
          final page = fp.FPDF_LoadPage(doc, pi);
          if (page == nullptr) continue;
          try {
            final textPage = fp.FPDFText_LoadPage(page);
            if (textPage == nullptr) continue;
            try {
              final chars = fp.FPDFText_CountChars(textPage);
              buf.writeln('===== 第 ${pi + 1} 页 =====');
              final pageBuf = StringBuffer();
              for (var ci = 0; ci < chars; ci++) {
                final u = fp.FPDFText_GetUnicode(textPage, ci);
                if (u == 0 || u == 0x0D) continue;
                pageBuf.writeCharCode(u);
              }
              buf.writeln(pageBuf.toString().trimRight());
              buf.writeln();
            } finally {
              fp.FPDFText_ClosePage(textPage);
            }
          } finally {
            fp.FPDF_ClosePage(page);
          }
        }
        return buf.toString();
      } finally {
        fp.FPDF_CloseDocument(doc);
      }
    });
  }

  /// 批量拆分（在 chunk 边界检查 isCancelled）
  static Future<List<SplitTaskOutcome>> splitBatch({
    required List<SplitTaskInput> tasks,
    required String? outputDir,
    required bool includeAnnotations,
    Map<String, Uint8List> resolvedImages = const {},
    void Function(int processedFiles, int totalFiles, int outputCount)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final results = <SplitTaskOutcome>[];
    var processed = 0;
    var outputs = 0;
    for (final task in tasks) {
      if (isCancelled?.call() ?? false) break;
      final dir = outputDir ?? p.dirname(task.path);
      final rawStem =
          (task.outputStem != null && task.outputStem!.trim().isNotEmpty)
              ? task.outputStem!.trim()
              : p.basenameWithoutExtension(task.path);
      final stem = rawStem.isEmpty ? 'document' : rawStem;
      final written = <String>[];
      String? taskErr;

      var taskAnnotations = task.annotations ?? const <PdfAnnotationItem>[];
      if (includeAnnotations && !task.isCurrentDoc) {
        final inspected = await inspectDocument(
          task.path,
          password: task.password,
        );
        taskAnnotations = inspected.annotations;
      }

      for (var ci = 0; ci < task.chunks.length; ci++) {
        if (isCancelled?.call() ?? false) break;
        final chunk = task.chunks[ci];
        final rawLabel = (task.chunkLabels != null && ci < task.chunkLabels!.length)
            ? (task.chunkLabels![ci] ?? '')
            : '';
        final safeLabel = rawLabel
            .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]+'), '_')
            .trim();
        final tpl = (task.fileNameTemplate != null &&
                task.fileNameTemplate!.trim().isNotEmpty)
            ? task.fileNameTemplate!.trim()
            : '{name}-{index}';
        var outName = tpl
            .replaceAll('{name}', stem)
            .replaceAll('{index}', '${ci + 1}')
            .replaceAll(
              '{bookmark}',
              safeLabel.isEmpty ? 'sec${ci + 1}' : safeLabel,
            );
        if (!outName.toLowerCase().endsWith('.pdf')) {
          outName = '$outName.pdf';
        }
        final target = _uniqueFilePath(dir, outName);
        final res = await exportPdfPages(
          sourcePath: task.path,
          targetPath: target,
          pagesZeroBased: chunk,
          includeAnnotations: includeAnnotations,
          annotations: taskAnnotations,
          password: task.password,
          resolvedImages: resolvedImages,
        );
        if (!res.ok) {
          taskErr = res.error ?? '拆分失败';
          break;
        }
        written.add(target);
        outputs++;
        onProgress?.call(processed + 1, tasks.length, outputs);
      }

      if (taskErr != null && written.isEmpty) {
        results.add(SplitTaskOutcome(path: task.path, ok: false, error: taskErr));
      } else {
        results.add(SplitTaskOutcome(
          path: task.path,
          ok: taskErr == null,
          outputs: written,
          error: taskErr,
        ));
      }
      processed++;
    }
    return results;
  }

  static String _uniqueFilePath(String dir, String baseFileName) {
    final ext = p.extension(baseFileName);
    final stem = p.basenameWithoutExtension(baseFileName);
    var candidate = p.join(dir, baseFileName);
    var idx = 1;
    while (File(candidate).existsSync()) {
      candidate = p.join(dir, '$stem-$idx$ext');
      idx++;
    }
    return candidate;
  }

  /// 为「统一页面方向」提取每页文字主方向角（0/90/180/270，或 null）
  static Future<List<int?>> detectAllPageTextAngles(
    String filePath, {
    String? password,
  }) {
    return PdfrxEntryFunctions.instance.compute(
      (msg) => _detectTextAnglesSync(msg.path, msg.password),
      (path: filePath, password: password),
    );
  }

  static List<int?> _detectTextAnglesSync(String filePath, String? password) {
    final fp = _getPdfium();
    return using((arena) {
      final doc = fp.FPDF_LoadDocument(
        filePath.toNativeUtf8(allocator: arena).cast<Char>(),
        password == null
            ? nullptr.cast<Char>()
            : password.toNativeUtf8(allocator: arena).cast<Char>(),
      );
      if (doc == nullptr) return const [];
      try {
        final count = fp.FPDF_GetPageCount(doc);
        final out = <int?>[];
        for (var i = 0; i < count; i++) {
          final page = fp.FPDF_LoadPage(doc, i);
          if (page == nullptr) {
            out.add(null);
            continue;
          }
          try {
            final pageRot = (fp.FPDFPage_GetRotation(page) % 4) * 90;
            final textPage = fp.FPDFText_LoadPage(page);
            if (textPage == nullptr) {
              out.add(null);
              continue;
            }
            try {
              final charCount = fp.FPDFText_CountChars(textPage);
              if (charCount < 2) {
                out.add(null);
                continue;
              }
              final tally = <int, int>{};
              final step = charCount > 400 ? (charCount ~/ 400) : 1;
              for (var ci = 0; ci < charCount; ci += step) {
                final ch = fp.FPDFText_GetUnicode(textPage, ci);
                if (ch <= 0x20) continue;
                final rad = fp.FPDFText_GetCharAngle(textPage, ci);
                // PDFium char angle 是逆时针弧度，转成顺时针页面方向
                final degCw = -(rad * 180.0 / math.pi);
                final snapped = _normalizeRightAngle(degCw);
                if (snapped == null) continue;
                tally[snapped] = (tally[snapped] ?? 0) + 1;
              }
              int? best;
              var bestCount = 0;
              var total = 0;
              for (final e in tally.entries) {
                total += e.value;
                if (e.value > bestCount) {
                  best = e.key;
                  bestCount = e.value;
                }
              }
              if (best == null || bestCount < 2 || bestCount / total < 0.6) {
                out.add(null);
              } else {
                out.add(((best + pageRot) % 360 + 360) % 360);
              }
            } finally {
              fp.FPDFText_ClosePage(textPage);
            }
          } finally {
            fp.FPDF_ClosePage(page);
          }
        }
        return out;
      } finally {
        fp.FPDF_CloseDocument(doc);
      }
    });
  }

  static int? _normalizeRightAngle(double deg) {
    final wrapped = (((deg / 90.0).round() * 90) % 360 + 360) % 360;
    final diff = (((wrapped - deg + 540.0) % 360.0) - 180.0).abs();
    return diff > 5.0 ? null : wrapped;
  }

  /// 直接渲染单页为 BGRA 位图（供打印、图片导出、方向分析使用）
  static Future<({int width, int height, Uint8List bgra})?> renderPageBgra({
    required String filePath,
    required int pageIndexZeroBased,
    required double maxSideOrScale,
    bool byScale = true,
    int rotationSteps = 0, // 顺时针 90° 步数
    bool includePdfAnnotations = true,
    bool skipPdEditorAnnots = false,
    String? password,
  }) async {
    await PdfFontFallbackService.ensurePrewarmed();
    return PdfrxEntryFunctions.instance.compute(
      (msg) => _renderPageBgraSync(msg),
      (
        filePath: filePath,
        pageIndex: pageIndexZeroBased,
        val: maxSideOrScale,
        byScale: byScale,
        rotSteps: rotationSteps,
        includeAnnots: includePdfAnnotations,
        skipPdEditorAnnots: skipPdEditorAnnots,
        password: password,
      ),
    );
  }

  static ({int width, int height, Uint8List bgra})? _renderPageBgraSync(
    ({
      String filePath,
      int pageIndex,
      double val,
      bool byScale,
      int rotSteps,
      bool includeAnnots,
      bool skipPdEditorAnnots,
      String? password,
    }) msg,
  ) {
    final fp = _getPdfium();
    return using((arena) {
      final doc = fp.FPDF_LoadDocument(
        msg.filePath.toNativeUtf8(allocator: arena).cast<Char>(),
        msg.password == null
            ? nullptr.cast<Char>()
            : msg.password!.toNativeUtf8(allocator: arena).cast<Char>(),
      );
      if (doc == nullptr) return null;
      try {
        final page = fp.FPDF_LoadPage(doc, msg.pageIndex);
        if (page == nullptr) return null;
        try {
          if (msg.includeAnnots && msg.skipPdEditorAnnots) {
            final keyPtr =
                'PdEditorData'.toNativeUtf8(allocator: arena).cast<Char>();
            final annotCount = fp.FPDFPage_GetAnnotCount(page);
            for (var ai = 0; ai < annotCount; ai++) {
              final annot = fp.FPDFPage_GetAnnot(page, ai);
              if (annot == nullptr) continue;
              try {
                if (fp.FPDFAnnot_HasKey(annot, keyPtr) != 0) {
                  final oldFlags = fp.FPDFAnnot_GetFlags(annot);
                  fp.FPDFAnnot_SetFlags(
                    annot,
                    oldFlags |
                        pdfium.FPDF_ANNOT_FLAG_HIDDEN |
                        pdfium.FPDF_ANNOT_FLAG_NOVIEW,
                  );
                }
              } finally {
                fp.FPDFPage_CloseAnnot(annot);
              }
            }
          }
          final wPt = fp.FPDF_GetPageWidthF(page);
          final hPt = fp.FPDF_GetPageHeightF(page);
          final rot = (msg.rotSteps % 4 + 4) % 4;
          final baseW = rot.isOdd ? hPt : wPt;
          final baseH = rot.isOdd ? wPt : hPt;
          final scale = msg.byScale
              ? msg.val
              : math.min(
                  msg.val / math.max(baseW, 1.0),
                  msg.val / math.max(baseH, 1.0),
                );
          final pxW = math.max(1, (baseW * scale).floor());
          final pxH = math.max(1, (baseH * scale).floor());
          final byteCount = pxW * pxH * 4;
          final buf = arena<Uint8>(byteCount);
          final bmp = fp.FPDFBitmap_CreateEx(
            pxW,
            pxH,
            pdfium.FPDFBitmap_BGRA,
            buf.cast<Void>(),
            pxW * 4,
          );
          if (bmp == nullptr) return null;
          try {
            fp.FPDFBitmap_FillRect(bmp, 0, 0, pxW, pxH, 0xFFFFFFFF);
            final flags = msg.includeAnnots ? pdfium.FPDF_ANNOT : 0;
            fp.FPDF_RenderPageBitmap(bmp, page, 0, 0, pxW, pxH, rot, flags);
            final copy = Uint8List.fromList(buf.asTypedList(byteCount));
            return (width: pxW, height: pxH, bgra: copy);
          } finally {
            fp.FPDFBitmap_Destroy(bmp);
          }
        } finally {
          fp.FPDF_ClosePage(page);
        }
      } finally {
        fp.FPDF_CloseDocument(doc);
      }
    });
  }

  /// 生成安全输出路径（同目录避让重名）
  static String uniquePath(String dir, String fileName) =>
      _uniqueFilePath(dir, fileName);

  static Future<void> logSaved(String action, String path) =>
      AppDataService.log('info', 'pdf', action, {'file': p.basename(path)});

  /// 将已输入密码解密打开的 PDF 另存为完全无密码的新副本（保留批注）。
  static Future<PdfOpSaveResult> decryptToPlainPdf({
    required String sourcePath,
    required String targetPath,
    String? password,
    List<PdfAnnotationItem> annotations = const [],
    Map<String, Uint8List> resolvedImages = const {},
  }) async {
    final inspect = await inspectDocument(sourcePath, password: password);
    if (!inspect.ok) {
      return PdfOpSaveResult(
        ok: false,
        error: inspect.error ?? '无法读取或验证加密文档密码',
      );
    }
    final allPages = List<int>.generate(inspect.pageCount, (i) => i);
    return exportPdfPages(
      sourcePath: sourcePath,
      targetPath: targetPath,
      pagesZeroBased: allPages,
      includeAnnotations: annotations.isNotEmpty,
      annotations: annotations,
      password: password,
      resolvedImages: resolvedImages,
    );
  }

  /// 应用密文永久涂黑（混合策略）：
  /// - 若相交对象全部完整落于涂黑矩形内部且非复杂表单/渐变对象，直接物理删除对象并写入实色填充矩形，保留页内其余文本矢量可选；
  /// - 若涂黑区横跨文本串或局部裁剪复杂路径/位图/Form XObject，则自动回退到受影响页面的高 DPI 栅格重绘覆盖，确保零敏感字符或像素残留。
  static Future<PdfRedactResult> applyRedactions({
    required String sourcePath,
    required String targetPath,
    required List<PdfAnnotationItem> redactions,
    String? password,
  }) async {
    if (redactions.isEmpty) {
      return const PdfRedactResult(ok: false, error: '没有可应用的涂黑标记');
    }
    final cjkBytes = await SystemFontsService.readDefaultCjkFontBytes();
    final tmpSource = p.join(
      Directory.systemTemp.path,
      'pdf_ed_redact_src_${DateTime.now().microsecondsSinceEpoch}.pdf',
    );
    await File(sourcePath).copy(tmpSource);
    try {
      return await PdfrxEntryFunctions.instance.compute(
        (msg) => _applyRedactionsSync(
          msg.tmpSource,
          msg.targetPath,
          msg.redactions,
          msg.password,
          msg.cjkBytes,
        ),
        (
          tmpSource: tmpSource,
          targetPath: targetPath,
          redactions: redactions,
          password: password,
          cjkBytes: cjkBytes,
        ),
      );
    } finally {
      final f = File(tmpSource);
      if (f.existsSync()) {
        await f.delete().catchError((_) => f);
      }
    }
  }

  static PdfRedactResult _applyRedactionsSync(
    String sourcePath,
    String targetPath,
    List<PdfAnnotationItem> redactions,
    String? password,
    Uint8List? cjkBytes,
  ) {
    final fp = _getPdfium();
    return using((arena) {
      final doc = fp.FPDF_LoadDocument(
        sourcePath.toNativeUtf8(allocator: arena).cast<Char>(),
        password == null
            ? nullptr.cast<Char>()
            : password.toNativeUtf8(allocator: arena).cast<Char>(),
      );
      if (doc == nullptr) {
        return const PdfRedactResult(ok: false, error: '无法加载 PDF 文档');
      }
      var docClosed = false;
      pdfium.FPDF_FONT? textFont;
      try {
        final count = fp.FPDF_GetPageCount(doc);
        final byPage = <int, List<PdfAnnotationItem>>{};
        for (final r in redactions) {
          if (r.page >= 0 && r.page < count) {
            byPage.putIfAbsent(r.page, () => []).add(r);
          }
        }
        if (byPage.isEmpty) {
          return const PdfRedactResult(ok: false, error: '未匹配有效涂黑页面');
        }
        if (cjkBytes != null) {
          textFont = _loadTtfFont(fp, doc, cjkBytes, arena);
        }
        textFont ??= fp.FPDFText_LoadStandardFont(
          doc,
          'Helvetica'.toNativeUtf8(allocator: arena).cast<Char>(),
        );

        var vectorPages = 0;
        var rasterFallbackPages = 0;
        var removedObjects = 0;
        final bboxPtr = arena<pdfium.FS_RECTF>();
        final lPtr = arena<Float>();
        final bPtr = arena<Float>();
        final rPtr = arena<Float>();
        final tPtr = arena<Float>();
        final keyPtr =
            'PdEditorData'.toNativeUtf8(allocator: arena).cast<Char>();

        for (final entry in byPage.entries) {
          final pi = entry.key;
          final pageRedacts = entry.value;
          final page = fp.FPDF_LoadPage(doc, pi);
          if (page == nullptr) continue;
          try {
            var bbLeft = 0.0;
            var bbBottom = 0.0;
            if (fp.FPDF_GetPageBoundingBox(page, bboxPtr) != 0) {
              bbLeft = bboxPtr.ref.left;
              bbBottom = bboxPtr.ref.bottom;
            }

            final boxes = [
              for (final r in pageRedacts)
                (
                  item: r,
                  l: bbLeft + r.bbox.x,
                  b: bbBottom + r.bbox.y,
                  r: bbLeft + r.bbox.right,
                  t: bbBottom + r.bbox.top,
                ),
            ];

            // 清除相交的 PDF 原生注释（非 PdEditorData）以及涂黑区域本身
            final ac = fp.FPDFPage_GetAnnotCount(page);
            for (var ai = ac - 1; ai >= 0; ai--) {
              final annot = fp.FPDFPage_GetAnnot(page, ai);
              if (annot == nullptr) continue;
              var shouldRemove = false;
              try {
                final aRect = arena<pdfium.FS_RECTF>();
                if (fp.FPDFAnnot_GetRect(annot, aRect) != 0) {
                  for (final bx in boxes) {
                    if (aRect.ref.right >= bx.l - 0.5 &&
                        aRect.ref.left <= bx.r + 0.5 &&
                        aRect.ref.top >= bx.b - 0.5 &&
                        aRect.ref.bottom <= bx.t + 0.5) {
                      shouldRemove = true;
                      break;
                    }
                  }
                }
              } finally {
                fp.FPDFPage_CloseAnnot(annot);
              }
              if (shouldRemove) {
                fp.FPDFPage_RemoveAnnot(page, ai);
              }
            }

            final objCount = fp.FPDFPage_CountObjects(page);
            final wholeIndicesToRemove = <int>[];
            var needsRasterFallback = false;

            for (var oi = 0; oi < objCount; oi++) {
              final obj = fp.FPDFPage_GetObject(page, oi);
              if (obj == nullptr) continue;
              if (fp.FPDFPageObj_GetBounds(obj, lPtr, bPtr, rPtr, tPtr) == 0) {
                continue;
              }
              final ol = lPtr.value;
              final ob = bPtr.value;
              final or = rPtr.value;
              final ot = tPtr.value;

              var intersects = false;
              var whollyInsideAny = false;
              for (final bx in boxes) {
                if (or >= bx.l - 0.5 &&
                    ol <= bx.r + 0.5 &&
                    ot >= bx.b - 0.5 &&
                    ob <= bx.t + 0.5) {
                  intersects = true;
                  if (ol >= bx.l - 0.8 &&
                      or <= bx.r + 0.8 &&
                      ob >= bx.b - 0.8 &&
                      ot <= bx.t + 0.8) {
                    whollyInsideAny = true;
                  }
                }
              }
              if (!intersects) continue;

              final objType = fp.FPDFPageObj_GetType(obj);
              if (whollyInsideAny &&
                  objType != pdfium.FPDF_PAGEOBJ_FORM &&
                  objType != pdfium.FPDF_PAGEOBJ_SHADING) {
                wholeIndicesToRemove.add(oi);
              } else {
                needsRasterFallback = true;
                break;
              }
            }

            if (!needsRasterFallback) {
              for (var k = wholeIndicesToRemove.length - 1; k >= 0; k--) {
                final obj = fp.FPDFPage_GetObject(page, wholeIndicesToRemove[k]);
                if (obj != nullptr && fp.FPDFPage_RemoveObject(page, obj) != 0) {
                  fp.FPDFPageObj_Destroy(obj);
                  removedObjects++;
                }
              }
              for (final bx in boxes) {
                final c = hexToColor(bx.item.color, opacity: 1.0);
                final rectObj = fp.FPDFPageObj_CreateNewRect(
                  bx.l,
                  bx.b,
                  bx.r - bx.l,
                  bx.t - bx.b,
                );
                if (rectObj != nullptr) {
                  fp.FPDFPath_SetDrawMode(
                    rectObj,
                    pdfium.FPDF_FILLMODE_WINDING,
                    0,
                  );
                  fp.FPDFPageObj_SetFillColor(
                    rectObj,
                    (c.r * 255).round().clamp(0, 255),
                    (c.g * 255).round().clamp(0, 255),
                    (c.b * 255).round().clamp(0, 255),
                    255,
                  );
                  fp.FPDFPage_InsertObject(page, rectObj);
                }
              }
              fp.FPDFPage_GenerateContent(page);
              vectorPages++;
            } else {
              // 混合回退路径：300 DPI 无失真位图烧录涂黑区域，彻底消除底层像素与文字对象
              final origRot = fp.FPDFPage_GetRotation(page);
              fp.FPDFPage_SetRotation(page, 0);
              final rawW = math.max(1.0, fp.FPDF_GetPageWidthF(page));
              final rawH = math.max(1.0, fp.FPDF_GetPageHeightF(page));

              // 临时隐藏仍需保留在界面上编辑的 /PdEditorData 批注
              final hiddenOrigFlags = <({int idx, int oldFlags})>[];
              final curAc = fp.FPDFPage_GetAnnotCount(page);
              for (var ai = 0; ai < curAc; ai++) {
                final a = fp.FPDFPage_GetAnnot(page, ai);
                if (a == nullptr) continue;
                try {
                  if (fp.FPDFAnnot_HasKey(a, keyPtr) != 0) {
                    final oldF = fp.FPDFAnnot_GetFlags(a);
                    hiddenOrigFlags.add((idx: ai, oldFlags: oldF));
                    fp.FPDFAnnot_SetFlags(
                      a,
                      oldF |
                          pdfium.FPDF_ANNOT_FLAG_HIDDEN |
                          pdfium.FPDF_ANNOT_FLAG_NOVIEW,
                    );
                  }
                } finally {
                  fp.FPDFPage_CloseAnnot(a);
                }
              }

              final renderScale = math.min(
                300.0 / 72.0,
                4200.0 / math.max(rawW, rawH),
              );
              final pxW = math.max(1, (rawW * renderScale).round());
              final pxH = math.max(1, (rawH * renderScale).round());
              final byteCount = pxW * pxH * 4;
              final buf = arena<Uint8>(byteCount);
              final bmp = fp.FPDFBitmap_CreateEx(
                pxW,
                pxH,
                pdfium.FPDFBitmap_BGRA,
                buf.cast<Void>(),
                pxW * 4,
              );
              if (bmp != nullptr) {
                try {
                  fp.FPDFBitmap_FillRect(bmp, 0, 0, pxW, pxH, 0xFFFFFFFF);
                  fp.FPDF_RenderPageBitmap(
                    bmp,
                    page,
                    0,
                    0,
                    pxW,
                    pxH,
                    0,
                    pdfium.FPDF_ANNOT,
                  );
                  final bgra = buf.asTypedList(byteCount);
                  final raster = img.Image(
                    width: pxW,
                    height: pxH,
                    numChannels: 3,
                  );
                  for (var y = 0; y < pxH; y++) {
                    final rowOff = y * pxW * 4;
                    for (var x = 0; x < pxW; x++) {
                      final si = rowOff + x * 4;
                      raster.setPixelRgb(x, y, bgra[si + 2], bgra[si + 1], bgra[si]);
                    }
                  }
                  for (final r in pageRedacts) {
                    final fillColor = hexToColor(r.color, opacity: 1.0);
                    final x1 = ((r.bbox.x / rawW) * pxW).floor().clamp(0, pxW - 1);
                    final x2 = ((r.bbox.right / rawW) * pxW).ceil().clamp(0, pxW);
                    final y1 = (((rawH - r.bbox.top) / rawH) * pxH)
                        .floor()
                        .clamp(0, pxH - 1);
                    final y2 = (((rawH - r.bbox.y) / rawH) * pxH)
                        .ceil()
                        .clamp(0, pxH);
                    if (x2 > x1 && y2 > y1) {
                      img.fillRect(
                        raster,
                        x1: x1,
                        y1: y1,
                        x2: x2,
                        y2: y2,
                        color: img.ColorRgb8(
                          (fillColor.r * 255).round().clamp(0, 255),
                          (fillColor.g * 255).round().clamp(0, 255),
                          (fillColor.b * 255).round().clamp(0, 255),
                        ),
                      );
                    }
                  }

                  // 恢复批注可见状态后再清理旧页对象并植入烧录后的图像页
                  for (final hf in hiddenOrigFlags) {
                    final a = fp.FPDFPage_GetAnnot(page, hf.idx);
                    if (a != nullptr) {
                      fp.FPDFAnnot_SetFlags(a, hf.oldFlags);
                      fp.FPDFPage_CloseAnnot(a);
                    }
                  }

                  final curCount = fp.FPDFPage_CountObjects(page);
                  for (var oi = curCount - 1; oi >= 0; oi--) {
                    final oldObj = fp.FPDFPage_GetObject(page, oi);
                    if (oldObj != nullptr &&
                        fp.FPDFPage_RemoveObject(page, oldObj) != 0) {
                      fp.FPDFPageObj_Destroy(oldObj);
                      removedObjects++;
                    }
                  }

                  final jpegBytes = Uint8List.fromList(
                    img.encodeJpg(raster, quality: 92),
                  );
                  final imgObj = fp.FPDFPageObj_NewImageObj(doc);
                  if (imgObj != nullptr) {
                    final pageArr = arena<pdfium.FPDF_PAGE>(1);
                    pageArr[0] = page;
                    final loaded = _loadJpegBytesInline(
                      fp,
                      pageArr,
                      1,
                      imgObj,
                      jpegBytes,
                      arena,
                    );
                    if (loaded) {
                      fp.FPDFImageObj_SetMatrix(
                        imgObj,
                        rawW,
                        0.0,
                        0.0,
                        rawH,
                        bbLeft,
                        bbBottom,
                      );
                      fp.FPDFPage_InsertObject(page, imgObj);
                    } else {
                      fp.FPDFPageObj_Destroy(imgObj);
                    }
                  }
                } finally {
                  fp.FPDFBitmap_Destroy(bmp);
                }
              }
              fp.FPDFPage_SetRotation(page, origRot);
              fp.FPDFPage_GenerateContent(page);
              rasterFallbackPages++;
            }
          } finally {
            fp.FPDF_ClosePage(page);
          }
        }

        final saved = _saveDocToFile(
          fp,
          doc,
          targetPath,
          arena,
          beforeReplace: () {
            final tf = textFont;
            if (tf != null) {
              fp.FPDFFont_Close(tf);
              textFont = null;
            }
            if (!docClosed) {
              fp.FPDF_CloseDocument(doc);
              docClosed = true;
            }
          },
        );
        return PdfRedactResult(
          ok: saved,
          redactedPages: byPage.length,
          vectorPages: vectorPages,
          rasterFallbackPages: rasterFallbackPages,
          removedObjects: removedObjects,
          error: saved ? null : '保存涂黑后 PDF 失败',
        );
      } finally {
        final tf = textFont;
        if (tf != null) {
          fp.FPDFFont_Close(tf);
        }
        if (!docClosed) {
          fp.FPDF_CloseDocument(doc);
        }
      }
    });
  }

  /// PDF 压缩与图像优化：扫描高分内嵌位图并按目标 DPI 下采样及 JPEG 重编码
  static Future<PdfCompressResult> compressPdf({
    required String sourcePath,
    required String targetPath,
    required int maxDpi,
    required int jpegQuality,
    String? password,
  }) async {
    final origFile = File(sourcePath);
    if (!origFile.existsSync()) {
      return const PdfCompressResult(ok: false, error: '找不到源 PDF 文件');
    }
    final origBytes = origFile.lengthSync();
    final tmpSource = p.join(
      Directory.systemTemp.path,
      'pdf_ed_cmp_src_${DateTime.now().microsecondsSinceEpoch}.pdf',
    );
    await origFile.copy(tmpSource);
    try {
      return await PdfrxEntryFunctions.instance.compute(
        (msg) => _compressPdfSync(
          msg.tmpSource,
          msg.targetPath,
          msg.origBytes,
          msg.maxDpi,
          msg.jpegQuality,
          msg.password,
        ),
        (
          tmpSource: tmpSource,
          targetPath: targetPath,
          origBytes: origBytes,
          maxDpi: maxDpi.clamp(72, 600),
          jpegQuality: jpegQuality.clamp(25, 95),
          password: password,
        ),
      );
    } finally {
      final f = File(tmpSource);
      if (f.existsSync()) {
        await f.delete().catchError((_) => f);
      }
    }
  }

  static PdfCompressResult _compressPdfSync(
    String sourcePath,
    String targetPath,
    int originalBytes,
    int maxDpi,
    int jpegQuality,
    String? password,
  ) {
    final fp = _getPdfium();
    return using((arena) {
      final doc = fp.FPDF_LoadDocument(
        sourcePath.toNativeUtf8(allocator: arena).cast<Char>(),
        password == null
            ? nullptr.cast<Char>()
            : password.toNativeUtf8(allocator: arena).cast<Char>(),
      );
      if (doc == nullptr) {
        return const PdfCompressResult(ok: false, error: '无法打开文档进行压缩');
      }
      var docClosed = false;
      var optimizedCount = 0;
      try {
        final pageCount = fp.FPDF_GetPageCount(doc);
        final matPtr = arena<pdfium.FS_MATRIX>();
        for (var pi = 0; pi < pageCount; pi++) {
          final page = fp.FPDF_LoadPage(doc, pi);
          if (page == nullptr) continue;
          var pageModified = false;
          try {
            final pageArr = arena<pdfium.FPDF_PAGE>(1);
            pageArr[0] = page;
            final objCount = fp.FPDFPage_CountObjects(page);
            for (var oi = 0; oi < objCount; oi++) {
              final obj = fp.FPDFPage_GetObject(page, oi);
              if (obj == nullptr ||
                  fp.FPDFPageObj_GetType(obj) != pdfium.FPDF_PAGEOBJ_IMAGE) {
                continue;
              }
              if (fp.FPDFPageObj_GetMatrix(obj, matPtr) == 0) continue;
              final ma = matPtr.ref.a;
              final mb = matPtr.ref.b;
              final mc = matPtr.ref.c;
              final md = matPtr.ref.d;
              final me = matPtr.ref.e;
              final mf = matPtr.ref.f;
              final dispW = math.sqrt(ma * ma + mb * mb);
              final dispH = math.sqrt(mc * mc + md * md);
              if (dispW < 8 || dispH < 8) continue;

              final bmp = fp.FPDFImageObj_GetBitmap(obj);
              if (bmp == nullptr) continue;
              try {
                final bw = fp.FPDFBitmap_GetWidth(bmp);
                final bh = fp.FPDFBitmap_GetHeight(bmp);
                if (bw <= 64 && bh <= 64) continue;
                final fmt = fp.FPDFBitmap_GetFormat(bmp);
                final stride = fp.FPDFBitmap_GetStride(bmp);
                final bufPtr = fp.FPDFBitmap_GetBuffer(bmp).cast<Uint8>();

                final effDpiX = bw / (dispW / 72.0);
                final effDpiY = bh / (dispH / 72.0);
                final effDpi = math.max(effDpiX, effDpiY);
                final rawStreamLen =
                    fp.FPDFImageObj_GetImageDataRaw(obj, nullptr, 0);
                final needsDownsample = effDpi > maxDpi * 1.08;
                if (!needsDownsample &&
                    rawStreamLen > 0 &&
                    rawStreamLen < 48 * 1024) {
                  continue;
                }

                // 含透明像素的 BGRA 图片保留无损透明通道，避免白/黑底破坏图标
                if (fmt == pdfium.FPDFBitmap_BGRA) {
                  var hasAlpha = false;
                  for (var y = 0; y < bh && !hasAlpha; y += 2) {
                    final rowBase = y * stride;
                    for (var x = 0; x < bw; x += 2) {
                      if (bufPtr[rowBase + x * 4 + 3] < 252) {
                        hasAlpha = true;
                        break;
                      }
                    }
                  }
                  if (hasAlpha) continue;
                }

                final rgb = img.Image(width: bw, height: bh, numChannels: 3);
                for (var y = 0; y < bh; y++) {
                  final rowBase = y * stride;
                  if (fmt == pdfium.FPDFBitmap_Gray) {
                    for (var x = 0; x < bw; x++) {
                      final g = bufPtr[rowBase + x];
                      rgb.setPixelRgb(x, y, g, g, g);
                    }
                  } else if (fmt == pdfium.FPDFBitmap_BGR) {
                    for (var x = 0; x < bw; x++) {
                      final si = rowBase + x * 3;
                      rgb.setPixelRgb(
                        x,
                        y,
                        bufPtr[si + 2],
                        bufPtr[si + 1],
                        bufPtr[si],
                      );
                    }
                  } else {
                    for (var x = 0; x < bw; x++) {
                      final si = rowBase + x * 4;
                      rgb.setPixelRgb(
                        x,
                        y,
                        bufPtr[si + 2],
                        bufPtr[si + 1],
                        bufPtr[si],
                      );
                    }
                  }
                }

                img.Image finalImg = rgb;
                if (needsDownsample) {
                  final ratio = maxDpi / effDpi;
                  final tw = math.max(32, (bw * ratio).round());
                  final th = math.max(32, (bh * ratio).round());
                  if (tw < bw && th < bh) {
                    finalImg = img.copyResize(
                      rgb,
                      width: tw,
                      height: th,
                      interpolation: img.Interpolation.linear,
                    );
                  }
                }

                final jpegBytes = Uint8List.fromList(
                  img.encodeJpg(finalImg, quality: jpegQuality),
                );
                if (rawStreamLen > 0 && jpegBytes.length >= rawStreamLen * 0.96) {
                  continue;
                }

                final swapped = using(
                  (imgArena) => _loadJpegBytesInline(
                    fp,
                    pageArr,
                    1,
                    obj,
                    jpegBytes,
                    imgArena,
                  ),
                );
                if (swapped) {
                  fp.FPDFImageObj_SetMatrix(obj, ma, mb, mc, md, me, mf);
                  optimizedCount++;
                  pageModified = true;
                }
              } finally {
                fp.FPDFBitmap_Destroy(bmp);
              }
            }
            if (pageModified) {
              fp.FPDFPage_GenerateContent(page);
            }
          } finally {
            fp.FPDF_ClosePage(page);
          }
        }

        final ok = _saveDocToFile(
          fp,
          doc,
          targetPath,
          arena,
          beforeReplace: () {
            if (!docClosed) {
              fp.FPDF_CloseDocument(doc);
              docClosed = true;
            }
          },
        );
        final outSize =
            ok && File(targetPath).existsSync() ? File(targetPath).lengthSync() : 0;
        return PdfCompressResult(
          ok: ok,
          originalBytes: originalBytes,
          compressedBytes: outSize,
          imagesOptimized: optimizedCount,
          error: ok ? null : '写入压缩 PDF 失败',
        );
      } finally {
        if (!docClosed) {
          fp.FPDF_CloseDocument(doc);
        }
      }
    });
  }

  static bool _loadJpegBytesInline(
    pdfium.PDFium fp,
    Pointer<pdfium.FPDF_PAGE> pageArr,
    int pageCount,
    pdfium.FPDF_PAGEOBJECT imgObj,
    Uint8List jpegBytes,
    Arena arena,
  ) {
    int getBlock(
      Pointer<Void> param,
      int position,
      Pointer<UnsignedChar> pBuf,
      int size,
    ) {
      if (position < 0 || position + size > jpegBytes.length) return 0;
      pBuf
          .cast<Uint8>()
          .asTypedList(size)
          .setRange(0, size, jpegBytes, position);
      return 1;
    }

    final cb = _NativeFileGetBlockCallable.isolateLocal(
      getBlock,
      exceptionalReturn: 0,
    );
    try {
      final fa = arena<pdfium.FPDF_FILEACCESS>();
      fa.ref.m_FileLen = jpegBytes.length;
      fa.ref.m_GetBlock = cb.nativeFunction;
      fa.ref.m_Param = nullptr;
      return fp.FPDFImageObj_LoadJpegFileInline(pageArr, pageCount, imgObj, fa) !=
          0;
    } finally {
      cb.close();
    }
  }
}
