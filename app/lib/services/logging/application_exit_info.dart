import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'log_codec.dart';
import 'log_models.dart';

/// A separate bounded archive keeps exit evidence available even when ordinary
/// startup/network logs rotate. Restored records are never appended to app.log.
class ApplicationExitDiagnostics {
  static const limit = 5;
  static const tag = 'android-exit';
  static const fileName = 'application-exits.json';
  static const _channel = MethodChannel('fqapp/application_exit_info');

  Future<List<LogEntry>> collect({
    Directory? directory,
    Future<List<dynamic>?> Function()? readHistory,
  }) async {
    if (readHistory == null && !Platform.isAndroid) return const [];
    final records = <int, _ExitRecord>{};
    File? archive;
    try {
      final support = directory ?? await getApplicationSupportDirectory();
      archive = File('${support.path}/logs/$fileName');
      if (await archive.exists() && await archive.length() <= 32768) {
        _merge(records, jsonDecode(await archive.readAsString()) as List);
      }
    } catch (_) {
      // An unreadable archive must not suppress the system query.
    }
    var changed = false;
    try {
      final history =
          await (readHistory?.call() ??
              _channel.invokeListMethod<dynamic>('read'));
      changed = _merge(records, history ?? const []);
    } catch (_) {
      // Missing/old platform bridge and OEM failures are silent; keep the archive.
    }
    final recent = records.values.toList()
      ..sort((a, b) => a.timestamp.compareTo(b.timestamp));
    final bounded = recent.length > limit
        ? recent.sublist(recent.length - limit)
        : recent;
    if (changed && archive != null) {
      try {
        await archive.parent.create(recursive: true);
        final pending = File('${archive.path}.tmp');
        await pending.writeAsString(
          jsonEncode(bounded.map((e) => e.values).toList()),
          flush: true,
        );
        // Same-directory atomic replacement: no separate checkpoint that could
        // advance before the corresponding evidence is durable.
        await pending.rename(archive.path);
      } catch (_) {
        // Still export this session's evidence if storage is unavailable.
      }
    }
    return bounded.map((e) => e.entry).toList();
  }

  static bool _merge(Map<int, _ExitRecord> records, List<dynamic> input) {
    var changed = false;
    for (final value in input.take(limit)) {
      final record = _ExitRecord.parse(value);
      if (record == null || records.containsKey(record.timestamp)) continue;
      records[record.timestamp] = record;
      changed = true;
    }
    return changed;
  }
}

class _ExitRecord {
  _ExitRecord(this.values);
  final Map<String, Object> values;
  int get timestamp => values['timestamp']! as int;

  static _ExitRecord? parse(dynamic input) {
    if (input is! Map) return null;
    final values = <String, Object>{};
    for (final key in const [
      'timestamp',
      'reason',
      'status',
      'importance',
      'pssKb',
      'rssKb',
      'pid',
    ]) {
      final value = input[key];
      if (value is! int) return null;
      values[key] = value;
    }
    final timestamp = values['timestamp']! as int;
    if (timestamp <= 0 || timestamp > 8640000000000000) return null;
    for (final key in const ['processName', 'description']) {
      final text = input[key];
      if (text is String) {
        final max = key == 'description' ? 512 : 128;
        values[key] = LogCodec.sanitizeText(
          text.length > max ? text.substring(0, max) : text,
        ).replaceAll(RegExp(r'[\r\n]+'), ' ');
      }
    }
    return _ExitRecord(values);
  }

  LogEntry get entry {
    final reason = values['reason']! as int;
    final importance = values['importance']! as int;
    final time = DateTime.fromMillisecondsSinceEpoch(timestamp);
    String memory(String key) {
      final kb = values[key]! as int;
      return kb > 0
          ? '$kb KiB (${(kb / 1024).toStringAsFixed(1)} MiB)'
          : '$kb KiB（系统未提供）';
    }

    return LogEntry(
      time: time,
      level: LogLevel.info,
      tag: ApplicationExitDiagnostics.tag,
      message:
          '退出原因：${_reason(reason, values['status']! as int)}（reason=$reason）；'
          '退出时间：${time.toIso8601String()}（timestamp=$timestamp）\n'
          'PSS=${memory('pssKb')}；RSS=${memory('rssKb')}；'
          '内存为系统退出前最近采样，非退出瞬间值\n'
          '进程重要性：${_importance(importance)}（importance=$importance）；'
          'status=${values['status']}；pid=${values['pid']}；'
          '进程：${values['processName'] ?? '未知'}\n'
          '系统说明：${values['description'] ?? '无'}',
    );
  }

  static String _reason(int code, int status) => switch (code) {
    0 => '未知原因',
    1 => status == 0 ? '进程自行退出（正常退出）' : '进程自行退出（非零退出状态）',
    2 => '进程被信号终止（具体信号见 status）',
    3 => '系统因低内存杀死进程',
    4 => 'Java/Kotlin 未处理异常崩溃',
    5 => '原生代码崩溃',
    6 => '应用无响应（ANR）',
    7 => '进程初始化失败',
    8 => '权限变更导致退出',
    9 => '系统因资源占用过高终止进程',
    10 => '用户请求终止（强行停止或移除任务等）',
    11 => '用户停止运行（用户或配置空间被停止）',
    12 => '依赖进程退出',
    13 => '系统其他原因终止进程',
    14 => '系统冻结进程时终止',
    15 => '应用软件包状态变更',
    16 => '应用更新导致退出',
    _ => '未知原因（新系统原因码）',
  };

  static String _importance(int code) => switch (code) {
    100 => '前台',
    125 => '前台服务',
    200 => '用户可见',
    225 => '可察觉（中等）',
    230 => '可察觉',
    300 => '后台服务',
    325 => '顶层休眠',
    350 => '不能保存状态',
    400 => '后台缓存',
    1000 => '进程已不存在',
    _ => '其他或未知重要性',
  };
}
