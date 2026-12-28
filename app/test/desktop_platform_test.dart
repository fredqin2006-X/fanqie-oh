import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse, AppExitType;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/app_log.dart';
import 'package:fqapp/services/desktop_platform.dart';
import 'package:fqapp/services/book_txt_export.dart';
import 'package:fqapp/services/desktop_media.dart';
import 'package:flutter/foundation.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/services/linux_platform.dart';
import 'package:fqapp/services/native_player.dart';
import 'package:fqapp/services/windows_audio_diagnostics.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/widgets/desktop_chapter_sidebar.dart';

class _DesktopTestBinding extends AutomatedTestWidgetsFlutterBinding {
  FutureOr<AppExitResponse> Function(AppExitType, int)? onExit;

  @override
  Future<AppExitResponse> exitApplication(
    AppExitType exitType, [
    int exitCode = 0,
  ]) async {
    final handler = onExit;
    if (handler != null) return handler(exitType, exitCode);
    return super.exitApplication(exitType, exitCode);
  }
}

void main() {
  final binding = _DesktopTestBinding();
  // The shared file writer's initial Future must outlive widget fake clocks.
  final appLog = AppLog.instance;
  testWidgets('Windows audio merges slider changes and exports actual levels', (
    tester,
  ) async {
    var samples = 0;
    final diagnostics = WindowsAudioDiagnostics(
      id: 314,
      readProperty: (key) async => switch (key) {
        'volume' => '50',
        'aid' => '2',
        'mute' => 'no',
        'audio-out-params/channels' => 'stereo',
        _ => '',
      },
      sample: () async {
        samples++;
        return 'activeSessions=1 sessionGain=0.25 peak=0.125';
      },
      log: (line) => AppLog.i('windows-audio', line),
    );
    diagnostics.schedule('play');
    await tester.pump(const Duration(seconds: 1));
    diagnostics.requestedVolume = 80;
    diagnostics.schedule('volume');
    await tester.pump(const Duration(seconds: 1));
    expect(samples, 0);
    await tester.pump(const Duration(milliseconds: 300));
    expect(samples, 1);
    final text = formatLogLines([appLog.entries.last]);
    expect(text, contains('windows-audio'));
    expect(text, contains('id=314 reason=volume requested=80.0'));
    expect(text, contains('volume=50 mute=no aid=2'));
    expect(text, contains('sessionGain=0.25 peak=0.125'));
    diagnostics.schedule('seek');
    diagnostics.cancel();
    await tester.pump(const Duration(seconds: 2));
    expect(samples, 1);
  });

  testWidgets('Windows audio drops obsolete snapshots and limits error data', (
    tester,
  ) async {
    final pending = Completer<String>();
    final logs = <String>[];
    final diagnostics = WindowsAudioDiagnostics(
      id: 7,
      readProperty: (_) async => throw StateError('private media path'),
      sample: () async {
        if (pending.isCompleted) throw StateError('private device path');
        return pending.future;
      },
      log: logs.add,
    );
    diagnostics.schedule('play');
    await tester.pump(const Duration(seconds: 2));
    diagnostics.cancel();
    pending.complete('obsolete');
    await tester.pump();
    expect(logs, isEmpty);
    diagnostics.schedule('manual', slider: 1);
    await tester.pump(Duration.zero);
    expect(logs.single, contains('reason=manual slider=100.0'));
    expect(logs.single, contains('volume=?'));
    expect(logs.single, contains('coreAudio=unavailable'));
    expect(logs.single, isNot(contains('private')));
  });

  tearDown(() {
    PlatformChannels.invoke = null;
    PlatformChannels.events = null;
  });

  setUp(() {
    for (final channel in [
      'fqapp/desktop_session',
      'fqapp/desktop_session_events',
      'fqapp/system_tts',
      'fqapp/native_player',
    ]) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(channel), (_) async => null);
    }
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('fqapp/windows_awake'),
      (call) async => {
        'threadId': 101,
        'ownerThreadId': 101,
        'flags': 0x80000000 | ((call.arguments as Map)['on'] == true ? 3 : 0),
        'previousState': 0x80000000,
        'error': 0,
      },
    );
  });
  tearDown(() {
    for (final channel in [
      'fqapp/desktop_session',
      'fqapp/desktop_session_events',
      'fqapp/system_tts',
      'fqapp/native_player',
      'fqapp/windows_awake',
    ]) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(channel), null);
    }
    LinuxPlatform.exitRetryDelay = const Duration(seconds: 2);
  });

  test(
    'Windows reader and player votes survive either owner releasing',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final requests = <bool>[];
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('fqapp/windows_awake'),
        (call) async {
          final on = (call.arguments as Map)['on'] == true;
          requests.add(on);
          return {
            'threadId': 101,
            'ownerThreadId': 101,
            'flags': 0x80000000 | (on ? 3 : 0),
            'previousState': 0x80000000,
            'error': 0,
          };
        },
      );
      final desktop = DesktopPlatform.instance;
      for (final releaseReaderFirst in [true, false]) {
        await desktop.invoke('fqapp/reader', 'keepScreenOn', {'on': true});
        await desktop.invoke('fqapp/native_player', 'setKeepScreenOn', {
          'on': true,
        });
        if (releaseReaderFirst) {
          await desktop.invoke('fqapp/reader', 'stop', null);
          await desktop.invoke('fqapp/native_player', 'setKeepScreenOn', {
            'on': false,
          });
        } else {
          await desktop.invoke('fqapp/native_player', 'setKeepScreenOn', {
            'on': false,
          });
          await desktop.invoke('fqapp/reader', 'stop', null);
        }
      }
      expect(requests, [true, true, true, false, true, true, true, false]);
    },
  );

  test(
    'Windows channel failures log without escaping and retry both directions',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      PlatformChannels.invoke = DesktopPlatform.instance.invoke;
      final requests = <bool>[];
      var failNext = true;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('fqapp/windows_awake'),
        (call) async {
          final on = (call.arguments as Map)['on'] == true;
          requests.add(on);
          if (failNext) {
            failNext = false;
            throw PlatformException(code: 'AWAKE_UNAVAILABLE');
          }
          return {
            'threadId': 101,
            'ownerThreadId': 101,
            'previousState': 0x80000000,
          };
        },
      );
      final offset = AppLog.instance.entries.length;
      try {
        await NativePlayer.setKeepScreenOn(true);
        expect(requests, [true]);
        expect(
          AppLog.instance.entries
              .skip(offset)
              .any(
                (entry) =>
                    entry.tag == 'player-awake' &&
                    entry.message.contains('AWAKE_UNAVAILABLE'),
              ),
          isTrue,
        );
        await Future<void>.delayed(const Duration(milliseconds: 2100));
        expect(requests, [true, true]);
        failNext = true;
        await NativePlayer.setKeepScreenOn(false);
        await Future<void>.delayed(const Duration(milliseconds: 2100));
        expect(requests, [true, true, false, false]);
      } finally {
        failNext = false;
        await NativePlayer.setKeepScreenOn(false);
        await Future<void>.delayed(const Duration(milliseconds: 2100));
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  for (final reply in [
    {'threadId': 101, 'ownerThreadId': 101, 'previousState': 0, 'error': 5},
    {'threadId': 102, 'ownerThreadId': 101, 'previousState': 0x80000000},
  ]) {
    test(
      'Windows rejects unsuccessful or foreign-thread execution state: $reply',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('fqapp/windows_awake'),
          (_) async => reply,
        );
        final offset = AppLog.instance.entries.length;
        await expectLater(
          DesktopPlatform.instance.invoke(
            'fqapp/native_player',
            'setKeepScreenOn',
            {'on': true},
          ),
          throwsA(
            isA<PlatformException>().having(
              (e) => e.code,
              'code',
              'WINDOWS_AWAKE_FAILED',
            ),
          ),
        );
        expect(
          AppLog.instance.entries
              .skip(offset)
              .any(
                (e) =>
                    e.tag == 'player-awake' &&
                    e.message.contains('votes rolled back'),
              ),
          isTrue,
        );
      },
    );
  }

  test(
    'Windows window close never creates or calls FlutterTts',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final messenger = binding.defaultBinaryMessenger;
      const plugin = MethodChannel('flutter_tts');
      const window = MethodChannel('window_manager');
      final pluginCalls = <MethodCall>[];
      final destroyed = Completer<void>();
      messenger.setMockMethodCallHandler(plugin, (call) async {
        pluginCalls.add(call);
        return null;
      });
      messenger.setMockMethodCallHandler(window, (call) async {
        if (call.method == 'destroy') destroyed.complete();
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(plugin, null);
        messenger.setMockMethodCallHandler(window, null);
      });
      DesktopPlatform.instance.onWindowClose();
      await destroyed.future;
      expect(pluginCalls, isEmpty);
      const codec = StandardMethodCodec();
      ByteData? callbackReply;
      await messenger.handlePlatformMessage(
        plugin.name,
        codec.encodeMethodCall(const MethodCall('speak.onComplete')),
        (reply) => callbackReply = reply,
      );
      expect(callbackReply, isNull);
    },
    skip: !Platform.isWindows,
  );

  test('failed reader intent must not retain an awake vote', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final requests = <bool>[];
    var fail = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('fqapp/desktop_session'),
          (call) async {
            requests.add((call.arguments as Map)['on'] as bool);
            if (fail) throw PlatformException(code: 'INHIBIT_UNAVAILABLE');
            return null;
          },
        );
    final d = DesktopPlatform.instance;
    await expectLater(
      d.invoke('fqapp/reader', 'keepScreenOn', {'on': true}),
      throwsA(isA<PlatformException>()),
    );
    fail = false;
    await d.invoke('fqapp/native_player', 'setKeepScreenOn', {'on': false});
    expect(requests, [
      true,
      false,
    ], reason: 'a rejected reader vote must roll back');
  });
  test(
    'Windows pending enable reconciles a newer pause after failure',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final gate = Completer<void>();
      final requests = <bool>[];
      PlatformChannels.invoke = (channel, method, args) async {
        requests.add((args as Map)['on'] == true);
        if (requests.length == 1) {
          await gate.future;
          throw PlatformException(code: 'COLD_START_CHANNEL_UNAVAILABLE');
        }
        return null;
      };
      try {
        final enable = NativePlayer.setKeepScreenOn(true);
        final pause = NativePlayer.setKeepScreenOn(false);
        gate.complete();
        await Future.wait([enable, pause]);
        await Future<void>.delayed(Duration.zero);
        expect(requests, [true, false]);
      } finally {
        await NativePlayer.setKeepScreenOn(false);
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  test('unknown native player operation is unsupported', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await expectLater(
      DesktopPlatform.instance.invoke(
        'fqapp/native_player',
        'unknownAndroidControl',
        null,
      ),
      throwsA(
        isA<PlatformException>().having(
          (e) => e.code,
          'code',
          'unsupported_platform',
        ),
      ),
    );
  });
  test(
    'Linux serializes failed reader and newer player awake intents',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final gate = Completer<void>();
      final requests = <bool>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('fqapp/desktop_session'),
            (call) async {
              requests.add((call.arguments as Map)['on'] as bool);
              if (requests.length == 1) {
                await gate.future;
                throw PlatformException(code: 'INHIBIT_UNAVAILABLE');
              }
              return null;
            },
          );
      final d = DesktopPlatform.instance;
      final reader = d.invoke('fqapp/reader', 'keepScreenOn', {'on': true});
      final failure = expectLater(reader, throwsA(isA<PlatformException>()));
      final player = d.invoke('fqapp/native_player', 'setKeepScreenOn', {
        'on': true,
      });
      gate.complete();
      await failure;
      await player;
      await d.invoke('fqapp/reader', 'keepScreenOn', {'on': false});
      await d.invoke('fqapp/native_player', 'setKeepScreenOn', {'on': false});
      expect(requests, [true, true, true, false]);
    },
  );
  test('valid Linux player operation still reports player_closed', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await expectLater(
      DesktopPlatform.instance.invoke('fqapp/native_player', 'play', null),
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'player_closed'),
      ),
    );
  });
  // 续播：create 下发的 startPositionMs 必须落到 Media.start（mpv 起播前的
  // start 属性），否则桌面端从 0 播，进度条和弹幕锚点却停在存档位置。
  test('desktop player media carries the create resume position', () {
    final resumed = desktopPlaybackMedia('https://cdn.test/v.mp4', 83250);
    expect(resumed.uri, 'https://cdn.test/v.mp4');
    expect(resumed.start, const Duration(milliseconds: 83250));
    // The CENC proxy URL takes the same start; mpv then reads from a Range.
    expect(
      desktopPlaybackMedia('http://127.0.0.1:4100/m/abc', 1500.0).start,
      const Duration(milliseconds: 1500),
    );
    for (final none in <Object?>[null, 0, -20, '83250']) {
      expect(
        desktopPlaybackMedia('https://cdn.test/v.mp4', none).start,
        isNull,
        reason: '$none must start from the beginning',
      );
    }
  });
  test(
    'Linux forwards TTS errors and still rejects Android-only channels',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('window_manager'),
        (_) async => null,
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          const MethodChannel('window_manager'),
          null,
        ),
      );
      messenger.setMockMethodCallHandler(
        const MethodChannel('fqapp/system_tts'),
        (call) async {
          expect(call.method, 'initialize');
          throw PlatformException(code: 'TTS_ERROR', message: 'daemon missing');
        },
      );
      await LinuxPlatform.install();
      await expectLater(
        const AppMethodChannel(
          'fqapp/system_tts',
        ).invokeMethod<void>('initialize'),
        throwsA(
          isA<PlatformException>().having((e) => e.code, 'code', 'TTS_ERROR'),
        ),
      );
      for (final channel in [
        'fqapp/fanqie_account',
        'fqapp/reader_system_ui',
      ]) {
        await expectLater(
          AppMethodChannel(channel).invokeMethod<void>('initialize'),
          throwsA(
            isA<PlatformException>().having(
              (e) => e.code,
              'code',
              'unsupported_platform',
            ),
          ),
        );
      }
    },
  );

  test(
    'Linux media routes closed players without Android forwarding',
    () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('window_manager'),
            (_) async => null,
          );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('window_manager'),
              null,
            ),
      );
      await LinuxPlatform.install();
      await expectLater(
        const AppMethodChannel(
          'fqapp/native_player',
        ).invokeMethod<void>('play', {'id': -1}),
        throwsA(
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'player_closed',
          ),
        ),
      );
    },
  );

  test(
    'Linux uses the same absolute bundled core and visible inactive state',
    () {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      expect(playbackAppIsActive(AppLifecycleState.inactive), isTrue);
      expect(playbackAppIsActive(AppLifecycleState.hidden), isFalse);
      if (Platform.isLinux) {
        expect(
          desktopCoreLibraryPath(),
          '${File(Platform.resolvedExecutable).parent.path}/lib/libfqapi_core.so',
        );
      }
    },
  );

  test(
    'Linux idle combines reader and player; unsupported device controls fail',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final requests = <bool>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('fqapp/desktop_session'),
        (call) async {
          expect(call.method, 'setKeepScreenOn');
          requests.add((call.arguments as Map)['on'] as bool);
          return null;
        },
      );
      final desktop = DesktopPlatform.instance;
      await desktop.invoke('fqapp/reader', 'keepScreenOn', {'on': true});
      await desktop.invoke('fqapp/native_player', 'setKeepScreenOn', {
        'on': true,
      });
      await desktop.invoke('fqapp/reader', 'stop', null);
      await desktop.invoke('fqapp/native_player', 'setKeepScreenOn', {
        'on': false,
      });
      expect(requests, [true, true, true, false]);
      for (final method in [
        'setBrightness',
        'setImmersive',
        'unknownAndroidControl',
      ]) {
        await expectLater(
          desktop.invoke('fqapp/reader', method, null),
          throwsA(
            isA<PlatformException>().having(
              (e) => e.code,
              'code',
              'unsupported_platform',
            ),
          ),
        );
      }
      messenger.setMockMethodCallHandler(
        const MethodChannel('fqapp/desktop_session'),
        (_) async {
          throw PlatformException(code: 'INHIBIT_UNAVAILABLE');
        },
      );
      await expectLater(
        desktop.invoke('fqapp/reader', 'keepScreenOn', {'on': true}),
        throwsA(
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'INHIBIT_UNAVAILABLE',
          ),
        ),
      );
      messenger.setMockMethodCallHandler(
        const MethodChannel('fqapp/desktop_session'),
        (_) async => null,
      );
      await desktop.invoke('fqapp/reader', 'stop', null);
    },
  );

  test('Linux local text supports UTF-8 and UTF-16', () async {
    expect(await decodeLinuxText(Uint8List.fromList([0xe4, 0xb8, 0xad])), '中');
    expect(
      await decodeLinuxText(Uint8List.fromList([0xff, 0xfe, 0x2d, 0x4e])),
      '中',
    );
  });

  test(
    'Linux local text supports GB18030 through system iconv',
    () async {
      expect(await decodeLinuxText(Uint8List.fromList([0xd6, 0xd0])), '中');
    },
    skip: !Platform.isLinux,
  );

  test(
    'Linux close waits for local initialization, flush and media shutdown before app exit',
    () async {
      final startup = Completer<void>();
      final stopped = Completer<void>();
      final shutdown = Completer<void>();
      final messenger = binding.defaultBinaryMessenger;
      final cleanups = <String>[];
      messenger.setMockMethodCallHandler(
        const MethodChannel('fqapp/system_tts'),
        (call) async {
          cleanups.add(call.method);
          shutdown.complete();
          await stopped.future;
          return null;
        },
      );
      messenger.setMockMethodCallHandler(
        const MethodChannel('fqapp/native_player'),
        (call) async {
          cleanups.add(call.method);
          return null;
        },
      );
      messenger.setMockMethodCallHandler(
        const MethodChannel('fqapp/desktop_session'),
        (call) async {
          expect(call.arguments, {'on': false});
          cleanups.add(call.method);
          return null;
        },
      );
      LinuxPlatform.localDataInitialization = startup.future;
      LinuxPlatform.beforeClose = () async {
        cleanups.add('flush');
      };
      const windowChannel = MethodChannel('window_manager');
      final windowCalls = <String>[];
      messenger.setMockMethodCallHandler(windowChannel, (call) async {
        windowCalls.add(call.method);
        return null;
      });
      binding.onExit = (type, code) {
        expect(type, AppExitType.required);
        expect(code, 0);
        cleanups.add('exit');
        return AppExitResponse.exit;
      };
      addTearDown(() {
        LinuxPlatform.beforeClose = null;
        LinuxPlatform.localDataInitialization = null;
        messenger.setMockMethodCallHandler(windowChannel, null);
        binding.onExit = null;
      });
      final closing = LinuxPlatform().onWindowClose();
      await Future<void>.delayed(Duration.zero);
      expect(cleanups, isEmpty);
      startup.complete();
      await Future.any([closing, shutdown.future]);
      expect(cleanups, ['flush', 'shutdown']);
      stopped.complete();
      await closing;
      expect(cleanups, [
        'flush',
        'shutdown',
        'stopListenForeground',
        'setKeepScreenOn',
        'exit',
      ]);
      expect(windowCalls, isEmpty);
    },
  );

  test(
    'Linux close logs cleanup failures, releases native media and exits once',
    () async {
      final messenger = binding.defaultBinaryMessenger;
      final log = AppLog.instance;
      final directory = await Directory.systemTemp.createTemp('linux-exit-');
      addTearDown(() async {
        LinuxPlatform.beforeClose = null;
        binding.onExit = null;
        await log.resetForTest();
        await directory.delete(recursive: true);
      });
      await log.startPersistence(directory: directory);
      final logCount = log.entries.length;
      var ttsCalls = 0;
      var foregroundStops = 0;
      var exits = 0;
      LinuxPlatform.beforeClose = () async => throw StateError('flush failed');
      messenger.setMockMethodCallHandler(
        const MethodChannel('fqapp/system_tts'),
        (call) async {
          if (call.method == 'shutdown') ttsCalls++;
          throw PlatformException(code: 'tts_shutdown_failed');
        },
      );
      messenger.setMockMethodCallHandler(
        const MethodChannel('fqapp/native_player'),
        (call) async {
          if (call.method == 'stopListenForeground') foregroundStops++;
          return null;
        },
      );
      binding.onExit = (type, code) async {
        exits++;
        final persisted = await File(log.filePath!).readAsString();
        expect(persisted, contains('flush failed'));
        expect(persisted, contains('tts_shutdown_failed'));
        return AppExitResponse.exit;
      };

      final platform = LinuxPlatform();
      final closing = platform.onWindowClose();
      await platform.onWindowClose();
      await closing;
      await platform.onWindowClose();

      expect(ttsCalls, 1);
      expect(foregroundStops, 1);
      expect(exits, 1);
      final messages = log.entries
          .skip(logCount)
          .where((entry) => entry.tag == 'exit')
          .map((entry) => entry.message);
      expect(messages, [
        contains('flush failed'),
        contains('tts_shutdown_failed'),
      ]);
    },
  );

  test('Linux close logs and retries rejected app exit requests', () async {
    var exits = 0;
    final logCount = AppLog.instance.entries.length;
    binding.onExit = (type, code) {
      exits++;
      if (exits == 1) throw PlatformException(code: 'exit_failed');
      if (exits == 2) return AppExitResponse.cancel;
      return AppExitResponse.exit;
    };
    addTearDown(() => binding.onExit = null);

    final platform = LinuxPlatform();
    await platform.onWindowClose();
    await platform.onWindowClose();
    await platform.onWindowClose();
    await platform.onWindowClose();
    expect(exits, 3);
    final messages = AppLog.instance.entries
        .skip(logCount)
        .where((entry) => entry.tag == 'exit')
        .map((entry) => entry.message);
    expect(messages, [
      contains('exit_failed'),
      contains('Engine did not accept the required exit request'),
    ]);
  });

  test(
    'Linux close retries only the exit request after cleanup succeeded',
    () async {
      final messenger = binding.defaultBinaryMessenger;
      var flushes = 0;
      var ttsCalls = 0;
      var foregroundStops = 0;
      var exits = 0;
      LinuxPlatform.beforeClose = () async {
        flushes++;
      };
      messenger.setMockMethodCallHandler(
        const MethodChannel('fqapp/system_tts'),
        (call) async {
          if (call.method == 'shutdown') ttsCalls++;
          return null;
        },
      );
      messenger.setMockMethodCallHandler(
        const MethodChannel('fqapp/native_player'),
        (call) async {
          if (call.method == 'stopListenForeground') foregroundStops++;
          return null;
        },
      );
      binding.onExit = (type, code) {
        exits++;
        if (exits < 3) throw PlatformException(code: 'exit_failed');
        return AppExitResponse.exit;
      };
      addTearDown(() {
        LinuxPlatform.beforeClose = null;
        binding.onExit = null;
      });

      final platform = LinuxPlatform();
      await platform.onWindowClose();
      await platform.onWindowClose();
      await platform.onWindowClose();

      // Storage is already closed after the first attempt; only the exit
      // request may repeat while the process is still alive.
      expect(exits, 3);
      expect(flushes, 1);
      expect(ttsCalls, 1);
      expect(foregroundStops, 1);
    },
  );

  test(
    'Linux close retries an exit request the engine accepted but did not apply',
    () async {
      final logCount = AppLog.instance.entries.length;
      var flushes = 0;
      var exits = 0;
      LinuxPlatform.beforeClose = () async {
        flushes++;
      };
      LinuxPlatform.exitRetryDelay = Duration.zero;
      binding.onExit = (type, code) {
        exits++;
        return AppExitResponse.exit;
      };
      addTearDown(() {
        LinuxPlatform.beforeClose = null;
        binding.onExit = null;
      });

      final platform = LinuxPlatform();
      await platform.onWindowClose();
      expect(exits, 1);
      // The window is still on screen: the next close must retry instead of
      // returning silently behind the re-entrancy guard.
      await platform.onWindowClose();
      expect(exits, 2);
      expect(flushes, 1);
      final messages = AppLog.instance.entries
          .skip(logCount)
          .where((entry) => entry.tag == 'exit')
          .map((entry) => entry.message);
      expect(messages, [contains('上次应用退出请求未生效')]);
    },
  );

  // These saves exercise Linux libc and /proc, not just the platform override.
  test(
    'Linux backup selection saves bytes, reads and cancels',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const selector = MethodChannel('plugins.flutter.io/file_selector');
      messenger.setMockMethodCallHandler(
        const MethodChannel('window_manager'),
        (_) async => null,
      );
      final directory = await Directory.systemTemp.createTemp('linux-backup-');
      addTearDown(() async {
        messenger.setMockMethodCallHandler(selector, null);
        messenger.setMockMethodCallHandler(
          const MethodChannel('window_manager'),
          null,
        );
        await directory.delete(recursive: true);
      });
      final file = File('${directory.path}/备份.json');
      var cancelled = false;
      var unavailable = false;
      messenger.setMockMethodCallHandler(selector, (call) async {
        if (unavailable) throw PlatformException(code: 'dialog_unavailable');
        if (cancelled) return null;
        final args = call.arguments as Map;
        expect((args['acceptedTypeGroups'] as List).single['extensions'], [
          'json',
        ]);
        if (call.method == 'getSavePath') {
          expect(args['suggestedName'], 'backup.json');
          return file.path;
        }
        expect(call.method, 'openFile');
        return [file.path];
      });
      await LinuxPlatform.install();
      const channel = AppMethodChannel('fqapp/library_backup');
      final bytes = Uint8List.fromList([123, 125]);
      expect(
        await channel.invokeMethod<bool>('saveBackup', {
          'name': 'backup.json',
          'bytes': bytes,
        }),
        isTrue,
      );
      expect(await file.readAsBytes(), bytes);
      expect(await channel.invokeMethod<Uint8List>('openBackup'), bytes);
      await expectLater(
        channel.invokeMethod<Uint8List>('openBackup', {'maxBytes': 1}),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.code,
            'code',
            'file_size',
          ),
        ),
      );
      cancelled = true;
      expect(
        await channel.invokeMethod<bool>('saveBackup', {
          'name': 'backup.json',
          'bytes': Uint8List(0),
        }),
        isFalse,
      );
      expect(await channel.invokeMethod<Uint8List>('openBackup'), isNull);
      expect(await file.readAsBytes(), bytes);
      cancelled = false;
      unavailable = true;
      await expectLater(
        channel.invokeMethod<Uint8List>('openBackup'),
        throwsA(
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'dialog_unavailable',
          ),
        ),
      );
      await expectLater(
        channel.invokeMethod<void>('storeFanqieCapture'),
        throwsA(
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'unsupported_platform',
          ),
        ),
      );
    },
    skip: !Platform.isLinux,
  );

  test(
    'Linux TXT sink saves UTF-8 and reports cancellation and failures',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const selector = MethodChannel('plugins.flutter.io/file_selector');
      const window = MethodChannel('window_manager');
      messenger.setMockMethodCallHandler(window, (_) async => null);
      final directory = await Directory.systemTemp.createTemp(
        'linux-text-export-',
      );
      addTearDown(() async {
        messenger.setMockMethodCallHandler(selector, null);
        messenger.setMockMethodCallHandler(window, null);
        await directory.delete(recursive: true);
      });
      final file = File('${directory.path}/小说与日志.txt');
      String? selectedPath = file.path;
      var unavailable = false;
      messenger.setMockMethodCallHandler(selector, (call) async {
        expect(call.method, 'getSavePath');
        final args = call.arguments as Map;
        expect(args['suggestedName'], '导出.txt');
        expect((args['acceptedTypeGroups'] as List).single['extensions'], [
          'txt',
        ]);
        if (unavailable) {
          throw PlatformException(
            code: 'dialog_unavailable',
            message: '选择器不可用',
          );
        }
        return selectedPath;
      });
      await LinuxPlatform.install();
      const sink = PlatformTxtSink();
      final result = await sink.saveText(fileName: '导出.txt', text: '正文\n日志 😀');
      expect(result.path, file.path);
      expect(result.isPublic, isTrue);
      expect(await file.readAsString(), '正文\n日志 😀');
      selectedPath = null;
      await expectLater(
        sink.saveText(fileName: '导出.txt', text: '取消后不得覆盖'),
        throwsA(
          isA<ExportWriteException>().having(
            (e) => e.message,
            'message',
            '已取消保存',
          ),
        ),
      );
      expect(await file.readAsString(), '正文\n日志 😀');
      unavailable = true;
      await expectLater(
        sink.saveText(fileName: '导出.txt', text: '失败'),
        throwsA(
          isA<ExportWriteException>().having(
            (e) => e.message,
            'message',
            '选择器不可用',
          ),
        ),
      );
      unavailable = false;
      selectedPath = directory.path;
      await expectLater(
        sink.saveText(fileName: '导出.txt', text: '不能写入目录'),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        const AppMethodChannel(
          'fqapp/downloads',
        ).invokeMethod<void>('deleteAll'),
        throwsA(
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'unsupported_platform',
          ),
        ),
      );
    },
    skip: !Platform.isLinux,
  );

  for (final backup in [true, false]) {
    testWidgets(
      'Linux ${backup ? 'backup' : 'text'} requires explicit overwrite confirmation',
      (tester) async {
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const selector = MethodChannel('plugins.flutter.io/file_selector');
        const window = MethodChannel('window_manager');
        final directory = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('overwrite-'),
        ))!;
        final file = File(
          '${directory.path}/export.${backup ? 'json' : 'txt'}',
        );
        await tester.runAsync(() => file.writeAsString('original data'));
        messenger.setMockMethodCallHandler(window, (_) async => null);
        messenger.setMockMethodCallHandler(selector, (_) async => file.path);
        addTearDown(() async {
          messenger.setMockMethodCallHandler(selector, null);
          messenger.setMockMethodCallHandler(window, null);
          await directory.delete(recursive: true);
        });
        await tester.runAsync(LinuxPlatform.install);
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: DesktopPlatform.navigatorKey,
            home: const Scaffold(),
          ),
        );
        Object? result;
        Object? failure;
        Future<void>? saving;
        Future<void> startSave() async {
          result = null;
          failure = null;
          await tester.runAsync(() async {
            saving =
                AppMethodChannel(
                      backup ? 'fqapp/library_backup' : 'fqapp/downloads',
                    )
                    .invokeMethod<dynamic>(
                      backup ? 'saveBackup' : 'saveText',
                      backup
                          ? {
                              'name': 'backup.json',
                              'bytes': Uint8List.fromList([123, 125]),
                            }
                          : {'fileName': 'log.txt', 'text': 'export log 😀'},
                    )
                    .then<void>(
                      (value) => result = value,
                      onError: (Object error) {
                        failure = error;
                      },
                    );
            await Future<void>.delayed(const Duration(milliseconds: 50));
          });
          await tester.pumpAndSettle();
        }

        for (final dismiss in ['取消', 'barrier']) {
          await startSave();
          expect(find.text('覆盖已有文件？'), findsOneWidget);
          expect(find.textContaining(file.path), findsOneWidget);
          expect(await tester.runAsync(file.readAsString), 'original data');
          if (dismiss == '取消') {
            await tester.tap(find.text('取消'));
          } else {
            await tester.tapAt(const Offset(5, 5));
          }
          await tester.pumpAndSettle();
          await tester.runAsync(() => saving!);
          if (backup) {
            expect(result, isFalse);
            expect(failure, isNull);
          } else {
            expect(
              failure,
              isA<PlatformException>().having(
                (e) => e.code,
                'code',
                'cancelled',
              ),
            );
          }
          expect(await tester.runAsync(file.readAsString), 'original data');
        }

        await startSave();
        await tester.tap(find.text('覆盖'));
        await tester.pumpAndSettle();
        await tester.runAsync(() => saving!);
        expect(failure, isNull);
        expect(result, backup ? true : {'path': file.path, 'public': true});
        expect(
          await tester.runAsync(file.readAsString),
          backup ? '{}' : 'export log 😀',
        );

        await startSave();
        await tester.runAsync(() async {
          final replacement = File('${directory.path}/replacement');
          await replacement.writeAsString('replacement must survive');
          await replacement.rename(file.path);
        });
        await tester.tap(find.text('覆盖'));
        await tester.pumpAndSettle();
        await tester.runAsync(() => saving!);
        expect(
          failure,
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'file_changed',
          ),
        );
        expect(
          await tester.runAsync(file.readAsString),
          'replacement must survive',
        );

        await startSave();
        await tester.runAsync(
          () => file.writeAsString('edited during confirmation'),
        );
        await tester.tap(find.text('覆盖'));
        await tester.pumpAndSettle();
        await tester.runAsync(() => saving!);
        expect(
          failure,
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'file_changed',
          ),
        );
        expect(
          await tester.runAsync(file.readAsString),
          'edited during confirmation',
        );

        await tester.runAsync(() async {
          final target = File('${directory.path}/link-target');
          await target.writeAsString('symlink target must survive');
          await file.delete();
          await Link(file.path).create(target.path);
        });
        await startSave();
        await tester.runAsync(() => saving!);
        expect(failure, isA<FileSystemException>());
        expect(find.text('覆盖已有文件？'), findsNothing);
        expect(
          await tester.runAsync(file.readAsString),
          'symlink target must survive',
        );
        await tester.runAsync(() async {
          await file.delete();

          await file.writeAsString('no navigator must preserve this');
        });
        await tester.pumpWidget(const SizedBox.shrink());
        await startSave();
        await tester.runAsync(() => saving!);
        expect(
          failure,
          isA<PlatformException>().having((e) => e.code, 'code', 'not_ready'),
        );
        expect(
          await tester.runAsync(file.readAsString),
          'no navigator must preserve this',
        );
      },
      variant: TargetPlatformVariant({TargetPlatform.linux}),
      skip: !Platform.isLinux,
    );
  }

  test('Windows saves existing files using native selector approval', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const selector = MethodChannel('plugins.flutter.io/file_selector');
    final directory = await Directory.systemTemp.createTemp('windows-save-');
    final file = File('${directory.path}/log.txt');
    await file.writeAsString('old log');
    messenger.setMockMethodCallHandler(selector, (_) async => file.path);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(selector, null);
      await directory.delete(recursive: true);
    });
    expect(
      await DesktopPlatform.instance.invoke('fqapp/downloads', 'saveText', {
        'fileName': 'log.txt',
        'text': 'new log',
      }),
      {'path': file.path, 'public': true},
    );
    expect(await file.readAsString(), 'new log');
  });

  test('platform adapters preserve typed bytes and errors', () async {
    final bytes = Uint8List.fromList([1, 2, 3]);
    PlatformChannels.invoke = (channel, method, args) async {
      expect(channel, 'fqapp/library_backup');
      if (method == 'openBackup') return bytes;
      throw PlatformException(code: 'cancelled');
    };
    const channel = AppMethodChannel('fqapp/library_backup');
    expect(await channel.invokeMethod<Uint8List>('openBackup'), same(bytes));
    await expectLater(
      channel.invokeMethod<void>('saveBackup'),
      throwsA(isA<PlatformException>()),
    );
  });

  test('TXT decoder preserves Unicode and UTF16 BOM', () {
    expect(
      decodeDesktopText(
        Uint8List.fromList([0xef, 0xbb, 0xbf, 0xe4, 0xb8, 0xad]),
      ),
      '中',
    );
    expect(
      decodeDesktopText(Uint8List.fromList([0xff, 0xfe, 0x2d, 0x4e])),
      '中',
    );
    expect(
      decodeDesktopText(Uint8List.fromList([0xfe, 0xff, 0x4e, 0x2d])),
      '中',
    );
  });

  testWidgets(
    'desktop directory filters and selects original chapter indices',
    (tester) async {
      int? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DesktopChapterSidebar(
              chapters: [
                for (var i = 0; i < 5; i++)
                  Chapter(itemId: '$i', title: '第 $i 章', volumeName: ''),
              ],
              currentIndex: 2,
              onSelected: (index) => selected = index,
            ),
          ),
        ),
      );
      await tester.enterText(find.byType(TextField), '3');
      await tester.pump();
      expect(find.text('第 2 章'), findsNothing);
      await tester.tap(find.text('第 3 章'));
      expect(selected, 3);
    },
  );

  // 回归：Windows 短剧 feed 起播第一集时窗口只有静态封面，media_kit 的
  // VideoController 等的 post-frame 回调没人请求帧，Player.open 一直挂起。
  testWidgets(
    'desktop player requests the frame media_kit waits for on an idle window',
    (tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.binding.hasScheduledFrame, isFalse);

      var controllerInitialized = false;
      // Same deferral media_kit_video's VideoController constructor uses.
      tester.binding.addPostFrameCallback((_) => controllerInitialized = true);
      expect(
        tester.binding.hasScheduledFrame,
        isFalse,
        reason: 'addPostFrameCallback alone never requests a frame',
      );

      requestVideoControllerFrame();
      expect(tester.binding.hasScheduledFrame, isTrue);
      await tester.pump();
      expect(controllerInitialized, isTrue);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.linux,
    }),
  );
}
