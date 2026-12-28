import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/audio_download_store.dart';
import 'package:fqapp/services/cached_library.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/comic_download_store.dart';
import 'package:fqapp/services/comic_downloads.dart';
import 'package:fqapp/services/drama_download_store.dart';
import 'package:fqapp/services/export_directory_preferences.dart';
import 'package:fqapp/services/media_export.dart';
import 'package:fqapp/services/media_file_check.dart';
import 'package:fqapp/widgets/book_export_dialog.dart';
import 'package:hive_ce/hive.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path/path.dart' as p;

import 'support/flutter_test_compat.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late CachedLibrary library;
  late ExportDirectorySelection destination;
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
  );
  // Short solid-colour and sine-wave samples generated with FFmpeg.
  final videoBytes = File('test/fixtures/export-video.mp4').readAsBytesSync();
  final audioBytes = File('test/fixtures/export-audio.m4a').readAsBytesSync();
  MediaItem item(String kind) => MediaItem(
    id: kind,
    title: '测试/$kind',
    kind: kind,
    author: '',
    cover: '',
    badge: '',
    ep: '',
  );
  Chapter chapter(String id) => Chapter(itemId: id, title: id, volumeName: '');

  setUp(() async {
    root = await Directory.systemTemp.createTemp('media-export-test');
    Hive.init(root.path);
    library = CachedLibrary(
      novels: ChapterCacheStore(),
      videos: HiveDramaDownloadStore(directoryResolver: () async => root),
      audio: HiveAudioDownloadStore(directoryResolver: () async => root),
      comics: ComicDownloads(
        store: ComicDownloadStore(directoryResolver: () async => root),
      ),
      videoKinds: () => {},
    );
    destination = ExportDirectorySelection(uri: p.join(root.path, 'out'));
  });
  tearDown(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });
  Future<MediaExportResult> run(
    MediaItem source, {
    CachedContent? cached,
    ComicExportFormat format = ComicExportFormat.cbz,
    bool Function()? stop,
  }) => MediaExporter(library, destination, format).export(
    (item: source, cached: cached),
    stopped: stop ?? () => false,
    progress: (_) {},
  );

  Future<void> addVideo(String kind) async {
    final first = chapter('${kind}1');
    final second = chapter('${kind}2');
    await library.videos.ensureCatalogue(
      CachedDrama(
        id: kind,
        kind: kind,
        title: kind,
        cover: '',
        episodes: [first, second],
      ),
    );
    for (final (index, ch) in [first, second].indexed) {
      final file = File(
        p.join((await library.videos.directory()).path, '${ch.itemId}.mp4'),
      );
      await file.writeAsBytes(videoBytes);
      await library.videos.saveEpisode(
        CachedEpisode(
          seriesId: kind,
          itemId: ch.itemId,
          title: ch.title,
          index: index,
          keyHex: index == 0 ? 'protected' : '',
          height: 720,
          variantName: '',
          bytes: videoBytes.length,
          filePath: file.path,
          cachedAt: 1,
        ),
      );
    }
  }

  for (final kind in ['video', 'manju']) {
    test('$kind 书架按剧集 ID 找到缓存，跳过受保护内容，重名不覆盖', () async {
      await addVideo(kind);
      final source = item(kind).copyWith(id: 'episode', seriesId: kind);
      final result = await run(source);
      expect(result.failures.single, contains('受保护'));
      expect(result.paths.single, endsWith('第0002集_${kind}2.mp4'));
      expect(await File(result.paths.single).readAsBytes(), videoBytes);
      final duplicate = await run(source);
      expect(duplicate.paths.single, endsWith(' (2).mp4'));
      expect(await File(result.paths.single).readAsBytes(), videoBytes);
      final entry = (await library.load()).entries.single;
      final next = await run(entry.item, cached: entry);
      expect(next.paths.single, isNot(result.paths.single));
      expect(await File(next.paths.single).readAsBytes(), videoBytes);
    });
  }

  test('旧书架用 video 保存的漫剧按剧集 ID 匹配，其他来源同名 ID 不混用', () async {
    await addVideo('manju');
    final legacy = item('video').copyWith(seriesId: 'manju');
    expect((await run(legacy)).paths.single, endsWith('第0002集_manju2.mp4'));
    expect((await run(legacy.copyWith(source: 'other'))).saved, isFalse);
  });

  test('听书书架导出全部音色，下载管理只导出所选音色', () async {
    for (final tone in ['a', 'b']) {
      final file = File(
        p.join((await library.audio.directory()).path, 'voice__$tone.m4a'),
      );
      await file.writeAsBytes(audioBytes);
      await library.audio.ensureBook(
        CachedAudioBook(
          bookId: 'audio',
          title: '音频',
          cover: '',
          toneId: tone,
          chapters: [chapter('one'), chapter('voice')],
        ),
      );
      await library.audio.saveChapter(
        CachedAudioChapter(
          bookId: 'audio',
          itemId: 'voice',
          toneId: tone,
          title: 'voice',
          index: 1,
          keyHex: '',
          bytes: audioBytes.length,
          filePath: file.path,
          cachedAt: 1,
        ),
      );
    }
    final result = await run(item('audio'));
    expect(result.paths, hasLength(2));
    final entry = (await library.load()).entries.firstWhere(
      (e) => e.toneId == 'b',
    );
    final one = await run(entry.item, cached: entry);
    expect(one.paths.single, contains('音色b_第0002章'));
    expect(await File(one.paths.single).readAsBytes(), audioBytes);
  });

  test('漫画打包按完整话和页码排序，可另存原图，不串书源', () async {
    final source = item('manga');
    final store = library.comics.store;
    await store.saveCatalogue(source, [chapter('x'), chapter('y')]);
    for (final id in ['x', 'y']) {
      final pages = await store.chapter(source, id);
      await pages.prepare(2, 'v');
      await pages.put(0, png);
      if (id == 'y') await pages.put(1, png);
    }
    for (final format in [ComicExportFormat.cbz, ComicExportFormat.zip]) {
      final result = await run(source, format: format);
      expect(result.failures, isEmpty);
      expect(result.paths.single, endsWith('.${format.name}'));
      final archive = ZipDecoder().decodeBytes(
        await File(result.paths.single).readAsBytes(),
        verify: true,
      );
      expect(archive.files.map((f) => f.name), [
        '第0002话/0001.png',
        '第0002话/0002.png',
      ]);
      expect(archive.files.first.content, png);
    }
    final images = await run(source, format: ComicExportFormat.images);
    expect(images.paths, hasLength(2));
    expect(p.basename(p.dirname(images.paths.first)), '测试_manga');
    expect(await File(images.paths.last).readAsBytes(), png);
    expect((await run(source.copyWith(source: 'other'))).saved, isFalse);
    expect((await run(source, stop: () => true)).saved, isFalse);
  });

  test('图片文件夹区分同名漫画，分享只传作品目录', () async {
    final store = library.comics.store;
    final names = <String>[];
    for (final id in ['one', 'two']) {
      final comic = item('manga').copyWith(id: id, title: '同名');
      await store.saveCatalogue(comic, [chapter('x')]);
      final pages = await store.chapter(comic, 'x');
      await pages.prepare(2, 'v');
      await pages.put(0, png);
      await pages.put(1, png);
      final images = await run(comic, format: ComicExportFormat.images);
      expect(images.paths, hasLength(2));
      final folder = MediaExporter.sharePaths(
        images.paths,
        folder: true,
      ).single;
      expect(images.paths.map(p.dirname).toSet(), {folder});
      expect(Directory(folder).listSync(), hasLength(2));
      names.add(p.basename(folder));
    }
    expect(names, ['同名', '同名 (2)']);
  });

  test('听书缺少目录时仍按原缓存序号命名', () async {
    final file = File(
      p.join((await library.audio.directory()).path, 'voice__a.m4a'),
    );
    await file.writeAsBytes(audioBytes);
    await library.audio.saveChapter(
      CachedAudioChapter(
        bookId: 'audio',
        itemId: 'voice',
        toneId: 'a',
        title: '第五十章',
        index: 49,
        keyHex: '',
        bytes: audioBytes.length,
        filePath: file.path,
        cachedAt: 1,
      ),
    );
    final result = await run(item('audio'));
    expect(result.paths.single, endsWith('第0050章_第五十章.m4a'));
  });

  test('拒绝空容器、截断文件和错误轨道', () async {
    final file = File(p.join(root.path, 'broken.mp4'));
    for (final bytes in [
      [0, 0, 0, 16, ...ascii.encode('ftypisom0000')],
      videoBytes.sublist(0, videoBytes.length - 1),
      audioBytes,
    ]) {
      await file.writeAsBytes(bytes);
      await expectLater(
        checkedMediaExtension(file, audio: false),
        throwsFormatException,
      );
    }
    await file.writeAsBytes([0, 0, 0, 16, ...ascii.encode('ftypM4A 0000')]);
    await expectLater(
      checkedMediaExtension(file, audio: true),
      throwsFormatException,
    );
  });

  test('预检不写文件，区分整部受保护、部分可用，导出时重验', () async {
    await addVideo('video');
    final both = (await library.load()).entries.single;
    final exporter = MediaExporter(library, destination, ComicExportFormat.cbz);
    final onlyProtected = CachedContent(
      item: both.item,
      chapters: both.chapters,
      cachedIds: {'video1'},
      bytes: videoBytes.length,
    );
    final blocked = await exporter.inspect((
      item: both.item,
      cached: onlyProtected,
    ), stopped: () => false);
    expect(blocked.canExport, isFalse);
    expect(blocked.protected, 1);
    final check = await exporter.inspect((
      item: both.item,
      cached: null,
    ), stopped: () => false);
    expect(check.available, 1);
    expect(check.protected, 1);
    expect(Directory(destination.uri!).existsSync(), isFalse);
    final file = File((await library.videos.episode('video2'))!.filePath);
    await file.writeAsBytes([
      ...videoBytes.take(16),
      ...List.filled(videoBytes.length - 16, 0),
    ]);
    final result = await run(both.item, cached: both);
    expect(result.saved, isFalse);
    expect(result.failures.last, contains('损坏'));
    expect(Directory(destination.uri!).existsSync(), isFalse);
  });

  testWidgets('macOS 媒体批次需要用户选择目录，取消选取不能开始保存', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    try {
      SharedPreferences.setMockInitialValues({});
      final prefs = ExportDirectoryPreferences.instance;
      prefs.resetForTest();
      addTearDown(prefs.resetForTest);
      await prefs.setCustomDirectory(uri: '/old', displayPath: '/old');
      late CachedContent entry;
      await tester.runAsync(() async {
        await addVideo('video');
        entry = (await library.load()).entries.single;
      });
      var calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showBatchBookExportFlow(
                  context,
                  books: const [],
                  library: library,
                  media: [(item: entry.item, cached: entry)],
                  hooks: BookExportFlowHooks(
                    directoryPicker: () async =>
                        ++calls == 1 ? null : destination,
                  ),
                ),
                child: const Text('导出'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('导出'));
      await tester.pumpAndSettle();
      for (
        var i = 0;
        i < 150 && find.text('正在检测…').evaluate().isNotEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 30));
      }
      final start = find.byKey(const Key('export_start_button'));
      expect(find.text('请为本次导出选择一个可写文件夹'), findsOneWidget);
      expect(tester.widget<FilledButton>(start).onPressed, isNull);
      for (var n = 0; n < 2; n++) {
        await tester.tap(find.byKey(const Key('export_pick_directory')));
        await tester.pumpAndSettle();
        expect(
          tester.widget<FilledButton>(start).onPressed,
          n == 0 ? isNull : isNotNull,
        );
      }
      expect(prefs.value.uri, '/old');
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('跨类型导出队列在无缓存和部分失败后继续，并显示各项结果', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = ExportDirectoryPreferences.instance;
    prefs.resetForTest();
    addTearDown(prefs.resetForTest);
    await prefs.setCustomDirectory(
      uri: destination.uri!,
      displayPath: destination.uri!,
    );
    late List<CachedContent> entries;
    await tester.runAsync(() async {
      await addVideo('video');
      await addVideo('manju');
      final comic = item('manga');
      await library.comics.store.saveCatalogue(comic, [chapter('x')]);
      final pages = await library.comics.store.chapter(comic, 'x');
      await pages.prepare(1, 'v');
      await pages.put(0, png);
      entries = (await library.load()).entries;
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showBatchBookExportFlow(
                context,
                books: const [],
                library: library,
                media: [
                  (
                    item: item('audio'),
                    cached: CachedContent(
                      item: item('audio'),
                      chapters: const [],
                      cachedIds: const {},
                      bytes: 0,
                    ),
                  ),
                  for (final entry in entries)
                    (item: entry.item, cached: entry),
                ],
              ),
              child: const Text('导出'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('导出'));
    await tester.pumpAndSettle();
    for (var i = 0; i < 300 && find.text('正在检测…').evaluate().isNotEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 30));
    }
    expect(find.text('可导出 3 项 · 将跳过 1 项'), findsOneWidget);
    expect(find.text('2 集受保护，将自动跳过'), findsOneWidget);
    await tester.tap(find.text('明细'));
    await tester.pumpAndSettle();
    expect(find.textContaining('暂无完整缓存'), findsOneWidget);
    expect(find.textContaining('可导出 1 集 · 受保护 1 集'), findsNWidgets(2));
    await tester.tap(find.byKey(const Key('export_start_button')));
    for (var i = 0; i < 200 && find.text('批量导出完成').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('成功 1 项 · 部分完成 2 项 · 失败 0 项 · 已跳过 1 项'), findsOneWidget);
    final names = Directory(
      destination.uri!,
    ).listSync().map((f) => p.extension(f.path));
    expect(names, unorderedEquals(['.mp4', '.mp4', '.cbz']));
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
  });
}
