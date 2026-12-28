import 'dart:convert';

import 'package:flutter/foundation.dart';

/// Phase 3 minimal sandbox PoC: static safety validation and runtime
/// timeout/FPS circuit breaker for theme effects.
///
/// Intentionally NOT wired into any editor or backdrop UI until the sandbox
/// specification (`docs/theme_effects_sandbox_spec.md`) is approved.
@immutable
class ThemeEffectDescriptor {
  const ThemeEffectDescriptor({
    required this.kind,
    required this.source,
    this.fallbackMode = 'gradient',
  });

  /// Supported sandboxed effect kinds: `'declarative'` or `'shader'`.
  final String kind;
  final String source;
  final String fallbackMode;
}

@immutable
class ThemeEffectValidationResult {
  const ThemeEffectValidationResult._({
    required this.allowed,
    required this.requiresImportWarning,
    this.rejectionReason,
  });

  const ThemeEffectValidationResult.allowed()
    : this._(allowed: true, requiresImportWarning: true);

  const ThemeEffectValidationResult.rejected(String reason)
    : this._(
        allowed: false,
        requiresImportWarning: true,
        rejectionReason: reason,
      );

  final bool allowed;
  final bool requiresImportWarning;
  final String? rejectionReason;
}

/// Static validator enforcing the zero-network / zero-filesystem /
/// zero-platform-channel sandbox boundary for custom theme effects.
class ThemeEffectSandboxValidator {
  static const maxPayloadBytes = 64 * 1024;
  static const allowedKinds = <String>{'declarative', 'shader'};

  static final _forbiddenPatterns = <(RegExp, String)>[
    (
      RegExp(
        r'\b(https?|wss?)://|\b(fetch|XMLHttpRequest|HttpClient|WebSocket|Socket)\b',
        caseSensitive: false,
      ),
      '禁止网络访问相关接口或地址',
    ),
    (
      RegExp(
        r'\b(dart:io|File|Directory|Platform|SharedPreferences|openFile|readAsBytes|readAsString|writeAs)\b',
        caseSensitive: false,
      ),
      '禁止本地文件与存储访问',
    ),
    (
      RegExp(
        r'\b(MethodChannel|EventChannel|BasicMessageChannel|Process|Isolate|eval|Function\s*\(|require\s*\(|import\s*\()',
        caseSensitive: false,
      ),
      '禁止平台通道与动态代码执行',
    ),
  ];

  static ThemeEffectValidationResult validate(ThemeEffectDescriptor effect) {
    if (!allowedKinds.contains(effect.kind)) {
      return ThemeEffectValidationResult.rejected('不支持的特效类型：${effect.kind}');
    }
    final byteLen = utf8.encode(effect.source).length;
    if (byteLen == 0 || byteLen > maxPayloadBytes) {
      return const ThemeEffectValidationResult.rejected('特效内容为空或超过 64 KB 安全上限');
    }
    for (final (pattern, reason) in _forbiddenPatterns) {
      if (pattern.hasMatch(effect.source)) {
        return ThemeEffectValidationResult.rejected(reason);
      }
    }
    return const ThemeEffectValidationResult.allowed();
  }
}

/// Runtime circuit breaker that monitors per-frame cost, FPS drops, and
/// exceptions, automatically falling back to a built-in safe effect mode.
class ThemeEffectCircuitBreaker {
  ThemeEffectCircuitBreaker({
    this.fallbackMode = 'gradient',
    this.softFrameBudget = const Duration(milliseconds: 4),
    this.hardFrameTimeout = const Duration(milliseconds: 16),
    this.minFps = 45.0,
    this.maxConsecutiveViolations = 3,
  });

  final String fallbackMode;
  final Duration softFrameBudget;
  final Duration hardFrameTimeout;
  final double minFps;
  final int maxConsecutiveViolations;

  bool _tripped = false;
  String? _fallbackReason;
  int _consecutiveFrameOverruns = 0;
  int _consecutiveLowFps = 0;

  bool get isTripped => _tripped;
  String? get fallbackReason => _fallbackReason;

  /// Resolves the effective rendering mode given current device/app state.
  String resolveEffectiveMode({
    required String requestedMode,
    bool einkMode = false,
    bool reducedMotion = false,
    bool backgrounded = false,
  }) {
    if (einkMode) return 'none';
    if (backgrounded) return fallbackMode == 'none' ? 'none' : 'gradient';
    if (reducedMotion) return fallbackMode == 'none' ? 'none' : 'gradient';
    if (_tripped) return fallbackMode;
    return requestedMode;
  }

  /// Records a single frame's execution time. Trips immediately on hard timeout
  /// (> [hardFrameTimeout]) or after [maxConsecutiveViolations] soft overruns.
  void recordFrameDuration(Duration elapsed) {
    if (_tripped) return;
    if (elapsed > hardFrameTimeout) {
      _trip('单帧渲染超时 (${elapsed.inMilliseconds} ms)');
      return;
    }
    if (elapsed > softFrameBudget) {
      _consecutiveFrameOverruns++;
      if (_consecutiveFrameOverruns >= maxConsecutiveViolations) {
        _trip('连续 $maxConsecutiveViolations 帧超出渲染预算');
      }
    } else {
      _consecutiveFrameOverruns = 0;
    }
  }

  /// Records a sampled FPS window. Trips after [maxConsecutiveViolations]
  /// consecutive windows below [minFps].
  void recordFpsSample(double fps) {
    if (_tripped) return;
    if (!fps.isFinite || fps < minFps) {
      _consecutiveLowFps++;
      if (_consecutiveLowFps >= maxConsecutiveViolations) {
        _trip('帧率持续低于 ${minFps.toStringAsFixed(0)} fps');
      }
    } else {
      _consecutiveLowFps = 0;
    }
  }

  /// Executes [frameCallback] safely; any thrown error immediately trips the
  /// breaker and returns `false` without propagating the exception.
  bool runGuardedFrame(void Function() frameCallback) {
    if (_tripped) return false;
    final sw = Stopwatch()..start();
    try {
      frameCallback();
      sw.stop();
      recordFrameDuration(sw.elapsed);
      return !_tripped;
    } catch (error) {
      sw.stop();
      _trip('特效执行异常：$error');
      return false;
    }
  }

  void _trip(String reason) {
    _tripped = true;
    _fallbackReason = reason;
  }
}
