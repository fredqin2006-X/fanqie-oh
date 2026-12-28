import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:fqapp/pages/screen_capture_settings_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/screen_capture_protection.dart';
import 'package:fqapp/widgets/app_ui/app_ui_scope.dart';
import 'package:fqapp/widgets/settings/settings_archive_rows.dart';

import 'support/flutter_test_compat.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(ScreenCaptureProtection.channelName);

  setUp(() {
    ScreenCaptureProtection.instance.resetForTest();
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    ScreenCaptureProtection.instance.resetForTest();
  });

  Widget wrapApp() {
    final store = AppThemeStyleStore()..value = AppThemeStyle.archive;
    addTearDown(store.dispose);
    return AppUiScope(
      store: store,
      child: MaterialApp(
        theme: AppTheme.createTheme(
          Brightness.light,
          style: AppThemeStyle.archive,
        ),
        home: const ScreenCaptureSettingsPage(),
      ),
    );
  }

  testWidgets('Android shows the exact system screenshot and recording scope', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            if (call.method == 'getEnabled') return false;
            if (call.method == 'setEnabled') return true;
            return null;
          });

      await tester.pumpWidget(wrapApp());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(
        find.text('使用 Android FLAG_SECURE，阻止系统截图和系统录屏捕获此应用窗口。默认为关闭。'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('screen-capture-protection-toggle')),
        findsOneWidget,
      );
      expect(ScreenCaptureProtection.instance.enabled.value, isFalse);

      await tester.tap(
        find.byKey(const ValueKey('screen-capture-protection-toggle')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(calls.map((call) => call.method), ['getEnabled', 'setEnabled']);
      expect(calls.last.arguments, isTrue);
      expect(ScreenCaptureProtection.instance.enabled.value, isTrue);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets(
    'unsupported platforms expose a disabled switch and clear limits',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        await tester.pumpWidget(wrapApp());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        expect(find.text('当前平台不支持系统级截图或录屏拦截，此开关不可用。'), findsOneWidget);
        expect(find.text('此平台不会遮挡最近任务预览，也不会阻止系统或第三方工具截图、录屏。'), findsOneWidget);
        final toggle = tester.widget<SettingsToggleRow>(
          find.byKey(const ValueKey('screen-capture-protection-toggle')),
        );
        expect(toggle.onChanged, isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );
}
