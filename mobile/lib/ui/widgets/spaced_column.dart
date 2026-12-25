import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

/// A column as wide as its place, with [spacing] between the children that show something. A `Column` puts it around a child of no
/// height too, so a section with nothing to say (a `SizedBox.shrink`) left a double gap where it stood.
class SpacedColumn extends MultiChildRenderObjectWidget {
  const SpacedColumn({super.key, required this.spacing, super.children});

  final double spacing;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderSpacedColumn(spacing);

  @override
  void updateRenderObject(BuildContext context, covariant RenderObject renderObject) =>
      (renderObject as _RenderSpacedColumn).spacing = spacing;
}

class _SpacedParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderSpacedColumn extends RenderBox
    with ContainerRenderObjectMixin<RenderBox, _SpacedParentData>, RenderBoxContainerDefaultsMixin<RenderBox, _SpacedParentData> {
  _RenderSpacedColumn(this._spacing);

  double _spacing;
  set spacing(double value) {
    if (value == _spacing) return;
    _spacing = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _SpacedParentData) child.parentData = _SpacedParentData();
  }

  /// The height of the children one under the other, each [heightOf] high; [place] is told where each one starts.
  double _stack(double Function(RenderBox child) heightOf, [void Function(RenderBox child, double top)? place]) {
    var bottom = 0.0;
    var shown = false;
    for (var child = firstChild; child != null; child = childAfter(child)) {
      final height = heightOf(child);
      final top = height > 0 && shown ? bottom + _spacing : bottom;
      place?.call(child, top);
      if (height > 0) {
        shown = true;
        bottom = top + height;
      }
    }
    return bottom;
  }

  double _widest(double Function(RenderBox child) widthOf) {
    var width = 0.0;
    for (var child = firstChild; child != null; child = childAfter(child)) {
      width = math.max(width, widthOf(child));
    }
    return width;
  }

  @override
  double computeMinIntrinsicWidth(double height) => _widest((child) => child.getMinIntrinsicWidth(double.infinity));

  @override
  double computeMaxIntrinsicWidth(double height) => _widest((child) => child.getMaxIntrinsicWidth(double.infinity));

  @override
  double computeMinIntrinsicHeight(double width) => _stack((child) => child.getMinIntrinsicHeight(width));

  @override
  double computeMaxIntrinsicHeight(double width) => _stack((child) => child.getMaxIntrinsicHeight(width));

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) => defaultComputeDistanceToFirstActualBaseline(baseline);

  BoxConstraints _inner(BoxConstraints constraints) => BoxConstraints.tightFor(width: constraints.maxWidth);

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) =>
      constraints.constrain(Size(constraints.maxWidth, _stack((child) => child.getDryLayout(_inner(constraints)).height)));

  @override
  void performLayout() {
    final inner = _inner(constraints);
    final height = _stack(
      (child) => (child..layout(inner, parentUsesSize: true)).size.height,
      (child, top) => (child.parentData! as _SpacedParentData).offset = Offset(0, top),
    );
    size = constraints.constrain(Size(constraints.maxWidth, height));
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) => defaultHitTestChildren(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) => defaultPaint(context, offset);
}
