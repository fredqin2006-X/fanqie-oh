import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../services/audio_playback_choice.dart';
import '../../services/system_tts.dart';
import '../../services/desktop_platform.dart';
import 'desktop_listening_volume_button.dart';
import '../home/home_design.dart';
import 'audio_quick_rows.dart';
import 'audio_sleep_timer.dart';

/// Shared voice selector sheet used by both [SystemTtsSettingsPage] and
/// [showTtsLiveControlSheet]. Prioritizes Chinese local voices and displays a
/// graceful hint when the active TTS engine does not expose a voice list.
Future<String?> showSystemTtsVoiceSheet(
  BuildContext context, {
  required List<SystemTtsVoice> voices,
  required String? selectedVoice,
  VoidCallback? onOpenSystemSettings,
}) async {
  // Returns '' for engine default, non-empty voice name, or null on cancel.
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheetContext) {
      final palette = HomePalette.of(sheetContext);
      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.78,
          ),
          child: Column(
            key: const ValueKey('tts-voice-sheet'),
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        '选择朗读音色',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(sheetContext),
                      icon: const Icon(LucideIcons.x, size: 18),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    ListTile(
                      key: const ValueKey('tts-voice-option-default'),
                      leading: Icon(
                        selectedVoice == null
                            ? LucideIcons.check
                            : LucideIcons.audio_lines,
                        size: 18,
                      ),
                      title: const Text('引擎默认音色'),
                      subtitle: const Text('跟随系统或引擎内选定的默认中文音色'),
                      selected: selectedVoice == null,
                      onTap: () => Navigator.pop(sheetContext, ''),
                    ),
                    if (voices.isEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '当前引擎未返回可选音色列表（部分第三方引擎如 MultiTTS 仅支持在引擎应用内切换音色）。',
                              style: TextStyle(
                                fontSize: 13,
                                color: palette.muted,
                                height: 1.5,
                              ),
                            ),
                            if (onOpenSystemSettings != null) ...[
                              const SizedBox(height: 12),
                              OutlinedButton.icon(
                                onPressed: () {
                                  Navigator.pop(sheetContext);
                                  onOpenSystemSettings();
                                },
                                icon: const Icon(
                                  LucideIcons.settings_2,
                                  size: 15,
                                ),
                                label: const Text('打开系统语音设置'),
                              ),
                            ],
                          ],
                        ),
                      )
                    else
                      for (final voice in voices)
                        ListTile(
                          key: ValueKey('tts-voice-option-${voice.name}'),
                          leading: Icon(
                            selectedVoice == voice.name
                                ? LucideIcons.check
                                : (voice.network
                                      ? LucideIcons.cloud
                                      : LucideIcons.audio_lines),
                            size: 18,
                          ),
                          title: Text(
                            voice.displayLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            voice.locale.isEmpty
                                ? voice.name
                                : '${voice.locale}${voice.isChinese ? ' · 中文优先' : ''}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          selected: selectedVoice == voice.name,
                          onTap: () => Navigator.pop(sheetContext, voice.name),
                        ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// Live in-reader control sheet for an active [SystemTtsPlayback] session:
/// mid-narration speed, pitch, voice selection, and sleep timer countdown.
Future<void> showTtsLiveControlSheet(
  BuildContext context,
  SystemTtsPlayback tts,
) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheetContext) => _TtsLiveControlSheet(tts: tts),
  );
}

class _TtsLiveControlSheet extends StatefulWidget {
  const _TtsLiveControlSheet({required this.tts});
  final SystemTtsPlayback tts;

  @override
  State<_TtsLiveControlSheet> createState() => _TtsLiveControlSheetState();
}

class _TtsLiveControlSheetState extends State<_TtsLiveControlSheet> {
  static const _ratePresets = <double>[0.8, 1.0, 1.2, 1.5, 2.0];
  static const _timerPresets =
      <({String key, String label, SleepTimerChoice choice})>[
        (key: 'off', label: '关闭', choice: SleepTimerChoice.off()),
        (
          key: 'chapter',
          label: '听完本章',
          choice: SleepTimerChoice.endOfChapter(),
        ),
        (key: '15', label: '15 分钟', choice: SleepTimerChoice.minutes(15)),
        (key: '30', label: '30 分钟', choice: SleepTimerChoice.minutes(30)),
        (key: '60', label: '60 分钟', choice: SleepTimerChoice.minutes(60)),
      ];

  List<SystemTtsVoice> _voices = const [];
  bool _loadingVoices = true;
  double? _draggingRate;
  double? _draggingPitch;

  @override
  void initState() {
    super.initState();
    unawaited(_loadVoices());
  }

  Future<void> _loadVoices() async {
    final list = await SystemTts.voices(engine: widget.tts.engine);
    if (!mounted) return;
    setState(() {
      _voices = list;
      _loadingVoices = false;
    });
  }

  Future<void> _pickVoice() async {
    final chosen = await showSystemTtsVoiceSheet(
      context,
      voices: _voices,
      selectedVoice: widget.tts.voice,
      onOpenSystemSettings: () => unawaited(SystemTts.openSettings()),
    );
    if (!mounted || chosen == null) return;
    await widget.tts.setLiveVoice(chosen.isEmpty ? null : chosen);
  }

  String _voiceLabel(String? currentVoice) {
    if (currentVoice == null || currentVoice.isEmpty) return '引擎默认音色';
    for (final v in _voices) {
      if (v.name == currentVoice) return v.displayLabel;
    }
    return currentVoice;
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.86,
        ),
        child: ListenableBuilder(
          listenable: widget.tts,
          builder: (context, _) {
            final tts = widget.tts;
            final rate = _draggingRate ?? tts.rate;
            final pitch = _draggingPitch ?? tts.pitch;
            final timerText = sleepTimerLabel(
              chapters: tts.sleepChoice.chapters,
              remaining: tts.sleepRemaining,
            );
            return SingleChildScrollView(
              key: const ValueKey('tts-live-control-sheet'),
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '系统朗读控制',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (isMediaDesktop)
                        DesktopListeningVolumeButton(
                          apply: tts.applyListeningVolume,
                        ),
                      IconButton(
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(LucideIcons.x, size: 18),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '朗读语速（即时生效）',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      Text(
                        '${rate.toStringAsFixed(1)}×',
                        key: const ValueKey('tts-live-rate-value'),
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: HomePalette.accentOf(context),
                        ),
                      ),
                    ],
                  ),
                  Slider(
                    key: const ValueKey('tts-live-rate-slider'),
                    value: rate.clamp(0.5, 3.0),
                    min: 0.5,
                    max: 3.0,
                    divisions: 25,
                    label: '${rate.toStringAsFixed(1)}×',
                    onChanged: (v) => setState(() => _draggingRate = v),
                    onChangeEnd: (v) {
                      setState(() => _draggingRate = null);
                      unawaited(tts.setLiveRate(v));
                    },
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      for (final preset in _ratePresets)
                        ChoiceChip(
                          key: ValueKey('tts-live-rate-$preset'),
                          label: Text('${preset.toStringAsFixed(1)}×'),
                          selected: (rate - preset).abs() < 0.05,
                          onSelected: (_) => unawaited(tts.setLiveRate(preset)),
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '朗读音调',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      Text(
                        '${pitch.toStringAsFixed(1)}×',
                        key: const ValueKey('tts-live-pitch-value'),
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: HomePalette.accentOf(context),
                        ),
                      ),
                    ],
                  ),
                  Slider(
                    key: const ValueKey('tts-live-pitch-slider'),
                    value: pitch.clamp(0.5, 2.0),
                    min: 0.5,
                    max: 2.0,
                    divisions: 15,
                    label: '${pitch.toStringAsFixed(1)}×',
                    onChanged: (v) => setState(() => _draggingPitch = v),
                    onChangeEnd: (v) {
                      setState(() => _draggingPitch = null);
                      unawaited(tts.setLivePitch(v));
                    },
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '定时关闭',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      Text(
                        timerText,
                        key: const ValueKey('tts-live-timer-label'),
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: tts.hasSleepTimer
                              ? HomePalette.accentOf(context)
                              : palette.muted,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      for (final item in _timerPresets)
                        ChoiceChip(
                          key: ValueKey('tts-timer-${item.key}'),
                          label: Text(item.label),
                          selected: tts.sleepChoice == item.choice,
                          onSelected: (_) => tts.setSleepTimer(item.choice),
                        ),
                      for (final chapters in [true, false])
                        ChoiceChip(
                          key: ValueKey(
                            chapters
                                ? 'tts-timer-chapters'
                                : 'tts-timer-minutes',
                          ),
                          label: Text(chapters ? '自定义章数' : '自定义时长'),
                          selected: chapters
                              ? (tts.sleepChoice.chapters ?? 0) > 1
                              : tts.sleepChoice.minutes != null &&
                                    !_timerPresets.any(
                                      (item) => item.choice == tts.sleepChoice,
                                    ),
                          onSelected: (_) async {
                            final choice = await showCustomSleepTimer(
                              context,
                              chapters: chapters,
                              current: tts.sleepChoice,
                            );
                            if (mounted && choice != null) {
                              tts.setSleepTimer(choice);
                            }
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  const Divider(height: 1),
                  ListTile(
                    key: const ValueKey('tts-live-voice-row'),
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(LucideIcons.audio_lines, size: 20),
                    title: const Text('朗读音色'),
                    subtitle: Text(
                      _loadingVoices ? '正在读取引擎音色…' : _voiceLabel(tts.voice),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: const Icon(LucideIcons.chevron_right, size: 16),
                    onTap: _pickVoice,
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
