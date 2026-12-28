import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/plugin_manager.dart';
import 'package:fqapp/widgets/book_source_switcher.dart';
import 'package:fqapp/widgets/home/home_design.dart';
import 'package:fqapp/widgets/plugin_capability_degraded.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const partialPlugin = InstalledPlugin(
    id: 'org.example.partial',
    name: '测试精简书源',
    version: '1.0.0',
    author: 'Tester',
    description: '仅支持搜索与正文',
    zipPath: '/tmp/partial.zip',
    capabilities: ['search', 'detail', 'chapters', 'content'],
    httpHosts: ['example.com'],
    signedRequestHosts: [],
    trustLevel: 'unsigned_third_party',
    enabled: true,
  );

  const fullPlugin = InstalledPlugin(
    id: 'org.fqapp.novel_official',
    name: '官方小说书源',
    version: '1.1.0',
    author: 'FQApp',
    description: '全能力官方书源',
    zipPath: '/tmp/official.zip',
    capabilities: [
      'home',
      'search',
      'categories',
      'rankings',
      'detail',
      'chapters',
      'content',
      'bookReviews',
      'audio',
      'drama',
      'motion_comic',
      'comic',
    ],
    httpHosts: [],
    signedRequestHosts: ['api5-normal-sinfonlineb.fqnovel.com'],
    trustLevel: 'official',
    enabled: true,
  );

  test(
    'InstalledPlugin capability matrix reports supported & missing caps',
    () {
      expect(partialPlugin.supportsSearch, isTrue);
      expect(partialPlugin.supportsNovelFullChain, isTrue);
      expect(partialPlugin.supportsHome, isFalse);
      expect(partialPlugin.supportsCategories, isFalse);
      expect(partialPlugin.supportsRankings, isFalse);
      expect(partialPlugin.supportsBookReviews, isFalse);
      expect(partialPlugin.capabilityLabels, ['搜索', '详情', '正文']);

      expect(fullPlugin.isOfficial, isTrue);
      expect(fullPlugin.supportsHome, isTrue);
      expect(fullPlugin.supportsCategories, isTrue);
      expect(fullPlugin.supportsRankings, isTrue);
      expect(fullPlugin.supportsBookReviews, isTrue);
      expect(
        fullPlugin.capabilityLabels,
        containsAll([
          '首页',
          '搜索',
          '分类',
          '榜单',
          '详情',
          '正文',
          '评论',
          '听书',
          '短剧',
          '漫剧',
          '漫画',
        ]),
      );
    },
  );

  testWidgets('PluginCapabilityDegradedView shows explicit degradation copy', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: PluginCapabilityDegradedView(
            plugin: partialPlugin,
            capabilityLabel: '榜单',
          ),
        ),
      ),
    );
    expect(find.text('当前书源不支持「榜单」'), findsOneWidget);
    expect(find.textContaining('测试精简书源'), findsOneWidget);
    expect(find.text('切回内置默认'), findsOneWidget);
  });

  testWidgets('BookSourceSwitcherChip renders default source label', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await PluginManager.instance.setActiveSource(null);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Center(child: BookSourceSwitcherChip())),
      ),
    );
    expect(find.text('默认书源'), findsOneWidget);
    final chip = find.byKey(const Key('home_source_switcher_button'));
    expect(tester.getSize(chip).height, 40);
    expect(tester.getSize(chip).width, greaterThan(80));
    final decoration =
        tester
                .widget<Container>(
                  find
                      .descendant(of: chip, matching: find.byType(Container))
                      .first,
                )
                .decoration!
            as BoxDecoration;
    expect(
      decoration.color,
      HomePalette.of(
        tester.element(find.byType(BookSourceSwitcherChip)),
      ).searchBar,
    );
    expect(decoration.borderRadius, BorderRadius.circular(20));
    expect(decoration.border, isNull);
    expect(find.byIcon(LucideIcons.chevron_down), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'embedded chip compacts default source and expands active source',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      PluginManager.instance.resetForTest();
      LegadoSourceStore.instance.resetForTest();
      addTearDown(() {
        PluginManager.instance.resetForTest();
        LegadoSourceStore.instance.resetForTest();
      });
      await PluginManager.instance.init();
      await LegadoSourceStore.instance.init();

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(child: BookSourceSwitcherChip(embedded: true)),
          ),
        ),
      );
      final chip = find.byKey(const Key('home_source_switcher_button'));
      expect(tester.getSize(chip), const Size(44, 44));
      expect(find.text('默认书源'), findsNothing);
      expect(find.byIcon(LucideIcons.book_open), findsOneWidget);
      expect(find.byIcon(LucideIcons.chevron_down), findsOneWidget);

      await LegadoSourceStore.instance.upsertAll(const [
        LegadoBookSource(
          bookSourceUrl: 'https://search.example.test',
          bookSourceName: '社区测试源',
          enabled: true,
        ),
      ]);
      await LegadoSourceStore.instance.setActiveSource(
        'https://search.example.test',
      );
      await tester.pumpAndSettle();

      expect(tester.getSize(chip).height, 44);
      expect(tester.getSize(chip).width, greaterThan(44));
      expect(find.text('社区测试源'), findsOneWidget);
      expect(find.byIcon(LucideIcons.code_xml), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
