import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/main.dart' as app;
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/appearance_prewarm.dart';
import 'package:fqapp/services/renderer_capabilities.dart';
import 'package:fqapp/widgets/classic_shell_dock.dart';
import 'package:fqapp/widgets/shell_dock.dart';
import 'package:fqapp/widgets/wenku/src/performance_preferences.dart';
import 'package:fqapp/widgets/wenku/wenku_theme.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/pump_until.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(resetRendererCapabilitiesForTest);

  test(
    'probeRendererCapabilities enables fallback only when GLES 2.0 is absent',
    () async {
      await probeRendererCapabilities(queryHasHardwareGles2: () async => false);
      expect(usesSoftwareGpuRendering, isTrue);

      await probeRendererCapabilities(queryHasHardwareGles2: () async => true);
      expect(usesSoftwareGpuRendering, isFalse);

      await probeRendererCapabilities(queryHasHardwareGles2: () async => null);
      expect(usesSoftwareGpuRendering, isFalse);

      softwareGpuRenderingNotifier.value = false;
      await probeRendererCapabilities(
        queryHasHardwareGles2: () async => throw StateError('unavailable'),
      );
      expect(usesSoftwareGpuRendering, isFalse);
    },
  );

  test(
    'shellDockStaticMaterial uses lightweight material on software GLES',
    () {
      softwareGpuRenderingNotifier.value = false;
      expect(shellDockStaticMaterial(overVideo: false), isFalse);

      softwareGpuRenderingNotifier.value = true;
      expect(shellDockStaticMaterial(overVideo: false), isTrue);
    },
  );

  testWidgets('keyboard insets update without recreating the Wenku theme', (
    tester,
  ) async {
    final insets = ValueNotifier(0.0);
    addTearDown(insets.dispose);
    late double bottom;
    late ThemeData theme;
    await tester.pumpWidget(
      MaterialApp(
        home: ValueListenableBuilder<double>(
          valueListenable: insets,
          builder: (context, inset, _) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(viewInsets: EdgeInsets.only(bottom: inset)),
            child: WenkuScope(
              entrance: false,
              child: Builder(
                builder: (context) {
                  theme = context.findAncestorWidgetOfExactType<Theme>()!.data;
                  bottom = MediaQuery.viewInsetsOf(context).bottom;
                  return const SizedBox();
                },
              ),
            ),
          ),
        ),
      ),
    );
    final initial = theme;
    expect(bottom, 0);
    insets.value = 280;
    await tester.pump();
    expect(bottom, 280);
    expect(theme, same(initial));
  });

  testWidgets(
    'WenkuScope disables shaders, blur, and motion on software GLES',
    (tester) async {
      softwareGpuRenderingNotifier.value = true;
      late PerformancePreferences captured;
      late bool capturedDisableAnimations;

      await tester.pumpWidget(
        MaterialApp(
          home: WenkuScope(
            child: Builder(
              builder: (context) {
                captured = PerformanceScope.of(context);
                capturedDisableAnimations = MediaQuery.disableAnimationsOf(
                  context,
                );
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      expect(captured.enabled, isTrue);
      expect(captured.glass, isFalse);
      expect(captured.blur, isFalse);
      expect(captured.edgeBlur, isFalse);
      expect(captured.motion, isFalse);
      expect(captured.animatedIcons, isFalse);
      expect(captured.shelf3d, isFalse);
      expect(capturedDisableAnimations, isTrue);
    },
  );

  testWidgets(
    'ClassicShellDock drops BackdropFilter and blur shadows on software GLES',
    (tester) async {
      softwareGpuRenderingNotifier.value = true;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            bottomNavigationBar: ClassicShellDock(
              selectedIndex: 0,
              onSelected: (_) {},
              overVideo: false,
            ),
          ),
        ),
      );

      expect(find.byType(BackdropFilter), findsNothing);
      final containers = tester.widgetList<Container>(find.byType(Container));
      for (final container in containers) {
        final decoration = container.decoration;
        if (decoration is BoxDecoration) {
          expect(decoration.boxShadow, isNull);
        }
      }
    },
  );

  testWidgets(
    'default probe does not block prewarm or bootstrap under testWidgets',
    (tester) async {
      expect(defaultTargetPlatform, TargetPlatform.android);
      final prevTheme = themeModeNotifier.value;
      final prevEink = einkModeNotifier.value;
      final prevOled = oledModeNotifier.value;
      final prevTransition = themeTransitionEnabledNotifier.value;
      addTearDown(() {
        themeModeNotifier.value = prevTheme;
        einkModeNotifier.value = prevEink;
        oledModeNotifier.value = prevOled;
        themeTransitionEnabledNotifier.value = prevTransition;
      });

      SharedPreferences.setMockInitialValues({
        themeModeKey: 'dark',
        einkModeKey: true,
        oledModeKey: false,
        AppThemeStyleStore.storageKey: AppThemeStyle.classic.name,
      });
      final store = AppThemeStyleStore(missingStyle: AppThemeStyle.archive);

      var primed = false;
      final prewarm = primeWithBudget(
        const Duration(milliseconds: 300),
        styleStore: store,
      ).then((_) => primed = true);
      // Zero-duration pump must suffice: no silent platform channel or timer
      // may hold up prewarm before runApp().
      await tester.pump();
      await prewarm;

      expect(primed, isTrue);
      expect(usesSoftwareGpuRendering, isFalse);
      expect(themeModeNotifier.value, ThemeMode.dark);
      expect(einkModeNotifier.value, isTrue);
      expect(store.value, AppThemeStyle.classic);

      await tester.pumpWidget(
        MaterialApp(
          home: app.AppBootstrap(
            initializer: probeRendererCapabilities,
            child: const Text('ready'),
          ),
        ),
      );
      await pumpUntilFound(tester, find.text('ready'));
      expect(find.text('ready'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('silent Android renderer channel times out and allows retry', (
    tester,
  ) async {
    const channel = MethodChannel('fqapp/renderer');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final silent = Completer<bool?>();
    addTearDown(() {
      if (!silent.isCompleted) silent.complete(null);
      messenger.setMockMethodCallHandler(channel, null);
    });

    messenger.setMockMethodCallHandler(channel, (_) => silent.future);
    var firstDone = false;
    final first = probeRendererCapabilities(
      isAndroidHost: true,
      timeout: const Duration(milliseconds: 50),
    ).then((_) => firstDone = true);
    await tester.pump(const Duration(milliseconds: 60));
    await first;

    expect(firstDone, isTrue);
    expect(usesSoftwareGpuRendering, isFalse);

    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'hasHardwareGles2');
      calls++;
      return false;
    });
    await probeRendererCapabilities(
      isAndroidHost: true,
      timeout: const Duration(milliseconds: 50),
    );
    expect(calls, 1);
    expect(usesSoftwareGpuRendering, isTrue);

    // Once a probe succeeds, subsequent calls reuse the cached result.
    await probeRendererCapabilities(
      isAndroidHost: true,
      timeout: const Duration(milliseconds: 50),
    );
    expect(calls, 1);
  });

  test(
    'hanging renderer probe does not serially block appearance prewarm',
    () async {
      final prevTheme = themeModeNotifier.value;
      final prevEink = einkModeNotifier.value;
      final prevOled = oledModeNotifier.value;
      final prevTransition = themeTransitionEnabledNotifier.value;
      addTearDown(() {
        themeModeNotifier.value = prevTheme;
        einkModeNotifier.value = prevEink;
        oledModeNotifier.value = prevOled;
        themeTransitionEnabledNotifier.value = prevTransition;
      });

      SharedPreferences.setMockInitialValues({
        themeModeKey: 'dark',
        einkModeKey: true,
        oledModeKey: false,
        AppThemeStyleStore.storageKey: AppThemeStyle.classic.name,
      });
      final store = AppThemeStyleStore(missingStyle: AppThemeStyle.archive);

      await primeWithBudget(
        const Duration(milliseconds: 30),
        styleStore: store,
        probeRenderer: () => Completer<void>().future,
      );

      expect(themeModeNotifier.value, ThemeMode.dark);
      expect(einkModeNotifier.value, isTrue);
      expect(oledModeNotifier.value, isFalse);
      expect(store.value, AppThemeStyle.classic);
    },
  );
}
