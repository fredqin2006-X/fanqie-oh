import 'dart:async';

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../../services/failover_backend_transport.dart';
import '../../services/vps_backend_transport.dart';
import '../../services/vps_fallback_preferences.dart';
import '../home/home_design.dart';
import '../wenku/wenku_ui.dart';
import 'settings_adaptive.dart';
import 'settings_archive_rows.dart';
import 'settings_widgets.dart';

/// The selected routing policy and the active route can differ during failover.
class BackendRouteCard extends StatefulWidget {
  const BackendRouteCard({
    super.key,
    required this.transport,
    required this.ensureLocal,
    required this.busy,
    this.openConfig = false,
  });

  final FailoverBackendTransport transport;
  final Future<void> Function() ensureLocal;
  final bool busy;
  final bool openConfig;

  @override
  State<BackendRouteCard> createState() => _BackendRouteCardState();
}

class _BackendRouteCardState extends State<BackendRouteCard> {
  final _prefs = VpsFallbackPreferences.instance;
  bool _hydrated = false;
  bool _saving = false;
  Future<VpsHealthProbeResult>? _probe;

  @override
  void initState() {
    super.initState();
    _prefs.config.addListener(_invalidate);
    _prefs.customSecret.addListener(_invalidate);
    unawaited(_load());
  }

  Future<void> _load() async {
    await _prefs.ensureLoaded();
    if (!mounted) return;
    setState(() => _hydrated = true);
    // A popped page stays mounted during its exit transition.
    if (widget.openConfig && ModalRoute.of(context)?.isCurrent == true) {
      await _editConfig();
    }
  }

  void _invalidate() => setState(() => _probe = null);

  @override
  void dispose() {
    _prefs.config.removeListener(_invalidate);
    _prefs.customSecret.removeListener(_invalidate);
    super.dispose();
  }

  bool get _enabled => _hydrated && !_saving && !widget.busy;

  void _notify(String text) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _selectMode(BackendRouteMode mode) async {
    final current = _prefs.config.value;
    if (!_enabled || current.mode == mode) return;
    final needsRemote =
        mode == BackendRouteMode.vpsOnly ||
        (mode == BackendRouteMode.auto &&
            !VpsFallbackConfig.isDefaultOrigin(current.serverUrl));
    if (needsRemote && !_prefs.isVpsReady) {
      await _editConfig(requestedMode: mode);
      return;
    }
    setState(() => _saving = true);
    try {
      await _prefs.save(current.copyWith(mode: mode));
      if (mounted && mode != BackendRouteMode.vpsOnly) {
        await widget.ensureLocal();
      }
    } catch (error) {
      if (mounted) _notify('切换线路模式失败：$error');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _editConfig({BackendRouteMode? requestedMode}) async {
    if (!_enabled) return;
    final change = await showModalBottomSheet<_ConfigChange>(
      context: context,
      isScrollControlled: true,
      showDragHandle: false,
      useSafeArea: true,
      backgroundColor: HomePalette.of(context).surface,
      constraints: const BoxConstraints(maxWidth: 600),
      builder: (_) => _VpsConfigSheet(
        vps: widget.transport.vpsTransport,
        requestedMode: requestedMode,
      ),
    );
    if (!mounted || change == null) return;
    _invalidate();
    if (change == _ConfigChange.reset) {
      _notify('已恢复默认地址与自动切换模式');
      await widget.ensureLocal();
    } else {
      _notify(
        requestedMode == null
            ? '已保存并应用远程线路配置'
            : '配置已保存，可选择「${requestedMode.shortLabel}」',
      );
    }
  }

  String _hint(BackendRouteSnapshot route) {
    if (route.mode == BackendRouteMode.localOnly) {
      return '仅使用本地核心，失败时不切换到远程线路。';
    }
    if (route.mode == BackendRouteMode.vpsOnly) {
      return '常规请求走远程线路，番茄账号同步仍走本地核心。';
    }
    if (!_hydrated) return '正在读取线路配置…';
    if (!_prefs.isVpsReady) return '配置远程线路后，本地请求失败时可自动切换。';
    if (route.activeRoute == ActiveBackendRoute.vps) {
      if (route.halfOpenProbing) return '正在尝试恢复本地线路…';
      return '切换 ${_prefs.config.value.recoveryIntervalSeconds} 秒后，下次符合条件的请求会尝试恢复本地线路。';
    }
    return '本地优先，连续失败 ${route.failureThreshold} 次后尝试切换到远程线路。';
  }

  @override
  Widget build(
    BuildContext context,
  ) => ValueListenableBuilder<BackendRouteSnapshot>(
    valueListenable: widget.transport.state,
    builder: (context, route, _) {
      final palette = HomePalette.of(context);
      final remote = route.activeRoute == ActiveBackendRoute.vps;
      final fallback = remote && route.mode == BackendRouteMode.auto;
      final label = fallback
          ? '已自动切换到远程线路'
          : remote
          ? '当前使用远程线路'
          : '当前使用本地核心';
      final warning = palette.eink
          ? palette.ink
          : palette.dark
          ? const Color(0xFFFFC46C)
          : const Color(0xFFA96210);
      return SettingsCard(
        children: [
          SettingsCardRow(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      key: const ValueKey('vps-route-status-dot'),
                      width: 9,
                      height: 9,
                      decoration: BoxDecoration(
                        color: fallback
                            ? warning
                            : backendSuccessColor(palette),
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: AppText(
                        label,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: palette.ink,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _RouteModes(
                  selected: route.mode,
                  onSelected: _enabled ? _selectMode : null,
                ),
                const SizedBox(height: 9),
                SettingsHint(_hint(route)),
                if (fallback || route.consecutiveLocalFailures > 0)
                  Container(
                    margin: const EdgeInsets.only(top: 10),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: palette.eink
                          ? palette.surface
                          : warning.withValues(alpha: .08),
                      border: palette.eink
                          ? Border.all(color: palette.ink)
                          : null,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        AppText(
                          [
                            if (route.lastSwitchAt case final time?
                                when fallback)
                              TimeOfDay.fromDateTime(time).format(context),
                            if (route.consecutiveLocalFailures > 0)
                              '本地连续失败 ${route.consecutiveLocalFailures}/${route.failureThreshold} 次',
                            ?route.lastFailureReason,
                          ].join(' · '),
                          style: TextStyle(color: warning, fontSize: 13),
                        ),
                        if (fallback)
                          SettingsAction(
                            key: const ValueKey('vps-switch-local-button'),
                            label: '立即切回本地',
                            compact: true,
                            onPressed: _enabled ? widget.ensureLocal : null,
                          ),
                      ],
                    ),
                  ),
                Divider(height: 24, color: palette.line),
                _vpsRow(palette),
              ],
            ),
          ),
        ],
      );
    },
  );

  Widget _vpsRow(HomePalette palette) => FutureBuilder<VpsHealthProbeResult>(
    future: _probe,
    builder: (context, snapshot) {
      final testing = snapshot.connectionState == ConnectionState.waiting;
      final result = snapshot.connectionState == ConnectionState.done
          ? snapshot.data
          : null;
      final status = !_hydrated
          ? '正在加载…'
          : !_prefs.isVpsReady
          ? '待配置'
          : testing
          ? '正在测试…'
          : result == null
          ? '已配置 · 未测试'
          : result.isHealthy
          ? '已配置 · 测试通过'
          : '已配置 · 测试失败';
      final editor = InkWell(
        key: const ValueKey('vps-config-open'),
        onTap: _enabled ? _editConfig : null,
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: [
              Icon(LucideIcons.cloud, size: 20, color: palette.muted),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const AppText(
                      '远程线路配置',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    SettingsHint(status, fontSize: 12),
                  ],
                ),
              ),
              Icon(LucideIcons.chevron_right, size: 16, color: palette.muted),
            ],
          ),
        ),
      );
      if (_hydrated && !_prefs.isVpsReady) return editor;
      final test = SettingsAction(
        key: const ValueKey('vps-probe-button'),
        label: '测试连接',
        style: SettingsActionStyle.outlined,
        onPressed: _enabled && !testing
            ? () => setState(() {
                _probe = widget.transport.vpsTransport.probeHealth();
              })
            : null,
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              // Leave enough room for the configuration title and its status.
              final minWidth =
                  108 + MediaQuery.textScalerOf(context).scale(15) * 11;
              if (constraints.maxWidth < minWidth) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [editor, const SizedBox(height: 8), test],
                );
              }
              return Row(
                children: [
                  Expanded(child: editor),
                  const SizedBox(width: 10),
                  test,
                ],
              );
            },
          ),
          if (result != null) _ProbeFeedback(result),
        ],
      );
    },
  );
}

Color backendSuccessColor(HomePalette palette) => palette.eink
    ? palette.ink
    : palette.dark
    ? const Color(0xFF6EE7A0)
    : const Color(0xFF1B7A3D);

class _ProbeFeedback extends StatelessWidget {
  const _ProbeFeedback(this.result);
  final VpsHealthProbeResult result;
  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Semantics(
        liveRegion: true,
        child: AppText(
          result.summary,
          key: const ValueKey('vps-probe-result'),
          style: TextStyle(
            fontSize: 13,
            height: 1.5,
            color: result.isHealthy
                ? backendSuccessColor(palette)
                : palette.eink
                ? palette.ink
                : Theme.of(context).colorScheme.error,
          ),
        ),
      ),
    );
  }
}

class _RouteModes extends StatelessWidget {
  const _RouteModes({required this.selected, required this.onSelected});
  final BackendRouteMode selected;
  final ValueChanged<BackendRouteMode>? onSelected;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final largeText = MediaQuery.textScalerOf(context).scale(14) > 18;
    return Container(
      key: const ValueKey('vps-mode-badge'),
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: palette.eink ? palette.surface : palette.soft,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: palette.line),
      ),
      child: Row(
        children: [
          for (final mode in BackendRouteMode.values)
            Expanded(
              child: Semantics(
                selected: selected == mode,
                button: true,
                inMutuallyExclusiveGroup: true,
                child: InkWell(
                  key: switch (mode) {
                    BackendRouteMode.auto => const ValueKey('vps-mode-auto'),
                    BackendRouteMode.localOnly => const ValueKey(
                      'vps-mode-local',
                    ),
                    BackendRouteMode.vpsOnly => const ValueKey('vps-mode-vps'),
                  },
                  onTap: onSelected == null ? null : () => onSelected!(mode),
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                    alignment: Alignment.center,
                    constraints: const BoxConstraints(minHeight: 40),
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    decoration: BoxDecoration(
                      color: selected != mode
                          ? null
                          : palette.eink
                          ? palette.ink
                          : palette.surface,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: AppText(
                      mode == BackendRouteMode.auto && !largeText
                          ? '自动切换'
                          : mode.shortLabel,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: selected != mode
                            ? palette.muted
                            : palette.eink
                            ? palette.surface
                            : palette.accentText,
                      ),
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

enum _ConfigChange { saved, reset }

const _noBuiltInKey = '当前构建未包含内置密钥，请安装预览版或正式版，或填写有效的 HMAC 密钥。';

/// The editor owns its draft. Dismissing it cannot change the active route
/// or feed an unsaved URL/secret into the main card's connectivity test.
class _VpsConfigSheet extends StatefulWidget {
  const _VpsConfigSheet({required this.vps, required this.requestedMode});
  final VpsBackendTransport vps;
  final BackendRouteMode? requestedMode;
  @override
  State<_VpsConfigSheet> createState() => _VpsConfigSheetState();
}

class _VpsConfigSheetState extends State<_VpsConfigSheet> {
  final _prefs = VpsFallbackPreferences.instance;
  late final _urlController = TextEditingController(
    text: _prefs.config.value.serverUrl,
  );
  late final _secretController = TextEditingController(
    text: _prefs.customSecret.value,
  );
  bool _saving = false;
  bool _obscureSecret = true;
  String? _urlError;
  String? _error;
  Future<VpsHealthProbeResult>? _probe;

  @override
  void dispose() {
    _urlController.dispose();
    _secretController.dispose();
    super.dispose();
  }

  bool _validateUrl() {
    setState(() {
      _urlError = VpsFallbackConfig.validateUrl(_urlController.text);
      _error = null;
      _probe = null;
    });
    return _urlError == null;
  }

  String get _missingKeyMessage {
    if (VpsFallbackConfig.isDefaultOrigin(_urlController.text)) {
      return _noBuiltInKey;
    }
    final mode = widget.requestedMode ?? _prefs.config.value.mode;
    return mode == BackendRouteMode.vpsOnly
        ? '启用「仅远程」前，请先填写自建节点的 HMAC 密钥并保存。'
        : '请填写自建节点的 HMAC 密钥。';
  }

  void _testDraft() {
    if (!_validateUrl()) return;
    setState(() {
      _probe = widget.vps.probeHealth(
        serverUrlOverride: _urlController.text,
        secretOverride: _secretController.text,
      );
    });
  }

  Future<void> _save({bool reset = false}) async {
    if (_saving) return;
    if (reset) {
      final confirmed = await showSettingsConfirmDialog(
        context: context,
        title: '恢复默认设置？',
        message: '将恢复远程线路的默认地址，清除自定义密钥，并改回自动切换模式。',
        confirmLabel: '恢复',
      );
      if (!mounted || !confirmed) return;
    } else if (!_validateUrl()) {
      return;
    }
    final config = reset
        ? const VpsFallbackConfig()
        : _prefs.config.value.copyWith(
            serverUrl: VpsFallbackConfig.normalizeUrl(_urlController.text),
          );
    final secret = reset ? '' : _secretController.text;
    if (!reset &&
        !_prefs.isVpsReadyFor(
          serverUrl: config.serverUrl,
          secretOverride: secret,
        )) {
      setState(() => _error = _missingKeyMessage);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
      _probe = null;
    });
    try {
      await _prefs.save(config, customSecret: secret);
      if (!mounted) return;
      final sheet = ModalRoute.of<_ConfigChange>(context);
      if (sheet == null || !sheet.isActive) return;
      final result = reset ? _ConfigChange.reset : _ConfigChange.saved;
      if (sheet.isCurrent) {
        Navigator.pop(context, result);
      } else {
        // An overlay may have appeared during the write. Close only our sheet.
        Navigator.of(context).removeRoute(sheet, result);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = '保存失败：$error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_saving,
      // BottomSheet calls Navigator.pop directly on a downward fling,
      // bypassing PopScope. Claim that gesture only while a write is pending.
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onVerticalDragStart: _saving ? (_) {} : null,
        child: _buildForm(context),
      ),
    );
  }

  Widget _buildForm(BuildContext context) {
    final palette = HomePalette.of(context);
    final url = _urlController.text;
    final canLeaveBlank = _prefs.isVpsReadyFor(
      serverUrl: url,
      secretOverride: '',
    );
    final missingKey =
        !canLeaveBlank &&
        _secretController.text.trim().isEmpty &&
        VpsFallbackConfig.validateUrl(url) == null;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: AppText(
                      '远程线路配置',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: _saving
                        ? null
                        : () => Navigator.maybePop(context),
                    icon: const Icon(LucideIcons.x, size: 20),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              TextField(
                key: const ValueKey('vps-url-field'),
                controller: _urlController,
                enabled: !_saving,
                autocorrect: false,
                enableSuggestions: false,
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.next,
                onChanged: (_) => setState(() {
                  _urlError = null;
                  _error = null;
                  _probe = null;
                }),
                decoration: InputDecoration(
                  labelText: '远程线路地址',
                  hintText: VpsFallbackConfig.defaultServerUrl,
                  errorText: _urlError,
                  errorMaxLines: 3,
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('vps-secret-field'),
                controller: _secretController,
                enabled: !_saving,
                obscureText: _obscureSecret,
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.done,
                onChanged: (_) => setState(() {
                  _error = null;
                  _probe = null;
                }),
                onSubmitted: (_) => _save(),
                decoration: InputDecoration(
                  labelText: 'HMAC 密钥',
                  floatingLabelBehavior: FloatingLabelBehavior.always,
                  hintText: canLeaveBlank ? '留空使用内置密钥' : '请输入 HMAC 密钥',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    tooltip: _obscureSecret ? '显示密钥' : '隐藏密钥',
                    onPressed: () =>
                        setState(() => _obscureSecret = !_obscureSecret),
                    icon: Icon(
                      _obscureSecret ? LucideIcons.eye : LucideIcons.eye_off,
                      size: 18,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              if (_error == null)
                SettingsHint(
                  missingKey
                      ? _missingKeyMessage
                      : '内置密钥仅用于默认线路，自建节点需填写自己的 HMAC 密钥。',
                  fontSize: 12,
                ),
              if (_error != null)
                AppText(
                  _error!,
                  style: TextStyle(
                    color: palette.eink
                        ? palette.ink
                        : Theme.of(context).colorScheme.error,
                  ),
                ),
              FutureBuilder<VpsHealthProbeResult>(
                future: _probe,
                builder: (context, snapshot) {
                  final testing =
                      snapshot.connectionState == ConnectionState.waiting;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SettingsAction(
                        key: const ValueKey('vps-draft-probe'),
                        label: testing ? '正在测试…' : '测试此配置',
                        icon: LucideIcons.activity,
                        onPressed: _saving || testing ? null : _testDraft,
                      ),
                      if (snapshot.connectionState == ConnectionState.done &&
                          snapshot.hasData)
                        _ProbeFeedback(snapshot.requireData),
                    ],
                  );
                },
              ),
              const SizedBox(height: 12),
              OverflowBar(
                spacing: 12,
                overflowSpacing: 8,
                alignment: MainAxisAlignment.end,
                children: [
                  SettingsAction(
                    key: const ValueKey('vps-reset-default-button'),
                    label: '恢复默认',
                    style: SettingsActionStyle.outlined,
                    onPressed: _saving ? null : () => _save(reset: true),
                  ),
                  SettingsAction(
                    key: const ValueKey('vps-save-button'),
                    label: _saving ? '正在保存…' : '保存并应用',
                    style: SettingsActionStyle.filled,
                    onPressed: _saving ? null : _save,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
