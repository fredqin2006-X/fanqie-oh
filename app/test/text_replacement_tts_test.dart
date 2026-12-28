import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/text_replacement_rule.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/system_tts.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'TTS does not strip body that becomes identical to chapter title',
    () async {
      final book = SystemTtsBook(
        bookId: 'online:title',
        title: 'Book',
        chapters: [Chapter(itemId: '1', title: 'Title', volumeName: '')],
        startIndex: 0,
        initialContent: ChapterContent.fromPlainText('body'),
        replacementSnapshot: TextReplacementSnapshot(
          enabled: true,
          rules: [
            const TextReplacementRule(
              id: '1',
              pattern: 'body',
              replacement: 'Title',
            ),
          ],
        ),
      );
      final result = await book.loadDisplay(0);
      expect(
        result.bodyBlocks('Title').whereType<ChapterParagraph>().single.text,
        'Title',
      );
    },
  );
}
