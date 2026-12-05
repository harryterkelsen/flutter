// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// These tests drive the hit-test region pass through real widgets (routes,
// showGeneralDialog and its barrier, overlays, and followers) and verify
// AutomatedTestWidgetsFlutterBinding frame-phase and deferFirstFrame
// integration. The geometry, claim rules and bookkeeping are covered in
// test/rendering/hit_test_regions_test.dart.

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/src/foundation/_features.dart';
import 'package:flutter/src/rendering/hit_test_regions.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../services/fake_platform_views.dart';
import 'multi_view_testing.dart';
import 'two_dimensional_utils.dart';

// Widgets are positioned in logical pixels but regions are in physical
// pixels; a ratio other than 1 checks the conversion.
const double _devicePixelRatio = 2.0;

/// The regions computed by the last frame: for each platform view, in paint
/// order, the distinct rects claimed over it, in logical pixels.
///
/// Rects are deduplicated because some widgets, such as [ModalBarrier], are
/// built from several nested boxes that each claim the same rect.
Map<int, Set<Rect>> _lastRegions() {
  final Float64List payload = _lastPayload()!;
  double logicalAt(int i) => payload[i] / _devicePixelRatio;
  final regions = <int, Set<Rect>>{};
  for (var i = 0; i < payload.length;) {
    final Set<Rect> rects = regions[payload[i].toInt()] = <Rect>{};
    final int end = i + 2 + 4 * payload[i + 1].toInt();
    for (i += 2; i < end; i += 4) {
      rects.add(Rect.fromLTRB(logicalAt(i), logicalAt(i + 1), logicalAt(i + 2), logicalAt(i + 3)));
    }
  }
  return regions;
}

/// The payload cached by the last frame's pass, or null if it computed none.
Float64List? _lastPayload() =>
    debugLastHitTestRegionsFor(RendererBinding.instance.rootPipelineOwner);

Widget _platformView(
  int viewId, {
  PlatformViewHitTestBehavior hitTestBehavior = PlatformViewHitTestBehavior.opaque,
  PlatformViewController? controller,
}) {
  assert(controller == null || controller.viewId == viewId);
  return PlatformViewSurface(
    controller: controller ?? FakePlatformViewController(viewId),
    hitTestBehavior: hitTestBehavior,
    gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
  );
}

Widget _app(Widget home) {
  return WidgetsApp(
    color: const Color(0xFF000000),
    pageRouteBuilder: <T>(RouteSettings settings, WidgetBuilder builder) => PageRouteBuilder<T>(
      settings: settings,
      pageBuilder: (BuildContext context, _, _) => builder(context),
    ),
    home: home,
  );
}

Widget _followerOverPlatformView({
  required LayerLink link,
  required ValueListenable<Offset> targetOffset,
  required Offset followerOffset,
  required Size followerSize,
  Widget child = const Listener(behavior: HitTestBehavior.opaque),
}) {
  return Directionality(
    textDirection: TextDirection.ltr,
    child: Stack(
      children: <Widget>[
        Positioned.fromRect(rect: const Rect.fromLTWH(0, 0, 500, 500), child: _platformView(1)),
        ValueListenableBuilder<Offset>(
          valueListenable: targetOffset,
          builder: (_, Offset offset, _) => Positioned(
            left: offset.dx,
            top: offset.dy,
            width: followerSize.width,
            height: followerSize.height,
            child: CompositedTransformTarget(link: link),
          ),
        ),
        Positioned(
          left: 0,
          top: 0,
          width: followerSize.width,
          height: followerSize.height,
          child: CompositedTransformFollower(link: link, offset: followerOffset, child: child),
        ),
      ],
    ),
  );
}

void configureTestView(WidgetTester tester) {
  final bool initialAutomaticPointerInterceptorsEnabled = isAutomaticPointerInterceptorsEnabled;
  debugEnableHitTestRegionsOnAllPlatforms = true;
  debugCheckHitTestRegions = true;
  isAutomaticPointerInterceptorsEnabled = true;
  tester.view.physicalSize = const Size(800, 600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    debugCheckHitTestRegions = false;
    isAutomaticPointerInterceptorsEnabled = initialAutomaticPointerInterceptorsEnabled;
    debugEnableHitTestRegionsOnAllPlatforms = false;
    tester.view.reset();
  });
}

class _PaintCounter extends CustomPainter {
  int count = 0;

  @override
  void paint(Canvas canvas, Size size) => count += 1;

  @override
  bool shouldRepaint(_PaintCounter oldDelegate) => false;
}

/// Paints nothing and answers every [hitTest] with [hit].
class _HitTestPainter extends CustomPainter {
  const _HitTestPainter(this.hit);

  final bool? hit;

  @override
  void paint(Canvas canvas, Size size) {}

  @override
  bool? hitTest(Offset position) => hit;

  @override
  bool shouldRepaint(_HitTestPainter oldDelegate) => hit != oldDelegate.hit;
}

/// Keeps [child] alive when it is scrolled out of view.
class _KeepAlive extends StatefulWidget {
  const _KeepAlive({required this.child});

  final Widget child;

  @override
  State<_KeepAlive> createState() => _KeepAliveState();
}

class _KeepAliveState extends State<_KeepAlive> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

void main() {
  // Must reset through addTearDown: the binding verifies that debug variables
  // are unset before tearDown callbacks run.
  void enablePass(WidgetTester tester) {
    final bool wasEnabled = isAutomaticPointerInterceptorsEnabled;
    debugEnableHitTestRegionsOnAllPlatforms = true;
    debugCheckHitTestRegions = true;
    isAutomaticPointerInterceptorsEnabled = true;
    tester.view.devicePixelRatio = _devicePixelRatio;
    tester.view.physicalSize = const Size(800, 600) * _devicePixelRatio;
    addTearDown(() {
      debugCheckHitTestRegions = false;
      isAutomaticPointerInterceptorsEnabled = wasEnabled;
      debugEnableHitTestRegionsOnAllPlatforms = false;
      tester.view.reset();
    });
  }

  void enableTimelineCollection() {
    FlutterTimeline.debugCollectionEnabled = true;
    addTearDown(() {
      FlutterTimeline.debugReset();
      FlutterTimeline.debugCollectionEnabled = false;
    });
  }

  int hitTestRegionTimelineCount() => FlutterTimeline.debugCollect().timedBlocks
      .where((TimedBlock block) => block.name.startsWith('HIT TEST REGIONS'))
      .length;

  testWidgets('PV1 under a dismissible showGeneralDialog that contains PV2', (
    WidgetTester tester,
  ) async {
    enablePass(tester);
    Float64List? lastAttachedRegions;
    debugAttachHitTestRegionsToSceneOverride = (ui.Scene scene, Float64List? regions) {
      lastAttachedRegions = regions;
    };
    addTearDown(() => debugAttachHitTestRegionsToSceneOverride = null);
    const homeButton = Rect.fromLTWH(20, 30, 80, 40);
    const barrier = Rect.fromLTWH(0, 0, 800, 600);
    const dialogHeader = Rect.fromLTWH(100, 100, 200, 40);
    const dialogButton = Rect.fromLTWH(250, 150, 40, 40);
    late BuildContext homeContext;

    await tester.pumpWidget(
      _app(
        Builder(
          builder: (BuildContext context) {
            homeContext = context;
            return Stack(
              children: <Widget>[
                // Painted below PV1, so it claims nothing.
                Positioned.fromRect(
                  rect: const Rect.fromLTWH(0, 0, 150, 150),
                  child: const ColoredBox(color: Color(0xFF112233)),
                ),
                Positioned.fromRect(
                  rect: const Rect.fromLTWH(0, 0, 500, 500),
                  child: _platformView(1),
                ),
                Positioned.fromRect(
                  rect: homeButton,
                  child: const Listener(behavior: HitTestBehavior.opaque),
                ),
              ],
            );
          },
        ),
      ),
    );
    showGeneralDialog<void>(
      context: homeContext,
      barrierDismissible: true,
      barrierLabel: 'Dismiss',
      pageBuilder: (_, _, _) => Stack(
        children: <Widget>[
          Positioned.fromRect(
            rect: dialogHeader,
            child: const ColoredBox(color: Color(0xFFFFFFFF)),
          ),
          Positioned.fromRect(
            rect: const Rect.fromLTWH(100, 140, 200, 200),
            child: _platformView(2),
          ),
          Positioned.fromRect(
            rect: dialogButton,
            child: const Listener(behavior: HitTestBehavior.opaque),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    // PV1's group collapses to the full-screen barrier, which covers PV1 and
    // subsumes homeButton and dialogHeader; PV2's group has only what is
    // painted after PV2.
    final Map<int, Set<Rect>> regions = _lastRegions();
    expect(regions.keys, <int>[1, 2]);
    expect(regions, <int, Set<Rect>>{
      1: <Rect>{barrier},
      2: <Rect>{dialogButton},
    });

    // The scene rendered for the view hosting the dialog has the same payload
    // attached.
    expect(
      lastAttachedRegions,
      equals(debugLastHitTestRegionsFor(RendererBinding.instance.rootPipelineOwner)),
    );
  });

  testWidgets('attaches hit-test regions to the scene of an explicit View widget', (
    WidgetTester tester,
  ) async {
    enablePass(tester);
    final attached = <(ui.Scene, Float64List?)>[];
    debugAttachHitTestRegionsToSceneOverride = (ui.Scene scene, Float64List? regions) {
      attached.add((scene, regions));
    };
    addTearDown(() => debugAttachHitTestRegionsToSceneOverride = null);

    Widget buildView({required bool withPlatformView}) {
      return View(
        view: tester.view,
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: <Widget>[
              if (withPlatformView)
                Positioned.fromRect(
                  rect: const Rect.fromLTWH(0, 0, 400, 400),
                  child: _platformView(1),
                ),
              Positioned.fromRect(
                rect: const Rect.fromLTWH(10, 20, 100, 50),
                child: const Listener(behavior: HitTestBehavior.opaque),
              ),
            ],
          ),
        ),
      );
    }

    // The View widget owns its PipelineOwner instead of using the binding's.
    await tester.pumpWidget(wrapWithView: false, buildView(withPlatformView: true));
    expect(attached, isNotEmpty);
    expect(
      attached.last.$2,
      equals(
        Float64List.fromList(<double>[
          1.0,
          1.0,
          10.0 * _devicePixelRatio,
          20.0 * _devicePixelRatio,
          110.0 * _devicePixelRatio,
          70.0 * _devicePixelRatio,
        ]),
      ),
    );

    attached.clear();
    await tester.pumpWidget(wrapWithView: false, buildView(withPlatformView: false));
    expect(attached, isNotEmpty);
    expect(attached.last.$2, isNull);
  });

  testWidgets('a closing dialog stops claiming as soon as its exit animation starts', (
    WidgetTester tester,
  ) async {
    enablePass(tester);
    Float64List? lastAttachedRegions;
    debugAttachHitTestRegionsToSceneOverride = (ui.Scene scene, Float64List? regions) {
      lastAttachedRegions = regions;
    };
    addTearDown(() => debugAttachHitTestRegionsToSceneOverride = null);
    final homePainter = _PaintCounter();
    late BuildContext homeContext;

    await tester.pumpWidget(
      _app(
        RepaintBoundary(
          child: CustomPaint(
            painter: homePainter,
            child: Builder(
              builder: (BuildContext context) {
                homeContext = context;
                return _platformView(1);
              },
            ),
          ),
        ),
      ),
    );
    showGeneralDialog<void>(
      context: homeContext,
      barrierDismissible: true,
      barrierLabel: 'Dismiss',
      pageBuilder: (_, _, _) => const SizedBox.shrink(),
    );
    await tester.pumpAndSettle();
    expect(_lastRegions(), <int, Set<Rect>>{
      1: <Rect>{const Rect.fromLTWH(0, 0, 800, 600)},
    });

    final int homePaintCount = homePainter.count;
    Navigator.of(homeContext).pop();
    await tester.pump(const Duration(milliseconds: 50));

    // The barrier's IgnorePointer flips to ignoring while the home route
    // (with the platform view) is not repainted, so a region pass driven by
    // paint would miss it.
    expect(homePainter.count, homePaintCount);
    expect(_lastRegions(), <int, Set<Rect>>{1: <Rect>{}});
    expect(
      lastAttachedRegions,
      equals(debugLastHitTestRegionsFor(RendererBinding.instance.rootPipelineOwner)),
    );
  });

  testWidgets('render boxes that have never been laid out are skipped', (
    WidgetTester tester,
  ) async {
    enablePass(tester);
    const button = Rect.fromLTWH(20, 30, 80, 40);

    // Offstage beneath the opaque entry from the start, so the overlay keeps it
    // in its child list but never lays it out.
    final entry1 = OverlayEntry(
      maintainState: true,
      builder: (_) => const ClipRect(child: Listener(behavior: HitTestBehavior.opaque)),
    );
    final entry2 = OverlayEntry(
      opaque: true,
      builder: (_) => Stack(
        children: <Widget>[
          _platformView(1),
          Positioned.fromRect(
            rect: button,
            child: const Listener(behavior: HitTestBehavior.opaque),
          ),
        ],
      ),
    );
    addTearDown(() {
      entry1
        ..remove()
        ..dispose();
      entry2
        ..remove()
        ..dispose();
    });

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Overlay(initialEntries: <OverlayEntry>[entry1, entry2]),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(_lastRegions(), <int, Set<Rect>>{
      1: <Rect>{button},
    });
  });

  testWidgets(
    'CompositedTransformFollower uses the current frame target position after composite, and paint-only pumps do not update regions',
    (WidgetTester tester) async {
      enablePass(tester);
      final link = LayerLink();
      const followerOffset = Offset(10, 15);
      const followerSize = Size(80, 40);
      final targetOffset = ValueNotifier<Offset>(const Offset(40, 50));
      addTearDown(targetOffset.dispose);

      await tester.pumpWidget(
        _followerOverPlatformView(
          link: link,
          targetOffset: targetOffset,
          followerOffset: followerOffset,
          followerSize: followerSize,
        ),
        phase: EnginePhase.paint,
      );

      // Stopping at paint does not run the pass.
      expect(_lastPayload(), isNull);

      // Pumping to composite runs compositeFrame, which builds the scene before
      // flushing hit-test regions so the follower already knows the target's
      // position in that same frame.
      tester.binding.scheduleFrame();
      await tester.pump(null, EnginePhase.composite);
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{(const Offset(40, 50) + followerOffset) & followerSize},
      });

      // Moving the target and pumping only through paint keeps the previous
      // composite regions.
      targetOffset.value = const Offset(120, 160);
      await tester.pump(null, EnginePhase.paint);
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{(const Offset(40, 50) + followerOffset) & followerSize},
      });

      // Moving the target and calling a single tester.pump() updates regions to
      // that frame's new target position.
      targetOffset.value = const Offset(200, 220);
      await tester.pump();
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{(const Offset(200, 220) + followerOffset) & followerSize},
      });
    },
  );

  testWidgets(
    'deferFirstFrame suppresses the pass until allowFirstFrame lets a frame reach the engine',
    (WidgetTester tester) async {
      enablePass(tester);
      enableTimelineCollection();

      const button = Rect.fromLTWH(20, 30, 80, 40);
      var deferred = true;
      RendererBinding.instance.deferFirstFrame();
      addTearDown(() {
        if (deferred) {
          RendererBinding.instance.allowFirstFrame();
        }
      });

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: <Widget>[
              Positioned.fromRect(
                rect: const Rect.fromLTWH(0, 0, 500, 500),
                child: _platformView(1),
              ),
              Positioned.fromRect(
                rect: button,
                child: const Listener(behavior: HitTestBehavior.opaque),
              ),
            ],
          ),
        ),
      );
      await tester.pump();

      expect(RendererBinding.instance.sendFramesToEngine, isFalse);
      expect(_lastPayload(), isNull);
      expect(hitTestRegionTimelineCount(), 0);

      RendererBinding.instance.allowFirstFrame();
      deferred = false;
      expect(RendererBinding.instance.sendFramesToEngine, isTrue);
      expect(_lastPayload(), isNull);

      tester.binding.scheduleFrame();
      await tester.pump();
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{button},
      });
      expect(hitTestRegionTimelineCount(), 1);
    },
  );

  testWidgets(
    'flushes hit-test regions during compositing and before semantics and post-frame callbacks',
    (WidgetTester tester) async {
      enablePass(tester);
      enableTimelineCollection();
      final SemanticsHandle semantics = tester.ensureSemantics();
      try {
        final link = LayerLink();
        const followerOffset = Offset(10, 15);
        const followerSize = Size(80, 40);
        final targetOffset = ValueNotifier<Offset>(const Offset(40, 50));
        addTearDown(targetOffset.dispose);

        await tester.pumpWidget(
          _followerOverPlatformView(
            link: link,
            targetOffset: targetOffset,
            followerOffset: followerOffset,
            followerSize: followerSize,
            child: Semantics(
              label: 'Action',
              button: true,
              container: true,
              child: const Listener(behavior: HitTestBehavior.opaque),
            ),
          ),
        );

        final events = <String>[];
        Map<int, Set<Rect>>? regionsDuringSemantics;
        Map<int, Set<Rect>>? regionsInPostFrame;
        final SemanticsOwner semanticsOwner =
            RendererBinding.instance.renderViews.single.owner!.semanticsOwner!;
        void onSemantics() {
          events.add('semantics');
          regionsDuringSemantics = _lastRegions();
        }

        semanticsOwner.addListener(onSemantics);
        try {
          targetOffset.value = const Offset(150, 170);
          RendererBinding.instance.addPostFrameCallback((_) {
            events.add('postFrame');
            regionsInPostFrame = _lastRegions();
          });
          FlutterTimeline.debugReset();
          await tester.pump();

          String trackedName(TimedBlock block) =>
              block.name.startsWith('HIT TEST REGIONS') ? 'HIT TEST REGIONS' : block.name;
          const tracked = <String>{'COMPOSITING', 'HIT TEST REGIONS', 'SEMANTICS'};
          final trackedBlocks = <TimedBlock>[
            for (final TimedBlock block in FlutterTimeline.debugCollect().timedBlocks)
              if (tracked.contains(trackedName(block))) block,
          ];
          // FlutterTimeline records blocks in finishSync() order, so a block
          // nested inside COMPOSITING finishes before COMPOSITING does.
          expect(trackedBlocks.map(trackedName).toList(), <String>[
            'HIT TEST REGIONS',
            'COMPOSITING',
            'SEMANTICS',
          ]);
          expect(trackedBlocks[0].start, greaterThanOrEqualTo(trackedBlocks[1].start));
          expect(trackedBlocks[0].end, lessThanOrEqualTo(trackedBlocks[1].end));
          expect(trackedBlocks[2].start, greaterThanOrEqualTo(trackedBlocks[1].end));
          expect(events, <String>['semantics', 'postFrame']);

          final expected = <int, Set<Rect>>{
            1: <Rect>{(const Offset(150, 170) + followerOffset) & followerSize},
          };
          expect(regionsDuringSemantics, expected);
          expect(regionsInPostFrame, expected);
        } finally {
          semanticsOwner.removeListener(onSemantics);
        }
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'transparent PlatformViewSurface skips the pass and toggling hitTestBehavior updates regions',
    (WidgetTester tester) async {
      enablePass(tester);
      enableTimelineCollection();

      const button = Rect.fromLTWH(20, 30, 80, 40);
      final controller = FakePlatformViewController(1);
      final behavior = ValueNotifier<PlatformViewHitTestBehavior>(
        PlatformViewHitTestBehavior.transparent,
      );
      addTearDown(behavior.dispose);

      FlutterTimeline.debugReset();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: <Widget>[
              Positioned.fromRect(
                rect: const Rect.fromLTWH(0, 0, 500, 500),
                child: ValueListenableBuilder<PlatformViewHitTestBehavior>(
                  valueListenable: behavior,
                  builder: (_, PlatformViewHitTestBehavior value, _) =>
                      _platformView(1, hitTestBehavior: value, controller: controller),
                ),
              ),
              Positioned.fromRect(
                rect: button,
                child: const Listener(behavior: HitTestBehavior.opaque),
              ),
            ],
          ),
        ),
      );

      final PipelineOwner viewOwner = RendererBinding.instance.renderViews.single.owner!;
      expect(attachedPlatformViewsFor(viewOwner), isEmpty);
      expect(_lastPayload(), isNull);
      expect(hitTestRegionTimelineCount(), 0);

      behavior.value = PlatformViewHitTestBehavior.opaque;
      await tester.pump();
      expect(attachedPlatformViewsFor(viewOwner), hasLength(1));
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{button},
      });
      expect(hitTestRegionTimelineCount(), 1);

      behavior.value = PlatformViewHitTestBehavior.translucent;
      await tester.pump();
      expect(attachedPlatformViewsFor(viewOwner), hasLength(1));
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{button},
      });
      expect(hitTestRegionTimelineCount(), 1);

      behavior.value = PlatformViewHitTestBehavior.transparent;
      await tester.pump();
      expect(attachedPlatformViewsFor(viewOwner), isEmpty);
      expect(_lastPayload(), isNull);
      expect(hitTestRegionTimelineCount(), 0);
    },
  );

  testWidgets(
    'directly toggling a RenderIgnorePointer schedules a frame that updates the regions',
    (WidgetTester tester) async {
      enablePass(tester);
      const button = Rect.fromLTWH(20, 30, 80, 40);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: <Widget>[
              Positioned.fromRect(
                rect: const Rect.fromLTWH(0, 0, 500, 500),
                child: _platformView(1),
              ),
              Positioned.fromRect(
                rect: button,
                child: const IgnorePointer(child: Listener(behavior: HitTestBehavior.opaque)),
              ),
            ],
          ),
        ),
      );
      expect(_lastRegions(), <int, Set<Rect>>{1: <Rect>{}});
      expect(tester.binding.semanticsEnabled, isFalse);
      expect(tester.binding.hasScheduledFrame, isFalse);

      // Without semantics, only the hit-test region pass needs a new frame.
      tester.renderObject<RenderIgnorePointer>(find.byType(IgnorePointer)).ignoring = false;
      expect(tester.binding.hasScheduledFrame, isTrue);
      await tester.pump();
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{button},
      });
    },
    // With semantics on, markNeedsSemanticsUpdate would schedule the frame.
    semanticsEnabled: false,
  );

  group('when the flag is already on before the pass is enabled', () {
    late bool initialGroupInterceptorsEnabled;

    setUpAll(() {
      initialGroupInterceptorsEnabled = isAutomaticPointerInterceptorsEnabled;
      isAutomaticPointerInterceptorsEnabled = true;
    });

    tearDownAll(() {
      final bool restored = isAutomaticPointerInterceptorsEnabled;
      isAutomaticPointerInterceptorsEnabled = initialGroupInterceptorsEnabled;
      // enablePass and configureTestView restored the value each test started
      // with, not a hardcoded false.
      expect(restored, isTrue);
    });

    for (final (String helper, void Function(WidgetTester) enable)
        in <(String, void Function(WidgetTester))>[
          ('enablePass', enablePass),
          ('configureTestView', configureTestView),
        ]) {
      testWidgets(
        'turning the flag off clears the regions on the next frame and turning it back on '
        'restores them, after $helper',
        (WidgetTester tester) async {
          enable(tester);
          const button = Rect.fromLTWH(20, 30, 80, 40);
          final double ratio = tester.view.devicePixelRatio;
          final expected = Float64List.fromList(<double>[
            1.0,
            1.0,
            button.left * ratio,
            button.top * ratio,
            button.right * ratio,
            button.bottom * ratio,
          ]);

          await tester.pumpWidget(
            Directionality(
              textDirection: TextDirection.ltr,
              child: Stack(
                children: <Widget>[
                  Positioned.fromRect(
                    rect: const Rect.fromLTWH(0, 0, 500, 500),
                    child: _platformView(1),
                  ),
                  Positioned.fromRect(
                    rect: button,
                    child: const Listener(behavior: HitTestBehavior.opaque),
                  ),
                ],
              ),
            ),
          );
          expect(_lastPayload(), expected);

          // true -> false: nothing changes until the next frame.
          isAutomaticPointerInterceptorsEnabled = false;
          expect(tester.binding.hasScheduledFrame, isFalse);
          expect(_lastPayload(), expected);
          tester.binding.scheduleFrame();
          await tester.pump();
          expect(_lastPayload(), isNull);

          // false -> true: the next frame computes the regions again.
          isAutomaticPointerInterceptorsEnabled = true;
          expect(_lastPayload(), isNull);
          tester.binding.scheduleFrame();
          await tester.pump();
          expect(_lastPayload(), expected);

          // Leave the flag off so that the helper has something to restore.
          isAutomaticPointerInterceptorsEnabled = false;
          tester.binding.scheduleFrame();
          await tester.pump();
          expect(_lastPayload(), isNull);
        },
      );
    }
  });

  testWidgets('platform view in a sliver scrolled out of view starts no group', (
    WidgetTester tester,
  ) async {
    configureTestView(tester);

    final controller = ScrollController(initialScrollOffset: 300);
    addTearDown(controller.dispose);

    Widget build({
      required bool grouped,
      SliverPaintOrder paintOrder = SliverPaintOrder.firstIsTop,
    }) {
      final slivers = <Widget>[
        // Occupies scroll offsets 0 to 200, entirely above the viewport.
        SliverToBoxAdapter(child: SizedBox(height: 200, child: _platformView(1))),
        SliverToBoxAdapter(child: SizedBox(height: 1000, child: _platformView(2))),
      ];
      return Directionality(
        textDirection: TextDirection.ltr,
        child: CustomScrollView(
          controller: controller,
          cacheExtent: 0,
          paintOrder: paintOrder,
          slivers: grouped ? <Widget>[SliverMainAxisGroup(slivers: slivers)] : slivers,
        ),
      );
    }

    // The first sliver is laid out but not visible, so the viewport does not
    // paint it, whichever sliver it paints on top.
    await tester.pumpWidget(build(grouped: false));
    expect(_lastPayload(), equals(Float64List.fromList(<double>[2.0, 0.0])));
    await tester.pumpWidget(build(grouped: false, paintOrder: SliverPaintOrder.lastIsTop));
    expect(controller.offset, 300);
    expect(_lastPayload(), equals(Float64List.fromList(<double>[2.0, 0.0])));

    // Likewise, a SliverMainAxisGroup does not paint the slivers in it that
    // are not visible.
    await tester.pumpWidget(build(grouped: true));
    expect(controller.offset, 300);
    expect(find.byType(PlatformViewSurface, skipOffstage: false), findsNWidgets(2));
    expect(_lastPayload(), equals(Float64List.fromList(<double>[2.0, 0.0])));
  });

  testWidgets('kept-alive platform view scrolled out of a list starts no group', (
    WidgetTester tester,
  ) async {
    configureTestView(tester);

    final controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView.builder(
          controller: controller,
          cacheExtent: 0,
          itemExtent: 200,
          itemCount: 20,
          itemBuilder: (BuildContext context, int index) {
            return switch (index) {
              0 => _KeepAlive(child: _platformView(1)),
              5 => _platformView(2),
              _ => const SizedBox.shrink(),
            };
          },
        ),
      ),
    );
    expect(_lastPayload(), equals(Float64List.fromList(<double>[1.0, 0.0])));

    // Item 0 scrolls out of view and is kept alive (laid out earlier, still
    // attached, but not painted); item 5 is now at the top of the viewport.
    controller.jumpTo(1000);
    await tester.pump();
    expect(find.byType(PlatformViewSurface, skipOffstage: false), findsNWidgets(2));
    expect(_lastPayload(), equals(Float64List.fromList(<double>[2.0, 0.0])));
  });

  testWidgets(
    'kept-alive platform view scrolled out of a two-dimensional viewport starts no group',
    (WidgetTester tester) async {
      configureTestView(tester);

      final controller = ScrollController();
      addTearDown(controller.dispose);
      final delegate = TwoDimensionalChildBuilderDelegate(
        maxXIndex: 0,
        maxYIndex: 9,
        builder: (BuildContext context, ChildVicinity vicinity) {
          return switch (vicinity.yIndex) {
            0 => _KeepAlive(child: _platformView(1)),
            5 => _platformView(2),
            _ => const SizedBox.shrink(),
          };
        },
      );
      addTearDown(delegate.dispose);

      await tester.pumpWidget(
        simpleBuilderTest(
          verticalDetails: ScrollableDetails.vertical(controller: controller),
          delegate: delegate,
        ),
      );
      expect(_lastPayload(), equals(Float64List.fromList(<double>[1.0, 0.0])));

      // Row 0 scrolls out of view and is kept alive; row 5 (200 pixels tall) is
      // now at the top of the viewport.
      controller.jumpTo(1000);
      await tester.pump();
      expect(find.byType(PlatformViewSurface, skipOffstage: false), findsNWidgets(2));
      final Float64List? scrolledAwayRegions = _lastPayload();

      // Scroll row 0 back into view before asserting: unmounting a
      // two-dimensional viewport while it holds kept-alive children fails
      // framework assertions unrelated to hit-test regions.
      controller.jumpTo(0);
      await tester.pump();
      expect(scrolledAwayRegions, equals(Float64List.fromList(<double>[2.0, 0.0])));
    },
  );

  testWidgets('route below an opaque route is offstage and contributes nothing', (
    WidgetTester tester,
  ) async {
    configureTestView(tester);

    late BuildContext savedContext;

    await tester.pumpWidget(
      _app(
        Builder(
          builder: (BuildContext context) {
            savedContext = context;
            return Stack(
              children: <Widget>[
                Positioned(left: 0, top: 0, width: 400, height: 400, child: _platformView(1)),
                Positioned(
                  left: 10,
                  top: 20,
                  width: 100,
                  height: 50,
                  child: Listener(behavior: HitTestBehavior.opaque, onPointerDown: (_) {}),
                ),
              ],
            );
          },
        ),
      ),
    );
    expect(
      _lastPayload(),
      equals(Float64List.fromList(<double>[1.0, 1.0, 10.0, 20.0, 110.0, 70.0])),
    );

    Navigator.of(savedContext).push(
      PageRouteBuilder<void>(
        pageBuilder:
            (
              BuildContext context,
              Animation<double> animation,
              Animation<double> secondaryAnimation,
            ) {
              return Stack(
                children: <Widget>[
                  Positioned(left: 100, top: 100, width: 200, height: 200, child: _platformView(2)),
                  Positioned(
                    left: 150,
                    top: 150,
                    width: 40,
                    height: 40,
                    child: Listener(behavior: HitTestBehavior.opaque, onPointerDown: (_) {}),
                  ),
                ],
              );
            },
      ),
    );
    await tester.pumpAndSettle();

    // The home route is kept in the overlay (maintainState) but is offstage
    // below the opaque route, so neither platform view 1 nor the hit target
    // over it contributes.
    expect(find.byType(PlatformViewSurface, skipOffstage: false), findsNWidgets(2));
    expect(
      _lastPayload(),
      equals(Float64List.fromList(<double>[2.0, 1.0, 150.0, 150.0, 190.0, 190.0])),
    );
  });

  testWidgets('an OverlayPortal child is painted after its whole overlay entry and under later '
      'entries, and stops claiming once hidden', (WidgetTester tester) async {
    configureTestView(tester);
    const portalChild = Rect.fromLTWH(10, 20, 100, 50);

    final controller = OverlayPortalController()..show();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Overlay(
          initialEntries: <OverlayEntry>[
            // The OverlayPortal comes before platform view 2 in this entry, but
            // its overlay child is painted after the whole entry.
            OverlayEntry(
              builder: (BuildContext context) => Stack(
                children: <Widget>[
                  Positioned.fill(child: _platformView(1)),
                  OverlayPortal(
                    controller: controller,
                    overlayChildBuilder: (BuildContext context) => Positioned.fromRect(
                      rect: portalChild,
                      child: const Listener(behavior: HitTestBehavior.opaque),
                    ),
                  ),
                  Positioned.fromRect(
                    rect: const Rect.fromLTWH(0, 0, 400, 300),
                    child: _platformView(2),
                  ),
                ],
              ),
            ),
            // Platform view 3, in the next entry, is painted over the overlay
            // child, so the overlay child claims nothing in its group.
            OverlayEntry(
              builder: (BuildContext context) => Positioned.fromRect(
                rect: const Rect.fromLTWH(0, 0, 50, 300),
                child: _platformView(3),
              ),
            ),
          ],
        ),
      ),
    );
    expect(
      _lastPayload(),
      equals(Float64List.fromList(<double>[1.0, 0.0, 2.0, 1.0, 10.0, 20.0, 110.0, 70.0, 3.0, 0.0])),
    );

    controller.hide();
    await tester.pump();
    expect(_lastPayload(), equals(Float64List.fromList(<double>[1.0, 0.0, 2.0, 0.0, 3.0, 0.0])));

    controller.show();
    await tester.pump();
    expect(
      _lastPayload(),
      equals(Float64List.fromList(<double>[1.0, 0.0, 2.0, 1.0, 10.0, 20.0, 110.0, 70.0, 3.0, 0.0])),
    );
  });

  testWidgets(
    'CompositedTransformFollower claims its rect at the target position of the current frame',
    (WidgetTester tester) async {
      configureTestView(tester);

      final link = LayerLink();
      // Without a target, or with an offstage one, the follower is unlinked.
      Widget build({
        required double? targetLeft,
        bool targetOffstage = false,
        bool showWhenUnlinked = false,
      }) {
        return Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: <Widget>[
              Positioned(left: 0, top: 0, width: 400, height: 400, child: _platformView(1)),
              if (targetLeft != null)
                Positioned(
                  left: targetLeft,
                  top: 50,
                  width: 60,
                  height: 30,
                  child: Offstage(
                    offstage: targetOffstage,
                    child: CompositedTransformTarget(link: link, child: const SizedBox.expand()),
                  ),
                ),
              Positioned(
                left: 0,
                top: 0,
                width: 100,
                height: 50,
                child: CompositedTransformFollower(
                  link: link,
                  showWhenUnlinked: showWhenUnlinked,
                  offset: const Offset(0, 30),
                  child: const ColoredBox(color: Color(0xFF00FF00)),
                ),
              ),
            ],
          ),
        );
      }

      await tester.pumpWidget(build(targetLeft: 20));
      expect(
        _lastPayload(),
        equals(Float64List.fromList(<double>[1.0, 1.0, 20.0, 80.0, 120.0, 130.0])),
      );

      // The follower is only told about the target's new position while the
      // scene is composited, so the rect must come from this frame's transform.
      await tester.pumpWidget(build(targetLeft: 200));
      expect(
        _lastPayload(),
        equals(Float64List.fromList(<double>[1.0, 1.0, 200.0, 80.0, 300.0, 130.0])),
      );

      // Unlinked with showWhenUnlinked false, the follower is neither painted
      // nor hit tested, until it is linked again.
      await tester.pumpWidget(build(targetLeft: null));
      expect(_lastPayload(), equals(Float64List.fromList(<double>[1.0, 0.0])));
      await tester.pumpWidget(build(targetLeft: 20));
      expect(
        _lastPayload(),
        equals(Float64List.fromList(<double>[1.0, 1.0, 20.0, 80.0, 120.0, 130.0])),
      );

      // An offstage target is laid out but not painted, so it does not link
      // the follower.
      await tester.pumpWidget(build(targetLeft: 20, targetOffstage: true));
      expect(_lastPayload(), equals(Float64List.fromList(<double>[1.0, 0.0])));

      // While linked, showWhenUnlinked makes no difference.
      await tester.pumpWidget(build(targetLeft: 20, showWhenUnlinked: true));
      expect(
        _lastPayload(),
        equals(Float64List.fromList(<double>[1.0, 1.0, 20.0, 80.0, 120.0, 130.0])),
      );
      // Shown when unlinked, the follower is painted and hit tested where it
      // is laid out, without its offset, once its target goes away.
      await tester.pumpWidget(build(targetLeft: null, showWhenUnlinked: true));
      expect(tester.getRect(find.byType(ColoredBox)), const Rect.fromLTWH(0, 0, 100, 50));
      expect(
        _lastPayload(),
        equals(Float64List.fromList(<double>[1.0, 1.0, 0.0, 0.0, 100.0, 50.0])),
      );
    },
  );

  testWidgets(
    'pinned header claims its rect only when the viewport paints it over platform views',
    (WidgetTester tester) async {
      configureTestView(tester);

      final controller = ScrollController(initialScrollOffset: 150);
      addTearDown(controller.dispose);

      Widget build(SliverPaintOrder paintOrder, {bool grouped = false}) {
        final slivers = <Widget>[
          const PinnedHeaderSliver(
            child: SizedBox(height: 100, child: ColoredBox(color: Color(0xFF0000FF))),
          ),
          SliverFixedExtentList(
            itemExtent: 250,
            delegate: SliverChildBuilderDelegate(
              (BuildContext context, int index) => _platformView(index + 1),
              childCount: 10,
            ),
          ),
        ];
        return Directionality(
          textDirection: TextDirection.ltr,
          child: CustomScrollView(
            controller: controller,
            cacheExtent: 0,
            paintOrder: paintOrder,
            slivers: grouped ? <Widget>[SliverMainAxisGroup(slivers: slivers)] : slivers,
          ),
        );
      }

      // The list starts below the 100 pixel header and is scrolled by 150, so
      // platform view 1 is at -50 to 200 (under the header), platform view 2 at
      // 200 to 450 and platform view 3 at 450 to 700.
      //
      // With the last sliver on top, the pinned header is painted first, under
      // platform view 1, so it claims nothing.
      await tester.pumpWidget(build(SliverPaintOrder.lastIsTop));
      expect(tester.getRect(find.byType(ColoredBox)), const Rect.fromLTWH(0, 0, 800, 100));
      expect(_lastPayload(), equals(Float64List.fromList(<double>[1.0, 0.0, 2.0, 0.0, 3.0, 0.0])));

      // With the first sliver on top (the default), the pinned header is painted
      // over every list item; its rect lands in the group of the last platform
      // view painted before it.
      await tester.pumpWidget(build(SliverPaintOrder.firstIsTop));
      expect(
        _lastPayload(),
        equals(
          Float64List.fromList(<double>[1.0, 0.0, 2.0, 0.0, 3.0, 1.0, 0.0, 0.0, 800.0, 100.0]),
        ),
      );

      // A SliverMainAxisGroup paints its first sliver on top whatever the
      // viewport's paint order, so the header in it claims over the list.
      await tester.pumpWidget(build(SliverPaintOrder.lastIsTop, grouped: true));
      expect(tester.getRect(find.byType(ColoredBox)), const Rect.fromLTWH(0, 0, 800, 100));
      expect(
        _lastPayload(),
        equals(
          Float64List.fromList(<double>[1.0, 0.0, 2.0, 0.0, 3.0, 1.0, 0.0, 0.0, 800.0, 100.0]),
        ),
      );
    },
  );

  group('sliver wrappers over platform views', () {
    const above = Rect.fromLTWH(0, 10, 800, 100);
    const below = Rect.fromLTWH(0, 310, 800, 100);
    const overlay = Rect.fromLTWH(10, 150, 50, 50);

    /// Platform view 1 fills the view. Over it, a viewport shows [wrap]
    /// applied to a sliver holding a hit target at [above], platform view 2 in
    /// the 200 pixels below it and a hit target at [below]. Last, a hit target
    /// at [overlay] sits over both platform views.
    ///
    /// The sliver is padded so that the viewport still paints, and so visits,
    /// the wrapper even when [wrap] gives the sliver no extent.
    Widget build(Widget Function(Widget sliver) wrap) {
      return Directionality(
        textDirection: TextDirection.ltr,
        child: Stack(
          children: <Widget>[
            Positioned.fill(child: _platformView(1)),
            Positioned.fill(
              child: CustomScrollView(
                hitTestBehavior: HitTestBehavior.deferToChild,
                slivers: <Widget>[
                  SliverPadding(
                    padding: const EdgeInsets.only(top: 10),
                    sliver: wrap(
                      SliverToBoxAdapter(
                        child: Column(
                          children: <Widget>[
                            const SizedBox(
                              height: 100,
                              child: Listener(behavior: HitTestBehavior.opaque),
                            ),
                            SizedBox(height: 200, child: _platformView(2)),
                            const SizedBox(
                              height: 100,
                              child: Listener(behavior: HitTestBehavior.opaque),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Positioned.fromRect(
              rect: overlay,
              child: const Listener(behavior: HitTestBehavior.opaque),
            ),
          ],
        ),
      );
    }

    testWidgets('an offstage SliverOffstage contributes nothing, and an onstage one is '
        'transparent', (WidgetTester tester) async {
      enablePass(tester);

      await tester.pumpWidget(
        build((Widget sliver) => SliverOffstage(offstage: false, sliver: sliver)),
      );
      expect(_lastRegions().keys, <int>[1, 2]);
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{above},
        2: <Rect>{below, overlay},
      });

      // Platform view 2 is laid out but not painted, so it starts no group.
      await tester.pumpWidget(build((Widget sliver) => SliverOffstage(sliver: sliver)));
      expect(find.byType(PlatformViewSurface, skipOffstage: false), findsNWidgets(2));
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{overlay},
      });
    });

    testWidgets('content of an ignoring SliverIgnorePointer claims nothing, but its platform '
        'views still start groups', (WidgetTester tester) async {
      enablePass(tester);

      await tester.pumpWidget(build((Widget sliver) => SliverIgnorePointer(sliver: sliver)));
      expect(_lastRegions().keys, <int>[1, 2]);
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{},
        2: <Rect>{overlay},
      });

      await tester.pumpWidget(
        build((Widget sliver) => SliverIgnorePointer(ignoring: false, sliver: sliver)),
      );
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{above},
        2: <Rect>{below, overlay},
      });

      // Pointer events stay ignored inside a SliverMainAxisGroup.
      await tester.pumpWidget(
        build(
          (Widget sliver) =>
              SliverMainAxisGroup(slivers: <Widget>[SliverIgnorePointer(sliver: sliver)]),
        ),
      );
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{},
        2: <Rect>{overlay},
      });

      // Under an offstage SliverOffstage, the platform view is not painted
      // either, so it starts no group.
      await tester.pumpWidget(
        build((Widget sliver) => SliverOffstage(sliver: SliverIgnorePointer(sliver: sliver))),
      );
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{overlay},
      });
    });
  });

  testWidgets('platform views laid out in the cache extent of a reversed list start no group', (
    WidgetTester tester,
  ) async {
    configureTestView(tester);

    final controller = ScrollController(initialScrollOffset: 100);
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Stack(
          children: <Widget>[
            Positioned.fill(
              child: ListView.builder(
                controller: controller,
                reverse: true,
                cacheExtent: 250,
                itemExtent: 200,
                itemCount: 20,
                itemBuilder: (BuildContext context, int index) => _platformView(index + 1),
              ),
            ),
            Positioned(
              left: 10,
              top: 20,
              width: 100,
              height: 50,
              child: Listener(behavior: HitTestBehavior.opaque, onPointerDown: (_) {}),
            ),
          ],
        ),
      ),
    );

    // The list grows upwards from the bottom and is scrolled by 100: platform
    // views 1 to 4 are (partially) visible, from the bottom up, and platform
    // view 5 (at -300 to -100) is laid out in the cache extent but not painted.
    expect(find.byType(PlatformViewSurface, skipOffstage: false), findsNWidgets(5));
    expect(
      tester.getRect(find.byType(PlatformViewSurface, skipOffstage: false).at(3)),
      const Rect.fromLTWH(0, -100, 800, 200),
    );
    expect(
      _lastPayload(),
      equals(
        Float64List.fromList(<double>[
          1.0,
          0.0,
          2.0,
          0.0,
          3.0,
          0.0,
          4.0,
          1.0,
          10.0,
          20.0,
          110.0,
          70.0,
        ]),
      ),
    );

    // Scrolled by 300, platform views 2 to 5 are (partially) visible.
    // Platform view 1 (at 700 to 900, below the viewport) is laid out in the
    // cache extent before the visible items, and platform view 6 in the one
    // after them, but neither is painted.
    controller.jumpTo(300);
    await tester.pump();
    expect(find.byType(PlatformViewSurface, skipOffstage: false), findsNWidgets(6));
    expect(
      tester.getRect(find.byType(PlatformViewSurface, skipOffstage: false).first),
      const Rect.fromLTWH(0, 700, 800, 200),
    );
    expect(
      _lastPayload(),
      equals(
        Float64List.fromList(<double>[
          2.0,
          0.0,
          3.0,
          0.0,
          4.0,
          0.0,
          5.0,
          1.0,
          10.0,
          20.0,
          110.0,
          70.0,
        ]),
      ),
    );
  });

  testWidgets('platform view overflowing an unclipped viewport is covered beyond its bounds', (
    WidgetTester tester,
  ) async {
    configureTestView(tester);

    final controller = ScrollController(initialScrollOffset: 50);
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Stack(
          children: <Widget>[
            Positioned(
              left: 0,
              top: 100,
              width: 400,
              height: 300,
              child: CustomScrollView(
                controller: controller,
                cacheExtent: 0,
                clipBehavior: Clip.none,
                slivers: <Widget>[
                  SliverToBoxAdapter(child: SizedBox(height: 200, child: _platformView(1))),
                  const SliverToBoxAdapter(child: SizedBox(height: 1000)),
                ],
              ),
            ),
            // Above the viewport, but over the part of platform view 1 that
            // the unclipped viewport paints above its top edge.
            Positioned(
              left: 10,
              top: 55,
              width: 100,
              height: 40,
              child: Listener(behavior: HitTestBehavior.opaque, onPointerDown: (_) {}),
            ),
          ],
        ),
      ),
    );

    expect(tester.getRect(find.byType(PlatformViewSurface)), const Rect.fromLTWH(0, 50, 400, 200));
    expect(
      _lastPayload(),
      equals(Float64List.fromList(<double>[1.0, 1.0, 10.0, 55.0, 110.0, 95.0])),
    );
  });

  testWidgets(
    'platform view laid out in the cache extent of a two-dimensional viewport starts no group',
    (WidgetTester tester) async {
      configureTestView(tester);

      final delegate = TwoDimensionalChildBuilderDelegate(
        maxXIndex: 0,
        maxYIndex: 9,
        builder: (BuildContext context, ChildVicinity vicinity) {
          return switch (vicinity.yIndex) {
            1 => _platformView(1),
            3 => _platformView(2),
            _ => const SizedBox.shrink(),
          };
        },
      );
      addTearDown(delegate.dispose);

      await tester.pumpWidget(
        simpleBuilderTest(delegate: delegate, useCacheExtent: true, cacheExtent: 200),
      );

      // Rows are 200 pixels tall in a 600 pixel viewport: row 1 is visible and
      // row 3 (at 600 to 800) is laid out in the cache extent but not painted.
      expect(find.byType(PlatformViewSurface, skipOffstage: false), findsNWidgets(2));
      expect(
        tester.getRect(find.byType(PlatformViewSurface, skipOffstage: false).last),
        const Rect.fromLTWH(0, 600, 200, 200),
      );
      expect(_lastPayload(), equals(Float64List.fromList(<double>[1.0, 0.0])));
    },
  );

  testWidgets(
    'unpainted Opacity(0.0), FadeTransition(0.0), and SliverOpacity(0.0) subtrees claim regions '
    'over earlier platform views without starting platform-view groups',
    (WidgetTester tester) async {
      enablePass(tester);
      // SliverOpacity(0.0) still hit-tests its unpainted child _platformView(4),
      // shadowing the Opacity(0.0) Listeners below it during root hitTest.
      debugCheckHitTestRegions = false;
      const opacityClaim = Rect.fromLTWH(10, 10, 60, 30);
      const fadeClaim = Rect.fromLTWH(20, 50, 60, 30);
      const sliverClaim = Rect.fromLTWH(0, 100, 800, 40);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: <Widget>[
              Positioned.fromRect(
                rect: const Rect.fromLTWH(0, 0, 800, 600),
                child: _platformView(1),
              ),
              // Platform views inside unpainted zero-opacity wrappers start no
              // groups, while hit-testable targets inside them still claim
              // over platform view 1.
              Positioned.fromRect(
                rect: const Rect.fromLTWH(100, 100, 100, 100),
                child: Opacity(opacity: 0.0, child: _platformView(2)),
              ),
              Positioned.fromRect(
                rect: opacityClaim,
                child: const Opacity(
                  opacity: 0.0,
                  child: Listener(behavior: HitTestBehavior.opaque),
                ),
              ),
              Positioned.fromRect(
                rect: const Rect.fromLTWH(220, 100, 100, 100),
                child: FadeTransition(
                  opacity: const AlwaysStoppedAnimation<double>(0.0),
                  child: _platformView(3),
                ),
              ),
              Positioned.fromRect(
                rect: fadeClaim,
                child: const FadeTransition(
                  opacity: AlwaysStoppedAnimation<double>(0.0),
                  child: Listener(behavior: HitTestBehavior.opaque),
                ),
              ),
              Positioned.fill(
                child: CustomScrollView(
                  hitTestBehavior: HitTestBehavior.deferToChild,
                  slivers: <Widget>[
                    SliverOpacity(
                      opacity: 0.0,
                      sliver: SliverToBoxAdapter(
                        child: Column(
                          children: <Widget>[
                            SizedBox(height: 100, child: _platformView(4)),
                            const SizedBox(
                              height: 40,
                              child: Listener(behavior: HitTestBehavior.opaque),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );

      expect(find.byType(PlatformViewSurface, skipOffstage: false), findsNWidgets(4));
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{opacityClaim, fadeClaim, sliverClaim},
      });
    },
  );

  testWidgets(
    'directly toggling a RenderSliverIgnorePointer schedules a frame that updates the regions',
    (WidgetTester tester) async {
      enablePass(tester);
      const sliverButton = Rect.fromLTWH(0, 0, 800, 60);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: <Widget>[
              Positioned.fill(child: _platformView(1)),
              const Positioned.fill(
                child: CustomScrollView(
                  hitTestBehavior: HitTestBehavior.deferToChild,
                  slivers: <Widget>[
                    SliverIgnorePointer(
                      sliver: SliverToBoxAdapter(
                        child: SizedBox(
                          height: 60,
                          child: Listener(behavior: HitTestBehavior.opaque),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
      expect(_lastRegions(), <int, Set<Rect>>{1: <Rect>{}});
      expect(tester.binding.semanticsEnabled, isFalse);
      expect(tester.binding.hasScheduledFrame, isFalse);

      // Without semantics, only the hit-test region pass needs a new frame.
      tester.renderObject<RenderSliverIgnorePointer>(find.byType(SliverIgnorePointer)).ignoring =
          false;
      expect(tester.binding.hasScheduledFrame, isTrue);
      await tester.pump();
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{sliverButton},
      });
    },
    semanticsEnabled: false,
  );

  testWidgets('CustomPaint claims its rect exactly when its painters hit test it', (
    WidgetTester tester,
  ) async {
    enablePass(tester);

    final cases =
        <({String description, CustomPainter? painter, CustomPainter? foreground, bool claims})>[
          (
            description: 'painter hit',
            painter: const _HitTestPainter(true),
            foreground: null,
            claims: true,
          ),
          (
            description: 'painter miss',
            painter: const _HitTestPainter(false),
            foreground: null,
            claims: false,
          ),
          (
            description: 'painter default',
            painter: const _HitTestPainter(null),
            foreground: null,
            claims: true,
          ),
          (
            description: 'foreground hit',
            painter: null,
            foreground: const _HitTestPainter(true),
            claims: true,
          ),
          (
            description: 'foreground miss',
            painter: null,
            foreground: const _HitTestPainter(false),
            claims: false,
          ),
          (
            description: 'foreground default',
            painter: null,
            foreground: const _HitTestPainter(null),
            claims: false,
          ),
        ];

    for (final c in cases) {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: <Widget>[
              Positioned(left: 0, top: 0, width: 400, height: 400, child: _platformView(1)),
              Positioned(
                left: 10,
                top: 20,
                width: 100,
                height: 50,
                child: CustomPaint(painter: c.painter, foregroundPainter: c.foreground),
              ),
            ],
          ),
        ),
      );

      expect(
        _lastRegions(),
        equals(
          c.claims
              ? <int, Set<Rect>>{
                  1: <Rect>{const Rect.fromLTWH(10, 20, 100, 50)},
                }
              : <int, Set<Rect>>{1: <Rect>{}},
        ),
        reason: c.description,
      );
    }
  });

  testWidgets(
    'multi-view ViewCollection delivers separate Scene payloads per view, updates per-view DPR, moves platform view between views, and clears payload on view removal',
    (WidgetTester tester) async {
      configureTestView(tester);

      final recorder = _SceneHitTestRegionsRecorder();
      final view1 = _TestFlutterView(tester.view, recorder: recorder);
      final view2 = _TestFlutterView(tester.view, viewId: 101, recorder: recorder);

      Widget buildView1({bool includePv2 = false}) {
        return View(
          view: view1,
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Stack(
              children: <Widget>[
                Positioned(left: 0, top: 0, width: 200, height: 200, child: _platformView(1)),
                Positioned(
                  left: 10,
                  top: 20,
                  width: 50,
                  height: 60,
                  child: Listener(behavior: HitTestBehavior.opaque, onPointerDown: (_) {}),
                ),
                if (includePv2) ...<Widget>[
                  Positioned(left: 0, top: 0, width: 200, height: 200, child: _platformView(2)),
                  Positioned(
                    left: 30,
                    top: 40,
                    width: 70,
                    height: 80,
                    child: Listener(behavior: HitTestBehavior.opaque, onPointerDown: (_) {}),
                  ),
                ],
              ],
            ),
          ),
        );
      }

      Widget buildView2({
        required bool withPlatformView,
        bool withTransparentPlatformView = false,
      }) {
        return View(
          view: view2,
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Stack(
              children: <Widget>[
                if (withTransparentPlatformView)
                  Positioned(
                    left: 0,
                    top: 0,
                    width: 200,
                    height: 200,
                    child: _platformView(
                      3,
                      hitTestBehavior: PlatformViewHitTestBehavior.transparent,
                    ),
                  ),
                if (withPlatformView)
                  Positioned(left: 0, top: 0, width: 200, height: 200, child: _platformView(2)),
                Positioned(
                  left: 30,
                  top: 40,
                  width: 70,
                  height: 80,
                  child: Listener(behavior: HitTestBehavior.opaque, onPointerDown: (_) {}),
                ),
              ],
            ),
          ),
        );
      }

      final expectedView1 = Float64List.fromList(<double>[1.0, 1.0, 10.0, 20.0, 60.0, 80.0]);
      final expectedView2 = Float64List.fromList(<double>[2.0, 1.0, 30.0, 40.0, 100.0, 120.0]);

      // 1. Initially only view1 has a platform view; view2 has no platform view.
      // view1's Scene receives its payload; view2's Scene receives null.
      await tester.pumpWidget(
        wrapWithView: false,
        ViewCollection(views: <Widget>[buildView1(), buildView2(withPlatformView: false)]),
      );

      expect(view1.lastHitTestRegions, equals(expectedView1));
      expect(view2.lastHitTestRegions, isNull);

      // 2. Add platform view 2 to view 2. Both views receive separate Scene payloads.
      await tester.pumpWidget(
        wrapWithView: false,
        ViewCollection(views: <Widget>[buildView1(), buildView2(withPlatformView: true)]),
      );
      expect(view1.lastHitTestRegions, equals(expectedView1));
      expect(view2.lastHitTestRegions, equals(expectedView2));

      // Update DPR on view2 only via onMetricsChanged -> view2's payload
      // coordinates scale by DPR 2.0 on the next pumped frame without a rebuild.
      view2.devicePixelRatio = 2.0;
      await tester.pump();
      expect(view1.lastHitTestRegions, equals(expectedView1));
      expect(
        view2.lastHitTestRegions,
        equals(Float64List.fromList(<double>[2.0, 1.0, 60.0, 80.0, 200.0, 240.0])),
      );

      // 3. Move platform view 2 from view2 to view1.
      // view2's Scene receives null and view1's Scene has both groups 1 and 2.
      view2.devicePixelRatio = 1.0;
      await tester.pumpWidget(
        wrapWithView: false,
        ViewCollection(
          views: <Widget>[buildView1(includePv2: true), buildView2(withPlatformView: false)],
        ),
      );
      expect(view2.lastHitTestRegions, isNull);
      expect(
        view1.lastHitTestRegions,
        equals(
          Float64List.fromList(<double>[
            1.0,
            1.0,
            10.0,
            20.0,
            60.0,
            80.0,
            2.0,
            1.0,
            30.0,
            40.0,
            100.0,
            120.0,
          ]),
        ),
      );

      // 4. Detach the last interceptable platform view from view2 while a
      // transparent platform view stays attached -> view2's Scene clears to
      // null on the next composited frame without affecting view1.
      await tester.pumpWidget(
        wrapWithView: false,
        ViewCollection(
          views: <Widget>[
            buildView1(),
            buildView2(withPlatformView: true, withTransparentPlatformView: true),
          ],
        ),
      );
      expect(view2.lastHitTestRegions, equals(expectedView2));

      await tester.pumpWidget(
        wrapWithView: false,
        ViewCollection(
          views: <Widget>[
            buildView1(),
            buildView2(withPlatformView: false, withTransparentPlatformView: true),
          ],
        ),
      );
      expect(view2.lastHitTestRegions, isNull);
      expect(view1.lastHitTestRegions, equals(expectedView1));

      // 5. Re-pump with platform view 2 back in view2, then remove view2's
      // View widget from ViewCollection -> view2's PipelineOwner is dropped so
      // only view1 remains, and removing view1 clears rootPipelineOwner's
      // cached payload to null.
      await tester.pumpWidget(
        wrapWithView: false,
        ViewCollection(views: <Widget>[buildView1(), buildView2(withPlatformView: true)]),
      );
      expect(view2.lastHitTestRegions, equals(expectedView2));

      final childOwnersBefore = <PipelineOwner>[];
      RendererBinding.instance.rootPipelineOwner.visitChildren(childOwnersBefore.add);
      expect(childOwnersBefore, hasLength(2));

      await tester.pumpWidget(wrapWithView: false, ViewCollection(views: <Widget>[buildView1()]));
      final childOwnersAfter = <PipelineOwner>[];
      RendererBinding.instance.rootPipelineOwner.visitChildren(childOwnersAfter.add);
      expect(childOwnersAfter, hasLength(1));
      expect((childOwnersAfter.single.rootNode! as RenderView).flutterView, view1);
      expect(view1.lastHitTestRegions, equals(expectedView1));
      expect(_lastPayload(), equals(expectedView1));

      await tester.pumpWidget(wrapWithView: false, const ViewCollection(views: <Widget>[]));
      expect(_lastPayload(), isNull);
    },
  );

  testWidgets(
    'ViewAnchor child view delivers hit-test regions, exposes debugLastHitTestRegionsFor through rootPipelineOwner, and clears on removal',
    (WidgetTester tester) async {
      configureTestView(tester);

      final recorder = _SceneHitTestRegionsRecorder();
      final secondView = _TestFlutterView(tester.view, recorder: recorder);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ViewAnchor(
            view: View(
              view: secondView,
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: Stack(
                  children: <Widget>[
                    Positioned(left: 0, top: 0, width: 200, height: 200, child: _platformView(2)),
                    Positioned(
                      left: 30,
                      top: 40,
                      width: 70,
                      height: 80,
                      child: Listener(behavior: HitTestBehavior.opaque, onPointerDown: (_) {}),
                    ),
                  ],
                ),
              ),
            ),
            child: const SizedBox(width: 100, height: 100),
          ),
        ),
      );

      final expectedPayload = Float64List.fromList(<double>[2.0, 1.0, 30.0, 40.0, 100.0, 120.0]);
      expect(secondView.lastHitTestRegions, equals(expectedPayload));
      expect(_lastPayload(), equals(expectedPayload));

      // Remove the ViewAnchor's child view -> debugLastHitTestRegionsFor on
      // rootPipelineOwner becomes null.
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: ViewAnchor(child: SizedBox(width: 100, height: 100)),
        ),
      );
      expect(_lastPayload(), isNull);
    },
  );

  testWidgets(
    'toggling isAutomaticPointerInterceptorsEnabled off and back on at runtime clears and restores hit-test regions across ViewCollection and ViewAnchor views',
    (WidgetTester tester) async {
      configureTestView(tester);

      final recorder = _SceneHitTestRegionsRecorder();
      final firstView = _TestFlutterView(tester.view, recorder: recorder);
      final secondView = _TestFlutterView(tester.view, viewId: 101, recorder: recorder);
      final thirdView = _TestFlutterView(tester.view, viewId: 102, recorder: recorder);

      Widget buildViewWithPv(int pvId, Rect overlayRect, {Widget? viewAnchorChild}) {
        final stack = Stack(
          children: <Widget>[
            Positioned(left: 0, top: 0, width: 200, height: 200, child: _platformView(pvId)),
            Positioned.fromRect(
              rect: overlayRect,
              child: Listener(behavior: HitTestBehavior.opaque, onPointerDown: (_) {}),
            ),
          ],
        );
        return Directionality(
          textDirection: TextDirection.ltr,
          child: viewAnchorChild != null ? ViewAnchor(view: viewAnchorChild, child: stack) : stack,
        );
      }

      await tester.pumpWidget(
        wrapWithView: false,
        ViewCollection(
          views: <Widget>[
            View(view: firstView, child: buildViewWithPv(1, const Rect.fromLTWH(10, 20, 50, 60))),
            View(
              view: secondView,
              child: buildViewWithPv(
                2,
                const Rect.fromLTWH(30, 40, 70, 80),
                viewAnchorChild: View(
                  view: thirdView,
                  child: buildViewWithPv(3, const Rect.fromLTWH(5, 15, 25, 35)),
                ),
              ),
            ),
          ],
        ),
      );

      final expectedFirst = Float64List.fromList(<double>[1.0, 1.0, 10.0, 20.0, 60.0, 80.0]);
      final expectedSecond = Float64List.fromList(<double>[2.0, 1.0, 30.0, 40.0, 100.0, 120.0]);
      final expectedThird = Float64List.fromList(<double>[3.0, 1.0, 5.0, 15.0, 30.0, 50.0]);
      expect(firstView.lastHitTestRegions, equals(expectedFirst));
      expect(secondView.lastHitTestRegions, equals(expectedSecond));
      expect(thirdView.lastHitTestRegions, equals(expectedThird));
      expect(_lastPayload(), isNotNull);

      isAutomaticPointerInterceptorsEnabled = false;
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(_lastPayload(), isNotNull);

      // The next composited frame clears cached regions and renders scenes with
      // null hit-test regions for every view.
      tester.binding.scheduleFrame();
      await tester.pump();
      expect(_lastPayload(), isNull);
      expect(firstView.lastHitTestRegions, isNull);
      expect(secondView.lastHitTestRegions, isNull);
      expect(thirdView.lastHitTestRegions, isNull);

      // Re-enabling recomputes and re-attaches regions for every view on the
      // next composited frame.
      isAutomaticPointerInterceptorsEnabled = true;
      expect(tester.binding.hasScheduledFrame, isFalse);
      tester.binding.scheduleFrame();
      await tester.pump();
      expect(firstView.lastHitTestRegions, equals(expectedFirst));
      expect(secondView.lastHitTestRegions, equals(expectedSecond));
      expect(thirdView.lastHitTestRegions, equals(expectedThird));
      expect(_lastPayload(), isNotNull);
    },
  );

  testWidgets(
    'reparenting a GlobalKey-keyed platform view between two Views in a single frame clears source view and updates destination view',
    (WidgetTester tester) async {
      configureTestView(tester);

      final recorder = _SceneHitTestRegionsRecorder();
      final firstView = _TestFlutterView(tester.view, recorder: recorder);
      final secondView = _TestFlutterView(tester.view, viewId: 101, recorder: recorder);
      final GlobalKey pvKey = GlobalKey();
      final Widget keyedPv = KeyedSubtree(key: pvKey, child: _platformView(1));

      Widget buildTrees({required bool pvInSecondView}) {
        return ViewCollection(
          views: <Widget>[
            View(
              view: firstView,
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: Stack(
                  children: <Widget>[
                    if (!pvInSecondView)
                      Positioned(left: 0, top: 0, width: 200, height: 200, child: keyedPv),
                    Positioned(
                      left: 10,
                      top: 20,
                      width: 50,
                      height: 60,
                      child: Listener(behavior: HitTestBehavior.opaque, onPointerDown: (_) {}),
                    ),
                  ],
                ),
              ),
            ),
            View(
              view: secondView,
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: Stack(
                  children: <Widget>[
                    if (pvInSecondView)
                      Positioned(left: 0, top: 0, width: 200, height: 200, child: keyedPv),
                    Positioned(
                      left: 30,
                      top: 40,
                      width: 70,
                      height: 80,
                      child: Listener(behavior: HitTestBehavior.opaque, onPointerDown: (_) {}),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      }

      await tester.pumpWidget(wrapWithView: false, buildTrees(pvInSecondView: false));
      expect(
        firstView.lastHitTestRegions,
        equals(Float64List.fromList(<double>[1.0, 1.0, 10.0, 20.0, 60.0, 80.0])),
      );
      expect(secondView.lastHitTestRegions, isNull);

      await tester.pumpWidget(wrapWithView: false, buildTrees(pvInSecondView: true));
      expect(firstView.lastHitTestRegions, isNull);
      expect(
        secondView.lastHitTestRegions,
        equals(Float64List.fromList(<double>[1.0, 1.0, 30.0, 40.0, 100.0, 120.0])),
      );
    },
  );

  testWidgets(
    'reparenting a GlobalKey-keyed platform view within a view updates regions and skips the vacated pre-platform-view branch',
    (WidgetTester tester) async {
      enablePass(tester);

      final GlobalKey pvKey = GlobalKey();
      final GlobalKey firstCounterKey = GlobalKey();
      const firstButton = Rect.fromLTWH(20, 30, 80, 40);
      const secondButton = Rect.fromLTWH(320, 40, 80, 40);
      final Widget keyedPv = KeyedSubtree(key: pvKey, child: _platformView(1));

      Widget buildTree({required bool inFirstBranch}) {
        return Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: <Widget>[
              Positioned(
                left: 0,
                top: 0,
                width: 300,
                height: 300,
                child: _VisitCounter(
                  key: firstCounterKey,
                  child: Stack(
                    children: <Widget>[
                      if (inFirstBranch)
                        Positioned(left: 0, top: 0, width: 300, height: 300, child: keyedPv),
                      Positioned.fromRect(
                        rect: firstButton,
                        child: const Listener(behavior: HitTestBehavior.opaque),
                      ),
                    ],
                  ),
                ),
              ),
              Positioned(
                left: 300,
                top: 0,
                width: 300,
                height: 300,
                child: Stack(
                  children: <Widget>[
                    if (!inFirstBranch)
                      Positioned(left: 0, top: 0, width: 300, height: 300, child: keyedPv),
                    Positioned(
                      left: secondButton.left - 300,
                      top: secondButton.top,
                      width: secondButton.width,
                      height: secondButton.height,
                      child: const Listener(behavior: HitTestBehavior.opaque),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      }

      // Frame 1: platform view is in the second branch, so the first branch is skipped.
      await tester.pumpWidget(buildTree(inFirstBranch: false));
      final _RenderVisitCounter firstCounter = tester.renderObject<_RenderVisitCounter>(
        find.byKey(firstCounterKey),
      );
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{secondButton},
      });
      expect(firstCounter.visitChildrenCount, 0);

      // Frame 2: reparent the GlobalKey-keyed platform view to the first branch.
      firstCounter.visitChildrenCount = 0;
      await tester.pumpWidget(buildTree(inFirstBranch: true));
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{firstButton},
      });
      expect(firstCounter.visitChildrenCount, 1);

      // Frame 3: reparent back to the second branch; the vacated first branch
      // is skipped again and matches enableEarlyStop: false.
      firstCounter.visitChildrenCount = 0;
      await tester.pumpWidget(buildTree(inFirstBranch: false));
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{secondButton},
      });
      expect(firstCounter.visitChildrenCount, 0);
      expect(
        _lastPayload(),
        equals(
          computeHitTestRegions(
            RendererBinding.instance.renderViews.single,
            enableEarlyStop: false,
          ),
        ),
      );
    },
  );

  testWidgets(
    'OverlayPortal overlay children update and clear hit-test regions and skip pre-overlay content',
    (WidgetTester tester) async {
      enablePass(tester);

      final overlayPvController = OverlayPortalController();
      final GlobalKey bodyCounterKey = GlobalKey();
      const overlayButton = Rect.fromLTWH(120, 140, 80, 40);

      await tester.pumpWidget(
        _app(
          OverlayPortal(
            controller: overlayPvController,
            overlayChildBuilder: (BuildContext context) {
              return Stack(
                children: <Widget>[
                  Positioned(left: 100, top: 100, width: 200, height: 200, child: _platformView(1)),
                  Positioned.fromRect(
                    rect: overlayButton,
                    child: const Listener(behavior: HitTestBehavior.opaque),
                  ),
                ],
              );
            },
            child: _VisitCounter(
              key: bodyCounterKey,
              child: const Listener(behavior: HitTestBehavior.opaque),
            ),
          ),
        ),
      );

      // Hidden OverlayPortal: no platform view attached, payload is null.
      expect(_lastPayload(), isNull);

      final _RenderVisitCounter bodyCounter = tester.renderObject<_RenderVisitCounter>(
        find.byKey(bodyCounterKey),
      );

      // Show OverlayPortal with an overlay platform view: regions reflect the
      // overlay child and the main body painted beneath it is skipped.
      bodyCounter.visitChildrenCount = 0;
      overlayPvController.show();
      await tester.pump();
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{overlayButton},
      });
      expect(bodyCounter.visitChildrenCount, 0);

      // Hide OverlayPortal: platform view detaches and regions clear to null.
      overlayPvController.hide();
      await tester.pump();
      expect(_lastPayload(), isNull);

      // OverlayPortal popup over a route platform view adds and clears its region.
      final popupController = OverlayPortalController();
      const popupRect = Rect.fromLTWH(40, 50, 90, 45);
      await tester.pumpWidget(
        _app(
          Stack(
            children: <Widget>[
              Positioned(left: 0, top: 0, width: 400, height: 400, child: _platformView(2)),
              OverlayPortal(
                controller: popupController,
                overlayChildBuilder: (BuildContext context) {
                  return Stack(
                    children: <Widget>[
                      Positioned.fromRect(
                        rect: popupRect,
                        child: const Listener(behavior: HitTestBehavior.opaque),
                      ),
                    ],
                  );
                },
                child: const SizedBox.shrink(),
              ),
            ],
          ),
        ),
      );
      expect(_lastRegions(), <int, Set<Rect>>{2: <Rect>{}});

      popupController.show();
      await tester.pump();
      expect(_lastRegions(), <int, Set<Rect>>{
        2: <Rect>{popupRect},
      });

      popupController.hide();
      await tester.pump();
      expect(_lastRegions(), <int, Set<Rect>>{2: <Rect>{}});
    },
  );

  // Web test shards run many test files in one process, so the helpers must
  // leave the automatic pointer interceptor flag as they found it instead of
  // forcing it off.
  group('with automatic pointer interceptors initially enabled', () {
    late bool originalFlag;
    setUpAll(() {
      originalFlag = isAutomaticPointerInterceptorsEnabled;
      isAutomaticPointerInterceptorsEnabled = true;
    });
    tearDownAll(() {
      isAutomaticPointerInterceptorsEnabled = originalFlag;
    });

    for (final (String name, void Function(WidgetTester) helper)
        in <(String, void Function(WidgetTester))>[
          ('configureTestView', configureTestView),
          ('enablePass', enablePass),
        ]) {
      testWidgets('$name restores the initial flag value on teardown', (WidgetTester tester) async {
        final bool initialFlag = isAutomaticPointerInterceptorsEnabled;
        expect(initialFlag, isTrue);
        // Registered before the helper's teardown, so it runs after it.
        addTearDown(() {
          final bool flagAfterHelper = isAutomaticPointerInterceptorsEnabled;
          final bool checkAfterHelper = debugCheckHitTestRegions;
          isAutomaticPointerInterceptorsEnabled = initialFlag;
          expect(flagAfterHelper, isTrue, reason: 'the helper must restore the initial flag');
          expect(checkAfterHelper, isFalse, reason: 'the helper must turn the cross-check off');
        });

        helper(tester);
        isAutomaticPointerInterceptorsEnabled = false;
        expect(debugCheckHitTestRegions, isTrue);
      });
    }
  });

  // The second call sees the flag that the first call (or the test) turned on,
  // so only the first call's teardown may decide the final value.
  for (final (String name, void Function(WidgetTester) helper)
      in <(String, void Function(WidgetTester))>[
        ('configureTestView', configureTestView),
        ('enablePass', enablePass),
      ]) {
    testWidgets('$name called twice restores the flag from before the first call', (
      WidgetTester tester,
    ) async {
      final bool originalFlag = isAutomaticPointerInterceptorsEnabled;
      isAutomaticPointerInterceptorsEnabled = false;
      // Registered before both helper teardowns, so it runs after them.
      addTearDown(() {
        final bool flagAfterHelpers = isAutomaticPointerInterceptorsEnabled;
        isAutomaticPointerInterceptorsEnabled = originalFlag;
        expect(flagAfterHelpers, isFalse, reason: 'the helpers must restore the initial flag');
      });

      helper(tester);
      isAutomaticPointerInterceptorsEnabled = true;
      helper(tester);
      expect(isAutomaticPointerInterceptorsEnabled, isTrue);
      expect(debugCheckHitTestRegions, isTrue);
    });
  }
}

class _VisitCounter extends SingleChildRenderObjectWidget {
  const _VisitCounter({super.key, super.child});

  @override
  _RenderVisitCounter createRenderObject(BuildContext context) => _RenderVisitCounter();
}

class _RenderVisitCounter extends RenderProxyBox {
  _RenderVisitCounter() {
    registerHitTestRegionPaintOrderVisitor(this, (RenderObjectVisitor visitor) {
      visitChildrenCount += 1;
      visitChildren(visitor);
    });
  }

  int visitChildrenCount = 0;
}

class _SceneHitTestRegionsRecorder {
  _SceneHitTestRegionsRecorder() {
    debugAttachHitTestRegionsToSceneOverride = (ui.Scene scene, Float64List? regions) {
      _regionsByScene[scene] = regions;
    };
    addTearDown(() => debugAttachHitTestRegionsToSceneOverride = null);
  }

  final Map<ui.Scene, Float64List?> _regionsByScene = Map<ui.Scene, Float64List?>.identity();

  Float64List? takeRegions(ui.Scene scene) => _regionsByScene.remove(scene);
}

class _TestFlutterView extends FakeView {
  _TestFlutterView(super.view, {super.viewId, required this._recorder});

  final _SceneHitTestRegionsRecorder _recorder;

  double _devicePixelRatio = 1.0;

  @override
  double get devicePixelRatio => _devicePixelRatio;

  @override
  set devicePixelRatio(double value) {
    _devicePixelRatio = value;
    platformDispatcher.onMetricsChanged?.call();
  }

  Float64List? _lastHitTestRegions;

  Float64List? get lastHitTestRegions => _lastHitTestRegions;

  @override
  void render(ui.Scene scene, {Size? size}) {
    _lastHitTestRegions = _recorder.takeRegions(scene);
  }
}
