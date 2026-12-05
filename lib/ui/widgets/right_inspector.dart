import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';

import '../../models/annotation_model.dart';
import '../../services/native_bridge.dart';
import '../../services/system_fonts_service.dart';
import '../../state/editor_controller.dart';
import '../../utils/page_range.dart';
import '../dialogs/signature_stamp_dialogs.dart';
import '../layout/workspace_breakpoints.dart';
import '../theme/app_theme.dart';
import 'desktop_controls.dart';
import 'hover_feedback.dart';

class RightInspector extends StatelessWidget {
  const RightInspector({
    super.key,
    required this.controller,
    this.width = WorkspaceLayoutSpec.dockedRightWidth,
    this.isOverlay = false,
    this.onClose,
  });

  final EditorController controller;
  final double width;
  final bool isOverlay;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final annotCount = controller.annotations.length;
    return Material(
      color: c.surfaceBg,
      elevation: isOverlay ? 14 : 0,
      shadowColor: Colors.black.withValues(alpha: 0.24),
      child: Container(
        width: width,
        decoration: BoxDecoration(
          border: Border(
            left: BorderSide(
              color: AppTheme.panelEdgeColor(c, controller.isDarkMode),
            ),
          ),
        ),
        child: Column(
          children: [
            // 顶部 Segmented Tab
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: c.border)),
              ),
              child: Row(
                children: [
                  _TabButton(
                    label: '属性',
                    selected: controller.rightPanelTab == 0,
                    onTap: () {
                      controller.rightPanelTab = 0;
                      controller.refresh();
                    },
                  ),
                  const SizedBox(width: 4),
                  _TabButton(
                    label: annotCount > 0 ? '注释 ($annotCount)' : '注释',
                    selected: controller.rightPanelTab == 1,
                    onTap: () {
                      controller.rightPanelTab = 1;
                      controller.refresh();
                    },
                  ),
                  const SizedBox(width: 4),
                  _TabButton(
                    label: '大纲',
                    selected: controller.rightPanelTab == 2,
                    onTap: () {
                      controller.rightPanelTab = 2;
                      controller.refresh();
                    },
                  ),
                  if (isOverlay && onClose != null) ...[
                    const SizedBox(width: 4),
                    DesktopHoverContainer(
                      tooltip: '关闭右侧面板 (Esc)',
                      onTap: onClose,
                      width: 32,
                      height: 32,
                      borderRadius: 7,
                      hoverColor: c.hoverFill,
                      hoverBorderColor: c.hoverBorder,
                      pressedColor: c.accentSoft,
                      builder: (context, hovered, _) => Center(
                        child: Icon(
                          Icons.close_rounded,
                          size: 16,
                          color: hovered ? c.accent : c.mutedText,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Expanded(
              child: switch (controller.rightPanelTab) {
                0 => _PropertiesTab(controller: controller),
                1 => _AnnotationsListTab(controller: controller),
                _ => _OutlineTab(controller: controller),
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _TabButton extends StatelessWidget {
  const _TabButton({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    return Expanded(
      child: DesktopHoverContainer(
        active: selected,
        onTap: onTap,
        minHeight: 34,
        borderRadius: 7,
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        activeColor: c.accentSoft,
        activeBorderColor: c.accent.withValues(alpha: 0.42),
        hoverColor: c.hoverFill,
        hoverBorderColor: c.hoverBorder,
        pressedColor: c.accentSoft,
        builder: (context, hovered, pressed) => Center(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: AppTypography.body,
              fontWeight:
                  (selected || hovered) ? FontWeight.w600 : FontWeight.w400,
              color: (selected || hovered) ? c.accent : c.mutedText,
            ),
          ),
        ),
      ),
    );
  }
}

class _PropertiesTab extends StatefulWidget {
  const _PropertiesTab({required this.controller});
  final EditorController controller;

  @override
  State<_PropertiesTab> createState() => _PropertiesTabState();
}

class _PropertiesTabState extends State<_PropertiesTab> {
  final TextEditingController _textCtrl = TextEditingController();
  final FocusNode _textFocus = FocusNode();
  String? _lastBoundId;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_syncFromController);
    _textFocus.addListener(_onTextFocusChange);
    _syncFromController();
  }

  @override
  void didUpdateWidget(covariant _PropertiesTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_syncFromController);
      widget.controller.addListener(_syncFromController);
      _syncFromController();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_syncFromController);
    _textFocus.removeListener(_onTextFocusChange);
    _textFocus.dispose();
    _textCtrl.dispose();
    super.dispose();
  }

  void _onTextFocusChange() {
    if (!_textFocus.hasFocus) {
      widget.controller.commitAnnotBatch();
      _syncFromController();
    }
  }

  void _syncFromController() {
    final ann = widget.controller.singleSelectedAnnotation;
    if (ann == null) {
      if (_lastBoundId != null) {
        widget.controller.commitAnnotBatch();
      }
      _lastBoundId = null;
      return;
    }
    if (_lastBoundId != ann.id) {
      if (_lastBoundId != null) {
        widget.controller.commitAnnotBatch();
      }
      _lastBoundId = ann.id;
      if (_textCtrl.text != ann.text) {
        _textCtrl.text = ann.text;
      }
    } else if (!_textFocus.hasFocus && _textCtrl.text != ann.text) {
      _textCtrl.text = ann.text;
    }
  }

  Widget _buildDocumentOverview(BuildContext context, EditorController ctrl) {
    final c = context.appColors;
    final pageIdx =
        (ctrl.currentPage - 1).clamp(0, ctrl.pageSizes.isEmpty ? 0 : ctrl.pageSizes.length - 1);
    final sizeText = ctrl.pageSizes.isNotEmpty
        ? () {
            final sz = ctrl.pageSizes[pageIdx];
            final wMm = pointsToMm(sz.w).round();
            final hMm = pointsToMm(sz.h).round();
            return '$wMm × $hMm mm';
          }()
        : '—';

    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        if (ctrl.selectedIds.length > 1) ...[
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: c.accentSoft.withValues(alpha: 0.65),
              borderRadius: BorderRadius.circular(AppTheme.panelRadius),
              border: Border.all(color: c.accent.withValues(alpha: 0.3)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '已多选 ${ctrl.selectedIds.length} 条批注',
                  style: TextStyle(
                    fontSize: AppTypography.title,
                    fontWeight: FontWeight.w600,
                    color: c.accent,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '可在画布拖动批量移动，或使用下方快捷动作。',
                  style: TextStyle(
                    fontSize: AppTypography.caption,
                    color: c.mutedText,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: ctrl.duplicateSelectedAnnotations,
                        icon: const Icon(
                          Icons.control_point_duplicate_rounded,
                          size: 16,
                        ),
                        label: const Text('再制'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: ctrl.deleteSelectedAnnotations,
                        style: AppTheme.dangerOutlinedButtonStyle(c),
                        icon: const Icon(
                          Icons.delete_outline_rounded,
                          size: 16,
                        ),
                        label: const Text('删除'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
        ],
        Text(
          '文档信息',
          style: TextStyle(
            fontSize: AppTypography.caption,
            fontWeight: FontWeight.w600,
            color: c.mutedText,
          ),
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: c.subtleFill,
            borderRadius: BorderRadius.circular(AppTheme.panelRadius),
            border: Border.all(color: c.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                ctrl.displayFileName,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: AppTypography.body,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (ctrl.filePath != null) ...[
                const SizedBox(height: 4),
                Text(
                  ctrl.filePath!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTypography.caption,
                    color: c.mutedText,
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Divider(height: 1, color: c.border),
              const SizedBox(height: 10),
              _InfoRow(label: '当前页 / 总页数', value: '${ctrl.currentPage} / ${ctrl.pageCount}'),
              const SizedBox(height: 6),
              _InfoRow(label: '当前页尺寸', value: sizeText),
              const SizedBox(height: 6),
              _InfoRow(label: '批注数量', value: '${ctrl.annotations.length} 条'),
              const SizedBox(height: 6),
              _InfoRow(
                label: '文档状态',
                value: ctrl.encrypted
                    ? '加密只读'
                    : (ctrl.dirty ? '有未保存更改' : '已保存'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (ctrl.annotations.isNotEmpty || ctrl.outlineNodes.isNotEmpty) ...[
          Row(
            children: [
              if (ctrl.annotations.isNotEmpty)
                Expanded(
                  child: _QuickSwitchCard(
                    icon: Icons.comment_outlined,
                    label: '查看批注 (${ctrl.annotations.length})',
                    onTap: () {
                      ctrl.rightPanelTab = 1;
                      ctrl.refresh();
                    },
                  ),
                ),
              if (ctrl.annotations.isNotEmpty && ctrl.outlineNodes.isNotEmpty)
                const SizedBox(width: 8),
              if (ctrl.outlineNodes.isNotEmpty)
                Expanded(
                  child: _QuickSwitchCard(
                    icon: Icons.toc_rounded,
                    label: '查看大纲',
                    onTap: () {
                      ctrl.rightPanelTab = 2;
                      ctrl.refresh();
                    },
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
        ],
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: c.subtleFill.withValues(alpha: 0.65),
            borderRadius: BorderRadius.circular(AppTheme.controlRadius),
            border: Border.all(color: c.border.withValues(alpha: 0.7)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.touch_app_outlined, size: 16, color: c.mutedText),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '在画布上选中任意批注，即可在此调整颜色、透明度、字体、层级或锁定状态。',
                  style: TextStyle(
                    fontSize: AppTypography.caption,
                    color: c.mutedText,
                    height: 1.45,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final c = context.appColors;
    final ann = ctrl.singleSelectedAnnotation;

    if (ann == null) {
      if (ctrl.selectedIds.length >= 2) {
        return ListView(
          padding: const EdgeInsets.all(12),
          children: [
            Text(
              '多选操作（${ctrl.selectedIds.length} 项）',
              style: const TextStyle(
                fontSize: AppTypography.title,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              '对齐（需至少 2 项未锁定批注）',
              style: TextStyle(fontSize: AppTypography.caption, color: c.mutedText),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                OutlinedButton.icon(
                  onPressed: () => ctrl.alignSelectedAnnotations('left'),
                  icon: const Icon(Icons.align_horizontal_left_rounded, size: 15),
                  label: const Text('左对齐'),
                ),
                OutlinedButton.icon(
                  onPressed: () => ctrl.alignSelectedAnnotations('centerH'),
                  icon: const Icon(Icons.align_horizontal_center_rounded, size: 15),
                  label: const Text('水平居中'),
                ),
                OutlinedButton.icon(
                  onPressed: () => ctrl.alignSelectedAnnotations('right'),
                  icon: const Icon(Icons.align_horizontal_right_rounded, size: 15),
                  label: const Text('右对齐'),
                ),
                OutlinedButton.icon(
                  onPressed: () => ctrl.alignSelectedAnnotations('top'),
                  icon: const Icon(Icons.align_vertical_top_rounded, size: 15),
                  label: const Text('顶对齐'),
                ),
                OutlinedButton.icon(
                  onPressed: () => ctrl.alignSelectedAnnotations('centerV'),
                  icon: const Icon(Icons.align_vertical_center_rounded, size: 15),
                  label: const Text('垂直居中'),
                ),
                OutlinedButton.icon(
                  onPressed: () => ctrl.alignSelectedAnnotations('bottom'),
                  icon: const Icon(Icons.align_vertical_bottom_rounded, size: 15),
                  label: const Text('底对齐'),
                ),
                if (ctrl.selectedIds.length >= 3) ...[
                  OutlinedButton.icon(
                    onPressed: () => ctrl.alignSelectedAnnotations('distributeH'),
                    icon: const Icon(Icons.horizontal_distribute_rounded, size: 15),
                    label: const Text('水平等距'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => ctrl.alignSelectedAnnotations('distributeV'),
                    icon: const Icon(Icons.vertical_distribute_rounded, size: 15),
                    label: const Text('垂直等距'),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: ctrl.duplicateSelectedAnnotations,
                    icon: const Icon(Icons.control_point_duplicate_rounded, size: 15),
                    label: const Text('再制'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: ctrl.deleteSelectedAnnotations,
                    style: AppTheme.dangerOutlinedButtonStyle(c),
                    icon: const Icon(Icons.delete_outline_rounded, size: 15),
                    label: const Text('删除全部'),
                  ),
                ),
              ],
            ),
          ],
        );
      }
      return _buildDocumentOverview(context, ctrl);
    }

    final showThickness = ann.kind == AnnotationKind.rect ||
        ann.kind == AnnotationKind.ellipse ||
        ann.kind == AnnotationKind.ink ||
        ann.kind == AnnotationKind.arrow ||
        ann.kind == AnnotationKind.measure ||
        ann.kind == AnnotationKind.underline ||
        ann.kind == AnnotationKind.strikeout ||
        ann.kind == AnnotationKind.squiggly ||
        ann.kind == AnnotationKind.signature;
    final showFontSize = ann.kind == AnnotationKind.text ||
        ann.kind == AnnotationKind.stamp;
    final showTextContent =
        ann.kind == AnnotationKind.text || ann.kind == AnnotationKind.note;
    final zCap = ctrl.selectedZOrderCapability();

    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '${ann.kind.label} · 第 ${ann.page + 1} 页',
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: AppTypography.title,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            DesktopHoverContainer(
              tooltip: ann.locked ? '解锁注释' : '锁定注释（禁止拖动/缩放）',
              onTap: () => ctrl.patchAnnotation(
                ann.id,
                (cur) => cur.copyWith(locked: !cur.locked),
              ),
              width: 32,
              height: 32,
              borderRadius: 7,
              active: ann.locked,
              activeColor: const Color(0x22F59E0B),
              activeBorderColor: const Color(0x66D97706),
              hoverColor: c.hoverFill,
              hoverBorderColor: c.hoverBorder,
              builder: (context, hovered, _) => Center(
                child: Icon(
                  ann.locked ? Icons.lock_rounded : Icons.lock_open_rounded,
                  size: 16,
                  color: ann.locked
                      ? const Color(0xFFD97706)
                      : (hovered ? c.accent : c.mutedText),
                ),
              ),
            ),
            const SizedBox(width: 4),
            DesktopHoverContainer(
              tooltip: '删除此批注 (Delete)',
              onTap: ctrl.deleteSelectedAnnotations,
              width: 32,
              height: 32,
              borderRadius: 7,
              hoverColor: const Color(0x18DC2626),
              hoverBorderColor: const Color(0x66DC2626),
              pressedColor: const Color(0x2ADC2626),
              builder: (context, hovered, _) => const Center(
                child: Icon(
                  Icons.delete_outline_rounded,
                  size: 17,
                  color: Color(0xFFDC2626),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),

        // 8 色调色板（32x32 命中区 + 26x26 视觉色点，支持键盘聚焦）
        Text(
          '颜色',
          style: TextStyle(fontSize: AppTypography.caption, color: c.mutedText),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 2,
          runSpacing: 4,
          children: [
            for (final hex in kAnnotationPalette)
              DesktopHoverContainer(
                tooltip: hex.toUpperCase(),
                semanticLabel: '颜色 $hex',
                width: 32,
                height: 32,
                borderRadius: 16,
                hoverColor: c.hoverFill,
                hoverBorderColor: c.hoverBorder,
                onTap: () => ctrl.patchAnnotation(
                  ann.id,
                  (cur) => cur.copyWith(color: hex),
                ),
                builder: (context, hovered, pressed) {
                  final selected =
                      ann.color.toLowerCase() == hex.toLowerCase();
                  return Center(
                    child: AnimatedScale(
                      scale: pressed
                          ? 0.92
                          : hovered
                              ? 1.12
                              : 1.0,
                      duration: const Duration(milliseconds: 100),
                      child: Container(
                        width: 24,
                        height: 24,
                        decoration: BoxDecoration(
                          color: hexToColor(hex),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: selected
                                ? c.accent
                                : hovered
                                    ? c.accent.withValues(alpha: 0.75)
                                    : Colors.black26,
                            width: selected || hovered ? 2.5 : 1,
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
          ],
        ),
        const SizedBox(height: 12),

        // 透明度
        Row(
          children: [
            Text(
              '透明度',
              style:
                  TextStyle(fontSize: AppTypography.caption, color: c.mutedText),
            ),
            const Spacer(),
            Text(
              '${(ann.opacity * 100).round()}%',
              style: const TextStyle(fontSize: AppTypography.body),
            ),
          ],
        ),
        Slider(
          min: 0.1,
          max: 1.0,
          value: ann.opacity.clamp(0.1, 1.0),
          onChangeStart: (_) => ctrl.beginAnnotBatch(),
          onChanged: (v) => ctrl.patchAnnotation(
            ann.id,
            (cur) => cur.copyWith(opacity: v),
            recordHistory: false,
          ),
          onChangeEnd: (_) => ctrl.commitAnnotBatch(),
        ),

        if (showThickness) ...[
          Row(
            children: [
              Text(
                '线宽',
                style: TextStyle(
                  fontSize: AppTypography.caption,
                  color: c.mutedText,
                ),
              ),
              const Spacer(),
              Text(
                '${ann.thickness.toStringAsFixed(1)} pt',
                style: const TextStyle(fontSize: AppTypography.body),
              ),
            ],
          ),
          Slider(
            min: 0.5,
            max: 10.0,
            value: ann.thickness.clamp(0.5, 10.0),
            onChangeStart: (_) => ctrl.beginAnnotBatch(),
            onChanged: (v) => ctrl.patchAnnotation(
              ann.id,
              (cur) => cur.copyWith(thickness: v),
              recordHistory: false,
            ),
            onChangeEnd: (_) => ctrl.commitAnnotBatch(),
          ),
        ],

        if (showFontSize) ...[
          Row(
            children: [
              Text(
                '字号',
                style: TextStyle(
                  fontSize: AppTypography.caption,
                  color: c.mutedText,
                ),
              ),
              const Spacer(),
              Text(
                '${ann.fontSize.round()} pt',
                style: const TextStyle(fontSize: AppTypography.body),
              ),
            ],
          ),
          Slider(
            min: 8,
            max: 72,
            value: ann.fontSize.clamp(8, 72),
            onChangeStart: (_) => ctrl.beginAnnotBatch(),
            onChanged: (v) => ctrl.patchAnnotation(
              ann.id,
              (cur) => cur.copyWith(fontSize: v),
              recordHistory: false,
            ),
            onChangeEnd: (_) => ctrl.commitAnnotBatch(),
          ),
          const SizedBox(height: 6),
          Text(
            '字体',
            style:
                TextStyle(fontSize: AppTypography.caption, color: c.mutedText),
          ),
          const SizedBox(height: 6),
          DesktopSelect<String?>(
            isExpanded: true,
            value: ctrl.systemFonts.any((f) => f.family == ann.fontFamily)
                ? ann.fontFamily
                : null,
            items: [
              const DropdownMenuItem<String?>(
                value: null,
                child: Text(
                  '默认中文字体',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: AppTypography.body),
                ),
              ),
              for (final f in ctrl.systemFonts)
                DropdownMenuItem<String?>(
                  value: f.family,
                  child: Text(
                    f.label,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: AppTypography.body),
                  ),
                ),
            ],
            onChanged: (val) async {
              if (val != null) {
                final face = await SystemFontsService.findFont(val);
                if (face != null) {
                  await SystemFontsService.ensureFlutterFontLoaded(face);
                }
              }
              ctrl.patchAnnotation(
                ann.id,
                (cur) => val == null
                    ? cur.copyWith(clearFontFamily: true)
                    : cur.copyWith(fontFamily: val),
              );
            },
          ),
          const SizedBox(height: 10),
        ],

        if (ann.kind == AnnotationKind.text) ...[
          Text(
            '排版与文本框样式',
            style: TextStyle(fontSize: AppTypography.caption, color: c.mutedText),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              FilterChip(
                label: const Text('加粗'),
                selected: ann.bold,
                onSelected: (v) => ctrl.patchAnnotation(
                  ann.id,
                  (cur) => cur.copyWith(bold: v),
                ),
              ),
              FilterChip(
                label: const Text('斜体'),
                selected: ann.italic,
                onSelected: (v) => ctrl.patchAnnotation(
                  ann.id,
                  (cur) => cur.copyWith(italic: v),
                ),
              ),
              for (final a in const [
                ('left', '左对齐'),
                ('center', '居中'),
                ('right', '右对齐'),
              ])
                ChoiceChip(
                  label: Text(a.$2),
                  selected: ann.textAlign == a.$1,
                  onSelected: (_) => ctrl.patchAnnotation(
                    ann.id,
                    (cur) => cur.copyWith(textAlign: a.$1),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                '填充:',
                style: TextStyle(fontSize: AppTypography.caption, color: c.mutedText),
              ),
              ChoiceChip(
                label: const Text('透明'),
                selected: ann.fillColor == null,
                onSelected: (_) => ctrl.patchAnnotation(
                  ann.id,
                  (cur) => cur.copyWith(clearFillColor: true),
                ),
              ),
              for (final fHex in const ['#ffffff', '#fff9db', '#e7f5ff'])
                ChoiceChip(
                  label: Container(
                    width: 12,
                    height: 12,
                    decoration: BoxDecoration(
                      color: hexToColor(fHex),
                      border: Border.all(color: Colors.black26),
                    ),
                  ),
                  selected: ann.fillColor?.toLowerCase() == fHex,
                  onSelected: (_) => ctrl.patchAnnotation(
                    ann.id,
                    (cur) => cur.copyWith(fillColor: fHex),
                  ),
                ),
              Text(
                '边框:',
                style: TextStyle(fontSize: AppTypography.caption, color: c.mutedText),
              ),
              for (final bw in const [0.0, 1.0, 2.0])
                ChoiceChip(
                  label: Text(bw == 0 ? '无' : '${bw.toInt()}pt'),
                  selected: (ann.borderWidth - bw).abs() < 0.2,
                  onSelected: (_) => ctrl.patchAnnotation(
                    ann.id,
                    (cur) => cur.copyWith(
                      borderWidth: bw,
                      borderColor: bw > 0
                          ? (cur.borderColor ?? '#94a3b8')
                          : cur.borderColor,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
        ],

        if (ann.kind == AnnotationKind.stamp) ...[
          Text(
            '图章印框',
            style: TextStyle(fontSize: AppTypography.caption, color: c.mutedText),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            children: [
              for (final s in const [
                ('box', '单框'),
                ('doubleBox', '双框'),
                ('oval', '椭圆'),
              ])
                ChoiceChip(
                  label: Text(s.$2),
                  selected: ann.stampShape == s.$1,
                  onSelected: (_) => ctrl.patchAnnotation(
                    ann.id,
                    (cur) => cur.copyWith(stampShape: s.$1),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
        ],

        if (ann.kind == AnnotationKind.measure) ...[
          Row(
            children: [
              Text(
                '单位与比例尺',
                style: TextStyle(fontSize: AppTypography.caption, color: c.mutedText),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: () => showMeasureCalibrationDialog(
                  context,
                  ctrl,
                  selectedMeasure: ann,
                ),
                icon: const Icon(Icons.tune_rounded, size: 14),
                label: const Text('反算校准…'),
              ),
            ],
          ),
          Wrap(
            spacing: 6,
            children: [
              for (final u in kMeasureUnits)
                ChoiceChip(
                  label: Text(u),
                  selected: ann.unit == u,
                  onSelected: (_) => ctrl.patchAnnotation(
                    ann.id,
                    (cur) => cur.copyWith(unit: u),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
        ],

        if (ann.kind == AnnotationKind.text ||
            ann.kind == AnnotationKind.stamp ||
            ann.kind == AnnotationKind.image ||
            ann.kind == AnnotationKind.signature ||
            ann.kind == AnnotationKind.rect ||
            ann.kind == AnnotationKind.redact) ...[
          Row(
            children: [
              Text(
                '旋转角度',
                style: TextStyle(fontSize: AppTypography.caption, color: c.mutedText),
              ),
              const Spacer(),
              Text(
                '${ann.rotate % 360}°',
                style: const TextStyle(fontSize: AppTypography.body),
              ),
              const SizedBox(width: 6),
              TextButton(
                onPressed: ann.rotate % 360 == 0
                    ? null
                    : () => ctrl.patchAnnotation(
                          ann.id,
                          (cur) => cur.copyWith(rotate: 0),
                        ),
                child: const Text('归零'),
              ),
            ],
          ),
          Slider(
            min: 0,
            max: 359,
            divisions: 359,
            value: ((ann.rotate % 360) + 360) % 360.0,
            onChangeStart: (_) => ctrl.beginAnnotBatch(),
            onChanged: (v) => ctrl.patchAnnotation(
              ann.id,
              (cur) => cur.copyWith(rotate: v.round() % 360),
              recordHistory: false,
            ),
            onChangeEnd: (_) => ctrl.commitAnnotBatch(),
          ),
        ],

        if (showTextContent) ...[
          Text(
            '内容',
            style:
                TextStyle(fontSize: AppTypography.caption, color: c.mutedText),
          ),
          const SizedBox(height: 6),
          TextField(
            controller: _textCtrl,
            focusNode: _textFocus,
            minLines: 2,
            maxLines: 5,
            style: const TextStyle(fontSize: AppTypography.body),
            decoration: AppTheme.compactInputDecoration(c),
            onChanged: (v) {
              ctrl.beginAnnotBatch();
              ctrl.patchAnnotation(
                ann.id,
                (cur) => cur.copyWith(text: v),
                recordHistory: false,
              );
            },
            onSubmitted: (v) {
              ctrl.beginAnnotBatch();
              ctrl.patchAnnotation(
                ann.id,
                (cur) => cur.copyWith(text: v),
                recordHistory: false,
              );
              ctrl.commitAnnotBatch();
            },
          ),
          const SizedBox(height: 12),
        ],

        // 层级控制
        Text(
          '层级（同页内）',
          style: TextStyle(fontSize: AppTypography.caption, color: c.mutedText),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            _ZBtn(
              label: '置底',
              enabled: zCap.canDown,
              onTap: () => ctrl.moveSelectedZOrder('bottom'),
            ),
            const SizedBox(width: 6),
            _ZBtn(
              label: '下移',
              enabled: zCap.canDown,
              onTap: () => ctrl.moveSelectedZOrder('down'),
            ),
            const SizedBox(width: 6),
            _ZBtn(
              label: '上移',
              enabled: zCap.canUp,
              onTap: () => ctrl.moveSelectedZOrder('up'),
            ),
            const SizedBox(width: 6),
            _ZBtn(
              label: '置顶',
              enabled: zCap.canUp,
              onTap: () => ctrl.moveSelectedZOrder('top'),
            ),
          ],
        ),
        const SizedBox(height: 16),

        OutlinedButton.icon(
          onPressed: ctrl.deleteSelectedAnnotations,
          style: AppTheme.dangerOutlinedButtonStyle(c),
          icon: const Icon(
            Icons.delete_outline_rounded,
            size: 16,
          ),
          label: const Text('删除此批注'),
        ),
      ],
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    return Row(
      children: [
        Text(
          label,
          style: TextStyle(fontSize: AppTypography.caption, color: c.mutedText),
        ),
        const Spacer(),
        Text(
          value,
          style: const TextStyle(
            fontSize: AppTypography.caption,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

class _QuickSwitchCard extends StatelessWidget {
  const _QuickSwitchCard({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    return DesktopHoverContainer(
      onTap: onTap,
      minHeight: 36,
      borderRadius: 8,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      baseColor: c.subtleFill,
      borderColor: c.border,
      hoverColor: c.hoverFill,
      hoverBorderColor: c.hoverBorder,
      pressedColor: c.accentSoft,
      builder: (context, hovered, _) => Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            icon,
            size: 15,
            color: hovered ? c.accent : c.mutedText,
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTypography.caption,
                fontWeight: FontWeight.w500,
                color: hovered
                    ? c.accent
                    : Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ZBtn extends StatelessWidget {
  const _ZBtn({
    required this.label,
    required this.enabled,
    required this.onTap,
  });

  final String label;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    return Expanded(
      child: DesktopHoverContainer(
        enabled: enabled,
        onTap: enabled ? onTap : null,
        minHeight: 32,
        borderRadius: 6,
        padding: const EdgeInsets.symmetric(vertical: 6),
        baseColor: c.subtleFill,
        borderColor: c.border.withValues(alpha: enabled ? 0.8 : 0.4),
        hoverColor: c.hoverFill,
        hoverBorderColor: c.hoverBorder,
        pressedColor: c.accentSoft,
        builder: (context, hovered, pressed) => Center(
          child: Text(
            label,
            style: TextStyle(
              fontSize: AppTypography.body,
              fontWeight: hovered ? FontWeight.w600 : FontWeight.w400,
              color: !enabled
                  ? c.mutedText.withValues(alpha: 0.4)
                  : hovered
                      ? c.accent
                      : Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ),
      ),
    );
  }
}

class _AnnotationsListTab extends StatefulWidget {
  const _AnnotationsListTab({required this.controller});
  final EditorController controller;

  @override
  State<_AnnotationsListTab> createState() => _AnnotationsListTabState();
}

class _AnnotationsListTabState extends State<_AnnotationsListTab> {
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _searchCtrl.text = widget.controller.listSearchQuery;
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _exportAnnotations(bool asMarkdown) async {
    final ctrl = widget.controller;
    if (ctrl.annotations.isEmpty) {
      ctrl.showToast('当前没有可导出的批注');
      return;
    }
    final ext = asMarkdown ? 'md' : 'txt';
    final path = await NativeBridge.pickSaveFile(
      dialogTitle: asMarkdown ? '导出批注为 Markdown' : '导出批注为纯文本',
      fileName: '${ctrl.fileStem}_annotations.$ext',
      filterLabel: asMarkdown ? 'Markdown 文件 (*.md)' : '纯文本 (*.txt)',
      ext: ext,
    );
    if (path != null && path.trim().isNotEmpty) {
      await ctrl.exportAnnotationsToFile(
        targetPath: path,
        asMarkdown: asMarkdown,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final c = context.appColors;
    final items = controller.filteredAnnotations;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
          child: Row(
            children: [
              DesktopHoverContainer(
                tooltip: controller.listCurrentPageOnly
                    ? '当前仅显示本页批注（点击查看全部页）'
                    : '当前显示全部页批注（点击仅看当前页）',
                active: controller.listCurrentPageOnly,
                onTap: () {
                  controller.listCurrentPageOnly =
                      !controller.listCurrentPageOnly;
                  controller.refresh();
                },
                minHeight: 34,
                borderRadius: 7,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                baseColor: c.subtleFill,
                borderColor: c.border,
                activeColor: c.accentSoft,
                activeBorderColor: c.accent.withValues(alpha: 0.45),
                hoverColor: c.hoverFill,
                hoverBorderColor: c.hoverBorder,
                pressedColor: c.accentSoft,
                builder: (context, hovered, _) {
                  final active = controller.listCurrentPageOnly;
                  final fg = (active || hovered)
                      ? c.accent
                      : Theme.of(context).colorScheme.onSurface;
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        active
                            ? Icons.filter_alt_rounded
                            : Icons.layers_outlined,
                        size: 15,
                        color: fg,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        active ? '当前页' : '全部页',
                        style: TextStyle(
                          fontSize: AppTypography.body,
                          fontWeight: (active || hovered)
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: fg,
                        ),
                      ),
                    ],
                  );
                },
              ),
              const SizedBox(width: 8),
              Expanded(
                child: DesktopSelect<AnnotationKind?>(
                  isExpanded: true,
                  minHeight: 34,
                  borderRadius: 7,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  value: controller.listKindFilter,
                  items: [
                    const DropdownMenuItem<AnnotationKind?>(
                      value: null,
                      child: Text('全部类型'),
                    ),
                    for (final k in AnnotationKind.values)
                      DropdownMenuItem<AnnotationKind?>(
                        value: k,
                        child: Text(k.label),
                      ),
                  ],
                  onChanged: (v) {
                    controller.listKindFilter = v;
                    controller.refresh();
                  },
                ),
              ),
                const SizedBox(width: 4),
              PopupMenuButton<String?>(
                tooltip: '按颜色筛选批注',
                onSelected: (hex) {
                  controller.listColorFilter = hex == '__all__' ? null : hex;
                  controller.refresh();
                },
                itemBuilder: (_) => [
                  const PopupMenuItem<String?>(
                    value: '__all__',
                    child: Text('全部颜色'),
                  ),
                  for (final hex in kAnnotationPalette)
                    PopupMenuItem<String?>(
                      value: hex,
                      child: Row(
                        children: [
                          Container(
                            width: 14,
                            height: 14,
                            decoration: BoxDecoration(
                              color: hexToColor(hex),
                              shape: BoxShape.circle,
                              border: Border.all(color: Colors.black26),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(hex.toUpperCase()),
                        ],
                      ),
                    ),
                ],
                child: Container(
                  width: 32,
                  height: 34,
                  decoration: BoxDecoration(
                    color: controller.listColorFilter != null
                        ? c.accentSoft
                        : c.subtleFill,
                    borderRadius: BorderRadius.circular(7),
                    border: Border.all(
                      color: controller.listColorFilter != null
                          ? c.accent
                          : c.border,
                    ),
                  ),
                  child: Center(
                    child: Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        color: controller.listColorFilter != null
                            ? hexToColor(controller.listColorFilter!)
                            : Colors.transparent,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: controller.listColorFilter != null
                              ? c.accent
                              : c.mutedText,
                          width: 1.5,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              PopupMenuButton<String>(
                tooltip: '导出批注汇总',
                onSelected: (v) => _exportAnnotations(v == 'md'),
                itemBuilder: (_) => const [
                  PopupMenuItem(
                    value: 'md',
                    child: DesktopMenuItemRow(
                      icon: Icons.description_outlined,
                      label: '导出 Markdown (.md)',
                    ),
                  ),
                  PopupMenuItem(
                    value: 'txt',
                    child: DesktopMenuItemRow(
                      icon: Icons.notes_rounded,
                      label: '导出纯文本 (.txt)',
                    ),
                  ),
                ],
                child: Container(
                  width: 32,
                  height: 34,
                  decoration: BoxDecoration(
                    color: c.subtleFill,
                    borderRadius: BorderRadius.circular(7),
                    border: Border.all(color: c.border),
                  ),
                  child: Icon(
                    Icons.ios_share_rounded,
                    size: 16,
                    color: c.mutedText,
                  ),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _searchCtrl,
                  style: const TextStyle(fontSize: AppTypography.caption),
                  decoration: AppTheme.compactInputDecoration(c).copyWith(
                    hintText: '筛选批注内容或关键字…',
                    prefixIcon: Icon(
                      Icons.search_rounded,
                      size: 14,
                      color: c.mutedText,
                    ),
                    suffixIcon: controller.listSearchQuery.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.clear_rounded, size: 14),
                            padding: EdgeInsets.zero,
                            onPressed: () {
                              _searchCtrl.clear();
                              controller.listSearchQuery = '';
                              controller.refresh();
                            },
                          ),
                  ),
                  onChanged: (v) {
                    controller.listSearchQuery = v;
                    controller.refresh();
                  },
                ),
              ),
              if (controller.listColorFilter != null) ...[
                const SizedBox(width: 6),
                InputChip(
                  label: Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: hexToColor(controller.listColorFilter!),
                      shape: BoxShape.circle,
                    ),
                  ),
                  onDeleted: () {
                    controller.listColorFilter = null;
                    controller.refresh();
                  },
                ),
              ],
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: items.isEmpty
              ? Center(
                  child: Text(
                    '暂无符合条件的批注',
                    style: TextStyle(
                      fontSize: AppTypography.body,
                      color: c.mutedText,
                    ),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(8),
                  itemCount: items.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 5),
                  itemBuilder: (_, index) {
                    final ann = items[index];
                    final selected = controller.selectedIds.contains(ann.id);
                    return DesktopHoverContainer(
                      active: selected,
                      onTap: () {
                        controller.jumpToPage(ann.page + 1);
                        controller.selectAnnotation(ann.id);
                      },
                      borderRadius: 8,
                      padding: const EdgeInsets.fromLTRB(10, 7, 6, 7),
                      baseColor: c.subtleFill.withValues(alpha: 0.65),
                      borderColor: c.border.withValues(alpha: 0.6),
                      activeColor: c.accentSoft.withValues(alpha: 0.72),
                      activeBorderColor: c.accent.withValues(alpha: 0.5),
                      hoverColor: c.hoverFill,
                      hoverBorderColor: c.hoverBorder,
                      pressedColor: c.accentSoft,
                      scaleOnPress: 0.99,
                      builder: (context, hovered, _) => Row(
                        children: [
                          Container(
                            width: 10,
                            height: 10,
                            decoration: BoxDecoration(
                              color: hexToColor(ann.color),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: Colors.black.withValues(alpha: 0.16),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  ann.summary,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: AppTypography.body,
                                    fontWeight: selected
                                        ? FontWeight.w600
                                        : FontWeight.w400,
                                    color: selected
                                        ? c.accent
                                        : Theme.of(context)
                                            .colorScheme
                                            .onSurface,
                                  ),
                                ),
                                const SizedBox(height: 1),
                                Text(
                                  '${ann.kind.label} · 第 ${ann.page + 1} 页',
                                  style: TextStyle(
                                    fontSize: AppTypography.caption,
                                    color: c.mutedText,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 4),
                          DesktopHoverContainer(
                            tooltip: '删除',
                            onTap: () =>
                                controller.deleteAnnotationById(ann.id),
                            width: 28,
                            height: 28,
                            borderRadius: 6,
                            hoverColor: const Color(0x18DC2626),
                            hoverBorderColor: const Color(0x55DC2626),
                            pressedColor: const Color(0x2ADC2626),
                            builder: (context, btnHover, _) => Center(
                              child: Icon(
                                Icons.close_rounded,
                                size: 15,
                                color:
                                    btnHover ? AppTheme.danger : c.mutedText,
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _OutlineTab extends StatelessWidget {
  const _OutlineTab({required this.controller});
  final EditorController controller;

  Future<void> _promptAddBookmark(
    BuildContext context, {
    List<int> parentPath = const [],
  }) async {
    final titleCtrl = TextEditingController(
      text: '第 ${controller.currentPage} 页书签',
    );
    final pageCtrl = TextEditingController(
      text: controller.currentPage.toString(),
    );
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: DesktopDialogHeader(
          icon: Icons.bookmark_add_outlined,
          title: parentPath.isEmpty ? '添加根书签' : '添加子书签',
          onClose: () => Navigator.of(ctx).pop(false),
        ),
        content: SizedBox(
          width: 340,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: titleCtrl,
                autofocus: true,
                decoration: AppTheme.compactInputDecoration(ctx.appColors)
                    .copyWith(labelText: '书签标题'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: pageCtrl,
                keyboardType: TextInputType.number,
                decoration: AppTheme.compactInputDecoration(ctx.appColors)
                    .copyWith(labelText: '目标页码 (1 - ${controller.pageCount})'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('添加'),
          ),
        ],
      ),
    );
    final title = titleCtrl.text.trim();
    final page = int.tryParse(pageCtrl.text.trim()) ?? controller.currentPage;
    titleCtrl.dispose();
    pageCtrl.dispose();
    if (ok == true && title.isNotEmpty) {
      controller.addOutlineBookmark(
        title: title,
        pageNumber: page,
        parentPath: parentPath,
      );
    }
  }

  Future<void> _promptEditBookmark(
    BuildContext context,
    PdfOutlineNode node,
    List<int> path,
  ) async {
    final titleCtrl = TextEditingController(text: node.title);
    final pageCtrl = TextEditingController(
      text: (node.dest?.pageNumber ?? controller.currentPage).toString(),
    );
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: DesktopDialogHeader(
          icon: Icons.edit_outlined,
          title: '编辑书签',
          onClose: () => Navigator.of(ctx).pop(false),
        ),
        content: SizedBox(
          width: 340,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: titleCtrl,
                autofocus: true,
                decoration: AppTheme.compactInputDecoration(ctx.appColors)
                    .copyWith(labelText: '书签标题'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: pageCtrl,
                keyboardType: TextInputType.number,
                decoration: AppTheme.compactInputDecoration(ctx.appColors)
                    .copyWith(labelText: '目标页码 (1 - ${controller.pageCount})'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    final title = titleCtrl.text.trim();
    final page = int.tryParse(pageCtrl.text.trim());
    titleCtrl.dispose();
    pageCtrl.dispose();
    if (ok == true && title.isNotEmpty) {
      controller.renameOutlineBookmark(path, title: title, pageNumber: page);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final hasDoc = controller.hasDocument;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
          child: Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  style: AppTheme.tonalActionButtonStyle(c),
                  onPressed: hasDoc ? () => _promptAddBookmark(context) : null,
                  icon: const Icon(Icons.bookmark_add_outlined, size: 15),
                  label: Text('为第 ${controller.currentPage} 页加书签'),
                ),
              ),
              if (controller.hasCustomOutlines) ...[
                const SizedBox(width: 6),
                DesktopHoverContainer(
                  tooltip: '已修改书签，保存文档时将写入 PDF',
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  borderRadius: 6,
                  baseColor: const Color(0x18F59E0B),
                  borderColor: const Color(0x66D97706),
                  builder: (context, _, _) => const Text(
                    '待保存',
                    style: TextStyle(
                      fontSize: AppTypography.caption,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFFD97706),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: controller.outlineNodes.isEmpty
              ? Center(
                  child: Text(
                    '当前文档无书签大纲',
                    style: TextStyle(
                      fontSize: AppTypography.body,
                      color: c.mutedText,
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  children: [
                    for (var i = 0; i < controller.outlineNodes.length; i++)
                      _OutlineNodeTile(
                        node: controller.outlineNodes[i],
                        path: [i],
                        siblingCount: controller.outlineNodes.length,
                        depth: 0,
                        controller: controller,
                        onAddChild: (path) =>
                            _promptAddBookmark(context, parentPath: path),
                        onEditNode: (node, path) =>
                            _promptEditBookmark(context, node, path),
                      ),
                  ],
                ),
        ),
      ],
    );
  }
}

class _OutlineNodeTile extends StatefulWidget {
  const _OutlineNodeTile({
    required this.node,
    required this.path,
    required this.siblingCount,
    required this.depth,
    required this.controller,
    required this.onAddChild,
    required this.onEditNode,
  });

  final PdfOutlineNode node;
  final List<int> path;
  final int siblingCount;
  final int depth;
  final EditorController controller;
  final ValueChanged<List<int>> onAddChild;
  final void Function(PdfOutlineNode node, List<int> path) onEditNode;

  @override
  State<_OutlineNodeTile> createState() => _OutlineNodeTileState();
}

class _OutlineNodeTileState extends State<_OutlineNodeTile> {
  bool _expanded = true;

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final hasChildren = widget.node.children.isNotEmpty;
    final dest = widget.node.dest;
    final idx = widget.path.last;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.only(
            left: 4.0 + widget.depth * 14.0,
            right: 4,
            top: 1,
            bottom: 1,
          ),
          child: DesktopHoverContainer(
            enabled: dest != null || hasChildren,
            onTap: dest != null
                ? () {
                    if (widget.controller.viewerController.isReady) {
                      widget.controller.viewerController.goToDest(dest);
                    } else {
                      widget.controller.jumpToPage(dest.pageNumber);
                    }
                  }
                : hasChildren
                    ? () => setState(() => _expanded = !_expanded)
                    : null,
            minHeight: 32,
            borderRadius: 6,
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
            hoverColor: c.hoverFill,
            hoverBorderColor: c.hoverBorder,
            pressedColor: c.accentSoft,
            scaleOnPress: 0.99,
            builder: (context, hovered, pressed) => Row(
              children: [
                if (hasChildren)
                  DesktopHoverContainer(
                    tooltip: _expanded ? '折叠子书签' : '展开子书签',
                    width: 24,
                    height: 24,
                    borderRadius: 5,
                    hoverColor: c.accentSoft,
                    hoverBorderColor: c.hoverBorder,
                    onTap: () => setState(() => _expanded = !_expanded),
                    builder: (context, chevronHover, _) => Center(
                      child: Icon(
                        _expanded
                            ? Icons.keyboard_arrow_down_rounded
                            : Icons.keyboard_arrow_right_rounded,
                        size: 16,
                        color: chevronHover ? c.accent : c.mutedText,
                      ),
                    ),
                  )
                else
                  const SizedBox(width: 24),
                const SizedBox(width: 2),
                Expanded(
                  child: Text(
                    widget.node.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AppTypography.body,
                      fontWeight: hovered ? FontWeight.w500 : FontWeight.w400,
                      color: hovered
                          ? c.accent
                          : Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
                ),
                if (dest != null) ...[
                  const SizedBox(width: 4),
                  Text(
                    '${dest.pageNumber}',
                    style: TextStyle(
                      fontSize: AppTypography.caption,
                      color: hovered ? c.accent : c.mutedText,
                    ),
                  ),
                ],
                PopupMenuButton<String>(
                  tooltip: '编辑此书签',
                  padding: EdgeInsets.zero,
                  iconSize: 15,
                  onSelected: (cmd) {
                    switch (cmd) {
                      case 'edit':
                        widget.onEditNode(widget.node, widget.path);
                        break;
                      case 'add_child':
                        widget.onAddChild(widget.path);
                        break;
                      case 'up':
                        widget.controller.moveOutlineBookmark(widget.path, -1);
                        break;
                      case 'down':
                        widget.controller.moveOutlineBookmark(widget.path, 1);
                        break;
                      case 'promote':
                        widget.controller.promoteOutlineBookmark(widget.path);
                        break;
                      case 'demote':
                        widget.controller.demoteOutlineBookmark(widget.path);
                        break;
                      case 'delete':
                        widget.controller.deleteOutlineBookmark(widget.path);
                        break;
                    }
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'edit', child: Text('重命名 / 改页码')),
                    const PopupMenuItem(value: 'add_child', child: Text('添加子书签')),
                    if (idx > 0)
                      const PopupMenuItem(value: 'up', child: Text('上移')),
                    if (idx + 1 < widget.siblingCount)
                      const PopupMenuItem(value: 'down', child: Text('下移')),
                    if (widget.depth > 0)
                      const PopupMenuItem(value: 'promote', child: Text('升级为上一层')),
                    if (idx > 0)
                      const PopupMenuItem(value: 'demote', child: Text('降级为子书签')),
                    const PopupMenuDivider(height: 6),
                    const PopupMenuItem(
                      value: 'delete',
                      child: Text('删除书签', style: TextStyle(color: AppTheme.danger)),
                    ),
                  ],
                  child: Icon(
                    Icons.more_vert_rounded,
                    size: 16,
                    color: hovered ? c.accent : c.mutedText,
                  ),
                ),
              ],
            ),
          ),
        ),
        if (hasChildren && _expanded)
          for (var i = 0; i < widget.node.children.length; i++)
            _OutlineNodeTile(
              node: widget.node.children[i],
              path: [...widget.path, i],
              siblingCount: widget.node.children.length,
              depth: widget.depth + 1,
              controller: widget.controller,
              onAddChild: widget.onAddChild,
              onEditNode: widget.onEditNode,
            ),
      ],
    );
  }
}
