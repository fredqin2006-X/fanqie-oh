import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/playlet_comment.dart';
import 'package:fqapp/services/desktop_platform.dart';
import 'package:fqapp/services/native_player.dart';
import 'package:fqapp/widgets/desktop_app_frame.dart';
import 'package:fqapp/widgets/desktop_shell_scope.dart';
import 'package:fqapp/widgets/player/playlet_danmaku_layer.dart';
import 'package:fqapp/widgets/video_player_chrome.dart';

import 'support/flutter_test_compat.dart';

class _PortraitPlayer extends NativePlayer {
  @override
  int get videoWidth => 720;
  @override
  int get videoHeight => 1280;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const windowChannel = MethodChannel('window_manager');
  const screenChannel = MethodChannel(
    'dev.leanflutter.plugins/screen_retriever',
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DesktopPlatform.instance.resetWindowStateForTest();
    DesktopShellState.reset();
    desktopTab.value = 1;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(windowChannel, (call) async {
      switch (call.method) {
        case 'isMaximized':
        case 'isMinimized':
        case 'isFullScreen':
        case 'isAlwaysOnTop':
          return false;
        case 'isVisible':
          return true;
        case 'getBounds':
          return <String, dynamic>{
            'x': 100.0,
            'y': 100.0,
            'width': 1280.0,
            'height': 800.0,
          };
        default:
          return true;
      }
    });
    messenger.setMockMethodCallHandler(screenChannel, (call) async {
      final display = <String, dynamic>{
        'id': 'primary',
        'name': 'DISPLAY1',
        'size': <String, dynamic>{'width': 1920.0, 'height': 1080.0},
        'visiblePosition': <String, dynamic>{'dx': 0.0, 'dy': 0.0},
        'visibleSize': <String, dynamic>{'width': 1920.0, 'height': 1040.0},
        'scaleFactor': 1.0,
      };
      if (call.method == 'getPrimaryDisplay') return display;
      if (call.method == 'getAllDisplays') {
        return <String, dynamic>{
          'displays': <dynamic>[display],
        };
      }
      return null;
    });
  });

  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(windowChannel, null);
    messenger.setMockMethodCallHandler(screenChannel, null);
    DesktopPlatform.instance.resetWindowStateForTest();
    DesktopShellState.reset();
    debugDefaultTargetPlatformOverride = null;
  });

  Widget buildPlayer(NativePlayer player) => MaterialApp(
    home: DesktopAppFrame(
      child: VideoPlayerChrome(
        player: player,
        title: '第 1 集',
        seriesTitle: '测试短剧',
        seriesId: 'series-502',
        shortSeries: true,
        episodes: [
          for (var i = 0; i < 12; i++)
            Chapter(itemId: '$i', title: '第 ${i + 1} 集', volumeName: ''),
        ],
        currentIndex: 0,
        duration: const Duration(minutes: 2),
        playing: false,
        enabled: false,
        danmakuEnabled: true,
        danmaku: const [
          PlayletComment(id: 'dm-1', text: '前方高能', userName: '观众', offsetMs: 0),
        ],
        onToggleDanmaku: () {},
        onSelectEpisode: (_) async {},
        onError: (_) {},
        child: const ColoredBox(
          key: Key('player-video-surface'),
          color: Color(0xFF1A2238),
        ),
      ),
    ),
  );

  testWidgets('Windows drama player toggles clean-screen via button and Esc', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    final player = _PortraitPlayer();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.binding.setSurfaceSize(null);
      debugDefaultTargetPlatformOverride = null;
      await player.dispose();
    });

    await tester.pumpWidget(buildPlayer(player));
    await tester.pumpAndSettle();

    // Normal mode: nav pane, search bar, right drawer, danmaku, and transport controls visible.
    expect(find.byKey(const Key('desktop-nav-pane')), findsOneWidget);
    expect(find.byKey(const ValueKey('windows-player-search')), findsOneWidget);
    expect(
      find.byKey(const Key('windows-hongguo-player-drawer')),
      findsOneWidget,
    );
    expect(find.byType(PlayletDanmakuLayer), findsOneWidget);
    expect(
      find.byKey(const ValueKey('desktop-player-clear-screen')),
      findsOneWidget,
    );

    // Enter clean-screen mode via button.
    await tester.tap(find.byKey(const ValueKey('desktop-player-clear-screen')));
    await tester.pumpAndSettle();

    expect(DesktopShellState.playerCleanScreen.value, isNotNull);
    expect(find.byKey(const Key('desktop-nav-pane')), findsNothing);
    expect(find.byKey(const ValueKey('windows-player-search')), findsNothing);
    expect(
      find.byKey(const Key('windows-hongguo-player-drawer')),
      findsNothing,
    );
    expect(find.byType(PlayletDanmakuLayer), findsNothing);
    expect(
      find.byKey(const ValueKey('desktop-player-clear-screen-exit')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('desktop-player-clean-title')), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Exit clean-screen via exit pill.
    await tester.tap(
      find.byKey(const ValueKey('desktop-player-clear-screen-exit')),
    );
    await tester.pumpAndSettle();

    expect(DesktopShellState.playerCleanScreen.value, isNull);
    expect(find.byKey(const Key('desktop-nav-pane')), findsOneWidget);
    expect(
      find.byKey(const Key('windows-hongguo-player-drawer')),
      findsOneWidget,
    );
    expect(find.byType(PlayletDanmakuLayer), findsOneWidget);

    // Enter clean-screen via 'C' key and exit via 'Esc'.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('desktop-player-clear-screen-exit')),
      findsOneWidget,
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('desktop-player-clear-screen-exit')),
      findsNothing,
    );
    expect(DesktopShellState.playerCleanScreen.value, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Windows drama player toggles mini-window cleanly without overflow',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      final player = _PortraitPlayer();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.binding.setSurfaceSize(null);
        debugDefaultTargetPlatformOverride = null;
        await player.dispose();
      });

      await tester.pumpWidget(buildPlayer(player));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('desktop-window-bar')), findsOneWidget);
      expect(find.byKey(const Key('desktop-nav-pane')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('desktop-player-mini-window')),
        findsOneWidget,
      );

      // Enter mini-window via button and resize surface to compact sizes.
      await tester.tap(
        find.byKey(const ValueKey('desktop-player-mini-window')),
      );
      await tester.pumpAndSettle();
      await tester.binding.setSurfaceSize(const Size(300, 534));
      await tester.pumpAndSettle();

      expect(
        DesktopPlatform.miniWindowMode.value,
        DesktopMiniWindowMode.player,
      );
      expect(DesktopPlatform.alwaysOnTop.value, isTrue);
      expect(find.byKey(const Key('desktop-window-bar')), findsNothing);
      expect(find.byKey(const Key('desktop-nav-pane')), findsNothing);
      expect(
        find.byKey(const Key('windows-hongguo-player-drawer')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('desktop-player-mini-stage')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('desktop-player-mini-header')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('desktop-player-mini-controls')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      // Narrow minimum size also renders without RenderFlex overflow.
      await tester.binding.setSurfaceSize(const Size(220, 220));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Pin button toggles always-on-top.
      await tester.tap(find.byKey(const ValueKey('desktop-player-mini-pin')));
      await tester.pump();
      expect(DesktopPlatform.alwaysOnTop.value, isFalse);

      // Restore button exits mini-window; resize back to normal surface as native
      // windowManager.setBounds does before normal chrome lays out.
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      await tester.tap(
        find.byKey(const ValueKey('desktop-player-mini-restore')),
      );
      await tester.pumpAndSettle();

      expect(DesktopPlatform.miniWindowMode.value, DesktopMiniWindowMode.none);
      expect(find.byKey(const Key('desktop-window-bar')), findsOneWidget);
      expect(find.byKey(const Key('desktop-nav-pane')), findsOneWidget);
      expect(
        find.byKey(const Key('windows-hongguo-player-drawer')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
