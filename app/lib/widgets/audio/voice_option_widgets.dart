import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../home/home_design.dart';

/// One selectable entry in a voice picker (player 声音设置 and default voice).
class VoiceOption {
  const VoiceOption({
    required this.id,
    required this.title,
    this.description = '',
    this.badge = '',
    this.isMultiTone = false,
  });

  final String id;
  final String title;
  final String description;
  final String badge;
  final bool isMultiTone;
}

/// Two-column voice grid shared by the player's 声音设置 sheet and the
/// settings default-voice picker.
///
/// Cards keep a minimum height instead of a fixed one so large text scales can
/// grow; when a column would be too narrow for enlarged copy the grid falls
/// back to one column.
class VoiceOptionGrid extends StatelessWidget {
  final List<VoiceOption> voices;
  final String selectedId;
  final ValueChanged<VoiceOption> onSelect;

  /// Prefix for each card's key: `${keyPrefix}${voice.id}`.
  final String keyPrefix;

  const VoiceOptionGrid({
    super.key,
    required this.voices,
    required this.selectedId,
    required this.onSelect,
    this.keyPrefix = 'voice_option_',
  });

  @override
  Widget build(BuildContext context) {
    if (voices.isEmpty) return const SizedBox.shrink();
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return LayoutBuilder(
      builder: (context, constraints) {
        final halfWidth = (constraints.maxWidth - 12) / 2;
        final singleColumn = halfWidth < 140 * scale;
        if (singleColumn) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var index = 0; index < voices.length; index++) ...[
                if (index > 0) const SizedBox(height: 12),
                VoiceOptionCard(
                  key: ValueKey('$keyPrefix${voices[index].id}'),
                  voice: voices[index],
                  selected: voices[index].id == selectedId,
                  onSelect: onSelect,
                ),
              ],
            ],
          );
        }
        final rows = <Widget>[];
        for (var index = 0; index < voices.length; index += 2) {
          rows.add(
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: VoiceOptionCard(
                    key: ValueKey('$keyPrefix${voices[index].id}'),
                    voice: voices[index],
                    selected: voices[index].id == selectedId,
                    onSelect: onSelect,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: index + 1 < voices.length
                      ? VoiceOptionCard(
                          key: ValueKey('$keyPrefix${voices[index + 1].id}'),
                          voice: voices[index + 1],
                          selected: voices[index + 1].id == selectedId,
                          onSelect: onSelect,
                        )
                      : const SizedBox(),
                ),
              ],
            ),
          );
          if (index + 2 < voices.length) rows.add(const SizedBox(height: 12));
        }
        return Column(children: rows);
      },
    );
  }
}

class VoiceOptionCard extends StatelessWidget {
  final VoiceOption voice;
  final bool selected;
  final ValueChanged<VoiceOption> onSelect;

  const VoiceOptionCard({
    super.key,
    required this.voice,
    required this.selected,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final accent = HomePalette.accentOf(context);
    final description = voice.description.trim();
    final badge = voice.badge.trim();
    final semanticLabel = [
      voice.title,
      if (description.isNotEmpty) description,
      if (badge.isNotEmpty) badge,
    ].join('，');
    return Semantics(
      button: true,
      selected: selected,
      label: semanticLabel,
      onTap: () => onSelect(voice),
      child: ExcludeSemantics(
        child: HomePressable(
          semanticLabel: semanticLabel,
          onTap: () => onSelect(voice),
          borderRadius: BorderRadius.circular(8),
          child: Container(
            constraints: const BoxConstraints(minHeight: 64),
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: selected ? accent.withValues(alpha: 0.10) : palette.soft,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: selected
                    ? accent.withValues(alpha: 0.55)
                    : Colors.transparent,
              ),
            ),
            child: Stack(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    voice.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: selected
                                          ? palette.accentText
                                          : palette.ink,
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                if (voice.isMultiTone) ...[
                                  const SizedBox(width: 4),
                                  Icon(
                                    LucideIcons.audio_lines,
                                    size: 14,
                                    color: selected
                                        ? palette.accentText
                                        : palette.muted,
                                  ),
                                ],
                              ],
                            ),
                            if (description.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                description,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: palette.muted,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (selected)
                        Icon(
                          LucideIcons.check,
                          size: 16,
                          color: palette.accentText,
                        ),
                    ],
                  ),
                ),
                if (badge.isNotEmpty)
                  Positioned(
                    top: 0,
                    right: 0,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.12),
                        borderRadius: const BorderRadius.only(
                          topRight: Radius.circular(8),
                          bottomLeft: Radius.circular(6),
                        ),
                      ),
                      child: Text(
                        badge,
                        style: TextStyle(
                          color: palette.accentText,
                          fontSize: 9,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
