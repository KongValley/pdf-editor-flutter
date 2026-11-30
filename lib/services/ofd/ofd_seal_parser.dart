import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:xml/xml.dart';

import 'ofd_archive_parser.dart';
import 'ofd_models.dart';

class OfdSealParser {
  OfdSealParser._();

  static List<OfdSealInfo> parseSignatures({
    required OfdArchiveReader reader,
    required String signaturesPath,
    List<OfdPage> pages = const [],
    OfdNestedParser? nestedParser,
    List<String>? warnings,
  }) {
    final signaturesBytes = reader.read(signaturesPath);
    if (signaturesBytes == null) {
      warnings?.add('电子签章索引文件不存在：$signaturesPath');
      return const [];
    }
    final root = XmlDocument.parse(
      utf8.decode(signaturesBytes, allowMalformed: true),
    ).rootElement;
    final base = signaturesPath.contains('/')
        ? signaturesPath.substring(0, signaturesPath.lastIndexOf('/'))
        : '';
    final result = <OfdSealInfo>[];

    for (final entry in root.descendants.whereType<XmlElement>()) {
      if (entry.localName != 'Signature' || entry == root) continue;
      final loc =
          _attr(entry, 'BaseLoc') ??
          _text(entry, 'BaseLoc') ??
          _text(entry, 'SignatureFile');
      if (loc == null || loc.isEmpty) continue;
      final path = reader.resolve(loc, base: base);
      if (path == null) {
        warnings?.add('电子签章描述文件不存在：$loc');
        continue;
      }
      final xmlBytes = reader.read(path);
      if (xmlBytes == null) {
        warnings?.add('电子签章描述文件读取为空：$path');
        continue;
      }
      try {
        final signature = XmlDocument.parse(
          utf8.decode(xmlBytes, allowMalformed: true),
        ).rootElement;
        final sigDir = path.contains('/')
            ? path.substring(0, path.lastIndexOf('/'))
            : '';
        final signedValuePath =
            _text(signature, 'SignedValue') ??
            _attr(_element(signature, 'SignedValue'), 'BaseLoc');
        final signedValue = signedValuePath == null || signedValuePath.isEmpty
            ? null
            : reader.read(
                reader.resolve(signedValuePath, base: sigDir) ??
                    signedValuePath,
              );

        final providerEl = _element(signature, 'Provider');
        final xmlProvider =
            _attr(providerEl, 'ProviderName') ??
            _attr(providerEl, 'Company') ??
            _nonEmpty(providerEl?.innerText);

        final stamps = <OfdStampAnnot>[];
        for (final stampEl in _descendants(signature, 'StampAnnot')) {
          final boundary = _parseRect(
            _attr(stampEl, 'Boundary') ?? _text(stampEl, 'Boundary'),
          );
          if (boundary == null) continue;
          final clip = _parseRect(
            _attr(stampEl, 'Clip') ?? _text(stampEl, 'Clip'),
          );
          final rawPageRef =
              _attr(stampEl, 'PageRef') ?? _text(stampEl, 'PageRef');
          final pageIndex = _resolvePageIndex(rawPageRef, pages);
          stamps.add(
            OfdStampAnnot(
              pageRefId: rawPageRef,
              pageIndex: pageIndex,
              boundary: boundary,
              clip: clip,
            ),
          );
        }

        final pageNumbers = <int>{
          for (final s in stamps)
            if (s.pageNumber != null) s.pageNumber!,
        }.toList()..sort();

        final metadata = parseSignedValue(
          signedValue ?? Uint8List(0),
          nestedParser: nestedParser,
        );
        if (warnings != null && metadata.nestedOfdDoc != null) {
          warnings.addAll(metadata.nestedOfdDoc!.warnings);
        }

        result.add(
          OfdSealInfo(
            sealId:
                metadata.sealId ??
                _attr(entry, 'ID') ??
                _text(signature, 'SealID') ??
                'seal-${result.length + 1}',
            sealName:
                metadata.sealName ?? _text(signature, 'SealName') ?? '电子签章',
            signerName: metadata.signerName ?? _text(signature, 'SignerName'),
            providerName: metadata.providerName ?? xmlProvider,
            signTime:
                metadata.signTime ?? _parseTime(_text(signature, 'SignTime')),
            validFrom: metadata.validFrom,
            validTo: metadata.validTo,
            formatType:
                metadata.formatType ??
                _text(signature, 'SignatureMethod') ??
                'SES_Signature',
            pageNumbers: pageNumbers,
            stamps: stamps,
            rawNote: metadata.rawNote,
            pictureBytes: metadata.pictureBytes,
            nestedOfdDoc: metadata.nestedOfdDoc,
          ),
        );
      } catch (e) {
        // A broken signature must not prevent the document body from opening,
        // but we surface the failure so the user is not misled silently.
        warnings?.add('电子签章解析失败 ($path)：$e');
      }
    }
    return result;
  }

  /// Exposed for unit testing GM/T 0031 v1/v2 & v4 DER payloads directly.
  static OfdSealPayload parseSignedValue(
    Uint8List bytes, {
    OfdNestedParser? nestedParser,
  }) {
    if (bytes.isEmpty) {
      return const OfdSealPayload();
    }
    final structured = _tryParseStructuredSesSignature(
      bytes,
      nestedParser: nestedParser,
    );
    if (structured != null) return structured;

    final values = <String>[];
    final times = <DateTime>[];
    final imageCandidates = <Uint8List>[];
    final zipCandidates = <Uint8List>[];

    for (final tlv in _walkTlvs(bytes)) {
      if (_isStringTag(tlv.tag)) {
        final text = _decodeString(tlv.tag, tlv.value).trim();
        if (text.isNotEmpty) {
          final time = _parseTime(text);
          if (time != null) {
            times.add(time);
          } else {
            values.add(text);
          }
        }
      }
      if (tlv.tag == 0x04 || tlv.tag == 0x24) {
        if (_startsWith(tlv.value, const [0x50, 0x4b, 0x03, 0x04])) {
          // Exact OCTET STRING bounds prevent trailing DER signature bytes
          // from interfering with ZIP end-of-central-directory lookup.
          zipCandidates.add(tlv.value);
        } else {
          final nestedZipOffset = _indexOf(tlv.value, const [
            0x50,
            0x4b,
            0x03,
            0x04,
          ]);
          if (nestedZipOffset >= 0) {
            zipCandidates.add(
              Uint8List.fromList(tlv.value.sublist(nestedZipOffset)),
            );
          }
        }
        imageCandidates.addAll(_embeddedImages(tlv.value));
      }
    }

    if (imageCandidates.isEmpty) {
      imageCandidates.addAll(_embeddedImages(bytes));
    }
    if (zipCandidates.isEmpty) {
      final rawZip = _embeddedZip(bytes);
      if (rawZip != null) zipCandidates.add(rawZip);
    }

    OfdDocument? nested;
    final hasOfdHint = values.any((v) => v.toLowerCase() == 'ofd');
    if ((hasOfdHint || zipCandidates.isNotEmpty) && nestedParser != null) {
      for (final zip in zipCandidates) {
        try {
          final doc = nestedParser(zip);
          if (doc.pages.isNotEmpty) {
            nested = doc;
            break;
          }
        } catch (_) {}
      }
    }

    final image = _preferredImage(imageCandidates);
    final fields = _guessFields(values);
    final detectedFormat = nested != null
        ? 'ofd'
        : (image != null
              ? _detectImageFormat(image)
              : values.firstWhere(
                  (v) => v.toLowerCase().contains('ses_'),
                  orElse: () => 'SES_Signature',
                ));

    // In GM/T 0031 SES_Signature, timestamps typically appear in order:
    // createDate, validStart, validEnd (inside SES_SealInfo), and timeInfo
    // (signing time). When 3+ times exist, pick the latest/fourth as signTime
    // if present, or first if only one timestamp exists.
    DateTime? signTime;
    DateTime? validFrom;
    DateTime? validTo;
    if (times.length == 1) {
      signTime = times[0];
    } else if (times.length == 2) {
      validFrom = times[0];
      validTo = times[1];
    } else if (times.length == 3) {
      signTime = times[0];
      validFrom = times[1];
      validTo = times[2];
    } else if (times.length >= 4) {
      validFrom = times[1];
      validTo = times[2];
      signTime = times[3];
    }

    return OfdSealPayload(
      sealId: fields['sealId'],
      sealName: fields['sealName'],
      signerName: fields['signerName'],
      providerName: fields['providerName'],
      signTime: signTime,
      validFrom: validFrom,
      validTo: validTo,
      formatType: detectedFormat,
      pictureBytes: nested == null && image != null
          ? makeTransparentSealPng(image)
          : null,
      nestedOfdDoc: nested,
      rawNote: values.join(' | '),
    );
  }

  static OfdSealPayload? _tryParseStructuredSesSignature(
    Uint8List bytes, {
    OfdNestedParser? nestedParser,
  }) {
    final roots = _parseAsnNodes(bytes);
    if (roots.isEmpty) return null;
    final root = roots.first;
    if (root.tag != 0x30) return null;
    final toSign = root.children
        .where((node) => node.tag == 0x30)
        .firstWhere(_looksLikeTbsSign, orElse: _AsnNode.empty);
    if (toSign.children.isEmpty) return null;
    final eseal = _findEseal(toSign);
    if (eseal == null) return null;
    final header = _findHeader(eseal);
    final property = _findProperty(eseal);
    final picture = _findPicture(eseal);
    if (header == null || property == null || picture == null) return null;

    final propertyStrings = [
      for (final child in property.children)
        if (_isStringTag(child.tag))
          _decodeString(child.tag, child.value).trim(),
    ].where((value) => value.isNotEmpty).toList();
    final propertyTimes = [
      for (final child in property.children)
        if (_isStringTag(child.tag))
          _parseTime(_decodeString(child.tag, child.value)),
    ].whereType<DateTime>().toList();
    if (propertyStrings.isEmpty || propertyTimes.length < 3) return null;

    final headerStrings = [
      for (final child in header.children)
        if (_isStringTag(child.tag))
          _decodeString(child.tag, child.value).trim(),
    ].where((value) => value.isNotEmpty).toList();
    if (headerStrings.isEmpty) return null;
    final providerCandidates = headerStrings
        .where((value) => value != 'ES')
        .toList();
    final providerName = providerCandidates.length > 1
        ? providerCandidates[1]
        : providerCandidates.isEmpty
        ? null
        : providerCandidates.first;
    final sealId = _directStringAfterHeader(eseal, header);
    final timeInfo = _findSignTime(toSign, eseal);
    final pictureType = _pictureType(picture);
    final pictureBytes = _pictureData(picture);
    if (pictureType == null || pictureBytes == null || pictureBytes.isEmpty) {
      return null;
    }

    OfdDocument? nested;
    Uint8List? imageBytes;
    if (pictureType.toLowerCase() == 'ofd' ||
        _startsWith(pictureBytes, const [0x50, 0x4b, 0x03, 0x04])) {
      if (nestedParser != null) {
        try {
          final candidate = nestedParser(pictureBytes);
          if (candidate.pages.isNotEmpty) nested = candidate;
        } catch (_) {}
      }
    } else if (img.decodeImage(pictureBytes) != null) {
      imageBytes = makeTransparentSealPng(pictureBytes);
    } else {
      return null;
    }

    return OfdSealPayload(
      sealId: sealId,
      sealName: propertyStrings.first,
      providerName: providerName,
      signTime: timeInfo,
      validFrom: propertyTimes[1],
      validTo: propertyTimes[2],
      formatType: nested == null ? pictureType : 'ofd',
      pictureBytes: nested == null ? imageBytes : null,
      nestedOfdDoc: nested,
      rawNote: headerStrings.join(' | '),
    );
  }

  /// Converts opaque white / near-white low-chroma background pixels of a
  /// raster seal into transparent pixels so red/blue seals do not block text.
  static Uint8List makeTransparentSealPng(Uint8List bytes) {
    try {
      final decoded = img.decodeImage(bytes);
      if (decoded == null) return bytes;
      final rgba = decoded.convert(numChannels: 4);
      for (final pixel in rgba) {
        final r = pixel.r.toInt();
        final g = pixel.g.toInt();
        final b = pixel.b.toInt();
        final maxC = math.max(r, math.max(g, b));
        final minC = math.min(r, math.min(g, b));
        final nearWhite =
            r >= 240 && g >= 240 && b >= 240 && (maxC - minC) <= 18;
        if (nearWhite && pixel.a > 0) {
          pixel.a = 0;
        }
      }
      return Uint8List.fromList(img.encodePng(rgba));
    } catch (_) {
      return bytes;
    }
  }

  static String _detectImageFormat(Uint8List bytes) {
    if (_startsWith(bytes, const [0x89, 0x50, 0x4e, 0x47])) return 'png';
    if (_startsWith(bytes, const [0xff, 0xd8, 0xff])) return 'jpg';
    if (_startsWith(bytes, const [0x42, 0x4d])) return 'bmp';
    if (_startsWith(bytes, const [0x47, 0x49, 0x46])) return 'gif';
    return 'image';
  }

  static Uint8List? _preferredImage(List<Uint8List> candidates) {
    for (final format in [
      const [0x89, 0x50, 0x4e, 0x47],
      const [0xff, 0xd8, 0xff],
      const [0x42, 0x4d],
    ]) {
      for (final candidate in candidates) {
        if (_startsWith(candidate, format)) return candidate;
      }
    }
    return candidates.isEmpty ? null : candidates.first;
  }

  static Map<String, String> _guessFields(List<String> values) {
    const formatTokens = {
      'es',
      'ofd',
      'png',
      'jpg',
      'jpeg',
      'bmp',
      'gif',
      'svg',
    };
    final filtered = values
        .where((v) => !formatTokens.contains(v.toLowerCase()))
        .toList();
    final fields = <String, String>{};
    for (final value in filtered) {
      final lower = value.toLowerCase();
      if ((lower.contains('seal') || lower.startsWith('es')) &&
          fields['sealId'] == null &&
          !value.contains('章')) {
        fields['sealId'] = value;
      } else if (fields['sealName'] == null &&
          (value.contains('章') || value.contains('印') || value.contains('签'))) {
        fields['sealName'] = value;
      } else if (fields['providerName'] == null &&
          (lower.contains('provider') ||
              value.contains('服务商') ||
              value.contains('认证') ||
              value.contains('税务') ||
              value.contains('公司'))) {
        fields['providerName'] = value;
      } else if (fields['signerName'] == null &&
          (lower.contains('signer') ||
              lower.contains('esid') ||
              value.contains('签章人') ||
              value.contains('签名人'))) {
        fields['signerName'] = value;
      }
    }
    final remaining = filtered
        .where((v) => !fields.values.contains(v))
        .toList();
    final order = ['sealId', 'sealName', 'signerName', 'providerName'];
    var remIdx = 0;
    for (final key in order) {
      if (fields[key] == null && remIdx < remaining.length) {
        fields[key] = remaining[remIdx++];
      }
    }
    return fields;
  }

  static bool _isStringTag(int tag) =>
      tag == 0x0c || // UTF8String
      tag == 0x13 || // PrintableString
      tag == 0x14 || // TeletexString
      tag == 0x16 || // IA5String
      tag == 0x17 || // UTCTime
      tag == 0x18 || // GeneralizedTime
      tag == 0x1a || // VisibleString
      tag == 0x1e; // BMPString

  static String _decodeString(int tag, Uint8List bytes) {
    if (tag == 0x1e && bytes.length.isEven) {
      return String.fromCharCodes([
        for (var i = 0; i < bytes.length; i += 2)
          (bytes[i] << 8) | bytes[i + 1],
      ]);
    }
    final decoded = utf8.decode(bytes, allowMalformed: true);
    return decoded.trim().isNotEmpty
        ? decoded
        : latin1.decode(bytes, allowInvalid: true);
  }

  static List<_AsnNode> _parseAsnNodes(Uint8List bytes) {
    final nodes = <_AsnNode>[];
    var offset = 0;
    while (offset < bytes.length) {
      final parsed = _parseAsnNode(bytes, offset);
      if (parsed == null) break;
      nodes.add(parsed.node);
      offset = parsed.nextOffset;
    }
    return nodes;
  }

  static ({_AsnNode node, int nextOffset})? _parseAsnNode(
    Uint8List bytes,
    int offset,
  ) {
    if (offset + 2 > bytes.length) return null;
    final tag = bytes[offset++];
    if (tag & 0x1f == 0x1f) {
      while (offset < bytes.length && bytes[offset] & 0x80 != 0) {
        offset++;
      }
      if (offset >= bytes.length) return null;
      offset++;
    }
    final firstLength = bytes[offset++];
    var length = firstLength;
    if (firstLength & 0x80 != 0) {
      final lengthBytes = firstLength & 0x7f;
      if (lengthBytes == 0 ||
          lengthBytes > 4 ||
          offset + lengthBytes > bytes.length) {
        return null;
      }
      length = 0;
      for (var i = 0; i < lengthBytes; i++) {
        length = (length << 8) | bytes[offset++];
      }
    }
    if (offset + length > bytes.length) return null;
    final value = Uint8List.fromList(bytes.sublist(offset, offset + length));
    final children = (tag & 0x20) == 0
        ? const <_AsnNode>[]
        : _parseAsnNodes(value);
    return (
      node: _AsnNode(tag: tag, value: value, children: children),
      nextOffset: offset + length,
    );
  }

  static bool _looksLikeTbsSign(_AsnNode node) =>
      node.children.any((child) => _findEseal(child) != null);

  static _AsnNode? _findEseal(_AsnNode node) {
    if (node.tag == 0x30 &&
        _findHeader(node) != null &&
        _findProperty(node) != null &&
        _findPicture(node) != null) {
      return node;
    }
    for (final child in node.children) {
      final found = _findEseal(child);
      if (found != null) return found;
    }
    return null;
  }

  static _AsnNode? _findHeader(_AsnNode node) {
    for (final child in node.children.where((child) => child.tag == 0x30)) {
      final strings = [
        for (final item in child.children)
          if (_isStringTag(item.tag))
            _decodeString(item.tag, item.value).trim(),
      ];
      if (strings.any((value) => value == 'ES')) return child;
    }
    return null;
  }

  static _AsnNode? _findProperty(_AsnNode node) {
    for (final child in node.children.where((child) => child.tag == 0x30)) {
      final times = child.children.where(
        (item) =>
            _isStringTag(item.tag) &&
            _parseTime(_decodeString(item.tag, item.value)) != null,
      );
      if (times.length >= 3) return child;
    }
    return null;
  }

  static _AsnNode? _findPicture(_AsnNode node) {
    for (final child in node.children.where((child) => child.tag == 0x30)) {
      final type = _pictureType(child);
      final data = _pictureData(child);
      if (type != null && data != null) return child;
    }
    return null;
  }

  static String? _directStringAfterHeader(_AsnNode eseal, _AsnNode header) {
    var afterHeader = false;
    for (final child in eseal.children) {
      if (identical(child, header)) {
        afterHeader = true;
        continue;
      }
      if (afterHeader && _isStringTag(child.tag)) {
        final value = _decodeString(child.tag, child.value).trim();
        if (value.isNotEmpty) return value;
      }
    }
    return null;
  }

  static DateTime? _findSignTime(_AsnNode toSign, _AsnNode eseal) {
    var afterEseal = false;
    for (final child in toSign.children) {
      if (identical(child, eseal) || _containsNode(child, eseal)) {
        afterEseal = true;
        continue;
      }
      if (!afterEseal && child.tag == 0x30) continue;
      final time = _timeFromAsnNode(child);
      if (time != null) return time;
    }
    return null;
  }

  static bool _containsNode(_AsnNode root, _AsnNode target) {
    if (identical(root, target)) return true;
    for (final child in root.children) {
      if (_containsNode(child, target)) return true;
    }
    return false;
  }

  static DateTime? _timeFromAsnNode(_AsnNode node) {
    if (_isStringTag(node.tag)) {
      return _parseTime(_decodeString(node.tag, node.value));
    }
    if (node.tag == 0x03) {
      final text = utf8.decode(
        node.value.length > 1 ? node.value.sublist(1) : const [],
        allowMalformed: true,
      );
      return _parseTime(text);
    }
    if ((node.tag & 0x20) != 0) {
      for (final child in node.children) {
        final time = _timeFromAsnNode(child);
        if (time != null) return time;
      }
    }
    return null;
  }

  static String? _pictureType(_AsnNode picture) {
    const types = {'ofd', 'png', 'jpg', 'jpeg', 'bmp', 'gif'};
    for (final child in picture.children) {
      if (!_isStringTag(child.tag)) continue;
      final value = _decodeString(child.tag, child.value).trim().toLowerCase();
      if (types.contains(value)) return value;
    }
    return null;
  }

  static Uint8List? _pictureData(_AsnNode picture) {
    for (final child in picture.children) {
      if (child.tag == 0x04 || child.tag == 0x24) {
        return child.value;
      }
    }
    return null;
  }

  static Iterable<_Tlv> _walkTlvs(Uint8List bytes) sync* {
    var offset = 0;
    while (offset + 2 <= bytes.length) {
      final start = offset;
      final tag = bytes[offset++];
      if (tag & 0x1f == 0x1f) {
        while (offset < bytes.length && bytes[offset] & 0x80 != 0) {
          offset++;
        }
        if (offset < bytes.length) offset++;
      }
      if (offset >= bytes.length) break;
      final firstLength = bytes[offset++];
      var length = firstLength;
      if (firstLength & 0x80 != 0) {
        final lengthBytes = firstLength & 0x7f;
        if (lengthBytes == 0 ||
            lengthBytes > 4 ||
            offset + lengthBytes > bytes.length) {
          break;
        }
        length = 0;
        for (var i = 0; i < lengthBytes; i++) {
          length = (length << 8) | bytes[offset++];
        }
      }
      if (length < 0 || offset + length > bytes.length) break;
      final value = Uint8List.sublistView(bytes, offset, offset + length);
      final tlv = _Tlv(tag: tag, value: Uint8List.fromList(value));
      yield tlv;
      final isConstructed = (tag & 0x20) != 0;
      if (isConstructed) {
        yield* _walkTlvs(tlv.value);
      } else if (tag == 0x04 &&
          tlv.value.length > 4 &&
          tlv.value[0] == 0x30 &&
          !_looksLikeX509Certificate(tlv.value)) {
        // GM/T 0031 sometimes wraps inner SESeal DER inside an OCTET STRING.
        yield* _walkTlvs(tlv.value);
      }
      offset += length;
      if (offset <= start) break;
    }
  }

  static List<Uint8List> _embeddedImages(Uint8List bytes) {
    final result = <Uint8List>[];
    for (final signature in [
      const [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a],
      const [0xff, 0xd8, 0xff],
    ]) {
      var offset = _indexOf(bytes, signature);
      while (offset >= 0) {
        final end = _guessBinaryEnd(bytes, offset, signature);
        if (end > offset) {
          final candidate = Uint8List.fromList(bytes.sublist(offset, end));
          if (img.decodeImage(candidate) != null) result.add(candidate);
        }
        offset = _indexOf(bytes, signature, offset + signature.length);
      }
    }
    var offset = _indexOf(bytes, const [0x42, 0x4d]);
    while (offset >= 0) {
      final candidate = _validatedBmp(bytes, offset);
      if (candidate != null && img.decodeImage(candidate) != null) {
        result.add(candidate);
      }
      offset = _indexOf(bytes, const [0x42, 0x4d], offset + 2);
    }
    return result;
  }

  static Uint8List? _validatedBmp(Uint8List bytes, int offset) {
    if (offset + 18 > bytes.length ||
        bytes[offset] != 0x42 ||
        bytes[offset + 1] != 0x4d) {
      return null;
    }
    final fileSize = _u32le(bytes, offset + 2);
    if (fileSize < 26 || fileSize > bytes.length - offset) return null;
    if (bytes[offset + 6] != 0 ||
        bytes[offset + 7] != 0 ||
        bytes[offset + 8] != 0 ||
        bytes[offset + 9] != 0) {
      return null;
    }
    final pixelOffset = _u32le(bytes, offset + 10);
    if (pixelOffset < 14 || pixelOffset >= fileSize) return null;
    final dibSize = _u32le(bytes, offset + 14);
    if (![12, 40, 52, 56, 108, 124].contains(dibSize)) return null;
    return Uint8List.fromList(bytes.sublist(offset, offset + fileSize));
  }

  static int _u32le(Uint8List bytes, int offset) =>
      bytes[offset] |
      (bytes[offset + 1] << 8) |
      (bytes[offset + 2] << 16) |
      (bytes[offset + 3] << 24);

  static bool _looksLikeX509Certificate(Uint8List bytes) {
    const oidMarkers = [
      [0x55, 0x04, 0x03],
      [0x55, 0x04, 0x06],
      [0x55, 0x04, 0x0a],
    ];
    return oidMarkers.any((marker) => _indexOf(bytes, marker) >= 0);
  }

  static Uint8List? _embeddedZip(Uint8List bytes) {
    final offset = _indexOf(bytes, const [0x50, 0x4b, 0x03, 0x04]);
    if (offset < 0) return null;
    // Try to locate EOCD (PK\x05\x06) to slice cleanly without trailing DER.
    final eocd = _lastIndexOf(bytes, const [0x50, 0x4b, 0x05, 0x06], offset);
    if (eocd >= offset && eocd + 22 <= bytes.length) {
      final commentLen = bytes[eocd + 20] | (bytes[eocd + 21] << 8);
      final end = math.min(bytes.length, eocd + 22 + commentLen);
      return Uint8List.fromList(bytes.sublist(offset, end));
    }
    return Uint8List.fromList(bytes.sublist(offset));
  }

  static int _guessBinaryEnd(Uint8List bytes, int offset, List<int> signature) {
    if (signature.length == 8 && offset + 24 <= bytes.length) {
      const endMarker = [0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82];
      final end = _indexOf(bytes, endMarker, offset + signature.length);
      if (end >= 0) return (end + endMarker.length).clamp(offset, bytes.length);
    }
    return bytes.length;
  }

  static DateTime? _parseTime(String? value) {
    if (value == null || value.trim().isEmpty) return null;
    final text = value.trim();
    // GeneralizedTime: YYYYMMDDHHMMSS(Z|+0800)?
    final genMatch = RegExp(
      r'^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})(?:\.\d+)?(Z|[+-]\d{4})?$',
    ).firstMatch(text);
    if (genMatch != null) {
      final tz = genMatch.group(7) ?? 'Z';
      return DateTime.tryParse(
        '${genMatch[1]}-${genMatch[2]}-${genMatch[3]}'
        'T${genMatch[4]}:${genMatch[5]}:${genMatch[6]}$tz',
      );
    }
    // UTCTime: YYMMDDHHMMSSZ
    final utcMatch = RegExp(r'^(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})Z$')
        .firstMatch(text);
    if (utcMatch != null) {
      final yy = int.parse(utcMatch[1]!);
      final yyyy = yy >= 50 ? 1900 + yy : 2000 + yy;
      return DateTime.tryParse(
        '$yyyy-${utcMatch[2]}-${utcMatch[3]}'
        'T${utcMatch[4]}:${utcMatch[5]}:${utcMatch[6]}Z',
      );
    }
    if (text.contains('-') || text.contains('/')) {
      return DateTime.tryParse(text.replaceAll('/', '-'));
    }
    return null;
  }

  static int? _resolvePageIndex(String? rawPageRef, List<OfdPage> pages) {
    if (rawPageRef == null || rawPageRef.trim().isEmpty) return null;
    final trimmed = rawPageRef.trim();
    final byId = pages.indexWhere((p) => p.id == trimmed);
    if (byId >= 0) return byId;
    final numeric =
        int.tryParse(trimmed) ??
        int.tryParse(RegExp(r'(\d+)$').firstMatch(trimmed)?.group(1) ?? '');
    if (numeric == null) return null;
    if (pages.isEmpty) return numeric > 0 ? numeric - 1 : 0;
    if (numeric >= 1 && numeric <= pages.length) return numeric - 1;
    if (numeric == 0) return 0;
    return null;
  }

  static XmlElement? _element(XmlNode? node, String name) {
    if (node is XmlElement && node.localName == name) return node;
    for (final child
        in node?.children.whereType<XmlElement>() ?? const <XmlElement>[]) {
      final found = _element(child, name);
      if (found != null) return found;
    }
    return null;
  }

  static Iterable<XmlElement> _descendants(XmlNode? node, String name) sync* {
    if (node == null) return;
    for (final child in node.children.whereType<XmlElement>()) {
      if (child.localName == name) yield child;
      yield* _descendants(child, name);
    }
  }

  static String? _nonEmpty(String? text) {
    final trimmed = text?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  static String? _text(XmlNode? node, String name) =>
      _nonEmpty(_element(node, name)?.innerText);

  static String? _attr(XmlElement? node, String name) {
    if (node == null) return null;
    for (final attr in node.attributes) {
      if (attr.localName == name) return attr.value;
    }
    return null;
  }

  static OfdRect? _parseRect(String? value) {
    if (value == null) return null;
    final numbers = value
        .trim()
        .split(RegExp(r'[\s,]+'))
        .map(double.tryParse)
        .whereType<double>()
        .toList();
    return numbers.length < 4
        ? null
        : OfdRect(numbers[0], numbers[1], numbers[2], numbers[3]);
  }

  static bool _startsWith(Uint8List bytes, List<int> prefix) {
    if (bytes.length < prefix.length) return false;
    for (var i = 0; i < prefix.length; i++) {
      if (bytes[i] != prefix[i]) return false;
    }
    return true;
  }

  static int _indexOf(Uint8List bytes, List<int> needle, [int start = 0]) {
    for (var i = start; i + needle.length <= bytes.length; i++) {
      var found = true;
      for (var j = 0; j < needle.length; j++) {
        if (bytes[i + j] != needle[j]) {
          found = false;
          break;
        }
      }
      if (found) return i;
    }
    return -1;
  }

  static int _lastIndexOf(Uint8List bytes, List<int> needle, int minIndex) {
    for (var i = bytes.length - needle.length; i >= minIndex; i--) {
      var found = true;
      for (var j = 0; j < needle.length; j++) {
        if (bytes[i + j] != needle[j]) {
          found = false;
          break;
        }
      }
      if (found) return i;
    }
    return -1;
  }
}

class _Tlv {
  const _Tlv({required this.tag, required this.value});
  final int tag;
  final Uint8List value;
}

class _AsnNode {
  const _AsnNode({
    required this.tag,
    required this.value,
    required this.children,
  });

  factory _AsnNode.empty() =>
      _AsnNode(tag: 0, value: Uint8List(0), children: const []);

  final int tag;
  final Uint8List value;
  final List<_AsnNode> children;
}

class OfdSealPayload {
  const OfdSealPayload({
    this.sealId,
    this.sealName,
    this.signerName,
    this.providerName,
    this.signTime,
    this.validFrom,
    this.validTo,
    this.formatType,
    this.pictureBytes,
    this.nestedOfdDoc,
    this.rawNote,
  });

  final String? sealId;
  final String? sealName;
  final String? signerName;
  final String? providerName;
  final DateTime? signTime;
  final DateTime? validFrom;
  final DateTime? validTo;
  final String? formatType;
  final Uint8List? pictureBytes;
  final OfdDocument? nestedOfdDoc;
  final String? rawNote;
}
