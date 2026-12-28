import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/lan_web_transfer_service.dart';

class LanWebTransferPage extends StatefulWidget {
  const LanWebTransferPage({super.key});

  @override
  State<LanWebTransferPage> createState() => _LanWebTransferPageState();
}

class _LanWebTransferPageState extends State<LanWebTransferPage>
    with WidgetsBindingObserver {
  final LanWebTransferService _service = LanWebTransferService.instance;
  List<LanWebInterface> _interfaces = const [];
  LanWebInterface? _selected;
  LanWebTransferCredentials? _credentials;
  String? _error;
  bool _loadingInterfaces = true;
  bool _starting = false;
  Timer? _countdown;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _service.addListener(_serviceChanged);
    _countdown = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final credentials = _credentials;
      if (credentials != null &&
          !DateTime.now().isBefore(credentials.pairingExpiresAt)) {
        setState(() => _credentials = null);
      } else if (_service.status.isRunning) {
        setState(() {});
      }
    });
    unawaited(_loadInterfaces());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _service.removeListener(_serviceChanged);
    _countdown?.cancel();
    unawaited(_service.stop(reason: '已离开局域网传书设置页'));
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _service.status.isRunning) {
      unawaited(_stop('应用进入后台，服务已关闭'));
    }
  }

  void _serviceChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _loadInterfaces() async {
    try {
      final interfaces = await LanWebTransferService.discoverInterfaces();
      if (!mounted) return;
      setState(() {
        _interfaces = interfaces;
        _selected = interfaces.isEmpty ? null : interfaces.first;
        _loadingInterfaces = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _interfaces = const [];
        _selected = null;
        _loadingInterfaces = false;
        _error = '无法读取网络接口；服务保持关闭。';
      });
    }
  }

  Future<void> _start() async {
    final selected = _selected;
    if (selected == null || _starting) return;
    setState(() {
      _starting = true;
      _error = null;
      _credentials = null;
    });
    try {
      final credentials = await _service.start(selected);
      if (!mounted) {
        await _service.stop(reason: '设置页已关闭');
        return;
      }
      setState(() => _credentials = credentials);
    } on SocketException catch (error) {
      if (mounted) setState(() => _error = '无法监听所选地址，服务保持关闭：${error.message}');
    } on OSError catch (error) {
      if (mounted) setState(() => _error = '系统拒绝网络监听，服务保持关闭：${error.message}');
    } catch (error) {
      if (mounted) setState(() => _error = '服务未开启：$error');
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  Future<void> _stop(String reason) async {
    await _service.stop(reason: reason);
    if (!mounted) return;
    setState(() => _credentials = null);
  }

  String _timeLeft(DateTime? until) {
    if (until == null) return '—';
    final remaining = until.difference(DateTime.now());
    if (remaining <= Duration.zero) return '已到期';
    final seconds = remaining.inSeconds;
    final minutes = seconds ~/ 60;
    return minutes > 0 ? '$minutes 分 ${seconds % 60} 秒' : '$seconds 秒';
  }

  @override
  Widget build(BuildContext context) {
    final status = _service.status;
    return Scaffold(
      appBar: AppBar(title: const Text('局域网传书')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
        children: [
          const Text('通过同一局域网中的浏览器管理本机导入书籍。服务默认关闭，只在此设置页打开期间运行。'),
          const SizedBox(height: 16),
          _statusCard(status),
          const SizedBox(height: 12),
          if (!status.isRunning) ...[
            DropdownButtonFormField<LanWebInterface>(
              key: const ValueKey('lan-transfer-interface'),
              initialValue: _selected,
              decoration: const InputDecoration(
                labelText: '本机网络接口',
                border: OutlineInputBorder(),
              ),
              items: [
                for (final network in _interfaces)
                  DropdownMenuItem(
                    value: network,
                    child: Text(
                      '${network.name} · ${network.address.address} · ${network.scope}',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: _starting
                  ? null
                  : (network) => setState(() => _selected = network),
            ),
            const SizedBox(height: 10),
            FilledButton.icon(
              key: const ValueKey('lan-transfer-start'),
              onPressed: _selected == null || _starting || _loadingInterfaces
                  ? null
                  : _start,
              icon: _starting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.wifi),
              label: Text(_starting ? '正在启动…' : '开启局域网传书'),
            ),
            if (!_loadingInterfaces && _interfaces.isEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 10),
                child: Text(
                  '没有发现可用的本机私有 IPv4 地址。请连接 Wi‑Fi 或局域网后重试；不会改为监听所有网卡。',
                ),
              ),
          ] else ...[
            if (_credentials case final credentials?)
              _pairingCard(credentials, status),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const ValueKey('lan-transfer-stop'),
              onPressed: () => _stop('用户已关闭'),
              icon: const Icon(Icons.stop_circle_outlined),
              label: const Text('立即关闭服务并撤销会话'),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          const SizedBox(height: 20),
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                '安全提示：服务只绑定上面选中的单个 IPv4 地址，仅接受该地址所在子网的设备。配对码 2 分钟失效，会话 10 分钟失效，服务最多运行 15 分钟；离开本页或应用进入后台会立即关闭。HTTP 不加密局域网流量，请只在可信 Wi‑Fi 中使用并在传书后关闭。',
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusCard(LanWebTransferStatus status) {
    final active = status.isRunning;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  active ? Icons.wifi_tethering : Icons.wifi_off,
                  color: active ? Colors.green : null,
                ),
                const SizedBox(width: 8),
                Text(
                  active ? '服务正在运行' : (status.isStarting ? '正在启动' : '服务已关闭'),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ],
            ),
            const SizedBox(height: 8),
            _statusLine('绑定地址', active ? status.bindAddress! : '无'),
            _statusLine('端口', active ? '${status.port}' : '无'),
            _statusLine('允许范围', active ? status.scope! : '无'),
            _statusLine('剩余服务时间', active ? _timeLeft(status.stopsAt) : '服务未监听'),
            _statusLine(
              '配对 token TTL',
              active ? _timeLeft(status.pairingExpiresAt) : '开启后 2 分钟',
            ),
            _statusLine('会话 TTL', '10 分钟'),
            _statusLine('最大开启时间', '15 分钟'),
            if (active) _statusLine('已配对会话', '${status.activeSessions} 个'),
            if (!active) _statusLine('关闭状态', status.closedReason),
          ],
        ),
      ),
    );
  }

  Widget _statusLine(String label, String value) => Padding(
    padding: const EdgeInsets.only(top: 5),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(width: 122, child: Text(label)),
        Expanded(child: SelectableText(value)),
      ],
    ),
  );

  Widget _pairingCard(
    LanWebTransferCredentials credentials,
    LanWebTransferStatus status,
  ) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('在另一台设备打开此地址', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 6),
          SelectableText(status.url ?? ''),
          const SizedBox(height: 12),
          const Text('短期配对 token'),
          SelectableText(
            credentials.pairingToken,
            key: const ValueKey('lan-transfer-token'),
            style: const TextStyle(fontFamily: 'monospace', fontSize: 15),
          ),
          Text('剩余 ${_timeLeft(credentials.pairingExpiresAt)}'),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: () async {
                await Clipboard.setData(
                  ClipboardData(text: credentials.pairingToken),
                );
                if (mounted) {
                  ScaffoldMessenger.of(
                    context,
                  ).showSnackBar(const SnackBar(content: Text('配对 token 已复制')));
                }
              },
              icon: const Icon(Icons.copy),
              label: const Text('复制 token'),
            ),
          ),
          const Text('浏览器只返回书名、作者和格式；不会提供章节、正文或原书下载接口。'),
        ],
      ),
    ),
  );
}
