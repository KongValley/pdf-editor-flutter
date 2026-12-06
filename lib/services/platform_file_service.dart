import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;

import 'native_bridge.dart';
import 'recent_and_log_service.dart';

/// 跨平台导出/保存目录与 SAF 提交辅助服务。
class PlatformFileService {
  PlatformFileService._();

  /// 选择导出目录：
  /// - Windows / 桌面：使用原生文件夹选择器返回真实磁盘路径；
  /// - Android：通过 SAF `ACTION_OPEN_DOCUMENT_TREE` 获取授权目录并映射到本地暂存目录。
  static Future<String?> pickExportDirectory({String? dialogTitle}) async {
    if (Platform.isAndroid) {
      return await NativeBridge.pickSaveDirectory();
    }
    try {
      final dir = await FilePicker.pickDirectory(dialogTitle: dialogTitle);
      if (dir == null) return null;
      return dir.toFilePath(windows: Platform.isWindows);
    } catch (_) {
      return null;
    }
  }

  /// Android 默认可写导出目录（当用户未手动选择 SAF 目录时使用）。
  static Future<String> ensureDefaultExportDir() async {
    final base = await AppDataService.ensureAppDir();
    final exports = Directory(p.join(base.path, 'exports'));
    if (!exports.existsSync()) {
      exports.createSync(recursive: true);
    }
    return exports.path;
  }

  /// 将写入单文件暂存路径的数据同步提交到 Android SAF `content://` 目标。
  static Future<bool> commitSavedFile(String path) async {
    if (!Platform.isAndroid) return true;
    return await NativeBridge.commitExportedFile(path);
  }

  /// 将写入目录暂存路径的文件批量提交到 Android SAF 目录树。
  static Future<bool> commitSavedDirectory(String dirPath) async {
    if (!Platform.isAndroid) return true;
    return await NativeBridge.commitExportedDirectory(dirPath);
  }
}
