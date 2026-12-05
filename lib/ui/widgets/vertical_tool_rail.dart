import 'package:flutter/material.dart';

import '../../models/annotation_model.dart';
import '../../services/system_fonts_service.dart';
import '../../state/editor_controller.dart';
import '../../utils/page_range.dart';
import '../dialogs/signature_stamp_dialogs.dart';
import '../theme/app_theme.dart';
import 'desktop_controls.dart';
import 'hover_feedback.dart';

IconData iconForEditorTool(EditorTool tool) => switch (tool) {
  EditorTool.select => Icons.near_me_outlined,
  EditorTool.highlight => Icons.highlight_rounded,
  EditorTool.underline => Icons.format_underlined_rounded,
  EditorTool.strikeout => Icons.strikethrough_s_rounded,
  EditorTool.squiggly => Icons.waves_rounded,
  EditorTool.rect => Icons.crop_square_rounded,
  EditorTool.ellipse => Icons.panorama_fish_eye_rounded,
  EditorTool.ink => Icons.gesture_rounded,
  EditorTool.eraser => Icons.cleaning_services_outlined,
  EditorTool.arrow => Icons.north_east_rounded,
  EditorTool.measure => Icons.straighten_rounded,
  EditorTool.text => Icons.title_rounded,
  EditorTool.note => Icons.sticky_note_2_outlined,
  EditorTool.signature => Icons.draw_rounded,
  EditorTool.stamp => Icons.approval_outlined,
  EditorTool.image => Icons.add_photo_alternate_outlined,
  EditorTool.redact => Icons.block_rounded,
};

final Map<EditorTool, IconData> editorToolIcons = {
  for (final tool in EditorTool.values) tool: iconForEditorTool(tool),
};

class VerticalToolRail extends StatelessWidget {
  const VerticalToolRail({super.key, required this.controller});

  static const width = 46.0;
  static const _groups = [
    [
      EditorTool.select,
      EditorTool.highlight,
      EditorTool.underline,
      EditorTool.strikeout,
      EditorTool.squiggly,
    ],
    [
      EditorTool.rect,
      EditorTool.ellipse,
      EditorTool.ink,
      EditorTool.eraser,
      EditorTool.arrow,
      EditorTool.measure,
    ],
    [
      EditorTool.text,
      EditorTool.note,
      EditorTool.signature,
      EditorTool.stamp,
      EditorTool.image,
      EditorTool.redact,
    ],
  ];

  final EditorController controller;

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    return SizedBox(
      width: width,
      height: double.infinity,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.surfaceBg,
          border: Border(right: BorderSide(color: c.border)),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compact = constraints.maxHeight < 650;
            final btnHeight = compact
                ? ((constraints.maxHeight - 24) / 18.0).clamp(24.0, 34.0)
                : 34.0;
            final vPad = btnHeight < 30 ? 0.0 : 1.0;
            final divMargin = btnHeight < 30 ? 2.5 : 5.0;
            return SingleChildScrollView(
              primary: false,
              padding: EdgeInsets.fromLTRB(0, btnHeight < 30 ? 3 : 6, 1, btnHeight < 30 ? 3 : 6),
              child: Column(
                children: [
                  for (var i = 0; i < _groups.length; i++) ...[
                    if (i > 0)
                      Container(
                        width: 20,
                        height: 1,
                        margin: EdgeInsets.symmetric(vertical: divMargin),
                        color: c.border,
                      ),
                    for (final tool in _groups[i])
                      Padding(
                        padding: EdgeInsets.symmetric(vertical: vPad),
                        child: _ToolButton(
                          tool: tool,
                          height: btnHeight,
                          active: controller.tool == tool,
                          onTap: () => controller.setTool(tool),
                        ),
                      ),
                  ],
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _ToolButton extends StatelessWidget {
  const _ToolButton({
    required this.tool,
    required this.active,
    required this.onTap,
    this.height = 34,
  });

  final EditorTool tool;
  final bool active;
  final VoidCallback onTap;
  final double height;

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    return Stack(
      clipBehavior: Clip.none,
      alignment: Alignment.centerLeft,
      children: [
        DesktopHoverContainer(
          width: 34,
          height: height,
          borderRadius: 7,
          tooltip: tool.tooltip,
          semanticLabel: tool.tooltip,
          active: active,
          onTap: onTap,
          activeColor: c.accentSoft,
          activeBorderColor: Colors.transparent,
          hoverColor: c.hoverFill,
          hoverBorderColor: Colors.transparent,
          pressedColor: c.accentSoft,
          builder: (context, hovered, _) => Icon(
            editorToolIcons[tool],
            size: 18,
            color: active || hovered ? c.accent : c.mutedText,
          ),
        ),
        if (active)
          Positioned(
            left: -4,
            child: IgnorePointer(
              child: Container(
                width: 2.5,
                height: 18,
                decoration: BoxDecoration(
                  color: c.accent,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class ToolContextStrip extends StatelessWidget {
  const ToolContextStrip({
    super.key,
    required this.controller,
    this.onApplyRedactions,
  });

  final EditorController controller;
  final VoidCallback? onApplyRedactions;

  static bool _showsFont(EditorController controller) =>
      controller.tool == EditorTool.text || controller.tool == EditorTool.stamp;

  static bool _showsPalette(EditorTool tool) =>
      tool.annotationKind != null &&
      tool != EditorTool.image &&
      tool != EditorTool.stamp;

  static bool _showsThickness(EditorTool tool) => switch (tool) {
        EditorTool.underline ||
        EditorTool.strikeout ||
        EditorTool.squiggly ||
        EditorTool.rect ||
        EditorTool.ellipse ||
        EditorTool.ink ||
        EditorTool.arrow ||
        EditorTool.measure ||
        EditorTool.signature =>
          true,
        _ => false,
      };

  static bool _showsRedactAction(EditorController controller) =>
      controller.hasPendingRedactions &&
      (controller.tool == EditorTool.redact ||
          controller.annotations.any(
            (a) =>
                a.kind == AnnotationKind.redact &&
                controller.selectedIds.contains(a.id),
          ));

  static bool isVisibleFor(EditorController controller) =>
      controller.tool != EditorTool.select || controller.selectedIds.isNotEmpty;

  // A single-line budget; on narrower canvases the control groups wrap together.
  static double inlineWidthFor(EditorController controller) =>
      16 +
      (_showsPalette(controller.tool) ? 200 : 0) +
      (_showsThickness(controller.tool) ? 88 : 0) +
      (controller.tool == EditorTool.text ? 220 : 0) +
      (controller.tool == EditorTool.stamp ? 230 : 0) +
      (controller.tool == EditorTool.signature ? 220 : 0) +
      (controller.tool == EditorTool.measure ? 190 : 0) +
      (_showsFont(controller) ? 160 : 0) +
      (_showsRedactAction(controller) ? 140 : 0) +
      (controller.selectedIds.length >= 2 ? 220 : 0) +
      (controller.selectedIds.isNotEmpty ? 240 : 0);

  @override
  Widget build(BuildContext context) {
    if (!isVisibleFor(controller)) return const SizedBox.shrink();
    final c = context.appColors;
    final tool = controller.tool;
    final preset = controller.stylePresetForTool(tool);

    return Material(
      color: c.elevatedBg,
      elevation: 3,
      shadowColor: Colors.black.withValues(alpha: 0.16),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: c.border),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (_showsPalette(tool))
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final hex in kAnnotationPalette)
                    DesktopHoverContainer(
                      tooltip: '预设颜色 ${hex.toUpperCase()}',
                      width: 24,
                      height: 24,
                      borderRadius: 12,
                      hoverColor: c.hoverFill,
                      hoverBorderColor: c.hoverBorder,
                      onTap: () => controller.updateToolPreset(
                        tool,
                        (cur) => cur.copyWith(colorHex: hex),
                      ),
                      builder: (context, hovered, _) {
                        final selected =
                            preset.colorHex.toLowerCase() == hex.toLowerCase();
                        return Center(
                          child: Container(
                            width: 16,
                            height: 16,
                            decoration: BoxDecoration(
                              color: hexToColor(hex),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: selected
                                    ? c.accent
                                    : (hovered ? c.hoverBorder : Colors.black26),
                                width: selected ? 2.2 : 1,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                ],
              ),
            if (_showsThickness(tool))
              _ControlGroup(
                label: '线宽:',
                child: DesktopSelect<double?>(
                  value: const [1.0, 1.5, 2.0, 3.0, 5.0]
                          .contains(preset.thickness)
                      ? preset.thickness
                      : null,
                  minHeight: 30,
                  borderRadius: 6,
                  hint: Text(
                    '${preset.thickness.toStringAsFixed(1)}pt',
                    style: const TextStyle(fontSize: AppTypography.body),
                  ),
                  items: [
                    for (final w in const [1.0, 1.5, 2.0, 3.0, 5.0])
                      DropdownMenuItem<double?>(
                        value: w,
                        child: Text(
                          '${w.toStringAsFixed(1)}pt',
                          style: const TextStyle(fontSize: AppTypography.body),
                        ),
                      ),
                  ],
                  onChanged: (w) {
                    if (w == null) return;
                    controller.updateToolPreset(
                      tool,
                      (cur) => cur.copyWith(thickness: w),
                    );
                  },
                ),
              ),
            if (tool == EditorTool.text) ...[
              DesktopSelect<double?>(
                value: const [10.0, 12.0, 14.0, 16.0, 20.0, 24.0, 32.0]
                        .contains(preset.fontSize)
                    ? preset.fontSize
                    : null,
                minHeight: 30,
                borderRadius: 6,
                hint: Text(
                  '${preset.fontSize.round()}pt',
                  style: const TextStyle(fontSize: AppTypography.body),
                ),
                items: [
                  for (final sz in const [
                    10.0,
                    12.0,
                    14.0,
                    16.0,
                    20.0,
                    24.0,
                    32.0,
                  ])
                    DropdownMenuItem<double?>(
                      value: sz,
                      child: Text(
                        '${sz.round()}pt',
                        style: const TextStyle(fontSize: AppTypography.body),
                      ),
                    ),
                ],
                onChanged: (sz) {
                  if (sz == null) return;
                  controller.updateToolPreset(
                    tool,
                    (cur) => cur.copyWith(fontSize: sz),
                  );
                },
              ),
              _ToggleChip(
                icon: Icons.format_bold_rounded,
                tooltip: '加粗',
                active: preset.bold,
                onTap: () => controller.updateToolPreset(
                  tool,
                  (cur) => cur.copyWith(bold: !cur.bold),
                ),
              ),
              _ToggleChip(
                icon: Icons.format_italic_rounded,
                tooltip: '斜体',
                active: preset.italic,
                onTap: () => controller.updateToolPreset(
                  tool,
                  (cur) => cur.copyWith(italic: !cur.italic),
                ),
              ),
              _ToggleChip(
                icon: switch (preset.textAlign) {
                  'center' => Icons.format_align_center_rounded,
                  'right' => Icons.format_align_right_rounded,
                  _ => Icons.format_align_left_rounded,
                },
                tooltip: '切换文字对齐',
                active: preset.textAlign != 'left',
                onTap: () => controller.updateToolPreset(
                  tool,
                  (cur) => cur.copyWith(
                    textAlign: switch (cur.textAlign) {
                      'left' => 'center',
                      'center' => 'right',
                      _ => 'left',
                    },
                  ),
                ),
              ),
              _ToggleChip(
                icon: Icons.format_color_fill_rounded,
                tooltip: preset.fillColorHex == null ? '开启白色文本框背景' : '取消文本框背景',
                active: preset.fillColorHex != null,
                onTap: () => controller.updateToolPreset(
                  tool,
                  (cur) => cur.fillColorHex == null
                      ? cur.copyWith(
                          fillColorHex: '#ffffff',
                          borderColorHex: cur.borderColorHex ?? '#cbd5e1',
                          borderWidth: cur.borderWidth > 0 ? cur.borderWidth : 0.8,
                        )
                      : cur.copyWith(clearFillColor: true, borderWidth: 0),
                ),
              ),
            ],
            if (tool == EditorTool.stamp) ...[
              _ControlGroup(
                label: '图章:',
                child: DesktopSelect<String>(
                  value: controller.activeCustomStampId != null &&
                          controller.appSettings.customStamps.any(
                            (s) => s.id == controller.activeCustomStampId,
                          )
                      ? 'custom:${controller.activeCustomStampId}'
                      : 'preset:${controller.stampPreset.key}',
                  minHeight: 30,
                  borderRadius: 6,
                  items: [
                    for (final s in StampPreset.values)
                      DropdownMenuItem(
                        value: 'preset:${s.key}',
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                color: Color(s.colorValue),
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              s.label,
                              style: const TextStyle(fontSize: AppTypography.body),
                            ),
                          ],
                        ),
                      ),
                    for (final cs in controller.appSettings.customStamps)
                      DropdownMenuItem(
                        value: 'custom:${cs.id}',
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                color: hexToColor(cs.colorHex),
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              cs.label,
                              style: const TextStyle(fontSize: AppTypography.body),
                            ),
                          ],
                        ),
                      ),
                  ],
                  onChanged: (val) {
                    if (val == null) return;
                    if (val.startsWith('preset:')) {
                      controller.activeCustomStampId = null;
                      controller.stampPreset =
                          StampPreset.fromKey(val.substring('preset:'.length));
                    } else if (val.startsWith('custom:')) {
                      controller.activeCustomStampId =
                          val.substring('custom:'.length);
                    }
                    controller.refresh();
                  },
                ),
              ),
              _SelectionAction(
                icon: Icons.add_box_outlined,
                label: '自定义',
                onTap: () => showCustomStampDialog(context, controller),
              ),
            ],
            if (_showsFont(controller))
              _ControlGroup(
                label: '字体:',
                child: SizedBox(
                  width: 136,
                  child: DesktopSelect<String?>(
                    value: controller.systemFonts.any((font) => font.family == controller.defaultFontFamily)
                        ? controller.defaultFontFamily
                        : null,
                    minHeight: 30,
                    borderRadius: 6,
                    isExpanded: true,
                    hint: const Text('默认中文字体', overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: AppTypography.body)),
                    items: [
                      const DropdownMenuItem<String?>(
                        value: null,
                        child: Text('默认中文字体', overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: AppTypography.body)),
                      ),
                      for (final font in controller.systemFonts)
                        DropdownMenuItem<String?>(
                          value: font.family,
                          child: Text(font.label, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: AppTypography.body)),
                        ),
                    ],
                    onChanged: (family) async {
                      if (family != null) {
                        final face = await SystemFontsService.findFont(family);
                        if (face != null) await SystemFontsService.ensureFlutterFontLoaded(face);
                      }
                      if (!context.mounted) return;
                      controller.defaultFontFamily = family;
                      controller.refresh();
                    },
                  ),
                ),
              ),
            if (tool == EditorTool.signature) ...[
              Text(
                controller.activeSignaturePreset != null
                    ? '当前签名: ${controller.activeSignaturePreset!.name}'
                    : '未选签名',
                style: TextStyle(fontSize: AppTypography.caption, color: c.mutedText),
              ),
              _SelectionAction(
                icon: Icons.draw_rounded,
                label: '签名板 / 签名库',
                onTap: () => showSignaturePadDialog(context, controller),
              ),
            ],
            if (tool == EditorTool.measure) ...[
              _ControlGroup(
                label: '单位:',
                child: DesktopSelect<String>(
                  value: kMeasureUnits.contains(controller.measureUnit)
                      ? controller.measureUnit
                      : 'mm',
                  minHeight: 30,
                  borderRadius: 6,
                  items: [
                    for (final u in kMeasureUnits)
                      DropdownMenuItem(
                        value: u,
                        child: Text(u, style: const TextStyle(fontSize: AppTypography.body)),
                      ),
                  ],
                  onChanged: (u) {
                    if (u == null) return;
                    controller.setMeasureCalibration(unit: u);
                  },
                ),
              ),
              _SelectionAction(
                icon: Icons.tune_rounded,
                label: '比例尺 1:${controller.measureScaleRatio == controller.measureScaleRatio.roundToDouble() ? controller.measureScaleRatio.toInt() : controller.measureScaleRatio.toStringAsFixed(2)}',
                onTap: () => showMeasureCalibrationDialog(context, controller),
              ),
            ],
            if (tool == EditorTool.eraser)
              Text(
                '按住拖拽分段擦除画笔与签名笔画',
                style: TextStyle(fontSize: AppTypography.caption, color: c.mutedText),
              ),
            if (controller.selectedIds.isNotEmpty)
              Wrap(
                spacing: 3,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      '已选 ${controller.selectedIds.length} 项',
                      style: TextStyle(fontSize: AppTypography.caption, fontWeight: FontWeight.w600, color: c.accent),
                    ),
                  ),
                  if (controller.selectedIds.length >= 2) ...[
                    _ToggleChip(
                      icon: Icons.align_horizontal_left_rounded,
                      tooltip: '左对齐',
                      onTap: () => controller.alignSelectedAnnotations('left'),
                    ),
                    _ToggleChip(
                      icon: Icons.align_horizontal_center_rounded,
                      tooltip: '水平居中对齐',
                      onTap: () => controller.alignSelectedAnnotations('centerH'),
                    ),
                    _ToggleChip(
                      icon: Icons.align_horizontal_right_rounded,
                      tooltip: '右对齐',
                      onTap: () => controller.alignSelectedAnnotations('right'),
                    ),
                    _ToggleChip(
                      icon: Icons.align_vertical_top_rounded,
                      tooltip: '顶对齐',
                      onTap: () => controller.alignSelectedAnnotations('top'),
                    ),
                    _ToggleChip(
                      icon: Icons.align_vertical_center_rounded,
                      tooltip: '垂直居中对齐',
                      onTap: () => controller.alignSelectedAnnotations('centerV'),
                    ),
                    _ToggleChip(
                      icon: Icons.align_vertical_bottom_rounded,
                      tooltip: '底对齐',
                      onTap: () => controller.alignSelectedAnnotations('bottom'),
                    ),
                    if (controller.selectedIds.length >= 3) ...[
                      _ToggleChip(
                        icon: Icons.horizontal_distribute_rounded,
                        tooltip: '水平等距分布',
                        onTap: () =>
                            controller.alignSelectedAnnotations('distributeH'),
                      ),
                      _ToggleChip(
                        icon: Icons.vertical_distribute_rounded,
                        tooltip: '垂直等距分布',
                        onTap: () =>
                            controller.alignSelectedAnnotations('distributeV'),
                      ),
                    ],
                  ],
                  _SelectionAction(icon: Icons.copy_rounded, label: '复制', onTap: controller.copySelectedAnnotations),
                  _SelectionAction(icon: Icons.control_point_duplicate_rounded, label: '再制', onTap: controller.duplicateSelectedAnnotations),
                  _SelectionAction(icon: Icons.delete_outline_rounded, label: '删除', danger: true, onTap: controller.deleteSelectedAnnotations),
                ],
              ),
            if (_showsRedactAction(controller) && onApplyRedactions != null)
              _SelectionAction(
                icon: Icons.block_rounded,
                label: '应用涂黑 (${controller.pendingRedactionCount})',
                danger: true,
                onTap: onApplyRedactions!,
              ),
          ],
        ),
      ),
    );
  }
}

class _ToggleChip extends StatelessWidget {
  const _ToggleChip({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    return DesktopHoverContainer(
      tooltip: tooltip,
      active: active,
      onTap: onTap,
      width: 28,
      height: 28,
      borderRadius: 6,
      baseColor: c.subtleFill,
      borderColor: c.border,
      activeColor: c.accentSoft,
      activeBorderColor: c.accent.withValues(alpha: 0.45),
      hoverColor: c.hoverFill,
      hoverBorderColor: c.hoverBorder,
      pressedColor: c.accentSoft,
      builder: (context, hovered, _) => Center(
        child: Icon(
          icon,
          size: 15,
          color: (active || hovered)
              ? c.accent
              : Theme.of(context).colorScheme.onSurface,
        ),
      ),
    );
  }
}

class _ControlGroup extends StatelessWidget {
  const _ControlGroup({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: TextStyle(fontSize: AppTypography.caption, color: context.appColors.mutedText)),
        const SizedBox(width: 5),
        Flexible(child: child),
      ],
    );
  }
}

class _SelectionAction extends StatelessWidget {
  const _SelectionAction({required this.icon, required this.label, required this.onTap, this.danger = false});

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final scheme = Theme.of(context).colorScheme;
    return DesktopHoverContainer(
      minHeight: 30,
      borderRadius: 6,
      padding: const EdgeInsets.symmetric(horizontal: 5),
      onTap: onTap,
      hoverColor: danger ? scheme.error.withValues(alpha: 0.1) : c.hoverFill,
      hoverBorderColor: Colors.transparent,
      pressedColor: c.accentSoft,
      builder: (context, hovered, _) {
        final color = danger ? scheme.error : hovered ? c.accent : c.mutedText;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 4),
            Text(label, style: TextStyle(fontSize: AppTypography.caption, color: color)),
          ],
        );
      },
    );
  }
}
