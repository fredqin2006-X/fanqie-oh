import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';

import 'package:fqapp/pages/plugin_novel_pages.dart';
import 'package:fqapp/services/plugin_manager.dart';

void main() {
  test(
    'PluginBookDetail, PluginChapterItem, PluginChapterContent parse JSON',
    () {
      final detail = PluginBookDetail.fromJson({
        'bookId': '123',
        'title': '测试小说',
        'author': '作者甲',
        'intro': '简介',
        'category': '玄幻',
        'status': 'ongoing',
        'wordCount': 100000,
        'chapterCount': 50,
        'latestChapter': '第50章',
      });
      expect(detail.title, '测试小说');
      expect(detail.chapterCount, 50);

      final ch = PluginChapterItem.fromJson({
        'chapterId': 'c1',
        'title': '第一章',
        'index': 0,
        'volume': '第一卷',
      });
      expect(ch.chapterId, 'c1');

      final content = PluginChapterContent.fromJson({
        'bookId': '123',
        'chapterId': 'c1',
        'title': '第一章',
        'blocks': [
          {'type': 'paragraph', 'text': '第一段正文'},
          {'type': 'paragraph', 'text': '第二段正文'},
        ],
      });
      expect(content.paragraphs, ['第一段正文', '第二段正文']);
    },
  );

  testWidgets('PluginNovelSearchPage renders search input and button', (
    tester,
  ) async {
    const plugin = InstalledPlugin(
      id: 'org.fqapp.novel_official',
      name: '官方小说全链书源',
      version: '1.0.0',
      author: 'fqapp',
      description: 'desc',
      zipPath: '/tmp/novel.zip',
      capabilities: ['search', 'detail', 'chapters', 'content'],
      httpHosts: [],
      signedRequestHosts: ['api5-normal-sinfonlineb.fqnovel.com'],
      trustLevel: 'official',
      enabled: true,
    );
    expect(plugin.supportsNovelFullChain, isTrue);

    await tester.pumpWidget(
      const MaterialApp(home: PluginNovelSearchPage(plugin: plugin)),
    );
    expect(find.byKey(const Key('search-input')), findsOneWidget);
    expect(find.text('官方小说全链书源'), findsOneWidget);
    expect(find.text('搜索'), findsOneWidget);
  });
}
