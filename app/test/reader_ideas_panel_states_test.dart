import 'dart:async';

import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/models/chapter_ideas.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_ideas_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';

ChapterIdeas _ideas() => ChapterIdeas.fromPayload(const {
  'code': 0,
  'data': {
    'data': {
      '0': {
        'count': 12,
        'infos': [
          {'comment_id': 'a1'},
        ],
      },
    },
  },
});

Future<void> _pumpSheet(
  WidgetTester tester, {
  required Future<BookCommentPage> Function(ParagraphIdeas, String?) load,
  bool settle = true,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: ReaderIdeasSheet(
          ideas: _ideas(),
          preset: ReaderThemePreset.light,
          loadComments: load,
        ),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

List<BookComment> _comments(int count) => [
  for (var i = 0; i < count; i++)
    BookComment(id: 'c$i', text: '第 $i 条评论', userAvatar: 'https://a/$i.jpg'),
];

void main() {
  testWidgets('加载中铺骨架屏，而不是空转的进度圈', (tester) async {
    final pending = Completer<BookCommentPage>();
    addTearDown(() {
      if (!pending.isCompleted) pending.complete(const BookCommentPage());
    });
    await _pumpSheet(tester, load: (_, _) => pending.future, settle: false);

    expect(find.byKey(const Key('reader-ideas-skeleton')), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('空态给插画与文案，不再是单独一行灰字', (tester) async {
    await _pumpSheet(tester, load: (_, _) async => const BookCommentPage());

    expect(find.byKey(const Key('reader-ideas-empty')), findsOneWidget);
    expect(find.text('这里缺个灵魂评论'), findsOneWidget);
    expect(find.text('发条评论，和大家一起讨论'), findsOneWidget);
  });

  testWidgets('长列表无轨道和输入框，评论行恢复全幅宽度', (tester) async {
    await _pumpSheet(
      tester,
      load: (_, _) async => BookCommentPage(comments: _comments(12)),
    );

    expect(find.byKey(const Key('reader-ideas-rail')), findsNothing);
    expect(find.byKey(const Key('reader-ideas-composer')), findsNothing);
    expect(find.byKey(const Key('reader-ideas-composer-icon')), findsNothing);
    expect(find.text('写段评…'), findsNothing);

    final listFinder = find.byKey(const Key('reader-ideas-comments'));
    final list = tester.widget<ListView>(listFinder);
    expect(list.padding, const EdgeInsets.fromLTRB(16, 10, 16, 20));

    final firstRowFinder = find.byKey(const ValueKey((0, 'c0')));
    expect(firstRowFinder, findsOneWidget);
    expect(
      tester.getSize(firstRowFinder).width,
      closeTo(tester.getSize(listFinder).width - 32, 0.01),
    );
  });
}
