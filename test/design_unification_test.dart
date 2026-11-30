import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pdf_editor_flutter/ui/theme/app_theme.dart';

/// 与 F:\workspace\timmer-flutter\lib\theme\app_theme.dart 对齐的统一设计语言。
///
/// 这些断言是防漂移护栏：任何组件自行发明主色、圆角或输入框形状时，
/// 都应先修改 AppTheme 中的统一 token，而不是在局部硬编码。
void main() {
  group('统一色板', () {
    test('浅色主题与 timmer 共享同一蓝色语义色', () {
      expect(AppColors.light.accent, const Color(0xFF1D63EB));
      expect(AppColors.light.accentSoft, const Color(0xFFE3EEFF));
      expect(AppColors.light.shellBg, const Color(0xFFF4F8FF));
      expect(AppColors.light.canvasBg, const Color(0xFFE7F0FC));
      expect(AppColors.light.border, const Color(0xFFD2E0F5));
      expect(AppColors.light.mutedText, const Color(0xFF4E6284));
      expect(AppColors.light.subtleFill, const Color(0xFFF6F9FF));
      expect(AppColors.light.hoverFill, const Color(0xFFE7F0FC));
      expect(AppColors.light.hoverBorder, const Color(0xFF9BB2D6));
    });

    test('深色主题与浅色主题保持同一色相家族', () {
      expect(AppColors.dark.accent, const Color(0xFF60A5FA));
      expect(AppColors.dark.accentSoft, const Color(0xFF173A75));
      expect(AppColors.dark.shellBg, const Color(0xFF0A1220));
      expect(AppColors.dark.surfaceBg, const Color(0xFF111C30));
      expect(AppColors.dark.border, const Color(0xFF233657));
    });

    test('浅色主色与文字对比度满足 WCAG AA', () {
      expect(_contrast(AppColors.light.accent, AppColors.light.surfaceBg),
          greaterThanOrEqualTo(4.5));
      expect(_contrast(AppColors.light.mutedText, AppColors.light.surfaceBg),
          greaterThanOrEqualTo(4.5));
      expect(_contrast(const Color(0xFF0F1F3D), AppColors.light.surfaceBg),
          greaterThanOrEqualTo(4.5));
    });

    test('深色主色与文字对比度满足 WCAG AA', () {
      expect(_contrast(AppColors.dark.accent, AppColors.dark.surfaceBg),
          greaterThanOrEqualTo(4.5));
      expect(_contrast(AppColors.dark.mutedText, AppColors.dark.surfaceBg),
          greaterThanOrEqualTo(4.5));
      expect(_contrast(const Color(0xFFF1F5FB), AppColors.dark.surfaceBg),
          greaterThanOrEqualTo(4.5));
    });
  });

  group('统一圆角配方', () {
    test('卡片/面板/控件/输入框使用同一套半径', () {
      expect(AppTheme.cardRadius, 18);
      expect(AppTheme.panelRadius, 14);
      expect(AppTheme.controlRadius, 8);
      expect(AppTheme.inputRadius, 14);
    });

    test('主题卡片与输入框确实引用统一 token', () {
      for (final dark in [false, true]) {
        final theme = AppTheme.build(dark);
        final cardShape = theme.cardTheme.shape! as RoundedRectangleBorder;
        expect(
          cardShape.borderRadius,
          BorderRadius.circular(AppTheme.cardRadius),
          reason: 'Card(dark=$dark) 必须使用 AppTheme.cardRadius',
        );
        final border = theme.inputDecorationTheme.border! as OutlineInputBorder;
        expect(
          border.borderRadius,
          BorderRadius.circular(AppTheme.inputRadius),
          reason: 'InputDecoration(dark=$dark) 必须使用 AppTheme.inputRadius',
        );
        final dialogShape =
            theme.dialogTheme.shape! as RoundedRectangleBorder;
        expect(
          dialogShape.borderRadius,
          BorderRadius.circular(AppTheme.panelRadius),
          reason: 'Dialog(dark=$dark) 必须使用 AppTheme.panelRadius',
        );
        final menuShape = theme.menuTheme.style?.shape?.resolve({})
            as RoundedRectangleBorder?;
        expect(
          menuShape?.borderRadius,
          BorderRadius.circular(AppTheme.panelRadius),
          reason: 'Menu(dark=$dark) 必须使用 AppTheme.panelRadius',
        );
      }

      final compact = AppTheme.compactInputDecoration(AppColors.light);
      expect(compact.errorBorder, isA<OutlineInputBorder>());
      expect(compact.focusedErrorBorder, isA<OutlineInputBorder>());
    });
  });

  group('主题结构完整性', () {
    test('卡片、外观栏、提示条与输入框均已统一接管', () {
      for (final dark in [false, true]) {
        final theme = AppTheme.build(dark);
        expect(theme.cardTheme.color, isNotNull);
        expect(theme.cardTheme.shape, isNotNull);
        expect(theme.appBarTheme.elevation, 0);
        expect(theme.snackBarTheme.behavior, SnackBarBehavior.floating);
        expect(theme.inputDecorationTheme.filled, isTrue);
        expect(theme.colorScheme.primary,
            dark ? AppColors.dark.accent : AppColors.light.accent);
        expect(theme.textTheme.bodyMedium?.fontSize, AppTypography.body);
        expect(theme.textTheme.titleLarge?.fontSize, AppTypography.title);
      }
    });
  });
}

double _contrast(Color a, Color b) {
  final la = _luminance(a);
  final lb = _luminance(b);
  final hi = math.max(la, lb);
  final lo = math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}

double _luminance(Color color) {
  double channel(double c) {
    return c <= 0.04045
        ? c / 12.92
        : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
  }

  return 0.2126 * channel(color.r) +
      0.7152 * channel(color.g) +
      0.0722 * channel(color.b);
}
