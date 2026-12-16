// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/animation.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/src/foundation/_features.dart';
import 'package:flutter/src/rendering/_hit_test_regions.dart';
import 'package:flutter_test/flutter_test.dart';

import '../services/fake_platform_views.dart';
import 'rendering_tester.dart';

Rect _ltwh(double l, double t, double w, double h) => Rect.fromLTWH(l, t, w, h);
Rect _ltrb(double l, double t, double r, double b) => Rect.fromLTRB(l, t, r, b);

/// Places [child] at [rect] inside a [RenderStack].
RenderBox _at(Rect rect, RenderBox child) {
  child.parentData = StackParentData()
    ..left = rect.left
    ..top = rect.top
    ..width = rect.width
    ..height = rect.height;
  return child;
}

RenderBox _targetAt(Rect rect, {HitTestBehavior behavior = HitTestBehavior.opaque}) =>
    _at(rect, _hitTarget(behavior: behavior));

RenderBox _pvAt(
  Rect rect,
  int viewId, {
  PlatformViewHitTestBehavior behavior = PlatformViewHitTestBehavior.opaque,
}) => _at(rect, _platformView(viewId, hitTestBehavior: behavior));

RenderStack _stack(List<RenderBox> children, {Clip clipBehavior = Clip.hardEdge}) =>
    RenderStack(textDirection: TextDirection.ltr, clipBehavior: clipBehavior, children: children);

RenderStack _pvStack(int viewId, List<RenderBox> overlays, {double size = 400}) =>
    _stack([_pvAt(_ltwh(0, 0, size, size), viewId), ...overlays]);

RenderBox _translated(double dx, double dy, RenderBox child) =>
    RenderTransform(transform: Matrix4.translationValues(dx, dy, 0), child: child);

RenderConstrainedOverflowBox _overflowBox(double w, double h, RenderBox child) =>
    RenderConstrainedOverflowBox(
      alignment: Alignment.topLeft,
      minWidth: w,
      maxWidth: w,
      minHeight: h,
      maxHeight: h,
      child: child,
    );

RenderBox _translatedClipRect(
  double dx,
  double dy,
  RenderBox child, {
  Clip clipBehavior = Clip.hardEdge,
}) {
  return RenderClipRect(clipBehavior: clipBehavior, child: _translated(dx, dy, child));
}

RenderBox _clippedAway(RenderBox child) => _translatedClipRect(200, 200, child);

PlatformViewRenderBox _platformView(
  int viewId, {
  PlatformViewHitTestBehavior hitTestBehavior = PlatformViewHitTestBehavior.opaque,
}) => PlatformViewRenderBox(
  controller: FakePlatformViewController(viewId),
  hitTestBehavior: hitTestBehavior,
  gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
);

void _setInvisiblePlatformViews(Set<int> invisibleIds) {
  debugIsInvisiblePlatformViewOverride = invisibleIds.contains;
  addTearDown(() => debugIsInvisiblePlatformViewOverride = null);
}

void _expectByteIdentical(Float64List actual, Float64List expected, {String? reason}) {
  expect(
    actual.buffer.asUint8List(actual.offsetInBytes, actual.lengthInBytes),
    equals(expected.buffer.asUint8List(expected.offsetInBytes, expected.lengthInBytes)),
    reason: reason,
  );
}

void _expectPrunedRegions(
  RenderObject root,
  Float64List? expected, {
  required List<_CountingVisitChildrenBox> pruned,
  bool byteIdentical = false,
  String? reason,
}) {
  for (final box in pruned) {
    box.visitChildrenCount = 0;
  }
  final Float64List? withEarlyStop = computeHitTestRegions(root);
  expect(withEarlyStop, equals(expected), reason: reason);
  for (final box in pruned) {
    expect(box.visitChildrenCount, 0, reason: reason);
  }

  final Float64List? withoutEarlyStop = computeHitTestRegions(root, enableEarlyStop: false);
  expect(withEarlyStop, equals(withoutEarlyStop), reason: reason);
  if (byteIdentical && withEarlyStop != null && withoutEarlyStop != null) {
    _expectByteIdentical(withEarlyStop, withoutEarlyStop, reason: reason);
  }
  for (final box in pruned) {
    expect(box.visitChildrenCount, 1, reason: reason);
  }
}

RenderBox _hitTarget({HitTestBehavior behavior = HitTestBehavior.opaque}) =>
    RenderPointerListener(behavior: behavior);

Iterable<HitTestTarget> _hitTargetsAt(RenderBox box, Offset position) {
  final result = BoxHitTestResult();
  box.hitTest(result, position: position);
  return result.path.map((HitTestEntry entry) => entry.target);
}

/// A sliver that is [height] long on the main axis and shows [child].
RenderSliver _sliver(double height, RenderBox child) {
  return RenderSliverToBoxAdapter(
    child: RenderConstrainedBox(
      additionalConstraints: BoxConstraints.tightFor(height: height),
      child: child,
    ),
  );
}

/// [viewport] filling the screen over platform view 0, which also fills it.
RenderStack _overPlatformView0(RenderViewport viewport) =>
    _stack([_pvAt(_ltwh(0, 0, 800, 600), 0), _at(_ltwh(0, 0, 800, 600), viewport)]);

RenderBox _sized(double width, double height, RenderBox child) => RenderConstrainedBox(
  additionalConstraints: BoxConstraints.tightFor(width: width, height: height),
  child: child,
);

/// Paints the children of a [RenderFlow] at [offsets], in [paintOrder].
///
/// Children whose index is not in [paintOrder] are not painted at all, and
/// children whose index is in [transparent] are painted with an opacity of
/// zero.
class _PaintOrderFlowDelegate extends FlowDelegate {
  const _PaintOrderFlowDelegate({
    required this.paintOrder,
    required this.offsets,
    this.transparent = const <int>{},
  });

  final List<int> paintOrder;
  final List<Offset> offsets;
  final Set<int> transparent;

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) => constraints.loosen();

  @override
  void paintChildren(FlowPaintingContext context) {
    for (final int index in paintOrder) {
      context.paintChild(
        index,
        transform: Matrix4.translationValues(offsets[index].dx, offsets[index].dy, 0.0),
        opacity: transparent.contains(index) ? 0.0 : 1.0,
      );
    }
  }

  @override
  bool shouldRepaint(_PaintOrderFlowDelegate oldDelegate) => true;
}

typedef _AnimatedOpacityPair = ({
  RenderAnimatedOpacity box,
  RenderBox boxChild,
  RenderSliverAnimatedOpacity sliver,
  RenderSliver sliverChild,
  PipelineOwner owner,
});

class _StaticSliverChildManager extends RenderSliverBoxChildManager {
  _StaticSliverChildManager([this.children = const <RenderBox>[]]);

  final List<RenderBox> children;
  late RenderSliverList _renderObject;
  int? _currentlyUpdatingChildIndex;

  RenderSliverList createRenderObject() {
    return _renderObject = RenderSliverList(childManager: this);
  }

  @override
  void createChild(int index, {required RenderBox? after}) {
    if (index < 0 || index >= children.length) {
      return;
    }
    try {
      _currentlyUpdatingChildIndex = index;
      _renderObject.insert(children[index], after: after);
    } finally {
      _currentlyUpdatingChildIndex = null;
    }
  }

  @override
  void removeChild(RenderBox child) {
    _renderObject.remove(child);
  }

  @override
  double estimateMaxScrollOffset(
    SliverConstraints constraints, {
    int? firstIndex,
    int? lastIndex,
    double? leadingScrollOffset,
    double? trailingScrollOffset,
  }) {
    assert(lastIndex! >= firstIndex!);
    return children.length *
        (trailingScrollOffset! - leadingScrollOffset!) /
        (lastIndex! - firstIndex! + 1);
  }

  @override
  int get childCount => children.length;

  @override
  void didAdoptChild(RenderBox child) {
    assert(_currentlyUpdatingChildIndex != null);
    final childParentData = child.parentData! as SliverMultiBoxAdaptorParentData;
    childParentData.index = _currentlyUpdatingChildIndex;
  }

  @override
  void setDidUnderflow(bool value) {}
}

/// A box that accepts pointer events only within [regions] (in local
/// coordinates) and reports [claimedRegions] (defaulting to [regions]) via
/// [registerHitTestRegionVisitor].
class _RegionHitTestBox extends RenderBox {
  _RegionHitTestBox(this.regions, {List<Rect>? claimedRegions})
    : claimedRegions = claimedRegions ?? regions {
    registerHitTestRegionVisitor(this, this.claimedRegions.forEach);
  }

  final List<Rect> regions;
  final List<Rect> claimedRegions;

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (regions.any((Rect region) => region.contains(position))) {
      result.add(BoxHitTestEntry(this, position));
      return true;
    }
    return false;
  }

  // Without the registered visitor, the default rule would claim its bounds.
  @override
  bool hitTestSelf(Offset position) => true;
}

class _SubclassRegionHitTestBox extends _RegionHitTestBox {
  _SubclassRegionHitTestBox(super.regions);
}

/// A proxy box that reports [regions] post-order via
/// [registerPostOrderHitTestRegionVisitor].
class _PostOrderRegionBox extends RenderProxyBox {
  _PostOrderRegionBox(this.regions, {RenderBox? child}) : super(child) {
    registerPostOrderHitTestRegionVisitor(this, regions.forEach);
  }

  final List<Rect> regions;
}

class _SubclassPostOrderRegionBox extends _PostOrderRegionBox {
  _SubclassPostOrderRegionBox(super.regions, {super.child});
}

/// A sliver whose [hitTestSelf] returns true, to verify slivers never claim.
class _SelfHitTestSliver extends RenderSliverToBoxAdapter {
  _SelfHitTestSliver({super.child});

  @override
  bool hitTestSelf({required double mainAxisPosition, required double crossAxisPosition}) => true;
}

/// A box that fills its constraints and hits only at [point].
class _PointHitTestBox extends RenderBox {
  _PointHitTestBox(this.point);

  final Offset point;

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  bool hitTestSelf(Offset position) => position == point;
}

/// A painter that paints nothing and hits only at [point].
class _PointHitTestPainter extends CustomPainter {
  const _PointHitTestPainter(this.point);

  final Offset point;

  @override
  void paint(Canvas canvas, Size size) {}

  @override
  bool hitTest(Offset position) => position == point;

  @override
  bool shouldRepaint(_PointHitTestPainter oldDelegate) => point != oldDelegate.point;
}

/// A painter that always hits and counts [hitTest] invocations.
class _CountingHitTestPainter extends CustomPainter {
  int calls = 0;

  @override
  void paint(Canvas canvas, Size size) {}

  @override
  bool hitTest(Offset position) {
    calls += 1;
    return true;
  }

  @override
  bool shouldRepaint(_CountingHitTestPainter oldDelegate) => false;
}

/// A painter whose [hitTest] returns a constant nullable [result].
class _NullableHitTestPainter extends CustomPainter {
  const _NullableHitTestPainter(this.result);

  final bool? result;

  @override
  void paint(Canvas canvas, Size size) {}

  @override
  bool? hitTest(Offset position) => result;

  @override
  bool shouldRepaint(_NullableHitTestPainter oldDelegate) => result != oldDelegate.result;
}

/// A hit-target box that counts how many times its registered hit-test region
/// visitor is called.
class _CountingHitTestBox extends RenderBox {
  _CountingHitTestBox() {
    registerHitTestRegionVisitor(this, (HitTestRegionVisitor visitor) {
      visitCount += 1;
      if (hasSize && !size.isEmpty) {
        visitor(Offset.zero & size);
      }
    });
  }

  int visitCount = 0;

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  bool hitTestSelf(Offset position) => true;
}

/// A proxy box that counts how many times its paint-order child visitor is
/// called.
class _CountingVisitChildrenBox extends RenderProxyBox {
  _CountingVisitChildrenBox({RenderBox? child}) : super(child) {
    registerHitTestRegionPaintOrderVisitor(this, (RenderObjectVisitor visitor) {
      visitChildrenCount += 1;
      visitChildren(visitor);
    });
  }

  int visitChildrenCount = 0;
}

/// A proxy box that clips hit testing and reports [clipRect] as its
/// approximate paint clip for [child].
class _TestClipRectBox extends RenderProxyBox {
  _TestClipRectBox({required this.clipRect, RenderBox? child}) : super(child);

  final Rect clipRect;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!clipRect.contains(position)) {
      return false;
    }
    return super.hitTest(result, position: position);
  }

  @override
  Rect? describeApproximatePaintClip(RenderObject child) => clipRect;
}

/// A box that overrides [hitTest] to accept pointer events everywhere within
/// its bounds, while leaving [hitTestSelf] false and not registering a
/// hit-test region visitor.
class _UnclaimedOpaqueHitBox extends RenderBox {
  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (size.contains(position)) {
      result.add(BoxHitTestEntry(this, position));
      return true;
    }
    return false;
  }
}

/// A box whose registered visitor claims its full bounds even though its
/// [hitTest] rejects pointer events everywhere.
class _OverclaimingHitBox extends RenderBox {
  _OverclaimingHitBox() {
    registerHitTestRegionVisitor(this, (HitTestRegionVisitor visitor) {
      visitor(Offset.zero & size);
    });
  }

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) => false;
}

/// An absorbing [RenderAbsorbPointer] (whose [hitTest] returns true without
/// adding itself to `result.path`) that suppresses its post-order hit-test
/// region claim.
class _UnclaimedAbsorbPointer extends RenderAbsorbPointer {
  _UnclaimedAbsorbPointer({super.child}) {
    registerPostOrderHitTestRegionVisitor(this, (HitTestRegionVisitor visitor) {});
  }
}

/// Encodes [groups] in paint order as `[viewId, rectCount, l, t, r, b, ...]`,
/// scaled by [scale] (the device pixel ratio).
Float64List _payload(Map<int, List<Rect>> groups, {double scale = 1.0}) => Float64List.fromList([
  for (final MapEntry<int, List<Rect>> entry in groups.entries) ...[
    entry.key.toDouble(),
    entry.value.length.toDouble(),
    for (final Rect r in entry.value) ...[
      r.left * scale,
      r.top * scale,
      r.right * scale,
      r.bottom * scale,
    ],
  ],
]);

/// Matches the [_payload] for [groups] and [scale], allowing each value to
/// differ by floating-point rounding.
Matcher _payloadCloseTo(Map<int, List<Rect>> groups, {double scale = 1.0}) {
  return pairwiseCompare<double, double>(
    _payload(groups, scale: scale),
    (double expected, double actual) => (expected - actual).abs() < 1e-9,
    'within 1e-9 of',
  );
}

Float64List _oneGroup(int viewId, List<Rect> rects, {double scale = 1.0}) =>
    _payload({viewId: rects}, scale: scale);

/// A [PlatformViewRenderBox] constructed with [PlatformViewHitTestBehavior.opaque]
/// whose [hitTestSelf] returns false, verifying [computeHitTestRegions] checks
/// [hitTestSelf] rather than a behavior getter.
class _NonHitTestablePlatformViewRenderBox extends PlatformViewRenderBox {
  _NonHitTestablePlatformViewRenderBox(int viewId)
    : super(
        controller: FakePlatformViewController(viewId),
        hitTestBehavior: PlatformViewHitTestBehavior.opaque,
        gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
      );

  @override
  bool hitTestSelf(Offset position) => false;
}

/// A [PlatformViewRenderBox] constructed with
/// [PlatformViewHitTestBehavior.transparent] (so it is not registered with its
/// [PipelineOwner]) whose [hitTestSelf] returns true.
class _HitTestableTransparentPlatformViewRenderBox extends PlatformViewRenderBox {
  _HitTestableTransparentPlatformViewRenderBox({required super.controller})
    : super(
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
        gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
      );

  @override
  bool hitTestSelf(Offset position) => true;
}

/// A [PlatformViewRenderBox] whose [hitTestSelf] inspects [size], verifying
/// ancestor collection does not call [hitTestSelf] before layout.
class _SizeReadingPlatformViewRenderBox extends PlatformViewRenderBox {
  _SizeReadingPlatformViewRenderBox({required super.controller})
    : super(
        hitTestBehavior: PlatformViewHitTestBehavior.opaque,
        gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
      );

  @override
  bool hitTestSelf(Offset position) => size.contains(position);
}

/// A box that keeps its child attached and optionally skips laying it out or
/// painting it, matching an initially-offstage deferred overlay entry.
class _UnlaidOutChildBox extends RenderBox with RenderObjectWithChildMixin<RenderBox> {
  _UnlaidOutChildBox({RenderBox? child}) {
    this.child = child;
  }

  bool get layoutChild => _layoutChild;
  bool _layoutChild = false;
  set layoutChild(bool value) {
    if (_layoutChild != value) {
      _layoutChild = value;
      markNeedsLayout();
    }
  }

  @override
  void performLayout() {
    size = constraints.biggest;
    if (_layoutChild) {
      child?.layout(BoxConstraints.tight(size), parentUsesSize: true);
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_layoutChild && child != null) {
      context.paintChild(child!, offset);
    }
  }
}

/// A [RenderAbsorbPointer] subclass whose [hitTestSelf] returns true, so tests
/// can verify pre-order self claims are skipped while [absorbing] is true and
/// kept while [absorbing] is false.
class _SelfHitTestAbsorbPointer extends RenderAbsorbPointer {
  _SelfHitTestAbsorbPointer({super.absorbing, super.child});

  @override
  bool hitTestSelf(Offset position) => true;
}

class _SelfHitTestIgnorePointer extends RenderIgnorePointer {
  _SelfHitTestIgnorePointer({super.ignoring, super.child});

  @override
  bool hitTestSelf(Offset position) => true;
}

/// A proxy box that registers [childrenHitTestable] via
/// [registerHitTestRegionChildrenFilter].
class _RenderChildHitTestGate extends RenderProxyBoxWithHitTestBehavior {
  _RenderChildHitTestGate({required this.childrenHitTestable, super.behavior, super.child}) {
    registerHitTestRegionChildrenFilter(this, () => childrenHitTestable);
  }

  bool childrenHitTestable;

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      childrenHitTestable && super.hitTestChildren(result, position: position);
}

class _SubclassChildHitTestGate extends _RenderChildHitTestGate {
  _SubclassChildHitTestGate({required super.childrenHitTestable, super.child});
}

/// A proxy box that forwards hits outside its own bounds while [outsideBounds]
/// is true, registered via [registerHitTestRegionOutsideBoundsFilter].
class _RenderHitTestOutsideBoundsGate extends RenderProxyBox {
  _RenderHitTestOutsideBoundsGate({required this.outsideBounds, RenderBox? child}) : super(child) {
    registerHitTestRegionOutsideBoundsFilter(this, () => outsideBounds);
  }

  bool outsideBounds;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!outsideBounds && !size.contains(position)) {
      return false;
    }
    if (hitTestChildren(result, position: position)) {
      result.add(BoxHitTestEntry(this, position));
      return true;
    }
    return false;
  }
}

class _SubclassOutsideBoundsGate extends _RenderHitTestOutsideBoundsGate {
  _SubclassOutsideBoundsGate({required super.outsideBounds, super.child});
}

/// A proxy box registered via [registerHitTestRegionChildrenFilter] to block
/// pointer events from reaching its child, optionally absorbing hits and/or
/// claiming its bounds post-order.
class _CustomChildBlockingBox extends RenderProxyBox {
  _CustomChildBlockingBox({
    required this.absorbs,
    required this.claimsPostOrder,
    this.addsToResult = true,
    RenderBox? child,
  }) : super(child) {
    registerHitTestRegionChildrenFilter(this, () => false);
    if (claimsPostOrder) {
      registerPostOrderHitTestRegionVisitor(this, (HitTestRegionVisitor visitor) {
        if (hasSize && !size.isEmpty) {
          visitor(Offset.zero & size);
        }
      });
    }
  }

  final bool absorbs;
  final bool claimsPostOrder;
  final bool addsToResult;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!absorbs || !size.contains(position)) {
      return false;
    }
    if (addsToResult) {
      result.add(BoxHitTestEntry(this, position));
    }
    return true;
  }
}

/// A sliver that paints and hit-tests its child while advancing subsequent
/// slivers by zero layout extent so they overlap it in the viewport.
class _OverlappingSliver extends RenderSliverToBoxAdapter {
  _OverlappingSliver({super.child});

  @override
  void performLayout() {
    super.performLayout();
    geometry = geometry!.copyWith(layoutExtent: 0.0);
  }
}

/// A non-[RenderBox] intermediate render object that lays out, paints, and
/// forwards hit testing to a single [RenderBox] child at the origin.
class _NonBoxPassthrough extends RenderObject with RenderObjectWithChildMixin<RenderBox> {
  _NonBoxPassthrough({RenderBox? child}) {
    this.child = child;
  }

  @override
  void performLayout() {
    child?.layout(constraints, parentUsesSize: true);
  }

  @override
  void performResize() {}

  @override
  void debugAssertDoesMeetConstraints() {}

  @override
  Rect get paintBounds => child?.paintBounds ?? Rect.zero;

  @override
  Rect get semanticBounds => paintBounds;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child != null) {
      context.paintChild(child!, offset);
    }
  }

  @override
  void applyPaintTransform(RenderObject child, Matrix4 transform) {}

  bool hitTestChild(BoxHitTestResult result, {required Offset position}) {
    return child?.hitTest(result, position: position) ?? false;
  }
}

/// An opaque [RenderBox] hosting a [_NonBoxPassthrough] child.
class _OpaqueNonBoxHost extends RenderBox with RenderObjectWithChildMixin<_NonBoxPassthrough> {
  _OpaqueNonBoxHost({_NonBoxPassthrough? child}) {
    this.child = child;
  }

  @override
  void performLayout() {
    size = constraints.biggest;
    child?.layout(BoxConstraints.tight(size), parentUsesSize: true);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child != null) {
      context.paintChild(child!, offset);
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    return child?.hitTestChild(result, position: position) ?? false;
  }

  @override
  bool hitTestSelf(Offset position) => true;
}

/// A proxy box that calls [onHitTest] each time [hitTest] is invoked.
class _CountingHitTestCallsBox extends RenderProxyBox {
  _CountingHitTestCallsBox({required this.onHitTest, RenderBox? child}) : super(child);

  final VoidCallback onHitTest;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    onHitTest();
    return super.hitTest(result, position: position);
  }
}

/// A non-clipping [RenderStack] that hit-tests its children outside its own
/// bounds and registers that via [registerHitTestRegionOutsideBoundsFilter],
/// so off-screen child claims are tested against [RenderView] physical bounds
/// rather than clipped by [RenderStack]'s paint clip or hit bounds.
class _OutsideBoundsStack extends RenderStack {
  _OutsideBoundsStack(List<RenderBox> children)
    : super(textDirection: TextDirection.ltr, clipBehavior: Clip.none, children: children) {
    registerHitTestRegionOutsideBoundsFilter(this, () => true);
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (hitTestChildren(result, position: position)) {
      result.add(BoxHitTestEntry(this, position));
      return true;
    }
    return false;
  }
}

ViewConfiguration _viewConfiguration({
  double devicePixelRatio = 1.0,
  Size size = const Size(800.0, 600.0),
}) {
  final logical = BoxConstraints.tight(size);
  return ViewConfiguration(
    logicalConstraints: logical,
    physicalConstraints: logical * devicePixelRatio,
    devicePixelRatio: devicePixelRatio,
  );
}

class _FixedPhysicalSizeViewConfiguration extends ViewConfiguration {
  const _FixedPhysicalSizeViewConfiguration({
    required this.physicalSize,
    required super.logicalConstraints,
    required super.physicalConstraints,
  });

  final Size physicalSize;

  @override
  Size toPhysicalSize(Size logicalSize) => physicalSize;

  @override
  bool operator ==(Object other) {
    return other is _FixedPhysicalSizeViewConfiguration &&
        super == other &&
        other.physicalSize == physicalSize;
  }

  @override
  int get hashCode => Object.hash(super.hashCode, physicalSize);
}

class _CustomMatrixViewConfiguration extends ViewConfiguration {
  const _CustomMatrixViewConfiguration({
    required this.matrix,
    super.logicalConstraints,
    super.physicalConstraints,
  });

  final Matrix4 matrix;

  @override
  Matrix4 toMatrix() => matrix.clone();

  @override
  bool shouldUpdateMatrix(ViewConfiguration oldConfiguration) => true;
}

class _FakeFlutterView extends Fake implements ui.FlutterView {
  _FakeFlutterView({
    required this.viewId,
    this.onRender,
    this.devicePixelRatio = 1.0,
    this.physicalSize = const Size(800, 600),
  });

  @override
  final int viewId;
  @override
  ui.PlatformDispatcher get platformDispatcher => ui.PlatformDispatcher.instance;
  @override
  double devicePixelRatio;
  @override
  Size physicalSize;
  @override
  ui.ViewConstraints get physicalConstraints => ui.ViewConstraints.tight(physicalSize);
  @override
  ui.ViewPadding get padding => FakeViewPadding.zero;

  final void Function(ui.Scene scene)? onRender;

  @override
  void render(ui.Scene scene, {Size? size}) => onRender?.call(scene);
}

/// A [TestRenderingFlutterBinding] whose [drawFrame] can skip `super.drawFrame`
/// and drive [RenderView.compositeFrame] directly.
class _TestRenderingBinding extends TestRenderingFlutterBinding {
  bool skipSuperDrawFrame = false;

  @override
  void drawFrame() {
    if (skipSuperDrawFrame) {
      rootPipelineOwner
        ..flushLayout()
        ..flushCompositingBits()
        ..flushPaint();
      for (final RenderView renderView in renderViews) {
        renderView.compositeFrame();
      }
      return;
    }
    super.drawFrame();
  }
}

void main() {
  final binding = _TestRenderingBinding();
  late ViewConfiguration initialConfiguration;
  late bool initialInterceptorsEnabled;

  setUp(() {
    initialInterceptorsEnabled = isAutomaticPointerInterceptorsEnabled;
    initialConfiguration = binding.renderView.configuration;
    binding.renderView.configuration = _viewConfiguration();
    debugEnableHitTestRegionsOnAllPlatforms = true;
    debugCheckHitTestRegions = true;
    isAutomaticPointerInterceptorsEnabled = true;
  });

  tearDown(() {
    binding
      ..skipSuperDrawFrame = false
      ..phase = EnginePhase.composite;
    binding.renderView
      ..child = null
      ..configuration = initialConfiguration;
    flushHitTestRegions(binding.rootPipelineOwner);
    isAutomaticPointerInterceptorsEnabled = initialInterceptorsEnabled;
    debugCheckHitTestRegions = false;
    debugEnableHitTestRegionsOnAllPlatforms = false;
    debugIsInvisiblePlatformViewOverride = null;
  });

  Float64List? rootRegions() => debugLastHitTestRegionsFor(binding.rootPipelineOwner);

  Float64List? regionsAfterFrame() {
    binding.pumpCompleteFrame();
    return rootRegions();
  }

  Float64List? regionsFor(RenderBox root) {
    layout(root, phase: EnginePhase.composite);
    return rootRegions();
  }

  void expectRegionsWithParity(
    RenderBox root,
    Float64List? expected, {
    bool byteIdentical = false,
    String? reason,
  }) {
    final Float64List? withEarlyStop = regionsFor(root);
    expect(withEarlyStop, expected, reason: reason);
    final Float64List? withoutEarlyStop = computeHitTestRegions(
      binding.renderView,
      enableEarlyStop: false,
    );
    expect(withoutEarlyStop, expected, reason: reason);
    if (byteIdentical && withEarlyStop != null && withoutEarlyStop != null) {
      _expectByteIdentical(withEarlyStop, withoutEarlyStop, reason: reason);
    }
  }

  void enableTimelineCollection() {
    FlutterTimeline.debugCollectionEnabled = true;
    addTearDown(() {
      FlutterTimeline.debugReset();
      FlutterTimeline.debugCollectionEnabled = false;
    });
  }

  bool isHitTestRegionBlock(TimedBlock b) => b.name.startsWith('HIT TEST REGIONS');

  int hitTestRegionTimelineCount() =>
      FlutterTimeline.debugCollect().timedBlocks.where(isHitTestRegionBlock).length;

  void layoutAndFlushRegions(PipelineOwner owner) {
    owner.flushLayout();
    flushHitTestRegions(owner);
  }

  void flushToPaint(PipelineOwner owner) {
    owner
      ..flushLayout()
      ..flushCompositingBits()
      ..flushPaint();
  }

  void compositeOwner(PipelineOwner owner) {
    flushToPaint(owner);
    (owner.rootNode! as RenderView).compositeFrame();
  }

  ({RenderStack root, RenderBox leader}) followerOverPlatformView() {
    final link = LayerLink();
    final RenderBox leader = _at(
      const Offset(40, 50) & const Size(80, 40),
      RenderLeaderLayer(link: link),
    );
    return (
      root: _pvStack(1, [
        leader,
        _at(
          Offset.zero & const Size(80, 40),
          RenderFollowerLayer(link: link, offset: const Offset(10, 15), child: _hitTarget()),
        ),
      ]),
      leader: leader,
    );
  }

  void withScene(RenderView view, void Function(ui.Scene scene) fn) {
    final ui.Scene scene = view.debugLayer!.buildScene(binding.createSceneBuilder());
    try {
      fn(scene);
    } finally {
      scene.dispose();
    }
  }

  var nextFakeViewId = 100;

  /// Creates a [PipelineOwner] and [RenderView] showing [child], adopted by
  /// [parent] (if any) as in a multi-view app.
  PipelineOwner createViewOwner(
    RenderBox child, {
    PipelineOwner? parent,
    bool registerWithBinding = false,
    VoidCallback? onNeedVisualUpdate,
    void Function(ui.Scene scene)? onRender,
    ViewConfiguration? configuration,
    _FakeFlutterView? fakeView,
  }) {
    assert(fakeView == null || onRender == null);
    final owner = PipelineOwner(onNeedVisualUpdate: onNeedVisualUpdate);
    parent?.adoptChild(owner);
    final view = RenderView(
      configuration: configuration ?? _viewConfiguration(),
      view: fakeView ?? _FakeFlutterView(viewId: nextFakeViewId++, onRender: onRender),
    );
    owner.rootNode = view;
    if (registerWithBinding) {
      binding.addRenderView(view);
    }
    view
      ..prepareInitialFrame()
      ..child = child;
    addTearDown(() {
      if (registerWithBinding) {
        binding.removeRenderView(view);
      }
      view.child = null;
      owner.rootNode = null;
      view.dispose();
      parent?.dropChild(owner);
      owner.dispose();
    });
    return owner;
  }

  PipelineOwner createPvView(
    int viewId,
    Rect claim, {
    PipelineOwner? parent,
    bool registerWithBinding = false,
    PlatformViewRenderBox? pv,
    void Function(ui.Scene scene)? onRender,
  }) => createViewOwner(
    _stack([_at(_ltwh(0, 0, 300, 300), pv ?? _platformView(viewId)), _targetAt(claim)]),
    parent: parent,
    registerWithBinding: registerWithBinding,
    onRender: onRender,
  );

  List<Float64List?> regionsOf(List<PipelineOwner> owners) => [
    for (final o in owners) debugLastHitTestRegionsFor(o),
  ];

  List<List<PlatformViewRenderBox>> trackedOf(List<PipelineOwner> owners) => [
    for (final o in owners) attachedPlatformViewsFor(o).toList(),
  ];

  void moveInStack(RenderBox child, RenderStack parent, double left, double top) {
    (child.parentData! as StackParentData)
      ..left = left
      ..top = top;
    parent.markNeedsLayout();
  }

  group('gating and delivery', () {
    test('pass is gated by feature and platform flags, and debugAssertAllRenderVarsUnset '
        'catches leaked debug flag', () {
      enableTimelineCollection();
      final Rect claim = _ltwh(10, 20, 100, 50);
      isAutomaticPointerInterceptorsEnabled = false;
      expect(regionsFor(_pvStack(1, [_targetAt(claim)])), isNull);
      expect(hitTestRegionTimelineCount(), 0);

      if (!kIsWeb) {
        debugEnableHitTestRegionsOnAllPlatforms = false;
        isAutomaticPointerInterceptorsEnabled = true;
        expect(regionsAfterFrame(), isNull);
        expect(hitTestRegionTimelineCount(), 0);
      }

      debugEnableHitTestRegionsOnAllPlatforms = true;
      isAutomaticPointerInterceptorsEnabled = true;
      expect(regionsAfterFrame(), _oneGroup(1, [claim]));
      expect(hitTestRegionTimelineCount(), 1);

      debugCheckHitTestRegions = false;
      bool checkUnset() => debugAssertAllRenderVarsUnset(
        'leaked',
        debugCheckIntrinsicSizesOverride: debugCheckIntrinsicSizes,
      );
      expect(checkUnset, throwsFlutterError);
      debugEnableHitTestRegionsOnAllPlatforms = false;
      expect(checkUnset(), isTrue);
    });

    test('runs inside compositeFrame after buildScene and before FlutterView.render and semantics, '
        'skipping earlier phases', () {
      final SemanticsHandle semantics = binding.ensureSemantics();
      addTearDown(semantics.dispose);
      enableTimelineCollection();

      const followerOffset = Offset(10, 15);
      const size = Size(80, 40);
      final Rect extra = _ltwh(10, 20, 40, 20);
      final (:RenderStack root, :RenderBox leader) = followerOverPlatformView();
      root.add(
        _at(
          extra,
          RenderSemanticsAnnotations(
            properties: const SemanticsProperties(label: 'tap', button: true),
            container: true,
            textDirection: TextDirection.ltr,
            child: _hitTarget(),
          ),
        ),
      );

      for (final phase in const <EnginePhase>[
        EnginePhase.layout,
        EnginePhase.compositingBits,
        EnginePhase.paint,
      ]) {
        phase == EnginePhase.layout ? layout(root) : pumpFrame(phase: phase);
        binding.pumpCompleteFrame();
        expect(rootRegions(), isNull, reason: 'should skip $phase');
      }

      final Float64List first = _oneGroup(1, [
        (const Offset(40, 50) + followerOffset) & size,
        extra,
      ]);
      pumpFrame(phase: EnginePhase.composite);
      expect(rootRegions(), first);

      moveInStack(leader, root, 120, 140);
      pumpFrame(phase: EnginePhase.paint);
      binding.pumpCompleteFrame();
      expect(rootRegions(), first);

      final Float64List second = _oneGroup(1, [
        (const Offset(120, 140) + followerOffset) & size,
        extra,
      ]);
      for (final phase in const <EnginePhase>[
        EnginePhase.flushSemantics,
        EnginePhase.sendSemanticsUpdate,
      ]) {
        root.markNeedsLayout();
        FlutterTimeline.debugReset();
        pumpFrame(phase: phase);
        expect(rootRegions(), second);
        final tracked = <TimedBlock>[
          for (final TimedBlock b in FlutterTimeline.debugCollect().timedBlocks)
            if (isHitTestRegionBlock(b) || b.name == 'COMPOSITING' || b.name == 'SEMANTICS (root)')
              b,
        ];
        // FlutterTimeline records blocks in finishSync() order.
        expect(
          tracked.map((TimedBlock b) => isHitTestRegionBlock(b) ? 'HIT TEST REGIONS' : b.name),
          ['HIT TEST REGIONS', 'COMPOSITING', 'SEMANTICS (root)'],
        );
        expect(tracked[0].start, greaterThanOrEqualTo(tracked[1].start));
        expect(tracked[0].end, lessThanOrEqualTo(tracked[1].end));
        expect(tracked[2].start, greaterThanOrEqualTo(tracked[1].end));
      }

      // Direct RenderView.compositeFrame flushes after buildScene and before FlutterView.render.
      final regionsAtRender = <Float64List?>[];
      final (root: RenderStack viewRoot, leader: RenderBox viewLeader) = followerOverPlatformView();
      late final PipelineOwner owner;
      owner = createViewOwner(
        viewRoot,
        onRender: (_) => regionsAtRender.add(debugLastHitTestRegionsFor(owner)),
      );
      compositeOwner(owner);
      moveInStack(viewLeader, viewRoot, 120, 140);
      compositeOwner(owner);
      isAutomaticPointerInterceptorsEnabled = false;
      compositeOwner(owner);
      expect(regionsAtRender, [
        _oneGroup(1, [(const Offset(40, 50) + followerOffset) & size]),
        _oneGroup(1, [(const Offset(120, 140) + followerOffset) & size]),
        null,
      ]);
      expect(debugLastHitTestRegionsFor(owner), isNull);
    });

    test('custom drawFrame skipping super.drawFrame still flushes in compositeFrame', () {
      binding.skipSuperDrawFrame = true;
      final Rect claim = _ltwh(10, 20, 100, 50);
      final Float64List expected = _oneGroup(1, [claim]);
      layout(_pvStack(1, [_targetAt(claim)]), phase: EnginePhase.composite);
      binding.pumpCompleteFrame();
      expect(rootRegions(), expected);

      isAutomaticPointerInterceptorsEnabled = false;
      expect(rootRegions(), expected);
      binding.pumpCompleteFrame();
      expect(rootRegions(), isNull);
    });

    test('flushViewHitTestRegions scopes to one view, flushHitTestRegions recurses across nested '
        'owners, and detaching the last platform view clears cached regions', () {
      enableTimelineCollection();
      final Rect claim1 = _ltwh(10, 20, 100, 50);
      final Rect claim2 = _ltwh(30, 40, 70, 60);

      // Attach/detach lifecycle, raw payload encoding, and single-view scoping.
      final RenderStack parentRoot = _stack([_targetAt(claim1)]);
      final PipelineOwner parentOwner = createViewOwner(parentRoot);
      final PipelineOwner childOwner = createPvView(4, claim1, parent: parentOwner);
      void flushParentView() {
        final view = parentOwner.rootNode! as RenderView;
        flushToPaint(parentOwner);
        withScene(view, (ui.Scene scene) => flushViewHitTestRegions(parentOwner, view, scene));
      }

      flushParentView();
      expect(debugLastHitTestRegionsFor(parentOwner), isNull);

      final PlatformViewRenderBox pv7 = _platformView(7);
      parentRoot.insert(_at(_ltwh(0, 0, 300, 300), pv7));
      FlutterTimeline.debugReset();
      flushParentView();
      expect(
        debugLastHitTestRegionsFor(parentOwner),
        Float64List.fromList([7, 1, 10, 20, 110, 70]),
      );
      expect(debugLastHitTestRegionsFor(childOwner), isNull);
      expect(hitTestRegionTimelineCount(), 1);

      parentRoot.remove(pv7);
      FlutterTimeline.debugReset();
      flushParentView();
      expect(debugLastHitTestRegionsFor(parentOwner), isNull);
      expect(hitTestRegionTimelineCount(), 0);

      // Rootless multi-level owner tree: root -> owner1 and root -> middle -> leaf.
      final root = PipelineOwner();
      addTearDown(root.dispose);
      final PipelineOwner owner1 = createPvView(1, claim1, parent: root);
      final middle = PipelineOwner();
      root.adoptChild(middle);
      addTearDown(() {
        root.dropChild(middle);
        middle.dispose();
      });
      final PipelineOwner leaf = createPvView(2, claim2, parent: middle);
      final Float64List expected1 = _oneGroup(1, [claim1]);
      final Float64List expected2 = _oneGroup(2, [claim2]);
      expect(
        [
          hasAttachedPlatformViews(root),
          hasAttachedPlatformViews(middle),
          hasAttachedPlatformViews(leaf),
        ],
        [false, false, true],
      );

      root.flushLayout();
      flushHitTestRegions(root);
      expect(regionsOf([owner1, leaf, middle, root]), [expected1, expected2, expected2, expected1]);

      isAutomaticPointerInterceptorsEnabled = false;
      flushHitTestRegions(root);
      expect(regionsOf([owner1, leaf, root]), [null, null, null]);
    });

    test('requestHitTestRegionsUpdate and pointer toggles request visual updates only when '
        'enabled, supported, and attached to an owner with an interceptable platform view', () {
      expect(() => requestHitTestRegionsUpdate(null), returnsNormally);

      var parentUpdates = 0;
      var childUpdates = 0;
      final parent = PipelineOwner(onNeedVisualUpdate: () => parentUpdates += 1);
      final child = PipelineOwner(onNeedVisualUpdate: () => childUpdates += 1);
      parent.adoptChild(child);
      final pIgnorer = RenderIgnorePointer(ignoring: false);
      final pAbsorber = RenderAbsorbPointer(absorbing: false);
      final pSliverIgnorer = RenderSliverIgnorePointer(ignoring: false);
      final cIgnorer = RenderIgnorePointer(ignoring: false);
      final cAbsorber = RenderAbsorbPointer(absorbing: false);
      final cSliverIgnorer = RenderSliverIgnorePointer(ignoring: false);
      final PlatformViewRenderBox pv = _platformView(
        1,
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      );
      final cViewport = RenderViewport(
        crossAxisDirection: AxisDirection.right,
        offset: ViewportOffset.zero(),
        children: <RenderSliver>[cSliverIgnorer],
      );
      final RenderStack childRoot = _stack([pv, cIgnorer, cAbsorber, cViewport]);
      parent.rootNode = _stack([
        pIgnorer,
        pAbsorber,
        RenderViewport(
          crossAxisDirection: AxisDirection.right,
          offset: ViewportOffset.zero(),
          children: <RenderSliver>[pSliverIgnorer],
        ),
      ]);
      child.rootNode = childRoot;
      addTearDown(() {
        child.rootNode = null;
        parent.rootNode = null;
        parent.dropChild(child);
        child.dispose();
        parent.dispose();
      });
      expect(child.semanticsOwner, isNull);

      void expectUpdates(void Function() action, int expectedChild) {
        parentUpdates = 0;
        childUpdates = 0;
        action();
        expect((parentUpdates, childUpdates), (0, expectedChild));
      }

      void setChildPointers(bool value) {
        cIgnorer.ignoring = value;
        cAbsorber.absorbing = value;
        cSliverIgnorer.ignoring = value;
      }

      void probeChild(bool value) {
        requestHitTestRegionsUpdate(child);
        setChildPointers(value);
      }

      expectUpdates(() => probeChild(true), 0);

      // Opaque PV on child enables updates only on child; same-value sets are no-ops.
      pv.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      expectUpdates(() {
        pIgnorer.ignoring = true;
        pAbsorber.absorbing = true;
        pSliverIgnorer.ignoring = true;
        requestHitTestRegionsUpdate(parent);
      }, 0);
      expectUpdates(() => probeChild(false), 4);
      expectUpdates(() => setChildPointers(false), 0);

      pv.hitTestBehavior = PlatformViewHitTestBehavior.translucent;
      expectUpdates(() => requestHitTestRegionsUpdate(child), 1);

      isAutomaticPointerInterceptorsEnabled = false;
      expectUpdates(() => probeChild(true), 0);
      isAutomaticPointerInterceptorsEnabled = true;

      if (!kIsWeb) {
        debugEnableHitTestRegionsOnAllPlatforms = false;
        expectUpdates(() => probeChild(false), 0);
        // Restore state while disabled so subsequent assertions see identical
        // state on both VM and Web.
        setChildPointers(true);
        debugEnableHitTestRegionsOnAllPlatforms = true;
      }

      pv.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      expectUpdates(() => probeChild(false), 0);
      pv.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      childRoot
        ..remove(cIgnorer)
        ..remove(cAbsorber)
        ..remove(cViewport);
      expectUpdates(() => setChildPointers(true), 0);
      childRoot.remove(pv);
      expectUpdates(() => requestHitTestRegionsUpdate(child), 0);
    });

    test('requestHitTestRegionsUpdate and pointer toggles handle null callbacks, disposed owners, '
        'and re-entrant detaches', () {
      final silentIgnorer = RenderIgnorePointer(ignoring: false);
      final silentAbsorber = RenderAbsorbPointer(absorbing: false);
      final silentOwner = PipelineOwner()
        ..rootNode = _stack([_platformView(1), silentIgnorer, silentAbsorber]);
      expect(() {
        requestHitTestRegionsUpdate(silentOwner);
        silentIgnorer.ignoring = true;
        silentAbsorber.absorbing = true;
      }, returnsNormally);
      silentOwner
        ..rootNode = null
        ..dispose();

      var disposedUpdates = 0;
      final disposedOwner = PipelineOwner(onNeedVisualUpdate: () => disposedUpdates += 1)
        ..dispose();
      expect(() => requestHitTestRegionsUpdate(disposedOwner), returnsNormally);
      expect(disposedUpdates, 0);

      var reentrantUpdates = 0;
      void Function()? onUpdate;
      final PlatformViewRenderBox pv = _platformView(2);
      final ignorer = RenderIgnorePointer(ignoring: false);
      final absorber = RenderAbsorbPointer(absorbing: false);
      final RenderStack root = _stack([_at(_ltwh(0, 0, 200, 200), pv), ignorer, absorber]);
      final PipelineOwner owner = createViewOwner(
        root,
        onNeedVisualUpdate: () {
          reentrantUpdates += 1;
          onUpdate?.call();
        },
      );
      addTearDown(() => onUpdate = null);

      for (final (next, expectedTracked) in [
        (PlatformViewHitTestBehavior.transparent, false),
        (PlatformViewHitTestBehavior.opaque, true),
      ]) {
        if (!pv.attached) {
          root.insert(_at(_ltwh(0, 0, 200, 200), pv));
        }
        flushToPaint(owner);
        bool? tracked;
        onUpdate = () {
          onUpdate = null;
          tracked = hasAttachedPlatformViews(owner);
          root.remove(pv);
        };
        pv.hitTestBehavior = next;
        expect(tracked, expectedTracked);
        expect(attachedPlatformViewsFor(owner), isEmpty);
      }

      root.insert(_at(_ltwh(0, 0, 200, 200), pv));
      flushToPaint(owner);
      int? updatesFromAbsorber;
      onUpdate = () {
        onUpdate = null;
        root.remove(pv);
        final before = reentrantUpdates;
        absorber.absorbing = true;
        updatesFromAbsorber = reentrantUpdates - before;
      };
      ignorer.ignoring = true;
      expect(updatesFromAbsorber, 0);
      expect(hasAttachedPlatformViews(owner), isFalse);
    });

    test('transparent platform views are excluded from tracking and the pass, while opaque and '
        'translucent views are tracked dynamically', () {
      enableTimelineCollection();
      final Rect claim = _ltwh(10, 20, 100, 50);
      final PlatformViewRenderBox pv1 = _platformView(
        1,
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      );
      final RenderStack root = _stack([_at(_ltwh(0, 0, 300, 300), pv1), _targetAt(claim)]);
      final PipelineOwner owner = createViewOwner(root);
      final Float64List expected1 = _oneGroup(1, [claim]);

      FlutterTimeline.debugReset();
      layoutAndFlushRegions(owner);
      expect(attachedPlatformViewsFor(owner), isEmpty);
      expect(debugLastHitTestRegionsFor(owner), isNull);
      expect(hitTestRegionTimelineCount(), 0);
      expect(pv1.hitTest(BoxHitTestResult(), position: Offset.zero), isFalse);

      pv1.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      FlutterTimeline.debugReset();
      layoutAndFlushRegions(owner);
      expect(attachedPlatformViewsFor(owner), [pv1]);
      expect(debugLastHitTestRegionsFor(owner), expected1);
      expect(hitTestRegionTimelineCount(), 1);
      expect(pv1.hitTest(BoxHitTestResult(), position: Offset.zero), isTrue);

      pv1.hitTestBehavior = PlatformViewHitTestBehavior.translucent;
      final translucentResult = BoxHitTestResult();
      expect(pv1.hitTest(translucentResult, position: Offset.zero), isFalse);
      expect(translucentResult.path.map((HitTestEntry e) => e.target), [pv1]);
      layoutAndFlushRegions(owner);
      expect(debugLastHitTestRegionsFor(owner), expected1);

      // Idempotent set keeps pv1 registered once; multiple PVs track by identity.
      pv1.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      pv1.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      final PlatformViewRenderBox pv2 = _platformView(2);
      root.insert(_at(_ltwh(0, 0, 300, 300), pv2));
      expect(attachedPlatformViewsFor(owner).toSet(), {pv1, pv2});

      pv1.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      root.remove(pv1);
      pv1.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      pv1.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      expect(attachedPlatformViewsFor(owner), [pv2]);

      root.remove(pv2);
      FlutterTimeline.debugReset();
      layoutAndFlushRegions(owner);
      expect(attachedPlatformViewsFor(owner), isEmpty);
      expect(debugLastHitTestRegionsFor(owner), isNull);
      expect(hitTestRegionTimelineCount(), 0);
    });

    test('detaching, mutating hitTestBehavior, and reparenting across pipeline owners keeps '
        'tracking accurate', () {
      enableTimelineCollection();
      final Rect claim = _ltwh(10, 20, 80, 40);
      final PlatformViewRenderBox pv = _platformView(5);
      final RenderStack root1 = _stack([_at(_ltwh(0, 0, 300, 300), pv), _targetAt(claim)]);
      final RenderStack root2 = _stack([_targetAt(claim)]);
      final PipelineOwner owner1 = createViewOwner(root1);
      final PipelineOwner owner2 = createViewOwner(root2);
      final Float64List expected = _oneGroup(5, [claim]);

      layoutAndFlushRegions(owner1);
      expect(debugLastHitTestRegionsFor(owner1), expected);

      // Opaque -> detach -> transparent -> attach to owner2.
      root1.remove(pv);
      pv.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      root2.insert(_at(_ltwh(0, 0, 300, 300), pv));
      FlutterTimeline.debugReset();
      layoutAndFlushRegions(owner1);
      layoutAndFlushRegions(owner2);
      expect(trackedOf([owner1, owner2]), [<PlatformViewRenderBox>[], <PlatformViewRenderBox>[]]);
      expect(regionsOf([owner1, owner2]), [null, null]);
      expect(hitTestRegionTimelineCount(), 0);

      // Transparent -> detach -> opaque -> reattach to owner1; direct reparenting to owner2.
      root2.remove(pv);
      pv.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      root1.insert(_at(_ltwh(0, 0, 300, 300), pv));
      layoutAndFlushRegions(owner1);
      expect(attachedPlatformViewsFor(owner1), [pv]);
      expect(debugLastHitTestRegionsFor(owner1), expected);

      root1.remove(pv);
      root2.insert(_at(_ltwh(0, 0, 300, 300), pv));
      layoutAndFlushRegions(owner1);
      layoutAndFlushRegions(owner2);
      expect(trackedOf([owner1, owner2]), [
        <PlatformViewRenderBox>[],
        [pv],
      ]);
      expect(regionsOf([owner1, owner2]), [null, expected]);
    });

    test('registration, RenderView.detach, and flushViewHitTestRegions enforce invariants', () {
      final Rect claim = _ltwh(10, 20, 80, 40);
      final PlatformViewRenderBox pv1 = _platformView(1);
      final PlatformViewRenderBox pv2 = _platformView(2);
      final PipelineOwner owner1 = createPvView(1, claim, pv: pv1);
      final PipelineOwner owner2 = createPvView(2, claim, pv: pv2);
      final view2 = owner2.rootNode! as RenderView;
      flushToPaint(owner2);
      expect(hasAttachedPlatformViews(null), isFalse);

      withScene(view2, (ui.Scene scene) {
        expect(() => flushViewHitTestRegions(owner1, view2, scene), throwsAssertionError);
      });
      expect(() => registerAttachedPlatformView(owner1, pv1), throwsAssertionError);
      expect(() => unregisterAttachedPlatformView(owner1, pv2), throwsAssertionError);
      expect(trackedOf([owner1, owner2]), [
        [pv1],
        [pv2],
      ]);

      // Detaching a RenderView clears cached regions even when the debug flag
      // is already off, so reattaching never exposes stale regions.
      var standaloneRenders = 0;
      final PipelineOwner standaloneOwner = createPvView(
        9,
        claim,
        onRender: (_) => standaloneRenders += 1,
      );
      final standaloneView = standaloneOwner.rootNode! as RenderView;
      compositeOwner(standaloneOwner);
      expect(debugLastHitTestRegionsFor(standaloneOwner), _oneGroup(9, [claim]));

      debugEnableHitTestRegionsOnAllPlatforms = false;
      standaloneView.child = null;
      standaloneOwner.rootNode = null;
      debugEnableHitTestRegionsOnAllPlatforms = true;

      final reattachedOwner = PipelineOwner()..rootNode = standaloneView;
      expect(debugLastHitTestRegionsFor(reattachedOwner), isNull);
      reattachedOwner
        ..rootNode = null
        ..dispose();
      // Clearing an already-cleared root is a safe no-op.
      expect(() => clearHitTestRegionsForRoot(standaloneView), returnsNormally);

      withScene(standaloneView, (ui.Scene scene) {
        expect(() => flushViewHitTestRegions(null, standaloneView, scene), returnsNormally);
      });
      standaloneView.compositeFrame();
      expect(standaloneRenders, 2);
    });

    test('RenderView.compositeFrame attaches hit-test regions to the rendered Scene before '
        'FlutterView.render and clears them when disabled or when platform views detach', () {
      final events = <String>[];
      final attached = <(ui.Scene, Float64List?)>[];
      final renderedScenes = <ui.Scene>[];

      debugAttachHitTestRegionsToSceneOverride = (ui.Scene scene, Float64List? regions) {
        events.add('attach');
        attached.add((scene, regions));
      };
      addTearDown(() => debugAttachHitTestRegionsToSceneOverride = null);

      final Rect claim = _ltwh(10, 20, 100, 50);
      final PlatformViewRenderBox pv = _platformView(1);
      final PipelineOwner owner = createPvView(
        1,
        claim,
        pv: pv,
        onRender: (ui.Scene scene) {
          events.add('render');
          renderedScenes.add(scene);
        },
      );
      final Float64List expected = _oneGroup(1, [claim]);

      void expectSingleAttachBeforeRender(Object? expectedRegions) {
        events.clear();
        attached.clear();
        renderedScenes.clear();
        compositeOwner(owner);
        expect(events, ['attach', 'render']);
        expect(attached, hasLength(1));
        expect(renderedScenes, hasLength(1));
        expect(identical(attached.single.$1, renderedScenes.single), isTrue);
        expect(attached.single.$2, expectedRegions);
      }

      expectSingleAttachBeforeRender(expected);

      // Disabling the flag attaches null before render; re-enabling re-attaches
      // the regions on the next composited frame.
      isAutomaticPointerInterceptorsEnabled = false;
      expectSingleAttachBeforeRender(isNull);

      isAutomaticPointerInterceptorsEnabled = true;
      expectSingleAttachBeforeRender(expected);

      // Removing the platform view attaches null before _view.render runs.
      ((owner.rootNode! as RenderView).child! as RenderStack).remove(pv);
      expectSingleAttachBeforeRender(isNull);
    });

    test('resizing RenderView across visible, partial, off-screen, and empty bounds and multi-view '
        'bounds update cached and scene-attached regions', () {
      final attachedByScene = Map<ui.Scene, Float64List?>.identity();
      debugAttachHitTestRegionsToSceneOverride = (ui.Scene scene, Float64List? regions) {
        attachedByScene[scene] = regions;
      };
      addTearDown(() => debugAttachHitTestRegionsToSceneOverride = null);

      const overlayA = Rect.fromLTWH(510, 120, 30, 30);
      const overlayB = Rect.fromLTWH(560, 120, 30, 30);
      final countingRoot = _CountingVisitChildrenBox(
        child: _OutsideBoundsStack(<RenderBox>[
          _at(const Rect.fromLTWH(500, 100, 100, 100), _platformView(1)),
          _at(overlayA, _hitTarget()),
          _at(overlayB, _hitTarget()),
        ]),
      );
      Float64List? lastRenderedRegions;
      final PipelineOwner owner = createViewOwner(
        countingRoot,
        configuration: _viewConfiguration(devicePixelRatio: 2.0),
        onRender: (ui.Scene scene) => lastRenderedRegions = attachedByScene.remove(scene),
      );
      final view = owner.rootNode! as RenderView;
      final Float64List bothExpected = _payload(<int, List<Rect>>{
        1: const <Rect>[overlayA, overlayB],
      }, scale: 2.0);
      final Float64List partialExpected = _payload(<int, List<Rect>>{
        1: const <Rect>[overlayA],
      }, scale: 2.0);

      void resizeAndExpect(Size size, Float64List? expected, {bool expectNoWalk = false}) {
        view.configuration = _viewConfiguration(devicePixelRatio: 2.0, size: size);
        countingRoot.visitChildrenCount = 0;
        compositeOwner(owner);
        expect(debugLastHitTestRegionsFor(owner), expected, reason: 'size=$size');
        expect(lastRenderedRegions, expected, reason: 'size=$size');
        expect(
          computeHitTestRegions(view, enableEarlyStop: false),
          expected,
          reason: 'parity size=$size',
        );
        if (expectNoWalk) {
          expect(countingRoot.visitChildrenCount, 0, reason: 'size=$size');
        }
      }

      resizeAndExpect(const Size(800, 600), bothExpected);
      resizeAndExpect(const Size(550, 600), partialExpected);
      resizeAndExpect(const Size(400, 600), null);
      expect(attachedPlatformViewsFor(owner), hasLength(1));
      resizeAndExpect(Size.zero, null, expectNoWalk: true);
      resizeAndExpect(const Size(800, 600), bothExpected);

      final Float64List restored = debugLastHitTestRegionsFor(owner)!;
      compositeOwner(owner);
      expect(identical(debugLastHitTestRegionsFor(owner), restored), isTrue);
      expect(identical(lastRenderedRegions, restored), isTrue);

      // Multi-view: distinct physical sizes and DPRs clip identically-placed PVs independently.
      const multiOverlay = Rect.fromLTWH(310, 110, 40, 40);
      Float64List? view1Attached;
      Float64List? view2Attached;
      final fakeView1 = _FakeFlutterView(
        viewId: nextFakeViewId++,
        devicePixelRatio: 1.5,
        physicalSize: const Size(1200, 900),
        onRender: (ui.Scene scene) => view1Attached = attachedByScene.remove(scene),
      );
      final fakeView2 = _FakeFlutterView(
        viewId: nextFakeViewId++,
        devicePixelRatio: 2.0,
        physicalSize: const Size(500, 600),
        onRender: (ui.Scene scene) => view2Attached = attachedByScene.remove(scene),
      );
      _OutsideBoundsStack buildMultiViewStack(int viewId) => _OutsideBoundsStack(<RenderBox>[
        _at(const Rect.fromLTWH(300, 100, 100, 100), _platformView(viewId)),
        _at(multiOverlay, _hitTarget()),
      ]);
      final view1Counter = _CountingVisitChildrenBox(child: buildMultiViewStack(2));
      final PipelineOwner owner1 = createViewOwner(
        view1Counter,
        parent: binding.rootPipelineOwner,
        registerWithBinding: true,
        fakeView: fakeView1,
      );
      final PipelineOwner owner2 = createViewOwner(
        buildMultiViewStack(3),
        parent: binding.rootPipelineOwner,
        registerWithBinding: true,
        fakeView: fakeView2,
      );

      binding.pumpCompleteFrame();
      final Float64List expectedView1 = _payload(<int, List<Rect>>{
        2: const <Rect>[multiOverlay],
      }, scale: 1.5);
      expect(debugLastHitTestRegionsFor(owner1), expectedView1);
      expect(view1Attached, expectedView1);
      expect(debugLastHitTestRegionsFor(owner2), isNull);
      expect(view2Attached, isNull);

      fakeView1.physicalSize = Size.zero;
      fakeView2.physicalSize = const Size(700, 600);
      binding.handleMetricsChanged();
      view1Counter.visitChildrenCount = 0;
      binding.pumpCompleteFrame();

      final Float64List expectedView2 = _payload(<int, List<Rect>>{
        3: const <Rect>[multiOverlay],
      }, scale: 2.0);
      expect(debugLastHitTestRegionsFor(owner1), isNull);
      expect(view1Attached, isNull);
      expect(view1Counter.visitChildrenCount, 0);
      expect(debugLastHitTestRegionsFor(owner2), expectedView2);
      expect(view2Attached, expectedView2);
    });

    test('debugLastHitTestRegionsFor traverses child owners even when parent has a rootNode, and clears when dropped', () {
      final Rect claim = _ltwh(10, 20, 80, 40);
      final PipelineOwner parentOwner = createViewOwner(_stack([_targetAt(claim)]));
      final PipelineOwner childOwner = createPvView(1, claim);
      parentOwner.adoptChild(childOwner);
      var childDropped = false;
      addTearDown(() {
        if (!childDropped) {
          parentOwner.dropChild(childOwner);
        }
      });

      final Float64List expected = _oneGroup(1, [claim]);

      compositeOwner(parentOwner);
      compositeOwner(childOwner);
      expect(regionsOf([childOwner, parentOwner]), [expected, expected]);

      // Dropping and detaching the child clears debugLastHitTestRegionsFor on
      // both parentOwner and childOwner.
      parentOwner.dropChild(childOwner);
      childDropped = true;
      expect(debugLastHitTestRegionsFor(parentOwner), isNull);

      childOwner.rootNode = null;
      expect(debugLastHitTestRegionsFor(childOwner), isNull);
    });

    test('moving a PlatformViewRenderBox between PipelineOwners clears the old view scene and updates the new view scene on compositeFrame', () {
      final attached1 = <Float64List?>[];
      final attached2 = <Float64List?>[];
      final Rect claim1 = _ltwh(10, 20, 80, 40);
      final Rect claim2 = _ltwh(30, 50, 70, 60);
      final PlatformViewRenderBox pv = _platformView(1);
      final RenderStack root1 = _stack([_at(_ltwh(0, 0, 200, 200), pv), _targetAt(claim1)]);
      final RenderStack root2 = _stack([_targetAt(claim2)]);

      final regionsByScene = Map<ui.Scene, Float64List?>.identity();
      debugAttachHitTestRegionsToSceneOverride = (ui.Scene scene, Float64List? regions) {
        regionsByScene[scene] = regions;
      };
      addTearDown(() => debugAttachHitTestRegionsToSceneOverride = null);

      final PipelineOwner owner1 = createViewOwner(
        root1,
        onRender: (ui.Scene scene) => attached1.add(regionsByScene.remove(scene)),
      );
      final PipelineOwner owner2 = createViewOwner(
        root2,
        onRender: (ui.Scene scene) => attached2.add(regionsByScene.remove(scene)),
      );

      final Float64List expected1 = _oneGroup(1, [claim1]);
      final Float64List expected2 = _oneGroup(1, [claim2]);

      compositeOwner(owner1);
      compositeOwner(owner2);
      expect(attached1, <Float64List?>[expected1]);
      expect(attached2, <Float64List?>[null]);
      expect(regionsOf([owner1, owner2]), [expected1, null]);

      root1.remove(pv);
      root2.insert(_at(_ltwh(0, 0, 300, 300), pv));
      compositeOwner(owner1);
      compositeOwner(owner2);
      expect(attached1, <Float64List?>[expected1, null]);
      expect(attached2, <Float64List?>[null, expected2]);
      expect(regionsOf([owner1, owner2]), [null, expected2]);
    });

    test('invisible platform views skip the hit-test region walk and clear previously reported regions', () {
      enableTimelineCollection();

      expect(debugIsInvisiblePlatformViewOverride, isNull);
      expect(isInvisiblePlatformView(999999), isFalse);

      final invisibleIds = <int>{1};
      _setInvisiblePlatformViews(invisibleIds);
      expect(isInvisiblePlatformView(1), isTrue);
      expect(isInvisiblePlatformView(2), isFalse);

      final attached = <(ui.Scene, Float64List?)>[];
      debugAttachHitTestRegionsToSceneOverride = (ui.Scene scene, Float64List? regions) {
        attached.add((scene, regions));
      };
      addTearDown(() => debugAttachHitTestRegionsToSceneOverride = null);

      const claim = Rect.fromLTWH(10, 20, 100, 50);
      final ignorer = RenderIgnorePointer(ignoring: false, child: _hitTarget());
      final absorber = RenderAbsorbPointer(absorbing: false, child: ignorer);
      final sliverIgnorer = RenderSliverIgnorePointer(ignoring: false);
      var visualUpdates = 0;
      final updateOwner = PipelineOwner(onNeedVisualUpdate: () => visualUpdates += 1);
      final RenderStack updateRoot = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(1)),
        _at(claim, absorber),
        RenderViewport(
          crossAxisDirection: AxisDirection.right,
          offset: ViewportOffset.zero(),
          children: <RenderSliver>[sliverIgnorer],
        ),
      ]);
      updateOwner.rootNode = updateRoot;
      addTearDown(() {
        updateOwner.rootNode = null;
        updateOwner.dispose();
      });
      expect(hasAttachedPlatformViews(updateOwner), isFalse);
      visualUpdates = 0;
      ignorer.ignoring = true;
      absorber.absorbing = true;
      sliverIgnorer.ignoring = true;
      expect(visualUpdates, 0);

      invisibleIds.remove(1);
      expect(hasAttachedPlatformViews(updateOwner), isTrue);
      ignorer.ignoring = false;
      absorber.absorbing = false;
      sliverIgnorer.ignoring = false;
      expect(visualUpdates, 3);
      invisibleIds.add(1);

      final PlatformViewRenderBox pv1 = _platformView(1);
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 300, 300), pv1),
        _at(claim, _hitTarget()),
      ]);
      final PipelineOwner owner = createViewOwner(root);

      final Float64List expected = _payload(<int, List<Rect>>{
        1: <Rect>[claim],
      });
      final Float64List expectedSwapped = _payload(<int, List<Rect>>{
        2: <Rect>[claim],
      });

      // The platform view is opaque and attached, but marked invisible, so
      // hasAttachedPlatformViews returns false and flushHitTestRegions /
      // compositeFrame pay zero walk cost and attach null.
      expect(attachedPlatformViewsFor(owner), <PlatformViewRenderBox>[pv1]);
      expect(hasAttachedPlatformViews(owner), isFalse);

      FlutterTimeline.debugReset();
      layoutAndFlushRegions(owner);
      expect(debugLastHitTestRegionsFor(owner), isNull);
      expect(hitTestRegionTimelineCount(), 0);

      attached.clear();
      FlutterTimeline.debugReset();
      compositeOwner(owner);
      expect(debugLastHitTestRegionsFor(owner), isNull);
      expect(attached.single.$2, isNull);
      expect(hitTestRegionTimelineCount(), 0);

      // Swapping the attached render box's controller to a visible viewId
      // starts walking without detaching, and swapping back clears with zero
      // walk cost.
      pv1.controller = FakePlatformViewController(2);
      expect(hasAttachedPlatformViews(owner), isTrue);
      FlutterTimeline.debugReset();
      layoutAndFlushRegions(owner);
      expect(debugLastHitTestRegionsFor(owner), expectedSwapped);
      expect(hitTestRegionTimelineCount(), 1);

      pv1.controller = FakePlatformViewController(1);
      expect(hasAttachedPlatformViews(owner), isFalse);
      FlutterTimeline.debugReset();
      layoutAndFlushRegions(owner);
      expect(debugLastHitTestRegionsFor(owner), isNull);
      expect(hitTestRegionTimelineCount(), 0);

      // Once viewId 1 becomes visible, the pass walks and reports regions.
      invisibleIds.remove(1);
      expect(hasAttachedPlatformViews(owner), isTrue);
      FlutterTimeline.debugReset();
      layoutAndFlushRegions(owner);
      expect(debugLastHitTestRegionsFor(owner), expected);
      expect(hitTestRegionTimelineCount(), 1);

      // Becoming invisible again clears with zero walk cost.
      invisibleIds.add(1);
      expect(hasAttachedPlatformViews(owner), isFalse);
      FlutterTimeline.debugReset();
      layoutAndFlushRegions(owner);
      layoutAndFlushRegions(owner);
      expect(debugLastHitTestRegionsFor(owner), isNull);
      expect(hitTestRegionTimelineCount(), 0);

      // The same zero-walk-cost short-circuit and clearing apply through
      // flushViewHitTestRegions inside RenderView.compositeFrame.
      invisibleIds.remove(1);
      attached.clear();
      FlutterTimeline.debugReset();
      compositeOwner(owner);
      expect(debugLastHitTestRegionsFor(owner), expected);
      expect(attached.single.$2, expected);
      expect(hitTestRegionTimelineCount(), 1);

      invisibleIds.add(1);
      attached.clear();
      FlutterTimeline.debugReset();
      compositeOwner(owner);
      expect(debugLastHitTestRegionsFor(owner), isNull);
      expect(attached.single.$2, isNull);
      expect(hitTestRegionTimelineCount(), 0);
    });

    test('detaching the last visible platform view while an invisible view remains clears with zero walk cost', () {
      enableTimelineCollection();
      _setInvisiblePlatformViews(const <int>{1});

      final events = <String>[];
      final attached = <(ui.Scene, Float64List?)>[];
      debugAttachHitTestRegionsToSceneOverride = (ui.Scene scene, Float64List? regions) {
        events.add('attach');
        attached.add((scene, regions));
      };
      addTearDown(() => debugAttachHitTestRegionsToSceneOverride = null);

      const claimOverPv1 = Rect.fromLTWH(10, 10, 50, 50);
      const claimOverPv2 = Rect.fromLTWH(10, 220, 80, 40);
      final PlatformViewRenderBox pv1 = _platformView(1);
      final PlatformViewRenderBox pv2 = _platformView(2);
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 200, 200), pv1),
        _at(claimOverPv1, _hitTarget()),
        _at(const Rect.fromLTWH(0, 200, 200, 200), pv2),
        _at(claimOverPv2, _hitTarget()),
      ]);
      final PipelineOwner owner = createViewOwner(root, onRender: (_) => events.add('render'));
      final Float64List expectedPv2 = _payload(<int, List<Rect>>{
        2: <Rect>[claimOverPv2],
      });

      // Both views are attached, but only pv2 is visible, so the pass walks
      // and attaches only pv2's group.
      expect(attachedPlatformViewsFor(owner).toSet(), <PlatformViewRenderBox>{pv1, pv2});
      expect(hasAttachedPlatformViews(owner), isTrue);
      FlutterTimeline.debugReset();
      compositeOwner(owner);
      expect(events, <String>['attach', 'render']);
      expect(debugLastHitTestRegionsFor(owner), expectedPv2);
      expect(attached.single.$2, expectedPv2);
      expect(hitTestRegionTimelineCount(), 1);

      // Detaching pv2 leaves only invisible pv1 attached; compositeFrame()
      // short-circuits with zero walk cost, clears cached regions, and
      // attaches null to the rendered Scene.
      root.remove(pv2);
      expect(attachedPlatformViewsFor(owner), <PlatformViewRenderBox>[pv1]);
      expect(hasAttachedPlatformViews(owner), isFalse);
      events.clear();
      attached.clear();
      FlutterTimeline.debugReset();
      compositeOwner(owner);
      expect(events, <String>['attach', 'render']);
      expect(debugLastHitTestRegionsFor(owner), isNull);
      expect(attached.single.$2, isNull);
      expect(hitTestRegionTimelineCount(), 0);

      // A second compositeFrame() with only invisible pv1 still attached keeps
      // zero walk cost and continues attaching null.
      attached.clear();
      FlutterTimeline.debugReset();
      compositeOwner(owner);
      expect(attached.single.$2, isNull);
      expect(hitTestRegionTimelineCount(), 0);
    });

    test('multi-view compositeFrame skips views with only invisible platform views and keeps zero walk cost across hitTestBehavior toggles', () {
      enableTimelineCollection();
      _setInvisiblePlatformViews(const <int>{1});

      const claim1 = Rect.fromLTWH(10, 20, 60, 40);
      const claim2 = Rect.fromLTWH(30, 50, 70, 50);
      final PlatformViewRenderBox pv1 = _platformView(1);
      final PlatformViewRenderBox pv2 = _platformView(2);
      final PipelineOwner owner1 = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), pv1),
          _at(claim1, _hitTarget()),
        ]),
        parent: binding.rootPipelineOwner,
        registerWithBinding: true,
      );
      final PipelineOwner owner2 = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), pv2),
          _at(claim2, _hitTarget()),
        ]),
        parent: binding.rootPipelineOwner,
        registerWithBinding: true,
      );
      final Float64List expected2 = _payload(<int, List<Rect>>{
        2: <Rect>[claim2],
      });

      // Frame 1: only owner2 walks; owner1 has an attached invisible view and
      // pays zero walk cost.
      expect(attachedPlatformViewsFor(owner1), <PlatformViewRenderBox>[pv1]);
      expect(hasAttachedPlatformViews(owner1), isFalse);
      expect(attachedPlatformViewsFor(owner2), <PlatformViewRenderBox>[pv2]);
      expect(hasAttachedPlatformViews(owner2), isTrue);
      FlutterTimeline.debugReset();
      binding.pumpCompleteFrame();
      expect(hitTestRegionTimelineCount(), 1);
      expect(debugLastHitTestRegionsFor(owner1), isNull);
      expect(debugLastHitTestRegionsFor(owner2), expected2);

      // Toggling hitTestBehavior on invisible pv1 updates attachedPlatformViews
      // but keeps owner1 at zero walk cost on every flush and composite.
      for (final (PlatformViewHitTestBehavior behavior, bool isAttached)
          in const <(PlatformViewHitTestBehavior, bool)>[
            (PlatformViewHitTestBehavior.transparent, false),
            (PlatformViewHitTestBehavior.translucent, true),
            (PlatformViewHitTestBehavior.opaque, true),
          ]) {
        pv1.hitTestBehavior = behavior;
        expect(
          attachedPlatformViewsFor(owner1),
          isAttached ? <PlatformViewRenderBox>[pv1] : isEmpty,
        );
        expect(hasAttachedPlatformViews(owner1), isFalse);
        FlutterTimeline.debugReset();
        layoutAndFlushRegions(owner1);
        compositeOwner(owner1);
        expect(hitTestRegionTimelineCount(), 0);
        expect(debugLastHitTestRegionsFor(owner1), isNull);
      }

      // Once owner2's visible view becomes transparent, a full multi-view frame
      // runs zero walks while owner2 clears and owner1 stays silent.
      pv2.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      FlutterTimeline.debugReset();
      binding.pumpCompleteFrame();
      expect(hitTestRegionTimelineCount(), 0);
      expect(debugLastHitTestRegionsFor(owner1), isNull);
      expect(debugLastHitTestRegionsFor(owner2), isNull);
    });
  });

  group('when the flag is already on before setUp', () {
    late bool initialGroupInterceptorsEnabled;

    setUpAll(() {
      initialGroupInterceptorsEnabled = isAutomaticPointerInterceptorsEnabled;
      isAutomaticPointerInterceptorsEnabled = true;
    });

    tearDownAll(() {
      final bool restored = isAutomaticPointerInterceptorsEnabled;
      isAutomaticPointerInterceptorsEnabled = initialGroupInterceptorsEnabled;
      // tearDown restored the value the test started with, not a hardcoded false.
      expect(restored, isTrue);
    });

    test('multi-view compositeFrame flushes independently on behavior swaps and flag toggles', () {
      final Rect claim1 = _ltwh(10, 20, 50, 40);
      final Rect claim2 = _ltwh(30, 40, 70, 60);
      final PlatformViewRenderBox pv1 = _platformView(
        1,
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      );
      final PlatformViewRenderBox pv2 = _platformView(2);
      final PipelineOwner owner1 = createPvView(
        1,
        claim1,
        pv: pv1,
        parent: binding.rootPipelineOwner,
        registerWithBinding: true,
      );
      final PipelineOwner owner2 = createPvView(
        2,
        claim2,
        pv: pv2,
        parent: binding.rootPipelineOwner,
        registerWithBinding: true,
      );
      final Float64List expected1 = _oneGroup(1, [claim1]);
      final Float64List expected2 = _oneGroup(2, [claim2]);

      final owners = [owner1, owner2];
      binding.pumpCompleteFrame();
      expect(regionsOf(owners), [null, expected2]);

      pv1.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      pv2.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      binding.pumpCompleteFrame();
      expect(regionsOf(owners), [expected1, null]);

      isAutomaticPointerInterceptorsEnabled = false;
      expect(regionsOf(owners), [expected1, null]);
      binding.pumpCompleteFrame();
      expect(regionsOf(owners), [null, null]);

      isAutomaticPointerInterceptorsEnabled = true;
      pv2.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      binding.phase = EnginePhase.paint;
      binding.pumpCompleteFrame();
      expect(regionsOf(owners), [null, null]);

      binding.phase = EnginePhase.composite;
      binding.pumpCompleteFrame();
      expect(regionsOf(owners), [expected1, expected2]);

      // Leave the flag off so tearDown restoration is exercised.
      isAutomaticPointerInterceptorsEnabled = false;
      binding.pumpCompleteFrame();
      expect(regionsOf(owners), [null, null]);
    });
  });

  group('geometry', () {
    test('only content painted after and overlapping a platform view claims, grouped under the '
        'most recent platform view in physical pixels', () {
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);
      final Rect buttonOverPv1 = _ltwh(20, 30, 80, 40);
      final Rect overhangingClaim = _ltwh(320, 200, 120, 100);
      final Rect dialogHeader = _ltwh(100, 100, 200, 40);
      final Rect buttonOverPv2 = _ltwh(120, 160, 50, 30);
      // Painted after PV2 but only overlaps PV1: still attributed to PV2.
      final Rect onlyOverPv1 = _ltwh(320, 20, 40, 40);
      expect(
        regionsFor(
          _stack([
            _targetAt(_ltwh(10, 20, 80, 40)), // Below PV1.
            _pvAt(_ltwh(0, 0, 400, 400), 1),
            _targetAt(_ltwh(450, 450, 50, 50)), // Beside PV1.
            _targetAt(buttonOverPv1),
            _targetAt(overhangingClaim), // Sent whole, not clipped to PV1.
            _targetAt(dialogHeader),
            _pvAt(_ltwh(100, 140, 200, 200), 2),
            _targetAt(buttonOverPv2),
            _targetAt(onlyOverPv1),
          ]),
        ),
        _payload({
          1: [buttonOverPv1, overhangingClaim, dialogHeader],
          2: [buttonOverPv2, onlyOverPv1],
        }, scale: 2.0),
      );
    });

    test(
      'claims are grouped under the platform view painted most recently before them when uncovered',
      () {
        // Full-screen barrier covers PV1 and empties its uncovered rects, so
        // onlyOverPv1 is dropped while PV2 still receives buttonOverPv2.
        const buttonOverPv1 = Rect.fromLTWH(20, 30, 80, 40);
        const barrier = Rect.fromLTWH(0, 0, 800, 600);
        const dialogHeader = Rect.fromLTWH(100, 100, 200, 40);
        const buttonOverPv2 = Rect.fromLTWH(120, 160, 50, 30);
        const onlyOverPv1 = Rect.fromLTWH(320, 20, 40, 40);
        RenderStack buildBarrierStack(Rect cover) => _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
          _at(buttonOverPv1, _hitTarget()),
          _at(cover, _hitTarget()),
          _at(dialogHeader, _hitTarget()),
          _at(const Rect.fromLTWH(100, 140, 200, 200), _platformView(2)),
          _at(buttonOverPv2, _hitTarget()),
          _at(onlyOverPv1, _hitTarget()),
        ]);
        expectRegionsWithParity(
          buildBarrierStack(barrier),
          _payload(<int, List<Rect>>{
            1: <Rect>[barrier],
            2: <Rect>[buttonOverPv2],
          }),
          byteIdentical: true,
          reason: 'full barrier covers PV1',
        );
        const partialBarrier = Rect.fromLTWH(0, 0, 300, 600);
        expectRegionsWithParity(
          buildBarrierStack(partialBarrier),
          _payload(<int, List<Rect>>{
            1: <Rect>[partialBarrier],
            2: <Rect>[buttonOverPv2, onlyOverPv1],
          }),
          byteIdentical: true,
          reason: 'partial barrier leaves PV1 strip uncovered',
        );
      },
    );

    test('paint clips, empty boxes, edge-touching boxes, singular/non-finite transforms, '
        'and unlaid-out roots are handled accurately', () {
      RenderBox clippedAway(RenderBox child) => RenderClipRect(child: _translated(200, 200, child));

      expect(
        regionsFor(
          _stack([
            _at(_ltwh(0, 0, 50, 50), clippedAway(_platformView(1))),
            _targetAt(_ltwh(210, 210, 50, 50)),
            _pvAt(_ltwh(0, 0, 300, 300), 2),
            _at(_ltwh(10, 10, 50, 50), clippedAway(_hitTarget())),
            _at(_ltwh(100, 100, 60, 60), RenderClipRect(child: _translated(30, 30, _hitTarget()))),
          ]),
        ),
        _payload({
          2: [_ltrb(130, 130, 160, 160)],
        }),
      );

      final RenderStack emptyRoot = _stack([_pvAt(Rect.zero, 1), _targetAt(_ltwh(0, 0, 100, 50))]);
      expect(regionsFor(emptyRoot), isNull);
      emptyRoot
        ..add(_pvAt(_ltwh(0, 0, 300, 300), 2))
        ..add(_targetAt(_ltwh(50, 50, 0, 0)));
      expect(regionsAfterFrame(), _oneGroup(2, []));

      // Empty RenderCustomPaint skips painter and foregroundPainter hitTest,
      // while a zero-size box with a registered region visitor still claims a
      // non-empty padded local rect.
      final painter = _CountingHitTestPainter();
      final foregroundPainter = _CountingHitTestPainter();
      expect(
        regionsFor(
          _pvStack(2, [
            for (final size in const [Size.zero, Size(0, 50), Size(50, 0)])
              _at(
                const Offset(50, 50) & size,
                RenderCustomPaint(painter: painter, foregroundPainter: foregroundPainter),
              ),
            _at(_ltwh(50, 50, 0, 0), _RegionHitTestBox([_ltrb(-10, -10, 10, 10)])),
          ], size: 300),
        ),
        _oneGroup(2, [_ltrb(40, 40, 60, 60)]),
      );
      expect(painter.calls, 0);
      expect(foregroundPainter.calls, 0);

      final Rect claim = _ltwh(120, 120, 80, 40);
      final Rect pvRect = _ltrb(100, 100, 300, 300);
      for (final (String label, Matrix4 matrix) in [
        ('zero X scale', Matrix4.diagonal3Values(0, 1, 1)),
        ('zero Y scale', Matrix4.diagonal3Values(1, 0, 1)),
        ('zero matrix', Matrix4.zero()),
        ('rank-deficient 2D shear', Matrix4(1, 1, 0, 0, 1, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1)),
        ('90-degree Y rotation', Matrix4(0, 0, 1, 0, 0, 1, 0, 0, -1, 0, 0, 0, 0, 0, 0, 1)),
        ('infinite translation', Matrix4.translationValues(double.infinity, 0, 0)),
        ('NaN translation', Matrix4.translationValues(double.nan, 0, 0)),
      ]) {
        // Non-finite translations cannot be inverted safely during debug
        // hit-test checks without triggering HitTestResult.pushTransform's
        // assertion.
        debugCheckHitTestRegions = label != 'infinite translation' && label != 'NaN translation';
        final RenderStack sole = _stack([
          _at(pvRect, RenderTransform(transform: matrix, child: _platformView(2))),
        ]);
        layout(sole);
        expect(computeHitTestRegions(sole), isNull, reason: label);

        final RenderStack between = _stack([
          _pvAt(pvRect, 1),
          _at(pvRect, RenderTransform(transform: matrix, child: _platformView(2))),
          _at(claim, RenderTransform(transform: matrix, child: _hitTarget())),
          _targetAt(claim),
        ]);
        layout(between);
        expect(computeHitTestRegions(between), _oneGroup(1, [claim]), reason: label);
      }
      debugCheckHitTestRegions = true;

      // Edge- and corner-touching boxes do not overlap; 1px interior overlap does.
      final RenderStack edgeRoot = _stack([
        _pvAt(pvRect, 1),
        for (final r in [
          _ltrb(50, 100, 100, 300),
          _ltrb(100, 50, 300, 100),
          _ltrb(300, 100, 350, 300),
          _ltrb(100, 300, 300, 350),
          _ltrb(300, 300, 350, 350),
        ])
          _targetAt(r),
      ]);
      expect(regionsFor(edgeRoot), _oneGroup(1, []));
      final Rect onePixelOverlap = _ltrb(299, 299, 350, 350);
      edgeRoot.add(_targetAt(onePixelOverlap));
      expect(regionsAfterFrame(), _oneGroup(1, [onePixelOverlap]));

      // Unlaid-out root RenderClipRect returns null without throwing.
      final PlatformViewRenderBox laidOutPv = _platformView(1);
      layout(laidOutPv);
      binding.renderView.child = null;
      final unlaidOutRoot = RenderClipRect(child: laidOutPv);
      final unlaidOutOwner = PipelineOwner()..rootNode = unlaidOutRoot;
      flushHitTestRegions(unlaidOutOwner);
      expect(debugLastHitTestRegionsFor(unlaidOutOwner), isNull);
      unlaidOutOwner
        ..rootNode = null
        ..dispose();
      unlaidOutRoot.child = null;
    });

    test('RenderBox hit bounds clip Flutter claims without clipping overflowing platform views '
        'across containers, clip modes, and devicePixelRatios', () {
      RenderBox verifyCase(
        String label,
        RenderBox root,
        Map<int, List<Rect>> expected, {
        double dpr = 1.0,
      }) {
        binding.renderView.configuration = _viewConfiguration(devicePixelRatio: dpr);
        expect(regionsFor(root), _payload(expected, scale: dpr), reason: label);
        return root;
      }

      verifyCase(
        'overflowing children across Clip.none Stack, OverflowBox, and hardEdge Stack at 2x DPR',
        _stack([
          _at(
            _ltwh(0, 0, 100, 100),
            _stack([
              _pvAt(_ltwh(0, 0, 250, 100), 1),
              _targetAt(_ltwh(50, 20, 120, 40)),
              _targetAt(_ltwh(130, 20, 50, 40)),
              _at(_ltwh(50, 60, 100, 60), RenderAbsorbPointer()),
            ], clipBehavior: Clip.none),
          ),
          _targetAt(_ltwh(150, 20, 60, 40)),
          _at(_ltwh(0, 150, 100, 100), _overflowBox(250, 100, _platformView(2))),
          _at(_ltwh(0, 150, 80, 60), _overflowBox(160, 60, _hitTarget())),
          _at(_ltwh(0, 210, 80, 40), _overflowBox(160, 40, RenderAbsorbPointer())),
          _at(
            _ltwh(150, 150, 40, 40),
            _overflowBox(
              150,
              40,
              RenderPadding(padding: const EdgeInsets.only(left: 100), child: _hitTarget()),
            ),
          ),
          _targetAt(_ltwh(150, 170, 60, 40)),
          _at(_ltwh(0, 300, 100, 100), _stack([_pvAt(_ltwh(0, 0, 250, 100), 3)])),
          _targetAt(_ltwh(150, 320, 60, 40)),
          _targetAt(_ltwh(20, 320, 40, 40)),
        ]),
        {
          1: [_ltrb(50, 20, 100, 60), _ltrb(50, 60, 100, 100), _ltwh(150, 20, 60, 40)],
          2: [_ltrb(0, 150, 80, 210), _ltrb(0, 210, 80, 250), _ltwh(150, 170, 60, 40)],
          3: [_ltwh(20, 320, 40, 40)],
        },
        dpr: 2.0,
      );

      final RenderBox absorbOverflowRoot = verifyCase(
        'AbsorbPointer wrapping overflowing platform views',
        _stack([
          _at(
            _ltwh(0, 0, 100, 100),
            _stack([
              _at(_ltwh(0, 0, 220, 100), RenderAbsorbPointer(child: _platformView(1))),
            ], clipBehavior: Clip.none),
          ),
          _targetAt(_ltwh(130, 20, 60, 40)),
          _at(
            _ltwh(0, 150, 100, 100),
            RenderAbsorbPointer(child: _overflowBox(220, 100, _platformView(2))),
          ),
          _targetAt(_ltwh(130, 170, 60, 40)),
        ]),
        {
          1: [_ltrb(0, 0, 100, 100), _ltwh(130, 20, 60, 40)],
          2: [_ltrb(0, 150, 100, 250), _ltwh(130, 170, 60, 40)],
        },
      );
      // Verify Flutter hit-testing matches: inside the absorber (50, 50) and
      // over the sibling target (150, 40) hit, while the overflowing PV area
      // outside the absorber's bounds (150, 80) misses.
      expect(
        absorbOverflowRoot.hitTest(BoxHitTestResult(), position: const Offset(50, 50)),
        isTrue,
      );
      expect(
        absorbOverflowRoot.hitTest(BoxHitTestResult(), position: const Offset(150, 40)),
        isTrue,
      );
      expect(
        absorbOverflowRoot.hitTest(BoxHitTestResult(), position: const Offset(150, 80)),
        isFalse,
      );

      RenderBox clipNone(RenderBox child) => RenderClipRect(clipBehavior: Clip.none, child: child);
      final RenderBox nestedClip = RenderClipRect(
        child: _translated(
          50,
          0,
          clipNone(
            _translated(
              -30,
              0,
              _stack([
                _pvAt(_ltwh(0, 0, 150, 100), 2),
                _targetAt(_ltwh(0, 0, 150, 100)),
              ], clipBehavior: Clip.none),
            ),
          ),
        ),
      );
      final RenderBox clipNoneRoot = verifyCase(
        'Clip.none RenderClipRect and nested RenderClipRect',
        _stack([
          _at(_ltwh(0, 0, 100, 100), clipNone(_translated(60, 0, _platformView(1)))),
          _at(_ltwh(0, 0, 100, 100), clipNone(_translated(60, 0, _hitTarget()))),
          _targetAt(_ltwh(110, 20, 40, 40)),
          _at(_ltwh(0, 150, 150, 100), nestedClip),
          _targetAt(_ltwh(25, 170, 20, 20)),
          _targetAt(_ltwh(155, 170, 20, 20)),
        ]),
        {
          1: [_ltrb(60, 0, 100, 100), _ltwh(110, 20, 40, 40)],
          2: [_ltrb(50, 150, 150, 250), _ltwh(25, 170, 20, 20)],
        },
      );
      // Inside the Clip.none RenderClipRect bounds (80, 80) hits; outside its
      // own RenderBox bounds (120, 80) misses even though painting is unclipped.
      expect(clipNoneRoot.hitTest(BoxHitTestResult(), position: const Offset(80, 80)), isTrue);
      expect(clipNoneRoot.hitTest(BoxHitTestResult(), position: const Offset(120, 80)), isFalse);
    });

    test('RenderTransform, RenderFractionalTranslation, and RenderFollowerLayer hit-test outside '
        'their own bounds (including negative scales), while enclosing RenderBoxes still clip', () {
      final link = LayerLink();
      final RenderBox directTarget = _hitTarget();
      final RenderBox wrappedTarget = _hitTarget();
      final RenderBox mirroredTarget = _hitTarget();
      RenderBox tight60x40(RenderBox child) => RenderConstrainedBox(
        additionalConstraints: const BoxConstraints.tightFor(width: 60, height: 40),
        child: child,
      );
      RenderBox mirrorX(RenderBox child) =>
          RenderTransform(transform: Matrix4.diagonal3Values(-1, 1, 1), child: child);

      final RenderStack root = _stack([
        _pvAt(_ltwh(0, 0, 500, 350), 1),
        _at(_ltwh(10, 10, 50, 40), _translated(100, 0, directTarget)),
        _at(
          _ltwh(10, 80, 50, 40),
          RenderFractionalTranslation(translation: const Offset(2, 0), child: _hitTarget()),
        ),
        _at(_ltwh(110, 150, 50, 40), RenderLeaderLayer(link: link)),
        _at(
          _ltwh(10, 150, 50, 40),
          RenderFollowerLayer(link: link, offset: const Offset(20, 10), child: _hitTarget()),
        ),
        _at(_ltwh(10, 220, 60, 40), tight60x40(_translated(100, 0, wrappedTarget))),
        _at(_ltwh(10, 270, 60, 40), tight60x40(_translated(30, 0, _hitTarget()))),
        // Mirroring around x=350 maps stack [0, 100] -> [250, 350] and child
        // [60, 160] -> [190, 290]; stack hit bounds clip the claim to [250, 290].
        _at(
          _ltwh(350, 20, 100, 100),
          mirrorX(_stack([_at(_ltwh(60, 10, 100, 40), mirroredTarget)], clipBehavior: Clip.none)),
        ),
        _at(
          _ltwh(200, 380, 100, 100),
          mirrorX(_stack([_pvAt(_ltwh(0, 0, 160, 80), 2)], clipBehavior: Clip.none)),
        ),
        _targetAt(_ltwh(50, 390, 40, 40)),
      ]);

      expect(
        regionsFor(root),
        _payload({
          1: [
            _ltwh(110, 10, 50, 40),
            _ltwh(110, 80, 50, 40),
            _ltwh(130, 160, 50, 40),
            _ltrb(40, 270, 70, 310),
            _ltrb(250, 30, 290, 70),
          ],
          2: [_ltwh(50, 390, 40, 40)],
        }),
      );
      expect(_hitTargetsAt(root, const Offset(130, 30)), contains(directTarget));
      expect(_hitTargetsAt(root, const Offset(130, 240)), isNot(contains(wrappedTarget)));
      expect(_hitTargetsAt(root, const Offset(270, 50)), contains(mirroredTarget));
      expect(_hitTargetsAt(root, const Offset(220, 50)), isNot(contains(mirroredTarget)));

      // A platform view translated completely outside a Clip.none ancestor's hit
      // bounds still emits a group (only inner Flutter targets are hit-clipped).
      const outerDisjointClaim = Rect.fromLTWH(160, 20, 40, 40);
      final Float64List expectedDisjoint = _payload(<int, List<Rect>>{
        1: <Rect>[outerDisjointClaim],
      });
      for (final (String description, RenderBox Function(RenderBox) wrap)
          in <(String, RenderBox Function(RenderBox))>[
            (
              'disjoint RenderClipRect(Clip.none)',
              (RenderBox child) => _translatedClipRect(150, 0, child, clipBehavior: Clip.none),
            ),
            (
              'disjoint RenderStack(Clip.none)',
              (RenderBox child) => _stack(<RenderBox>[
                _at(const Rect.fromLTWH(150, 0, 100, 100), child),
              ], clipBehavior: Clip.none),
            ),
          ]) {
        final RenderStack disjointRoot = _stack(<RenderBox>[
          _at(
            const Rect.fromLTWH(0, 0, 100, 100),
            wrap(
              _stack(<RenderBox>[
                _at(const Rect.fromLTWH(0, 0, 100, 100), _platformView(1)),
                _at(const Rect.fromLTWH(0, 0, 100, 100), _hitTarget()),
              ], clipBehavior: Clip.none),
            ),
          ),
          _at(outerDisjointClaim, _hitTarget()),
        ]);
        expectRegionsWithParity(disjointRoot, expectedDisjoint, reason: description);
      }
    });

    test('zero-sized RenderBox ancestors block Flutter claims even under rotation, '
        'without clipping overflowing platform views', () {
      RenderBox rotatedZeroWidth(RenderBox child) => RenderTransform(
        transform: Matrix4.rotationZ(math.pi / 4),
        child: RenderConstrainedBox(
          additionalConstraints: const BoxConstraints.tightFor(width: 0, height: 100),
          child: child,
        ),
      );

      expect(
        regionsFor(
          _pvStack(1, [
            _at(_ltwh(50, 50, 0, 0), _overflowBox(80, 80, _hitTarget())),
            _at(_ltwh(50, 150, 0, 0), _overflowBox(80, 80, RenderAbsorbPointer())),
            _at(_ltwh(50, 250, 50, 0), _overflowBox(80, 80, _hitTarget())),
            _at(_ltwh(200, 100, 0, 100), rotatedZeroWidth(_overflowBox(100, 100, _hitTarget()))),
          ]),
        ),
        _oneGroup(1, []),
      );
      expect(
        regionsFor(
          _stack([
            _at(_ltwh(20, 20, 0, 0), _overflowBox(120, 80, _platformView(2))),
            _targetAt(_ltwh(40, 30, 50, 40)),
            _at(
              _ltwh(200, 200, 0, 100),
              rotatedZeroWidth(_overflowBox(120, 120, _platformView(3))),
            ),
            _targetAt(_ltwh(210, 290, 40, 40)),
          ]),
        ),
        _payload({
          2: [_ltwh(40, 30, 50, 40)],
          3: [_ltwh(210, 290, 40, 40)],
        }),
      );
    });

    test('claims and platform views map to their exact physical bounds under scaled, mirrored, '
        'rotated and perspective transforms, and singular or non-finite subtrees are skipped', () {
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);
      // Every rect below is in logical pixels; the root view scales it by DPR 2.
      final Rect translatedClaim = _ltwh(45, 65, 100, 50); // (30,40)+(10,20)+(5,5)
      final Rect mirroredClaim = _ltwh(200, 20, 100, 40);
      // 100x40 at (100,100) rotated 90 degrees about its center (150,120) -> 40x100.
      final Rect rotatedClaim = _ltrb(130, 70, 170, 170);
      // 100x40 at origin with w = 1 + 0.01*x maps x=100 to 50 -> 50x40.
      final Rect perspectiveClaim = _ltwh(0, 0, 50, 40);
      final perspective = Matrix4.identity()..setEntry(3, 0, 0.01);
      final rotation = Matrix4(0, 1, 0, 0, -1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1);

      expect(
        regionsFor(
          _pvStack(1, [
            _at(_ltwh(30, 40, 100, 50), _translated(10, 20, _translated(5, 5, _hitTarget()))),
            _at(
              mirroredClaim,
              RenderTransform(
                transform: Matrix4.diagonal3Values(-1, 1, 1),
                alignment: Alignment.center,
                child: _hitTarget(),
              ),
            ),
            _at(
              _ltwh(100, 100, 100, 40),
              RenderTransform(
                transform: rotation,
                alignment: Alignment.center,
                child: _hitTarget(),
              ),
            ),
            _at(_ltwh(0, 0, 100, 40), RenderTransform(transform: perspective, child: _hitTarget())),
            // Singular subtree over the platform view claims nothing.
            _at(
              _ltwh(50, 300, 100, 40),
              RenderTransform(transform: Matrix4.diagonal3Values(0, 1, 1), child: _hitTarget()),
            ),
          ]),
        ),
        _payloadCloseTo({
          1: [translatedClaim, mirroredClaim, rotatedClaim, perspectiveClaim],
        }, scale: 2.0),
      );

      // Non-finite transforms cannot be inverted for RenderBox.hitTest without
      // triggering HitTestResult.pushTransform's assertion, so run the
      // non-finite subtree checks without the debug hit-test cross-check.
      debugCheckHitTestRegions = false;
      expect(
        regionsFor(
          _pvStack(1, [
            _at(_ltwh(150, 300, 50, 50), _translated(double.infinity, 0, _hitTarget())),
            _at(_ltwh(250, 300, 50, 50), _translated(0, double.nan, _hitTarget())),
          ]),
        ),
        _oneGroup(1, [], scale: 2.0),
      );
      debugCheckHitTestRegions = true;

      // A vertically mirrored PV starts a group; a non-finite PV starts none.
      final Rect claimOverMirroredPv = _ltwh(150, 120, 40, 30);
      expect(
        regionsFor(
          _stack([
            _at(
              _ltwh(100, 100, 200, 100),
              RenderTransform(
                transform: Matrix4.diagonal3Values(1, -1, 1),
                alignment: Alignment.center,
                child: _platformView(2),
              ),
            ),
            _targetAt(claimOverMirroredPv),
          ]),
        ),
        _payloadCloseTo({
          2: [claimOverMirroredPv],
        }, scale: 2.0),
      );
      expect(
        regionsFor(
          _stack([_at(_ltwh(100, 100, 200, 100), _translated(double.nan, 0, _platformView(3)))]),
        ),
        isNull,
      );
    });

    test('claims map to their exact bounds under chains of mirrors and non-uniform scales', () {
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);
      final mirrorX = Matrix4.diagonal3Values(-1, 1, 1);
      final mirrorY = Matrix4.diagonal3Values(1, -1, 1);
      final mirrorXY = Matrix4.diagonal3Values(-1, -1, 1);
      Matrix4 scale(double x, double y) => Matrix4.diagonal3Values(x, y, 1);
      // Wraps a 40x20 hit target at (100, 100) in transforms (outermost first).
      final cases = <(String, List<(Matrix4, Alignment?)>, Rect)>[
        ('non-uniform positive scale', [(scale(3, 0.5), null)], _ltrb(100, 100, 220, 110)),
        (
          'mirror then non-uniform scale',
          [(mirrorX, Alignment.center), (scale(0.5, 2), null)],
          _ltrb(120, 100, 140, 140),
        ),
        (
          'non-uniform scale then mirror',
          [(scale(2, 0.5), null), (mirrorY, Alignment.center)],
          _ltrb(100, 100, 180, 110),
        ),
        (
          'mirror about the center then about the origin',
          [(mirrorX, Alignment.center), (mirrorX, null)],
          _ltrb(140, 100, 180, 120),
        ),
        (
          'mirror on one axis then the other',
          [(mirrorX, Alignment.center), (mirrorY, null)],
          _ltrb(100, 80, 140, 100),
        ),
        (
          'mirror on both axes twice',
          [(mirrorXY, Alignment.center), (mirrorXY, null)],
          _ltrb(140, 120, 180, 140),
        ),
      ];

      for (final (String description, List<(Matrix4, Alignment?)> chain, Rect expected) in cases) {
        RenderBox claim = _hitTarget();
        for (final (Matrix4 transform, Alignment? alignment) in chain.reversed) {
          claim = RenderTransform(transform: transform, alignment: alignment, child: claim);
        }
        expect(
          regionsFor(_pvStack(1, [_at(_ltwh(100, 100, 40, 20), claim)])),
          _oneGroup(1, [expected], scale: 2.0),
          reason: description,
        );
      }
    });

    test('subtrees whose x and y scales multiply to zero or infinity claim nothing, while '
        'extreme scales with a finite non-zero product still claim', () {
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);
      Matrix4 scale(double x, double y) => Matrix4.diagonal3Values(x, y, 1);
      // Wraps a 20x20 hit target at the origin in scales (outermost first).
      // With DPR 2, x*y can underflow to zero or overflow to infinity.
      final cases = <(String, List<Matrix4>, List<Rect>, bool)>[
        ('product underflows', [scale(1e-200, 1e-200)], [], true),
        // Nested subnormal scales invert to >1e160 and overflow in
        // BoxHitTestResult.addWithPaintTransform, triggering
        // HitTestResult.pushTransform's assertion during hitTest.
        (
          'product underflows across nested scales',
          [scale(1e-160, 1e-160), scale(1e-160, 1e-160)],
          [],
          false,
        ),
        // Overflowing scale products invert to NaN/Infinity in Matrix4.tryInvert,
        // which triggers HitTestResult.pushTransform's assertion during hitTest.
        ('product overflows', [scale(1e300, 1e10)], [], false),
        ('product overflows across nested scales', [scale(1e200, 1), scale(1, 1e200)], [], false),
        ('tiny product', [scale(1e-150, 1e-150)], [_ltrb(0, 0, 20 * 1e-150, 20 * 1e-150)], true),
        // Clipped on the right to the 800x600 stack, which hit tests within
        // its bounds. Inverting the extreme axis scales overflows in
        // HitTestResult.pushTransform, so skip the debug hit-test cross-check.
        ('huge and tiny scales', [scale(1e300, 1e-300)], [_ltrb(0, 0, 800, 20 * 1e-300)], false),
      ];

      for (final (
            String description,
            List<Matrix4> scales,
            List<Rect> expectedRects,
            bool checkHitTest,
          )
          in cases) {
        RenderBox claim = _hitTarget();
        for (final Matrix4 transform in scales.reversed) {
          claim = RenderTransform(transform: transform, child: claim);
        }
        debugCheckHitTestRegions = checkHitTest;
        expect(
          regionsFor(_pvStack(1, [_at(_ltwh(0, 0, 20, 20), claim)])),
          _oneGroup(1, expectedRects, scale: 2.0),
          reason: description,
        );
      }
    });

    test(
      'platform views with edge-touching, zero-area, or nested disjoint paint clips emit no group',
      () {
        final cases = <({String description, Rect container, RenderBox Function(RenderBox) wrap})>[
          (
            description: 'right-edge-touching RenderClipRect',
            container: const Rect.fromLTWH(0, 0, 100, 100),
            wrap: (RenderBox child) => _translatedClipRect(100, 0, child),
          ),
          (
            description: 'bottom-edge-touching RenderClipRect',
            container: const Rect.fromLTWH(0, 0, 100, 100),
            wrap: (RenderBox child) => _translatedClipRect(0, 100, child),
          ),
          (
            description: 'corner-touching RenderClipRect',
            container: const Rect.fromLTWH(0, 0, 100, 100),
            wrap: (RenderBox child) => _translatedClipRect(100, 100, child),
          ),
          (
            description: 'zero-width RenderClipRect',
            container: const Rect.fromLTWH(50, 50, 0, 100),
            wrap: (RenderBox child) => RenderClipRect(child: _overflowBox(100, 100, child)),
          ),
          (
            description: 'rotated zero-width RenderClipRect',
            container: const Rect.fromLTWH(100, 100, 0, 100),
            wrap: (RenderBox child) => RenderTransform(
              transform: Matrix4.rotationZ(math.pi / 4),
              child: RenderClipRect(child: _overflowBox(100, 100, child)),
            ),
          ),
          (
            description: 'nested disjoint RenderClipRects individually overlapping platform view',
            container: const Rect.fromLTWH(0, 0, 80, 100),
            wrap: (RenderBox child) => _translatedClipRect(
              120,
              0,
              _translatedClipRect(-120, 0, _overflowBox(250, 100, child)),
            ),
          ),
          (
            description:
                'nested edge-touching RenderClipRects individually overlapping platform view',
            container: const Rect.fromLTWH(0, 0, 100, 100),
            wrap: (RenderBox child) =>
                _translatedClipRect(100, 0, _translatedClipRect(-50, 0, child)),
          ),
        ];

        for (final testCase in cases) {
          final RenderStack root = _stack(<RenderBox>[
            _at(testCase.container, testCase.wrap(_platformView(1))),
            _at(const Rect.fromLTWH(0, 0, 300, 300), _hitTarget()),
          ]);
          expectRegionsWithParity(root, null, reason: testCase.description);
        }
      },
    );

    test('non-finite and infinite-edge paint clips handle platform views according to intersection validity', () {
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);
      final skippedCases = <({String description, Matrix4 transform, Rect box, Rect clipRect})>[
        (
          description: 'NaN left paint clip',
          transform: Matrix4.identity(),
          box: const Rect.fromLTWH(0, 0, 200, 150),
          clipRect: const Rect.fromLTRB(double.nan, 0, 100, 40),
        ),
        (
          description: 'NaN right paint clip under rotation',
          transform: Matrix4.rotationZ(math.pi / 4),
          box: const Rect.fromLTWH(100, 100, 100, 100),
          clipRect: const Rect.fromLTRB(0, 0, double.nan, 40),
        ),
        (
          description: 'NaN bottom paint clip under rotation',
          transform: Matrix4.rotationZ(math.pi / 4),
          box: const Rect.fromLTWH(0, 0, 100, 100),
          clipRect: const Rect.fromLTRB(0, 0, 40, double.nan),
        ),
        (
          description: 'disjoint positive-infinity paint clip',
          transform: Matrix4.identity(),
          box: const Rect.fromLTWH(0, 0, 100, 100),
          clipRect: const Rect.fromLTRB(500, 0, double.infinity, 200),
        ),
        (
          description: 'disjoint negative-infinity paint clip',
          transform: Matrix4.identity(),
          box: const Rect.fromLTWH(0, 0, 100, 100),
          clipRect: const Rect.fromLTRB(double.negativeInfinity, 0, -50, 200),
        ),
      ];

      for (final testCase in skippedCases) {
        final RenderStack root = _stack(<RenderBox>[
          _at(
            testCase.box,
            RenderTransform(
              transform: testCase.transform,
              child: _TestClipRectBox(clipRect: testCase.clipRect, child: _platformView(1)),
            ),
          ),
          _at(const Rect.fromLTWH(0, 0, 300, 300), _hitTarget()),
        ]);
        expectRegionsWithParity(root, null, reason: testCase.description);
      }

      const overlay = Rect.fromLTWH(20, 20, 40, 40);
      final keptCases = <({String description, Rect clipRect})>[
        (
          description: 'overlapping positive-infinity right paint clip',
          clipRect: const Rect.fromLTRB(0, 0, double.infinity, 200),
        ),
        (
          description: 'overlapping negative-infinity left paint clip',
          clipRect: const Rect.fromLTRB(double.negativeInfinity, 0, 200, 200),
        ),
        (
          description: 'overlapping negative-infinity top paint clip',
          clipRect: const Rect.fromLTRB(0, double.negativeInfinity, 200, 200),
        ),
        (
          description: 'finite paint clip overflowing to infinity under DPR',
          clipRect: const Rect.fromLTRB(0, 0, 1e308, 200),
        ),
      ];
      final Float64List expectedKept = _payload(<int, List<Rect>>{
        1: <Rect>[overlay],
      }, scale: 2.0);

      for (final testCase in keptCases) {
        final RenderStack root = _stack(<RenderBox>[
          _at(
            const Rect.fromLTWH(0, 0, 100, 100),
            _TestClipRectBox(clipRect: testCase.clipRect, child: _platformView(1)),
          ),
          _at(overlay, _hitTarget()),
        ]);
        expectRegionsWithParity(root, expectedKept, reason: testCase.description);
      }
    });

    test('platform views outside RenderView physical bounds emit no group and attract no off-screen claims', () {
      final cases =
          <({String description, double dpr, RenderBox Function() pv, RenderBox Function() claim})>[
            (
              description: 'translated right of view with transformed claimer at 1x DPR',
              dpr: 1.0,
              pv: () =>
                  _at(const Rect.fromLTWH(0, 50, 100, 100), _translated(850, 0, _platformView(1))),
              claim: () =>
                  _at(const Rect.fromLTWH(0, 60, 80, 80), _translated(860, 0, _hitTarget())),
            ),
            (
              description: 'right edge-touching with region claimer at 2x DPR',
              dpr: 2.0,
              pv: () =>
                  _at(const Rect.fromLTWH(0, 50, 100, 100), _translated(800, 0, _platformView(1))),
              claim: () => _at(
                const Rect.fromLTWH(0, 0, 100, 100),
                _RegionHitTestBox(const <Rect>[Rect.fromLTWH(810, 60, 80, 80)]),
              ),
            ),
            (
              description: 'left edge-touching via RenderTransform at 1x DPR',
              dpr: 1.0,
              pv: () =>
                  _at(const Rect.fromLTWH(0, 50, 100, 100), _translated(-100, 0, _platformView(1))),
              claim: () => _at(
                const Rect.fromLTWH(0, 0, 100, 100),
                _RegionHitTestBox(const <Rect>[Rect.fromLTWH(-90, 60, 80, 80)]),
              ),
            ),
            (
              description: 'above view edge-touching positioned outside unclipped stack',
              dpr: 1.0,
              pv: () => _at(const Rect.fromLTWH(50, -100, 100, 100), _platformView(1)),
              claim: () => _at(const Rect.fromLTWH(60, -90, 80, 80), _hitTarget()),
            ),
            (
              description: 'below view positioned outside unclipped stack at 2x DPR',
              dpr: 2.0,
              pv: () => _at(const Rect.fromLTWH(50, 650, 100, 100), _platformView(1)),
              claim: () => _at(const Rect.fromLTWH(60, 660, 80, 80), _hitTarget()),
            ),
          ];

      for (final testCase in cases) {
        binding.renderView.configuration = _viewConfiguration(devicePixelRatio: testCase.dpr);
        final root = _OutsideBoundsStack(<RenderBox>[testCase.pv(), testCase.claim()]);
        expectRegionsWithParity(root, null, reason: testCase.description);
        expect(
          attachedPlatformViewsFor(binding.rootPipelineOwner),
          hasLength(1),
          reason: testCase.description,
        );
      }

      // A non-RenderView RenderBox root keeps viewBounds null so off-screen
      // platform views are not clipped.
      binding.renderView.configuration = _viewConfiguration();
      const offScreenClaim = Rect.fromLTWH(860, 60, 80, 80);
      final unclippedBoxRoot = _OutsideBoundsStack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 50, 100, 100), _translated(850, 0, _platformView(1))),
        _at(const Rect.fromLTWH(0, 0, 100, 100), _RegionHitTestBox(const <Rect>[offScreenClaim])),
      ]);
      expectRegionsWithParity(unclippedBoxRoot, null);
      final Float64List expectedUnclipped = _payload(<int, List<Rect>>{
        1: const <Rect>[offScreenClaim],
      });
      expect(computeHitTestRegions(unclippedBoxRoot), expectedUnclipped);
      expect(computeHitTestRegions(unclippedBoxRoot, enableEarlyStop: false), expectedUnclipped);
    });

    test('platform views partially outside RenderView physical bounds clip claims and barrier '
        'coverage to visible bounds at 0.5x, 1x, and 2x DPR', () {
      const inViewPositive = Rect.fromLTWH(720, 520, 60, 40);
      const inViewNegative = Rect.fromLTWH(20, 20, 60, 40);
      const fullViewBarrier = Rect.fromLTWH(0, 0, 800, 600);

      for (final dpr in const <double>[0.5, 1.0, 2.0]) {
        binding.renderView.configuration = _viewConfiguration(devicePixelRatio: dpr);

        // PV1 at logical (700, 500)-(900, 700) maps to physical (1400, 1000)-(1800, 1400)
        // at 2x DPR, strictly past logical 800x600 so using logical size would drop it.
        final claimsRoot = _OutsideBoundsStack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 200, 200), _translated(700, 500, _platformView(1))),
          _at(inViewPositive, _hitTarget()),
          _at(const Rect.fromLTWH(0, 0, 60, 60), _translated(820, 520, _hitTarget())),
          _at(
            const Rect.fromLTWH(0, 0, 100, 100),
            _RegionHitTestBox(const <Rect>[Rect.fromLTWH(720, 620, 60, 60)]),
          ),
          _at(const Rect.fromLTWH(0, 0, 150, 150), _translated(-50, -50, _platformView(2))),
          _at(inViewNegative, _hitTarget()),
          _at(
            const Rect.fromLTWH(0, 0, 100, 100),
            _RegionHitTestBox(const <Rect>[Rect.fromLTWH(-40, -40, 30, 30)]),
          ),
        ]);
        expectRegionsWithParity(
          claimsRoot,
          _payload(<int, List<Rect>>{
            1: const <Rect>[inViewPositive],
            2: const <Rect>[inViewNegative],
          }, scale: dpr),
          byteIdentical: true,
          reason: 'claims at dpr=$dpr',
        );

        // A view-sized barrier fully covers both partially off-screen platform
        // views' visible rects and triggers currentGroupFullyCovered early exit.
        final trailingInView = _CountingVisitChildrenBox(child: _hitTarget());
        final trailingOffScreen = _CountingVisitChildrenBox(
          child: _translated(820, 520, _hitTarget()),
        );
        final barrierRoot = _OutsideBoundsStack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 200, 200), _translated(700, 500, _platformView(1))),
          _at(const Rect.fromLTWH(0, 0, 150, 150), _translated(-50, -50, _platformView(2))),
          _at(fullViewBarrier, _hitTarget()),
          _at(inViewPositive, trailingInView),
          _at(const Rect.fromLTWH(0, 0, 60, 60), trailingOffScreen),
        ]);
        layout(barrierRoot, phase: EnginePhase.composite);
        _expectPrunedRegions(
          binding.renderView,
          _payload(<int, List<Rect>>{
            1: const <Rect>[],
            2: const <Rect>[fullViewBarrier],
          }, scale: dpr),
          pruned: <_CountingVisitChildrenBox>[trailingInView, trailingOffScreen],
          byteIdentical: true,
          reason: 'barrier early exit at dpr=$dpr',
        );
      }
    });

    test('platform views overflowing Stack(Clip.none) and OverflowBox stay unclipped by hit bounds '
        'inside RenderView while clipping overflow past view bounds', () {
      const overStackInViewOverflow = Rect.fromLTWH(720, 40, 60, 60);
      const overOverflowBoxInViewOverflow = Rect.fromLTWH(720, 220, 60, 60);
      const overHardClippedVisible = Rect.fromLTWH(620, 380, 60, 60);

      for (final dpr in const <double>[1.0, 2.0]) {
        binding.renderView.configuration = _viewConfiguration(devicePixelRatio: dpr);
        final root = _OutsideBoundsStack(<RenderBox>[
          // Non-clipping Stack at (600, 20)-(700, 120): PV1 spans (600, 20)-(900, 120),
          // clipped only to RenderView's right edge x = 800, not the inner stack's x = 700.
          _at(
            const Rect.fromLTWH(600, 20, 100, 100),
            _stack(<RenderBox>[
              _at(const Rect.fromLTWH(0, 0, 300, 100), _platformView(1)),
            ], clipBehavior: Clip.none),
          ),
          _at(overStackInViewOverflow, _hitTarget()),
          _at(const Rect.fromLTWH(820, 40, 60, 60), _hitTarget()),
          // OverflowBox at (600, 200)-(700, 300): PV2 spans (600, 200)-(900, 300),
          // clipped only to RenderView's right edge x = 800, not OverflowBox's x = 700.
          _at(const Rect.fromLTWH(600, 200, 100, 100), _overflowBox(300, 100, _platformView(2))),
          _at(overOverflowBoxInViewOverflow, _hitTarget()),
          _at(const Rect.fromLTWH(820, 220, 60, 60), _hitTarget()),
          // Hard-clipped Stack at (600, 360)-(700, 460): paint clip still applies at x = 700.
          _at(
            const Rect.fromLTWH(600, 360, 100, 100),
            _stack(<RenderBox>[_at(const Rect.fromLTWH(0, 0, 300, 100), _platformView(3))]),
          ),
          _at(overHardClippedVisible, _hitTarget()),
          _at(const Rect.fromLTWH(720, 380, 60, 60), _hitTarget()),
        ]);
        expectRegionsWithParity(
          root,
          _payload(<int, List<Rect>>{
            1: const <Rect>[overStackInViewOverflow],
            2: const <Rect>[overOverflowBoxInViewOverflow],
            3: const <Rect>[overHardClippedVisible],
          }, scale: dpr),
          byteIdentical: true,
          reason: 'dpr=$dpr',
        );
      }
    });

    test('empty or non-finite RenderView returns null immediately without walking, while '
        'unconfigured RenderView does not throw', () {
      final attachedPayloads = <Float64List?>[];
      debugAttachHitTestRegionsToSceneOverride = (ui.Scene scene, Float64List? regions) {
        attachedPayloads.add(regions);
      };
      addTearDown(() => debugAttachHitTestRegionsToSceneOverride = null);

      final countingRoot = _CountingVisitChildrenBox(
        child: _overflowBox(
          200,
          200,
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(1)),
            _at(const Rect.fromLTWH(20, 20, 60, 40), _hitTarget()),
          ]),
        ),
      );
      final PipelineOwner owner = createViewOwner(countingRoot, onRender: (_) {});
      final view = owner.rootNode! as RenderView;
      final tightLogical = BoxConstraints.tight(const Size(800, 600));
      ViewConfiguration fixedPhysical(Size physicalSize) => _FixedPhysicalSizeViewConfiguration(
        physicalSize: physicalSize,
        logicalConstraints: tightLogical,
        physicalConstraints: tightLogical,
      );

      final emptyOrNonFiniteConfigs = <({String description, ViewConfiguration config})>[
        (description: 'Size.zero at 1x DPR', config: _viewConfiguration(size: Size.zero)),
        (
          description: 'Size.zero at 2x DPR',
          config: _viewConfiguration(devicePixelRatio: 2.0, size: Size.zero),
        ),
        (description: 'zero width', config: _viewConfiguration(size: const Size(0, 600))),
        (description: 'zero height', config: _viewConfiguration(size: const Size(800, 0))),
        (
          description: 'non-empty logical size constrained to zero physical size',
          config: ViewConfiguration(
            logicalConstraints: tightLogical,
            physicalConstraints: BoxConstraints.tight(Size.zero),
          ),
        ),
        (description: 'Size.infinite', config: fixedPhysical(Size.infinite)),
        (description: 'infinite width', config: fixedPhysical(const Size(double.infinity, 600))),
        (description: 'infinite height', config: fixedPhysical(const Size(800, double.infinity))),
        (description: 'NaN width', config: fixedPhysical(const Size(double.nan, 600))),
        (description: 'NaN height', config: fixedPhysical(const Size(800, double.nan))),
        (description: 'negative width', config: fixedPhysical(const Size(-100, 600))),
        (description: 'negative height', config: fixedPhysical(const Size(800, -100))),
      ];

      for (final testCase in emptyOrNonFiniteConfigs) {
        view.configuration = _viewConfiguration();
        compositeOwner(owner);
        expect(attachedPlatformViewsFor(owner), hasLength(1), reason: testCase.description);
        expect(debugLastHitTestRegionsFor(owner), isNotNull, reason: testCase.description);

        attachedPayloads.clear();
        view.configuration = testCase.config;
        countingRoot.visitChildrenCount = 0;
        compositeOwner(owner);
        expect(debugLastHitTestRegionsFor(owner), isNull, reason: testCase.description);
        expect(attachedPayloads, <Float64List?>[null], reason: testCase.description);
        expect(countingRoot.visitChildrenCount, 0, reason: testCase.description);
        expect(computeHitTestRegions(view), isNull, reason: testCase.description);
        expect(countingRoot.visitChildrenCount, 0, reason: testCase.description);
        expect(
          computeHitTestRegions(view, enableEarlyStop: false),
          isNull,
          reason: testCase.description,
        );
        expect(countingRoot.visitChildrenCount, 0, reason: testCase.description);
      }

      final unconfiguredView = RenderView(view: binding.platformDispatcher.views.single);
      addTearDown(unconfiguredView.dispose);
      expect(unconfiguredView.hasConfiguration, isFalse);
      expect(computeHitTestRegions(unconfiguredView), isNull);
      expect(computeHitTestRegions(unconfiguredView, enableEarlyStop: false), isNull);
    });

    test('fractional-DPR, physical-constrained, and ViewConfiguration.fromView RenderView bounds '
        'clip platform views without 1-ULP overshoot', () {
      final tightLogical = BoxConstraints.tight(const Size(800, 600));
      // Table of fractional DPR (<1 and >1 with non-integer physical width) and clamped
      // physicalConstraints cases verifying toPhysicalSize(root.size) drives clipping.
      final configCases =
          <
            ({
              String description,
              ViewConfiguration config,
              RenderBox Function() build,
              Float64List? expected,
            })
          >[
            (
              description:
                  '0.5x DPR off-screen PV whose physical rect falls inside unscaled 800x600 but '
                  'outside physical 400x300',
              config: _viewConfiguration(devicePixelRatio: 0.5),
              build: () => _OutsideBoundsStack(<RenderBox>[
                _at(const Rect.fromLTWH(0, 50, 100, 100), _translated(900, 0, _platformView(1))),
                _at(const Rect.fromLTWH(0, 60, 40, 40), _translated(910, 0, _hitTarget())),
              ]),
              expected: null,
            ),
            (
              description: '1.5x DPR odd logical 333x200 -> 499.5x300.0 physical',
              config: _viewConfiguration(devicePixelRatio: 1.5, size: const Size(333, 200)),
              build: () => _OutsideBoundsStack(<RenderBox>[
                _at(const Rect.fromLTWH(300, 100, 100, 100), _platformView(1)),
                _at(const Rect.fromLTWH(310, 110, 20, 40), _hitTarget()),
                _at(const Rect.fromLTWH(334, 110, 40, 40), _hitTarget()),
              ]),
              expected: _payload(<int, List<Rect>>{
                1: const <Rect>[Rect.fromLTWH(310, 110, 20, 40)],
              }, scale: 1.5),
            ),
            (
              description:
                  'clamped physicalConstraints drops PV inside size*dpr but outside physical',
              config: ViewConfiguration(
                logicalConstraints: tightLogical,
                physicalConstraints: BoxConstraints.tight(const Size(400, 300)),
              ),
              build: () => _OutsideBoundsStack(<RenderBox>[
                _at(const Rect.fromLTWH(450, 50, 100, 100), _platformView(1)),
                _at(const Rect.fromLTWH(460, 60, 40, 40), _hitTarget()),
              ]),
              expected: null,
            ),
            (
              description: 'clamped physicalConstraints clips partially visible PV',
              config: ViewConfiguration(
                logicalConstraints: tightLogical,
                physicalConstraints: BoxConstraints.tight(const Size(400, 300)),
              ),
              build: () => _OutsideBoundsStack(<RenderBox>[
                _at(const Rect.fromLTWH(350, 50, 100, 100), _platformView(1)),
                _at(const Rect.fromLTWH(360, 60, 30, 30), _hitTarget()),
                _at(const Rect.fromLTWH(410, 60, 30, 30), _hitTarget()),
              ]),
              expected: _payload(<int, List<Rect>>{
                1: const <Rect>[Rect.fromLTWH(360, 60, 30, 30)],
              }),
            ),
          ];
      for (final testCase in configCases) {
        binding.renderView.configuration = testCase.config;
        expectRegionsWithParity(
          testCase.build(),
          testCase.expected,
          byteIdentical: true,
          reason: testCase.description,
        );
      }

      // View-sized barrier at fractional 499.5x300.0 physical bounds triggers early exit.
      binding.renderView.configuration = _viewConfiguration(
        devicePixelRatio: 1.5,
        size: const Size(333, 200),
      );
      final fracTrailing = _CountingVisitChildrenBox(child: _hitTarget());
      const fracBarrier = Rect.fromLTWH(0, 0, 333, 200);
      layout(
        _OutsideBoundsStack(<RenderBox>[
          _at(const Rect.fromLTWH(300, 100, 100, 100), _platformView(1)),
          _at(fracBarrier, _hitTarget()),
          _at(const Rect.fromLTWH(310, 110, 20, 40), fracTrailing),
        ]),
        phase: EnginePhase.composite,
      );
      _expectPrunedRegions(
        binding.renderView,
        _payload(<int, List<Rect>>{
          1: const <Rect>[fracBarrier],
        }, scale: 1.5),
        pruned: <_CountingVisitChildrenBox>[fracTrailing],
        byteIdentical: true,
      );

      // ViewConfiguration.fromView fractional DPRs where IEEE 754 (P / dpr) * dpr
      // differs from P by 1 ULP (both underflowing and overflowing).
      ViewConfiguration fromViewConfig(Size physicalSize, double dpr) => ViewConfiguration.fromView(
        _FakeFlutterView(
          viewId: nextFakeViewId++,
          physicalSize: physicalSize,
          devicePixelRatio: dpr,
        ),
      );

      for (final ulpCase
          in const <({String description, Size physicalSize, double dpr, bool checkBarrier})>[
            (
              description: 'underflowing 1-ULP 1920x1080 @ 2.75x',
              physicalSize: Size(1920, 1080),
              dpr: 2.75,
              checkBarrier: true,
            ),
            (
              description: 'underflowing 1-ULP verifier case 375x600 @ 0.67x',
              physicalSize: Size(375, 600),
              dpr: 0.67,
              checkBarrier: false,
            ),
            (
              description: 'overflowing 1-ULP 800x600 @ 2.75x',
              physicalSize: Size(800, 600),
              dpr: 2.75,
              checkBarrier: true,
            ),
          ]) {
        binding.renderView.configuration = fromViewConfig(ulpCase.physicalSize, ulpCase.dpr);
        final Size logicalSize = ulpCase.physicalSize / ulpCase.dpr;
        final Rect fullView = Offset.zero & logicalSize;

        // Off-screen PV shifted by 1.0x view width leaves no 1-ULP phantom group
        // and triggers no false-positive debugCheckHitTestRegions errors.
        expectRegionsWithParity(
          _OutsideBoundsStack(<RenderBox>[
            _at(
              fullView,
              RenderFractionalTranslation(
                translation: const Offset(1.0, 0.0),
                child: _platformView(1),
              ),
            ),
            _at(fullView, _hitTarget()),
          ]),
          null,
          reason: '${ulpCase.description} (off-screen PV)',
        );

        if (ulpCase.checkBarrier) {
          // Full-view barrier over a partially off-screen PV covers its clipped
          // rect cleanly and triggers currentGroupFullyCovered early exit.
          final trailing = _CountingVisitChildrenBox(child: _hitTarget());
          layout(
            _OutsideBoundsStack(<RenderBox>[
              _at(
                fullView,
                RenderFractionalTranslation(
                  translation: const Offset(0.5, 0.0),
                  child: _platformView(1),
                ),
              ),
              _at(fullView, _hitTarget()),
              _at(Rect.fromLTWH(logicalSize.width * 0.6, 20, 40, 40), trailing),
            ]),
            phase: EnginePhase.composite,
          );
          _expectPrunedRegions(
            binding.renderView,
            _payload(<int, List<Rect>>{
              1: <Rect>[fullView],
            }, scale: ulpCase.dpr),
            pruned: <_CountingVisitChildrenBox>[trailing],
            byteIdentical: true,
            reason: '${ulpCase.description} (barrier early exit)',
          );
        }
      }
    });

    test('rotated, mirrored, and infinite-edge paint-clipped platform views intersect with '
        'RenderView physical bounds', () {
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);
      final cases = <({String description, RenderBox Function() build, Float64List? expected})>[
        (
          // Unrotated x=805..905 is outside viewBounds; 45 deg rotation brings left vertex to ~784.29.
          description: 'rotated PV entering RenderView physical bounds',
          build: () => _OutsideBoundsStack(<RenderBox>[
            _at(
              const Rect.fromLTWH(805, 100, 100, 100),
              RenderTransform(
                alignment: Alignment.center,
                transform: Matrix4.rotationZ(math.pi / 4),
                child: _platformView(1),
              ),
            ),
            _at(const Rect.fromLTWH(790, 145, 8, 10), _hitTarget()),
            _at(const Rect.fromLTWH(815, 140, 20, 20), _hitTarget()),
          ]),
          expected: _payload(<int, List<Rect>>{
            1: const <Rect>[Rect.fromLTWH(790, 145, 8, 10)],
          }, scale: 2.0),
        ),
        (
          description: 'rotated PV remaining outside RenderView physical bounds',
          build: () => _OutsideBoundsStack(<RenderBox>[
            _at(
              const Rect.fromLTWH(880, 100, 100, 100),
              RenderTransform(
                alignment: Alignment.center,
                transform: Matrix4.rotationZ(math.pi / 4),
                child: _platformView(1),
              ),
            ),
            _at(const Rect.fromLTWH(900, 140, 40, 20), _hitTarget()),
          ]),
          expected: null,
        ),
        (
          description: 'mirrored PV crossing left view edge',
          build: () => _OutsideBoundsStack(<RenderBox>[
            _at(
              const Rect.fromLTWH(100, 200, 100, 100),
              RenderTransform(
                transform: Matrix4.diagonal3Values(-1, 1, 1),
                child: _stack(<RenderBox>[
                  _at(const Rect.fromLTWH(0, 0, 160, 80), _platformView(2)),
                ], clipBehavior: Clip.none),
              ),
            ),
            _at(const Rect.fromLTWH(20, 220, 40, 40), _hitTarget()),
            _at(const Rect.fromLTWH(-50, 220, 40, 40), _hitTarget()),
          ]),
          expected: _payload(<int, List<Rect>>{
            2: const <Rect>[Rect.fromLTWH(20, 220, 40, 40)],
          }, scale: 2.0),
        ),
        (
          description: 'partially off-screen PV under infinite-right paint clip',
          build: () => _OutsideBoundsStack(<RenderBox>[
            _at(
              const Rect.fromLTWH(700, 50, 200, 100),
              _TestClipRectBox(
                clipRect: const Rect.fromLTRB(50, 0, double.infinity, 200),
                child: _platformView(3),
              ),
            ),
            _at(const Rect.fromLTWH(710, 60, 30, 30), _hitTarget()),
            _at(const Rect.fromLTWH(760, 60, 30, 30), _hitTarget()),
            _at(const Rect.fromLTWH(810, 60, 30, 30), _hitTarget()),
          ]),
          expected: _payload(<int, List<Rect>>{
            3: const <Rect>[Rect.fromLTWH(760, 60, 30, 30)],
          }, scale: 2.0),
        ),
        (
          description: 'off-screen PV contained in infinite-right paint clip',
          build: () => _OutsideBoundsStack(<RenderBox>[
            _at(
              const Rect.fromLTWH(850, 50, 100, 100),
              _TestClipRectBox(
                clipRect: const Rect.fromLTRB(0, 0, double.infinity, 200),
                child: _platformView(4),
              ),
            ),
            _at(const Rect.fromLTWH(860, 60, 40, 40), _hitTarget()),
          ]),
          expected: null,
        ),
        (
          // Scale 1e307 at 2x DPR keeps transform finite (2e307, scaleProduct 4e307)
          // while overflowing globalRect.right (2e307 * 100 = infinity), verifying
          // !globalRect.isFinite rejects it before viewBounds clipping.
          description: 'non-finite globalRect from extreme scale is not clamped by viewBounds',
          build: () => _OutsideBoundsStack(<RenderBox>[
            _at(
              const Rect.fromLTWH(0, 0, 100, 100),
              RenderTransform(
                transform: Matrix4.diagonal3Values(1e307, 1, 1),
                child: _platformView(5),
              ),
            ),
            _at(const Rect.fromLTWH(10, 10, 50, 50), _hitTarget()),
          ]),
          expected: null,
        ),
      ];

      for (final testCase in cases) {
        expectRegionsWithParity(
          testCase.build(),
          testCase.expected,
          byteIdentical: true,
          reason: testCase.description,
        );
      }
    });
  });

  group('claim rules', () {
    test('ignored, translucent, offstage, empty, and unlaid-out content claims nothing', () {
      final unlaidOutAbsorber = RenderAbsorbPointer();
      final unlaidOutIgnorer = RenderIgnorePointer();
      addTearDown(() {
        unlaidOutAbsorber.dispose();
        unlaidOutIgnorer.dispose();
      });
      expect(computeHitTestRegions(unlaidOutAbsorber), isNull);
      expect(computeHitTestRegions(unlaidOutIgnorer), isNull);

      final Rect overlay = _ltwh(10, 20, 100, 50);
      final Rect childlessAbsorber = _ltwh(20, 90, 80, 40);
      expect(
        regionsFor(
          _pvStack(1, [
            _at(overlay, RenderIgnorePointer(child: _hitTarget())),
            _targetAt(overlay, behavior: HitTestBehavior.translucent),
            _at(overlay, RenderOffstage(child: _hitTarget())),
            _at(overlay, RenderOffstage(child: _platformView(2))),
            _at(_ltwh(50, 50, 0, 0), RenderAbsorbPointer()),
            _at(childlessAbsorber, RenderAbsorbPointer()),
            _at(_ltwh(120, 20, 80, 40), RenderAbsorbPointer(absorbing: false)),
            _at(_ltwh(120, 80, 80, 40), RenderIgnorePointer()),
            _at(_ltwh(120, 140, 80, 40), RenderIgnorePointer(ignoring: false)),
          ]),
        ),
        _oneGroup(1, [childlessAbsorber]),
      );
    });

    test('render objects visit in paint order only the children they paint', () {
      RenderBox box() => RenderConstrainedBox(additionalConstraints: const BoxConstraints());
      // Each parent has one child; the flag is whether the parent paints it.
      final cases = <(String, RenderObject, bool)>[
        ('offstage RenderOffstage', RenderOffstage(child: box()), false),
        ('onstage RenderOffstage', RenderOffstage(offstage: false, child: box()), true),
        (
          'offstage RenderSliverOffstage',
          RenderSliverOffstage(sliver: RenderSliverToBoxAdapter()),
          false,
        ),
        (
          'onstage RenderSliverOffstage',
          RenderSliverOffstage(offstage: false, sliver: RenderSliverToBoxAdapter()),
          true,
        ),
        (
          'unlinked RenderFollowerLayer hidden when unlinked',
          RenderFollowerLayer(link: LayerLink(), showWhenUnlinked: false, child: box()),
          false,
        ),
        (
          'unlinked RenderFollowerLayer shown when unlinked',
          RenderFollowerLayer(link: LayerLink(), child: box()),
          true,
        ),
        // A sliver inserted since the last layout has no geometry yet and is
        // not painted until it is laid out.
        (
          'RenderSliverCrossAxisGroup with a never laid out sliver',
          RenderSliverCrossAxisGroup()..add(RenderSliverToBoxAdapter()),
          false,
        ),
        (
          'RenderSliverMainAxisGroup with a never laid out sliver',
          RenderSliverMainAxisGroup()..add(RenderSliverToBoxAdapter()),
          false,
        ),
      ];
      final visited = <String, List<RenderObject>>{};
      final painted = <String, List<RenderObject>>{};
      for (final (String description, RenderObject parent, bool paintsChild) in cases) {
        final children = <RenderObject>[];
        parent.visitChildren(children.add);
        expect(children, hasLength(1), reason: description);
        final inPaintOrder = <RenderObject>[];
        visitChildrenInPaintOrder(parent, inPaintOrder.add);
        visited[description] = inPaintOrder;
        painted[description] = paintsChild ? children : <RenderObject>[];
      }
      expect(visited, painted);
    });

    test('a RenderSliverCrossAxisGroup walks only its visible slivers, first to last', () {
      // Side by side: platform view 1 in the left half (scroll offsets 0 to
      // 200) and an opaque hit target in the right half (0 to 500), both over
      // platform view 0.
      final viewport = RenderViewport(
        crossAxisDirection: AxisDirection.right,
        offset: ViewportOffset.fixed(300),
        children: <RenderSliver>[
          RenderSliverCrossAxisGroup()
            ..addAll(<RenderSliver>[_sliver(200, _platformView(1)), _sliver(500, _hitTarget())]),
        ],
      );
      final RenderStack root = _overPlatformView0(viewport);

      // Scrolled past the first sliver, which is laid out but not visible, so
      // the group does not paint it: platform view 1 starts no group and the
      // hit target's claim stays with platform view 0.
      expect(regionsFor(root), _oneGroup(0, [_ltrb(400, 0, 800, 200)]));

      // Scrolled back, the group paints platform view 1 before the hit target,
      // so the hit target's claim is attributed to platform view 1.
      viewport.offset = ViewportOffset.zero();
      expect(
        regionsAfterFrame(),
        _payload({
          0: [],
          1: [_ltrb(400, 0, 800, 500)],
        }),
      );
    });

    test('a RenderSliverCrossAxisGroup in a RenderSliverMainAxisGroup is painted under the '
        'slivers before it, and walks only its visible slivers', () {
      // A 100 tall header, then the platform view 1 sliver (scroll offsets 100
      // to 300) beside an opaque hit target (100 to 600).
      final viewport = RenderViewport(
        crossAxisDirection: AxisDirection.right,
        offset: ViewportOffset.zero(),
        children: <RenderSliver>[
          RenderSliverMainAxisGroup()..addAll(<RenderSliver>[
            _sliver(100, _hitTarget()),
            RenderSliverCrossAxisGroup()
              ..addAll(<RenderSliver>[_sliver(200, _platformView(1)), _sliver(500, _hitTarget())]),
          ]),
        ],
      );
      final RenderStack root = _overPlatformView0(viewport);

      // The main-axis group paints its last sliver first, so the header is
      // painted over platform view 1 and the hit target beside it.
      expect(
        regionsFor(root),
        _payload({
          0: [],
          1: [_ltrb(400, 100, 800, 600), _ltrb(0, 0, 800, 100)],
        }),
      );

      // Scrolled past the header and the platform view 1 sliver, only the hit
      // target is painted, over platform view 0.
      viewport.offset = ViewportOffset.fixed(350);
      expect(regionsAfterFrame(), _oneGroup(0, [_ltrb(400, 0, 800, 250)]));
    });

    test('a platform view in a RenderSliverCrossAxisGroup under an ignoring '
        'RenderSliverIgnorePointer still starts a group', () {
      final ignorePointer = RenderSliverIgnorePointer(
        sliver: RenderSliverCrossAxisGroup()
          ..addAll(<RenderSliver>[_sliver(200, _platformView(1)), _sliver(500, _hitTarget())]),
      );
      final viewport = RenderViewport(
        crossAxisDirection: AxisDirection.right,
        offset: ViewportOffset.zero(),
        children: <RenderSliver>[_sliver(100, _hitTarget()), ignorePointer],
      );
      final RenderStack root = _overPlatformView0(viewport);

      // The ignored hit target beside platform view 1 claims nothing, but the
      // header before the group, which the viewport paints after it, is
      // painted over platform view 1.
      final Rect header = _ltrb(0, 0, 800, 100);
      expect(
        regionsFor(root),
        _payload({
          0: [],
          1: [header],
        }),
      );

      // Toggling ignoring marks nothing as needing layout or paint; the next
      // frame's pass still sees the new value.
      ignorePointer.ignoring = false;
      expect(
        regionsAfterFrame(),
        _payload({
          0: [],
          1: [_ltrb(400, 100, 800, 600), header],
        }),
      );
    });

    test('IgnorePointer and AbsorbPointer nesting, post-order claims, and transforms', () {
      final Rect absorber = _ltwh(100, 100, 200, 200);
      final Rect barrier = _ltwh(0, 0, 800, 600);
      RenderAbsorbPointer absorbingOver(int viewId) => RenderAbsorbPointer(
        child: _stack([_pvAt(_ltwh(0, 0, 200, 200), viewId), _targetAt(_ltwh(10, 10, 40, 40))]),
      );

      // Absorbing AbsorbPointer over PV2/sole PV claims post-order; clipped/translated claims own bounds.
      // The barrier subsumes [absorber] via containment deduplication.
      expect(
        regionsFor(_pvStack(1, [_at(absorber, absorbingOver(2)), _targetAt(barrier)])),
        _payload({
          1: [],
          2: [barrier],
        }),
      );
      expect(regionsFor(_stack([_at(absorber, absorbingOver(3))])), _oneGroup(3, [absorber]));

      final RenderBox scaledPv = RenderTransform(
        transform: Matrix4.diagonal3Values(0.5, 0.5, 1),
        child: _stack([_pvAt(_ltwh(0, 0, 200, 200), 2)]),
      );
      expect(
        regionsFor(
          _pvStack(1, [
            _at(
              _ltwh(50, 50, 200, 200),
              RenderClipRect(child: _translated(20, 30, RenderAbsorbPointer(child: scaledPv))),
            ),
          ]),
        ),
        _payload({
          1: [],
          2: [_ltrb(70, 80, 250, 250)],
        }),
      );

      // PV inside ignoring IgnorePointer still starts a group; inner blocking/non-blocking children stay suppressed.
      expect(
        regionsFor(
          _stack([
            _at(
              _ltwh(0, 0, 300, 300),
              RenderIgnorePointer(
                child: _stack([
                  _pvAt(_ltwh(0, 0, 300, 300), 1),
                  _at(_ltwh(10, 10, 50, 50), RenderAbsorbPointer(child: _hitTarget())),
                  _at(
                    _ltwh(70, 10, 50, 50),
                    RenderAbsorbPointer(absorbing: false, child: _hitTarget()),
                  ),
                  _at(
                    _ltwh(130, 10, 50, 50),
                    RenderIgnorePointer(ignoring: false, child: _hitTarget()),
                  ),
                  _at(_ltwh(120, 80, 60, 60), RenderAbsorbPointer(child: _platformView(2))),
                ]),
              ),
            ),
            _at(
              _ltwh(200, 200, 150, 150),
              RenderAbsorbPointer(
                child: _stack([
                  _at(_ltwh(10, 10, 50, 50), RenderAbsorbPointer(child: _hitTarget())),
                ]),
              ),
            ),
          ]),
        ),
        _payload({
          1: [],
          2: [_ltwh(200, 200, 150, 150)],
        }),
      );
    });

    test('toggling IgnorePointer.ignoring and AbsorbPointer.absorbing updates claims on the next '
        'frame', () {
      final Rect outerRect = _ltwh(10, 10, 300, 300);
      final outerAbsorber = RenderAbsorbPointer(
        absorbing: false,
        child: _stack([
          _at(_ltwh(10, 10, 80, 40), RenderAbsorbPointer(child: _hitTarget())),
          _at(_ltwh(100, 100, 120, 120), RenderAbsorbPointer(child: _platformView(2))),
        ]),
      );
      final Float64List innerExpected = _payload({
        1: [_ltwh(20, 20, 80, 40)],
        2: [_ltwh(110, 110, 120, 120)],
      });
      expect(regionsFor(_pvStack(1, [_at(outerRect, outerAbsorber)])), innerExpected);
      outerAbsorber.absorbing = true;
      expect(
        regionsAfterFrame(),
        _payload({
          1: [],
          2: [outerRect],
        }),
      );
      outerAbsorber.absorbing = false;
      expect(regionsAfterFrame(), innerExpected);

      final Rect outerOverlay = _ltwh(250, 250, 100, 100);
      final ignorer = RenderIgnorePointer(
        child: _stack([
          _targetAt(_ltwh(10, 10, 60, 40)),
          _pvAt(_ltwh(100, 100, 150, 150), 2),
          _at(_ltwh(110, 110, 40, 40), RenderIgnorePointer(ignoring: false, child: _hitTarget())),
        ]),
      );
      final Float64List ignoredExpected = _payload({
        1: [],
        2: [outerOverlay],
      });
      expect(
        regionsFor(
          _pvStack(1, [
            _at(_ltwh(50, 50, 300, 300), RenderAbsorbPointer(absorbing: false, child: ignorer)),
            _targetAt(outerOverlay),
          ]),
        ),
        ignoredExpected,
      );
      ignorer.ignoring = false;
      expect(
        regionsAfterFrame(),
        _payload({
          1: [_ltwh(60, 60, 60, 40)],
          2: [_ltwh(160, 160, 40, 40), outerOverlay],
        }),
      );
      ignorer.ignoring = true;
      expect(regionsAfterFrame(), ignoredExpected);
    });

    test('computeHitTestRegions skips transparent and non-hit-testable platform views as roots, '
        'siblings, and inside IgnorePointer or AbsorbPointer', () {
      PlatformViewRenderBox transparentPv(int id) =>
          _platformView(id, hitTestBehavior: PlatformViewHitTestBehavior.transparent);

      for (final (int id, bool nonHit) in [(1, false), (2, true)]) {
        PlatformViewRenderBox makePv() =>
            nonHit ? _NonHitTestablePlatformViewRenderBox(id) : transparentPv(id);
        final PlatformViewRenderBox directRoot = makePv();
        layout(directRoot);
        expect(computeHitTestRegions(directRoot), isNull);
        for (final sole in <RenderBox>[
          _stack([_at(_ltwh(0, 0, 200, 200), RenderAbsorbPointer(child: makePv()))]),
          _stack([
            _at(_ltwh(0, 0, 300, 300), RenderIgnorePointer(child: makePv())),
            _targetAt(_ltwh(20, 20, 80, 40)),
          ]),
        ]) {
          expect(regionsFor(sole), isNull);
          expect(computeHitTestRegions(sole), isNull);
        }
      }
      final PlatformViewRenderBox opaqueRoot = _platformView(3);
      layout(opaqueRoot);
      expect(computeHitTestRegions(opaqueRoot), _oneGroup(3, []));

      final Rect claimOverPv1 = _ltwh(120, 10, 50, 50);
      final Rect overlappingAbsorber = _ltwh(100, 100, 120, 80);
      final Rect claimOverPv3 = _ltwh(10, 310, 50, 50);
      final PlatformViewRenderBox pv1 = _platformView(1);
      final PlatformViewRenderBox pv3 = _platformView(
        3,
        hitTestBehavior: PlatformViewHitTestBehavior.translucent,
      );
      final nonHit7 = _NonHitTestablePlatformViewRenderBox(7);
      final nonHit8 = _NonHitTestablePlatformViewRenderBox(8);
      final Float64List? regions = regionsFor(
        _stack([
          _at(_ltwh(0, 0, 200, 200), pv1),
          _at(_ltwh(100, 0, 300, 200), transparentPv(2)),
          _at(_ltwh(100, 0, 300, 200), nonHit7),
          _targetAt(claimOverPv1),
          // Only over transparent/non-hit-testable PVs (outside pv1): no claim.
          _targetAt(_ltwh(250, 10, 50, 50)),
          _at(_ltwh(250, 100, 100, 80), RenderAbsorbPointer(child: nonHit8)),
          _at(
            overlappingAbsorber,
            RenderAbsorbPointer(
              child: _stack([
                _at(_ltwh(0, 0, 120, 80), transparentPv(9)),
                _targetAt(_ltwh(10, 10, 40, 40)),
              ]),
            ),
          ),
          _at(_ltwh(0, 0, 200, 200), RenderIgnorePointer(child: transparentPv(10))),
          _at(_ltwh(0, 300, 200, 200), pv3),
          _targetAt(claimOverPv3),
        ]),
      );
      // Transparent PVs are untracked; opaque non-hit-testable PVs are tracked
      // by behavior but skipped during computeHitTestRegions via hitTestSelf.
      expect(attachedPlatformViewsFor(binding.rootPipelineOwner).toSet(), {
        pv1,
        pv3,
        nonHit7,
        nonHit8,
      });
      expect(
        regions,
        _payload({
          1: [claimOverPv1, overlappingAbsorber],
          3: [claimOverPv3],
        }),
      );
    });

    test('post-order claimers wrapping a paint-clipped or off-screen platform view start no group '
        'and preserve earlier attribution and coverage', () {
      final wrappers = <({String description, RenderBox Function(RenderBox child) wrap})>[
        (
          description: 'RenderAbsorbPointer',
          wrap: (RenderBox child) => RenderAbsorbPointer(child: child),
        ),
        (
          description: 'RenderCustomPaint.foregroundPainter',
          wrap: (RenderBox child) => RenderCustomPaint(
            foregroundPainter: const _NullableHitTestPainter(true),
            child: child,
          ),
        ),
      ];
      final excludedPvs = <({String description, RenderBox Function(RenderBox child) wrap})>[
        (description: 'paint-clipped', wrap: _clippedAway),
        (description: 'off-screen', wrap: (RenderBox child) => _translated(900, 0, child)),
      ];

      const claimerRect = Rect.fromLTWH(20, 20, 100, 100);
      const barrier = Rect.fromLTWH(0, 0, 250, 250);
      const inViewCover = Rect.fromLTWH(700, 500, 100, 100);

      for (final wrapper in wrappers) {
        for (final excluded in excludedPvs) {
          final label = '${wrapper.description} (${excluded.description})';
          // Alone: excluded platform view starts no group, so post-order claimer emits nothing.
          expectRegionsWithParity(
            _OutsideBoundsStack(<RenderBox>[
              _at(claimerRect, wrapper.wrap(excluded.wrap(_platformView(1)))),
            ]),
            null,
            reason: '$label alone',
          );

          // Over a partially covered earlier visible platform view: post-order
          // claim remains attributed to PV1.
          expectRegionsWithParity(
            _OutsideBoundsStack(<RenderBox>[
              _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(1)),
              _at(claimerRect, wrapper.wrap(excluded.wrap(_platformView(2)))),
            ]),
            _payload(<int, List<Rect>>{
              1: <Rect>[claimerRect],
            }),
            byteIdentical: true,
            reason: '$label partial',
          );

          // After a covering barrier over PV1: excluded PV2 does not reset full
          // coverage, so trailing subtrees remain pruned.
          final trailing = _CountingVisitChildrenBox(child: _hitTarget());
          layout(
            _OutsideBoundsStack(<RenderBox>[
              _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(1)),
              _at(barrier, _hitTarget()),
              _at(claimerRect, wrapper.wrap(excluded.wrap(_platformView(2)))),
              _at(const Rect.fromLTWH(30, 30, 50, 50), trailing),
            ]),
            phase: EnginePhase.composite,
          );
          _expectPrunedRegions(
            binding.renderView,
            _payload(<int, List<Rect>>{
              1: <Rect>[barrier],
            }),
            pruned: <_CountingVisitChildrenBox>[trailing],
            byteIdentical: true,
            reason: '$label covered',
          );
        }
      }

      // Partially off-screen platform views wrapped by post-order claimers at 2x DPR.
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);
      for (final wrapper in wrappers) {
        // In-view post-order claimer covering the visible slice triggers early-exit pruning.
        final trailing = _CountingVisitChildrenBox(child: _hitTarget());
        layout(
          _OutsideBoundsStack(<RenderBox>[
            _at(inViewCover, wrapper.wrap(_overflowBox(200, 200, _platformView(1)))),
            _at(const Rect.fromLTWH(720, 520, 40, 40), trailing),
          ]),
          phase: EnginePhase.composite,
        );
        _expectPrunedRegions(
          binding.renderView,
          _payload(<int, List<Rect>>{
            1: const <Rect>[inViewCover],
          }, scale: 2.0),
          pruned: <_CountingVisitChildrenBox>[trailing],
          byteIdentical: true,
          reason: '${wrapper.description} covering partially off-screen PV',
        );
      }

      const partiallyOffScreenAbsorber = Rect.fromLTWH(750, 550, 100, 100);
      for (final absorberCase
          in const <({String description, Rect rect, Offset pvShift, List<Rect> expected})>[
            (
              description: 'off-screen AbsorbPointer over partially off-screen PV',
              rect: Rect.fromLTWH(820, 520, 100, 100),
              pvShift: Offset(-120, -20),
              expected: <Rect>[],
            ),
            (
              description: 'partially off-screen AbsorbPointer over partially off-screen PV',
              rect: partiallyOffScreenAbsorber,
              pvShift: Offset(-50, -50),
              expected: <Rect>[partiallyOffScreenAbsorber],
            ),
          ]) {
        expectRegionsWithParity(
          _OutsideBoundsStack(<RenderBox>[
            _at(
              absorberCase.rect,
              RenderAbsorbPointer(
                child: _translated(
                  absorberCase.pvShift.dx,
                  absorberCase.pvShift.dy,
                  _overflowBox(200, 200, _platformView(1)),
                ),
              ),
            ),
          ]),
          _payload(<int, List<Rect>>{1: absorberCase.expected}, scale: 2.0),
          byteIdentical: true,
          reason: absorberCase.description,
        );
      }
    });
    test('computeHitTestRegions skips invisible platform views while keeping visible siblings', () {
      _setInvisiblePlatformViews(const <int>{2, 4});

      // A tree containing only invisible platform views produces null.
      final RenderStack onlyInvisible = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(2)),
        _at(const Rect.fromLTWH(20, 20, 80, 40), _hitTarget()),
      ]);
      layout(onlyInvisible);
      expect(computeHitTestRegions(onlyInvisible), isNull);
      expect(computeHitTestRegions(onlyInvisible, enableEarlyStop: false), isNull);

      // Invisible platform views do not start a group or absorb claims meant
      // for earlier visible platform views, and claims that only cover an
      // invisible view are dropped.
      const claimOverPv1AndPv2 = Rect.fromLTWH(120, 10, 50, 50);
      const claimOnlyOverPv2 = Rect.fromLTWH(250, 10, 50, 50);
      const claimOverPv3 = Rect.fromLTWH(10, 310, 50, 50);
      final RenderStack mixed = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(1)),
        _at(const Rect.fromLTWH(100, 0, 300, 200), _platformView(2)),
        _at(claimOverPv1AndPv2, _hitTarget()),
        _at(claimOnlyOverPv2, _hitTarget()),
        _at(
          const Rect.fromLTWH(0, 0, 200, 200),
          RenderIgnorePointer(
            child: _stack(<RenderBox>[_at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(4))]),
          ),
        ),
        _at(const Rect.fromLTWH(0, 300, 200, 200), _platformView(3)),
        _at(claimOverPv3, _hitTarget()),
      ]);
      layout(mixed);
      expect(
        computeHitTestRegions(mixed),
        _payload(<int, List<Rect>>{
          1: <Rect>[claimOverPv1AndPv2],
          3: <Rect>[claimOverPv3],
        }),
      );
    });

    test('computeHitTestRegions handles invisible platform views as root, in detached subtrees, and alongside zero-size views', () {
      _setInvisiblePlatformViews(const <int>{2, 5});

      // Direct call with an invisible platform view as root returns null.
      final PlatformViewRenderBox invisibleRoot = _platformView(2);
      layout(invisibleRoot);
      expect(computeHitTestRegions(invisibleRoot), isNull);

      // Detached subtree (root.owner == null, so totalVisiblePlatformViews is null)
      // still skips invisible platform views and reports visible siblings.
      const detachedClaim = Rect.fromLTWH(20, 20, 60, 40);
      final RenderStack detached = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(2)),
        _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(1)),
        _at(detachedClaim, _hitTarget()),
      ]);
      detached.layout(BoxConstraints.tight(const Size(400, 400)));
      expect(detached.owner, isNull);
      final Float64List? detachedRegions = computeHitTestRegions(detached);
      expect(
        detachedRegions,
        _payload(<int, List<Rect>>{
          1: <Rect>[detachedClaim],
        }),
      );
      expect(detachedRegions, equals(computeHitTestRegions(detached, enableEarlyStop: false)));

      // A zero-size visible platform view alongside an invisible platform view
      // produces null without asserting.
      final RenderStack zeroVisibleWithInvisible = _stack(<RenderBox>[
        _at(Rect.zero, _platformView(1)),
        _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(2)),
        _at(const Rect.fromLTWH(10, 10, 50, 50), _hitTarget()),
      ]);
      layout(zeroVisibleWithInvisible, phase: EnginePhase.composite);
      expect(computeHitTestRegions(zeroVisibleWithInvisible), isNull);

      // Zero-size invisible and zero-size visible platform views before a
      // non-empty visible platform view do not drop or prematurely prune the
      // later visible platform view.
      const claimOverPv3 = Rect.fromLTWH(120, 120, 50, 50);
      final RenderStack zeroViewsBeforeVisible = _stack(<RenderBox>[
        _at(Rect.zero, _platformView(5)),
        _at(Rect.zero, _platformView(1)),
        _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(2)),
        _at(const Rect.fromLTWH(100, 100, 200, 200), _platformView(3)),
        _at(claimOverPv3, _hitTarget()),
      ]);
      layout(zeroViewsBeforeVisible, phase: EnginePhase.composite);
      final Float64List? regions = computeHitTestRegions(zeroViewsBeforeVisible);
      expect(
        regions,
        _payload(<int, List<Rect>>{
          3: <Rect>[claimOverPv3],
        }),
      );
      expect(
        regions,
        equals(computeHitTestRegions(zeroViewsBeforeVisible, enableEarlyStop: false)),
      );
    });

    _AnimatedOpacityPair createAnimatedOpacityPair(Animation<double> opacity) {
      final RenderBox boxChild = _hitTarget();
      final RenderSliver sliverChild = _sliver(100, _hitTarget());
      final box = RenderAnimatedOpacity(opacity: opacity, child: boxChild);
      final sliver = RenderSliverAnimatedOpacity(opacity: opacity, sliver: sliverChild);
      final owner = PipelineOwner();
      addTearDown(() {
        if (box.attached) {
          box.detach();
        }
        if (sliver.attached) {
          sliver.detach();
        }
        box.dispose();
        sliver.dispose();
        owner.dispose();
      });
      return (box: box, boxChild: boxChild, sliver: sliver, sliverChild: sliverChild, owner: owner);
    }

    test('RenderAnimatedOpacity and RenderSliverAnimatedOpacity paintsChild matches the alpha '
        'rounding threshold', () {
      final opacityNotifier = ValueNotifier<double>(0.4 / 255);
      addTearDown(opacityNotifier.dispose);
      final _AnimatedOpacityPair pair = createAnimatedOpacityPair(
        Animation<double>.fromValueListenable(opacityNotifier),
      );

      // Before attach, construction initialized _alpha from the sub-alpha
      // opacity, which rounds to alpha 0 and is not painted.
      expect(pair.box.paintsChild(pair.boxChild), isFalse);
      expect(pair.sliver.paintsChild(pair.sliverChild), isFalse);

      pair.box.attach(pair.owner);
      pair.sliver.attach(pair.owner);

      const cases = <(double, bool)>[
        (0.0, false),
        (0.4 / 255, false),
        (0.49 / 255, false),
        (0.5 / 255, true),
        (1 / 255, true),
        (1.0, true),
        // ui.Color.getAlphaFromOpacity clamps out-of-range values to [0.0, 1.0]
        // (with NaN clamping to 1.0). Alternate false/true so every case crosses
        // the alpha 0 <-> 255 boundary.
        (-double.infinity, false),
        (1.5, true),
        (-1.0, false),
        (double.infinity, true),
        (-0.0, false),
        (double.nan, true),
      ];
      for (final (double value, bool expectedPaints) in cases) {
        opacityNotifier.value = value;
        expect(pair.box.paintsChild(pair.boxChild), expectedPaints, reason: 'box $value');
        expect(pair.sliver.paintsChild(pair.sliverChild), expectedPaints, reason: 'sliver $value');
      }
    });

    test('sub-alpha RenderAnimatedOpacity and RenderSliverAnimatedOpacity subtrees claim over '
        'earlier platform views without starting groups', () {
      final Rect boxClaim = _ltwh(10, 10, 50, 40);
      final Rect sliverClaim = _ltwh(10, 300, 150, 40);
      final opacityNotifier = ValueNotifier<double>(0.4 / 255);
      final swappedOpacityNotifier = ValueNotifier<double>(0.4 / 255);
      addTearDown(opacityNotifier.dispose);
      addTearDown(swappedOpacityNotifier.dispose);
      final opacity = Animation<double>.fromValueListenable(opacityNotifier);
      final swappedOpacity = Animation<double>.fromValueListenable(swappedOpacityNotifier);

      final animatedOpacity = RenderAnimatedOpacity(
        opacity: opacity,
        child: _stack([_pvAt(_ltwh(0, 0, 100, 100), 2), _targetAt(boxClaim)]),
      );
      final sliverAnimatedOpacity = RenderSliverAnimatedOpacity(
        opacity: opacity,
        sliver: _sliver(
          200,
          _stack([_pvAt(_ltwh(0, 0, 200, 200), 3), _targetAt(_ltwh(10, 100, 150, 40))]),
        ),
      );
      final RenderStack root = _stack([
        _pvAt(_ltwh(0, 0, 800, 600), 1),
        _at(_ltwh(0, 0, 200, 200), animatedOpacity),
        _at(
          _ltwh(0, 200, 800, 400),
          RenderViewport(
            crossAxisDirection: AxisDirection.right,
            offset: ViewportOffset.zero(),
            children: <RenderSliver>[sliverAnimatedOpacity],
          ),
        ),
      ]);

      final Float64List unpaintedExpected = _oneGroup(1, [boxClaim, sliverClaim]);
      final Float64List paintedExpected = _payload({
        1: [],
        2: [boxClaim],
        3: [sliverClaim],
      });

      // Opacities below 0.5 / 255 round to alpha 0, so neither platform view
      // paints or starts a group, while their hit targets still claim on PV 1.
      expect(regionsFor(root), unpaintedExpected);

      // Once opacity reaches alpha >= 1, both platform views paint and start
      // groups that capture their respective hit targets. Also verify clamped
      // out-of-range values (-infinity -> 0, NaN -> 255).
      const transitions = <(double, bool)>[
        (1 / 255, true),
        (0.5 / 255, true),
        (0.49 / 255, false),
        (double.nan, true),
        (-double.infinity, false),
        (1.0, true),
      ];
      for (final (double value, bool painted) in transitions) {
        opacityNotifier.value = value;
        expect(
          regionsAfterFrame(),
          painted ? paintedExpected : unpaintedExpected,
          reason: '$value',
        );
      }

      // Swapping the animation on an attached tree updates hit-test regions.
      animatedOpacity.opacity = swappedOpacity;
      sliverAnimatedOpacity.opacity = swappedOpacity;
      expect(regionsAfterFrame(), unpaintedExpected);
    });

    test('RenderAnimatedOpacity and RenderSliverAnimatedOpacity refresh paintsChild on '
        're-attach and animation swap', () {
      final opacityA = ValueNotifier<double>(0.0);
      final opacityB = ValueNotifier<double>(0.4 / 255);
      final opacityC = ValueNotifier<double>(0.0);
      addTearDown(opacityA.dispose);
      addTearDown(opacityB.dispose);
      addTearDown(opacityC.dispose);

      final animationA = Animation<double>.fromValueListenable(opacityA);
      final animationB = Animation<double>.fromValueListenable(opacityB);
      final animationC = Animation<double>.fromValueListenable(opacityC);

      final _AnimatedOpacityPair pair = createAnimatedOpacityPair(animationA);
      final RenderAnimatedOpacity animatedOpacity = pair.box;
      final RenderSliverAnimatedOpacity sliverAnimatedOpacity = pair.sliver;
      final RenderBox boxChild = pair.boxChild;
      final RenderSliver sliverChild = pair.sliverChild;
      final PipelineOwner owner = pair.owner;

      void expectBoth(bool expected, String reason) {
        expect(animatedOpacity.paintsChild(boxChild), expected, reason: 'box: $reason');
        expect(sliverAnimatedOpacity.paintsChild(sliverChild), expected, reason: 'sliver: $reason');
      }

      expectBoth(false, 'initial detached 0.0');

      animatedOpacity.attach(owner);
      sliverAnimatedOpacity.attach(owner);
      opacityA.value = 1.0;
      expectBoth(true, 'attached 1.0');

      // Mutating while detached does not notify, but re-attaching refreshes
      // cached alpha from the animation's current value.
      animatedOpacity.detach();
      sliverAnimatedOpacity.detach();
      opacityA.value = 0.4 / 255;
      animatedOpacity.attach(owner);
      sliverAnimatedOpacity.attach(owner);
      expectBoth(false, 're-attached at sub-alpha');

      animatedOpacity.detach();
      sliverAnimatedOpacity.detach();
      opacityA.value = 0.5 / 255;
      animatedOpacity.attach(owner);
      sliverAnimatedOpacity.attach(owner);
      expectBoth(true, 're-attached at alpha 1');

      // Swapping the animation while attached updates cached alpha immediately,
      // stops listening to the old animation, and listens to the new one.
      animatedOpacity.opacity = animationB;
      sliverAnimatedOpacity.opacity = animationB;
      expectBoth(false, 'swapped to sub-alpha animationB');

      opacityA.value = 1.0;
      expectBoth(false, 'old animationA mutation ignored after swap');

      opacityB.value = 0.5 / 255;
      expectBoth(true, 'new animationB mutation updates paintsChild');

      // Swapping the animation while detached also refreshes cached alpha.
      animatedOpacity.detach();
      sliverAnimatedOpacity.detach();
      animatedOpacity.opacity = animationC;
      sliverAnimatedOpacity.opacity = animationC;
      expectBoth(false, 'swapped while detached to 0.0 animationC');
    });

    test('sub-alpha animated opacity over a sole platform view or absorbing AbsorbPointer '
        'clears and toggles cleanly', () {
      final Rect absorberRect = _ltwh(20, 20, 120, 120);
      final opacityNotifier = ValueNotifier<double>(0.4 / 255);
      addTearDown(opacityNotifier.dispose);
      final opacity = Animation<double>.fromValueListenable(opacityNotifier);

      // Sole platform view inside a sub-alpha animated opacity and absorbing
      // AbsorbPointer: attached PV is unpainted, so regions clear to null.
      final RenderStack soleRoot = _stack([
        _at(
          absorberRect,
          RenderAnimatedOpacity(
            opacity: opacity,
            child: RenderAbsorbPointer(child: _platformView(1)),
          ),
        ),
      ]);
      expect(regionsFor(soleRoot), isNull);

      opacityNotifier.value = 0.5 / 255;
      expect(regionsAfterFrame(), _oneGroup(1, [absorberRect]));

      // Rapid toggles across the alpha rounding / repaint-boundary threshold
      // within a single frame resolve to the final state without stale regions.
      opacityNotifier.value = 0.49 / 255;
      opacityNotifier.value = 1.0;
      opacityNotifier.value = 0.49 / 255;
      expect(regionsAfterFrame(), isNull);

      opacityNotifier.value = 0.5 / 255;
      opacityNotifier.value = 0.49 / 255;
      opacityNotifier.value = 0.5 / 255;
      expect(regionsAfterFrame(), _oneGroup(1, [absorberRect]));

      // With an earlier painted PV 0, an absorbing AbsorbPointer inside a
      // sub-alpha animated opacity claims on PV 0 without starting PV 1's group
      // until alpha >= 1.
      opacityNotifier.value = 0.4 / 255;
      final RenderStack layeredRoot = _pvStack(0, [
        _at(
          absorberRect,
          RenderAnimatedOpacity(
            opacity: opacity,
            child: RenderAbsorbPointer(child: _platformView(1)),
          ),
        ),
      ]);
      expect(regionsFor(layeredRoot), _oneGroup(0, [absorberRect]));

      opacityNotifier.value = 0.5 / 255;
      expect(
        regionsAfterFrame(),
        _payload({
          0: [],
          1: [absorberRect],
        }),
      );
    });

    test(
      'RenderSliverPadding skips its scrolled-off child sliver when only padding is visible',
      () {
        // Child sliver is 200px tall with 100px of bottom padding. Scrolled to
        // offset 250, the padding sliver itself is still visible (paintExtent 50),
        // while its child sliver (containing PV 1 and a hit target) has
        // geometry.visible == false and is neither painted nor hit-tested.
        final sliverPadding = RenderSliverPadding(
          padding: const EdgeInsets.only(bottom: 100),
          textDirection: TextDirection.ltr,
          child: _sliver(
            200,
            _stack([_pvAt(_ltwh(0, 0, 400, 200), 1), _targetAt(_ltwh(0, 0, 400, 200))]),
          ),
        );
        final viewport = RenderViewport(
          crossAxisDirection: AxisDirection.right,
          offset: ViewportOffset.fixed(250),
          clipBehavior: Clip.none,
          children: <RenderSliver>[sliverPadding],
        );
        final Rect overlay = _ltwh(10, 10, 80, 40);
        final RenderStack root = _stack([
          _pvAt(_ltwh(0, 0, 800, 600), 0),
          _at(_ltwh(0, 0, 800, 600), viewport),
          _targetAt(overlay),
        ]);

        // Neither PV 1 nor its scrolled-off hit target contributes; overlay stays
        // on PV 0.
        expect(regionsFor(root), _oneGroup(0, [overlay]));
        expect(sliverPadding.geometry!.visible, isTrue);
        expect(sliverPadding.child!.geometry!.visible, isFalse);

        // visitChildrenInPaintOrder also skips the invisible padded child sliver.
        final visited = <RenderObject>[];
        visitChildrenInPaintOrder(sliverPadding, visited.add);
        expect(visited, isEmpty);

        // Scrolling back into view paints PV 1 and moves overlay onto PV 1's
        // group, where the sliver's (0, 0, 400, 200) target subsumes it.
        viewport.offset = ViewportOffset.zero();
        expect(
          regionsAfterFrame(),
          _payload({
            0: [],
            1: [_ltwh(0, 0, 400, 200)],
          }),
        );
        visitChildrenInPaintOrder(sliverPadding, visited.add);
        expect(visited, <RenderObject>[sliverPadding.child!]);
      },
    );

    test(
      'visitChildrenInPaintOrder skips unlaid-out and zero-extent RenderSliverMultiBoxAdaptor',
      () {
        final RenderSliverList unlaidOut = _StaticSliverChildManager().createRenderObject();
        addTearDown(unlaidOut.dispose);
        final unlaidOutVisited = <RenderObject>[];
        visitChildrenInPaintOrder(unlaidOut, unlaidOutVisited.add);
        expect(unlaidOutVisited, isEmpty);

        // A zero-height viewport with non-zero scrollOffset and cacheExtent lays
        // out a child straddling scrollOffset (mainAxisDelta < 0 and
        // mainAxisDelta + paintExtent > 0) while remainingPaintExtent == 0 and
        // geometry.visible == false; it must still visit nothing.
        final RenderBox child = _sized(200, 200, _hitTarget());
        final RenderSliverList list = _StaticSliverChildManager(<RenderBox>[child])
            .createRenderObject();
        final viewport = RenderViewport(
          crossAxisDirection: AxisDirection.right,
          offset: ViewportOffset.fixed(50),
          cacheExtent: 250,
          children: <RenderSliver>[list],
        );
        layout(
          _stack([_pvAt(_ltwh(0, 0, 800, 600), 0), _at(_ltwh(0, 0, 800, 0), viewport)]),
          phase: EnginePhase.composite,
        );
        expect(list.firstChild, child);
        expect(list.constraints.scrollOffset, 50);
        expect(list.constraints.remainingPaintExtent, 0);
        expect(list.geometry!.visible, isFalse);
        final invisibleVisited = <RenderObject>[];
        visitChildrenInPaintOrder(list, invisibleVisited.add);
        expect(invisibleVisited, isEmpty);
      },
    );

    test('RenderIndexedStack contributes only its displayed child', () {
      final indexedStack = RenderIndexedStack(
        textDirection: TextDirection.ltr,
        children: <RenderBox>[
          // Index 0: a hit target over platform view 1.
          _targetAt(_ltwh(10, 20, 100, 50)),
          // Index 1: platform view 2 with a hit target on top of it.
          _at(
            _ltwh(0, 0, 300, 300),
            _stack([_pvAt(_ltwh(0, 0, 300, 300), 2), _targetAt(_ltwh(50, 60, 40, 30))]),
          ),
        ],
      );

      final RenderStack stack = _pvStack(1, [_at(_ltwh(0, 0, 400, 400), indexedStack)]);

      // Index 0 is displayed: the hidden platform view 2 and the hit target over
      // it are laid out but not painted, so they contribute neither a group nor
      // a rect.
      expect(regionsFor(stack), _oneGroup(1, [_ltwh(10, 20, 100, 50)]));

      // Index 1 is displayed: the hidden hit target over platform view 1 does not
      // claim, and platform view 2 starts a group holding the hit target over it.
      indexedStack.index = 1;
      expect(
        regionsAfterFrame(),
        _payload({
          1: [],
          2: [_ltwh(50, 60, 40, 30)],
        }),
      );

      // No index: nothing is displayed, so neither child contributes.
      indexedStack.index = null;
      expect(regionsAfterFrame(), _oneGroup(1, []));

      // Back to index 0: its hit target claims again (nothing is left over from
      // the null index).
      indexedStack.index = 0;
      expect(regionsAfterFrame(), _oneGroup(1, [_ltwh(10, 20, 100, 50)]));
    });

    test('RenderFlow children are walked in the order the delegate paints them', () {
      final RenderBox child0 = _sized(100, 50, _hitTarget());
      final RenderBox child1 = _sized(400, 400, _platformView(1));
      final RenderBox child2 = _sized(80, 40, _hitTarget());
      final RenderBox child3 = _sized(60, 30, _hitTarget());
      final flow = RenderFlow(
        delegate: const _PaintOrderFlowDelegate(
          // Child 2 is painted first (under the platform view), then the
          // platform view, then child 0 (over the platform view). Child 3 is
          // never painted.
          paintOrder: <int>[2, 1, 0],
          offsets: <Offset>[Offset(10, 20), Offset.zero, Offset(200, 300), Offset(50, 50)],
        ),
        children: <RenderBox>[child0, child1, child2, child3],
      );

      // Only child 0, painted after the platform view, claims its rect.
      expect(
        regionsFor(_stack([_at(_ltwh(0, 0, 400, 400), flow)])),
        _oneGroup(1, [_ltwh(10, 20, 100, 50)]),
      );
      expect(flow.paintsChild(child0), isTrue);
      expect(flow.paintsChild(child1), isTrue);
      expect(flow.paintsChild(child2), isTrue);
      expect(flow.paintsChild(child3), isFalse);
    });

    test('RenderFlow children painted with an opacity of zero still claim without starting '
        'platform-view groups', () {
      // RenderFlow hit tests children it paints fully transparent, so hit
      // targets inside them claim over earlier platform views while platform
      // views inside them are never painted and start no group.
      final RenderBox transparentChild = _sized(
        100,
        50,
        _stack([_pvAt(_ltwh(0, 0, 100, 50), 2), _targetAt(_ltwh(0, 0, 100, 50))]),
      );
      final RenderBox paintedPlatformView = _sized(400, 400, _platformView(1));
      final flow = RenderFlow(
        delegate: const _PaintOrderFlowDelegate(
          paintOrder: <int>[1, 0],
          offsets: <Offset>[Offset(30, 40), Offset.zero],
          transparent: <int>{0},
        ),
        children: <RenderBox>[transparentChild, paintedPlatformView],
      );

      expect(
        regionsFor(_stack([_at(_ltwh(0, 0, 400, 400), flow)])),
        _oneGroup(1, [_ltwh(30, 40, 100, 50)]),
      );
      expect(flow.paintsChild(paintedPlatformView), isTrue);
      expect(flow.paintsChild(transparentChild), isFalse);
    });

    test('RenderMouseRegion claims its bounds only while opaque with HitTestBehavior.opaque, '
        'without affecting children or nested platform views', () {
      final Rect regionRect = _ltwh(20, 30, 200, 150);
      final Rect childRect = _ltwh(30, 45, 60, 40);
      final mouseRegion = RenderMouseRegion(
        opaque: false,
        child: _stack([_targetAt(_ltwh(10, 15, 60, 40))]),
      );
      final RenderStack root = _pvStack(1, [_at(regionRect, mouseRegion)]);
      final cases = <(bool, HitTestBehavior, List<Rect>)>[
        (false, HitTestBehavior.opaque, [childRect]),
        // regionRect subsumes childRect via containment deduplication.
        (true, HitTestBehavior.opaque, [regionRect]),
        (false, HitTestBehavior.opaque, [childRect]),
        (true, HitTestBehavior.translucent, [childRect]),
        (true, HitTestBehavior.deferToChild, [childRect]),
        (false, HitTestBehavior.translucent, [childRect]),
        (false, HitTestBehavior.deferToChild, [childRect]),
        (true, HitTestBehavior.opaque, [regionRect]),
      ];
      for (var i = 0; i < cases.length; i += 1) {
        final (bool opaque, HitTestBehavior behavior, List<Rect> claimed) = cases[i];
        mouseRegion
          ..opaque = opaque
          ..hitTestBehavior = behavior;
        expect(
          i == 0 ? regionsFor(root) : regionsAfterFrame(),
          _oneGroup(1, claimed),
          reason: '$i: opaque=$opaque, $behavior',
        );
      }

      // Nested mouse regions depend only on their own opaque flag, and platform
      // views inside a non-opaque mouse region still start groups.
      final Rect innerOpaque = _ltwh(30, 30, 50, 50);
      final Rect overPv2 = _ltwh(130, 130, 40, 40);
      final Rect outerOpaque = _ltwh(300, 300, 80, 80);
      expect(
        regionsFor(
          _pvStack(1, [
            _at(
              _ltwh(20, 20, 300, 300),
              RenderMouseRegion(
                opaque: false,
                child: _stack([
                  _at(_ltwh(10, 10, 50, 50), RenderMouseRegion()),
                  _pvAt(_ltwh(100, 100, 150, 150), 2),
                  _targetAt(_ltwh(110, 110, 40, 40)),
                ]),
              ),
            ),
            _at(
              outerOpaque,
              RenderMouseRegion(
                child: _stack([_at(_ltwh(10, 10, 20, 20), RenderMouseRegion(opaque: false))]),
              ),
            ),
          ]),
        ),
        _payload({
          1: [innerOpaque],
          2: [overPv2, outerOpaque],
        }),
      );
    });

    test('AbsorbPointer, IgnorePointer subclasses, and CustomPaint painters claim in pre- or '
        'post-order around child platform views', () {
      final Rect wrapperRect = _ltwh(100, 100, 200, 200);
      final Rect childRect = _ltwh(160, 160, 40, 40);
      const center = Offset(100, 100);
      final cases = <(String, RenderBox Function(RenderBox), bool, bool, bool)>[
        ('absorbing AbsorbPointer', (c) => RenderAbsorbPointer(child: c), false, false, true),
        (
          'non-absorbing AbsorbPointer',
          (c) => RenderAbsorbPointer(absorbing: false, child: c),
          false,
          true,
          false,
        ),
        (
          'absorbing AbsorbPointer subclass',
          (c) => _SelfHitTestAbsorbPointer(child: c),
          false,
          false,
          true,
        ),
        (
          'non-absorbing AbsorbPointer subclass',
          (c) => _SelfHitTestAbsorbPointer(absorbing: false, child: c),
          true,
          true,
          false,
        ),
        (
          'ignoring IgnorePointer subclass',
          (c) => _SelfHitTestIgnorePointer(child: c),
          false,
          false,
          false,
        ),
        (
          'non-ignoring IgnorePointer subclass',
          (c) => _SelfHitTestIgnorePointer(ignoring: false, child: c),
          true,
          true,
          false,
        ),
        (
          'CustomPaint painter',
          (c) => RenderCustomPaint(painter: const _PointHitTestPainter(center), child: c),
          true,
          true,
          false,
        ),
        (
          'CustomPaint foregroundPainter',
          (c) => RenderCustomPaint(foregroundPainter: const _PointHitTestPainter(center), child: c),
          false,
          true,
          true,
        ),
        (
          'CustomPaint painter + foregroundPainter',
          (c) => RenderCustomPaint(
            painter: const _PointHitTestPainter(center),
            foregroundPainter: const _PointHitTestPainter(center),
            child: c,
          ),
          true,
          true,
          true,
        ),
        (
          'CustomPaint foregroundPainter miss',
          (c) => RenderCustomPaint(
            foregroundPainter: const _PointHitTestPainter(Offset.zero),
            child: c,
          ),
          false,
          true,
          false,
        ),
        (
          'opaque Listener (pre-order only)',
          (c) => RenderPointerListener(behavior: HitTestBehavior.opaque, child: c),
          true,
          true,
          false,
        ),
      ];
      for (final (desc, wrap, before, childClaims, after) in cases) {
        // _PointHitTestPainter only accepts its single center pixel rather than
        // its full box bounds, so disable the cross-check on CustomPaint cases.
        debugCheckHitTestRegions = !desc.startsWith('CustomPaint');
        for (final underPv1 in const [true, false]) {
          final RenderBox wrapper = wrap(
            _stack([_pvAt(_ltwh(20, 20, 100, 100), 2), _targetAt(_ltwh(60, 60, 40, 40))]),
          );
          expect(
            regionsFor(
              _stack([if (underPv1) _pvAt(_ltwh(0, 0, 400, 400), 1), _at(wrapperRect, wrapper)]),
            ),
            _payload({
              if (underPv1) 1: [if (before) wrapperRect],
              // When [after] is true, [wrapperRect] subsumes [childRect].
              2: [if (childClaims && !after) childRect, if (after) wrapperRect],
            }),
            reason: '$desc (over PV1: $underPv1)',
          );
        }
      }

      // Nested post-order claims land in paint order on the last PV painted
      // before each post-order claim (suppressed inner absorber claims nothing).
      // In group 4, fgRect subsumes the inner absorber and hit-target claims.
      // _PointHitTestPainter only hits its center pixel (outside PV2).
      debugCheckHitTestRegions = false;
      final Rect fgRect = _ltwh(50, 50, 300, 300);
      final Rect siblingRect = _ltwh(360, 0, 40, 40);
      expect(
        regionsFor(
          _pvStack(1, [
            _at(
              fgRect,
              RenderCustomPaint(
                foregroundPainter: const _PointHitTestPainter(Offset(150, 150)),
                child: _stack([
                  _pvAt(_ltwh(0, 0, 100, 100), 2),
                  _at(
                    _ltwh(50, 50, 100, 100),
                    RenderAbsorbPointer(
                      child: _stack([
                        _pvAt(_ltwh(0, 0, 50, 50), 3),
                        _at(_ltwh(50, 50, 50, 50), RenderAbsorbPointer(child: _platformView(4))),
                      ]),
                    ),
                  ),
                  _targetAt(_ltwh(200, 200, 50, 50)),
                ]),
              ),
            ),
            _at(siblingRect, RenderAbsorbPointer(child: _platformView(5))),
          ]),
        ),
        _payload({
          1: [],
          2: [],
          3: [],
          4: [fgRect],
          5: [siblingRect],
        }),
      );
    });

    test('registerHitTestRegionChildrenFilter gates box and sliver descendants while keeping '
        'platform views and overriding built-in dispatch', () {
      final gate = _RenderChildHitTestGate(
        childrenHitTestable: false,
        behavior: HitTestBehavior.translucent,
        child: _stack([
          _targetAt(_ltwh(10, 10, 60, 40)),
          _pvAt(_ltwh(100, 100, 150, 150), 2),
          _targetAt(_ltwh(110, 110, 40, 40)),
        ]),
      );
      expect(
        regionsFor(_pvStack(1, [_at(_ltwh(50, 50, 300, 300), gate)])),
        _payload({1: [], 2: []}),
      );
      gate.childrenHitTestable = true;
      expect(
        regionsAfterFrame(),
        _payload({
          1: [_ltwh(60, 60, 60, 40)],
          2: [_ltwh(160, 160, 40, 40)],
        }),
      );
      gate.childrenHitTestable = false;
      expect(regionsAfterFrame(), _payload({1: [], 2: []}));

      // Also works on non-RenderBox (RenderSliver) instances.
      // The stock _sliver does not mirror the hook in its hitTest.
      debugCheckHitTestRegions = false;
      var sliverChildrenHitTestable = false;
      final RenderSliver sliver = _sliver(
        150,
        _stack([
          _targetAt(_ltwh(10, 10, 40, 30)),
          _pvAt(_ltwh(0, 50, 100, 100), 3),
          _targetAt(_ltwh(10, 60, 40, 30)),
        ]),
      );
      registerHitTestRegionChildrenFilter(sliver, () => sliverChildrenHitTestable);
      final viewport = RenderViewport(
        crossAxisDirection: AxisDirection.right,
        offset: ViewportOffset.zero(),
        children: [sliver],
      );
      expect(
        regionsFor(_pvStack(1, [_at(_ltwh(0, 0, 400, 400), viewport)])),
        _payload({1: [], 3: []}),
      );
      sliverChildrenHitTestable = true;
      expect(
        regionsAfterFrame(),
        _payload({
          1: [_ltwh(10, 10, 40, 30)],
          3: [_ltwh(10, 60, 40, 30)],
        }),
      );

      // Registered callback takes precedence over built-in RenderIgnorePointer.
      final overriddenIgnorer = RenderIgnorePointer(child: _hitTarget());
      registerHitTestRegionChildrenFilter(overriddenIgnorer, () => true);
      expect(
        regionsFor(_pvStack(1, [_at(_ltwh(10, 10, 50, 40), overriddenIgnorer)])),
        _oneGroup(1, [_ltwh(10, 10, 50, 40)]),
      );
    });

    test('computeHitTestRegions treats PlatformViewRenderBox as a leaf without invoking hooks', () {
      final calledHooks = <String>[];
      final PlatformViewRenderBox opaquePv = _platformView(1);
      final PlatformViewRenderBox transparentPv = _platformView(
        2,
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      );
      for (final (label, pv) in [('opaque', opaquePv), ('transparent', transparentPv)]) {
        registerHitTestRegionChildrenFilter(pv, () {
          calledHooks.add('$label:childrenFilter');
          return false;
        });
        registerHitTestRegionOutsideBoundsFilter(pv, () {
          calledHooks.add('$label:outsideBounds');
          return true;
        });
        registerHitTestRegionPaintOrderVisitor(pv, (_) => calledHooks.add('$label:paintOrder'));
        registerHitTestRegionVisitor(pv, (_) => calledHooks.add('$label:preOrder'));
        registerPostOrderHitTestRegionVisitor(pv, (_) => calledHooks.add('$label:postOrder'));
      }
      final Rect claim = _ltwh(10, 10, 50, 50);
      expect(
        regionsFor(
          _stack([
            _at(_ltwh(0, 0, 200, 200), opaquePv),
            _at(_ltwh(20, 20, 100, 100), transparentPv),
            _targetAt(claim),
          ]),
        ),
        _oneGroup(1, [claim]),
      );
      expect(calledHooks, isEmpty);
    });

    test('registerHitTestRegionVisitor and registerPostOrderHitTestRegionVisitor transform, clip, '
        'isolate, and override built-in claims', () {
      Matrix4 shiftAndScale() =>
          Matrix4.translationValues(20, 10, 0)..multiply(Matrix4.diagonal3Values(2, 2, 1));

      // Pre-order visitor: transforms, clips at x=215, scales by 2x DPR, allows
      // rects beyond box bounds, and suppresses default hitTestSelf when empty.
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);
      expect(
        regionsFor(
          _pvStack(1, [
            _at(
              _ltwh(0, 0, 215, 400),
              RenderClipRect(
                child: RenderTransform(
                  transform: shiftAndScale(),
                  child: _RegionHitTestBox([
                    _ltrb(5, 5, 15, 15),
                    _ltrb(90, 40, 110, 50),
                    _ltrb(-5, -5, 5, 5),
                  ]),
                ),
              ),
            ),
            _at(_ltwh(300, 0, 50, 50), _RegionHitTestBox(const [])),
          ]),
        ),
        _oneGroup(1, [
          _ltrb(30, 20, 50, 40),
          _ltrb(200, 90, 215, 110),
          _ltrb(10, 0, 30, 20),
        ], scale: 2.0),
      );

      // Post-order visitor: claims after child PV2 with same transform/clip/DPR,
      // and claims nothing when unreachable inside RenderIgnorePointer.
      // _PostOrderRegionBox, _PointHitTestPainter, and overridden hooks claim
      // synthetic rects without matching hitTest.
      debugCheckHitTestRegions = false;
      expect(
        regionsFor(
          _pvStack(1, [
            _at(
              _ltwh(0, 0, 215, 400),
              RenderClipRect(
                child: RenderTransform(
                  transform: shiftAndScale(),
                  child: _PostOrderRegionBox(
                    [_ltrb(5, 5, 15, 15), _ltrb(90, 40, 110, 50)],
                    child: _stack([_pvAt(_ltwh(0, 0, 50, 50), 2), _targetAt(_ltwh(60, 0, 20, 20))]),
                  ),
                ),
              ),
            ),
            _at(
              _ltwh(300, 0, 100, 100),
              RenderIgnorePointer(
                child: _PostOrderRegionBox([
                  _ltrb(0, 0, 10, 10),
                ], child: _stack([_pvAt(_ltwh(0, 0, 50, 50), 3)])),
              ),
            ),
          ]),
        ),
        _payload({
          1: [],
          2: [_ltrb(140, 10, 180, 50), _ltrb(30, 20, 50, 40), _ltrb(200, 90, 215, 110)],
          3: [],
        }, scale: 2.0),
      );

      // Post-order claims restore their own transform and hit clip (not a
      // descendant's), and a box's own region is clipped only by ancestors.
      // Group 2 receives [fgRect], which subsumes the child claim at
      // (120, 120, 140, 140).
      binding.renderView.configuration = _viewConfiguration();
      final Rect fgRect = _ltwh(20, 20, 160, 160);
      expect(
        regionsFor(
          _pvStack(1, [
            _at(
              fgRect,
              RenderCustomPaint(
                foregroundPainter: const _PointHitTestPainter(Offset(80, 80)),
                child: _stack([
                  _pvAt(_ltwh(0, 0, 40, 40), 2),
                  _at(
                    _ltwh(100, 100, 20, 20),
                    RenderClipRect(
                      child: RenderTransform(
                        transform: Matrix4.diagonal3Values(2, 2, 1),
                        child: _hitTarget(),
                      ),
                    ),
                  ),
                ]),
              ),
            ),
            _at(
              _ltwh(200, 200, 150, 150),
              _stack([
                _at(
                  _ltwh(0, 0, 50, 50),
                  _PostOrderRegionBox([
                    _ltrb(25, 25, 200, 200),
                  ], child: _stack([_pvAt(_ltwh(0, 0, 50, 50), 3)])),
                ),
              ]),
            ),
          ]),
        ),
        _payload({
          1: [],
          2: [fgRect],
          3: [_ltrb(225, 225, 350, 350)],
        }),
      );

      // Pre- and post-order hooks override built-in RenderMouseRegion(opaque: false)
      // and RenderAbsorbPointer(absorbing: true) dispatch.
      final overriddenMouse = RenderMouseRegion(opaque: false);
      registerHitTestRegionVisitor(overriddenMouse, (v) => v(_ltwh(5, 5, 20, 20)));
      final overriddenAbsorber = RenderAbsorbPointer(child: _platformView(4));
      registerPostOrderHitTestRegionVisitor(overriddenAbsorber, (v) => v(_ltwh(2, 2, 15, 15)));
      expect(
        regionsFor(
          _pvStack(1, [
            _at(_ltwh(10, 10, 50, 50), overriddenMouse),
            _at(_ltwh(100, 100, 60, 60), overriddenAbsorber),
          ]),
        ),
        _payload({
          1: [_ltwh(15, 15, 20, 20)],
          4: [_ltwh(102, 102, 15, 15)],
        }),
      );
    });

    test('registerHitTestRegionOutsideBoundsFilter and hitTestsChildrenOutsideBoundsFor govern '
        'child hit bounds without clipping overflowing platform views', () {
      final link = LayerLink();
      for (final (box, expected) in <(RenderBox, bool)>[
        (RenderConstrainedBox(additionalConstraints: const BoxConstraints()), false),
        (_stack(const []), false),
        (RenderConstrainedOverflowBox(), false),
        (RenderTransform(transform: Matrix4.identity()), true),
        (RenderFractionalTranslation(translation: Offset.zero), true),
        (RenderFollowerLayer(link: link), true),
      ]) {
        expect(hitTestsChildrenOutsideBoundsFor(box), expected, reason: '${box.runtimeType}');
      }

      // Dynamic toggle on custom gate matches real RenderBox.hitTest.
      final RenderBox target = _hitTarget();
      final proxy = _RenderHitTestOutsideBoundsGate(
        outsideBounds: false,
        child: RenderFractionalTranslation(translation: const Offset(0.5, 0.5), child: target),
      );
      final RenderStack stack = _pvStack(1, [_at(_ltwh(100, 100, 50, 50), proxy)], size: 200);
      expect(hitTestsChildrenOutsideBoundsFor(proxy), isFalse);
      expect(regionsFor(stack), _oneGroup(1, [_ltrb(125, 125, 150, 150)]));
      expect(_hitTargetsAt(stack, const Offset(160, 160)), isNot(contains(target)));

      proxy.outsideBounds = true;
      expect(hitTestsChildrenOutsideBoundsFor(proxy), isTrue);
      expect(regionsAfterFrame(), _oneGroup(1, [_ltrb(125, 125, 175, 175)]));
      expect(_hitTargetsAt(stack, const Offset(160, 160)), contains(target));

      proxy.outsideBounds = false;
      expect(regionsAfterFrame(), _oneGroup(1, [_ltrb(125, 125, 150, 150)]));

      // Platform view overflowing an outsideBounds: false gate stays unclipped.
      final Rect overOverflowPv = _ltwh(210, 110, 40, 30);
      expect(
        regionsFor(
          _stack([
            _at(
              _ltwh(100, 100, 50, 50),
              _RenderHitTestOutsideBoundsGate(
                outsideBounds: false,
                child: _overflowBox(160, 50, _platformView(2)),
              ),
            ),
            _targetAt(overOverflowPv),
          ]),
        ),
        _oneGroup(2, [overOverflowPv]),
      );

      // Registered callback takes precedence over built-in RenderTransform.
      // Stock RenderTransform.hitTest still forwards outside its bounds.
      debugCheckHitTestRegions = false;
      final overriddenTransform = RenderTransform(
        transform: Matrix4.translationValues(25, 25, 0),
        child: _hitTarget(),
      );
      registerHitTestRegionOutsideBoundsFilter(overriddenTransform, () => false);
      expect(hitTestsChildrenOutsideBoundsFor(overriddenTransform), isFalse);
      expect(
        regionsFor(_pvStack(1, [_at(_ltwh(100, 100, 50, 50), overriddenTransform)])),
        _oneGroup(1, [_ltrb(125, 125, 150, 150)]),
      );
    });

    test('registered region rects claim only when finite and non-empty after clipping', () {
      final cases = <(String, Rect, List<Rect>)>[
        ('zero', Rect.zero, const []),
        ('zero width', _ltrb(10, 10, 10, 40), const []),
        ('inverted', _ltrb(40, 40, 10, 10), const []),
        ('inverted horizontally', _ltrb(40, 10, 10, 40), const []),
        ('NaN left', _ltrb(double.nan, 10, 40, 40), const []),
        ('NaN right', _ltrb(10, 10, double.nan, 40), const []),
        ('NaN bottom', _ltrb(10, 10, 40, double.nan), const []),
        ('pos infinity right', _ltrb(0, 0, double.infinity, 40), const []),
        ('neg infinity left', _ltrb(double.negativeInfinity, 0, 40, 40), const []),
        ('Rect.largest', Rect.largest, [_ltwh(50, 50, 100, 100)]),
      ];
      final transforms = [
        ('scale', Matrix4.diagonal3Values(2, 2, 1)),
        ('rotate', Matrix4.rotationZ(0.5)),
      ];
      for (final (desc, region, expectedRects) in cases) {
        for (final (tLabel, transform) in transforms) {
          for (final (order, box) in [
            ('pre-order', _RegionHitTestBox([region])),
            ('post-order', _PostOrderRegionBox([region])),
          ]) {
            // _PostOrderRegionBox does not mirror claims in hitTest, and
            // non-finite local rects are intentionally dropped by claimRegion
            // even though Rect.contains accepts points inside them.
            debugCheckHitTestRegions = order == 'pre-order' && region.isFinite;
            expect(
              regionsFor(
                _pvStack(1, [
                  _at(
                    _ltwh(50, 50, 100, 100),
                    RenderClipRect(
                      child: RenderTransform(transform: transform, child: box),
                    ),
                  ),
                ]),
              ),
              _oneGroup(1, expectedRects),
              reason: '$desc ($tLabel, $order)',
            );
          }
        }
      }
    });

    test('transformed ancestors clip descendants, slivers never self-claim, and boxes/painters '
        'probe center', () {
      // Grandparent 50x50 stack scaled 2x -> hit bounds (0, 0, 100, 100) clip
      // grandchild overflowing from child stack at (25, 25, 75, 75).
      expect(
        regionsFor(
          _pvStack(1, [
            _at(
              _ltwh(0, 0, 50, 50),
              RenderTransform(
                transform: Matrix4.diagonal3Values(2, 2, 1),
                child: _stack([
                  _at(_ltwh(25, 25, 50, 50), _stack([_targetAt(_ltwh(0, 0, 50, 50))])),
                ], clipBehavior: Clip.none),
              ),
            ),
          ]),
        ),
        _oneGroup(1, [_ltwh(50, 50, 50, 50)]),
      );

      // Slivers never claim themselves even when hitTestSelf is true; their
      // child boxes do.
      // _SelfHitTestSliver intentionally returns hitTestSelf: true to verify slivers are skipped.
      debugCheckHitTestRegions = false;
      final viewport = RenderViewport(
        crossAxisDirection: AxisDirection.right,
        offset: ViewportOffset.fixed(30),
        children: [
          _SelfHitTestSliver(
            child: RenderConstrainedBox(
              additionalConstraints: const BoxConstraints.tightFor(height: 100),
            ),
          ),
          _SelfHitTestSliver(
            child: RenderConstrainedBox(
              additionalConstraints: const BoxConstraints.tightFor(height: 50),
              child: _hitTarget(),
            ),
          ),
        ],
      );
      expect(
        regionsFor(_pvStack(1, [_at(_ltwh(0, 0, 400, 400), viewport)])),
        _oneGroup(1, [_ltwh(0, 70, 400, 50)]),
      );

      // Boxes and CustomPaint painters are probed at local center (50, 25).
      debugCheckHitTestRegions = true;
      const center = Offset(50, 25);
      expect(
        regionsFor(
          _pvStack(1, [
            _at(_ltwh(10, 20, 100, 50), _PointHitTestBox(center)),
            _at(_ltwh(200, 20, 100, 50), _PointHitTestBox(Offset.zero)),
            _at(
              _ltwh(10, 100, 100, 50),
              RenderCustomPaint(painter: const _PointHitTestPainter(center)),
            ),
            _at(
              _ltwh(200, 100, 100, 50),
              RenderCustomPaint(foregroundPainter: const _PointHitTestPainter(center)),
            ),
            _at(
              _ltwh(10, 200, 100, 50),
              RenderCustomPaint(foregroundPainter: const _PointHitTestPainter(Offset.zero)),
            ),
          ]),
        ),
        _oneGroup(1, [_ltwh(10, 20, 100, 50), _ltwh(10, 100, 100, 50), _ltwh(200, 100, 100, 50)]),
      );
    });

    test('instance-keyed Expando registration applies to concrete subclasses and combines all '
        'five hooks on one render object', () {
      // Hook test doubles register synthetic regions without overriding hitTest.
      debugCheckHitTestRegions = false;
      final subChildGate = _SubclassChildHitTestGate(
        childrenHitTestable: false,
        child: _hitTarget(),
      );
      final subOutsideGate = _SubclassOutsideBoundsGate(
        outsideBounds: true,
        child: RenderFractionalTranslation(translation: const Offset(1, 0), child: _hitTarget()),
      );
      final RenderStack stack = _pvStack(1, [
        _at(_ltwh(0, 100, 50, 50), _SubclassRegionHitTestBox([_ltwh(2, 2, 8, 8)])),
        _at(
          _ltwh(100, 100, 50, 50),
          _SubclassPostOrderRegionBox([
            _ltwh(3, 3, 9, 9),
          ], child: _stack([_pvAt(_ltwh(0, 0, 50, 50), 2)])),
        ),
        _at(_ltwh(200, 0, 50, 50), subChildGate),
        _at(_ltwh(200, 100, 50, 50), subOutsideGate),
      ]);
      expect(
        regionsFor(stack),
        _payload({
          1: [_ltwh(2, 102, 8, 8)],
          2: [_ltwh(103, 103, 9, 9), _ltwh(250, 100, 50, 50)],
        }),
      );
      subChildGate.childrenHitTestable = true;
      subOutsideGate.outsideBounds = false;
      expect(
        regionsAfterFrame(),
        _payload({
          1: [_ltwh(2, 102, 8, 8)],
          2: [_ltwh(103, 103, 9, 9), _ltwh(200, 0, 50, 50)],
        }),
      );

      // Registering all five hooks on one node and overwriting one preserves
      // the remaining four callbacks.
      final RenderBox childA = _targetAt(_ltwh(60, 0, 20, 20));
      final RenderBox childB = _pvAt(_ltwh(0, 0, 50, 50), 3);
      final RenderStack allFive = _stack([childA, childB], clipBehavior: Clip.none);
      var childrenHit = true;
      var outsideBounds = true;
      var paintOrderCalls = 0;
      registerHitTestRegionChildrenFilter(allFive, () => childrenHit);
      registerHitTestRegionOutsideBoundsFilter(allFive, () => outsideBounds);
      registerHitTestRegionPaintOrderVisitor(allFive, (v) {
        paintOrderCalls += 1;
        v(childB);
        v(childA);
      });
      registerHitTestRegionVisitor(allFive, (v) => v(_ltwh(1, 1, 5, 5)));
      registerPostOrderHitTestRegionVisitor(allFive, (v) => v(_ltwh(2, 2, 6, 6)));
      final Rect updatedPre = _ltwh(4, 4, 7, 7);
      registerHitTestRegionVisitor(allFive, (v) => v(updatedPre));

      final visitedOrder = <RenderObject>[];
      visitChildrenInPaintOrder(allFive, visitedOrder.add);
      expect(visitedOrder, [childB, childA]);
      expect(hitTestsChildrenOutsideBoundsFor(allFive), isTrue);
      expect(
        regionsFor(_pvStack(1, [_at(_ltwh(0, 0, 50, 50), allFive)])),
        _payload({
          1: [updatedPre],
          3: [_ltwh(60, 0, 20, 20), _ltwh(2, 2, 6, 6)],
        }),
      );
      expect(paintOrderCalls, 2);
      childrenHit = false;
      outsideBounds = false;
      expect(hitTestsChildrenOutsideBoundsFor(allFive), isFalse);
      expect(
        regionsAfterFrame(),
        _payload({
          1: [updatedPre],
          3: [_ltwh(2, 2, 6, 6)],
        }),
      );
    });
  });

  group('performance optimizations', () {
    RenderBox scaled(double sx, double sy, RenderBox child, {Alignment? alignment}) =>
        RenderTransform(
          transform: Matrix4.diagonal3Values(sx, sy, 1),
          alignment: alignment,
          child: child,
        );

    List<Float64List?> captureAttachedRegions() {
      final attached = <Float64List?>[];
      debugAttachHitTestRegionsToSceneOverride = (ui.Scene scene, Float64List? regions) {
        attached.add(regions);
      };
      addTearDown(() => debugAttachHitTestRegionsToSceneOverride = null);
      return attached;
    }

    // Lays out [root], verifies `computeHitTestRegions` produces the exact same
    // payload with `enableEarlyStop: true` and `false` (and matches [expected]
    // if given), and checks per-box visit counts for both runs.
    void expectEarlyStopParity(
      RenderBox root, {
      Object? expected,
      Map<_CountingHitTestBox, int> earlyCounts = const {},
      Map<_CountingHitTestBox, int> fullCounts = const {},
      bool useRenderView = false,
      String? reason,
    }) {
      layout(root, phase: EnginePhase.composite);
      final RenderObject walkRoot = useRenderView ? binding.renderView : root;
      final counters = <_CountingHitTestBox>{...earlyCounts.keys, ...fullCounts.keys};
      for (final box in counters) {
        box.visitCount = 0;
      }
      final Float64List? withEarlyStop = computeHitTestRegions(walkRoot);
      if (expected != null) {
        expect(withEarlyStop, expected, reason: reason);
      }
      for (final MapEntry(:key, :value) in earlyCounts.entries) {
        expect(key.visitCount, value, reason: reason);
      }
      for (final box in counters) {
        box.visitCount = 0;
      }
      final Float64List? withoutEarlyStop = computeHitTestRegions(walkRoot, enableEarlyStop: false);
      expect(withEarlyStop, equals(withoutEarlyStop), reason: reason);
      for (final MapEntry(:key, :value) in fullCounts.entries) {
        expect(key.visitCount, value, reason: reason);
      }
    }

    test('debugIsSimple2dScaleTranslate accepts only positive finite 2D scales with finite '
        'translations', () {
      Matrix4 withEntry(int index, double value) => Matrix4.identity()..storage[index] = value;

      final cases = <(String, Matrix4, bool)>[
        ('identity', Matrix4.identity(), true),
        ('translation', Matrix4.translationValues(12.5, -30, 0), true),
        (
          'device pixel ratio scale then translation',
          Matrix4.translationValues(5, 7, 0)..multiply(Matrix4.diagonal3Values(2, 2, 1)),
          true,
        ),
        ('non-uniform positive scale', Matrix4.diagonal3Values(3, 0.25, 1), true),
        ('negative zero off-diagonal entry', withEntry(1, -0.0), true),
        ('mirrored x scale', Matrix4.diagonal3Values(-1, 1, 1), false),
        ('mirrored y scale', Matrix4.diagonal3Values(1, -1, 1), false),
        (
          'mirrored x scale with translation',
          Matrix4.translationValues(100, 0, 0)..multiply(Matrix4.diagonal3Values(-2, 2, 1)),
          false,
        ),
        ('zero x scale', Matrix4.diagonal3Values(0, 1, 1), false),
        ('zero y scale', Matrix4.diagonal3Values(1, 0, 1), false),
        ('NaN x scale', withEntry(0, double.nan), false),
        ('infinite x scale', withEntry(0, double.infinity), false),
        ('NaN y scale', withEntry(5, double.nan), false),
        ('infinite y scale', withEntry(5, double.infinity), false),
        ('NaN x translation', withEntry(12, double.nan), false),
        ('infinite x translation', Matrix4.translationValues(double.infinity, 0, 0), false),
        ('NaN y translation', withEntry(13, double.nan), false),
        (
          'negative infinite y translation',
          Matrix4.translationValues(0, double.negativeInfinity, 0),
          false,
        ),
        ('z scale', Matrix4.diagonal3Values(1, 1, 2), false),
        ('zero z scale', Matrix4.diagonal3Values(1, 1, 0), false),
        ('z translation', Matrix4.translationValues(0, 0, 3), false),
        ('rotation', Matrix4.rotationZ(0.5), false),
        ('w scale', withEntry(15, 2), false),
        ('NaN off-diagonal entry', withEntry(1, double.nan), false),
        // Every other entry (shear, rotation, z mixing and perspective) must be zero.
        for (final int index in [1, 2, 3, 4, 6, 7, 8, 9, 11, 14])
          ('storage[$index] non-zero', withEntry(index, 0.001), false),
      ];

      for (final (String description, Matrix4 transform, bool expected) in cases) {
        expect(debugIsSimple2dScaleTranslate(transform), expected, reason: description);
      }
    });

    test('deduplicates contained rects within a group in both forward and reverse order', () {
      final Rect outer = _ltwh(10, 10, 130, 130);
      final Rect inner = _ltwh(20, 20, 80, 80);
      final Float64List expected = _oneGroup(1, [outer]);

      // Forward containment (outer, inner, duplicate) and reverse containment (inner, outer)
      // without covering the 500x500 platform view.
      expect(
        regionsFor(_pvStack(1, [_targetAt(outer), _targetAt(inner), _targetAt(outer)], size: 500)),
        expected,
      );
      expect(regionsFor(_pvStack(1, [_targetAt(inner), _targetAt(outer)], size: 500)), expected);
    });

    test('preserves dense equal-size disjoint grids and subsumes them under a full barrier', () {
      const pvRect = Rect.fromLTWH(0, 0, 400, 400);
      final gridCells = <Rect>[
        for (var row = 0; row < 8; row++)
          for (var col = 0; col < 8; col++)
            Rect.fromLTWH(10.0 + col * 45.0, 10.0 + row * 45.0, 30, 30),
      ];

      // All 64 equal-size disjoint grid cells are preserved, while a trailing
      // duplicate of the last cell (which still overlaps an unsplit cap-8
      // uncovered rect) is deduplicated by forward containment.
      expectRegionsWithParity(
        _stack(<RenderBox>[
          _pvAt(pvRect, 1),
          for (final Rect cell in gridCells) _targetAt(cell),
          _targetAt(gridCells.last),
        ]),
        _oneGroup(1, gridCells),
        byteIdentical: true,
        reason: 'dense equal-size disjoint grid',
      );

      // A full barrier painted after the dense grid subsumes all 64 grid cells,
      // keeps debug claimer tracking in lockstep, and prunes trailing targets.
      const barrier = Rect.fromLTWH(0, 0, 400, 400);
      final trailing = _CountingVisitChildrenBox(child: _hitTarget());
      final RenderStack barrierRoot = _stack(<RenderBox>[
        _pvAt(pvRect, 1),
        for (final Rect cell in gridCells) _targetAt(cell),
        _targetAt(barrier),
        _at(const Rect.fromLTWH(50, 50, 40, 40), trailing),
      ]);
      layout(barrierRoot, phase: EnginePhase.composite);
      _expectPrunedRegions(
        binding.renderView,
        _oneGroup(1, const <Rect>[barrier]),
        pruned: <_CountingVisitChildrenBox>[trailing],
        byteIdentical: true,
        reason: 'full barrier subsuming dense equal-size grid',
      );
    });

    test('two-pass deduplication preserves equal-dimension 1-ULP rects without corrupting later '
        'claims', () {
      // At 1e9 scale, ulp(1e9) = 2^-23 while ulp(2e9) = 2^-22, so [e], [c2],
      // and [c] all have float64 width == 2e9 and height == 100 while strictly
      // nesting as e ⊂ c2 ⊂ c.
      const ulp1e9 = 1.1920928955078125e-7;
      const pvRect = Rect.fromLTRB(-1e9 - 1000, 0, 1e9 + 1000, 2000);
      // Populate uncoveredRects to the cap of 8 (1 -> 4 -> 7 -> 8) using rects
      // of at least 2e9 x 100 so minRectWidth >= 2e9 and minRectHeight >= 100
      // before [s] is claimed, leaving the top strip (-1e9-1000, 0, 1e9+1000, 1200)
      // unsplit when [e], [x], [c], [s], and [c2] are claimed.
      const setupRects = <Rect>[
        Rect.fromLTRB(-1e9, 1200, 1e9, 1300),
        Rect.fromLTRB(-1e9, 1400, 1e9, 1500),
        Rect.fromLTRB(-1e9 - 1000, 1600, 1e9 + 1000, 1700),
      ];
      const e = Rect.fromLTRB(-1e9, 0, 1e9 - ulp1e9, 100);
      const x = Rect.fromLTRB(-1e9, 200, 1e9, 300);
      const c = Rect.fromLTRB(-1e9, 0, 1e9 + ulp1e9, 100);
      const s = Rect.fromLTRB(-1e9, 400, -1e9 + 100, 450);
      const c2 = Rect.fromLTRB(-1e9, 0, 1e9, 100);

      final root = _OutsideBoundsStack(<RenderBox>[
        _at(pvRect, _platformView(1)),
        for (final Rect rect in <Rect>[...setupRects, e, x, c, s, c2])
          _at(const Rect.fromLTWH(0, 0, 100, 100), _RegionHitTestBox(<Rect>[rect])),
      ]);
      layout(root);

      final Float64List expected = _oneGroup(1, <Rect>[...setupRects, e, x, c, s]);
      final Float64List? withEarlyStop = computeHitTestRegions(root);
      final Float64List? withoutEarlyStop = computeHitTestRegions(root, enableEarlyStop: false);
      expect(withEarlyStop, expected);
      _expectByteIdentical(withEarlyStop!, withoutEarlyStop!);
    });

    test('recomputes per-group min and max rect dimensions after backward subsumption '
        'compaction', () {
      const ulp1e9 = 1.1920928955078125e-7;
      const pvRect = Rect.fromLTRB(-1e9 - 2000, 0, 1e9 + 2000, 2000);
      // Populate uncoveredRects to the cap of 8 (1 -> 4 -> 7 -> 8) using rects
      // of at least (2e9 + 200) x 120 so [e] (2e9 x 100) becomes the unique
      // minimum-dimension surviving rect once it subsumes [small].
      const setupRects = <Rect>[
        Rect.fromLTRB(-1e9 - 100, 1200, 1e9 + 100, 1320),
        Rect.fromLTRB(-1e9 - 100, 1400, 1e9 + 100, 1520),
        Rect.fromLTRB(-1e9 - 2000, 1600, 1e9 + 2000, 1720),
      ];
      const small = Rect.fromLTRB(-1e9, 0, -1e9 + 100, 50);
      const e = Rect.fromLTRB(-1e9, 0, 1e9 - ulp1e9, 100);
      const c = Rect.fromLTRB(-1e9, 0, 1e9 + ulp1e9, 100);

      // Claiming [small] lowers minRectWidth/minRectHeight to 100x50; subsuming
      // [small] with [e] must recompute minRectWidth/minRectHeight back up to
      // 2e9x100 so equal-dimension 1-ULP-larger [c] skips backward subsumption
      // and preserves [e].
      final minRecomputeRoot = _OutsideBoundsStack(<RenderBox>[
        _at(pvRect, _platformView(1)),
        for (final Rect rect in <Rect>[...setupRects, small, e, c])
          _at(const Rect.fromLTWH(0, 0, 100, 100), _RegionHitTestBox(<Rect>[rect])),
      ]);
      layout(minRecomputeRoot);
      final Float64List expectedAfterMinRecompute = _oneGroup(1, <Rect>[...setupRects, e, c]);
      final Float64List? minWithEarlyStop = computeHitTestRegions(minRecomputeRoot);
      final Float64List? minWithoutEarlyStop = computeHitTestRegions(
        minRecomputeRoot,
        enableEarlyStop: false,
      );
      expect(minWithEarlyStop, expectedAfterMinRecompute);
      _expectByteIdentical(minWithEarlyStop!, minWithoutEarlyStop!);

      // Recomputing after adding the subsuming rect must include its own
      // dimensions in both min and max bounds: [wider] (2e9+100 x 100, smaller
      // than setupRects but wider than [e]/[c]) must still subsume [e] and [c],
      // and after [giant] (height 200) subsumes [tinyInGiant], [innerInGiant]
      // (height 160 > setupRects height 120) must be dropped by forward
      // containment against [giant].
      const wider = Rect.fromLTRB(-1e9 - 50, 0, 1e9 + 50, 100);
      const tinyInGiant = Rect.fromLTRB(-1e9, 550, -1e9 + 50, 600);
      const giant = Rect.fromLTRB(-1e9 - 1500, 500, 1e9 + 1500, 700);
      const innerInGiant = Rect.fromLTRB(-1e9, 520, 1e9, 680);
      final boundsIncludeNewRoot = _OutsideBoundsStack(<RenderBox>[
        _at(pvRect, _platformView(1)),
        for (final Rect rect in <Rect>[
          ...setupRects,
          small,
          e,
          c,
          wider,
          tinyInGiant,
          giant,
          innerInGiant,
        ])
          _at(const Rect.fromLTWH(0, 0, 100, 100), _RegionHitTestBox(<Rect>[rect])),
      ]);
      layout(boundsIncludeNewRoot);
      final Float64List expectedCombined = _oneGroup(1, <Rect>[...setupRects, wider, giant]);
      final Float64List? combinedWithEarlyStop = computeHitTestRegions(boundsIncludeNewRoot);
      final Float64List? combinedWithoutEarlyStop = computeHitTestRegions(
        boundsIncludeNewRoot,
        enableEarlyStop: false,
      );
      expect(combinedWithEarlyStop, expectedCombined);
      _expectByteIdentical(combinedWithEarlyStop!, combinedWithoutEarlyStop!);
    });

    test('subsumes and deduplicates rects on exact single-axis width and height boundaries', () {
      const pvRect = Rect.fromLTWH(0, 0, 400, 400);
      // Fill uncoveredRects to cap 8 (1 -> 4 -> 7 -> 8) so the top strip
      // (0, 0, 400, 200) stays unsplit and later contained rects reach Pass 1.
      const setupRects = <Rect>[
        Rect.fromLTRB(10, 200, 390, 240),
        Rect.fromLTRB(10, 260, 390, 300),
        Rect.fromLTRB(0, 320, 400, 360),
      ];
      // Height-only strict growth (w == minRectWidth, h > minRectHeight)
      // subsumes [smallH], and [containedSameMaxH] hits Pass 1 at h == maxRectHeight.
      const smallH = Rect.fromLTWH(20, 40, 40, 20);
      const taller = Rect.fromLTWH(20, 20, 40, 60);
      const containedSameMaxH = Rect.fromLTWH(25, 20, 30, 60);
      // Width-only strict growth (w > minRectWidth, h == minRectHeight)
      // subsumes [smallW], and [containedSameMaxW] hits Pass 1 at w == maxRectWidth.
      const smallW = Rect.fromLTWH(100, 20, 20, 40);
      const wider = Rect.fromLTWH(80, 20, 60, 40);
      const wideTop = Rect.fromLTWH(0, 100, 400, 40);
      const containedSameMaxW = Rect.fromLTWH(0, 110, 400, 20);

      expectRegionsWithParity(
        _stack(<RenderBox>[
          _pvAt(pvRect, 1),
          for (final Rect rect in <Rect>[
            ...setupRects,
            smallH,
            taller,
            containedSameMaxH,
            smallW,
            wider,
            wideTop,
            containedSameMaxW,
          ])
            _targetAt(rect),
        ]),
        _oneGroup(1, <Rect>[...setupRects, taller, wider, wideTop]),
        byteIdentical: true,
      );
    });

    test('maintains cross-axis dimension bounds across no-op scans and partial compaction', () {
      const pvRect = Rect.fromLTWH(0, 0, 400, 400);
      // Three 60x50 setup rects fill uncoveredRects to cap 8 (1 -> 4 -> 7 -> 8)
      // while staying strictly inside the cross-axis bounds set below.
      const setupRects = <Rect>[
        Rect.fromLTWH(20, 210, 60, 50),
        Rect.fromLTWH(20, 280, 60, 50),
        Rect.fromLTWH(0, 350, 60, 50),
      ];
      // [tallNarrow] sets minW=20, maxH=100; [shortWide] sets maxW=100, minH=20.
      const tallNarrow = Rect.fromLTWH(10, 10, 20, 100);
      const shortWide = Rect.fromLTWH(100, 10, 100, 20);
      // [medium] (60x60) enters both Pass 1 and Pass 2 without matching or
      // subsuming any rect (no-op compaction where writeIndex == priorLength).
      const medium = Rect.fromLTWH(220, 10, 60, 60);
      // [coverShortWide] (120x40) partially compacts only [shortWide], shifting
      // [medium] left and recomputing cross-axis bounds from [tallNarrow] and
      // [coverShortWide] (min=20x40, max=120x100).
      const coverShortWide = Rect.fromLTWH(90, 5, 120, 40);
      const insideCover = Rect.fromLTWH(95, 10, 110, 30);
      const insideTall = Rect.fromLTWH(12, 15, 16, 90);
      const coverTall = Rect.fromLTWH(5, 5, 30, 110);

      expectRegionsWithParity(
        _stack(<RenderBox>[
          _pvAt(pvRect, 1),
          for (final Rect rect in <Rect>[
            ...setupRects,
            tallNarrow,
            shortWide,
            medium,
            coverShortWide,
            insideCover,
            insideTall,
            coverTall,
          ])
            _targetAt(rect),
        ]),
        _oneGroup(1, <Rect>[...setupRects, medium, coverShortWide, coverTall]),
        byteIdentical: true,
      );
    });

    test('isolates per-group rect dimension bounds across multiple platform view groups', () {
      const ulp1e9 = 1.1920928955078125e-7;
      const pv1Rect = Rect.fromLTRB(-1e9 - 1000, 0, 1e9 + 1000, 500);
      const pv2Rect = Rect.fromLTRB(-1e9 - 1000, 600, 1e9 + 1000, 2600);
      // Group 1 records a tiny 20x20 rect and a 300x300 rect.
      const g1Small = Rect.fromLTRB(-1e9, 10, -1e9 + 20, 30);
      const g1Large = Rect.fromLTRB(-1e9, 100, -1e9 + 300, 400);
      // Group 2 starts fresh: cap-8 setup rects keep its min dimensions at
      // 2e9 x 100 so Group 1's 20x20 bounds must not leak and cause [g2c] to
      // subsume [g2e].
      const g2Setup = <Rect>[
        Rect.fromLTRB(-1e9, 1800, 1e9, 1900),
        Rect.fromLTRB(-1e9, 2000, 1e9, 2100),
        Rect.fromLTRB(-1e9 - 1000, 2200, 1e9 + 1000, 2300),
      ];
      const g2e = Rect.fromLTRB(-1e9, 700, 1e9 - ulp1e9, 800);
      const g2c = Rect.fromLTRB(-1e9, 700, 1e9 + ulp1e9, 800);
      const g2c2 = Rect.fromLTRB(-1e9, 700, 1e9, 800);
      // Claims over PV1's uncovered area painted after PV2 belong to Group 2
      // and compact within Group 2 without affecting Group 1.
      const g2OverPv1Small = Rect.fromLTRB(-1e9 + 500, 10, -1e9 + 550, 60);
      const g2OverPv1Large = Rect.fromLTRB(-1e9 + 490, 5, -1e9 + 560, 75);

      final root = _OutsideBoundsStack(<RenderBox>[
        _at(pv1Rect, _platformView(1)),
        for (final Rect rect in <Rect>[g1Small, g1Large])
          _at(const Rect.fromLTWH(0, 0, 100, 100), _RegionHitTestBox(<Rect>[rect])),
        _at(pv2Rect, _platformView(2)),
        for (final Rect rect in <Rect>[...g2Setup, g2e, g2c, g2c2, g2OverPv1Small, g2OverPv1Large])
          _at(const Rect.fromLTWH(0, 0, 100, 100), _RegionHitTestBox(<Rect>[rect])),
      ]);
      layout(root);

      final Float64List expected = _payload(<int, List<Rect>>{
        1: <Rect>[g1Small, g1Large],
        2: <Rect>[...g2Setup, g2e, g2c, g2OverPv1Large],
      });
      final Float64List? withEarlyStop = computeHitTestRegions(root);
      final Float64List? withoutEarlyStop = computeHitTestRegions(root, enableEarlyStop: false);
      expect(withEarlyStop, expected);
      _expectByteIdentical(withEarlyStop!, withoutEarlyStop!);
    });

    test('deduplicates finite rects whose width overflows to infinity without losing '
        'containment', () {
      const pvRect = Rect.fromLTWH(0, 0, 400, 1000);
      // Seven full-width overflow strips split uncoveredRects to cap 8
      // (1 -> 2 -> ... -> 8), leaving (0, 0, 400, 200) unsplit with
      // minRectWidth == maxRectWidth == infinity and min/max height == 60.
      final setupRects = <Rect>[
        for (var i = 0; i < 7; i++)
          Rect.fromLTRB(-1e308, 200.0 + i * 70.0, 1e308, 260.0 + i * 70.0),
      ];
      // [infNarrow] ⊂ [infMid] ⊂ [infWide] all have width == infinity, h == 50.
      const infNarrow = Rect.fromLTRB(-1e308, 10, 1e308, 60);
      const infWide = Rect.fromLTRB(-1.5e308, 10, 1.5e308, 60);
      const infMid = Rect.fromLTRB(-1.2e308, 10, 1.2e308, 60);
      const finiteInner = Rect.fromLTRB(20, 20, 100, 50);
      // Height growth (inf >= inf && 60 > 50) subsumes both [infNarrow] and
      // [infWide] and recomputes minRectWidth back to infinity.
      const infTaller = Rect.fromLTRB(-1.5e308, 5, 1.5e308, 65);
      // A finite rect lowers minRectWidth, and an overflow-width rect subsumes it.
      const finiteSmall = Rect.fromLTRB(20, 100, 60, 120);
      const infSubsumer = Rect.fromLTRB(-1e308, 95, 1e308, 125);

      final root = _OutsideBoundsStack(<RenderBox>[
        _at(pvRect, _platformView(1)),
        for (final Rect rect in <Rect>[
          ...setupRects,
          infNarrow,
          infWide,
          infMid,
          finiteInner,
          infTaller,
          finiteSmall,
          infSubsumer,
        ])
          _at(const Rect.fromLTWH(0, 0, 100, 100), _RegionHitTestBox(<Rect>[rect])),
      ]);
      layout(root);

      final Float64List expected = _oneGroup(1, <Rect>[...setupRects, infTaller, infSubsumer]);
      final Float64List? withEarlyStop = computeHitTestRegions(root);
      final Float64List? withoutEarlyStop = computeHitTestRegions(root, enableEarlyStop: false);
      expect(withEarlyStop, expected);
      _expectByteIdentical(withEarlyStop!, withoutEarlyStop!);
    });

    test('reuses cached Float64List when unchanged and allocates fresh ones on change or '
        'platform-view re-attachment', () {
      final List<Float64List?> attached = captureAttachedRegions();
      final Rect initialRect = _ltwh(10, 20, 100, 50);
      final Rect movedRect = _ltwh(30, 20, 100, 50);
      final RenderBox pvPositioned = _pvAt(_ltwh(0, 0, 300, 300), 1);
      final RenderBox overlay = _targetAt(initialRect);
      final RenderStack stack = _stack([pvPositioned, overlay]);
      final PipelineOwner owner = createViewOwner(stack, onRender: (_) {});

      // Frame 1: initial payload is computed, cached, and attached.
      compositeOwner(owner);
      final Float64List? frame1 = attached.single;
      expect(frame1, _oneGroup(1, [initialRect]));
      expect(debugLastHitTestRegionsFor(owner), same(frame1));

      // Frame 2: unchanged payload reuses the exact same Float64List reference.
      compositeOwner(owner);
      expect(attached, hasLength(2));
      expect(attached.last, same(frame1));
      expect(debugLastHitTestRegionsFor(owner), same(frame1));

      // Frame 3: moving the overlay produces a fresh Float64List.
      moveInStack(overlay, stack, 30, 20);
      compositeOwner(owner);
      final Float64List? frame3 = attached.last;
      expect(frame3, isNot(same(frame1)));
      expect(frame3, _oneGroup(1, [movedRect]));
      expect(debugLastHitTestRegionsFor(owner), same(frame3));

      // Frame 4: removing the platform view clears the cache and attaches null.
      stack.remove(pvPositioned);
      compositeOwner(owner);
      expect(attached.last, isNull);
      expect(debugLastHitTestRegionsFor(owner), isNull);

      // Frame 5: re-attaching the platform view computes a fresh Float64List
      // rather than reusing the cleared cache.
      stack.insert(pvPositioned);
      compositeOwner(owner);
      expect(attached.last, isNot(same(frame3)));
      expect(attached.last, _oneGroup(1, [movedRect]));
      expect(debugLastHitTestRegionsFor(owner), same(attached.last));
    });

    test(
      'skips visiting hit-test regions in clipped subtrees that miss all earlier platform views',
      () {
        final nestedTarget1 = _CountingHitTestBox();
        final nestedTarget2 = _CountingHitTestBox();
        final hitClipMissedTarget = _CountingHitTestBox();
        expectEarlyStopParity(
          _stack([
            _pvAt(_ltwh(0, 0, 100, 100), 1),
            _at(
              _ltwh(0, 0, 400, 400),
              _TestClipRectBox(
                clipRect: _ltwh(200, 200, 100, 100),
                child: _stack([
                  _at(_ltwh(210, 210, 50, 50), nestedTarget1),
                  _at(_ltwh(220, 220, 40, 40), nestedTarget2),
                ]),
              ),
            ),
            _at(_ltwh(200, 0, 100, 100), RenderProxyBox(hitClipMissedTarget)),
          ]),
          expected: _oneGroup(1, []),
          earlyCounts: {nestedTarget1: 0, nestedTarget2: 0, hitClipMissedTarget: 0},
          fullCounts: {nestedTarget1: 1, nestedTarget2: 1, hitClipMissedTarget: 1},
        );

        // A second platform view inside the clipped subtree still starts a group:
        // pre-PV2 claims stay skipped, while post-PV2 claims are visited.
        final beforePv2 = _CountingHitTestBox();
        final afterPv2 = _CountingHitTestBox();
        expectEarlyStopParity(
          _stack([
            _pvAt(_ltwh(0, 0, 100, 100), 1),
            _at(
              _ltwh(0, 0, 400, 400),
              _TestClipRectBox(
                clipRect: _ltwh(200, 200, 100, 100),
                child: _stack([
                  _at(_ltwh(210, 210, 50, 50), beforePv2),
                  _pvAt(_ltwh(210, 210, 50, 50), 2),
                  _at(_ltwh(220, 220, 30, 30), afterPv2),
                ]),
              ),
            ),
          ]),
          expected: _payload({
            1: [],
            2: [_ltwh(220, 220, 30, 30)],
          }),
          earlyCounts: {beforePv2: 0, afterPv2: 1},
          fullCounts: {beforePv2: 1, afterPv2: 1},
        );
      },
    );

    test('stops visiting hit-test regions after full cover of all earlier platform views until '
        'the next platform view, matching enableEarlyStop: false', () {
      // Single PV full cover skips later targets.
      final afterSingleCover = _CountingHitTestBox();
      expectEarlyStopParity(
        _stack([
          _pvAt(_ltwh(50, 50, 100, 100), 1),
          _targetAt(_ltwh(60, 60, 30, 30)),
          _targetAt(_ltwh(0, 0, 200, 200)),
          _at(_ltwh(60, 60, 20, 20), afterSingleCover),
        ]),
        earlyCounts: {afterSingleCover: 0},
        fullCounts: {afterSingleCover: 1},
      );

      // A later PV resets early-stop: targets before PV2 stay skipped, targets after PV2 run.
      final skippedInGroup1 = _CountingHitTestBox();
      final visitedInGroup2 = _CountingHitTestBox();
      expectEarlyStopParity(
        _stack([
          _pvAt(_ltwh(50, 50, 100, 100), 1),
          _targetAt(_ltwh(55, 55, 25, 25)),
          _targetAt(_ltwh(0, 0, 200, 200)),
          _at(_ltwh(60, 60, 20, 20), skippedInGroup1),
          _pvAt(_ltwh(50, 50, 100, 100), 2),
          _at(_ltwh(70, 70, 30, 30), visitedInGroup2),
        ]),
        earlyCounts: {skippedInGroup1: 0, visitedInGroup2: 1},
        fullCounts: {skippedInGroup1: 1, visitedInGroup2: 1},
      );

      // Covering only PV1 does not trigger early-stop while PV2 remains uncovered;
      // covering both PV1 and PV2 skips subsequent targets.
      final overPv2 = _CountingHitTestBox();
      final afterBothCovered = _CountingHitTestBox();
      expectEarlyStopParity(
        _stack([
          _pvAt(_ltwh(0, 0, 100, 100), 1),
          _pvAt(_ltwh(0, 200, 100, 100), 2),
          _targetAt(_ltwh(0, 0, 120, 120)),
          _at(_ltwh(10, 210, 40, 40), overPv2),
          _targetAt(_ltwh(0, 0, 200, 350)),
          _at(_ltwh(20, 20, 30, 30), afterBothCovered),
        ]),
        earlyCounts: {overPv2: 1, afterBothCovered: 0},
        fullCounts: {overPv2: 1, afterBothCovered: 1},
      );

      // Clipped and translated+scaled parity cases.
      expectEarlyStopParity(
        _stack([
          _pvAt(_ltwh(50, 50, 100, 100), 1),
          _at(_ltwh(25, 25, 200, 200), RenderClipRect(child: _hitTarget())),
          _at(_ltwh(60, 60, 40, 40), RenderClipRect(child: _hitTarget())),
        ]),
      );
      expectEarlyStopParity(
        _stack([
          _pvAt(_ltwh(40, 40, 100, 100), 1),
          _at(_ltwh(0, 0, 200, 200), _translated(20, 20, scaled(2, 2, _hitTarget()))),
          _targetAt(_ltwh(50, 50, 30, 30)),
        ]),
      );
    });

    test('under a fractional device pixel ratio, a scaled claim covering a mirrored platform view '
        'stops the walk early and matches enableEarlyStop: false', () {
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 1.1);
      final coveredInGroup1 = _CountingHitTestBox();
      final visitedInGroup2 = _CountingHitTestBox();

      expectEarlyStopParity(
        _stack([
          _at(
            _ltwh(100, 100, 200, 100),
            scaled(-1, 1, _platformView(1), alignment: Alignment.center),
          ),
          // Scaled by 2 from (50, 50) to (50, 50, 350, 250), covering PV1.
          _at(_ltwh(50, 50, 150, 100), scaled(2, 2, _hitTarget())),
          _at(_ltwh(120, 120, 20, 20), scaled(1, -1, coveredInGroup1, alignment: Alignment.center)),
          // Scaled by 0.5 about its center to (425, 125, 475, 175).
          _at(
            _ltwh(400, 100, 100, 100),
            scaled(0.5, 0.5, _platformView(2), alignment: Alignment.center),
          ),
          // Mirrored about center then origin -> moves right to (420, 90, 460, 130).
          _at(
            _ltwh(380, 90, 40, 40),
            scaled(-1, 1, scaled(-1, 1, _hitTarget()), alignment: Alignment.center),
          ),
          _at(_ltwh(430, 130, 10, 10), visitedInGroup2),
        ]),
        useRenderView: true,
        expected: _payloadCloseTo({
          1: [_ltrb(50, 50, 350, 250)],
          2: [_ltrb(420, 90, 460, 130), _ltrb(430, 130, 440, 140)],
        }, scale: 1.1),
        earlyCounts: {coveredInGroup1: 0, visitedInGroup2: 1},
        fullCounts: {coveredInGroup1: 1, visitedInGroup2: 1},
      );
    });

    test('clip-miss pruning and containment deduplication compare transformed bounds, not local '
        'bounds', () {
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);
      final insideShrunkClip = _CountingHitTestBox();
      final insideGrownClip = _CountingHitTestBox();
      expectEarlyStopParity(
        _stack([
          _pvAt(_ltwh(150, 150, 100, 100), 1),
          // 200x200 scaled by 0.5 -> (0, 0, 100, 100), misses PV1.
          _at(_ltwh(0, 0, 200, 200), scaled(0.5, 0.5, RenderClipRect(child: insideShrunkClip))),
          // 100x100 scaled by 2 -> (0, 0, 200, 200), overlaps PV1.
          _at(_ltwh(0, 0, 100, 100), scaled(2, 2, RenderClipRect(child: insideGrownClip))),
        ]),
        useRenderView: true,
        expected: _oneGroup(1, [_ltrb(0, 0, 200, 200)], scale: 2.0),
        earlyCounts: {insideShrunkClip: 0, insideGrownClip: 1},
        fullCounts: {insideShrunkClip: 1, insideGrownClip: 1},
      );

      // Local sizes reverse transformed containment order: 180*0.5 < 100 < 60*2 > 200*0.5.
      expect(
        regionsFor(
          _pvStack(1, [
            _at(_ltwh(20, 20, 180, 180), scaled(0.5, 0.5, _hitTarget())),
            _targetAt(_ltwh(10, 10, 100, 100)),
            _at(_ltwh(0, 0, 60, 60), scaled(2, 2, _hitTarget())),
            _at(_ltwh(5, 5, 200, 200), scaled(0.5, 0.5, _hitTarget())),
            _at(_ltwh(200, 200, 20, 40), scaled(2, 0.5, _hitTarget())),
          ]),
        ),
        _oneGroup(1, [_ltrb(0, 0, 120, 120), _ltrb(200, 200, 240, 220)], scale: 2.0),
      );
    });

    test('absorbing RenderAbsorbPointer still skips its subtree during early-stop and clip-miss, '
        'and still claims post-order over child platform views', () {
      final insideEarlyStopped = _CountingHitTestBox();
      final insideClipMissed = _CountingHitTestBox();
      expectEarlyStopParity(
        _stack([
          _pvAt(_ltwh(50, 50, 100, 100), 1),
          _targetAt(_ltwh(0, 0, 200, 200)), // full cover of PV1
          _at(
            _ltwh(50, 50, 100, 100),
            RenderAbsorbPointer(
              child: _stack([
                _pvAt(_ltwh(0, 0, 100, 100), 2),
                _at(_ltwh(10, 10, 20, 20), insideEarlyStopped),
              ]),
            ),
          ),
          _at(
            _ltwh(0, 0, 400, 400),
            _TestClipRectBox(
              clipRect: _ltwh(250, 250, 100, 100),
              child: RenderAbsorbPointer(
                child: _stack([
                  _pvAt(_ltwh(260, 260, 50, 50), 3),
                  _at(_ltwh(270, 270, 20, 20), insideClipMissed),
                ]),
              ),
            ),
          ),
        ]),
        expected: _payload({
          1: [_ltwh(0, 0, 200, 200)],
          2: [_ltwh(50, 50, 100, 100)],
          3: [_ltwh(250, 250, 100, 100)],
        }),
        earlyCounts: {insideEarlyStopped: 0, insideClipMissed: 0},
        fullCounts: {insideEarlyStopped: 0, insideClipMissed: 0},
      );
    });

    test('non-finite, perspective-folded, overflowing, and NaN claims or clips preserve parity '
        'with enableEarlyStop: false', () {
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);

      // 1. Non-finite transformed claim must not mark own bounds claimed or skip child targets.
      final Rect childRect = _ltwh(10, 10, 40, 40);
      final nonFiniteClaimContainer = RenderProxyBox(_stack([_targetAt(childRect)]));
      registerHitTestRegionVisitor(nonFiniteClaimContainer, (HitTestRegionVisitor visitor) {
        visitor(_ltrb(0, 0, 1e308, 100));
      });
      final RenderStack nonFiniteClaimRoot = _stack([
        _pvAt(_ltwh(0, 0, 200, 200), 1),
        _at(_ltwh(0, 0, 100, 100), nonFiniteClaimContainer),
      ]);
      registerHitTestRegionOutsideBoundsFilter(nonFiniteClaimRoot, () => true);
      expectEarlyStopParity(
        nonFiniteClaimRoot,
        useRenderView: true,
        expected: _oneGroup(1, [childRect], scale: 2.0),
        reason: 'non-finite transformed claim',
      );

      // 2. Non-finite paint clips (infinite edge or DPR overflow) must not prune finite children.
      for (final (String desc, Rect clipRect) in [
        ('single-axis infinite local clip', _ltrb(0, 0, double.infinity, 40)),
        ('finite local clip overflowing under DPR', _ltrb(0, 0, 1e308, 40)),
      ]) {
        final clipBox = _TestClipRectBox(
          clipRect: clipRect,
          child: _stack([_targetAt(_ltwh(10, 10, 40, 50))]),
        );
        registerHitTestRegionOutsideBoundsFilter(clipBox, () => true);
        final RenderStack root = _stack([
          _pvAt(_ltwh(0, 0, 200, 200), 1),
          _at(_ltwh(0, 0, 100, 100), clipBox),
        ]);
        registerHitTestRegionOutsideBoundsFilter(root, () => true);
        expectEarlyStopParity(
          root,
          useRenderView: true,
          expected: _oneGroup(1, [_ltrb(10, 10, 50, 40)], scale: 2.0),
          reason: desc,
        );
      }

      // 3. Overflowing descendant clip or self-bounds claim must not skip finite rescaled children.
      // Extreme scales overflow in HitTestResult.pushTransform when inverted.
      debugCheckHitTestRegions = false;
      final double huge = math.pow(2.0, 1020).toDouble();
      final double tiny = math.pow(2.0, -1020).toDouble();
      for (final (String label, RenderBox Function(RenderBox) wrap) in [
        ('non-claiming proxy box', (RenderBox c) => RenderProxyBox(c)),
        (
          'opaque self-claiming listener',
          (RenderBox c) => RenderPointerListener(behavior: HitTestBehavior.opaque, child: c),
        ),
      ]) {
        final RenderStack root = _stack([
          _pvAt(_ltwh(0, 0, 200, 200), 1),
          _at(_ltwh(0, 0, 20, 20), scaled(huge, tiny, wrap(scaled(tiny, huge, _hitTarget())))),
        ]);
        registerHitTestRegionOutsideBoundsFilter(root, () => true);
        expectEarlyStopParity(
          root,
          useRenderView: true,
          expected: _oneGroup(1, [_ltrb(0, 0, 20, 20 * tiny)], scale: 2.0),
          reason: label,
        );
      }

      // 4. NaN paint clips drop finite overlapping child targets without hiding unclipped siblings.
      debugCheckHitTestRegions = true;
      final Rect siblingRect = _ltwh(120, 10, 40, 40);
      for (final (String clipLabel, Rect clipRect) in [
        ('NaN right', _ltrb(0, 0, double.nan, 40)),
        ('NaN left', _ltrb(double.nan, 0, 40, 40)),
      ]) {
        for (final (String tLabel, Matrix4 transform) in [
          ('identity', Matrix4.identity()),
          ('rotated', Matrix4.rotationZ(math.pi / 4)),
          ('perspective', Matrix4.identity()..setEntry(3, 0, 0.01)),
        ]) {
          final clipBox = _TestClipRectBox(
            clipRect: clipRect,
            child: _stack([_targetAt(_ltwh(10, 10, 40, 40))]),
          );
          registerHitTestRegionOutsideBoundsFilter(clipBox, () => true);
          final RenderStack root = _stack([
            _pvAt(_ltwh(0, 0, 200, 200), 1),
            _at(_ltwh(0, 0, 100, 100), RenderTransform(transform: transform, child: clipBox)),
            _targetAt(siblingRect),
          ]);
          registerHitTestRegionOutsideBoundsFilter(root, () => true);
          expectEarlyStopParity(
            root,
            useRenderView: true,
            expected: _oneGroup(1, [siblingRect], scale: 2.0),
            reason: '$clipLabel ($tLabel)',
          );
        }
      }

      // 5. Perspective-folded claim crossing w = 0 must not mark own bounds claimed or skip child.
      // The synthetic visitor claims (0, 0, 200, 50) on a RenderProxyBox whose
      // hitTest only delegates to its child.
      debugCheckHitTestRegions = false;
      binding.renderView.configuration = _viewConfiguration();
      final perspective = Matrix4.identity()..setEntry(3, 0, -0.01);
      final perspectiveContainer = RenderProxyBox(_stack([_targetAt(_ltwh(0, 0, 50, 25))]));
      registerHitTestRegionVisitor(perspectiveContainer, (HitTestRegionVisitor visitor) {
        visitor(_ltwh(0, 0, 200, 50));
      });
      expectEarlyStopParity(
        _stack([
          _pvAt(_ltrb(100, 50, 400, 250), 1),
          _at(
            _ltwh(250, 100, 50, 50),
            RenderTransform(transform: perspective, child: perspectiveContainer),
          ),
        ]),
        useRenderView: true,
        expected: _oneGroup(1, [_ltrb(50, 50, 250, 150), _ltrb(250, 100, 350, 150)]),
        reason: 'perspective-folded claim',
      );
    });

    test('an unregistered hit-testable transparent platform view is skipped without skipping '
        'later platform views or overflowing the visited count', () {
      final Rect pv2Claim = _ltwh(210, 10, 40, 40);
      final Rect pv3Claim = _ltwh(410, 10, 40, 40);
      for (final (String label, Rect pv1Claim) in [
        ('full cover over PV1', _ltwh(0, 0, 100, 100)),
        ('partial claim over PV1', _ltwh(10, 10, 40, 40)),
      ]) {
        final RenderStack root = _stack([
          _at(
            _ltwh(0, 0, 100, 100),
            _HitTestableTransparentPlatformViewRenderBox(controller: FakePlatformViewController(1)),
          ),
          _targetAt(pv1Claim),
          _pvAt(_ltwh(200, 0, 100, 100), 2),
          _targetAt(pv2Claim),
          _at(
            _ltwh(400, 0, 100, 100),
            _HitTestableTransparentPlatformViewRenderBox(controller: FakePlatformViewController(3)),
          ),
          _targetAt(pv3Claim),
        ]);
        expectEarlyStopParity(
          root,
          useRenderView: true,
          expected: _payload({
            2: [pv2Claim],
          }),
          reason: label,
        );
        expect(attachedPlatformViewsFor(binding.rootPipelineOwner), hasLength(1), reason: label);
      }
    });

    test('a rotated or mirrored claim containing transformed own bounds skips child targets', () {
      final Rect siblingRect = _ltwh(300, 300, 40, 40);
      for (final (String label, Matrix4 transform, Rect expectedClaim) in [
        ('mirrored', Matrix4.diagonal3Values(-1, 1, 1), _ltrb(40, 90, 110, 160)),
        (
          'rotated',
          Matrix4.rotationZ(math.pi / 4),
          _ltrb(
            100 - 35 * math.sqrt2,
            100 - 10 * math.sqrt2,
            100 + 35 * math.sqrt2,
            100 + 60 * math.sqrt2,
          ),
        ),
      ]) {
        final childTarget = _CountingHitTestBox();
        final siblingTarget = _CountingHitTestBox();
        final container = RenderProxyBox(_stack([_at(_ltwh(10, 10, 20, 20), childTarget)]));
        registerHitTestRegionVisitor(container, (HitTestRegionVisitor visitor) {
          visitor(_ltrb(-10, -10, 60, 60));
        });
        expectEarlyStopParity(
          _pvStack(1, [
            _at(_ltwh(100, 100, 50, 50), RenderTransform(transform: transform, child: container)),
            _at(siblingRect, siblingTarget),
          ]),
          useRenderView: true,
          expected: _payloadCloseTo({
            1: [expectedClaim, siblingRect],
          }),
          earlyCounts: {childTarget: 0, siblingTarget: 1},
          fullCounts: {childTarget: 1, siblingTarget: 1},
          reason: label,
        );
      }
    });

    test('claiming container over a platform view still discovers nested platform views and their '
        'controls', () {
      final Rect containerRect = _ltwh(50, 50, 200, 200);
      final Rect postPv2Rect = _ltwh(80, 170, 50, 40);
      for (final (String label, Rect pv1Rect) in [
        ('partial cover of PV1', _ltwh(0, 0, 400, 400)),
        ('full cover of PV1', _ltwh(60, 60, 100, 100)),
      ]) {
        final prePv2Control = _CountingHitTestBox();
        final postPv2Control = _CountingHitTestBox();
        expectEarlyStopParity(
          _stack([
            _pvAt(pv1Rect, 1),
            _at(
              containerRect,
              RenderPointerListener(
                behavior: HitTestBehavior.opaque,
                child: _stack([
                  _at(_ltwh(10, 10, 40, 40), prePv2Control),
                  _pvAt(_ltwh(20, 60, 150, 120), 2),
                  _at(_ltwh(30, 120, 50, 40), postPv2Control),
                ]),
              ),
            ),
          ]),
          expected: _payload({
            1: [containerRect],
            2: [postPv2Rect],
          }),
          earlyCounts: {prePv2Control: 0, postPv2Control: 1},
          fullCounts: {prePv2Control: 1, postPv2Control: 1},
          reason: label,
        );
      }
    });

    test('post-order hit-test regions such as RenderCustomPaint.foregroundPainter still run under '
        'early-stop', () {
      // Painters count hitTest calls per pass, and extendingBox claims synthetic
      // bounds outside its RenderPointerListener hitTest.
      debugCheckHitTestRegions = false;
      // 1. Pre-order owns bounds (skipping child targets), yet post-order runs,
      // including custom post-order regions extending beyond own bounds.
      final painter1 = _CountingHitTestPainter();
      final fg1 = _CountingHitTestPainter();
      final cpChild = _CountingHitTestBox();
      final extendingChild = _CountingHitTestBox();
      final extendingBox = RenderPointerListener(
        behavior: HitTestBehavior.opaque,
        child: _stack([_at(_ltwh(10, 10, 40, 40), extendingChild)]),
      );
      registerPostOrderHitTestRegionVisitor(extendingBox, (HitTestRegionVisitor visitor) {
        visitor(_ltwh(-10, -10, 120, 120));
      });
      final RenderStack stack1 = _pvStack(1, [
        _at(
          _ltwh(50, 50, 100, 100),
          RenderCustomPaint(
            painter: painter1,
            foregroundPainter: fg1,
            child: _stack([_at(_ltwh(10, 10, 40, 40), cpChild)]),
          ),
        ),
        _at(_ltwh(200, 50, 100, 100), extendingBox),
      ]);
      layout(stack1, phase: EnginePhase.composite);
      for (final enableEarlyStop in [true, false]) {
        painter1.calls = fg1.calls = cpChild.visitCount = extendingChild.visitCount = 0;
        expect(
          computeHitTestRegions(stack1, enableEarlyStop: enableEarlyStop),
          _oneGroup(1, [_ltwh(50, 50, 100, 100), _ltwh(190, 40, 120, 120)]),
        );
        expect(painter1.calls, 1);
        expect(fg1.calls, 1);
        expect(cpChild.visitCount, enableEarlyStop ? 0 : 1);
        expect(extendingChild.visitCount, enableEarlyStop ? 0 : 1);
      }

      // 2. RenderCustomPaint(painter + foregroundPainter) wrapping PV2 over PV1
      // still discovers PV2 and claims over it via foregroundPainter.
      final painter2 = _CountingHitTestPainter();
      final fg2 = _CountingHitTestPainter();
      final beforePv2Child = _CountingHitTestBox();
      final RenderStack stack2 = _pvStack(1, [
        _at(
          _ltwh(50, 50, 200, 200),
          RenderCustomPaint(
            painter: painter2,
            foregroundPainter: fg2,
            child: _stack([
              _at(_ltwh(10, 10, 40, 40), beforePv2Child),
              _pvAt(_ltwh(20, 60, 120, 100), 2),
            ]),
          ),
        ),
      ]);
      layout(stack2, phase: EnginePhase.composite);
      for (final enableEarlyStop in [true, false]) {
        painter2.calls = fg2.calls = beforePv2Child.visitCount = 0;
        expect(
          computeHitTestRegions(stack2, enableEarlyStop: enableEarlyStop),
          _payload({
            1: [_ltwh(50, 50, 200, 200)],
            2: [_ltwh(50, 50, 200, 200)],
          }),
        );
        expect(painter2.calls, 1);
        expect(fg2.calls, 1);
        expect(beforePv2Child.visitCount, enableEarlyStop ? 0 : 1);
      }

      // 3. RenderCustomPaint(foregroundPainter) wrapping PV2 inside a claiming
      // container over PV1 still discovers PV2 and claims over PV2.
      final fg3 = _CountingHitTestPainter();
      final RenderStack stack3 = _stack([
        _pvAt(_ltwh(60, 60, 100, 100), 1),
        _at(
          _ltwh(50, 50, 200, 200),
          RenderPointerListener(
            behavior: HitTestBehavior.opaque,
            child: _stack([
              _at(
                _ltwh(20, 20, 140, 140),
                RenderCustomPaint(
                  foregroundPainter: fg3,
                  child: _stack([_pvAt(_ltwh(10, 10, 100, 100), 2)]),
                ),
              ),
            ]),
          ),
        ),
      ]);
      layout(stack3, phase: EnginePhase.composite);
      for (final enableEarlyStop in [true, false]) {
        fg3.calls = 0;
        expect(
          computeHitTestRegions(stack3, enableEarlyStop: enableEarlyStop),
          _payload({
            1: [_ltwh(50, 50, 200, 200)],
            2: [_ltwh(70, 70, 140, 140)],
          }),
        );
        expect(fg3.calls, 1);
      }
    });

    test('zero-size and clip-missed containers wrapping nested platform views match '
        'enableEarlyStop: false', () {
      // 1. Plain Size.zero container over PV1 wrapping overflowing PV2.
      final prePv2 = _CountingHitTestBox();
      final postPv2 = _CountingHitTestBox();
      final outerOverPv2 = _CountingHitTestBox();
      final Rect outerOverPv2Rect = _ltwh(60, 60, 40, 40);
      expectEarlyStopParity(
        _stack([
          _pvAt(_ltwh(0, 0, 200, 200), 1),
          _at(
            _ltwh(50, 50, 0, 0),
            _overflowBox(
              150,
              150,
              _stack([
                _at(_ltwh(0, 0, 80, 80), prePv2),
                _pvAt(_ltwh(0, 0, 120, 120), 2),
                _at(_ltwh(10, 10, 40, 40), postPv2),
              ]),
            ),
          ),
          _at(outerOverPv2Rect, outerOverPv2),
        ]),
        expected: _payload({
          1: [],
          2: [outerOverPv2Rect],
        }),
        earlyCounts: {prePv2: 0, postPv2: 0, outerOverPv2: 1},
        fullCounts: {prePv2: 1, postPv2: 1, outerOverPv2: 1},
      );

      // 2. Zero-size container with custom pre-order full cover + post-order over PV2.
      // Its synthetic visitors do not match RenderConstrainedOverflowBox.hitTest.
      debugCheckHitTestRegions = false;
      final claimingPrePv2 = _CountingHitTestBox();
      final claimingPostPv2 = _CountingHitTestBox();
      final RenderBox zeroClaimingContainer = _overflowBox(
        150,
        150,
        _stack([
          _at(_ltwh(0, 0, 80, 80), claimingPrePv2),
          _pvAt(_ltwh(0, 0, 120, 120), 2),
          _at(_ltwh(10, 10, 40, 40), claimingPostPv2),
        ]),
      );
      registerHitTestRegionVisitor(zeroClaimingContainer, (HitTestRegionVisitor visitor) {
        visitor(_ltwh(-50, -50, 200, 200));
      });
      registerPostOrderHitTestRegionVisitor(zeroClaimingContainer, (HitTestRegionVisitor visitor) {
        visitor(_ltwh(0, 0, 60, 60));
      });
      expectEarlyStopParity(
        _stack([_pvAt(_ltwh(0, 0, 200, 200), 1), _at(_ltwh(50, 50, 0, 0), zeroClaimingContainer)]),
        expected: _payload({
          1: [_ltwh(0, 0, 200, 200)],
          2: [_ltwh(50, 50, 60, 60)],
        }),
        earlyCounts: {claimingPrePv2: 0, claimingPostPv2: 0},
        fullCounts: {claimingPrePv2: 1, claimingPostPv2: 1},
      );

      // 3. Non-empty hit-clipped container missing PV1 re-checks clip-miss across
      // sibling PVs: overflowing PV2 keeps claims skipped, PV3 inside re-enables them.
      debugCheckHitTestRegions = true;
      final beforePv2 = _CountingHitTestBox();
      final betweenPv2AndPv3 = _CountingHitTestBox();
      final afterPv3 = _CountingHitTestBox();
      expectEarlyStopParity(
        _stack([
          _pvAt(_ltwh(0, 0, 100, 100), 1),
          _at(
            _ltwh(200, 200, 100, 100),
            _stack([
              _at(_ltwh(10, 10, 40, 40), beforePv2),
              _at(_ltwh(0, 0, 100, 100), _translated(200, 0, _platformView(2))),
              _at(_ltwh(10, 10, 40, 40), betweenPv2AndPv3),
              _pvAt(_ltwh(10, 10, 50, 50), 3),
              _at(_ltwh(15, 15, 30, 30), afterPv3),
            ], clipBehavior: Clip.none),
          ),
        ]),
        expected: _payload({
          1: [],
          2: [],
          3: [_ltwh(215, 215, 30, 30)],
        }),
        earlyCounts: {beforePv2: 0, betweenPv2AndPv3: 0, afterPv3: 1},
        fullCounts: {beforePv2: 1, betweenPv2AndPv3: 1, afterPv3: 1},
      );
    });

    test('mutating platform view hitTestBehavior updates early-stop discovery and cached payload', () {
      final List<Float64List?> attached = captureAttachedRegions();
      final PlatformViewRenderBox pv1 = _platformView(1);
      final PlatformViewRenderBox pv2 = _platformView(2);
      final targetOverPv2 = _CountingHitTestBox();
      final Rect pv1Cover = _ltwh(0, 0, 120, 120);
      final Rect pv2TargetRect = _ltwh(210, 10, 40, 40);
      final RenderStack stack = _stack([
        _at(_ltwh(0, 0, 100, 100), pv1),
        _targetAt(pv1Cover),
        _at(_ltwh(200, 0, 100, 100), pv2),
        _at(pv2TargetRect, targetOverPv2),
      ]);
      final PipelineOwner owner = createViewOwner(stack, onRender: (_) {});
      final view = owner.rootNode! as RenderView;

      Float64List? runFrame(int expectedVisits, Map<int, List<Rect>> expectedGroups) {
        targetOverPv2.visitCount = 0;
        compositeOwner(owner);
        final Float64List? regions = attached.last;
        expect(targetOverPv2.visitCount, expectedVisits);
        expect(regions, _payload(expectedGroups));
        targetOverPv2.visitCount = 0;
        expect(computeHitTestRegions(view, enableEarlyStop: false), equals(regions));
        expect(targetOverPv2.visitCount, 1);
        return regions;
      }

      // Frame 1: both views opaque -> full cover of PV1 still discovers PV2.
      final Float64List? frame1 = runFrame(1, {
        1: [pv1Cover],
        2: [pv2TargetRect],
      });

      // Frame 2: PV2 transparent -> full cover of PV1 prunes targetOverPv2 & allocates fresh list.
      pv2.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      final Float64List? frame2 = runFrame(0, {
        1: [pv1Cover],
      });
      expect(frame2, isNot(same(frame1)));

      // Frame 3: unchanged while PV2 is transparent -> reuses frame2 reference.
      targetOverPv2.visitCount = 0;
      compositeOwner(owner);
      expect(attached.last, same(frame2));
      expect(targetOverPv2.visitCount, 0);

      // Frame 4: PV2 opaque again -> resumes discovery and allocates fresh list.
      pv2.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      final Float64List? frame4 = runFrame(1, {
        1: [pv1Cover],
        2: [pv2TargetRect],
      });
      expect(frame4, isNot(same(frame2)));

      // Frame 5: PV1 transparent -> skips PV1 so cover box no longer early-stops before PV2.
      pv1.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      runFrame(1, {
        2: [pv2TargetRect],
      });
    });

    test('early-stop pruning counts only visible attached platform views', () {
      _setInvisiblePlatformViews(const <int>{2});

      // Visible PV1 is followed by a clip-missed subtree, a full-cover box, a
      // covered subtree, and an invisible attached PV2. Because
      // totalVisiblePlatformViews counts only visible attached platform views
      // (1), allPlatformViewsVisited() becomes true right after PV1 and prunes
      // both subtrees without descending.
      final inClippedSubtree = _CountingVisitChildrenBox(child: _hitTarget());
      final afterFullCover = _CountingVisitChildrenBox(child: _hitTarget());
      const fullCoverRect = Rect.fromLTWH(0, 0, 120, 120);
      final RenderStack singleVisibleWithInvisible = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 100, 100), _platformView(1)),
        _at(
          const Rect.fromLTWH(0, 0, 400, 400),
          _TestClipRectBox(
            clipRect: const Rect.fromLTWH(200, 200, 100, 100),
            child: inClippedSubtree,
          ),
        ),
        _at(fullCoverRect, _hitTarget()),
        _at(const Rect.fromLTWH(10, 10, 50, 50), afterFullCover),
        _at(const Rect.fromLTWH(300, 0, 100, 100), _platformView(2)),
      ]);

      layout(singleVisibleWithInvisible, phase: EnginePhase.composite);
      expect(attachedPlatformViewsFor(binding.rootPipelineOwner), hasLength(2));

      inClippedSubtree.visitChildrenCount = 0;
      afterFullCover.visitChildrenCount = 0;
      final Float64List? withEarlyStop = computeHitTestRegions(singleVisibleWithInvisible);
      expect(
        withEarlyStop,
        _payload(<int, List<Rect>>{
          1: <Rect>[fullCoverRect],
        }),
      );
      expect(inClippedSubtree.visitChildrenCount, 0);
      expect(afterFullCover.visitChildrenCount, 0);

      // With early-stop disabled, both subtrees are traversed while yielding
      // the exact same payload.
      expect(
        computeHitTestRegions(singleVisibleWithInvisible, enableEarlyStop: false),
        equals(withEarlyStop),
      );
      expect(inClippedSubtree.visitChildrenCount, 1);
      expect(afterFullCover.visitChildrenCount, 1);

      // An invisible platform view painted before a visible view must not
      // increment visitedVisiblePlatformViews and prematurely prune a later
      // visible platform view.
      const claimOverPv3 = Rect.fromLTWH(210, 210, 40, 40);
      final RenderStack invisibleBeforeTwoVisible = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(300, 0, 100, 100), _platformView(2)),
        _at(const Rect.fromLTWH(0, 0, 100, 100), _platformView(1)),
        _at(fullCoverRect, _hitTarget()),
        _at(
          const Rect.fromLTWH(0, 0, 400, 400),
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(200, 200, 100, 100), _platformView(3)),
            _at(claimOverPv3, _hitTarget()),
          ]),
        ),
      ]);

      layout(invisibleBeforeTwoVisible, phase: EnginePhase.composite);
      expect(attachedPlatformViewsFor(binding.rootPipelineOwner), hasLength(3));
      final Float64List? twoVisibleRegions = computeHitTestRegions(invisibleBeforeTwoVisible);
      expect(
        twoVisibleRegions,
        _payload(<int, List<Rect>>{
          1: <Rect>[fullCoverRect],
          3: <Rect>[claimOverPv3],
        }),
      );
      expect(
        twoVisibleRegions,
        equals(computeHitTestRegions(invisibleBeforeTwoVisible, enableEarlyStop: false)),
      );
    });

    test('explicit totalVisiblePlatformViews: 0 short-circuits without recounting when enableEarlyStop is true', () {
      var visibilityChecks = 0;
      debugIsInvisiblePlatformViewOverride = (int viewId) {
        visibilityChecks += 1;
        return viewId == 1;
      };
      addTearDown(() => debugIsInvisiblePlatformViewOverride = null);

      final countedChild = _CountingVisitChildrenBox(child: _hitTarget());
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 100, 100), _platformView(1)),
        _at(const Rect.fromLTWH(10, 10, 50, 50), countedChild),
      ]);
      layout(root, phase: EnginePhase.composite);
      expect(attachedPlatformViewsFor(binding.rootPipelineOwner), hasLength(1));

      countedChild.visitChildrenCount = 0;
      visibilityChecks = 0;
      expect(computeHitTestRegions(binding.renderView, totalVisiblePlatformViews: 0), isNull);
      expect(countedChild.visitChildrenCount, 0);
      expect(visibilityChecks, 0);

      expect(
        computeHitTestRegions(
          binding.renderView,
          enableEarlyStop: false,
          totalVisiblePlatformViews: 0,
        ),
        isNull,
      );
      expect(countedChild.visitChildrenCount, 1);
      expect(visibilityChecks, 1);
    });

    test('skips platform-view-free subtrees painted before the first platform view and on non-root subtrees', () {
      final beforePvSubtree = _CountingVisitChildrenBox(
        child: _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 200, 200), _hitTarget()),
          _at(const Rect.fromLTWH(50, 50, 100, 100), _hitTarget()),
        ]),
      );
      const overlayClaim = Rect.fromLTWH(320, 40, 60, 40);
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 300, 300), beforePvSubtree),
        _at(
          const Rect.fromLTWH(300, 0, 200, 200),
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(1)),
            _at(const Rect.fromLTWH(20, 40, 60, 40), _hitTarget()),
          ]),
        ),
      ]);

      layout(root, phase: EnginePhase.composite);

      _expectPrunedRegions(
        root,
        _payload(<int, List<Rect>>{
          1: <Rect>[overlayClaim],
        }),
        pruned: <_CountingVisitChildrenBox>[beforePvSubtree],
      );

      // Calling computeHitTestRegions directly on a non-root subtree that
      // contains no platform views returns null immediately without walking,
      // even though the pipeline owner has a platform view attached elsewhere.
      _expectPrunedRegions(
        beforePvSubtree,
        null,
        pruned: <_CountingVisitChildrenBox>[beforePvSubtree],
      );
    });

    test('excludes transparent, non-hit-testable, invisible, and unlaid-out platform views from ancestor traversal and skips subtrees after zero-size or unpainted views', () {
      _setInvisiblePlatformViews(const <int>{2});

      final transparentSubtree = _CountingVisitChildrenBox(
        child: _platformView(1, hitTestBehavior: PlatformViewHitTestBehavior.transparent),
      );
      final invisibleSubtree = _CountingVisitChildrenBox(child: _platformView(2));
      final nonHitTestableSubtree = _CountingVisitChildrenBox(
        child: _NonHitTestablePlatformViewRenderBox(6),
      );
      final unlaidOutPv = _SizeReadingPlatformViewRenderBox(
        controller: FakePlatformViewController(7),
      );
      final unlaidOutSubtree = _CountingVisitChildrenBox(
        child: _UnlaidOutChildBox(child: unlaidOutPv),
      );
      final afterZeroSizeSubtree = _CountingVisitChildrenBox(child: _hitTarget());
      final afterUnpaintedSubtree = _CountingVisitChildrenBox(child: _hitTarget());
      const claimOverPv5 = Rect.fromLTWH(320, 320, 50, 40);

      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 100, 100), transparentSubtree),
        _at(const Rect.fromLTWH(100, 0, 100, 100), invisibleSubtree),
        _at(const Rect.fromLTWH(0, 200, 100, 100), nonHitTestableSubtree),
        _at(const Rect.fromLTWH(100, 200, 100, 100), unlaidOutSubtree),
        _at(Rect.zero, _platformView(3)),
        _at(const Rect.fromLTWH(200, 0, 80, 80), afterZeroSizeSubtree),
        _at(
          const Rect.fromLTWH(0, 100, 100, 100),
          RenderOpacity(opacity: 0.0, child: _platformView(4)),
        ),
        _at(const Rect.fromLTWH(100, 100, 80, 80), afterUnpaintedSubtree),
        _at(const Rect.fromLTWH(300, 300, 100, 100), _platformView(5)),
        _at(claimOverPv5, _hitTarget()),
      ]);

      layout(root, phase: EnginePhase.composite);
      expect(unlaidOutPv.attached, isTrue);
      expect(unlaidOutPv.hasSize, isFalse);

      _expectPrunedRegions(
        root,
        _payload(<int, List<Rect>>{
          5: <Rect>[claimOverPv5],
        }),
        pruned: <_CountingVisitChildrenBox>[
          transparentSubtree,
          invisibleSubtree,
          nonHitTestableSubtree,
          unlaidOutSubtree,
          afterZeroSizeSubtree,
          afterUnpaintedSubtree,
        ],
      );
    });

    test('prunes platform-view-free subtrees between two platform views', () {
      const pv1Rect = Rect.fromLTWH(0, 0, 100, 100);
      const pv2Rect = Rect.fromLTWH(200, 0, 100, 100);
      const fullCoverRect = Rect.fromLTWH(0, 0, 120, 120);
      const partialRect = Rect.fromLTWH(10, 10, 50, 50);
      const claimOverPv2 = Rect.fromLTWH(210, 10, 40, 40);

      final cases =
          <
            ({
              String description,
              List<RenderBox> Function(_CountingVisitChildrenBox pruned) buildBetween,
              List<Rect> expectedPv1Rects,
            })
          >[
            (
              description: 'covered',
              buildBetween: (_CountingVisitChildrenBox pruned) => <RenderBox>[
                _at(fullCoverRect, _hitTarget()),
                _at(partialRect, pruned),
              ],
              expectedPv1Rects: <Rect>[fullCoverRect],
            ),
            (
              description: 'ignoring',
              buildBetween: (_CountingVisitChildrenBox pruned) => <RenderBox>[
                _at(partialRect, RenderIgnorePointer(child: pruned)),
              ],
              expectedPv1Rects: const <Rect>[],
            ),
            (
              description: 'absorbing preserves post-order claim',
              buildBetween: (_CountingVisitChildrenBox pruned) => <RenderBox>[
                _at(partialRect, RenderAbsorbPointer(child: pruned)),
              ],
              expectedPv1Rects: <Rect>[partialRect],
            ),
            (
              description: 'clip-missed',
              buildBetween: (_CountingVisitChildrenBox pruned) => <RenderBox>[
                _at(
                  const Rect.fromLTWH(0, 0, 400, 400),
                  _TestClipRectBox(
                    clipRect: const Rect.fromLTWH(200, 200, 100, 100),
                    child: pruned,
                  ),
                ),
              ],
              expectedPv1Rects: const <Rect>[],
            ),
            (
              description: 'claimed-own-bounds',
              buildBetween: (_CountingVisitChildrenBox pruned) => <RenderBox>[
                _at(
                  partialRect,
                  RenderPointerListener(behavior: HitTestBehavior.opaque, child: pruned),
                ),
              ],
              expectedPv1Rects: <Rect>[partialRect],
            ),
          ];

      for (final testCase in cases) {
        final pruned = _CountingVisitChildrenBox(child: _hitTarget());
        final RenderStack root = _stack(<RenderBox>[
          _at(pv1Rect, _platformView(1)),
          ...testCase.buildBetween(pruned),
          _at(pv2Rect, _platformView(2)),
          _at(claimOverPv2, _hitTarget()),
        ]);

        layout(root, phase: EnginePhase.composite);

        _expectPrunedRegions(
          root,
          _payload(<int, List<Rect>>{
            1: testCase.expectedPv1Rects,
            2: <Rect>[claimOverPv2],
          }),
          pruned: <_CountingVisitChildrenBox>[pruned],
          reason: testCase.description,
        );
      }
    });

    test('updates skipped subtrees after reparenting a platform view subtree and removing one of multiple platform views', () {
      final attached = <Float64List?>[];
      debugAttachHitTestRegionsToSceneOverride = (ui.Scene scene, Float64List? regions) {
        attached.add(regions);
      };
      addTearDown(() => debugAttachHitTestRegionsToSceneOverride = null);

      const pv1Rect = Rect.fromLTWH(0, 0, 100, 100);
      const claimInBranchA = Rect.fromLTWH(10, 10, 30, 30);
      const fullCoverInBranchB = Rect.fromLTWH(0, 0, 120, 120);
      const claimOverPv2 = Rect.fromLTWH(310, 10, 40, 40);

      final RenderBox pv1Box = _at(pv1Rect, _platformView(1));
      final RenderStack stackB = _stack(<RenderBox>[_at(fullCoverInBranchB, _hitTarget())]);
      final RenderStack stackA = _stack(<RenderBox>[pv1Box, _at(claimInBranchA, _hitTarget())]);
      final branchB = _CountingVisitChildrenBox(child: stackB);
      final branchA = _CountingVisitChildrenBox(child: stackA);

      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 200, 200), branchB),
        _at(const Rect.fromLTWH(0, 0, 200, 200), branchA),
        _at(const Rect.fromLTWH(300, 0, 100, 100), _platformView(2)),
        _at(claimOverPv2, _hitTarget()),
      ]);
      final PipelineOwner owner = createViewOwner(root);
      final view = owner.rootNode! as RenderView;

      // Frame 1: PV1 is in branchA, so branchB (painted before PV1) is skipped.
      branchA.visitChildrenCount = 0;
      branchB.visitChildrenCount = 0;
      compositeOwner(owner);
      final Float64List expectedFrame1 = _payload(<int, List<Rect>>{
        1: <Rect>[claimInBranchA],
        2: <Rect>[claimOverPv2],
      });
      expect(debugLastHitTestRegionsFor(owner), equals(expectedFrame1));
      expect(attached.last, equals(expectedFrame1));
      expect(branchB.visitChildrenCount, 0);
      expect(branchA.visitChildrenCount, 1);

      // Frame 2: Reparent PV1 from stackA to stackB. Now branchB is visited
      // and its full-cover target covers PV1, so PV-free branchA is skipped.
      stackA.remove(pv1Box);
      stackB.insert(_at(pv1Rect, pv1Box));
      branchA.visitChildrenCount = 0;
      branchB.visitChildrenCount = 0;
      compositeOwner(owner);
      final Float64List expectedFrame2 = _payload(<int, List<Rect>>{
        1: <Rect>[fullCoverInBranchB],
        2: <Rect>[claimOverPv2],
      });
      expect(debugLastHitTestRegionsFor(owner), equals(expectedFrame2));
      expect(attached.last, equals(expectedFrame2));
      expect(branchB.visitChildrenCount, 1);
      expect(branchA.visitChildrenCount, 0);

      // Frame 3: Remove PV1 completely while PV2 remains attached. Both
      // branchB and branchA now paint before the only remaining platform view
      // and are skipped.
      stackB.remove(pv1Box);
      branchA.visitChildrenCount = 0;
      branchB.visitChildrenCount = 0;
      layoutAndFlushRegions(owner);
      final Float64List expectedFrame3 = _payload(<int, List<Rect>>{
        2: <Rect>[claimOverPv2],
      });
      expect(debugLastHitTestRegionsFor(owner), equals(expectedFrame3));
      expect(branchB.visitChildrenCount, 0);
      expect(branchA.visitChildrenCount, 0);

      compositeOwner(owner);
      expect(attached.last, equals(expectedFrame3));
      expect(branchB.visitChildrenCount, 0);
      expect(branchA.visitChildrenCount, 0);
      expect(
        computeHitTestRegions(view),
        equals(computeHitTestRegions(view, enableEarlyStop: false)),
      );
    });

    test(
      'produces byte-identical payloads with and without early stop across complex topologies',
      () {
        _setInvisiblePlatformViews(const <int>{10});

        final topologies = <({String description, RenderBox Function() build})>[
          (
            description: 'offstage',
            build: () => _stack(<RenderBox>[
              _at(const Rect.fromLTWH(0, 0, 100, 100), RenderOffstage(child: _platformView(1))),
              _at(const Rect.fromLTWH(10, 10, 40, 40), _hitTarget()),
              _at(const Rect.fromLTWH(120, 0, 100, 100), _platformView(2)),
              _at(const Rect.fromLTWH(130, 10, 50, 50), _hitTarget()),
              _at(const Rect.fromLTWH(250, 0, 100, 100), RenderOffstage(child: _platformView(3))),
            ]),
          ),
          (
            description: 'indexedStack',
            build: () => _stack(<RenderBox>[
              _at(const Rect.fromLTWH(0, 0, 100, 100), _hitTarget()),
              _at(
                const Rect.fromLTWH(0, 0, 300, 300),
                RenderIndexedStack(
                  index: 1,
                  textDirection: TextDirection.ltr,
                  children: <RenderBox>[
                    _platformView(1),
                    _stack(<RenderBox>[
                      _at(const Rect.fromLTWH(20, 20, 150, 150), _platformView(2)),
                      _at(const Rect.fromLTWH(30, 30, 60, 40), _hitTarget()),
                    ]),
                  ],
                ),
              ),
            ]),
          ),
          (
            description: 'invisible',
            build: () => _stack(<RenderBox>[
              _at(const Rect.fromLTWH(0, 0, 100, 100), _platformView(10)),
              _at(const Rect.fromLTWH(10, 10, 40, 40), _hitTarget()),
              _at(const Rect.fromLTWH(0, 0, 100, 100), _platformView(1)),
              _at(const Rect.fromLTWH(20, 20, 30, 30), _hitTarget()),
              _at(const Rect.fromLTWH(200, 0, 100, 100), _platformView(2)),
              _at(const Rect.fromLTWH(210, 10, 50, 50), _hitTarget()),
            ]),
          ),
          (
            description: 'sharedAncestorSiblings',
            build: () => _stack(<RenderBox>[
              _at(const Rect.fromLTWH(0, 0, 100, 100), _hitTarget()),
              _at(
                const Rect.fromLTWH(0, 0, 500, 400),
                _stack(<RenderBox>[
                  _at(const Rect.fromLTWH(0, 0, 150, 150), _platformView(1)),
                  _at(
                    const Rect.fromLTWH(10, 10, 50, 50),
                    RenderAbsorbPointer(child: _hitTarget()),
                  ),
                  _at(
                    const Rect.fromLTWH(200, 0, 150, 150),
                    RenderCustomPaint(
                      foregroundPainter: const _PointHitTestPainter(Offset(75, 75)),
                      child: _platformView(2),
                    ),
                  ),
                  _at(const Rect.fromLTWH(210, 20, 40, 40), _hitTarget()),
                ]),
              ),
              _at(const Rect.fromLTWH(350, 350, 40, 40), _hitTarget()),
            ]),
          ),
          (
            description: 'zeroOpacity',
            build: () => _stack(<RenderBox>[
              _at(
                const Rect.fromLTWH(0, 0, 100, 100),
                RenderOpacity(opacity: 0.0, child: _platformView(1)),
              ),
              _at(const Rect.fromLTWH(20, 20, 40, 40), _hitTarget()),
              _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(2)),
              _at(
                const Rect.fromLTWH(10, 10, 80, 80),
                RenderOpacity(
                  opacity: 0.0,
                  child: _stack(<RenderBox>[
                    _at(const Rect.fromLTWH(0, 0, 80, 80), _platformView(3)),
                    _at(const Rect.fromLTWH(5, 5, 40, 40), _hitTarget()),
                  ]),
                ),
              ),
            ]),
          ),
          (
            description: 'transforms',
            build: () => _stack(<RenderBox>[
              _at(
                const Rect.fromLTWH(0, 0, 100, 100),
                RenderTransform(transform: Matrix4.zero(), child: _platformView(1)),
              ),
              _at(
                const Rect.fromLTWH(50, 50, 120, 120),
                RenderTransform(
                  transform: Matrix4.diagonal3Values(-1, 1, 1),
                  alignment: Alignment.center,
                  child: _platformView(2),
                ),
              ),
              _at(
                const Rect.fromLTWH(0, 0, 40, 40),
                RenderTransform(
                  transform: Matrix4.translationValues(60, 60, 0)
                    ..multiply(Matrix4.diagonal3Values(2, 1.5, 1)),
                  child: _hitTarget(),
                ),
              ),
              _at(
                const Rect.fromLTWH(250, 50, 100, 100),
                RenderTransform(
                  transform: Matrix4.diagonal3Values(0.5, 0.5, 1),
                  alignment: Alignment.center,
                  child: _platformView(3),
                ),
              ),
              _at(const Rect.fromLTWH(280, 80, 30, 30), _hitTarget()),
            ]),
          ),
        ];

        for (final topology in topologies) {
          // _PointHitTestPainter in sharedAncestorSiblings only hits its single
          // center pixel rather than its full box bounds.
          debugCheckHitTestRegions = topology.description != 'sharedAncestorSiblings';
          final RenderBox root = topology.build();
          layout(root, phase: EnginePhase.composite);
          final Float64List? withEarlyStop = computeHitTestRegions(root);
          final Float64List? withoutEarlyStop = computeHitTestRegions(root, enableEarlyStop: false);
          expect(withEarlyStop, isNotNull, reason: topology.description);
          expect(withEarlyStop, equals(withoutEarlyStop), reason: topology.description);
          _expectByteIdentical(withEarlyStop!, withoutEarlyStop!, reason: topology.description);
        }
      },
    );

    test('falls back to unpruned walk for unattached trees even with explicit totalVisiblePlatformViews', () {
      final beforePv = _CountingVisitChildrenBox(child: _hitTarget());
      const claim1 = Rect.fromLTWH(10, 10, 40, 30);
      const claim2 = Rect.fromLTWH(210, 10, 40, 30);
      final RenderStack detached = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 200, 100, 100), beforePv),
        _at(const Rect.fromLTWH(0, 0, 100, 100), _platformView(1)),
        _at(claim1, _hitTarget()),
        _at(const Rect.fromLTWH(200, 0, 100, 100), _platformView(2)),
        _at(claim2, _hitTarget()),
      ]);
      detached.layout(BoxConstraints.tight(const Size(400, 400)));
      expect(detached.owner, isNull);

      final Float64List expected = _payload(<int, List<Rect>>{
        1: <Rect>[claim1],
        2: <Rect>[claim2],
      });

      beforePv.visitChildrenCount = 0;
      expect(computeHitTestRegions(detached, totalVisiblePlatformViews: 0), equals(expected));
      expect(beforePv.visitChildrenCount, 1);

      beforePv.visitChildrenCount = 0;
      expect(computeHitTestRegions(detached, totalVisiblePlatformViews: 1), equals(expected));
      expect(beforePv.visitChildrenCount, 1);
      expect(computeHitTestRegions(detached, enableEarlyStop: false), equals(expected));
    });

    test('ignores caller totalVisiblePlatformViews when root is a non-root subtree', () {
      const claim1 = Rect.fromLTWH(10, 10, 40, 40);
      const fullCover2 = Rect.fromLTWH(0, 0, 120, 120);
      const claim3 = Rect.fromLTWH(210, 10, 40, 40);

      final RenderStack subtreeA = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 100, 100), _platformView(1)),
        _at(claim1, _hitTarget()),
      ]);
      final RenderStack subtreeB = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 100, 100), _platformView(2)),
        _at(fullCover2, _hitTarget()),
        _at(const Rect.fromLTWH(200, 0, 100, 100), _platformView(3)),
        _at(claim3, _hitTarget()),
      ]);
      final subtreeC = _CountingVisitChildrenBox(child: _hitTarget());

      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 200, 200), subtreeA),
        _at(const Rect.fromLTWH(200, 0, 400, 200), subtreeB),
        _at(const Rect.fromLTWH(0, 200, 200, 200), subtreeC),
      ]);
      layout(root, phase: EnginePhase.composite);

      expect(
        computeHitTestRegions(subtreeA, totalVisiblePlatformViews: 0),
        _payload(<int, List<Rect>>{
          1: <Rect>[claim1],
        }),
      );
      final Float64List? subtreeBRegions = computeHitTestRegions(
        subtreeB,
        totalVisiblePlatformViews: 1,
      );
      expect(subtreeBRegions, equals(computeHitTestRegions(subtreeB, enableEarlyStop: false)));
      expect(
        subtreeBRegions,
        _payload(<int, List<Rect>>{
          2: <Rect>[fullCover2],
          3: <Rect>[claim3],
        }),
      );

      subtreeC.visitChildrenCount = 0;
      expect(computeHitTestRegions(subtreeC, totalVisiblePlatformViews: 3), isNull);
      expect(subtreeC.visitChildrenCount, 0);
    });

    test(
      'returns null without walking when all attached platform views are invisible or transparent',
      () {
        _setInvisiblePlatformViews(const <int>{2});

        final mixedRoot = _CountingVisitChildrenBox(
          child: _stack(<RenderBox>[
            _at(
              const Rect.fromLTWH(0, 0, 100, 100),
              _platformView(1, hitTestBehavior: PlatformViewHitTestBehavior.transparent),
            ),
            _at(const Rect.fromLTWH(100, 0, 100, 100), _platformView(2)),
            _at(const Rect.fromLTWH(0, 0, 200, 200), _hitTarget()),
          ]),
        );
        layout(mixedRoot, phase: EnginePhase.composite);
        expect(attachedPlatformViewsFor(binding.rootPipelineOwner), hasLength(1));

        void expectNullWithoutWalking(_CountingVisitChildrenBox subtree) {
          subtree.visitChildrenCount = 0;
          expect(computeHitTestRegions(binding.renderView), isNull);
          expect(subtree.visitChildrenCount, 0);
          expect(computeHitTestRegions(subtree), isNull);
          expect(subtree.visitChildrenCount, 0);
          expect(computeHitTestRegions(subtree, enableEarlyStop: false), isNull);
          expect(subtree.visitChildrenCount, 1);
        }

        expectNullWithoutWalking(mixedRoot);

        final transparentOnlyRoot = _CountingVisitChildrenBox(
          child: _stack(<RenderBox>[
            _at(
              const Rect.fromLTWH(0, 0, 100, 100),
              _platformView(3, hitTestBehavior: PlatformViewHitTestBehavior.transparent),
            ),
            _at(const Rect.fromLTWH(0, 0, 100, 100), _hitTarget()),
          ]),
        );
        layout(transparentOnlyRoot, phase: EnginePhase.composite);
        expect(attachedPlatformViewsFor(binding.rootPipelineOwner), isEmpty);

        expectNullWithoutWalking(transparentOnlyRoot);
      },
    );

    test('skips platform-view-free subtrees after platform views with singular or non-finite transforms', () {
      // Non-finite transforms cannot be inverted safely during debug hit-test
      // checks.
      debugCheckHitTestRegions = false;
      final afterSingular = _CountingVisitChildrenBox(child: _hitTarget());
      final afterNonFinite = _CountingVisitChildrenBox(child: _hitTarget());
      const claimOverPv3 = Rect.fromLTWH(310, 10, 40, 40);

      final RenderStack root = _stack(<RenderBox>[
        _at(
          const Rect.fromLTWH(0, 0, 100, 100),
          RenderTransform(transform: Matrix4.zero(), child: _platformView(1)),
        ),
        _at(const Rect.fromLTWH(100, 0, 80, 80), afterSingular),
        _at(
          const Rect.fromLTWH(180, 0, 100, 100),
          RenderTransform(
            transform: Matrix4.translationValues(double.infinity, 0, 0),
            child: _platformView(2),
          ),
        ),
        _at(const Rect.fromLTWH(200, 100, 80, 80), afterNonFinite),
        _at(const Rect.fromLTWH(300, 0, 100, 100), _platformView(3)),
        _at(claimOverPv3, _hitTarget()),
      ]);
      layout(root);

      _expectPrunedRegions(
        root,
        _payload(<int, List<Rect>>{
          3: <Rect>[claimOverPv3],
        }),
        pruned: <_CountingVisitChildrenBox>[afterSingular, afterNonFinite],
      );
    });

    test('prunes inter-platform-view subtrees and preserves foregroundPainter and post-order claims in shared-ancestor non-root subtrees', () {
      // _PointHitTestPainter and _PostOrderRegionBox do not mirror claims in hitTest.
      debugCheckHitTestRegions = false;
      final beforePv1 = _CountingVisitChildrenBox(child: _hitTarget());
      final prunedUnderFg = _CountingVisitChildrenBox(child: _hitTarget());
      final prunedUnderPostOrder = _CountingVisitChildrenBox(child: _hitTarget());
      const fgRect = Rect.fromLTWH(10, 10, 50, 50);
      const postOrderGlobalRect = Rect.fromLTWH(70, 60, 40, 30);
      const claimOverPv2 = Rect.fromLTWH(310, 10, 40, 40);

      final RenderStack sharedContainer = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 100, 100), _platformView(1)),
        _at(
          fgRect,
          RenderCustomPaint(
            foregroundPainter: const _PointHitTestPainter(Offset(25, 25)),
            child: RenderIgnorePointer(child: prunedUnderFg),
          ),
        ),
        _at(
          const Rect.fromLTWH(200, 0, 50, 50),
          _PostOrderRegionBox(const <Rect>[
            Rect.fromLTWH(-130, 60, 40, 30),
          ], child: prunedUnderPostOrder),
        ),
        _at(const Rect.fromLTWH(300, 0, 100, 100), _platformView(2)),
        _at(claimOverPv2, _hitTarget()),
      ]);
      final RenderStack nonRootSubtree = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 200, 100, 100), beforePv1),
        _at(const Rect.fromLTWH(0, 0, 450, 200), sharedContainer),
      ]);
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(500, 0, 100, 100), _platformView(10)),
        _at(const Rect.fromLTWH(0, 0, 450, 300), nonRootSubtree),
      ]);
      layout(root, phase: EnginePhase.composite);

      _expectPrunedRegions(
        nonRootSubtree,
        _payload(<int, List<Rect>>{
          1: <Rect>[fgRect, postOrderGlobalRect],
          2: <Rect>[claimOverPv2],
        }),
        pruned: <_CountingVisitChildrenBox>[beforePv1, prunedUnderFg, prunedUnderPostOrder],
      );
    });

    test('descends into nested platform views under claiming, foregroundPainter, and '
        'hit-bounds-missed containers while pruning platform-view-free children', () {
      const containerRect = Rect.fromLTWH(50, 50, 200, 200);
      const controlOverPv2 = Rect.fromLTWH(80, 170, 50, 40);
      const outerOverOverflowPv2 = Rect.fromLTWH(390, 210, 40, 40);
      const pv3Rect = Rect.fromLTWH(600, 0, 100, 100);
      const claimOverPv3 = Rect.fromLTWH(610, 10, 40, 40);

      List<RenderBox> buildClaimingBox(List<_CountingVisitChildrenBox> pruned) {
        final prePv2 = _CountingVisitChildrenBox(child: _hitTarget());
        pruned.add(prePv2);
        return <RenderBox>[
          _at(
            containerRect,
            RenderPointerListener(
              behavior: HitTestBehavior.opaque,
              child: _stack(<RenderBox>[
                _at(const Rect.fromLTWH(10, 10, 40, 40), prePv2),
                _at(const Rect.fromLTWH(20, 60, 150, 120), _platformView(2)),
                _at(const Rect.fromLTWH(30, 120, 50, 40), _hitTarget()),
              ]),
            ),
          ),
        ];
      }

      final cases =
          <
            ({
              String description,
              Rect pv1Rect,
              List<RenderBox> Function(List<_CountingVisitChildrenBox> pruned) buildMiddle,
              List<Rect> expectedPv1Rects,
              List<Rect> expectedPv2Rects,
            })
          >[
            (
              description: 'claiming box fully covering PV1 (dialog Material case)',
              pv1Rect: const Rect.fromLTWH(60, 60, 100, 100),
              buildMiddle: buildClaimingBox,
              expectedPv1Rects: const <Rect>[containerRect],
              expectedPv2Rects: const <Rect>[controlOverPv2],
            ),
            (
              description: 'claiming box partially covering PV1 (dialog Material case)',
              pv1Rect: const Rect.fromLTWH(0, 0, 400, 400),
              buildMiddle: buildClaimingBox,
              expectedPv1Rects: const <Rect>[containerRect],
              expectedPv2Rects: const <Rect>[controlOverPv2],
            ),
            (
              description: 'RenderCustomPaint with painter and foregroundPainter over PV1',
              pv1Rect: const Rect.fromLTWH(0, 0, 400, 400),
              buildMiddle: (List<_CountingVisitChildrenBox> pruned) {
                final prePv2 = _CountingVisitChildrenBox(child: _hitTarget());
                pruned.add(prePv2);
                return <RenderBox>[
                  _at(
                    containerRect,
                    RenderCustomPaint(
                      painter: const _PointHitTestPainter(Offset(100, 100)),
                      foregroundPainter: const _PointHitTestPainter(Offset(100, 100)),
                      child: _stack(<RenderBox>[
                        _at(const Rect.fromLTWH(10, 10, 40, 40), prePv2),
                        _at(const Rect.fromLTWH(20, 60, 150, 120), _platformView(2)),
                      ]),
                    ),
                  ),
                ];
              },
              expectedPv1Rects: const <Rect>[containerRect],
              expectedPv2Rects: const <Rect>[containerRect],
            ),
            (
              description: 'hit-bounds-missed Clip.none container with overflowing PV2',
              pv1Rect: const Rect.fromLTWH(0, 0, 100, 100),
              buildMiddle: (List<_CountingVisitChildrenBox> pruned) {
                final prePv2 = _CountingVisitChildrenBox(child: _hitTarget());
                final postPv2HitClipped = _CountingVisitChildrenBox(child: _hitTarget());
                pruned
                  ..add(prePv2)
                  ..add(postPv2HitClipped);
                return <RenderBox>[
                  _at(
                    const Rect.fromLTWH(200, 200, 100, 100),
                    _stack(<RenderBox>[
                      _at(const Rect.fromLTWH(10, 10, 40, 40), prePv2),
                      _at(
                        const Rect.fromLTWH(0, 0, 100, 100),
                        RenderTransform(
                          transform: Matrix4.translationValues(180, 0, 0),
                          child: _platformView(2),
                        ),
                      ),
                      _at(const Rect.fromLTWH(10, 10, 40, 40), postPv2HitClipped),
                    ], clipBehavior: Clip.none),
                  ),
                  _at(outerOverOverflowPv2, _hitTarget()),
                ];
              },
              expectedPv1Rects: const <Rect>[],
              expectedPv2Rects: const <Rect>[outerOverOverflowPv2],
            ),
            (
              description: 'multi-widget cover before claiming container wrapping PV2',
              pv1Rect: const Rect.fromLTWH(0, 0, 400, 400),
              buildMiddle: (List<_CountingVisitChildrenBox> pruned) {
                final prePv2 = _CountingVisitChildrenBox(child: _hitTarget());
                pruned.add(prePv2);
                return <RenderBox>[
                  _at(const Rect.fromLTWH(0, 0, 400, 100), _hitTarget()),
                  _at(const Rect.fromLTWH(0, 100, 400, 300), _hitTarget()),
                  _at(
                    containerRect,
                    RenderPointerListener(
                      behavior: HitTestBehavior.opaque,
                      child: _stack(<RenderBox>[
                        // Straddles the y=100 seam between the two covering boxes.
                        _at(const Rect.fromLTWH(10, 30, 40, 40), prePv2),
                        _at(const Rect.fromLTWH(20, 60, 150, 120), _platformView(2)),
                        _at(const Rect.fromLTWH(30, 120, 50, 40), _hitTarget()),
                      ]),
                    ),
                  ),
                ];
              },
              expectedPv1Rects: const <Rect>[
                Rect.fromLTWH(0, 0, 400, 100),
                Rect.fromLTWH(0, 100, 400, 300),
              ],
              expectedPv2Rects: const <Rect>[controlOverPv2],
            ),
            (
              description: 'multi-widget cover before foregroundPainter container wrapping PV2',
              pv1Rect: const Rect.fromLTWH(0, 0, 400, 400),
              buildMiddle: (List<_CountingVisitChildrenBox> pruned) {
                final prePv2 = _CountingVisitChildrenBox(child: _hitTarget());
                pruned.add(prePv2);
                return <RenderBox>[
                  _at(const Rect.fromLTWH(0, 0, 400, 100), _hitTarget()),
                  _at(const Rect.fromLTWH(0, 100, 400, 300), _hitTarget()),
                  _at(
                    containerRect,
                    RenderCustomPaint(
                      foregroundPainter: const _NullableHitTestPainter(true),
                      child: _stack(<RenderBox>[
                        _at(const Rect.fromLTWH(10, 30, 40, 40), prePv2),
                        _at(const Rect.fromLTWH(20, 60, 150, 120), _platformView(2)),
                      ]),
                    ),
                  ),
                ];
              },
              expectedPv1Rects: const <Rect>[
                Rect.fromLTWH(0, 0, 400, 100),
                Rect.fromLTWH(0, 100, 400, 300),
              ],
              expectedPv2Rects: const <Rect>[containerRect],
            ),
            (
              description: 'partial cover before clip-missed container wrapping PV2',
              pv1Rect: const Rect.fromLTWH(0, 0, 400, 400),
              buildMiddle: (List<_CountingVisitChildrenBox> pruned) {
                final prePv2 = _CountingVisitChildrenBox(child: _hitTarget());
                pruned.add(prePv2);
                return <RenderBox>[
                  _at(const Rect.fromLTWH(0, 0, 400, 100), _hitTarget()),
                  _at(
                    const Rect.fromLTWH(0, 0, 400, 400),
                    _TestClipRectBox(
                      clipRect: const Rect.fromLTWH(0, 0, 400, 100),
                      child: _stack(<RenderBox>[
                        _at(const Rect.fromLTWH(10, 10, 40, 40), prePv2),
                        _at(const Rect.fromLTWH(80, 10, 120, 80), _platformView(2)),
                        _at(const Rect.fromLTWH(100, 20, 50, 40), _hitTarget()),
                      ]),
                    ),
                  ),
                ];
              },
              expectedPv1Rects: const <Rect>[Rect.fromLTWH(0, 0, 400, 100)],
              expectedPv2Rects: const <Rect>[Rect.fromLTWH(100, 20, 50, 40)],
            ),
          ];

      for (final testCase in cases) {
        // _PointHitTestPainter only accepts its single center pixel rather than
        // its full bounding rect.
        debugCheckHitTestRegions = !testCase.description.startsWith('RenderCustomPaint');
        final pruned = <_CountingVisitChildrenBox>[];
        final RenderStack root = _stack(<RenderBox>[
          _at(testCase.pv1Rect, _platformView(1)),
          ...testCase.buildMiddle(pruned),
          _at(pv3Rect, _platformView(3)),
          _at(claimOverPv3, _hitTarget()),
        ]);

        layout(root, phase: EnginePhase.composite);
        _expectPrunedRegions(
          root,
          _payload(<int, List<Rect>>{
            1: testCase.expectedPv1Rects,
            2: testCase.expectedPv2Rects,
            3: const <Rect>[claimOverPv3],
          }),
          pruned: pruned,
          byteIdentical: true,
          reason: testCase.description,
        );
      }
    });

    test('handles a PlatformViewRenderBox passed directly as root across attached, unlaid-out, '
        'excluded, and unattached states', () {
      _setInvisiblePlatformViews(const <int>{5});

      final PlatformViewRenderBox pv1 = _platformView(1);
      final PlatformViewRenderBox pv2 = _platformView(2);
      final unlaidOutPv = _SizeReadingPlatformViewRenderBox(
        controller: FakePlatformViewController(3),
      );
      final PlatformViewRenderBox transparentPv = _platformView(
        4,
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      );
      final PlatformViewRenderBox invisiblePv = _platformView(5);

      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 100, 100), pv1),
        _at(const Rect.fromLTWH(200, 0, 100, 100), pv2),
        _at(const Rect.fromLTWH(300, 0, 100, 100), _UnlaidOutChildBox(child: unlaidOutPv)),
        _at(const Rect.fromLTWH(400, 0, 100, 100), transparentPv),
        _at(const Rect.fromLTWH(500, 0, 100, 100), invisiblePv),
      ]);
      layout(root, phase: EnginePhase.composite);

      final Float64List expectedPv1 = _payload(<int, List<Rect>>{1: <Rect>[]});
      expect(computeHitTestRegions(pv1), equals(expectedPv1));
      expect(computeHitTestRegions(pv1, totalVisiblePlatformViews: 0), equals(expectedPv1));
      expect(computeHitTestRegions(pv1, enableEarlyStop: false), equals(expectedPv1));

      expect(computeHitTestRegions(unlaidOutPv), isNull);
      expect(computeHitTestRegions(unlaidOutPv, enableEarlyStop: false), isNull);
      expect(computeHitTestRegions(transparentPv), isNull);
      expect(computeHitTestRegions(transparentPv, enableEarlyStop: false), isNull);
      expect(computeHitTestRegions(invisiblePv), isNull);
      expect(computeHitTestRegions(invisiblePv, enableEarlyStop: false), isNull);

      final rootOwner = PipelineOwner();
      final PlatformViewRenderBox rootPv = _platformView(6);
      rootOwner.rootNode = rootPv;
      addTearDown(() {
        rootOwner.rootNode = null;
        rootPv.dispose();
        rootOwner.dispose();
      });
      rootPv.layout(BoxConstraints.tight(const Size(100, 100)));
      final Float64List expectedRootPv = _payload(<int, List<Rect>>{6: <Rect>[]});
      expect(computeHitTestRegions(rootPv), equals(expectedRootPv));
      expect(computeHitTestRegions(rootPv, enableEarlyStop: false), equals(expectedRootPv));
      expect(computeHitTestRegions(rootPv, totalVisiblePlatformViews: 0), isNull);

      final PlatformViewRenderBox detachedPv = _platformView(7);
      addTearDown(detachedPv.dispose);
      detachedPv.layout(BoxConstraints.tight(const Size(100, 100)));
      expect(detachedPv.owner, isNull);
      final Float64List expectedDetached = _payload(<int, List<Rect>>{7: <Rect>[]});
      expect(computeHitTestRegions(detachedPv), equals(expectedDetached));
      expect(computeHitTestRegions(detachedPv, enableEarlyStop: false), equals(expectedDetached));
    });

    test('claiming container that hit-tests children outside its bounds preserves overflowing '
        'claims and nested platform views', () {
      // Synthetic Expando hooks on RenderStack do not mirror claims in hitTest.
      debugCheckHitTestRegions = false;
      const containerRect = Rect.fromLTWH(50, 50, 100, 100);
      const overflowOverPv1 = Rect.fromLTWH(180, 60, 50, 40);
      const overflowOverPv2 = Rect.fromLTWH(310, 60, 40, 40);
      const pv3Rect = Rect.fromLTWH(500, 0, 100, 100);
      const claimOverPv3 = Rect.fromLTWH(510, 10, 40, 40);

      final cases =
          <
            ({
              String description,
              Rect pv1Rect,
              int expectedPrePv2Visits,
              List<Rect> expectedPv1Rects,
            })
          >[
            (
              description: 'partial cover of PV1 preserves overflowing sibling claim',
              pv1Rect: const Rect.fromLTWH(0, 0, 260, 200),
              expectedPrePv2Visits: 1,
              expectedPv1Rects: const <Rect>[containerRect, overflowOverPv1],
            ),
            (
              description: 'full cover of PV1 prunes overflowing pre-PV2 sibling',
              pv1Rect: const Rect.fromLTWH(60, 60, 80, 80),
              expectedPrePv2Visits: 0,
              expectedPv1Rects: const <Rect>[containerRect],
            ),
          ];

      for (final testCase in cases) {
        final prePv2Overflow = _CountingVisitChildrenBox(child: _hitTarget());
        final RenderStack container = _stack(<RenderBox>[
          _at(const Rect.fromLTWH(130, 10, 50, 40), prePv2Overflow),
          _at(const Rect.fromLTWH(250, 0, 100, 100), _platformView(2)),
          _at(const Rect.fromLTWH(260, 10, 40, 40), _hitTarget()),
        ], clipBehavior: Clip.none);
        registerHitTestRegionVisitor(container, (HitTestRegionVisitor visitor) {
          visitor(Offset.zero & container.size);
        });
        registerHitTestRegionOutsideBoundsFilter(container, () => true);

        final RenderStack root = _stack(<RenderBox>[
          _at(testCase.pv1Rect, _platformView(1)),
          _at(containerRect, container),
          _at(pv3Rect, _platformView(3)),
          _at(claimOverPv3, _hitTarget()),
        ]);
        layout(root, phase: EnginePhase.composite);

        prePv2Overflow.visitChildrenCount = 0;
        final Float64List? withEarlyStop = computeHitTestRegions(root);
        expect(
          withEarlyStop,
          _payload(<int, List<Rect>>{
            1: testCase.expectedPv1Rects,
            2: const <Rect>[overflowOverPv2],
            3: const <Rect>[claimOverPv3],
          }),
          reason: testCase.description,
        );
        expect(
          prePv2Overflow.visitChildrenCount,
          testCase.expectedPrePv2Visits,
          reason: testCase.description,
        );

        prePv2Overflow.visitChildrenCount = 0;
        final Float64List? withoutEarlyStop = computeHitTestRegions(root, enableEarlyStop: false);
        expect(withEarlyStop, equals(withoutEarlyStop), reason: testCase.description);
        expect(prePv2Overflow.visitChildrenCount, 1, reason: testCase.description);
      }
    });

    test(
      'isolates ancestor-set pruning across separate parent, sibling, and child PipelineOwners',
      () {
        const claimOverPv1 = Rect.fromLTWH(10, 10, 40, 40);
        const claimOverPv2 = Rect.fromLTWH(210, 10, 40, 40);

        final parentCounter = _CountingVisitChildrenBox(child: _hitTarget());
        final siblingBeforePv = _CountingVisitChildrenBox(child: _hitTarget());
        final emptySiblingCounter = _CountingVisitChildrenBox(child: _hitTarget());
        final otherBeforePv = _CountingVisitChildrenBox(child: _hitTarget());

        final PipelineOwner parentOwner = createViewOwner(
          _stack(<RenderBox>[_at(const Rect.fromLTWH(0, 0, 100, 100), parentCounter)]),
        );
        final PipelineOwner siblingOwnerWithPv = createViewOwner(
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(0, 200, 100, 100), siblingBeforePv),
            _at(const Rect.fromLTWH(0, 0, 100, 100), _platformView(1)),
            _at(claimOverPv1, _hitTarget()),
          ]),
          parent: parentOwner,
        );
        final PipelineOwner emptySiblingOwner = createViewOwner(
          _stack(<RenderBox>[_at(const Rect.fromLTWH(0, 0, 100, 100), emptySiblingCounter)]),
          parent: parentOwner,
        );
        final PipelineOwner otherOwnerWithPv = createViewOwner(
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(0, 200, 100, 100), otherBeforePv),
            _at(const Rect.fromLTWH(200, 0, 100, 100), _platformView(2)),
            _at(claimOverPv2, _hitTarget()),
          ]),
        );

        compositeOwner(parentOwner);
        compositeOwner(siblingOwnerWithPv);
        compositeOwner(emptySiblingOwner);
        compositeOwner(otherOwnerWithPv);

        parentCounter.visitChildrenCount = 0;
        siblingBeforePv.visitChildrenCount = 0;
        emptySiblingCounter.visitChildrenCount = 0;
        otherBeforePv.visitChildrenCount = 0;

        expect(computeHitTestRegions(parentOwner.rootNode!), isNull);
        expect(parentCounter.visitChildrenCount, 0);

        expect(computeHitTestRegions(emptySiblingOwner.rootNode!), isNull);
        expect(emptySiblingCounter.visitChildrenCount, 0);
        expect(computeHitTestRegions(emptySiblingCounter), isNull);
        expect(emptySiblingCounter.visitChildrenCount, 0);

        final Float64List? siblingRegions = computeHitTestRegions(siblingOwnerWithPv.rootNode!);
        expect(
          siblingRegions,
          _payload(<int, List<Rect>>{
            1: const <Rect>[claimOverPv1],
          }),
        );
        expect(siblingBeforePv.visitChildrenCount, 0);
        expect(
          computeHitTestRegions(siblingOwnerWithPv.rootNode!, enableEarlyStop: false),
          equals(siblingRegions),
        );
        expect(siblingBeforePv.visitChildrenCount, 1);

        final Float64List? otherRegions = computeHitTestRegions(otherOwnerWithPv.rootNode!);
        expect(
          otherRegions,
          _payload(<int, List<Rect>>{
            2: const <Rect>[claimOverPv2],
          }),
        );
        expect(otherBeforePv.visitChildrenCount, 0);
        expect(
          computeHitTestRegions(otherOwnerWithPv.rootNode!, enableEarlyStop: false),
          equals(otherRegions),
        );
        expect(otherBeforePv.visitChildrenCount, 1);
      },
    );

    test('updates ancestor-set pruning when an unlaid-out platform view transitions to laid out '
        'across frames', () {
      const claimOverPv1 = Rect.fromLTWH(10, 10, 40, 40);
      const fullCoverAll = Rect.fromLTWH(0, 0, 320, 120);

      final pv1 = _SizeReadingPlatformViewRenderBox(controller: FakePlatformViewController(1));
      final deferredBox = _UnlaidOutChildBox(child: pv1);
      final branch1 = _CountingVisitChildrenBox(child: deferredBox);
      final afterFullCover = _CountingVisitChildrenBox(child: _hitTarget());

      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 100, 100), branch1),
        _at(claimOverPv1, _hitTarget()),
        _at(const Rect.fromLTWH(200, 0, 100, 100), _platformView(2)),
        _at(fullCoverAll, _hitTarget()),
        _at(const Rect.fromLTWH(200, 0, 100, 100), afterFullCover),
      ]);
      final PipelineOwner owner = createViewOwner(root);
      final view = owner.rootNode! as RenderView;

      // Frame 1: PV1 is attached but unlaid out. _flushHitTestRegionsForRoot
      // counts both attached views, while ancestor-set pruning still skips
      // branch1 and prunes afterFullCover after PV2 is covered.
      branch1.visitChildrenCount = 0;
      afterFullCover.visitChildrenCount = 0;
      compositeOwner(owner);
      expect(pv1.attached, isTrue);
      expect(pv1.hasSize, isFalse);
      expect(attachedPlatformViewsFor(owner), hasLength(2));
      final Float64List expectedFrame1 = _payload(<int, List<Rect>>{
        2: const <Rect>[fullCoverAll],
      });
      expect(debugLastHitTestRegionsFor(owner), equals(expectedFrame1));
      expect(branch1.visitChildrenCount, 0);
      expect(afterFullCover.visitChildrenCount, 0);
      expect(computeHitTestRegions(view, enableEarlyStop: false), equals(expectedFrame1));
      expect(branch1.visitChildrenCount, 1);
      expect(afterFullCover.visitChildrenCount, 1);

      // Frame 2: laying out PV1 includes branch1 in the ancestor set and
      // reports both platform views while still pruning afterFullCover.
      deferredBox.layoutChild = true;
      branch1.visitChildrenCount = 0;
      afterFullCover.visitChildrenCount = 0;
      compositeOwner(owner);
      expect(pv1.hasSize, isTrue);
      final Float64List expectedFrame2 = _payload(<int, List<Rect>>{
        1: const <Rect>[claimOverPv1],
        2: const <Rect>[fullCoverAll],
      });
      expect(debugLastHitTestRegionsFor(owner), equals(expectedFrame2));
      expect(branch1.visitChildrenCount, 1);
      expect(afterFullCover.visitChildrenCount, 0);
      expect(computeHitTestRegions(view, enableEarlyStop: false), equals(expectedFrame2));
      expect(afterFullCover.visitChildrenCount, 1);
    });

    test('prunes platform-view-free subtrees around offstage and zero-opacity platform views '
        'while preserving zero-opacity sibling claims', () {
      const fullCoverPv2 = Rect.fromLTWH(190, 0, 120, 120);
      final preOffstage = _CountingVisitChildrenBox(child: _hitTarget());
      final betweenOffstageAndPv2 = _CountingVisitChildrenBox(child: _hitTarget());
      final afterOffstageFullCover = _CountingVisitChildrenBox(child: _hitTarget());

      final RenderStack offstageRoot = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 100, 100), preOffstage),
        _at(const Rect.fromLTWH(0, 0, 100, 100), RenderOffstage(child: _platformView(1))),
        _at(const Rect.fromLTWH(0, 0, 100, 100), betweenOffstageAndPv2),
        _at(const Rect.fromLTWH(200, 0, 100, 100), _platformView(2)),
        _at(fullCoverPv2, _hitTarget()),
        _at(const Rect.fromLTWH(200, 0, 100, 100), afterOffstageFullCover),
      ]);
      layout(offstageRoot, phase: EnginePhase.composite);

      _expectPrunedRegions(
        offstageRoot,
        _payload(<int, List<Rect>>{
          2: const <Rect>[fullCoverPv2],
        }),
        pruned: <_CountingVisitChildrenBox>[
          preOffstage,
          betweenOffstageAndPv2,
          afterOffstageFullCover,
        ],
      );

      // Zero-opacity subtrees containing unpainted platform views still claim
      // sibling hit targets over earlier painted platform views, and prune
      // platform-view-free siblings once all earlier painted views are covered.
      const claimBeforeUnpainted = Rect.fromLTWH(10, 10, 40, 40);
      const claimAfterUnpainted = Rect.fromLTWH(70, 70, 40, 40);
      const fullCoverAll = Rect.fromLTWH(0, 0, 520, 320);
      final prunedBeforeUnpainted = _CountingVisitChildrenBox(child: _hitTarget());
      final prunedAfterUnpainted = _CountingVisitChildrenBox(child: _hitTarget());

      final RenderStack opacityRoot = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(1)),
        _at(
          const Rect.fromLTWH(0, 0, 300, 300),
          RenderOpacity(
            opacity: 0.0,
            child: _stack(<RenderBox>[
              _at(claimBeforeUnpainted, _hitTarget()),
              _at(const Rect.fromLTWH(60, 60, 80, 80), _platformView(2)),
              _at(claimAfterUnpainted, _hitTarget()),
            ]),
          ),
        ),
        _at(const Rect.fromLTWH(400, 0, 100, 100), _platformView(3)),
        _at(fullCoverAll, _hitTarget()),
        _at(
          const Rect.fromLTWH(0, 0, 300, 300),
          RenderOpacity(
            opacity: 0.0,
            child: _stack(<RenderBox>[
              _at(const Rect.fromLTWH(10, 10, 40, 40), prunedBeforeUnpainted),
              _at(const Rect.fromLTWH(150, 150, 80, 80), _platformView(4)),
              _at(const Rect.fromLTWH(200, 200, 40, 40), prunedAfterUnpainted),
            ]),
          ),
        ),
      ]);
      layout(opacityRoot, phase: EnginePhase.composite);

      _expectPrunedRegions(
        opacityRoot,
        _payload(<int, List<Rect>>{
          1: const <Rect>[claimBeforeUnpainted, claimAfterUnpainted],
          3: const <Rect>[fullCoverAll],
        }),
        pruned: <_CountingVisitChildrenBox>[prunedBeforeUnpainted, prunedAfterUnpainted],
      );
    });

    final clippedOutWrappers = <({String description, RenderBox Function(RenderBox child) wrap})>[
      (description: 'RenderClipRect', wrap: _clippedAway),
      (
        description: 'clipped RenderViewport with visible sliver',
        wrap: (RenderBox child) => RenderViewport(
          crossAxisDirection: AxisDirection.right,
          offset: ViewportOffset.fixed(200),
          children: <RenderSliver>[
            _sliver(400, _stack(<RenderBox>[_at(const Rect.fromLTWH(0, 0, 100, 100), child)])),
          ],
        ),
      ),
      (
        description: 'NaN paint clip',
        wrap: (RenderBox child) =>
            _TestClipRectBox(clipRect: const Rect.fromLTRB(0, 0, double.nan, 40), child: child),
      ),
      (
        description: 'translated outside RenderView physical bounds',
        wrap: (RenderBox child) => _translated(1000, 0, child),
      ),
    ];

    test('skips paint-clipped, non-finite clipped, and off-screen platform views and prunes subsequent subtrees', () {
      for (final testCase in clippedOutWrappers) {
        final pvWrapper = _CountingVisitChildrenBox(child: _platformView(1));
        final trailing = _CountingVisitChildrenBox(child: _hitTarget());
        final RenderStack root = _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 200, 150), testCase.wrap(pvWrapper)),
          _at(const Rect.fromLTWH(10, 10, 100, 100), trailing),
        ], clipBehavior: Clip.none);

        layout(root, phase: EnginePhase.composite);
        expect(
          attachedPlatformViewsFor(binding.rootPipelineOwner),
          hasLength(1),
          reason: testCase.description,
        );
        expect(rootRegions(), isNull, reason: testCase.description);

        pvWrapper.visitChildrenCount = 0;
        _expectPrunedRegions(
          binding.renderView,
          null,
          pruned: <_CountingVisitChildrenBox>[trailing],
          reason: testCase.description,
        );
        // Visited once with early stop and once without, proving the clipped
        // platform view was walked rather than skipped by a sliver adaptor.
        expect(pvWrapper.visitChildrenCount, 2, reason: testCase.description);
      }
    });

    test(
      'preserves barrier early exit, group attribution, and debug verification with clipped-out, '
      'off-screen, transparent, and invisible platform views',
      () {
        _setInvisiblePlatformViews(const <int>{2});
        const pv3Rect = Rect.fromLTWH(50, 50, 100, 100);
        const barrier = Rect.fromLTWH(0, 0, 320, 220);
        final Float64List expectedCovered = _payload(<int, List<Rect>>{
          3: const <Rect>[barrier],
        });

        for (final testCase in clippedOutWrappers) {
          final transparentSubtree = _CountingVisitChildrenBox(
            child: _platformView(10, hitTestBehavior: PlatformViewHitTestBehavior.transparent),
          );
          final invisibleSubtree = _CountingVisitChildrenBox(child: _platformView(2));
          final betweenClippedAndVisible = _CountingVisitChildrenBox(child: _hitTarget());
          final afterBarrierBeforeClipped = _CountingVisitChildrenBox(child: _hitTarget());
          final afterClippedAfterBarrier = _CountingVisitChildrenBox(child: _hitTarget());
          final pv4Wrapper = _CountingVisitChildrenBox(child: _platformView(4));

          final RenderStack root = _stack(<RenderBox>[
            _at(const Rect.fromLTWH(400, 200, 50, 50), testCase.wrap(_platformView(1))),
            _at(const Rect.fromLTWH(0, 300, 80, 80), transparentSubtree),
            _at(const Rect.fromLTWH(100, 300, 80, 80), invisibleSubtree),
            _at(const Rect.fromLTWH(10, 10, 40, 40), betweenClippedAndVisible),
            _at(pv3Rect, _platformView(3)),
            _at(barrier, _hitTarget()),
            _at(const Rect.fromLTWH(60, 60, 40, 40), afterBarrierBeforeClipped),
            _at(const Rect.fromLTWH(400, 0, 200, 150), testCase.wrap(pv4Wrapper)),
            _at(const Rect.fromLTWH(70, 70, 50, 50), afterClippedAfterBarrier),
          ], clipBehavior: Clip.none);

          layout(root, phase: EnginePhase.composite);
          expect(
            attachedPlatformViewsFor(binding.rootPipelineOwner),
            hasLength(4),
            reason: testCase.description,
          );
          expect(rootRegions(), equals(expectedCovered), reason: testCase.description);

          pv4Wrapper.visitChildrenCount = 0;
          _expectPrunedRegions(
            binding.renderView,
            expectedCovered,
            pruned: <_CountingVisitChildrenBox>[
              transparentSubtree,
              invisibleSubtree,
              betweenClippedAndVisible,
              afterBarrierBeforeClipped,
              afterClippedAfterBarrier,
            ],
            byteIdentical: true,
            reason: testCase.description,
          );
          expect(pv4Wrapper.visitChildrenCount, 2, reason: testCase.description);
        }

        // A clipped-out or off-screen platform view between a partially covered
        // visible platform view and a later overlapping box starts no group, so
        // the later claim remains attributed to the visible platform view.
        const claimBefore = Rect.fromLTWH(60, 60, 30, 30);
        const claimAfter = Rect.fromLTWH(100, 100, 30, 30);
        for (final testCase in clippedOutWrappers) {
          final RenderStack attributionRoot = _stack(<RenderBox>[
            _at(pv3Rect, _platformView(3)),
            _at(claimBefore, _hitTarget()),
            _at(const Rect.fromLTWH(400, 0, 50, 50), testCase.wrap(_platformView(4))),
            _at(claimAfter, _hitTarget()),
          ], clipBehavior: Clip.none);
          expectRegionsWithParity(
            attributionRoot,
            _payload(<int, List<Rect>>{
              3: const <Rect>[claimBefore, claimAfter],
            }),
            byteIdentical: true,
            reason: testCase.description,
          );
        }
      },
    );

    test('stops visiting platform-view-free subtrees once multiple widgets collectively cover '
        'platform views', () {
      const pvRect = Rect.fromLTWH(0, 0, 400, 400);
      final cases = <({String description, List<Rect> covers, Rect trailingRect})>[
        (
          description: 'top bar + body (adjacent)',
          covers: const <Rect>[Rect.fromLTWH(0, 0, 400, 100), Rect.fromLTWH(0, 100, 400, 300)],
          trailingRect: const Rect.fromLTWH(50, 80, 100, 40),
        ),
        (
          description: 'side rail + body (overlapping)',
          covers: const <Rect>[Rect.fromLTWH(0, 0, 120, 400), Rect.fromLTWH(100, 0, 300, 400)],
          trailingRect: const Rect.fromLTWH(80, 150, 60, 60),
        ),
        (
          description: '2x2 quadrants',
          covers: const <Rect>[
            Rect.fromLTWH(0, 0, 200, 200),
            Rect.fromLTWH(200, 0, 200, 200),
            Rect.fromLTWH(0, 200, 200, 200),
            Rect.fromLTWH(200, 200, 200, 200),
          ],
          trailingRect: const Rect.fromLTWH(180, 180, 40, 40),
        ),
      ];

      for (final testCase in cases) {
        final trailing = _CountingVisitChildrenBox(child: _hitTarget());
        final RenderStack root = _stack(<RenderBox>[
          _at(pvRect, _platformView(1)),
          for (final Rect cover in testCase.covers) _at(cover, _hitTarget()),
          _at(testCase.trailingRect, trailing),
        ]);
        layout(root, phase: EnginePhase.composite);

        _expectPrunedRegions(
          root,
          _payload(<int, List<Rect>>{1: testCase.covers}),
          pruned: <_CountingVisitChildrenBox>[trailing],
          byteIdentical: true,
          reason: testCase.description,
        );
      }

      // Covering PV2 while PV1 still has an uncovered bottom half does not
      // trigger early exit until PV1's remaining half is also covered.
      const pv1TopHalf = Rect.fromLTWH(0, 0, 200, 100);
      const pv1BottomHalf = Rect.fromLTWH(0, 100, 200, 100);
      const pv2Cover = Rect.fromLTWH(250, 0, 200, 200);
      final targetOverPv1Bottom = _CountingHitTestBox();
      final trailingAfterAllCovered = _CountingVisitChildrenBox(child: _hitTarget());
      final RenderStack multiPvRoot = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(1)),
        _at(pv1TopHalf, _hitTarget()),
        _at(const Rect.fromLTWH(250, 0, 200, 200), _platformView(2)),
        _at(pv2Cover, _hitTarget()),
        _at(const Rect.fromLTWH(20, 120, 60, 40), targetOverPv1Bottom),
        _at(pv1BottomHalf, _hitTarget()),
        _at(const Rect.fromLTWH(50, 80, 60, 40), trailingAfterAllCovered),
      ]);
      layout(multiPvRoot, phase: EnginePhase.composite);

      targetOverPv1Bottom.visitCount = 0;
      _expectPrunedRegions(
        multiPvRoot,
        _payload(<int, List<Rect>>{
          1: const <Rect>[pv1TopHalf],
          2: const <Rect>[pv2Cover, pv1BottomHalf],
        }),
        pruned: <_CountingVisitChildrenBox>[trailingAfterAllCovered],
        byteIdentical: true,
        reason: 'two platform views collectively covered',
      );
      // Visited once with early stop and once without (before pv1BottomHalf
      // completes coverage of PV1).
      expect(targetOverPv1Bottom.visitCount, 2);
    });

    test('prunes subtrees clipped or bounded to already-covered portions of a platform view while '
        'preserving later barrier subsumption', () {
      const pvRect = Rect.fromLTWH(0, 0, 400, 400);
      const topBar = Rect.fromLTWH(0, 0, 400, 100);
      const bottomButton = Rect.fromLTWH(50, 200, 80, 40);
      const barrier = Rect.fromLTWH(0, 0, 800, 600);

      for (final withBarrier in <bool>[false, true]) {
        final clippedTop = _CountingVisitChildrenBox(
          child: _stack(<RenderBox>[_at(const Rect.fromLTWH(10, 10, 80, 40), _hitTarget())]),
        );
        final boundedTop = _CountingVisitChildrenBox(child: _hitTarget());
        final afterBarrier = _CountingVisitChildrenBox(child: _hitTarget());
        final RenderStack root = _stack(<RenderBox>[
          _at(pvRect, _platformView(1)),
          _at(topBar, _hitTarget()),
          _at(pvRect, _TestClipRectBox(clipRect: topBar, child: clippedTop)),
          _at(const Rect.fromLTWH(20, 10, 120, 80), RenderProxyBox(boundedTop)),
          if (withBarrier) _at(barrier, _hitTarget()),
          _at(bottomButton, withBarrier ? afterBarrier : _hitTarget()),
        ]);
        layout(root, phase: EnginePhase.composite);

        _expectPrunedRegions(
          root,
          _payload(<int, List<Rect>>{
            1: withBarrier ? const <Rect>[barrier] : const <Rect>[topBar, bottomButton],
          }),
          pruned: <_CountingVisitChildrenBox>[
            clippedTop,
            boundedTop,
            if (withBarrier) afterBarrier,
          ],
          byteIdentical: true,
          reason: withBarrier
              ? 'barrier after partial top-bar coverage'
              : 'partial top-bar coverage',
        );
      }
    });

    test('caps per-group uncovered rects conservatively at 8 and still empties them on full '
        'coverage', () {
      const pvRect = Rect.fromLTWH(0, 0, 400, 400);
      const topBar = Rect.fromLTWH(0, 0, 400, 100);
      const bottomCover = Rect.fromLTWH(0, 100, 400, 300);
      const exposedTarget = Rect.fromLTWH(320, 320, 40, 40);
      // Ten disjoint 20x20 chips strictly inside the bottom (0, 100, 400, 300)
      // strip: the first three split uncovered rects 1 -> 4 -> 7 -> 8, and the
      // remaining seven exceed the cap of 8 so splits fall back conservatively.
      final chips = <Rect>[
        const Rect.fromLTWH(20, 115, 20, 20),
        const Rect.fromLTWH(55, 140, 20, 20),
        const Rect.fromLTWH(0, 160, 20, 20),
        for (var i = 0; i < 7; i++) Rect.fromLTWH(20.0 + i * 45, 200.0 + (i % 2) * 50, 20, 20),
      ];

      // Conservative fallback keeps all chips and remaining exposed areas
      // claimable while preserving the earlier top-bar trim.
      final prunedInTopBar = _CountingVisitChildrenBox(child: _hitTarget());
      final RenderStack chippedRoot = _stack(<RenderBox>[
        _at(pvRect, _platformView(1)),
        _at(topBar, _hitTarget()),
        _at(const Rect.fromLTWH(20, 10, 80, 40), RenderProxyBox(prunedInTopBar)),
        for (final Rect chip in chips) _at(chip, _hitTarget()),
        _at(exposedTarget, _hitTarget()),
      ]);
      layout(chippedRoot, phase: EnginePhase.composite);

      _expectPrunedRegions(
        chippedRoot,
        _payload(<int, List<Rect>>{
          1: <Rect>[topBar, ...chips, exposedTarget],
        }),
        pruned: <_CountingVisitChildrenBox>[prunedInTopBar],
        byteIdentical: true,
        reason: 'conservative fallback after >8 chips',
      );

      // A subsequent rect covering all remaining uncovered rects (without
      // covering topBar) still empties uncoveredRects via unconditional 1 -> 0
      // removals and prunes trailing seam-straddling subtrees.
      final trailingSeam = _CountingVisitChildrenBox(child: _hitTarget());
      final RenderStack coveredAfterCapRoot = _stack(<RenderBox>[
        _at(pvRect, _platformView(1)),
        _at(topBar, _hitTarget()),
        for (final Rect chip in chips) _at(chip, _hitTarget()),
        _at(bottomCover, _hitTarget()),
        _at(const Rect.fromLTWH(50, 80, 60, 40), trailingSeam),
      ]);
      layout(coveredAfterCapRoot, phase: EnginePhase.composite);

      _expectPrunedRegions(
        coveredAfterCapRoot,
        _payload(<int, List<Rect>>{
          1: const <Rect>[topBar, bottomCover],
        }),
        pruned: <_CountingVisitChildrenBox>[trailingSeam],
        byteIdentical: true,
        reason: 'full remaining cover after cap',
      );
    });

    test('applies in-place trims and frees slots before splitting uncovered rects at the per-group '
        'cap', () {
      const pvRect = Rect.fromLTWH(0, 0, 400, 400);
      // Split uncovered rects 1 -> 4 -> 7 -> 8:
      //   u0=(0,0,400,40), u1=(0,60,400,100), u2=(0,40,20,60), u3=(40,40,400,60),
      //   u4=(0,160,400,400), u5=(0,100,150,120), u6=(170,100,400,120), u7=(100,120,400,160).
      const hole1 = Rect.fromLTRB(20, 40, 40, 60);
      const hole2 = Rect.fromLTRB(150, 100, 170, 120);
      const corner3 = Rect.fromLTRB(0, 120, 100, 160);
      // Pass 1 single-edge trim (1 -> 1) on u5 while already at cap 8, leaving
      // u5 = (100, 100, 150, 120).
      const trimAtCap = Rect.fromLTRB(0, 100, 100, 120);
      // Single claim that simultaneously removes u5 in Pass 1 (1 -> 0, freeing
      // a slot 8 -> 7), overlaps u1 with a 3-strip cut exceeding cap 8 (skipped
      // via continue), and splits u7 into 2 strips (7 -> 8).
      const combinedClaim = Rect.fromLTRB(80, 80, 160, 140);
      const u1Remaining = Rect.fromLTRB(10, 65, 50, 95);
      const u7RightRemaining = Rect.fromLTRB(200, 125, 240, 135);
      const u7BottomRemaining = Rect.fromLTRB(110, 145, 150, 155);

      final prunedInTrim = _CountingVisitChildrenBox(child: _hitTarget());
      final prunedInRemovedU5 = _CountingVisitChildrenBox(child: _hitTarget());
      final prunedInSplitU7 = _CountingVisitChildrenBox(child: _hitTarget());
      final RenderStack root = _stack(<RenderBox>[
        _at(pvRect, _platformView(1)),
        _at(hole1, _hitTarget()),
        _at(hole2, _hitTarget()),
        _at(corner3, _hitTarget()),
        _at(trimAtCap, _hitTarget()),
        _at(const Rect.fromLTRB(10, 102, 80, 118), RenderProxyBox(prunedInTrim)),
        _at(combinedClaim, _hitTarget()),
        _at(const Rect.fromLTRB(105, 102, 145, 118), RenderProxyBox(prunedInRemovedU5)),
        _at(const Rect.fromLTRB(105, 122, 155, 138), RenderProxyBox(prunedInSplitU7)),
        _at(u1Remaining, _hitTarget()),
        _at(u7RightRemaining, _hitTarget()),
        _at(u7BottomRemaining, _hitTarget()),
      ]);
      layout(root, phase: EnginePhase.composite);

      _expectPrunedRegions(
        root,
        _payload(<int, List<Rect>>{
          1: const <Rect>[
            hole1,
            hole2,
            corner3,
            trimAtCap,
            combinedClaim,
            u1Remaining,
            u7RightRemaining,
            u7BottomRemaining,
          ],
        }),
        pruned: <_CountingVisitChildrenBox>[prunedInTrim, prunedInRemovedU5, prunedInSplitU7],
        byteIdentical: true,
      );
    });

    test('preserves edge-touching uncovered strips across 2-strip, 3-strip, and fractional DPR '
        'subtractions', () {
      const pvRect = Rect.fromLTWH(0, 0, 400, 400);

      // 3-strip U-cut flush with left edge followed by edge-touching neighbors
      // (zero-overlap along y=100 and y=250) must leave the adjacent strip intact.
      const uCut = Rect.fromLTRB(0, 100, 120, 250);
      const topTouch = Rect.fromLTRB(0, 0, 400, 100);
      const bottomRightTouch = Rect.fromLTRB(120, 250, 400, 400);
      const rightStripTarget = Rect.fromLTRB(120, 100, 160, 140);
      const bottomLeftTarget = Rect.fromLTRB(0, 250, 40, 290);
      final prunedInUCut = _CountingVisitChildrenBox(child: _hitTarget());
      final RenderStack uCutRoot = _stack(<RenderBox>[
        _at(pvRect, _platformView(1)),
        _at(uCut, _hitTarget()),
        _at(const Rect.fromLTRB(10, 120, 110, 230), RenderProxyBox(prunedInUCut)),
        _at(topTouch, _hitTarget()),
        _at(bottomRightTouch, _hitTarget()),
        _at(rightStripTarget, _hitTarget()),
        _at(bottomLeftTarget, _hitTarget()),
      ]);
      layout(uCutRoot, phase: EnginePhase.composite);
      _expectPrunedRegions(
        uCutRoot,
        _payload(<int, List<Rect>>{
          1: const <Rect>[uCut, topTouch, bottomRightTouch, rightStripTarget, bottomLeftTarget],
        }),
        pruned: <_CountingVisitChildrenBox>[prunedInUCut],
        byteIdentical: true,
        reason: '3-strip U-cut and edge-touching neighbors',
      );

      // Horizontal and vertical bisecting bands (1 -> 2 -> 4 corners), then
      // covering all four corners triggers full-cover early exit.
      const hBand = Rect.fromLTRB(0, 150, 400, 250);
      const vBand = Rect.fromLTRB(150, 0, 250, 400);
      const corners = <Rect>[
        Rect.fromLTRB(0, 0, 150, 150),
        Rect.fromLTRB(250, 0, 400, 150),
        Rect.fromLTRB(0, 250, 150, 400),
        Rect.fromLTRB(250, 250, 400, 400),
      ];
      final prunedInHBand = _CountingVisitChildrenBox(child: _hitTarget());
      final prunedInVBand = _CountingVisitChildrenBox(child: _hitTarget());
      final trailingCross = _CountingVisitChildrenBox(child: _hitTarget());
      final RenderStack crossRoot = _stack(<RenderBox>[
        _at(pvRect, _platformView(1)),
        _at(hBand, _hitTarget()),
        _at(vBand, _hitTarget()),
        _at(const Rect.fromLTRB(20, 160, 100, 240), RenderProxyBox(prunedInHBand)),
        _at(const Rect.fromLTRB(160, 20, 240, 100), RenderProxyBox(prunedInVBand)),
        for (final Rect corner in corners) _at(corner, _hitTarget()),
        _at(const Rect.fromLTRB(100, 100, 300, 300), trailingCross),
      ]);
      layout(crossRoot, phase: EnginePhase.composite);
      _expectPrunedRegions(
        crossRoot,
        _payload(<int, List<Rect>>{
          1: <Rect>[hBand, vBand, ...corners],
        }),
        pruned: <_CountingVisitChildrenBox>[prunedInHBand, prunedInVBand, trailingCross],
        byteIdentical: true,
        reason: '2-strip bisecting cross',
      );

      // Dyadic fractional DPR (1.25): exact seam triggers full-cover early exit.
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 1.25);
      final trailingDyadic = _CountingVisitChildrenBox(child: _hitTarget());
      final RenderStack dyadicRoot = _stack(<RenderBox>[
        _at(pvRect, _platformView(1)),
        _at(const Rect.fromLTWH(0, 0, 400, 100), _hitTarget()),
        _at(const Rect.fromLTWH(0, 100, 400, 300), _hitTarget()),
        _at(const Rect.fromLTWH(50, 80, 100, 320), trailingDyadic),
      ]);
      layout(dyadicRoot, phase: EnginePhase.composite);
      _expectPrunedRegions(
        binding.renderView,
        _payload(<int, List<Rect>>{
          1: const <Rect>[Rect.fromLTRB(0, 0, 500, 125), Rect.fromLTRB(0, 125, 500, 500)],
        }),
        pruned: <_CountingVisitChildrenBox>[trailingDyadic],
        byteIdentical: true,
        reason: 'fractional DPR 1.25 multi-widget cover',
      );

      // Non-dyadic fractional DPR (1.15): 1.15 * 100 + 1.15 * 200 rounds 1 ULP
      // below 1.15 * 300; subtraction stays valid, prunes interior seam boxes,
      // and maintains byte-identical parity with enableEarlyStop: false.
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 1.15);
      final prunedSeamNonDyadic = _CountingVisitChildrenBox(child: _hitTarget());
      final RenderStack nonDyadicRoot = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(1)),
        _at(const Rect.fromLTWH(0, 0, 300, 100), _hitTarget()),
        _at(const Rect.fromLTWH(0, 100, 300, 200), _hitTarget()),
        _at(const Rect.fromLTWH(50, 80, 100, 40), RenderProxyBox(prunedSeamNonDyadic)),
      ]);
      layout(nonDyadicRoot, phase: EnginePhase.composite);
      prunedSeamNonDyadic.visitChildrenCount = 0;
      final Float64List? withEarlyStop = computeHitTestRegions(binding.renderView);
      expect(
        withEarlyStop,
        _payloadCloseTo(<int, List<Rect>>{
          1: const <Rect>[Rect.fromLTWH(0, 0, 300, 100), Rect.fromLTWH(0, 100, 300, 200)],
        }, scale: 1.15),
      );
      expect(prunedSeamNonDyadic.visitChildrenCount, 0);
      final Float64List? withoutEarlyStop = computeHitTestRegions(
        binding.renderView,
        enableEarlyStop: false,
      );
      _expectByteIdentical(withEarlyStop!, withoutEarlyStop!, reason: 'fractional DPR 1.15 parity');
      expect(prunedSeamNonDyadic.visitChildrenCount, 1);
    });

    test('post-order AbsorbPointer and foregroundPainter claims complete multi-widget coverage '
        'and trigger early exit', () {
      const pv1Rect = Rect.fromLTWH(0, 0, 400, 400);
      const topBar = Rect.fromLTWH(0, 0, 400, 100);
      const bottomPostOrder = Rect.fromLTWH(0, 100, 400, 300);

      final claimers =
          <({String description, bool absorbsChildren, RenderBox Function(RenderBox child) wrap})>[
            (
              description: 'RenderAbsorbPointer',
              absorbsChildren: true,
              wrap: (RenderBox child) => RenderAbsorbPointer(child: child),
            ),
            (
              description: 'RenderCustomPaint.foregroundPainter',
              absorbsChildren: false,
              wrap: (RenderBox child) => RenderCustomPaint(
                foregroundPainter: const _NullableHitTestPainter(true),
                child: child,
              ),
            ),
          ];

      for (final claimer in claimers) {
        // Post-order claim completes coverage of earlier PV1.
        final _CountingVisitChildrenBox? absorbedChild = claimer.absorbsChildren
            ? _CountingVisitChildrenBox(child: _hitTarget())
            : null;
        final trailingSingle = _CountingVisitChildrenBox(child: _hitTarget());
        final RenderBox singleInner =
            absorbedChild ??
            _stack(<RenderBox>[_at(const Rect.fromLTWH(20, 20, 60, 60), _hitTarget())]);
        final RenderStack singleRoot = _stack(<RenderBox>[
          _at(pv1Rect, _platformView(1)),
          _at(topBar, _hitTarget()),
          _at(bottomPostOrder, claimer.wrap(singleInner)),
          _at(const Rect.fromLTWH(50, 80, 100, 40), trailingSingle),
        ]);
        layout(singleRoot, phase: EnginePhase.composite);

        _expectPrunedRegions(
          singleRoot,
          _payload(<int, List<Rect>>{
            1: const <Rect>[topBar, bottomPostOrder],
          }),
          pruned: <_CountingVisitChildrenBox>[?absorbedChild, trailingSingle],
          byteIdentical: true,
          reason: '${claimer.description} single PV',
        );

        // Post-order claim wraps nested PV2 and empties both PV1 and PV2.
        final trailingNested = _CountingVisitChildrenBox(child: _hitTarget());
        final RenderStack nestedRoot = _stack(<RenderBox>[
          _at(pv1Rect, _platformView(1)),
          _at(topBar, _hitTarget()),
          _at(
            bottomPostOrder,
            claimer.wrap(
              _stack(<RenderBox>[_at(const Rect.fromLTWH(20, 20, 120, 100), _platformView(2))]),
            ),
          ),
          _at(const Rect.fromLTWH(50, 80, 100, 40), trailingNested),
        ]);
        layout(nestedRoot, phase: EnginePhase.composite);

        _expectPrunedRegions(
          nestedRoot,
          _payload(<int, List<Rect>>{
            1: const <Rect>[topBar],
            2: const <Rect>[bottomPostOrder],
          }),
          pruned: <_CountingVisitChildrenBox>[trailingNested],
          byteIdentical: true,
          reason: '${claimer.description} nested PV2',
        );
      }
    });

    test('continues tracking and pruning uncovered strips on later platform views after an earlier '
        'group is empty', () {
      const pv1Cover = Rect.fromLTWH(0, 0, 200, 200);
      const pv2TopHalf = Rect.fromLTWH(250, 0, 200, 100);
      const pv2BottomHalf = Rect.fromLTWH(250, 100, 200, 100);
      final prunedInPv2Top = _CountingVisitChildrenBox(child: _hitTarget());
      final targetOverPv2Bottom = _CountingHitTestBox();
      final trailingAfterAll = _CountingVisitChildrenBox(child: _hitTarget());

      final RenderStack root = _stack(<RenderBox>[
        _at(pv1Cover, _platformView(1)),
        _at(pv1Cover, _hitTarget()),
        _at(const Rect.fromLTWH(250, 0, 200, 200), _platformView(2)),
        _at(pv2TopHalf, _hitTarget()),
        _at(const Rect.fromLTWH(270, 20, 80, 40), RenderProxyBox(prunedInPv2Top)),
        _at(const Rect.fromLTWH(270, 120, 60, 40), targetOverPv2Bottom),
        _at(pv2BottomHalf, _hitTarget()),
        _at(const Rect.fromLTWH(280, 80, 60, 40), trailingAfterAll),
      ]);
      layout(root, phase: EnginePhase.composite);

      targetOverPv2Bottom.visitCount = 0;
      _expectPrunedRegions(
        root,
        _payload(<int, List<Rect>>{
          1: const <Rect>[pv1Cover],
          2: const <Rect>[pv2TopHalf, pv2BottomHalf],
        }),
        pruned: <_CountingVisitChildrenBox>[prunedInPv2Top, trailingAfterAll],
        byteIdentical: true,
      );
      expect(targetOverPv2Bottom.visitCount, 2);
    });
  });

  group('debugCheckHitTestRegions', () {
    List<FlutterErrorDetails> captureFrameErrors(VoidCallback runFrame) {
      final errors = <FlutterErrorDetails>[];
      final VoidCallback? previousOnErrors = binding.onErrors;
      binding.onErrors = () {
        errors.addAll(binding.takeAllFlutterErrorDetails());
      };
      try {
        runFrame();
      } finally {
        binding.onErrors = previousOnErrors;
      }
      return errors;
    }

    ({Float64List? regions, List<FlutterErrorDetails> errors}) captureRegions(
      Float64List? Function() runFrame,
    ) {
      Float64List? regions;
      final List<FlutterErrorDetails> errors = captureFrameErrors(() {
        regions = runFrame();
      });
      return (regions: regions, errors: errors);
    }

    List<String> errorSummaries(List<FlutterErrorDetails> errors) {
      return <String>[
        for (final FlutterErrorDetails e in errors) e.exceptionAsString().split('\n').first,
      ];
    }

    test('debugAssertAllRenderVarsUnset throws when debugCheckHitTestRegions is left enabled', () {
      debugEnableHitTestRegionsOnAllPlatforms = false;
      expect(
        () => debugAssertAllRenderVarsUnset(
          'debugCheckHitTestRegions set',
          debugCheckIntrinsicSizesOverride: debugCheckIntrinsicSizes,
        ),
        throwsFlutterError,
      );

      debugCheckHitTestRegions = false;
      expect(
        debugAssertAllRenderVarsUnset(
          'all render vars unset',
          debugCheckIntrinsicSizesOverride: debugCheckIntrinsicSizes,
        ),
        isTrue,
      );
    });

    test('reports an under-claim once per frame naming the topmost hit entry, and reports nothing when disabled', () {
      final unclaimedBox = _UnclaimedOpaqueHitBox();
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(1)),
        _at(const Rect.fromLTWH(0, 0, 200, 200), RenderProxyBox(unclaimedBox)),
      ]);

      final (
        regions: Float64List? payloadWithCheck,
        errors: List<FlutterErrorDetails> firstFrameErrors,
      ) = captureRegions(
        () => regionsFor(root),
      );
      expect(payloadWithCheck, _payload(<int, List<Rect>>{1: <Rect>[]}));
      expect(firstFrameErrors, hasLength(1));
      expect(firstFrameErrors.single.toString(), contains(describeIdentity(unclaimedBox)));

      final List<FlutterErrorDetails> secondFrameErrors = captureFrameErrors(regionsAfterFrame);
      expect(secondFrameErrors, hasLength(1));
      expect(secondFrameErrors.single.toString(), contains(describeIdentity(unclaimedBox)));

      debugCheckHitTestRegions = false;
      final (
        regions: Float64List? payloadWithoutCheck,
        errors: List<FlutterErrorDetails> disabledErrors,
      ) = captureRegions(
        regionsAfterFrame,
      );
      expect(disabledErrors, isEmpty);
      expect(payloadWithoutCheck, equals(payloadWithCheck));
    });

    test('reports an over-claim once per frame naming the claiming render object, and reports nothing when disabled', () {
      const overclaimedRect = Rect.fromLTWH(20, 30, 100, 80);
      final overclaimingBox = _OverclaimingHitBox();
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(1)),
        _at(overclaimedRect, RenderProxyBox(overclaimingBox)),
      ]);

      final (
        regions: Float64List? payloadWithCheck,
        errors: List<FlutterErrorDetails> firstFrameErrors,
      ) = captureRegions(
        () => regionsFor(root),
      );
      expect(
        payloadWithCheck,
        _payload(<int, List<Rect>>{
          1: <Rect>[overclaimedRect],
        }),
      );
      expect(firstFrameErrors, hasLength(1));
      expect(firstFrameErrors.single.toString(), contains(describeIdentity(overclaimingBox)));

      final List<FlutterErrorDetails> secondFrameErrors = captureFrameErrors(regionsAfterFrame);
      expect(secondFrameErrors, hasLength(1));
      expect(secondFrameErrors.single.toString(), contains(describeIdentity(overclaimingBox)));

      debugCheckHitTestRegions = false;
      final (
        regions: Float64List? payloadWithoutCheck,
        errors: List<FlutterErrorDetails> disabledErrors,
      ) = captureRegions(
        regionsAfterFrame,
      );
      expect(disabledErrors, isEmpty);
      expect(payloadWithoutCheck, equals(payloadWithCheck));
    });

    test('reports nothing for matching opaque, translucent and stacked platform view layouts across device pixel ratios', () {
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);
      const opaqueOverPv1 = Rect.fromLTWH(20, 30, 80, 60);
      const translucentOverPv1 = Rect.fromLTWH(120, 30, 80, 60);
      const pv2Rect = Rect.fromLTWH(220, 200, 150, 150);
      const opaqueOverPv2 = Rect.fromLTWH(240, 220, 50, 40);

      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
        _at(opaqueOverPv1, _hitTarget()),
        _at(translucentOverPv1, _hitTarget(behavior: HitTestBehavior.translucent)),
        _at(pv2Rect, _platformView(2)),
        _at(opaqueOverPv2, _hitTarget()),
      ]);

      final (:Float64List? regions, :List<FlutterErrorDetails> errors) = captureRegions(
        () => regionsFor(root),
      );
      expect(errors, isEmpty);
      expect(
        regions,
        _payload(<int, List<Rect>>{
          1: <Rect>[opaqueOverPv1],
          2: <Rect>[opaqueOverPv2],
        }, scale: 2.0),
      );
    });

    // A fractional device pixel ratio maps sample points from physical pixels
    // back to logical ones without landing on whole pixels.
    for (final devicePixelRatio in <double>[1.0, 1.5]) {
      test(
        'reports simultaneous over-claims and under-claims once per distinct render object per frame, including across intermediate and translucent platform views, at device pixel ratio $devicePixelRatio',
        () {
          binding.renderView.configuration = _viewConfiguration(devicePixelRatio: devicePixelRatio);
          final overclaimingAboveBoth = _OverclaimingHitBox();
          final unclaimedAboveBoth = _UnclaimedOpaqueHitBox();
          final shiftedBox = _RegionHitTestBox(
            const <Rect>[Rect.fromLTWH(60, 0, 60, 60)],
            claimedRegions: const <Rect>[Rect.fromLTWH(0, 0, 60, 60)],
          );
          final PlatformViewRenderBox translucentPv = _platformView(
            3,
            hitTestBehavior: PlatformViewHitTestBehavior.translucent,
          );
          final overclaimingOverTranslucentPv = _OverclaimingHitBox();
          final RenderStack root = _stack(<RenderBox>[
            _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(1)),
            _at(const Rect.fromLTWH(40, 40, 120, 120), _platformView(2)),
            _at(const Rect.fromLTWH(50, 50, 80, 80), overclaimingAboveBoth),
            _at(const Rect.fromLTWH(130, 130, 80, 80), unclaimedAboveBoth),
            _at(const Rect.fromLTWH(20, 220, 120, 60), shiftedBox),
            _at(const Rect.fromLTWH(320, 0, 80, 80), translucentPv),
            _at(const Rect.fromLTWH(330, 10, 60, 60), overclaimingOverTranslucentPv),
          ]);

          final List<FlutterErrorDetails> errors = captureFrameErrors(() => regionsFor(root));
          expect(
            errorSummaries(errors),
            unorderedMatches(<Matcher>[
              allOf(contains('over-claim'), contains(describeIdentity(overclaimingAboveBoth))),
              allOf(contains('over-claim'), contains(describeIdentity(shiftedBox))),
              allOf(
                contains('over-claim'),
                contains(describeIdentity(overclaimingOverTranslucentPv)),
              ),
              allOf(contains('under-claim'), contains(describeIdentity(unclaimedAboveBoth))),
              allOf(contains('under-claim'), contains(describeIdentity(shiftedBox))),
            ]),
          );
        },
      );
    }

    test('does not false-positive when a group 1 barrier center is covered by a later platform view, and resumes reporting after toggling or reattaching', () {
      const barrier = Rect.fromLTWH(0, 0, 300, 300);
      final RenderBox pv1 = _at(barrier, _platformView(1));
      final RenderBox barrierBox = _at(barrier, _hitTarget());
      // Covers both (0.5, 0.5) = (150, 150) and (0.25, 0.25) = (75, 75) of barrier.
      final RenderBox pv2 = _at(const Rect.fromLTWH(70, 70, 160, 160), _platformView(2));
      final RenderStack root = _stack(<RenderBox>[pv1, barrierBox, pv2]);
      expect(captureFrameErrors(() => regionsFor(root)), isEmpty);

      final unclaimed = _UnclaimedOpaqueHitBox();
      root
        ..remove(pv1)
        ..remove(barrierBox)
        ..remove(pv2)
        ..add(_at(const Rect.fromLTWH(10, 10, 80, 80), unclaimed));
      expect(captureFrameErrors(regionsAfterFrame), isEmpty);

      debugCheckHitTestRegions = false;
      root.insert(_at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(4)));
      final Float64List? uncheckedPayload = regionsAfterFrame();
      expect(uncheckedPayload, isNotNull);

      debugCheckHitTestRegions = true;
      final (regions: Float64List? checkedPayload, :List<FlutterErrorDetails> errors) =
          captureRegions(regionsAfterFrame);
      expect(checkedPayload, equals(uncheckedPayload));
      expect(errors, hasLength(1));
      expect(errors.single.toString(), contains(describeIdentity(unclaimed)));
    });

    test('reports nothing for opaque ancestors and earlier absorbers under translucent or ignored platform views, while catching unclaimed absorbers painted above them', () {
      // 1. Opaque ancestor wrapping a translucent platform view (with an
      // absorbing RenderAbsorbPointer painted *below* it) and an ignored
      // platform view, plus an invisible platform view painted over a visible
      // one: neither the opaque ancestor, the absorber below, nor the invisible
      // platform view is a Flutter target claiming over a visible platform view,
      // so zero errors are reported.
      _setInvisiblePlatformViews(const <int>{4});
      final RenderBox validRoot = RenderPointerListener(
        behavior: HitTestBehavior.opaque,
        child: _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 100, 100), RenderAbsorbPointer(child: _hitTarget())),
          _at(
            const Rect.fromLTWH(0, 0, 200, 200),
            _platformView(1, hitTestBehavior: PlatformViewHitTestBehavior.translucent),
          ),
          _at(const Rect.fromLTWH(20, 20, 80, 80), _platformView(4)),
          _at(const Rect.fromLTWH(220, 0, 200, 200), RenderIgnorePointer(child: _platformView(2))),
        ]),
      );
      final (regions: Float64List? validPayload, errors: List<FlutterErrorDetails> validErrors) =
          captureRegions(() => regionsFor(validRoot));
      expect(validErrors, isEmpty);
      expect(validPayload, _payload(<int, List<Rect>>{1: <Rect>[], 2: <Rect>[]}));

      // 2. An unclaimed absorbing box painted *above* a translucent platform
      // view inside an opaque ancestor still reports an under-claim.
      final RenderStack innerStack = _stack(<RenderBox>[
        _at(
          const Rect.fromLTWH(0, 0, 200, 200),
          _platformView(3, hitTestBehavior: PlatformViewHitTestBehavior.translucent),
        ),
        _at(const Rect.fromLTWH(20, 20, 80, 80), _UnclaimedAbsorbPointer(child: _hitTarget())),
      ]);
      final RenderBox underclaimedRoot = RenderPointerListener(
        behavior: HitTestBehavior.opaque,
        child: innerStack,
      );
      final List<FlutterErrorDetails> underclaimErrors = captureFrameErrors(() {
        regionsFor(underclaimedRoot);
      });
      expect(underclaimErrors, hasLength(1));
      expect(underclaimErrors.single.toString(), contains(describeIdentity(innerStack)));
    });

    test('verifies ancestor RenderCustomPaint foreground and background painters over ignored platform views', () {
      const foregroundRect = Rect.fromLTWH(0, 0, 100, 100);
      const backgroundRect = Rect.fromLTWH(120, 0, 100, 100);
      const unclaimedRect = Rect.fromLTWH(240, 0, 100, 100);
      final foregroundPaint = RenderCustomPaint(
        foregroundPainter: _CountingHitTestPainter(),
        child: RenderIgnorePointer(child: _platformView(1)),
      );
      final backgroundPaint = RenderCustomPaint(
        painter: _CountingHitTestPainter(),
        child: RenderIgnorePointer(child: _platformView(2)),
      );
      final unclaimedPaint = RenderCustomPaint(
        foregroundPainter: _CountingHitTestPainter(),
        child: RenderIgnorePointer(child: _platformView(3)),
      );
      registerPostOrderHitTestRegionVisitor(unclaimedPaint, (HitTestRegionVisitor visitor) {});
      final RenderStack root = _stack(<RenderBox>[
        _at(foregroundRect, foregroundPaint),
        _at(backgroundRect, backgroundPaint),
        _at(unclaimedRect, unclaimedPaint),
      ]);

      final (:Float64List? regions, :List<FlutterErrorDetails> errors) = captureRegions(
        () => regionsFor(root),
      );
      expect(
        regions,
        _payload(<int, List<Rect>>{
          1: <Rect>[foregroundRect],
          2: <Rect>[],
          3: <Rect>[],
        }),
      );
      expect(
        errorSummaries(errors),
        unorderedMatches(<Matcher>[
          allOf(contains('under-claim'), contains(describeIdentity(unclaimedPaint))),
        ]),
      );
    });

    test('verifies opaque and translucent children inside a non-opaque RenderMouseRegion', () {
      const opaqueRect = Rect.fromLTWH(20, 20, 60, 60);
      const absorbedRect = Rect.fromLTWH(20, 100, 60, 60);
      const nestedAbsorbedRect = Rect.fromLTWH(100, 100, 60, 60);
      final unclaimed = _UnclaimedOpaqueHitBox();
      final unclaimedAbsorber = _UnclaimedAbsorbPointer(child: _hitTarget());
      final unclaimedAbsorberRegion = RenderMouseRegion(opaque: false, child: unclaimedAbsorber);
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(1)),
        _at(opaqueRect, RenderMouseRegion(opaque: false, child: _hitTarget())),
        _at(
          const Rect.fromLTWH(100, 20, 60, 60),
          RenderMouseRegion(
            opaque: false,
            child: _hitTarget(behavior: HitTestBehavior.translucent),
          ),
        ),
        _at(
          const Rect.fromLTWH(180, 20, 60, 60),
          RenderMouseRegion(opaque: false, child: unclaimed),
        ),
        _at(
          absorbedRect,
          RenderMouseRegion(opaque: false, child: RenderAbsorbPointer(child: _hitTarget())),
        ),
        _at(
          nestedAbsorbedRect,
          RenderMouseRegion(
            opaque: false,
            child: RenderMouseRegion(
              opaque: false,
              child: RenderAbsorbPointer(child: _hitTarget()),
            ),
          ),
        ),
        _at(const Rect.fromLTWH(180, 100, 60, 60), unclaimedAbsorberRegion),
      ]);

      final (:Float64List? regions, :List<FlutterErrorDetails> errors) = captureRegions(
        () => regionsFor(root),
      );
      expect(
        regions,
        _payload(<int, List<Rect>>{
          1: <Rect>[opaqueRect, absorbedRect, nestedAbsorbedRect],
        }),
      );
      expect(
        errorSummaries(errors),
        unorderedMatches(<Matcher>[
          allOf(contains('under-claim'), contains(describeIdentity(unclaimed))),
          allOf(
            contains('under-claim'),
            anyOf(
              contains(describeIdentity(unclaimedAbsorber)),
              contains(describeIdentity(unclaimedAbsorberRegion)),
            ),
          ),
        ]),
      );
    });

    test('verifies non-opaque RenderMouseRegion siblings and foreground-painter ancestors over ignored platform views', () {
      const absorbedRect = Rect.fromLTWH(10, 10, 50, 50);
      const paddedOuterRect = Rect.fromLTWH(130, 10, 70, 70);
      const paddedInnerRect = Rect.fromLTWH(145, 25, 40, 40);
      const transformedOuterRect = Rect.fromLTWH(210, 10, 70, 70);
      const transformedInnerRect = Rect.fromLTWH(225, 20, 35, 35);
      const ancestorFgRect = Rect.fromLTWH(0, 180, 100, 100);
      const unclaimedAncestorFgRect = Rect.fromLTWH(120, 180, 100, 100);

      final unclaimedAbsorber = _UnclaimedAbsorbPointer(child: _hitTarget());
      final unclaimedAbsorberRegion = RenderMouseRegion(opaque: false, child: unclaimedAbsorber);
      final unclaimedForegroundPaint = RenderCustomPaint(
        foregroundPainter: _CountingHitTestPainter(),
        child: RenderIgnorePointer(child: _platformView(3)),
      );
      registerPostOrderHitTestRegionVisitor(
        unclaimedForegroundPaint,
        (HitTestRegionVisitor visitor) {},
      );

      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 300, 160), RenderIgnorePointer(child: _platformView(1))),
        _at(
          absorbedRect,
          RenderMouseRegion(opaque: false, child: RenderAbsorbPointer(child: _hitTarget())),
        ),
        // Empty non-opaque RenderMouseRegion adds itself to hit-test path
        // while rootBox.hitTest returns false.
        _at(const Rect.fromLTWH(70, 10, 50, 50), RenderMouseRegion(opaque: false)),
        // Padded absorber: padding outside inner box misses while inner box claims.
        _at(
          paddedOuterRect,
          RenderMouseRegion(
            opaque: false,
            child: RenderPadding(
              padding: const EdgeInsets.all(15),
              child: RenderAbsorbPointer(child: _hitTarget()),
            ),
          ),
        ),
        // Transformed absorber positioned strictly inside the mouse region bounds.
        _at(
          transformedOuterRect,
          RenderMouseRegion(
            opaque: false,
            child: RenderPositionedBox(
              alignment: Alignment.topLeft,
              child: RenderTransform(
                transform: Matrix4.translationValues(15, 10, 0),
                child: RenderConstrainedBox(
                  additionalConstraints: const BoxConstraints.tightFor(width: 35, height: 35),
                  child: RenderAbsorbPointer(child: _hitTarget()),
                ),
              ),
            ),
          ),
        ),
        _at(const Rect.fromLTWH(10, 90, 50, 50), unclaimedAbsorberRegion),
        // Non-opaque RenderMouseRegion wrapping an ancestor RenderCustomPaint
        // with a hitting foregroundPainter over an ignored platform view.
        _at(
          ancestorFgRect,
          RenderMouseRegion(
            opaque: false,
            child: RenderCustomPaint(
              foregroundPainter: _CountingHitTestPainter(),
              child: RenderIgnorePointer(child: _platformView(2)),
            ),
          ),
        ),
        _at(
          unclaimedAncestorFgRect,
          RenderMouseRegion(opaque: false, child: unclaimedForegroundPaint),
        ),
      ]);

      final (:Float64List? regions, :List<FlutterErrorDetails> errors) = captureRegions(
        () => regionsFor(root),
      );
      expect(
        regions,
        _payload(<int, List<Rect>>{
          1: <Rect>[absorbedRect, paddedInnerRect, transformedInnerRect],
          2: <Rect>[ancestorFgRect],
          3: <Rect>[],
        }),
      );
      expect(
        errorSummaries(errors),
        unorderedMatches(<Matcher>[
          allOf(
            contains('under-claim'),
            anyOf(
              contains(describeIdentity(unclaimedAbsorber)),
              contains(describeIdentity(unclaimedAbsorberRegion)),
            ),
          ),
          allOf(contains('under-claim'), contains(describeIdentity(unclaimedForegroundPaint))),
        ]),
      );
    });

    test('verifies ancestor RenderCustomPaint null hitTest, combined background and non-hitting foreground painters, and foregroundPainter toggles', () {
      const toggledRect = Rect.fromLTWH(0, 120, 100, 100);
      final toggledPaint = RenderCustomPaint(
        painter: const _NullableHitTestPainter(true),
        child: RenderIgnorePointer(child: _platformView(5)),
      );
      final RenderStack root = _stack(<RenderBox>[
        // foregroundPainter returning null must behave as false.
        _at(
          const Rect.fromLTWH(0, 0, 80, 80),
          RenderCustomPaint(
            foregroundPainter: const _NullableHitTestPainter(null),
            child: RenderIgnorePointer(child: _platformView(1)),
          ),
        ),
        // background painter returning null behaves as true behind the platform view.
        _at(
          const Rect.fromLTWH(90, 0, 80, 80),
          RenderCustomPaint(
            painter: const _NullableHitTestPainter(null),
            child: RenderIgnorePointer(child: _platformView(2)),
          ),
        ),
        // Hitting background painter + explicitly false foregroundPainter.
        _at(
          const Rect.fromLTWH(180, 0, 80, 80),
          RenderCustomPaint(
            painter: const _NullableHitTestPainter(true),
            foregroundPainter: const _NullableHitTestPainter(false),
            child: RenderIgnorePointer(child: _platformView(3)),
          ),
        ),
        // Hitting background painter + null-returning foregroundPainter.
        _at(
          const Rect.fromLTWH(270, 0, 80, 80),
          RenderCustomPaint(
            painter: const _NullableHitTestPainter(true),
            foregroundPainter: const _NullableHitTestPainter(null),
            child: RenderIgnorePointer(child: _platformView(4)),
          ),
        ),
        _at(toggledRect, toggledPaint),
      ]);

      final steps = <(CustomPainter? painter, bool claims)>[
        (null, false),
        (const _NullableHitTestPainter(true), true),
        (const _NullableHitTestPainter(false), false),
        (const _NullableHitTestPainter(null), false),
        (const _NullableHitTestPainter(true), true),
        (null, false),
      ];

      for (var i = 0; i < steps.length; i++) {
        final (CustomPainter? painter, bool claims) = steps[i];
        toggledPaint.foregroundPainter = painter;
        final (:Float64List? regions, :List<FlutterErrorDetails> errors) = captureRegions(
          () => i == 0 ? regionsFor(root) : regionsAfterFrame(),
        );
        expect(errors, isEmpty, reason: 'step $i');
        expect(
          regions,
          _payload(<int, List<Rect>>{
            1: <Rect>[],
            2: <Rect>[],
            3: <Rect>[],
            4: <Rect>[],
            5: <Rect>[if (claims) toggledRect],
          }),
          reason: 'step $i',
        );
      }
    });

    test('verifies absorbing RenderAbsorbPointer under an ancestor non-opaque RenderMouseRegion', () {
      const directRect = Rect.fromLTWH(0, 0, 80, 80);
      const ignoredPvRect = Rect.fromLTWH(90, 0, 80, 80);
      const stackedPvRect = Rect.fromLTWH(180, 0, 100, 100);
      const stackedAbsorberLocal = Rect.fromLTWH(15, 15, 60, 60);
      final Rect stackedAbsorberGlobal = stackedAbsorberLocal.shift(stackedPvRect.topLeft);
      const behindSiblingRect = Rect.fromLTWH(0, 110, 80, 80);
      const unclaimedDirectRect = Rect.fromLTWH(90, 110, 80, 80);
      const unclaimedStackedRect = Rect.fromLTWH(180, 110, 100, 100);

      final unclaimedDirectAbsorber = _UnclaimedAbsorbPointer(child: _platformView(5));
      final unclaimedDirectRegion = RenderMouseRegion(
        opaque: false,
        child: unclaimedDirectAbsorber,
      );
      final unclaimedStackedAbsorber = _UnclaimedAbsorbPointer(child: _hitTarget());
      final RenderStack unclaimedInnerStack = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 100, 100), _platformView(6)),
        _at(stackedAbsorberLocal, unclaimedStackedAbsorber),
      ]);
      final unclaimedStackedRegion = RenderMouseRegion(opaque: false, child: unclaimedInnerStack);

      final RenderStack root = _stack(<RenderBox>[
        // Direct ancestor RenderMouseRegion(opaque: false) -> RenderAbsorbPointer -> PV.
        _at(
          directRect,
          RenderMouseRegion(opaque: false, child: RenderAbsorbPointer(child: _platformView(1))),
        ),
        // Same with ignored PV underneath the absorber.
        _at(
          ignoredPvRect,
          RenderMouseRegion(
            opaque: false,
            child: RenderAbsorbPointer(child: RenderIgnorePointer(child: _platformView(2))),
          ),
        ),
        // Ancestor RenderMouseRegion(opaque: false) wrapping a Stack with PV and absorber sibling.
        _at(
          stackedPvRect,
          RenderMouseRegion(
            opaque: false,
            child: _stack(<RenderBox>[
              _at(const Rect.fromLTWH(0, 0, 100, 100), _platformView(3)),
              _at(stackedAbsorberLocal, RenderAbsorbPointer(child: _hitTarget())),
            ]),
          ),
        ),
        // Opaque sibling painted behind the ancestor non-opaque RenderMouseRegion.
        _at(behindSiblingRect, _hitTarget()),
        _at(
          behindSiblingRect,
          RenderMouseRegion(opaque: false, child: RenderAbsorbPointer(child: _platformView(4))),
        ),
        // Unclaimed variants must report under-claims.
        _at(unclaimedDirectRect, unclaimedDirectRegion),
        _at(unclaimedStackedRect, unclaimedStackedRegion),
        // Absorber painted *below* an ignored PV (and non-absorbing ancestor)
        // inside a non-opaque RenderMouseRegion must NOT claim or report errors.
        _at(
          const Rect.fromLTWH(0, 220, 80, 80),
          RenderMouseRegion(
            opaque: false,
            child: RenderAbsorbPointer(
              absorbing: false,
              child: _stack(<RenderBox>[
                _at(const Rect.fromLTWH(0, 0, 80, 80), RenderAbsorbPointer(child: _hitTarget())),
                _at(
                  const Rect.fromLTWH(0, 0, 80, 80),
                  RenderIgnorePointer(child: _platformView(7)),
                ),
              ]),
            ),
          ),
        ),
      ]);

      final (:Float64List? regions, :List<FlutterErrorDetails> errors) = captureRegions(
        () => regionsFor(root),
      );
      expect(
        regions,
        _payload(<int, List<Rect>>{
          1: <Rect>[directRect],
          2: <Rect>[ignoredPvRect],
          3: <Rect>[stackedAbsorberGlobal],
          4: <Rect>[behindSiblingRect],
          5: <Rect>[],
          6: <Rect>[],
          7: <Rect>[],
        }),
      );
      expect(
        errorSummaries(errors),
        unorderedMatches(<Matcher>[
          allOf(
            contains('under-claim'),
            anyOf(
              contains(describeIdentity(unclaimedDirectAbsorber)),
              contains(describeIdentity(unclaimedDirectRegion)),
            ),
          ),
          allOf(
            contains('under-claim'),
            anyOf(
              contains(describeIdentity(unclaimedStackedAbsorber)),
              contains(describeIdentity(unclaimedInnerStack)),
              contains(describeIdentity(unclaimedStackedRegion)),
            ),
          ),
        ]),
      );
    });

    test('does not descend into translucent or empty non-opaque mouse regions in primary hit paths over ignored platform views', () {
      final overclaimerOverTranslucent = _OverclaimingHitBox();
      final RenderBox opaqueAncestorRoot = RenderPointerListener(
        behavior: HitTestBehavior.opaque,
        child: _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 100, 100), RenderIgnorePointer(child: _platformView(1))),
          _at(
            const Rect.fromLTWH(0, 0, 100, 100),
            _hitTarget(behavior: HitTestBehavior.translucent),
          ),
          _at(const Rect.fromLTWH(110, 0, 100, 100), RenderIgnorePointer(child: _platformView(2))),
          _at(const Rect.fromLTWH(110, 0, 100, 100), RenderMouseRegion(opaque: false)),
          _at(const Rect.fromLTWH(220, 0, 100, 100), RenderIgnorePointer(child: _platformView(3))),
          _at(
            const Rect.fromLTWH(220, 0, 100, 100),
            _hitTarget(behavior: HitTestBehavior.translucent),
          ),
          _at(const Rect.fromLTWH(230, 10, 80, 80), overclaimerOverTranslucent),
        ]),
      );
      final List<FlutterErrorDetails> opaqueErrors = captureFrameErrors(
        () => regionsFor(opaqueAncestorRoot),
      );
      expect(
        errorSummaries(opaqueErrors),
        unorderedMatches(<Matcher>[
          allOf(contains('over-claim'), contains(describeIdentity(overclaimerOverTranslucent))),
        ]),
      );

      final RenderStack earlierAbsorberRoot = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 100, 100), RenderAbsorbPointer(child: _hitTarget())),
        _at(const Rect.fromLTWH(0, 0, 100, 100), RenderIgnorePointer(child: _platformView(4))),
        _at(const Rect.fromLTWH(0, 0, 100, 100), _hitTarget(behavior: HitTestBehavior.translucent)),
      ]);
      expect(captureFrameErrors(() => regionsFor(earlierAbsorberRoot)), isEmpty);
    });

    test('does not false-positive in clipped or rotated corners of platform views over an opaque ancestor, while still catching corner over-claims', () {
      final cornerOverclaimer = _OverclaimingHitBox();
      final RenderBox root = RenderPointerListener(
        behavior: HitTestBehavior.opaque,
        child: _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 100, 100), RenderClipOval(child: _platformView(1))),
          _at(
            const Rect.fromLTWH(120, 0, 100, 100),
            RenderPhysicalShape(
              clipper: ShapeBorderClipper(
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              clipBehavior: Clip.antiAlias,
              color: const Color(0xFFFFFFFF),
              child: _platformView(2),
            ),
          ),
          _at(
            const Rect.fromLTWH(260, 20, 100, 100),
            RenderTransform(
              alignment: Alignment.center,
              transform: Matrix4.rotationZ(math.pi / 4),
              child: _platformView(3),
            ),
          ),
          // Over-claiming solely in the clipped-out top-left corner of pv(1)'s oval.
          _at(const Rect.fromLTWH(0, 0, 10, 10), cornerOverclaimer),
        ]),
      );

      final List<FlutterErrorDetails> errors = captureFrameErrors(() => regionsFor(root));
      expect(
        errorSummaries(errors),
        unorderedMatches(<Matcher>[
          allOf(contains('over-claim'), contains(describeIdentity(cornerOverclaimer))),
        ]),
      );
    });

    test('skips over-claim samples shadowed by excluded opaque platform views painted above, without masking exposed or lower-view over-claims', () {
      _setInvisiblePlatformViews(const <int>{10, 11, 12});
      const shadowedRect = Rect.fromLTWH(0, 0, 100, 100);
      final partiallyShadowedOverclaimer = _OverclaimingHitBox();
      final aboveLowerExcludedOverclaimer = _OverclaimingHitBox();
      final RenderStack root = _stack(<RenderBox>[
        // Legitimately claimed target fully shadowed by an excluded PV above it.
        _at(shadowedRect, _platformView(1)),
        _at(shadowedRect, _hitTarget()),
        _at(shadowedRect, _platformView(10)),
        // Over-claimer whose center is shadowed by an excluded PV above it,
        // leaving the right edge exposed.
        _at(const Rect.fromLTWH(120, 0, 100, 100), _platformView(2)),
        _at(const Rect.fromLTWH(120, 0, 100, 100), partiallyShadowedOverclaimer),
        _at(const Rect.fromLTWH(120, 0, 60, 100), _platformView(11)),
        // Excluded PV painted *below* an ignored PV must not mask an over-claim above it.
        _at(const Rect.fromLTWH(240, 0, 100, 100), _platformView(12)),
        _at(const Rect.fromLTWH(240, 0, 100, 100), RenderIgnorePointer(child: _platformView(3))),
        _at(const Rect.fromLTWH(240, 0, 100, 100), aboveLowerExcludedOverclaimer),
      ]);

      final List<FlutterErrorDetails> errors = captureFrameErrors(() => regionsFor(root));
      expect(
        errorSummaries(errors),
        unorderedMatches(<Matcher>[
          allOf(contains('over-claim'), contains(describeIdentity(partiallyShadowedOverclaimer))),
          allOf(contains('over-claim'), contains(describeIdentity(aboveLowerExcludedOverclaimer))),
        ]),
      );
    });

    test('reports over-claims without throwing on 1.0-unit overlaps crossing zero', () {
      for (final Axis axis in Axis.values) {
        final overclaimer = _OverclaimingHitBox();
        final RenderBox transformedOverclaimer =
            RenderTransform(
                transform: axis == Axis.horizontal
                    ? Matrix4.translationValues(-0.5, 0.0, 0.0)
                    : Matrix4.translationValues(0.0, -0.5, 0.0),
                child: axis == Axis.horizontal
                    ? _sized(1.2, 10.0, overclaimer)
                    : _sized(10.0, 1.2, overclaimer),
              )
              ..parentData = (StackParentData()
                ..left = 4.0
                ..top = 4.0);
        final RenderBox root = RenderTransform(
          transform: Matrix4.translationValues(-4.0, -4.0, 0.0),
          child: _stack(<RenderBox>[
            _at(
              const Rect.fromLTWH(4.0, 4.0, 10.0, 10.0),
              RenderTransform(
                transform: axis == Axis.horizontal
                    ? Matrix4.translationValues(-0.3, 0.0, 0.0)
                    : Matrix4.translationValues(0.0, -0.3, 0.0),
                child: _platformView(1),
              ),
            ),
            transformedOverclaimer,
          ]),
        );

        final (:Float64List? regions, :List<FlutterErrorDetails> errors) = captureRegions(
          () => regionsFor(root),
        );
        expect(
          regions,
          axis == Axis.horizontal
              ? _payload(<int, List<Rect>>{
                  1: const <Rect>[Rect.fromLTRB(-0.5, 0.0, 0.7, 10.0)],
                })
              : _payload(<int, List<Rect>>{
                  1: const <Rect>[Rect.fromLTRB(0.0, -0.5, 10.0, 0.7)],
                }),
          reason: 'axis: $axis',
        );
        expect(
          errorSummaries(errors),
          unorderedMatches(<Matcher>[
            allOf(contains('over-claim'), contains(describeIdentity(overclaimer))),
          ]),
          reason: 'axis: $axis',
        );
      }
    });

    test('verifies custom child-blocking RenderBox nodes registered with registerHitTestRegionChildrenFilter', () {
      const claimingAddsRect = Rect.fromLTWH(0, 0, 80, 80);
      const claimingOmitsRect = Rect.fromLTWH(90, 0, 80, 80);
      final unclaimedAdds = _CustomChildBlockingBox(
        absorbs: true,
        claimsPostOrder: false,
        child: _platformView(3),
      );
      final unclaimedOmits = _CustomChildBlockingBox(
        absorbs: true,
        claimsPostOrder: false,
        addsToResult: false,
        child: _platformView(4),
      );
      final unclaimedOmitsWrapper = RenderProxyBox(unclaimedOmits);
      final unclaimedAboveIgnorer = _UnclaimedAbsorbPointer(
        child: _CustomChildBlockingBox(
          absorbs: false,
          claimsPostOrder: false,
          child: _platformView(7),
        ),
      );
      final unclaimedAboveWrapper = RenderProxyBox(unclaimedAboveIgnorer);
      final unclaimedSibling = _UnclaimedAbsorbPointer(child: _hitTarget());
      final RenderStack unclaimedSiblingStack = _stack(<RenderBox>[
        _at(
          const Rect.fromLTWH(0, 0, 80, 80),
          _CustomChildBlockingBox(absorbs: false, claimsPostOrder: false, child: _platformView(8)),
        ),
        _at(const Rect.fromLTWH(0, 0, 80, 80), unclaimedSibling),
      ]);

      final RenderBox root = RenderPointerListener(
        behavior: HitTestBehavior.opaque,
        child: _stack(<RenderBox>[
          // Valid custom child-blocking absorbers (adding and omitting self from result.path).
          _at(
            claimingAddsRect,
            _CustomChildBlockingBox(absorbs: true, claimsPostOrder: true, child: _platformView(1)),
          ),
          _at(
            claimingOmitsRect,
            _CustomChildBlockingBox(
              absorbs: true,
              claimsPostOrder: true,
              addsToResult: false,
              child: _platformView(2),
            ),
          ),
          // Unclaimed custom child-blocking absorbers (adding and omitting self from result.path).
          _at(const Rect.fromLTWH(180, 0, 80, 80), unclaimedAdds),
          _at(const Rect.fromLTWH(270, 0, 80, 80), unclaimedOmitsWrapper),
          // Custom child-blocking ignorers inside an opaque ancestor.
          _at(
            const Rect.fromLTWH(0, 100, 80, 80),
            _CustomChildBlockingBox(
              absorbs: false,
              claimsPostOrder: false,
              child: _platformView(5),
            ),
          ),
          // Custom ignorer above an absorber prevents pointer events from reaching the absorber.
          _at(
            const Rect.fromLTWH(90, 100, 80, 80),
            _CustomChildBlockingBox(
              absorbs: false,
              claimsPostOrder: false,
              child: RenderAbsorbPointer(child: _platformView(6)),
            ),
          ),
          // Custom ignorer below an unclaimed absorber must not mask the outer absorber.
          _at(const Rect.fromLTWH(180, 100, 80, 80), unclaimedAboveWrapper),
          // Custom ignorer must not mask an unclaimed absorber painted above it.
          _at(const Rect.fromLTWH(270, 100, 80, 80), unclaimedSiblingStack),
        ]),
      );

      final (:Float64List? regions, :List<FlutterErrorDetails> errors) = captureRegions(
        () => regionsFor(root),
      );
      expect(
        regions,
        _payload(<int, List<Rect>>{
          1: <Rect>[claimingAddsRect],
          2: <Rect>[claimingOmitsRect],
          3: <Rect>[],
          4: <Rect>[],
          5: <Rect>[],
          6: <Rect>[],
          7: <Rect>[],
          8: <Rect>[],
        }),
      );
      expect(
        errorSummaries(errors),
        unorderedMatches(<Matcher>[
          allOf(contains('under-claim'), contains(describeIdentity(unclaimedAdds))),
          allOf(
            contains('under-claim'),
            anyOf(
              contains(describeIdentity(unclaimedOmits)),
              contains(describeIdentity(unclaimedOmitsWrapper)),
            ),
          ),
          allOf(
            contains('under-claim'),
            anyOf(
              contains(describeIdentity(unclaimedAboveIgnorer)),
              contains(describeIdentity(unclaimedAboveWrapper)),
            ),
          ),
          allOf(
            contains('under-claim'),
            anyOf(
              contains(describeIdentity(unclaimedSibling)),
              contains(describeIdentity(unclaimedSiblingStack)),
            ),
          ),
        ]),
      );
    });

    test('verifies sliver branches in RenderViewport and 3D-rotated descendants', () {
      RenderViewport lastIsTopViewport(List<RenderSliver> children) => RenderViewport(
        crossAxisDirection: AxisDirection.right,
        offset: ViewportOffset.zero(),
        paintOrder: SliverPaintOrder.lastIsTop,
        children: children,
      );

      // Overflowing absorber in a sliver branch painted over an opaque earlier sliver.
      final RenderViewport overflowingViewport = lastIsTopViewport(<RenderSliver>[
        _OverlappingSliver(child: _sized(200, 100, _hitTarget())),
        _sliver(
          100,
          RenderPositionedBox(
            alignment: Alignment.topLeft,
            child: _sized(
              100,
              100,
              _stack(clipBehavior: Clip.none, <RenderBox>[
                _at(
                  const Rect.fromLTWH(0, 0, 200, 100),
                  RenderAbsorbPointer(child: _platformView(1)),
                ),
              ]),
            ),
          ),
        ),
      ]);

      // Later RenderSliver siblings overlapping an ignored platform view in RenderViewport.
      final RenderViewport claimingAbsorberViewport = lastIsTopViewport(<RenderSliver>[
        _OverlappingSliver(child: RenderIgnorePointer(child: _sized(100, 100, _platformView(2)))),
        RenderSliverToBoxAdapter(child: RenderAbsorbPointer(child: _sized(100, 100, _hitTarget()))),
      ]);
      final unclaimedSliverAbsorber = _UnclaimedAbsorbPointer(
        child: _sized(100, 100, _hitTarget()),
      );
      final unclaimedAbsorberSliver = RenderSliverToBoxAdapter(child: unclaimedSliverAbsorber);
      final RenderViewport unclaimedAbsorberViewport = lastIsTopViewport(<RenderSliver>[
        _OverlappingSliver(child: RenderIgnorePointer(child: _sized(100, 100, _platformView(3)))),
        unclaimedAbsorberSliver,
      ]);
      final RenderViewport claimingBoxViewport = lastIsTopViewport(<RenderSliver>[
        _OverlappingSliver(child: RenderIgnorePointer(child: _sized(100, 100, _platformView(4)))),
        _sliver(100, _hitTarget()),
      ]);
      final unclaimedSliverBox = _UnclaimedOpaqueHitBox();
      final RenderViewport unclaimedBoxViewport = lastIsTopViewport(<RenderSliver>[
        _OverlappingSliver(child: RenderIgnorePointer(child: _sized(100, 100, _platformView(5)))),
        _sliver(100, unclaimedSliverBox),
      ]);

      // 3D rotationY(pi/3) under a non-RenderBox intermediate wrapper.
      final rotatedHost = _OpaqueNonBoxHost(
        child: _NonBoxPassthrough(
          child: RenderTransform(
            transform: Matrix4.rotationY(math.pi / 3),
            child: RenderPositionedBox(
              alignment: Alignment.topLeft,
              child: _sized(
                100,
                100,
                RenderAbsorbPointer(child: _overflowBox(200, 100, _platformView(6))),
              ),
            ),
          ),
        ),
      );

      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 200, 100), overflowingViewport),
        _at(
          const Rect.fromLTWH(0, 120, 100, 100),
          RenderMouseRegion(opaque: false, child: claimingAbsorberViewport),
        ),
        _at(
          const Rect.fromLTWH(120, 120, 100, 100),
          RenderMouseRegion(opaque: false, child: unclaimedAbsorberViewport),
        ),
        _at(const Rect.fromLTWH(240, 120, 100, 100), claimingBoxViewport),
        _at(const Rect.fromLTWH(360, 120, 100, 100), unclaimedBoxViewport),
        _at(const Rect.fromLTWH(0, 240, 200, 100), rotatedHost),
      ]);

      final (:Float64List? regions, :List<FlutterErrorDetails> errors) = captureRegions(
        () => regionsFor(root),
      );
      expect(
        regions,
        _payloadCloseTo(<int, List<Rect>>{
          1: const <Rect>[Rect.fromLTWH(0, 0, 100, 100)],
          2: const <Rect>[Rect.fromLTWH(0, 120, 100, 100)],
          3: const <Rect>[],
          4: const <Rect>[Rect.fromLTWH(240, 120, 100, 100)],
          5: const <Rect>[],
          6: const <Rect>[Rect.fromLTWH(0, 240, 50, 100)],
        }),
      );
      expect(
        errorSummaries(errors),
        unorderedMatches(<Matcher>[
          allOf(
            contains('under-claim'),
            anyOf(
              contains(describeIdentity(unclaimedSliverAbsorber)),
              contains(describeIdentity(unclaimedAbsorberSliver)),
              contains(describeIdentity(unclaimedAbsorberViewport)),
            ),
          ),
          allOf(contains('under-claim'), contains(describeIdentity(unclaimedSliverBox))),
        ]),
      );
    });

    test('probes deep hit-test chains in linear time without regressing translucent tails', () {
      const depth = 25;
      var hitTestCalls = 0;
      RenderBox chain = _hitTarget();
      for (var i = 0; i < depth; i++) {
        chain = _CountingHitTestCallsBox(onHitTest: () => hitTestCalls += 1, child: chain);
      }
      final RenderStack deepRoot = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 100, 100), _platformView(1)),
        _at(const Rect.fromLTWH(0, 0, 100, 100), chain),
      ]);

      final List<FlutterErrorDetails> deepErrors = captureFrameErrors(() => regionsFor(deepRoot));
      expect(deepErrors, isEmpty);
      expect(hitTestCalls, greaterThanOrEqualTo(depth));
      expect(hitTestCalls, lessThanOrEqualTo(2 * depth));

      // Verify translucent tails over opaque unclaimed targets and opaque ancestors.
      final unclaimed = _UnclaimedOpaqueHitBox();
      final RenderBox translucentRoot = RenderPointerListener(
        behavior: HitTestBehavior.opaque,
        child: _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 100, 100), _platformView(2)),
          _at(const Rect.fromLTWH(0, 0, 100, 100), unclaimed),
          _at(
            const Rect.fromLTWH(0, 0, 100, 100),
            _hitTarget(behavior: HitTestBehavior.translucent),
          ),
          _at(const Rect.fromLTWH(120, 0, 100, 100), RenderIgnorePointer(child: _platformView(3))),
          _at(
            const Rect.fromLTWH(120, 0, 100, 100),
            RenderPointerListener(
              behavior: HitTestBehavior.translucent,
              child: _hitTarget(behavior: HitTestBehavior.translucent),
            ),
          ),
        ]),
      );
      final List<FlutterErrorDetails> translucentErrors = captureFrameErrors(
        () => regionsFor(translucentRoot),
      );
      expect(
        errorSummaries(translucentErrors),
        unorderedMatches(<Matcher>[
          allOf(contains('under-claim'), contains(describeIdentity(unclaimed))),
        ]),
      );
    });

    test('resolves exact opaque targets in deep translucent chains and across mid-chain non-opaque mouse regions', () {
      // Deep chain (D = 22) with an opaque mid-chain target at depth 10 followed
      // by a 12-node translucent tail, exercising binary search termination.
      const opaquePrefixDepth = 10;
      const translucentTailDepth = 12;
      var hitTestCalls = 0;
      RenderBox claimingChain = _hitTarget(behavior: HitTestBehavior.translucent);
      for (var i = 0; i < translucentTailDepth; i++) {
        claimingChain = RenderPointerListener(
          behavior: HitTestBehavior.translucent,
          child: _CountingHitTestCallsBox(onHitTest: () => hitTestCalls += 1, child: claimingChain),
        );
      }
      claimingChain = RenderPointerListener(behavior: HitTestBehavior.opaque, child: claimingChain);
      for (var i = 0; i < opaquePrefixDepth; i++) {
        claimingChain = _CountingHitTestCallsBox(
          onHitTest: () => hitTestCalls += 1,
          child: claimingChain,
        );
      }
      final RenderBox deepClaimingRoot = RenderPointerListener(
        behavior: HitTestBehavior.opaque,
        child: _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 100, 100), _platformView(1)),
          _at(const Rect.fromLTWH(0, 0, 100, 100), claimingChain),
        ]),
      );
      final List<FlutterErrorDetails> deepClaimingErrors = captureFrameErrors(
        () => regionsFor(deepClaimingRoot),
      );
      expect(deepClaimingErrors, isEmpty);
      // Binary search runs O(log D) probes (each walking <= D nodes), far fewer
      // than the quadratic O(D^2) scan (~250+ calls for D = 22).
      expect(hitTestCalls, greaterThan(opaquePrefixDepth + translucentTailDepth));
      expect(hitTestCalls, lessThan(150));

      // Pinpoint an unclaimed opaque node at depth k above a deep translucent tail,
      // and verify mid-chain RenderMouseRegion(opaque: false) breaks the primary chain
      // without letting an opaque ancestor mask an over-claim or miss an under-claim.
      RenderBox unclaimedTail = _hitTarget(behavior: HitTestBehavior.translucent);
      for (var i = 0; i < translucentTailDepth; i++) {
        unclaimedTail = RenderPointerListener(
          behavior: HitTestBehavior.translucent,
          child: unclaimedTail,
        );
      }
      final unclaimedMid = RenderPointerListener(
        behavior: HitTestBehavior.opaque,
        child: unclaimedTail,
      );
      registerHitTestRegionVisitor(unclaimedMid, (HitTestRegionVisitor visitor) {});
      RenderBox unclaimedChain = unclaimedMid;
      for (var i = 0; i < opaquePrefixDepth; i++) {
        unclaimedChain = RenderProxyBox(unclaimedChain);
      }

      RenderBox pureTranslucentTail = _hitTarget(behavior: HitTestBehavior.translucent);
      for (var i = 0; i < 20; i++) {
        pureTranslucentTail = RenderPointerListener(
          behavior: HitTestBehavior.translucent,
          child: pureTranslucentTail,
        );
      }

      final midMouseUnclaimed = _UnclaimedOpaqueHitBox();
      final midMouseOverclaimer = _OverclaimingHitBox();
      final RenderBox combinedRoot = RenderPointerListener(
        behavior: HitTestBehavior.opaque,
        child: _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 100, 100), _platformView(2)),
          _at(const Rect.fromLTWH(0, 0, 100, 100), unclaimedChain),
          _at(const Rect.fromLTWH(120, 0, 100, 100), RenderIgnorePointer(child: _platformView(3))),
          _at(const Rect.fromLTWH(120, 0, 100, 100), pureTranslucentTail),
          _at(
            const Rect.fromLTWH(0, 120, 100, 100),
            RenderMouseRegion(
              opaque: false,
              child: _stack(<RenderBox>[
                _at(
                  const Rect.fromLTWH(0, 0, 100, 100),
                  RenderIgnorePointer(child: _platformView(4)),
                ),
                _at(const Rect.fromLTWH(0, 0, 100, 100), _hitTarget()),
              ]),
            ),
          ),
          _at(
            const Rect.fromLTWH(120, 120, 100, 100),
            RenderMouseRegion(
              opaque: false,
              child: _stack(<RenderBox>[
                _at(
                  const Rect.fromLTWH(0, 0, 100, 100),
                  RenderIgnorePointer(child: _platformView(5)),
                ),
                _at(const Rect.fromLTWH(0, 0, 100, 100), midMouseUnclaimed),
              ]),
            ),
          ),
          _at(
            const Rect.fromLTWH(240, 120, 100, 100),
            RenderMouseRegion(
              opaque: false,
              child: _stack(<RenderBox>[
                _at(
                  const Rect.fromLTWH(0, 0, 100, 100),
                  RenderIgnorePointer(child: _platformView(6)),
                ),
                _at(const Rect.fromLTWH(0, 0, 100, 100), midMouseOverclaimer),
              ]),
            ),
          ),
        ]),
      );
      final List<FlutterErrorDetails> combinedErrors = captureFrameErrors(
        () => regionsFor(combinedRoot),
      );
      expect(
        errorSummaries(combinedErrors),
        unorderedMatches(<Matcher>[
          allOf(contains('under-claim'), contains(describeIdentity(unclaimedMid))),
          allOf(contains('under-claim'), contains(describeIdentity(midMouseUnclaimed))),
          allOf(contains('over-claim'), contains(describeIdentity(midMouseOverclaimer))),
        ]),
      );
    });

    test('isolates branch-order and candidate caches across overlapping sibling branches in result.path', () {
      final overclaimer = _OverclaimingHitBox();
      final unclaimedAbsorber = _UnclaimedAbsorbPointer(child: _hitTarget());
      final unclaimedAbsorberRegion = RenderMouseRegion(opaque: false, child: unclaimedAbsorber);

      final RenderStack root = _stack(<RenderBox>[
        // Overlapping siblings in a single hit-test path: later translucent mouse
        // region above PV(1) followed by an earlier absorbing mouse region below PV(1).
        _at(
          const Rect.fromLTWH(0, 0, 100, 100),
          _stack(<RenderBox>[
            _at(
              const Rect.fromLTWH(0, 0, 100, 100),
              RenderMouseRegion(opaque: false, child: RenderAbsorbPointer(child: _hitTarget())),
            ),
            _at(const Rect.fromLTWH(0, 0, 100, 100), RenderIgnorePointer(child: _platformView(1))),
            _at(
              const Rect.fromLTWH(0, 0, 100, 100),
              RenderMouseRegion(
                opaque: false,
                child: _hitTarget(behavior: HitTestBehavior.translucent),
              ),
            ),
          ]),
        ),
        // Same topology with an over-claimer on top: the earlier absorbing branch
        // below PV(2) must not inherit the later branch order and mask the over-claim.
        _at(
          const Rect.fromLTWH(120, 0, 100, 100),
          _stack(<RenderBox>[
            _at(
              const Rect.fromLTWH(0, 0, 100, 100),
              RenderMouseRegion(opaque: false, child: RenderAbsorbPointer(child: _hitTarget())),
            ),
            _at(const Rect.fromLTWH(0, 0, 100, 100), RenderIgnorePointer(child: _platformView(2))),
            _at(
              const Rect.fromLTWH(0, 0, 100, 100),
              RenderMouseRegion(
                opaque: false,
                child: _hitTarget(behavior: HitTestBehavior.translucent),
              ),
            ),
            _at(const Rect.fromLTWH(0, 0, 100, 100), overclaimer),
          ]),
        ),
        // Two overlapping later sibling branches above PV(3): a top non-accepting
        // mouse region must not cache-mask an unclaimed absorbing sibling beneath it.
        _at(
          const Rect.fromLTWH(240, 0, 100, 100),
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(0, 0, 100, 100), RenderIgnorePointer(child: _platformView(3))),
            _at(const Rect.fromLTWH(0, 0, 100, 100), unclaimedAbsorberRegion),
            _at(
              const Rect.fromLTWH(0, 0, 100, 100),
              RenderMouseRegion(
                opaque: false,
                child: _hitTarget(behavior: HitTestBehavior.translucent),
              ),
            ),
          ]),
        ),
      ]);

      final (:Float64List? regions, :List<FlutterErrorDetails> errors) = captureRegions(
        () => regionsFor(root),
      );
      expect(
        regions,
        _payload(<int, List<Rect>>{
          1: <Rect>[],
          2: const <Rect>[Rect.fromLTWH(120, 0, 100, 100)],
          3: <Rect>[],
        }),
      );
      expect(
        errorSummaries(errors),
        unorderedMatches(<Matcher>[
          allOf(contains('over-claim'), contains(describeIdentity(overclaimer))),
          allOf(
            contains('under-claim'),
            anyOf(
              contains(describeIdentity(unclaimedAbsorber)),
              contains(describeIdentity(unclaimedAbsorberRegion)),
            ),
          ),
        ]),
      );
    });

    test('verifies horizontal firstIsTop viewports and RenderSliverIgnorePointer blocking child absorbers', () {
      RenderViewport leftFirstIsTopViewport(List<RenderSliver> children) => RenderViewport(
        axisDirection: AxisDirection.left,
        crossAxisDirection: AxisDirection.down,
        offset: ViewportOffset.zero(),
        children: children,
      );

      RenderSliver horizontalSliver(double width, RenderBox child) {
        return RenderSliverToBoxAdapter(
          child: RenderConstrainedBox(
            additionalConstraints: BoxConstraints.tightFor(width: width),
            child: child,
          ),
        );
      }

      // Valid claiming sliver painted on top of an ignored PV in AxisDirection.left
      // with default SliverPaintOrder.firstIsTop (firstChild paints on top).
      final RenderViewport claimingLeftViewport = leftFirstIsTopViewport(<RenderSliver>[
        _OverlappingSliver(child: _sized(100, 100, _hitTarget())),
        horizontalSliver(100, RenderIgnorePointer(child: _platformView(1))),
      ]);

      // Unclaimed absorbing sliver painted on top of an ignored PV in AxisDirection.left.
      final unclaimedLeftAbsorber = _UnclaimedAbsorbPointer(child: _sized(100, 100, _hitTarget()));
      final unclaimedLeftSliver = _OverlappingSliver(child: unclaimedLeftAbsorber);
      final RenderViewport unclaimedLeftViewport = leftFirstIsTopViewport(<RenderSliver>[
        unclaimedLeftSliver,
        horizontalSliver(100, RenderIgnorePointer(child: _platformView(2))),
      ]);

      // Absorbing sliver painted *below* an ignored PV in firstIsTop must not claim
      // or trigger a false under-claim.
      final RenderViewport belowLeftViewport = leftFirstIsTopViewport(<RenderSliver>[
        _OverlappingSliver(child: RenderIgnorePointer(child: _sized(100, 100, _platformView(3)))),
        horizontalSliver(100, RenderAbsorbPointer(child: _hitTarget())),
      ]);

      // RenderSliverIgnorePointer above a child RenderAbsorbPointer inside a
      // non-box passthrough host must clear topmostChildBlocker to null.
      final ignoredSliverAbsorberHost = _OpaqueNonBoxHost(
        child: _NonBoxPassthrough(
          child: RenderViewport(
            crossAxisDirection: AxisDirection.right,
            offset: ViewportOffset.zero(),
            children: <RenderSliver>[
              RenderSliverIgnorePointer(
                sliver: RenderSliverToBoxAdapter(
                  child: RenderAbsorbPointer(child: _sized(100, 100, _platformView(4))),
                ),
              ),
            ],
          ),
        ),
      );

      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 200, 100), claimingLeftViewport),
        _at(
          const Rect.fromLTWH(0, 120, 200, 100),
          RenderMouseRegion(opaque: false, child: unclaimedLeftViewport),
        ),
        _at(const Rect.fromLTWH(220, 0, 200, 100), belowLeftViewport),
        _at(const Rect.fromLTWH(220, 120, 100, 100), ignoredSliverAbsorberHost),
      ]);

      final (:Float64List? regions, :List<FlutterErrorDetails> errors) = captureRegions(
        () => regionsFor(root),
      );
      expect(
        regions,
        _payload(<int, List<Rect>>{
          1: const <Rect>[Rect.fromLTWH(100, 0, 100, 100)],
          2: const <Rect>[],
          3: const <Rect>[],
          4: const <Rect>[],
        }),
      );
      expect(
        errorSummaries(errors),
        unorderedMatches(<Matcher>[
          allOf(
            contains('under-claim'),
            anyOf(
              contains(describeIdentity(unclaimedLeftAbsorber)),
              contains(describeIdentity(unclaimedLeftSliver)),
              contains(describeIdentity(unclaimedLeftViewport)),
            ),
          ),
        ]),
      );
    });

    test('handles sub-pixel and 2.0-unit zero-crossing overlaps and singular view configurations without throwing', () {
      // Test both sub-pixel (0.2) and exact 2.0-unit overlaps crossing zero on both axes.
      final cases = <(String label, double pvShift, double boxShift, double boxExtent)>[
        ('sub-pixel 0.2', -0.1, -0.3, 0.4),
        ('boundary 2.0', -0.3, -0.5, 2.2),
      ];
      for (final (String label, double pvShift, double boxShift, double boxExtent) in cases) {
        for (final Axis axis in Axis.values) {
          final overclaimer = _OverclaimingHitBox();
          final RenderBox transformedOverclaimer =
              RenderTransform(
                  transform: axis == Axis.horizontal
                      ? Matrix4.translationValues(boxShift, 0.0, 0.0)
                      : Matrix4.translationValues(0.0, boxShift, 0.0),
                  child: axis == Axis.horizontal
                      ? _sized(boxExtent, 10.0, overclaimer)
                      : _sized(10.0, boxExtent, overclaimer),
                )
                ..parentData = (StackParentData()
                  ..left = 4.0
                  ..top = 4.0);
          final RenderBox root = RenderTransform(
            transform: Matrix4.translationValues(-4.0, -4.0, 0.0),
            child: _stack(<RenderBox>[
              _at(
                const Rect.fromLTWH(4.0, 4.0, 10.0, 10.0),
                RenderTransform(
                  transform: axis == Axis.horizontal
                      ? Matrix4.translationValues(pvShift, 0.0, 0.0)
                      : Matrix4.translationValues(0.0, pvShift, 0.0),
                  child: _platformView(1),
                ),
              ),
              transformedOverclaimer,
            ]),
          );

          final List<FlutterErrorDetails> errors = captureFrameErrors(() => regionsFor(root));
          expect(
            errorSummaries(errors),
            unorderedMatches(<Matcher>[
              allOf(contains('over-claim'), contains(describeIdentity(overclaimer))),
            ]),
            reason: '$label ($axis)',
          );
        }
      }

      // Singular ViewConfiguration (devicePixelRatio == 0.0): skips cleanly without throwing.
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 0.0);
      final RenderStack singularRoot = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 100, 100), _platformView(2)),
        _at(const Rect.fromLTWH(0, 0, 100, 100), _OverclaimingHitBox()),
      ]);
      final (
        regions: Float64List? singularRegions,
        errors: List<FlutterErrorDetails> singularErrors,
      ) = captureRegions(
        () => regionsFor(singularRoot),
      );
      expect(singularRegions, isNull);
      expect(singularErrors, isEmpty);

      // ViewConfiguration with subnormal z-scale whose 3D determinant is non-zero
      // (so computeHitTestRegions produces groups) but whose tryInvert overflows to
      // non-finite: verifier must skip cleanly without throwing.
      const logical = BoxConstraints.tightFor(width: 800.0, height: 600.0);
      binding.renderView.configuration = _CustomMatrixViewConfiguration(
        matrix: Matrix4.diagonal3Values(1.0, 1.0, 1e-320),
        logicalConstraints: logical,
        physicalConstraints: logical,
      );
      final RenderStack overflowInverseRoot = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 100, 100), _platformView(3)),
        _at(const Rect.fromLTWH(0, 0, 100, 100), _OverclaimingHitBox()),
      ]);
      final (
        regions: Float64List? overflowRegions,
        errors: List<FlutterErrorDetails> overflowErrors,
      ) = captureRegions(
        () => regionsFor(overflowInverseRoot),
      );
      expect(overflowRegions, isNotNull);
      expect(overflowErrors, isEmpty);
    });

    test('respects hit-test clips on absorbers under non-box branches and sliver groups', () {
      // 1. Non-box branch under RenderMouseRegion(opaque: false) where the
      // absorber overflows a 100x100 hit-test-clipping box: outside x < 100,
      // the absorber cannot receive hits and _OpaqueNonBoxHost paints behind PV(1).
      final RenderBox nonBoxUnderMouseRegion = RenderMouseRegion(
        opaque: false,
        child: _OpaqueNonBoxHost(
          child: _NonBoxPassthrough(
            child: RenderPositionedBox(
              alignment: Alignment.topLeft,
              child: _sized(
                100,
                100,
                _overflowBox(200, 100, RenderAbsorbPointer(child: _platformView(1))),
              ),
            ),
          ),
        ),
      );

      // 2. RenderSliverMainAxisGroup under RenderViewport with an earlier opaque
      // sliver painted beneath a hit-test-clipped absorber sliver: outside x < 100,
      // the absorber cannot receive hits and only the earlier sliver behind PV(2) hits.
      final sliverGroup = RenderSliverMainAxisGroup()
        ..addAll(<RenderSliver>[
          _OverlappingSliver(
            child: RenderPositionedBox(
              alignment: Alignment.topLeft,
              child: _sized(
                100,
                100,
                _overflowBox(200, 100, RenderAbsorbPointer(child: _platformView(2))),
              ),
            ),
          ),
          _sliver(100, _hitTarget()),
        ]);
      final sliverGroupViewport = RenderViewport(
        crossAxisDirection: AxisDirection.right,
        offset: ViewportOffset.zero(),
        children: <RenderSliver>[sliverGroup],
      );

      final RenderBox root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 200, 100), nonBoxUnderMouseRegion),
        _at(const Rect.fromLTWH(0, 120, 200, 200), sliverGroupViewport),
      ]);

      final (:Float64List? regions, :List<FlutterErrorDetails> errors) = captureRegions(
        () => regionsFor(root),
      );
      expect(
        regions,
        _payload(<int, List<Rect>>{
          1: const <Rect>[Rect.fromLTWH(0, 0, 100, 100)],
          2: const <Rect>[Rect.fromLTWH(0, 120, 100, 100)],
        }),
      );
      expect(errors, isEmpty);
    });

    test('reports over- and under-claims only within visible RenderView physical bounds', () {
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);
      _OutsideBoundsStack buildStack(List<RenderBox> extraChildren) =>
          _OutsideBoundsStack(<RenderBox>[
            _at(const Rect.fromLTWH(700, 500, 200, 200), _platformView(1)),
            _at(const Rect.fromLTWH(900, 0, 100, 100), _platformView(2)),
            ...extraChildren,
          ]);

      // Verifier ignores unclaimed/over-claiming boxes solely outside viewBounds.
      expect(
        captureFrameErrors(() {
          regionsFor(
            buildStack(<RenderBox>[
              _at(const Rect.fromLTWH(820, 520, 60, 40), _UnclaimedOpaqueHitBox()),
              _at(const Rect.fromLTWH(910, 10, 60, 40), _UnclaimedOpaqueHitBox()),
              _at(const Rect.fromLTWH(820, 560, 60, 40), _OverclaimingHitBox()),
            ]),
          );
        }),
        isEmpty,
      );

      // Placing both inside the visible slice reports only the visible targets.
      final visibleUnclaimed = _UnclaimedOpaqueHitBox();
      final visibleOverclaimer = _OverclaimingHitBox();
      final List<FlutterErrorDetails> visibleErrors = captureFrameErrors(() {
        regionsFor(
          buildStack(<RenderBox>[
            _at(const Rect.fromLTWH(820, 520, 60, 40), _UnclaimedOpaqueHitBox()),
            _at(const Rect.fromLTWH(710, 510, 35, 35), visibleUnclaimed),
            _at(const Rect.fromLTWH(755, 555, 35, 35), visibleOverclaimer),
          ]),
        );
      });
      expect(
        errorSummaries(visibleErrors),
        unorderedMatches(<Matcher>[
          allOf(contains('under-claim'), contains(describeIdentity(visibleUnclaimed))),
          allOf(contains('over-claim'), contains(describeIdentity(visibleOverclaimer))),
        ]),
      );
    });
  });
}
