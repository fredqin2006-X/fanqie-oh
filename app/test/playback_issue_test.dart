import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/native_player.dart';
import 'package:fqapp/services/playback_issue.dart';

void main() {
  test('successful transfer status does not hide the Media3 decoding code', () {
    final error = NativePlaybackException(
      'Playback failed',
      errorCode: 4003,
      httpStatusCode: 206,
    );

    expect(PlaybackIssue.fromError(error), PlaybackIssue.decoding);
    expect(PlaybackIssue.fromError(error).name, 'decoding');
  });

  test('Media3 resource reclamation classifies as decoding', () {
    final error = NativePlaybackException('Playback failed', errorCode: 4006);

    expect(PlaybackIssue.fromError(error), PlaybackIssue.decoding);
    expect(PlaybackIssue.fromError(error).name, 'decoding');
  });

  test('4003 uses startup defaults and playback-specific copy', () {
    const issue = PlaybackIssue.decoding;

    expect(issue.titleFor(errorCode: 4003), '视频解析失败');
    expect(issue.messageFor(errorCode: 4003), '视频格式可能不受支持，可以重试或切换其他剧集。');
    expect(issue.titleFor(errorCode: 4003, duringPlayback: true), '播放中断（解码异常）');
    expect(
      issue.messageFor(errorCode: 4003, duringPlayback: true),
      '播放过程中解码器发生异常，请重试或切换其他剧集。',
    );
  });

  test('malformed content is distinct from unsupported formats', () {
    const issue = PlaybackIssue.decoding;

    expect(issue.titleFor(errorCode: 2003), '视频内容异常');
    expect(issue.messageFor(errorCode: 3001), isNot(contains('不支持')));
    expect(issue.messageFor(errorCode: 3002), isNot(contains('不支持')));
    expect(issue.messageFor(errorCode: 3003), contains('容器'));
    expect(issue.messageFor(errorCode: 3003), contains('不支持'));
    expect(issue.messageFor(errorCode: 3004), contains('播放清单'));
    expect(issue.messageFor(errorCode: 3004), contains('不支持'));
  });

  test('decoder capability and resource failures have explicit copy', () {
    const issue = PlaybackIssue.decoding;

    expect(issue.titleFor(errorCode: 4001), contains('初始化'));
    expect(issue.titleFor(errorCode: 4002), contains('查询'));
    expect(issue.titleFor(errorCode: 4004), contains('设备解码能力'));
    expect(issue.messageFor(errorCode: 4005), contains('视频格式可能不受支持'));
    expect(issue.messageFor(errorCode: 4006), contains('系统回收'));
    expect(issue.messageFor(errorCode: 4006), contains('其他应用占用'));
  });

  test('non-decoding issues keep their existing default copy', () {
    const issue = PlaybackIssue.network;

    expect(issue.titleFor(errorCode: 4006), issue.title);
    expect(issue.messageFor(errorCode: 4006), issue.message);
  });
}
