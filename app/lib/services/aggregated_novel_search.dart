import 'dart:async';
import 'dart:collection';

import '../models/legado_book_source.dart';
import '../models/media_item.dart';
import '../services/api_client.dart';
import '../services/backend_transport.dart';
import '../services/legado_book_service.dart';
import '../services/legado_source_store.dart';
import '../services/plugin_manager.dart';
import '../pages/search_shuqi.dart';

enum AggregatedNovelSourceKind {
  officialPlugin,
  shuqi,
  legado,
  thirdPartyPlugin,
}

enum AggregatedNovelExactMatchField {
  title('书名精确匹配'),
  author('作者精确匹配');

  const AggregatedNovelExactMatchField(this.label);

  final String label;
}

typedef AggregatedPluginCatalogLoader =
    Future<List<InstalledPlugin>> Function();
typedef AggregatedLegadoCatalogLoader =
    Future<List<LegadoBookSource>> Function();
typedef AggregatedPluginSearchLoader =
    Future<List<PluginDiscoverItem>> Function(
      InstalledPlugin plugin,
      String query,
    );
typedef AggregatedLegadoSearchLoader =
    Future<List<LegadoBookItem>> Function(
      LegadoBookSource source,
      String query,
    );
typedef AggregatedCancellableShuqiSearchLoader =
    Future<Map<String, dynamic>> Function(String query, BackendRequest request);

class AggregatedNovelSearchEntry {
  const AggregatedNovelSearchEntry._({
    required this.kind,
    required this.sourceId,
    required this.sourceLabel,
    required this.title,
    required this.author,
    required this.category,
    required this.intro,
    required this.latestChapter,
    required this.coverUrl,
    this.plugin,
    this.pluginBook,
    this.mediaItem,
    this.legadoSource,
    this.legadoBook,
  });

  factory AggregatedNovelSearchEntry.fromLegado({
    required LegadoBookSource source,
    required LegadoBookItem book,
  }) => AggregatedNovelSearchEntry._(
    kind: AggregatedNovelSourceKind.legado,
    sourceId: source.sourceKey,
    sourceLabel: source.bookSourceName,
    title: book.name,
    author: book.author,
    category: book.kind,
    intro: book.intro,
    latestChapter: book.lastChapter,
    coverUrl: book.coverUrl,
    legadoSource: source,
    legadoBook: book,
  );

  final AggregatedNovelSourceKind kind;
  final String sourceId;
  final String sourceLabel;
  final String title;
  final String author;
  final String category;
  final String intro;
  final String latestChapter;
  final String coverUrl;
  final InstalledPlugin? plugin;
  final PluginDiscoverItem? pluginBook;
  final MediaItem? mediaItem;
  final LegadoBookSource? legadoSource;
  final LegadoBookItem? legadoBook;

  /// Provider-local ID retained when results are shown in a cross-source
  /// candidate group. Legado's URL is its upstream book identity.
  String get candidateId {
    if (pluginBook case final book?) return book.bookId;
    if (legadoBook case final book?) return book.bookUrl;
    if (mediaItem case final item?) return item.id;
    return identityKey;
  }

  /// IDs are only unique inside their provider. Keep the provider in this key
  /// so an official, Shuqi, Legado and third-party book may share an upstream
  /// ID without one result hiding another.
  String get identityKey {
    if (plugin != null && pluginBook != null) {
      return 'plugin:${plugin!.id}:${pluginBook!.bookId.trim()}';
    }
    if (legadoSource != null && legadoBook != null) {
      return 'legado:${legadoSource!.sourceKey}:${legadoBook!.bookUrl.trim()}';
    }
    final item = mediaItem;
    if (item != null) return 'shuqi:${item.kind}:${item.id.trim()}';
    return '$sourceId:$title:$author';
  }

  AggregatedNovelExactMatchField? exactMatchField(String query) {
    final normalizedQuery = _exactText(query);
    if (normalizedQuery.isEmpty) return null;
    if (_exactText(title) == normalizedQuery) {
      return AggregatedNovelExactMatchField.title;
    }
    if (_exactText(author) == normalizedQuery) {
      return AggregatedNovelExactMatchField.author;
    }
    return null;
  }

  /// Title matches rank ahead of author matches when both are exact.
  int exactMatchRank(String query) => switch (exactMatchField(query)) {
    AggregatedNovelExactMatchField.title => 0,
    AggregatedNovelExactMatchField.author => 1,
    null => 2,
  };

  bool isExactTitleMatch(String query) =>
      exactMatchField(query) == AggregatedNovelExactMatchField.title;
}

class AggregatedNovelSearchFailure {
  const AggregatedNovelSearchFailure({
    required this.sourceLabel,
    required this.message,
  });

  final String sourceLabel;
  final String message;

  @override
  String toString() => '$sourceLabel：$message';
}

class AggregatedNovelSearchResponse {
  const AggregatedNovelSearchResponse({
    required this.entries,
    required this.failures,
  });

  final List<AggregatedNovelSearchEntry> entries;
  final List<AggregatedNovelSearchFailure> failures;
}

/// Results with the same normalized title and non-empty author are presented
/// together. Every [candidate] stays source-scoped and keeps its own provider
/// ID, so edition choices remain visible and independently openable.
class AggregatedNovelSearchCandidateGroup {
  const AggregatedNovelSearchCandidateGroup({
    required this.title,
    required this.author,
    required this.candidates,
  });

  final String title;
  final String author;
  final List<AggregatedNovelSearchEntry> candidates;
}

List<AggregatedNovelSearchCandidateGroup> groupNovelSearchCandidates(
  Iterable<AggregatedNovelSearchEntry> entries,
) {
  final groups = <String, List<AggregatedNovelSearchEntry>>{};
  for (final entry in entries) {
    final title = _groupText(entry.title);
    final author = _groupText(entry.author);
    // Missing authors are weak evidence: keep those books separate to avoid
    // merging same-titled editions from unrelated works.
    final key = title.isEmpty || author.isEmpty
        ? 'identity:${entry.identityKey}'
        : 'title:${title.length}:$title|author:${author.length}:$author';
    groups.putIfAbsent(key, () => []).add(entry);
  }
  return List.unmodifiable([
    for (final candidates in groups.values)
      AggregatedNovelSearchCandidateGroup(
        title: candidates.first.title,
        author: candidates.first.author,
        candidates: List.unmodifiable(candidates),
      ),
  ]);
}

/// Cancels queued source calls and the in-flight Shuqi backend request. Legado
/// and plugin loaders do not expose transport handles here; generation checks
/// prevent their late completions from publishing into a newer query.
class AggregatedNovelSearchCancellation {
  /// The one Shuqi transport request owned by this aggregate query.
  final BackendRequest shuqiRequest = BackendRequest();
  final Completer<void> _cancelledSignal = Completer<void>();
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  Future<void> get whenCancelled => _cancelledSignal.future;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _cancelledSignal.complete();
    shuqiRequest.cancel();
  }
}

class AggregatedNovelSearchService {
  AggregatedNovelSearchService({
    AggregatedPluginCatalogLoader? pluginCatalogLoader,
    AggregatedLegadoCatalogLoader? legadoCatalogLoader,
    ShuqiSearchLoader? shuqiSearchLoader,
    AggregatedCancellableShuqiSearchLoader? cancellableShuqiSearchLoader,
    AggregatedPluginSearchLoader? pluginSearchLoader,
    AggregatedLegadoSearchLoader? legadoSearchLoader,
    this.maxConcurrentSources = 4,
    this.sourceTimeout = const Duration(seconds: 15),
  }) : _pluginCatalogLoader = pluginCatalogLoader ?? _loadPlugins,
       _legadoCatalogLoader = legadoCatalogLoader ?? _loadLegadoSources,
       _shuqiSearchLoader = shuqiSearchLoader ?? ApiClient.instance.shuqiSearch,
       _cancellableShuqiSearchLoader =
           cancellableShuqiSearchLoader ??
           (shuqiSearchLoader == null ? _defaultCancellableShuqiSearch : null),
       _pluginSearchLoader =
           pluginSearchLoader ?? PluginManager.instance.search,
       _legadoSearchLoader =
           legadoSearchLoader ?? LegadoBookService.instance.search {
    if (maxConcurrentSources < 1) {
      throw ArgumentError.value(
        maxConcurrentSources,
        'maxConcurrentSources',
        'must be at least 1',
      );
    }
  }

  final AggregatedPluginCatalogLoader _pluginCatalogLoader;
  final AggregatedLegadoCatalogLoader _legadoCatalogLoader;
  final ShuqiSearchLoader _shuqiSearchLoader;
  final AggregatedCancellableShuqiSearchLoader? _cancellableShuqiSearchLoader;
  final AggregatedPluginSearchLoader _pluginSearchLoader;
  final AggregatedLegadoSearchLoader _legadoSearchLoader;
  final int maxConcurrentSources;
  final Duration sourceTimeout;

  static final _SourcePermitPool _defaultSourcePermitPool = _SourcePermitPool(
    4,
  );
  late final _SourcePermitPool _sourcePermitPool = maxConcurrentSources == 4
      ? _defaultSourcePermitPool
      : _SourcePermitPool(maxConcurrentSources);

  /// Number of provider futures still running, including calls whose caller
  /// already timed out or cancelled. Exposed for deterministic regression tests.
  int get activeProviderRequests => _sourcePermitPool.activeRequests;

  /// Number of provider calls waiting for actual service-wide capacity.
  int get queuedProviderRequests => _sourcePermitPool.queuedRequests;

  static Future<List<InstalledPlugin>> _loadPlugins() async {
    await PluginManager.instance.init();
    return PluginManager.instance.plugins;
  }

  static Future<List<LegadoBookSource>> _loadLegadoSources() async {
    await LegadoSourceStore.instance.init();
    return LegadoSourceStore.instance.enabledSources;
  }

  static Future<Map<String, dynamic>> _defaultCancellableShuqiSearch(
    String query,
    BackendRequest request,
  ) => ApiClient.instance.shuqiSearch(query, request: request);

  Future<AggregatedNovelSearchResponse> search(
    String rawQuery, {
    AggregatedNovelSearchCancellation? cancellation,
  }) async {
    final query = rawQuery.trim();
    if (query.isEmpty || cancellation?.isCancelled == true) {
      return const AggregatedNovelSearchResponse(entries: [], failures: []);
    }

    final failures = <AggregatedNovelSearchFailure>[];
    final shuqiRequest = cancellation?.shuqiRequest ?? BackendRequest();
    final catalogsFuture = Future.wait([
      _loadCatalog(_pluginCatalogLoader, '插件书源', failures),
      _loadCatalog(_legadoCatalogLoader, 'Legado 书源', failures),
    ]);
    final catalogs = cancellation == null
        ? await catalogsFuture
        : await Future.any<List<Object?>?>([
            catalogsFuture.then((value) => value),
            cancellation.whenCancelled.then((_) => null),
          ]);
    if (catalogs == null || cancellation?.isCancelled == true) {
      return AggregatedNovelSearchResponse(
        entries: const [],
        failures: List.unmodifiable(failures),
      );
    }

    final plugins = catalogs[0] as List<InstalledPlugin>;
    final legadoSources = catalogs[1] as List<LegadoBookSource>;
    final tasks = <_SourceTask>[];

    final searchablePlugins = plugins
        .where(
          (source) =>
              source.enabled && !source.isRevoked && source.supportsSearch,
        )
        .toList(growable: false);
    void addPluginTask(
      InstalledPlugin plugin,
      AggregatedNovelSourceKind kind,
      String sourceLabel,
    ) {
      tasks.add(
        _SourceTask(sourceLabel, () async {
          final books = await _pluginSearchLoader(plugin, query);
          return [
            for (final book in books)
              if (book.bookId.trim().isNotEmpty)
                AggregatedNovelSearchEntry._(
                  kind: kind,
                  sourceId: plugin.id,
                  sourceLabel: sourceLabel,
                  title: book.title,
                  author: book.author,
                  category: book.category,
                  intro: book.intro,
                  latestChapter: book.latestChapter,
                  coverUrl: book.coverUrl,
                  plugin: plugin,
                  pluginBook: book,
                ),
          ];
        }),
      );
    }

    for (final plugin in searchablePlugins.where(
      (source) => source.isOfficial,
    )) {
      addPluginTask(
        plugin,
        AggregatedNovelSourceKind.officialPlugin,
        '${plugin.name} · 官方',
      );
    }

    tasks.add(
      _SourceTask('书旗', () async {
        final items = _cancellableShuqiSearchLoader == null
            ? await loadShuqiSearch(_shuqiSearchLoader, query)
            : await loadCancellableShuqiSearch(
                _cancellableShuqiSearchLoader,
                query,
                shuqiRequest,
              );
        return [
          for (final item in items)
            AggregatedNovelSearchEntry._(
              kind: AggregatedNovelSourceKind.shuqi,
              sourceId: item.source,
              sourceLabel: '书旗',
              title: item.title,
              author: item.author,
              category: item.categories.join(' · '),
              intro: item.intro,
              latestChapter: item.ep,
              coverUrl: item.cover,
              mediaItem: item,
            ),
        ];
      }),
    );

    for (final source in legadoSources.where(
      (source) =>
          source.enabled && source.bookSourceType == 0 && source.supportsSearch,
    )) {
      tasks.add(
        _SourceTask(source.bookSourceName, () async {
          final books = await _legadoSearchLoader(source, query);
          return [
            for (final book in books)
              if (book.bookUrl.trim().isNotEmpty && book.name.trim().isNotEmpty)
                AggregatedNovelSearchEntry._(
                  kind: AggregatedNovelSourceKind.legado,
                  sourceId: source.sourceKey,
                  sourceLabel: source.bookSourceName,
                  title: book.name,
                  author: book.author,
                  category: book.kind,
                  intro: book.intro,
                  latestChapter: book.lastChapter,
                  coverUrl: book.coverUrl,
                  legadoSource: source,
                  legadoBook: book,
                ),
          ];
        }),
      );
    }

    for (final plugin in searchablePlugins.where(
      (source) => !source.isOfficial,
    )) {
      addPluginTask(
        plugin,
        AggregatedNovelSourceKind.thirdPartyPlugin,
        plugin.name,
      );
    }

    final outcomes = List<_SourceOutcome?>.filled(tasks.length, null);
    var nextTask = 0;
    Future<void> worker() async {
      while (cancellation?.isCancelled != true) {
        final index = nextTask++;
        if (index >= tasks.length) return;
        final task = tasks[index];
        final taskWatch = Stopwatch()..start();
        _SourcePermit? permit;
        try {
          permit = await _sourcePermitPool.acquire(
            cancellation: cancellation,
            timeout: sourceTimeout,
          );
        } on TimeoutException catch (error) {
          if (cancellation?.isCancelled == true) return;
          outcomes[index] = _failedOutcome(task, error);
          continue;
        } catch (error) {
          if (cancellation?.isCancelled == true) return;
          outcomes[index] = _failedOutcome(task, error);
          continue;
        }
        if (permit == null || cancellation?.isCancelled == true) {
          permit?.release();
          return;
        }

        final remaining = sourceTimeout - taskWatch.elapsed;
        if (remaining <= Duration.zero) {
          permit.release();
          outcomes[index] = _failedOutcome(
            task,
            TimeoutException('等待来源并发名额超时', sourceTimeout),
          );
          continue;
        }

        final sourcePermit = permit;
        final sourceFuture = Future<List<AggregatedNovelSearchEntry>>.sync(
          task.run,
        );
        // The UI-facing timeout/cancellation may finish first, but the actual
        // provider slot stays occupied until the unabortable loader settles.
        unawaited(
          sourceFuture.then<void>(
            (_) => sourcePermit.release(),
            onError: (Object _, StackTrace _) => sourcePermit.release(),
          ),
        );

        try {
          final timedSource = sourceFuture.timeout(remaining);
          final entries = cancellation == null
              ? await timedSource
              : await Future.any<List<AggregatedNovelSearchEntry>?>([
                  timedSource,
                  cancellation.whenCancelled.then((_) => null),
                ]);
          if (entries == null || cancellation?.isCancelled == true) return;
          outcomes[index] = _SourceOutcome(entries: entries);
        } catch (error) {
          if (cancellation?.isCancelled == true) return;
          outcomes[index] = _failedOutcome(task, error);
        }
      }
    }

    final workerCount = tasks.length < maxConcurrentSources
        ? tasks.length
        : maxConcurrentSources;
    final workers = Future.wait(List.generate(workerCount, (_) => worker()));
    if (cancellation == null) {
      await workers;
    } else {
      await Future.any<Object?>([
        workers.then<Object?>((_) => null),
        cancellation.whenCancelled.then<Object?>((_) => null),
      ]);
    }

    if (cancellation?.isCancelled == true) {
      return AggregatedNovelSearchResponse(
        entries: const [],
        failures: List.unmodifiable(failures),
      );
    }

    final entries = <AggregatedNovelSearchEntry>[];
    final seen = <String>{};
    for (final outcome in outcomes) {
      if (outcome == null) continue;
      if (outcome.failure case final failure?) failures.add(failure);
      for (final entry in outcome.entries) {
        if (seen.add(entry.identityKey)) entries.add(entry);
      }
    }
    final indexed = <(int, AggregatedNovelSearchEntry)>[
      for (var i = 0; i < entries.length; i++) (i, entries[i]),
    ];
    indexed.sort((a, b) {
      final matchRank = a.$2
          .exactMatchRank(query)
          .compareTo(b.$2.exactMatchRank(query));
      if (matchRank != 0) return matchRank;
      return a.$1.compareTo(b.$1);
    });

    return AggregatedNovelSearchResponse(
      entries: List.unmodifiable(indexed.map((entry) => entry.$2)),
      failures: List.unmodifiable(failures),
    );
  }

  Future<List<T>> _loadCatalog<T>(
    Future<List<T>> Function() loader,
    String label,
    List<AggregatedNovelSearchFailure> failures,
  ) async {
    try {
      return await loader();
    } catch (error) {
      failures.add(
        AggregatedNovelSearchFailure(
          sourceLabel: label,
          message: _errorMessage(error),
        ),
      );
      return const [];
    }
  }

  static String _errorMessage(Object error) =>
      error.toString().replaceFirst(RegExp(r'^Exception: '), '');
}

_SourceOutcome _failedOutcome(_SourceTask task, Object error) => _SourceOutcome(
  entries: const [],
  failure: AggregatedNovelSearchFailure(
    sourceLabel: task.sourceLabel,
    message: error.toString().replaceFirst(RegExp(r'^Exception: '), ''),
  ),
);

class _SourceTask {
  const _SourceTask(this.sourceLabel, this.run);

  final String sourceLabel;
  final Future<List<AggregatedNovelSearchEntry>> Function() run;
}

class _SourceOutcome {
  const _SourceOutcome({required this.entries, this.failure});

  final List<AggregatedNovelSearchEntry> entries;
  final AggregatedNovelSearchFailure? failure;
}

class _SourcePermitPool {
  _SourcePermitPool(this.limit);

  final int limit;
  final Queue<_SourcePermitWaiter> _waiters = Queue<_SourcePermitWaiter>();
  int _activeRequests = 0;

  int get activeRequests => _activeRequests;

  int get queuedRequests => _waiters.length;

  Future<_SourcePermit?> acquire({
    required AggregatedNovelSearchCancellation? cancellation,
    required Duration timeout,
  }) {
    if (cancellation?.isCancelled == true) return Future.value(null);
    if (_activeRequests < limit) {
      _activeRequests++;
      return Future.value(_SourcePermit(this));
    }

    final waiter = _SourcePermitWaiter(cancellation);
    _waiters.addLast(waiter);
    waiter.timer = Timer(timeout, () {
      if (waiter.completer.isCompleted) return;
      _waiters.remove(waiter);
      waiter.completer.completeError(TimeoutException('等待来源并发名额超时', timeout));
    });
    cancellation?.whenCancelled.then((_) {
      if (waiter.completer.isCompleted) return;
      _waiters.remove(waiter);
      waiter.timer?.cancel();
      waiter.completer.complete(null);
    });
    return waiter.completer.future;
  }

  void _release() {
    while (_waiters.isNotEmpty) {
      final waiter = _waiters.removeFirst();
      waiter.timer?.cancel();
      if (waiter.cancellation?.isCancelled == true) {
        if (!waiter.completer.isCompleted) waiter.completer.complete(null);
        continue;
      }
      if (!waiter.completer.isCompleted) {
        // Transfer the existing slot without lowering the active count.
        waiter.completer.complete(_SourcePermit(this));
        return;
      }
    }
    _activeRequests--;
  }
}

class _SourcePermitWaiter {
  _SourcePermitWaiter(this.cancellation);

  final AggregatedNovelSearchCancellation? cancellation;
  final Completer<_SourcePermit?> completer = Completer<_SourcePermit?>();
  Timer? timer;
}

class _SourcePermit {
  _SourcePermit(this._pool);

  final _SourcePermitPool _pool;
  bool _released = false;

  void release() {
    if (_released) return;
    _released = true;
    _pool._release();
  }
}

String _exactText(String value) => value.trim().toLowerCase();

String _groupText(String value) =>
    value.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
