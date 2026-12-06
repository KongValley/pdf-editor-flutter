import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../models/annotation_model.dart';
import '../../models/app_settings.dart';
import '../../models/document_models.dart';
import '../../services/image_to_pdf_service.dart';
import '../../services/native_bridge.dart';
import '../../services/pdf_engine_service.dart';
import '../../services/recent_and_log_service.dart';
import '../../services/system_fonts_service.dart';
import '../../services/ofd/ofd_models.dart';
import '../../state/editor_controller.dart';
import '../../utils/page_range.dart';
import '../theme/app_theme.dart';
import '../widgets/app_brand_logo.dart';
import '../widgets/desktop_controls.dart';
import '../widgets/hover_feedback.dart';

enum UnsavedChangesChoice { save, discard, cancel }

Future<void> showOfdSealsDialog(
  BuildContext context,
  EditorController controller,
) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) {
      final c = ctx.appColors;
      final seals = controller.ofdSeals;
      return AlertDialog(
        title: DesktopDialogHeader(
          icon: Icons.verified_outlined,
          title: 'OFD 电子签章',
          subtitle: controller.displayFileName,
          onClose: () => Navigator.of(ctx).pop(),
        ),
        content: SizedBox(
          width: 520,
          child: seals.isEmpty
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '当前 OFD 未发现可解析的电子签章。',
                      style: TextStyle(fontSize: AppTypography.body),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Phase 1 仅渲染签章并读取签章元数据，不执行在线验证或 SM2 密码学验签。',
                      style: TextStyle(
                        fontSize: AppTypography.caption,
                        color: c.mutedText,
                        height: 1.45,
                      ),
                    ),
                  ],
                )
              : SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var index = 0; index < seals.length; index++) ...[
                        if (index > 0) const SizedBox(height: 8),
                        _OfdSealCard(
                          seal: seals[index],
                          onPageTap: (page) {
                            Navigator.of(ctx).pop();
                            controller.jumpToPage(page);
                          },
                        ),
                      ],
                      const SizedBox(height: 12),
                      Text(
                        'Phase 1 仅渲染签章并读取签章元数据，不执行在线验证或 SM2 密码学验签。',
                        style: TextStyle(
                          fontSize: AppTypography.caption,
                          color: c.mutedText,
                          height: 1.45,
                        ),
                      ),
                    ],
                  ),
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
        ],
      );
    },
  );
}

class _OfdSealCard extends StatelessWidget {
  const _OfdSealCard({required this.seal, required this.onPageTap});

  final OfdSealInfo seal;
  final ValueChanged<int> onPageTap;

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    String formatTime(DateTime? value) =>
        value == null ? '—' : value.toLocal().toString().split('.').first;
    final pages = seal.pageNumbers.isNotEmpty
        ? seal.pageNumbers
        : (seal.pageRef == null ? const <int>[] : [seal.pageRef!]);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.subtleFill,
        borderRadius: BorderRadius.circular(AppTheme.controlRadius),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                seal.isVector ? Icons.polyline_outlined : Icons.image_outlined,
                size: 18,
                color: c.accent,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  seal.sealName,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTypography.body,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                seal.isVector ? '矢量子OFD印章' : '图片印章',
                style: TextStyle(
                  fontSize: AppTypography.caption,
                  color: c.mutedText,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '签章人：${seal.signerName ?? '—'}',
            style: TextStyle(fontSize: AppTypography.caption),
          ),
          Text(
            '服务商：${seal.providerName ?? '—'}',
            style: TextStyle(fontSize: AppTypography.caption),
          ),
          Text(
            '签署时间：${formatTime(seal.signTime)}',
            style: TextStyle(fontSize: AppTypography.caption),
          ),
          Text(
            '有效期：${formatTime(seal.validFrom)} 至 ${formatTime(seal.validTo)}',
            style: TextStyle(fontSize: AppTypography.caption),
          ),
          if (pages.isNotEmpty) ...[
            const SizedBox(height: 5),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final page in pages)
                  TextButton(
                    onPressed: () => onPageTap(page),
                    style: TextButton.styleFrom(
                      padding: EdgeInsets.zero,
                      minimumSize: const Size(1, 28),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: Text(
                      '跳转到第 $page 页',
                      style: const TextStyle(fontSize: AppTypography.caption),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

Future<UnsavedChangesChoice> showUnsavedChangesDialog(
  BuildContext context, {
  required String title,
  required String message,
  required String saveLabel,
  String? fileName,
  String? summary,
  bool barrierDismissible = false,
}) async {
  final res = await showDialog<UnsavedChangesChoice>(
    context: context,
    barrierDismissible: barrierDismissible,
    builder: (ctx) {
      final c = ctx.appColors;
      return CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              Navigator.of(ctx).pop(UnsavedChangesChoice.cancel),
        },
        child: AlertDialog(
          title: DesktopDialogHeader(
            icon: Icons.warning_amber_rounded,
            iconColor: AppTheme.warning,
            iconBackground: const Color(0xFFF59E0B).withValues(alpha: 0.16),
            title: title,
            subtitle: (fileName != null && fileName.isNotEmpty) ? fileName : null,
          ),
          content: SizedBox(
            width: 408,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (summary != null && summary.isNotEmpty) ...[
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: c.subtleFill,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: c.border),
                    ),
                    child: Text(
                      '未保存内容：$summary',
                      style: TextStyle(
                        fontSize: AppTypography.caption,
                        color: c.mutedText,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
                Text(
                  message,
                  style: TextStyle(
                    fontSize: AppTypography.body,
                    height: 1.55,
                    color: Theme.of(ctx)
                        .colorScheme
                        .onSurface
                        .withValues(alpha: 0.88),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () =>
                  Navigator.of(ctx).pop(UnsavedChangesChoice.cancel),
              child: const Text('取消'),
            ),
            OutlinedButton(
              onPressed: () =>
                  Navigator.of(ctx).pop(UnsavedChangesChoice.discard),
              style: AppTheme.dangerOutlinedButtonStyle(c),
              child: const Text('不保存'),
            ),
            FilledButton.icon(
              autofocus: true,
              onPressed: () => Navigator.of(ctx).pop(UnsavedChangesChoice.save),
              icon: const Icon(Icons.save_rounded, size: 16),
              label: Text(saveLabel),
            ),
          ],
        ),
      );
    },
  );
  return res ?? UnsavedChangesChoice.cancel;
}

class DialogControllersHost extends StatefulWidget {
  const DialogControllersHost({
    super.key,
    required this.controllers,
    required this.builder,
  });

  final List<TextEditingController> controllers;
  final WidgetBuilder builder;

  @override
  State<DialogControllersHost> createState() => _DialogControllersHostState();
}

class _DialogControllersHostState extends State<DialogControllersHost> {
  @override
  void dispose() {
    for (final c in widget.controllers) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

Future<String?> showPasswordPromptDialog(
  BuildContext context, {
  bool wrongPassword = false,
}) async {
  final ctrl = TextEditingController();
  var obscure = true;
  return await showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => DialogControllersHost(
      controllers: [ctrl],
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) {
          final c = ctx.appColors;
          return CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.escape): () =>
                  Navigator.of(ctx).pop(null),
            },
            child: AlertDialog(
              title: const DesktopDialogHeader(
                icon: Icons.lock_outline_rounded,
                title: '输入 PDF 密码',
                subtitle: '此文档受密码保护，请解锁后查看',
              ),
              content: SizedBox(
                width: 368,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (wrongPassword)
                      Container(
                        width: double.infinity,
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0x18DC2626),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: const Color(0x55DC2626),
                          ),
                        ),
                        child: const Row(
                          children: [
                            Icon(
                              Icons.error_outline_rounded,
                              size: 16,
                              color: AppTheme.danger,
                            ),
                            SizedBox(width: 6),
                            Text(
                              '密码错误，请重新输入',
                              style: TextStyle(
                                color: AppTheme.danger,
                                fontSize: AppTypography.body,
                              ),
                            ),
                          ],
                        ),
                      ),
                    TextField(
                      controller: ctrl,
                      obscureText: obscure,
                      autofocus: true,
                      decoration: AppTheme.compactInputDecoration(
                        c,
                        hintText: '请输入文档打开密码',
                        suffixIcon: IconButton(
                          icon: Icon(
                            obscure
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                            size: 18,
                          ),
                          tooltip: obscure ? '显示密码' : '隐藏密码',
                          onPressed: () => setState(() => obscure = !obscure),
                        ),
                      ),
                      onSubmitted: (v) => Navigator.of(ctx).pop(v),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(null),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () => Navigator.of(ctx).pop(ctrl.text),
                  child: const Text('解锁打开'),
                ),
              ],
            ),
          );
        },
      ),
    ),
  );
}

enum ExportFormatChoice { pdf, pngEach, jpgEach, pngLongV, pngLongH, txt }

class PageRangeDialogResult {
  const PageRangeDialogResult({
    required this.pagesZeroBased,
    this.includeAnnotations = true,
    this.exportFormat = ExportFormatChoice.pdf,
    this.printQuality = PrintQuality.standard,
    this.dpi = 144.0,
    this.jpegQuality = 90,
  });

  final List<int> pagesZeroBased;
  final bool includeAnnotations;
  final ExportFormatChoice exportFormat;
  final PrintQuality printQuality;
  final double dpi;
  final int jpegQuality;
}

Future<PageRangeDialogResult?> showPageRangeDialog(
  BuildContext context, {
  required String title,
  required int totalPages,
  String initialRange = '',
  bool showIncludeAnnotations = false,
  bool showExportOptions = false,
  bool showPrintOptions = false,
  String confirmLabel = '确定',
}) async {
  final rangeCtrl = TextEditingController(
    text: initialRange.isEmpty ? '1-$totalPages' : initialRange,
  );
  var includeAnnots = true;
  var exportFormat = ExportFormatChoice.pdf;
  var printQuality = PrintQuality.standard;
  var dpi = 144.0;
  var jpegQuality = 90;

  final isDelete = title.contains('删除');
  final headerIcon = showPrintOptions
      ? Icons.print_outlined
      : showExportOptions
          ? Icons.ios_share_rounded
          : isDelete
              ? Icons.delete_sweep_outlined
              : Icons.content_cut_rounded;

  return await showDialog<PageRangeDialogResult>(
    context: context,
    builder: (ctx) => DialogControllersHost(
      controllers: [rangeCtrl],
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) {
          final c = ctx.appColors;
          final parsed = parsePageRange(rangeCtrl.text, totalPages);
          final valid = parsed != null && parsed.isNotEmpty;
          return AlertDialog(
            title: DesktopDialogHeader(
              icon: headerIcon,
              iconColor: isDelete ? AppTheme.danger : null,
              iconBackground:
                  isDelete ? AppTheme.danger.withValues(alpha: 0.14) : null,
              title: title,
              subtitle: '共 $totalPages 页，示例：1-3,5,8',
              onClose: () => Navigator.of(ctx).pop(null),
            ),
            content: SizedBox(
              width: 410,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const DesktopFieldLabel('页码范围'),
                  const SizedBox(height: 6),
                  TextField(
                    controller: rangeCtrl,
                    autofocus: true,
                    decoration: AppTheme.compactInputDecoration(
                      c,
                      hintText: '1-$totalPages',
                      errorText: valid ? null : '请输入有效的 1-$totalPages 范围',
                    ),
                    onChanged: (_) => setState(() {}),
                    onSubmitted: (_) {
                      if (valid) {
                        Navigator.of(ctx).pop(PageRangeDialogResult(
                          pagesZeroBased: parsed,
                          includeAnnotations: includeAnnots,
                          exportFormat: exportFormat,
                          printQuality: printQuality,
                          dpi: dpi,
                          jpegQuality: jpegQuality,
                        ));
                      }
                    },
                  ),
                  const SizedBox(height: 6),
                  Text(
                    valid ? '将处理 ${parsed.length} 页' : '范围无效',
                    style: TextStyle(
                      fontSize: AppTypography.caption,
                      fontWeight: FontWeight.w500,
                      color: valid ? c.accent : AppTheme.danger,
                    ),
                  ),
                  if (showExportOptions) ...[
                    const SizedBox(height: 14),
                    const DesktopFieldLabel('导出格式'),
                    const SizedBox(height: 6),
                    DesktopSelect<ExportFormatChoice>(
                      isExpanded: true,
                      value: exportFormat,
                      items: const [
                        DropdownMenuItem(
                          value: ExportFormatChoice.pdf,
                          child: Text('PDF 文档'),
                        ),
                        DropdownMenuItem(
                          value: ExportFormatChoice.pngEach,
                          child: Text('PNG 图片（逐页多图）'),
                        ),
                        DropdownMenuItem(
                          value: ExportFormatChoice.jpgEach,
                          child: Text('JPG 图片（逐页多图）'),
                        ),
                        DropdownMenuItem(
                          value: ExportFormatChoice.pngLongV,
                          child: Text('PNG 拼接长图（纵向）'),
                        ),
                        DropdownMenuItem(
                          value: ExportFormatChoice.pngLongH,
                          child: Text('PNG 拼接长图（横向）'),
                        ),
                        DropdownMenuItem(
                          value: ExportFormatChoice.txt,
                          child: Text('提取纯文本 (.txt)'),
                        ),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => exportFormat = v);
                      },
                    ),
                    if (exportFormat == ExportFormatChoice.pngEach ||
                        exportFormat == ExportFormatChoice.jpgEach ||
                        exportFormat == ExportFormatChoice.pngLongV ||
                        exportFormat == ExportFormatChoice.pngLongH) ...[
                      const SizedBox(height: 12),
                      const DesktopFieldLabel('导出分辨率 (DPI)'),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        children: [
                          for (final d in const [72.0, 144.0, 150.0, 300.0, 600.0])
                            ChoiceChip(
                              label: Text('${d.toInt()}'),
                              selected: (dpi - d).abs() < 1.0,
                              onSelected: (_) => setState(() => dpi = d),
                            ),
                        ],
                      ),
                    ],
                    if (exportFormat == ExportFormatChoice.jpgEach) ...[
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          const DesktopFieldLabel('JPG 压缩质量'),
                          const Spacer(),
                          Text('$jpegQuality%',
                              style: const TextStyle(fontSize: AppTypography.body)),
                        ],
                      ),
                      Slider(
                        min: 50,
                        max: 100,
                        divisions: 50,
                        value: jpegQuality.toDouble(),
                        onChanged: (v) => setState(() => jpegQuality = v.round()),
                      ),
                    ],
                  ],
                  if (showPrintOptions) ...[
                    const SizedBox(height: 14),
                    const DesktopFieldLabel('清晰度'),
                    const SizedBox(height: 6),
                    DesktopSelect<PrintQuality>(
                      isExpanded: true,
                      value: printQuality,
                      items: [
                        for (final q in PrintQuality.values)
                          DropdownMenuItem(value: q, child: Text(q.label)),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => printQuality = v);
                      },
                    ),
                  ],
                  if (showIncludeAnnotations) ...[
                    const SizedBox(height: 12),
                    DesktopCheckboxRow(
                      value: includeAnnots,
                      label: '包含注释',
                      onChanged: (v) => setState(() => includeAnnots = v),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(null),
                child: const Text('取消'),
              ),
              FilledButton(
                style: isDelete
                    ? FilledButton.styleFrom(backgroundColor: AppTheme.danger)
                    : null,
                onPressed: valid
                    ? () => Navigator.of(ctx).pop(PageRangeDialogResult(
                          pagesZeroBased: parsed,
                          includeAnnotations: includeAnnots,
                          exportFormat: exportFormat,
                          printQuality: printQuality,
                        ))
                    : null,
                child: Text(confirmLabel),
              ),
            ],
          );
        },
      ),
    ),
  );
}

Future<void> showPageNumberDialog(
  BuildContext context,
  EditorController controller,
) async {
  final rangeCtrl = TextEditingController();
  final startCtrl = TextEditingController(text: '1');
  final sizeCtrl = TextEditingController(text: '11');
  final marginCtrl = TextEditingController(text: '24');
  var format = PageNumberFormat.zhPageTotal;
  var position = PageNumberPosition.bottomCenter;

  await showDialog<void>(
    context: context,
    builder: (ctx) => DialogControllersHost(
      controllers: [rangeCtrl, startCtrl, sizeCtrl, marginCtrl],
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) {
          final c = ctx.appColors;
          final total = controller.pageCount;
          final pages = rangeCtrl.text.trim().isEmpty
              ? List<int>.generate(total, (i) => i)
              : parsePageRange(rangeCtrl.text, total);
          final parsedStart = int.tryParse(startCtrl.text.trim());
          final parsedSize = double.tryParse(sizeCtrl.text.trim());
          final parsedMargin = double.tryParse(marginCtrl.text.trim());
          final startOk = parsedStart != null && parsedStart >= 0;
          final sizeOk =
              parsedSize != null && parsedSize >= 6 && parsedSize <= 72;
          final marginOk =
              parsedMargin != null && parsedMargin >= 0 && parsedMargin <= 200;
          final valid = pages != null && startOk && sizeOk && marginOk;
          final sampleStart = startOk ? parsedStart : 1;
          final sampleTotal =
              pages == null ? total : sampleStart + pages.length - 1;

          return AlertDialog(
            title: DesktopDialogHeader(
              icon: Icons.format_list_numbered_rounded,
              title: '添加页码',
              subtitle: '批量为文档页面写入页码编号（共 $total 页）',
              onClose: () => Navigator.of(ctx).pop(),
            ),
            content: SizedBox(
              width: 460,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: rangeCtrl,
                    decoration: InputDecoration(
                      labelText: '页码范围（留空表示全部 $total 页）',
                      hintText: '例如 1-$total',
                      errorText: pages == null ? '页码范围无效' : null,
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const DesktopFieldLabel('编号格式'),
                            const SizedBox(height: 5),
                            DesktopSelect<PageNumberFormat>(
                              isExpanded: true,
                              value: format,
                              items: [
                                for (final f in PageNumberFormat.values)
                                  DropdownMenuItem(
                                    value: f,
                                    child: Text(
                                      f.label,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                              ],
                              onChanged: (v) {
                                if (v != null) setState(() => format = v);
                              },
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const DesktopFieldLabel('位置'),
                            const SizedBox(height: 5),
                            DesktopSelect<PageNumberPosition>(
                              isExpanded: true,
                              value: position,
                              items: [
                                for (final pos in PageNumberPosition.values)
                                  DropdownMenuItem(
                                    value: pos,
                                    child: Text(
                                      pos.label,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                              ],
                              onChanged: (v) {
                                if (v != null) setState(() => position = v);
                              },
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: startCtrl,
                          decoration: InputDecoration(
                            labelText: '起始页码',
                            errorText: startOk ? null : '需 >= 0 整数',
                          ),
                          onChanged: (_) => setState(() {}),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: sizeCtrl,
                          decoration: InputDecoration(
                            labelText: '字号 (pt)',
                            errorText: sizeOk ? null : '6 ~ 72',
                          ),
                          onChanged: (_) => setState(() {}),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: marginCtrl,
                          decoration: InputDecoration(
                            labelText: '边距 (pt)',
                            errorText: marginOk ? null : '0 ~ 200',
                          ),
                          onChanged: (_) => setState(() {}),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: c.subtleFill,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: c.border),
                    ),
                    child: Row(
                      children: [
                        Text(
                          '预览样例',
                          style: TextStyle(
                            fontSize: AppTypography.caption,
                            color: c.mutedText,
                          ),
                        ),
                        const Spacer(),
                        Text(
                          format.format(sampleStart, sampleTotal),
                          style: TextStyle(
                            fontSize: AppTypography.body,
                            fontWeight: FontWeight.w600,
                            color: c.accent,
                          ),
                        ),
                      ],
                    ),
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
                onPressed: valid
                    ? () async {
                        Navigator.of(ctx).pop();
                        await controller.applyPageNumbers(
                          pagesZeroBased: pages,
                          format: format,
                          startNumber: parsedStart,
                          position: position,
                          fontSize: parsedSize,
                          marginPt: parsedMargin,
                        );
                      }
                    : null,
                child: const Text('确定添加'),
              ),
            ],
          );
        },
      ),
    ),
  );
}

Future<void> showWatermarkDialog(
  BuildContext context,
  EditorController controller,
) async {
  const uuid = Uuid();
  final rangeCtrl = TextEditingController();
  final textCtrl = TextEditingController(text: '机密');
  final sizeCtrl = TextEditingController(text: '44');
  final presetNameCtrl = TextEditingController(text: '我的水印预设');
  var isImageMode = false;
  String? imagePath;
  Uint8List? imageBytes;
  var imageScale = 0.28;
  var opacity = 0.18;
  var rotation = 45.0;
  var tile = true;
  var spacingX = 240.0;
  var spacingY = 180.0;
  var colorHex = '#e03131';

  await showDialog<void>(
    context: context,
    builder: (ctx) => DialogControllersHost(
      controllers: [rangeCtrl, textCtrl, sizeCtrl, presetNameCtrl],
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) {
          final c = ctx.appColors;
          final total = controller.pageCount;
          final pages = rangeCtrl.text.trim().isEmpty
              ? List<int>.generate(total, (i) => i)
              : parsePageRange(rangeCtrl.text, total);
          final textOk = isImageMode || textCtrl.text.trim().isNotEmpty;
          final parsedSize = double.tryParse(sizeCtrl.text.trim());
          final sizeOk = isImageMode ||
              (parsedSize != null && parsedSize >= 8 && parsedSize <= 180);
          final imgOk = !isImageMode || imageBytes != null;
          final valid = pages != null && textOk && sizeOk && imgOk;
          final savedPresets = controller.appSettings.watermarkPresets;

          return AlertDialog(
            title: DesktopDialogHeader(
              icon: Icons.branding_watermark_outlined,
              title: '添加水印（文字 / Logo 图片）',
              subtitle: '支持自定义平铺间距与保存常用水印预设',
              onClose: () => Navigator.of(ctx).pop(),
            ),
            content: SizedBox(
              width: 480,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (savedPresets.isNotEmpty) ...[
                      Text(
                        '已保存水印预设（点击应用）',
                        style: TextStyle(
                            fontSize: AppTypography.caption, color: c.mutedText),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final wp in savedPresets)
                            InputChip(
                              label: Text(wp.name,
                                  style: const TextStyle(
                                      fontSize: AppTypography.caption)),
                              onPressed: () async {
                                Uint8List? loadedBytes;
                                if (wp.isImage &&
                                    wp.imagePath != null &&
                                    File(wp.imagePath!).existsSync()) {
                                  loadedBytes =
                                      await File(wp.imagePath!).readAsBytes();
                                }
                                if (!ctx.mounted) return;
                                setState(() {
                                  isImageMode = wp.isImage && loadedBytes != null;
                                  textCtrl.text = wp.text;
                                  sizeCtrl.text = wp.fontSize.round().toString();
                                  imagePath = wp.imagePath;
                                  imageBytes = loadedBytes;
                                  opacity = wp.opacity.clamp(0.05, 0.9);
                                  rotation = wp.angleDeg.toDouble().clamp(-90, 90);
                                  tile = wp.tiled;
                                  spacingX = wp.spacingX.clamp(80, 500);
                                  spacingY = wp.spacingY.clamp(60, 500);
                                  colorHex = wp.colorHex;
                                });
                              },
                              onDeleted: () {
                                controller.removeWatermarkPreset(wp.id);
                                setState(() {});
                              },
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                    ],
                    SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(value: false, label: Text('文字水印')),
                        ButtonSegment(value: true, label: Text('图片 / Logo 水印')),
                      ],
                      selected: {isImageMode},
                      onSelectionChanged: (s) =>
                          setState(() => isImageMode = s.first),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: rangeCtrl,
                      decoration: InputDecoration(
                        labelText: '页码范围（留空表示全部 $total 页）',
                        errorText: pages == null ? '页码范围无效' : null,
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                    const SizedBox(height: 10),
                    if (!isImageMode) ...[
                      Row(
                        children: [
                          Expanded(
                            flex: 2,
                            child: TextField(
                              controller: textCtrl,
                              decoration: InputDecoration(
                                labelText: '水印文字',
                                errorText: textOk ? null : '请输入水印文字',
                              ),
                              onChanged: (_) => setState(() {}),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextField(
                              controller: sizeCtrl,
                              decoration: InputDecoration(
                                labelText: '字号 (pt)',
                                errorText: sizeOk ? null : '8 ~ 180',
                              ),
                              onChanged: (_) => setState(() {}),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          const DesktopFieldLabel('颜色'),
                          const SizedBox(width: 10),
                          for (final hex in kAnnotationPalette)
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: HoverStateBuilder(
                                enabled: true,
                                onTap: () => setState(() => colorHex = hex),
                                builder: (context, hovered, pressed) {
                                  final selected = colorHex == hex;
                                  return AnimatedScale(
                                    scale: pressed
                                        ? 0.92
                                        : hovered
                                            ? 1.15
                                            : 1.0,
                                    duration: const Duration(milliseconds: 100),
                                    child: Container(
                                      width: 22,
                                      height: 22,
                                      decoration: BoxDecoration(
                                        color: hexToColor(hex),
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color: selected
                                              ? c.accent
                                              : hovered
                                                  ? c.accent.withValues(alpha: 0.75)
                                                  : Colors.black26,
                                          width: (selected || hovered) ? 2.5 : 1,
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                        ],
                      ),
                    ] else ...[
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              imagePath == null
                                  ? '未选择 Logo / 图片文件'
                                  : '已选：${p.basename(imagePath!)}',
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: AppTypography.body,
                                color: imagePath == null
                                    ? AppTheme.danger
                                    : c.mutedText,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton.icon(
                            onPressed: () async {
                              final picked = await FilePicker.pickFile(
                                dialogTitle: '选择水印图片（推荐透明背景 PNG）',
                                type: FileType.custom,
                                allowedExtensions:
                                    ImageToPdfService.supportedExtensions,
                              );
                              final fp = picked?.path;
                              if (fp == null || !ctx.mounted) return;
                              final bytes = await File(fp).readAsBytes();
                              setState(() {
                                imagePath = fp;
                                imageBytes = bytes;
                              });
                            },
                            icon: const Icon(Icons.image_outlined, size: 15),
                            label: const Text('选择图片…'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          const DesktopFieldLabel('Logo 相对页宽大小'),
                          const Spacer(),
                          Text('${(imageScale * 100).round()}%',
                              style: const TextStyle(fontSize: AppTypography.body)),
                        ],
                      ),
                      Slider(
                        min: 0.08,
                        max: 0.75,
                        value: imageScale,
                        onChanged: (v) => setState(() => imageScale = v),
                      ),
                    ],
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        const DesktopFieldLabel('不透明度'),
                        const Spacer(),
                        Text(
                          '${(opacity * 100).round()}%',
                          style: const TextStyle(
                            fontSize: AppTypography.body,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                    Slider(
                      min: 0.05,
                      max: 0.9,
                      value: opacity,
                      onChanged: (v) => setState(() => opacity = v),
                    ),
                    Row(
                      children: [
                        const DesktopFieldLabel('旋转角度'),
                        const Spacer(),
                        Text(
                          '${rotation.round()}°',
                          style: const TextStyle(
                            fontSize: AppTypography.body,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                    Slider(
                      min: -90,
                      max: 90,
                      divisions: 36,
                      value: rotation,
                      onChanged: (v) => setState(() => rotation = v),
                    ),
                    DesktopCheckboxRow(
                      value: tile,
                      label: '铺满页面（否则居中单条）',
                      onChanged: (v) => setState(() => tile = v),
                    ),
                    if (tile) ...[
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('横向间距 ${spacingX.round()} pt',
                                    style: TextStyle(
                                        fontSize: AppTypography.caption,
                                        color: c.mutedText)),
                                Slider(
                                  min: 100,
                                  max: 500,
                                  value: spacingX,
                                  onChanged: (v) =>
                                      setState(() => spacingX = v),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('纵向间距 ${spacingY.round()} pt',
                                    style: TextStyle(
                                        fontSize: AppTypography.caption,
                                        color: c.mutedText)),
                                Slider(
                                  min: 80,
                                  max: 500,
                                  value: spacingY,
                                  onChanged: (v) =>
                                      setState(() => spacingY = v),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: presetNameCtrl,
                            decoration: AppTheme.compactInputDecoration(c)
                                .copyWith(hintText: '预设名称'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton.icon(
                          onPressed: () {
                            final name = presetNameCtrl.text.trim();
                            if (name.isEmpty) return;
                            controller.addWatermarkPreset(
                              SavedWatermarkPreset(
                                id: uuid.v4(),
                                name: name,
                                isImage: isImageMode,
                                text: textCtrl.text.trim(),
                                imagePath: imagePath,
                                fontSize: parsedSize ?? 44,
                                opacity: opacity,
                                angleDeg: rotation.round(),
                                colorHex: colorHex,
                                tiled: tile,
                                spacingX: spacingX,
                                spacingY: spacingY,
                              ),
                            );
                            setState(() {});
                          },
                          icon: const Icon(Icons.bookmark_add_outlined, size: 15),
                          label: const Text('保存为预设'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: valid
                    ? () async {
                        Navigator.of(ctx).pop();
                        await controller.applyWatermark(
                          pagesZeroBased: pages,
                          text: textCtrl.text.trim(),
                          fontSize: parsedSize ?? 44,
                          opacity: opacity,
                          rotationDeg: rotation,
                          tile: tile,
                          colorHex: colorHex,
                          imageBytes: isImageMode ? imageBytes : null,
                          imageScale: imageScale,
                          spacingX: tile ? spacingX : null,
                          spacingY: tile ? spacingY : null,
                        );
                      }
                    : null,
                child: const Text('确定添加'),
              ),
            ],
          );
        },
      ),
    ),
  );
}

Future<void> showProblemsDialog(
  BuildContext context,
  EditorController controller,
) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) {
      final c = ctx.appColors;
      return AlertDialog(
        title: DesktopDialogHeader(
          icon: Icons.report_gmailerrorred_rounded,
          iconColor: AppTheme.danger,
          iconBackground: AppTheme.danger.withValues(alpha: 0.14),
          title: '问题明细 (${controller.problems.length})',
          subtitle: '运行过程中的告警与错误记录',
          onClose: () => Navigator.of(ctx).pop(),
        ),
        content: SizedBox(
          width: 520,
          height: 320,
          child: controller.problems.isEmpty
              ? Container(
                  decoration: BoxDecoration(
                    color: c.subtleFill,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: c.border),
                  ),
                  child: Center(
                    child: Text(
                      '暂无异常记录',
                      style: TextStyle(
                        fontSize: AppTypography.body,
                        color: c.mutedText,
                      ),
                    ),
                  ),
                )
              : ListView.separated(
                  itemCount: controller.problems.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (_, idx) {
                    final pItem = controller.problems[idx];
                    final timeStr =
                        '${pItem.timestamp.hour.toString().padLeft(2, '0')}:${pItem.timestamp.minute.toString().padLeft(2, '0')}:${pItem.timestamp.second.toString().padLeft(2, '0')}';
                    return Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        color: c.subtleFill,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: c.border),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: AppTheme.danger.withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(5),
                                ),
                                child: Text(
                                  pItem.source,
                                  style: const TextStyle(
                                    fontSize: AppTypography.caption,
                                    fontWeight: FontWeight.w600,
                                    color: AppTheme.danger,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  pItem.message,
                                  style: const TextStyle(
                                    fontSize: AppTypography.body,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            pItem.detail == null
                                ? timeStr
                                : '$timeStr · ${pItem.detail}',
                            style: TextStyle(
                              fontSize: AppTypography.caption,
                              color: c.mutedText,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
        actions: [
          if (controller.problems.isNotEmpty)
            OutlinedButton.icon(
              onPressed: () async {
                final text = controller.problems
                    .map((p) => '[${p.timestamp}] [${p.source}] ${p.message}')
                    .join('\n');
                await Clipboard.setData(ClipboardData(text: text));
                controller.showToast('已复制全部问题明细');
              },
              icon: const Icon(Icons.copy_rounded, size: 15),
              label: const Text('复制全部'),
            ),
          if (controller.problems.isNotEmpty)
            OutlinedButton(
              style: AppTheme.dangerOutlinedButtonStyle(c),
              onPressed: () {
                controller.clearProblems();
                Navigator.of(ctx).pop();
              },
              child: const Text('清空'),
            ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
        ],
      );
    },
  );
}

Future<void> showAboutSelfCheckDialog(
  BuildContext context,
  EditorController controller,
) async {
  final writable = await AppDataService.isDataDirWritable();
  final logDir = await AppDataService.ensureLogDir();
  final cjkFont = SystemFontsService.findDefaultCjkFontPath();
  if (!context.mounted) return;

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final c = ctx.appColors;
        return AlertDialog(
          title: DesktopDialogHeader(
            icon: Icons.picture_as_pdf_rounded,
            leading: AppBrandLogo(
              size: 38,
              borderRadius: BorderRadius.circular(AppTheme.controlRadius),
            ),
            title: '关于与环境自检',
            subtitle: Platform.isAndroid
                ? 'PDF 编辑器 v2.5.0（Flutter + PDFium 移动版）'
                : 'PDF 编辑器 v2.5.0（Flutter + PDFium 原生桌面版）',
            onClose: () => Navigator.of(ctx).pop(),
          ),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    Platform.isAndroid
                        ? '本地离线 PDF / OFD 阅读、批注与页面处理引擎，支持原生 PDFium 渲染、Android SAF 文件存取与系统打印。'
                        : '专为 Windows 10/11 64 位重构，完全离线运行，支持原生 PDFium 光栅化与 Windows OCR。',
                    style: TextStyle(
                      fontSize: AppTypography.body,
                      color: c.mutedText,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: c.subtleFill,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: c.border),
                    ),
                    child: Column(
                      children: [
                        _EnvRow(
                          '操作系统',
                          Platform.isAndroid
                              ? 'Android ${Platform.operatingSystemVersion}'
                              : '${Platform.operatingSystemVersion} (x64)',
                        ),
                        Divider(height: 12, color: c.border.withValues(alpha: 0.7)),
                        const _EnvRow('渲染引擎', 'Flutter Impeller/Skia + PDFium C++'),
                        Divider(height: 12, color: c.border.withValues(alpha: 0.7)),
                        _EnvRow('默认中文字体', cjkFont ?? '未检测到（文字中文保存受限）'),
                        Divider(height: 12, color: c.border.withValues(alpha: 0.7)),
                        _EnvRow('已扫系统字族', '${controller.systemFonts.length} 个'),
                        Divider(height: 12, color: c.border.withValues(alpha: 0.7)),
                        _EnvRow('数据目录可写', writable ? '是' : '否（受限）'),
                        Divider(height: 12, color: c.border.withValues(alpha: 0.7)),
                        _EnvRow('运行日志目录', logDir.path),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      const Text(
                        '日志等级：',
                        style: TextStyle(fontSize: AppTypography.body),
                      ),
                      const SizedBox(width: 8),
                      DesktopSelect<AppLogLevel>(
                        minHeight: 34,
                        value: AppDataService.logLevel,
                        items: [
                          for (final lvl in AppLogLevel.values)
                            DropdownMenuItem(value: lvl, child: Text(lvl.label)),
                        ],
                        onChanged: (v) {
                          if (v != null) {
                            setState(() => AppDataService.logLevel = v);
                          }
                        },
                      ),
                      const Spacer(),
                      if (!Platform.isAndroid)
                        OutlinedButton.icon(
                          onPressed: () => NativeBridge.openFolder(logDir.path),
                          icon: const Icon(Icons.folder_open_rounded, size: 16),
                          label: const Text('打开日志目录'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('关闭'),
            ),
          ],
        );
      },
    ),
  );
}

class _EnvRow extends StatelessWidget {
  const _EnvRow(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 112,
          child: Text(
            label,
            style: TextStyle(
              fontSize: AppTypography.caption,
              fontWeight: FontWeight.w500,
              color: context.appColors.mutedText,
            ),
          ),
        ),
        Expanded(
          child: SelectableText(
            value,
            style: const TextStyle(fontSize: AppTypography.body),
          ),
        ),
      ],
    );
  }
}

Future<bool> showApplyRedactionsConfirmDialog(
  BuildContext context, {
  required int count,
}) async {
  final res = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: DesktopDialogHeader(
        icon: Icons.warning_amber_rounded,
        iconColor: AppTheme.warning,
        iconBackground: const Color(0xFFF59E0B).withValues(alpha: 0.16),
        title: '应用密文永久涂黑',
        subtitle: '共 $count 处待处理涂黑标记',
        onClose: () => Navigator.of(ctx).pop(false),
      ),
      content: const SizedBox(
        width: 420,
        child: Text(
          '此操作将物理清除或烧录涂黑框覆盖的底层文字、图片和矢量内容。保存文件后，被涂黑的数据将无法被复制、搜索或恢复。\n\n建议确认无误后再保存覆盖原文件（或使用另存为）。确定立即应用吗？',
          style: TextStyle(fontSize: AppTypography.body, height: 1.5),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: const Text('取消'),
        ),
        FilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(ctx).colorScheme.error,
          ),
          onPressed: () => Navigator.of(ctx).pop(true),
          icon: const Icon(Icons.block_rounded, size: 16),
          label: const Text('确认应用涂黑'),
        ),
      ],
    ),
  );
  return res == true;
}

Future<void> showSecurityDecryptDialog(
  BuildContext context,
  EditorController controller,
) async {
  final perm = controller.docPermissions;
  final hasSecurity = controller.encrypted || controller.securityRevision > 0;
  bool allowFlag(int mask) => !hasSecurity || perm == -1 || (perm & mask) != 0;

  await showDialog<void>(
    context: context,
    builder: (ctx) {
      final c = ctx.appColors;
      return AlertDialog(
        title: DesktopDialogHeader(
          icon: Icons.security_rounded,
          title: '文档安全与权限管理',
          subtitle: controller.displayFileName,
          onClose: () => Navigator.of(ctx).pop(),
        ),
        content: SizedBox(
          width: 450,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: c.subtleFill,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: c.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _EnvRow(
                      '安全状态',
                      controller.encrypted
                          ? '密码保护（Rev ${controller.securityRevision}）'
                          : controller.securityRevision > 0
                              ? '含所有者权限限制（Rev ${controller.securityRevision}）'
                              : '无加密保护（可自由保存编辑）',
                    ),
                    Divider(height: 12, color: c.border.withValues(alpha: 0.7)),
                    _EnvRow('允许打印', allowFlag(0x04) ? '是' : '受限'),
                    Divider(height: 12, color: c.border.withValues(alpha: 0.7)),
                    _EnvRow('允许修改内容', allowFlag(0x08) ? '是' : '受限'),
                    Divider(height: 12, color: c.border.withValues(alpha: 0.7)),
                    _EnvRow('允许复制文字', allowFlag(0x10) ? '是' : '受限'),
                    Divider(height: 12, color: c.border.withValues(alpha: 0.7)),
                    _EnvRow('允许添加批注', allowFlag(0x20) ? '是' : '受限'),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Text(
                hasSecurity
                    ? '提示：可使用已验证密码解密导出为完全无密的新 PDF 副本，随后即可自由执行删页、旋转、压缩与永久涂黑。设置新打开密码需额外集成 qpdf 等加密写回组件。'
                    : '当前文档没有任何密码限制。如需对文档进行加密保护，后续可通过集成 qpdf 组件扩展加密写回能力。',
                style: TextStyle(
                  fontSize: AppTypography.caption,
                  color: c.mutedText,
                  height: 1.45,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
          if (hasSecurity && !controller.isOfdSource)
            FilledButton.icon(
              onPressed: () async {
                String? pw = controller.password;
                if (pw == null || pw.isEmpty) {
                  pw = await showPasswordPromptDialog(ctx);
                  if (pw == null || !ctx.mounted) return;
                }
                final outPath = await NativeBridge.pickSaveFile(
                  dialogTitle: '解密另存为无密副本',
                  fileName: '${controller.fileStem}_decrypted.pdf',
                  filterLabel: 'PDF 文档 (*.pdf)',
                  ext: 'pdf',
                );
                if (outPath == null || outPath.trim().isEmpty || !ctx.mounted) {
                  return;
                }
                Navigator.of(ctx).pop();
                await controller.decryptSaveAs(
                  targetPath: outPath,
                  overridePassword: pw,
                  openAfter: true,
                );
              },
              icon: const Icon(Icons.lock_open_rounded, size: 16),
              label: const Text('解密另存为无密副本…'),
            ),
        ],
      );
    },
  );
}

Future<void> showCompressPdfDialog(
  BuildContext context,
  EditorController controller,
) async {
  var maxDpi = 150;
  var jpegQuality = 75;
  var preset = 'balanced';
  var openAfter = true;
  PdfCompressResult? lastResult;

  String fmtSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final c = ctx.appColors;
        return AlertDialog(
          title: DesktopDialogHeader(
            icon: Icons.compress_rounded,
            title: 'PDF 体积压缩与优化',
            subtitle: controller.displayFileName,
            onClose: () => Navigator.of(ctx).pop(),
          ),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '对文档内的扫描大图与高分辨率图片按目标 DPI 下采样并以 JPEG 重编码（矢量文字保持清晰）。',
                  style: TextStyle(
                    fontSize: AppTypography.caption,
                    color: c.mutedText,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ChoiceChip(
                      label: const Text('轻度 (200 DPI / 85%)'),
                      selected: preset == 'light',
                      onSelected: (_) => setState(() {
                        preset = 'light';
                        maxDpi = 200;
                        jpegQuality = 85;
                      }),
                    ),
                    ChoiceChip(
                      label: const Text('均衡推荐 (150 DPI / 75%)'),
                      selected: preset == 'balanced',
                      onSelected: (_) => setState(() {
                        preset = 'balanced';
                        maxDpi = 150;
                        jpegQuality = 75;
                      }),
                    ),
                    ChoiceChip(
                      label: const Text('极限 (100 DPI / 58%)'),
                      selected: preset == 'extreme',
                      onSelected: (_) => setState(() {
                        preset = 'extreme';
                        maxDpi = 100;
                        jpegQuality = 58;
                      }),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    SizedBox(
                      width: 110,
                      child: Text(
                        '图片最大 DPI：$maxDpi',
                        style: const TextStyle(fontSize: AppTypography.caption),
                      ),
                    ),
                    Expanded(
                      child: Slider(
                        min: 72,
                        max: 300,
                        divisions: 19,
                        value: maxDpi.toDouble(),
                        onChanged: (v) => setState(() {
                          preset = 'custom';
                          maxDpi = v.round();
                        }),
                      ),
                    ),
                  ],
                ),
                Row(
                  children: [
                    SizedBox(
                      width: 110,
                      child: Text(
                        'JPEG 质量：$jpegQuality%',
                        style: const TextStyle(fontSize: AppTypography.caption),
                      ),
                    ),
                    Expanded(
                      child: Slider(
                        min: 35,
                        max: 95,
                        divisions: 12,
                        value: jpegQuality.toDouble(),
                        onChanged: (v) => setState(() {
                          preset = 'custom';
                          jpegQuality = v.round();
                        }),
                      ),
                    ),
                  ],
                ),
                CheckboxListTile(
                  value: openAfter,
                  onChanged: (v) => setState(() => openAfter = v ?? true),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    '压缩完成后在新标签页打开结果文档',
                    style: TextStyle(fontSize: AppTypography.body),
                  ),
                ),
                if (lastResult != null && lastResult!.ok) ...[
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: c.accentSoft.withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: c.accent.withValues(alpha: 0.4)),
                    ),
                    child: Text(
                      '优化完成：处理 ${lastResult!.imagesOptimized} 张图片，'
                      '体积 ${fmtSize(lastResult!.originalBytes)} → ${fmtSize(lastResult!.compressedBytes)}'
                      '${lastResult!.originalBytes > 0 ? '（节省 ${((1 - lastResult!.compressedBytes / lastResult!.originalBytes) * 100).toStringAsFixed(1)}%）' : ''}',
                      style: TextStyle(
                        fontSize: AppTypography.caption,
                        fontWeight: FontWeight.w600,
                        color: c.accent,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('关闭'),
            ),
            FilledButton.icon(
              onPressed: controller.isBusy
                  ? null
                  : () async {
                      final outPath = await NativeBridge.pickSaveFile(
                        dialogTitle: '保存压缩后的 PDF',
                        fileName: '${controller.fileStem}_compressed.pdf',
                        filterLabel: 'PDF 文档 (*.pdf)',
                        ext: 'pdf',
                      );
                      if (outPath == null ||
                          outPath.trim().isEmpty ||
                          !ctx.mounted) {
                        return;
                      }
                      final res = await controller.compressCurrentPdf(
                        targetPath: outPath,
                        maxDpi: maxDpi,
                        jpegQuality: jpegQuality,
                        openAfter: openAfter,
                      );
                      if (!ctx.mounted) return;
                      if (res != null && res.ok) {
                        if (openAfter) {
                          Navigator.of(ctx).pop();
                          final savedPct = res.originalBytes > 0
                              ? ((1 - res.compressedBytes / res.originalBytes) *
                                      100)
                                  .toStringAsFixed(1)
                              : '0.0';
                          controller.showToast(
                            '压缩完成：${fmtSize(res.originalBytes)} → ${fmtSize(res.compressedBytes)}（节省 $savedPct%）',
                          );
                        } else {
                          setState(() => lastResult = res);
                        }
                      }
                    },
              icon: const Icon(Icons.compress_rounded, size: 16),
              label: const Text('开始压缩另存为…'),
            ),
          ],
        );
      },
    ),
  );
}

Future<void> showCropPagesDialog(
  BuildContext context,
  EditorController controller,
) async {
  if (!controller.hasDocument ||
      controller.encrypted ||
      controller.activeRenderPath == null) {
    return;
  }
  final curZero = (controller.currentPage - 1).clamp(0, controller.pageCount - 1);
  final defaultRange = controller.selectedThumbPages.isNotEmpty
      ? formatPageRange(controller.selectedThumbPages.toList())
      : '${curZero + 1}';
  final rangeCtrl = TextEditingController(text: defaultRange);

  final boxes = await PdfEngineService.getPageBoxes(
    sourcePath: controller.activeRenderPath!,
    pagesZeroBased: [curZero],
    password: controller.password,
  );
  if (!context.mounted) return;
  final curBox = boxes[curZero];
  final initL = curBox == null
      ? 0.0
      : ((curBox.cropLeft - curBox.mediaLeft) * 25.4 / 72.0).clamp(0.0, 120.0);
  final initR = curBox == null
      ? 0.0
      : ((curBox.mediaRight - curBox.cropRight) * 25.4 / 72.0).clamp(0.0, 120.0);
  final initB = curBox == null
      ? 0.0
      : ((curBox.cropBottom - curBox.mediaBottom) * 25.4 / 72.0).clamp(0.0, 120.0);
  final initT = curBox == null
      ? 0.0
      : ((curBox.mediaTop - curBox.cropTop) * 25.4 / 72.0).clamp(0.0, 120.0);

  var leftMm = initL;
  var topMm = initT;
  var rightMm = initR;
  var bottomMm = initB;

  await showDialog<void>(
    context: context,
    builder: (ctx) => DialogControllersHost(
      controllers: [rangeCtrl],
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) {
          final c = ctx.appColors;
          final parsed = parsePageRange(rangeCtrl.text, controller.pageCount);
          final valid = parsed != null && parsed.isNotEmpty;
          final sampleSize = controller.pageSizes[curZero];
          final previewW = 110.0;
          final previewH =
              (previewW * (sampleSize.h / math.max(sampleSize.w, 1.0)))
                  .clamp(70.0, 150.0);
          final sampleWmm = math.max(10.0, sampleSize.w * 25.4 / 72.0);
          final sampleHmm = math.max(10.0, sampleSize.h * 25.4 / 72.0);

          return AlertDialog(
            title: DesktopDialogHeader(
              icon: Icons.crop_rounded,
              title: '页面裁剪 (CropBox)',
              subtitle: '调整四周裁剪边距或一键去除多余白边',
              onClose: () => Navigator.of(ctx).pop(),
            ),
            content: SizedBox(
              width: 460,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: rangeCtrl,
                            decoration: AppTheme.compactInputDecoration(
                              c,
                              errorText: valid ? null : '范围无效',
                            ).copyWith(labelText: '应用页码范围'),
                            onChanged: (_) => setState(() {}),
                          ),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          onPressed: () {
                            rangeCtrl.text = '1-${controller.pageCount}';
                            setState(() {});
                          },
                          child: const Text('全部页'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Container(
                          width: previewW,
                          height: previewH,
                          decoration: BoxDecoration(
                            color: Colors.white,
                            border: Border.all(color: c.border),
                          ),
                          child: Stack(
                            children: [
                              Positioned(
                                left: (leftMm / sampleWmm) * previewW,
                                right: (rightMm / sampleWmm) * previewW,
                                top: (topMm / sampleHmm) * previewH,
                                bottom: (bottomMm / sampleHmm) * previewH,
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: c.accentSoft,
                                    border: Border.all(color: c.accent, width: 1.5),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            children: [
                              _MarginSliderRow(
                                label: '上边',
                                mm: topMm,
                                onChanged: (v) => setState(() => topMm = v),
                              ),
                              _MarginSliderRow(
                                label: '下边',
                                mm: bottomMm,
                                onChanged: (v) => setState(() => bottomMm = v),
                              ),
                              _MarginSliderRow(
                                label: '左边',
                                mm: leftMm,
                                onChanged: (v) => setState(() => leftMm = v),
                              ),
                              _MarginSliderRow(
                                label: '右边',
                                mm: rightMm,
                                onChanged: (v) => setState(() => rightMm = v),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        OutlinedButton.icon(
                          onPressed: valid
                              ? () async {
                                  Navigator.of(ctx).pop();
                                  final detected =
                                      await PdfEngineService.autoDetectWhiteCropBoxes(
                                    sourcePath: controller.activeRenderPath!,
                                    pagesZeroBased: parsed,
                                    password: controller.password,
                                  );
                                  if (detected.isEmpty) {
                                    controller.showToast('未检测到可裁剪的白边区域');
                                    return;
                                  }
                                  await controller.cropPages([
                                    for (final e in detected.entries)
                                      (
                                        pageIndex: e.key,
                                        left: e.value.left,
                                        bottom: e.value.bottom,
                                        right: e.value.right,
                                        top: e.value.top,
                                      ),
                                  ]);
                                }
                              : null,
                          icon: const Icon(Icons.auto_awesome_outlined, size: 15),
                          label: const Text('一键智能去白边'),
                        ),
                        OutlinedButton(
                          onPressed: () => setState(() {
                            leftMm = 0;
                            topMm = 0;
                            rightMm = 0;
                            bottomMm = 0;
                          }),
                          child: const Text('重置归零'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: valid
                    ? () async {
                        Navigator.of(ctx).pop();
                        final allBoxes = await PdfEngineService.getPageBoxes(
                          sourcePath: controller.activeRenderPath!,
                          pagesZeroBased: parsed,
                          password: controller.password,
                        );
                        final lPt = leftMm * 72.0 / 25.4;
                        final rPt = rightMm * 72.0 / 25.4;
                        final bPt = bottomMm * 72.0 / 25.4;
                        final tPt = topMm * 72.0 / 25.4;
                        await controller.cropPages([
                          for (final pi in parsed)
                            if (allBoxes[pi] != null)
                              (
                                pageIndex: pi,
                                left: allBoxes[pi]!.mediaLeft + lPt,
                                bottom: allBoxes[pi]!.mediaBottom + bPt,
                                right: allBoxes[pi]!.mediaRight - rPt,
                                top: allBoxes[pi]!.mediaTop - tPt,
                              ),
                        ]);
                      }
                    : null,
                child: const Text('应用裁剪'),
              ),
            ],
          );
        },
      ),
    ),
  );
}

class _MarginSliderRow extends StatelessWidget {
  const _MarginSliderRow({
    required this.label,
    required this.mm,
    required this.onChanged,
  });

  final String label;
  final double mm;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(
          width: 34,
          child: Text(label, style: const TextStyle(fontSize: AppTypography.caption)),
        ),
        Expanded(
          child: Slider(
            min: 0,
            max: 60,
            value: mm.clamp(0, 60),
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: 44,
          child: Text(
            '${mm.toStringAsFixed(0)}mm',
            style: const TextStyle(fontSize: AppTypography.caption),
          ),
        ),
      ],
    );
  }
}

Future<void> showStreamingPrintDialog(
  BuildContext context,
  EditorController controller,
  PageRangeDialogResult req,
) async {
  var done = 0;
  var total = req.pagesZeroBased.length;
  var cancelled = false;
  var started = false;
  StateSetter? modalSetState;

  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) {
      if (!started) {
        started = true;
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          await controller.printPages(
            pagesZeroBased: req.pagesZeroBased,
            quality: req.printQuality,
            includeAnnotations: req.includeAnnotations,
            onProgress: (d, t) {
              done = d;
              total = t;
              if (ctx.mounted && modalSetState != null) {
                modalSetState!(() {});
              }
            },
            isCancelled: () => cancelled,
          );
          if (ctx.mounted) {
            Navigator.of(ctx).pop();
          }
        });
      }
      return StatefulBuilder(
        builder: (ctx, setState) {
          modalSetState = setState;
          return AlertDialog(
            title: const DesktopDialogHeader(
              icon: Icons.print_outlined,
              title: '正在打印文档',
            ),
            content: SizedBox(
              width: 360,
              child: DesktopProgressPanel(
                message: done == 0
                    ? '正在等待系统打印对话框或准备第 1 页…'
                    : '正在流式发送至打印机：$done / $total 页…',
                progress: total > 0 && done > 0 ? done / total : null,
              ),
            ),
            actions: [
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: AppTheme.danger,
                ),
                onPressed: cancelled
                    ? null
                    : () {
                        cancelled = true;
                        setState(() {});
                      },
                child: Text(cancelled ? '正在停止…' : '终止打印'),
              ),
            ],
          );
        },
      );
    },
  );
}
