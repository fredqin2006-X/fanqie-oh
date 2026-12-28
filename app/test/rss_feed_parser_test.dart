import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/rss_feed_parser.dart';

void main() {
  const parser = RssFeedParser();

  group('RSS 2.0 parser', () {
    test(
      'reads full content, sanitizes markup and resolves relative links',
      () {
        final feed = parser.parse('''<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/">
  <channel><title>Engineering Notes</title>
    <item>
      <title>Relative link &amp; content</title>
      <guid>post-1</guid>
      <link>../posts/first</link>
      <pubDate>2026-12-14T08:30:00Z</pubDate>
      <description><![CDATA[<p>A short <b>summary</b>.</p>]]></description>
      <content:encoded><![CDATA[<p>First paragraph.</p><script>steal()</script><p>Second paragraph.</p>]]></content:encoded>
    </item>
  </channel>
</rss>''', baseUrl: 'https://example.com/feeds/rss.xml');

        expect(feed.isAtom, isFalse);
        expect(feed.title, 'Engineering Notes');
        expect(feed.entries, hasLength(1));
        final article = feed.entries.single;
        expect(article.title, 'Relative link & content');
        expect(article.link, 'https://example.com/posts/first');
        expect(article.summary, 'A short summary.');
        expect(article.bodyText, 'First paragraph.\nSecond paragraph.');
        expect(article.bodyText, isNot(contains('steal')));
        expect(article.isReadable, isTrue);
      },
    );

    test('rejects active href schemes but keeps readable article text', () {
      final feed = parser.parse(
        '''<rss version="2.0"><channel><title>Feed</title><item>
<title>Unsafe link</title><guid>unsafe-1</guid>
<link>javascript:alert(1)</link><description>Readable text</description>
</item></channel></rss>''',
        baseUrl: 'https://example.com/feed.xml',
      );

      expect(feed.entries.single.link, isNull);
      expect(feed.entries.single.linkIssue, contains('HTTP(S)'));
      expect(feed.entries.single.bodyText, 'Readable text');
    });
  });

  test('parses Atom alternate links and HTML content', () {
    final feed = parser.parse('''<?xml version="1.0"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <title>Atom Journal</title>
  <entry>
    <id>tag:example.com,2026:2</id>
    <title>Atom article</title>
    <link rel="self" href="/feeds/atom.xml" />
    <link rel="alternate" type="text/html" href="articles/2" />
    <updated>2026-12-14T10:00:00Z</updated>
    <summary type="html">&lt;p&gt;Teaser&lt;/p&gt;</summary>
    <content type="html">&lt;p&gt;Atom &lt;em&gt;body&lt;/em&gt;.&lt;/p&gt;</content>
  </entry>
</feed>''', baseUrl: 'https://example.net/feeds/atom.xml');

    expect(feed.isAtom, isTrue);
    expect(feed.title, 'Atom Journal');
    expect(feed.entries.single.link, 'https://example.net/feeds/articles/2');
    expect(feed.entries.single.summary, 'Teaser');
    expect(feed.entries.single.bodyText, 'Atom body.');
    expect(feed.entries.single.publishedAt, '2026-12-14T10:00:00Z');
  });

  test('bad XML and unsupported feed roots give recoverable format errors', () {
    expect(
      () =>
          parser.parse('<rss><channel><item>', baseUrl: 'https://e.test/feed'),
      throwsA(isA<FormatException>()),
    );
    expect(
      () => parser.parse('<html></html>', baseUrl: 'https://e.test/feed'),
      throwsA(isA<FormatException>()),
    );
  });

  test('only credential-free HTTP(S) subscription URLs are accepted', () {
    final urlWithUserInfo = Uri(
      scheme: 'https',
      userInfo: 'reader:fixture',
      host: 'example.com',
      path: '/feed',
    ).toString();
    final articleWithUserInfo = Uri(
      scheme: 'https',
      userInfo: 'reader:fixture',
      host: 'example.com',
      path: '/article',
    ).toString();
    expect(
      () => RssUrlPolicy.feedUrl('file:///tmp/private.xml'),
      throwsA(isA<FormatException>()),
    );
    expect(
      () => RssUrlPolicy.feedUrl(urlWithUserInfo),
      throwsA(isA<FormatException>()),
    );
    expect(
      RssUrlPolicy.resolveArticleLink(
        'https://example.com/feed.xml',
        '//cdn.example.com/article',
      ).url,
      'https://cdn.example.com/article',
    );
    expect(
      RssUrlPolicy.resolveArticleLink(
        'https://example.com/feed.xml',
        articleWithUserInfo,
      ).url,
      isNull,
    );
  });

  test('caps XML length and number of parsed entries', () {
    const boundedParser = RssFeedParser(
      maxDocumentCharacters: 120,
      maxEntries: 1,
    );
    const twoItems =
        '<rss><channel><title>T</title>'
        '<item><title>One</title></item><item><title>Two</title></item>'
        '</channel></rss>';
    expect(
      boundedParser.parse(twoItems, baseUrl: 'https://e.test/feed').entries,
      hasLength(1),
    );
    final oversized = '<rss>${List.filled(121, 'x').join()}</rss>';
    expect(
      () => boundedParser.parse(oversized, baseUrl: 'https://e.test/feed'),
      throwsA(isA<FormatException>()),
    );
  });
}
