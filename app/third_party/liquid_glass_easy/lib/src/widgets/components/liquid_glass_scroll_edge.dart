import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../lens/liquid_glass_batch.dart';
import 'scroll_edge_input_group.dart';

enum LiquidGlassEdge { top, bottom }

enum LiquidGlassScrollEdgeStyle { soft, hard }

class LiquidGlassScrollEdge extends StatefulWidget {
  final LiquidGlassEdge edge;
  final double? height;
  final Color color;
  final double blur;
  final Curve curve;
  static const Curve defaultBlurCurve = Curves.easeInQuart;
  final Curve blurCurve;
  final LiquidGlassScrollEdgeStyle style;
  final Widget? child;

  const LiquidGlassScrollEdge({
    super.key,
    this.edge = LiquidGlassEdge.bottom,
    this.height,
    this.color = const Color(0x8A000000),
    this.blur = 5,
    this.curve = Curves.easeInOut,
    this.blurCurve = defaultBlurCurve,
    this.style = LiquidGlassScrollEdgeStyle.soft,
    this.child,
  });

  @override
  State<LiquidGlassScrollEdge> createState() => _LiquidGlassScrollEdgeState();
}

class _LiquidGlassScrollEdgeState extends State<LiquidGlassScrollEdge> {
  static const double _kBottomSigmaNudge = 0.01;

  Widget? _featherCache;
  bool? _featherCacheTop;
  Curve? _featherCacheCurve;
  ui.ImageFilter? _filterCache;
  double? _filterCacheSigma;

  double _sigma(bool top) =>
      top ? widget.blur : widget.blur + _kBottomSigmaNudge;

  /// Reuses the same [ui.ImageFilter] instance for an unchanged sigma so the
  /// backdrop render object can skip repainting when only the tint animates.
  ui.ImageFilter _filterFor(double sigma) {
    final cached = _filterCache;
    if (cached != null && _filterCacheSigma == sigma) return cached;
    _filterCacheSigma = sigma;
    return _filterCache = ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma);
  }

  LinearGradient _rampGradient(Color color, bool top, Curve falloff) {
    const int stopsCount = 8;
    final List<double> stops = <double>[];
    final List<Color> colors = <Color>[];
    for (int i = 0; i < stopsCount; i++) {
      final double t = i / (stopsCount - 1);
      stops.add(t);
      final double k = 1.0 - falloff.transform(t);
      colors.add(color.withValues(alpha: color.a * k));
    }
    return LinearGradient(
      begin: top ? Alignment.topCenter : Alignment.bottomCenter,
      end: top ? Alignment.bottomCenter : Alignment.topCenter,
      colors: colors,
      stops: stops,
    );
  }

  Widget _featherMask(bool top) {
    final Curve curve = widget.blurCurve;
    final Widget? cached = _featherCache;
    if (cached != null &&
        _featherCacheTop == top &&
        _featherCacheCurve == curve) {
      return cached;
    }
    _featherCacheTop = top;
    _featherCacheCurve = curve;
    return _featherCache = DecoratedBox(
      decoration: BoxDecoration(
        gradient: _rampGradient(const Color(0xFF000000), top, curve),
        backgroundBlendMode: BlendMode.dstIn,
      ),
      child: const SizedBox.expand(),
    );
  }

  Widget _blurPass(bool top) {
    final sigma = _sigma(top);
    final filter = _filterFor(sigma);
    final mask = widget.style == LiquidGlassScrollEdgeStyle.soft
        ? _featherMask(top)
        : const SizedBox.expand();
    return ClipRect(
      child: LiquidGlassScrollEdgeGroup.contains(context)
          ? LiquidGlassEdgeBackdrop(
              filter: filter,
              sigma: sigma,
              bottom: !top,
              child: mask,
            )
          : LiquidGlassBatchBackdropFilter(filter: filter, child: mask),
    );
  }

  Widget _buildStyled(BuildContext context, Color fade, bool top) {
    final Widget tint = DecoratedBox(
      decoration:
          BoxDecoration(gradient: _rampGradient(fade, top, widget.curve)),
    );
    if (widget.blur <= 0) return tint;
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        _blurPass(top),
        tint,
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool top = widget.edge == LiquidGlassEdge.top;
    final Widget band = _buildStyled(context, widget.color, top);
    final Widget result = Stack(
      fit: StackFit.expand,
      children: [
        IgnorePointer(child: band),
        if (widget.child != null) widget.child!,
      ],
    );
    if (widget.height != null) {
      return SizedBox(
        height: widget.height,
        width: double.infinity,
        child: result,
      );
    }
    return result;
  }
}
