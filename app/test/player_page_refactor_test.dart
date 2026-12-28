import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/playlet_comment.dart';
import 'package:fqapp/models/series_detail.dart';
import 'package:fqapp/pages/player_page.dart';
import 'package:fqapp/services/desktop_platform.dart';
import 'package:fqapp/services/episode_source_cache.dart';
import 'package:fqapp/services/player_panel_preferences.dart';
import 'package:fqapp/services/player_preferences.dart';
import 'package:fqapp/services/player_style_config.dart';
import 'package:fqapp/widgets/desktop_video_chrome.dart';
import 'package:fqapp/widgets/player/playlet_danmaku_settings.dart';
import 'package:fqapp/widgets/video_player_chrome.dart';

import 'support/controlled_player.dart';
import 'support/fakes.dart';
import 'support/flutter_test_compat.dart';

class _CountingStreamPlayer extends FakeNativePlayer {
  int positionListeners = 0;
  int playWhenReadyListeners = 0;

  late final StreamController<Duration> _pos =
      StreamController<Duration>.broadcast(onListen: () => positionListeners++);
  late final StreamController<bool> _pwr = StreamController<bool>.broadcast(
    onListen: () => playWhenReadyListeners++,
  );

  @override
  Stream<Duration> get positionStream => _pos.stream;

  @override
  Stream<bool> get playWhenReadyStream => _pwr.stream;

  @override
  Future<void> dispose() async {
    await _pos.close();
    await _pwr.close();
    await super.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const nativePlayerChannel = MethodChannel('fqapp/native_player');
  const windowChannel = MethodChannel('window_manager');
  const screenChannel = MethodChannel(
    'dev.leanflutter.plugins/screen_retriever',
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({'is_fill_screen': false});
    PlayerStyleConfig.instance = const PlayerStyleConfig(
      useNewPlayerBottomStyle: true,
      morePanelStyle: 1,
    );
    PlayerPanelPreferences.setDefaultMute(false);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(nativePlayerChannel, (call) async {
      return null;
    });
    messenger.setMockMethodCallHandler(windowChannel, (call) async {
      switch (call.method) {
        case 'isMaximized':
        case 'isMinimized':
        case 'isFullScreen':
        case 'isAlwaysOnTop':
          return false;
        case 'isVisible':
          return true;
        default:
          return true;
      }
    });
    messenger.setMockMethodCallHandler(screenChannel, (call) async => null);
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    PlayerStyleConfig.instance = PlayerStyleConfig.defaults;
    PlayerPanelPreferences.setDefaultMute(true);
    PlayerPanelPreferences.resetVolumeForTesting();
    DesktopPlatform.instance.resetWindowStateForTest();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(nativePlayerChannel, null);
    messenger.setMockMethodCallHandler(windowChannel, null);
    messenger.setMockMethodCallHandler(screenChannel, null);
  });

  testWidgets(
    'Windows VideoPlayerChrome uses lightweight desktop host without mobile ghost state',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final player = _CountingStreamPlayer()
        ..isPlaying = true
        ..playbackRequested = true;

      await tester.pumpWidget(
        MaterialApp(
          home: VideoPlayerChrome.grouped(
            player: player,
            title: '测试短剧',
            episodes: [Chapter(itemId: 'ep-1', title: '第1集', volumeName: '')],
            currentIndex: 0,
            duration: const Duration(minutes: 2),
            playing: true,
            enabled: true,
            shortSeries: true,
            onSelectEpisode: (_) async {},
            onError: (_) {},
            series: const PlayerSeriesChromeMeta(
              seriesId: 'series-1',
              seriesTitle: '测试短剧',
              synopsis: '简介内容',
            ),
            child: const SizedBox.expand(),
          ),
        ),
      );
      await tester.pump();

      // Only DesktopVideoChrome subscribes to positionStream; no mobile
      // ghost state subscribes to positionStream or playWhenReadyStream.
      expect(player.positionListeners, 1);
      expect(player.playWhenReadyListeners, 0);
      expect(find.byType(DesktopVideoChrome), findsOneWidget);
      expect(find.byType(PageView), findsNothing);

      // Windows keeps playing on window blur (inactive), pauses on hidden, and
      // resumes on return to foreground.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(player.calls, isNot(contains('pause')));

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      expect(player.calls, contains('pause'));

      player.calls.clear();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(player.calls, contains('play'));

      // Route-cover visibility updates DesktopVideoChrome.routeVisible.
      final desktopBefore = tester.widget<DesktopVideoChrome>(
        find.byType(DesktopVideoChrome),
      );
      expect(desktopBefore.routeVisible, isTrue);

      final navigator = Navigator.of(
        tester.element(find.byType(VideoPlayerChrome)),
      );
      unawaited(
        navigator.push<void>(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('覆盖页')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final desktopCovered = tester.widget<DesktopVideoChrome>(
        find.byType(DesktopVideoChrome, skipOffstage: false),
      );
      expect(desktopCovered.routeVisible, isFalse);

      navigator.pop();
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<DesktopVideoChrome>(find.byType(DesktopVideoChrome))
            .routeVisible,
        isTrue,
      );

      // Cleanup before test teardown.
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets('VideoPlayerChrome.grouped forwards all config bundles cleanly', (
    tester,
  ) async {
    final player = FakeNativePlayer();
    final pipMode = ValueNotifier<bool>(false);
    addTearDown(pipMode.dispose);
    const variant = EpisodeVariant(
      name: '1080P',
      url: 'https://cdn.example/1080.mp4',
      keyHex: 'aa',
      height: 1920,
      qualityHeight: 1080,
    );
    const comment = PlayletComment(
      id: 'c-1',
      text: '热评',
      userName: '观众',
      dataType: UgcRelativeType.comment,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: VideoPlayerChrome.grouped(
          player: player,
          title: '剧名',
          episodes: [Chapter(itemId: 'ep-1', title: '第1集', volumeName: '')],
          currentIndex: 0,
          duration: const Duration(minutes: 1),
          playing: false,
          onSelectEpisode: (_) async {},
          onError: (_) {},
          series: const PlayerSeriesChromeMeta(
            seriesId: 's-1',
            seriesTitle: '剧名',
            seriesCover: 'https://cdn.example/c.jpg',
            episodeLabel: '全1集',
            synopsis: '故事梗概',
            seriesStatus: '已完结',
            aiGenerated: true,
          ),
          danmaku: const PlayerDanmakuChromeBinding(
            entries: [comment],
            enabled: false,
            settings: DanmakuSettings(alpha: 180),
          ),
          community: const PlayerCommunityChromeBinding(
            commentCount: 42,
            hotComments: [comment],
          ),
          panel: const PlayerPanelChromeBinding(
            fillScreen: true,
            defaultMute: false,
            qualityVariants: [variant],
            currentQualityUrl: 'https://cdn.example/1080.mp4',
          ),
          style: const PlayerStyleChromeFlags(
            newPlayerBottomStyle: true,
            hasBanner: true,
            padNewBottomStyle: true,
            reverseClearScreen: true,
            landscapeLockEnabled: true,
          ),
          pip: PlayerPipChromeBinding(mode: pipMode, showButton: true),
          child: const SizedBox.expand(),
        ),
      ),
    );
    await tester.pump();

    final chrome = tester.widget<VideoPlayerChrome>(
      find.byType(VideoPlayerChrome),
    );
    expect(chrome.seriesId, 's-1');
    expect(chrome.seriesTitle, '剧名');
    expect(chrome.seriesCover, 'https://cdn.example/c.jpg');
    expect(chrome.episodeLabel, '全1集');
    expect(chrome.synopsis, '故事梗概');
    expect(chrome.seriesStatus, '已完结');
    expect(chrome.aiGenerated, isTrue);
    expect(chrome.danmaku, [comment]);
    expect(chrome.danmakuEnabled, isFalse);
    expect(chrome.danmakuSettings.alpha, 180);
    expect(chrome.commentCount, 42);
    expect(chrome.hotComments, [comment]);
    expect(chrome.fillScreen, isTrue);
    expect(chrome.defaultMute, isFalse);
    expect(chrome.qualityVariants, [variant]);
    expect(chrome.currentQualityUrl, 'https://cdn.example/1080.mp4');
    expect(chrome.hasBanner, isTrue);
    expect(chrome.padNewBottomStyle, isTrue);
    expect(chrome.reverseClearScreen, isTrue);
    expect(chrome.landscapeLockEnabled, isTrue);
    expect(chrome.pictureInPictureMode, pipMode);
    expect(chrome.showPictureInPictureButton, isTrue);
  });

  testWidgets(
    'PlayerPage unified variant switch preserves position, rate, activeIndex, and progress timer',
    (tester) async {
      await PlayerPreferences.savePlaybackRate(1.5);
      final players = <ControlledNativePlayer>[];
      final history = MemoryReaderStore();

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerPage(
            bookId: 'series-variant-1',
            title: '多清晰度测试剧',
            shortSeries: true,
            eps: [Chapter(itemId: 'ep-1', title: '第1集', volumeName: '')],
            startIndex: 0,
            historyStore: history,
            seriesLoader: (_) async => SeriesDetail.empty,
            hotCommentsLoader: (_, _) async => const PlayletCommentPage(),
            danmakuFetcher: (_) async => const PlayletCommentPage(),
            contentLoader: (_) async => {
              'data': {
                'video_url': 'https://cdn.example/1080.mp4',
                'key_hex': 'aa',
                'variants': [
                  {
                    'name': '1080P',
                    'height': 1920,
                    'quality_height': 1080,
                    'url': 'https://cdn.example/1080.mp4',
                    'key_hex': 'aa',
                  },
                  {
                    'name': '720P',
                    'height': 1280,
                    'quality_height': 720,
                    'url': 'https://cdn.example/720.mp4',
                    'key_hex': 'bb',
                  },
                ],
              },
            },
            playerFactory: () {
              final p = ControlledNativePlayer()
                ..totalDuration = const Duration(minutes: 2);
              players.add(p);
              return p;
            },
          ),
        ),
      );
      // 首播链路（create → 读倍速偏好 → setRate/setVolume → 等翻页）全走完，
      // `_initVideo` 才会复位；在那之前 `_switchVariant` 会被守卫直接挡掉。
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        if (players.isNotEmpty &&
            tester
                .widget<VideoPlayerChrome>(find.byType(VideoPlayerChrome))
                .enabled) {
          break;
        }
      }
      expect(players, hasLength(1));
      players.first.emitPosition(const Duration(seconds: 42));
      await tester.pump();

      final chromeBefore = tester.widget<VideoPlayerChrome>(
        find.byType(VideoPlayerChrome),
      );
      expect(chromeBefore.enabled, isTrue);
      expect(chromeBefore.onQualitySelected, isNotNull);
      chromeBefore.onQualitySelected!(chromeBefore.qualityVariants[1]);
      // 旧播放器的订阅取消要等真实事件循环（与 player_page_loading_test 的
      // `_flush` 一致），纯 pump 推不动 `_teardownPlayer` 的释放队列。
      for (var i = 0; i < 40; i++) {
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(milliseconds: 16));
        if (players.length >= 2 && players[1].calls.contains('play')) break;
      }

      expect(players, hasLength(2));
      expect(players[0].disposed, isTrue);
      expect(players[1].createdStartMs, [42000]);
      expect(players[1].calls, contains('create:https://cdn.example/720.mp4'));
      expect(players[1].calls, contains('rate:1.5'));
      expect(players[1].calls, contains('play'));

      final chromeAfter = tester.widget<VideoPlayerChrome>(
        find.byType(VideoPlayerChrome),
      );
      expect(chromeAfter.playingIndex, 0);
      expect(chromeAfter.enabled, isTrue);
      expect(chromeAfter.currentQualityUrl, 'https://cdn.example/720.mp4');

      // Advance 5 seconds to verify periodic progress persistence resumed after
      // variant switch.
      players[1].emitPosition(const Duration(seconds: 47));
      await tester.pump(const Duration(seconds: 5));
      await tester.pump();
      expect(history.entry?['position'], closeTo(47.0, 0.1));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );
}
