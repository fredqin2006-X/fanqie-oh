import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reading_statistics_page.dart';
import 'package:fqapp/models/reading_stats.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/widgets/settings/settings_archive_page.dart';

import 'support/app_ui_host.dart';

/// Regression coverage for the statistics route moved onto the Wenku8 archive
/// shell: the archive sections render and the rhythm chart keeps its day
/// selection behaviour.
void main() {
  late Directory directory;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    directory = await Directory.systemTemp.createTemp('fqapp-statistics-');
    Hive.init(directory.path);
    await LibraryStore.instance.init();
    await ShelfStore.instance.init();
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  testWidgets('统计页以档案分区呈现，节律图可选日期', (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(const MaterialApp(home: ReadingStatisticsPage()));
    await tester.pumpAndSettle();

    expect(find.byType(SettingsArchivePage), findsOneWidget);
    expect(find.text('阅读总览'), findsOneWidget);

    final list = find.byKey(const ValueKey('reading-statistics-list'));
    await tester.scrollUntilVisible(
      find.text('阅读节律'),
      200,
      scrollable: find
          .descendant(of: list, matching: find.byType(Scrollable))
          .first,
    );
    expect(find.text('阅读节律'), findsOneWidget);
    final chart = find.byKey(const ValueKey('misc-reading-rhythm-gesture'));
    await tester.ensureVisible(chart);
    await tester.pumpAndSettle();
    expect(chart, findsOneWidget);

    final today = DateTime.now();
    final todayLabel = '${today.year}年${today.month}月${today.day}日';
    expect(find.text(todayLabel), findsOneWidget);

    // Tapping the middle of the trace moves the selected day away from today.
    await tester.tap(chart);
    await tester.pump();
    expect(find.text(todayLabel), findsNothing);
  });

  testWidgets('当前文库展示本机藏书与有阅读记录', (tester) async {
    await tester.runAsync(
      () => ShelfStore.instance.add(
        MediaItem(
          id: 'shelf-book',
          title: '书架里的书',
          cover: '',
          author: '',
          badge: '',
          ep: '',
          kind: 'book',
        ),
      ),
    );
    await tester.runAsync(
      () => LibraryStore.instance.accumulateReadTime('read-book', 'book', 120),
    );
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(const MaterialApp(home: ReadingStatisticsPage()));
    await tester.pumpAndSettle();

    final overview = find.textContaining('当前文库 · ');
    await tester.scrollUntilVisible(
      overview,
      200,
      scrollable: find
          .descendant(
            of: find.byKey(const ValueKey('reading-statistics-list')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(overview, findsOneWidget);
    expect(_metricValue(tester, 'mine-metric-shelf'), '1');
    expect(_metricValue(tester, 'mine-metric-reading'), '1');
  });

  testWidgets('统计榜单在各主题和完整榜单使用同一搜索排序入口', (tester) async {
    await tester.runAsync(() async {
      final now = DateTime.now();
      for (var index = 0; index < 6; index++) {
        final id = 'statistics-book-$index';
        final opened = now.subtract(Duration(days: index));
        await LibraryStore.instance.addHistory({
          'id': id,
          'bookId': id,
          'title': index == 0 ? 'Needle book' : 'Book $index',
          'author': index == 0 ? 'Target Author' : 'Author $index',
          'cover': '',
          'kind': 'book',
          'time': opened.millisecondsSinceEpoch,
        });
        await LibraryStore.instance.accumulateReadTime(
          id,
          'book',
          60.0 * (index + 1),
          at: opened,
        );
      }
    });
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

    final style = AppThemeStyleStore()..value = AppThemeStyle.archive;
    addTearDown(style.dispose);
    await tester.pumpWidget(
      AppUiHost(store: style, home: const ReadingStatisticsPage()),
    );
    await tester.pumpAndSettle();

    Future<void> revealSearch() async {
      final search = find.byKey(const ValueKey('reading-rank-search'));
      await tester.scrollUntilVisible(
        search,
        220,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
    }

    await revealSearch();
    expect(find.byKey(const ValueKey('reading-rank-sort')), findsOneWidget);
    var search = find.byKey(const ValueKey('reading-rank-search')).first;
    await tester.enterText(search, 'target author');
    await tester.pumpAndSettle();
    expect(find.text('Needle book'), findsOneWidget);
    expect(find.byKey(const ValueKey('reading-rank-no-match')), findsNothing);

    // Literal matching treats regex metacharacters as ordinary text.
    await tester.enterText(search, '[');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('reading-rank-no-match')), findsOneWidget);
    expect(find.text('没有匹配的阅读记录'), findsOneWidget);
    await tester.enterText(search, '');
    await tester.pumpAndSettle();

    for (final theme in const [
      AppThemeStyle.classic,
      AppThemeStyle.minimal,
      AppThemeStyle.archive,
    ]) {
      style.value = theme;
      await tester.pumpAndSettle();
      await revealSearch();
      expect(find.byKey(const ValueKey('reading-rank-search')), findsOneWidget);
      expect(find.byKey(const ValueKey('reading-rank-sort')), findsOneWidget);
      expect(tester.takeException(), isNull);
    }

    final all = find.text('全部').last;
    await tester.ensureVisible(all);
    await tester.pumpAndSettle();
    await tester.tap(all);
    await tester.pumpAndSettle();

    final searchFields = find.byKey(const ValueKey('reading-rank-search'));
    expect(searchFields, findsNWidgets(2));
    final fullList = find.byType(BottomSheet);
    await tester.enterText(searchFields.last, 'Target Author');
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: fullList, matching: find.text('Needle book')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: fullList,
        matching: find.byKey(const ValueKey('reading-rank-empty')),
      ),
      findsNothing,
    );

    final fullListSort = find.byKey(const ValueKey('reading-rank-sort')).last;
    await tester.tap(fullListSort);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('reading-rank-sort-option-recent')),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<DropdownButton<ReadingRankSort>>(fullListSort).value,
      ReadingRankSort.recent,
    );
  });
}

/// The numeric value inside one statistics metric, found by its stable key.
String? _metricValue(WidgetTester tester, String key) {
  final metric = find.byKey(ValueKey(key));
  final texts = tester.widgetList<Text>(
    find.descendant(
      of: metric,
      matching: find.byWidgetPredicate((widget) => widget is Text),
    ),
  );
  return texts
      .map((text) => text.data)
      .firstWhere((data) => data != null && RegExp(r'^\d+$').hasMatch(data));
}
