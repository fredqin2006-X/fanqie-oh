import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:fqapp/models/audio_extra.dart';
import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/services/audio_tone_catalog.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/widgets/audio/default_voice_sheet.dart';
import 'package:fqapp/widgets/wenku/wenku_overlay.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/flutter_test_compat.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AudioPreferences.instance.resetForTest();
    AudioToneCatalog.instance.resetForTest();
  });

  tearDown(() {
    AudioPreferences.instance.resetForTest();
    AudioToneCatalog.instance.resetForTest();
    debugDefaultTargetPlatformOverride = null;
  });

  Finder menuOption(String label) => find.descendant(
    of: find.byType(GlassMenuItem),
    matching: find.text(label),
  );

  test(
    'default listening rate persists and rejects invalid saved values',
    () async {
      final prefs = AudioPreferences.instance;
      await prefs.load();
      expect(prefs.defaultRate.value, 1);
      await prefs.setDefaultRate(1.75);
      prefs.resetForTest();
      await prefs.load();
      expect(prefs.defaultRate.value, 1.75);
      for (final corrupt in <Object>[
        0,
        -1,
        99,
        'fast',
        double.nan,
        double.infinity,
      ]) {
        SharedPreferences.setMockInitialValues({
          AudioPreferences.defaultRateKey: corrupt,
        });
        prefs.resetForTest();
        await prefs.load();
        expect(prefs.defaultRate.value, 1);
      }
      await expectLater(prefs.setDefaultRate(9), throwsArgumentError);
    },
  );

  testWidgets(
    'Windows listening settings place default rate beside default voice',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        await tester.binding.setSurfaceSize(const Size(1280, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(const MaterialApp(home: SettingsPage()));
        await tester.pumpAndSettle();
        await tester.tap(find.text('听书与短剧'));
        await tester.pumpAndSettle();
        expect(find.text('默认音色'), findsOneWidget);
        expect(find.text('默认倍速'), findsOneWidget);
        expect(find.text('听书变速引擎'), findsNothing);
        expect(find.textContaining('系统朗读'), findsNothing);
        expect(
          tester.getTopLeft(find.text('默认倍速')).dy,
          greaterThan(tester.getTopLeft(find.text('默认音色')).dy),
        );
        await tester.tap(find.text('默认倍速'));
        await tester.pumpAndSettle();
        await tester.tap(menuOption('1.75x'));
        await tester.pumpAndSettle();
        expect(AudioPreferences.instance.defaultRate.value, 1.75);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getDouble(AudioPreferences.defaultRateKey), 1.75);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets('default voice sheet shows cached voices offline and saves one', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(const MaterialApp(home: SettingsPage()));
      await tester.pumpAndSettle();
      await tester.tap(find.text('听书与短剧'));
      await tester.pumpAndSettle();

      expect(find.text('默认音色'), findsOneWidget);
      await tester.tap(find.text('默认音色'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('default_voice_picker')), findsOneWidget);
      expect(find.byKey(const Key('default_voice_automatic')), findsOneWidget);
      expect(find.text('多角色对话'), findsWidgets);
      expect(find.text('单人音色'), findsOneWidget);
      for (final label in ['甜美少女音', '开朗青年音', '清亮青叔音', '温柔淑女音']) {
        expect(find.text(label), findsOneWidget, reason: label);
      }

      final sweet = find.byKey(const ValueKey('default_voice_option_1'));
      await tester.ensureVisible(sweet);
      await tester.pumpAndSettle();
      await tester.tap(sweet);
      await tester.pumpAndSettle();

      const expected = DefaultVoicePreference.tone(toneId: '1', title: '甜美少女音');
      expect(AudioPreferences.instance.defaultVoice.value, expected);
      final storage = await SharedPreferences.getInstance();
      expect(
        storage.getString('audio_default_listening_voice'),
        expected.toStorageValue(),
      );
      expect(find.text('甜美少女音'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets(
    'default voice picker groups voices and keeps a saved tone missing offline',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 932));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final selected = const DefaultVoicePreference.tone(
        toneId: '999',
        title: '旧版音色',
      );
      DefaultVoicePreference? picked;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DefaultVoicePickerBody(
              selected: selected,
              catalog: AudioToneCatalog.instance.tones.value,
              onSelect: (preference) => picked = preference,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('default_voice_automatic')), findsOneWidget);
      expect(find.text('多角色对话'), findsWidgets);
      expect(find.text('单人音色'), findsOneWidget);
      expect(find.text('旧版音色'), findsOneWidget);
      expect(find.text('已保存'), findsOneWidget);
      expect(find.text('本地暂无音色详情，不可用时自动回退'), findsOneWidget);
      expect(
        find.byKey(const Key('default_voice_fallback_hint')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('default_voice_option_999')),
          matching: find.byIcon(LucideIcons.check),
        ),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('default_voice_automatic')));
      expect(picked?.isAutomatic, isTrue);

      picked = null;
      final sweet = find.byKey(const ValueKey('default_voice_option_1'));
      await tester.ensureVisible(sweet);
      await tester.pumpAndSettle();
      await tester.tap(sweet);
      expect(
        picked,
        const DefaultVoicePreference.tone(toneId: '1', title: '甜美少女音'),
      );
    },
  );

  testWidgets('default voice grid collapses to one column for large text', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(430, 932));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
          child: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: DefaultVoicePickerBody(
                selected: const DefaultVoicePreference.automatic(),
                catalog: AudioToneCatalog.instance.tones.value,
                onSelect: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final first = find.byKey(const ValueKey('default_voice_option_74'));
    final second = find.byKey(const ValueKey('default_voice_option_64'));
    expect(tester.getTopLeft(first).dx, tester.getTopLeft(second).dx);
    expect(
      tester.getTopLeft(second).dy,
      greaterThan(tester.getBottomLeft(first).dy),
    );
  });

  // issue #129 / #170：听书高倍速的电音/金属感来自 Media3 内建的 Sonic 时伸缩，
  // 但 1.0.133 把默认换成 WSOLA 后部分设备一直「缓冲中」没有任何声音，所以默认
  // 退回内建 Sonic，WSOLA 仍可在设置里手动选择并落盘。
  testWidgets('听书变速引擎默认内建 Sonic，可切到 WSOLA 并持久化', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await tester.pumpWidget(const MaterialApp(home: SettingsPage()));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('听书与短剧'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('听书与短剧'));
      await tester.pumpAndSettle();

      expect(find.text('听书变速引擎'), findsOneWidget);
      expect(find.text(AudioRateEngine.builtIn.label), findsOneWidget);

      await tester.ensureVisible(find.text('听书变速引擎'));
      await tester.tap(find.text('听书变速引擎'));
      await tester.pumpAndSettle();
      expect(menuOption(AudioRateEngine.wsola.label), findsOneWidget);
      expect(menuOption(AudioRateEngine.builtIn.label), findsOneWidget);

      await tester.tap(menuOption(AudioRateEngine.wsola.label));
      await tester.pumpAndSettle();

      expect(AudioPreferences.instance.rateEngine.value, AudioRateEngine.wsola);
      final preferences = await SharedPreferences.getInstance();
      expect(preferences.getString('audio_rate_engine'), 'wsola');
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
