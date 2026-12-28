import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/detail_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/chapter_download.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/detail_download_preferences.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';
import 'support/flutter_test_compat.dart';

const _imageUrl = 'https://images.example.test/illustration.png';
const _png64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAAXNSR0IArs4c6QAAAARnQU1B'
    'AACxjwv8YQUAAAAJcEhZcwAADsMAAA7DAcdvqGQAAAANSURBVBhXYzhRpfAfAAXSAmJvIf/r'
    'AAAAAElFTkSuQmCC';

final _chapters = [
  Chapter(itemId: 'c1', title: '第一章', volumeName: ''),
  Chapter(itemId: 'c2', title: '第二章', volumeName: ''),
];

final _bookItem = MediaItem(
  id: 'book-confirm',
  title: '下载确认测试书',
  cover: '',
  author: '作者',
  badge: '',
  ep: '',
  kind: 'book',
);

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 10),
  String Function()? debugInfo,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out waiting for condition: ${debugInfo?.call() ?? ''}');
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late ChapterCacheStore store;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    DetailDownloadPreferences.instance.resetForTest();
    dir = await Directory.systemTemp.createTemp(
      'fqapp-detail-download-confirm-',
    );
    Hive.init(dir.path);
    store = ChapterCacheStore();
  });

  tearDown(() async {
    final active = WholeBookDownload.active;
    if (active != null) {
      await active.cancelAndWait();
      WholeBookDownload.release(active);
    }
    DetailDownloadPreferences.instance.resetForTest();
    einkModeNotifier.value = false;
    await store.closeForTesting();
    await Hive.close();
    if (dir.existsSync()) {
      await dir.delete(recursive: true);
    }
  });

  Future<void> pumpDetail(
    WidgetTester tester, {
    required List<String> fetchedChapters,
    ThemeData? theme,
    Size viewport = const Size(800, 900),
    ChapterCache? chapterCache,
    Future<String> Function(Chapter)? chapterLoader,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = viewport;
    addTearDown(tester.view.reset);
    await tester.runAsync(
      () => tester.pumpWidget(
        MaterialApp(
          theme: theme ?? AppTheme.createTheme(Brightness.light),
          home: DetailPage(
            item: _bookItem,
            chapterCache: chapterCache ?? store,
            readerStore: MemoryReaderStore(),
            detailLoader: (id, {String tab = '小说'}) async => {},
            directoryLoader: (id, {String tab = '小说'}) async => [_chapters],
            chapterLoader:
                chapterLoader ??
                (chapter) async {
                  fetchedChapters.add(chapter.itemId);
                  return ChapterContent(
                    blocks: [
                      ChapterParagraph('正文 ${chapter.itemId}'),
                      const ChapterImage(url: _imageUrl),
                    ],
                  ).toCacheText();
                },
          ),
        ),
      ),
    );
    await _waitFor(
      tester,
      () => find.text('第一章').evaluate().isNotEmpty,
      debugInfo: () => 'directory never finished loading',
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'download sheet removes standalone illustration row; cancel and barrier dismiss discard toggle; confirm remembers and honors choice',
    (tester) async {
      final png = base64Decode(_png64);
      final fetchedChapters = <String>[];
      final imageRequests = <String>[];

      await pumpDetail(tester, fetchedChapters: fetchedChapters);

      // 1. 打开下载面板：不再存在「整本下载（含插图）」独立入口
      await tester.tap(find.byKey(const Key('detail_action_下载')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('detail_download_sheet')), findsOneWidget);
      expect(find.byKey(const Key('detail_download_all')), findsOneWidget);
      expect(
        find.byKey(const Key('detail_download_with_illustrations')),
        findsNothing,
      );
      expect(find.text('整本下载（含插图）'), findsNothing);
      expect(find.byKey(const Key('detail_download_cached')), findsOneWidget);

      // 2. 点击「整本下载」弹出确认弹窗，「包含插图」默认未勾选
      await tester.tap(find.byKey(const Key('detail_download_all')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('detail_download_confirm_dialog')),
        findsOneWidget,
      );
      final checkboxFinder = find.byKey(
        const Key('detail_download_include_illustrations'),
      );
      expect(checkboxFinder, findsOneWidget);
      expect(find.text('包含插图'), findsOneWidget);
      expect(tester.widget<CheckboxListTile>(checkboxFinder).value, isFalse);

      // 3a. 勾选后点「取消」：不开始下载，也不覆盖已记住的偏好
      await tester.tap(checkboxFinder);
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(checkboxFinder).value, isTrue);
      await tester.tap(find.byKey(const Key('detail_download_confirm_cancel')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('detail_download_confirm_dialog')),
        findsNothing,
      );
      expect(fetchedChapters, isEmpty);
      expect(DetailDownloadPreferences.instance.includeIllustrations, isFalse);

      // 3b. 勾选后点空白遮罩关闭弹窗：同样不开始下载，不覆盖偏好
      await tester.tap(find.byKey(const Key('detail_action_下载')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('detail_download_all')));
      await tester.pumpAndSettle();
      await tester.tap(checkboxFinder);
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(checkboxFinder).value, isTrue);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('detail_download_confirm_dialog')),
        findsNothing,
      );
      expect(fetchedChapters, isEmpty);
      expect(DetailDownloadPreferences.instance.includeIllustrations, isFalse);

      // 4. 再次打开弹窗：仍保持默认未勾选；直接确认 -> 仅下载正文，不下载插图
      await tester.tap(find.byKey(const Key('detail_action_下载')));
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => http.runWithClient(
          () => tester.tap(find.byKey(const Key('detail_download_all'))),
          () => MockClient((request) async {
            imageRequests.add(request.url.toString());
            return http.Response.bytes(
              png,
              200,
              headers: {'content-type': 'image/png'},
            );
          }),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(checkboxFinder).value, isFalse);
      await tester.tap(find.byKey(const Key('detail_download_confirm_submit')));
      await tester.pump();
      await _waitFor(
        tester,
        () => fetchedChapters.length == 2 && WholeBookDownload.active == null,
        debugInfo: () =>
            'fetched=$fetchedChapters active=${WholeBookDownload.active?.value}',
      );
      await tester.pumpAndSettle();
      expect(fetchedChapters, ['c1', 'c2']);
      expect(imageRequests, isEmpty);
      expect(
        await tester.runAsync(
          () => store.offlineIllustration(_bookItem.id, 'c1', _imageUrl),
        ),
        isNull,
      );

      // 5. 再次打开弹窗，勾选「包含插图」并确认 -> 下载离线插图并持久化偏好
      await tester.tap(find.byKey(const Key('detail_action_下载')));
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => http.runWithClient(
          () => tester.tap(find.byKey(const Key('detail_download_all'))),
          () => MockClient((request) async {
            imageRequests.add(request.url.toString());
            return http.Response.bytes(
              png,
              200,
              headers: {'content-type': 'image/png'},
            );
          }),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(checkboxFinder);
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(checkboxFinder).value, isTrue);
      await tester.tap(find.byKey(const Key('detail_download_confirm_submit')));
      await tester.pump();
      await _waitFor(
        tester,
        () => imageRequests.isNotEmpty && WholeBookDownload.active == null,
        debugInfo: () =>
            'images=$imageRequests active=${WholeBookDownload.active?.value}',
      );
      await tester.pumpAndSettle();
      expect(imageRequests, isNotEmpty);
      expect(
        await tester.runAsync(
          () => store.offlineIllustration(_bookItem.id, 'c1', _imageUrl),
        ),
        png,
      );
      expect(DetailDownloadPreferences.instance.includeIllustrations, isTrue);

      // 6. 模拟重启后再次打开弹窗：自动记住上次勾选「包含插图」= true
      await tester.pumpWidget(const SizedBox.shrink());
      DetailDownloadPreferences.instance.resetForTest();
      await pumpDetail(tester, fetchedChapters: fetchedChapters);

      await tester.tap(find.byKey(const Key('detail_action_下载')));
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => tester.tap(find.byKey(const Key('detail_download_all'))),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(checkboxFinder).value, isTrue);

      // 7. 取消勾选并确认 -> 记住为 false，再次重开为未勾选
      await tester.tap(checkboxFinder);
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(checkboxFinder).value, isFalse);
      await tester.tap(find.byKey(const Key('detail_download_confirm_submit')));
      await tester.pump();
      await _waitFor(
        tester,
        () =>
            find.text('已全部缓存').evaluate().isNotEmpty &&
            WholeBookDownload.active == null,
        debugInfo: () => 'waiting for persisted save + 已全部缓存',
      );
      await tester.pumpAndSettle();
      expect(DetailDownloadPreferences.instance.includeIllustrations, isFalse);

      await tester.pumpWidget(const SizedBox.shrink());
      DetailDownloadPreferences.instance.resetForTest();
      await pumpDetail(tester, fetchedChapters: fetchedChapters);
      await tester.tap(find.byKey(const Key('detail_action_下载')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('detail_download_all')));
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(checkboxFinder).value, isFalse);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'non-ChapterCacheStore backend still opens confirm dialog without illustration checkbox',
    (tester) async {
      final fetched = <String>[];
      await pumpDetail(
        tester,
        fetchedChapters: fetched,
        chapterCache: MemoryChapterCache(),
      );

      await tester.tap(find.byKey(const Key('detail_action_下载')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('detail_download_all')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('detail_download_confirm_dialog')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('detail_download_include_illustrations')),
        findsNothing,
      );

      await tester.tap(find.byKey(const Key('detail_download_confirm_submit')));
      await tester.pumpAndSettle();
      expect(fetched, ['c1', 'c2']);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'desktop download button opens confirm flow when idle and stops directly when running',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final pending = Completer<String>();
      final fetched = <String>[];
      await pumpDetail(
        tester,
        fetchedChapters: fetched,
        viewport: const Size(1366, 768),
        chapterCache: MemoryChapterCache(),
        chapterLoader: (chapter) {
          fetched.add(chapter.itemId);
          return pending.future;
        },
      );

      final desktopButton = find
          .byKey(const Key('detail_download_button_desktop'))
          .first;
      await tester.tap(desktopButton);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('detail_download_sheet')), findsOneWidget);

      await tester.tap(find.byKey(const Key('detail_download_all')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('detail_download_confirm_dialog')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('detail_download_confirm_submit')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(WholeBookDownload.active?.value.running, isTrue);
      expect(
        find.byKey(const Key('detail_download_confirm_dialog')),
        findsNothing,
      );

      // 运行中再点桌面「下载中」按钮直接取消，不弹面板也不弹确认弹窗
      await tester.tap(desktopButton);
      await tester.pump();
      expect(find.byKey(const Key('detail_download_sheet')), findsNothing);
      expect(
        find.byKey(const Key('detail_download_confirm_dialog')),
        findsNothing,
      );
      pending.complete('正文');
      await tester.pumpAndSettle();
      expect(find.textContaining('已停止缓存'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('confirm dialog renders cleanly in dark and e-ink themes', (
    tester,
  ) async {
    for (final entry in <(String, ThemeData, bool)>[
      ('dark', AppTheme.createTheme(Brightness.dark), false),
      ('eink', AppTheme.createTheme(Brightness.light, einkMode: true), true),
    ]) {
      einkModeNotifier.value = entry.$3;
      await pumpDetail(tester, fetchedChapters: [], theme: entry.$2);
      await tester.tap(find.byKey(const Key('detail_action_下载')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('detail_download_all')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('detail_download_confirm_dialog')),
        findsOneWidget,
        reason: 'Dialog should render in ${entry.$1} theme',
      );
      expect(find.text('包含插图'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const Key('detail_download_confirm_cancel')));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });
}
