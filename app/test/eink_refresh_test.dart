import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/app_log.dart';
import 'package:fqapp/services/eink_refresh.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('fqapp/eink-refresh');

  setUp(() {
    EinkRefreshService.instance.resetForTest();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  tearDown(() {
    EinkRefreshService.instance.resetForTest();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('无厂商接口时 requestRefresh 走软件白闪且能力为空', () async {
    final service = EinkRefreshService.instance;
    final before = service.flashRequest.value;
    final caps = await service.capabilities;
    expect(caps.hasAnyCapability, isFalse);
    expect(caps.supportedModes, isEmpty);
    expect(await service.supported, isFalse);
    expect(await service.setMode(EinkRefreshMode.fast), isFalse);
    expect(await service.setMode(EinkRefreshMode.system), isTrue);
    await service.restore();
    await service.requestRefresh();
    expect(service.flashRequest.value, before + 1);
  });

  test('无厂商接口时 refreshIfSupported 不触发软件白闪', () async {
    final service = EinkRefreshService.instance;
    final before = service.flashRequest.value;
    expect(await service.supported, isFalse);
    // 弹窗关闭这类不改变正文的场景只用厂商接口，不能把正文盖白（#172）。
    expect(await service.refreshIfSupported(), isFalse);
    expect(service.flashRequest.value, before);
  });

  test('仅支持全刷的厂商通道：隐藏快刷、全刷走原生、不支持模式静默降级', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return switch (call.method) {
            'getCapabilities' => {
              'driver': 'eink-service',
              'canFullRefresh': true,
              'canFastMode': false,
              'diagnostics':
                  'device=YXT/S4; driver=eink-service; currentMode=12; methods=[getMode(0),sendOneFullFrame(0),setMode(1)]',
            },
            'fullRefresh' => true,
            'setMode' => call.arguments == 'system' || call.arguments == 'full',
            'restore' => true,
            _ => null,
          };
        });

    final service = EinkRefreshService.instance;
    final beforeFlash = service.flashRequest.value;
    final caps = await service.capabilities;

    expect(caps.driver, 'eink-service');
    expect(caps.supportedModes, [EinkRefreshMode.system, EinkRefreshMode.full]);
    expect(
      caps.resolveEffectiveMode(EinkRefreshMode.fast),
      EinkRefreshMode.system,
    );
    expect(
      AppLog.instance.entries.any(
        (entry) =>
            entry.tag == 'eink' && entry.message.contains('currentMode=12'),
      ),
      isTrue,
    );

    await service.requestRefresh();
    expect(service.flashRequest.value, beforeFlash);
    expect(calls.where((c) => c.method == 'fullRefresh').length, 1);

    // 不支持快刷时静默降级为 system 发给原生层。
    expect(await service.setMode(EinkRefreshMode.fast), isTrue);
    expect(calls.last.method, 'setMode');
    expect(calls.last.arguments, 'system');

    await service.restore();
    expect(calls.last.method, 'restore');
  });

  test('支持全刷与快刷的厂商通道（BOOX）：三种模式均可用并支持 restore', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return switch (call.method) {
            'getCapabilities' => {
              'driver': 'onyx',
              'canFullRefresh': true,
              'canFastMode': true,
              'diagnostics': 'device=ONYX/Leaf3; driver=onyx',
            },
            'fullRefresh' => true,
            'setMode' => true,
            'restore' => true,
            _ => null,
          };
        });

    final service = EinkRefreshService.instance;
    final caps = await service.capabilities;
    expect(caps.supportedModes, [
      EinkRefreshMode.system,
      EinkRefreshMode.full,
      EinkRefreshMode.fast,
    ]);

    expect(await service.setMode(EinkRefreshMode.fast), isTrue);
    expect(calls.last.method, 'setMode');
    expect(calls.last.arguments, 'fast');

    await service.restore();
    expect(calls.last.method, 'restore');
  });

  test('探测期间退出阅读页不再启用快刷', () async {
    final probe = Completer<Object?>();
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          if (call.method == 'getCapabilities') return probe.future;
          return true;
        });
    final service = EinkRefreshService.instance;
    final pending = service.setMode(EinkRefreshMode.fast);
    final concurrent = service.capabilities;
    await service.restore();
    probe.complete({'driver': 'onyx', 'canFastMode': true});
    expect(await pending, isFalse);
    expect((await concurrent).supportedModes, [
      EinkRefreshMode.system,
      EinkRefreshMode.fast,
    ]);
    expect(calls, ['getCapabilities']);
  });

  test('ReaderPreferences 持久化与 JSON 往返保留 einkRefreshMode', () async {
    SharedPreferences.setMockInitialValues({});
    const saved = ReaderPreferences(einkRefreshMode: EinkRefreshMode.full);
    await saved.save();

    final loaded = await ReaderPreferences.load();
    expect(loaded.einkRefreshMode, EinkRefreshMode.full);

    final roundtrip = ReaderPreferences.fromJson(saved.toJson());
    expect(roundtrip.einkRefreshMode, EinkRefreshMode.full);

    final invalid = ReaderPreferences.fromJson({'einkRefreshMode': 'unknown'});
    expect(invalid.einkRefreshMode, EinkRefreshMode.system);
  });
}
