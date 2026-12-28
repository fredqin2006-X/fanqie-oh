import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/boss_key_settings_page.dart';
import 'package:fqapp/pages/playback_hotkey_settings_page.dart';
import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/boss_key_preferences.dart';
import 'package:fqapp/services/boss_key_service.dart';
import 'package:fqapp/services/desktop_platform.dart';
import 'package:fqapp/services/playback_hotkey_preferences.dart';
import 'package:fqapp/services/playback_hotkey_service.dart';
import 'package:fqapp/widgets/app_ui/app_ui_scope.dart';
import 'package:fqapp/widgets/desktop_app_frame.dart';
import 'package:fqapp/widgets/settings/settings_widgets.dart';

import 'support/flutter_test_compat.dart';

class _FakeBossKeyBridge implements BossKeyNativeBridge {
  bool globalHotkey = true;
  String backend = 'win32';
  PlatformException? nextRegisterError;
  final List<BossKeyShortcut> registeredHistory = [];
  BossKeyShortcut? active;
  int unregisterCalls = 0;
  Future<void> Function()? _onTriggered;

  @override
  Future<({bool globalHotkey, String backend})> capabilities() async =>
      (globalHotkey: globalHotkey, backend: backend);

  @override
  Future<void> register(BossKeyShortcut shortcut) async {
    final error = nextRegisterError;
    if (error != null) {
      nextRegisterError = null;
      throw error;
    }
    registeredHistory.add(shortcut);
    active = shortcut;
  }

  @override
  Future<void> unregister() async {
    unregisterCalls++;
    active = null;
  }

  @override
  void setTriggerHandler(Future<void> Function()? onTriggered) {
    _onTriggered = onTriggered;
  }

  Future<void> trigger() async {
    await _onTriggered?.call();
  }
}

class _FakeWindowControl implements BossKeyWindowControl {
  bool visible = true;
  int hideCalls = 0;
  int restoreCalls = 0;

  @override
  Future<bool> isVisible() async => visible;

  @override
  Future<void> hide() async {
    hideCalls++;
    visible = false;
  }

  @override
  Future<void> restore() async {
    restoreCalls++;
    visible = true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeBossKeyBridge bridge;
  late _FakeBossKeyBridge playbackBridge;
  late _FakeWindowControl windowControl;
  late DateTime now;
  late int pauseCalls;
  late int toggleCalls;
  bool throwOnPause = false;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    BossKeyPreferences.instance.resetForTest();
    PlaybackHotkeyPreferences.instance.resetForTest();
    bridge = _FakeBossKeyBridge();
    playbackBridge = _FakeBossKeyBridge();
    windowControl = _FakeWindowControl();
    now = DateTime(2026, 11, 20, 12, 0, 0);
    pauseCalls = 0;
    toggleCalls = 0;
    throwOnPause = false;
    BossKeyService.instance.resetForTest(
      bridge: bridge,
      windowControl: windowControl,
      pausePlayback: () async {
        pauseCalls++;
        if (throwOnPause) throw StateError('pause failed');
      },
      clock: () => now,
      platformSupported: () => true,
    );
    PlaybackHotkeyService.instance.resetForTest(
      bridge: playbackBridge,
      togglePlayback: () async {
        toggleCalls++;
      },
      clock: () => now,
      platformSupported: () => true,
    );
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    BossKeyService.instance.resetForTest();
    BossKeyPreferences.instance.resetForTest();
    PlaybackHotkeyService.instance.resetForTest();
    PlaybackHotkeyPreferences.instance.resetForTest();
  });

  group('BossKeyShortcut', () {
    test('default shortcut encodes, decodes, and maps to Win32 and X11', () {
      const def = BossKeyShortcut.defaultShortcut;
      expect(def.encode(), 'alt+Q');
      expect(BossKeyShortcut.tryDecode('alt+Q'), def);
      expect(def.formatLabel(platform: TargetPlatform.windows), 'Alt + Q');
      expect(def.winVirtualKey, 0x51);
      expect(def.x11KeySym, 0x0071);
      expect(def.isValid, isTrue);
    });

    test('formats Meta as Win on Windows and Super on Linux', () {
      const shortcut = BossKeyShortcut(ctrl: true, meta: true, key: 'H');
      expect(
        shortcut.formatLabel(platform: TargetPlatform.windows),
        'Ctrl + Win + H',
      );
      expect(
        shortcut.formatLabel(platform: TargetPlatform.linux),
        'Ctrl + Super + H',
      );
      expect(BossKeyShortcut.tryDecode(shortcut.encode()), shortcut);
    });

    test('validates modifiers, function keys, and reserved shortcuts', () {
      expect(const BossKeyShortcut(key: 'Q').isValid, isFalse);
      expect(const BossKeyShortcut(shift: true, key: 'Q').isValid, isFalse);
      expect(const BossKeyShortcut(key: 'F9').isValid, isTrue);
      expect(
        const BossKeyShortcut(ctrl: true, shift: true, key: 'H').isValid,
        isTrue,
      );
      expect(const BossKeyShortcut(alt: true, key: 'F4').isValid, isFalse);
      expect(const BossKeyShortcut(alt: true, key: 'Tab').isValid, isFalse);
      expect(
        const BossKeyShortcut(ctrl: true, alt: true, key: 'Delete').isValid,
        isFalse,
      );
      expect(const BossKeyShortcut(meta: true, key: 'L').isValid, isFalse);
      expect(BossKeyShortcut.tryDecode('invalid++key'), isNull);
      expect(BossKeyShortcut.tryDecode('Q'), isNull);
    });
  });

  group('BossKeyPreferences', () {
    test(
      'hide behavior defaults to pause and persists continue playback',
      () async {
        final prefs = BossKeyPreferences.instance;
        await prefs.load();
        expect(prefs.pauseWhenHidden.value, isTrue);
        expect(await prefs.setPauseWhenHidden(false), isTrue);
        prefs.resetForTest();
        await prefs.load();
        expect(prefs.pauseWhenHidden.value, isFalse);
      },
    );
    test('loads persisted values and falls back on corrupt shortcut', () async {
      SharedPreferences.setMockInitialValues({
        BossKeyPreferences.enabledKey: true,
        BossKeyPreferences.shortcutKey: 'ctrl+shift+H',
      });
      await BossKeyPreferences.instance.load();
      expect(BossKeyPreferences.instance.enabled.value, isTrue);
      expect(
        BossKeyPreferences.instance.shortcut.value,
        const BossKeyShortcut(ctrl: true, shift: true, key: 'H'),
      );

      BossKeyPreferences.instance.resetForTest();
      SharedPreferences.setMockInitialValues({
        BossKeyPreferences.enabledKey: false,
        BossKeyPreferences.shortcutKey: 'corrupted-value',
      });
      await BossKeyPreferences.instance.load();
      expect(
        BossKeyPreferences.instance.shortcut.value,
        BossKeyShortcut.defaultShortcut,
      );
    });
  });

  group('BossKeyService', () {
    test('continue mode hides and restores without pausing media', () async {
      await BossKeyService.instance.initialize();
      await BossKeyService.instance.setEnabled(true);
      await BossKeyPreferences.instance.setPauseWhenHidden(false);
      await bridge.trigger();
      expect(pauseCalls, 0);
      expect(windowControl.visible, isFalse);
      expect(DesktopPlatform.bossKeyKeepsPlayback, isTrue);
      now = now.add(const Duration(seconds: 1));
      await bridge.trigger();
      expect(pauseCalls, 0);
      expect(windowControl.visible, isTrue);
      expect(DesktopPlatform.bossKeyKeepsPlayback, isFalse);
    });
    test('enabling registers hotkey and persists preference', () async {
      await BossKeyService.instance.initialize();
      final result = await BossKeyService.instance.setEnabled(true);
      expect(result.ok, isTrue);
      expect(BossKeyPreferences.instance.enabled.value, isTrue);
      expect(bridge.active, BossKeyShortcut.defaultShortcut);
      expect(BossKeyService.instance.status.value.registered, isTrue);

      final sp = await SharedPreferences.getInstance();
      expect(sp.getBool(BossKeyPreferences.enabledKey), isTrue);
    });

    test('conflict during enable keeps toggle off and reports error', () async {
      await BossKeyService.instance.initialize();
      bridge.nextRegisterError = PlatformException(
        code: 'HOTKEY_CONFLICT',
        message: 'occupied',
      );
      final result = await BossKeyService.instance.setEnabled(true);
      expect(result.ok, isFalse);
      expect(result.errorMessage, contains('已被其他应用占用'));
      expect(BossKeyPreferences.instance.enabled.value, isFalse);
      expect(BossKeyService.instance.status.value.registered, isFalse);
    });

    test(
      'conflict during shortcut update preserves previous shortcut',
      () async {
        await BossKeyService.instance.initialize();
        expect((await BossKeyService.instance.setEnabled(true)).ok, isTrue);

        const candidate = BossKeyShortcut(ctrl: true, alt: true, key: 'B');
        bridge.nextRegisterError = PlatformException(code: 'HOTKEY_CONFLICT');
        final result = await BossKeyService.instance.updateShortcut(candidate);
        expect(result.ok, isFalse);
        expect(
          BossKeyPreferences.instance.shortcut.value,
          BossKeyShortcut.defaultShortcut,
        );
        expect(bridge.active, BossKeyShortcut.defaultShortcut);
      },
    );

    test('recording suspends hotkey and restores on cancel', () async {
      await BossKeyService.instance.initialize();
      await BossKeyService.instance.setEnabled(true);
      expect(bridge.active, BossKeyShortcut.defaultShortcut);

      await BossKeyService.instance.beginRecording();
      expect(bridge.active, isNull);
      expect(BossKeyService.instance.status.value.registered, isFalse);

      // Triggers while recording are ignored.
      await bridge.trigger();
      expect(windowControl.hideCalls, 0);

      final resumed = await BossKeyService.instance.endRecording();
      expect(resumed.ok, isTrue);
      expect(bridge.active, BossKeyShortcut.defaultShortcut);
      expect(BossKeyService.instance.status.value.registered, isTrue);
    });

    test(
      'trigger hides window, pauses playback, debounces, then restores',
      () async {
        await BossKeyService.instance.initialize();
        await BossKeyService.instance.setEnabled(true);

        await bridge.trigger();
        expect(pauseCalls, 1);
        expect(windowControl.hideCalls, 1);
        expect(windowControl.visible, isFalse);
        expect(BossKeyService.instance.status.value.hidden, isTrue);

        // Debounced within 300ms.
        now = now.add(const Duration(milliseconds: 150));
        await bridge.trigger();
        expect(windowControl.restoreCalls, 0);
        expect(windowControl.visible, isFalse);

        // After 300ms, restores window without calling pause again.
        now = now.add(const Duration(milliseconds: 300));
        await bridge.trigger();
        expect(pauseCalls, 1);
        expect(windowControl.restoreCalls, 1);
        expect(windowControl.visible, isTrue);
        expect(BossKeyService.instance.status.value.hidden, isFalse);
      },
    );

    test('playback pause failure still hides window', () async {
      await BossKeyService.instance.initialize();
      await BossKeyService.instance.setEnabled(true);
      throwOnPause = true;

      await bridge.trigger();
      expect(pauseCalls, 1);
      expect(windowControl.hideCalls, 1);
      expect(windowControl.visible, isFalse);
    });

    test('Wayland session blocks enabling and surfaces warning', () async {
      bridge
        ..globalHotkey = false
        ..backend = 'wayland';
      await BossKeyService.instance.initialize();

      expect(
        BossKeyService.instance.status.value.globalHotkeySupported,
        isFalse,
      );
      final result = await BossKeyService.instance.setEnabled(true);
      expect(result.ok, isFalse);
      expect(result.errorMessage, contains('Wayland'));
      expect(BossKeyPreferences.instance.enabled.value, isFalse);
    });

    test('shutdown unregisters active hotkey', () async {
      await BossKeyService.instance.initialize();
      await BossKeyService.instance.setEnabled(true);
      await BossKeyService.instance.shutdown();
      expect(bridge.active, isNull);
      expect(BossKeyService.instance.status.value.registered, isFalse);
    });
  });

  group('PlaybackHotkeyService', () {
    test(
      'defaults off and restores saved enabled binding on startup',
      () async {
        SharedPreferences.setMockInitialValues({
          PlaybackHotkeyPreferences.enabledKey: true,
          PlaybackHotkeyPreferences.shortcutKey: const BossKeyShortcut(
            ctrl: true,
            shift: true,
            key: 'F9',
          ).encode(),
        });
        expect(PlaybackHotkeyPreferences.instance.enabled.value, isFalse);
        await PlaybackHotkeyService.instance.initialize();
        expect(
          playbackBridge.active,
          const BossKeyShortcut(ctrl: true, shift: true, key: 'F9'),
        );
        expect(PlaybackHotkeyService.instance.status.value.registered, isTrue);
      },
    );

    test(
      'toggle is debounced, disabled and recording triggers do nothing',
      () async {
        final service = PlaybackHotkeyService.instance;
        await service.initialize();
        expect((await service.setEnabled(true)).ok, isTrue);
        await playbackBridge.trigger();
        await playbackBridge.trigger();
        expect(toggleCalls, 1);
        now = now.add(const Duration(seconds: 1));
        await playbackBridge.trigger();
        expect(toggleCalls, 2);
        await service.beginRecording();
        expect(playbackBridge.active, isNull);
        now = now.add(const Duration(seconds: 1));
        await playbackBridge.trigger();
        expect(toggleCalls, 2);
        expect((await service.endRecording()).ok, isTrue);
        expect(
          playbackBridge.active,
          PlaybackHotkeyPreferences.defaultShortcut,
        );
        await service.setEnabled(false);
        now = now.add(const Duration(seconds: 1));
        await playbackBridge.trigger();
        expect(toggleCalls, 2);
        expect(playbackBridge.active, isNull);
      },
    );

    test('both shortcuts reject each other even while recording', () async {
      await BossKeyService.instance.initialize();
      await BossKeyService.instance.setEnabled(true);
      await PlaybackHotkeyService.instance.initialize();
      await PlaybackHotkeyService.instance.setEnabled(true);
      await BossKeyService.instance.beginRecording();
      await PlaybackHotkeyService.instance.beginRecording();
      final playback = await PlaybackHotkeyService.instance.updateShortcut(
        BossKeyShortcut.defaultShortcut,
      );
      expect(playback.ok, isFalse);
      expect(playback.errorMessage, contains('老板键'));
      final boss = await BossKeyService.instance.updateShortcut(
        PlaybackHotkeyPreferences.defaultShortcut,
      );
      expect(boss.ok, isFalse);
      expect(boss.errorMessage, contains('全局播放/暂停'));
      await BossKeyService.instance.endRecording();
      await PlaybackHotkeyService.instance.endRecording();
      expect(bridge.active, BossKeyShortcut.defaultShortcut);
      expect(playbackBridge.active, PlaybackHotkeyPreferences.defaultShortcut);
    });

    test(
      'external conflict retains original registration and saved shortcut',
      () async {
        final service = PlaybackHotkeyService.instance;
        await service.initialize();
        await service.setEnabled(true);
        playbackBridge.nextRegisterError = PlatformException(
          code: 'HOTKEY_CONFLICT',
        );
        final result = await service.updateShortcut(
          const BossKeyShortcut(key: 'F9'),
        );
        expect(result.ok, isFalse);
        expect(result.errorMessage, contains('占用'));
        expect(
          playbackBridge.active,
          PlaybackHotkeyPreferences.defaultShortcut,
        );
        expect(
          PlaybackHotkeyPreferences.instance.shortcut.value,
          PlaybackHotkeyPreferences.defaultShortcut,
        );
        expect(service.status.value.registered, isTrue);
        await service.shutdown();
        expect(playbackBridge.active, isNull);
      },
    );

    test('conflict on enable keeps saved switch off', () async {
      await PlaybackHotkeyService.instance.initialize();
      playbackBridge.nextRegisterError = PlatformException(
        code: 'HOTKEY_CONFLICT',
      );
      final result = await PlaybackHotkeyService.instance.setEnabled(true);
      expect(result.ok, isFalse);
      expect(PlaybackHotkeyPreferences.instance.enabled.value, isFalse);
      expect(playbackBridge.active, isNull);
    });

    test(
      'reader bindings are rejected without replacing the current key',
      () async {
        final service = PlaybackHotkeyService.instance;
        await service.initialize();
        await service.setEnabled(true);
        for (final shortcut in [
          const BossKeyShortcut(key: 'F11'),
          const BossKeyShortcut(ctrl: true, key: 'B'),
        ]) {
          final result = await service.updateShortcut(shortcut);
          expect(result.ok, isFalse);
          expect(result.errorMessage, contains('阅读器'));
          expect(
            playbackBridge.active,
            PlaybackHotkeyPreferences.defaultShortcut,
          );
          expect(
            PlaybackHotkeyPreferences.instance.shortcut.value,
            PlaybackHotkeyPreferences.defaultShortcut,
          );
        }
      },
    );

    test('bridge routes the two native events independently', () async {
      final boss = MethodChannelDesktopHotkeyBridge();
      final playback = MethodChannelDesktopHotkeyBridge(playback: true);
      var bossCalls = 0;
      var playbackCalls = 0;
      boss.setTriggerHandler(() async {
        bossCalls++;
      });
      playback.setTriggerHandler(() async {
        playbackCalls++;
      });
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      Future<void> trigger(String method) => messenger.handlePlatformMessage(
        'fqapp/boss_key',
        const StandardMethodCodec().encodeMethodCall(MethodCall(method)),
        (_) {},
      );
      await trigger('onTriggered');
      await trigger('onPlaybackTriggered');
      expect(bossCalls, 1);
      expect(playbackCalls, 1);
      boss.setTriggerHandler(null);
      await trigger('onPlaybackTriggered');
      expect(playbackCalls, 2);
      playback.setTriggerHandler(null);
    });
  });

  group('BossKeySettingsPage & SettingsPage integration', () {
    Future<void> openFunctionsCategory(WidgetTester tester) async {
      final entry = find.byKey(const ValueKey('settings-entry-通用与安全'));
      await tester.scrollUntilVisible(
        entry,
        200,
        scrollable: find.descendant(
          of: find.byKey(const ValueKey('categories')),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(entry);
      await tester.pumpAndSettle();
    }

    Widget wrapApp(Widget home, {AppThemeStyle style = AppThemeStyle.archive}) {
      final store = AppThemeStyleStore()..value = style;
      addTearDown(store.dispose);
      return AppUiScope(
        store: store,
        child: MaterialApp(
          theme: AppTheme.createTheme(Brightness.light, style: style),
          home: home,
        ),
      );
    }

    testWidgets('hides boss key entry on Android settings page', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        await tester.pumpWidget(wrapApp(const SettingsPage()));
        await tester.pumpAndSettle();
        expect(find.text('老板键'), findsNothing);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets(
      'shows boss key entry on Windows settings page in two-pane mode',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          tester.view.physicalSize = const Size(1280, 800);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);

          await BossKeyService.instance.initialize();
          await tester.pumpWidget(wrapApp(const SettingsPage()));
          await tester.pumpAndSettle();
          await openFunctionsCategory(tester);

          final entry = find.text('老板键');
          expect(entry, findsOneWidget);
          await tester.tap(entry);
          await tester.pumpAndSettle();

          expect(find.byType(BossKeySettingsPage), findsOneWidget);
          expect(find.text('启用老板键'), findsOneWidget);
          expect(find.text('Alt + Q'), findsOneWidget);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets('shows boss key entry on Linux classic settings page', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        await tester.binding.setSurfaceSize(const Size(600, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await BossKeyService.instance.initialize();
        await tester.pumpWidget(
          wrapApp(const SettingsPage(), style: AppThemeStyle.classic),
        );
        await tester.pumpAndSettle();
        await openFunctionsCategory(tester);

        final entry = find.text('老板键');
        expect(entry, findsOneWidget);
        await tester.tap(entry);
        await tester.pumpAndSettle();

        expect(find.byType(BossKeySettingsPage), findsOneWidget);
        expect(find.text('启用老板键'), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    for (final viewport in const [
      (size: Size(1280, 800), textScale: 1.0, embedded: true),
      (size: Size(1280, 800), textScale: 2.0, embedded: true),
      (size: Size(900, 600), textScale: 2.0, embedded: true),
      (size: Size(800, 440), textScale: 2.0, embedded: false),
    ]) {
      testWidgets('Windows classic boss key panel clears its title bar '
          '${viewport.size} at ${viewport.textScale}x text', (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        await tester.binding.setSurfaceSize(viewport.size);
        tester.platformDispatcher.textScaleFactorTestValue = viewport.textScale;
        addTearDown(() async {
          debugDefaultTargetPlatformOverride = null;
          tester.platformDispatcher.clearTextScaleFactorTestValue();
          await tester.binding.setSurfaceSize(null);
        });
        await BossKeyService.instance.initialize();
        await tester.pumpWidget(
          wrapApp(
            viewport.embedded
                ? const DesktopAppFrame(child: SettingsPage())
                : const BossKeySettingsPage(),
            style: AppThemeStyle.classic,
          ),
        );
        await tester.pumpAndSettle();
        if (viewport.embedded) {
          await openFunctionsCategory(tester);
          final entry = find.widgetWithText(SettingsRow, '老板键');
          await tester.ensureVisible(entry);
          await tester.pumpAndSettle();
          await tester.tap(entry);
          await tester.pumpAndSettle();
        }

        final page = find.byType(BossKeySettingsPage);
        final titleBar = find.descendant(
          of: page,
          matching: find.byType(AppBar),
        );
        final card = find.descendant(
          of: page,
          matching: find.byType(SettingsGroupCard),
        );
        expect(
          tester.getTopLeft(card).dy,
          greaterThanOrEqualTo(tester.getBottomRight(titleBar).dy + 12),
        );
        final toggle = find.byKey(const ValueKey('settings-boss-key-toggle'));
        expect(toggle.hitTestable(), findsOneWidget);
        final shortcut = find.byKey(
          const ValueKey('settings-boss-key-shortcut'),
        );
        await tester.ensureVisible(shortcut);
        await tester.pumpAndSettle();
        expect(shortcut.hitTestable(), findsOneWidget);
        await tester.tap(shortcut);
        await tester.pumpAndSettle();
        expect(find.text('设置老板键'), findsOneWidget);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets(
      'enables boss key, records custom shortcut, and resets to default',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          await BossKeyService.instance.initialize();
          await tester.pumpWidget(wrapApp(const BossKeySettingsPage()));
          await tester.pumpAndSettle();

          // Enable boss key.
          await tester.tap(
            find.byKey(const ValueKey('settings-boss-key-toggle')),
          );
          await tester.pumpAndSettle();
          expect(BossKeyPreferences.instance.enabled.value, isTrue);
          expect(bridge.active, BossKeyShortcut.defaultShortcut);

          // Open recorder dialog and record Ctrl + Shift + H.
          await tester.tap(
            find.byKey(const ValueKey('settings-boss-key-shortcut')),
          );
          await tester.pumpAndSettle();
          expect(find.text('设置老板键'), findsOneWidget);
          expect(bridge.active, isNull); // Suspended while recording.

          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyDownEvent(LogicalKeyboardKey.keyH);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.keyH);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await tester.pumpAndSettle();

          expect(
            find.descendant(
              of: find.byKey(const ValueKey('boss-key-recorder-display')),
              matching: find.text('Ctrl + Shift + H'),
            ),
            findsOneWidget,
          );

          await tester.tap(
            find.byKey(const ValueKey('boss-key-recorder-save')),
          );
          await tester.pumpAndSettle();

          const expected = BossKeyShortcut(ctrl: true, shift: true, key: 'H');
          expect(BossKeyPreferences.instance.shortcut.value, expected);
          expect(bridge.active, expected);
          expect(find.text('Ctrl + Shift + H'), findsOneWidget);

          // Reset to default.
          final resetRow = find.byKey(
            const ValueKey('settings-boss-key-reset'),
          );
          expect(resetRow, findsOneWidget);
          await tester.tap(resetRow);
          await tester.pumpAndSettle();

          expect(
            BossKeyPreferences.instance.shortcut.value,
            BossKeyShortcut.defaultShortcut,
          );
          expect(bridge.active, BossKeyShortcut.defaultShortcut);
          expect(find.text('Alt + Q'), findsOneWidget);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets('recorder fits a short desktop window with enlarged text', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await tester.binding.setSurfaceSize(const Size(800, 440));
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(() async {
        tester.platformDispatcher.clearTextScaleFactorTestValue();
        await tester.binding.setSurfaceSize(null);
      });
      await BossKeyService.instance.initialize();
      await tester.pumpWidget(wrapApp(const BossKeySettingsPage()));
      await tester.pumpAndSettle();
      final recorder = find.byKey(const ValueKey('settings-boss-key-shortcut'));
      await tester.ensureVisible(recorder);
      await tester.tap(recorder);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('boss-key-recorder-save')).hitTestable(),
        findsOneWidget,
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
    });

    testWidgets('playback recorder suspends both keys and shows conflicts', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await BossKeyService.instance.initialize();
      await BossKeyService.instance.setEnabled(true);
      await PlaybackHotkeyService.instance.initialize();
      await PlaybackHotkeyService.instance.setEnabled(true);
      await tester.pumpWidget(wrapApp(const PlaybackHotkeySettingsPage()));
      await tester.pumpAndSettle();
      await tester.tap(find.text('自定义快捷键'));
      await tester.pumpAndSettle();
      expect(bridge.active, isNull);
      expect(playbackBridge.active, isNull);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.textContaining('已用于老板键'), findsOneWidget);
      expect(find.text('设置全局播放/暂停快捷键'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(bridge.active, BossKeyShortcut.defaultShortcut);
      expect(playbackBridge.active, PlaybackHotkeyPreferences.defaultShortcut);
    });
  });
}
