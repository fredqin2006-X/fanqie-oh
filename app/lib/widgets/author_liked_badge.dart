import 'package:flutter/material.dart';

/// 「作者赞过」小标：书籍作者给这条评论点过赞（官方同款灰底小胶囊）。
class AuthorLikedBadge extends StatelessWidget {
  const AuthorLikedBadge({super.key, required this.mutedColor, this.minHeight});

  final Color mutedColor;

  /// Optional minimum height matching the adjacent username line height
  /// without clipping when system text scaling grows.
  final double? minHeight;

  @override
  Widget build(BuildContext context) => Container(
    constraints: minHeight == null
        ? null
        : BoxConstraints(minHeight: minHeight!),
    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
    decoration: BoxDecoration(
      color: mutedColor.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(3),
    ),
    child: Center(
      widthFactor: 1,
      heightFactor: 1,
      child: Text(
        '作者赞过',
        textAlign: TextAlign.center,
        style: TextStyle(color: mutedColor, fontSize: 10.5, height: 1),
      ),
    ),
  );
}
