import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../chapter_text_formatter.dart';
import 'ai_budget.dart';
import 'ai_chapter_snapshot.dart';
import 'ai_client.dart';
import 'ai_credentials.dart';
import 'ai_models.dart';
import 'ai_prompt.dart';
import 'ai_punctuation.dart';
import 'ai_reader_comments.dart';
import 'ai_text_quality.dart';
import 'ai_request_foreground.dart';
import 'ai_protocol.dart';
import 'ai_settings.dart';
import 'ai_store.dart';

/// 读者留言加载等步骤在取消时抛出的异常。
///
/// 与普通加载失败区分开：普通失败按没有留言继续，取消必须直接放弃请求。
class AiRequestCancelled implements Exception {
  const AiRequestCancelled();

  @override
  String toString() => 'REQUEST_ABORTED';
}

class AiTaskResult {
  const AiTaskResult({
    required this.ok,
    required this.runId,
    required this.snapshot,
    this.formal,
    this.validation,
    this.error,
    this.errorCodes = const [],
    this.requestCount = 0,
    this.needsBudgetConfirmation = false,
    this.budgetMessage,
    this.rawResponse,
    this.usage = const AiUsage(),
    this.fromCache = false,
  });

  final bool ok;
  final String runId;
  final AiChapterSnapshot snapshot;
  final AiFormalCacheEntry? formal;
  final AiValidationResult? validation;
  final String? error;
  final List<String> errorCodes;
  final int requestCount;
  final bool needsBudgetConfirmation;
  final String? budgetMessage;

  /// 直接命中正式缓存，没有发起新的模型请求。
  final bool fromCache;

  /// 最后一次 HTTP 尝试的模型实际返回内容与提供商用量。
  /// 用量未知时保持未知；估算进度不会写入这个结果。
  final String? rawResponse;
  final AiUsage usage;
}

class AiCoordinator {
  AiCoordinator({
    AiStore? store,
    AiSettingsStore? settings,
    AiBudgetService? budget,
    AiCredentialStore? credentials,
    AiChatCompletionsClient? client,
    AiValidator? validator,
  }) : _store = store ?? AiStore.instance,
       _settings = settings ?? AiSettingsStore.instance,
       _budget = budget ?? AiBudgetService.instance,
       _credentials = credentials ?? AiCredentialStore.instance,
       _client = client ?? AiChatCompletionsClient(),
       _validator = validator ?? const AiValidator();

  static final instance = AiCoordinator();
  final AiStore _store;
  final AiSettingsStore _settings;
  final AiBudgetService _budget;
  final AiCredentialStore _credentials;
  final AiChatCompletionsClient _client;
  final AiValidator _validator;

  final _generations = <String, int>{};

  String _generationKey(String bookId, String hash) => '$bookId\u0000$hash';

  Future<AiTaskResult> runFormal({
    required String bookId,
    required String chapterId,
    required String chapterTitle,
    required ChapterContent content,
    AiRunKind kind = AiRunKind.formalFirst,
    bool forceRefresh = false,
    bool confirmedOverBudget = false,
    bool automatic = false,
    String? behaviorPromptOverride,
    // 测试控制台输入的快照；隐私与预算门禁每次真正发 HTTP 前仍会读取
    // 实时设置。两个快照必须成对传入。
    AiEffectiveSettings? settingsSnapshot,
    AiProviderProfile? providerSnapshot,
    bool allowRetries = true,
    bool? restoreCensoredWords,
    // 本章读者留言：由程序整理的数据，只作为参考交给模型，不当作指令。
    List<AiReaderComment>? comments,
    // 读者留言的惰性加载器：正式缓存未命中、预算/开关/授权等全部门禁通过并且
    // 即将真正发起模型请求时才会调用，缓存命中或被门禁拦下的请求不会碰段评
    // 接口。加载失败按没有留言继续。
    Future<List<AiReaderComment>> Function()? commentsLoader,
    Future<void>? cancelTrigger,
    void Function(AiRunState state)? onState,
    void Function(AiStreamProgress progress)? onProgress,
    void Function(String message)? onNotice,
  }) async {
    final snapshot = AiChapterSnapshotBuilder.fromContent(
      content,
      chapterTitle,
    );
    final effective = settingsSnapshot ?? _settings.resolve(bookId);
    // Capture prompt and optional features before any I/O. The request and its
    // metadata must describe the same configuration even if settings change.
    final restore =
        restoreCensoredWords ?? effective.global.restoreCensoredWords;
    final prompt = behaviorPromptOverride == null
        ? _settings.resolvedPrompt(bookId)
        : AiResolvedPrompt(
            text: behaviorPromptOverride,
            hash: aiIntegrityHash(behaviorPromptOverride),
            source: 'trial',
            promptId: 'trial_${aiIntegrityHash(behaviorPromptOverride)}',
            restoreCensoredWords: restore,
          );
    final key = _generationKey(bookId, snapshot.canonicalHash);
    // Capture the fence at request start, not after the model returns. A clear
    // that happens while this request is in flight must still reject its write.
    final cacheEpochAtStart = _store.formalEpoch;
    final bookEpochAtStart = _store.bookEpoch(bookId);
    final hashEpochAtStart = _store.hashEpoch(bookId, snapshot.canonicalHash);
    final bypassFormalCache =
        kind == AiRunKind.trial || kind == AiRunKind.promptOptimize;
    AiFormalCacheEntry? cachedFormal;
    debugPrint(
      '[AI] run start kind=${kind.name} book=$bookId chapter=$chapterId '
      'hash=${snapshot.canonicalHash} paragraphs=${snapshot.paragraphs.length}',
    );
    if (!bypassFormalCache) {
      cachedFormal = await _store.formal(bookId, snapshot.canonicalHash);
      if (cachedFormal != null && !forceRefresh) {
        return AiTaskResult(
          ok: true,
          runId: cachedFormal.activeRunId,
          snapshot: snapshot,
          formal: cachedFormal,
          fromCache: true,
        );
      }
    }
    final provider = settingsSnapshot != null
        ? providerSnapshot
        : providerSnapshot ?? _settings.provider(effective.providerId);
    final model = effective.modelId;
    if (provider == null || model == null || model.trim().isEmpty) {
      debugPrint(
        '[AI] provider missing provider=${effective.providerId} model=$model',
      );
      return AiTaskResult(
        ok: false,
        runId: '',
        snapshot: snapshot,
        error: '还没有选择可用的提供商和模型',
        errorCodes: const ['PROVIDER_MISSING'],
      );
    }
    final apiKey = await _credentials.read(provider.credentialRef);
    if (apiKey == null) {
      debugPrint('[AI] missing api key ref=${provider.credentialRef}');
      return AiTaskResult(
        ok: false,
        runId: '',
        snapshot: snapshot,
        error: '还没有填写 API Key',
        errorCodes: const ['MISSING_KEY'],
      );
    }
    final outputMode = provider.outputMode;
    if (outputMode == AiOutputMode.jsonSchema) {
      final capability = _settings.capabilityFor(
        providerId: provider.id,
        modelId: model,
        mode: outputMode,
        baseUrl: provider.baseUrl,
      );
      if (capability == null || !capability.ok) {
        return AiTaskResult(
          ok: false,
          runId: '',
          snapshot: snapshot,
          error: '当前端点/模型还没有通过 JSON Schema 能力测试，请先在提供商里测试连接',
          errorCodes: const ['SCHEMA_UNVERIFIED'],
        );
      }
    }

    final inMemoryGeneration = _generations[key] ?? 0;
    final storedGeneration = cachedFormal?.generation ?? 0;
    final previous = inMemoryGeneration > storedGeneration
        ? inMemoryGeneration
        : storedGeneration;
    final generation = forceRefresh ? previous + 1 : previous;
    if (forceRefresh) _generations[key] = generation;
    final runId = _newId('run');
    var resolvedComments = comments;
    final configHash = _configHash(
      prompt,
      provider,
      model,
      restore,
      _commentFingerprint(resolvedComments),
    );
    var run = AiRunRecord(
      runId: runId,
      kind: kind,
      bookId: bookId,
      chapterId: chapterId,
      canonicalHash: snapshot.canonicalHash,
      configSnapshotHash: configHash,
      state: AiRunState.running,
      attemptCount: 0,
      formalEligible:
          kind != AiRunKind.trial && kind != AiRunKind.promptOptimize,
      startedAt: DateTime.now(),
    );
    await _store.putRun(run);
    onState?.call(AiRunState.running);

    // 重复与标点线索等真正要拼请求消息时再分析，避免门禁/缓存/null/取消
    // 路径上做无效的全章计算。
    String? repeatSegment;
    String? punctuationSegment;
    // 请求消息等评论加载完再拼：重试与修复轮复用同一份，评论只加载一次。
    List<Map<String, String>>? messages;
    final timeout = Duration(seconds: effective.requestTimeoutSeconds);
    var requestCount = 0;
    String? lastRawResponse;
    var lastUsage = const AiUsage();
    var lastValidation = AiValidationResult.failure(const []);
    var contentRepairs = 0;
    var transportRetries = 0;
    var thinkingFallback = false;
    var requestProfile = provider;
    var overBudgetConfirmed = confirmedOverBudget;

    late final AiRequestLease foreground;
    try {
      foreground = await AiRequestForeground.acquire(
        title: automatic
            ? 'AI 预校对'
            : kind == AiRunKind.trial
            ? 'AI 试校对'
            : 'AI 校对',
        bookId: bookId,
      );
    } on AiNetworkException catch (error) {
      await _store.putRun(
        run.copyWith(
          state: AiRunState.failed,
          attemptCount: requestCount,
          finishedAt: DateTime.now(),
          errorCodes: [error.code],
          detail: error.message,
        ),
      );
      onState?.call(AiRunState.failed);
      return AiTaskResult(
        ok: false,
        runId: runId,
        snapshot: snapshot,
        error: error.message,
        errorCodes: [error.code],
        requestCount: requestCount,
        rawResponse: lastRawResponse,
        usage: lastUsage,
      );
    }

    void reportState(AiRunState state) {
      switch (state) {
        case AiRunState.running:
          foreground.update('正在连接模型…');
        case AiRunState.validating:
          foreground.update('正在校验修改…');
        case AiRunState.repairing:
          foreground.update('正在重试校对…');
        case AiRunState.success:
          foreground.finish('校对已完成');
        case AiRunState.cancelled:
          foreground.finish('校对已取消');
        case AiRunState.failed ||
            AiRunState.storageFailed ||
            AiRunState.interrupted:
          foreground.finish('校对失败');
      }
      onState?.call(state);
    }

    final foregroundAbort = foreground.abortTrigger;
    final abortTrigger = foregroundAbort == null
        ? cancelTrigger
        : cancelTrigger == null
        ? foregroundAbort
        : Future.any<void>([foregroundAbort, cancelTrigger]);

    var aborted = false;
    void markAborted() {
      aborted = true;
    }

    abortTrigger?.then<void>(
      (_) => markAborted(),
      onError: (Object _, StackTrace _) => markAborted(),
    );

    try {
      while (true) {
        final gate = await _preflight(
          bookId: bookId,
          automatic: automatic,
          confirmedOverBudget: overBudgetConfirmed,
        );
        if (gate != null) {
          debugPrint('[AI] preflight blocked ${gate.code}: ${gate.message}');
          // Every exit path must close the persisted run. A budget confirmation
          // is a cancelled run; the user's confirmation starts a new run.
          final blockedState = gate.needsBudgetConfirmation
              ? AiRunState.cancelled
              : AiRunState.failed;
          await _store.putRun(
            run.copyWith(
              state: blockedState,
              attemptCount: requestCount,
              finishedAt: DateTime.now(),
              errorCodes: [gate.code],
              detail: gate.message,
            ),
          );
          reportState(blockedState);
          return AiTaskResult(
            ok: false,
            runId: runId,
            snapshot: snapshot,
            error: gate.message,
            errorCodes: [gate.code],
            needsBudgetConfirmation: gate.needsBudgetConfirmation,
            budgetMessage: gate.needsBudgetConfirmation ? gate.message : null,
            requestCount: requestCount,
            rawResponse: lastRawResponse,
            usage: lastUsage,
          );
        }
        // Admission is atomic: two chapters cannot both pass the last request
        // slot between the read-only preflight and the actual HTTP call. The
        // request ID is reserved with the slot so crash recovery can join the
        // ledger row without creating a duplicate.
        final requestId = _newId('req');
        final reserved = await _budget.reserve(
          bookId: bookId,
          automatic: automatic,
          countTask: requestCount == 0,
          confirmedOverBudget: overBudgetConfirmed,
          requestId: requestId,
          runId: runId,
        );
        if (reserved.reservation == null) {
          final blockedCode = reserved.needsConfirmation
              ? 'BUDGET_CONFIRM'
              : reserved.code ?? 'BUDGET_EXCEEDED';
          final blockedState =
              reserved.needsConfirmation ||
                  blockedCode == 'CONSENT_REQUIRED' ||
                  blockedCode == 'DEVICE_DISABLED' ||
                  blockedCode == 'DISABLED'
              ? AiRunState.cancelled
              : AiRunState.failed;
          await _store.putRun(
            run.copyWith(
              state: blockedState,
              attemptCount: requestCount,
              finishedAt: DateTime.now(),
              errorCodes: [blockedCode],
              detail: reserved.reason ?? '预算已达上限',
            ),
          );
          reportState(blockedState);
          return AiTaskResult(
            ok: false,
            runId: runId,
            snapshot: snapshot,
            error: reserved.reason ?? '预算已达上限',
            errorCodes: [blockedCode],
            needsBudgetConfirmation: reserved.needsConfirmation,
            budgetMessage: reserved.needsConfirmation ? reserved.reason : null,
            requestCount: requestCount,
            rawResponse: lastRawResponse,
            usage: lastUsage,
          );
        }
        final reservation = reserved.reservation!;
        // The reservation queue can wait behind another request. Re-check the
        // privacy/device gates immediately before the HTTP call and give the
        // reserved slot back if the user revoked consent meanwhile.
        final live = _settings.resolve(bookId);
        var liveBlock = _liveBlockCode(live, aborted: aborted);
        if (liveBlock == null && messages == null) {
          // 评论只在确实要发模型请求时才加载：预算门、前台租约、实时授权复查
          // 都已通过。重试/修复轮复用同一份评论，不会重复请求段评接口。
          if (resolvedComments == null && commentsLoader != null) {
            var commentsAborted = false;
            try {
              if (abortTrigger == null) {
                resolvedComments = await commentsLoader();
              } else {
                final marker = Object();
                final outcome = await Future.any<Object?>([
                  commentsLoader().then<Object?>((value) => value),
                  abortTrigger.then<Object?>(
                    (_) => marker,
                    onError: (Object _, StackTrace _) => marker,
                  ),
                ]);
                if (identical(outcome, marker)) {
                  commentsAborted = true;
                } else {
                  resolvedComments = outcome as List<AiReaderComment>;
                }
              }
            } on AiRequestCancelled {
              commentsAborted = true;
            } catch (_) {
              // 评论加载失败按没有留言继续；但停止/取消不能被当成「无评论」。
              commentsAborted = aborted;
              if (!commentsAborted) {
                resolvedComments = const <AiReaderComment>[];
              }
            }
            if (!commentsAborted && aborted) commentsAborted = true;
            if (commentsAborted) {
              await _budget.release(reservation);
              await _store.putRun(
                run.copyWith(
                  state: AiRunState.cancelled,
                  attemptCount: requestCount,
                  finishedAt: DateTime.now(),
                  errorCodes: const ['REQUEST_ABORTED'],
                  detail: '用户停止了本次校对',
                ),
              );
              reportState(AiRunState.cancelled);
              return AiTaskResult(
                ok: false,
                runId: runId,
                snapshot: snapshot,
                error: '已停止本次校对',
                errorCodes: const ['REQUEST_ABORTED'],
                requestCount: requestCount,
                rawResponse: lastRawResponse,
                usage: lastUsage,
              );
            }
            final updatedConfigHash = _configHash(
              prompt,
              provider,
              model,
              restore,
              _commentFingerprint(resolvedComments),
            );
            if (updatedConfigHash != configHash) {
              run = run.copyWith(configSnapshotHash: updatedConfigHash);
              await _store.putRun(run);
            }
            // 评论加载可能耗时，期间用户取消或撤回授权时要重新拦住。
            final liveAfter = _settings.resolve(bookId);
            liveBlock = _liveBlockCode(liveAfter, aborted: aborted);
          }
          if (liveBlock == null) {
            // 重复线索交给模型处理；即使本地没有发现重复，这一段也会固定注入
            // 语义判断规则，只把线索列表置空（见 aiBuildRepeatCheckPrompt）。
            repeatSegment ??= aiBuildRepeatCheckPrompt(
              aiRepeatHintLines(analyzeAiTextQuality(snapshot.paragraphs)),
            );
            // 标点与符号问题同样在本地比对，位置直接交给模型。
            punctuationSegment ??= aiBuildPunctuationCheckPrompt(
              aiPunctuationHintLines(analyzeAiPunctuation(snapshot.paragraphs)),
            );
            // 读者留言只是参考数据：模型只能拿它定位「作者可能写错了哪里」。
            final commentSegment =
                resolvedComments == null || resolvedComments.isEmpty
                ? null
                : aiBuildReaderCommentPrompt(resolvedComments);
            messages = aiBuildChatMessages(
              behaviorPrompt: prompt.text,
              outputMode: outputMode,
              restoreCensoredWords: restore,
              userContent: snapshot.requestText,
              repeatSegment: repeatSegment,
              punctuationSegment: punctuationSegment,
              commentSegment: commentSegment,
            );
          }
        }
        if (liveBlock != null) {
          await _budget.release(reservation);
          final message = switch (liveBlock) {
            'DISABLED' => 'AI 阅读优化未开启',
            'DEVICE_DISABLED' => '本机已停用 AI 请求',
            'REQUEST_ABORTED' => '已停止本次校对',
            _ =>
              _settings.device.cloudConsentBlockedReason ?? '需要同意上传章节正文与读者评论',
          };
          await _store.putRun(
            run.copyWith(
              state: AiRunState.cancelled,
              attemptCount: requestCount,
              finishedAt: DateTime.now(),
              errorCodes: [liveBlock],
              detail: message,
            ),
          );
          reportState(AiRunState.cancelled);
          return AiTaskResult(
            ok: false,
            runId: runId,
            snapshot: snapshot,
            error: message,
            errorCodes: [liveBlock],
            requestCount: requestCount,
            rawResponse: lastRawResponse,
            usage: lastUsage,
          );
        }
        final chatMessages = messages!;
        // The user's confirmation covers this one HTTP call, not every retry.
        overBudgetConfirmed = false;
        requestCount++;
        final attemptNo = requestCount;
        final started = DateTime.now();
        AiProviderResponse? response;
        AiNetworkException? networkError;
        try {
          response = await _client.complete(
            profile: requestProfile,
            apiKey: apiKey,
            model: model,
            messages: chatMessages,
            outputMode: outputMode,
            timeout: timeout,
            stream: true,
            attempt: attemptNo,
            onProgress: (progress) {
              foreground.update(
                progress.contentChars > 0
                    ? '正在生成修改…'
                    : progress.reasoningChars > 0
                    ? '正在思考…'
                    : '正在连接模型…',
              );
              onProgress?.call(progress);
            },
            abortTrigger: abortTrigger,
          );
        } on AiNetworkException catch (error) {
          networkError = error;
        }
        final latency = DateTime.now().difference(started);
        final usage = response?.usage ?? networkError?.usage ?? const AiUsage();
        lastUsage = usage;
        lastRawResponse = response?.content ?? networkError?.rawContent;
        final rateProfile = _settings.rateFor(provider.id, model);
        final rate = rateProfile?.snapshot();
        final requestRecord = AiRequestRecord(
          requestId: requestId,
          runId: runId,
          attemptNo: attemptNo,
          providerId: provider.id,
          endpoint: AiChatCompletionsClient.endpoint(
            provider.baseUrl,
          ).toString(),
          model: model,
          mode: outputMode,
          usage: usage,
          startedAt: started,
          latencyMs: latency.inMilliseconds,
          errorCode: networkError?.code,
          rateSnapshot: rate,
          costMicros: aiEstimateCostMicros(usage, rate),
          currency: rate?.currency ?? effective.global.costCurrency,
          reason: thinkingFallback
              ? 'thinking_fallback'
              : contentRepairs > 0
              ? 'content_repair'
              : 'first',
        );
        await _store.putRequest(requestRecord);
        await _budget.settle(reservation: reservation, request: requestRecord);

        if (networkError != null) {
          if (networkError.code == 'REQUEST_ABORTED') {
            await _store.putRun(
              run.copyWith(
                state: AiRunState.cancelled,
                attemptCount: requestCount,
                finishedAt: DateTime.now(),
                errorCodes: const ['REQUEST_ABORTED'],
                detail: '用户停止了本次校对',
              ),
            );
            reportState(AiRunState.cancelled);
            return AiTaskResult(
              ok: false,
              runId: runId,
              snapshot: snapshot,
              error: '已停止本次校对',
              errorCodes: const ['REQUEST_ABORTED'],
              requestCount: requestCount,
              rawResponse: lastRawResponse,
              usage: lastUsage,
            );
          }
          final truncatedThinking =
              networkError.code == 'FINISH_REASON_LENGTH' ||
              networkError.code == 'RESPONSE_EMPTY';
          final reasoningBurned =
              (networkError.usage?.reasoningTokens ?? 0) > 0 &&
              (networkError.usage?.completionTokens ?? 0) > 0;
          if (allowRetries &&
              !thinkingFallback &&
              requestProfile.reasoningEffort != AiReasoningEffort.off &&
              truncatedThinking &&
              reasoningBurned) {
            thinkingFallback = true;
            requestProfile = provider.copyWith(
              reasoningEffort: AiReasoningEffort.off,
            );
            foreground.update('正在重试校对…');
            onNotice?.call('本次思考用尽输出，已切换为关闭思考重试');
            debugPrint(
              '[AI] thinking exhausted output; retrying with thinking disabled',
            );
            continue;
          }
          if (allowRetries &&
              networkError.retryable &&
              networkError.statusCode != null &&
              transportRetries < effective.transportRetryLimit) {
            transportRetries++;
            final wait = networkError.retryAfter ?? const Duration(seconds: 1);
            if (await _waitBeforeRetry(wait, abortTrigger)) {
              await _store.putRun(
                run.copyWith(
                  state: AiRunState.cancelled,
                  attemptCount: requestCount,
                  finishedAt: DateTime.now(),
                  errorCodes: const ['REQUEST_ABORTED'],
                  detail: '用户停止或前台服务已结束',
                ),
              );
              reportState(AiRunState.cancelled);
              return AiTaskResult(
                ok: false,
                runId: runId,
                snapshot: snapshot,
                error: '校对已停止',
                errorCodes: const ['REQUEST_ABORTED'],
                requestCount: requestCount,
                rawResponse: lastRawResponse,
                usage: lastUsage,
              );
            }
            continue;
          }
          debugPrint(
            '[AI] network failed ${networkError.code}: ${networkError.message}',
          );
          await _store.putRun(
            run.copyWith(
              state: AiRunState.failed,
              attemptCount: requestCount,
              finishedAt: DateTime.now(),
              errorCodes: [networkError.code],
              detail: networkError.message,
            ),
          );
          reportState(AiRunState.failed);
          return AiTaskResult(
            ok: false,
            runId: runId,
            snapshot: snapshot,
            error: networkError.message,
            errorCodes: [networkError.code],
            requestCount: requestCount,
            rawResponse: lastRawResponse,
            usage: lastUsage,
          );
        }

        final text = response!.content;
        if (text.length > 128 * 1024) {
          await _store.putRun(
            run.copyWith(
              state: AiRunState.failed,
              attemptCount: requestCount,
              finishedAt: DateTime.now(),
              errorCodes: const ['RETRY_CONTEXT_EXCEEDED'],
              detail: '模型响应过大',
            ),
          );
          reportState(AiRunState.failed);
          return AiTaskResult(
            ok: false,
            runId: runId,
            snapshot: snapshot,
            error: '模型响应过大，已停止纠错',
            errorCodes: const ['RETRY_CONTEXT_EXCEEDED'],
            requestCount: requestCount,
            rawResponse: lastRawResponse,
            usage: lastUsage,
          );
        }
        reportState(AiRunState.validating);
        lastValidation = _validator.validateContent(text, snapshot);
        if (lastValidation.valid) {
          if (kind == AiRunKind.trial || kind == AiRunKind.promptOptimize) {
            await _store.putRun(
              run.copyWith(
                state: AiRunState.success,
                attemptCount: requestCount,
                finishedAt: DateTime.now(),
              ),
            );
            reportState(AiRunState.success);
            return AiTaskResult(
              ok: true,
              runId: runId,
              snapshot: snapshot,
              validation: lastValidation,
              requestCount: requestCount,
              rawResponse: lastRawResponse,
              usage: lastUsage,
            );
          }
          if ((_generations[key] ?? 0) != generation) {
            await _store.putRun(
              run.copyWith(
                state: AiRunState.cancelled,
                attemptCount: requestCount,
                finishedAt: DateTime.now(),
                errorCodes: const ['STALE_GENERATION'],
              ),
            );
            reportState(AiRunState.cancelled);
            return AiTaskResult(
              ok: false,
              runId: runId,
              snapshot: snapshot,
              error: '这次结果已被更新的刷新取代',
              errorCodes: const ['STALE_GENERATION'],
              requestCount: requestCount,
              rawResponse: lastRawResponse,
              usage: lastUsage,
            );
          }
          final entry = _formalEntry(
            bookId: bookId,
            snapshot: snapshot,
            runId: runId,
            edits: lastValidation.edits,
            generation: generation,
            model: model,
            promptHash: prompt.hash,
            cacheEpoch: cacheEpochAtStart,
            bookEpoch: bookEpochAtStart,
            hashEpoch: hashEpochAtStart,
          );
          try {
            final committed = await _store.putFormal(entry);
            if (!committed) {
              final current = await _store.formal(
                bookId,
                snapshot.canonicalHash,
              );
              await _store.putRun(
                run.copyWith(
                  state: AiRunState.cancelled,
                  attemptCount: requestCount,
                  finishedAt: DateTime.now(),
                  errorCodes: const ['STALE_GENERATION'],
                ),
              );
              reportState(AiRunState.cancelled);
              return AiTaskResult(
                ok: current != null,
                runId: runId,
                snapshot: snapshot,
                formal: current,
                error: current == null ? '这次结果已被更新的刷新取代' : null,
                errorCodes: const ['STALE_GENERATION'],
                requestCount: requestCount,
                rawResponse: lastRawResponse,
                usage: lastUsage,
              );
            }
          } catch (error) {
            await _store.putRun(
              run.copyWith(
                state: AiRunState.storageFailed,
                attemptCount: requestCount,
                finishedAt: DateTime.now(),
                errorCodes: const ['STORAGE_FAILED'],
                detail: '$error',
              ),
            );
            reportState(AiRunState.storageFailed);
            return AiTaskResult(
              ok: false,
              runId: runId,
              snapshot: snapshot,
              error: '校对结果写入失败，已保留旧缓存',
              errorCodes: const ['STORAGE_FAILED'],
              requestCount: requestCount,
              rawResponse: lastRawResponse,
              usage: lastUsage,
            );
          }
          await _store.putRun(
            run.copyWith(
              state: AiRunState.success,
              attemptCount: requestCount,
              finishedAt: DateTime.now(),
            ),
          );
          reportState(AiRunState.success);
          return AiTaskResult(
            ok: true,
            runId: runId,
            snapshot: snapshot,
            formal: entry,
            validation: lastValidation,
            requestCount: requestCount,
            rawResponse: lastRawResponse,
            usage: lastUsage,
          );
        }

        if (!allowRetries || contentRepairs >= effective.contentRepairLimit) {
          final codes = lastValidation.errors
              .map((e) => e.code)
              .toSet()
              .toList();
          debugPrint(
            '[AI] validation failed codes=$codes '
            'errors=${lastValidation.errors.map((e) => e.toJson()).toList()}',
          );
          await _store.putRun(
            run.copyWith(
              state: AiRunState.failed,
              attemptCount: requestCount,
              finishedAt: DateTime.now(),
              errorCodes: codes,
              detail: '内容纠错次数已用完',
            ),
          );
          reportState(AiRunState.failed);
          return AiTaskResult(
            ok: false,
            runId: runId,
            snapshot: snapshot,
            validation: lastValidation,
            error: '校对结果没有通过校验，已显示原文',
            errorCodes: codes,
            requestCount: requestCount,
            rawResponse: lastRawResponse,
            usage: lastUsage,
          );
        }

        contentRepairs++;
        if (chatMessages.length > 8) {
          await _store.putRun(
            run.copyWith(
              state: AiRunState.failed,
              attemptCount: requestCount,
              finishedAt: DateTime.now(),
              errorCodes: const ['RETRY_CONTEXT_EXCEEDED'],
            ),
          );
          reportState(AiRunState.failed);
          return AiTaskResult(
            ok: false,
            runId: runId,
            snapshot: snapshot,
            validation: lastValidation,
            error: '纠错上下文过长，已停止',
            errorCodes: const ['RETRY_CONTEXT_EXCEEDED'],
            requestCount: requestCount,
            rawResponse: lastRawResponse,
            usage: lastUsage,
          );
        }
        chatMessages
          ..add({'role': 'assistant', 'content': text})
          ..add({
            'role': 'user',
            'content': aiBuildRepairMessage(lastValidation.errors),
          });
        reportState(AiRunState.repairing);
      }
    } finally {
      await foreground.release();
    }
  }

  /// Waits for a provider retry, but lets the user stop immediately and caps
  /// an unreasonable Retry-After so a 429 cannot pin the FGS for hours.
  Future<bool> _waitBeforeRetry(
    Duration wait,
    Future<void>? abortTrigger,
  ) async {
    const maxWait = Duration(seconds: 60);
    final capped = wait > maxWait ? maxWait : wait;
    if (abortTrigger == null) {
      await Future<void>.delayed(capped);
      return false;
    }
    return Future.any<bool>([
      Future<void>.delayed(capped).then((_) => false),
      abortTrigger.then((_) => true),
    ]);
  }

  Future<_Gate?> _preflight({
    required String bookId,
    required bool automatic,
    required bool confirmedOverBudget,
  }) async {
    // Settings can change between retry attempts; always read the live view.
    final live = _settings.resolve(bookId);
    if (!live.enabled) {
      return const _Gate('DISABLED', 'AI 阅读优化未开启');
    }
    if (_settings.device.deviceDisabled) {
      return const _Gate('DEVICE_DISABLED', '本机已停用 AI 请求');
    }
    if (!_settings.device.hasCloudConsent) {
      return _Gate(
        'CONSENT_REQUIRED',
        _settings.device.cloudConsentBlockedReason ?? '需要同意上传章节正文与读者评论',
      );
    }
    final decision = await _budget.check(bookId: bookId, automatic: automatic);
    if (!decision.allowed) {
      return _Gate(
        decision.code ?? 'BUDGET_EXCEEDED',
        decision.reason ?? '预算已达上限',
      );
    }
    if (decision.needsConfirmation && !confirmedOverBudget) {
      return _Gate(
        'BUDGET_CONFIRM',
        decision.reason ?? '本次请求将超出预算',
        needsBudgetConfirmation: true,
      );
    }
    return null;
  }

  AiFormalCacheEntry _formalEntry({
    required String bookId,
    required AiChapterSnapshot snapshot,
    required String runId,
    required List<AiRawEdit> edits,
    required int generation,
    required String model,
    required String promptHash,
    required int cacheEpoch,
    required int bookEpoch,
    required int hashEpoch,
  }) {
    final encoded = jsonEncode(edits.map((e) => e.toJson()).toList());
    return AiFormalCacheEntry(
      bookId: bookId,
      canonicalHash: snapshot.canonicalHash,
      canonicalVersion: snapshot.canonicalVersion,
      activeRunId: runId,
      edits: List.unmodifiable(edits),
      status: edits.isEmpty ? 'success_empty' : 'success',
      generation: generation,
      updatedAt: DateTime.now(),
      sourceUtf16Length: snapshot.sourceUtf16Length,
      paragraphBoundaryFingerprint: snapshot.paragraphBoundaryFingerprint,
      integrityHash: aiIntegrityHash(encoded),
      model: model,
      promptHash: promptHash,
      cacheEpoch: cacheEpoch,
      bookEpoch: bookEpoch,
      hashEpoch: hashEpoch,
    );
  }

  /// 实时授权/开关/取消门禁的状态码；null 表示可以继续发请求。
  String? _liveBlockCode(AiEffectiveSettings live, {required bool aborted}) =>
      aborted
      ? 'REQUEST_ABORTED'
      : !live.enabled
      ? 'DISABLED'
      : _settings.device.deviceDisabled
      ? 'DEVICE_DISABLED'
      : !_settings.device.hasCloudConsent
      ? 'CONSENT_REQUIRED'
      : null;

  String _configHash(
    AiResolvedPrompt prompt,
    AiProviderProfile provider,
    String model,
    bool restoreCensoredWords,
    String commentFingerprint,
  ) => aiIntegrityHash(
    jsonEncode({
      'provider': provider.id,
      'endpoint': provider.baseUrl,
      'model': model,
      'mode': provider.outputMode.wire,
      'temperature': provider.temperature,
      'reasoningEffort': provider.reasoningEffort.name,
      'prompt': prompt.text,
      'restoreCensoredWords': restoreCensoredWords,
      'comments': commentFingerprint,
    }),
  );

  /// 读者评论的内容指纹：条数相同但内容变了也要区分，便于审计配置。
  ///
  /// 注意正式缓存的键只包含正文哈希（见 `runFormal` 开头的命中早退），
  /// 评论变化不会自动使旧校对结果失效；只有用户手动重新校对（forceRefresh）
  /// 时才会带上新评论重新请求。
  String _commentFingerprint(List<AiReaderComment>? comments) {
    if (comments == null || comments.isEmpty) return '';
    return aiIntegrityHash(
      jsonEncode([
        for (final comment in comments)
          [
            comment.paragraphIndex,
            comment.comment,
            comment.quoted,
            comment.start,
            comment.end,
            comment.isAuthor,
          ],
      ]),
    );
  }

  static String _newId(String prefix) {
    final random = Random.secure();
    final bytes = List<int>.generate(12, (_) => random.nextInt(256));
    return '${prefix}_${base64Url.encode(bytes).replaceAll('=', '')}';
  }
}

class _Gate {
  const _Gate(this.code, this.message, {this.needsBudgetConfirmation = false});
  final String code;
  final String message;
  final bool needsBudgetConfirmation;
}
