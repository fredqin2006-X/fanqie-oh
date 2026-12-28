import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../home/home_design.dart';
import '../home/home_sheet.dart';
import 'voice_option_widgets.dart';

export 'voice_option_widgets.dart' show VoiceOption;

enum VoiceDiscoveryState { loading, failed, ready }

/// 声音设置 panel mirroring the official client: 真人讲书 rows, then a
/// two-column 智能朗读 grid.
///
/// The official panel also has an 离线朗读 grid with download affordances.
/// It was never rendered here (the download affordance is a stub telling the
/// user to download in the official client), so the unreachable offline
/// parameter chain was removed rather than half-kept; playinfo rejects
/// offline tone ids outright and the selection filter still excludes them.
class VoiceSettingsSheet extends StatelessWidget {
  final String selectedId;
  final List<VoiceOption> narrators;
  final List<VoiceOption> online;
  final ValueChanged<VoiceOption> onSelect;
  final VoiceDiscoveryState discoveryState;
  final VoidCallback? onRetry;

  /// 顶部的灰色说明，只在特定入口（阅读页胶囊）传；听书页不传。
  final String? notice;

  const VoiceSettingsSheet({
    super.key,
    required this.selectedId,
    this.narrators = const [],
    this.online = const [],
    required this.onSelect,
    this.discoveryState = VoiceDiscoveryState.ready,
    this.onRetry,
    this.notice,
  });

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final noticeText = notice;
    return HomeSheetFrame(
      key: const Key('voice_settings_surface'),
      closeKey: const Key('voice_settings_close'),
      title: '声音设置',
      contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      children: [
        if (discoveryState == VoiceDiscoveryState.loading)
          Padding(
            key: const Key('voice_discovery_loading'),
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              children: [
                const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 10),
                Text('正在加载声音…', style: TextStyle(color: palette.muted)),
              ],
            ),
          ),
        if (discoveryState == VoiceDiscoveryState.failed)
          Padding(
            key: const Key('voice_discovery_failed'),
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '声音加载失败，暂时无法确认全部可用声音',
                    style: TextStyle(color: palette.muted, fontSize: 13),
                  ),
                ),
                TextButton(
                  key: const Key('voice_discovery_retry'),
                  onPressed: onRetry,
                  child: const Text('重试'),
                ),
              ],
            ),
          ),
        if (discoveryState == VoiceDiscoveryState.ready &&
            narrators.isEmpty &&
            online.isEmpty)
          Padding(
            key: const Key('voice_discovery_empty'),
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text('暂无可选声音', style: TextStyle(color: palette.muted)),
          ),
        // 只在阅读页胶囊进来时出现：把「切真人讲书会停止跟随」说在前面。
        // 水平内边距交给 HomeSheetFrame 的 contentPadding（已是 16）。
        if (noticeText != null)
          Padding(
            padding: const EdgeInsets.only(top: 6, bottom: 12),
            child: Text(
              noticeText,
              key: const Key('voice_settings_notice'),
              style: TextStyle(
                color: palette.ink.withValues(alpha: 0.62),
                fontSize: 12,
                height: 1.45,
              ),
            ),
          ),
        if (narrators.isNotEmpty) ...[
          const _SectionTitle('真人讲书'),
          const SizedBox(height: 12),
          for (final voice in narrators) ...[
            _NarratorRow(
              voice: voice,
              selected: voice.id == selectedId,
              onTap: () => onSelect(voice),
            ),
            const SizedBox(height: 10),
          ],
          const SizedBox(height: 10),
        ],
        if (online.isNotEmpty) ...[
          const _SectionTitle('智能朗读'),
          const SizedBox(height: 12),
          VoiceOptionGrid(
            voices: online,
            selectedId: selectedId,
            onSelect: onSelect,
          ),
          const SizedBox(height: 22),
        ],
      ],
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String text;

  const _SectionTitle(this.text);

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Text(
      text,
      style: TextStyle(
        color: palette.ink,
        fontSize: 16,
        fontWeight: FontWeight.w700,
      ),
    );
  }
}

class _NarratorRow extends StatelessWidget {
  final VoiceOption voice;
  final bool selected;
  final VoidCallback onTap;

  const _NarratorRow({
    required this.voice,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return HomePressable(
      key: ValueKey('voice_option_${voice.id}'),
      semanticLabel: voice.title,
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        height: 48,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: selected
              ? HomePalette.accentOf(context).withValues(alpha: 0.10)
              : palette.soft,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected
                ? HomePalette.accentOf(context).withValues(alpha: 0.55)
                : Colors.transparent,
          ),
        ),
        alignment: Alignment.centerLeft,
        child: Row(
          children: [
            Expanded(
              child: Text(
                voice.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: selected ? palette.accentText : palette.ink,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (selected)
              Icon(LucideIcons.check, size: 16, color: palette.accentText),
          ],
        ),
      ),
    );
  }
}
