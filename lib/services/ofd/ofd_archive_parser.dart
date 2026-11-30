import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import 'ofd_geometry.dart';
import 'ofd_models.dart';
import 'ofd_seal_parser.dart';

typedef OfdNestedParser = OfdDocument Function(Uint8List bytes);

class OfdArchiveReader {
  static const int maxArchiveEntries = 4096;
  static const int maxEntryBytes = 64 * 1024 * 1024;
  static const int maxTotalDecompressedBytes = 256 * 1024 * 1024;

  OfdArchiveReader(Archive archive) : _files = _extractSafely(archive);

  OfdArchiveReader.fromMap(Map<String, Uint8List> files)
    : _files = {
        for (final entry in files.entries) _normalise(entry.key): entry.value,
      };

  static Map<String, Uint8List> _extractSafely(Archive archive) {
    final map = <String, Uint8List>{};
    var totalBytes = 0;
    var entries = 0;
    for (final file in archive) {
      if (++entries > maxArchiveEntries) {
        throw const FormatException('OFD 压缩包条目数量超出安全上限');
      }
      if (!file.isFile) continue;
      if (file.size > maxEntryBytes ||
          totalBytes + file.size > maxTotalDecompressedBytes) {
        throw const FormatException('OFD 压缩包声明的解压体积超出安全上限');
      }
      final bytes = Uint8List.fromList(file.content);
      if (bytes.length > maxEntryBytes) {
        throw const FormatException('OFD 压缩包单个文件解压体积超出安全上限');
      }
      totalBytes += bytes.length;
      if (totalBytes > maxTotalDecompressedBytes) {
        throw const FormatException('OFD 压缩包累计解压体积超出安全上限');
      }
      map[_normalise(file.name)] = bytes;
    }
    return map;
  }

  final Map<String, Uint8List> _files;

  Iterable<String> get paths => _files.keys;

  Uint8List? read(String relativePath, {String base = ''}) {
    final resolved = resolve(relativePath, base: base);
    return resolved == null ? null : _files[resolved];
  }

  String? resolve(String relativePath, {String base = ''}) {
    final raw = relativePath.trim().replaceAll(r'\', '/');
    if (raw.isEmpty) return null;
    final isRootAnchored = raw.startsWith('/');
    final requested = _normalise(raw);
    final candidates = <String>[];

    if (isRootAnchored || base.isEmpty || base == '.') {
      candidates.add(requested);
    } else {
      final joined = _normalise(p.posix.join(_normalise(base), raw));
      candidates.add(joined);
      if (requested != joined) candidates.add(requested);
    }

    for (final candidate in candidates) {
      if (_files.containsKey(candidate)) return candidate;
    }
    for (final candidate in candidates) {
      final lower = candidate.toLowerCase();
      for (final path in _files.keys) {
        if (path.toLowerCase() == lower) return path;
      }
    }
    final reqLower = requested.toLowerCase();
    for (final path in _files.keys) {
      final lower = path.toLowerCase();
      if (lower == reqLower || lower.endsWith('/$reqLower')) {
        return path;
      }
    }
    return null;
  }

  static String _normalise(String value) => value
      .replaceAll(r'\', '/')
      .replaceFirst(RegExp(r'^(\./|/)+'), '')
      .split('/')
      .where((part) => part.isNotEmpty && part != '.')
      .fold<List<String>>([], (parts, part) {
        if (part == '..') {
          if (parts.isNotEmpty) parts.removeLast();
        } else {
          parts.add(part);
        }
        return parts;
      })
      .join('/');
}

class OfdArchiveParser {
  const OfdArchiveParser();

  static const int maxCompressedBytes = 128 * 1024 * 1024;
  static const int maxNestedDepth = 4;

  Future<OfdDocument> parseFile(String path) async {
    return parseBytes(await File(path).readAsBytes(), sourcePath: path);
  }

  OfdDocument parseBytes(
    Uint8List bytes, {
    String? sourcePath,
    int nestingDepth = 0,
  }) {
    if (nestingDepth > maxNestedDepth) {
      return OfdDocument(
        pages: const [],
        warnings: const ['嵌套 OFD 层级过深，已跳过'],
        sourcePath: sourcePath,
      );
    }
    if (bytes.length > maxCompressedBytes) {
      throw const FormatException('OFD 文件体积超出 128 MB 上限');
    }
    final archive = ZipDecoder().decodeBytes(bytes);
    return parseArchive(
      OfdArchiveReader(archive),
      sourcePath: sourcePath,
      nestingDepth: nestingDepth,
    );
  }

  OfdDocument parseArchive(
    OfdArchiveReader reader, {
    String? sourcePath,
    int nestingDepth = 0,
  }) {
    final warnings = <String>[];
    final ofdPath = reader.resolve('OFD.xml');
    if (ofdPath == null) {
      return OfdDocument(
        pages: const [],
        warnings: const ['OFD.xml 不存在'],
        sourcePath: sourcePath,
      );
    }
    final ofd = _parseXml(reader.read(ofdPath)!);
    final root = _directChild(ofd, 'OFD') ?? ofd.rootElement;
    final docBody = _directChild(root, 'DocBody');

    // GB/T 33190 puts <ofd:DocRoot> and <ofd:Signatures> as child elements of
    // <ofd:DocBody>; also keep attribute fallback for compact fixtures.
    final docRoot =
        _childText(docBody, 'DocRoot') ??
        _childText(root, 'DocRoot') ??
        _attr(docBody, 'DocRoot') ??
        _attr(root, 'DocRoot') ??
        'Doc_0/Document.xml';
    final ofdBase = _dirname(ofdPath);
    final documentPath = reader.resolve(docRoot, base: ofdBase);
    if (documentPath == null) {
      return OfdDocument(
        pages: const [],
        warnings: const ['DocRoot 指向的 Document.xml 不存在'],
        sourcePath: sourcePath,
      );
    }

    final document = _parseXml(reader.read(documentPath)!);
    final documentRoot =
        _directChild(document, 'Document') ?? document.rootElement;
    final docBase = _dirname(documentPath);
    final commonData = _directChild(documentRoot, 'CommonData');
    final defaultArea =
        _parseArea(_directChild(commonData, 'PageArea')) ??
        const OfdRect(0, 0, 210, 297);

    final resources = _parseResources(
      reader,
      documentRoot,
      documentPath,
      warnings,
    );
    final templates = _parseTemplates(
      reader,
      documentRoot,
      documentPath,
      defaultArea,
      resources,
      warnings,
    );
    final docAnnotationsByPageId = _parseDocumentAnnotations(
      reader,
      documentRoot,
      docBase,
      resources,
      warnings,
    );

    final pagesEl = _directChild(documentRoot, 'Pages');
    final pageElements = _children(pagesEl, 'Page');
    final pages = <OfdPage>[];
    for (final pageElement in pageElements) {
      final id = _attr(pageElement, 'ID') ?? '${pages.length + 1}';
      final pageLoc =
          _attr(pageElement, 'BaseLoc') ?? 'Pages/Page_$id/Content.xml';
      final contentPath = reader.resolve(pageLoc, base: docBase);
      final parsedContent = contentPath == null
          ? const _ParsedPageContent()
          : _parsePageContent(reader, contentPath, resources, warnings);

      final area =
          parsedContent.area ??
          _parseArea(_directChild(pageElement, 'Area')) ??
          defaultArea;

      final templateRefs = <OfdTemplateRef>[
        ...parsedContent.templateRefs,
        for (final template in _children(pageElement, 'Template'))
          if (_attr(template, 'TemplateID') case final templateId?)
            OfdTemplateRef(
              id: templateId,
              zOrder: _normaliseZOrder(_attr(template, 'ZOrder')),
            ),
      ];

      final annotationObjects = <OfdPageObject>[
        ...?docAnnotationsByPageId[id],
        ..._parsePageAnnotations(
          reader,
          pageElement,
          docBase,
          resources,
          warnings,
        ),
      ];

      pages.add(
        OfdPage(
          id: id,
          area: area,
          layers: parsedContent.layers,
          templateRefs: templateRefs,
          annotations: annotationObjects,
        ),
      );
    }

    final seals = _parseSeals(
      reader,
      root,
      docBody,
      ofdBase,
      docBase,
      pages,
      warnings,
      nestingDepth: nestingDepth,
    );

    return OfdDocument(
      pages: pages,
      templates: templates,
      fonts: resources.fonts,
      media: resources.media,
      drawParams: resources.drawParams,
      outlines: _parseOutlines(documentRoot, pages),
      seals: seals,
      warnings: warnings,
      sourcePath: sourcePath,
    );
  }

  List<OfdSealInfo> _parseSeals(
    OfdArchiveReader reader,
    XmlElement ofdRoot,
    XmlElement? docBody,
    String ofdBase,
    String docBase,
    List<OfdPage> pages,
    List<String> warnings, {
    int nestingDepth = 0,
  }) {
    final sigLoc =
        _childText(docBody, 'Signatures') ??
        _childText(ofdRoot, 'Signatures') ??
        _attr(docBody, 'Signatures') ??
        _attr(ofdRoot, 'Signatures');
    final signaturesPath =
        (sigLoc != null
            ? reader.resolve(sigLoc, base: ofdBase) ??
                  reader.resolve(sigLoc, base: docBase)
            : null) ??
        reader.resolve('Signs/Signatures.xml', base: docBase) ??
        reader.resolve('Signs/Signatures.xml', base: ofdBase);
    if (signaturesPath == null) return const [];
    try {
      return OfdSealParser.parseSignatures(
        reader: reader,
        signaturesPath: signaturesPath,
        pages: pages,
        nestedParser: (bytes) =>
            parseBytes(bytes, nestingDepth: nestingDepth + 1),
        warnings: warnings,
      );
    } catch (e) {
      warnings.add('电子签章解析失败：$e');
      return const [];
    }
  }
}

class _ParsedPageContent {
  const _ParsedPageContent({
    this.area,
    this.layers = const [],
    this.templateRefs = const [],
  });

  final OfdRect? area;
  final List<OfdLayer> layers;
  final List<OfdTemplateRef> templateRefs;
}

class _ResourceBundle {
  const _ResourceBundle({
    required this.fonts,
    required this.media,
    required this.drawParams,
    required this.colorSpaces,
    this.compositeUnits = const {},
  });

  final Map<String, OfdFontDef> fonts;
  final Map<String, OfdMediaDef> media;
  final Map<String, OfdDrawParam> drawParams;
  final Map<String, String> colorSpaces;
  final Map<String, List<OfdPageObject>> compositeUnits;
}

String _dirname(String path) {
  final dir = p.posix.dirname(path);
  return dir == '.' ? '' : dir;
}

XmlDocument _parseXml(Uint8List bytes) {
  return XmlDocument.parse(utf8.decode(bytes, allowMalformed: true));
}

String? _attr(XmlElement? element, String name) {
  if (element == null) return null;
  for (final attribute in element.attributes) {
    if (attribute.localName == name || attribute.name.local == name) {
      return attribute.value;
    }
  }
  return null;
}

bool _matchesName(XmlElement element, String name) =>
    element.localName == name || element.name.local == name;

XmlElement? _directChild(XmlNode? node, String name) {
  if (node == null) return null;
  for (final child in node.children) {
    if (child is XmlElement && _matchesName(child, name)) {
      return child;
    }
  }
  return null;
}

String? _childText(XmlNode? node, String name) {
  final el = _directChild(node, name);
  if (el == null) return null;
  final text = el.innerText.trim();
  return text.isEmpty ? null : text;
}

Iterable<XmlElement> _children(XmlNode? node, String name) sync* {
  if (node == null) return;
  for (final child in node.children.whereType<XmlElement>()) {
    if (_matchesName(child, name)) yield child;
  }
}

Iterable<XmlElement> _descendants(XmlNode? node, String name) sync* {
  if (node == null) return;
  for (final child in node.children.whereType<XmlElement>()) {
    if (_matchesName(child, name)) yield child;
    yield* _descendants(child, name);
  }
}

String _normaliseZOrder(String? raw) {
  final v = raw?.trim().toLowerCase();
  if (v == null || v.isEmpty || v == 'background' || v == '0') {
    return 'Background';
  }
  if (v == 'foreground' || v == '2') return 'Foreground';
  if (v == 'body' || v == '1') return 'Body';
  final n = int.tryParse(v);
  if (n != null) {
    if (n < 0) return 'Background';
    if (n > 0) return 'Foreground';
    return 'Background';
  }
  return 'Background';
}

OfdRect? _parseArea(XmlElement? area) {
  if (area == null) return null;
  final box =
      _directChild(area, 'PhysicalBox') ??
      _directChild(area, 'ApplicationBox') ??
      _directChild(area, 'ContentBox') ??
      area;
  final values = _attr(box, 'Value') ?? box.innerText.trim();
  final numbers = OfdGeometry.parseDelta(values);
  return numbers.length >= 4
      ? OfdRect(numbers[0], numbers[1], numbers[2], numbers[3])
      : null;
}

String? _resolveResourceFile(
  OfdArchiveReader reader,
  String file,
  String resDir,
  String? baseLoc,
) {
  if (baseLoc != null && baseLoc.trim().isNotEmpty) {
    final combinedBase = resDir.isEmpty
        ? baseLoc.trim()
        : p.posix.join(resDir, baseLoc.trim());
    final withBaseLoc = reader.resolve(file, base: combinedBase);
    if (withBaseLoc != null) return withBaseLoc;
  }
  return reader.resolve(file, base: resDir);
}

_ResourceBundle _parseResources(
  OfdArchiveReader reader,
  XmlElement documentRoot,
  String documentPath,
  List<String> warnings,
) {
  final fonts = <String, OfdFontDef>{};
  final media = <String, OfdMediaDef>{};
  final rawDrawParams = <String, _RawDrawParam>{};
  final colorSpaces = <String, String>{};
  final compositeUnits = <String, List<OfdPageObject>>{};
  final rawCompositeEls = <String, XmlElement>{};
  final common = _directChild(documentRoot, 'CommonData');
  final resourceElements = <XmlElement>[
    ..._children(common, 'PublicRes'),
    ..._children(common, 'DocumentRes'),
  ];
  final docBase = _dirname(documentPath);

  for (final resource in resourceElements) {
    final loc = _attr(resource, 'BaseLoc') ?? resource.innerText.trim();
    if (loc.isEmpty) continue;
    final path = reader.resolve(loc, base: docBase);
    if (path == null) {
      warnings.add('资源文件不存在：$loc');
      continue;
    }
    try {
      final xml = _parseXml(reader.read(path)!);
      final root = xml.rootElement;
      final resDir = _dirname(path);
      final resBaseLoc = _attr(root, 'BaseLoc');

      for (final font in _descendants(root, 'Font')) {
        final id = _attr(font, 'ID');
        if (id == null) continue;
        final fontFile =
            _attr(font, 'FontFile') ??
            _directChild(font, 'FontFile')?.innerText.trim();
        final resolvedFont = fontFile == null || fontFile.isEmpty
            ? null
            : _resolveResourceFile(reader, fontFile, resDir, resBaseLoc);
        fonts[id] = OfdFontDef(
          id: id,
          family:
              _attr(font, 'FamilyName') ??
              _attr(font, 'FontName') ??
              _directChild(font, 'FontName')?.innerText.trim() ??
              'SimSun',
          fontFile: fontFile,
          fontIndex: int.tryParse(_attr(font, 'FontIndex') ?? '0') ?? 0,
          bold: _attr(font, 'Bold') == 'true',
          italic: _attr(font, 'Italic') == 'true',
          bytes: resolvedFont == null ? null : reader.read(resolvedFont),
        );
      }
      for (final mediaElement in _descendants(root, 'MultiMedia')) {
        final id = _attr(mediaElement, 'ID');
        if (id == null) continue;
        final file =
            _attr(mediaElement, 'MediaFile') ??
            _directChild(mediaElement, 'MediaFile')?.innerText.trim();
        final resolved = file == null || file.isEmpty
            ? null
            : _resolveResourceFile(reader, file, resDir, resBaseLoc);
        media[id] = OfdMediaDef(
          id: id,
          resourcePath: resolved,
          mimeType:
              _attr(mediaElement, 'Format') ??
              _attr(mediaElement, 'Type') ??
              _attr(mediaElement, 'MediaType'),
          bytes: resolved == null ? null : reader.read(resolved),
        );
      }
      for (final colorSpace in _descendants(root, 'ColorSpace')) {
        final id = _attr(colorSpace, 'ID');
        final type = _attr(colorSpace, 'Type');
        if (id != null && type != null && type.trim().isNotEmpty) {
          colorSpaces[id] = type.trim().toUpperCase();
        }
      }
      for (final drawParam in _descendants(root, 'DrawParam')) {
        final id = _attr(drawParam, 'ID');
        if (id == null) continue;
        rawDrawParams[id] = _parseRawDrawParam(drawParam, id, colorSpaces);
      }
      for (final unit in _descendants(root, 'CompositeGraphicUnit')) {
        final id = _attr(unit, 'ID');
        if (id != null) {
          rawCompositeEls[id] = unit;
        }
      }
    } catch (e) {
      warnings.add('资源文件解析失败：$loc ($e)');
    }
  }
  final drawParams = _resolveDrawParams(rawDrawParams);
  final baseBundle = _ResourceBundle(
    fonts: fonts,
    media: media,
    drawParams: drawParams,
    colorSpaces: colorSpaces,
    compositeUnits: compositeUnits,
  );
  if (rawCompositeEls.isNotEmpty) {
    final activeCompositeIds = <String>{};
    List<OfdPageObject> resolveUnit(String id) {
      final cached = compositeUnits[id];
      if (cached != null) return cached;
      final el = rawCompositeEls[id];
      if (el == null || !activeCompositeIds.add(id)) return const [];
      try {
        final layers = _parseLayers(
          el,
          baseBundle,
          warnings,
          activeCompositeIds: activeCompositeIds,
        );
        final objs = <OfdPageObject>[
          for (final layer in layers) ...layer.objects,
        ];
        compositeUnits[id] = objs;
        return objs;
      } finally {
        activeCompositeIds.remove(id);
      }
    }

    for (final id in rawCompositeEls.keys) {
      resolveUnit(id);
    }
  }
  return baseBundle;
}

Map<String, OfdTemplatePage> _parseTemplates(
  OfdArchiveReader reader,
  XmlElement documentRoot,
  String documentPath,
  OfdRect defaultArea,
  _ResourceBundle resources,
  List<String> warnings,
) {
  final templates = <String, OfdTemplatePage>{};
  final common = _directChild(documentRoot, 'CommonData');
  final docBase = _dirname(documentPath);
  for (final template in _children(common, 'TemplatePage')) {
    final id = _attr(template, 'ID');
    if (id == null) continue;
    final loc = _attr(template, 'BaseLoc');
    final path = loc == null ? null : reader.resolve(loc, base: docBase);
    final parsed = path == null
        ? _ParsedPageContent(
            area: _parseArea(_directChild(template, 'Area')),
            layers: _parseLayers(template, resources, warnings),
          )
        : _parsePageContent(reader, path, resources, warnings);
    templates[id] = OfdTemplatePage(
      id: id,
      area:
          parsed.area ??
          _parseArea(_directChild(template, 'Area')) ??
          defaultArea,
      layers: parsed.layers,
    );
  }
  return templates;
}

_ParsedPageContent _parsePageContent(
  OfdArchiveReader reader,
  String contentPath,
  _ResourceBundle resources,
  List<String> warnings,
) {
  final bytes = reader.read(contentPath);
  if (bytes == null) return const _ParsedPageContent();
  try {
    final root = _parseXml(bytes).rootElement;
    final area = _parseArea(_directChild(root, 'Area'));
    final templateRefs = <OfdTemplateRef>[
      for (final tpl in _children(root, 'Template'))
        if (_attr(tpl, 'TemplateID') case final tplId?)
          OfdTemplateRef(
            id: tplId,
            zOrder: _normaliseZOrder(_attr(tpl, 'ZOrder')),
          ),
    ];
    final layers = _parseLayers(root, resources, warnings);
    return _ParsedPageContent(
      area: area,
      layers: layers,
      templateRefs: templateRefs,
    );
  } catch (e) {
    warnings.add('页面内容解析失败：$contentPath ($e)');
    return const _ParsedPageContent();
  }
}

List<OfdLayer> _parseLayers(
  XmlNode node,
  _ResourceBundle resources,
  List<String> warnings, {
  Set<String>? activeCompositeIds,
}) {
  final layerEls = <XmlElement>[
    for (final content in _children(node, 'Content'))
      ..._children(content, 'Layer'),
    ..._children(node, 'Layer'),
  ];
  final layers = <OfdLayer>[];
  for (final layer in layerEls) {
    final objects = <OfdPageObject>[];
    final layerDrawParamId = _attr(layer, 'DrawParam');
    final inheritedDrawParam = layerDrawParamId == null
        ? null
        : resources.drawParams[layerDrawParamId];
    for (final child in layer.children.whereType<XmlElement>()) {
      final object = _parseObject(
        child,
        resources,
        warnings,
        inheritedDrawParam: inheritedDrawParam,
        activeCompositeIds: activeCompositeIds,
      );
      if (object != null) objects.add(object);
    }
    layers.add(
      OfdLayer(
        id: _attr(layer, 'ID') ?? '${layers.length + 1}',
        type: _attr(layer, 'Type') ?? 'Body',
        objects: objects,
      ),
    );
  }
  if (layers.isEmpty) {
    final objects = <OfdPageObject>[];
    final contentEl = _directChild(node, 'Content');
    final searchNode = contentEl ?? node;
    for (final child in searchNode.children.whereType<XmlElement>()) {
      final object = _parseObject(
        child,
        resources,
        warnings,
        activeCompositeIds: activeCompositeIds,
      );
      if (object != null) objects.add(object);
    }
    if (objects.isNotEmpty) {
      layers.add(OfdLayer(id: 'default', type: 'Body', objects: objects));
    }
  }
  return layers;
}

OfdPageObject? _parseObject(
  XmlElement element,
  _ResourceBundle resources,
  List<String> warnings, {
  OfdDrawParam? inheritedDrawParam,
  Set<String>? activeCompositeIds,
}) {
  final name = element.localName;
  final boundary =
      _parseBoundary(_attr(element, 'Boundary')) ??
      _parseArea(_directChild(element, 'Boundary')) ??
      const OfdRect(0, 0, 0, 0);
  final common = _parseObjectCommon(
    element,
    resources,
    inheritedDrawParam: inheritedDrawParam,
  );
  switch (name) {
    case 'TextObject':
      final objDeltaX = OfdGeometry.parseDelta(_attr(element, 'DeltaX'));
      final objDeltaY = OfdGeometry.parseDelta(_attr(element, 'DeltaY'));
      final objFont = _attr(element, 'Font');
      final textCodeEls = _children(element, 'TextCode').toList();
      final codes = <OfdTextCode>[];
      if (textCodeEls.isNotEmpty) {
        for (final tc in textCodeEls) {
          final dx = OfdGeometry.parseDelta(_attr(tc, 'DeltaX'));
          final dy = OfdGeometry.parseDelta(_attr(tc, 'DeltaY'));
          codes.add(
            OfdTextCode(
              text: tc.innerText,
              x: double.tryParse(_attr(tc, 'X') ?? ''),
              y: double.tryParse(_attr(tc, 'Y') ?? ''),
              deltaX: dx.isNotEmpty ? dx : objDeltaX,
              deltaY: dy.isNotEmpty ? dy : objDeltaY,
              fontId: _attr(tc, 'Font') ?? objFont,
            ),
          );
        }
      } else {
        final fallbackText = _attr(element, 'TextCode') ?? '';
        if (fallbackText.isNotEmpty) {
          codes.add(
            OfdTextCode(
              text: fallbackText,
              deltaX: objDeltaX,
              deltaY: objDeltaY,
              fontId: objFont,
            ),
          );
        }
      }
      final rawHScale = double.tryParse(_attr(element, 'HScale') ?? '');
      return OfdTextObject(
        boundary: boundary,
        codes: codes,
        fontId: objFont ?? (codes.isNotEmpty ? codes.first.fontId : null),
        fontSize: double.tryParse(_attr(element, 'Size') ?? '3.5') ?? 3.5,
        hScale: (rawHScale == null || rawHScale <= 0) ? 1.0 : rawHScale,
        ctm: common.ctm,
        fillColor: common.fillColor,
        strokeColor: common.strokeColor,
        lineWidth: common.lineWidth,
        alpha: common.alpha,
        clips: common.clips,
        drawParam: common.drawParam,
      );
    case 'PathObject':
      final dp = common.drawParam == null
          ? null
          : resources.drawParams[common.drawParam];
      final dashAttr = OfdGeometry.parseDelta(_attr(element, 'DashPattern'));
      return OfdPathObject(
        boundary: boundary,
        abbreviatedData:
            _attr(element, 'AbbreviatedData') ??
            _directChild(element, 'AbbreviatedData')?.innerText ??
            '',
        stroke: _boolAttr(element, 'Stroke', fallback: true),
        fill: _boolAttr(element, 'Fill', fallback: false),
        rule: _attr(element, 'Rule') ?? dp?.rule ?? 'NonZero',
        dashPattern: dashAttr.isNotEmpty
            ? dashAttr
            : (dp?.dashPattern ?? const []),
        ctm: common.ctm,
        fillColor: common.fillColor,
        strokeColor: common.strokeColor,
        lineWidth: common.lineWidth,
        alpha: common.alpha,
        clips: common.clips,
        drawParam: common.drawParam,
      );
    case 'ImageObject':
      final resId = _attr(element, 'ResourceID') ?? '';
      return OfdImageObject(
        boundary: boundary,
        resourceId: resId,
        imageBytes: resources.media[resId]?.bytes,
        ctm: common.ctm,
        fillColor: common.fillColor,
        strokeColor: common.strokeColor,
        lineWidth: common.lineWidth,
        alpha: common.alpha,
        clips: common.clips,
        drawParam: common.drawParam,
      );
    case 'CompositeObject':
      final resId = _attr(element, 'ResourceID');
      final referencedObjects = resId != null &&
              (activeCompositeIds == null || !activeCompositeIds.contains(resId))
          ? (resources.compositeUnits[resId] ?? const <OfdPageObject>[])
          : const <OfdPageObject>[];
      final inlineChildren = _parseObjectChildren(
        element,
        resources,
        warnings,
        inheritedDrawParam: _drawParamForCommon(common, resources),
        activeCompositeIds: activeCompositeIds,
      );
      return OfdCompositeObject(
        boundary: boundary,
        resourceId: resId,
        objects: [...referencedObjects, ...inlineChildren],
        ctm: common.ctm,
        fillColor: common.fillColor,
        strokeColor: common.strokeColor,
        lineWidth: common.lineWidth,
        alpha: common.alpha,
        clips: common.clips,
        drawParam: common.drawParam,
      );
    case 'PageBlock':
      return OfdPageBlock(
        boundary: boundary,
        objects: _parseObjectChildren(
          element,
          resources,
          warnings,
          inheritedDrawParam: _drawParamForCommon(common, resources),
          activeCompositeIds: activeCompositeIds,
        ),
        ctm: common.ctm,
        fillColor: common.fillColor,
        strokeColor: common.strokeColor,
        lineWidth: common.lineWidth,
        alpha: common.alpha,
        clips: common.clips,
        drawParam: common.drawParam,
      );
    default:
      return null;
  }
}

List<OfdPageObject> _parseObjectChildren(
  XmlElement element,
  _ResourceBundle resources,
  List<String> warnings, {
  OfdDrawParam? inheritedDrawParam,
  Set<String>? activeCompositeIds,
}) {
  final objects = <OfdPageObject>[];
  for (final child in element.children.whereType<XmlElement>()) {
    final object = _parseObject(
      child,
      resources,
      warnings,
      inheritedDrawParam: inheritedDrawParam,
      activeCompositeIds: activeCompositeIds,
    );
    if (object != null) objects.add(object);
  }
  return objects;
}

({
  OfdMatrix ctm,
  OfdColor? fillColor,
  OfdColor? strokeColor,
  double lineWidth,
  double alpha,
  List<OfdClip> clips,
  String? drawParam,
})
_parseObjectCommon(
  XmlElement element,
  _ResourceBundle resources, {
  OfdDrawParam? inheritedDrawParam,
}) {
  final ownDrawParam = _attr(element, 'DrawParam');
  final drawParam = ownDrawParam ?? inheritedDrawParam?.id;
  final resolved = ownDrawParam == null
      ? inheritedDrawParam
      : resources.drawParams[ownDrawParam];
  final fillEl = _directChild(element, 'FillColor');
  final fill =
      _parseColorElement(fillEl, resources.colorSpaces) ??
      _parseColorValue(
        _attr(element, 'FillColor'),
        colorSpaceType: _colorSpaceType(
          _attr(fillEl, 'ColorSpace'),
          resources.colorSpaces,
        ),
      );
  final strokeEl = _directChild(element, 'StrokeColor');
  final stroke =
      _parseColorElement(strokeEl, resources.colorSpaces) ??
      _parseColorValue(
        _attr(element, 'StrokeColor'),
        colorSpaceType: _colorSpaceType(
          _attr(strokeEl, 'ColorSpace'),
          resources.colorSpaces,
        ),
      );
  final rawAlpha = double.tryParse(_attr(element, 'Alpha') ?? '');
  final alpha = rawAlpha == null
      ? (resolved?.alpha ?? 1.0)
      : (rawAlpha > 1 ? rawAlpha / 255.0 : rawAlpha);

  final clipsEl = _directChild(element, 'Clips');
  final clipElements = <XmlElement>[
    ..._children(clipsEl, 'Clip'),
    ..._children(element, 'Clip'),
  ];
  final clips = <OfdClip>[];
  for (final clipEl in clipElements) {
    final region = _parseBoundary(_attr(clipEl, 'Region'));
    if (region != null) {
      clips.add(
        OfdClip(region, abbreviatedData: _attr(clipEl, 'AbbreviatedData')),
      );
      continue;
    }
    for (final areaEl in _children(clipEl, 'Area')) {
      final pathEl = _directChild(areaEl, 'Path');
      if (pathEl != null) {
        final b =
            _parseBoundary(_attr(pathEl, 'Boundary')) ??
            const OfdRect(0, 0, 0, 0);
        final data =
            _attr(pathEl, 'AbbreviatedData') ??
            _directChild(pathEl, 'AbbreviatedData')?.innerText;
        clips.add(OfdClip(b, abbreviatedData: data));
      }
    }
  }

  return (
    ctm: OfdGeometry.parseCtm(_attr(element, 'CTM')),
    fillColor: fill ?? resolved?.fillColor,
    strokeColor: stroke ?? resolved?.strokeColor,
    lineWidth:
        double.tryParse(_attr(element, 'LineWidth') ?? '') ??
        resolved?.lineWidth ??
        0.353,
    alpha: alpha.clamp(0.0, 1.0),
    clips: clips,
    drawParam: drawParam,
  );
}

OfdDrawParam? _drawParamForCommon(
  ({
    OfdMatrix ctm,
    OfdColor? fillColor,
    OfdColor? strokeColor,
    double lineWidth,
    double alpha,
    List<OfdClip> clips,
    String? drawParam,
  })
  common,
  _ResourceBundle resources,
) {
  final id = common.drawParam;
  return id == null ? null : resources.drawParams[id];
}

class _RawDrawParam {
  const _RawDrawParam({
    required this.id,
    this.lineWidth,
    this.strokeColor,
    this.fillColor,
    this.alpha,
    this.dashPattern,
    this.rule,
    this.relativeId,
  });

  final String id;
  final double? lineWidth;
  final OfdColor? strokeColor;
  final OfdColor? fillColor;
  final double? alpha;
  final List<double>? dashPattern;
  final String? rule;
  final String? relativeId;
}

_RawDrawParam _parseRawDrawParam(
  XmlElement element,
  String id,
  Map<String, String> colorSpaces,
) {
  final rawAlpha = double.tryParse(_attr(element, 'Alpha') ?? '');
  final strokeEl = _directChild(element, 'StrokeColor');
  final fillEl = _directChild(element, 'FillColor');
  return _RawDrawParam(
    id: id,
    lineWidth: double.tryParse(_attr(element, 'LineWidth') ?? ''),
    strokeColor:
        _parseColorElement(strokeEl, colorSpaces) ??
        _parseColorValue(
          _attr(element, 'StrokeColor'),
          colorSpaceType: _colorSpaceType(
            _attr(strokeEl, 'ColorSpace'),
            colorSpaces,
          ),
        ),
    fillColor:
        _parseColorElement(fillEl, colorSpaces) ??
        _parseColorValue(
          _attr(element, 'FillColor'),
          colorSpaceType: _colorSpaceType(
            _attr(fillEl, 'ColorSpace'),
            colorSpaces,
          ),
        ),
    alpha: rawAlpha == null
        ? null
        : (rawAlpha > 1 ? rawAlpha / 255.0 : rawAlpha).clamp(0.0, 1.0),
    dashPattern: _attr(element, 'DashPattern') == null
        ? null
        : OfdGeometry.parseDelta(_attr(element, 'DashPattern')),
    rule: _attr(element, 'Rule'),
    relativeId: _attr(element, 'Relative'),
  );
}

Map<String, OfdDrawParam> _resolveDrawParams(
  Map<String, _RawDrawParam> rawParams,
) {
  final resolved = <String, OfdDrawParam>{};
  final resolving = <String>{};

  OfdDrawParam resolve(String id) {
    final cached = resolved[id];
    if (cached != null) return cached;
    final raw = rawParams[id];
    if (raw == null || !resolving.add(id)) {
      return OfdDrawParam(id: id);
    }
    final base = raw.relativeId == null || rawParams[raw.relativeId!] == null
        ? null
        : resolve(raw.relativeId!);
    final value = OfdDrawParam(
      id: id,
      lineWidth: raw.lineWidth ?? base?.lineWidth ?? 0.353,
      strokeColor: raw.strokeColor ?? base?.strokeColor,
      fillColor: raw.fillColor ?? base?.fillColor,
      alpha: raw.alpha ?? base?.alpha ?? 1.0,
      dashPattern: raw.dashPattern ?? base?.dashPattern ?? const [],
      rule: raw.rule ?? base?.rule ?? 'NonZero',
    );
    resolving.remove(id);
    resolved[id] = value;
    return value;
  }

  for (final id in rawParams.keys) {
    resolve(id);
  }
  return resolved;
}

OfdRect? _parseBoundary(String? value) {
  if (value == null) return null;
  final numbers = OfdGeometry.parseDelta(value);
  return numbers.length >= 4
      ? OfdRect(numbers[0], numbers[1], numbers[2], numbers[3])
      : null;
}

bool _boolAttr(XmlElement element, String name, {required bool fallback}) {
  final value = _attr(element, name)?.toLowerCase();
  if (value == null) return fallback;
  return value == 'true' || value == '1';
}

OfdColor? _parseColorElement(
  XmlElement? element,
  Map<String, String> colorSpaces,
) {
  if (element == null) return null;
  final value = _attr(element, 'Value') ?? element.innerText.trim();
  final rawAlpha = double.tryParse(_attr(element, 'Alpha') ?? '');
  final alpha = rawAlpha == null
      ? null
      : (rawAlpha > 1 ? rawAlpha / 255.0 : rawAlpha).clamp(0.0, 1.0);
  return _parseColorValue(
    value,
    overrideAlpha: alpha,
    colorSpaceType: _colorSpaceType(_attr(element, 'ColorSpace'), colorSpaces),
  );
}

OfdColor? _parseColorValue(
  String? rawValue, {
  double? overrideAlpha,
  String? colorSpaceType,
}) {
  if (rawValue == null) return null;
  final value = rawValue.trim();
  if (value.isEmpty) return null;
  final pieces = value.replaceAll(',', ' ').split(RegExp(r'\s+'));
  final nums = pieces.map(double.tryParse).whereType<double>().toList();
  final type = colorSpaceType?.toUpperCase();
  if (type == 'CMYK' || nums.length == 4) {
    if (nums.length < 4) return null;
    final raw = nums.take(4).toList();
    final scale = raw.any((v) => v > 100)
        ? 255.0
        : (raw.any((v) => v > 1) ? 100.0 : 1.0);
    final c = (raw[0] / scale).clamp(0.0, 1.0);
    final m = (raw[1] / scale).clamp(0.0, 1.0);
    final y = (raw[2] / scale).clamp(0.0, 1.0);
    final k = (raw[3] / scale).clamp(0.0, 1.0);
    return OfdColor(
      (1 - c) * (1 - k),
      (1 - m) * (1 - k),
      (1 - y) * (1 - k),
      overrideAlpha ?? 1.0,
    );
  }
  if (type == 'GRAY' || nums.length == 1) {
    if (nums.isEmpty) return null;
    final gray = (nums.first > 1 ? nums.first / 255.0 : nums.first)
        .clamp(0.0, 1.0);
    return OfdColor(gray, gray, gray, overrideAlpha ?? 1.0);
  }
  if (nums.length >= 3) {
    final isByteScale = nums.take(3).any((v) => v > 1);
    final r = (isByteScale ? nums[0] / 255 : nums[0]).clamp(0.0, 1.0);
    final g = (isByteScale ? nums[1] / 255 : nums[1]).clamp(0.0, 1.0);
    final b = (isByteScale ? nums[2] / 255 : nums[2]).clamp(0.0, 1.0);
    return OfdColor(r, g, b, overrideAlpha ?? 1.0);
  }
  final hex = value.replaceFirst('#', '');
  if (RegExp(r'^[0-9a-fA-F]{6,8}$').hasMatch(hex)) {
    final number = int.parse(hex, radix: 16);
    final hasAlpha = hex.length == 8;
    return OfdColor(
      ((number >> (hasAlpha ? 24 : 16)) & 0xff) / 255,
      ((number >> (hasAlpha ? 16 : 8)) & 0xff) / 255,
      ((number >> (hasAlpha ? 8 : 0)) & 0xff) / 255,
      overrideAlpha ?? (hasAlpha ? (number & 0xff) / 255 : 1.0),
    );
  }
  return null;
}

String? _colorSpaceType(String? colorSpace, Map<String, String> colorSpaces) {
  if (colorSpace == null || colorSpace.trim().isEmpty) return null;
  return colorSpaces[colorSpace.trim()] ?? colorSpace.trim();
}

Map<String, List<OfdPageObject>> _parseDocumentAnnotations(
  OfdArchiveReader reader,
  XmlElement documentRoot,
  String docBase,
  _ResourceBundle resources,
  List<String> warnings,
) {
  final annotsEl = _directChild(documentRoot, 'Annotations');
  final annotsLoc =
      _childText(documentRoot, 'Annotations') ?? _attr(annotsEl, 'BaseLoc');
  if (annotsLoc == null || annotsLoc.isEmpty) return const {};
  final manifestPath = reader.resolve(annotsLoc, base: docBase);
  if (manifestPath == null) return const {};
  final manifestBytes = reader.read(manifestPath);
  if (manifestBytes == null) return const {};

  final result = <String, List<OfdPageObject>>{};
  try {
    final root = _parseXml(manifestBytes).rootElement;
    final manifestBase = _dirname(manifestPath);
    for (final pageEl in _descendants(root, 'Page')) {
      final pageId = _attr(pageEl, 'PageID') ?? _attr(pageEl, 'ID');
      final fileLoc = _childText(pageEl, 'FileLoc') ?? _attr(pageEl, 'FileLoc');
      if (pageId == null || fileLoc == null) continue;
      final annotPath =
          reader.resolve(fileLoc, base: manifestBase) ??
          reader.resolve(fileLoc, base: docBase);
      if (annotPath == null) continue;
      final objs = _parseAnnotationFile(reader, annotPath, resources, warnings);
      if (objs.isNotEmpty) {
        result.putIfAbsent(pageId, () => []).addAll(objs);
      }
    }
  } catch (e) {
    warnings.add('文档注释索引解析失败：$annotsLoc ($e)');
  }
  return result;
}

List<OfdPageObject> _parsePageAnnotations(
  OfdArchiveReader reader,
  XmlElement pageElement,
  String basePath,
  _ResourceBundle resources,
  List<String> warnings,
) {
  final loc =
      _attr(_directChild(pageElement, 'Annotations'), 'BaseLoc') ??
      _attr(pageElement, 'Annotations');
  if (loc == null) return const [];
  final path = reader.resolve(loc, base: basePath);
  if (path == null) return const [];
  return _parseAnnotationFile(reader, path, resources, warnings);
}

List<OfdPageObject> _parseAnnotationFile(
  OfdArchiveReader reader,
  String path,
  _ResourceBundle resources,
  List<String> warnings,
) {
  final bytes = reader.read(path);
  if (bytes == null) return const [];
  try {
    final root = _parseXml(bytes).rootElement;
    final objects = <OfdPageObject>[];
    for (final appearance in _descendants(root, 'Appearance')) {
      final appBoundary = _parseBoundary(_attr(appearance, 'Boundary'));
      final children = _parseObjectChildren(appearance, resources, warnings);
      if (appBoundary != null &&
          (appBoundary.left != 0 || appBoundary.top != 0)) {
        objects.add(
          OfdCompositeObject(boundary: appBoundary, objects: children),
        );
      } else {
        objects.addAll(children);
      }
    }
    if (objects.isEmpty) {
      for (final element in root.descendants.whereType<XmlElement>()) {
        if (element.localName != 'PathObject' &&
            element.localName != 'ImageObject' &&
            element.localName != 'TextObject') {
          continue;
        }
        final object = _parseObject(element, resources, warnings);
        if (object != null) objects.add(object);
      }
    }
    return objects;
  } catch (e) {
    warnings.add('页面注释解析失败：$path ($e)');
    return const [];
  }
}

List<OfdOutlineNode> _parseOutlines(
  XmlElement documentRoot,
  List<OfdPage> pages,
) {
  final outline = _directChild(documentRoot, 'Outlines');
  if (outline == null) return const [];
  OfdOutlineNode parse(XmlElement element) {
    final actionsEl = _directChild(element, 'Actions');
    final destEl =
        (actionsEl == null ? null : _descendants(actionsEl, 'Dest').firstOrNull) ??
        _directChild(element, 'Dest');
    final pageRef =
        _attr(destEl, 'PageID') ??
        _attr(element, 'Dest') ??
        destEl?.innerText.trim();
    final pageIndex = _findPageIndex(pageRef, pages);
    return OfdOutlineNode(
      title:
          _attr(element, 'Title') ??
          _directChild(element, 'Title')?.innerText ??
          '',
      pageIndex: pageIndex,
      children: [
        for (final child in _children(element, 'OutlineElem')) parse(child),
      ],
    );
  }

  return [for (final item in _children(outline, 'OutlineElem')) parse(item)];
}

int? _findPageIndex(String? pageRef, List<OfdPage> pages) {
  if (pageRef == null || pageRef.isEmpty) return null;
  final trimmed = pageRef.trim();
  final direct = pages.indexWhere((page) => page.id == trimmed);
  if (direct >= 0) return direct;
  final number = int.tryParse(trimmed);
  if (number != null) {
    if (number > 0 && number <= pages.length) return number - 1;
    if (number == 0 && pages.isNotEmpty) return 0;
  }
  final match = RegExp(r'(\d+)$').firstMatch(trimmed);
  final suffix = match?.group(1);
  if (suffix != null) {
    final byId = pages.indexWhere((page) => page.id == suffix);
    if (byId >= 0) return byId;
  }
  return null;
}
