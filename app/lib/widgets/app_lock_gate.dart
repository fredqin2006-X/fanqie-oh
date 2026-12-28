import 'dart:async';

import 'package:flutter/material.dart';

import '../services/app_lock_service.dart';

/// Covers the whole application above the root Navigator so a locked route is
/// not painted into the first frame or a recent-task snapshot.
class AppLockGate extends StatefulWidget {
  const AppLockGate({required this.child, this.service, super.key});

  final Widget child;
  final AppLockService? service;

  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate> with WidgetsBindingObserver {
  late AppLockService _service;
  final _passcode = TextEditingController();
  bool _ready = false;
  bool _locked = true;
  bool _wasAway = false;
  bool _verifying = false;
  int _unlockGeneration = 0;
  String? _error;

  @override
  void initState() {
    super.initState();
    _service = widget.service ?? AppLockService.instance;
    _service.addListener(_onServiceChanged);
    WidgetsBinding.instance.addObserver(this);
    if (_service.status == AppLockStatus.loading) {
      unawaited(_service.load());
    } else {
      _ready = true;
      _locked = _service.status != AppLockStatus.disabled;
    }
  }

  @override
  void didUpdateWidget(covariant AppLockGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.service ?? AppLockService.instance;
    if (identical(next, _service)) return;
    _service.removeListener(_onServiceChanged);
    _service = next;
    _service.addListener(_onServiceChanged);
    _ready = _service.status != AppLockStatus.loading;
    _locked = _service.status != AppLockStatus.disabled;
    if (!_ready) unawaited(_service.load());
  }

  void _onServiceChanged() {
    if (!mounted) return;
    setState(() {
      final status = _service.status;
      if (!_ready && status != AppLockStatus.loading) {
        _ready = true;
        _locked = status != AppLockStatus.disabled;
      } else if (status == AppLockStatus.unavailable) {
        _locked = true;
      } else if (status == AppLockStatus.disabled) {
        _locked = false;
      } else if (status == AppLockStatus.enabled && _wasAway) {
        // Enabling may finish while the app is already in the background.
        _locked = true;
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // `inactive` includes brief system interruptions and desktop focus changes.
    // Only a completed visibility/background transition arms the next unlock.
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _wasAway = true;
      if (_service.isEnabled || _service.status == AppLockStatus.unavailable) {
        _lock();
      }
    } else if (state == AppLifecycleState.resumed && _wasAway) {
      _wasAway = false;
      if (_service.isEnabled) _lock();
    }
  }

  void _lock() {
    _unlockGeneration++;
    _passcode.clear();
    if (!mounted) return;
    setState(() {
      _locked = true;
      _verifying = false;
      _error = null;
    });
  }

  Future<void> _unlock() async {
    if (_verifying || _service.status != AppLockStatus.enabled) return;
    final generation = ++_unlockGeneration;
    final entered = _passcode.text;
    _passcode.clear();
    setState(() {
      _verifying = true;
      _error = null;
    });
    final valid = await _service.verify(entered);
    if (!mounted || generation != _unlockGeneration) return;
    setState(() {
      _verifying = false;
      if (valid) {
        _locked = false;
        _error = null;
      } else {
        _error = '密码错误，请重试';
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _service.removeListener(_onServiceChanged);
    _passcode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready || _service.status == AppLockStatus.loading) {
      return _statusSurface(context, '正在检查应用锁…', showRetry: false);
    }
    if (_service.status == AppLockStatus.unavailable) {
      return _statusSurface(context, '安全存储暂时不可用，应用内容已锁定。', showRetry: true);
    }
    if (!_locked) return widget.child;

    return Stack(
      fit: StackFit.expand,
      children: [
        Offstage(
          offstage: true,
          child: ExcludeSemantics(
            child: IgnorePointer(
              child: Focus(
                canRequestFocus: false,
                descendantsAreFocusable: false,
                child: widget.child,
              ),
            ),
          ),
        ),
        _lockSurface(context),
      ],
    );
  }

  Widget _statusSurface(
    BuildContext context,
    String message, {
    required bool showRetry,
  }) => Scaffold(
    backgroundColor: Theme.of(context).colorScheme.surface,
    body: SafeArea(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.lock_outline, size: 36),
              const SizedBox(height: 16),
              Text(message, textAlign: TextAlign.center),
              if (showRetry) ...[
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () => unawaited(_service.load(retry: true)),
                  child: const Text('重试'),
                ),
                const SizedBox(height: 8),
                const Text(
                  '读取失败时会保持锁定；验证通过后可在设置中安全停用应用锁。',
                  textAlign: TextAlign.center,
                ),
              ],
            ],
          ),
        ),
      ),
    ),
  );

  Widget _lockSurface(BuildContext context) => Scaffold(
    key: const ValueKey('app-lock-surface'),
    backgroundColor: Theme.of(context).colorScheme.surface,
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.lock_outline, size: 44),
                const SizedBox(height: 20),
                Text('应用已锁定', style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 8),
                const Text('请输入 6 位数字密码以继续'),
                const SizedBox(height: 20),
                TextField(
                  key: const ValueKey('app-lock-pin-input'),
                  controller: _passcode,
                  autofocus: true,
                  obscureText: true,
                  keyboardType: TextInputType.number,
                  maxLength: 6,
                  textInputAction: TextInputAction.done,
                  enableSuggestions: false,
                  autocorrect: false,
                  decoration: InputDecoration(
                    labelText: '应用锁密码',
                    errorText: _error,
                    counterText: '',
                  ),
                  onSubmitted: (_) => unawaited(_unlock()),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    key: const ValueKey('app-lock-unlock'),
                    onPressed: _verifying ? null : _unlock,
                    child: _verifying
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('解锁'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
