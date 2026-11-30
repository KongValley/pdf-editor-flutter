import 'dart:math' as math;

import 'ofd_models.dart';

class OfdPoint {
  const OfdPoint(this.x, this.y);
  final double x;
  final double y;
}

sealed class OfdPathOp {
  const OfdPathOp();
}

class OfdMoveTo extends OfdPathOp {
  const OfdMoveTo(this.point);
  final OfdPoint point;
}

class OfdLineTo extends OfdPathOp {
  const OfdLineTo(this.point);
  final OfdPoint point;
}

class OfdCubicTo extends OfdPathOp {
  const OfdCubicTo(this.control1, this.control2, this.end);
  final OfdPoint control1;
  final OfdPoint control2;
  final OfdPoint end;
}

class OfdClosePath extends OfdPathOp {
  const OfdClosePath();
}

class OfdGeometry {
  OfdGeometry._();

  static const double pointsPerMm = 72 / 25.4;
  static const int _maxRepeatCount = 10000;

  static double mmToPt(double mm) => mm * pointsPerMm;
  static double ptToMm(double pt) => pt / pointsPerMm;

  static List<double> parseDelta(String? value) {
    if (value == null || value.trim().isEmpty) return const [];
    final tokens = value.trim().split(RegExp(r'[\s,]+'));
    final out = <double>[];
    for (var i = 0; i < tokens.length; i++) {
      final token = tokens[i];
      if (token.toLowerCase() == 'g' && i + 2 < tokens.length) {
        final rawCount = int.tryParse(tokens[++i]) ?? 0;
        final count = rawCount.clamp(0, _maxRepeatCount);
        final step = double.tryParse(tokens[++i]) ?? 0;
        for (var j = 0; j < count; j++) {
          out.add(step);
        }
      } else {
        final number = double.tryParse(token);
        if (number != null) out.add(number);
      }
    }
    return out;
  }

  static OfdMatrix parseCtm(String? value) {
    if (value == null || value.trim().isEmpty) {
      return const OfdMatrix.identity();
    }
    final values = value
        .trim()
        .split(RegExp(r'[\s,]+'))
        .map(double.tryParse)
        .whereType<double>()
        .toList();
    return values.length >= 6
        ? OfdMatrix(
            values[0], values[1], values[2], values[3], values[4], values[5])
        : const OfdMatrix.identity();
  }

  static OfdPoint transformPoint(OfdMatrix matrix, OfdPoint point) => OfdPoint(
        matrix.a * point.x + matrix.c * point.y + matrix.e,
        matrix.b * point.x + matrix.d * point.y + matrix.f,
      );

  static OfdRect transformRect(OfdMatrix matrix, OfdRect rect) {
    final points = [
      transformPoint(matrix, OfdPoint(rect.left, rect.top)),
      transformPoint(matrix, OfdPoint(rect.right, rect.top)),
      transformPoint(matrix, OfdPoint(rect.right, rect.bottom)),
      transformPoint(matrix, OfdPoint(rect.left, rect.bottom)),
    ];
    final xs = points.map((p) => p.x).toList();
    final ys = points.map((p) => p.y).toList();
    final left = xs.reduce(math.min);
    final top = ys.reduce(math.min);
    return OfdRect(
      left,
      top,
      xs.reduce(math.max) - left,
      ys.reduce(math.max) - top,
    );
  }

  static final RegExp _abbreviatedTokenRe = RegExp(
    r'[SMQLBACsmqlbac]|[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?',
  );

  /// Parses GB/T 33190 `AbbreviatedData` into structured path operations
  /// (`S`/`M`/`L`/`Q`/`B`/`A`/`C`), preserving disconnected subpaths cleanly.
  static List<OfdPathOp> parseAbbreviatedOps(String value) {
    final tokens = _abbreviatedTokenRe
        .allMatches(value)
        .map((m) => m.group(0)!)
        .toList();
    final ops = <OfdPathOp>[];
    var index = 0;
    OfdPoint? current;
    OfdPoint? subpathStart;

    bool hasNumbers(int count) => index + count <= tokens.length;
    double number() => double.tryParse(tokens[index++]) ?? 0;
    OfdPoint point() => OfdPoint(number(), number());

    while (index < tokens.length) {
      final command = tokens[index++].toUpperCase();
      switch (command) {
        case 'S':
        case 'M':
          if (!hasNumbers(2)) break;
          final next = point();
          ops.add(OfdMoveTo(next));
          current = next;
          subpathStart = next;
        case 'L':
          if (!hasNumbers(2)) break;
          final next = point();
          if (current == null) {
            ops.add(OfdMoveTo(next));
            subpathStart = next;
          } else {
            ops.add(OfdLineTo(next));
          }
          current = next;
        case 'Q':
          if (!hasNumbers(4)) break;
          final control = point();
          final end = point();
          final start = current ?? end;
          if (current == null) {
            ops.add(OfdMoveTo(start));
            subpathStart = start;
          }
          ops.add(OfdCubicTo(
            OfdPoint(
              start.x + 2 / 3 * (control.x - start.x),
              start.y + 2 / 3 * (control.y - start.y),
            ),
            OfdPoint(
              end.x + 2 / 3 * (control.x - end.x),
              end.y + 2 / 3 * (control.y - end.y),
            ),
            end,
          ));
          current = end;
        case 'B':
          if (!hasNumbers(6)) break;
          final c1 = point();
          final c2 = point();
          final end = point();
          if (current == null) {
            ops.add(OfdMoveTo(end));
            subpathStart = end;
          } else {
            ops.add(OfdCubicTo(c1, c2, end));
          }
          current = end;
        case 'A':
          if (!hasNumbers(7)) break;
          final rx = number();
          final ry = number();
          final rotation = number();
          final largeArc = number() != 0;
          final sweep = number() != 0;
          final end = point();
          final start = current ?? end;
          if (current == null) {
            ops.add(OfdMoveTo(start));
            subpathStart = start;
          }
          ops.addAll(_arcToOps(
            start,
            end,
            rx,
            ry,
            rotation,
            largeArc,
            sweep,
          ));
          current = end;
        case 'C':
          if (subpathStart != null) {
            ops.add(const OfdClosePath());
            current = subpathStart;
          }
        default:
          break;
      }
    }
    return ops;
  }

  static List<OfdPathOp> _arcToOps(
    OfdPoint start,
    OfdPoint end,
    double rx,
    double ry,
    double rotation,
    bool largeArc,
    bool sweep,
  ) {
    rx = rx.abs();
    ry = ry.abs();
    if (rx < 1e-6 || ry < 1e-6 || (start.x == end.x && start.y == end.y)) {
      return [OfdLineTo(end)];
    }
    final phi = rotation * math.pi / 180;
    final cosPhi = math.cos(phi);
    final sinPhi = math.sin(phi);
    final dx = (start.x - end.x) / 2;
    final dy = (start.y - end.y) / 2;
    final x1p = cosPhi * dx + sinPhi * dy;
    final y1p = -sinPhi * dx + cosPhi * dy;
    final lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry);
    if (lambda > 1) {
      final scale = math.sqrt(lambda);
      rx *= scale;
      ry *= scale;
    }
    final denom = rx * rx * y1p * y1p + ry * ry * x1p * x1p;
    if (denom <= 1e-12) {
      return [OfdLineTo(end)];
    }
    final sign = largeArc == sweep ? -1.0 : 1.0;
    final radicand = math.max(
      0.0,
      (rx * rx * ry * ry - denom) / denom,
    );
    final coefficient = sign * math.sqrt(radicand);
    final cxp = coefficient * (rx * y1p / ry);
    final cyp = coefficient * (-ry * x1p / rx);
    final cx = cosPhi * cxp - sinPhi * cyp + (start.x + end.x) / 2;
    final cy = sinPhi * cxp + cosPhi * cyp + (start.y + end.y) / 2;

    double angle(OfdPoint u, OfdPoint v) {
      final dot = u.x * v.x + u.y * v.y;
      final det = u.x * v.y - u.y * v.x;
      return math.atan2(det, dot);
    }

    final ux = (x1p - cxp) / rx;
    final uy = (y1p - cyp) / ry;
    final vx = (-x1p - cxp) / rx;
    final vy = (-y1p - cyp) / ry;
    var theta = angle(const OfdPoint(1, 0), OfdPoint(ux, uy));
    var delta = angle(OfdPoint(ux, uy), OfdPoint(vx, vy));
    if (!sweep && delta > 0) delta -= 2 * math.pi;
    if (sweep && delta < 0) delta += 2 * math.pi;
    final count = math.max(1, (delta.abs() / (math.pi / 2)).ceil());
    final step = delta / count;
    final result = <OfdPathOp>[];
    for (var i = 0; i < count; i++) {
      final nextTheta = theta + step;
      final t = 4 / 3 * math.tan((nextTheta - theta) / 4);
      final cosT = math.cos(theta);
      final sinT = math.sin(theta);
      final cosN = math.cos(nextTheta);
      final sinN = math.sin(nextTheta);
      final p2 = OfdPoint(
        cx + cosPhi * rx * (cosT - t * sinT) - sinPhi * ry * (sinT + t * cosT),
        cy + sinPhi * rx * (cosT - t * sinT) + cosPhi * ry * (sinT + t * cosT),
      );
      final p3 = OfdPoint(
        cx + cosPhi * rx * (cosN + t * sinN) - sinPhi * ry * (sinN - t * cosN),
        cy + sinPhi * rx * (cosN + t * sinN) + cosPhi * ry * (sinN - t * cosN),
      );
      final next = i == count - 1
          ? end
          : OfdPoint(
              cx + cosPhi * rx * cosN - sinPhi * ry * sinN,
              cy + sinPhi * rx * cosN + cosPhi * ry * sinN,
            );
      if (p2.x.isNaN || p2.y.isNaN || p3.x.isNaN || p3.y.isNaN) {
        result.add(OfdLineTo(next));
      } else {
        result.add(OfdCubicTo(p2, p3, next));
      }
      theta = nextTheta;
    }
    return result;
  }
}
