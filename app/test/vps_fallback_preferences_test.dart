import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/secure_key_storage.dart';
import 'package:fqapp/services/vps_fallback_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FailingSecureKeyStorage implements SecureKeyStorage {
  @override
  Future<String?> read(String key) async => null;

  @override
  Future<void> write(String key, String value) async {
    throw StateError('secure storage unavailable');
  }

  @override
  Future<void> delete(String key) async {
    throw StateError('secure storage unavailable');
  }
}

void main() {
  late InMemorySecureKeyStorage secureStorage;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    secureStorage = InMemorySecureKeyStorage();
    VpsFallbackPreferences.instance.resetForTest(secretStorage: secureStorage);
  });

  tearDown(() {
    VpsFallbackPreferences.instance.resetForTest();
  });

  group('VpsFallbackConfig.validateUrl', () {
    test('accepts valid HTTPS origins and exact loopback HTTP origins', () {
      for (final valid in [
        'https://example.com',
        'https://example.com/',
        'https://api.example.com:8443',
        'http://127.0.0.1:18922',
        'http://localhost:8080',
        'http://LOCALHOST:8080/',
        '  https://vps.example.com  ',
      ]) {
        expect(
          VpsFallbackConfig.validateUrl(valid),
          isNull,
          reason: 'expected valid: $valid',
        );
      }
    });

    test(
      'rejects empty, non-loopback HTTP, lookalikes, and non-origin URLs',
      () {
        for (final invalid in [
          '',
          '   ',
          'not-a-url',
          'https://example.com with space',
          'http://api.example.com',
          'http://192.168.1.10:8080',
          'http://localhost.attacker.com',
          'http://127.0.0.1.attacker.com:8080',
          'https://user:pass@example.com',
          'https://user@example.com',
          'https://example.com?foo=bar',
          'https://example.com#section',
          'https://example.com/api',
          'https://example.com/v1/health',
          'ftp://example.com',
          'https://:443',
          'https://example.com:0',
          'https://example.com:70000',
        ]) {
          expect(
            VpsFallbackConfig.validateUrl(invalid),
            isNotNull,
            reason: 'expected rejected: $invalid',
          );
        }
      },
    );
  });

  group('Origin-bound built-in HMAC secret protection', () {
    const builtIn = 'built-in-default-secret-value';

    test('default server URL is https://api.tttq.de', () {
      expect(VpsFallbackConfig.defaultServerUrl, 'https://api.tttq.de');
      expect(const VpsFallbackConfig().serverUrl, 'https://api.tttq.de');
      // Built-in secret binds to the new default origin only.
      const defaultCfg = VpsFallbackConfig(serverUrl: 'https://api.tttq.de');
      const customCfg = VpsFallbackConfig(
        serverUrl: 'https://custom.example.com',
      );
      expect(
        defaultCfg.effectiveSecret('', builtInSecretOverride: builtIn),
        builtIn,
      );
      expect(
        customCfg.effectiveSecret('', builtInSecretOverride: builtIn),
        isEmpty,
      );
    });

    test(
      'never leaks built-in secret to a custom host when customSecret empty',
      () {
        for (final customHost in [
          'https://custom.example.com',
          'https://api.tttq.de:8443',
          'https://api.tttq.de.evil.example.com',
          'http://127.0.0.1:18922',
          'http://localhost:8080',
        ]) {
          final cfg = VpsFallbackConfig(serverUrl: customHost);
          expect(
            cfg.effectiveSecret('', builtInSecretOverride: builtIn),
            isEmpty,
            reason: 'built-in secret must not apply to $customHost',
          );
        }
      },
    );

    test(
      'uses built-in secret for default origin including default port/case',
      () {
        final defaultUri = Uri.parse(VpsFallbackConfig.defaultServerUrl);
        final upperWithPort =
            '${defaultUri.scheme.toUpperCase()}://${defaultUri.host.toUpperCase()}:'
            '${defaultUri.scheme == 'https' ? 443 : 80}/';

        const defaultCfg = VpsFallbackConfig(
          serverUrl: VpsFallbackConfig.defaultServerUrl,
        );
        final normalizedVariantCfg = VpsFallbackConfig(
          serverUrl: upperWithPort,
        );

        expect(
          defaultCfg.effectiveSecret('', builtInSecretOverride: builtIn),
          builtIn,
        );
        expect(
          normalizedVariantCfg.effectiveSecret(
            '   ',
            builtInSecretOverride: builtIn,
          ),
          builtIn,
        );
      },
    );

    test('explicit customSecret always wins over built-in secret', () {
      const defaultCfg = VpsFallbackConfig(
        serverUrl: VpsFallbackConfig.defaultServerUrl,
      );
      const customCfg = VpsFallbackConfig(
        serverUrl: 'https://selfhosted.example.com',
      );

      expect(
        defaultCfg.effectiveSecret(
          '  my-override-secret  ',
          builtInSecretOverride: builtIn,
        ),
        'my-override-secret',
      );
      expect(
        customCfg.effectiveSecret(
          'selfhosted-secret',
          builtInSecretOverride: builtIn,
        ),
        'selfhosted-secret',
      );
    });
  });

  group('SharedPreferences & InMemorySecureKeyStorage persistence', () {
    test(
      'round-trips config and customSecret via save / loadFrom / loadSecret',
      () async {
        final prefs = VpsFallbackPreferences.instance;
        await prefs.save(
          const VpsFallbackConfig(
            mode: BackendRouteMode.vpsOnly,
            serverUrl: 'https://vps.example.com///',
            failureThreshold: 5,
            recoveryIntervalSeconds: 90,
          ),
          customSecret: '  super-secret-hmac-key  ',
        );

        expect(prefs.config.value.mode, BackendRouteMode.vpsOnly);
        expect(prefs.config.value.serverUrl, 'https://vps.example.com');
        expect(prefs.config.value.failureThreshold, 5);
        expect(prefs.config.value.recoveryIntervalSeconds, 90);
        expect(prefs.customSecret.value, 'super-secret-hmac-key');
        expect(prefs.isVpsReady, isTrue);
        expect(
          await secureStorage.read(VpsFallbackPreferences.secretKey),
          'super-secret-hmac-key',
        );

        // Simulate cold restart using the same backing stores.
        prefs.resetForTest(secretStorage: secureStorage);
        expect(prefs.config.value, const VpsFallbackConfig());
        expect(prefs.customSecret.value, isEmpty);

        final sp = await SharedPreferences.getInstance();
        prefs.loadFrom(sp);
        expect(prefs.config.value.mode, BackendRouteMode.vpsOnly);
        expect(prefs.config.value.serverUrl, 'https://vps.example.com');
        expect(prefs.config.value.failureThreshold, 5);
        expect(prefs.config.value.recoveryIntervalSeconds, 90);

        final loadedSecret = await prefs.loadSecret();
        expect(loadedSecret, 'super-secret-hmac-key');
        expect(prefs.customSecret.value, 'super-secret-hmac-key');
        expect(prefs.isVpsReady, isTrue);

        // Clearing customSecret deletes it from secure storage.
        await prefs.save(prefs.config.value, customSecret: '   ');
        expect(prefs.customSecret.value, isEmpty);
        expect(
          await secureStorage.read(VpsFallbackPreferences.secretKey),
          isNull,
        );
        expect(prefs.isVpsReady, isFalse);
      },
    );

    test(
      'save rejects invalid URL without overwriting stored config',
      () async {
        final prefs = VpsFallbackPreferences.instance;
        await prefs.save(
          const VpsFallbackConfig(
            mode: BackendRouteMode.localOnly,
            serverUrl: 'https://good.example.com',
          ),
          customSecret: 'good-secret',
        );

        await expectLater(
          prefs.save(
            const VpsFallbackConfig(
              mode: BackendRouteMode.vpsOnly,
              serverUrl: 'http://evil.example.com',
            ),
            customSecret: 'bad-secret',
          ),
          throwsA(isA<FormatException>()),
        );

        expect(prefs.config.value.mode, BackendRouteMode.localOnly);
        expect(prefs.config.value.serverUrl, 'https://good.example.com');
        expect(prefs.customSecret.value, 'good-secret');
      },
    );

    test(
      'loadFrom recovers cleanly from corrupt JSON or invalid stored fields',
      () async {
        SharedPreferences.setMockInitialValues({
          VpsFallbackPreferences.prefsKey: '{not valid json',
        });
        var sp = await SharedPreferences.getInstance();
        final prefs = VpsFallbackPreferences.instance;
        prefs.loadFrom(sp);
        expect(prefs.config.value, const VpsFallbackConfig());

        SharedPreferences.setMockInitialValues({
          VpsFallbackPreferences.prefsKey: jsonEncode({
            'mode': 'vps_only',
            'server_url': 'http://non-loopback.example.com',
            'failure_threshold': 0,
            'recovery_interval_seconds': 1,
          }),
        });
        sp = await SharedPreferences.getInstance();
        prefs.loadFrom(sp);
        expect(prefs.config.value.mode, BackendRouteMode.vpsOnly);
        expect(
          prefs.config.value.serverUrl,
          VpsFallbackConfig.defaultServerUrl,
        );
        expect(
          prefs.config.value.failureThreshold,
          VpsFallbackConfig.defaultFailureThreshold,
        );
        expect(
          prefs.config.value.recoveryIntervalSeconds,
          VpsFallbackConfig.defaultRecoveryInterval.inSeconds,
        );
      },
    );

    test(
      'resetForTest resets in-memory state and allows storage swap',
      () async {
        final prefs = VpsFallbackPreferences.instance;
        await prefs.save(
          const VpsFallbackConfig(
            mode: BackendRouteMode.localOnly,
            serverUrl: 'http://127.0.0.1:18922',
          ),
          customSecret: 'secret-a',
        );
        final freshStorage = InMemorySecureKeyStorage();
        prefs.resetForTest(secretStorage: freshStorage);

        expect(prefs.config.value, const VpsFallbackConfig());
        expect(prefs.customSecret.value, isEmpty);
        expect(await prefs.loadSecret(), isEmpty);
      },
    );
  });

  group('resolveEffectiveSecretForUrl & atomic save', () {
    test('默认线路留空使用内置密钥，保存和重启后不写入自定义密钥', () async {
      final prefs = VpsFallbackPreferences.instance;
      void restart() => prefs.resetForTest(
        secretStorage: secureStorage,
        builtInSecretOverride: 'test-built-in',
      );
      restart();
      await prefs.save(const VpsFallbackConfig(), customSecret: 'old-custom');
      const url = 'https://API.TTTQ.DE:443/';
      expect(prefs.resolveEffectiveSecretForUrl(url), 'old-custom');
      expect(
        prefs.resolveEffectiveSecretForUrl(url, secretOverride: '  '),
        'test-built-in',
      );
      expect(prefs.isVpsReadyFor(serverUrl: url, secretOverride: ''), isTrue);

      await prefs.save(
        const VpsFallbackConfig(serverUrl: url),
        customSecret: '',
      );
      expect(prefs.isVpsReady, isTrue);
      expect(prefs.effectiveSecret, 'test-built-in');
      expect(
        await secureStorage.read(VpsFallbackPreferences.secretKey),
        isNull,
      );

      restart();
      await prefs.ensureLoaded();
      expect(prefs.hasCustomSecretHint, isFalse);
      expect(prefs.customSecret.value, isEmpty);
      expect(prefs.isVpsReady, isTrue);
      expect(prefs.effectiveSecret, 'test-built-in');
    });

    test('自建地址和不同端口留空时不能使用内置密钥或草稿清空前的密钥', () async {
      final prefs = VpsFallbackPreferences.instance;
      prefs.resetForTest(
        secretStorage: secureStorage,
        builtInSecretOverride: 'test-built-in',
      );
      await prefs.save(const VpsFallbackConfig(), customSecret: 'old-custom');
      for (final url in [
        'https://custom.example.com',
        'https://api.tttq.de:8443',
      ]) {
        expect(
          prefs.isVpsReadyFor(serverUrl: url, secretOverride: ' '),
          isFalse,
        );
        expect(
          prefs.resolveEffectiveSecretForUrl(url, secretOverride: ''),
          isEmpty,
        );
        expect(
          prefs.isVpsReadyFor(serverUrl: url, secretOverride: 'own-key'),
          isTrue,
        );
        await prefs.save(VpsFallbackConfig(serverUrl: url), customSecret: '');
        expect(prefs.isVpsReady, isFalse);
        expect(prefs.effectiveSecret, isEmpty);
      }
    });

    test('构建时的密钥同时用于默认地址的草稿和已保存配置', () {
      const key = String.fromEnvironment('FQAPP_VPS_HMAC_SECRET');
      final prefs = VpsFallbackPreferences.instance;
      expect(prefs.isVpsReady, key.trim().isNotEmpty);
      expect(
        prefs.isVpsReadyFor(
          serverUrl: VpsFallbackConfig.defaultServerUrl,
          secretOverride: '',
        ),
        key.trim().isNotEmpty,
      );
    });

    test(
      'resolves explicit/saved secret and rejects origin-mismatched host',
      () async {
        final prefs = VpsFallbackPreferences.instance;
        await prefs.save(
          const VpsFallbackConfig(serverUrl: 'https://vps.example.com'),
          customSecret: '  saved-secret  ',
        );
        expect(
          prefs.resolveEffectiveSecretForUrl('https://other.example.com'),
          'saved-secret',
        );
        expect(
          prefs.resolveEffectiveSecretForUrl(
            'https://other.example.com',
            secretOverride: '  override-secret  ',
          ),
          'override-secret',
        );
        expect(
          prefs.isVpsReadyFor(serverUrl: 'https://other.example.com'),
          isTrue,
        );
        expect(
          prefs.isVpsReadyFor(serverUrl: 'not-a-url', secretOverride: 'secret'),
          isFalse,
        );

        prefs.resetForTest(secretStorage: InMemorySecureKeyStorage());
        expect(
          prefs.resolveEffectiveSecretForUrl('https://other.example.com'),
          isEmpty,
        );
        expect(
          prefs.resolveEffectiveSecretForUrl(
            'https://other.example.com',
            secretOverride: '   ',
          ),
          isEmpty,
        );
        expect(
          prefs.isVpsReadyFor(serverUrl: 'https://other.example.com'),
          isFalse,
        );
      },
    );

    test(
      'notifies config and secret listeners only after both values change',
      () async {
        final prefs = VpsFallbackPreferences.instance;
        final observed = <({String url, String secret})>[];
        void record() => observed.add((
          url: prefs.config.value.serverUrl,
          secret: prefs.customSecret.value,
        ));
        prefs.config.addListener(record);
        prefs.customSecret.addListener(record);

        await prefs.save(
          const VpsFallbackConfig(serverUrl: 'https://new.example.com'),
          customSecret: 'new-secret',
        );

        expect(observed, isNotEmpty);
        for (final entry in observed) {
          expect(entry.url, 'https://new.example.com');
          expect(entry.secret, 'new-secret');
        }
      },
    );

    test(
      'save leaves SharedPreferences and memory untouched when secure storage fails',
      () async {
        final prefs = VpsFallbackPreferences.instance;
        await prefs.save(
          const VpsFallbackConfig(
            mode: BackendRouteMode.localOnly,
            serverUrl: 'https://good.example.com',
            failureThreshold: 4,
          ),
          customSecret: 'good-secret',
        );
        final sp = await SharedPreferences.getInstance();
        final storedBefore = sp.getString(VpsFallbackPreferences.prefsKey);
        final storedSecretBefore = await secureStorage.read(
          VpsFallbackPreferences.secretKey,
        );

        final failing = _FailingSecureKeyStorage();
        prefs.resetForTest(secretStorage: failing);
        var notifications = 0;
        void listener() => notifications++;
        prefs.config.addListener(listener);
        prefs.customSecret.addListener(listener);

        await expectLater(
          prefs.save(
            const VpsFallbackConfig(
              mode: BackendRouteMode.vpsOnly,
              serverUrl: 'https://evil.example.com',
            ),
            customSecret: 'new-secret',
          ),
          throwsA(isA<StateError>()),
        );
        await expectLater(
          prefs.save(const VpsFallbackConfig(), customSecret: '   '),
          throwsA(isA<StateError>()),
        );

        expect(
          (await SharedPreferences.getInstance()).getString(
            VpsFallbackPreferences.prefsKey,
          ),
          storedBefore,
        );
        expect(
          await secureStorage.read(VpsFallbackPreferences.secretKey),
          storedSecretBefore,
        );
        expect(prefs.config.value, const VpsFallbackConfig());
        expect(prefs.customSecret.value, isEmpty);
        expect(notifications, 0);
        prefs.config.removeListener(listener);
        prefs.customSecret.removeListener(listener);
      },
    );

    test(
      'skips secure storage read on fresh install without custom secret hint',
      () async {
        final prefs = VpsFallbackPreferences.instance;
        // Simulate production default (no injected test storage) with empty SP.
        prefs.resetForTest();
        SharedPreferences.setMockInitialValues({});
        await prefs.ensureLoaded();
        expect(prefs.hasCustomSecretHint, isFalse);
        expect(prefs.customSecret.value, isEmpty);

        // Once saved with a secret, hasCustomSecretHint persists across loads.
        prefs.resetForTest(secretStorage: secureStorage);
        await prefs.save(
          const VpsFallbackConfig(serverUrl: 'https://vps.example.com'),
          customSecret: 'persisted-secret',
        );
        expect(prefs.hasCustomSecretHint, isTrue);

        final sp = await SharedPreferences.getInstance();
        prefs.resetForTest(secretStorage: secureStorage);
        prefs.loadFrom(sp);
        expect(prefs.hasCustomSecretHint, isTrue);
        expect(await prefs.loadSecret(), 'persisted-secret');
      },
    );
  });

  group('Persistent per-install instance ID', () {
    test('loadFrom generates 32 lowercase hex, persists it, and reuses it '
        'across restarts', () async {
      final prefs = VpsFallbackPreferences.instance;
      SharedPreferences.setMockInitialValues({});
      var sp = await SharedPreferences.getInstance();
      prefs.loadFrom(sp);
      final generated = prefs.instanceId;
      expect(generated, matches(RegExp(r'^[0-9a-f]{32}$')));
      // loadFrom persists fire-and-forget; flush microtasks.
      await Future<void>.delayed(Duration.zero);
      expect(sp.getString(VpsFallbackPreferences.instanceIdKey), generated);

      // Simulate cold restart against the same backing store.
      prefs.resetForTest(secretStorage: secureStorage);
      sp = await SharedPreferences.getInstance();
      prefs.loadFrom(sp);
      expect(prefs.instanceId, generated);
    });

    test('adopts valid persisted ID, regenerates invalid one', () async {
      const seeded = '0123456789abcdef0123456789abcdef';
      final prefs = VpsFallbackPreferences.instance;
      SharedPreferences.setMockInitialValues({
        VpsFallbackPreferences.instanceIdKey: seeded,
      });
      var sp = await SharedPreferences.getInstance();
      prefs.loadFrom(sp);
      expect(prefs.instanceId, seeded);

      prefs.resetForTest(secretStorage: secureStorage);
      SharedPreferences.setMockInitialValues({
        VpsFallbackPreferences.instanceIdKey: 'NOT-A-VALID-ID',
      });
      sp = await SharedPreferences.getInstance();
      prefs.loadFrom(sp);
      expect(prefs.instanceId, matches(RegExp(r'^[0-9a-f]{32}$')));
      expect(prefs.instanceId, isNot(seeded));
    });

    test('save persists the instance ID alongside the config', () async {
      final prefs = VpsFallbackPreferences.instance;
      await prefs.save(
        const VpsFallbackConfig(serverUrl: 'https://vps.example.com'),
        customSecret: 'some-secret',
      );
      final sp = await SharedPreferences.getInstance();
      expect(
        sp.getString(VpsFallbackPreferences.instanceIdKey),
        prefs.instanceId,
      );
      expect(prefs.instanceId, matches(RegExp(r'^[0-9a-f]{32}$')));
    });
  });
}
