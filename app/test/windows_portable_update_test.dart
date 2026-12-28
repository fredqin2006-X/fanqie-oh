import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/windows_portable_update.dart';
import 'package:fqapp/services/windows_update_check.dart';
import 'package:fqapp/widgets/windows_portable_update_dialog.dart';
import 'package:flutter/material.dart';

const _candidate = (
  channel: 'preview',
  source: '811a1be7e87f307ac801bb05fdc810cc64edb62f',
  revision: 'f209901e7b4c7c42e7bc1bc4750dfd5659a9876d',
  version: '1.0.207',
  windowsDigest:
      'a96d9c2784db952097d3349ca318df322feab3f49de97e80b5dc1e214671885a',
  zipDigest: 'bc77d806550d5f60a30a050af8e28e7ecb66eb39f2af7cdc94b44896479e1402',
  bytes: 46137344,
  manifestDigest:
      '94b798e8b51db91d64eaaf7376d789c7fedcf8395cc25bbe1c462dfdbdd77bef',
);

class _TestCheck extends WindowsUpdateCheck {
  _TestCheck({
    this.status = UpdateStatus.available,
    this.candidate = _candidate,
    this.target = '1.0.207 · f209901',
    super.version = '1.0.207 (213)',
  }) : super(
         repository: 'ch6vip/novel-sound',
         channel: _candidate.channel,
         revision: _candidate.source,
       );

  final String target;
  final UpdateStatus status;
  final WindowsPortableCandidate? candidate;

  @override
  Future<WindowsUpdateResult> check() async => (status: status, target: target);

  @override
  Future<WindowsUpdatePlan> checkPortable() async =>
      (result: (status: status, target: target), candidate: candidate);
}

class _TestUpdate extends WindowsPortableUpdate {
  @override
  bool recovered = false;
  @override
  UpdateRecovery recovery = UpdateRecovery.unknown;
  int checks = 0;
  int stages = 0;
  int restarts = 0;
  UpdateFailure? checkFailure;
  Completer<void>? checking;
  final done = Completer<void>();
  late void Function(double?) progress;

  @override
  Future<void> check(WindowsPortableCandidate candidate) async {
    expect(candidate, _candidate);
    checks++;
    if (checkFailure case final failure?) throw failure;
    await checking?.future;
  }

  @override
  Future<void> stage(void Function(double?) onProgress) {
    progress = onProgress;
    stages++;
    onProgress(0.5);
    return done.future;
  }

  @override
  void cancel() {
    if (stages > 0 && !done.isCompleted) {
      done.completeError(const UpdateFailure('CANCELLED'));
    }
  }

  @override
  Future<void> restart() async {
    restarts++;
  }
}

class _Launcher implements Process {
  _Launcher(String output, [this.code = 0])
    : stdout = Stream.value(utf8.encode(output));
  final int code;

  @override
  final Stream<List<int>> stdout;
  @override
  Stream<List<int>> get stderr => const Stream.empty();
  @override
  final stdin = IOSink(StreamController<List<int>>()..stream.listen((_) {}));
  @override
  Future<int> get exitCode async => code;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  Future<UpdateFailure> checkFailure(String response, [int code = 21]) async {
    final update = WindowsPortableUpdate(
      startHelper: (_) async => _Launcher(response, code),
    );
    try {
      await update.check(_candidate);
    } on UpdateFailure catch (error) {
      return error;
    }
    fail('Bad receipt accepted');
  }

  test(
    'accept only terminal space errors with canonical byte counts',
    () async {
      final failure = await checkFailure('ERROR SPACE 2097152 0');
      expect(failure.requiredBytes, 2097152);
      expect(failure.availableBytes, 0);
      expect((await checkFailure('ERROR SPACE')).requiredBytes, isNull);
      for (final bad in [
        'ERROR SPACE 2',
        'ERROR SPACE 2 3',
        'ERROR SPACE 2 2',
        'ERROR SPACE 2 -1',
        'ERROR SPACE 0x10 1',
        'ERROR SPACE 02 1',
        'ERROR SPACE 9223372036854775808 1',
        'ERROR SPACE 2 1 extra',
        'ERROR SPACE 2 1\nAVAILABLE 46137344',
        'noise\nERROR SPACE 2 1',
        'ERROR SPACE 2 1\nERROR NETWORK',
        'ERROR CANCELLED',
        'ERROR secret',
      ]) {
        expect((await checkFailure(bad)).code, 'VERIFY', reason: bad);
      }
      expect((await checkFailure('ERROR SPACE 2 1', 0)).code, 'VERIFY');
    },
  );

  test(
    'native errors never allow restart and distinguish manual recovery',
    () async {
      for (final code in [
        'NETWORK',
        'SPACE_CHECK',
        'ACCESS',
        'LOCKED',
        'CHANGED',
        'CORRUPT',
        'VERIFY',
        'SIGNATURE',
        'INCOMPATIBLE',
      ]) {
        final update = WindowsPortableUpdate(
          startHelper: (args) async => args.first == '--check'
              ? _Launcher('AVAILABLE 46137344')
              : _Launcher('AVAILABLE 46137344\nVERIFY\nERROR $code', 21),
        );
        await update.check(_candidate);
        await expectLater(
          update.stage((_) {}),
          throwsA(
            isA<UpdateFailure>()
                .having((f) => f.code, 'code', code)
                .having(
                  (f) => f.manual,
                  'manual',
                  ['VERIFY', 'SIGNATURE', 'INCOMPATIBLE'].contains(code),
                ),
          ),
        );
        await expectLater(update.restart(), throwsA(isA<UpdateFailure>()));
      }
    },
  );

  test('read only exact launcher rollback markers', () {
    final dir = Directory.systemTemp.createTempSync('fq-rollback-');
    final marker = File('${dir.path}/rollback.txt');
    addTearDown(() {
      if (marker.existsSync()) marker.deleteSync();
      dir.deleteSync();
    });
    expect(UpdateRecovery.read(marker), UpdateRecovery.unknown);
    for (final value in UpdateRecovery.values) {
      marker.writeAsStringSync(value.name);
      expect(UpdateRecovery.read(marker), value);
    }
    marker.writeAsStringSync('interrupted private/path');
    expect(UpdateRecovery.read(marker), UpdateRecovery.unknown);
    marker.writeAsBytesSync([255]);
    expect(UpdateRecovery.read(marker), UpdateRecovery.unknown);
  });

  test(
    'an authenticated HTTP range restores progress on the next attempt',
    () async {
      final update = WindowsPortableUpdate(
        startHelper: (args) async => _Launcher(
          args.first == '--check'
              ? 'AVAILABLE 46137344'
              : 'AVAILABLE 46137344\nRESUMED 11534336 46137344\n'
                    'PROGRESS 23068672 46137344\nPROGRESS 46137344 46137344\nVERIFY\nSTAGED\n',
        ),
      );
      final progress = <double?>[];
      await update.check(_candidate);
      await update.stage(progress.add);
      expect(progress, [0.25, 0.5, 1.0, null]);
    },
  );

  test(
    'reject wrong, repeated, late or out-of-bounds resume receipts',
    () async {
      for (final line in [
        'RESUMED 1 23',
        'RESUMED 0 46137344',
        'RESUMED -1 46137344',
        'RESUMED 46137344 46137344',
        'RESUMED 23 46137344\nRESUMED 60 46137344',
        'PROGRESS 23 46137344\nRESUMED 1 46137344',
      ]) {
        final update = WindowsPortableUpdate(
          startHelper: (args) async => _Launcher(
            args.first == '--check'
                ? 'AVAILABLE 46137344'
                : 'AVAILABLE 46137344\n$line\nVERIFY\nSTAGED\n',
          ),
        );
        await update.check(_candidate);
        await expectLater(update.stage((_) {}), throwsA(isA<UpdateFailure>()));
        await expectLater(update.restart(), throwsA(isA<UpdateFailure>()));
      }
    },
  );

  test(
    'both helpers receive the same pinned release and require a fresh check',
    () async {
      final calls = <List<String>>[];
      final update = WindowsPortableUpdate(
        startHelper: (args) async {
          calls.add(args);
          return _Launcher(
            'AVAILABLE 46137344\n'
            '${args.first == "--stage" ? "PROGRESS 23068672 46137344\nVERIFY\nSTAGED\n" : ""}',
          );
        },
      );
      final progress = <double?>[];
      await expectLater(
        update.stage(progress.add),
        throwsA(isA<UpdateFailure>()),
      );
      expect(calls, isEmpty);
      await update.check(_candidate);
      await update.stage(progress.add);
      expect(progress, [0.5, null]);
      expect(calls, [
        for (final command in ['--check', '--stage'])
          [
            command,
            'preview',
            _candidate.source,
            _candidate.revision,
            '1.0.207',
            _candidate.windowsDigest,
            _candidate.zipDigest,
            '46137344',
            _candidate.manifestDigest,
          ],
      ]);
      await expectLater(
        update.stage(progress.add),
        throwsA(isA<UpdateFailure>()),
      );
      expect(calls, hasLength(2));
    },
  );

  test(
    'unauthenticated, partial or cancelled stages never authorize restart',
    () async {
      for (final response in [
        'AVAILABLE 1\nVERIFY\nSTAGED',
        'AVAILABLE 46137344\nSTAGED',
        'AVAILABLE 46137344\nVERIFY',
        'AVAILABLE 46137344\nVERIFY\nSTAGED\nERROR VERIFY',
      ]) {
        final update = WindowsPortableUpdate(
          startHelper: (args) async => _Launcher(
            args.first == '--check' ? 'AVAILABLE 46137344' : response,
          ),
        );
        await update.check(_candidate);
        await expectLater(update.stage((_) {}), throwsA(isA<UpdateFailure>()));
        await expectLater(update.restart(), throwsA(isA<UpdateFailure>()));
      }
      final cancelled = WindowsPortableUpdate(
        startHelper: (_) async => _Launcher('AVAILABLE 46137344'),
      );
      await cancelled.check(_candidate);
      cancelled.cancel();
      await expectLater(cancelled.stage((_) {}), throwsA(isA<UpdateFailure>()));
      await expectLater(cancelled.restart(), throwsA(isA<UpdateFailure>()));
    },
  );

  Future<void> show(
    WidgetTester t,
    _TestUpdate? update, {
    _TestCheck? check,
  }) async {
    await t.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        home: Scaffold(
          body: WindowsUpdateDialog(
            check: check ?? _TestCheck(),
            portable: update,
          ),
        ),
      ),
    );
    await t.pump();
  }

  Future<String> copyReport(WidgetTester t, {bool refuse = false}) async {
    final messenger = t.binding.defaultBinaryMessenger;
    String? report;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        if (refuse) throw PlatformException(code: 'private/path');
        report = call.arguments['text'] as String;
      }
      return null;
    });
    try {
      await t.ensureVisible(find.text('复制诊断'));
      await t.tap(find.text('复制诊断'));
      await t.pumpAndSettle();
      expect(find.text(refuse ? '复制失败，请重试' : '已复制诊断'), findsOneWidget);
    } finally {
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    }
    return report ?? '';
  }

  testWidgets(
    'space diagnostics include current build and bytes, retry rechecks',
    (t) async {
      final update = _TestUpdate()
        ..checkFailure = await checkFailure('ERROR SPACE 2097152 1048576');
      await show(t, update);
      await t.pumpAndSettle();
      expect(find.textContaining('更新需要 2 MiB，当前可用 1 MiB'), findsOneWidget);
      expect(find.text('更新并重启'), findsNothing);
      final report = await copyReport(t);
      expect(report, contains('1.0.207 (213) · 预览版 · 811a1be'));
      expect(report, contains('1.0.207 · f209901'));
      expect(report, contains('下载前空间检查'));
      expect(report, contains('SPACE'));
      expect(report, contains('2097152 B'));
      expect(report, contains('1048576 B'));
      update.checkFailure = null;
      await t.tap(find.text('重试'));
      await t.pumpAndSettle();
      expect(update.checks, 2);
      expect(update.stages, 0);
      expect(find.text('复制诊断'), findsNothing);
      expect(find.text('已复制诊断'), findsNothing);
      expect(find.text('更新并重启'), findsOneWidget);
    },
  );

  testWidgets('omit raw helper text, invalid versions and clipboard errors', (
    t,
  ) async {
    t.view.physicalSize = const Size(360, 520);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final update = _TestUpdate()
      ..checkFailure = const UpdateFailure('UNKNOWN_PRIVATE_CODE');
    await show(
      t,
      update,
      check: _TestCheck(
        target: 'https://private.invalid/?token=book',
        version: r'C:\private\shelf',
      ),
    );
    await t.pumpAndSettle();
    await copyReport(t, refuse: true);
    expect(find.textContaining('private/path'), findsNothing);
    final report = await copyReport(t);
    expect(report, contains('VERIFY'));
    expect(report.toLowerCase(), isNot(contains('private')));
    expect(find.text('更新并重启'), findsNothing);
    expect(find.text('重试'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'report interrupted recovery and verification without exception details',
    (t) async {
      final update = _TestUpdate()
        ..recovered = true
        ..recovery = UpdateRecovery.interrupted;
      await show(t, update);
      await t.pumpAndSettle();
      expect(await copyReport(t), contains('ROLLBACK_INTERRUPTED'));
      await t.tap(find.text('更新并重启'));
      await t.pump();
      update.progress(null);
      update.done.completeError(
        const FileSystemException('secret', 'private/path'),
      );
      await t.pumpAndSettle();
      final report = await copyReport(t);
      expect(report, contains('校验和解压'));
      expect(report, contains('错误码：IO'));
      expect(report, isNot(contains('private')));
      expect(report, isNot(contains('secret')));
      expect(update.restarts, 0);
    },
  );

  testWidgets(
    'release lookup errors only offer diagnostics on portable builds',
    (t) async {
      final check = _TestCheck(status: UpdateStatus.unavailable);
      await show(t, null, check: check);
      await t.pumpAndSettle();
      expect(find.text('复制诊断'), findsNothing);
      expect(find.text('重试'), findsNothing);
      await show(t, _TestUpdate(), check: check);
      await t.pumpAndSettle();
      expect(await copyReport(t), contains('UNAVAILABLE'));
      expect(find.text('重试'), findsOneWidget);
      expect(find.text('查看发布页'), findsOneWidget);
    },
  );

  testWidgets(
    'only confirmation starts transfer, verified result restarts once',
    (t) async {
      final update = _TestUpdate()..checking = Completer<void>();
      await show(t, update);
      expect(find.text('更新并重启'), findsNothing);
      expect(find.textContaining('正在验证更新清单'), findsOneWidget);
      update.checking!.complete();
      await t.pumpAndSettle();
      expect(find.textContaining('44.0 MB'), findsOneWidget);
      expect(find.textContaining('811a1be'), findsOneWidget);
      expect(find.textContaining('f209901'), findsOneWidget);
      expect(update.stages, 0);
      await t.tap(find.text('更新并重启'));
      await t.pump();
      expect(find.textContaining('50%'), findsOneWidget);
      expect(update.stages, 1);
      expect(find.text('关闭'), findsNothing);
      expect(find.text('查看发布页'), findsNothing);
      update.progress(null);
      await t.pump();
      expect(find.textContaining('正在验证签名'), findsOneWidget);
      expect(update.restarts, 0);
      update.done.complete();
      await t.pump();
      expect(update.restarts, 1);
    },
  );

  testWidgets('cancel leaves the previous version running', (t) async {
    final update = _TestUpdate();
    await show(t, update);
    await t.pumpAndSettle();
    await t.tap(find.text('更新并重启'));
    await t.pump();
    expect(find.textContaining('正在下载'), findsOneWidget);
    await t.tap(find.text('取消更新'));
    await t.pumpAndSettle();
    expect(find.textContaining('已取消更新'), findsOneWidget);
    expect(find.text('复制诊断'), findsNothing);
    expect(update.restarts, 0);
    expect(find.text('重试'), findsOneWidget);
  });

  testWidgets(
    'rollback warning and network retry, no restart on invalid signature',
    (t) async {
      final update = _TestUpdate()
        ..recovered = true
        ..checkFailure = const UpdateFailure('NETWORK');
      await show(t, update);
      await t.pumpAndSettle();
      expect(find.textContaining('已恢复到可用版本'), findsOneWidget);
      expect(find.textContaining('请检查网络'), findsOneWidget);
      update.checkFailure = null;
      await t.tap(find.text('重试'));
      await t.pumpAndSettle();
      expect(update.checks, 2);
      await t.tap(find.text('更新并重启'));
      await t.pump();
      update.done.completeError(const UpdateFailure('VERIFY'));
      await t.pumpAndSettle();
      expect(find.textContaining('已停止更新'), findsOneWidget);
      expect(find.text('更新并重启'), findsNothing);
      expect(find.text('查看发布页'), findsOneWidget);
      expect(update.restarts, 0);
    },
  );

  testWidgets('an unapproved transition can only open the release page', (
    t,
  ) async {
    final update = _TestUpdate()..checkFailure = const UpdateFailure('VERIFY');
    await show(t, update);
    await t.pumpAndSettle();
    expect(find.textContaining('已停止更新'), findsOneWidget);
    expect(find.text('查看发布页'), findsOneWidget);
    expect(find.text('更新并重启'), findsNothing);
    expect(update.stages, 0);
  });

  testWidgets('no signature metadata leaves the manual check available', (
    t,
  ) async {
    final update = _TestUpdate();
    await show(t, update, check: _TestCheck(candidate: null));
    await t.pumpAndSettle();
    expect(find.textContaining('缺少可验证的便携版更新信息'), findsOneWidget);
    expect(await copyReport(t), contains('NO_METADATA'));
    expect(find.text('查看发布页'), findsOneWidget);
    expect(update.checks, 0);
    expect(find.text('更新并重启'), findsNothing);
  });

  testWidgets('behind preview never offers an automatic downgrade', (t) async {
    final update = _TestUpdate();
    await show(t, update, check: _TestCheck(status: UpdateStatus.behind));
    await t.pumpAndSettle();
    expect(find.textContaining('建议保留当前版本'), findsOneWidget);
    expect(update.checks, 0);
    expect(find.text('更新并重启'), findsNothing);
  });
}
