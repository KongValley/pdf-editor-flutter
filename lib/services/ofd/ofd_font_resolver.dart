import 'dart:io';
import 'dart:typed_data';

import '../../services/system_fonts_service.dart';
import 'ofd_models.dart';

class OfdFontResolver {
  const OfdFontResolver();

  Future<Uint8List?> resolve(OfdFontDef font) async {
    if (font.bytes != null && font.bytes!.isNotEmpty) {
      try {
        return extractStandaloneTtf(font.bytes!, font.fontIndex);
      } catch (_) {}
    }
    final aliases = aliasesForFamily(font.family);
    for (final alias in aliases) {
      final face = await SystemFontsService.findFont(alias);
      if (face == null) continue;
      try {
        return await SystemFontsService.readFaceBytes(face);
      } catch (_) {}
    }
    return _readWindowsFallback(font.family);
  }

  Future<Uint8List?> resolveDefaultCjk() async {
    final defaultPath = SystemFontsService.findDefaultCjkFontPath();
    if (defaultPath != null && File(defaultPath).existsSync()) {
      try {
        return extractStandaloneTtf(await File(defaultPath).readAsBytes(), 0);
      } catch (_) {}
    }
    return _readWindowsFallback('SimSun');
  }

  static List<String> aliasesForFamily(String family) {
    final key = family.trim().toLowerCase();
    if (key.contains('小标宋') || key.contains('fzxbsjw')) {
      return const ['方正小标宋', '方正小标宋简体', 'FZXBSJW', 'SimSun', '宋体'];
    }
    if (key.contains('宋体') ||
        key.contains('simsun') ||
        key.contains('nsimsun') ||
        key.contains('stsong') ||
        key.contains('songti')) {
      return const ['SimSun', '宋体', 'NSimSun', 'STSong'];
    }
    if (key.contains('仿宋') ||
        key.contains('fangsong') ||
        key.contains('simfang')) {
      return const ['FangSong', '仿宋', '仿宋_GB2312', '方正仿宋'];
    }
    if (key.contains('楷体') ||
        key.contains('kaiti') ||
        key.contains('simkai')) {
      return const ['KaiTi', '楷体', '楷体_GB2312', '方正楷体'];
    }
    if (key.contains('黑体') ||
        key.contains('simhei') ||
        key.contains('微软雅黑') ||
        key.contains('microsoft yahei')) {
      return const ['SimHei', '黑体', 'Microsoft YaHei', '微软雅黑'];
    }
    if (key.contains('courier') ||
        key.contains('consolas') ||
        key.contains('ocr') ||
        key.contains('等宽')) {
      return const ['Courier New', 'Courier', 'Consolas'];
    }
    return [family, 'SimSun', 'SimHei', 'FangSong'];
  }

  static Uint8List? _readWindowsFallback(String family) {
    final windir = Platform.environment['WINDIR'] ?? r'C:\Windows';
    final key = family.trim().toLowerCase();
    final preferred = <String>[
      if (key.contains('courier') || key.contains('consolas') || key.contains('等宽'))
        ...const ['cour.ttf', 'consola.ttf']
      else if (key.contains('仿宋') || key.contains('fangsong'))
        ...const ['simfang.ttf', 'simsun.ttc']
      else if (key.contains('楷体') || key.contains('kaiti'))
        ...const ['simkai.ttf', 'simsun.ttc']
      else if (key.contains('黑体') || key.contains('simhei'))
        ...const ['simhei.ttf', 'msyh.ttc']
      else if (key.contains('雅黑') || key.contains('yahei'))
        ...const ['msyh.ttc', 'simhei.ttf']
      else
        ...const ['simsun.ttc', 'simfang.ttf', 'simhei.ttf'],
      'simhei.ttf',
      'simfang.ttf',
      'simkai.ttf',
      'simsun.ttc',
      'msyh.ttc',
      'cour.ttf',
    ];
    final tried = <String>{};
    for (final fileName in preferred) {
      if (!tried.add(fileName)) continue;
      final file = File('$windir\\Fonts\\$fileName');
      if (!file.existsSync()) continue;
      try {
        return extractStandaloneTtf(file.readAsBytesSync(), 0);
      } catch (_) {}
    }
    return null;
  }

  static Uint8List extractStandaloneTtf(Uint8List bytes, int index) =>
      SystemFontsService.extractFaceFromCollection(bytes, index);
}
