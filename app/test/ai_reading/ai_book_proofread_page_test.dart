import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/ai_reading/settings/ai_book_proofread_page.dart';
import 'package:fqapp/pages/ai_reading/settings/ai_task_routes.dart';
import 'package:fqapp/pages/ai_reading/settings/ai_usage_page.dart';
import 'package:fqapp/services/ai_reading/ai_book_proofread.dart';
import 'package:fqapp/services/ai_reading/ai_chapter_snapshot.dart';
import 'package:fqapp/services/ai_reading/ai_coordinator.dart';
import 'package:fqapp/services/ai_reading/ai_reader_comments.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';

Chapter _chapter(String id) =>
    Chapter(itemId: id, title: '标题 $id', volumeName: '正文', version: 'v-$id');

AiTaskResult _result({
  bool ok = true,
  String? error,
  List<String> errorCodes = const [],
  bool needsBudgetConfirmation = false,
  String? budgetMessage,
  bool fromCache = false,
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
  );
}

class _Call {
  _Call({
    required this.chapterId,
    required this.confirmedOverBudget,
    required this.commentsLoader,
  });

  final String chapterId;
  final bool confirmedOverBudget;
  final Future<List<AiReaderComment>> Function() commentsLoader;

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
      chapterId: chapterId,
      confirmedOverBudget: confirmedOverBudget,
      commentsLoader: commentsLoader,
    );
    calls.add(entry);
    return handler(entry);
  }
}

class _Harness {
  _Harness(this.runner, this.requester);

  final AiBookProofread runner;
  final _FakeRequester requester;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final notifications = <Map>[];
  setUp(() {
    notifications.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('fqapp/ai_request'), (
          call,
        ) async {
          switch (call.method) {
            case 'acquire':
              return 'batch';
            case 'supportsLiveUpdates':
            case 'requestNotifications':
              return true;
            case 'updateNotification':
              notifications.add(call.arguments as Map);
          }
          return null;
        });
  });

  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<_Harness> pumpPage(
    WidgetTester tester, {
    required _FakeRequester requester,
    List<Chapter>? chapters,
    Future<String> Function(Chapter chapter)? loader,
    Set<String> cached = const <String>{},
    Map<String, String?> failed = const <String, String?>{},
    bool aiReady = true,
    String? Function()? gateBlocked,
    Future<List<List<Chapter>>> Function(String bookId)? loadChapters,
    Widget Function()? budgetSettingsBuilder,
    Widget Function(BuildContext context, String chapterId, int index)?
    readerBuilder,
  }) async {
    final list = chapters ?? [_chapter('c1'), _chapter('c2'), _chapter('c3')];
    final runner = AiBookProofread(
      bookId: 'book-1',
      chapters: list,
      loader: loader ?? (chapter) async => '正文 ${chapter.itemId}',
      requester: requester.call,
      commentLoader:
          ({required bookId, required chapter, required content}) async =>
              const [],
      gateBlocked: gateBlocked ?? () => null,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: AiBookProofreadPage(
          bookId: 'book-1',
          title: '测试书',
          chapters: list,
          runner: runner,
          aiReadyOverride: aiReady,
          priorLoader: (_) async => AiProofreadPriorHistory(
            cachedChapterIds: cached,
            failedErrors: failed,
          ),
          loadChapters: loadChapters,
          budgetSettingsBuilder: budgetSettingsBuilder,
          readerBuilder: readerBuilder,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return _Harness(runner, requester);
  }

  Future<void> startViaUi(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('ai_proofread_start')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('ai_proofread_confirm_start')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('ai_proofread_confirm_start')));
    await tester.pumpAndSettle();
  }

  testWidgets('范围确认说清缓存/待请求章数，启动时不预先确认预算', (tester) async {
    final requester = _FakeRequester((call) async {
      return _result(fromCache: call.chapterId == 'c1');
    });
    final harness = await pumpPage(
      tester,
      requester: requester,
      cached: {'c1'},
    );

    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('ai_proofread_summary')))
          .data,
      contains('已处理 1 章 · 通过 1'),
    );
    await tester.tap(find.byKey(const ValueKey('ai_proofread_restart')));
    await tester.pumpAndSettle();
    expect(find.text('第 1 章 – 第 3 章（共 3 章）'), findsOneWidget);
    expect(find.text('1 章命中缓存，不重复请求模型'), findsOneWidget);
    expect(find.text('2 章将逐章请求当前模型'), findsOneWidget);
    expect(find.textContaining('超出时会暂停并询问'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('ai_proofread_confirm_start')));
    await tester.pumpAndSettle();

    expect(harness.requester.calls, hasLength(3));
    expect(notifications.map((value) => value['completed']), [0, 1, 2, 3, 3]);
    expect(notifications.every((value) => value['total'] == 3), isTrue);
    expect(notifications.last['finished'], isTrue);
    expect(notifications.last['text'], '处理完成');
    expect(
      harness.requester.calls.every((c) => !c.confirmedOverBudget),
      isTrue,
    );
    expect(harness.runner.phase, AiProofreadPhase.finished);
    expect(harness.runner.passed, 3);
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('ai_proofread_summary')))
          .data,
      contains('已处理 3 章 · 通过 3'),
    );
    expect(find.byKey(const ValueKey('ai_proofread_entry_c1')), findsOneWidget);
    expect(find.text('已校过'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai_proofread_done')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai_proofread_restart')), findsOneWidget);
  });

  testWidgets('从通知返回使用原书名和源目录，普通入口和弹窗均不重复开页', (tester) async {
    final routes = AiTaskRoutes();
    final chapters = [_chapter('one'), _chapter('two')];
    AiBookProofread.shared(
      bookId: 'book-1',
      bookTitle: '原始书名',
      chapters: chapters,
      loader: (_) async => '',
    );
    addTearDown(AiBookProofread.resetShared);
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [routes],
        home: const Scaffold(body: Text('书籍设置')),
      ),
    );
    final nav = routes.navigator!;
    unawaited(
      nav.push<void>(
        MaterialPageRoute<void>(
          settings: RouteSettings(
            name: AiBookProofreadPage.routeName('book-1'),
          ),
          builder: (_) => const Scaffold(body: Text('原校对页')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    unawaited(
      showDialog<void>(
        context: tester.element(find.text('原校对页')),
        builder: (_) => const AlertDialog(title: Text('确认预算')),
      ),
    );
    await tester.pumpAndSettle();
    routes.open('book-1', true);
    await tester.pumpAndSettle();
    expect(find.text('确认预算'), findsOneWidget);
    nav.pop();
    await tester.pumpAndSettle();
    routes.open('book-1', true);
    await tester.pumpAndSettle();
    expect(find.text('原校对页'), findsOneWidget);
    nav.pop();
    await tester.pumpAndSettle();
    routes.open('book-1', true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final page = tester.widget<AiBookProofreadPage>(
      find.byType(AiBookProofreadPage),
    );
    expect(page.title, '原始书名');
    expect(page.chapters, chapters);
    expect(page.runner, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('通知用量页区分全局请求和指定书籍', (tester) async {
    final routes = AiTaskRoutes();
    await tester.pumpWidget(
      MaterialApp(navigatorObservers: [routes], home: const Scaffold()),
    );
    Future<AiUsagePage> openUsage(String? id) async {
      routes.open(id, false);
      await tester.pump();
      // Both pages can be mounted during the transition. Check the one
      // actually selected by the Navigator, independently of animation speed.
      return tester.widget<AiUsagePage>(
        find.byElementPredicate(
          (element) =>
              element.widget is AiUsagePage &&
              ModalRoute.of(element)?.isCurrent == true,
          skipOffstage: false,
        ),
      );
    }

    final global = await openUsage(null);
    expect(global.bookId, '__global__');
    expect(global.includeBook, isFalse);
    final book = await openUsage('book-1');
    expect(book.bookId, 'book-1');
    expect(book.includeBook, isTrue);
  });

  testWidgets('校对页被覆盖时等待返回再弹预算确认', (tester) async {
    final requester = _FakeRequester(
      (_) async => _result(
        ok: false,
        needsBudgetConfirmation: true,
        budgetMessage: '请确认预算',
      ),
    );
    final harness = await pumpPage(tester, requester: requester);
    final nav = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(
      nav.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('另一页')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final pending = harness.runner.start();
    await tester.pumpAndSettle();
    expect(harness.runner.phase, AiProofreadPhase.pausedBudget);
    expect(find.text('预算已达上限'), findsNothing);
    nav.pop();
    await tester.pumpAndSettle();
    expect(find.text('预算已达上限'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ai_proofread_budget_stop')));
    await tester.pumpAndSettle();
    await pending;
    expect(find.text('预算已达上限'), findsNothing);
  });

  testWidgets('预算暂停弹窗可停止本次，结果保留并可继续', (tester) async {
    final requester = _FakeRequester((call) async {
      return _result(
        ok: false,
        needsBudgetConfirmation: true,
        budgetMessage: '今日 Token 已达上限，本次请求将超出预算',
      );
    });
    final harness = await pumpPage(tester, requester: requester);

    await startViaUi(tester);
    expect(
      find.byKey(const ValueKey('ai_proofread_budget_dialog')),
      findsOneWidget,
    );
    expect(find.text('预算已达上限'), findsOneWidget);
    expect(find.textContaining('今日 Token 已达上限'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('ai_proofread_budget_stop')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('ai_proofread_budget_dialog')),
      findsNothing,
    );
    expect(harness.runner.phase, AiProofreadPhase.finished);
    expect(harness.runner.halted, isTrue);
    expect(harness.runner.entries, isEmpty);
    expect(harness.requester.calls, hasLength(1));
    expect(find.byKey(const ValueKey('ai_proofread_continue')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai_proofread_continue')), findsOneWidget);
    expect(find.text('继续校对'), findsOneWidget);
    expect(find.text('已停止'), findsOneWidget);
  });

  testWidgets('预算暂停选择整批继续后显示忽略预算标记', (tester) async {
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
    final harness = await pumpPage(tester, requester: requester);

    await startViaUi(tester);
    await tester.tap(find.byKey(const ValueKey('ai_proofread_budget_all')));
    await tester.pumpAndSettle();

    expect(harness.runner.phase, AiProofreadPhase.finished);
    expect(harness.runner.budgetOverridden, isTrue);
    expect(harness.requester.calls.map((c) => c.chapterId), [
      'c1',
      'c1',
      'c2',
      'c3',
    ]);
    expect(harness.requester.calls.map((c) => c.confirmedOverBudget), [
      false,
      true,
      true,
      true,
    ]);
    expect(
      find.byKey(const ValueKey('ai_proofread_budget_override_note')),
      findsOneWidget,
    );
    expect(find.text('已忽略预算限制：本批次继续'), findsOneWidget);
  });

  testWidgets('运行中闸门关闭暂停展示原因，恢复后继续剩余章节', (tester) async {
    String? gate;
    final requester = _FakeRequester((call) async {
      if (call.chapterId == 'c1') gate = '未同意云端 AI 或本机已停用';
      return _result();
    });
    final harness = await pumpPage(
      tester,
      requester: requester,
      gateBlocked: () => gate,
    );

    await startViaUi(tester);
    expect(
      find.byKey(const ValueKey('ai_proofread_blocked_banner')),
      findsOneWidget,
    );
    expect(find.text('未同意云端 AI 或本机已停用'), findsWidgets);
    expect(harness.runner.phase, AiProofreadPhase.pausedBlocked);
    expect(harness.runner.entries.map((e) => e.chapterId), ['c1']);
    expect(find.byKey(const ValueKey('ai_proofread_stop')), findsOneWidget);

    gate = null;
    await tester.tap(find.byKey(const ValueKey('ai_proofread_blocked_resume')));
    await tester.pumpAndSettle();
    expect(harness.runner.phase, AiProofreadPhase.finished);
    expect(harness.runner.passed, 3);
    expect(
      find.byKey(const ValueKey('ai_proofread_blocked_banner')),
      findsNothing,
    );
    expect(harness.requester.calls.map((c) => c.chapterId), ['c1', 'c2', 'c3']);
  });

  testWidgets('结果可筛选，失败条目详情里可单章重试', (tester) async {
    var failC2 = true;
    final requester = _FakeRequester((call) async {
      if (call.chapterId == 'c2' && failC2) {
        return _result(ok: false, error: '请求失败：网络错误');
      }
      return _result();
    });
    final harness = await pumpPage(
      tester,
      requester: requester,
      loader: (chapter) async =>
          chapter.itemId == 'c3' ? '' : '正文 ${chapter.itemId}',
    );
    await startViaUi(tester);

    expect(harness.runner.failed, 1);
    expect(
      find.byKey(const ValueKey('ai_proofread_filter_failed')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('ai_proofread_filter_failed')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('ai_proofread_entry_c2')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai_proofread_entry_c1')), findsNothing);
    expect(find.byKey(const ValueKey('ai_proofread_entry_c3')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('ai_proofread_entry_c2')));
    await tester.pumpAndSettle();
    expect(find.text('重新校对本章'), findsOneWidget);
    expect(find.textContaining('请求失败：网络错误'), findsWidgets);

    failC2 = false;
    await tester.tap(find.byKey(const ValueKey('ai_proofread_retry_one')));
    await tester.pumpAndSettle();
    expect(harness.runner.phase, AiProofreadPhase.finished);
    expect(harness.runner.failed, 0);
    expect(harness.runner.entries[1].outcome, AiProofreadOutcome.passed);
    expect(find.text('没有失败的章节'), findsOneWidget);
    expect(harness.requester.calls.last.chapterId, 'c2');

    await tester.tap(find.byKey(const ValueKey('ai_proofread_filter_passed')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('ai_proofread_entry_c1')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai_proofread_entry_c2')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai_proofread_entry_c3')), findsNothing);
  });

  testWidgets('恢复已有缓存结果显示已校过，继续只请求缺结果的章节', (tester) async {
    final requester = _FakeRequester((call) async => _result());
    final harness = await pumpPage(
      tester,
      requester: requester,
      cached: {'c1', 'c3'},
    );

    expect(find.byKey(const ValueKey('ai_proofread_entry_c1')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai_proofread_entry_c3')), findsOneWidget);
    expect(find.text('已校过'), findsNWidgets(2));
    expect(find.byKey(const ValueKey('ai_proofread_done')), findsNothing);
    expect(find.byKey(const ValueKey('ai_proofread_continue')), findsOneWidget);
    expect(find.text('继续校对'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('ai_proofread_continue')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('ai_proofread_continue_dialog')),
      findsOneWidget,
    );
    expect(find.textContaining('将校对剩余 1 章'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('ai_proofread_confirm_continue')),
    );
    await tester.pumpAndSettle();
    expect(harness.requester.calls.map((c) => c.chapterId), ['c2']);
    expect(harness.requester.calls.single.confirmedOverBudget, isFalse);
    expect(harness.runner.phase, AiProofreadPhase.finished);
    expect(harness.runner.passed, 3);
    expect(find.byKey(const ValueKey('ai_proofread_done')), findsOneWidget);
  });

  testWidgets('恢复上次失败章节为可重试条目，单章重试只请求该章', (tester) async {
    final requester = _FakeRequester((call) async => _result());
    final harness = await pumpPage(
      tester,
      requester: requester,
      cached: {'c1'},
      failed: const {'c2': 'HTTP_401'},
    );

    expect(find.byKey(const ValueKey('ai_proofread_entry_c1')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai_proofread_entry_c2')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai_proofread_entry_c3')), findsNothing);
    expect(find.text('已校过'), findsOneWidget);
    expect(find.textContaining('上次校对失败：登录或 API Key 无效'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('ai_proofread_retry_failed')),
      findsOneWidget,
    );
    expect(find.text('重试失败（1）'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai_proofread_continue')), findsOneWidget);
    expect(harness.requester.calls, isEmpty);

    await tester.tap(find.byKey(const ValueKey('ai_proofread_entry_c2')));
    await tester.pumpAndSettle();
    expect(find.text('重新校对本章'), findsOneWidget);
    expect(find.text('错误码：HTTP_401'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ai_proofread_retry_one')));
    await tester.pumpAndSettle();
    expect(harness.requester.calls.map((c) => c.chapterId), ['c2']);
    expect(harness.runner.entries[1].outcome, AiProofreadOutcome.passed);
    expect(harness.runner.failed, 0);
  });

  testWidgets('AI 未就绪时显示提示条并禁用开始按钮', (tester) async {
    final requester = _FakeRequester((call) async => _result());
    await pumpPage(tester, requester: requester, aiReady: false);

    expect(
      find.byKey(const ValueKey('ai_proofread_gate_banner')),
      findsOneWidget,
    );
    expect(find.textContaining('未启用 AI 阅读'), findsWidgets);
    final button = tester.widget<FilledButton>(
      find.byKey(const ValueKey('ai_proofread_start')),
    );
    expect(button.onPressed, isNull);
  });

  testWidgets('目录读取失败显示错误态，重试后恢复可开始', (tester) async {
    final requester = _FakeRequester((call) async => _result());
    var attempts = 0;
    final harness = await pumpPage(
      tester,
      requester: requester,
      chapters: const [],
      loadChapters: (_) async {
        attempts++;
        if (attempts == 1) throw StateError('offline');
        return [
          [_chapter('c1'), _chapter('c2')],
        ];
      },
    );

    expect(find.byKey(const ValueKey('ai_proofread_error')), findsOneWidget);
    expect(find.text('目录读取失败，请联网后重试'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ai_proofread_retry_load')));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.byKey(const ValueKey('ai_proofread_error')), findsNothing);
    expect(find.byKey(const ValueKey('ai_proofread_start')), findsOneWidget);
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('ai_proofread_summary')))
          .data,
      contains('共 2 章'),
    );
    expect(harness.runner.phase, AiProofreadPhase.idle);
  });

  testWidgets('运行中停止后底部出现继续校对', (tester) async {
    final c2Started = Completer<void>();
    final c2Result = Completer<AiTaskResult?>();
    final requester = _FakeRequester((call) {
      if (call.chapterId == 'c2' && !c2Started.isCompleted) {
        c2Started.complete();
        return c2Result.future;
      }
      return Future.value(_result());
    });
    final harness = await pumpPage(tester, requester: requester);

    await tester.tap(find.byKey(const ValueKey('ai_proofread_start')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ai_proofread_confirm_start')));
    await tester.pump();
    expect(c2Started.isCompleted, isTrue);
    await tester.pump();
    expect(harness.runner.phase, AiProofreadPhase.running);
    expect(find.byKey(const ValueKey('ai_proofread_stop')), findsOneWidget);
    expect(notifications.last['live'], isFalse);
    await tester.tap(find.byTooltip('开启实况跟踪'));
    await tester.pump();
    expect(notifications.last['live'], isTrue);
    expect(find.text('去设置'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭实况跟踪'));
    await tester.pump();
    expect(notifications.last['live'], isFalse);

    await tester.tap(find.byKey(const ValueKey('ai_proofread_stop')));
    await tester.pumpAndSettle();
    expect(harness.runner.phase, AiProofreadPhase.finished);
    expect(harness.runner.halted, isTrue);
    expect(find.byKey(const ValueKey('ai_proofread_continue')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai_proofread_stop')), findsNothing);
    expect(harness.requester.calls.map((c) => c.chapterId), ['c1', 'c2']);
    expect(find.text('已停止'), findsOneWidget);
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('ai_proofread_progress_title')),
          )
          .data,
      '已处理 1 / 3 章',
    );
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('ai_proofread_progress_trailing')),
          )
          .data,
      '33%',
    );
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('ai_proofread_summary')))
          .data,
      contains('已处理 1 章 · 通过 1'),
    );

    c2Result.complete(_result());
    await tester.pumpAndSettle();
    expect(harness.runner.entries.map((e) => e.chapterId), ['c1']);
  });

  testWidgets('范围确认面板可以选择起始章节', (tester) async {
    final requester = _FakeRequester((call) async => _result());
    final harness = await pumpPage(tester, requester: requester);

    await tester.tap(find.byKey(const ValueKey('ai_proofread_start')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ai_proofread_pick_start')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('ai_proofread_pick_chapter_c2')),
    );
    await tester.pumpAndSettle();
    expect(find.text('从第 2 章开始校对'), findsOneWidget);
    expect(find.text('第 2 章 – 第 3 章（共 2 章）'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('ai_proofread_confirm_start')));
    await tester.pumpAndSettle();
    expect(harness.requester.calls.map((c) => c.chapterId), ['c2', 'c3']);
    expect(harness.runner.entries.map((e) => e.chapterId), ['c2', 'c3']);
    expect(harness.runner.total, 2);
  });

  testWidgets('预算暂停弹窗可以跳转调整预算，返回后重新弹出确认', (tester) async {
    final requester = _FakeRequester(
      (call) async => _result(
        ok: false,
        needsBudgetConfirmation: true,
        budgetMessage: '本书今日请求次数已达上限，本次请求将超出预算',
      ),
    );
    await pumpPage(
      tester,
      requester: requester,
      budgetSettingsBuilder: () =>
          Scaffold(appBar: AppBar(title: const Text('budget-settings-page'))),
    );
    await startViaUi(tester);
    expect(
      find.byKey(const ValueKey('ai_proofread_budget_dialog')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('ai_proofread_budget_settings')),
    );
    await tester.pumpAndSettle();
    expect(find.text('budget-settings-page'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('ai_proofread_budget_dialog')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('ai_proofread_budget_stop')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('ai_proofread_budget_dialog')),
      findsNothing,
    );
  });

  testWidgets('条目详情可以跳转到阅读器对应章节', (tester) async {
    final requester = _FakeRequester((call) async => _result());
    await pumpPage(
      tester,
      requester: requester,
      cached: {'c1'},
      readerBuilder: (context, chapterId, index) =>
          Scaffold(body: Center(child: Text('reader:$chapterId:$index'))),
    );

    await tester.tap(find.byKey(const ValueKey('ai_proofread_entry_c1')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('ai_proofread_open_reader')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('ai_proofread_open_reader')));
    await tester.pumpAndSettle();
    expect(find.text('reader:c1:0'), findsOneWidget);
  });

  testWidgets('离开运行中的页面提示后台继续，返回后保留进度', (tester) async {
    final started = Completer<void>();
    final pending = Completer<AiTaskResult?>();
    final requester = _FakeRequester((call) {
      if (call.chapterId == 'c1' && !started.isCompleted) {
        started.complete();
        return pending.future;
      }
      return Future.value(_result());
    });
    final chapters = [_chapter('c1'), _chapter('c2')];
    final runner = AiBookProofread(
      bookId: 'book-1',
      chapters: chapters,
      loader: (chapter) async => '正文 ${chapter.itemId}',
      requester: requester.call,
      commentLoader:
          ({required bookId, required chapter, required content}) async =>
              const [],
      gateBlocked: () => null,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                key: const ValueKey('open-proofread'),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => AiBookProofreadPage(
                      bookId: 'book-1',
                      title: '测试书',
                      chapters: chapters,
                      runner: runner,
                      aiReadyOverride: true,
                      priorLoader: (_) async => const AiProofreadPriorHistory(),
                    ),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('open-proofread')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ai_proofread_start')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ai_proofread_confirm_start')));
    await tester.pump();
    await started.future;
    await tester.pump();
    expect(
      find.byKey(const ValueKey('ai_proofread_appbar_progress')),
      findsOneWidget,
    );

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('校对将在后台继续，超出预算时请回本页确认'), findsOneWidget);
    expect(runner.isActive, isTrue);

    await tester.tap(find.byKey(const ValueKey('open-proofread')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('ai_proofread_progress_card')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('ai_proofread_stop')), findsOneWidget);

    pending.complete(_result());
    await tester.pumpAndSettle();
    expect(runner.phase, AiProofreadPhase.finished);
  });

  for (final scale in [1.0, 1.3, 2.0]) {
    testWidgets('320dp + textScale $scale 筛选胶囊四等分显示且不超出面板', (tester) async {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final requester = _FakeRequester((call) async => _result());
      await pumpPage(tester, requester: requester, cached: {'c1'});

      final allRect = tester.getRect(
        find.byKey(const ValueKey('ai_proofread_filter_all')),
      );
      final failedRect = tester.getRect(
        find.byKey(const ValueKey('ai_proofread_filter_failed')),
      );
      final skippedRect = tester.getRect(
        find.byKey(const ValueKey('ai_proofread_filter_skipped')),
      );
      final passedRect = tester.getRect(
        find.byKey(const ValueKey('ai_proofread_filter_passed')),
      );
      expect(allRect.left, greaterThanOrEqualTo(16 - 0.01));
      expect(passedRect.right, lessThanOrEqualTo(320 - 16 + 0.01));
      expect(allRect.top, closeTo(passedRect.top, 0.01));
      expect(allRect.height, closeTo(40, 0.5));
      expect(failedRect.top, closeTo(allRect.top, 0.01));
      expect(skippedRect.top, closeTo(allRect.top, 0.01));
      expect(allRect.width, closeTo(passedRect.width, 1.5));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('底部动作在同一行且高度与样式一致', (tester) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final requester = _FakeRequester((call) async => _result());
    await pumpPage(
      tester,
      requester: requester,
      cached: {'c1'},
      failed: const {'c2': 'TIMEOUT'},
    );

    final continueRect = tester.getRect(
      find.byKey(const ValueKey('ai_proofread_continue')),
    );
    final retryRect = tester.getRect(
      find.byKey(const ValueKey('ai_proofread_retry_failed')),
    );
    final restartRect = tester.getRect(
      find.byKey(const ValueKey('ai_proofread_restart')),
    );
    expect(continueRect.center.dy, closeTo(retryRect.center.dy, 0.1));
    expect(continueRect.center.dy, closeTo(restartRect.center.dy, 0.1));
    expect(continueRect.height, closeTo(44, 0.5));
    expect(retryRect.height, closeTo(44, 0.5));
    expect(restartRect.height, closeTo(44, 0.5));
    expect(continueRect.left, greaterThanOrEqualTo(16 - 0.01));
    expect(restartRect.right, lessThanOrEqualTo(320 - 16 + 0.01));
    expect(continueRect.right, lessThan(retryRect.left));
    expect(retryRect.right, lessThan(restartRect.left));
    expect(tester.takeException(), isNull);
  });

  testWidgets('恢复重叠结果只保留每章一条并统一统计口径', (tester) async {
    final requester = _FakeRequester((call) async => _result());
    await pumpPage(
      tester,
      requester: requester,
      cached: {'c1'},
      failed: const {'c1': 'TIMEOUT', 'c2': 'TIMEOUT'},
    );

    expect(find.byKey(const ValueKey('ai_proofread_entry_c1')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai_proofread_entry_c2')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai_proofread_entry_c3')), findsNothing);
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('ai_proofread_summary')))
          .data,
      contains('已处理 2 章 · 通过 1 · 失败 1'),
    );
    expect(find.text('全部 2'), findsOneWidget);
    expect(find.text('失败 1'), findsOneWidget);
    expect(find.text('通过 1'), findsOneWidget);
    expect(find.textContaining('上次校对失败：请求超时'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('ai_proofread_entry_c2')));
    await tester.pumpAndSettle();
    expect(find.text('错误码：TIMEOUT'), findsOneWidget);
  });

  testWidgets('列表滚动后 AppBar 收成单行状态条，回到顶部恢复标题', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final chapters = List.generate(12, (i) => _chapter('c${i + 1}'));
    final requester = _FakeRequester((call) async => _result());
    await pumpPage(
      tester,
      requester: requester,
      chapters: chapters,
      cached: {for (final chapter in chapters) chapter.itemId},
    );
    expect(
      find.byKey(const ValueKey('ai_proofread_compact_status')),
      findsNothing,
    );
    expect(find.text('全本校对'), findsOneWidget);

    await tester.drag(find.byType(CustomScrollView), const Offset(0, -320));
    await tester.pumpAndSettle();
    final compact = find.byKey(const ValueKey('ai_proofread_compact_status'));
    expect(compact, findsOneWidget);
    final compactText = tester
        .widget<Text>(find.descendant(of: compact, matching: find.byType(Text)))
        .data!;
    expect(compactText, contains('测试书'));
    expect(compactText, contains('待继续'));
    expect(compactText, contains('已处理 12/12 章'));
    expect(tester.takeException(), isNull);

    await tester.drag(find.byType(CustomScrollView), const Offset(0, 400));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('ai_proofread_compact_status')),
      findsNothing,
    );
    expect(find.text('全本校对'), findsOneWidget);
  });
}
