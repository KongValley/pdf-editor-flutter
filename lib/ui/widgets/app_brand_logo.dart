import 'dart:math' as math;

import 'package:flutter/material.dart';

/// 海报风格 PDF / OFD 编辑器品牌色板与矢量徽标组件。
class AppPosterLogoPalette {
  AppPosterLogoPalette._();

  static const Color navy = Color(0xFF091B3E);
  static const Color shadow = Color(0xFF051129);
  static const Color cobalt = Color(0xFF146AE9);
  static const Color paper = Color(0xFFF6F8FC);
  static const Color vermilion = Color(0xFFE0143D);
  static const Color amber = Color(0xFFF59E0B);
}

/// 海报风格 PDF 编辑器应用图标与 UI 品牌徽标（纯矢量 `CustomPaint` 实现）。
class AppBrandLogo extends StatelessWidget {
  const AppBrandLogo({
    super.key,
    this.size = 48,
    this.borderRadius,
    this.foregroundScale = 1.0,
    this.drawBackground = true,
  });

  final double size;
  final BorderRadius? borderRadius;
  final double foregroundScale;
  final bool drawBackground;

  @override
  Widget build(BuildContext context) {
    final radius = borderRadius ?? BorderRadius.circular(size * 0.22);
    return SizedBox(
      width: size,
      height: size,
      child: ClipRRect(
        borderRadius: radius,
        child: CustomPaint(
          painter: AppLogoPainter(
            foregroundScale: foregroundScale,
            drawBackground: drawBackground,
          ),
        ),
      ),
    );
  }
}

/// 基于海报原稿提炼的 100x100 基准坐标系纯矢量绘制器。
class AppLogoPainter extends CustomPainter {
  const AppLogoPainter({
    this.foregroundScale = 1.0,
    this.drawBackground = true,
  });

  final double foregroundScale;
  final bool drawBackground;

  @override
  void paint(Canvas canvas, Size size) {
    final side = math.min(size.width, size.height);
    if (side <= 0) return;
    final dx = (size.width - side) / 2;
    final dy = (size.height - side) / 2;

    canvas.save();
    canvas.translate(dx, dy);
    canvas.scale(side / 100.0, side / 100.0);

    if (drawBackground) {
      _paintPosterBackdrop(canvas);
    }

    canvas.save();
    if ((foregroundScale - 1.0).abs() > 1e-4) {
      canvas.translate(50.0, 50.0);
      canvas.scale(foregroundScale, foregroundScale);
      canvas.translate(-50.0, -50.0);
    }
    _paintPosterForeground(canvas);
    canvas.restore();

    canvas.restore();
  }

  void _paintPosterBackdrop(Canvas canvas) {
    final topLeftNavy = Path()
      ..moveTo(0, 0)
      ..lineTo(100, 0)
      ..lineTo(0, 100)
      ..close();
    canvas.drawPath(topLeftNavy, Paint()..color = AppPosterLogoPalette.navy);

    final bottomRightCobalt = Path()
      ..moveTo(100, 0)
      ..lineTo(100, 100)
      ..lineTo(0, 100)
      ..close();
    canvas.drawPath(
      bottomRightCobalt,
      Paint()..color = AppPosterLogoPalette.cobalt,
    );
  }

  void _paintPosterForeground(Canvas canvas) {
    // 1. 文档主体轮廓与硬边偏移海报投影
    Path buildSheetPath(double ox, double oy) => Path()
      ..moveTo(20.0 + ox, 12.5 + oy)
      ..lineTo(60.0 + ox, 12.5 + oy)
      ..lineTo(77.5 + ox, 30.0 + oy)
      ..lineTo(77.5 + ox, 87.5 + oy)
      ..lineTo(20.0 + ox, 87.5 + oy)
      ..close();

    canvas.drawPath(
      buildSheetPath(4.2, 5.0),
      Paint()..color = AppPosterLogoPalette.shadow,
    );
    canvas.drawPath(
      buildSheetPath(0.0, 0.0),
      Paint()..color = AppPosterLogoPalette.paper,
    );

    // 2. 右上角朱红几何折角
    final redFold = Path()
      ..moveTo(60.0, 12.5)
      ..lineTo(77.5, 30.0)
      ..lineTo(60.0, 30.0)
      ..close();
    canvas.drawPath(redFold, Paint()..color = AppPosterLogoPalette.vermilion);

    // 3. 左下海报横栏与三层同心方印（呼应排版线与 PDF/OFD 签章）
    canvas.drawRect(
      const Rect.fromLTWH(26.0, 58.6, 17.5, 2.8),
      Paint()..color = AppPosterLogoPalette.navy,
    );

    const cx = 34.75;
    const cy = 72.75;
    final sealPaint = Paint()
      ..color = AppPosterLogoPalette.vermilion
      ..style = PaintingStyle.stroke;

    sealPaint.strokeWidth = 2.0;
    canvas.drawRect(
      Rect.fromCenter(center: const Offset(cx, cy), width: 15.5, height: 15.5),
      sealPaint,
    );
    sealPaint.strokeWidth = 1.9;
    canvas.drawRect(
      Rect.fromCenter(center: const Offset(cx, cy), width: 8.6, height: 8.6),
      sealPaint,
    );
    canvas.drawRect(
      Rect.fromCenter(center: const Offset(cx, cy), width: 3.1, height: 3.1),
      Paint()..color = AppPosterLogoPalette.vermilion,
    );

    // 4. 45° 斜切琥珀金钢笔尖（负空间切出笔孔与笔缝）
    canvas.save();
    canvas.translate(49.2, 81.8);
    canvas.rotate(-math.pi / 4);

    final nibOuter = Path()
      ..moveTo(0.0, 0.0)
      ..lineTo(11.5, -8.4)
      ..lineTo(19.0, -5.8)
      ..lineTo(19.0, 5.8)
      ..lineTo(11.5, 8.4)
      ..close();
    final nibCutout = Path()
      ..addOval(Rect.fromCircle(center: const Offset(9.8, 0.0), radius: 2.1))
      ..addRect(const Rect.fromLTRB(-0.4, -0.78, 9.8, 0.78));
    final nibFinal =
        Path.combine(PathOperation.difference, nibOuter, nibCutout);

    final amberPaint = Paint()..color = AppPosterLogoPalette.amber;
    canvas.drawPath(nibFinal, amberPaint);
    canvas.drawRect(const Rect.fromLTRB(21.4, -4.4, 60.5, 4.4), amberPaint);

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant AppLogoPainter oldDelegate) =>
      oldDelegate.foregroundScale != foregroundScale ||
      oldDelegate.drawBackground != drawBackground;
}
