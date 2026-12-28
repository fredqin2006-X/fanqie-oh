import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/models/comment_identity.dart';
import 'package:fqapp/models/comment_reply.dart';

/// Recorded from a live `/api/v1/comments/{id}/replies` response. The body sits
/// under `Common` with a capital C.
Map<String, dynamic> _payload({bool hasMore = false, int total = 2}) => {
  'code': 0,
  'data': {
    'reply_list': [
      {
        'reply_id': '7538174107558331161',
        'Common': {
          'comment_type': 0,
          'content': {'text': '插眼'},
          'create_timestamp': 1755132718,
          'user_info': {
            'base_info': {
              'user_id': '321516697821774',
              'user_name': '羡长生.^',
              'user_avatar': 'https://example.test/u.heic',
            },
          },
        },
        'stat': {'digg_count': 3, 'reply_count': 0},
      },
      {
        'reply_id': '2',
        'Common': {
          'content': {'text': '不就是虐文吗？等我消息'},
          'create_timestamp': 1755132718,
          'user_info': {
            'base_info': {'user_name': '^沈菥.'},
          },
        },
        'stat': {'digg_count': 3},
      },
    ],
    'comment_list_info': {'cursor': '5', 'has_more': hasMore, 'total': total},
  },
};

void main() {
  group('楼主身份', () {
    const asset = '0123456789abcdef0123456789abcdef';
    const parent = BookComment(
      userName: '林',
      userId: '#_masked',
      userAvatar: 'https://p1.example.test/avatar/$asset~small.jpeg?x=1',
    );
    const owner = CommentReply(
      userName: '林',
      userId: '123',
      userAvatar: 'https://p2.example.test/avatar/$asset~large.jpeg?x=2',
    );

    test('同一账号可改昵称，数字账号冲突时头像和昵称均不能覆盖', () {
      expect(owner.isByCommenter(const BookComment(userId: '2_123')), isTrue);
      expect(
        owner.isByCommenter(
          const BookComment(
            userId: '456',
            userName: '林',
            userAvatar: 'https://p2.example.test/avatar/$asset',
          ),
        ),
        isFalse,
      );
      for (final id in ['', '0', '2_0', '-1', 'null']) {
        expect(
          CommentReply(userId: id).isByCommenter(BookComment(userId: id)),
          isFalse,
        );
      }
    });

    test('主评论账号被遮蔽时需要同名且引用同一头像资源', () {
      expect(owner.isByCommenter(parent), isTrue);
      for (final other in [
        const CommentReply(userName: '林', userId: '456'),
        const CommentReply(
          userName: '林',
          userId: '456',
          userAvatar: 'https://p2.example.test/other/$asset',
        ),
        CommentReply(
          userName: '陌生人',
          userId: '456',
          userAvatar: parent.userAvatar,
        ),
        CommentReply(userName: '林', userId: '0', userAvatar: parent.userAvatar),
      ]) {
        expect(other.isByCommenter(parent), isFalse);
      }
      for (final shared in [
        'https://example.test/default.png',
        'https://p3-novel.byteimg.com/img/novel-static/$asset~tplv-1yzifmftcy-expand:200:0:0.png',
        'https://p3-reading-sign.fqnovelpic.com/novel-static/$asset~tplv-obj.image',
        'https://p3-novel.byteimg.com/origin/novel-static/$asset',
        'https://p3-reading-sign.fqnovelpic.com/tos-cn-i-0000/$asset~tplv-s85hriknmn-jpeg-v1:144:0.heic',
        'https://example.test/static/$asset',
        'https://example.test/default/$asset',
        'https://example.test/placeholder/$asset',
      ]) {
        final reply = CommentReply(
          userName: '林',
          userId: '456',
          userAvatar: shared,
        );
        final maskedComment = BookComment(
          userName: '林',
          userId: '#_masked',
          userAvatar: shared,
        );
        expect(reply.isByCommenter(maskedComment), isFalse, reason: shared);
        expect(
          CommentReplyPage(replies: [reply]).threadOwnerId(maskedComment),
          isNull,
          reason: shared,
        );
      }
    });

    test('同一账号混用 2_ 前缀时楼主判定保持一致且不误判冲突', () {
      final prefixedOwner = CommentReply(
        userName: owner.userName,
        userId: '2_123',
        userAvatar: owner.userAvatar,
      );
      final maskedOwnerId = CommentReplyPage(
        replies: [prefixedOwner, owner],
      ).threadOwnerId(parent);
      expect(maskedOwnerId, '123');
      expect(sameCommentAccount(prefixedOwner.userId, maskedOwnerId!), isTrue);
      expect(sameCommentAccount(owner.userId, maskedOwnerId), isTrue);

      final directOwnerId = CommentReplyPage(
        replies: [owner, prefixedOwner],
      ).threadOwnerId(const BookComment(userId: '2_123'));
      expect(directOwnerId, '123');
      expect(sameCommentAccount(owner.userId, directOwnerId!), isTrue);
      expect(sameCommentAccount(prefixedOwner.userId, directOwnerId), isTrue);
    });

    test('同一楼层跨页出现同名同头像的多个账号时不猜楼主', () {
      final other = CommentReply(
        userId: '456',
        userName: owner.userName,
        userAvatar: owner.userAvatar,
      );
      expect(
        const CommentReplyPage(replies: [owner, owner]).threadOwnerId(parent),
        '123',
      );
      final page = CommentReplyPage(replies: [owner, other]);
      expect(page.threadOwnerId(parent), isNull);
      expect(page.threadOwnerId(const BookComment(userId: '456')), '456');
      expect(
        CommentReplyPage(
          replies: [
            owner,
            other,
            CommentReply(userId: parent.userId),
          ],
        ).threadOwnerId(parent),
        parent.userId,
      );
      expect(
        const CommentReply(
          replyToUserId: '2_456',
        ).replyTargetLabel('用户', commentAuthorId: '456'),
        '回复 @用户',
      );
    });

    test('原始 JSON：内层掩码账号由外层数字账号补全后，只有真实楼主被标注', () {
      final page = parseParagraphComments({
        'code': 0,
        'data': {
          'data_list': [
            {
              'comment': {
                'comment_id': 'c1',
                'common': {
                  'content': {'text': '主评论'},
                  'user_info': {
                    'base_info': {
                      'user_id': '#_masked',
                      'user_name': '林',
                      'user_avatar':
                          'https://p1.example.test/avatar/$asset~small.jpeg?x=1',
                    },
                    'user_id': 123,
                  },
                },
                'stat': {'reply_count': 2},
              },
            },
          ],
        },
      });
      final comment = page.comments.single;
      expect(comment.userId, '123');

      final replies = CommentReplyPage.fromPayload({
        'code': 0,
        'data': {
          'reply_list': [
            {
              'reply_id': 'r456',
              'Common': {
                'content': {'text': '同名同头像'},
                'user_info': {
                  'base_info': {
                    'user_id': '456',
                    'user_name': '林',
                    'user_avatar':
                        'https://p2.example.test/avatar/$asset~large.jpeg?x=2',
                  },
                  'user_id': '456',
                },
              },
            },
            {
              'reply_id': 'r123',
              'Common': {
                'content': {'text': '改昵称换头像'},
                'user_info': {
                  'base_info': {
                    'user_id': '123',
                    'user_name': '改名后',
                    'user_avatar':
                        'https://p3.example.test/other/ffffffffffffffffffffffffffffffff.png',
                  },
                  'user_id': 123,
                },
              },
            },
          ],
        },
      });
      expect(replies.replies[0].isByCommenter(comment), isFalse);
      expect(replies.replies[1].isByCommenter(comment), isTrue);
      expect(replies.threadOwnerId(comment), '123');
    });

    test('原始 JSON：仅掩码时保留昵称头像联合推断，默认头像与跨页冲突均不猜楼主', () {
      Map<String, dynamic> commentPayload(String avatar, {String? outerId}) => {
        'code': 0,
        'data': {
          'data_list': [
            {
              'comment': {
                'comment_id': 'c1',
                'common': {
                  'content': {'text': '主评论'},
                  'user_info': {
                    'base_info': {
                      'user_id': '#_masked',
                      'user_name': '林',
                      'user_avatar': avatar,
                    },
                    'user_id': ?outerId,
                  },
                },
                'stat': {'reply_count': 1},
              },
            },
          ],
        },
      };
      Map<String, dynamic> replyPayload(
        String id,
        String userId,
        String name,
        String avatar,
      ) => {
        'code': 0,
        'data': {
          'reply_list': [
            {
              'reply_id': id,
              'Common': {
                'content': {'text': '回复 $id'},
                'user_info': {
                  'base_info': {
                    'user_id': userId,
                    'user_name': name,
                    'user_avatar': avatar,
                  },
                  'user_id': userId,
                },
              },
            },
          ],
        },
      };
      const privateAvatar =
          'https://p1.example.test/avatar/$asset~small.jpeg?x=1';
      final comment = parseParagraphComments(
        commentPayload(privateAvatar),
      ).comments.single;
      expect(comment.userId, '#_masked');
      final matching = CommentReplyPage.fromPayload(
        replyPayload(
          'r1',
          '456',
          '林',
          'https://p2.example.test/avatar/$asset~large.jpeg?x=2',
        ),
      );
      expect(matching.threadOwnerId(comment), '456');

      const sharedAvatar =
          'https://p3-novel.byteimg.com/img/novel-static/$asset~tplv-1yzifmftcy-expand:200:0:0.png';
      final defaultAvatarReply = CommentReplyPage.fromPayload(
        replyPayload('r2', '789', '林', sharedAvatar),
      ).replies.single;
      expect(defaultAvatarReply.isByCommenter(comment), isFalse);

      final page1 = CommentReplyPage.fromPayload(
        replyPayload(
          'r1',
          '456',
          '林',
          'https://p2.example.test/avatar/$asset~large.jpeg?x=2',
        ),
      );
      final page2 = CommentReplyPage.fromPayload(
        replyPayload(
          'r3',
          '789',
          '林',
          'https://p2.example.test/avatar/$asset~large.jpeg?x=2',
        ),
      );
      final combined = CommentReplyPage(
        replies: [...page1.replies, ...page2.replies],
      );
      expect(combined.threadOwnerId(comment), isNull);

      final onlyMasked = parseParagraphComments(
        commentPayload(privateAvatar, outerId: '#_other'),
      ).comments.single;
      expect(onlyMasked.userId, '#_masked');
    });
  });

  group('commentUserId', () {
    test('内层有效账号优先，内层掩码或缺省时才采用外层数字账号', () {
      expect(commentUserId({'user_id': '#_masked'}, {'user_id': 123}), '123');
      expect(
        commentUserId({'user_id': '#_masked'}, {'user_id': '2_123'}),
        '123',
      );
      expect(commentUserId({'user_id': '456'}, {'user_id': '123'}), '456');
      expect(commentUserId({'user_id': '2_456'}, {'user_id': '123'}), '456');
      expect(commentUserId({'user_id': '0'}, {'user_id': '123'}), '123');
      expect(commentUserId({'user_id': '-1'}, {'user_id': '123'}), '123');
      expect(commentUserId({'user_id': 'null'}, {'user_id': '123'}), '123');
      expect(commentUserId({'user_id': '2_0'}, {'user_id': '123'}), '123');
      expect(commentUserId(const {}, {'user_id': 123}), '123');
      expect(commentUserId({'user_id': '#_masked'}, const {}), '#_masked');
      expect(
        commentUserId({'user_id': '#_masked'}, {'user_id': '#_other'}),
        '#_masked',
      );
      expect(
        commentUserId({'user_id': 'review-author'}, {'user_id': '123'}),
        'review-author',
      );
      expect(
        commentUserId(const {}, {'user_id': 'review-author'}),
        'review-author',
      );
      expect(commentUserId({'user_id_str': '123'}, {'user_id_str': '123'}), '');
      expect(
        commentUserId({'user_id_str': '123'}, {'user_id': '#_masked'}),
        '#_masked',
      );
    });
  });

  group('CommentReplyPage', () {
    test('reads the replies with their author and digg count', () {
      final page = CommentReplyPage.fromPayload(_payload());
      expect(page.replies, hasLength(2));
      final first = page.replies.first;
      expect(first.id, '7538174107558331161');
      expect(first.text, '插眼');
      expect(first.userName, '羡长生.^');
      expect(first.userAvatar, 'https://example.test/u.heic');
      expect(first.diggCount, 3);
    });

    test('accepts the lowercase common key too', () {
      final page = CommentReplyPage.fromPayload({
        'code': 0,
        'data': {
          'reply_list': [
            {
              'reply_id': '1',
              'common': {
                'content': {'text': '小写'},
              },
            },
          ],
        },
      });
      expect(page.replies.single.text, '小写');
    });

    test(
      'reads recipient metadata from the reply entry and its common data',
      () {
        final page = CommentReplyPage.fromPayload({
          'data': {
            'reply_list': [
              {
                'reply_to_user_info': {
                  'base_info': {'user_name': '外层目标'},
                },
                'reply': {
                  'reply_id': 'wrapped',
                  'Common': {
                    'content': {'text': '第一条'},
                  },
                },
              },
              {
                'reply_id': 'common',
                'Common': {
                  'content': {'text': '第二条'},
                  'reply_to_user_info': {
                    'user_info': {
                      'base_info': {'nick_name': '', 'user_name': '同层目标'},
                    },
                  },
                },
              },
            ],
          },
        });
        expect(page.replies.map((reply) => reply.replyToUserName), [
          '外层目标',
          '同层目标',
        ]);
      },
    );

    test('only direct replies fall back to the comment author', () {
      final direct = CommentReplyPage.fromPayload(_payload()).replies.first;
      expect(direct.replyTargetLabel('楼主'), '回复 @楼主');
      expect(direct.replyTargetLabel(''), '回复本条评论');

      final unresolved = CommentReply.fromRaw({
        'reply_id': 'nested',
        'reply_to_reply_id': 'another-reply',
        'Common': {
          'content': {'text': '回复'},
        },
      });
      expect(unresolved?.replyTargetLabel('楼主'), '回复对象未知');
    });

    test('resolves ID-only recipients from loaded replies and the parent', () {
      // Live response shape: target base_info is empty, IDs are retained.
      final target = CommentReply.fromRaw({
        'reply_id': 'r1',
        'Common': {
          'content': {'text': '第一条'},
          'user_info': {
            'base_info': {'user_name': '第一位读者', 'user_id': 'u1'},
          },
        },
      })!;
      final nested = CommentReply.fromRaw({
        'reply_id': 'r2',
        'reply_to_reply_id': 'r1',
        'reply_to_user_info': {'base_info': {}, 'user_id': 'u1'},
        'Common': {
          'content': {'text': '第二条'},
        },
      })!;
      expect(target.userId, 'u1');
      expect(nested.replyToReplyId, 'r1');
      expect(nested.replyToUserId, 'u1');
      expect(nested.replyTargetLabel('楼主'), '回复对象未知');
      expect(
        nested.replyTargetLabel('楼主', loadedReplies: [target, nested]),
        '回复 @第一位读者',
      );
      expect(
        nested.replyTargetLabel('第一位读者', commentAuthorId: 'u1'),
        '回复 @第一位读者',
      );
      expect(
        const CommentReply(
          replyToUserId: 'u1',
        ).replyTargetLabel('楼主', loadedReplies: [target]),
        '回复 @第一位读者',
      );
      expect(
        const CommentReply(
          replyToUserName: '接口昵称',
          replyToReplyId: 'r1',
        ).replyTargetLabel('楼主', loadedReplies: [target]),
        '回复 @接口昵称',
      );
      expect(
        const CommentReply(
          replyToUserId: 'missing',
        ).replyTargetLabel('楼主', loadedReplies: [target]),
        '回复对象未知',
      );
    });

    test('reads the total and the more flag', () {
      final page = CommentReplyPage.fromPayload(
        _payload(hasMore: true, total: 5),
      );
      expect(page.totalCount, 5);
      expect(page.hasMore, isTrue);
      expect(page.cursor, '5');
      expect(page.headerLabel, '共 5 条回复');
    });

    test('playlet replies use common_list_info for count and pagination', () {
      final payload = _payload();
      final data = payload['data'] as Map<String, dynamic>;
      data.remove('comment_list_info');
      data['common_list_info'] = {
        'cursor': 'reply-cursor',
        'has_more': true,
        'total': 17,
      };
      final page = CommentReplyPage.fromPayload(payload);
      expect(page.replies, hasLength(2));
      expect(page.totalCount, 17);
      expect(page.hasMore, isTrue);
      expect(page.cursor, 'reply-cursor');
    });

    test('a zero total still yields a header', () {
      final page = CommentReplyPage.fromPayload(_payload(total: 0));
      expect(page.headerLabel, '回复');
    });

    test('parses the publish time from seconds', () {
      final reply = CommentReplyPage.fromPayload(_payload()).replies.first;
      expect(reply.createdAt, isNotNull);
      // 1755132718 is a plausible 2025 timestamp, not a 1970 one.
      expect(reply.createdAt!.year, greaterThan(2020));
    });

    test('relative time reads in Chinese units', () {
      final now = DateTime(2026, 9, 11, 12);
      CommentReply at(Duration ago) =>
          CommentReply(text: 'x', createdAt: now.subtract(ago));
      expect(at(const Duration(seconds: 30)).relativeTime(now: now), '刚刚');
      expect(at(const Duration(minutes: 5)).relativeTime(now: now), '5分钟前');
      expect(at(const Duration(hours: 3)).relativeTime(now: now), '3小时前');
      expect(at(const Duration(days: 2)).relativeTime(now: now), '2天前');
      expect(at(const Duration(days: 60)).relativeTime(now: now), '2个月前');
      expect(at(const Duration(days: 400)).relativeTime(now: now), '1年前');
    });

    test('a reply without a timestamp has no relative time', () {
      expect(const CommentReply(text: 'x').relativeTime(), '');
    });

    test('replies without text are dropped', () {
      final page = CommentReplyPage.fromPayload({
        'code': 0,
        'data': {
          'reply_list': [
            {
              'reply_id': '1',
              'Common': {
                'content': {'text': ''},
              },
            },
            {'reply_id': '2', 'Common': {}},
            {'reply_id': '3'},
            {
              'reply_id': '4',
              'Common': {
                'content': {'text': '保留'},
              },
            },
          ],
        },
      });
      expect(page.replies, hasLength(1));
      expect(page.replies.single.text, '保留');
    });

    test('a business error yields an empty page', () {
      expect(CommentReplyPage.fromPayload({'code': 103001}).isEmpty, isTrue);
      expect(CommentReplyPage.empty.isEmpty, isTrue);
      expect(CommentReplyPage.empty.isNotEmpty, isFalse);
    });

    test('a malformed payload yields an empty page', () {
      expect(CommentReplyPage.fromPayload({'code': 0}).isEmpty, isTrue);
      expect(
        CommentReplyPage.fromPayload({'code': 0, 'data': 'x'}).isEmpty,
        isTrue,
      );
    });

    test('a missing user still yields usable text', () {
      final page = CommentReplyPage.fromPayload({
        'code': 0,
        'data': {
          'reply_list': [
            {
              'reply_id': '1',
              'Common': {
                'content': {'text': '匿名'},
              },
            },
          ],
        },
      });
      expect(page.replies.single.text, '匿名');
      expect(page.replies.single.userName, '');
      expect(page.replies.single.userAvatar, '');
      expect(page.replies.single.diggCount, 0);
    });
  });
}
