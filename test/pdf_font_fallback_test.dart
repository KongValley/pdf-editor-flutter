import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart' as engine;

import 'package:pdf_editor_flutter/services/pdf_engine_service.dart';
import 'package:pdf_editor_flutter/services/pdf_font_fallback_service.dart';

/// 构造不嵌入任何字形流、仅按字体名引用中文 /STSong-Light 与 /FangSong 的最小合法 PDF。
List<int> _buildUnembeddedChinesePdfBytes() {
  const contentStream =
      'BT /F1 28 Tf 36 140 Td <4E2D65876D4B8BD5> Tj ET\n'
      'BT /F2 28 Tf 36 70 Td <4EFF5B8B69774F53> Tj ET\n';

  final objects = <String>[
    '1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n',
    '2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n',
    '3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 420 220] '
        '/Resources << /Font << /F1 5 0 R /F2 7 0 R >> >> /Contents 4 0 R >>\nendobj\n',
    '4 0 obj\n<< /Length ${contentStream.length} >>\nstream\n$contentStream'
        'endstream\nendobj\n',
    '5 0 obj\n<< /Type /Font /Subtype /Type0 /BaseFont /FangSong '
        '/Encoding /UniGB-UCS2-H /DescendantFonts [6 0 R] >>\nendobj\n',
    '6 0 obj\n<< /Type /Font /Subtype /CIDFontType2 /BaseFont /FangSong '
        '/CIDSystemInfo << /Registry (Adobe) /Ordering (GB1) /Supplement 4 >> '
        '/DW 1000 /FontDescriptor << /Type /FontDescriptor /FontName /FangSong '
        '/Flags 4 /FontBBox [-100 -200 1000 900] /ItalicAngle 0 '
        '/Ascent 859 /Descent -141 /CapHeight 700 /StemV 70 >> >>\nendobj\n',
    '7 0 obj\n<< /Type /Font /Subtype /Type0 /BaseFont /STSong-Light '
        '/Encoding /UniGB-UCS2-H /DescendantFonts [8 0 R] >>\nendobj\n',
    '8 0 obj\n<< /Type /Font /Subtype /CIDFontType0 /BaseFont /STSong-Light '
        '/CIDSystemInfo << /Registry (Adobe) /Ordering (GB1) /Supplement 4 >> '
        '/DW 1000 /FontDescriptor << /Type /FontDescriptor /FontName /STSong-Light '
        '/Flags 4 /FontBBox [-250 -143 600 857] /ItalicAngle 0 '
        '/Ascent 857 /Descent -143 /CapHeight 700 /StemV 91 >> >>\nendobj\n',
  ];

  final sb = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[0];
  for (final obj in objects) {
    offsets.add(sb.length);
    sb.write(obj);
  }
  final xrefPos = sb.length;
  sb.writeln('xref');
  sb.writeln('0 ${objects.length + 1}');
  sb.writeln('0000000000 65535 f ');
  for (var i = 1; i <= objects.length; i++) {
    sb.writeln('${offsets[i].toString().padLeft(10, '0')} 00000 n ');
  }
  sb.writeln('trailer');
  sb.writeln('<< /Size ${objects.length + 1} /Root 1 0 R >>');
  sb.writeln('startxref');
  sb.writeln(xrefPos);
  sb.write('%%EOF\n');
  return ascii.encode(sb.toString());
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final mockDir = Directory.systemTemp.createTempSync('pdf_font_test_dir_');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => mockDir.path);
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

  test('CrossPlatformCjkPdfFontResolver handles Android, CJK aliases, mojibake and charset',
      () async {
    final fakeAndroidFonts =
        Directory.systemTemp.createTempSync('pdf_font_android_test_');
    addTearDown(() => fakeAndroidFonts.deleteSync(recursive: true));

    final misans = File(p.join(fakeAndroidFonts.path, 'MiSansVF.ttf'))
      ..writeAsBytesSync(const [0, 1, 0, 0]);
    final kaiti =
        File(p.join(fakeAndroidFonts.path, 'Coca-ColaCareFontKaiTi.TTF'))
          ..writeAsBytesSync(const [0, 1, 0, 0]);
    final roboto = File(p.join(fakeAndroidFonts.path, 'Roboto-Regular.ttf'))
      ..writeAsBytesSync(const [0, 1, 0, 0]);

    final androidResolver = CrossPlatformCjkPdfFontResolver(
      isWindowsOverride: false,
      isAndroidOverride: true,
      fontDirsOverride: [fakeAndroidFonts.path],
    );
    const ctx = PdfFontResolveContext();

    Future<String?> resolveFace(
      String face, {
      PdfFontCharset charset = PdfFontCharset.default_,
      int pitchFamily = 0,
    }) async {
      final res = await androidResolver.resolve(
        PdfFontQuery(
          face: face,
          weight: 400,
          isItalic: false,
          charset: charset,
          pitchFamily: pitchFamily,
        ),
        ctx,
      );
      return res?.fontFilePath;
    }

    expect(await resolveFace('STSong-Light'), misans.path);
    expect(await resolveFace('ABCDEF+宋体'), misans.path);
    expect(await resolveFace('FangSong_GB2312'), misans.path);
    expect(await resolveFace('KaiTi_GB2312'), kaiti.path);
    expect(await resolveFace('ËÎÌå', charset: PdfFontCharset.gb2312), misans.path);
    expect(await resolveFace('UnknownFont', charset: PdfFontCharset.gb2312), misans.path);
    expect(await resolveFace('Helvetica'), roboto.path);
  });

  test('Unembedded Chinese PDF (/FangSong and /STSong-Light) renders dark glyph ink pixels',
      () async {
    await PdfFontFallbackService.ensurePrewarmed();

    final tmpDir = Directory.systemTemp.createTempSync('pdf_unembedded_cn_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));
    final pdfPath = p.join(tmpDir.path, 'unembedded_chinese.pdf');
    await File(pdfPath).writeAsBytes(_buildUnembeddedChinesePdfBytes());

    final rendered = await PdfEngineService.renderPageBgra(
      filePath: pdfPath,
      pageIndexZeroBased: 0,
      maxSideOrScale: 1.5,
      byScale: true,
    );
    expect(rendered, isNotNull);
    final bgra = rendered!.bgra;

    var darkPixels = 0;
    for (var i = 0; i + 3 < bgra.length; i += 4) {
      final b = bgra[i];
      final g = bgra[i + 1];
      final r = bgra[i + 2];
      if (r < 120 && g < 120 && b < 120) {
        darkPixels++;
      }
    }
    expect(
      darkPixels,
      greaterThan(250),
      reason: 'Expected rendered Chinese glyph ink pixels even without embedded font streams',
    );
  });
}
