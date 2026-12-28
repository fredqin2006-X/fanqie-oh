import '../models/media_item.dart';
import 'api_client.dart';

/// Reads one chapter for an offline copy.
///
/// Whole-book download, the audiobook cache sheet and cached-book export all
/// store the same artifact: the reader's illustrated chapter as cache text.
/// Downloads deliberately turn the plain-text fallback off — the legacy route
/// can answer HTTP 200 with an empty body, which saved nothing and hid the
/// real failure. A failed fetch now keeps its actual cause instead.
Future<String> loadChapterForDownload(Chapter chapter) async {
  final content = await ApiClient.instance.chapterContent(
    chapter.itemId,
    allowPlainTextFallback: false,
  );
  return content.toCacheText();
}
