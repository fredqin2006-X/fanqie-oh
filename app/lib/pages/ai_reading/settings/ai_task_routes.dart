import 'package:flutter/material.dart';

import '../../../services/ai_reading/ai_book_proofread.dart';
import 'ai_book_proofread_page.dart';
import 'ai_usage_page.dart';

/// Keep the current page when a notification is tapped over its own task,
/// including while its budget dialog is on top.
class AiTaskRoutes extends NavigatorObserver {
  String? _page;

  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    if (topRoute is PageRoute) _page = topRoute.settings.name;
  }

  void open(String? bookId, bool batch) {
    final nav = navigator;
    if (nav == null || !nav.mounted) return;
    final id = bookId == null || bookId.isEmpty ? '__global__' : bookId;
    final runner = batch ? AiBookProofread.retained(id) : null;
    final title = runner?.bookTitle;
    final name = title != null
        ? AiBookProofreadPage.routeName(id)
        : 'ai-usage/$id';
    if (_page == name) return;
    nav.push<void>(
      MaterialPageRoute<void>(
        settings: RouteSettings(name: name),
        builder: (_) => runner != null && title != null
            ? AiBookProofreadPage(
                bookId: id,
                title: title,
                chapters: runner.sourceChapters,
                cache: runner.cache,
              )
            : AiUsagePage(
                bookId: id,
                title: 'AI 任务',
                includeBook: id != '__global__',
              ),
      ),
    );
  }
}
