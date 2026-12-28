import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/drama_download_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/native_player.dart';
import 'package:fqapp/services/ai_reading/ai_settings.dart';
import 'package:fqapp/services/reader_ai_features.dart';
import 'package:fqapp/services/reader_characters.dart';
import 'package:fqapp/services/reader_content_config.dart';
import 'package:fqapp/services/reader_highlight_rules.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/reader_style_store.dart';

Directory? _readerPortDirectory;
final _readerPortBoxes = <Box<dynamic>>[];
bool _readerPortCleanupRegistered = false;

/// The port loads real assets and configuration files before laying out text.
/// Keep that I/O outside the widget fake clock and its files outside user data.
Future<void> pumpReaderWidget(WidgetTester tester, Widget widget) async {
  await prepareReaderPortTestConfiguration(tester);
  await tester.pumpWidget(widget);
  final loading = Stopwatch()..start();
  // Default preferences can be identical before and after configuration load.
  // Wait for the actual ready state, independently of pending chapter content.
  while (tester
      .stateList(find.byType(ReaderPage))
      .any((state) => !((state as dynamic).debugPreferencesReady as bool))) {
    if (loading.elapsed > const Duration(seconds: 10)) {
      throw StateError('Reader configuration did not finish initializing');
    }
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
  }
}

Future<void> prepareReaderPortTestConfiguration(WidgetTester tester) async {
  if (!_readerPortCleanupRegistered) {
    _readerPortCleanupRegistered = true;
    addTearDown(() async {
      try {
        // ReaderPage.dispose can queue a final save after the last assertion.
        // Drain it before binding.postTest discards this test's fake zone.
        await tester.pumpWidget(const SizedBox.shrink());
        await pumpReaderAndSettle(tester);
        // Stream listeners opened by ReaderPage belong to this widget zone.
        // Close them while it can still run, before postTest discards it.
        await completeReaderIo(tester, () async {
          await ChapterCacheStore.instance.drainWritesForTesting();
          await Hive.close();
        });
      } finally {
        _readerPortCleanupRegistered = false;
      }
    });
  }
  await completeReaderIo(tester, _prepareReaderPortTestConfiguration);
}

/// Complete real file I/O while also advancing callbacks in the widget zone.
/// Closing Hive can wait on stream events created by the reader in that zone.
Future<void> completeReaderIo(
  WidgetTester tester,
  Future<void> Function() operation,
) async {
  await tester.runAsync(() async {
    // A previous reader can have queued style writes in the fake zone. Keep
    // that zone moving while configuration performs real file I/O, otherwise
    // saveForBook waits forever on the previous write's continuation.
    var complete = false;
    Object? error;
    StackTrace? stack;
    final setup = operation().then<void>(
      (_) {
        complete = true;
      },
      onError: (Object value, StackTrace trace) {
        error = value;
        stack = trace;
        complete = true;
      },
    );
    final loading = Stopwatch()..start();
    while (!complete) {
      if (loading.elapsed > const Duration(seconds: 10)) {
        throw StateError('Reader test configuration did not finish loading');
      }
      await tester.pump();
      await Future<void>.delayed(Duration.zero);
    }
    await setup;
    if (error != null) Error.throwWithStackTrace(error!, stack!);
    await tester.pump();
  });
}

Future<void> _prepareReaderPortTestConfiguration() async {
  _readerPortDirectory ??= await Directory.systemTemp.createTemp(
    'fqapp-reader-port-test-',
  );
  if ((Hive as dynamic).homePath == null) {
    Hive.init(_readerPortDirectory!.path);
  }
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'),
    (call) async => switch (call.method) {
      'getApplicationSupportDirectory' ||
      'getApplicationDocumentsDirectory' ||
      'getTemporaryDirectory' => _readerPortDirectory!.path,
      _ => null,
    },
  );
  if ((await getApplicationSupportDirectory()).path !=
      _readerPortDirectory!.path) {
    throw StateError(
      'Reader test path provider did not use its temporary root',
    );
  }
  // ImportedBookStore also retains its initialization Future across readers.
  // Create its temporary root in the real zone before a widget can load it.
  await ImportedBookStore.instance.books();
  messenger.setMockMethodCallHandler(
    const MethodChannel('fqapp/reader-characters'),
    (call) async => call.method == 'loadMarks' ? <String, dynamic>{} : null,
  );
  for (final name in [
    'bookCharacterProfiles',
    'bookCharacters',
    AiSettingsStore.boxName,
  ]) {
    if (!Hive.isBoxOpen(name)) {
      _readerPortBoxes.add(
        await Hive.openBox<dynamic>(name, bytes: Uint8List(0)),
      );
    }
  }
  await AiSettingsStore.instance.init();
  await ReaderContentConfig.load();
  final styles = ReaderStyleStore.instance;
  await styles.load();
  await styles.saveForBook(
    'reader-test-default-style',
    await ReaderPreferences.load(),
  );
  await ReaderHighlightRuleStore.instance.load();
  await ReaderCharacterStore.instance.load();
  await ReaderAiFeaturesStore.instance.load();
}

Future<int> pumpReaderAndSettle(
  WidgetTester tester, [
  Duration duration = const Duration(milliseconds: 100),
  EnginePhase phase = EnginePhase.sendSemanticsUpdate,
  Duration timeout = const Duration(minutes: 10),
]) => TestAsyncUtils.guard<int>(() async {
  final endTime = tester.binding.clock.fromNowBy(timeout);
  var count = 0;
  do {
    if (tester.binding.clock.now().isAfter(endTime)) {
      throw FlutterError('pumpReaderAndSettle timed out');
    }
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(duration, phase);
    count++;
  } while (tester.binding.hasScheduledFrame);
  // Finish persistence before this test's fake zone is discarded. A pending
  // style write must not leave the singleton waiting on an abandoned zone in
  // the next test, even when the write does not schedule a frame.
  await completeReaderIo(tester, () async {
    // ReaderPage saves shared preferences before queuing its style snapshot.
    await ReaderPreferences.load();
    await ReaderStyleStore.instance.drainWritesForTesting();
    await AiSettingsStore.instance.drainWritesForTesting();
  });
  return count;
});

Future<void> disposeReaderPortTestConfiguration() async {
  final directory = _readerPortDirectory;
  if (directory == null) return;
  for (final box in _readerPortBoxes) {
    if (box.isOpen) await box.close();
  }
  _readerPortBoxes.clear();
  _readerPortDirectory = null;
  final tempPath = await Directory.systemTemp.resolveSymbolicLinks();
  final path = await directory.resolveSymbolicLinks();
  if (!path.startsWith(
    '$tempPath${Platform.pathSeparator}fqapp-reader-port-test-',
  )) {
    throw StateError('Reader test directory is outside the temporary root');
  }
  await directory.delete(recursive: true);
}

/// Fixtures that assert the legacy single-chapter list explicitly opt into
/// direct switching. Joined-reader tests use normal preferences and defaults.
void setSingleChapterPrefs(Map<String, Object> values) =>
    SharedPreferences.setMockInitialValues({
      'reader_scroll_chapter_mode': 'replace',
      ...values,
    });

class MemoryReaderStore implements ReaderStore {
  Map<String, dynamic>? entry;
  double seconds = 0;
  MemoryReaderStore({this.entry});

  @override
  Future<Map<String, dynamic>?> historyEntry(String id) async => entry;

  @override
  Future<void> addHistory(Map<String, dynamic> value) async =>
      entry = Map<String, dynamic>.from(value);

  @override
  Future<void> updateProgress(
    String id,
    int episode,
    double progress, {
    String? chapterId,
    double? position,
    double? maxScroll,
  }) async {
    entry = {
      ...?entry,
      'id': id,
      'episode': episode,
      'progress': progress,
      'chapterId': ?chapterId,
      'position': ?position,
      'maxScroll': ?maxScroll,
    };
  }

  @override
  Future<void> accumulateReadTime(
    String bookId,
    String kind,
    double seconds, {
    DateTime? at,
  }) async => this.seconds += seconds;

  /// 已看集（按剧集/视频 id）。
  final Map<String, Set<String>> watched = {};

  @override
  Future<Set<String>> watchedEpisodeIds(String id) async =>
      watched[id]?.toSet() ?? <String>{};

  @override
  Future<void> markEpisodeWatched(
    String id,
    Iterable<String> episodeIds,
  ) async {
    (watched[id] ??= <String>{}).addAll(episodeIds);
  }

  @override
  Future<void> forgetWatchedEpisodes(String id) async => watched.remove(id);
}

class MemoryChapterCache implements ChapterCache {
  MemoryChapterCache({this.chapterCapacity = 500});

  final Map<String, Map<String, String>> content = {};
  final Map<String, CachedBook> catalogs = {};

  /// Chapter ids written with `pinned: true`, per book: what a real store keeps
  /// outside its automatic-cache budget.
  final Map<String, Set<String>> pinned = {};

  @override
  final int chapterCapacity;

  @override
  Future<String?> read({
    required String bookId,
    required String chapterId,
  }) async => content[bookId]?[chapterId];

  @override
  Future<void> write({
    required String bookId,
    required String chapterId,
    required String title,
    required String text,
    bool pinned = false,
  }) async {
    (content[bookId] ??= {})[chapterId] = text;
    if (pinned || this.pinned[bookId]?.contains(chapterId) == true) {
      (this.pinned[bookId] ??= <String>{}).add(chapterId);
    }
  }

  @override
  Future<void> saveBook(CachedBook book) async => catalogs[book.id] = book;

  @override
  Future<Set<String>> cachedChapterIds(String bookId) async =>
      content[bookId]?.keys.toSet() ?? {};

  @override
  Future<CachedBook?> savedCatalogue(String bookId) async => catalogs[bookId];

  @override
  Future<CachedBook?> cachedBook(String bookId) async {
    final chapters = content[bookId];
    if (chapters == null || chapters.isEmpty) return null;
    // 目录没存过时按缓存章节重建，与真实 store 的兜底规则一致。
    return catalogs[bookId] ??
        CachedBook(
          id: bookId,
          title: bookId,
          chapters: [
            for (final id in chapters.keys)
              Chapter(itemId: id, title: '', volumeName: ''),
          ],
        );
  }
}

class MemoryDramaDownloadStore implements DramaDownloadStore {
  MemoryDramaDownloadStore({this.videoDirectory});

  /// 下载文件根目录（测试用临时目录；缺省时现建临时目录）。
  final Directory? videoDirectory;
  final Map<String, CachedEpisode> _episodes = {};
  final Map<String, CachedDrama> _dramas = {};

  @override
  bool get isReady => true;

  @override
  final ValueNotifier<int> changes = ValueNotifier(0);

  void touch() => changes.value++;

  @override
  Future<void> ensureCatalogue(CachedDrama drama) async {
    if (drama.id.isEmpty || drama.episodes.isEmpty) return;
    _dramas[drama.id] = drama;
    touch();
  }

  @override
  Future<void> saveEpisode(CachedEpisode episode) async {
    if (episode.seriesId.isEmpty || episode.itemId.isEmpty) return;
    _episodes[episode.itemId] = episode;
    touch();
  }

  @override
  Future<bool> isDownloaded(String itemId) async =>
      _episodes.containsKey(itemId);

  @override
  Future<CachedEpisode?> episode(String itemId) async => _episodes[itemId];

  @override
  Future<bool> hasCatalogue(String seriesId) async =>
      _dramas.containsKey(seriesId);

  @override
  Future<List<CachedDramaSummary>> dramas() async {
    final bySeries = <String, List<CachedEpisode>>{};
    for (final episode in _episodes.values) {
      (bySeries[episode.seriesId] ??= []).add(episode);
    }
    final summaries = <CachedDramaSummary>[];
    for (final entry in bySeries.entries) {
      final drama =
          _dramas[entry.key] ??
          CachedDrama(
            id: entry.key,
            title: entry.key,
            cover: '',
            episodes: [
              for (final episode in entry.value)
                Chapter(
                  itemId: episode.itemId,
                  title: episode.title,
                  volumeName: '',
                ),
            ],
          );
      entry.value.sort((a, b) => a.index.compareTo(b.index));
      summaries.add(CachedDramaSummary(drama, entry.value));
    }
    return summaries;
  }

  @override
  Future<int> totalBytes() async =>
      _episodes.values.fold<int>(0, (sum, episode) => sum + episode.bytes);

  @override
  Future<void> removeEpisode(String itemId) async {
    final episode = _episodes.remove(itemId);
    final directory = videoDirectory;
    if (episode != null && directory != null) {
      final file = File(episode.filePath);
      if (file.existsSync()) {
        final parent = file.parent.resolveSymbolicLinksSync();
        final root = directory.resolveSymbolicLinksSync();
        if (parent == root) await file.delete();
      }
    }
    touch();
  }

  @override
  Future<void> removeDrama(String seriesId) async {
    _dramas.remove(seriesId);
    _episodes.removeWhere((_, episode) => episode.seriesId == seriesId);
    touch();
  }

  @override
  Future<Directory> directory() async {
    final existing = videoDirectory;
    if (existing != null) return existing;
    return Directory.systemTemp.createTemp('fqapp-drama-download-');
  }
}

class FakeNativePlayer extends NativePlayer {
  int width;
  int height;

  FakeNativePlayer({
    this.width = 1920,
    this.height = 1080,
    // 传 [Duration.zero] 模拟「create 完成时还不知道时长」：之后用
    // [emitDuration] 补发 `duration` 事件。
    this.totalDuration = const Duration(minutes: 2),
  });

  final calls = <String>[];

  /// create 收到的 keyHex（按序）：用来断言「档位的 key」而非主地址的
  /// key 被传进播放器。
  final createdKeys = <String>[];

  /// create 收到的起播位置（毫秒，按序）：原生把它当初始播放位置。
  final createdStartMs = <int>[];
  Duration currentPosition = const Duration(seconds: 20);
  Duration totalDuration;
  bool isPlaying = false;
  bool playbackRequested = false;
  bool isBuffering = false;
  bool disposed = false;
  double rate = 1;
  @override
  double volume = 1;
  final positions = StreamController<Duration>.broadcast(sync: true);
  final durations = StreamController<Duration>.broadcast(sync: true);
  final playingEvents = StreamController<bool>.broadcast(sync: true);
  final playWhenReadyEvents = StreamController<bool>.broadcast(sync: true);
  final completedEvents = StreamController<bool>.broadcast(sync: true);
  final bufferingEvents = StreamController<bool>.broadcast(sync: true);
  final errors = StreamController<Object>.broadcast(sync: true);
  final videoSizes = StreamController<Size>.broadcast(sync: true);

  @override
  bool get isCreated => !disposed;
  @override
  int? get textureId => 1;
  @override
  Duration get position => currentPosition;
  @override
  Duration get duration => totalDuration;
  @override
  bool get playing => isPlaying;
  @override
  bool get playWhenReady => playbackRequested;
  @override
  bool get completed => false;
  @override
  bool get buffering => isBuffering;
  @override
  bool get firstFrameRendered => true;
  @override
  int get videoWidth => width;
  @override
  int get videoHeight => height;
  @override
  Stream<Duration> get positionStream => positions.stream;
  @override
  Stream<Duration> get durationStream => durations.stream;
  @override
  Stream<bool> get playingStream => playingEvents.stream;
  @override
  Stream<bool> get playWhenReadyStream => playWhenReadyEvents.stream;
  @override
  Stream<bool> get completedStream => completedEvents.stream;
  @override
  Stream<bool> get bufferingStream => bufferingEvents.stream;
  @override
  Stream<Size> get videoSizeStream => videoSizes.stream;
  @override
  Stream<Object> get errorStream => errors.stream;

  void emitVideoSize(int width, int height) {
    this.width = width;
    this.height = height;
    videoSizes.add(Size(width.toDouble(), height.toDouble()));
  }

  @override
  Future<int> create(String cdnUrl, String keyHex, {int? startMs}) async {
    calls.add('create:$cdnUrl');
    createdKeys.add(keyHex);
    // 与生产一致：只有正数才下发 startPositionMs，0 等同于从头播。
    if (startMs != null && startMs > 0) {
      createdStartMs.add(startMs);
      // 原生在 prepare() 之前就定位到这个位置，等效于「起手即此处」。
      currentPosition = Duration(milliseconds: startMs);
    }
    return 1;
  }

  @override
  Future<void> play() async {
    calls.add('play');
    playbackRequested = true;
    playWhenReadyEvents.add(true);
    isPlaying = true;
    playingEvents.add(true);
  }

  @override
  Future<void> pause() async {
    calls.add('pause');
    playbackRequested = false;
    playWhenReadyEvents.add(false);
    isPlaying = false;
    playingEvents.add(false);
  }

  @override
  Future<void> seek(Duration position) async {
    calls.add('seek:${position.inSeconds}');
    currentPosition = position;
    positions.add(position);
  }

  @override
  Future<void> setRate(double rate) async {
    calls.add('rate:$rate');
    this.rate = rate;
  }

  @override
  Future<void> setVolume(double volume) async {
    calls.add('volume:$volume');
    this.volume = volume;
  }

  @override
  Future<void> dispose() async {
    if (disposed) return;
    disposed = true;
    await Future.wait([
      positions.close(),
      durations.close(),
      playingEvents.close(),
      playWhenReadyEvents.close(),
      completedEvents.close(),
      bufferingEvents.close(),
      errors.close(),
      videoSizes.close(),
    ]);
    await super.dispose();
  }
}
