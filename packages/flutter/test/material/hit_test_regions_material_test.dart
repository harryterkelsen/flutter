// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/src/foundation/_features.dart';
import 'package:flutter/src/rendering/_hit_test_regions.dart';
import 'package:flutter_test/flutter_test.dart';

import '../services/fake_platform_views.dart';

typedef _HitTestRegionGroup = ({int viewId, List<Rect> rects});

List<_HitTestRegionGroup> _decodePayload(Float64List payload) {
  final groups = <_HitTestRegionGroup>[];
  var i = 0;
  while (i < payload.length) {
    final int viewId = payload[i].toInt();
    final int count = payload[i + 1].toInt();
    i += 2;
    final rects = <Rect>[];
    for (var j = 0; j < count; j++) {
      rects.add(Rect.fromLTRB(payload[i], payload[i + 1], payload[i + 2], payload[i + 3]));
      i += 4;
    }
    groups.add((viewId: viewId, rects: rects));
  }
  return groups;
}

Widget _buildPlatformView(int viewId) {
  return PlatformViewSurface(
    controller: FakePlatformViewController(viewId),
    hitTestBehavior: PlatformViewHitTestBehavior.opaque,
    gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
  );
}

/// Turns the hit-test region pass on for this test, with a 1200x800 view at a
/// device pixel ratio of 1 so that physical and logical pixels coincide.
void _enableHitTestRegions(WidgetTester tester) {
  final bool initialAutomaticPointerInterceptorsEnabled = isAutomaticPointerInterceptorsEnabled;
  debugEnableHitTestRegionsOnAllPlatforms = true;
  debugCheckHitTestRegions = true;
  isAutomaticPointerInterceptorsEnabled = true;
  tester.view.physicalSize = const Size(1200, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    debugCheckHitTestRegions = false;
    isAutomaticPointerInterceptorsEnabled = initialAutomaticPointerInterceptorsEnabled;
    debugEnableHitTestRegionsOnAllPlatforms = false;
    tester.view.reset();
  });
}

/// Records the hit-test regions attached to each rendered scene for the rest
/// of the test, and returns a function that reads the most recent ones.
Float64List? Function() _captureAttachedRegions() {
  Float64List? lastAttachedRegions;
  debugAttachHitTestRegionsToSceneOverride = (ui.Scene scene, Float64List? regions) {
    lastAttachedRegions = regions;
  };
  addTearDown(() => debugAttachHitTestRegionsToSceneOverride = null);
  return () => lastAttachedRegions;
}

List<_HitTestRegionGroup> _lastGroups() {
  final Float64List? payload = debugLastHitTestRegionsFor(
    RendererBinding.instance.rootPipelineOwner,
  );
  expect(payload, isNotNull, reason: 'a platform view is on screen, so a payload is expected');
  return _decodePayload(payload!);
}

Rect _boundingRect(List<Rect> rects) {
  return rects.reduce((Rect value, Rect rect) => value.expandToInclude(rect));
}

bool _contains(Rect outer, Rect inner) => outer.intersect(inner) == inner;

/// [rects] is non-empty, each rect lies within [expected], and together they
/// span exactly [expected].
void _expectRectsSpan(List<Rect> rects, Rect expected) {
  expect(rects, isNotEmpty);
  for (final rect in rects) {
    expect(_contains(expected, rect), isTrue, reason: '$rect lies outside $expected');
  }
  expect(_boundingRect(rects), expected);
}

/// The single platform view group contains no rects.
void _expectNoRegions(WidgetTester tester, List<_HitTestRegionGroup> groups) {
  expect(groups, hasLength(1));
  expect(groups.single.viewId, 1);
  expect(groups.single.rects, isEmpty);
}

/// The single platform view group contains a rect that covers the whole
/// platform view (a modal barrier).
void _expectFullyCovered(WidgetTester tester, List<_HitTestRegionGroup> groups) {
  final Rect platformViewRect = tester.getRect(find.byType(PlatformViewSurface));
  expect(groups, hasLength(1));
  expect(groups.single.viewId, 1);
  expect(
    groups.single.rects.any((Rect rect) => _contains(rect, platformViewRect)),
    isTrue,
    reason:
        'expected a rect covering the platform view $platformViewRect in ${groups.single.rects}',
  );
}

/// The single platform view group's rects lie within, and together span
/// exactly, the rect of [finder]. No rect covers the whole platform view.
void Function(WidgetTester, List<_HitTestRegionGroup>) _expectRegionsSpanning(Finder finder) {
  return (WidgetTester tester, List<_HitTestRegionGroup> groups) {
    final Rect expected = tester.getRect(finder);
    expect(groups, hasLength(1));
    expect(groups.single.viewId, 1);
    _expectRectsSpan(groups.single.rects, expected);
  };
}

class _MaterialScenario {
  const _MaterialScenario({
    required this.description,
    required this.body,
    required this.verify,
    this.appBar,
    this.floatingActionButton = false,
    this.open,
  });

  final String description;
  final Widget Function() body;
  final PreferredSizeWidget Function()? appBar;
  final bool floatingActionButton;
  final Future<void> Function(WidgetTester tester, BuildContext context)? open;
  final void Function(WidgetTester tester, List<_HitTestRegionGroup> groups) verify;
}

// Hit-test proxies matter on the web, where desktop browsers are the most
// common hosts of platform views such as iframes.
const TargetPlatformVariant _desktopPlatforms = TargetPlatformVariant(<TargetPlatform>{
  TargetPlatform.linux,
  TargetPlatform.macOS,
});

Future<void> _openFromBody(
  WidgetTester tester,
  BuildContext context,
  void Function(BuildContext context) open,
) async {
  open(context);
  await tester.pumpAndSettle();
}

Widget _overPlatformView(Widget child) {
  return Stack(
    children: <Widget>[
      Positioned.fill(child: _buildPlatformView(1)),
      Positioned(left: 100, top: 100, child: child),
    ],
  );
}

final List<_MaterialScenario> _scenarios = <_MaterialScenario>[
  _MaterialScenario(
    description: 'platform view filling the body below an app bar has no regions',
    body: () => _buildPlatformView(1),
    appBar: () => AppBar(title: const Text('title')),
    verify: _expectNoRegions,
  ),
  _MaterialScenario(
    description: 'button positioned over the platform view claims exactly the button rect',
    body: () => _overPlatformView(ElevatedButton(onPressed: () {}, child: const Text('over'))),
    verify: _expectRegionsSpanning(find.byType(ElevatedButton)),
  ),
  _MaterialScenario(
    description: 'showDialog barrier covers the platform view',
    body: () => _buildPlatformView(1),
    open: (WidgetTester tester, BuildContext context) => _openFromBody(
      tester,
      context,
      (BuildContext context) => showDialog<void>(
        context: context,
        builder: (_) => const AlertDialog(title: Text('dialog')),
      ),
    ),
    verify: _expectFullyCovered,
  ),
  _MaterialScenario(
    description: 'non-dismissible showDialog barrier covers the platform view',
    body: () => _buildPlatformView(1),
    open: (WidgetTester tester, BuildContext context) => _openFromBody(
      tester,
      context,
      (BuildContext context) => showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => const AlertDialog(title: Text('dialog')),
      ),
    ),
    verify: _expectFullyCovered,
  ),
  _MaterialScenario(
    description: 'showGeneralDialog barrier covers the platform view',
    body: () => _buildPlatformView(1),
    open: (WidgetTester tester, BuildContext context) => _openFromBody(
      tester,
      context,
      (BuildContext context) => showGeneralDialog<void>(
        context: context,
        barrierDismissible: true,
        barrierLabel: 'Dismiss',
        pageBuilder: (_, _, _) =>
            const Center(child: SizedBox(width: 200, height: 100, child: Text('dialog'))),
      ),
    ),
    verify: _expectFullyCovered,
  ),
  _MaterialScenario(
    description: 'showModalBottomSheet barrier covers the platform view',
    body: () => _buildPlatformView(1),
    open: (WidgetTester tester, BuildContext context) => _openFromBody(
      tester,
      context,
      (BuildContext context) =>
          showModalBottomSheet<void>(context: context, builder: (_) => const SizedBox(height: 200)),
    ),
    verify: _expectFullyCovered,
  ),
  _MaterialScenario(
    description: 'showMenu barrier covers the platform view',
    body: () => _buildPlatformView(1),
    open: (WidgetTester tester, BuildContext context) => _openFromBody(
      tester,
      context,
      (BuildContext context) => showMenu<int>(
        context: context,
        position: const RelativeRect.fromLTRB(100, 100, 100, 100),
        items: const <PopupMenuEntry<int>>[PopupMenuItem<int>(value: 1, child: Text('one'))],
      ),
    ),
    verify: _expectFullyCovered,
  ),
  _MaterialScenario(
    description: 'open DropdownButton barrier covers the platform view',
    body: () => _overPlatformView(
      DropdownButton<int>(
        value: 1,
        onChanged: (_) {},
        items: const <DropdownMenuItem<int>>[
          DropdownMenuItem<int>(value: 1, child: Text('one')),
          DropdownMenuItem<int>(value: 2, child: Text('two')),
        ],
      ),
    ),
    open: (WidgetTester tester, BuildContext _) async {
      await tester.tap(find.text('one'));
      await tester.pumpAndSettle();
    },
    verify: _expectFullyCovered,
  ),
  _MaterialScenario(
    description: 'open DropdownMenu claims the field and menu rects without a barrier',
    body: () => _overPlatformView(
      const DropdownMenu<int>(
        initialSelection: 1,
        dropdownMenuEntries: <DropdownMenuEntry<int>>[
          DropdownMenuEntry<int>(value: 1, label: 'one'),
          DropdownMenuEntry<int>(value: 2, label: 'two'),
        ],
      ),
    ),
    open: (WidgetTester tester, BuildContext _) async {
      await tester.tap(find.byType(DropdownMenu<int>));
      await tester.pumpAndSettle();
    },
    verify: (WidgetTester tester, List<_HitTestRegionGroup> groups) {
      final Rect platformViewRect = tester.getRect(find.byType(PlatformViewSurface));
      final Rect fieldRect = tester.getRect(find.byType(TextField));
      expect(groups, hasLength(1));
      expect(groups.single.viewId, 1);
      final List<Rect> rects = groups.single.rects;
      // A menu anchored to the field has no modal barrier, so nothing covers
      // the whole platform view.
      expect(rects.any((Rect rect) => _contains(rect, platformViewRect)), isFalse);
      // The field and every menu item are claimed.
      final claimedTargets = <Rect>[
        fieldRect,
        for (final Element item in find.byType(MenuItemButton).hitTestable().evaluate())
          tester.getRect(find.byWidget(item.widget)),
      ];
      expect(claimedTargets, hasLength(3));
      for (final target in claimedTargets) {
        expect(
          rects.any((Rect rect) => _contains(rect, target)),
          isTrue,
          reason: '$target is not covered by $rects',
        );
      }
      // The menu opens below the field with the field's width.
      final Rect bounds = _boundingRect(rects);
      expect(bounds.left, fieldRect.left);
      expect(bounds.top, fieldRect.top);
      expect(bounds.right, fieldRect.right);
      expect(bounds.bottom, greaterThan(claimedTargets.last.bottom));
      expect(bounds.bottom, lessThan(platformViewRect.bottom));
    },
  ),
  _MaterialScenario(
    description: 'Tooltip shown over the platform view ignores pointers and has no regions',
    body: () => _buildPlatformView(1),
    appBar: () => AppBar(
      actions: <Widget>[
        IconButton(
          icon: const Icon(Icons.info),
          tooltip: 'A long tooltip message',
          onPressed: () {},
        ),
      ],
    ),
    open: (WidgetTester tester, BuildContext _) async {
      final TestGesture gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: Offset.zero);
      addTearDown(gesture.removePointer);
      await gesture.moveTo(tester.getCenter(find.byIcon(Icons.info)));
      await tester.pumpAndSettle();
      expect(find.text('A long tooltip message'), findsOneWidget);
    },
    verify: _expectNoRegions,
  ),
  _MaterialScenario(
    description: 'SnackBar over the platform view claims exactly the snack bar rect',
    body: () => _buildPlatformView(1),
    open: (WidgetTester tester, BuildContext context) async {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('saved'),
          action: SnackBarAction(label: 'UNDO', onPressed: () {}),
        ),
      );
      await tester.pumpAndSettle();
    },
    verify: _expectRegionsSpanning(find.byType(SnackBar)),
  ),
  _MaterialScenario(
    description: 'IgnorePointer overlay over the platform view has no regions',
    body: () => Stack(
      children: <Widget>[
        Positioned.fill(child: _buildPlatformView(1)),
        const Positioned.fill(
          child: IgnorePointer(child: ColoredBox(color: Color(0x40FF0000))),
        ),
      ],
    ),
    verify: _expectNoRegions,
  ),
  _MaterialScenario(
    description: 'floating action button over a scrolled list of platform views claims only in the topmost platform view group',
    body: () => ListView.builder(
      itemExtent: 300,
      itemCount: 20,
      itemBuilder: (_, int index) =>
          Padding(padding: const EdgeInsets.all(8), child: _buildPlatformView(index + 1)),
    ),
    floatingActionButton: true,
    open: (WidgetTester tester, BuildContext _) async {
      tester.state<ScrollableState>(find.byType(Scrollable)).position.jumpTo(150);
      await tester.pump();
    },
    verify: (WidgetTester tester, List<_HitTestRegionGroup> groups) {
      const viewportRect = Rect.fromLTWH(0, 0, 1200, 800);
      // Items are 300 tall and the list is scrolled by 150, so platform views
      // 1 to 4 are (partially) inside the viewport, in paint order.
      expect(groups.map((_HitTestRegionGroup group) => group.viewId), <int>[1, 2, 3, 4]);
      for (final Element element in find.byType(PlatformViewSurface).evaluate()) {
        expect(tester.getRect(find.byWidget(element.widget)).overlaps(viewportRect), isTrue);
      }
      // The floating action button is painted after every platform view, so
      // its rects land in the group of the last one painted, and nothing else
      // claims a region.
      for (final _HitTestRegionGroup group in groups.take(3)) {
        expect(group.rects, isEmpty, reason: 'platform view ${group.viewId}');
      }
      final Rect fabRect = tester.getRect(find.byType(FloatingActionButton));
      _expectRectsSpan(groups.last.rects, fabRect);
    },
  ),
];

void main() {
  for (final _MaterialScenario scenario in _scenarios) {
    testWidgets(scenario.description, (WidgetTester tester) async {
      _enableHitTestRegions(tester);
      final Float64List? Function() lastAttachedRegions = _captureAttachedRegions();
      final GlobalKey bodyKey = GlobalKey();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            appBar: scenario.appBar?.call(),
            floatingActionButton: scenario.floatingActionButton
                ? FloatingActionButton(onPressed: () {}, child: const Icon(Icons.add))
                : null,
            body: SizedBox.expand(key: bodyKey, child: scenario.body()),
          ),
        ),
      );
      await scenario.open?.call(tester, bodyKey.currentContext!);

      scenario.verify(tester, _lastGroups());
      // The scene rendered for the Material app carries the same payload.
      expect(
        lastAttachedRegions(),
        debugLastHitTestRegionsFor(RendererBinding.instance.rootPipelineOwner),
      );
    }, variant: _desktopPlatforms);
  }

  testWidgets('pinned SliverAppBar painted over platform view list items claims its rect', (
    WidgetTester tester,
  ) async {
    _enableHitTestRegions(tester);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CustomScrollView(
            cacheExtent: 0,
            slivers: <Widget>[
              const SliverAppBar(pinned: true, title: Text('title')),
              SliverFixedExtentList(
                itemExtent: 300,
                delegate: SliverChildBuilderDelegate(
                  (BuildContext context, int index) => _buildPlatformView(index + 1),
                  childCount: 10,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    tester.state<ScrollableState>(find.byType(Scrollable)).position.jumpTo(200);
    await tester.pump();

    final Rect appBarRect = tester.getRect(find.byType(AppBar));
    // The list starts below the 56 pixel app bar and is scrolled by 200, so
    // platform view 1 (at -144 to 156) slides under the pinned app bar and
    // platform views 1 to 4 are inside the 800 pixel viewport.
    expect(tester.getRect(find.byType(PlatformViewSurface).first).overlaps(appBarRect), isTrue);
    final List<_HitTestRegionGroup> groups = _lastGroups();
    expect(groups.map((_HitTestRegionGroup group) => group.viewId), <int>[1, 2, 3, 4]);
    // The viewport paints its first sliver last, so the pinned app bar is
    // painted over the list items and its rects land in the group of the last
    // platform view painted.
    for (final _HitTestRegionGroup group in groups.take(3)) {
      expect(group.rects, isEmpty, reason: 'platform view ${group.viewId}');
    }
    _expectRectsSpan(groups.last.rects, appBarRect);
  });

  testWidgets('does not compute hit-test regions for a Material app without platform views', (
    WidgetTester tester,
  ) async {
    _enableHitTestRegions(tester);
    final Float64List? Function() lastAttachedRegions = _captureAttachedRegions();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: <Widget>[
              const Text('hi'),
              Positioned(
                left: 100,
                top: 100,
                child: ElevatedButton(onPressed: () {}, child: const Text('button')),
              ),
            ],
          ),
        ),
      ),
    );

    expect(debugLastHitTestRegionsFor(RendererBinding.instance.rootPipelineOwner), isNull);
    expect(lastAttachedRegions(), isNull);
  });

  group('when the flag is already on before the pass is enabled', () {
    late bool initialGroupInterceptorsEnabled;

    setUpAll(() {
      initialGroupInterceptorsEnabled = isAutomaticPointerInterceptorsEnabled;
      isAutomaticPointerInterceptorsEnabled = true;
    });

    tearDownAll(() {
      final bool restored = isAutomaticPointerInterceptorsEnabled;
      isAutomaticPointerInterceptorsEnabled = initialGroupInterceptorsEnabled;
      // _enableHitTestRegions restored the value the test started with, not a
      // hardcoded false.
      expect(restored, isTrue);
    });

    testWidgets('turning the flag off clears the dialog barrier region on the next frame', (
      WidgetTester tester,
    ) async {
      _enableHitTestRegions(tester);
      final Float64List? Function() lastAttachedRegions = _captureAttachedRegions();
      final GlobalKey bodyKey = GlobalKey();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox.expand(key: bodyKey, child: _buildPlatformView(1)),
          ),
        ),
      );
      await _openFromBody(
        tester,
        bodyKey.currentContext!,
        (BuildContext context) => showDialog<void>(
          context: context,
          builder: (_) => const AlertDialog(title: Text('dialog')),
        ),
      );
      _expectFullyCovered(tester, _lastGroups());

      // Leave the flag off so that _enableHitTestRegions has something to
      // restore.
      isAutomaticPointerInterceptorsEnabled = false;
      tester.binding.scheduleFrame();
      await tester.pump();
      expect(debugLastHitTestRegionsFor(RendererBinding.instance.rootPipelineOwner), isNull);
      expect(lastAttachedRegions(), isNull);
    });

    testWidgets('_enableHitTestRegions restores the initial flag value on teardown', (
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

      _enableHitTestRegions(tester);
      isAutomaticPointerInterceptorsEnabled = false;
      expect(debugCheckHitTestRegions, isTrue);
    });
  });

  testWidgets('_enableHitTestRegions called twice restores the flag from before the first call', (
    WidgetTester tester,
  ) async {
    final bool originalFlag = isAutomaticPointerInterceptorsEnabled;
    isAutomaticPointerInterceptorsEnabled = false;
    // Registered before both helper teardowns, so it runs after them. The
    // second call sees the flag that the first call turned on.
    addTearDown(() {
      final bool flagAfterHelpers = isAutomaticPointerInterceptorsEnabled;
      isAutomaticPointerInterceptorsEnabled = originalFlag;
      expect(flagAfterHelpers, isFalse, reason: 'the helpers must restore the initial flag');
    });

    _enableHitTestRegions(tester);
    _enableHitTestRegions(tester);
    expect(isAutomaticPointerInterceptorsEnabled, isTrue);
    expect(debugCheckHitTestRegions, isTrue);
  });
}
