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
/// coordinates) and reports them via [registerHitTestRegionVisitor].
class _RegionHitTestBox extends RenderBox {
  _RegionHitTestBox(this.regions) {
    registerHitTestRegionVisitor(this, regions.forEach);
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

/// A proxy box that reports [clipRect] as its approximate paint clip for [child].
class _TestClipRectBox extends RenderProxyBox {
  _TestClipRectBox({required this.clipRect, RenderBox? child}) : super(child);

  final Rect clipRect;

  @override
  Rect? describeApproximatePaintClip(RenderObject child) => clipRect;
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
            // Singular and non-finite subtrees over the platform view claim
            // nothing.
            _at(
              const Rect.fromLTWH(50, 300, 100, 40),
              RenderTransform(transform: Matrix4.diagonal3Values(0, 1, 1), child: _hitTarget()),
            ),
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
        _payloadCloseTo(<int, List<Rect>>{
          1: <Rect>[translatedClaim, mirroredClaim, rotatedClaim, perspectiveClaim],
        }, scale: 2.0),
      );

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
            _at(
              const Rect.fromLTWH(100, 100, 200, 100),
              RenderTransform(
                transform: Matrix4.translationValues(double.nan, 0, 0),
                child: _platformView(3),
              ),
            ),
          ]),
        ),
        _payloadCloseTo(<int, List<Rect>>{
          2: <Rect>[claimOverMirroredPv],
        }, scale: 2.0),
      );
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
          _payload(<int, List<Rect>>{
            1: <Rect>[expected],
          }, scale: 2.0),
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
      final cases = <(String, List<Matrix4>, List<Rect>)>[
        ('product underflows', <Matrix4>[scale(1e-200, 1e-200)], <Rect>[]),
        (
          'product underflows across nested scales',
          <Matrix4>[scale(1e-160, 1e-160), scale(1e-160, 1e-160)],
          <Rect>[],
        ),
        ('product overflows', <Matrix4>[scale(1e300, 1e10)], <Rect>[]),
        (
          'product overflows across nested scales',
          <Matrix4>[scale(1e200, 1), scale(1, 1e200)],
          <Rect>[],
        ),
        (
          'tiny product',
          <Matrix4>[scale(1e-150, 1e-150)],
          <Rect>[const Rect.fromLTRB(0, 0, 20 * 1e-150, 20 * 1e-150)],
        ),
        (
          'huge and tiny scales',
          <Matrix4>[scale(1e300, 1e-300)],
          // Clipped on the right to the 800x600 stack, which hit tests within
          // its bounds.
          <Rect>[const Rect.fromLTRB(0, 0, 800, 20 * 1e-300)],
        ),
      ];

      for (final (String description, List<Matrix4> scales, List<Rect> expectedRects) in cases) {
        RenderBox claim = _hitTarget();
        for (final Matrix4 transform in scales.reversed) {
          claim = RenderTransform(transform: transform, child: claim);
        }
        expect(
          regionsFor(
            _stack(<RenderBox>[
              _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
              _at(const Rect.fromLTWH(0, 0, 20, 20), claim),
            ]),
          ),
          _payload(<int, List<Rect>>{1: expectedRects}, scale: 2.0),
          reason: description,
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
      final Float64List expected = _payload(<int, List<Rect>>{
        1: <Rect>[outer],
      });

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
        _payload(<int, List<Rect>>{
          1: <Rect>[const Rect.fromLTWH(10, 20, 100, 50)],
        }),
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
        _payload(<int, List<Rect>>{
          1: <Rect>[const Rect.fromLTWH(30, 20, 100, 50)],
        }),
      );
      expect(debugLastHitTestRegionsFor(owner), same(attached.last));
    });

    test(
      'skips visiting hit-test regions in clipped subtrees that miss all earlier platform views',
      () {
        final nestedTarget1 = _CountingHitTestBox();
        final nestedTarget2 = _CountingHitTestBox();
        final hitClipMissedTarget = _CountingHitTestBox();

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
          _at(const Rect.fromLTWH(200, 0, 100, 100), RenderProxyBox(hitClipMissedTarget)),
        ]);

        layout(stack1, phase: EnginePhase.composite);
        nestedTarget1.visitCount = 0;
        nestedTarget2.visitCount = 0;
        hitClipMissedTarget.visitCount = 0;
        final Float64List? earlyStoppedStack1 = computeHitTestRegions(stack1);
        expect(earlyStoppedStack1, _payload(<int, List<Rect>>{1: <Rect>[]}));
        expect(nestedTarget1.visitCount, 0);
        expect(nestedTarget2.visitCount, 0);
        expect(hitClipMissedTarget.visitCount, 0);

        expect(computeHitTestRegions(stack1, enableEarlyStop: false), equals(earlyStoppedStack1));
        expect(nestedTarget1.visitCount, 1);
        expect(nestedTarget2.visitCount, 1);
        expect(hitClipMissedTarget.visitCount, 1);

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
        final Float64List? earlyStoppedStack2 = computeHitTestRegions(stack2);
        expect(
          earlyStoppedStack2,
          _payload(<int, List<Rect>>{
            1: <Rect>[],
            2: <Rect>[const Rect.fromLTWH(220, 220, 30, 30)],
          }),
        );
        expect(beforePv2InClip.visitCount, 0);
        expect(afterPv2InClip.visitCount, 1);

        beforePv2InClip.visitCount = 0;
        afterPv2InClip.visitCount = 0;
        expect(computeHitTestRegions(stack2, enableEarlyStop: false), equals(earlyStoppedStack2));
        expect(beforePv2InClip.visitCount, 1);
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
        _payloadCloseTo(<int, List<Rect>>{
          1: <Rect>[const Rect.fromLTRB(50, 50, 350, 250)],
          2: <Rect>[
            const Rect.fromLTRB(420, 90, 460, 130),
            const Rect.fromLTRB(430, 130, 440, 140),
          ],
        }, scale: 1.1),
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
        _payload(<int, List<Rect>>{
          1: <Rect>[const Rect.fromLTRB(0, 0, 200, 200)],
        }, scale: 2.0),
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
        _payload(<int, List<Rect>>{
          1: <Rect>[const Rect.fromLTRB(0, 0, 120, 120), const Rect.fromLTRB(200, 200, 240, 220)],
        }, scale: 2.0),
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
        _payload(<int, List<Rect>>{
          1: <Rect>[const Rect.fromLTWH(0, 0, 200, 200)],
          2: <Rect>[const Rect.fromLTWH(50, 50, 100, 100)],
          3: <Rect>[const Rect.fromLTWH(250, 250, 100, 100)],
        }),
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

      // Frame 1: initial payload is attached.
      compositeOwner(owner);
      expect(attached, hasLength(1));
      final Float64List? frame1Regions = attached.single;
      expect(
        frame1Regions,
        _payload(<int, List<Rect>>{
          1: <Rect>[const Rect.fromLTWH(10, 20, 100, 50)],
        }),
      );
      expect(debugLastHitTestRegionsFor(owner), same(frame1Regions));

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
      expect(
        attached.last,
        _payload(<int, List<Rect>>{
          1: <Rect>[const Rect.fromLTWH(10, 20, 100, 50)],
        }),
      );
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

        final Float64List expected = _payload(<int, List<Rect>>{
          1: <Rect>[childRect],
        }, scale: 2.0);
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

      final Float64List expected = _payload(<int, List<Rect>>{
        1: <Rect>[const Rect.fromLTRB(50, 50, 250, 150), const Rect.fromLTRB(250, 100, 350, 150)],
      });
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
      final Float64List expected = _payload(<int, List<Rect>>{
        1: <Rect>[const Rect.fromLTRB(10, 10, 50, 40)],
      }, scale: 2.0);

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

    test('an overflowing descendant clip or self-bounds claim does not skip finite rescaled child '
        'targets', () {
      binding.renderView.configuration = _viewConfiguration(devicePixelRatio: 2.0);
      // Exact powers of two so 2 * huge is finite, 2 * huge * 20 overflows to
      // infinity, 2 * tiny * 20 stays normal and positive, and huge * tiny == 1
      // without rounding error.
      final double huge = math.pow(2.0, 1020).toDouble();
      final double tiny = math.pow(2.0, -1020).toDouble();
      Matrix4 scale(double x, double y) => Matrix4.diagonal3Values(x, y, 1);
      final cases = <(String, RenderBox Function(RenderBox child))>[
        ('non-claiming proxy box', (RenderBox child) => RenderProxyBox(child)),
        (
          'opaque self-claiming listener',
          (RenderBox child) =>
              RenderPointerListener(behavior: HitTestBehavior.opaque, child: child),
        ),
      ];
      final Float64List expected = _payload(<int, List<Rect>>{
        1: <Rect>[Rect.fromLTRB(0, 0, 20, 20 * tiny)],
      }, scale: 2.0);

      for (final (String label, RenderBox Function(RenderBox) wrap) in cases) {
        final RenderStack root = _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(1)),
          _at(
            const Rect.fromLTWH(0, 0, 20, 20),
            RenderTransform(
              transform: scale(huge, tiny),
              child: wrap(RenderTransform(transform: scale(tiny, huge), child: _hitTarget())),
            ),
          ),
        ]);
        registerHitTestRegionOutsideBoundsFilter(root, () => true);

        expect(regionsFor(root), expected, reason: label);
        expect(
          computeHitTestRegions(binding.renderView, enableEarlyStop: false),
          expected,
          reason: label,
        );
      }
    });

    test('an unregistered hit-testable transparent platform view neither skips later platform '
        'views nor overflows the visited count', () {
      const pv2Claim = Rect.fromLTWH(210, 10, 40, 40);
      final cases = <(String, Rect)>[
        ('full cover over PV1', const Rect.fromLTWH(0, 0, 100, 100)),
        ('partial claim over PV1', const Rect.fromLTWH(10, 10, 40, 40)),
      ];

      for (final (String label, Rect pv1Claim) in cases) {
        final RenderStack root = _stack(<RenderBox>[
          _at(
            const Rect.fromLTWH(0, 0, 100, 100),
            _HitTestableTransparentPlatformViewRenderBox(controller: FakePlatformViewController(1)),
          ),
          _at(pv1Claim, _hitTarget()),
          _at(const Rect.fromLTWH(200, 0, 100, 100), _platformView(2)),
          _at(pv2Claim, _hitTarget()),
        ]);
        final Float64List expected = _payload(<int, List<Rect>>{
          1: <Rect>[pv1Claim],
          2: <Rect>[pv2Claim],
        });
        final Float64List? withEarlyStop = regionsFor(root);
        expect(attachedPlatformViewsFor(binding.rootPipelineOwner), hasLength(1), reason: label);
        expect(withEarlyStop, expected, reason: label);
        expect(
          computeHitTestRegions(binding.renderView, enableEarlyStop: false),
          expected,
          reason: label,
        );
      }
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
      final Float64List expected = _payload(<int, List<Rect>>{
        1: <Rect>[siblingRect],
      }, scale: 2.0);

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
          _payloadCloseTo(<int, List<Rect>>{
            1: <Rect>[expectedClaim, siblingRect],
          }),
          reason: label,
        );
      }
    });

    test('claiming container over a platform view still discovers nested platform views and their '
        'controls', () {
      const containerRect = Rect.fromLTWH(50, 50, 200, 200);
      const postPv2Rect = Rect.fromLTWH(80, 170, 50, 40);
      final cases = <(String, Rect)>[
        ('partial cover of PV1', const Rect.fromLTWH(0, 0, 400, 400)),
        ('full cover of PV1', const Rect.fromLTWH(60, 60, 100, 100)),
      ];

      for (final (String label, Rect pv1Rect) in cases) {
        final prePv2Control = _CountingHitTestBox();
        final postPv2Control = _CountingHitTestBox();
        final RenderStack root = _stack(<RenderBox>[
          _at(pv1Rect, _platformView(1)),
          _at(
            containerRect,
            RenderPointerListener(
              behavior: HitTestBehavior.opaque,
              child: _stack(<RenderBox>[
                _at(const Rect.fromLTWH(10, 10, 40, 40), prePv2Control),
                _at(const Rect.fromLTWH(20, 60, 150, 120), _platformView(2)),
                _at(const Rect.fromLTWH(30, 120, 50, 40), postPv2Control),
              ]),
            ),
          ),
        ]);

        layout(root, phase: EnginePhase.composite);
        prePv2Control.visitCount = 0;
        postPv2Control.visitCount = 0;
        final Float64List? withEarlyStop = computeHitTestRegions(root);
        expect(prePv2Control.visitCount, 0, reason: label);
        expect(postPv2Control.visitCount, 1, reason: label);
        expect(
          withEarlyStop,
          _payload(<int, List<Rect>>{
            1: <Rect>[containerRect],
            2: <Rect>[postPv2Rect],
          }),
          reason: label,
        );

        prePv2Control.visitCount = 0;
        postPv2Control.visitCount = 0;
        expect(
          computeHitTestRegions(root, enableEarlyStop: false),
          equals(withEarlyStop),
          reason: label,
        );
        expect(prePv2Control.visitCount, 1, reason: label);
        expect(postPv2Control.visitCount, 1, reason: label);
      }
    });

    test('post-order hit-test regions such as RenderCustomPaint.foregroundPainter still run under '
        'early-stop', () {
      // When all platform views have been visited and pre-order claims own
      // bounds (skipping child targets), post-order visitors still run,
      // including custom post-order regions extending beyond own bounds.
      final painter1 = _CountingHitTestPainter();
      final foregroundPainter1 = _CountingHitTestPainter();
      final customPaintChild = _CountingHitTestBox();
      final extendingChild = _CountingHitTestBox();
      final extendingBox = RenderPointerListener(
        behavior: HitTestBehavior.opaque,
        child: _stack(<RenderBox>[_at(const Rect.fromLTWH(10, 10, 40, 40), extendingChild)]),
      );
      registerPostOrderHitTestRegionVisitor(extendingBox, (HitTestRegionVisitor visitor) {
        visitor(const Rect.fromLTWH(-10, -10, 120, 120));
      });
      final RenderStack stack1 = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
        _at(
          const Rect.fromLTWH(50, 50, 100, 100),
          RenderCustomPaint(
            painter: painter1,
            foregroundPainter: foregroundPainter1,
            child: _stack(<RenderBox>[_at(const Rect.fromLTWH(10, 10, 40, 40), customPaintChild)]),
          ),
        ),
        _at(const Rect.fromLTWH(200, 50, 100, 100), extendingBox),
      ]);

      layout(stack1, phase: EnginePhase.composite);
      painter1.calls = 0;
      foregroundPainter1.calls = 0;
      customPaintChild.visitCount = 0;
      extendingChild.visitCount = 0;
      final Float64List? withEarlyStop1 = computeHitTestRegions(stack1);
      expect(painter1.calls, 1);
      expect(foregroundPainter1.calls, 1);
      expect(customPaintChild.visitCount, 0);
      expect(extendingChild.visitCount, 0);
      expect(
        withEarlyStop1,
        _payload(<int, List<Rect>>{
          1: <Rect>[const Rect.fromLTWH(50, 50, 100, 100), const Rect.fromLTWH(190, 40, 120, 120)],
        }),
      );

      painter1.calls = 0;
      foregroundPainter1.calls = 0;
      customPaintChild.visitCount = 0;
      extendingChild.visitCount = 0;
      expect(computeHitTestRegions(stack1, enableEarlyStop: false), equals(withEarlyStop1));
      expect(painter1.calls, 1);
      expect(foregroundPainter1.calls, 1);
      expect(customPaintChild.visitCount, 1);
      expect(extendingChild.visitCount, 1);

      // RenderCustomPaint with both painter and foregroundPainter wrapping PV2
      // over PV1 still discovers PV2 and claims over it via foregroundPainter.
      final painter2 = _CountingHitTestPainter();
      final foregroundPainter2 = _CountingHitTestPainter();
      final beforePv2Child = _CountingHitTestBox();
      final RenderStack stack2 = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
        _at(
          const Rect.fromLTWH(50, 50, 200, 200),
          RenderCustomPaint(
            painter: painter2,
            foregroundPainter: foregroundPainter2,
            child: _stack(<RenderBox>[
              _at(const Rect.fromLTWH(10, 10, 40, 40), beforePv2Child),
              _at(const Rect.fromLTWH(20, 60, 120, 100), _platformView(2)),
            ]),
          ),
        ),
      ]);

      layout(stack2, phase: EnginePhase.composite);
      painter2.calls = 0;
      foregroundPainter2.calls = 0;
      beforePv2Child.visitCount = 0;
      final Float64List? withEarlyStop2 = computeHitTestRegions(stack2);
      expect(painter2.calls, 1);
      expect(foregroundPainter2.calls, 1);
      expect(beforePv2Child.visitCount, 0);
      expect(
        withEarlyStop2,
        _payload(<int, List<Rect>>{
          1: <Rect>[const Rect.fromLTWH(50, 50, 200, 200)],
          2: <Rect>[const Rect.fromLTWH(50, 50, 200, 200)],
        }),
      );

      painter2.calls = 0;
      foregroundPainter2.calls = 0;
      beforePv2Child.visitCount = 0;
      expect(computeHitTestRegions(stack2, enableEarlyStop: false), equals(withEarlyStop2));
      expect(painter2.calls, 1);
      expect(foregroundPainter2.calls, 1);
      expect(beforePv2Child.visitCount, 1);

      // RenderCustomPaint(foregroundPainter: ...) wrapping PV2 inside a
      // claiming container over PV1 still discovers PV2 and claims over PV2.
      final foregroundPainter3 = _CountingHitTestPainter();
      final RenderStack stack3 = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(60, 60, 100, 100), _platformView(1)),
        _at(
          const Rect.fromLTWH(50, 50, 200, 200),
          RenderPointerListener(
            behavior: HitTestBehavior.opaque,
            child: _stack(<RenderBox>[
              _at(
                const Rect.fromLTWH(20, 20, 140, 140),
                RenderCustomPaint(
                  foregroundPainter: foregroundPainter3,
                  child: _stack(<RenderBox>[
                    _at(const Rect.fromLTWH(10, 10, 100, 100), _platformView(2)),
                  ]),
                ),
              ),
            ]),
          ),
        ),
      ]);

      layout(stack3, phase: EnginePhase.composite);
      foregroundPainter3.calls = 0;
      final Float64List? withEarlyStop3 = computeHitTestRegions(stack3);
      expect(foregroundPainter3.calls, 1);
      expect(
        withEarlyStop3,
        _payload(<int, List<Rect>>{
          1: <Rect>[const Rect.fromLTWH(50, 50, 200, 200)],
          2: <Rect>[const Rect.fromLTWH(70, 70, 140, 140)],
        }),
      );

      foregroundPainter3.calls = 0;
      expect(computeHitTestRegions(stack3, enableEarlyStop: false), equals(withEarlyStop3));
      expect(foregroundPainter3.calls, 1);
    });

    test('zero-size and clip-missed containers wrapping nested platform views match '
        'enableEarlyStop: false', () {
      // Plain Size.zero container over PV1 wrapping an overflowing nested PV2:
      // empty hitClip blocks descendant claims before and after PV2 without
      // hiding PV2 from discovery or outer siblings.
      final prePv2 = _CountingHitTestBox();
      final postPv2 = _CountingHitTestBox();
      final outerOverPv2 = _CountingHitTestBox();
      const outerOverPv2Rect = Rect.fromLTWH(60, 60, 40, 40);
      final RenderStack zeroStack = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(1)),
        _at(
          const Rect.fromLTWH(50, 50, 0, 0),
          _overflowBox(
            150,
            150,
            _stack(<RenderBox>[
              _at(const Rect.fromLTWH(0, 0, 80, 80), prePv2),
              _at(const Rect.fromLTWH(0, 0, 120, 120), _platformView(2)),
              _at(const Rect.fromLTWH(10, 10, 40, 40), postPv2),
            ]),
          ),
        ),
        _at(outerOverPv2Rect, outerOverPv2),
      ]);

      layout(zeroStack, phase: EnginePhase.composite);
      prePv2.visitCount = 0;
      postPv2.visitCount = 0;
      outerOverPv2.visitCount = 0;
      final Float64List? zeroWithEarlyStop = computeHitTestRegions(zeroStack);
      expect(prePv2.visitCount, 0);
      expect(postPv2.visitCount, 0);
      expect(outerOverPv2.visitCount, 1);
      expect(
        zeroWithEarlyStop,
        _payload(<int, List<Rect>>{
          1: <Rect>[],
          2: <Rect>[outerOverPv2Rect],
        }),
      );

      prePv2.visitCount = 0;
      postPv2.visitCount = 0;
      outerOverPv2.visitCount = 0;
      expect(computeHitTestRegions(zeroStack, enableEarlyStop: false), equals(zeroWithEarlyStop));
      expect(prePv2.visitCount, 1);
      expect(postPv2.visitCount, 1);
      expect(outerOverPv2.visitCount, 1);

      // Zero-size container with custom pre-order (full-cover of PV1) and
      // post-order regions still discovers overflowing PV2 and runs post-order
      // over PV2 while keeping descendant claims clipped.
      final claimingPrePv2 = _CountingHitTestBox();
      final claimingPostPv2 = _CountingHitTestBox();
      final RenderBox zeroClaimingContainer = _overflowBox(
        150,
        150,
        _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 80, 80), claimingPrePv2),
          _at(const Rect.fromLTWH(0, 0, 120, 120), _platformView(2)),
          _at(const Rect.fromLTWH(10, 10, 40, 40), claimingPostPv2),
        ]),
      );
      registerHitTestRegionVisitor(zeroClaimingContainer, (HitTestRegionVisitor visitor) {
        visitor(const Rect.fromLTWH(-50, -50, 200, 200));
      });
      registerPostOrderHitTestRegionVisitor(zeroClaimingContainer, (HitTestRegionVisitor visitor) {
        visitor(const Rect.fromLTWH(0, 0, 60, 60));
      });
      final RenderStack zeroClaimingStack = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(1)),
        _at(const Rect.fromLTWH(50, 50, 0, 0), zeroClaimingContainer),
      ]);

      layout(zeroClaimingStack, phase: EnginePhase.composite);
      claimingPrePv2.visitCount = 0;
      claimingPostPv2.visitCount = 0;
      final Float64List? zeroClaimingWithEarlyStop = computeHitTestRegions(zeroClaimingStack);
      expect(claimingPrePv2.visitCount, 0);
      expect(claimingPostPv2.visitCount, 0);
      expect(
        zeroClaimingWithEarlyStop,
        _payload(<int, List<Rect>>{
          1: <Rect>[const Rect.fromLTWH(0, 0, 200, 200)],
          2: <Rect>[const Rect.fromLTWH(50, 50, 60, 60)],
        }),
      );

      claimingPrePv2.visitCount = 0;
      claimingPostPv2.visitCount = 0;
      expect(
        computeHitTestRegions(zeroClaimingStack, enableEarlyStop: false),
        equals(zeroClaimingWithEarlyStop),
      );
      expect(claimingPrePv2.visitCount, 1);
      expect(claimingPostPv2.visitCount, 1);

      // Non-empty hit-clipped container missing PV1 re-checks clip-miss across
      // sibling platform views: overflowing PV2 outside the container's hit
      // bounds keeps claims skipped, while PV3 inside its hit bounds re-enables
      // claims.
      final beforePv2 = _CountingHitTestBox();
      final betweenPv2AndPv3 = _CountingHitTestBox();
      final afterPv3 = _CountingHitTestBox();
      final RenderStack clipRecheckStack = _stack(<RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 100, 100), _platformView(1)),
        _at(
          const Rect.fromLTWH(200, 200, 100, 100),
          _stack(<RenderBox>[
            _at(const Rect.fromLTWH(10, 10, 40, 40), beforePv2),
            _at(
              const Rect.fromLTWH(0, 0, 100, 100),
              RenderTransform(
                transform: Matrix4.translationValues(200, 0, 0),
                child: _platformView(2),
              ),
            ),
            _at(const Rect.fromLTWH(10, 10, 40, 40), betweenPv2AndPv3),
            _at(const Rect.fromLTWH(10, 10, 50, 50), _platformView(3)),
            _at(const Rect.fromLTWH(15, 15, 30, 30), afterPv3),
          ], clipBehavior: Clip.none),
        ),
      ]);

      layout(clipRecheckStack, phase: EnginePhase.composite);
      beforePv2.visitCount = 0;
      betweenPv2AndPv3.visitCount = 0;
      afterPv3.visitCount = 0;
      final Float64List? clipRecheckWithEarlyStop = computeHitTestRegions(clipRecheckStack);
      expect(beforePv2.visitCount, 0);
      expect(betweenPv2AndPv3.visitCount, 0);
      expect(afterPv3.visitCount, 1);
      expect(
        clipRecheckWithEarlyStop,
        _payload(<int, List<Rect>>{
          1: <Rect>[],
          2: <Rect>[],
          3: <Rect>[const Rect.fromLTWH(215, 215, 30, 30)],
        }),
      );

      beforePv2.visitCount = 0;
      betweenPv2AndPv3.visitCount = 0;
      afterPv3.visitCount = 0;
      expect(
        computeHitTestRegions(clipRecheckStack, enableEarlyStop: false),
        equals(clipRecheckWithEarlyStop),
      );
      expect(beforePv2.visitCount, 1);
      expect(betweenPv2AndPv3.visitCount, 1);
      expect(afterPv3.visitCount, 1);
    });

    test(
      'mutating platform view hitTestBehavior updates early-stop discovery and cached payload',
      () {
        final attached = <Float64List?>[];
        debugAttachHitTestRegionsToSceneOverride = (ui.Scene scene, Float64List? regions) {
          attached.add(regions);
        };
        addTearDown(() => debugAttachHitTestRegionsToSceneOverride = null);

        final PlatformViewRenderBox pv1 = _platformView(1);
        final PlatformViewRenderBox pv2 = _platformView(2);
        final targetOverPv2 = _CountingHitTestBox();
        const pv1Cover = Rect.fromLTWH(0, 0, 120, 120);
        const pv2TargetRect = Rect.fromLTWH(210, 10, 40, 40);
        final RenderStack stack = _stack(<RenderBox>[
          _at(const Rect.fromLTWH(0, 0, 100, 100), pv1),
          _at(pv1Cover, _hitTarget()),
          _at(const Rect.fromLTWH(200, 0, 100, 100), pv2),
          _at(pv2TargetRect, targetOverPv2),
        ]);
        final PipelineOwner owner = createViewOwner(stack, onRender: (_) {});
        final view = owner.rootNode! as RenderView;

        // Frame 1: both views are opaque, so full cover of PV1 must still
        // discover PV2 and visit its target.
        targetOverPv2.visitCount = 0;
        compositeOwner(owner);
        final Float64List? frame1Regions = attached.last;
        expect(targetOverPv2.visitCount, 1);
        expect(
          frame1Regions,
          _payload(<int, List<Rect>>{
            1: <Rect>[pv1Cover],
            2: <Rect>[pv2TargetRect],
          }),
        );
        expect(computeHitTestRegions(view, enableEarlyStop: false), equals(frame1Regions));

        // Frame 2: mutating PV2 to transparent reduces registered views to 1,
        // allowing full cover of PV1 to prune targetOverPv2 and producing a fresh
        // Float64List.
        pv2.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
        targetOverPv2.visitCount = 0;
        compositeOwner(owner);
        final Float64List? frame2Regions = attached.last;
        expect(targetOverPv2.visitCount, 0);
        expect(frame2Regions, isNot(same(frame1Regions)));
        expect(
          frame2Regions,
          _payload(<int, List<Rect>>{
            1: <Rect>[pv1Cover],
          }),
        );
        expect(computeHitTestRegions(view, enableEarlyStop: false), equals(frame2Regions));
        expect(targetOverPv2.visitCount, 1);

        // Frame 3: unchanged frame while PV2 is transparent reuses frame 2's
        // Float64List reference.
        targetOverPv2.visitCount = 0;
        compositeOwner(owner);
        expect(attached.last, same(frame2Regions));
        expect(targetOverPv2.visitCount, 0);

        // Frame 4: mutating PV2 back to opaque resumes discovery past PV1's full
        // cover and allocates a fresh Float64List.
        pv2.hitTestBehavior = PlatformViewHitTestBehavior.opaque;
        targetOverPv2.visitCount = 0;
        compositeOwner(owner);
        final Float64List? frame4Regions = attached.last;
        expect(targetOverPv2.visitCount, 1);
        expect(frame4Regions, isNot(same(frame2Regions)));
        expect(frame4Regions, equals(frame1Regions));
        expect(computeHitTestRegions(view, enableEarlyStop: false), equals(frame4Regions));

        // Frame 5: mutating PV1 to transparent skips PV1 so the cover box no
        // longer triggers early-stop before PV2.
        pv1.hitTestBehavior = PlatformViewHitTestBehavior.transparent;
        targetOverPv2.visitCount = 0;
        compositeOwner(owner);
        final Float64List? frame5Regions = attached.last;
        expect(targetOverPv2.visitCount, 1);
        expect(
          frame5Regions,
          _payload(<int, List<Rect>>{
            2: <Rect>[pv2TargetRect],
          }),
        );
        expect(computeHitTestRegions(view, enableEarlyStop: false), equals(frame5Regions));
      },
    );
  });
}
