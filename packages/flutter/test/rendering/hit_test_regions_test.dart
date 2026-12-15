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

PlatformViewRenderBox _platformView(
  int viewId, {
  PlatformViewHitTestBehavior hitTestBehavior = PlatformViewHitTestBehavior.opaque,
}) => PlatformViewRenderBox(
  controller: FakePlatformViewController(viewId),
  hitTestBehavior: hitTestBehavior,
  gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
);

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

/// A box with custom hit testing that accepts pointer events only within
/// [regions] (in its local coordinates, which may extend beyond its own
/// bounds), and reports those regions via [registerHitTestRegionVisitor].
class _RegionHitTestBox extends RenderBox {
  _RegionHitTestBox(this.regions) {
    registerHitTestRegionVisitor(this, (HitTestRegionVisitor visitor) {
      regions.forEach(visitor);
    });
  }

  final List<Rect> regions;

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

ViewConfiguration _viewConfiguration({double devicePixelRatio = 1.0}) {
  final logical = BoxConstraints.tight(const Size(800.0, 600.0));
  return ViewConfiguration(
    logicalConstraints: logical,
    physicalConstraints: logical * devicePixelRatio,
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
    debugEnableHitTestRegionsOnAllPlatforms = false;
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
  }) {
    final owner = PipelineOwner(onNeedVisualUpdate: onNeedVisualUpdate);
    parent?.adoptChild(owner);
    final view = RenderView(
      configuration: _viewConfiguration(),
      view: _FakeFlutterView(viewId: nextFakeViewId++, onRender: onRender),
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
      final Rect overhangingClaim = _ltwh(0, 0, 800, 600);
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
          1: [],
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
        _oneGroup(2, <Rect>[const Rect.fromLTRB(40, 40, 60, 60)]),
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
      expect(
        regionsFor(_pvStack(1, [_at(absorber, absorbingOver(2)), _targetAt(barrier)])),
        _payload({
          1: [],
          2: [absorber, barrier],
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

        // Scrolling back into view paints PV 1 and moves overlay onto PV 1's group.
        viewport.offset = ViewportOffset.zero();
        expect(
          regionsAfterFrame(),
          _payload({
            0: [],
            1: [_ltwh(0, 0, 400, 200), overlay],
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

    test('a mouse region claims its own bounds only while it is opaque and its behavior is '
        'opaque, but its children claim either way', () {
      final mouseRegion = RenderMouseRegion(opaque: false, child: _gateChild());
      final RenderStack root = _gateOverPlatformView(mouseRegion);
      // Applied in order to the same mouse region, one frame each, so each
      // row also checks that the pass sees the values set since the last one.
      final cases = <(bool opaque, HitTestBehavior behavior, List<Rect> claimed)>[
        (false, HitTestBehavior.opaque, <Rect>[_gateChildRect]),
        (true, HitTestBehavior.opaque, <Rect>[_gateRect, _gateChildRect]),
        (false, HitTestBehavior.opaque, <Rect>[_gateChildRect]),
        (true, HitTestBehavior.translucent, <Rect>[_gateChildRect]),
        (true, HitTestBehavior.deferToChild, <Rect>[_gateChildRect]),
        (false, HitTestBehavior.translucent, <Rect>[_gateChildRect]),
        (false, HitTestBehavior.deferToChild, <Rect>[_gateChildRect]),
        (true, HitTestBehavior.opaque, <Rect>[_gateRect, _gateChildRect]),
      ];
      final results = <String, Float64List?>{};
      final expected = <String, Float64List>{};
      for (final (bool opaque, HitTestBehavior behavior, List<Rect> claimed) in cases) {
        mouseRegion
          ..opaque = opaque
          ..hitTestBehavior = behavior;
        final description = '${results.length}: opaque: $opaque, $behavior';
        results[description] = results.isEmpty ? regionsFor(root) : regionsAfterFrame();
        expected[description] = _oneGroup(1, claimed);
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
        _payload(<int, List<Rect>>{
          1: <Rect>[innerOpaqueRegion],
          2: <Rect>[overPv2, outerOpaqueRegion],
        }),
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
          // before platform view 2, so only claims made after it remain.
          expected[description] = _payload(<int, List<Rect>>{
            if (underPlatformView) 1: <Rect>[if (c.claimsBefore) wrapperRect],
            2: <Rect>[if (c.childClaims) childRect, if (c.claimsAfter) wrapperRect],
          });
        }
      }
      expect(results, expected);
    });

    test('nested claims made after a subtree land in paint order in the group of the last '
        'platform view painted before them', () {
      const foregroundRect = Rect.fromLTWH(50, 50, 300, 300);
      const absorberRect = Rect.fromLTWH(100, 100, 100, 100);
      const targetRect = Rect.fromLTWH(250, 250, 50, 50);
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
      // The inner claims made after a subtree precede the outer one, and each
      // follows the platform views painted inside its subtree.
      expect(
        regions,
        _payload(<int, List<Rect>>{
          1: <Rect>[],
          2: <Rect>[],
          3: <Rect>[],
          4: <Rect>[absorberRect, targetRect, foregroundRect],
          5: <Rect>[siblingRect],
        }),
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

      expect(regionsFor(root), _payload(<int, List<Rect>>{1: <Rect>[], 2: <Rect>[]}));

      gate.childrenHitTestable = true;
      expect(
        regionsAfterFrame(),
        _payload(<int, List<Rect>>{
          1: <Rect>[opaqueOverPv1],
          2: <Rect>[opaqueOverPv2],
        }),
      );

      gate.childrenHitTestable = false;
      expect(regionsAfterFrame(), _payload(<int, List<Rect>>{1: <Rect>[], 2: <Rect>[]}));

      // Also gates descendants when registered on a non-RenderBox (RenderSliver).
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
        _payload(<int, List<Rect>>{1: <Rect>[], 3: <Rect>[]}),
      );
      sliverChildrenHitTestable = true;
      expect(
        regionsAfterFrame(),
        _payload(<int, List<Rect>>{
          1: <Rect>[const Rect.fromLTWH(10, 10, 40, 30)],
          3: <Rect>[const Rect.fromLTWH(10, 60, 40, 30)],
        }),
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
        _oneGroup(1, <Rect>[claim]),
      );
      expect(calledHooks, isEmpty);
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
          _oneGroup(1, <Rect>[
            const Rect.fromLTRB(30, 20, 50, 40),
            const Rect.fromLTRB(200, 90, 215, 110),
            const Rect.fromLTRB(10, 0, 30, 20),
          ], scale: 2.0),
        );
      },
    );

    test('registerPostOrderHitTestRegionVisitor overrides claim after the subtree, transformed and '
        'clipped like other claims, and only where pointer events can reach the box', () {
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
            child: _PostOrderRegionBox(
              <Rect>[const Rect.fromLTRB(0, 0, 10, 10)],
              child: _stack(<RenderBox>[_at(const Rect.fromLTWH(0, 0, 50, 50), _platformView(3))]),
            ),
          ),
        ),
      ]);

      // The regions are claimed after the box's subtree, so they are attributed
      // to platform view 2 and follow its child's claim. Each local rect is
      // transformed to logical (20 + 2l, 10 + 2t, 20 + 2r, 10 + 2b), clipped at
      // x = 215, and scaled by the device pixel ratio of 2.
      expect(
        regionsFor(stack),
        _payload(<int, List<Rect>>{
          1: <Rect>[],
          2: <Rect>[
            const Rect.fromLTRB(140, 10, 180, 50),
            const Rect.fromLTRB(30, 20, 50, 40),
            const Rect.fromLTRB(200, 90, 215, 110),
          ],
          3: <Rect>[],
        }, scale: 2.0),
      );
    });

    test('claims made after a subtree use the transform and hit-test clip of the box that makes '
        'them, not those of the descendants visited before them', () {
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
                child: _stack(<RenderBox>[
                  _at(const Rect.fromLTWH(0, 0, 50, 50), _platformView(3)),
                ]),
              ),
            ),
          ]),
        ),
      ]);

      expect(
        regionsFor(stack),
        _payload(<int, List<Rect>>{
          1: <Rect>[],
          2: <Rect>[const Rect.fromLTRB(120, 120, 140, 140), foregroundRect],
          3: <Rect>[const Rect.fromLTRB(225, 225, 350, 350)],
        }),
      );
    });

    test('registerHitTestRegionOutsideBoundsFilter toggles child hit bounds without clipping '
        'overflowing platform views', () {
      // The gate is laid out at (100, 100, 150, 150) over platform view 1 and
      // wraps a hit target shifted to (125, 125, 175, 175).
      const boxRect = Rect.fromLTWH(100, 100, 50, 50);
      const outside = Offset(160, 160);
      final RenderBox target = _hitTarget();

      final proxy = _RenderHitTestOutsideBoundsGate(
        outsideBounds: false,
        child: RenderFractionalTranslation(translation: const Offset(0.5, 0.5), child: target),
      );
      final RenderStack stack = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(1)),
        _at(boxRect, proxy),
      ]);
      expect(regionsFor(stack), _oneGroup(1, <Rect>[const Rect.fromLTRB(125, 125, 150, 150)]));
      expect(_hitTargetsAt(stack, outside), isNot(contains(target)));

      proxy.outsideBounds = true;
      expect(regionsAfterFrame(), _oneGroup(1, <Rect>[const Rect.fromLTRB(125, 125, 175, 175)]));
      expect(_hitTargetsAt(stack, outside), contains(target));

      proxy.outsideBounds = false;
      expect(regionsAfterFrame(), _oneGroup(1, <Rect>[const Rect.fromLTRB(125, 125, 150, 150)]));

      // Even when a gate's outsideBounds filter is false, a platform view
      // overflowing it is not clipped by its RenderBox hit bounds, so an outer
      // sibling covering only the overflow still claims.
      const overOverflowingPv = Rect.fromLTWH(210, 110, 40, 30);
      expect(
        regionsFor(
          _stack(<RenderBox>[
            _at(
              boxRect,
              _RenderHitTestOutsideBoundsGate(
                outsideBounds: false,
                child: _overflowBox(160, 50, _platformView(2)),
              ),
            ),
            _at(overOverflowingPv, _hitTarget()),
          ]),
        ),
        _oneGroup(2, <Rect>[overOverflowingPv]),
      );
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
        _oneGroup(1, <Rect>[const Rect.fromLTRB(125, 125, 150, 150)]),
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
              _oneGroup(1, c.expectedRects),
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
            child: _stack(<RenderBox>[
              _at(
                const Rect.fromLTWH(25, 25, 50, 50),
                _stack(<RenderBox>[_at(const Rect.fromLTWH(0, 0, 50, 50), _hitTarget())]),
              ),
            ], clipBehavior: Clip.none),
          ),
        ),
      ]);

      expect(regionsFor(stack), _oneGroup(1, <Rect>[const Rect.fromLTWH(50, 50, 50, 50)]));
    });

    test('slivers do not claim hit-test regions themselves, but boxes inside them do', () {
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

      expect(regionsFor(stack), _oneGroup(1, <Rect>[const Rect.fromLTWH(0, 70, 400, 50)]));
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
        _oneGroup(1, <Rect>[
          const Rect.fromLTWH(10, 20, 100, 50),
          const Rect.fromLTWH(10, 100, 100, 50),
          const Rect.fromLTWH(200, 100, 100, 50),
        ]),
      );
    });

    test('instance-keyed Expando registration applies to concrete subclasses and combines multiple '
        'hooks on one render object', () {
      final subChildGate = _SubclassChildHitTestGate(
        childrenHitTestable: false,
        child: _hitTarget(),
      );
      final subOutsideGate = _SubclassOutsideBoundsGate(
        outsideBounds: true,
        child: RenderFractionalTranslation(
          translation: const Offset(1.0, 0.0),
          child: _hitTarget(),
        ),
      );
      final RenderStack stack = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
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
        _payload(<int, List<Rect>>{
          1: <Rect>[const Rect.fromLTWH(2, 102, 8, 8)],
          2: <Rect>[const Rect.fromLTWH(103, 103, 9, 9), const Rect.fromLTWH(250, 100, 50, 50)],
        }),
      );

      subChildGate.childrenHitTestable = true;
      subOutsideGate.outsideBounds = false;

      expect(
        regionsAfterFrame(),
        _payload(<int, List<Rect>>{
          1: <Rect>[const Rect.fromLTWH(2, 102, 8, 8)],
          2: <Rect>[const Rect.fromLTWH(103, 103, 9, 9), const Rect.fromLTWH(200, 0, 50, 50)],
        }),
      );

      // Registering all five hooks on one node and overwriting one preserves the
      // other four callbacks (including registerHitTestRegionPaintOrderVisitor).
      final RenderBox childA = _at(const Rect.fromLTWH(60, 0, 20, 20), _hitTarget());
      final RenderBox childB = _at(const Rect.fromLTWH(0, 0, 50, 50), _platformView(3));
      final RenderStack allFiveNode = _stack(<RenderBox>[childA, childB], clipBehavior: Clip.none);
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
        _payload(<int, List<Rect>>{
          1: <Rect>[updatedPre],
          3: <Rect>[const Rect.fromLTWH(60, 0, 20, 20), const Rect.fromLTWH(2, 2, 6, 6)],
        }),
      );
      expect(paintOrderCalls, 2);
      allFiveChildrenHitTestable = false;
      allFiveOutsideBounds = false;
      expect(hitTestsChildrenOutsideBoundsFor(allFiveNode), isFalse);
      expect(
        regionsAfterFrame(),
        _payload(<int, List<Rect>>{
          1: <Rect>[updatedPre],
          3: <Rect>[const Rect.fromLTWH(2, 2, 6, 6)],
        }),
      );
    });
  });
}
