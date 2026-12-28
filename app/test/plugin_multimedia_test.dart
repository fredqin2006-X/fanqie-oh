import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';

import 'package:fqapp/pages/plugin_source_pages.dart';
import 'package:fqapp/services/plugin_manager.dart';

void main() {
  test(
    'InstalledPlugin detects full 5-media coverage (novel/audio/drama/motion_comic/comic)',
    () {
      const fullMedia = InstalledPlugin(
        id: 'org.fqapp.novel_official',
        name: '官方全媒体书源',
        version: '1.2.0',
        author: 'FQApp',
        description: '覆盖小说/听书/短剧/漫剧/漫画',
        zipPath: '/tmp/official.zip',
        capabilities: [
          'home',
          'search',
          'categories',
          'rankings',
          'detail',
          'chapters',
          'content',
          'bookReviews',
          'audio',
          'drama',
          'motion_comic',
          'comic',
        ],
        httpHosts: [],
        signedRequestHosts: ['api5-normal-sinfonlineb.fqnovel.com'],
        trustLevel: 'official',
        enabled: true,
        publisher: 'official:org.fqapp',
      );

      expect(fullMedia.supportsNovelFullChain, isTrue);
      expect(fullMedia.supportsAudio, isTrue);
      expect(fullMedia.supportsDrama, isTrue);
      expect(fullMedia.supportsMotionComic, isTrue);
      expect(fullMedia.supportsComic, isTrue);
      expect(fullMedia.supportsAllFiveMediaTypes, isTrue);
    },
  );

  testWidgets(
    'PluginSourceHomeBody shows seven ordered channels and degrades unsupported ones',
    (tester) async {
      const dramaOnly = InstalledPlugin(
        id: 'org.fqapp.short_drama_discover',
        name: '短剧题材发现',
        version: '1.0.0',
        author: 'fqapp',
        description: '仅声明短剧发现能力',
        zipPath: '/tmp/drama.zip',
        capabilities: ['discover', 'drama'],
        httpHosts: [],
        signedRequestHosts: ['api5-normal-sinfonlineb.fqnovel.com'],
        trustLevel: 'official',
        enabled: true,
        publisher: 'official:org.fqapp',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PluginSourceHomeBody(
              plugin: dramaOnly,
              loader: (_, _) async => const [],
            ),
          ),
        ),
      );
      await tester.pump();

      var left = -1.0;
      for (final label in ['推荐', '小说', '短剧', '漫剧', '漫画', '听书', '短篇']) {
        final position = tester.getTopLeft(find.text(label)).dx;
        expect(position, greaterThan(left));
        left = position;
      }

      await tester.tap(
        find.byKey(const ValueKey('plugin_media_channel_comic')),
      );
      await tester.pump();
      expect(find.text('当前书源不支持「漫画频道」'), findsOneWidget);
      await tester.tap(find.text('短篇'));
      await tester.pumpAndSettle();
      expect(find.text('当前书源不支持「短篇频道」'), findsOneWidget);
    },
  );
}
