import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/cached_library_page.dart';
import 'package:fqapp/pages/comic_download_sheet.dart';
import 'package:fqapp/pages/detail_page.dart';
import 'package:fqapp/pages/drama_download_sheet.dart';
import 'package:fqapp/services/audio_download_store.dart';
import 'package:fqapp/services/audio_downloader.dart';
import 'package:fqapp/services/cached_library.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/chapter_download.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/comic_download_store.dart';
import 'package:fqapp/services/comic_downloads.dart';
import 'package:fqapp/services/detail_download_preferences.dart';
import 'package:fqapp/services/download_manager.dart';
import 'package:fqapp/services/download_resume_store.dart';
import 'package:fqapp/services/drama_download_store.dart';
import 'package:fqapp/services/drama_downloader.dart';
import 'package:fqapp/widgets/audio/audio_offline_section.dart';
import 'package:fqapp/widgets/root_back_coordinator.dart';
import 'package:hive_ce/hive.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';
import 'support/temp_dir.dart';

void _closeCacheOnTearDown(WidgetTester tester) {
  addTearDown(() async {
    var done = false;
    Object? error;
    StackTrace? stack;
    ChapterCacheStore.instance.closeForTesting().then(
      (_) => done = true,
      onError: (Object e, StackTrace s) {
        error = e;
        stack = s;
        done = true;
      },
    );
    for (var i = 0; i < 200 && !done; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    if (error != null) Error.throwWithStackTrace(error!, stack!);
    expect(done, isTrue, reason: 'ChapterCacheStore.closeForTesting hung');
  });
}

String _okText(String body) => ChapterContent.fromPlainText(
  body,
  illustrationsChecked: true,
).toCacheText();

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out waiting for widget condition');
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const secure = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  late Directory root;
  late _FakeChapterCache novels;
  late _FakeCachedLibrary library;
  late AudioDownloader audioDownloader;
  late DramaDownloader dramaDownloader;
  late ComicDownloads comicDownloads;

  setUp(() async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      secure,
      (_) => throw PlatformException(code: 'unavailable'),
    );
    SharedPreferences.setMockInitialValues({});
    DetailDownloadPreferences.instance.resetForTest();
    WholeBookDownload.resetForTest();
    root = await Directory.systemTemp.createTemp('download-mgmt-page-');
    Hive.init(root.path);
    novels = _FakeChapterCache();
    final audioStore = HiveAudioDownloadStore(
      directoryResolver: () async => root,
    );
    await audioStore.warmUp();
    audioDownloader = AudioDownloader(
      store: audioStore,
      resumeStore: DownloadResumeStore.memory(),
    );
    final dramaStore = HiveDramaDownloadStore(
      directoryResolver: () async => root,
    );
    await dramaStore.warmUp();
    dramaDownloader = DramaDownloader(
      store: dramaStore,
      resumeStore: DownloadResumeStore.memory(),
    );
    comicDownloads = ComicDownloads(
      store: ComicDownloadStore(directoryResolver: () async => root),
    );
    library = _FakeCachedLibrary(
      novels: novels,
      audio: audioStore,
      videos: dramaStore,
      audioDownloader: audioDownloader,
      dramaDownloader: dramaDownloader,
      comics: comicDownloads,
    );
  });

  tearDown(() async {
    await WholeBookDownload.cancelAndClearAll();
    await audioDownloader.clearAllAndWait(removeStore: () async {});
    await dramaDownloader.clearAllAndWait(removeStore: () async {});
    await comicDownloads.clearAllAndWait();
    WholeBookDownload.resetForTest();
    DetailDownloadPreferences.instance.resetForTest();
    await Hive.close();
    await deleteTempDir(root);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(secure, null);
  });

  DownloadManager makeManager({
    List<ChapterDownload>? novelTasks,
    ValueNotifier<int>? novelChanges,
    void Function(String)? onPause,
    Future<void> Function(String)? onResume,
    Future<void> Function(String)? onRetry,
    Future<void> Function(String)? onCancel,
    void Function(String)? onDismiss,
    VoidCallback? onClearFinished,
  }) => DownloadManager(
    audioDownloader: audioDownloader,
    dramaDownloader: dramaDownloader,
    comics: comicDownloads,
    includeGlobalNovels: false,
    novelTasks: () => novelTasks ?? const [],
    novelChanges: novelChanges,
    onPauseNovel: onPause,
    onResumeNovel: onResume,
    onRetryNovel: onRetry,
    onCancelNovel: onCancel,
    onDismissNovel: onDismiss,
    onClearFinishedNovels: onClearFinished,
  );

  testWidgets(
    'empty state renders download management title and clean notice',
    (tester) async {
      final manager = makeManager();
      await tester.pumpWidget(
        MaterialApp(
          home: CachedLibraryPage(library: library, downloadManager: manager),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('下载管理'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('download-tasks-section')),
        findsNothing,
      );
      expect(find.text('暂无已缓存内容'), findsOneWidget);
      expect(find.text('清空全部缓存'), findsNothing);
      expect(find.byKey(const Key('cached-browse-button')), findsNothing);
    },
  );

  testWidgets(
    'downloading task displays progress, supports pause/resume, and completes cleanly',
    (tester) async {
      final cache = MemoryChapterCache();
      final chapters = [
        for (var i = 0; i < 4; i++)
          Chapter(itemId: 'c$i', title: '第${i + 1}章', volumeName: ''),
      ];
      final gates = [for (var i = 0; i < 4; i++) Completer<String>()];
      final batch = ChapterDownload(
        cache: cache,
        book: CachedBook(id: 'b-run', title: '进度测试小说', chapters: chapters),
        loader: (chapter) {
          final index = chapters.indexWhere((c) => c.itemId == chapter.itemId);
          return gates[index].future;
        },
      );
      addTearDown(() async {
        for (final gate in gates) {
          if (!gate.isCompleted) gate.complete(_okText('teardown'));
        }
        await batch.cancelAndWait();
      });
      final changes = ValueNotifier<int>(0);
      batch.addListener(() => changes.value++);
      final tasks = [batch];
      final manager = makeManager(
        novelTasks: tasks,
        novelChanges: changes,
        onPause: (_) => batch.pause(),
        onResume: (_) => batch.resume(),
        onCancel: (_) async {
          await batch.cancelAndWait();
          tasks.clear();
          changes.value++;
        },
        onDismiss: (_) {
          tasks.clear();
          changes.value++;
        },
      );

      unawaited(batch.start(startIndex: 0, count: 4, pin: true));
      gates[0].complete(_okText('第一章'));
      await _waitFor(tester, () => batch.value.completed == 1);

      await tester.pumpWidget(
        MaterialApp(
          home: CachedLibraryPage(library: library, downloadManager: manager),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('下载任务'), findsOneWidget);
      expect(find.text('进度测试小说'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('download-task-status-book:b-run')),
        findsOneWidget,
      );
      expect(find.text('下载中'), findsOneWidget);
      expect(find.textContaining('已下 1/4 章'), findsOneWidget);
      expect(find.text('25%'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('download-task-pause-book:b-run')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('download-task-cancel-book:b-run')),
        findsOneWidget,
      );

      // Tap pause.
      await tester.tap(
        find.byKey(const ValueKey('download-task-pause-book:b-run')),
      );
      await tester.pump();
      expect(find.text('已暂停'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('download-task-resume-book:b-run')),
        findsOneWidget,
      );

      // Complete remaining chapters and tap resume.
      gates[1].complete(_okText('第二章'));
      gates[2].complete(_okText('第三章'));
      gates[3].complete(_okText('第四章'));
      await tester.tap(
        find.byKey(const ValueKey('download-task-resume-book:b-run')),
      );
      await _waitFor(tester, () => batch.value.isCompleted);
      await tester.pumpAndSettle();

      expect(find.text('已完成'), findsOneWidget);
      expect(find.textContaining('缓存完成'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('download-task-dismiss-book:b-run')),
        findsOneWidget,
      );

      // Dismiss completed record.
      await tester.tap(
        find.byKey(const ValueKey('download-task-dismiss-book:b-run')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('download-tasks-section')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'failed task displays explicit error banner and recovers on retry',
    (tester) async {
      final cache = MemoryChapterCache();
      final chapters = [
        Chapter(itemId: 'f0', title: '第一章', volumeName: ''),
        Chapter(itemId: 'f1', title: '第二章', volumeName: ''),
      ];
      var shouldFail = true;
      final batch = ChapterDownload(
        cache: cache,
        book: CachedBook(id: 'b-fail', title: '失败重试小说', chapters: chapters),
        loader: (chapter) async {
          if (chapter.itemId == 'f1' && shouldFail) {
            throw TimeoutException('timeout');
          }
          return _okText('正文 ${chapter.itemId}');
        },
      );
      final changes = ValueNotifier<int>(0);
      batch.addListener(() => changes.value++);
      await batch.start(startIndex: 0, count: 2, pin: true);

      final manager = makeManager(
        novelTasks: [batch],
        novelChanges: changes,
        onRetry: (_) => batch.retry(),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: CachedLibraryPage(library: library, downloadManager: manager),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('失败重试小说'), findsOneWidget);
      expect(find.text('下载失败'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('download-task-error-book:b-fail')),
        findsOneWidget,
      );
      expect(find.textContaining('失败原因：请求超时'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('download-task-retry-book:b-fail')),
        findsOneWidget,
      );

      shouldFail = false;
      await tester.tap(
        find.byKey(const ValueKey('download-task-retry-book:b-fail')),
      );
      await _waitFor(tester, () => batch.value.isCompleted);
      await tester.pumpAndSettle();

      expect(find.text('已完成'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('download-task-error-book:b-fail')),
        findsNothing,
      );
    },
  );

  testWidgets('漫剧整批取消后下一帧移除任务卡，等待清理时不再显示下载中', (tester) async {
    final engine = DramaDownloader(
      store: MemoryDramaDownloadStore(videoDirectory: root),
      resolve: (_) => Completer<Never>().future,
    );
    final manager = DownloadManager(
      dramaDownloader: engine,
      includeGlobalNovels: false,
    );
    final series = CachedDrama(
      id: 'manju1',
      title: '测试漫剧',
      kind: 'manju',
      cover: '',
      episodes: [
        for (var i = 0; i < 175; i++)
          Chapter(itemId: 'ep$i', title: '第$i集', volumeName: ''),
      ],
    );
    await engine.enqueue(drama: series, episodes: series.episodes);
    await tester.pumpWidget(
      MaterialApp(
        home: CachedLibraryPage(library: library, downloadManager: manager),
      ),
    );
    await tester.pump();
    expect(find.text('下载中'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('download-task-cancel-manju:manju1')),
    );
    await tester.pump();
    final stillVisible = find.text('测试漫剧').evaluate().isNotEmpty;
    await _waitFor(
      tester,
      () => find.textContaining('已取消《测试漫剧》下载').evaluate().isNotEmpty,
    );
    expect(stillVisible, isFalse);
    expect(engine.value, isEmpty);
  });

  Future<void> waitForCheck(WidgetTester tester) async {
    for (var i = 0; i < 100 && find.text('正在检测…').evaluate().isNotEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('长按缓存小说进入多选，全选包含漫画和小说，返回先退出选择', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    library.replace(
      CachedLibrarySnapshot([
        for (final id in ['a', 'b', 'c'])
          CachedContent(
            item: MediaItem(
              id: id,
              title: id,
              cover: '',
              author: '',
              badge: '',
              ep: '',
              kind: id == 'c' ? 'manga' : 'book',
            ),
            chapters: [Chapter(itemId: '1', title: '第一章', volumeName: '')],
            cachedIds: {'1'},
            bytes: 100,
          ),
      ]),
    );
    final coordinator = RootBackCoordinatorController();
    await tester.pumpWidget(
      MaterialApp(
        home: RootBackCoordinator(
          controller: coordinator,
          child: CachedLibraryPage(
            library: library,
            downloadManager: makeManager(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(coordinator.shouldYield(), isFalse);
    await tester.longPress(find.byKey(const ValueKey('cached-book:a:')));
    await tester.pumpAndSettle();
    expect(find.text('批量导出（1）'), findsOneWidget);
    expect(find.byTooltip('删除缓存'), findsNothing);
    await tester.tap(find.byKey(const Key('cache-select-all')));
    await tester.pumpAndSettle();
    expect(find.text('批量导出（3）'), findsOneWidget);
    await tester.tap(find.byKey(const Key('cache-batch-export')));
    await tester.pumpAndSettle();
    await waitForCheck(tester);
    expect(find.text('可导出 2 项 · 将跳过 1 项'), findsOneWidget);
    expect(find.text('开始导出（2 项）'), findsOneWidget);
    expect(find.text('漫画格式'), findsOneWidget);
    expect(find.text('小说格式'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cached-book:b:')));
    await tester.pumpAndSettle();
    expect(find.text('批量导出（2）'), findsOneWidget);
    expect(coordinator.shouldYield(), isTrue);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(coordinator.shouldYield(), isFalse);
    expect(find.byKey(const Key('cache-batch-export')), findsNothing);
    expect(find.text('导出'), findsNWidgets(3));
  });

  testWidgets('下载管理漫画和小说均有导出，小说默认选中已缓存章节', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    library.replace(
      CachedLibrarySnapshot([
        for (final kind in ['book', 'manga'])
          CachedContent(
            item: MediaItem(
              id: kind == 'book' ? 'missing:book:saved' : 'saved',
              title: '缓存测试',
              cover: '',
              author: '',
              badge: '',
              ep: '',
              kind: kind,
            ),
            chapters: [
              Chapter(itemId: 's1', title: '第一章', volumeName: ''),
              Chapter(itemId: 's2', title: '第二章', volumeName: ''),
            ],
            cachedIds: {'s2'},
            bytes: 128,
          ),
      ]),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: CachedLibraryPage(
          library: library,
          downloadManager: makeManager(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('导出'), findsNWidgets(2));
    await tester.tap(
      find.byKey(const ValueKey('export-cached-manga:saved:fanqie')),
    );
    await tester.pumpAndSettle();
    expect(find.text('漫画格式'), findsOneWidget);
    await waitForCheck(tester);
    expect(find.text('暂无可导出内容'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('export_start_button')))
          .onPressed,
      isNull,
    );
    expect(find.text('图片文件夹'), findsOneWidget);
    expect(find.text('TXT'), findsNothing);
    await tester.tap(find.text('ZIP'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('export-cached-book:missing:book:saved:')),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('export_format_epub')), findsOneWidget);
    expect(find.text('开始导出（1 章）'), findsOneWidget);
    await tester.tap(find.byKey(const Key('export_range_all')));
    await tester.pumpAndSettle();
    expect(find.text('无法确认最新目录，点击重试或选择已缓存'), findsOneWidget);
    expect(find.text('开始导出（1 章）'), findsOneWidget);
    expect(library.snapshot.entries, hasLength(2));
  });

  testWidgets(
    'cancel removes task and preserves existing cached browsing & clear',
    (tester) async {
      library.replace(
        CachedLibrarySnapshot([
          CachedContent(
            item: MediaItem(
              id: 'saved-1',
              title: '已缓存小说',
              cover: '',
              author: '',
              badge: '',
              ep: '',
              kind: 'book',
            ),
            chapters: [Chapter(itemId: 's1', title: '第一章', volumeName: '')],
            cachedIds: {'s1'},
            bytes: 128,
          ),
        ]),
      );
      final cache = MemoryChapterCache();
      final pending = Completer<String>();
      final batch = ChapterDownload(
        cache: cache,
        book: CachedBook(
          id: 'b-cancel',
          title: '取消测试小说',
          chapters: [Chapter(itemId: 'x0', title: '第一章', volumeName: '')],
        ),
        loader: (_) => pending.future,
      );
      addTearDown(() async {
        if (!pending.isCompleted) pending.complete(_okText('teardown'));
        await batch.cancelAndWait();
      });
      final changes = ValueNotifier<int>(0);
      batch.addListener(() => changes.value++);
      final tasks = [batch];
      unawaited(batch.start(startIndex: 0, count: 1, pin: true));

      final manager = makeManager(
        novelTasks: tasks,
        novelChanges: changes,
        onCancel: (_) async {
          await batch.cancelAndWait();
          tasks.clear();
          changes.value++;
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: CachedLibraryPage(library: library, downloadManager: manager),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('取消测试小说'), findsOneWidget);
      expect(find.text('已缓存小说'), findsAtLeastNWidgets(1));
      expect(find.text('清空全部缓存'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('download-task-cancel-book:b-cancel')),
      );
      pending.complete(_okText('ignored'));
      await tester.pumpAndSettle();

      expect(find.text('取消测试小说'), findsNothing);
      expect(find.textContaining('已取消《取消测试小说》下载'), findsOneWidget);
      // Cached content section and category browsing remain intact.
      expect(find.text('已缓存小说'), findsAtLeastNWidgets(1));
      expect(find.text('全部缓存 · 1 项 · 128 B'), findsOneWidget);
    },
  );

  testWidgets(
    'DetailPage shows immediate download feedback and jumps to download manager via SnackBar and sheet',
    (tester) async {
      _closeCacheOnTearDown(tester);
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      final cache = MemoryChapterCache();
      final pending = Completer<String>();
      addTearDown(() async {
        if (!pending.isCompleted) pending.complete(_okText('正文'));
        await WholeBookDownload.cancelAndClearAll();
      });
      final chapters = [
        Chapter(itemId: 'd1', title: '第一章', volumeName: ''),
        Chapter(itemId: 'd2', title: '第二章', volumeName: ''),
      ];
      final book = MediaItem(
        id: 'detail-jump',
        title: '详情跳转测试书',
        cover: '',
        author: '作者',
        badge: '',
        ep: '',
        kind: 'book',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: DetailPage(
            item: book,
            chapterCache: cache,
            readerStore: MemoryReaderStore(),
            detailLoader: (id, {String tab = '小说'}) async => {},
            directoryLoader: (id, {String tab = '小说'}) async => [chapters],
            chapterLoader: (_) => pending.future,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Trigger whole-book download.
      await tester.tap(find.byKey(const Key('detail_action_下载')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('detail_download_manager')), findsOneWidget);
      await tester.tap(find.byKey(const Key('detail_download_all')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('detail_download_confirm_submit')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // Immediate SnackBar feedback with jump action.
      expect(find.text('已开始下载，共 2章'), findsOneWidget);
      expect(find.text('查看进度'), findsOneWidget);

      // Tap SnackBar action to jump to CachedLibraryPage.
      await tester.tap(find.text('查看进度'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(CachedLibraryPage), findsOneWidget);
      expect(find.text('下载管理'), findsOneWidget);

      // Navigate back to DetailPage and verify sheet entry also jumps.
      Navigator.of(tester.element(find.byType(CachedLibraryPage))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();

      await tester.tap(find.byKey(const Key('detail_action_下载')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.textContaining('正在下载 0/2章'), findsOneWidget);
      await tester.tap(find.byKey(const Key('detail_download_manager')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(CachedLibraryPage), findsOneWidget);

      // Clean up running batch.
      pending.complete(_okText('正文'));
      await WholeBookDownload.cancelAndClearAll();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Comic, Drama, and Audio download sheets open unified download manager',
    (tester) async {
      _closeCacheOnTearDown(tester);
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      // 1. ComicDownloadSheet
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('sheet-comic'),
          home: Scaffold(
            body: ComicDownloadSheet(
              item: MediaItem(
                id: 'm1',
                title: '测试漫画',
                cover: '',
                author: '',
                badge: '',
                ep: '',
                kind: 'manga',
              ),
              chapters: [Chapter(itemId: 'mc1', title: '第1话', volumeName: '')],
              downloads: comicDownloads,
            ),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('comic-download-open-management')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(CachedLibraryPage), findsOneWidget);

      // 2. DramaDownloadSheet
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('sheet-drama'),
          home: Scaffold(
            body: DramaDownloadSheet(
              seriesId: 's1',
              title: '测试短剧',
              cover: '',
              episodes: [Chapter(itemId: 'e1', title: '第1集', volumeName: '')],
              store: library.videos,
              downloader: dramaDownloader,
            ),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('download-open-management')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(CachedLibraryPage), findsOneWidget);

      // 3. AudioOfflineSection
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('sheet-audio'),
          home: Scaffold(
            body: SingleChildScrollView(
              child: AudioOfflineSection(
                bookId: 'a1',
                title: '测试听书',
                cover: '',
                toneId: '0',
                chapters: [
                  Chapter(itemId: 'ac1', title: '第1章', volumeName: ''),
                ],
                downloader: audioDownloader,
                store: library.audio,
              ),
            ),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('audio_offline_open_management')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(CachedLibraryPage), findsOneWidget);
    },
  );
}

class _FakeChapterCache extends ChapterCacheStore {
  final MemoryChapterCache memory = MemoryChapterCache();

  @override
  Future<List<CachedBookSummary>> verifiedBooks() async => const [];

  @override
  Future<Set<String>> cachedChapterIds(String bookId) =>
      memory.cachedChapterIds(bookId);

  @override
  Future<void> clear({String? bookId}) async {
    changes.value++;
  }
}

class _FakeCachedLibrary extends CachedLibrary {
  _FakeCachedLibrary({
    required super.novels,
    required super.audio,
    required super.videos,
    required super.audioDownloader,
    required super.dramaDownloader,
    required super.comics,
  });

  CachedLibrarySnapshot snapshot = const CachedLibrarySnapshot([]);

  void replace(CachedLibrarySnapshot next) {
    snapshot = next;
    novels.changes.value++;
  }

  @override
  Future<CachedLibrarySnapshot> load() async => snapshot;

  @override
  Future<void> remove(CachedContent entry) async {
    replace(
      CachedLibrarySnapshot([
        for (final current in snapshot.entries)
          if (current.key != entry.key) current,
      ]),
    );
  }

  @override
  Future<void> clearAll() async {
    replace(const CachedLibrarySnapshot([]));
  }
}
