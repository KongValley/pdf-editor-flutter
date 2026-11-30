import 'dart:typed_data';

class OfdRect {
  const OfdRect(this.left, this.top, this.width, this.height);

  final double left;
  final double top;
  final double width;
  final double height;

  double get right => left + width;
  double get bottom => top + height;

  OfdRect translate(double dx, double dy) =>
      OfdRect(left + dx, top + dy, width, height);
}

class OfdColor {
  const OfdColor(this.red, this.green, this.blue, [this.alpha = 1]);

  final double red;
  final double green;
  final double blue;
  final double alpha;
}

class OfdClip {
  const OfdClip(this.boundary, {this.abbreviatedData});

  final OfdRect boundary;
  final String? abbreviatedData;
}

class OfdFontDef {
  const OfdFontDef({
    required this.id,
    required this.family,
    this.fontFile,
    this.fontIndex = 0,
    this.bold = false,
    this.italic = false,
    this.bytes,
  });

  final String id;
  final String family;
  final String? fontFile;
  final int fontIndex;
  final bool bold;
  final bool italic;
  final Uint8List? bytes;
}

class OfdMediaDef {
  const OfdMediaDef({
    required this.id,
    this.resourcePath,
    this.mimeType,
    this.bytes,
  });

  final String id;
  final String? resourcePath;
  final String? mimeType;
  final Uint8List? bytes;
}

class OfdDrawParam {
  const OfdDrawParam({
    required this.id,
    this.lineWidth = 0.353,
    this.strokeColor,
    this.fillColor,
    this.alpha = 1,
    this.dashPattern = const [],
    this.rule = 'NonZero',
  });

  final String id;
  final double lineWidth;
  final OfdColor? strokeColor;
  final OfdColor? fillColor;
  final double alpha;
  final List<double> dashPattern;
  final String rule;
}

class OfdLayer {
  const OfdLayer({
    required this.id,
    required this.type,
    this.objects = const [],
  });

  final String id;
  final String type;
  final List<OfdPageObject> objects;
}

class OfdTemplateRef {
  const OfdTemplateRef({
    required this.id,
    this.zOrder = 'Background',
  });

  final String id;
  final String zOrder;
}

class OfdTemplatePage {
  const OfdTemplatePage({
    required this.id,
    required this.area,
    this.layers = const [],
  });

  final String id;
  final OfdRect area;
  final List<OfdLayer> layers;
}

abstract class OfdPageObject {
  const OfdPageObject({
    required this.boundary,
    this.ctm = const OfdMatrix.identity(),
    this.fillColor,
    this.strokeColor,
    this.lineWidth = 0.353,
    this.alpha = 1,
    this.clips = const [],
    this.drawParam,
  });

  final OfdRect boundary;
  final OfdMatrix ctm;
  final OfdColor? fillColor;
  final OfdColor? strokeColor;
  final double lineWidth;
  final double alpha;
  final List<OfdClip> clips;
  final String? drawParam;
}

class OfdTextCode {
  const OfdTextCode({
    required this.text,
    this.x,
    this.y,
    this.deltaX = const [],
    this.deltaY = const [],
    this.fontId,
  });

  final String text;
  final double? x;
  final double? y;
  final List<double> deltaX;
  final List<double> deltaY;
  final String? fontId;
}

class OfdTextObject extends OfdPageObject {
  const OfdTextObject({
    required super.boundary,
    required this.codes,
    this.fontId,
    this.fontSize = 3.5,
    this.hScale = 1.0,
    super.ctm,
    super.fillColor,
    super.strokeColor,
    super.lineWidth,
    super.alpha,
    super.clips,
    super.drawParam,
  });

  final List<OfdTextCode> codes;
  final String? fontId;
  final double fontSize;
  final double hScale;

  String get text => codes.map((c) => c.text).join();
}

class OfdPathObject extends OfdPageObject {
  const OfdPathObject({
    required super.boundary,
    required this.abbreviatedData,
    this.stroke = true,
    this.fill = false,
    this.rule = 'NonZero',
    this.dashPattern = const [],
    super.ctm,
    super.fillColor,
    super.strokeColor,
    super.lineWidth,
    super.alpha,
    super.clips,
    super.drawParam,
  });

  final String abbreviatedData;
  final bool stroke;
  final bool fill;
  final String rule;
  final List<double> dashPattern;
}

class OfdImageObject extends OfdPageObject {
  const OfdImageObject({
    required super.boundary,
    required this.resourceId,
    this.imageBytes,
    super.ctm,
    super.fillColor,
    super.strokeColor,
    super.lineWidth,
    super.alpha,
    super.clips,
    super.drawParam,
  });

  final String resourceId;
  final Uint8List? imageBytes;
}

class OfdCompositeObject extends OfdPageObject {
  const OfdCompositeObject({
    required super.boundary,
    this.resourceId,
    this.objects = const [],
    super.ctm,
    super.fillColor,
    super.strokeColor,
    super.lineWidth,
    super.alpha,
    super.clips,
    super.drawParam,
  });

  final String? resourceId;
  final List<OfdPageObject> objects;
}

class OfdPageBlock extends OfdPageObject {
  const OfdPageBlock({
    required super.boundary,
    this.objects = const [],
    super.ctm,
    super.fillColor,
    super.strokeColor,
    super.lineWidth,
    super.alpha,
    super.clips,
    super.drawParam,
  });

  final List<OfdPageObject> objects;
}

class OfdMatrix {
  const OfdMatrix(this.a, this.b, this.c, this.d, this.e, this.f);
  const OfdMatrix.identity() : this(1, 0, 0, 1, 0, 0);

  final double a;
  final double b;
  final double c;
  final double d;
  final double e;
  final double f;

  bool get isIdentity =>
      a == 1 && b == 0 && c == 0 && d == 1 && e == 0 && f == 0;

  OfdMatrix operator *(OfdMatrix other) => OfdMatrix(
        a * other.a + c * other.b,
        b * other.a + d * other.b,
        a * other.c + c * other.d,
        b * other.c + d * other.d,
        a * other.e + c * other.f + e,
        b * other.e + d * other.f + f,
      );
}

class OfdPage {
  const OfdPage({
    required this.id,
    required this.area,
    this.layers = const [],
    this.templateRefs = const [],
    this.annotations = const [],
  });

  final String id;
  final OfdRect area;
  final List<OfdLayer> layers;
  final List<OfdTemplateRef> templateRefs;
  final List<OfdPageObject> annotations;
}

class OfdOutlineNode {
  const OfdOutlineNode({
    required this.title,
    this.pageIndex,
    this.children = const [],
  });

  final String title;
  final int? pageIndex;
  final List<OfdOutlineNode> children;

  OfdOutlineNode remapPages(int? Function(int oldPageIndex) mapper) {
    final mapped = pageIndex == null ? null : mapper(pageIndex!);
    return OfdOutlineNode(
      title: title,
      pageIndex: mapped,
      children: [for (final child in children) child.remapPages(mapper)],
    );
  }
}

class OfdStampAnnot {
  const OfdStampAnnot({
    required this.boundary,
    this.pageRefId,
    this.pageIndex,
    this.clip,
  });

  final String? pageRefId;
  final int? pageIndex; // 0-based resolved index in document.pages
  final OfdRect boundary;
  final OfdRect? clip;

  int? get pageNumber => pageIndex == null ? null : pageIndex! + 1;

  OfdStampAnnot copyWith({int? pageIndex, bool clearPageIndex = false}) {
    return OfdStampAnnot(
      boundary: boundary,
      pageRefId: pageRefId,
      pageIndex: clearPageIndex ? null : (pageIndex ?? this.pageIndex),
      clip: clip,
    );
  }
}

class OfdSealInfo {
  const OfdSealInfo({
    required this.sealId,
    required this.sealName,
    this.signerName,
    this.providerName,
    this.signTime,
    this.validFrom,
    this.validTo,
    this.formatType,
    this.pageNumbers = const [],
    this.stamps = const [],
    this.rawNote,
    this.pictureBytes,
    this.nestedOfdDoc,
  });

  final String sealId;
  final String sealName;
  final String? signerName;
  final String? providerName;
  final DateTime? signTime;
  final DateTime? validFrom;
  final DateTime? validTo;
  final String? formatType;
  final List<int> pageNumbers; // 1-based page numbers
  final List<OfdStampAnnot> stamps;
  final String? rawNote;
  final Uint8List? pictureBytes;
  final OfdDocument? nestedOfdDoc;

  bool get isVector => nestedOfdDoc != null;
  int? get pageRef => pageNumbers.isEmpty ? null : pageNumbers.first;
  OfdRect? get boundary => stamps.isEmpty ? null : stamps.first.boundary;
  OfdRect? get clip => stamps.isEmpty ? null : stamps.first.clip;

  OfdSealInfo remapPages(int? Function(int oldPageIndex) mapper) {
    final mappedStamps = <OfdStampAnnot>[];
    final nextPages = <int>{};
    if (stamps.isNotEmpty) {
      for (final stamp in stamps) {
        final oldIdx = stamp.pageIndex;
        if (oldIdx == null) {
          mappedStamps.add(stamp);
          continue;
        }
        final mappedIdx = mapper(oldIdx);
        if (mappedIdx != null) {
          mappedStamps.add(stamp.copyWith(pageIndex: mappedIdx));
          nextPages.add(mappedIdx + 1);
        }
      }
    } else {
      for (final pNum in pageNumbers) {
        final mappedIdx = mapper(pNum - 1);
        if (mappedIdx != null) {
          nextPages.add(mappedIdx + 1);
        }
      }
    }
    final sortedPages = nextPages.toList()..sort();
    return OfdSealInfo(
      sealId: sealId,
      sealName: sealName,
      signerName: signerName,
      providerName: providerName,
      signTime: signTime,
      validFrom: validFrom,
      validTo: validTo,
      formatType: formatType,
      pageNumbers: sortedPages,
      stamps: mappedStamps,
      rawNote: rawNote,
      pictureBytes: pictureBytes,
      nestedOfdDoc: nestedOfdDoc,
    );
  }
}

class OfdDocument {
  const OfdDocument({
    required this.pages,
    this.templates = const {},
    this.fonts = const {},
    this.media = const {},
    this.drawParams = const {},
    this.outlines = const [],
    this.seals = const [],
    this.warnings = const [],
    this.sourcePath,
  });

  final List<OfdPage> pages;
  final Map<String, OfdTemplatePage> templates;
  final Map<String, OfdFontDef> fonts;
  final Map<String, OfdMediaDef> media;
  final Map<String, OfdDrawParam> drawParams;
  final List<OfdOutlineNode> outlines;
  final List<OfdSealInfo> seals;
  final List<String> warnings;
  final String? sourcePath;

  int get pageCount => pages.length;
}

class OfdBridgeResult {
  const OfdBridgeResult({
    required this.pdfPath,
    required this.pdfBytes,
    required this.pageCount,
    required this.seals,
    required this.outlines,
    this.warnings = const [],
  });

  final String pdfPath;
  final Uint8List pdfBytes;
  final int pageCount;
  final List<OfdSealInfo> seals;
  final List<OfdOutlineNode> outlines;
  final List<String> warnings;
}
