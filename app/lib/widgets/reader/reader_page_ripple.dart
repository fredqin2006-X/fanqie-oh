import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../services/reader_preferences.dart';

/// A stationary pair of page surfaces, with a separately compiled effect.
/// The two textures are captured once per turn, never on animation ticks.
class ReaderPageRipple extends StatefulWidget {
  const ReaderPageRipple({
    super.key,
    required this.outgoing,
    required this.incoming,
    required this.progress,
    required this.forward,
    required this.onReady,
    required this.style,
    this.originY = 0.5,
    this.backgroundColor = const Color(0xFFFFFFFF),
  });

  final ReaderPageTurnStyle style;
  final Widget outgoing;
  final Widget incoming;
  final Animation<double> progress;
  final bool forward;
  final Color backgroundColor;

  /// Touch height in page coordinates. Edge touches bow the advancing rim.
  final double originY;
  final VoidCallback onReady;

  static final _programs = <ReaderPageTurnStyle, Future<ui.FragmentProgram>>{};

  /// Compile only the selected effect while the reader is idle.
  static Future<ui.FragmentProgram> preload(ReaderPageTurnStyle style) =>
      _programs.putIfAbsent(
        style,
        () => ui.FragmentProgram.fromAsset(style.shaderAsset),
      );

  @override
  State<ReaderPageRipple> createState() => _ReaderPageRippleState();
}

class _ReaderPageRippleState extends State<ReaderPageRipple> {
  final _outgoingKey = GlobalKey();
  final _incomingKey = GlobalKey();
  ui.Image? _outgoing;
  ui.Image? _incoming;
  ui.FragmentShader? _shader;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_capture());
  }

  Future<void> _capture() async {
    ui.Image? outgoing;
    ui.Image? incoming;
    ui.FragmentShader? shader;
    try {
      // Start the program lookup and the paint frame together so a program
      // that still has to compile overlaps with the frame where the page
      // boundaries paint, rather than adding another blank frame after it.
      final programFuture = ReaderPageRipple.preload(widget.style);
      final firstPaint = WidgetsBinding.instance.endOfFrame;
      final program = await programFuture;
      // Both boundaries must paint, including the incoming page underneath.
      await firstPaint;
      if (!mounted) return;
      final oldBoundary =
          _outgoingKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final newBoundary =
          _incomingKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      // Bound both image allocations on tablets as well as high-DPR phones.
      final area = math.max(
        1.0,
        oldBoundary.size.width * oldBoundary.size.height,
      );
      final ratio = math.min(
        MediaQuery.devicePixelRatioOf(context).clamp(1.0, 2.0),
        math.sqrt(2000000 / area),
      );
      // Queue both snapshots before awaiting the raster thread. Keep the async
      // API so allocation/context failures still reach the fade fallback, and
      // release a successful snapshot if the other one fails.
      final images = await Future.wait<ui.Image>(
        [
          Future<ui.Image>.sync(() => oldBoundary.toImage(pixelRatio: ratio)),
          Future<ui.Image>.sync(() => newBoundary.toImage(pixelRatio: ratio)),
        ],
        eagerError: false,
        cleanUp: (image) => image.dispose(),
      );
      outgoing = images[0];
      incoming = images[1];
      if (!mounted) return;
      shader = program.fragmentShader();
      shader.setImageSampler(0, outgoing);
      shader.setImageSampler(1, incoming);
      setState(() {
        _outgoing = outgoing;
        _incoming = incoming;
        _shader = shader;
      });
      // Ownership moved to this state; finally only disposes abandoned work.
      outgoing = null;
      incoming = null;
      shader = null;
      widget.onReady();
    } catch (error, stack) {
      if (!mounted) return;
      debugPrint('Reader ${widget.style.name} unavailable: $error\n$stack');
      setState(() => _failed = true);
      // A failed capture must still settle/commit or cancel the turn.
      widget.onReady();
    } finally {
      shader?.dispose();
      outgoing?.dispose();
      incoming?.dispose();
    }
  }

  @override
  void dispose() {
    _shader?.dispose();
    _outgoing?.dispose();
    _incoming?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shader = _shader;
    if (shader != null) {
      return CustomPaint(
        painter: _RipplePainter(
          shader: shader,
          progress: widget.progress,
          forward: widget.forward,
          originY: widget.originY,
          backgroundColor: widget.backgroundColor,
        ),
        child: const SizedBox.expand(),
      );
    }
    if (_failed) {
      return Stack(
        fit: StackFit.expand,
        children: [
          widget.outgoing,
          FadeTransition(opacity: widget.progress, child: widget.incoming),
        ],
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(key: _incomingKey, child: widget.incoming),
        RepaintBoundary(key: _outgoingKey, child: widget.outgoing),
      ],
    );
  }
}

class _RipplePainter extends CustomPainter {
  _RipplePainter({
    required this.shader,
    required this.progress,
    required this.forward,
    required this.originY,
    required this.backgroundColor,
  }) : super(repaint: progress);

  final ui.FragmentShader shader;
  final Animation<double> progress;
  final bool forward;
  final double originY;
  final Color backgroundColor;

  @override
  void paint(Canvas canvas, Size size) {
    shader
      ..setFloat(0, size.width)
      ..setFloat(1, size.height)
      ..setFloat(2, progress.value.clamp(0.0, 1.0))
      ..setFloat(3, forward ? 1 : 0)
      ..setFloat(4, originY.clamp(0.0, 1.0))
      ..setFloat(5, backgroundColor.r)
      ..setFloat(6, backgroundColor.g)
      ..setFloat(7, backgroundColor.b);
    canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
  }

  @override
  bool shouldRepaint(_RipplePainter oldDelegate) =>
      shader != oldDelegate.shader ||
      progress != oldDelegate.progress ||
      forward != oldDelegate.forward ||
      originY != oldDelegate.originY ||
      backgroundColor != oldDelegate.backgroundColor;
}
