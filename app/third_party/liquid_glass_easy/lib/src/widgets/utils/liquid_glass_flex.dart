import 'dart:math' as math;

import 'package:flutter/widgets.dart';

@immutable
class LiquidGlassFlexDeform {
  final double left;
  final double right;
  final double top;
  final double bottom;
  final double childScaleX;
  final double childScaleY;
  final double childTranslateX;
  final double childTranslateY;
  final double pressAmount;

  const LiquidGlassFlexDeform({
    required this.left,
    required this.right,
    required this.top,
    required this.bottom,
    required this.childScaleX,
    required this.childScaleY,
    required this.childTranslateX,
    required this.childTranslateY,
    required this.pressAmount,
  });

  static const LiquidGlassFlexDeform none = LiquidGlassFlexDeform(
    left: 0,
    right: 0,
    top: 0,
    bottom: 0,
    childScaleX: 1,
    childScaleY: 1,
    childTranslateX: 0,
    childTranslateY: 0,
    pressAmount: 0,
  );

  Matrix4 get childTransform => Matrix4(
        childScaleX, 0, 0, 0,
        0, childScaleY, 0, 0,
        0, 0, 1, 0,
        childTranslateX, childTranslateY, 0, 1,
      );

  bool get isRest =>
      left == 0 &&
      right == 0 &&
      top == 0 &&
      bottom == 0 &&
      childScaleX == 1 &&
      childScaleY == 1 &&
      childTranslateX == 0 &&
      childTranslateY == 0;

  double get widthDelta => left + right;
  double get heightDelta => top + bottom;

  Size sizeFrom(Size rest) => Size(
        math.max(0.0, rest.width + widthDelta),
        math.max(0.0, rest.height + heightDelta),
      );

  Offset scaleFrom(Size rest) {
    if (rest.isEmpty) return const Offset(1, 1);
    final Size d = sizeFrom(rest);
    return Offset(
      d.width <= 0 ? 1.0 : d.width / rest.width,
      d.height <= 0 ? 1.0 : d.height / rest.height,
    );
  }

  Offset clipScaleFrom(Size rest) => scaleFrom(rest);

  Offset get originShift => Offset(-left, -top);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LiquidGlassFlexDeform &&
          other.left == left &&
          other.right == right &&
          other.top == top &&
          other.bottom == bottom &&
          other.childScaleX == childScaleX &&
          other.childScaleY == childScaleY &&
          other.childTranslateX == childTranslateX &&
          other.childTranslateY == childTranslateY &&
          other.pressAmount == pressAmount;

  @override
  int get hashCode => Object.hash(left, right, top, bottom, childScaleX,
      childScaleY, childTranslateX, childTranslateY, pressAmount);
}

Widget liquidGlassFlexChild({
  required Widget child,
  required LiquidGlassFlexDeform deform,
  required Size restSize,
}) {
  if (restSize.isEmpty) return child;
  return OverflowBox(
    alignment: Alignment.topLeft,
    minWidth: restSize.width,
    maxWidth: restSize.width,
    minHeight: restSize.height,
    maxHeight: restSize.height,
    child: Transform(
      transform: deform.childTransform,
      child: child,
    ),
  );
}
