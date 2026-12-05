// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/src/foundation/_features.dart';
import 'package:flutter/src/rendering/hit_test_regions.dart';
import 'package:flutter_test/flutter_test.dart';

import '../services/fake_platform_views.dart';
import 'rendering_tester.dart';

/// Gives [child] the stack parent data that places it exactly at [rect].
RenderBox _at(Rect rect, RenderBox child) {
  child.parentData = StackParentData()
    ..left = rect.left
    ..top = rect.top
    ..width = rect.width
    ..height = rect.height;
  return child;
}

RenderStack _stack(List<RenderBox> children) {
  return RenderStack(textDirection: TextDirection.ltr, children: children);
}

PlatformViewRenderBox _platformView(
  int viewId, {
  PlatformViewHitTestBehavior hitTestBehavior = PlatformViewHitTestBehavior.opaque,
}) {
  return PlatformViewRenderBox(
    controller: FakePlatformViewController(viewId),
    hitTestBehavior: hitTestBehavior,
    gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
  );
}

void _setInvisiblePlatformViews(Set<int> invisibleIds) {
  debugIsInvisiblePlatformViewOverride = invisibleIds.contains;
  addTearDown(() => debugIsInvisiblePlatformViewOverride = null);
}

/// A box that fills its (tight) constraints and, when opaque, accepts pointer
/// events everywhere, so it claims its bounds wherever it covers a platform
/// view.
RenderBox _hitTarget({HitTestBehavior behavior = HitTestBehavior.opaque}) {
  return RenderPointerListener(behavior: behavior);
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
RenderStack _overPlatformView0(RenderViewport viewport) {
  return _stack(<RenderBox>[
    _at(const Rect.fromLTWH(0, 0, 800, 600), _platformView(0)),
    _at(const Rect.fromLTWH(0, 0, 800, 600), viewport),
  ]);
}

/// Where [_gateOverPlatformView] places the gate, in root coordinates.
const Rect _gateRect = Rect.fromLTWH(20, 30, 200, 150);

/// Where the hit target returned by [_gateChild] ends up when it is the gate's
/// child, in root coordinates.
const Rect _gateChildRect = Rect.fromLTWH(30, 45, 60, 40);

/// A child for a gate that holds an opaque hit target at [_gateChildRect].
RenderBox _gateChild() {
  return _stack(<RenderBox>[_at(const Rect.fromLTWH(10, 15, 60, 40), _hitTarget())]);
}

/// A 400x400 platform view with id 1, covered by [gate] at [_gateRect].
RenderStack _gateOverPlatformView(RenderBox gate) {
  return _stack(<RenderBox>[
    _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
    _at(_gateRect, gate),
  ]);
}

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

/// A box with custom hit testing that accepts pointer events only within
/// [regions] (in its local coordinates, which may extend beyond its own
/// bounds), and reports those regions via [registerHitTestRegionVisitor].
class _RegionHitTestBox extends RenderBox {
  _RegionHitTestBox(this.regions, {List<Rect>? claimedRegions})
    : claimedRegions = claimedRegions ?? regions {
    registerHitTestRegionVisitor(this, (HitTestRegionVisitor visitor) {
      this.claimedRegions.forEach(visitor);
    });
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

/// A concrete subclass of [_RegionHitTestBox] verifying instance-keyed
/// [Expando] registration covers subclasses automatically.
class _SubclassRegionHitTestBox extends _RegionHitTestBox {
  _SubclassRegionHitTestBox(super.regions);
}

/// A proxy box that claims nothing before its child, and reports [regions]
/// (in its local coordinates) after its child's subtree via
/// [registerPostOrderHitTestRegionVisitor], for example because it paints
/// something that accepts pointer events on top of its child.
class _PostOrderRegionBox extends RenderProxyBox {
  _PostOrderRegionBox(this.regions, {RenderBox? child}) : super(child) {
    registerPostOrderHitTestRegionVisitor(this, (HitTestRegionVisitor visitor) {
      regions.forEach(visitor);
    });
  }

  final List<Rect> regions;
}

/// A concrete subclass of [_PostOrderRegionBox] verifying instance-keyed
/// [Expando] registration covers subclasses automatically.
class _SubclassPostOrderRegionBox extends _PostOrderRegionBox {
  _SubclassPostOrderRegionBox(super.regions, {super.child});
}

/// A sliver whose [hitTestSelf] returns true, to verify slivers never claim
/// hit-test regions themselves.
class _SelfHitTestSliver extends RenderSliverToBoxAdapter {
  _SelfHitTestSliver({super.child});

  @override
  bool hitTestSelf({required double mainAxisPosition, required double crossAxisPosition}) => true;
}

/// A box that fills its (tight) constraints and accepts pointer events only
/// at exactly [point] (in its local coordinates).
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

/// A painter that paints nothing and is hit only at exactly [point].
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

/// A painter that always reports a hit and counts [hitTest] invocations.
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

/// The payload expected for [groups], given in paint order as
/// `(platformViewId, claimedRects)`: for each group, the ID, the number of
/// rects, and then each rect's left, top, right and bottom multiplied by
/// [scale] (the device pixel ratio).
Float64List _payload(List<(int, List<Rect>)> groups, {double scale = 1.0}) {
  return Float64List.fromList(<double>[
    for (final (int viewId, List<Rect> rects) in groups) ...<double>[
      viewId.toDouble(),
      rects.length.toDouble(),
      for (final Rect rect in rects) ...<double>[
        rect.left * scale,
        rect.top * scale,
        rect.right * scale,
        rect.bottom * scale,
      ],
    ],
  ]);
}

/// Matches the [_payload] for [groups] and [scale], allowing each value to
/// differ by floating-point rounding.
Matcher _payloadCloseTo(List<(int, List<Rect>)> groups, {double scale = 1.0}) {
  return pairwiseCompare<double, double>(
    _payload(groups, scale: scale),
    (double expected, double actual) => (expected - actual).abs() < 1e-9,
    'within 1e-9 of',
  );
}

/// A [PlatformViewRenderBox] constructed with [PlatformViewHitTestBehavior.opaque]
/// whose [hitTestSelf] returns false, to verify [computeHitTestRegions] checks
/// [hitTestSelf] rather than a behavior getter.
class _NonHitTestablePlatformViewRenderBox extends PlatformViewRenderBox {
  _NonHitTestablePlatformViewRenderBox({required super.controller})
    : super(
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

/// A box that keeps its child attached without laying it out or painting it,
/// matching an initially-offstage deferred overlay entry.
class _UnlaidOutChildBox extends RenderBox with RenderObjectWithChildMixin<RenderBox> {
  _UnlaidOutChildBox({RenderBox? child}) {
    this.child = child;
  }

  @override
  void performLayout() {
    size = constraints.biggest;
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

/// A [RenderIgnorePointer] subclass whose [hitTestSelf] returns true, so tests
/// can verify pre-order self claims are skipped while [ignoring] is true and
/// kept while [ignoring] is false.
class _SelfHitTestIgnorePointer extends RenderIgnorePointer {
  _SelfHitTestIgnorePointer({super.ignoring, super.child});

  @override
  bool hitTestSelf(Offset position) => true;
}

/// A proxy box that registers [childrenHitTestable] via
/// [registerHitTestRegionChildrenFilter], so pointer events reach its child
/// only while that is true.
class _RenderChildHitTestGate extends RenderProxyBoxWithHitTestBehavior {
  _RenderChildHitTestGate({required this.childrenHitTestable, super.behavior, super.child}) {
    registerHitTestRegionChildrenFilter(this, () => childrenHitTestable);
  }

  bool childrenHitTestable;

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    return childrenHitTestable && super.hitTestChildren(result, position: position);
  }
}

/// A concrete subclass of [_RenderChildHitTestGate] verifying instance-keyed
/// [Expando] registration covers subclasses automatically.
class _SubclassChildHitTestGate extends _RenderChildHitTestGate {
  _SubclassChildHitTestGate({required super.childrenHitTestable, super.child});
}

/// A proxy box that, like [RenderTransform], forwards pointer events to its
/// child without checking its own bounds while [outsideBounds] is true, and
/// registers that predicate via [registerHitTestRegionOutsideBoundsFilter].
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

/// A concrete subclass of [_RenderHitTestOutsideBoundsGate] verifying
/// instance-keyed [Expando] registration covers subclasses automatically.
class _SubclassOutsideBoundsGate extends _RenderHitTestOutsideBoundsGate {
  _SubclassOutsideBoundsGate({required super.outsideBounds, super.child});
}

/// A box that registers all four box/node hit-test region hooks on itself
/// to exercise single-lookup `hooks` threading across dispatch helpers.
class _MultiHookGate extends RenderProxyBox {
  _MultiHookGate({
    required this.childrenHitTestable,
    required this.outsideBounds,
    required this.preRegions,
    required this.postRegions,
    RenderBox? child,
  }) : super(child) {
    registerHitTestRegionChildrenFilter(this, () => childrenHitTestable);
    registerHitTestRegionOutsideBoundsFilter(this, () => outsideBounds);
    registerHitTestRegionVisitor(this, (HitTestRegionVisitor visitor) {
      preRegions.forEach(visitor);
    });
    registerPostOrderHitTestRegionVisitor(this, (HitTestRegionVisitor visitor) {
      postRegions.forEach(visitor);
    });
  }

  bool childrenHitTestable;
  bool outsideBounds;
  final List<Rect> preRegions;
  final List<Rect> postRegions;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!outsideBounds && !size.contains(position)) {
      return false;
    }
    if (childrenHitTestable && hitTestChildren(result, position: position)) {
      result.add(BoxHitTestEntry(this, position));
      return true;
    }
    return false;
  }
}

ViewConfiguration _viewConfiguration({double devicePixelRatio = 1.0}) {
  final logicalConstraints = BoxConstraints.tight(const Size(800.0, 600.0));
  return ViewConfiguration(
    logicalConstraints: logicalConstraints,
    physicalConstraints: logicalConstraints * devicePixelRatio,
    devicePixelRatio: devicePixelRatio,
  );
}

class _FakeFlutterView extends Fake implements ui.FlutterView {
  _FakeFlutterView({required this.viewId, this.onRender});

  @override
  final int viewId;

  @override
  ui.PlatformDispatcher get platformDispatcher => ui.PlatformDispatcher.instance;

  @override
  double get devicePixelRatio => 1.0;

  @override
  Size get physicalSize => const Size(800, 600);

  @override
  ui.ViewConstraints get physicalConstraints => ui.ViewConstraints.tight(physicalSize);

  @override
  ui.ViewPadding get padding => FakeViewPadding.zero;

  final void Function(ui.Scene scene)? onRender;

  @override
  void render(ui.Scene scene, {Size? size}) {
    onRender?.call(scene);
  }
}

/// A [TestRenderingFlutterBinding] whose [drawFrame] can skip calling
/// `super.drawFrame()` and drive [RenderView.compositeFrame] directly, to
/// verify that the hit-test region pass runs inside [RenderView.compositeFrame].
class _TestRenderingBinding extends TestRenderingFlutterBinding {
  bool skipSuperDrawFrame = false;

  @override
  void drawFrame() {
    if (skipSuperDrawFrame) {
      rootPipelineOwner.flushLayout();
      rootPipelineOwner.flushCompositingBits();
      rootPipelineOwner.flushPaint();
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
    binding.skipSuperDrawFrame = false;
    binding.phase = EnginePhase.composite;
    // Detach this test's platform views from the root pipeline owner and drop
    // the root view's cached regions.
    binding.renderView.child = null;
    flushHitTestRegions(binding.rootPipelineOwner);
    isAutomaticPointerInterceptorsEnabled = initialInterceptorsEnabled;
    debugCheckHitTestRegions = false;
    debugEnableHitTestRegionsOnAllPlatforms = false;
    debugIsInvisiblePlatformViewOverride = null;
    binding.renderView.configuration = initialConfiguration;
  });

  /// The payload cached for the root view by the most recent pass.
  Float64List? rootRegions() => debugLastHitTestRegionsFor(binding.rootPipelineOwner);

  /// Runs a full binding frame, which runs the hit-test region pass during
  /// [RenderView.compositeFrame], and returns the payload computed for the root
  /// view.
  Float64List? regionsAfterFrame() {
    binding.pumpCompleteFrame();
    return rootRegions();
  }

  Float64List? regionsFor(RenderBox root) {
    layout(root, phase: EnginePhase.composite);
    return rootRegions();
  }

  void enableTimelineCollection() {
    FlutterTimeline.debugCollectionEnabled = true;
    addTearDown(() {
      FlutterTimeline.debugReset();
      FlutterTimeline.debugCollectionEnabled = false;
    });
  }

  bool isHitTestRegionBlock(TimedBlock block) => block.name.startsWith('HIT TEST REGIONS');

  int hitTestRegionTimelineCount() =>
      FlutterTimeline.debugCollect().timedBlocks.where(isHitTestRegionBlock).length;

  void flushOwner(PipelineOwner owner) {
    owner.flushLayout();
    flushHitTestRegions(owner);
  }

  void compositeOwner(PipelineOwner owner) {
    owner.flushLayout();
    owner.flushCompositingBits();
    owner.flushPaint();
    (owner.rootNode! as RenderView).compositeFrame();
  }

  ({RenderStack root, RenderBox leader}) followerOverPlatformView({
    required Offset leaderOffset,
    required Offset followerOffset,
    required Size size,
  }) {
    final link = LayerLink();
    final RenderBox leader = _at(leaderOffset & size, RenderLeaderLayer(link: link));
    final RenderStack root = _stack(<RenderBox>[
      _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
      leader,
      _at(
        Offset.zero & size,
        RenderFollowerLayer(link: link, offset: followerOffset, child: _hitTarget()),
      ),
    ]);
    return (root: root, leader: leader);
  }

  var nextFakeViewId = 100;

  void flushPipeline(PipelineOwner owner) {
    owner.flushLayout();
    owner.flushCompositingBits();
    owner.flushPaint();
  }

  /// Creates a pipeline owner for a view showing [child], adopted by [parent]
  /// (if any) as in a multi-view app.
  PipelineOwner createViewOwner(
    RenderBox child, {
    PipelineOwner? parent,
    VoidCallback? onNeedVisualUpdate,
    void Function(ui.Scene scene)? onRender,
  }) {
    final owner = PipelineOwner(onNeedVisualUpdate: onNeedVisualUpdate);
    parent?.adoptChild(owner);
    final registerWithBinding = parent == binding.rootPipelineOwner;
    final view = RenderView(
      configuration: _viewConfiguration(),
      view: registerWithBinding || onRender != null || onNeedVisualUpdate != null
          ? _FakeFlutterView(viewId: nextFakeViewId++, onRender: onRender)
          : binding.platformDispatcher.views.single,
    );
    owner.rootNode = view;
    if (registerWithBinding) {
      binding.addRenderView(view);
    }
    view.prepareInitialFrame();
    view.child = child;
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

  group('gating and delivery', () {
    test('the pass does not run while the flag is off, nor off the web without the debug flag', () {
      enableTimelineCollection();
      const claim = Rect.fromLTWH(10, 20, 100, 50);
      isAutomaticPointerInterceptorsEnabled = false;
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
        _at(claim, _hitTarget()),
      ]);
      expect(regionsFor(root), isNull);
      expect(hitTestRegionTimelineCount(), 0);

      if (!kIsWeb) {
        debugEnableHitTestRegionsOnAllPlatforms = false;
        isAutomaticPointerInterceptorsEnabled = true;
        expect(regionsAfterFrame(), isNull);
        expect(hitTestRegionTimelineCount(), 0);
      }

      debugEnableHitTestRegionsOnAllPlatforms = true;
      isAutomaticPointerInterceptorsEnabled = true;
      expect(
        regionsAfterFrame(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[claim]),
        ]),
      );
      expect(hitTestRegionTimelineCount(), 1);
    });

    test(
      'debugAssertAllRenderVarsUnset reports debugEnableHitTestRegionsOnAllPlatforms left on',
      () {
        debugCheckHitTestRegions = false;
        debugEnableHitTestRegionsOnAllPlatforms = true;
        expect(
          () => debugAssertAllRenderVarsUnset(
            'leaked',
            debugCheckIntrinsicSizesOverride: debugCheckIntrinsicSizes,
          ),
          throwsFlutterError,
        );
        debugEnableHitTestRegionsOnAllPlatforms = false;
        expect(
          debugAssertAllRenderVarsUnset(
            'leaked',
            debugCheckIntrinsicSizesOverride: debugCheckIntrinsicSizes,
          ),
          isTrue,
        );
      },
    );

    test('runs during compositeFrame, after building the scene, and not in the paint phase', () {
      const followerOffset = Offset(10, 15);
      const size = Size(80, 40);
      final (:RenderStack root, :RenderBox leader) = followerOverPlatformView(
        leaderOffset: const Offset(40, 50),
        followerOffset: followerOffset,
        size: size,
      );

      // Stopping at paint computes no regions, even across a full frame
      // lifecycle.
      layout(root, phase: EnginePhase.paint);
      expect(rootRegions(), isNull);
      binding.pumpCompleteFrame();
      expect(rootRegions(), isNull);

      // Pumping through composite builds the scene first inside
      // RenderView.compositeFrame (updating the follower layer) and then
      // flushes hit-test regions using that frame's leader position.
      pumpFrame(phase: EnginePhase.composite);
      expect(
        rootRegions(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[(const Offset(40, 50) + followerOffset) & size]),
        ]),
      );

      // Moving the leader and stopping at paint leaves the previous composite
      // payload untouched until composite runs again.
      (leader.parentData! as StackParentData)
        ..left = 120
        ..top = 140;
      root.markNeedsLayout();
      pumpFrame(phase: EnginePhase.paint);
      binding.pumpCompleteFrame();
      expect(
        rootRegions(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[(const Offset(40, 50) + followerOffset) & size]),
        ]),
      );

      pumpFrame(phase: EnginePhase.composite);
      expect(
        rootRegions(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[(const Offset(120, 140) + followerOffset) & size]),
        ]),
      );
    });

    test('a RendererBinding subclass whose drawFrame skips super.drawFrame still computes regions '
        'during compositeFrame, and the flag takes effect on the next composited frame', () {
      binding.skipSuperDrawFrame = true;
      const claim = Rect.fromLTWH(10, 20, 100, 50);
      final Float64List expected = _payload(<(int, List<Rect>)>[
        (1, <Rect>[claim]),
      ]);
      layout(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
          _at(claim, _hitTarget()),
        ]),
        phase: EnginePhase.composite,
      );
      binding.pumpCompleteFrame();
      expect(rootRegions(), expected);

      // Flipping the flag off by itself changes nothing; the next composited
      // frame clears the cached regions.
      isAutomaticPointerInterceptorsEnabled = false;
      expect(rootRegions(), expected);
      binding.pumpCompleteFrame();
      expect(rootRegions(), isNull);

      // Flipping it back on by itself changes nothing either; the next
      // composited frame computes the regions again.
      isAutomaticPointerInterceptorsEnabled = true;
      expect(rootRegions(), isNull);
      binding.pumpCompleteFrame();
      expect(rootRegions(), expected);
    });

    test('RenderView.compositeFrame computes hit-test regions after building the scene and before FlutterView.render', () {
      final regionsAtRender = <Float64List?>[];
      const followerOffset = Offset(10, 15);
      const size = Size(80, 40);
      final (:RenderStack root, :RenderBox leader) = followerOverPlatformView(
        leaderOffset: const Offset(40, 50),
        followerOffset: followerOffset,
        size: size,
      );
      late final PipelineOwner owner;
      owner = createViewOwner(
        root,
        onRender: (_) => regionsAtRender.add(debugLastHitTestRegionsFor(owner)),
      );
      final view = owner.rootNode! as RenderView;

      void composite() {
        flushPipeline(owner);
        view.compositeFrame();
      }

      composite();
      // The regions are computed after layer!.buildScene(builder) (so
      // RenderFollowerLayer already has the leader's current-frame transform)
      // and before FlutterView.render(scene).
      final Float64List firstExpected = _payload(<(int, List<Rect>)>[
        (1, <Rect>[(const Offset(40, 50) + followerOffset) & size]),
      ]);
      expect(regionsAtRender, <Float64List?>[firstExpected]);
      expect(debugLastHitTestRegionsFor(owner), firstExpected);

      (leader.parentData! as StackParentData)
        ..left = 120
        ..top = 140;
      root.markNeedsLayout();
      composite();
      final Float64List secondExpected = _payload(<(int, List<Rect>)>[
        (1, <Rect>[(const Offset(120, 140) + followerOffset) & size]),
      ]);
      expect(regionsAtRender, <Float64List?>[firstExpected, secondExpected]);
      expect(debugLastHitTestRegionsFor(owner), secondExpected);

      // With the flag off, compositeFrame clears the regions before rendering.
      isAutomaticPointerInterceptorsEnabled = false;
      composite();
      expect(regionsAtRender, <Float64List?>[firstExpected, secondExpected, null]);
      expect(debugLastHitTestRegionsFor(owner), isNull);
    });

    test('flushViewHitTestRegions computes only the given view and clears it once its last platform view detaches', () {
      enableTimelineCollection();

      const claim = Rect.fromLTWH(10, 20, 100, 50);
      final PlatformViewRenderBox platformView = _platformView(3);
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 300, 300), platformView),
        _at(claim, _hitTarget()),
      ]);
      final PipelineOwner owner = createViewOwner(root);
      final PipelineOwner childOwner = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(4)),
          _at(claim, _hitTarget()),
        ]),
        parent: owner,
      );
      final view = owner.rootNode! as RenderView;

      void flushView() {
        flushPipeline(owner);
        final ui.Scene scene = view.debugLayer!.buildScene(binding.createSceneBuilder());
        try {
          flushViewHitTestRegions(owner, view, scene);
        } finally {
          scene.dispose();
        }
      }

      FlutterTimeline.debugReset();
      flushView();
      final Float64List expected = _payload(<(int, List<Rect>)>[
        (3, <Rect>[claim]),
      ]);
      expect(debugLastHitTestRegionsFor(owner), expected);
      expect(debugLastHitTestRegionsFor(childOwner), isNull);
      expect(hitTestRegionTimelineCount(), 1);

      root.remove(platformView);
      FlutterTimeline.debugReset();
      flushView();
      expect(debugLastHitTestRegionsFor(owner), isNull);
      expect(debugLastHitTestRegionsFor(childOwner), isNull);
      expect(hitTestRegionTimelineCount(), 0);
    });

    test(
      'computes regions while a platform view is attached and clears them after it detaches',
      () {
        final RenderStack root = _stack(<RenderBox>[
          _at(const Rect.fromLTWH(10, 20, 100, 50), _hitTarget()),
        ]);
        final PipelineOwner owner = createViewOwner(root);

        flushOwner(owner);
        expect(debugLastHitTestRegionsFor(owner), isNull);

        // Insert a platform view below the hit target.
        final PlatformViewRenderBox platformView = _platformView(7);
        root.insert(_at(const Rect.fromLTWH(0, 0, 300, 300), platformView));
        flushOwner(owner);
        // [viewId, rectCount, left, top, right, bottom]
        expect(
          debugLastHitTestRegionsFor(owner),
          Float64List.fromList(<double>[7, 1, 10, 20, 110, 70]),
        );

        root.remove(platformView);
        flushOwner(owner);
        expect(debugLastHitTestRegionsFor(owner), isNull);
      },
    );

    test('flushHitTestRegions recurses from an owner without a render tree', () {
      // In a multi-view app the root pipeline owner has no render tree; each
      // view's child owner tracks its own platform views.
      final root = PipelineOwner();
      addTearDown(root.dispose);
      const claim1 = Rect.fromLTWH(10, 20, 50, 40);
      const claim2 = Rect.fromLTWH(30, 40, 70, 60);
      final PipelineOwner owner1 = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(1)),
          _at(claim1, _hitTarget()),
        ]),
        parent: root,
      );
      final PipelineOwner owner2 = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(2)),
          _at(claim2, _hitTarget()),
        ]),
        parent: root,
      );
      final Float64List expected1 = _payload(<(int, List<Rect>)>[
        (1, <Rect>[claim1]),
      ]);
      final Float64List expected2 = _payload(<(int, List<Rect>)>[
        (2, <Rect>[claim2]),
      ]);
      expect(hasAttachedPlatformViews(root), isFalse);

      root.flushLayout();
      flushHitTestRegions(root);
      expect(debugLastHitTestRegionsFor(owner1), expected1);
      expect(debugLastHitTestRegionsFor(owner2), expected2);
      // An owner without a render tree reports its first child's regions.
      expect(debugLastHitTestRegionsFor(root), expected1);

      // With the flag off, the next flush clears every child owner.
      isAutomaticPointerInterceptorsEnabled = false;
      expect(debugLastHitTestRegionsFor(owner1), expected1);
      flushHitTestRegions(root);
      expect(debugLastHitTestRegionsFor(owner1), isNull);
      expect(debugLastHitTestRegionsFor(owner2), isNull);
      expect(debugLastHitTestRegionsFor(root), isNull);
    });

    test('flushHitTestRegions and debugLastHitTestRegionsFor reach views two owners down', () {
      final root = PipelineOwner();
      addTearDown(root.dispose);
      final middle = PipelineOwner();
      root.adoptChild(middle);
      addTearDown(() {
        root.dropChild(middle);
        middle.dispose();
      });
      const claim = Rect.fromLTWH(10, 20, 50, 40);
      final PipelineOwner leaf = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(1)),
          _at(claim, _hitTarget()),
        ]),
        parent: middle,
      );
      final Float64List expected = _payload(<(int, List<Rect>)>[
        (1, <Rect>[claim]),
      ]);
      expect(hasAttachedPlatformViews(root), isFalse);
      expect(hasAttachedPlatformViews(middle), isFalse);
      expect(hasAttachedPlatformViews(leaf), isTrue);

      root.flushLayout();
      flushHitTestRegions(root);
      expect(debugLastHitTestRegionsFor(leaf), expected);
      expect(debugLastHitTestRegionsFor(middle), expected);
      expect(debugLastHitTestRegionsFor(root), expected);

      isAutomaticPointerInterceptorsEnabled = false;
      flushHitTestRegions(root);
      expect(debugLastHitTestRegionsFor(leaf), isNull);
      expect(debugLastHitTestRegionsFor(root), isNull);
    });

    test('IgnorePointer and AbsorbPointer request visual updates only from the owner their '
        'platform views are attached to, and not while detached', () {
      var parentUpdates = 0;
      var childUpdates = 0;
      final parent = PipelineOwner(onNeedVisualUpdate: () => parentUpdates += 1);
      final child = PipelineOwner(onNeedVisualUpdate: () => childUpdates += 1);
      parent.adoptChild(child);
      final parentIgnorer = RenderIgnorePointer(ignoring: false);
      final parentAbsorber = RenderAbsorbPointer(absorbing: false);
      final childIgnorer = RenderIgnorePointer(ignoring: false);
      final childAbsorber = RenderAbsorbPointer(absorbing: false);
      parent.rootNode = _stack(<RenderBox>[parentIgnorer, parentAbsorber]);
      child.rootNode = _stack(<RenderBox>[_platformView(1), childIgnorer, childAbsorber]);
      addTearDown(() {
        child.rootNode = null;
        parent.rootNode = null;
        parent.dropChild(child);
        child.dispose();
        parent.dispose();
      });
      expect(hasAttachedPlatformViews(parent), isFalse);
      expect(hasAttachedPlatformViews(child), isTrue);

      // The parent owner's platform views are all in its child owner, so
      // nothing it owns can cover one.
      parentUpdates = 0;
      childUpdates = 0;
      parentIgnorer.ignoring = true;
      parentAbsorber.absorbing = true;
      expect((parentUpdates, childUpdates), (0, 0));

      childIgnorer.ignoring = true;
      childAbsorber.absorbing = true;
      expect((parentUpdates, childUpdates), (0, 2));

      // Moved out of the child owner, the same render objects request nothing.
      final childStack = child.rootNode! as RenderStack;
      childStack.remove(childIgnorer);
      childStack.remove(childAbsorber);
      expect(childIgnorer.owner, isNull);
      childUpdates = 0;
      childIgnorer.ignoring = false;
      childAbsorber.absorbing = false;
      expect((parentUpdates, childUpdates), (0, 0));
    });

    test('changing IgnorePointer.ignoring, SliverIgnorePointer.ignoring or '
        'AbsorbPointer.absorbing requests a visual update only while the pass can run', () {
      var visualUpdates = 0;
      final owner = PipelineOwner(onNeedVisualUpdate: () => visualUpdates += 1);
      final ignorer = RenderIgnorePointer(ignoring: false);
      final absorber = RenderAbsorbPointer(absorbing: false);
      final sliverIgnorer = RenderSliverIgnorePointer(ignoring: false);
      final PlatformViewRenderBox platformView = _platformView(1);
      final RenderStack root = _stack(<RenderBox>[
        platformView,
        ignorer,
        absorber,
        RenderViewport(
          crossAxisDirection: AxisDirection.right,
          offset: ViewportOffset.zero(),
          children: <RenderSliver>[sliverIgnorer],
        ),
      ]);
      owner.rootNode = root;
      addTearDown(() {
        owner.rootNode = null;
        owner.dispose();
      });
      // Without semantics, nothing else asks for a frame when these change.
      expect(owner.semanticsOwner, isNull);
      expect(hasAttachedPlatformViews(owner), isTrue);

      void toggleAll() {
        ignorer.ignoring = !ignorer.ignoring;
        absorber.absorbing = !absorber.absorbing;
        sliverIgnorer.ignoring = !sliverIgnorer.ignoring;
      }

      visualUpdates = 0;
      toggleAll();
      expect(visualUpdates, 3);
      toggleAll();
      expect(visualUpdates, 6);

      // Setting the current values again requests nothing.
      visualUpdates = 0;
      expect(ignorer.ignoring, isFalse);
      expect(absorber.absorbing, isFalse);
      expect(sliverIgnorer.ignoring, isFalse);
      ignorer.ignoring = false;
      absorber.absorbing = false;
      sliverIgnorer.ignoring = false;
      expect(visualUpdates, 0);

      // Not while the flag is off.
      isAutomaticPointerInterceptorsEnabled = false;
      toggleAll();
      expect(visualUpdates, 0);
      isAutomaticPointerInterceptorsEnabled = true;

      // Not off the web without the debug flag.
      if (!kIsWeb) {
        debugEnableHitTestRegionsOnAllPlatforms = false;
        toggleAll();
        expect(visualUpdates, 0);
        debugEnableHitTestRegionsOnAllPlatforms = true;
      }

      // Not while the only platform view is transparent.
      platformView.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      expect(hasAttachedPlatformViews(owner), isFalse);
      visualUpdates = 0;
      toggleAll();
      expect(visualUpdates, 0);

      platformView.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      visualUpdates = 0;
      toggleAll();
      expect(visualUpdates, 3);
    });

    test('requestHitTestRegionsUpdate requests a visual update only when enabled, supported, '
        'and owner has attached platform views', () {
      expect(() => requestHitTestRegionsUpdate(null), returnsNormally);

      var parentUpdates = 0;
      var childUpdates = 0;
      final parent = PipelineOwner(onNeedVisualUpdate: () => parentUpdates += 1);
      final child = PipelineOwner(onNeedVisualUpdate: () => childUpdates += 1);
      parent.adoptChild(child);
      final PlatformViewRenderBox pv = _platformView(
        1,
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      );
      final RenderStack childRoot = _stack(<RenderBox>[pv]);
      parent.rootNode = _stack(<RenderBox>[]);
      child.rootNode = childRoot;
      addTearDown(() {
        child.rootNode = null;
        parent.rootNode = null;
        parent.dropChild(child);
        child.dispose();
        parent.dispose();
      });

      int callAndCount(PipelineOwner target, {required bool isParent}) {
        parentUpdates = 0;
        childUpdates = 0;
        requestHitTestRegionsUpdate(target);
        return isParent ? parentUpdates : childUpdates;
      }

      // Neither owner has an interceptable platform view (parent has none,
      // child only has a transparent one).
      expect(hasAttachedPlatformViews(parent), isFalse);
      expect(hasAttachedPlatformViews(child), isFalse);
      expect(callAndCount(parent, isParent: true), 0);
      expect(callAndCount(child, isParent: false), 0);

      // Once the child's platform view becomes opaque, only the child owner
      // receives visual updates (parent still has none attached directly).
      pv.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      expect(hasAttachedPlatformViews(parent), isFalse);
      expect(hasAttachedPlatformViews(child), isTrue);
      expect(callAndCount(parent, isParent: true), 0);
      expect(childUpdates, 0);
      expect(callAndCount(child, isParent: false), 1);
      expect(parentUpdates, 0);

      // Translucent platform views also count as attached.
      pv.hitTestBehavior = PlatformViewHitTestBehavior.translucent;
      expect(callAndCount(child, isParent: false), 1);

      // Feature flag off suppresses visual updates.
      isAutomaticPointerInterceptorsEnabled = false;
      expect(callAndCount(child, isParent: false), 0);
      isAutomaticPointerInterceptorsEnabled = true;

      // Off the web without the debug flag suppresses visual updates.
      if (!kIsWeb) {
        debugEnableHitTestRegionsOnAllPlatforms = false;
        expect(callAndCount(child, isParent: false), 0);
        debugEnableHitTestRegionsOnAllPlatforms = true;
      }

      // Re-enabling everything resumes visual updates.
      expect(callAndCount(child, isParent: false), 1);

      // Switching back to transparent or detaching stops visual updates.
      pv.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      expect(callAndCount(child, isParent: false), 0);

      pv.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      expect(callAndCount(child, isParent: false), 1);
      childRoot.remove(pv);
      expect(hasAttachedPlatformViews(child), isFalse);
      expect(callAndCount(child, isParent: false), 0);
    });

    test('requestHitTestRegionsUpdate and pointer toggles handle null callbacks, disposed owners, '
        'and re-entrant detaches', () {
      // Owner with onNeedVisualUpdate == null and no manifold.
      final silentOwner = PipelineOwner();
      final silentIgnorer = RenderIgnorePointer(ignoring: false);
      final silentAbsorber = RenderAbsorbPointer(absorbing: false);
      silentOwner.rootNode = _stack(<RenderBox>[_platformView(1), silentIgnorer, silentAbsorber]);
      expect(hasAttachedPlatformViews(silentOwner), isTrue);
      expect(() => requestHitTestRegionsUpdate(silentOwner), returnsNormally);
      expect(() => silentIgnorer.ignoring = true, returnsNormally);
      expect(() => silentAbsorber.absorbing = true, returnsNormally);
      silentOwner.rootNode = null;
      silentOwner.dispose();

      // Rootless and disposed owners never invoke visual updates or throw.
      var disposedUpdates = 0;
      final disposedOwner = PipelineOwner(onNeedVisualUpdate: () => disposedUpdates += 1);
      expect(() => requestHitTestRegionsUpdate(disposedOwner), returnsNormally);
      expect(disposedUpdates, 0);
      disposedOwner.dispose();
      expect(() => requestHitTestRegionsUpdate(disposedOwner), returnsNormally);
      expect(disposedUpdates, 0);

      // Re-entrant onNeedVisualUpdate during hitTestBehavior transitions sees
      // updated tracking and can safely detach the platform view.
      var reentrantUpdates = 0;
      late final PipelineOwner reentrantOwner;
      final PlatformViewRenderBox pv = _platformView(2);
      final ignorer = RenderIgnorePointer(ignoring: false);
      final absorber = RenderAbsorbPointer(absorbing: false);
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 200, 200), pv),
        ignorer,
        absorber,
      ]);
      void Function()? onUpdate;
      reentrantOwner = createViewOwner(
        root,
        onNeedVisualUpdate: () {
          reentrantUpdates += 1;
          onUpdate?.call();
        },
      );
      addTearDown(() => onUpdate = null);

      void flushClean() => flushPipeline(reentrantOwner);

      flushClean();
      bool? trackedDuringTransparentCallback;
      onUpdate = () {
        onUpdate = null;
        trackedDuringTransparentCallback = hasAttachedPlatformViews(reentrantOwner);
        root.remove(pv);
      };
      pv.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      expect(trackedDuringTransparentCallback, isFalse);
      expect(attachedPlatformViewsFor(reentrantOwner), isEmpty);

      // Reattach as transparent, flush clean, transition to opaque, and detach
      // re-entrantly inside onNeedVisualUpdate.
      root.insert(_at(const Rect.fromLTWH(0, 0, 200, 200), pv));
      flushClean();
      expect(hasAttachedPlatformViews(reentrantOwner), isFalse);
      bool? trackedDuringOpaqueCallback;
      onUpdate = () {
        onUpdate = null;
        trackedDuringOpaqueCallback = hasAttachedPlatformViews(reentrantOwner);
        root.remove(pv);
      };
      pv.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      expect(trackedDuringOpaqueCallback, isTrue);
      expect(attachedPlatformViewsFor(reentrantOwner), isEmpty);

      // Reattach opaque; detaching inside onNeedVisualUpdate from an
      // IgnorePointer toggle suppresses a re-entrant AbsorbPointer toggle.
      root.insert(_at(const Rect.fromLTWH(0, 0, 200, 200), pv));
      flushClean();
      var ignorerCallbackRan = false;
      int? updatesFromAbsorber;
      onUpdate = () {
        onUpdate = null;
        ignorerCallbackRan = true;
        root.remove(pv);
        final beforeAbsorber = reentrantUpdates;
        absorber.absorbing = true;
        updatesFromAbsorber = reentrantUpdates - beforeAbsorber;
      };
      ignorer.ignoring = true;
      expect(ignorerCallbackRan, isTrue);
      expect(updatesFromAbsorber, 0);
      expect(hasAttachedPlatformViews(reentrantOwner), isFalse);
    });

    test('skips layout and compositingBits phases, and flushes during composite before semantics in later phases', () {
      final SemanticsHandle semantics = binding.ensureSemantics();
      addTearDown(semantics.dispose);
      enableTimelineCollection();

      const firstClaim = Rect.fromLTWH(10, 20, 100, 50);
      const secondClaim = Rect.fromLTWH(40, 60, 100, 50);
      final RenderBox annotatedTarget = _at(
        firstClaim,
        RenderSemanticsAnnotations(
          properties: const SemanticsProperties(label: 'tap', button: true),
          container: true,
          textDirection: TextDirection.ltr,
          child: _hitTarget(),
        ),
      );
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
        annotatedTarget,
      ]);

      // layout() defaults to EnginePhase.layout.
      layout(root);
      binding.pumpCompleteFrame();
      expect(rootRegions(), isNull);

      pumpFrame(phase: EnginePhase.compositingBits);
      binding.pumpCompleteFrame();
      expect(rootRegions(), isNull);

      void expectHitTestInsideCompositeBeforeSemantics() {
        final trackedBlocks = <TimedBlock>[
          for (final TimedBlock block in FlutterTimeline.debugCollect().timedBlocks)
            if (isHitTestRegionBlock(block) ||
                block.name == 'COMPOSITING' ||
                block.name == 'SEMANTICS (root)')
              block,
        ];
        // FlutterTimeline records blocks in finishSync() order, so a block
        // nested inside COMPOSITING finishes before COMPOSITING does.
        expect(
          trackedBlocks
              .map(
                (TimedBlock block) => isHitTestRegionBlock(block) ? 'HIT TEST REGIONS' : block.name,
              )
              .toList(),
          <String>['HIT TEST REGIONS', 'COMPOSITING', 'SEMANTICS (root)'],
        );
        final TimedBlock hitTest = trackedBlocks[0];
        final TimedBlock compositing = trackedBlocks[1];
        final TimedBlock semanticsBlock = trackedBlocks[2];
        expect(hitTest.start, greaterThanOrEqualTo(compositing.start));
        expect(hitTest.end, lessThanOrEqualTo(compositing.end));
        expect(semanticsBlock.start, greaterThanOrEqualTo(compositing.end));
      }

      FlutterTimeline.debugReset();
      pumpFrame(phase: EnginePhase.flushSemantics);
      expect(
        rootRegions(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[firstClaim]),
        ]),
      );
      expectHitTestInsideCompositeBeforeSemantics();

      (annotatedTarget.parentData! as StackParentData)
        ..left = secondClaim.left
        ..top = secondClaim.top;
      root.markNeedsLayout();
      FlutterTimeline.debugReset();
      pumpFrame(phase: EnginePhase.sendSemanticsUpdate);
      expect(
        rootRegions(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[secondClaim]),
        ]),
      );
      expectHitTestInsideCompositeBeforeSemantics();
    });

    test('transparent platform views are not tracked and skip the pass; '
        'translucent views are tracked', () {
      enableTimelineCollection();

      const claim = Rect.fromLTWH(10, 20, 100, 50);
      final PlatformViewRenderBox transparentPv = _platformView(
        1,
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      );

      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), transparentPv),
        _at(claim, _hitTarget()),
      ]);
      FlutterTimeline.debugReset();
      expect(regionsFor(root), isNull);
      expect(transparentPv.hitTest(BoxHitTestResult(), position: Offset.zero), isFalse);
      expect(attachedPlatformViewsFor(binding.rootPipelineOwner), isEmpty);
      expect(hasAttachedPlatformViews(binding.rootPipelineOwner), isFalse);
      expect(hitTestRegionTimelineCount(), 0);

      final PlatformViewRenderBox translucentPv = _platformView(
        2,
        hitTestBehavior: PlatformViewHitTestBehavior.translucent,
      );
      root.insert(_at(const Rect.fromLTWH(0, 0, 400, 400), translucentPv));
      expect(attachedPlatformViewsFor(binding.rootPipelineOwner), <PlatformViewRenderBox>[
        translucentPv,
      ]);
      expect(hasAttachedPlatformViews(binding.rootPipelineOwner), isTrue);
      FlutterTimeline.debugReset();
      expect(
        regionsAfterFrame(),
        _payload(<(int, List<Rect>)>[
          (2, <Rect>[claim]),
        ]),
      );
      final translucentResult = BoxHitTestResult();
      expect(translucentPv.hitTest(translucentResult, position: Offset.zero), isFalse);
      expect(translucentResult.path.map((HitTestEntry entry) => entry.target), <HitTestTarget>[
        translucentPv,
      ]);
      expect(hitTestRegionTimelineCount(), 1);

      // Detaching a transparent view leaves the translucent view registered.
      root.remove(transparentPv);
      expect(attachedPlatformViewsFor(binding.rootPipelineOwner), <PlatformViewRenderBox>[
        translucentPv,
      ]);

      root.remove(translucentPv);
      expect(attachedPlatformViewsFor(binding.rootPipelineOwner), isEmpty);
      expect(hasAttachedPlatformViews(binding.rootPipelineOwner), isFalse);
    });

    test(
      'toggling PlatformViewRenderBox.hitTestBehavior dynamically updates tracking and regions',
      () {
        enableTimelineCollection();

        const claim = Rect.fromLTWH(10, 20, 100, 50);
        final PlatformViewRenderBox pv1 = _platformView(1);
        final RenderStack root = _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), pv1),
          _at(claim, _hitTarget()),
        ]);
        final PipelineOwner owner = createViewOwner(root);

        final Float64List expected1 = _payload(<(int, List<Rect>)>[
          (1, <Rect>[claim]),
        ]);
        expect(attachedPlatformViewsFor(owner), <PlatformViewRenderBox>[pv1]);
        FlutterTimeline.debugReset();
        flushOwner(owner);
        expect(pv1.hitTest(BoxHitTestResult(), position: Offset.zero), isTrue);
        expect(debugLastHitTestRegionsFor(owner), expected1);
        expect(hitTestRegionTimelineCount(), 1);

        // Switching to transparent unregisters the view, clears the regions, and
        // skips the walk on this and subsequent flushes.
        pv1.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
        final transparentResult = BoxHitTestResult();
        expect(pv1.hitTest(transparentResult, position: Offset.zero), isFalse);
        expect(transparentResult.path, isEmpty);
        expect(attachedPlatformViewsFor(owner), isEmpty);
        expect(hasAttachedPlatformViews(owner), isFalse);
        FlutterTimeline.debugReset();
        flushOwner(owner);
        flushOwner(owner);
        expect(debugLastHitTestRegionsFor(owner), isNull);
        expect(hitTestRegionTimelineCount(), 0);

        // Switching back to opaque re-registers the view and resumes the walk.
        pv1.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
        expect(pv1.hitTest(BoxHitTestResult(), position: Offset.zero), isTrue);
        expect(attachedPlatformViewsFor(owner), <PlatformViewRenderBox>[pv1]);
        expect(hasAttachedPlatformViews(owner), isTrue);
        FlutterTimeline.debugReset();
        flushOwner(owner);
        expect(debugLastHitTestRegionsFor(owner), expected1);
        expect(hitTestRegionTimelineCount(), 1);

        // Switching between opaque and translucent (and setting the same value)
        // keeps the view registered once.
        pv1.hitTestBehavior = PlatformViewHitTestBehavior.translucent;
        final translucentResult = BoxHitTestResult();
        expect(pv1.hitTest(translucentResult, position: Offset.zero), isFalse);
        expect(translucentResult.path.map((HitTestEntry entry) => entry.target), <HitTestTarget>[
          pv1,
        ]);
        expect(attachedPlatformViewsFor(owner), <PlatformViewRenderBox>[pv1]);
        pv1.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
        pv1.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
        expect(pv1.hitTest(BoxHitTestResult(), position: Offset.zero), isTrue);
        expect(attachedPlatformViewsFor(owner), <PlatformViewRenderBox>[pv1]);

        // Multiple attached views are tracked independently by identity.
        final PlatformViewRenderBox pv2 = _platformView(2);
        root.insert(_at(const Rect.fromLTWH(0, 0, 300, 300), pv2));
        expect(attachedPlatformViewsFor(owner).toSet(), <PlatformViewRenderBox>{pv1, pv2});

        pv1.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
        expect(attachedPlatformViewsFor(owner), <PlatformViewRenderBox>[pv2]);
        root.remove(pv1);
        expect(attachedPlatformViewsFor(owner), <PlatformViewRenderBox>[pv2]);

        // Mutating hitTestBehavior while detached does not re-register or throw.
        pv1.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
        pv1.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
        expect(attachedPlatformViewsFor(owner), <PlatformViewRenderBox>[pv2]);

        root.remove(pv2);
        expect(attachedPlatformViewsFor(owner), isEmpty);
        expect(hasAttachedPlatformViews(owner), isFalse);
      },
    );

    test('detaching, mutating hitTestBehavior, and reattaching across pipeline owners keeps tracking accurate', () {
      enableTimelineCollection();

      const claim = Rect.fromLTWH(10, 20, 80, 40);
      final PlatformViewRenderBox pv = _platformView(5);
      final RenderStack root1 = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 300, 300), pv),
        _at(claim, _hitTarget()),
      ]);
      final RenderStack root2 = _stack(<RenderBox>[_at(claim, _hitTarget())]);
      final PipelineOwner owner1 = createViewOwner(root1);
      final PipelineOwner owner2 = createViewOwner(root2);

      final Float64List expected = _payload(<(int, List<Rect>)>[
        (5, <Rect>[claim]),
      ]);
      expect(attachedPlatformViewsFor(owner1), <PlatformViewRenderBox>[pv]);
      expect(attachedPlatformViewsFor(owner2), isEmpty);
      expect(hasAttachedPlatformViews(owner1), isTrue);
      expect(hasAttachedPlatformViews(owner2), isFalse);
      flushOwner(owner1);
      expect(debugLastHitTestRegionsFor(owner1), expected);

      // Opaque -> detach -> mutate to transparent while detached -> attach to owner2.
      root1.remove(pv);
      expect(attachedPlatformViewsFor(owner1), isEmpty);
      pv.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      root2.insert(_at(const Rect.fromLTWH(0, 0, 300, 300), pv));
      expect(attachedPlatformViewsFor(owner1), isEmpty);
      expect(attachedPlatformViewsFor(owner2), isEmpty);

      FlutterTimeline.debugReset();
      flushOwner(owner1);
      flushOwner(owner2);
      expect(debugLastHitTestRegionsFor(owner1), isNull);
      expect(debugLastHitTestRegionsFor(owner2), isNull);
      expect(hitTestRegionTimelineCount(), 0);

      // Transparent -> detach -> mutate to opaque while detached -> reattach to owner1.
      root2.remove(pv);
      expect(attachedPlatformViewsFor(owner2), isEmpty);
      pv.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      root1.insert(_at(const Rect.fromLTWH(0, 0, 300, 300), pv));
      expect(attachedPlatformViewsFor(owner1), <PlatformViewRenderBox>[pv]);
      expect(attachedPlatformViewsFor(owner2), isEmpty);

      flushOwner(owner1);
      flushOwner(owner2);
      expect(debugLastHitTestRegionsFor(owner1), expected);
      expect(debugLastHitTestRegionsFor(owner2), isNull);

      // Direct reparenting while opaque transfers tracking from owner1 to owner2.
      root1.remove(pv);
      root2.insert(_at(const Rect.fromLTWH(0, 0, 300, 300), pv));
      expect(attachedPlatformViewsFor(owner1), isEmpty);
      expect(attachedPlatformViewsFor(owner2), <PlatformViewRenderBox>[pv]);
      expect(hasAttachedPlatformViews(owner1), isFalse);
      expect(hasAttachedPlatformViews(owner2), isTrue);

      flushOwner(owner1);
      flushOwner(owner2);
      expect(debugLastHitTestRegionsFor(owner1), isNull);
      expect(debugLastHitTestRegionsFor(owner2), expected);
    });

    test(
      'RenderAndroidView tracking and hit-test regions follow construction and behavior toggles',
      () {
        enableTimelineCollection();

        const claim = Rect.fromLTWH(10, 20, 100, 50);
        final transparentView = RenderAndroidView(
          viewController: FakeAndroidViewController(11),
          hitTestBehavior: PlatformViewHitTestBehavior.transparent,
          gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
        );
        final opaqueView = RenderAndroidView(
          viewController: FakeAndroidViewController(12),
          hitTestBehavior: PlatformViewHitTestBehavior.opaque,
          gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
        );
        addTearDown(() {
          transparentView.dispose();
          opaqueView.dispose();
        });

        final RenderStack root = _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), transparentView),
          _at(claim, _hitTarget()),
        ]);
        final PipelineOwner owner = createViewOwner(root);

        // Constructed transparent (despite RenderAndroidView setting
        // hitTestBehavior twice before attach): excluded on attach and skips walk.
        expect(attachedPlatformViewsFor(owner), isEmpty);
        FlutterTimeline.debugReset();
        flushOwner(owner);
        expect(debugLastHitTestRegionsFor(owner), isNull);
        expect(hitTestRegionTimelineCount(), 0);

        // Toggle transparent -> opaque -> translucent -> transparent while attached.
        transparentView.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
        expect(attachedPlatformViewsFor(owner), <PlatformViewRenderBox>[transparentView]);
        final Float64List expected11 = _payload(<(int, List<Rect>)>[
          (11, <Rect>[claim]),
        ]);
        flushOwner(owner);
        expect(debugLastHitTestRegionsFor(owner), expected11);

        transparentView.hitTestBehavior = PlatformViewHitTestBehavior.translucent;
        expect(attachedPlatformViewsFor(owner), <PlatformViewRenderBox>[transparentView]);
        flushOwner(owner);
        expect(debugLastHitTestRegionsFor(owner), expected11);

        transparentView.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
        expect(attachedPlatformViewsFor(owner), isEmpty);
        flushOwner(owner);
        expect(debugLastHitTestRegionsFor(owner), isNull);

        // Detaching while transparent does not assert; attaching an opaque
        // RenderAndroidView registers it once and computes its regions.
        root.remove(transparentView);
        root.insert(_at(const Rect.fromLTWH(0, 0, 300, 300), opaqueView));
        expect(attachedPlatformViewsFor(owner), <PlatformViewRenderBox>[opaqueView]);
        final Float64List expected12 = _payload(<(int, List<Rect>)>[
          (12, <Rect>[claim]),
        ]);
        flushOwner(owner);
        expect(debugLastHitTestRegionsFor(owner), expected12);

        root.remove(opaqueView);
        expect(attachedPlatformViewsFor(owner), isEmpty);
      },
    );

    test('platform view registration and flushViewHitTestRegions enforce their invariants, '
        'and a view without an owner is skipped', () {
      const claim = Rect.fromLTWH(10, 20, 80, 40);
      final PlatformViewRenderBox pv1 = _platformView(1);
      final PlatformViewRenderBox pv2 = _platformView(2);
      final PipelineOwner owner1 = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), pv1),
          _at(claim, _hitTarget()),
        ]),
      );
      final PipelineOwner owner2 = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), pv2),
          _at(claim, _hitTarget()),
        ]),
      );
      final view2 = owner2.rootNode! as RenderView;
      flushPipeline(owner2);

      expect(hasAttachedPlatformViews(null), isFalse);

      // flushViewHitTestRegions rejects a RenderView owned by a different owner.
      final ui.Scene scene2 = view2.debugLayer!.buildScene(binding.createSceneBuilder());
      try {
        expect(() => flushViewHitTestRegions(owner1, view2, scene2), throwsAssertionError);
      } finally {
        scene2.dispose();
      }

      // Duplicate registration and unmatched unregistration fail assertions and
      // leave each owner's tracking as it was.
      expect(() => registerAttachedPlatformView(owner1, pv1), throwsAssertionError);
      expect(() => unregisterAttachedPlatformView(owner1, pv2), throwsAssertionError);
      expect(attachedPlatformViewsFor(owner1), <PlatformViewRenderBox>[pv1]);
      expect(attachedPlatformViewsFor(owner2), <PlatformViewRenderBox>[pv2]);

      // A standalone view that is later detached from its owner.
      var standaloneRenders = 0;
      final PlatformViewRenderBox standalonePv = _platformView(9);
      final PipelineOwner standaloneOwner = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), standalonePv),
          _at(claim, _hitTarget()),
        ]),
        onRender: (_) => standaloneRenders += 1,
      );
      final standaloneView = standaloneOwner.rootNode! as RenderView;
      flushPipeline(standaloneOwner);
      standaloneView.compositeFrame();
      expect(
        debugLastHitTestRegionsFor(standaloneOwner),
        _payload(<(int, List<Rect>)>[
          (9, <Rect>[claim]),
        ]),
      );
      expect(standaloneRenders, 1);

      // Detach the RenderView (and its platform view) from standaloneOwner.
      standaloneView.child = null;
      standaloneOwner.rootNode = null;
      expect(attachedPlatformViewsFor(standaloneOwner), isEmpty);
      expect(standaloneView.owner, isNull);

      // Flushing a view without an owner does nothing.
      final ui.Scene detachedScene = standaloneView.debugLayer!.buildScene(
        binding.createSceneBuilder(),
      );
      try {
        expect(() => flushViewHitTestRegions(null, standaloneView, detachedScene), returnsNormally);
      } finally {
        detachedScene.dispose();
      }

      // compositeFrame on a detached RenderView still renders.
      standaloneView.compositeFrame();
      expect(standaloneRenders, 2);
    });

    test('multi-view compositeFrame flushes each view independently when platform views toggle between transparent and opaque', () {
      const claim1 = Rect.fromLTWH(10, 20, 60, 40);
      const claim2 = Rect.fromLTWH(30, 50, 70, 50);
      final PlatformViewRenderBox pv1 = _platformView(
        1,
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      );
      final PlatformViewRenderBox pv2 = _platformView(2);
      final PipelineOwner owner1 = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), pv1),
          _at(claim1, _hitTarget()),
        ]),
        parent: binding.rootPipelineOwner,
      );
      final PipelineOwner owner2 = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), pv2),
          _at(claim2, _hitTarget()),
        ]),
        parent: binding.rootPipelineOwner,
      );

      final Float64List expected1 = _payload(<(int, List<Rect>)>[
        (1, <Rect>[claim1]),
      ]);
      final Float64List expected2 = _payload(<(int, List<Rect>)>[
        (2, <Rect>[claim2]),
      ]);

      // Frame 1: view1 is transparent (skipped), view2 is opaque (flushed).
      binding.pumpCompleteFrame();
      expect(debugLastHitTestRegionsFor(owner1), isNull);
      expect(debugLastHitTestRegionsFor(owner2), expected2);

      // Swap behaviors between the two views in the same frame: view1 starts
      // reporting while view2 is cleared.
      pv1.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
      pv2.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
      binding.pumpCompleteFrame();
      expect(debugLastHitTestRegionsFor(owner1), expected1);
      expect(debugLastHitTestRegionsFor(owner2), isNull);

      binding.pumpCompleteFrame();
      expect(debugLastHitTestRegionsFor(owner1), expected1);
      expect(debugLastHitTestRegionsFor(owner2), isNull);
    });

    test('RenderView.compositeFrame attaches computed hit-test regions to the rendered Scene before FlutterView.render', () {
      final events = <String>[];
      final attached = <(ui.Scene, Float64List?)>[];
      final renderedScenes = <ui.Scene>[];

      debugAttachHitTestRegionsToSceneOverride = (ui.Scene scene, Float64List? regions) {
        events.add('attach');
        attached.add((scene, regions));
      };
      addTearDown(() => debugAttachHitTestRegionsToSceneOverride = null);

      const claim = Rect.fromLTWH(10, 20, 100, 50);
      final PlatformViewRenderBox pv = _platformView(1);
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), pv),
        _at(claim, _hitTarget()),
      ]);
      final PipelineOwner owner = createViewOwner(
        root,
        onRender: (ui.Scene scene) {
          events.add('render');
          renderedScenes.add(scene);
        },
      );
      compositeOwner(owner);
      expect(events, <String>['attach', 'render']);
      expect(attached, hasLength(1));
      expect(renderedScenes, hasLength(1));
      expect(identical(attached.single.$1, renderedScenes.single), isTrue);
      expect(
        attached.single.$2,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[claim]),
        ]),
      );

      // Removing the platform view clears the scene's hit-test regions
      // (passing null or an empty Float64List) before _view.render runs.
      root.remove(pv);
      compositeOwner(owner);
      expect(events, <String>['attach', 'render', 'attach', 'render']);
      expect(attached, hasLength(2));
      expect(renderedScenes, hasLength(2));
      expect(identical(attached.last.$1, renderedScenes.last), isTrue);
      expect(attached.last.$2, anyOf(isNull, isEmpty));
    });

    test('disabling and re-enabling the flag across compositeFrame clears and re-attaches regions before render', () {
      enableTimelineCollection();

      final events = <String>[];
      final attached = <(ui.Scene, Float64List?)>[];
      debugAttachHitTestRegionsToSceneOverride = (ui.Scene scene, Float64List? regions) {
        events.add('attach');
        attached.add((scene, regions));
      };
      addTearDown(() => debugAttachHitTestRegionsToSceneOverride = null);

      const claim = Rect.fromLTWH(10, 20, 80, 40);
      final PlatformViewRenderBox pv = _platformView(1);
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 200, 200), pv),
        _at(claim, _hitTarget()),
      ]);
      final PipelineOwner owner = createViewOwner(root, onRender: (_) => events.add('render'));
      final Float64List expected = _payload(<(int, List<Rect>)>[
        (1, <Rect>[claim]),
      ]);

      FlutterTimeline.debugReset();
      compositeOwner(owner);
      expect(events, <String>['attach', 'render']);
      expect(debugLastHitTestRegionsFor(owner), expected);
      expect(attached.single.$2, expected);
      expect(hitTestRegionTimelineCount(), 1);

      // Turning the flag off and compositing clears cached state and attaches
      // null to the scene without running the walk.
      events.clear();
      attached.clear();
      FlutterTimeline.debugReset();
      isAutomaticPointerInterceptorsEnabled = false;
      compositeOwner(owner);
      expect(events, <String>['attach', 'render']);
      expect(debugLastHitTestRegionsFor(owner), isNull);
      expect(attached.single.$2, isNull);
      expect(hitTestRegionTimelineCount(), 0);

      // Re-enabling and compositing recomputes and attaches the regions before
      // render.
      events.clear();
      attached.clear();
      FlutterTimeline.debugReset();
      isAutomaticPointerInterceptorsEnabled = true;
      compositeOwner(owner);
      expect(events, <String>['attach', 'render']);
      expect(debugLastHitTestRegionsFor(owner), expected);
      expect(attached.single.$2, expected);
      expect(hitTestRegionTimelineCount(), 1);
    });

    test('debugLastHitTestRegionsFor traverses child owners even when parent has a rootNode, and clears when dropped', () {
      const claim = Rect.fromLTWH(10, 20, 80, 40);
      final PipelineOwner parentOwner = createViewOwner(
        _stack(<RenderBox>[_at(claim, _hitTarget())]),
        onRender: (_) {},
      );
      final PipelineOwner childOwner = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(1)),
          _at(claim, _hitTarget()),
        ]),
        onRender: (_) {},
      );
      parentOwner.adoptChild(childOwner);
      var childDropped = false;
      addTearDown(() {
        if (!childDropped) {
          parentOwner.dropChild(childOwner);
        }
      });

      final Float64List expected = _payload(<(int, List<Rect>)>[
        (1, <Rect>[claim]),
      ]);

      compositeOwner(parentOwner);
      compositeOwner(childOwner);
      expect(debugLastHitTestRegionsFor(childOwner), expected);
      expect(debugLastHitTestRegionsFor(parentOwner), expected);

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
      const claim1 = Rect.fromLTWH(10, 20, 80, 40);
      const claim2 = Rect.fromLTWH(30, 50, 70, 60);
      final PlatformViewRenderBox pv = _platformView(1);
      final RenderStack root1 = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 200, 200), pv),
        _at(claim1, _hitTarget()),
      ]);
      final RenderStack root2 = _stack(<RenderBox>[_at(claim2, _hitTarget())]);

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

      final Float64List expected1 = _payload(<(int, List<Rect>)>[
        (1, <Rect>[claim1]),
      ]);
      final Float64List expected2 = _payload(<(int, List<Rect>)>[
        (1, <Rect>[claim2]),
      ]);

      compositeOwner(owner1);
      compositeOwner(owner2);
      expect(attached1, <Float64List?>[expected1]);
      expect(attached2, <Float64List?>[null]);
      expect(debugLastHitTestRegionsFor(owner1), expected1);
      expect(debugLastHitTestRegionsFor(owner2), isNull);

      root1.remove(pv);
      root2.insert(_at(const Rect.fromLTWH(0, 0, 300, 300), pv));
      compositeOwner(owner1);
      compositeOwner(owner2);
      expect(attached1, <Float64List?>[expected1, null]);
      expect(attached2, <Float64List?>[null, expected2]);
      expect(debugLastHitTestRegionsFor(owner1), isNull);
      expect(debugLastHitTestRegionsFor(owner2), expected2);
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
      final PlatformViewRenderBox pv1 = _platformView(1);
      final ignorer = RenderIgnorePointer(ignoring: false, child: _hitTarget());
      final absorber = RenderAbsorbPointer(absorbing: false, child: ignorer);
      var visualUpdates = 0;
      final updateOwner = PipelineOwner(onNeedVisualUpdate: () => visualUpdates += 1);
      final RenderStack updateRoot = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(1)),
        _at(claim, absorber),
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
      expect(visualUpdates, 0);

      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 300, 300), pv1),
        _at(claim, _hitTarget()),
      ]);
      final PipelineOwner owner = createViewOwner(root);

      final Float64List expected = _payload(<(int, List<Rect>)>[
        (1, <Rect>[claim]),
      ]);
      final Float64List expectedSwapped = _payload(<(int, List<Rect>)>[
        (2, <Rect>[claim]),
      ]);

      // The platform view is opaque and attached, but marked invisible, so
      // hasAttachedPlatformViews returns false, hit-test mutators do not
      // request visual updates, and flushHitTestRegions / compositeFrame pay
      // zero walk cost and attach null.
      expect(attachedPlatformViewsFor(owner), <PlatformViewRenderBox>[pv1]);
      expect(hasAttachedPlatformViews(owner), isFalse);

      FlutterTimeline.debugReset();
      flushOwner(owner);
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
      flushOwner(owner);
      expect(debugLastHitTestRegionsFor(owner), expectedSwapped);
      expect(hitTestRegionTimelineCount(), 1);

      pv1.controller = FakePlatformViewController(1);
      expect(hasAttachedPlatformViews(owner), isFalse);
      FlutterTimeline.debugReset();
      flushOwner(owner);
      expect(debugLastHitTestRegionsFor(owner), isNull);
      expect(hitTestRegionTimelineCount(), 0);

      // Once viewId 1 becomes visible, the pass walks and reports regions.
      invisibleIds.remove(1);
      expect(hasAttachedPlatformViews(owner), isTrue);
      FlutterTimeline.debugReset();
      flushOwner(owner);
      expect(debugLastHitTestRegionsFor(owner), expected);
      expect(hitTestRegionTimelineCount(), 1);

      // Becoming invisible again clears with zero walk cost.
      invisibleIds.add(1);
      expect(hasAttachedPlatformViews(owner), isFalse);
      FlutterTimeline.debugReset();
      flushOwner(owner);
      flushOwner(owner);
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
      final Float64List expectedPv2 = _payload(<(int, List<Rect>)>[
        (2, <Rect>[claimOverPv2]),
      ]);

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
      );
      final PipelineOwner owner2 = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), pv2),
          _at(claim2, _hitTarget()),
        ]),
        parent: binding.rootPipelineOwner,
      );
      final Float64List expected2 = _payload(<(int, List<Rect>)>[
        (2, <Rect>[claim2]),
      ]);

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
        flushOwner(owner1);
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
      // tearDown restored the value the test started with, not a hardcoded
      // false.
      expect(restored, isTrue);
    });

    test('toggling the flag clears and restores every view on the next composited frame', () {
      const claim1 = Rect.fromLTWH(10, 20, 50, 40);
      const claim2 = Rect.fromLTWH(30, 40, 70, 60);
      final PipelineOwner owner1 = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(1)),
          _at(claim1, _hitTarget()),
        ]),
        parent: binding.rootPipelineOwner,
      );
      final PipelineOwner owner2 = createViewOwner(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(2)),
          _at(claim2, _hitTarget()),
        ]),
        parent: binding.rootPipelineOwner,
      );
      final Float64List expected1 = _payload(<(int, List<Rect>)>[
        (1, <Rect>[claim1]),
      ]);
      final Float64List expected2 = _payload(<(int, List<Rect>)>[
        (2, <Rect>[claim2]),
      ]);

      binding.pumpCompleteFrame();
      expect(debugLastHitTestRegionsFor(owner1), expected1);
      expect(debugLastHitTestRegionsFor(owner2), expected2);

      // true -> false: nothing changes until a frame is composited.
      isAutomaticPointerInterceptorsEnabled = false;
      expect(debugLastHitTestRegionsFor(owner1), expected1);
      expect(debugLastHitTestRegionsFor(owner2), expected2);
      binding.pumpCompleteFrame();
      expect(debugLastHitTestRegionsFor(owner1), isNull);
      expect(debugLastHitTestRegionsFor(owner2), isNull);

      // false -> true: a frame that stops at paint does not compute them.
      isAutomaticPointerInterceptorsEnabled = true;
      binding.phase = EnginePhase.paint;
      binding.pumpCompleteFrame();
      expect(debugLastHitTestRegionsFor(owner1), isNull);
      expect(debugLastHitTestRegionsFor(owner2), isNull);

      binding.phase = EnginePhase.composite;
      binding.pumpCompleteFrame();
      expect(debugLastHitTestRegionsFor(owner1), expected1);
      expect(debugLastHitTestRegionsFor(owner2), expected2);

      // Leave the flag off so that tearDown has something to restore.
      isAutomaticPointerInterceptorsEnabled = false;
      binding.pumpCompleteFrame();
      expect(debugLastHitTestRegionsFor(owner1), isNull);
      expect(debugLastHitTestRegionsFor(owner2), isNull);
    });
  });

  group('geometry', () {
    test('only content painted after and over a platform view claims, in physical pixels', () {
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);
      const overPlatformView = Rect.fromLTWH(10, 20, 100, 50);
      final Float64List? regions = regionsFor(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(10, 20, 80, 40), _hitTarget()), // Painted below it.
          _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(1)),
          _at(overPlatformView, _hitTarget()),
          _at(const Rect.fromLTWH(400, 400, 50, 50), _hitTarget()), // Beside it.
        ]),
      );
      expect(
        regions,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[overPlatformView]),
        ], scale: 2.0),
      );
    });

    test(
      'claims are transformed and clipped by ancestors, but not clipped to the platform view',
      () {
        // Sent whole even though it overhangs the platform view; the engine may
        // clip it.
        const overhangingClaim = Rect.fromLTWH(0, 0, 130, 130);
        final Float64List? regions = regionsFor(
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(100, 100, 50, 50), _platformView(1)),
            _at(overhangingClaim, _hitTarget()),
            // A 60x60 clip at (100, 100) around a 60x60 box translated by
            // (30, 30): only (130, 130)-(160, 160) remains visible.
            _at(
              const Rect.fromLTWH(100, 100, 60, 60),
              RenderClipRect(
                child: RenderTransform(
                  transform: Matrix4.translationValues(30, 30, 0),
                  child: _hitTarget(),
                ),
              ),
            ),
          ]),
        );
        expect(
          regions,
          _payload(<(int, List<Rect>)>[
            (1, <Rect>[overhangingClaim, const Rect.fromLTRB(130, 130, 160, 160)]),
          ]),
        );
      },
    );

    test('content clipped away entirely neither claims nor counts as a covered platform view', () {
      // Translates [child] out of its parent's bounds and clips it away.
      RenderBox clippedAway(RenderBox child) => RenderClipRect(
        child: RenderTransform(transform: Matrix4.translationValues(200, 200, 0), child: child),
      );
      final Float64List? regions = regionsFor(
        _stack(<RenderBox>[
          // Would be at (200, 200)-(250, 250) without the clip.
          _at(const Rect.fromLTWH(0, 0, 50, 50), clippedAway(_platformView(1))),
          _at(const Rect.fromLTWH(210, 210, 50, 50), _hitTarget()),
          _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(2)),
          // Would be at (210, 210)-(260, 260), over platform view 2, without
          // the clip.
          _at(const Rect.fromLTWH(10, 10, 50, 50), clippedAway(_hitTarget())),
        ]),
      );
      expect(regions, _payload(<(int, List<Rect>)>[(1, <Rect>[]), (2, <Rect>[])]));
    });

    test('empty platform views start no group and empty boxes claim nothing', () {
      final RenderStack root = _stack(<RenderBox>[
        _at(Rect.zero, _platformView(1)),
        _at(const Rect.fromLTWH(0, 0, 100, 50), _hitTarget()),
      ]);
      expect(regionsFor(root), isNull);

      root
        ..add(_at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(2)))
        ..add(_at(const Rect.fromLTWH(50, 50, 0, 0), _hitTarget()));
      expect(regionsAfterFrame(), _payload(<(int, List<Rect>)>[(2, <Rect>[])]));

      // Empty RenderCustomPaint skips painter and foregroundPainter hitTest,
      // while a zero-size box with a registered region visitor still claims a
      // non-empty padded local rect.
      final painter = _CountingHitTestPainter();
      final foregroundPainter = _CountingHitTestPainter();
      expect(
        regionsFor(
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(2)),
            for (final Size size in const <Size>[Size.zero, Size(0, 50), Size(50, 0)])
              _at(
                const Offset(50, 50) & size,
                RenderCustomPaint(painter: painter, foregroundPainter: foregroundPainter),
              ),
            _at(
              const Rect.fromLTWH(50, 50, 0, 0),
              _RegionHitTestBox(<Rect>[const Rect.fromLTRB(-10, -10, 10, 10)]),
            ),
          ]),
        ),
        _payload(<(int, List<Rect>)>[
          (2, <Rect>[const Rect.fromLTRB(40, 40, 60, 60)]),
        ]),
      );
      expect(painter.calls, 0);
      expect(foregroundPainter.calls, 0);
    });

    test('boxes scaled to zero or only touching a platform view edge claim nothing', () {
      const pvRect = Rect.fromLTRB(100, 100, 300, 300);
      const claim = Rect.fromLTWH(120, 120, 80, 40);
      final RenderStack root = _stack(<RenderBox>[
        _at(pvRect, _platformView(1)),
        // Non-empty boxes over the platform view collapsed by zero-scale or
        // singular 2D transforms.
        _at(
          claim,
          RenderTransform(transform: Matrix4.diagonal3Values(0, 1, 1), child: _hitTarget()),
        ),
        _at(
          claim,
          RenderTransform(transform: Matrix4.diagonal3Values(1, 0, 1), child: _hitTarget()),
        ),
        _at(
          claim,
          RenderTransform(
            transform: Matrix4(1, 1, 0, 0, 1, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1),
            child: _hitTarget(),
          ),
        ),
        _at(
          claim,
          RenderTransform(
            transform: Matrix4(0, 0, 1, 0, 0, 1, 0, 0, -1, 0, 0, 0, 0, 0, 0, 1),
            child: _hitTarget(),
          ),
        ),
        // Boxes sharing an exact edge or corner with pvRect, without interior overlap.
        _at(const Rect.fromLTRB(50, 100, 100, 300), _hitTarget()),
        _at(const Rect.fromLTRB(100, 50, 300, 100), _hitTarget()),
        _at(const Rect.fromLTRB(300, 100, 350, 300), _hitTarget()),
        _at(const Rect.fromLTRB(100, 300, 300, 350), _hitTarget()),
        _at(const Rect.fromLTRB(300, 300, 350, 350), _hitTarget()),
      ]);
      expect(regionsFor(root), _payload(<(int, List<Rect>)>[(1, <Rect>[])]));

      const onePixelOverlap = Rect.fromLTRB(299, 299, 350, 350);
      root.add(_at(onePixelOverlap, _hitTarget()));
      expect(
        regionsAfterFrame(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[onePixelOverlap]),
        ]),
      );

      // Zero-scaled or Matrix4.zero() platform views alone start no group.
      expect(
        regionsFor(
          _stack(<RenderBox>[
            _at(
              pvRect,
              RenderTransform(transform: Matrix4.diagonal3Values(0, 1, 1), child: _platformView(1)),
            ),
            _at(pvRect, RenderTransform(transform: Matrix4.zero(), child: _platformView(2))),
          ]),
        ),
        isNull,
      );

      // A zero-scaled platform view between PV1 and a later overlapping box
      // starts no group, so the box remains attributed to PV1.
      expect(
        regionsFor(
          _stack(<RenderBox>[
            _at(pvRect, _platformView(1)),
            _at(
              pvRect,
              RenderTransform(transform: Matrix4.diagonal3Values(0, 1, 1), child: _platformView(2)),
            ),
            _at(claim, _hitTarget()),
          ]),
        ),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[claim]),
        ]),
      );

      // An unlaid-out root RenderClipRect returns null without throwing inside
      // describeApproximatePaintClip.
      final PlatformViewRenderBox laidOutPv = _platformView(1);
      layout(laidOutPv);
      binding.renderView.child = null;
      final unlaidOutRoot = RenderClipRect(child: laidOutPv);
      final unlaidOutOwner = PipelineOwner()..rootNode = unlaidOutRoot;
      addTearDown(() {
        unlaidOutOwner.rootNode = null;
        unlaidOutRoot.child = null;
        unlaidOutOwner.dispose();
      });
      flushHitTestRegions(unlaidOutOwner);
      expect(debugLastHitTestRegionsFor(unlaidOutOwner), isNull);
    });

    test('claims are grouped under the platform view painted most recently before them', () {
      // Platform view 1 under a modal barrier and a dialog that contains
      // platform view 2.
      const buttonOverPv1 = Rect.fromLTWH(20, 30, 80, 40);
      const barrier = Rect.fromLTWH(0, 0, 800, 600);
      const dialogHeader = Rect.fromLTWH(100, 100, 200, 40);
      const buttonOverPv2 = Rect.fromLTWH(120, 160, 50, 30);
      // Painted after platform view 2 but only overlaps platform view 1; it is
      // still grouped under platform view 2, which is directly beneath it in
      // paint order.
      const onlyOverPv1 = Rect.fromLTWH(320, 20, 40, 40);
      final Float64List? regions = regionsFor(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
          _at(buttonOverPv1, _hitTarget()),
          _at(barrier, _hitTarget()),
          _at(dialogHeader, _hitTarget()),
          _at(const Rect.fromLTWH(100, 140, 200, 200), _platformView(2)),
          _at(buttonOverPv2, _hitTarget()),
          _at(onlyOverPv1, _hitTarget()),
        ]),
      );
      // PV1 group receives the barrier rect [0, 0, 800, 600], which
      // subsumes buttonOverPv1 and dialogHeader.
      expect(
        regions,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[barrier]),
          (2, <Rect>[buttonOverPv2, onlyOverPv1]),
        ]),
      );
    });

    test('claims and platform views map to their exact physical bounds under scaled, mirrored, '
        'rotated and perspective transforms, and singular or non-finite subtrees are skipped', () {
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);
      // Every rect below is in logical pixels; the root view scales it by the
      // device pixel ratio of 2.

      // Nested translations: (30, 40) + (10, 20) + (5, 5).
      const translatedClaim = Rect.fromLTWH(45, 65, 100, 50);
      // Mirrored horizontally about its center, so it covers its own slot.
      const mirroredClaim = Rect.fromLTWH(200, 20, 100, 40);
      // A 100x40 box at (100, 100) rotated by exactly 90 degrees about its
      // center (150, 120) becomes 40x100.
      const rotatedClaim = Rect.fromLTRB(130, 70, 170, 170);
      // A 100x40 box at the origin (so that no translation mixes into the
      // perspective entry) whose w grows from 1 at x = 0 to 2 at x = 100: x
      // maps to x / (1 + x / 100) and y to y / (1 + x / 100), so its bounds
      // are 50x40.
      const perspectiveClaim = Rect.fromLTWH(0, 0, 50, 40);
      final perspective = Matrix4.identity()..setEntry(3, 0, 0.01);
      final rotation = Matrix4(0, 1, 0, 0, -1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1);

      expect(
        regionsFor(
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
            _at(
              const Rect.fromLTWH(30, 40, 100, 50),
              RenderTransform(
                transform: Matrix4.translationValues(10, 20, 0),
                child: RenderTransform(
                  transform: Matrix4.translationValues(5, 5, 0),
                  child: _hitTarget(),
                ),
              ),
            ),
            _at(
              mirroredClaim,
              RenderTransform(
                transform: Matrix4.diagonal3Values(-1, 1, 1),
                alignment: Alignment.center,
                child: _hitTarget(),
              ),
            ),
            _at(
              const Rect.fromLTWH(100, 100, 100, 40),
              RenderTransform(
                transform: rotation,
                alignment: Alignment.center,
                child: _hitTarget(),
              ),
            ),
            _at(
              const Rect.fromLTWH(0, 0, 100, 40),
              RenderTransform(transform: perspective, child: _hitTarget()),
            ),
            // Singular subtree over the platform view claims nothing.
            _at(
              const Rect.fromLTWH(50, 300, 100, 40),
              RenderTransform(transform: Matrix4.diagonal3Values(0, 1, 1), child: _hitTarget()),
            ),
          ]),
        ),
        _payloadCloseTo(<(int, List<Rect>)>[
          (1, <Rect>[translatedClaim, mirroredClaim, rotatedClaim, perspectiveClaim]),
        ], scale: 2.0),
      );

      // Non-finite transforms cannot be inverted for RenderBox.hitTest without
      // triggering HitTestResult.pushTransform's assertion, so run the
      // non-finite subtree checks without the debug hit-test cross-check.
      debugCheckHitTestRegions = false;
      expect(
        regionsFor(
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
            _at(
              const Rect.fromLTWH(150, 300, 50, 50),
              RenderTransform(
                transform: Matrix4.translationValues(double.infinity, 0, 0),
                child: _hitTarget(),
              ),
            ),
            _at(
              const Rect.fromLTWH(250, 300, 50, 50),
              RenderTransform(
                transform: Matrix4.translationValues(0, double.nan, 0),
                child: _hitTarget(),
              ),
            ),
          ]),
        ),
        _payload(<(int, List<Rect>)>[(1, <Rect>[])], scale: 2.0),
      );
      debugCheckHitTestRegions = true;

      // A platform view mirrored vertically about its center still covers its
      // own slot and starts a group, while one under a non-finite translation
      // starts none.
      const claimOverMirroredPv = Rect.fromLTWH(150, 120, 40, 30);
      expect(
        regionsFor(
          _stack(<RenderBox>[
            _at(
              const Rect.fromLTWH(100, 100, 200, 100),
              RenderTransform(
                transform: Matrix4.diagonal3Values(1, -1, 1),
                alignment: Alignment.center,
                child: _platformView(2),
              ),
            ),
            _at(claimOverMirroredPv, _hitTarget()),
          ]),
        ),
        _payloadCloseTo(<(int, List<Rect>)>[
          (2, <Rect>[claimOverMirroredPv]),
        ], scale: 2.0),
      );
      debugCheckHitTestRegions = false;
      expect(
        regionsFor(
          _stack(<RenderBox>[
            _at(
              const Rect.fromLTWH(100, 100, 200, 100),
              RenderTransform(
                transform: Matrix4.translationValues(double.nan, 0, 0),
                child: _platformView(3),
              ),
            ),
          ]),
        ),
        isNull,
      );
      debugCheckHitTestRegions = true;
    });

    test('claims map to their exact bounds under chains of mirrors and non-uniform scales', () {
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);
      final mirrorX = Matrix4.diagonal3Values(-1, 1, 1);
      final mirrorY = Matrix4.diagonal3Values(1, -1, 1);
      final mirrorXY = Matrix4.diagonal3Values(-1, -1, 1);
      // Each case wraps a hit target filling the 40x20 slot at (100, 100) in
      // the given transforms, outermost first, each about its alignment (or
      // about the slot's origin when null). Expected rects are in logical
      // pixels.
      final cases = <(String, List<(Matrix4, Alignment?)>, Rect)>[
        (
          'non-uniform positive scale',
          <(Matrix4, Alignment?)>[(Matrix4.diagonal3Values(3, 0.5, 1), null)],
          const Rect.fromLTRB(100, 100, 220, 110),
        ),
        (
          'mirror then non-uniform scale',
          <(Matrix4, Alignment?)>[
            (mirrorX, Alignment.center),
            (Matrix4.diagonal3Values(0.5, 2, 1), null),
          ],
          const Rect.fromLTRB(120, 100, 140, 140),
        ),
        (
          'non-uniform scale then mirror',
          <(Matrix4, Alignment?)>[
            (Matrix4.diagonal3Values(2, 0.5, 1), null),
            (mirrorY, Alignment.center),
          ],
          const Rect.fromLTRB(100, 100, 180, 110),
        ),
        (
          'mirror about the center then about the origin',
          <(Matrix4, Alignment?)>[(mirrorX, Alignment.center), (mirrorX, null)],
          const Rect.fromLTRB(140, 100, 180, 120),
        ),
        (
          'mirror on one axis then the other',
          <(Matrix4, Alignment?)>[(mirrorX, Alignment.center), (mirrorY, null)],
          const Rect.fromLTRB(100, 80, 140, 100),
        ),
        (
          'mirror on both axes twice',
          <(Matrix4, Alignment?)>[(mirrorXY, Alignment.center), (mirrorXY, null)],
          const Rect.fromLTRB(140, 120, 180, 140),
        ),
      ];

      for (final (String description, List<(Matrix4, Alignment?)> chain, Rect expected) in cases) {
        RenderBox claim = _hitTarget();
        for (final (Matrix4 transform, Alignment? alignment) in chain.reversed) {
          claim = RenderTransform(transform: transform, alignment: alignment, child: claim);
        }
        expect(
          regionsFor(
            _stack(<RenderBox>[
              _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
              _at(const Rect.fromLTWH(100, 100, 40, 20), claim),
            ]),
          ),
          _payload(<(int, List<Rect>)>[
            (1, <Rect>[expected]),
          ], scale: 2.0),
          reason: description,
        );
      }
    });

    test('subtrees whose x and y scales multiply to zero or infinity claim nothing, while '
        'extreme scales with a finite non-zero product still claim', () {
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);
      Matrix4 scale(double x, double y) => Matrix4.diagonal3Values(x, y, 1);
      // Each case wraps a hit target filling the 20x20 slot at the origin (so
      // that even tiny scaled bounds are not absorbed by a translation) in the
      // given scales, outermost first. Every scale is finite and positive, but
      // together with the device pixel ratio of 2 the product of the x and y
      // scales can underflow to zero or overflow to infinity, which makes the
      // transform singular or non-finite. Expected rects are in logical pixels.
      final cases = <(String, List<Matrix4>, List<Rect>, bool)>[
        ('product underflows', <Matrix4>[scale(1e-200, 1e-200)], <Rect>[], true),
        // Nested subnormal scales invert to >1e160 and overflow in
        // BoxHitTestResult.addWithPaintTransform, triggering
        // HitTestResult.pushTransform's assertion during hitTest.
        (
          'product underflows across nested scales',
          <Matrix4>[scale(1e-160, 1e-160), scale(1e-160, 1e-160)],
          <Rect>[],
          false,
        ),
        // Overflowing scale products invert to NaN/Infinity in Matrix4.tryInvert,
        // which triggers HitTestResult.pushTransform's assertion during hitTest.
        ('product overflows', <Matrix4>[scale(1e300, 1e10)], <Rect>[], false),
        (
          'product overflows across nested scales',
          <Matrix4>[scale(1e200, 1), scale(1, 1e200)],
          <Rect>[],
          false,
        ),
        (
          'tiny product',
          <Matrix4>[scale(1e-150, 1e-150)],
          <Rect>[const Rect.fromLTRB(0, 0, 20 * 1e-150, 20 * 1e-150)],
          true,
        ),
        (
          'huge and tiny scales',
          <Matrix4>[scale(1e300, 1e-300)],
          // Clipped on the right to the 800x600 stack, which hit tests within
          // its bounds.
          <Rect>[const Rect.fromLTRB(0, 0, 800, 20 * 1e-300)],
          false,
        ),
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
          regionsFor(
            _stack(<RenderBox>[
              _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
              _at(const Rect.fromLTWH(0, 0, 20, 20), claim),
            ]),
          ),
          _payload(<(int, List<Rect>)>[(1, expectedRects)], scale: 2.0),
          reason: description,
        );
      }
      debugCheckHitTestRegions = true;
    });
  });

  group('claim rules', () {
    test('ignored, translucent and offstage content claims nothing', () {
      const overlay = Rect.fromLTWH(10, 20, 100, 50);
      final Float64List? regions = regionsFor(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
          _at(overlay, RenderIgnorePointer(child: _hitTarget())),
          _at(overlay, _hitTarget(behavior: HitTestBehavior.translucent)),
          _at(overlay, RenderOffstage(child: _hitTarget())),
          // Offstage platform views are not painted, so they start no group.
          _at(overlay, RenderOffstage(child: _platformView(2))),
        ]),
      );
      expect(regions, _payload(<(int, List<Rect>)>[(1, <Rect>[])]));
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
      expect(
        regionsFor(root),
        _payload(<(int, List<Rect>)>[
          (0, <Rect>[const Rect.fromLTRB(400, 0, 800, 200)]),
        ]),
      );

      // Scrolled back, the group paints platform view 1 before the hit target,
      // so the hit target's claim is attributed to platform view 1.
      viewport.offset = ViewportOffset.zero();
      expect(
        regionsAfterFrame(),
        _payload(<(int, List<Rect>)>[
          (0, <Rect>[]),
          (1, <Rect>[const Rect.fromLTRB(400, 0, 800, 500)]),
        ]),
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
        _payload(<(int, List<Rect>)>[
          (0, <Rect>[]),
          (1, <Rect>[const Rect.fromLTRB(400, 100, 800, 600), const Rect.fromLTRB(0, 0, 800, 100)]),
        ]),
      );

      // Scrolled past the header and the platform view 1 sliver, only the hit
      // target is painted, over platform view 0.
      viewport.offset = ViewportOffset.fixed(350);
      expect(
        regionsAfterFrame(),
        _payload(<(int, List<Rect>)>[
          (0, <Rect>[const Rect.fromLTRB(400, 0, 800, 250)]),
        ]),
      );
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
      const header = Rect.fromLTRB(0, 0, 800, 100);
      expect(
        regionsFor(root),
        _payload(<(int, List<Rect>)>[
          (0, <Rect>[]),
          (1, <Rect>[header]),
        ]),
      );

      // Toggling ignoring marks nothing as needing layout or paint; the next
      // frame's pass still sees the new value.
      ignorePointer.ignoring = false;
      expect(
        regionsAfterFrame(),
        _payload(<(int, List<Rect>)>[
          (0, <Rect>[]),
          (1, <Rect>[const Rect.fromLTRB(400, 100, 800, 600), header]),
        ]),
      );
    });

    test(
      'an AbsorbPointer claims its own bounds, instead of its children, only while absorbing',
      () {
        final absorber = RenderAbsorbPointer(absorbing: false, child: _gateChild());
        final RenderStack root = _gateOverPlatformView(absorber);
        expect(
          regionsFor(root),
          _payload(<(int, List<Rect>)>[
            (1, <Rect>[_gateChildRect]),
          ]),
        );

        // Toggling absorbing marks nothing as needing layout or paint; the next
        // frame's pass still sees the new value.
        absorber.absorbing = true;
        expect(
          regionsAfterFrame(),
          _payload(<(int, List<Rect>)>[
            (1, <Rect>[_gateRect]),
          ]),
        );
      },
    );

    test('a mouse region claims its own bounds only while it is opaque and its behavior is '
        'opaque, but its children claim either way', () {
      final mouseRegion = RenderMouseRegion(opaque: false, child: _gateChild());
      final RenderStack root = _gateOverPlatformView(mouseRegion);
      // Applied in order to the same mouse region, one frame each, so each
      // row also checks that the pass sees the values set since the last one.
      final cases = <(bool opaque, HitTestBehavior behavior, List<Rect> claimed)>[
        (false, HitTestBehavior.opaque, <Rect>[_gateChildRect]),
        // _gateRect subsumes _gateChildRect via containment deduplication.
        (true, HitTestBehavior.opaque, <Rect>[_gateRect]),
        (false, HitTestBehavior.opaque, <Rect>[_gateChildRect]),
        (true, HitTestBehavior.translucent, <Rect>[_gateChildRect]),
        (true, HitTestBehavior.deferToChild, <Rect>[_gateChildRect]),
        (false, HitTestBehavior.translucent, <Rect>[_gateChildRect]),
        (false, HitTestBehavior.deferToChild, <Rect>[_gateChildRect]),
        (true, HitTestBehavior.opaque, <Rect>[_gateRect]),
      ];
      final results = <String, Float64List?>{};
      final expected = <String, Float64List>{};
      for (final (bool opaque, HitTestBehavior behavior, List<Rect> claimed) in cases) {
        mouseRegion
          ..opaque = opaque
          ..hitTestBehavior = behavior;
        final description = '${results.length}: opaque: $opaque, $behavior';
        results[description] = results.isEmpty ? regionsFor(root) : regionsAfterFrame();
        expected[description] = _payload(<(int, List<Rect>)>[(1, claimed)]);
      }
      expect(results, expected);
    });

    test('whether a mouse region claims depends only on its own opaque, not on enclosing '
        'mouse regions, and platform views inside one that is not opaque still start groups', () {
      const innerOpaqueRegion = Rect.fromLTWH(30, 30, 50, 50);
      const overPv2 = Rect.fromLTWH(130, 130, 40, 40);
      const outerOpaqueRegion = Rect.fromLTWH(300, 300, 80, 80);
      final Float64List? regions = regionsFor(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
          _at(
            const Rect.fromLTWH(20, 20, 300, 300),
            RenderMouseRegion(
              opaque: false,
              child: _stack(<RenderBox>[
                _at(const Rect.fromLTWH(10, 10, 50, 50), RenderMouseRegion()),
                _at(const Rect.fromLTWH(100, 100, 150, 150), _platformView(2)),
                _at(const Rect.fromLTWH(110, 110, 40, 40), _hitTarget()),
              ]),
            ),
          ),
          _at(
            outerOpaqueRegion,
            RenderMouseRegion(
              child: _stack(<RenderBox>[
                _at(const Rect.fromLTWH(10, 10, 20, 20), RenderMouseRegion(opaque: false)),
              ]),
            ),
          ),
        ]),
      );
      expect(
        regions,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[innerOpaqueRegion]),
          (2, <Rect>[overPv2, outerOpaqueRegion]),
        ]),
      );
    });

    test('a platform view inside an ignoring IgnorePointer still starts a group', () {
      // The browser still sends it pointer events, so content painted over it
      // must claim them.
      const overlay = Rect.fromLTWH(25, 35, 100, 60);
      final Float64List? regions = regionsFor(
        _stack(<RenderBox>[
          _at(
            const Rect.fromLTWH(0, 0, 300, 300),
            RenderIgnorePointer(
              child: _stack(<RenderBox>[
                _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(1)),
                _at(const Rect.fromLTWH(10, 10, 80, 80), _hitTarget()), // Ignored.
              ]),
            ),
          ),
          _at(overlay, _hitTarget()),
        ]),
      );
      expect(
        regions,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[overlay]),
        ]),
      );

      // A second platform view inside an ignoring IgnorePointer over PV1 still
      // starts group 2; toggling ignoring to false re-enables claims on both.
      const ignoredBeforePv2 = Rect.fromLTWH(60, 60, 60, 40);
      const ignoredOverPv2 = Rect.fromLTWH(160, 160, 40, 40);
      const outerOverlay = Rect.fromLTWH(250, 250, 100, 100);
      final ignorer = RenderIgnorePointer(
        child: _stack(<RenderBox>[
          _at(const Rect.fromLTWH(10, 10, 60, 40), _hitTarget()),
          _at(const Rect.fromLTWH(100, 100, 150, 150), _platformView(2)),
          // Its own ignoring is false, but its ancestor's is true.
          _at(
            const Rect.fromLTWH(110, 110, 40, 40),
            RenderIgnorePointer(ignoring: false, child: _hitTarget()),
          ),
        ]),
      );
      final RenderStack nested = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
        _at(const Rect.fromLTWH(50, 50, 300, 300), ignorer),
        _at(outerOverlay, _hitTarget()),
      ]);
      expect(
        regionsFor(nested),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[]),
          (2, <Rect>[outerOverlay]),
        ]),
      );

      ignorer.ignoring = false;
      expect(
        regionsAfterFrame(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[ignoredBeforePv2]),
          (2, <Rect>[ignoredOverPv2, outerOverlay]),
        ]),
      );
    });

    test('an absorbing AbsorbPointer claims after its descendants, so a platform view inside it '
        'starts a group that holds the claim', () {
      const absorber = Rect.fromLTWH(100, 100, 200, 200);
      const barrier = Rect.fromLTWH(0, 0, 800, 600);
      RenderAbsorbPointer absorbingOver(int viewId) => RenderAbsorbPointer(
        child: _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(viewId)),
          _at(const Rect.fromLTWH(10, 10, 40, 40), _hitTarget()), // Absorbed.
        ]),
      );

      // PV2 inside the AbsorbPointer, over PV1: the AbsorbPointer's claim
      // covers PV2, so it lands in PV2's group rather than PV1's. The barrier
      // subsumes [absorber] via containment deduplication.
      expect(
        regionsFor(
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
            _at(absorber, absorbingOver(2)),
            _at(barrier, _hitTarget()),
          ]),
        ),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[]),
          (2, <Rect>[barrier]),
        ]),
      );

      // With no platform view painted before it, the AbsorbPointer still
      // covers the platform view inside it.
      expect(
        regionsFor(_stack(<RenderBox>[_at(absorber, absorbingOver(3))])),
        _payload(<(int, List<Rect>)>[
          (3, <Rect>[absorber]),
        ]),
      );
    });

    test('an absorbing AbsorbPointer and a CustomPaint foreground painter claim after the '
        'platform views in their subtree, and a background painter claims before them', () {
      // Each wrapper is laid out at wrapperRect, optionally over platform view
      // 1, and holds platform view 2 at (120, 120, 220, 220) followed by a hit
      // target at childRect.
      const wrapperRect = Rect.fromLTWH(100, 100, 200, 200);
      const childRect = Rect.fromLTWH(160, 160, 40, 40);
      const center = Offset(100, 100);
      final cases =
          <
            ({
              String description,
              RenderBox Function(RenderBox child) wrapper,
              bool claimsBefore,
              bool childClaims,
              bool claimsAfter,
            })
          >[
            (
              description: 'absorbing AbsorbPointer',
              wrapper: (RenderBox child) => RenderAbsorbPointer(child: child),
              claimsBefore: false,
              childClaims: false,
              claimsAfter: true,
            ),
            (
              description: 'AbsorbPointer that is not absorbing',
              wrapper: (RenderBox child) => RenderAbsorbPointer(absorbing: false, child: child),
              claimsBefore: false,
              childClaims: true,
              claimsAfter: false,
            ),
            (
              description: 'absorbing AbsorbPointer subclass whose hitTestSelf returns true',
              wrapper: (RenderBox child) => _SelfHitTestAbsorbPointer(child: child),
              claimsBefore: false,
              childClaims: false,
              claimsAfter: true,
            ),
            (
              description: 'non-absorbing AbsorbPointer subclass whose hitTestSelf returns true',
              wrapper: (RenderBox child) =>
                  _SelfHitTestAbsorbPointer(absorbing: false, child: child),
              claimsBefore: true,
              childClaims: true,
              claimsAfter: false,
            ),
            (
              description: 'ignoring IgnorePointer subclass whose hitTestSelf returns true',
              wrapper: (RenderBox child) => _SelfHitTestIgnorePointer(child: child),
              claimsBefore: false,
              childClaims: false,
              claimsAfter: false,
            ),
            (
              description: 'non-ignoring IgnorePointer subclass whose hitTestSelf returns true',
              wrapper: (RenderBox child) =>
                  _SelfHitTestIgnorePointer(ignoring: false, child: child),
              claimsBefore: true,
              childClaims: true,
              claimsAfter: false,
            ),
            (
              description: 'CustomPaint painter',
              wrapper: (RenderBox child) =>
                  RenderCustomPaint(painter: const _PointHitTestPainter(center), child: child),
              claimsBefore: true,
              childClaims: true,
              claimsAfter: false,
            ),
            (
              description: 'CustomPaint foregroundPainter',
              wrapper: (RenderBox child) => RenderCustomPaint(
                foregroundPainter: const _PointHitTestPainter(center),
                child: child,
              ),
              claimsBefore: false,
              childClaims: true,
              claimsAfter: true,
            ),
            (
              description: 'CustomPaint painter and foregroundPainter',
              wrapper: (RenderBox child) => RenderCustomPaint(
                painter: const _PointHitTestPainter(center),
                foregroundPainter: const _PointHitTestPainter(center),
                child: child,
              ),
              claimsBefore: true,
              childClaims: true,
              claimsAfter: true,
            ),
            (
              description: 'CustomPaint foregroundPainter that misses the center',
              wrapper: (RenderBox child) => RenderCustomPaint(
                foregroundPainter: const _PointHitTestPainter(Offset.zero),
                child: child,
              ),
              claimsBefore: false,
              childClaims: true,
              claimsAfter: false,
            ),
            // Claims pre-order only, not a second time after its subtree.
            (
              description: 'opaque Listener',
              wrapper: (RenderBox child) =>
                  RenderPointerListener(behavior: HitTestBehavior.opaque, child: child),
              claimsBefore: true,
              childClaims: true,
              claimsAfter: false,
            ),
          ];
      final results = <String, Float64List?>{};
      final expected = <String, Float64List>{};
      for (final c in cases) {
        // _PointHitTestPainter only accepts its single center pixel rather than
        // its full box bounds, so disable the cross-check on CustomPaint cases.
        debugCheckHitTestRegions = !c.description.startsWith('CustomPaint');
        for (final underPlatformView in <bool>[true, false]) {
          final RenderBox wrapper = c.wrapper(
            _stack(<RenderBox>[
              _at(const Rect.fromLTWH(20, 20, 100, 100), _platformView(2)),
              _at(const Rect.fromLTWH(60, 60, 40, 40), _hitTarget()),
            ]),
          );
          final description = '${c.description}, over platform view 1: $underPlatformView';
          results[description] = regionsFor(
            _stack(<RenderBox>[
              if (underPlatformView) _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
              _at(wrapperRect, wrapper),
            ]),
          );
          // Without platform view 1, nothing is painted under the wrapper
          // before platform view 2, so only claims made after it remain. When
          // [c.claimsAfter] is true, [wrapperRect] subsumes [childRect].
          expected[description] = _payload(<(int, List<Rect>)>[
            if (underPlatformView) (1, <Rect>[if (c.claimsBefore) wrapperRect]),
            (
              2,
              <Rect>[
                if (c.childClaims && !c.claimsAfter) childRect,
                if (c.claimsAfter) wrapperRect,
              ],
            ),
          ]);
        }
      }
      debugCheckHitTestRegions = true;
      expect(results, expected);
    });

    test('nested claims made after a subtree land in paint order in the group of the last '
        'platform view painted before them', () {
      // _PointHitTestPainter only hits its center pixel (outside PV2).
      debugCheckHitTestRegions = false;
      const foregroundRect = Rect.fromLTWH(50, 50, 300, 300);
      const siblingRect = Rect.fromLTWH(360, 0, 40, 40);
      final Float64List? regions = regionsFor(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
          _at(
            foregroundRect,
            RenderCustomPaint(
              foregroundPainter: const _PointHitTestPainter(Offset(150, 150)),
              child: _stack(<RenderBox>[
                // At (50, 50, 150, 150).
                _at(const Rect.fromLTWH(0, 0, 100, 100), _platformView(2)),
                _at(
                  const Rect.fromLTWH(50, 50, 100, 100),
                  RenderAbsorbPointer(
                    child: _stack(<RenderBox>[
                      // At (100, 100, 150, 150).
                      _at(const Rect.fromLTWH(0, 0, 50, 50), _platformView(3)),
                      // At (150, 150, 200, 200). Pointer events cannot reach
                      // this absorber, so it claims nothing.
                      _at(
                        const Rect.fromLTWH(50, 50, 50, 50),
                        RenderAbsorbPointer(child: _platformView(4)),
                      ),
                    ]),
                  ),
                ),
                // Only covers platform view 1, but is painted after platform
                // view 4.
                _at(const Rect.fromLTWH(200, 200, 50, 50), _hitTarget()),
              ]),
            ),
          ),
          _at(siblingRect, RenderAbsorbPointer(child: _platformView(5))),
        ]),
      );
      // In group 4, foregroundRect subsumes the inner absorber and hit-target
      // claims; siblingRect follows platform view 5 in group 5.
      expect(
        regions,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[]),
          (2, <Rect>[]),
          (3, <Rect>[]),
          (4, <Rect>[foregroundRect]),
          (5, <Rect>[siblingRect]),
        ]),
      );
    });

    test('an absorbing AbsorbPointer claims its own clipped and transformed bounds after a '
        'scaled subtree', () {
      // The clip is the 200x200 box at (50, 50). The AbsorbPointer is shifted
      // by (20, 30) inside it, and the platform view inside the AbsorbPointer
      // is scaled down by half.
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
        _at(
          const Rect.fromLTWH(50, 50, 200, 200),
          RenderClipRect(
            child: RenderTransform(
              transform: Matrix4.translationValues(20, 30, 0),
              child: RenderAbsorbPointer(
                child: RenderTransform(
                  transform: Matrix4.diagonal3Values(0.5, 0.5, 1),
                  child: _stack(<RenderBox>[
                    _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(2)),
                  ]),
                ),
              ),
            ),
          ),
        ),
      ]);
      expect(
        regionsFor(root),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[]),
          // (70, 80, 270, 280) clipped to (50, 50, 250, 250), not the
          // platform view's scaled-down (70, 80, 170, 180).
          (2, <Rect>[const Rect.fromLTRB(70, 80, 250, 250)]),
        ]),
      );
    });

    test('an absorbing AbsorbPointer under an ignoring IgnorePointer or absorbing AbsorbPointer '
        'does not claim its own bounds', () {
      const outerAbsorber = Rect.fromLTWH(200, 200, 150, 150);
      final Float64List? regions = regionsFor(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
          _at(
            const Rect.fromLTWH(0, 0, 200, 200),
            RenderIgnorePointer(
              child: _stack(<RenderBox>[
                _at(
                  const Rect.fromLTWH(10, 10, 100, 100),
                  RenderAbsorbPointer(child: _hitTarget()),
                ),
                _at(
                  const Rect.fromLTWH(120, 10, 60, 60),
                  RenderAbsorbPointer(child: _platformView(2)),
                ),
              ]),
            ),
          ),
          _at(
            outerAbsorber,
            RenderAbsorbPointer(
              child: _stack(<RenderBox>[
                _at(const Rect.fromLTWH(10, 10, 50, 50), RenderAbsorbPointer(child: _hitTarget())),
              ]),
            ),
          ),
        ]),
      );
      expect(
        regions,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[]),
          (2, <Rect>[outerAbsorber]),
        ]),
      );
    });

    test('descendants of a render object registered via registerHitTestRegionChildrenFilter '
        'claim nothing while false, but platform views among them still start groups', () {
      const opaqueOverPv1 = Rect.fromLTWH(60, 60, 60, 40);
      const opaqueOverPv2 = Rect.fromLTWH(160, 160, 40, 40);
      final gate = _RenderChildHitTestGate(
        childrenHitTestable: false,
        behavior: HitTestBehavior.translucent,
        child: _stack(<RenderBox>[
          _at(const Rect.fromLTWH(10, 10, 60, 40), _hitTarget()),
          _at(const Rect.fromLTWH(100, 100, 150, 150), _platformView(2)),
          _at(const Rect.fromLTWH(110, 110, 40, 40), _hitTarget()),
        ]),
      );
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
        _at(const Rect.fromLTWH(50, 50, 300, 300), gate),
      ]);

      expect(regionsFor(root), _payload(<(int, List<Rect>)>[(1, <Rect>[]), (2, <Rect>[])]));

      gate.childrenHitTestable = true;
      expect(
        regionsAfterFrame(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[opaqueOverPv1]),
          (2, <Rect>[opaqueOverPv2]),
        ]),
      );

      gate.childrenHitTestable = false;
      expect(regionsAfterFrame(), _payload(<(int, List<Rect>)>[(1, <Rect>[]), (2, <Rect>[])]));

      // Also gates descendants when registered on a non-RenderBox (RenderSliver).
      // The stock _sliver does not mirror the hook in its hitTest.
      debugCheckHitTestRegions = false;
      var sliverChildrenHitTestable = false;
      final RenderSliver sliver = _sliver(
        150,
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(10, 10, 40, 30), _hitTarget()),
          _at(const Rect.fromLTWH(0, 50, 100, 100), _platformView(3)),
          _at(const Rect.fromLTWH(10, 60, 40, 30), _hitTarget()),
        ]),
      );
      registerHitTestRegionChildrenFilter(sliver, () => sliverChildrenHitTestable);
      final viewport = RenderViewport(
        crossAxisDirection: AxisDirection.right,
        offset: ViewportOffset.zero(),
        children: <RenderSliver>[sliver],
      );
      expect(
        regionsFor(
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
            _at(const Rect.fromLTWH(0, 0, 400, 400), viewport),
          ]),
        ),
        _payload(<(int, List<Rect>)>[(1, <Rect>[]), (3, <Rect>[])]),
      );
      sliverChildrenHitTestable = true;
      expect(
        regionsAfterFrame(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[const Rect.fromLTWH(10, 10, 40, 30)]),
          (3, <Rect>[const Rect.fromLTWH(10, 60, 40, 30)]),
        ]),
      );
    });

    test('a non-ignoring IgnorePointer or non-absorbing AbsorbPointer under an ignoring '
        'IgnorePointer does not let content claim', () {
      const overlay = Rect.fromLTWH(250, 250, 100, 100);
      final Float64List? regions = regionsFor(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
          _at(
            const Rect.fromLTWH(0, 0, 300, 300),
            RenderIgnorePointer(
              child: _stack(<RenderBox>[
                _at(
                  const Rect.fromLTWH(10, 10, 50, 50),
                  RenderAbsorbPointer(absorbing: false, child: _hitTarget()),
                ),
                _at(
                  const Rect.fromLTWH(70, 70, 50, 50),
                  RenderIgnorePointer(ignoring: false, child: _hitTarget()),
                ),
                // Painted after both, but still under the ignoring IgnorePointer.
                _at(const Rect.fromLTWH(130, 130, 50, 50), _hitTarget()),
              ]),
            ),
          ),
          _at(overlay, _hitTarget()),
        ]),
      );
      expect(
        regions,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[overlay]),
        ]),
      );
    });

    test('toggling an IgnorePointer between frames toggles whether its child claims', () {
      const button = Rect.fromLTWH(40, 50, 60, 30);
      const sibling = Rect.fromLTWH(200, 200, 50, 50);
      final ignorer = RenderIgnorePointer(child: _hitTarget());
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
        _at(button, RenderAbsorbPointer(absorbing: false, child: ignorer)),
        _at(sibling, _hitTarget()),
      ]);
      expect(
        regionsFor(root),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[sibling]),
        ]),
      );

      ignorer.ignoring = false;
      expect(
        regionsAfterFrame(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[button, sibling]),
        ]),
      );

      ignorer.ignoring = true;
      expect(
        regionsAfterFrame(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[sibling]),
        ]),
      );
    });

    test('transparent platform views do not start a group or absorb claims from earlier platform views', () {
      const claimOverPv1AndPv2 = Rect.fromLTWH(120, 10, 50, 50);
      const claimOnlyOverPv2 = Rect.fromLTWH(250, 10, 50, 50);
      const claimOverPv3 = Rect.fromLTWH(10, 310, 50, 50);
      final PlatformViewRenderBox pv1 = _platformView(1);
      final PlatformViewRenderBox pv2 = _platformView(
        2,
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      );
      final PlatformViewRenderBox pv3 = _platformView(
        3,
        hitTestBehavior: PlatformViewHitTestBehavior.translucent,
      );
      final Float64List? regions = regionsFor(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 200, 200), pv1),
          _at(const Rect.fromLTWH(100, 0, 300, 200), pv2),
          _at(claimOverPv1AndPv2, _hitTarget()),
          _at(claimOnlyOverPv2, _hitTarget()),
          _at(const Rect.fromLTWH(0, 300, 200, 200), pv3),
          _at(claimOverPv3, _hitTarget()),
        ]),
      );
      expect(attachedPlatformViewsFor(binding.rootPipelineOwner).toSet(), <PlatformViewRenderBox>{
        pv1,
        pv3,
      });
      expect(
        regions,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[claimOverPv1AndPv2]),
          (3, <Rect>[claimOverPv3]),
        ]),
      );
    });

    test('computeHitTestRegions skips transparent platform views as root and inside IgnorePointer or AbsorbPointer', () {
      // Direct call on a transparent platform view root returns null, while an
      // opaque root starts an empty group.
      final PlatformViewRenderBox transparentRoot = _platformView(
        1,
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      );
      layout(transparentRoot);
      expect(computeHitTestRegions(transparentRoot), isNull);

      final PlatformViewRenderBox opaqueRoot = _platformView(2);
      layout(opaqueRoot);
      expect(computeHitTestRegions(opaqueRoot), _payload(<(int, List<Rect>)>[(2, <Rect>[])]));

      // Transparent platform view alone inside IgnorePointer returns null even
      // when computeHitTestRegions is called directly (bypassing PipelineOwner).
      final RenderStack onlyTransparent = _stack(<RenderBox>[
        _at(
          const Rect.fromLTWH(0, 0, 300, 300),
          RenderIgnorePointer(
            child: _stack(<RenderBox>[
              _at(
                const Rect.fromLTWH(0, 0, 300, 300),
                _platformView(3, hitTestBehavior: PlatformViewHitTestBehavior.transparent),
              ),
            ]),
          ),
        ),
        _at(const Rect.fromLTWH(20, 20, 80, 40), _hitTarget()),
      ]);
      layout(onlyTransparent);
      expect(computeHitTestRegions(onlyTransparent), isNull);

      // Transparent platform views inside an absorbing AbsorbPointer or
      // ignoring IgnorePointer after PV1 do not start a group or claim on PV1,
      // so later content remains attributed to PV1.
      const absorberRect = Rect.fromLTWH(100, 100, 200, 200);
      const barrier = Rect.fromLTWH(0, 0, 800, 600);
      final RenderStack mixed = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
        _at(
          absorberRect,
          RenderAbsorbPointer(
            child: _stack(<RenderBox>[
              _at(
                const Rect.fromLTWH(0, 0, 200, 200),
                _platformView(4, hitTestBehavior: PlatformViewHitTestBehavior.transparent),
              ),
              _at(const Rect.fromLTWH(10, 10, 40, 40), _hitTarget()),
            ]),
          ),
        ),
        _at(
          const Rect.fromLTWH(0, 0, 200, 200),
          RenderIgnorePointer(
            child: _stack(<RenderBox>[
              _at(
                const Rect.fromLTWH(0, 0, 200, 200),
                _platformView(5, hitTestBehavior: PlatformViewHitTestBehavior.transparent),
              ),
            ]),
          ),
        ),
        // Direct transparent platform view over PV1 neither starts a group nor
        // claims a rect on PV1.
        _at(
          const Rect.fromLTWH(10, 10, 50, 50),
          _platformView(6, hitTestBehavior: PlatformViewHitTestBehavior.transparent),
        ),
        _at(barrier, _hitTarget()),
      ]);
      layout(mixed);
      // PV1 group receives [barrier], which subsumes [absorberRect].
      expect(
        computeHitTestRegions(mixed),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[barrier]),
        ]),
      );
    });

    test('computeHitTestRegions skips a PlatformViewRenderBox whose hitTestSelf returns false', () {
      final nonHitTestableRoot = _NonHitTestablePlatformViewRenderBox(
        controller: FakePlatformViewController(1),
      );
      layout(nonHitTestableRoot);
      expect(computeHitTestRegions(nonHitTestableRoot), isNull);

      const claimOverPv1AndPv2 = Rect.fromLTWH(120, 10, 50, 50);
      const claimOnlyOverPv2 = Rect.fromLTWH(250, 10, 50, 50);
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(1)),
        _at(
          const Rect.fromLTWH(100, 0, 300, 200),
          _NonHitTestablePlatformViewRenderBox(controller: FakePlatformViewController(2)),
        ),
        _at(claimOverPv1AndPv2, _hitTarget()),
        _at(claimOnlyOverPv2, _hitTarget()),
      ]);
      layout(root);
      expect(
        computeHitTestRegions(root),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[claimOverPv1AndPv2]),
        ]),
      );
    });

    test('computeHitTestRegions treats PlatformViewRenderBox as a leaf without invoking hooks', () {
      final calledHooks = <String>[];
      final PlatformViewRenderBox opaquePv = _platformView(1);
      final PlatformViewRenderBox transparentPv = _platformView(
        2,
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      );
      for (final (String label, PlatformViewRenderBox pv) in <(String, PlatformViewRenderBox)>[
        ('opaque', opaquePv),
        ('transparent', transparentPv),
      ]) {
        registerHitTestRegionChildrenFilter(pv, () {
          calledHooks.add('$label:childrenFilter');
          return false;
        });
        registerHitTestRegionOutsideBoundsFilter(pv, () {
          calledHooks.add('$label:outsideBounds');
          return true;
        });
        registerHitTestRegionPaintOrderVisitor(pv, (_) {
          calledHooks.add('$label:paintOrder');
        });
        registerHitTestRegionVisitor(pv, (_) {
          calledHooks.add('$label:preOrder');
        });
        registerPostOrderHitTestRegionVisitor(pv, (_) {
          calledHooks.add('$label:postOrder');
        });
      }
      const claim = Rect.fromLTWH(10, 10, 50, 50);
      expect(
        regionsFor(
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(0, 0, 200, 200), opaquePv),
            _at(const Rect.fromLTWH(20, 20, 100, 100), transparentPv),
            _at(claim, _hitTarget()),
          ]),
        ),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[claim]),
        ]),
      );
      expect(calledHooks, isEmpty);
    });

    test(
      'empty, zero-sized, and unlaid-out IgnorePointer and AbsorbPointer handle boundaries cleanly',
      () {
        // Unlaid-out pointers passed directly return null without throwing.
        final unlaidOutAbsorber = RenderAbsorbPointer();
        final unlaidOutIgnorer = RenderIgnorePointer();
        addTearDown(() {
          unlaidOutAbsorber.dispose();
          unlaidOutIgnorer.dispose();
        });
        expect(computeHitTestRegions(unlaidOutAbsorber), isNull);
        expect(computeHitTestRegions(unlaidOutIgnorer), isNull);

        const childlessAbsorberRect = Rect.fromLTWH(20, 20, 80, 40);
        final Float64List? regions = regionsFor(
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(1)),
            // Zero-sized absorbing AbsorbPointer claims nothing.
            _at(const Rect.fromLTWH(50, 50, 0, 0), RenderAbsorbPointer()),
            // Childless absorbing AbsorbPointer with non-zero size still claims.
            _at(childlessAbsorberRect, RenderAbsorbPointer()),
            // Childless non-absorbing AbsorbPointer and IgnorePointers claim nothing.
            _at(const Rect.fromLTWH(120, 20, 80, 40), RenderAbsorbPointer(absorbing: false)),
            _at(const Rect.fromLTWH(120, 80, 80, 40), RenderIgnorePointer()),
            _at(const Rect.fromLTWH(120, 140, 80, 40), RenderIgnorePointer(ignoring: false)),
          ]),
        );
        expect(
          regions,
          _payload(<(int, List<Rect>)>[
            (1, <Rect>[childlessAbsorberRect]),
          ]),
        );
      },
    );

    test('an absorbing AbsorbPointer inside a non-absorbing AbsorbPointer claims its bounds until '
        'the outer absorbs', () {
      const outerRect = Rect.fromLTWH(10, 10, 300, 300);
      const innerAbsorber1Local = Rect.fromLTWH(10, 10, 80, 40);
      const innerAbsorber1Global = Rect.fromLTWH(20, 20, 80, 40);
      const innerAbsorber2Local = Rect.fromLTWH(100, 100, 120, 120);
      const innerAbsorber2Global = Rect.fromLTWH(110, 110, 120, 120);

      final outer = RenderAbsorbPointer(
        absorbing: false,
        child: _stack(<RenderBox>[
          _at(innerAbsorber1Local, RenderAbsorbPointer(child: _hitTarget())),
          _at(innerAbsorber2Local, RenderAbsorbPointer(child: _platformView(2))),
        ]),
      );
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
        _at(outerRect, outer),
      ]);

      expect(
        regionsFor(root),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[innerAbsorber1Global]),
          (2, <Rect>[innerAbsorber2Global]),
        ]),
      );

      outer.absorbing = true;
      expect(
        regionsAfterFrame(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[]),
          (2, <Rect>[outerRect]),
        ]),
      );

      outer.absorbing = false;
      expect(
        regionsAfterFrame(),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[innerAbsorber1Global]),
          (2, <Rect>[innerAbsorber2Global]),
        ]),
      );
    });

    test('an absorbing AbsorbPointer over only a transparent or non-hit-testable platform view '
        'claims nothing', () {
      // Transparent platform view alone inside an absorbing AbsorbPointer.
      final RenderStack onlyTransparent = _stack(<RenderBox>[
        _at(
          const Rect.fromLTWH(0, 0, 200, 200),
          RenderAbsorbPointer(
            child: _platformView(1, hitTestBehavior: PlatformViewHitTestBehavior.transparent),
          ),
        ),
      ]);
      layout(onlyTransparent);
      expect(computeHitTestRegions(onlyTransparent), isNull);

      // Non-hit-testable platform view alone inside an absorbing AbsorbPointer,
      // both via direct computeHitTestRegions and through a full composited frame.
      final RenderStack onlyNonHitTestable = _stack(<RenderBox>[
        _at(
          const Rect.fromLTWH(0, 0, 200, 200),
          RenderAbsorbPointer(
            child: _NonHitTestablePlatformViewRenderBox(controller: FakePlatformViewController(2)),
          ),
        ),
      ]);
      expect(regionsFor(onlyNonHitTestable), isNull);
      expect(computeHitTestRegions(onlyNonHitTestable), isNull);

      // With an earlier PV1, a disjoint AbsorbPointer over a non-hit-testable
      // PV2 claims nothing, while an overlapping one attributes its claim to PV1.
      const overlappingAbsorber = Rect.fromLTWH(50, 0, 100, 100);
      final Float64List? regions = regionsFor(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 100, 100), _platformView(1)),
          _at(
            const Rect.fromLTWH(200, 0, 100, 100),
            RenderAbsorbPointer(
              child: _NonHitTestablePlatformViewRenderBox(
                controller: FakePlatformViewController(2),
              ),
            ),
          ),
          _at(
            overlappingAbsorber,
            RenderAbsorbPointer(
              child: _NonHitTestablePlatformViewRenderBox(
                controller: FakePlatformViewController(3),
              ),
            ),
          ),
        ]),
      );
      expect(
        regions,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[overlappingAbsorber]),
        ]),
      );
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
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[claimOverPv1AndPv2]),
          (3, <Rect>[claimOverPv3]),
        ]),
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
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[detachedClaim]),
        ]),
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
        _payload(<(int, List<Rect>)>[
          (3, <Rect>[claimOverPv3]),
        ]),
      );
      expect(
        regions,
        equals(computeHitTestRegions(zeroViewsBeforeVisible, enableEarlyStop: false)),
      );
    });
  });

  test('RenderIndexedStack contributes only its displayed child', () {
    final indexedStack = RenderIndexedStack(
      textDirection: TextDirection.ltr,
      children: <RenderBox>[
        // Index 0: a hit target over platform view 1.
        _at(const Rect.fromLTWH(10, 20, 100, 50), _hitTarget()),
        // Index 1: platform view 2 with a hit target on top of it.
        _at(
          const Rect.fromLTWH(0, 0, 300, 300),
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(2)),
            _at(const Rect.fromLTWH(50, 60, 40, 30), _hitTarget()),
          ]),
        ),
      ],
    );

    final RenderStack stack = _stack(<RenderBox>[
      _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
      _at(const Rect.fromLTWH(0, 0, 400, 400), indexedStack),
    ]);

    layout(stack, phase: EnginePhase.composite);

    // Index 0 is displayed: the hidden platform view 2 and the hit target over
    // it are laid out but not painted, so they contribute neither a group nor
    // a rect.
    expect(
      regionsAfterFrame(),
      _payload(<(int, List<Rect>)>[
        (1, <Rect>[const Rect.fromLTWH(10, 20, 100, 50)]),
      ]),
    );

    // Index 1 is displayed: the hidden hit target over platform view 1 does not
    // claim, and platform view 2 starts a group holding the hit target over it.
    indexedStack.index = 1;
    expect(
      regionsAfterFrame(),
      _payload(<(int, List<Rect>)>[
        (1, const <Rect>[]),
        (2, <Rect>[const Rect.fromLTWH(50, 60, 40, 30)]),
      ]),
    );

    // No index: nothing is displayed, so neither child contributes.
    indexedStack.index = null;
    expect(regionsAfterFrame(), _payload(<(int, List<Rect>)>[(1, const <Rect>[])]));

    // Back to index 0: its hit target claims again (nothing is left over from
    // the null index).
    indexedStack.index = 0;
    expect(
      regionsAfterFrame(),
      _payload(<(int, List<Rect>)>[
        (1, <Rect>[const Rect.fromLTWH(10, 20, 100, 50)]),
      ]),
    );
  });

  test('RenderFlow children are walked in the order the delegate paints them', () {
    final flow = RenderFlow(
      delegate: const _PaintOrderFlowDelegate(
        // Child 2 is painted first (under the platform view), then the
        // platform view, then child 0 (over the platform view). Child 3 is
        // never painted.
        paintOrder: <int>[2, 1, 0],
        offsets: <Offset>[Offset(10, 20), Offset.zero, Offset(200, 300), Offset(50, 50)],
      ),
      children: <RenderBox>[
        RenderConstrainedBox(
          additionalConstraints: const BoxConstraints.tightFor(width: 100.0, height: 50.0),
          child: _hitTarget(),
        ),
        RenderConstrainedBox(
          additionalConstraints: const BoxConstraints.tightFor(width: 400.0, height: 400.0),
          child: _platformView(1),
        ),
        RenderConstrainedBox(
          additionalConstraints: const BoxConstraints.tightFor(width: 80.0, height: 40.0),
          child: _hitTarget(),
        ),
        RenderConstrainedBox(
          additionalConstraints: const BoxConstraints.tightFor(width: 60.0, height: 30.0),
          child: _hitTarget(),
        ),
      ],
    );

    final RenderStack stack = _stack(<RenderBox>[_at(const Rect.fromLTWH(0, 0, 400, 400), flow)]);

    layout(stack, phase: EnginePhase.composite);

    // Only child 0, painted after the platform view, claims its rect.
    expect(
      regionsAfterFrame(),
      _payload(<(int, List<Rect>)>[
        (1, <Rect>[const Rect.fromLTWH(10, 20, 100, 50)]),
      ]),
    );
  });

  test('RenderFlow children painted with an opacity of zero still claim where they are hit', () {
    // RenderFlow hit tests children it paints fully transparent, so they must
    // claim their (transformed) rects too. The transparent child comes first in
    // child order but is painted after the platform view, so it only claims if
    // the walk follows the delegate's paint order.
    final flow = RenderFlow(
      delegate: const _PaintOrderFlowDelegate(
        paintOrder: <int>[1, 0],
        offsets: <Offset>[Offset(30, 40), Offset.zero],
        transparent: <int>{0},
      ),
      children: <RenderBox>[
        RenderConstrainedBox(
          additionalConstraints: const BoxConstraints.tightFor(width: 100.0, height: 50.0),
          child: _hitTarget(),
        ),
        RenderConstrainedBox(
          additionalConstraints: const BoxConstraints.tightFor(width: 400.0, height: 400.0),
          child: _platformView(1),
        ),
      ],
    );

    expect(
      regionsFor(_stack(<RenderBox>[_at(const Rect.fromLTWH(0, 0, 400, 400), flow)])),
      _payload(<(int, List<Rect>)>[
        (1, <Rect>[const Rect.fromLTWH(30, 40, 100, 50)]),
      ]),
    );
  });

  test(
    'registerHitTestRegionVisitor overrides report unclipped local rects instead of their bounds',
    () {
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);

      final RenderStack stack = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
        // Clips at x = 215 (logical), and maps the box's local point (x, y) to
        // (20 + 2x, 10 + 2y) (logical).
        _at(
          const Rect.fromLTWH(0, 0, 215, 400),
          RenderClipRect(
            child: RenderTransform(
              transform: Matrix4.translationValues(20.0, 10.0, 0.0)
                ..multiply(Matrix4.diagonal3Values(2.0, 2.0, 1.0)),
              child: _RegionHitTestBox(<Rect>[
                // Inside the box's bounds.
                const Rect.fromLTRB(5, 5, 15, 15),
                // Crosses the ancestor clip.
                const Rect.fromLTRB(90, 40, 110, 50),
                // Extends above and to the left of the box's own bounds.
                const Rect.fromLTRB(-5, -5, 5, 5),
              ]),
            ),
          ),
        ),
        // Accepts pointer events nowhere, even though hitTestSelf is true.
        _at(const Rect.fromLTWH(300, 0, 50, 50), _RegionHitTestBox(<Rect>[])),
      ]);

      // Each local rect is transformed to logical (20 + 2l, 10 + 2t, 20 + 2r,
      // 10 + 2b), clipped at x = 215, and scaled by the device pixel ratio of 2.
      expect(
        regionsFor(stack),
        _payload(<(int, List<Rect>)>[
          (
            1,
            <Rect>[
              const Rect.fromLTRB(30, 20, 50, 40),
              const Rect.fromLTRB(200, 90, 215, 110),
              const Rect.fromLTRB(10, 0, 30, 20),
            ],
          ),
        ], scale: 2.0),
      );
    },
  );

  test('registerPostOrderHitTestRegionVisitor overrides claim after the subtree, transformed and '
      'clipped like other claims, and only where pointer events can reach the box', () {
    // _PostOrderRegionBox claims synthetic rects without matching hitTest.
    debugCheckHitTestRegions = false;
    binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);

    final RenderStack stack = _stack(<RenderBox>[
      _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
      // Clips at x = 215 (logical), and maps the box's local point (x, y) to
      // (20 + 2x, 10 + 2y) (logical).
      _at(
        const Rect.fromLTWH(0, 0, 215, 400),
        RenderClipRect(
          child: RenderTransform(
            transform: Matrix4.translationValues(20.0, 10.0, 0.0)
              ..multiply(Matrix4.diagonal3Values(2.0, 2.0, 1.0)),
            child: _PostOrderRegionBox(
              <Rect>[
                // Inside the box's bounds.
                const Rect.fromLTRB(5, 5, 15, 15),
                // Crosses the ancestor clip.
                const Rect.fromLTRB(90, 40, 110, 50),
              ],
              child: _stack(<RenderBox>[
                // At (20, 10, 120, 110) (logical).
                _at(const Rect.fromLTWH(0, 0, 50, 50), _platformView(2)),
                // At (140, 10, 180, 50) (logical).
                _at(const Rect.fromLTWH(60, 0, 20, 20), _hitTarget()),
              ]),
            ),
          ),
        ),
      ),
      // Pointer events cannot reach this box, so it claims nothing, even
      // though its region would cover platform view 1.
      _at(
        const Rect.fromLTWH(300, 0, 100, 100),
        RenderIgnorePointer(
          child: _PostOrderRegionBox(<Rect>[
            const Rect.fromLTRB(0, 0, 10, 10),
          ], child: _stack(<RenderBox>[_at(const Rect.fromLTWH(0, 0, 50, 50), _platformView(3))])),
        ),
      ),
    ]);

    // The regions are claimed after the box's subtree, so they are attributed
    // to platform view 2 and follow its child's claim. Each local rect is
    // transformed to logical (20 + 2l, 10 + 2t, 20 + 2r, 10 + 2b), clipped at
    // x = 215, and scaled by the device pixel ratio of 2.
    expect(
      regionsFor(stack),
      _payload(<(int, List<Rect>)>[
        (1, <Rect>[]),
        (
          2,
          <Rect>[
            const Rect.fromLTRB(140, 10, 180, 50),
            const Rect.fromLTRB(30, 20, 50, 40),
            const Rect.fromLTRB(200, 90, 215, 110),
          ],
        ),
        (3, <Rect>[]),
      ], scale: 2.0),
    );
  });

  test('claims made after a subtree use the transform and hit-test clip of the box that makes '
      'them, not those of the descendants visited before them', () {
    // _PointHitTestPainter and _PostOrderRegionBox do not mirror claims in hitTest.
    debugCheckHitTestRegions = false;
    const foregroundRect = Rect.fromLTWH(20, 20, 160, 160);
    final RenderStack stack = _stack(<RenderBox>[
      _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
      _at(
        foregroundRect,
        RenderCustomPaint(
          foregroundPainter: const _PointHitTestPainter(Offset(80, 80)),
          child: _stack(<RenderBox>[
            // At (20, 20, 60, 60).
            _at(const Rect.fromLTWH(0, 0, 40, 40), _platformView(2)),
            // The last descendant visited is scaled by 2 from (120, 120) and
            // clipped to (120, 120, 140, 140).
            _at(
              const Rect.fromLTWH(100, 100, 20, 20),
              RenderClipRect(
                child: RenderTransform(
                  transform: Matrix4.diagonal3Values(2.0, 2.0, 1.0),
                  child: _hitTarget(),
                ),
              ),
            ),
          ]),
        ),
      ),
      // A stack that hit tests within (200, 200, 350, 350), holding at
      // (200, 200, 250, 250) a box whose region extends beyond its own bounds.
      // Its descendants are restricted to its bounds, but its own region is
      // only restricted by its ancestors.
      _at(
        const Rect.fromLTWH(200, 200, 150, 150),
        _stack(<RenderBox>[
          _at(
            const Rect.fromLTWH(0, 0, 50, 50),
            _PostOrderRegionBox(
              <Rect>[const Rect.fromLTRB(25, 25, 200, 200)],
              child: _stack(<RenderBox>[_at(const Rect.fromLTWH(0, 0, 50, 50), _platformView(3))]),
            ),
          ),
        ]),
      ),
    ]);

    // Group 2 receives [foregroundRect], which subsumes the child claim at
    // (120, 120, 140, 140).
    expect(
      regionsFor(stack),
      _payload(<(int, List<Rect>)>[
        (1, <Rect>[]),
        (2, <Rect>[foregroundRect]),
        (3, <Rect>[const Rect.fromLTRB(225, 225, 350, 350)]),
      ]),
    );
  });

  test('children overflowing a box claim outside it only if it allows children outside bounds', () {
    // Each box is laid out at (100, 100, 150, 150) over a platform view, and
    // paints a hit target that extends beyond the bottom right of the box.
    // Where the box hit tests only within its bounds, the target can only be
    // hit, and so only claims, within (100, 100, 150, 150).
    const boxRect = Rect.fromLTWH(100, 100, 50, 50);
    // Outside the box, but inside every row's painted hit target.
    const outside = Offset(160, 160);
    // A hit target filling its parent, painted (and hit tested) shifted by
    // half its size, at (125, 125, 175, 175) when its parent is at boxRect.
    RenderBox shiftedHitTarget() =>
        RenderFractionalTranslation(translation: const Offset(0.5, 0.5), child: _hitTarget());
    bool hitsTargetAt(RenderBox root, Offset position) {
      final result = BoxHitTestResult();
      root.hitTest(result, position: position);
      return result.path.any((HitTestEntry entry) => entry.target is RenderPointerListener);
    }

    final cases = <({String description, RenderBox Function() box, Rect expectedRect})>[
      // An unclipped stack whose child paints at (125, 125, 175, 175).
      (
        description: 'RenderStack',
        box: () => RenderStack(
          textDirection: TextDirection.ltr,
          clipBehavior: Clip.none,
          children: <RenderBox>[_at(const Rect.fromLTWH(25, 25, 50, 50), _hitTarget())],
        ),
        expectedRect: const Rect.fromLTRB(125, 125, 150, 150),
      ),
      // A centered 100x100 child, painted at (75, 75, 175, 175).
      (
        description: 'RenderConstrainedOverflowBox',
        box: () => RenderConstrainedOverflowBox(
          minWidth: 100,
          maxWidth: 100,
          minHeight: 100,
          maxHeight: 100,
          child: _hitTarget(),
        ),
        expectedRect: boxRect,
      ),
      // A SizedBox.
      (
        description: 'RenderConstrainedBox',
        box: () => RenderConstrainedBox(
          additionalConstraints: BoxConstraints.tight(boxRect.size),
          child: shiftedHitTarget(),
        ),
        expectedRect: const Rect.fromLTRB(125, 125, 150, 150),
      ),
      // A Transform.translate, whose child paints at (125, 125, 175, 175).
      (
        description: 'RenderTransform',
        box: () => RenderTransform(
          transform: Matrix4.translationValues(25.0, 25.0, 0.0),
          child: _hitTarget(),
        ),
        expectedRect: const Rect.fromLTRB(125, 125, 175, 175),
      ),
    ];

    for (final c in cases) {
      final RenderStack stack = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
        _at(boxRect, c.box()),
      ]);
      expect(
        regionsFor(stack),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[c.expectedRect]),
        ]),
        reason: c.description,
      );
      // The claim matches where the target is actually hit.
      expect(hitsTargetAt(stack, outside), c.expectedRect.contains(outside), reason: c.description);
    }

    // A box type registered via registerHitTestRegionOutsideBoundsFilter,
    // whose children are clipped to its bounds exactly while outsideBounds
    // is false, read anew on every frame.
    final proxy = _RenderHitTestOutsideBoundsGate(outsideBounds: false, child: shiftedHitTarget());
    final RenderStack stack = _stack(<RenderBox>[
      _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
      _at(boxRect, proxy),
    ]);
    expect(
      regionsFor(stack),
      _payload(<(int, List<Rect>)>[
        (1, <Rect>[const Rect.fromLTRB(125, 125, 150, 150)]),
      ]),
    );
    expect(hitsTargetAt(stack, outside), isFalse);

    proxy.outsideBounds = true;
    expect(
      regionsAfterFrame(),
      _payload(<(int, List<Rect>)>[
        (1, <Rect>[const Rect.fromLTRB(125, 125, 175, 175)]),
      ]),
    );
    expect(hitsTargetAt(stack, outside), isTrue);

    proxy.outsideBounds = false;
    expect(
      regionsAfterFrame(),
      _payload(<(int, List<Rect>)>[
        (1, <Rect>[const Rect.fromLTRB(125, 125, 150, 150)]),
      ]),
    );
  });

  test('children overflowing an empty box claim nothing', () {
    // Each unclipped stack is laid out at (100, 100) with the given size and
    // paints a 50x50 hit target at (100, 100, 150, 150), which overflows it
    // unless the stack is at least that big.
    const inside = Offset(100.5, 100.5);
    final cases = <({Size size, List<Rect> expectedRects})>[
      (size: const Size(1, 1), expectedRects: <Rect>[const Rect.fromLTWH(100, 100, 1, 1)]),
      (size: Size.zero, expectedRects: <Rect>[]),
      (size: const Size(0, 50), expectedRects: <Rect>[]),
      (size: const Size(50, 0), expectedRects: <Rect>[]),
    ];
    for (final c in cases) {
      final RenderStack stack = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
        _at(
          const Offset(100, 100) & c.size,
          RenderStack(
            textDirection: TextDirection.ltr,
            clipBehavior: Clip.none,
            children: <RenderBox>[_at(const Rect.fromLTWH(0, 0, 50, 50), _hitTarget())],
          ),
        ),
      ]);
      expect(
        regionsFor(stack),
        _payload(<(int, List<Rect>)>[(1, c.expectedRects)]),
        reason: '${c.size}',
      );
      // The claim matches whether the target can be hit at all.
      final result = BoxHitTestResult();
      stack.hitTest(result, position: inside);
      expect(
        result.path.any((HitTestEntry entry) => entry.target is RenderPointerListener),
        c.expectedRects.isNotEmpty,
        reason: '${c.size}',
      );
    }
  });

  test('hitTestsChildrenOutsideBoundsFor is true only for boxes that hit test children outside their bounds', () {
    final link = LayerLink();
    final cases = <({RenderBox box, bool expected})>[
      (box: RenderConstrainedBox(additionalConstraints: const BoxConstraints()), expected: false),
      (box: _stack(<RenderBox>[]), expected: false),
      (box: RenderConstrainedOverflowBox(), expected: false),
      (box: RenderTransform(transform: Matrix4.identity()), expected: true),
      (box: RenderFractionalTranslation(translation: Offset.zero), expected: true),
      (box: RenderFollowerLayer(link: link), expected: true),
    ];
    for (final c in cases) {
      expect(hitTestsChildrenOutsideBoundsFor(c.box), c.expected, reason: '${c.box.runtimeType}');
    }

    final gate = _RenderHitTestOutsideBoundsGate(outsideBounds: false);
    expect(hitTestsChildrenOutsideBoundsFor(gate), isFalse);
    gate.outsideBounds = true;
    expect(hitTestsChildrenOutsideBoundsFor(gate), isTrue);

    // Stock RenderTransform.hitTest still forwards outside its bounds.
    debugCheckHitTestRegions = false;
    final overriddenTransform = RenderTransform(
      transform: Matrix4.translationValues(25.0, 25.0, 0.0),
      child: _hitTarget(),
    );
    registerHitTestRegionOutsideBoundsFilter(overriddenTransform, () => false);
    expect(hitTestsChildrenOutsideBoundsFor(overriddenTransform), isFalse);
    expect(
      regionsFor(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
          _at(const Rect.fromLTWH(100, 100, 50, 50), overriddenTransform),
        ]),
      ),
      _payload(<(int, List<Rect>)>[
        (1, <Rect>[const Rect.fromLTRB(125, 125, 150, 150)]),
      ]),
    );
  });

  test('registered region rects claim a region only if they contain points after clipping', () {
    final cases = <({String description, Rect region, List<Rect> expectedRects})>[
      (description: 'zero', region: Rect.zero, expectedRects: <Rect>[]),
      (
        description: 'zero width',
        region: const Rect.fromLTRB(10, 10, 10, 40),
        expectedRects: <Rect>[],
      ),
      (
        description: 'inverted',
        region: const Rect.fromLTRB(40, 40, 10, 10),
        expectedRects: <Rect>[],
      ),
      (
        description: 'inverted horizontally',
        region: const Rect.fromLTRB(40, 10, 10, 40),
        expectedRects: <Rect>[],
      ),
      (
        description: 'NaN left',
        region: const Rect.fromLTRB(double.nan, 10, 40, 40),
        expectedRects: <Rect>[],
      ),
      (
        description: 'NaN right',
        region: const Rect.fromLTRB(10, 10, double.nan, 40),
        expectedRects: <Rect>[],
      ),
      (
        description: 'NaN bottom',
        region: const Rect.fromLTRB(10, 10, 40, double.nan),
        expectedRects: <Rect>[],
      ),
      (
        description: 'positive infinity right',
        region: const Rect.fromLTRB(0, 0, double.infinity, 40),
        expectedRects: <Rect>[],
      ),
      (
        description: 'negative infinity left',
        region: const Rect.fromLTRB(double.negativeInfinity, 0, 40, 40),
        expectedRects: <Rect>[],
      ),
      // Rect.largest conventionally means "everywhere"; it is clipped to the
      // ancestor clip at (50, 50, 150, 150).
      (
        description: 'largest',
        region: Rect.largest,
        expectedRects: <Rect>[const Rect.fromLTWH(50, 50, 100, 100)],
      ),
    ];

    final transforms = <(String, Matrix4)>[
      ('scale', Matrix4.diagonal3Values(2.0, 2.0, 1.0)),
      ('rotate', Matrix4.rotationZ(0.5)),
    ];
    for (final c in cases) {
      for (final (String transformLabel, Matrix4 transform) in transforms) {
        for (final (String order, RenderBox box) in <(String, RenderBox)>[
          ('pre-order', _RegionHitTestBox(<Rect>[c.region])),
          ('post-order', _PostOrderRegionBox(<Rect>[c.region])),
        ]) {
          // _PostOrderRegionBox does not mirror claims in hitTest, and
          // non-finite local rects are intentionally dropped by claimRegion
          // even though Rect.contains accepts points inside them.
          debugCheckHitTestRegions = order == 'pre-order' && c.region.isFinite;
          final RenderStack stack = _stack(<RenderBox>[
            _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
            _at(
              const Rect.fromLTWH(50, 50, 100, 100),
              RenderClipRect(
                child: RenderTransform(transform: transform, child: box),
              ),
            ),
          ]);

          expect(
            regionsFor(stack),
            _payload(<(int, List<Rect>)>[(1, c.expectedRects)]),
            reason: '${c.description} ($transformLabel, $order)',
          );
        }
      }
    }
  });

  test('ancestors that hit test within their bounds restrict all descendants, in their own transformed space', () {
    // An unclipped 50x50 stack scaled by 2, so it hit tests within
    // (0, 0, 100, 100). Its child stack at (25, 25) overflows it, and that
    // child's own child fills it, so it lies within its parent but overflows
    // its grandparent: it paints at (50, 50, 150, 150) but can only be hit at
    // (50, 50, 100, 100).
    final RenderStack stack = _stack(<RenderBox>[
      _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
      _at(
        const Rect.fromLTWH(0, 0, 50, 50),
        RenderTransform(
          transform: Matrix4.diagonal3Values(2.0, 2.0, 1.0),
          child: RenderStack(
            textDirection: TextDirection.ltr,
            clipBehavior: Clip.none,
            children: <RenderBox>[
              _at(
                const Rect.fromLTWH(25, 25, 50, 50),
                RenderStack(
                  textDirection: TextDirection.ltr,
                  children: <RenderBox>[_at(const Rect.fromLTWH(0, 0, 50, 50), _hitTarget())],
                ),
              ),
            ],
          ),
        ),
      ),
    ]);

    expect(
      regionsFor(stack),
      _payload(<(int, List<Rect>)>[
        (1, <Rect>[const Rect.fromLTWH(50, 50, 50, 50)]),
      ]),
    );
  });

  test(
    'children painted outside a fractional translation or a follower claim where they are painted',
    () {
      final link = LayerLink();
      final RenderStack stack = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
        // Laid out at (100, 0, 150, 50), but paints its child at
        // (200, 50, 250, 100), where RenderFractionalTranslation.hitTest
        // forwards hits without checking its own bounds.
        _at(
          const Rect.fromLTWH(100, 0, 50, 50),
          RenderFractionalTranslation(translation: const Offset(2.0, 1.0), child: _hitTarget()),
        ),
        // A leader at (300, 200) that claims nothing itself.
        _at(const Rect.fromLTWH(300, 200, 50, 50), RenderLeaderLayer(link: link)),
        // Laid out at (100, 300, 150, 350), but paints its child at the
        // leader's position offset by (10, 20), that is at (310, 220, 360, 270),
        // where RenderFollowerLayer.hitTest forwards hits without checking its
        // own bounds.
        _at(
          const Rect.fromLTWH(100, 300, 50, 50),
          RenderFollowerLayer(
            link: link,
            showWhenUnlinked: false,
            offset: const Offset(10.0, 20.0),
            child: _hitTarget(),
          ),
        ),
      ]);

      expect(
        regionsFor(stack),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[const Rect.fromLTWH(200, 50, 50, 50), const Rect.fromLTWH(310, 220, 50, 50)]),
        ]),
      );
    },
  );

  test('slivers do not claim hit-test regions themselves, but boxes inside them do', () {
    // _SelfHitTestSliver intentionally returns hitTestSelf: true to verify slivers are skipped.
    debugCheckHitTestRegions = false;
    // Scrolled by 30, the second sliver starts at y = 100 - 30 = 70. The first
    // sliver's child does not accept pointer events; the second sliver's
    // child is a 50 pixel tall hit target.
    final viewport = RenderViewport(
      crossAxisDirection: AxisDirection.right,
      offset: ViewportOffset.fixed(30.0),
      children: <RenderSliver>[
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
    final RenderStack stack = _stack(<RenderBox>[
      _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
      _at(const Rect.fromLTWH(0, 0, 400, 400), viewport),
    ]);

    expect(
      regionsFor(stack),
      _payload(<(int, List<Rect>)>[
        (1, <Rect>[const Rect.fromLTWH(0, 70, 400, 50)]),
      ]),
    );
  });

  test('boxes and CustomPaint painters are asked whether the center of the box is hit', () {
    // Every box is 100x50, so its center is (50, 25) in its local coordinates.
    const center = Offset(50, 25);
    final RenderStack stack = _stack(<RenderBox>[
      _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
      _at(const Rect.fromLTWH(10, 20, 100, 50), _PointHitTestBox(center)),
      _at(const Rect.fromLTWH(200, 20, 100, 50), _PointHitTestBox(Offset.zero)),
      _at(
        const Rect.fromLTWH(10, 100, 100, 50),
        RenderCustomPaint(painter: const _PointHitTestPainter(center)),
      ),
      _at(
        const Rect.fromLTWH(200, 100, 100, 50),
        RenderCustomPaint(foregroundPainter: const _PointHitTestPainter(center)),
      ),
      _at(
        const Rect.fromLTWH(10, 200, 100, 50),
        RenderCustomPaint(foregroundPainter: const _PointHitTestPainter(Offset.zero)),
      ),
    ]);
    expect(
      regionsFor(stack),
      _payload(<(int, List<Rect>)>[
        (
          1,
          <Rect>[
            const Rect.fromLTWH(10, 20, 100, 50),
            const Rect.fromLTWH(10, 100, 100, 50),
            const Rect.fromLTWH(200, 100, 100, 50),
          ],
        ),
      ]),
    );
  });

  test('instance-keyed Expando registration applies to concrete subclasses and combines multiple '
      'hooks on one render object', () {
    // Hook test doubles register synthetic regions without overriding hitTest.
    debugCheckHitTestRegions = false;
    const preRect = Rect.fromLTWH(5, 5, 10, 10);
    const postRect = Rect.fromLTWH(15, 15, 10, 10);
    const childRect = Rect.fromLTWH(60, 0, 50, 50);
    final multiGate = _MultiHookGate(
      childrenHitTestable: true,
      outsideBounds: true,
      preRegions: const <Rect>[preRect],
      postRegions: const <Rect>[postRect],
      child: RenderFractionalTranslation(translation: const Offset(1.2, 0.0), child: _hitTarget()),
    );
    final subChildGate = _SubclassChildHitTestGate(childrenHitTestable: false, child: _hitTarget());
    final subOutsideGate = _SubclassOutsideBoundsGate(
      outsideBounds: true,
      child: RenderFractionalTranslation(translation: const Offset(1.0, 0.0), child: _hitTarget()),
    );
    final RenderStack stack = _stack(<RenderBox>[
      _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
      _at(const Rect.fromLTWH(0, 0, 50, 50), multiGate),
      _at(
        const Rect.fromLTWH(0, 100, 50, 50),
        _SubclassRegionHitTestBox(<Rect>[const Rect.fromLTWH(2, 2, 8, 8)]),
      ),
      _at(
        const Rect.fromLTWH(100, 100, 50, 50),
        _SubclassPostOrderRegionBox(<Rect>[
          const Rect.fromLTWH(3, 3, 9, 9),
        ], child: _stack(<RenderBox>[_at(const Rect.fromLTWH(0, 0, 50, 50), _platformView(2))])),
      ),
      _at(const Rect.fromLTWH(200, 0, 50, 50), subChildGate),
      _at(const Rect.fromLTWH(200, 100, 50, 50), subOutsideGate),
    ]);

    expect(
      regionsFor(stack),
      _payload(<(int, List<Rect>)>[
        (1, <Rect>[preRect, childRect, postRect, const Rect.fromLTWH(2, 102, 8, 8)]),
        (2, <Rect>[const Rect.fromLTWH(103, 103, 9, 9), const Rect.fromLTWH(250, 100, 50, 50)]),
      ]),
    );

    multiGate
      ..childrenHitTestable = false
      ..outsideBounds = false;
    subChildGate.childrenHitTestable = true;
    subOutsideGate.outsideBounds = false;

    expect(
      regionsAfterFrame(),
      _payload(<(int, List<Rect>)>[
        (1, <Rect>[preRect, postRect, const Rect.fromLTWH(2, 102, 8, 8)]),
        (2, <Rect>[const Rect.fromLTWH(103, 103, 9, 9), const Rect.fromLTWH(200, 0, 50, 50)]),
      ]),
    );

    // Overwriting one hook on a node with all five registered preserves the
    // other four callbacks (including registerHitTestRegionPaintOrderVisitor).
    final RenderBox childA = _at(const Rect.fromLTWH(60, 0, 20, 20), _hitTarget());
    final RenderBox childB = _at(const Rect.fromLTWH(0, 0, 50, 50), _platformView(3));
    final allFiveNode = RenderStack(
      textDirection: TextDirection.ltr,
      clipBehavior: Clip.none,
      children: <RenderBox>[childA, childB],
    );
    var allFiveChildrenHitTestable = true;
    var allFiveOutsideBounds = true;
    var paintOrderCalls = 0;
    registerHitTestRegionChildrenFilter(allFiveNode, () => allFiveChildrenHitTestable);
    registerHitTestRegionOutsideBoundsFilter(allFiveNode, () => allFiveOutsideBounds);
    registerHitTestRegionPaintOrderVisitor(allFiveNode, (RenderObjectVisitor visitor) {
      paintOrderCalls += 1;
      visitor(childB);
      visitor(childA);
    });
    registerHitTestRegionVisitor(allFiveNode, (HitTestRegionVisitor visitor) {
      visitor(const Rect.fromLTWH(1, 1, 5, 5));
    });
    registerPostOrderHitTestRegionVisitor(allFiveNode, (HitTestRegionVisitor visitor) {
      visitor(const Rect.fromLTWH(2, 2, 6, 6));
    });
    const updatedPre = Rect.fromLTWH(4, 4, 7, 7);
    registerHitTestRegionVisitor(allFiveNode, (HitTestRegionVisitor visitor) {
      visitor(updatedPre);
    });
    final visitedOrder = <RenderObject>[];
    visitChildrenInPaintOrder(allFiveNode, visitedOrder.add);
    expect(visitedOrder, <RenderObject>[childB, childA]);
    expect(hitTestsChildrenOutsideBoundsFor(allFiveNode), isTrue);
    expect(
      regionsFor(
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
          _at(const Rect.fromLTWH(0, 0, 50, 50), allFiveNode),
        ]),
      ),
      _payload(<(int, List<Rect>)>[
        (1, <Rect>[updatedPre]),
        (3, <Rect>[const Rect.fromLTWH(60, 0, 20, 20), const Rect.fromLTWH(2, 2, 6, 6)]),
      ]),
    );
    expect(paintOrderCalls, 2);
    allFiveChildrenHitTestable = false;
    allFiveOutsideBounds = false;
    expect(hitTestsChildrenOutsideBoundsFor(allFiveNode), isFalse);
    expect(
      regionsAfterFrame(),
      _payload(<(int, List<Rect>)>[
        (1, <Rect>[updatedPre]),
        (3, <Rect>[const Rect.fromLTWH(2, 2, 6, 6)]),
      ]),
    );
  });

  group('performance optimizations', () {
    test('debugIsSimple2dScaleTranslate accepts only positive finite 2D scales with finite '
        'translations', () {
      // Returns the identity matrix with storage[index] set to value.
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
        // Every other entry (shear, rotation, z mixing and perspective) must be
        // exactly zero.
        for (final int index in <int>[1, 2, 3, 4, 6, 7, 8, 9, 11, 14])
          ('storage[$index] non-zero', withEntry(index, 0.001), false),
      ];

      for (final (String description, Matrix4 transform, bool expected) in cases) {
        expect(debugIsSimple2dScaleTranslate(transform), expected, reason: description);
      }
    });

    test('deduplicates contained rects within a group in both forward and reverse order', () {
      const outer = Rect.fromLTWH(10, 10, 130, 130);
      const inner = Rect.fromLTWH(20, 20, 80, 80);
      final Float64List expected = _payload(<(int, List<Rect>)>[
        (1, <Rect>[outer]),
      ]);

      // Forward containment: outer rect is claimed first, followed by inner and
      // identical rects. None cover the entire 500x500 platform view.
      expect(
        regionsFor(
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(0, 0, 500, 500), _platformView(1)),
            _at(outer, _hitTarget()),
            _at(inner, _hitTarget()),
            _at(outer, _hitTarget()),
          ]),
        ),
        expected,
      );

      // Reverse containment: inner rect is claimed first, followed by outer
      // rect that completely contains it without covering the platform view.
      expect(
        regionsFor(
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(0, 0, 500, 500), _platformView(1)),
            _at(inner, _hitTarget()),
            _at(outer, _hitTarget()),
          ]),
        ),
        expected,
      );
    });

    test('reuses cached Float64List reference when payload is unchanged across frames', () {
      final attached = <Float64List?>[];
      debugAttachHitTestRegionsToSceneOverride = (ui.Scene scene, Float64List? regions) {
        attached.add(regions);
      };
      addTearDown(() => debugAttachHitTestRegionsToSceneOverride = null);

      final RenderBox overlay = _at(const Rect.fromLTWH(10, 20, 100, 50), _hitTarget());
      final RenderStack stack = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(1)),
        overlay,
      ]);
      final PipelineOwner owner = createViewOwner(stack, onRender: (_) {});

      // Frame 1: initial regions are computed, cached, and attached to the scene.
      compositeOwner(owner);
      expect(attached, hasLength(1));
      final Float64List? frame1Regions = attached.single;
      expect(
        frame1Regions,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[const Rect.fromLTWH(10, 20, 100, 50)]),
        ]),
      );
      expect(debugLastHitTestRegionsFor(owner), same(frame1Regions));

      // Frame 2: unchanged hit-test regions reuse and attach the exact same
      // Float64List instance so the engine can take an O(1) identity fast path.
      compositeOwner(owner);
      expect(attached, hasLength(2));
      expect(attached.last, same(frame1Regions));
      expect(debugLastHitTestRegionsFor(owner), same(frame1Regions));

      // Frame 3: moving the overlay produces a new Float64List instance.
      (overlay.parentData! as StackParentData).left = 30.0;
      stack.markNeedsLayout();
      compositeOwner(owner);
      expect(attached, hasLength(3));
      expect(attached.last, isNot(same(frame1Regions)));
      expect(
        attached.last,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[const Rect.fromLTWH(30, 20, 100, 50)]),
        ]),
      );
      expect(debugLastHitTestRegionsFor(owner), same(attached.last));
    });

    test(
      'skips visiting hit-test regions in clipped subtrees that miss all earlier platform views',
      () {
        final nestedTarget1 = _CountingHitTestBox();
        final nestedTarget2 = _CountingHitTestBox();

        final clippedSubtreeWithoutPv = _TestClipRectBox(
          clipRect: const Rect.fromLTWH(200, 200, 100, 100),
          child: _stack(<RenderBox>[
            _at(const Rect.fromLTWH(210, 210, 50, 50), nestedTarget1),
            _at(const Rect.fromLTWH(220, 220, 40, 40), nestedTarget2),
          ]),
        );

        final RenderStack stack1 = _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 100, 100), _platformView(1)),
          _at(const Rect.fromLTWH(0, 0, 400, 400), clippedSubtreeWithoutPv),
        ]);

        layout(stack1, phase: EnginePhase.composite);
        nestedTarget1.visitCount = 0;
        nestedTarget2.visitCount = 0;
        expect(computeHitTestRegions(stack1), _payload(<(int, List<Rect>)>[(1, <Rect>[])]));
        expect(nestedTarget1.visitCount, 0);
        expect(nestedTarget2.visitCount, 0);

        // When a second platform view is inside the clipped subtree at (210, 210, 50, 50),
        // a box before PV2 in the clipped subtree is not visited, while a box after PV2 is visited.
        final beforePv2InClip = _CountingHitTestBox();
        final afterPv2InClip = _CountingHitTestBox();

        final clippedSubtreeWithPv2 = _TestClipRectBox(
          clipRect: const Rect.fromLTWH(200, 200, 100, 100),
          child: _stack(<RenderBox>[
            _at(const Rect.fromLTWH(210, 210, 50, 50), beforePv2InClip),
            _at(const Rect.fromLTWH(210, 210, 50, 50), _platformView(2)),
            _at(const Rect.fromLTWH(220, 220, 30, 30), afterPv2InClip),
          ]),
        );

        final RenderStack stack2 = _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 100, 100), _platformView(1)),
          _at(const Rect.fromLTWH(0, 0, 400, 400), clippedSubtreeWithPv2),
        ]);

        layout(stack2, phase: EnginePhase.composite);
        beforePv2InClip.visitCount = 0;
        afterPv2InClip.visitCount = 0;
        expect(
          computeHitTestRegions(stack2),
          _payload(<(int, List<Rect>)>[
            (1, <Rect>[]),
            (2, <Rect>[const Rect.fromLTWH(220, 220, 30, 30)]),
          ]),
        );
        expect(beforePv2InClip.visitCount, 0);
        expect(afterPv2InClip.visitCount, 1);
      },
    );

    test('stops visiting hit-test regions after full cover until next platform view and matches enableEarlyStop: false', () {
      final coveredAfterFullCover = _CountingHitTestBox();
      final RenderStack singlePvFullCoverStack = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(50, 50, 100, 100), _platformView(1)),
        _at(const Rect.fromLTWH(60, 60, 30, 30), _hitTarget()),
        _at(const Rect.fromLTWH(0, 0, 200, 200), _hitTarget()),
        _at(const Rect.fromLTWH(60, 60, 20, 20), coveredAfterFullCover),
      ]);

      layout(singlePvFullCoverStack, phase: EnginePhase.composite);
      coveredAfterFullCover.visitCount = 0;
      final Float64List? earlyStoppedSingle = computeHitTestRegions(singlePvFullCoverStack);
      expect(coveredAfterFullCover.visitCount, 0);
      expect(
        earlyStoppedSingle,
        equals(computeHitTestRegions(singlePvFullCoverStack, enableEarlyStop: false)),
      );
      expect(coveredAfterFullCover.visitCount, 1);

      // When a second platform view appears after the full-cover box, nodes between the
      // full-cover box and PV2 are skipped, while nodes after PV2 in group 2 are visited.
      final skippedInGroup1 = _CountingHitTestBox();
      final visitedInGroup2 = _CountingHitTestBox();
      final RenderStack twoPvFullCoverStack = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(50, 50, 100, 100), _platformView(1)),
        _at(const Rect.fromLTWH(55, 55, 25, 25), _hitTarget()),
        _at(const Rect.fromLTWH(0, 0, 200, 200), _hitTarget()),
        _at(const Rect.fromLTWH(60, 60, 20, 20), skippedInGroup1),
        _at(const Rect.fromLTWH(50, 50, 100, 100), _platformView(2)),
        _at(const Rect.fromLTWH(70, 70, 30, 30), visitedInGroup2),
      ]);

      layout(twoPvFullCoverStack, phase: EnginePhase.composite);
      skippedInGroup1.visitCount = 0;
      visitedInGroup2.visitCount = 0;
      final Float64List? earlyStoppedTwoPv = computeHitTestRegions(twoPvFullCoverStack);
      expect(skippedInGroup1.visitCount, 0);
      expect(visitedInGroup2.visitCount, 1);
      expect(
        earlyStoppedTwoPv,
        equals(computeHitTestRegions(twoPvFullCoverStack, enableEarlyStop: false)),
      );

      // Additional clipped and transformed cases comparing enableEarlyStop: true vs false.
      final cases = <RenderBox>[
        // Clipped subtrees with full and partial cover.
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(50, 50, 100, 100), _platformView(1)),
          _at(const Rect.fromLTWH(25, 25, 200, 200), RenderClipRect(child: _hitTarget())),
          _at(const Rect.fromLTWH(60, 60, 40, 40), RenderClipRect(child: _hitTarget())),
        ]),
        // Translated and scaled subtrees.
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(40, 40, 100, 100), _platformView(1)),
          _at(
            const Rect.fromLTWH(0, 0, 200, 200),
            RenderTransform(
              transform: Matrix4.translationValues(20.0, 20.0, 0.0)
                ..multiply(Matrix4.diagonal3Values(2.0, 2.0, 1.0)),
              child: _hitTarget(),
            ),
          ),
          _at(const Rect.fromLTWH(50, 50, 30, 30), _hitTarget()),
        ]),
      ];

      for (final root in cases) {
        layout(root, phase: EnginePhase.composite);
        expect(
          computeHitTestRegions(root),
          equals(computeHitTestRegions(root, enableEarlyStop: false)),
        );
      }
    });

    test('under a fractional device pixel ratio, a scaled claim covering a mirrored platform view '
        'stops the walk early and matches enableEarlyStop: false', () {
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 1.1);
      final coveredInGroup1 = _CountingHitTestBox();
      final visitedInGroup2 = _CountingHitTestBox();

      final Float64List? withEarlyStop = regionsFor(
        _stack(<RenderBox>[
          // Mirrored about its center, so it covers its own slot.
          _at(
            const Rect.fromLTWH(100, 100, 200, 100),
            RenderTransform(
              transform: Matrix4.diagonal3Values(-1, 1, 1),
              alignment: Alignment.center,
              child: _platformView(1),
            ),
          ),
          // Scaled by 2 from (50, 50) to (50, 50, 350, 250), covering PV1.
          _at(
            const Rect.fromLTWH(50, 50, 150, 100),
            RenderTransform(transform: Matrix4.diagonal3Values(2, 2, 1), child: _hitTarget()),
          ),
          // Mirrored about its center, inside the covering claim.
          _at(
            const Rect.fromLTWH(120, 120, 20, 20),
            RenderTransform(
              transform: Matrix4.diagonal3Values(1, -1, 1),
              alignment: Alignment.center,
              child: coveredInGroup1,
            ),
          ),
          // Scaled by 0.5 about its center to (425, 125, 475, 175).
          _at(
            const Rect.fromLTWH(400, 100, 100, 100),
            RenderTransform(
              transform: Matrix4.diagonal3Values(0.5, 0.5, 1),
              alignment: Alignment.center,
              child: _platformView(2),
            ),
          ),
          // Mirrored about its center and then about its origin, which moves it
          // right by its width to (420, 90, 460, 130), partially covering PV2.
          _at(
            const Rect.fromLTWH(380, 90, 40, 40),
            RenderTransform(
              transform: Matrix4.diagonal3Values(-1, 1, 1),
              alignment: Alignment.center,
              child: RenderTransform(
                transform: Matrix4.diagonal3Values(-1, 1, 1),
                child: _hitTarget(),
              ),
            ),
          ),
          _at(const Rect.fromLTWH(430, 130, 10, 10), visitedInGroup2),
        ]),
      );
      expect(
        withEarlyStop,
        _payloadCloseTo(<(int, List<Rect>)>[
          (1, <Rect>[const Rect.fromLTRB(50, 50, 350, 250)]),
          (
            2,
            <Rect>[const Rect.fromLTRB(420, 90, 460, 130), const Rect.fromLTRB(430, 130, 440, 140)],
          ),
        ], scale: 1.1),
      );

      coveredInGroup1.visitCount = 0;
      visitedInGroup2.visitCount = 0;
      expect(computeHitTestRegions(binding.renderView), equals(withEarlyStop));
      expect(coveredInGroup1.visitCount, 0);
      expect(visitedInGroup2.visitCount, 1);
      expect(
        computeHitTestRegions(binding.renderView, enableEarlyStop: false),
        equals(withEarlyStop),
      );
      expect(coveredInGroup1.visitCount, 1);
    });

    test('clip-miss pruning and containment deduplication compare transformed bounds, not local '
        'bounds', () {
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);
      final insideShrunkClip = _CountingHitTestBox();
      final insideGrownClip = _CountingHitTestBox();

      expect(
        regionsFor(
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(150, 150, 100, 100), _platformView(1)),
            // A 200x200 clip that would overlap PV1 unscaled, but is scaled by
            // 0.5 to (0, 0, 100, 100), missing it.
            _at(
              const Rect.fromLTWH(0, 0, 200, 200),
              RenderTransform(
                transform: Matrix4.diagonal3Values(0.5, 0.5, 1),
                child: RenderClipRect(child: insideShrunkClip),
              ),
            ),
            // A 100x100 clip that would miss PV1 unscaled, but is scaled by 2
            // to (0, 0, 200, 200), overlapping it.
            _at(
              const Rect.fromLTWH(0, 0, 100, 100),
              RenderTransform(
                transform: Matrix4.diagonal3Values(2, 2, 1),
                child: RenderClipRect(child: insideGrownClip),
              ),
            ),
          ]),
        ),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[const Rect.fromLTRB(0, 0, 200, 200)]),
        ], scale: 2.0),
      );
      insideShrunkClip.visitCount = 0;
      insideGrownClip.visitCount = 0;
      computeHitTestRegions(binding.renderView);
      expect(insideShrunkClip.visitCount, 0);
      expect(insideGrownClip.visitCount, 1);

      // Each claim's local bounds are the other way around from its
      // transformed bounds: the 180x180 box scaled by 0.5 is contained in the
      // 100x100 box after it, which is contained in the 60x60 box scaled by 2
      // after it, which contains the 200x200 box scaled by 0.5 after it.
      expect(
        regionsFor(
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
            _at(
              const Rect.fromLTWH(20, 20, 180, 180),
              RenderTransform(transform: Matrix4.diagonal3Values(0.5, 0.5, 1), child: _hitTarget()),
            ),
            _at(const Rect.fromLTWH(10, 10, 100, 100), _hitTarget()),
            _at(
              const Rect.fromLTWH(0, 0, 60, 60),
              RenderTransform(transform: Matrix4.diagonal3Values(2, 2, 1), child: _hitTarget()),
            ),
            _at(
              const Rect.fromLTWH(5, 5, 200, 200),
              RenderTransform(transform: Matrix4.diagonal3Values(0.5, 0.5, 1), child: _hitTarget()),
            ),
            _at(
              const Rect.fromLTWH(200, 200, 20, 40),
              RenderTransform(transform: Matrix4.diagonal3Values(2, 0.5, 1), child: _hitTarget()),
            ),
          ]),
        ),
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[const Rect.fromLTRB(0, 0, 120, 120), const Rect.fromLTRB(200, 200, 240, 220)]),
        ], scale: 2.0),
      );
    });

    test(
      'covering only one of multiple earlier platform views does not trigger premature early-stop',
      () {
        final targetOverPv2AfterPv1Cover = _CountingHitTestBox();
        final targetAfterBothCovered = _CountingHitTestBox();

        // PV1 is at (0, 0, 100, 100) and PV2 is at (0, 200, 100, 300).
        // After PV2, a box covers PV1 completely (0, 0, 120, 120) but does not
        // cover PV2. Early-stop must not activate until all earlier platform
        // views in `groups` are covered, so `targetOverPv2AfterPv1Cover` over PV2
        // is still visited. Once a later box covers both PV1 and PV2
        // (0, 0, 200, 350), `targetAfterBothCovered` is skipped.
        final RenderStack stack = _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 100, 100), _platformView(1)),
          _at(const Rect.fromLTWH(0, 200, 100, 100), _platformView(2)),
          _at(const Rect.fromLTWH(0, 0, 120, 120), _hitTarget()),
          _at(const Rect.fromLTWH(10, 210, 40, 40), targetOverPv2AfterPv1Cover),
          _at(const Rect.fromLTWH(0, 0, 200, 350), _hitTarget()),
          _at(const Rect.fromLTWH(20, 20, 30, 30), targetAfterBothCovered),
        ]);

        layout(stack, phase: EnginePhase.composite);
        targetOverPv2AfterPv1Cover.visitCount = 0;
        targetAfterBothCovered.visitCount = 0;
        final Float64List? withEarlyStop = computeHitTestRegions(stack);
        expect(targetOverPv2AfterPv1Cover.visitCount, 1);
        expect(targetAfterBothCovered.visitCount, 0);
        expect(withEarlyStop, equals(computeHitTestRegions(stack, enableEarlyStop: false)));
      },
    );

    test('absorbing RenderAbsorbPointer still skips its subtree during early-stop and clip-miss, '
        'and still claims post-order over child platform views', () {
      final insideEarlyStoppedAbsorber = _CountingHitTestBox();
      final insideClipMissedAbsorber = _CountingHitTestBox();

      final RenderStack stack = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(50, 50, 100, 100), _platformView(1)),
        // Covers PV1 completely so currentGroupFullyCovered becomes true.
        _at(const Rect.fromLTWH(0, 0, 200, 200), _hitTarget()),
        // Absorbing RenderAbsorbPointer visited while currentGroupFullyCovered is true:
        // its subtree is still visited for platform views (PV2 starts a group),
        // non-platform-view children inside it never claim regions, and the
        // absorber claims its own bounds post-order over PV2.
        _at(
          const Rect.fromLTWH(50, 50, 100, 100),
          RenderAbsorbPointer(
            child: _stack(<RenderBox>[
              _at(const Rect.fromLTWH(0, 0, 100, 100), _platformView(2)),
              _at(const Rect.fromLTWH(10, 10, 20, 20), insideEarlyStoppedAbsorber),
            ]),
          ),
        ),
        // Absorbing RenderAbsorbPointer inside a clipped subtree that misses PV1:
        // its subtree is still visited for platform views (PV3 starts a group),
        // non-platform-view children inside it never claim regions, and the
        // absorber claims its own clipped bounds post-order over PV3.
        _at(
          const Rect.fromLTWH(0, 0, 400, 400),
          _TestClipRectBox(
            clipRect: const Rect.fromLTWH(250, 250, 100, 100),
            child: RenderAbsorbPointer(
              child: _stack(<RenderBox>[
                _at(const Rect.fromLTWH(260, 260, 50, 50), _platformView(3)),
                _at(const Rect.fromLTWH(270, 270, 20, 20), insideClipMissedAbsorber),
              ]),
            ),
          ),
        ),
      ]);

      layout(stack, phase: EnginePhase.composite);
      insideEarlyStoppedAbsorber.visitCount = 0;
      insideClipMissedAbsorber.visitCount = 0;
      final Float64List? withEarlyStop = computeHitTestRegions(stack);
      expect(insideEarlyStoppedAbsorber.visitCount, 0);
      expect(insideClipMissedAbsorber.visitCount, 0);
      expect(
        withEarlyStop,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[const Rect.fromLTWH(0, 0, 200, 200)]),
          (2, <Rect>[const Rect.fromLTWH(50, 50, 100, 100)]),
          (3, <Rect>[const Rect.fromLTWH(250, 250, 100, 100)]),
        ]),
      );
      expect(withEarlyStop, equals(computeHitTestRegions(stack, enableEarlyStop: false)));
    });

    test('computes a fresh Float64List after platform view is removed and re-attached', () {
      final attached = <Float64List?>[];
      debugAttachHitTestRegionsToSceneOverride = (ui.Scene scene, Float64List? regions) {
        attached.add(regions);
      };
      addTearDown(() => debugAttachHitTestRegionsToSceneOverride = null);

      final RenderBox pvPositioned = _at(const Rect.fromLTWH(0, 0, 300, 300), _platformView(1));
      final RenderBox overlay = _at(const Rect.fromLTWH(10, 20, 100, 50), _hitTarget());
      final RenderStack stack = _stack(<RenderBox>[pvPositioned, overlay]);
      final PipelineOwner owner = createViewOwner(stack, onRender: (_) {});
      final Float64List expected = _payload(<(int, List<Rect>)>[
        (1, <Rect>[const Rect.fromLTWH(10, 20, 100, 50)]),
      ]);

      // Frame 1: initial payload is attached.
      compositeOwner(owner);
      expect(attached, hasLength(1));
      final Float64List? frame1Regions = attached.single;
      expect(frame1Regions, expected);

      // Frame 2: removing the platform view clears the cached payload and
      // attaches null to the scene.
      stack.remove(pvPositioned);
      compositeOwner(owner);
      expect(attached, hasLength(2));
      expect(attached.last, isNull);
      expect(debugLastHitTestRegionsFor(owner), isNull);

      // Frame 3: re-attaching the platform view with the exact same overlay coordinates
      // computes and attaches a fresh Float64List rather than reusing frame 1's cleared cache.
      stack.insert(pvPositioned);
      compositeOwner(owner);
      expect(attached, hasLength(3));
      expect(attached.last, isNot(same(frame1Regions)));
      expect(attached.last, expected);
      expect(debugLastHitTestRegionsFor(owner), same(attached.last));
    });

    test(
      'a non-finite transformed claim does not mark own bounds claimed or skip child targets',
      () {
        binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);
        const childRect = Rect.fromLTWH(10, 10, 40, 40);
        final container = RenderProxyBox(_stack(<RenderBox>[_at(childRect, _hitTarget())]));
        registerHitTestRegionVisitor(container, (HitTestRegionVisitor visitor) {
          visitor(const Rect.fromLTRB(0, 0, 1e308, 100));
        });
        final RenderStack root = _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(1)),
          _at(const Rect.fromLTWH(0, 0, 100, 100), container),
        ]);
        registerHitTestRegionOutsideBoundsFilter(root, () => true);

        final Float64List expected = _payload(<(int, List<Rect>)>[
          (1, <Rect>[childRect]),
        ], scale: 2.0);
        final Float64List? withEarlyStop = regionsFor(root);
        final Float64List? withoutEarlyStop = computeHitTestRegions(
          binding.renderView,
          enableEarlyStop: false,
        );
        expect(withoutEarlyStop, expected);
        expect(withEarlyStop, expected);
      },
    );

    test('a perspective-folded claim does not mark own bounds claimed or skip child targets', () {
      // The synthetic visitor claims (0, 0, 200, 50) on a RenderProxyBox whose
      // hitTest only delegates to its child.
      debugCheckHitTestRegions = false;
      // w = 1 - 0.01 * x: (0, 0, 50, 50) translated by (250, 100) maps to
      // (250, 100, 350, 200), while (0, 0, 200, 50) crosses w = 0 and folds to
      // (50, 50, 250, 150). Both are finite and overlap PV1.
      final perspective = Matrix4.identity()..setEntry(3, 0, -0.01);
      final container = RenderProxyBox(
        _stack(<RenderBox>[_at(const Rect.fromLTWH(0, 0, 50, 25), _hitTarget())]),
      );
      registerHitTestRegionVisitor(container, (HitTestRegionVisitor visitor) {
        visitor(const Rect.fromLTWH(0, 0, 200, 50));
      });
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTRB(100, 50, 400, 250), _platformView(1)),
        _at(
          const Rect.fromLTWH(250, 100, 50, 50),
          RenderTransform(transform: perspective, child: container),
        ),
      ]);

      final Float64List expected = _payload(<(int, List<Rect>)>[
        (1, <Rect>[const Rect.fromLTRB(50, 50, 250, 150), const Rect.fromLTRB(250, 100, 350, 150)]),
      ]);
      final Float64List? withEarlyStop = regionsFor(root);
      final Float64List? withoutEarlyStop = computeHitTestRegions(
        binding.renderView,
        enableEarlyStop: false,
      );
      expect(withoutEarlyStop, expected);
      expect(withEarlyStop, expected);
    });

    test('a non-finite paint clip does not prune finite overlapping child targets', () {
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);
      final cases = <(String, Rect)>[
        ('single-axis infinite local clip', const Rect.fromLTRB(0, 0, double.infinity, 40)),
        ('finite local clip overflowing under DPR', const Rect.fromLTRB(0, 0, 1e308, 40)),
      ];
      final Float64List expected = _payload(<(int, List<Rect>)>[
        (1, <Rect>[const Rect.fromLTRB(10, 10, 50, 40)]),
      ], scale: 2.0);

      for (final (String description, Rect clipRect) in cases) {
        final clipBox = _TestClipRectBox(
          clipRect: clipRect,
          child: _stack(<RenderBox>[_at(const Rect.fromLTWH(10, 10, 40, 50), _hitTarget())]),
        );
        registerHitTestRegionOutsideBoundsFilter(clipBox, () => true);
        final RenderStack root = _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(1)),
          _at(const Rect.fromLTWH(0, 0, 100, 100), clipBox),
        ]);
        registerHitTestRegionOutsideBoundsFilter(root, () => true);

        final Float64List? withEarlyStop = regionsFor(root);
        expect(withEarlyStop, expected, reason: description);
        expect(
          computeHitTestRegions(binding.renderView, enableEarlyStop: false),
          expected,
          reason: description,
        );
      }
    });

    test(
      'an overflowing descendant bounds clip does not prune finite overlapping child targets',
      () {
        binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);
        // Exact powers of two so 2 * huge is finite, 2 * huge * 20 overflows to
        // infinity, 2 * tiny * 20 stays normal and positive, and huge * tiny == 1
        // without rounding error.
        final double huge = math.pow(2.0, 1020).toDouble();
        final double tiny = math.pow(2.0, -1020).toDouble();
        Matrix4 scale(double x, double y) => Matrix4.diagonal3Values(x, y, 1);
        final RenderStack root = _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(1)),
          _at(
            const Rect.fromLTWH(0, 0, 20, 20),
            RenderTransform(
              transform: scale(huge, tiny),
              child: RenderProxyBox(
                RenderTransform(transform: scale(tiny, huge), child: _hitTarget()),
              ),
            ),
          ),
        ]);
        registerHitTestRegionOutsideBoundsFilter(root, () => true);

        final Float64List expected = _payload(<(int, List<Rect>)>[
          (1, <Rect>[Rect.fromLTRB(0, 0, 20, 20 * tiny)]),
        ], scale: 2.0);
        final Float64List? withEarlyStop = regionsFor(root);
        expect(withEarlyStop, expected);
        expect(computeHitTestRegions(binding.renderView, enableEarlyStop: false), expected);
      },
    );

    test('an unregistered hit-testable transparent platform view covered by a claim is skipped '
        'without skipping later platform views', () {
      const pv1Cover = Rect.fromLTWH(0, 0, 100, 100);
      const pv2Claim = Rect.fromLTWH(210, 10, 40, 40);
      final RenderStack root = _stack(<RenderBox>[
        _at(
          pv1Cover,
          _HitTestableTransparentPlatformViewRenderBox(controller: FakePlatformViewController(1)),
        ),
        _at(pv1Cover, _hitTarget()),
        _at(const Rect.fromLTWH(200, 0, 100, 100), _platformView(2)),
        _at(pv2Claim, _hitTarget()),
      ]);
      final Float64List expected = _payload(<(int, List<Rect>)>[
        (2, <Rect>[pv2Claim]),
      ]);
      final Float64List? withEarlyStop = regionsFor(root);
      expect(attachedPlatformViewsFor(binding.rootPipelineOwner), hasLength(1));
      expect(withEarlyStop, expected);
      expect(computeHitTestRegions(binding.renderView, enableEarlyStop: false), expected);
    });

    test('an unregistered hit-testable transparent platform view is skipped without overflowing '
        'the visited platform view count', () {
      const pv1Claim = Rect.fromLTWH(10, 10, 40, 40);
      const pv2Claim = Rect.fromLTWH(210, 10, 40, 40);
      const pv3Claim = Rect.fromLTWH(410, 10, 40, 40);
      final RenderStack root = _stack(<RenderBox>[
        _at(
          const Rect.fromLTWH(0, 0, 100, 100),
          _HitTestableTransparentPlatformViewRenderBox(controller: FakePlatformViewController(1)),
        ),
        _at(pv1Claim, _hitTarget()),
        _at(const Rect.fromLTWH(200, 0, 100, 100), _platformView(2)),
        _at(pv2Claim, _hitTarget()),
        _at(
          const Rect.fromLTWH(400, 0, 100, 100),
          _HitTestableTransparentPlatformViewRenderBox(controller: FakePlatformViewController(3)),
        ),
        _at(pv3Claim, _hitTarget()),
      ]);
      final Float64List expected = _payload(<(int, List<Rect>)>[
        (2, <Rect>[pv2Claim]),
      ]);
      final Float64List? withEarlyStop = regionsFor(root);
      expect(attachedPlatformViewsFor(binding.rootPipelineOwner), hasLength(1));
      expect(withEarlyStop, expected);
      expect(computeHitTestRegions(binding.renderView, enableEarlyStop: false), expected);
    });

    test('a NaN paint clip drops finite overlapping child targets without hiding unclipped '
        'siblings', () {
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);
      const siblingRect = Rect.fromLTWH(120, 10, 40, 40);
      final clipCases = <(String, Rect)>[
        ('NaN right', const Rect.fromLTRB(0, 0, double.nan, 40)),
        ('NaN left', const Rect.fromLTRB(double.nan, 0, 40, 40)),
      ];
      final transforms = <(String, Matrix4)>[
        ('identity', Matrix4.identity()),
        ('rotated', Matrix4.rotationZ(math.pi / 4)),
        ('perspective', Matrix4.identity()..setEntry(3, 0, 0.01)),
      ];
      final Float64List expected = _payload(<(int, List<Rect>)>[
        (1, <Rect>[siblingRect]),
      ], scale: 2.0);

      for (final (String clipLabel, Rect clipRect) in clipCases) {
        for (final (String transformLabel, Matrix4 transform) in transforms) {
          final clipBox = _TestClipRectBox(
            clipRect: clipRect,
            child: _stack(<RenderBox>[_at(const Rect.fromLTWH(10, 10, 40, 40), _hitTarget())]),
          );
          registerHitTestRegionOutsideBoundsFilter(clipBox, () => true);
          final RenderStack root = _stack(<RenderBox>[
            _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(1)),
            _at(
              const Rect.fromLTWH(0, 0, 100, 100),
              RenderTransform(transform: transform, child: clipBox),
            ),
            _at(siblingRect, _hitTarget()),
          ]);
          registerHitTestRegionOutsideBoundsFilter(root, () => true);

          final reason = '$clipLabel ($transformLabel)';
          expect(regionsFor(root), expected, reason: reason);
          expect(
            computeHitTestRegions(binding.renderView, enableEarlyStop: false),
            expected,
            reason: reason,
          );
        }
      }
    });

    test('a rotated or mirrored claim containing transformed own bounds skips child targets', () {
      const siblingRect = Rect.fromLTWH(300, 300, 40, 40);
      final cases = <(String, Matrix4, Rect)>[
        ('mirrored', Matrix4.diagonal3Values(-1, 1, 1), const Rect.fromLTRB(40, 90, 110, 160)),
        (
          'rotated',
          Matrix4.rotationZ(math.pi / 4),
          const Rect.fromLTRB(
            100 - 35 * math.sqrt2,
            100 - 10 * math.sqrt2,
            100 + 35 * math.sqrt2,
            100 + 60 * math.sqrt2,
          ),
        ),
      ];

      for (final (String label, Matrix4 transform, Rect expectedClaim) in cases) {
        final childTarget = _CountingHitTestBox();
        final siblingTarget = _CountingHitTestBox();
        final container = RenderProxyBox(
          _stack(<RenderBox>[_at(const Rect.fromLTWH(10, 10, 20, 20), childTarget)]),
        );
        registerHitTestRegionVisitor(container, (HitTestRegionVisitor visitor) {
          visitor(const Rect.fromLTRB(-10, -10, 60, 60));
        });
        final RenderStack root = _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
          _at(
            const Rect.fromLTWH(100, 100, 50, 50),
            RenderTransform(transform: transform, child: container),
          ),
          _at(siblingRect, siblingTarget),
        ]);

        layout(root, phase: EnginePhase.composite);
        childTarget.visitCount = 0;
        siblingTarget.visitCount = 0;
        final Float64List? withEarlyStop = computeHitTestRegions(binding.renderView);
        expect(childTarget.visitCount, 0, reason: label);
        expect(siblingTarget.visitCount, 1, reason: label);

        final Float64List? withoutEarlyStop = computeHitTestRegions(
          binding.renderView,
          enableEarlyStop: false,
        );
        expect(childTarget.visitCount, 1, reason: label);
        expect(withEarlyStop, withoutEarlyStop, reason: label);
        expect(
          withEarlyStop,
          _payloadCloseTo(<(int, List<Rect>)>[
            (1, <Rect>[expectedClaim, siblingRect]),
          ]),
          reason: label,
        );
      }
    });

    test('an overflowing self-bounds claim does not mark own bounds claimed or skip a finite '
        'rescaled child target', () {
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);
      final double huge = math.pow(2.0, 1020).toDouble();
      final double tiny = math.pow(2.0, -1020).toDouble();
      Matrix4 scale(double x, double y) => Matrix4.diagonal3Values(x, y, 1);
      final RenderStack root = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(1)),
        _at(
          const Rect.fromLTWH(0, 0, 20, 20),
          RenderTransform(
            transform: scale(huge, tiny),
            child: RenderPointerListener(
              behavior: HitTestBehavior.opaque,
              child: RenderTransform(transform: scale(tiny, huge), child: _hitTarget()),
            ),
          ),
        ),
      ]);
      registerHitTestRegionOutsideBoundsFilter(root, () => true);

      final Float64List expected = _payload(<(int, List<Rect>)>[
        (1, <Rect>[Rect.fromLTRB(0, 0, 20, 20 * tiny)]),
      ], scale: 2.0);
      expect(regionsFor(root), expected);
      expect(computeHitTestRegions(binding.renderView, enableEarlyStop: false), expected);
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
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[fullCoverRect]),
        ]),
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
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[fullCoverRect]),
          (3, <Rect>[claimOverPv3]),
        ]),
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

      beforePvSubtree.visitChildrenCount = 0;
      final Float64List? withEarlyStop = computeHitTestRegions(root);
      expect(
        withEarlyStop,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[overlayClaim]),
        ]),
      );
      expect(beforePvSubtree.visitChildrenCount, 0);

      final Float64List? withoutEarlyStop = computeHitTestRegions(root, enableEarlyStop: false);
      expect(withEarlyStop, equals(withoutEarlyStop));
      expect(beforePvSubtree.visitChildrenCount, 1);

      // Calling computeHitTestRegions directly on a non-root subtree that
      // contains no platform views returns null immediately without walking,
      // even though the pipeline owner has a platform view attached elsewhere.
      beforePvSubtree.visitChildrenCount = 0;
      expect(computeHitTestRegions(beforePvSubtree), isNull);
      expect(beforePvSubtree.visitChildrenCount, 0);

      expect(computeHitTestRegions(beforePvSubtree, enableEarlyStop: false), isNull);
      expect(beforePvSubtree.visitChildrenCount, 1);
    });

    test('excludes transparent, non-hit-testable, invisible, and unlaid-out platform views from ancestor traversal and skips subtrees after zero-size or unpainted views', () {
      _setInvisiblePlatformViews(const <int>{2});

      final transparentSubtree = _CountingVisitChildrenBox(
        child: _platformView(1, hitTestBehavior: PlatformViewHitTestBehavior.transparent),
      );
      final invisibleSubtree = _CountingVisitChildrenBox(child: _platformView(2));
      final nonHitTestableSubtree = _CountingVisitChildrenBox(
        child: _NonHitTestablePlatformViewRenderBox(controller: FakePlatformViewController(6)),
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

      transparentSubtree.visitChildrenCount = 0;
      invisibleSubtree.visitChildrenCount = 0;
      nonHitTestableSubtree.visitChildrenCount = 0;
      unlaidOutSubtree.visitChildrenCount = 0;
      afterZeroSizeSubtree.visitChildrenCount = 0;
      afterUnpaintedSubtree.visitChildrenCount = 0;

      final Float64List? withEarlyStop = computeHitTestRegions(root);
      expect(
        withEarlyStop,
        _payload(<(int, List<Rect>)>[
          (5, <Rect>[claimOverPv5]),
        ]),
      );
      expect(transparentSubtree.visitChildrenCount, 0);
      expect(invisibleSubtree.visitChildrenCount, 0);
      expect(nonHitTestableSubtree.visitChildrenCount, 0);
      expect(unlaidOutSubtree.visitChildrenCount, 0);
      expect(afterZeroSizeSubtree.visitChildrenCount, 0);
      expect(afterUnpaintedSubtree.visitChildrenCount, 0);

      final Float64List? withoutEarlyStop = computeHitTestRegions(root, enableEarlyStop: false);
      expect(withEarlyStop, equals(withoutEarlyStop));
      expect(transparentSubtree.visitChildrenCount, 1);
      expect(invisibleSubtree.visitChildrenCount, 1);
      expect(nonHitTestableSubtree.visitChildrenCount, 1);
      expect(unlaidOutSubtree.visitChildrenCount, 1);
      expect(afterZeroSizeSubtree.visitChildrenCount, 1);
      expect(afterUnpaintedSubtree.visitChildrenCount, 1);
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

        pruned.visitChildrenCount = 0;
        final Float64List? withEarlyStop = computeHitTestRegions(root);
        expect(
          withEarlyStop,
          _payload(<(int, List<Rect>)>[
            (1, testCase.expectedPv1Rects),
            (2, <Rect>[claimOverPv2]),
          ]),
          reason: testCase.description,
        );
        expect(pruned.visitChildrenCount, 0, reason: testCase.description);

        final Float64List? withoutEarlyStop = computeHitTestRegions(root, enableEarlyStop: false);
        expect(withEarlyStop, equals(withoutEarlyStop), reason: testCase.description);
        expect(pruned.visitChildrenCount, 1, reason: testCase.description);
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
      final Float64List expectedFrame1 = _payload(<(int, List<Rect>)>[
        (1, <Rect>[claimInBranchA]),
        (2, <Rect>[claimOverPv2]),
      ]);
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
      final Float64List expectedFrame2 = _payload(<(int, List<Rect>)>[
        (1, <Rect>[fullCoverInBranchB]),
        (2, <Rect>[claimOverPv2]),
      ]);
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
      flushOwner(owner);
      final Float64List expectedFrame3 = _payload(<(int, List<Rect>)>[
        (2, <Rect>[claimOverPv2]),
      ]);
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
          final RenderBox root = topology.build();
          layout(root, phase: EnginePhase.composite);
          final Float64List? withEarlyStop = computeHitTestRegions(root);
          final Float64List? withoutEarlyStop = computeHitTestRegions(root, enableEarlyStop: false);
          expect(withEarlyStop, isNotNull, reason: topology.description);
          expect(withEarlyStop, equals(withoutEarlyStop), reason: topology.description);
          expect(
            withEarlyStop!.buffer.asUint8List(
              withEarlyStop.offsetInBytes,
              withEarlyStop.lengthInBytes,
            ),
            equals(
              withoutEarlyStop!.buffer.asUint8List(
                withoutEarlyStop.offsetInBytes,
                withoutEarlyStop.lengthInBytes,
              ),
            ),
            reason: topology.description,
          );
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

      final Float64List expected = _payload(<(int, List<Rect>)>[
        (1, <Rect>[claim1]),
        (2, <Rect>[claim2]),
      ]);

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
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[claim1]),
        ]),
      );
      final Float64List? subtreeBRegions = computeHitTestRegions(
        subtreeB,
        totalVisiblePlatformViews: 1,
      );
      expect(subtreeBRegions, equals(computeHitTestRegions(subtreeB, enableEarlyStop: false)));
      expect(
        subtreeBRegions,
        _payload(<(int, List<Rect>)>[
          (2, <Rect>[fullCover2]),
          (3, <Rect>[claim3]),
        ]),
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

      afterSingular.visitChildrenCount = 0;
      afterNonFinite.visitChildrenCount = 0;
      final Float64List? withEarlyStop = computeHitTestRegions(root);
      expect(
        withEarlyStop,
        _payload(<(int, List<Rect>)>[
          (3, <Rect>[claimOverPv3]),
        ]),
      );
      expect(afterSingular.visitChildrenCount, 0);
      expect(afterNonFinite.visitChildrenCount, 0);

      expect(computeHitTestRegions(root, enableEarlyStop: false), equals(withEarlyStop));
      expect(afterSingular.visitChildrenCount, 1);
      expect(afterNonFinite.visitChildrenCount, 1);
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

      beforePv1.visitChildrenCount = 0;
      prunedUnderFg.visitChildrenCount = 0;
      prunedUnderPostOrder.visitChildrenCount = 0;
      final Float64List? withEarlyStop = computeHitTestRegions(nonRootSubtree);
      expect(
        withEarlyStop,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[fgRect, postOrderGlobalRect]),
          (2, <Rect>[claimOverPv2]),
        ]),
      );
      expect(beforePv1.visitChildrenCount, 0);
      expect(prunedUnderFg.visitChildrenCount, 0);
      expect(prunedUnderPostOrder.visitChildrenCount, 0);

      final Float64List? withoutEarlyStop = computeHitTestRegions(
        nonRootSubtree,
        enableEarlyStop: false,
      );
      expect(withEarlyStop, equals(withoutEarlyStop));
      expect(beforePv1.visitChildrenCount, 1);
      expect(prunedUnderFg.visitChildrenCount, 1);
      expect(prunedUnderPostOrder.visitChildrenCount, 1);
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

      Float64List? payloadWithCheck;
      final List<FlutterErrorDetails> firstFrameErrors = captureFrameErrors(() {
        payloadWithCheck = regionsFor(root);
      });
      expect(payloadWithCheck, _payload(<(int, List<Rect>)>[(1, <Rect>[])]));
      expect(firstFrameErrors, hasLength(1));
      expect(firstFrameErrors.single.toString(), contains(describeIdentity(unclaimedBox)));

      final List<FlutterErrorDetails> secondFrameErrors = captureFrameErrors(regionsAfterFrame);
      expect(secondFrameErrors, hasLength(1));
      expect(secondFrameErrors.single.toString(), contains(describeIdentity(unclaimedBox)));

      debugCheckHitTestRegions = false;
      Float64List? payloadWithoutCheck;
      final List<FlutterErrorDetails> disabledErrors = captureFrameErrors(() {
        payloadWithoutCheck = regionsAfterFrame();
      });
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

      Float64List? payloadWithCheck;
      final List<FlutterErrorDetails> firstFrameErrors = captureFrameErrors(() {
        payloadWithCheck = regionsFor(root);
      });
      expect(
        payloadWithCheck,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[overclaimedRect]),
        ]),
      );
      expect(firstFrameErrors, hasLength(1));
      expect(firstFrameErrors.single.toString(), contains(describeIdentity(overclaimingBox)));

      final List<FlutterErrorDetails> secondFrameErrors = captureFrameErrors(regionsAfterFrame);
      expect(secondFrameErrors, hasLength(1));
      expect(secondFrameErrors.single.toString(), contains(describeIdentity(overclaimingBox)));

      debugCheckHitTestRegions = false;
      Float64List? payloadWithoutCheck;
      final List<FlutterErrorDetails> disabledErrors = captureFrameErrors(() {
        payloadWithoutCheck = regionsAfterFrame();
      });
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

      Float64List? regions;
      final List<FlutterErrorDetails> errors = captureFrameErrors(() {
        regions = regionsFor(root);
      });
      expect(errors, isEmpty);
      expect(
        regions,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[opaqueOverPv1]),
          (2, <Rect>[opaqueOverPv2]),
        ], scale: 2.0),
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
          final translucentPv = PlatformViewRenderBox(
            controller: FakePlatformViewController(3),
            hitTestBehavior: PlatformViewHitTestBehavior.translucent,
            gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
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
            <String>[
              for (final FlutterErrorDetails e in errors) e.exceptionAsString().split('\n').first,
            ],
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
      Float64List? checkedPayload;
      final List<FlutterErrorDetails> errors = captureFrameErrors(() {
        checkedPayload = regionsAfterFrame();
      });
      expect(checkedPayload, equals(uncheckedPayload));
      expect(errors, hasLength(1));
      expect(errors.single.toString(), contains(describeIdentity(unclaimed)));
    });

    test('reports nothing for opaque ancestors and earlier absorbers under translucent or ignored platform views, while catching unclaimed absorbers painted above them', () {
      PlatformViewRenderBox translucentPlatformView(int viewId) {
        return PlatformViewRenderBox(
          controller: FakePlatformViewController(viewId),
          hitTestBehavior: PlatformViewHitTestBehavior.translucent,
          gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
        );
      }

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
          _at(const Rect.fromLTWH(0, 0, 200, 200), translucentPlatformView(1)),
          _at(const Rect.fromLTWH(20, 20, 80, 80), _platformView(4)),
          _at(const Rect.fromLTWH(220, 0, 200, 200), RenderIgnorePointer(child: _platformView(2))),
        ]),
      );
      Float64List? validPayload;
      final List<FlutterErrorDetails> validErrors = captureFrameErrors(() {
        validPayload = regionsFor(validRoot);
      });
      expect(validErrors, isEmpty);
      expect(validPayload, _payload(<(int, List<Rect>)>[(1, <Rect>[]), (2, <Rect>[])]));

      // 2. An unclaimed absorbing box painted *above* a translucent platform
      // view inside an opaque ancestor still reports an under-claim.
      final RenderStack innerStack = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 200, 200), translucentPlatformView(3)),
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

      Float64List? regions;
      final List<FlutterErrorDetails> errors = captureFrameErrors(() {
        regions = regionsFor(root);
      });
      expect(
        regions,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[foregroundRect]),
          (2, <Rect>[]),
          (3, <Rect>[]),
        ]),
      );
      expect(
        <String>[
          for (final FlutterErrorDetails e in errors) e.exceptionAsString().split('\n').first,
        ],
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

      Float64List? regions;
      final List<FlutterErrorDetails> errors = captureFrameErrors(() {
        regions = regionsFor(root);
      });
      expect(
        regions,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[opaqueRect, absorbedRect, nestedAbsorbedRect]),
        ]),
      );
      expect(
        <String>[
          for (final FlutterErrorDetails e in errors) e.exceptionAsString().split('\n').first,
        ],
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

      Float64List? regions;
      final List<FlutterErrorDetails> errors = captureFrameErrors(() {
        regions = regionsFor(root);
      });
      expect(
        regions,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[absorbedRect, paddedInnerRect, transformedInnerRect]),
          (2, <Rect>[ancestorFgRect]),
          (3, <Rect>[]),
        ]),
      );
      expect(
        <String>[
          for (final FlutterErrorDetails e in errors) e.exceptionAsString().split('\n').first,
        ],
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
        Float64List? regions;
        final List<FlutterErrorDetails> errors = captureFrameErrors(() {
          regions = i == 0 ? regionsFor(root) : regionsAfterFrame();
        });
        expect(errors, isEmpty, reason: 'step $i');
        expect(
          regions,
          _payload(<(int, List<Rect>)>[
            (1, <Rect>[]),
            (2, <Rect>[]),
            (3, <Rect>[]),
            (4, <Rect>[]),
            (5, <Rect>[if (claims) toggledRect]),
          ]),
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

      Float64List? regions;
      final List<FlutterErrorDetails> errors = captureFrameErrors(() {
        regions = regionsFor(root);
      });
      expect(
        regions,
        _payload(<(int, List<Rect>)>[
          (1, <Rect>[directRect]),
          (2, <Rect>[ignoredPvRect]),
          (3, <Rect>[stackedAbsorberGlobal]),
          (4, <Rect>[behindSiblingRect]),
          (5, <Rect>[]),
          (6, <Rect>[]),
          (7, <Rect>[]),
        ]),
      );
      expect(
        <String>[
          for (final FlutterErrorDetails e in errors) e.exceptionAsString().split('\n').first,
        ],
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
        <String>[
          for (final FlutterErrorDetails e in opaqueErrors) e.exceptionAsString().split('\n').first,
        ],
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
        <String>[
          for (final FlutterErrorDetails e in errors) e.exceptionAsString().split('\n').first,
        ],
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
        <String>[
          for (final FlutterErrorDetails e in errors) e.exceptionAsString().split('\n').first,
        ],
        unorderedMatches(<Matcher>[
          allOf(contains('over-claim'), contains(describeIdentity(partiallyShadowedOverclaimer))),
          allOf(contains('over-claim'), contains(describeIdentity(aboveLowerExcludedOverclaimer))),
        ]),
      );
    });
  });
}
