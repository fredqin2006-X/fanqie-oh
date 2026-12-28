import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/ai_reading/ai_book_proofread.dart';
import 'package:fqapp/services/ai_reading/ai_chapter_snapshot.dart';
import 'package:fqapp/services/ai_reading/ai_coordinator.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_prompt.dart';
import 'package:fqapp/services/ai_reading/ai_reader_comments.dart';
import 'package:fqapp/services/ai_reading/ai_request_foreground.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';

Chapter _chapter(String id, {String? title}) => Chapter(
  itemId: id,
  title: title ?? '第 $id 章',
  volumeName: '正文',
  version: 'v-$id',
);

AiTaskResult _result({
  bool ok = true,
  String? error,
  List<String> errorCodes = const [],
  bool needsBudgetConfirmation = false,
  String? budgetMessage,
  bool fromCache = false,
  AiValidationResult? validation,
}) {
  final content = ChapterContent.fromPlainText('正文');
  return AiTaskResult(
    ok: ok,
    runId: 'run',
    snapshot: AiChapterSnapshotBuilder.fromContent(content, '标题'),
    error: error,
    errorCodes: errorCodes,
    needsBudgetConfirmation: needsBudgetConfirmation,
    budgetMessage: budgetMessage,
    fromCache: fromCache,
    validation: validation,
  );
}

class _Call {
  _Call({
    required this.bookId,
    required this.chapterId,
    required this.chapterTitle,
    required this.content,
    required this.chapterVersion,
    required this.confirmedOverBudget,
    required this.commentsLoader,
    this.cancelTrigger,
  });

  final String bookId;
  final String chapterId;
  final String chapterTitle;
  final ChapterContent content;
  final String? chapterVersion;
  final bool confirmedOverBudget;
  final Future<List<AiReaderComment>> Function() commentsLoader;
  final Future<void>? cancelTrigger;

  Future<List<AiReaderComment>> loadComments() => commentsLoader();
}

class _FakeRequester {
  _FakeRequester(this.handler);

  final Future<AiTaskResult?> Function(_Call call) handler;
  final calls = <_Call>[];

  Future<AiTaskResult?> call({
    required String bookId,
    required String chapterId,
    required String chapterTitle,
    required ChapterContent content,
    required String? chapterVersion,
    required bool confirmedOverBudget,
    required Future<List<AiReaderComment>> Function() commentsLoader,
    Future<void>? cancelTrigger,
  }) {
    final entry = _Call(
      bookId: bookId,
      chapterId: chapterId,
      chapterTitle: chapterTitle,
      content: content,
      chapterVersion: chapterVersion,
      confirmedOverBudget: confirmedOverBudget,
      commentsLoader: commentsLoader,
      cancelTrigger: cancelTrigger,
    );
    calls.add(entry);
    return handler(entry);
  }
}

Future<void> _waitFor(bool Function() predicate) async {
  for (var i = 0; i < 200; i++) {
    if (predicate()) return;
    await Future<void>.delayed(Duration.zero);
  }
  fail('condition was not met');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
  });

  AiBookProofread build(
    _FakeRequester requester, {
    List<Chapter>? chapters,
    Future<String> Function(Chapter chapter)? loader,
    AiProofreadCommentLoader? commentLoader,
    void Function(String chapterId)? canceller,
    String? Function()? gateBlocked,
  }) {
    return AiBookProofread(
      bookId: 'book-1',
      chapters: chapters ?? [_chapter('c1'), _chapter('c2'), _chapter('c3')],
      loader: loader ?? (chapter) async => '正文 ${chapter.itemId}',
      requester: requester.call,
      // 默认不碰网络；要验证留言加载的用例自己注入 commentLoader。
      commentLoader:
          commentLoader ??
          ({required bookId, required chapter, required content}) async =>
              const [],
      canceller: canceller,
      gateBlocked: gateBlocked ?? () => null,
    );
  }

  test('顺序校对并把缓存命中标记透传到结果', () async {
    final requester = _FakeRequester((call) async {
      return _result(fromCache: call.chapterId == 'c2');
    });
    final runner = build(requester);

    await runner.start();

    expect(runner.phase, AiProofreadPhase.finished);
    expect(runner.halted, isFalse);
    expect(runner.done, 3);
    expect(runner.total, 3);
    expect(runner.fraction, 1);
    expect(runner.entries.map((e) => e.chapterId), ['c1', 'c2', 'c3']);
    expect(
      runner.entries.every((e) => e.outcome == AiProofreadOutcome.passed),
      isTrue,
    );
    expect(runner.entries[1].fromCache, isTrue);
    expect(runner.entries[0].fromCache, isFalse);
    expect(runner.passed, 3);
    expect(runner.canContinue, isFalse);
    expect(requester.calls.map((c) => c.chapterId), ['c1', 'c2', 'c3']);
    expect(requester.calls.every((c) => !c.confirmedOverBudget), isTrue);
    expect(requester.calls.first.bookId, 'book-1');
    expect(requester.calls.first.chapterVersion, 'v-c1');
    runner.dispose();
  });

  test('全本逐章校对加载并传入读者留言', () async {
    const comment = AiReaderComment(
      paragraphIndex: 0,
      comment: '这里是不是写错了？',
      quoted: '屋里静得可怕',
      start: 4,
      end: 10,
    );
    final requester = _FakeRequester((call) async {
      final comments = await call.loadComments();
      expect(comments, hasLength(1));
      expect(comments.single.comment, '这里是不是写错了？');
      final prompt = aiBuildReaderCommentPrompt(comments);
      expect(prompt, contains('屋里静得可怕'));
      expect(prompt, contains('这里是不是写错了？'));
      return _result();
    });
    var loads = 0;
    final runner = build(
      requester,
      chapters: [_chapter('c1')],
      loader: (chapter) async => '他推开门，屋里静得可怕。',
      commentLoader:
          ({required bookId, required chapter, required content}) async {
            loads++;
            expect(bookId, 'book-1');
            expect(chapter.itemId, 'c1');
            expect(content.blocks, isNotEmpty);
            return const [comment];
          },
    );

    await runner.start();

    expect(loads, 1);
    final comments = await requester.calls.single.loadComments();
    expect(comments, hasLength(1));
    expect(comments.single.comment, '这里是不是写错了？');
    final prompt = aiBuildReaderCommentPrompt(comments);
    expect(prompt, contains('屋里静得可怕'));
    expect(prompt, contains('这里是不是写错了？'));
    // 评论结果跨轮复用，再次读取不会重复触发段评加载。
    expect(loads, 1);
    runner.dispose();
  });

  test('正式缓存命中时不加载读者留言', () async {
    final requester = _FakeRequester((call) async => _result(fromCache: true));
    var loads = 0;
    final runner = build(
      requester,
      chapters: [_chapter('c1')],
      commentLoader:
          ({required bookId, required chapter, required content}) async {
            loads++;
            return const [];
          },
    );

    await runner.start();

    expect(runner.entries.single.fromCache, isTrue);
    expect(loads, 0);
    expect(requester.calls, hasLength(1));
    runner.dispose();
  });

  test('预算确认后继续当前章复用已加载的读者留言', () async {
    var loads = 0;
    final requester = _FakeRequester((call) async {
      if (!call.confirmedOverBudget) {
        return _result(
          ok: false,
          needsBudgetConfirmation: true,
          budgetMessage: '本书今日请求次数已达上限，本次请求将超出预算',
        );
      }
      final comments = await call.loadComments();
      expect(comments.single.comment, '这里是不是写错了？');
      return _result();
    });
    final runner = build(
      requester,
      chapters: [_chapter('c1')],
      commentLoader:
          ({required bookId, required chapter, required content}) async {
            loads++;
            return const [
              AiReaderComment(paragraphIndex: 0, comment: '这里是不是写错了？'),
            ];
          },
    );

    final run = runner.start();
    await _waitFor(() => runner.phase == AiProofreadPhase.pausedBudget);
    expect(requester.calls, hasLength(1));
    expect(requester.calls.single.confirmedOverBudget, isFalse);
    expect(loads, 0);

    runner.continueCurrentChapter();
    await run;
    expect(runner.phase, AiProofreadPhase.finished);
    expect(runner.passed, 1);
    expect(requester.calls, hasLength(2));
    expect(requester.calls[1].confirmedOverBudget, isTrue);
    expect(loads, 1);
    runner.dispose();
  });

  test('读者留言加载失败按没有留言继续校对', () async {
    final requester = _FakeRequester((call) async {
      final comments = await call.loadComments();
      expect(comments, isEmpty);
      return _result();
    });
    final runner = build(
      requester,
      chapters: [_chapter('c1')],
      commentLoader: ({required bookId, required chapter, required content}) =>
          Future<List<AiReaderComment>>.error(StateError('段评接口超时')),
    );

    await runner.start();

    expect(runner.phase, AiProofreadPhase.finished);
    expect(runner.entries.single.outcome, AiProofreadOutcome.passed);
    expect(await requester.calls.single.loadComments(), isEmpty);
    runner.dispose();
  });

  test('插件书的默认评论加载器跳过番茄段评请求', () async {
    var loaded = false;
    final requester = _FakeRequester((call) async {
      final comments = await call.loadComments();
      loaded = true;
      expect(comments, isEmpty);
      return _result();
    });
    const pluginBookId = 'com.example.plugin:book:book-1';
    final runner = AiBookProofread(
      bookId: pluginBookId,
      chapters: [
        Chapter(itemId: '1', title: '第一章', volumeName: '正文', version: ''),
      ],
      loader: (chapter) async => '正文',
      requester: requester.call,
      gateBlocked: () => null,
    );

    await runner.start();

    expect(loaded, isTrue);
    expect(runner.phase, AiProofreadPhase.finished);
    expect(runner.entries.single.outcome, AiProofreadOutcome.passed);
    expect(requester.calls.single.bookId, pluginBookId);
    runner.dispose();
  });

  test('评论加载中停止不会触发该章模型请求', () async {
    final loadingStarted = Completer<void>();
    final comments = Completer<List<AiReaderComment>>();
    var modelCalled = 0;
    final requester = _FakeRequester((call) async {
      await call.loadComments();
      modelCalled++;
      return _result();
    });
    final runner = build(
      requester,
      chapters: [_chapter('c1')],
      commentLoader: ({required bookId, required chapter, required content}) {
        if (!loadingStarted.isCompleted) loadingStarted.complete();
        return comments.future;
      },
    );

    final run = runner.start();
    await loadingStarted.future;
    await _waitFor(() => runner.loadingComments);
    expect(runner.phase, AiProofreadPhase.running);
    expect(runner.loadingComments, isTrue);
    expect(modelCalled, 0);

    runner.stop();
    await run;
    expect(runner.phase, AiProofreadPhase.finished);
    expect(runner.halted, isTrue);
    expect(runner.loadingComments, isFalse);
    expect(runner.entries, isEmpty);

    comments.complete(const <AiReaderComment>[]);
    await Future<void>.delayed(Duration.zero);
    expect(modelCalled, 0);
    runner.dispose();
  });

  test('空正文跳过，正文读取失败记为失败而不是跳过', () async {
    final requester = _FakeRequester((call) async => _result());
    final runner = build(
      requester,
      loader: (chapter) async {
        if (chapter.itemId == 'c1') return '   ';
        if (chapter.itemId == 'c2') throw StateError('网络超时');
        return '正常正文';
      },
    );

    await runner.start();

    expect(runner.entries[0].outcome, AiProofreadOutcome.skipped);
    expect(runner.entries[0].message, contains('正文为空'));
    expect(runner.entries[1].outcome, AiProofreadOutcome.failed);
    expect(runner.entries[1].message, contains('正文读取失败'));
    expect(runner.entries[2].outcome, AiProofreadOutcome.passed);
    expect(requester.calls.map((c) => c.chapterId), ['c3']);
    runner.dispose();
  });

  test('正文加载中停止立即结束，未完成章节留给继续校对', () async {
    final c2Started = Completer<void>();
    final c2Text = Completer<String>();
    final requester = _FakeRequester((call) async => _result());
    final runner = build(
      requester,
      loader: (chapter) {
        if (chapter.itemId == 'c2' && !c2Started.isCompleted) {
          c2Started.complete();
          return c2Text.future;
        }
        return Future<String>.value('正文 ${chapter.itemId}');
      },
    );

    final run = runner.start();
    await c2Started.future;
    expect(runner.phase, AiProofreadPhase.running);
    expect(runner.done, 1);
    expect(runner.entries.single.chapterId, 'c1');

    runner.stop();
    await run;
    expect(runner.phase, AiProofreadPhase.finished);
    expect(runner.halted, isTrue);
    expect(runner.entries.single.chapterId, 'c1');
    expect(runner.remainingCount, 2);
    expect(runner.nextChapterId, 'c2');
    expect(runner.canContinue, isTrue);

    // 放行迟到的正文结果，不应影响已停止的批次。
    c2Text.complete('迟到的正文');
    await Future<void>.delayed(Duration.zero);

    await runner.continueRun();
    expect(runner.phase, AiProofreadPhase.finished);
    expect(runner.halted, isFalse);
    expect(runner.entries.map((e) => e.chapterId), ['c1', 'c2', 'c3']);
    expect(
      runner.entries.every((e) => e.outcome == AiProofreadOutcome.passed),
      isTrue,
    );
    expect(requester.calls.map((c) => c.chapterId), ['c1', 'c2', 'c3']);
    runner.dispose();
  });

  test('请求在途时停止会调用取消并标记为已停止', () async {
    final started = Completer<void>();
    final pending = Completer<AiTaskResult?>();
    final cancelled = <String>[];
    final requester = _FakeRequester((call) {
      if (call.chapterId == 'c1') {
        if (!started.isCompleted) started.complete();
        return pending.future;
      }
      return Future.value(_result());
    });
    final runner = build(requester, canceller: cancelled.add);

    final run = runner.start();
    await started.future;
    runner.stop();
    expect(runner.phase, AiProofreadPhase.stopping);
    expect(runner.stopping, isTrue);
    expect(cancelled, ['c1']);

    await run;
    expect(runner.phase, AiProofreadPhase.finished);
    expect(runner.halted, isTrue);
    expect(runner.entries, isEmpty);
    expect(runner.remainingCount, 3);
    // 迟到的模型结果被丢弃。
    pending.complete(_result());
    await Future<void>.delayed(Duration.zero);
    expect(runner.entries, isEmpty);
    runner.dispose();
  });

  test('系统通知停止（REQUEST_ABORTED）结束整批而不是继续下一章', () async {
    final requester = _FakeRequester((call) async {
      return _result(
        ok: false,
        error: '已停止本次校对',
        errorCodes: const ['REQUEST_ABORTED'],
      );
    });
    final runner = build(requester);

    await runner.start();

    expect(runner.phase, AiProofreadPhase.finished);
    expect(runner.halted, isTrue);
    expect(runner.entries, isEmpty);
    expect(runner.done, 0);
    expect(requester.calls, hasLength(1));
    expect(runner.remainingCount, 3);
    expect(runner.canContinue, isTrue);
    runner.dispose();
  });

  test('系统通知停止会立刻结束整批，即使请求仍挂在连接阶段', () async {
    final started = Completer<void>();
    final pending = Completer<AiTaskResult?>();
    final requester = _FakeRequester((call) {
      if (call.chapterId == 'c1' && !started.isCompleted) {
        started.complete();
        return pending.future;
      }
      return Future.value(_result());
    });
    final cancelled = <String>[];
    final runner = build(requester, canceller: cancelled.add);

    final run = runner.start();
    await started.future;
    AiRequestForeground.debugServiceStopped();
    await run;

    expect(runner.phase, AiProofreadPhase.finished);
    expect(runner.halted, isTrue);
    expect(runner.entries, isEmpty);
    expect(cancelled, ['c1']);
    expect(requester.calls, hasLength(1));
    expect(runner.remainingCount, 3);

    pending.complete(_result());
    await Future<void>.delayed(Duration.zero);
    expect(runner.entries, isEmpty);
    runner.dispose();
  });

  test('预算确认暂停后可停止，不会自动确认整批', () async {
    final requester = _FakeRequester((call) async {
      return _result(
        ok: false,
        needsBudgetConfirmation: true,
        budgetMessage: '今日 Token 已达上限，本次请求将超出预算',
      );
    });
    final runner = build(requester);

    final run = runner.start();
    await _waitFor(() => runner.phase == AiProofreadPhase.pausedBudget);
    expect(runner.pausedBudget, isTrue);
    expect(runner.pauseMessage, contains('今日 Token 已达上限'));
    expect(runner.pausedChapterId, 'c1');
    expect(runner.entries, isEmpty);
    expect(requester.calls.single.confirmedOverBudget, isFalse);

    runner.stop();
    await run;
    expect(runner.phase, AiProofreadPhase.finished);
    expect(runner.halted, isTrue);
    expect(runner.entries, isEmpty);
    expect(requester.calls, hasLength(1));
    runner.dispose();
  });

  test('预算暂停：继续本章只确认当前章，继续整批才忽略后续预算', () async {
    final requester = _FakeRequester((call) async {
      if (!call.confirmedOverBudget) {
        return _result(
          ok: false,
          needsBudgetConfirmation: true,
          budgetMessage: '本书今日请求次数已达上限，本次请求将超出预算',
        );
      }
      return _result();
    });
    final runner = build(requester);

    final run = runner.start();
    await _waitFor(() => runner.phase == AiProofreadPhase.pausedBudget);
    expect(requester.calls, hasLength(1));
    expect(requester.calls.last.chapterId, 'c1');
    expect(requester.calls.last.confirmedOverBudget, isFalse);

    runner.continueCurrentChapter();
    await _waitFor(
      () =>
          runner.phase == AiProofreadPhase.pausedBudget &&
          requester.calls.length >= 3,
    );
    // 第一次重试 c1 带确认，下一章 c2 仍先不带确认请求一次并再次暂停。
    expect(requester.calls[1].chapterId, 'c1');
    expect(requester.calls[1].confirmedOverBudget, isTrue);
    expect(requester.calls[2].chapterId, 'c2');
    expect(requester.calls[2].confirmedOverBudget, isFalse);
    expect(runner.budgetOverridden, isFalse);

    runner.continueWholeBatch();
    await run;
    expect(runner.phase, AiProofreadPhase.finished);
    expect(runner.budgetOverridden, isTrue);
    expect(requester.calls[3].chapterId, 'c2');
    expect(requester.calls[3].confirmedOverBudget, isTrue);
    expect(requester.calls[4].chapterId, 'c3');
    expect(requester.calls[4].confirmedOverBudget, isTrue);
    expect(runner.passed, 3);
    expect(runner.halted, isFalse);
    runner.dispose();
  });

  test('运行中闸门关闭立即暂停，恢复设置后从当前章继续', () async {
    String? gate;
    final requester = _FakeRequester((call) async {
      if (call.chapterId == 'c1') gate = '本书未开启 AI 阅读';
      return _result();
    });
    final runner = build(requester, gateBlocked: () => gate);

    await runner.start();
    expect(runner.phase, AiProofreadPhase.pausedBlocked);
    expect(runner.pausedBlocked, isTrue);
    expect(runner.pauseMessage, '本书未开启 AI 阅读');
    expect(runner.entries.map((e) => e.chapterId), ['c1']);
    expect(runner.done, 1);
    expect(runner.remainingCount, 2);
    expect(requester.calls, hasLength(1));

    expect(await runner.resumeAfterBlocked(), isFalse);
    expect(runner.phase, AiProofreadPhase.pausedBlocked);

    gate = null;
    final resumed = runner.resumeAfterBlocked();
    expect(await resumed, isTrue);
    await _waitFor(() => runner.phase == AiProofreadPhase.finished);
    expect(runner.passed, 3);
    expect(requester.calls.map((c) => c.chapterId), ['c1', 'c2', 'c3']);
    runner.dispose();
  });

  test('重试失败只重跑失败章节，其它结果保留', () async {
    var failC2 = true;
    final requester = _FakeRequester((call) async {
      if (call.chapterId == 'c2' && failC2) {
        return _result(ok: false, error: '请求超时');
      }
      return _result();
    });
    final runner = build(
      requester,
      loader: (chapter) async =>
          chapter.itemId == 'c3' ? '' : '正文 ${chapter.itemId}',
    );

    await runner.start();
    expect(runner.entries.map((e) => e.outcome), [
      AiProofreadOutcome.passed,
      AiProofreadOutcome.failed,
      AiProofreadOutcome.skipped,
    ]);
    expect(runner.entries[1].message, '请求超时');
    expect(runner.failed, 1);
    expect(runner.canContinue, isFalse);

    failC2 = false;
    await runner.retryFailed();
    expect(runner.phase, AiProofreadPhase.finished);
    expect(runner.failed, 0);
    expect(runner.passed, 2);
    expect(runner.skipped, 1);
    expect(runner.entries.map((e) => e.chapterId), ['c1', 'c2', 'c3']);
    expect(runner.entries[1].outcome, AiProofreadOutcome.passed);
    expect(requester.calls.map((c) => c.chapterId), ['c1', 'c2', 'c2']);
    runner.dispose();
  });

  test('单章重试只请求该章并更新对应结果', () async {
    var fails = true;
    final requester = _FakeRequester((call) async {
      if (call.chapterId == 'c2' && fails) {
        return _result(ok: false, error: '网络错误');
      }
      return _result();
    });
    final runner = build(requester);
    await runner.start();
    expect(runner.entries[1].outcome, AiProofreadOutcome.failed);

    fails = false;
    await runner.retryOne('c2');
    expect(runner.entries[1].outcome, AiProofreadOutcome.passed);
    expect(requester.calls.last.chapterId, 'c2');
    expect(requester.calls, hasLength(4));

    await runner.retryOne('missing');
    expect(requester.calls, hasLength(4));
    runner.dispose();
  });

  test('恢复已有缓存结果后继续只校对缺结果的章节', () async {
    final requester = _FakeRequester((call) async => _result());
    final runner = build(requester);

    runner.restoreCached({'c1', 'c3'});
    expect(runner.entries.map((e) => e.chapterId), ['c1', 'c3']);
    expect(runner.entries.every((e) => e.fromCache), isTrue);
    expect(runner.passed, 2);
    expect(runner.canContinue, isTrue);
    expect(runner.remainingCount, 1);
    expect(runner.nextChapterId, 'c2');

    await runner.continueRun();
    expect(requester.calls.map((c) => c.chapterId), ['c2']);
    expect(runner.entries.map((e) => e.chapterId), ['c1', 'c2', 'c3']);
    expect(runner.passed, 3);
    expect(runner.canContinue, isFalse);
    runner.dispose();
  });

  test('恢复上次失败章节为可重试结果且不发起请求', () {
    final requester = _FakeRequester((call) async => _result());
    final runner = build(requester);

    runner.restoreFailed({'c2': 'HTTP_401'});
    expect(runner.entries.single.chapterId, 'c2');
    expect(runner.entries.single.outcome, AiProofreadOutcome.failed);
    expect(runner.entries.single.message, '上次校对失败：登录或 API Key 无效');
    expect(runner.entries.single.errorCode, 'HTTP_401');
    expect(runner.failed, 1);
    expect(runner.canContinue, isTrue);
    expect(runner.remainingCount, 2);
    expect(requester.calls, isEmpty);
    runner.dispose();
  });

  test('恢复失败章节后继续校对跳过它，不产生重复结果', () async {
    final requester = _FakeRequester((call) async => _result());
    final runner = build(requester);

    runner.restoreFailed({'c1': 'TIMEOUT'});
    expect(runner.entries.single.message, '上次校对失败：请求超时');
    expect(runner.remainingCount, 2);

    await runner.continueRun();
    expect(requester.calls.map((c) => c.chapterId), ['c2', 'c3']);
    expect(runner.entries.map((e) => e.chapterId), ['c1', 'c2', 'c3']);
    expect(runner.entries.where((e) => e.chapterId == 'c1'), hasLength(1));
    expect(runner.failed, 1);
    expect(runner.passed, 2);
    expect(runner.processedCount, 3);
    runner.dispose();
  });

  test('同一章节重试后只保留最新一条结果', () async {
    var failC2 = true;
    final requester = _FakeRequester((call) async {
      if (call.chapterId == 'c2' && failC2) {
        return _result(ok: false, error: '请求超时', errorCodes: const ['TIMEOUT']);
      }
      return _result();
    });
    final runner = build(requester);
    await runner.start();
    expect(runner.entries.where((e) => e.chapterId == 'c2'), hasLength(1));
    expect(runner.entries[1].message, '请求超时');
    expect(runner.entries[1].errorCode, 'TIMEOUT');

    failC2 = false;
    await runner.retryOne('c2');
    expect(runner.entries.where((e) => e.chapterId == 'c2'), hasLength(1));
    expect(runner.entries.map((e) => e.chapterId), ['c1', 'c2', 'c3']);
    expect(runner.passed, 3);
    expect(runner.failed, 0);
    expect(runner.processedCount, 3);
    runner.dispose();
  });

  test('从起始章节开始时总章数与进度只覆盖该批范围', () async {
    final requester = _FakeRequester((call) async => _result());
    final runner = build(requester);

    await runner.start(startIndex: 1);
    expect(runner.total, 2);
    expect(runner.done, 2);
    expect(runner.entries.map((e) => e.chapterId), ['c2', 'c3']);
    expect(requester.calls.map((c) => c.chapterId), ['c2', 'c3']);
    expect(runner.canContinue, isFalse);
    runner.dispose();
  });

  test('共享实例刷新目录与加载器，resetShared 清理引用', () {
    AiBookProofread.resetShared();
    final a = AiBookProofread.shared(
      bookId: 'shared-book',
      chapters: [_chapter('c1')],
      loader: (_) async => 'a',
    );
    final b = AiBookProofread.shared(
      bookId: 'shared-book',
      chapters: [_chapter('c1'), _chapter('c2')],
      loader: (_) async => 'b',
    );
    expect(identical(a, b), isTrue);
    expect(b.chapters, hasLength(2));
    AiBookProofread.resetShared();
    final c = AiBookProofread.shared(
      bookId: 'shared-book',
      chapters: [_chapter('c1')],
      loader: (_) async => 'c',
    );
    expect(identical(a, c), isFalse);
    a.dispose();
    c.dispose();
  });

  test('共享实例超过上限时释放最久未用的空闲校对器', () {
    AiBookProofread.resetShared();
    final first = <AiBookProofread>[];
    for (var i = 0; i < AiBookProofread.maxRetainedBooks; i++) {
      first.add(
        AiBookProofread.shared(
          bookId: 'book-$i',
          chapters: [_chapter('c1')],
          loader: (_) async => '正文',
        ),
      );
    }
    // 刷新 book-0 的访问时间，最久未用应变成 book-1。
    expect(
      identical(
        AiBookProofread.shared(
          bookId: 'book-0',
          chapters: [_chapter('c1')],
          loader: (_) async => '正文',
        ),
        first[0],
      ),
      isTrue,
    );
    final extra = AiBookProofread.shared(
      bookId: 'book-extra',
      chapters: [_chapter('c1')],
      loader: (_) async => '正文',
    );
    expect(identical(extra, first[0]), isFalse);
    expect(
      identical(
        AiBookProofread.shared(
          bookId: 'book-1',
          chapters: [_chapter('c1')],
          loader: (_) async => '正文',
        ),
        first[1],
      ),
      isFalse,
    );
    AiBookProofread.resetShared();
  });
}
