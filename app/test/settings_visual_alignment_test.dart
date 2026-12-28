import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:liquid_glass_easy/liquid_glass_easy.dart' as easy;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/about_page.dart';
import 'package:fqapp/pages/api_service_page.dart';
import 'package:fqapp/pages/library_backup_page.dart';
import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/widgets/settings/settings_archive_page.dart';
import 'package:fqapp/widgets/settings/settings_home_list.dart';
import 'package:fqapp/widgets/settings/settings_widgets.dart';
import 'package:fqapp/widgets/wenku/wenku_ui.dart';
import 'package:fqapp/widgets/shelf/shelf_design.dart';

import 'support/flutter_test_compat.dart';

/// 设置首页共用可搜索的平铺分类列表，手机分类页使用统一设置外壳；
/// 原控制件与操作保持可用，墨水屏仍退化为纯黑白。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    themeModeNotifier.value = ThemeMode.light;
    themeTransitionEnabledNotifier.value = true;
  });

  tearDown(() {
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    themeModeNotifier.value = ThemeMode.system;
    themeTransitionEnabledNotifier.value = true;
  });

  Future<void> pumpSettings(WidgetTester tester, {bool eink = false}) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light, einkMode: eink),
        home: const SettingsPage(),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('设置首页使用平铺八分类与搜索框', (tester) async {
    await pumpSettings(tester);

    expect(find.byType(ArchiveMasthead), findsNothing);
    expect(find.byType(FeatureEntry), findsNothing);
    expect(find.byType(SettingsGroupCard), findsNothing);
    expect(find.byKey(const ValueKey('settings-search')), findsOneWidget);
    expect(find.text('应用设置'), findsOneWidget);
    final categoriesScrollable = find.descendant(
      of: find.byKey(const ValueKey('categories')),
      matching: find.byType(Scrollable),
    );
    for (final title in [
      '外观与显示',
      '阅读设置',
      '听书与短剧',
      '通用与安全',
      '数据与同步',
      '书源与扩展',
      '网络与服务',
      '关于',
    ]) {
      await tester.scrollUntilVisible(
        find.byKey(ValueKey('settings-entry-$title')).hitTestable(),
        100,
        scrollable: categoriesScrollable,
      );
      expect(find.widgetWithText(SettingsCategoryRow, title), findsOneWidget);
    }

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('settings-entry-外观与显示')).hitTestable(),
      -150,
      scrollable: categoriesScrollable,
    );
    await tester.tap(find.byKey(const ValueKey('settings-entry-外观与显示')));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScaffold), findsOneWidget);
    expect(find.byType(SettingsArchivePage), findsNothing);
    expect(find.text('主题模式'), findsOneWidget);
    expect(find.text('浅色'), findsOneWidget);
    expect(find.text('主题切换动画'), findsOneWidget);
    await tester.tap(find.text('主题切换动画'));
    await tester.pumpAndSettle();
    expect(themeTransitionEnabledNotifier.value, isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(themeTransitionEnabledKey), isFalse);
    einkModeNotifier.value = true;
    await tester.pumpAndSettle();
    expect(find.text('墨水屏模式下自动禁用'), findsOneWidget);
    await tester.tap(find.text('主题切换动画'));
    await tester.pumpAndSettle();
    expect(themeTransitionEnabledNotifier.value, isFalse);
    expect(prefs.getBool(themeTransitionEnabledKey), isFalse);
  });

  testWidgets('设置首页搜索关键词可跨收敛分类直达子设置并高亮', (tester) async {
    await pumpSettings(tester);

    await tester.enterText(
      find.byKey(const ValueKey('settings-search')),
      'WebDAV',
    );
    await tester.pumpAndSettle();
    expect(find.text('多端同步'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('settings-search')),
      'Legado',
    );
    await tester.pumpAndSettle();
    expect(find.text('Legado 书源'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('settings-search')),
      '墨水屏',
    );
    await tester.pumpAndSettle();
    expect(find.text('主题模式'), findsOneWidget);
    await tester.tap(find.text('主题模式'));
    await tester.pumpAndSettle();
    expect(find.text('外观与显示'), findsOneWidget);
    expect(find.text('主题模式'), findsOneWidget);
  });

  testWidgets('设置首页可滚动到「关于」并打开关于页', (tester) async {
    await pumpSettings(tester);
    await tester.scrollUntilVisible(
      find.text('关于').hitTestable(),
      120,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('categories')),
        matching: find.byType(Scrollable),
      ),
    );
    expect(find.text('关于'), findsOneWidget);
    await tester.tap(find.text('关于'));
    await tester.pumpAndSettle();
    expect(find.byType(AboutPage), findsOneWidget);
  });

  testWidgets('墨水屏下设置首页与分类页保持纯黑白可读', (tester) async {
    einkModeNotifier.value = true;
    await pumpSettings(tester, eink: true);

    expect(find.byType(ArchiveMasthead), findsNothing);
    expect(find.byType(SettingsGroupCard), findsNothing);
    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(scaffold.backgroundColor, Colors.white);
    // 平铺行保持透明，画布白底、分类文字与图标均为纯黑。
    final entry = find.byKey(const ValueKey('settings-entry-外观与显示'));
    final rowMaterial = tester.widget<Material>(
      find.descendant(of: entry, matching: find.byType(Material)).first,
    );
    expect(rowMaterial.color, Colors.transparent);
    final icon = find.descendant(of: entry, matching: find.byType(Icon)).first;
    final iconColor = tester.widget<Icon>(icon).color!;
    expect([iconColor.r, iconColor.g, iconColor.b], [0, 0, 0]);
    expect(iconColor.a, greaterThan(.8));
    expect(tester.widget<Text>(find.text('外观与显示')).style?.color, Colors.black);

    await tester.tap(entry);
    await tester.pumpAndSettle();

    expect(find.text('主题模式'), findsOneWidget);
    // 墨水屏优先级最高，主题模式的当前值显示「墨水屏」；尾部值渲染为纯黑。
    final value = find.text('墨水屏');
    expect(value, findsOneWidget);
    final rendered = tester.widget<RichText>(
      find.descendant(of: value, matching: find.byType(RichText)).first,
    );
    expect((rendered.text as TextSpan).style?.color, Colors.black);
    expect(tester.takeException(), isNull);
  });

  testWidgets('清空历史使用破坏性确认框，确认键不再是红色文字按钮', (tester) async {
    await pumpSettings(tester);
    final data = find.byKey(const ValueKey('settings-entry-数据与同步'));
    await tester.scrollUntilVisible(
      data.hitTestable(),
      100,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('categories')),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.tap(data);
    await tester.pumpAndSettle();
    await tester.tap(find.text('清空历史'));
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '清空'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '清空'), findsNothing);
    final confirm = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '清空'),
    );
    expect(
      confirm.style?.foregroundColor?.resolve(<WidgetState>{}),
      ShelfTokens.deleteRed,
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('本地接口状态点走主题前景色，局域网开关走玻璃开关', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light),
        home: const ApiServicePage(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(SettingsArchivePage), findsOneWidget);
    expect(find.text('已停止'), findsOneWidget);
    final dotFinder = find.byKey(const ValueKey('api-status-dot'));
    final dot = tester.widget<Container>(dotFinder);
    // 页面在 WenkuScope 之上构建，颜色取自页面自身的 colorScheme。
    final scheme = Theme.of(
      tester.element(find.byType(ApiServicePage)),
    ).colorScheme;
    final dotColor = (dot.decoration! as BoxDecoration).color;
    expect(dotColor, scheme.onSurfaceVariant);
    expect(dotColor, isNot(Colors.green), reason: '停止状态不再使用 Material 绿');
    expect(dotColor, isNot(scheme.error), reason: '停止状态不再使用 error 红');
    expect(
      find.byWidgetPredicate(
        (widget) => widget is AppGlassSwitch && widget.semanticLabel == '局域网共享',
      ),
      findsOneWidget,
    );
    // 作为根页面时没有可返回的路由，不渲染返回键。
    expect(find.byTooltip('返回'), findsNothing);
  });

  testWidgets('设置主页被 push 时提供返回键', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
                ),
                child: const Text('打开设置'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开设置'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('返回'), findsOneWidget);

    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.text('打开设置'), findsOneWidget);
    expect(find.byType(SettingsPage), findsNothing);
  });

  testWidgets('Windows 双栏分类页不渲染返回键，切换分类不清空右栏', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.createTheme(Brightness.light),
          home: const SettingsPage(),
        ),
      );
      await tester.pumpAndSettle();

      // 右栏默认是外观分类；嵌套 Navigator 只有一条路由，所以没有返回键。
      expect(find.text('主题模式'), findsOneWidget);
      expect(find.byTooltip('返回'), findsNothing);

      final categoriesScrollable = find.descendant(
        of: find.byKey(const ValueKey('categories')),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.widgetWithText(SettingsCategoryRow, '网络与服务').hitTestable(),
        100,
        scrollable: categoriesScrollable,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(SettingsCategoryRow, '网络与服务'));
      await tester.pumpAndSettle();
      expect(find.text('线路与接口'), findsOneWidget);
      expect(find.byTooltip('返回'), findsNothing);
      await tester.tap(find.text('线路与接口'));
      await tester.pumpAndSettle();
      expect(find.text('线路与接口'), findsOneWidget);
      expect(find.text('应用线路'), findsOneWidget);
      expect(find.text('本地接口'), findsOneWidget);
      expect(find.byTooltip('返回'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.widgetWithText(SettingsCategoryRow, '外观与显示').hitTestable(),
        -150,
        scrollable: categoriesScrollable,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(SettingsCategoryRow, '外观与显示'));
      await tester.pumpAndSettle();
      expect(find.text('主题模式'), findsOneWidget);
      expect(find.byTooltip('返回'), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('局域网共享在确认前不乐观打开', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light),
        home: const ApiServicePage(),
      ),
    );
    await tester.pumpAndSettle();
    final switchFinder = find.byWidgetPredicate(
      (widget) => widget is AppGlassSwitch && widget.semanticLabel == '局域网共享',
    );
    expect(tester.widget<AppGlassSwitch>(switchFinder).value, isFalse);

    await tester.tap(switchFinder);
    await tester.pumpAndSettle();
    expect(find.text('开启局域网共享'), findsOneWidget);
    expect(
      tester
          .widget<easy.LiquidGlassSwitch>(find.byType(easy.LiquidGlassSwitch))
          .value,
      isFalse,
    );

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(tester.widget<AppGlassSwitch>(switchFinder).value, isFalse);
    expect(
      tester
          .widget<easy.LiquidGlassSwitch>(find.byType(easy.LiquidGlassSwitch))
          .value,
      isFalse,
    );
  });

  testWidgets('备份与导入页改用档案分区与面板', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light),
        home: const LibraryBackupPage(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ArchiveSection), findsNWidgets(3));
    expect(find.byType(ContentPanel), findsWidgets);
    // Backup and cloud sync entry points remain individually pinned.
    expect(find.byKey(const ValueKey('backup-export')), findsOneWidget);
    expect(find.byKey(const ValueKey('backup-import')), findsOneWidget);
    expect(find.byKey(const ValueKey('backup-webdav')), findsOneWidget);
    expect(find.byType(FeatureEntry), findsOneWidget);
    expect(find.text('导出备份'), findsOneWidget);
    expect(find.text('从备份文件恢复'), findsOneWidget);
    expect(find.text('WebDAV 同步'), findsOneWidget);
    expect(find.text('书架随你走'), findsOneWidget);
    expect(find.byType(SettingsSectionHeader), findsNothing);
    expect(find.byType(SettingsGroupCard), findsNothing);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('backup-fanqie')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.byKey(const ValueKey('backup-fanqie')), findsOneWidget);
    expect(find.text('导入番茄书架'), findsOneWidget);
  });
}
