import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../../models/media_item.dart';
import '../../services/download_manager.dart';
import '../home/home_design.dart';
import '../shelf/shelf_cover_image.dart';

/// Card for one grouped work inside the download management screen.
class DownloadTaskCard extends StatelessWidget {
  const DownloadTaskCard({
    super.key,
    required this.task,
    this.busy = false,
    this.onPause,
    this.onResume,
    this.onCancel,
    this.onRetry,
    this.onOpen,
    this.onDismiss,
  });

  final DownloadTaskItem task;
  final bool busy;
  final VoidCallback? onPause;
  final VoidCallback? onResume;
  final VoidCallback? onCancel;
  final VoidCallback? onRetry;
  final VoidCallback? onOpen;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final colors = _statusColors(scheme, palette, task.status);
    final metaParts = <String>[
      task.kindLabel,
      if (task.subtitleMeta != null && task.subtitleMeta!.isNotEmpty)
        task.subtitleMeta!,
    ];

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: DecoratedBox(
        key: ValueKey('download-task-${task.id}'),
        decoration: BoxDecoration(
          color: palette.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: task.status == DownloadTaskStatus.failed
                ? colors.accent.withValues(alpha: palette.eink ? 1 : 0.42)
                : palette.line,
            width: task.status == DownloadTaskStatus.failed ? 0.9 : 0.6,
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _CoverThumb(task: task, palette: palette),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Expanded(
                              child: Text(
                                task.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 15,
                                  height: 1.25,
                                  fontWeight: FontWeight.w600,
                                  color: palette.ink,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            _StatusPill(
                              key: ValueKey('download-task-status-${task.id}'),
                              label: task.statusText,
                              icon: colors.icon,
                              foreground: colors.foreground,
                              background: colors.background,
                              borderColor: colors.border,
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          metaParts.join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.3,
                            color: palette.muted,
                          ),
                        ),
                        const SizedBox(height: 10),
                        _buildProgressSection(palette, colors),
                      ],
                    ),
                  ),
                ],
              ),
              if (task.status == DownloadTaskStatus.failed) ...[
                const SizedBox(height: 10),
                _ErrorBanner(
                  key: ValueKey('download-task-error-${task.id}'),
                  message: task.errorMessage ?? '下载失败，请检查网络后重试',
                  palette: palette,
                  accent: colors.accent,
                  background: colors.background,
                ),
              ] else if (task.status == DownloadTaskStatus.paused &&
                  task.errorMessage != null &&
                  task.errorMessage!.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  task.errorMessage!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: palette.muted),
                ),
              ],
              const SizedBox(height: 12),
              Divider(height: 1, color: palette.line),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: _buildActions(palette, colors),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildProgressSection(HomePalette palette, _TaskStatusColors colors) {
    final percent = task.percent;
    final showBar =
        task.status != DownloadTaskStatus.completed && task.totalUnits > 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showBar) ...[
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              key: ValueKey('download-task-progress-${task.id}'),
              value: task.progress,
              minHeight: 5,
              backgroundColor: palette.soft,
              valueColor: AlwaysStoppedAnimation<Color>(colors.accent),
            ),
          ),
          const SizedBox(height: 6),
        ],
        Row(
          children: [
            if (task.status == DownloadTaskStatus.completed) ...[
              Icon(
                LucideIcons.circle_check,
                size: 14,
                color: colors.foreground,
              ),
              const SizedBox(width: 5),
            ],
            Expanded(
              child: Text(
                task.detailText,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.35,
                  color: task.status == DownloadTaskStatus.completed
                      ? colors.foreground
                      : palette.muted,
                ),
              ),
            ),
            if (showBar && percent != null) ...[
              const SizedBox(width: 8),
              Text(
                '$percent%',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: colors.foreground,
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }

  List<Widget> _buildActions(HomePalette palette, _TaskStatusColors colors) {
    final actions = <Widget>[];
    void addAction(Widget widget) {
      if (actions.isNotEmpty) actions.add(const SizedBox(width: 8));
      actions.add(widget);
    }

    if (task.canCancel && onCancel != null) {
      addAction(
        _ActionButton(
          key: ValueKey('download-task-cancel-${task.id}'),
          label: '取消',
          icon: LucideIcons.x,
          foreground: palette.muted,
          background: Colors.transparent,
          borderColor: Colors.transparent,
          onPressed: busy ? null : onCancel,
        ),
      );
    }
    if (task.canDismiss && onDismiss != null) {
      addAction(
        _ActionButton(
          key: ValueKey('download-task-dismiss-${task.id}'),
          label: task.status == DownloadTaskStatus.failed ? '移除' : '清除',
          foreground: palette.muted,
          background: Colors.transparent,
          borderColor: Colors.transparent,
          onPressed: busy ? null : onDismiss,
        ),
      );
    }
    if (task.canPause && onPause != null) {
      addAction(
        _ActionButton(
          key: ValueKey('download-task-pause-${task.id}'),
          label: '暂停',
          icon: LucideIcons.pause,
          foreground: palette.ink,
          background: palette.soft,
          borderColor: palette.eink ? palette.ink : palette.line,
          onPressed: busy ? null : onPause,
        ),
      );
    }
    if (task.canResume && onResume != null) {
      addAction(
        _ActionButton(
          key: ValueKey('download-task-resume-${task.id}'),
          label: '继续',
          icon: LucideIcons.play,
          foreground: palette.onAccent,
          background: palette.accentFill,
          borderColor: palette.accentFill,
          onPressed: busy ? null : onResume,
        ),
      );
    }
    if (task.canRetry && onRetry != null) {
      addAction(
        _ActionButton(
          key: ValueKey('download-task-retry-${task.id}'),
          label: task.retryLabel,
          icon: LucideIcons.rotate_cw,
          foreground: colors.foreground,
          background: colors.background,
          borderColor: colors.border,
          onPressed: busy ? null : onRetry,
        ),
      );
    }
    if (task.status == DownloadTaskStatus.completed && onOpen != null) {
      addAction(
        _ActionButton(
          key: ValueKey('download-task-open-${task.id}'),
          label: '打开',
          icon: LucideIcons.book_open,
          foreground: palette.ink,
          background: palette.soft,
          borderColor: palette.eink ? palette.ink : palette.line,
          onPressed: busy ? null : onOpen,
        ),
      );
    }
    return actions;
  }
}

class _ActionButton extends StatelessWidget {
  const _ActionButton({
    super.key,
    required this.label,
    required this.foreground,
    required this.background,
    required this.borderColor,
    this.icon,
    this.onPressed,
  });

  final String label;
  final IconData? icon;
  final Color foreground;
  final Color background;
  final Color borderColor;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final disabled = onPressed == null;
    final fg = disabled ? foreground.withValues(alpha: 0.45) : foreground;
    return Material(
      color: background,
      shape: StadiumBorder(
        side: borderColor == Colors.transparent
            ? BorderSide.none
            : BorderSide(color: borderColor, width: 0.8),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPressed,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 13, color: fg),
                const SizedBox(width: 4),
              ],
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.2,
                  fontWeight: FontWeight.w600,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CoverThumb extends StatelessWidget {
  const _CoverThumb({required this.task, required this.palette});

  final DownloadTaskItem task;
  final HomePalette palette;

  @override
  Widget build(BuildContext context) {
    if (task.cover.isNotEmpty) {
      return ShelfCoverImage(
        item: MediaItem(
          id: task.id,
          title: task.title,
          cover: task.cover,
          author: '',
          badge: '',
          ep: '',
          kind: task.kind,
        ),
        width: 46,
        height: 62,
        radius: 7,
      );
    }
    final icon = switch (task.kind) {
      'manga' => LucideIcons.book_image,
      'audio' => LucideIcons.headphones,
      'video' || 'manju' => LucideIcons.clapperboard,
      _ => LucideIcons.book_open,
    };
    return Container(
      width: 46,
      height: 62,
      decoration: BoxDecoration(
        color: palette.soft,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: palette.line, width: 0.6),
      ),
      alignment: Alignment.center,
      child: Icon(icon, size: 20, color: palette.muted),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({
    super.key,
    required this.label,
    required this.icon,
    required this.foreground,
    required this.background,
    required this.borderColor,
  });

  final String label;
  final IconData icon;
  final Color foreground;
  final Color background;
  final Color borderColor;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(
      color: background,
      borderRadius: BorderRadius.circular(999),
      border: Border.all(color: borderColor, width: 0.7),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 11, color: foreground),
        const SizedBox(width: 4),
        Text(
          label,
          style: TextStyle(
            fontSize: 11,
            height: 1.15,
            fontWeight: FontWeight.w600,
            color: foreground,
          ),
        ),
      ],
    ),
  );
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({
    super.key,
    required this.message,
    required this.palette,
    required this.accent,
    required this.background,
  });

  final String message;
  final HomePalette palette;
  final Color accent;
  final Color background;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    decoration: BoxDecoration(
      color: background,
      borderRadius: BorderRadius.circular(10),
      border: Border.all(
        color: accent.withValues(alpha: palette.eink ? 1 : 0.28),
        width: 0.7,
      ),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(LucideIcons.circle_alert, size: 14, color: accent),
        ),
        const SizedBox(width: 7),
        Expanded(
          child: Text(
            '失败原因：$message',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, height: 1.4, color: accent),
          ),
        ),
      ],
    ),
  );
}

class _TaskStatusColors {
  const _TaskStatusColors({
    required this.icon,
    required this.accent,
    required this.foreground,
    required this.background,
    required this.border,
  });

  final IconData icon;
  final Color accent;
  final Color foreground;
  final Color background;
  final Color border;
}

_TaskStatusColors _statusColors(
  ColorScheme scheme,
  HomePalette palette,
  DownloadTaskStatus status,
) {
  if (palette.eink) {
    final icon = switch (status) {
      DownloadTaskStatus.waiting => LucideIcons.clock,
      DownloadTaskStatus.downloading => LucideIcons.download,
      DownloadTaskStatus.paused => LucideIcons.pause,
      DownloadTaskStatus.completed => LucideIcons.circle_check,
      DownloadTaskStatus.failed => LucideIcons.circle_alert,
    };
    return _TaskStatusColors(
      icon: icon,
      accent: Colors.black,
      foreground: Colors.black,
      background: Colors.white,
      border: Colors.black,
    );
  }
  final dark = scheme.brightness == Brightness.dark;
  return switch (status) {
    DownloadTaskStatus.downloading => _TaskStatusColors(
      icon: LucideIcons.download,
      accent: palette.accentFill,
      foreground: palette.accentText,
      background: palette.accentFill.withValues(alpha: dark ? 0.16 : 0.09),
      border: palette.accentFill.withValues(alpha: dark ? 0.36 : 0.22),
    ),
    DownloadTaskStatus.waiting => _TaskStatusColors(
      icon: LucideIcons.clock,
      accent: palette.muted,
      foreground: palette.muted,
      background: palette.soft,
      border: palette.line,
    ),
    DownloadTaskStatus.paused => _TaskStatusColors(
      icon: LucideIcons.pause,
      accent: dark ? const Color(0xFFFBBF24) : const Color(0xFFD97706),
      foreground: dark ? const Color(0xFFFBBF24) : const Color(0xFFB45309),
      background: const Color(0xFFD97706).withValues(alpha: dark ? 0.18 : 0.10),
      border: const Color(0xFFD97706).withValues(alpha: dark ? 0.40 : 0.25),
    ),
    DownloadTaskStatus.completed => _TaskStatusColors(
      icon: LucideIcons.circle_check,
      accent: dark ? const Color(0xFF4ADE80) : const Color(0xFF15803D),
      foreground: dark ? const Color(0xFF4ADE80) : const Color(0xFF15803D),
      background: const Color(0xFF16A34A).withValues(alpha: dark ? 0.18 : 0.10),
      border: const Color(0xFF16A34A).withValues(alpha: dark ? 0.40 : 0.25),
    ),
    DownloadTaskStatus.failed => _TaskStatusColors(
      icon: LucideIcons.circle_alert,
      accent: scheme.error,
      foreground: scheme.error,
      background: scheme.error.withValues(alpha: dark ? 0.18 : 0.08),
      border: scheme.error.withValues(alpha: dark ? 0.42 : 0.26),
    ),
  };
}
