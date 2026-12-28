import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/reading_recommendation.dart';
import 'package:fqapp/widgets/reader/reader_book_end_sheet.dart';

void main() {
  final recommendation = ReadingRecommendation.fromPayload({
    'data': {
      'book_id': '7276384138653862966',
      'book_name': '我不是戏神',
      'author': '三九音域',
      'abstract': '长夜漫漫，守阁人还在等。',
      'sub_info': '372万人在读',
      'score': '9.6',
    },
  })!;

  Future<void> pumpSheet(WidgetTester tester, {VoidCallback? onOpen}) =>
      tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => showModalBottomSheet<void>(
                    context: context,
                    builder: (_) => BookEndRecommendationSheet(
                      recommendation: recommendation,
                      backgroundColor: Colors.white,
                      textColor: Colors.black,
                      mutedTextColor: Colors.grey,
                      accentColor: Colors.brown,
                      onOpen: onOpen,
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );

  testWidgets('renders the recommendation and opens the detail page once', (
    tester,
  ) async {
    var opened = 0;
    await pumpSheet(tester, onOpen: () => opened++);
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('reader-book-end-title')), findsOneWidget);
    expect(find.text('我不是戏神'), findsOneWidget);
    expect(find.text('三九音域 · 9.6分 · 372万人在读'), findsOneWidget);
    expect(find.text('长夜漫漫，守阁人还在等。'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('reader-book-end-open')));
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(find.byKey(const ValueKey('reader-book-end-title')), findsNothing);
  });

  testWidgets('stay closes without opening anything', (tester) async {
    var opened = 0;
    await pumpSheet(tester, onOpen: () => opened++);
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('reader-book-end-stay')));
    await tester.pumpAndSettle();
    expect(opened, 0);
    expect(find.byKey(const ValueKey('reader-book-end-title')), findsNothing);
  });
}
