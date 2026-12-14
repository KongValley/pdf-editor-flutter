import 'package:flutter/services.dart';

class NativeOcrOrientationResult {
  const NativeOcrOrientationResult({
    required this.ok,
    this.delta = 0,
    this.confidence = 0,
  });

  final bool ok;
  final int delta;
  final double confidence;
}

class NativePrintResult {
  const NativePrintResult({
    required this.ok,
    this.canceled = false,
    this.error,
  });

  final bool ok;
  final bool canceled;
  final String? error;
}

class NativeStreamPrintStartResult {
  const NativeStreamPrintStartResult({
    required this.ok,
    this.canceled = false,
    this.jobId,
    this.copies = 1,
    this.collate = false,
    this.error,
  });

  final bool ok;
  final bool canceled;
  final String? jobId;
  final int copies;
  final bool collate;
  final String? error;
}

class NativeBridge {
  NativeBridge._();
  static const MethodChannel _channel = MethodChannel('pdf_editor_flutter/native');

  static Future<void> setTitle(String title) async {
    try {
      await _channel.invokeMethod<bool>('setTitle', {'title': title});
    } catch (_) {}
  }

  static Future<void> setDirty(bool dirty) async {
    try {
      await _channel.invokeMethod<bool>('setDirty', {'dirty': dirty});
    } catch (_) {}
  }

  static Future<bool> toggleFullscreen() async {
    try {
      return await _channel.invokeMethod<bool>('toggleFullscreen') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> openFolder(String path, {bool select = false}) async {
    try {
      return await _channel.invokeMethod<bool>('openFolder', {
            'path': path,
            'select': select,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> Function()? _closeHandler;
  static void Function(List<String> paths)? _externalFilesHandler;
  static bool _handlerRegistered = false;

  static void _ensureMethodCallHandler() {
    if (_handlerRegistered) return;
    _handlerRegistered = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'requestClose' && _closeHandler != null) {
        return await _closeHandler!();
      }
      if (call.method == 'openExternalFiles' &&
          _externalFilesHandler != null) {
        final args = call.arguments;
        if (args is Map) {
          final rawPaths = args['paths'];
          if (rawPaths is List) {
            final paths = [
              for (final item in rawPaths)
                if (item is String && item.isNotEmpty) item,
            ];
            if (paths.isNotEmpty) {
              _externalFilesHandler!(paths);
            }
          }
        }
        return true;
      }
      return null;
    });
  }

  static void setCloseRequestHandler(Future<bool> Function()? handler) {
    _closeHandler = handler;
    _ensureMethodCallHandler();
  }

  static void setExternalFilesHandler(
    void Function(List<String> paths)? handler,
  ) {
    _externalFilesHandler = handler;
    _ensureMethodCallHandler();
  }

  static Future<List<String>> consumePendingExternalFiles() async {
    try {
      final raw = await _channel.invokeListMethod<String>(
        'consumePendingExternalFiles',
      );
      return raw ?? const [];
    } catch (_) {
      return const [];
    }
  }

  static Future<bool> openExternalUrl(String url) async {
    try {
      return await _channel.invokeMethod<bool>('openExternalUrl', {
            'url': url,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> forceCloseWindow() async {
    try {
      await _channel.invokeMethod<bool>('forceClose');
    } catch (_) {}
  }

  static Future<NativeOcrOrientationResult> detectOcrOrientation({
    required Uint8List bgraBytes,
    required int width,
    required int height,
  }) async {
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'ocrDetectOrientation',
        {
          'bytes': bgraBytes,
          'width': width,
          'height': height,
        },
      );
      if (raw == null || raw['ok'] != true) {
        return const NativeOcrOrientationResult(ok: false);
      }
      final delta = (raw['delta'] as num?)?.toInt() ?? 0;
      final confidence = (raw['confidence'] as num?)?.toDouble() ?? 0.0;
      if (delta != 0 && delta != 90 && delta != 180 && delta != 270) {
        return const NativeOcrOrientationResult(ok: false);
      }
      return NativeOcrOrientationResult(
        ok: true,
        delta: delta,
        confidence: confidence,
      );
    } catch (_) {
      return const NativeOcrOrientationResult(ok: false);
    }
  }

  static Future<String?> printPrepare(String jobName) async {
    return await _channel.invokeMethod<String>('printPrepare', {
      'jobName': jobName,
    });
  }

  static Future<void> printAddPage({
    required String jobId,
    required String rawPath,
    required double widthPt,
    required double heightPt,
  }) async {
    await _channel.invokeMethod<bool>('printAddPage', {
      'jobId': jobId,
      'rawPath': rawPath,
      'widthPt': widthPt,
      'heightPt': heightPt,
    });
  }

  static Future<void> printAbort(String jobId) async {
    try {
      await _channel.invokeMethod<bool>('printAbort', {'jobId': jobId});
    } catch (_) {}
  }

  static Future<NativePrintResult> printCommit(String jobId) async {
    final raw = await _channel.invokeMapMethod<Object?, Object?>(
      'printCommit',
      {'jobId': jobId},
    );
    if (raw == null) {
      return const NativePrintResult(ok: false, error: '打印返回为空');
    }
    return NativePrintResult(
      ok: raw['ok'] == true,
      canceled: raw['canceled'] == true,
      error: raw['error'] as String?,
    );
  }

  static Future<NativeStreamPrintStartResult> printStartStream({
    required String jobName,
    required int pageCount,
    double firstWidthPt = 595.28,
    double firstHeightPt = 841.89,
  }) async {
    final raw = await _channel.invokeMapMethod<Object?, Object?>(
      'printStartStream',
      {
        'jobName': jobName,
        'pageCount': pageCount,
        'firstWidthPt': firstWidthPt,
        'firstHeightPt': firstHeightPt,
      },
    );
    if (raw == null) {
      return const NativeStreamPrintStartResult(ok: false, error: '启动打印失败');
    }
    return NativeStreamPrintStartResult(
      ok: raw['ok'] == true,
      canceled: raw['canceled'] == true,
      jobId: raw['jobId'] as String?,
      copies: (raw['copies'] as num?)?.toInt() ?? 1,
      collate: raw['collate'] == true,
      error: raw['error'] as String?,
    );
  }

  static Future<NativePrintResult> printSpoolStreamPage({
    required String jobId,
    required String rawPath,
    required double widthPt,
    required double heightPt,
  }) async {
    final raw = await _channel.invokeMapMethod<Object?, Object?>(
      'printSpoolStreamPage',
      {
        'jobId': jobId,
        'rawPath': rawPath,
        'widthPt': widthPt,
        'heightPt': heightPt,
      },
    );
    if (raw == null) {
      return const NativePrintResult(ok: false, error: '页输出返回为空');
    }
    return NativePrintResult(
      ok: raw['ok'] == true,
      error: raw['error'] as String?,
    );
  }

  static Future<void> printEndStream(
    String jobId, {
    bool abort = false,
  }) async {
    try {
      await _channel.invokeMethod<bool>('printEndStream', {
        'jobId': jobId,
        'abort': abort,
      });
    } catch (_) {}
  }

  static Future<String?> pickSaveFile({
    String? dialogTitle,
    String? fileName,
    String? filterLabel,
    String? ext,
  }) async {
    try {
      return await _channel.invokeMethod<String>('pickSaveFile', {
        'dialogTitle': ?dialogTitle,
        'fileName': ?fileName,
        'filterLabel': ?filterLabel,
        'ext': ?ext,
      });
    } catch (_) {
      return null;
    }
  }

  static Future<bool> hasSaveTarget(String path) async {
    try {
      return await _channel.invokeMethod<bool>('hasSaveTarget', {
            'path': path,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// 将暂存文件提交到用户选定的 Android SAF 目标。
  static Future<bool> commitExportedFile(String path) async {
    try {
      return await _channel.invokeMethod<bool>('commitExportedFile', {
            'path': path,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// Android SAF 目录选择：返回本地暂存目录路径并与 content:// tree URI 绑定。
  static Future<String?> pickSaveDirectory() async {
    try {
      return await _channel.invokeMethod<String>('pickSaveDirectory');
    } catch (_) {
      return null;
    }
  }

  /// Android SAF 目录提交：将暂存目录内生成的全部文件写入用户选定的 content:// tree 目录。
  static Future<bool> commitExportedDirectory(String dirPath) async {
    try {
      return await _channel.invokeMethod<bool>('commitExportedDirectory', {
            'dirPath': dirPath,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// 使用系统分享面板分享单个文件（Android 通过 FileProvider 安全授权）。
  static Future<bool> shareFile(
    String path, {
    String? mimeType,
    String? subject,
  }) async {
    try {
      return await _channel.invokeMethod<bool>('shareFile', {
            'path': path,
            'mimeType': ?mimeType,
            'subject': ?subject,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// 使用系统分享面板分享多个文件。
  static Future<bool> shareFiles(
    List<String> paths, {
    String? mimeType,
    String? subject,
  }) async {
    if (paths.isEmpty) return false;
    try {
      return await _channel.invokeMethod<bool>('shareFiles', {
            'paths': paths,
            'mimeType': ?mimeType,
            'subject': ?subject,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// 调用 Android PrintManager 直接打印准备好的 PDF 文件。
  static Future<NativePrintResult> printPdfFile({
    required String filePath,
    required String jobName,
    int pageCount = 0,
  }) async {
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'printPdfFile',
        {
          'filePath': filePath,
          'jobName': jobName,
          if (pageCount > 0) 'pageCount': pageCount,
        },
      );
      if (raw == null) {
        return const NativePrintResult(ok: false, error: '系统打印响应为空');
      }
      return NativePrintResult(
        ok: raw['ok'] == true,
        canceled: raw['canceled'] == true,
        error: raw['error'] as String?,
      );
    } catch (e) {
      return NativePrintResult(ok: false, error: '调用系统打印失败：$e');
    }
  }
}
