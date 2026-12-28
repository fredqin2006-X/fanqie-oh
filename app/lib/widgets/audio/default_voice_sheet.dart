import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../models/audio_extra.dart';
import '../../services/audio_preferences.dart';
import '../../services/audio_tone_catalog.dart';
import '../home/home_design.dart';
import '../home/home_sheet.dart';
import 'voice_option_widgets.dart';

/// Opens the default listening-voice picker as a bottom sheet and returns the
/// chosen preference (a concrete tone or [DefaultVoicePreference.automatic]).
///
/// Selection is saved by the caller after this sheet closes, so a failed
/// SharedPreferences write keeps the previous value and the existing SnackBar
/// stays visible instead of sitting behind the sheet barrier.
Future<DefaultVoicePreference?> showDefaultVoicePicker({
  required BuildContext context,
  DefaultVoicePreference? selected,
}) {
  final initial = selected ?? AudioPreferences.instance.defaultVoice.value;
  final catalog = AudioToneCatalog.instance;
  return showHomeSheet<DefaultVoicePreference>(
    context: context,
    title: '默认音色',
    maxHeightFactor: 0.82,
    useRootNavigator: true,
    contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
    children: [
      ListenableBuilder(
        listenable: catalog.tones,
        builder: (context, _) => DefaultVoicePickerBody(
          selected: initial,
          catalog: catalog.tones.value,
          onSelect: (preference) => Navigator.of(context).pop(preference),
        ),
      ),
    ],
  );
}

/// The picker content inside [HomeSheetFrame].
class DefaultVoicePickerBody extends StatelessWidget {
  final DefaultVoicePreference selected;
  final List<AudioTone> catalog;
  final ValueChanged<DefaultVoicePreference> onSelect;

  const DefaultVoicePickerBody({
    super.key,
    required this.selected,
    required this.catalog,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final selectedId = selected.normalizedToneId;
    final cleaned = <AudioTone>[];
    final seenIds = <String>{};
    for (final tone in catalog) {
      final id = tone.id.trim();
      if (id.isEmpty || id == '0' || !seenIds.add(id)) continue;
      cleaned.add(tone);
    }

    AudioTone? missingSelected;
    if (selectedId.isNotEmpty && !seenIds.contains(selectedId)) {
      final cachedTitle = selected.normalizedTitle;
      missingSelected = AudioTone(
        id: selectedId,
        title: cachedTitle.isEmpty ? '音色 $selectedId' : cachedTitle,
        description: '本地暂无音色详情，不可用时自动回退',
        badge: '已保存',
      );
    }

    final titleCounts = <String, int>{};
    Iterable<AudioTone> allTones() sync* {
      if (missingSelected != null) yield missingSelected;
      yield* cleaned;
    }

    for (final tone in allTones()) {
      final title = _baseTitle(tone);
      titleCounts[title] = (titleCounts[title] ?? 0) + 1;
    }

    final baseTitles = <String, String>{};
    VoiceOption toOption(AudioTone tone) {
      final id = tone.id.trim();
      final base = _baseTitle(tone);
      baseTitles[id] = base;
      final title = (titleCounts[base] ?? 0) > 1 ? '$base（$id）' : base;
      return VoiceOption(
        id: id,
        title: title,
        description: tone.description.trim(),
        badge: tone.badge.trim(),
        isMultiTone: tone.isMultiTone,
      );
    }

    final multi = <VoiceOption>[];
    final single = <VoiceOption>[];
    if (missingSelected != null) single.add(toOption(missingSelected));
    for (final tone in cleaned) {
      final option = toOption(tone);
      if (option.isMultiTone) {
        multi.add(option);
      } else {
        single.add(option);
      }
    }

    void pickTone(VoiceOption option) {
      final id = option.id.trim();
      onSelect(
        DefaultVoicePreference.tone(
          toneId: id,
          title: baseTitles[id] ?? option.title,
        ),
      );
    }

    return Column(
      key: const Key('default_voice_picker'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _AutomaticVoiceCard(
          selected: selected.isAutomatic,
          onTap: () => onSelect(const DefaultVoicePreference.automatic()),
        ),
        const SizedBox(height: 16),
        if (multi.isNotEmpty) ...[
          const _PickerSectionTitle('多角色对话'),
          const SizedBox(height: 8),
          VoiceOptionGrid(
            voices: multi,
            selectedId: selectedId,
            onSelect: pickTone,
            keyPrefix: 'default_voice_option_',
          ),
          const SizedBox(height: 16),
        ],
        if (single.isNotEmpty) ...[
          const _PickerSectionTitle('单人音色'),
          const SizedBox(height: 8),
          VoiceOptionGrid(
            voices: single,
            selectedId: selectedId,
            onSelect: pickTone,
            keyPrefix: 'default_voice_option_',
          ),
          const SizedBox(height: 16),
        ],
        Text(
          '实际播放以当前书籍可用音色为准；所选音色不可用时将自动回退。',
          key: const Key('default_voice_fallback_hint'),
          style: TextStyle(color: palette.muted, fontSize: 12, height: 1.45),
        ),
      ],
    );
  }

  static String _baseTitle(AudioTone tone) {
    final title = tone.title.trim();
    return title.isEmpty ? '音色 ${tone.id.trim()}' : title;
  }
}

class _AutomaticVoiceCard extends StatelessWidget {
  final bool selected;
  final VoidCallback onTap;

  const _AutomaticVoiceCard({required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final accent = HomePalette.accentOf(context);
    const semanticLabel = '自动，跟随当前书籍自动选择可用音色';
    return Semantics(
      key: const Key('default_voice_automatic'),
      button: true,
      selected: selected,
      label: semanticLabel,
      onTap: onTap,
      child: ExcludeSemantics(
        child: HomePressable(
          semanticLabel: semanticLabel,
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: Container(
            constraints: const BoxConstraints(minHeight: 56),
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            decoration: BoxDecoration(
              color: selected ? accent.withValues(alpha: 0.10) : palette.soft,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: selected
                    ? accent.withValues(alpha: 0.55)
                    : Colors.transparent,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  LucideIcons.sparkles,
                  size: 18,
                  color: selected ? palette.accentText : palette.muted,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        '自动',
                        style: TextStyle(
                          color: selected ? palette.accentText : palette.ink,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '跟随当前书籍自动选择可用音色',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: palette.muted, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                if (selected)
                  Icon(LucideIcons.check, size: 16, color: palette.accentText),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PickerSectionTitle extends StatelessWidget {
  final String text;

  const _PickerSectionTitle(this.text);

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Semantics(
      header: true,
      child: Text(
        text,
        style: TextStyle(
          color: palette.ink,
          fontSize: 15,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
