import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/main.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/widgets/shell_dock.dart';
import 'package:fqapp/pages/library_page.dart';
import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/drama_feature_preferences.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_group_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/shelf_view_store.dart';
import 'package:fqapp/services/shell_visibility.dart';
import 'package:fqapp/services/startup_preferences.dart';
import 'package:hive_ce/hive.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/pump_until.dart';

void main() {
  late Directory hiveDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    hiveDir = await Directory.systemTemp.createTemp('p0-startup-nav-');
    Hive.init(hiveDir.path);
    await LibraryStore.instance.init();
    await ShelfStore.instance.init();
    await ShelfGroupStore.instance.init();
    await ShelfViewStore.instance.load();
    DramaFeaturePreferences.instance.enabled.value = true;
    StartupPreferences.instance.resetForTest();
    resetShellVisibility();
  });

  tearDown(() async {
    DramaFeaturePreferences.instance.enabled.value = true;
    StartupPreferences.instance.resetForTest();
    resetShellVisibility();
    await Hive.close();
    if (await hiveDir.exists()) {
      await hiveDir.delete(recursive: true);
    }
  });

  group('StartupPreferences', () {
    test(
      'defaults, persistence, and legacy/malformed preference tolerance',
      () async {
        expect(StartupPreferences.instance.defaultPage.value, StartupPage.home);
        expect(StartupPreferences.instance.autoOpenLastRead.value, isFalse);

        await StartupPreferences.instance.setDefaultPage(StartupPage.shelf);
        await StartupPreferences.instance.setAutoOpenLastRead(true);
        expect(
          StartupPreferences.instance.defaultPage.value,
          StartupPage.shelf,
        );
        expect(StartupPreferences.instance.autoOpenLastRead.value, isTrue);

        StartupPreferences.instance.resetForTest();
        final sp = await SharedPreferences.getInstance();
        StartupPreferences.instance.load(sp);
        expect(
          StartupPreferences.instance.defaultPage.value,
          StartupPage.shelf,
        );
        expect(StartupPreferences.instance.autoOpenLastRead.value, isTrue);

        // Wrong-typed / unknown values never throw and fall back safely.
        SharedPreferences.setMockInitialValues({
          StartupPreferences.defaultPageKey: ['corrupt'],
          StartupPreferences.autoOpenLastReadKey: 'not-a-bool',
        });
        final badSp = await SharedPreferences.getInstance();
        StartupPreferences.instance.load(badSp);
        expect(StartupPreferences.instance.defaultPage.value, StartupPage.home);
        expect(StartupPreferences.instance.autoOpenLastRead.value, isFalse);
      },
    );

    test('falls back to bookshelf when configured startup page is hidden', () {
      StartupPreferences.instance.defaultPage.value = StartupPage.drama;
      DramaFeaturePreferences.instance.enabled.value = true;
      expect(
        StartupPreferences.instance.resolveDefaultPage(),
        StartupPage.drama,
      );

      // When drama entry is hidden, must fall back to shelf (书架, tab 2).
      DramaFeaturePreferences.instance.enabled.value = false;
      expect(
        StartupPreferences.instance.resolveDefaultPage(),
        StartupPage.shelf,
      );

      // Custom hidden entry check also falls back to shelf.
      expect(
        StartupPreferences.instance.resolveDefaultPage(
          preferred: StartupPage.home,
          isEntryVisible: (_) => false,
        ),
        StartupPage.shelf,
      );
    });
  });

  testWidgets('墨水屏冷启动回退书架，保留上次选择的短剧启动页', (tester) async {
    final startup = StartupPreferences.instance;
    await startup.setDefaultPage(StartupPage.drama);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(einkModeKey, true);
    addTearDown(() => einkModeNotifier.value = false);
    DramaFeaturePreferences.instance.load(prefs);
    startup.load(prefs);
    einkModeNotifier.value = prefs.getBool(einkModeKey)!;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(home: RootShell(backendStarter: () async {})),
      ),
    );
    await tester.pump();
    expect(find.byType(LibraryPage), findsOneWidget);
    expect(shellVisibleTab.value, StartupPage.shelf.tabIndex);
    expect(startup.defaultPage.value, StartupPage.drama);
    einkModeNotifier.value = false;
    await tester.pump();
    expect(startup.resolveDefaultPage(), StartupPage.drama);
    expect(shellVisibleTab.value, StartupPage.shelf.tabIndex);
  });

  testWidgets('长按书架时批量操作替换手机底部导航，完成后恢复', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    StartupPreferences.instance.defaultPage.value = StartupPage.shelf;
    await tester.runAsync(() async {
      await ShelfStore.instance.add(
        MediaItem(
          id: 'selection',
          title: '批量管理测试',
          kind: 'book',
          cover: '',
          author: '',
          badge: '',
          ep: '',
        ),
      );
    });
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(home: RootShell(backendStarter: () async {})),
      ),
    );
    await tester.pump();
    expect(find.byType(ShellDock), findsOneWidget);
    await tester.longPress(find.text('批量管理测试').first);
    await tester.pump();
    expect(find.byType(ShellDock), findsNothing);
    await tester.tap(find.byKey(const Key('shelf-edit-done')));
    await tester.pump();
    expect(find.byType(ShellDock), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('RootShell starts on configured default page (shelf)', (
    tester,
  ) async {
    StartupPreferences.instance.defaultPage.value = StartupPage.shelf;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(home: RootShell(backendStarter: () async {})),
      ),
    );
    await tester.pump();
    expect(find.byType(LibraryPage), findsOneWidget);
    expect(shellVisibleTab.value, StartupPage.shelf.tabIndex);
  });

  testWidgets(
    'RootShell falls back to bookshelf when startup page points to hidden drama entry',
    (tester) async {
      StartupPreferences.instance.defaultPage.value = StartupPage.drama;
      DramaFeaturePreferences.instance.enabled.value = false;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(home: RootShell(backendStarter: () async {})),
        ),
      );
      await tester.pump();
      expect(find.byType(LibraryPage), findsOneWidget);
      expect(shellVisibleTab.value, StartupPage.shelf.tabIndex);
    },
  );

  testWidgets(
    'RootShell auto-opens last read once on cold start when enabled',
    (tester) async {
      StartupPreferences.instance.autoOpenLastRead.value = true;
      var launchCount = 0;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: RootShell(
              backendStarter: () async {},
              autoOpenLastReadLauncher: (context) async {
                launchCount++;
                await Navigator.push<void>(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => const Scaffold(body: Text('已打开上次阅读')),
                  ),
                );
                return true;
              },
            ),
          ),
        ),
      );
      await pumpUntilFound(tester, find.text('已打开上次阅读'));
      expect(launchCount, 1);
      expect(find.text('已打开上次阅读'), findsOneWidget);

      // Popping back to RootShell must NOT re-trigger auto-open.
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('已打开上次阅读'), findsNothing);
      expect(launchCount, 1);
    },
  );

  testWidgets(
    'RootShell double-back-to-exit shows confirm toast on 1st back and exits on 2nd within 2s',
    (tester) async {
      var now = DateTime(2026, 12, 13, 1, 0, 0);
      var exited = 0;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: RootShell(
              backendStarter: () async {},
              now: () => now,
              onExitApp: () => exited++,
            ),
          ),
        ),
      );
      await tester.pump();

      // 1st Back press -> shows anti-accidental-exit SnackBar, does NOT exit.
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(exited, 0);
      expect(find.text('再按一次退出应用'), findsOneWidget);

      // 2nd Back press after >2s window -> resets timer, does NOT exit.
      now = now.add(const Duration(seconds: 3));
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(exited, 0);
      expect(find.text('再按一次退出应用'), findsOneWidget);

      // 3rd Back press within 2s -> exits cleanly.
      now = now.add(const Duration(milliseconds: 900));
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(exited, 1);
    },
  );

  testWidgets(
    'SettingsPage exposes startup default page and auto-open last read in 通用与安全',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: SettingsPage()));
      await tester.pumpAndSettle();

      await tester.tap(find.text('通用与安全'));
      await tester.pumpAndSettle();

      expect(find.text('启动默认页'), findsOneWidget);
      expect(find.text('启动时自动打开上次阅读'), findsOneWidget);

      // Selecting drama then disabling drama updates displayed startup page to 书架.
      await StartupPreferences.instance.setDefaultPage(StartupPage.drama);
      await tester.pump();
      expect(find.text('短剧'), findsWidgets);

      DramaFeaturePreferences.instance.enabled.value = false;
      await tester.pump();
      expect(find.text('书架'), findsOneWidget);
    },
  );
}
