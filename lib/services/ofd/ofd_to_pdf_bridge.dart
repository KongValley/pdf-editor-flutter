import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:vector_math/vector_math_64.dart';

import 'ofd_archive_parser.dart';
import 'ofd_font_resolver.dart';
import 'ofd_geometry.dart';
import 'ofd_models.dart';

const String _defaultFontKey = '__ofd_default_cjk__';

class OfdToPdfBridge {
  const OfdToPdfBridge();

  Future<OfdBridgeResult> convertFile(
    String ofdPath, {
    String? targetPath,
  }) async {
    final sourceBytes = await File(ofdPath).readAsBytes();
    return convertBytes(
      sourceBytes,
      targetPath: targetPath,
      sourcePath: ofdPath,
    );
  }

  Future<OfdBridgeResult> convertBytes(
    Uint8List bytes, {
    String? targetPath,
    String? sourcePath,
  }) async {
    final document = const OfdArchiveParser().parseBytes(
      bytes,
      sourcePath: sourcePath,
    );
    final fontBytes = await _resolveDocumentFonts(document);
    final outputPath =
        targetPath ??
        '${Directory.systemTemp.path}${Platform.pathSeparator}'
            'ofd_bridge_${DateTime.now().microsecondsSinceEpoch}.pdf';
    return Isolate.run(
      () => _renderInIsolate(
        _RenderInput(
          document: document,
          fontBytes: fontBytes,
          outputPath: outputPath,
        ),
      ),
    );
  }

  Future<Map<String, Uint8List>> _resolveDocumentFonts(
    OfdDocument document,
  ) async {
    const resolver = OfdFontResolver();
    final out = <String, Uint8List>{};

    Future<void> collect(OfdDocument doc, String prefix) async {
      for (final font in doc.fonts.values) {
        final key = '$prefix${font.id}';
        if (out.containsKey(key)) continue;
        try {
          final resolved = await resolver.resolve(font);
          if (resolved != null && resolved.isNotEmpty) {
            out[key] = resolved;
          }
        } catch (_) {}
      }
      for (var i = 0; i < doc.seals.length; i++) {
        final nested = doc.seals[i].nestedOfdDoc;
        if (nested != null) {
          await collect(nested, '${prefix}seal_${i}_');
        }
      }
    }

    await collect(document, '');
    final fallback = await resolver.resolveDefaultCjk();
    if (fallback != null && fallback.isNotEmpty) {
      out[_defaultFontKey] = fallback;
    }
    return out;
  }
}

class _RenderInput {
  const _RenderInput({
    required this.document,
    required this.fontBytes,
    required this.outputPath,
  });

  final OfdDocument document;
  final Map<String, Uint8List> fontBytes;
  final String outputPath;
}

Future<OfdBridgeResult> _renderInIsolate(_RenderInput input) async {
  final pdf = PdfDocument();
  final fonts = <String, PdfTtfFont>{};
  for (final entry in input.fontBytes.entries) {
    try {
      final parsed = PdfTtfFont(pdf, ByteData.sublistView(entry.value));
      if (parsed.font.glyphOffsets.isNotEmpty) {
        fonts[entry.key] = parsed;
      }
    } catch (_) {}
  }
  final warnings = [...input.document.warnings];

  for (
    var pageIndex = 0;
    pageIndex < input.document.pages.length;
    pageIndex++
  ) {
    final page = input.document.pages[pageIndex];
    final pageWidth = OfdGeometry.mmToPt(page.area.width);
    final pageHeight = OfdGeometry.mmToPt(page.area.height);
    final pdfPage = PdfPage(
      pdf,
      pageFormat: PdfPageFormat(pageWidth, pageHeight),
    );
    final graphics = pdfPage.getGraphics();
    final pageTransform = _SpaceTransform(
      originX: -page.area.left * OfdGeometry.pointsPerMm,
      originY: pageHeight + page.area.top * OfdGeometry.pointsPerMm,
      scaleX: OfdGeometry.pointsPerMm,
      scaleY: -OfdGeometry.pointsPerMm,
    );

    void renderTemplateGroup(String zOrder) {
      for (final ref in page.templateRefs) {
        if (ref.zOrder.toLowerCase() != zOrder.toLowerCase()) continue;
        final template = input.document.templates[ref.id];
        if (template == null) continue;
        for (final layer in template.layers) {
          _renderLayerObjects(
            graphics,
            layer.objects,
            pageTransform,
            input.document,
            fonts,
            '',
            warnings,
            pdf,
          );
        }
      }
    }

    // Strict GB/T 33190 layer order:
    // Background Templates -> Background Layers -> Body Templates -> Body Layers
    // -> Foreground Templates -> Foreground Layers -> Annotations -> StampAnnots
    renderTemplateGroup('Background');
    _renderLayersByType(
      graphics,
      page.layers,
      'Background',
      pageTransform,
      input.document,
      fonts,
      '',
      warnings,
      pdf,
    );

    renderTemplateGroup('Body');
    _renderLayersByType(
      graphics,
      page.layers,
      'Body',
      pageTransform,
      input.document,
      fonts,
      '',
      warnings,
      pdf,
    );

    renderTemplateGroup('Foreground');
    _renderLayersByType(
      graphics,
      page.layers,
      'Foreground',
      pageTransform,
      input.document,
      fonts,
      '',
      warnings,
      pdf,
    );

    for (final annotation in page.annotations) {
      _renderObject(
        graphics,
        annotation,
        pageTransform,
        input.document,
        fonts,
        '',
        warnings,
        pdf,
      );
    }

    for (var sIdx = 0; sIdx < input.document.seals.length; sIdx++) {
      final seal = input.document.seals[sIdx];
      for (final stamp in seal.stamps) {
        final matchesPage =
            stamp.pageIndex == pageIndex ||
            (stamp.pageIndex == null &&
                stamp.pageRefId != null &&
                stamp.pageRefId == page.id);
        if (!matchesPage) continue;
        _renderSealStamp(
          graphics,
          seal,
          stamp,
          pageTransform,
          fonts,
          'seal_${sIdx}_',
          warnings,
          pdf,
        );
      }
    }
  }

  final bytes = await pdf.save();
  final out = File(input.outputPath);
  await out.parent.create(recursive: true);
  await out.writeAsBytes(bytes, flush: true);
  return OfdBridgeResult(
    pdfPath: out.path,
    pdfBytes: bytes,
    pageCount: input.document.pageCount,
    seals: input.document.seals,
    outlines: input.document.outlines,
    warnings: warnings,
  );
}

class _SpaceTransform {
  const _SpaceTransform({
    required this.originX,
    required this.originY,
    required this.scaleX,
    required this.scaleY,
    this.localMatrix = const OfdMatrix.identity(),
  });

  final double originX;
  final double originY;
  final double scaleX;
  final double scaleY;
  final OfdMatrix localMatrix;

  OfdPoint point(OfdPoint pt) {
    final mapped = localMatrix.isIdentity
        ? pt
        : OfdGeometry.transformPoint(localMatrix, pt);
    return OfdPoint(originX + mapped.x * scaleX, originY + mapped.y * scaleY);
  }

  _SpaceTransform translateMm(double dx, double dy) {
    if (dx == 0 && dy == 0) return this;
    return withMatrix(OfdMatrix(1, 0, 0, 1, dx, dy));
  }

  _SpaceTransform withMatrix(OfdMatrix matrix) {
    if (matrix.isIdentity) return this;
    return _SpaceTransform(
      originX: originX,
      originY: originY,
      scaleX: scaleX,
      scaleY: scaleY,
      localMatrix: localMatrix * matrix,
    );
  }

  double get avgScalePtPerMm {
    final sx = math.sqrt(
      (localMatrix.a * scaleX) * (localMatrix.a * scaleX) +
          (localMatrix.b * scaleY) * (localMatrix.b * scaleY),
    );
    final sy = math.sqrt(
      (localMatrix.c * scaleX) * (localMatrix.c * scaleX) +
          (localMatrix.d * scaleY) * (localMatrix.d * scaleY),
    );
    return (sx + sy) / 2;
  }

  double get yScalePtPerMm => math.sqrt(
    (localMatrix.c * scaleX) * (localMatrix.c * scaleX) +
        (localMatrix.d * scaleY) * (localMatrix.d * scaleY),
  );

  /// Returns an axis-aligned rectangle in PDF coordinates where `top` is minY
  /// (bottom edge in PDF) and `bottom` is maxY (top edge in PDF).
  ({double left, double pdfBottom, double width, double height, double pdfTop})
  pdfRect(OfdRect rectMm) {
    final pts = [
      point(OfdPoint(rectMm.left, rectMm.top)),
      point(OfdPoint(rectMm.right, rectMm.top)),
      point(OfdPoint(rectMm.right, rectMm.bottom)),
      point(OfdPoint(rectMm.left, rectMm.bottom)),
    ];
    final xs = pts.map((p) => p.x);
    final ys = pts.map((p) => p.y);
    final left = xs.reduce(math.min);
    final right = xs.reduce(math.max);
    final pdfBottom = ys.reduce(math.min);
    final pdfTop = ys.reduce(math.max);
    return (
      left: left,
      pdfBottom: pdfBottom,
      width: (right - left).abs(),
      height: (pdfTop - pdfBottom).abs(),
      pdfTop: pdfTop,
    );
  }
}

void _renderLayersByType(
  PdfGraphics graphics,
  List<OfdLayer> layers,
  String layerType,
  _SpaceTransform transform,
  OfdDocument document,
  Map<String, PdfTtfFont> fonts,
  String fontPrefix,
  List<String> warnings,
  PdfDocument pdf,
) {
  for (final layer in layers) {
    if (layer.type.toLowerCase() != layerType.toLowerCase()) continue;
    _renderLayerObjects(
      graphics,
      layer.objects,
      transform,
      document,
      fonts,
      fontPrefix,
      warnings,
      pdf,
    );
  }
}

void _renderLayerObjects(
  PdfGraphics graphics,
  List<OfdPageObject> objects,
  _SpaceTransform transform,
  OfdDocument document,
  Map<String, PdfTtfFont> fonts,
  String fontPrefix,
  List<String> warnings,
  PdfDocument pdf,
) {
  for (final object in objects) {
    _renderObject(
      graphics,
      object,
      transform,
      document,
      fonts,
      fontPrefix,
      warnings,
      pdf,
    );
  }
}

void _renderObject(
  PdfGraphics graphics,
  OfdPageObject object,
  _SpaceTransform parentTransform,
  OfdDocument document,
  Map<String, PdfTtfFont> fonts,
  String fontPrefix,
  List<String> warnings,
  PdfDocument pdf,
) {
  graphics.saveContext();

  // In GB/T 33190, GraphicUnit objects (Text, Path, Image, Composite) define a
  // local coordinate system originating at (Boundary.left, Boundary.top), then
  // apply their CTM inside that local box. PageBlock groups children in parent
  // space without forcing a Boundary translation.
  final boundaryTransform = object is OfdPageBlock
      ? parentTransform
      : parentTransform.translateMm(object.boundary.left, object.boundary.top);
  final objectTransform = boundaryTransform.withMatrix(object.ctm);

  _applyClips(graphics, object.clips, boundaryTransform);

  final alpha = object.alpha.clamp(0.0, 1.0);
  if (alpha < 1) {
    graphics.setGraphicState(
      PdfGraphicState(fillOpacity: alpha, strokeOpacity: alpha),
    );
  }

  final fill = object.fillColor;
  final stroke = object.strokeColor;
  if (fill != null) {
    graphics.setFillColor(_pdfColor(fill));
  } else if (object is OfdTextObject ||
      (object is OfdPathObject && object.fill)) {
    graphics.setFillColor(PdfColors.black);
  }
  if (stroke != null) {
    graphics.setStrokeColor(_pdfColor(stroke));
  } else if (object is OfdPathObject && object.stroke) {
    graphics.setStrokeColor(PdfColors.black);
  }

  final lineWidthPt = math.max(
    0.1,
    object.lineWidth * objectTransform.avgScalePtPerMm,
  );
  graphics.setLineWidth(lineWidthPt);

  switch (object) {
    case OfdTextObject text:
      _renderText(graphics, text, objectTransform, fonts, fontPrefix, warnings);
    case OfdPathObject path:
      _renderPath(graphics, path, objectTransform);
    case OfdImageObject image:
      _renderImage(graphics, image, boundaryTransform, warnings, pdf);
    case OfdCompositeObject composite:
      for (final child in composite.objects) {
        _renderObject(
          graphics,
          child,
          objectTransform,
          document,
          fonts,
          fontPrefix,
          warnings,
          pdf,
        );
      }
    case OfdPageBlock block:
      for (final child in block.objects) {
        _renderObject(
          graphics,
          child,
          objectTransform,
          document,
          fonts,
          fontPrefix,
          warnings,
          pdf,
        );
      }
  }
  graphics.restoreContext();
}

bool _isPdfFontRuneUsable(PdfTtfFont font, int rune) {
  if (!font.isRuneSupported(rune)) return false;
  final glyphIndex = font.font.charToGlyphIndexMap[rune];
  if (glyphIndex == null) return false;
  return glyphIndex >= 0 && glyphIndex < font.font.glyphOffsets.length;
}

PdfTtfFont? _pickFontForRune(
  int rune,
  PdfTtfFont primary,
  PdfTtfFont? fallback,
  Map<String, PdfTtfFont> allFonts,
) {
  if (_isPdfFontRuneUsable(primary, rune)) return primary;
  if (fallback != null && _isPdfFontRuneUsable(fallback, rune)) {
    return fallback;
  }
  for (final candidate in allFonts.values) {
    if (_isPdfFontRuneUsable(candidate, rune)) return candidate;
  }
  return null;
}

void _renderText(
  PdfGraphics graphics,
  OfdTextObject text,
  _SpaceTransform transform,
  Map<String, PdfTtfFont> fonts,
  String fontPrefix,
  List<String> warnings,
) {
  final glyphTransform = _textGlyphTransform(transform);
  final fallbackFont =
      fonts[_defaultFontKey] ?? (fonts.isEmpty ? null : fonts.values.first);
  final hScale = text.hScale != 1.0 ? text.hScale : null;
  var cursorX = 0.0;
  var cursorY = text.fontSize * 0.85;

  for (final code in text.codes) {
    if (code.text.isEmpty) continue;
    final id = code.fontId ?? text.fontId;
    final primaryFont =
        (id == null ? null : fonts['$fontPrefix$id']) ??
        (id == null ? null : fonts[id]) ??
        fallbackFont;
    if (primaryFont == null) {
      warnings.add('文字对象缺少可嵌入字体：${id ?? ''}');
      continue;
    }

    var localX = code.x ?? cursorX;
    var localY = code.y ?? cursorY;
    final runes = code.text.runes.toList();
    for (var i = 0; i < runes.length; i++) {
      final rune = runes[i];
      final targetFont = _pickFontForRune(rune, primaryFont, fallbackFont, fonts);
      if (targetFont != null) {
        final ch = String.fromCharCode(rune);
        graphics.saveContext();
        graphics.setTransform(glyphTransform);
        graphics.drawString(
          targetFont,
          text.fontSize,
          ch,
          localX,
          -localY,
          scale: hScale,
        );
        graphics.restoreContext();
      } else if (rune > 0x20) {
        final msg = '字体缺少字形 U+${rune.toRadixString(16).toUpperCase().padLeft(4, '0')}';
        if (!warnings.contains(msg)) {
          warnings.add(msg);
        }
      }

      if (i < code.deltaX.length) {
        localX += code.deltaX[i];
      } else {
        // Fallback advance width in mm when DeltaX is omitted or shorter.
        final isAscii = rune < 0x80;
        localX += isAscii ? text.fontSize * 0.52 : text.fontSize;
      }
      if (i < code.deltaY.length) {
        localY += code.deltaY[i];
      }
    }
    cursorX = localX;
    cursorY = localY;
  }
}

Matrix4 _textGlyphTransform(_SpaceTransform transform) {
  final p00 = transform.scaleX * transform.localMatrix.a;
  final p01 = transform.scaleX * transform.localMatrix.c;
  final p10 = transform.scaleY * transform.localMatrix.b;
  final p11 = transform.scaleY * transform.localMatrix.d;
  final tx = transform.originX + transform.scaleX * transform.localMatrix.e;
  final ty = transform.originY + transform.scaleY * transform.localMatrix.f;

  return Matrix4(p00, p10, 0, 0, -p01, -p11, 0, 0, 0, 0, 1, 0, tx, ty, 0, 1);
}

void _renderPath(
  PdfGraphics graphics,
  OfdPathObject path,
  _SpaceTransform transform,
) {
  final ops = OfdGeometry.parseAbbreviatedOps(path.abbreviatedData);
  if (ops.isEmpty) return;

  if (path.dashPattern.isNotEmpty) {
    final scaledDash = [
      for (final d in path.dashPattern)
        math.max(0.5, d * transform.avgScalePtPerMm),
    ];
    graphics.setLineDashPattern(scaledDash);
  }

  for (final op in ops) {
    switch (op) {
      case OfdMoveTo(:final point):
        final pt = transform.point(point);
        graphics.moveTo(pt.x, pt.y);
      case OfdLineTo(:final point):
        final pt = transform.point(point);
        graphics.lineTo(pt.x, pt.y);
      case OfdCubicTo(:final control1, :final control2, :final end):
        final c1 = transform.point(control1);
        final c2 = transform.point(control2);
        final e = transform.point(end);
        graphics.curveTo(c1.x, c1.y, c2.x, c2.y, e.x, e.y);
      case OfdClosePath():
        graphics.closePath();
    }
  }

  final ruleLower = path.rule.toLowerCase().replaceAll('-', '');
  final evenOdd = ruleLower == 'evenodd';
  if (path.fill && path.stroke) {
    graphics.fillAndStrokePath(evenOdd: evenOdd);
  } else if (path.fill) {
    graphics.fillPath(evenOdd: evenOdd);
  } else if (path.stroke) {
    graphics.strokePath();
  }
}

void _applyClips(
  PdfGraphics graphics,
  List<OfdClip> clips,
  _SpaceTransform transform,
) {
  for (final clip in clips) {
    final data = clip.abbreviatedData;
    if (data == null || data.trim().isEmpty) {
      final rect = transform.pdfRect(clip.boundary);
      if (rect.width > 0 && rect.height > 0) {
        graphics.drawRect(rect.left, rect.pdfBottom, rect.width, rect.height);
        graphics.clipPath();
      }
      continue;
    }
    final ops = OfdGeometry.parseAbbreviatedOps(data);
    if (ops.isEmpty) continue;
    final clipTransform = transform.translateMm(
      clip.boundary.left,
      clip.boundary.top,
    );
    for (final op in ops) {
      switch (op) {
        case OfdMoveTo(:final point):
          final pt = clipTransform.point(point);
          graphics.moveTo(pt.x, pt.y);
        case OfdLineTo(:final point):
          final pt = clipTransform.point(point);
          graphics.lineTo(pt.x, pt.y);
        case OfdCubicTo(:final control1, :final control2, :final end):
          final c1 = clipTransform.point(control1);
          final c2 = clipTransform.point(control2);
          final e = clipTransform.point(end);
          graphics.curveTo(c1.x, c1.y, c2.x, c2.y, e.x, e.y);
        case OfdClosePath():
          graphics.closePath();
      }
    }
    graphics.clipPath();
  }
}

void _renderImage(
  PdfGraphics graphics,
  OfdImageObject image,
  _SpaceTransform boundaryTransform,
  List<String> warnings,
  PdfDocument pdf,
) {
  final bytes = image.imageBytes;
  if (bytes == null || bytes.isEmpty) return;
  try {
    final decoded = img.decodeImage(bytes);
    if (decoded == null) return;
    final rgba = decoded.convert(numChannels: 4);
    final pixels = Uint8List(rgba.width * rgba.height * 4);
    var offset = 0;
    for (final pixel in rgba) {
      pixels[offset++] = pixel.r.toInt();
      pixels[offset++] = pixel.g.toInt();
      pixels[offset++] = pixel.b.toInt();
      pixels[offset++] = pixel.a.toInt();
    }
    final pdfImage = PdfImage(
      pdf,
      image: pixels,
      width: rgba.width,
      height: rgba.height,
      alpha: true,
    );
    // GB/T 33190 maps unit image space [0,1]x[0,1] through CTM inside Boundary.
    // When CTM is identity, fill the full Boundary box directly.
    final imgMatrix = image.ctm.isIdentity
        ? OfdMatrix(image.boundary.width, 0, 0, image.boundary.height, 0, 0)
        : image.ctm;
    final imgTransform = boundaryTransform.withMatrix(imgMatrix);
    final bl = imgTransform.point(const OfdPoint(0, 1));
    final br = imgTransform.point(const OfdPoint(1, 1));
    final tl = imgTransform.point(const OfdPoint(0, 0));
    final col0x = br.x - bl.x;
    final col0y = br.y - bl.y;
    final col1x = tl.x - bl.x;
    final col1y = tl.y - bl.y;
    if ((col0x * col1y - col0y * col1x).abs() < 1e-6) return;

    graphics.saveContext();
    graphics.setTransform(
      Matrix4(
        col0x,
        col0y,
        0,
        0,
        col1x,
        col1y,
        0,
        0,
        0,
        0,
        1,
        0,
        bl.x,
        bl.y,
        0,
        1,
      ),
    );
    graphics.drawImage(pdfImage, 0, 0, 1, 1);
    graphics.restoreContext();
  } catch (e) {
    warnings.add('图片对象渲染失败：$e');
  }
}

void _renderSealStamp(
  PdfGraphics graphics,
  OfdSealInfo seal,
  OfdStampAnnot stamp,
  _SpaceTransform pageTransform,
  Map<String, PdfTtfFont> fonts,
  String sealFontPrefix,
  List<String> warnings,
  PdfDocument pdf,
) {
  graphics.saveContext();
  if (stamp.clip != null && stamp.clip!.width > 0 && stamp.clip!.height > 0) {
    final clipInPage = stamp.clip!.translate(
      stamp.boundary.left,
      stamp.boundary.top,
    );
    final clipPdf = pageTransform.pdfRect(clipInPage);
    graphics.drawRect(
      clipPdf.left,
      clipPdf.pdfBottom,
      clipPdf.width,
      clipPdf.height,
    );
    graphics.clipPath();
  }

  if (seal.pictureBytes != null) {
    _renderImage(
      graphics,
      OfdImageObject(
        boundary: stamp.boundary,
        resourceId: seal.sealId,
        imageBytes: seal.pictureBytes,
      ),
      pageTransform.translateMm(stamp.boundary.left, stamp.boundary.top),
      warnings,
      pdf,
    );
  }

  final nested = seal.nestedOfdDoc;
  if (nested != null && nested.pages.isNotEmpty) {
    final nestedPage = nested.pages.first;
    final target = pageTransform.pdfRect(stamp.boundary);
    if (nestedPage.area.width > 0 &&
        nestedPage.area.height > 0 &&
        target.width > 0 &&
        target.height > 0) {
      final sx = target.width / nestedPage.area.width;
      final sy = target.height / nestedPage.area.height;
      final nestedTransform = _SpaceTransform(
        originX: target.left - nestedPage.area.left * sx,
        originY: target.pdfTop + nestedPage.area.top * sy,
        scaleX: sx,
        scaleY: -sy,
      );
      for (final ref in nestedPage.templateRefs) {
        final tpl = nested.templates[ref.id];
        if (tpl == null) continue;
        for (final layer in tpl.layers) {
          _renderLayerObjects(
            graphics,
            layer.objects,
            nestedTransform,
            nested,
            fonts,
            sealFontPrefix,
            warnings,
            pdf,
          );
        }
      }
      for (final layer in nestedPage.layers) {
        _renderLayerObjects(
          graphics,
          layer.objects,
          nestedTransform,
          nested,
          fonts,
          sealFontPrefix,
          warnings,
          pdf,
        );
      }
    }
  }
  graphics.restoreContext();
}

PdfColor _pdfColor(OfdColor color) =>
    PdfColor(color.red, color.green, color.blue, color.alpha);
