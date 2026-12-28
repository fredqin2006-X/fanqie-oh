import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/app_log.dart';
import 'package:fqapp/services/logging/application_exit_info.dart';
import 'package:fqapp/services/logging/log_export.dart';

Map<String, Object> record(int timestamp, {int reason = 10}) => {
  'timestamp': timestamp,
  'reason': reason,
  'status': 0,
  'importance': 100,
  'pssKb': 65536,
  'rssKb': 131072,
  'pid': 1234,
  'processName': 'com.fqapp.fqapp',
  'description': 'test exit',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late ApplicationExitDiagnostics collector;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('exit-info-');
    collector = ApplicationExitDiagnostics();
    await AppLog.instance.resetForTest();
  });
  tearDown(() async {
    await AppLog.instance.resetForTest();
    await directory.delete(recursive: true);
  });

  test(
    'system values reach both existing exports and survive log churn',
    () async {
      final timestamp = DateTime(2026, 12, 11, 12).millisecondsSinceEpoch;
      AppLog.instance.restoreExitHistory(
        await collector.collect(
          directory: directory,
          readHistory: () async => [record(timestamp)],
        ),
      );
      AppLog.instance.install(capacity: 2);
      for (var i = 0; i < 10; i++) {
        AppLog.i('test', 'ordinary log $i');
      }
      final export = CombinedLogExportSnapshot(
        appEntries: AppLog.instance.entries,
        rustEntries: null,
        time: DateTime.now(),
      ).text;
      for (final text in [export, AppLog.instance.exportText()]) {
        expect(text, contains('用户请求终止'));
        expect(text, contains('reason=10'));
        expect(text, contains('2026-12-11T12:00:00.000'));
        expect(text, contains('timestamp=$timestamp'));
        expect(text, contains('PSS=65536 KiB (64.0 MiB)'));
        expect(text, contains('RSS=131072 KiB (128.0 MiB)'));
        expect(text, contains('前台（importance=100）'));
      }
      expect(AppLog.instance.entries, hasLength(3));
    },
  );

  test(
    'timestamp dedup survives restart and does not rewrite identical history',
    () async {
      final input = [record(2000), record(1000), record(2000)];
      final first = await collector.collect(
        directory: directory,
        readHistory: () async => input,
      );
      expect(first, hasLength(2));
      final archive = File(
        '${directory.path}/logs/${ApplicationExitDiagnostics.fileName}',
      );
      final oldTime = DateTime(2020);
      await archive.setLastModified(oldTime);
      final second = await ApplicationExitDiagnostics().collect(
        directory: directory,
        readHistory: () async => input,
      );
      expect(second.map((e) => e.message), first.map((e) => e.message));
      expect(await archive.lastModified(), oldTime);
      AppLog.instance.restoreExitHistory(first);
      AppLog.instance.restoreExitHistory(second);
      expect(AppLog.instance.entries, hasLength(2));
    },
  );

  test('archive and exports keep only the latest five timestamps', () async {
    await collector.collect(
      directory: directory,
      readHistory: () async => [for (var i = 5; i > 0; i--) record(i * 1000)],
    );
    final entries = await collector.collect(
      directory: directory,
      readHistory: () async => [for (var i = 8; i > 3; i--) record(i * 1000)],
    );
    expect(entries.map((e) => e.time.millisecondsSinceEpoch), [
      4000,
      5000,
      6000,
      7000,
      8000,
    ]);
    final archive = File(
      '${directory.path}/logs/${ApplicationExitDiagnostics.fileName}',
    );
    expect(jsonDecode(await archive.readAsString()), hasLength(5));
  });

  test(
    'unsupported and failed bridge are silent and preserve stored evidence',
    () async {
      expect(
        await collector.collect(
          directory: directory,
          readHistory: () async => [],
        ),
        isEmpty,
      );
      await collector.collect(
        directory: directory,
        readHistory: () async => [record(1000)],
      );
      for (final error in [
        MissingPluginException(),
        PlatformException(code: 'OEM'),
      ]) {
        final entries = await collector.collect(
          directory: directory,
          readHistory: () async => throw error,
        );
        expect(entries, hasLength(1));
      }
    },
  );

  test('corrupt archive and malformed records cannot break startup', () async {
    final archive = File(
      '${directory.path}/logs/${ApplicationExitDiagnostics.fileName}',
    );
    await archive.parent.create(recursive: true);
    await archive.writeAsString('{broken');
    final entries = await collector.collect(
      directory: directory,
      readHistory: () async => [null, {}, record(-1), record(1000)],
    );
    expect(entries, hasLength(1));
  });

  test('unavailable storage still exports evidence in memory', () async {
    final blocked = File('${directory.path}/blocked');
    await blocked.writeAsString('not a directory');
    final entries = await collector.collect(
      directory: Directory(blocked.path),
      readHistory: () async => [record(1000)],
    );
    expect(entries, hasLength(1));
  });

  test(
    'reasons retain unknown codes and zero memory is explicitly unavailable',
    () async {
      for (final (code, name) in [
        (1, '正常退出'),
        (3, '低内存'),
        (5, '原生代码崩溃'),
        (6, 'ANR'),
        (10, '用户请求终止'),
        (13, '系统其他原因'),
        (999, '未知原因'),
      ]) {
        final entries = await collector.collect(
          directory: directory,
          readHistory: () async => [
            {...record(1000 + code, reason: code), 'pssKb': 0, 'rssKb': 0},
          ],
        );
        final entry = entries.firstWhere(
          (e) => e.message.contains('reason=$code）'),
        );
        expect(entry.message, contains(name));
        expect(entry.message, contains('0 KiB（系统未提供）'));
      }
    },
  );

  test(
    'system description is bounded and uses existing redaction before storage',
    () async {
      final entries = await collector.collect(
        directory: directory,
        readHistory: () async => [
          {
            ...record(1000),
            'description': 'Bearer secret-value\n${'x' * 1000}',
          },
        ],
      );
      final stored = await File(
        '${directory.path}/logs/${ApplicationExitDiagnostics.fileName}',
      ).readAsString();
      expect(entries.single.message, isNot(contains('secret-value')));
      expect(stored, isNot(contains('secret-value')));
      expect(stored.length, lessThan(1000));
    },
  );
}
