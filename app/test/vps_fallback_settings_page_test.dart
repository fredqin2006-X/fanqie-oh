import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/api_service_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/failover_backend_transport.dart';
import 'package:fqapp/services/secure_key_storage.dart';
import 'package:fqapp/services/vps_backend_transport.dart';
import 'package:fqapp/services/vps_fallback_preferences.dart';
import 'package:fqapp/services/vps_hmac_signer.dart';
import 'package:fqapp/widgets/app_ui/app_ui_scope.dart';
import 'package:fqapp/widgets/settings/settings_adaptive.dart';
import 'package:fqapp/widgets/settings/settings_widgets.dart';
import 'package:fqapp/widgets/wenku/wenku_ui.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/app_ui_host.dart';

class _StubLocalTransport implements BackendTransport {
  _StubLocalTransport(this.running);
  final bool running;
  @override
  String get baseUrl => 'http://127.0.0.1:18921';

  @override
  String get capability => '';

  @override
  int get routeEpoch => 0;

  @override
  Future<BackendResponse> send(
    String method,
    Uri url, {
    Uint8List? body,
    Duration? timeout,
    BackendRequest? request,
  }) async => BackendResponse(
    running ? 200 : 503,
    Uint8List.fromList(utf8.encode('{"devices":5}')),
    'application/json',
  );

  @override
  Future<void> close() async {}
}

class _BlockingWriteStorage extends InMemorySecureKeyStorage {
  final pending = Completer<void>();
  bool writing = false;

  @override
  Future<void> write(String key, String value) async {
    writing = true;
    await pending.future;
    await super.write(key, value);
  }
}

class _BlockingReadSecureKeyStorage implements SecureKeyStorage {
  _BlockingReadSecureKeyStorage(this._initial);

  final Map<String, String> _initial;
  final Map<String, String> _values = {};
  final Completer<void> _release = Completer<void>();
  final List<String> writes = [];

  void releaseRead() {
    if (!_release.isCompleted) _release.complete();
  }

  @override
  Future<String?> read(String key) async {
    await _release.future;
    return _values[key] ?? _initial[key];
  }

  @override
  Future<void> write(String key, String value) async {
    writes.add(value);
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    writes.add('');
    _values.remove(key);
    _initial.remove(key);
  }
}

void main() {
  late InMemorySecureKeyStorage secureStorage;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    themeModeNotifier.value = ThemeMode.light;
    secureStorage = InMemorySecureKeyStorage();
    VpsFallbackPreferences.instance.resetForTest(secretStorage: secureStorage);
    resetAppUiTestDiagnostics();
  });

  tearDown(() {
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    themeModeNotifier.value = ThemeMode.system;
    VpsFallbackPreferences.instance.resetForTest();
  });

  for (final presentation in [
    AppUiPresentation.forStyle(AppThemeStyle.classic),
    AppUiPresentation.forStyle(AppThemeStyle.archive),
  ]) {
    group('ApiServicePage (${presentation.style.name})', () {
      Future<
        ({
          FailoverBackendTransport failover,
          List<http.Request> vpsRequests,
          List<int> coreStartCalls,
        })
      >
      pumpPage(
        WidgetTester tester, {
        Future<http.Response> Function(http.Request request)? vpsHandler,
        DateTime? clockNow,
        Future<void> Function()? ensureLocalCoreRunning,
        bool settle = true,
        bool localRunning = true,
        GlobalKey<NavigatorState>? navigatorKey,
        bool openVpsConfig = false,
        Brightness brightness = Brightness.light,
      }) async {
        tester.view.physicalSize = const Size(420, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final vpsRequests = <http.Request>[];
        final coreStartCalls = <int>[];
        final client = MockClient((request) async {
          vpsRequests.add(request);
          if (vpsHandler != null) return vpsHandler(request);
          if (request.url.path == '/healthz') {
            return http.Response('ok', 200);
          }
          if (request.url.path == '/health') {
            return http.Response(
              jsonEncode({'status': 'ok', 'devices': 4}),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response('not found', 404);
        });
        final vpsTransport = VpsBackendTransport(
          preferences: VpsFallbackPreferences.instance,
          client: client,
          clock: clockNow == null ? null : () => clockNow,
        );
        final failover = FailoverBackendTransport(
          localTransport: _StubLocalTransport(localRunning),
          vpsTransport: vpsTransport,
          preferences: VpsFallbackPreferences.instance,
          clock: clockNow == null ? null : () => clockNow,
        );
        addTearDown(() async {
          await failover.close();
          client.close();
        });

        final store = AppThemeStyleStore()..value = presentation.style;
        addTearDown(store.dispose);

        Future<void> starter() async {
          coreStartCalls.add(coreStartCalls.length);
          if (ensureLocalCoreRunning != null) {
            await ensureLocalCoreRunning();
          }
        }

        final page = ApiServicePage(
          failoverTransport: failover,
          ensureLocalCoreRunning: starter,
          openVpsConfig: openVpsConfig,
        );
        await tester.pumpWidget(
          AppUiHost(
            store: store,
            brightness: brightness,
            navigatorKey: navigatorKey,
            home: navigatorKey == null ? page : const Scaffold(),
          ),
        );
        if (navigatorKey != null) {
          unawaited(
            navigatorKey.currentState!.push(
              MaterialPageRoute<void>(
                allowSnapshotting: false,
                builder: (_) => page,
              ),
            ),
          );
        }
        if (settle) {
          await tester.pumpAndSettle();
        } else {
          await tester.pump();
        }
        return (
          failover: failover,
          vpsRequests: vpsRequests,
          coreStartCalls: coreStartCalls,
        );
      }

      Future<void> openEditor(WidgetTester tester) async {
        final button = find.byKey(const ValueKey('vps-config-open'));
        await tester.ensureVisible(button);
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('vps-url-field')), findsOneWidget);
        expect(find.text('远程线路地址'), findsOneWidget);
      }

      Future<void> reset(WidgetTester tester) async {
        final button = find.byKey(const ValueKey('vps-reset-default-button'));
        await tester.ensureVisible(button);
        await tester.tap(button);
        await tester.pumpAndSettle();
        await tester.tap(find.text('恢复'));
        await tester.pumpAndSettle();
      }

      group('线路恢复与配置弹窗', () {
        final prefs = VpsFallbackPreferences.instance;
        final book = Uri.parse('http://127.0.0.1:18921/api/v1/books/1');
        const config = VpsFallbackConfig(serverUrl: 'https://old.example.com');

        for (final startupFails in [true, false]) {
          testWidgets('手动回切时${startupFails ? '启动失败' : '自测失败'}，请求继续走远程', (
            tester,
          ) async {
            await prefs.save(config, customSecret: 'test-key');
            final start = Completer<void>();
            final env = await pumpPage(
              tester,
              localRunning: false,
              ensureLocalCoreRunning: () => start.future,
              vpsHandler: (_) async => http.Response('ok', 200),
            );
            final route = env.failover;
            route.markLocalUnavailable('本地核心不可用');
            await tester.pumpAndSettle();
            await tester.tap(find.text('立即切回本地'));
            await tester.pump();
            expect(env.coreStartCalls, hasLength(1));
            final during = await route.send('GET', book);
            if (startupFails) {
              start.completeError(StateError('无法启动'));
            } else {
              start.complete();
            }
            await tester.pumpAndSettle();
            final after = await route.send('GET', book);
            expect(during.statusCode, 200);
            expect(after.statusCode, 200);
            expect(env.vpsRequests, hasLength(2));
            expect(route.state.value.activeRoute, ActiveBackendRoute.vps);
            expect(find.text('已自动切换到远程线路'), findsOneWidget);
            expect(find.text('立即切回本地'), findsOneWidget);
            expect(find.text('已停止'), findsOneWidget);
          });
        }

        testWidgets('自动切到远程后编辑配置，第一条请求使用新地址', (tester) async {
          await prefs.save(config, customSecret: 'test-key');
          final env = await pumpPage(
            tester,
            localRunning: false,
            vpsHandler: (_) async => http.Response('ok', 200),
          );
          env.failover.markLocalUnavailable('本地核心不可用');
          await tester.pumpAndSettle();
          await openEditor(tester);
          await tester.enterText(
            find.byKey(const Key('vps-url-field')),
            'https://new.example.com',
          );
          await tester.tap(find.byKey(const Key('vps-save-button')));
          await tester.pumpAndSettle();
          final first = await env.failover.send('GET', book);
          expect(first.statusCode, 200);
          expect(env.vpsRequests.single.url.host, 'new.example.com');
          expect(env.coreStartCalls, isEmpty);
          expect(find.text('已自动切换到远程线路'), findsOneWidget);
        });

        testWidgets('未保存时可以下滑关闭，草稿不会生效', (tester) async {
          await prefs.save(config, customSecret: 'test-key');
          await pumpPage(tester);
          await openEditor(tester);
          final url = find.byKey(const Key('vps-url-field'));
          await tester.enterText(url, 'https://draft.example.com');
          await tester.fling(
            find.text('远程线路配置').last,
            const Offset(0, 110),
            1800,
          );
          await tester.pumpAndSettle();
          expect(url, findsNothing);
          expect(prefs.config.value.serverUrl, config.serverUrl);
          expect(find.byType(ApiServicePage), findsOneWidget);
        });

        testWidgets('保存时出现其他页面，完成写入只移除配置弹窗', (tester) async {
          final storage = _BlockingWriteStorage();
          prefs.resetForTest(secretStorage: storage);
          final navigator = GlobalKey<NavigatorState>();
          await pumpPage(tester, navigatorKey: navigator);
          await openEditor(tester);
          await tester.enterText(
            find.byKey(const Key('vps-secret-field')),
            'test-key',
          );
          await tester.tap(find.byKey(const Key('vps-save-button')));
          await tester.pump();
          expect(storage.writing, isTrue);
          final nav = navigator.currentState!;
          unawaited(
            nav.push(
              MaterialPageRoute<void>(
                allowSnapshotting: false,
                builder: (_) => const Scaffold(body: Text('临时页面')),
              ),
            ),
          );
          await tester.pumpAndSettle();
          storage.pending.complete();
          await tester.pumpAndSettle();
          expect(find.text('临时页面'), findsOneWidget);
          nav.pop();
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('vps-url-field')), findsNothing);
          expect(find.byType(ApiServicePage), findsOneWidget);
        });

        testWidgets('保存中下滑不关闭弹窗，写入后仅关闭弹窗', (tester) async {
          final storage = _BlockingWriteStorage();
          prefs.resetForTest(secretStorage: storage);
          final navigator = GlobalKey<NavigatorState>();
          await pumpPage(tester, navigatorKey: navigator);
          await openEditor(tester);
          final url = find.byKey(const Key('vps-url-field'));
          await tester.enterText(url, 'https://saved.example.com');
          await tester.enterText(
            find.byKey(const Key('vps-secret-field')),
            'test-key',
          );
          await tester.tap(find.byKey(const Key('vps-save-button')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 20));
          expect(storage.writing, isTrue);
          final sheet = ModalRoute.of(tester.element(url))!;
          await tester.fling(
            find.text('远程线路配置').last,
            const Offset(0, 110),
            1800,
          );
          await tester.pump();
          final stayedOpen = sheet.isCurrent;
          storage.pending.complete();
          await tester.pumpAndSettle();
          expect(stayedOpen, isTrue);
          expect(url, findsNothing);
          expect(prefs.config.value.serverUrl, 'https://saved.example.com');
          expect(find.byType(ApiServicePage), findsOneWidget);
          expect(navigator.currentState!.canPop(), isTrue);
        });

        testWidgets('启动入口返回动画期间读取完成，不再打开配置弹窗', (tester) async {
          final storage = _BlockingReadSecureKeyStorage({});
          prefs.resetForTest(secretStorage: storage);
          final navigator = GlobalKey<NavigatorState>();
          await pumpPage(tester, navigatorKey: navigator, openVpsConfig: true);
          expect(find.byType(ApiServicePage), findsOneWidget);
          navigator.currentState!.pop();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 30));
          storage.releaseRead();
          await tester.pumpAndSettle();
          expect(find.byType(ApiServicePage), findsNothing);
          expect(find.byKey(const Key('vps-url-field')), findsNothing);
          expect(navigator.currentState!.canPop(), isFalse);
        });
      });

      testWidgets('仅远程模式冷启动时不显示备用端口，接口文档和日志仍可访问', (tester) async {
        await VpsFallbackPreferences.instance.save(
          const VpsFallbackConfig(
            mode: BackendRouteMode.vpsOnly,
            serverUrl: 'https://example.com',
          ),
          customSecret: 'test-key',
        );
        await pumpPage(tester, localRunning: false);
        expect(find.text('未启动'), findsOneWidget);
        expect(find.text('http://127.0.0.1:18921'), findsNothing);
        expect(find.text('局域网共享'), findsNothing);
        expect(find.text('查看可用接口'), findsOneWidget);
        expect(find.text('运行日志'), findsOneWidget);
      });

      testWidgets('窄屏大字下测试按钮换行，键盘弹出后可滚动保存', (tester) async {
        await VpsFallbackPreferences.instance.save(
          const VpsFallbackConfig(serverUrl: 'https://saved.example.com'),
          customSecret: 'test-key',
        );
        tester.platformDispatcher.textScaleFactorTestValue = 1.45;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await pumpPage(tester);
        tester.view.physicalSize = const Size(320, 720);
        await tester.pumpAndSettle();
        final editor = find.byKey(const Key('vps-config-open'));
        final probe = find.byKey(const Key('vps-probe-button'));
        expect(
          tester.getTopLeft(probe).dy,
          greaterThan(tester.getBottomLeft(editor).dy),
        );
        await openEditor(tester);
        await tester.enterText(
          find.byKey(const Key('vps-url-field')),
          'https://new.example.com',
        );
        tester.view.viewInsets = const FakeViewPadding(bottom: 260);
        await tester.pumpAndSettle();
        final save = find.byKey(const Key('vps-save-button'));
        await tester.ensureVisible(save);
        await tester.pumpAndSettle();
        expect(tester.getBottomLeft(save).dy, lessThanOrEqualTo(720 - 260));
        await tester.tap(save);
        await tester.pumpAndSettle();
        expect(
          VpsFallbackPreferences.instance.config.value.serverUrl,
          'https://new.example.com',
        );
      });

      testWidgets('仅远程模式下已运行的本地接口仍可复制本机地址和端点', (tester) async {
        await VpsFallbackPreferences.instance.save(
          const VpsFallbackConfig(
            mode: BackendRouteMode.vpsOnly,
            serverUrl: 'https://saved.example.com',
          ),
          customSecret: 'test-key',
        );
        final env = await pumpPage(tester);
        final clipboard = <String>[];
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            clipboard.add((call.arguments as Map)['text'] as String);
          }
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        const base = 'http://127.0.0.1:18921';
        const path = '/api/v1/books/{book_id}';
        for (final label in [base, '查看可用接口', path]) {
          final target = find.text(label);
          await tester.ensureVisible(target);
          await tester.pumpAndSettle();
          await tester.tap(target);
          await tester.pumpAndSettle();
        }
        expect(clipboard, [base, '$base$path']);
        expect(env.vpsRequests, isEmpty);
      });

      testWidgets('关闭配置弹窗丢弃草稿，主卡自测只使用已保存地址', (tester) async {
        await VpsFallbackPreferences.instance.save(
          const VpsFallbackConfig(serverUrl: 'https://saved.example.com'),
          customSecret: 'test-key',
        );
        final env = await pumpPage(tester);
        await openEditor(tester);
        await tester.enterText(
          find.byKey(const Key('vps-url-field')),
          'https://draft.example.com',
        );
        await tester.tap(find.byTooltip('关闭'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('vps-mode-vps')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('vps-probe-button')));
        await tester.pumpAndSettle();
        expect(env.vpsRequests.map((r) => r.url.host), [
          'saved.example.com',
          'saved.example.com',
        ]);
        expect(find.text('运行中'), findsOneWidget);
      });

      testWidgets(
        'renders active route status card and updates live across local/VPS transitions',
        (tester) async {
          await VpsFallbackPreferences.instance.save(
            const VpsFallbackConfig(
              mode: BackendRouteMode.auto,
              serverUrl: 'https://vps.example.com',
            ),
            customSecret: 'ui-test-secret-1234',
          );

          final env = await pumpPage(tester);

          // Presentation-specific chrome sanity check.
          expect(AppUiScope.debugFallbackReads, 0);
          if (presentation.isClassic) {
            expect(find.byType(SettingsScaffold), findsOneWidget);
            expect(find.byType(WenkuPage), findsNothing);
          } else {
            expect(find.byType(WenkuPage), findsOneWidget);
            expect(find.byType(SettingsScaffold), findsNothing);
          }

          expect(find.text('当前使用本地核心'), findsOneWidget);
          expect(find.text('已自动切换到远程线路'), findsNothing);
          expect(find.text('仅远程'), findsOneWidget);
          expect(find.text('远程线路配置'), findsOneWidget);
          expect(find.text('测试连接'), findsOneWidget);
          expect(find.text('运行中'), findsOneWidget);
          expect(find.text('http://127.0.0.1:18921'), findsOneWidget);
          expect(find.byType(TextField), findsNothing);
          expect(
            find.byKey(const ValueKey('vps-route-status-dot')),
            findsOneWidget,
          );

          // Trip failover transport to VPS -> status card reflects VPS live.
          env.failover.markLocalUnavailable('本地核心启动失败');
          await tester.pumpAndSettle();

          expect(find.text('已自动切换到远程线路'), findsOneWidget);
          expect(env.failover.state.value.summaryLabel, '自动 · 远程');
          expect(find.text('运行中'), findsOneWidget);
          await tester.tap(find.text('本地自测'));
          await tester.pumpAndSettle();
          expect(find.textContaining('设备池 5 个设备'), findsOneWidget);
          expect(env.vpsRequests, isEmpty);
          expect(find.textContaining('本地核心启动失败'), findsOneWidget);

          // Tapping '立即切回本地' resets failover state back to local route.
          final switchBackBtn = find.byKey(
            const ValueKey('vps-switch-local-button'),
          );
          expect(switchBackBtn, findsOneWidget);
          await tester.ensureVisible(switchBackBtn);
          await tester.pumpAndSettle();
          await tester.tap(switchBackBtn);
          await tester.pumpAndSettle();

          expect(find.text('当前使用本地核心'), findsOneWidget);
          expect(
            env.failover.state.value.activeRoute,
            ActiveBackendRoute.local,
          );
          expect(env.coreStartCalls, hasLength(1));
        },
      );

      testWidgets(
        'manual mode switching updates preferences and live route state immediately',
        (tester) async {
          await VpsFallbackPreferences.instance.save(
            const VpsFallbackConfig(
              mode: BackendRouteMode.auto,
              serverUrl: 'https://vps.example.com',
            ),
            customSecret: 'ui-test-secret-1234',
          );
          final env = await pumpPage(tester);

          // Switch to VPS Only.
          final vpsOption = find.byKey(const ValueKey('vps-mode-vps'));
          await tester.ensureVisible(vpsOption);
          await tester.pumpAndSettle();
          await tester.tap(vpsOption);
          await tester.pumpAndSettle();

          expect(
            VpsFallbackPreferences.instance.config.value.mode,
            BackendRouteMode.vpsOnly,
          );
          expect(env.failover.state.value.activeRoute, ActiveBackendRoute.vps);
          expect(find.text('当前使用远程线路'), findsOneWidget);
          expect(env.failover.state.value.summaryLabel, '仅远程');

          // Switch to Local Only.
          final localOption = find.byKey(const ValueKey('vps-mode-local'));
          await tester.ensureVisible(localOption);
          await tester.pumpAndSettle();
          await tester.tap(localOption);
          await tester.pumpAndSettle();

          expect(
            VpsFallbackPreferences.instance.config.value.mode,
            BackendRouteMode.localOnly,
          );
          expect(
            env.failover.state.value.activeRoute,
            ActiveBackendRoute.local,
          );
          expect(find.text('当前使用本地核心'), findsOneWidget);

          // Switch back to Auto.
          final autoOption = find.byKey(const ValueKey('vps-mode-auto'));
          await tester.ensureVisible(autoOption);
          await tester.pumpAndSettle();
          await tester.tap(autoOption);
          await tester.pumpAndSettle();

          expect(
            VpsFallbackPreferences.instance.config.value.mode,
            BackendRouteMode.auto,
          );
          expect(
            env.failover.state.value.activeRoute,
            ActiveBackendRoute.local,
          );
        },
      );

      testWidgets(
        'validates invalid URL, saves valid URL + secret, and resets to defaults',
        (tester) async {
          await pumpPage(tester);
          await openEditor(tester);

          final urlField = find.byKey(const ValueKey('vps-url-field'));
          final secretField = find.byKey(const ValueKey('vps-secret-field'));
          final saveBtn = find.byKey(const ValueKey('vps-save-button'));

          // Enter non-loopback HTTP URL -> validation error shown, not persisted.
          await tester.ensureVisible(urlField);
          await tester.pumpAndSettle();
          await tester.enterText(urlField, 'http://api.example.com');
          await tester.ensureVisible(saveBtn);
          await tester.pumpAndSettle();
          await tester.tap(saveBtn);
          await tester.pumpAndSettle();

          expect(
            find.textContaining('仅本机调试（localhost / 127.0.0.1）允许 HTTP'),
            findsOneWidget,
          );
          expect(
            VpsFallbackPreferences.instance.config.value.serverUrl,
            VpsFallbackConfig.defaultServerUrl,
          );

          // Enter valid HTTPS URL + secret and save.
          await tester.ensureVisible(urlField);
          await tester.pumpAndSettle();
          await tester.enterText(urlField, 'https://custom-vps.example.com/');
          await tester.ensureVisible(secretField);
          await tester.pumpAndSettle();
          await tester.enterText(secretField, 'my-custom-hmac-secret');
          await tester.ensureVisible(saveBtn);
          await tester.pumpAndSettle();
          await tester.tap(saveBtn);
          await tester.pumpAndSettle();

          expect(
            VpsFallbackPreferences.instance.config.value.serverUrl,
            'https://custom-vps.example.com',
          );
          expect(
            VpsFallbackPreferences.instance.customSecret.value,
            'my-custom-hmac-secret',
          );
          expect(
            await secureStorage.read(VpsFallbackPreferences.secretKey),
            'my-custom-hmac-secret',
          );
          expect(find.text('已保存并应用远程线路配置'), findsOneWidget);

          // Tap '恢复默认' -> restores default URL, auto mode, clears secret.
          await openEditor(tester);
          await reset(tester);

          expect(
            VpsFallbackPreferences.instance.config.value.serverUrl,
            VpsFallbackConfig.defaultServerUrl,
          );
          expect(
            VpsFallbackPreferences.instance.config.value.mode,
            BackendRouteMode.auto,
          );
          expect(VpsFallbackPreferences.instance.customSecret.value, isEmpty);
          expect(
            await secureStorage.read(VpsFallbackPreferences.secretKey),
            isNull,
          );
          expect(find.text('已恢复默认地址与自动切换模式'), findsOneWidget);
        },
      );

      testWidgets(
        'probe button exercises probeHealth and displays live healthy and error feedback',
        (tester) async {
          var returnUnauthorized = false;
          final fixedNow = DateTime.fromMillisecondsSinceEpoch(
            1700000000 * 1000,
          );
          await VpsFallbackPreferences.instance.save(
            const VpsFallbackConfig(
              mode: BackendRouteMode.auto,
              serverUrl: 'https://probe.example.com',
            ),
            customSecret: 'probe-secret-1234',
          );

          final env = await pumpPage(
            tester,
            clockNow: fixedNow,
            vpsHandler: (request) async {
              if (request.url.path == '/healthz') {
                return http.Response('ok', 200);
              }
              if (request.url.path == '/health') {
                if (returnUnauthorized) {
                  return http.Response(
                    '{"error":"timestamp skew"}',
                    401,
                    headers: {'X-FQ-Server-Time': '${1700000000 + 120}'},
                  );
                }
                return http.Response(
                  jsonEncode({'status': 'ok', 'devices': 6}),
                  200,
                  headers: {'content-type': 'application/json'},
                );
              }
              return http.Response('not found', 404);
            },
          );

          final probeBtn = find.byKey(const ValueKey('vps-probe-button'));
          await tester.ensureVisible(probeBtn);
          await tester.pumpAndSettle();
          await tester.tap(probeBtn);
          await tester.pumpAndSettle();

          expect(env.vpsRequests.map((r) => r.url.path).toList(), [
            '/healthz',
            '/health',
          ]);
          expect(find.textContaining('连通正常'), findsOneWidget);
          expect(find.textContaining('6 个设备'), findsOneWidget);

          // Probe again when server reports 401 with clock skew header.
          returnUnauthorized = true;
          await tester.ensureVisible(probeBtn);
          await tester.pumpAndSettle();
          await tester.tap(probeBtn);
          await tester.pumpAndSettle();

          expect(find.textContaining('本机时间与服务器偏差 120s'), findsOneWidget);
        },
      );

      testWidgets(
        'uses featurePadding so top content clears the AppBar and archive header',
        (tester) async {
          await pumpPage(tester);

          final listFinder = find.byKey(const ValueKey('api-service-list'));
          expect(listFinder, findsOneWidget);
          final listView = tester.widget<ListView>(listFinder);
          final pageContext = tester.element(find.byType(ApiServicePage));
          final expected = featurePadding(pageContext);
          expect(listView.padding, expected);
          final padding = listView.padding as EdgeInsets;
          expect(padding.top, greaterThan(12));
          expect(padding.left, expected.left);
        },
      );

      testWidgets('默认线路留空密钥可测试、保存、切换仅远程与自动模式', (tester) async {
        final prefs = VpsFallbackPreferences.instance;
        prefs.resetForTest(
          secretStorage: secureStorage,
          builtInSecretOverride: 'test-built-in',
        );
        final env = await pumpPage(tester);
        await openEditor(tester);

        Future<void> tap(String key) async {
          final button = find.byKey(ValueKey(key));
          await tester.ensureVisible(button);
          await tester.pumpAndSettle();
          await tester.tap(button);
          await tester.pumpAndSettle();
        }

        final field = find.byKey(const Key('vps-secret-field'));
        expect(tester.widget<TextField>(field).controller!.text, isEmpty);
        expect(
          tester.widget<TextField>(field).decoration!.hintText,
          '留空使用内置密钥',
        );
        await tap('vps-draft-probe');
        expect(env.vpsRequests.map((r) => r.url.path), ['/healthz', '/health']);
        expect(
          env.vpsRequests.last.headers[VpsHmacSigner.signatureHeader],
          isNotEmpty,
        );
        await tap('vps-save-button');
        expect(field, findsNothing);
        expect(prefs.isVpsReady, isTrue);
        expect(prefs.customSecret.value, isEmpty);
        expect(
          await secureStorage.read(VpsFallbackPreferences.secretKey),
          isNull,
        );

        await tap('vps-mode-vps');
        expect(env.failover.state.value.mode, BackendRouteMode.vpsOnly);
        expect(field, findsNothing);
        await openEditor(tester);
        await tap('vps-save-button');
        expect(field, findsNothing);
        await tap('vps-mode-auto');
        expect(env.failover.state.value.mode, BackendRouteMode.auto);
        expect(env.failover.state.value.vpsConfigured, isTrue);
      });

      testWidgets('自建地址未填密钥只检查连通性，自动模式也不能保存', (tester) async {
        final prefs = VpsFallbackPreferences.instance;
        prefs.resetForTest(
          secretStorage: secureStorage,
          builtInSecretOverride: 'test-built-in',
        );
        final env = await pumpPage(tester);
        await openEditor(tester);
        await tester.enterText(
          find.byKey(const Key('vps-url-field')),
          'https://custom.example.com',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('vps-draft-probe')));
        await tester.pumpAndSettle();
        expect(env.vpsRequests.single.url.path, '/healthz');
        expect(
          env.vpsRequests.single.headers[VpsHmacSigner.signatureHeader],
          isNull,
        );
        await tester.tap(find.byKey(const Key('vps-save-button')));
        await tester.pumpAndSettle();
        expect(find.text('请填写自建节点的 HMAC 密钥。'), findsOneWidget);
        expect(find.byKey(const Key('vps-url-field')), findsOneWidget);
        expect(
          prefs.config.value.serverUrl,
          VpsFallbackConfig.defaultServerUrl,
        );
      });

      testWidgets('未注入密钥的构建说明原因，不能把空密钥标为可用', (tester) async {
        final prefs = VpsFallbackPreferences.instance;
        prefs.resetForTest(
          secretStorage: secureStorage,
          builtInSecretOverride: '',
        );
        final env = await pumpPage(tester);
        await tester.tap(find.byKey(const Key('vps-mode-vps')));
        await tester.pumpAndSettle();
        expect(find.textContaining('当前构建未包含内置密钥'), findsOneWidget);
        await tester.tap(find.byKey(const Key('vps-draft-probe')));
        await tester.pumpAndSettle();
        expect(find.textContaining('节点可达'), findsOneWidget);
        expect(find.textContaining('未配置 HMAC 密钥'), findsNothing);
        expect(env.vpsRequests.single.url.path, '/healthz');
        expect(prefs.isVpsReady, isFalse);
        expect(env.failover.state.value.mode, BackendRouteMode.auto);
      });

      testWidgets('已保存的自建地址没有密钥时不能从仅本地切换到自动', (tester) async {
        final prefs = VpsFallbackPreferences.instance;
        prefs.resetForTest(
          secretStorage: secureStorage,
          builtInSecretOverride: 'test-built-in',
        );
        await prefs.save(
          const VpsFallbackConfig(
            mode: BackendRouteMode.localOnly,
            serverUrl: 'https://custom.example.com',
          ),
          customSecret: '',
        );
        final env = await pumpPage(tester);
        await tester.tap(find.byKey(const Key('vps-mode-auto')));
        await tester.pumpAndSettle();
        expect(find.text('请填写自建节点的 HMAC 密钥。'), findsOneWidget);
        expect(env.failover.state.value.mode, BackendRouteMode.localOnly);
        expect(prefs.isVpsReady, isFalse);
      });

      testWidgets(
        'refuses to activate vpsOnly when custom host has no HMAC secret',
        (tester) async {
          await VpsFallbackPreferences.instance.save(
            const VpsFallbackConfig(
              mode: BackendRouteMode.auto,
              serverUrl: 'https://custom-vps.example.com',
            ),
            customSecret: '',
          );
          final env = await pumpPage(tester);

          final vpsOption = find.byKey(const ValueKey('vps-mode-vps'));
          await tester.ensureVisible(vpsOption);
          await tester.pumpAndSettle();
          await tester.tap(vpsOption);
          await tester.pumpAndSettle();

          expect(
            VpsFallbackPreferences.instance.config.value.mode,
            BackendRouteMode.auto,
          );
          expect(env.failover.state.value.mode, BackendRouteMode.auto);
          expect(find.textContaining('启用「仅远程」前'), findsOneWidget);
          expect(find.textContaining('HMAC 密钥'), findsWidgets);
        },
      );

      testWidgets(
        'refuses to save vpsOnly when the draft lacks a valid HMAC secret',
        (tester) async {
          await VpsFallbackPreferences.instance.save(
            const VpsFallbackConfig(
              mode: BackendRouteMode.vpsOnly,
              serverUrl: 'https://custom-vps.example.com',
            ),
            customSecret: 'good-secret',
          );
          await pumpPage(tester);
          await openEditor(tester);

          final secretField = find.byKey(const ValueKey('vps-secret-field'));
          final saveBtn = find.byKey(const ValueKey('vps-save-button'));
          await tester.ensureVisible(secretField);
          await tester.pumpAndSettle();
          await tester.enterText(secretField, '');
          await tester.ensureVisible(saveBtn);
          await tester.pumpAndSettle();
          await tester.tap(saveBtn);
          await tester.pumpAndSettle();

          expect(
            VpsFallbackPreferences.instance.config.value.mode,
            BackendRouteMode.vpsOnly,
          );
          expect(
            VpsFallbackPreferences.instance.config.value.serverUrl,
            'https://custom-vps.example.com',
          );
          expect(
            VpsFallbackPreferences.instance.customSecret.value,
            'good-secret',
          );
          expect(
            await secureStorage.read(VpsFallbackPreferences.secretKey),
            'good-secret',
          );
          expect(find.textContaining('启用「仅远程」前'), findsOneWidget);
        },
      );

      testWidgets(
        'edits invalidate an in-flight probe and starting a probe clears stale results',
        (tester) async {
          final fixedNow = DateTime.fromMillisecondsSinceEpoch(
            1700000000 * 1000,
          );
          await VpsFallbackPreferences.instance.save(
            const VpsFallbackConfig(
              mode: BackendRouteMode.auto,
              serverUrl: 'https://probe.example.com',
            ),
            customSecret: 'probe-secret-1234',
          );
          var holdNextHealthz = false;
          Completer<http.Response>? heldHealthz;
          await pumpPage(
            tester,
            clockNow: fixedNow,
            vpsHandler: (request) async {
              if (request.url.path == '/healthz') {
                if (holdNextHealthz) {
                  holdNextHealthz = false;
                  heldHealthz = Completer<http.Response>();
                  return heldHealthz!.future;
                }
                return http.Response('ok', 200);
              }
              if (request.url.path == '/health') {
                return http.Response(
                  jsonEncode({'status': 'ok', 'devices': 3}),
                  200,
                  headers: {'content-type': 'application/json'},
                );
              }
              return http.Response('not found', 404);
            },
          );

          await openEditor(tester);
          final probeBtn = find.byKey(const ValueKey('vps-draft-probe'));
          final resultFinder = find.byKey(const ValueKey('vps-probe-result'));
          await tester.ensureVisible(probeBtn);
          await tester.pumpAndSettle();
          await tester.tap(probeBtn);
          await tester.pumpAndSettle();
          expect(resultFinder, findsOneWidget);
          expect(find.textContaining('连通正常'), findsOneWidget);

          holdNextHealthz = true;
          await tester.ensureVisible(probeBtn);
          await tester.pumpAndSettle();
          await tester.tap(probeBtn);
          await tester.pump();
          expect(heldHealthz, isNotNull);
          expect(resultFinder, findsNothing);

          final urlField = find.byKey(const ValueKey('vps-url-field'));
          await tester.ensureVisible(urlField);
          await tester.pumpAndSettle();
          await tester.enterText(urlField, 'https://other.example.com');
          await tester.pump();
          heldHealthz!.complete(http.Response('ok', 200));
          await tester.pumpAndSettle();

          await tester.ensureVisible(probeBtn);
          await tester.pumpAndSettle();
          expect(resultFinder, findsNothing);
          expect(find.textContaining('连通正常'), findsNothing);
          expect(find.text('正在测试…'), findsNothing);
        },
      );

      testWidgets(
        'reset clears stale probe results and invalidates an in-flight probe',
        (tester) async {
          final fixedNow = DateTime.fromMillisecondsSinceEpoch(
            1700000000 * 1000,
          );
          await VpsFallbackPreferences.instance.save(
            const VpsFallbackConfig(
              mode: BackendRouteMode.auto,
              serverUrl: 'https://probe.example.com',
            ),
            customSecret: 'probe-secret-1234',
          );
          var holdNextHealthz = false;
          Completer<http.Response>? heldHealthz;
          await pumpPage(
            tester,
            clockNow: fixedNow,
            vpsHandler: (request) async {
              if (request.url.path == '/healthz') {
                if (holdNextHealthz) {
                  holdNextHealthz = false;
                  heldHealthz = Completer<http.Response>();
                  return heldHealthz!.future;
                }
                return http.Response('ok', 200);
              }
              if (request.url.path == '/health') {
                return http.Response(
                  jsonEncode({'status': 'ok', 'devices': 2}),
                  200,
                  headers: {'content-type': 'application/json'},
                );
              }
              return http.Response('not found', 404);
            },
          );

          final probeBtn = find.byKey(const ValueKey('vps-probe-button'));

          final resultFinder = find.byKey(const ValueKey('vps-probe-result'));
          await tester.ensureVisible(probeBtn);
          await tester.pumpAndSettle();
          await tester.tap(probeBtn);
          await tester.pumpAndSettle();
          expect(resultFinder, findsOneWidget);

          await openEditor(tester);
          await reset(tester);
          expect(resultFinder, findsNothing);
          expect(find.textContaining('连通正常'), findsNothing);

          await openEditor(tester);
          final draftProbe = find.byKey(const Key('vps-draft-probe'));
          final secretField = find.byKey(const ValueKey('vps-secret-field'));
          await tester.ensureVisible(secretField);
          await tester.pumpAndSettle();
          await tester.enterText(secretField, 'race-secret');
          holdNextHealthz = true;
          await tester.ensureVisible(draftProbe);
          await tester.pumpAndSettle();
          await tester.tap(draftProbe);
          await tester.pump();
          expect(heldHealthz, isNotNull);

          await reset(tester);
          heldHealthz!.complete(http.Response('ok', 200));
          await tester.pumpAndSettle();
          expect(resultFinder, findsNothing);
          expect(find.textContaining('连通正常'), findsNothing);
        },
      );

      testWidgets(
        'Save, Reset and Probe stay disabled until hydration completes',
        (tester) async {
          SharedPreferences.setMockInitialValues({
            VpsFallbackPreferences.prefsKey: jsonEncode(
              const VpsFallbackConfig(
                mode: BackendRouteMode.auto,
                serverUrl: 'https://custom-vps.example.com',
              ).toJson(),
            ),
          });
          final blockedStorage = _BlockingReadSecureKeyStorage({
            VpsFallbackPreferences.secretKey: 'persisted-secret',
          });
          VpsFallbackPreferences.instance.resetForTest(
            secretStorage: blockedStorage,
          );

          await pumpPage(tester, settle: false);

          final saveBtn = find.byKey(const ValueKey('vps-save-button'));
          final resetBtn = find.byKey(
            const ValueKey('vps-reset-default-button'),
          );
          final probeBtn = find.byKey(const ValueKey('vps-probe-button'));
          final edit = find.byKey(const Key('vps-config-open'));
          expect(tester.widget<InkWell>(edit).onTap, isNull);
          expect(saveBtn, findsNothing);
          expect(resetBtn, findsNothing);
          expect(tester.widget<SettingsAction>(probeBtn).onPressed, isNull);
          expect(blockedStorage.writes, isEmpty);

          blockedStorage.releaseRead();
          await tester.pumpAndSettle();

          expect(tester.widget<SettingsAction>(probeBtn).onPressed, isNotNull);
          await openEditor(tester);
          expect(tester.widget<SettingsAction>(saveBtn).onPressed, isNotNull);
          expect(tester.widget<SettingsAction>(resetBtn).onPressed, isNotNull);
          expect(
            VpsFallbackPreferences.instance.customSecret.value,
            'persisted-secret',
          );
          final secretField = tester.widget<TextField>(
            find.byKey(const ValueKey('vps-secret-field')),
          );
          expect(secretField.controller?.text, 'persisted-secret');
          expect(blockedStorage.writes, isEmpty);
        },
      );

      testWidgets(
        'switching to local routes and resetting invokes ensureLocalCoreRunning',
        (tester) async {
          await VpsFallbackPreferences.instance.save(
            const VpsFallbackConfig(
              mode: BackendRouteMode.vpsOnly,
              serverUrl: 'https://vps.example.com',
            ),
            customSecret: 'ui-test-secret-1234',
          );
          final env = await pumpPage(tester);

          final localOption = find.byKey(const ValueKey('vps-mode-local'));
          await tester.ensureVisible(localOption);
          await tester.pumpAndSettle();
          await tester.tap(localOption);
          await tester.pumpAndSettle();
          expect(env.coreStartCalls, hasLength(1));

          final autoOption = find.byKey(const ValueKey('vps-mode-auto'));
          await tester.ensureVisible(autoOption);
          await tester.pumpAndSettle();
          await tester.tap(autoOption);
          await tester.pumpAndSettle();
          expect(env.coreStartCalls, hasLength(2));

          await openEditor(tester);
          await reset(tester);
          expect(env.coreStartCalls, hasLength(3));
        },
      );

      testWidgets('shows feedback when ensureLocalCoreRunning fails', (
        tester,
      ) async {
        await VpsFallbackPreferences.instance.save(
          const VpsFallbackConfig(
            mode: BackendRouteMode.auto,
            serverUrl: 'https://vps.example.com',
          ),
          customSecret: 'ui-test-secret-1234',
        );
        await pumpPage(
          tester,
          ensureLocalCoreRunning: () async =>
              throw StateError('local core unavailable'),
        );

        final localOption = find.byKey(const ValueKey('vps-mode-local'));
        await tester.ensureVisible(localOption);
        await tester.pumpAndSettle();
        await tester.tap(localOption);
        await tester.pumpAndSettle();

        expect(find.textContaining('本地核心启动失败'), findsOneWidget);
      });

      testWidgets(
        'renders monochrome E-ink palette without green or grey alpha fills',
        (tester) async {
          einkModeNotifier.value = true;
          await VpsFallbackPreferences.instance.save(
            const VpsFallbackConfig(
              mode: BackendRouteMode.auto,
              serverUrl: 'https://vps.example.com',
            ),
            customSecret: 'ui-test-secret-1234',
          );
          await pumpPage(tester);

          final dot = tester.widget<Container>(
            find.byKey(const ValueKey('vps-route-status-dot')),
          );
          expect((dot.decoration! as BoxDecoration).color, Colors.black);

          final badge = tester.widget<Container>(
            find.byKey(const ValueKey('vps-mode-badge')),
          );
          final badgeDecoration = badge.decoration! as BoxDecoration;
          expect(badgeDecoration.color, Colors.white);
          final border = badgeDecoration.border! as Border;
          expect(border.top.color, Colors.black);
          expect(border.top.width, 1);

          final probeBtn = find.byKey(const ValueKey('vps-probe-button'));
          await tester.ensureVisible(probeBtn);
          await tester.pumpAndSettle();
          await tester.tap(probeBtn);
          await tester.pumpAndSettle();
          final probeResult = tester.widget<AppText>(
            find.byKey(const ValueKey('vps-probe-result')),
          );
          expect(probeResult.style?.color, Colors.black);
        },
      );

      testWidgets(
        'uses high-contrast success colors and opaque badges in Dark themes',
        (tester) async {
          themeModeNotifier.value = ThemeMode.dark;
          await VpsFallbackPreferences.instance.save(
            const VpsFallbackConfig(
              mode: BackendRouteMode.auto,
              serverUrl: 'https://vps.example.com',
            ),
            customSecret: 'ui-test-secret-1234',
          );
          await pumpPage(tester, brightness: Brightness.dark);

          final dot = tester.widget<Container>(
            find.byKey(const ValueKey('vps-route-status-dot')),
          );
          expect(
            (dot.decoration! as BoxDecoration).color,
            const Color(0xFF6EE7A0),
          );

          final badge = tester.widget<Container>(
            find.byKey(const ValueKey('vps-mode-badge')),
          );
          final badgeDecoration = badge.decoration! as BoxDecoration;
          final badgeColor = badgeDecoration.color!;
          expect((badgeColor.toARGB32() >> 24) & 0xFF, 0xFF);
          final border = badgeDecoration.border! as Border;
          expect(border.top.width, 1);

          final probeBtn = find.byKey(const ValueKey('vps-probe-button'));
          await tester.ensureVisible(probeBtn);
          await tester.pumpAndSettle();
          await tester.tap(probeBtn);
          await tester.pumpAndSettle();
          final probeResult = tester.widget<AppText>(
            find.byKey(const ValueKey('vps-probe-result')),
          );
          expect(probeResult.style?.color, const Color(0xFF6EE7A0));
        },
      );
    });
  }
}
