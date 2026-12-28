import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../services/backend_service.dart';
import '../services/failover_backend_transport.dart';
import '../services/lan_share_preferences.dart';
import '../services/vps_fallback_preferences.dart';
import '../widgets/app_ui/app_ui_scope.dart';
import '../widgets/home/home_design.dart';
import '../widgets/settings/backend_route_card.dart';
import '../widgets/settings/settings_adaptive.dart';
import '../widgets/settings/settings_archive_page.dart';
import '../widgets/settings/settings_archive_rows.dart';
import '../widgets/settings/settings_scroll_anchor.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/wenku/wenku_ui.dart';
import 'log_viewer_page.dart';

/// One settings surface for outgoing requests and the local reader API.
/// The local health check must never follow the selected business route.
class ApiServicePage extends StatefulWidget {
  const ApiServicePage({
    super.key,
    this.openVpsConfig = false,
    this.failoverTransport,
    this.ensureLocalCoreRunning,
  });

  // The archive style's live glass layers can request a repaint during
  // Flutter's transition snapshot. Keep these transitions live instead.
  static MaterialPageRoute<void> route({bool openVpsConfig = false}) =>
      MaterialPageRoute<void>(
        allowSnapshotting: false,
        builder: (_) => ApiServicePage(openVpsConfig: openVpsConfig),
      );

  final bool openVpsConfig;
  final FailoverBackendTransport? failoverTransport;
  final Future<void> Function()? ensureLocalCoreRunning;

  @override
  State<ApiServicePage> createState() => _ApiServicePageState();
}

class _ApiServicePageState extends State<ApiServicePage> {
  late final _transport =
      widget.failoverTransport ?? BackendService.instance.failoverTransport!;
  bool? _healthy;
  bool _checking = false;
  bool _switching = false;
  bool _starting = false;
  bool _lanShare = false;
  bool _showEndpoints = false;
  int _checkId = 0;
  String? _probeResult;

  /// LAN addresses of this device, most likely WiFi first. Empty while sharing
  /// is off or the lookup failed.
  List<String> _lanAddresses = const [];

  /// One controller and one list shape for both presentations: the shell swap
  /// keeps the list element (the settings shell moves it with a `GlobalKey`),
  /// so the scroll position survives a style switch instead of jumping back to
  /// the top.
  final _scroll = ScrollController();
  late final _anchor = SettingsScrollAnchor(_scroll);

  @override
  void dispose() {
    _anchor.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    unawaited(_loadShareState());
    unawaited(_refresh());
  }

  Future<void> _loadShareState() async {
    await LanSharePreferences.instance.load();
    final enabled = LanSharePreferences.instance.enabled.value;
    final addresses = enabled ? await _detectLanAddresses() : const <String>[];
    if (!mounted) return;
    setState(() {
      _lanShare = enabled;
      _lanAddresses = addresses;
    });
  }

  /// IPv4 addresses of up-link interfaces.
  ///
  /// `NetworkInterface.list` enumerates every interface, including loopback and
  /// (on Android) cellular/tunnel ones. Only usable LAN addresses are useful to
  /// show, so link-local and loopback are filtered out and the result is
  /// ordered with private ranges first.
  static Future<List<String>> _detectLanAddresses() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
        includeLinkLocal: false,
      );
      final found = <String>[];
      for (final interface in interfaces) {
        for (final address in interface.addresses) {
          if (!address.isLoopback) found.add(address.address);
        }
      }
      found.sort((a, b) {
        int rank(String ip) => ip.startsWith('192.168.')
            ? 0
            : ip.startsWith('10.')
            ? 1
            : ip.startsWith('172.')
            ? 2
            : 3;
        return rank(a).compareTo(rank(b));
      });
      return found;
    } catch (_) {
      return const [];
    }
  }

  String get _base {
    final base = _transport.localTransport.baseUrl;
    return base.endsWith('/') ? base.substring(0, base.length - 1) : base;
  }

  /// Port the core is bound to, taken from [baseUrl] so the LAN rows and the
  /// loopback row cannot disagree.
  String get _listenPort {
    final parts = Uri.tryParse(_base);
    if (parts == null || parts.port == 0) return '';
    return '${parts.port}';
  }

  Future<void> _refresh({bool manual = false}) async {
    final id = ++_checkId;
    // A skipped Rust core still exposes its default URL. Probing it could
    // mistake a different listener on that port for this app's local API.
    if (_transport.localRustTransport != null &&
        _transport.state.value.mode == BackendRouteMode.vpsOnly &&
        !BackendService.instance.isLocalCoreRunning) {
      setState(() {
        _healthy = false;
        _checking = false;
        _probeResult = null;
      });
      return;
    }
    setState(() {
      _checking = true;
      _probeResult = null;
    });
    var ok = false;
    String result;
    try {
      final response = await _transport.localTransport.send(
        'GET',
        Uri.parse('$_base/health'),
        timeout: Duration(seconds: manual ? 5 : 3),
      );
      ok = response.statusCode == 200;
      result = 'HTTP ${response.statusCode}';
      if (ok && manual) {
        try {
          final decoded = jsonDecode(utf8.decode(response.body));
          if (decoded is Map && decoded['devices'] is num) {
            result += ' · 设备池 ${(decoded['devices'] as num).toInt()} 个设备';
          }
        } on FormatException {
          // An empty or unparseable body still proves the core answered.
        }
      }
    } catch (error) {
      result = '自测失败：$error';
    }
    if (!mounted || id != _checkId) return;
    setState(() {
      _healthy = ok;
      _checking = false;
      _probeResult = manual ? result : null;
    });
  }

  Future<void> _ensureLocal() async {
    if (_starting || _switching) return;
    final epoch = _transport.routeEpoch;
    setState(() {
      _starting = true;
      _checkId++;
      _checking = false;
      _probeResult = null;
    });
    try {
      await (widget.ensureLocalCoreRunning ??
          BackendService.instance.ensureLocalCoreRunning)();
      if (!mounted) return;
      await _refresh();
      if (!mounted || _transport.routeEpoch != epoch) return;
      // A running core can still fail its health check. Keep serving requests
      // remotely until this attempt succeeds, without undoing a newer route.
      final route = _transport.state.value;
      if (route.mode == BackendRouteMode.auto &&
          route.activeRoute == ActiveBackendRoute.vps) {
        if (_healthy == true) {
          _transport.resetFailoverState();
        } else {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('本地自测未通过，继续使用远程线路')));
        }
      }
    } catch (error) {
      if (mounted) {
        setState(() => _healthy = false);
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(SnackBar(content: Text('本地核心启动失败：$error')));
      }
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  Future<void> _toggleLanShare(bool value) async {
    if (_switching || _starting) return;
    final confirmed = await showSettingsConfirmDialog(
      context: context,
      title: value ? '开启局域网共享' : '关闭局域网共享',
      message: value
          ? '同一网络下的其他设备将能访问这些接口，无需密码。\n\n开启后本地服务会重启，正在进行的请求会中断一次。'
          : '关闭后其他设备将无法通过局域网访问本机接口。本地服务会重启，正在进行的请求会中断一次。',
      confirmLabel: value ? '开启' : '关闭',
    );
    if (!mounted || !confirmed) return;
    setState(() => _switching = true);
    final backend = BackendService.instance;
    final wasRunning = backend.isLocalCoreRunning;
    await LanSharePreferences.instance.setEnabled(value);
    try {
      await backend.restartForListenMode();
      // Only-VPS startup may skip a core which was already serving readers.
      if (wasRunning &&
          _transport.state.value.mode == BackendRouteMode.vpsOnly &&
          !backend.isLocalCoreRunning) {
        await backend.ensureLocalCoreRunning();
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('本地服务重启失败：$error')));
      }
    }
    if (!mounted) return;
    await _loadShareState();
    if (!mounted) return;
    await _refresh();
    if (mounted) setState(() => _switching = false);
  }

  Future<void> _copy(String label, String value) async {
    if (value.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('已复制$label')));
  }

  /// Endpoint reference: name, relative path, one-line purpose.
  static const _endpoints = <(String, String, String)>[
    ('搜索', '/api/v1/search/fanqie?query=', '替换为关键词'),
    ('详情', '/api/v1/books/{book_id}', '书名、作者、简介、封面'),
    ('目录', '/api/v1/books/{book_id}/directory', '章节列表'),
    ('正文', '/api/v1/chapters/{item_id}', '章节正文与插图'),
  ];

  @override
  Widget build(BuildContext context) {
    _anchor.track(AppUiScope.of(context));
    return SettingsArchivePage(
      title: '线路与接口',
      code: 'SYSTEM / ROUTES & API',
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            key: const ValueKey('api-service-list'),
            controller: _scroll,
            padding: featurePadding(context),
            children: [
              // Keep both cards mounted while the endpoint reference is open.
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _heading('应用线路'),
                  BackendRouteCard(
                    key: _anchor.keyFor('route'),
                    transport: _transport,
                    ensureLocal: _ensureLocal,
                    busy: _switching || _starting,
                    openConfig: widget.openVpsConfig,
                  ),
                  const SizedBox(height: 20),
                  _heading('本地接口'),
                  KeyedSubtree(
                    key: _anchor.keyFor('network'),
                    child: ValueListenableBuilder<VpsFallbackConfig>(
                      valueListenable: VpsFallbackPreferences.instance.config,
                      builder: (_, config, _) => _networkCard(config.mode),
                    ),
                  ),
                  const SizedBox(height: 20),
                  SettingsCard(
                    key: _anchor.keyFor('log'),
                    children: [
                      SettingsCardRow(
                        classicPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                        ),
                        child: _entry(
                          icon: LucideIcons.terminal,
                          title: '运行日志',
                          onTap: () => Navigator.push(
                            context,
                            MaterialPageRoute<void>(
                              allowSnapshotting: false,
                              builder: (_) => const LogViewerPage(),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _heading(String title) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: AppText(
      title,
      style: TextStyle(
        fontWeight: FontWeight.w600,
        fontSize: 18,
        color: HomePalette.of(context).ink,
      ),
    ),
  );

  Widget _entry({
    required IconData icon,
    required String title,
    required VoidCallback onTap,
    bool expanded = false,
    String? trailing,
  }) {
    final palette = HomePalette.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Row(
          children: [
            Icon(icon, size: 19, color: palette.muted),
            const SizedBox(width: 10),
            Expanded(
              child: AppText(
                title,
                style: TextStyle(color: palette.ink, fontSize: 15),
              ),
            ),
            if (trailing != null) SettingsHint(trailing),
            const SizedBox(width: 6),
            Icon(
              expanded ? LucideIcons.chevron_down : LucideIcons.chevron_right,
              size: 16,
              color: palette.muted,
            ),
          ],
        ),
      ),
    );
  }

  Widget _networkCard(BackendRouteMode mode) {
    final palette = HomePalette.of(context);
    final classic = AppUiScope.isClassic(context);
    final healthy = _healthy == true;
    final busy = _starting || _switching;
    final skipped =
        !busy &&
        _healthy == false &&
        mode == BackendRouteMode.vpsOnly &&
        !BackendService.instance.isLocalCoreRunning;
    final status = busy
        ? '正在启动…'
        : _healthy == null
        ? '检测中…'
        : healthy
        ? '运行中'
        : skipped
        ? '未启动'
        : '已停止';
    final inactive = classic
        ? palette.muted
        : Theme.of(context).colorScheme.onSurfaceVariant;
    final color = palette.eink
        ? palette.ink
        : healthy && !busy
        ? backendSuccessColor(palette)
        : inactive;
    final divider = Divider(height: 1, color: palette.line);
    return SettingsCard(
      key: const ValueKey('api-network-card'),
      children: [
        SettingsCardRow(
          classicPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 4,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 54),
                child: Row(
                  children: [
                    Container(
                      key: const ValueKey('api-status-dot'),
                      width: 9,
                      height: 9,
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Wrap(
                        spacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          AppText(
                            status,
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 16,
                              color: palette.ink,
                            ),
                          ),
                          if (healthy && !busy)
                            SettingsHint(
                              _lanShare ? '· 已开启局域网共享' : '· 仅限本机',
                              fontSize: 12,
                            ),
                        ],
                      ),
                    ),
                    if (!skipped)
                      SettingsAction(
                        label: _checking ? '检测中…' : '本地自测',
                        icon: LucideIcons.activity,
                        compact: true,
                        onPressed: _checking || busy
                            ? null
                            : () => _refresh(manual: true),
                      ),
                  ],
                ),
              ),
              if (_probeResult case final result?)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Semantics(
                    liveRegion: true,
                    child: AppText(
                      result,
                      style: TextStyle(
                        color: healthy || palette.eink
                            ? color
                            : Theme.of(context).colorScheme.error,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ),
              if (skipped)
                const Padding(
                  padding: EdgeInsets.only(bottom: 12),
                  child: SettingsHint('本地核心未启动。选择「自动切换」或「仅本地」即可使用本机接口。'),
                ),
              if (healthy && !busy) ...[divider, _address('本机', _base)],
              if (!skipped || _lanShare) ...[
                divider,
                ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 58),
                  child: Row(
                    children: [
                      Icon(
                        _lanShare ? LucideIcons.wifi : LucideIcons.wifi_off,
                        size: 19,
                        color: palette.muted,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: AppText(
                          '局域网共享',
                          style: TextStyle(fontSize: 15, color: palette.ink),
                        ),
                      ),
                      if (_switching)
                        const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      else if (classic)
                        SettingsSwitch(
                          value: _lanShare,
                          semanticLabel: '局域网共享',
                          onChanged: busy ? null : _toggleLanShare,
                        )
                      else
                        GlassControls.toggle(
                          context,
                          value: _lanShare,
                          optimistic: false,
                          semanticLabel: '局域网共享',
                          onChanged: busy ? null : _toggleLanShare,
                        ),
                    ],
                  ),
                ),
                if (_lanShare && !busy) ...[
                  if (healthy)
                    for (final ip in _lanAddresses)
                      _address('局域网', 'http://$ip:$_listenPort'),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: SettingsHint(
                      !healthy
                          ? '已设置共享，本地服务启动后生效。'
                          : _lanAddresses.isEmpty
                          ? '未检测到局域网地址，请确认已连接 WiFi。'
                          : '同一网络下的设备无需密码即可读取，公共 WiFi 建议关闭。',
                      fontSize: 12,
                    ),
                  ),
                ],
              ],
              divider,
              _entry(
                icon: LucideIcons.code,
                title: _showEndpoints ? '隐藏接口' : '查看可用接口',
                trailing: '${_endpoints.length} 项',
                expanded: _showEndpoints,
                onTap: () => setState(() => _showEndpoints = !_showEndpoints),
              ),
              if (_showEndpoints)
                for (final (name, path, hint) in _endpoints)
                  InkWell(
                    onTap: healthy && !busy
                        ? () => _copy(name, '$_base$path')
                        : null,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              AppText(
                                name,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(width: 8),
                              const SettingsHint('GET', fontSize: 11),
                            ],
                          ),
                          Text(
                            path,
                            style: TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 13,
                              color: palette.ink,
                            ),
                          ),
                          SettingsHint(hint, fontSize: 12),
                        ],
                      ),
                    ),
                  ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _address(String label, String value) {
    final palette = HomePalette.of(context);
    return InkWell(
      onTap: () => _copy('地址', value),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 54),
        child: Row(
          children: [
            SettingsHint(label),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                value,
                style: TextStyle(
                  fontFamily: 'monospace',
                  color: palette.ink,
                  fontSize: 15,
                ),
              ),
            ),
            Icon(
              LucideIcons.clipboard_copy,
              size: 17,
              color: palette.muted,
              semanticLabel: '复制$label地址',
            ),
          ],
        ),
      ),
    );
  }
}
