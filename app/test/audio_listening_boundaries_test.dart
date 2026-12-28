import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/chapter_media.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/audio_page.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/desktop_platform.dart';
import 'package:fqapp/services/listening_session.dart';
import 'package:fqapp/services/native_player.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/widgets/audio/audio_control_rows.dart';

import 'support/controlled_player.dart';
import 'support/flutter_test_compat.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AudioPreferences.instance.resetForTest();
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    ListeningSession.instance.clear();
  });

  testWidgets(
    'Android audiobook lock-screen seek updates the paused chapter at its saved speed',
    (tester) async {
      const channel = MethodChannel('fqapp/native_player');
      final messenger = tester.binding.defaultBinaryMessenger;
      final updates = <Map>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'startListenForeground') {
          updates.add(call.arguments as Map);
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final player = ControlledNativePlayer();
      await _mount(tester, player: player, savedRate: 1.5);
      player.emitDuration(const Duration(minutes: 10));
      await _flush(tester);
      final active = updates.last;
      expect(active['playing'], isTrue);
      expect(active['durationMs'], 600000);
      expect(active['seekSupported'], isTrue);
      await PlatformChannels.notify(channel.name, 'onNotificationAction', {
        'action': 'pause',
      });
      await _flush(tester);
      expect(updates.last['playing'], isFalse);
      await PlatformChannels.notify(channel.name, 'onNotificationAction', {
        'action': 'seekTo',
        'owner': active['owner'],
        'chapterId': active['chapterId'],
        'positionMs': 180000,
      });
      await _flush(tester);
      expect(player.calls, contains('seek:180000ms'));
      expect(updates.last['episode'], '第一章');
      expect(updates.last['positionMs'], 180000);
      expect(updates.last['speed'], 1.5);
      expect(updates.last['playing'], isFalse);
      // A second media page took the controls and then closed. Resume the
      // existing book from its own UI, without constructing a new controller.
      final other = NativePlayer.allocateRemoteOwner();
      NativePlayer.setRemoteCommandHandler(owner: other);
      NativePlayer.clearRemoteCommandHandler(owner: other);
      updates.clear();
      await tester.tap(find.byKey(const Key('audio_play')));
      await _flush(tester);
      expect(player.isPlaying, isTrue);
      expect(NativePlayer.ownsRemoteOwner(active['owner'] as String), isTrue);
      expect(updates.last['playing'], isTrue);
      expect(updates.last['owner'], active['owner']);
      await PlatformChannels.notify(channel.name, 'onNotificationAction', {
        'action': 'pause',
      });
      await _flush(tester);
      expect(player.isPlaying, isFalse);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  for (final savedRate in <double?>[null, 1.25]) {
    for (final initialRate in <double?>[null, 2.5]) {
      testWidgets(
        'default rate honors history=$savedRate and explicit=$initialRate',
        (tester) async {
          await AudioPreferences.instance.setDefaultRate(1.75);
          final player = ControlledNativePlayer();
          await _mount(
            tester,
            player: player,
            savedRate: savedRate,
            initialRate: initialRate,
          );
          final expected = initialRate ?? savedRate ?? 1.75;
          expect(player.calls, contains('rate:$expected'));
          expect(
            player.calls.indexOf('rate:$expected'),
            lessThan(player.calls.indexOf('play')),
          );
          await AudioPreferences.instance.setDefaultRate(2);
          await _flush(tester);
          expect(player.calls, isNot(contains('rate:2.0')));
        },
      );
    }
  }

  testWidgets(
    'boss-key continue mode overrides ordinary background audio off',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        await AudioPreferences.instance.setBackgroundPlayback(false);
        DesktopPlatform.bossKeyKeepsPlayback = true;
        final player = ControlledNativePlayer();
        await _mount(
          tester,
          player: player,
          surfaceSize: const Size(1280, 800),
        );
        expect(find.text('章节目录'), findsOneWidget);
        expect(find.text('同步字幕'), findsOneWidget);
        expect(find.byType(TabBar), findsOneWidget);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await _flush(tester);
        expect(player.isPlaying, isTrue);
        DesktopPlatform.bossKeyKeepsPlayback = false;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await _flush(tester);
        expect(player.isPlaying, isFalse);
      } finally {
        DesktopPlatform.bossKeyKeepsPlayback = false;
        debugDefaultTargetPlatformOverride = null;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.binding.setSurfaceSize(null);
      }
    },
  );

  for (final autoAdvance in [false, true]) {
    testWidgets(
      'completion leaves the listening session paused with autoAdvance=$autoAdvance',
      (tester) async {
        final player = _NativeEndingPlayer();
        await _mount(
          tester,
          player: player,
          startIndex: autoAdvance ? 1 : 0,
          autoAdvance: autoAdvance,
        );
        expect(ListeningSession.instance.playing, isTrue);
        player.endPlayback();
        await _flush(tester);
        expect(player.isPlaying, isFalse);
        expect(ListeningSession.instance.playing, isFalse);
        // autoAdvance=true 时从末章起播：官方 `v7` 对末章给的是书末提示，
        // 其余情况才是「本章已播完」。
        expect(
          find.text(autoAdvance ? '已播完最新章节，去听听其它内容吧' : '本章已播完'),
          findsOneWidget,
        );
      },
    );
  }

  testWidgets(
    'automatic next does not publish playback while its source waits',
    (tester) async {
      final player = _NativeEndingPlayer();
      final next = Completer<AudioSource>();
      addTearDown(() {
        if (!next.isCompleted) next.complete(_source('2'));
      });
      await _mount(tester, player: player, nextSource: next.future);
      expect(
        ListeningSession.instance.matches('boundary-book', '1'),
        isTrue,
        reason:
            '${player.calls}; '
            '${ListeningSession.instance.bookId}/'
            '${ListeningSession.instance.chapterId}/'
            '${ListeningSession.instance.playing}',
      );
      player.endPlayback();
      await _flush(tester);
      expect(player.disposed, isTrue);
      expect(ListeningSession.instance.playing, isFalse);
      next.complete(_source('2'));
      await _flush(tester);
      expect(ListeningSession.instance.matches('boundary-book', '2'), isTrue);
    },
  );

  testWidgets('stopping near the end does not synthesize completion', (
    tester,
  ) async {
    final player = _NativeEndingPlayer();
    await _mount(tester, player: player);
    player.emitDuration(const Duration(seconds: 554));
    player.emitPosition(const Duration(seconds: 553));
    player.isPlaying = false;
    player.playingEvents.add(false);
    await _flush(tester);
    await tester.pump(const Duration(seconds: 5));
    await _flush(tester);
    expect(player.disposed, isFalse);
    expect(find.byKey(const Key('audio_advance_banner')), findsNothing);
    expect(find.text('播放出错，请稍后重试'), findsNothing);
    expect(ListeningSession.instance.chapterId, '1');
    expect(ListeningSession.instance.playing, isFalse);
    expect(ListeningSession.instance.completed, isFalse);
  });

  for (final completed in [false, true]) {
    testWidgets(
      'native error at chapter end stays visible (completed=$completed)',
      (tester) async {
        final player = _NativeEndingPlayer();
        final requests = <String>[];
        await _mount(tester, player: player, sourceRequests: requests);
        player.emitDuration(const Duration(seconds: 554));
        player.emitPosition(const Duration(seconds: 553));
        if (completed) player.endPlayback();
        player.errors.add(
          const NativePlaybackException('Playback failed', errorCode: 2001),
        );
        await _flush(tester);
        expect(find.text('播放出错，请稍后重试'), findsOneWidget);
        expect(find.byKey(const Key('audio_advance_banner')), findsNothing);
        await tester.pump(const Duration(seconds: 5));
        await _flush(tester);
        expect(find.text('播放出错，请稍后重试'), findsOneWidget);
        expect(ListeningSession.instance.playing, isFalse);
        expect(player.disposed, isTrue);
        expect(requests, ['1']);
      },
    );
  }

  testWidgets('seek preview keeps the current chapter before release', (
    tester,
  ) async {
    final player = _NativeEndingPlayer();
    final requests = <String>[];
    await _mount(tester, player: player, sourceRequests: requests);
    player.emitDuration(const Duration(minutes: 1));
    await _flush(tester);
    final row = tester.widget<AudioTimeSeekRow>(find.byType(AudioTimeSeekRow));
    row.onChanged!(30000);
    await _flush(tester);
    expect(find.byKey(const Key('audio_advance_banner')), findsNothing);
    await tester.pump(const Duration(seconds: 5));
    await _flush(tester);
    row.onChangeEnd!(30000);
    await _flush(tester);
    expect(player.disposed, isFalse);
    expect(requests, ['1']);
    expect(ListeningSession.instance.chapterId, '1');
  });

  for (final background in [false, true]) {
    testWidgets('chapter completion respects background playback=$background', (
      tester,
    ) async {
      await AudioPreferences.instance.setBackgroundPlayback(background);
      final player = _NativeEndingPlayer();
      final requests = <String>[];
      await _mount(tester, player: player, sourceRequests: requests);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await _flush(tester);
      player.endPlayback();
      await _flush(tester);
      await tester.pump(const Duration(seconds: 5));
      await _flush(tester);
      expect(requests, background ? ['1', '2'] : ['1']);
      expect(ListeningSession.instance.chapterId, background ? '2' : '1');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _flush(tester);
      expect(find.byKey(const Key('audio_advance_banner')), findsNothing);
    });
  }

  testWidgets(
    'Linux lock and suspend preserve the pending playback resume',
    (tester) async {
      final session = DesktopSystemSession.instance;
      addTearDown(() {
        session.accept({'type': 'locked', 'value': false});
        session.accept({'type': 'suspend', 'value': false});
      });
      final player = _NativeEndingPlayer();
      final requests = <String>[];
      await _mount(
        tester,
        player: player,
        sourceRequests: requests,
        surfaceSize: const Size(1000, 800),
      );
      await AudioPreferences.instance.setBackgroundPlayback(false);
      expect(player.isPlaying, isTrue);
      session.accept({'type': 'locked', 'value': true});
      await _flush(tester);
      expect(player.isPlaying, isFalse);
      session.accept({'type': 'suspend', 'value': true});
      await _flush(tester);
      expect(player.isPlaying, isFalse);
      session.accept({'type': 'suspend', 'value': false});
      await _flush(tester);
      expect(player.isPlaying, isFalse);
      session.accept({'type': 'locked', 'value': false});
      await _flush(tester);
      expect(player.isPlaying, isTrue);
      expect(player.disposed, isFalse);
      expect(requests, ['1']);
    },
    variant: TargetPlatformVariant({TargetPlatform.linux}),
  );

  testWidgets(
    'Linux should stay paused after sleep timer expiry while locked',
    (tester) async {
      final session = DesktopSystemSession.instance;
      addTearDown(() {
        session.accept({'type': 'locked', 'value': false});
        session.accept({'type': 'suspend', 'value': false});
      });
      final player = _NativeEndingPlayer();
      final requests = <String>[];
      await _mount(
        tester,
        player: player,
        sourceRequests: requests,
        surfaceSize: const Size(1000, 800),
      );
      await AudioPreferences.instance.setBackgroundPlayback(false);
      expect(player.isPlaying, isTrue);
      await tester.tap(find.byTooltip('定时'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('自定义时长'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('sleep_custom_value')),
        '1',
      );
      await tester.pump();
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      session.accept({'type': 'locked', 'value': true});
      await _flush(tester);
      expect(player.isPlaying, isFalse);
      await tester.pump(const Duration(minutes: 1, seconds: 1));
      await _flush(tester);
      session.accept({'type': 'suspend', 'value': true});
      await _flush(tester);
      expect(player.isPlaying, isFalse);
      session.accept({'type': 'suspend', 'value': false});
      await _flush(tester);
      expect(player.isPlaying, isFalse);
      session.accept({'type': 'locked', 'value': false});
      await _flush(tester);
      expect(player.isPlaying, isFalse);
      expect(player.disposed, isFalse);
      expect(requests, ['1']);
    },
    variant: TargetPlatformVariant({TargetPlatform.linux}),
  );

  testWidgets('closing while the next source is loading prevents playback', (
    tester,
  ) async {
    final player = _NativeEndingPlayer();
    final next = Completer<AudioSource>();
    final requests = <String>[];
    await _mount(
      tester,
      player: player,
      nextSource: next.future,
      sourceRequests: requests,
    );
    player.endPlayback();
    await _flush(tester);
    expect(requests, ['1', '2']);
    await tester.pumpWidget(const SizedBox.shrink());
    next.complete(_source('2'));
    await _flush(tester);
    expect(player.disposed, isTrue);
    expect(ListeningSession.instance.playing, isFalse);
  });

  testWidgets('next source failure stays on the failed next chapter', (
    tester,
  ) async {
    final player = _NativeEndingPlayer();
    final next = Completer<AudioSource>();
    final requests = <String>[];
    await _mount(
      tester,
      player: player,
      nextSource: next.future,
      sourceRequests: requests,
    );
    player.endPlayback();
    await _flush(tester);
    await tester.pump(const Duration(seconds: 3));
    await _flush(tester);
    next.completeError(StateError('next chapter source unavailable'));
    await _flush(tester);
    expect(find.text('播放出错，请稍后重试'), findsOneWidget);
    expect(player.disposed, isTrue);
    await tester.pump(const Duration(seconds: 5));
    await _flush(tester);
    expect(find.text('播放出错，请稍后重试'), findsOneWidget);
    expect(ListeningSession.instance.playing, isFalse);
    expect(requests, ['1', '2', '2']);
  });

  Future<void> pickTimer(WidgetTester tester, String label) async {
    await tester.tap(find.byKey(const Key('audio_sleep')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'two chapters includes the current one and stops before the third',
    (tester) async {
      final first = _NativeEndingPlayer();
      final second = _NativeEndingPlayer();
      final requests = <String>[];
      await _mount(
        tester,
        player: first,
        secondPlayer: second,
        includeThird: true,
        sourceRequests: requests,
      );
      await pickTimer(tester, '听完 2 章');
      expect(find.text('剩2章'), findsOneWidget);
      first.endPlayback();
      await _flush(tester);
      expect(second.isPlaying, isTrue);
      expect(find.text('剩余本章'), findsOneWidget);
      second.endPlayback();
      await _flush(tester);
      expect(requests, ['1', '2']);
      expect(ListeningSession.instance.chapterId, '2');
      expect(ListeningSession.instance.playing, isFalse);
      expect(find.text('剩余本章'), findsNothing);
      expect(find.text('定时'), findsOneWidget);
    },
  );

  testWidgets(
    'manual skip preserves custom chapter count and book end clears it',
    (tester) async {
      final first = _NativeEndingPlayer();
      final second = _NativeEndingPlayer();
      await _mount(tester, player: first, secondPlayer: second);
      await pickTimer(tester, '自定义章数');
      final field = find.byKey(const ValueKey('sleep_custom_value'));
      await tester.enterText(field, '1000');
      await tester.pump();
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '确定'))
            .onPressed,
        isNull,
      );
      await tester.enterText(field, '6');
      await tester.pump();
      await tester.tap(find.byTooltip('增加一章'));
      await tester.pump();
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(find.text('剩7章'), findsOneWidget);
      await tester.tap(find.byTooltip('下一章'));
      await _flush(tester);
      expect(second.isPlaying, isTrue);
      expect(find.text('剩7章'), findsOneWidget);
      second.endPlayback();
      await _flush(tester);
      expect(find.text('定时'), findsOneWidget);
    },
  );

  testWidgets('multi-chapter timer leaves disabled auto advance off', (
    tester,
  ) async {
    final player = _NativeEndingPlayer();
    await _mount(tester, player: player, autoAdvance: false);
    await pickTimer(tester, '听完 3 章');
    player.endPlayback();
    await _flush(tester);
    expect(ListeningSession.instance.chapterId, '1');
    expect(ListeningSession.instance.playing, isFalse);
    expect(find.text('剩2章'), findsOneWidget);
  });

  testWidgets(
    'custom minutes survive chapter switch and cancelled edit, then expire once',
    (tester) async {
      final first = _NativeEndingPlayer();
      final second = _NativeEndingPlayer();
      await _mount(tester, player: first, secondPlayer: second);
      await pickTimer(tester, '自定义时长');
      final field = find.byKey(const ValueKey('sleep_custom_value'));
      for (final invalid in ['', '0', '1441']) {
        await tester.enterText(field, invalid);
        await tester.pump();
        expect(find.text('请输入 1–1440 分钟'), findsOneWidget);
      }
      await tester.enterText(field, '7');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(minutes: 3));
      first.endPlayback();
      await _flush(tester);
      expect(second.isPlaying, isTrue);
      await pickTimer(tester, '7 分钟后');
      expect(tester.widget<TextField>(field).controller!.text, '7');
      await tester.enterText(field, '45');
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('7 分钟后'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(second.isPlaying, isTrue);
      await tester.pump(const Duration(minutes: 4));
      await _flush(tester);
      expect(second.isPlaying, isFalse);
      expect(find.text('定时'), findsOneWidget);
    },
  );

  testWidgets(
    'changing to chapters cancels the old countdown and off clears both',
    (tester) async {
      final player = _NativeEndingPlayer();
      await _mount(tester, player: player);
      await pickTimer(tester, '15 分钟后');
      await pickTimer(tester, '听完 2 章');
      await tester.pump(const Duration(minutes: 16));
      expect(player.isPlaying, isTrue);
      expect(find.text('剩2章'), findsOneWidget);
      await pickTimer(tester, '关闭定时');
      expect(find.text('定时'), findsOneWidget);
      player.endPlayback();
      await _flush(tester);
      expect(ListeningSession.instance.chapterId, '2');
    },
  );

  for (final choice in ['听完本章', '15 分钟后']) {
    testWidgets('$choice prevents automatic next at the sleep boundary', (
      tester,
    ) async {
      final player = _NativeEndingPlayer();
      await _mount(tester, player: player);
      await tester.tap(find.byKey(const Key('audio_sleep')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(choice));
      await tester.pumpAndSettle();
      if (choice == '15 分钟后') {
        await tester.pump(const Duration(minutes: 15));
      }
      player.endPlayback();
      await _flush(tester);
      await tester.pump(const Duration(seconds: 5));
      await _flush(tester);
      expect(player.disposed, isFalse);
      expect(player.isPlaying, isFalse);
      expect(find.byKey(const Key('audio_advance_banner')), findsNothing);
      expect(ListeningSession.instance.bookId, 'boundary-book');
      expect(ListeningSession.instance.chapterId, '1');
      expect(ListeningSession.instance.playing, isFalse);
    });
  }
}

Future<void> _mount(
  WidgetTester tester, {
  required ControlledNativePlayer player,
  ControlledNativePlayer? secondPlayer,
  bool includeThird = false,
  int startIndex = 0,
  bool autoAdvance = true,
  double? savedRate,
  double? initialRate,
  Future<AudioSource>? nextSource,
  List<String>? sourceRequests,
  Size surfaceSize = const Size(430, 932),
}) async {
  await tester.binding.setSurfaceSize(surfaceSize);
  var created = 0;
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.binding.setSurfaceSize(null);
  });
  await tester.pumpWidget(
    MaterialApp(
      home: AudioPage(
        bookId: 'boundary-book',
        title: '播放边界',
        chapters: [
          Chapter(itemId: '1', title: '第一章', volumeName: ''),
          Chapter(itemId: '2', title: '第二章', volumeName: ''),
          if (includeThird) Chapter(itemId: '3', title: '第三章', volumeName: ''),
        ],
        startIndex: startIndex,
        initialRate: initialRate,
        historyStore: ControlledReaderStore(
          entry: {
            'id': 'boundary-book',
            'kind': 'audio',
            'chapterId': '${startIndex + 1}',
            'autoAdvance': autoAdvance,
            'rate': ?savedRate,
          },
        ),
        playerFactory: () =>
            created++ == 0 ? player : secondPlayer ?? ControlledNativePlayer(),
        voicesLoader: () async => const [AudioVoice(id: '0', label: '默认音色')],
        sourceLoader: (itemId, {toneId}) {
          sourceRequests?.add(itemId);
          return itemId == '2' && nextSource != null
              ? nextSource
              : Future.value(_source(itemId));
        },
      ),
    ),
  );
  await _flush(tester);
}

AudioSource _source(String itemId) => AudioSource(
  itemId: itemId,
  url: 'https://cdn.example/$itemId.m4a',
  toneId: '0',
);

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 16));
}

class _NativeEndingPlayer extends ControlledNativePlayer {
  void endPlayback() {
    // Media3 can report isPlaying=false before STATE_ENDED. Its subsequent
    // pause acknowledgement does not produce another onIsPlayingChanged.
    isPlaying = false;
    playingEvents.add(false);
    emitCompleted();
  }

  @override
  Future<void> pause() async {
    if (disposed) return;
    calls.add('pause');
    playbackRequested = false;
    playWhenReadyEvents.add(false);
    if (isPlaying) {
      isPlaying = false;
      playingEvents.add(false);
    }
  }
}
