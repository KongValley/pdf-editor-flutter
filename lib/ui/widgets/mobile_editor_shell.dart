import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import '../../models/annotation_model.dart';
import '../../services/native_bridge.dart';
import '../../services/pdf_engine_service.dart';
import '../../state/editor_controller.dart';
import '../dialogs/batch_dialogs.dart';
import '../dialogs/editor_dialogs.dart';
import '../theme/app_theme.dart';
import 'pdf_workspace_view.dart';
import 'right_inspector.dart';
import 'search_floating_bar.dart';
import 'thumbnails_sidebar.dart';
import 'vertical_tool_rail.dart';
import 'welcome_view.dart';

/// 手机端触控友好的 PDF / OFD 编辑器壳层。
///
/// 复用全局 [EditorController] 与 [PdfWorkspaceView] 画布，将桌面侧栏与工具栏收拢为
/// 顶部紧凑导航栏、上下文浮动条以及底部弹出抽屉，保留全部核心编辑与导出能力。
class MobileEditorShell extends StatelessWidget {
  const MobileEditorShell({
    super.key,
    required this.controller,
    required this.workspaceKey,
    required this.workspaceFocusNode,
    required this.onOpenFile,
    required this.onSelectTab,
    required this.onCloseTab,
    required this.onMergePdf,
    required this.onImageToPdf,
    required this.onOpenPath,
    required this.onSave,
    required this.onSaveAs,
    required this.onExportCurrentPng,
    required this.onExportPagesDialog,
    required this.onPrintDialog,
    required this.onDeletePagesDialog,
    required this.onExtractPagesDialog,
    required this.onSecurityDecrypt,
    required this.onCompressPdf,
    required this.onApplyRedactions,
    required this.onOpenCommandPalette,
    required this.onContextMenu,
  });

  final EditorController controller;
  final GlobalKey<PdfWorkspaceViewState> workspaceKey;
  final FocusNode workspaceFocusNode;
  final VoidCallback onOpenFile;
  final Future<void> Function(String path) onSelectTab;
  final Future<void> Function(String path) onCloseTab;
  final VoidCallback onMergePdf;
  final VoidCallback onImageToPdf;
  final Future<void> Function(String path) onOpenPath;
  final Future<bool> Function() onSave;
  final Future<bool> Function() onSaveAs;
  final Future<void> Function() onExportCurrentPng;
  final Future<void> Function() onExportPagesDialog;
  final Future<void> Function() onPrintDialog;
  final Future<void> Function({String? initialRange}) onDeletePagesDialog;
  final Future<void> Function() onExtractPagesDialog;
  final Future<void> Function() onSecurityDecrypt;
  final Future<void> Function() onCompressPdf;
  final Future<void> Function() onApplyRedactions;
  final VoidCallback onOpenCommandPalette;
  final Future<void> Function({
    required int pageZeroBased,
    required Offset globalPos,
    String? annotId,
  }) onContextMenu;

  static const double topBarHeight = 52.0;
  static const double bottomBarHeight = 58.0;
  static const double pageFilmstripHeight = 88.0;

  @override
  Widget build(BuildContext context) {
    final ctrl = controller;
    final hasDoc = ctrl.hasDocument;
    final showFilmstrip =
        hasDoc && MediaQuery.viewInsetsOf(context).bottom <= 80;

    return Column(
      children: [
        _MobileTopBar(
          controller: ctrl,
          onOpenFilesSheet: () => _showTabsAndFilesSheet(context),
          onJumpToPage: () => _showJumpToPageDialog(context),
          onSave: onSave,
          onShare: () => unawaited(_shareCurrentDocument()),
          onMore: () => _showMoreActionsSheet(context),
          onOpenFile: onOpenFile,
        ),
        Expanded(
          child: hasDoc
              ? LayoutBuilder(
                  builder: (context, canvasBox) {
                    final searchMaxW =
                        math.min(360.0, math.max(220.0, canvasBox.maxWidth - 20));
                    return Stack(
                      children: [
                        Positioned.fill(
                          child: PdfWorkspaceView(
                            key: workspaceKey,
                            controller: ctrl,
                            focusNode: workspaceFocusNode,
                            onContextMenu: (pIdx, pos, annotId) => onContextMenu(
                              pageZeroBased: pIdx,
                              globalPos: pos,
                              annotId: annotId,
                            ),
                          ),
                        ),
                        if (ctrl.searchOpen)
                          Positioned(
                            top: 8,
                            left: 10,
                            right: 10,
                            child: Align(
                              alignment: Alignment.topCenter,
                              child: SearchFloatingBar(
                                controller: ctrl,
                                maxWidth: searchMaxW,
                              ),
                            ),
                          ),
                        if (ctrl.tool != EditorTool.select ||
                            ctrl.selectedIds.isNotEmpty)
                          Positioned(
                            left: 12,
                            right: 12,
                            bottom: 10,
                            child: _MobileContextBanner(
                              controller: ctrl,
                              onOpenStyleSheet: () => _showStyleSheet(context),
                              onApplyRedactions: onApplyRedactions,
                              onOpenContextMenuForSelection: () {
                                final single = ctrl.singleSelectedAnnotation;
                                final box = context.findRenderObject() as RenderBox?;
                                final center = box == null
                                    ? const Offset(180, 320)
                                    : box.localToGlobal(
                                        Offset(box.size.width / 2, box.size.height * 0.45),
                                      );
                                unawaited(
                                  onContextMenu(
                                    pageZeroBased:
                                        single?.page ?? (ctrl.currentPage - 1),
                                    globalPos: center,
                                    annotId: single?.id,
                                  ),
                                );
                              },
                            ),
                          ),
                      ],
                    );
                  },
                )
              : WelcomeView(
                  controller: ctrl,
                  onOpenFile: onOpenFile,
                  onMergePdf: onMergePdf,
                  onImageToPdf: onImageToPdf,
                  onOpenPath: onOpenPath,
                  onOpenCommandPalette: null,
                ),
        ),
        if (showFilmstrip)
          _MobilePageFilmstrip(
            controller: ctrl,
            onOpenPagesManager: () => _showPagesSheet(context),
            onPageLongPress: (pageZeroBased, pos) => onContextMenu(
              pageZeroBased: pageZeroBased,
              globalPos: pos,
            ),
          ),
        if (hasDoc)
          _MobileBottomBar(
            controller: ctrl,
            onOpenFiles: () => _showTabsAndFilesSheet(context),
            onOpenTools: () => _showToolsSheet(context),
            onOpenInspector: () => _showInspectorSheet(context),
            onOpenMore: () => _showMoreActionsSheet(context),
          ),
      ],
    );
  }

  Future<void> _shareCurrentDocument() async {
    final ctrl = controller;
    if (!ctrl.hasDocument || ctrl.activeRenderPath == null) return;
    ctrl.flushPendingInlineEdits();

    final needsTempBuild =
        !ctrl.encrypted && (ctrl.dirty || ctrl.annotations.isNotEmpty || ctrl.isOfdSource);
    if (!needsTempBuild) {
      final path = ctrl.filePath ?? ctrl.activeRenderPath!;
      final ok = await NativeBridge.shareFile(
        path,
        mimeType: ctrl.isOfdSource ? 'application/ofd' : 'application/pdf',
        subject: ctrl.displayFileName,
      );
      if (!ok) ctrl.showToast('未能调起系统分享', isError: true);
      return;
    }

    await ctrl.runBusy('正在生成待分享 PDF…', () async {
      final shareDir = Directory(
        p.join(
          Directory.systemTemp.path,
          'pdf_ed_share',
          '${DateTime.now().millisecondsSinceEpoch}',
        ),
      );
      if (!shareDir.existsSync()) shareDir.createSync(recursive: true);
      final safeStem = ctrl.fileStem.isEmpty ? 'document' : ctrl.fileStem;
      final outPath = p.join(shareDir.path, '$safeStem.pdf');
      final res = await PdfEngineService.saveWithAnnotations(
        sourcePath: ctrl.activeRenderPath!,
        targetPath: outPath,
        annotations: ctrl.annotations,
        password: ctrl.password,
        resolvedImages: ctrl.imageBytesCache,
      );
      if (!res.ok) {
        ctrl.showToast(res.error ?? '生成分享文件失败', isError: true);
        return;
      }
      final shared = await NativeBridge.shareFile(
        outPath,
        mimeType: 'application/pdf',
        subject: '$safeStem.pdf',
      );
      if (!shared) ctrl.showToast('未能调起系统分享', isError: true);
    });
  }

  Future<void> _openSheet(
    BuildContext context, {
    required WidgetBuilder builder,
    double? heightFactor,
  }) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: context.appColors.surfaceBg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) {
        final content = builder(ctx);
        if (heightFactor != null) {
          return FractionallySizedBox(
            heightFactor: heightFactor,
            child: content,
          );
        }
        return Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
          child: content,
        );
      },
    );
  }

  void _showTabsAndFilesSheet(BuildContext context) {
    final c = context.appColors;
    unawaited(
      _openSheet(
        context,
        builder: (ctx) => ListenableBuilder(
          listenable: controller,
          builder: (ctx, _) {
            final tabs = controller.openTabs;
            return SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Text(
                          '文档与标签页 (${tabs.length})',
                          style: const TextStyle(
                            fontSize: AppTypography.title,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const Spacer(),
                        IconButton(
                          icon: const Icon(Icons.close_rounded),
                          onPressed: () => Navigator.of(ctx).pop(),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          onPressed: () {
                            Navigator.of(ctx).pop();
                            onOpenFile();
                          },
                          icon: const Icon(Icons.folder_open_rounded, size: 17),
                          label: const Text('打开文件'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () {
                            Navigator.of(ctx).pop();
                            onMergePdf();
                          },
                          icon: const Icon(Icons.merge_type_rounded, size: 17),
                          label: const Text('合并 PDF'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () {
                            Navigator.of(ctx).pop();
                            onImageToPdf();
                          },
                          icon: const Icon(Icons.photo_library_outlined, size: 17),
                          label: const Text('图片转 PDF'),
                        ),
                      ],
                    ),
                    if (tabs.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: MediaQuery.sizeOf(ctx).height * 0.42,
                        ),
                        child: ListView.separated(
                          shrinkWrap: true,
                          itemCount: tabs.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 6),
                          itemBuilder: (_, idx) {
                            final tab = tabs[idx];
                            final active = controller.isTabActive(tab.path);
                            return Material(
                              color: active ? c.accentSoft : c.subtleFill,
                              borderRadius: BorderRadius.circular(10),
                              child: ListTile(
                                dense: true,
                                leading: Icon(
                                  Icons.description_outlined,
                                  color: active ? c.accent : c.mutedText,
                                ),
                                title: Text(
                                  tab.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontWeight: active
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                  ),
                                ),
                                subtitle: Text(
                                  '第 ${tab.page}/${tab.pageCount} 页${tab.dirty ? " · 未保存" : ""}',
                                  style: TextStyle(
                                    fontSize: AppTypography.caption,
                                    color: c.mutedText,
                                  ),
                                ),
                                trailing: IconButton(
                                  icon: const Icon(Icons.close_rounded, size: 18),
                                  onPressed: () {
                                    Navigator.of(ctx).pop();
                                    unawaited(onCloseTab(tab.path));
                                  },
                                ),
                                onTap: () {
                                  Navigator.of(ctx).pop();
                                  if (!active) unawaited(onSelectTab(tab.path));
                                },
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  void _showPagesSheet(BuildContext context) {
    unawaited(
      _openSheet(
        context,
        heightFactor: 0.84,
        builder: (ctx) => ListenableBuilder(
          listenable: controller,
          builder: (ctx, _) {
            final screenW = MediaQuery.sizeOf(ctx).width;
            final thumbPreviewH = math.min(
              250.0,
              math.max(200.0, screenW * 0.56),
            );
            return ThumbnailsSidebar(
              controller: controller,
              width: screenW,
              compact: false,
              previewHeight: thumbPreviewH,
              isOverlay: true,
              onClose: () => Navigator.of(ctx).pop(),
            onDeleteDialog: () {
              Navigator.of(ctx).pop();
              unawaited(onDeletePagesDialog());
            },
            onExtractDialog: () {
              Navigator.of(ctx).pop();
              unawaited(onExtractPagesDialog());
            },
            onSplitDialog: () {
              Navigator.of(ctx).pop();
              unawaited(showSplitDialog(context, controller));
            },
            onExportDialog: () {
              Navigator.of(ctx).pop();
              unawaited(onExportPagesDialog());
            },
            onOrientationDialog: () {
              Navigator.of(ctx).pop();
              unawaited(showOrientationUnifyDialog(context, controller));
            },
            onPageNumberDialog: () {
              Navigator.of(ctx).pop();
              unawaited(showPageNumberDialog(context, controller));
            },
            onWatermarkDialog: () {
              Navigator.of(ctx).pop();
              unawaited(showWatermarkDialog(context, controller));
            },
            onMergeDialog: () {
              Navigator.of(ctx).pop();
              onMergePdf();
            },
              onCropDialog: () {
                Navigator.of(ctx).pop();
                unawaited(showCropPagesDialog(context, controller));
              },
              onPageContextMenu: (pageZeroBased, pos) {
                Navigator.of(ctx).pop();
                unawaited(
                  onContextMenu(pageZeroBased: pageZeroBased, globalPos: pos),
                );
              },
            );
          },
        ),
      ),
    );
  }

  void _showToolsSheet(BuildContext context) {
    unawaited(
      _openSheet(
        context,
        builder: (ctx) => ListenableBuilder(
          listenable: controller,
          builder: (ctx, _) {
            final c = ctx.appColors;
            return SafeArea(
              top: false,
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const Text(
                          '批注与编辑工具',
                          style: TextStyle(
                            fontSize: AppTypography.title,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const Spacer(),
                        IconButton(
                          icon: const Icon(Icons.close_rounded),
                          onPressed: () => Navigator.of(ctx).pop(),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final tool in EditorTool.values)
                          _MobileToolChip(
                            icon: iconForEditorTool(tool),
                            label: tool.label,
                            selected: controller.tool == tool,
                            onTap: () {
                              controller.setTool(tool);
                              Navigator.of(ctx).pop();
                            },
                          ),
                      ],
                    ),
                    if (ToolContextStrip.isVisibleFor(controller)) ...[
                      const SizedBox(height: 14),
                      Text(
                        '当前工具属性',
                        style: TextStyle(
                          fontSize: AppTypography.caption,
                          fontWeight: FontWeight.w600,
                          color: c.mutedText,
                        ),
                      ),
                      const SizedBox(height: 6),
                      ToolContextStrip(
                        controller: controller,
                        onApplyRedactions: () {
                          Navigator.of(ctx).pop();
                          unawaited(onApplyRedactions());
                        },
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  void _showStyleSheet(BuildContext context) {
    unawaited(
      _openSheet(
        context,
        builder: (ctx) => ListenableBuilder(
          listenable: controller,
          builder: (ctx, _) => SafeArea(
            top: false,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Text(
                        '${controller.tool.label} 样式属性',
                        style: const TextStyle(
                          fontSize: AppTypography.title,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () => Navigator.of(ctx).pop(),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ToolContextStrip(
                    controller: controller,
                    onApplyRedactions: () {
                      Navigator.of(ctx).pop();
                      unawaited(onApplyRedactions());
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _showInspectorSheet(BuildContext context) {
    unawaited(
      _openSheet(
        context,
        heightFactor: 0.78,
        builder: (ctx) => ListenableBuilder(
          listenable: controller,
          builder: (ctx, _) => RightInspector(
            controller: controller,
            width: MediaQuery.sizeOf(ctx).width,
            isOverlay: true,
            onClose: () => Navigator.of(ctx).pop(),
          ),
        ),
      ),
    );
  }

  void _showMoreActionsSheet(BuildContext context) {
    unawaited(
      _openSheet(
        context,
        heightFactor: controller.hasDocument ? 0.78 : null,
        builder: (ctx) => ListenableBuilder(
          listenable: controller,
          builder: (ctx, _) {
            final ctrl = controller;
            final hasDoc = ctrl.hasDocument;
            return SafeArea(
              top: false,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 18),
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Row(
                      children: [
                        const Text(
                          '文档功能与设置',
                          style: TextStyle(
                            fontSize: AppTypography.title,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const Spacer(),
                        IconButton(
                          icon: const Icon(Icons.close_rounded),
                          onPressed: () => Navigator.of(ctx).pop(),
                        ),
                      ],
                    ),
                  ),
                  if (hasDoc) ...[
                    _SheetSectionHeader('文件与分享'),
                    _SheetActionTile(
                      icon: Icons.save_outlined,
                      title: '保存文档',
                      subtitle: ctrl.isOfdSource ? 'OFD 原文件只读保护，将另存为 PDF' : null,
                      onTap: () {
                        Navigator.of(ctx).pop();
                        unawaited(onSave());
                      },
                    ),
                    _SheetActionTile(
                      icon: Icons.save_as_outlined,
                      title: '另存为 PDF…',
                      enabled: !ctrl.encrypted,
                      onTap: () {
                        Navigator.of(ctx).pop();
                        unawaited(onSaveAs());
                      },
                    ),
                    _SheetActionTile(
                      icon: Icons.share_outlined,
                      title: '分享当前文档',
                      subtitle: '发送给微信 / QQ / 其他应用',
                      onTap: () {
                        Navigator.of(ctx).pop();
                        unawaited(_shareCurrentDocument());
                      },
                    ),
                    _SheetActionTile(
                      icon: Icons.print_outlined,
                      title: '打印文档…',
                      onTap: () {
                        Navigator.of(ctx).pop();
                        unawaited(onPrintDialog());
                      },
                    ),
                    _SheetActionTile(
                      icon: Icons.ios_share_rounded,
                      title: '导出页面 / 图片 / 长图…',
                      onTap: () {
                        Navigator.of(ctx).pop();
                        unawaited(onExportPagesDialog());
                      },
                    ),
                    _SheetActionTile(
                      icon: Icons.image_outlined,
                      title: '导出当前页为 PNG…',
                      onTap: () {
                        Navigator.of(ctx).pop();
                        unawaited(onExportCurrentPng());
                      },
                    ),
                    _SheetSectionHeader('页面、压缩与安全'),
                    if (ctrl.hasPendingRedactions)
                      _SheetActionTile(
                        icon: Icons.block_rounded,
                        title: '应用永久涂黑 (${ctrl.pendingRedactionCount})',
                        enabled: !ctrl.encrypted,
                        onTap: () {
                          Navigator.of(ctx).pop();
                          unawaited(onApplyRedactions());
                        },
                      ),
                    _SheetActionTile(
                      icon: Icons.compress_rounded,
                      title: 'PDF 体积压缩 / 优化…',
                      enabled: !ctrl.encrypted,
                      onTap: () {
                        Navigator.of(ctx).pop();
                        unawaited(onCompressPdf());
                      },
                    ),
                    _SheetActionTile(
                      icon: Icons.security_rounded,
                      title: '安全权限 / 解密另存…',
                      onTap: () {
                        Navigator.of(ctx).pop();
                        unawaited(onSecurityDecrypt());
                      },
                    ),
                    _SheetActionTile(
                      icon: Icons.rotate_right_rounded,
                      title: '视图顺时针旋转 90°',
                      onTap: () {
                        Navigator.of(ctx).pop();
                        unawaited(ctrl.rotateView(90));
                      },
                    ),
                    _SheetActionTile(
                      icon: Icons.fit_screen_outlined,
                      title: '适合页面宽度',
                      onTap: () {
                        Navigator.of(ctx).pop();
                        ctrl.fitWidth();
                      },
                    ),
                    if (ctrl.isOfdSource)
                      _SheetActionTile(
                        icon: Icons.verified_outlined,
                        title: '查看 OFD 电子签章',
                        onTap: () {
                          Navigator.of(ctx).pop();
                          unawaited(showOfdSealsDialog(context, ctrl));
                        },
                      ),
                    _SheetSectionHeader('阅读布局'),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          ChoiceChip(
                            label: const Text('连续滚动'),
                            selected:
                                ctrl.viewMode == ReadingViewMode.continuous,
                            onSelected: (_) {
                              ctrl.setViewMode(ReadingViewMode.continuous);
                              Navigator.of(ctx).pop();
                            },
                          ),
                          ChoiceChip(
                            label: const Text('单页模式'),
                            selected: ctrl.viewMode == ReadingViewMode.single,
                            onSelected: (_) {
                              ctrl.setViewMode(ReadingViewMode.single);
                              Navigator.of(ctx).pop();
                            },
                          ),
                          ChoiceChip(
                            label: const Text('双页模式'),
                            selected: ctrl.viewMode == ReadingViewMode.twoPage,
                            onSelected: (_) {
                              ctrl.setViewMode(ReadingViewMode.twoPage);
                              Navigator.of(ctx).pop();
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                  _SheetSectionHeader('应用与环境'),
                  _SheetActionTile(
                    icon: ctrl.isDarkMode
                        ? Icons.light_mode_outlined
                        : Icons.dark_mode_outlined,
                    title: ctrl.isDarkMode ? '切换到浅色外观' : '切换到深色外观',
                    onTap: () {
                      Navigator.of(ctx).pop();
                      ctrl.toggleTheme();
                    },
                  ),
                  _SheetActionTile(
                    icon: Icons.warning_amber_rounded,
                    title: '问题与告警 (${ctrl.problems.length})',
                    onTap: () {
                      Navigator.of(ctx).pop();
                      unawaited(showProblemsDialog(context, ctrl));
                    },
                  ),
                  _SheetActionTile(
                    icon: Icons.info_outline_rounded,
                    title: '关于与运行环境自检',
                    onTap: () {
                      Navigator.of(ctx).pop();
                      unawaited(showAboutSelfCheckDialog(context, ctrl));
                    },
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  void _showJumpToPageDialog(BuildContext context) {
    final ctrl = controller;
    if (!ctrl.hasDocument) return;
    final pageCtrl = TextEditingController(text: '${ctrl.currentPage}');
    unawaited(
      showDialog<void>(
        context: context,
        builder: (ctx) => DialogControllersHost(
          controllers: [pageCtrl],
          builder: (ctx) => AlertDialog(
            title: const Text('跳转到页面'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: pageCtrl,
                  autofocus: true,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: '页码 (1 - ${ctrl.pageCount})',
                    border: const OutlineInputBorder(),
                  ),
                  onSubmitted: (raw) {
                    final n = int.tryParse(raw.trim());
                    if (n != null) {
                      ctrl.jumpToPage(n.clamp(1, ctrl.pageCount));
                    }
                    Navigator.of(ctx).pop();
                  },
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  children: [
                    TextButton(
                      onPressed: () {
                        ctrl.jumpToPage(1);
                        Navigator.of(ctx).pop();
                      },
                      child: const Text('第 1 页'),
                    ),
                    TextButton(
                      onPressed: () {
                        ctrl.jumpToPage(ctrl.pageCount);
                        Navigator.of(ctx).pop();
                      },
                      child: Text('末页 (${ctrl.pageCount})'),
                    ),
                  ],
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () {
                  final n = int.tryParse(pageCtrl.text.trim());
                  if (n != null) {
                    ctrl.jumpToPage(n.clamp(1, ctrl.pageCount));
                  }
                  Navigator.of(ctx).pop();
                },
                child: const Text('跳转'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MobileTopBar extends StatelessWidget {
  const _MobileTopBar({
    required this.controller,
    required this.onOpenFilesSheet,
    required this.onJumpToPage,
    required this.onSave,
    required this.onShare,
    required this.onMore,
    required this.onOpenFile,
  });

  final EditorController controller;
  final VoidCallback onOpenFilesSheet;
  final VoidCallback onJumpToPage;
  final Future<bool> Function() onSave;
  final VoidCallback onShare;
  final VoidCallback onMore;
  final VoidCallback onOpenFile;

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final ctrl = controller;
    final hasDoc = ctrl.hasDocument;

    return Container(
      decoration: BoxDecoration(
        color: c.surfaceBg,
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      child: SafeArea(
        bottom: false,
        child: SizedBox(
          height: MobileEditorShell.topBarHeight,
          child: Row(
            children: [
              IconButton(
                tooltip: hasDoc ? '文档列表' : '打开文档',
                onPressed: hasDoc ? onOpenFilesSheet : onOpenFile,
                icon: Icon(
                  hasDoc
                      ? Icons.menu_open_rounded
                      : Icons.folder_open_rounded,
                  size: 21,
                ),
              ),
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: hasDoc ? onJumpToPage : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 4,
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          hasDoc
                              ? (ctrl.displayFileName.isEmpty
                                  ? '未命名文档'
                                  : ctrl.displayFileName)
                              : 'PDF 编辑器',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: AppTypography.body,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (hasDoc)
                          Text(
                            '第 ${ctrl.currentPage}/${ctrl.pageCount} 页${ctrl.dirty ? " · 未保存" : ""}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: ctrl.dirty ? c.accent : c.mutedText,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              if (hasDoc) ...[
                IconButton(
                  tooltip: '撤销',
                  visualDensity: VisualDensity.compact,
                  onPressed: ctrl.canUndo ? ctrl.undo : null,
                  icon: const Icon(Icons.undo_rounded, size: 20),
                ),
                IconButton(
                  tooltip: '重做',
                  visualDensity: VisualDensity.compact,
                  onPressed: ctrl.canRedo ? ctrl.redo : null,
                  icon: const Icon(Icons.redo_rounded, size: 20),
                ),
                IconButton(
                  tooltip: '搜索文本',
                  visualDensity: VisualDensity.compact,
                  onPressed: ctrl.toggleSearch,
                  icon: Icon(
                    Icons.search_rounded,
                    size: 20,
                    color: ctrl.searchOpen ? c.accent : null,
                  ),
                ),
                IconButton(
                  tooltip: ctrl.dirty ? '保存' : '分享',
                  visualDensity: VisualDensity.compact,
                  onPressed: ctrl.dirty ? () => unawaited(onSave()) : onShare,
                  icon: Icon(
                    ctrl.dirty ? Icons.save_rounded : Icons.share_outlined,
                    size: 20,
                    color: ctrl.dirty ? c.accent : null,
                  ),
                ),
              ] else ...[
                IconButton(
                  tooltip: '深浅外观',
                  onPressed: ctrl.toggleTheme,
                  icon: Icon(
                    ctrl.isDarkMode
                        ? Icons.light_mode_outlined
                        : Icons.dark_mode_outlined,
                    size: 20,
                  ),
                ),
                IconButton(
                  tooltip: '更多与自检',
                  onPressed: onMore,
                  icon: const Icon(Icons.more_vert_rounded, size: 20),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _MobileContextBanner extends StatelessWidget {
  const _MobileContextBanner({
    required this.controller,
    required this.onOpenStyleSheet,
    required this.onApplyRedactions,
    required this.onOpenContextMenuForSelection,
  });

  final EditorController controller;
  final VoidCallback onOpenStyleSheet;
  final Future<void> Function() onApplyRedactions;
  final VoidCallback onOpenContextMenuForSelection;

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final ctrl = controller;
    final isSelect = ctrl.tool == EditorTool.select;
    final single = ctrl.singleSelectedAnnotation;

    return Align(
      alignment: Alignment.bottomCenter,
      child: Material(
        color: c.elevatedBg.withValues(alpha: 0.96),
        elevation: 6,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: BorderSide(color: c.border),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!isSelect) ...[
                  Icon(iconForEditorTool(ctrl.tool), size: 17, color: c.accent),
                  const SizedBox(width: 6),
                  Text(
                    ctrl.tool.label,
                    style: const TextStyle(
                      fontSize: AppTypography.caption,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 6),
                  TextButton(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: onOpenStyleSheet,
                    child: const Text('样式'),
                  ),
                  if (ctrl.tool == EditorTool.redact &&
                      ctrl.hasPendingRedactions)
                    TextButton(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        foregroundColor: AppTheme.danger,
                      ),
                      onPressed: () => unawaited(onApplyRedactions()),
                      child: Text('应用涂黑(${ctrl.pendingRedactionCount})'),
                    ),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                    ),
                    onPressed: () => ctrl.setTool(EditorTool.select),
                    child: const Text('完成'),
                  ),
                ] else ...[
                  Text(
                    '已选 ${ctrl.selectedIds.length} 项',
                    style: TextStyle(
                      fontSize: AppTypography.caption,
                      color: c.mutedText,
                    ),
                  ),
                  if (single != null && single.kind == AnnotationKind.text)
                    TextButton(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: () => ctrl.startEditingText(single.id),
                      child: const Text('编辑'),
                    ),
                  TextButton(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: onOpenStyleSheet,
                    child: const Text('属性'),
                  ),
                  TextButton(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: ctrl.duplicateSelectedAnnotations,
                    child: const Text('复制'),
                  ),
                  TextButton(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      foregroundColor: AppTheme.danger,
                    ),
                    onPressed: ctrl.deleteSelectedAnnotations,
                    child: const Text('删除'),
                  ),
                  IconButton(
                    tooltip: '更多操作',
                    visualDensity: VisualDensity.compact,
                    onPressed: onOpenContextMenuForSelection,
                    icon: const Icon(Icons.more_horiz_rounded, size: 18),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 底部常驻横向页面缩略图预览带：支持直接左右滑动与点击跳页，长按呼出单页操作菜单。
class _MobilePageFilmstrip extends StatefulWidget {
  const _MobilePageFilmstrip({
    required this.controller,
    required this.onOpenPagesManager,
    required this.onPageLongPress,
  });

  final EditorController controller;
  final VoidCallback onOpenPagesManager;
  final void Function(int pageZeroBased, Offset globalPos) onPageLongPress;

  @override
  State<_MobilePageFilmstrip> createState() => _MobilePageFilmstripState();
}

class _MobilePageFilmstripState extends State<_MobilePageFilmstrip> {
  static const double _kItemWidth = 58.0;
  static const double _kItemGap = 6.0;
  static const double _kItemExtent = _kItemWidth + _kItemGap;
  static const double _kListHorizontalPad = 8.0;

  final ScrollController _scrollCtrl = ScrollController();
  int? _lastSyncedPage;
  String? _lastRenderPath;
  bool _didInitialScroll = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    _lastSyncedPage = widget.controller.currentPage;
    _lastRenderPath = widget.controller.activeRenderPath;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scrollToCurrentPage(animate: false);
    });
  }

  @override
  void didUpdateWidget(covariant _MobilePageFilmstrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
      _lastSyncedPage = widget.controller.currentPage;
      _lastRenderPath = widget.controller.activeRenderPath;
      _didInitialScroll = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollToCurrentPage(animate: false);
      });
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    final ctrl = widget.controller;
    final pageChanged = ctrl.currentPage != _lastSyncedPage;
    final docChanged = ctrl.activeRenderPath != _lastRenderPath;
    if (!pageChanged && !docChanged) return;
    _lastSyncedPage = ctrl.currentPage;
    _lastRenderPath = ctrl.activeRenderPath;
    if (docChanged) {
      _didInitialScroll = false;
    }
    if (!docChanged && _scrollCtrl.hasClients) {
      _scrollToCurrentPage(animate: true);
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollToCurrentPage(animate: !docChanged);
      });
    }
  }

  void _scrollToCurrentPage({required bool animate}) {
    final ctrl = widget.controller;
    if (!ctrl.hasDocument || !_scrollCtrl.hasClients) return;
    final pos = _scrollCtrl.position;
    if (!pos.hasViewportDimension || pos.maxScrollExtent <= 0) return;
    final count = math.max(1, ctrl.pageCount);
    final index = (ctrl.currentPage - 1).clamp(0, count - 1);
    final itemLeft = _kListHorizontalPad + index * _kItemExtent;
    final itemRight = itemLeft + _kItemWidth;
    final viewLeft = pos.pixels;
    final viewRight = viewLeft + pos.viewportDimension;
    if (itemLeft >= viewLeft + 4 && itemRight <= viewRight - 4) {
      return;
    }
    final target = (itemLeft - (pos.viewportDimension - _kItemWidth) / 2)
        .clamp(0.0, pos.maxScrollExtent);
    if ((target - viewLeft).abs() < 2.0) return;
    if (animate && (target - viewLeft).abs() <= pos.viewportDimension * 5) {
      _scrollCtrl.animateTo(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    } else {
      _scrollCtrl.jumpTo(target);
    }
  }

  Widget _buildList({
    required int itemCount,
    PdfDocument? document,
  }) {
    final ctrl = widget.controller;
    return ListView.builder(
      controller: _scrollCtrl,
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(
        horizontal: _kListHorizontalPad,
        vertical: 6,
      ),
      itemExtent: _kItemExtent,
      itemCount: itemCount,
      itemBuilder: (itemCtx, index) {
        final isCurrent = ctrl.currentPage == index + 1;
        final isChecked = ctrl.selectedThumbPages.contains(index);
        final pageSize =
            index < ctrl.pageSizes.length ? ctrl.pageSizes[index] : null;
        final aspect = (pageSize != null && pageSize.h > 0 && pageSize.w > 0)
            ? (pageSize.w / pageSize.h).clamp(0.45, 1.8)
            : 595.0 / 842.0;

        return _FilmstripThumbTile(
          key: ValueKey('mobile_filmstrip_page_$index'),
          pageIndex: index,
          itemWidth: _kItemWidth,
          itemGap: _kItemGap,
          aspectRatio: aspect,
          document: document,
          isCurrent: isCurrent,
          isChecked: isChecked,
          onTap: () => ctrl.jumpToPage(index + 1),
          onLongPress: (globalPos) => widget.onPageLongPress(index, globalPos),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final ctrl = widget.controller;
    final renderPath = ctrl.activeRenderPath;
    final fileReady = !ctrl.suspendViewer &&
        renderPath != null &&
        renderPath.isNotEmpty &&
        File(renderPath).existsSync();
    final fallbackCount = math.max(1, ctrl.pageCount);
    final selectedCount = ctrl.selectedThumbPages.length;

    return Container(
      height: MobileEditorShell.pageFilmstripHeight,
      decoration: BoxDecoration(
        color: c.surfaceBg,
        border: Border(top: BorderSide(color: c.border)),
      ),
      child: Row(
        children: [
          Expanded(
            child: fileReady
                ? PdfDocumentViewBuilder.file(
                    renderPath,
                    key: ValueKey(
                      'mobile_filmstrip_${renderPath}_${ctrl.viewerRevision}',
                    ),
                    passwordProvider: () => ctrl.password,
                    builder: (context, doc) {
                      if (doc != null && !_didInitialScroll) {
                        _didInitialScroll = true;
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (mounted) _scrollToCurrentPage(animate: false);
                        });
                      }
                      final count = doc != null ? doc.pages.length : fallbackCount;
                      return _buildList(itemCount: count, document: doc);
                    },
                  )
                : _buildList(itemCount: fallbackCount),
          ),
          Container(
            width: 54,
            decoration: BoxDecoration(
              border: Border(left: BorderSide(color: c.border)),
            ),
            child: Tooltip(
              message: '页面管理、旋转、重排与批处理',
              child: InkWell(
                onTap: widget.onOpenPagesManager,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.view_carousel_outlined,
                      size: 20,
                      color: selectedCount > 0 ? c.accent : c.mutedText,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      selectedCount > 0 ? '已选$selectedCount' : '管理',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: selectedCount > 0
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: selectedCount > 0 ? c.accent : c.mutedText,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FilmstripThumbTile extends StatelessWidget {
  const _FilmstripThumbTile({
    super.key,
    required this.pageIndex,
    required this.itemWidth,
    required this.itemGap,
    required this.aspectRatio,
    required this.document,
    required this.isCurrent,
    required this.isChecked,
    required this.onTap,
    required this.onLongPress,
  });

  final int pageIndex;
  final double itemWidth;
  final double itemGap;
  final double aspectRatio;
  final PdfDocument? document;
  final bool isCurrent;
  final bool isChecked;
  final VoidCallback onTap;
  final void Function(Offset globalPos) onLongPress;

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final pageNum = pageIndex + 1;
    final borderColor = isCurrent
        ? c.accent
        : isChecked
            ? c.accent.withValues(alpha: 0.65)
            : c.border;

    return Padding(
      padding: EdgeInsets.only(right: itemGap),
      child: GestureDetector(
        onTap: onTap,
        onLongPressStart: (d) => onLongPress(d.globalPosition),
        child: Container(
          width: itemWidth,
          decoration: BoxDecoration(
            color: isCurrent ? c.accentSoft : c.subtleFill,
            borderRadius: BorderRadius.circular(7),
            border: Border.all(
              color: borderColor,
              width: isCurrent ? 1.8 : 1.0,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Padding(
                padding: const EdgeInsets.all(3),
                child: Center(
                  child: AspectRatio(
                    aspectRatio: aspectRatio,
                    child: Container(
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(3),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.10),
                            blurRadius: 2,
                          ),
                        ],
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: document != null
                          ? PdfPageView(
                              document: document!,
                              pageNumber: pageNum,
                              maximumDpi: 96,
                            )
                          : Center(
                              child: Text(
                                '$pageNum',
                                style: TextStyle(
                                  fontSize: 10,
                                  color: c.mutedText,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                    ),
                  ),
                ),
              ),
              Positioned(
                right: 3,
                bottom: 3,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: isCurrent
                        ? c.accent
                        : Colors.black.withValues(alpha: 0.56),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    '$pageNum',
                    style: const TextStyle(
                      fontSize: 9,
                      height: 1.15,
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              if (isChecked)
                Positioned(
                  left: 3,
                  top: 3,
                  child: Container(
                    width: 14,
                    height: 14,
                    decoration: BoxDecoration(
                      color: c.accent,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.check_rounded,
                      size: 10,
                      color: Colors.white,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MobileBottomBar extends StatelessWidget {
  const _MobileBottomBar({
    required this.controller,
    required this.onOpenFiles,
    required this.onOpenTools,
    required this.onOpenInspector,
    required this.onOpenMore,
  });

  final EditorController controller;
  final VoidCallback onOpenFiles;
  final VoidCallback onOpenTools;
  final VoidCallback onOpenInspector;
  final VoidCallback onOpenMore;

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final annotCount = controller.annotations.length;
    final toolActive = controller.tool != EditorTool.select;

    return Container(
      decoration: BoxDecoration(
        color: c.surfaceBg,
        border: Border(top: BorderSide(color: c.border)),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: MobileEditorShell.bottomBarHeight,
          child: Row(
            children: [
              _BottomNavButton(
                icon: Icons.folder_copy_outlined,
                label: '文档',
                onTap: onOpenFiles,
              ),
              _BottomNavButton(
                icon: toolActive
                    ? iconForEditorTool(controller.tool)
                    : Icons.edit_outlined,
                label: toolActive ? controller.tool.label : '批注',
                active: toolActive,
                onTap: onOpenTools,
              ),
              _BottomNavButton(
                icon: Icons.toc_rounded,
                label: annotCount > 0 ? '面板($annotCount)' : '大纲/注释',
                onTap: onOpenInspector,
              ),
              _BottomNavButton(
                icon: Icons.tune_rounded,
                label: '更多',
                onTap: onOpenMore,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BottomNavButton extends StatelessWidget {
  const _BottomNavButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final fg = active ? c.accent : c.mutedText;
    return Expanded(
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 20, color: fg),
              const SizedBox(height: 2),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MobileToolChip extends StatelessWidget {
  const _MobileToolChip({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    return Material(
      color: selected ? c.accentSoft : c.subtleFill,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? c.accent : c.border,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 17, color: selected ? c.accent : null),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: AppTypography.caption,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? c.accent : null,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SheetSectionHeader extends StatelessWidget {
  const _SheetSectionHeader(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: Text(
        title,
        style: TextStyle(
          fontSize: AppTypography.caption,
          fontWeight: FontWeight.w700,
          color: context.appColors.mutedText,
        ),
      ),
    );
  }
}

class _SheetActionTile extends StatelessWidget {
  const _SheetActionTile({
    required this.icon,
    required this.title,
    required this.onTap,
    this.subtitle,
    this.enabled = true,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback onTap;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      dense: true,
      enabled: enabled,
      leading: Icon(icon, size: 20),
      title: Text(
        title,
        style: const TextStyle(fontSize: AppTypography.body),
      ),
      subtitle: subtitle != null
          ? Text(
              subtitle!,
              style: const TextStyle(fontSize: AppTypography.caption),
            )
          : null,
      onTap: enabled ? onTap : null,
    );
  }
}
