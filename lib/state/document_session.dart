part of 'editor_controller.dart';

class DocumentTabItem {
  const DocumentTabItem({
    required this.path,
    required this.title,
    this.page = 1,
    this.pageCount = 0,
    this.encrypted = false,
    this.dirty = false,
  });

  final String path;
  final String title;
  final int page;
  final int pageCount;
  final bool encrypted;
  final bool dirty;

  DocumentTabItem copyWith({
    String? path,
    String? title,
    int? page,
    int? pageCount,
    bool? encrypted,
    bool? dirty,
  }) {
    return DocumentTabItem(
      path: path ?? this.path,
      title: title ?? this.title,
      page: page ?? this.page,
      pageCount: pageCount ?? this.pageCount,
      encrypted: encrypted ?? this.encrypted,
      dirty: dirty ?? this.dirty,
    );
  }
}

sealed class _UndoEntry {
  const _UndoEntry();
}

final class _AnnotUndoEntry extends _UndoEntry {
  const _AnnotUndoEntry(this.annotations);
  final List<PdfAnnotationItem> annotations;
}

final class _PageSnapshot extends _UndoEntry {
  const _PageSnapshot({
    required this.tempPdfPath,
    required this.pageCount,
    required this.pageSizes,
    required this.pageRotations,
    required this.viewRotationDeg,
    required this.annotations,
    required this.currentPage,
    this.ofdSeals = const [],
    this.ofdOutlines = const [],
    this.outlineNodes = const [],
    this.hasCustomOutlines = false,
  });

  final String tempPdfPath;
  final int pageCount;
  final List<({double w, double h})> pageSizes;
  final List<int> pageRotations;
  final int viewRotationDeg;
  final List<PdfAnnotationItem> annotations;
  final int currentPage;
  final List<OfdSealInfo> ofdSeals;
  final List<OfdOutlineNode> ofdOutlines;
  final List<PdfOutlineNode> outlineNodes;
  final bool hasCustomOutlines;
}

class _DocumentSession {
  String? filePath;
  String? activeRenderPath;
  bool isOfdSource = false;
  String? sourceFilePath;
  List<OfdSealInfo> ofdSeals = [];
  List<OfdOutlineNode> ofdOutlines = [];
  List<String> ofdWarnings = [];
  String? password;
  bool encrypted = false;
  int docPermissions = -1;
  int securityRevision = -1;
  int viewerRevision = 0;

  int pageCount = 0;
  List<({double w, double h})> pageSizes = [];
  List<int> pageRotations = [];
  PdfDocument? activePdfDoc;
  int currentPage = 1;
  double scale = 1.0;
  int viewRotationDeg = 0;
  bool dirty = false;
  ZoomIntent zoomIntent = ZoomIntent.fitWidth;
  bool needsInitialAutoFit = false;

  List<PdfAnnotationItem> annotations = [];
  final Set<String> selectedIds = {};
  final List<_UndoEntry> undoStack = [];
  final List<_UndoEntry> redoStack = [];
  List<PdfAnnotationItem>? batchStartSnapshot;
  String? editingTextId;
  int? pendingRestorePage;
  double? pendingRestoreZoom;

  final Map<String, Uint8List> imageBytesCache = {};
  final Map<String, ui.Image> loadedImages = {};

  Directory? workDir;
  String? ofdBridgePath;
  int workSeq = 0;

  final Set<int> selectedThumbPages = {};
  List<PdfOutlineNode> outlineNodes = [];
  bool hasCustomOutlines = false;
  final List<int> backHistory = [];
  final List<int> forwardHistory = [];
  Timer? historyDebounce;

  String searchQuery = '';
  int searchMatchesCount = 0;
  int searchCurrentIndex = -1;

  bool get hasDocument => activeRenderPath != null && pageCount > 0;
}
