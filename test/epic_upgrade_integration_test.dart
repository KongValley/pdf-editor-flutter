import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:pdf/widgets.dart' as pw;
import 'package:pdfrx/pdfrx.dart' hide PdfPoint;
import 'package:pdfrx_engine/pdfrx_engine.dart' as engine show Pdfrx;

import 'package:pdf_editor_flutter/models/annotation_model.dart';
import 'package:pdf_editor_flutter/models/app_settings.dart';
import 'package:pdf_editor_flutter/services/export_and_print_service.dart';
import 'package:pdf_editor_flutter/services/image_to_pdf_service.dart';
import 'package:pdf_editor_flutter/services/native_bridge.dart';
import 'package:pdf_editor_flutter/services/pdf_engine_service.dart';
import 'package:pdf_editor_flutter/services/pdf_outline_service.dart';
import 'package:pdf_editor_flutter/services/recent_and_log_service.dart';
import 'package:pdf_editor_flutter/state/editor_controller.dart';
import 'package:pdf_editor_flutter/utils/page_range.dart';

Uint8List _makeNoisyHighResPng(int w, int h) {
  final im = img.Image(width: w, height: h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      im.setPixelRgb(
        x,
        y,
        (x * 13 + y * 7) % 256,
        (x * 5 + y * 19) % 256,
        (x * 23 + y * 11) % 256,
      );
    }
  }
  return Uint8List.fromList(img.encodePng(im));
}

Uint8List _makeLogoPngBytes(int w, int h) {
  final im = img.Image(width: w, height: h, numChannels: 4);
  img.fill(im, color: img.ColorRgba8(220, 40, 40, 200));
  return Uint8List.fromList(img.encodePng(im));
}

Uint8List _makeBmpBytes(int w, int h) {
  final im = img.Image(width: w, height: h);
  img.fill(im, color: img.ColorRgba8(40, 120, 220, 255));
  return Uint8List.fromList(img.encodeBmp(im));
}

void main() {
  late Directory appDataDir;
  late Directory tempDir;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    appDataDir = Directory.systemTemp.createTempSync('pdf_ed_epic_appdata_');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => appDataDir.path);
    final debugPdfium = File(
      p.join(
        Directory.current.path,
        'build',
        'windows',
        'x64',
        'runner',
        'Debug',
        'pdfium.dll',
      ),
    );
    if (debugPdfium.existsSync()) {
      engine.Pdfrx.pdfiumModulePath = debugPdfium.path;
    }
    await pdfrxFlutterInitialize();
  });

  tearDownAll(() {
    try {
      if (appDataDir.existsSync()) appDataDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  setUp(() {
    AppDataService.resetCacheForTesting();
    tempDir = Directory.systemTemp.createTempSync('pdf_ed_epic_case_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  test('1. AppSettings & AppSessionState persist and round-trip cleanly',
      () async {
    final original = AppSettings(
      isDarkMode: true,
      viewMode: 'single',
      showThumbnails: false,
      defaultFontFamily: 'SimSun',
      measureUnit: 'cm',
      measureScaleRatio: 50.0,
      toolPresets: {
        'text': const ToolStylePresetData(
          colorHex: '#1971c2',
          opacity: 0.9,
          thickness: 2.0,
          fontSize: 18,
          bold: true,
          italic: true,
          textAlign: 'center',
          fillColorHex: '#ffffff',
          borderColorHex: '#94a3b8',
          borderWidth: 1.5,
        ),
      },
      customStamps: [
        const CustomStampTemplate(
          id: 'cs-1',
          label: '核验完成',
          colorHex: '#2f9e44',
          shape: 'doubleBox',
        ),
      ],
      savedSignatures: [
        const SavedSignatureItem(
          id: 'sig-1',
          name: '张三',
          colorHex: '#1e293b',
          thickness: 2.5,
          aspectRatio: 2.5,
          strokes: [
            [PdfPoint(0.1, 0.2), PdfPoint(0.9, 0.8)],
          ],
        ),
      ],
      watermarkPresets: [
        const SavedWatermarkPreset(
          id: 'wm-1',
          name: '内部机密',
          text: 'CONFIDENTIAL',
          opacity: 0.25,
          spacingX: 280,
          spacingY: 200,
        ),
      ],
    );

    await AppDataService.saveSettings(original);
    final loaded = await AppDataService.loadSettings();
    expect(loaded.isDarkMode, isTrue);
    expect(loaded.viewMode, 'single');
    expect(loaded.showThumbnails, isFalse);
    expect(loaded.measureUnit, 'cm');
    expect(loaded.measureScaleRatio, 50.0);
    expect(loaded.toolPresets['text']?.bold, isTrue);
    expect(loaded.toolPresets['text']?.textAlign, 'center');
    expect(loaded.customStamps.single.shape, 'doubleBox');
    expect(loaded.savedSignatures.single.strokes.single.length, 2);
    expect(loaded.watermarkPresets.single.spacingX, 280);

    const session = AppSessionState(
      activePath: r'C:\docs\b.pdf',
      tabs: [
        SavedTabSession(path: r'C:\docs\a.pdf', page: 3, scale: 1.25),
        SavedTabSession(
          path: r'C:\docs\b.pdf',
          page: 2,
          scale: 1.5,
          zoomIntent: 'manual',
          viewRotationDeg: 90,
        ),
      ],
    );
    await AppDataService.saveSession(session);
    final loadedSession = await AppDataService.loadSession();
    expect(loadedSession.activePath, r'C:\docs\b.pdf');
    expect(loadedSession.tabs.length, 2);
    expect(loadedSession.tabs[1].viewRotationDeg, 90);
  });

  test('2. Multi-tab sessions isolate annotations, dirty flags, and undo stacks',
      () async {
    final docA = pw.Document()
      ..addPage(pw.Page(build: (_) => pw.Center(child: pw.Text('Doc A'))));
    final docB = pw.Document()
      ..addPage(pw.Page(build: (_) => pw.Center(child: pw.Text('Doc B'))))
      ..addPage(pw.Page(build: (_) => pw.Center(child: pw.Text('Doc B2'))));
    final pathA = p.join(tempDir.path, 'tab_a.pdf');
    final pathB = p.join(tempDir.path, 'tab_b.pdf');
    File(pathA).writeAsBytesSync(await docA.save());
    File(pathB).writeAsBytesSync(await docB.save());

    final ctrl = EditorController();
    addTearDown(ctrl.dispose);

    expect(await ctrl.openDocument(pathA), isTrue);
    ctrl.suspendViewer = true;
    ctrl.addAnnotation(const PdfAnnotationItem(
      id: 'a-1',
      kind: AnnotationKind.note,
      page: 0,
      bbox: PdfRectBox(40, 40, 22, 22),
      color: '#f7c948',
      opacity: 1,
      createdAt: 1,
      text: 'Note in A',
    ));

    expect(await ctrl.openDocument(pathB), isTrue);
    ctrl.suspendViewer = true;
    expect(ctrl.annotations, isEmpty);
    expect(ctrl.pageCount, 2);

    ctrl.addAnnotation(const PdfAnnotationItem(
      id: 'b-1',
      kind: AnnotationKind.rect,
      page: 0,
      bbox: PdfRectBox(10, 10, 50, 50),
      color: '#e03131',
      opacity: 1,
      createdAt: 2,
    ));
    expect(ctrl.dirtySessions.length, 2);

    // Switch back to Tab A: A keeps its note and undo history independently of B
    await ctrl.switchToTab(pathA);
    expect(ctrl.annotations.single.id, 'a-1');
    await ctrl.undo();
    expect(ctrl.annotations, isEmpty);

    // Tab B retains its rect untouched
    await ctrl.switchToTab(pathB);
    expect(ctrl.annotations.single.id, 'b-1');

    await ctrl.closeTabSession(pathB);
    expect(p.normalize(ctrl.filePath!), equals(p.normalize(pathA)));
    expect(ctrl.openTabs.length, 1);
  });

  Future<String> createTwoPagePdf(String name) async {
    final doc = pw.Document()
      ..addPage(pw.Page(build: (_) => pw.Text('$name first')))
      ..addPage(pw.Page(build: (_) => pw.Text('$name second')));
    final file = File(p.join(tempDir.path, '$name.pdf'));
    await file.writeAsBytes(await doc.save());
    return file.path;
  }

  test('Concurrent open requests share one session per path', () async {
    final first = await createTwoPagePdf('first');
    final second = await createTwoPagePdf('second');
    final ctrl = EditorController();
    addTearDown(ctrl.dispose);
    final results = await Future.wait([
      ctrl.openDocument(first),
      ctrl.openDocument(second),
      ctrl.openDocument(first),
    ]);
    expect(results, everyElement(isTrue));
    expect(ctrl.effectiveTabs, hasLength(2));
    expect(ctrl.filePath, first);
    await ctrl.closeTabSession(first);
    await ctrl.closeTabSession(second);
    expect(ctrl.hasDocument, isFalse);
  });

  test('Save As detaches the new tab from the original file', () async {
    final original = await createTwoPagePdf('original');
    final copy = p.join(tempDir.path, 'copy.pdf');
    final ctrl = EditorController();
    addTearDown(ctrl.dispose);
    expect(await ctrl.openDocument(original), isTrue);
    expect(await ctrl.saveDocument(saveAsPath: copy), isTrue);
    await File(original).delete();
    await ctrl.deletePages([0]);
    expect(await ctrl.saveDocument(), isTrue);
    expect((await PdfEngineService.inspectDocument(copy)).pageCount, 1);
  });

  test('Image annotations survive removal of the original PNG and resaving', () async {
    final path = await createTwoPagePdf('images');
    final source = File(p.join(tempDir.path, 'stamp.png'));
    await source.writeAsBytes(_makeLogoPngBytes(32, 16));
    final ctrl = EditorController();
    addTearDown(ctrl.dispose);
    expect(await ctrl.openDocument(path), isTrue);
    ctrl.addAnnotation(PdfAnnotationItem(
      id: 'stamp',
      imgId: 'stamp-image',
      refPath: source.path,
      kind: AnnotationKind.image,
      page: 0,
      bbox: const PdfRectBox(70, 70, 80, 160),
      rotate: 90,
      color: '#000000',
      opacity: 1,
      createdAt: 1,
    ));
    ctrl.addOutlineBookmark(title: 'Stamp', pageNumber: 1);
    expect(await ctrl.saveDocument(), isTrue);
    await source.delete();
    for (var i = 0; i < 2; i++) {
      await ctrl.closeCurrentDocument();
      expect(await ctrl.openDocument(path), isTrue);
      final bytes = ctrl.imageBytesCache['stamp-image'];
      expect(bytes, isNotNull);
      final image = img.decodePng(bytes!)!;
      expect((image.width, image.height), (32, 16));
      expect(image.getPixel(2, 2).a, closeTo(200, 2));
      expect(image.getPixel(2, 2).r, closeTo(220, 3));
      expect(await ctrl.saveDocument(), isTrue);
    }
  });

  test('Android storage channel failures are reported as failed writes', () async {
    const channel = MethodChannel('pdf_editor_flutter/native');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'commitExportedFile') {
        throw PlatformException(code: 'denied');
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    expect(await NativeBridge.commitExportedFile('file.pdf'), isFalse);
    expect(await NativeBridge.commitExportedDirectory('folder'), isFalse);
    expect(await NativeBridge.hasSaveTarget('file.pdf'), isFalse);
  });

  test('Save As protects other tabs and handles a failed destination', () async {
    final first = await createTwoPagePdf('first');
    final second = await createTwoPagePdf('second');
    final before = await File(first).readAsBytes();
    final ctrl = EditorController();
    addTearDown(ctrl.dispose);
    expect(await ctrl.openDocument(first), isTrue);
    ctrl.addOutlineBookmark(title: 'First', pageNumber: 1);
    expect(await ctrl.openDocument(second), isTrue);
    ctrl.addOutlineBookmark(title: 'Second', pageNumber: 2);
    expect(await ctrl.saveDocument(saveAsPath: first), isFalse);
    expect(await File(first).readAsBytes(), before);
    expect(ctrl.effectiveTabs, hasLength(2));
    final blocked = p.join(tempDir.path, 'folder.pdf');
    await Directory(blocked).create();
    expect(await ctrl.saveDocument(saveAsPath: blocked), isFalse);
    expect(ctrl.isBusy, isFalse);
    expect(ctrl.dirtySessions, hasLength(2));
    expect(ctrl.filePath, second);
    expect(ctrl.toastIsError, isTrue);
    expect(await ctrl.saveDocument(), isTrue);
    expect(ctrl.isSessionDirty(first), isTrue);
  });

  test('Nested bookmarks follow page edits, undo and repeated saves', () async {
    final path = await createTwoPagePdf('bookmarks');
    final ctrl = EditorController();
    addTearDown(ctrl.dispose);
    expect(await ctrl.openDocument(path), isTrue);
    ctrl.addOutlineBookmark(title: 'Parent', pageNumber: 1);
    ctrl.addOutlineBookmark(title: 'Child', pageNumber: 2, parentPath: [0]);
    await ctrl.insertBlankPageAfter(0);
    expect(ctrl.outlineNodes.single.children.single.dest?.pageNumber, 3);
    await ctrl.undo();
    expect(ctrl.outlineNodes.single.children.single.dest?.pageNumber, 2);
    await ctrl.redo();
    expect(await ctrl.saveDocument(), isTrue);
    final preview = await PdfDocument.openFile(ctrl.activeRenderPath!);
    try {
      await ctrl.onViewerDocumentChanged(preview);
      expect(ctrl.outlineNodes.single.children.single.dest?.pageNumber, 3);
    } finally {
      await preview.dispose();
    }
    expect(await ctrl.saveDocument(), isTrue);
    final saved = await PdfDocument.openFile(path);
    try {
      final nodes = await saved.loadOutline();
      expect(nodes.single.children.single.dest?.pageNumber, 3);
    } finally {
      await saved.dispose();
    }
  });

  test('Delayed navigation history belongs to the tab that changed page', () async {
    final first = await createTwoPagePdf('history');
    final second = await createTwoPagePdf('other');
    final ctrl = EditorController();
    addTearDown(ctrl.dispose);
    await ctrl.openDocument(second);
    await ctrl.openDocument(first);
    ctrl.onViewerPageChanged(2);
    await ctrl.switchToTab(second);
    await Future<void>.delayed(const Duration(milliseconds: 750));
    expect(ctrl.canGoBack, isFalse);
    await ctrl.switchToTab(first);
    expect(ctrl.canGoBack, isTrue);
    ctrl.goBack();
    expect(ctrl.currentPage, 1);
    ctrl.goForward();
    expect(ctrl.currentPage, 2);
  });

  test('3. Hybrid Redaction physically removes target text while keeping public text',
      () async {
    final doc = pw.Document()
      ..addPage(
        pw.Page(
          build: (_) => pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text('TOP_SECRET_ALPHA',
                  style: const pw.TextStyle(fontSize: 18)),
              pw.SizedBox(height: 180),
              pw.Text('KEEP_PUBLIC_BETA',
                  style: const pw.TextStyle(fontSize: 18)),
            ],
          ),
        ),
      );
    final srcPdf = p.join(tempDir.path, 'redact_src.pdf');
    final outPdf = p.join(tempDir.path, 'redact_out.pdf');
    File(srcPdf).writeAsBytesSync(await doc.save());

    // Locate exact PDF box of TOP_SECRET_ALPHA via pdfrx structured text
    late PdfRectBox redactBox;
    final loaded = await PdfDocument.openFile(srcPdf);
    try {
      final pt = await loaded.pages[0].loadText();
      final idx = pt!.fullText.indexOf('TOP_SECRET_ALPHA');
      expect(idx, greaterThanOrEqualTo(0));
      var merged = pt.charRects[idx];
      for (var i = idx + 1; i < idx + 'TOP_SECRET_ALPHA'.length; i++) {
        merged = merged.merge(pt.charRects[i]);
      }
      redactBox = PdfRectBox(
        merged.left - 2,
        merged.bottom - 2,
        (merged.right - merged.left).abs() + 4,
        (merged.top - merged.bottom).abs() + 4,
      );
    } finally {
      await loaded.dispose();
    }

    final res = await PdfEngineService.applyRedactions(
      sourcePath: srcPdf,
      targetPath: outPdf,
      redactions: [
        PdfAnnotationItem(
          id: 'red-1',
          kind: AnnotationKind.redact,
          page: 0,
          bbox: redactBox,
          color: '#000000',
          opacity: 1.0,
          createdAt: 1,
        ),
      ],
    );
    expect(res.ok, isTrue, reason: res.error);
    expect(res.redactedPages, 1);

    final extracted = await PdfEngineService.extractTextForPages(
      sourcePath: outPdf,
      pagesZeroBased: const [0],
    );
    expect(extracted, isNotNull);
    expect(extracted!, isNot(contains('TOP_SECRET_ALPHA')));
    expect(extracted, contains('KEEP_PUBLIC_BETA'));
  });

  test('4. Compress PDF downsamples large images and shrinks file size',
      () async {
    final bigPng = p.join(tempDir.path, 'big.png');
    File(bigPng).writeAsBytesSync(_makeNoisyHighResPng(1500, 1500));
    final srcPdf = p.join(tempDir.path, 'big.pdf');
    final conv = await ImageToPdfService.convert(
      imagePaths: [bigPng],
      targetPath: srcPdf,
      useA4: true,
    );
    expect(conv.ok, isTrue);

    final cmpPdf = p.join(tempDir.path, 'compressed.pdf');
    final res = await PdfEngineService.compressPdf(
      sourcePath: srcPdf,
      targetPath: cmpPdf,
      maxDpi: 72,
      jpegQuality: 50,
    );
    expect(res.ok, isTrue, reason: res.error);
    expect(res.imagesOptimized, greaterThanOrEqualTo(1));
    expect(res.compressedBytes, lessThan(res.originalBytes));

    final check = await PdfEngineService.inspectDocument(cmpPdf);
    expect(check.ok, isTrue);
    expect(check.pageCount, 1);
  });

  test('5. Text markup, signature annotations & decryptToPlainPdf round-trip',
      () async {
    final doc = pw.Document()
      ..addPage(pw.Page(build: (_) => pw.Center(child: pw.Text('Markup Page'))));
    final srcPdf = p.join(tempDir.path, 'annots_src.pdf');
    final savedPdf = p.join(tempDir.path, 'annots_saved.pdf');
    final plainPdf = p.join(tempDir.path, 'plain.pdf');
    File(srcPdf).writeAsBytesSync(await doc.save());

    final items = [
      const PdfAnnotationItem(
        id: 'u1',
        kind: AnnotationKind.underline,
        page: 0,
        bbox: PdfRectBox(50, 700, 120, 14),
        color: '#e03131',
        opacity: 1,
        thickness: 1.6,
        createdAt: 1,
      ),
      const PdfAnnotationItem(
        id: 's1',
        kind: AnnotationKind.strikeout,
        page: 0,
        bbox: PdfRectBox(50, 680, 120, 14),
        color: '#e03131',
        opacity: 1,
        createdAt: 2,
      ),
      const PdfAnnotationItem(
        id: 'q1',
        kind: AnnotationKind.squiggly,
        page: 0,
        bbox: PdfRectBox(50, 660, 120, 14),
        color: '#2f9e44',
        opacity: 1,
        createdAt: 3,
      ),
      const PdfAnnotationItem(
        id: 'sig1',
        kind: AnnotationKind.signature,
        page: 0,
        bbox: PdfRectBox(60, 100, 120, 50),
        color: '#1e293b',
        opacity: 1,
        thickness: 2.2,
        label: 'Signed',
        strokeGroups: [
          [PdfPoint(65, 110), PdfPoint(100, 140), PdfPoint(160, 120)],
        ],
        createdAt: 4,
      ),
      const PdfAnnotationItem(
        id: 'txt1',
        kind: AnnotationKind.text,
        page: 0,
        bbox: PdfRectBox(60, 200, 150, 40),
        color: '#212529',
        opacity: 1,
        text: 'Styled Bold',
        bold: true,
        italic: true,
        textAlign: 'center',
        fillColor: '#ffffff',
        borderColor: '#94a3b8',
        borderWidth: 1.0,
        createdAt: 5,
      ),
    ];

    final saveRes = await PdfEngineService.saveWithAnnotations(
      sourcePath: srcPdf,
      targetPath: savedPdf,
      annotations: items,
    );
    expect(saveRes.ok, isTrue, reason: saveRes.error);

    final inspect = await PdfEngineService.inspectDocument(savedPdf);
    expect(inspect.ok, isTrue);
    expect(inspect.annotations.length, 5);
    expect(inspect.annotations.any((a) => a.kind == AnnotationKind.underline),
        isTrue);
    expect(inspect.annotations.any((a) => a.kind == AnnotationKind.signature),
        isTrue);
    final loadedTxt =
        inspect.annotations.firstWhere((a) => a.kind == AnnotationKind.text);
    expect(loadedTxt.bold, isTrue);
    expect(loadedTxt.italic, isTrue);
    expect(loadedTxt.textAlign, 'center');
    expect(loadedTxt.fillColor, '#ffffff');

    final decRes = await PdfEngineService.decryptToPlainPdf(
      sourcePath: savedPdf,
      targetPath: plainPdf,
    );
    expect(decRes.ok, isTrue, reason: decRes.error);
    expect(File(plainPdf).existsSync(), isTrue);
  });

  test('6. Eraser splitting, alignment, calibration, and BMP image import work',
      () async {
    final bmpPath = p.join(tempDir.path, 'sample.bmp');
    final bmpBytes = _makeBmpBytes(64, 64);
    File(bmpPath).writeAsBytesSync(bmpBytes);
    expect(ImageToPdfService.isSupportedImageHeader(bmpBytes), isTrue);

    final bmpPdf = p.join(tempDir.path, 'bmp.pdf');
    final conv = await ImageToPdfService.convert(
      imagePaths: [bmpPath],
      targetPath: bmpPdf,
      useA4: true,
    );
    expect(conv.ok, isTrue, reason: conv.error);

    // Measurement scale calibration
    final ratio = computeScaleRatioFromKnownDistance(
      pdfPoints: 72.0,
      actualValue: 254.0,
      unit: 'mm',
    );
    expect(ratio, closeTo(10.0, 0.05));
    expect(
      formatMeasurementDistance(72.0, unit: 'mm', scaleRatio: ratio),
      '254.0 mm',
    );

    final ctrl = EditorController();
    addTearDown(ctrl.dispose);
    expect(await ctrl.openDocument(bmpPdf), isTrue);
    ctrl.suspendViewer = true;

    // Eraser splits a horizontal ink stroke in the middle & undo restores it
    ctrl.addAnnotation(const PdfAnnotationItem(
      id: 'ink-split',
      kind: AnnotationKind.ink,
      page: 0,
      bbox: PdfRectBox(10, 100, 90, 2),
      color: '#e03131',
      opacity: 1,
      thickness: 2,
      points: [
        PdfPoint(10, 100),
        PdfPoint(30, 100),
        PdfPoint(50, 100),
        PdfPoint(70, 100),
        PdfPoint(90, 100),
      ],
      createdAt: 1,
    ));
    final erased = ctrl.eraseInkAtPoint(
      0,
      const PdfPoint(50, 100),
      8.0,
      recordHistory: true,
    );
    expect(erased, isTrue);
    expect(ctrl.annotations.length, 2);
    await ctrl.undo();
    expect(ctrl.annotations.length, 1);
    expect(ctrl.annotations.single.id, 'ink-split');

    // Align two rectangles left
    ctrl.addAnnotation(const PdfAnnotationItem(
      id: 'r1',
      kind: AnnotationKind.rect,
      page: 0,
      bbox: PdfRectBox(20, 200, 40, 30),
      color: '#1971c2',
      opacity: 1,
      createdAt: 2,
    ));
    ctrl.addAnnotation(const PdfAnnotationItem(
      id: 'r2',
      kind: AnnotationKind.rect,
      page: 0,
      bbox: PdfRectBox(80, 260, 40, 30),
      color: '#1971c2',
      opacity: 1,
      createdAt: 3,
    ));
    ctrl.selectedIds
      ..clear()
      ..addAll(['r1', 'r2']);
    expect(ctrl.alignSelectedAnnotations('left'), isTrue);
    final r2 = ctrl.annotations.firstWhere((a) => a.id == 'r2');
    expect(r2.bbox.x, 20.0);
  });

  test('7. Incremental PDF COS /Outlines writer round-trips Unicode hierarchy cleanly',
      () async {
    final doc = pw.Document();
    for (var i = 1; i <= 4; i++) {
      doc.addPage(pw.Page(build: (_) => pw.Center(child: pw.Text('Page $i'))));
    }
    final srcPdf = p.join(tempDir.path, 'outline_src.pdf');
    final outPdf = p.join(tempDir.path, 'outline_out.pdf');
    File(srcPdf).writeAsBytesSync(await doc.save());

    var tree = <PdfOutlineNode>[];
    tree = PdfOutlineService.addNode(tree, title: '第一章 概述', pageNumber: 1);
    tree = PdfOutlineService.addNode(tree, title: '1.1 引言', pageNumber: 2);
    tree = PdfOutlineService.demoteNode(tree, [1]);
    tree = PdfOutlineService.addNode(tree, title: '第二章 总结', pageNumber: 4);
    tree = PdfOutlineService.renameNode(tree, [1], title: 'Chapter 2 Summary');

    final writeRes = await PdfOutlineService.writeOutlinesToPdf(
      sourcePath: srcPdf,
      targetPath: outPdf,
      outlines: tree,
    );
    expect(writeRes.ok, isTrue, reason: writeRes.error);

    final reopened = await PdfDocument.openFile(outPdf);
    try {
      final readOutline = await reopened.loadOutline();
      expect(readOutline.length, 2);
      expect(readOutline[0].title, '第一章 概述');
      expect(readOutline[0].dest?.pageNumber, 1);
      expect(readOutline[0].children.single.title, '1.1 引言');
      expect(readOutline[0].children.single.dest?.pageNumber, 2);
      expect(readOutline[1].title, 'Chapter 2 Summary');
      expect(readOutline[1].dest?.pageNumber, 4);
    } finally {
      await reopened.dispose();
    }

    // Export Markdown & TXT annotations + regex search pattern
    final md = PdfOutlineService.formatAnnotationsExport(
      documentName: 'test.pdf',
      annotations: const [
        PdfAnnotationItem(
          id: 'n1',
          kind: AnnotationKind.note,
          page: 0,
          bbox: PdfRectBox(10, 10, 22, 22),
          color: '#f7c948',
          opacity: 1,
          text: '复核签名区',
          createdAt: 1,
        ),
      ],
      asMarkdown: true,
    );
    expect(md, contains('## 第 1 页'));
    expect(md, contains('复核签名区'));

    final ctrl = EditorController();
    addTearDown(ctrl.dispose);
    final pat = ctrl.buildSearchPattern(r'Page\s+\d+', regexOverride: true);
    expect(pat, isA<RegExp>());
    String? errMsg;
    expect(
      ctrl.buildSearchPattern(
        '[invalid',
        regexOverride: true,
        onError: (e) => errMsg = e,
      ),
      isNull,
    );
    expect(errMsg, isNotNull);
  });

  test('8. Page crop, reorder/duplicate, bookmark split, logo watermark & JPG/TXT export',
      () async {
    final doc = pw.Document()
      ..addPage(pw.Page(build: (_) => pw.Center(child: pw.Text('ALPHA_P1'))))
      ..addPage(pw.Page(build: (_) => pw.Center(child: pw.Text('BETA_P2'))));
    final srcPdf = p.join(tempDir.path, 'batch_src.pdf');
    File(srcPdf).writeAsBytesSync(await doc.save());

    // Crop page 0
    final croppedPdf = p.join(tempDir.path, 'cropped.pdf');
    final cropRes = await PdfEngineService.cropPages(
      sourcePath: srcPdf,
      targetPath: croppedPdf,
      crops: const [(pageIndex: 0, left: 40, bottom: 50, right: 555, top: 792)],
    );
    expect(cropRes.ok, isTrue, reason: cropRes.error);
    final cropInspect = await PdfEngineService.inspectDocument(croppedPdf);
    expect(cropInspect.pageSizes[0].w, closeTo(515, 1.0));
    expect(cropInspect.pageSizes[0].h, closeTo(742, 1.0));

    // Auto white-trim detection finds non-empty content on text page
    final autoBoxes = await PdfEngineService.autoDetectWhiteCropBoxes(
      sourcePath: srcPdf,
      pagesZeroBased: const [0],
    );
    expect(autoBoxes[0], isNotNull);

    // Duplicate + reverse page order
    final dupPdf = p.join(tempDir.path, 'dup.pdf');
    final dupRes = await PdfEngineService.rebuildPagesInOrder(
      sourcePath: srcPdf,
      targetPath: dupPdf,
      pageOrderZeroBased: const [0, 0, 1],
    );
    expect(dupRes.ok, isTrue);
    expect(dupRes.pageCount, 3);

    final revPdf = p.join(tempDir.path, 'rev.pdf');
    final revRes = await PdfEngineService.rebuildPagesInOrder(
      sourcePath: srcPdf,
      targetPath: revPdf,
      pageOrderZeroBased: const [1, 0],
    );
    expect(revRes.ok, isTrue);
    final revP0Txt = await PdfEngineService.extractTextForPages(
      sourcePath: revPdf,
      pagesZeroBased: const [0],
    );
    expect(revP0Txt, contains('BETA_P2'));

    // Split by bookmark template names
    final splitDir = Directory(p.join(tempDir.path, 'split_out'))..createSync();
    final splitRes = await PdfEngineService.splitBatch(
      tasks: [
        SplitTaskInput(
          path: srcPdf,
          chunks: const [
            [0],
            [1],
          ],
          chunkLabels: const ['Intro', 'Summary/End'],
          fileNameTemplate: '{name}_p{index}_{bookmark}',
          outputStem: 'doc',
        ),
      ],
      outputDir: splitDir.path,
      includeAnnotations: false,
    );
    expect(splitRes.single.ok, isTrue);
    expect(p.basename(splitRes.single.outputs[0]), 'doc_p1_Intro.pdf');
    expect(p.basename(splitRes.single.outputs[1]), 'doc_p2_Summary_End.pdf');

    // Logo image watermark
    final wmPdf = p.join(tempDir.path, 'wm_logo.pdf');
    final wmRes = await PdfEngineService.applyWatermark(
      sourcePath: srcPdf,
      targetPath: wmPdf,
      pagesZeroBased: const [0, 1],
      text: '',
      fontSize: 24,
      opacity: 0.35,
      rotationDeg: -30,
      tile: true,
      spacingX: 220,
      spacingY: 180,
      colorHex: '#e03131',
      imageBytes: _makeLogoPngBytes(120, 60),
    );
    expect(wmRes.ok, isTrue, reason: wmRes.error);
    expect((await PdfEngineService.inspectDocument(wmPdf)).pageCount, 2);

    // JPEG export with custom DPI + TXT extraction
    final jpgDir = Directory(p.join(tempDir.path, 'jpg_out'))..createSync();
    final jpgRes = await ExportAndPrintService.exportEachImages(
      filePath: srcPdf,
      targetDir: jpgDir.path,
      stem: 'test',
      pagesZeroBased: const [0],
      pageSizes: const [(w: 595, h: 842)],
      pageRotations: const [0],
      viewRotationDeg: 0,
      includeAnnotations: false,
      allAnnotations: const [],
      loadedImages: const {},
      dpi: 150,
      asJpeg: true,
      jpegQuality: 85,
    );
    expect(jpgRes.ok, isTrue, reason: jpgRes.error);
    final jpgBytes = File(jpgRes.savedPaths.single).readAsBytesSync();
    expect(jpgBytes.take(3).toList(), [0xFF, 0xD8, 0xFF]);

    final fullTxt = await PdfEngineService.extractTextForPages(
      sourcePath: srcPdf,
      pagesZeroBased: const [0, 1],
    );
    expect(fullTxt, contains('ALPHA_P1'));
    expect(fullTxt, contains('BETA_P2'));
    expect(utf8.encode(fullTxt!).isNotEmpty, isTrue);
  });
}
