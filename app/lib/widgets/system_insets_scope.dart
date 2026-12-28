import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';

import '../services/platform_channel.dart';

/// Tracks the stable bottom navigation-bar inset so non-immersive routes keep
/// a constant bottom bar height while an immersive route (reader / fullscreen
/// player) temporarily hides the system navigation bar.
///
/// On Android this reads `WindowInsetsCompat.getInsetsIgnoringVisibility(
/// navigationBars()).bottom` (physical px) via `fqapp/system_insets`. On other
/// platforms — or before the native reply arrives — it falls back to the last
/// positive `MediaQuery.viewPadding.bottom` observed for the exact window
/// geometry `(width, height, devicePixelRatio)`.
class SystemBottomInsetController extends ChangeNotifier {
  SystemBottomInsetController({
    this.channel = defaultChannel,
    bool? connectPlatform,
  }) {
    if (connectPlatform ?? defaultTargetPlatform == TargetPlatform.android) {
      unawaited(_attach());
    }
  }

  static const defaultChannel = AppMethodChannel('fqapp/system_insets');
  static const _methodGetNavBarBottomPx = 'getNavigationBarBottomPx';
  static const _eventNavBarBottomPxChanged = 'navigationBarBottomPxChanged';

  final AppMethodChannel channel;
  bool _disposed = false;
  bool _handlerBound = false;

  int? _nativeBottomPx;
  (int, int, double)? _fallbackGeometry;
  double? _fallbackBottom;

  /// Latest native bottom navigation-bar inset in physical pixels, or null
  /// when running without the Android native channel.
  int? get nativeBottomPx => _nativeBottomPx;

  Future<void> _attach() async {
    _handlerBound = true;
    await channel.setMethodCallHandler(_handleCall);
    try {
      final raw = await channel.invokeMethod<Object?>(_methodGetNavBarBottomPx);
      if (_disposed) return;
      if (raw is num) {
        _setNativeBottomPx(raw.round());
      }
    } catch (_) {
      // Non-Android / unit tests without the native plugin keep fallback mode.
    }
  }

  Future<void> _handleCall(MethodCall call) async {
    if (_disposed) return;
    if (call.method == _eventNavBarBottomPxChanged && call.arguments is num) {
      _setNativeBottomPx((call.arguments as num).round());
    }
  }

  void _setNativeBottomPx(int value) {
    final clamped = math.max(0, value);
    if (_nativeBottomPx == clamped) return;
    _nativeBottomPx = clamped;
    notifyListeners();
  }

  /// Resolves the logical-pixel bottom floor for [raw].
  ///
  /// Updates the non-Android geometry-keyed fallback cache silently during
  /// build without notifying listeners.
  double resolveFloor(MediaQueryData raw) {
    final widthPx = (raw.size.width * raw.devicePixelRatio).round();
    final heightPx = (raw.size.height * raw.devicePixelRatio).round();
    final hasGeometry = widthPx > 0 && heightPx > 0 && raw.devicePixelRatio > 0;
    if (hasGeometry) {
      final key = (widthPx, heightPx, raw.devicePixelRatio);
      if (_fallbackGeometry != key) {
        _fallbackGeometry = key;
        _fallbackBottom = null;
      }
      if (raw.viewPadding.bottom > 0) {
        _fallbackBottom = raw.viewPadding.bottom;
      }
    } else {
      _fallbackGeometry = null;
      _fallbackBottom = null;
    }

    final nativePx = _nativeBottomPx;
    if (nativePx != null && raw.devicePixelRatio > 0) {
      return nativePx / raw.devicePixelRatio;
    }
    return _fallbackBottom ?? 0.0;
  }

  /// Applies [floorBottom] to [raw] while preserving Flutter's IME invariant:
  /// `padding.bottom` shrinks to 0 when the keyboard (`viewInsets.bottom`)
  /// covers the navigation bar, while `viewPadding.bottom` remains at least
  /// [floorBottom] so `SafeArea(maintainBottomViewPadding: true)` and
  /// `DockLayout(viewPadding: true)` stay steady.
  static MediaQueryData applyBottomFloor(
    MediaQueryData raw,
    double floorBottom,
  ) {
    if (!floorBottom.isFinite || floorBottom <= 0) return raw;
    final nextViewPaddingBottom = math.max(raw.viewPadding.bottom, floorBottom);
    final floorPaddingBottom = math.max(
      0.0,
      floorBottom - raw.viewInsets.bottom,
    );
    final nextPaddingBottom = math.max(raw.padding.bottom, floorPaddingBottom);
    if (nextViewPaddingBottom == raw.viewPadding.bottom &&
        nextPaddingBottom == raw.padding.bottom) {
      return raw;
    }
    return raw.copyWith(
      viewPadding: raw.viewPadding.copyWith(bottom: nextViewPaddingBottom),
      padding: raw.padding.copyWith(bottom: nextPaddingBottom),
    );
  }

  @override
  void dispose() {
    _disposed = true;
    if (_handlerBound) {
      _handlerBound = false;
      unawaited(channel.setMethodCallHandler(null));
    }
    super.dispose();
  }
}

/// Provides a bottom-inset floor above the root [Navigator] and [Overlay] so
/// bottom bars, floating audio pills, and sheets never jump when immersive
/// pages hide or restore the Android navigation bar.
///
/// Immersive surfaces (`ReaderPage`, reader-owned immersive panels, and
/// fullscreen `VideoPlayerChrome`) opt out via [RawSystemInsets] or
/// [rawMediaQueryOf] so they continue seeing the real OS insets.
class StableSystemInsetsScope extends StatelessWidget {
  const StableSystemInsetsScope({
    super.key,
    required this.controller,
    required this.child,
  });

  final SystemBottomInsetController controller;
  final Widget child;

  /// Returns the current [MediaQueryData] with only the bottom inset floor
  /// added by [StableSystemInsetsScope] removed. Preserves ancestor overrides
  /// such as `disableAnimations`, `textScaler`, `viewInsets`, and any
  /// `MediaQuery.removePadding(removeTop/removeBottom)` already applied above.
  static MediaQueryData rawMediaQueryOf(BuildContext context) {
    final current = MediaQuery.of(context);
    final raw = _RawSystemInsetsInherited.maybeOf(context);
    if (raw == null) return current;
    final nextPaddingBottom = math.min(
      current.padding.bottom,
      raw.padding.bottom,
    );
    final nextViewPaddingBottom = math.min(
      current.viewPadding.bottom,
      raw.viewPadding.bottom,
    );
    if (nextPaddingBottom == current.padding.bottom &&
        nextViewPaddingBottom == current.viewPadding.bottom) {
      return current;
    }
    return current.copyWith(
      padding: current.padding.copyWith(bottom: nextPaddingBottom),
      viewPadding: current.viewPadding.copyWith(bottom: nextViewPaddingBottom),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final raw = MediaQuery.of(context);
        final floor = controller.resolveFloor(raw);
        final floored = SystemBottomInsetController.applyBottomFloor(
          raw,
          floor,
        );
        return _RawSystemInsetsInherited(
          raw: raw,
          child: MediaQuery(data: floored, child: child),
        );
      },
    );
  }
}

/// Restores raw OS bottom insets for immersive surfaces inside a
/// [StableSystemInsetsScope].
class RawSystemInsets extends StatelessWidget {
  const RawSystemInsets({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return MediaQuery(
      data: StableSystemInsetsScope.rawMediaQueryOf(context),
      child: child,
    );
  }
}

class _RawSystemInsetsInherited extends InheritedWidget {
  const _RawSystemInsetsInherited({required this.raw, required super.child});

  final MediaQueryData raw;

  static MediaQueryData? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<_RawSystemInsetsInherited>()
        ?.raw;
  }

  @override
  bool updateShouldNotify(_RawSystemInsetsInherited oldWidget) {
    return raw.padding.bottom != oldWidget.raw.padding.bottom ||
        raw.viewPadding.bottom != oldWidget.raw.viewPadding.bottom;
  }
}
