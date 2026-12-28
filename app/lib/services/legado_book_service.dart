import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:http/http.dart' as http;

import '../models/legado_book_source.dart';
import 'legado_http_client.dart';
import 'legado_js_engine.dart';
import 'legado_rule_engine.dart';
import 'legado_source_store.dart';

/// Explore channel parsed from `LegadoBookSource.exploreUrl`.
class LegadoExploreChannel {
  const LegadoExploreChannel({required this.title, required this.url});

  final String title;
  final String url;
}

/// Book metadata parsed from Legado search / explore / bookInfo rules.
class LegadoBookItem {
  const LegadoBookItem({
    required this.sourceUrl,
    required this.sourceName,
    required this.bookUrl,
    required this.name,
    this.author = '',
    this.intro = '',
    this.kind = '',
    this.lastChapter = '',
    this.coverUrl = '',
    this.wordCount = '',
    this.tocUrl = '',
  });

  final String sourceUrl;
  final String sourceName;
  final String bookUrl;
  final String name;
  final String author;
  final String intro;
  final String kind;
  final String lastChapter;
  final String coverUrl;
  final String wordCount;
  final String tocUrl;

  /// Deterministic scoped book ID (`legado:<sourceHash12>:<bookUrlHash16>`)
  /// used to wire Legado books into `ShelfStore`, `LibraryStore`,
  /// `ChapterCacheStore`, and `ReaderPage` without colliding with Fanqie/Shuqi
  /// or WASM plugin books.
  String get scopedBookId {
    final sHash = sha256
        .convert(utf8.encode(sourceUrl.trim()))
        .toString()
        .substring(0, 12);
    final bHash = sha256
        .convert(utf8.encode(bookUrl.trim()))
        .toString()
        .substring(0, 16);
    return 'legado:$sHash:$bHash';
  }

  LegadoBookItem copyWith({
    String? name,
    String? author,
    String? intro,
    String? kind,
    String? lastChapter,
    String? coverUrl,
    String? wordCount,
    String? tocUrl,
  }) => LegadoBookItem(
    sourceUrl: sourceUrl,
    sourceName: sourceName,
    bookUrl: bookUrl,
    name: (name != null && name.isNotEmpty) ? name : this.name,
    author: (author != null && author.isNotEmpty) ? author : this.author,
    intro: (intro != null && intro.isNotEmpty) ? intro : this.intro,
    kind: (kind != null && kind.isNotEmpty) ? kind : this.kind,
    lastChapter: (lastChapter != null && lastChapter.isNotEmpty)
        ? lastChapter
        : this.lastChapter,
    coverUrl: (coverUrl != null && coverUrl.isNotEmpty)
        ? coverUrl
        : this.coverUrl,
    wordCount: (wordCount != null && wordCount.isNotEmpty)
        ? wordCount
        : this.wordCount,
    tocUrl: (tocUrl != null && tocUrl.isNotEmpty) ? tocUrl : this.tocUrl,
  );
}

/// Chapter entry parsed from `ruleToc`.
class LegadoChapterItem {
  const LegadoChapterItem({
    required this.index,
    required this.title,
    required this.url,
    this.isVolume = false,
    this.isVip = false,
  });

  final int index;
  final String title;
  final String url;
  final bool isVolume;
  final bool isVip;

  String get chapterId =>
      sha256.convert(utf8.encode(url.trim())).toString().substring(0, 20);
}

/// Decoded chapter content returned by `ruleContent` (including pagination).
class LegadoChapterContent {
  const LegadoChapterContent({
    required this.title,
    required this.paragraphs,
    required this.rawText,
  });

  final String title;
  final List<String> paragraphs;
  final String rawText;
}

/// Full-chain Legado book source execution service:
/// explore, search, book info, paginated TOC, paginated chapter content,
/// and real end-to-end invalid-source validation.
class LegadoBookService {
  LegadoBookService({http.Client? client, LegadoSourceStore? store})
    : _http = LegadoHttpClient(client: client, store: store) {
    _js = LegadoJsEngine(httpClient: _http, store: store);
    _rules = LegadoRuleEngine(jsEngine: _js);
  }

  static final LegadoBookService instance = LegadoBookService();

  static const int maxPaginationPages = 20;

  final LegadoHttpClient _http;
  late final LegadoJsEngine _js;
  late final LegadoRuleEngine _rules;

  LegadoRuleEngine get ruleEngine => _rules;
  LegadoJsEngine get jsEngine => _js;

  void close() => _http.close();

  /// Parse `source.exploreUrl` supporting plain `Name::URL` lines, JSON array
  /// `[{"title":"...","url":"..."}]`, and dynamic `@js:` / `<js>` scripts.
  Future<List<LegadoExploreChannel>> parseExploreChannels(
    LegadoBookSource source,
  ) async {
    var raw = source.exploreUrl.trim();
    if (raw.isEmpty) return const [];

    if (raw.startsWith('@js:') || raw.startsWith('<js>')) {
      final ctx = LegadoJsContext(
        source: source,
        baseUrl: source.bookSourceUrl,
      );
      final jsCode = raw.startsWith('@js:')
          ? raw.substring(4)
          : raw.replaceAll(RegExp(r'^<js>|</js>$', caseSensitive: false), '');
      final evaluated = await _js.eval(jsCode, ctx);
      raw = evaluated?.toString().trim() ?? '';
    }
    if (raw.isEmpty) return const [];

    final out = <LegadoExploreChannel>[];
    if (raw.startsWith('[')) {
      try {
        final list = jsonDecode(raw);
        if (list is List) {
          for (final item in list) {
            if (item is Map) {
              final title = (item['title'] ?? '').toString().trim();
              final url = (item['url'] ?? '').toString().trim();
              if (title.isNotEmpty && url.isNotEmpty) {
                out.add(LegadoExploreChannel(title: title, url: url));
              }
            }
          }
          return out;
        }
      } catch (_) {}
    }

    for (final line in raw.split(RegExp(r'[\r\n&&]+'))) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      final sep = trimmed.indexOf('::');
      if (sep <= 0) continue;
      final title = trimmed.substring(0, sep).trim();
      final url = trimmed.substring(sep + 2).trim();
      if (title.isNotEmpty && url.isNotEmpty) {
        out.add(LegadoExploreChannel(title: title, url: url));
      }
    }
    return out;
  }

  Future<LegadoRequestSpec> _prepareRequestSpec(
    String rawTemplate, {
    required LegadoBookSource source,
    required LegadoJsContext ctx,
    String key = '',
    int page = 1,
  }) async {
    var template = rawTemplate.trim();
    if (template.startsWith('@js:')) {
      final res = await _js.eval(template.substring(4), ctx);
      template = res?.toString().trim() ?? '';
    } else if (RegExp(
      r'<js>[\s\S]*?</js>',
      caseSensitive: false,
    ).hasMatch(template)) {
      // Support `<js>...</js>/search/?keyword={{key}}` prefix blocks
      // (used by community sources such as hetushu for startBrowserAwait).
      final matches = RegExp(
        r'<js>([\s\S]*?)</js>',
        caseSensitive: false,
      ).allMatches(template).toList();
      final sb = StringBuffer();
      var cursor = 0;
      for (final m in matches) {
        sb.write(template.substring(cursor, m.start));
        final jsBody = (m.group(1) ?? '').trim();
        if (jsBody.isNotEmpty) {
          final res = await _js.eval(jsBody, ctx);
          final trailing = template.substring(m.end).trim();
          if (res != null &&
              res.toString().trim().isNotEmpty &&
              trailing.isEmpty) {
            sb.write(res.toString().trim());
          }
        }
        cursor = m.end;
      }
      sb.write(template.substring(cursor));
      template = sb.toString().trim();
    } else if (template.contains('{{') && template.contains('}}')) {
      // Evaluate JS expressions inside `{{...}}` while preserving `{{key}}` /
      // `{{page}}` so URL charset encoding works properly.
      final matches = RegExp(
        r'\{\{([\s\S]*?)\}\}',
      ).allMatches(template).toList();
      final sb = StringBuffer();
      var last = 0;
      for (final m in matches) {
        sb.write(template.substring(last, m.start));
        final inner = (m.group(1) ?? '').trim();
        if (inner == 'key' || inner == 'page' || inner == 'baseUrl') {
          sb.write(m.group(0));
        } else if (inner.startsWith('@get:')) {
          final k = inner
              .substring(5)
              .trim()
              .replaceAll('{', '')
              .replaceAll('}', '');
          sb.write(ctx.variables[k] ?? '');
        } else if (inner.startsWith('@@')) {
          final v = await _rules.evalString(
            inner.substring(2),
            content: ctx.content,
            ctx: ctx,
          );
          sb.write(v);
        } else {
          final v = await _js.eval(inner, ctx);
          sb.write(v?.toString() ?? '');
        }
        last = m.end;
      }
      sb.write(template.substring(last));
      template = sb.toString();
    }

    final srcHeaders = LegadoHttpClient.parseHeaderString(source.header);
    return LegadoHttpClient.buildRequestSpec(
      template,
      baseUrl: ctx.baseUrl,
      key: key,
      page: page,
      variables: ctx.variables,
      sourceHeaders: srcHeaders,
    );
  }

  /// Search books on a single Legado [source].
  Future<List<LegadoBookItem>> search(
    LegadoBookSource source,
    String keyword, {
    int page = 1,
  }) async {
    final rule = source.ruleSearch;
    if (!source.supportsSearch || rule == null) {
      throw StateError('书源「${source.bookSourceName}」未配置搜索规则');
    }
    final ctx = LegadoJsContext(
      source: source,
      baseUrl: source.bookSourceUrl,
      key: keyword,
      page: page,
    );
    final spec = await _prepareRequestSpec(
      source.searchUrl,
      source: source,
      ctx: ctx,
      key: keyword,
      page: page,
    );
    final resp = await _http.send(spec, source: source);
    ctx.baseUrl = resp.url;
    ctx.content = resp.body;

    final elements = await _rules.evalElements(
      rule.bookList,
      content: resp.body,
      ctx: ctx,
    );
    final items = <LegadoBookItem>[];
    for (final el in elements) {
      final name = await _rules.evalString(rule.name, content: el, ctx: ctx);
      final bookUrl = await _rules.evalString(
        rule.bookUrl,
        content: el,
        ctx: ctx,
        isUrl: true,
      );
      if (name.isEmpty || bookUrl.isEmpty) continue;
      items.add(
        LegadoBookItem(
          sourceUrl: source.bookSourceUrl,
          sourceName: source.bookSourceName,
          bookUrl: bookUrl,
          name: name,
          author: await _rules.evalString(rule.author, content: el, ctx: ctx),
          intro: await _rules.evalString(rule.intro, content: el, ctx: ctx),
          kind: await _rules.evalString(rule.kind, content: el, ctx: ctx),
          lastChapter: await _rules.evalString(
            rule.lastChapter,
            content: el,
            ctx: ctx,
          ),
          coverUrl: await _rules.evalString(
            rule.coverUrl,
            content: el,
            ctx: ctx,
            isUrl: true,
          ),
          wordCount: await _rules.evalString(
            rule.wordCount,
            content: el,
            ctx: ctx,
          ),
        ),
      );
    }
    return items;
  }

  /// Fetch books from a single explore channel URL.
  Future<List<LegadoBookItem>> explore(
    LegadoBookSource source,
    String channelUrl, {
    int page = 1,
  }) async {
    final re = source.ruleExplore;
    final rs = source.ruleSearch;
    final bookListRule = (re?.bookList.isNotEmpty ?? false)
        ? re!.bookList
        : (rs?.bookList ?? '');
    if (bookListRule.isEmpty) {
      throw StateError('书源「${source.bookSourceName}」未配置发现解析规则');
    }
    final ctx = LegadoJsContext(
      source: source,
      baseUrl: source.bookSourceUrl,
      page: page,
    );
    final spec = await _prepareRequestSpec(
      channelUrl,
      source: source,
      ctx: ctx,
      page: page,
    );
    final resp = await _http.send(spec, source: source);
    ctx.baseUrl = resp.url;
    ctx.content = resp.body;

    String pick(String? a, String? b) =>
        (a != null && a.isNotEmpty) ? a : (b ?? '');

    final elements = await _rules.evalElements(
      bookListRule,
      content: resp.body,
      ctx: ctx,
    );
    final items = <LegadoBookItem>[];
    for (final el in elements) {
      final name = await _rules.evalString(
        pick(re?.name, rs?.name),
        content: el,
        ctx: ctx,
      );
      final bookUrl = await _rules.evalString(
        pick(re?.bookUrl, rs?.bookUrl),
        content: el,
        ctx: ctx,
        isUrl: true,
      );
      if (name.isEmpty || bookUrl.isEmpty) continue;
      items.add(
        LegadoBookItem(
          sourceUrl: source.bookSourceUrl,
          sourceName: source.bookSourceName,
          bookUrl: bookUrl,
          name: name,
          author: await _rules.evalString(
            pick(re?.author, rs?.author),
            content: el,
            ctx: ctx,
          ),
          intro: await _rules.evalString(
            pick(re?.intro, rs?.intro),
            content: el,
            ctx: ctx,
          ),
          kind: await _rules.evalString(
            pick(re?.kind, rs?.kind),
            content: el,
            ctx: ctx,
          ),
          lastChapter: await _rules.evalString(
            pick(re?.lastChapter, rs?.lastChapter),
            content: el,
            ctx: ctx,
          ),
          coverUrl: await _rules.evalString(
            pick(re?.coverUrl, rs?.coverUrl),
            content: el,
            ctx: ctx,
            isUrl: true,
          ),
          wordCount: await _rules.evalString(
            pick(re?.wordCount, rs?.wordCount),
            content: el,
            ctx: ctx,
          ),
        ),
      );
    }
    return items;
  }

  /// Fetch and enrich book details (`ruleBookInfo`), including optional `tocUrl`.
  Future<LegadoBookItem> bookInfo(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async {
    final rule = source.ruleBookInfo;
    if (rule == null) return book;

    final ctx = LegadoJsContext(
      source: source,
      baseUrl: book.bookUrl,
      book: {
        'name': book.name,
        'author': book.author,
        'bookUrl': book.bookUrl,
        'tocUrl': book.tocUrl,
      },
    );
    final spec = await _prepareRequestSpec(
      book.bookUrl,
      source: source,
      ctx: ctx,
    );
    final resp = await _http.send(spec, source: source);
    ctx.baseUrl = resp.url;
    ctx.content = resp.body;

    dynamic body = resp.body;
    if (rule.init.trim().isNotEmpty) {
      final inited = await _rules.evalString(
        rule.init,
        content: body,
        ctx: ctx,
      );
      if (inited.isNotEmpty) body = inited;
    }

    Future<String> safeEval(String r, {bool isUrl = false}) async {
      if (r.trim().isEmpty) return '';
      try {
        return await _rules.evalString(
          r,
          content: body,
          ctx: ctx,
          isUrl: isUrl,
        );
      } catch (_) {
        return '';
      }
    }

    return book.copyWith(
      name: await safeEval(rule.name),
      author: await safeEval(rule.author),
      intro: await safeEval(rule.intro),
      kind: await safeEval(rule.kind),
      lastChapter: await safeEval(rule.lastChapter),
      coverUrl: await safeEval(rule.coverUrl, isUrl: true),
      wordCount: await safeEval(rule.wordCount),
      tocUrl: await safeEval(rule.tocUrl, isUrl: true),
    );
  }

  /// Fetch full chapter directory (`ruleToc`), following `nextTocUrl`
  /// pagination with cycle and max-page protection.
  Future<List<LegadoChapterItem>> toc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async {
    final rule = source.ruleToc;
    if (rule == null || rule.chapterList.trim().isEmpty) {
      throw StateError('书源「${source.bookSourceName}」未配置目录规则');
    }

    final startUrl = book.tocUrl.isNotEmpty ? book.tocUrl : book.bookUrl;
    final chapters = <LegadoChapterItem>[];
    final visited = <String>{};
    final queue = <String>[startUrl];

    while (queue.isNotEmpty && visited.length < maxPaginationPages) {
      final currentUrl = queue.removeAt(0);
      if (currentUrl.isEmpty || !visited.add(currentUrl)) continue;

      final ctx = LegadoJsContext(
        source: source,
        baseUrl: currentUrl,
        book: {
          'name': book.name,
          'author': book.author,
          'bookUrl': book.bookUrl,
          'tocUrl': startUrl,
        },
      );
      final spec = await _prepareRequestSpec(
        currentUrl,
        source: source,
        ctx: ctx,
      );
      final resp = await _http.send(spec, source: source);
      ctx.baseUrl = resp.url;
      ctx.content = resp.body;

      dynamic body = resp.body;
      if (rule.preUpdateJs.trim().isNotEmpty) {
        ctx.result = body;
        final updated = await _js.eval(rule.preUpdateJs, ctx);
        if (updated != null && updated.toString().isNotEmpty) {
          body = updated.toString();
        }
      }

      final elements = await _rules.evalElements(
        rule.chapterList,
        content: body,
        ctx: ctx,
      );
      for (final el in elements) {
        final title = await _rules.evalString(
          rule.chapterName,
          content: el,
          ctx: ctx,
        );
        final url = await _rules.evalString(
          rule.chapterUrl,
          content: el,
          ctx: ctx,
          isUrl: true,
        );
        if (title.isEmpty) continue;
        if (rule.chapterUrl.trim().isNotEmpty && url.isEmpty) {
          continue;
        }
        final resolvedUrl = url.isNotEmpty ? url : resp.url;
        chapters.add(
          LegadoChapterItem(
            index: chapters.length,
            title: title,
            url: resolvedUrl,
          ),
        );
      }

      if (rule.nextTocUrl.trim().isNotEmpty) {
        final nextUrls = await _rules.evalStringList(
          rule.nextTocUrl,
          content: body,
          ctx: ctx,
          isUrl: true,
        );
        for (final nu in nextUrls) {
          if (nu.isNotEmpty && !visited.contains(nu) && !queue.contains(nu)) {
            queue.add(nu);
          }
        }
      }
    }

    return chapters;
  }

  /// Fetch chapter text (`ruleContent`), following `nextContentUrl` pagination
  /// and applying `replaceRegex` cleanup into clean reader paragraphs.
  Future<LegadoChapterContent> content(
    LegadoBookSource source,
    LegadoBookItem book,
    LegadoChapterItem chapter,
  ) async {
    final rule = source.ruleContent;
    if (rule == null || rule.content.trim().isEmpty) {
      throw StateError('书源「${source.bookSourceName}」未配置正文规则');
    }

    final visited = <String>{};
    final parts = <String>[];
    String? nextUrl = chapter.url;
    var resolvedTitle = chapter.title;

    while (nextUrl != null &&
        nextUrl.isNotEmpty &&
        visited.length < maxPaginationPages &&
        visited.add(nextUrl)) {
      final ctx = LegadoJsContext(
        source: source,
        baseUrl: nextUrl,
        book: {
          'name': book.name,
          'author': book.author,
          'bookUrl': book.bookUrl,
        },
        chapter: {
          'title': chapter.title,
          'url': chapter.url,
          'index': chapter.index,
        },
      );
      var spec = await _prepareRequestSpec(nextUrl, source: source, ctx: ctx);
      if (!spec.useWebView &&
          (rule.webJs.trim().isNotEmpty ||
              rule.sourceRegex.trim().isNotEmpty)) {
        spec = LegadoRequestSpec(
          url: spec.url,
          method: spec.method,
          body: spec.body,
          headers: spec.headers,
          charsetName: spec.charsetName,
          useWebView: true,
          webJs: rule.webJs.trim(),
          sourceRegex: rule.sourceRegex.trim(),
        );
      }
      final resp = await _http.send(spec, source: source);
      ctx.baseUrl = resp.url;
      ctx.content = resp.body;

      if (visited.length == 1 && rule.title.trim().isNotEmpty) {
        final t = await _rules.evalString(
          rule.title,
          content: resp.body,
          ctx: ctx,
        );
        if (t.isNotEmpty) resolvedTitle = t;
      }

      var chunk = await _rules.evalString(
        rule.content,
        content: resp.body,
        ctx: ctx,
      );
      chunk = chunk.length < 64 * 1024
          ? _htmlToPlainText(chunk)
          : await compute(_htmlToPlainText, chunk);
      if (chunk.isNotEmpty) parts.add(chunk);

      if (rule.nextContentUrl.trim().isNotEmpty) {
        final nextList = await _rules.evalStringList(
          rule.nextContentUrl,
          content: resp.body,
          ctx: ctx,
          isUrl: true,
        );
        nextUrl = nextList.isNotEmpty ? nextList.first : null;
      } else {
        nextUrl = null;
      }
    }

    var fullText = parts.join('\n');
    if (rule.replaceRegex.trim().isNotEmpty) {
      fullText = _applyReplaceRegex(fullText, rule.replaceRegex);
    }

    final paragraphs = fullText
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList(growable: false);

    return LegadoChapterContent(
      title: resolvedTitle,
      paragraphs: paragraphs,
      rawText: paragraphs.join('\n\n'),
    );
  }

  /// Real end-to-end source validation: Search/Explore → Detail → TOC → Content.
  Future<LegadoSourceCheckResult> validateSource(
    LegadoBookSource source, {
    String defaultKeyword = '我的',
  }) async {
    final sw = Stopwatch()..start();
    final now = DateTime.now().millisecondsSinceEpoch;
    try {
      List<LegadoBookItem> books = const [];
      if (source.supportsSearch) {
        final kw = (source.ruleSearch?.checkKeyWord.trim().isNotEmpty ?? false)
            ? source.ruleSearch!.checkKeyWord.trim()
            : defaultKeyword;
        books = await search(source, kw);
      } else if (source.supportsExplore) {
        final channels = await parseExploreChannels(source);
        if (channels.isNotEmpty) {
          books = await explore(source, channels.first.url);
        }
      } else {
        return LegadoSourceCheckResult(
          sourceUrl: source.bookSourceUrl,
          ok: false,
          elapsedMs: sw.elapsedMilliseconds,
          stage: '规则校验',
          message: '未配置搜索或发现规则',
          checkedAtMs: now,
        );
      }

      if (books.isEmpty) {
        return LegadoSourceCheckResult(
          sourceUrl: source.bookSourceUrl,
          ok: false,
          elapsedMs: sw.elapsedMilliseconds,
          stage: '搜索/发现',
          message: '返回 0 条书籍结果',
          checkedAtMs: now,
        );
      }

      final detail = await bookInfo(source, books.first);
      final chapters = await toc(source, detail);
      if (chapters.isEmpty) {
        return LegadoSourceCheckResult(
          sourceUrl: source.bookSourceUrl,
          ok: false,
          elapsedMs: sw.elapsedMilliseconds,
          stage: '目录解析',
          message: '未解析到章节目录',
          checkedAtMs: now,
        );
      }

      final chContent = await content(source, detail, chapters.first);
      if (chContent.paragraphs.isEmpty) {
        return LegadoSourceCheckResult(
          sourceUrl: source.bookSourceUrl,
          ok: false,
          elapsedMs: sw.elapsedMilliseconds,
          stage: '正文解析',
          message: '首章正文为空',
          checkedAtMs: now,
        );
      }

      sw.stop();
      return LegadoSourceCheckResult(
        sourceUrl: source.bookSourceUrl,
        ok: true,
        elapsedMs: sw.elapsedMilliseconds,
        stage: '全链通过',
        message:
            '搜索 ${books.length} 本 · 目录 ${chapters.length} 章 · 正文 ${chContent.paragraphs.length} 段',
        checkedAtMs: now,
      );
    } catch (e) {
      sw.stop();
      return LegadoSourceCheckResult(
        sourceUrl: source.bookSourceUrl,
        ok: false,
        elapsedMs: sw.elapsedMilliseconds,
        stage: '链路异常',
        message: e.toString(),
        checkedAtMs: now,
      );
    }
  }

  static String _htmlToPlainText(String raw) {
    return raw
        .replaceAll(
          RegExp(r'<script[\s\S]*?</script>', caseSensitive: false),
          '',
        )
        .replaceAll(RegExp(r'<style[\s\S]*?</style>', caseSensitive: false), '')
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'</p\s*>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'</div\s*>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'<[^>]+>'), '')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('\u3000', ' ');
  }

  static String _applyReplaceRegex(String text, String replaceRule) {
    var out = text;
    for (final line in replaceRule.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      if (trimmed.startsWith('##')) {
        final rest = trimmed.substring(2);
        final sep = rest.indexOf('##');
        final pat = sep < 0 ? rest : rest.substring(0, sep);
        final rep = sep < 0 ? '' : rest.substring(sep + 2);
        if (pat.isNotEmpty) {
          try {
            out = out.replaceAll(RegExp(pat, multiLine: true), rep);
          } catch (_) {}
        }
      }
    }
    return out;
  }
}
