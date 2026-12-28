import 'dart:convert';
import 'dart:io';

import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/l10n/app_localizations.dart';
import 'package:fqapp/pages/language_settings_page.dart';
import 'package:fqapp/services/app_locale_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ARB localization resource integrity', () {
    test(
      'app_zh.arb, app_zh_TW.arb, and app_en.arb share identical non-empty keys synced with AppLocalizations',
      () {
        final zhFile = File('lib/l10n/app_zh.arb');
        final zhTwFile = File('lib/l10n/app_zh_TW.arb');
        final enFile = File('lib/l10n/app_en.arb');
        expect(zhFile.existsSync(), isTrue);
        expect(zhTwFile.existsSync(), isTrue);
        expect(enFile.existsSync(), isTrue);

        final zhMap = Map<String, dynamic>.from(
          jsonDecode(zhFile.readAsStringSync()) as Map,
        );
        final zhTwMap = Map<String, dynamic>.from(
          jsonDecode(zhTwFile.readAsStringSync()) as Map,
        );
        final enMap = Map<String, dynamic>.from(
          jsonDecode(enFile.readAsStringSync()) as Map,
        );
        expect(zhMap['@@locale'], 'zh');
        expect(zhTwMap['@@locale'], 'zh_TW');
        expect(enMap['@@locale'], 'en');

        final zhKeys = zhMap.keys.where((k) => !k.startsWith('@')).toSet();
        final zhTwKeys = zhTwMap.keys.where((k) => !k.startsWith('@')).toSet();
        final enKeys = enMap.keys.where((k) => !k.startsWith('@')).toSet();
        expect(zhTwKeys, zhKeys);
        expect(enKeys, zhKeys);
        expect(AppLocalizations.messageKeys, zhKeys);

        for (final key in zhKeys) {
          final zhVal = zhMap[key]?.toString().trim() ?? '';
          final zhTwVal = zhTwMap[key]?.toString().trim() ?? '';
          final enVal = enMap[key]?.toString().trim() ?? '';
          expect(zhVal, isNotEmpty, reason: 'Empty zh value for $key');
          expect(zhTwVal, isNotEmpty, reason: 'Empty zh_TW value for $key');
          expect(enVal, isNotEmpty, reason: 'Empty en value for $key');
          expect(
            zhVal,
            isNot(equals(key)),
            reason: 'Raw key leaked in zh: $key',
          );
          expect(
            zhTwVal,
            isNot(equals(key)),
            reason: 'Raw key leaked in zh_TW: $key',
          );
          expect(
            enVal,
            isNot(equals(key)),
            reason: 'Raw key leaked in en: $key',
          );
          expect(AppLocalizations.zh.lookup(key), zhVal);
          expect(AppLocalizations.zhHant.lookup(key), zhTwVal);
          expect(AppLocalizations.en.lookup(key), enVal);
        }
      },
    );
  });

  group('AppLocaleService persistence & fallback', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      AppLocaleService.instance.resetForTest();
    });

    test(
      'defaults to Simplified Chinese for legacy installs and persists switches',
      () async {
        await AppLocaleService.instance.load();
        expect(
          AppLocaleService.instance.preference.value,
          AppLocalePreference.zhCN,
        );
        expect(
          AppLocaleService.instance.materialLocale,
          const Locale('zh', 'CN'),
        );

        await AppLocaleService.instance.select(AppLocalePreference.enUS);
        expect(
          AppLocaleService.instance.materialLocale,
          const Locale('en', 'US'),
        );

        AppLocaleService.instance.resetForTest();
        await AppLocaleService.instance.load();
        expect(
          AppLocaleService.instance.preference.value,
          AppLocalePreference.enUS,
        );

        // Corrupt or unknown stored locale safely falls back to Simplified Chinese.
        SharedPreferences.setMockInitialValues({
          'app_locale_preference_v1': 'fr_FR',
        });
        AppLocaleService.instance.resetForTest();
        await AppLocaleService.instance.load();
        expect(
          AppLocaleService.instance.preference.value,
          AppLocalePreference.zhCN,
        );
      },
    );

    test(
      'resolveLocale selects English for en*, Traditional Chinese for zh-Hant/TW/HK/MO, and falls back to zh_CN',
      () {
        expect(
          AppLocaleService.resolveLocale(
            const Locale('en', 'GB'),
            AppLocalizations.supportedLocales,
          ),
          const Locale('en', 'US'),
        );
        expect(
          AppLocaleService.resolveLocale(
            const Locale('zh', 'TW'),
            AppLocalizations.supportedLocales,
          ),
          AppLocalizations.traditionalChineseLocale,
        );
        expect(
          AppLocaleService.resolveLocale(
            const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
            AppLocalizations.supportedLocales,
          ),
          AppLocalizations.traditionalChineseLocale,
        );
        expect(
          AppLocaleService.resolveLocale(
            const Locale('ja', 'JP'),
            AppLocalizations.supportedLocales,
          ),
          const Locale('zh', 'CN'),
        );
      },
    );
  });

  group('LanguageSettingsPage live UI switching', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      AppLocaleService.instance.resetForTest();
    });

    testWidgets('switches live between Chinese and English without raw keys', (
      tester,
    ) async {
      await tester.pumpWidget(
        ValueListenableBuilder<AppLocalePreference>(
          valueListenable: AppLocaleService.instance.preference,
          builder: (_, _, _) => MaterialApp(
            locale: AppLocaleService.instance.materialLocale,
            supportedLocales: AppLocalizations.supportedLocales,
            localeResolutionCallback: AppLocaleService.resolveLocale,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              ...GlobalMaterialLocalizations.delegates,
            ],
            home: const LanguageSettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('语言设置'), findsOneWidget);
      expect(find.textContaining('番茄OH'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('locale-option-en')));
      await tester.pumpAndSettle();

      expect(find.text('Language'), findsOneWidget);
      expect(find.text('Interface Language'), findsOneWidget);
      expect(find.textContaining('FanqieOH'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('locale-option-zh-tw')));
      await tester.pumpAndSettle();

      expect(find.text('語言設定'), findsOneWidget);
      expect(find.textContaining('番茄OH'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('locale-option-zh')));
      await tester.pumpAndSettle();

      expect(find.text('语言设置'), findsOneWidget);
      expect(find.textContaining('番茄OH'), findsOneWidget);
    });
  });
}
