import 'package:flutter/material.dart';

import '../../models/reading_recommendation.dart';

/// End-of-book recommendation card, shown after the last chapter when the
/// upstream reader strategy enables it.
///
/// Extracted from the reader page so the card can be tested on its own: the
/// reader owns the two API calls and only hands the parsed recommendation in.
/// `onOpen` is called after the sheet closes; production passes
/// `openBookDetail`, tests pass a spy.
class BookEndRecommendationSheet extends StatelessWidget {
  const BookEndRecommendationSheet({
    super.key,
    required this.recommendation,
    required this.backgroundColor,
    required this.textColor,
    required this.mutedTextColor,
    required this.accentColor,
    this.onOpen,
  });

  final ReadingRecommendation recommendation;
  final Color backgroundColor;
  final Color textColor;
  final Color mutedTextColor;
  final Color accentColor;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final meta = [
      recommendation.author,
      recommendation.score > 0
          ? '${recommendation.score.toStringAsFixed(1)}分'
          : '',
      recommendation.subInfo,
    ].where((text) => text.trim().isNotEmpty).join(' · ');
    return Container(
      color: backgroundColor,
      padding: EdgeInsets.fromLTRB(
        20,
        16,
        20,
        16 + MediaQuery.paddingOf(context).bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '读完了 · 为你推荐',
            style: TextStyle(
              fontSize: 13,
              color: mutedTextColor,
              letterSpacing: .4,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            recommendation.title,
            key: const ValueKey('reader-book-end-title'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w600,
              color: textColor,
            ),
          ),
          if (meta.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              meta,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: mutedTextColor),
            ),
          ],
          if (recommendation.abstract.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              recommendation.abstract,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, height: 1.5, color: textColor),
            ),
          ],
          const SizedBox(height: 18),
          Row(
            children: [
              TextButton(
                key: const ValueKey('reader-book-end-stay'),
                onPressed: () => Navigator.pop(context),
                child: Text('留在本章', style: TextStyle(color: mutedTextColor)),
              ),
              const Spacer(),
              FilledButton(
                key: const ValueKey('reader-book-end-open'),
                onPressed: () {
                  Navigator.pop(context);
                  onOpen?.call();
                },
                style: FilledButton.styleFrom(backgroundColor: accentColor),
                child: const Text('查看详情'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
