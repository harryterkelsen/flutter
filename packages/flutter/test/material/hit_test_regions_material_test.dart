// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/src/foundation/_features.dart';
import 'package:flutter/src/rendering/hit_test_regions.dart';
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

typedef _MaterialScenario = ({
  String description,
  Widget Function() body,
  PreferredSizeWidget Function()? appBar,
  bool floatingActionButton,
  Future<void> Function(WidgetTester tester)? open,
  void Function(WidgetTester tester, List<_HitTestRegionGroup> groups) verify,
});

final GlobalKey _bodyKey = GlobalKey();

// Hit-test proxies matter on the web, where desktop browsers are the most
// common hosts of platform views such as iframes.
const TargetPlatformVariant _desktopPlatforms = TargetPlatformVariant(<TargetPlatform>{
  TargetPlatform.linux,
  TargetPlatform.macOS,
});

Future<void> _openFromBody(WidgetTester tester, void Function(BuildContext context) open) async {
  open(_bodyKey.currentContext!);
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
  (
    description: 'platform view filling the body below an app bar has no regions',
    body: () => _buildPlatformView(1),
    appBar: () => AppBar(title: const Text('title')),
    floatingActionButton: false,
    open: null,
    verify: _expectNoRegions,
  ),
  (
    description: 'button positioned over the platform view claims exactly the button rect',
    body: () => _overPlatformView(ElevatedButton(onPressed: () {}, child: const Text('over'))),
    appBar: null,
    floatingActionButton: false,
    open: null,
    verify: _expectRegionsSpanning(find.byType(ElevatedButton)),
  ),
  (
    description: 'showDialog barrier covers the platform view',
    body: () => _buildPlatformView(1),
    appBar: null,
    floatingActionButton: false,
    open: (WidgetTester tester) => _openFromBody(
      tester,
      (BuildContext context) => showDialog<void>(
        context: context,
        builder: (_) => const AlertDialog(title: Text('dialog')),
      ),
    ),
    verify: _expectFullyCovered,
  ),
  (
    description: 'non-dismissible showDialog barrier covers the platform view',
    body: () => _buildPlatformView(1),
    appBar: null,
    floatingActionButton: false,
    open: (WidgetTester tester) => _openFromBody(
      tester,
      (BuildContext context) => showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => const AlertDialog(title: Text('dialog')),
      ),
    ),
    verify: _expectFullyCovered,
  ),
  (
    description: 'showGeneralDialog barrier covers the platform view',
    body: () => _buildPlatformView(1),
    appBar: null,
    floatingActionButton: false,
    open: (WidgetTester tester) => _openFromBody(
      tester,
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
  (
    description: 'showModalBottomSheet barrier covers the platform view',
    body: () => _buildPlatformView(1),
    appBar: null,
    floatingActionButton: false,
    open: (WidgetTester tester) => _openFromBody(
      tester,
      (BuildContext context) =>
          showModalBottomSheet<void>(context: context, builder: (_) => const SizedBox(height: 200)),
    ),
    verify: _expectFullyCovered,
  ),
  (
    description: 'showMenu barrier covers the platform view',
    body: () => _buildPlatformView(1),
    appBar: null,
    floatingActionButton: false,
    open: (WidgetTester tester) => _openFromBody(
      tester,
      (BuildContext context) => showMenu<int>(
        context: context,
        position: const RelativeRect.fromLTRB(100, 100, 100, 100),
        items: const <PopupMenuEntry<int>>[PopupMenuItem<int>(value: 1, child: Text('one'))],
      ),
    ),
    verify: _expectFullyCovered,
  ),
  (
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
    appBar: null,
    floatingActionButton: false,
    open: (WidgetTester tester) async {
      await tester.tap(find.text('one'));
      await tester.pumpAndSettle();
    },
    verify: _expectFullyCovered,
  ),
  (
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
    appBar: null,
    floatingActionButton: false,
    open: (WidgetTester tester) async {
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
  (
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
    floatingActionButton: false,
    open: (WidgetTester tester) async {
      final TestGesture gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: Offset.zero);
      addTearDown(gesture.removePointer);
      await gesture.moveTo(tester.getCenter(find.byIcon(Icons.info)));
      await tester.pumpAndSettle();
      expect(find.text('A long tooltip message'), findsOneWidget);
    },
    verify: _expectNoRegions,
  ),
  (
    description: 'SnackBar over the platform view claims exactly the snack bar rect',
    body: () => _buildPlatformView(1),
    appBar: null,
    floatingActionButton: false,
    open: (WidgetTester tester) async {
      ScaffoldMessenger.of(_bodyKey.currentContext!).showSnackBar(
        SnackBar(
          content: const Text('saved'),
          action: SnackBarAction(label: 'UNDO', onPressed: () {}),
        ),
      );
      await tester.pumpAndSettle();
    },
    verify: _expectRegionsSpanning(find.byType(SnackBar)),
  ),
  (
    description: 'IgnorePointer overlay over the platform view has no regions',
    body: () => Stack(
      children: <Widget>[
        Positioned.fill(child: _buildPlatformView(1)),
        const Positioned.fill(
          child: IgnorePointer(child: ColoredBox(color: Color(0x40FF0000))),
        ),
      ],
    ),
    appBar: null,
    floatingActionButton: false,
    open: null,
    verify: _expectNoRegions,
  ),
  (
    description: 'floating action button over a scrolled list of platform views claims only in the topmost platform view group',
    body: () => ListView.builder(
      itemExtent: 300,
      itemCount: 20,
      itemBuilder: (_, int index) =>
          Padding(padding: const EdgeInsets.all(8), child: _buildPlatformView(index + 1)),
    ),
    appBar: null,
    floatingActionButton: true,
    open: (WidgetTester tester) async {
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
  tearDown(() {
    debugCheckHitTestRegions = false;
    debugEnableHitTestRegionsOnAllPlatforms = false;
  });

  for (final _MaterialScenario scenario in _scenarios) {
    testWidgets(scenario.description, (WidgetTester tester) async {
      _enableHitTestRegions(tester);
      final Float64List? Function() lastAttachedRegions = _captureAttachedRegions();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            appBar: scenario.appBar?.call(),
            floatingActionButton: scenario.floatingActionButton
                ? FloatingActionButton(onPressed: () {}, child: const Icon(Icons.add))
                : null,
            body: SizedBox.expand(key: _bodyKey, child: scenario.body()),
          ),
        ),
      );
      await scenario.open?.call(tester);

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

  // The dialog's Material claims the whole dialog first, so the time picker's
  // AM/PM padding is checked directly against its own hitTest instead of
  // through a platform view payload.
  testWidgets('time picker AM/PM padding claims exactly where its hitTest accepts taps', (
    WidgetTester tester,
  ) async {
    for (final Orientation orientation in Orientation.values) {
      await tester.pumpWidget(
        MaterialApp(
          home: Material(
            child: TimePickerDialog(
              initialTime: const TimeOfDay(hour: 7, minute: 0),
              orientation: orientation,
            ),
          ),
        ),
      );

      // Of the shifted boxes above the AM label, only the AM/PM padding
      // claims a region itself; the others leave claiming to their children.
      RenderShiftedBox? padding;
      var claims = <Rect>[];
      for (
        RenderObject? node = tester.renderObject(find.text('AM'));
        node != null && padding == null;
        node = node.parent
      ) {
        if (node is RenderShiftedBox) {
          final nodeClaims = <Rect>[];
          visitHitTestRegions(node, nodeClaims.add);
          if (nodeClaims.isNotEmpty) {
            padding = node;
            claims = nodeClaims;
          }
        }
      }
      expect(padding, isNotNull, reason: '$orientation');

      const divisions = 24;
      final Size size = padding!.size;
      for (var y = 0; y < divisions; y++) {
        for (var x = 0; x < divisions; x++) {
          final point = Offset(
            size.width * (x + 0.5) / divisions,
            size.height * (y + 0.5) / divisions,
          );
          expect(
            claims.any((Rect rect) => rect.contains(point)),
            padding.hitTest(BoxHitTestResult(), position: point),
            reason: '$orientation at $point with claims $claims',
          );
        }
      }
    }
  });

  // RawChip's opaque Material claims the full chip first, so the inner chip
  // render object's split between label and delete icon is checked directly
  // against its own hitTest instead of through a platform view payload.
  testWidgets(
    'chip render object claims exactly where its hitTest accepts taps across directions and child hit-testability',
    (WidgetTester tester) async {
      final GlobalKey labelKey = GlobalKey();
      final cases =
          <
            ({
              String description,
              Widget Function() buildLabel,
              VoidCallback? onDeleted,
              double? maxWidth,
              bool expectEmpty,
              bool expectFull,
            })
          >[
            (
              description: 'delete-only with non-hitting label',
              buildLabel: () => SizedBox(key: labelKey, width: 40, height: 16),
              onDeleted: () {},
              maxWidth: null,
              expectEmpty: false,
              expectFull: false,
            ),
            (
              description: 'label-only without delete icon',
              buildLabel: () => Text('chip', key: labelKey),
              onDeleted: null,
              maxWidth: null,
              expectEmpty: false,
              expectFull: false,
            ),
            (
              description: 'both label and delete icon hit',
              buildLabel: () => Text('chip', key: labelKey),
              onDeleted: () {},
              maxWidth: null,
              expectEmpty: false,
              expectFull: true,
            ),
            (
              description: 'neither label nor delete icon hits',
              buildLabel: () => SizedBox(key: labelKey, width: 40, height: 16),
              onDeleted: null,
              maxWidth: null,
              expectEmpty: true,
              expectFull: false,
            ),
            (
              description: 'tight width smaller than horizontal padding with delete-only',
              buildLabel: () => SizedBox(key: labelKey, width: 40, height: 16),
              onDeleted: () {},
              maxWidth: 16,
              expectEmpty: false,
              expectFull: false,
            ),
            (
              description: 'tight width smaller than horizontal padding with label-only',
              buildLabel: () => Text('chip', key: labelKey),
              onDeleted: null,
              maxWidth: 16,
              expectEmpty: false,
              expectFull: false,
            ),
          ];

      for (final TextDirection direction in TextDirection.values) {
        for (final c in cases) {
          Widget chipWidget = RawChip(
            key: UniqueKey(),
            padding: const EdgeInsets.fromLTRB(18, 0, 6, 0),
            labelPadding: const EdgeInsets.fromLTRB(10, 0, 8, 0),
            label: c.buildLabel(),
            onDeleted: c.onDeleted,
          );
          if (c.maxWidth != null) {
            chipWidget = ConstrainedBox(
              constraints: BoxConstraints(maxWidth: c.maxWidth!),
              child: chipWidget,
            );
          }
          await tester.pumpWidget(
            MaterialApp(
              home: Directionality(
                textDirection: direction,
                child: Material(
                  child: Align(alignment: Alignment.topLeft, child: chipWidget),
                ),
              ),
            ),
          );

          final chipBox = tester.renderObject(find.byKey(labelKey)).parent! as RenderBox;
          final claims = <Rect>[];
          visitHitTestRegions(chipBox, claims.add);

          final Size size = chipBox.size;
          final caseReason = '$direction ${c.description} (size=$size, claims=$claims)';
          if (c.expectEmpty) {
            expect(claims, isEmpty, reason: caseReason);
          } else if (c.expectFull) {
            expect(claims, <Rect>[Offset.zero & size], reason: caseReason);
          } else if (c.maxWidth == null) {
            expect(claims, hasLength(1), reason: caseReason);
            expect(claims.single.width, greaterThan(0), reason: caseReason);
            expect(claims.single.width, lessThan(size.width), reason: caseReason);
          }

          const divisions = 24;
          for (var y = 0; y < divisions; y++) {
            for (var x = 0; x < divisions; x++) {
              final point = Offset(
                size.width * (x + 0.5) / divisions,
                size.height * (y + 0.5) / divisions,
              );
              expect(
                claims.any((Rect rect) => rect.contains(point)),
                chipBox.hitTest(BoxHitTestResult(), position: point),
                reason: '$caseReason at $point',
              );
            }
          }
        }
      }
    },
  );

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

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox.expand(key: _bodyKey, child: _buildPlatformView(1)),
          ),
        ),
      );
      await _openFromBody(
        tester,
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
  });

  testWidgets(
    'padded Material controls with visual height below 48 claim their full tap target and redirect padding taps',
    (WidgetTester tester) async {
      _enableHitTestRegions(tester);

      var elevatedButtonTaps = 0;
      var rawMaterialButtonTaps = 0;
      final toggledIndices = <int>[];
      var filterChipSelectedCount = 0;
      var filterChipDeletedCount = 0;
      var chipDeletedCount = 0;
      var inputChipDeletedCount = 0;
      var disabledChipDeletedCount = 0;

      Future<void> tapInPadding(Offset point, Rect visualRect) async {
        expect(visualRect.contains(point), isFalse);
        await tester.tapAt(point);
        await tester.pumpAndSettle();
      }

      Future<void> verifyTopAndBottomPaddingTaps(
        Rect controlRect,
        Rect visualRect,
        int Function() readTapCount,
      ) async {
        await tapInPadding(Offset(controlRect.center.dx, controlRect.top + 2), visualRect);
        await tapInPadding(Offset(controlRect.center.dx, controlRect.bottom - 2), visualRect);
        expect(readTapCount(), 2);
      }

      final cases =
          <
            ({
              String description,
              Widget Function() buildControl,
              Finder controlFinder,
              Finder visualFinder,
              Future<void> Function(Rect controlRect, Rect visualRect) verifyInteraction,
            })
          >[
            (
              description: 'ElevatedButton',
              buildControl: () => ElevatedButton(
                style: ElevatedButton.styleFrom(
                  tapTargetSize: MaterialTapTargetSize.padded,
                  visualDensity: VisualDensity.standard,
                  minimumSize: const Size(64, 28),
                  maximumSize: const Size(200, 28),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                onPressed: () => elevatedButtonTaps += 1,
                child: const Text('button'),
              ),
              controlFinder: find.byType(ElevatedButton),
              visualFinder: find.descendant(
                of: find.byType(ElevatedButton),
                matching: find.byType(Material),
              ),
              verifyInteraction: (Rect controlRect, Rect visualRect) =>
                  verifyTopAndBottomPaddingTaps(controlRect, visualRect, () => elevatedButtonTaps),
            ),
            (
              description: 'RawMaterialButton',
              buildControl: () => RawMaterialButton(
                materialTapTargetSize: MaterialTapTargetSize.padded,
                constraints: const BoxConstraints(minWidth: 64, minHeight: 28, maxHeight: 28),
                fillColor: const Color(0xFF2196F3),
                onPressed: () => rawMaterialButtonTaps += 1,
                child: const Text('button'),
              ),
              controlFinder: find.byType(RawMaterialButton),
              visualFinder: find.descendant(
                of: find.byType(RawMaterialButton),
                matching: find.byType(Material),
              ),
              verifyInteraction: (Rect controlRect, Rect visualRect) =>
                  verifyTopAndBottomPaddingTaps(
                    controlRect,
                    visualRect,
                    () => rawMaterialButtonTaps,
                  ),
            ),
            (
              description: 'ToggleButtons',
              buildControl: () => ToggleButtons(
                tapTargetSize: MaterialTapTargetSize.padded,
                constraints: const BoxConstraints(minWidth: 48, minHeight: 28, maxHeight: 28),
                isSelected: const <bool>[true, false],
                onPressed: toggledIndices.add,
                children: const <Widget>[Text('one'), Text('two')],
              ),
              controlFinder: find.byType(ToggleButtons),
              visualFinder: find
                  .descendant(of: find.byType(ToggleButtons), matching: find.byType(TextButton))
                  .first,
              verifyInteraction: (Rect controlRect, Rect visualRect) async {
                final Finder buttons = find.descendant(
                  of: find.byType(ToggleButtons),
                  matching: find.byType(TextButton),
                );
                final Rect firstVisual = tester.getRect(buttons.at(0));
                final Rect secondVisual = tester.getRect(buttons.at(1));
                await tapInPadding(Offset(firstVisual.center.dx, controlRect.top + 2), firstVisual);
                await tapInPadding(
                  Offset(secondVisual.center.dx, controlRect.bottom - 2),
                  secondVisual,
                );
                expect(toggledIndices, <int>[0, 1]);
              },
            ),
            (
              description: 'FilterChip',
              buildControl: () => FilterChip(
                materialTapTargetSize: MaterialTapTargetSize.padded,
                visualDensity: VisualDensity.standard,
                padding: EdgeInsets.zero,
                label: const Text('filter'),
                onSelected: (_) => filterChipSelectedCount += 1,
                onDeleted: () => filterChipDeletedCount += 1,
              ),
              controlFinder: find.byType(FilterChip),
              visualFinder: find.descendant(
                of: find.byType(FilterChip),
                matching: find.byType(Material),
              ),
              verifyInteraction: (Rect controlRect, Rect visualRect) async {
                await tapInPadding(Offset(controlRect.left + 12, controlRect.top + 2), visualRect);
                expect(filterChipSelectedCount, 1);
                expect(filterChipDeletedCount, 0);

                final Offset deleteIconCenter = tester.getCenter(find.byIcon(Icons.clear));
                await tester.tapAt(deleteIconCenter);
                await tester.pumpAndSettle();
                await tapInPadding(Offset(deleteIconCenter.dx, controlRect.bottom - 2), visualRect);
                expect(filterChipSelectedCount, 1);
                expect(filterChipDeletedCount, 2);
              },
            ),
            (
              description: 'Chip with delete icon and non-tappable body',
              buildControl: () => Chip(
                materialTapTargetSize: MaterialTapTargetSize.padded,
                visualDensity: VisualDensity.standard,
                padding: EdgeInsets.zero,
                label: const Text('removable'),
                onDeleted: () => chipDeletedCount += 1,
              ),
              controlFinder: find.byType(Chip),
              visualFinder: find.descendant(of: find.byType(Chip), matching: find.byType(Material)),
              verifyInteraction: (Rect controlRect, Rect visualRect) async {
                await tapInPadding(Offset(controlRect.left + 12, controlRect.top + 2), visualRect);
                expect(chipDeletedCount, 0);

                final Offset deleteIconCenter = tester.getCenter(find.byIcon(Icons.cancel));
                await tester.tapAt(deleteIconCenter);
                await tester.pumpAndSettle();
                await tapInPadding(Offset(deleteIconCenter.dx, controlRect.top + 2), visualRect);
                expect(chipDeletedCount, 2);
              },
            ),
            (
              description: 'InputChip with delete icon and no press handler',
              buildControl: () => InputChip(
                materialTapTargetSize: MaterialTapTargetSize.padded,
                visualDensity: VisualDensity.standard,
                padding: EdgeInsets.zero,
                label: const Text('input'),
                onDeleted: () => inputChipDeletedCount += 1,
              ),
              controlFinder: find.byType(InputChip),
              visualFinder: find.descendant(
                of: find.byType(InputChip),
                matching: find.byType(Material),
              ),
              verifyInteraction: (Rect controlRect, Rect visualRect) async {
                await tapInPadding(Offset(controlRect.left + 12, controlRect.top + 2), visualRect);
                expect(inputChipDeletedCount, 0);

                final Offset deleteIconCenter = tester.getCenter(
                  find.descendant(of: find.byType(InputChip), matching: find.byType(Icon)),
                );
                await tapInPadding(Offset(deleteIconCenter.dx, controlRect.bottom - 2), visualRect);
                expect(inputChipDeletedCount, 1);
              },
            ),
            (
              // A disabled chip still paints an opaque Material that absorbs
              // taps over the platform view, so it claims its full tap target
              // even though deleting does nothing.
              description: 'disabled FilterChip with delete icon',
              buildControl: () => FilterChip(
                materialTapTargetSize: MaterialTapTargetSize.padded,
                visualDensity: VisualDensity.standard,
                padding: EdgeInsets.zero,
                label: const Text('disabled'),
                onSelected: null,
                onDeleted: () => disabledChipDeletedCount += 1,
              ),
              controlFinder: find.byType(FilterChip),
              visualFinder: find.descendant(
                of: find.byType(FilterChip),
                matching: find.byType(Material),
              ),
              verifyInteraction: (Rect controlRect, Rect visualRect) async {
                final Offset deleteIconCenter = tester.getCenter(find.byIcon(Icons.clear));
                await tapInPadding(Offset(deleteIconCenter.dx, controlRect.top + 2), visualRect);
                expect(disabledChipDeletedCount, 0);
              },
            ),
          ];

      for (final c in cases) {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              materialTapTargetSize: MaterialTapTargetSize.padded,
              visualDensity: VisualDensity.standard,
            ),
            home: Scaffold(
              body: Stack(
                children: <Widget>[
                  // Tightly sized around the control so the cross-check's fixed
                  // grid over the platform view samples the padded tap strips.
                  Positioned(
                    left: 80,
                    top: 96,
                    width: 300,
                    height: 56,
                    child: _buildPlatformView(1),
                  ),
                  Positioned(left: 100, top: 100, child: c.buildControl()),
                ],
              ),
            ),
          ),
        );

        final Rect controlRect = tester.getRect(c.controlFinder);
        final Rect visualRect = tester.getRect(c.visualFinder);
        expect(controlRect.height, kMinInteractiveDimension, reason: c.description);
        expect(visualRect.height, lessThan(kMinInteractiveDimension), reason: c.description);

        final List<_HitTestRegionGroup> groups = _lastGroups();
        expect(groups, hasLength(1), reason: c.description);
        expect(groups.single.viewId, 1, reason: c.description);
        _expectRectsSpan(groups.single.rects, controlRect);

        await c.verifyInteraction(controlRect, visualRect);
      }
    },
  );

  testWidgets(
    'RTL chips, narrow centered chips, vertical ToggleButtons, IgnorePointer, and shrinkWrap controls claim exact hit-testable bounds',
    (WidgetTester tester) async {
      _enableHitTestRegions(tester);
      var rtlFilterSelected = 0;
      var rtlFilterDeleted = 0;
      var rtlChipDeleted = 0;
      var narrowPressed = 0;
      var shrinkTaps = 0;
      final verticalToggled = <int>[];

      Future<void> pumpOverPlatformView(
        Widget child, {
        MaterialTapTargetSize tapTargetSize = MaterialTapTargetSize.padded,
        TextDirection textDirection = TextDirection.ltr,
      }) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              materialTapTargetSize: tapTargetSize,
              visualDensity: VisualDensity.standard,
            ),
            home: Directionality(
              textDirection: textDirection,
              child: Scaffold(
                body: Stack(
                  children: <Widget>[
                    Positioned(
                      left: 80,
                      top: 90,
                      width: 300,
                      height: 130,
                      child: _buildPlatformView(1),
                    ),
                    Positioned(left: 100, top: 100, child: child),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      for (final (Widget chip, Finder finder, IconData icon, int Function() readDeletedCount)
          in <(Widget, Finder, IconData, int Function())>[
            (
              FilterChip(
                padding: EdgeInsets.zero,
                label: const Text('filter'),
                onSelected: (_) => rtlFilterSelected += 1,
                onDeleted: () => rtlFilterDeleted += 1,
              ),
              find.byType(FilterChip),
              Icons.clear,
              () => rtlFilterDeleted,
            ),
            (
              Chip(
                padding: EdgeInsets.zero,
                label: const Text('removable'),
                onDeleted: () => rtlChipDeleted += 1,
              ),
              find.byType(Chip),
              Icons.cancel,
              () => rtlChipDeleted,
            ),
          ]) {
        await pumpOverPlatformView(chip, textDirection: TextDirection.rtl);
        final Rect chipRect = tester.getRect(finder);
        final Offset deleteIconCenter = tester.getCenter(find.byIcon(icon));
        expect(deleteIconCenter.dx, lessThan(chipRect.center.dx));
        _expectRectsSpan(_lastGroups().single.rects, chipRect);
        await tester.tapAt(Offset(chipRect.right - 12, chipRect.top + 2));
        await tester.pumpAndSettle();
        expect(readDeletedCount(), 0);
        await tester.tapAt(Offset(deleteIconCenter.dx, chipRect.bottom - 2));
        await tester.pumpAndSettle();
        expect(readDeletedCount(), 1);
      }
      expect(rtlFilterSelected, 1);
      expect(rtlFilterDeleted, 1);
      expect(rtlChipDeleted, 1);

      await pumpOverPlatformView(
        ActionChip(
          padding: EdgeInsets.zero,
          labelPadding: EdgeInsets.zero,
          label: const SizedBox(width: 20, height: 16),
          onPressed: () => narrowPressed += 1,
        ),
      );
      final Rect narrowChipRect = tester.getRect(find.byType(ActionChip));
      final Rect narrowMaterialRect = tester.getRect(
        find.descendant(of: find.byType(ActionChip), matching: find.byType(Material)),
      );
      expect(narrowChipRect.width, kMinInteractiveDimension);
      expect(narrowMaterialRect.width, lessThan(kMinInteractiveDimension));
      _expectRectsSpan(
        _lastGroups().single.rects,
        Rect.fromLTRB(
          narrowMaterialRect.left,
          narrowChipRect.top,
          narrowMaterialRect.right,
          narrowChipRect.bottom,
        ),
      );
      await tester.tapAt(Offset(narrowChipRect.left + 2, narrowChipRect.center.dy));
      await tester.pumpAndSettle();
      expect(narrowPressed, 0);
      await tester.tapAt(Offset(narrowMaterialRect.center.dx, narrowChipRect.top + 2));
      await tester.pumpAndSettle();
      expect(narrowPressed, 1);

      await pumpOverPlatformView(
        ToggleButtons(
          direction: Axis.vertical,
          constraints: const BoxConstraints.tightFor(width: 28, height: 48),
          isSelected: const <bool>[true, false],
          onPressed: verticalToggled.add,
          children: const <Widget>[Text('1'), Text('2')],
        ),
      );
      final Rect verticalToggleRect = tester.getRect(find.byType(ToggleButtons));
      final Finder buttons = find.descendant(
        of: find.byType(ToggleButtons),
        matching: find.byType(TextButton),
      );
      expect(verticalToggleRect.width, kMinInteractiveDimension);
      expect(tester.getRect(buttons.at(0)).width, lessThan(kMinInteractiveDimension));
      _expectRectsSpan(_lastGroups().single.rects, verticalToggleRect);
      await tester.tapAt(Offset(verticalToggleRect.left + 2, tester.getCenter(buttons.at(0)).dy));
      await tester.pumpAndSettle();
      await tester.tapAt(Offset(verticalToggleRect.right - 2, tester.getCenter(buttons.at(1)).dy));
      await tester.pumpAndSettle();
      expect(verticalToggled, <int>[0, 1]);

      List<(Widget, Finder)> controls(MaterialTapTargetSize size) => <(Widget, Finder)>[
        (
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              tapTargetSize: size,
              minimumSize: const Size(64, 28),
              maximumSize: const Size(200, 28),
            ),
            onPressed: () => shrinkTaps += 1,
            child: const Text('b'),
          ),
          find.byType(ElevatedButton),
        ),
        (
          RawMaterialButton(
            materialTapTargetSize: size,
            constraints: const BoxConstraints.tightFor(width: 64, height: 28),
            onPressed: () => shrinkTaps += 1,
            child: const Text('b'),
          ),
          find.byType(RawMaterialButton),
        ),
        (
          ToggleButtons(
            tapTargetSize: size,
            constraints: const BoxConstraints.tightFor(width: 48, height: 28),
            isSelected: const <bool>[false],
            onPressed: (_) => shrinkTaps += 1,
            children: const <Widget>[Text('1')],
          ),
          find.byType(ToggleButtons),
        ),
        (
          FilterChip(
            materialTapTargetSize: size,
            padding: EdgeInsets.zero,
            label: const Text('c'),
            onSelected: (_) => shrinkTaps += 1,
          ),
          find.byType(FilterChip),
        ),
      ];
      for (final (Widget control, Finder _) in controls(MaterialTapTargetSize.padded)) {
        await pumpOverPlatformView(IgnorePointer(child: control));
        expect(_lastGroups().single.rects, isEmpty);
      }
      for (final (Widget control, Finder finder) in controls(MaterialTapTargetSize.shrinkWrap)) {
        await pumpOverPlatformView(control, tapTargetSize: MaterialTapTargetSize.shrinkWrap);
        final Rect controlRect = tester.getRect(finder);
        expect(controlRect.height, lessThan(kMinInteractiveDimension));
        _expectRectsSpan(_lastGroups().single.rects, controlRect);
        await tester.tapAt(Offset(controlRect.center.dx, controlRect.top - 4));
        await tester.pumpAndSettle();
        expect(shrinkTaps, 0);
      }
    },
  );

  // Web test shards run many test files in one process, so the helpers and the
  // tearDown above must leave the automatic pointer interceptor flag as they
  // found it instead of forcing it off.
  group('with automatic pointer interceptors initially enabled', () {
    late bool originalFlag;
    setUpAll(() {
      originalFlag = isAutomaticPointerInterceptorsEnabled;
      isAutomaticPointerInterceptorsEnabled = true;
    });
    tearDownAll(() {
      isAutomaticPointerInterceptorsEnabled = originalFlag;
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

    // Relies on declaration order: runs right after the previous test, whose
    // teardown restores the flag, so only the file-level tearDown can clear it.
    test('the file-level tearDown leaves the initially enabled flag enabled', () {
      expect(isAutomaticPointerInterceptorsEnabled, isTrue);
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
