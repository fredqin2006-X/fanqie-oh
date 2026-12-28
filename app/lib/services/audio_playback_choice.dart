import 'package:flutter/foundation.dart';

/// 一次性睡眠定时。按章计数时包含正在播放的章节。
@immutable
class SleepTimerChoice {
  const SleepTimerChoice.off() : minutes = null, chapters = null;
  const SleepTimerChoice.endOfChapter() : this.chapters(1);
  const SleepTimerChoice.chapters(int value)
    : assert(value > 0),
      chapters = value,
      minutes = null;
  const SleepTimerChoice.minutes(int value)
    : assert(value > 0),
      minutes = value,
      chapters = null;

  final int? minutes;
  final int? chapters;

  bool get endOfChapter => chapters == 1;
  bool get isOff => minutes == null && chapters == null;

  /// 仅在实际播完（含跳过片尾）时调用。目录到底时清除未用完的章数。
  SleepTimerChoice afterChapter({required bool isLast}) {
    final count = chapters;
    if (count == null) return this;
    if (count <= 1 || isLast) return const SleepTimerChoice.off();
    return SleepTimerChoice.chapters(count - 1);
  }

  @override
  bool operator ==(Object other) =>
      other is SleepTimerChoice &&
      other.minutes == minutes &&
      other.chapters == chapters;

  @override
  int get hashCode => Object.hash(minutes, chapters);
}

/// 按书配置的跳过片头 / 片尾，单位秒。
///
/// 官方 `du`/`dq` = 「跳过片头 / 跳过片尾」，`e8`/`e9`/`e_` = 设置成功的提示，
/// 说明这是**按书**保存的偏好，而不是全局开关。
@immutable
class AudioSkipPoints {
  const AudioSkipPoints({this.introSeconds = 0, this.outroSeconds = 0});

  final int introSeconds;
  final int outroSeconds;

  static const none = AudioSkipPoints();

  bool get isActive => introSeconds > 0 || outroSeconds > 0;

  /// 片头跳点：必须大于 0 且小于总时长，否则视为无效配置。
  Duration? introSeek(Duration duration) {
    if (introSeconds <= 0 || duration <= Duration.zero) return null;
    final target = Duration(seconds: introSeconds);
    return target < duration ? target : null;
  }

  /// 是否已进入片尾跳过区间（距离结束不足 [outroSeconds]）。
  bool atOutro(Duration position, Duration duration) {
    if (outroSeconds <= 0 || duration <= Duration.zero) return false;
    if (position <= Duration.zero) return false;
    return duration - position <= Duration(seconds: outroSeconds);
  }

  @override
  bool operator ==(Object other) =>
      other is AudioSkipPoints &&
      other.introSeconds == introSeconds &&
      other.outroSeconds == outroSeconds;

  @override
  int get hashCode => Object.hash(introSeconds, outroSeconds);
}
