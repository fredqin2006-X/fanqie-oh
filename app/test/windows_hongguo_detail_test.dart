import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/material.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/playlet_comment.dart';
import 'package:fqapp/models/series_detail.dart';
import 'package:fqapp/pages/series_detail_page.dart';
import 'package:fqapp/widgets/series_detail/series_detail_reviews.dart';
import 'package:fqapp/widgets/player/story_player_panel.dart' show SeriesStatus;

import 'support/fakes.dart';
import 'support/flutter_test_compat.dart';

void main() {
  testWidgets(
    'Windows detail shows reference sections and resumes selected playback',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await tester.binding.setSurfaceSize(const Size(1366, 940));
      addTearDown(() async {
        debugDefaultTargetPlatformOverride = null;
        await tester.binding.setSurfaceSize(null);
      });
      final selected = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          home: SeriesDetailPage(
            seriesId: 'series-1',
            kind: 'video',
            historyStore: MemoryReaderStore(),
            title: '抽象三国第一季',
            initialDetail: const SeriesDetail(
              seriesId: 'series-1',
              title: '抽象三国第一季',
              intro: '已有简介',
              playCount: 87000,
              episodeCount: 70,
              episodeLabel: '全70集',
              categories: ['历史', '搞笑'],
              cast: [CastMember(actor: '张三', role: '刘备')],
              status: SeriesStatus.finished,
            ),
            episodes: [
              for (var i = 0; i < 70; i++)
                Chapter(itemId: '$i', title: '第 ${i + 1} 集', volumeName: ''),
            ],
            seriesLoader: (_) async => const SeriesDetail(),
            directoryLoader: (_) async => [
              for (var start = 0; start < 70; start += 50)
                [
                  for (var i = start; i < (start + 50).clamp(0, 70); i++)
                    Chapter(
                      itemId: '$i',
                      title: '第 ${i + 1} 集',
                      volumeName: '',
                    ),
                ],
            ],
            commentLoader: (_) async => const PlayletCommentPage(
              comments: [PlayletComment(text: '真实已有剧评', userName: '观众')],
              totalCount: 1,
            ),
            onPlayEpisode: selected.add,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('windows-hongguo-detail')), findsOneWidget);
      expect(find.byKey(const Key('windows-detail-poster')), findsOneWidget);
      expect(find.text('8.7万热度'), findsOneWidget);
      expect(find.text('张三'), findsOneWidget);
      expect(find.text('选集'), findsOneWidget);
      expect(find.text('31–60'), findsOneWidget);
      expect(find.text('剧评 · 1'), findsOneWidget);
      await tester.tap(find.text('31–60'));
      await tester.pumpAndSettle();
      final selectedTile = find.byKey(const ValueKey('series-episode-31'));
      await tester.ensureVisible(selectedTile);
      await tester.tap(selectedTile);
      await tester.pumpAndSettle();
      expect(selected, [31]);
      expect(tester.takeException(), isNull);
      if (const bool.fromEnvironment('FQAPP_CAPTURE_LAYOUT')) {
        final boundary = tester.firstRenderObject<RenderRepaintBoundary>(
          find.byType(MaterialApp),
        );
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final file = File('build/hongguo-reference/detail.png');
          await file.parent.create(recursive: true);
          await file.writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
    },
  );

  testWidgets('Windows review rows expand to the available desktop width', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    addTearDown(() async {
      debugDefaultTargetPlatformOverride = null;
      await tester.binding.setSurfaceSize(null);
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SeriesDetailReviews(
              comments: const [PlayletComment(text: '剧评正文', userName: '观众')],
              total: 1,
              loading: false,
              failed: false,
              onRetry: () {},
              onShowAll: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final list = tester.getSize(
      find.byKey(const ValueKey('series-detail-comment-list')),
    );
    expect(list.width, greaterThan(420));
    expect(tester.takeException(), isNull);
  });
}
