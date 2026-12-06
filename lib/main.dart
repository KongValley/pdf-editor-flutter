import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show AppExitResponse;

import 'package:collection/collection.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import 'models/annotation_model.dart';
import 'services/image_to_pdf_service.dart';
import 'services/native_bridge.dart';
import 'services/pdf_font_fallback_service.dart';
import 'services/platform_file_service.dart';
import 'services/recent_and_log_service.dart';
import 'state/editor_controller.dart';
import 'ui/dialogs/batch_dialogs.dart';
import 'ui/dialogs/command_palette_dialog.dart';
import 'ui/dialogs/editor_dialogs.dart';
import 'ui/layout/workspace_breakpoints.dart';
import 'ui/theme/app_theme.dart';
import 'ui/widgets/desktop_controls.dart';
import 'ui/widgets/document_tab_bar.dart';
import 'ui/widgets/mobile_editor_shell.dart';
import 'ui/widgets/modern_status_bar.dart';
import 'ui/widgets/modern_top_bar.dart';
import 'ui/widgets/pdf_workspace_view.dart';
import 'ui/widgets/right_inspector.dart';
import 'ui/widgets/search_floating_bar.dart';
import 'ui/widgets/thumbnails_sidebar.dart';
import 'ui/widgets/vertical_tool_rail.dart';
import 'ui/widgets/welcome_view.dart';
import 'utils/page_range.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  await pdfrxFlutterInitialize();
  await PdfFontFallbackService.ensurePrewarmed();
  final initialDocs = args
      .where(
        (a) =>
            (a.toLowerCase().endsWith('.pdf') ||
                a.toLowerCase().endsWith('.ofd')) &&
            File(a).existsSync(),
      )
      .toList();
  runApp(
    PdfEditorApp(
      initialFilePath: initialDocs.isNotEmpty ? initialDocs.first : null,
      initialFilePaths: initialDocs,
      restoreSessionOnStartup: true,
    ),
  );
}

class PdfEditorApp extends StatefulWidget {
  const PdfEditorApp({
    super.key,
    this.initialFilePath,
    this.initialFilePaths = const [],
    this.restoreSessionOnStartup = false,
  });

  final String? initialFilePath;
  final List<String> initialFilePaths;
  final bool restoreSessionOnStartup;

  @override
  State<PdfEditorApp> createState() => _PdfEditorAppState();
}

class _PdfEditorAppState extends State<PdfEditorApp> {
  final EditorController _controller = EditorController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        return MaterialApp(
          title: 'PDF 编辑器',
          debugShowCheckedModeBanner: false,
          theme: AppTheme.build(false),
          darkTheme: AppTheme.build(true),
          themeMode: _controller.isDarkMode ? ThemeMode.dark : ThemeMode.light,
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [
            Locale('zh', 'CN'),
            Locale('en', 'US'),
          ],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          onUnknownRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => const SizedBox.shrink(),
          ),
          home: PdfEditorShell(
            controller: _controller,
            initialFilePath: widget.initialFilePath,
            initialFilePaths: widget.initialFilePaths,
            restoreSessionOnStartup: widget.restoreSessionOnStartup,
          ),
        );
      },
    );
  }
}

class PdfEditorShell extends StatefulWidget {
  const PdfEditorShell({
    super.key,
    required this.controller,
    this.initialFilePath,
    this.initialFilePaths = const [],
    this.restoreSessionOnStartup = false,
  });

  final EditorController controller;
  final String? initialFilePath;
  final List<String> initialFilePaths;
  final bool restoreSessionOnStartup;

  @override
  State<PdfEditorShell> createState() => _PdfEditorShellState();
}

class _PdfEditorShellState extends State<PdfEditorShell> {
  final GlobalKey<PdfWorkspaceViewState> _workspaceKey = GlobalKey();
  final FocusNode _workspaceFocusNode = FocusNode(debugLabel: 'pdf_canvas');
  bool _draggingFilesOver = false;
  late final AppLifecycleListener _lifecycleListener;
  Future<bool>? _pendingCloseDecision;
  WorkspaceLayoutSpec? _layoutSpec;
  bool _lastLeftOverlay = false;
  bool _lastRightOverlay = false;
  bool _closingDocumentTab = false;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onGlobalKey);
    NativeBridge.setCloseRequestHandler(_handleClosePromptOnce);
    NativeBridge.setExternalFilesHandler(_handleIncomingExternalFiles);
    _lifecycleListener = AppLifecycleListener(
      onExitRequested: () async {
        final allowExit = await _handleClosePromptOnce();
        if (allowExit) {
          await NativeBridge.setDirty(false);
          return AppExitResponse.exit;
        }
        return AppExitResponse.cancel;
      },
    );
    final launchPaths = <String>[
      ...widget.initialFilePaths,
      if (widget.initialFilePath != null &&
          widget.initialFilePath!.isNotEmpty &&
          !widget.initialFilePaths.contains(widget.initialFilePath))
        widget.initialFilePath!,
    ];
    if (widget.restoreSessionOnStartup || launchPaths.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(_bootstrapSessionAndExternalFiles(launchPaths));
        }
      });
    }
  }

  Future<void> _bootstrapSessionAndExternalFiles(
    List<String> cliLaunchPaths,
  ) async {
    final pendingNative = await NativeBridge.consumePendingExternalFiles();
    if (!mounted) return;
    final externalPaths = <String>{...cliLaunchPaths, ...pendingNative}.toList();
    if (widget.restoreSessionOnStartup) {
      await widget.controller.initializeWorkspaceSession(
        externalPaths: externalPaths,
        promptPassword: (wrongPw) => showPasswordPromptDialog(
          context,
          wrongPassword: wrongPw,
        ),
      );
    } else {
      await widget.controller.openExternalFiles(
        externalPaths,
        promptPassword: (wrongPw) => showPasswordPromptDialog(
          context,
          wrongPassword: wrongPw,
        ),
      );
    }
  }

  void _handleIncomingExternalFiles(List<String> paths) {
    if (!mounted || paths.isEmpty) return;
    unawaited(
      widget.controller.openExternalFiles(
        paths,
        promptPassword: (wrongPw) => showPasswordPromptDialog(
          context,
          wrongPassword: wrongPw,
        ),
      ),
    );
  }

  @override
  void dispose() {
    _workspaceFocusNode.dispose();
    _lifecycleListener.dispose();
    NativeBridge.setCloseRequestHandler(null);
    NativeBridge.setExternalFilesHandler(null);
    HardwareKeyboard.instance.removeHandler(_onGlobalKey);
    super.dispose();
  }

  Future<bool> _handleClosePromptOnce() {
    final inFlight = _pendingCloseDecision;
    if (inFlight != null) return inFlight;
    final op = _handleNativeCloseRequest().whenComplete(() {
      _pendingCloseDecision = null;
    });
    _pendingCloseDecision = op;
    return op;
  }

  Future<bool> _handleNativeCloseRequest() async {
    if (!mounted) {
      return true;
    }
    widget.controller.flushPendingInlineEdits();
    final ctrl = widget.controller;
    final dirtyList = ctrl.dirtySessions;
    await AppDataService.log('info', 'lifecycle', '收到窗口关闭请求', {
      'dirty': ctrl.anySessionDirty,
      'dirtyTabs': dirtyList.length,
    });
    if (!mounted) {
      return true;
    }
    if (dirtyList.isEmpty && !ctrl.dirty) {
      await ctrl.flushPersistence();
      return true;
    }
    final itemsToCheck = dirtyList.isNotEmpty
        ? dirtyList
        : [
            (
              path: ctrl.filePath ?? '',
              title: ctrl.displayFileName,
              summary: ctrl.unsavedSummary,
            ),
          ];
    for (final item in itemsToCheck) {
      if (!mounted) return false;
      if (item.path.isNotEmpty && !ctrl.isTabActive(item.path)) {
        await ctrl.switchToTab(item.path);
      }
      if (!mounted) return false;
      final choice = await showUnsavedChangesDialog(
        context,
        title: '退出确认',
        fileName: item.title,
        summary: item.summary,
        message: '文档有未保存的修改，直接退出将丢失这些更改。是否在退出前保存？',
        saveLabel: '保存并继续',
        barrierDismissible: false,
      );
      if (choice == UnsavedChangesChoice.cancel) return false;
      if (choice == UnsavedChangesChoice.save) {
        final saved = await _handleSave();
        if (!saved) return false;
      }
    }
    await ctrl.flushPersistence();
    return true;
  }

  EditableText? _focusedEditableText() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return null;
    if (ctx.widget is EditableText) return ctx.widget as EditableText;
    return ctx.findAncestorWidgetOfExactType<EditableText>();
  }

  bool _isTextFieldFocused() => _focusedEditableText() != null;

  bool _isImeComposing() {
    final editable = _focusedEditableText();
    if (editable != null) {
      final composing = editable.controller.value.composing;
      if (composing.isValid && !composing.isCollapsed) {
        return true;
      }
    }
    return HardwareKeyboard.instance.logicalKeysPressed
        .contains(LogicalKeyboardKey.process);
  }

  bool _onGlobalKey(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    final modalActive = !(ModalRoute.of(context)?.isCurrent ?? true);
    if (modalActive) return false;
    final ctrl = widget.controller;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.process) return false;
    final isCtrl = HardwareKeyboard.instance.isControlPressed;
    final isShift = HardwareKeyboard.instance.isShiftPressed;
    final isAlt = HardwareKeyboard.instance.isAltPressed;

    if (key == LogicalKeyboardKey.f11) {
      unawaited(ctrl.toggleFullscreen());
      return true;
    }

    if (key == LogicalKeyboardKey.f6 && ctrl.hasDocument) {
      if (_workspaceFocusNode.hasFocus) {
        FocusManager.instance.primaryFocus?.nextFocus();
      } else {
        _workspaceFocusNode.requestFocus();
      }
      return true;
    }

    if (key == LogicalKeyboardKey.escape) {
      if (_isImeComposing()) return false;
      if (ctrl.editingTextId != null) return false;
      if (_layoutSpec != null && ctrl.closeOverlayPanels(_layoutSpec!)) {
        return true;
      }
      if (ctrl.searchOpen) {
        ctrl.toggleSearch();
        return true;
      }
      if (ctrl.selectedIds.isNotEmpty) {
        ctrl.selectAnnotation(null);
        return true;
      }
      if (ctrl.tool != EditorTool.select) {
        ctrl.setTool(EditorTool.select);
        return true;
      }
      return false;
    }

    if (isCtrl && key == LogicalKeyboardKey.tab && !isAlt) {
      if (!ctrl.isBusy && ctrl.effectiveTabs.length >= 2) {
        unawaited(ctrl.cycleTab(isShift ? -1 : 1));
        return true;
      }
    }
    if (isCtrl && key == LogicalKeyboardKey.keyW && !isAlt && !isShift) {
      if (ctrl.hasDocument && ctrl.filePath != null && !ctrl.isBusy) {
        unawaited(_handleCloseTab(ctrl.filePath!));
        return true;
      }
    }
    if (isCtrl && key == LogicalKeyboardKey.keyK && !isAlt && !isShift) {
      unawaited(_openCommandPalette());
      return true;
    }
    if (isCtrl && key == LogicalKeyboardKey.keyO && !isAlt) {
      if (ctrl.isBusy) return true;
      unawaited(_handleOpenFile());
      return true;
    }
    if (isCtrl && key == LogicalKeyboardKey.keyS && !isAlt) {
      if (ctrl.isBusy) return true;
      ctrl.flushPendingInlineEdits();
      if (isShift) {
        unawaited(_handleSaveAs());
      } else {
        unawaited(_handleSave());
      }
      return true;
    }
    if (isCtrl && key == LogicalKeyboardKey.keyF && !isAlt && !isShift) {
      if (!ctrl.hasDocument) return false;
      ctrl.flushPendingInlineEdits();
      ctrl.openOrFocusSearch();
      return true;
    }

    if (_isTextFieldFocused()) return false;
    if (ctrl.isBusy) return false;

    if (isCtrl && !isAlt) {
      if (key == LogicalKeyboardKey.keyE) {
        unawaited(_handleExportPagesDialog());
        return true;
      }
      if (key == LogicalKeyboardKey.keyP) {
        unawaited(_handlePrintDialog());
        return true;
      }
      if (key == LogicalKeyboardKey.digit1) {
        ctrl.setViewMode(ReadingViewMode.continuous);
        return true;
      }
      if (key == LogicalKeyboardKey.digit2) {
        ctrl.setViewMode(ReadingViewMode.single);
        return true;
      }
      if (key == LogicalKeyboardKey.digit3) {
        ctrl.setViewMode(ReadingViewMode.twoPage);
        return true;
      }
      if (key == LogicalKeyboardKey.keyB) {
        if (isShift) {
          ctrl.toggleRightPanel(_layoutSpec);
        } else {
          ctrl.toggleThumbnails(_layoutSpec);
        }
        return true;
      }
      if (key == LogicalKeyboardKey.digit0 ||
          key == LogicalKeyboardKey.numpad0) {
        ctrl.setZoomPercent(100);
        return true;
      }
      if (key == LogicalKeyboardKey.equal ||
          key == LogicalKeyboardKey.numpadAdd) {
        ctrl.setZoomPercent((ctrl.scale * 100 + 15).clamp(25, 400));
        return true;
      }
      if (key == LogicalKeyboardKey.minus ||
          key == LogicalKeyboardKey.numpadSubtract) {
        ctrl.setZoomPercent((ctrl.scale * 100 - 15).clamp(25, 400));
        return true;
      }
      if (key == LogicalKeyboardKey.keyZ) {
        if (isShift) {
          unawaited(ctrl.redo());
        } else {
          unawaited(ctrl.undo());
        }
        return true;
      }
      if (key == LogicalKeyboardKey.keyY) {
        unawaited(ctrl.redo());
        return true;
      }
      if (key == LogicalKeyboardKey.keyC) {
        if (ctrl.selectedIds.isNotEmpty) {
          ctrl.copySelectedAnnotations();
        } else {
          unawaited(_workspaceKey.currentState?.copySelectedDocumentText());
        }
        return true;
      }
      if (key == LogicalKeyboardKey.keyV) {
        if (ctrl.hasDocument) ctrl.pasteAnnotations();
        return true;
      }
      if (key == LogicalKeyboardKey.keyD) {
        if (ctrl.selectedIds.isNotEmpty) ctrl.duplicateSelectedAnnotations();
        return true;
      }
      if (key == LogicalKeyboardKey.keyN && isShift) {
        if (ctrl.hasDocument && !ctrl.encrypted && !ctrl.isBusy) {
          unawaited(ctrl.insertBlankPageAfter(ctrl.currentPage - 1));
        }
        return true;
      }
      if (key == LogicalKeyboardKey.delete && isShift) {
        if (ctrl.hasDocument && !ctrl.encrypted && !ctrl.isBusy) {
          unawaited(_handleDeletePagesDialog());
        }
        return true;
      }
    }

    if (isAlt && !isCtrl) {
      if (key == LogicalKeyboardKey.arrowLeft) {
        ctrl.goBack();
        return true;
      }
      if (key == LogicalKeyboardKey.arrowRight) {
        ctrl.goForward();
        return true;
      }
    }

    if (!isCtrl && !isAlt) {
      if (key == LogicalKeyboardKey.f3) {
        if (isShift) {
          ctrl.prevSearchMatch();
        } else {
          ctrl.nextSearchMatch();
        }
        return true;
      }
      if (key == LogicalKeyboardKey.delete ||
          key == LogicalKeyboardKey.backspace) {
        if (ctrl.selectedIds.isNotEmpty) {
          ctrl.deleteSelectedAnnotations();
          return true;
        }
      }
      if (key == LogicalKeyboardKey.bracketLeft && ctrl.hasDocument) {
        unawaited(ctrl.rotateView(-90));
        return true;
      }
      if (key == LogicalKeyboardKey.bracketRight && ctrl.hasDocument) {
        unawaited(ctrl.rotateView(90));
        return true;
      }
      if (key == LogicalKeyboardKey.pageUp && ctrl.hasDocument) {
        ctrl.stepPage(-1);
        return true;
      }
      if (key == LogicalKeyboardKey.pageDown && ctrl.hasDocument) {
        ctrl.stepPage(1);
        return true;
      }
      if (key == LogicalKeyboardKey.arrowLeft && ctrl.hasDocument) {
        ctrl.stepPage(-1);
        return true;
      }
      if (key == LogicalKeyboardKey.arrowRight && ctrl.hasDocument) {
        ctrl.stepPage(1);
        return true;
      }
      if (key == LogicalKeyboardKey.home && ctrl.hasDocument) {
        ctrl.jumpToPage(1);
        return true;
      }
      if (key == LogicalKeyboardKey.end && ctrl.hasDocument) {
        ctrl.jumpToPage(ctrl.pageCount);
        return true;
      }
      // 单字母工具快捷键仅在画布拥有焦点且非输入法组字状态下响应，避免中文 IME 冲突
      if (ctrl.hasDocument &&
          !isShift &&
          _workspaceFocusNode.hasFocus &&
          !_isImeComposing()) {
        final mapped = switch (key) {
          LogicalKeyboardKey.keyV => EditorTool.select,
          LogicalKeyboardKey.keyH => EditorTool.highlight,
          LogicalKeyboardKey.keyU => EditorTool.underline,
          LogicalKeyboardKey.keyK => EditorTool.strikeout,
          LogicalKeyboardKey.keyQ => EditorTool.squiggly,
          LogicalKeyboardKey.keyR => EditorTool.rect,
          LogicalKeyboardKey.keyO => EditorTool.ellipse,
          LogicalKeyboardKey.keyP => EditorTool.ink,
          LogicalKeyboardKey.keyE => EditorTool.eraser,
          LogicalKeyboardKey.keyA => EditorTool.arrow,
          LogicalKeyboardKey.keyM => EditorTool.measure,
          LogicalKeyboardKey.keyT => EditorTool.text,
          LogicalKeyboardKey.keyN => EditorTool.note,
          LogicalKeyboardKey.keyS => EditorTool.stamp,
          LogicalKeyboardKey.keyG => EditorTool.signature,
          LogicalKeyboardKey.keyI => EditorTool.image,
          LogicalKeyboardKey.keyX => EditorTool.redact,
          _ => null,
        };
        if (mapped != null) {
          ctrl.setTool(mapped);
          return true;
        }
      }
    }
    return false;
  }

  String _defaultRangeText() {
    final ctrl = widget.controller;
    if (ctrl.selectedThumbPages.isNotEmpty) {
      return formatPageRange(ctrl.selectedThumbPages.toList());
    }
    return ctrl.currentPage.toString();
  }

  Future<bool> _confirmDiscardIfDirty({String? promptMessage}) async {
    final ctrl = widget.controller;
    ctrl.flushPendingInlineEdits();
    if (!ctrl.dirty) return true;
    while (ctrl.dirty) {
      if (!mounted) return false;
      final choice = await showUnsavedChangesDialog(
        context,
        title: '未保存的更改',
        fileName: ctrl.displayFileName,
        summary: ctrl.unsavedSummary,
        message: promptMessage ?? '当前文档有未保存的批注或页面修改，继续将丢失这些更改。是否先保存？',
        saveLabel: '保存并继续',
        barrierDismissible: false,
      );
      if (choice == UnsavedChangesChoice.discard) return true;
      if (choice == UnsavedChangesChoice.cancel) return false;
      if (choice == UnsavedChangesChoice.save) {
        final saved = await _handleSave();
        if (saved) return true;
      }
    }
    return !ctrl.dirty;
  }

  Future<bool> _openPath(
    String path, {
    bool skipDirtyConfirm = false,
  }) async {
    final ctrl = widget.controller;
    if (ctrl.isBusy || ctrl.loading) return false;
    return ctrl.openDocument(
      path,
      promptPassword: (wrongPw) => showPasswordPromptDialog(
        context,
        wrongPassword: wrongPw,
      ),
    );
  }

  Future<void> _handleSelectTab(String path) async {
    final ctrl = widget.controller;
    if (_closingDocumentTab || ctrl.isTabActive(path)) return;
    final switched = await ctrl.switchToTab(path);
    if (!switched) {
      await _openPath(path, skipDirtyConfirm: true);
    }
  }

  Future<void> _handleCloseTab(String path) async {
    final ctrl = widget.controller;
    if (_closingDocumentTab || ctrl.isBusy || ctrl.loading) return;
    if (!ctrl.isSessionDirty(path)) {
      await ctrl.closeTabSession(path);
      return;
    }

    _closingDocumentTab = true;
    try {
      if (!ctrl.isTabActive(path)) {
        await ctrl.switchToTab(path);
      }
      if (!await _confirmDiscardIfDirty(
            promptMessage: '该标签文档有未保存的批注或页面修改，关闭标签将丢失这些更改。是否先保存？',
          ) ||
          !mounted) {
        return;
      }
      await ctrl.closeTabSession(path);
    } finally {
      _closingDocumentTab = false;
    }
  }

  Future<void> _openCommandPalette() async {
    final ctrl = widget.controller;
    if (!mounted || ctrl.isBusy || ctrl.loading ||
        !(ModalRoute.of(context)?.isCurrent ?? true)) {
      return;
    }
    final hasDoc = ctrl.hasDocument;
    final spec = _layoutSpec;
    await showCommandPaletteDialog(context, actions: [
      CommandPaletteAction(id: 'open', group: '文件', label: '打开 PDF / OFD 文件',
        icon: Icons.folder_open_rounded, shortcut: 'Ctrl+O', keywords: const ['open', 'file', 'pdf', 'ofd'], onExecute: _handleOpenFile),
      CommandPaletteAction(id: 'image-to-pdf', group: '文件', label: '图片转 PDF',
        icon: Icons.photo_library_outlined, keywords: const ['convert', 'image', 'PNG', 'JPEG'], onExecute: _handleImageToPdf),
      CommandPaletteAction(id: 'merge', group: '文件', label: '合并 PDF / OFD',
        icon: Icons.merge_type_rounded, keywords: const ['merge', 'combine', 'ofd'], onExecute: _handleMergePdf),
      CommandPaletteAction(id: 'save', group: '文件', label: '保存 PDF',
        icon: Icons.save_outlined, shortcut: 'Ctrl+S', enabled: hasDoc, keywords: const ['save'], onExecute: _handleSave),
      CommandPaletteAction(id: 'save-as', group: '文件', label: '另存为 PDF',
        icon: Icons.save_as_outlined, shortcut: 'Ctrl+Shift+S', enabled: hasDoc && !ctrl.encrypted, keywords: const ['save as'], onExecute: _handleSaveAs),
      CommandPaletteAction(id: 'security-decrypt', group: '文件', label: '安全权限 / 解密副本',
        icon: Icons.security_rounded, enabled: hasDoc, keywords: const ['security', 'password', 'decrypt', 'permissions'], onExecute: _handleSecurityDecrypt),
      CommandPaletteAction(id: 'compress-pdf', group: '文件', label: '压缩 / 优化 PDF 体积',
        icon: Icons.compress_rounded, enabled: hasDoc && !ctrl.encrypted, keywords: const ['compress', 'optimize', 'size', 'dpi'], onExecute: _handleCompressPdf),
      if (hasDoc && ctrl.hasPendingRedactions)
        CommandPaletteAction(id: 'apply-redactions', group: '批注工具', label: '应用永久涂黑 (${ctrl.pendingRedactionCount})',
          icon: Icons.block_rounded, enabled: !ctrl.encrypted, keywords: const ['redact', '涂黑', 'apply'], onExecute: _handleApplyRedactions),
      if (ctrl.isOfdSource)
        CommandPaletteAction(
          id: 'ofd-seals',
          group: '文件',
          label: '查看 OFD 电子签章',
          icon: Icons.verified_outlined,
          enabled: hasDoc,
          keywords: const ['ofd', 'seal', 'signature', '签章'],
          onExecute: () => showOfdSealsDialog(context, ctrl),
        ),
      CommandPaletteAction(id: 'export', group: '文件', label: '导出页面 / 图片',
        icon: Icons.ios_share_rounded, shortcut: 'Ctrl+E', enabled: hasDoc, keywords: const ['export', 'PNG'], onExecute: _handleExportPagesDialog),
      CommandPaletteAction(id: 'print', group: '文件', label: '打印文档',
        icon: Icons.print_outlined, shortcut: 'Ctrl+P', enabled: hasDoc, keywords: const ['print'], onExecute: _handlePrintDialog),
      CommandPaletteAction(id: 'undo', group: '编辑', label: '撤销',
        icon: Icons.undo_rounded, shortcut: 'Ctrl+Z', enabled: ctrl.canUndo, keywords: const ['undo'], onExecute: ctrl.undo),
      CommandPaletteAction(id: 'redo', group: '编辑', label: '重做',
        icon: Icons.redo_rounded, shortcut: 'Ctrl+Y', enabled: ctrl.canRedo, keywords: const ['redo'], onExecute: ctrl.redo),
      CommandPaletteAction(id: 'search', group: '视图', label: '搜索文档文本',
        icon: Icons.search_rounded, shortcut: 'Ctrl+F', enabled: hasDoc, keywords: const ['search', 'find'], onExecute: ctrl.openOrFocusSearch),
      CommandPaletteAction(id: 'thumbnails', group: '视图', label: '显示/隐藏缩略图栏',
        icon: Icons.view_sidebar_outlined, shortcut: 'Ctrl+B', enabled: hasDoc, keywords: const ['thumbnails', 'panel'], onExecute: () => ctrl.toggleThumbnails(spec)),
      CommandPaletteAction(id: 'inspector', group: '视图', label: '显示/隐藏右侧面板',
        icon: Icons.vertical_split_outlined, shortcut: 'Ctrl+Shift+B', enabled: hasDoc, keywords: const ['inspector', 'panel'], onExecute: () => ctrl.toggleRightPanel(spec)),
      CommandPaletteAction(id: 'fit-width', group: '视图', label: '适合宽度',
        icon: Icons.width_normal_rounded, enabled: hasDoc, keywords: const ['zoom', 'fit width'], onExecute: ctrl.fitWidth),
      CommandPaletteAction(id: 'fit-page', group: '视图', label: '适合页面',
        icon: Icons.fit_screen_outlined, enabled: hasDoc, keywords: const ['zoom', 'fit page'], onExecute: ctrl.fitPage),
      CommandPaletteAction(id: 'view-continuous', group: '视图', label: '连续滚动视图',
        icon: Icons.view_day_outlined, shortcut: 'Ctrl+1', enabled: hasDoc, keywords: const ['view', 'continuous'], onExecute: () => ctrl.setViewMode(ReadingViewMode.continuous)),
      CommandPaletteAction(id: 'view-single', group: '视图', label: '单页阅览视图',
        icon: Icons.crop_portrait_rounded, shortcut: 'Ctrl+2', enabled: hasDoc, keywords: const ['view', 'single'], onExecute: () => ctrl.setViewMode(ReadingViewMode.single)),
      CommandPaletteAction(id: 'view-twopage', group: '视图', label: '双页对开视图',
        icon: Icons.menu_book_outlined, shortcut: 'Ctrl+3', enabled: hasDoc, keywords: const ['view', 'two page'], onExecute: () => ctrl.setViewMode(ReadingViewMode.twoPage)),
      CommandPaletteAction(id: 'rot-left', group: '视图', label: '视图左旋 90°',
        icon: Icons.rotate_left_rounded, shortcut: '[', enabled: hasDoc, keywords: const ['rotate', 'left'], onExecute: () => ctrl.rotateView(-90)),
      CommandPaletteAction(id: 'rot-right', group: '视图', label: '视图右旋 90°',
        icon: Icons.rotate_right_rounded, shortcut: ']', enabled: hasDoc, keywords: const ['rotate', 'right'], onExecute: () => ctrl.rotateView(90)),
      CommandPaletteAction(id: 'theme', group: '视图', label: ctrl.isDarkMode ? '切换浅色外观' : '切换深色外观',
        icon: ctrl.isDarkMode ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
        keywords: const ['theme', 'dark', 'light'], onExecute: ctrl.toggleTheme),
      if (hasDoc) ...[
        CommandPaletteAction(id: 'page-insert-blank', group: '页面批处理', label: '在当前页后插入空白页',
          icon: Icons.note_add_outlined, shortcut: 'Ctrl+Shift+N', enabled: !ctrl.encrypted, keywords: const ['insert', 'blank', 'page'], onExecute: () => ctrl.insertBlankPageAfter(ctrl.currentPage - 1)),
        CommandPaletteAction(id: 'page-delete', group: '页面批处理', label: '删除页面…',
          icon: Icons.delete_sweep_outlined, shortcut: 'Ctrl+Shift+Del', enabled: !ctrl.encrypted && ctrl.pageCount > 1, keywords: const ['delete', 'remove', 'page'], onExecute: _handleDeletePagesDialog),
        CommandPaletteAction(id: 'page-extract', group: '页面批处理', label: '提取页面为 PDF…',
          icon: Icons.content_cut_rounded, keywords: const ['extract', 'page'], onExecute: _handleExtractPagesDialog),
        CommandPaletteAction(id: 'page-split', group: '页面批处理', label: '批量拆分 PDF / OFD…',
          icon: Icons.call_split_rounded, keywords: const ['split', 'batch', 'ofd'], onExecute: () => showSplitDialog(context, ctrl)),
        CommandPaletteAction(id: 'page-crop', group: '页面批处理', label: '裁剪页面 / 智能去白边…',
          icon: Icons.crop_rounded, enabled: !ctrl.encrypted, keywords: const ['crop', 'margin', 'trim'], onExecute: () => showCropPagesDialog(context, ctrl)),
        CommandPaletteAction(id: 'page-dup', group: '页面批处理', label: '复制当前/所选页',
          icon: Icons.control_point_duplicate_rounded, enabled: !ctrl.encrypted, keywords: const ['duplicate', 'page'], onExecute: () {
            final pages = ctrl.selectedThumbPages.isNotEmpty
                ? (ctrl.selectedThumbPages.toList()..sort())
                : [ctrl.currentPage - 1];
            ctrl.duplicatePages(pages);
          }),
        CommandPaletteAction(id: 'page-reverse', group: '页面批处理', label: '倒序排列全部页面',
          icon: Icons.swap_vert_rounded, enabled: !ctrl.encrypted && ctrl.pageCount >= 2, keywords: const ['reverse', 'page'], onExecute: ctrl.reverseAllPages),
        CommandPaletteAction(id: 'page-orientation', group: '页面批处理', label: '统一页面方向…',
          icon: Icons.auto_fix_high_rounded, enabled: !ctrl.encrypted, keywords: const ['orientation', 'rotate', 'ocr'], onExecute: () => showOrientationUnifyDialog(context, ctrl)),
        CommandPaletteAction(id: 'page-numbers', group: '页面批处理', label: '添加页码…',
          icon: Icons.format_list_numbered_rounded, enabled: !ctrl.encrypted, keywords: const ['page number', 'header', 'footer'], onExecute: () => showPageNumberDialog(context, ctrl)),
        CommandPaletteAction(id: 'page-watermark', group: '页面批处理', label: '添加文字水印…',
          icon: Icons.branding_watermark_outlined, enabled: !ctrl.encrypted, keywords: const ['watermark'], onExecute: () => showWatermarkDialog(context, ctrl)),
      ],
      CommandPaletteAction(id: 'about', group: '帮助', label: '关于与环境自检',
        icon: Icons.info_outline_rounded, keywords: const ['about', 'help'], onExecute: () => showAboutSelfCheckDialog(context, ctrl)),
      if (hasDoc)
        for (final tool in EditorTool.values)
          CommandPaletteAction(id: 'tool-${tool.name}', group: '批注工具', label: tool.label,
            icon: editorToolIcons[tool]!, shortcut: tool.shortcutKey, keywords: [tool.name], onExecute: () => ctrl.setTool(tool)),
    ]);
  }

  Future<void> _handleOpenFile() async {
    final picked = await FilePicker.pickFile(
      dialogTitle: '打开 PDF / OFD 文档',
      type: FileType.custom,
      allowedExtensions: const ['pdf', 'ofd'],
    );
    final path = picked?.path;
    if (path != null) {
      await _openPath(path);
    }
  }

  Future<void> _handleImageToPdf({List<String> initialPaths = const []}) async {
    await showImageToPdfDialog(
      context,
      widget.controller,
      initialPaths: initialPaths,
    );
  }

  Future<void> _handleMergePdf({List<String> initialPaths = const []}) async {
    await showMergeDialog(
      context,
      widget.controller,
      initialPaths: initialPaths,
    );
  }

  Future<bool> _handleSave() async {
    final ctrl = widget.controller;
    if (!ctrl.hasDocument) return false;
    ctrl.flushPendingInlineEdits();
    if (ctrl.isOfdSource) {
      ctrl.showToast('OFD 原文件只读保护中，将另存为 PDF（原电子签章不受影响）');
      return _handleSaveAs();
    }
    return await ctrl.saveDocument();
  }

  Future<bool> _handleSaveAs() async {
    final ctrl = widget.controller;
    if (!ctrl.hasDocument) return false;
    ctrl.flushPendingInlineEdits();
    if (ctrl.encrypted) {
      ctrl.showToast('加密 PDF 无法重写入新文件，请选择支持解密的源文件', isError: true);
      return false;
    }
    final outPath = await NativeBridge.pickSaveFile(
      dialogTitle: '另存为 PDF',
      fileName: ctrl.isOfdSource
          ? '${ctrl.fileStem}.pdf'
          : '${ctrl.fileStem}_edited.pdf',
      filterLabel: 'PDF 文档 (*.pdf)',
      ext: 'pdf',
    );
    if (outPath == null || outPath.trim().isEmpty) return false;
    return await ctrl.saveDocument(saveAsPath: outPath);
  }

  Future<void> _handleExportCurrentPng() async {
    final ctrl = widget.controller;
    if (!ctrl.hasDocument) return;
    final outPath = await NativeBridge.pickSaveFile(
      dialogTitle: '导出当前页为 PNG',
      fileName: '${ctrl.fileStem}_p${ctrl.currentPage}.png',
      filterLabel: 'PNG 图片 (*.png)',
      ext: 'png',
    );
    if (outPath == null || outPath.trim().isEmpty) return;
    await ctrl.exportCurrentPagePng(outPath);
  }

  Future<void> _handleExportPagesDialog() async {
    final ctrl = widget.controller;
    if (!ctrl.hasDocument) return;
    final res = await showPageRangeDialog(
      context,
      totalPages: ctrl.pageCount,
      title: '导出页面 / 图片',
      confirmLabel: '开始导出',
      initialRange: _defaultRangeText(),
      showIncludeAnnotations: true,
      showExportOptions: true,
    );
    if (res == null || res.pagesZeroBased.isEmpty) return;

    if (res.exportFormat == ExportFormatChoice.pdf) {
      final outPath = await NativeBridge.pickSaveFile(
        dialogTitle: '导出选定页为 PDF',
        fileName: '${ctrl.fileStem}_export.pdf',
        filterLabel: 'PDF 文档 (*.pdf)',
        ext: 'pdf',
      );
      if (outPath == null || outPath.trim().isEmpty) return;
      await ctrl.extractOrExportPdf(
        pagesZeroBased: res.pagesZeroBased,
        targetPath: outPath,
        includeAnnotations: res.includeAnnotations,
      );
      return;
    }

    if (res.exportFormat == ExportFormatChoice.txt) {
      final outPath = await NativeBridge.pickSaveFile(
        dialogTitle: '提取选定页纯文本',
        fileName: '${ctrl.fileStem}_text.txt',
        filterLabel: '纯文本 (*.txt)',
        ext: 'txt',
      );
      if (outPath == null || outPath.trim().isEmpty) return;
      await ctrl.exportTextToFile(
        pagesZeroBased: res.pagesZeroBased,
        targetPath: outPath,
      );
      return;
    }

    if (res.exportFormat == ExportFormatChoice.pngEach ||
        res.exportFormat == ExportFormatChoice.jpgEach) {
      final asJpeg = res.exportFormat == ExportFormatChoice.jpgEach;
      final outDir = await PlatformFileService.pickExportDirectory(
        dialogTitle: asJpeg ? '选择 JPG 输出目录' : '选择 PNG 输出目录',
      );
      if (outDir == null || outDir.trim().isEmpty) return;
      await ctrl.exportImages(
        pagesZeroBased: res.pagesZeroBased,
        longMode: false,
        vertical: true,
        targetPathOrDir: outDir,
        includeAnnotations: res.includeAnnotations,
        dpi: res.dpi,
        asJpeg: asJpeg,
        jpegQuality: res.jpegQuality,
      );
      return;
    }

    final isVertical = res.exportFormat == ExportFormatChoice.pngLongV;
    final suffix = isVertical ? 'long_v' : 'long_h';
    final outPath = await NativeBridge.pickSaveFile(
      dialogTitle: '保存拼接长图 PNG',
      fileName: '${ctrl.fileStem}_$suffix.png',
      filterLabel: 'PNG 图片 (*.png)',
      ext: 'png',
    );
    if (outPath == null || outPath.trim().isEmpty) return;
    await ctrl.exportImages(
      pagesZeroBased: res.pagesZeroBased,
      longMode: true,
      vertical: isVertical,
      targetPathOrDir: outPath,
      includeAnnotations: res.includeAnnotations,
      dpi: res.dpi,
    );
  }

  Future<void> _handlePrintDialog() async {
    final ctrl = widget.controller;
    if (!ctrl.hasDocument) return;
    final res = await showPageRangeDialog(
      context,
      totalPages: ctrl.pageCount,
      title: '打印文档',
      confirmLabel: '打印',
      initialRange: '1-${ctrl.pageCount}',
      showIncludeAnnotations: true,
      showPrintOptions: true,
    );
    if (res == null || res.pagesZeroBased.isEmpty || !mounted) return;
    await showStreamingPrintDialog(context, ctrl, res);
  }

  Future<void> _handleSecurityDecrypt() async {
    final ctrl = widget.controller;
    if (!ctrl.hasDocument || !mounted) return;
    await showSecurityDecryptDialog(context, ctrl);
  }

  Future<void> _handleCompressPdf() async {
    final ctrl = widget.controller;
    if (!ctrl.hasDocument || ctrl.encrypted || !mounted) return;
    await showCompressPdfDialog(context, ctrl);
  }

  Future<void> _handleApplyRedactions() async {
    final ctrl = widget.controller;
    if (!ctrl.hasDocument || !ctrl.hasPendingRedactions || !mounted) return;
    final ok = await showApplyRedactionsConfirmDialog(
      context,
      count: ctrl.pendingRedactionCount,
    );
    if (!ok || !mounted) return;
    await ctrl.applyPendingRedactions();
  }

  Future<void> _handleDeletePagesDialog({String? initialRange}) async {
    final ctrl = widget.controller;
    if (!ctrl.hasDocument || ctrl.encrypted) return;
    final res = await showPageRangeDialog(
      context,
      totalPages: ctrl.pageCount,
      title: '删除页面',
      confirmLabel: '确认删除',
      initialRange: initialRange ?? _defaultRangeText(),
    );
    if (res == null || res.pagesZeroBased.isEmpty) return;
    if (res.pagesZeroBased.length >= ctrl.pageCount) {
      ctrl.showToast('至少需保留 1 页', isError: true);
      return;
    }
    await ctrl.deletePages(res.pagesZeroBased);
  }

  Future<void> _handleExtractPagesDialog() async {
    final ctrl = widget.controller;
    if (!ctrl.hasDocument) return;
    final res = await showPageRangeDialog(
      context,
      totalPages: ctrl.pageCount,
      title: '提取页面另存为 PDF',
      confirmLabel: '提取',
      initialRange: _defaultRangeText(),
      showIncludeAnnotations: true,
    );
    if (res == null || res.pagesZeroBased.isEmpty) return;
    final outPath = await NativeBridge.pickSaveFile(
      dialogTitle: '保存提取的 PDF',
      fileName: '${ctrl.fileStem}_extracted.pdf',
      filterLabel: 'PDF 文档 (*.pdf)',
      ext: 'pdf',
    );
    if (outPath == null || outPath.trim().isEmpty) return;
    await ctrl.extractOrExportPdf(
      pagesZeroBased: res.pagesZeroBased,
      targetPath: outPath,
      includeAnnotations: res.includeAnnotations,
    );
  }

  Future<void> _showContextMenu({
    required int pageZeroBased,
    required Offset globalPos,
    String? annotId,
  }) async {
    final ctrl = widget.controller;
    if (!ctrl.hasDocument || pageZeroBased < 0 || pageZeroBased >= ctrl.pageCount) {
      return;
    }
    final selectedText = annotId == null
        ? await _workspaceKey.currentState?.getSelectedDocumentText()
        : null;
    if (!mounted) return;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (overlay == null) return;

    final annot = annotId == null
        ? null
        : ctrl.annotations.firstWhereOrNull((a) => a.id == annotId);
    final isMulti = ctrl.selectedIds.length > 1;
    final hasTextSelection =
        annot == null && selectedText != null && selectedText.isNotEmpty;

    final items = <PopupMenuEntry<String>>[
      if (hasTextSelection) ...[
        const PopupMenuItem(
          value: 'sel_copy',
          height: 36,
          child: DesktopMenuItemRow(
            icon: Icons.copy_rounded,
            label: '复制选中文本',
            shortcut: 'Ctrl+C',
          ),
        ),
        const PopupMenuItem(
          value: 'sel_highlight',
          height: 36,
          child: DesktopMenuItemRow(
            icon: Icons.highlight_rounded,
            label: '高亮选中文本',
          ),
        ),
        const PopupMenuItem(
          value: 'sel_underline',
          height: 36,
          child: DesktopMenuItemRow(
            icon: Icons.format_underlined_rounded,
            label: '下划线标记',
          ),
        ),
        const PopupMenuItem(
          value: 'sel_strikeout',
          height: 36,
          child: DesktopMenuItemRow(
            icon: Icons.strikethrough_s_rounded,
            label: '删除线标记',
          ),
        ),
        const PopupMenuItem(
          value: 'sel_squiggly',
          height: 36,
          child: DesktopMenuItemRow(
            icon: Icons.waves_rounded,
            label: '波浪线标记',
          ),
        ),
        const PopupMenuItem(
          value: 'sel_redact',
          height: 36,
          child: DesktopMenuItemRow(
            icon: Icons.block_rounded,
            label: '标记选区待涂黑',
            danger: true,
          ),
        ),
        const PopupMenuItem(
          value: 'sel_note',
          height: 36,
          child: DesktopMenuItemRow(
            icon: Icons.sticky_note_2_outlined,
            label: '为此段添加便签',
          ),
        ),
        const PopupMenuItem(
          value: 'sel_search',
          height: 36,
          child: DesktopMenuItemRow(
            icon: Icons.search_rounded,
            label: '在文档中搜索选中词',
          ),
        ),
        const PopupMenuDivider(height: 9),
      ],
      if (annot != null) ...[
        if (annot.kind == AnnotationKind.text && !annot.locked)
          const PopupMenuItem(
            value: 'annot_edit_text',
            height: 36,
            child: DesktopMenuItemRow(
              icon: Icons.edit_outlined,
              label: '编辑文字',
            ),
          ),
        const PopupMenuItem(
          value: 'annot_copy',
          height: 36,
          child: DesktopMenuItemRow(
            icon: Icons.copy_rounded,
            label: '复制批注',
            shortcut: 'Ctrl+C',
          ),
        ),
        const PopupMenuItem(
          value: 'annot_dup',
          height: 36,
          child: DesktopMenuItemRow(
            icon: Icons.control_point_duplicate_rounded,
            label: '创建副本',
            shortcut: 'Ctrl+D',
          ),
        ),
        PopupMenuItem(
          value: 'annot_top',
          enabled: !isMulti && ctrl.selectedZOrderCapability().canUp,
          height: 36,
          child: const DesktopMenuItemRow(
            icon: Icons.vertical_align_top_rounded,
            label: '置于顶层',
          ),
        ),
        PopupMenuItem(
          value: 'annot_bottom',
          enabled: !isMulti && ctrl.selectedZOrderCapability().canDown,
          height: 36,
          child: const DesktopMenuItemRow(
            icon: Icons.vertical_align_bottom_rounded,
            label: '置于底层',
          ),
        ),
        PopupMenuItem(
          value: 'annot_lock',
          enabled: !isMulti,
          height: 36,
          child: DesktopMenuItemRow(
            icon: annot.locked
                ? Icons.lock_open_rounded
                : Icons.lock_outline_rounded,
            label: annot.locked ? '解锁批注' : '锁定批注',
          ),
        ),
        const PopupMenuItem(
          value: 'annot_delete',
          height: 36,
          child: DesktopMenuItemRow(
            icon: Icons.delete_outline_rounded,
            label: '删除批注',
            shortcut: 'Del',
            danger: true,
          ),
        ),
        if (annot.kind == AnnotationKind.redact && !ctrl.encrypted)
          PopupMenuItem(
            value: 'apply_redactions',
            enabled: !ctrl.isBusy,
            height: 36,
            child: DesktopMenuItemRow(
              icon: Icons.block_rounded,
              label: '应用永久涂黑 (${ctrl.pendingRedactionCount})',
              danger: true,
            ),
          ),
        const PopupMenuDivider(height: 9),
      ],
      PopupMenuItem(
        enabled: false,
        height: 30,
        child: Text(
          '第 ${pageZeroBased + 1} 页',
          style: TextStyle(
            fontSize: AppTypography.caption,
            fontWeight: FontWeight.w700,
            color: context.appColors.mutedText,
          ),
        ),
      ),
      PopupMenuItem(
        value: 'page_rot_cw',
        enabled: !ctrl.encrypted && !ctrl.isBusy,
        height: 36,
        child: const DesktopMenuItemRow(
          icon: Icons.rotate_right_rounded,
          label: '顺时针旋转此页 90°',
        ),
      ),
      PopupMenuItem(
        value: 'page_rot_ccw',
        enabled: !ctrl.encrypted && !ctrl.isBusy,
        height: 36,
        child: const DesktopMenuItemRow(
          icon: Icons.rotate_left_rounded,
          label: '逆时针旋转此页 90°',
        ),
      ),
      PopupMenuItem(
        value: 'page_insert_blank',
        enabled: !ctrl.encrypted && !ctrl.isBusy,
        height: 36,
        child: const DesktopMenuItemRow(
          icon: Icons.note_add_outlined,
          label: '在此页后插入空白页',
        ),
      ),
      PopupMenuItem(
        value: 'page_duplicate',
        enabled: !ctrl.encrypted && !ctrl.isBusy,
        height: 36,
        child: const DesktopMenuItemRow(
          icon: Icons.control_point_duplicate_rounded,
          label: '复制此页',
        ),
      ),
      PopupMenuItem(
        value: 'page_move_prev',
        enabled: !ctrl.encrypted && !ctrl.isBusy && pageZeroBased > 0,
        height: 36,
        child: const DesktopMenuItemRow(
          icon: Icons.arrow_back_rounded,
          label: '前移一页',
        ),
      ),
      PopupMenuItem(
        value: 'page_move_next',
        enabled: !ctrl.encrypted &&
            !ctrl.isBusy &&
            pageZeroBased < ctrl.pageCount - 1,
        height: 36,
        child: const DesktopMenuItemRow(
          icon: Icons.arrow_forward_rounded,
          label: '后移一页',
        ),
      ),
      PopupMenuItem(
        value: 'page_extract',
        enabled: !ctrl.isBusy,
        height: 36,
        child: const DesktopMenuItemRow(
          icon: Icons.content_cut_rounded,
          label: '提取此页为 PDF',
        ),
      ),
      PopupMenuItem(
        value: 'page_export_png',
        enabled: !ctrl.isBusy,
        height: 36,
        child: const DesktopMenuItemRow(
          icon: Icons.image_outlined,
          label: '导出此页为 PNG',
        ),
      ),
      PopupMenuItem(
        value: 'page_delete',
        enabled: !ctrl.encrypted && !ctrl.isBusy && ctrl.pageCount > 1,
        height: 36,
        child: DesktopMenuItemRow(
          icon: Icons.delete_sweep_outlined,
          label: ctrl.encrypted
              ? '删除此页（加密文档不可删）'
              : ctrl.pageCount <= 1
                  ? '删除此页（至少保留 1 页）'
                  : '删除此页…',
          danger: true,
        ),
      ),
    ];

    final selected = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(globalPos.dx, globalPos.dy, 1, 1),
        Offset.zero & overlay.size,
      ),
      items: items,
    );
    if (selected == null || !mounted) return;

    switch (selected) {
      case 'sel_copy':
        await _workspaceKey.currentState?.copySelectedDocumentText();
        break;
      case 'sel_highlight':
        await _workspaceKey.currentState
            ?.annotateSelectedDocumentText(AnnotationKind.highlight);
        break;
      case 'sel_underline':
        await _workspaceKey.currentState
            ?.annotateSelectedDocumentText(AnnotationKind.underline);
        break;
      case 'sel_strikeout':
        await _workspaceKey.currentState
            ?.annotateSelectedDocumentText(AnnotationKind.strikeout);
        break;
      case 'sel_squiggly':
        await _workspaceKey.currentState
            ?.annotateSelectedDocumentText(AnnotationKind.squiggly);
        break;
      case 'sel_redact':
        await _workspaceKey.currentState
            ?.annotateSelectedDocumentText(AnnotationKind.redact);
        break;
      case 'sel_note':
        await _workspaceKey.currentState?.addNoteAtSelectedText();
        break;
      case 'sel_search':
        if (selectedText != null && selectedText.isNotEmpty) {
          final query = selectedText.length > 80
              ? selectedText.substring(0, 80)
              : selectedText;
          ctrl.openOrFocusSearch();
          ctrl.updateSearchQuery(query);
        }
        break;
      case 'apply_redactions':
        await _handleApplyRedactions();
        break;
      case 'annot_edit_text':
        if (annot != null) ctrl.startEditingText(annot.id);
        break;
      case 'annot_copy':
        ctrl.copySelectedAnnotations();
        break;
      case 'annot_dup':
        ctrl.duplicateSelectedAnnotations();
        break;
      case 'annot_top':
        if (ctrl.selectedIds.length == 1) ctrl.moveSelectedZOrder('top');
        break;
      case 'annot_bottom':
        if (ctrl.selectedIds.length == 1) ctrl.moveSelectedZOrder('bottom');
        break;
      case 'annot_lock':
        if (annot != null) {
          ctrl.patchAnnotation(annot.id, (c) => c.copyWith(locked: !c.locked));
        }
        break;
      case 'annot_delete':
        ctrl.deleteSelectedAnnotations();
        break;
      case 'page_rot_cw':
        await ctrl.rotatePages({pageZeroBased: 90});
        break;
      case 'page_rot_ccw':
        await ctrl.rotatePages({pageZeroBased: 270});
        break;
      case 'page_insert_blank':
        await ctrl.insertBlankPageAfter(pageZeroBased);
        break;
      case 'page_duplicate':
        await ctrl.duplicatePages([pageZeroBased]);
        break;
      case 'page_move_prev':
        await ctrl.movePage(pageZeroBased, pageZeroBased - 1);
        break;
      case 'page_move_next':
        await ctrl.movePage(pageZeroBased, pageZeroBased + 1);
        break;
      case 'page_extract':
        final outPdf = await NativeBridge.pickSaveFile(
          dialogTitle: '提取第 ${pageZeroBased + 1} 页',
          fileName: '${ctrl.fileStem}_p${pageZeroBased + 1}.pdf',
          filterLabel: 'PDF 文档 (*.pdf)',
          ext: 'pdf',
        );
        if (outPdf != null && outPdf.trim().isNotEmpty) {
          await ctrl.extractOrExportPdf(
            pagesZeroBased: [pageZeroBased],
            targetPath: outPdf,
            includeAnnotations: true,
          );
        }
        break;
      case 'page_export_png':
        final outDir = await PlatformFileService.pickExportDirectory(
          dialogTitle: '选择导出 PNG 的目录',
        );
        if (outDir != null && outDir.trim().isNotEmpty) {
          await ctrl.exportImages(
            pagesZeroBased: [pageZeroBased],
            longMode: false,
            vertical: true,
            targetPathOrDir: outDir,
            includeAnnotations: true,
          );
        }
        break;
      case 'page_delete':
        await _handleDeletePagesDialog(initialRange: '${pageZeroBased + 1}');
        break;
    }
  }

  Future<void> _onFilesDropped(DropDoneDetails details) async {
    setState(() => _draggingFilesOver = false);
    if (widget.controller.isBusy || !(ModalRoute.of(context)?.isCurrent ?? true)) {
      return;
    }
    final paths = details.files.map((f) => f.path).where((s) => s.isNotEmpty).toList();
    if (paths.isEmpty) return;

    final documentPaths = paths
        .where((s) {
          final ext = p.extension(s).toLowerCase();
          return ext == '.pdf' || ext == '.ofd';
        })
        .toList();
    if (documentPaths.length >= 2) {
      await _handleMergePdf(initialPaths: documentPaths);
      return;
    }
    if (documentPaths.length == 1) {
      await _openPath(documentPaths.first);
      return;
    }

    final imgExts = {
      for (final e in ImageToPdfService.supportedExtensions) '.${e.toLowerCase()}',
    };
    final imgPaths = paths
        .where((s) => imgExts.contains(p.extension(s).toLowerCase()))
        .toList();
    if (imgPaths.isNotEmpty) {
      await _handleImageToPdf(initialPaths: imgPaths);
      return;
    }

    widget.controller.showToast('仅支持拖入 PDF/OFD 或常见图片文件', isError: true);
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final c = context.appColors;

    return DropTarget(
      enable: !Platform.isAndroid &&
          !ctrl.isBusy &&
          (ModalRoute.of(context)?.isCurrent ?? true),
      onDragEntered: (_) => setState(() => _draggingFilesOver = true),
      onDragExited: (_) => setState(() => _draggingFilesOver = false),
      onDragDone: _onFilesDropped,
      child: Scaffold(
        backgroundColor: c.canvasBg,
        body: LayoutBuilder(
          builder: (context, rootConstraints) {
            final spec = WorkspaceLayoutSpec.fromSize(
              Size(rootConstraints.maxWidth, rootConstraints.maxHeight),
            );
            final leftBecameOverlay = !_lastLeftOverlay && spec.leftIsOverlay;
            final rightBecameOverlay =
                !_lastRightOverlay && spec.rightIsOverlay;
            _layoutSpec = spec;
            _lastLeftOverlay = spec.leftIsOverlay;
            _lastRightOverlay = spec.rightIsOverlay;
            if (leftBecameOverlay || rightBecameOverlay) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) {
                  ctrl.syncPanelOverridesOnBreakpointChange(
                    leftBecameOverlay: leftBecameOverlay,
                    rightBecameOverlay: rightBecameOverlay,
                  );
                }
              });
            }

            final leftOpen = ctrl.isThumbnailsOpenFor(spec);
            final rightOpen = ctrl.isRightPanelOpenFor(spec);
            final showLeftDocked = !spec.leftIsOverlay && leftOpen;
            final showRightDocked = !spec.rightIsOverlay && rightOpen;
            final showLeftOverlay = spec.leftIsOverlay && leftOpen;
            final showRightOverlay = spec.rightIsOverlay && rightOpen;
            final hasAnyOverlay = showLeftOverlay || showRightOverlay;

            Widget buildThumbnails({required bool overlay}) {
              return ThumbnailsSidebar(
                controller: ctrl,
                width: overlay
                    ? WorkspaceLayoutSpec.overlayLeftWidth
                    : WorkspaceLayoutSpec.dockedLeftWidth,
                compact: spec.compactThumbnails,
                isOverlay: overlay,
                onClose: overlay ? () => ctrl.toggleThumbnails(spec) : null,
                onDeleteDialog: _handleDeletePagesDialog,
                onExtractDialog: _handleExtractPagesDialog,
                onSplitDialog: () => showSplitDialog(context, ctrl),
                onExportDialog: _handleExportPagesDialog,
                onOrientationDialog: () =>
                    showOrientationUnifyDialog(context, ctrl),
                onPageNumberDialog: () => showPageNumberDialog(context, ctrl),
                onWatermarkDialog: () => showWatermarkDialog(context, ctrl),
                onMergeDialog: () => _handleMergePdf(),
                onCropDialog: () => showCropPagesDialog(context, ctrl),
                onPageContextMenu: (pageZeroBased, pos) => _showContextMenu(
                  pageZeroBased: pageZeroBased,
                  globalPos: pos,
                ),
              );
            }

            Widget buildInspector({required bool overlay}) {
              return RightInspector(
                controller: ctrl,
                width: overlay
                    ? WorkspaceLayoutSpec.overlayRightWidth
                    : WorkspaceLayoutSpec.dockedRightWidth,
                isOverlay: overlay,
                onClose: overlay ? () => ctrl.toggleRightPanel(spec) : null,
              );
            }

            return FocusTraversalGroup(
              policy: OrderedTraversalPolicy(),
              child: Stack(
                children: [
                  if (spec.isMobile)
                    MobileEditorShell(
                      controller: ctrl,
                      workspaceKey: _workspaceKey,
                      workspaceFocusNode: _workspaceFocusNode,
                      onOpenFile: _handleOpenFile,
                      onSelectTab: _handleSelectTab,
                      onCloseTab: _handleCloseTab,
                      onMergePdf: () => _handleMergePdf(),
                      onImageToPdf: () => _handleImageToPdf(),
                      onOpenPath: _openPath,
                      onSave: _handleSave,
                      onSaveAs: _handleSaveAs,
                      onExportCurrentPng: _handleExportCurrentPng,
                      onExportPagesDialog: _handleExportPagesDialog,
                      onPrintDialog: _handlePrintDialog,
                      onDeletePagesDialog: _handleDeletePagesDialog,
                      onExtractPagesDialog: _handleExtractPagesDialog,
                      onSecurityDecrypt: _handleSecurityDecrypt,
                      onCompressPdf: _handleCompressPdf,
                      onApplyRedactions: _handleApplyRedactions,
                      onOpenCommandPalette: _openCommandPalette,
                      onContextMenu: _showContextMenu,
                    )
                  else
                    Column(
                    children: [
                      FocusTraversalOrder(
                        order: const NumericFocusOrder(0),
                        child: DocumentTabBar(
                          controller: ctrl,
                          onOpenFile: _handleOpenFile,
                          onSelectTab: _handleSelectTab,
                          onCloseTab: _handleCloseTab,
                        ),
                      ),
                      FocusTraversalOrder(
                        order: const NumericFocusOrder(1),
                        child: ModernTopBar(
                          controller: ctrl,
                          thumbnailsActive: leftOpen,
                          rightPanelActive: rightOpen,
                          onToggleThumbnails: () => ctrl.toggleThumbnails(spec),
                          onToggleRightPanel: () => ctrl.toggleRightPanel(spec),
                          onOpenFile: _handleOpenFile,
                          onMergePdf: () => _handleMergePdf(),
                          onImageToPdf: () => _handleImageToPdf(),
                          onSave: _handleSave,
                          onSaveAs: _handleSaveAs,
                          onExportCurrentPng: _handleExportCurrentPng,
                          onExportPagesDialog: _handleExportPagesDialog,
                          onPrintDialog: _handlePrintDialog,
                          onAbout: () => showAboutSelfCheckDialog(context, ctrl),
                          onOpenCommandPalette: _openCommandPalette,
                          onSecurityDecrypt: _handleSecurityDecrypt,
                          onCompressPdf: _handleCompressPdf,
                          onApplyRedactions: _handleApplyRedactions,
                        ),
                      ),
                      Expanded(
                        child: ctrl.hasDocument
                            ? Stack(
                                children: [
                                  Row(
                                    children: [
                                      FocusTraversalOrder(
                                        order: const NumericFocusOrder(1.5),
                                        child: VerticalToolRail(controller: ctrl),
                                      ),
                                      if (showLeftDocked)
                                        FocusTraversalOrder(
                                          order: const NumericFocusOrder(2),
                                          child:
                                              buildThumbnails(overlay: false),
                                        ),
                                      Expanded(
                                        child: LayoutBuilder(
                                          builder: (context, canvasBox) {
                                            final canvasW = canvasBox.maxWidth;
                                            final hasContext = ToolContextStrip.isVisibleFor(ctrl);
                                            final searchMaxW = math.min(340.0, math.max(220.0, canvasW - 24));
                                            final shareTopBand = canvasW - 24 >=
                                                ToolContextStrip.inlineWidthFor(ctrl) + searchMaxW + 10;
                                            return Stack(
                                              children: [
                                                Positioned.fill(
                                                  child: FocusTraversalOrder(
                                                    order:
                                                        const NumericFocusOrder(
                                                      3.5,
                                                    ),
                                                    child: PdfWorkspaceView(
                                                      key: _workspaceKey,
                                                      controller: ctrl,
                                                      focusNode:
                                                          _workspaceFocusNode,
                                                      onContextMenu: (
                                                        pIdx,
                                                        pos,
                                                        annotId,
                                                      ) =>
                                                          _showContextMenu(
                                                        pageZeroBased: pIdx,
                                                        globalPos: pos,
                                                        annotId: annotId,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                                if (hasContext || ctrl.searchOpen)
                                                  Positioned(
                                                    top: 10,
                                                    left: 12,
                                                    right: 12,
                                                    child: Flex(
                                                      direction: shareTopBand ? Axis.horizontal : Axis.vertical,
                                                      mainAxisSize: MainAxisSize.min,
                                                      crossAxisAlignment: shareTopBand ? CrossAxisAlignment.start : CrossAxisAlignment.end,
                                                      children: [
                                                        Flexible(
                                                          flex: shareTopBand ? 1 : 0,
                                                          child: Align(
                                                            alignment: Alignment.topLeft,
                                                            child: FocusTraversalOrder(
                                                              order: const NumericFocusOrder(3),
                                                              child: ToolContextStrip(
                                                                controller: ctrl,
                                                                onApplyRedactions:
                                                                    _handleApplyRedactions,
                                                              ),
                                                            ),
                                                          ),
                                                        ),
                                                        if (hasContext && ctrl.searchOpen)
                                                          const SizedBox(width: 10, height: 8),
                                                        if (ctrl.searchOpen)
                                                          FocusTraversalOrder(
                                                            order: const NumericFocusOrder(3.8),
                                                            child: SearchFloatingBar(
                                                              controller: ctrl,
                                                              maxWidth: searchMaxW,
                                                            ),
                                                          ),
                                                      ],
                                                    ),
                                                  ),
                                              ],
                                            );
                                          },
                                        ),
                                      ),
                                      if (showRightDocked)
                                        FocusTraversalOrder(
                                          order: const NumericFocusOrder(4),
                                          child: buildInspector(overlay: false),
                                        ),
                                    ],
                                  ),
                                  // 窄屏/中屏覆盖抽屉遮罩（不挤压画布，不触发缩放跳变）
                                  if (hasAnyOverlay)
                                    Positioned.fill(
                                      child: GestureDetector(
                                        behavior: HitTestBehavior.opaque,
                                        onTap: () =>
                                            ctrl.closeOverlayPanels(spec),
                                        child: Container(
                                          color: Colors.black.withValues(
                                            alpha: ctrl.isDarkMode ? 0.42 : 0.2,
                                          ),
                                        ),
                                      ),
                                    ),
                                  if (showLeftOverlay)
                                    Positioned(
                                      top: 0,
                                      bottom: 0,
                                      left: VerticalToolRail.width,
                                      child: FocusTraversalOrder(
                                        order: const NumericFocusOrder(2),
                                        child: buildThumbnails(overlay: true),
                                      ),
                                    ),
                                  if (showRightOverlay)
                                    Positioned(
                                      top: 0,
                                      bottom: 0,
                                      right: 0,
                                      child: FocusTraversalOrder(
                                        order: const NumericFocusOrder(4),
                                        child: buildInspector(overlay: true),
                                      ),
                                    ),
                                ],
                              )
                            : WelcomeView(
                                controller: ctrl,
                                onOpenFile: _handleOpenFile,
                                onMergePdf: () => _handleMergePdf(),
                                onImageToPdf: () => _handleImageToPdf(),
                                onOpenPath: _openPath,
                                onOpenCommandPalette: _openCommandPalette,
                              ),
                      ),
                      FocusTraversalOrder(
                        order: const NumericFocusOrder(5),
                        child: ModernStatusBar(
                          controller: ctrl,
                          onOpenProblems: () =>
                              showProblemsDialog(context, ctrl),
                          onOpenOfdSeals: () =>
                              showOfdSealsDialog(context, ctrl),
                        ),
                      ),
                    ],
                  ),

            // 加载 / 批处理状态提示气泡
            if (ctrl.isBusy || ctrl.loading)
              Positioned(
                top: (spec.isMobile
                        ? MobileEditorShell.topBarHeight
                        : DocumentTabBar.height + ModernTopBar.height) +
                    8,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: c.surfaceBg.withValues(alpha: 0.96),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: c.border),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.14),
                            blurRadius: 12,
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            ctrl.busyMessage ?? '正在加载文档...',
                            style: const TextStyle(fontSize: AppTypography.body),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),

            // 底部 Toast 提示
            if (ctrl.toastMessage != null)
              Positioned(
                bottom: spec.isMobile
                    ? MobileEditorShell.bottomBarHeight +
                        (ctrl.hasDocument
                            ? MobileEditorShell.pageFilmstripHeight
                            : 0) +
                        16
                    : 44,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: Center(
                    child: Container(
                      constraints: const BoxConstraints(maxWidth: 460),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: ctrl.toastIsError
                            ? const Color(0xFFDC2626)
                            : (ctrl.isDarkMode
                                ? const Color(0xFF282F3D)
                                : const Color(0xFF1F2937)),
                        borderRadius: BorderRadius.circular(9),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.2),
                            blurRadius: 14,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                      child: Text(
                        ctrl.toastMessage!,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: AppTypography.body,
                        ),
                      ),
                    ),
                  ),
                ),
              ),

            // 外部文件拖拽高亮覆盖
            if (_draggingFilesOver)
              Positioned.fill(
                child: IgnorePointer(
                  child: Container(
                    color: c.accent.withValues(alpha: 0.12),
                    alignment: Alignment.center,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 24,
                        vertical: 16,
                      ),
                      decoration: BoxDecoration(
                        color: c.surfaceBg,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: c.accent, width: 2),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.file_download_outlined,
                              size: 28, color: c.accent),
                          const SizedBox(width: 12),
                          const Text(
                            '松开以打开/合并 PDF 或 OFD，或将 PNG/JPG 转为 PDF',
                            style: TextStyle(
                              fontSize: AppTypography.title,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
