import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// 极简科技风格（Glass Folios P + Coral Dot）品牌色板。
class AppLogoPalette {
  AppLogoPalette._();

  static const Color porcelainBg = Color(0xFFF5F7FC);
  static const Color obsidianBg = Color(0xFF0D111D);

  static const Color violetStart = Color(0xFF8B5CF6);
  static const Color indigoEnd = Color(0xFF4F46E5);

  static const Color cyanStart = Color(0xE622D3EE);
  static const Color cobaltEnd = Color(0xF22563EB);

  static const Color coralStart = Color(0xFFFF7A45);
  static const Color coralEnd = Color(0xFFF43F5E);

  static const Color markWhite = Color(0xFFFFFFFF);
}

/// PDF 编辑器极简科技彩色品牌徽标（`256x256` 基准坐标系纯矢量 `CustomPaint`）。
class AppBrandLogo extends StatelessWidget {
  const AppBrandLogo({
    super.key,
    this.size = 48,
    this.borderRadius,
    this.foregroundScale = 1.0,
    this.drawBackground = false,
    this.backgroundColor,
    this.monochromeColor,
  });

  final double size;
  final BorderRadius? borderRadius;
  final double foregroundScale;
  final bool drawBackground;
  final Color? backgroundColor;
  final Color? monochromeColor;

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
            backgroundColor: backgroundColor,
            monochromeColor: monochromeColor,
          ),
        ),
      ),
    );
  }
}

/// 绘制「双层半透玻璃页 + 倾斜几何 P + 珊瑚点缀」品牌图形，支持彩色与单色镂空变体。
class AppLogoPainter extends CustomPainter {
  const AppLogoPainter({
    this.foregroundScale = 1.0,
    this.drawBackground = false,
    this.backgroundColor,
    this.monochromeColor,
  });

  final double foregroundScale;
  final bool drawBackground;
  final Color? backgroundColor;
  final Color? monochromeColor;

  static const double _degToRad = math.pi / 180.0;
  static const Offset _dotCenter = Offset(174, 176);
  static const double _dotRadius = 11.0;

  @override
  void paint(Canvas canvas, Size size) {
    final side = math.min(size.width, size.height);
    if (side <= 0) return;
    final dx = (size.width - side) / 2;
    final dy = (size.height - side) / 2;

    canvas.save();
    canvas.translate(dx, dy);
    canvas.scale(side / 256.0, side / 256.0);

    if (drawBackground) {
      canvas.drawRect(
        const Rect.fromLTWH(0, 0, 256, 256),
        Paint()..color = backgroundColor ?? AppLogoPalette.porcelainBg,
      );
    }

    canvas.save();
    if ((foregroundScale - 1.0).abs() > 1e-4) {
      canvas.translate(128.0, 128.0);
      canvas.scale(foregroundScale, foregroundScale);
      canvas.translate(-128.0, -128.0);
    }
    canvas.translate(-2.0, 0.0);

    if (monochromeColor != null) {
      _paintMonochrome(canvas, monochromeColor!);
    } else {
      _paintColor(canvas);
    }

    canvas.restore();
    canvas.restore();
  }

  static Path _buildLetterPPath() {
    return Path()
      ..fillType = PathFillType.evenOdd
      ..moveTo(124, 102)
      ..arcToPoint(
        const Offset(133, 93),
        radius: const Radius.circular(9),
      )
      ..lineTo(160, 93)
      ..arcToPoint(
        const Offset(160, 147),
        radius: const Radius.circular(27),
      )
      ..lineTo(142, 147)
      ..lineTo(142, 179)
      ..arcToPoint(
        const Offset(124, 179),
        radius: const Radius.circular(9),
      )
      ..close()
      ..moveTo(142, 110)
      ..lineTo(142, 130)
      ..lineTo(158, 130)
      ..arcToPoint(
        const Offset(158, 110),
        radius: const Radius.circular(10),
        clockwise: false,
      )
      ..close();
  }

  void _paintColor(Canvas canvas) {
    // 1. 底层左倾 (-10°) 紫靛渐变玻璃卡片
    canvas.save();
    canvas.translate(106.0, 115.0);
    canvas.rotate(-10.0 * _degToRad);
    canvas.translate(-106.0, -115.0);

    final backRect = RRect.fromRectAndRadius(
      const Rect.fromLTWH(44, 34, 124, 162),
      const Radius.circular(28),
    );
    final backPaint = Paint()
      ..shader = ui.Gradient.linear(
        const Offset(38, 30),
        const Offset(174, 206),
        const [
          AppLogoPalette.violetStart,
          AppLogoPalette.indigoEnd,
        ],
      );
    canvas.drawRRect(backRect, backPaint);
    canvas.restore();

    // 2. 前层右倾 (+8°) 半透冰青钴蓝玻璃卡片 + 纯白几何 P + 珊瑚橙点缀
    canvas.save();
    canvas.translate(156.0, 143.0);
    canvas.rotate(8.0 * _degToRad);
    canvas.translate(-156.0, -143.0);

    final frontRect = RRect.fromRectAndRadius(
      const Rect.fromLTWH(94, 62, 124, 162),
      const Radius.circular(28),
    );
    final frontPaint = Paint()
      ..shader = ui.Gradient.linear(
        const Offset(94, 62),
        const Offset(222, 224),
        const [
          AppLogoPalette.cyanStart,
          AppLogoPalette.cobaltEnd,
        ],
      );
    canvas.drawRRect(frontRect, frontPaint);
    canvas.drawPath(_buildLetterPPath(), Paint()..color = AppLogoPalette.markWhite);

    final dotPaint = Paint()
      ..shader = ui.Gradient.linear(
        const Offset(163, 165),
        const Offset(185, 187),
        const [
          AppLogoPalette.coralStart,
          AppLogoPalette.coralEnd,
        ],
      );
    canvas.drawCircle(_dotCenter, _dotRadius, dotPaint);

    canvas.restore();
  }

  void _paintMonochrome(Canvas canvas, Color color) {
    final fillPaint = Paint()..color = color;

    // 底层单色切槽轮廓
    final backNotched = Path()
      ..moveTo(38, 70)
      ..arcToPoint(const Offset(60, 40), radius: const Radius.circular(26))
      ..lineTo(138, 28)
      ..arcToPoint(const Offset(168, 50), radius: const Radius.circular(26))
      ..lineTo(170, 64)
      ..lineTo(116, 74)
      ..arcToPoint(
        const Offset(85, 117),
        radius: const Radius.circular(38),
        clockwise: false,
      )
      ..lineTo(100, 198)
      ..lineTo(86, 200)
      ..arcToPoint(const Offset(56, 178), radius: const Radius.circular(26))
      ..close();
    canvas.drawPath(backNotched, fillPaint);

    // 前层单色卡片（以 evenodd 真实挖空几何 P 与焦点圆点）
    canvas.save();
    canvas.translate(156.0, 143.0);
    canvas.rotate(8.0 * _degToRad);
    canvas.translate(-156.0, -143.0);

    final frontShell = Path()
      ..fillType = PathFillType.evenOdd
      ..addRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(94, 62, 124, 162),
          const Radius.circular(28),
        ),
      )
      ..addPath(_buildLetterPPath(), Offset.zero)
      ..addOval(Rect.fromCircle(center: _dotCenter, radius: _dotRadius));
    canvas.drawPath(frontShell, fillPaint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant AppLogoPainter oldDelegate) =>
      oldDelegate.foregroundScale != foregroundScale ||
      oldDelegate.drawBackground != drawBackground ||
      oldDelegate.backgroundColor != backgroundColor ||
      oldDelegate.monochromeColor != monochromeColor;
}
