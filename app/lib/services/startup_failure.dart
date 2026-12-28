import 'dart:async';

enum StartupStage {
  hive('Hive', '无法打开本地数据目录，请稍后重试。'),
  history('历史记录', '无法读取历史记录，请重试；若仍失败，请提供应用日志。'),
  readingStatistics('阅读统计', '无法读取阅读统计，请重试；若仍失败，请提供应用日志。'),
  watchedEpisodes('已看集记录', '无法读取已看集记录，请重试；若仍失败，请提供应用日志。'),
  shelf('书架', '无法读取书架，请重试；若仍失败，请提供应用日志。'),
  sharedPreferences('SharedPreferences', '无法读取应用设置，请重试；若仍失败，请提供应用日志。');

  const StartupStage(this.label, this.hint);

  final String label;
  final String hint;
}

/// Carries the failing step through the concurrent local-data startup gate.
class StartupFailure implements Exception {
  const StartupFailure(this.stage, this.cause);

  final StartupStage stage;
  final Object cause;

  static Future<T> run<T>(
    StartupStage stage,
    FutureOr<T> Function() initialize,
  ) async {
    try {
      return await initialize();
    } on StartupFailure {
      rethrow;
    } catch (error, stack) {
      Error.throwWithStackTrace(StartupFailure(stage, error), stack);
    }
  }

  @override
  String toString() => '${stage.label}: $cause';
}
