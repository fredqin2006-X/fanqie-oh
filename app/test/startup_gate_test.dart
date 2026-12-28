// #318：冷启动的两层全屏等待提示被弱化。
//
// 成功路径上，AppBootstrap（本地数据）与 RootShell（本地服务）都不再整屏
// 遮罩：界面先出来，初始化在后台静默完成，等待反馈交给页面内的骨架。
// 失败路径必须原样保留：原因、重试，以及服务面板/离线阅读入口。

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/main.dart';
import 'package:fqapp/pages/api_service_page.dart';
import 'package:fqapp/pages/cached_library_page.dart';
import 'package:fqapp/pages/home_page.dart';
import 'package:fqapp/widgets/home/home_skeleton.dart';

import 'support/pump_until.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  // 启动态骨架是无限脉动，等闸门放行只能有界推进，不能 pumpAndSettle；
  // 共享助手在 test/support/pump_until.dart，骨架相关用例沿用同一写法。

  testWidgets('本地数据就绪前显示骨架与首页加载提示', (tester) async {
    final pending = Completer<void>();
    await tester.pumpWidget(
      MaterialApp(
        home: AppBootstrap(
          initializer: () => pending.future,
          child: const Text('ready'),
        ),
      ),
    );
    await tester.pump();

    // 保留首页骨架，同时显示局部提示和加载动画。
    expect(find.text('正在读取本地数据…'), findsNothing);
    expect(find.text('正在准备首页…'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(HomeSkeleton), findsOneWidget);
    expect(find.text('ready'), findsNothing);

    pending.complete();
    await pumpUntilFound(tester, find.text('ready'));
    expect(find.text('ready'), findsOneWidget);
    expect(find.byType(HomeSkeleton), findsNothing);
  });

  testWidgets('本地服务还没起来时界面先出来，不再整屏遮罩', (tester) async {
    final pending = Completer<void>();
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: RootShell(backendStarter: () => pending.future),
        ),
      ),
    );
    await tester.pump();

    // 首页已经挂上来，等待反馈由页面内的骨架承担。
    expect(find.byType(HomePage), findsOneWidget);
    expect(find.text('正在加载首页推荐…'), findsOneWidget);
    expect(find.text('正在启动本地服务...'), findsNothing);
    expect(find.text('启动失败'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('本地服务启动失败仍保留错误页与重试、服务面板入口', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: RootShell(
            backendStarter: () async {
              throw StateError('核心起不来');
            },
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('启动失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('服务面板'), findsOneWidget);
    expect(find.text('离线阅读'), findsOneWidget);
    // 失败页整屏接管，首页不再挂在下面。
    expect(find.byType(HomePage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('启动骨架带无障碍标签：读屏用户仍知道在读本地数据', (tester) async {
    final handle = tester.ensureSemantics();
    final pending = Completer<void>();
    await tester.pumpWidget(
      MaterialApp(
        home: AppBootstrap(
          initializer: () => pending.future,
          child: const Text('ready'),
        ),
      ),
    );
    await tester.pump();

    expect(find.bySemanticsLabel('正在读取本地数据…'), findsOneWidget);

    pending.complete();
    await pumpUntilFound(tester, find.text('ready'));
    handle.dispose();
  });

  testWidgets('失败页把后端错误原因写出来', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: RootShell(
            backendStarter: () async {
              throw StateError('核心起不来：端口被占');
            },
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.textContaining('端口被占'), findsOneWidget);
  });

  testWidgets('失败页的「服务面板」入口能打开服务面板', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: RootShell(
            backendStarter: () async {
              throw StateError('核心起不来');
            },
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    await tester.tap(find.text('服务面板'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(ApiServicePage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('启动失败时点「配置远程线路」直接打开配置弹窗', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: RootShell(backendStarter: () async => throw StateError('启动失败')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('配置远程线路'));
    await tester.pumpAndSettle();
    expect(find.byType(ApiServicePage), findsOneWidget);
    expect(find.byKey(const Key('vps-url-field')), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('应用线路'), findsOneWidget);
    expect(find.text('本地接口'), findsOneWidget);
  });

  testWidgets('失败页的「离线阅读」入口能打开离线书库', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: RootShell(
            backendStarter: () async {
              throw StateError('核心起不来');
            },
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    await tester.tap(find.text('离线阅读'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(CachedLibraryPage), findsOneWidget);
    // 离线书库页会去开加密 Hive 箱，密钥读取在测试环境里没有平台实现，
    // SecureKeyProvider 的 10s 超时定时器会一直挂着（flutter_test 会因此报
    // 「还有定时器没收」）。把假时钟推过这个超时，失败照常被页面兜住。
    await tester.pump(const Duration(seconds: 11));
    expect(tester.takeException(), isNull);
  });

  testWidgets('重试成功后失败页消失、首页回来', (tester) async {
    var attempts = 0;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: RootShell(
            backendStarter: () async {
              attempts++;
              if (attempts == 1) throw StateError('核心起不来');
            },
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('启动失败'), findsOneWidget);

    await tester.tap(find.text('重试'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('启动失败'), findsNothing);
    expect(find.byType(HomePage), findsOneWidget);
    expect(attempts, 2);
    expect(tester.takeException(), isNull);
  });
}
