import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/native_player.dart';
import 'package:fqapp/services/desktop_platform.dart';
import 'package:fqapp/widgets/desktop_app_frame.dart';
import 'package:fqapp/widgets/video_player_chrome.dart';
import 'package:fqapp/widgets/player/playlet_comment_panel.dart';

import 'support/flutter_test_compat.dart';

class _Player extends NativePlayer {
  @override
  int get videoWidth => 720;
  @override
  int get videoHeight => 1280;
}

class _ReadyPlayer extends _Player {
  @override
  bool get isCreated => true;
}

void main() {
  testWidgets(
    'Windows audio diagnostics shortcut gives feedback in the player',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      final player = _ReadyPlayer();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        debugDefaultTargetPlatformOverride = null;
        await tester.binding.setSurfaceSize(null);
        await player.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: VideoPlayerChrome(
            player: player,
            title: '第 1 集',
            seriesTitle: '短剧标题',
            seriesId: 'series-1',
            shortSeries: true,
            episodes: [Chapter(itemId: '1', title: '第 1 集', volumeName: '')],
            currentIndex: 0,
            duration: const Duration(minutes: 2),
            playing: true,
            enabled: true,
            onSelectEpisode: (_) async {},
            onError: (_) {},
            child: const SizedBox.expand(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('Ctrl+Shift+D 采集音频诊断'), findsOneWidget);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyD);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(find.textContaining('windows-audio'), findsOneWidget);
    },
  );

  testWidgets(
    'Windows portrait drama uses the right drawer and existing episode selection callback',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      DesktopPlatform.fullscreen.value = false;
      desktopTab.value = 1;
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      final player = _Player();
      final selected = <int>[];
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        DesktopPlatform.fullscreen.value = false;
        debugDefaultTargetPlatformOverride = null;
        await tester.binding.setSurfaceSize(null);
        await player.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: DesktopAppFrame(
            child: VideoPlayerChrome(
              player: player,
              title: '第 1 集',
              seriesTitle: '抽象三国第一季',
              seriesId: 'series-1',
              shortSeries: true,
              episodes: [
                for (var i = 0; i < 70; i++)
                  Chapter(itemId: '$i', title: '第 ${i + 1} 集', volumeName: ''),
              ],
              currentIndex: 0,
              duration: const Duration(minutes: 2),
              playing: false,
              enabled: false,
              commentCount: 952,
              onComments: () {},
              onSelectEpisode: (index) async => selected.add(index),
              onError: (_) {},
              child: const ColoredBox(
                key: Key('windows-player-video-surface'),
                color: Colors.black,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('windows-hongguo-player-drawer')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('windows-player-search')),
        findsOneWidget,
      );
      expect(find.text('第1集'), findsOneWidget);
      expect(
        find.byKey(const Key('windows-player-video-surface')),
        findsOneWidget,
      );
      expect(
        tester
                .getSize(find.byKey(const Key('windows-player-video-surface')))
                .width /
            tester
                .getSize(find.byKey(const Key('windows-player-video-surface')))
                .height,
        closeTo(9 / 16, .01),
      );
      expect(find.byTooltip('收起面板'), findsOneWidget);
      expect(find.byKey(const ValueKey('desktop-nav-pane')), findsOneWidget);
      final drawer = find.byKey(const Key('windows-hongguo-player-drawer'));
      await tester.tap(
        find.descendant(of: drawer, matching: find.textContaining('评论 952')),
      );
      await tester.pump();
      expect(find.byType(PlayletCommentPanel), findsOneWidget);
      final comments = tester.widget<PlayletCommentPanel>(
        find.byType(PlayletCommentPanel),
      );
      expect(comments.seriesId, 'series-1');
      expect(comments.embedded, isTrue);
      await tester.tap(find.byTooltip('收起面板'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('展开面板'));
      await tester.pump();
      expect(find.byType(PlayletCommentPanel), findsOneWidget);
      await tester.tap(find.text('弹幕').last);
      await tester.pump();
      expect(find.text('当前已加载弹幕'), findsOneWidget);
      await tester.tap(find.text('选集').last);
      await tester.pumpAndSettle();
      final episode = find.byKey(const ValueKey('windows-player-episode-1'));
      expect(episode, findsOneWidget);
      await tester.tap(episode);
      expect(selected, [1]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('non-short Windows media keeps the existing catalog', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    final player = _Player();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = null;
      await tester.binding.setSurfaceSize(null);
      await player.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: DesktopAppFrame(
          child: VideoPlayerChrome(
            player: player,
            title: '有声书',
            seriesTitle: '有声书',
            seriesId: 'audio-1',
            shortSeries: false,
            episodes: [
              for (var i = 0; i < 8; i++)
                Chapter(itemId: '$i', title: '第 $i 集', volumeName: ''),
            ],
            currentIndex: 0,
            duration: Duration.zero,
            playing: false,
            enabled: false,
            onSelectEpisode: (_) async {},
            onError: (_) {},
            child: const SizedBox.expand(
              child: ColoredBox(color: Colors.black),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('windows-hongguo-player-drawer')),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final platform in [TargetPlatform.macOS, TargetPlatform.linux]) {
    testWidgets('$platform short drama keeps the existing desktop player', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      DesktopPlatform.fullscreen.value = false;
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      final player = _Player();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        debugDefaultTargetPlatformOverride = null;
        await tester.binding.setSurfaceSize(null);
        await player.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: VideoPlayerChrome(
            player: player,
            title: '第 1 集',
            seriesTitle: '短剧标题',
            seriesId: 'series-1',
            shortSeries: true,
            episodes: [Chapter(itemId: '1', title: '第 1 集', volumeName: '')],
            currentIndex: 0,
            duration: const Duration(minutes: 2),
            playing: false,
            enabled: false,
            onSelectEpisode: (_) async {},
            onError: (_) {},
            child: const SizedBox.expand(
              child: ColoredBox(color: Colors.black),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('windows-hongguo-player-drawer')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('windows-player-search')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
