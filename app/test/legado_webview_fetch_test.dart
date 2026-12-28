import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_js_engine.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/legado_webview_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const sourceA = LegadoBookSource(
    bookSourceUrl: 'https://wv-source-a.test',
    bookSourceName: 'WebView社区源A',
    searchUrl:
        'https://wv-source-a.test/search,{"method":"POST","body":"searchkey={{key}}","webView":true}',
    ruleSearch: LegadoSearchRule(
      bookList: '.list .item',
      name: 'a@text',
      bookUrl: 'a@href',
    ),
    ruleToc: LegadoTocRule(
      chapterList: '#toc a',
      chapterName: 'text',
      chapterUrl: 'href',
    ),
    ruleContent: LegadoContentRule(
      content: '#body@html',
      webJs: 'return document.querySelector("#body").outerHTML;',
    ),
  );

  const sourceB = LegadoBookSource(
    bookSourceUrl: 'https://wv-source-b.test',
    bookSourceName: 'WebView社区源B',
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LegadoSourceStore.instance.resetForTest();
    LegadoWebViewClient.debugHandler = null;
  });

  tearDown(() {
    LegadoWebViewClient.debugHandler = null;
  });

  test(
    'Desktop without native WebView degrades explicitly and never fakes success',
    () async {
      await expectLater(
        LegadoWebViewClient.fetch(
          source: sourceA,
          url: 'https://wv-source-a.test/challenge',
          interactive: true,
        ),
        throwsA(
          isA<LegadoWebViewUnavailableException>().having(
            (e) => e.message,
            'message',
            contains('已明确降级'),
          ),
        ),
      );
    },
  );

  test(
    'Protected Fanqie hosts are rejected from WebView cookie read/write',
    () async {
      expect(
        LegadoWebViewClient.isProtectedHost('https://fanqienovel.com/x'),
        isTrue,
      );
      expect(
        LegadoWebViewClient.isProtectedHost(
          'https://api5-normal-sinfonlineb.fqnovel.com/v1',
        ),
        isTrue,
      );
      expect(
        LegadoWebViewClient.isProtectedHost('https://hetushu.com'),
        isFalse,
      );

      LegadoWebViewClient.debugHandler =
          ({
            required source,
            url,
            html,
            method,
            body,
            js,
            sourceRegex,
            title,
            headers = const {},
            initialCookie = '',
            interactive = false,
          }) async {
            return const LegadoWebViewResult(
              url: 'https://fanqienovel.com/main',
              html: '<html></html>',
              cookieHeader: 'sessionid=should_never_leak',
            );
          };

      await LegadoWebViewClient.fetch(
        source: sourceA,
        url: 'https://fanqienovel.com/main',
      );
      expect(
        await LegadoSourceStore.instance.getCookieHeader(sourceA.sourceKey),
        isEmpty,
      );
    },
  );

  test(
    'URL webView:true, ruleContent.webJs, and per-source isolated cookies work end-to-end',
    () async {
      final seenMethods = <String>[];
      final seenCookies = <String>[];

      LegadoWebViewClient.debugHandler =
          ({
            required source,
            url,
            html,
            method,
            body,
            js,
            sourceRegex,
            title,
            headers = const {},
            initialCookie = '',
            interactive = false,
          }) async {
            seenMethods.add('$method:${url ?? ""}');
            seenCookies.add(initialCookie);
            if ((url ?? '').contains('/search')) {
              expect(body, 'searchkey=%E5%87%A1%E4%BA%BA');
              return const LegadoWebViewResult(
                url: 'https://wv-source-a.test/search',
                html:
                    '<html><body><div class="list"><div class="item"><a href="/book/1">凡人修仙传</a></div></div></body></html>',
                cookieHeader: 'cf_clearance=verified_token_a',
              );
            }
            if (js != null && js.contains('#body')) {
              return const LegadoWebViewResult(
                url: 'https://wv-source-a.test/ch/1',
                html:
                    '<html><body><div id="body"><p>真实WebView渲染正文。</p></div></body></html>',
                jsResult: '<div id="body"><p>真实WebView渲染正文。</p></div>',
              );
            }
            return const LegadoWebViewResult(url: '', html: '');
          };

      final mockHttp = MockClient((req) async {
        if (req.url.path == '/book/1') {
          expect(
            req.headers['Cookie'],
            contains('cf_clearance=verified_token_a'),
          );
          return http.Response.bytes(
            utf8.encode(
              '<html><body><div id="toc"><a href="/ch/1">第一章</a></div></body></html>',
            ),
            200,
          );
        }
        return http.Response('not found', 404);
      });

      final svc = LegadoBookService(client: mockHttp);
      final books = await svc.search(sourceA, '凡人');
      expect(books, hasLength(1));
      expect(books.first.name, '凡人修仙传');
      expect(seenMethods.first, 'POST:https://wv-source-a.test/search');

      // Cookie isolated to sourceA only (not sourceB)
      expect(
        await LegadoSourceStore.instance.getCookieHeader(
          sourceA.sourceKey,
          key: 'cf_clearance',
        ),
        'verified_token_a',
      );
      expect(
        await LegadoSourceStore.instance.getCookieHeader(sourceB.sourceKey),
        isEmpty,
      );

      // Subsequent HTTP TOC request automatically reuses sourceA's WebView cookie
      final chapters = await svc.toc(sourceA, books.first);
      expect(chapters, hasLength(1));

      // Content with ruleContent.webJs routes through WebView and receives initialCookie
      final content = await svc.content(sourceA, books.first, chapters.first);
      expect(content.paragraphs, ['真实WebView渲染正文。']);
      expect(seenCookies.last, contains('cf_clearance=verified_token_a'));
    },
  );

  test(
    'JS java.startBrowserAwait, java.webView, and java.webViewGetOverrideUrl route to WebView',
    () async {
      var browserOpened = false;
      LegadoWebViewClient.debugHandler =
          ({
            required source,
            url,
            html,
            method,
            body,
            js,
            sourceRegex,
            title,
            headers = const {},
            initialCookie = '',
            interactive = false,
          }) async {
            if (interactive) {
              browserOpened = true;
              return const LegadoWebViewResult(
                url: 'https://hetushu.example.test/',
                html: '<html><body>verified_ok</body></html>',
                cookieHeader: 'cf_clearance=human_ok',
              );
            }
            if (sourceRegex != null && sourceRegex.isNotEmpty) {
              return const LegadoWebViewResult(
                url: 'https://hetushu.example.test/p',
                html: '',
                overrideUrl: 'https://cdn.example.test/real_chapter.json',
              );
            }
            return const LegadoWebViewResult(
              url: 'https://hetushu.example.test/p',
              html: '<html><body><p>JS渲染内容</p></body></html>',
              jsResult: 'JS渲染内容',
            );
          };

      final mockHttp = MockClient((req) async {
        if (req.url.path == '/' || req.url.path.isEmpty) {
          return http.Response(
            '<!DOCTYPE html><html lang="en-US"><head><title>Just a moment...</title></head></html>',
            403,
          );
        }
        if (req.url.path == '/search') {
          expect(req.headers['Cookie'], contains('cf_clearance=human_ok'));
          return http.Response.bytes(
            utf8.encode(
              '<html><body><div class="list"><dd><a href="/book/9">和图书测试书</a></dd></div></body></html>',
            ),
            200,
          );
        }
        return http.Response('', 404);
      });

      const hetushuLike = LegadoBookSource(
        bookSourceUrl: 'https://hetushu.example.test',
        bookSourceName: '和图书风格验证源',
        searchUrl:
            '<js>if(java.ajax(baseUrl).match(/Just a moment/)){java.startBrowserAwait(baseUrl,"人机验证");}</js>/search?keyword={{key}}',
        ruleSearch: LegadoSearchRule(
          bookList: '.list dd',
          name: 'a@text',
          bookUrl: 'a@href',
        ),
      );

      final svc = LegadoBookService(client: mockHttp);
      final books = await svc.search(hetushuLike, '测试');
      expect(browserOpened, isTrue);
      expect(books, hasLength(1));
      expect(books.first.name, '和图书测试书');

      // Direct java.webView & java.webViewGetOverrideUrl calls in JS
      final wvText = await svc.ruleEngine.evalString(
        '@js:java.webView("", "https://hetushu.example.test/p", "return 1") + "|" + java.webViewGetOverrideUrl("", "https://hetushu.example.test/p", "real_chapter")',
        content: '',
        ctx: LegadoJsContext(
          source: hetushuLike,
          baseUrl: hetushuLike.bookSourceUrl,
        ),
      );
      expect(wvText, 'JS渲染内容|https://cdn.example.test/real_chapter.json');
    },
  );
}
