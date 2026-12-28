import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/desktop_platform.dart';
import 'package:fqapp/services/player_panel_preferences.dart';
import 'package:fqapp/widgets/video_player_chrome.dart';

import 'support/controlled_player.dart';
import 'support/flutter_test_compat.dart';

void main() {
  final button = find.byKey(const ValueKey('desktop-volume-button'));
  final slider = find.byKey(const ValueKey('desktop-volume-slider'));
  final popup = find.byKey(const ValueKey('desktop-volume-popup'));
  final wheel = <int>[];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    wheel.clear();
    PlayerPanelPreferences.resetVolumeForTesting();
    PlayerPanelPreferences.setDefaultMute(false);
  });

  Future<ControlledNativePlayer> mount(
    WidgetTester tester, {
    bool short = false,
    bool mini = false,
    bool full = false,
    Size size = const Size(800, 600),
  }) async {
    await tester.binding.setSurfaceSize(size);
    final player = ControlledNativePlayer();
    await player.create('video', '');
    DesktopPlatform.fullscreen.value = full;
    if (mini) {
      DesktopPlatform.miniWindowMode.value = DesktopMiniWindowMode.player;
    }
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      // The iOS audio session answers over a real platform channel.
      await tester.runAsync(player.dispose);
      DesktopPlatform.fullscreen.value = false;
      DesktopPlatform.miniWindowMode.value = DesktopMiniWindowMode.none;
      PlayerPanelPreferences.resetVolumeForTesting();
      PlayerPanelPreferences.setDefaultMute(false);
      await tester.binding.setSurfaceSize(null);
    });
    await tester.pumpWidget(
      MaterialApp(
        home: VideoPlayerChrome(
          player: player,
          title: '春天的故事',
          seriesTitle: '春天的故事',
          shortSeries: short,
          defaultMute: false,
          episodes: [Chapter(itemId: '1', title: '第 1 集', volumeName: '')],
          currentIndex: 0,
          duration: const Duration(minutes: 2),
          playing: true,
          enabled: true,
          onWheelNavigate: wheel.add,
          onPlaybackVolumeChanged: (value) async {
            PlayerPanelPreferences.selectVolume(value);
            await player.setVolume(value);
          },
          onSelectEpisode: (_) async {},
          onError: (_) {},
          child: const ColoredBox(color: Color(0xff284355)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return player;
  }

  Future<TestGesture> hover(WidgetTester tester) async {
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(button));
    await tester.pumpAndSettle();
    expect(slider.hitTestable(), findsOneWidget);
    return mouse;
  }

  testWidgets(
    'macOS low setting survives controls auto-hide',
    (tester) async {
      final player = await mount(tester, short: true);
      final mouse = await hover(tester);
      final rect = tester.getRect(slider);
      await tester.tapAt(Offset(rect.center.dx, rect.bottom - 17));
      await tester.pumpAndSettle();
      expect(player.calls.last, 'volume:0.03');
      await mouse.moveTo(const Offset(320, 320));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(button, findsNothing);
      await mouse.moveTo(const Offset(330, 320));
      await tester.pumpAndSettle();
      await mouse.moveTo(tester.getCenter(button));
      await tester.pumpAndSettle();
      expect(tester.widget<Slider>(slider).value, .03);
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: tester.getCenter(button),
          scrollDelta: const Offset(0, 10),
        ),
      );
      await tester.pumpAndSettle();
      expect(player.calls.last, 'volume:0.0');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'macOS arrows after controls hide',
    (tester) async {
      final player = await mount(tester, short: true);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(button, findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(player.calls.last, 'volume:0.9');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  for (final overSlider in [false, true]) {
    testWidgets(
      'wheel events accumulate before rebuild (slider=$overSlider)',
      (tester) async {
        final player = await mount(tester);
        if (overSlider) {
          final mouse = await hover(tester);
          await mouse.moveTo(tester.getCenter(slider));
        }
        final pos = tester.getCenter(overSlider ? slider : button);
        for (var i = 0; i < 3; i++) {
          await tester.sendEventToBinding(
            PointerScrollEvent(position: pos, scrollDelta: const Offset(0, 20)),
          );
        }
        await tester.pump();
        expect(player.calls.last, 'volume:0.85');
      },
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
    );
  }

  testWidgets(
    'arrow keys accumulate before rebuild',
    (tester) async {
      final player = await mount(tester);
      for (var i = 0; i < 3; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      }
      await tester.pump();
      expect(player.calls.last, 'volume:0.85');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  for (final mode in ['clear screen', 'mini window']) {
    testWidgets(
      'fullscreen auto-hide recovers after $mode removes the popup',
      (tester) async {
        await mount(tester, full: true, short: true);
        final mouse = await hover(tester);
        await mouse.moveTo(tester.getCenter(slider));
        await tester.pumpAndSettle();
        if (mode == 'clear screen') {
          await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
          await tester.pumpAndSettle();
          expect(button, findsNothing);
          await mouse.moveTo(const Offset(80, 180));
          await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
        } else {
          DesktopPlatform.miniWindowMode.value = DesktopMiniWindowMode.player;
          await tester.pumpAndSettle();
          expect(popup, findsNothing);
          await mouse.moveTo(const Offset(80, 180));
          DesktopPlatform.miniWindowMode.value = DesktopMiniWindowMode.none;
        }
        await tester.pumpAndSettle();
        await mouse.moveTo(const Offset(100, 190));
        expect(button.hitTestable(), findsOneWidget);
        await tester.pump(const Duration(seconds: 6));
        await tester.pumpAndSettle();
        expect(button.hitTestable(), findsNothing);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
    );
  }

  testWidgets(
    'Keyboard tab focus goes to button and Enter toggles mute',
    (tester) async {
      final player = await mount(tester, full: true, short: true);
      for (int i = 0; i < 20; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        final target = Focus.of(tester.element(button));
        if (target.hasFocus) {
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          expect(player.calls.last, 'volume:0.0');
          return;
        }
      }
      fail('Volume button unreachable by Tab');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'touch long press opens a usable slider without muting',
    (tester) async {
      final player = await mount(tester, size: const Size(1200, 720));
      await tester.longPress(button);
      await tester.pumpAndSettle();
      expect(slider.hitTestable(), findsOneWidget);
      expect(player.calls, isNot(contains('volume:0.0')));
      await tester.tap(slider);
      await tester.pump();
      expect(player.calls.last, 'volume:0.5');
      await tester.tapAt(const Offset(40, 120));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(slider, findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  for (final mode in [
    'normal',
    'short',
    'mini',
    'fullscreen',
    'short fullscreen',
  ]) {
    testWidgets(
      'Windows $mode has a reachable vertical volume control',
      (tester) async {
        final mini = mode == 'mini';
        final player = await mount(
          tester,
          short: mode.contains('short'),
          mini: mini,
          full: mode.contains('fullscreen'),
          size: mini ? const Size(300, 169) : const Size(800, 600),
        );
        expect(button.hitTestable(), findsOneWidget);
        expect(slider, findsNothing);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        expect(player.calls.last, 'volume:0.95');
        await tester.pump();
        final mouse = await hover(tester);
        expect(find.text('95%'), findsOneWidget);
        final bounds = tester.getRect(popup);
        expect(bounds.top, greaterThanOrEqualTo(0));
        expect(bounds.bottom, lessThanOrEqualTo(mini ? 169 : 600));
        await mouse.moveTo(tester.getCenter(slider));
        await tester.pump(const Duration(seconds: 4));
        await tester.tap(slider);
        await tester.pumpAndSettle();
        expect(find.text('50%'), findsOneWidget);
        expect(player.calls.last, 'volume:0.5');
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: tester.getCenter(slider),
            scrollDelta: const Offset(0, -20),
          ),
        );
        await tester.pump();
        expect(player.calls.last, 'volume:0.55');
        expect(wheel, isEmpty);
        await mouse.moveTo(tester.getCenter(button));
        await tester.pump();
        await tester.tap(button);
        await tester.pump();
        expect(player.calls.last, 'volume:0.0');
        await tester.tap(button);
        await tester.pump();
        expect(player.calls.last, 'volume:0.55');
        await mouse.moveTo(const Offset(3, 3));
        await tester.pump(const Duration(milliseconds: 100));
        expect(popup, findsOneWidget);
        await tester.pump(const Duration(milliseconds: 400));
        expect(popup, findsNothing);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
    );
  }

  testWidgets(
    'resizing across 900 keeps the control and a drag outside the popup clamps the level',
    (tester) async {
      final player = await mount(tester, size: const Size(1200, 720));
      for (final width in [900, 899, 800]) {
        await tester.binding.setSurfaceSize(Size(width.toDouble(), 600));
        await tester.pumpAndSettle();
        expect(button.hitTestable(), findsOneWidget);
      }
      final mouse = await hover(tester);
      final center = tester.getCenter(slider);
      await mouse.moveTo(center);
      await mouse.down(center);
      await tester.pump();
      await mouse.moveTo(center - const Offset(0, 135));
      await tester.pump(const Duration(milliseconds: 500));
      expect(slider, findsOneWidget);
      expect(player.calls.last, 'volume:1.0');
      await mouse.moveTo(center + const Offset(0, 110));
      await tester.pump();
      expect(player.calls.last, 'volume:0.0');
      await mouse.up();
      await tester.pump(const Duration(milliseconds: 500));
      expect(slider, findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'wheel adjusts only the hovered speaker and preserves episode navigation',
    (tester) async {
      final player = await mount(tester, short: true);
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: tester.getCenter(button),
          scrollDelta: const Offset(0, 10),
        ),
      );
      await tester.pump();
      expect(player.calls.last, 'volume:0.95');
      expect(wheel, isEmpty);
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(380, 200),
          scrollDelta: Offset(0, 10),
        ),
      );
      await tester.pump();
      expect(wheel, [1]);
      expect(player.calls.last, 'volume:0.95');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'macOS and Linux video controls drive the player',
    (tester) async {
      final player = await mount(tester, short: true);
      await hover(tester);
      await tester.tap(slider);
      await tester.pump();
      expect(player.calls.last, 'volume:0.5');
      await tester.pump(const Duration(seconds: 4));
      expect(slider.hitTestable(), findsOneWidget);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.linux,
      TargetPlatform.macOS,
    }),
  );

  testWidgets(
    'mobile keeps its native gestures',
    (tester) async {
      await mount(tester, short: true);
      expect(button, findsNothing);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );
}
