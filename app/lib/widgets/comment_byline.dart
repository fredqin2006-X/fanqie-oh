import 'package:flutter/material.dart';

import '../models/comment_identity.dart';
import 'home/home_design.dart';

/// The posting account owns these labels. The recipient and the book author's
/// reaction do not identify who wrote the comment.
class CommentByline extends StatelessWidget {
  const CommentByline({
    super.key,
    required this.name,
    required this.userId,
    required this.bookAuthorId,
    this.isThreadOwner = false,
    this.trailing = const [],
  });

  final Widget name;
  final String userId;
  final String bookAuthorId;
  final bool isThreadOwner;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(color: HomePalette.accentOf(context), fontSize: 11);
    return Wrap(
      spacing: 5,
      runSpacing: 3,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        name,
        if (sameCommentAccount(userId, bookAuthorId))
          Text('本书作者', style: style),
        if (isThreadOwner) Text('楼主', style: style),
        ...trailing,
      ],
    );
  }
}
