import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/shelf_view_state.dart';
import 'package:fqapp/pages/detail_page.dart';
import 'package:fqapp/pages/home_page.dart';
import 'package:fqapp/pages/home_provider.dart';
import 'package:fqapp/pages/library_page.dart';
import 'package:fqapp/pages/library_cached_view.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/pages/shuqi_detail_page.dart';
import 'package:fqapp/services/book_open_preferences.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/connectivity_status.dart';
import 'package:fqapp/services/drama_feature_preferences.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:fqapp/services/secure_key_provider.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/shelf_view_store.dart';
import 'package:fqapp/services/shell_visibility.dart';
import 'package:fqapp/widgets/home/home_reading_row.dart';
import 'package:fqapp/widgets/lazy_indexed_stack.dart';
import 'package:fqapp/widgets/shelf/book_collection_tiles.dart';
import 'package:fqapp/widgets/wenku/wenku_reveal.dart';

import 'support/fakes.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const secureStorage = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );
  late Directory directory;

  setUp(() async {
    // These fixtures use plaintext boxes; an absent native store must not
    // depend on the key provider's wall-clock retry cooldown.
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      secureStorage,
      (_) => throw PlatformException(code: 'unavailable'),
    );
    SecureKeyProvider.instance.resetForTest();
    final underlineHiveReady = ReaderUnderlineStore.hiveReady;
    addTearDown(() {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        secureStorage,
        null,
      );
      SecureKeyProvider.instance.resetForTest();
      ReaderUnderlineStore.hiveReady = underlineHiveReady;
    });
    // Interaction tests use the plain list so every row is mounted without
    // scrolling past the 3D carousel; the default shelfList mode is asserted
    // explicitly in the four-mode test.
    setSingleChapterPrefs({'shelfLayout': 'list'});
    BookOpenPreferences.instance.resetForTest();
    ShelfViewStore.instance.resetForTest();
    directory = await Directory.systemTemp.createTemp('fqapp-shelf-test-');
    Hive.init(directory.path);
    await LibraryStore.instance.init();
    await ShelfStore.instance.init();
    // Shelf/navigation fixtures do not initialize annotation storage. Keep
    // its lazy I/O and singleton queue out of the widget fake-async zone.
    ReaderUnderlineStore.hiveReady = false;
  });

  tearDown(() async {
    // A page that is still mounted keeps listeners on the boxes, which can stop
    // Hive.close() from ever settling. The widget tests unmount first (they
    // register their own addTearDown); this bound is the backstop so a run can
    // never end up hanging forever.
    await Hive.close().timeout(
      const Duration(seconds: 10),
      onTimeout: () => const <void>[],
    );
    try {
      await directory.delete(recursive: true);
    } catch (_) {
      // Temp dirs live under the system temp folder; a failed cleanup is noise.
    }
  });

  group('ShelfStore', () {
    test('加入的条目按加入时间倒序返回并保留卡片字段', () async {
      final store = ShelfStore.instance;
      await store.add(_item('first', title: '第一本'));
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await store.add(_item('second', title: '第二本'));

      final records = store.records();
      expect(records.map((record) => record.item.id), ['second', 'first']);
      expect(records.first.item.title, '第二本');
      expect(records.first.item.kind, 'book');
      expect(records.first.addedAt.isAfter(records.last.addedAt), isTrue);
      expect(store.contains('book', 'first'), isTrue);
      expect(store.containsItem(_item('missing')), isFalse);
    });

    test('toggle 在加入与移出之间切换，removeKeys 只删指定条目', () async {
      final store = ShelfStore.instance;
      expect(await store.toggle(_item('a')), isTrue);
      expect(store.containsItem(_item('a')), isTrue);
      expect(await store.toggle(_item('a')), isFalse);
      expect(store.records(), isEmpty);

      await store.add(_item('a'));
      await store.add(_item('b'));
      await store.removeKeys([ShelfStore.keyOf(_item('a'))]);
      expect(store.records().map((record) => record.item.id), ['b']);
      await store.clear();
      expect(store.records(), isEmpty);
    });

    test('短剧用剧集 ID 作为书架 key，同一部剧只存一条', () async {
      final store = ShelfStore.instance;
      await store.add(_item('episode-1', kind: 'video', seriesId: 'series-9'));
      await store.add(_item('episode-2', kind: 'video', seriesId: 'series-9'));
      expect(store.records(), hasLength(1));
      expect(
        ShelfStore.keyOf(_item('x', kind: 'video', seriesId: 'series-9')),
        ShelfStore.keyFor('video', 'series-9'),
      );
    });

    test('损坏的记录不会带崩书架', () async {
      final box = Hive.box<dynamic>(ShelfStore.boxName);
      await box.put('broken', 'not a record');
      await box.put('half', {'title': '只有标题'});
      final records = ShelfStore.instance.records();
      expect(records, hasLength(1));
      expect(records.single.item.title, '只有标题');
    });
  });

  group('LibraryPage', () {
    testWidgets('关闭短剧后隐藏书架和历史入口，重新打开时原记录还在', (tester) async {
      final enabled = DramaFeaturePreferences.instance.enabled;
      addTearDown(() => enabled.value = true);
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('novel', title: '架上小说'));
        await ShelfStore.instance.add(
          _item('series', title: '架上短剧', kind: 'video'),
        );
        await ShelfStore.instance.add(
          _item('animated', title: '架上漫剧', kind: 'manju'),
        );
        await LibraryStore.instance.addHistory({
          'id': 'series',
          'kind': 'video',
          'title': '观看记录',
          'time': DateTime.now().millisecondsSinceEpoch,
        });
      });

      await pumpReaderWidget(tester, _app());
      await pumpReaderAndSettle(tester);
      expect(find.text('架上短剧'), findsWidgets);
      expect(find.text('架上漫剧'), findsWidgets);
      await tester.tap(find.text('收藏'));
      await pumpReaderAndSettle(tester);
      expect(find.text('架上短剧'), findsWidgets);

      enabled.value = false;
      await pumpReaderAndSettle(tester);
      expect(find.text('收藏'), findsNothing);
      expect(find.byKey(const Key('library-shelf-kind-video')), findsNothing);
      expect(find.byKey(const Key('library-shelf-kind-manju')), findsNothing);
      expect(find.text('架上小说'), findsWidgets);
      expect(find.text('架上短剧'), findsNothing);
      expect(find.text('架上漫剧'), findsNothing);
      await tester.tap(find.text('浏览历史'));
      await pumpReaderAndSettle(tester);
      expect(find.text('观看记录'), findsNothing);
      expect(ShelfStore.instance.records(), hasLength(3));
      expect(LibraryStore.instance.historySnapshot(), hasLength(1));

      enabled.value = true;
      await pumpReaderAndSettle(tester);
      expect(find.text('观看记录'), findsWidgets);
      expect(find.text('收藏'), findsOneWidget);
    });

    testWidgets('书架 tab 读本地收藏，浏览历史 tab 读阅读历史', (tester) async {
      // 真实的 Hive 文件 I/O 只能在真实异步区里完成：testWidgets 的测试体跑在
      // fake async 区，直接 await store 会永久挂住整份测试。
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('shelf-book', title: '书架里的书'));
        await LibraryStore.instance.addHistory({
          'id': 'history-book',
          'kind': 'book',
          'title': '历史里的书',
          'episode': 3,
          'progress': 0.5,
          'time': DateTime.now().millisecondsSinceEpoch,
        });
      });

      await pumpReaderWidget(tester, _app());
      await pumpReaderAndSettle(tester);
      expect(find.text('书架里的书'), findsWidgets);
      expect(find.text('历史里的书'), findsNothing);
      // 书架 tab 有档案页头与今日已读胶囊。
      expect(find.text('今日已读0分钟'), findsOneWidget);

      await tester.tap(find.text('浏览历史'));
      await pumpReaderAndSettle(tester);
      expect(find.text('历史里的书'), findsWidgets);
      expect(find.text('书架里的书'), findsNothing);
      expect(find.text('第4章 · 50%'), findsWidgets);
    });

    testWidgets('有总章数时显示「第 N/M 章」，读完整本显示「共 M 章·已读完」（issue #110）', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('mid-book', title: '读了一半'));
        await ShelfStore.instance.add(_item('done-book', title: '读完了'));
        await LibraryStore.instance.addHistory({
          'id': 'mid-book',
          'kind': 'book',
          'title': '读了一半',
          'episode': 99,
          'chapterCount': 380,
          'progress': 0.26,
          'time': DateTime.now().millisecondsSinceEpoch,
        });
        await LibraryStore.instance.addHistory({
          'id': 'done-book',
          'kind': 'book',
          'title': '读完了',
          'episode': 379,
          'chapterCount': 380,
          'progress': 1.0,
          'time': DateTime.now().millisecondsSinceEpoch,
        });
      });

      await pumpReaderWidget(tester, _app());
      await pumpReaderAndSettle(tester);

      // 总章数多、剩余章数少时，纯百分比会显示 26%/100% 无法区分；
      // 章序号能直接看出还剩多少。
      expect(find.text('第100章 · 共380章'), findsWidgets);
      expect(find.text('共380章·已读完'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('五频道单位与动词区分，短剧/漫剧不把单集进度当整剧进度，漫剧旧 video 收藏能匹配 manju 历史', (
      tester,
    ) async {
      await tester.runAsync(() async {
        // 1) 漫剧：第 93/93 集看到 97%（>=95%）→ 已看完（不显示第93章 · 97%）。
        await ShelfStore.instance.add(
          MediaItem(
            id: 'manju-done',
            seriesId: 'manju-done',
            title: '女帝闺女漫剧',
            cover: '',
            author: '',
            badge: '漫剧',
            ep: '全93集',
            kind: 'manju',
          ),
        );
        await LibraryStore.instance.addHistory({
          'id': 'manju-done',
          'seriesId': 'manju-done',
          'kind': 'manju',
          'title': '女帝闺女漫剧',
          'episode': 92,
          'progress': 0.97,
          'time': DateTime.now().millisecondsSinceEpoch,
        });

        // 2) 漫剧：旧移动端收藏误存为 kind='video'，播放历史是 kind='manju'，
        //    第 134/134 集看到 10% → 未看完，显示「第134集 · 共134集」，绝不显示 10%。
        await ShelfStore.instance.add(
          MediaItem(
            id: 'manju-mid',
            seriesId: 'manju-mid',
            title: '机械飞升第二季',
            cover: '',
            author: '',
            badge: '短剧',
            ep: '全134集',
            kind: 'video',
          ),
        );
        await LibraryStore.instance.addHistory({
          'id': 'manju-mid',
          'seriesId': 'manju-mid',
          'kind': 'manju',
          'title': '机械飞升第二季',
          'episode': 133,
          'progress': 0.10,
          'time': DateTime.now().millisecondsSinceEpoch - 1000,
        });

        // 3) 听书：最后一章看到 95% → 共20章·已听完。
        await ShelfStore.instance.add(
          MediaItem(
            id: 'audio-done',
            title: '有声书',
            cover: '',
            author: '',
            badge: '',
            ep: '',
            kind: 'audio',
          ),
        );
        await LibraryStore.instance.addHistory({
          'id': 'audio-done',
          'kind': 'audio',
          'title': '有声书',
          'episode': 19,
          'chapterCount': 20,
          'progress': 0.95,
          'time': DateTime.now().millisecondsSinceEpoch - 2000,
        });

        // 4) 漫画：第 10/10 话第 1 页 → 第10话 · 共10话（单位「话」）。
        await ShelfStore.instance.add(
          MediaItem(
            id: 'manga-mid',
            title: '测试漫画',
            cover: '',
            author: '',
            badge: '',
            ep: '',
            kind: 'manga',
          ),
        );
        await LibraryStore.instance.addHistory({
          'id': 'manga-mid',
          'kind': 'manga',
          'title': '测试漫画',
          'episode': 9,
          'chapterCount': 10,
          'progress': 0.90,
          'time': DateTime.now().millisecondsSinceEpoch - 3000,
        });
      });

      await pumpReaderWidget(tester, _app());
      await pumpReaderAndSettle(tester);

      expect(find.text('共93集·已看完'), findsWidgets);
      expect(find.text('第93章 · 97%'), findsNothing);
      expect(find.text('第134集 · 共134集'), findsWidgets);
      expect(find.text('第134章 · 10%'), findsNothing);
      expect(find.text('10%'), findsNothing);
      expect(find.text('共20章·已听完'), findsWidgets);
      expect(find.text('第10话 · 共10话'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('书架按最近阅读排序，没有阅读记录的按加入时间', (tester) async {
      // 列表模式在宽屏会排成多列；收窄到单列后按 dy 比较顺序。
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('old', title: '先加入的'));
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await ShelfStore.instance.add(_item('new', title: '后加入的'));
        // 'old' 有更新的阅读时间，应该排到最前面。
        await LibraryStore.instance.addHistory({
          'id': 'old',
          'kind': 'book',
          'title': '先加入的',
          'episode': 1,
          'progress': 0.2,
          'time': DateTime.now().millisecondsSinceEpoch,
        });
      });

      await pumpReaderWidget(tester, _app());
      await pumpReaderAndSettle(tester);
      final first = tester.getTopLeft(
        find.byKey(const ValueKey('shelf-book-book:old')),
      );
      final second = tester.getTopLeft(
        find.byKey(const ValueKey('shelf-book-book:new')),
      );
      expect(first.dy, lessThan(second.dy));
    });

    testWidgets('四种版式可以切换并把偏好写进 SharedPreferences', (tester) async {
      setSingleChapterPrefs({});
      ShelfViewStore.instance.resetForTest();
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('shelf-book'));
      });
      await pumpReaderWidget(tester, _app());
      await pumpReaderAndSettle(tester);
      // 新装默认「立体书架 + 列表」。
      expect(find.byKey(const Key('shelf-view-shelf')), findsOneWidget);

      await _chooseMode(tester, 'list');
      expect(find.byKey(const Key('shelf-view-list')), findsOneWidget);
      expect(
        (await SharedPreferences.getInstance()).getString('shelfLayout'),
        'list',
      );

      await _chooseMode(tester, 'shelfGrid');
      expect(find.byKey(const Key('shelf-view-shelfGrid')), findsOneWidget);
      expect(
        (await SharedPreferences.getInstance()).getString('shelfLayout'),
        'shelfGrid',
      );

      await _chooseMode(tester, 'grid');
      expect(find.byKey(const Key('shelf-view-grid')), findsOneWidget);
      expect(
        (await SharedPreferences.getInstance()).getString('shelfLayout'),
        'grid',
      );

      await _chooseMode(tester, 'shelf');
      expect(find.byKey(const Key('shelf-view-shelf')), findsOneWidget);
      expect(
        (await SharedPreferences.getInstance()).getString('shelfLayout'),
        'shelf',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('旧的列数偏好迁移成宫格并回写新键', (tester) async {
      setSingleChapterPrefs({'bookshelf_layout': 4});
      ShelfViewStore.instance.resetForTest();
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('shelf-book'));
      });
      await pumpReaderWidget(tester, _app());
      await pumpReaderAndSettle(tester);
      expect(find.byKey(const Key('shelf-view-grid')), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('shelfLayout'), 'grid');
      // 旧键只读，迁移不覆盖它。
      expect(prefs.getInt('bookshelf_layout'), 4);
    });

    testWidgets('无效的旧偏好退回宫格且不写坏偏好', (tester) async {
      setSingleChapterPrefs({'bookshelf_layout': 'compact'});
      ShelfViewStore.instance.resetForTest();
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('shelf-book'));
      });
      await pumpReaderWidget(tester, _app());
      await pumpReaderAndSettle(tester);
      expect(find.byKey(const Key('shelf-view-grid')), findsOneWidget);
      expect(tester.takeException(), isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.get('bookshelf_layout'), 'compact');
      // 非法旧值只影响本次内存，不写任何新键。
      expect(prefs.getString('shelfLayout'), isNull);
    });

    testWidgets('已保存的列表偏好直接生效', (tester) async {
      setSingleChapterPrefs({'shelfLayout': 'list'});
      ShelfViewStore.instance.resetForTest();
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('shelf-book'));
      });
      await pumpReaderWidget(tester, _app());
      await pumpReaderAndSettle(tester);
      expect(find.byKey(const Key('shelf-view-list')), findsOneWidget);
    });

    testWidgets('编辑态可以全选并移出书架', (tester) async {
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('a', title: '甲书'));
        await ShelfStore.instance.add(_item('b', title: '乙书'));
      });
      await pumpReaderWidget(tester, _app());
      await pumpReaderAndSettle(tester);

      // 无编辑按钮：长按条目进编辑态（长按会选中该项）。
      await tester.longPress(find.byKey(const ValueKey('shelf-book-book:a')));
      await pumpReaderAndSettle(tester);
      expect(find.text('已选择 1 本'), findsOneWidget);
      // 取消选中后底栏不可点。
      await tester.tap(find.byKey(const ValueKey('shelf-book-book:a')));
      await pumpReaderAndSettle(tester);
      expect(find.text('已选择 0 本'), findsOneWidget);

      await tester.tap(find.byKey(const Key('shelf-select-all')));
      await pumpReaderAndSettle(tester);
      expect(find.text('已选择 2 本'), findsOneWidget);

      // 页面发起的 Hive 写必须在真实异步区里起步：真实文件 I/O 只在真实事件
      // 循环上推进，而 testWidgets 的测试体在 fake async 区里，写完成后的延续
      // 不会续跑 —— 那会把 store 的串行写队列卡住，并把后面的用例一起拖死。
      //
      // 「移出书架」不再弹确认对话框（可逆操作勿扰：直接执行 + SnackBar
      // 撤销），所以这里没有确认步骤。
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('shelf-remove-action')));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await _settlePageWrite(
        tester,
        () => ShelfStore.instance.records().isEmpty,
      );

      expect(ShelfStore.instance.records(), isEmpty);
      expect(find.text('书架暂无书籍'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('移出书架免确认，撤销按原加入时间恢复', (tester) async {
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('a', title: '甲书'));
      });
      await pumpReaderWidget(tester, _app());
      await pumpReaderAndSettle(tester);

      // 长按进编辑态时会选中该项，故此处不再点「全选」（那会把它取消掉）。
      await tester.longPress(find.byKey(const ValueKey('shelf-book-book:a')));
      await pumpReaderAndSettle(tester);
      expect(find.text('已选择 1 本'), findsOneWidget);

      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('shelf-remove-action')));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      // SnackBar 入场只用短 pump 推进：pumpAndSettle 会快进 4s 计时把撤销条冲掉。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(ShelfStore.instance.records(), isEmpty);
      final undo = find.byKey(const Key('shelf-undo-button'));
      expect(undo, findsOneWidget);

      await tester.runAsync(() async {
        await tester.tap(undo);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      for (var i = 0; i < 50 && ShelfStore.instance.records().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(ShelfStore.instance.records().map((record) => record.item.id), [
        'a',
      ]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('移出书架的撤销条到时自动消失（issue #211）', (tester) async {
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('a', title: '甲书'));
      });
      await pumpReaderWidget(tester, _app());
      await pumpReaderAndSettle(tester);

      await tester.longPress(find.byKey(const ValueKey('shelf-book-book:a')));
      await pumpReaderAndSettle(tester);
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('shelf-remove-action')));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('shelf-undo-button')), findsOneWidget);

      await tester.pump(const Duration(seconds: 4));
      await pumpReaderAndSettle(tester);
      expect(find.byKey(const Key('shelf-undo-button')), findsNothing);
      expect(find.textContaining('已移出'), findsNothing);
      expect(ShelfStore.instance.records(), isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('书架 tab 收全部条目并用类型筛选区分，收藏 tab 只放短剧/漫剧', (tester) async {
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('plain-book', title: '架上小说'));
        await ShelfStore.instance.add(
          _item('v1', title: '追的短剧', kind: 'video'),
        );
        await ShelfStore.instance.add(
          _item('m1', title: '追的漫剧', kind: 'manju'),
        );
      });
      await pumpReaderWidget(tester, _app());
      await pumpReaderAndSettle(tester);

      // 书架 tab 默认「全部」：小说、短剧、漫剧都在同一页。
      expect(find.text('架上小说'), findsWidgets);
      expect(find.text('追的短剧'), findsWidgets);
      expect(find.text('追的漫剧'), findsWidgets);

      // 次级筛选按媒介切分。
      await tester.tap(find.byKey(const Key('library-shelf-kind-book')));
      await pumpReaderAndSettle(tester);
      expect(find.text('架上小说'), findsWidgets);
      expect(find.text('追的短剧'), findsNothing);
      expect(find.text('追的漫剧'), findsNothing);

      await tester.tap(find.byKey(const Key('library-shelf-kind-video')));
      await pumpReaderAndSettle(tester);
      expect(find.text('追的短剧'), findsWidgets);
      expect(find.text('架上小说'), findsNothing);

      await tester.tap(find.byKey(const Key('library-shelf-kind-all')));
      await pumpReaderAndSettle(tester);
      expect(find.text('架上小说'), findsWidgets);
      expect(find.text('追的短剧'), findsWidgets);

      await tester.tap(find.text('收藏'));
      await pumpReaderAndSettle(tester);
      expect(find.text('追的短剧'), findsWidgets);
      expect(find.text('追的漫剧'), findsWidgets);
      expect(find.text('架上小说'), findsNothing);

      // 类型筛选：短剧只剩 video，漫剧只剩 manju，全部恢复两条都在。
      await tester.tap(
        find.byKey(const Key('library-collection-filter-video')),
      );
      await pumpReaderAndSettle(tester);
      expect(find.text('追的短剧'), findsWidgets);
      expect(find.text('追的漫剧'), findsNothing);
      await tester.tap(
        find.byKey(const Key('library-collection-filter-manju')),
      );
      await pumpReaderAndSettle(tester);
      expect(find.text('追的短剧'), findsNothing);
      expect(find.text('追的漫剧'), findsWidgets);
      await tester.tap(find.byKey(const Key('library-collection-filter-all')));
      await pumpReaderAndSettle(tester);
      expect(find.text('追的短剧'), findsWidgets);
      expect(find.text('追的漫剧'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('收藏 tab 编辑态移出：免确认直接执行，书籍不受影响', (tester) async {
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('plain-book', title: '架上小说'));
        await ShelfStore.instance.add(
          _item('v1', title: '追的短剧', kind: 'video'),
        );
      });
      await pumpReaderWidget(tester, _app());
      await pumpReaderAndSettle(tester);
      await tester.tap(find.text('收藏'));
      await pumpReaderAndSettle(tester);

      await tester.longPress(find.byKey(const ValueKey('shelf-book-video:v1')));
      await pumpReaderAndSettle(tester);
      expect(find.text('已选择 1 部'), findsOneWidget);

      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('shelf-remove-action')));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // 短剧已移出，书还在架上。
      expect(ShelfStore.instance.records().map((record) => record.item.id), [
        'plain-book',
      ]);
      expect(find.text('暂无收藏内容'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('收藏为空：空态文案随筛选变化，「找短剧」触发回调', (tester) async {
      var findDramaCalls = 0;
      await tester.runAsync(() async {
        await ShelfStore.instance.add(
          _item('v1', title: '追的短剧', kind: 'video'),
        );
      });
      await pumpReaderWidget(tester, _app(onFindDrama: () => findDramaCalls++));
      await pumpReaderAndSettle(tester);
      await tester.tap(find.text('收藏'));
      await pumpReaderAndSettle(tester);

      // 有短剧、无漫剧：切到漫剧筛选是「暂无漫剧」+ 找短剧入口。
      await tester.tap(
        find.byKey(const Key('library-collection-filter-manju')),
      );
      await pumpReaderAndSettle(tester);
      expect(find.text('暂无漫剧'), findsOneWidget);
      await tester.tap(find.byKey(const Key('collection-find-drama-button')));
      await pumpReaderAndSettle(tester);
      expect(findDramaCalls, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('工具条提供分类/筛选/视图入口，排序在筛选弹层', (tester) async {
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('shelf-book'));
      });
      await pumpReaderWidget(tester, _app());
      await pumpReaderAndSettle(tester);

      // 三个入口都在；旧的排序/筛选/编辑按钮已移除。
      expect(find.byKey(const Key('shelf-category')), findsOneWidget);
      expect(find.byKey(const Key('shelf-filter')), findsOneWidget);
      expect(find.byKey(const Key('shelf-view')), findsOneWidget);
      for (final key in const [
        'shelf-sort-button',
        'shelf-filter-button',
        'shelf-edit-button',
        'history-edit-button',
      ]) {
        expect(find.byKey(Key(key)), findsNothing, reason: '$key 应已移除');
      }

      // 排序在筛选弹层里。
      await tester.tap(find.byKey(const Key('shelf-filter')));
      await pumpReaderAndSettle(tester);
      expect(
        find.byKey(const Key('shelf-filter-sort-recentAdded')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('shelf-filter-sort-title')), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await pumpReaderAndSettle(tester);

      // 「更多」菜单不再承载版式项。
      await tester.tap(find.byKey(const Key('library-more-button')));
      await pumpReaderAndSettle(tester);
      expect(find.byKey(const Key('library-menu-switchList')), findsNothing);
      expect(find.byKey(const Key('library-menu-importBook')), findsOneWidget);
      expect(find.byKey(const Key('library-menu-cachedBooks')), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await pumpReaderAndSettle(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('窄屏（360dp）下页头与工具条不溢出', (tester) async {
      tester.view.physicalSize = const Size(1080, 2280);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      // 设计 §6.1/§7.1：360dp 且 1.4x 字号下 masthead + 三动作页头不溢出。
      tester.platformDispatcher.textScaleFactorTestValue = 1.4;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('shelf-book'));
      });
      await pumpReaderWidget(tester, _app());
      await pumpReaderAndSettle(tester);

      expect(find.byKey(const Key('library-search-button')), findsOneWidget);
      expect(find.byKey(const Key('library-import-button')), findsOneWidget);
      expect(find.byKey(const Key('library-more-button')), findsOneWidget);
      expect(find.byKey(const Key('shelf-category')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('首屏条目使用 LoadedContentSequence / LoadedContentItem 入场', (
      tester,
    ) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('a', title: '甲书'));
        await ShelfStore.instance.add(_item('b', title: '乙书'));
      });
      await pumpReaderWidget(tester, _app(cache: MemoryChapterCache()));
      await pumpReaderAndSettle(tester);

      expect(find.byType(LoadedContentSequence), findsOneWidget);
      expect(find.byType(LoadedContentItem), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('视图弹层切换版式并持久化', (tester) async {
      setSingleChapterPrefs({});
      ShelfViewStore.instance.resetForTest();
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('shelf-book'));
      });
      await pumpReaderWidget(tester, _app());
      await pumpReaderAndSettle(tester);
      expect(find.byKey(const Key('shelf-view-shelf')), findsOneWidget);

      await _chooseMode(tester, 'list');
      expect(find.byKey(const Key('shelf-view-list')), findsOneWidget);
      expect(
        (await SharedPreferences.getInstance()).getString('shelfLayout'),
        'list',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('编辑态点按条目多选，完成后回到浏览态', (tester) async {
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('a', title: '甲书'));
      });
      await pumpReaderWidget(tester, _app());
      await pumpReaderAndSettle(tester);

      // 编辑态之外点按会打开详情页，这里只验证编辑态的多选。
      await tester.longPress(find.byKey(const ValueKey('shelf-book-book:a')));
      await pumpReaderAndSettle(tester);
      expect(find.text('已选择 1 本'), findsOneWidget);
      await tester.tap(find.byKey(const Key('shelf-edit-done')));
      await pumpReaderAndSettle(tester);
      expect(find.text('已选择 1 本'), findsNothing);
      // 回到浏览态：编辑入口只剩长按，页头不再有编辑按钮。
      expect(find.byKey(const Key('shelf-edit-button')), findsNothing);
    });

    testWidgets('编辑态侧滑/返回先退出编辑态，不把整页 pop 掉', (tester) async {
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('a', title: '甲书'));
      });
      await pumpReaderWidget(tester, _app());
      await pumpReaderAndSettle(tester);

      await tester.longPress(find.byKey(const ValueKey('shelf-book-book:a')));
      await pumpReaderAndSettle(tester);
      expect(find.text('已选择 1 本'), findsOneWidget);

      // 系统返回（手势/返回键）走 handlePopRoute：编辑态必须拦下它。
      // 书架页不是独立路由而是 RootShell 的 child，不拦就会冒泡到根路由
      // 退掉整个应用 —— 这正是本用例钉住的行为。
      final handled = await TestWidgetsFlutterBinding.instance.handlePopRoute();
      await pumpReaderAndSettle(tester);
      expect(handled, isTrue, reason: '编辑态应拦下系统返回');
      expect(find.text('已选择 1 本'), findsNothing, reason: '返回应退出编辑态');
      expect(find.byKey(const Key('library-more-button')), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 回到浏览态后，返回不再被拦（交回给宿主/系统）。
      expect(
        await TestWidgetsFlutterBinding.instance.handlePopRoute(),
        isFalse,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('切走时条目被移出书架，回来时选中计数随数据回真', (tester) async {
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('keep', title: '留下的'));
        await ShelfStore.instance.add(_item('gone', title: '被移出的'));
      });

      // RootShell 保活书架页（移动端 Stack+Offstage / 桌面 LazyIndexedStack）：
      // 切到别的 tab 只是把页面藏起来（壳层可见性通知 → 页面的 _visible 变
      // false），编辑态留在 State 里。
      final index = ValueNotifier<int>(0);
      addTearDown(index.dispose);
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: ValueListenableBuilder<int>(
            valueListenable: index,
            builder: (context, value, child) => LazyIndexedStack(
              index: value,
              children: [
                // 宿主下标 0：页面据此判断壳层是否停在自己身上。
                const LibraryPage(shellIndex: 0),
                const SizedBox.expand(child: Text('其他 tab')),
              ],
            ),
          ),
        ),
      );
      await pumpReaderAndSettle(tester);

      // 编辑入口按钮已删除：长按任一条目进入编辑态（并选中该项）。
      await tester.longPress(
        find.byKey(const ValueKey('shelf-book-book:keep')),
      );
      await tester.tap(find.byKey(const Key('shelf-select-all')));
      await pumpReaderAndSettle(tester);
      expect(find.text('已选择 2 本'), findsOneWidget);

      // 切走之后，另一条路径（详情页的收藏开关等）把其中一本移出书架。
      index.value = 1;
      await pumpReaderAndSettle(tester);
      await tester.runAsync(() async {
        await ShelfStore.instance.removeKeys([ShelfStore.keyOf(_item('gone'))]);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });

      // 回到书架页：快照重载后，选中集合里那条已经不存在的记录不该继续占着
      // 「已选择 N 本」。
      index.value = 0;
      await pumpReaderAndSettle(tester);
      expect(find.text('已选择 1 本'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await pumpReaderWidget(tester, const SizedBox.shrink());
    });

    testWidgets('空书架显示官方文案，去书城找书回调首页', (tester) async {
      var browsed = false;
      await pumpReaderWidget(tester, _app(onBrowse: () => browsed = true));
      await pumpReaderAndSettle(tester);
      expect(find.text('书架暂无书籍'), findsOneWidget);
      await tester.tap(find.byKey(const Key('shelf-browse-button')));
      expect(browsed, isTrue);
    });

    testWidgets('空的浏览历史用官方空态文案', (tester) async {
      await pumpReaderWidget(tester, _app());
      await pumpReaderAndSettle(tester);
      await tester.tap(find.text('浏览历史'));
      await pumpReaderAndSettle(tester);
      expect(find.text('未找到相关内容'), findsOneWidget);
    });

    testWidgets('浏览历史编辑态的删除会移除选中记录', (tester) async {
      await tester.runAsync(() async {
        await LibraryStore.instance.addHistory({
          'id': 'history-book',
          'kind': 'book',
          'title': '历史里的书',
          'time': DateTime.now().millisecondsSinceEpoch,
        });
      });
      await pumpReaderWidget(tester, _app());
      await pumpReaderAndSettle(tester);
      await tester.tap(find.text('浏览历史'));
      await pumpReaderAndSettle(tester);

      // 编辑入口按钮已按用户要求删除：改为长按条目进入编辑态（并选中该项）。
      await tester.longPress(
        find.byKey(const ValueKey('shelf-book-book:history-book')),
      );
      await pumpReaderAndSettle(tester);
      expect(find.text('已选择 1 本'), findsOneWidget);
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('history-delete-action')));
      });
      await pumpReaderAndSettle(tester);
      expect(find.textContaining('无法撤销'), findsOneWidget);
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('history-delete-confirm')));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await pumpReaderAndSettle(tester);
      await _settlePageWrite(
        tester,
        () => LibraryStore.instance.historySnapshot().isEmpty,
      );
      expect(LibraryStore.instance.historySnapshot(), isEmpty);
      expect(find.text('未找到相关内容'), findsOneWidget);
    });

    testWidgets('页头显示今日已读分钟数', (tester) async {
      await tester.runAsync(() async {
        await LibraryStore.instance.accumulateReadTime('book-1', 'book', 600);
      });
      await pumpReaderWidget(tester, _app());
      await pumpReaderAndSettle(tester);
      expect(find.text('今日已读10分钟'), findsOneWidget);
    });

    testWidgets('更多菜单保留清空历史与离线缓存', (tester) async {
      await tester.runAsync(() async {
        await LibraryStore.instance.addHistory({
          'id': 'history-book',
          'kind': 'book',
          'title': '历史里的书',
          'time': DateTime.now().millisecondsSinceEpoch,
        });
      });
      await pumpReaderWidget(tester, _app());
      await pumpReaderAndSettle(tester);
      await tester.tap(find.byKey(const Key('library-more-button')));
      await pumpReaderAndSettle(tester);
      expect(find.byKey(const Key('library-menu-importBook')), findsOneWidget);
      expect(find.byKey(const Key('library-menu-cachedBooks')), findsOneWidget);
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('library-menu-clearHistory')));
      });
      // 先等菜单路由 dispose / showGlassMenu continuation，再断言下一弹层。
      await pumpReaderAndSettle(tester);
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('clear-history-confirm')));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await pumpReaderAndSettle(tester);
      await _settlePageWrite(
        tester,
        () => LibraryStore.instance.historySnapshot().isEmpty,
      );
      expect(LibraryStore.instance.historySnapshot(), isEmpty);
      // 搜索入口仍然指向搜索页。
      expect(find.byKey(const Key('library-search-button')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('离线缓存扫描状态', () {
    testWidgets('5000 本书架按需构建，干净返回复用投影/滚动/封面且真实变化失效', (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() async {
        await tester.binding.setSurfaceSize(null);
        await tester.pumpWidget(const SizedBox.shrink());
      });

      setSingleChapterPrefs({'shelfLayout': 'grid'});
      ShelfViewStore.instance.resetForTest();
      final cover = File('${directory.path}/shelf-cover.png')
        ..writeAsBytesSync(base64Decode(_testCoverPng));
      const totalBooks = 5000;
      await tester.runAsync(() async {
        await Hive.box<dynamic>(ShelfStore.boxName).putAll({
          for (var index = 0; index < totalBooks; index++)
            ShelfStore.keyFor(
              'book',
              'book-${index.toString().padLeft(5, '0')}',
              source: 'shuqi',
            ): {
              'id': 'book-${index.toString().padLeft(5, '0')}',
              'kind': 'book',
              'title': '书名 ${index.toString().padLeft(5, '0')}',
              'cover': cover.path,
              'author': '测试作者',
              'badge': '',
              'ep': '120',
              'source': 'shuqi',
              'seriesId': null,
              'episodeId': null,
              'addedAt': index + 1,
            },
        });
      });

      final visibleProjectionBuilds = ValueNotifier<int>(0);
      final shellIndex = ValueNotifier<int>(0);
      addTearDown(visibleProjectionBuilds.dispose);
      addTearDown(shellIndex.dispose);
      final cache = _ScanCache(() async => const []);
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: ValueListenableBuilder<int>(
            valueListenable: shellIndex,
            builder: (context, index, child) => LazyIndexedStack(
              index: index,
              children: [
                LibraryPage(
                  shellIndex: 0,
                  cacheStore: cache,
                  updateCheckInterval: const Duration(days: 1),
                  debugVisibleProjectionBuildCount: visibleProjectionBuilds,
                ),
                const SizedBox.expand(child: Text('其他 tab')),
              ],
            ),
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(ShelfStore.instance.records(), hasLength(totalBooks));
      expect(find.byType(ShelfBookGridTile).evaluate().length, lessThan(50));
      expect(visibleProjectionBuilds.value, lessThan(4));

      final shelfScroll = find.descendant(
        of: find.byKey(const PageStorageKey<String>('shelf-0')),
        matching: find.byType(Scrollable),
      );
      final scrollable = tester.state<ScrollableState>(shelfScroll);
      scrollable.position.jumpTo(700);
      await tester.pump();
      final offsetBeforeHide = scrollable.position.pixels;
      final coverTile = find.byType(ShelfBookGridTile).first;
      final coverImage = find.descendant(
        of: coverTile,
        matching: find.byType(Image),
      );
      final loadedCoverElement = tester.element(coverImage);

      final buildsBeforeHide = visibleProjectionBuilds.value;
      shellIndex.value = 1;
      await pumpReaderAndSettle(tester);
      await tester.runAsync(() async {
        // The today-read pill does not change the 5000-book shelf projection.
        await LibraryStore.instance.accumulateReadTime(
          'history-only',
          'book',
          60,
        );
      });
      await tester.pump();
      shellIndex.value = 0;
      await pumpReaderAndSettle(tester);

      expect(visibleProjectionBuilds.value, buildsBeforeHide);
      final restoredScrollable = tester.state<ScrollableState>(shelfScroll);
      expect(restoredScrollable.position.pixels, offsetBeforeHide);
      final restoredCoverImage = find.descendant(
        of: find.byType(ShelfBookGridTile).first,
        matching: find.byType(Image),
      );
      expect(tester.element(restoredCoverImage), same(loadedCoverElement));

      final buildsBeforeSort = visibleProjectionBuilds.value;
      await tester.runAsync(
        () => ShelfViewStore.instance.setSort(ShelfSort.title),
      );
      await pumpReaderAndSettle(tester);
      expect(visibleProjectionBuilds.value, buildsBeforeSort + 1);

      final buildsBeforeShelfWrite = visibleProjectionBuilds.value;
      await tester.runAsync(
        () => ShelfStore.instance.add(_item('new-real-shelf-item')),
      );
      await pumpReaderAndSettle(tester);
      expect(visibleProjectionBuilds.value, buildsBeforeShelfWrite + 1);

      final buildsBeforeBulkHistory = visibleProjectionBuilds.value;
      await tester.runAsync(
        () => LibraryStore.instance.mergeFanqie([
          for (var index = 0; index < totalBooks; index++)
            {
              'id': 'history-$index',
              'kind': 'book',
              'title': '批量阅读记录 $index',
              'cover': '',
              'author': '',
              'time': index + 1,
              'fanqieImported': true,
            },
        ]),
      );
      await pumpReaderAndSettle(tester);
      expect(LibraryStore.instance.historySnapshot(), hasLength(totalBooks));
      expect(visibleProjectionBuilds.value, buildsBeforeBulkHistory + 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('#527 首次挂载共用进行中的扫描且只构建一次历史快照', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      final pending = Completer<List<CachedBookSummary>>();
      var scans = 0;
      final cache = _ScanCache(() {
        scans++;
        return pending.future;
      });
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('a', title: '甲书'));
        await LibraryStore.instance.addHistory({
          'id': 'a',
          'kind': 'book',
          'title': '甲书历史',
          'time': 1,
        });
      });
      LibraryStore.instance.historySnapshotBuilds = 0;
      await pumpReaderWidget(tester, _app(cache: cache));
      await pumpReaderAndSettle(tester);
      final pendingScans = scans;
      final pendingSnapshots = LibraryStore.instance.historySnapshotBuilds;
      pending.complete(const []);
      await pumpReaderAndSettle(tester);
      final snapshots = LibraryStore.instance.historySnapshotBuilds;
      // ignore: avoid_print
      print(
        '#527 first mount: scans=$pendingScans, '
        'snapshots before/after scan=$pendingSnapshots/$snapshots',
      );
      expect(pendingScans, 1);
      expect(snapshots, 1);

      await tester.runAsync(
        () => LibraryStore.instance.addHistory({
          'id': 'a',
          'kind': 'book',
          'title': '更新的历史',
          'time': 2,
        }),
      );
      await pumpReaderAndSettle(tester);
      expect(LibraryStore.instance.historySnapshotBuilds, snapshots + 1);
      await tester.tap(find.text('浏览历史'));
      await pumpReaderAndSettle(tester);
      expect(
        tester
            .widget<ShelfNovelRow>(
              find.byKey(const ValueKey('shelf-book-book:a')),
            )
            .item
            .title,
        '更新的历史',
      );
    });

    testWidgets('#527 隐藏期间不构建历史快照，首次显示读取最新历史', (tester) async {
      final previous = shellVisibleTab.value;
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        shellVisibleTab.value = previous;
      });
      shellVisibleTab.value = 0;
      LibraryStore.instance.historySnapshotBuilds = 0;
      await pumpReaderWidget(tester, _app(cache: _ScanCache(() async => [])));
      await pumpReaderAndSettle(tester);
      final hiddenSnapshots = LibraryStore.instance.historySnapshotBuilds;
      await tester.runAsync(
        () => LibraryStore.instance.addHistory({
          'id': 'hidden',
          'kind': 'book',
          'title': '隐藏时新增的历史',
          'time': 3,
        }),
      );
      await pumpReaderAndSettle(tester);
      shellVisibleTab.value = 2;
      await pumpReaderAndSettle(tester);
      final shownSnapshots = LibraryStore.instance.historySnapshotBuilds;
      // ignore: avoid_print
      print('#527 hidden/shown snapshots=$hiddenSnapshots/$shownSnapshots');
      expect(hiddenSnapshots, 0);
      expect(shownSnapshots, 1);
      await tester.tap(find.text('浏览历史'));
      await pumpReaderAndSettle(tester);
      expect(
        tester
            .widget<ShelfNovelRow>(
              find.byKey(const ValueKey('shelf-book-book:hidden')),
            )
            .item
            .title,
        '隐藏时新增的历史',
      );

      shellVisibleTab.value = 0;
      await tester.runAsync(
        () => LibraryStore.instance.addHistory({
          'id': 'hidden',
          'kind': 'book',
          'title': '再次隐藏后更新',
          'time': 4,
        }),
      );
      await pumpReaderAndSettle(tester);
      expect(LibraryStore.instance.historySnapshotBuilds, shownSnapshots);
      shellVisibleTab.value = 2;
      await pumpReaderAndSettle(tester);
      expect(LibraryStore.instance.historySnapshotBuilds, shownSnapshots + 1);
      expect(
        tester
            .widget<ShelfNovelRow>(
              find.byKey(const ValueKey('shelf-book-book:hidden')),
            )
            .item
            .title,
        '再次隐藏后更新',
      );
    });

    testWidgets('#527 扫描失败后再次显示可以重试，进行中的重试仍只扫一次', (tester) async {
      final previous = shellVisibleTab.value;
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        shellVisibleTab.value = previous;
      });
      shellVisibleTab.value = 2;
      final retry = Completer<List<CachedBookSummary>>();
      var scans = 0;
      final cache = _ScanCache(() {
        scans++;
        return scans == 1
            ? Future.error(StateError('scan failed'))
            : retry.future;
      });
      await pumpReaderWidget(tester, _app(cache: cache));
      await pumpReaderAndSettle(tester);
      expect(scans, 1);
      expect(find.text('离线缓存暂不可用'), findsOneWidget);
      shellVisibleTab.value = 0;
      shellVisibleTab.value = 2;
      await tester.pump();
      expect(scans, 2);
      shellVisibleTab.value = 0;
      shellVisibleTab.value = 2;
      await tester.pump();
      expect(scans, 2);
      retry.complete(const []);
      await pumpReaderAndSettle(tester);
      expect(find.text('离线缓存暂不可用'), findsNothing);
      expect(find.text('正在检查离线缓存…'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('扫描未完成时显示「正在检查离线缓存…」', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      final pending = Completer<List<CachedBookSummary>>();
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('a', title: '甲书'));
      });
      await pumpReaderWidget(
        tester,
        _app(cache: _ScanCache(() => pending.future)),
      );
      await tester.pump();
      expect(find.text('正在检查离线缓存…'), findsOneWidget);

      pending.complete(const []);
      await pumpReaderAndSettle(tester);
      expect(find.text('正在检查离线缓存…'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('扫描失败时显示「离线缓存暂不可用」', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('a', title: '甲书'));
      });
      await pumpReaderWidget(
        tester,
        _app(cache: _ScanCache(() async => throw StateError('cache broken'))),
      );
      for (var attempt = 0; attempt < 10; attempt++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(find.text('离线缓存暂不可用'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('最近阅读缓存直达', () {
    testWidgets('#527 连点五次只开一层阅读器，返回后可以再次打开', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      BookOpenPreferences.instance.resetForTest();
      final cache = _DelayedOpenCache();
      final book = CachedBook(
        id: 'rapid',
        title: '连续点击的书',
        chapters: [Chapter(itemId: '1', title: '第一章', volumeName: '')],
      );
      await cache.saveBook(book);
      await cache.write(
        bookId: 'rapid',
        chapterId: '1',
        title: '第一章',
        text: '连续点击测试正文。',
      );
      await tester.runAsync(
        () => ShelfStore.instance.add(_item('rapid', title: book.title)),
      );
      final observer = _OpenRouteCounter();
      await pumpReaderWidget(
        tester,
        MaterialApp(
          navigatorObservers: [observer],
          home: LibraryPage(
            cacheStore: cache,
            readerStore: MemoryReaderStore(
              entry: {
                'id': 'rapid',
                'kind': 'book',
                'chapterId': '1',
                'episode': 0,
              },
            ),
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      final row = find.byKey(const ValueKey('shelf-book-book:rapid'));
      for (var tap = 0; tap < 5; tap++) {
        await tester.tap(row);
        await tester.pump();
      }
      cache.pending.complete(book);
      await pumpReaderAndSettle(tester);
      final readers = find
          .byType(ReaderPage, skipOffstage: false)
          .evaluate()
          .length;
      // ignore: avoid_print
      print(
        '#527 rapid taps: cache lookups=${cache.lookups}, '
        'route pushes=${observer.pushes}, reader layers=$readers',
      );
      expect(observer.pushes, 1);
      expect(readers, 1);
      expect(cache.lookups, 1);
      Navigator.of(tester.element(find.byType(ReaderPage))).pop();
      await pumpReaderAndSettle(tester);
      expect(find.byType(ReaderPage, skipOffstage: false), findsNothing);
      await tester.tap(row);
      await pumpReaderAndSettle(tester);
      expect(observer.pushes, 2);
      expect(find.byType(ReaderPage, skipOffstage: false), findsOneWidget);
      expect(tester.takeException(), isNull);
      await pumpReaderWidget(tester, const SizedBox.shrink());
    });

    for (final entry in ['首页', '书架']) {
      testWidgets('$entry 缓存续读不经过详情或网络探测，并恢复原章节位置', (tester) async {
        addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
        setSingleChapterPrefs({
          'reader_page_mode': 'scroll',
          'shelfLayout': 'list',
        });
        ShelfViewStore.instance.resetForTest();
        BookOpenPreferences.instance.resetForTest();
        final saved = <String, dynamic>{
          'id': 'recent-book',
          'title': '最近读过的书',
          'kind': 'book',
          'chapterId': '2',
          'episode': 0, // 稳定章节 ID 优先于旧下标。
          'position': 300.0,
          'maxScroll': 900.0,
          'progress': 1 / 9,
          'time': DateTime.now().millisecondsSinceEpoch,
        };
        await tester.runAsync(() async {
          await ShelfStore.instance.add(_item('recent-book', title: '最近读过的书'));
          await LibraryStore.instance.addHistory(saved);
        });
        final cache = MemoryChapterCache();
        await cache.saveBook(
          CachedBook(
            id: 'recent-book',
            title: '缓存书名',
            chapters: [
              Chapter(itemId: '1', title: '第一章', volumeName: ''),
              Chapter(itemId: '2', title: '第二章', volumeName: ''),
            ],
          ),
        );
        for (final id in ['1', '2']) {
          await cache.write(
            bookId: 'recent-book',
            chapterId: id,
            title: '章节$id',
            text: List.filled(80, '这是第$id 章缓存正文，用于验证恢复阅读位置。').join('\n\n'),
          );
        }
        final readerStore = MemoryReaderStore(entry: saved);
        var connectivityChecks = 0;
        await pumpReaderWidget(
          tester,
          entry == '书架'
              ? _app(
                  cache: cache,
                  readerStore: readerStore,
                  connectivity: () async {
                    connectivityChecks++;
                    return (online: true, metered: false);
                  },
                )
              : ProviderScope(
                  overrides: [
                    homeProvider.overrideWith(
                      () => HomeNotifier(
                        homepageLoader:
                            ({
                              int tabType = 2,
                              int offset = 0,
                              String? sessionId,
                            }) async => HomepagePage(
                              items: [_item('recommendation', title: '推荐书')],
                              nextOffset: null,
                              sessionId: null,
                            ),
                        searchLoader: (query, {int page = 1}) async => [],
                      ),
                    ),
                  ],
                  child: MaterialApp(
                    home: HomePage(cacheStore: cache, readerStore: readerStore),
                  ),
                ),
        );
        await pumpReaderAndSettle(tester);
        // 首页把在读的书收进顶部「继续阅读」一行（书名和章节在同一段文案里），
        // 书架仍是带封面的条目；两边各自点进阅读页。
        final recent = entry == '书架'
            ? find.byKey(const ValueKey('shelf-book-book:recent-book'))
            : find.byType(HomeContinueRow);
        await tester.ensureVisible(recent);
        await pumpReaderAndSettle(tester);
        await tester.tap(recent);
        await pumpReaderAndSettle(tester);
        final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
        expect(reader.startIndex, 1);
        expect(reader.title, '最近读过的书');
        expect(reader.localOnly, isFalse);
        expect(find.byType(DetailPage, skipOffstage: false), findsNothing);
        expect(connectivityChecks, 0);
        final controller = tester
            .widget<ListView>(
              find.descendant(
                of: find.byType(ReaderPage),
                matching: find.byType(ListView),
              ),
            )
            .controller!;
        expect(controller.offset, greaterThan(0));
        expect(readerStore.entry?['chapterId'], '2');
        expect(readerStore.entry?['position'], controller.offset);
        expect(
          controller.offset / controller.position.maxScrollExtent,
          closeTo(1 / 3, .01),
        );
        await pumpReaderWidget(tester, const SizedBox.shrink());
      });
    }

    testWidgets('关闭书架直读时即使有最近章节缓存也先看详情', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      BookOpenPreferences.instance.resetForTest();
      await BookOpenPreferences.instance.setShelfDirectReader(false);
      await tester.runAsync(
        () => ShelfStore.instance.add(_item('cached', title: '有缓存的书')),
      );
      final cache = MemoryChapterCache();
      await cache.write(
        bookId: 'cached',
        chapterId: '1',
        title: '第一章',
        text: '缓存正文',
      );
      await pumpReaderWidget(
        tester,
        _app(
          cache: cache,
          readerStore: MemoryReaderStore(entry: {'chapterId': '1'}),
          connectivity: () async => (online: true, metered: false),
        ),
      );
      await pumpReaderAndSettle(tester);
      await tester.tap(find.byKey(const ValueKey('shelf-book-book:cached')));
      await tester.pump();
      await tester.pump();
      expect(find.byType(ReaderPage, skipOffstage: false), findsNothing);
      expect(
        tester.widget<DetailPage>(find.byType(DetailPage)).autoOpenReader,
        isFalse,
      );
      await pumpReaderWidget(tester, const SizedBox.shrink());
    });

    testWidgets('关闭书架直读时离线缓存也不绕过详情页', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      BookOpenPreferences.instance.resetForTest();
      await BookOpenPreferences.instance.setShelfDirectReader(false);
      await tester.runAsync(
        () => ShelfStore.instance.add(_item('offline-cached')),
      );
      final cache = MemoryChapterCache();
      await cache.write(
        bookId: 'offline-cached',
        chapterId: '1',
        title: '第一章',
        text: '离线缓存正文',
      );
      await pumpReaderWidget(
        tester,
        _app(
          cache: cache,
          connectivity: () async => (online: false, metered: false),
        ),
      );
      await pumpReaderAndSettle(tester);
      await tester.tap(
        find.byKey(const ValueKey('shelf-book-book:offline-cached')),
      );
      for (
        var attempt = 0;
        attempt < 20 &&
            find.byType(DetailPage, skipOffstage: false).evaluate().isEmpty;
        attempt++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(find.byType(ReaderPage, skipOffstage: false), findsNothing);
      final detailFinder = find.byType(DetailPage, skipOffstage: false);
      expect(detailFinder, findsOneWidget);
      expect(tester.widget<DetailPage>(detailFinder).autoOpenReader, isFalse);
      await pumpReaderWidget(tester, const SizedBox.shrink());
    });
  });

  group('书架离线直读', () {
    testWidgets('导入章节的小说开启自动续读，普通书籍仍走原入口', (tester) async {
      BookOpenPreferences.instance.resetForTest();
      await BookOpenPreferences.instance.setShelfDirectReader(true);
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('101', title: '已导入的小说'));
        await LibraryStore.instance.mergeFanqie([
          {
            'id': '101',
            'bookId': '101',
            'kind': 'book',
            'time': 100,
            'chapterId': '202',
            'episode': 1,
            'fanqieImported': true,
          },
        ]);
      });
      await pumpReaderWidget(
        tester,
        _app(
          cache: MemoryChapterCache(),
          connectivity: () async => (online: false, metered: false),
        ),
      );
      await pumpReaderAndSettle(tester);
      await tester.tap(find.byKey(const ValueKey('shelf-book-book:101')));
      await tester.pump();
      await tester.pump();
      final detail = tester.widget<DetailPage>(find.byType(DetailPage));
      expect(detail.autoOpenReader, true);
      expect(detail.item.id, '101');
      expect(
        (await LibraryStore.instance.historyEntry('101'))?['chapterId'],
        '202',
      );
      await pumpReaderWidget(tester, const SizedBox.shrink());
    });

    testWidgets('关闭书架直读后导入的历史也不强制自动续读', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      BookOpenPreferences.instance.resetForTest();
      await BookOpenPreferences.instance.setShelfDirectReader(false);
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('imported-off', title: '导入记录'));
        await LibraryStore.instance.mergeFanqie([
          {
            'id': 'imported-off',
            'bookId': 'imported-off',
            'kind': 'book',
            'time': 100,
            'chapterId': '202',
            'episode': 1,
            'fanqieImported': true,
          },
        ]);
      });
      await pumpReaderWidget(
        tester,
        _app(
          cache: MemoryChapterCache(),
          connectivity: () async => (online: false, metered: false),
        ),
      );
      await pumpReaderAndSettle(tester);
      await tester.tap(
        find.byKey(const ValueKey('shelf-book-book:imported-off')),
      );
      for (
        var attempt = 0;
        attempt < 20 &&
            find.byType(DetailPage, skipOffstage: false).evaluate().isEmpty;
        attempt++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      final detailFinder = find.byType(DetailPage, skipOffstage: false);
      expect(detailFinder, findsOneWidget);
      expect(tester.widget<DetailPage>(detailFinder).autoOpenReader, isFalse);
      await pumpReaderWidget(tester, const SizedBox.shrink());
    });

    testWidgets('关闭开关时书旗书架条目不绕过详情页直达续读', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      BookOpenPreferences.instance.resetForTest();
      await BookOpenPreferences.instance.setShelfDirectReader(false);
      final item = _item('34078', title: '书旗小说', source: 'shuqi');
      await tester.runAsync(() => ShelfStore.instance.add(item));
      final cache = MemoryChapterCache();
      await cache.saveBook(
        CachedBook(
          id: 'shuqi:34078',
          title: '书旗小说',
          chapters: [Chapter(itemId: '2180322', title: '第一章', volumeName: '')],
        ),
      );
      await cache.write(
        bookId: 'shuqi:34078',
        chapterId: '2180322',
        title: '第一章',
        text: '书旗缓存正文',
      );
      await pumpReaderWidget(
        tester,
        _app(
          cache: cache,
          readerStore: MemoryReaderStore(
            entry: {
              'id': 'shuqi:34078',
              'kind': 'book',
              'chapterId': '2180322',
              'episode': 0,
            },
          ),
          connectivity: () async => (online: true, metered: false),
        ),
      );
      await pumpReaderAndSettle(tester);
      await tester.tap(
        find.byKey(const ValueKey('shelf-book-shuqi/book:34078')),
      );
      for (
        var attempt = 0;
        attempt < 20 &&
            find
                .byType(ShuqiDetailPage, skipOffstage: false)
                .evaluate()
                .isEmpty;
        attempt++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(find.byType(ReaderPage, skipOffstage: false), findsNothing);
      final detailFinder = find.byType(ShuqiDetailPage, skipOffstage: false);
      expect(detailFinder, findsOneWidget);
      expect(
        tester.widget<ShuqiDetailPage>(detailFinder).autoOpenReader,
        isFalse,
      );
      await pumpReaderWidget(tester, const SizedBox.shrink());
    });

    testWidgets('开启开关时书旗书架条目命中缓存直接进入阅读器', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      BookOpenPreferences.instance.resetForTest();
      await BookOpenPreferences.instance.setShelfDirectReader(true);
      final item = _item('34079', title: '书旗续读', source: 'shuqi');
      await tester.runAsync(() => ShelfStore.instance.add(item));
      final cache = MemoryChapterCache();
      await cache.saveBook(
        CachedBook(
          id: 'shuqi:34079',
          title: '书旗续读',
          chapters: [Chapter(itemId: '2180323', title: '第一章', volumeName: '')],
        ),
      );
      await cache.write(
        bookId: 'shuqi:34079',
        chapterId: '2180323',
        title: '第一章',
        text: '书旗缓存正文',
      );
      await pumpReaderWidget(
        tester,
        _app(
          cache: cache,
          readerStore: MemoryReaderStore(
            entry: {
              'id': 'shuqi:34079',
              'kind': 'book',
              'chapterId': '2180323',
              'episode': 0,
            },
          ),
          connectivity: () async => (online: true, metered: false),
        ),
      );
      await pumpReaderAndSettle(tester);
      await tester.tap(
        find.byKey(const ValueKey('shelf-book-shuqi/book:34079')),
      );
      await pumpReaderAndSettle(tester);

      expect(find.byType(ShuqiDetailPage, skipOffstage: false), findsNothing);
      final reader = tester.widget<ReaderPage>(
        find.byType(ReaderPage, skipOffstage: false),
      );
      expect(reader.title, '书旗续读');
      expect(reader.startIndex, 0);
      await pumpReaderWidget(tester, const SizedBox.shrink());
    });

    testWidgets('开启开关且未命中缓存时书旗详情页请求自动续读', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      BookOpenPreferences.instance.resetForTest();
      await BookOpenPreferences.instance.setShelfDirectReader(true);
      await tester.runAsync(
        () => ShelfStore.instance.add(
          _item('34080', title: '书旗详情续读', source: 'shuqi'),
        ),
      );
      await pumpReaderWidget(
        tester,
        _app(
          cache: MemoryChapterCache(),
          connectivity: () async => (online: true, metered: false),
        ),
      );
      await pumpReaderAndSettle(tester);
      await tester.tap(
        find.byKey(const ValueKey('shelf-book-shuqi/book:34080')),
      );
      for (
        var attempt = 0;
        attempt < 20 &&
            find
                .byType(ShuqiDetailPage, skipOffstage: false)
                .evaluate()
                .isEmpty;
        attempt++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }

      final detailFinder = find.byType(ShuqiDetailPage, skipOffstage: false);
      expect(detailFinder, findsOneWidget);
      expect(
        tester.widget<ShuqiDetailPage>(detailFinder).autoOpenReader,
        isTrue,
      );
      await pumpReaderWidget(tester, const SizedBox.shrink());
    });

    testWidgets('普通书籍默认直达阅读器，关掉书架开关后停在详情页', (tester) async {
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('plain', title: '普通小说'));
      });
      // 页面与偏好都是进程级单例：先回到默认值再走一遍设置。
      BookOpenPreferences.instance.resetForTest();
      Future<void> openPlainBook() async {
        await pumpReaderWidget(
          tester,
          _app(
            cache: MemoryChapterCache(),
            connectivity: () async => (online: false, metered: false),
          ),
        );
        await pumpReaderAndSettle(tester);
        await tester.tap(find.byKey(const ValueKey('shelf-book-book:plain')));
        // 详情页停在加载态（转圈动画不会停），所以等 DetailPage 建出来而不是
        // pumpAndSettle；openBookDetail 先 await 偏好加载，需要真实事件循环的回合。
        for (
          var attempt = 0;
          attempt < 20 &&
              find.byType(DetailPage, skipOffstage: false).evaluate().isEmpty;
          attempt++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
      }

      await openPlainBook();
      expect(
        tester
            .widget<DetailPage>(find.byType(DetailPage, skipOffstage: false))
            .autoOpenReader,
        isTrue,
      );
      await pumpReaderWidget(tester, const SizedBox.shrink());

      await BookOpenPreferences.instance.setShelfDirectReader(false);
      await openPlainBook();
      expect(
        tester
            .widget<DetailPage>(find.byType(DetailPage, skipOffstage: false))
            .autoOpenReader,
        isFalse,
      );
      await pumpReaderWidget(tester, const SizedBox.shrink());
    });

    testWidgets('冷启动读取书架直读偏好：关闭时宽屏信息栏显示「查看详情」', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      // 新进程：内存里还是默认 true，磁盘上用户已关掉书架直读。
      setSingleChapterPrefs({BookOpenPreferences.shelfKey: false});
      ShelfViewStore.instance.resetForTest();
      BookOpenPreferences.instance.resetForTest();
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('wide', title: '宽屏的书'));
      });
      await tester.binding.setSurfaceSize(const Size(1000, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await pumpReaderWidget(tester, _app(cache: MemoryChapterCache()));
      await pumpReaderAndSettle(tester);

      expect(find.byKey(const ValueKey('archive-shelf-wide')), findsOneWidget);
      expect(find.text('查看详情'), findsOneWidget);
      expect(find.text('继续阅读'), findsNothing);
      expect(find.text('开始阅读'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('无网且本地有缓存时，点书直接进阅读器而不是详情页', (tester) async {
      BookOpenPreferences.instance.resetForTest();
      await BookOpenPreferences.instance.setShelfDirectReader(true);
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('offline-book', title: '离线直读的书'));
      });
      final cache = MemoryChapterCache();
      await cache.write(
        bookId: 'offline-book',
        chapterId: '1',
        title: '第一章',
        text: '离线正文',
      );

      await pumpReaderWidget(
        tester,
        _app(
          cache: cache,
          connectivity: () async => (online: false, metered: false),
        ),
      );
      await pumpReaderAndSettle(tester);
      await tester.tap(
        find.byKey(const ValueKey('shelf-book-book:offline-book')),
      );
      await pumpReaderAndSettle(tester);
      expect(find.byType(ReaderPage, skipOffstage: false), findsOneWidget);
      // 详情页要联网取目录，离线时正是它把「已下载」变成读不了。
      expect(find.byType(DetailPage, skipOffstage: false), findsNothing);
      await pumpReaderWidget(tester, const SizedBox.shrink());
    });

    testWidgets('无网但没有缓存时，仍然走详情页', (tester) async {
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('no-cache-book', title: '没缓存的书'));
      });

      await pumpReaderWidget(
        tester,
        _app(
          cache: MemoryChapterCache(),
          connectivity: () async => (online: false, metered: false),
        ),
      );
      await pumpReaderAndSettle(tester);
      await tester.tap(
        find.byKey(const ValueKey('shelf-book-book:no-cache-book')),
      );
      // 详情页会去联网取目录，测试宿主里必然失败；这里只验它被推了出来。
      await tester.pump();
      await tester.pump();
      expect(find.byType(DetailPage, skipOffstage: false), findsOneWidget);
      expect(find.byType(ReaderPage, skipOffstage: false), findsNothing);
      await pumpReaderWidget(tester, const SizedBox.shrink());
    });

    testWidgets('空书架给出「查看已缓存」入口', (tester) async {
      await pumpReaderWidget(tester, _app());
      await pumpReaderAndSettle(tester);
      expect(find.text('书架暂无书籍'), findsOneWidget);
      final entry = find.byKey(const Key('shelf-cached-books-button'));
      expect(entry, findsOneWidget);
      expect(
        find.descendant(of: entry, matching: find.text('查看已缓存')),
        findsOneWidget,
      );
      await tester.tap(entry);
      // 聚合视图直接挂在同一路由；给标签切换动画和存储读取各一次推进机会。
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
        if (find.byType(LibraryCachedView).evaluate().isNotEmpty) break;
      }
      expect(find.byType(LibraryCachedView), findsOneWidget);
      expect(find.text('书架暂无书籍'), findsNothing);
      await pumpReaderWidget(tester, const SizedBox.shrink());
    });
  });

  testWidgets('横向手势在书架一级 tab 之间切换', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

    await pumpReaderWidget(tester, _app());
    await pumpReaderAndSettle(tester);
    expect(find.text('书架暂无书籍'), findsOneWidget);

    await tester.drag(find.byType(LibraryPage), const Offset(-240, 0));
    await pumpReaderAndSettle(tester);
    // 「浏览历史」的空态；书架的空态同时消失，说明确实换了 tab。
    expect(find.text('未找到相关内容'), findsOneWidget);
    expect(find.text('书架暂无书籍'), findsNothing);

    // 往右滑回到「书架」。
    await tester.drag(find.byType(LibraryPage), const Offset(240, 0));
    await pumpReaderAndSettle(tester);
    expect(find.text('书架暂无书籍'), findsOneWidget);
    // 已经在首个 tab 上继续右滑：边界，不环绕到「收藏」。
    await tester.drag(find.byType(LibraryPage), const Offset(240, 0));
    await pumpReaderAndSettle(tester);
    expect(find.text('书架暂无书籍'), findsOneWidget);

    await pumpReaderWidget(tester, const SizedBox.shrink());
  });
}

/// Waits out a write the *page* started itself (`ShelfStore.removeKeys`,
/// `LibraryStore.clearHistory`).
///
/// A `testWidgets` body runs inside a fake async zone: the page's `await` only
/// resumes when that zone flushes microtasks, while the Hive write it waits for
/// only finishes on the real event loop. Alternating a real turn
/// ([WidgetTester.runAsync]) with a [WidgetTester.pump] lets both halves make
/// progress instead of deadlocking on a single `await`.
Future<void> _settlePageWrite(
  WidgetTester tester,
  bool Function() finished,
) async {
  for (var attempt = 0; attempt < 50 && !finished(); attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  await pumpReaderAndSettle(tester);
}

/// Opens the view sheet and picks one of the four modes.
Future<void> _chooseMode(WidgetTester tester, String storageValue) async {
  await tester.tap(find.byKey(const Key('shelf-view')));
  await pumpReaderAndSettle(tester);
  await tester.tap(find.byKey(Key('collection-view-$storageValue')));
  await pumpReaderAndSettle(tester);
  // Close the sheet so the next selection starts from the page again.
  await tester.tapAt(const Offset(10, 10));
  await pumpReaderAndSettle(tester);
}

Widget _app({
  VoidCallback? onBrowse,
  VoidCallback? onFindDrama,
  ChapterCache? cache,
  ReaderStore? readerStore,
  Future<ConnectivityView> Function()? connectivity,
}) => MaterialApp(
  home: LibraryPage(
    onBrowse: onBrowse,
    onFindDrama: onFindDrama,
    cacheStore: cache,
    readerStore: readerStore,
    connectivity: connectivity,
  ),
);

MediaItem _item(
  String id, {
  String? title,
  String kind = 'book',
  String? seriesId,
  String source = 'fanqie',
}) => MediaItem(
  id: id,
  title: title ?? id,
  cover: '',
  author: '测试作者',
  badge: '',
  ep: '120',
  kind: kind,
  seriesId: seriesId,
  source: source,
);

/// A `ChapterCacheStore` whose catalogue scan the test controls, so the page's
/// pending/failed scan states can be observed without a real Hive box.
class _ScanCache extends ChapterCacheStore {
  _ScanCache(this.scan);

  final Future<List<CachedBookSummary>> Function() scan;
  @override
  Future<List<CachedBookSummary>> books() => scan();

  @override
  Future<CachedBook?> savedCatalogue(String bookId) async => null;
}

class _DelayedOpenCache extends MemoryChapterCache {
  final pending = Completer<CachedBook?>();
  int lookups = 0;

  @override
  Future<CachedBook?> cachedBook(String bookId) {
    lookups++;
    return pending.future;
  }
}

class _OpenRouteCounter extends NavigatorObserver {
  int pushes = 0;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null) pushes++;
  }
}

const _testCoverPng =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
