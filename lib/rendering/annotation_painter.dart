import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../models/annotation_model.dart';
import '../utils/page_range.dart';

/// 将 PDF 用户空间坐标（原点左下，Y 向上，未经视图旋转）映射到当前显示页面屏幕坐标。
/// [pageSizePt] 为 PDF 页面在视图旋转后的显示宽高（单位 pt）；
/// [rawPageSizePt] 为未经视图旋转的 PDF 页面宽高（含页面自身 /Rotate，或统一按 PDF 原始空间换算）。
class PdfScreenTransform {
  const PdfScreenTransform({
    required this.rawWidthPt,
    required this.rawHeightPt,
    required this.scale,
    required this.viewRotationDeg,
  });

  final double rawWidthPt;
  final double rawHeightPt;
  final double scale;
  final int viewRotationDeg; // 0, 90, 180, 270 clockwise

  int get _rot => ((viewRotationDeg ~/ 90) % 4 + 4) % 4;

  double get displayWidthPx => (_rot.isOdd ? rawHeightPt : rawWidthPt) * scale;
  double get displayHeightPx => (_rot.isOdd ? rawWidthPt : rawHeightPt) * scale;

  /// PDF 用户空间点 (x, y) -> 屏幕坐标 Offset (dx, dy)
  Offset pdfToScreen(PdfPoint p) {
    final sx = p.x * scale;
    final sy = (rawHeightPt - p.y) * scale;
    final w = rawWidthPt * scale;
    final h = rawHeightPt * scale;
    return switch (_rot) {
      1 => Offset(h - sy, sx),
      2 => Offset(w - sx, h - sy),
      3 => Offset(sy, w - sx),
      _ => Offset(sx, sy),
    };
  }

  /// 屏幕坐标 Offset -> PDF 用户空间点
  PdfPoint screenToPdf(Offset o) {
    final w = rawWidthPt * scale;
    final h = rawHeightPt * scale;
    late final double sx;
    late final double sy;
    switch (_rot) {
      case 1:
        sx = o.dy;
        sy = h - o.dx;
        break;
      case 2:
        sx = w - o.dx;
        sy = h - o.dy;
        break;
      case 3:
        sx = w - o.dy;
        sy = o.dx;
        break;
      default:
        sx = o.dx;
        sy = o.dy;
    }
    return PdfPoint(sx / scale, rawHeightPt - (sy / scale));
  }

  Rect pdfRectToScreen(PdfRectBox box) {
    final p1 = pdfToScreen(PdfPoint(box.x, box.y));
    final p2 = pdfToScreen(PdfPoint(box.right, box.top));
    return Rect.fromLTRB(
      math.min(p1.dx, p2.dx),
      math.min(p1.dy, p2.dy),
      math.max(p1.dx, p2.dx),
      math.max(p1.dy, p2.dy),
    );
  }
}

/// 统一绘制单条批注到 Canvas（用于实时页面叠加层、导出图片、打印渲染）
void paintAnnotationOnCanvas({
  required Canvas canvas,
  required PdfScreenTransform transform,
  required PdfAnnotationItem ann,
  Map<String, ui.Image> loadedImages = const {},
  Offset dragOffsetScreen = Offset.zero,
}) {
  canvas.save();
  if (dragOffsetScreen != Offset.zero) {
    canvas.translate(dragOffsetScreen.dx, dragOffsetScreen.dy);
  }

  final color = hexToColor(ann.color, opacity: ann.opacity);
  final scale = transform.scale;
  final rect = transform.pdfRectToScreen(ann.bbox);

  switch (ann.kind) {
    case AnnotationKind.highlight:
      final paint = Paint()
        ..color = color
        ..style = PaintingStyle.fill
        ..blendMode = BlendMode.multiply;
      canvas.drawRect(rect, paint);
      break;

    case AnnotationKind.underline:
      final yPdf = ann.bbox.y + math.max(1.0, ann.thickness * 0.6);
      final p1 = transform.pdfToScreen(PdfPoint(ann.bbox.x, yPdf));
      final p2 = transform.pdfToScreen(PdfPoint(ann.bbox.right, yPdf));
      canvas.drawLine(
        p1,
        p2,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = math.max(1.0, ann.thickness * scale),
      );
      break;

    case AnnotationKind.strikeout:
      final yPdf = ann.bbox.y + ann.bbox.h * 0.48;
      final p1 = transform.pdfToScreen(PdfPoint(ann.bbox.x, yPdf));
      final p2 = transform.pdfToScreen(PdfPoint(ann.bbox.right, yPdf));
      canvas.drawLine(
        p1,
        p2,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = math.max(1.0, ann.thickness * scale),
      );
      break;

    case AnnotationKind.squiggly:
      final yBase = ann.bbox.y + math.max(1.4, ann.thickness * 0.8);
      final s1 = transform.pdfToScreen(PdfPoint(ann.bbox.x, yBase));
      final s2 = transform.pdfToScreen(PdfPoint(ann.bbox.right, yBase));
      final dx = s2.dx - s1.dx;
      final dy = s2.dy - s1.dy;
      final totalLen = math.sqrt(dx * dx + dy * dy);
      if (totalLen >= 2.0) {
        final ux = dx / totalLen;
        final uy = dy / totalLen;
        final nx = -uy;
        final ny = ux;
        final amp = math.max(1.4, 1.8 * scale);
        final step = math.max(3.5, 4.5 * scale);
        final steps = math.max(2, (totalLen / step).round());
        final path = Path()..moveTo(s1.dx, s1.dy);
        for (var i = 1; i <= steps; i++) {
          final frac = i / steps;
          final sign = i.isOdd ? 1.0 : -1.0;
          final px = s1.dx + dx * frac + nx * amp * sign;
          final py = s1.dy + dy * frac + ny * amp * sign;
          path.lineTo(px, py);
        }
        canvas.drawPath(
          path,
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round
            ..strokeWidth = math.max(1.0, ann.thickness * scale),
        );
      }
      break;

    case AnnotationKind.rect:
      final rotDeg = ((transform.viewRotationDeg - ann.rotate) % 360 + 360) % 360;
      canvas.save();
      if (rotDeg != 0) {
        canvas.translate(rect.center.dx, rect.center.dy);
        canvas.rotate(rotDeg * math.pi / 180.0);
        canvas.translate(-rect.center.dx, -rect.center.dy);
      }
      if (ann.fillColor != null && ann.fillColor!.isNotEmpty) {
        canvas.drawRect(
          rect,
          Paint()
            ..color = hexToColor(ann.fillColor!, opacity: ann.opacity * 0.35)
            ..style = PaintingStyle.fill,
        );
      }
      final paint = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = ann.thickness * scale;
      canvas.drawRect(rect, paint);
      canvas.restore();
      break;

    case AnnotationKind.ellipse:
      final paint = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = ann.thickness * scale;
      canvas.drawOval(rect, paint);
      break;

    case AnnotationKind.ink:
      if (ann.points.length >= 2) {
        final path = Path();
        final p0 = transform.pdfToScreen(ann.points.first);
        path.moveTo(p0.dx, p0.dy);
        for (var i = 1; i < ann.points.length; i++) {
          final pi = transform.pdfToScreen(ann.points[i]);
          path.lineTo(pi.dx, pi.dy);
        }
        final paint = Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = ann.thickness * scale
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round;
        canvas.drawPath(path, paint);
      }
      break;

    case AnnotationKind.arrow:
      final fromPt = ann.from ?? PdfPoint(ann.bbox.x, ann.bbox.y);
      final toPt = ann.to ?? PdfPoint(ann.bbox.right, ann.bbox.top);
      final from = transform.pdfToScreen(fromPt);
      final to = transform.pdfToScreen(toPt);
      final paint = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = ann.thickness * scale
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(from, to, paint);

      final dx = to.dx - from.dx;
      final dy = to.dy - from.dy;
      final len = math.max(hypot(dx, dy), 1.0);
      final wing = math.max(6.0, len * 0.14);
      final angle = math.atan2(dy, dx);
      const spread = 0.45;
      final headPath = Path()
        ..moveTo(to.dx, to.dy)
        ..lineTo(
          to.dx - wing * math.cos(angle - spread),
          to.dy - wing * math.sin(angle - spread),
        )
        ..lineTo(
          to.dx - wing * math.cos(angle + spread),
          to.dy - wing * math.sin(angle + spread),
        )
        ..close();
      canvas.drawPath(
        headPath,
        Paint()
          ..color = color
          ..style = PaintingStyle.fill,
      );
      break;

    case AnnotationKind.measure:
      final fromPt = ann.from ?? PdfPoint(ann.bbox.x, ann.bbox.y);
      final toPt = ann.to ?? PdfPoint(ann.bbox.right, ann.bbox.top);
      final from = transform.pdfToScreen(fromPt);
      final to = transform.pdfToScreen(toPt);
      final paint = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = ann.thickness * scale
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(from, to, paint);
      final dx = to.dx - from.dx;
      final dy = to.dy - from.dy;
      final lineLen = math.sqrt(dx * dx + dy * dy);
      if (lineLen > 1) {
        final nx = -dy / lineLen * 4.5 * scale;
        final ny = dx / lineLen * 4.5 * scale;
        canvas.drawLine(
          Offset(from.dx - nx, from.dy - ny),
          Offset(from.dx + nx, from.dy + ny),
          paint,
        );
        canvas.drawLine(
          Offset(to.dx - nx, to.dy - ny),
          Offset(to.dx + nx, to.dy + ny),
          paint,
        );
      }

      final distPt = hypot(toPt.x - fromPt.x, toPt.y - fromPt.y);
      final label = formatMeasurementDistance(
        distPt,
        unit: ann.unit,
        scaleRatio: ann.measureScaleRatio,
      );
      final tp = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(
            color: color,
            fontSize: math.max(9.0, 11.0 * scale),
            fontWeight: FontWeight.w600,
            backgroundColor: Colors.white.withValues(alpha: 0.78),
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final mid = Offset((from.dx + to.dx) / 2, (from.dy + to.dy) / 2);
      var angle = math.atan2(dy, dx);
      if (angle > math.pi / 2 || angle < -math.pi / 2) {
        angle += math.pi;
      }
      canvas.save();
      canvas.translate(mid.dx, mid.dy);
      canvas.rotate(angle);
      tp.paint(canvas, Offset(-tp.width / 2, -tp.height - 4));
      canvas.restore();
      break;

    case AnnotationKind.text:
      final frame = textBlockFrame(ann.bbox, ann.rotate);
      final fontFamily =
          (ann.fontFamily != null && ann.fontFamily!.isNotEmpty)
              ? ann.fontFamily
              : null;
      final screenAngleDeg =
          ((transform.viewRotationDeg - ann.rotate) % 360 + 360) % 360;
      final rad = screenAngleDeg * math.pi / 180.0;

      if ((ann.fillColor != null && ann.fillColor!.isNotEmpty) ||
          (ann.borderColor != null && ann.borderWidth > 0)) {
        final topLeftPos = transform.pdfToScreen(frame.origin);
        final boxRect = Rect.fromLTWH(
          topLeftPos.dx,
          topLeftPos.dy,
          frame.run * scale,
          frame.stack * scale,
        );
        canvas.save();
        canvas.translate(topLeftPos.dx, topLeftPos.dy);
        if (screenAngleDeg != 0) canvas.rotate(rad);
        canvas.translate(-topLeftPos.dx, -topLeftPos.dy);
        final rrect = RRect.fromRectAndRadius(
          boxRect,
          Radius.circular(3.0 * scale),
        );
        if (ann.fillColor != null && ann.fillColor!.isNotEmpty) {
          canvas.drawRRect(
            rrect,
            Paint()
              ..color = hexToColor(ann.fillColor!, opacity: ann.opacity)
              ..style = PaintingStyle.fill,
          );
        }
        if (ann.borderColor != null &&
            ann.borderColor!.isNotEmpty &&
            ann.borderWidth > 0) {
          canvas.drawRRect(
            rrect,
            Paint()
              ..color = hexToColor(ann.borderColor!, opacity: ann.opacity)
              ..style = PaintingStyle.stroke
              ..strokeWidth = ann.borderWidth * scale,
          );
        }
        canvas.restore();
      }

      if (ann.text.isNotEmpty) {
        final fontWeight = ann.bold ? FontWeight.w700 : FontWeight.w400;
        final fontStyle = ann.italic ? FontStyle.italic : FontStyle.normal;
        double measure(String s) {
          if (s.isEmpty) return 0;
          final tp = TextPainter(
            text: TextSpan(
              text: s,
              style: TextStyle(
                fontSize: ann.fontSize,
                fontFamily: fontFamily,
                fontWeight: fontWeight,
                fontStyle: fontStyle,
              ),
            ),
            textDirection: TextDirection.ltr,
          )..layout();
          return tp.width;
        }

        final usableRun = math.max(frame.run - 4.0, 8.0);
        final lines = wrapText(ann.text, usableRun, measure);
        final lineHeight = ann.fontSize * 1.2;

        for (var i = 0; i < lines.length; i++) {
          final line = lines[i];
          if (line.isEmpty) continue;
          final lineWidthPt = measure(line);
          final alignShiftPt = switch (ann.textAlign) {
            'center' => math.max(0.0, (frame.run - lineWidthPt) / 2.0),
            'right' => math.max(0.0, frame.run - lineWidthPt - 2.0),
            _ => 2.0,
          };
          final topLeftPdf = textLocalToPdf(
            ann.bbox,
            ann.rotate,
            alignShiftPt,
            i * lineHeight,
          );
          final pos = transform.pdfToScreen(topLeftPdf);
          final tp = TextPainter(
            text: TextSpan(
              text: line,
              style: TextStyle(
                color: color,
                fontSize: ann.fontSize * scale,
                fontFamily: fontFamily,
                fontWeight: fontWeight,
                fontStyle: fontStyle,
                height: 1.2,
              ),
            ),
            textDirection: TextDirection.ltr,
          )..layout();
          canvas.save();
          canvas.translate(pos.dx, pos.dy);
          if (screenAngleDeg != 0) canvas.rotate(rad);
          tp.paint(canvas, Offset.zero);
          canvas.restore();
        }
      }
      break;

    case AnnotationKind.note:
      final noteFill = Paint()
        ..color = color
        ..style = PaintingStyle.fill;
      final noteBorder = Paint()
        ..color = const Color(0xFF8A6D1B).withValues(alpha: ann.opacity)
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1.0, 1.2 * scale);
      final rrect = RRect.fromRectAndRadius(
        rect,
        Radius.circular(3.0 * scale),
      );
      canvas.drawRRect(rrect, noteFill);
      canvas.drawRRect(rrect, noteBorder);
      // 小横线图标细节
      if (rect.width > 12 && rect.height > 12) {
        final linePaint = Paint()
          ..color = const Color(0xFF5C460E).withValues(alpha: ann.opacity)
          ..strokeWidth = math.max(1.0, 1.1 * scale);
        for (var k = 0; k < 3; k++) {
          final ly = rect.top + rect.height * (0.3 + k * 0.2);
          canvas.drawLine(
            Offset(rect.left + rect.width * 0.2, ly),
            Offset(rect.right - rect.width * 0.2, ly),
            linePaint,
          );
        }
      }
      break;

    case AnnotationKind.stamp:
      final screenAngleDeg =
          ((transform.viewRotationDeg - ann.rotate) % 360 + 360) % 360;
      canvas.save();
      if (screenAngleDeg != 0) {
        canvas.translate(rect.center.dx, rect.center.dy);
        canvas.rotate(screenAngleDeg * math.pi / 180.0);
        canvas.translate(-rect.center.dx, -rect.center.dy);
      }
      final bg = Paint()
        ..color = color.withValues(alpha: 0.08 * ann.opacity)
        ..style = PaintingStyle.fill;
      final border = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0 * scale;
      if (ann.stampShape == 'oval') {
        canvas.drawOval(rect, bg);
        canvas.drawOval(rect, border);
      } else {
        final rrect = RRect.fromRectAndRadius(rect, Radius.circular(4.0 * scale));
        canvas.drawRRect(rrect, bg);
        canvas.drawRRect(rrect, border);
        if (ann.stampShape == 'doubleBox' &&
            rect.width > 16 &&
            rect.height > 16) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              rect.deflate(3.0 * scale),
              Radius.circular(2.5 * scale),
            ),
            Paint()
              ..color = color
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.1 * scale,
          );
        }
      }

      if (ann.label.isNotEmpty) {
        final frame = textBlockFrame(ann.bbox, ann.rotate);
        final fontFamily =
            (ann.fontFamily != null && ann.fontFamily!.isNotEmpty)
                ? ann.fontFamily
                : null;
        double measureStamp(String s, double size) {
          final tp = TextPainter(
            text: TextSpan(
              text: s,
              style: TextStyle(
                fontSize: size,
                fontFamily: fontFamily,
                fontWeight: FontWeight.w700,
              ),
            ),
            textDirection: TextDirection.ltr,
          )..layout();
          return tp.width;
        }

        final fontSizePt = fitStampFontSize(
          ann.label,
          frame.run,
          frame.stack,
          measureStamp,
        );
        final tp = TextPainter(
          text: TextSpan(
            text: ann.label,
            style: TextStyle(
              color: color,
              fontSize: fontSizePt * scale,
              fontFamily: fontFamily,
              fontWeight: FontWeight.w700,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(
          canvas,
          Offset(rect.center.dx - tp.width / 2, rect.center.dy - tp.height / 2),
        );
      }
      canvas.restore();
      break;

    case AnnotationKind.signature:
      final screenAngleDeg =
          ((transform.viewRotationDeg - ann.rotate) % 360 + 360) % 360;
      canvas.save();
      if (screenAngleDeg != 0) {
        canvas.translate(rect.center.dx, rect.center.dy);
        canvas.rotate(screenAngleDeg * math.pi / 180.0);
        canvas.translate(-rect.center.dx, -rect.center.dy);
      }
      final paint = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = ann.thickness * scale
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      for (final stroke in ann.strokeGroups) {
        if (stroke.isEmpty) continue;
        if (stroke.length == 1) {
          final pt = transform.pdfToScreen(stroke.first);
          canvas.drawCircle(
            pt,
            math.max(1.0, ann.thickness * scale * 0.5),
            Paint()..color = color,
          );
          continue;
        }
        final path = Path();
        final p0 = transform.pdfToScreen(stroke.first);
        path.moveTo(p0.dx, p0.dy);
        for (var i = 1; i < stroke.length; i++) {
          final pi = transform.pdfToScreen(stroke[i]);
          path.lineTo(pi.dx, pi.dy);
        }
        canvas.drawPath(path, paint);
      }
      canvas.restore();
      break;

    case AnnotationKind.image:
      final uiImg = loadedImages[ann.imgId];
      final screenAngleDeg =
          ((transform.viewRotationDeg - ann.rotate) % 360 + 360) % 360;
      canvas.save();
      canvas.translate(rect.center.dx, rect.center.dy);
      if (screenAngleDeg != 0) {
        canvas.rotate(screenAngleDeg * math.pi / 180.0);
      }
      final swapped = screenAngleDeg == 90 || screenAngleDeg == 270;
      final drawW = swapped ? rect.height : rect.width;
      final drawH = swapped ? rect.width : rect.height;
      final localRect = Rect.fromCenter(
        center: Offset.zero,
        width: drawW,
        height: drawH,
      );
      if (uiImg != null) {
        final srcRect = Rect.fromLTWH(
          0,
          0,
          uiImg.width.toDouble(),
          uiImg.height.toDouble(),
        );
        final paint = Paint()
          ..color = Colors.white.withValues(alpha: ann.opacity)
          ..filterQuality = FilterQuality.medium;
        canvas.drawImageRect(uiImg, srcRect, localRect, paint);
      } else {
        canvas.drawRect(
          localRect,
          Paint()
            ..color = Colors.grey.withValues(alpha: 0.35)
            ..style = PaintingStyle.fill,
        );
        canvas.drawRect(
          localRect,
          Paint()
            ..color = Colors.grey
            ..style = PaintingStyle.stroke,
        );
      }
      canvas.restore();
      break;

    case AnnotationKind.redact:
      canvas.drawRect(
        rect,
        Paint()
          ..color = color
          ..style = PaintingStyle.fill,
      );
      canvas.drawRect(
        rect,
        Paint()
          ..color = const Color(0xFFE03131)
          ..style = PaintingStyle.stroke
          ..strokeWidth = math.max(1.2, 1.4 * scale),
      );
      if (ann.text.trim().isNotEmpty && rect.width > 18 && rect.height > 10) {
        final tp = TextPainter(
          text: TextSpan(
            text: ann.text.trim(),
            style: TextStyle(
              color: Colors.white,
              fontSize: math.min(
                rect.height * 0.65,
                math.max(8.0, 10.0 * scale),
              ),
              fontWeight: FontWeight.w600,
            ),
          ),
          maxLines: 1,
          ellipsis: '…',
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: math.max(8, rect.width - 4));
        tp.paint(
          canvas,
          Offset(rect.center.dx - tp.width / 2, rect.center.dy - tp.height / 2),
        );
      }
      break;
  }

  canvas.restore();
}

enum ResizeHandle {
  none,
  topLeft,
  topCenter,
  topRight,
  middleLeft,
  middleRight,
  bottomLeft,
  bottomCenter,
  bottomRight,
  endpointFrom,
  endpointTo,
  rotateHandle,
}

bool supportsRotationHandle(AnnotationKind kind) => switch (kind) {
      AnnotationKind.text ||
      AnnotationKind.stamp ||
      AnnotationKind.image ||
      AnnotationKind.signature ||
      AnnotationKind.rect ||
      AnnotationKind.redact =>
        true,
      _ => false,
    };

List<({ResizeHandle handle, Offset center})> handlesForAnnotation(
  PdfAnnotationItem ann,
  PdfScreenTransform transform,
) {
  if (ann.kind == AnnotationKind.arrow || ann.kind == AnnotationKind.measure) {
    final from = transform.pdfToScreen(
      ann.from ?? PdfPoint(ann.bbox.x, ann.bbox.y),
    );
    final to = transform.pdfToScreen(
      ann.to ?? PdfPoint(ann.bbox.right, ann.bbox.top),
    );
    return [
      (handle: ResizeHandle.endpointFrom, center: from),
      (handle: ResizeHandle.endpointTo, center: to),
    ];
  }
  final r = transform.pdfRectToScreen(ann.effectiveBounds);
  return [
    (handle: ResizeHandle.topLeft, center: r.topLeft),
    (handle: ResizeHandle.topCenter, center: r.topCenter),
    (handle: ResizeHandle.topRight, center: r.topRight),
    (handle: ResizeHandle.middleLeft, center: r.centerLeft),
    (handle: ResizeHandle.middleRight, center: r.centerRight),
    (handle: ResizeHandle.bottomLeft, center: r.bottomLeft),
    (handle: ResizeHandle.bottomCenter, center: r.bottomCenter),
    (handle: ResizeHandle.bottomRight, center: r.bottomRight),
    if (supportsRotationHandle(ann.kind))
      (
        handle: ResizeHandle.rotateHandle,
        center: Offset(r.topCenter.dx, r.topCenter.dy - 20.0),
      ),
  ];
}

class AnnotationOverlayPainter extends CustomPainter {
  const AnnotationOverlayPainter({
    required this.transform,
    required this.annotations,
    required this.selectedIds,
    required this.loadedImages,
    this.movingIds = const {},
    this.moveOffsetScreen = Offset.zero,
    this.draftAnnotation,
    this.editingAnnotationId,
    this.marqueeRectScreen,
    this.searchHighlights = const [],
    this.activeSearchIndex = -1,
  });

  final PdfScreenTransform transform;
  final List<PdfAnnotationItem> annotations;
  final Set<String> selectedIds;
  final Map<String, ui.Image> loadedImages;
  final Set<String> movingIds;
  final Offset moveOffsetScreen;
  final PdfAnnotationItem? draftAnnotation;
  final String? editingAnnotationId;
  final Rect? marqueeRectScreen;
  final List<({Rect rect, bool isCurrent})> searchHighlights;
  final int activeSearchIndex;

  @override
  void paint(Canvas canvas, Size size) {
    // 1. 搜索命中高亮
    for (final hit in searchHighlights) {
      final paint = Paint()
        ..color = hit.isCurrent
            ? const Color(0x88FF7A00)
            : const Color(0x66FFE033)
        ..style = PaintingStyle.fill;
      canvas.drawRect(hit.rect, paint);
    }

    // 2. 已提交批注
    for (final ann in annotations) {
      if (ann.id == editingAnnotationId) continue;
      final offset =
          movingIds.contains(ann.id) ? moveOffsetScreen : Offset.zero;
      paintAnnotationOnCanvas(
        canvas: canvas,
        transform: transform,
        ann: ann,
        loadedImages: loadedImages,
        dragOffsetScreen: offset,
      );
    }

    // 3. 正在绘制中的草稿批注
    if (draftAnnotation != null) {
      paintAnnotationOnCanvas(
        canvas: canvas,
        transform: transform,
        ann: draftAnnotation!,
        loadedImages: loadedImages,
      );
    }

    // 4. 选中框与控制手柄
    for (final ann in annotations) {
      if (!selectedIds.contains(ann.id)) continue;
      final offset =
          movingIds.contains(ann.id) ? moveOffsetScreen : Offset.zero;
      canvas.save();
      if (offset != Offset.zero) canvas.translate(offset.dx, offset.dy);

      final bounds = transform.pdfRectToScreen(ann.effectiveBounds);
      final selPaint = Paint()
        ..color = ann.locked ? const Color(0xFF94A3B8) : const Color(0xFF2563EB)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4;
      canvas.drawRect(bounds.inflate(2), selPaint);

      if (selectedIds.length == 1 && !ann.locked) {
        final handles = handlesForAnnotation(ann, transform);
        for (final h in handles) {
          if (h.handle == ResizeHandle.rotateHandle) {
            final topCenter = Offset(bounds.center.dx, bounds.top - 2);
            canvas.drawLine(
              topCenter,
              h.center,
              Paint()
                ..color = const Color(0xFF2563EB)
                ..strokeWidth = 1.2,
            );
            canvas.drawCircle(
              h.center,
              5.5,
              Paint()..color = Colors.white,
            );
            canvas.drawCircle(
              h.center,
              5.5,
              Paint()
                ..color = const Color(0xFF10B981)
                ..style = PaintingStyle.stroke
                ..strokeWidth = 1.8,
            );
            continue;
          }
          final isEndpoint = h.handle == ResizeHandle.endpointFrom ||
              h.handle == ResizeHandle.endpointTo;
          if (isEndpoint) {
            canvas.drawCircle(
              h.center,
              5.0,
              Paint()..color = Colors.white,
            );
            canvas.drawCircle(
              h.center,
              5.0,
              Paint()
                ..color = const Color(0xFF2563EB)
                ..style = PaintingStyle.stroke
                ..strokeWidth = 1.8,
            );
          } else {
            final hr = Rect.fromCenter(center: h.center, width: 8, height: 8);
            canvas.drawRect(hr, Paint()..color = Colors.white);
            canvas.drawRect(
              hr,
              Paint()
                ..color = const Color(0xFF2563EB)
                ..style = PaintingStyle.stroke
                ..strokeWidth = 1.5,
            );
          }
        }
      }
      canvas.restore();
    }

    // 5. 框选矩形 (Alt + Drag)
    if (marqueeRectScreen != null && !marqueeRectScreen!.isEmpty) {
      canvas.drawRect(
        marqueeRectScreen!,
        Paint()
          ..color = const Color(0xFF2563EB).withValues(alpha: 0.12)
          ..style = PaintingStyle.fill,
      );
      canvas.drawRect(
        marqueeRectScreen!,
        Paint()
          ..color = const Color(0xFF2563EB)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4,
      );
    }
  }

  @override
  bool shouldRepaint(covariant AnnotationOverlayPainter oldDelegate) {
    return true;
  }
}
