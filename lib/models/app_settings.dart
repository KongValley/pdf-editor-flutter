import 'annotation_model.dart';

class ToolStylePresetData {
  const ToolStylePresetData({
    required this.colorHex,
    required this.opacity,
    required this.thickness,
    this.fontSize = 14,
    this.fontFamily,
    this.bold = false,
    this.italic = false,
    this.textAlign = 'left',
    this.fillColorHex,
    this.borderColorHex,
    this.borderWidth = 0,
  });

  final String colorHex;
  final double opacity;
  final double thickness;
  final double fontSize;
  final String? fontFamily;
  final bool bold;
  final bool italic;
  final String textAlign;
  final String? fillColorHex;
  final String? borderColorHex;
  final double borderWidth;

  ToolStylePresetData copyWith({
    String? colorHex,
    double? opacity,
    double? thickness,
    double? fontSize,
    String? fontFamily,
    bool clearFontFamily = false,
    bool? bold,
    bool? italic,
    String? textAlign,
    String? fillColorHex,
    bool clearFillColor = false,
    String? borderColorHex,
    bool clearBorderColor = false,
    double? borderWidth,
  }) {
    return ToolStylePresetData(
      colorHex: colorHex ?? this.colorHex,
      opacity: opacity ?? this.opacity,
      thickness: thickness ?? this.thickness,
      fontSize: fontSize ?? this.fontSize,
      fontFamily: clearFontFamily ? null : (fontFamily ?? this.fontFamily),
      bold: bold ?? this.bold,
      italic: italic ?? this.italic,
      textAlign: textAlign ?? this.textAlign,
      fillColorHex:
          clearFillColor ? null : (fillColorHex ?? this.fillColorHex),
      borderColorHex:
          clearBorderColor ? null : (borderColorHex ?? this.borderColorHex),
      borderWidth: borderWidth ?? this.borderWidth,
    );
  }

  Map<String, dynamic> toJson() => {
    'colorHex': colorHex,
    'opacity': opacity,
    'thickness': thickness,
    'fontSize': fontSize,
    if (fontFamily != null && fontFamily!.isNotEmpty) 'fontFamily': fontFamily,
    if (bold) 'bold': true,
    if (italic) 'italic': true,
    if (textAlign != 'left') 'textAlign': textAlign,
    if (fillColorHex != null && fillColorHex!.isNotEmpty)
      'fillColorHex': fillColorHex,
    if (borderColorHex != null && borderColorHex!.isNotEmpty)
      'borderColorHex': borderColorHex,
    if (borderWidth > 0) 'borderWidth': borderWidth,
  };

  factory ToolStylePresetData.fromJson(
    Map<String, dynamic> json, {
    ToolStylePresetData? fallback,
  }) {
    final base =
        fallback ??
        const ToolStylePresetData(
          colorHex: '#e03131',
          opacity: 1.0,
          thickness: 1.5,
        );
    final align = json['textAlign'] as String?;
    return ToolStylePresetData(
      colorHex: json['colorHex'] is String
          ? json['colorHex'] as String
          : base.colorHex,
      opacity: json['opacity'] is num && (json['opacity'] as num).isFinite
          ? (json['opacity'] as num).toDouble().clamp(0.05, 1.0)
          : base.opacity,
      thickness: json['thickness'] is num && (json['thickness'] as num).isFinite
          ? (json['thickness'] as num).toDouble().clamp(0.5, 24.0)
          : base.thickness,
      fontSize: json['fontSize'] is num && (json['fontSize'] as num).isFinite
          ? (json['fontSize'] as num).toDouble().clamp(6.0, 144.0)
          : base.fontSize,
      fontFamily: json['fontFamily'] is String
          ? json['fontFamily'] as String
          : base.fontFamily,
      bold: json['bold'] == true,
      italic: json['italic'] == true,
      textAlign: align == 'center' || align == 'right' ? align! : 'left',
      fillColorHex:
          json['fillColorHex'] is String ? json['fillColorHex'] as String : null,
      borderColorHex: json['borderColorHex'] is String
          ? json['borderColorHex'] as String
          : null,
      borderWidth:
          json['borderWidth'] is num && (json['borderWidth'] as num).isFinite
              ? (json['borderWidth'] as num).toDouble().clamp(0.0, 12.0)
              : 0.0,
    );
  }
}

class CustomStampTemplate {
  const CustomStampTemplate({
    required this.id,
    required this.label,
    required this.colorHex,
    this.fontFamily,
    this.shape = 'box',
  });

  final String id;
  final String label;
  final String colorHex;
  final String? fontFamily;
  final String shape; // box | doubleBox | oval

  Map<String, dynamic> toJson() => {
    'id': id,
    'label': label,
    'colorHex': colorHex,
    if (fontFamily != null && fontFamily!.isNotEmpty) 'fontFamily': fontFamily,
    'shape': shape,
  };

  static CustomStampTemplate? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final json = Map<String, dynamic>.from(raw);
    final id = json['id'] as String?;
    final label = json['label'] as String?;
    final colorHex = json['colorHex'] as String?;
    if (id == null || id.isEmpty || label == null || label.isEmpty) {
      return null;
    }
    return CustomStampTemplate(
      id: id,
      label: label,
      colorHex: colorHex ?? '#e03131',
      fontFamily: json['fontFamily'] as String?,
      shape: json['shape'] as String? ?? 'box',
    );
  }
}

class SavedSignatureItem {
  const SavedSignatureItem({
    required this.id,
    required this.name,
    required this.colorHex,
    required this.thickness,
    required this.aspectRatio,
    this.strokes = const [],
    this.imagePath,
  });

  final String id;
  final String name;
  final String colorHex;
  final double thickness;
  final double aspectRatio; // width / height
  /// Normalized strokes: list of polylines with points in [0..1, 0..1].
  final List<List<PdfPoint>> strokes;
  final String? imagePath;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'colorHex': colorHex,
    'thickness': thickness,
    'aspectRatio': aspectRatio,
    'strokes': [
      for (final stroke in strokes)
        [
          for (final pt in stroke) {'x': pt.x, 'y': pt.y},
        ],
    ],
    if (imagePath != null && imagePath!.isNotEmpty) 'imagePath': imagePath,
  };

  static SavedSignatureItem? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final json = Map<String, dynamic>.from(raw);
    final id = json['id'] as String?;
    final name = json['name'] as String?;
    if (id == null || id.isEmpty || name == null || name.isEmpty) {
      return null;
    }
    final strokes = <List<PdfPoint>>[];
    if (json['strokes'] is List) {
      for (final rawStroke in json['strokes'] as List) {
        if (rawStroke is! List) continue;
        final pts = <PdfPoint>[];
        for (final pt in rawStroke) {
          if (pt is Map &&
              pt['x'] is num &&
              pt['y'] is num &&
              (pt['x'] as num).isFinite &&
              (pt['y'] as num).isFinite) {
            pts.add(
              PdfPoint((pt['x'] as num).toDouble(), (pt['y'] as num).toDouble()),
            );
          }
        }
        if (pts.isNotEmpty) strokes.add(pts);
      }
    }
    return SavedSignatureItem(
      id: id,
      name: name,
      colorHex: json['colorHex'] as String? ?? '#1e293b',
      thickness:
          json['thickness'] is num
              ? (json['thickness'] as num).toDouble().clamp(0.5, 16.0)
              : 2.5,
      aspectRatio:
          json['aspectRatio'] is num && (json['aspectRatio'] as num) > 0.05
              ? (json['aspectRatio'] as num).toDouble().clamp(0.2, 10.0)
              : 2.4,
      strokes: strokes,
      imagePath: json['imagePath'] as String?,
    );
  }
}

class SavedWatermarkPreset {
  const SavedWatermarkPreset({
    required this.id,
    required this.name,
    this.isImage = false,
    this.text = '内部资料',
    this.imagePath,
    this.fontSize = 36,
    this.opacity = 0.2,
    this.angleDeg = -35,
    this.colorHex = '#6c757d',
    this.tiled = true,
    this.spacingX = 240,
    this.spacingY = 180,
  });

  final String id;
  final String name;
  final bool isImage;
  final String text;
  final String? imagePath;
  final double fontSize;
  final double opacity;
  final int angleDeg;
  final String colorHex;
  final bool tiled;
  final double spacingX;
  final double spacingY;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'isImage': isImage,
    'text': text,
    if (imagePath != null && imagePath!.isNotEmpty) 'imagePath': imagePath,
    'fontSize': fontSize,
    'opacity': opacity,
    'angleDeg': angleDeg,
    'colorHex': colorHex,
    'tiled': tiled,
    'spacingX': spacingX,
    'spacingY': spacingY,
  };

  static SavedWatermarkPreset? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final json = Map<String, dynamic>.from(raw);
    final id = json['id'] as String?;
    final name = json['name'] as String?;
    if (id == null || id.isEmpty || name == null || name.isEmpty) {
      return null;
    }
    return SavedWatermarkPreset(
      id: id,
      name: name,
      isImage: json['isImage'] == true,
      text: json['text'] as String? ?? '内部资料',
      imagePath: json['imagePath'] as String?,
      fontSize:
          json['fontSize'] is num
              ? (json['fontSize'] as num).toDouble().clamp(8.0, 144.0)
              : 36.0,
      opacity:
          json['opacity'] is num
              ? (json['opacity'] as num).toDouble().clamp(0.05, 1.0)
              : 0.2,
      angleDeg:
          json['angleDeg'] is num
              ? (json['angleDeg'] as num).toInt().clamp(-180, 180)
              : -35,
      colorHex: json['colorHex'] as String? ?? '#6c757d',
      tiled: json['tiled'] != false,
      spacingX:
          json['spacingX'] is num
              ? (json['spacingX'] as num).toDouble().clamp(80.0, 800.0)
              : 240.0,
      spacingY:
          json['spacingY'] is num
              ? (json['spacingY'] as num).toDouble().clamp(60.0, 800.0)
              : 180.0,
    );
  }
}

class SavedTabSession {
  const SavedTabSession({
    required this.path,
    this.page = 1,
    this.scale = 1.0,
    this.zoomIntent = 'fitWidth',
    this.viewRotationDeg = 0,
  });

  final String path;
  final int page;
  final double scale;
  final String zoomIntent;
  final int viewRotationDeg;

  Map<String, dynamic> toJson() => {
    'path': path,
    'page': page,
    'scale': scale,
    'zoomIntent': zoomIntent,
    'viewRotationDeg': viewRotationDeg,
  };

  static SavedTabSession? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final json = Map<String, dynamic>.from(raw);
    final path = json['path'] as String?;
    if (path == null || path.isEmpty) return null;
    return SavedTabSession(
      path: path,
      page: json['page'] is num ? (json['page'] as num).toInt().clamp(1, 999999) : 1,
      scale: json['scale'] is num && (json['scale'] as num).isFinite
          ? (json['scale'] as num).toDouble().clamp(0.25, 5.0)
          : 1.0,
      zoomIntent: json['zoomIntent'] as String? ?? 'fitWidth',
      viewRotationDeg:
          json['viewRotationDeg'] is num ? (json['viewRotationDeg'] as num).toInt() : 0,
    );
  }
}

class AppSessionState {
  const AppSessionState({
    this.activePath,
    this.tabs = const [],
  });

  final String? activePath;
  final List<SavedTabSession> tabs;

  Map<String, dynamic> toJson() => {
    if (activePath != null) 'activePath': activePath,
    'tabs': [for (final t in tabs) t.toJson()],
  };

  factory AppSessionState.fromJson(Map<String, dynamic> json) {
    final rawTabs = json['tabs'];
    final parsed = <SavedTabSession>[];
    if (rawTabs is List) {
      for (final item in rawTabs) {
        final parsedTab = SavedTabSession.tryFromJson(item);
        if (parsedTab != null) parsed.add(parsedTab);
      }
    }
    return AppSessionState(
      activePath: json['activePath'] as String?,
      tabs: parsed,
    );
  }
}

class AppSettings {
  const AppSettings({
    this.isDarkMode = false,
    this.viewMode = 'continuous',
    this.showThumbnails = true,
    this.showRightPanel = true,
    this.autoCollapseDock = true,
    this.defaultZoomIntent = 'fitWidth',
    this.preferredScale = 1.0,
    this.defaultFontFamily,
    this.measureUnit = 'mm',
    this.measureScaleRatio = 1.0,
    this.restoreSessionOnStartup = true,
    this.toolPresets = const {},
    this.customStamps = const [],
    this.savedSignatures = const [],
    this.watermarkPresets = const [],
  });

  final bool isDarkMode;
  final String viewMode;
  final bool showThumbnails;
  final bool showRightPanel;
  final bool autoCollapseDock;
  final String defaultZoomIntent;
  final double preferredScale;
  final String? defaultFontFamily;
  final String measureUnit;
  final double measureScaleRatio;
  final bool restoreSessionOnStartup;
  final Map<String, ToolStylePresetData> toolPresets;
  final List<CustomStampTemplate> customStamps;
  final List<SavedSignatureItem> savedSignatures;
  final List<SavedWatermarkPreset> watermarkPresets;

  AppSettings copyWith({
    bool? isDarkMode,
    String? viewMode,
    bool? showThumbnails,
    bool? showRightPanel,
    bool? autoCollapseDock,
    String? defaultZoomIntent,
    double? preferredScale,
    String? defaultFontFamily,
    bool clearDefaultFontFamily = false,
    String? measureUnit,
    double? measureScaleRatio,
    bool? restoreSessionOnStartup,
    Map<String, ToolStylePresetData>? toolPresets,
    List<CustomStampTemplate>? customStamps,
    List<SavedSignatureItem>? savedSignatures,
    List<SavedWatermarkPreset>? watermarkPresets,
  }) {
    return AppSettings(
      isDarkMode: isDarkMode ?? this.isDarkMode,
      viewMode: viewMode ?? this.viewMode,
      showThumbnails: showThumbnails ?? this.showThumbnails,
      showRightPanel: showRightPanel ?? this.showRightPanel,
      autoCollapseDock: autoCollapseDock ?? this.autoCollapseDock,
      defaultZoomIntent: defaultZoomIntent ?? this.defaultZoomIntent,
      preferredScale: preferredScale ?? this.preferredScale,
      defaultFontFamily: clearDefaultFontFamily
          ? null
          : (defaultFontFamily ?? this.defaultFontFamily),
      measureUnit: measureUnit ?? this.measureUnit,
      measureScaleRatio: measureScaleRatio ?? this.measureScaleRatio,
      restoreSessionOnStartup:
          restoreSessionOnStartup ?? this.restoreSessionOnStartup,
      toolPresets: toolPresets ?? this.toolPresets,
      customStamps: customStamps ?? this.customStamps,
      savedSignatures: savedSignatures ?? this.savedSignatures,
      watermarkPresets: watermarkPresets ?? this.watermarkPresets,
    );
  }

  Map<String, dynamic> toJson() => {
    'version': 1,
    'isDarkMode': isDarkMode,
    'viewMode': viewMode,
    'showThumbnails': showThumbnails,
    'showRightPanel': showRightPanel,
    'autoCollapseDock': autoCollapseDock,
    'defaultZoomIntent': defaultZoomIntent,
    'preferredScale': preferredScale,
    if (defaultFontFamily != null && defaultFontFamily!.isNotEmpty)
      'defaultFontFamily': defaultFontFamily,
    'measureUnit': measureUnit,
    'measureScaleRatio': measureScaleRatio,
    'restoreSessionOnStartup': restoreSessionOnStartup,
    'toolPresets': {
      for (final e in toolPresets.entries) e.key: e.value.toJson(),
    },
    'customStamps': [for (final s in customStamps) s.toJson()],
    'savedSignatures': [for (final s in savedSignatures) s.toJson()],
    'watermarkPresets': [for (final w in watermarkPresets) w.toJson()],
  };

  factory AppSettings.fromJson(Map<String, dynamic> json) {
    final presets = <String, ToolStylePresetData>{};
    if (json['toolPresets'] is Map) {
      final rawMap = Map<String, dynamic>.from(json['toolPresets'] as Map);
      for (final e in rawMap.entries) {
        if (e.value is Map) {
          presets[e.key] = ToolStylePresetData.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
        }
      }
    }
    final stamps = <CustomStampTemplate>[];
    if (json['customStamps'] is List) {
      for (final item in json['customStamps'] as List) {
        final parsed = CustomStampTemplate.tryFromJson(item);
        if (parsed != null) stamps.add(parsed);
      }
    }
    final sigs = <SavedSignatureItem>[];
    if (json['savedSignatures'] is List) {
      for (final item in json['savedSignatures'] as List) {
        final parsed = SavedSignatureItem.tryFromJson(item);
        if (parsed != null) sigs.add(parsed);
      }
    }
    final wm = <SavedWatermarkPreset>[];
    if (json['watermarkPresets'] is List) {
      for (final item in json['watermarkPresets'] as List) {
        final parsed = SavedWatermarkPreset.tryFromJson(item);
        if (parsed != null) wm.add(parsed);
      }
    }
    final unit = json['measureUnit'] as String? ?? 'mm';
    const allowedUnits = {'mm', 'cm', 'm', 'pt', 'in', 'px'};
    return AppSettings(
      isDarkMode: json['isDarkMode'] == true,
      viewMode: json['viewMode'] as String? ?? 'continuous',
      showThumbnails: json['showThumbnails'] != false,
      showRightPanel: json['showRightPanel'] != false,
      autoCollapseDock: json['autoCollapseDock'] != false,
      defaultZoomIntent: json['defaultZoomIntent'] as String? ?? 'fitWidth',
      preferredScale: json['preferredScale'] is num &&
              (json['preferredScale'] as num).isFinite
          ? (json['preferredScale'] as num).toDouble().clamp(0.25, 5.0)
          : 1.0,
      defaultFontFamily: json['defaultFontFamily'] as String?,
      measureUnit: allowedUnits.contains(unit) ? unit : 'mm',
      measureScaleRatio: json['measureScaleRatio'] is num &&
              (json['measureScaleRatio'] as num).isFinite &&
              (json['measureScaleRatio'] as num) > 0
          ? (json['measureScaleRatio'] as num).toDouble().clamp(0.0001, 100000.0)
          : 1.0,
      restoreSessionOnStartup: json['restoreSessionOnStartup'] != false,
      toolPresets: presets,
      customStamps: stamps,
      savedSignatures: sigs,
      watermarkPresets: wm,
    );
  }
}
