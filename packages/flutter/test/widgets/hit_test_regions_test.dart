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
import 'package:flutter/src/rendering/_hit_test_regions.dart';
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
  final double ratio = RendererBinding.instance.renderViews.single.configuration.devicePixelRatio;
  double logicalAt(int i) => payload[i] / ratio;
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

Widget _positioned(Rect rect, Widget child) => Positioned.fromRect(rect: rect, child: child);

Widget _opaqueTarget(Rect rect) =>
    _positioned(rect, const Listener(behavior: HitTestBehavior.opaque));

Widget _stackOverPlatformView(List<Widget> overlays, {Widget? platformView, bool fill = false}) =>
    Directionality(
      textDirection: TextDirection.ltr,
      child: Stack(
        children: <Widget>[
          if (fill)
            Positioned.fill(child: platformView ?? _platformView(1))
          else
            _positioned(const Rect.fromLTWH(0, 0, 500, 500), platformView ?? _platformView(1)),
          ...overlays,
        ],
      ),
    );

Widget _sliverOverlay(List<Widget> slivers) => Positioned.fill(
  child: CustomScrollView(hitTestBehavior: HitTestBehavior.deferToChild, slivers: slivers),
);

Widget _app(Widget home) => WidgetsApp(
  color: const Color(0xFF000000),
  pageRouteBuilder: <T>(RouteSettings settings, WidgetBuilder builder) => PageRouteBuilder<T>(
    settings: settings,
    pageBuilder: (BuildContext context, _, _) => builder(context),
  ),
  home: home,
);

void _openDismissibleDialog(BuildContext context, Widget child) {
  showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Dismiss',
    pageBuilder: (_, _, _) => child,
  );
}

// Must reset through addTearDown: the binding verifies that debug variables
// are unset before tearDown callbacks run.
void _enableHitTestRegionsPass(WidgetTester tester, {double devicePixelRatio = _devicePixelRatio}) {
  final bool initialAutomaticPointerInterceptorsEnabled = isAutomaticPointerInterceptorsEnabled;
  debugEnableHitTestRegionsOnAllPlatforms = true;
  debugCheckHitTestRegions = true;
  isAutomaticPointerInterceptorsEnabled = true;
  tester.view.devicePixelRatio = devicePixelRatio;
  tester.view.physicalSize = const Size(800, 600) * devicePixelRatio;
  addTearDown(() {
    debugCheckHitTestRegions = false;
    isAutomaticPointerInterceptorsEnabled = initialAutomaticPointerInterceptorsEnabled;
    debugEnableHitTestRegionsOnAllPlatforms = false;
    tester.view.reset();
  });
}

void configureTestView(WidgetTester tester) =>
    _enableHitTestRegionsPass(tester, devicePixelRatio: 1.0);

Widget _sliverPvAndTarget(int viewId) => SliverToBoxAdapter(
  child: Column(
    children: <Widget>[
      SizedBox(height: 100, child: _platformView(viewId)),
      const SizedBox(height: 40, child: Listener(behavior: HitTestBehavior.opaque)),
    ],
  ),
);

Future<void> _expectMaintainSizeVisibilityLifecycle(
  WidgetTester tester, {
  required Finder finder,
  required Rect above,
  required Rect below,
  required Rect overlay,
  required Widget Function({required bool visible, required bool maintain}) buildWidget,
}) async {
  bool paintsDirectChild() {
    final RenderObject renderObject = tester.renderObject(finder);
    late RenderObject child;
    renderObject.visitChildren((RenderObject c) => child = c);
    return renderObject.paintsChild(child);
  }

  // Hidden with maintainInteractivity: false — no platform-view group and no
  // claims from the hidden subtree.
  await tester.pumpWidget(buildWidget(visible: false, maintain: false));
  expect(find.byType(PlatformViewSurface, skipOffstage: false), findsNWidgets(2));
  expect(_lastRegions(), <int, Set<Rect>>{
    1: <Rect>{overlay},
  });
  expect(paintsDirectChild(), isFalse);

  // Toggling visible: false -> true paints PV 2 and restores claims.
  await tester.pumpWidget(buildWidget(visible: true, maintain: false));
  expect(_lastRegions().keys, <int>[1, 2]);
  expect(_lastRegions(), <int, Set<Rect>>{
    1: <Rect>{above},
    2: <Rect>{below, overlay},
  });
  expect(paintsDirectChild(), isTrue);

  // Hidden with maintainInteractivity: true — PV 2 starts no group, while hit
  // targets inside still claim on PV 1.
  await tester.pumpWidget(buildWidget(visible: false, maintain: true));
  expect(find.byType(PlatformViewSurface, skipOffstage: false), findsNWidgets(2));
  expect(_lastRegions(), <int, Set<Rect>>{
    1: <Rect>{above, below, overlay},
  });
  expect(paintsDirectChild(), isFalse);

  // Toggling visible: false -> true starts PV 2 again.
  await tester.pumpWidget(buildWidget(visible: true, maintain: true));
  expect(_lastRegions().keys, <int>[1, 2]);
  expect(_lastRegions(), <int, Set<Rect>>{
    1: <Rect>{above},
    2: <Rect>{below, overlay},
  });
  expect(paintsDirectChild(), isTrue);

  // Toggling back to false drops PV 2's group while keeping claims on PV 1.
  await tester.pumpWidget(buildWidget(visible: false, maintain: true));
  expect(_lastRegions(), <int, Set<Rect>>{
    1: <Rect>{above, below, overlay},
  });
  expect(paintsDirectChild(), isFalse);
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
  void enablePass(WidgetTester tester) => _enableHitTestRegionsPass(tester);

  List<(ui.Scene, Float64List?)> captureAttachedRegions() {
    final attached = <(ui.Scene, Float64List?)>[];
    debugAttachHitTestRegionsToSceneOverride = (ui.Scene scene, Float64List? regions) {
      attached.add((scene, regions));
    };
    addTearDown(() => debugAttachHitTestRegionsToSceneOverride = null);
    return attached;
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
    final List<(ui.Scene, Float64List?)> attached = captureAttachedRegions();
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
                _positioned(
                  const Rect.fromLTWH(0, 0, 150, 150),
                  const ColoredBox(color: Color(0xFF112233)),
                ),
                _positioned(const Rect.fromLTWH(0, 0, 500, 500), _platformView(1)),
                _opaqueTarget(homeButton),
              ],
            );
          },
        ),
      ),
    );
    _openDismissibleDialog(
      homeContext,
      Stack(
        children: <Widget>[
          _positioned(dialogHeader, const ColoredBox(color: Color(0xFFFFFFFF))),
          _positioned(const Rect.fromLTWH(100, 140, 200, 200), _platformView(2)),
          _opaqueTarget(dialogButton),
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
    expect(attached.last.$2, equals(_lastPayload()));
  });

  testWidgets('attaches hit-test regions to the scene of an explicit View widget', (
    WidgetTester tester,
  ) async {
    enablePass(tester);
    final List<(ui.Scene, Float64List?)> attached = captureAttachedRegions();

    Widget buildView({required bool withPlatformView}) {
      return View(
        view: tester.view,
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: <Widget>[
              if (withPlatformView)
                _positioned(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
              _opaqueTarget(const Rect.fromLTWH(10, 20, 100, 50)),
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
    final List<(ui.Scene, Float64List?)> attached = captureAttachedRegions();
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
    _openDismissibleDialog(homeContext, const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(_lastRegions(), <int, Set<Rect>>{
      1: <Rect>{const Rect.fromLTWH(0, 0, 800, 600)},
    });

    final int homePaintCount = homePainter.count;
    Navigator.of(homeContext).pop();
    await tester.pump(const Duration(milliseconds: 50));

    // The barrier's IgnorePointer flips while the home route is not repainted.
    expect(homePainter.count, homePaintCount);
    expect(_lastRegions(), <int, Set<Rect>>{1: <Rect>{}});
    expect(attached.last.$2, equals(_lastPayload()));
  });

  testWidgets('render boxes that have never been laid out are skipped', (
    WidgetTester tester,
  ) async {
    enablePass(tester);
    const button = Rect.fromLTWH(20, 30, 80, 40);

    // Offstage beneath the opaque entry from the start, so it is never laid out.
    final entry1 = OverlayEntry(
      maintainState: true,
      builder: (_) => const ClipRect(child: Listener(behavior: HitTestBehavior.opaque)),
    );
    final entry2 = OverlayEntry(
      opaque: true,
      builder: (_) => Stack(children: <Widget>[_platformView(1), _opaqueTarget(button)]),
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

  testWidgets('CompositedTransformFollower flushes current-frame position during composite, '
      'skipping paint-only pumps and running before semantics and post-frame callbacks', (
    WidgetTester tester,
  ) async {
    enablePass(tester);
    enableTimelineCollection();
    final link = LayerLink();
    const followerOffset = Offset(10, 15);
    const followerSize = Size(80, 40);
    final targetOffset = ValueNotifier<Offset>(const Offset(40, 50));
    addTearDown(targetOffset.dispose);

    await tester.pumpWidget(
      _stackOverPlatformView(<Widget>[
        ValueListenableBuilder<Offset>(
          valueListenable: targetOffset,
          builder: (_, Offset offset, _) =>
              _positioned(offset & followerSize, CompositedTransformTarget(link: link)),
        ),
        _positioned(
          Offset.zero & followerSize,
          CompositedTransformFollower(
            link: link,
            offset: followerOffset,
            child: Semantics(
              label: 'Action',
              button: true,
              container: true,
              child: const Listener(behavior: HitTestBehavior.opaque),
            ),
          ),
        ),
      ]),
      phase: EnginePhase.paint,
    );
    expect(_lastPayload(), isNull);

    tester.binding.scheduleFrame();
    await tester.pump(null, EnginePhase.composite);
    final firstExpected = <int, Set<Rect>>{
      1: <Rect>{(const Offset(40, 50) + followerOffset) & followerSize},
    };
    expect(_lastRegions(), firstExpected);

    // Moving the target and stopping at paint keeps the previous regions.
    targetOffset.value = const Offset(120, 160);
    await tester.pump(null, EnginePhase.paint);
    expect(_lastRegions(), firstExpected);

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
    addTearDown(() => semanticsOwner.removeListener(onSemantics));

    targetOffset.value = const Offset(150, 170);
    RendererBinding.instance.addPostFrameCallback((_) {
      events.add('postFrame');
      regionsInPostFrame = _lastRegions();
    });
    FlutterTimeline.debugReset();
    await tester.pump();

    String trackedName(TimedBlock b) =>
        b.name.startsWith('HIT TEST REGIONS') ? 'HIT TEST REGIONS' : b.name;
    const tracked = <String>{'COMPOSITING', 'HIT TEST REGIONS', 'SEMANTICS'};
    final blocks = <TimedBlock>[
      for (final TimedBlock b in FlutterTimeline.debugCollect().timedBlocks)
        if (tracked.contains(trackedName(b))) b,
    ];
    // FlutterTimeline records blocks in finishSync() order.
    expect(blocks.map(trackedName).toList(), <String>[
      'HIT TEST REGIONS',
      'COMPOSITING',
      'SEMANTICS',
    ]);
    expect(blocks[0].start, greaterThanOrEqualTo(blocks[1].start));
    expect(blocks[0].end, lessThanOrEqualTo(blocks[1].end));
    expect(blocks[2].start, greaterThanOrEqualTo(blocks[1].end));
    expect(events, <String>['semantics', 'postFrame']);

    final expected = <int, Set<Rect>>{
      1: <Rect>{(const Offset(150, 170) + followerOffset) & followerSize},
    };
    expect(regionsDuringSemantics, expected);
    expect(regionsInPostFrame, expected);
  });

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

      await tester.pumpWidget(_stackOverPlatformView(<Widget>[_opaqueTarget(button)]));
      await tester.pump();
      expect(RendererBinding.instance.sendFramesToEngine, isFalse);
      expect(_lastPayload(), isNull);
      expect(hitTestRegionTimelineCount(), 0);

      RendererBinding.instance.allowFirstFrame();
      deferred = false;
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
        _stackOverPlatformView(
          <Widget>[_opaqueTarget(button)],
          platformView: ValueListenableBuilder<PlatformViewHitTestBehavior>(
            valueListenable: behavior,
            builder: (_, PlatformViewHitTestBehavior value, _) =>
                _platformView(1, hitTestBehavior: value, controller: controller),
          ),
        ),
      );
      expect(_lastPayload(), isNull);
      expect(hitTestRegionTimelineCount(), 0);

      behavior.value = PlatformViewHitTestBehavior.opaque;
      await tester.pump();
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{button},
      });
      expect(hitTestRegionTimelineCount(), 1);

      behavior.value = PlatformViewHitTestBehavior.transparent;
      await tester.pump();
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
        _stackOverPlatformView(<Widget>[
          _positioned(
            button,
            const IgnorePointer(child: Listener(behavior: HitTestBehavior.opaque)),
          ),
        ]),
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

          await tester.pumpWidget(_stackOverPlatformView(<Widget>[_opaqueTarget(button)]));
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

      testWidgets('$helper restores the initial flag value on teardown', (
        WidgetTester tester,
      ) async {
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

        enable(tester);
        isAutomaticPointerInterceptorsEnabled = false;
        expect(debugCheckHitTestRegions, isTrue);
      });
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
    expect(_lastRegions(), <int, Set<Rect>>{2: <Rect>{}});
    await tester.pumpWidget(build(grouped: false, paintOrder: SliverPaintOrder.lastIsTop));
    expect(controller.offset, 300);
    expect(_lastRegions(), <int, Set<Rect>>{2: <Rect>{}});

    // Likewise, a SliverMainAxisGroup does not paint the slivers in it that
    // are not visible.
    await tester.pumpWidget(build(grouped: true));
    expect(controller.offset, 300);
    expect(find.byType(PlatformViewSurface, skipOffstage: false), findsNWidgets(2));
    expect(_lastRegions(), <int, Set<Rect>>{2: <Rect>{}});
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
    expect(_lastRegions(), <int, Set<Rect>>{1: <Rect>{}});

    // Item 0 scrolls out of view and is kept alive (laid out earlier, still
    // attached, but not painted); item 5 is now at the top of the viewport.
    controller.jumpTo(1000);
    await tester.pump();
    expect(find.byType(PlatformViewSurface, skipOffstage: false), findsNWidgets(2));
    expect(_lastRegions(), <int, Set<Rect>>{2: <Rect>{}});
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
      expect(_lastRegions(), <int, Set<Rect>>{1: <Rect>{}});

      // Row 0 scrolls out of view and is kept alive; row 5 (200 pixels tall) is
      // now at the top of the viewport.
      controller.jumpTo(1000);
      await tester.pump();
      expect(find.byType(PlatformViewSurface, skipOffstage: false), findsNWidgets(2));
      final Map<int, Set<Rect>> scrolledAwayRegions = _lastRegions();

      // Scroll row 0 back into view before asserting: unmounting a
      // two-dimensional viewport while it holds kept-alive children fails
      // framework assertions unrelated to hit-test regions.
      controller.jumpTo(0);
      await tester.pump();
      expect(scrolledAwayRegions, <int, Set<Rect>>{2: <Rect>{}});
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
                _positioned(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
                _opaqueTarget(const Rect.fromLTWH(10, 20, 100, 50)),
              ],
            );
          },
        ),
      ),
    );
    expect(_lastRegions(), <int, Set<Rect>>{
      1: <Rect>{const Rect.fromLTWH(10, 20, 100, 50)},
    });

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
                  _positioned(const Rect.fromLTWH(100, 100, 200, 200), _platformView(2)),
                  _opaqueTarget(const Rect.fromLTWH(150, 150, 40, 40)),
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
    expect(_lastRegions(), <int, Set<Rect>>{
      2: <Rect>{const Rect.fromLTWH(150, 150, 40, 40)},
    });
  });

  testWidgets('an OverlayPortal child is painted after its whole overlay entry and under later '
      'entries, and stops claiming once hidden', (WidgetTester tester) async {
    configureTestView(tester);
    const portalChild = Rect.fromLTWH(10, 20, 100, 50);

    final controller = OverlayPortalController()..show();
    final firstEntry = OverlayEntry(
      builder: (BuildContext context) => Stack(
        children: <Widget>[
          Positioned.fill(child: _platformView(1)),
          OverlayPortal(
            controller: controller,
            overlayChildBuilder: (BuildContext context) => _opaqueTarget(portalChild),
          ),
          _positioned(const Rect.fromLTWH(0, 0, 400, 300), _platformView(2)),
        ],
      ),
    );
    final secondEntry = OverlayEntry(
      builder: (BuildContext context) =>
          _positioned(const Rect.fromLTWH(0, 0, 50, 300), _platformView(3)),
    );
    addTearDown(() {
      firstEntry
        ..remove()
        ..dispose();
      secondEntry
        ..remove()
        ..dispose();
    });

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Overlay(
          initialEntries: <OverlayEntry>[
            // The OverlayPortal comes before platform view 2 in this entry, but
            // its overlay child is painted after the whole entry.
            firstEntry,
            // Platform view 3, in the next entry, is painted over the overlay
            // child, so the overlay child claims nothing in its group.
            secondEntry,
          ],
        ),
      ),
    );
    expect(_lastRegions().keys, <int>[1, 2, 3]);
    expect(_lastRegions(), <int, Set<Rect>>{
      1: <Rect>{},
      2: <Rect>{portalChild},
      3: <Rect>{},
    });

    controller.hide();
    await tester.pump();
    expect(_lastRegions().keys, <int>[1, 2, 3]);
    expect(_lastRegions(), <int, Set<Rect>>{1: <Rect>{}, 2: <Rect>{}, 3: <Rect>{}});

    controller.show();
    await tester.pump();
    expect(_lastRegions().keys, <int>[1, 2, 3]);
    expect(_lastRegions(), <int, Set<Rect>>{
      1: <Rect>{},
      2: <Rect>{portalChild},
      3: <Rect>{},
    });
  });

  testWidgets(
    'unlinked CompositedTransformFollower contributes nothing unless showWhenUnlinked is true',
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
              _positioned(const Rect.fromLTWH(0, 0, 400, 400), _platformView(1)),
              if (targetLeft != null)
                _positioned(
                  Rect.fromLTWH(targetLeft, 50, 60, 30),
                  Offstage(
                    offstage: targetOffstage,
                    child: CompositedTransformTarget(link: link, child: const SizedBox.expand()),
                  ),
                ),
              _positioned(
                const Rect.fromLTWH(0, 0, 100, 50),
                CompositedTransformFollower(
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

      const linkedRect = Rect.fromLTWH(20, 80, 100, 50);
      await tester.pumpWidget(build(targetLeft: 20));
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{linkedRect},
      });

      // Unlinked with showWhenUnlinked false, the follower is neither painted
      // nor hit tested, until it is linked again.
      await tester.pumpWidget(build(targetLeft: null));
      expect(_lastRegions(), <int, Set<Rect>>{1: <Rect>{}});
      await tester.pumpWidget(build(targetLeft: 20));
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{linkedRect},
      });

      // An offstage target is laid out but not painted, so it does not link
      // the follower.
      await tester.pumpWidget(build(targetLeft: 20, targetOffstage: true));
      expect(_lastRegions(), <int, Set<Rect>>{1: <Rect>{}});

      // While linked, showWhenUnlinked makes no difference.
      await tester.pumpWidget(build(targetLeft: 20, showWhenUnlinked: true));
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{linkedRect},
      });
      // Shown when unlinked, the follower is painted and hit tested where it
      // is laid out, without its offset, once its target goes away.
      await tester.pumpWidget(build(targetLeft: null, showWhenUnlinked: true));
      expect(tester.getRect(find.byType(ColoredBox)), const Rect.fromLTWH(0, 0, 100, 50));
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{const Rect.fromLTWH(0, 0, 100, 50)},
      });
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
      const header = Rect.fromLTWH(0, 0, 800, 100);
      await tester.pumpWidget(build(SliverPaintOrder.lastIsTop));
      expect(tester.getRect(find.byType(ColoredBox)), header);
      expect(_lastRegions().keys, <int>[1, 2, 3]);
      expect(_lastRegions(), <int, Set<Rect>>{1: <Rect>{}, 2: <Rect>{}, 3: <Rect>{}});

      // With the first sliver on top (the default), the pinned header is painted
      // over every list item; its rect lands in the group of the last platform
      // view painted before it.
      await tester.pumpWidget(build(SliverPaintOrder.firstIsTop));
      expect(_lastRegions().keys, <int>[1, 2, 3]);
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{},
        2: <Rect>{},
        3: <Rect>{header},
      });

      // A SliverMainAxisGroup paints its first sliver on top whatever the
      // viewport's paint order, so the header in it claims over the list.
      await tester.pumpWidget(build(SliverPaintOrder.lastIsTop, grouped: true));
      expect(tester.getRect(find.byType(ColoredBox)), header);
      expect(_lastRegions().keys, <int>[1, 2, 3]);
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{},
        2: <Rect>{},
        3: <Rect>{header},
      });
    },
  );

  group('sliver wrappers over platform views', () {
    const above = Rect.fromLTWH(0, 10, 800, 100);
    const below = Rect.fromLTWH(0, 310, 800, 100);
    const overlay = Rect.fromLTWH(10, 150, 50, 50);

    // Platform view 1 fills the view. Over it, a viewport shows [wrap] applied
    // to a sliver holding a hit target at [above], platform view 2 in the 200
    // pixels below it and a hit target at [below]. Last, a hit target at
    // [overlay] sits over both platform views.
    //
    // The sliver is padded so that the viewport still paints, and so visits,
    // the wrapper even when [wrap] gives the sliver no extent.
    Widget build(Widget Function(Widget sliver) wrap) {
      return _stackOverPlatformView(fill: true, <Widget>[
        _sliverOverlay(<Widget>[
          SliverPadding(
            padding: const EdgeInsets.only(top: 10),
            sliver: wrap(
              SliverToBoxAdapter(
                child: Column(
                  children: <Widget>[
                    const SizedBox(height: 100, child: Listener(behavior: HitTestBehavior.opaque)),
                    SizedBox(height: 200, child: _platformView(2)),
                    const SizedBox(height: 100, child: Listener(behavior: HitTestBehavior.opaque)),
                  ],
                ),
              ),
            ),
          ),
        ]),
        _opaqueTarget(overlay),
      ]);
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

    testWidgets(
      'unpainted SliverVisibility subtrees with maintainSize start no platform-view groups '
      'until visible',
      (WidgetTester tester) async {
        enablePass(tester);
        await _expectMaintainSizeVisibilityLifecycle(
          tester,
          finder: find.byType(SliverVisibility),
          above: above,
          below: below,
          overlay: overlay,
          buildWidget: ({required bool visible, required bool maintain}) => build(
            (Widget sliver) => maintain
                ? SliverVisibility.maintain(visible: visible, sliver: sliver)
                : SliverVisibility(
                    visible: visible,
                    maintainSize: true,
                    maintainAnimation: true,
                    maintainState: true,
                    sliver: sliver,
                  ),
          ),
        );
      },
    );
  });

  testWidgets('platform views laid out in the cache extent of a reversed list start no group', (
    WidgetTester tester,
  ) async {
    configureTestView(tester);

    final controller = ScrollController(initialScrollOffset: 100);
    addTearDown(controller.dispose);
    const target = Rect.fromLTWH(10, 20, 100, 50);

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
            _opaqueTarget(target),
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
    expect(_lastRegions().keys, <int>[1, 2, 3, 4]);
    expect(_lastRegions(), <int, Set<Rect>>{
      1: <Rect>{},
      2: <Rect>{},
      3: <Rect>{},
      4: <Rect>{target},
    });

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
    expect(_lastRegions().keys, <int>[2, 3, 4, 5]);
    expect(_lastRegions(), <int, Set<Rect>>{
      2: <Rect>{},
      3: <Rect>{},
      4: <Rect>{},
      5: <Rect>{target},
    });
  });

  testWidgets('platform view overflowing an unclipped viewport is covered beyond its bounds', (
    WidgetTester tester,
  ) async {
    configureTestView(tester);

    final controller = ScrollController(initialScrollOffset: 50);
    addTearDown(controller.dispose);
    const target = Rect.fromLTWH(10, 55, 100, 40);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Stack(
          children: <Widget>[
            _positioned(
              const Rect.fromLTWH(0, 100, 400, 300),
              CustomScrollView(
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
            _opaqueTarget(target),
          ],
        ),
      ),
    );

    expect(tester.getRect(find.byType(PlatformViewSurface)), const Rect.fromLTWH(0, 50, 400, 200));
    expect(_lastRegions(), <int, Set<Rect>>{
      1: <Rect>{target},
    });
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
      expect(_lastRegions(), <int, Set<Rect>>{1: <Rect>{}});
    },
  );

  testWidgets(
    'unpainted Opacity, FadeTransition, SliverOpacity, and SliverFadeTransition subtrees claim '
    'regions over earlier platform views without starting platform-view groups',
    (WidgetTester tester) async {
      enablePass(tester);
      const opacityClaim = Rect.fromLTWH(10, 10, 60, 30);
      const fadeClaim = Rect.fromLTWH(20, 50, 60, 30);
      const subAlphaFadeClaim = Rect.fromLTWH(20, 90, 60, 30);
      const sliverClaim = Rect.fromLTWH(0, 100, 800, 40);
      const sliverFadeClaim = Rect.fromLTWH(0, 240, 800, 40);
      final subAlphaNotifier = ValueNotifier<double>(0.4 / 255);
      addTearDown(subAlphaNotifier.dispose);
      final subAlphaOpacity = Animation<double>.fromValueListenable(subAlphaNotifier);

      await tester.pumpWidget(
        _stackOverPlatformView(fill: true, <Widget>[
          // Platform views inside unpainted zero-opacity and sub-alpha
          // wrappers start no groups, while hit-testable targets inside
          // them still claim over platform view 1.
          _positioned(
            const Rect.fromLTWH(100, 100, 100, 100),
            Opacity(opacity: 0.0, child: _platformView(2)),
          ),
          _positioned(
            opacityClaim,
            const Opacity(opacity: 0.0, child: Listener(behavior: HitTestBehavior.opaque)),
          ),
          _positioned(
            const Rect.fromLTWH(220, 100, 100, 100),
            FadeTransition(
              opacity: const AlwaysStoppedAnimation<double>(0.0),
              child: _platformView(3),
            ),
          ),
          _positioned(
            fadeClaim,
            const FadeTransition(
              opacity: AlwaysStoppedAnimation<double>(0.0),
              child: Listener(behavior: HitTestBehavior.opaque),
            ),
          ),
          _positioned(
            const Rect.fromLTWH(340, 100, 100, 100),
            FadeTransition(opacity: subAlphaOpacity, child: _platformView(5)),
          ),
          _positioned(
            subAlphaFadeClaim,
            FadeTransition(
              opacity: subAlphaOpacity,
              child: const Listener(behavior: HitTestBehavior.opaque),
            ),
          ),
          _sliverOverlay(<Widget>[
            SliverOpacity(opacity: 0.0, sliver: _sliverPvAndTarget(4)),
            SliverFadeTransition(opacity: subAlphaOpacity, sliver: _sliverPvAndTarget(6)),
          ]),
        ]),
      );

      expect(find.byType(PlatformViewSurface, skipOffstage: false), findsNWidgets(6));
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{opacityClaim, fadeClaim, subAlphaFadeClaim, sliverClaim, sliverFadeClaim},
      });

      // Raising the animated opacity to 1 / 255 (alpha == 1) starts groups for
      // PV 5 and PV 6; under CustomScrollView's default firstIsTop paint order,
      // SliverFadeTransition (PV 6) paints before SliverOpacity (sliverClaim).
      subAlphaNotifier.value = 1 / 255;
      await tester.pump();
      expect(_lastRegions().keys, <int>[1, 5, 6]);
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{opacityClaim, fadeClaim},
        5: <Rect>{subAlphaFadeClaim},
        6: <Rect>{sliverFadeClaim, sliverClaim},
      });
    },
  );

  testWidgets(
    'unpainted Visibility subtrees with maintainSize start no platform-view groups until visible',
    (WidgetTester tester) async {
      enablePass(tester);
      const above = Rect.fromLTWH(10, 10, 60, 30);
      const below = Rect.fromLTWH(120, 120, 60, 30);
      const overlay = Rect.fromLTWH(150, 150, 50, 50);

      Widget build(Widget Function(Widget child) wrap) {
        return _stackOverPlatformView(fill: true, <Widget>[
          Positioned.fill(
            child: wrap(
              Stack(
                children: <Widget>[
                  _opaqueTarget(above),
                  _positioned(const Rect.fromLTWH(100, 100, 200, 200), _platformView(2)),
                  _opaqueTarget(below),
                ],
              ),
            ),
          ),
          _opaqueTarget(overlay),
        ]);
      }

      await _expectMaintainSizeVisibilityLifecycle(
        tester,
        finder: find.byType(Visibility),
        above: above,
        below: below,
        overlay: overlay,
        buildWidget: ({required bool visible, required bool maintain}) => build(
          (Widget child) => maintain
              ? Visibility.maintain(visible: visible, child: child)
              : Visibility(
                  visible: visible,
                  maintainSize: true,
                  maintainAnimation: true,
                  maintainState: true,
                  child: child,
                ),
        ),
      );
    },
  );

  testWidgets(
    'nested painted Visibility and SliverVisibility inside unpainted ancestors stay unpainted',
    (WidgetTester tester) async {
      enablePass(tester);
      const visibilityClaim = Rect.fromLTWH(10, 10, 60, 30);
      const fadeClaim = Rect.fromLTWH(80, 10, 60, 30);
      const sliverVisibilityClaim = Rect.fromLTWH(0, 100, 800, 40);
      const sliverFadeClaim = Rect.fromLTWH(0, 240, 800, 40);
      final subAlphaNotifier = ValueNotifier<double>(0.4 / 255);
      addTearDown(subAlphaNotifier.dispose);
      final subAlphaOpacity = Animation<double>.fromValueListenable(subAlphaNotifier);

      Widget build({
        required bool outerVisible,
        required bool innerVisible,
        bool outerMaintainInteractivity = true,
      }) {
        return _stackOverPlatformView(fill: true, <Widget>[
          Positioned.fill(
            child: Visibility(
              visible: outerVisible,
              maintainSize: true,
              maintainAnimation: true,
              maintainState: true,
              maintainInteractivity: outerMaintainInteractivity,
              child: Visibility.maintain(
                visible: innerVisible,
                child: Stack(
                  children: <Widget>[
                    _positioned(const Rect.fromLTWH(10, 50, 80, 80), _platformView(2)),
                    _opaqueTarget(visibilityClaim),
                  ],
                ),
              ),
            ),
          ),
          Positioned.fill(
            child: FadeTransition(
              opacity: subAlphaOpacity,
              child: Visibility.maintain(
                visible: innerVisible,
                child: Stack(
                  children: <Widget>[
                    _positioned(const Rect.fromLTWH(120, 50, 80, 80), _platformView(3)),
                    _opaqueTarget(fadeClaim),
                  ],
                ),
              ),
            ),
          ),
          _sliverOverlay(<Widget>[
            SliverVisibility.maintain(
              visible: outerVisible,
              sliver: SliverVisibility.maintain(
                visible: innerVisible,
                sliver: _sliverPvAndTarget(4),
              ),
            ),
            SliverFadeTransition(
              opacity: subAlphaOpacity,
              sliver: SliverVisibility.maintain(
                visible: innerVisible,
                sliver: _sliverPvAndTarget(5),
              ),
            ),
          ]),
        ]);
      }

      // Outer unpainted wrappers keep inner visible: true subtrees unpainted:
      // PVs 2..5 start no groups, while interactive targets still claim on PV 1.
      await tester.pumpWidget(build(outerVisible: false, innerVisible: true));
      expect(find.byType(PlatformViewSurface, skipOffstage: false), findsNWidgets(5));
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{visibilityClaim, fadeClaim, sliverVisibilityClaim, sliverFadeClaim},
      });

      // Outer Visibility with maintainInteractivity: false suppresses both PV 2
      // and visibilityClaim even though inner Visibility.maintain is visible.
      await tester.pumpWidget(
        build(outerVisible: false, innerVisible: true, outerMaintainInteractivity: false),
      );
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{fadeClaim, sliverVisibilityClaim, sliverFadeClaim},
      });

      // Making outer wrappers painted while inner stays visible brings PVs 2..5
      // online (under firstIsTop, PV 5 paints before PV 4).
      subAlphaNotifier.value = 0.5 / 255;
      await tester.pumpWidget(build(outerVisible: true, innerVisible: true));
      expect(_lastRegions().keys, <int>[1, 2, 3, 5, 4]);
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{},
        2: <Rect>{visibilityClaim},
        3: <Rect>{fadeClaim},
        5: <Rect>{sliverFadeClaim},
        4: <Rect>{sliverVisibilityClaim},
      });

      // Hiding the inner Visibility.maintain wrappers drops PVs 2..5 again
      // while outer wrappers stay painted, keeping claims on PV 1.
      await tester.pumpWidget(build(outerVisible: true, innerVisible: false));
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{visibilityClaim, fadeClaim, sliverVisibilityClaim, sliverFadeClaim},
      });
    },
  );

  testWidgets('paintsChild asserts its argument is a child, and visibility and sub-alpha opacity '
      'toggles schedule frames without semantics', (WidgetTester tester) async {
    enablePass(tester);
    final subAlphaNotifier = ValueNotifier<double>(0.4 / 255);
    addTearDown(subAlphaNotifier.dispose);
    final subAlphaOpacity = Animation<double>.fromValueListenable(subAlphaNotifier);

    final unrelatedBox = RenderConstrainedBox(additionalConstraints: const BoxConstraints());
    final unrelatedSliver = RenderSliverToBoxAdapter();
    addTearDown(unrelatedBox.dispose);
    addTearDown(unrelatedSliver.dispose);

    Widget build({required bool boxVisible, required bool sliverVisible}) {
      return Directionality(
        textDirection: TextDirection.ltr,
        child: Stack(
          children: <Widget>[
            _positioned(
              const Rect.fromLTWH(0, 0, 100, 100),
              Visibility.maintain(visible: boxVisible, child: _platformView(1)),
            ),
            _positioned(
              const Rect.fromLTWH(120, 0, 100, 100),
              FadeTransition(opacity: subAlphaOpacity, child: _platformView(3)),
            ),
            Positioned.fill(
              child: CustomScrollView(
                hitTestBehavior: HitTestBehavior.deferToChild,
                slivers: <Widget>[
                  SliverVisibility.maintain(
                    visible: sliverVisible,
                    sliver: SliverToBoxAdapter(
                      child: SizedBox(height: 100, child: _platformView(2)),
                    ),
                  ),
                  SliverFadeTransition(
                    opacity: subAlphaOpacity,
                    sliver: SliverToBoxAdapter(
                      child: SizedBox(height: 100, child: _platformView(4)),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    // All attached platform views are unpainted, so the cached payload is null.
    await tester.pumpWidget(build(boxVisible: false, sliverVisible: false));
    expect(tester.binding.semanticsEnabled, isFalse);
    expect(find.byType(PlatformViewSurface, skipOffstage: false), findsNWidgets(4));
    expect(_lastPayload(), isNull);

    // paintsChild asserts in debug mode that its argument is a direct child.
    expect(
      () => tester.renderObject(find.byType(Visibility)).paintsChild(unrelatedBox),
      throwsAssertionError,
    );
    expect(
      () => tester.renderObject(find.byType(FadeTransition)).paintsChild(unrelatedBox),
      throwsAssertionError,
    );
    expect(
      () => tester.renderObject(find.byType(SliverVisibility)).paintsChild(unrelatedSliver),
      throwsAssertionError,
    );
    expect(
      () => tester.renderObject(find.byType(SliverFadeTransition)).paintsChild(unrelatedSliver),
      throwsAssertionError,
    );

    // Toggling Visibility and SliverVisibility without semantics updates and
    // clears regions back to null.
    await tester.pumpWidget(build(boxVisible: true, sliverVisible: false));
    expect(_lastRegions().keys, <int>[1]);
    await tester.pumpWidget(build(boxVisible: false, sliverVisible: true));
    expect(_lastRegions().keys, <int>[2]);
    await tester.pumpWidget(build(boxVisible: false, sliverVisible: false));
    expect(_lastPayload(), isNull);
    expect(tester.binding.hasScheduledFrame, isFalse);

    // Driving animated opacity directly across 0.5 / 255 without semantics
    // schedules a frame and updates / clears regions.
    subAlphaNotifier.value = 0.5 / 255;
    expect(tester.binding.hasScheduledFrame, isTrue);
    await tester.pump();
    expect(_lastRegions().keys, <int>[3, 4]);

    expect(tester.binding.hasScheduledFrame, isFalse);
    subAlphaNotifier.value = 0.49 / 255;
    expect(tester.binding.hasScheduledFrame, isTrue);
    await tester.pump();
    expect(_lastPayload(), isNull);
  }, semanticsEnabled: false);

  testWidgets(
    'directly toggling a RenderSliverIgnorePointer schedules a frame that updates the regions',
    (WidgetTester tester) async {
      enablePass(tester);
      const sliverButton = Rect.fromLTWH(0, 0, 800, 60);

      await tester.pumpWidget(
        _stackOverPlatformView(fill: true, <Widget>[
          _sliverOverlay(const <Widget>[
            SliverIgnorePointer(
              sliver: SliverToBoxAdapter(
                child: SizedBox(height: 60, child: Listener(behavior: HitTestBehavior.opaque)),
              ),
            ),
          ]),
        ]),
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

  testWidgets('CustomPaint and MouseRegion claim according to painter hitTest and opaque', (
    WidgetTester tester,
  ) async {
    enablePass(tester);

    const rect = Rect.fromLTWH(10, 20, 100, 50);
    for (final (desc, painter, fg, claims) in const [
      ('painter hit', _HitTestPainter(true), null, true),
      ('painter miss', _HitTestPainter(false), null, false),
      ('painter default', _HitTestPainter(null), null, true),
      ('foreground hit', null, _HitTestPainter(true), true),
      ('foreground miss', null, _HitTestPainter(false), false),
      ('foreground default', null, _HitTestPainter(null), false),
    ]) {
      await tester.pumpWidget(
        _stackOverPlatformView(<Widget>[
          _positioned(rect, CustomPaint(painter: painter, foregroundPainter: fg)),
        ]),
      );
      expect(_lastRegions(), <int, Set<Rect>>{
        1: claims ? <Rect>{rect} : <Rect>{},
      }, reason: desc);
    }

    // foregroundPainter claims post-order on a child platform view, while
    // MouseRegion(opaque: false) claims nothing itself (its child still claims).
    const childTarget = Rect.fromLTWH(210, 30, 40, 20);
    const mouseRect = Rect.fromLTWH(200, 20, 100, 60);
    await tester.pumpWidget(
      _stackOverPlatformView(<Widget>[
        _positioned(
          rect,
          CustomPaint(
            painter: const _HitTestPainter(true),
            foregroundPainter: const _HitTestPainter(true),
            child: _platformView(2),
          ),
        ),
        _positioned(
          mouseRect,
          MouseRegion(
            opaque: false,
            child: Stack(children: <Widget>[_opaqueTarget(const Rect.fromLTWH(10, 10, 40, 20))]),
          ),
        ),
      ]),
    );
    expect(_lastRegions(), <int, Set<Rect>>{
      1: <Rect>{rect},
      2: <Rect>{rect, childTarget},
    });
  });

  testWidgets(
    'multi-view ViewCollection delivers separate Scene payloads per view, updates per-view DPR, moves platform view between views, and clears payload on view removal',
    (WidgetTester tester) async {
      configureTestView(tester);

      final recorder = _SceneHitTestRegionsRecorder();
      final view1 = _RecordingFakeView(tester.view, recorder: recorder);
      final view2 = _RecordingFakeView(tester.view, viewId: 101, recorder: recorder);

      Widget buildView1({bool includePv2 = false}) {
        return _multiViewStack(
          view: view1,
          children: <Widget>[
            _positionedPlatformView(_platformView(1)),
            _opaqueTarget(const Rect.fromLTWH(10, 20, 50, 60)),
            if (includePv2) ...<Widget>[
              _positionedPlatformView(_platformView(2)),
              _opaqueTarget(const Rect.fromLTWH(30, 40, 70, 80)),
            ],
          ],
        );
      }

      Widget buildView2({
        required bool withPlatformView,
        bool withTransparentPlatformView = false,
      }) {
        return _multiViewStack(
          view: view2,
          children: <Widget>[
            if (withTransparentPlatformView)
              _positionedPlatformView(
                _platformView(3, hitTestBehavior: PlatformViewHitTestBehavior.transparent),
              ),
            if (withPlatformView) _positionedPlatformView(_platformView(2)),
            _opaqueTarget(const Rect.fromLTWH(30, 40, 70, 80)),
          ],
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
      final secondView = _RecordingFakeView(tester.view, recorder: recorder);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ViewAnchor(
            view: _multiViewStack(
              view: secondView,
              children: <Widget>[
                _positionedPlatformView(_platformView(2)),
                _opaqueTarget(const Rect.fromLTWH(30, 40, 70, 80)),
              ],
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
      final firstView = _RecordingFakeView(tester.view, recorder: recorder);
      final secondView = _RecordingFakeView(tester.view, viewId: 101, recorder: recorder);
      final thirdView = _RecordingFakeView(tester.view, viewId: 102, recorder: recorder);

      await tester.pumpWidget(
        wrapWithView: false,
        ViewCollection(
          views: <Widget>[
            _multiViewStack(
              view: firstView,
              children: <Widget>[
                _positionedPlatformView(_platformView(1)),
                _opaqueTarget(const Rect.fromLTWH(10, 20, 50, 60)),
              ],
            ),
            _multiViewStack(
              view: secondView,
              children: <Widget>[
                _positionedPlatformView(_platformView(2)),
                _opaqueTarget(const Rect.fromLTWH(30, 40, 70, 80)),
              ],
              viewAnchorChild: _multiViewStack(
                view: thirdView,
                children: <Widget>[
                  _positionedPlatformView(_platformView(3)),
                  _opaqueTarget(const Rect.fromLTWH(5, 15, 25, 35)),
                ],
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
      final firstView = _RecordingFakeView(tester.view, recorder: recorder);
      final secondView = _RecordingFakeView(tester.view, viewId: 101, recorder: recorder);
      final GlobalKey pvKey = GlobalKey();
      final Widget keyedPv = KeyedSubtree(key: pvKey, child: _platformView(1));

      Widget buildTrees({required bool pvInSecondView}) {
        return ViewCollection(
          views: <Widget>[
            _multiViewStack(
              view: firstView,
              children: <Widget>[
                if (!pvInSecondView) _positionedPlatformView(keyedPv),
                _opaqueTarget(const Rect.fromLTWH(10, 20, 50, 60)),
              ],
            ),
            _multiViewStack(
              view: secondView,
              children: <Widget>[
                if (pvInSecondView) _positionedPlatformView(keyedPv),
                _opaqueTarget(const Rect.fromLTWH(30, 40, 70, 80)),
              ],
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
    'reparenting or removing a platform view within a view updates regions and skips the vacated pre-platform-view branch',
    (WidgetTester tester) async {
      _enableHitTestRegionsPass(tester);

      final GlobalKey pvKey = GlobalKey();
      final GlobalKey firstCounterKey = GlobalKey();
      const firstButton = Rect.fromLTWH(20, 30, 80, 40);
      const secondButton = Rect.fromLTWH(320, 40, 80, 40);
      final Widget keyedPv = KeyedSubtree(key: pvKey, child: _platformView(1));

      Widget buildTree({required bool inFirstBranch, bool includeSecondView = false}) {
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
                    if (!inFirstBranch && !includeSecondView)
                      Positioned(left: 0, top: 0, width: 300, height: 300, child: keyedPv),
                    if (includeSecondView)
                      Positioned(left: 0, top: 0, width: 300, height: 300, child: _platformView(2)),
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

      // Frame 4: mount PV1 in the first branch alongside PV2 in the second branch.
      firstCounter.visitChildrenCount = 0;
      await tester.pumpWidget(buildTree(inFirstBranch: true, includeSecondView: true));
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{firstButton},
        2: <Rect>{secondButton},
      });
      expect(firstCounter.visitChildrenCount, 1);

      // Frame 5: remove PV1 while PV2 stays mounted; the vacated first branch is
      // skipped again and regions reflect only PV2.
      firstCounter.visitChildrenCount = 0;
      await tester.pumpWidget(buildTree(inFirstBranch: false, includeSecondView: true));
      expect(_lastRegions(), <int, Set<Rect>>{
        2: <Rect>{secondButton},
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
      _enableHitTestRegionsPass(tester);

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
    },
  );

  testWidgets('platform view scrolled out of a SingleChildScrollView emits no group', (
    WidgetTester tester,
  ) async {
    enablePass(tester);
    const overlay = Rect.fromLTWH(20, 20, 80, 40);
    final controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Stack(
          children: <Widget>[
            _positionedScrolledPlatformView(
              rect: const Rect.fromLTWH(0, 0, 400, 200),
              viewId: 1,
              controller: controller,
            ),
            _opaqueTarget(overlay),
          ],
        ),
      ),
    );

    expect(_lastRegions(), <int, Set<Rect>>{
      1: <Rect>{overlay},
    });

    // Scroll PV1 completely above the viewport's paint clip while keeping the
    // SingleChildScrollView child mounted and visited.
    controller.jumpTo(250);
    await tester.pump();
    expect(find.byType(PlatformViewSurface), findsOneWidget);
    expect(_lastPayload(), isNull);
    expect(
      computeHitTestRegions(RendererBinding.instance.renderViews.single, enableEarlyStop: false),
      isNull,
    );

    // Scrolling back into the viewport restores PV1's group and claim.
    controller.jumpTo(0);
    await tester.pump();
    expect(_lastRegions(), <int, Set<Rect>>{
      1: <Rect>{overlay},
    });
  });

  testWidgets(
    'ModalBarrier covering a visible platform view prunes trailing content and skips clipped-out sibling platform views',
    (WidgetTester tester) async {
      enablePass(tester);
      const barrier = Rect.fromLTWH(0, 0, 800, 600);
      final GlobalKey trailingCounterKey = GlobalKey();
      final controller = ScrollController(initialScrollOffset: 250);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: <Widget>[
              _positionedClippedPlatformView(const Rect.fromLTWH(0, 0, 100, 100), 1),
              Positioned(left: 0, top: 0, width: 300, height: 300, child: _platformView(2)),
              const Positioned.fill(child: ModalBarrier(dismissible: false)),
              _positionedScrolledPlatformView(
                rect: const Rect.fromLTWH(400, 0, 200, 150),
                viewId: 3,
                controller: controller,
                spacerHeight: 400,
              ),
              Positioned(
                left: 50,
                top: 50,
                width: 100,
                height: 100,
                child: _VisitCounter(
                  key: trailingCounterKey,
                  child: const Listener(behavior: HitTestBehavior.opaque),
                ),
              ),
            ],
          ),
        ),
      );

      final _RenderVisitCounter trailingCounter = tester.renderObject<_RenderVisitCounter>(
        find.byKey(trailingCounterKey),
      );
      expect(_lastRegions(), <int, Set<Rect>>{
        2: <Rect>{barrier},
      });
      expect(trailingCounter.visitChildrenCount, 0);

      final Float64List? withoutEarlyStop = computeHitTestRegions(
        RendererBinding.instance.renderViews.single,
        enableEarlyStop: false,
      );
      expect(_lastPayload(), equals(withoutEarlyStop));
      expect(trailingCounter.visitChildrenCount, 1);
    },
  );

  testWidgets(
    'platform view clip transitions from clipped-out to visible to clipped-out and unmount clear cached regions',
    (WidgetTester tester) async {
      enablePass(tester);
      final attachedPayloads = <Float64List?>[];
      debugAttachHitTestRegionsToSceneOverride = (ui.Scene scene, Float64List? regions) {
        attachedPayloads.add(regions);
      };
      addTearDown(() => debugAttachHitTestRegionsToSceneOverride = null);

      const overlay1 = Rect.fromLTWH(20, 20, 40, 40);
      const overlay2 = Rect.fromLTWH(320, 20, 40, 40);
      const unclippedOverlay = Rect.fromLTWH(210, 210, 50, 50);

      Widget buildTree({
        required bool withPersistentPv1,
        required bool mounted,
        required Offset offset,
      }) {
        return Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: <Widget>[
              if (withPersistentPv1) ...<Widget>[
                Positioned(left: 0, top: 0, width: 100, height: 100, child: _platformView(1)),
                _opaqueTarget(overlay1),
              ],
              if (mounted)
                _positionedClippedPlatformView(
                  withPersistentPv1
                      ? const Rect.fromLTWH(300, 0, 100, 100)
                      : const Rect.fromLTWH(0, 0, 100, 100),
                  withPersistentPv1 ? 2 : 1,
                  offset: offset,
                ),
              _opaqueTarget(withPersistentPv1 ? overlay2 : overlay1),
              if (!withPersistentPv1) _opaqueTarget(unclippedOverlay),
            ],
          ),
        );
      }

      Future<void> pumpAndCapture(Widget widget) async {
        attachedPayloads.clear();
        await tester.pumpWidget(widget);
      }

      // 1. Starts clipped out: attached, but emits and attaches null.
      await pumpAndCapture(
        buildTree(withPersistentPv1: false, mounted: true, offset: const Offset(200, 200)),
      );
      final PipelineOwner viewOwner = RendererBinding.instance.renderViews.single.owner!;
      expect(attachedPlatformViewsFor(viewOwner), hasLength(1));
      expect(_lastPayload(), isNull);
      expect(attachedPayloads, <Float64List?>[null]);

      // 2. Transitions clipped-out -> visible: emits group 1 with overlay1.
      await pumpAndCapture(buildTree(withPersistentPv1: false, mounted: true, offset: Offset.zero));
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{overlay1},
      });
      expect(attachedPayloads, <Float64List?>[_lastPayload()]);

      // 3. Transitions visible -> clipped-out: clears cache and attaches null.
      await pumpAndCapture(
        buildTree(withPersistentPv1: false, mounted: true, offset: const Offset(200, 200)),
      );
      expect(attachedPlatformViewsFor(viewOwner), hasLength(1));
      expect(_lastPayload(), isNull);
      expect(attachedPayloads, <Float64List?>[null]);

      // 4. Unmounts while clipped out: unregisters cleanly with no stale cache.
      await pumpAndCapture(
        buildTree(withPersistentPv1: false, mounted: false, offset: const Offset(200, 200)),
      );
      expect(attachedPlatformViewsFor(viewOwner), isEmpty);
      expect(_lastPayload(), isNull);
      expect(attachedPayloads, <Float64List?>[null]);

      // Repeat with a persistent visible PV1 alongside a toggling PV2 so group
      // and debug-verifier pairing stays synchronized across all transitions.
      await pumpAndCapture(
        buildTree(withPersistentPv1: true, mounted: true, offset: const Offset(200, 200)),
      );
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{overlay1},
      });

      await pumpAndCapture(buildTree(withPersistentPv1: true, mounted: true, offset: Offset.zero));
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{overlay1},
        2: <Rect>{overlay2},
      });

      await pumpAndCapture(
        buildTree(withPersistentPv1: true, mounted: true, offset: const Offset(200, 200)),
      );
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{overlay1},
      });

      await pumpAndCapture(
        buildTree(withPersistentPv1: true, mounted: false, offset: const Offset(200, 200)),
      );
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{overlay1},
      });
    },
  );

  testWidgets(
    'Transform.translate, view resize, and unmount clip platform views to RenderView physical bounds at 2.0 DPR',
    (WidgetTester tester) async {
      enablePass(tester);
      const inViewOverlay = Rect.fromLTWH(720, 520, 60, 40);
      const disjointOverlay = Rect.fromLTWH(20, 20, 80, 40);
      const partialResizeOverlay = Rect.fromLTWH(510, 120, 30, 30);
      const offScreenResizeOverlay = Rect.fromLTWH(560, 120, 30, 30);

      Widget buildTree(Offset offset, {bool mounted = true}) => Directionality(
        textDirection: TextDirection.ltr,
        child: Stack(
          clipBehavior: Clip.none,
          children: <Widget>[
            if (mounted)
              _positionedTranslatedPlatformView(const Rect.fromLTWH(0, 0, 200, 200), 1, offset),
            _opaqueTarget(inViewOverlay),
            _opaqueTarget(disjointOverlay),
            _opaqueTarget(partialResizeOverlay),
            _opaqueTarget(offScreenResizeOverlay),
          ],
        ),
      );

      // Completely outside the right edge of the 800x600 view (1600x1200 physical).
      await tester.pumpWidget(buildTree(const Offset(900, 0)));
      final RenderView renderView = RendererBinding.instance.renderViews.single;
      expect(attachedPlatformViewsFor(renderView.owner!), hasLength(1));
      expect(_lastPayload(), isNull);
      _expectLastPayloadByteIdenticalParity(renderView, reason: 'off-screen right');

      // Partially outside the bottom-right corner at logical (700, 500)-(900, 700)
      // -> physical (1400, 1000)-(1800, 1400), clipped to (1400, 1000)-(1600, 1200).
      await tester.pumpWidget(buildTree(const Offset(700, 500)));
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{inViewOverlay},
      });
      expect(_lastPayload(), Float64List.fromList(<double>[1, 1, 1440, 1040, 1560, 1120]));
      _expectLastPayloadByteIdenticalParity(renderView, reason: 'partially off-screen');

      // Translating completely off the left edge clears cached regions back to null.
      await tester.pumpWidget(buildTree(const Offset(-250, 0)));
      expect(attachedPlatformViewsFor(renderView.owner!), hasLength(1));
      expect(_lastPayload(), isNull);
      _expectLastPayloadByteIdenticalParity(renderView, reason: 'off-screen left');

      // Resizing the FlutterView clips the PV to partial (550x600) then off-screen (400x600).
      await tester.pumpWidget(buildTree(const Offset(500, 100)));
      tester.view.physicalSize = const Size(550, 600) * _devicePixelRatio;
      await tester.pump();
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{partialResizeOverlay},
      });
      _expectLastPayloadByteIdenticalParity(renderView, reason: 'partial resize');

      tester.view.physicalSize = const Size(400, 600) * _devicePixelRatio;
      await tester.pump();
      expect(attachedPlatformViewsFor(renderView.owner!), hasLength(1));
      expect(_lastPayload(), isNull);
      _expectLastPayloadByteIdenticalParity(renderView, reason: 'off-screen resize');

      // Unmounting while off-screen unregisters the PV cleanly.
      await tester.pumpWidget(buildTree(const Offset(500, 100), mounted: false));
      expect(attachedPlatformViewsFor(renderView.owner!), isEmpty);
      expect(_lastPayload(), isNull);
    },
  );

  testWidgets(
    'ModalBarrier triggers early coverage for partially off-screen platform views with off-screen sibling platform views',
    (WidgetTester tester) async {
      enablePass(tester);
      const barrier = Rect.fromLTWH(0, 0, 800, 600);
      final GlobalKey afterBarrierCounterKey = GlobalKey();
      final GlobalKey afterOffScreenPvCounterKey = GlobalKey();

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            clipBehavior: Clip.none,
            children: <Widget>[
              _positionedTranslatedPlatformView(
                const Rect.fromLTWH(0, 0, 100, 100),
                1,
                const Offset(-200, 0),
              ),
              _positionedTranslatedPlatformView(
                const Rect.fromLTWH(0, 0, 200, 200),
                2,
                const Offset(700, 500),
              ),
              const Positioned.fill(child: ModalBarrier(dismissible: false)),
              Positioned.fromRect(
                rect: const Rect.fromLTWH(720, 520, 60, 40),
                child: _VisitCounter(
                  key: afterBarrierCounterKey,
                  child: const Listener(behavior: HitTestBehavior.opaque),
                ),
              ),
              _positionedTranslatedPlatformView(
                const Rect.fromLTWH(0, 0, 100, 100),
                3,
                const Offset(900, 0),
              ),
              Positioned.fromRect(
                rect: const Rect.fromLTWH(730, 530, 50, 40),
                child: _VisitCounter(
                  key: afterOffScreenPvCounterKey,
                  child: const Listener(behavior: HitTestBehavior.opaque),
                ),
              ),
            ],
          ),
        ),
      );

      final RenderView renderView = RendererBinding.instance.renderViews.single;
      final _RenderVisitCounter afterBarrierCounter = tester.renderObject<_RenderVisitCounter>(
        find.byKey(afterBarrierCounterKey),
      );
      final _RenderVisitCounter afterOffScreenPvCounter = tester.renderObject<_RenderVisitCounter>(
        find.byKey(afterOffScreenPvCounterKey),
      );

      expect(attachedPlatformViewsFor(renderView.owner!), hasLength(3));
      expect(_lastRegions(), <int, Set<Rect>>{
        2: <Rect>{barrier},
      });
      expect(afterBarrierCounter.visitChildrenCount, 0);
      expect(afterOffScreenPvCounter.visitChildrenCount, 0);

      _expectLastPayloadByteIdenticalParity(renderView);
      expect(afterBarrierCounter.visitChildrenCount, 1);
      expect(afterOffScreenPvCounter.visitChildrenCount, 1);
    },
  );

  testWidgets(
    'multi-widget top-bar plus body and Row split-pane layouts over a platform view trigger early exit',
    (WidgetTester tester) async {
      enablePass(tester);
      const pvRect = Rect.fromLTWH(0, 0, 400, 400);

      final cases =
          <({String description, Widget coverLayout, Rect trailingRect, Set<Rect> expectedRects})>[
            (
              description: 'Column top-bar + body',
              coverLayout: const Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  SizedBox(height: 100, child: ColoredBox(color: Color(0xFF112233))),
                  Expanded(child: Listener(behavior: HitTestBehavior.opaque)),
                ],
              ),
              trailingRect: const Rect.fromLTWH(50, 80, 100, 40),
              expectedRects: <Rect>{
                const Rect.fromLTWH(0, 0, 400, 100),
                const Rect.fromLTWH(0, 100, 400, 300),
              },
            ),
            (
              description: 'Row split-pane',
              coverLayout: const Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  SizedBox(width: 120, child: ColoredBox(color: Color(0xFF223344))),
                  Expanded(child: Listener(behavior: HitTestBehavior.opaque)),
                ],
              ),
              trailingRect: const Rect.fromLTWH(100, 150, 60, 60),
              expectedRects: <Rect>{
                const Rect.fromLTWH(0, 0, 120, 400),
                const Rect.fromLTWH(120, 0, 280, 400),
              },
            ),
          ];

      for (final testCase in cases) {
        final GlobalKey trailingKey = GlobalKey();
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Stack(
              children: <Widget>[
                Positioned.fromRect(rect: pvRect, child: _platformView(1)),
                Positioned.fromRect(rect: pvRect, child: testCase.coverLayout),
                Positioned.fromRect(
                  rect: testCase.trailingRect,
                  child: _VisitCounter(
                    key: trailingKey,
                    child: const Listener(behavior: HitTestBehavior.opaque),
                  ),
                ),
              ],
            ),
          ),
        );

        final RenderView renderView = RendererBinding.instance.renderViews.single;
        final _RenderVisitCounter trailingCounter = tester.renderObject<_RenderVisitCounter>(
          find.byKey(trailingKey),
        );
        expect(_lastRegions(), <int, Set<Rect>>{
          1: testCase.expectedRects,
        }, reason: testCase.description);
        expect(trailingCounter.visitChildrenCount, 0, reason: testCase.description);

        _expectLastPayloadByteIdenticalParity(renderView, reason: testCase.description);
        expect(trailingCounter.visitChildrenCount, 1, reason: testCase.description);
      }
    },
  );

  testWidgets(
    'showGeneralDialog ModalBarrier over a partially covered platform view subsumes earlier partial claims and preserves nested PV2',
    (WidgetTester tester) async {
      enablePass(tester);
      const pv1Rect = Rect.fromLTWH(0, 0, 500, 500);
      const topBar = Rect.fromLTWH(0, 0, 500, 100);
      const bottomButton = Rect.fromLTWH(40, 200, 80, 40);
      const barrier = Rect.fromLTWH(0, 0, 800, 600);
      const dialogButton = Rect.fromLTWH(120, 160, 50, 30);
      final GlobalKey topToolbarKey = GlobalKey();
      final GlobalKey prePv2Key = GlobalKey();
      final GlobalKey onlyOverPv1Key = GlobalKey();
      late BuildContext homeContext;

      await tester.pumpWidget(
        _app(
          Builder(
            builder: (BuildContext context) {
              homeContext = context;
              return Stack(
                children: <Widget>[
                  Positioned.fromRect(rect: pv1Rect, child: _platformView(1)),
                  Positioned.fromRect(
                    rect: topBar,
                    child: const ColoredBox(color: Color(0xFF112233)),
                  ),
                  _positionedClippedVisitCounter(
                    const Rect.fromLTWH(20, 10, 120, 60),
                    topToolbarKey,
                  ),
                  _opaqueTarget(bottomButton),
                ],
              );
            },
          ),
        ),
      );

      final RenderView renderView = RendererBinding.instance.renderViews.single;
      final _RenderVisitCounter topToolbarCounter = tester.renderObject<_RenderVisitCounter>(
        find.byKey(topToolbarKey),
      );
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{topBar, bottomButton},
      });
      expect(topToolbarCounter.visitChildrenCount, 0);
      _expectLastPayloadByteIdenticalParity(renderView, reason: 'before dialog');
      expect(topToolbarCounter.visitChildrenCount, 1);

      showGeneralDialog<void>(
        context: homeContext,
        barrierDismissible: true,
        barrierLabel: 'Dismiss',
        pageBuilder: (_, _, _) => Stack(
          children: <Widget>[
            Positioned.fromRect(
              rect: const Rect.fromLTWH(60, 60, 100, 60),
              child: _VisitCounter(
                key: prePv2Key,
                child: const ColoredBox(color: Color(0xFFFFFFFF)),
              ),
            ),
            Positioned.fromRect(
              rect: const Rect.fromLTWH(100, 140, 200, 200),
              child: _platformView(2),
            ),
            _opaqueTarget(dialogButton),
            _positionedClippedVisitCounter(const Rect.fromLTWH(350, 20, 40, 40), onlyOverPv1Key),
          ],
        ),
      );
      await tester.pumpAndSettle();

      final _RenderVisitCounter prePv2Counter = tester.renderObject<_RenderVisitCounter>(
        find.byKey(prePv2Key),
      );
      final _RenderVisitCounter onlyOverPv1Counter = tester.renderObject<_RenderVisitCounter>(
        find.byKey(onlyOverPv1Key),
      );
      topToolbarCounter.visitChildrenCount = 0;
      prePv2Counter.visitChildrenCount = 0;
      onlyOverPv1Counter.visitChildrenCount = 0;
      tester.binding.scheduleFrame();
      await tester.pump();

      expect(_lastRegions().keys, <int>[1, 2]);
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{barrier},
        2: <Rect>{dialogButton},
      });
      expect(topToolbarCounter.visitChildrenCount, 0);
      expect(prePv2Counter.visitChildrenCount, 0);
      expect(onlyOverPv1Counter.visitChildrenCount, 0);

      _expectLastPayloadByteIdenticalParity(renderView, reason: 'with dialog');
      expect(topToolbarCounter.visitChildrenCount, 1);
      expect(prePv2Counter.visitChildrenCount, 1);
      expect(onlyOverPv1Counter.visitChildrenCount, 1);
    },
  );

  testWidgets(
    're-exposes uncovered strips and resumes pruning when covering widgets shrink, unmount, and return across frames',
    (WidgetTester tester) async {
      enablePass(tester);
      const pvRect = Rect.fromLTWH(0, 0, 400, 400);
      const topBar = Rect.fromLTWH(0, 0, 400, 100);
      const fullBottom = Rect.fromLTWH(0, 100, 400, 300);
      const shrunkBottom = Rect.fromLTWH(0, 100, 400, 80);
      const topTarget = Rect.fromLTWH(50, 20, 80, 40);
      const bottomTarget = Rect.fromLTWH(50, 200, 80, 40);
      final GlobalKey topCounterKey = GlobalKey();
      final GlobalKey bottomCounterKey = GlobalKey();

      Widget buildTree({required bool showTop, required Rect bottomRect}) => Directionality(
        textDirection: TextDirection.ltr,
        child: Stack(
          children: <Widget>[
            Positioned.fromRect(rect: pvRect, child: _platformView(1)),
            if (showTop) _opaqueTarget(topBar),
            _opaqueTarget(bottomRect),
            _positionedClippedVisitCounter(topTarget, topCounterKey),
            _positionedClippedVisitCounter(bottomTarget, bottomCounterKey),
          ],
        ),
      );

      final frames =
          <
            ({
              String reason,
              bool showTop,
              Rect bottomRect,
              Set<Rect> expectedRects,
              int topVisits,
              int bottomVisits,
            })
          >[
            (
              reason: 'initial full cover',
              showTop: true,
              bottomRect: fullBottom,
              expectedRects: <Rect>{topBar, fullBottom},
              topVisits: 0,
              bottomVisits: 0,
            ),
            (
              reason: 'shrunk bottom cover',
              showTop: true,
              bottomRect: shrunkBottom,
              expectedRects: <Rect>{topBar, shrunkBottom, bottomTarget},
              topVisits: 0,
              bottomVisits: 1,
            ),
            (
              reason: 'removed top cover',
              showTop: false,
              bottomRect: fullBottom,
              expectedRects: <Rect>{fullBottom, topTarget},
              topVisits: 1,
              bottomVisits: 0,
            ),
            (
              reason: 'restored full cover',
              showTop: true,
              bottomRect: fullBottom,
              expectedRects: <Rect>{topBar, fullBottom},
              topVisits: 0,
              bottomVisits: 0,
            ),
          ];

      _RenderVisitCounter? topCounter;
      _RenderVisitCounter? bottomCounter;
      for (final frame in frames) {
        topCounter?.visitChildrenCount = 0;
        bottomCounter?.visitChildrenCount = 0;
        await tester.pumpWidget(buildTree(showTop: frame.showTop, bottomRect: frame.bottomRect));
        topCounter ??= tester.renderObject<_RenderVisitCounter>(find.byKey(topCounterKey));
        bottomCounter ??= tester.renderObject<_RenderVisitCounter>(find.byKey(bottomCounterKey));
        expect(_lastRegions(), <int, Set<Rect>>{1: frame.expectedRects}, reason: frame.reason);
        expect(topCounter.visitChildrenCount, frame.topVisits, reason: frame.reason);
        expect(bottomCounter.visitChildrenCount, frame.bottomVisits, reason: frame.reason);
        _expectLastPayloadByteIdenticalParity(
          RendererBinding.instance.renderViews.single,
          reason: frame.reason,
        );
      }

      final Float64List? restoredPayload = _lastPayload();
      tester.binding.scheduleFrame();
      await tester.pump();
      expect(identical(_lastPayload(), restoredPayload), isTrue);
    },
  );

  // The second call sees the flag that the first call turned on,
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
      helper(tester);
      expect(isAutomaticPointerInterceptorsEnabled, isTrue);
      expect(debugCheckHitTestRegions, isTrue);
    });
  }

  testWidgets(
    'SemanticsDebugger suppresses child hit-test regions while preserving nested platform views and external overlays',
    (WidgetTester tester) async {
      enablePass(tester);
      const innerOverlay = Rect.fromLTWH(20, 30, 80, 40);
      const externalOverlay = Rect.fromLTWH(150, 80, 90, 50);

      final Widget debugger = SemanticsDebugger(
        child: Stack(
          children: <Widget>[
            _positioned(const Rect.fromLTWH(0, 0, 500, 500), _platformView(1)),
            _opaqueTarget(innerOverlay),
          ],
        ),
      );

      await tester.pumpWidget(Directionality(textDirection: TextDirection.ltr, child: debugger));
      expect(_lastRegions(), <int, Set<Rect>>{1: <Rect>{}});
      expect(tester.takeException(), isNull);
      _expectLastPayloadByteIdenticalParity(
        RendererBinding.instance.renderViews.single,
        reason: 'SemanticsDebugger without external overlay',
      );

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: <Widget>[
              Positioned.fill(child: debugger),
              _opaqueTarget(externalOverlay),
            ],
          ),
        ),
      );
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{externalOverlay},
      });
      expect(tester.takeException(), isNull);
      _expectLastPayloadByteIdenticalParity(
        RendererBinding.instance.renderViews.single,
        reason: 'SemanticsDebugger with external overlay',
      );
    },
  );

  testWidgets(
    'SemanticsDebugger suppresses inner AbsorbPointer and foregroundPainter claims while allowing outer foregroundPainter',
    (WidgetTester tester) async {
      enablePass(tester);
      final Widget debugger = SemanticsDebugger(
        child: Stack(
          children: <Widget>[
            _positioned(
              const Rect.fromLTWH(0, 0, 200, 200),
              AbsorbPointer(child: _platformView(1)),
            ),
            _positioned(
              const Rect.fromLTWH(250, 0, 200, 200),
              CustomPaint(foregroundPainter: const _HitTestPainter(true), child: _platformView(2)),
            ),
            _positioned(const Rect.fromLTWH(20, 20, 60, 40), const AbsorbPointer()),
            _positioned(
              const Rect.fromLTWH(270, 20, 60, 40),
              const CustomPaint(foregroundPainter: _HitTestPainter(true)),
            ),
          ],
        ),
      );

      await tester.pumpWidget(Directionality(textDirection: TextDirection.ltr, child: debugger));
      expect(_lastRegions().keys, <int>[1, 2]);
      expect(_lastRegions(), <int, Set<Rect>>{1: <Rect>{}, 2: <Rect>{}});
      expect(tester.takeException(), isNull);
      _expectLastPayloadByteIdenticalParity(
        RendererBinding.instance.renderViews.single,
        reason: 'post-order claimers inside SemanticsDebugger',
      );

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CustomPaint(foregroundPainter: const _HitTestPainter(true), child: debugger),
        ),
      );
      expect(_lastRegions().keys, <int>[1, 2]);
      expect(_lastRegions(), <int, Set<Rect>>{
        1: <Rect>{},
        2: <Rect>{const Rect.fromLTWH(0, 0, 800, 600)},
      });
      expect(tester.takeException(), isNull);
      _expectLastPayloadByteIdenticalParity(
        RendererBinding.instance.renderViews.single,
        reason: 'outer foregroundPainter wrapping SemanticsDebugger',
      );
    },
  );

  testWidgets(
    'SemanticsDebugger claims its own bounds over an earlier platform view across nested, empty, and zero-size children',
    (WidgetTester tester) async {
      enablePass(tester);
      const debuggerRect = Rect.fromLTWH(100, 100, 300, 300);
      const fullView = Rect.fromLTWH(0, 0, 800, 600);
      const externalOverlay = Rect.fromLTWH(220, 220, 50, 50);

      Future<void> pumpAndExpect(Widget tree, Map<int, Set<Rect>>? expected, String reason) async {
        await tester.pumpWidget(tree);
        if (expected == null) {
          expect(_lastPayload(), isNull, reason: reason);
        } else {
          expect(_lastRegions().keys, expected.keys.toList(), reason: reason);
          expect(_lastRegions(), expected, reason: reason);
        }
        expect(tester.takeException(), isNull, reason: reason);
        _expectLastPayloadByteIdenticalParity(
          RendererBinding.instance.renderViews.single,
          reason: reason,
        );
      }

      Widget nestedContent() => Stack(
        children: <Widget>[
          _positioned(const Rect.fromLTWH(50, 50, 150, 150), _platformView(2)),
          _opaqueTarget(const Rect.fromLTWH(60, 60, 40, 40)),
        ],
      );

      // Partial overlap over PV1 with nested PV2 and a disjoint external overlay.
      await pumpAndExpect(
        _stackOverPlatformView(<Widget>[
          _positioned(debuggerRect, SemanticsDebugger(child: nestedContent())),
          _opaqueTarget(externalOverlay),
        ]),
        <int, Set<Rect>>{
          1: <Rect>{debuggerRect},
          2: <Rect>{externalOverlay},
        },
        'partial SemanticsDebugger over PV1 with nested PV2',
      );

      // Full-view SemanticsDebugger covers PV1 completely (arming early stop) while
      // still descending to emit nested PV2's group without inner claims.
      await pumpAndExpect(
        _stackOverPlatformView(<Widget>[
          Positioned.fill(child: SemanticsDebugger(child: nestedContent())),
        ]),
        <int, Set<Rect>>{
          1: <Rect>{fullView},
          2: <Rect>{},
        },
        'full-view SemanticsDebugger over PV1 with nested PV2',
      );

      // Empty child still lets a non-empty SemanticsDebugger claim over PV1.
      await pumpAndExpect(
        _stackOverPlatformView(<Widget>[
          _positioned(debuggerRect, const SemanticsDebugger(child: SizedBox.shrink())),
        ]),
        <int, Set<Rect>>{
          1: <Rect>{debuggerRect},
        },
        'empty-child SemanticsDebugger over PV1',
      );

      // Zero-size SemanticsDebugger claims nothing over PV1, yet an overflowing
      // nested PV2 still starts a group while its inner target remains suppressed.
      await pumpAndExpect(
        _stackOverPlatformView(<Widget>[
          _positioned(
            const Rect.fromLTWH(50, 50, 0, 0),
            SemanticsDebugger(
              child: OverflowBox(
                alignment: Alignment.topLeft,
                minWidth: 150,
                maxWidth: 150,
                minHeight: 150,
                maxHeight: 150,
                child: Stack(
                  children: <Widget>[
                    _platformView(2),
                    _opaqueTarget(const Rect.fromLTWH(70, 70, 40, 40)),
                  ],
                ),
              ),
            ),
          ),
          _opaqueTarget(const Rect.fromLTWH(60, 60, 40, 40)),
        ]),
        <int, Set<Rect>>{
          1: <Rect>{},
          2: <Rect>{const Rect.fromLTWH(60, 60, 40, 40)},
        },
        'zero-size SemanticsDebugger with overflowing PV2',
      );

      // Standalone empty SemanticsDebugger with no platform views yields null.
      await pumpAndExpect(
        const SemanticsDebugger(child: SizedBox.shrink()),
        null,
        'empty SemanticsDebugger without platform views',
      );
    },
  );

  testWidgets(
    'toggling SemanticsDebugger suppresses and restores child hit-test regions across frames',
    (WidgetTester tester) async {
      enablePass(tester);
      const innerOverlay = Rect.fromLTWH(20, 30, 80, 40);
      final GlobalKey contentKey = GlobalKey();

      Widget buildTree({required bool debug}) {
        final Widget content = Stack(
          key: contentKey,
          children: <Widget>[
            _positioned(const Rect.fromLTWH(0, 0, 500, 500), _platformView(1)),
            _positioned(
              innerOverlay,
              Semantics(
                label: 'target',
                button: true,
                child: const Listener(behavior: HitTestBehavior.opaque),
              ),
            ),
          ],
        );
        return Directionality(
          textDirection: TextDirection.ltr,
          child: debug ? SemanticsDebugger(child: content) : content,
        );
      }

      void expectCurrentRegions(Set<Rect> expected, String reason) {
        expect(_lastRegions(), <int, Set<Rect>>{1: expected}, reason: reason);
        expect(tester.takeException(), isNull, reason: reason);
        _expectLastPayloadByteIdenticalParity(
          RendererBinding.instance.renderViews.single,
          reason: reason,
        );
      }

      await tester.pumpWidget(buildTree(debug: false));
      expectCurrentRegions(<Rect>{innerOverlay}, 'initial unwrapped tree');

      await tester.pumpWidget(buildTree(debug: true));
      expectCurrentRegions(<Rect>{}, 'wrapped in SemanticsDebugger');

      // Flush SemanticsDebugger's post-frame semantics update and pointer tap repaint.
      await tester.pump();
      expectCurrentRegions(<Rect>{}, 'after SemanticsDebugger post-frame update');
      await tester.tapAt(innerOverlay.center);
      await tester.pump();
      expectCurrentRegions(<Rect>{}, 'after SemanticsDebugger tap');

      await tester.pumpWidget(buildTree(debug: false));
      expectCurrentRegions(<Rect>{innerOverlay}, 'unwrapped from SemanticsDebugger');

      await tester.pumpWidget(buildTree(debug: true));
      expectCurrentRegions(<Rect>{}, 're-wrapped in SemanticsDebugger');
    },
  );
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

Widget _multiViewStack({
  required ui.FlutterView view,
  required List<Widget> children,
  Widget? viewAnchorChild,
}) {
  final stack = Stack(children: children);
  return View(
    view: view,
    child: Directionality(
      textDirection: TextDirection.ltr,
      child: viewAnchorChild != null ? ViewAnchor(view: viewAnchorChild, child: stack) : stack,
    ),
  );
}

Widget _positionedPlatformView(Widget child) =>
    _positioned(const Rect.fromLTWH(0, 0, 200, 200), child);

Widget _positionedClippedVisitCounter(Rect rect, GlobalKey key) => Positioned.fromRect(
  rect: rect,
  child: ClipRect(
    child: _VisitCounter(
      key: key,
      child: const Listener(behavior: HitTestBehavior.opaque),
    ),
  ),
);

Widget _positionedTranslatedPlatformView(Rect rect, int viewId, Offset offset) {
  return Positioned.fromRect(
    rect: rect,
    child: Transform.translate(offset: offset, child: _platformView(viewId)),
  );
}

void _expectLastPayloadByteIdenticalParity(RenderView renderView, {String? reason}) {
  final Float64List? payload = _lastPayload();
  final Float64List? withoutEarlyStop = computeHitTestRegions(renderView, enableEarlyStop: false);
  if (payload == null) {
    expect(withoutEarlyStop, isNull, reason: reason);
    return;
  }
  expect(withoutEarlyStop, isNotNull, reason: reason);
  expect(
    payload.buffer.asUint8List(payload.offsetInBytes, payload.lengthInBytes),
    equals(
      withoutEarlyStop!.buffer.asUint8List(
        withoutEarlyStop.offsetInBytes,
        withoutEarlyStop.lengthInBytes,
      ),
    ),
    reason: reason,
  );
}

Widget _positionedClippedPlatformView(
  Rect rect,
  int viewId, {
  Offset offset = const Offset(200, 200),
}) {
  return Positioned.fromRect(
    rect: rect,
    child: ClipRect(
      child: Transform.translate(offset: offset, child: _platformView(viewId)),
    ),
  );
}

Widget _positionedScrolledPlatformView({
  required Rect rect,
  required int viewId,
  required ScrollController controller,
  double viewHeight = 150,
  double spacerHeight = 600,
}) {
  return Positioned.fromRect(
    rect: rect,
    child: SingleChildScrollView(
      controller: controller,
      child: Column(
        children: <Widget>[
          SizedBox(width: rect.width, height: viewHeight, child: _platformView(viewId)),
          SizedBox(width: rect.width, height: spacerHeight),
        ],
      ),
    ),
  );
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

class _RecordingFakeView extends FakeView {
  _RecordingFakeView(super.view, {super.viewId, required this._recorder});

  final _SceneHitTestRegionsRecorder _recorder;

  double _devicePixelRatio = 1.0;

  @override
  double get devicePixelRatio => _devicePixelRatio;

  @override
  set devicePixelRatio(double value) {
    _devicePixelRatio = value;
    platformDispatcher.notifyMetricsChanged();
  }

  Float64List? _lastHitTestRegions;

  Float64List? get lastHitTestRegions => _lastHitTestRegions;

  @override
  void render(ui.Scene scene, {Size? size}) {
    _lastHitTestRegions = _recorder.takeRegions(scene);
  }
}
