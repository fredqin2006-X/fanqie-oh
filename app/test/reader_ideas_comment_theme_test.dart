import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/models/chapter_ideas.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_ideas_sheet.dart';
import 'package:fqapp/widgets/reader/reader_theme.dart';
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

/// Pumps the panel the way the reader opens it.
Future<void> _pumpSheet(
  WidgetTester tester, {
  required ReaderThemePreset preset,
  String body = '第一段的段评',
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: ReaderIdeasSheet(
          ideas: _ideas(),
          preset: preset,
          loadComments: (_, _) async => BookCommentPage(
            comments: [BookComment(id: 'a1', text: body)],
            totalCount: 12,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// The `@昵称` span the comment body rendered, if any.
TextSpan? _mentionSpan(WidgetTester tester) {
  for (final rich in tester.widgetList<RichText>(find.byType(RichText))) {
    TextSpan? hit;
    rich.text.visitChildren((span) {
      if (span is TextSpan && (span.text ?? '').startsWith('@')) {
        hit = span;
        return false;
      }
      return true;
    });
    if (hit != null) return hit;
  }
  return null;
}

void main() {
  group('段评正文与 @提及', () {
    testWidgets('正文取 paraCommentTextColor', (tester) async {
      await _pumpSheet(tester, preset: ReaderThemePreset.parchment);

      final body = tester.widget<Text>(find.text('第一段的段评'));
      expect(
        body.style?.color,
        ReaderThemePreset.parchment.paraCommentTextColor,
      );
    });

    testWidgets('@提及渲染用 mention 位，两套主题各自生效', (tester) async {
      await _pumpSheet(
        tester,
        preset: ReaderThemePreset.light,
        body: '@书友 这段写得真好',
      );
      final lightSpan = _mentionSpan(tester);
      expect(lightSpan?.text, '@书友');
      expect(
        lightSpan?.style?.color,
        ReaderThemePreset.light.paraCommentMentionColor,
      );

      await _pumpSheet(
        tester,
        preset: ReaderThemePreset.eink,
        body: '@书友 这段写得真好',
      );
      final einkSpan = _mentionSpan(tester);
      expect(
        einkSpan?.style?.color,
        ReaderThemePreset.eink.paraCommentMentionColor,
      );
      expect(einkSpan?.style?.color, isNot(lightSpan?.style?.color));
    });

    testWidgets('没有 @ 的正文保持普通 Text，不被当成提及', (tester) async {
      await _pumpSheet(tester, preset: ReaderThemePreset.light, body: '没有提及');

      expect(find.text('没有提及'), findsOneWidget);
      expect(_mentionSpan(tester), isNull);
    });
  });
}
