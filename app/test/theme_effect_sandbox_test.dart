import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/theme_effect_sandbox.dart';
import 'package:fqapp/services/theme_launcher_icon.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ThemeEffectSandboxValidator (Phase 3 PoC)', () {
    test('rejects network access payloads', () {
      for (final payload in const [
        'fetch("https://evil.example/a")',
        'const ws = new WebSocket("wss://x");',
        'url = "http://127.0.0.1:8080/leak"',
      ]) {
        final result = ThemeEffectSandboxValidator.validate(
          ThemeEffectDescriptor(kind: 'shader', source: payload),
        );
        expect(result.allowed, isFalse);
        expect(result.requiresImportWarning, isTrue);
        expect(result.rejectionReason, contains('网络'));
      }
    });

    test('rejects filesystem and platform channel payloads', () {
      final ioResult = ThemeEffectSandboxValidator.validate(
        const ThemeEffectDescriptor(
          kind: 'declarative',
          source: 'import "dart:io"; File("/etc/passwd")',
        ),
      );
      expect(ioResult.allowed, isFalse);
      expect(ioResult.rejectionReason, contains('文件'));

      final channelResult = ThemeEffectSandboxValidator.validate(
        const ThemeEffectDescriptor(
          kind: 'declarative',
          source: 'MethodChannel("fqapp/secure_keys")',
        ),
      );
      expect(channelResult.allowed, isFalse);
      expect(channelResult.rejectionReason, contains('平台通道'));
    });

    test('rejects oversized payloads above 64 KB', () {
      final huge = 'a' * (ThemeEffectSandboxValidator.maxPayloadBytes + 1);
      final result = ThemeEffectSandboxValidator.validate(
        ThemeEffectDescriptor(kind: 'shader', source: huge),
      );
      expect(result.allowed, isFalse);
      expect(result.rejectionReason, contains('64 KB'));
    });

    test('allows clean declarative/shader effect and flags import warning', () {
      const clean = ThemeEffectDescriptor(
        kind: 'shader',
        source:
            'uniform float uTime; uniform vec2 uSize; vec4 main(vec2 p){ return vec4(p/uSize, 0.5, 1.0); }',
      );
      final result = ThemeEffectSandboxValidator.validate(clean);
      expect(result.allowed, isTrue);
      expect(result.requiresImportWarning, isTrue);
      expect(result.rejectionReason, isNull);
    });
  });

  group('ThemeEffectCircuitBreaker (Phase 3 PoC)', () {
    test('trips immediately on hard frame timeout and falls back', () {
      final breaker = ThemeEffectCircuitBreaker(fallbackMode: 'gradient');
      breaker.recordFrameDuration(const Duration(milliseconds: 20));
      expect(breaker.isTripped, isTrue);
      expect(breaker.fallbackReason, contains('超时'));
      expect(breaker.resolveEffectiveMode(requestedMode: 'custom'), 'gradient');
    });

    test('trips after 3 consecutive soft budget overruns', () {
      final breaker = ThemeEffectCircuitBreaker(fallbackMode: 'none');
      breaker.recordFrameDuration(const Duration(milliseconds: 6));
      breaker.recordFrameDuration(const Duration(milliseconds: 6));
      expect(breaker.isTripped, isFalse);
      breaker.recordFrameDuration(const Duration(milliseconds: 6));
      expect(breaker.isTripped, isTrue);
      expect(breaker.resolveEffectiveMode(requestedMode: 'custom'), 'none');
    });

    test(
      'trips after 3 consecutive low-FPS samples and on thrown exception',
      () {
        final fpsBreaker = ThemeEffectCircuitBreaker();
        fpsBreaker.recordFpsSample(40);
        fpsBreaker.recordFpsSample(38);
        expect(fpsBreaker.isTripped, isFalse);
        fpsBreaker.recordFpsSample(35);
        expect(fpsBreaker.isTripped, isTrue);
        expect(fpsBreaker.fallbackReason, contains('45 fps'));

        final errBreaker = ThemeEffectCircuitBreaker();
        final ok = errBreaker.runGuardedFrame(() => throw StateError('boom'));
        expect(ok, isFalse);
        expect(errBreaker.isTripped, isTrue);
        expect(errBreaker.fallbackReason, contains('boom'));
        expect(
          errBreaker.resolveEffectiveMode(requestedMode: 'custom'),
          'gradient',
        );
      },
    );

    test('respects e-ink, reduced motion and background bypasses', () {
      final breaker = ThemeEffectCircuitBreaker(fallbackMode: 'gradient');
      expect(
        breaker.resolveEffectiveMode(requestedMode: 'custom', einkMode: true),
        'none',
      );
      expect(
        breaker.resolveEffectiveMode(
          requestedMode: 'custom',
          reducedMotion: true,
        ),
        'gradient',
      );
      expect(
        breaker.resolveEffectiveMode(
          requestedMode: 'custom',
          backgrounded: true,
        ),
        'gradient',
      );
      expect(breaker.isTripped, isFalse);
    });
  });

  group('ThemeLauncherIconService', () {
    const channel = MethodChannel('fqapp/launcher_icon');

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      ThemeLauncherIconService.resetCacheForTest();
    });

    test(
      'syncs icon to native channel and deduplicates repeated calls',
      () async {
        final calls = <MethodCall>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              calls.add(call);
              if (call.method == 'isSupported') return true;
              if (call.method == 'setIcon') return true;
              if (call.method == 'getIcon') return 'study';
              return null;
            });

        expect(await ThemeLauncherIconService.isSupported(), isTrue);
        expect(await ThemeLauncherIconService.syncIcon('study'), isTrue);
        // Duplicate call is deduplicated without hitting native again.
        expect(await ThemeLauncherIconService.syncIcon('study'), isTrue);
        expect(await ThemeLauncherIconService.currentIcon(), 'study');
        expect(calls.where((c) => c.method == 'setIcon').length, 1);
        expect(
          calls.firstWhere((c) => c.method == 'setIcon').arguments,
          'study',
        );
      },
    );

    test('degrades safely when native channel is absent', () async {
      ThemeLauncherIconService.resetCacheForTest();
      expect(await ThemeLauncherIconService.isSupported(), isFalse);
      expect(await ThemeLauncherIconService.currentIcon(), 'default');
      expect(await ThemeLauncherIconService.syncIcon('archive'), isFalse);
    });
  });
}
