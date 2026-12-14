import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart' hide PdfPoint;
import 'package:pdfrx_engine/pdfrx_engine.dart' as engine show Pdfrx;

import 'package:pdf_editor_flutter/services/ofd/ofd_archive_parser.dart';
import 'package:pdf_editor_flutter/services/ofd/ofd_font_resolver.dart';
import 'package:pdf_editor_flutter/services/ofd/ofd_geometry.dart';
import 'package:pdf_editor_flutter/services/ofd/ofd_models.dart';
import 'package:pdf_editor_flutter/services/ofd/ofd_seal_parser.dart';
import 'package:pdf_editor_flutter/services/ofd/ofd_to_pdf_bridge.dart';
import 'package:pdf_editor_flutter/services/pdf_engine_service.dart';
import 'package:pdf_editor_flutter/state/editor_controller.dart';
import 'package:pdf_editor_flutter/ui/dialogs/batch_dialogs.dart';
import 'package:pdf_editor_flutter/ui/dialogs/editor_dialogs.dart';
import 'package:pdf_editor_flutter/ui/theme/app_theme.dart';
import 'package:pdf_editor_flutter/ui/widgets/modern_status_bar.dart';

void main() {
  late Directory tempDir;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final mockDir = Directory.systemTemp
        .createTempSync('pdf_editor_ofd_appdir_')
        .path;
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => mockDir);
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

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('pdf_editor_ofd_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  test(
    'OfdGeometry parses DeltaX g-syntax, CTM, and disconnected M subpaths',
    () {
      expect(OfdGeometry.parseDelta('g 3 2.5 4.0 -1'), [2.5, 2.5, 2.5, 4, -1]);
      expect(OfdGeometry.mmToPt(25.4), closeTo(72, 0.0001));

      final matrix = OfdGeometry.parseCtm('1 0 0 1 4 5');
      final moved = OfdGeometry.transformPoint(matrix, const OfdPoint(2, 3));
      expect(moved.x, 6);
      expect(moved.y, 8);

      // Compact OFD path with two disconnected subpaths (two M commands), Q, B, A, C.
      final ops = OfdGeometry.parseAbbreviatedOps(
        'M0 0L10 0Q15 5 10 10C M 20 0 B 25 0 25 10 20 10 A 4 4 0 0 1 24 14 C',
      );
      expect(ops.whereType<OfdMoveTo>(), hasLength(2));
      expect(ops.whereType<OfdClosePath>(), hasLength(2));
      expect(ops.whereType<OfdCubicTo>().length, greaterThanOrEqualTo(3));
    },
  );

  test(
    'OfdFontResolver maps official/invoice aliases and handles TTC safely',
    () async {
      expect(OfdFontResolver.aliasesForFamily('方正小标宋简体'), contains('SimSun'));
      expect(
        OfdFontResolver.aliasesForFamily('仿宋_GB2312'),
        contains('FangSong'),
      );
      expect(OfdFontResolver.aliasesForFamily('楷体_GB2312'), contains('KaiTi'));
      final defaultBytes = await const OfdFontResolver().resolveDefaultCjk();
      if (Platform.isWindows) {
        expect(defaultBytes, isNotNull);
        expect(defaultBytes!.length, greaterThan(1000));
      }
    },
  );

  test('Electronic invoice OFD (210x140mm): template, DeltaX, white-bg PNG seal & PDFium verification', () async {
    final ofdBytes = _makeInvoiceOfdFixture();
    final document = const OfdArchiveParser().parseBytes(ofdBytes);

    expect(document.pageCount, 1);
    expect(document.pages.single.area.width, 210);
    expect(document.pages.single.area.height, 140);
    expect(document.pages.single.templateRefs, hasLength(1));
    expect(document.pages.single.templateRefs.single.zOrder, 'Background');
    expect(document.drawParams.containsKey('DP1'), isTrue);

    final textObjs = document.pages.single.layers.single.objects
        .whereType<OfdTextObject>()
        .toList();
    expect(textObjs, hasLength(1));
    expect(textObjs.single.codes, hasLength(2));
    expect(textObjs.single.text, '电子发票1234');
    expect(textObjs.single.codes.first.deltaX, [4.5, 4.5, 4.5]);

    // Verify white-background PNG seal had white corners converted to transparent.
    expect(document.seals, hasLength(1));
    final seal = document.seals.single;
    expect(seal.sealName, '发票专用章');
    expect(seal.isVector, isFalse);
    expect(seal.signTime?.year, 2026);
    expect(seal.pictureBytes, isNotNull);
    final decodedSeal = img.decodePng(seal.pictureBytes!)!;
    expect(decodedSeal.getPixel(0, 0).a, 0); // white corner -> transparent
    expect(decodedSeal.getPixel(4, 4).a, 255); // red center -> opaque
    expect(decodedSeal.getPixel(4, 4).r, greaterThan(180));

    // Bridge to vector PDF and verify with real PDFium.
    final result = await const OfdToPdfBridge().convertBytes(
      ofdBytes,
      targetPath: p.join(tempDir.path, 'invoice_bridge.pdf'),
    );
    expect(utf8.decode(result.pdfBytes.take(5).toList()), '%PDF-');
    expect(result.pageCount, 1);

    final inspect = await PdfEngineService.inspectDocument(result.pdfPath);
    expect(inspect.ok, isTrue);
    expect(inspect.pageCount, 1);
    expect(inspect.pageSizes.single.w, closeTo(OfdGeometry.mmToPt(210), 0.6));
    expect(inspect.pageSizes.single.h, closeTo(OfdGeometry.mmToPt(140), 0.6));

    // Verify PDFium extracts searchable text AND renders red seal pixels.
    final pdfDoc = await PdfDocument.openFile(result.pdfPath);
    try {
      final pageText = await pdfDoc.pages.first.loadText();
      expect(pageText?.fullText, contains('1234'));

      final rendered = await pdfDoc.pages.first.render(
        fullWidth: 420,
        fullHeight: 280,
      );
      expect(rendered, isNotNull);
      final bgra = rendered!.pixels;
      // Seal sits at mm (150..190, 95..125) -> roughly x: 300..380, y: 190..250.
      var redPixels = 0;
      for (var y = 195; y < 245; y++) {
        for (var x = 310; x < 370; x++) {
          final idx = (y * rendered.width + x) * 4;
          final b = bgra[idx];
          final g = bgra[idx + 1];
          final r = bgra[idx + 2];
          if (r > 170 && g < 80 && b < 80) redPixels++;
        }
      }
      expect(redPixels, greaterThan(50));
      rendered.dispose();
    } finally {
      await pdfDoc.dispose();
    }
  });

  test('Government official OFD (210x297mm): outlines, non-sequential PageIDs & nested sub-OFD vector seal', () async {
    final ofdBytes = _makeGovDocOfdFixture();
    final document = const OfdArchiveParser().parseBytes(ofdBytes);

    expect(document.pageCount, 2);
    expect(document.pages[0].id, '6');
    expect(document.pages[1].id, '7');
    expect(document.outlines, hasLength(2));
    expect(document.outlines[0].title, '一、总体要求');
    expect(document.outlines[0].pageIndex, 0);
    expect(document.outlines[1].title, '二、实施步骤');
    expect(document.outlines[1].pageIndex, 1);

    expect(document.seals, hasLength(1));
    final seal = document.seals.single;
    expect(seal.isVector, isTrue);
    expect(seal.formatType, 'ofd');
    expect(seal.providerName, '国家政务电子印章平台');
    expect(seal.pageNumbers, [1, 2]);
    expect(seal.stamps, hasLength(2));

    final result = await const OfdToPdfBridge().convertBytes(
      ofdBytes,
      targetPath: p.join(tempDir.path, 'gov_bridge.pdf'),
    );
    final inspect = await PdfEngineService.inspectDocument(result.pdfPath);
    expect(inspect.ok, isTrue);
    expect(inspect.pageCount, 2);
    expect(inspect.pageSizes.first.w, closeTo(OfdGeometry.mmToPt(210), 0.6));
    expect(inspect.pageSizes.first.h, closeTo(OfdGeometry.mmToPt(297), 0.6));

    // Render page 1 and confirm nested vector sub-OFD seal drew red pixels in stamp area.
    final pdfDoc = await PdfDocument.openFile(result.pdfPath);
    try {
      final rendered = await pdfDoc.pages.first.render(
        fullWidth: 420,
        fullHeight: 594,
      );
      expect(rendered, isNotNull);
      final bgra = rendered!.pixels;
      // Seal sits at mm (130..170, 210..250) -> x: 260..340, y: 420..500.
      var redSealPixels = 0;
      for (var y = 425; y < 495; y++) {
        for (var x = 265; x < 335; x++) {
          final idx = (y * rendered.width + x) * 4;
          final b = bgra[idx];
          final g = bgra[idx + 1];
          final r = bgra[idx + 2];
          if (r > 170 && g < 80 && b < 80) redSealPixels++;
        }
      }
      expect(redSealPixels, greaterThan(100));
      rendered.dispose();
    } finally {
      await pdfDoc.dispose();
    }
  });

  test('EditorController opens OFD, preserves outlines across viewer load, and protects .ofd read-only', () async {
    final ofdPath = p.join(tempDir.path, 'official_notice.ofd');
    final originalBytes = _makeGovDocOfdFixture();
    await File(ofdPath).writeAsBytes(originalBytes, flush: true);

    final ctrl = EditorController();
    addTearDown(ctrl.dispose);

    final opened = await ctrl.openDocument(ofdPath);
    expect(opened, isTrue);
    expect(ctrl.isOfdSource, isTrue);
    expect(ctrl.sourceFilePath, ofdPath);
    expect(ctrl.pageCount, 2);
    expect(ctrl.ofdSeals, hasLength(1));
    expect(ctrl.outlineNodes, hasLength(2));

    // Simulate pdfrx loading the bridged PDF: OFD outlines MUST NOT be erased!
    final loadedDoc = await PdfDocument.openFile(ctrl.activeRenderPath!);
    addTearDown(loadedDoc.dispose);
    await ctrl.onViewerDocumentChanged(loadedDoc);
    expect(ctrl.outlineNodes, hasLength(2));
    expect(ctrl.outlineNodes.first.title, '一、总体要求');

    // Direct saveDocument() MUST refuse to overwrite .ofd.
    expect(await ctrl.saveDocument(), isFalse);
    expect(await ctrl.saveDocument(saveAsPath: ofdPath), isFalse);
    expect(await File(ofdPath).readAsBytes(), equals(originalBytes));

    // Save As PDF succeeds and leaves original .ofd bit-for-bit intact.
    final outPdf = p.join(tempDir.path, 'official_notice.pdf');
    expect(await ctrl.saveDocument(saveAsPath: outPdf), isTrue);
    expect(File(outPdf).existsSync(), isTrue);
    expect(ctrl.activeRenderPath, isNotNull);
    expect(File(ctrl.activeRenderPath!).existsSync(), isTrue);
    expect(ctrl.openTabs.where((tab) => tab.path == outPdf), hasLength(1));
    expect(ctrl.openTabs.where((tab) => tab.path == ofdPath), isEmpty);
    expect(ctrl.isOfdSource, isFalse);
    expect(await File(ofdPath).readAsBytes(), equals(originalBytes));
    expect(await ctrl.saveDocument(), isTrue);
    final exported = await PdfDocument.openFile(outPdf);
    try {
      final bookmarks = await exported.loadOutline();
      expect(bookmarks.first.title, '一、总体要求');
      expect(bookmarks.last.dest?.pageNumber, 2);
    } finally {
      await exported.dispose();
    }
  });

  test('structured GM/T 0031 v4 parsing ignores X.509 certificate values', () {
    final png = _makeWhiteBgRedSealPng();
    final fakeCertificate = _derSequence([
      Uint8List.fromList([
        0x55,
        0x04,
        0x03,
        ...utf8.encode('CN=Fake CA'),
        0x55,
        0x04,
        0x06,
        ...utf8.encode('CN'),
        0x55,
        0x04,
        0x0a,
        ...utf8.encode('CA'),
        0x42,
        0x4d,
        0xff,
        0xff,
      ]),
      _derUtf8('CN=Fake CA'),
      _derUtcTime('351231235959Z'),
    ]);
    final toSign = _derSequence([
      _derSequence([
        _derSequence([_derUtf8('ES'), _derUtf8('4.0'), _derUtf8('国家政务电子印章平台')]),
        _derUtf8('ES-V4-001'),
        _derSequence([
          _derUtf8('政府公章'),
          _derGeneralizedTime('20260101000000Z'),
          _derGeneralizedTime('20260102000000Z'),
          _derGeneralizedTime('20300102000000Z'),
          _derSequence([_derUtf8('certList'), fakeCertificate]),
        ]),
        _derSequence([_derUtf8('png'), _derOctet(png)]),
      ]),
      _derGeneralizedTime('20261127010203Z'),
    ]);
    final payload = OfdSealParser.parseSignedValue(
      _derSequence([
        toSign,
        _derOctet(fakeCertificate),
        _derOctet(Uint8List.fromList([1, 2, 3])),
      ]),
    );

    expect(payload.sealId, 'ES-V4-001');
    expect(payload.sealName, '政府公章');
    expect(payload.providerName, '国家政务电子印章平台');
    expect(payload.validFrom, DateTime.utc(2026, 1, 2));
    expect(payload.validTo, DateTime.utc(2030, 1, 2));
    expect(payload.signTime, DateTime.utc(2026, 11, 27, 1, 2, 3));
    expect(payload.rawNote, isNot(contains('Fake CA')));
    expect(payload.pictureBytes, isNotNull);
    final decoded = img.decodePng(payload.pictureBytes!)!;
    expect(decoded.getPixel(0, 0).a, 0); // white corner -> transparent
    expect(decoded.getPixel(4, 4).a, 255); // red center -> opaque
    expect(decoded.getPixel(4, 4).r, greaterThan(180));
  });

  test('CMYK and implicit four-component colors render as red', () async {
    final ofdBytes = _makeCmykOfdFixture();
    final document = const OfdArchiveParser().parseBytes(ofdBytes);
    final path = document.pages.single.layers.single.objects
        .whereType<OfdPathObject>()
        .first;
    expect(path.fillColor!.red, closeTo(1, 0.001));
    expect(path.fillColor!.green, closeTo(0, 0.001));
    expect(path.fillColor!.blue, closeTo(0, 0.001));

    final result = await const OfdToPdfBridge().convertBytes(
      ofdBytes,
      targetPath: p.join(tempDir.path, 'cmyk.pdf'),
    );
    final pdfDoc = await PdfDocument.openFile(result.pdfPath);
    try {
      final rendered = await pdfDoc.pages.single.render(
        fullWidth: 400,
        fullHeight: 400,
      );
      expect(rendered, isNotNull);
      final pixels = rendered!.pixels;
      var redPixels = 0;
      for (var y = 80; y < 320; y++) {
        for (var x = 80; x < 320; x++) {
          final index = (y * rendered.width + x) * 4;
          final b = pixels[index];
          final g = pixels[index + 1];
          final r = pixels[index + 2];
          if (r > 180 && g < 60 && b < 60) redPixels++;
        }
      }
      expect(redPixels, greaterThan(5000));
      rendered.dispose();
    } finally {
      await pdfDoc.dispose();
    }
  });

  test(
    'layer and relative DrawParam inheritance preserves stroke and dash',
    () {
      final document = const OfdArchiveParser().parseBytes(
        _makeDrawParamInheritanceOfdFixture(),
      );
      final path = document.pages.single.layers.single.objects
          .whereType<OfdPathObject>()
          .single;
      expect(path.drawParam, 'DP_Child');
      expect(path.lineWidth, closeTo(2.0, 0.001));
      expect(path.strokeColor!.red, closeTo(100 / 255, 0.001));
      expect(path.strokeColor!.green, closeTo(50 / 255, 0.001));
      expect(path.dashPattern, [3, 1]);
      expect(path.rule, 'EvenOdd');
    },
  );

  test(
    'rotated and horizontally compressed text retains transformed geometry',
    () async {
      final result = await const OfdToPdfBridge().convertBytes(
        _makeTransformedTextOfdFixture(),
        targetPath: p.join(tempDir.path, 'transformed_text.pdf'),
      );
      final pdfDoc = await PdfDocument.openFile(result.pdfPath);
      try {
        final rendered = await pdfDoc.pages.single.render(
          fullWidth: 500,
          fullHeight: 500,
        );
        expect(rendered, isNotNull);
        final pixels = rendered!.pixels;
        final rotated = _darkPixelBounds(
          pixels,
          rendered.width,
          rendered.height,
          const (left: 170, top: 150, right: 310, bottom: 430),
        );
        expect(rotated, isNotNull);
        expect(
          rotated!.bottom - rotated.top,
          greaterThan((rotated.right - rotated.left) * 1.3),
        );
        final compressed = _darkPixelBounds(
          pixels,
          rendered.width,
          rendered.height,
          const (left: 20, top: 300, right: 250, bottom: 490),
        );
        expect(compressed, isNotNull);
        expect(
          compressed!.right - compressed.left,
          greaterThan(compressed.bottom - compressed.top),
        );
        rendered.dispose();
      } finally {
        await pdfDoc.dispose();
      }
    },
  );

  test(
    'filled paths reset inherited fill color to black when uncolored',
    () async {
      final result = await const OfdToPdfBridge().convertBytes(
        _makeInheritedFillOfdFixture(),
        targetPath: p.join(tempDir.path, 'inherited_fill.pdf'),
      );
      final pdfDoc = await PdfDocument.openFile(result.pdfPath);
      try {
        final rendered = await pdfDoc.pages.single.render(
          fullWidth: 400,
          fullHeight: 400,
        );
        expect(rendered, isNotNull);
        final pixels = rendered!.pixels;
        var blackPixels = 0;
        var redPixels = 0;
        for (var y = 40; y < 220; y++) {
          for (var x = 40; x < 220; x++) {
            final index = (y * rendered.width + x) * 4;
            final b = pixels[index];
            final g = pixels[index + 1];
            final r = pixels[index + 2];
            if (r < 50 && g < 50 && b < 50) blackPixels++;
            if (r > 180 && g < 80 && b < 80) redPixels++;
          }
        }
        expect(blackPixels, greaterThan(5000));
        expect(redPixels, lessThan(100));
        rendered.dispose();
      } finally {
        await pdfDoc.dispose();
      }
    },
  );

  testWidgets(
    'ModernStatusBar OFD badge opens Seal Dialog obeying 12/14/16/20px typography',
    (tester) async {
      final ctrl = EditorController();
      addTearDown(ctrl.dispose);
      ctrl.filePath = r'C:\docs\notice.ofd';
      ctrl.activeRenderPath = r'C:\tmp\bridge.pdf';
      ctrl.isOfdSource = true;
      ctrl.sourceFilePath = ctrl.filePath;
      ctrl.pageCount = 2;
      ctrl.pageSizes = const [(w: 595, h: 842), (w: 595, h: 842)];
      ctrl.pageRotations = const [0, 0];
      ctrl.currentPage = 1;
      ctrl.ofdSeals = [
        OfdSealInfo(
          sealId: 'ES-001',
          sealName: '某某人民政府办公厅印章',
          signerName: '办公厅',
          providerName: '国家政务电子印章平台',
          signTime: DateTime.utc(2026, 11, 27, 4, 0, 0),
          formatType: 'ofd',
          pageNumbers: const [1, 2],
          nestedOfdDoc: const OfdDocument(pages: []),
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.build(false),
          home: Scaffold(
            bottomNavigationBar: Builder(
              builder: (ctx) => ModernStatusBar(
                controller: ctrl,
                onOpenProblems: () {},
                onOpenOfdSeals: () => showOfdSealsDialog(ctx, ctrl),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('OFD · 1 签章'), findsOneWidget);
      await tester.tap(find.text('OFD · 1 签章'));
      await tester.pumpAndSettle();

      expect(find.text('OFD 电子签章'), findsOneWidget);
      expect(find.text('某某人民政府办公厅印章'), findsOneWidget);
      expect(find.text('矢量子OFD印章'), findsOneWidget);
      expect(find.text('跳转到第 1 页'), findsOneWidget);
      expect(find.text('跳转到第 2 页'), findsOneWidget);

      // Strictly verify 12/14/16/20px typography inside the dialog.
      for (final text in tester.widgetList<Text>(find.byType(Text))) {
        final size = text.style?.fontSize;
        if (size != null) {
          expect(
            AppTypography.allowedSizes.contains(size),
            isTrue,
            reason: 'Unexpected font size $size on "${text.data}"',
          );
        }
      }

      await tester.tap(find.text('跳转到第 2 页'));
      await tester.pumpAndSettle();
      expect(ctrl.currentPage, 2);
    },
  );

  test('Direct-child XML lookup prevents child Clip/Area/Color hoisting', () async {
    final result = await const OfdToPdfBridge().convertBytes(
      _makeScopedClipAndColorOfdFixture(),
      targetPath: p.join(tempDir.path, 'scoped_xml.pdf'),
    );
    final doc = const OfdArchiveParser().parseBytes(
      _makeScopedClipAndColorOfdFixture(),
    );

    // Page omitted <Area>; must keep CommonData PageArea (100x100), not child Clip Area (5x5).
    expect(doc.pages.single.area.width, 100);
    expect(doc.pages.single.area.height, 100);

    // Parent PageBlock must NOT inherit child Clip or child red FillColor.
    final block = doc.pages.single.layers.single.objects.single as OfdPageBlock;
    expect(block.clips, isEmpty);
    expect(block.fillColor, isNull);

    // Verify rendered PDFium page keeps 100x100mm and unclipped green sibling renders green outside child clip.
    final pdfDoc = await PdfDocument.openFile(result.pdfPath);
    try {
      expect(pdfDoc.pages.single.width, closeTo(OfdGeometry.mmToPt(100), 0.6));
      final rendered = await pdfDoc.pages.single.render(
        fullWidth: 400,
        fullHeight: 400,
      );
      expect(rendered, isNotNull);
      final px = rendered!.pixels;
      // Sibling green box occupies mm (50..90, 50..90) -> px (200..360, 200..360).
      var greenPixels = 0;
      for (var y = 220; y < 340; y++) {
        for (var x = 220; x < 340; x++) {
          final i = (y * rendered.width + x) * 4;
          if (px[i + 1] > 180 && px[i + 2] < 80 && px[i] < 80) greenPixels++;
        }
      }
      expect(greenPixels, greaterThan(5000));
      rendered.dispose();
    } finally {
      await pdfDoc.dispose();
    }
  });

  test('Rotated image CTM and CompositeGraphicUnit ResourceID render accurately', () async {
    final ofdBytes = _makeRotatedImageAndCompositeOfdFixture();
    final doc = const OfdArchiveParser().parseBytes(ofdBytes);
    final objects = doc.pages.single.layers.single.objects;
    expect(objects.whereType<OfdCompositeObject>().single.objects, isNotEmpty);

    final result = await const OfdToPdfBridge().convertBytes(
      ofdBytes,
      targetPath: p.join(tempDir.path, 'rotated_image.pdf'),
    );
    final pdfDoc = await PdfDocument.openFile(result.pdfPath);
    try {
      final rendered = await pdfDoc.pages.single.render(
        fullWidth: 400,
        fullHeight: 400,
      );
      expect(rendered, isNotNull);
      final px = rendered!.pixels;
      // Top-half red / bottom-half blue image rotated 90 deg CW around local box [0,20]x[0,20]
      // puts red pixels on the RIGHT side (x: 160..200) and blue pixels on the LEFT side (x: 120..160).
      var rightRed = 0;
      var leftBlue = 0;
      for (var y = 120; y < 200; y++) {
        for (var x = 165; x < 195; x++) {
          final i = (y * rendered.width + x) * 4;
          if (px[i + 2] > 180 && px[i + 1] < 80 && px[i] < 80) rightRed++;
        }
        for (var x = 125; x < 155; x++) {
          final i = (y * rendered.width + x) * 4;
          if (px[i] > 180 && px[i + 2] < 80 && px[i + 1] < 80) leftBlue++;
        }
      }
      expect(rightRed, greaterThan(400));
      expect(leftBlue, greaterThan(400));

      // CompositeGraphicUnit blue box at (10..50, 60..90) -> px (40..200, 240..360)
      var compositeBlue = 0;
      for (var y = 260; y < 340; y++) {
        for (var x = 60; x < 180; x++) {
          final i = (y * rendered.width + x) * 4;
          if (px[i] > 180 && px[i + 2] < 80 && px[i + 1] < 80) compositeBlue++;
        }
      }
      expect(compositeBlue, greaterThan(2000));
      rendered.dispose();
    } finally {
      await pdfDoc.dispose();
    }
  });

  test('Per-rune fallback handles OTF/non-TTF bytes, mixed ASCII/CJK, spaces, HScale, and omitted TextCode X/Y', () async {
    expect(
      OfdFontResolver.isTrueTypeOutlineFont(Uint8List.fromList([0x4f, 0x54, 0x54, 0x4f, 0, 1, 0, 0, 0, 0, 0, 0])),
      isFalse,
    );
    final result = await const OfdToPdfBridge().convertBytes(
      _makeMixedFontContinuationOfdFixture(),
      targetPath: p.join(tempDir.path, 'mixed_font.pdf'),
    );
    final pdfDoc = await PdfDocument.openFile(result.pdfPath);
    try {
      final text = await pdfDoc.pages.single.loadText();
      expect(text?.fullText, contains('A'));
      expect(text?.fullText, contains('B'));
    } finally {
      await pdfDoc.dispose();
    }
  });

  test('Archive limits reject zip entry flood and broken signature adds warning cleanly', () {
    final flood = Archive();
    for (var i = 0; i < OfdArchiveReader.maxArchiveEntries + 1; i++) {
      flood.addFile(ArchiveFile.bytes('e_$i.txt', const []));
    }
    expect(() => OfdArchiveReader(flood), throwsFormatException);

    final brokenSeal = Archive();
    void add(String name, String value) =>
        brokenSeal.addFile(ArchiveFile.bytes(name, utf8.encode(value)));
    add('OFD.xml', '''<ofd:OFD xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:DocBody><ofd:DocRoot>Doc_0/Document.xml</ofd:DocRoot><ofd:Signatures>Doc_0/Signs/Signatures.xml</ofd:Signatures></ofd:DocBody>
</ofd:OFD>''');
    add('Doc_0/Document.xml', '''<ofd:Document xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:CommonData><ofd:PageArea><ofd:PhysicalBox>0 0 100 100</ofd:PhysicalBox></ofd:PageArea></ofd:CommonData>
  <ofd:Pages><ofd:Page ID="1" BaseLoc="Pages/Page_0/Content.xml"/></ofd:Pages>
</ofd:Document>''');
    add('Doc_0/Pages/Page_0/Content.xml', '<ofd:Page xmlns:ofd="http://www.ofdspec.org/2016"/>');
    add('Doc_0/Signs/Signatures.xml', '''<ofd:Signatures xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:Signature ID="S1" BaseLoc="Sign_0/Signature.xml"/>
</ofd:Signatures>''');
    add('Doc_0/Signs/Sign_0/Signature.xml', '<broken-unclosed-xml');

    final parsed = const OfdArchiveParser().parseArchive(
      OfdArchiveReader(brokenSeal),
    );
    expect(parsed.pageCount, 1);
    expect(parsed.seals, isEmpty);
    expect(parsed.warnings, isNotEmpty);
  });

  test('EditorController surfaces OFD warnings, syncs seals/outlines across page edits & undo, and deletes bridge file on close', () async {
    final brokenResBytes = _makeGovDocOfdWithWarningFixture();
    final ofdPath = p.join(tempDir.path, 'gov_ops.ofd');
    await File(ofdPath).writeAsBytes(brokenResBytes, flush: true);

    final ctrl = EditorController();
    addTearDown(ctrl.dispose);

    expect(await ctrl.openDocument(ofdPath), isTrue);
    final bridgePath = ctrl.activeRenderPath!;
    expect(File(bridgePath).existsSync(), isTrue);
    expect(ctrl.ofdWarnings, isNotEmpty);
    expect(ctrl.problems.any((pr) => pr.source == 'OFD 兼容性'), isTrue);
    expect(ctrl.ofdSeals.single.pageNumbers, [1, 2]);
    expect(ctrl.outlineNodes[1].dest?.pageNumber, 2);

    // Delete page 1 -> seal & outline remap from page 2 to page 1.
    await ctrl.deletePages([0]);
    expect(ctrl.pageCount, 1);
    expect(ctrl.ofdSeals.single.pageNumbers, [1]);
    expect(ctrl.outlineNodes[1].dest?.pageNumber, 1);

    // Undo restores original 2-page seal & outline destinations.
    await ctrl.undo();
    expect(ctrl.pageCount, 2);
    expect(ctrl.ofdSeals.single.pageNumbers, [1, 2]);
    expect(ctrl.outlineNodes[1].dest?.pageNumber, 2);

    // Insert blank page after page 1 -> old page 2 shifts to page 3.
    await ctrl.insertBlankPageAfter(0);
    expect(ctrl.pageCount, 3);
    expect(ctrl.ofdSeals.single.pageNumbers, [1, 3]);
    expect(ctrl.outlineNodes[1].dest?.pageNumber, 3);

    // Move page 1 to index 2 -> seal pages reorder accordingly ([2, 3]).
    await ctrl.movePage(0, 2);
    expect(ctrl.ofdSeals.single.pageNumbers, [2, 3]);

    // Closing document removes the temporary OFD bridge PDF file cleanly.
    await ctrl.closeCurrentDocument();
    expect(File(bridgePath).existsSync(), isFalse);
  });

  testWidgets('Merge dialog cleans up temporary OFD bridge PDFs on remove and cancel', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final ofdPath = p.join(tempDir.path, 'merge_temp.ofd');
    await tester.runAsync(
      () async => File(ofdPath).writeAsBytes(_makeInvoiceOfdFixture(), flush: true),
    );

    final beforeNames = Directory.systemTemp
        .listSync()
        .whereType<File>()
        .map((f) => p.basename(f.path))
        .where((name) => name.startsWith('ofd_bridge_'))
        .toSet();

    final ctrl = EditorController();
    addTearDown(ctrl.dispose);
    late BuildContext rootCtx;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(false),
        home: Scaffold(
          body: Builder(
            builder: (ctx) {
              rootCtx = ctx;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    await tester.pump();

    var dialogDone = false;
    showMergeDialog(rootCtx, ctrl, initialPaths: [ofdPath])
        .whenComplete(() => dialogDone = true);

    for (var i = 0; i < 60; i++) {
      if (find.text('开始合并').evaluate().isNotEmpty) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }

    expect(find.byTooltip('移除'), findsOneWidget);
    await tester.tap(find.byTooltip('移除').first);
    await tester.pump();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    for (var i = 0; i < 20 && !dialogDone; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump();
    }
    expect(dialogDone, isTrue);

    final afterNames = Directory.systemTemp
        .listSync()
        .whereType<File>()
        .map((f) => p.basename(f.path))
        .where((name) => name.startsWith('ofd_bridge_'))
        .toSet();
    expect(afterNames.difference(beforeNames), isEmpty);
  });
}

Uint8List _makeInvoiceOfdFixture() {
  final archive = Archive();
  void add(String name, String value) =>
      archive.addFile(ArchiveFile.bytes(name, utf8.encode(value)));

  // Standard GB/T 33190 OFD.xml using <ofd:DocBody> child elements.
  add('OFD.xml', '''<?xml version="1.0" encoding="UTF-8"?>
<ofd:OFD xmlns:ofd="http://www.ofdspec.org/2016" Version="1.1" DocType="OFD">
  <ofd:DocBody>
    <ofd:DocRoot>Doc_0/Document.xml</ofd:DocRoot>
    <ofd:Signatures>Doc_0/Signs/Signatures.xml</ofd:Signatures>
  </ofd:DocBody>
</ofd:OFD>''');
  add(
    'Doc_0/Document.xml',
    '''<ofd:Document xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:CommonData>
    <ofd:PageArea><ofd:PhysicalBox>0 0 210 140</ofd:PhysicalBox></ofd:PageArea>
    <ofd:PublicRes>PublicRes.xml</ofd:PublicRes>
    <ofd:TemplatePage ID="1" BaseLoc="Tpls/Tpl_0/Content.xml"/>
  </ofd:CommonData>
  <ofd:Pages><ofd:Page ID="1" BaseLoc="Pages/Page_0/Content.xml"/></ofd:Pages>
</ofd:Document>''',
  );
  add(
    'Doc_0/PublicRes.xml',
    '''<ofd:Res xmlns:ofd="http://www.ofdspec.org/2016" BaseLoc="Res">
  <ofd:Fonts><ofd:Font ID="F1" FontName="SimHei" FontFile="simhei.ttf"/></ofd:Fonts>
  <ofd:DrawParams>
    <ofd:DrawParam ID="DP1" LineWidth="0.4">
      <ofd:StrokeColor Value="128 64 0"/>
    </ofd:DrawParam>
  </ofd:DrawParams>
</ofd:Res>''',
  );
  add(
    'Doc_0/Tpls/Tpl_0/Content.xml',
    '''<ofd:Page xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:Content>
    <ofd:Layer ID="10">
      <ofd:PathObject Boundary="8 8 194 124" DrawParam="DP1" Stroke="true" Fill="false">
        <ofd:AbbreviatedData>M 0 0 L 194 0 L 194 124 L 0 124 C M 0 25 L 194 25</ofd:AbbreviatedData>
      </ofd:PathObject>
    </ofd:Layer>
  </ofd:Content>
</ofd:Page>''',
  );
  add(
    'Doc_0/Pages/Page_0/Content.xml',
    '''<ofd:Page xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:Template TemplateID="1" ZOrder="Background"/>
  <ofd:Content>
    <ofd:Layer ID="20" Type="Body">
      <ofd:TextObject Boundary="15 12 90 12" Font="F1" Size="4.5">
        <ofd:FillColor Value="0 0 0"/>
        <ofd:TextCode X="0" Y="5" DeltaX="g 3 4.5">电子发票</ofd:TextCode>
        <ofd:TextCode X="24" Y="5" DeltaX="g 3 2.5">1234</ofd:TextCode>
      </ofd:TextObject>
      <ofd:PathObject Boundary="15 35 16 16" Fill="true" Stroke="false" Rule="Even-Odd">
        <ofd:FillColor Value="0 0 0"/>
        <ofd:AbbreviatedData>M 0 0 L 16 0 L 16 16 L 0 16 C M 4 4 L 12 4 L 12 12 L 4 12 C</ofd:AbbreviatedData>
      </ofd:PathObject>
    </ofd:Layer>
  </ofd:Content>
</ofd:Page>''',
  );
  add(
    'Doc_0/Signs/Signatures.xml',
    '''<ofd:Signatures xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:Signature ID="S1" Type="Seal" BaseLoc="Sign_0/Signature.xml"/>
</ofd:Signatures>''',
  );
  add(
    'Doc_0/Signs/Sign_0/Signature.xml',
    '''<ofd:Signature xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:SignedInfo>
    <ofd:Provider ProviderName="税控电子签章服务"/>
    <ofd:SignatureMethod>1.2.156.10197.1.501</ofd:SignatureMethod>
    <ofd:StampAnnot ID="SA1" PageRef="1" Boundary="150 95 40 30"/>
  </ofd:SignedInfo>
  <ofd:SignedValue>SignedValue.dat</ofd:SignedValue>
</ofd:Signature>''',
  );
  final sealDer = _derSequence([
    _derUtf8('seal-inv-001'),
    _derUtf8('发票专用章'),
    _derUtf8('某科技有限公司'),
    _derGeneralizedTime('20261127083000Z'),
    _derUtcTime('260101000000Z'),
    _derUtcTime('280101000000Z'),
    _derOctet(_makeWhiteBgRedSealPng()),
  ]);
  archive.addFile(
    ArchiveFile.bytes('Doc_0/Signs/Sign_0/SignedValue.dat', sealDer),
  );
  final font = File(r'C:\Windows\Fonts\simhei.ttf');
  if (font.existsSync()) {
    archive.addFile(
      ArchiveFile.bytes('Doc_0/Res/simhei.ttf', font.readAsBytesSync()),
    );
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Uint8List _makeGovDocOfdFixture() {
  final archive = Archive();
  void add(String name, String value) =>
      archive.addFile(ArchiveFile.bytes(name, utf8.encode(value)));

  add('OFD.xml', '''<?xml version="1.0" encoding="UTF-8"?>
<ofd:OFD xmlns:ofd="http://www.ofdspec.org/2016" Version="1.1" DocType="OFD">
  <ofd:DocBody>
    <ofd:DocRoot>Doc_0/Document.xml</ofd:DocRoot>
    <ofd:Signatures>Doc_0/Signs/Signatures.xml</ofd:Signatures>
  </ofd:DocBody>
</ofd:OFD>''');
  add(
    'Doc_0/Document.xml',
    '''<ofd:Document xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:CommonData>
    <ofd:PageArea><ofd:PhysicalBox>0 0 210 297</ofd:PhysicalBox></ofd:PageArea>
    <ofd:PublicRes>PublicRes.xml</ofd:PublicRes>
  </ofd:CommonData>
  <ofd:Pages>
    <ofd:Page ID="6" BaseLoc="Pages/Page_0/Content.xml"/>
    <ofd:Page ID="7" BaseLoc="Pages/Page_1/Content.xml"/>
  </ofd:Pages>
  <ofd:Outlines>
    <ofd:OutlineElem Title="一、总体要求">
      <ofd:Actions><ofd:Action Event="CLICK"><ofd:Goto><ofd:Dest PageID="6"/></ofd:Goto></ofd:Action></ofd:Actions>
    </ofd:OutlineElem>
    <ofd:OutlineElem Title="二、实施步骤">
      <ofd:Actions><ofd:Action Event="CLICK"><ofd:Goto><ofd:Dest PageID="7"/></ofd:Goto></ofd:Action></ofd:Actions>
    </ofd:OutlineElem>
  </ofd:Outlines>
</ofd:Document>''',
  );
  add(
    'Doc_0/PublicRes.xml',
    '''<ofd:Res xmlns:ofd="http://www.ofdspec.org/2016" BaseLoc="Res">
  <ofd:Fonts><ofd:Font ID="F1" FontName="方正小标宋简体"/></ofd:Fonts>
</ofd:Res>''',
  );
  add(
    'Doc_0/Pages/Page_0/Content.xml',
    '''<ofd:Page xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:Content>
    <ofd:Layer ID="1" Type="Body">
      <ofd:TextObject Boundary="30 22 150 16" Font="F1" Size="8">
        <ofd:FillColor Value="220 0 0"/>
        <ofd:TextCode X="10" Y="10">红头公文通知</ofd:TextCode>
      </ofd:TextObject>
      <ofd:PathObject Boundary="25 46 160 2" Stroke="true" Fill="false" LineWidth="1.2">
        <ofd:StrokeColor Value="220 0 0"/>
        <ofd:AbbreviatedData>M 0 1 L 160 1</ofd:AbbreviatedData>
      </ofd:PathObject>
    </ofd:Layer>
  </ofd:Content>
</ofd:Page>''',
  );
  add(
    'Doc_0/Pages/Page_1/Content.xml',
    '''<ofd:Page xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:Content>
    <ofd:Layer ID="2" Type="Body">
      <ofd:TextObject Boundary="25 25 160 12" Font="F1" Size="5">
        <ofd:TextCode X="0" Y="6">第二页正文内容</ofd:TextCode>
      </ofd:TextObject>
    </ofd:Layer>
  </ofd:Content>
</ofd:Page>''',
  );
  add(
    'Doc_0/Signs/Signatures.xml',
    '''<ofd:Signatures xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:Signature ID="S1" Type="Seal" BaseLoc="Sign_0/Signature.xml"/>
</ofd:Signatures>''',
  );
  add(
    'Doc_0/Signs/Sign_0/Signature.xml',
    '''<ofd:Signature xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:SignedInfo>
    <ofd:Provider ProviderName="国家政务电子印章平台"/>
    <ofd:StampAnnot ID="SA1" PageRef="6" Boundary="130 210 40 40"/>
    <ofd:StampAnnot ID="SA2" PageRef="7" Boundary="130 210 40 40"/>
  </ofd:SignedInfo>
  <ofd:SignedValue>SignedValue.dat</ofd:SignedValue>
</ofd:Signature>''',
  );

  // Build nested sub-OFD vector seal (e.g. red official seal block + ring).
  final subOfdZip = _makeNestedVectorSealOfd();
  final sealDer = _derSequence([
    _derUtf8('ES-GOV-001'),
    _derUtf8('某某人民政府办公厅印章'),
    _derUtf8('ofd'),
    _derGeneralizedTime('20261127090000Z'),
    _derOctet(subOfdZip),
    // Trailing mock signature bytes after the ZIP OCTET STRING!
    _derOctet(Uint8List.fromList([0xde, 0xad, 0xbe, 0xef, 0x01, 0x02])),
  ]);
  archive.addFile(
    ArchiveFile.bytes('Doc_0/Signs/Sign_0/SignedValue.dat', sealDer),
  );
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Uint8List _makeNestedVectorSealOfd() {
  final sub = Archive();
  void add(String name, String value) =>
      sub.addFile(ArchiveFile.bytes(name, utf8.encode(value)));

  add(
    'OFD.xml',
    '''<ofd:OFD xmlns:ofd="http://www.ofdspec.org/2016" Version="1.1">
  <ofd:DocBody><ofd:DocRoot>Doc_0/Document.xml</ofd:DocRoot></ofd:DocBody>
</ofd:OFD>''',
  );
  add(
    'Doc_0/Document.xml',
    '''<ofd:Document xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:CommonData>
    <ofd:PageArea><ofd:PhysicalBox>0 0 40 40</ofd:PhysicalBox></ofd:PageArea>
  </ofd:CommonData>
  <ofd:Pages><ofd:Page ID="1" BaseLoc="Pages/Page_0/Content.xml"/></ofd:Pages>
</ofd:Document>''',
  );
  add(
    'Doc_0/Pages/Page_0/Content.xml',
    '''<ofd:Page xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:Content>
    <ofd:Layer ID="1" Type="Body">
      <ofd:PathObject Boundary="4 4 32 32" Fill="true" Stroke="true" LineWidth="1.5">
        <ofd:FillColor Value="220 20 20"/>
        <ofd:StrokeColor Value="220 20 20"/>
        <ofd:AbbreviatedData>M 0 0 L 32 0 L 32 32 L 0 32 C</ofd:AbbreviatedData>
      </ofd:PathObject>
    </ofd:Layer>
  </ofd:Content>
</ofd:Page>''',
  );
  return Uint8List.fromList(ZipEncoder().encode(sub));
}

Uint8List _makeWhiteBgRedSealPng() {
  final image = img.Image(width: 10, height: 10);
  img.fill(image, color: img.ColorRgba8(255, 255, 255, 255));
  img.fillRect(
    image,
    x1: 2,
    y1: 2,
    x2: 7,
    y2: 7,
    color: img.ColorRgba8(220, 20, 30, 255),
  );
  return Uint8List.fromList(img.encodePng(image));
}

Uint8List _derSequence(List<Uint8List> values) => _der(
  0x30,
  values.fold<Uint8List>(
    Uint8List(0),
    (buffer, value) => Uint8List.fromList([...buffer, ...value]),
  ),
);

Uint8List _derUtf8(String value) => _der(0x0c, utf8.encode(value));
Uint8List _derUtcTime(String value) => _der(0x17, ascii.encode(value));
Uint8List _derGeneralizedTime(String value) => _der(0x18, ascii.encode(value));
Uint8List _derOctet(Uint8List value) => _der(0x04, value);

Uint8List _der(int tag, List<int> value) {
  final length = value.length;
  final header = <int>[tag];
  if (length < 128) {
    header.add(length);
  } else {
    final bytes = <int>[];
    var remaining = length;
    while (remaining > 0) {
      bytes.insert(0, remaining & 0xff);
      remaining >>= 8;
    }
    header
      ..add(0x80 | bytes.length)
      ..addAll(bytes);
  }
  return Uint8List.fromList([...header, ...value]);
}

Uint8List _makeCmykOfdFixture() {
  final archive = Archive();
  void add(String name, String value) =>
      archive.addFile(ArchiveFile.bytes(name, utf8.encode(value)));
  add('OFD.xml', '''<ofd:OFD xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:DocBody><ofd:DocRoot>Doc_0/Document.xml</ofd:DocRoot></ofd:DocBody>
</ofd:OFD>''');
  add(
    'Doc_0/Document.xml',
    '''<ofd:Document xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:CommonData>
    <ofd:PageArea><ofd:PhysicalBox>0 0 80 80</ofd:PhysicalBox></ofd:PageArea>
    <ofd:PublicRes>PublicRes.xml</ofd:PublicRes>
  </ofd:CommonData>
  <ofd:Pages><ofd:Page ID="1" BaseLoc="Pages/Page_0/Content.xml"/></ofd:Pages>
</ofd:Document>''',
  );
  add(
    'Doc_0/PublicRes.xml',
    '''<ofd:Res xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:ColorSpaces><ofd:ColorSpace ID="CS_CMYK" Type="CMYK"/></ofd:ColorSpaces>
</ofd:Res>''',
  );
  add(
    'Doc_0/Pages/Page_0/Content.xml',
    '''<ofd:Page xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:Content><ofd:Layer ID="1" Type="Body">
    <ofd:PathObject Boundary="10 10 60 30" Fill="true" Stroke="false">
      <ofd:FillColor Value="0 255 255 0" ColorSpace="CS_CMYK"/>
      <ofd:AbbreviatedData>M 0 0 L 60 0 L 60 30 L 0 30 C</ofd:AbbreviatedData>
    </ofd:PathObject>
    <ofd:PathObject Boundary="10 45 60 25" Fill="true" Stroke="false">
      <ofd:FillColor Value="0 100 100 0"/>
      <ofd:AbbreviatedData>M 0 0 L 60 0 L 60 25 L 0 25 C</ofd:AbbreviatedData>
    </ofd:PathObject>
  </ofd:Layer></ofd:Content>
</ofd:Page>''',
  );
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Uint8List _makeDrawParamInheritanceOfdFixture() {
  final archive = Archive();
  void add(String name, String value) =>
      archive.addFile(ArchiveFile.bytes(name, utf8.encode(value)));
  add('OFD.xml', '''<ofd:OFD xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:DocBody><ofd:DocRoot>Doc_0/Document.xml</ofd:DocRoot></ofd:DocBody>
</ofd:OFD>''');
  add(
    'Doc_0/Document.xml',
    '''<ofd:Document xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:CommonData>
    <ofd:PageArea><ofd:PhysicalBox>0 0 80 80</ofd:PhysicalBox>
    </ofd:PageArea><ofd:PublicRes>PublicRes.xml</ofd:PublicRes>
  </ofd:CommonData>
  <ofd:Pages><ofd:Page ID="1" BaseLoc="Pages/Page_0/Content.xml"/></ofd:Pages>
</ofd:Document>''',
  );
  add(
    'Doc_0/PublicRes.xml',
    '''<ofd:Res xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:DrawParams>
    <ofd:DrawParam ID="DP_Base" LineWidth="2">
      <ofd:StrokeColor Value="100 50 0"/>
    </ofd:DrawParam>
    <ofd:DrawParam ID="DP_Child" Relative="DP_Base" Rule="EvenOdd"/>
  </ofd:DrawParams>
</ofd:Res>''',
  );
  add(
    'Doc_0/Pages/Page_0/Content.xml',
    '''<ofd:Page xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:Content><ofd:Layer ID="1" Type="Body" DrawParam="DP_Child">
    <ofd:PathObject Boundary="10 10 60 60" Stroke="true" Fill="false" DashPattern="3 1">
      <ofd:AbbreviatedData>M 0 0 L 60 60</ofd:AbbreviatedData>
    </ofd:PathObject>
  </ofd:Layer></ofd:Content>
</ofd:Page>''',
  );
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Uint8List _makeTransformedTextOfdFixture() {
  final archive = Archive();
  void add(String name, String value) =>
      archive.addFile(ArchiveFile.bytes(name, utf8.encode(value)));
  add('OFD.xml', '''<ofd:OFD xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:DocBody><ofd:DocRoot>Doc_0/Document.xml</ofd:DocRoot></ofd:DocBody>
</ofd:OFD>''');
  add(
    'Doc_0/Document.xml',
    '''<ofd:Document xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:CommonData>
    <ofd:PageArea><ofd:PhysicalBox>0 0 100 100</ofd:PhysicalBox>
    </ofd:PageArea><ofd:PublicRes>PublicRes.xml</ofd:PublicRes>
  </ofd:CommonData>
  <ofd:Pages><ofd:Page ID="1" BaseLoc="Pages/Page_0/Content.xml"/></ofd:Pages>
</ofd:Document>''',
  );
  add(
    'Doc_0/PublicRes.xml',
    '''<ofd:Res xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:Fonts><ofd:Font ID="F1" FontName="SimHei"/></ofd:Fonts>
</ofd:Res>''',
  );
  add(
    'Doc_0/Pages/Page_0/Content.xml',
    '''<ofd:Page xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:Content><ofd:Layer ID="1" Type="Body">
    <ofd:TextObject Boundary="30 10 50 60" Font="F1" Size="6" CTM="0 1 -1 0 20 20">
      <ofd:TextCode X="0" Y="8">VERTICAL</ofd:TextCode>
    </ofd:TextObject>
    <ofd:TextObject Boundary="5 75 70 15" Font="F1" Size="6" CTM="0.6 0 0 1 0 0">
      <ofd:TextCode X="0" Y="8">COMPRESSED</ofd:TextCode>
    </ofd:TextObject>
  </ofd:Layer></ofd:Content>
</ofd:Page>''',
  );
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Uint8List _makeInheritedFillOfdFixture() {
  final archive = Archive();
  void add(String name, String value) =>
      archive.addFile(ArchiveFile.bytes(name, utf8.encode(value)));
  add('OFD.xml', '''<ofd:OFD xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:DocBody><ofd:DocRoot>Doc_0/Document.xml</ofd:DocRoot></ofd:DocBody>
</ofd:OFD>''');
  add(
    'Doc_0/Document.xml',
    '''<ofd:Document xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:CommonData><ofd:PageArea><ofd:PhysicalBox>0 0 80 80</ofd:PhysicalBox>
  </ofd:PageArea></ofd:CommonData>
  <ofd:Pages><ofd:Page ID="1" BaseLoc="Pages/Page_0/Content.xml"/></ofd:Pages>
</ofd:Document>''',
  );
  add(
    'Doc_0/Pages/Page_0/Content.xml',
    '''<ofd:Page xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:Content><ofd:Layer ID="1" Type="Body">
    <ofd:PageBlock Boundary="0 0 80 80">
      <ofd:FillColor Value="255 0 0"/>
      <ofd:PathObject Boundary="10 10 30 30" Fill="true" Stroke="false">
        <ofd:AbbreviatedData>M 0 0 L 30 0 L 30 30 L 0 30 C</ofd:AbbreviatedData>
      </ofd:PathObject>
    </ofd:PageBlock>
  </ofd:Layer></ofd:Content>
</ofd:Page>''',
  );
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Uint8List _makeScopedClipAndColorOfdFixture() {
  final archive = Archive();
  void add(String name, String value) =>
      archive.addFile(ArchiveFile.bytes(name, utf8.encode(value)));
  add('OFD.xml', '''<ofd:OFD xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:DocBody><ofd:DocRoot>Doc_0/Document.xml</ofd:DocRoot></ofd:DocBody>
</ofd:OFD>''');
  add('Doc_0/Document.xml', '''<ofd:Document xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:CommonData><ofd:PageArea><ofd:PhysicalBox>0 0 100 100</ofd:PhysicalBox></ofd:PageArea></ofd:CommonData>
  <ofd:Pages><ofd:Page ID="1" BaseLoc="Pages/Page_0/Content.xml"/></ofd:Pages>
</ofd:Document>''');
  add('Doc_0/Pages/Page_0/Content.xml', '''<ofd:Page xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:Content><ofd:Layer ID="1" Type="Body">
    <ofd:PageBlock Boundary="0 0 100 100">
      <ofd:PathObject Boundary="5 5 20 20" Fill="true" Stroke="false">
        <ofd:FillColor Value="255 0 0"/>
        <ofd:Clips>
          <ofd:Clip>
            <ofd:Area><ofd:Path Boundary="0 0 5 5" AbbreviatedData="M 0 0 L 5 0 L 5 5 L 0 5 C"/></ofd:Area>
          </ofd:Clip>
        </ofd:Clips>
        <ofd:AbbreviatedData>M 0 0 L 20 0 L 20 20 L 0 20 C</ofd:AbbreviatedData>
      </ofd:PathObject>
      <ofd:PathObject Boundary="50 50 40 40" Fill="true" Stroke="false">
        <ofd:FillColor Value="0 220 0"/>
        <ofd:AbbreviatedData>M 0 0 L 40 0 L 40 40 L 0 40 C</ofd:AbbreviatedData>
      </ofd:PathObject>
    </ofd:PageBlock>
  </ofd:Layer></ofd:Content>
</ofd:Page>''');
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Uint8List _makeRotatedImageAndCompositeOfdFixture() {
  final archive = Archive();
  void add(String name, String value) =>
      archive.addFile(ArchiveFile.bytes(name, utf8.encode(value)));

  // 10x10 PNG: top half red, bottom half blue.
  final bitmap = img.Image(width: 10, height: 10);
  img.fillRect(bitmap, x1: 0, y1: 0, x2: 9, y2: 4, color: img.ColorRgba8(240, 10, 10, 255));
  img.fillRect(bitmap, x1: 0, y1: 5, x2: 9, y2: 9, color: img.ColorRgba8(10, 10, 240, 255));
  archive.addFile(ArchiveFile.bytes('Doc_0/Res/split.png', img.encodePng(bitmap)));

  add('OFD.xml', '''<ofd:OFD xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:DocBody><ofd:DocRoot>Doc_0/Document.xml</ofd:DocRoot></ofd:DocBody>
</ofd:OFD>''');
  add('Doc_0/Document.xml', '''<ofd:Document xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:CommonData>
    <ofd:PageArea><ofd:PhysicalBox>0 0 100 100</ofd:PhysicalBox></ofd:PageArea>
    <ofd:PublicRes>PublicRes.xml</ofd:PublicRes>
  </ofd:CommonData>
  <ofd:Pages><ofd:Page ID="1" BaseLoc="Pages/Page_0/Content.xml"/></ofd:Pages>
</ofd:Document>''');
  add('Doc_0/PublicRes.xml', '''<ofd:Res xmlns:ofd="http://www.ofdspec.org/2016" BaseLoc="Res">
  <ofd:MultiMedias><ofd:MultiMedia ID="M1" Type="Image" MediaFile="split.png"/></ofd:MultiMedias>
  <ofd:CompositeGraphicUnits>
    <ofd:CompositeGraphicUnit ID="CG1" Width="40" Height="30">
      <ofd:Content>
        <ofd:Layer ID="1">
          <ofd:PathObject Boundary="0 0 40 30" Fill="true" Stroke="false">
            <ofd:FillColor Value="0 20 240"/>
            <ofd:AbbreviatedData>M 0 0 L 40 0 L 40 30 L 0 30 C</ofd:AbbreviatedData>
          </ofd:PathObject>
        </ofd:Layer>
      </ofd:Content>
    </ofd:CompositeGraphicUnit>
  </ofd:CompositeGraphicUnits>
</ofd:Res>''');
  // Rotate 90 deg CW inside [0,20]x[0,20]: (0,0)->(20,0), (1,0)->(20,20), (0,1)->(0,0).
  add('Doc_0/Pages/Page_0/Content.xml', '''<ofd:Page xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:Content><ofd:Layer ID="1" Type="Body">
    <ofd:ImageObject Boundary="30 30 20 20" ResourceID="M1" CTM="0 20 -20 0 20 0"/>
    <ofd:CompositeObject Boundary="10 60 40 30" ResourceID="CG1"/>
  </ofd:Layer></ofd:Content>
</ofd:Page>''');
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Uint8List _makeMixedFontContinuationOfdFixture() {
  final archive = Archive();
  void add(String name, String value) =>
      archive.addFile(ArchiveFile.bytes(name, utf8.encode(value)));
  // Mock embedded OTTO CFF bytes that must safely fall back instead of crashing TtfWriter.
  archive.addFile(ArchiveFile.bytes('Doc_0/Res/fake.otf', Uint8List.fromList([0x4f, 0x54, 0x54, 0x4f, 0, 1, 0, 0, 0, 0, 0, 0])));
  add('OFD.xml', '''<ofd:OFD xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:DocBody><ofd:DocRoot>Doc_0/Document.xml</ofd:DocRoot></ofd:DocBody>
</ofd:OFD>''');
  add('Doc_0/Document.xml', '''<ofd:Document xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:CommonData>
    <ofd:PageArea><ofd:PhysicalBox>0 0 120 80</ofd:PhysicalBox></ofd:PageArea>
    <ofd:PublicRes>PublicRes.xml</ofd:PublicRes>
  </ofd:CommonData>
  <ofd:Pages><ofd:Page ID="1" BaseLoc="Pages/Page_0/Content.xml"/></ofd:Pages>
</ofd:Document>''');
  add('Doc_0/PublicRes.xml', '''<ofd:Res xmlns:ofd="http://www.ofdspec.org/2016" BaseLoc="Res">
  <ofd:Fonts>
    <ofd:Font ID="F1" FontName="Courier New" FontFile="fake.otf"/>
  </ofd:Fonts>
</ofd:Res>''');
  add('Doc_0/Pages/Page_0/Content.xml', '''<ofd:Page xmlns:ofd="http://www.ofdspec.org/2016">
  <ofd:Content><ofd:Layer ID="1" Type="Body">
    <ofd:TextObject Boundary="10 10 100 30" Font="F1" Size="6" HScale="0.7">
      <ofd:TextCode X="0" Y="8">A 测试</ofd:TextCode>
      <ofd:TextCode>B</ofd:TextCode>
    </ofd:TextObject>
  </ofd:Layer></ofd:Content>
</ofd:Page>''');
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Uint8List _makeGovDocOfdWithWarningFixture() {
  final baseZip = ZipDecoder().decodeBytes(_makeGovDocOfdFixture());
  final out = Archive();
  for (final file in baseZip) {
    if (file.name == 'Doc_0/Document.xml') {
      final xmlStr = utf8.decode(file.content).replaceFirst(
        '<ofd:PublicRes>PublicRes.xml</ofd:PublicRes>',
        '<ofd:PublicRes>PublicRes.xml</ofd:PublicRes><ofd:DocumentRes>MissingRes.xml</ofd:DocumentRes>',
      );
      out.addFile(ArchiveFile.bytes(file.name, utf8.encode(xmlStr)));
    } else {
      out.addFile(ArchiveFile.bytes(file.name, Uint8List.fromList(file.content)));
    }
  }
  return Uint8List.fromList(ZipEncoder().encode(out));
}

({int left, int top, int right, int bottom})? _darkPixelBounds(
  Uint8List pixels,
  int width,
  int height,
  ({int left, int top, int right, int bottom}) region,
) {
  var left = width;
  var top = height;
  var right = -1;
  var bottom = -1;
  for (
    var y = region.top.clamp(0, height);
    y < region.bottom && y < height;
    y++
  ) {
    for (
      var x = region.left.clamp(0, width);
      x < region.right && x < width;
      x++
    ) {
      final index = (y * width + x) * 4;
      final b = pixels[index];
      final g = pixels[index + 1];
      final r = pixels[index + 2];
      if (r < 160 && g < 160 && b < 160) {
        left = left < x ? left : x;
        top = top < y ? top : y;
        right = right > x ? right : x;
        bottom = bottom > y ? bottom : y;
      }
    }
  }
  if (right < left || bottom < top) return null;
  return (left: left, top: top, right: right, bottom: bottom);
}
