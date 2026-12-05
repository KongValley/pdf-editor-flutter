import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'recent_and_log_service.dart';

class ImageToPdfResult {
  const ImageToPdfResult({
    required this.ok,
    this.savedPath,
    this.pageCount = 0,
    this.failedFiles = const [],
    this.error,
  });

  final bool ok;
  final String? savedPath;
  final int pageCount;
  final List<String> failedFiles;
  final String? error;
}

class ImageToPdfService {
  ImageToPdfService._();

  static const int maxImages = 200;

  static const List<String> supportedExtensions = [
    'png',
    'jpg',
    'jpeg',
    'webp',
    'bmp',
    'gif',
    'tif',
    'tiff',
  ];

  static bool isSupportedImageHeader(Uint8List bytes) {
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return true; // PNG
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return true; // JPEG
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return true; // WebP
    }
    if (bytes.length >= 2 && bytes[0] == 0x42 && bytes[1] == 0x4D) {
      return true; // BMP
    }
    if (bytes.length >= 4 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x38) {
      return true; // GIF
    }
    if (bytes.length >= 4 &&
        ((bytes[0] == 0x49 &&
                bytes[1] == 0x49 &&
                bytes[2] == 0x2A &&
                bytes[3] == 0x00) ||
            (bytes[0] == 0x4D &&
                bytes[1] == 0x4D &&
                bytes[2] == 0x00 &&
                bytes[3] == 0x2A))) {
      return true; // TIFF
    }
    return false;
  }

  static Future<ImageToPdfResult> convert({
    required List<String> imagePaths,
    required String targetPath,
    required bool useA4,
    int? jpegQuality,
    int? maxLongEdgePx,
    double a4MarginPt = 16.0,
    void Function(int done, int total, String fileName)? onProgress,
  }) async {
    if (imagePaths.isEmpty) {
      return const ImageToPdfResult(ok: false, error: '请至少选择一张图片');
    }
    if (imagePaths.length > maxImages) {
      return const ImageToPdfResult(
        ok: false,
        error: '单次最多支持合并 $maxImages 张图片，请分批处理',
      );
    }

    final doc = pw.Document();
    final failed = <String>[];
    var added = 0;

    for (var i = 0; i < imagePaths.length; i++) {
      final path = imagePaths[i];
      final name = p.basename(path);
      onProgress?.call(i, imagePaths.length, name);

      try {
        final bytes = await File(path).readAsBytes();
        if (!isSupportedImageHeader(bytes)) {
          failed.add('$name（仅支持 PNG/JPEG/WebP/BMP/GIF/TIFF）');
          continue;
        }
        final prepared = await compute(
          _prepareImageForPdfSync,
          (
            bytes: bytes,
            jpegQuality: jpegQuality,
            maxLongEdgePx: maxLongEdgePx,
          ),
        );
        if (prepared == null) {
          failed.add('$name（图片解码失败）');
          continue;
        }
        final pwImg = pw.MemoryImage(prepared.bytes);
        if (!useA4) {
          // 96 DPI 像素换算成 pt（72 / 96 = 0.75），铺满整页无白边
          final pageW = prepared.width * 72.0 / 96.0;
          final pageH = prepared.height * 72.0 / 96.0;
          doc.addPage(
            pw.Page(
              pageFormat: PdfPageFormat(pageW, pageH, marginAll: 0),
              build: (_) => pw.FullPage(
                ignoreMargins: true,
                child: pw.Image(pwImg, fit: pw.BoxFit.fill),
              ),
            ),
          );
        } else {
          final landscape = prepared.width > prepared.height;
          final format = landscape
              ? PdfPageFormat.a4.landscape
              : PdfPageFormat.a4;
          doc.addPage(
            pw.Page(
              pageFormat: format,
              margin: pw.EdgeInsets.all(a4MarginPt.clamp(0.0, 72.0)),
              build: (_) => pw.Center(
                child: pw.Image(pwImg, fit: pw.BoxFit.contain),
              ),
            ),
          );
        }
        added++;
      } catch (e) {
        failed.add('$name（$e）');
      }
      onProgress?.call(i + 1, imagePaths.length, name);
    }

    if (added == 0) {
      return ImageToPdfResult(
        ok: false,
        failedFiles: failed,
        error: '没有可转换的有效图片',
      );
    }

    final outBytes = await doc.save();
    await AppDataService.atomicWriteBytes(targetPath, outBytes);
    return ImageToPdfResult(
      ok: true,
      savedPath: targetPath,
      pageCount: added,
      failedFiles: failed,
    );
  }

  static ({Uint8List bytes, int width, int height})? _prepareImageForPdfSync(
    ({Uint8List bytes, int? jpegQuality, int? maxLongEdgePx}) msg,
  ) {
    final decoded = img.decodeImage(msg.bytes);
    if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
      return null;
    }
    var target = decoded;
    final maxEdge = msg.maxLongEdgePx;
    if (maxEdge != null &&
        maxEdge >= 200 &&
        math.max(decoded.width, decoded.height) > maxEdge) {
      final scale = maxEdge / math.max(decoded.width, decoded.height);
      target = img.copyResize(
        decoded,
        width: math.max(1, (decoded.width * scale).round()),
        height: math.max(1, (decoded.height * scale).round()),
        interpolation: img.Interpolation.linear,
      );
    }
    final isPngOrJpg = (msg.bytes.length >= 4 &&
            msg.bytes[0] == 0x89 &&
            msg.bytes[1] == 0x50) ||
        (msg.bytes.length >= 3 && msg.bytes[0] == 0xFF && msg.bytes[1] == 0xD8);
    if (isPngOrJpg && target == decoded && msg.jpegQuality == null) {
      return (bytes: msg.bytes, width: decoded.width, height: decoded.height);
    }
    if (msg.jpegQuality != null) {
      final jpg = Uint8List.fromList(
        img.encodeJpg(target, quality: msg.jpegQuality!.clamp(30, 95)),
      );
      return (bytes: jpg, width: target.width, height: target.height);
    }
    final png = Uint8List.fromList(img.encodePng(target));
    return (bytes: png, width: target.width, height: target.height);
  }
}
