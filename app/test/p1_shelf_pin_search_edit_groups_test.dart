import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:flutter/material.dart';
import 'package:fqapp/models/library_backup.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/shelf_categories.dart';
import 'package:fqapp/models/shelf_view_state.dart';
import 'package:fqapp/pages/library_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/classic_shelf_layout.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:fqapp/services/secure_key_provider.dart';
import 'package:fqapp/services/shelf_group_store.dart';
import 'package:fqapp/services/shelf_projection.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/shelf_view_store.dart';
import 'package:fqapp/services/sync/sync_document.dart';
import 'package:fqapp/services/sync/sync_snapshot.dart';
import 'package:fqapp/widgets/bookshelf_card.dart';
import 'package:fqapp/widgets/shelf/shelf_book_edit_sheet.dart';
import 'package:fqapp/widgets/shelf/shelf_design.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

MediaItem _book(
  String id,
  String title, {
  String author = '作者甲',
  String intro = '',
  List<String> categories = const [],
}) => MediaItem(
  id: id,
  title: title,
  cover: '',
  author: author,
  badge: '',
  ep: '',
  kind: 'book',
  intro: intro,
  categories: categories,
);

Widget _host(Widget child, {AppThemeStyle style = AppThemeStyle.classic}) =>
    MaterialApp(
      theme: AppTheme.createTheme(Brightness.light, style: style),
      home: child,
    );

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const secureStorage = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );

  late Directory tempDir;

  setUp(() async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      secureStorage,
      (_) => throw PlatformException(code: 'unavailable'),
    );
    SecureKeyProvider.instance.resetForTest();
    ReaderUnderlineStore.hiveReady = false;
    tempDir = await Directory.systemTemp.createTemp('p1_3_shelf_test_');
    SharedPreferences.setMockInitialValues({});
    ShelfViewStore.instance.resetForTest();
    await Hive.close().timeout(
      const Duration(seconds: 5),
      onTimeout: () => const <void>[],
    );
    Hive.init(tempDir.path);
    await LibraryStore.instance.init();
    await ShelfStore.instance.init();
    await ShelfGroupStore.instance.init();
    await ShelfViewStore.instance.load();
    await ClassicShelfLayout.instance.load();
  });

  tearDown(() async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      secureStorage,
      null,
    );
    SecureKeyProvider.instance.resetForTest();
    await Hive.close().timeout(
      const Duration(seconds: 5),
      onTimeout: () => const <void>[],
    );
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  });

  test(
    'ShelfStore pin/note/editedFields preserve legacy shape, protect mergeFanqie, and round-trip via LibraryBackup & SyncSnapshot',
    () async {
      final plain = _book('101', '普通书');
      final pinned = _book('102', '置顶书', author: '原著');
      await ShelfStore.instance.add(plain);
      await ShelfStore.instance.add(pinned);

      // Unpinned legacy records omit optional keys cleanly.
      final box = Hive.box<dynamic>(ShelfStore.boxName);
      final rawPlain = box.get(ShelfStore.keyOf(plain)) as Map;
      expect(rawPlain.containsKey('pinnedAt'), isFalse);
      expect(rawPlain.containsKey('note'), isFalse);
      expect(rawPlain.containsKey('editedFields'), isFalse);

      // Toggle pin + edit metadata.
      expect(await ShelfStore.instance.togglePin(pinned), isTrue);
      final current = ShelfStore.instance.recordOf(pinned)!;
      expect(current.pinned, isTrue);

      await ShelfStore.instance.updateRecord(
        current.copyWith(
          item: _book(
            '102',
            '自定义标题',
            author: '自定义作者',
            intro: '自定义简介',
            categories: const ['仙侠', '精品'],
          ),
          note: '睡前必读',
          editedFields: const {
            'title',
            'author',
            'intro',
            'categories',
            'note',
          },
        ),
      );

      // Upstream Fanqie enrichment must not overwrite user-edited fields or pin/note.
      await ShelfStore.instance.mergeFanqie([
        ShelfRecord(
          item: _book('102', '远端旧标题', author: '远端作者'),
          addedAt: DateTime.now(),
        ),
      ]);
      final afterMerge = ShelfStore.instance.recordOf(pinned)!;
      expect(afterMerge.pinned, isTrue);
      expect(afterMerge.item.title, '自定义标题');
      expect(afterMerge.item.author, '自定义作者');
      expect(afterMerge.note, '睡前必读');
      expect(afterMerge.item.categories, ['仙侠', '精品']);

      // LibraryBackup + SyncSnapshot canonical round-trip.
      final backup = LibraryBackup.capture(
        shelf: ShelfStore.instance.records(),
        history: const [],
        watched: const {},
      );
      final decoded = LibraryBackup.decode(backup.encode());
      final restored = decoded.shelf.firstWhere((r) => r.item.id == '102');
      expect(restored.pinnedAt, afterMerge.pinnedAt);
      expect(restored.note, '睡前必读');
      expect(restored.editedFields, afterMerge.editedFields);

      final snap = SyncSnapshot.fromBackup(decoded);
      expect(
        syncJson(SyncSnapshot.fromBackup(snap.toBackup()).values),
        syncJson(snap.values),
      );
    },
  );

  test(
    'ShelfStore.mergeFanqie preserves existing title over placeholder and backfillMetadata fills missing fields',
    () async {
      final existing = _book('201', '凡人修仙，开局看守废丹房', author: '枫舟问禅');
      await ShelfStore.instance.add(existing);

      // Re-importing without book_detail passes placeholder '未知作品' and empty cover/author.
      await ShelfStore.instance.mergeFanqie([
        ShelfRecord(
          item: MediaItem(
            id: '201',
            title: '未知作品',
            cover: '',
            author: '',
            ep: '',
            kind: 'book',
            badge: '',
          ),
          addedAt: DateTime.now(),
        ),
        ShelfRecord(
          item: MediaItem(
            id: '202',
            title: '未知作品',
            cover: '',
            author: '',
            ep: '',
            kind: 'book',
            badge: '',
          ),
          addedAt: DateTime.now(),
        ),
      ]);

      final kept = ShelfStore.instance.recordOf(existing)!;
      expect(kept.item.title, '凡人修仙，开局看守废丹房');
      expect(kept.item.author, '枫舟问禅');

      final missingItem = MediaItem(
        id: '202',
        title: '未知作品',
        cover: '',
        author: '',
        ep: '',
        kind: 'book',
        badge: '',
      );
      final filled = await ShelfStore.instance.backfillMetadata(
        missingItem,
        title: '十日终焉',
        cover: 'https://example.com/202.jpg',
        author: '杀虫队队员',
      );
      expect(filled, isTrue);
      final afterBackfill = ShelfStore.instance.recordOf(missingItem)!;
      expect(afterBackfill.item.title, '十日终焉');
      expect(afterBackfill.item.cover, 'https://example.com/202.jpg');
      expect(afterBackfill.item.author, '杀虫队队员');

      // Second backfill must not overwrite already-populated values.
      final second = await ShelfStore.instance.backfillMetadata(
        missingItem,
        title: '不应该覆盖',
        cover: 'https://example.com/other.jpg',
        author: '其他作者',
      );
      expect(second, isFalse);
      expect(ShelfStore.instance.recordOf(missingItem)!.item.title, '十日终焉');
    },
  );

  test(
    'ShelfProjection sorts pinned entries first across all sort modes and filters by multi-field search',
    () {
      final rows = [
        _FakeRow(
          'book:a',
          title: '阿甘正传',
          author: '张三',
          addedAt: 300,
          readTime: 300,
        ),
        _FakeRow(
          'book:b',
          title: '百年孤独',
          author: '李四',
          addedAt: 100,
          readTime: 100,
          pinnedAt: 500,
          note: '魔幻现实主义经典',
          categories: const ['文学'],
        ),
        _FakeRow(
          'book:c',
          title: '沧元图',
          author: '我吃西红柿',
          addedAt: 200,
          readTime: 200,
          pinnedAt: 900,
          intro: '东宁府少年孟川',
        ),
      ];

      for (final sort in ShelfSort.values) {
        final projected = ShelfProjection.apply(
          rows,
          sort: sort,
          reading: ShelfReadingFilter.all,
          source: ShelfSourceFilter.all,
          category: ShelfCategory.all,
          facts: const ShelfFilterFacts(),
          categories: ShelfGroupStore.instance,
        );
        expect(
          projected.map((r) => r.contentKey).toList(),
          ['book:c', 'book:b', 'book:a'],
          reason: 'Pinned rows must stay first under $sort',
        );
      }

      final byNote = ShelfProjection.apply(
        rows,
        sort: ShelfSort.recentRead,
        reading: ShelfReadingFilter.all,
        source: ShelfSourceFilter.all,
        category: ShelfCategory.all,
        facts: const ShelfFilterFacts(),
        categories: ShelfGroupStore.instance,
        searchQuery: '魔幻 文学',
      );
      expect(byNote.map((r) => r.contentKey).toList(), ['book:b']);

      final byGroup = ShelfProjection.apply(
        rows,
        sort: ShelfSort.recentRead,
        reading: ShelfReadingFilter.all,
        source: ShelfSourceFilter.all,
        category: ShelfCategory.all,
        facts: const ShelfFilterFacts(),
        categories: ShelfGroupStore.instance,
        searchQuery: '东宁府 玄幻组',
        groupNameOf: (key) => key == 'book:c' ? '玄幻组' : null,
      );
      expect(byGroup.map((r) => r.contentKey).toList(), ['book:c']);
    },
  );

  test(
    'ImportedBookStore.updateMetadata updates local book title, author, and cover',
    () async {
      final store = ImportedBookStore(
        rootDirectoryProvider: () async => tempDir,
      );
      final imported = await store.importBytes(
        fileName: 'demo.txt',
        bytes: Uint8List.fromList(utf8.encode('第一章 初遇\n正文内容在这里。')),
      );
      final updated = await store.updateMetadata(
        imported.id,
        title: '重命名本地书',
        author: '本地作者',
        coverBytes: Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]),
        coverExtension: 'jpg',
      );
      expect(updated, isNotNull);
      expect(updated!.title, '重命名本地书');
      expect(updated.author, '本地作者');
      expect(updated.coverFile, 'cover.jpg');
      expect(File(updated.coverPath!).existsSync(), isTrue);

      final reloaded = await store.book(imported.id);
      expect(reloaded!.title, '重命名本地书');
      expect(reloaded.author, '本地作者');
      expect(reloaded.coverFile, 'cover.jpg');
    },
  );

  testWidgets(
    'LibraryPage supports top-bar group strip, in-shelf search, pin badge, and book info editing',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      late String groupId;
      await tester.runAsync(() async {
        await ClassicShelfLayout.instance.setLayout(BookshelfLayout.list);
        await ShelfStore.instance.add(_book('1', '青莲剑歌', author: '青崖'));
        await ShelfStore.instance.add(_book('2', '星辰变', author: '番茄'));
        groupId = await ShelfGroupStore.instance.addGroup('在追');
        await ShelfGroupStore.instance.assignKeys(['book:1'], groupId);
      });

      await pumpReaderWidget(tester, _host(const LibraryPage()));
      await pumpReaderAndSettle(tester);

      // 1. The compact group chip opens the existing group sheet.
      expect(find.byKey(const Key('shelf-group-chip')), findsOneWidget);
      await tester.tap(find.byKey(const Key('shelf-group-chip')));
      await pumpReaderAndSettle(tester);
      await tester.tap(find.byKey(ValueKey('shelf-category-option-$groupId')));
      await pumpReaderAndSettle(tester);
      expect(find.text('青莲剑歌'), findsOneWidget);
      expect(find.text('星辰变'), findsNothing);

      // Switch back to All.
      await tester.tap(find.byKey(const Key('shelf-group-chip')));
      await pumpReaderAndSettle(tester);
      await tester.tap(
        find.byKey(const ValueKey('shelf-category-option-_all')),
      );
      await pumpReaderAndSettle(tester);
      expect(find.text('青莲剑歌'), findsOneWidget);
      expect(find.text('星辰变'), findsOneWidget);

      // 2. Pin book:1 via quick actions -> pin badge appears & moves to top.
      await tester.tap(find.byKey(const Key('shelf-item-actions-book:1')));
      await pumpReaderAndSettle(tester);
      await tester.tap(find.byKey(const Key('shelf-quick-pin')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await pumpReaderAndSettle(tester);
      expect(find.byKey(const Key('shelf-pin-badge')), findsOneWidget);
      final cards = tester
          .widgetList<BookshelfListCard>(find.byType(BookshelfListCard))
          .toList();
      expect(cards.first.item.id, '1');
      expect(cards.first.pinned, isTrue);

      // 3. Edit book info via quick actions -> title & note update live.
      await tester.tap(find.byKey(const Key('shelf-item-actions-book:1')));
      await pumpReaderAndSettle(tester);
      await tester.tap(find.byKey(const Key('shelf-quick-edit')));
      await pumpReaderAndSettle(tester);
      await tester.enterText(
        find.byKey(const Key('book-edit-title-input')),
        '青莲剑歌·典藏版',
      );
      await tester.enterText(
        find.byKey(const Key('book-edit-note-input')),
        '年度最爱',
      );
      await tester.tap(find.byKey(const Key('book-edit-save')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await pumpReaderAndSettle(tester);
      expect(find.text('青莲剑歌·典藏版'), findsOneWidget);

      // 4. In-shelf search matches newly saved note.
      await tester.tap(find.byKey(const Key('shelf-in-search-toggle')));
      await pumpReaderAndSettle(tester);
      await tester.enterText(
        find.byKey(const Key('shelf-search-input')),
        '年度最爱',
      );
      await pumpReaderAndSettle(tester);
      expect(find.text('青莲剑歌·典藏版'), findsOneWidget);
      expect(find.text('星辰变'), findsNothing);
      await pumpReaderWidget(tester, const SizedBox.shrink());
    },
  );

  testWidgets(
    'showShelfBookEditSheet renders and saves cleanly in archive style',
    (tester) async {
      late ShelfRecord rec;
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_book('9', '旧书名', author: '旧作者'));
        rec = ShelfStore.instance.recordOfKey(ShelfStore.keyFor('book', '9'))!;
      });

      await pumpReaderWidget(
        tester,
        _host(
          Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => showShelfBookEditSheet(context, record: rec),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
          style: AppThemeStyle.archive,
        ),
      );
      await tester.tap(find.text('open'));
      await pumpReaderAndSettle(tester);
      await tester.enterText(
        find.byKey(const Key('book-edit-title-input')),
        '新书名',
      );
      await tester.enterText(
        find.byKey(const Key('book-edit-author-input')),
        '新作者',
      );
      await tester.tap(find.byKey(const Key('book-edit-save')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await pumpReaderAndSettle(tester);

      final saved = ShelfStore.instance.recordOfKey(
        ShelfStore.keyFor('book', '9'),
      )!;
      expect(saved.item.title, '新书名');
      expect(saved.item.author, '新作者');
      expect(saved.editedFields, containsAll(['title', 'author']));
      await pumpReaderWidget(tester, const SizedBox.shrink());
    },
  );
}

class _FakeRow implements ShelfProjectable {
  _FakeRow(
    this.contentKey, {
    this.title = '',
    this.author = '',
    this.readTime,
    this.addedAt = 0,
    this.pinnedAt,
    this.note = '',
    this.intro = '',
    this.categories = const <String>[],
  }) : contentId = contentKey.split(':').last;

  @override
  final String contentKey;
  @override
  final String contentId;
  @override
  String get kind => 'book';
  @override
  String get source => 'fanqie';
  @override
  final String title;
  @override
  final String author;
  @override
  final int? readTime;
  @override
  final int addedAt;
  @override
  bool get finished => false;
  @override
  final int? pinnedAt;
  @override
  final String note;
  @override
  final String intro;
  @override
  final List<String> categories;
}
