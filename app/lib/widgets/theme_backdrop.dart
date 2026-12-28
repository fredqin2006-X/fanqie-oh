import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../services/app_theme.dart';
import 'wenku/src/performance_preferences.dart';
import '../services/renderer_capabilities.dart';
import '../services/theme_package.dart';

/// One background renderer shared by app surfaces, the reader and the editor.
/// Text is always painted above a palette-coloured veil; the image is decoration
/// and cannot intercept scrolling, selection or navigation gestures.
class ThemeBackdrop extends StatelessWidget {
  const ThemeBackdrop({
    super.key,
    required this.child,
    this.presentation,
    this.colors,
    this.brightness,
  });

  final Widget child;
  final ThemePresentation? presentation;
  final ThemeColors? colors;
  final Brightness? brightness;

  @override
  Widget build(BuildContext context) {
    if (einkModeNotifier.value && presentation == null && colors == null) {
      return child;
    }
    final palette = colors ?? ThemeColors.of(context);
    final options =
        presentation ?? Theme.of(context).extension<ThemePresentation>();
    final mode = brightness ?? Theme.of(context).brightness;
    final spec = options?.background(mode);
    final imagePath = spec?.path;
    final hasImage = palette != null && imagePath != null;
    final effectMode = options?.effects.resolvedMode ?? 'none';
    final hasEffect = palette != null && effectMode != 'none';
    if (palette == null || (!hasImage && !hasEffect)) return child;
    final cacheWidth =
        (MediaQuery.sizeOf(context).width *
                MediaQuery.devicePixelRatioOf(context))
            .ceil()
            .clamp(1, 1440)
            .toInt();
    final image = hasImage
        ? Image.file(
            File(imagePath),
            fit: BoxFit.cover,
            width: double.infinity,
            height: double.infinity,
            cacheWidth: cacheWidth,
            excludeFromSemantics: true,
            errorBuilder: (_, _, _) => ColoredBox(color: palette.background),
          )
        : null;
    final layers = <Widget>[];
    if (hasImage) {
      final background = spec!;
      layers.add(
        RepaintBoundary(
          key: const ValueKey('theme-static-backdrop'),
          child: Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(color: palette.background),
              background.blur > 0 &&
                      PerformanceScope.of(context).blur &&
                      !usesSoftwareGpuRendering
                  ? ImageFiltered(
                      imageFilter: ImageFilter.blur(
                        sigmaX: background.blur,
                        sigmaY: background.blur,
                      ),
                      child: image!,
                    )
                  : image!,
              ColoredBox(color: Colors.black.withValues(alpha: background.dim)),
              // Keep text readable while leaving enough of the selected
              // photograph to identify it on both day and night surfaces.
              ColoredBox(color: palette.background.withValues(alpha: .58)),
            ],
          ),
        ),
      );
    }
    if (hasEffect) {
      layers.add(
        RepaintBoundary(
          child: _ThemeEffectLayer(
            key: const ValueKey('theme-effects-layer'),
            colors: palette,
            mode: effectMode,
            animate:
                effectMode == 'aurora' &&
                PerformanceScope.of(context).motion &&
                !usesSoftwareGpuRendering &&
                !MediaQuery.disableAnimationsOf(context),
          ),
        ),
      );
    }
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: ClipRect(
              child: Stack(fit: StackFit.expand, children: layers),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

/// Container-level background and frosted-glass surface for detail, panel,
/// search, and drawer slots. Automatically bypassed on e-ink mode.
class ThemeContainerSurface extends StatelessWidget {
  const ThemeContainerSurface({
    super.key,
    required this.slot,
    required this.child,
    this.borderRadius,
    this.surfaceColor,
    this.enabled = true,
  });

  final String slot;
  final Widget child;
  final BorderRadius? borderRadius;
  final Color? surfaceColor;
  final bool enabled;

  /// Returns the active customized container spec for [slot], or `null` when
  /// e-ink mode is active, [enabled] is false, or the slot is uncustomized.
  static ThemeContainerBackgroundSpec? activeSpecOf(
    BuildContext context,
    String slot, {
    bool enabled = true,
  }) {
    if (!enabled || einkModeNotifier.value) return null;
    final presentation = Theme.of(context).extension<ThemePresentation>();
    final spec = presentation?.containers.forSlot(slot);
    if (spec == null || !spec.hasCustomization) return null;
    return spec;
  }

  @override
  Widget build(BuildContext context) {
    final spec = activeSpecOf(context, slot, enabled: enabled);
    if (spec == null) return child;
    final surface = surfaceColor ?? Theme.of(context).colorScheme.surface;
    final hasImage = spec.path != null && spec.path!.isNotEmpty;
    final cacheWidth =
        (MediaQuery.sizeOf(context).width *
                MediaQuery.devicePixelRatioOf(context))
            .ceil()
            .clamp(1, 1440)
            .toInt();
    final allowBlur =
        !usesSoftwareGpuRendering && PerformanceScope.of(context).blur;
    final Widget? bgImage = hasImage
        ? Image.file(
            File(spec.path!),
            key: ValueKey('theme-container-bg-$slot'),
            fit: BoxFit.cover,
            width: double.infinity,
            height: double.infinity,
            cacheWidth: cacheWidth,
            excludeFromSemantics: true,
            errorBuilder: (_, _, _) => ColoredBox(color: surface),
          )
        : null;
    final Widget veil = ColoredBox(
      color: surface.withValues(alpha: spec.opacity),
    );
    final Widget content = Stack(
      fit: StackFit.passthrough,
      children: [
        if (bgImage != null)
          Positioned.fill(
            child: IgnorePointer(
              child: RepaintBoundary(
                child: spec.blur > 0 && allowBlur
                    ? ImageFiltered(
                        imageFilter: ImageFilter.blur(
                          sigmaX: spec.blur,
                          sigmaY: spec.blur,
                        ),
                        child: bgImage,
                      )
                    : bgImage,
              ),
            ),
          ),
        Positioned.fill(
          child: IgnorePointer(
            child: spec.glassBlur > 0 && allowBlur
                ? BackdropFilter(
                    key: ValueKey('theme-container-glass-$slot'),
                    filter: ImageFilter.blur(
                      sigmaX: spec.glassBlur,
                      sigmaY: spec.glassBlur,
                    ),
                    child: veil,
                  )
                : veil,
          ),
        ),
        child,
      ],
    );
    return borderRadius != null
        ? ClipRRect(borderRadius: borderRadius!, child: content)
        : ClipRect(child: content);
  }
}

class _ThemeEffectLayer extends StatefulWidget {
  const _ThemeEffectLayer({
    super.key,
    required this.colors,
    required this.mode,
    required this.animate,
  });

  final ThemeColors colors;
  final String mode;
  final bool animate;

  @override
  State<_ThemeEffectLayer> createState() => _ThemeEffectLayerState();
}

class _ThemeEffectLayerState extends State<_ThemeEffectLayer>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _motion = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 22),
  );
  bool _appActive = true;
  bool _tickerEnabled = true;

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _appActive = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    _syncAnimation();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tickerEnabled = TickerMode.valuesOf(context).enabled;
    _syncAnimation();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (_appActive == active) return;
    _appActive = active;
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant _ThemeEffectLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncAnimation();
  }

  void _syncAnimation() {
    final shouldAnimate = widget.animate && _appActive && _tickerEnabled;
    if (shouldAnimate && !_motion.isAnimating) {
      _motion.repeat();
    } else if (!shouldAnimate && _motion.isAnimating) {
      _motion.stop();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _motion,
    builder: (context, _) {
      final phase = widget.animate ? _motion.value * math.pi * 2 : math.pi / 4;
      final alignment = Alignment(
        math.sin(phase) * .52,
        math.cos(phase * .72) * .42,
      );
      final gradient = widget.mode == 'gradient'
          ? LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                widget.colors.accent.withValues(alpha: .18),
                widget.colors.card.withValues(alpha: .10),
                Colors.transparent,
              ],
            )
          : RadialGradient(
              center: alignment,
              radius: .95,
              colors: [
                widget.colors.accent.withValues(alpha: .24),
                widget.colors.card.withValues(alpha: .12),
                Colors.transparent,
              ],
              stops: const [0, .58, 1],
            );
      return IgnorePointer(
        child: DecoratedBox(
          key: const ValueKey('theme-effects-gradient'),
          decoration: BoxDecoration(gradient: gradient),
        ),
      );
    },
  );
}
