import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../../models/annotation_model.dart';
import '../../models/app_settings.dart';
import '../../services/image_to_pdf_service.dart';
import '../../state/editor_controller.dart';
import '../../utils/page_range.dart';
import '../theme/app_theme.dart';
import '../widgets/desktop_controls.dart';
import '../widgets/hover_feedback.dart';

Future<SavedSignatureItem?> showSignaturePadDialog(
  BuildContext context,
  EditorController ctrl,
) {
  return showDialog<SavedSignatureItem>(
    context: context,
    builder: (ctx) => _SignaturePadDialog(controller: ctrl),
  );
}

class _SignaturePadDialog extends StatefulWidget {
  const _SignaturePadDialog({required this.controller});
  final EditorController controller;

  @override
  State<_SignaturePadDialog> createState() => _SignaturePadDialogState();
}

class _SignaturePadDialogState extends State<_SignaturePadDialog> {
  static const _uuid = Uuid();
  final TextEditingController _nameCtrl = TextEditingController(text: '我的签名');
  final List<List<Offset>> _strokes = [];
  List<Offset>? _activeStroke;
  Size _canvasSize = const Size(440, 170);
  String _colorHex = '#1e293b';
  double _thickness = 2.4;
  bool _saveToLibrary = true;

  @override
  void initState() {
    super.initState();
    final cur = widget.controller.stylePresetForTool(EditorTool.signature);
    _colorHex = cur.colorHex;
    _thickness = cur.thickness.clamp(1.2, 6.0);
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _importImageSignature() async {
    final picked = await FilePicker.pickFile(
      dialogTitle: '选择签名图片（支持透明 PNG）',
      type: FileType.custom,
      allowedExtensions: ImageToPdfService.supportedExtensions,
    );
    final path = picked?.path;
    if (path == null || !mounted) return;
    final imported = await widget.controller.importImageFile(path);
    if (imported == null || !mounted) {
      widget.controller.showToast('无法解码该签名图片', isError: true);
      return;
    }
    final name = _nameCtrl.text.trim().isEmpty ? '图片签名' : _nameCtrl.text.trim();
    final item = SavedSignatureItem(
      id: _uuid.v4(),
      name: name,
      colorHex: _colorHex,
      thickness: _thickness,
      aspectRatio: imported.width / math.max(imported.height, 1),
      imagePath: path,
    );
    if (_saveToLibrary) {
      widget.controller.addSavedSignature(item);
    } else {
      widget.controller.activeSignaturePreset = item;
      widget.controller.refresh();
    }
    Navigator.of(context).pop(item);
  }

  void _confirmDrawn() {
    final valid = _strokes.where((s) => s.length >= 2).toList();
    if (valid.isEmpty) return;
    var minX = double.infinity;
    var minY = double.infinity;
    var maxX = double.negativeInfinity;
    var maxY = double.negativeInfinity;
    for (final s in valid) {
      for (final p in s) {
        minX = math.min(minX, p.dx);
        minY = math.min(minY, p.dy);
        maxX = math.max(maxX, p.dx);
        maxY = math.max(maxY, p.dy);
      }
    }
    final bw = math.max(12.0, maxX - minX);
    final bh = math.max(12.0, maxY - minY);
    final normalized = <List<PdfPoint>>[
      for (final s in valid)
        [
          for (final p in s)
            PdfPoint(
              ((p.dx - minX) / bw).clamp(0.0, 1.0),
              (1.0 - (p.dy - minY) / bh).clamp(0.0, 1.0),
            ),
        ],
    ];
    final name = _nameCtrl.text.trim().isEmpty ? '手写签名' : _nameCtrl.text.trim();
    final item = SavedSignatureItem(
      id: _uuid.v4(),
      name: name,
      colorHex: _colorHex,
      thickness: _thickness,
      aspectRatio: (bw / bh).clamp(0.3, 8.0),
      strokes: normalized,
    );
    if (_saveToLibrary) {
      widget.controller.addSavedSignature(item);
    } else {
      widget.controller.activeSignaturePreset = item;
      widget.controller.refresh();
    }
    Navigator.of(context).pop(item);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final saved = widget.controller.appSettings.savedSignatures;
    final inkColors = ['#1e293b', '#1971c2', '#e03131', '#2f9e44'];

    return AlertDialog(
      title: DesktopDialogHeader(
        icon: Icons.draw_rounded,
        title: '手写签名板与签名库',
        onClose: () => Navigator.of(context).pop(),
      ),
      content: SizedBox(
        width: 500,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Text('名称:', style: TextStyle(fontSize: AppTypography.body)),
                const SizedBox(width: 8),
                SizedBox(
                  width: 140,
                  child: TextField(
                    controller: _nameCtrl,
                    style: const TextStyle(fontSize: AppTypography.body),
                    decoration: AppTheme.compactInputDecoration(c),
                  ),
                ),
                const SizedBox(width: 12),
                for (final hex in inkColors)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: DesktopHoverContainer(
                      tooltip: hex.toUpperCase(),
                      width: 24,
                      height: 24,
                      borderRadius: 12,
                      onTap: () => setState(() => _colorHex = hex),
                      builder: (context, hovered, _) => Container(
                        decoration: BoxDecoration(
                          color: hexToColor(hex),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: _colorHex == hex
                                ? c.accent
                                : (hovered ? c.hoverBorder : Colors.black26),
                            width: _colorHex == hex ? 2.2 : 1,
                          ),
                        ),
                      ),
                    ),
                  ),
                const Spacer(),
                SizedBox(
                  width: 96,
                  child: Slider(
                    min: 1.2,
                    max: 5.0,
                    value: _thickness,
                    onChanged: (v) => setState(() => _thickness = v),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Container(
              height: 170,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.border),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(7),
                child: LayoutBuilder(
                  builder: (context, box) {
                    _canvasSize = Size(box.maxWidth, box.maxHeight);
                    return Listener(
                      behavior: HitTestBehavior.opaque,
                      onPointerDown: (e) {
                        setState(() {
                          _activeStroke = [e.localPosition];
                          _strokes.add(_activeStroke!);
                        });
                      },
                      onPointerMove: (e) {
                        if (_activeStroke == null) return;
                        final clamped = Offset(
                          e.localPosition.dx.clamp(0.0, _canvasSize.width),
                          e.localPosition.dy.clamp(0.0, _canvasSize.height),
                        );
                        if (_activeStroke!.isEmpty ||
                            (_activeStroke!.last - clamped).distance >= 1.5) {
                          setState(() => _activeStroke!.add(clamped));
                        }
                      },
                      onPointerUp: (_) => _activeStroke = null,
                      onPointerCancel: (_) => _activeStroke = null,
                      child: CustomPaint(
                        size: Size.infinite,
                        painter: _SignaturePadPainter(
                          strokes: _strokes,
                          color: hexToColor(_colorHex),
                          thickness: _thickness,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                TextButton.icon(
                  onPressed: _strokes.isEmpty
                      ? null
                      : () => setState(() => _strokes.removeLast()),
                  icon: const Icon(Icons.undo_rounded, size: 15),
                  label: const Text('撤销一笔'),
                ),
                TextButton.icon(
                  onPressed:
                      _strokes.isEmpty ? null : () => setState(_strokes.clear),
                  icon: const Icon(Icons.clear_all_rounded, size: 15),
                  label: const Text('清空重写'),
                ),
                const Spacer(),
                OutlinedButton.icon(
                  onPressed: _importImageSignature,
                  icon: const Icon(Icons.image_outlined, size: 15),
                  label: const Text('导入签名图片'),
                ),
              ],
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              controlAffinity: ListTileControlAffinity.leading,
              title: const Text(
                '将新签名保存到本地签名库（下次点击直接落章）',
                style: TextStyle(fontSize: AppTypography.body),
              ),
              value: _saveToLibrary,
              onChanged: (v) => setState(() => _saveToLibrary = v ?? true),
            ),
            if (saved.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                '已保存的签名（点击即可直接选用）',
                style: TextStyle(
                  fontSize: AppTypography.caption,
                  color: c.mutedText,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final item in saved)
                    InputChip(
                      label: Text(
                        item.name,
                        style: const TextStyle(fontSize: AppTypography.caption),
                      ),
                      selected: widget.controller.activeSignaturePreset?.id == item.id,
                      onPressed: () {
                        widget.controller.activeSignaturePreset = item;
                        widget.controller.refresh();
                        Navigator.of(context).pop(item);
                      },
                      onDeleted: () {
                        widget.controller.removeSavedSignature(item.id);
                        setState(() {});
                      },
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed:
              _strokes.any((s) => s.length >= 2) ? _confirmDrawn : null,
          child: const Text('使用此签名'),
        ),
      ],
    );
  }
}

class _SignaturePadPainter extends CustomPainter {
  const _SignaturePadPainter({
    required this.strokes,
    required this.color,
    required this.thickness,
  });

  final List<List<Offset>> strokes;
  final Color color;
  final double thickness;

  @override
  void paint(Canvas canvas, Size size) {
    final guidePaint = Paint()
      ..color = const Color(0xFFE2E8F0)
      ..strokeWidth = 1;
    canvas.drawLine(
      Offset(18, size.height * 0.72),
      Offset(size.width - 18, size.height * 0.72),
      guidePaint,
    );

    if (strokes.isEmpty) {
      final tp = TextPainter(
        text: const TextSpan(
          text: '请在此区域手写签名',
          style: TextStyle(color: Color(0xFF94A3B8), fontSize: 13),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(
        canvas,
        Offset((size.width - tp.width) / 2, (size.height - tp.height) / 2 - 6),
      );
      return;
    }

    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = thickness
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    for (final stroke in strokes) {
      if (stroke.length < 2) continue;
      final path = Path()..moveTo(stroke.first.dx, stroke.first.dy);
      for (var i = 1; i < stroke.length; i++) {
        path.lineTo(stroke[i].dx, stroke[i].dy);
      }
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _SignaturePadPainter oldDelegate) => true;
}

Future<CustomStampTemplate?> showCustomStampDialog(
  BuildContext context,
  EditorController ctrl,
) {
  return showDialog<CustomStampTemplate>(
    context: context,
    builder: (ctx) => _CustomStampDialog(controller: ctrl),
  );
}

class _CustomStampDialog extends StatefulWidget {
  const _CustomStampDialog({required this.controller});
  final EditorController controller;

  @override
  State<_CustomStampDialog> createState() => _CustomStampDialogState();
}

class _CustomStampDialogState extends State<_CustomStampDialog> {
  static const _uuid = Uuid();
  final TextEditingController _labelCtrl = TextEditingController(text: '核验通过');
  String _colorHex = '#e03131';
  String _shape = 'doubleBox';
  String? _fontFamily;

  @override
  void initState() {
    super.initState();
    _fontFamily = widget.controller.defaultFontFamily;
  }

  @override
  void dispose() {
    _labelCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final saved = widget.controller.appSettings.customStamps;
    final color = hexToColor(_colorHex);

    return AlertDialog(
      title: DesktopDialogHeader(
        icon: Icons.approval_outlined,
        title: '自定义图章构建器',
        onClose: () => Navigator.of(context).pop(),
      ),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _labelCtrl,
              decoration: AppTheme.compactInputDecoration(c).copyWith(
                labelText: '图章文字（支持中英文/日期）',
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Text(
                  '印框样式:',
                  style: TextStyle(fontSize: AppTypography.body, color: c.mutedText),
                ),
                const SizedBox(width: 8),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'box', label: Text('单框')),
                    ButtonSegment(value: 'doubleBox', label: Text('双框')),
                    ButtonSegment(value: 'oval', label: Text('椭圆')),
                  ],
                  selected: {_shape},
                  onSelectionChanged: (v) => setState(() => _shape = v.first),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              children: [
                for (final hex in kAnnotationPalette)
                  GestureDetector(
                    onTap: () => setState(() => _colorHex = hex),
                    child: Container(
                      width: 24,
                      height: 24,
                      decoration: BoxDecoration(
                        color: hexToColor(hex),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: _colorHex == hex ? c.accent : Colors.black26,
                          width: _colorHex == hex ? 2.5 : 1,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            Center(
              child: Container(
                width: 170,
                height: 58,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.08),
                  borderRadius: _shape == 'oval'
                      ? BorderRadius.circular(999)
                      : BorderRadius.circular(5),
                  border: Border.all(color: color, width: 2.2),
                ),
                padding: EdgeInsets.all(_shape == 'doubleBox' ? 3 : 0),
                child: Container(
                  decoration: _shape == 'doubleBox'
                      ? BoxDecoration(
                          borderRadius: BorderRadius.circular(3),
                          border: Border.all(color: color, width: 1.1),
                        )
                      : null,
                  alignment: Alignment.center,
                  child: Text(
                    _labelCtrl.text.trim().isEmpty
                        ? '图章预览'
                        : _labelCtrl.text.trim(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: color,
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      fontFamily: _fontFamily,
                    ),
                  ),
                ),
              ),
            ),
            if (saved.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                '已保存的自定义图章：',
                style: TextStyle(fontSize: AppTypography.caption, color: c.mutedText),
              ),
              const SizedBox(height: 4),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final s in saved)
                    InputChip(
                      label: Text(
                        s.label,
                        style: TextStyle(
                          fontSize: AppTypography.caption,
                          color: hexToColor(s.colorHex),
                        ),
                      ),
                      selected: widget.controller.activeCustomStampId == s.id,
                      onPressed: () {
                        widget.controller.activeCustomStampId = s.id;
                        widget.controller.refresh();
                        Navigator.of(context).pop(s);
                      },
                      onDeleted: () {
                        widget.controller.removeCustomStamp(s.id);
                        setState(() {});
                      },
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _labelCtrl.text.trim().isEmpty
              ? null
              : () {
                  final tpl = CustomStampTemplate(
                    id: _uuid.v4(),
                    label: _labelCtrl.text.trim(),
                    colorHex: _colorHex,
                    fontFamily: _fontFamily,
                    shape: _shape,
                  );
                  widget.controller.addCustomStamp(tpl);
                  Navigator.of(context).pop(tpl);
                },
          child: const Text('保存并使用'),
        ),
      ],
    );
  }
}

Future<void> showMeasureCalibrationDialog(
  BuildContext context,
  EditorController ctrl, {
  PdfAnnotationItem? selectedMeasure,
}) async {
  var unit = selectedMeasure?.unit ?? ctrl.measureUnit;
  if (!kMeasureUnits.contains(unit)) unit = 'mm';
  var ratio = selectedMeasure?.measureScaleRatio ?? ctrl.measureScaleRatio;
  final segPt = selectedMeasure == null
      ? 0.0
      : hypot(
          (selectedMeasure.to?.x ?? selectedMeasure.bbox.right) -
              (selectedMeasure.from?.x ?? selectedMeasure.bbox.x),
          (selectedMeasure.to?.y ?? selectedMeasure.bbox.top) -
              (selectedMeasure.from?.y ?? selectedMeasure.bbox.y),
        );
  final knownCtrl = TextEditingController();
  final ratioCtrl = TextEditingController(
    text: ratio == ratio.roundToDouble()
        ? ratio.toStringAsFixed(0)
        : ratio.toStringAsFixed(3),
  );

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final c = ctx.appColors;
        return AlertDialog(
          title: DesktopDialogHeader(
            icon: Icons.straighten_rounded,
            title: '测量单位与比例尺校准',
            onClose: () => Navigator.of(ctx).pop(),
          ),
          content: SizedBox(
            width: 400,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '长度显示单位',
                  style: TextStyle(fontSize: AppTypography.caption, color: c.mutedText),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  children: [
                    for (final u in kMeasureUnits)
                      ChoiceChip(
                        label: Text(u),
                        selected: unit == u,
                        onSelected: (_) => setState(() => unit = u),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  '图纸比例系数（实际尺寸 = 纸面尺寸 × 比例系数）',
                  style: TextStyle(fontSize: AppTypography.caption, color: c.mutedText),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final preset in [1.0, 10.0, 50.0, 100.0, 200.0])
                      ChoiceChip(
                        label: Text('1:${preset.toInt()}'),
                        selected: (ratio - preset).abs() < 1e-4,
                        onSelected: (_) => setState(() {
                          ratio = preset;
                          ratioCtrl.text = preset.toInt().toString();
                        }),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: ratioCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: AppTheme.compactInputDecoration(c).copyWith(
                    labelText: '自定义比例系数',
                  ),
                  onChanged: (v) {
                    final parsed = double.tryParse(v.trim());
                    if (parsed != null && parsed > 0) {
                      ratio = parsed;
                    }
                  },
                ),
                if (segPt > 1.0) ...[
                  const SizedBox(height: 12),
                  Text(
                    '按当前选中的测量线段已知实际长度反算（纸面 ${segPt.toStringAsFixed(1)} pt）：',
                    style: TextStyle(fontSize: AppTypography.caption, color: c.mutedText),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: knownCtrl,
                          keyboardType:
                              const TextInputType.numberWithOptions(decimal: true),
                          decoration: AppTheme.compactInputDecoration(c).copyWith(
                            hintText: '输入实际长度 ($unit)',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        onPressed: () {
                          final known = double.tryParse(knownCtrl.text.trim());
                          if (known == null || known <= 0) return;
                          final calc = computeScaleRatioFromKnownDistance(
                            pdfPoints: segPt,
                            actualValue: known,
                            unit: unit,
                          );
                          setState(() {
                            ratio = calc;
                            ratioCtrl.text = calc.toStringAsFixed(3);
                          });
                        },
                        child: const Text('反算'),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                final parsed = double.tryParse(ratioCtrl.text.trim()) ?? ratio;
                final finalRatio = parsed > 0 ? parsed : 1.0;
                ctrl.setMeasureCalibration(unit: unit, scaleRatio: finalRatio);
                if (selectedMeasure != null) {
                  ctrl.patchAnnotation(
                    selectedMeasure.id,
                    (cur) => cur.copyWith(
                      unit: unit,
                      measureScaleRatio: finalRatio,
                    ),
                  );
                }
                Navigator.of(ctx).pop();
              },
              child: const Text('应用设置'),
            ),
          ],
        );
      },
    ),
  );
  knownCtrl.dispose();
  ratioCtrl.dispose();
}
