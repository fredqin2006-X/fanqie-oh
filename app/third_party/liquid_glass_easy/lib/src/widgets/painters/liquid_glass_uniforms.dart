import 'dart:ui' as ui;
import 'package:flutter/material.dart';

import '../utils/liquid_glass_light.dart';
import '../utils/liquid_glass_shape.dart';

/// Single source of truth for the liquid-glass fragment-shader uniform
/// block.
///
/// The same uniform layout is shared by **three** call sites that
/// previously each hand-copied the `setFloat(i++, ...)` sequence in the
/// exact order the `.frag` declares its uniforms:
///
///  1. `LiquidGlassPainter`        — Skia main pass        (scale `1.0`)
///  2. `LiquidGlassBorderPainter`  — Skia blur border pass (scale `1.0`)
///  3. `_setMainShaderUniformsForBackdrop` — Impeller path (scale `dpr`)
///
/// Keeping the order in one function makes Impeller↔Skia drift
/// structurally impossible: reorder/add a uniform here once and all
/// three paths stay in sync.
///
/// ## Scale
/// Spatial uniforms (resolution, touch, lens size, corner radius,
/// distortion thickness, border width) are multiplied by [scale].
/// The Skia paths bind the shader via `Paint.shader` and run in
/// **logical** pixels, so they pass `scale: 1.0`. The Impeller path
/// binds via `ImageFilter.shader`, where `FlutterFragCoord()` returns
/// **physical** pixels, so it passes `scale: devicePixelRatio`. Callers
/// always provide logical values; the physical conversion lives here.
///
/// ## Border shader variant
/// The border shader (`liquid_glass_border.frag`) carries the same
/// uniforms as the main shader up to and including `u_lensColor` — the rim
/// lifts from the tinted glass, so that pass needs the tint too — but not
/// `u_honorBackdropAlpha` / `u_shapeAaPx`. Pass [includeLensColor] `true`
/// for both and [includeShapeAa] `false` for the border shader.
///
/// ## Sampler
/// This function only writes the `setFloat` uniforms. The image sampler
/// (`u_texture_input`) is intentionally **not** bound here: the Skia
/// paths bind a captured image (`setImageSampler`), while the Impeller
/// path lets `BackdropFilter` feed the live backdrop automatically. The
/// caller owns that decision.
void packLiquidGlassUniforms(
  ui.FragmentShader shader, {
  required LiquidGlassLitShape shape,
  required double scale,
  required Size resolution,
  required Offset lensPosition,
  required double lensWidth,
  required double lensHeight,
  required double magnification,

  /// How hard the edge bends the backdrop (`1.0` = no bending).
  required double refractionIndex,

  /// Effective (anim-adjusted) bending band width, in logical px.
  required double refractionWidth,

  /// Whether this pass draws the border. `false` sends both lights'
  /// thicknesses as zero, as the blur path does for the main pass.
  required bool drawBorder,
  required double borderAlpha,
  required double dispersion,
  required double saturation,

  /// Whether to emit the four `u_lensColor` floats. `true` for the main
  /// shader and the border shader alike; `false` only for a shader that has
  /// no such uniform.
  required bool includeLensColor,
  Color lensColor = const Color(0x00000000),

  /// Whether to emit `u_honorBackdropAlpha` and `u_shapeAaPx`, the two
  /// uniforms only the main shader declares. `false` for the border shader,
  /// or its uniform array overflows by exactly those two floats.
  bool includeShapeAa = true,

  /// Whether the shader should fold the sampled backdrop's alpha into the
  /// lens coverage. `true` on the Skia capture path (the bound snapshot
  /// has meaningful authored transparency); `false` on the Impeller path
  /// (the live backdrop's alpha is not a transparency signal and reads 0
  /// over dark regions). Only emitted for the main shader — the border
  /// shader has no coverage step and no such uniform.
  bool honorBackdropAlpha = true,

  /// Deformed size ÷ rest size, when a touch deformation is running.
  ///
  /// [Offset.zero] and `(1, 1)` both mean "undeformed"; anything else makes
  /// the shader evaluate the shape at its REST size in a domain divided by
  /// this, so a stretched circle reads as an ellipse rather than growing
  /// flat runs. Never scaled by [scale] — it is a ratio, not a length.
  Offset shapeScale = const Offset(1, 1),

  /// Parent-space rectangle the bound texture covers, in logical px.
  /// Defaults (offset `(0,0)`, size == [resolution]) reproduce the old
  /// full-frame `refrPx / u_resolution` sampling. The Impeller path always
  /// samples the full live backdrop, so it leaves these at the defaults.
  Offset imageOffset = Offset.zero,
  Size? imageSize,

  /// Lens-space → shader-space affine map for a lens under an ancestor
  /// transform (scale / rotation): row-major linear part `[[a,b],[c,d]]`
  /// plus [xformOffset], its translation in logical px. Identity — the
  /// default — is every untransformed lens. "Shader space" is the screen on
  /// Impeller and the captured view on Skia; both shaders take the map.
  double xformA = 1,
  double xformB = 0,
  double xformC = 0,
  double xformD = 1,
  Offset xformOffset = Offset.zero,
}) {
  final double cornerRadius = shape.cornerRadius;
  // The shape type alone selects the corner SDF in the shader:
  // 2 = continuous (capsule), 1 = squircle (full smoothing), 0 = circular.
  final double cornerStyle = liquidGlassCornerStyle(shape);

  int i = 0;
  // u_resolution
  shader.setFloat(i++, resolution.width * scale);
  shader.setFloat(i++, resolution.height * scale);
  // u_touch (lens top-left)
  shader.setFloat(i++, lensPosition.dx * scale);
  shader.setFloat(i++, lensPosition.dy * scale);

  // u_lensWidth / u_lensHeight
  shader.setFloat(i++, lensWidth * scale);
  shader.setFloat(i++, lensHeight * scale);
  // u_cornerRadius
  shader.setFloat(i++, cornerRadius * scale);
  // u_cornerStyle (0 = circular, 1 = squircle, 2 = continuous — never scaled)
  shader.setFloat(i++, cornerStyle);

  // u_warp = (magnification, refractionIndex, refractionWidthPx,
  // dispersion)
  shader.setFloat(i++, magnification);
  shader.setFloat(i++, refractionIndex);
  shader.setFloat(i++, refractionWidth * scale);
  shader.setFloat(i++, dispersion);

  // Both thicknesses are logical px, sent verbatim: the shader expands each
  // into its light's own band.
  final double specularThickness = drawBorder ? shape.specular.thickness : 0;
  final double glowThickness = drawBorder ? shape.glow.thickness : 0;
  // u_borderWidth — the specular's thickness.
  shader.setFloat(i++, specularThickness * scale);
  // u_borderAlpha
  shader.setFloat(i++, borderAlpha);

  // u_specularColor, u_glowColor
  i = packLiquidGlassLightColor(shader, i, shape.specular.color);
  i = packLiquidGlassLightColor(shader, i, shape.glow.color);

  // u_lensColor
  if (includeLensColor) {
    shader.setFloat(i++, lensColor.r);
    shader.setFloat(i++, lensColor.g);
    shader.setFloat(i++, lensColor.b);
    shader.setFloat(i++, lensColor.a);
  }

  // u_packA = (specularIntensity, saturation, glowIntensity, glowThickness)
  shader.setFloat(i++, shape.specular.intensity);
  shader.setFloat(i++, saturation);
  shader.setFloat(i++, shape.glow.intensity);
  shader.setFloat(i++, glowThickness * scale);
  // u_packB = (specularAngle, specularSpread, borderSharpness, glowAngle)
  shader.setFloat(i++, shape.specular.angle);
  shader.setFloat(i++, shape.specular.spread);
  shader.setFloat(i++, shape.specular.sharpness);
  shader.setFloat(i++, shape.glow.angle);

  // u_packC, u_specular2, u_specular2Color, u_lightOpposite — on both the
  // main and border shaders, right after u_packB, before the image rect.
  i = packLiquidGlassSecondSpecular(shader, i, shape,
      scale: scale,
      drawBorder: drawBorder);

  // u_imageOffset / u_imageSize — present on BOTH shaders, so always
  // written. Scaled like the other spatial uniforms.
  final Size imgSize = imageSize ?? resolution;
  shader.setFloat(i++, imageOffset.dx * scale);
  shader.setFloat(i++, imageOffset.dy * scale);
  shader.setFloat(i++, imgSize.width * scale);
  shader.setFloat(i++, imgSize.height * scale);

  // u_honorBackdropAlpha + u_shapeAaPx — main shader only (the border
  // shader declares neither, so writing them there would overflow its
  // uniform array).
  if (includeShapeAa) {
    shader.setFloat(i++, honorBackdropAlpha ? 1.0 : 0.0);
    // u_shapeAaPx — edge-AA band width in fragment px = one logical pixel.
    // `scale` is 1.0 on Skia (logical-px shader) and dpr on Impeller
    // (physical-px shader), so the coverage ramp is the same physical width
    // on both backends.
    shader.setFloat(i++, scale);
  }

  // u_shapeScale — last uniform the BORDER shader declares. A ratio, so it
  // is deliberately not multiplied by `scale`.
  shader.setFloat(i++, shapeScale.dx == 0 ? 1.0 : shapeScale.dx);
  shader.setFloat(i++, shapeScale.dy == 0 ? 1.0 : shapeScale.dy);

  // u_xformRow / u_xformOff — the ancestor-transform map, LAST on both
  // shaders. The linear part is a ratio; the translation is a position,
  // so it scales like every other one.
  shader.setFloat(i++, xformA);
  shader.setFloat(i++, xformB);
  shader.setFloat(i++, xformC);
  shader.setFloat(i++, xformD);
  shader.setFloat(i++, xformOffset.dx * scale);
  shader.setFloat(i++, xformOffset.dy * scale);
}

/// Writes `u_packC` (glowSpread, specular2Intensity, 0, 0),
/// `u_specular2` (thickness, sharpness, angle, spread), `u_specular2Color`
/// and `u_lightOpposite` (specular, glow, second specular, 0) from [shape]
/// at [index], and returns the next free index. No second specular, or [drawBorder] false, writes a zero
/// thickness, which the shader skips.
int packLiquidGlassSecondSpecular(
  ui.FragmentShader shader,
  int index,
  LiquidGlassLitShape shape, {
  required double scale,
  required bool drawBorder,
}) {
  final LiquidGlassLight? second = shape.secondSpecular;
  shader.setFloat(index++, shape.glow.spread);
  shader.setFloat(index++, second?.intensity ?? 0);
  shader.setFloat(index++, 0);
  shader.setFloat(index++, 0);
  shader.setFloat(
      index++, drawBorder && second != null ? second.thickness * scale : 0);
  shader.setFloat(index++, second?.sharpness ?? 0);
  shader.setFloat(index++, second?.angle ?? 0);
  shader.setFloat(index++, second?.spread ?? 0);
  index = packLiquidGlassLightColor(shader, index, second?.color);
  shader.setFloat(index++, shape.specular.oppositeIntensity);
  shader.setFloat(index++, shape.glow.oppositeIntensity);
  shader.setFloat(index++, second?.oppositeIntensity ?? 1);
  shader.setFloat(index++, 0);
  return index;
}

/// Writes one light's colour as a straight-alpha vec4 (r, g, b, a) at
/// [index], and returns the next free index. A `null` colour is all zero:
/// alpha 0 is how the shader reads "keep the picked-up colour".
int packLiquidGlassLightColor(
    ui.FragmentShader shader, int index, Color? color) {
  shader.setFloat(index++, color?.r ?? 0);
  shader.setFloat(index++, color?.g ?? 0);
  shader.setFloat(index++, color?.b ?? 0);
  shader.setFloat(index++, color?.a ?? 0);
  return index;
}
