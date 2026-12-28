import 'package:html/dom.dart' as html;
import 'package:html/parser.dart' as html_parser;
import 'package:xml/xml.dart';

import '../models/rss_subscription.dart';

/// Restricts feed and article requests to credential-free HTTP(S) URLs.
abstract final class RssUrlPolicy {
  static RssSafeLink feedUrl(String raw) {
    final uri = _absoluteHttpUri(raw);
    if (uri == null) {
      throw const FormatException('请输入有效的 HTTP 或 HTTPS 订阅地址');
    }
    if (uri.userInfo.isNotEmpty) {
      throw const FormatException('订阅地址不能包含用户名或密码');
    }
    return RssSafeLink(uri.removeFragment().toString());
  }

  static RssSafeLink resolveArticleLink(String baseUrl, String rawHref) {
    final value = rawHref.trim();
    if (value.isEmpty) {
      return const RssSafeLink(null, issue: '订阅条目没有提供原文链接');
    }
    if (_hasControlCharacters(value)) {
      return const RssSafeLink(null, issue: '原文链接格式无效，不能安全打开');
    }
    final base = _absoluteHttpUri(baseUrl);
    final rawUri = Uri.tryParse(value);
    if (base == null || rawUri == null) {
      return const RssSafeLink(null, issue: '原文链接格式无效，不能安全打开');
    }
    final Uri resolved;
    try {
      resolved = base.resolveUri(rawUri);
    } on FormatException {
      return const RssSafeLink(null, issue: '原文链接格式无效，不能安全打开');
    } on ArgumentError {
      return const RssSafeLink(null, issue: '原文链接格式无效，不能安全打开');
    }
    if (!_isHttpUri(resolved)) {
      return const RssSafeLink(null, issue: '已拦截非 HTTP(S) 原文链接');
    }
    if (resolved.userInfo.isNotEmpty) {
      return const RssSafeLink(null, issue: '原文链接不能包含用户名或密码');
    }
    return RssSafeLink(resolved.removeFragment().toString());
  }

  static Uri? _absoluteHttpUri(String raw) {
    if (_hasControlCharacters(raw)) return null;
    final uri = Uri.tryParse(raw.trim());
    if (uri == null || !_isHttpUri(uri)) return null;
    return uri;
  }

  static bool _isHttpUri(Uri uri) =>
      (uri.scheme.toLowerCase() == 'http' ||
          uri.scheme.toLowerCase() == 'https') &&
      uri.host.isNotEmpty;

  static bool _hasControlCharacters(String value) =>
      value.contains(RegExp(r'[\u0000-\u001f\u007f]'));
}

class RssSafeLink {
  const RssSafeLink(this.url, {this.issue});

  final String? url;
  final String? issue;
}

/// RSS 2.0 / Atom parser with conservative limits for untrusted documents.
class RssFeedParser {
  const RssFeedParser({
    this.maxDocumentCharacters = 1_500_000,
    this.maxEntries = 100,
    this.maxBodyCharacters = 100_000,
    this.maxSummaryCharacters = 2_000,
    this.maxTitleCharacters = 300,
  });

  final int maxDocumentCharacters;
  final int maxEntries;
  final int maxBodyCharacters;
  final int maxSummaryCharacters;
  final int maxTitleCharacters;

  RssFeedDocument parse(String xml, {required String baseUrl}) {
    if (xml.length > maxDocumentCharacters) {
      throw const FormatException('订阅内容过大，已停止解析');
    }
    final safeBase = RssUrlPolicy.feedUrl(baseUrl).url!;
    final XmlElement root;
    try {
      root = XmlDocument.parse(xml).rootElement;
    } on XmlException {
      throw const FormatException('XML 格式无效，请检查订阅源后重试');
    }

    final rootName = root.name.local.toLowerCase();
    final isAtom = rootName == 'feed';
    if (rootName != 'rss' && !isAtom) {
      throw const FormatException('此地址不是受支持的 RSS 2.0 或 Atom 订阅');
    }

    final container = isAtom ? root : _child(root, 'channel');
    if (container == null) {
      throw const FormatException('订阅源缺少频道信息');
    }
    final title = _clip(
      _child(container, 'title')?.innerText ?? '',
      maxTitleCharacters,
    );
    final entries = isAtom
        ? container.findElements('entry', namespaceUri: '*')
        : container.findElements('item', namespaceUri: '*');

    return RssFeedDocument(
      title: title,
      isAtom: isAtom,
      entries: entries
          .take(maxEntries)
          .map((element) => _parseEntry(element, safeBase, isAtom))
          .toList(growable: false),
    );
  }

  RssFeedEntry _parseEntry(XmlElement element, String baseUrl, bool isAtom) {
    final title = _clip(
      _child(element, 'title')?.innerText ?? '',
      maxTitleCharacters,
    );
    final rawId =
        (isAtom
            ? _child(element, 'id')?.innerText
            : _child(element, 'guid')?.innerText) ??
        '';
    final publishedAt = _clip(
      _child(element, isAtom ? 'published' : 'pubDate')?.innerText ??
          _child(element, 'updated')?.innerText ??
          '',
      100,
    );
    final rawSummary = isAtom
        ? _atomContent(_child(element, 'summary'))
        : _child(element, 'description')?.innerText ?? '';
    final summary = _clip(
      _toReadableText(rawSummary, isMarkup: _isMarkup(rawSummary)),
      maxSummaryCharacters,
    );

    final contentElement = isAtom
        ? _child(element, 'content')
        : _child(element, 'encoded');
    final rawContent = isAtom
        ? _atomContent(contentElement)
        : contentElement?.innerText ?? '';
    final contentType = (contentElement?.getAttribute('type') ?? '')
        .toLowerCase();
    final contentIsMarkup = isAtom
        ? contentType == 'html' || contentType == 'xhtml'
        : _isMarkup(rawContent);
    final bodyRaw = rawContent.trim().isNotEmpty ? rawContent : rawSummary;
    final bodyIsMarkup = rawContent.trim().isNotEmpty
        ? contentIsMarkup
        : _isMarkup(rawSummary);
    final body = _clip(
      _toReadableText(bodyRaw, isMarkup: bodyIsMarkup),
      maxBodyCharacters,
    );

    final rawLink = isAtom
        ? _atomLink(element)
        : _child(element, 'link')?.innerText;
    final safeLink = RssUrlPolicy.resolveArticleLink(baseUrl, rawLink ?? '');
    return RssFeedEntry(
      remoteId: _clip(rawId.trim(), 500),
      title: title.isEmpty ? '（无标题）' : title,
      summary: summary,
      bodyText: body,
      link: safeLink.url,
      linkIssue: safeLink.issue,
      publishedAt: publishedAt.trim(),
    );
  }

  static String _atomContent(XmlElement? element) {
    if (element == null) return '';
    final type = (element.getAttribute('type') ?? 'text').toLowerCase();
    return type == 'xhtml' ? element.innerXml : element.innerText;
  }

  static String? _atomLink(XmlElement entry) {
    final links = entry.findElements('link', namespaceUri: '*').toList();
    if (links.isEmpty) return null;
    for (final link in links) {
      final rel = (link.getAttribute('rel') ?? 'alternate').toLowerCase();
      if (rel == 'alternate') return link.getAttribute('href');
    }
    return links.first.getAttribute('href');
  }

  static XmlElement? _child(XmlElement parent, String localName) {
    for (final child in parent.children.whereType<XmlElement>()) {
      if (child.name.local.toLowerCase() == localName.toLowerCase()) {
        return child;
      }
    }
    return null;
  }

  static bool _isMarkup(String value) => RegExp(
    r'<\s*/?\s*[a-z][a-z0-9:-]*(?:\s|/?>)',
    caseSensitive: false,
  ).hasMatch(value);

  static String _toReadableText(String raw, {required bool isMarkup}) {
    final bounded = _clip(raw, 100_000);
    if (!isMarkup) return _normalizeText(bounded);
    final fragment = html_parser.parseFragment(bounded);
    final output = StringBuffer();
    var lastCharacter = 0;
    void append(String value) {
      output.write(value);
      if (value.isNotEmpty) {
        lastCharacter = value.codeUnitAt(value.length - 1);
      }
    }

    const blockTags = <String>{
      'address',
      'article',
      'blockquote',
      'div',
      'h1',
      'h2',
      'h3',
      'h4',
      'li',
      'ol',
      'p',
      'pre',
      'section',
      'ul',
    };
    const ignoredTags = <String>{
      'audio',
      'embed',
      'form',
      'iframe',
      'object',
      'script',
      'style',
      'svg',
      'video',
    };

    void newline() {
      if (output.isNotEmpty && lastCharacter != 0x0a) {
        append('\n');
      }
    }

    void visit(html.Node node) {
      if (node is html.Element) {
        final tag = (node.localName ?? '').toLowerCase();
        if (ignoredTags.contains(tag)) return;
        if (blockTags.contains(tag)) newline();
        if (tag == 'br') {
          newline();
        } else {
          for (final child in node.nodes) {
            visit(child);
          }
        }
        if (blockTags.contains(tag)) newline();
        return;
      }
      if (node is html.Text) append(node.data);
    }

    for (final node in fragment.nodes) {
      visit(node);
    }
    return _normalizeText(output.toString());
  }

  static String _normalizeText(String value) => value
      .replaceAll('\u00a0', ' ')
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .replaceAll(RegExp(r'[\t\f\v ]+'), ' ')
      .replaceAll(RegExp(r' *\n *'), '\n')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();

  static String _clip(String value, int limit) =>
      value.length <= limit ? value : value.substring(0, limit);
}
