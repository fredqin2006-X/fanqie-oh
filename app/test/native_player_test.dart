import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:flutter/services.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/app_log.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/native_player.dart';
import 'package:fqapp/widgets/video_player_chrome.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/flutter_test_compat.dart';

const _methods = MethodChannel('fqapp/native_player');
const _eventMethods = MethodChannel('fqapp/native_player/events');
const _codec = StandardMethodCodec();

void main() {
  late List<MethodCall> calls;
  Completer<Map<String, dynamic>>? createGate;
  Completer<void>? disposeGate;
  Completer<void>? seekGate;
  var acknowledgePlayback = false;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    calls = [];
    createGate = null;
    disposeGate = null;
    seekGate = null;
    acknowledgePlayback = false;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_eventMethods, (_) async => null);
    messenger.setMockMethodCallHandler(_methods, (call) async {
      calls.add(call);
      if (call.method == 'create') {
        return createGate?.future ?? Future.value({'playerId': 71});
      }
      if (call.method == 'dispose') await disposeGate?.future;
      if (call.method == 'seek') await seekGate?.future;
      if (acknowledgePlayback &&
          (call.method == 'play' || call.method == 'pause')) {
        await _sendEvent({
          'playerId': 71,
          'type': 'playWhenReady',
          'value': call.method == 'play',
        });
      }
      return null;
    });
  });

  test(
    'Linux transport retains seek payload and rejects stale owners',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final old = NativePlayer.allocateRemoteOwner();
      final current = NativePlayer.allocateRemoteOwner();
      final actions = <String>[];
      final seeks = <int>[];
      NativePlayer.setRemoteCommandHandler(
        owner: old,
        onAction: (_) => fail('stale callback'),
      );
      NativePlayer.setRemoteCommandHandler(
        owner: current,
        onAction: actions.add,
        onSeek: seeks.add,
      );
      await NativePlayer.startListenForeground(
        owner: current,
        title: 'synthetic',
        episode: 'one',
        chapterId: 'chapter-one',
      );
      expect(calls.last.arguments, containsPair('transportV2', true));
      expect(calls.last.arguments, containsPair('seekSupported', true));
      await PlatformChannels.notify(
        'fqapp/native_player',
        'onNotificationAction',
        {'owner': old, 'action': 'pause'},
      );
      NativePlayer.clearRemoteCommandHandler(owner: old);
      for (final action in ['play', 'play', 'pause']) {
        await PlatformChannels.notify(
          'fqapp/native_player',
          'onNotificationAction',
          {'owner': current, 'action': action},
        );
      }
      await PlatformChannels.notify(
        'fqapp/native_player',
        'onNotificationAction',
        {
          'owner': current,
          'action': 'seekTo',
          'chapterId': 'chapter-one',
          'positionMs': 4200,
        },
      );
      expect(actions, ['play', 'play', 'pause']);
      expect(seeks, [4200]);
      final count = calls.length;
      await NativePlayer.startListenForeground(
        owner: old,
        title: 'late',
        episode: 'old',
        chapterId: 'chapter-old',
      );
      expect(calls.length, count);
      await NativePlayer.stopListenForeground(owner: current);
      expect(calls.last.arguments, {'owner': current});
      NativePlayer.clearRemoteCommandHandler(owner: current);
    },
  );

  Future<void> cleanUp(WidgetTester tester, NativePlayer player) async {
    if (find.byType(VideoPlayerChrome).evaluate().isNotEmpty) {
      await tester.pumpWidget(const SizedBox.shrink());
    }
    if (createGate != null && !createGate!.isCompleted) {
      createGate!.complete({'playerId': 71});
    }
    if (disposeGate != null && !disposeGate!.isCompleted) {
      disposeGate!.complete();
    }
    if (seekGate != null && !seekGate!.isCompleted) {
      seekGate!.complete();
    }
    await player.dispose();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    await messenger.handlePlatformMessage(_eventMethods.name, null, (_) {});
    await tester.pump();
    await tester.pump(const Duration(seconds: 31));
    messenger.setMockMethodCallHandler(_methods, null);
    messenger.setMockMethodCallHandler(_eventMethods, null);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  }

  void nativeTest(
    String name,
    Future<void> Function(WidgetTester, NativePlayer) body, {
    bool audioOnly = false,
  }) {
    testWidgets(name, (tester) async {
      final player = NativePlayer(audioOnly: audioOnly);
      try {
        await body(tester, player);
      } finally {
        // Drain expiry timers inside the test's fake clock, before Flutter's
        // pending-timer check (ordinary addTearDown runs after that check).
        await cleanUp(tester, player);
      }
    });
  }

  nativeTest('volume tracks successful replies in request order', (
    tester,
    player,
  ) async {
    final creation = player.create('https://example.invalid/volume.mp4', '');
    await tester.pump();
    await _sendEvent({'playerId': 71, 'type': 'created', 'value': 9});
    await tester.pump();
    await creation;
    final gates = [Completer<void>(), Completer<void>()];
    var writes = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_methods, (call) async {
          if (call.method == 'setVolume') await gates[writes++].future;
          return null;
        });
    expect(player.volume, 1);
    final older = player.setVolume(0.2);
    final newer = player.setVolume(0);
    await tester.pump();
    gates[1].complete();
    await tester.pump();
    await newer;
    expect(player.volume, 0);
    gates[0].complete();
    await tester.pump();
    await older;
    expect(player.volume, 0);
    await expectLater(player.setVolume(double.nan), throwsArgumentError);
    expect(player.volume, 0);
  });

  nativeTest('uncreated player cannot acknowledge a volume change', (
    tester,
    player,
  ) async {
    await expectLater(player.setVolume(0.3), throwsStateError);
    expect(player.volume, 1);
  });

  nativeTest('failed newer volume keeps the last native acknowledgement', (
    tester,
    player,
  ) async {
    final creation = player.create('https://example.invalid/volume.mp4', '');
    await tester.pump();
    await _sendEvent({'playerId': 71, 'type': 'created', 'value': 9});
    await tester.pump();
    await creation;
    final gate = Completer<void>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_methods, (call) async {
          if (call.method == 'setVolume') {
            if (call.arguments['volume'] == 0.8) {
              throw PlatformException(code: 'PLAYER_OPERATION_FAILED');
            }
            await gate.future;
          }
          return null;
        });
    final accepted = player.setVolume(0.3);
    await expectLater(player.setVolume(0.8), throwsA(isA<PlatformException>()));
    expect(player.volume, 1);
    gate.complete();
    await tester.pump();
    await accepted;
    expect(player.volume, 0.3);
  });

  nativeTest('disposal invalidates pending volume acknowledgements', (
    tester,
    player,
  ) async {
    final creation = player.create('https://example.invalid/volume.mp4', '');
    await tester.pump();
    await _sendEvent({'playerId': 71, 'type': 'created', 'value': 9});
    await tester.pump();
    await creation;
    final gate = Completer<void>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_methods, (call) async {
          if (call.method == 'setVolume') await gate.future;
          return null;
        });
    final pending = player.setVolume(0.2);
    await tester.pump();
    await player.dispose();
    gate.complete();
    await tester.pump();
    await pending;
    expect(player.volume, 1);
  });

  nativeTest(
    'global playback targets acknowledged video or claimed audio owner',
    (tester, player) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final owner = NativePlayer.allocateRemoteOwner();
      final actions = <String>[];
      try {
        acknowledgePlayback = true;
        NativePlayer.setRemoteCommandHandler(
          owner: owner,
          onAction: actions.add,
        );
        NativePlayer.claimRemoteOwner(owner);
        await _createPlayer(tester, player);
        await tester.pumpWidget(_playerApp(player));
        await tester.pumpAndSettle();
        await player.play();
        await NativePlayer.toggleActivePlayback();
        expect(calls.last.method, 'pause');
        expect(player.playWhenReady, isFalse);
        expect(actions, isEmpty);
        await NativePlayer.toggleActivePlayback();
        expect(calls.last.method, 'play');
        expect(player.playWhenReady, isTrue);
        NativePlayer.claimRemoteOwner(owner);
        await NativePlayer.toggleActivePlayback();
        expect(actions, ['playPause']);
        NativePlayer.clearRemoteCommandHandler(owner: owner);
        await NativePlayer.toggleActivePlayback();
        expect(actions, ['playPause']);
      } finally {
        NativePlayer.clearRemoteCommandHandler(owner: owner);
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  nativeTest('explicit global pause stays paused after restoring the window', (
    tester,
    player,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      acknowledgePlayback = true;
      await _createPlayer(tester, player);
      await tester.pumpWidget(_playerApp(player));
      await tester.pumpAndSettle();
      await player.play();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      expect(player.playWhenReady, isFalse);
      await NativePlayer.toggleActivePlayback();
      expect(player.playWhenReady, isTrue);
      await NativePlayer.toggleActivePlayback();
      expect(player.playWhenReady, isFalse);
      calls.clear();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(player.playWhenReady, isFalse);
      expect(calls.where((call) => call.method == 'play'), isEmpty);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  for (final disposeVideo in [false, true]) {
    nativeTest('retired video falls back to audio (dispose: $disposeVideo)', (
      tester,
      player,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final owner = NativePlayer.allocateRemoteOwner();
      final actions = <String>[];
      try {
        NativePlayer.setRemoteCommandHandler(
          owner: owner,
          onAction: actions.add,
        );
        NativePlayer.claimRemoteOwner(owner);
        await _createPlayer(tester, player);
        await tester.pumpWidget(_playerApp(player));
        await tester.pumpAndSettle();
        await player.play();
        if (disposeVideo) {
          await player.dispose();
        } else {
          // A feed player may remain allocated in the pool after its UI exits.
          await player.pause();
          await tester.pumpWidget(const SizedBox.shrink());
        }
        calls.clear();
        await NativePlayer.toggleActivePlayback();
        expect(actions, ['playPause']);
        expect(calls.where((call) => call.method == 'play'), isEmpty);
      } finally {
        NativePlayer.clearRemoteCommandHandler(owner: owner);
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  for (final disableVideo in [false, true]) {
    nativeTest(
      'pending global replay is cancelled when video retires (disabled: $disableVideo)',
      (tester, player) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          await _createPlayer(tester, player);
          await tester.pumpWidget(_playerApp(player));
          await tester.pumpAndSettle();
          await player.play();
          await player.pause();
          await _sendEvent({
            'playerId': 71,
            'type': 'completed',
            'value': true,
          });
          seekGate = Completer<void>();
          calls.clear();
          final toggle = NativePlayer.toggleActivePlayback();
          await tester.pump();
          expect(calls.where((call) => call.method == 'seek'), hasLength(1));
          await tester.pumpWidget(
            disableVideo
                ? _playerApp(player, enabled: false)
                : const SizedBox.shrink(),
          );
          seekGate!.complete();
          await tester.pump();
          await toggle;
          expect(calls.where((call) => call.method == 'play'), isEmpty);
          expect(player.playWhenReady, isFalse);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  }

  nativeTest(
    'disposing before the create reply safely releases its late native id once',
    (tester, player) async {
      createGate = Completer<Map<String, dynamic>>();
      final creation = player
          .create('https://example.invalid/late.mp4', '')
          .then<Object>((value) => value, onError: (Object error) => error);
      await tester.pump();
      await player.dispose();
      await tester.pump();
      expect(tester.takeException(), isNull);
      createGate!.complete({'playerId': 71});
      await tester.pump();
      expect(await creation, isStateError);
      expect(player.isCreated, false);
      expect(calls.where((call) => call.method == 'dispose'), hasLength(1));
      await player.play();
      expect(calls.where((call) => call.method == 'play'), isEmpty);
    },
  );

  nativeTest('a failed native dispose is logged and retried', (
    tester,
    player,
  ) async {
    createGate = Completer<Map<String, dynamic>>();
    var disposeAttempts = 0;
    final warningsBefore = AppLog.instance.entries
        .where((entry) => entry.tag == 'player-native')
        .length;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_methods, (call) async {
      calls.add(call);
      if (call.method == 'create') {
        return createGate?.future ?? Future.value({'playerId': 71});
      }
      if (call.method == 'dispose') {
        disposeAttempts++;
        if (disposeAttempts == 1) {
          throw PlatformException(code: 'dispose-unavailable');
        }
      }
      return null;
    });

    final creation = player
        .create('https://example.invalid/late.mp4', '')
        .then<Object>((value) => value, onError: (Object error) => error);
    await tester.pump();
    await player.dispose();
    await tester.pump();
    createGate!.complete({'playerId': 71});
    for (var i = 0; i < 6 && disposeAttempts < 2; i++) {
      await tester.pump();
    }
    await tester.pump();

    expect(await creation, isStateError);
    // 失败没有被记忆化：迟到的 create 回复触发的第二次释放成功了。
    expect(disposeAttempts, 2);
    expect(
      AppLog.instance.entries
          .where((entry) => entry.tag == 'player-native')
          .length,
      warningsBefore + 1,
    );
  });

  nativeTest('all dispose callers wait for the same native release', (
    tester,
    player,
  ) async {
    final creation = player.create('https://example.invalid/ready.mp4', '');
    await tester.pump();
    await _sendEvent({'playerId': 71, 'type': 'created', 'value': 9});
    await tester.pump();
    expect(await creation, 9);
    disposeGate = Completer<void>();
    final first = player.dispose();
    var secondFinished = false;
    final second = player.dispose().then((_) => secondFinished = true);
    await tester.pump();
    expect(secondFinished, false);
    disposeGate!.complete();
    await tester.pump();
    await Future.wait([first, second]);
    expect(calls.where((call) => call.method == 'dispose'), hasLength(1));
  });

  nativeTest(
    'software surface is selected before creation and retired on dispose',
    (tester, player) async {
      final creation = player.create(
        'https://example.invalid/software.mp4',
        '',
      );
      await tester.pump();
      await _sendEvent({
        'playerId': 71,
        'type': 'nativeSurface',
        'value': true,
      });
      await _sendEvent({'playerId': 71, 'type': 'created', 'value': 9});
      await tester.pump();
      expect(await creation, 9);
      expect(NativePlayer.nativeSurfacePlayer(9), 71);
      expect(NativePlayer.nativeSurfacePlayer(10), isNull);
      await player.dispose();
      expect(NativePlayer.nativeSurfacePlayer(9), isNull);
    },
  );

  nativeTest(
    'a create reply arriving after timeout still releases the native player',
    (tester, player) async {
      createGate = Completer<Map<String, dynamic>>();
      final creation = player
          .create('https://example.invalid/timeout.mp4', '')
          .then<Object>((value) => value, onError: (Object error) => error);
      await tester.pump();
      await tester.pump(const Duration(seconds: 11));
      expect(await creation, isA<TimeoutException>());
      createGate!.complete({'playerId': 71});
      await tester.pump();
      expect(calls.where((call) => call.method == 'dispose'), hasLength(1));
      expect(player.isCreated, false);
    },
  );

  nativeTest(
    'disposal while waiting for texture ends creation and ignores late events',
    (tester, player) async {
      final creation = player
          .create('https://example.invalid/texture.mp4', '')
          .then<Object>((value) => value, onError: (Object error) => error);
      await tester.pump();
      expect(player.isCreated, false);
      await player.dispose();
      await tester.pump();
      expect(await creation, isStateError);
      await _sendEvent({'playerId': 71, 'type': 'created', 'value': 9});
      await _sendEvent({'playerId': 71, 'type': 'playing', 'value': true});
      await tester.pump();
      expect(player.isCreated, false);
      expect(player.playing, false);
      expect(calls.where((call) => call.method == 'dispose'), hasLength(1));
    },
  );

  for (final fails in [false, true]) {
    nativeTest(
      'events arriving before the method reply preserve ${fails ? 'errors' : 'texture and duration'}',
      (tester, player) async {
        createGate = Completer<Map<String, dynamic>>();
        final creation = player
            .create('https://example.invalid/early.mp4', '')
            .then<Object>((value) => value, onError: (Object error) => error);
        await tester.pump();
        await _sendEvent({
          'playerId': 71,
          'type': fails ? 'error' : 'created',
          'value': fails ? 'source failed' : 9,
        });
        await _sendEvent({'playerId': 71, 'type': 'duration', 'value': 120000});
        createGate!.complete({'playerId': 71});
        await tester.pump();
        if (fails) {
          expect(await creation, isA<NativePlaybackException>());
          expect(player.lastError.toString(), contains('source failed'));
          expect(calls.where((call) => call.method == 'dispose'), hasLength(1));
        } else {
          expect(await creation, 9);
          expect(player.duration, const Duration(minutes: 2));
          expect(player.isCreated, true);
        }
      },
    );
  }

  nativeTest(
    'accepted seek exposes the resume position before the next native event',
    (tester, player) async {
      final creation = player.create('https://example.invalid/resume.mp4', '');
      await tester.pump();
      await _sendEvent({'playerId': 71, 'type': 'created', 'value': 9});
      await tester.pump();
      await creation;
      // ExoPlayer reports created before STATE_READY supplies the duration.
      expect(player.duration, Duration.zero);
      await player.seek(const Duration(milliseconds: 37500));
      expect(player.position, const Duration(milliseconds: 37500));
      await _sendEvent({'playerId': 71, 'type': 'position', 'value': 38000});
      await tester.pump();
      expect(player.position, const Duration(seconds: 38));
    },
  );

  nativeTest('video size events carry rotation without swapping display size', (
    tester,
    player,
  ) async {
    final creation = player.create('https://example.invalid/rotation.mp4', '');
    await tester.pump();
    await _sendEvent({'playerId': 71, 'type': 'created', 'value': 9});
    await tester.pump();
    await creation;
    for (final rotation in [90, 180, 270, 0, 45, null]) {
      await _sendEvent({
        'playerId': 71,
        'type': 'videoSize',
        'width': 1080,
        'height': 1920,
        'rotationCorrection': ?rotation,
      });
      await tester.pump();
      expect(player.videoWidth, 1080);
      expect(player.videoHeight, 1920);
      expect(
        player.videoRotationCorrection,
        [90, 180, 270].contains(rotation) ? rotation : 0,
      );
    }
  });

  nativeTest('play intent follows commands and native pauses while buffering', (
    tester,
    player,
  ) async {
    await _createPlayer(tester, player);
    await player.play();
    await _sendEvent({'playerId': 71, 'type': 'buffering', 'value': true});
    await _sendEvent({'playerId': 71, 'type': 'playing', 'value': false});
    await tester.pump();
    expect(player.playing, false);
    expect(player.playWhenReady, true);
    await _sendEvent({'playerId': 71, 'type': 'playWhenReady', 'value': false});
    await tester.pump();
    expect(player.playWhenReady, false);
    await player.play();
    await player.pause();
    await tester.pump();
    expect(player.playWhenReady, false);
  });

  nativeTest(
    'Windows video awake vote follows play, buffering, pause, end and disposal',
    (tester, player) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      List<bool> votes() => calls
          .where((c) => c.method == 'setKeepScreenOn')
          .map((c) => (c.arguments as Map)['on'] as bool)
          .toList();
      try {
        await _createPlayer(tester, player);
        expect(
          votes(),
          isEmpty,
          reason: 'a prepared/preloaded video is not playing',
        );
        await player.play();
        await tester.pump();
        expect(votes(), [true]);
        await _sendEvent({'playerId': 71, 'type': 'playing', 'value': false});
        await _sendEvent({'playerId': 71, 'type': 'buffering', 'value': true});
        await tester.pump();
        expect(votes(), [true], reason: 'buffering retains playback intent');
        await player.pause();
        await tester.pump();
        expect(votes(), [true, false]);
        await player.play();
        await tester.pump();
        await _sendEvent({'playerId': 71, 'type': 'completed', 'value': true});
        await tester.pump();
        expect(votes(), [true, false, true, false]);
        await _sendEvent({'playerId': 71, 'type': 'completed', 'value': false});
        await tester.pump();
        await player.dispose();
        await tester.pump();
        expect(votes(), [true, false, true, false, true, false]);
      } finally {
        await player.dispose();
        await tester.pump();
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  nativeTest(
    'Windows audio-only playback never requests display wakefulness',
    (tester, player) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        await _createPlayer(tester, player);
        await player.play();
        await tester.pump();
        await player.pause();
        await tester.pump();
        expect(calls.where((c) => c.method == 'setKeepScreenOn'), isEmpty);
      } finally {
        await player.dispose();
        await tester.pump();
        debugDefaultTargetPlatformOverride = null;
      }
    },
    audioOnly: true,
  );

  nativeTest('Windows retiring one video preserves another active video vote', (
    tester,
    player,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final second = NativePlayer();
    try {
      await _createPlayer(tester, player);
      await player.play();
      await tester.pump();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_methods, (call) async {
        calls.add(call);
        return call.method == 'create' ? {'playerId': 72} : null;
      });
      final creation = second.create('https://example.invalid/next.mp4', '');
      await tester.pump();
      await _sendEvent({'playerId': 72, 'type': 'created', 'value': 10});
      await tester.pump();
      await creation;
      await second.play();
      await tester.pump();
      await player.dispose();
      await tester.pump();
      List<bool> votes() => calls
          .where((c) => c.method == 'setKeepScreenOn')
          .map((c) => (c.arguments as Map)['on'] as bool)
          .toList();
      expect(votes(), [true]);
      await second.pause();
      await tester.pump();
      expect(votes(), [true, false]);
    } finally {
      await second.dispose();
      await player.dispose();
      await tester.pump();
      debugDefaultTargetPlatformOverride = null;
    }
  });

  for (final paused in [false, true]) {
    nativeTest(
      'buffering survives backgrounding only when playback is requested (paused: $paused)',
      (tester, player) async {
        await _createPlayer(tester, player);
        await player.play();
        await _sendEvent({'playerId': 71, 'type': 'buffering', 'value': true});
        await _sendEvent({'playerId': 71, 'type': 'playing', 'value': false});
        await tester.pumpWidget(_playerApp(player));
        await tester.pumpAndSettle();
        expect(find.byTooltip('暂停'), findsOneWidget);
        if (paused) {
          // A buffering video must still offer pause and honor it on return.
          await tester.tap(find.byTooltip('暂停'));
          await tester.pump();
          expect(player.playWhenReady, false);
          expect(find.byTooltip('播放'), findsOneWidget);
        }
        calls.clear();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        expect(player.playWhenReady, false);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(player.playWhenReady, !paused);
        expect(
          calls.where((call) => call.method == 'play'),
          hasLength(paused ? 0 : 1),
        );
      },
    );
  }

  nativeTest('seeking during buffering resumes the requested playback', (
    tester,
    player,
  ) async {
    await _createPlayer(tester, player);
    await player.play();
    await _sendEvent({'playerId': 71, 'type': 'buffering', 'value': true});
    await tester.pumpWidget(_playerApp(player));
    await tester.pumpAndSettle();
    calls.clear();
    final track = tester.getRect(find.byKey(const ValueKey('video-seek')));
    await tester.dragFrom(
      track.centerLeft + const Offset(20, 0),
      const Offset(80, 0),
    );
    await tester.pumpAndSettle();
    expect(calls.where((call) => call.method == 'seek'), hasLength(1));
    expect(calls.where((call) => call.method == 'play'), hasLength(1));
    expect(player.playWhenReady, true);
  });

  nativeTest('completed playback is not resumed on foreground', (
    tester,
    player,
  ) async {
    await _createPlayer(tester, player);
    await player.play();
    await _sendEvent({'playerId': 71, 'type': 'completed', 'value': true});
    await tester.pumpWidget(_playerApp(player));
    await tester.pumpAndSettle();
    expect(find.byTooltip('播放'), findsOneWidget);
    calls.clear();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(calls.where((call) => call.method == 'play'), isEmpty);
  });

  for (final beforeCreated in [true, false]) {
    nativeTest(
      'structured native errors retain HTTP details beforeCreated=$beforeCreated',
      (tester, player) async {
        final receivedError = player.errorStream.first;
        final creation = player
            .create('https://example.invalid/video', '')
            .then<Object>((value) => value, onError: (Object error) => error);
        await tester.pump();
        if (!beforeCreated) {
          await _sendEvent({'playerId': 71, 'type': 'created', 'value': 9});
          await tester.pump();
          expect(await creation, 9);
        }
        await _sendEvent({
          'playerId': 71,
          'type': 'error',
          'value': {
            'message': 'Source error',
            'errorCode': 2004,
            'httpStatusCode': 403,
          },
        });
        await tester.pump();
        final error = player.lastError! as NativePlaybackException;
        expect(error.errorCode, 2004);
        expect(error.httpStatusCode, 403);
        expect(await receivedError, same(error));
        if (beforeCreated) {
          expect(await creation, same(error));
          expect(calls.where((call) => call.method == 'dispose'), hasLength(1));
        }
      },
    );
  }
  nativeTest('recovery override and native error snapshot survive the bridge', (
    tester,
    player,
  ) async {
    player.decoderOverride = 'software';
    await _createPlayer(tester, player);
    expect(
      calls.firstWhere((c) => c.method == 'create').arguments,
      containsPair('decoderOverride', 'software'),
    );
    await _sendEvent({'playerId': 71, 'type': 'position', 'value': 7000});
    await _sendEvent({
      'playerId': 71,
      'type': 'error',
      'value': {
        'message': 'Playback failed',
        'errorCode': 4003,
        'httpStatusCode': 206,
        'positionMs': 24377,
        'playWhenReady': false,
        'playbackRate': 1.75,
        'volume': 0.37,
        'videoDecoderName': 'c2.mtk.hevc.decoder.hevc',
        'isVideoDecoderError': true,
        'decoder': {
          'name': 'c2.mtk.hevc.decoder.hevc',
          'isRecoverable': true,
          'isTransient': false,
          'codecErrorCode': 1100,
          'diagnosticInfo':
              'vendor failure https://cdn.invalid/video?key=secret',
        },
      },
    });
    await tester.pump();
    final error = player.lastError! as NativePlaybackException;
    expect(error.positionMs, 24377);
    expect(player.position, const Duration(seconds: 7));
    expect(error.playWhenReady, isFalse);
    expect(error.playbackRate, 1.75);
    expect(error.volume, 0.37);
    expect(error.videoDecoderName, 'c2.mtk.hevc.decoder.hevc');
    expect(error.isVideoDecoderError, isTrue);
    final log = AppLog.instance.entries
        .lastWhere((e) => e.tag == 'player-decoder')
        .message;
    expect(log, contains('"isRecoverable":true'));
    expect(log, contains('"isTransient":false'));
    expect(log, contains('"codecErrorCode":1100'));
    expect(log, isNot(contains('cdn.invalid')));
    expect(log, isNot(contains('key=secret')));
  });

  nativeTest(
    'decoder release and surface events remain logged after owner retirement',
    (tester, player) async {
      await _createPlayer(tester, player);
      await player.dispose();
      final offset = AppLog.instance.entries.length;
      await _sendEvent({
        'playerId': 71,
        'type': 'decoderReleased',
        'value': {
          'name': 'c2.mtk.hevc.decoder.hevc',
          'reason': 'player_dispose',
          'nativeTimestampMs': 1796453798000,
          'elapsedRealtimeMs': 123456,
        },
      });
      await _sendEvent({
        'playerId': 71,
        'type': 'surface',
        'value': {
          'phase': 'destroyed',
          'reason': 'player_dispose',
          'surfaceId': '1234',
          'generation': 8,
          'requestedGeneration': 7,
          'nativeTimestampMs': 1796453798001,
        },
      });
      await tester.pump();
      final logs = AppLog.instance.entries
          .skip(offset)
          .where((e) => e.tag == 'player-decoder')
          .toList();
      expect(logs, hasLength(2));
      expect(logs.first.message, contains('"phase":"released"'));
      expect(logs.first.message, contains('"reason":"player_dispose"'));
      expect(logs.first.message, contains('1796453798000'));
      expect(logs.last.message, contains('"phase":"destroyed"'));
      expect(logs.last.message, contains('"surfaceId":"1234"'));
      expect(logs.last.message, contains('"generation":8'));
      expect(logs.last.message, contains('"requestedGeneration":7'));
    },
  );

  nativeTest(
    'audio logs preserve native causes and frames while hiding media URLs',
    (tester, player) async {
      AppLog.instance.clear();
      AudioPreferences.instance.rateEngine.value = AudioRateEngine.wsola;
      await _createPlayer(tester, player);
      // The failure belongs to the engine chosen when this player was created.
      AudioPreferences.instance.rateEngine.value = AudioRateEngine.builtIn;
      await _sendEvent({'playerId': 71, 'type': 'position', 'value': 606148});
      await _sendEvent({'playerId': 71, 'type': 'duration', 'value': 607608});
      await _sendEvent({
        'playerId': 71,
        'type': 'error',
        'value': {
          'message': 'Playback failed',
          'errorCode': 1004,
          'httpStatusCode': 206,
          'exceptionChain': [
            {
              'type': 'androidx.media3.exoplayer.ExoPlaybackException',
              'message': 'Unexpected runtime error',
              'stackTrace':
                  'at androidx.media3.exoplayer.ExoPlayerImplInternal.handleMessage(ExoPlayerImplInternal.java:600)',
            },
            {
              'type': 'java.lang.IllegalStateException',
              'message':
                  'SpeechTempo nativeProcess failed https://cdn.invalid/audio?sign=secret',
              'stackTrace':
                  'at com.fqapp.fqapp.SpeechTempoProcessor.drain(SpeechTempoProcessor.kt:180)',
            },
          ],
        },
      });
      await tester.pump();
      final log = AppLog.instance.entries
          .singleWhere(
            (entry) =>
                entry.tag == 'audio' &&
                entry.message.contains('event=native_failed'),
          )
          .message;
      expect(log, contains('native=1004 http=206 rate_engine=wsola'));
      expect(log, contains('position_ms=606148 duration_ms=607608'));
      expect(
        log,
        contains(
          'java.lang.IllegalStateException: SpeechTempo nativeProcess failed',
        ),
      );
      expect(log, contains('Caused by:'));
      expect(
        log,
        contains('SpeechTempoProcessor.drain(SpeechTempoProcessor.kt:180)'),
      );
      expect(log, isNot(contains('cdn.invalid')));
      expect(log, isNot(contains('sign=secret')));
      expect(
        (player.lastError! as NativePlaybackException).message,
        'Playback failed',
      );
    },
    audioOnly: true,
  );
  nativeTest(
    'textureChanged updates the texture id for soft-decoder fallback',
    (tester, player) async {
      final creation = player.create('https://example.invalid/swap.mp4', '');
      await tester.pump();
      await _sendEvent({'playerId': 71, 'type': 'created', 'value': 9});
      await tester.pump();
      expect(await creation, 9);
      expect(player.textureId, 9);
      final seen = <int>[];
      final sub = player.textureIdStream.listen(seen.add);
      await _sendEvent({'playerId': 71, 'type': 'textureChanged', 'value': 12});
      await tester.pump();
      expect(player.textureId, 12);
      expect(seen, [12]);
      // No awaited cancel: awaiting a lone broadcast cancel() stalls in the
      // test's fake-async zone. dispose() closes the controller, which drops
      // the subscription; production cancels via the shared Future.wait path.
      unawaited(sub.cancel());
    },
  );

  nativeTest('textureChanged resets a pre-swap rotation correction (#36)', (
    tester,
    player,
  ) async {
    final creation = player.create(
      'https://example.invalid/swap-rotation.mp4',
      '',
    );
    await tester.pump();
    await _sendEvent({'playerId': 71, 'type': 'created', 'value': 9});
    await tester.pump();
    expect(await creation, 9);
    // The size event landed before the SurfaceTexture swap, so it still
    // carries the pre-swap correction for the rotated source.
    await _sendEvent({
      'playerId': 71,
      'type': 'videoSize',
      'width': 1920,
      'height': 1080,
      'rotationCorrection': 90,
    });
    await tester.pump();
    expect(player.videoRotationCorrection, 90);
    // The swap moves output to a SurfaceTexture, which applies the format
    // rotation itself: the correction must drop to 0, or the texture gets
    // rotated a second time and stretches up to fullscreen. The geometry
    // re-emit is what refreshes the feed's rotation notifier.
    final sizes = <Size>[];
    final sub = player.videoSizeStream.listen(sizes.add);
    await _sendEvent({'playerId': 71, 'type': 'textureChanged', 'value': 12});
    await tester.pump();
    expect(player.textureId, 12);
    expect(player.videoRotationCorrection, 0);
    expect(sizes, [const Size(1920, 1080)]);
    // No awaited cancel: awaiting a lone broadcast cancel() stalls in the
    // test's fake-async zone. dispose() closes the controller, which drops
    // the subscription; production cancels via the shared Future.wait path.
    unawaited(sub.cancel());
  });

  nativeTest(
    'textureChanged arriving before the create reply wins over created',
    (tester, player) async {
      createGate = Completer<Map<String, dynamic>>();
      final creation = player
          .create('https://example.invalid/early-swap.mp4', '')
          .then<Object>((value) => value, onError: (Object error) => error);
      await tester.pump();
      await _sendEvent({'playerId': 71, 'type': 'created', 'value': 9});
      await _sendEvent({'playerId': 71, 'type': 'textureChanged', 'value': 12});
      createGate!.complete({'playerId': 71});
      await tester.pump();
      expect(await creation, 12);
      expect(player.textureId, 12);
    },
  );

  // issue #129 / #170：变速引擎只对听书（纯音频）播放器下发，否则原生侧会让
  // 视频也走 AudioTrack 变速；默认内建 Sonic（1.0.121 的行为）。
  testWidgets('audio players request the built-in rate engine on create', (
    tester,
  ) async {
    AudioPreferences.instance.resetForTest();
    final player = NativePlayer(audioOnly: true);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_eventMethods, (_) async => null);
    messenger.setMockMethodCallHandler(_methods, (call) async {
      calls.add(call);
      return call.method == 'create' ? {'playerId': 71} : null;
    });
    try {
      final creation = player.create('https://example.invalid/listen.mp3', '');
      await tester.pump();
      await _sendEvent({'playerId': 71, 'type': 'created', 'value': 9});
      await tester.pump();
      expect(await creation, 9);
      final arguments =
          calls.firstWhere((call) => call.method == 'create').arguments
              as Map<Object?, Object?>;
      expect(arguments['audioOnly'], true);
      expect(arguments['audioRateEngine'], 'builtIn');
    } finally {
      await player.dispose();
      await tester.pump();
      await messenger.handlePlatformMessage(_eventMethods.name, null, (_) {});
      await tester.pump(const Duration(seconds: 31));
      messenger.setMockMethodCallHandler(_methods, null);
      messenger.setMockMethodCallHandler(_eventMethods, null);
      AudioPreferences.instance.resetForTest();
    }
  });

  // 视频播放器不带这两个键：老客户端的 create 参数与视频变速行为都不变。
  nativeTest('video players never send the audio rate engine', (
    tester,
    player,
  ) async {
    await _createPlayer(tester, player);
    final arguments =
        calls.firstWhere((call) => call.method == 'create').arguments
            as Map<Object?, Object?>;
    expect(arguments.containsKey('audioOnly'), false);
    expect(arguments.containsKey('audioRateEngine'), false);
  });
}

Future<void> _createPlayer(WidgetTester tester, NativePlayer player) async {
  final creation = player.create('https://example.invalid/video.mp4', '');
  await tester.pump();
  await _sendEvent({'playerId': 71, 'type': 'created', 'value': 9});
  await _sendEvent({'playerId': 71, 'type': 'duration', 'value': 120000});
  await tester.pump();
  await creation;
}

Widget _playerApp(NativePlayer player, {bool enabled = true}) => MaterialApp(
  home: VideoPlayerChrome(
    player: player,
    enabled: enabled,
    episodes: [Chapter(itemId: '1', title: '第一集', volumeName: '')],
    currentIndex: 0,
    duration: player.duration,
    playing: player.playing,
    onSelectEpisode: (_) async {},
    onError: (error) => throw error,
    child: const ColoredBox(color: Colors.black),
  ),
);

Future<void> _sendEvent(Map<String, dynamic> event) =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          _eventMethods.name,
          _codec.encodeSuccessEnvelope(event),
          (_) {},
        );
