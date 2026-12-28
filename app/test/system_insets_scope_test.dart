import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';

import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/widgets/system_insets_scope.dart';
import 'package:fqapp/widgets/wenku/src/dock_layout.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channelName = 'fqapp/system_insets';
  const methodChannel = MethodChannel(channelName);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(methodChannel, null);
  });

  test('applyBottomFloor preserves IME invariant across keyboard heights', () {
    const base = MediaQueryData(
      size: Size(390, 844),
      devicePixelRatio: 3.0,
      padding: EdgeInsets.only(top: 32, bottom: 0),
      viewPadding: EdgeInsets.only(top: 32, bottom: 0),
      viewInsets: EdgeInsets.zero,
    );

    // Hidden nav bar, keyboard closed: both padding and viewPadding hold floor.
    final floored = SystemBottomInsetController.applyBottomFloor(base, 24);
    expect(floored.padding.bottom, 24);
    expect(floored.viewPadding.bottom, 24);
    expect(floored.padding.top, 32);

    // Keyboard fully open (300 > 24): padding.bottom drops to 0 so no dead gap
    // sits above the keyboard, while viewPadding.bottom remains 24.
    final keyboardOpen = SystemBottomInsetController.applyBottomFloor(
      base.copyWith(viewInsets: const EdgeInsets.only(bottom: 300)),
      24,
    );
    expect(keyboardOpen.padding.bottom, 0);
    expect(keyboardOpen.viewPadding.bottom, 24);

    // Keyboard partially overlapping (10 < 24): padding.bottom is 14.
    final partial = SystemBottomInsetController.applyBottomFloor(
      base.copyWith(viewInsets: const EdgeInsets.only(bottom: 10)),
      24,
    );
    expect(partial.padding.bottom, 14);
    expect(partial.viewPadding.bottom, 24);

    // When raw already meets or exceeds the floor, returns identical instance.
    final visible = base.copyWith(
      padding: const EdgeInsets.only(top: 32, bottom: 48),
      viewPadding: const EdgeInsets.only(top: 32, bottom: 48),
    );
    expect(
      identical(
        SystemBottomInsetController.applyBottomFloor(visible, 24),
        visible,
      ),
      isTrue,
    );
  });

  testWidgets(
    'StableSystemInsetsScope holds Classic SafeArea and Archive DockLayout steady across 24->0->24',
    (tester) async {
      messenger.setMockMethodCallHandler(methodChannel, (call) async {
        if (call.method == 'getNavigationBarBottomPx') return 72; // 24dp @ 3x
        return null;
      });
      final controller = SystemBottomInsetController(
        channel: const AppMethodChannel(channelName),
        connectPlatform: true,
      );
      addTearDown(controller.dispose);

      Future<void> pumpWithRaw({
        required double bottom,
        double keyboard = 0,
      }) async {
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(
              size: const Size(390, 844),
              devicePixelRatio: 3.0,
              padding: EdgeInsets.only(
                top: 32,
                bottom: (bottom - keyboard).clamp(0.0, double.infinity),
              ),
              viewPadding: EdgeInsets.only(top: 32, bottom: bottom),
              viewInsets: EdgeInsets.only(bottom: keyboard),
              disableAnimations: true,
            ),
            child: StableSystemInsetsScope(
              controller: controller,
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: Column(
                  children: [
                    // Classic bottom bar pattern: SafeArea(top: false)
                    SafeArea(
                      key: const ValueKey('classic-bar'),
                      top: false,
                      child: const SizedBox(height: 56, width: 100),
                    ),
                    // Archive bottom bar pattern: DockLayout.bottomPaddingOf(viewPadding: true)
                    Builder(
                      builder: (context) => SizedBox(
                        key: const ValueKey('archive-bar'),
                        height:
                            54 +
                            DockLayout.bottomPaddingOf(
                              context,
                              viewPadding: true,
                            ),
                        width: 100,
                      ),
                    ),
                    // Immersive opt-out: RawSystemInsets
                    RawSystemInsets(
                      child: Builder(
                        builder: (context) {
                          final mq = MediaQuery.of(context);
                          return SizedBox(
                            key: const ValueKey('immersive-surface'),
                            height: 100 + mq.padding.bottom,
                            width: mq.disableAnimations ? 200 : 100,
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump();
      }

      // Normal state: nav bar visible (24dp).
      // Archive DockLayout.bottomPaddingOf adds +12dp gutter on Android.
      await pumpWithRaw(bottom: 24);
      expect(
        tester.getSize(find.byKey(const ValueKey('classic-bar'))).height,
        56 + 24,
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('archive-bar'))).height,
        54 + 24 + 12,
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('immersive-surface'))).height,
        100 + 24,
      );
      // softwareGpu disableAnimations preserved inside RawSystemInsets.
      expect(
        tester.getSize(find.byKey(const ValueKey('immersive-surface'))).width,
        200,
      );

      // Immersive route hides nav bar: raw drops to 0.
      // Classic & Archive bars stay locked at +24 (zero jump); immersive surface drops to 0!
      await pumpWithRaw(bottom: 0);
      expect(
        tester.getSize(find.byKey(const ValueKey('classic-bar'))).height,
        56 + 24,
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('archive-bar'))).height,
        54 + 24 + 12,
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('immersive-surface'))).height,
        100,
      );

      // Soft keyboard opens while hidden (keyboard = 300): Classic SafeArea drops
      // bottom padding to 0 (no dead gap above IME), Archive viewPadding stays 24.
      await pumpWithRaw(bottom: 0, keyboard: 300);
      expect(
        tester.getSize(find.byKey(const ValueKey('classic-bar'))).height,
        56,
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('archive-bar'))).height,
        54 + 24 + 12,
      );

      // Returning: nav bar restores back to 24dp -> Classic & Archive remain rock-steady.
      await pumpWithRaw(bottom: 24);
      expect(
        tester.getSize(find.byKey(const ValueKey('classic-bar'))).height,
        56 + 24,
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('archive-bar'))).height,
        54 + 24 + 12,
      );

      // Live native push: landscape 3-button / top split-screen / PiP drops nav bar to 0px.
      await messenger.handlePlatformMessage(
        channelName,
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('navigationBarBottomPxChanged', 0),
        ),
        (_) {},
      );
      await pumpWithRaw(bottom: 0);
      expect(
        tester.getSize(find.byKey(const ValueKey('classic-bar'))).height,
        56,
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('archive-bar'))).height,
        54 + 12,
      );
    },
  );

  testWidgets(
    'Dart geometry fallback holds floor when hidden and clears on rotation/split-screen',
    (tester) async {
      final controller = SystemBottomInsetController(connectPlatform: false);
      addTearDown(controller.dispose);

      double readPaddingBottom = -1;
      Future<void> pump({required Size size, required double bottom}) async {
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(
              size: size,
              devicePixelRatio: 2.0,
              padding: EdgeInsets.only(bottom: bottom),
              viewPadding: EdgeInsets.only(bottom: bottom),
            ),
            child: StableSystemInsetsScope(
              controller: controller,
              child: Builder(
                builder: (context) {
                  readPaddingBottom = MediaQuery.paddingOf(context).bottom;
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );
      }

      // Portrait observes 34dp (e.g. iOS home indicator).
      await pump(size: const Size(390, 844), bottom: 34);
      expect(readPaddingBottom, 34);

      // Fullscreen hides it -> floor holds at 34dp.
      await pump(size: const Size(390, 844), bottom: 0);
      expect(readPaddingBottom, 34);

      // Rotation / split-screen changes geometry -> fallback clears cleanly to 0.
      await pump(size: const Size(844, 390), bottom: 0);
      expect(readPaddingBottom, 0);
    },
  );

  testWidgets(
    'RawSystemInsets preserves removeTop/removeBottom and falls back safely without scope',
    (tester) async {
      final controller = SystemBottomInsetController(connectPlatform: false);
      addTearDown(controller.dispose);
      EdgeInsets? insideScope;
      EdgeInsets? withoutScope;

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(390, 844),
            devicePixelRatio: 2.0,
            padding: EdgeInsets.only(top: 32, bottom: 24),
            viewPadding: EdgeInsets.only(top: 32, bottom: 24),
          ),
          child: StableSystemInsetsScope(
            controller: controller,
            child: Builder(
              builder: (context) => MediaQuery.removePadding(
                context: context,
                removeTop: true,
                removeBottom: true,
                child: RawSystemInsets(
                  child: Builder(
                    builder: (inner) {
                      insideScope = MediaQuery.paddingOf(inner);
                      return const SizedBox.shrink();
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      expect(insideScope, EdgeInsets.zero);

      await tester.pumpWidget(
        const MediaQuery(
          data: MediaQueryData(
            size: Size(390, 844),
            padding: EdgeInsets.only(bottom: 16),
            viewPadding: EdgeInsets.only(bottom: 16),
          ),
          child: RawSystemInsets(child: _InsetProbe()),
        ),
      );
      withoutScope = tester
          .state<_InsetProbeState>(find.byType(_InsetProbe))
          .padding;
      expect(withoutScope, const EdgeInsets.only(bottom: 16));
    },
  );

  test('e-ink theme _NoPageTransitionBuilder zeroes transition durations', () {
    final einkTheme = AppTheme.createTheme(Brightness.light, einkMode: true);
    for (final platform in TargetPlatform.values) {
      final builder = einkTheme.pageTransitionsTheme.builders[platform];
      expect(builder, isNotNull, reason: 'missing builder for $platform');
      expect(builder!.transitionDuration, Duration.zero);
      expect(builder.reverseTransitionDuration, Duration.zero);
    }
  });
}

class _InsetProbe extends StatefulWidget {
  const _InsetProbe();

  @override
  State<_InsetProbe> createState() => _InsetProbeState();
}

class _InsetProbeState extends State<_InsetProbe> {
  EdgeInsets? padding;

  @override
  Widget build(BuildContext context) {
    padding = MediaQuery.paddingOf(context);
    return const SizedBox.shrink();
  }
}
