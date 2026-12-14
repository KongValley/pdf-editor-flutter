import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pdf_editor_flutter/main.dart';
import 'package:pdf_editor_flutter/models/annotation_model.dart';
import 'package:pdf_editor_flutter/services/native_bridge.dart';
import 'package:pdf_editor_flutter/services/system_fonts_service.dart';
import 'package:pdf_editor_flutter/state/editor_controller.dart';
import 'package:pdf_editor_flutter/ui/layout/workspace_breakpoints.dart';
import 'package:pdf_editor_flutter/ui/theme/app_theme.dart';
import 'package:pdf_editor_flutter/ui/widgets/app_brand_logo.dart';
import 'package:pdf_editor_flutter/ui/widgets/mobile_editor_shell.dart';
import 'package:pdf_editor_flutter/ui/widgets/pdf_workspace_view.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('WorkspaceLayoutSpec separates mobile (<720) and desktop (>=720)', () {
    expect(WorkspaceLayoutSpec.fromSize(const Size(360, 740)).isMobile, isTrue);
    expect(WorkspaceLayoutSpec.fromSize(const Size(390, 844)).isMobile, isTrue);
    expect(WorkspaceLayoutSpec.fromSize(const Size(719, 800)).isMobile, isTrue);
    expect(WorkspaceLayoutSpec.fromSize(const Size(720, 800)).isMobile, isFalse);
    expect(WorkspaceLayoutSpec.fromSize(const Size(1024, 768)).isMobile, isFalse);
    expect(WorkspaceLayoutSpec.fromSize(const Size(1440, 900)).isMobile, isFalse);
  });

  test('SystemFontsService.platformFontDirs returns platform dirs safely', () {
    final dirs = SystemFontsService.platformFontDirs();
    expect(dirs, isNotEmpty);
  });

  test('NativeBridge Android SAF, share and print channels encode/decode args', () async {
    const channel = MethodChannel('pdf_editor_flutter/native');
    final recorded = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      recorded.add(call);
      switch (call.method) {
        case 'commitExportedFile':
          return true;
        case 'pickSaveDirectory':
          return '/data/cache/saf_tree/1';
        case 'commitExportedDirectory':
          return true;
        case 'shareFile':
        case 'shareFiles':
          return true;
        case 'printPdfFile':
          return {'ok': true};
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    expect(await NativeBridge.commitExportedFile('/tmp/a.pdf'), isTrue);
    expect(await NativeBridge.pickSaveDirectory(), '/data/cache/saf_tree/1');
    expect(await NativeBridge.commitExportedDirectory('/tmp/out'), isTrue);
    expect(
      await NativeBridge.shareFile('/tmp/a.pdf', mimeType: 'application/pdf'),
      isTrue,
    );
    expect(
      await NativeBridge.shareFiles(['/tmp/1.png', '/tmp/2.png']),
      isTrue,
    );
    final printRes = await NativeBridge.printPdfFile(
      filePath: '/tmp/a.pdf',
      jobName: 'sample.pdf',
      pageCount: 3,
    );
    expect(printRes.ok, isTrue);

    expect(
      recorded.map((c) => c.method).toList(),
      [
        'commitExportedFile',
        'pickSaveDirectory',
        'commitExportedDirectory',
        'shareFile',
        'shareFiles',
        'printPdfFile',
      ],
    );
  });

  testWidgets('PdfEditorApp switches to mobile welcome shell at 390x844 without overflow',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const PdfEditorApp());
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byType(MobileEditorShell), findsOneWidget);
    expect(find.text('PDF 编辑器'), findsWidgets);
    expect(find.text('打开 PDF / OFD 文件'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('MobileEditorShell renders document state and opens tool/more sheets cleanly',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final ctrl = EditorController();
    addTearDown(ctrl.dispose);
    ctrl.filePath = 'C:\\demo\\sample.pdf';
    ctrl.activeRenderPath = 'C:\\demo\\nonexistent_for_widget_test.pdf';
    ctrl.pageCount = 5;
    ctrl.pageSizes = List.generate(5, (_) => (w: 595.0, h: 842.0));
    ctrl.pageRotations = List.filled(5, 0);
    ctrl.currentPage = 2;

    final workspaceKey = GlobalKey<PdfWorkspaceViewState>();
    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(false),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: ctrl,
            builder: (ctx, _) => MobileEditorShell(
              controller: ctrl,
              workspaceKey: workspaceKey,
              workspaceFocusNode: focusNode,
              onOpenFile: () {},
              onSelectTab: (_) async {},
              onCloseTab: (_) async {},
              onMergePdf: () {},
              onImageToPdf: () {},
              onOpenPath: (_) async {},
              onSave: () async => true,
              onSaveAs: () async => true,
              onExportCurrentPng: () async {},
              onExportPagesDialog: () async {},
              onPrintDialog: () async {},
              onDeletePagesDialog: ({initialRange}) async {},
              onExtractPagesDialog: () async {},
              onSecurityDecrypt: () async {},
              onCompressPdf: () async {},
              onApplyRedactions: () async {},
              onOpenCommandPalette: () {},
              onContextMenu: ({
                required int pageZeroBased,
                required Offset globalPos,
                String? annotId,
              }) async {},
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('sample.pdf'), findsOneWidget);
    expect(find.text('第 2/5 页'), findsOneWidget);

    // Bottom filmstrip replaces bottom "页面" nav item with inline swipe-and-tap thumbnails + 管理
    expect(find.byKey(const ValueKey('mobile_filmstrip_page_0')), findsOneWidget);
    expect(find.byKey(const ValueKey('mobile_filmstrip_page_3')), findsOneWidget);
    expect(find.text('管理'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('mobile_filmstrip_page_3')));
    await tester.pumpAndSettle();
    expect(ctrl.currentPage, 4);
    expect(find.text('第 4/5 页'), findsOneWidget);

    // Open full page manager sheet from filmstrip "管理" button
    await tester.tap(find.text('管理'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('全选'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();

    // Open tool sheet and pick highlight tool
    await tester.tap(find.text('批注'));
    await tester.pumpAndSettle();
    expect(find.text('批注与编辑工具'), findsOneWidget);
    await tester.tap(find.text('高亮'));
    await tester.pumpAndSettle();
    expect(ctrl.tool, EditorTool.highlight);
    expect(find.text('完成'), findsOneWidget);

    // Finish active tool returns to select mode
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(ctrl.tool, EditorTool.select);

    // Open more sheet
    await tester.tap(find.text('更多'));
    await tester.pumpAndSettle();
    expect(find.text('分享当前文档'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();

    // Open inspector sheet
    await tester.tap(find.text('大纲/注释'));
    await tester.pumpAndSettle();
    expect(find.text('属性'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Mobile page filmstrip supports horizontal scroll, long-press context menu and large page sync',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final ctrl = EditorController();
    addTearDown(ctrl.dispose);
    ctrl.filePath = 'C:\\demo\\twenty.pdf';
    ctrl.activeRenderPath = 'C:\\demo\\nonexistent_twenty_test.pdf';
    ctrl.pageCount = 20;
    ctrl.pageSizes = List.generate(20, (_) => (w: 595.0, h: 842.0));
    ctrl.pageRotations = List.filled(20, 0);
    ctrl.currentPage = 1;

    int? contextPage;
    final workspaceKey = GlobalKey<PdfWorkspaceViewState>();
    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(false),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: ctrl,
            builder: (ctx, _) => MobileEditorShell(
              controller: ctrl,
              workspaceKey: workspaceKey,
              workspaceFocusNode: focusNode,
              onOpenFile: () {},
              onSelectTab: (_) async {},
              onCloseTab: (_) async {},
              onMergePdf: () {},
              onImageToPdf: () {},
              onOpenPath: (_) async {},
              onSave: () async => true,
              onSaveAs: () async => true,
              onExportCurrentPng: () async {},
              onExportPagesDialog: () async {},
              onPrintDialog: () async {},
              onDeletePagesDialog: ({initialRange}) async {},
              onExtractPagesDialog: () async {},
              onSecurityDecrypt: () async {},
              onCompressPdf: () async {},
              onApplyRedactions: () async {},
              onOpenCommandPalette: () {},
              onContextMenu: ({
                required int pageZeroBased,
                required Offset globalPos,
                String? annotId,
              }) async {
                contextPage = pageZeroBased;
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Long press on page 2 invokes page context menu
    await tester.longPress(find.byKey(const ValueKey('mobile_filmstrip_page_1')));
    await tester.pumpAndSettle();
    expect(contextPage, 1);

    // Jumping to page 18 auto-scrolls horizontal filmstrip to reveal page 18 thumbnail
    ctrl.jumpToPage(18);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mobile_filmstrip_page_17')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AppBrandLogo renders Glass Folios P across color, background and monochrome variants',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Wrap(
            children: [
              AppBrandLogo(size: 19),
              AppBrandLogo(size: 46),
              AppBrandLogo(size: 128, foregroundScale: 0.72),
              AppBrandLogo(size: 64, drawBackground: true),
              AppBrandLogo(size: 64, monochromeColor: Colors.black),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(AppBrandLogo), findsNWidgets(5));
    expect(tester.takeException(), isNull);

    expect(
      File('windows/runner/resources/app_icon.ico').lengthSync(),
      greaterThan(1000),
    );
    expect(
      File('android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml')
          .existsSync(),
      isTrue,
    );
    expect(
      File('android/app/src/main/res/mipmap-xxxhdpi/ic_launcher_foreground.png')
          .lengthSync(),
      greaterThan(1000),
    );
  });
}
