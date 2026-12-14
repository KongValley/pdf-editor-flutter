import 'dart:async';
import 'dart:ffi' show nullptr;
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:pdfium_dart/pdfium_dart.dart' as pdfium;
import 'package:pdfrx/pdfrx.dart' hide PdfPoint;
import 'package:uuid/uuid.dart';

import '../models/annotation_model.dart';
import '../models/app_settings.dart';
import '../models/document_models.dart';
import '../services/export_and_print_service.dart';
import '../services/image_to_pdf_service.dart';
import '../services/native_bridge.dart';
import '../services/orientation_service.dart';
import '../services/pdf_engine_service.dart';
import '../services/pdf_outline_service.dart';
import '../services/platform_file_service.dart';
import '../services/recent_and_log_service.dart';
import '../services/sidecar_service.dart';
import '../services/system_fonts_service.dart';
import '../services/ofd/ofd_models.dart';
import '../services/ofd/ofd_to_pdf_bridge.dart';
import '../ui/layout/workspace_breakpoints.dart';
import '../utils/page_range.dart';

part 'document_session.dart';

enum ZoomIntent { fitWidth, fitPage, manual }

class EditorController extends ChangeNotifier {
  EditorController() {
    _init();
  }

  static const _uuid = Uuid();
  static const int _maxAnnotUndo = 100;
  static const int _maxPageUndo = 5;

  // -------------------------------------------------------------------------
  // 多标签页独立文档会话（激活会话委托）
  // -------------------------------------------------------------------------
  final List<_DocumentSession> _sessions = [];
  _DocumentSession _activeSession = _DocumentSession();

  String? get filePath => _activeSession.filePath;
  set filePath(String? value) => _activeSession.filePath = value;

  String? get activeRenderPath => _activeSession.activeRenderPath;
  set activeRenderPath(String? value) =>
      _activeSession.activeRenderPath = value;

  bool get isOfdSource => _activeSession.isOfdSource;
  set isOfdSource(bool value) => _activeSession.isOfdSource = value;

  String? get sourceFilePath => _activeSession.sourceFilePath;
  set sourceFilePath(String? value) => _activeSession.sourceFilePath = value;

  List<OfdSealInfo> get ofdSeals => _activeSession.ofdSeals;
  set ofdSeals(List<OfdSealInfo> value) => _activeSession.ofdSeals = value;

  List<OfdOutlineNode> get _ofdOutlines => _activeSession.ofdOutlines;
  set _ofdOutlines(List<OfdOutlineNode> value) =>
      _activeSession.ofdOutlines = value;

  List<String> get ofdWarnings => _activeSession.ofdWarnings;
  set ofdWarnings(List<String> value) => _activeSession.ofdWarnings = value;

  String? get password => _activeSession.password;
  set password(String? value) => _activeSession.password = value;

  bool get encrypted => _activeSession.encrypted;
  set encrypted(bool value) => _activeSession.encrypted = value;

  int get docPermissions => _activeSession.docPermissions;
  set docPermissions(int value) => _activeSession.docPermissions = value;

  int get securityRevision => _activeSession.securityRevision;
  set securityRevision(int value) => _activeSession.securityRevision = value;

  bool get hasPendingRedactions =>
      annotations.any((a) => a.kind == AnnotationKind.redact);

  int get pendingRedactionCount =>
      annotations.where((a) => a.kind == AnnotationKind.redact).length;

  int get viewerRevision => _activeSession.viewerRevision;
  set viewerRevision(int value) => _activeSession.viewerRevision = value;

  /// 页面操作后同步隐藏 PdfViewer 短暂释放句柄（覆盖原路径时用）
  bool suspendViewer = false;
  bool loading = false;
  Completer<void>? _pendingOpen;
  String? loadError;

  int get pageCount => _activeSession.pageCount;
  set pageCount(int value) => _activeSession.pageCount = value;

  List<({double w, double h})> get pageSizes => _activeSession.pageSizes;
  set pageSizes(List<({double w, double h})> value) =>
      _activeSession.pageSizes = value;

  List<int> get pageRotations => _activeSession.pageRotations;
  set pageRotations(List<int> value) => _activeSession.pageRotations = value;

  PdfDocument? get activePdfDoc => _activeSession.activePdfDoc;
  set activePdfDoc(PdfDocument? value) => _activeSession.activePdfDoc = value;

  int get currentPage => _activeSession.currentPage;
  set currentPage(int value) => _activeSession.currentPage = value;

  double get scale => _activeSession.scale;
  set scale(double value) => _activeSession.scale = value;

  int get viewRotationDeg => _activeSession.viewRotationDeg;
  set viewRotationDeg(int value) => _activeSession.viewRotationDeg = value;

  ReadingViewMode viewMode = ReadingViewMode.continuous;

  bool get dirty => _activeSession.dirty;
  set dirty(bool value) => _activeSession.dirty = value;

  bool get anySessionDirty =>
      _activeSession.dirty || _sessions.any((s) => s.dirty);

  // -------------------------------------------------------------------------
  // 工具、界面、面板与持久化设置
  // -------------------------------------------------------------------------
  AppSettings appSettings = const AppSettings();
  final Set<String> _userModifiedPrefs = {};
  Timer? _settingsSaveTimer;
  Timer? _sessionSaveTimer;
  bool _sessionPersistenceEnabled = false;

  EditorTool tool = EditorTool.select;
  StampPreset stampPreset = StampPreset.approved;
  String? activeCustomStampId;
  SavedSignatureItem? activeSignaturePreset;
  String? defaultFontFamily;

  bool showThumbnails = true;
  bool showRightPanel = true;
  bool _dockedThumbnailsOpen = true;
  bool _dockedRightPanelOpen = true;
  bool _overlayThumbnailsOpen = false;
  bool _overlayRightPanelOpen = false;
  int rightPanelTab = 0; // 0: 属性, 1: 注释列表, 2: 大纲
  bool searchOpen = false;
  int searchFocusSeq = 0;
  bool autoCollapseDock = true;
  int dockExpandSeq = 0;
  bool isFullscreen = false;
  bool isDarkMode = false;

  ZoomIntent get zoomIntent => _activeSession.zoomIntent;
  set zoomIntent(ZoomIntent value) => _activeSession.zoomIntent = value;

  bool get _needsInitialAutoFit => _activeSession.needsInitialAutoFit;
  set _needsInitialAutoFit(bool value) =>
      _activeSession.needsInitialAutoFit = value;

  String? busyMessage;
  String? toastMessage;
  bool toastIsError = false;
  Timer? _toastTimer;

  // -------------------------------------------------------------------------
  // 注释、选中、撤销栈、剪贴板、图片缓存
  // -------------------------------------------------------------------------
  List<PdfAnnotationItem> get annotations => _activeSession.annotations;
  set annotations(List<PdfAnnotationItem> value) =>
      _activeSession.annotations = value;

  Set<String> get selectedIds => _activeSession.selectedIds;
  List<_UndoEntry> get _undoStack => _activeSession.undoStack;
  List<_UndoEntry> get _redoStack => _activeSession.redoStack;

  List<PdfAnnotationItem>? get _batchStartSnapshot =>
      _activeSession.batchStartSnapshot;
  set _batchStartSnapshot(List<PdfAnnotationItem>? value) =>
      _activeSession.batchStartSnapshot = value;

  List<PdfAnnotationItem> _clipboard = [];

  String? get editingTextId => _activeSession.editingTextId;
  set editingTextId(String? value) => _activeSession.editingTextId = value;

  AnnotationKind? listKindFilter;
  bool listCurrentPageOnly = false;
  String listSearchQuery = '';
  String? listColorFilter;

  bool searchCaseSensitive = false;
  bool searchWholeWord = false;
  bool searchRegex = false;
  bool searchInAnnotations = true;
  String? searchPatternError;

  final Set<VoidCallback> _inlineCommitHooks = {};

  int? get _pendingRestorePage => _activeSession.pendingRestorePage;
  set _pendingRestorePage(int? value) =>
      _activeSession.pendingRestorePage = value;

  double? get _pendingRestoreZoom => _activeSession.pendingRestoreZoom;
  set _pendingRestoreZoom(double? value) =>
      _activeSession.pendingRestoreZoom = value;

  Map<String, Uint8List> get imageBytesCache => _activeSession.imageBytesCache;
  Map<String, ui.Image> get loadedImages => _activeSession.loadedImages;

  Directory? get _workDir => _activeSession.workDir;
  set _workDir(Directory? value) => _activeSession.workDir = value;

  String? get _ofdBridgePath => _activeSession.ofdBridgePath;
  set _ofdBridgePath(String? value) => _activeSession.ofdBridgePath = value;

  int get _workSeq => _activeSession.workSeq;
  set _workSeq(int value) => _activeSession.workSeq = value;

  // -------------------------------------------------------------------------
  // 缩略图多选、大纲、搜索、阅读历史、最近文件、问题面板、字体
  // -------------------------------------------------------------------------
  Set<int> get selectedThumbPages => _activeSession.selectedThumbPages;

  List<PdfOutlineNode> get outlineNodes => _activeSession.outlineNodes;
  set outlineNodes(List<PdfOutlineNode> value) =>
      _activeSession.outlineNodes = value;

  bool get hasCustomOutlines => _activeSession.hasCustomOutlines;
  set hasCustomOutlines(bool value) =>
      _activeSession.hasCustomOutlines = value;

  List<int> get _backHistory => _activeSession.backHistory;
  List<int> get _forwardHistory => _activeSession.forwardHistory;
  bool _navigatingHistory = false;

  List<RecentDocumentEntry> recentFiles = [];
  final List<DocumentTabItem> openTabs = [];
  List<SystemFontInfo> systemFonts = [];
  final List<ProblemEntry> problems = [];

  final PdfViewerController viewerController = PdfViewerController();
  late final PdfTextSearcher textSearcher = PdfTextSearcher(viewerController)
    ..addListener(_onSearchChanged);

  String get searchQuery => _activeSession.searchQuery;
  set searchQuery(String value) => _activeSession.searchQuery = value;

  int get searchMatchesCount => _activeSession.searchMatchesCount;
  set searchMatchesCount(int value) =>
      _activeSession.searchMatchesCount = value;

  int get searchCurrentIndex => _activeSession.searchCurrentIndex;
  set searchCurrentIndex(int value) =>
      _activeSession.searchCurrentIndex = value;

  // -------------------------------------------------------------------------
  // 计算属性
  // -------------------------------------------------------------------------
  bool get hasDocument => activeRenderPath != null && pageCount > 0;
  bool get isBusy => busyMessage != null;
  bool get canAnnotUndo => _undoStack.any((e) => e is _AnnotUndoEntry);
  bool get canAnnotRedo => _redoStack.any((e) => e is _AnnotUndoEntry);
  bool get canPageUndo => _undoStack.any((e) => e is _PageSnapshot);
  bool get canPageRedo => _redoStack.any((e) => e is _PageSnapshot);
  bool get canUndo => _undoStack.isNotEmpty;
  bool get canRedo => _redoStack.isNotEmpty;
  bool get canGoBack => _backHistory.isNotEmpty;
  bool get canGoForward => _forwardHistory.isNotEmpty;

  PdfAnnotationItem? get singleSelectedAnnotation {
    if (selectedIds.length != 1) return null;
    final id = selectedIds.first;
    for (final a in annotations) {
      if (a.id == id) return a;
    }
    return null;
  }

  String get displayFileName => filePath == null ? '' : p.basename(filePath!);

  String get fileStem =>
      filePath == null ? 'document' : p.basenameWithoutExtension(filePath!);

  bool _disposed = false;

  Future<void> _init() async {
    final loadedSettings = await AppDataService.loadSettings();
    if (_disposed) return;
    _applyLoadedSettings(loadedSettings);

    final loadedRecent = await AppDataService.listRecent();
    if (_disposed) return;
    if (recentFiles.isEmpty && loadedRecent.isNotEmpty) {
      recentFiles = loadedRecent;
      notifyListeners();
    }
    try {
      final fonts = await SystemFontsService.listFonts();
      if (_disposed) return;
      systemFonts = fonts;
      notifyListeners();
    } catch (_) {}
  }

  void _applyLoadedSettings(AppSettings s) {
    appSettings = s;
    if (!_userModifiedPrefs.contains('isDarkMode')) {
      isDarkMode = s.isDarkMode;
    }
    if (!_userModifiedPrefs.contains('viewMode')) {
      viewMode = switch (s.viewMode) {
        'single' => ReadingViewMode.single,
        'twoPage' => ReadingViewMode.twoPage,
        _ => ReadingViewMode.continuous,
      };
    }
    if (!_userModifiedPrefs.contains('showThumbnails')) {
      showThumbnails = s.showThumbnails;
      _dockedThumbnailsOpen = s.showThumbnails;
    }
    if (!_userModifiedPrefs.contains('showRightPanel')) {
      showRightPanel = s.showRightPanel;
      _dockedRightPanelOpen = s.showRightPanel;
    }
    if (!_userModifiedPrefs.contains('autoCollapseDock')) {
      autoCollapseDock = s.autoCollapseDock;
    }
    if (!_userModifiedPrefs.contains('defaultFontFamily') &&
        s.defaultFontFamily != null) {
      defaultFontFamily = s.defaultFontFamily;
    }
    if (activeSignaturePreset == null && s.savedSignatures.isNotEmpty) {
      activeSignaturePreset = s.savedSignatures.first;
    }
    notifyListeners();
  }

  String get measureUnit => appSettings.measureUnit;
  double get measureScaleRatio => appSettings.measureScaleRatio;

  ToolStylePresetData stylePresetForTool(EditorTool t) {
    final kind = t.annotationKind;
    if (kind == null) {
      return const ToolStylePresetData(
        colorHex: '#e03131',
        opacity: 1.0,
        thickness: 1.5,
      );
    }
    return stylePresetForKind(kind, toolOverride: t);
  }

  ToolStylePresetData stylePresetForKind(
    AnnotationKind kind, {
    EditorTool? toolOverride,
  }) {
    final toolKey = (toolOverride ?? _toolForKind(kind)).name;
    final def = kToolDefaults[kind]!;
    final saved = appSettings.toolPresets[toolKey];
    if (saved != null) return saved;
    return ToolStylePresetData(
      colorHex: def.colorHex,
      opacity: def.opacity,
      thickness: def.thickness,
      fontSize: def.fontSize,
      fontFamily: defaultFontFamily,
    );
  }

  EditorTool _toolForKind(AnnotationKind kind) => switch (kind) {
    AnnotationKind.highlight => EditorTool.highlight,
    AnnotationKind.underline => EditorTool.underline,
    AnnotationKind.strikeout => EditorTool.strikeout,
    AnnotationKind.squiggly => EditorTool.squiggly,
    AnnotationKind.rect => EditorTool.rect,
    AnnotationKind.ellipse => EditorTool.ellipse,
    AnnotationKind.ink => EditorTool.ink,
    AnnotationKind.arrow => EditorTool.arrow,
    AnnotationKind.measure => EditorTool.measure,
    AnnotationKind.text => EditorTool.text,
    AnnotationKind.note => EditorTool.note,
    AnnotationKind.stamp => EditorTool.stamp,
    AnnotationKind.signature => EditorTool.signature,
    AnnotationKind.image => EditorTool.image,
    AnnotationKind.redact => EditorTool.redact,
  };

  void updateToolPreset(
    EditorTool t,
    ToolStylePresetData Function(ToolStylePresetData cur) updater,
  ) {
    final cur = stylePresetForTool(t);
    final next = updater(cur);
    final map = Map<String, ToolStylePresetData>.from(appSettings.toolPresets);
    map[t.name] = next;
    updateSettings((s) => s.copyWith(toolPresets: map));
  }

  void setMeasureCalibration({String? unit, double? scaleRatio}) {
    final nextUnit =
        unit != null && kMeasureUnits.contains(unit) ? unit : appSettings.measureUnit;
    final nextRatio =
        (scaleRatio != null && scaleRatio.isFinite && scaleRatio > 0)
            ? scaleRatio.clamp(0.0001, 100000.0).toDouble()
            : appSettings.measureScaleRatio;
    updateSettings(
      (s) => s.copyWith(measureUnit: nextUnit, measureScaleRatio: nextRatio),
    );
  }

  void addCustomStamp(CustomStampTemplate tpl) {
    final next = [
      for (final s in appSettings.customStamps)
        if (s.id != tpl.id) s,
      tpl,
    ];
    activeCustomStampId = tpl.id;
    updateSettings((s) => s.copyWith(customStamps: next));
  }

  void removeCustomStamp(String id) {
    final next = appSettings.customStamps.where((s) => s.id != id).toList();
    if (activeCustomStampId == id) activeCustomStampId = null;
    updateSettings((s) => s.copyWith(customStamps: next));
  }

  void addSavedSignature(SavedSignatureItem sig) {
    final next = [
      for (final s in appSettings.savedSignatures)
        if (s.id != sig.id) s,
      sig,
    ];
    activeSignaturePreset = sig;
    updateSettings((s) => s.copyWith(savedSignatures: next));
  }

  void removeSavedSignature(String id) {
    final next = appSettings.savedSignatures.where((s) => s.id != id).toList();
    if (activeSignaturePreset?.id == id) {
      activeSignaturePreset = next.firstOrNull;
    }
    updateSettings((s) => s.copyWith(savedSignatures: next));
  }

  void updateSettings(AppSettings Function(AppSettings cur) updater) {
    appSettings = updater(appSettings);
    _scheduleSaveSettings();
    notifyListeners();
  }

  void _scheduleSaveSettings() {
    _settingsSaveTimer?.cancel();
    _settingsSaveTimer = Timer(const Duration(milliseconds: 220), () {
      if (!_disposed) {
        unawaited(AppDataService.saveSettings(appSettings));
      }
    });
  }

  void _scheduleSaveSession() {
    if (!_sessionPersistenceEnabled || _disposed) return;
    _sessionSaveTimer?.cancel();
    _sessionSaveTimer = Timer(const Duration(milliseconds: 300), () {
      if (!_disposed && _sessionPersistenceEnabled) {
        unawaited(AppDataService.saveSession(buildSessionStateSnapshot()));
      }
    });
  }

  AppSessionState buildSessionStateSnapshot() {
    final saved = <SavedTabSession>[];
    final seen = <String>{};
    for (final tab in effectiveTabs) {
      final norm = _normPath(tab.path);
      if (!seen.add(norm)) continue;
      final session = _findSessionByPath(tab.path);
      saved.add(
        SavedTabSession(
          path: tab.path,
          page: session?.currentPage ?? tab.page,
          scale: session?.scale ?? 1.0,
          zoomIntent: (session?.zoomIntent ?? ZoomIntent.fitWidth).name,
          viewRotationDeg: session?.viewRotationDeg ?? 0,
        ),
      );
    }
    return AppSessionState(
      activePath: filePath,
      tabs: saved,
    );
  }

  Future<void> flushPersistence() async {
    _settingsSaveTimer?.cancel();
    _sessionSaveTimer?.cancel();
    await AppDataService.saveSettings(appSettings);
    if (_sessionPersistenceEnabled) {
      await AppDataService.saveSession(buildSessionStateSnapshot());
    }
  }

  void _onSearchChanged() {
    searchMatchesCount = textSearcher.matches.length;
    searchCurrentIndex = textSearcher.currentIndex ?? -1;
    notifyListeners();
  }

  void toggleTheme() {
    _userModifiedPrefs.add('isDarkMode');
    isDarkMode = !isDarkMode;
    appSettings = appSettings.copyWith(isDarkMode: isDarkMode);
    _scheduleSaveSettings();
    notifyListeners();
  }

  static String _normPath(String path) => p.canonicalize(path);

  _DocumentSession? _findSessionByPath(String path) {
    final norm = _normPath(path);
    for (final s in _sessions) {
      if (s.filePath != null && _normPath(s.filePath!) == norm) {
        return s;
      }
    }
    return null;
  }

  bool isSessionDirty(String path) {
    final session = _findSessionByPath(path);
    if (session != null) return session.dirty;
    if (isTabActive(path)) return dirty;
    return false;
  }

  String _sessionUnsavedSummary(_DocumentSession session) {
    final parts = <String>[];
    final annotOps = session.undoStack.whereType<_AnnotUndoEntry>().length;
    final pageOps = session.undoStack.whereType<_PageSnapshot>().length;
    if (annotOps > 0) parts.add('$annotOps 次批注修改');
    if (pageOps > 0) parts.add('$pageOps 次页面结构修改');
    if (session.hasCustomOutlines) parts.add('书签目录修改');
    if (parts.isEmpty && session.dirty) parts.add('文档已修改');
    return parts.join('、');
  }

  List<({String path, String title, String summary})> get dirtySessions {
    final out = <({String path, String title, String summary})>[];
    if (_sessions.isEmpty && _activeSession.dirty && _activeSession.filePath != null) {
      out.add((
        path: _activeSession.filePath!,
        title: p.basename(_activeSession.filePath!),
        summary: _sessionUnsavedSummary(_activeSession),
      ));
      return out;
    }
    for (final s in _sessions) {
      if (s.dirty && s.filePath != null) {
        out.add((
          path: s.filePath!,
          title: p.basename(s.filePath!),
          summary: _sessionUnsavedSummary(s),
        ));
      }
    }
    return out;
  }

  void _upsertOpenTab(DocumentTabItem tab) {
    final idx = openTabs.indexWhere(
      (t) => _normPath(t.path) == _normPath(tab.path),
    );
    if (idx >= 0) {
      openTabs[idx] = tab;
    } else {
      openTabs.add(tab);
    }
  }

  void _syncActiveTabEntry() {
    final activePath = filePath;
    if (!hasDocument || activePath == null) return;
    _upsertOpenTab(
      DocumentTabItem(
        path: activePath,
        title: p.basename(activePath),
        page: currentPage,
        pageCount: pageCount,
        encrypted: encrypted,
        dirty: dirty,
      ),
    );
  }

  /// 确保当前处于打开态的文档与各已加载会话同步反映在顶部标签栏中
  List<DocumentTabItem> get effectiveTabs {
    final activePath = filePath;
    final sessionByNorm = <String, _DocumentSession>{
      for (final s in _sessions)
        if (s.filePath != null) _normPath(s.filePath!): s,
    };
    final out = <DocumentTabItem>[];
    for (final t in openTabs) {
      final norm = _normPath(t.path);
      final live = sessionByNorm[norm];
      if (live != null) {
        out.add(
          t.copyWith(
            title: p.basename(live.filePath!),
            page: live.currentPage,
            pageCount: live.pageCount,
            encrypted: live.encrypted,
            dirty: live.dirty,
          ),
        );
      } else if (activePath != null && _normPath(activePath) == norm && hasDocument) {
        out.add(
          t.copyWith(
            title: displayFileName,
            page: currentPage,
            pageCount: pageCount,
            encrypted: encrypted,
            dirty: dirty,
          ),
        );
      } else {
        out.add(t);
      }
    }
    if (hasDocument &&
        activePath != null &&
        !out.any((t) => _normPath(t.path) == _normPath(activePath))) {
      out.add(
        DocumentTabItem(
          path: activePath,
          title: displayFileName,
          page: currentPage,
          pageCount: pageCount,
          encrypted: encrypted,
          dirty: dirty,
        ),
      );
    }
    return List<DocumentTabItem>.unmodifiable(out);
  }

  bool isTabActive(String path) =>
      hasDocument &&
      filePath != null &&
      _normPath(filePath!) == _normPath(path);

  /// 切换到内存中已打开的文档会话（保留批注、撤销栈、缩放与阅读位置）。
  Future<bool> switchToTab(String path) async {
    if (isBusy || loading) return false;
    final existing = _findSessionByPath(path);
    if (existing == null) return false;
    if (existing == _activeSession) return true;
    flushPendingInlineEdits();
    _activateSession(existing, showRestoreToast: false);
    if (existing.filePath != null) {
      unawaited(AppDataService.recordRecent(existing.filePath!, existing.currentPage));
    }
    return true;
  }

  Future<void> cycleTab(int delta) async {
    final tabs = effectiveTabs;
    if (tabs.length < 2) return;
    final curIdx = tabs.indexWhere((t) => isTabActive(t.path));
    final start = curIdx < 0 ? 0 : curIdx;
    final nextIdx = ((start + delta) % tabs.length + tabs.length) % tabs.length;
    final next = tabs[nextIdx];
    await switchToTab(next.path);
  }

  void _activateSession(
    _DocumentSession target, {
    bool showRestoreToast = false,
  }) {
    final prev = _activeSession;
    if (prev != target && prev.hasDocument && _sessions.contains(prev)) {
      prev.activePdfDoc = null;
      _syncTabEntryForSession(prev);
    }
    textSearcher.resetTextSearch();
    _activeSession = target;
    target.viewerRevision++;
    target.activePdfDoc = null;
    if (target.currentPage > 0 && target.pageCount > 0) {
      target.pendingRestorePage = target.currentPage;
      if (target.zoomIntent == ZoomIntent.manual && target.scale > 0) {
        target.pendingRestoreZoom = target.scale;
      } else {
        target.needsInitialAutoFit = true;
      }
    }
    _syncTabEntryForSession(target);
    _syncWindowTitle();
    _syncNativeDirty();
    searchOpen = target.searchQuery.isNotEmpty;
    notifyListeners();
    _scheduleSaveSession();
    if (target.searchQuery.isNotEmpty) {
      final q = target.searchQuery;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposed && _activeSession == target && target.searchQuery == q) {
          _startTextSearchWithCurrentOptions(q);
        }
      });
    }
    if (showRestoreToast && target.currentPage > 1) {
      showToast('已回到上次阅读位置（第 ${target.currentPage} 页）');
    }
  }

  void _syncTabEntryForSession(_DocumentSession s) {
    if (s.filePath == null) return;
    _upsertOpenTab(
      DocumentTabItem(
        path: s.filePath!,
        title: p.basename(s.filePath!),
        page: s.currentPage,
        pageCount: s.pageCount,
        encrypted: s.encrypted,
        dirty: s.dirty,
      ),
    );
  }

  /// 从标签栏移除一个非激活标签并清理其独立会话资源（不会中断当前文档）
  void removeInactiveTab(String path) {
    if (isTabActive(path)) return;
    final norm = _normPath(path);
    final session = _findSessionByPath(path);
    openTabs.removeWhere((t) => _normPath(t.path) == norm);
    if (session != null) {
      _sessions.remove(session);
      final cleanup = _detachSessionResources(session);
      _disposeSessionImages(session);
      unawaited(_deleteWorkTargets(cleanup.workDir, cleanup.bridgePath));
    }
    _syncNativeDirty();
    _scheduleSaveSession();
    notifyListeners();
  }

  /// 关闭指定标签会话：若是激活标签则切换至相邻已打开标签或回到开始页
  Future<void> closeTabSession(String path) async {
    if (!isTabActive(path)) {
      removeInactiveTab(path);
      return;
    }
    flushPendingInlineEdits();
    final tabs = effectiveTabs;
    final idx = tabs.indexWhere((t) => _normPath(t.path) == _normPath(path));
    final closing = _activeSession;
    _sessions.remove(closing);
    openTabs.removeWhere((t) => _normPath(t.path) == _normPath(path));

    _DocumentSession? nextActive;
    if (idx >= 0 && tabs.length > 1) {
      final neighbor = tabs[idx + 1 < tabs.length ? idx + 1 : idx - 1];
      nextActive = _findSessionByPath(neighbor.path);
    }
    nextActive ??= _sessions.isNotEmpty ? _sessions.last : null;

    final cleanup = _detachSessionResources(closing);
    _disposeSessionImages(closing);

    if (nextActive != null) {
      _activateSession(nextActive);
    } else {
      _activeSession = _DocumentSession();
      searchOpen = false;
      textSearcher.resetTextSearch();
      _syncWindowTitle();
      _syncNativeDirty();
      notifyListeners();
    }
    _scheduleSaveSession();
    await _deleteWorkTargets(cleanup.workDir, cleanup.bridgePath);
  }

  /// 关闭当前激活文档并切换到相邻会话或回到欢迎开始页（调用方需先完成未保存确认）
  Future<void> closeCurrentDocument({bool removeFromTabs = true}) async {
    flushPendingInlineEdits();
    final closing = _activeSession;
    final closingPath = closing.filePath;
    if (removeFromTabs && closingPath != null) {
      openTabs.removeWhere(
        (t) => _normPath(t.path) == _normPath(closingPath),
      );
    }
    _sessions.remove(closing);
    final cleanup = _detachSessionResources(closing);
    _disposeSessionImages(closing);

    if (_sessions.isNotEmpty) {
      _activateSession(_sessions.last);
    } else {
      textSearcher.resetTextSearch();
      searchOpen = false;
      _activeSession = _DocumentSession();
      _syncWindowTitle();
      _syncNativeDirty();
      notifyListeners();
    }
    _scheduleSaveSession();
    await _deleteWorkTargets(cleanup.workDir, cleanup.bridgePath);
  }

  void showToast(String msg, {bool isError = false}) {
    _toastTimer?.cancel();
    toastMessage = msg;
    toastIsError = isError;
    notifyListeners();
    _toastTimer = Timer(const Duration(seconds: 3), () {
      toastMessage = null;
      notifyListeners();
    });
  }

  void addProblem(String source, String message, [String? detail]) {
    problems.insert(
      0,
      ProblemEntry(
        id: _uuid.v4(),
        timestamp: DateTime.now(),
        source: source,
        message: message,
        detail: detail,
      ),
    );
    if (problems.length > 20) {
      problems.removeRange(20, problems.length);
    }
    notifyListeners();
  }

  void clearProblems() {
    problems.clear();
    notifyListeners();
  }

  void _syncNativeDirty() {
    NativeBridge.setDirty(anySessionDirty);
  }

  void _setDirty(bool value) {
    final wasDirty = dirty;
    dirty = value;
    _syncActiveTabEntry();
    _syncNativeDirty();
    _syncWindowTitle();
    if (wasDirty != value) {
      notifyListeners();
    } else {
      notifyListeners();
    }
  }

  void _syncWindowTitle() {
    final name = displayFileName;
    final title = name.isEmpty
        ? 'PDF 编辑器'
        : '$name${dirty ? ' *' : ''} — PDF 编辑器';
    NativeBridge.setTitle(title);
  }

  Future<T?> runBusy<T>(String message, Future<T> Function() task) async {
    if (loading || _disposed) return null;
    if (busyMessage != null) {
      showToast('正在执行「$busyMessage」，请稍候…', isError: true);
      return null;
    }
    busyMessage = message;
    notifyListeners();
    try {
      return await task();
    } finally {
      busyMessage = null;
      notifyListeners();
    }
  }

  Future<Directory> _ensureWorkDir() async {
    if (_workDir != null && _workDir!.existsSync()) return _workDir!;
    final dir = Directory(
      p.join(
        Directory.systemTemp.path,
        'pdf_editor_work_${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    dir.createSync(recursive: true);
    _workDir = dir;
    return dir;
  }

  void registerInlineCommitHook(VoidCallback cb) => _inlineCommitHooks.add(cb);

  void unregisterInlineCommitHook(VoidCallback cb) =>
      _inlineCommitHooks.remove(cb);

  void flushPendingInlineEdits() {
    for (final cb in List<VoidCallback>.from(_inlineCommitHooks)) {
      cb();
    }
  }

  void _scheduleViewerRestore({required int page, double? zoom}) {
    _pendingRestorePage = page;
    _pendingRestoreZoom = zoom;
    _tryApplyPendingRestore();
  }

  void onViewerReady() {
    final hadRestoreZoom = _pendingRestoreZoom != null;
    _tryApplyPendingRestore();
    if (_needsInitialAutoFit && !hadRestoreZoom) {
      _needsInitialAutoFit = false;
      applyAutoFitForViewport();
    }
  }

  /// 按当前视口和缩放意图执行自动适配；用户手动缩放后不再覆盖。
  void applyAutoFitForViewport({bool isInitial = true}) {
    if (!hasDocument || !viewerController.isReady) return;
    if (!isInitial && zoomIntent == ZoomIntent.manual) return;
    final viewW = viewerController.viewSize.width;
    if (viewW <= 0) return;
    if (isInitial) {
      if (viewW < 680) {
        fitPage(userAction: false);
      } else {
        fitWidth(maxAutoZoom: 1.4, userAction: false);
      }
      return;
    }
    if (zoomIntent == ZoomIntent.fitPage) {
      fitPage(userAction: false);
    } else if (zoomIntent == ZoomIntent.fitWidth) {
      fitWidth(maxAutoZoom: 1.4, userAction: false);
    }
  }

  void onWorkspaceViewportResized() {
    if (!hasDocument || !viewerController.isReady) return;
    if (zoomIntent == ZoomIntent.manual) return;
    applyAutoFitForViewport(isInitial: false);
  }

  String get unsavedSummary {
    final parts = <String>[];
    final annotOps = _undoStack.whereType<_AnnotUndoEntry>().length;
    final pageOps = _undoStack.whereType<_PageSnapshot>().length;
    if (annotOps > 0) {
      parts.add('$annotOps 次批注修改');
    }
    if (pageOps > 0) {
      parts.add('$pageOps 次页面结构修改');
    }
    if (parts.isEmpty && dirty) {
      parts.add('文档已修改');
    }
    return parts.join('、');
  }

  void _tryApplyPendingRestore() {
    if (!viewerController.isReady) return;
    final pTarget = _pendingRestorePage;
    final zTarget = _pendingRestoreZoom;
    _pendingRestorePage = null;
    _pendingRestoreZoom = null;
    if (pTarget != null) {
      viewerController.goToPage(
        pageNumber: pTarget.clamp(1, math.max(1, pageCount)),
      );
    }
    if (zTarget != null) {
      viewerController.setZoom(viewerController.centerPosition, zTarget);
      scale = zTarget;
    }
  }

  void _deleteTempIfUnused(String path) {
    if (path == activeRenderPath) return;
    if (_isPathInUndoRedo(path)) return;
    final f = File(path);
    if (f.existsSync()) {
      unawaited(f.delete().catchError((_) => f));
    }
  }

  bool _isPathInUndoRedo(String path) {
    return _undoStack.whereType<_PageSnapshot>().any(
          (snapshot) => snapshot.tempPdfPath == path,
        ) ||
        _redoStack.whereType<_PageSnapshot>().any(
          (snapshot) => snapshot.tempPdfPath == path,
        );
  }

  void _clearRedoStack() {
    final removed = List<_UndoEntry>.from(_redoStack);
    _redoStack.clear();
    for (final entry in removed) {
      if (entry is _PageSnapshot) {
        _deleteTempIfUnused(entry.tempPdfPath);
      }
    }
  }

  void _trimUndoStack() {
    while (_undoStack.length > _maxAnnotUndo) {
      final oldest = _undoStack.removeAt(0);
      if (oldest is _PageSnapshot) {
        _deleteTempIfUnused(oldest.tempPdfPath);
      }
    }
    var pageSnaps = _undoStack.whereType<_PageSnapshot>().length;
    while (pageSnaps > _maxPageUndo) {
      final idx = _undoStack.indexWhere((e) => e is _PageSnapshot);
      if (idx < 0) break;
      final removed = _undoStack.removeAt(idx) as _PageSnapshot;
      pageSnaps--;
      _deleteTempIfUnused(removed.tempPdfPath);
    }
  }

  ({Directory? workDir, String? bridgePath}) _detachSessionResources(
    _DocumentSession s,
  ) {
    s.historyDebounce?.cancel();
    s.undoStack.clear();
    s.redoStack.clear();
    s.batchStartSnapshot = null;
    s.pendingRestorePage = null;
    s.pendingRestoreZoom = null;
    final dir = s.workDir;
    s.workDir = null;
    final bridgePath = s.ofdBridgePath;
    s.ofdBridgePath = null;
    return (workDir: dir, bridgePath: bridgePath);
  }

  void _disposeSessionImages(_DocumentSession s) {
    for (final im in s.loadedImages.values) {
      im.dispose();
    }
    s.loadedImages.clear();
    s.imageBytesCache.clear();
  }

  Future<void> _deleteWorkTargets(
    Directory? dir,
    String? bridgePath, {
    bool deferIfLocked = true,
  }) async {
    Future<void> attempt() async {
      if (dir != null && dir.existsSync()) {
        await dir.delete(recursive: true).catchError((_) => dir);
      }
      if (bridgePath != null && bridgePath != activeRenderPath) {
        final f = File(bridgePath);
        if (f.existsSync()) {
          await f.delete().catchError((_) => f);
        }
      }
    }

    await attempt();
    final stillLocked =
        (dir != null && dir.existsSync()) ||
        (bridgePath != null &&
            bridgePath != activeRenderPath &&
            File(bridgePath).existsSync());
    if (deferIfLocked && stillLocked) {
      await Future<void>.delayed(const Duration(milliseconds: 120));
      await attempt();
    }
  }

  void _recordOfdWarnings(List<String> rawWarnings) {
    final unique = <String>[];
    final seen = <String>{};
    for (final w in rawWarnings) {
      final trimmed = w.trim();
      if (trimmed.isEmpty || !seen.add(trimmed)) continue;
      unique.add(trimmed);
    }
    ofdWarnings = unique;
    for (final w in unique) {
      addProblem('OFD 兼容性', w);
    }
  }

  void _remapPageMetadata(int? Function(int oldPageIndex) mapper) {
    if (isOfdSource) {
      ofdSeals = [for (final seal in ofdSeals) seal.remapPages(mapper)];
      _ofdOutlines = [
        for (final node in _ofdOutlines) node.remapPages(mapper),
      ];
      if (!hasCustomOutlines) {
        outlineNodes = _convertOfdOutlines(_ofdOutlines, pageCount);
        return;
      }
    }
    if (outlineNodes.isEmpty) return;
    PdfOutlineNode remap(PdfOutlineNode node) {
      final dest = node.dest;
      final index = dest == null ? null : mapper(dest.pageNumber - 1);
      return PdfOutlineNode(
        title: node.title,
        dest: index == null || dest == null
            ? null
            : PdfDest(index + 1, dest.command, dest.params),
        children: node.children.map(remap).toList(),
      );
    }

    outlineNodes = outlineNodes.map(remap).toList();
    hasCustomOutlines = true;
  }

  // -------------------------------------------------------------------------
  // 打开 / 关闭 / 保存
  // -------------------------------------------------------------------------
  Future<bool> openDocument(
    String path, {
    String? docPassword,
    Future<String?> Function(bool wrongPassword)? promptPassword,
    bool forceReload = false,
    int? initialPageOverride,
    double? initialScaleOverride,
    ZoomIntent? initialZoomIntentOverride,
    int? initialViewRotationOverride,
    bool silentOnError = false,
  }) async {
    // 系统“打开方式”和启动时恢复标签可能同时到达。
    while (_pendingOpen != null) {
      await _pendingOpen!.future;
    }
    if (_disposed || isBusy) return false;

    final existing = _findSessionByPath(path);
    if (existing != null && !forceReload) {
      flushPendingInlineEdits();
      if (existing != _activeSession) {
        _activateSession(existing, showRestoreToast: true);
      }
      if (existing.filePath != null) {
        await AppDataService.recordRecent(
          existing.filePath!,
          existing.currentPage,
        );
        recentFiles = await AppDataService.listRecent();
        notifyListeners();
      }
      return true;
    }

    final pending = _pendingOpen = Completer<void>();
    loading = true;
    loadError = null;
    notifyListeners();

    String? attemptPw = docPassword;
    var wrongPw = false;
    OfdBridgeResult? bridgeResult;
    var bridgeAdopted = false;

    try {
      final isOfd = p.extension(path).toLowerCase() == '.ofd';
      var inspectPath = path;
      if (isOfd) {
        bridgeResult = await const OfdToPdfBridge().convertFile(path);
        inspectPath = bridgeResult.pdfPath;
        if (bridgeResult.pageCount == 0) {
          throw StateError('OFD 文档没有可渲染页面');
        }
      }
      while (true) {
        final inspect = await PdfEngineService.inspectDocument(
          inspectPath,
          password: attemptPw,
          loadAnnotationImages: true,
        );
        if (_disposed) return false;
        if (inspect.passwordRequired) {
          if (promptPassword == null) {
            loading = false;
            notifyListeners();
            return false;
          }
          final entered = await promptPassword(wrongPw);
          if (entered == null) {
            loading = false;
            notifyListeners();
            return false;
          }
          attemptPw = entered;
          wrongPw = true;
          continue;
        }
        if (!inspect.ok) {
          loading = false;
          loadError = inspect.error ?? '打开文件失败';
          if (!silentOnError) {
            showToast(loadError!, isError: true);
            addProblem('打开文件', loadError!);
          }
          notifyListeners();
          return false;
        }

        flushPendingInlineEdits();
        textSearcher.resetTextSearch();

        // 若是 forceReload 替换已有会话，先记下待清理旧资源；若是全新文档，保持已有其他标签会话在内存中活跃。
        ({Directory? workDir, String? bridgePath})? replaceCleanup;
        late final _DocumentSession targetSession;
        if (existing != null) {
          _disposeSessionImages(existing);
          replaceCleanup = _detachSessionResources(existing);
          targetSession = _DocumentSession()
            ..viewerRevision = existing.viewerRevision;
          _sessions[_sessions.indexOf(existing)] = targetSession;
        } else if (!_activeSession.hasDocument &&
            _activeSession.filePath == null &&
            _sessions.isEmpty) {
          targetSession = _activeSession;
          _sessions.add(targetSession);
        } else {
          if (_activeSession.hasDocument &&
              !_sessions.contains(_activeSession)) {
            _sessions.add(_activeSession);
          }
          targetSession = _DocumentSession();
          _sessions.add(targetSession);
        }

        targetSession.filePath = path;
        targetSession.activeRenderPath = inspectPath;
        targetSession.ofdBridgePath = bridgeResult?.pdfPath;
        bridgeAdopted = bridgeResult != null;
        targetSession.isOfdSource = isOfd;
        targetSession.sourceFilePath = isOfd ? path : null;
        targetSession.ofdSeals = bridgeResult?.seals ?? [];
        targetSession.ofdOutlines = bridgeResult?.outlines ?? [];
        targetSession.ofdWarnings = const [];
        targetSession.password = attemptPw;
        targetSession.encrypted = attemptPw != null && attemptPw.isNotEmpty;
        targetSession.docPermissions = inspect.permissions;
        targetSession.securityRevision = inspect.securityRevision;
        targetSession.pageCount = inspect.pageCount;
        targetSession.pageSizes = inspect.pageSizes;
        targetSession.pageRotations = inspect.pageRotations;
        targetSession.viewRotationDeg = initialViewRotationOverride ?? 0;
        targetSession.currentPage = 1;
        targetSession.hasCustomOutlines = false;
        targetSession.outlineNodes = bridgeResult == null
            ? []
            : _convertOfdOutlines(targetSession.ofdOutlines, inspect.pageCount);
        _activeSession = targetSession;
        if (bridgeResult != null && bridgeResult.warnings.isNotEmpty) {
          _recordOfdWarnings(bridgeResult.warnings);
        }

        // 读取批注：加密文档优先加载已保存的 sidecar（即使已清空为 []），
        // 非加密文档优先使用 PDF 内部 /PdEditorData，并在后台展示剥离副本防止重影。
        final sidecar = await SidecarService.readSidecar(path);
        if (_disposed) return false;
        if (targetSession.encrypted) {
          if (sidecar != null) {
            targetSession.annotations = sidecar.annotations
                .where((a) => a.page >= 0 && a.page < targetSession.pageCount)
                .toList();
          } else {
            targetSession.annotations = inspect.annotations;
          }
        } else if (inspect.annotations.isNotEmpty) {
          targetSession.annotations = inspect.annotations;
          final strippedPath = await _createWorkingTarget();
          final stripRes = await PdfEngineService.stripPdEditorAnnotations(
            sourcePath: inspectPath,
            targetPath: strippedPath,
            password: attemptPw,
          );
          if (stripRes.ok) {
            targetSession.activeRenderPath = strippedPath;
          }
        } else if (sidecar != null && sidecar.annotations.isNotEmpty) {
          targetSession.annotations = sidecar.annotations
              .where((a) => a.page >= 0 && a.page < targetSession.pageCount)
              .toList();
        } else {
          targetSession.annotations = [];
        }
        if ((targetSession.encrypted || isOfd) && sidecar?.outlines != null) {
          targetSession.outlineNodes = sidecar!.outlines!;
          targetSession.hasCustomOutlines = true;
        }

        // 异步加载批注引用图片与自定义字体
        targetSession.imageBytesCache.addAll(inspect.annotationImages);
        unawaited(_restoreAnnotationAssets(targetSession));

        // 恢复上次阅读页
        final recent = await AppDataService.getRecentFor(path);
        if (_disposed) return false;
        final defaultResumePage =
            (recent != null && recent.page > 1 && recent.page <= pageCount)
            ? recent.page
            : 1;
        final resumePage =
            (initialPageOverride != null &&
                initialPageOverride >= 1 &&
                initialPageOverride <= pageCount)
            ? initialPageOverride
            : defaultResumePage;
        targetSession.currentPage = resumePage;
        targetSession.zoomIntent =
            initialZoomIntentOverride ?? ZoomIntent.fitWidth;
        if (initialZoomIntentOverride == ZoomIntent.manual &&
            initialScaleOverride != null) {
          targetSession.scale = initialScaleOverride;
          targetSession.needsInitialAutoFit = false;
          targetSession.pendingRestorePage = resumePage;
          targetSession.pendingRestoreZoom = initialScaleOverride;
        } else {
          targetSession.needsInitialAutoFit = true;
          targetSession.pendingRestorePage = resumePage;
        }
        if (targetSession.annotations.isNotEmpty) {
          rightPanelTab = 1;
        } else if (rightPanelTab == 1) {
          rightPanelTab = 0;
        }

        targetSession.viewerRevision++;
        targetSession.dirty = false;
        _syncTabEntryForSession(targetSession);
        _syncWindowTitle();
        _syncNativeDirty();
        searchOpen = false;
        loading = false;
        notifyListeners();
        _scheduleSaveSession();

        if (replaceCleanup != null) {
          await _deleteWorkTargets(
            replaceCleanup.workDir,
            replaceCleanup.bridgePath,
          );
        }

        await AppDataService.recordRecent(path, resumePage);
        recentFiles = await AppDataService.listRecent();
        await AppDataService.log('info', 'open', '打开文档', {
          'file': p.basename(path),
          'pages': pageCount,
          'encrypted': encrypted,
        });
        if (!silentOnError && resumePage > 1 && initialPageOverride == null) {
          showToast('已回到上次阅读位置（第 $resumePage 页）');
        }
        notifyListeners();
        return true;
      }
    } catch (e) {
      if (_disposed) return false;
      loading = false;
      loadError = '打开文档异常：$e';
      if (!silentOnError) {
        showToast(loadError!, isError: true);
      }
      notifyListeners();
      return false;
    } finally {
      _pendingOpen = null;
      pending.complete();
      if (!bridgeAdopted && bridgeResult != null) {
        final orphan = File(bridgeResult.pdfPath);
        if (orphan.existsSync()) {
          await orphan.delete().catchError((_) => orphan);
        }
      }
    }
  }

  Future<void> _restoreAnnotationAssets(_DocumentSession session) async {
    for (final ann in session.annotations) {
      if (_disposed || !_sessions.contains(session)) return;
      if (ann.kind == AnnotationKind.image) {
        await _loadImage(session, ann.imgId, ann.refPath);
      }
      if ((ann.kind == AnnotationKind.text ||
              ann.kind == AnnotationKind.stamp) &&
          ann.fontFamily != null &&
          ann.fontFamily!.isNotEmpty) {
        final face = await SystemFontsService.findFont(ann.fontFamily);
        if (face != null) {
          await SystemFontsService.ensureFlutterFontLoaded(face);
        }
      }
    }
    if (!_disposed && session == _activeSession) notifyListeners();
  }

  Future<String?> ensureImageLoaded(String imgId, String refPath) =>
      _loadImage(_activeSession, imgId, refPath);

  Future<String?> _loadImage(
    _DocumentSession session,
    String imgId,
    String refPath,
  ) async {
    if (session.loadedImages.containsKey(imgId)) return imgId;
    try {
      final bytes = session.imageBytesCache[imgId] ??
          await File(refPath).readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame().whenComplete(codec.dispose);
      if (_disposed || (session != _activeSession && !_sessions.contains(session))) {
        frame.image.dispose();
        return null;
      }
      session.imageBytesCache[imgId] = bytes;
      if (session.loadedImages.containsKey(imgId)) {
        frame.image.dispose();
      } else {
        session.loadedImages[imgId] = frame.image;
      }
      if (session == _activeSession) notifyListeners();
      return imgId;
    } catch (_) {
      return null;
    }
  }

  Future<({String imgId, int width, int height})?> importImageFile(
    String imagePath,
  ) async {
    final session = _activeSession;
    try {
      final rawBytes = await File(imagePath).readAsBytes();
      var normalizedBytes = rawBytes;
      ui.Codec codec;
      try {
        codec = await ui.instantiateImageCodec(normalizedBytes);
      } catch (_) {
        // BMP / TIFF / 非标准容器统一解码并转为 PNG，确保画布与 PDF 写入均可加载
        final decoded = img.decodeImage(rawBytes);
        if (decoded == null) return null;
        normalizedBytes = Uint8List.fromList(img.encodePng(decoded));
        codec = await ui.instantiateImageCodec(normalizedBytes);
      }
      final frame = await codec.getNextFrame().whenComplete(codec.dispose);
      if (_disposed || session != _activeSession) {
        frame.image.dispose();
        return null;
      }
      final imgId = _uuid.v4();
      imageBytesCache[imgId] = normalizedBytes;
      loadedImages[imgId] = frame.image;
      notifyListeners();
      return (
        imgId: imgId,
        width: frame.image.width,
        height: frame.image.height,
      );
    } catch (_) {
      return null;
    }
  }

  bool _canWriteTarget(String path, {bool allowCurrent = false}) {
    final session = _findSessionByPath(path);
    if (session == null || (allowCurrent && session == _activeSession)) {
      return true;
    }
    showToast('目标文件已在标签页中打开，请选择其他文件名', isError: true);
    return false;
  }

  Future<bool> _commitOutput(String path, {bool directory = false}) async {
    final ok = directory
        ? await PlatformFileService.commitSavedDirectory(path)
        : await PlatformFileService.commitSavedFile(path);
    if (!ok) {
      const error = '写入所选存储位置失败，请重新选择位置或检查权限后重试';
      showToast(error, isError: true);
      addProblem('保存', error);
    }
    return ok;
  }

  bool get _needsOutlineWrite =>
      hasCustomOutlines || (isOfdSource && outlineNodes.isNotEmpty);

  /// 供保存、分享和压缩使用。调用方提供独立的临时路径。
  Future<PdfOpSaveResult> writeCurrentPdf(String tempPath) async {
    final result = await PdfEngineService.saveWithAnnotations(
      sourcePath: activeRenderPath!,
      targetPath: tempPath,
      annotations: annotations,
      password: password,
      resolvedImages: imageBytesCache,
    );
    if (!result.ok || !_needsOutlineWrite) return result;
    final outlineResult = await PdfOutlineService.writeOutlinesToPdf(
      sourcePath: tempPath,
      targetPath: tempPath,
      outlines: outlineNodes,
      password: password,
    );
    return outlineResult.ok ? result : outlineResult;
  }

  Future<bool> saveFromUi({bool saveAs = false}) async {
    if (!hasDocument || filePath == null || isBusy || loading) return false;
    flushPendingInlineEdits();
    if (encrypted) {
      if (!saveAs) return saveDocument();
      showToast('加密 PDF 请使用“解密另存为无密副本”', isError: true);
      return false;
    }
    final session = _activeSession;
    final needsPicker = saveAs || isOfdSource ||
        (Platform.isAndroid && !await NativeBridge.hasSaveTarget(filePath!));
    if (session != _activeSession || _disposed) return false;
    if (!needsPicker) return saveDocument();
    final path = await NativeBridge.pickSaveFile(
      dialogTitle: '另存为 PDF',
      fileName: isOfdSource ? '$fileStem.pdf' : '${fileStem}_edited.pdf',
      filterLabel: 'PDF 文档 (*.pdf)',
      ext: 'pdf',
    );
    if (path == null || path.trim().isEmpty || session != _activeSession ||
        _disposed) {
      return false;
    }
    return saveDocument(saveAsPath: path);
  }

  Future<bool> saveDocument({String? saveAsPath}) async {
    if (!hasDocument || filePath == null || loading || isBusy) return false;
    flushPendingInlineEdits();
    if (isOfdSource && saveAsPath == null) {
      const msg = 'OFD 原文件只读保护中，请使用“另存为 PDF”保存，原电子签章不会被覆盖。';
      showToast(msg);
      addProblem('保存', msg);
      return false;
    }
    final targetPath = saveAsPath ?? filePath!;
    if (p.extension(targetPath).toLowerCase() == '.ofd') {
      const msg = 'OFD 文件不会被覆盖，请选择 PDF 文件作为保存目标。';
      showToast(msg, isError: true);
      addProblem('保存', msg);
      return false;
    }
    if (!_canWriteTarget(targetPath, allowCurrent: true)) return false;
    if (encrypted && !isTabActive(targetPath)) {
      showToast('加密 PDF 请使用“解密另存为无密副本”', isError: true);
      return false;
    }

    final res = await runBusy('正在保存文档…', () async {
      try {
        if (!encrypted) return await _savePdf(targetPath);
        await SidecarService.writeSidecar(
          targetPath,
          annotations: annotations,
          outlines: hasCustomOutlines ? outlineNodes : null,
        );
        _setDirty(false);
        showToast('加密文档的批注与书签已保存至同名 .pdfanno.json');
        return true;
      } on FileSystemException catch (e) {
        final message = '保存失败，请检查目标位置和文件占用情况：${e.message}';
        showToast(message, isError: true);
        addProblem('保存', message, e.toString());
        return false;
      }
    });
    return res ?? false;
  }

  Future<bool> _savePdf(String targetPath) async {
    final src = activeRenderPath!;
    final keepPage = currentPage;
    final keepScale = scale;
    final overwritePreview = _normPath(src) == _normPath(targetPath);
    final wasSuspended = suspendViewer;
    final parent = File(targetPath).parent;
    await parent.create(recursive: true);
    // 临时文件与目标同目录，跨盘另存为也能通过重命名一次替换。
    final staged = File(p.join(parent.path, '.${_uuid.v4()}.tmp'));
    String? cleanPath;
    try {
      final writeRes = await writeCurrentPdf(staged.path);
      if (!writeRes.ok) {
        final err = writeRes.error ?? '保存失败';
        showToast(err, isError: true);
        addProblem('保存', err);
        return false;
      }
      for (final w in writeRes.warnings) {
        addProblem('保存提示', w);
      }

      // 工作副本保留书签，批注仍由编辑层绘制。另存为后解除对原文件的依赖。
      if (_needsOutlineWrite || isTabActive(src) || overwritePreview) {
        cleanPath = await _createWorkingTarget();
        if (_needsOutlineWrite && annotations.isNotEmpty) {
          final stripped = await PdfEngineService.stripPdEditorAnnotations(
            sourcePath: staged.path,
            targetPath: cleanPath,
          );
          if (!stripped.ok) {
            showToast(stripped.error ?? '生成预览副本失败', isError: true);
            return false;
          }
        } else {
          await (_needsOutlineWrite ? staged : File(src)).copy(cleanPath);
        }
      }
      if (overwritePreview && !wasSuspended) {
        suspendViewer = true;
        notifyListeners();
        await Future<void>.delayed(const Duration(milliseconds: 80));
      }
      await staged.rename(targetPath);
      if (!await _commitOutput(targetPath)) return false;
      final newRenderPath = cleanPath ?? src;
      final oldPath = filePath!;
      final bridgePath = _ofdBridgePath;
      filePath = targetPath;
      activeRenderPath = newRenderPath;
      suspendViewer = wasSuspended;
      if (cleanPath != null) {
        viewerRevision++;
        _scheduleViewerRestore(page: keepPage, zoom: keepScale);
      }
      hasCustomOutlines = false;
      if (isOfdSource) {
        isOfdSource = false;
        sourceFilePath = null;
        ofdSeals = [];
        _ofdOutlines = [];
        ofdWarnings = [];
        if (bridgePath != null &&
            bridgePath != newRenderPath &&
            !_isPathInUndoRedo(bridgePath)) {
          await File(bridgePath).delete().catchError((_) => File(bridgePath));
          _ofdBridgePath = null;
        } else {
          _ofdBridgePath = bridgePath;
        }
      }
      final tab = DocumentTabItem(
        path: targetPath,
        title: p.basename(targetPath),
        page: keepPage,
        pageCount: pageCount,
        encrypted: encrypted,
        dirty: false,
      );
      openTabs.removeWhere(
        (item) =>
            _normPath(item.path) == _normPath(oldPath) ||
            _normPath(item.path) == _normPath(targetPath),
      );
      _upsertOpenTab(tab);
      _syncWindowTitle();
      await AppDataService.recordRecent(targetPath, keepPage);
      recentFiles = await AppDataService.listRecent();
      _setDirty(false);
      _scheduleSaveSession();
      if (File(SidecarService.sidecarPathFor(targetPath)).existsSync()) {
        try {
          await SidecarService.writeSidecar(targetPath, annotations: const []);
        } on FileSystemException catch (e) {
          addProblem('保存', 'PDF 已保存，清理旧批注文件失败', e.toString());
          showToast('PDF 已保存，旧批注文件清理失败', isError: true);
          return true;
        }
      }
      showToast('已保存：${p.basename(targetPath)}');
      await PdfEngineService.logSaved('保存文档', targetPath);
      return true;
    } finally {
      suspendViewer = wasSuspended;
      if (staged.existsSync()) await staged.delete().catchError((_) => staged);
      if (cleanPath != null) _deleteTempIfUnused(cleanPath);
    }
  }

  List<PdfOutlineNode> _convertOfdOutlines(
    List<OfdOutlineNode> nodes,
    int totalPages,
  ) {
    PdfOutlineNode convert(OfdOutlineNode node) {
      final page = node.pageIndex;
      return PdfOutlineNode(
        title: node.title,
        dest: page == null || page < 0 || page >= totalPages
            ? null
            : PdfDest(page + 1, PdfDestCommand.fit, null),
        children: [for (final child in node.children) convert(child)],
      );
    }

    return [for (final node in nodes) convert(node)];
  }

  // -------------------------------------------------------------------------
  // 工具 & 批注编辑 & 统一时间线撤销栈
  // -------------------------------------------------------------------------
  void setTool(EditorTool next) {
    if (tool == next) return;
    flushPendingInlineEdits();
    tool = next;
    editingTextId = null;
    notifyListeners();
  }

  void _pushAnnotUndoSnapshot([List<PdfAnnotationItem>? customBefore]) {
    _undoStack.add(
      _AnnotUndoEntry(
        List<PdfAnnotationItem>.unmodifiable(
          customBefore ?? List<PdfAnnotationItem>.from(annotations),
        ),
      ),
    );
    _trimUndoStack();
    _clearRedoStack();
  }

  void beginAnnotBatch() {
    _batchStartSnapshot ??= List<PdfAnnotationItem>.from(annotations);
  }

  void discardAnnotBatch() {
    _batchStartSnapshot = null;
  }

  void commitAnnotBatch() {
    final before = _batchStartSnapshot;
    _batchStartSnapshot = null;
    if (before != null) {
      _pushAnnotUndoSnapshot(before);
      _setDirty(true);
    }
  }

  void addAnnotation(
    PdfAnnotationItem ann, {
    bool selectAfter = true,
    bool recordHistory = true,
  }) {
    if (recordHistory) {
      _pushAnnotUndoSnapshot();
    }
    annotations = [...annotations, ann];
    if (selectAfter) {
      selectedIds
        ..clear()
        ..add(ann.id);
      rightPanelTab = 0;
      if (ann.kind == AnnotationKind.text) {
        editingTextId = ann.id;
      }
    }
    _setDirty(true);
    notifyListeners();
  }

  void addAnnotationsBatch(List<PdfAnnotationItem> items) {
    if (items.isEmpty) return;
    _pushAnnotUndoSnapshot();
    annotations = [...annotations, ...items];
    selectedIds
      ..clear()
      ..addAll(items.map((e) => e.id));
    rightPanelTab = 0;
    _setDirty(true);
    notifyListeners();
  }

  void patchAnnotation(
    String id,
    PdfAnnotationItem Function(PdfAnnotationItem cur) updater, {
    bool recordHistory = true,
  }) {
    final idx = annotations.indexWhere((a) => a.id == id);
    if (idx < 0) return;
    if (recordHistory) _pushAnnotUndoSnapshot();
    final updated = updater(annotations[idx]);
    final next = [...annotations];
    next[idx] = updated;
    annotations = next;
    _setDirty(true);
    notifyListeners();
  }

  void commitAnnotationDrag(List<PdfAnnotationItem> updatedItems) {
    if (updatedItems.isEmpty) return;
    _pushAnnotUndoSnapshot();
    final byId = {for (final a in updatedItems) a.id: a};
    annotations = [for (final a in annotations) byId[a.id] ?? a];
    _setDirty(true);
    notifyListeners();
  }

  void selectAnnotation(String? id, {bool additive = false}) {
    if (id == null) {
      selectedIds.clear();
      editingTextId = null;
    } else if (additive) {
      if (!selectedIds.add(id)) selectedIds.remove(id);
    } else {
      selectedIds
        ..clear()
        ..add(id);
      rightPanelTab = 0;
    }
    notifyListeners();
  }

  void deleteSelectedAnnotations() {
    if (selectedIds.isEmpty) return;
    _pushAnnotUndoSnapshot();
    annotations = annotations
        .where((a) => !selectedIds.contains(a.id))
        .toList();
    selectedIds.clear();
    editingTextId = null;
    _setDirty(true);
    notifyListeners();
  }

  void discardNewEmptyAnnotation(String id) {
    final idx = annotations.indexWhere((a) => a.id == id);
    if (idx < 0) return;
    annotations = annotations.where((a) => a.id != id).toList();
    selectedIds.remove(id);
    if (editingTextId == id) editingTextId = null;
    if (_undoStack.isNotEmpty && _undoStack.last is _AnnotUndoEntry) {
      final last = _undoStack.last as _AnnotUndoEntry;
      if (last.annotations.length == annotations.length &&
          last.annotations.every((a) => annotations.any((b) => b.id == a.id))) {
        _undoStack.removeLast();
      }
    }
    notifyListeners();
  }

  void deleteAnnotationById(String id) {
    _pushAnnotUndoSnapshot();
    annotations = annotations.where((a) => a.id != id).toList();
    selectedIds.remove(id);
    if (editingTextId == id) editingTextId = null;
    _setDirty(true);
    notifyListeners();
  }

  void moveSelectedZOrder(String direction) {
    if (selectedIds.length != 1) return;
    final id = selectedIds.first;
    final targetIdx = annotations.indexWhere((a) => a.id == id);
    if (targetIdx < 0) return;
    final page = annotations[targetIdx].page;
    final samePageIndices = <int>[];
    for (var i = 0; i < annotations.length; i++) {
      if (annotations[i].page == page) samePageIndices.add(i);
    }
    final posInPage = samePageIndices.indexOf(targetIdx);
    if (posInPage < 0) return;

    int? swapWith;
    switch (direction) {
      case 'bottom':
        if (posInPage > 0) swapWith = samePageIndices.first;
        break;
      case 'down':
        if (posInPage > 0) swapWith = samePageIndices[posInPage - 1];
        break;
      case 'up':
        if (posInPage < samePageIndices.length - 1) {
          swapWith = samePageIndices[posInPage + 1];
        }
        break;
      case 'top':
        if (posInPage < samePageIndices.length - 1) {
          swapWith = samePageIndices.last;
        }
        break;
    }
    if (swapWith == null) return;
    _pushAnnotUndoSnapshot();
    final next = [...annotations];
    final item = next.removeAt(targetIdx);
    next.insert(swapWith, item);
    annotations = next;
    _setDirty(true);
    notifyListeners();
  }

  ({bool canDown, bool canUp}) selectedZOrderCapability() {
    final sel = singleSelectedAnnotation;
    if (sel == null) return (canDown: false, canUp: false);
    final samePage = annotations.where((a) => a.page == sel.page).toList();
    final pos = samePage.indexWhere((a) => a.id == sel.id);
    return (canDown: pos > 0, canUp: pos >= 0 && pos < samePage.length - 1);
  }

  void copySelectedAnnotations() {
    if (selectedIds.isEmpty) return;
    _clipboard = annotations
        .where((a) => selectedIds.contains(a.id))
        .map((a) => a)
        .toList();
    showToast('已复制 ${_clipboard.length} 条批注');
  }

  void pasteAnnotations() {
    if (!hasDocument || _clipboard.isEmpty) return;
    final targetPage = (currentPage - 1).clamp(0, pageCount - 1);
    _pushAnnotUndoSnapshot();
    final pasted = <PdfAnnotationItem>[];
    for (final src in _clipboard) {
      pasted.add(
        src
            .translate(12, -12)
            .copyWith(
              id: _uuid.v4(),
              page: targetPage,
              createdAt: DateTime.now().millisecondsSinceEpoch,
              locked: false,
            ),
      );
    }
    annotations = [...annotations, ...pasted];
    selectedIds
      ..clear()
      ..addAll(pasted.map((a) => a.id));
    _setDirty(true);
    notifyListeners();
  }

  void duplicateSelectedAnnotations() {
    if (!hasDocument || selectedIds.isEmpty) return;
    final sources = annotations
        .where((a) => selectedIds.contains(a.id))
        .toList();
    if (sources.isEmpty) return;
    _pushAnnotUndoSnapshot();
    final clones = sources
        .map(
          (src) => src
              .translate(12, -12)
              .copyWith(
                id: _uuid.v4(),
                createdAt: DateTime.now().millisecondsSinceEpoch,
                locked: false,
              ),
        )
        .toList();
    annotations = [...annotations, ...clones];
    selectedIds
      ..clear()
      ..addAll(clones.map((a) => a.id));
    _setDirty(true);
    notifyListeners();
  }

  /// 对当前选中的多个未锁定批注执行对齐或等间距分布
  /// [mode]: left | centerH | right | top | centerV | bottom | distributeH | distributeV
  bool alignSelectedAnnotations(String mode) {
    if (!hasDocument) return false;
    final movable = annotations
        .where((a) => selectedIds.contains(a.id) && !a.locked)
        .toList();
    if (movable.length < 2) return false;
    if ((mode == 'distributeH' || mode == 'distributeV') &&
        movable.length < 3) {
      showToast('等间距分布至少需要选中 3 个未锁定批注');
      return false;
    }

    final updates = <String, PdfAnnotationItem>{};
    final boundsMap = {for (final a in movable) a.id: a.effectiveBounds};

    if (mode == 'left') {
      final targetX = boundsMap.values.map((b) => b.x).reduce(math.min);
      for (final a in movable) {
        final dx = targetX - boundsMap[a.id]!.x;
        if (dx.abs() > 1e-3) updates[a.id] = a.translate(dx, 0);
      }
    } else if (mode == 'centerH') {
      final minX = boundsMap.values.map((b) => b.x).reduce(math.min);
      final maxR = boundsMap.values.map((b) => b.right).reduce(math.max);
      final centerX = (minX + maxR) / 2.0;
      for (final a in movable) {
        final b = boundsMap[a.id]!;
        final dx = centerX - (b.x + b.w / 2.0);
        if (dx.abs() > 1e-3) updates[a.id] = a.translate(dx, 0);
      }
    } else if (mode == 'right') {
      final targetR = boundsMap.values.map((b) => b.right).reduce(math.max);
      for (final a in movable) {
        final dx = targetR - boundsMap[a.id]!.right;
        if (dx.abs() > 1e-3) updates[a.id] = a.translate(dx, 0);
      }
    } else if (mode == 'top') {
      // PDF 用户空间 Y 轴向上：视觉顶部为较大的 y+h (top)
      final targetTop = boundsMap.values.map((b) => b.top).reduce(math.max);
      for (final a in movable) {
        final dy = targetTop - boundsMap[a.id]!.top;
        if (dy.abs() > 1e-3) updates[a.id] = a.translate(0, dy);
      }
    } else if (mode == 'centerV') {
      final minY = boundsMap.values.map((b) => b.y).reduce(math.min);
      final maxTop = boundsMap.values.map((b) => b.top).reduce(math.max);
      final centerY = (minY + maxTop) / 2.0;
      for (final a in movable) {
        final b = boundsMap[a.id]!;
        final dy = centerY - (b.y + b.h / 2.0);
        if (dy.abs() > 1e-3) updates[a.id] = a.translate(0, dy);
      }
    } else if (mode == 'bottom') {
      final targetY = boundsMap.values.map((b) => b.y).reduce(math.min);
      for (final a in movable) {
        final dy = targetY - boundsMap[a.id]!.y;
        if (dy.abs() > 1e-3) updates[a.id] = a.translate(0, dy);
      }
    } else if (mode == 'distributeH') {
      final sorted = [...movable]
        ..sort((a, b) => boundsMap[a.id]!.x.compareTo(boundsMap[b.id]!.x));
      final firstX = boundsMap[sorted.first.id]!.x;
      final lastRight = boundsMap[sorted.last.id]!.right;
      final totalW = sorted.fold<double>(0, (s, a) => s + boundsMap[a.id]!.w);
      final gap = (lastRight - firstX - totalW) / (sorted.length - 1);
      var cursorX = firstX;
      for (final a in sorted) {
        final b = boundsMap[a.id]!;
        final dx = cursorX - b.x;
        if (dx.abs() > 1e-3) updates[a.id] = a.translate(dx, 0);
        cursorX += b.w + gap;
      }
    } else if (mode == 'distributeV') {
      // 从上到下等间距分布（按 visual top 降序）
      final sorted = [...movable]
        ..sort((a, b) => boundsMap[b.id]!.top.compareTo(boundsMap[a.id]!.top));
      final topEdge = boundsMap[sorted.first.id]!.top;
      final bottomEdge = boundsMap[sorted.last.id]!.y;
      final totalH = sorted.fold<double>(0, (s, a) => s + boundsMap[a.id]!.h);
      final gap = (topEdge - bottomEdge - totalH) / (sorted.length - 1);
      var cursorTop = topEdge;
      for (final a in sorted) {
        final b = boundsMap[a.id]!;
        final dy = cursorTop - b.top;
        if (dy.abs() > 1e-3) updates[a.id] = a.translate(0, dy);
        cursorTop -= b.h + gap;
      }
    }

    if (updates.isEmpty) return false;
    _pushAnnotUndoSnapshot();
    annotations = [for (final a in annotations) updates[a.id] ?? a];
    _setDirty(true);
    notifyListeners();
    return true;
  }

  /// 使用橡皮擦按圆半径分段擦除画笔涂鸦与手写签名；调用方可使用 beginAnnotBatch/commitAnnotBatch 合并一次撤销
  bool eraseInkAtPoint(
    int pageIndex,
    PdfPoint point,
    double radiusPt, {
    bool recordHistory = false,
  }) {
    final r = math.max(2.0, radiusPt);
    var changed = false;
    final nextList = <PdfAnnotationItem>[];

    List<List<PdfPoint>> splitPolyline(List<PdfPoint> pts) {
      if (pts.length < 2) return const [];
      final chunks = <List<PdfPoint>>[];
      var current = <PdfPoint>[];
      var prevInside =
          hypot(pts.first.x - point.x, pts.first.y - point.y) <= r;
      if (!prevInside) current.add(pts.first);

      for (var i = 0; i < pts.length - 1; i++) {
        final a = pts[i];
        final b = pts[i + 1];
        final bInside = hypot(b.x - point.x, b.y - point.y) <= r;
        final segHits = _distPtToSegPdf(point, a, b) <= r;

        if (!prevInside && !bInside && !segHits) {
          if (current.isEmpty) current.add(a);
          current.add(b);
        } else {
          changed = true;
          if (!prevInside && current.length >= 2) {
            chunks.add(current);
          }
          current = <PdfPoint>[];
          if (!bInside) {
            current.add(b);
          }
        }
        prevInside = bInside;
      }
      if (current.length >= 2) {
        chunks.add(current);
      }
      return chunks;
    }

    for (final ann in annotations) {
      if (ann.page != pageIndex || ann.locked) {
        nextList.add(ann);
        continue;
      }
      if (ann.kind == AnnotationKind.ink) {
        final b = ann.effectiveBounds;
        if (point.x < b.x - r ||
            point.x > b.right + r ||
            point.y < b.y - r ||
            point.y > b.top + r) {
          nextList.add(ann);
          continue;
        }
        final parts = splitPolyline(ann.points);
        if (!changed && parts.length == 1 && parts.first.length == ann.points.length) {
          nextList.add(ann);
          continue;
        }
        if (parts.isEmpty) {
          selectedIds.remove(ann.id);
          changed = true;
          continue;
        }
        if (parts.length == 1) {
          nextList.add(
            ann.copyWith(
              points: parts.first,
              bbox: PdfRectBox.fromPoints(parts.first),
            ),
          );
        } else {
          selectedIds.remove(ann.id);
          for (var k = 0; k < parts.length; k++) {
            nextList.add(
              ann.copyWith(
                id: k == 0 ? ann.id : _uuid.v4(),
                points: parts[k],
                bbox: PdfRectBox.fromPoints(parts[k]),
              ),
            );
          }
        }
      } else if (ann.kind == AnnotationKind.signature) {
        final b = ann.effectiveBounds;
        if (point.x < b.x - r ||
            point.x > b.right + r ||
            point.y < b.y - r ||
            point.y > b.top + r) {
          nextList.add(ann);
          continue;
        }
        final keptGroups = <List<PdfPoint>>[];
        for (final g in ann.strokeGroups) {
          final before = changed;
          final parts = splitPolyline(g);
          if (before != changed || parts.length != 1 || parts.first.length != g.length) {
            changed = true;
          }
          keptGroups.addAll(parts);
        }
        if (!changed) {
          nextList.add(ann);
          continue;
        }
        if (keptGroups.isEmpty) {
          selectedIds.remove(ann.id);
          continue;
        }
        final allPts = [for (final g in keptGroups) ...g];
        nextList.add(
          ann.copyWith(
            strokeGroups: keptGroups,
            bbox: PdfRectBox.fromPoints(allPts),
          ),
        );
      } else {
        nextList.add(ann);
      }
    }

    if (!changed) return false;
    if (recordHistory) _pushAnnotUndoSnapshot();
    annotations = nextList;
    _setDirty(true);
    notifyListeners();
    return true;
  }

  static double _distPtToSegPdf(PdfPoint p, PdfPoint a, PdfPoint b) {
    final dx = b.x - a.x;
    final dy = b.y - a.y;
    final len2 = dx * dx + dy * dy;
    if (len2 <= 1e-6) return hypot(p.x - a.x, p.y - a.y);
    final t = (((p.x - a.x) * dx + (p.y - a.y) * dy) / len2).clamp(0.0, 1.0);
    return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy));
  }

  // -------------------------------------------------------------------------
  // 统一时间线撤销 / 重做（按操作先后精确恢复注释或页面结构）
  // -------------------------------------------------------------------------
  Future<void> undo() async {
    flushPendingInlineEdits();
    _batchStartSnapshot = null;
    if (_undoStack.isEmpty) return;
    final top = _undoStack.last;
    if (top is _AnnotUndoEntry) {
      _undoStack.removeLast();
      _redoStack.add(
        _AnnotUndoEntry(
          List<PdfAnnotationItem>.unmodifiable(
            List<PdfAnnotationItem>.from(annotations),
          ),
        ),
      );
      annotations = List<PdfAnnotationItem>.from(top.annotations);
      selectedIds.clear();
      editingTextId = null;
      _setDirty(true);
      notifyListeners();
      return;
    }
    if (top is _PageSnapshot) {
      await _undoPageOp();
    }
  }

  Future<void> redo() async {
    flushPendingInlineEdits();
    _batchStartSnapshot = null;
    if (_redoStack.isEmpty) return;
    final top = _redoStack.last;
    if (top is _AnnotUndoEntry) {
      _redoStack.removeLast();
      _undoStack.add(
        _AnnotUndoEntry(
          List<PdfAnnotationItem>.unmodifiable(
            List<PdfAnnotationItem>.from(annotations),
          ),
        ),
      );
      annotations = List<PdfAnnotationItem>.from(top.annotations);
      selectedIds.clear();
      editingTextId = null;
      _setDirty(true);
      notifyListeners();
      return;
    }
    if (top is _PageSnapshot) {
      await _redoPageOp();
    }
  }

  Future<String> _createWorkingTarget() async {
    final dir = await _ensureWorkDir();
    return p.join(
      dir.path,
      'work_${DateTime.now().microsecondsSinceEpoch}_${_workSeq++}.pdf',
    );
  }

  Future<void> _pushPageUndoSnapshot() async {
    if (activeRenderPath == null) return;
    final snapPath = await _createWorkingTarget();
    await File(activeRenderPath!).copy(snapPath);
    _undoStack.add(
      _PageSnapshot(
        tempPdfPath: snapPath,
        pageCount: pageCount,
        pageSizes: List.of(pageSizes),
        pageRotations: List.of(pageRotations),
        viewRotationDeg: viewRotationDeg,
        annotations: List.of(annotations),
        currentPage: currentPage,
        ofdSeals: List.of(ofdSeals),
        ofdOutlines: List.of(_ofdOutlines),
        outlineNodes: List.of(outlineNodes),
        hasCustomOutlines: hasCustomOutlines,
      ),
    );
    _trimUndoStack();
    _clearRedoStack();
  }

  void _discardLastFailedPageUndo() {
    if (_undoStack.isEmpty || _undoStack.last is! _PageSnapshot) return;
    final failed = _undoStack.removeLast() as _PageSnapshot;
    _deleteTempIfUnused(failed.tempPdfPath);
  }

  Future<void> _restoreSnapshot(_PageSnapshot snap) async {
    final inspect = await PdfEngineService.inspectDocument(
      snap.tempPdfPath,
      password: password,
    );
    final keepScale = scale;
    activeRenderPath = snap.tempPdfPath;
    pageCount = inspect.ok ? inspect.pageCount : snap.pageCount;
    pageSizes = inspect.ok ? inspect.pageSizes : snap.pageSizes;
    pageRotations = inspect.ok
        ? inspect.pageRotations
        : List.of(snap.pageRotations);
    viewRotationDeg = 0;
    annotations = List.of(snap.annotations);
    hasCustomOutlines = snap.hasCustomOutlines ||
        (!isOfdSource && snap.ofdOutlines.isNotEmpty);
    outlineNodes = List.of(snap.outlineNodes);
    if (isOfdSource) {
      ofdSeals = List.of(snap.ofdSeals);
      _ofdOutlines = List.of(snap.ofdOutlines);
    }
    currentPage = snap.currentPage.clamp(1, math.max(1, pageCount));
    selectedThumbPages.clear();
    selectedIds.clear();
    editingTextId = null;
    _batchStartSnapshot = null;
    viewerRevision++;
    _setDirty(true);
    _scheduleViewerRestore(page: currentPage, zoom: keepScale);
    notifyListeners();
  }

  Future<void> _undoPageOp() async {
    if (_undoStack.isEmpty ||
        _undoStack.last is! _PageSnapshot ||
        activeRenderPath == null) {
      return;
    }
    await runBusy('正在撤销页面操作…', () async {
      final redoSnapPath = await _createWorkingTarget();
      await File(activeRenderPath!).copy(redoSnapPath);
      _redoStack.add(
        _PageSnapshot(
          tempPdfPath: redoSnapPath,
          pageCount: pageCount,
          pageSizes: List.of(pageSizes),
          pageRotations: List.of(pageRotations),
          viewRotationDeg: viewRotationDeg,
          annotations: List.of(annotations),
          currentPage: currentPage,
          ofdSeals: List.of(ofdSeals),
          ofdOutlines: List.of(_ofdOutlines),
          outlineNodes: List.of(outlineNodes),
          hasCustomOutlines: hasCustomOutlines,
        ),
      );
      final prev = _undoStack.removeLast() as _PageSnapshot;
      await _restoreSnapshot(prev);
      showToast('已撤销页面操作');
    });
  }

  Future<void> _redoPageOp() async {
    if (_redoStack.isEmpty ||
        _redoStack.last is! _PageSnapshot ||
        activeRenderPath == null) {
      return;
    }
    await runBusy('正在重做页面操作…', () async {
      final undoSnapPath = await _createWorkingTarget();
      await File(activeRenderPath!).copy(undoSnapPath);
      _undoStack.add(
        _PageSnapshot(
          tempPdfPath: undoSnapPath,
          pageCount: pageCount,
          pageSizes: List.of(pageSizes),
          pageRotations: List.of(pageRotations),
          viewRotationDeg: viewRotationDeg,
          annotations: List.of(annotations),
          currentPage: currentPage,
          ofdSeals: List.of(ofdSeals),
          ofdOutlines: List.of(_ofdOutlines),
          outlineNodes: List.of(outlineNodes),
          hasCustomOutlines: hasCustomOutlines,
        ),
      );
      _trimUndoStack();
      final next = _redoStack.removeLast() as _PageSnapshot;
      await _restoreSnapshot(next);
      showToast('已重做页面操作');
    });
  }

  // -------------------------------------------------------------------------
  // 页面操作（删除、旋转、插入空白页、移动排序、页码、水印、合并、提取、拆分、统一方向）
  // -------------------------------------------------------------------------
  Future<void> deletePages(List<int> pagesZeroBased) async {
    if (!hasDocument || encrypted) {
      if (encrypted) showToast('加密文档不支持页面结构操作', isError: true);
      return;
    }
    flushPendingInlineEdits();
    final valid =
        pagesZeroBased.where((i) => i >= 0 && i < pageCount).toSet().toList()
          ..sort();
    if (valid.isEmpty) return;
    if (valid.length >= pageCount) {
      showToast('不能删除全部页面', isError: true);
      return;
    }

    await runBusy('正在删除页面…', () async {
      await _pushPageUndoSnapshot();
      final nextPath = await _createWorkingTarget();
      final res = await PdfEngineService.deletePages(
        sourcePath: activeRenderPath!,
        targetPath: nextPath,
        pagesZeroBased: valid,
        password: password,
      );
      if (!res.ok) {
        _discardLastFailedPageUndo();
        showToast(res.error ?? '删除页面失败', isError: true);
        return;
      }

      // 构建 pageMap 迁移批注页码
      final removedSet = valid.toSet();
      final pageMap = <int, int>{};
      var nextIdx = 0;
      for (var i = 0; i < pageCount; i++) {
        if (!removedSet.contains(i)) {
          pageMap[i] = nextIdx++;
        }
      }
      annotations = [
        for (final a in annotations)
          if (pageMap.containsKey(a.page)) a.copyWith(page: pageMap[a.page]!),
      ];

      final keepScale = scale;
      final inspect = await PdfEngineService.inspectDocument(
        nextPath,
        password: password,
      );
      activeRenderPath = nextPath;
      pageCount = inspect.ok ? inspect.pageCount : res.pageCount;
      pageSizes = inspect.ok ? inspect.pageSizes : pageSizes;
      if (inspect.ok) pageRotations = inspect.pageRotations;
      _remapPageMetadata((oldIdx) => pageMap[oldIdx]);
      viewRotationDeg = 0;
      currentPage = currentPage.clamp(1, pageCount);
      selectedThumbPages.clear();
      selectedIds.clear();
      editingTextId = null;
      viewerRevision++;
      _setDirty(true);
      _scheduleViewerRestore(page: currentPage, zoom: keepScale);
      notifyListeners();
      showToast('已删除 ${valid.length} 页（可按 Ctrl+Z 撤销）');
    });
  }

  Future<void> rotatePages(Map<int, int> deltasByPage) async {
    if (!hasDocument || encrypted) {
      if (encrypted) showToast('加密文档不支持旋转页面保存', isError: true);
      return;
    }
    flushPendingInlineEdits();
    final activeDeltas = <int, int>{};
    for (final e in deltasByPage.entries) {
      if (e.key >= 0 && e.key < pageCount && (e.value % 360) != 0) {
        activeDeltas[e.key] = e.value;
      }
    }
    if (activeDeltas.isEmpty) return;

    await runBusy('正在旋转页面…', () async {
      await _pushPageUndoSnapshot();
      final nextPath = await _createWorkingTarget();
      final res = await PdfEngineService.rotatePages(
        sourcePath: activeRenderPath!,
        targetPath: nextPath,
        deltasByPage: activeDeltas,
        password: password,
      );
      if (!res.ok) {
        _discardLastFailedPageUndo();
        showToast(res.error ?? '旋转页面失败', isError: true);
        return;
      }
      final inspect = await PdfEngineService.inspectDocument(
        nextPath,
        password: password,
      );
      final keepPage = currentPage;
      final keepScale = scale;
      activeRenderPath = nextPath;
      if (inspect.ok) {
        pageSizes = inspect.pageSizes;
        pageRotations = inspect.pageRotations;
        pageCount = inspect.pageCount;
      }
      viewRotationDeg = 0;
      viewerRevision++;
      _setDirty(true);
      _scheduleViewerRestore(page: keepPage, zoom: keepScale);
      notifyListeners();
      showToast('已旋转 ${activeDeltas.length} 页（可按 Ctrl+Z 撤销）');
    });
  }

  Future<void> insertBlankPageAfter(int afterIndexZeroBased) async {
    if (!hasDocument || encrypted) {
      if (encrypted) showToast('加密文档不支持插入空白页', isError: true);
      return;
    }
    flushPendingInlineEdits();
    await runBusy('正在插入空白页…', () async {
      await _pushPageUndoSnapshot();
      final nextPath = await _createWorkingTarget();
      final res = await PdfEngineService.insertBlankPage(
        sourcePath: activeRenderPath!,
        targetPath: nextPath,
        afterIndex: afterIndexZeroBased,
        password: password,
      );
      if (!res.ok) {
        _discardLastFailedPageUndo();
        showToast(res.error ?? '插入空白页失败', isError: true);
        return;
      }
      final insertAt = (afterIndexZeroBased + 1).clamp(0, pageCount);
      annotations = [
        for (final a in annotations)
          a.page >= insertAt ? a.copyWith(page: a.page + 1) : a,
      ];
      final keepScale = scale;
      final inspect = await PdfEngineService.inspectDocument(
        nextPath,
        password: password,
      );
      activeRenderPath = nextPath;
      pageCount = inspect.ok ? inspect.pageCount : res.pageCount;
      pageSizes = inspect.ok ? inspect.pageSizes : pageSizes;
      if (inspect.ok) pageRotations = inspect.pageRotations;
      _remapPageMetadata((oldIdx) => oldIdx >= insertAt ? oldIdx + 1 : oldIdx);
      viewRotationDeg = 0;
      currentPage = insertAt + 1;
      selectedThumbPages.clear();
      selectedIds.clear();
      editingTextId = null;
      viewerRevision++;
      _setDirty(true);
      _scheduleViewerRestore(page: currentPage, zoom: keepScale);
      notifyListeners();
      showToast('已在第 ${insertAt + 1} 页插入空白页（可按 Ctrl+Z 撤销）');
    });
  }

  Future<void> movePage(int fromIndex, int toIndex) async {
    if (!hasDocument || encrypted) return;
    if (fromIndex == toIndex ||
        fromIndex < 0 ||
        fromIndex >= pageCount ||
        toIndex < 0 ||
        toIndex >= pageCount) {
      return;
    }
    flushPendingInlineEdits();
    await runBusy('正在移动页面…', () async {
      await _pushPageUndoSnapshot();
      final nextPath = await _createWorkingTarget();
      final res = await PdfEngineService.movePage(
        sourcePath: activeRenderPath!,
        targetPath: nextPath,
        fromIndex: fromIndex,
        toIndex: toIndex,
        password: password,
      );
      if (!res.ok) {
        _discardLastFailedPageUndo();
        showToast(res.error ?? '移动页面失败', isError: true);
        return;
      }

      // 构建移动后映射
      final order = List<int>.generate(pageCount, (i) => i);
      final moved = order.removeAt(fromIndex);
      order.insert(toIndex, moved);
      final oldToNew = <int, int>{};
      for (var newIdx = 0; newIdx < order.length; newIdx++) {
        oldToNew[order[newIdx]] = newIdx;
      }
      annotations = [
        for (final a in annotations)
          a.copyWith(page: oldToNew[a.page] ?? a.page),
      ];

      final keepScale = scale;
      final inspect = await PdfEngineService.inspectDocument(
        nextPath,
        password: password,
      );
      activeRenderPath = nextPath;
      if (inspect.ok) {
        pageSizes = inspect.pageSizes;
        pageRotations = inspect.pageRotations;
        pageCount = inspect.pageCount;
      }
      _remapPageMetadata((oldIdx) => oldToNew[oldIdx] ?? oldIdx);
      viewRotationDeg = 0;
      currentPage = toIndex + 1;
      selectedThumbPages.clear();
      selectedIds.clear();
      editingTextId = null;
      viewerRevision++;
      _setDirty(true);
      _scheduleViewerRestore(page: currentPage, zoom: keepScale);
      notifyListeners();
      showToast('已将第 ${fromIndex + 1} 页移至第 ${toIndex + 1} 页（可按 Ctrl+Z 撤销）');
    });
  }

  Future<bool> cropPages(
    List<({int pageIndex, double left, double bottom, double right, double top})>
        crops,
  ) async {
    if (!hasDocument || encrypted || crops.isEmpty) return false;
    flushPendingInlineEdits();
    final ok = await runBusy('正在裁剪页面…', () async {
      await _pushPageUndoSnapshot();
      final nextPath = await _createWorkingTarget();
      final res = await PdfEngineService.cropPages(
        sourcePath: activeRenderPath!,
        targetPath: nextPath,
        crops: crops,
        password: password,
      );
      if (!res.ok) {
        _discardLastFailedPageUndo();
        showToast(res.error ?? '裁剪页面失败', isError: true);
        return false;
      }
      final keepPage = currentPage;
      final keepScale = scale;
      final inspect = await PdfEngineService.inspectDocument(
        nextPath,
        password: password,
      );
      activeRenderPath = nextPath;
      if (inspect.ok) {
        pageSizes = inspect.pageSizes;
        pageRotations = inspect.pageRotations;
        pageCount = inspect.pageCount;
      }
      viewRotationDeg = 0;
      viewerRevision++;
      _setDirty(true);
      _scheduleViewerRestore(page: keepPage, zoom: keepScale);
      notifyListeners();
      showToast('已裁剪 ${crops.length} 个页面（可按 Ctrl+Z 撤销）');
      return true;
    });
    return ok ?? false;
  }

  Future<void> duplicatePages(List<int> pagesZeroBased) async {
    if (!hasDocument || encrypted || pagesZeroBased.isEmpty) return;
    flushPendingInlineEdits();
    final targetSet = pagesZeroBased.where((i) => i >= 0 && i < pageCount).toSet();
    if (targetSet.isEmpty) return;

    await runBusy('正在复制页面…', () async {
      await _pushPageUndoSnapshot();
      final nextPath = await _createWorkingTarget();
      final order = <int>[];
      final oldToNewOccurrences = <int, List<int>>{};
      for (var oldIdx = 0; oldIdx < pageCount; oldIdx++) {
        (oldToNewOccurrences[oldIdx] ??= []).add(order.length);
        order.add(oldIdx);
        if (targetSet.contains(oldIdx)) {
          (oldToNewOccurrences[oldIdx] ??= []).add(order.length);
          order.add(oldIdx);
        }
      }
      final res = await PdfEngineService.rebuildPagesInOrder(
        sourcePath: activeRenderPath!,
        targetPath: nextPath,
        pageOrderZeroBased: order,
        password: password,
      );
      if (!res.ok) {
        _discardLastFailedPageUndo();
        showToast(res.error ?? '复制页面失败', isError: true);
        return;
      }

      final nextAnnots = <PdfAnnotationItem>[];
      for (final a in annotations) {
        final occ = oldToNewOccurrences[a.page];
        if (occ == null || occ.isEmpty) continue;
        nextAnnots.add(a.copyWith(page: occ.first));
        for (var k = 1; k < occ.length; k++) {
          nextAnnots.add(a.copyWith(id: _uuid.v4(), page: occ[k]));
        }
      }
      annotations = nextAnnots;

      final keepScale = scale;
      final inspect = await PdfEngineService.inspectDocument(
        nextPath,
        password: password,
      );
      activeRenderPath = nextPath;
      if (inspect.ok) {
        pageSizes = inspect.pageSizes;
        pageRotations = inspect.pageRotations;
        pageCount = inspect.pageCount;
      }
      _remapPageMetadata(
        (oldIdx) => oldToNewOccurrences[oldIdx]?.firstOrNull ?? oldIdx,
      );
      viewRotationDeg = 0;
      selectedThumbPages.clear();
      selectedIds.clear();
      editingTextId = null;
      viewerRevision++;
      _setDirty(true);
      _scheduleViewerRestore(page: currentPage, zoom: keepScale);
      notifyListeners();
      showToast('已复制 ${targetSet.length} 页（可按 Ctrl+Z 撤销）');
    });
  }

  Future<void> reverseAllPages() async {
    if (!hasDocument || encrypted || pageCount < 2) return;
    flushPendingInlineEdits();
    await runBusy('正在倒序全部页面…', () async {
      await _pushPageUndoSnapshot();
      final nextPath = await _createWorkingTarget();
      final n = pageCount;
      final order = List<int>.generate(n, (i) => n - 1 - i);
      final res = await PdfEngineService.rebuildPagesInOrder(
        sourcePath: activeRenderPath!,
        targetPath: nextPath,
        pageOrderZeroBased: order,
        password: password,
      );
      if (!res.ok) {
        _discardLastFailedPageUndo();
        showToast(res.error ?? '页面倒序失败', isError: true);
        return;
      }
      annotations = [
        for (final a in annotations) a.copyWith(page: (n - 1 - a.page).clamp(0, n - 1)),
      ];
      final keepScale = scale;
      final inspect = await PdfEngineService.inspectDocument(
        nextPath,
        password: password,
      );
      activeRenderPath = nextPath;
      if (inspect.ok) {
        pageSizes = inspect.pageSizes;
        pageRotations = inspect.pageRotations;
        pageCount = inspect.pageCount;
      }
      _remapPageMetadata((oldIdx) => n - 1 - oldIdx);
      viewRotationDeg = 0;
      currentPage = 1;
      selectedThumbPages.clear();
      selectedIds.clear();
      editingTextId = null;
      viewerRevision++;
      _setDirty(true);
      _scheduleViewerRestore(page: 1, zoom: keepScale);
      notifyListeners();
      showToast('已将全部 $n 页倒序排列（可按 Ctrl+Z 撤销）');
    });
  }

  Future<bool> applyPageNumbers({
    required List<int> pagesZeroBased,
    required PageNumberFormat format,
    required int startNumber,
    required PageNumberPosition position,
    required double fontSize,
    required double marginPt,
  }) async {
    if (!hasDocument || encrypted) return false;
    flushPendingInlineEdits();
    final ok = await runBusy('正在添加页码…', () async {
      await _pushPageUndoSnapshot();
      final nextPath = await _createWorkingTarget();
      final res = await PdfEngineService.applyPageNumbers(
        sourcePath: activeRenderPath!,
        targetPath: nextPath,
        pagesZeroBased: pagesZeroBased,
        format: format,
        startNumber: startNumber,
        position: position,
        fontSize: fontSize,
        marginPt: marginPt,
        password: password,
      );
      if (!res.ok) {
        _discardLastFailedPageUndo();
        showToast(res.error ?? '添加页码失败', isError: true);
        return false;
      }
      final keepPage = currentPage;
      final keepScale = scale;
      activeRenderPath = nextPath;
      viewRotationDeg = 0;
      viewerRevision++;
      _setDirty(true);
      _scheduleViewerRestore(page: keepPage, zoom: keepScale);
      notifyListeners();
      showToast('已添加页码（可按 Ctrl+Z 撤销）');
      return true;
    });
    return ok ?? false;
  }

  void addWatermarkPreset(SavedWatermarkPreset preset) {
    final next = [
      for (final w in appSettings.watermarkPresets)
        if (w.id != preset.id) w,
      preset,
    ];
    updateSettings((s) => s.copyWith(watermarkPresets: next));
  }

  void removeWatermarkPreset(String id) {
    final next =
        appSettings.watermarkPresets.where((w) => w.id != id).toList();
    updateSettings((s) => s.copyWith(watermarkPresets: next));
  }

  Future<bool> applyWatermark({
    required List<int> pagesZeroBased,
    required String text,
    required double fontSize,
    required double opacity,
    required double rotationDeg,
    required bool tile,
    required String colorHex,
    Uint8List? imageBytes,
    double imageScale = 0.25,
    double? spacingX,
    double? spacingY,
  }) async {
    if (!hasDocument || encrypted) return false;
    flushPendingInlineEdits();
    final ok = await runBusy('正在添加水印…', () async {
      await _pushPageUndoSnapshot();
      final nextPath = await _createWorkingTarget();
      final res = await PdfEngineService.applyWatermark(
        sourcePath: activeRenderPath!,
        targetPath: nextPath,
        pagesZeroBased: pagesZeroBased,
        text: text,
        fontSize: fontSize,
        opacity: opacity,
        rotationDeg: rotationDeg,
        tile: tile,
        colorHex: colorHex,
        imageBytes: imageBytes,
        imageScale: imageScale,
        spacingX: spacingX,
        spacingY: spacingY,
        password: password,
      );
      if (!res.ok) {
        _discardLastFailedPageUndo();
        showToast(res.error ?? '添加水印失败', isError: true);
        return false;
      }
      final keepPage = currentPage;
      final keepScale = scale;
      activeRenderPath = nextPath;
      viewRotationDeg = 0;
      viewerRevision++;
      _setDirty(true);
      _scheduleViewerRestore(page: keepPage, zoom: keepScale);
      notifyListeners();
      showToast('已添加水印（可按 Ctrl+Z 撤销）');
      return true;
    });
    return ok ?? false;
  }

  Future<bool> mergeDocuments({
    required List<
      ({String path, List<int>? pages, String? password, bool isCurrent})
    >
    entries,
    required String targetPath,
    required bool openFolderAfter,
    List<String> tempInputPaths = const [],
  }) async {
    if (entries.length < 2 || !_canWriteTarget(targetPath)) return false;
    flushPendingInlineEdits();
    final ok = await runBusy('正在合并 PDF…', () async {
      final specs = <({String path, List<int>? pages, String? password})>[];
      String? preparedCurrent;
      try {
        for (final e in entries) {
          if (e.isCurrent && hasDocument) {
            if (annotations.isNotEmpty && preparedCurrent == null) {
              preparedCurrent = await _createWorkingTarget();
              final saveRes = await PdfEngineService.saveWithAnnotations(
                sourcePath: activeRenderPath!,
                targetPath: preparedCurrent,
                annotations: annotations,
                password: password,
                resolvedImages: imageBytesCache,
              );
              if (!saveRes.ok) {
                showToast(saveRes.error ?? '合并前写入批注失败', isError: true);
                return false;
              }
            }
            specs.add((
              path: preparedCurrent ?? activeRenderPath!,
              pages: e.pages,
              password: password,
            ));
          } else {
            specs.add((path: e.path, pages: e.pages, password: e.password));
          }
        }
        final res = await PdfEngineService.mergePdfs(
          specs: specs,
          targetPath: targetPath,
        );
        if (!res.ok) {
          addProblem('合并', res.error ?? '合并失败');
          showToast(res.error ?? '合并失败', isError: true);
          return false;
        }
        if (!await _commitOutput(p.dirname(targetPath), directory: true)) {
          return false;
        }
        await PdfEngineService.logSaved('merge', targetPath);
        if (openFolderAfter && !Platform.isAndroid) {
          await NativeBridge.openFolder(targetPath, select: true);
        }
        return true;
      } finally {
        if (preparedCurrent != null) {
          await File(preparedCurrent)
              .delete()
              .catchError((_) => File(preparedCurrent!));
        }
        for (final tmpPath in tempInputPaths) {
          final f = File(tmpPath);
          if (f.existsSync()) {
            await f.delete().catchError((_) => f);
          }
        }
      }
    });
    if (ok == true) {
      await openDocument(targetPath);
      showToast('合并完成：${p.basename(targetPath)}');
    }
    return ok ?? false;
  }

  Future<PdfCompressResult?> compressCurrentPdf({
    required String targetPath,
    required int maxDpi,
    required int jpegQuality,
    bool openAfter = false,
  }) async {
    if (!hasDocument || encrypted || activeRenderPath == null) {
      if (encrypted) showToast('加密文档请先“解密另存为无密副本”后再压缩', isError: true);
      return null;
    }
    if (!_canWriteTarget(targetPath)) return null;
    flushPendingInlineEdits();
    final res = await runBusy('正在压缩优化 PDF…', () async {
      String compressInput = activeRenderPath!;
      String? preparedTmp;
      try {
        if (annotations.isNotEmpty || _needsOutlineWrite) {
          preparedTmp = await _createWorkingTarget();
          final saveRes = await writeCurrentPdf(preparedTmp);
          if (!saveRes.ok) {
            final error = saveRes.error ?? '压缩前写入批注或书签失败';
            showToast(error, isError: true);
            return PdfCompressResult(ok: false, error: error);
          }
          compressInput = preparedTmp;
        }
        final cmp = await PdfEngineService.compressPdf(
          sourcePath: compressInput,
          targetPath: targetPath,
          maxDpi: maxDpi,
          jpegQuality: jpegQuality,
          password: password,
        );
        if (!cmp.ok) {
          showToast(cmp.error ?? 'PDF 压缩失败', isError: true);
          addProblem('压缩优化', cmp.error ?? 'PDF 压缩失败');
        } else {
          if (!await _commitOutput(targetPath)) {
            return const PdfCompressResult(ok: false, error: '压缩文件写入失败');
          }
          await PdfEngineService.logSaved('压缩优化', targetPath);
        }
        return cmp;
      } finally {
        final pTmp = preparedTmp;
        if (pTmp != null) {
          final tmpFile = File(pTmp);
          if (tmpFile.existsSync()) {
            await tmpFile.delete().catchError((_) => tmpFile);
          }
        }
      }
    });
    if (res != null && res.ok && openAfter) {
      await openDocument(targetPath);
    }
    return res;
  }

  Future<bool> decryptSaveAs({
    required String targetPath,
    String? overridePassword,
    bool openAfter = true,
  }) async {
    if (!hasDocument || activeRenderPath == null) return false;
    if (!_canWriteTarget(targetPath)) return false;
    flushPendingInlineEdits();
    final usedPassword =
        (overridePassword != null && overridePassword.isNotEmpty)
            ? overridePassword
            : password;
    final ok = await runBusy('正在解密并生成无密副本…', () async {
      final res = await PdfEngineService.decryptToPlainPdf(
        sourcePath: activeRenderPath!,
        targetPath: targetPath,
        password: usedPassword,
        annotations: annotations,
        resolvedImages: imageBytesCache,
      );
      if (!res.ok) {
        showToast(res.error ?? '解密保存失败', isError: true);
        addProblem('解密副本', res.error ?? '解密保存失败');
        return false;
      }
      if (!await _commitOutput(targetPath)) return false;
      await PdfEngineService.logSaved('解密另存为', targetPath);
      showToast('已生成无密 PDF 副本：${p.basename(targetPath)}');
      return true;
    });
    if (ok == true && openAfter) {
      await openDocument(targetPath);
    }
    return ok ?? false;
  }

  Future<PdfRedactResult?> applyPendingRedactions({List<String>? onlyIds}) async {
    if (!hasDocument || encrypted || activeRenderPath == null) {
      if (encrypted) {
        showToast('加密文档不支持直接涂黑改写，请先“解密另存为无密副本”', isError: true);
      }
      return null;
    }
    flushPendingInlineEdits();
    final idSet = onlyIds?.toSet();
    final targets = annotations
        .where(
          (a) =>
              a.kind == AnnotationKind.redact &&
              (idSet == null || idSet.contains(a.id)),
        )
        .toList();
    if (targets.isEmpty) {
      showToast('当前文档没有待应用的涂黑标记');
      return null;
    }
    return await runBusy('正在应用密文永久涂黑…', () async {
      await _pushPageUndoSnapshot();
      final nextPath = await _createWorkingTarget();
      final res = await PdfEngineService.applyRedactions(
        sourcePath: activeRenderPath!,
        targetPath: nextPath,
        redactions: targets,
        password: password,
      );
      if (!res.ok) {
        _discardLastFailedPageUndo();
        showToast(res.error ?? '应用涂黑失败', isError: true);
        addProblem('密文涂黑', res.error ?? '应用涂黑失败');
        return res;
      }
      final removedIds = targets.map((e) => e.id).toSet();
      annotations = annotations
          .where((a) => !removedIds.contains(a.id))
          .toList();
      final keepPage = currentPage;
      final keepScale = scale;
      activeRenderPath = nextPath;
      selectedIds.removeAll(removedIds);
      viewRotationDeg = 0;
      viewerRevision++;
      _setDirty(true);
      _scheduleViewerRestore(page: keepPage, zoom: keepScale);
      notifyListeners();
      final fallbackNote = res.rasterFallbackPages > 0
          ? '（其中 ${res.rasterFallbackPages} 页采用高DPI安全烧录防残留）'
          : '';
      showToast('已涂黑 ${res.redactedPages} 页$fallbackNote，保存后将永久生效');
      return res;
    });
  }

  Future<bool> extractOrExportPdf({
    required String targetPath,
    required List<int> pagesZeroBased,
    required bool includeAnnotations,
  }) async {
    if (!hasDocument || !_canWriteTarget(targetPath)) return false;
    flushPendingInlineEdits();
    final ok = await runBusy('正在导出 PDF…', () async {
      final res = await PdfEngineService.exportPdfPages(
        sourcePath: activeRenderPath!,
        targetPath: targetPath,
        pagesZeroBased: pagesZeroBased,
        includeAnnotations: includeAnnotations,
        annotations: annotations,
        password: password,
        resolvedImages: imageBytesCache,
      );
      if (!res.ok) {
        showToast(res.error ?? '导出失败', isError: true);
        addProblem('导出 PDF', res.error ?? '导出失败');
        return false;
      }
      if (!await _commitOutput(targetPath)) return false;
      showToast('已导出：${p.basename(targetPath)}');
      return true;
    });
    return ok ?? false;
  }

  Future<void> exportCurrentPagePng(String targetPath) async {
    if (!hasDocument || !_canWriteTarget(targetPath)) return;
    flushPendingInlineEdits();
    await runBusy('正在导出当前页图片…', () async {
      final pi = (currentPage - 1).clamp(0, pageCount - 1);
      final sz = pageSizes[pi];
      final pageRot = pi < pageRotations.length ? pageRotations[pi] : 0;
      final pageAnnots = annotations.where((a) => a.page == pi).toList();
      final res = await ExportAndPrintService.renderPagePng(
        filePath: activeRenderPath!,
        pageIndex: pi,
        scale: 2.0,
        viewRotationDeg: viewRotationDeg,
        pageRotationDeg: pageRot,
        pageDisplayWidthPt: sz.w,
        pageDisplayHeightPt: sz.h,
        includeAnnotations: true,
        pageAnnotations: pageAnnots,
        loadedImages: loadedImages,
        password: password,
      );
      if (res == null) {
        showToast('渲染页面失败', isError: true);
        return;
      }
      await AppDataService.atomicWriteBytes(targetPath, res.pngBytes);
      if (!await _commitOutput(targetPath)) return;
      showToast('已导出图片：${p.basename(targetPath)}');
    });
  }

  Future<void> exportImages({
    required List<int> pagesZeroBased,
    required bool longMode,
    required bool vertical,
    required bool includeAnnotations,
    required String targetPathOrDir,
    double dpi = 144.0,
    bool asJpeg = false,
    int jpegQuality = 90,
  }) async {
    if (!hasDocument || (longMode && !_canWriteTarget(targetPathOrDir))) return;
    flushPendingInlineEdits();
    final fmtLabel = asJpeg ? 'JPG' : 'PNG';
    await runBusy(
      longMode ? '正在拼接长图…' : '正在导出 ${pagesZeroBased.length} 张 $fmtLabel…',
      () async {
        final ExportImagesResult res;
        if (longMode) {
          res = await ExportAndPrintService.exportLongPng(
            filePath: activeRenderPath!,
            targetPath: targetPathOrDir,
            pagesZeroBased: pagesZeroBased,
            pageSizes: pageSizes,
            pageRotations: pageRotations,
            viewRotationDeg: viewRotationDeg,
            vertical: vertical,
            includeAnnotations: includeAnnotations,
            allAnnotations: annotations,
            loadedImages: loadedImages,
            dpi: dpi,
            password: password,
          );
          if (res.ok) {
            if (!await _commitOutput(targetPathOrDir)) return;
            if (res.downscalePercent != null) {
              showToast('页数较多，长图已自动降到 ${res.downscalePercent}% 分辨率并导出');
            } else {
              showToast('已导出长图：${p.basename(targetPathOrDir)}');
            }
          }
        } else {
          res = await ExportAndPrintService.exportEachImages(
            filePath: activeRenderPath!,
            targetDir: targetPathOrDir,
            stem: fileStem,
            pagesZeroBased: pagesZeroBased,
            pageSizes: pageSizes,
            pageRotations: pageRotations,
            viewRotationDeg: viewRotationDeg,
            includeAnnotations: includeAnnotations,
            allAnnotations: annotations,
            loadedImages: loadedImages,
            dpi: dpi,
            asJpeg: asJpeg,
            jpegQuality: jpegQuality,
            password: password,
          );
          if (res.ok) {
            if (!await _commitOutput(targetPathOrDir, directory: true)) return;
            showToast(
              Platform.isAndroid
                  ? '已导出 ${res.savedPaths.length} 张 $fmtLabel'
                  : '已导出 ${res.savedPaths.length} 张 $fmtLabel 到 $targetPathOrDir',
            );
          }
        }
        if (!res.ok) {
          showToast(res.error ?? '导出图片失败', isError: true);
          addProblem('导出图片', res.error ?? '导出图片失败');
        }
      },
    );
  }

  Future<bool> exportTextToFile({
    required List<int> pagesZeroBased,
    required String targetPath,
  }) async {
    if (!hasDocument || activeRenderPath == null) return false;
    if (!_canWriteTarget(targetPath)) return false;
    final ok = await runBusy('正在提取页面纯文本…', () async {
      final txt = await PdfEngineService.extractTextForPages(
        sourcePath: activeRenderPath!,
        pagesZeroBased: pagesZeroBased,
        password: password,
      );
      if (txt == null) {
        showToast('提取文本失败', isError: true);
        return false;
      }
      await AppDataService.atomicWriteString(targetPath, txt);
      if (!await _commitOutput(targetPath)) return false;
      showToast('已导出文本到 ${p.basename(targetPath)}');
      return true;
    });
    return ok ?? false;
  }

  Future<void> printPages({
    required List<int> pagesZeroBased,
    required PrintQuality quality,
    required bool includeAnnotations,
    void Function(int done, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (!hasDocument) return;
    Future<void> execute() async {
      final res = await ExportAndPrintService.printPages(
        filePath: activeRenderPath!,
        jobName: displayFileName.isEmpty ? 'PDF 打印' : displayFileName,
        pagesZeroBased: pagesZeroBased,
        pageSizes: pageSizes,
        pageRotations: pageRotations,
        viewRotationDeg: viewRotationDeg,
        quality: quality,
        includeAnnotations: includeAnnotations,
        allAnnotations: annotations,
        loadedImages: loadedImages,
        resolvedImages: imageBytesCache,
        password: password,
        onProgress: onProgress,
        isCancelled: isCancelled,
      );
      if (res.ok) {
        showToast('打印任务已提交');
      } else if (res.canceled) {
        showToast('已取消打印');
      } else {
        final err = res.error ?? '打印失败';
        showToast(err, isError: true);
        addProblem('打印', err);
      }
    }

    if (onProgress != null || isCancelled != null) {
      await execute();
    } else {
      await runBusy('正在流式发送打印页面…', execute);
    }
  }

  Future<OrientationPlanResult?> analyzeOrientation({
    void Function(int current, int total)? onProgress,
  }) async {
    if (!hasDocument) return null;
    return OrientationService.analyzeDocument(
      filePath: activeRenderPath!,
      pageSizes: pageSizes,
      password: password,
      onProgress: onProgress,
    );
  }

  Future<bool> convertImagesToPdf({
    required List<String> imagePaths,
    required String targetPath,
    required bool useA4,
    bool allowReplaceDirty = false,
    void Function(int done, int total, String name)? onProgress,
  }) async {
    if (!_canWriteTarget(targetPath)) return false;
    final res = await ImageToPdfService.convert(
      imagePaths: imagePaths,
      targetPath: targetPath,
      useA4: useA4,
      onProgress: onProgress,
    );
    if (!res.ok) {
      showToast(res.error ?? '转换失败', isError: true);
      return false;
    }
    if (!await _commitOutput(targetPath)) return false;
    if (res.failedFiles.isNotEmpty) {
      addProblem('图片转 PDF', '以下图片已跳过：${res.failedFiles.join("、")}');
    }
    if (!dirty || allowReplaceDirty) {
      await openDocument(targetPath);
      showToast('已生成并打开 PDF（${res.pageCount} 页）');
    } else {
      showToast('已生成 PDF 到：$targetPath（当前文档有未保存改动，未覆盖）');
    }
    return true;
  }

  // -------------------------------------------------------------------------
  // 视图控制、缩放、翻页、大纲、历史
  // -------------------------------------------------------------------------
  void setViewMode(ReadingViewMode mode) {
    if (viewMode == mode) return;
    _userModifiedPrefs.add('viewMode');
    viewMode = mode;
    appSettings = appSettings.copyWith(viewMode: mode.name);
    _scheduleSaveSettings();
    notifyListeners();
  }

  Future<void> onViewerDocumentChanged(PdfDocument? doc) async {
    final session = _activeSession;
    final revision = viewerRevision;
    bool isCurrent() => !_disposed &&
        session == _activeSession &&
        revision == viewerRevision &&
        identical(doc, activePdfDoc);
    activePdfDoc = doc;
    if (doc == null) {
      notifyListeners();
      return;
    }
    if (hasCustomOutlines) {
      // Keep user-edited outline tree for active session
    } else if (isOfdSource && _ofdOutlines.isNotEmpty) {
      outlineNodes = _convertOfdOutlines(_ofdOutlines, pageCount);
    } else {
      List<PdfOutlineNode> loaded;
      try {
        loaded = await doc.loadOutline();
      } catch (_) {
        loaded = [];
      }
      if (!isCurrent()) return;
      if (!hasCustomOutlines) outlineNodes = loaded;
    }
    // 若切回已设置临时视图旋转的标签页，自动重新应用其预览旋转角度
    if (viewRotationDeg != 0) {
      final steps = ((viewRotationDeg ~/ 90) % 4 + 4) % 4;
      if (steps != 0) {
        final fp = pdfium.getPdfium();
        await doc.useNativeDocumentHandle((addr) {
          final nativeDoc = pdfium.FPDF_DOCUMENT.fromAddress(addr);
          final count = fp.FPDF_GetPageCount(nativeDoc);
          for (var i = 0; i < count; i++) {
            final page = fp.FPDF_LoadPage(nativeDoc, i);
            if (page == nullptr) continue;
            try {
              final rawRot = fp.FPDFPage_GetRotation(page);
              final cur = rawRot < 0 ? 0 : rawRot % 4;
              fp.FPDFPage_SetRotation(page, (cur + steps) % 4);
            } finally {
              fp.FPDF_ClosePage(page);
            }
          }
        });
        if (!isCurrent()) return;
        await doc.reloadPages();
        if (!isCurrent()) return;
      }
    }
    notifyListeners();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (isCurrent()) _tryApplyPendingRestore();
    });
  }

  Future<void> rotateView(int deltaDeg) async {
    viewRotationDeg = ((viewRotationDeg + deltaDeg) % 360 + 360) % 360;
    final doc = activePdfDoc;
    if (doc != null) {
      final steps = ((deltaDeg ~/ 90) % 4 + 4) % 4;
      if (steps != 0) {
        final fp = pdfium.getPdfium();
        await doc.useNativeDocumentHandle((addr) {
          final nativeDoc = pdfium.FPDF_DOCUMENT.fromAddress(addr);
          final count = fp.FPDF_GetPageCount(nativeDoc);
          for (var i = 0; i < count; i++) {
            final page = fp.FPDF_LoadPage(nativeDoc, i);
            if (page == nullptr) continue;
            try {
              final rawRot = fp.FPDFPage_GetRotation(page);
              final cur = rawRot < 0 ? 0 : rawRot % 4;
              fp.FPDFPage_SetRotation(page, (cur + steps) % 4);
            } finally {
              fp.FPDF_ClosePage(page);
            }
          }
        });
        await doc.reloadPages();
      }
    }
    _scheduleSaveSession();
    notifyListeners();
  }

  void onViewerPageChanged(int? page, {bool debounceHistory = true}) {
    if (page == null || page < 1 || page > pageCount) return;
    if (currentPage == page) return;
    final prev = currentPage;
    currentPage = page;
    _syncActiveTabEntry();
    final session = _activeSession;
    session.historyDebounce?.cancel();
    if (!_navigatingHistory) {
      void recordHistory() {
        final history = session.backHistory;
        if (history.isEmpty || history.last != prev) {
          history.add(prev);
          if (history.length > 100) history.removeAt(0);
        }
        session.forwardHistory.clear();
        if (debounceHistory && session == _activeSession) notifyListeners();
      }

      if (debounceHistory) {
        session.historyDebounce = Timer(
          const Duration(milliseconds: 700),
          recordHistory,
        );
      } else {
        recordHistory();
      }
    }
    if (filePath != null && _sessions.contains(session)) {
      AppDataService.recordRecent(filePath!, page);
    }
    _scheduleSaveSession();
    notifyListeners();
  }

  void jumpToPage(int page) {
    if (!hasDocument) return;
    final target = page.clamp(1, pageCount);
    onViewerPageChanged(target, debounceHistory: false);
    if (viewerController.isReady) {
      viewerController.goToPage(pageNumber: target);
    }
  }

  void stepPage(int delta) {
    final step = viewMode == ReadingViewMode.twoPage ? delta * 2 : delta;
    jumpToPage((currentPage + step).clamp(1, math.max(1, pageCount)));
  }

  void goBack() {
    if (_backHistory.isEmpty) return;
    _navigatingHistory = true;
    final target = _backHistory.removeLast();
    _forwardHistory.add(currentPage);
    jumpToPage(target);
    _navigatingHistory = false;
    notifyListeners();
  }

  void goForward() {
    if (_forwardHistory.isEmpty) return;
    _navigatingHistory = true;
    final target = _forwardHistory.removeLast();
    _backHistory.add(currentPage);
    jumpToPage(target);
    _navigatingHistory = false;
    notifyListeners();
  }

  void setZoomPercent(double percent) {
    final nextZoom = (percent / 100.0).clamp(0.25, 4.0);
    zoomIntent = ZoomIntent.manual;
    if (viewerController.isReady) {
      viewerController.setZoom(viewerController.centerPosition, nextZoom);
    }
    scale = nextZoom;
    notifyListeners();
  }

  void fitWidth({double? maxAutoZoom, bool userAction = true}) {
    if (!hasDocument || !viewerController.isReady || pageSizes.isEmpty) return;
    final viewW = viewerController.viewSize.width;
    if (viewW <= 0) return;
    final pi = (currentPage - 1).clamp(0, pageSizes.length - 1);
    final sz = pageSizes[pi];
    final rotSteps = ((viewRotationDeg ~/ 90) % 4 + 4) % 4;
    final pageW = rotSteps.isOdd ? sz.h : sz.w;
    final targetW = viewMode == ReadingViewMode.twoPage
        ? pageW * 2 + 16
        : pageW;
    final maxZoom = maxAutoZoom ?? 4.0;
    final nextZoom = ((viewW - 48) / math.max(targetW, 1)).clamp(0.25, maxZoom);
    zoomIntent = ZoomIntent.fitWidth;
    viewerController.setZoom(viewerController.centerPosition, nextZoom);
    scale = nextZoom;
    notifyListeners();
  }

  void fitPage({bool userAction = true}) {
    if (!hasDocument || !viewerController.isReady || pageSizes.isEmpty) return;
    final viewW = viewerController.viewSize.width;
    final viewH = viewerController.viewSize.height;
    if (viewW <= 0 || viewH <= 0) return;
    final pi = (currentPage - 1).clamp(0, pageSizes.length - 1);
    final sz = pageSizes[pi];
    final rotSteps = ((viewRotationDeg ~/ 90) % 4 + 4) % 4;
    final pageW = rotSteps.isOdd ? sz.h : sz.w;
    final pageH = rotSteps.isOdd ? sz.w : sz.h;
    final targetW = viewMode == ReadingViewMode.twoPage
        ? pageW * 2 + 16
        : pageW;
    final zx = (viewW - 48) / math.max(targetW, 1);
    final zy = (viewH - 48) / math.max(pageH, 1);
    final nextZoom = math.min(zx, zy).clamp(0.25, 4.0);
    zoomIntent = ZoomIntent.fitPage;
    viewerController.setZoom(viewerController.centerPosition, nextZoom);
    scale = nextZoom;
    notifyListeners();
  }

  Pattern? buildSearchPattern(
    String rawQuery, {
    bool? caseSensitiveOverride,
    bool? wholeWordOverride,
    bool? regexOverride,
    void Function(String? err)? onError,
  }) {
    final trimmed = rawQuery.trim();
    if (trimmed.isEmpty) {
      onError?.call(null);
      return null;
    }
    final cs = caseSensitiveOverride ?? searchCaseSensitive;
    final ww = wholeWordOverride ?? searchWholeWord;
    final rx = regexOverride ?? searchRegex;

    if (rx) {
      try {
        final compiled = RegExp(rawQuery, caseSensitive: cs);
        onError?.call(null);
        return compiled;
      } on FormatException {
        onError?.call('正则表达式语法无效');
        return null;
      }
    }
    if (ww) {
      final esc = RegExp.escape(rawQuery);
      final pre = RegExp(r'^[A-Za-z0-9_]').hasMatch(rawQuery) ? r'\b' : '';
      final suf = RegExp(r'[A-Za-z0-9_]$').hasMatch(rawQuery) ? r'\b' : '';
      onError?.call(null);
      return RegExp('$pre$esc$suf', caseSensitive: cs);
    }
    onError?.call(null);
    return cs ? RegExp(RegExp.escape(rawQuery), caseSensitive: true) : rawQuery;
  }

  void _startTextSearchWithCurrentOptions(String query) {
    final pat = buildSearchPattern(
      query,
      onError: (err) => searchPatternError = err,
    );
    if (pat == null) {
      textSearcher.resetTextSearch();
      searchMatchesCount = 0;
      searchCurrentIndex = -1;
      return;
    }
    textSearcher.startTextSearch(
      pat,
      caseInsensitive: !searchCaseSensitive,
    );
  }

  void setSearchOptions({
    bool? caseSensitive,
    bool? wholeWord,
    bool? regex,
    bool? inAnnotations,
  }) {
    if (caseSensitive != null) searchCaseSensitive = caseSensitive;
    if (wholeWord != null) searchWholeWord = wholeWord;
    if (regex != null) {
      searchRegex = regex;
      if (regex && searchWholeWord) searchWholeWord = false;
    }
    if (inAnnotations != null) searchInAnnotations = inAnnotations;
    if (searchQuery.trim().isNotEmpty) {
      _startTextSearchWithCurrentOptions(searchQuery);
    } else {
      searchPatternError = null;
    }
    notifyListeners();
  }

  List<PdfAnnotationItem> get annotationSearchMatches {
    if (!searchInAnnotations || searchQuery.trim().isEmpty) return const [];
    final pat = buildSearchPattern(searchQuery);
    if (pat == null) return const [];
    final out = <PdfAnnotationItem>[];
    for (final a in annotations) {
      final hay = '${a.text}\n${a.label}'.trim();
      if (hay.isEmpty) continue;
      final matched = pat is RegExp
          ? pat.hasMatch(hay)
          : searchCaseSensitive
              ? hay.contains(pat.toString())
              : hay.toLowerCase().contains(pat.toString().toLowerCase());
      if (matched) out.add(a);
    }
    return out;
  }

  void updateSearchQuery(String query) {
    searchQuery = query;
    if (query.trim().isEmpty) {
      searchPatternError = null;
      textSearcher.resetTextSearch();
      searchMatchesCount = 0;
      searchCurrentIndex = -1;
      notifyListeners();
      return;
    }
    _startTextSearchWithCurrentOptions(query);
    notifyListeners();
  }

  void nextSearchMatch() {
    if (searchMatchesCount == 0) return;
    textSearcher.goToNextMatch();
  }

  void prevSearchMatch() {
    if (searchMatchesCount == 0) return;
    textSearcher.goToPrevMatch();
  }

  Future<void> goToTextSearchMatch(int index) async {
    if (index < 0 || index >= textSearcher.matches.length) return;
    await textSearcher.goToMatchOfIndex(index);
    notifyListeners();
  }

  List<PdfAnnotationItem> get filteredAnnotations {
    final kw = listSearchQuery.trim().toLowerCase();
    return annotations.where((a) {
      if (listCurrentPageOnly && a.page != currentPage - 1) {
        return false;
      }
      if (listKindFilter != null && a.kind != listKindFilter) {
        return false;
      }
      if (listColorFilter != null &&
          a.color.toLowerCase() != listColorFilter!.toLowerCase()) {
        return false;
      }
      if (kw.isNotEmpty) {
        final hay =
            '${a.text} ${a.label} ${a.kind.label} 第${a.page + 1}页'.toLowerCase();
        if (!hay.contains(kw)) return false;
      }
      return true;
    }).toList();
  }

  Future<bool> exportAnnotationsToFile({
    required String targetPath,
    required bool asMarkdown,
  }) async {
    if (!_canWriteTarget(targetPath)) return false;
    flushPendingInlineEdits();
    try {
      final content = PdfOutlineService.formatAnnotationsExport(
        documentName: displayFileName.isEmpty ? 'document' : displayFileName,
        annotations: annotations,
        asMarkdown: asMarkdown,
      );
      await AppDataService.atomicWriteString(targetPath, content);
      if (!await _commitOutput(targetPath)) return false;
      showToast('已导出批注到 ${p.basename(targetPath)}');
      return true;
    } catch (e) {
      showToast('导出批注失败：$e', isError: true);
      return false;
    }
  }

  void addOutlineBookmark({
    required String title,
    required int pageNumber,
    List<int> parentPath = const [],
  }) {
    if (!hasDocument) return;
    final clampedPage = pageNumber.clamp(1, math.max(1, pageCount)).toInt();
    outlineNodes = PdfOutlineService.addNode(
      outlineNodes,
      parentPath: parentPath,
      title: title,
      pageNumber: clampedPage,
    );
    hasCustomOutlines = true;
    _setDirty(true);
    notifyListeners();
  }

  void renameOutlineBookmark(
    List<int> path, {
    required String title,
    int? pageNumber,
  }) {
    outlineNodes = PdfOutlineService.renameNode(
      outlineNodes,
      path,
      title: title,
      pageNumber: pageNumber?.clamp(1, math.max(1, pageCount)).toInt(),
    );
    hasCustomOutlines = true;
    _setDirty(true);
    notifyListeners();
  }

  void deleteOutlineBookmark(List<int> path) {
    outlineNodes = PdfOutlineService.deleteNode(outlineNodes, path);
    hasCustomOutlines = true;
    _setDirty(true);
    notifyListeners();
  }

  void moveOutlineBookmark(List<int> path, int delta) {
    outlineNodes = PdfOutlineService.moveSibling(outlineNodes, path, delta);
    hasCustomOutlines = true;
    _setDirty(true);
    notifyListeners();
  }

  void promoteOutlineBookmark(List<int> path) {
    outlineNodes = PdfOutlineService.promoteNode(outlineNodes, path);
    hasCustomOutlines = true;
    _setDirty(true);
    notifyListeners();
  }

  void demoteOutlineBookmark(List<int> path) {
    outlineNodes = PdfOutlineService.demoteNode(outlineNodes, path);
    hasCustomOutlines = true;
    _setDirty(true);
    notifyListeners();
  }

  bool isThumbnailsOpenFor(WorkspaceLayoutSpec spec) {
    return spec.leftIsOverlay ? _overlayThumbnailsOpen : _dockedThumbnailsOpen;
  }

  bool isRightPanelOpenFor(WorkspaceLayoutSpec spec) {
    return spec.rightIsOverlay ? _overlayRightPanelOpen : _dockedRightPanelOpen;
  }

  void toggleThumbnails([WorkspaceLayoutSpec? spec]) {
    if (spec != null && spec.leftIsOverlay) {
      _overlayThumbnailsOpen = !_overlayThumbnailsOpen;
      if (_overlayThumbnailsOpen && spec.rightIsOverlay) {
        _overlayRightPanelOpen = false;
      }
      showThumbnails = _overlayThumbnailsOpen;
      notifyListeners();
      return;
    }
    _userModifiedPrefs.add('showThumbnails');
    _dockedThumbnailsOpen = !_dockedThumbnailsOpen;
    showThumbnails = _dockedThumbnailsOpen;
    appSettings = appSettings.copyWith(showThumbnails: showThumbnails);
    _scheduleSaveSettings();
    notifyListeners();
  }

  void toggleRightPanel([WorkspaceLayoutSpec? spec]) {
    if (spec != null && spec.rightIsOverlay) {
      _overlayRightPanelOpen = !_overlayRightPanelOpen;
      if (_overlayRightPanelOpen && spec.leftIsOverlay) {
        _overlayThumbnailsOpen = false;
      }
      showRightPanel = _overlayRightPanelOpen;
      notifyListeners();
      return;
    }
    _userModifiedPrefs.add('showRightPanel');
    _dockedRightPanelOpen = !_dockedRightPanelOpen;
    showRightPanel = _dockedRightPanelOpen;
    appSettings = appSettings.copyWith(showRightPanel: showRightPanel);
    _scheduleSaveSettings();
    notifyListeners();
  }

  bool closeOverlayPanels(WorkspaceLayoutSpec spec) {
    var changed = false;
    if (spec.leftIsOverlay && _overlayThumbnailsOpen) {
      _overlayThumbnailsOpen = false;
      changed = true;
    }
    if (spec.rightIsOverlay && _overlayRightPanelOpen) {
      _overlayRightPanelOpen = false;
      changed = true;
    }
    if (changed) notifyListeners();
    return changed;
  }

  void syncPanelOverridesOnBreakpointChange({
    required bool leftBecameOverlay,
    required bool rightBecameOverlay,
  }) {
    var changed = false;
    if (leftBecameOverlay && _overlayThumbnailsOpen) {
      _overlayThumbnailsOpen = false;
      changed = true;
    }
    if (rightBecameOverlay && _overlayRightPanelOpen) {
      _overlayRightPanelOpen = false;
      changed = true;
    }
    if (changed) notifyListeners();
  }

  void toggleSearch() {
    searchOpen = !searchOpen;
    if (searchOpen) {
      searchFocusSeq++;
    } else {
      updateSearchQuery('');
    }
    notifyListeners();
  }

  void openOrFocusSearch() {
    if (!hasDocument) return;
    if (!searchOpen) {
      searchOpen = true;
    }
    searchFocusSeq++;
    notifyListeners();
  }

  void toggleAutoCollapseDock() {
    _userModifiedPrefs.add('autoCollapseDock');
    autoCollapseDock = !autoCollapseDock;
    if (!autoCollapseDock) {
      dockExpandSeq++;
    }
    appSettings = appSettings.copyWith(autoCollapseDock: autoCollapseDock);
    _scheduleSaveSettings();
    notifyListeners();
  }

  Future<void> removeRecentFile(String path) async {
    final norm = p.normalize(path).toLowerCase();
    recentFiles = recentFiles
        .where((e) => p.normalize(e.path).toLowerCase() != norm)
        .toList();
    notifyListeners();
    await AppDataService.removeRecent(path);
  }

  Future<void> clearMissingRecentFiles() async {
    final before = recentFiles.length;
    recentFiles = recentFiles.where((e) => File(e.path).existsSync()).toList();
    final removed = before - recentFiles.length;
    notifyListeners();
    await AppDataService.clearRecent(missingOnly: true);
    if (removed > 0) {
      showToast('已清理 $removed 条失效记录');
    }
  }

  Future<void> clearAllRecentFiles() async {
    if (recentFiles.isEmpty) return;
    recentFiles = [];
    notifyListeners();
    await AppDataService.clearRecent(missingOnly: false);
    showToast('已清空最近打开记录');
  }

  void toggleThumbSelection(int pageZeroBased) {
    if (!selectedThumbPages.add(pageZeroBased)) {
      selectedThumbPages.remove(pageZeroBased);
    }
    notifyListeners();
  }

  void selectAllThumbs() {
    selectedThumbPages
      ..clear()
      ..addAll(List<int>.generate(pageCount, (i) => i));
    notifyListeners();
  }

  void invertThumbSelection() {
    final next = <int>{};
    for (var i = 0; i < pageCount; i++) {
      if (!selectedThumbPages.contains(i)) next.add(i);
    }
    selectedThumbPages
      ..clear()
      ..addAll(next);
    notifyListeners();
  }

  void selectOddThumbPages() {
    selectedThumbPages
      ..clear()
      ..addAll([for (var i = 0; i < pageCount; i += 2) i]);
    notifyListeners();
  }

  void selectEvenThumbPages() {
    selectedThumbPages
      ..clear()
      ..addAll([for (var i = 1; i < pageCount; i += 2) i]);
    notifyListeners();
  }

  void clearThumbSelection() {
    selectedThumbPages.clear();
    notifyListeners();
  }

  void syncViewerZoom(double zoom, {bool fromUserGesture = false}) {
    if ((scale - zoom).abs() <= 0.002) return;
    if (fromUserGesture && (scale - zoom).abs() > 0.015) {
      zoomIntent = ZoomIntent.manual;
    }
    scale = zoom;
    _scheduleSaveSession();
    notifyListeners();
  }

  /// 应用启动时由 Shell 调用：恢复上次未关闭标签页，并追加外部传入的新文件参数
  Future<void> initializeWorkspaceSession({
    List<String> externalPaths = const [],
    Future<String?> Function(bool wrongPassword)? promptPassword,
  }) async {
    _sessionPersistenceEnabled = true;
    final settings = await AppDataService.loadSettings();
    if (_disposed) return;
    _applyLoadedSettings(settings);

    if (settings.restoreSessionOnStartup && externalPaths.isEmpty) {
      final session = await AppDataService.loadSession();
      if (_disposed) return;
      for (final tab in session.tabs) {
        if (!File(tab.path).existsSync()) continue;
        final intent = switch (tab.zoomIntent) {
          'fitPage' => ZoomIntent.fitPage,
          'manual' => ZoomIntent.manual,
          _ => ZoomIntent.fitWidth,
        };
        await openDocument(
          tab.path,
          initialPageOverride: tab.page,
          initialScaleOverride: tab.scale,
          initialZoomIntentOverride: intent,
          initialViewRotationOverride: tab.viewRotationDeg,
          silentOnError: true,
        );
      }
      if (session.activePath != null) {
        final active = _findSessionByPath(session.activePath!);
        if (active != null && active != _activeSession) {
          _activateSession(active);
        }
      }
    }

    for (final path in externalPaths) {
      if (!File(path).existsSync()) continue;
      await openDocument(path, promptPassword: promptPassword);
    }
  }

  Future<void> openExternalFiles(
    List<String> paths, {
    Future<String?> Function(bool wrongPassword)? promptPassword,
  }) async {
    _sessionPersistenceEnabled = true;
    for (final path in paths) {
      if (!File(path).existsSync()) continue;
      await openDocument(path, promptPassword: promptPassword);
    }
  }

  void startEditingText(String id) {
    editingTextId = id;
    notifyListeners();
  }

  void stopEditingText() {
    if (editingTextId == null) return;
    editingTextId = null;
    notifyListeners();
  }

  void refresh() {
    notifyListeners();
  }

  Future<void> toggleFullscreen() async {
    isFullscreen = await NativeBridge.toggleFullscreen();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _inlineCommitHooks.clear();
    _toastTimer?.cancel();
    _settingsSaveTimer?.cancel();
    _sessionSaveTimer?.cancel();
    textSearcher.removeListener(_onSearchChanged);
    textSearcher.dispose();

    final toDispose = <_DocumentSession>{..._sessions, _activeSession};
    _sessions.clear();
    for (final s in toDispose) {
      _disposeSessionImages(s);
      final cleanup = _detachSessionResources(s);
      s.activeRenderPath = null;
      if (cleanup.workDir != null && cleanup.workDir!.existsSync()) {
        try {
          cleanup.workDir!.deleteSync(recursive: true);
        } catch (_) {}
      }
      if (cleanup.bridgePath != null) {
        final f = File(cleanup.bridgePath!);
        if (f.existsSync()) {
          try {
            f.deleteSync();
          } catch (_) {}
        }
      }
      if ((cleanup.workDir != null && cleanup.workDir!.existsSync()) ||
          (cleanup.bridgePath != null && File(cleanup.bridgePath!).existsSync())) {
        unawaited(_deleteWorkTargets(cleanup.workDir, cleanup.bridgePath));
      }
    }
    super.dispose();
  }
}
