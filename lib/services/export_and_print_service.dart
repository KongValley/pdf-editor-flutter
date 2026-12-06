import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../models/annotation_model.dart';
import '../models/document_models.dart';
import '../rendering/annotation_painter.dart';
import '../services/native_bridge.dart';
import '../services/pdf_engine_service.dart';
import '../services/recent_and_log_service.dart';

class ExportImagesResult {
  const ExportImagesResult({
    required this.ok,
    this.savedPaths = const [],
    this.error,
    this.downscalePercent,
  });

  final bool ok;
  final List<String> savedPaths;
  final String? error;
  final int? downscalePercent;
}

class ExportAndPrintService {
  ExportAndPrintService._();

  static const int _maxLongSide = 65535;
  static const int _longImageBudgetBytes = 256 * 1024 * 1024;

  static Future<ui.Image> _bgraToUiImage(
      Uint8List bgra, int width, int height) {
    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      bgra,
      width,
      height,
      ui.PixelFormat.bgra8888,
      completer.complete,
    );
    return completer.future;
  }

  /// 渲染单页（含可选批注）并输出编码后的 PNG 字节及像素尺寸
  static Future<({Uint8List pngBytes, int width, int height})?>
      renderPagePng({
    required String filePath,
    required int pageIndex,
    required double scale,
    required int viewRotationDeg,
    required int pageRotationDeg,
    required double pageDisplayWidthPt,
    required double pageDisplayHeightPt,
    required bool includeAnnotations,
    required List<PdfAnnotationItem> pageAnnotations,
    required Map<String, ui.Image> loadedImages,
    String? password,
  }) async {
    final rotSteps = ((viewRotationDeg ~/ 90) % 4 + 4) % 4;
    final rendered = await PdfEngineService.renderPageBgra(
      filePath: filePath,
      pageIndexZeroBased: pageIndex,
      maxSideOrScale: scale,
      byScale: true,
      rotationSteps: rotSteps,
      includePdfAnnotations: includeAnnotations,
      skipPdEditorAnnots: includeAnnotations,
      password: password,
    );
    if (rendered == null) return null;

    final baseImg =
        await _bgraToUiImage(rendered.bgra, rendered.width, rendered.height);
    try {
      if (!includeAnnotations || pageAnnotations.isEmpty) {
        final byteData =
            await baseImg.toByteData(format: ui.ImageByteFormat.png);
        if (byteData == null) return null;
        return (
          pngBytes: byteData.buffer.asUint8List(),
          width: rendered.width,
          height: rendered.height,
        );
      }

      final pageRotSteps = ((pageRotationDeg ~/ 90) % 4 + 4) % 4;
      final rawWidthPt =
          pageRotSteps.isOdd ? pageDisplayHeightPt : pageDisplayWidthPt;
      final rawHeightPt =
          pageRotSteps.isOdd ? pageDisplayWidthPt : pageDisplayHeightPt;
      final totalRotDeg = (pageRotationDeg + viewRotationDeg) % 360;

      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawImage(baseImg, Offset.zero, Paint());
      final transform = PdfScreenTransform(
        rawWidthPt: rawWidthPt,
        rawHeightPt: rawHeightPt,
        scale: scale,
        viewRotationDeg: totalRotDeg,
      );
      for (final ann in pageAnnotations) {
        paintAnnotationOnCanvas(
          canvas: canvas,
          transform: transform,
          ann: ann,
          loadedImages: loadedImages,
        );
      }
      final picture = recorder.endRecording();
      final composed =
          await picture.toImage(rendered.width, rendered.height);
      picture.dispose();
      try {
        final byteData =
            await composed.toByteData(format: ui.ImageByteFormat.png);
        if (byteData == null) return null;
        return (
          pngBytes: byteData.buffer.asUint8List(),
          width: rendered.width,
          height: rendered.height,
        );
      } finally {
        composed.dispose();
      }
    } finally {
      baseImg.dispose();
    }
  }

  /// 渲染单页带批注合成的原始 BGRA 字节（给 Win32 GDI 原生打印）
  static Future<({Uint8List bgra, int width, int height})?>
      renderPageBgraWithAnnotations({
    required String filePath,
    required int pageIndex,
    required double scale,
    required int viewRotationDeg,
    required int pageRotationDeg,
    required double pageDisplayWidthPt,
    required double pageDisplayHeightPt,
    required bool includeAnnotations,
    required List<PdfAnnotationItem> pageAnnotations,
    required Map<String, ui.Image> loadedImages,
    String? password,
  }) async {
    final rotSteps = ((viewRotationDeg ~/ 90) % 4 + 4) % 4;
    final rendered = await PdfEngineService.renderPageBgra(
      filePath: filePath,
      pageIndexZeroBased: pageIndex,
      maxSideOrScale: scale,
      byScale: true,
      rotationSteps: rotSteps,
      includePdfAnnotations: includeAnnotations,
      skipPdEditorAnnots: includeAnnotations,
      password: password,
    );
    if (rendered == null) return null;
    if (!includeAnnotations || pageAnnotations.isEmpty) {
      return rendered;
    }

    final baseImg =
        await _bgraToUiImage(rendered.bgra, rendered.width, rendered.height);
    try {
      final pageRotSteps = ((pageRotationDeg ~/ 90) % 4 + 4) % 4;
      final rawWidthPt =
          pageRotSteps.isOdd ? pageDisplayHeightPt : pageDisplayWidthPt;
      final rawHeightPt =
          pageRotSteps.isOdd ? pageDisplayWidthPt : pageDisplayHeightPt;
      final totalRotDeg = (pageRotationDeg + viewRotationDeg) % 360;

      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawImage(baseImg, Offset.zero, Paint());
      final transform = PdfScreenTransform(
        rawWidthPt: rawWidthPt,
        rawHeightPt: rawHeightPt,
        scale: scale,
        viewRotationDeg: totalRotDeg,
      );
      for (final ann in pageAnnotations) {
        paintAnnotationOnCanvas(
          canvas: canvas,
          transform: transform,
          ann: ann,
          loadedImages: loadedImages,
        );
      }
      final picture = recorder.endRecording();
      final composed =
          await picture.toImage(rendered.width, rendered.height);
      picture.dispose();
      try {
        final byteData =
            await composed.toByteData(format: ui.ImageByteFormat.rawRgba);
        if (byteData == null) return null;
        final rgba = byteData.buffer.asUint8List();
        // RGBA -> BGRA（StretchDIBits BI_RGB 32bpp 需要 BGRA）
        final bgra = Uint8List(rgba.length);
        for (var i = 0; i < rgba.length; i += 4) {
          bgra[i] = rgba[i + 2];
          bgra[i + 1] = rgba[i + 1];
          bgra[i + 2] = rgba[i];
          bgra[i + 3] = rgba[i + 3];
        }
        return (bgra: bgra, width: rendered.width, height: rendered.height);
      } finally {
        composed.dispose();
      }
    } finally {
      baseImg.dispose();
    }
  }

  /// 逐页导出多张图片（PNG 或 JPG，支持自定义 DPI）
  static Future<ExportImagesResult> exportEachImages({
    required String filePath,
    required String targetDir,
    required String stem,
    required List<int> pagesZeroBased,
    required List<({double w, double h})> pageSizes,
    required List<int> pageRotations,
    required int viewRotationDeg,
    required bool includeAnnotations,
    required List<PdfAnnotationItem> allAnnotations,
    required Map<String, ui.Image> loadedImages,
    double dpi = 144.0,
    bool asJpeg = false,
    int jpegQuality = 90,
    String? password,
    void Function(int done, int total)? onProgress,
  }) async {
    final written = <String>[];
    final dir = Directory(targetDir);
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final renderScale = (dpi / 72.0).clamp(0.5, 10.0);
    final ext = asJpeg ? 'jpg' : 'png';

    for (var i = 0; i < pagesZeroBased.length; i++) {
      final pi = pagesZeroBased[i];
      onProgress?.call(i, pagesZeroBased.length);
      final sz = pageSizes[pi];
      final pageRot = pi < pageRotations.length ? pageRotations[pi] : 0;
      final pageAnnots =
          allAnnotations.where((a) => a.page == pi).toList(growable: false);
      final res = await renderPagePng(
        filePath: filePath,
        pageIndex: pi,
        scale: renderScale,
        viewRotationDeg: viewRotationDeg,
        pageRotationDeg: pageRot,
        pageDisplayWidthPt: sz.w,
        pageDisplayHeightPt: sz.h,
        includeAnnotations: includeAnnotations,
        pageAnnotations: pageAnnots,
        loadedImages: loadedImages,
        password: password,
      );
      if (res == null) {
        return ExportImagesResult(
          ok: false,
          savedPaths: written,
          error: '第 ${pi + 1} 页渲染失败',
        );
      }
      var outBytes = res.pngBytes;
      if (asJpeg) {
        outBytes = await Isolate.run(() {
          final decoded = img.decodePng(res.pngBytes);
          if (decoded == null) return res.pngBytes;
          return Uint8List.fromList(
            img.encodeJpg(decoded, quality: jpegQuality.clamp(40, 100)),
          );
        });
      }
      final outPath =
          PdfEngineService.uniquePath(targetDir, '$stem-p${pi + 1}.$ext');
      await AppDataService.atomicWriteBytes(outPath, outBytes);
      written.add(outPath);
      onProgress?.call(i + 1, pagesZeroBased.length);
    }
    return ExportImagesResult(ok: true, savedPaths: written);
  }

  /// 逐页导出多张 PNG 到指定目录
  static Future<ExportImagesResult> exportEachPng({
    required String filePath,
    required String targetDir,
    required String stem,
    required List<int> pagesZeroBased,
    required List<({double w, double h})> pageSizes,
    required List<int> pageRotations,
    required int viewRotationDeg,
    required bool includeAnnotations,
    required List<PdfAnnotationItem> allAnnotations,
    required Map<String, ui.Image> loadedImages,
    double dpi = 144.0,
    String? password,
    void Function(int done, int total)? onProgress,
  }) =>
      exportEachImages(
        filePath: filePath,
        targetDir: targetDir,
        stem: stem,
        pagesZeroBased: pagesZeroBased,
        pageSizes: pageSizes,
        pageRotations: pageRotations,
        viewRotationDeg: viewRotationDeg,
        includeAnnotations: includeAnnotations,
        allAnnotations: allAnnotations,
        loadedImages: loadedImages,
        dpi: dpi,
        asJpeg: false,
        password: password,
        onProgress: onProgress,
      );

  /// 导出拼接长图（支持纵向/横向 + 自定义 DPI + 自动内存降档）
  static Future<ExportImagesResult> exportLongPng({
    required String filePath,
    required String targetPath,
    required List<int> pagesZeroBased,
    required List<({double w, double h})> pageSizes,
    required List<int> pageRotations,
    required int viewRotationDeg,
    required bool vertical,
    required bool includeAnnotations,
    required List<PdfAnnotationItem> allAnnotations,
    required Map<String, ui.Image> loadedImages,
    double dpi = 144.0,
    String? password,
    void Function(int done, int total)? onProgress,
  }) async {
    if (pagesZeroBased.isEmpty) {
      return const ExportImagesResult(ok: false, error: '未选择页面');
    }
    final requestedScale = (dpi / 72.0).clamp(0.5, 10.0);
    final rotSteps = ((viewRotationDeg ~/ 90) % 4 + 4) % 4;
    var totalSpanPt = 0.0;
    var maxCrossPt = 0.0;
    for (final pi in pagesZeroBased) {
      final sz = pageSizes[pi];
      final dispW = rotSteps.isOdd ? sz.h : sz.w;
      final dispH = rotSteps.isOdd ? sz.w : sz.h;
      totalSpanPt += vertical ? dispH : dispW;
      maxCrossPt = math.max(maxCrossPt, vertical ? dispW : dispH);
    }

    double chosenScale = 0;
    for (var s = requestedScale; s >= 0.25; s /= 2.0) {
      final span = totalSpanPt * s;
      final other = maxCrossPt * s;
      if (span <= _maxLongSide &&
          other <= _maxLongSide &&
          span * other * 4 <= _longImageBudgetBytes) {
        chosenScale = s;
        break;
      }
    }
    if (chosenScale == 0) {
      return const ExportImagesResult(
        ok: false,
        error: '长图超出 $_maxLongSide 像素或内存上限，请缩小页码范围',
      );
    }

    final pageImages = <ui.Image>[];
    try {
      for (var i = 0; i < pagesZeroBased.length; i++) {
        final pi = pagesZeroBased[i];
        onProgress?.call(i, pagesZeroBased.length);
        final sz = pageSizes[pi];
        final pageRot = pi < pageRotations.length ? pageRotations[pi] : 0;
        final pageAnnots =
            allAnnotations.where((a) => a.page == pi).toList(growable: false);
        final png = await renderPagePng(
          filePath: filePath,
          pageIndex: pi,
          scale: chosenScale,
          viewRotationDeg: viewRotationDeg,
          pageRotationDeg: pageRot,
          pageDisplayWidthPt: sz.w,
          pageDisplayHeightPt: sz.h,
          includeAnnotations: includeAnnotations,
          pageAnnotations: pageAnnots,
          loadedImages: loadedImages,
          password: password,
        );
        if (png == null) {
          return ExportImagesResult(ok: false, error: '第 ${pi + 1} 页渲染失败');
        }
        final codec = await ui.instantiateImageCodec(png.pngBytes);
        final frame = await codec.getNextFrame();
        pageImages.add(frame.image);
        codec.dispose();
      }

      final totalW = vertical
          ? pageImages.fold<int>(0, (m, im) => math.max(m, im.width))
          : pageImages.fold<int>(0, (s, im) => s + im.width);
      final totalH = vertical
          ? pageImages.fold<int>(0, (s, im) => s + im.height)
          : pageImages.fold<int>(0, (m, im) => math.max(m, im.height));
      if (totalW > _maxLongSide || totalH > _maxLongSide) {
        return const ExportImagesResult(
          ok: false,
          error: '长图尺寸超出 $_maxLongSide 像素上限，请缩小页码范围',
        );
      }

      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawRect(
        Rect.fromLTWH(0, 0, totalW.toDouble(), totalH.toDouble()),
        Paint()..color = Colors.white,
      );
      var offset = 0.0;
      for (final im in pageImages) {
        final dx = vertical ? (totalW - im.width) / 2.0 : offset;
        final dy = vertical ? offset : (totalH - im.height) / 2.0;
        canvas.drawImage(im, Offset(dx, dy), Paint());
        offset += vertical ? im.height : im.width;
      }
      final picture = recorder.endRecording();
      final stitched = await picture.toImage(totalW, totalH);
      picture.dispose();
      try {
        final bytes =
            await stitched.toByteData(format: ui.ImageByteFormat.png);
        if (bytes == null) {
          return const ExportImagesResult(ok: false, error: '长图编码失败');
        }
        await AppDataService.atomicWriteBytes(
          targetPath,
          bytes.buffer.asUint8List(),
        );
        return ExportImagesResult(
          ok: true,
          savedPaths: [targetPath],
          downscalePercent:
              chosenScale < 2.0 ? (chosenScale * 100).round() : null,
        );
      } finally {
        stitched.dispose();
      }
    } finally {
      for (final im in pageImages) {
        im.dispose();
      }
    }
  }

  static Future<NativePrintResult> _printPagesAndroid({
    required String filePath,
    required String jobName,
    required List<int> pagesZeroBased,
    required bool includeAnnotations,
    required List<PdfAnnotationItem> allAnnotations,
    required Map<String, Uint8List> resolvedImages,
    String? password,
    void Function(int done, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() ?? false) {
      return const NativePrintResult(ok: false, canceled: true);
    }
    onProgress?.call(0, pagesZeroBased.length);
    final tmpDir = Directory(
      p.join(
        Directory.systemTemp.path,
        'pdf_ed_android_print_${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    tmpDir.createSync(recursive: true);
    try {
      final tmpPdf = p.join(tmpDir.path, 'print_job.pdf');
      final res = await PdfEngineService.exportPdfPages(
        sourcePath: filePath,
        targetPath: tmpPdf,
        pagesZeroBased: pagesZeroBased,
        includeAnnotations: includeAnnotations,
        annotations: allAnnotations,
        password: password,
        resolvedImages: resolvedImages,
      );
      if (isCancelled?.call() ?? false) {
        return const NativePrintResult(ok: false, canceled: true);
      }
      if (!res.ok) {
        return NativePrintResult(
          ok: false,
          error: res.error ?? '生成待打印 PDF 失败',
        );
      }
      onProgress?.call(pagesZeroBased.length, pagesZeroBased.length);
      return await NativeBridge.printPdfFile(
        filePath: tmpPdf,
        jobName: jobName,
        pageCount: pagesZeroBased.length,
      );
    } finally {
      await tmpDir.delete(recursive: true).catchError((_) => tmpDir);
    }
  }

  /// 流式分页 GDI 打印（桌面端弹窗流式发送，Android 通过 PrintManager 打印）
  static Future<NativePrintResult> printPages({
    required String filePath,
    required String jobName,
    required List<int> pagesZeroBased,
    required List<({double w, double h})> pageSizes,
    required List<int> pageRotations,
    required int viewRotationDeg,
    required PrintQuality quality,
    required bool includeAnnotations,
    required List<PdfAnnotationItem> allAnnotations,
    required Map<String, ui.Image> loadedImages,
    Map<String, Uint8List> resolvedImages = const {},
    String? password,
    void Function(int done, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (pagesZeroBased.isEmpty) {
      return const NativePrintResult(ok: false, error: '没有可打印的页面');
    }
    if (Platform.isAndroid) {
      return _printPagesAndroid(
        filePath: filePath,
        jobName: jobName,
        pagesZeroBased: pagesZeroBased,
        includeAnnotations: includeAnnotations,
        allAnnotations: allAnnotations,
        resolvedImages: resolvedImages,
        password: password,
        onProgress: onProgress,
        isCancelled: isCancelled,
      );
    }
    final rotSteps = ((viewRotationDeg ~/ 90) % 4 + 4) % 4;
    final firstSz = pageSizes[pagesZeroBased.first];
    final firstW = rotSteps.isOdd ? firstSz.h : firstSz.w;
    final firstH = rotSteps.isOdd ? firstSz.w : firstSz.h;

    final startRes = await NativeBridge.printStartStream(
      jobName: jobName,
      pageCount: pagesZeroBased.length,
      firstWidthPt: firstW,
      firstHeightPt: firstH,
    );
    if (startRes.canceled) {
      return const NativePrintResult(ok: false, canceled: true);
    }
    if (!startRes.ok || startRes.jobId == null) {
      return NativePrintResult(
        ok: false,
        error: startRes.error ?? '无法初始化打印任务',
      );
    }
    final jobId = startRes.jobId!;
    final scale = quality.dpi / 72.0;
    final tmpDir = Directory(
      p.join(
        Directory.systemTemp.path,
        'pdf_ed_print_${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    tmpDir.createSync(recursive: true);

    final copies = math.max(1, startRes.copies);
    final emitOrder = <int>[];
    if (startRes.collate) {
      for (var c = 0; c < copies; c++) {
        emitOrder.addAll(pagesZeroBased);
      }
    } else {
      for (final pi in pagesZeroBased) {
        for (var c = 0; c < copies; c++) {
          emitOrder.add(pi);
        }
      }
    }

    var ended = false;
    try {
      for (var i = 0; i < emitOrder.length; i++) {
        if (isCancelled?.call() ?? false) {
          await NativeBridge.printEndStream(jobId, abort: true);
          ended = true;
          return const NativePrintResult(ok: false, canceled: true);
        }
        final pi = emitOrder[i];
        onProgress?.call(i, emitOrder.length);
        final sz = pageSizes[pi];
        final pageRot = pi < pageRotations.length ? pageRotations[pi] : 0;
        final pageAnnots =
            allAnnotations.where((a) => a.page == pi).toList(growable: false);
        final rendered = await renderPageBgraWithAnnotations(
          filePath: filePath,
          pageIndex: pi,
          scale: scale,
          viewRotationDeg: viewRotationDeg,
          pageRotationDeg: pageRot,
          pageDisplayWidthPt: sz.w,
          pageDisplayHeightPt: sz.h,
          includeAnnotations: includeAnnotations,
          pageAnnotations: pageAnnots,
          loadedImages: loadedImages,
          password: password,
        );
        if (rendered == null) {
          await NativeBridge.printEndStream(jobId, abort: true);
          ended = true;
          return NativePrintResult(ok: false, error: '第 ${pi + 1} 页渲染失败');
        }
        if (isCancelled?.call() ?? false) {
          await NativeBridge.printEndStream(jobId, abort: true);
          ended = true;
          return const NativePrintResult(ok: false, canceled: true);
        }
        final rawPath = p.join(tmpDir.path, 'page_${i + 1}.raw');
        final hdr = ByteData(8)
          ..setInt32(0, rendered.width, Endian.little)
          ..setInt32(4, rendered.height, Endian.little);
        final file = await File(rawPath).open(mode: FileMode.write);
        await file.writeFrom(hdr.buffer.asUint8List());
        await file.writeFrom(rendered.bgra);
        await file.close();

        final wPt = rotSteps.isOdd ? sz.h : sz.w;
        final hPt = rotSteps.isOdd ? sz.w : sz.h;
        final pageRes = await NativeBridge.printSpoolStreamPage(
          jobId: jobId,
          rawPath: rawPath,
          widthPt: wPt,
          heightPt: hPt,
        );
        if (!pageRes.ok) {
          await NativeBridge.printEndStream(jobId, abort: true);
          ended = true;
          return NativePrintResult(
            ok: false,
            error: pageRes.error ?? '第 ${pi + 1} 页打印失败',
          );
        }
        onProgress?.call(i + 1, emitOrder.length);
      }

      await NativeBridge.printEndStream(jobId, abort: false);
      ended = true;
      return const NativePrintResult(ok: true);
    } catch (e) {
      if (!ended) {
        await NativeBridge.printEndStream(jobId, abort: true);
      }
      return NativePrintResult(ok: false, error: '$e');
    } finally {
      await tmpDir.delete(recursive: true).catchError((_) => tmpDir);
    }
  }
}
