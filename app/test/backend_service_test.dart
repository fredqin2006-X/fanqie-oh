import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/services/network_proxy_preferences.dart';
import 'package:fqapp/services/backend_service.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/core_library_manager.dart';
import 'package:fqapp/services/failover_backend_transport.dart';
import 'package:fqapp/services/secure_key_storage.dart';
import 'package:fqapp/services/vps_backend_transport.dart';
import 'package:fqapp/services/vps_fallback_preferences.dart';

/// Lifecycle tests for the Rust-backed [BackendService].
///
/// The Go/JNI/process assumptions of the previous suite are replaced by the
/// equivalent Rust guarantees: in-process initialization, idempotent start,
/// a health gate on the loopback adapter, generation-isolated stop/restart, and
/// runtime asset deployment that never clobbers the registered device pool.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  BackendService? created;

  /// Wall-clock budgets for the happy-path tests.
  ///
  /// These are not assertions: a passing start here only has to *finish*
  /// before the budget lapses, and deployment plus the loopback health gate
  /// does real file and socket work on a loaded CI runner. The old 2 s startup
  /// budget made an unrelated PR's Windows job fail with
  /// `Bad state: backend failed to start (startup timeout)` while the same test
  /// passed locally. The timeout *semantics* are pinned elsewhere by the two
  /// fake-async tests, which pass their own explicit budget and elapse it.
  BackendService createBackend({
    AssetBundle? assets,
    Duration timeout = const Duration(seconds: 10),
    Duration shutdownTimeout = const Duration(seconds: 10),
    BackendTransport? transport,
    Stopwatch Function()? createStopwatch,
  }) {
    final backend = BackendService(
      assets: assets ?? _BackendAssets(),
      supportDirectory: () async => directory,
      transport: transport ?? _FakeRustTransport(),
      createStopwatch: createStopwatch,
      startupTimeout: timeout,
      shutdownTimeout: shutdownTimeout,
    );
    created = backend;
    return backend;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    directory = await Directory.systemTemp.createTemp('fqapp_backend_test_');
  });

  tearDown(() async {
    await created?.stop();
    // The log writer may still hold the file on Windows; a leaked temp
    // directory must not turn a passing test red.
    try {
      await directory.delete(recursive: true);
    } on FileSystemException {
      // ignored
    }
  });

  test(
    'concurrent starts run one initialization and share the result',
    () async {
      final transport = _FakeRustTransport();
      final backend = createBackend(transport: transport);

      final first = backend.start();
      final second = backend.start();
      expect(identical(first, second), isTrue);
      await Future.wait([first, second]);

      expect(transport.initCalls, 1);
      expect(backend.isRunning, isTrue);
      await backend.stop();
      expect(transport.stopCalls, 1);
      expect(backend.isRunning, isFalse);
    },
  );

  test(
    'a failed core initialization surfaces and leaves nothing running',
    () async {
      final transport = _FakeRustTransport(initResult: 'failed: listen busy');
      final backend = createBackend(transport: transport);

      await expectLater(backend.start(), throwsStateError);
      expect(backend.isRunning, isFalse);
      // A failed start performs its own cleanup so a retry is not blocked.
      transport.initResult = 'running';
      await backend.start();
      expect(backend.isRunning, isTrue);
      expect(transport.initCalls, 2);
      await backend.stop();
    },
  );

  test('startup times out when the health endpoint never turns 200', () async {
    await _withControlledTimers((clock) async {
      final transport = _FakeRustTransport(healthy: false);
      final backend = createBackend(
        transport: transport,
        timeout: const Duration(seconds: 30),
      );
      final failure = expectLater(backend.start(), throwsStateError);
      await transport.healthEntered.future;
      clock.elapse(const Duration(seconds: 30));
      await failure;
      expect(backend.isRunning, isFalse);
      expect(transport.healthChecks, greaterThan(0));
    });
  });

  test(
    'an imported core health failure retries the bundled core in this launch',
    () async {
      final healthPollScheduled = Completer<void>();
      await _withControlledTimers(
        (clock) async {
          final backendDir = Directory('${directory.path}/backend');
          await backendDir.create(recursive: true);
          await File(
            '${backendDir.path}/imported-core.dll',
          ).writeAsString('candidate');
          await File('${backendDir.path}/core_library.json').writeAsString(
            jsonEncode({
              'selected': true,
              'attempting': false,
              'importedFile': 'imported-core.dll',
            }),
          );
          final manager = CoreLibraryManager(
            supportDirectory: () async => directory,
          );
          await manager.prepareForStartup();
          CoreLibraryManager.setInstanceForTest(manager);
          addTearDown(() => CoreLibraryManager.setInstanceForTest(null));

          final transport = _FakeRustTransport(healthy: false)
            ..recoverWhenBundled = true;
          final backend = createBackend(
            transport: transport,
            timeout: const Duration(seconds: 2),
            createStopwatch: clock.getClock(DateTime(2026)).stopwatch,
          );

          final starting = backend.start();
          // Disk work stays real. Expire the imported health budget only after
          // its failed request has scheduled a retry, leaving time for fallback.
          await transport.healthEntered.future;
          await healthPollScheduled.future;
          clock.elapse(const Duration(seconds: 1));
          await starting;

          expect(transport.fallbackCalls, 1);
          expect(transport.initCalls, 2);
          expect(transport.stopCalls, 1);
          expect(backend.isRunning, isTrue);
          expect(manager.currentState.source, CoreLibrarySource.bundled);
          expect(manager.currentState.recoveryNotice, isTrue);
          await backend.stop();
        },
        onTimer: (duration) {
          if (duration == const Duration(milliseconds: 300) &&
              !healthPollScheduled.isCompleted) {
            healthPollScheduled.complete();
          }
        },
      );
    },
  );

  test(
    'a hung core initialization fails by the startup timeout and retries',
    () async {
      await _withControlledTimers((clock) async {
        final transport = _FakeRustTransport(blockInit: true);
        final backend = createBackend(
          transport: transport,
          timeout: const Duration(seconds: 30),
        );
        final failure = expectLater(
          backend.start(),
          throwsA(
            isA<StateError>().having(
              (error) => error.message.toString(),
              'message',
              contains('timeout'),
            ),
          ),
        );
        await transport.initEntered.future;
        clock.elapse(const Duration(seconds: 30));
        await failure;
        expect(backend.isRunning, isFalse);
        expect(transport.initCalls, 1);

        transport.allowInit.complete();
        await backend.start();
        expect(backend.isRunning, isTrue);
        expect(transport.initCalls, 2);
        await backend.stop();
      });
    },
  );

  test('stop during deployment waits and shuts the core down', () async {
    final assets = _BackendAssets(blockFirstLoad: true);
    final transport = _FakeRustTransport();
    final backend = createBackend(assets: assets, transport: transport);

    final starting = backend.start();
    await assets.loadEntered.future;
    final stopping = backend.stop();
    assets.allowLoad.complete();
    await starting;
    await stopping;

    expect(transport.initCalls, 1);
    expect(transport.stopCalls, 1);
    expect(backend.isRunning, isFalse);
  });

  test('a start during shutdown waits and initializes a new core', () async {
    final transport = _FakeRustTransport(blockStop: true);
    final backend = createBackend(transport: transport);
    await backend.start();

    final stopping = backend.stop();
    await transport.stopEntered.future;
    final restarting = backend.start();
    transport.allowStop.complete();
    await stopping;
    await restarting;

    expect(transport.initCalls, 2);
    expect(transport.stopCalls, 1);
    expect(backend.isRunning, isTrue);
    await backend.stop();
  });

  test('stop is safe to call repeatedly and without a start', () async {
    final transport = _FakeRustTransport();
    final backend = createBackend(transport: transport);
    await backend.stop();
    await backend.stop();
    expect(transport.stopCalls, 0);
    expect(backend.isRunning, isFalse);
  });

  test(
    'refreshes nested filters and preserves the device pool and retired files',
    () async {
      final transport = _FakeRustTransport();
      final backend = createBackend(transport: transport);
      await backend.start();

      for (final path in _BackendAssets.runtimeAssets) {
        final file = File(
          '${directory.path}/backend/${path.substring('assets/'.length)}',
        );
        expect(await file.readAsString(), '{}', reason: path);
      }

      final pluginPage = File('${directory.path}/backend/plugins/player.html');
      expect(await pluginPage.exists(), isFalse);
      final filter = File('${directory.path}/backend/filters/nested/book.js');
      await filter.writeAsString('outdated filter');

      // Retired files from an old installation are neither deployed nor deleted.
      await pluginPage.parent.create(recursive: true);
      await pluginPage.writeAsString('old plugin page');
      // The pool holds real device credentials: a restart must not overwrite it.
      final pool = File('${directory.path}/backend/config/device_pool.json');
      await pool.writeAsString('registered-device');
      await backend.stop();

      await backend.start();
      expect(await pool.readAsString(), 'registered-device');
      expect(await filter.readAsString(), '{}');
      expect(await pluginPage.readAsString(), 'old plugin page');
      await backend.stop();
    },
  );

  test('the core is initialized with the deployed runtime paths', () async {
    final transport = _FakeRustTransport();
    final backend = createBackend(transport: transport);
    await backend.start();

    expect(transport.configPath, endsWith('/backend/config/config.json'));
    expect(transport.poolPath, endsWith('/backend/config/device_pool.json'));
    expect(transport.filterPath, endsWith('/backend/config/filter.json'));
    expect(transport.runtimeDir, endsWith('/backend'));
    await backend.stop();
  });

  test('the listener port comes from the deployed config.json', () async {
    final transport = _FakeRustTransport();
    final backend = createBackend(transport: transport);
    await backend.start();

    // config.json is the single source of truth, so the deployed copy decides
    // what the core binds rather than the transport constructor default.
    expect(transport.listenPort, 18921);
    await backend.stop();
  });

  test(
    'startup and restart apply the platform routing policy without losing config',
    () async {
      final backend = createBackend();
      await backend.start();
      final file = File('${directory.path}/backend/config/config.json');
      Map<String, dynamic> deployed() =>
          jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      expect(deployed()['network_proxy'], {'enabled': false, 'url': ''});
      await NetworkProxyPreferences.instance.save(
        const NetworkProxyConfig(enabled: true, url: 'http://127.0.0.1:7890'),
      );
      await backend.restartForConfiguration();
      if (Platform.isWindows || Platform.isLinux) {
        expect(deployed()['network_proxy'], {
          'enabled': true,
          'url': 'http://127.0.0.1:7890',
        });
      } else {
        // Mobile hosts keep their existing routing behavior.
        expect(deployed()['network_proxy'], {'enabled': false, 'url': ''});
      }
      expect(deployed()['port'], 18921);
      await NetworkProxyPreferences.instance.save(const NetworkProxyConfig());
      await backend.restartForConfiguration();
      expect(deployed()['network_proxy'], {'enabled': false, 'url': ''});
    },
  );

  test('a config.json without a usable port leaves the core default', () async {
    final transport = _FakeRustTransport();
    final assets = _BackendAssets(configPort: null);
    final backend = createBackend(assets: assets, transport: transport);
    await backend.start();

    expect(transport.listenPort, isNull);
    await backend.stop();
  });

  test(
    'ensureLocalCoreRunning starts local core after vpsOnly cold start',
    () async {
      final prefs = VpsFallbackPreferences.instance;
      prefs.resetForTest(secretStorage: InMemorySecureKeyStorage());
      addTearDown(prefs.resetForTest);
      await prefs.save(
        const VpsFallbackConfig(
          mode: BackendRouteMode.vpsOnly,
          serverUrl: 'https://vps.example.com',
        ),
        customSecret: 'vps-secret',
      );
      final local = _FakeRustTransport();
      final vpsClient = MockClient((request) async {
        return http.Response(
          '{}',
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final failover = FailoverBackendTransport(
        localTransport: local,
        vpsTransport: VpsBackendTransport(
          preferences: prefs,
          client: vpsClient,
        ),
        preferences: prefs,
      );
      final backend = createBackend(transport: failover);

      await backend.start();
      expect(backend.isRunning, isTrue);
      expect(backend.isLocalCoreRunning, isFalse);
      expect(local.initCalls, 0);

      await backend.ensureLocalCoreRunning();
      expect(backend.isRunning, isTrue);
      expect(backend.isLocalCoreRunning, isTrue);
      expect(local.initCalls, 1);
      expect(failover.state.value.activeRoute, ActiveBackendRoute.vps);

      await prefs.save(
        prefs.config.value.copyWith(mode: BackendRouteMode.auto),
      );
      expect(failover.state.value.activeRoute, ActiveBackendRoute.local);
      expect(failover.state.value.consecutiveLocalFailures, 0);

      await backend.ensureLocalCoreRunning();
      expect(local.initCalls, 1);
      await backend.stop();
    },
  );

  test(
    'auto startup reserves budget for VPS failover probe before deadline',
    () async {
      final prefs = VpsFallbackPreferences.instance;
      prefs.resetForTest(secretStorage: InMemorySecureKeyStorage());
      addTearDown(prefs.resetForTest);
      await prefs.save(
        const VpsFallbackConfig(
          mode: BackendRouteMode.auto,
          serverUrl: 'https://vps.example.com',
        ),
        customSecret: 'vps-secret',
      );
      final local = _FakeRustTransport(healthy: false);
      final vpsClient = MockClient((request) async {
        if (request.url.path == '/healthz') {
          return http.Response('{}', 200);
        }
        return http.Response(
          jsonEncode({'devices': 2}),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final failover = FailoverBackendTransport(
        localTransport: local,
        vpsTransport: VpsBackendTransport(
          preferences: prefs,
          client: vpsClient,
        ),
        preferences: prefs,
      );
      final healthPollScheduled = Completer<void>();

      await _withControlledTimers(
        (clock) async {
          final backend = createBackend(
            transport: failover,
            timeout: const Duration(seconds: 15),
            createStopwatch: clock.getClock(DateTime(2026)).stopwatch,
          );
          final starting = backend.start();
          await local.healthEntered.future;
          await healthPollScheduled.future;
          clock.elapse(const Duration(seconds: 12));
          await starting;

          expect(backend.isRunning, isTrue);
          expect(backend.isLocalCoreRunning, isFalse);
          expect(failover.state.value.activeRoute, ActiveBackendRoute.vps);
          expect(local.stopCalls, 1);

          // A manual retry prepares the core without rerouting requests
          // while the caller is still checking the local API.
          local.healthy = true;
          await backend.ensureLocalCoreRunning();
          expect(backend.isLocalCoreRunning, isTrue);
          expect(failover.state.value.activeRoute, ActiveBackendRoute.vps);
          await backend.stop();
        },
        onTimer: (duration) {
          if (duration == const Duration(milliseconds: 300) &&
              !healthPollScheduled.isCompleted) {
            healthPollScheduled.complete();
          }
        },
      );
    },
  );
}

/// Advance deadlines only after the intended stage is reached. Real file I/O
/// and its microtasks stay in the real zone, so disk speed cannot win the timer.
Future<void> _withControlledTimers(
  Future<void> Function(FakeAsync) body, {
  void Function(Duration)? onTimer,
}) {
  final clock = FakeAsync();
  return runZoned(
    () => body(clock),
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, duration, callback) {
        final timer = clock.run(
          (_) => Timer(duration, zone.bindCallbackGuarded(callback)),
        );
        onTimer?.call(duration);
        return timer;
      },
    ),
  );
}

/// A [RustBackendTransport] with the FFI calls replaced by counters, so the
/// lifecycle can be verified without loading the shared library.
class _FakeRustTransport extends RustBackendTransport {
  _FakeRustTransport({
    this.initResult = 'running',
    this.healthy = true,
    this.blockStop = false,
    this.blockInit = false,
  });

  String initResult;
  bool healthy;
  final bool blockStop;

  /// Whether [start] holds until [allowInit] completes, standing in for a
  /// native init that hangs.
  final bool blockInit;

  int initCalls = 0;
  int stopCalls = 0;
  int healthChecks = 0;
  int fallbackCalls = 0;
  bool recoverWhenBundled = false;
  String? configPath;
  String? poolPath;
  String? filterPath;
  String? runtimeDir;
  int? listenPort;
  bool lanShare = false;

  final initEntered = Completer<void>();
  final healthEntered = Completer<void>();
  final stopEntered = Completer<void>();
  final allowStop = Completer<void>();
  final allowInit = Completer<void>();

  @override
  String get baseUrl => 'http://127.0.0.1:18921';

  @override
  Future<String> start({
    required String configPath,
    required String poolPath,
    required String filterPath,
    required String runtimeDir,
    int? listenPort,
    bool lanShare = false,
  }) async {
    initCalls += 1;
    if (!initEntered.isCompleted) initEntered.complete();
    this.configPath = configPath;
    this.poolPath = poolPath;
    this.filterPath = filterPath;
    this.runtimeDir = runtimeDir;
    this.listenPort = listenPort;
    this.lanShare = lanShare;
    if (blockInit) await allowInit.future;
    return initResult;
  }

  @override
  Future<String> status() async => 'running';

  @override
  Future<bool> fallbackToBundledCore() async {
    fallbackCalls++;
    if (!recoverWhenBundled) return false;
    await CoreLibraryManager.instance.rollBackImportedCore();
    healthy = true;
    return true;
  }

  @override
  Future<void> stop() async {
    stopCalls += 1;
    if (blockStop) {
      if (!stopEntered.isCompleted) stopEntered.complete();
      await allowStop.future;
    }
  }

  @override
  Future<BackendResponse> send(
    String method,
    Uri url, {
    Uint8List? body,
    Duration? timeout,
    BackendRequest? request,
  }) async {
    if (url.path == '/health') {
      healthChecks += 1;
      if (!healthEntered.isCompleted) healthEntered.complete();
      if (!healthy) throw const SocketException('backend down');
      return BackendResponse(200, Uint8List(0), 'application/json');
    }
    return BackendResponse(404, Uint8List(0), 'application/json');
  }
}

class _BackendAssets extends CachingAssetBundle {
  _BackendAssets({this.blockFirstLoad = false, this.configPort = 18921});

  final bool blockFirstLoad;

  /// Port written into the deployed `config.json`; null omits the key.
  final int? configPort;
  final loadEntered = Completer<void>();
  final allowLoad = Completer<void>();
  static const runtimeAssets = [
    'assets/filters/book.js',
    'assets/filters/nested/book.js',
  ];

  @override
  Future<ByteData> load(String key) async {
    if (!loadEntered.isCompleted) {
      loadEntered.complete();
      if (blockFirstLoad) await allowLoad.future;
    }
    if (key == 'AssetManifest.bin') {
      return const StandardMessageCodec().encodeMessage({
        for (final path in runtimeAssets)
          path: [
            {'asset': path},
          ],
      })!;
    }
    if (key == 'assets/config/config.json') {
      final port = configPort;
      final body = port == null ? '{}' : '{"port":$port}';
      return ByteData.sublistView(Uint8List.fromList(utf8.encode(body)));
    }
    return ByteData.sublistView(Uint8List.fromList([123, 125]));
  }
}
