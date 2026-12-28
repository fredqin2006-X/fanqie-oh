import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/comment_user_config.dart';

void main() {
  test('defaults keep the comment entry visible', () {
    for (final payload in <Map<String, dynamic>>[
      {},
      {'data': null},
      {'data': 'oops'},
    ]) {
      final config = CommentUserConfig.fromPayload(payload);
      expect(config.show, isTrue, reason: 'payload=$payload');
      expect(config.hasParaCommentLiteMode, isFalse);
    }
  });

  test('parses the switches returned by user_config/get', () {
    final config = CommentUserConfig.fromPayload({
      'data': {
        'show': true,
        'has_para_comment_lite_mode': false,
        'can_publish_voice_comment': 1,
        'available_bid_list': ['1', ' 2 ', ''],
        'user_modify_time': 1700000000,
        'user': {'1': 1, '4': 0, '5': '1'},
        'server': {'1': true, '4': false},
      },
    });
    expect(config.show, isTrue);
    expect(config.canPublishVoiceComment, isTrue);
    expect(config.availableBidList, ['1', '2']);
    expect(config.userModifyTime, 1700000000);
    expect(config.user, {'1': 1, '4': 0, '5': 1});
    expect(config.server, {'1': 1, '4': 0});
  });

  test(
    'explicit show=false hides the entry while absent show stays visible',
    () {
      expect(
        CommentUserConfig.fromPayload({
          'data': {'show': false},
        }).show,
        isFalse,
      );
      expect(
        CommentUserConfig.fromPayload({
          'data': {'show': 0},
        }).show,
        isFalse,
      );
      expect(CommentUserConfig.fromPayload({'data': {}}).show, isTrue);
    },
  );
}
