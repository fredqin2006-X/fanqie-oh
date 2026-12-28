import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// 仿真卷页：直折线 + 镜像翻页 + 折线两侧渐变阴影。
///
/// 参考了 Legado `SimulationPageDelegate` 的卷页形态（折线从页角划过、翻起的
/// 部分是“纸背”、折线两侧有阴影），但实现是 fqapp 自己的：Legado 把页面
/// 截图成位图再在 Canvas 上画贝塞尔折线，fqapp 的页面是 widget 树，截图
/// 代价大，这里用裁剪 + 镜像变换做同样的视觉效果：
///
/// - 去页被折线切成两部分：未卷部分原样显示，已卷部分镜像翻回折线另一侧
///   当作纸背。纸背透出淡墨，外缘随卷起幅度弯曲。
/// - 折线两侧各一道渐变阴影：去页侧（纸背侧）与来页侧（露出侧）都在折线处
///   最暗、向外淡出。
/// - 折线带一点倾斜：正向从上部或下部起手时倾斜，中间区域及反向保持竖直。
///   倾斜随进度呈正弦变化，起止时折线竖直，不会出现折线越界。
///
/// [progress] 0 表示尚未翻页，1 表示翻完；[forward] 为 true 时从右向左翻。
class ReaderPageCurl extends StatelessWidget {
  final Widget outgoing;
  final Widget incoming;
  final double progress;
  final bool forward;
  final double originY;
  final Color backgroundColor;
  final bool preserveBackdrop;

  const ReaderPageCurl({
    super.key,
    required this.outgoing,
    required this.incoming,
    required this.progress,
    required this.forward,
    this.originY = .5,
    required this.backgroundColor,
    this.preserveBackdrop = false,
  });

  @override
  Widget build(BuildContext context) {
    if (progress <= 0.001) return outgoing;
    if (progress >= 0.999) return incoming;
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        if (size.isEmpty) return outgoing;
        final geo = ReaderPageCurlGeometry(
          size: size,
          progress: progress,
          forward: forward,
          originY: originY,
        );
        final darkPaper = backgroundColor.computeLuminance() < .25;
        // A solid paper wash softens mirrored text, but would bleach the
        // texture or photograph already painted into a custom sheet.
        final textured = preserveBackdrop || backgroundColor.a < 1;
        final back = Color.alphaBlend(
          darkPaper ? const Color(0x0FFFFFFF) : const Color(0x0C000000),
          backgroundColor,
        ).withValues(alpha: textured ? .30 : .79);
        return Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: backgroundColor, child: incoming),
            ClipPath(
              clipper: _CurlPathClipper(geo),
              child: ColoredBox(color: backgroundColor, child: outgoing),
            ),
            Transform(
              transform: geo.reflection,
              child: ClipPath(
                clipper: _CurlPathClipper(geo, flap: true),
                child: ColoredBox(
                  color: backgroundColor,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      outgoing,
                      Positioned.fill(child: ColoredBox(color: back)),
                    ],
                  ),
                ),
              ),
            ),
            CustomPaint(painter: _CurlShadowPainter(geo)),
          ],
        );
      },
    );
  }
}

/// 纯几何：折线、两块裁剪区域、镜像矩阵、两道阴影四边形。无 widget 依赖，
/// 可直接单测。
class ReaderPageCurlGeometry {
  final Size size;
  final double progress;
  final bool forward;
  final double originY;

  ReaderPageCurlGeometry({
    required this.size,
    required double progress,
    required this.forward,
    this.originY = .5,
  }) : progress = progress.clamp(0.0, 1.0);

  // A continuous ramp at the middle third avoids switching corners abruptly.
  // Keep the maximum slope below width / pi so both ends travel monotonically.
  late final double _corner = forward
      ? ((originY - .5).abs() * 6 - 1).clamp(0.0, 1.0)
      : 0;
  late final double _lift = math.sin(math.pi * progress);
  late final double _tilt =
      math.min(size.height * .16, size.width * .27) * _corner * _lift;
  bool get _fromTop => _corner > 0 && originY < .5;

  late final Offset foldTop = forward
      ? Offset(size.width * (1 - progress) + (_fromTop ? 0 : _tilt), 0)
      : Offset(size.width * progress, 0);

  late final Offset foldBottom = forward
      ? Offset(
          size.width * (1 - progress) + (_fromTop ? _tilt : 0),
          size.height,
        )
      : Offset(size.width * progress, size.height);

  // Fade the contact shadow at both endpoints instead of popping a full
  // dark strip into view with the first or last pixel of movement.
  late final double shadowStrength = (_lift * 3.5).clamp(0.0, 1.0);
  late final double _shadowWidth =
      math.min(32.0, size.width * .08) * (.45 + .55 * _lift);

  /// 去页仍可见的区域：折线未卷过去的一侧。
  late final Path visiblePath = _buildVisiblePath();

  Path _buildVisiblePath() {
    final path = Path();
    if (forward) {
      path
        ..moveTo(0, 0)
        ..lineTo(foldTop.dx, 0)
        ..lineTo(foldBottom.dx, size.height)
        ..lineTo(0, size.height)
        ..close();
    } else {
      path
        ..moveTo(foldTop.dx, 0)
        ..lineTo(size.width, 0)
        ..lineTo(size.width, size.height)
        ..lineTo(foldBottom.dx, size.height)
        ..close();
    }
    return path;
  }

  /// 去页被卷起的区域：镜像翻回折线另一侧当作纸背。
  late final Path flapPath = _buildFlapPath();

  Path _buildFlapPath() {
    final outer = forward ? size.width : 0.0;
    final bend = math.min(size.width * .05, 24.0) * _lift;
    return Path()
      ..moveTo(foldTop.dx, 0)
      ..lineTo(outer, 0)
      ..quadraticBezierTo(
        outer + (forward ? -bend : bend),
        size.height / 2,
        outer,
        size.height,
      )
      ..lineTo(foldBottom.dx, size.height)
      ..close();
  }

  /// 沿折线做镜像的仿射矩阵：P' = (I - 2nnᵀ)P + 2(n·B)n，其中 n 是折线
  /// 的单位法向量，B 是折线上的任意一点（这里取底端点）。
  late final Matrix4 reflection = _buildReflection();

  Matrix4 _buildReflection() {
    final d = foldTop - foldBottom;
    final length = d.distance;
    if (length < 0.001) return Matrix4.identity();
    final nx = -d.dy / length;
    final ny = d.dx / length;
    final dot = nx * foldBottom.dx + ny * foldBottom.dy;
    final matrix = Matrix4.identity();
    matrix.setEntry(0, 0, 1 - 2 * nx * nx);
    matrix.setEntry(0, 1, -2 * nx * ny);
    matrix.setEntry(1, 0, -2 * nx * ny);
    matrix.setEntry(1, 1, 1 - 2 * ny * ny);
    matrix.setEntry(0, 3, 2 * dot * nx);
    matrix.setEntry(1, 3, 2 * dot * ny);
    return matrix;
  }

  /// 指向来页露出侧的折线单位法向量：取折线法向量中指向已知露出侧
  /// （正向是右边缘，反向是左边缘）的一支。
  late final Offset _incomingNormal = _normal();

  Offset _normal() {
    final d = foldBottom - foldTop;
    final length = d.distance;
    if (length < .001) return Offset.zero;
    // The line always runs top to bottom. The revealed side is to the
    // right for forward turns even at the first pixels of a corner lift.
    return Offset(d.dy, -d.dx) * ((forward ? 1 : -1) / length);
  }

  /// 来页侧的投影宽度随纸面抬起而增加。
  late final List<Offset> incomingShadowQuad = _buildIncomingShadowQuad();

  List<Offset> _buildIncomingShadowQuad() {
    final n = _incomingNormal * _shadowWidth;
    return [foldTop, foldBottom, foldBottom + n, foldTop + n];
  }

  /// 纸背侧的渐变沿折线向内延伸。
  late final List<Offset> flapShadowQuad = _buildFlapShadowQuad();

  List<Offset> _buildFlapShadowQuad() {
    final n = _incomingNormal * _shadowWidth;
    return [foldTop, foldBottom, foldBottom - n, foldTop - n];
  }

  late final Path incomingShadowPath = _buildShadowPath(incomingShadowQuad);
  late final Path flapShadowPath = _buildShadowPath(flapShadowQuad);

  static Path _buildShadowPath(List<Offset> quad) =>
      Path()..addPolygon(quad, true);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ReaderPageCurlGeometry &&
          other.size == size &&
          other.progress == progress &&
          other.forward == forward &&
          other._fromTop == _fromTop &&
          other._corner == _corner;

  @override
  int get hashCode => Object.hash(size, progress, forward, _fromTop, _corner);
}

class _CurlPathClipper extends CustomClipper<Path> {
  const _CurlPathClipper(this.geo, {this.flap = false});

  final ReaderPageCurlGeometry geo;
  final bool flap;

  @override
  Path getClip(Size size) => flap ? geo.flapPath : geo.visiblePath;

  @override
  bool shouldReclip(covariant _CurlPathClipper oldClipper) =>
      oldClipper.flap != flap || oldClipper.geo != geo;
}

final Paint _curlShadowPaint = Paint();

class _CurlShadowPainter extends CustomPainter {
  final ReaderPageCurlGeometry geo;

  _CurlShadowPainter(this.geo);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    _paintQuad(canvas, geo.incomingShadowQuad, geo.incomingShadowPath, false);
    _paintQuad(canvas, geo.flapShadowQuad, geo.flapShadowPath, true);
  }

  void _paintQuad(Canvas canvas, List<Offset> quad, Path path, bool back) {
    final foldMid = (quad[0] + quad[1]) / 2;
    final outerMid = (quad[2] + quad[3]) / 2;
    final weight = geo.shadowStrength;
    _curlShadowPaint.shader = back
        ? ui.Gradient.linear(
            foldMid,
            outerMid,
            [
              Color.fromRGBO(0, 0, 0, .22 * weight),
              Color.fromRGBO(255, 255, 255, .085 * weight),
              const Color(0x00FFFFFF),
            ],
            const [0, .36, 1],
          )
        : ui.Gradient.linear(
            foldMid,
            outerMid,
            [
              Color.fromRGBO(0, 0, 0, .38 * weight),
              Color.fromRGBO(0, 0, 0, .12 * weight),
              const Color(0x00000000),
            ],
            const [0, .4, 1],
          );
    canvas.drawPath(path, _curlShadowPaint);
  }

  @override
  bool shouldRepaint(covariant _CurlShadowPainter oldDelegate) =>
      oldDelegate.geo != geo;
}
