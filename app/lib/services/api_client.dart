import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../models/audio_extra.dart';
import '../models/audio_time_track.dart';
import '../models/home_cell.dart';
import '../models/homepage_page.dart';
import '../models/author_profile.dart';
import '../models/backend_resource_url.dart';
import '../models/book_comment.dart';
import '../models/book_detail.dart';
import '../models/chapter_ideas.dart';
import '../models/channel_tab.dart';
import '../models/chapter_media.dart';
import '../models/chapter_summary.dart';
import '../models/comment_reply.dart';
import '../models/comment_user_config.dart';
import '../models/media_item.dart';
import '../models/media_id.dart';
import '../models/playlet_comment.dart';
import '../models/rank.dart';
import '../models/real_drama_feed.dart';
import '../models/reader_strategy.dart';
import '../models/reading_recommendation.dart';
import '../models/related_series.dart';
import '../models/reader_video_match.dart';
import '../models/category_front.dart';
import '../models/search_discovery.dart';
import '../models/series_detail.dart';
import '../models/ugc_story.dart';
import 'app_log.dart';
import 'audio_tone_catalog.dart';
import 'api_response_decoder.dart';
import 'backend_service.dart';
import 'backend_transport.dart';
import 'chapter_text_formatter.dart';
import 'request_gate.dart';

export '../models/homepage_page.dart';
part 'reader_video_api.dart';
part 'ugc_story_api.dart';

/// Why a content fetch was issued. Local-only: [ApiClient] appends it to the
/// transport URI as `_playback_purpose`, after the [RequestGate] key is formed,
/// so the Rust core can attribute a "video failed" log to a foreground load or
/// a speculative prefetch while a demand and a prefetch for the same episode
/// still coalesce onto one flight. It never reaches an upstream request, body
/// or signature — the video endpoint signs its own constant-URL request.
enum PlaybackPurpose {
  foreground('foreground'),
  prefetch('prefetch'),
  other('other');

  const PlaybackPurpose(this.wire);

  /// The allowlisted value the Rust core reads back from the query.
  final String wire;
}

/// API client talking to the local Rust core.
///
/// Uses the same `/api/*` bridge the web UI uses, so responses are already
/// normalized for the frontend (search tabs, chapterListWithVolume, etc.).
class ApiClient {
  ApiClient({
    http.Client? client,
    BackendTransport? transport,
    String? baseUrl,
    this._timeout = const Duration(seconds: 20),
    this._comicTimeout = const Duration(seconds: 90),
  }) : _transport =
           transport ??
           (client != null || baseUrl != null
               ? HttpBackendTransport(
                   client: client,
                   baseUrl: baseUrl ?? BackendService.instance.baseUrl,
                 )
               : BackendService.instance.transport);

  static final ApiClient instance = ApiClient();

  /// Fixed read-only library resources; credentials stay in the POST body.
  Future<Map<String, dynamic>> fanqieLibraryResource({
    required String cookie,
    required String resource,
    String? deviceId,
    int offset = 0,
    int bookType = 0,
    List<String> bookIds = const [],
    String? folderId,
    int? count,
  }) async {
    final response = await _get(
      '$_base/api/v1/account/fanqie/library',
      method: 'POST',
      body: Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'cookie': cookie,
            'resource': resource,
            'device_id': ?deviceId,
            'offset': offset,
            'book_type': bookType,
            'book_ids': bookIds,
            'folder_id': ?folderId,
            'count': ?count,
          }),
        ),
      ),
    );
    return _decodeAsync(response);
  }

  /// Preserve the detail payload for later interpretation instead of dropping
  /// fields through the display model. This endpoint needs no account cookie.
  Future<Map<String, dynamic>> fanqieBookMetadata(String bookId) async =>
      _decodeAsync(
        await _get(
          _url('/api/v1/books/${Uri.encodeComponent(bookId)}/detail', {}),
        ),
      );

  /// Per-instance gate: coalescing must not reach across test instances, and
  /// a restarted backend service gets a fresh flight table.
  final RequestGate _gate = RequestGate();
  bool _portableSearchStarted = false;

  /// Zone key carrying the [BackendRequest] a call belongs to.
  static final Object _requestZoneKey = Object();

  /// Binds every backend request started inside [body] to [request].
  ///
  /// The binding travels in the current Zone, so existing call sites keep their
  /// signatures while the request owner (a page, a feed loader) still controls
  /// cancellation: cancelling [request] aborts the in-flight Rust dispatch and
  /// the awaiting upstream call. This is the same mechanism
  /// `http.runWithClient` uses for test clients.
  Future<T> withCancellation<T>(
    BackendRequest request,
    Future<T> Function() body,
  ) {
    if (request.isCancelled) {
      return Future<T>.error(BackendRequestAborted('请求已取消'));
    }
    return runZoned(body, zoneValues: {_requestZoneKey: request});
  }

  /// Business calls go through the Rust core by default. Tests and the Web
  /// build inject an [http.Client]/base URL and get the loopback HTTP adapter,
  /// which shares the same Rust dispatcher.
  final BackendTransport _transport;

  /// 视频 tab（短剧 feed）的 cell id，按 tab_type 缓存：官方第二段
  /// `bookmall/cell/change` 必须带这个 tab 的 cell，而它只出现在第一段的响应里。
  /// 每个 tab 一个值，几天内都不会变；取不到时按老路径走，所以缓存过期只会
  /// 退化成第一段的结果。
  final Map<int, String> _seriesCellIds = {};

  /// Raw detail payload [audioVoices] just fetched, offered to [bookDetail].
  ///
  /// The listening page resolves voices and its decorations through two
  /// callers, but both need the same `/detail` envelope in one session. Handing
  /// the payload across keeps that open to one upstream request. One-shot: the
  /// entry is consumed on use, so a later refresh always fetches again.
  ({String bookId, Map<String, dynamic> payload})? _detailHandoff;

  /// Timeout applied to every backend request. The backend runs locally, so a
  /// healthy call returns in well under this; a hung child process or a stuck
  /// upstream request must not leave a page spinning forever.
  final Duration _timeout;

  // Encrypted comic chapters are downloaded and decrypted by the backend
  // before its JSON response is ready, so they need a separate finite limit.
  final Duration _comicTimeout;

  /// Base URL used to resolve backend-relative resources (`/src/...`). It is
  /// read from the transport so a backend restart cannot leave a stale port.
  String get _base => _transport.baseUrl;

  /// Base URL for resources an HTTP client will fetch.
  ///
  /// Unlike [_base] it carries the loopback capability in its path and ends in
  /// `/`, which is what lets [resolveBackendResource] re-anchor a root-relative
  /// `/src/...` under it. JSON API paths keep using [_base]: they travel over
  /// FFI, which never crosses the socket and so needs no capability.
  String get _resourceBase =>
      backendResourceBase(_transport.baseUrl, _transport.capability);

  /// Converts a backend-relative resource (`/src/foo.mp4`) into a URL the
  /// Flutter networking plugins can consume. JSON API paths stay untouched.
  String absoluteUrl(String value, {String? resourceBase}) {
    final raw = value.trim();
    if (raw.isEmpty) return raw;
    final parsed = Uri.tryParse(raw);
    if (parsed != null && parsed.hasScheme) {
      if ((parsed.scheme != 'http' && parsed.scheme != 'https') ||
          parsed.host.isEmpty) {
        return '';
      }
      return raw;
    }
    return resolveBackendResource(resourceBase ?? _resourceBase, raw);
  }

  /// Decodes and envelope-checks a response body.
  ///
  /// Small envelopes stay on the calling isolate — an isolate hop costs more
  /// than the decode — while large payloads move off the UI thread.
  Future<Map<String, dynamic>> _decodeAsync(http.Response r) {
    final statusCode = r.statusCode;
    final bodyBytes = r.bodyBytes;
    return decodeResponseBody(
      bodyBytes.length,
      () => _decodeEnvelope(statusCode, bodyBytes),
    );
  }

  /// Sends a request to the local backend with a timeout.
  ///
  /// [method] exists for the few bridge endpoints that are POST-only upstream
  /// (comment replies); callers still pass their arguments as query parameters,
  /// which the backend reads from the URL either way.
  ///
  /// Every call passes through [RequestGate]: identical concurrent GETs share
  /// one upstream flight, and no more than sixteen talk to the core at once.
  Future<http.Response> _get(
    String url, {
    Duration? timeout,
    String method = 'GET',
    Uint8List? body,
    PlaybackPurpose? playbackPurpose,
  }) async => (await _sendWithMeta(
    url,
    timeout: timeout,
    method: method,
    body: body,
    playbackPurpose: playbackPurpose,
  )).response;

  Future<_TransportResult> _sendWithMeta(
    String url, {
    Duration? timeout,
    String method = 'GET',
    Uint8List? body,
    PlaybackPurpose? playbackPurpose,
  }) {
    // The transport owns the deadline: cancelling drops the in-flight Rust
    // dispatch (and therefore the upstream request, its retry backoff and any
    // pending write), so a late result can never be published.
    final request = Zone.current[_requestZoneKey];
    final effectiveTimeout = timeout ?? _timeout;
    // 日志只记方法与路由模板（数值/长十六进制段打码），不记 query、参数与请求体
    // —— 隐私纪律同 PlayerLoadSample：never URLs, keys or API bodies。
    final route = '$method ${_logRoute(url)}';
    // 用途只进传输 URI(见下方 send 闭包),不进 gate key;日志仅附带
    // allowlist 枚举值,不记 query 本身。
    final purposeSuffix = playbackPurpose == null
        ? ''
        : ' purpose=${playbackPurpose.wire}';
    final watch = Stopwatch()..start();
    Duration? queueTime;
    final future = _gate.run(
      '${_transport.routeEpoch} $method $url ${effectiveTimeout.inMilliseconds}',
      request: request is BackendRequest ? request : null,
      share: method == 'GET' && body == null,
      timeout: effectiveTimeout,
      send: () async {
        queueTime = watch.elapsed;
        final remaining = effectiveTimeout - watch.elapsed;
        // FRB uses integer milliseconds; zero there means no deadline.
        if (remaining.inMilliseconds <= 0) {
          throw BackendRequestAborted('请求超时', timedOut: true);
        }
        // 追加本地用途参数发生在 gate key 形成之后:同 URL 的
        // foreground/prefetch 仍共享一次在飞请求,用途代表实际发起者。
        final target = _withPlaybackPurpose(url, playbackPurpose);
        final response = await _transport.send(
          method,
          target,
          body: body,
          timeout: remaining,
          request: request is BackendRequest ? request : null,
        );
        final httpResponse = http.Response.bytes(
          response.body,
          response.statusCode,
          headers: response.contentType.isEmpty
              ? const {}
              : {'content-type': response.contentType},
        );
        return _TransportResult(httpResponse, response.resourceBase);
      },
    );
    // 只观察，不改变返回语义：错误照常传播给调用方。
    future.then(
      (result) {
        watch.stop();
        AppLog.d(
          'api',
          '$route ${result.response.statusCode} ${watch.elapsedMilliseconds}ms '
              'queue=${queueTime?.inMilliseconds ?? 'shared'}$purposeSuffix',
        );
      },
      onError: (Object error) {
        watch.stop();
        // Transport exceptions often include a complete URL, including query
        // parameters. Keep the failure observable without logging that detail.
        AppLog.w(
          'api',
          '$route 失败 ${watch.elapsedMilliseconds}ms (${error.runtimeType}) '
              'queue=${queueTime?.inMilliseconds ?? 'waiting/shared'}'
              '$purposeSuffix',
        );
      },
    );
    return future;
  }

  static const String _playbackPurposeParam = '_playback_purpose';

  /// Appends the local-only playback purpose to [url] for the transport hop.
  /// The existing query is preserved verbatim; exactly one parameter is added.
  static Uri _withPlaybackPurpose(String url, PlaybackPurpose? purpose) {
    final target = Uri.parse(url);
    if (purpose == null) return target;
    final query = target.query.isEmpty
        ? '$_playbackPurposeParam=${purpose.wire}'
        : '${target.query}&$_playbackPurposeParam=${purpose.wire}';
    return target.replace(query: query);
  }

  static final RegExp _hexSegment = RegExp(r'^[0-9a-fA-F]+$');

  /// 从请求 URL 提取可安全记录的路由模板：丢弃 query/fragment，把纯数字段与
  /// 长十六进制段替换为 `{id}`，最多保留前 5 段。
  static String _logRoute(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return '(invalid-url)';
    final masked = uri.pathSegments
        .where((s) => s.isNotEmpty)
        .map((s) {
          final numeric = int.tryParse(s) != null;
          final hexish = s.length >= 8 && _hexSegment.hasMatch(s);
          return numeric || hexish ? '{id}' : s;
        })
        .take(5);
    return '/${masked.join('/')}';
  }

  String _url(String path, Map<String, String> query) =>
      Uri.parse(_base).resolve(path).replace(queryParameters: query).toString();

  /// Directory route for [bookId].
  ///
  /// The old `/api/directory` Web bridge is gone; `/api/v1/books/<id>/directory`
  /// reaches the same `directory` endpoint. It returns the upstream payload, so
  /// the chapter list arrives as `data.item_data_list` instead of the bridge's
  /// pre-flattened `data.data.chapterListWithVolume` - [parseDirectory] accepts
  /// both.
  String _directoryUrl(String bookId, String tab) =>
      _url('/api/v1/books/${Uri.encodeComponent(bookId)}/directory', const {});

  /// Search across content types (raw envelope).
  Future<Map<String, dynamic>> search(String query, {int page = 1}) async {
    final offset = (page > 1 ? page - 1 : 0) * 10;
    final r = await _get(
      _url('/api/v1/search', {
        'query': query,
        'offset': '$offset',
        'count': '10',
      }),
    );
    return _decodeAsync(r);
  }

  /// 书旗数据源：搜索。
  ///
  /// 书旗搜索是单次返回，服务端不支持分页（`page` 参数在源协议里是模块名常量，
  /// 不是页码），所以这里不接收 page。
  Future<Map<String, dynamic>> shuqiSearch(
    String key, {
    BackendRequest? request,
  }) {
    Future<Map<String, dynamic>> sendSearch() async {
      final r = await _get(_url('/api/v1/shuqi/search', {'key': key}));
      return _decodeAsync(r);
    }

    // Bind only the Shuqi search call. Keeping the zone inside this method
    // prevents an aggregate cancellation handle from capturing unrelated API
    // work performed by the caller.
    return request == null
        ? sendSearch()
        : withCancellation(request, sendSearch);
  }

  /// 书旗数据源：书籍详情（含总章数）。
  Future<Map<String, dynamic>> shuqiBook(String bookId) async {
    final r = await _get(_url('/api/v1/shuqi/book', {'book_id': bookId}));
    return _decodeAsync(r);
  }

  /// 书旗数据源：目录。
  ///
  /// 主路返回真章名（`data.path == 'h5'`）；回退路径的章名是「第N章」占位，
  /// 调用方可用 `data.path` 区分。
  Future<Map<String, dynamic>> shuqiToc(String bookId) async {
    final r = await _get(_url('/api/v1/shuqi/toc', {'book_id': bookId}));
    return _decodeAsync(r);
  }

  /// 书旗数据源：正文。
  ///
  /// `data.path == 'cdn'` 是免签 CDN 直出的明文；`'chapterinfo'` 是加密口兜底
  /// 解码后的结果，两者正文都已归一（`<br>` 已转换行）。
  Future<Map<String, dynamic>> shuqiChapter(
    String bookId,
    String chapterId,
  ) async {
    final r = await _get(
      _url('/api/v1/shuqi/chapter', {
        'book_id': bookId,
        'chapter_id': chapterId,
      }),
    );
    return _decodeAsync(r);
  }

  /// Search with JSON decoding and model parsing combined into one isolate
  /// hop. This avoids decoding a large response in one isolate and then
  /// copying the resulting map into a second isolate for normalization.
  Future<List<SearchTab>> searchTabs(
    String query, {
    int page = 1,
    int? tabType,
    int? offset,
  }) async {
    final searchOffset = offset ?? (page > 1 ? page - 1 : 0) * 10;
    final url = _url('/api/v1/search', {
      'query': query,
      if (tabType != null) 'tab_type': '$tabType',
      'offset': '${searchOffset < 0 ? 0 : searchOffset}',
      'count': '10',
    });
    // A new portable profile starts with an empty device pool.
    // Allow one bounded retry of its first keyword search only. The same
    // cancellation handle stays attached if the user changes tabs or exits.
    const portable = bool.fromEnvironment('FQAPP_WINDOWS_PORTABLE');
    final first = portable && !_portableSearchStarted && searchOffset <= 0;
    if (first) _portableSearchStarted = true;
    http.Response r;
    try {
      r = await _get(url);
    } on Exception catch (error) {
      final timedOut =
          error is TimeoutException ||
          (error is BackendRequestAborted && error.timedOut && !error.fatal);
      final owner = Zone.current[_requestZoneKey];
      if (!first ||
          !timedOut ||
          (owner is BackendRequest && owner.isCancelled)) {
        rethrow;
      }
      r = await _get(url, timeout: const Duration(seconds: 12));
    }
    final statusCode = r.statusCode;
    final bodyBytes = r.bodyBytes;
    return Isolate.run(
      () => parseSearchTabs(
        _decodeEnvelope(statusCode, bodyBytes),
        tabType: tabType,
      ),
    );
  }

  // Note: ID 识别、精确匹配与目录回退见 .agents/notes/implemented/feature/2026-09-10-id-search.md
  Future<MediaItem?> lookupMediaById(String input) async {
    final id = input.trim();
    if (!isValidMediaId(id)) {
      throw const ApiException('作品 ID 需为 1 至 20 位数字，且不能全为 0');
    }
    Exception? failure;
    StackTrace? failureStack;
    for (final endpoint in ['detail', 'directory']) {
      try {
        final response = await _get(_url('/api/v1/books/$id/$endpoint', {}));
        final status = response.statusCode;
        final bytes = response.bodyBytes;
        final item = await Isolate.run(
          () => parseMediaIdResult(_decodeEnvelope(status, bytes), id),
        );
        if (item != null) return item;
      } on Exception catch (error, stack) {
        if (error is ApiException) {
          // BOOK_NOT_EXIST_ERROR is a definitive lookup result. Requesting
          // a directory for it adds delay and can obscure it with a timeout.
          if (error.upstreamCode == 101104) break;
          if (error.statusCode == 404) continue;
        }
        failure = error;
        failureStack = stack;
      }
    }
    // An unavailable source is retryable; it must not become "no results".
    if (failure != null) Error.throwWithStackTrace(failure, failureStack!);
    return null;
  }

  /// Book detail, addressed through the v1 route.
  ///
  /// Kept as a plain envelope accessor (unlike [bookDetail], which parses a
  /// model) for callers and tests that only need the raw payload.
  Future<Map<String, dynamic>> detail(
    String bookId, {
    String tab = '小说',
  }) async {
    final r = await _get(
      _url('/api/v1/books/${Uri.encodeComponent(bookId)}/detail', const {}),
    );
    return _decodeAsync(r);
  }

  /// 批量书籍详情（官方 `bookapi/multi-detail`）。
  ///
  /// 书架 / 历史列表页一次能问 100 本，核心按上限自动切片并把各片的
  /// `data` 拼成一个数组，调用方不用关心分片。返回的是每本的扁平字段
  /// （与 `/detail` 同一套 schema，只缺 `author_info`，由 `author` /
  /// `author_id` 兜底），直接交给 `BookDetail.fromPayload` 解释。
  Future<List<Map<String, dynamic>>> bookDetailsBatch(
    List<String> bookIds,
  ) async {
    final ids = [
      for (final id in bookIds)
        if (id.isNotEmpty) id,
    ];
    if (ids.isEmpty) return const [];
    final r = await _get(_url('/api/v1/books/batch', {'ids': ids.join(',')}));
    return _payloadRows(await _decodeAsync(r));
  }

  /// 批量章节元数据（官方 `directory/all_infos`）。
  ///
  /// 一次最多 50 章，核心自动切片。每行是目录同款字段（`item_id`、
  /// `title`、`volume_name`、`version`、`chapter_word_number`），可以直接用
  /// `Chapter.fromRaw` 还原。
  Future<List<Map<String, dynamic>>> chapterInfosBatch(
    List<String> itemIds,
  ) async {
    final ids = [
      for (final id in itemIds)
        if (id.isNotEmpty) id,
    ];
    if (ids.isEmpty) return const [];
    final r = await _get(
      _url('/api/v1/chapters/infos', {'ids': ids.join(',')}),
    );
    return _payloadRows(await _decodeAsync(r));
  }

  /// `data` 是数组的端点（批量详情 / 批量章节信息）统一的取行逻辑。
  static List<Map<String, dynamic>> _payloadRows(Map<String, dynamic> payload) {
    final data = payload['data'];
    if (data is! List) return const [];
    return [
      for (final row in data)
        if (row is Map<String, dynamic>) row,
    ];
  }

  /// Reader strategy for [bookId] (`GET /reading/reader/strategy/v`).
  ///
  /// Tolerant by design:书末推荐是装饰能力，请求失败或字段缺失都退化为
  /// [ReaderStrategy.empty]，不能影响正常的最后一章提示。
  Future<ReaderStrategy> readerStrategy(String bookId) async {
    try {
      final r = await _get(
        _url('/api/v1/books/${Uri.encodeComponent(bookId)}/strategy', const {}),
      );
      return ReaderStrategy.fromPayload(await _decodeAsync(r));
    } on Exception {
      return ReaderStrategy.empty;
    }
  }

  /// One launch recommendation (`read_progress/recommend`).
  ///
  /// Returns null when the upstream has nothing to recommend or the call
  /// fails; callers already own a「已是最后一章」fallback.
  Future<ReadingRecommendation?> readProgressRecommendation({
    int landingTabType = 16,
  }) async {
    try {
      final r = await _get(
        _url('/api/v1/recommend/read-progress', {
          'landing_tab_type': '$landingTabType',
        }),
      );
      return ReadingRecommendation.fromPayload(await _decodeAsync(r));
    } on Exception {
      return null;
    }
  }

  /// Per-book comment switches (`comment/user_config/get`).
  ///
  /// Missing payloads fall back to [CommentUserConfig.visible]: a config
  /// request must never be the reason the reader loses its 段评 entry.
  Future<CommentUserConfig> commentUserConfig(
    String bookId, {
    int commentSource = 1501,
  }) async {
    try {
      final r = await _get(
        _url('/api/v1/comments/config', {
          'book_id': bookId,
          'comment_source': '$commentSource',
        }),
      );
      return CommentUserConfig.fromPayload(await _decodeAsync(r));
    } on Exception {
      return CommentUserConfig.visible;
    }
  }

  /// Writes the per-channel comment switches (`comment/user_config/set`).
  ///
  /// The core reads `config` as a JSON object from the query, so the map keeps
  /// its channel-id keys as strings (`{"1":1,"4":1}`).
  Future<void> setCommentUserConfig(Map<int, int> config) async {
    final r = await _get(
      _url('/api/v1/comments/config/set', {
        'config': jsonEncode(
          config.map((key, value) => MapEntry('$key', value)),
        ),
      }),
      method: 'POST',
    );
    await _decodeAsync(r);
  }

  /// Book directory — returns data.data.chapterListWithVolume.
  Future<Map<String, dynamic>> directory(
    String bookId, {
    String tab = '小说',
  }) async {
    final r = await _get(_directoryUrl(bookId, tab));
    return _decodeAsync(r);
  }

  /// Directory variant that performs decode + chapter normalization in the
  /// same background isolate.
  Future<List<List<Chapter>>> directoryChapters(
    String bookId, {
    String tab = '小说',
  }) async {
    final r = await _get(_directoryUrl(bookId, tab));
    final statusCode = r.statusCode;
    final bodyBytes = r.bodyBytes;
    return Isolate.run(
      () => parseDirectory(_decodeEnvelope(statusCode, bodyBytes)),
    );
  }

  /// Chapter content route, by content type.
  ///
  /// The old `/api/content?tab=` Web bridge dispatched to a different endpoint
  /// per tab; the v1 routes are addressed directly instead.
  String _contentUrl(
    String itemId, {
    required String tab,
    String? toneId,
    String? mode,
    String? bookId,
    bool transcode = false,
    bool codecFallback = false,
  }) {
    final id = Uri.encodeComponent(itemId);
    return switch (tab) {
      '漫画' => _url('/api/v1/manga/$id', {'book_id': ?bookId}),
      '短剧' || '漫剧' => _url('/api/v1/videos/$id', {
        'mode': ?mode,
        if (transcode) 'transcode': '1',
        if (codecFallback && !transcode && mode == 'stream')
          'codec_fallback': '1',
      }),
      _ => _url('/api/v1/chapters/$id', {'tone_id': ?toneId}),
    };
  }

  Future<Map<String, dynamic>> content(
    String itemId, {
    String tab = '小说',
    String? toneId,
    String? mode,
    PlaybackPurpose? purpose,
    bool transcode = false,
    bool codecFallback = false,
  }) async {
    final result = await _sendWithMeta(
      _contentUrl(
        itemId,
        tab: tab,
        toneId: toneId,
        mode: mode,
        transcode: transcode,
        codecFallback: codecFallback,
      ),
      playbackPurpose: (tab == '短剧' || tab == '漫剧') ? purpose : null,
    );
    final payload = await _decodeAsync(result.response);
    final resourceBase = result.resourceBase;
    if (resourceBase != null) {
      _resolveContentResourceUrls(payload, resourceBase);
    }
    return payload;
  }

  static void _resolveContentResourceUrls(
    Map<String, dynamic> payload,
    String resourceBase,
  ) {
    void resolveInMap(Map<dynamic, dynamic> map) {
      for (final field in const ['video_url', 'main_url']) {
        final raw = map[field];
        if (raw is String && raw.trim().startsWith('/src/')) {
          map[field] = resolveBackendResource(resourceBase, raw.trim());
        }
      }
      final variants = map['variants'];
      if (variants is List) {
        for (final entry in variants) {
          if (entry is Map) {
            final raw = entry['url'];
            if (raw is String && raw.trim().startsWith('/src/')) {
              entry['url'] = resolveBackendResource(resourceBase, raw.trim());
            }
          }
        }
      }
    }

    resolveInMap(payload);
    final data = payload['data'];
    if (data is Map) {
      resolveInMap(data);
    }
  }

  /// Resolve the playable audio model for [itemId].
  ///
  /// A book ID is required: the `/api/content` speech bridge returns subtitles
  /// only (`speech_text`) and can never yield a playable URL (see
  /// docs/validation/native-media-api-validation-20260908.md), so silently
  /// querying it would fail with a misleading error.
  Future<AudioSource> audioSource(
    String itemId, {
    String? toneId,
    String? bookId,
  }) async {
    final trimmedBookId = bookId?.trim() ?? '';
    if (trimmedBookId.isEmpty) {
      throw ArgumentError.value(
        bookId,
        'bookId',
        'audioSource requires a book ID; the speech-text bridge does not '
            'return a playable audio URL',
      );
    }
    final selectedTone = toneId == null || toneId.trim().isEmpty
        ? '0'
        : toneId.trim();
    // The official single-chapter playback endpoint honours the requested
    // tone_id — the legacy video_model/mget bridge ignores it, which made
    // switching 智能朗读 a no-op. A pure-TTS book answers NO_THIS_TONE for
    // tone 0, so the caller falls back to the first selectable voice.
    final result = await _sendWithMeta(
      _url(
        '/api/v1/audio/books/${Uri.encodeComponent(trimmedBookId)}'
        '/chapters/${Uri.encodeComponent(itemId)}',
        {'tone_id': selectedTone},
      ),
    );
    final statusCode = result.response.statusCode;
    final bodyBytes = result.response.bodyBytes;
    final baseUrl = result.resourceBase ?? _resourceBase;
    return Isolate.run(() {
      final payload = _decodeEnvelope(statusCode, bodyBytes);
      try {
        return parsePlayinfoSource(
          payload,
          itemId: itemId,
          toneId: selectedTone,
          baseUrl: baseUrl,
        );
      } on FormatException catch (error) {
        // An upstream business error is final — do not fall through to the
        // legacy mget shape, which can never answer a playinfo payload.
        if (!error.message.contains('未获取到音频地址')) {
          throw ApiException(error.message);
        }
        return parseAudioSource(
          payload,
          itemId: itemId,
          toneId: selectedTone,
          baseUrl: baseUrl,
        );
      }
    });
  }

  /// Voice IDs come from ordinary book detail, as in the existing web player.
  /// Optional metadata failures must not prevent playing the default voice.
  Future<List<AudioVoice>> audioVoices(String bookId) async {
    try {
      final payload = await detail(bookId, tab: '小说');
      _detailHandoff = (bookId: bookId, payload: payload);
      return parseAudioVoices(payload);
    } on Exception {
      return defaultAudioVoices;
    }
  }

  // --- Rich detail metadata -------------------------------------------------
  // The endpoints below feed the redesigned detail and listening pages. All of
  // them are optional decoration: a failure must degrade to a hidden section
  // rather than an error page, so each loader is wrapped by its caller.

  /// Rich book metadata (category, word count, rating, tags, author level…).
  /// Returns an empty model when the backend has no detail record.
  Future<BookDetail> bookDetail(String bookId) async {
    final handoff = _detailHandoff;
    if (handoff != null && handoff.bookId == bookId) {
      _detailHandoff = null;
      return BookDetail.fromPayload(handoff.payload);
    }
    final response = await _get(
      _url('/api/v1/books/${Uri.encodeComponent(bookId)}/detail', {}),
    );
    final status = response.statusCode;
    final bytes = response.bodyBytes;
    return Isolate.run(
      () => BookDetail.fromPayload(_decodeEnvelope(status, bytes)),
    );
  }

  /// Book reviews plus the counters shown above them.
  Future<BookCommentPage> bookComments(
    String bookId, {
    int count = 10,
    int offset = 0,
  }) async {
    final response = await _get(
      _url('/api/v1/books/${Uri.encodeComponent(bookId)}/comments', {
        'count': '$count',
        'offset': '$offset',
      }),
    );
    final status = response.statusCode;
    final bytes = response.bodyBytes;
    return Isolate.run(
      () => BookCommentPage.fromPayload(_decodeEnvelope(status, bytes)),
    );
  }

  /// Companion works: the original novel and any short-drama adaptation.
  Future<List<RelatedWork>> relatedWorks(String bookId) async {
    final response = await _get(
      _url('/api/v1/books/${Uri.encodeComponent(bookId)}/related', {}),
    );
    final status = response.statusCode;
    final bytes = response.bodyBytes;
    return Isolate.run(
      () => RelatedWork.fromPayload(_decodeEnvelope(status, bytes)),
    );
  }

  /// 智能朗读 / 真人讲书 voices with their display names.
  Future<AudioToneSet> bookTones(String bookId) async {
    final response = await _get(
      _url('/api/v1/books/${Uri.encodeComponent(bookId)}/tones', {}),
    );
    final status = response.statusCode;
    final bytes = response.bodyBytes;
    final tones = await Isolate.run(
      () => AudioToneSet.fromPayload(_decodeEnvelope(status, bytes)),
    );
    unawaited(AudioToneCatalog.instance.recordTones(tones.ttsTones));
    return tones;
  }

  /// 边听边读 subtitles for one chapter.
  ///
  /// `genre` and `tone_id` are mandatory for a usable answer: the backend
  /// defaults (`genre=4`, `tone_id=99`) always return `1301008 no available
  /// speech text`, while a real tone id with `genre=1` returns the track. A
  /// book without generated speech text yields [SubtitleTrack.empty]. Transport
  /// and decode failures propagate so the caller can retry and distinguish
  /// temporary unavailability from a complete answer.
  Future<SubtitleTrack> chapterTimeline(
    String itemId, {
    String toneId = '1',
    int genre = 1,
    Future<void>? cancel,
    Duration? timeout,
  }) async {
    final request = BackendRequest();
    if (cancel != null) {
      unawaited(cancel.then((_) => request.cancel()));
    }
    try {
      return await withCancellation(request, () async {
        final response = await _get(
          _url('/api/v1/chapters/${Uri.encodeComponent(itemId)}/timeline', {
            'genre': '$genre',
            'tone_id': toneId,
          }),
          timeout: timeout,
        );
        final status = response.statusCode;
        final bytes = response.bodyBytes;
        return decodeResponseBody(bytes.length, () {
          final payload = _decodeEnvelope(status, bytes);
          // Only an explicit "no speech text" answer means the optional track
          // does not exist. Transport/decode failures stay visible to the
          // controller, which owns retrying.
          return _parseSubtitleTrackPayload(payload);
        });
      });
    } on BackendRequestAborted catch (error) {
      if (error.timedOut) throw TimeoutException(error.message);
      rethrow;
    }
  }

  /// 听书 → 正文的同步映射（官方 AudioTimePoint）。
  ///
  /// 阅读页的朗读高亮靠它：上游按音频毫秒直出「第几段第几个字符」，客户端
  /// 不需要做句子匹配。没有生成过时间轴的书返回 [AudioTimeTrack.empty]，
  /// 这是正常应答而不是失败。
  ///
  /// [reqType] 默认 3：实测只有 3 会返回可用的偏移。1 对无 TTS 的书回
  /// `101049`，2 回 `101002`，4 虽然 `code:0` 但偏移全为 0。
  ///
  /// 真人讲书用 2 取音频时间轴；这一版上游对部分书直接拒绝（`101002
  /// NOVEL_DATA_GET_ERROR`）、给空轨，或只有音频坐标而没有原著章节映射。
  /// 这些章节随即改用 3 再取一次，并
  /// 记住回落结果：同一章之后直接取 3，不反复试错。超时、HTTP 失败或解码
  /// 错误不属于“2 不支持”，会原样抛给调用方且不污染回落缓存。
  Future<AudioTimeTrack> chapterTimePoints(
    String bookId,
    String itemId, {
    String toneId = '0',
    int reqType = 3,
    Future<void>? cancel,
    Duration? timeout,
  }) async {
    final request = BackendRequest();
    if (cancel != null) {
      unawaited(cancel.then((_) => request.cancel()));
    }
    try {
      return await withCancellation(request, () async {
        if (reqType != 2) {
          return _chapterTimePoints(bookId, itemId, toneId, reqType, timeout);
        }
        final fallbackKey = '$bookId|$itemId|$toneId';
        if (_timePointFallbacks.contains(fallbackKey)) {
          return _chapterTimePoints(bookId, itemId, toneId, 3, timeout);
        }
        try {
          final direct = await _chapterTimePoints(
            bookId,
            itemId,
            toneId,
            2,
            timeout,
          );
          // A flat audio timeline without a novel chapter alias cannot drive
          // listen-along. Type 3 supplies the audio-to-novel mapping.
          if (direct.isNotEmpty && direct.novelItemId.isNotEmpty) return direct;
        } on ApiException catch (error) {
          // req_type=2's known unsupported response is deterministic. A
          // timeout, HTTP 429/5xx, decode failure or cancellation must not be
          // remembered as "type 2 unsupported".
          if (error.statusCode != null || error.upstreamCode != 101002) rethrow;
        }
        _timePointFallbacks.add(fallbackKey);
        return _chapterTimePoints(bookId, itemId, toneId, 3, timeout);
      });
    } on BackendRequestAborted catch (error) {
      if (error.timedOut) throw TimeoutException(error.message);
      rethrow;
    }
  }

  /// 已经回落到 `req_type=3` 的章节（`bookId|itemId|toneId`）。只在内存里记，
  /// 进程重启后重新探测一次没有代价。
  final Set<String> _timePointFallbacks = {};

  Future<AudioTimeTrack> _chapterTimePoints(
    String bookId,
    String itemId,
    String toneId,
    int reqType,
    Duration? timeout,
  ) async {
    final response = await _get(
      _url('/api/v1/chapters/${Uri.encodeComponent(itemId)}/timepoints', {
        'book_id': bookId,
        'tone_id': toneId,
        'req_type': '$reqType',
      }),
      timeout: timeout,
    );
    final status = response.statusCode;
    final bytes = response.bodyBytes;
    return decodeResponseBody(bytes.length, () {
      final payload = _decodeEnvelope(status, bytes);
      return _parseAudioTimeTrackPayload(payload, audioItemId: itemId);
    });
  }

  /// Chapter ideas (段评 / 章评): per-paragraph counts and comment ids.
  /// These come from the item-ideas service, not the book review list — the
  /// latter rejects the item and paragraph comment types outright. The payload
  /// carries counts and comment ids only; comment bodies need a second call
  /// through [bookReviews] with the paragraph recipe.
  Future<ChapterIdeas> chapterIdeas(
    String itemId, {
    String? itemVersion,
    int commentSource = 3,
  }) async {
    try {
      final response = await _get(
        _url('/api/v1/chapters/${Uri.encodeComponent(itemId)}/reviews', {
          'comment_source': '$commentSource',
          if (itemVersion != null && itemVersion.isNotEmpty)
            'item_version': itemVersion,
        }),
      );
      final status = response.statusCode;
      final bytes = response.bodyBytes;
      return await Isolate.run(() {
        final payload = _decodeEnvelope(status, bytes);
        if (isUnavailableIdeaCode(payload['code'])) return ChapterIdeas.empty;
        return ChapterIdeas.fromPayload(payload);
      });
    } on Exception {
      // Ideas are decoration; a failure must not break chapter loading.
      return ChapterIdeas.empty;
    }
  }

  /// Comment bodies for one paragraph.
  ///
  /// Note: `server_channel` must be **38**, not the 43 the official presenter
  /// assigns — see
  /// .agents/notes/implemented/feature/2026-09-11-reader-paragraph-bubble.md
  ///
  /// This is the official client's paragraph-comment recipe, with one field
  /// corrected against live data. 43 (the decompiled presenter's value) is
  /// accepted (`code=0`) but always answers `total=0`. Channel 39 was the first
  /// fix — it matched the idea count on the two books verified then — but on
  /// other books (e.g. 7276384138653862966, 我不是戏神) it returns `total=0`
  /// while the idea list reports 77519. Channel **38** matches the idea count
  /// on every book tested, including those two, so it is the real paragraph
  /// channel and 39 was a partial mirror.
  ///
  /// The container is the **chapter item id** while `business_param.book_id`
  /// stays the real book id. All three of `book_id`, [itemVersion] and
  /// [paraIndex] are required: the upstream rejects the request with
  /// `103001 book_id, item_version, or para_index invalid` unless each is usable.
  Future<BookCommentPage> paragraphComments(
    String bookId,
    String itemId, {
    required String itemVersion,
    required int paraIndex,
    int count = 20,
    String? cursor,
  }) async {
    // Old saved catalogues have no version. Refresh it on demand instead of
    // turning a paragraph with a nonzero bubble count into an empty page.
    var version = itemVersion.trim();
    if (version.isEmpty) {
      final volumes = await directoryChapters(bookId);
      for (final chapter in volumes.expand((volume) => volume)) {
        if (chapter.itemId == itemId) {
          version = chapter.version.trim();
          break;
        }
      }
      if (version.isEmpty) {
        throw const ApiException('章节信息暂时无法加载');
      }
    }
    final response = await _get(
      _url('/api/v1/books/${Uri.encodeComponent(bookId)}/reviews', {
        'book_id': bookId,
        'group_id': itemId,
        'group_type': '15',
        'comment_source': '2',
        'comment_type': '1',
        // 38 is the paragraph-comment channel that matches the idea count on
        // every book tested. 43 (the official presenter's value) is accepted
        // but always yields an empty list; 39 matched only some books.
        'server_channel': '38',
        'para_index': '$paraIndex',
        'item_version': version,
        'count': '$count',
        // Pagination token: the numeric `common_list_info.cursor` of the
        // previous page. Omitted on the first request so it stays byte for
        // byte identical with the verified recipe.
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      }),
    );
    final status = response.statusCode;
    final bytes = response.bodyBytes;
    final payload = _decodeEnvelope(status, bytes);
    // If the fallback also fails, core returns the original HTTP 200 error
    // with Code/Message. Surface it here along with the "unavailable" codes
    // that _decodeEnvelope allows for chapter idea counts: a business error is
    // not "no comments", and the sheet can show the reason and offer a retry.
    final rawCode = payload['code'] ?? payload['Code'];
    final code = rawCode is int ? rawCode : int.tryParse('$rawCode');
    if (code != null && code != 0 && code != 200) {
      throw ApiException(
        '${payload['message'] ?? payload['Message'] ?? payload['msg'] ?? '请求失败'}',
        upstreamCode: code,
      );
    }
    return Isolate.run(() => parseParagraphComments(payload));
  }

  // --- Discovery: suggestions, hot search, authors, ranks ------------------

  /// Query suggestions for the text being typed. Returns an empty list on
  /// failure: the field is an aid, never a blocker to searching.
  Future<List<SearchSuggestion>> searchSuggestions(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];
    try {
      final response = await _get(
        _url('/api/v1/search/suggest', {'q': trimmed}),
        timeout: const Duration(seconds: 10),
      );
      final status = response.statusCode;
      final bytes = response.bodyBytes;
      return await Isolate.run(
        () => SearchSuggestion.fromPayload(_decodeEnvelope(status, bytes)),
      );
    } on Exception {
      return const [];
    }
  }

  /// The hot search board, used to fill the empty search screen.
  Future<HotSearch> hotSearch() async {
    try {
      final response = await _get(_url('/api/v1/search/hot', {}));
      final status = response.statusCode;
      final bytes = response.bodyBytes;
      return await Isolate.run(
        () => HotSearch.fromPayload(_decodeEnvelope(status, bytes)),
      );
    } on Exception {
      return HotSearch.empty;
    }
  }

  /// The category front page (left-rail channels + tiles).
  ///
  /// Returns [CategoryFront.empty] on failure: the category entry then shows
  /// its error state instead of blocking the home page.
  Future<CategoryFront> categoryFront({int tab = 1}) async {
    try {
      final response = await _get(
        _url('/api/v1/category', {'category_tab': '$tab'}),
        timeout: const Duration(seconds: 15),
      );
      final status = response.statusCode;
      final bytes = response.bodyBytes;
      return await Isolate.run(
        () => CategoryFront.fromPayload(_decodeEnvelope(status, bytes)),
      );
    } on Exception {
      return CategoryFront.empty;
    }
  }

  /// The bookstore search-bar cue words, rotated in the home search box.
  /// Returns [SearchCue.empty] on failure: the box then keeps its static hint.
  Future<SearchCue> searchCue({int tabType = 2, String tabName = ''}) async {
    try {
      final response = await _get(
        _url('/api/v1/search/cue', {
          'tab_type': '$tabType',
          if (tabName.isNotEmpty) 'tab_name': tabName,
        }),
      );
      final status = response.statusCode;
      final bytes = response.bodyBytes;
      return await Isolate.run(
        () => SearchCue.fromPayload(_decodeEnvelope(status, bytes)),
      );
    } on Exception {
      return SearchCue.empty;
    }
  }

  /// Author profile plus their catalogue. Returns [AuthorProfile.empty] on
  /// failure so the page can show a retry instead of crashing.
  Future<AuthorProfile> authorProfile(String authorId) async {
    final response = await _get(
      _url('/api/v1/authors/${Uri.encodeComponent(authorId)}', {}),
    );
    final status = response.statusCode;
    final bytes = response.bodyBytes;
    return Isolate.run(
      () => AuthorProfile.fromPayload(_decodeEnvelope(status, bytes)),
    );
  }

  /// The rank catalogue, which the upstream ships inside the novel homepage
  /// payload rather than on an endpoint of its own.
  Future<RankCatalog> rankCatalog() async {
    try {
      final response = await _get(_homepageUrl(2, 0, null));
      final status = response.statusCode;
      final bytes = response.bodyBytes;
      return await Isolate.run(
        () => RankCatalog.fromHomepagePayload(_decodeEnvelope(status, bytes)),
      );
    } on Exception {
      return RankCatalog.empty;
    }
  }

  /// One page of a rank. [algo] is the catalogue's `rank_algo`, [categoryId] its
  /// `info_id` (0 = 全部).
  Future<RankBoard> rankBoard({
    required String rankId,
    required int algo,
    int categoryId = 0,
    int offset = 0,
    int startAt = 1,
  }) async {
    final response = await _get(
      _url('/api/v1/rank/${Uri.encodeComponent(rankId)}', {
        'algo_type': '$algo',
        'rank_sub_info_id': '$categoryId',
        if (offset > 0) 'offset': '$offset',
      }),
    );
    final status = response.statusCode;
    final bytes = response.bodyBytes;
    return Isolate.run(
      () => RankCatalog.parsePage(
        _decodeEnvelope(status, bytes),
        startAt: startAt,
      ),
    );
  }

  int _replyRequestSequence = 0;

  /// Replies to one review. All three ids are required by the backend.
  ///
  /// 上游按 `(comment_source, comment_type, group_type[, server_channel])` 四元组
  /// 切分评论数据空间，四个值错一个都不会报错：照样回 HTTP 200 + `code=0`，只是
  /// `reply_list` 为空、`comment_list_info.total=0`，界面上就是「有 N 条回复但点开
  /// 空白」。各链路的实际取值（2026-11-27 在真机 loopback 上逐组实测）：
  ///
  /// - 书评列表 `(1, 2, 1, 7)`、段评列表 `(2, 1, 15, 38)`
  /// - 书评回复 `(501, 2, 1, 7)`、段评回复 `(503, 1, 1, 38)`
  ///
  /// 决定性的字段是 [commentType]：同一个段评 comment_id 用 `503 + type 2` 探针
  /// 返回 0 条，换 `503 + type 1` 才拿到全部回复。因此这里把后三个值做成可选透传，
  /// 不传时请求体与既往版本完全一致（书评调用方无需改动）。
  Future<CommentReplyPage> commentReplies(
    String bookId,
    String commentId, {
    required String groupId,
    int commentSource = 501,
    int count = 20,
    String? cursor,
    int? commentType,
    int? groupType,
    int? serverChannel,
    String? itemId,
    int? paraIndex,
    String? itemVersion,
    Duration? timeout,
  }) async {
    final query = {
      'comment_id': commentId,
      'group_id': groupId,
      'book_id': bookId,
      'comment_source': '$commentSource',
      'count': '$count',
      if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      // 上游按 (comment_source, comment_type, group_type[, server_channel])
      // 四元组切数据空间，书评回复是 (501, 2, 1)，段评回复是 (503, 1, 1, 38)。
      if (commentType != null) 'comment_type': '$commentType',
      if (groupType != null) 'group_type': '$groupType',
      if (serverChannel != null) 'server_channel': '$serverChannel',
      if (itemId != null && itemId.isNotEmpty) 'item_id': itemId,
      if (paraIndex != null) 'para_index': '$paraIndex',
      if (itemVersion != null && itemVersion.isNotEmpty)
        'item_version': itemVersion,
    };
    final request = ++_replyRequestSequence;
    final watch = Stopwatch()..start();
    // Only the request recipe and counts: never reply text, users or bodies.
    AppLog.d(
      'comment-replies',
      'request=$request event=request params=${jsonEncode(query)}',
    );
    int? status;
    try {
      final response = await _get(
        _url(
          '/api/v1/comments/${Uri.encodeComponent(commentId)}/replies',
          query,
        ),
        method: 'POST',
        timeout: timeout,
      );
      final responseStatus = response.statusCode;
      status = responseStatus;
      final bytes = response.bodyBytes;
      AppLog.d(
        'comment-replies',
        'request=$request event=received comment=$commentId http=$status '
            'elapsed_ms=${watch.elapsedMilliseconds}',
      );
      final result = await Isolate.run(() {
        final payload = _decodeEnvelope(responseStatus, bytes);
        final envelope = payload['data'];
        final data = envelope is Map && envelope['data'] is Map
            ? envelope['data']
            : envelope;
        final raw = data is Map
            ? data['reply_list'] ?? data['data_list']
            : null;
        return (
          page: CommentReplyPage.fromPayload(payload),
          code: '${payload['code']}',
          rawCount: raw is List ? raw.length : null,
        );
      });
      AppLog.d(
        'comment-replies',
        'request=$request event=response comment=$commentId http=$status '
            'code=${result.code} raw=${result.rawCount ?? 'missing'} '
            'parsed=${result.page.replies.length} total=${result.page.totalCount} '
            'elapsed_ms=${watch.elapsedMilliseconds}',
      );
      return result.page;
    } catch (error) {
      AppLog.w(
        'comment-replies',
        'request=$request event=error comment=$commentId http=${status ?? 'none'} '
            'code=${error is ApiException ? error.upstreamCode : null} '
            'type=${error.runtimeType} elapsed_ms=${watch.elapsedMilliseconds}',
      );
      rethrow;
    }
  }

  // Prefer the namespace that worked for the last book, never another book's.
  String? _bookWithReviewReplies;
  final _replyRoutes =
      <(String, String, String), ({bool paragraph, String group})>{};

  Future<CommentReplyPage> paragraphCommentReplies(
    String bookId,
    String chapterId,
    BookComment comment, {
    int count = 5,
    String? cursor,
    int? paraIndex,
    String? itemVersion,
  }) async {
    final paragraphGroups = {
      if (comment.groupId.isNotEmpty) comment.groupId,
      if (chapterId.isNotEmpty) chapterId,
      bookId,
    };
    final bookReview = (paragraph: false, group: bookId);
    final preferReview = _bookWithReviewReplies == bookId;
    final routeKey = (bookId, chapterId, comment.id);
    final continuing = cursor != null && cursor.isNotEmpty;
    final route = _replyRoutes[routeKey];
    if (continuing && route == null) {
      throw const ApiException('回复分页状态已失效，请重新打开段评');
    }
    final attempts = [
      if (continuing)
        route!
      else ...[
        if (preferReview) bookReview,
        for (final group in paragraphGroups) (paragraph: true, group: group),
        if (!preferReview) bookReview,
      ],
    ];
    Exception? failure;
    // Serial route probing shares one overall deadline: a single namespace can
    // take the full request timeout, so without a budget four dead routes
    // would keep the user waiting four timeouts. Each attempt only receives
    // what remains; when the budget is spent we stop and report the failure.
    final deadline = DateTime.now().add(_timeout);
    for (final attempt in attempts) {
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        failure ??= TimeoutException('回复查询超时', _timeout);
        break;
      }
      final paragraph = attempt.paragraph;
      try {
        final page = await commentReplies(
          bookId,
          comment.id,
          count: count,
          cursor: cursor,
          groupId: attempt.group,
          commentSource: paragraph ? 503 : 501,
          commentType: paragraph ? 1 : 2,
          groupType: 1,
          serverChannel: paragraph ? 38 : null,
          itemId: paragraph ? chapterId : null,
          paraIndex: paragraph ? paraIndex : null,
          itemVersion: paragraph ? itemVersion : null,
          timeout: remaining,
        );
        if (continuing || page.isNotEmpty || page.hasMore) {
          if (!continuing) {
            // Keep the cursor in the namespace/group that produced it.
            // Bound this per-client cache when browsing many books.
            if (_replyRoutes.length >= 256) {
              _replyRoutes.remove(_replyRoutes.keys.first);
            }
            _replyRoutes[routeKey] = attempt;
          }
          if (!paragraph) {
            _bookWithReviewReplies = bookId;
          } else if (_bookWithReviewReplies == bookId) {
            _bookWithReviewReplies = null;
          }
          return page;
        }
      } on Exception catch (error) {
        // Another namespace may still have replies. A failed lookup isn't
        // evidence that the comment is empty if no other lookup finds them.
        failure ??= error;
      }
    }
    if (failure != null) throw failure;
    return CommentReplyPage.empty;
  }

  /// Chapter previews for the given chapter item ids.
  Future<ChapterSummary> chapterSummaries(
    String bookId,
    List<String> itemIds,
  ) async {
    if (itemIds.isEmpty) return ChapterSummary.empty;
    try {
      final response = await _get(
        _url('/api/v1/books/${Uri.encodeComponent(bookId)}/chapters/summary', {
          'item_ids': itemIds.join(','),
        }),
      );
      final status = response.statusCode;
      final bytes = response.bodyBytes;
      return await Isolate.run(
        () => ChapterSummary.fromPayload(_decodeEnvelope(status, bytes)),
      );
    } on Exception {
      return ChapterSummary.empty;
    }
  }

  /// 短剧剧评（官方 `gx1/m.java:168-181`）：`:group_id` 是剧集 id。
  ///
  /// [sort] 1=最热（「全部」）、3=最新；[tag] 是服务端筛选标签，
  /// 非空时官方同时改用最新排序。
  Future<PlayletCommentPage> playletComments(
    String seriesId, {
    int sort = UgcSort.smartHot,
    int count = 10,
    String cursor = '',
    String tag = '',
    String insertCommentIds = '',
  }) async {
    final response = await _get(
      _url('/api/v1/series/${Uri.encodeComponent(seriesId)}/comments', {
        'sort': '$sort',
        'count': '$count',
        if (cursor.isNotEmpty) 'cursor': cursor,
        if (tag.isNotEmpty) 'tag': tag,
        // 官方从热评进入时把它插进列表（`gx1/m.java:236-241`）。
        if (insertCommentIds.isNotEmpty) 'insert_comment_ids': insertCommentIds,
      }),
    );
    final status = response.statusCode;
    final bytes = response.bodyBytes;
    return Isolate.run(
      () => PlayletCommentPage.fromPayload(_decodeEnvelope(status, bytes)),
    );
  }

  /// 短剧回复读取使用 Book/NovelBookReply 参数，不能走小说段评回复接口。
  ///
  /// [refReplyId] 非空时走官方定点读：comment_source=1002，business_param
  /// 追加 `ref_reply_id`/`insert_reply_ids`（`y.java` L():1163-1203），
  /// 用于回复型热评定位到具体楼层。
  Future<CommentReplyPage> playletCommentReplies(
    String seriesId,
    String commentId, {
    int count = 5,
    String cursor = '',
    String refReplyId = '',
  }) async {
    final response = await _get(
      _url(
        '/api/v1/series/${Uri.encodeComponent(seriesId)}/comments/'
        '${Uri.encodeComponent(commentId)}/replies',
        {
          'count': '$count',
          if (cursor.isNotEmpty) 'cursor': cursor,
          if (refReplyId.isNotEmpty) 'ref_reply_id': refReplyId,
        },
      ),
    );
    final status = response.statusCode;
    final bytes = response.bodyBytes;
    return Isolate.run(
      () => CommentReplyPage.fromPayload(_decodeEnvelope(status, bytes)),
    );
  }

  /// 短剧弹幕取数（官方 `DanmakuRequestHelper.java:314-329`）。
  ///
  /// [vid] 是当前视频 id（官方把它当 path 的 group_id），[seriesId] 进
  /// `business_param.book_id`；时间单位是毫秒。
  Future<PlayletCommentPage> playletDanmaku(
    String vid, {
    required String seriesId,
    int startOffsetMs = 0,
    Duration duration = Duration.zero,
    String cursor = '',
  }) async {
    final response = await _get(
      _url('/api/v1/videos/${Uri.encodeComponent(vid)}/danmaku', {
        'series_id': seriesId,
        'start_offset_time': '$startOffsetMs',
        'playlet_item_duration': '${duration.inSeconds}',
        if (cursor.isNotEmpty) 'cursor': cursor,
      }),
    );
    final status = response.statusCode;
    final bytes = response.bodyBytes;
    return Isolate.run(
      () =>
          PlayletCommentPage.fromDanmakuPayload(_decodeEnvelope(status, bytes)),
    );
  }

  /// 官方热评 + 右栏评论计数（`a13/w.java:563-599`）。
  ///
  /// 热评与剧评共用一条列表接口，这里固定 `comment_source=4`、
  /// `comment_type=4`、`group_type=30`、`count=20`；返回
  /// `common_list_info.total` 就是右栏评论计数，列表则由 [hotOf] 在本地筛。
  ///
  /// [vid] 为空时退化成剧集 id（官方 `jVar.C()` 的书场景分支）。
  Future<PlayletCommentPage> playletHotComments(
    String seriesId, {
    String vid = '',
    int serverChannel = 17,
  }) async {
    final response = await _get(
      _url('/api/v1/series/${Uri.encodeComponent(seriesId)}/hot-comments', {
        if (vid.isNotEmpty) 'vid': vid,
        'server_channel': '$serverChannel',
      }),
    );
    final status = response.statusCode;
    final bytes = response.bodyBytes;
    return Isolate.run(
      () => PlayletCommentPage.fromPayload(_decodeEnvelope(status, bytes)),
    );
  }

  /// Short-drama series detail, including the cast list.
  ///
  /// The reading-API detail and directory responses carry no cast data, so the
  /// actor row needs this call. A failure yields [SeriesDetail.empty] — the row
  /// is decoration and must not break a playable series. Detail pages use
  /// [strict] to expose failures for local retry instead of rendering emptiness.
  Future<SeriesDetail> seriesDetail(
    String seriesId, {
    bool strict = false,
  }) async {
    try {
      final response = await _get(
        _url('/api/v1/series/${Uri.encodeComponent(seriesId)}', {}),
      );
      final status = response.statusCode;
      final bytes = response.bodyBytes;
      final detail = await Isolate.run(
        () => SeriesDetail.fromPayload(
          _decodeEnvelope(status, bytes),
          requestedSeriesId: seriesId,
        ),
      );
      if (strict && detail.isEmpty) {
        throw const ApiException('剧集详情暂时无法加载');
      }
      return detail;
    } on Exception {
      if (strict) rethrow;
      return SeriesDetail.empty;
    }
  }

  /// 批量剧集详情：一次最多 [batchSize] 个 id（官方极限流一屏 5 部）。
  ///
  /// 上游 `POST /novel/player/multi_video_detail/v1/`，由核心
  /// `/api/v1/series/batch` 转发；响应 `data.<series_id>.video_data` 与单条详情
  /// 同构。注意**每一项只带 `video_data`**：`video_relate_book`（原著书卡）与
  /// `comment_cnt`（播放页评论入口）不在其中。所以批量结果只是「列表级」——
  /// 播放页 band、详情页这些需要完整字段的地方仍走 [seriesDetail]。
  ///
  /// 整批失败或个别 id 缺失时逐条回落单条接口；返回的 map 只包含真拿到数据的 id。
  Future<Map<String, SeriesDetail>> seriesDetailBatch(
    Iterable<String> seriesIds, {
    int batchSize = 5,
  }) async {
    final ids = <String>[];
    for (final raw in seriesIds) {
      final id = raw.trim();
      if (id.isNotEmpty && !ids.contains(id)) ids.add(id);
    }
    final out = <String, SeriesDetail>{};
    final step = batchSize < 1 ? 1 : batchSize;
    for (var start = 0; start < ids.length; start += step) {
      final end = (start + step) > ids.length ? ids.length : start + step;
      out.addAll(await _seriesDetailBatchChunk(ids.sublist(start, end)));
    }
    return out;
  }

  Future<Map<String, SeriesDetail>> _seriesDetailBatchChunk(
    List<String> ids,
  ) async {
    var parsed = <String, SeriesDetail>{};
    try {
      final response = await _get(
        _url('/api/v1/series/batch', {'series_ids': ids.join(',')}),
      );
      final status = response.statusCode;
      final bytes = response.bodyBytes;
      parsed = await Isolate.run(() {
        final payload = _decodeEnvelope(status, bytes);
        final data = payload['data'];
        if (data is! Map) return <String, SeriesDetail>{};
        final batch = <String, SeriesDetail>{};
        for (final id in ids) {
          final entry = data[id];
          if (entry is! Map) continue;
          final detail = SeriesDetail.fromPayload({
            'code': 0,
            'data': entry,
          }, requestedSeriesId: id);
          if (!detail.isEmpty) batch[id] = detail;
        }
        return batch;
      });
    } on Exception {
      parsed = <String, SeriesDetail>{};
    }
    final missing = ids.where((id) => !parsed.containsKey(id));
    if (missing.isEmpty) return parsed;
    // 缺项回落单条：批量口改字段、掉了一个 id、或者整批失败都走这里。
    final out = Map<String, SeriesDetail>.from(parsed);
    for (final id in missing) {
      final single = await seriesDetail(id);
      if (!single.isEmpty) out[id] = single;
    }
    return out;
  }

  Future<List<RelatedSeries>> relatedSeries(String seriesId) async {
    final response = await _get(
      _url('/api/v1/series/${Uri.encodeComponent(seriesId)}/related', {}),
    );
    final status = response.statusCode;
    final bytes = response.bodyBytes;
    return Isolate.run(
      () => RelatedSeries.fromPayload(
        _decodeEnvelope(status, bytes),
        currentSeriesId: seriesId,
      ),
    );
  }

  /// Returns comic pages in backend order with absolute HTTP(S) URLs.
  Future<List<ComicImage>> comicImages(String itemId, {String? bookId}) async {
    final result = await _sendWithMeta(
      _contentUrl(itemId, tab: '漫画', bookId: bookId),
      timeout: _comicTimeout,
    );
    final statusCode = result.response.statusCode;
    final bodyBytes = result.response.bodyBytes;
    final baseUrl = result.resourceBase ?? _resourceBase;
    return Isolate.run(() {
      try {
        return parseComicImages(
          _decodeEnvelope(statusCode, bodyBytes),
          baseUrl: baseUrl,
        );
      } on FormatException catch (error) {
        throw ApiException(error.message);
      }
    });
  }

  /// Text-reader variant that combines JSON decode, nested content lookup and
  /// HTML cleanup in one background-isolate pass.
  Future<String> contentText(
    String itemId, {
    String tab = '小说',
    Duration? timeout,
  }) async {
    final r = await _get(_contentUrl(itemId, tab: tab), timeout: timeout);
    final statusCode = r.statusCode;
    final bodyBytes = r.bodyBytes;
    return Isolate.run(() {
      final payload = _decodeEnvelope(statusCode, bodyBytes);
      return _extractChapterText(payload);
    });
  }

  // Note: 图文接口的解密标记与旧缓存升级见
  // .agents/notes/implemented/bug-fix/2026-09-10-reader-illustrations.md
  //
  // [allowPlainTextFallback] stays on for the reader: a temporarily unavailable
  // illustrated source must not make a chapter unreadable. Downloads turn it
  // off so they never silently fall back to the legacy text route, which can
  // answer HTTP 200 with an empty body; the failure then carries the real cause.
  Future<ChapterContent> chapterContent(
    String itemId, {
    bool allowPlainTextFallback = true,
  }) async {
    final stopwatch = Stopwatch()..start();
    try {
      final result = await _sendWithMeta(
        _url('/api/v1/chapters/${Uri.encodeComponent(itemId)}/novel', {}),
      );
      final status = result.response.statusCode;
      final bytes = result.response.bodyBytes;
      final baseUrl = result.resourceBase ?? _resourceBase;
      return await Isolate.run(() {
        final payload = _decodeEnvelope(status, bytes);
        final data = payload['data'];
        // Older backends return code=0 with ciphertext still in content.
        // Only consume a chapter the backend explicitly decrypted successfully.
        if (data is! Map ||
            data['content_decrypted'] != true ||
            data['content'] is! String) {
          throw const ApiException('图文正文尚未解密');
        }
        final content = parseChapterContent(
          data['content'] as String,
          baseUrl: baseUrl,
        );
        if (content.isEmpty) throw const ApiException('正文为空');
        return content;
      });
    } on Exception {
      if (!allowPlainTextFallback) rethrow;
      // Keep text available if the illustrated source is temporarily down.
      // The cache records this as incomplete, allowing a later visit to retry.
      // A slow illustrated answer must not stack a second full timeout on top:
      // the fallback inherits the remaining budget (floored so a fast failure
      // still gets a real attempt), keeping the worst case near one timeout
      // instead of two.
      final remaining = _timeout - stopwatch.elapsed;
      final text = await contentText(
        itemId,
        timeout: remaining > const Duration(seconds: 5)
            ? remaining
            : const Duration(seconds: 5),
      );
      if (text.trim().isEmpty) throw const ApiException('正文为空');
      return ChapterContent.fromPlainText(text);
    }
  }

  /// Real homepage recommendations (the Flutter home page previously used a
  /// search for the literal word "推荐", which is not a recommendation API).
  ///
  /// [sessionId] must be echoed back when paging a tab (e.g. tab_type=8 看剧):
  /// the upstream binds the session to the device that opened it, and the
  /// backend pins that device across pages so pagination does not 101116.
  Future<Map<String, dynamic>> homepageRecommend({
    int tabType = 2,
    int offset = 0,
    String? sessionId,
    int? tabIndex,
    int? lastTabIndex,
  }) async {
    final r = await _get(
      _homepageUrl(
        tabType,
        offset,
        sessionId,
        tabIndex: tabIndex,
        lastTabIndex: lastTabIndex,
      ),
    );
    return _decodeAsync(r);
  }

  /// Homepage variant that combines envelope decoding, recursive card
  /// extraction and cursor scanning in a single isolate hop.
  ///
  /// 官方短剧 feed 是**两段**：`/reading/bookapi/bookmall/tab` 只给出这个 tab 的
  /// cell（`cell_id_str`）和 session，视频流本身由
  /// `/reading/bookapi/bookmall/cell/change` 返回
  /// （`com/dragon/read/shortvideo/common/c.java`）。所以视频 tab 在第一段之后
  /// 追加第二段；第二段拿不到就退回第一段的结果，老后端没有第二段时行为不变。
  Future<HomepagePage> homepagePage({
    int tabType = 2,
    int offset = 0,
    String? sessionId,
    int? tabIndex,
    int? lastTabIndex,
  }) async {
    // 翻页时第一段只是用来开 cell 的：它的游标和视频流不是一回事，而且把第二段
    // 的 session 再传给 tab 接口会被上游拒掉（客户端表现为 SERVICE_ERROR）。所以
    // 已经知道 cell 的翻页直接打第二段。
    final cachedCellId = _seriesCellIds[tabType];
    final strictSeriesFlow = _strictSeriesFlowTabs.contains(tabType);
    if (offset > 0 &&
        _seriesFlowTabs.contains(tabType) &&
        strictSeriesFlow &&
        (cachedCellId == null || cachedCellId.isEmpty)) {
      // 听书翻页必须带首屏拿到的 cell_id 直接打第二段；没有它宁可报错，
      // 也不能退回第一段把首屏内容当成下一页。
      throw StateError('听书续页缺少 cell_id');
    }
    if (offset > 0 &&
        cachedCellId != null &&
        cachedCellId.isNotEmpty &&
        _seriesFlowTabs.contains(tabType)) {
      final flow = await _seriesFlowPage(
        tabType: tabType,
        cellId: cachedCellId,
        offset: offset,
        sessionId: sessionId,
        strict: strictSeriesFlow,
      );
      if (flow != null) return flow;
    }
    final r = await _get(
      _homepageUrl(
        tabType,
        offset,
        sessionId,
        tabIndex: tabIndex,
        lastTabIndex: lastTabIndex,
      ),
    );
    final statusCode = r.statusCode;
    final bodyBytes = r.bodyBytes;
    final tab = await Isolate.run(() {
      final payload = _decodeEnvelope(statusCode, bodyBytes);
      int? nextOffset;
      String? nextSessionId;
      var selectedPayload = payload;
      final tabs = <HomeTabItem>[];
      var tabScoped = false;
      int? answeredTabType;
      String? selectedCellId;
      final data = payload['data'];
      if (data is Map) {
        final tabItems = data['tab_item'];
        if (tabItems is List) {
          tabScoped = true;
          selectedPayload = <String, dynamic>{};
          for (final raw in tabItems) {
            if (raw is! Map) continue;
            // 顶栏分类：官方用服务端 title 当名字、tab_type 当身份，这里照抄。
            final rawType = raw['tab_type'];
            final rawTitle = raw['title'];
            if (rawType is num && rawTitle is String && rawTitle.isNotEmpty) {
              tabs.add(HomeTabItem(type: rawType.toInt(), title: rawTitle));
            }
            if (raw['tab_type']?.toString() != '$tabType') {
              continue;
            }
            selectedPayload = Map<String, dynamic>.from(raw);
            answeredTabType = rawType is num ? rawType.toInt() : tabType;
            selectedCellId ??= _firstStringField(
              selectedPayload,
              'cell_id_str',
            );
            final candidate = raw['next_offset'];
            if (candidate is num &&
                candidate.toInt() > offset &&
                (nextOffset == null || candidate.toInt() > nextOffset)) {
              nextOffset = candidate.toInt();
            }
            final candidateSession = raw['session_id'];
            if (candidateSession is String && candidateSession.isNotEmpty) {
              nextSessionId = candidateSession;
            }
          }
        }
      }
      final items = parseMediaItems(
        selectedPayload,
        kind: tabType == 24
            ? 'manju'
            : tabType == 5
            ? 'audio'
            : null,
      );
      final cells = parseHomeCells(selectedPayload);
      return (
        page: HomepagePage(
          items: items,
          cells: cells,
          tabs: tabs,
          nextOffset: nextOffset,
          sessionId: nextSessionId,
          answeredTabType: answeredTabType,
          tabScoped: tabScoped,
        ),
        // 数字型 `cell_id` 在 JSON 里是 double，会被精度截断成上游认不出的值，
        // 必须取 `cell_id_str`。优先取被回答那个 tab 自己的 cell，避免分类表
        // 里排在前面的别的 tab 把它的 cell_id 抢走；听书在响应明确回答别的
        // 分类时不拿顶层 cell_id 兜底，其他频道保持原有兼容行为。
        cellId:
            selectedCellId ??
            ((!tabScoped ||
                    answeredTabType == tabType ||
                    !_strictSeriesFlowTabs.contains(tabType))
                ? _firstStringField(payload, 'cell_id_str')
                : null),
      );
    });
    if (!_seriesFlowTabs.contains(tabType)) return tab.page;
    // 翻页时上面已经拿第二段试过一次（同一个参数），失败就别再打一遍。
    if (offset > 0 && cachedCellId != null && cachedCellId.isNotEmpty) {
      return tab.page;
    }
    final cellId = tab.cellId ?? _seriesCellIds[tabType];
    if (cellId == null || cellId.isEmpty) {
      if (strictSeriesFlow) {
        throw StateError('听书分类流没有 cell_id');
      }
      return tab.page;
    }
    _seriesCellIds[tabType] = cellId;
    final flow = await _seriesFlowPage(
      tabType: tabType,
      cellId: cellId,
      offset: offset,
      // 第一段刚开的 session 一并带上：后端据此把第二段钉在同一台设备上
      // （上游否则回 101116）。
      sessionId: sessionId ?? tab.page.sessionId,
      strict: strictSeriesFlow,
    );
    return flow ?? tab.page;
  }

  /// 走官方第二段（`bookmall/cell/change`）拉流。
  ///
  /// [strict] 为 true（听书）时失败直接抛出、空页也照实返回，由调用方决定
  /// 报错或结束；否则保持短剧频道的可选增强语义：失败或空页返回 null，
  /// 由调用方退回第一段。
  Future<HomepagePage?> _seriesFlowPage({
    required int tabType,
    required String cellId,
    required int offset,
    String? sessionId,
    bool strict = false,
  }) async {
    try {
      final url = _seriesFlowUrl(
        tabType: tabType,
        cellId: cellId,
        offset: offset,
        sessionId: sessionId,
      );
      final r = await _get(url);
      final statusCode = r.statusCode;
      final bodyBytes = r.bodyBytes;
      return await Isolate.run(() {
        final payload = _decodeEnvelope(statusCode, bodyBytes);
        final items = parseMediaItems(
          payload,
          // The second segment is a mixed recommendation stream. Let the card
          // metadata decide whether each item is a video, book, audio book,
          // manga or manju; forcing `video` here turns a book card into a
          // request for `/api/v1/videos/<book-id>`.
          kind: tabType == 24
              ? 'manju'
              : tabType == 5
              ? 'audio'
              : null,
        );
        if (items.isEmpty && !strict) return null;
        final cells = parseHomeCells(payload);
        int? nextOffset;
        String? nextSessionId;
        final data = payload['data'];
        if (data is Map) {
          final candidate = data['next_offset'];
          final hasMore = data['has_more'];
          if (candidate is num &&
              candidate.toInt() > offset &&
              hasMore != false) {
            nextOffset = candidate.toInt();
          }
          final candidateSession = data['session_id'];
          if (candidateSession is String && candidateSession.isNotEmpty) {
            nextSessionId = candidateSession;
          }
        }
        return HomepagePage(
          items: items,
          cells: cells,
          nextOffset: nextOffset,
          sessionId: nextSessionId,
          // 第二段本来就是我们拿着这个分类的 `cell_id` 换来的流，归属由
          // 请求本身确定，不需要响应再声明一遍。
          answeredTabType: tabType,
          tabScoped: true,
        );
      });
    } catch (error) {
      if (strict) {
        AppLog.w('series-feed', '第二段拉取失败: $error');
        rethrow;
      }
      // 第二段是可选增强：失败就退回第一段。但静默吞掉异常会让「为什么没生效」
      // 变成谜案，所以写进应用日志（设置 → 服务 → 日志 可见），不再只靠断言。
      AppLog.w('series-feed', '第二段拉取失败，已回退第一段: $error');
      return null;
    }
  }

  String _seriesFlowUrl({
    required int tabType,
    required String cellId,
    required int offset,
    String? sessionId,
  }) {
    final audio = tabType == 5;
    return _url('/api/v1/recommend/series-feed', {
      'cell_id': cellId,
      'tab_type': '$tabType',
      // 听书官方 HAR：client_template=12；短剧频道保持 2。
      'client_template': audio ? '12' : '2',
      'client_req_type': '2',
      'offset': '$offset',
      // 听书首屏和翻页都发 GetMore(1)；短剧首屏 ChangeFilter(2)、翻页 GetMore(1)
      // （官方 `c.java` 的 q()/m() 两个分支）。
      'unlimited_selector_change_type': audio ? '1' : (offset > 0 ? '1' : '2'),
      // 官方听书 HAR 还带 change_type=0 / algo_type=167。当前 core 不转发这
      // 两个参数；客户端先按 HAR 对齐，core 补齐后即可直达上游。
      if (audio) 'change_type': '0',
      if (audio) 'algo_type': '167',
      if (sessionId != null && sessionId.isNotEmpty) 'session_id': sessionId,
    });
  }

  /// 真人剧频道榜单流：复用 `GET /api/v1/recommend/series-feed` 对应上游
  /// `bookmall/cell/change/v`（`cell_id=7470092475068071998`、`tab_type=26`、
  /// `selected_items=playlet`），支持二级榜单切换、三级题材筛选参数透传
  /// 以及基于 `offset` + `session_id` + `filter_ids` 的连续翻页。
  Future<RealDramaPageResult> realDramaFeed({
    String boardId = kDefaultRealDramaBoardId,
    String? panelSelectedItem,
    int offset = 0,
    String? sessionId,
    List<String> filterIds = const [],
  }) async {
    final trimmedFilterIds = filterIds.length > 120
        ? filterIds.sublist(filterIds.length - 120)
        : filterIds;
    final url = _url('/api/v1/recommend/series-feed', {
      'cell_id': kRealDramaCellId,
      'tab_type': '$kRealDramaTabType',
      'selected_items': kRealDramaSelectedItem,
      if (boardId.isNotEmpty) 'sub_selected_items': boardId,
      if (panelSelectedItem != null && panelSelectedItem.isNotEmpty)
        'panel_selected_items': panelSelectedItem,
      'client_template': '2',
      'client_req_type': '2',
      'offset': '$offset',
      'unlimited_selector_change_type': offset > 0 ? '1' : '2',
      if (sessionId != null && sessionId.isNotEmpty) 'session_id': sessionId,
      if (trimmedFilterIds.isNotEmpty) 'filter_ids': trimmedFilterIds.join(','),
    });
    final r = await _get(url);
    final statusCode = r.statusCode;
    final bodyBytes = r.bodyBytes;
    return Isolate.run(() {
      final payload = _decodeEnvelope(statusCode, bodyBytes);
      return parseRealDramaPage(payload, currentOffset: offset);
    });
  }

  /// 服务端频道表（F08）：官方 `GET /reading/bookapi/bookmall/tab/v`
  /// 的 `data.tab_item`（`TabDataList.tabItem`）+ `data.tab_index`
  /// （官方默认选中下标），客户端在 `m0.java:3051-3089` 把 `title` 当频道名、
  /// `tab_type` 当类型。失败/空表返回空表，由调用方回落到既有频道表。
  ///
  /// `tabType` 传当前频道的 `tab_type`；`lastTabType` 传上次选中频道的
  /// `tab_type`（官方存 SP `last_tab_type`，无值 -1），服务端用它算
  /// `tab_index` 续接用户位置。
  Future<ChannelTable> channelTabs({
    int tabType = 16,
    int lastTabType = -1,
  }) async {
    try {
      final r = await _get(
        _url('/api/v1/recommend/channels', {
          'tab_type': '$tabType',
          'last_tab_type': '$lastTabType',
        }),
      );
      final statusCode = r.statusCode;
      final bodyBytes = r.bodyBytes;
      return await Isolate.run(() {
        try {
          final payload = _decodeEnvelope(statusCode, bodyBytes);
          return ChannelTable.fromPayload(payload);
        } catch (_) {
          return ChannelTable.empty;
        }
      });
    } catch (_) {
      return ChannelTable.empty;
    }
  }

  String _homepageUrl(
    int tabType,
    int offset,
    String? sessionId, {
    int? tabIndex,
    int? lastTabIndex,
  }) => _url('/api/v1/recommend/homepage', {
    'tab_type': '$tabType',
    'offset': '$offset',
    // 上游按 `tab_index` 决定回哪个 tab 的 `cell_data`；只带 `tab_type` 时
    // 后端补 0，等于永远要推荐流的区块（「听书」会显示推荐榜）。官方请求
    // 模型里 `tabIndex`/`lastTabIndex` 都是正式字段
    // （J:rpc/model/BookstoreTabRequest.java:130,182）。
    if (tabIndex != null) 'tab_index': '$tabIndex',
    if (lastTabIndex != null) 'last_tab_index': '$lastTabIndex',
    if (sessionId != null && sessionId.isNotEmpty) 'session_id': sessionId,
  });

  /// Health check.
  Future<bool> health() async {
    try {
      final r = await _get(
        '$_base/health',
        timeout: const Duration(seconds: 3),
      );
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }
}

class _TransportResult {
  const _TransportResult(this.response, this.resourceBase);

  final http.Response response;
  final String? resourceBase;
}

String? _errorMessageFromBody(List<int> bodyBytes) {
  if (bodyBytes.isEmpty) return null;
  try {
    final decoded = jsonDecode(utf8.decode(bodyBytes));
    if (decoded is Map) {
      final payload = Map<String, dynamic>.from(decoded);
      for (final key in ['error', 'message']) {
        final value = payload[key];
        if (value is String && value.trim().isNotEmpty) return value.trim();
      }
    }
  } catch (_) {
    // Not a JSON error envelope; keep the HTTP status as the message.
  }
  return null;
}

Map<String, dynamic> _decodeEnvelope(int statusCode, List<int> bodyBytes) {
  if (statusCode != 200) {
    throw ApiException(
      _errorMessageFromBody(bodyBytes) ?? 'HTTP $statusCode',
      statusCode: statusCode,
    );
  }
  final decoded = jsonDecode(utf8.decode(bodyBytes));
  if (decoded is! Map) throw ApiException('响应格式错误');
  final payload = Map<String, dynamic>.from(decoded);
  // The web bridge uses code=200; REST upstream-compatible endpoints use
  // code=0. Both are successful envelopes.
  //
  // The "unavailable" codes are exempted rather than thrown: they mean "this
  // item has no subtitles / no paragraph comments", which the subtitle and
  // chapter-idea callers answer with an empty result. Throwing here made their
  // `isUnavailableCode`/`isUnavailableIdeaCode` guards unreachable dead code -
  // they only ever saw the exception path.
  if (payload['code'] != null &&
      payload['code'] != 200 &&
      payload['code'] != 0 &&
      !isUnavailableCode(payload['code']) &&
      !isUnavailableIdeaCode(payload['code'])) {
    final code = payload['code'];
    throw ApiException(
      '${payload['message'] ?? '请求失败'}',
      upstreamCode: code is int ? code : int.tryParse('$code'),
    );
  }
  if (payload['success'] == false) {
    throw ApiException('${payload['error'] ?? payload['message'] ?? '请求失败'}');
  }
  return payload;
}

SubtitleTrack _parseSubtitleTrackPayload(Map<String, dynamic> payload) {
  if (isUnavailableCode(payload['code'])) return SubtitleTrack.empty;

  dynamic data;
  if (payload.containsKey('data')) {
    data = payload['data'];
    if (data is Map && data['data'] is Map) data = data['data'];
  } else if (payload.containsKey('speech_text')) {
    // A few speech-text bridges return the data object without a wrapper.
    data = payload;
  } else {
    throw const FormatException('字幕轨响应缺少 data');
  }
  if (data == null) return SubtitleTrack.empty;
  if (data is! Map) throw const FormatException('字幕轨 data 类型错误');
  if (!data.containsKey('speech_text')) return SubtitleTrack.empty;

  final speechText = data['speech_text'];
  if (speechText == null) return SubtitleTrack.empty;
  if (speechText is! String) {
    throw const FormatException('字幕轨 speech_text 类型错误');
  }
  final track = SubtitleTrack.parse(speechText);
  if (speechText.trim().isNotEmpty && track.isEmpty) {
    throw const FormatException('字幕轨 speech_text 无法解析');
  }
  return track;
}

AudioTimeTrack _parseAudioTimeTrackPayload(
  Map<String, dynamic> payload, {
  required String audioItemId,
}) {
  if (isUnavailableCode(payload['code'])) return AudioTimeTrack.empty;
  if (!payload.containsKey('para_match_data') && !payload.containsKey('data')) {
    throw const FormatException('时间轴响应缺少 data');
  }
  final match = payload['para_match_data'] ?? payload['data'];
  if (match == null) return AudioTimeTrack.empty;
  if (match is! Map) throw const FormatException('时间轴 data 类型错误');

  final byAudio = match['audio_para_match_data'];
  if (byAudio != null && byAudio is! Map) {
    throw const FormatException('audio_para_match_data 类型错误');
  }

  final hasFlatPoints =
      match.containsKey('time_points') || match.containsKey('timePoints');
  final flatPoints = match['time_points'] ?? match['timePoints'];
  if (flatPoints != null && flatPoints is! List) {
    throw const FormatException('time_points 类型错误');
  }

  final track = AudioTimeTrack.fromPayload(payload, audioItemId: audioItemId);
  if (track.isNotEmpty) return track;

  if (byAudio is Map && byAudio.isNotEmpty) {
    final key = byAudio.containsKey(audioItemId)
        ? audioItemId
        : '${byAudio.keys.first}';
    final points = byAudio[key];
    if (points == null || (points is List && points.isEmpty)) {
      return AudioTimeTrack.empty;
    }
    if (points is! List) {
      throw const FormatException('audio_para_match_data 分片类型错误');
    }
    throw const FormatException('时间轴 points 无法解析');
  }

  if (hasFlatPoints) {
    if (flatPoints == null || (flatPoints is List && flatPoints.isEmpty)) {
      return AudioTimeTrack.empty;
    }
    throw const FormatException('时间轴 time_points 无法解析');
  }

  const emptyKeys = {
    'audio_para_match_data',
    'item_ids',
    'text_para_match_data',
  };
  if (match.keys.every(emptyKeys.contains)) {
    return AudioTimeTrack.empty;
  }
  throw const FormatException('时间轴响应缺少可识别字段');
}

String _extractChapterText(Map<String, dynamic> payload) {
  String visit(dynamic value, [int depth = 0]) {
    if (depth > 7 || value == null) return '';
    if (value is Map) {
      for (final key in ['content', 'text', 'article_content', 'body']) {
        final candidate = value[key];
        if (candidate is String && candidate.trim().isNotEmpty) {
          return normalizeChapterText(candidate);
        }
      }
      for (final nested in value.values) {
        final result = visit(nested, depth + 1);
        if (result.isNotEmpty) return result;
      }
    } else if (value is List) {
      for (final nested in value) {
        final result = visit(nested, depth + 1);
        if (result.isNotEmpty) return result;
      }
    }
    return '';
  }

  return visit(payload);
}

class ApiException implements Exception {
  final String message;
  final int? statusCode;
  final int? upstreamCode;

  const ApiException(this.message, {this.statusCode, this.upstreamCode});

  @override
  String toString() => message;
}

/// 递归找第一个非空的字符串字段。官方 feed 的 cell id 藏在深层 cell 里，且
/// 数字写法会丢精度，只能按名字取字符串值。
String? _firstStringField(dynamic node, String key, [int depth = 0]) {
  if (depth > 16 || node == null) return null;
  if (node is Iterable) {
    for (final child in node) {
      final found = _firstStringField(child, key, depth + 1);
      if (found != null) return found;
    }
    return null;
  }
  if (node is! Map) return null;
  final value = node[key];
  if (value is String && value.isNotEmpty) return value;
  if (value != null && value is num) return value.toString();
  for (final child in node.values) {
    final found = _firstStringField(child, key, depth + 1);
    if (found != null) return found;
  }
  return null;
}

/// 短剧 feed 里走官方第二段（`bookmall/cell/change`）的频道：推荐 16 / 看剧 8 /
/// 漫剧 24，以及听书 5（官方听书页同样由 `cell/change/v` 出卡片并翻页）。
///
/// 推荐频道尤其需要第二段：第一段只回 2 张卡且没有翻页游标，第二段回 5 张并给出游标
/// （实测 `series_title`/`video_data` 计数 2→5）。它的卡是模板卡（`show_type=407`），
/// 标题/封面走 `series_title`/`series_cover` 而不是 `title`/`cover`，且精确的系列 id
/// 在 `series_id_str`（数字型 `series_id` 已被上游截断）—— 这三处映射在
/// `models/media_item.dart` 的 `MediaItem.fromRaw` 里处理。
const _seriesFlowTabs = {5, 8, 16, 24};

/// 必须走第二段、且第二段失败不能退回第一段的频道：听书 5。
///
/// 听书首屏与续页的卡片都来自 `cell/change`；退回 `bookmall/tab` 只会拿到
/// 没有卡片/首屏游标的内容，续页失败时更不能把首屏数据当下一页追加。
const _strictSeriesFlowTabs = {5};
