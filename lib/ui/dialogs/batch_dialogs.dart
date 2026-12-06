import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import '../../models/document_models.dart';
import '../../services/image_to_pdf_service.dart';
import '../../services/native_bridge.dart';
import '../../services/pdf_engine_service.dart';
import '../../services/platform_file_service.dart';
import '../../services/ofd/ofd_to_pdf_bridge.dart';
import '../../state/editor_controller.dart';
import '../../utils/page_range.dart';
import '../theme/app_theme.dart';
import '../widgets/desktop_controls.dart';
import '../widgets/hover_feedback.dart';
import 'editor_dialogs.dart'
    show
        UnsavedChangesChoice,
        showPasswordPromptDialog,
        showUnsavedChangesDialog;

class _MergeEntry {
  _MergeEntry({
    required this.path,
    required this.pageCount,
    this.isCurrent = false,
    this.password,
    this.displayPath,
    this.tempPath,
  }) : rangeCtrl = TextEditingController(text: '1-$pageCount');

  final String path;
  final int pageCount;
  final bool isCurrent;
  final String? password;
  final String? displayPath;
  final String? tempPath;
  bool included = true;
  final TextEditingController rangeCtrl;

  void dispose() => rangeCtrl.dispose();
}

Future<void> showMergeDialog(
  BuildContext context,
  EditorController controller, {
  List<String> initialPaths = const [],
}) async {
  final hasCurrent = controller.hasDocument && controller.filePath != null;
  if (hasCurrent) {
    controller.flushPendingInlineEdits();
    if (controller.dirty) {
      final choice = await showUnsavedChangesDialog(
        context,
        title: '合并前确认',
        fileName: controller.displayFileName,
        summary: controller.unsavedSummary,
        message:
            '当前文档有未保存的修改。合并完成后将打开生成的新 PDF，原文档未保存的修改将不会写入原文件。是否先保存当前文档？',
        saveLabel: '保存并继续',
        barrierDismissible: false,
      );
      if (choice == UnsavedChangesChoice.cancel) return;
      if (choice == UnsavedChangesChoice.save) {
        final bool saved;
        if (controller.isOfdSource) {
          final outPath = await NativeBridge.pickSaveFile(
            dialogTitle: '另存为 PDF',
            fileName: '${controller.fileStem}.pdf',
            filterLabel: 'PDF 文档 (*.pdf)',
            ext: 'pdf',
          );
          if (outPath == null || outPath.trim().isEmpty) return;
          saved = await controller.saveDocument(saveAsPath: outPath);
        } else {
          saved = await controller.saveDocument();
        }
        if (!saved) return;
      }
    }
  }
  if (!context.mounted) return;

  final entries = <_MergeEntry>[
    if (hasCurrent)
      _MergeEntry(
        path: controller.activeRenderPath ?? controller.filePath!,
        pageCount: controller.pageCount,
        isCurrent: true,
        password: controller.password,
        displayPath: controller.filePath!,
      ),
  ];
  final outNameCtrl = TextEditingController(
    text: hasCurrent ? '${controller.fileStem}-合并.pdf' : '合并文档.pdf',
  );
  var outputDir = Platform.isAndroid
      ? await PlatformFileService.ensureDefaultExportDir()
      : (hasCurrent ? p.dirname(controller.filePath!) : '');
  var userPickedDir = false;
  var userEditedOutName = false;
  var openFolderAfter = true;

  final createdTemps = <String>{};
  Future<void> deleteTempPath(String? path) async {
    if (path == null) return;
    createdTemps.remove(path);
    final f = File(path);
    if (f.existsSync()) {
      await f.delete().catchError((_) => f);
    }
  }

  Future<void> addPdfPath(String path) async {
    var inspectPath = path;
    String? bridgeTemp;
    if (p.extension(path).toLowerCase() == '.ofd') {
      try {
        final bridged = await const OfdToPdfBridge().convertFile(path);
        inspectPath = bridged.pdfPath;
        bridgeTemp = inspectPath;
        createdTemps.add(bridgeTemp);
      } catch (e) {
        controller.showToast(
          '无法读取 ${p.basename(path)}：$e',
          isError: true,
        );
        return;
      }
    }
    var adopted = false;
    try {
      String? pw;
      var wrongPw = false;
      while (true) {
        final info =
            await PdfEngineService.inspectDocument(inspectPath, password: pw);
        if (info.passwordRequired) {
          if (!context.mounted) return;
          pw = await showPasswordPromptDialog(context, wrongPassword: wrongPw);
          if (pw == null) return;
          wrongPw = true;
          continue;
        }
        if (!info.ok) {
          controller.showToast(
            '无法读取 ${p.basename(path)}：${info.error ?? ""}',
            isError: true,
          );
          return;
        }
        entries.add(_MergeEntry(
          path: inspectPath,
          pageCount: info.pageCount,
          password: pw,
          displayPath: path,
          tempPath: bridgeTemp,
        ));
        adopted = true;
        if (!userPickedDir && outputDir.isEmpty) {
          outputDir = p.dirname(path);
        }
        if (!userEditedOutName && !hasCurrent && entries.length == 1) {
          outNameCtrl.text = '${p.basenameWithoutExtension(path)}-合并.pdf';
        }
        return;
      }
    } finally {
      if (!adopted && bridgeTemp != null) {
        await deleteTempPath(bridgeTemp);
      }
    }
  }

  var mergeStarted = false;
  try {
    for (final path in initialPaths) {
      await addPdfPath(path);
      if (!context.mounted) return;
    }
    if (!context.mounted) return;

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) {
          final c = ctx.appColors;
          final includedCount = entries.where((e) => e.included).length;
          var allRangesValid = true;
          final specs = <({
            String path,
            List<int>? pages,
            String? password,
            bool isCurrent,
          })>[];

          for (final e in entries) {
            if (!e.included) continue;
            if (e.isCurrent) {
              specs.add((
                path: e.path,
                pages: null,
                password: e.password ?? controller.password,
                isCurrent: true,
              ));
            } else {
              final parsed = parsePageRange(e.rangeCtrl.text, e.pageCount);
              if (parsed == null) {
                allRangesValid = false;
              } else {
                specs.add((
                  path: e.path,
                  pages: parsed,
                  password: e.password,
                  isCurrent: false,
                ));
              }
            }
          }
          final canStart = includedCount >= 2 &&
              allRangesValid &&
              outNameCtrl.text.trim().isNotEmpty &&
              outputDir.isNotEmpty;

          return CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.escape): () =>
                  Navigator.of(ctx).pop(),
            },
            child: AlertDialog(
              title: DesktopDialogHeader(
                icon: Icons.merge_type_rounded,
                title: '合并 PDF',
                subtitle: '调整文件顺序与页码范围，合并为单份文档',
                onClose: () => Navigator.of(ctx).pop(),
              ),
              content: SizedBox(
                width: 620,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        FilledButton.icon(
                          style: AppTheme.tonalActionButtonStyle(c),
                          onPressed: () async {
                            final picked = await FilePicker.pickFiles(
                              type: FileType.custom,
                              allowedExtensions: ['pdf', 'ofd'],
                            );
                            if (picked.isEmpty) return;
                            for (final f in picked) {
                              if (f.path == null) continue;
                              await addPdfPath(f.path!);
                            }
                            if (!ctx.mounted) return;
                            setState(() {});
                          },
                          icon: const Icon(Icons.add_rounded, size: 17),
                          label: const Text('添加 PDF 文件'),
                        ),
                        const Spacer(),
                        Text(
                          includedCount < 2
                              ? '已选 $includedCount 份（至少需 2 份）'
                              : '已选 $includedCount 份参与合并',
                          style: TextStyle(
                            fontSize: AppTypography.body,
                            color: c.mutedText,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 240),
                      child: entries.isEmpty
                          ? Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(24),
                              decoration: BoxDecoration(
                                color: c.subtleFill,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: c.border),
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.merge_type_rounded,
                                    size: 28,
                                    color: c.mutedText,
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    '请点击上方「添加 PDF 文件」，选择至少 2 份需要合并的 PDF',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: AppTypography.body,
                                      color: c.mutedText,
                                    ),
                                  ),
                                ],
                              ),
                            )
                          : ListView.separated(
                              shrinkWrap: true,
                              itemCount: entries.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(height: 6),
                              itemBuilder: (_, idx) {
                                final e = entries[idx];
                                final valid = e.isCurrent ||
                                    parsePageRange(
                                            e.rangeCtrl.text, e.pageCount) !=
                                        null;
                                return Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 10, vertical: 8),
                                  decoration: BoxDecoration(
                                    color: c.subtleFill,
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(color: c.border),
                                  ),
                                  child: Row(
                                    children: [
                                      DesktopCheckbox(
                                        value: e.included,
                                        onChanged: e.isCurrent
                                            ? null
                                            : (v) =>
                                                setState(() => e.included = v),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        flex: 3,
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              '${p.basename(e.displayPath ?? e.path)}${e.isCurrent ? "（当前文档）" : ""}',
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                fontSize: AppTypography.body,
                                                fontWeight: FontWeight.w500,
                                              ),
                                            ),
                                            Text(
                                              '${e.pageCount} 页',
                                              style: TextStyle(
                                                fontSize: AppTypography.caption,
                                                color: c.mutedText,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      SizedBox(
                                        width: 120,
                                        child: e.isCurrent
                                            ? Text(
                                                '全部 ${e.pageCount} 页',
                                                style: TextStyle(
                                                  fontSize: AppTypography.body,
                                                  color: c.mutedText,
                                                ),
                                              )
                                            : TextField(
                                                controller: e.rangeCtrl,
                                                decoration: AppTheme
                                                    .compactInputDecoration(
                                                  c,
                                                  errorText:
                                                      valid ? null : '范围无效',
                                                  contentPadding:
                                                      const EdgeInsets.symmetric(
                                                    horizontal: 10,
                                                    vertical: 8,
                                                  ),
                                                ).copyWith(
                                                  fillColor: c.surfaceBg,
                                                ),
                                                onChanged: (_) =>
                                                    setState(() {}),
                                              ),
                                      ),
                                      const SizedBox(width: 6),
                                      _DialogIconAction(
                                        icon: Icons.arrow_upward_rounded,
                                        tooltip: '上移',
                                        enabled: idx > 0,
                                        onTap: () => setState(() {
                                          final item = entries.removeAt(idx);
                                          entries.insert(idx - 1, item);
                                        }),
                                      ),
                                      const SizedBox(width: 2),
                                      _DialogIconAction(
                                        icon: Icons.arrow_downward_rounded,
                                        tooltip: '下移',
                                        enabled: idx < entries.length - 1,
                                        onTap: () => setState(() {
                                          final item = entries.removeAt(idx);
                                          entries.insert(idx + 1, item);
                                        }),
                                      ),
                                      if (!e.isCurrent) ...[
                                        const SizedBox(width: 2),
                                        _DialogIconAction(
                                          icon: Icons.close_rounded,
                                          tooltip: '移除',
                                          danger: true,
                                          onTap: () {
                                            late _MergeEntry removed;
                                            setState(() {
                                              removed = entries.removeAt(idx);
                                            });
                                            removed.dispose();
                                            if (removed.tempPath != null) {
                                              unawaited(
                                                deleteTempPath(removed.tempPath),
                                              );
                                            }
                                          },
                                        ),
                                      ],
                                    ],
                                  ),
                                );
                              },
                            ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: outNameCtrl,
                            decoration: const InputDecoration(
                              labelText: '输出文件名',
                              floatingLabelBehavior:
                                  FloatingLabelBehavior.always,
                            ),
                            onChanged: (_) => setState(() {
                              userEditedOutName = true;
                            }),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Container(
                            padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
                            decoration: BoxDecoration(
                              color: c.subtleFill,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: c.border),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    outputDir.isEmpty
                                        ? '输出目录：添加文件后自动指定'
                                        : '输出目录：$outputDir',
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: AppTypography.body,
                                      color: c.mutedText,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                TextButton(
                                  onPressed: () async {
                                    final dir =
                                        await PlatformFileService
                                            .pickExportDirectory(
                                      dialogTitle: '选择输出目录',
                                    );
                                    if (dir != null && ctx.mounted) {
                                      setState(() {
                                        userPickedDir = true;
                                        outputDir = dir;
                                      });
                                    }
                                  },
                                  child: const Text('更改'),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    DesktopCheckboxRow(
                      value: openFolderAfter,
                      label: '合并完成后打开输出所在文件夹',
                      onChanged: (v) => setState(() => openFolderAfter = v),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: canStart
                      ? () async {
                          var name = outNameCtrl.text.trim();
                          if (!name.toLowerCase().endsWith('.pdf')) {
                            name = '$name.pdf';
                          }
                          final target =
                              PdfEngineService.uniquePath(outputDir, name);
                          mergeStarted = true;
                          final specsSnapshot = List.of(specs);
                          final tempInputs = [
                            for (final e in entries)
                              if (e.tempPath != null) e.tempPath!,
                          ];
                          Navigator.of(ctx).pop();
                          await controller.mergeDocuments(
                            entries: specsSnapshot,
                            targetPath: target,
                            openFolderAfter: openFolderAfter,
                            tempInputPaths: tempInputs,
                          );
                        }
                      : null,
                  child: const Text('开始合并'),
                ),
              ],
            ),
          );
        },
      ),
    );
  } finally {
    final retainedTemps = mergeStarted
        ? {
            for (final e in entries)
              if (e.tempPath != null) e.tempPath!,
          }
        : const <String>{};
    for (final e in entries) {
      e.dispose();
      if (!retainedTemps.contains(e.tempPath)) {
        await deleteTempPath(e.tempPath);
      }
    }
    for (final orphanPath in createdTemps.toList()) {
      if (!retainedTemps.contains(orphanPath)) {
        await deleteTempPath(orphanPath);
      }
    }
    outNameCtrl.dispose();
  }
}

class _SplitEntry {
  _SplitEntry({
    required this.path,
    required this.pageCount,
    this.password,
    this.outlines = const [],
    this.isCurrent = false,
    this.tempPath,
  })  : rangeCtrl = TextEditingController(text: '1-$pageCount'),
        maxPagesCtrl = TextEditingController(text: '5');

  final String path;
  final int pageCount;
  final String? password;
  final List<PdfOutlineNode> outlines;
  final bool isCurrent;
  final String? tempPath;
  bool included = true;
  String splitMode = 'maxPages'; // maxPages | segments | bookmark
  int bookmarkDepth = 1;
  final TextEditingController rangeCtrl;
  final TextEditingController maxPagesCtrl;

  void dispose() {
    rangeCtrl.dispose();
    maxPagesCtrl.dispose();
  }
}

({List<List<int>> chunks, List<String?> labels}) _buildBookmarkChunks({
  required List<PdfOutlineNode> outlines,
  required Set<int> allowedPagesZeroBased,
  required int totalPages,
  required int maxDepth,
}) {
  final markers = <({int startZero, String title})>[];
  void visit(List<PdfOutlineNode> nodes, int depth) {
    if (depth > maxDepth) return;
    for (final n in nodes) {
      final pn = n.dest?.pageNumber;
      if (pn != null && pn >= 1 && pn <= totalPages) {
        markers.add((startZero: pn - 1, title: n.title));
      }
      if (depth < maxDepth && n.children.isNotEmpty) {
        visit(n.children, depth + 1);
      }
    }
  }

  visit(outlines, 1);
  if (markers.isEmpty) {
    final sorted = allowedPagesZeroBased.toList()..sort();
    return (
      chunks: sorted.isEmpty ? const [] : [sorted],
      labels: [null],
    );
  }
  markers.sort((a, b) => a.startZero.compareTo(b.startZero));
  final deduped = <({int startZero, String title})>[];
  for (final m in markers) {
    if (deduped.isEmpty || deduped.last.startZero != m.startZero) {
      deduped.add(m);
    }
  }
  final chunks = <List<int>>[];
  final labels = <String?>[];
  for (var i = 0; i < deduped.length; i++) {
    final start = deduped[i].startZero;
    final end =
        i + 1 < deduped.length ? (deduped[i + 1].startZero - 1) : (totalPages - 1);
    final chunk = <int>[
      for (var pIdx = start; pIdx <= end; pIdx++)
        if (allowedPagesZeroBased.contains(pIdx)) pIdx,
    ];
    if (chunk.isNotEmpty) {
      chunks.add(chunk);
      labels.add(deduped[i].title);
    }
  }
  return (chunks: chunks, labels: labels);
}

Future<void> showSplitDialog(
  BuildContext context,
  EditorController controller,
) async {
  if (!controller.hasDocument || controller.filePath == null) return;
  final entries = <_SplitEntry>[
    _SplitEntry(
      path: controller.filePath!,
      pageCount: controller.pageCount,
      password: controller.password,
      outlines: controller.outlineNodes,
      isCurrent: true,
    ),
  ];
  final fileNameTplCtrl = TextEditingController(text: '{name}-{index}');
  final createdSplitTemps = <String>{};
  Future<void> deleteSplitTemp(String? path) async {
    if (path == null) return;
    createdSplitTemps.remove(path);
    final f = File(path);
    if (f.existsSync()) {
      await f.delete().catchError((_) => f);
    }
  }

  var outputDir = Platform.isAndroid
      ? await PlatformFileService.ensureDefaultExportDir()
      : p.dirname(controller.filePath!);
  if (!context.mounted) return;
  var includeAnnotations = true;
  var openFolderAfter = true;

  var running = false;
  var cancelled = false;
  var processedFiles = 0;
  var totalFiles = 0;
  var outputCount = 0;

  try {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) {
          final c = ctx.appColors;
          final tasks = <SplitTaskInput>[];
          var valid = false;
          for (final e in entries) {
            if (!e.included) continue;
            final parsed = parsePageRange(e.rangeCtrl.text, e.pageCount);
            if (parsed == null) {
              valid = false;
              tasks.clear();
              break;
            }
            List<List<int>> chunks;
            List<String?>? labels;
            if (e.splitMode == 'bookmark') {
              final built = _buildBookmarkChunks(
                outlines: e.outlines,
                allowedPagesZeroBased: parsed.toSet(),
                totalPages: e.pageCount,
                maxDepth: e.bookmarkDepth,
              );
              if (built.chunks.isEmpty) {
                valid = false;
                tasks.clear();
                break;
              }
              chunks = built.chunks;
              labels = built.labels;
            } else if (e.splitMode == 'maxPages') {
              final per = int.tryParse(e.maxPagesCtrl.text.trim()) ?? 0;
              if (per <= 0) {
                valid = false;
                tasks.clear();
                break;
              }
              chunks = [
                for (var i = 0; i < parsed.length; i += per)
                  parsed.sublist(
                      i, (i + per) > parsed.length ? parsed.length : i + per),
              ];
            } else {
              chunks = splitPageSegments(parsed);
            }
            tasks.add(SplitTaskInput(
              path: e.isCurrent
                  ? controller.activeRenderPath!
                  : (e.tempPath ?? e.path),
              chunks: chunks,
              chunkLabels: labels,
              fileNameTemplate: fileNameTplCtrl.text.trim(),
              password: e.isCurrent ? controller.password : e.password,
              annotations: e.isCurrent ? controller.annotations : null,
              isCurrentDoc: e.isCurrent,
              outputStem: e.isCurrent
                  ? controller.fileStem
                  : (e.tempPath != null
                      ? p.basenameWithoutExtension(e.path)
                      : null),
            ));
            valid = true;
          }

          return CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.escape): () {
                if (!running) Navigator.of(ctx).pop();
              },
            },
            child: AlertDialog(
              title: DesktopDialogHeader(
                icon: Icons.call_split_rounded,
                title: '批量拆分 PDF',
                subtitle: '支持按固定页数或按连续页段拆分为多份 PDF（兼容 OFD 源文件）',
                onClose: running ? null : () => Navigator.of(ctx).pop(),
              ),
              content: SizedBox(
                width: 660,
                child: running
                    ? DesktopProgressPanel(
                        message:
                            '正在拆分文件 $processedFiles / $totalFiles，已输出 $outputCount 个文件…',
                        progress:
                            totalFiles > 0 ? processedFiles / totalFiles : null,
                      )
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              FilledButton.icon(
                                style: AppTheme.tonalActionButtonStyle(c),
                                onPressed: () async {
                                  final picked = await FilePicker.pickFiles(
                                    type: FileType.custom,
                                    allowedExtensions: ['pdf', 'ofd'],
                                  );
                                  if (picked.isEmpty) return;
                                  for (final f in picked) {
                                    if (f.path == null) continue;
                                    var inspectPath = f.path!;
                                    String? bridgeTemp;
                                    List<PdfOutlineNode> extOutlines = const [];
                                    if (p.extension(f.path!).toLowerCase() ==
                                        '.ofd') {
                                      try {
                                        final bridged = await const OfdToPdfBridge()
                                            .convertFile(f.path!);
                                        inspectPath = bridged.pdfPath;
                                        bridgeTemp = inspectPath;
                                        createdSplitTemps.add(bridgeTemp);
                                        extOutlines = bridged.outlines
                                            .map((o) => PdfOutlineNode(
                                                  title: o.title,
                                                  dest: o.pageIndex != null
                                                      ? PdfDest(
                                                          o.pageIndex! + 1,
                                                          PdfDestCommand.fit,
                                                          null,
                                                        )
                                                      : null,
                                                  children: const [],
                                                ))
                                            .toList();
                                      } catch (e) {
                                        controller.showToast(
                                          '无法读取 ${p.basename(f.path!)}：$e',
                                          isError: true,
                                        );
                                        continue;
                                      }
                                    }
                                    String? extPw;
                                    var wrongPw = false;
                                    PdfInspectResult? info;
                                    while (true) {
                                      final cur = await PdfEngineService
                                          .inspectDocument(
                                        inspectPath,
                                        password: extPw,
                                      );
                                      if (cur.passwordRequired) {
                                        if (!context.mounted) break;
                                        extPw = await showPasswordPromptDialog(
                                          context,
                                          wrongPassword: wrongPw,
                                        );
                                        if (extPw == null) break;
                                        wrongPw = true;
                                        continue;
                                      }
                                      info = cur;
                                      break;
                                    }
                                    if (info == null || !info.ok) {
                                      await deleteSplitTemp(bridgeTemp);
                                      if (info != null) {
                                        controller.showToast(
                                          '无法读取 ${p.basename(f.path!)}：${info.error ?? ""}',
                                          isError: true,
                                        );
                                      }
                                      continue;
                                    }
                                    if (extOutlines.isEmpty) {
                                      try {
                                        final doc = await PdfDocument.openFile(
                                          inspectPath,
                                          passwordProvider: extPw == null
                                              ? null
                                              : () => extPw!,
                                        );
                                        try {
                                          extOutlines = await doc.loadOutline();
                                        } finally {
                                          await doc.dispose();
                                        }
                                      } catch (_) {}
                                    }
                                    entries.add(_SplitEntry(
                                      path: f.path!,
                                      pageCount: info.pageCount,
                                      password: extPw,
                                      outlines: extOutlines,
                                      tempPath: bridgeTemp,
                                    ));
                                  }
                                  if (!ctx.mounted) return;
                                  setState(() {});
                                },
                                icon: const Icon(Icons.add_rounded, size: 17),
                                label: const Text('添加 PDF / OFD 文件'),
                              ),
                              const Spacer(),
                              TextButton(
                                onPressed: entries.any((e) => e.included)
                                    ? () {
                                        final removed = entries
                                            .where((e) => e.included)
                                            .toList();
                                        setState(() {
                                          for (final e in removed) {
                                            e.dispose();
                                          }
                                          entries
                                              .removeWhere((e) => e.included);
                                        });
                                        for (final e in removed) {
                                          if (e.tempPath != null) {
                                            unawaited(
                                              deleteSplitTemp(e.tempPath),
                                            );
                                          }
                                        }
                                      }
                                    : null,
                                child: const Text('移除已选'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 240),
                            child: entries.isEmpty
                                ? Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.all(24),
                                    decoration: BoxDecoration(
                                      color: c.subtleFill,
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(color: c.border),
                                    ),
                                    child: Center(
                                      child: Text(
                                        '暂无待拆分文件，请点击上方「添加 PDF / OFD 文件」',
                                        style: TextStyle(
                                          fontSize: AppTypography.body,
                                          color: c.mutedText,
                                        ),
                                      ),
                                    ),
                                  )
                                : ListView.separated(
                                    shrinkWrap: true,
                                    itemCount: entries.length,
                                    separatorBuilder: (_, _) =>
                                        const SizedBox(height: 6),
                                    itemBuilder: (_, idx) {
                                      final e = entries[idx];
                                      final rValid = parsePageRange(
                                              e.rangeCtrl.text, e.pageCount) !=
                                          null;
                                      return Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 10, vertical: 8),
                                        decoration: BoxDecoration(
                                          color: c.subtleFill,
                                          borderRadius:
                                              BorderRadius.circular(8),
                                          border: Border.all(color: c.border),
                                        ),
                                        child: Row(
                                          children: [
                                            DesktopCheckbox(
                                              value: e.included,
                                              onChanged: (v) => setState(
                                                  () => e.included = v),
                                            ),
                                            const SizedBox(width: 10),
                                            Expanded(
                                              flex: 2,
                                              child: Text(
                                                '${p.basename(e.path)} (${e.pageCount}页)',
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontSize: AppTypography.body,
                                                  fontWeight: FontWeight.w500,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 6),
                                            DesktopSelect<String>(
                                              minHeight: 34,
                                              baseColor: c.surfaceBg,
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 8,
                                                      vertical: 2),
                                              value: e.splitMode,
                                              items: [
                                                const DropdownMenuItem(
                                                  value: 'maxPages',
                                                  child: Text('按页数'),
                                                ),
                                                const DropdownMenuItem(
                                                  value: 'segments',
                                                  child: Text('按连续段'),
                                                ),
                                                if (e.outlines.isNotEmpty)
                                                  const DropdownMenuItem(
                                                    value: 'bookmark',
                                                    child: Text('按书签'),
                                                  ),
                                              ],
                                              onChanged: (v) => setState(() =>
                                                  e.splitMode = v ?? 'maxPages'),
                                            ),
                                            const SizedBox(width: 6),
                                            SizedBox(
                                              width: 106,
                                              child: TextField(
                                                controller: e.rangeCtrl,
                                                decoration: InputDecoration(
                                                  labelText: '范围',
                                                  fillColor: c.surfaceBg,
                                                  errorText:
                                                      rValid ? null : '无效',
                                                ),
                                                onChanged: (_) =>
                                                    setState(() {}),
                                              ),
                                            ),
                                            if (e.splitMode == 'maxPages') ...[
                                              const SizedBox(width: 6),
                                              SizedBox(
                                                width: 84,
                                                child: TextField(
                                                  controller: e.maxPagesCtrl,
                                                  decoration: InputDecoration(
                                                    labelText: '每份页',
                                                    fillColor: c.surfaceBg,
                                                  ),
                                                  onChanged: (_) =>
                                                      setState(() {}),
                                                ),
                                              ),
                                            ] else if (e.splitMode == 'bookmark') ...[
                                              const SizedBox(width: 6),
                                              DesktopSelect<int>(
                                                minHeight: 34,
                                                baseColor: c.surfaceBg,
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        horizontal: 8,
                                                        vertical: 2),
                                                value: e.bookmarkDepth,
                                                items: const [
                                                  DropdownMenuItem(
                                                      value: 1,
                                                      child: Text('1级书签')),
                                                  DropdownMenuItem(
                                                      value: 2,
                                                      child: Text('2级书签')),
                                                  DropdownMenuItem(
                                                      value: 3,
                                                      child: Text('3级书签')),
                                                ],
                                                onChanged: (v) => setState(() =>
                                                    e.bookmarkDepth = v ?? 1),
                                              ),
                                            ],
                                            const SizedBox(width: 6),
                                            _DialogIconAction(
                                              icon: Icons.close_rounded,
                                              tooltip: '移除',
                                              danger: true,
                                              onTap: () {
                                                late _SplitEntry removed;
                                                setState(() {
                                                  removed =
                                                      entries.removeAt(idx);
                                                });
                                                removed.dispose();
                                                if (removed.tempPath != null) {
                                                  unawaited(
                                                    deleteSplitTemp(
                                                      removed.tempPath,
                                                    ),
                                                  );
                                                }
                                              },
                                            ),
                                          ],
                                        ),
                                      );
                                    },
                                  ),
                          ),
                          const SizedBox(height: 10),
                          Container(
                            padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
                            decoration: BoxDecoration(
                              color: c.subtleFill,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: c.border),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '输出目录：$outputDir',
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: AppTypography.body,
                                      color: c.mutedText,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                TextButton(
                                  onPressed: () async {
                                    final dir =
                                        await PlatformFileService
                                            .pickExportDirectory(
                                      dialogTitle: '选择输出目录',
                                    );
                                    if (dir != null && ctx.mounted) {
                                      setState(() => outputDir = dir);
                                    }
                                  },
                                  child: const Text('选择目录'),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: fileNameTplCtrl,
                                  style: const TextStyle(fontSize: AppTypography.caption),
                                  decoration: AppTheme.compactInputDecoration(c)
                                      .copyWith(
                                    labelText:
                                        '命名模板（可用 {name}, {index}, {bookmark}）',
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              TextButton(
                                onPressed: () => setState(() =>
                                    fileNameTplCtrl.text =
                                        '{name}_p{index}_{bookmark}'),
                                child: const Text('按书签命名'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: DesktopCheckboxRow(
                                  value: includeAnnotations,
                                  label: '包含注释',
                                  onChanged: (v) =>
                                      setState(() => includeAnnotations = v),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: DesktopCheckboxRow(
                                  value: openFolderAfter,
                                  label: '完成后打开目录',
                                  onChanged: (v) =>
                                      setState(() => openFolderAfter = v),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
              ),
              actions: running
                  ? [
                      FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: AppTheme.danger,
                        ),
                        onPressed: () => setState(() => cancelled = true),
                        child: const Text('停止'),
                      ),
                    ]
                  : [
                      TextButton(
                        onPressed: () => Navigator.of(ctx).pop(),
                        child: const Text('取消'),
                      ),
                      FilledButton(
                        onPressed: valid && tasks.isNotEmpty
                            ? () async {
                                setState(() {
                                  running = true;
                                  totalFiles = tasks.length;
                                  processedFiles = 0;
                                  outputCount = 0;
                                });
                                final outcomes =
                                    await PdfEngineService.splitBatch(
                                  tasks: tasks,
                                  outputDir: outputDir,
                                  includeAnnotations: includeAnnotations,
                                  resolvedImages: controller.imageBytesCache,
                                  onProgress: (pf, tf, out) {
                                    if (ctx.mounted) {
                                      setState(() {
                                        processedFiles = pf;
                                        totalFiles = tf;
                                        outputCount = out;
                                      });
                                    }
                                  },
                                  isCancelled: () => cancelled,
                                );
                                if (ctx.mounted) Navigator.of(ctx).pop();
                                await PlatformFileService.commitSavedDirectory(
                                    outputDir);
                                final firstOut = outcomes
                                    .expand((o) => o.outputs)
                                    .firstOrNull;
                                if (!Platform.isAndroid &&
                                    openFolderAfter &&
                                    firstOut != null) {
                                  await NativeBridge.openFolder(firstOut,
                                      select: true);
                                }
                                final errList = outcomes
                                    .where((o) => !o.ok)
                                    .map((o) =>
                                        '${p.basename(o.path)}: ${o.error ?? "失败"}')
                                    .toList();
                                if (errList.isNotEmpty) {
                                  controller.addProblem(
                                      '拆分', errList.join('；'));
                                }
                                controller.showToast(
                                  cancelled
                                      ? '已停止拆分（已输出 $outputCount 个文件）'
                                      : '拆分完成：共输出 $outputCount 个文件',
                                );
                              }
                            : null,
                        child: const Text('开始拆分'),
                      ),
                    ],
            ),
          );
        },
      ),
    );
  } finally {
    fileNameTplCtrl.dispose();
    for (final e in entries) {
      e.dispose();
      await deleteSplitTemp(e.tempPath);
    }
    for (final orphanPath in createdSplitTemps.toList()) {
      await deleteSplitTemp(orphanPath);
    }
  }
}

Future<void> showOrientationUnifyDialog(
  BuildContext context,
  EditorController controller,
) async {
  if (!controller.hasDocument) return;
  OrientationPlanResult? plan;
  var analyzing = true;
  var cancelled = false;
  var progressCur = 0;
  var progressTotal = controller.pageCount;
  var started = false;

  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final c = ctx.appColors;
        if (!started) {
          started = true;
          controller
              .analyzeOrientation(
            onProgress: (cur, total) {
              if (!cancelled && ctx.mounted) {
                setState(() {
                  progressCur = cur;
                  progressTotal = total;
                });
              }
            },
          )
              .then((res) {
            if (!cancelled && ctx.mounted) {
              setState(() {
                plan = res;
                analyzing = false;
              });
            }
          });
        }

        if (analyzing) {
          return AlertDialog(
            title: const DesktopDialogHeader(
              icon: Icons.auto_fix_high_rounded,
              title: '统一页面方向',
              subtitle: '正在检测每页尺寸与内容朝向',
            ),
            content: SizedBox(
              width: 400,
              child: DesktopProgressPanel(
                message: '正在分析页面方向… ($progressCur / $progressTotal)',
                progress:
                    progressTotal > 0 ? progressCur / progressTotal : null,
              ),
            ),
            actions: [
              TextButton(
                onPressed: () {
                  cancelled = true;
                  Navigator.of(ctx).pop();
                },
                child: const Text('取消'),
              ),
            ],
          );
        }

        final pRes = plan;
        if (pRes == null || pRes.base == null) {
          return AlertDialog(
            title: DesktopDialogHeader(
              icon: Icons.auto_fix_high_rounded,
              title: '统一页面方向',
              onClose: () => Navigator.of(ctx).pop(),
            ),
            content: Text(pRes?.baseError ?? '无法判定基准方向'),
            actions: [
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('关闭'),
              ),
            ],
          );
        }

        final items = pRes.items;
        return CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.escape): () {
              cancelled = true;
              Navigator.of(ctx).pop();
            },
          },
          child: AlertDialog(
            title: DesktopDialogHeader(
              icon: Icons.auto_fix_high_rounded,
              title:
                  '统一页面方向（基准：${pRes.base == PageOrientationKind.portrait ? "纵向" : "横向"}）',
              subtitle: items.isEmpty
                  ? '页面朝向检查完成'
                  : '发现 ${items.length} 页需核对或调整',
              onClose: () {
                cancelled = true;
                Navigator.of(ctx).pop();
              },
            ),
            content: SizedBox(
              width: 600,
              child: items.isEmpty
                  ? Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: c.subtleFill,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: c.border),
                      ),
                      child: const Row(
                        children: [
                          Icon(
                            Icons.check_circle_outline_rounded,
                            size: 20,
                            color: Color(0xFF16A34A),
                          ),
                          SizedBox(width: 10),
                          Expanded(
                            child: Text('所有页面方向与内容朝向均已一致，无需调整。'),
                          ),
                        ],
                      ),
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Text(
                              '勾选需要执行的旋转项：',
                              style: TextStyle(
                                fontSize: AppTypography.body,
                                color: c.mutedText,
                              ),
                            ),
                            const Spacer(),
                            TextButton(
                              onPressed: () => setState(() {
                                for (final it in items) {
                                  it.selected = it.delta != 0;
                                }
                              }),
                              child: const Text('全选有效项'),
                            ),
                            TextButton(
                              onPressed: () => setState(() {
                                for (final it in items) {
                                  it.selected = false;
                                }
                              }),
                              child: const Text('全部不转'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 280),
                          child: ListView.separated(
                            shrinkWrap: true,
                            itemCount: items.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: 6),
                            itemBuilder: (_, idx) {
                              final item = items[idx];
                              return Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 7),
                                decoration: BoxDecoration(
                                  color: c.subtleFill,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: c.border),
                                ),
                                child: Row(
                                  children: [
                                    DesktopCheckbox(
                                      value: item.selected,
                                      onChanged: (v) => setState(
                                          () => item.selected = v),
                                    ),
                                    const SizedBox(width: 10),
                                    SizedBox(
                                      width: 74,
                                      child: Text(
                                        '第 ${item.page} 页',
                                        style: const TextStyle(
                                          fontSize: AppTypography.body,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      child: Text(
                                        item.reason.label,
                                        style: TextStyle(
                                          fontSize: AppTypography.body,
                                          color: c.mutedText,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    DesktopSelect<int>(
                                      minHeight: 32,
                                      baseColor: c.surfaceBg,
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 8, vertical: 2),
                                      value: item.delta,
                                      items: const [
                                        DropdownMenuItem(
                                            value: 0, child: Text('不转')),
                                        DropdownMenuItem(
                                            value: 90, child: Text('顺时针 90°')),
                                        DropdownMenuItem(
                                            value: 180, child: Text('旋转 180°')),
                                        DropdownMenuItem(
                                            value: 270, child: Text('逆时针 90°')),
                                      ],
                                      onChanged: (v) {
                                        if (v != null) {
                                          setState(() {
                                            item.delta = v;
                                            item.selected = v != 0;
                                          });
                                        }
                                      },
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                    ),
            ),
            actions: [
              TextButton(
                onPressed: () {
                  cancelled = true;
                  Navigator.of(ctx).pop();
                },
                child: const Text('取消'),
              ),
              if (items.isNotEmpty)
                FilledButton(
                  onPressed: () async {
                    final deltas = <int, int>{};
                    for (final it in items) {
                      if (it.selected && it.delta != 0) {
                        deltas[it.page - 1] = it.delta;
                      }
                    }
                    Navigator.of(ctx).pop();
                    if (deltas.isNotEmpty) {
                      await controller.rotatePages(deltas);
                    }
                  },
                  child: const Text('应用旋转'),
                ),
            ],
          ),
        );
      },
    ),
  );
}

Future<void> showImageToPdfDialog(
  BuildContext context,
  EditorController controller, {
  List<String> initialPaths = const [],
}) async {
  if (controller.hasDocument && controller.dirty) {
    controller.flushPendingInlineEdits();
    final choice = await showUnsavedChangesDialog(
      context,
      title: '图片转 PDF 前确认',
      fileName: controller.displayFileName,
      summary: controller.unsavedSummary,
      message: '当前文档有未保存的修改。图片转 PDF 完成后将打开新生成的 PDF，是否先保存当前文档？',
      saveLabel: '保存并继续',
      barrierDismissible: false,
    );
    if (choice == UnsavedChangesChoice.cancel) return;
    if (choice == UnsavedChangesChoice.save) {
      final saved = await controller.saveDocument();
      if (!saved) return;
    }
    if (!context.mounted) return;
  }
  var nextImgId = 0;
  final imageItems = [
    for (final path in initialPaths) (id: nextImgId++, path: path),
  ];
  var useA4 = false;
  var converting = false;
  var done = 0;
  var total = 0;
  var currentName = '';

  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final c = ctx.appColors;
        return CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.escape): () {
              if (!converting) Navigator.of(ctx).pop();
            },
          },
          child: AlertDialog(
            title: DesktopDialogHeader(
              icon: Icons.photo_library_outlined,
              title: '图片转 PDF',
              subtitle: '支持拖拽排序 PNG/JPEG 图片并生成单份 PDF',
              onClose: converting ? null : () => Navigator.of(ctx).pop(),
            ),
            content: SizedBox(
              width: 520,
              child: converting
                  ? DesktopProgressPanel(
                      message: '已转换 $done / $total',
                      detail: currentName,
                      progress: total > 0 ? done / total : null,
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            FilledButton.icon(
                              style: AppTheme.tonalActionButtonStyle(c),
                              onPressed: () async {
                                final picked = await FilePicker.pickFiles(
                                  type: FileType.custom,
                                  allowedExtensions: ['png', 'jpg', 'jpeg'],
                                );
                                if (picked.isEmpty) return;
                                for (final f in picked) {
                                  if (f.path == null) continue;
                                  final u8 = await File(f.path!)
                                      .openRead(0, 12)
                                      .expand((x) => x)
                                      .toList();
                                  if (u8.length >= 8 &&
                                      ((u8[0] == 0x89 && u8[1] == 0x50) ||
                                          (u8[0] == 0xFF && u8[1] == 0xD8))) {
                                    if (imageItems.length <
                                        ImageToPdfService.maxImages) {
                                      imageItems.add((
                                        id: nextImgId++,
                                        path: f.path!,
                                      ));
                                    }
                                  } else {
                                    controller.showToast(
                                      '已跳过非 PNG/JPEG 图片：${p.basename(f.path!)}',
                                      isError: true,
                                    );
                                  }
                                }
                                if (!ctx.mounted) return;
                                setState(() {});
                              },
                              icon: const Icon(
                                Icons.add_photo_alternate_outlined,
                                size: 17,
                              ),
                              label: const Text('添加图片'),
                            ),
                            const Spacer(),
                            Text(
                              '共 ${imageItems.length} 张（上限 ${ImageToPdfService.maxImages}）',
                              style: TextStyle(
                                fontSize: AppTypography.body,
                                color: c.mutedText,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 220),
                          child: imageItems.isEmpty
                              ? Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.all(24),
                                  decoration: BoxDecoration(
                                    color: c.subtleFill,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: c.border),
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.image_outlined,
                                        size: 28,
                                        color: c.mutedText,
                                      ),
                                      const SizedBox(height: 8),
                                      Text(
                                        '请添加 PNG 或 JPEG 图片',
                                        style: TextStyle(
                                          fontSize: AppTypography.body,
                                          color: c.mutedText,
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              : ReorderableListView.builder(
                                  shrinkWrap: true,
                                  buildDefaultDragHandles: false,
                                  itemCount: imageItems.length,
                                  onReorderItem: (oldIndex, newIndex) {
                                    setState(() {
                                      final item =
                                          imageItems.removeAt(oldIndex);
                                      imageItems.insert(newIndex, item);
                                    });
                                  },
                                  itemBuilder: (_, idx) {
                                    final item = imageItems[idx];
                                    return Padding(
                                      key: ValueKey('img_${item.id}'),
                                      padding: const EdgeInsets.only(bottom: 6),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 10, vertical: 7),
                                        decoration: BoxDecoration(
                                          color: c.subtleFill,
                                          borderRadius:
                                              BorderRadius.circular(8),
                                          border: Border.all(color: c.border),
                                        ),
                                        child: Row(
                                          children: [
                                            ReorderableDragStartListener(
                                              index: idx,
                                              child: MouseRegion(
                                                cursor: SystemMouseCursors.grab,
                                                child: Icon(
                                                  Icons.drag_indicator_rounded,
                                                  size: 16,
                                                  color: c.mutedText,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Icon(
                                              Icons.image_outlined,
                                              size: 17,
                                              color: c.accent,
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Text(
                                                p.basename(item.path),
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontSize: AppTypography.body,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 6),
                                            _DialogIconAction(
                                              icon: Icons.close_rounded,
                                              tooltip: '移除',
                                              danger: true,
                                              onTap: () => setState(() =>
                                                  imageItems.removeAt(idx)),
                                            ),
                                          ],
                                        ),
                                      ),
                                    );
                                  },
                                ),
                        ),
                        const SizedBox(height: 12),
                        const DesktopFieldLabel('页面尺寸模式'),
                        const SizedBox(height: 6),
                        DesktopSegmentedControl<bool>(
                          value: useA4,
                          options: const [
                            DesktopSegmentedOption(
                              value: false,
                              icon: Icons.aspect_ratio_rounded,
                              label: '按图像像素 (无留白)',
                            ),
                            DesktopSegmentedOption(
                              value: true,
                              icon: Icons.description_outlined,
                              label: 'A4 自动适配方向',
                            ),
                          ],
                          onChanged: (v) => setState(() => useA4 = v),
                        ),
                      ],
                    ),
            ),
            actions: converting
                ? null
                : [
                    TextButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      child: const Text('取消'),
                    ),
                    FilledButton(
                      onPressed: imageItems.isEmpty
                          ? null
                          : () async {
                              final savePath = await NativeBridge.pickSaveFile(
                                dialogTitle: '保存生成的 PDF',
                                fileName: '图片合成.pdf',
                                filterLabel: 'PDF 文档 (*.pdf)',
                                ext: 'pdf',
                              );
                              if (savePath == null || !ctx.mounted) return;
                              setState(() {
                                converting = true;
                                done = 0;
                                total = imageItems.length;
                              });
                              await controller.convertImagesToPdf(
                                imagePaths: [
                                  for (final item in imageItems) item.path,
                                ],
                                targetPath: savePath,
                                useA4: useA4,
                                allowReplaceDirty: true,
                                onProgress: (d, t, name) {
                                  if (ctx.mounted) {
                                    setState(() {
                                      done = d;
                                      total = t;
                                      currentName = name;
                                    });
                                  }
                                },
                              );
                              if (ctx.mounted) Navigator.of(ctx).pop();
                            },
                      child: const Text('开始生成 PDF'),
                    ),
                  ],
          ),
        );
      },
    ),
  );
}

class _DialogIconAction extends StatelessWidget {
  const _DialogIconAction({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.enabled = true,
    this.danger = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool enabled;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    return DesktopHoverContainer(
      tooltip: tooltip,
      semanticLabel: tooltip,
      enabled: enabled,
      onTap: enabled ? onTap : null,
      width: 28,
      height: 28,
      borderRadius: 6,
      hoverColor: danger ? AppTheme.danger.withValues(alpha: 0.1) : c.hoverFill,
      hoverBorderColor:
          danger ? AppTheme.danger.withValues(alpha: 0.45) : c.hoverBorder,
      pressedColor:
          danger ? AppTheme.danger.withValues(alpha: 0.18) : c.accentSoft,
      builder: (context, hovered, _) => Center(
        child: Icon(
          icon,
          size: 15,
          color: !enabled
              ? c.mutedText.withValues(alpha: 0.35)
              : hovered
                  ? (danger ? AppTheme.danger : c.accent)
                  : c.mutedText,
        ),
      ),
    );
  }
}
