import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../models/text_replacement_rule.dart';
import '../../services/ai_reading/ai_comment_hints.dart';
import '../../services/ai_reading/ai_controller.dart';
import '../../services/ai_reading/ai_coordinator.dart';
import '../../services/ai_reading/ai_display_composition.dart';
import '../../services/ai_reading/ai_feedback.dart';
import '../../services/ai_reading/ai_models.dart';
import '../../services/ai_reading/ai_punctuation.dart';
import '../../services/ai_reading/ai_text_quality.dart';
import '../../services/reader_preferences.dart';
import '../../services/text_replacement_engine.dart';
import '../../widgets/ai_reading/ai_ui.dart';
import '../../widgets/reader/reader_theme.dart';
import 'settings/ai_book_settings_page.dart';

/// 面板里每一类本地报告最多列出的条数，与提示词侧上限一致。
const int kAiReaderSheetMaxVisibleIssues = 12;

Future<void> showAiReaderSheet(
  BuildContext context, {
  required AiReadingController controller,
  required AiChapterView view,
  required ReaderThemePreset preset,
  required String bookId,
  required String bookTitle,
  required String chapterId,
  required String chapterTitle,
  required bool temporaryOriginal,
  required Future<AiTaskResult?> Function(bool forceRefresh) onRefresh,
  required Future<void> Function(AiDisplayMode mode) onModeChanged,
  required Future<void> Function(bool value) onTemporaryOriginalChanged,
  required void Function(AiEditSpan span) onOpenEdit,
  required void Function(AiBlockedEdit blocked) onPreviewBlocked,
  required void Function(AiTextQualityIssue issue) onOpenQualityIssue,
  required void Function(AiPunctuationIssue issue) onOpenPunctuationIssue,
  Future<List<AiCommentHint>> Function()? commentHintsLoader,
  Future<List<String>> Function()? previousParagraphsLoader,
  void Function(AiCommentHint hint)? onOpenCommentHint,
  Future<void> Function(AiCommentHint hint)? onSaveCommentHint,
  TextReplacementSnapshot? customSnapshot,
  TextReplacementEngine? replacementEngine,
  TextReplacementContext? replacementContext,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (context) => _AiReaderSheet(
      controller: controller,
      view: view,
      preset: preset,
      bookId: bookId,
      bookTitle: bookTitle,
      chapterId: chapterId,
      chapterTitle: chapterTitle,
      temporaryOriginal: temporaryOriginal,
      onRefresh: onRefresh,
      onModeChanged: onModeChanged,
      onTemporaryOriginalChanged: onTemporaryOriginalChanged,
      onOpenEdit: onOpenEdit,
      onPreviewBlocked: onPreviewBlocked,
      onOpenQualityIssue: onOpenQualityIssue,
      onOpenPunctuationIssue: onOpenPunctuationIssue,
      commentHintsLoader: commentHintsLoader,
      previousParagraphsLoader: previousParagraphsLoader,
      onOpenCommentHint: onOpenCommentHint,
      onSaveCommentHint: onSaveCommentHint,
      customSnapshot: customSnapshot,
      replacementEngine: replacementEngine,
      replacementContext: replacementContext,
    ),
  );
}

class _AiReaderSheet extends StatefulWidget {
  const _AiReaderSheet({
    required this.controller,
    required this.view,
    required this.preset,
    required this.bookId,
    required this.bookTitle,
    required this.chapterId,
    required this.chapterTitle,
    required this.temporaryOriginal,
    required this.onRefresh,
    required this.onModeChanged,
    required this.onTemporaryOriginalChanged,
    required this.onOpenEdit,
    required this.onPreviewBlocked,
    required this.onOpenQualityIssue,
    required this.onOpenPunctuationIssue,
    this.commentHintsLoader,
    this.previousParagraphsLoader,
    this.onOpenCommentHint,
    this.onSaveCommentHint,
    this.customSnapshot,
    this.replacementEngine,
    this.replacementContext,
  });

  final AiReadingController controller;
  final AiChapterView view;
  final ReaderThemePreset preset;
  final String bookId;
  final String bookTitle;
  final String chapterId;
  final String chapterTitle;
  final bool temporaryOriginal;
  final Future<AiTaskResult?> Function(bool forceRefresh) onRefresh;
  final Future<void> Function(AiDisplayMode mode) onModeChanged;
  final Future<void> Function(bool value) onTemporaryOriginalChanged;
  final void Function(AiEditSpan span) onOpenEdit;
  final void Function(AiBlockedEdit blocked) onPreviewBlocked;
  final void Function(AiTextQualityIssue issue) onOpenQualityIssue;

  /// 点开一处标点问题时的回调。
  final void Function(AiPunctuationIssue issue) onOpenPunctuationIssue;

  /// 拉本章的读者反馈候选；为空就不拉。
  final Future<List<AiCommentHint>> Function()? commentHintsLoader;

  /// 拉上一章的正文，用来发现跨章重复；为空就不拉。
  final Future<List<String>> Function()? previousParagraphsLoader;

  /// 点开一条读者反馈时的回调。
  final void Function(AiCommentHint hint)? onOpenCommentHint;

  /// 把一条读者反馈记入反馈用例；为空时不显示操作入口。
  final Future<void> Function(AiCommentHint hint)? onSaveCommentHint;

  /// 阅读器当前生效的自定义替换快照，面板重新组装时保持与阅读器一致。
  final TextReplacementSnapshot? customSnapshot;

  /// 自定义替换引擎与上下文，与阅读器共用同一套替换结果。
  final TextReplacementEngine? replacementEngine;
  final TextReplacementContext? replacementContext;

  @override
  State<_AiReaderSheet> createState() => _AiReaderSheetState();
}

class _AiReaderSheetState extends State<_AiReaderSheet> {
  late AiChapterView _view = widget.view;
  late bool _temporaryOriginal = widget.temporaryOriginal;
  late final ValueNotifier<AiStreamProgress?> _progressNotifier;
  AiStreamProgress? _progress;
  String? _lastNotice;
  bool _busy = false;
  bool _stopping = false;
  bool _showEdits = false;

  /// 本章的重复与冗余：本地判定，不请求模型。
  AiTextQualityReport _quality = const AiTextQualityReport.empty();

  /// 本章的标点与符号问题：本地判定，不请求模型。
  AiPunctuationReport _punctuation = const AiPunctuationReport.empty();

  /// 上次本地重复分析用的输入指纹：正文哈希 + 上一章正文内容指纹。
  String? _analysisKey;

  /// 上次标点分析用的正文哈希：标点只依赖本章正文，上一章到达时不必重算。
  String? _punctuationKey;

  /// 上一章正文是否还在加载。在加载完成前先跳过重复分析，避免刚打开面板
  /// 时把全量重复分析先空跑一遍再带上一章重跑。
  bool _previousPending = false;

  /// 上一章的正文：跨章重复只在报告里出现，不交给模型改写。
  List<String> _previousParagraphs = const [];

  /// 上一章正文的内容指纹，用来判断本地报告是否需要重算。
  String _previousFingerprint = '';

  /// 仅在正文或上一章变化时重算本地报告，避免每次 controller 通知
  /// 都重跑全量质检（含 O(n²) 重复分析）。
  void _ensureAnalysis() {
    _ensurePunctuation();
    if (_previousPending) return;
    final key =
        '${_view.snapshot.canonicalHash}|$_previousFingerprint|${_previousParagraphs.length}';
    if (_analysisKey == key) return;
    _analysisKey = key;
    _quality = analyzeAiTextQuality(
      _view.snapshot.paragraphs,
      previousParagraphs: _previousParagraphs,
    );
  }

  void _ensurePunctuation() {
    final hash = _view.snapshot.canonicalHash;
    if (_punctuationKey == hash) return;
    _punctuationKey = hash;
    _punctuation = analyzeAiPunctuation(_view.snapshot.paragraphs);
  }

  /// 读者反馈候选：在本地比对外，评论正文也会随校对请求作为参考数据发出。
  List<AiCommentHint> _hints = const [];
  bool _hintsLoading = false;
  final _savedHints = <String>{};

  String _hintKey(AiCommentHint hint) =>
      '${hint.paragraphIndex}:${hint.start}:${hint.end}:${hint.comment}';

  Future<void> _saveHint(AiCommentHint hint) async {
    final save = widget.onSaveCommentHint;
    if (save == null) return;
    final key = _hintKey(hint);
    if (_savedHints.contains(key)) return;
    try {
      await save(hint);
      if (!mounted) return;
      setState(() => _savedHints.add(key));
      showAiTopToast(context, '已记为反馈');
    } on AiFeedbackConflict catch (error) {
      if (mounted) showAiTopToast(context, error.message);
    } catch (error) {
      if (mounted) showAiTopToast(context, '记入反馈失败：$error');
    }
  }

  @override
  void initState() {
    super.initState();
    _previousPending = widget.previousParagraphsLoader != null;
    _progressNotifier = widget.controller.progressFor(
      widget.bookId,
      widget.chapterId,
    );
    _progress = _progressNotifier.value;
    widget.controller.addListener(_onChanged);
    _progressNotifier.addListener(_onProgress);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // 首次本地分析延后到面板首帧之后，避免打开面板时同步卡顿。
      setState(_ensureAnalysis);
      unawaited(_loadExtras());
    });
  }

  /// 补齐报告要用的两份额外数据：上一章正文与本章的读者反馈。
  ///
  /// 上一章正文来自本地缓存，读者反馈来自段评接口；这里只做本地匹配展示，
  /// 校对发请求时另外按授权范围附带读者评论作为参考数据。
  Future<void> _loadExtras() async {
    final previousLoader = widget.previousParagraphsLoader;
    final hintsLoader = widget.commentHintsLoader;
    if (hintsLoader != null && mounted) {
      setState(() => _hintsLoading = true);
    }
    // 上一章正文与读者反馈互不依赖，各自完成后立即更新，避免慢的评论请求
    // 拖住跨章重复分析，也避免两段等待串行叠加。
    if (previousLoader == null) {
      _previousPending = false;
    } else {
      final previousFuture = Future<List<String>>.sync(previousLoader)
          .then<List<String>>(
            (value) => value,
            onError: (Object _, StackTrace _) => const <String>[],
          );
      unawaited(
        previousFuture.then((previous) {
          if (!mounted) return;
          setState(() {
            _previousPending = false;
            if (previous.isNotEmpty) {
              _previousParagraphs = previous;
              _previousFingerprint = aiIntegrityHash(previous.join('\n'));
            }
            _ensureAnalysis();
          });
        }),
      );
    }
    if (hintsLoader == null) return;
    final hints = await Future<List<AiCommentHint>>.sync(hintsLoader)
        .then<List<AiCommentHint>>(
          (value) => value,
          onError: (Object _, StackTrace _) => const <AiCommentHint>[],
        );
    if (!mounted) return;
    setState(() {
      _hints = hints;
      _hintsLoading = false;
    });
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChanged);
    _progressNotifier.removeListener(_onProgress);
    super.dispose();
  }

  void _onProgress() {
    if (!mounted) return;
    final progress = _progressNotifier.value;
    setState(() => _progress = progress);
    final notice = progress?.notice;
    if (notice == null) {
      _lastNotice = null;
      return;
    }
    if (notice == _lastNotice) return;
    _lastNotice = notice;
    showAiTopToast(context, notice);
  }

  Future<void> _onChanged() async {
    if (!mounted) return;
    if (widget.controller.statusFor(widget.bookId, widget.chapterId).running) {
      setState(() {});
      return;
    }
    if (_stopping) _stopping = false;
    final view = await widget.controller.viewFor(
      bookId: widget.bookId,
      chapterId: widget.chapterId,
      chapterTitle: widget.chapterTitle,
      content: _view.composition.replacement.source,
      customSnapshot: _customSnapshot(),
      temporaryOriginal: _temporaryOriginal,
      replacementEngine: widget.replacementEngine,
      replacementContext: widget.replacementContext,
    );
    if (!mounted) return;
    setState(() {
      _view = view;
      _ensureAnalysis();
    });
  }

  TextReplacementSnapshot _customSnapshot() {
    // 面板与阅读器共用同一份自定义替换快照与替换引擎，重新组装时不会
    // 因空快照丢失替换规则；未传入时退回空快照（仅阅读器内部调用才传）。
    return widget.customSnapshot ?? TextReplacementSnapshot();
  }

  Future<void> _refresh({bool force = false}) async {
    if (_busy ||
        widget.controller.statusFor(widget.bookId, widget.chapterId).running) {
      return;
    }
    setState(() => _busy = true);
    AiTaskResult? result;
    try {
      result = await widget.onRefresh(force);
    } catch (error) {
      if (mounted) showAiTopToast(context, '校对失败：$error');
      return;
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _stopping = false;
        });
      }
    }
    if (!mounted) return;
    if (result == null) {
      // 关闭 AI、停用本机或旧版授权未续期时 controller 会静默返回 null，
      // 这里把原因告诉用户，避免点了「立即校对」后没有任何反馈。
      final device = widget.controller.settings.device;
      final reason = device.deviceDisabled
          ? '本机已停用 AI 请求'
          : device.cloudConsentBlockedReason;
      if (reason != null) showAiTopToast(context, reason);
      return;
    }
    if (!result.ok) {
      if (result.errorCodes.contains('REQUEST_ABORTED')) {
        showAiTopToast(context, '已停止本次校对');
        return;
      }
      showAiTopToast(context, '校对失败：${result.error ?? '未知错误'}');
      return;
    }
    final edits = result.formal?.edits.length ?? 0;
    showAiTopToast(context, edits == 0 ? '校对完成，本章无需修改' : '校对完成，已保存 $edits 处修改');
  }

  bool get _running =>
      widget.controller.statusFor(widget.bookId, widget.chapterId).running;

  void _stop() {
    if (!_running || _stopping) return;
    setState(() => _stopping = true);
    widget.controller.cancelChapterRequest(widget.bookId, widget.chapterId);
  }

  /// 旧授权未覆盖当前范围时重新同意（与设置页同一套弹窗）。
  Future<void> _renewConsent() async {
    final settings = widget.controller.settings;
    final effective = settings.resolve(widget.bookId);
    final profile = settings.provider(effective.providerId);
    final agreed = await showAiConsentDialog(
      context,
      host: profile?.host ?? '尚未配置的提供商',
      model: effective.modelId,
    );
    if (!agreed || !mounted) return;
    try {
      await widget.controller.setCloudConsent(true);
    } catch (error) {
      if (mounted) showAiTopToast(context, '保存云端同意失败：$error');
    }
  }

  String _buttonLabel(bool hasFormal) {
    if (_running) {
      if (_stopping) return '正在停止…';
      final progress = _progress;
      if (progress == null) return '准备中…';
      final attempt = progress.attempt > 1 ? '第 ${progress.attempt} 次 · ' : '';
      final prefix = progress.exact ? '' : '~';
      return '$attempt$prefix${_formatTokens(progress.estimatedTokens)} tokens';
    }
    return hasFormal ? '重新校对' : '立即校对';
  }

  String _statusText() {
    if (_stopping) return '正在停止…';
    if (_running) {
      final progress = _progress;
      if (progress == null) return '正在连接…';
      if (progress.notice != null) return progress.notice!;
      if (progress.contentChars == 0 && progress.reasoningChars > 0) {
        return '正在思考…';
      }
      return '正在生成修改…';
    }
    final progress = _progress;
    if (progress != null && progress.estimatedTokens > 0) {
      final prefix = progress.exact ? '' : '~';
      return '${_view.status} · $prefix${_formatTokens(progress.estimatedTokens)} tokens';
    }
    return _view.status;
  }

  static String _formatTokens(int value) {
    final text = value.toString();
    final out = StringBuffer();
    for (var index = 0; index < text.length; index++) {
      if (index > 0 && (text.length - index) % 3 == 0) out.write(',');
      out.write(text[index]);
    }
    return out.toString();
  }

  @override
  Widget build(BuildContext context) {
    final preset = widget.preset;
    final formal = _view.composition.formal;
    final spans = _view.composition.applied?.spans ?? const <AiEditSpan>[];
    final bottom = MediaQuery.paddingOf(context).bottom;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.82,
      ),
      child: Material(
        color: preset.panelColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        child: SafeArea(
          top: false,
          minimum: EdgeInsets.fromLTRB(16, 12, 16, 12 + bottom),
          child: ListView(
            shrinkWrap: true,
            children: [
              Row(
                children: [
                  Icon(
                    LucideIcons.sparkles,
                    size: 18,
                    color: preset.accentColor,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'AI 校对',
                      style: TextStyle(
                        color: preset.textColor,
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(LucideIcons.x, color: preset.mutedTextColor),
                  ),
                ],
              ),
              Text(
                _temporaryOriginal ? '显示原文，AI 修改已临时隐藏' : _statusText(),
                style: TextStyle(color: preset.mutedTextColor, fontSize: 12.5),
              ),
              if (formal != null && formal.edits.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  '${_view.composition.skippedByProtection} 处锁定'
                  '，${_view.composition.applied?.spans.length ?? 0} 处生效'
                  '${_view.composition.guardDroppedEdits.isNotEmpty ? '，${_view.composition.guardDroppedEdits.length} 处未通过校验' : ''}',
                  style: TextStyle(color: preset.mutedTextColor, fontSize: 12),
                ),
              ],
              const SizedBox(height: 14),
              _ModeRow(
                mode: _temporaryOriginal ? AiDisplayMode.original : _view.mode,
                preset: preset,
                enabled: !_busy,
                onChanged: (mode) async {
                  setState(() => _busy = true);
                  try {
                    await widget.onModeChanged(mode);
                    if (mounted) setState(() => _temporaryOriginal = false);
                  } finally {
                    if (mounted) setState(() => _busy = false);
                  }
                },
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  '本次看原文',
                  style: TextStyle(color: preset.textColor, fontSize: 13),
                ),
                value: _temporaryOriginal,
                onChanged: _busy
                    ? null
                    : (value) async {
                        setState(() {
                          _temporaryOriginal = value;
                          _busy = true;
                        });
                        try {
                          await widget.onTemporaryOriginalChanged(value);
                        } finally {
                          if (mounted) setState(() => _busy = false);
                        }
                      },
              ),
              const SizedBox(height: 6),
              Builder(
                builder: (context) {
                  final device = widget.controller.settings.device;
                  final canRequest = _view.consent && _view.aiEnabled;
                  // 具体原因已由上方状态行给出（关闭/停用/未同意），这里只在
                  // 旧授权需要续期时补一条操作提示，避免重复文案。
                  final needsRenewal =
                      !canRequest && device.needsConsentRenewal;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (needsRenewal) ...[
                        Container(
                          key: const ValueKey('ai_reader_consent_hint'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: preset.fieldColor,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '重新同意后才能继续校对',
                                  style: TextStyle(
                                    color: preset.mutedTextColor,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                              TextButton(
                                key: const ValueKey('ai_consent_renew'),
                                onPressed: _busy ? null : _renewConsent,
                                child: const Text('重新同意'),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 6),
                      ],
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: _busy || _running || !canRequest
                                  ? null
                                  : () => _refresh(force: formal != null),
                              icon: _busy || _running
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(
                                      LucideIcons.refresh_cw,
                                      size: 16,
                                    ),
                              label: Text(_buttonLabel(formal != null)),
                            ),
                          ),
                        ],
                      ),
                    ],
                  );
                },
              ),
              if (_running) ...[
                const SizedBox(height: 2),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _stopping ? null : _stop,
                    style: TextButton.styleFrom(
                      foregroundColor: preset.mutedTextColor,
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                    ),
                    icon: const Icon(LucideIcons.circle_stop, size: 15),
                    label: Text(_stopping ? '正在停止…' : '停止校对'),
                  ),
                ),
              ],
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () {
                    Navigator.of(context).pushReplacement(
                      MaterialPageRoute(
                        builder: (_) => AiBookSettingsPage(
                          bookId: widget.bookId,
                          title: widget.bookTitle,
                        ),
                      ),
                    );
                  },
                  style: TextButton.styleFrom(
                    foregroundColor: preset.accentColor,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                  ),
                  icon: const Icon(LucideIcons.settings_2, size: 15),
                  label: const Text('本书 AI 设置'),
                ),
              ),
              if (spans.isNotEmpty) ...[
                const SizedBox(height: 12),
                InkWell(
                  onTap: () => setState(() => _showEdits = !_showEdits),
                  borderRadius: BorderRadius.circular(10),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '查看修改（${spans.length}）',
                            style: TextStyle(
                              color: preset.textColor,
                              fontSize: 13,
                            ),
                          ),
                        ),
                        Icon(
                          _showEdits
                              ? LucideIcons.chevron_up
                              : LucideIcons.chevron_down,
                          size: 17,
                          color: preset.mutedTextColor,
                        ),
                      ],
                    ),
                  ),
                ),
                if (_showEdits)
                  for (final span in spans)
                    _EditTile(
                      span: span,
                      preset: preset,
                      onTap: () {
                        Navigator.pop(context);
                        widget.onOpenEdit(span);
                      },
                    ),
              ],
              if (!_quality.isEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  '重复与冗余（${_quality.issues.length}）',
                  style: TextStyle(color: preset.mutedTextColor, fontSize: 12),
                ),
                const SizedBox(height: 6),
                for (final issue in _quality.issues.take(
                  kAiReaderSheetMaxVisibleIssues,
                ))
                  _QualityTile(
                    issue: issue,
                    preset: preset,
                    onTap: () {
                      Navigator.pop(context);
                      widget.onOpenQualityIssue(issue);
                    },
                  ),
                if (_quality.issues.length > kAiReaderSheetMaxVisibleIssues)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '还有 ${_quality.issues.length - kAiReaderSheetMaxVisibleIssues} 处未列出',
                      style: TextStyle(
                        color: preset.mutedTextColor,
                        fontSize: 12,
                      ),
                    ),
                  ),
              ],
              if (!_punctuation.isEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  '标点与符号（${_punctuation.issues.length}）',
                  style: TextStyle(color: preset.mutedTextColor, fontSize: 12),
                ),
                const SizedBox(height: 6),
                for (final issue in _punctuation.issues.take(
                  kAiReaderSheetMaxVisibleIssues,
                ))
                  _PunctuationTile(
                    issue: issue,
                    preset: preset,
                    onTap: () {
                      Navigator.pop(context);
                      widget.onOpenPunctuationIssue(issue);
                    },
                  ),
                if (_punctuation.issues.length > kAiReaderSheetMaxVisibleIssues)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '还有 ${_punctuation.issues.length - kAiReaderSheetMaxVisibleIssues} 处未列出',
                      style: TextStyle(
                        color: preset.mutedTextColor,
                        fontSize: 12,
                      ),
                    ),
                  ),
              ],
              if (_hints.isNotEmpty || _hintsLoading) ...[
                const SizedBox(height: 12),
                Text(
                  _hintsLoading ? '读者反馈（读取中…）' : '读者反馈（${_hints.length}）',
                  style: TextStyle(color: preset.mutedTextColor, fontSize: 12),
                ),
                const SizedBox(height: 6),
                for (final hint in _hints)
                  _CommentHintTile(
                    hint: hint,
                    preset: preset,
                    saved: _savedHints.contains(_hintKey(hint)),
                    onTap: () {
                      Navigator.pop(context);
                      widget.onOpenCommentHint?.call(hint);
                    },
                    onSave: widget.onSaveCommentHint == null
                        ? null
                        : () => _saveHint(hint),
                  ),
              ],
              if (_view.composition.blockedEdits.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  '被保护拦截（${_view.composition.blockedEdits.length}）',
                  style: TextStyle(color: preset.mutedTextColor, fontSize: 12),
                ),
                for (final blocked in _view.composition.blockedEdits)
                  _BlockedTile(
                    blocked: blocked,
                    preset: preset,
                    onPreview: () {
                      Navigator.pop(context);
                      widget.onPreviewBlocked(blocked);
                    },
                  ),
              ],
              if (_view.composition.guardDroppedEdits.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  '${_view.composition.guardDroppedEdits.length} 处修改未通过校验，已保留原文',
                  key: const ValueKey('ai_guard_dropped_notice'),
                  style: TextStyle(color: preset.mutedTextColor, fontSize: 12),
                ),
              ],
              if (formal != null && formal.edits.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Text(
                    '本章没有需要修改的地方。',
                    style: TextStyle(
                      color: preset.mutedTextColor,
                      fontSize: 12.5,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ModeRow extends StatelessWidget {
  const _ModeRow({
    required this.mode,
    required this.preset,
    required this.enabled,
    required this.onChanged,
  });

  final AiDisplayMode mode;
  final ReaderThemePreset preset;
  final bool enabled;
  final ValueChanged<AiDisplayMode> onChanged;

  @override
  Widget build(BuildContext context) {
    const labels = {
      AiDisplayMode.original: '原文',
      AiDisplayMode.customOnly: '仅自定义',
      AiDisplayMode.aiOptimized: 'AI 优化',
    };
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: preset.isDark
            ? Colors.white.withValues(alpha: 0.06)
            : Colors.black.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          for (final item in AiDisplayMode.values)
            Expanded(
              child: GestureDetector(
                onTap: enabled ? () => onChanged(item) : null,
                behavior: HitTestBehavior.opaque,
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 9),
                  decoration: BoxDecoration(
                    color: mode == item
                        ? preset.panelColor
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: mode == item
                          ? preset.mutedTextColor.withValues(alpha: 0.25)
                          : Colors.transparent,
                      width: 0.6,
                    ),
                  ),
                  child: Text(
                    labels[item]!,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: mode == item
                          ? preset.textColor
                          : preset.mutedTextColor,
                      fontSize: 12.5,
                      fontWeight: mode == item
                          ? FontWeight.w600
                          : FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _EditTile extends StatelessWidget {
  const _EditTile({
    required this.span,
    required this.preset,
    required this.onTap,
  });
  final AiEditSpan span;
  final ReaderThemePreset preset;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: preset.panelColor,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: preset.isDark
                ? Colors.white.withValues(alpha: 0.10)
                : Colors.black.withValues(alpha: 0.08),
            width: 0.6,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    span.category,
                    style: TextStyle(
                      color: preset.accentColor,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (span.approved)
                  Text(
                    '认可改法',
                    style: TextStyle(
                      color: preset.mutedTextColor,
                      fontSize: 11,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '${span.original} → ${span.replacement.isEmpty ? '（删除）' : span.replacement}',
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: preset.textColor,
                fontSize: 12.5,
                height: 1.4,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 一处重复或冗余。点按后在正文里查找重复的那一句。
class _QualityTile extends StatelessWidget {
  const _QualityTile({
    required this.issue,
    required this.preset,
    required this.onTap,
  });

  final AiTextQualityIssue issue;
  final ReaderThemePreset preset;
  final VoidCallback onTap;

  static const _labels = {
    AiTextQualityKind.duplicateSentence: '重复句',
    AiTextQualityKind.repeatedContent: '重复表达',
    AiTextQualityKind.repeatedParenthetical: '括号重复',
    AiTextQualityKind.redundantSentence: '信息重复',
  };

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: preset.panelColor,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: preset.isDark
                ? Colors.white.withValues(alpha: 0.10)
                : Colors.black.withValues(alpha: 0.08),
            width: 0.6,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${_labels[issue.kind]} · 正文第${issue.paragraphIndex + 1}段',
                    style: TextStyle(
                      color: preset.accentColor,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Text(
                  '在正文中查找',
                  style: TextStyle(color: preset.mutedTextColor, fontSize: 11),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              issue.text,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: preset.textColor,
                fontSize: 12.5,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              issue.crossChapter
                  ? '与上一章第${issue.peerParagraphIndex + 1}段重复'
                  : issue.peerParagraphIndex == issue.paragraphIndex
                  ? '与同段上一句重复'
                  : '与正文第${issue.peerParagraphIndex + 1}段重复',
              style: TextStyle(color: preset.mutedTextColor, fontSize: 11.5),
            ),
          ],
        ),
      ),
    );
  }
}

/// 一处标点或符号问题。点按后在正文里查找那一处。
class _PunctuationTile extends StatelessWidget {
  const _PunctuationTile({
    required this.issue,
    required this.preset,
    required this.onTap,
  });

  final AiPunctuationIssue issue;
  final ReaderThemePreset preset;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final excerpt = issue.text.trim().isNotEmpty
        ? issue.text.trim()
        : issue.context;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: preset.panelColor,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: preset.isDark
                ? Colors.white.withValues(alpha: 0.10)
                : Colors.black.withValues(alpha: 0.08),
            width: 0.6,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${issue.detail} · 正文第${issue.paragraphIndex + 1}段',
                    style: TextStyle(
                      color: preset.accentColor,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Text(
                  '在正文中查找',
                  style: TextStyle(color: preset.mutedTextColor, fontSize: 11),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              excerpt,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: preset.textColor,
                fontSize: 12.5,
                height: 1.4,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 一条读者反馈：读者在评论里引用了正文里的某一段。
///
/// 点按后在正文里查找引用的那一段。校对请求会按授权范围把读者评论作为
/// 参考数据一并发给模型，这里只负责本地定位。
class _CommentHintTile extends StatelessWidget {
  const _CommentHintTile({
    required this.hint,
    required this.preset,
    required this.onTap,
    this.onSave,
    this.saved = false,
  });

  final AiCommentHint hint;
  final ReaderThemePreset preset;
  final VoidCallback onTap;
  final VoidCallback? onSave;
  final bool saved;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: preset.panelColor,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: preset.isDark
                ? Colors.white.withValues(alpha: 0.10)
                : Colors.black.withValues(alpha: 0.08),
            width: 0.6,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '读者反馈 · 正文第${hint.paragraphIndex + 1}段',
                    style: TextStyle(
                      color: preset.accentColor,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (hint.isAuthor) ...[
                  Text(
                    '作者',
                    style: TextStyle(
                      color: preset.mutedTextColor,
                      fontSize: 11,
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                Text(
                  '在正文中查找',
                  style: TextStyle(color: preset.mutedTextColor, fontSize: 11),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '「${hint.quoted}」',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: preset.textColor,
                fontSize: 12.5,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              hint.comment,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: preset.mutedTextColor,
                fontSize: 11.5,
                height: 1.4,
              ),
            ),
            if (onSave != null) ...[
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  key: ValueKey(
                    'ai_comment_hint_save_${hint.paragraphIndex}_${hint.start}'
                    '_${hint.end}_${hint.comment.hashCode}',
                  ),
                  onPressed: saved ? null : onSave,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 30),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(saved ? '已记录' : '记为反馈'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _BlockedTile extends StatelessWidget {
  const _BlockedTile({
    required this.blocked,
    required this.preset,
    required this.onPreview,
  });

  final AiBlockedEdit blocked;
  final ReaderThemePreset preset;
  final VoidCallback onPreview;

  @override
  Widget build(BuildContext context) {
    final span = blocked.span;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: preset.panelColor,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: preset.isDark
              ? Colors.white.withValues(alpha: 0.10)
              : Colors.black.withValues(alpha: 0.08),
          width: 0.6,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  blocked.keepOriginal ? '已锁定原文' : '已锁定认可改法',
                  style: TextStyle(
                    color: preset.mutedTextColor,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              TextButton(
                onPressed: onPreview,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  minimumSize: const Size(0, 30),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('临时预览'),
              ),
            ],
          ),
          Text(
            '原文：${span.original}',
            style: TextStyle(
              color: preset.textColor,
              fontSize: 12.5,
              height: 1.4,
            ),
          ),
          Text(
            'AI 改为：${span.replacement.isEmpty ? '（删除）' : span.replacement}',
            style: TextStyle(
              color: preset.textColor,
              fontSize: 12.5,
              height: 1.4,
            ),
          ),
          if (span.reason.isNotEmpty)
            Text(
              span.reason,
              style: TextStyle(
                color: preset.mutedTextColor,
                fontSize: 11.5,
                height: 1.4,
              ),
            ),
        ],
      ),
    );
  }
}
