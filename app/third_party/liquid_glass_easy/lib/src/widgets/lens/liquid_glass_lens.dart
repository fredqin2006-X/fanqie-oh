import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:meta/meta.dart';

import '../components/liquid_glass_lite.dart';
import '../components/liquid_glass_shadow.dart';
import '../liquid_glass_config.dart';
import '../liquid_glass_style.dart';
import '../utils/liquid_glass_flex.dart';
import '../utils/liquid_glass_shape.dart';
import 'liquid_glass_batch.dart';
import 'liquid_glass_lens_scope.dart';
import 'liquid_glass_shaders.dart';
import '../liquid_glass_engine.dart';
import 'render_liquid_glass_lens.dart';

/// A liquid-glass lens you can place **anywhere in the widget tree**.
///
/// Unlike the `children:` slot of `LiquidGlassView`, this lens is
/// layout-driven: it has no position or size parameters — it is exactly
/// where layout puts it and exactly as big as its constraints/[child]
/// make it (wrap it in a `SizedBox` to give it explicit dimensions).
///
/// ## Render modes (resolved automatically)
///
/// * **Impeller** (`ImageFilter.isShaderFilterSupported`): the lens
///   refracts the live backdrop — whatever your app painted behind it.
///   No `LiquidGlassView` and **no background widget needed at all**;
///   drop it over any UI and it works.
/// * **Skia / Web with an ancestor [LiquidGlassView]** that has a
///   `backgroundWidget`: the lens refracts the view's captured
///   background, wherever the lens sits inside the view's `child`.
/// * **Skia / Web without a view (or without a background)**: refraction
///   is impossible, so the lens degrades to a frosted look — backdrop
///   blur + tint + border, no refraction. Set
///   `--dart-define=GLASS_RENDER_DIAGNOSTIC=true` for a one-time debug notice.
///
/// The mode is an implementation detail: the widget tree you write is
/// identical in all three cases.
///
/// ## Lenses inside scrollables (Impeller)
///
/// Android's stretch overscroll effect isolates the scrollable's
/// content into its own compositing layer while the stretch plays. A
/// `BackdropFilter`-based lens inside that layer can no longer see the
/// real backdrop and renders **black** at both scroll edges. Disable
/// the overscroll indicator for scrollables that contain lenses:
///
/// ```dart
/// ScrollConfiguration(
///   behavior: const MaterialScrollBehavior().copyWith(overscroll: false),
///   child: ListView(children: [ ...LiquidGlassLens(...)... ]),
/// )
/// ```
///
/// ```dart
/// SizedBox(
///   width: 220,
///   height: 120,
///   child: LiquidGlassLens(
///     style: const LiquidGlassStyle(
///       shape: LiquidGlassShape.roundedRectangle(cornerRadius: 36),
///     ),
///     child: const Center(child: Text('glass')),
///   ),
/// )
/// ```
class LiquidGlassLens extends StatefulWidget {
  /// The lens's look — its [LiquidGlassShape] (corners + border), its
  /// appearance (tint, blur, saturation) and its refraction (how it bends
  /// the content behind it) — bundled as one [LiquidGlassStyle]. A `null`
  /// `style.shape` falls back to a default continuous rounded rectangle.
  final LiquidGlassStyle style;

  /// Whether the lens is shown. When `false` the glass is disabled (no
  /// backdrop cost) and the [child] is removed, so a hidden lens leaves
  /// nothing behind. The change is instant — there is no built-in
  /// show/hide animation; wrap the lens yourself to animate it.
  final bool visibility;

  /// Override for the Impeller fast-path detection, like
  /// `LiquidGlassView.useImpellerBackdrop`. When null, inherits the
  /// ancestor view's setting, falling back to
  /// `ImageFilter.isShaderFilterSupported`.
  final bool? useImpellerBackdrop;

  /// Content rendered on top of the glass, clipped to the lens shape.
  final Widget? child;

  /// A deformation supplied from **outside**, for a host that computes the
  /// glass's shape itself instead of letting a finger do it.
  ///
  /// With [touch] the lens owns the whole gesture: it listens for pointers
  /// and runs its own spring driver. Some hosts cannot work that way — a
  /// slider thumb or a nav pill is deformed by where it is being carried,
  /// which only the host knows. Passing a deform here skips the listener
  /// and the driver entirely and renders exactly what is given.
  ///
  /// The lens's own box must ALREADY be the deformed size; [restSize] is
  /// what the deformation is measured against, and the shape is evaluated
  /// there and stretched by deformed ÷ rest — so a capsule's caps go
  /// elliptical instead of being re-rounded at each new size.
  ///
  /// Both this and [restSize] must be set for the external path to engage;
  /// either one alone is ignored. Takes precedence over [touch].
  final LiquidGlassFlexDeform? deform;

  /// The undeformed size [deform] is measured against. See [deform].
  final Size? restSize;

  /// Whether the shader folds the captured backdrop's alpha into its own
  /// coverage — **Skia capture path only**, ignored on Impeller.
  ///
  /// `false` (the default) treats the capture as opaque, which is right
  /// for a view whose background is a full page. Set it when the captured
  /// background carries *authored* transparency that must pass through the
  /// glass, such as a slider's track, where opaque treatment renders the
  /// lens's overhang as a dark body.
  final bool honorBackdropAlpha;

  /// **Internal.** How the Impeller shader pass is clipped — see
  /// [LiquidGlassShaderClip]. The default trims the edge at the exact
  /// outline; the package's moving pills — tab bar, slider, switch — pass
  /// `snapped`.
  @internal
  final LiquidGlassShaderClip shaderClip;

  /// Keep an externally clipped, plate-only rounded rectangle's optics in
  /// screen pixels under positive, axis-aligned ancestor scales. The host
  /// owns its foreground clip; rotated lenses keep the regular local optics.
  final bool physicalOptics;

  const LiquidGlassLens({
    super.key,
    this.style = const LiquidGlassStyle(),
    this.visibility = true,
    this.useImpellerBackdrop,
    this.deform,
    this.restSize,
    this.honorBackdropAlpha = false,
    this.shaderClip = LiquidGlassShaderClip.outlineTracked,
    this.physicalOptics = false,
    this.child,
  });

  @override
  State<LiquidGlassLens> createState() => _LiquidGlassLensState();
}

class _LiquidGlassLensState extends State<LiquidGlassLens> {
  /// Optional one-time diagnostic when a lens uses frosted glass.
  static bool _warnedFrostedFallback = false;

  LiquidGlassLitShape get _shape => widget.style.litShape();
  LiquidGlassAppearance get _appearance => widget.style.appearance;
  LiquidGlassRefraction get _refraction => widget.style.refraction;

  ui.FragmentShader? _mainShader;
  ({bool impeller, bool unlit})? _mainShaderKind;
  ui.FragmentShader? _borderShader;

  @override
  void initState() {
    super.initState();
    if (!LiquidGlassShaders.isLoaded) {
      LiquidGlassShaders.ensureLensLoaded().then((_) {
        if (mounted) setState(() {});
      }).catchError((Object _) {});
    }
  }

  void _warnFrostedOnce(String reason) {
    assert(() {
      if (const bool.fromEnvironment('GLASS_RENDER_DIAGNOSTIC') &&
          !_warnedFrostedFallback) {
        _warnedFrostedFallback = true;
        debugPrint(
          'LiquidGlassLens: refraction unavailable ($reason). '
          'Drawing lite glass (frost + tint + rim) instead. Refraction '
          'needs Impeller, or an ancestor LiquidGlassView with a '
          'backgroundWidget on Skia/Web.',
        );
      }
      return true;
    }());
  }

  @override
  Widget build(BuildContext context) {
    final LiquidGlassFlexDeform? given = widget.deform;
    final Size? givenRest = widget.restSize;
    if (given != null && givenRest != null) {
      return _buildGlass(context, given, givenRest);
    }
    return _buildGlass(context, LiquidGlassFlexDeform.none, Size.zero);
  }

  Widget _buildGlass(
    BuildContext context,
    LiquidGlassFlexDeform deform,
    Size restSize,
  ) {
    final bool deformed = !deform.isRest && !restSize.isEmpty;

    final LiquidGlassAppearance appearance = _appearance;
    final LiquidGlassRefraction refraction = _refraction;
    final Widget? content = widget.child;

    final LiquidGlassLitShape shape = _shape;
    final Offset shapeScale =
        deformed ? deform.scaleFrom(restSize) : const Offset(1, 1);
    final Offset clipScale =
        deformed ? deform.clipScaleFrom(restSize) : const Offset(1, 1);

    final LiquidGlassLensScope? scope = LiquidGlassLensScope.maybeOf(context);
    // `true`/`null` (here or on the scope) → prefer Impeller, but only when
    // the shader path is actually supported; explicit `false` forces it off.
    final bool impeller =
        (widget.useImpellerBackdrop ?? scope?.useImpellerBackdrop ?? true) &&
            ui.ImageFilter.isShaderFilterSupported;

    // Lite glass — by the engine switch or this style's own flag: no
    // shader, no capture, the lens draws `LiquidGlassLite`. That is by
    // choice, so no warning.
    final bool lite = LiquidGlassEngine.liteGlass || widget.style.liteGlass;
    LiquidGlassLensRenderMode? mode;
    if (lite) {
      // Falls through to the lite fallback below.
    } else if (impeller) {
      mode = LiquidGlassLensRenderMode.impellerBackdrop;
    } else if (scope != null) {
      mode = LiquidGlassLensRenderMode.skiaCapture;
    } else {
      _warnFrostedOnce('no Impeller and no ancestor LiquidGlassView');
    }

    if (mode == null || !LiquidGlassShaders.isLoadedFor(impeller)) {
      // Lite glass — the chosen look under the switches, the stand-in with
      // no view on Skia, and the brief async shader load on the very first
      // lens of the app's lifetime. If this lens's backend differs from the
      // one preloaded in initState, kick its load and rebuild.
      if (mode != null) {
        LiquidGlassShaders.ensureLensLoaded(impeller).then((_) {
          if (mounted) setState(() {});
        }).catchError((Object _) {});
      }
      return _withAppearanceShadow(
        _LiteGlassFallback(
          shape: shape,
          shapeScale: shapeScale,
          appearance: appearance,
          refraction: refraction,
          visible: widget.visibility,
          child: content == null
              ? null
              : liquidGlassFlexChild(
                  deform: deform,
                  restSize: restSize,
                  child: content,
                ),
        ),
        appearance,
        shape,
      );
    }

    // Specialize only a mathematically absent border/dispersion, never a
    // low-quality approximation. Flex, tint, blur, AA and refraction remain
    // live. A style change back to lit/non-circular glass restores the general
    // program, including on an already-mounted lens.
    final bool unlit = LiquidGlassShaders.canSpecializeUnlit(impeller) &&
        shape.cornerStyle == LiquidGlassCornerStyle.roundedRectangle &&
        shape.specular.thickness == 0 &&
        shape.glow.thickness == 0 &&
        (shape.secondSpecular?.thickness ?? 0) == 0 &&
        refraction.dispersion == 0;
    final shaderKind = (impeller: impeller, unlit: unlit);
    if (_mainShader == null || _mainShaderKind != shaderKind) {
      _mainShader = unlit
          ? LiquidGlassShaders.createUnlitMainShader()
          : LiquidGlassShaders.createMainShader(impeller);
      _mainShaderKind = shaderKind;
    }
    if (mode == LiquidGlassLensRenderMode.skiaCapture) {
      _borderShader ??= LiquidGlassShaders.createBorderShader(false);
    }

    final Size screenSize = MediaQuery.sizeOf(context);
    final double dpr = MediaQuery.devicePixelRatioOf(context);
    // Inside a LiquidGlassBatch: this lens joins the batch's shared backdrop
    // read. The Skia capture path already shares one capture per view, so it
    // has nothing to join.
    final preserveMemberClip = LiquidGlassBatch.preservesMemberClipOf(context);
    final int? backdropId =
        mode == LiquidGlassLensRenderMode.impellerBackdrop &&
                !(preserveMemberClip && appearance.blur > 0)
            ? LiquidGlassBatch.backdropIdOf(context)
            : null;

    // Clip at the deformed lens bounds, scale the content inside it: the
    // child stretches as pixels but can never spill past the glass edge.
    final double clipRadius = liquidGlassClipCornerRadius(shape);
    final Widget? clippedChild = content == null
        ? null
        : ClipRRect(
            // Elliptical while deformed, so the clip follows the stretched
            // outline the shader draws instead of a fixed-radius rounded rect.
            borderRadius: deformed
                ? BorderRadius.all(Radius.elliptical(
                    clipRadius * clipScale.dx, clipRadius * clipScale.dy))
                : BorderRadius.circular(clipRadius),
            child: liquidGlassFlexChild(
              deform: deform,
              restSize: restSize,
              child: content,
            ),
          );

    // Instant show/hide: when hidden the glass paint is skipped
    // (glassEnabled = false, no backdrop cost) and the child is removed
    // entirely, so nothing is left behind.
    final bool visible = widget.visibility;
    return _withAppearanceShadow(
      _RawLiquidGlassLens(
        mode: mode,
        mainShader: _mainShader!,
        borderShader: _borderShader,
        shape: shape,
        shapeScale: shapeScale,
        clipScale: clipScale,
        refraction: refraction,
        appearance: appearance,
        borderAlpha: 1.0,
        glassEnabled: visible,
        honorBackdropAlpha: widget.honorBackdropAlpha,
        screenSize: screenSize,
        devicePixelRatio: dpr,
        backdropId: backdropId,
        preserveBatchedClip: preserveMemberClip,
        shaderClip: widget.shaderClip,
        physicalOptics: widget.physicalOptics,
        scope: scope,
        child: visible ? clippedChild : null,
      ),
      appearance,
      shape,
    );
  }

  /// Wraps [lens] in the appearance's contact shadow, when one is set.
  ///
  /// This sits *inside* [liquidGlassFlexBox]'s positioning, so the ring
  /// takes the **deformed** box as its own: under a flex press it swells,
  /// leans and springs back with the glass instead of staying frozen on
  /// the rest silhouette. The ring's corner defaults to the lens shape's
  /// clip radius, and its visibility composes with the lens's own.
  Widget _withAppearanceShadow(
    Widget lens,
    LiquidGlassAppearance appearance,
    LiquidGlassShape shape,
  ) {
    final LiquidGlassShadow? s = appearance.shadow;
    if (s == null) return lens;
    return LiquidGlassShadow(
      blur: s.blur,
      opacity: s.opacity,
      color: s.color,
      offset: s.offset,
      cornerRadius: s.cornerRadius ?? liquidGlassClipCornerRadius(shape),
      scale: s.scale,
      inset: s.inset,
      visible: s.visible && widget.visibility,
      insideGlass: s.insideGlass,
      child: lens,
    );
  }
}

class _RawLiquidGlassLens extends SingleChildRenderObjectWidget {
  final LiquidGlassLensRenderMode mode;
  final ui.FragmentShader mainShader;
  final ui.FragmentShader? borderShader;
  final LiquidGlassLitShape shape;
  final Offset shapeScale;
  final Offset clipScale;
  final LiquidGlassRefraction refraction;
  final LiquidGlassAppearance appearance;
  final double borderAlpha;
  final bool glassEnabled;
  final bool honorBackdropAlpha;
  final Size screenSize;
  final double devicePixelRatio;
  final int? backdropId;
  final bool preserveBatchedClip;
  final LiquidGlassShaderClip shaderClip;
  final bool physicalOptics;
  final LiquidGlassLensScope? scope;

  const _RawLiquidGlassLens({
    required this.mode,
    required this.mainShader,
    required this.borderShader,
    required this.shape,
    required this.shapeScale,
    required this.clipScale,
    required this.refraction,
    required this.appearance,
    required this.borderAlpha,
    required this.glassEnabled,
    required this.honorBackdropAlpha,
    required this.screenSize,
    required this.devicePixelRatio,
    required this.backdropId,
    required this.preserveBatchedClip,
    required this.shaderClip,
    required this.physicalOptics,
    required this.scope,
    super.child,
  });

  @override
  RenderObject createRenderObject(BuildContext context) {
    return RenderLiquidGlassLens(
      mode: mode,
      mainShader: mainShader,
      borderShader: borderShader,
      shape: shape,
      shapeScale: shapeScale,
      clipScale: clipScale,
      refraction: refraction,
      appearance: appearance,
      borderAlpha: borderAlpha,
      glassEnabled: glassEnabled,
      honorBackdropAlpha: honorBackdropAlpha,
      screenSize: screenSize,
      devicePixelRatio: devicePixelRatio,
      backdropId: backdropId,
      preserveBatchedClip: preserveBatchedClip,
      shaderClip: shaderClip,
      physicalOptics: physicalOptics,
      captureRevision: scope?.captureRevision,
      currentImage: scope?.currentImage,
      captureFallback: scope?.captureFallback,
      backgroundRenderBox: scope?.backgroundRenderBox,
    );
  }

  @override
  void updateRenderObject(
      BuildContext context, RenderLiquidGlassLens renderObject) {
    renderObject
      ..mode = mode
      ..mainShader = mainShader
      ..borderShader = borderShader
      ..shape = shape
      ..shapeScale = shapeScale
      ..clipScale = clipScale
      ..refraction = refraction
      ..appearance = appearance
      ..borderAlpha = borderAlpha
      ..glassEnabled = glassEnabled
      ..honorBackdropAlpha = honorBackdropAlpha
      ..screenSize = screenSize
      ..devicePixelRatio = devicePixelRatio
      ..backdropId = backdropId
      ..preserveBatchedClip = preserveBatchedClip
      ..shaderClip = shaderClip
      ..physicalOptics = physicalOptics
      ..captureRevision = scope?.captureRevision
      ..currentImage = scope?.currentImage
      ..captureFallback = scope?.captureFallback
      ..backgroundRenderBox = scope?.backgroundRenderBox;
  }
}

/// The shader-free glass: [LiquidGlassLite] reading the backdrop for its
/// frost, with the lens's tint under the content and the rim painted over.
/// Clipped to the outline like the shader path clips its child. Worn under
/// the `LiquidGlassEngine` switches and `LiquidGlassStyle.liteGlass`, with
/// no view on Skia, and while the shaders load.
class _LiteGlassFallback extends StatelessWidget {
  final LiquidGlassLitShape shape;
  final LiquidGlassAppearance appearance;
  final LiquidGlassRefraction refraction;
  final bool visible;

  /// Deformed size / rest size; `(1,1)` when undeformed.
  final Offset shapeScale;
  final Widget? child;

  const _LiteGlassFallback({
    required this.shape,
    required this.appearance,
    required this.refraction,
    required this.visible,
    this.shapeScale = const Offset(1, 1),
    this.child,
  });

  @override
  Widget build(BuildContext context) {
    if (!visible) return const SizedBox.shrink();

    // The tint is the lite's own, a fill of the shape. The rim is painted
    // over the finished surface and reads nothing, so the frost's read is
    // the only one a lite lens costs.
    return liquidGlassClip(
      shape: shape,
      shapeScale: shapeScale,
      child: LiquidGlassLite(
        shape: shape,
        shapeScale: shapeScale,
        blur: appearance.blur,
        magnification: refraction.magnification,
        color: appearance.color,
        child: child,
      ),
    );
  }
}
