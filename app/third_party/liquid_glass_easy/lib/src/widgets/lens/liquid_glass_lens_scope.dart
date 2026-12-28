import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

class LiquidGlassLensScope extends InheritedWidget {
  final bool useImpellerBackdrop;
  final ValueListenable<int> captureRevision;
  final ui.Image? Function() currentImage;
  final ui.Image? Function() captureFallback;
  final RenderBox? Function() backgroundRenderBox;

  const LiquidGlassLensScope({
    super.key,
    required this.useImpellerBackdrop,
    required this.captureRevision,
    required this.currentImage,
    required this.captureFallback,
    required this.backgroundRenderBox,
    required super.child,
  });

  static LiquidGlassLensScope? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<LiquidGlassLensScope>();
  }

  @override
  bool updateShouldNotify(covariant LiquidGlassLensScope oldWidget) {
    return useImpellerBackdrop != oldWidget.useImpellerBackdrop ||
        captureRevision != oldWidget.captureRevision ||
        currentImage != oldWidget.currentImage ||
        captureFallback != oldWidget.captureFallback ||
        backgroundRenderBox != oldWidget.backgroundRenderBox;
  }
}

class LiquidGlassLensScopePortal extends InheritedTheme {
  final bool useImpellerBackdrop;
  final ValueListenable<int> captureRevision;
  final ui.Image? Function() currentImage;
  final ui.Image? Function() captureFallback;
  final RenderBox? Function() backgroundRenderBox;

  const LiquidGlassLensScopePortal({
    super.key,
    required this.useImpellerBackdrop,
    required this.captureRevision,
    required this.currentImage,
    required this.captureFallback,
    required this.backgroundRenderBox,
    required super.child,
  });

  @override
  Widget wrap(BuildContext context, Widget child) {
    return LiquidGlassLensScope(
      useImpellerBackdrop: useImpellerBackdrop,
      captureRevision: captureRevision,
      currentImage: currentImage,
      captureFallback: captureFallback,
      backgroundRenderBox: backgroundRenderBox,
      child: child,
    );
  }

  @override
  bool updateShouldNotify(covariant LiquidGlassLensScopePortal oldWidget) {
    return useImpellerBackdrop != oldWidget.useImpellerBackdrop ||
        captureRevision != oldWidget.captureRevision ||
        currentImage != oldWidget.currentImage ||
        captureFallback != oldWidget.captureFallback ||
        backgroundRenderBox != oldWidget.backgroundRenderBox;
  }
}
