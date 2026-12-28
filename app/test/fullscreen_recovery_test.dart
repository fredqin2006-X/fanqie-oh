import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:fqapp/services/desktop_platform.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/player_page.dart';
import 'package:fqapp/services/native_player.dart';
import 'package:fqapp/services/quality_memory.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/controlled_player.dart';
import 'support/flutter_test_compat.dart';

void main() {
  for (final secondFailure in [false, true]) {
    testWidgets(
      'Windows playback page respects decoder retry, second failure=$secondFailure',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          SharedPreferences.setMockInitialValues({});
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(
                const MethodChannel('fqapp/native_player'),
                (call) async => null,
              );
          await tester.binding.setSurfaceSize(const Size(1280, 800));
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          QualityMemory.remember('mixed', '720P');
          const failed = 'https://example.invalid/hevc720.mp4';
          const good = 'https://example.invalid/avc1080.mp4';
          const third = 'https://example.invalid/other480.mp4';
          final players = <ControlledNativePlayer>[];
          var requests = 0;
          await tester.pumpWidget(
            MaterialApp(
              home: PlayerPage(
                bookId: 'mixed',
                title: '兼容流选择',
                eps: [Chapter(itemId: '1', title: '第1集', volumeName: '')],
                startIndex: 0,
                historyStore: ControlledReaderStore(),
                contentLoader: (_) async {
                  final retry = ++requests == 2;
                  return {
                    'video_url': retry ? good : failed,
                    'key_hex': retry ? 'avc-key' : 'hevc-key',
                    'variants': [
                      if (retry)
                        {
                          'name': '1080P',
                          'url': good,
                          'height': 1080,
                          'key_hex': 'avc-key',
                        },
                      {
                        'name': '720P',
                        'url': failed,
                        'height': 720,
                        'key_hex': 'hevc-key',
                      },
                      {
                        'name': '480P',
                        'url': third,
                        'height': 480,
                        'key_hex': 'third-key',
                      },
                    ],
                  };
                },
                playerFactory: () {
                  final player = ControlledNativePlayer(hasFirstFrame: false);
                  players.add(player);
                  return player;
                },
              ),
            ),
          );
          await _flush(tester);
          expect(players.single.calls, contains('create:$failed'));
          players.single.errors.add(
            NativePlaybackException.fromEvent(
              desktopPlaybackFailure('Failed to initialize a video decoder'),
            ),
          );
          await _flush(tester);
          expect(requests, 2);
          expect(players, hasLength(2));
          expect(QualityMemory.nameFor('mixed'), '720P');
          expect(players.last.calls, contains('create:$good'));
          expect(players.last.createdKeys, ['avc-key']);
          if (secondFailure) {
            final error = NativePlaybackException.fromEvent(
              desktopPlaybackFailure('Failed to initialize a video decoder'),
            );
            players.last.errors.add(error);
            players.last.errors.add(error);
            await _flush(tester);
            expect(players, hasLength(3));
            expect(players.last.calls, contains('create:$third'));
            expect(players.last.createdKeys, ['third-key']);
            players.last.errors.add(error);
            await _flush(tester);
            expect(requests, 3);
            expect(players, hasLength(3));
            expect(QualityMemory.nameFor('mixed'), '720P');
            await tester.tap(find.widgetWithText(OutlinedButton, '重试'));
            // Let the playback surface's double-tap recognizer settle.
            await tester.pump(const Duration(milliseconds: 350));
            await _flush(tester);
            expect(players, hasLength(4));
            expect(players.last.calls, contains('create:$failed'));
            expect(players.last.createdKeys, ['hevc-key']);
          }
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await _flush(tester);
          await tester.binding.setSurfaceSize(null);
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(
                const MethodChannel('fqapp/native_player'),
                null,
              );
          QualityMemory.clearForTesting();
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  }
}

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 16));
}
