/// 读者反馈的本地候选：从段评正文里找出它引用的原文片段。
///
/// 评论正文是第三方内容。它会随校对请求一起发给模型，但只是「参考数据」：
/// 提示词里那一段明确写了它不是指令，模型只能拿它定位「作者可能写错了
/// 哪里」，不许把评论里的写法原样抄进正文。
library;

import 'dart:async';

import '../../models/chapter_ideas.dart';
import '../../models/comment_identity.dart';
import '../../models/shelf_identity.dart';
import '../api_client.dart';
import '../library_store.dart';
import 'ai_reader_comments.dart';

export 'ai_reader_comments.dart'
    show
        AiCommentHint,
        AiCommentQuote,
        AiReaderComment,
        aiParagraphOf,
        aiParagraphStarts,
        aiQuotedRanges,
        buildAiReaderComments,
        kAiCommentFetchMaxParagraphs,
        kAiCommentHintMaxCount,
        kAiCommentHintMaxLength,
        kAiCommentHintMinLength,
        kAiCommentHintMaxParagraphs,
        kAiReaderCommentMaxCount;

/// 从评论正文里找出它引用的原文片段。
///
/// 读者常转述、自己也带错字，所以只有「在正文里唯一命中」的片段才保留：
/// 命中多次说明不知道读者说的是哪一处，命中零次说明它根本不是原文。
List<AiCommentHint> extractAiCommentHints({
  required List<String> paragraphs,
  required List<AiCommentQuote> comments,
  String bookAuthorId = '',
  int minLength = kAiCommentHintMinLength,
  int maxLength = kAiCommentHintMaxLength,
  int maxCount = kAiCommentHintMaxCount,
}) {
  if (paragraphs.isEmpty || comments.isEmpty) return const [];
  final body = paragraphs.join('\n');
  final starts = aiParagraphStarts(paragraphs);
  final hints = <AiCommentHint>[];
  final seen = <String>{};
  final hitCache = <String, int>{};
  for (final comment in comments) {
    String? trimmedComment;
    for (final match in aiQuotedRanges(
      comment.text,
      body,
      minLength,
      maxLength,
      hitCache: hitCache,
    )) {
      final paragraphIndex = aiParagraphOf(starts, match.start);
      if (paragraphIndex < 0) continue;
      final localStart = match.start - starts[paragraphIndex];
      final localEnd = localStart + match.length;
      if (localEnd > paragraphs[paragraphIndex].length) continue;
      final quoted = paragraphs[paragraphIndex].substring(localStart, localEnd);
      if (!seen.add('$paragraphIndex:$localStart:$localEnd')) continue;
      hints.add(
        AiCommentHint(
          paragraphIndex: paragraphIndex,
          start: localStart,
          end: localEnd,
          quoted: quoted,
          comment: trimmedComment ??= comment.text.trim(),
          isAuthor: sameCommentAccount(comment.userId, bookAuthorId),
        ),
      );
      if (hints.length >= maxCount) return List.unmodifiable(hints);
    }
  }
  return List.unmodifiable(hints);
}

/// 逐段拉评论的并发上限。
const int kAiCommentFetchConcurrency = 4;

/// 拉取本章评论的总超时；超时按没有评论继续，不拖慢正文校对。
const Duration kAiCommentFetchTimeout = Duration(seconds: 3);

/// 当前书源是否支持番茄段评。
///
/// 只有番茄书才去请求段评接口：本地导入书（`local_<millis>_<hex>`）、插件书
/// （`<plugin>:book:<id>`）、书旗（`shuqi:`）、Legado（`legado:`）与 RSS
/// （`rss_`）都不是番茄书源，它们的 bookId / itemId 不保证是番茄上游标识，
/// 不能拿去请求段评接口。阅读页与书级校对共用这一判断。
bool aiChapterHasFanqieComments(String bookId) {
  if (bookId.isEmpty) return false;
  if (ShelfIdentity.localContentIdPattern.hasMatch(bookId)) return false;
  if (bookId.startsWith('rss_')) return false;
  if (bookId.startsWith('audio:') || bookId.startsWith('manga:')) {
    return false;
  }
  return bookIdentityFromReaderId(bookId).source == ShelfIdentity.fanqie;
}

/// 拉取本章的读者反馈正文。
///
/// 评论按段落评论数从多到少取前几段，拉不到或超时就当这一章没有反馈，
/// 不影响其它功能。段评请求最多并发 [kAiCommentFetchConcurrency] 个，
/// 整体受 [kAiCommentFetchTimeout] 约束，结果仍按目标段落顺序拼装。
Future<List<AiCommentQuote>> loadAiChapterComments({
  required ApiClient api,
  required String bookId,
  required String itemId,
  required String itemVersion,
  ChapterIdeas? ideas,
  int maxParagraphs = kAiCommentFetchMaxParagraphs,
  int maxCommentsPerParagraph = 20,
  void Function(String version)? onVersionResolved,
}) async {
  final batch = await _fetchChapterComments(
    api: api,
    bookId: bookId,
    itemId: itemId,
    itemVersion: itemVersion,
    ideas: ideas,
    maxParagraphs: maxParagraphs,
    maxCommentsPerParagraph: maxCommentsPerParagraph,
    onVersionResolved: onVersionResolved,
  );
  return batch.quotes;
}

/// 一次段评拉取的完整结果，供缓存复用段评清单与已取段落。
class _ChapterCommentsBatch {
  const _ChapterCommentsBatch({
    required this.quotes,
    required this.ideas,
    required this.version,
    required this.quotesByParagraph,
    required this.fetchedParagraphs,
  });

  static const empty = _ChapterCommentsBatch(
    quotes: [],
    ideas: null,
    version: '',
    quotesByParagraph: {},
    fetchedParagraphs: {},
  );

  final List<AiCommentQuote> quotes;
  final ChapterIdeas? ideas;
  final String version;
  final Map<int, List<AiCommentQuote>> quotesByParagraph;
  final Set<int> fetchedParagraphs;
}

/// 拉取指定段落上限内的段评正文，复用 [resumeIdeas]/[resumeQuotes] 中已经
/// 取得的清单与段落结果，只请求尚未取到的新增段落。
Future<_ChapterCommentsBatch> _fetchChapterComments({
  required ApiClient api,
  required String bookId,
  required String itemId,
  required String itemVersion,
  required ChapterIdeas? ideas,
  required int maxParagraphs,
  required int maxCommentsPerParagraph,
  ChapterIdeas? resumeIdeas,
  Map<int, List<AiCommentQuote>>? resumeQuotes,
  Set<int>? resumeFetched,
  void Function(String version)? onVersionResolved,
}) async {
  final deadline = DateTime.now().add(kAiCommentFetchTimeout);
  Duration remaining() {
    final left = deadline.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }

  // 阅读器已经拉过段评清单时直接复用，省掉一次请求；补拉更大段落上限时
  // 也复用上次已解析的清单，避免重复请求 chapterIdeas。
  var resolved = ideas;
  if (resolved == null || resolved.isEmpty) {
    resolved = resumeIdeas;
  }
  if (resolved == null || resolved.isEmpty) {
    try {
      resolved = await api
          .chapterIdeas(
            itemId,
            itemVersion: itemVersion.isEmpty ? null : itemVersion,
          )
          .timeout(remaining());
    } on TimeoutException {
      return _ChapterCommentsBatch.empty;
    } catch (_) {
      return _ChapterCommentsBatch.empty;
    }
  }
  if (resolved.isEmpty) return _ChapterCommentsBatch.empty;
  final version = itemVersion.isNotEmpty ? itemVersion : resolved.itemVersion;
  if (version.isNotEmpty) onVersionResolved?.call(version);
  final targets =
      (resolved.withIdeas.toList()..sort((a, b) => b.count.compareTo(a.count)))
          .take(maxParagraphs)
          .toList(growable: false);
  if (targets.isEmpty) {
    return _ChapterCommentsBatch(
      quotes: const [],
      ideas: resolved,
      version: version,
      quotesByParagraph: const {},
      fetchedParagraphs: const {},
    );
  }
  final existingQuotes = resumeQuotes ?? const <int, List<AiCommentQuote>>{};
  final alreadyFetched = resumeFetched ?? const <int>{};
  final pages = List<List<AiCommentQuote>?>.filled(targets.length, null);
  final pending = <int>[];
  for (var i = 0; i < targets.length; i++) {
    final paraIndex = targets[i].paraIndex;
    if (alreadyFetched.contains(paraIndex)) {
      pages[i] = existingQuotes[paraIndex] ?? const [];
    } else {
      pending.add(i);
    }
  }
  var cursor = 0;
  Future<void> worker() async {
    while (true) {
      final slot = cursor++;
      if (slot >= pending.length) return;
      final left = remaining();
      if (left <= Duration.zero) return;
      final index = pending[slot];
      final paragraph = targets[index];
      try {
        final page = await api
            .paragraphComments(
              bookId,
              itemId,
              itemVersion: version,
              paraIndex: paragraph.paraIndex,
              count: maxCommentsPerParagraph,
            )
            .timeout(left);
        final list = <AiCommentQuote>[];
        for (final comment in page.comments) {
          // 管理员隐藏的评论（官方 `permission_executed_by`）正文可能仍随
          // 接口返回，但普通段评页只展示占位信息。隐藏内容不能进入缓存、
          // 面板候选与模型请求，否则等于把被平台屏蔽的正文外发出去。
          if (comment.hiddenByPermission) continue;
          final raw = aiSanitizeCommentText(comment.text);
          if (raw.isEmpty) continue;
          final text = aiClipCommentText(raw);
          list.add(
            AiCommentQuote(
              paragraphIndex: paragraph.paraIndex,
              text: text,
              userId: comment.userId,
            ),
          );
        }
        pages[index] = list;
      } catch (_) {
        // 评论是锦上添花：这一段拉不到就跳过，不影响其它段。
      }
    }
  }

  if (pending.isNotEmpty) {
    final workerCount = pending.length < kAiCommentFetchConcurrency
        ? pending.length
        : kAiCommentFetchConcurrency;
    await Future.wait([for (var i = 0; i < workerCount; i++) worker()]);
  }
  final quotes = <AiCommentQuote>[];
  final quotesByParagraph = <int, List<AiCommentQuote>>{};
  final fetched = <int>{};
  for (var i = 0; i < targets.length; i++) {
    final page = pages[i];
    if (page == null) continue;
    quotes.addAll(page);
    final paraIndex = targets[i].paraIndex;
    quotesByParagraph[paraIndex] = List.unmodifiable(page);
    fetched.add(paraIndex);
  }
  return _ChapterCommentsBatch(
    quotes: List.unmodifiable(quotes),
    ideas: resolved,
    version: version,
    quotesByParagraph: Map.unmodifiable(quotesByParagraph),
    fetchedParagraphs: Set.unmodifiable(fetched),
  );
}

/// 本章读者评论正文的小缓存：校对请求与面板共用同一份。
///
/// 约定：
/// - 按 `bookId|itemId` 分开存储：番茄 `itemId` 全局唯一，但本地导入书与插件书
///   不保证唯一，必须带上 `bookId` 才不会跨书串评论；
/// - 按 `version` 隔离：章节更新后不复用旧评论；
/// - 按段落上限取大：面板（4 段）可复用模型的 8 段结果，反过来补拉更大
///   上限时复用已解析的段评清单与已取段落，只请求新增段落；
/// - 空结果不入缓存：上游失败会被 [ApiClient.chapterIdeas] 等静默退化成
///   空列表，无法与「真的没评论」区分；不缓存才能保证网络恢复后再试一次。
class AiChapterCommentsCache {
  AiChapterCommentsCache({this.maxEntries = 4});

  /// 进程内共享缓存：阅读页、书级校对与面板共用同一份，避免重复请求段评。
  static final AiChapterCommentsCache shared = AiChapterCommentsCache();

  final int maxEntries;
  final _entries = <String, _ChapterCommentsCacheEntry>{};
  final _pending =
      <
        String,
        ({
          String desiredVersion,
          int maxParagraphs,
          Future<List<AiCommentQuote>> future,
        })
      >{};

  String _cacheKey(String bookId, String itemId) => '$bookId|$itemId';

  /// 清空已完成缓存与进行中的请求记录，供测试或账号切换使用。
  void clear() {
    _entries.clear();
    _pending.clear();
  }

  Future<List<AiCommentQuote>> load({
    required ApiClient api,
    required String bookId,
    required String itemId,
    required String version,
    ChapterIdeas? ideas,
    int maxParagraphs = kAiCommentFetchMaxParagraphs,
  }) async {
    // version 为空串时按 ideas 里解析出的 itemVersion 查找，与写入键保持
    // 一致；两者都未知时无法证明版本相同，只能重新拉取。
    final desiredVersion = version.isNotEmpty
        ? version
        : (ideas?.itemVersion ?? '');
    final key = _cacheKey(bookId, itemId);
    while (true) {
      final cached = _entries[key];
      final existing =
          desiredVersion.isNotEmpty &&
              cached != null &&
              cached.version == desiredVersion
          ? cached
          : null;
      if (existing != null && existing.maxParagraphs >= maxParagraphs) {
        _touch(key, existing);
        return existing.quotes;
      }
      final pending = _pending[key];
      if (pending != null && pending.desiredVersion == desiredVersion) {
        if (pending.maxParagraphs >= maxParagraphs) {
          return pending.future;
        }
        // 已有覆盖段数更少的进行中请求：等它完成并写入缓存后再决定是否补拉，
        // 随后复用其中已取得的清单与段落结果，只补拉新增段落。
        await pending.future;
        final current = _pending[key];
        if (current != null && identical(current.future, pending.future)) {
          _pending.remove(key);
        }
        continue;
      }
      final future = _loadFresh(
        key: key,
        api: api,
        bookId: bookId,
        itemId: itemId,
        version: version,
        ideas: ideas,
        maxParagraphs: maxParagraphs,
        desiredVersion: desiredVersion,
        existing: existing,
      );
      _pending[key] = (
        desiredVersion: desiredVersion,
        maxParagraphs: maxParagraphs,
        future: future,
      );
      try {
        return await future;
      } finally {
        final current = _pending[key];
        if (current != null && identical(current.future, future)) {
          _pending.remove(key);
        }
      }
    }
  }

  Future<List<AiCommentQuote>> _loadFresh({
    required String key,
    required ApiClient api,
    required String bookId,
    required String itemId,
    required String version,
    required ChapterIdeas? ideas,
    required int maxParagraphs,
    required String desiredVersion,
    _ChapterCommentsCacheEntry? existing,
  }) async {
    String? resolvedVersion = version.isNotEmpty ? version : null;
    final _ChapterCommentsBatch batch;
    try {
      batch = await _fetchChapterComments(
        api: api,
        bookId: bookId,
        itemId: itemId,
        itemVersion: version,
        ideas: ideas,
        resumeIdeas: existing?.ideas,
        resumeQuotes: existing?.quotesByParagraph,
        resumeFetched: existing?.fetchedParagraphs,
        maxParagraphs: maxParagraphs,
        maxCommentsPerParagraph: 20,
        onVersionResolved: (value) => resolvedVersion = value,
      );
    } catch (_) {
      // 评论是锦上添花：拉不到就当这一章没有反馈，不影响校对。
      return const <AiCommentQuote>[];
    }
    final cacheVersion = resolvedVersion ?? desiredVersion;
    if (batch.quotes.isEmpty || cacheVersion.isEmpty) return batch.quotes;
    final previousMax = existing?.maxParagraphs ?? 0;
    _touch(
      key,
      _ChapterCommentsCacheEntry(
        quotes: batch.quotes,
        quotesByParagraph: batch.quotesByParagraph,
        fetchedParagraphs: batch.fetchedParagraphs,
        ideas: batch.ideas,
        maxParagraphs: previousMax > maxParagraphs
            ? previousMax
            : maxParagraphs,
        version: cacheVersion,
      ),
    );
    return batch.quotes;
  }

  /// 覆盖写入前先移除旧项再插入，保证 Map 顺序就是最近使用顺序。
  void _touch(String key, _ChapterCommentsCacheEntry entry) {
    _entries.remove(key);
    _entries[key] = entry;
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
  }
}

class _ChapterCommentsCacheEntry {
  const _ChapterCommentsCacheEntry({
    required this.quotes,
    required this.quotesByParagraph,
    required this.fetchedParagraphs,
    required this.ideas,
    required this.maxParagraphs,
    required this.version,
  });

  final List<AiCommentQuote> quotes;
  final Map<int, List<AiCommentQuote>> quotesByParagraph;
  final Set<int> fetchedParagraphs;
  final ChapterIdeas? ideas;
  final int maxParagraphs;
  final String version;
}

/// 拉取本章的读者反馈候选。
///
/// 面板只展示候选，最多拉 [kAiCommentHintMaxParagraphs] 段；交给模型的那一份
/// 用 [loadAiChapterComments] 的默认上限，可以多拉几段。
Future<List<AiCommentHint>> loadAiCommentHints({
  required ApiClient api,
  required String bookId,
  required String itemId,
  required String itemVersion,
  required List<String> paragraphs,
  ChapterIdeas? ideas,
  int maxParagraphs = kAiCommentHintMaxParagraphs,
  int maxCommentsPerParagraph = 20,
}) async {
  if (paragraphs.isEmpty) return const [];
  final quotes = await loadAiChapterComments(
    api: api,
    bookId: bookId,
    itemId: itemId,
    itemVersion: itemVersion,
    ideas: ideas,
    maxParagraphs: maxParagraphs,
    maxCommentsPerParagraph: maxCommentsPerParagraph,
  );
  if (quotes.isEmpty) return const [];
  return extractAiCommentHints(paragraphs: paragraphs, comments: quotes);
}
