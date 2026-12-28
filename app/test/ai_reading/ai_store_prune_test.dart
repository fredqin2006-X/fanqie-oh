import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_store.dart';

AiTrialRecord _trial(String trialId, String bookId) => AiTrialRecord(
  trialId: trialId,
  bookId: bookId,
  candidateHash: 'candidate',
  configSnapshotHash: 'config',
  feedbackSnapshotHash: 'feedback',
  feedbackCaseRevisions: const {},
  chapterHashes: const [],
  startedAt: DateTime.utc(2026),
  state: 'completed',
);

AiTrialResultRecord _result(
  String trialId,
  String chapterId,
  DateTime createdAt,
) => AiTrialResultRecord(
  trialId: trialId,
  chapterId: chapterId,
  canonicalHash: 'hash',
  runId: 'run',
  rawValidatedEdits: null,
  validationStatus: 'valid',
  perFeedback: const [],
  createdAt: createdAt,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = AiStore.instance;
  late Directory directory;

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('ai-store-prune-');
    Hive.init(directory.path);
    await store.init();
    expect(store.isAvailable, isTrue, reason: store.status);
  });

  setUp(() async {
    for (final boxName in [
      AiStore.trialsBoxName,
      AiStore.trialResultsBoxName,
    ]) {
      await Hive.box<dynamic>(boxName).clear();
    }
  });

  tearDownAll(() async {
    await Hive.close().timeout(const Duration(seconds: 5));
    await directory.delete(recursive: true);
  });

  test('prune keeps the latest five trial results per book', () async {
    final base = DateTime.utc(2026);
    await store.putTrial(_trial('trial-a1', 'book-a'));
    await store.putTrial(_trial('trial-a2', 'book-a'));
    await store.putTrial(_trial('trial-b1', 'book-b'));

    // book-a：两个试验共 7 条结果，最早两条应被清理。
    for (var i = 0; i < 4; i++) {
      await store.putTrialResult(
        _result('trial-a1', 'a-$i', base.add(Duration(days: i))),
      );
    }
    for (var i = 4; i < 7; i++) {
      await store.putTrialResult(
        _result('trial-a2', 'a-$i', base.add(Duration(days: i))),
      );
    }
    // book-b：恰好 5 条，全部保留。
    for (var i = 0; i < 5; i++) {
      await store.putTrialResult(
        _result('trial-b1', 'b-$i', base.add(Duration(days: i))),
      );
    }
    // 找不到对应试验的结果归入 '' 分组，单独计数且不应被误删。
    await store.putTrialResult(
      _result('trial-missing', 'orphan-0', base.add(const Duration(days: 10))),
    );

    await store.prune(now: DateTime.utc(2026, 6));

    final remaining = {
      for (final result in await store.trialResults())
        '${result.trialId}/${result.chapterId}',
    };
    expect(remaining, {
      'trial-a1/a-2',
      'trial-a1/a-3',
      'trial-a2/a-4',
      'trial-a2/a-5',
      'trial-a2/a-6',
      'trial-b1/b-0',
      'trial-b1/b-1',
      'trial-b1/b-2',
      'trial-b1/b-3',
      'trial-b1/b-4',
      'trial-missing/orphan-0',
    });
    expect(await store.trialResult('trial-a1', 'a-1'), isNull);
    expect(await store.trialResult('trial-a1', 'a-2'), isNotNull);
  });
}
