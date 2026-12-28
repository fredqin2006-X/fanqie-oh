// 系统朗读设置页。
//
// Two presentations, one preference model. Classic restores the pre-#291
// `SettingsScaffold` layout from fqapp-backup@f329399 (Material dropdown, plain
// sliders, outlined system-settings button); archive keeps the ported Wenku8
// rev ebcd7f1 surfaces (`ArchiveFeaturePage`, `SettingsPanel`,
// `GlassSettingMenu`, `GlassControls.slider`, `ContentNotice`). Both go through
// `SettingsArchivePage`, whose classic shell hides the back affordance in the
// Windows right pane.

import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../services/audio_floating_routes.dart';
import '../services/linux_platform.dart';
import '../services/system_tts.dart';
import '../services/platform_capabilities.dart';
import '../widgets/app_ui/app_ui_scope.dart';
import '../widgets/audio/tts_live_control_sheet.dart';
import '../widgets/home/home_design.dart';
import '../widgets/settings/settings_adaptive.dart';
import '../widgets/settings/settings_archive_page.dart';
import '../widgets/settings/settings_archive_rows.dart';
import '../widgets/wenku/wenku_ui.dart';
import 'audio_page.dart';

class SystemTtsSettingsPage extends StatefulWidget {
  const SystemTtsSettingsPage({super.key});

  @override
  State<SystemTtsSettingsPage> createState() => _SystemTtsSettingsPageState();
}

class _SystemTtsSettingsPageState extends State<SystemTtsSettingsPage>
    with WidgetsBindingObserver {
  List<SystemTtsEngine> _engines = const [];
  List<SystemTtsVoice> _voices = const [];
  String? _defaultEngine;
  SystemTtsPreferences _prefs = const SystemTtsPreferences();
  bool _loading = true;
  bool _loadingVoices = false;
  bool _saving = false;
  bool _previewing = false;
  String? _error;
  int _generation = 0;

  // Official AudioPlaySettingActivity hides the capsule.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    AudioFloatingRouteScope.configure(context, hidden: true);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_saving) _load();
  }

  Future<void> _load() async {
    if (!supportsSystemTts) return;
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final prefs = await SystemTtsPreferences.load();
      final data = await SystemTts.engines();
      if (!mounted || generation != _generation) return;
      setState(() {
        _prefs = prefs;
        _engines = data.engines;
        _defaultEngine = data.defaultEngine;
        _loading = false;
      });
      unawaited(_loadVoices(prefs.engine, generation));
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _error = SystemTts.errorMessage(e);
      });
    }
  }

  Future<void> _loadVoices(String? engine, int generation) async {
    if (!mounted) return;
    setState(() => _loadingVoices = true);
    final list = await SystemTts.voices(engine: engine);
    if (!mounted || generation != _generation) return;
    setState(() {
      _voices = list;
      _loadingVoices = false;
    });
  }

  /// Persists [prefs] and propagates immediately to any active TTS session.
  /// Returns whether the write landed: a failed write must leave `_prefs`
  /// (and the controlled dropdown) on the committed value.
  Future<bool> _save(
    SystemTtsPreferences prefs, {
    bool reloadVoices = false,
  }) async {
    if (_saving) return false;
    setState(() => _saving = true);
    try {
      await prefs.save();
      if (mounted) {
        setState(() => _prefs = prefs);
        unawaited(AudioPlaybackScope.applySystemTtsPreferences(context, prefs));
        if (reloadVoices) {
          unawaited(_loadVoices(prefs.engine, _generation));
        }
      }
      return true;
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('设置保存失败，请重试')));
      }
      return false;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _pickVoice() async {
    if (_saving) return;
    final chosen = await showSystemTtsVoiceSheet(
      context,
      voices: _voices,
      selectedVoice: _prefs.voice,
      onOpenSystemSettings: _openSettings,
    );
    if (!mounted || chosen == null) return;
    final nextVoice = chosen.isEmpty ? null : chosen;
    if (nextVoice == _prefs.voice) return;
    await _save(_prefs.copyWith(voice: nextVoice));
  }

  Future<void> _preview() async {
    if (_previewing) return;
    setState(() => _previewing = true);
    try {
      await SystemTts.preview(prefs: _prefs);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(SystemTts.errorMessage(e))));
      }
    } finally {
      if (mounted) setState(() => _previewing = false);
    }
  }

  Future<void> _openSettings() async {
    try {
      await SystemTts.openSettings();
    } catch (e) {
      if (mounted) {
        if (isLinuxDesktop && e is PlatformException && e.code == 'TTS_ERROR') {
          await showDialog<void>(
            context: context,
            builder: (context) => AlertDialog(
              title: const Text('语音配置指引'),
              content: Text(SystemTts.errorMessage(e)),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('知道了'),
                ),
              ],
            ),
          );
          return;
        }
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(SystemTts.errorMessage(e))));
      }
    }
  }

  String get _selectedVoiceLabel {
    final voice = _prefs.voice;
    if (voice == null || voice.isEmpty) {
      if (_loadingVoices) return '引擎默认音色（加载中…）';
      return _voices.isEmpty ? '引擎默认音色' : '引擎默认音色（共 ${_voices.length} 个可选）';
    }
    for (final v in _voices) {
      if (v.name == voice) return v.displayLabel;
    }
    return voice;
  }

  @override
  Widget build(BuildContext context) {
    final selectedMissing =
        _prefs.engine != null &&
        !_engines.any((e) => e.package == _prefs.engine);
    final defaultLabel = _engines
        .where((e) => e.package == _defaultEngine)
        .firstOrNull
        ?.label;
    return SettingsArchivePage(
      title: '系统朗读',
      code: 'AUDIO / SYSTEM ENGINES',
      child: !supportsSystemTts
          ? const Center(child: Text(windowsSystemTtsUnavailableMessage))
          : _loading
          ? const Center(child: CircularProgressIndicator())
          : Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: ListView(
                  padding: featurePadding(context),
                  children: [
                    const SettingsHint(
                      '从小说或本地书阅读页点“听书”即可使用。支持已安装的系统 TTS '
                      '引擎（如 Google TTS、MultiTTS）；可在此调节音色、语速与音调。',
                    ),
                    const SizedBox(height: 16),
                    if (_error case final error?)
                      SettingsNotice(
                        icon: CupertinoIcons.wifi_exclamationmark,
                        classicIcon: LucideIcons.circle_alert,
                        title: '无法读取朗读引擎',
                        message: error,
                        actionLabel: '重试',
                        onAction: _load,
                      )
                    else ...[
                      if (_engines.isEmpty) ...[
                        const SettingsNotice(
                          icon: CupertinoIcons.volume_off,
                          classicIcon: LucideIcons.volume_x,
                          title: '没有找到朗读引擎',
                          message: '请先安装并在引擎应用中配置中文语音，以下语速与音调设置可预先保存。',
                        ),
                        const SizedBox(height: 12),
                        Center(
                          child: SettingsAction(
                            label: isLinuxDesktop ? '查看语音配置指引' : '打开系统语音设置',
                            icon: LucideIcons.settings_2,
                            style: SettingsActionStyle.outlined,
                            expand: true,
                            onPressed: _openSettings,
                          ),
                        ),
                        const SizedBox(height: 16),
                      ],
                      SettingsCard(
                        children: [
                          if (selectedMissing)
                            SettingsCardRow(
                              classicPadding: const EdgeInsets.fromLTRB(
                                16,
                                14,
                                16,
                                0,
                              ),
                              child: SettingsHint(
                                '之前选择的引擎已不可用，请重新选择。',
                                emphasis: true,
                              ),
                            ),
                          if (_engines.isNotEmpty)
                            _enginePicker(selectedMissing, defaultLabel),
                          _voicePicker(),
                          _ratePicker(),
                          _pitchPicker(),
                        ],
                      ),
                      const SizedBox(height: 12),
                      const SettingsHint(
                        '语速、音调与音色修改在朗读中立即生效；切换引擎会自动无缝续播当前句。'
                        '朗读定时可在阅读页听书胶囊的「··· → 调速、音调与定时」中随时设置。',
                      ),
                      if (_engines.isNotEmpty) ...[
                        const SizedBox(height: 14),
                        Center(
                          child: SettingsAction(
                            key: const ValueKey('tts-preview-button'),
                            label: _previewing ? '正在试听…' : '试听当前语音效果',
                            icon: LucideIcons.volume_2,
                            style: SettingsActionStyle.outlined,
                            expand: true,
                            onPressed: _previewing ? null : _preview,
                          ),
                        ),
                      ],
                    ],
                    if (_engines.isNotEmpty || _error != null) ...[
                      const SizedBox(height: 14),
                      Center(
                        child: SettingsAction(
                          label: isLinuxDesktop ? '查看语音配置指引' : '打开系统语音设置',
                          icon: LucideIcons.settings_2,
                          style: SettingsActionStyle.outlined,
                          expand: true,
                          onPressed: _openSettings,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
    );
  }

  Widget _enginePicker(bool selectedMissing, String? defaultLabel) {
    final missingEngine = selectedMissing ? _prefs.engine : null;
    final options = <String, String>{
      '': '系统默认${defaultLabel == null ? '' : ' · $defaultLabel'}',
      for (final engine in _engines) engine.package: engine.label,
      ?missingEngine: '已不可用 · $missingEngine',
    };
    if (AppUiScope.isClassic(context)) {
      final selected = options.containsKey(_prefs.engine ?? '')
          ? _prefs.engine ?? ''
          : '';
      return SettingsCardRow(
        classicPadding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: InputDecorator(
          decoration: const InputDecoration(labelText: '朗读引擎'),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              key: const ValueKey('tts-engine-classic'),
              value: selected,
              isExpanded: true,
              items: [
                for (final option in options.entries)
                  DropdownMenuItem(
                    value: option.key,
                    child: Text(option.value, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: _saving
                  ? null
                  : (value) {
                      if (value == null || value == selected) return;
                      unawaited(
                        _save(
                          _prefs.copyWith(
                            engine: value.isEmpty ? null : value,
                            voice: null,
                          ),
                          reloadVoices: true,
                        ),
                      );
                    },
            ),
          ),
        ),
      );
    }
    return GlassSettingMenu<String>(
      icon: CupertinoIcons.waveform,
      label: '朗读引擎',
      value: _prefs.engine ?? '',
      options: options,
      reduceMotion: MediaQuery.disableAnimationsOf(context),
      onChanged: _saving
          ? (_) {}
          : (value) => _save(
              _prefs.copyWith(
                engine: value.isEmpty ? null : value,
                voice: null,
              ),
              reloadVoices: true,
            ),
    );
  }

  Widget _voicePicker() {
    final palette = HomePalette.of(context);
    if (AppUiScope.isClassic(context)) {
      return ListTile(
        key: const ValueKey('tts-voice-picker'),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
        leading: Icon(LucideIcons.audio_lines, size: 18, color: palette.muted),
        title: Text(
          '朗读音色',
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: palette.ink,
          ),
        ),
        subtitle: Text(
          _selectedVoiceLabel,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 13, color: palette.muted),
        ),
        trailing: Icon(
          LucideIcons.chevron_right,
          size: 16,
          color: palette.muted,
        ),
        onTap: _saving ? null : _pickVoice,
      );
    }
    return SettingsActionRow(
      key: const ValueKey('tts-voice-picker'),
      icon: CupertinoIcons.speaker_2,
      classicIcon: LucideIcons.audio_lines,
      title: '朗读音色',
      subtitle: _selectedVoiceLabel,
      enabled: !_saving,
      onPressed: _pickVoice,
    );
  }

  Widget _ratePicker() {
    final rate = _prefs.safeRate;
    if (AppUiScope.isClassic(context)) {
      final palette = HomePalette.of(context);
      return SettingsCardRow(
        classicPadding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '语速 ${rate.toStringAsFixed(1)}×',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: palette.ink,
              ),
            ),
            Slider(
              key: const ValueKey('tts-rate-slider'),
              value: rate,
              min: 0.5,
              max: 3,
              divisions: 25,
              label: '${rate.toStringAsFixed(1)}×',
              onChanged: _saving
                  ? null
                  : (value) => setState(() {
                      _prefs = _prefs.copyWith(rate: value);
                    }),
              onChangeEnd: _saving
                  ? null
                  : (value) => _save(_prefs.copyWith(rate: value)),
            ),
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(
              child: AppText(
                '语速',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            AppText(
              '${rate.toStringAsFixed(1)}×',
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        GlassControls.slider(
          context,
          key: const ValueKey('tts-rate-slider'),
          value: rate,
          min: .5,
          max: 3,
          divisions: 25,
          onChanged: _saving
              ? null
              : (value) => setState(() {
                  _prefs = _prefs.copyWith(rate: value);
                }),
          onChangeEnd: _saving
              ? null
              : (value) => _save(_prefs.copyWith(rate: value)),
        ),
      ],
    );
  }

  Widget _pitchPicker() {
    final pitch = _prefs.safePitch;
    if (AppUiScope.isClassic(context)) {
      final palette = HomePalette.of(context);
      return SettingsCardRow(
        classicPadding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '音调 ${pitch.toStringAsFixed(1)}×',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: palette.ink,
              ),
            ),
            Slider(
              key: const ValueKey('tts-pitch-slider'),
              value: pitch,
              min: 0.5,
              max: 2.0,
              divisions: 15,
              label: '${pitch.toStringAsFixed(1)}×',
              onChanged: _saving
                  ? null
                  : (value) => setState(() {
                      _prefs = _prefs.copyWith(pitch: value);
                    }),
              onChangeEnd: _saving
                  ? null
                  : (value) => _save(_prefs.copyWith(pitch: value)),
            ),
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(
              child: AppText(
                '音调',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            AppText(
              '${pitch.toStringAsFixed(1)}×',
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        GlassControls.slider(
          context,
          key: const ValueKey('tts-pitch-slider'),
          value: pitch,
          min: 0.5,
          max: 2.0,
          divisions: 15,
          onChanged: _saving
              ? null
              : (value) => setState(() {
                  _prefs = _prefs.copyWith(pitch: value);
                }),
          onChangeEnd: _saving
              ? null
              : (value) => _save(_prefs.copyWith(pitch: value)),
        ),
      ],
    );
  }
}
