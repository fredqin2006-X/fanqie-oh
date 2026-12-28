import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart' show RenderAnimatedOpacity;
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/playlet_comment.dart';
import 'package:fqapp/models/series_detail.dart';
import 'package:fqapp/pages/player_page.dart';
import 'package:fqapp/services/desktop_platform.dart';
import 'package:fqapp/services/pip_service.dart';
import 'package:fqapp/services/player_style_config.dart';
import 'package:fqapp/widgets/video_player_chrome.dart';

import 'support/controlled_player.dart';
import 'support/fakes.dart';
import 'support/flutter_test_compat.dart';

/// 官方短剧恒连播（`aq3/a.java:338-356`：一集播完自动下一集，**最后一集
/// 播完=暂停**），没有任何「自动连播」开关——⋮ 更多面板里也没有
/// （`ShortSeriesMorePanelDialogV2`：倍速/清晰度/小窗/默认静音/满屏/发评）。
/// 旧的本地开关与「播完底条」已按对照文档 §27 删除。
void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    // 面板交互用例钉住深色分支（play_control_panel_style_v681.style=1）：
    // 药丸拖选/取消行是深色面板独有的交互，浅色分支另有用例覆盖。
    PlayerStyleConfig.instance = const PlayerStyleConfig(
      useNewPlayerBottomStyle: true,
      morePanelStyle: 1,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('fqapp/native_player'),
          (_) async => null,
        );
  });

  tearDown(() {
    PlayerStyleConfig.instance = PlayerStyleConfig.defaults;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('fqapp/native_player'),
          null,
        );
  });

  for (final platform in [
    TargetPlatform.android,
    TargetPlatform.iOS,
    TargetPlatform.windows,
  ]) {
    testWidgets('fullscreen handoff keeps hidden controls on $platform', (
      tester,
    ) async {
      final windows = platform == TargetPlatform.windows;
      if (platform == TargetPlatform.iOS) {
        const events = MethodChannel('fqapp/audio_session/events');
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(events, (_) async => null);
        addTearDown(() => messenger.setMockMethodCallHandler(events, null));
      }
      debugDefaultTargetPlatformOverride = platform;
      DesktopPlatform.fullscreen.value = windows;
      addTearDown(() {
        DesktopPlatform.fullscreen.value = false;
        debugDefaultTargetPlatformOverride = null;
      });
      final startNext = Completer<void>();
      addTearDown(() {
        if (!startNext.isCompleted) startNext.complete();
      });
      final session = _Session(fullscreen: true, secondPlayGate: startNext);
      await _mount(tester, session);
      await _waitForPlaying(tester, 0);
      final controls = windows
          ? find.byTooltip('播放 / 暂停（空格）').hitTestable()
          : find.byKey(const ValueKey('landscape-controls-layer'));
      expect(controls, findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(milliseconds: 200));
      void checkHidden() {
        expect(controls, findsNothing);
        if (!windows) return;
        final fade = find
            .ancestor(
              of: find.byTooltip('播放 / 暂停（空格）'),
              matching: find.byType(AnimatedOpacity),
            )
            .first;
        expect(tester.widget<AnimatedOpacity>(fade).opacity, 0);
        expect(
          tester.renderObject<RenderAnimatedOpacity>(fade).opacity.value,
          0,
        );
      }

      checkHidden();

      final first = session.players.first;
      first.emitBuffering(true);
      first.isPlaying = false;
      first.playingEvents.add(false);
      await tester.pump();
      checkHidden();
      final released = first.releaseGate = Completer<void>();
      addTearDown(() {
        if (!released.isCompleted) released.complete();
      });
      first.emitCompleted();
      await _flush(tester, onFrame: checkHidden);
      expect(_chrome(tester).enabled, isFalse);
      released.complete();
      await _waitForPlaying(
        tester,
        1,
        onFrame: () {
          checkHidden();
          if (!startNext.isCompleted &&
              session.players.length == 2 &&
              session.players.last.playWhenReady) {
            expect(_chrome(tester).playing, isFalse);
            startNext.complete();
          }
        },
      );
      expect(startNext.isCompleted, isTrue);

      final second = session.players.last;
      second.isPlaying = false;
      second.playingEvents.add(false);
      await tester.pump();
      await second.pause();
      await _flush(tester);
      expect(controls, findsOneWidget, reason: 'pause during buffering');
      await second.play();
      await _flush(tester);
      await tester.pump(const Duration(seconds: 4));
      expect(controls, findsNothing);
      unawaited(_chrome(tester).onSelectEpisode(2));
      await _waitForPlaying(tester, 2);
      expect(controls, findsOneWidget, reason: 'manual selection');
      await tester.pump(const Duration(seconds: 4));
      expect(controls, findsNothing);
      session.players.last.emitCompleted();
      await _flush(tester);
      expect(controls, findsOneWidget, reason: 'end of series');
      await _unmount(tester);
    });
  }

  testWidgets(
    'Windows fullscreen keeps keyboard controls visible until mouse use',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      DesktopPlatform.fullscreen.value = true;
      addTearDown(() {
        DesktopPlatform.fullscreen.value = false;
        debugDefaultTargetPlatformOverride = null;
      });
      await _mount(tester, _Session(fullscreen: true));
      await _waitForPlaying(tester, 0);
      final next = find.byTooltip('下一集');
      final icon = find.descendant(
        of: next,
        matching: find.byIcon(Icons.chevron_right),
      );
      FocusNode nextFocus() => Focus.of(tester.element(icon));
      Future<void> idle() async {
        await tester.pump(const Duration(seconds: 4));
        await tester.pump(const Duration(milliseconds: 200));
      }

      await idle();
      expect(next.hitTestable(), findsNothing);
      expect(nextFocus().canRequestFocus, isFalse);
      for (var i = 0; i < 8 && !nextFocus().hasFocus; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(next.hitTestable(), findsOneWidget);
      }
      expect(nextFocus().hasFocus, isTrue);
      await idle();
      expect(next.hitTestable(), findsOneWidget);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(120, 120));
      addTearDown(mouse.removePointer);
      await mouse.moveTo(const Offset(150, 150));
      await idle();
      expect(next.hitTestable(), findsNothing);
      expect(nextFocus().hasFocus, isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _flush(tester);
      expect(_chrome(tester).currentIndex, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await _flush(tester);
      await idle();
      expect(_chrome(tester).playing, isFalse);
      expect(next.hitTestable(), findsOneWidget);
    },
  );

  testWidgets('automatic next episode remains enabled by default', (
    tester,
  ) async {
    final session = _Session();
    await _mount(tester, session);
    final first = session.players.single;
    first.emitCompleted();
    first.emitCompleted();
    await _flush(tester);
    expect(_chrome(tester).currentIndex, 1);
    expect(session.players, hasLength(2));
    expect(
      session.players.last.calls.where((call) => call == 'play'),
      hasLength(1),
    );
    await _unmount(tester);
  });

  testWidgets('portrait fullscreen keeps the timeline hidden until a tap', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final orientations = <List<Object?>>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemChrome.setPreferredOrientations') {
          orientations.add(call.arguments as List<Object?>);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final session = _Session(portraitSeries: true);
    await _mount(tester, session);
    await _waitForPlaying(tester, 0);
    orientations.clear();
    await tester.tap(find.byKey(const ValueKey('player-fullscreen-pill')));
    await _flush(tester);
    expect(orientations.last, ['DeviceOrientation.portraitUp']);
    final timeline = find.byKey(const ValueKey('video-seek-layer'));
    expect(timeline, findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    expect(timeline, findsNothing);
    session.players.first.emitCompleted();
    await _waitForPlaying(tester, 1);
    expect(orientations, everyElement(['DeviceOrientation.portraitUp']));
    expect(timeline, findsNothing);
    await tester.tapAt(const Offset(200, 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(timeline, findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    session.players.last.errors.add(StateError('stream stopped'));
    await _flush(tester);
    expect(find.byKey(const ValueKey('player-error')), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
  });

  testWidgets('a stale saved stop-at-end preference is ignored', (
    tester,
  ) async {
    // 开关删掉后，老版本存下的「不连播」必须失效——否则那些用户会被卡在
    // 「永远不连播」且没有任何入口改回来。
    SharedPreferences.setMockInitialValues({'player_auto_advance': false});
    final session = _Session();
    await _mount(tester, session);
    final first = session.players.single;
    first.emitCompleted();
    await _flush(tester);
    expect(_chrome(tester).currentIndex, 1);
    expect(session.players, hasLength(2));
    await _unmount(tester);
  });

  testWidgets('the last episode pauses at the end instead of looping', (
    tester,
  ) async {
    final session = _Session();
    await _mount(tester, session);
    await _tapNext(tester);
    await _tapNext(tester);
    expect(_chrome(tester).currentIndex, 2);
    final last = session.players.last;
    await last.pause();
    last.emitCompleted();
    await _flush(tester);
    expect(_chrome(tester).currentIndex, 2);
    expect(session.players, hasLength(3));
    expect(session.store.entry?['position'], 120);
    expect(find.byTooltip('播放'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets(
    'the more panel offers exactly one rate entry, no auto-advance row',
    (tester) async {
      final session = _Session();
      await _mount(tester, session);
      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      // 倍速入口全页只有一处：底栏显示当前档时点它直接开档位弹层，面板里就
      // 不再放倍速行；底栏没有当前档（catalog 形态）时反过来。
      final entries =
          find.byKey(const ValueKey('player-rate-text')).evaluate().length +
          find.byKey(const ValueKey('player-more-rate-row')).evaluate().length;
      expect(entries, 1, reason: '倍速入口要么在底栏、要么在面板，只能有一个');
      expect(find.byKey(const ValueKey('player-auto-advance')), findsNothing);
      expect(find.text('自动连播'), findsNothing);
      await _unmount(tester);
    },
  );

  testWidgets('completion waits for an in-flight paging gesture to settle', (
    tester,
  ) async {
    final session = _Session();
    await _mount(tester, session);
    _chrome(tester).onPagingChanged!(true);
    session.players.single.emitCompleted();
    _chrome(tester).onPagingChanged!(false);
    await _flush(tester);
    expect(_chrome(tester).currentIndex, 1);
    expect(session.players, hasLength(2));
    await _unmount(tester);
  });

  testWidgets('play at the end of the last episode restarts it from zero', (
    tester,
  ) async {
    final session = _Session();
    await _mount(tester, session);
    await _tapNext(tester);
    await _tapNext(tester);
    final last = session.players.last;
    await last.pause();
    last.emitCompleted();
    await _flush(tester);
    last.calls.clear();
    await tester.tap(find.byTooltip('播放'));
    await _flush(tester);
    expect(last.calls, containsAllInOrder(['seek:0ms', 'play']));
    expect(last.position, Duration.zero);
    expect(session.players, hasLength(3));
    await _unmount(tester);
  });

  testWidgets(
    'backgrounding during a pending restart cannot start playback later',
    (tester) async {
      final session = _Session();
      await _mount(tester, session);
      await _tapNext(tester);
      await _tapNext(tester);
      final last = session.players.last;
      await last.pause();
      last.emitCompleted();
      await _flush(tester);
      final seek = Completer<void>();
      last.seekGate = seek;
      last.calls.clear();
      try {
        await tester.tap(find.byTooltip('播放'));
        await tester.pump();
        expect(last.calls, contains('seek:0ms'));
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        seek.complete();
        await _flush(tester);
        expect(last.calls, isNot(contains('play')));
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await _flush(tester);
        expect(last.calls, isNot(contains('play')));
      } finally {
        if (!seek.isCompleted) seek.complete();
        await _unmount(tester);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      }
    },
  );
  group('Android PiP auto-play', () {
    const pipChannel = MethodChannel('app/pip');

    Future<void> enterPip(WidgetTester tester, bool value) async {
      await PipService.instance.handlePlatformCall(
        MethodCall('changed', value),
      );
      await tester.pump();
    }

    void preparePip(WidgetTester tester) {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        pipChannel,
        (call) async => true,
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await _flush(tester);
        PipService.instance.resetForTesting();
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          pipChannel,
          null,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        debugDefaultTargetPlatformOverride = null;
      });
    }

    testWidgets('episode completion in PiP starts the next episode', (
      tester,
    ) async {
      preparePip(tester);
      final session = _Session();
      await _mount(tester, session);
      final first = session.players.single;
      expect(first.isPlaying, isTrue);
      await enterPip(tester, true);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await _flush(tester);
      first.emitCompleted();
      await _flush(tester);
      expect(_chrome(tester).currentIndex, 1);
      expect(session.players, hasLength(2));
      final next = session.players.last;
      expect(next.calls, contains('play'));
      expect(next.isPlaying, isTrue);
      // Leaving PiP keeps the episode playing without a duplicate play().
      final plays = next.calls.where((call) => call == 'play').length;
      await enterPip(tester, false);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _flush(tester);
      expect(next.isPlaying, isTrue);
      expect(next.calls.where((call) => call == 'play').length, plays);
    });

    testWidgets('PiP flag arriving after completion still resumes autoplay', (
      tester,
    ) async {
      preparePip(tester);
      final session = _Session();
      await _mount(tester, session);
      final first = session.players.single;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await _flush(tester);
      first.emitCompleted();
      await _flush(tester);
      expect(session.players, hasLength(2));
      final next = session.players.last;
      expect(next.calls, isNot(contains('play')));
      expect(next.isPlaying, isFalse);
      await enterPip(tester, true);
      await _flush(tester);
      expect(next.calls, contains('play'));
      expect(next.isPlaying, isTrue);
    });

    testWidgets('paused in PiP also keeps auto-play working', (tester) async {
      preparePip(tester);
      final session = _Session();
      await _mount(tester, session);
      final first = session.players.single;
      await enterPip(tester, true);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await _flush(tester);
      first.emitCompleted();
      await _flush(tester);
      expect(session.players, hasLength(2));
      expect(session.players.last.calls, contains('play'));
      expect(session.players.last.isPlaying, isTrue);
    });

    testWidgets('background without PiP still defers autoplay until resumed', (
      tester,
    ) async {
      preparePip(tester);
      final session = _Session();
      await _mount(tester, session);
      final first = session.players.single;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await _flush(tester);
      first.emitCompleted();
      await _flush(tester);
      expect(session.players, hasLength(2));
      final next = session.players.last;
      expect(next.calls, isNot(contains('play')));
      expect(next.isPlaying, isFalse);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _flush(tester);
      expect(next.calls, contains('play'));
      expect(next.isPlaying, isTrue);
    });

    testWidgets('the last episode still stops at its end in PiP', (
      tester,
    ) async {
      preparePip(tester);
      final session = _Session();
      await _mount(tester, session);
      await _tapNext(tester);
      await _tapNext(tester);
      expect(_chrome(tester).currentIndex, 2);
      final last = session.players.last;
      await last.pause();
      await enterPip(tester, true);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await _flush(tester);
      last.calls.clear();
      last.emitCompleted();
      await _flush(tester);
      expect(_chrome(tester).currentIndex, 2);
      expect(session.players, hasLength(3));
      expect(last.calls, isNot(contains('play')));
    });
  });
}

VideoPlayerChrome _chrome(WidgetTester tester) =>
    tester.widget<VideoPlayerChrome>(find.byType(VideoPlayerChrome));

Future<void> _waitForPlaying(
  WidgetTester tester,
  int index, {
  VoidCallback? onFrame,
}) async {
  // Decoder release and stream cancellation may finish on the real event loop.
  for (var i = 0; i < 40; i++) {
    onFrame?.call();
    final chrome = _chrome(tester);
    if (chrome.currentIndex == index && chrome.enabled && chrome.playing) {
      return;
    }
    await tester.pump(const Duration(milliseconds: 25));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
  fail('Episode $index did not start');
}

/// 切集后新播放器要等创建+首帧，`_ready` 才为真、运输条才挂载；直接 tap 会在
/// 加载窗口里找不到按钮。
Future<void> _tapNext(WidgetTester tester) async {
  for (var i = 0; i < 40; i++) {
    if (find.byTooltip('下一集').evaluate().isNotEmpty) break;
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
  await tester.tap(find.byTooltip('下一集'));
  await _flush(tester);
}

Future<void> _flush(WidgetTester tester, {VoidCallback? onFrame}) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    onFrame?.call();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
  await tester.pump();
  onFrame?.call();
}

Future<void> _mount(WidgetTester tester, _Session session) async {
  await tester.binding.setSurfaceSize(
    session.fullscreen ? const Size(900, 420) : const Size(400, 800),
  );
  addTearDown(() async {
    await _unmount(tester);
    await tester.binding.setSurfaceSize(null);
  });
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.pumpWidget(session.app());
  await _flush(tester);
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await _flush(tester);
}

class _Session {
  _Session({
    this.fullscreen = false,
    this.portraitSeries = false,
    this.secondPlayGate,
  });
  final bool fullscreen;
  final bool portraitSeries;
  final Completer<void>? secondPlayGate;
  final players = <ControlledNativePlayer>[];
  final store = MemoryReaderStore();

  Widget app() => MaterialApp(
    home: PlayerPage(
      bookId: 'series-controls',
      title: '测试短剧',
      shortSeries: fullscreen || portraitSeries,
      openFullScreen: fullscreen,
      initialSeriesDetail: SeriesDetail.empty,
      danmakuFetcher: (_) async => const PlayletCommentPage(),
      hotCommentsLoader: (_, _) async => const PlayletCommentPage(),
      eps: List.generate(
        3,
        (index) => Chapter(
          itemId: '$index',
          title: '第 ${index + 1} 集',
          volumeName: '',
        ),
      ),
      startIndex: 0,
      historyStore: store,
      contentLoader: (episode) async => {
        'video_url': 'https://example.invalid/${episode.itemId}.mp4',
      },
      playerFactory: () {
        final player = ControlledNativePlayer(
          playGate: players.length == 1 ? secondPlayGate : null,
        );
        if (portraitSeries) {
          player.width = 1080;
          player.height = 1920;
        }
        players.add(player);
        return player;
      },
    ),
  );
}
