import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/l10n/app_localizations.dart';
import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/services/app_locale_service.dart';
import 'package:fqapp/services/chinese_render_binding.dart';
import 'package:fqapp/services/reader_config_values.dart';
import 'package:fqapp/services/reader_content_config.dart';
import 'package:fqapp/widgets/wenku/src/app_text.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    AppLocaleService.instance.resetForTest();
    ReaderChineseConverter.resetForTest();
    ReaderChineseConverter.loadTableForTest(
      2,
      '简=簡\n体=體\n设=設\n置=置\n语=語\n言=言\n外观=外觀\n阅读=閱讀\n书架=書架\n界面=介面',
    );
    ReaderChineseConverter.loadTableForTest(
      1,
      '簡=简\n體=体\n設=设\n語=语\n外觀=外观\n閱讀=阅读\n書架=书架\n介面=界面',
    );
    ReaderContentConfig.global = const ReaderConfigValues();
  });

  tearDown(() {
    AppLocaleService.instance.resetForTest();
    ReaderChineseConverter.resetForTest();
  });

  test(
    'persists zh_TW preference and syncs reader chineseConverterType',
    () async {
      final service = AppLocaleService.instance;
      expect(service.isTraditionalChinese, isFalse);

      await service.select(AppLocalePreference.zhTW);
      expect(service.isTraditionalChinese, isTrue);
      expect(service.materialLocale, AppLocalizations.traditionalChineseLocale);
      expect(ReaderContentConfig.global.integer('chineseConverterType'), 2);

      service.resetForTest();
      await service.load();
      expect(service.preference.value, AppLocalePreference.zhTW);

      await service.select(AppLocalePreference.zhCN);
      expect(service.isTraditionalChinese, isFalse);
      expect(ReaderContentConfig.global.integer('chineseConverterType'), 0);

      // Explicit T2S (1) chosen in reader must be preserved.
      await ReaderContentConfig.saveGlobal({'chineseConverterType': 1});
      await service.select(AppLocalePreference.zhTW);
      expect(ReaderContentConfig.global.integer('chineseConverterType'), 1);
    },
  );

  test(
    'convert and convertSpan preserve styles, recognizers, and ASCII',
    () async {
      final service = AppLocaleService.instance;
      await service.select(
        AppLocalePreference.zhTW,
        syncReaderConverter: false,
      );

      expect(service.convert('外观设置'), '外觀設置');
      expect(service.convert('ABC-123'), 'ABC-123');

      final recognizer = TapGestureRecognizer();
      addTearDown(recognizer.dispose);
      final original = TextSpan(
        text: '阅读',
        style: const TextStyle(fontSize: 16),
        recognizer: recognizer,
        children: const [
          TextSpan(text: '书架'),
          TextSpan(text: '123'),
        ],
      );

      final converted = service.convertSpan(original) as TextSpan;
      expect(converted.text, '閱讀');
      expect(converted.style?.fontSize, 16);
      expect(identical(converted.recognizer, recognizer), isTrue);
      expect((converted.children![0] as TextSpan).text, '書架');
      expect((converted.children![1] as TextSpan).text, '123');

      const asciiSpan = TextSpan(text: 'NO.001');
      expect(identical(service.convertSpan(asciiSpan), asciiSpan), isTrue);
    },
  );

  test(
    'matchesQuery supports searching in both Traditional and Simplified',
    () {
      final service = AppLocaleService.instance;
      expect(service.matchesQuery('外观设置', '外观'), isTrue);
      expect(service.matchesQuery('外观设置', '外觀'), isTrue);
      expect(service.matchesQuery('界面语言', '介面'), isTrue);
      expect(service.matchesQuery('界面语言', '音樂'), isFalse);
    },
  );

  testWidgets(
    'TraditionalChineseRenderConverter converts and restores RenderParagraph',
    (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Text('外观设置'),
        ),
      );

      final renderParagraph = tester.renderObject<RenderParagraph>(
        find.byType(RichText),
      );
      expect(renderParagraph.text.toPlainText(), '外观设置');

      await AppLocaleService.instance.select(
        AppLocalePreference.zhTW,
        syncReaderConverter: false,
      );
      final converted = TraditionalChineseRenderConverter.instance
          .syncRenderTree(renderParagraph);
      expect(converted, isTrue);
      expect(renderParagraph.text.toPlainText(), '外觀設置');

      // Second pass on already-converted paragraph is a no-op.
      expect(
        TraditionalChineseRenderConverter.instance.syncRenderTree(
          renderParagraph,
        ),
        isFalse,
      );

      // Switching back to Simplified restores the original Simplified span.
      await AppLocaleService.instance.select(
        AppLocalePreference.zhCN,
        syncReaderConverter: false,
      );
      final restored = TraditionalChineseRenderConverter.instance
          .syncRenderTree(renderParagraph);
      expect(restored, isTrue);
      expect(renderParagraph.text.toPlainText(), '外观设置');
    },
  );

  test(
    'system preference syncs reader chineseConverterType for Traditional and Simplified system locales',
    () async {
      final service = AppLocaleService.instance;
      AppLocaleService.resolveLocale(
        const Locale('zh', 'TW'),
        AppLocalizations.supportedLocales,
      );

      await service.select(AppLocalePreference.system);
      expect(service.isTraditionalChinese, isTrue);
      expect(ReaderContentConfig.global.integer('chineseConverterType'), 2);

      AppLocaleService.resolveLocale(
        const Locale('zh', 'CN'),
        AppLocalizations.supportedLocales,
      );
      await service.select(AppLocalePreference.system);
      expect(service.isTraditionalChinese, isFalse);
      expect(ReaderContentConfig.global.integer('chineseConverterType'), 0);

      // Explicit T2S (1) chosen in reader must still be preserved under system locale.
      await ReaderContentConfig.saveGlobal({'chineseConverterType': 1});
      AppLocaleService.resolveLocale(
        const Locale('zh', 'HK'),
        AppLocalizations.supportedLocales,
      );
      await service.select(AppLocalePreference.system);
      expect(ReaderContentConfig.global.integer('chineseConverterType'), 1);
    },
  );

  testWidgets(
    'AppText stays a Text subclass and converts data/semanticsLabel',
    (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: AppText('外观设置', semanticsLabel: '界面设置'),
        ),
      );

      final simplifiedWidget = tester.widget<Text>(find.byType(AppText));
      expect(simplifiedWidget, isA<Text>());
      expect(simplifiedWidget.data, '外观设置');
      expect(simplifiedWidget.semanticsLabel, '界面设置');
      expect(find.text('外观设置'), findsOneWidget);

      await AppLocaleService.instance.select(
        AppLocalePreference.zhTW,
        syncReaderConverter: false,
      );
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: AppText('外观设置', semanticsLabel: '界面设置'),
        ),
      );

      final traditionalWidget = tester.widget<Text>(find.byType(AppText));
      expect(traditionalWidget, isA<Text>());
      expect(traditionalWidget.data, '外觀設置');
      expect(traditionalWidget.semanticsLabel, '介面設置');
      expect(find.text('外觀設置'), findsOneWidget);
      expect(find.text('外观设置'), findsNothing);
    },
  );

  testWidgets('SettingsPage renders Traditional Chinese language summary', (
    tester,
  ) async {
    await AppLocaleService.instance.select(
      AppLocalePreference.zhTW,
      syncReaderConverter: false,
    );

    await tester.pumpWidget(
      MaterialApp(
        locale: AppLocaleService.instance.materialLocale,
        supportedLocales: AppLocalizations.supportedLocales,
        localeResolutionCallback: AppLocaleService.resolveLocale,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        home: const SettingsPage(),
      ),
    );
    await tester.pumpAndSettle();

    // Open Appearance category on mobile layout or view directly if expanded.
    final appearanceTile = find.text('外觀與顯示');
    if (appearanceTile.evaluate().isNotEmpty) {
      await tester.tap(appearanceTile.first);
      await tester.pumpAndSettle();
    }
    expect(find.text('語言設定'), findsWidgets);
    expect(find.text('繁體中文'), findsWidgets);
  });

  testWidgets(
    'AppWidgetsFlutterBinding.ensureInitialized reuses existing test binding',
    (tester) async {
      expect(
        identical(
          AppWidgetsFlutterBinding.ensureInitialized(),
          WidgetsBinding.instance,
        ),
        isTrue,
      );
    },
  );

  testWidgets(
    'loads real s2t/t2s assets, converts lazy SliverList items, and skips RenderEditable',
    (tester) async {
      ReaderChineseConverter.resetForTest();
      expect(ReaderChineseConverter.isLoaded, isFalse);

      final beforeRevision = AppLocaleService.instance.dictionaryRevision.value;
      await tester.runAsync(
        () => AppLocaleService.instance.ensureDictionaryLoaded(),
      );
      expect(ReaderChineseConverter.isLoaded, isTrue);
      expect(ReaderChineseConverter.isLoadedFor(1), isTrue);
      expect(
        AppLocaleService.instance.dictionaryRevision.value,
        greaterThan(beforeRevision),
      );

      final controller = TextEditingController(text: '外观设置-用户输入');
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                TextField(controller: controller),
                Expanded(
                  child: ListView.builder(
                    itemCount: 3,
                    itemBuilder: (_, index) => Text('阅读设置第$index项'),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await AppLocaleService.instance.select(
        AppLocalePreference.zhTW,
        syncReaderConverter: false,
      );

      final rootRenderObject = tester.binding.renderViews.first;
      expect(
        TraditionalChineseRenderConverter.instance.syncRenderTree(
          rootRenderObject,
        ),
        isTrue,
      );

      final paragraphs = tester
          .renderObjectList<RenderParagraph>(find.byType(RichText))
          .map((p) => p.text.toPlainText())
          .toList();
      expect(paragraphs, contains('閱讀設置第0項'));
      expect(paragraphs, contains('閱讀設置第2項'));

      final editable = tester
          .state<EditableTextState>(find.byType(EditableText))
          .renderEditable;
      expect(editable.text?.toPlainText(), '外观设置-用户输入');

      // Switching back restores lazy list paragraphs cleanly.
      await AppLocaleService.instance.select(
        AppLocalePreference.zhCN,
        syncReaderConverter: false,
      );
      expect(
        TraditionalChineseRenderConverter.instance.syncRenderTree(
          rootRenderObject,
        ),
        isTrue,
      );
      final restoredParagraphs = tester
          .renderObjectList<RenderParagraph>(find.byType(RichText))
          .map((p) => p.text.toPlainText())
          .toList();
      expect(restoredParagraphs, contains('阅读设置第0项'));
      expect(restoredParagraphs, contains('阅读设置第2项'));
    },
  );

  test(
    'TraditionalChineseRootPipelineOwner skips sync on idle flushLayout',
    () {
      var syncCalls = 0;
      final owner = TraditionalChineseRootPipelineOwner(() {
        syncCalls++;
        return false;
      });
      addTearDown(owner.dispose);

      owner.flushLayout();
      owner.flushLayout();

      expect(syncCalls, 0);
    },
  );

  test('TraditionalChineseRootPipelineOwner rescans after invalidation', () {
    var syncCalls = 0;
    final invalidation = ValueNotifier<int>(0);
    final owner = TraditionalChineseRootPipelineOwner(() {
      syncCalls++;
      return false;
    }, conversionInvalidation: invalidation);
    addTearDown(() {
      owner.dispose();
      invalidation.dispose();
    });

    owner.flushLayout();
    expect(syncCalls, 0);

    // 字典加载 / 语言切换只通知、不产生布局脏节点：下一帧即使空闲也要重扫。
    invalidation.value++;
    owner.flushLayout();
    expect(syncCalls, 2);

    // 重扫后恢复空闲跳过。
    owner.flushLayout();
    expect(syncCalls, 2);
  });

  testWidgets(
    'TraditionalChineseRootPipelineOwner syncs when a child owner needs layout',
    (tester) async {
      final layoutStates = <bool>[];
      late final RenderView renderView;
      final root = TraditionalChineseRootPipelineOwner(() {
        layoutStates.add(renderView.debugNeedsLayout);
        return false;
      });
      // 生产形态：RenderView 挂在子 PipelineOwner 上，脏节点也只进子
      // owner 的列表，根节点自己的 nodesNeedingLayout 是空的。
      final viewOwner = PipelineOwner();
      root.adoptChild(viewOwner);
      addTearDown(() {
        viewOwner.rootNode = null;
        root.dropChild(viewOwner);
        viewOwner.dispose();
        renderView.dispose();
        root.dispose();
      });

      // 空闲帧：整棵 PipelineOwner 树都没有待布局节点时不做全树扫描。
      root.flushLayout();
      expect(layoutStates, isEmpty);

      renderView = RenderView(
        view: tester.view,
        configuration: TestViewConfiguration.fromView(view: tester.view),
      );
      viewOwner.rootNode = renderView;
      renderView.prepareInitialFrame();

      // 有待布局节点：布局前预扫描一次，布局后补扫描一次。
      root.flushLayout();
      expect(layoutStates, [true, false]);

      // 布局完成后的下一次调用属于空闲帧，不再扫描。
      root.flushLayout();
      expect(layoutStates, [true, false]);
    },
  );
}
