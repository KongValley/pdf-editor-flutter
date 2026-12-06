import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../state/editor_controller.dart';
import '../theme/app_theme.dart';
import 'app_brand_logo.dart';
import 'hover_feedback.dart';

class WelcomeView extends StatelessWidget {
  const WelcomeView({
    super.key,
    required this.controller,
    required this.onOpenFile,
    required this.onMergePdf,
    required this.onImageToPdf,
    required this.onOpenPath,
    this.onOpenCommandPalette,
  });

  final EditorController controller;
  final VoidCallback onOpenFile;
  final VoidCallback onMergePdf;
  final VoidCallback onImageToPdf;
  final Future<void> Function(String path) onOpenPath;
  final VoidCallback? onOpenCommandPalette;

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    return LayoutBuilder(
      builder: (context, constraints) {
        final hasRecent = controller.recentFiles.isNotEmpty;
        final isWide = constraints.maxWidth >= 1100 && hasRecent;
        final isNarrowMobile = constraints.maxWidth < 520;
        final cardMaxWidth = isWide
            ? math.max(320.0, math.min(1060.0, constraints.maxWidth - 48.0))
            : math.max(240.0, math.min(620.0, constraints.maxWidth - 24.0));
        final cardPadding = isNarrowMobile
            ? 16.0
            : (constraints.maxWidth < 1080 ? 20.0 : 28.0);

        final actionColumn = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                AppBrandLogo(
                  size: 46,
                  borderRadius: BorderRadius.circular(AppTheme.panelRadius),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'PDF 编辑器',
                        style: TextStyle(
                          fontSize: AppTypography.display,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '本地离线阅读、批注与 PDF / OFD 页面处理工作台',
                        style: TextStyle(
                          fontSize: AppTypography.body,
                          color: c.mutedText,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
              decoration: BoxDecoration(
                color: c.subtleFill,
                borderRadius: BorderRadius.circular(AppTheme.panelRadius),
                border: Border.all(color: c.border),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.file_upload_outlined,
                    size: 20,
                    color: c.accent,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      Platform.isAndroid || isNarrowMobile
                          ? '点击下方入口从手机选择 PDF / OFD 或图片开始编辑'
                          : '拖放 PDF / OFD 或 PNG/JPEG 图片到窗口任意位置，或点击下方入口开始',
                      style: TextStyle(
                        fontSize: AppTypography.caption,
                        color: c.mutedText,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            FilledButton.icon(
              onPressed: onOpenFile,
              icon: const Icon(Icons.folder_open_rounded, size: 18),
              label: Text(
                isNarrowMobile
                    ? '打开 PDF / OFD 文件'
                    : '打开 PDF / OFD 文件 (Ctrl+O)',
              ),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppTheme.controlRadius),
                ),
              ),
            ),
            const SizedBox(height: 10),
            if (onOpenCommandPalette != null)
              Align(
                alignment: Alignment.center,
                child: TextButton.icon(
                  onPressed: onOpenCommandPalette,
                  icon: const Icon(Icons.search_rounded, size: 16),
                  label: const Text('快捷命令 (Ctrl+K)'),
                ),
              ),
            if (onOpenCommandPalette != null) const SizedBox(height: 2),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: onMergePdf,
                    icon: const Icon(Icons.merge_type_rounded, size: 18),
                    label: const Text('合并 PDF'),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppTheme.controlRadius),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: onImageToPdf,
                    icon: const Icon(Icons.photo_library_outlined, size: 18),
                    label: const Text('图片转 PDF'),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppTheme.controlRadius),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        );

        Widget buildRecentSection({required double listMaxHeight}) {
          final hasMissing = controller.recentFiles
              .any((e) => !File(e.path).existsSync());
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text(
                    '最近打开',
                    style: TextStyle(
                      fontSize: AppTypography.body,
                      fontWeight: FontWeight.w600,
                      color: c.mutedText,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '(${controller.recentFiles.length})',
                    style: TextStyle(
                      fontSize: AppTypography.caption,
                      color: c.mutedText,
                    ),
                  ),
                  const Spacer(),
                  if (hasMissing) ...[
                    _RecentManageBtn(
                      label: '清理失效',
                      onTap: controller.clearMissingRecentFiles,
                    ),
                    const SizedBox(width: 6),
                  ],
                  _RecentManageBtn(
                    label: '清空记录',
                    danger: true,
                    onTap: controller.clearAllRecentFiles,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: listMaxHeight),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: controller.recentFiles.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (context, index) {
                    final item = controller.recentFiles[index];
                    final exists = File(item.path).existsSync();
                    return DesktopHoverContainer(
                      enabled: exists,
                      onTap: exists ? () => onOpenPath(item.path) : null,
                      borderRadius: AppTheme.controlRadius,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      baseColor: c.subtleFill,
                      borderColor: c.border.withValues(alpha: 0.55),
                      hoverColor: c.hoverFill,
                      hoverBorderColor: c.hoverBorder,
                      pressedColor: c.accentSoft,
                      scaleOnPress: 0.99,
                      builder: (context, hovered, pressed) => Row(
                        children: [
                          Icon(
                            Icons.description_outlined,
                            size: 18,
                            color: exists ? c.accent : c.mutedText,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  p.basename(item.path),
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: AppTypography.body,
                                    fontWeight: FontWeight.w500,
                                    color: exists
                                        ? (hovered ? c.accent : null)
                                        : c.mutedText,
                                  ),
                                ),
                                const SizedBox(height: 1),
                                Text(
                                  item.path,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: AppTypography.caption,
                                    color: c.mutedText,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            exists ? '第 ${item.page} 页' : '文件不存在',
                            style: TextStyle(
                              fontSize: AppTypography.caption,
                              color: exists && hovered ? c.accent : c.mutedText,
                            ),
                          ),
                          const SizedBox(width: 4),
                          DesktopHoverContainer(
                            tooltip: '从最近记录移除',
                            onTap: () => controller.removeRecentFile(item.path),
                            width: 30,
                            height: 30,
                            borderRadius: 6,
                            hoverColor: c.hoverFill,
                            hoverBorderColor: c.hoverBorder,
                            pressedColor: c.accentSoft,
                            builder: (context, btnHover, _) => Center(
                              child: Icon(
                                Icons.close_rounded,
                                size: 15,
                                color: btnHover ? c.accent : c.mutedText,
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          );
        }

        return SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight:
                  (constraints.maxHeight - 32).clamp(0.0, double.infinity),
            ),
            child: Center(
              child: Container(
                constraints: BoxConstraints(maxWidth: cardMaxWidth),
                padding: EdgeInsets.all(cardPadding),
                decoration: BoxDecoration(
                  color: c.surfaceBg,
                  borderRadius: BorderRadius.circular(AppTheme.cardRadius),
                  border: Border.all(
                    color: c.border,
                    width: AppTheme.cardBorderWidth,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: c.accent.withValues(alpha: 0.08),
                      blurRadius: 28,
                      offset: const Offset(0, 10),
                    ),
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.04),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: isWide
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(width: 420, child: actionColumn),
                          const SizedBox(width: 24),
                          Expanded(
                            child: Container(
                              padding: const EdgeInsets.only(left: 24),
                              decoration: BoxDecoration(
                                border: Border(
                                  left: BorderSide(color: c.border),
                                ),
                              ),
                              child: buildRecentSection(
                                listMaxHeight: math
                                    .max(260.0, constraints.maxHeight - 200.0)
                                    .clamp(260.0, 460.0),
                              ),
                            ),
                          ),
                        ],
                      )
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          actionColumn,
                          if (hasRecent) ...[
                            const SizedBox(height: 20),
                            buildRecentSection(
                              listMaxHeight:
                                  constraints.maxHeight < 680 ? 200.0 : 280.0,
                            ),
                          ],
                        ],
                      ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _RecentManageBtn extends StatelessWidget {
  const _RecentManageBtn({
    required this.label,
    required this.onTap,
    this.danger = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    const dangerRed = Color(0xFFDC2626);
    return DesktopHoverContainer(
      onTap: onTap,
      minHeight: 28,
      borderRadius: 6,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      hoverColor: danger ? dangerRed.withValues(alpha: 0.1) : c.hoverFill,
      hoverBorderColor:
          danger ? dangerRed.withValues(alpha: 0.45) : c.hoverBorder,
      pressedColor: danger ? dangerRed.withValues(alpha: 0.18) : c.accentSoft,
      scaleOnPress: 0.96,
      builder: (context, hovered, _) => Text(
        label,
        style: TextStyle(
          fontSize: AppTypography.caption,
          color: hovered ? (danger ? dangerRed : c.accent) : c.mutedText,
          fontWeight: hovered ? FontWeight.w600 : FontWeight.w400,
        ),
      ),
    );
  }
}
