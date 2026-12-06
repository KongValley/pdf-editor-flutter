import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import 'system_fonts_service.dart';

/// 跨平台 PDF 未嵌字体 / 中文字体回退管理服务。
///
/// 解决 `pdfrx` 初始化 `FPDF_SetSystemFontInfo` 后覆盖 PDFium 默认系统字库枚举、
/// 以及 `pdfrx_engine` 对 Android、中文名（宋体/仿宋/楷体/黑体等）和 GBK/Big5 字符集
/// 缺失回退导致未嵌入字体的中文 PDF 渲染空白的问题。
class PdfFontFallbackService {
  PdfFontFallbackService._();

  static final CrossPlatformCjkPdfFontResolver _cjkResolver =
      CrossPlatformCjkPdfFontResolver();

  static PdfFontManager? _fontManager;
  static Future<void>? _prewarmFuture;

  /// 全局复用的跨平台 PDF 缺失字体管理器，供 [PdfViewer.fontManager] 使用。
  static PdfFontManager get fontManager =>
      _fontManager ??= PdfFontManager.platform(resolvers: [_cjkResolver]);

  @visibleForTesting
  static void resetForTesting() {
    _fontManager = null;
    _prewarmFuture = null;
  }

  /// 预热核心中文字体映射，确保缩略图与离屏渲染/导出无需等待界面事件即可正确画出中文。
  static Future<void> ensurePrewarmed() {
    final existing = _prewarmFuture;
    if (existing != null) return existing;
    final future = _prewarmInternal();
    _prewarmFuture = future;
    return future;
  }

  static Future<void> _prewarmInternal() async {
    try {
      await fontManager.prepare();
      final prewarmMap = _buildPrewarmFaceToFiles();
      for (final entry in prewarmMap.entries) {
        final found = _cjkResolver.findFirstExistingFont(entry.value);
        if (found == null) continue;
        try {
          await PdfrxEntryFunctions.instance.addFontFile(
            face: entry.key,
            filePath: found,
          );
        } catch (_) {}
      }
      await PdfrxEntryFunctions.instance.reloadFonts();
    } catch (_) {
      // 无原生 PDFium 后端（例如纯 Flutter Widget 测试环境）时安全静默跳过
    }
  }

  static Map<String, List<String>> _buildPrewarmFaceToFiles() {
    if (Platform.isWindows) {
      return const {
        'SimSun': ['simsun.ttc', 'simfang.ttf', 'simhei.ttf'],
        'NSimSun': ['simsun.ttc'],
        'FangSong': ['simfang.ttf', 'simsun.ttc'],
        'KaiTi': ['simkai.ttf', 'simsun.ttc'],
        'SimHei': ['simhei.ttf', 'msyh.ttc'],
        'Microsoft YaHei': ['msyh.ttc', 'simhei.ttf'],
        'STSong-Light': ['simsun.ttc', 'simfang.ttf'],
        'AdobeSongStd-Light': ['simsun.ttc'],
        '宋体': ['simsun.ttc', 'simfang.ttf'],
        '仿宋': ['simfang.ttf', 'simsun.ttc'],
        '楷体': ['simkai.ttf', 'simsun.ttc'],
        '黑体': ['simhei.ttf', 'msyh.ttc'],
        '微软雅黑': ['msyh.ttc', 'simhei.ttf'],
      };
    }
    if (Platform.isAndroid) {
      return const {
        'SimSun': _CrossPlatformFontCandidates.androidSansCjk,
        'NSimSun': _CrossPlatformFontCandidates.androidSansCjk,
        'FangSong': _CrossPlatformFontCandidates.androidSansCjk,
        'KaiTi': _CrossPlatformFontCandidates.androidKaiTiCjk,
        'SimHei': _CrossPlatformFontCandidates.androidSansCjk,
        'Microsoft YaHei': _CrossPlatformFontCandidates.androidSansCjk,
        'STSong-Light': _CrossPlatformFontCandidates.androidSansCjk,
        'AdobeSongStd-Light': _CrossPlatformFontCandidates.androidSansCjk,
        '宋体': _CrossPlatformFontCandidates.androidSansCjk,
        '仿宋': _CrossPlatformFontCandidates.androidSansCjk,
        '楷体': _CrossPlatformFontCandidates.androidKaiTiCjk,
        '黑体': _CrossPlatformFontCandidates.androidSansCjk,
        '微软雅黑': _CrossPlatformFontCandidates.androidSansCjk,
      };
    }
    return const {};
  }
}

class _CrossPlatformFontCandidates {
  const _CrossPlatformFontCandidates._();

  static const List<String> androidSansCjk = [
    'DroidSansFallback.ttf',
    'MiSansVF.ttf',
    'MiSans-Regular.ttf',
    'MiSansC_3.005.ttf',
    'HarmonyOS_Sans_SC_Regular.ttf',
    'HarmonyOS_Sans_SC.ttf',
    'OPPOSans-Regular.ttf',
    'NotoSansSC-Regular.ttf',
    'NotoSansCJK-Regular.ttc',
    'NotoSerifCJK-Regular.ttc',
  ];

  static const List<String> androidKaiTiCjk = [
    'Coca-ColaCareFontKaiTi.TTF',
    ...androidSansCjk,
  ];
}

enum _CjkSemanticStyle { kaiti, fangsong, yahei, simhei, songti }

/// 支持 Windows / Android / macOS / Linux 的 CJK 与中文别名字体解析器。
class CrossPlatformCjkPdfFontResolver implements PdfFontResolver {
  CrossPlatformCjkPdfFontResolver({
    this.isWindowsOverride,
    this.isAndroidOverride,
    this.fontDirsOverride,
  });

  final bool? isWindowsOverride;
  final bool? isAndroidOverride;
  final List<String>? fontDirsOverride;

  bool get _isWindows => isWindowsOverride ?? Platform.isWindows;
  bool get _isAndroid => isAndroidOverride ?? Platform.isAndroid;

  static final RegExp _cjkCharRe = RegExp(r'[\u4e00-\u9fff]');
  static final RegExp _stripAsciiPunctRe = RegExp(r'[\s_\-,.:;()]+');

  /// 去除 PDF 子集随机前缀（如 `ABCDEF+FangSong`）并保留中文与字母数字。
  static String normalizeFacePreserveCjk(String rawFace) {
    final trimmed = rawFace.trim();
    final plusIdx = trimmed.indexOf('+');
    final base = plusIdx >= 0 ? trimmed.substring(plusIdx + 1) : trimmed;
    return base.replaceAll(_stripAsciiPunctRe, '').toLowerCase();
  }

  /// 将目标字面名归类为语义中文字体族。
  static _CjkSemanticStyle? _classifyCjkStyle(String normalizedFace) {
    if (normalizedFace.contains('楷体') ||
        normalizedFace.contains('kaiti') ||
        normalizedFace.contains('simkai') ||
        normalizedFace.contains('stkaiti') ||
        normalizedFace.contains('adobekaiti') ||
        normalizedFace.contains('fzkt') ||
        normalizedFace.contains('dfkaishu') ||
        normalizedFace.contains('biaokai') ||
        normalizedFace.contains('¿¬ìå')) {
      return _CjkSemanticStyle.kaiti;
    }
    if (normalizedFace.contains('仿宋') ||
        normalizedFace.contains('fangsong') ||
        normalizedFace.contains('simfang') ||
        normalizedFace.contains('stfangsong') ||
        normalizedFace.contains('adobefangsong') ||
        normalizedFace.contains('fzfs') ||
        normalizedFace.contains('·âëî')) {
      return _CjkSemanticStyle.fangsong;
    }
    if (normalizedFace.contains('雅黑') ||
        normalizedFace.contains('yahei') ||
        normalizedFace.contains('msyh') ||
        normalizedFace.contains('pingfang') ||
        normalizedFace.contains('苹方') ||
        normalizedFace.contains('stheiti') ||
        normalizedFace.contains('stxihei') ||
        normalizedFace.contains('misans') ||
        normalizedFace.contains('î¢èíñåºú')) {
      return _CjkSemanticStyle.yahei;
    }
    if (normalizedFace.contains('黑体') ||
        normalizedFace.contains('simhei') ||
        normalizedFace.contains('heiti') ||
        normalizedFace.contains('adobeheiti') ||
        normalizedFace.contains('fzht') ||
        normalizedFace.contains('hyqihei') ||
        normalizedFace.contains('幼圆') ||
        normalizedFace.contains('youyuan') ||
        normalizedFace.contains('隶书') ||
        normalizedFace.contains('lisu') ||
        normalizedFace.contains('notosanscjk') ||
        normalizedFace.contains('sourcehansans') ||
        normalizedFace.contains('ºúìå')) {
      return _CjkSemanticStyle.simhei;
    }
    if (normalizedFace.contains('宋体') ||
        normalizedFace.contains('simsun') ||
        normalizedFace.contains('nsimsun') ||
        normalizedFace.contains('stsong') ||
        normalizedFace.contains('adobesong') ||
        normalizedFace.contains('songti') ||
        normalizedFace.contains('mingliu') ||
        normalizedFace.contains('小标宋') ||
        normalizedFace.contains('书宋') ||
        normalizedFace.contains('fzxbs') ||
        normalizedFace.contains('fzss') ||
        normalizedFace.contains('notoserifcjk') ||
        normalizedFace.contains('sourcehanserif') ||
        normalizedFace.contains('ëîìå')) {
      return _CjkSemanticStyle.songti;
    }
    return null;
  }

  static bool _looksLikeCjkQuery(PdfFontQuery query, String normalizedFace) {
    if (query.charset == PdfFontCharset.gb2312 ||
        query.charset == PdfFontCharset.chineseBig5 ||
        query.charset == PdfFontCharset.shiftJis ||
        query.charset == PdfFontCharset.hangul) {
      return true;
    }
    if (normalizedFace.contains('\uFFFD') ||
        _cjkCharRe.hasMatch(normalizedFace)) {
      return true;
    }
    const cjkMarkers = [
      'gb2312',
      'gbk',
      'gb1',
      'big5',
      'cns1',
      'cjk',
      'adobegb',
      'adobecns',
      'unigb',
      'fz',
      'hy',
      'stsong',
      'stheiti',
      'stkaiti',
      'stfang',
      'song',
      'hei',
      'kai',
      'fang',
      'ming',
    ];
    return cjkMarkers.any(normalizedFace.contains);
  }

  String? findFirstExistingFont(List<String> fileNames) {
    final dirs = fontDirsOverride ?? SystemFontsService.platformFontDirs();
    for (final name in fileNames) {
      for (final dir in dirs) {
        final candidate = p.join(dir, name);
        try {
          if (File(candidate).existsSync()) return candidate;
        } catch (_) {}
      }
    }
    return null;
  }

  List<String> _candidateFilesForStyle(_CjkSemanticStyle style) {
    if (_isWindows) {
      return switch (style) {
        _CjkSemanticStyle.kaiti => const ['simkai.ttf', 'simsun.ttc'],
        _CjkSemanticStyle.fangsong => const ['simfang.ttf', 'simsun.ttc'],
        _CjkSemanticStyle.yahei => const ['msyh.ttc', 'simhei.ttf'],
        _CjkSemanticStyle.simhei => const ['simhei.ttf', 'msyh.ttc'],
        _CjkSemanticStyle.songti => const [
            'simsun.ttc',
            'simfang.ttf',
            'msyh.ttc',
          ],
      };
    }
    if (_isAndroid) {
      return switch (style) {
        _CjkSemanticStyle.kaiti => _CrossPlatformFontCandidates.androidKaiTiCjk,
        _ => _CrossPlatformFontCandidates.androidSansCjk,
      };
    }
    if (Platform.isMacOS) {
      return switch (style) {
        _CjkSemanticStyle.yahei ||
        _CjkSemanticStyle.simhei =>
          const ['PingFang.ttc', 'STHeiti Light.ttc', 'Hiragino Sans GB.ttc'],
        _ => const ['Songti.ttc', 'STFangsong.ttf', 'PingFang.ttc'],
      };
    }
    return const [
      'opentype/noto/NotoSansCJK-Regular.ttc',
      'opentype/noto/NotoSerifCJK-Regular.ttc',
      'truetype/noto/NotoSansCJK-Regular.ttc',
      'NotoSansCJK-Regular.ttc',
    ];
  }

  String? _resolveAndroidLatinOrSymbol(PdfFontQuery query, String norm) {
    if (query.isFixed ||
        norm.contains('courier') ||
        norm.contains('consolas') ||
        norm.contains('mono')) {
      return findFirstExistingFont(const [
        'DroidSansMono.ttf',
        'RobotoMono-Regular.ttf',
        ..._CrossPlatformFontCandidates.androidSansCjk,
      ]);
    }
    if (norm.contains('times') ||
        norm.contains('serif') ||
        norm.contains('georgia')) {
      return findFirstExistingFont(const [
        'NotoSerif-Regular.ttf',
        'DroidSerif-Regular.ttf',
        'Roboto-Regular.ttf',
        ..._CrossPlatformFontCandidates.androidSansCjk,
      ]);
    }
    if (norm.contains('arial') ||
        norm.contains('helvetica') ||
        norm.contains('sans') ||
        norm.contains('calibri')) {
      return findFirstExistingFont(const [
        'Roboto-Regular.ttf',
        'DroidSans.ttf',
        ..._CrossPlatformFontCandidates.androidSansCjk,
      ]);
    }
    return null;
  }

  @override
  Future<PdfFontResolution?> resolve(
    PdfFontQuery query,
    PdfFontResolveContext context,
  ) async {
    final normalized = normalizeFacePreserveCjk(query.face);

    // 1. 精确中文语义族匹配（宋体 / 仿宋 / 楷体 / 黑体 / 雅黑 / 华文 / Adobe-GB1 等）
    final style = _classifyCjkStyle(normalized);
    if (style != null) {
      final path = findFirstExistingFont(_candidateFilesForStyle(style));
      if (path != null) {
        return PdfFontResolution.localFontFile(
          fontFilePath: path,
          targetFace: query.face,
          resolvedFace: p.basenameWithoutExtension(path),
        );
      }
    }

    // 2. Android 上的西文 Base14（Courier / Times / Helvetica / Arial）映射
    if (_isAndroid) {
      final androidLatin = _resolveAndroidLatinOrSymbol(query, normalized);
      if (androidLatin != null) {
        return PdfFontResolution.localFontFile(
          fontFilePath: androidLatin,
          targetFace: query.face,
          resolvedFace: p.basenameWithoutExtension(androidLatin),
        );
      }
    }

    // 3. 在真实系统已安装字体中按字体名/中文别名检索（支持方正/汉仪/用户安装字库）
    if (fontDirsOverride == null) {
      final plusIdx = query.face.indexOf('+');
      final rawName =
          plusIdx >= 0 ? query.face.substring(plusIdx + 1) : query.face;
      final installed = await SystemFontsService.findFont(rawName);
      if (installed != null && File(installed.filePath).existsSync()) {
        if (installed.faceIndex == 0) {
          return PdfFontResolution.localFontFile(
            fontFilePath: installed.filePath,
            targetFace: query.face,
            resolvedFace: installed.family,
          );
        }
        return PdfFontResolution(
          targetFace: query.face,
          resolvedFace: installed.family,
          source: Uri.file(installed.filePath),
          loadData: ({onProgress}) =>
              SystemFontsService.readFaceBytes(installed),
        );
      }
    }

    // 4. 字符集（GB2312=134 / Big5=136 / ShiftJIS / Hangul）与乱码/CJK 关键词最终兜底
    if (_looksLikeCjkQuery(query, normalized) || _isAndroid) {
      final fallbackPath = fontDirsOverride != null
          ? findFirstExistingFont(const [
              ..._CrossPlatformFontCandidates.androidSansCjk,
              'simhei.ttf',
              'simsun.ttc',
              'msyh.ttc',
            ])
          : SystemFontsService.findDefaultCjkFontPath();
      if (fallbackPath != null && File(fallbackPath).existsSync()) {
        return PdfFontResolution.localFontFile(
          fontFilePath: fallbackPath,
          targetFace: query.face,
          resolvedFace: p.basenameWithoutExtension(fallbackPath),
        );
      }
    }

    return null;
  }
}
