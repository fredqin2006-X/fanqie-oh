import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/playback_issue.dart';
import '../../services/player_failure_report.dart';
import 'player_toast.dart';

class PlayerErrorFeedback extends StatelessWidget {
  final PlaybackIssue issue;
  final PlayerFailureReport? report;
  final VoidCallback? onRetry;

  const PlayerErrorFeedback({
    super.key,
    required this.issue,
    this.report,
    this.onRetry,
  });

  Future<void> _copy(BuildContext context) async {
    final failure = report;
    if (failure == null) return;
    try {
      final text = await failure.text();
      await Clipboard.setData(ClipboardData(text: text));
      if (context.mounted) PlayerToast.show(context, '已复制诊断，请粘贴到问题反馈中');
    } on PlatformException {
      if (context.mounted) PlayerToast.show(context, '复制失败，请重试');
    }
  }

  @override
  Widget build(BuildContext context) => _FeedbackCard(
    title: issue.titleFor(
      errorCode: report?.errorCode,
      duringPlayback: report?.duringPlayback ?? false,
    ),
    message: issue.messageFor(
      errorCode: report?.errorCode,
      duringPlayback: report?.duringPlayback ?? false,
    ),
    leading: const Icon(Icons.error_outline, color: Colors.white70, size: 24),
    onRetry: onRetry,
    detail: report == null
        ? null
        : '诊断：${report!.summary}\n第 ${report!.episode} 集 · ${report!.version}',
    onCopy: report == null ? null : () => unawaited(_copy(context)),
  );
}

/// A single foreground wait across address lookup, native creation and the
/// first frame. The page keys this by load attempt and removes it when ready.
/// Later buffering mounts a new instance while the existing texture stays put.
class PlayerLoadingFeedback extends StatefulWidget {
  final String? label;
  final VoidCallback onRetry;

  const PlayerLoadingFeedback({super.key, this.label, required this.onRetry});

  @override
  State<PlayerLoadingFeedback> createState() => _PlayerLoadingFeedbackState();
}

class _PlayerLoadingFeedbackState extends State<PlayerLoadingFeedback>
    with WidgetsBindingObserver {
  Timer? _timer;
  bool _slow = false;

  bool get _foreground {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null || state == AppLifecycleState.resumed;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _startTimer();
  }

  void _startTimer() {
    _timer?.cancel();
    if (!_foreground) return;
    _timer = Timer(const Duration(seconds: 8), () {
      if (mounted && _foreground) setState(() => _slow = true);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _timer?.cancel();
    if (_slow) setState(() => _slow = false);
    if (state == AppLifecycleState.resumed) _startTimer();
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const progress = SizedBox.square(
      dimension: 24,
      child: CircularProgressIndicator(color: Colors.white70, strokeWidth: 2),
    );
    if (_slow) {
      return _FeedbackCard(
        title: widget.label == null ? '缓冲较慢' : '加载较慢',
        message: '网络或视频响应较慢，可以继续等待，或检查网络后重试。',
        leading: progress,
        onRetry: widget.onRetry,
      );
    }
    return IgnorePointer(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              progress,
              if (widget.label != null) ...[
                const SizedBox(height: 16),
                Text(
                  widget.label!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white70, fontSize: 14),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _FeedbackCard extends StatelessWidget {
  final String title;
  final String message;
  final Widget leading;
  final VoidCallback? onRetry;
  final String? detail;
  final VoidCallback? onCopy;

  const _FeedbackCard({
    required this.title,
    required this.message,
    required this.leading,
    this.onRetry,
    this.detail,
    this.onCopy,
  });

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final retryButton = onRetry == null
          ? null
          : OutlinedButton(
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.white,
                side: const BorderSide(color: Colors.white54),
              ),
              onPressed: onRetry,
              child: const Text('重试'),
            );
      final actions = [
        ?retryButton,
        if (onCopy != null)
          TextButton(
            style: TextButton.styleFrom(foregroundColor: Colors.white),
            onPressed: onCopy,
            child: const Text('复制诊断'),
          ),
      ];
      // An expanded description panel can leave only a narrow video strip.
      // Keep the action reachable without overflowing or enlarging the video.
      if (constraints.maxWidth < 140 || constraints.maxHeight < 96) {
        return Center(
          child: Tooltip(
            message: '$title\n$message${detail == null ? '' : '\n$detail'}',
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: actions.isEmpty
                  ? Text(title, style: const TextStyle(color: Colors.white70))
                  : Row(mainAxisSize: MainAxisSize.min, children: actions),
            ),
          ),
        );
      }
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 320),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: const Color(0xCC16161A),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        leading,
                        const SizedBox(width: 10),
                        Flexible(
                          child: Text(
                            title,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      message,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 13,
                      ),
                    ),
                    if (detail != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        detail!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                          height: 1.5,
                        ),
                      ),
                    ],
                    if (actions.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        alignment: WrapAlignment.center,
                        spacing: 8,
                        children: actions,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
