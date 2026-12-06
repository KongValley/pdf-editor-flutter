import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../services/system_fonts_service.dart';
import 'ofd_models.dart';

class OfdFontResolver {
  const OfdFontResolver();

  static const Set<int> _ttfOutlineVersions = {
    0x00010000,
    0x74727565, // 'true'
  };

  static const Set<String> _requiredTtfTables = {
    'head',
    'hhea',
    'hmtx',
    'maxp',
    'name',
    'cmap',
    'loca',
    'glyf',
  };

  /// Verifies that standalone font bytes use TrueType outlines (`loca`/`glyf`)
  /// rather than CFF (`OTTO`) or truncated tables so `PdfTtfFont` / `TtfWriter`
  /// can safely subset and embed them.
  static bool isTrueTypeOutlineFont(Uint8List bytes) {
    if (bytes.length < 12) return false;
    final bd = ByteData.sublistView(bytes);
    final sfntVersion = bd.getUint32(0);
    if (!_ttfOutlineVersions.contains(sfntVersion)) return false;
    final numTables = bd.getUint16(4);
    if (numTables == 0 || numTables > 256 || 12 + numTables * 16 > bytes.length) {
      return false;
    }
    final found = <String>{};
    for (var i = 0; i < numTables; i++) {
      final recAt = 12 + i * 16;
      final tag = latin1.decode(bytes.sublist(recAt, recAt + 4));
      final offset = bd.getUint32(recAt + 8);
      final length = bd.getUint32(recAt + 12);
      if (offset + length > bytes.length) return false;
      found.add(tag);
    }
    return found.containsAll(_requiredTtfTables);
  }

  Future<Uint8List?> resolve(OfdFontDef font) async {
    if (font.bytes != null && font.bytes!.isNotEmpty) {
      try {
        final extracted = extractStandaloneTtf(font.bytes!, font.fontIndex);
        if (isTrueTypeOutlineFont(extracted)) {
          return extracted;
        }
      } catch (_) {}
    }
    final aliases = aliasesForFamily(font.family);
    for (final alias in aliases) {
      final face = await SystemFontsService.findFont(alias);
      if (face == null) continue;
      try {
        final bytes = await SystemFontsService.readFaceBytes(face);
        if (isTrueTypeOutlineFont(bytes)) {
          return bytes;
        }
      } catch (_) {}
    }
    return _readPlatformFallback(font.family);
  }

  Future<Uint8List?> resolveDefaultCjk() async {
    final defaultPath = SystemFontsService.findDefaultCjkFontPath();
    if (defaultPath != null && File(defaultPath).existsSync()) {
      try {
        final rawBytes = await File(defaultPath).readAsBytes();
        for (final idx in const [0, 2, 1]) {
          try {
            final extracted = extractStandaloneTtf(rawBytes, idx);
            if (isTrueTypeOutlineFont(extracted)) {
              return extracted;
            }
          } catch (_) {
            break;
          }
        }
      } catch (_) {}
    }
    return _readPlatformFallback('SimSun');
  }

  static List<String> aliasesForFamily(String family) {
    final key = family.trim().toLowerCase();
    if (key.contains('小标宋') || key.contains('fzxbsjw')) {
      return const [
        '方正小标宋',
        '方正小标宋简体',
        'FZXBSJW',
        'SimSun',
        '宋体',
        'Noto Serif CJK SC',
        'Noto Sans CJK SC',
      ];
    }
    if (key.contains('宋体') ||
        key.contains('simsun') ||
        key.contains('nsimsun') ||
        key.contains('stsong') ||
        key.contains('songti')) {
      return const [
        'SimSun',
        '宋体',
        'NSimSun',
        'STSong',
        'Noto Serif CJK SC',
        'Noto Sans CJK SC',
      ];
    }
    if (key.contains('仿宋') ||
        key.contains('fangsong') ||
        key.contains('simfang')) {
      return const [
        'FangSong',
        '仿宋',
        '仿宋_GB2312',
        '方正仿宋',
        'Noto Serif CJK SC',
        'Noto Sans CJK SC',
      ];
    }
    if (key.contains('楷体') ||
        key.contains('kaiti') ||
        key.contains('simkai')) {
      return const [
        'KaiTi',
        '楷体',
        '楷体_GB2312',
        '方正楷体',
        'Noto Serif CJK SC',
        'Noto Sans CJK SC',
      ];
    }
    if (key.contains('黑体') ||
        key.contains('simhei') ||
        key.contains('微软雅黑') ||
        key.contains('microsoft yahei')) {
      return const [
        'SimHei',
        '黑体',
        'Microsoft YaHei',
        '微软雅黑',
        'Noto Sans CJK SC',
        'MiSans',
        'HarmonyOS Sans SC',
        'Droid Sans Fallback',
      ];
    }
    if (key.contains('courier') ||
        key.contains('consolas') ||
        key.contains('ocr') ||
        key.contains('等宽')) {
      return const ['Courier New', 'Courier', 'Consolas', 'Droid Sans Mono'];
    }
    return [
      family,
      'SimSun',
      'SimHei',
      'FangSong',
      'Noto Sans CJK SC',
      'MiSans',
      'Droid Sans Fallback',
    ];
  }

  static Uint8List? _readPlatformFallback(String family) {
    if (Platform.isWindows) return _readWindowsFallback(family);
    if (Platform.isAndroid) return _readAndroidFallback(family);
    return null;
  }

  static Uint8List? _readAndroidFallback(String family) {
    final key = family.trim().toLowerCase();
    final preferred = <String>[
      if (key.contains('courier') || key.contains('consolas') || key.contains('等宽'))
        ...const ['DroidSansMono.ttf', 'RobotoMono-Regular.ttf']
      else if (key.contains('楷体') || key.contains('kaiti') || key.contains('simkai'))
        ...const [
          'Coca-ColaCareFontKaiTi.TTF',
          'DroidSansFallback.ttf',
          'MiSansVF.ttf',
          'MiSans-Regular.ttf',
        ]
      else
        ...const [
          'DroidSansFallback.ttf',
          'MiSansVF.ttf',
          'MiSans-Regular.ttf',
          'MiSansC_3.005.ttf',
          'HarmonyOS_Sans_SC_Regular.ttf',
          'HarmonyOS_Sans_SC.ttf',
          'OPPOSans-Regular.ttf',
          'NotoSansSC-Regular.ttf',
          'NotoSerifSC-Regular.ttf',
          'NotoSansCJK-Regular.ttc',
          'NotoSerifCJK-Regular.ttc',
          'Roboto-Regular.ttf',
        ],
    ];
    final dirs = SystemFontsService.platformFontDirs();
    for (final fileName in preferred) {
      for (final dir in dirs) {
        final file = File('$dir/$fileName');
        if (!file.existsSync()) continue;
        try {
          final raw = file.readAsBytesSync();
          for (final idx in const [0, 2, 1]) {
            try {
              final extracted = extractStandaloneTtf(raw, idx);
              if (isTrueTypeOutlineFont(extracted)) return extracted;
            } catch (_) {
              break;
            }
          }
        } catch (_) {}
      }
    }
    return null;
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
        final extracted = extractStandaloneTtf(file.readAsBytesSync(), 0);
        if (isTrueTypeOutlineFont(extracted)) return extracted;
      } catch (_) {}
    }
    return null;
  }

  static Uint8List extractStandaloneTtf(Uint8List bytes, int index) =>
      SystemFontsService.extractFaceFromCollection(bytes, index);
}
