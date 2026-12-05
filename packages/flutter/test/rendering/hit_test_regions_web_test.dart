// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

@TestOn('chrome')
library;

import 'dart:ui_web' as ui_web;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/src/foundation/_features.dart';
import 'package:flutter/src/rendering/hit_test_regions.dart';
import 'package:flutter_test/flutter_test.dart';

import '../services/fake_platform_views.dart';
import 'rendering_tester.dart';

RenderBox _at(Rect rect, RenderBox child) {
  child.parentData = StackParentData()
    ..left = rect.left
    ..top = rect.top
    ..width = rect.width
    ..height = rect.height;
  return child;
}

PlatformViewRenderBox _platformView(int viewId) {
  return PlatformViewRenderBox(
    controller: FakePlatformViewController(viewId),
    hitTestBehavior: PlatformViewHitTestBehavior.opaque,
    gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
  );
}

ViewConfiguration _viewConfiguration({double devicePixelRatio = 1.0}) {
  final logicalConstraints = BoxConstraints.tight(const Size(800.0, 600.0));
  return ViewConfiguration(
    logicalConstraints: logicalConstraints,
    physicalConstraints: logicalConstraints * devicePixelRatio,
    devicePixelRatio: devicePixelRatio,
  );
}

void main() {
  final TestRenderingFlutterBinding binding = TestRenderingFlutterBinding.ensureInitialized();
  late ViewConfiguration initialConfiguration;
  late bool initialInterceptorsEnabled;
  late bool initialEnableHitTestRegionsOnAllPlatforms;

  setUp(() {
    initialInterceptorsEnabled = isAutomaticPointerInterceptorsEnabled;
    initialEnableHitTestRegionsOnAllPlatforms = debugEnableHitTestRegionsOnAllPlatforms;
    initialConfiguration = binding.renderView.configuration;
    binding.renderView.configuration = _viewConfiguration();
    debugEnableHitTestRegionsOnAllPlatforms = true;
    isAutomaticPointerInterceptorsEnabled = true;
  });

  tearDown(() {
    binding.renderView.child = null;
    flushHitTestRegions(binding.rootPipelineOwner);
    isAutomaticPointerInterceptorsEnabled = initialInterceptorsEnabled;
    debugEnableHitTestRegionsOnAllPlatforms = initialEnableHitTestRegionsOnAllPlatforms;
    debugIsInvisiblePlatformViewOverride = null;
    binding.renderView.configuration = initialConfiguration;
  });

  test('isInvisiblePlatformView queries dart:ui_web PlatformViewManager on Chrome', () async {
    expect(debugIsInvisiblePlatformViewOverride, isNull);

    // Register the flutterTester environment restore before 'dispose'
    // teardowns so LIFO teardown still delivers 'dispose' while platform
    // messages are enabled.
    addTearDown(() => ui_web.TestEnvironment.setUp(const ui_web.TestEnvironment.flutterTester()));
    ui_web.TestEnvironment.setUp(const ui_web.TestEnvironment.production());

    final int invisibleViewId = platformViewsRegistry.getNextPlatformViewId();
    final int visibleViewId = platformViewsRegistry.getNextPlatformViewId();
    final int unknownViewId = platformViewsRegistry.getNextPlatformViewId();

    await SystemChannels.platform_views.invokeMethod<void>('create', <String, Object>{
      'id': invisibleViewId,
      'viewType': ui_web.PlatformViewRegistry.defaultInvisibleViewType,
      'params': <String, Object>{'tagName': 'div'},
    });
    addTearDown(() => SystemChannels.platform_views.invokeMethod<void>('dispose', invisibleViewId));

    await SystemChannels.platform_views.invokeMethod<void>('create', <String, Object>{
      'id': visibleViewId,
      'viewType': ui_web.PlatformViewRegistry.defaultVisibleViewType,
      'params': <String, Object>{'tagName': 'div'},
    });
    addTearDown(() => SystemChannels.platform_views.invokeMethod<void>('dispose', visibleViewId));

    expect(isInvisiblePlatformView(invisibleViewId), isTrue);
    expect(isInvisiblePlatformView(visibleViewId), isFalse);
    expect(isInvisiblePlatformView(unknownViewId), isFalse);

    // An invisible platform view alone leaves hasAttachedPlatformViews false
    // and skips the walk without using any test override.
    final invisibleOnlyRoot = RenderStack(
      textDirection: TextDirection.ltr,
      children: <RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(invisibleViewId)),
        _at(
          const Rect.fromLTWH(10, 10, 80, 40),
          RenderPointerListener(behavior: HitTestBehavior.opaque),
        ),
      ],
    );
    layout(invisibleOnlyRoot, phase: EnginePhase.composite);
    expect(attachedPlatformViewsFor(binding.rootPipelineOwner), hasLength(1));
    expect(hasAttachedPlatformViews(binding.rootPipelineOwner), isFalse);
    expect(debugLastHitTestRegionsFor(binding.rootPipelineOwner), isNull);
    expect(computeHitTestRegions(invisibleOnlyRoot), isNull);

    // Adding a visible platform view enables the walk and records only the
    // visible view's group.
    final mixedRoot = RenderStack(
      textDirection: TextDirection.ltr,
      children: <RenderBox>[
        _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(invisibleViewId)),
        _at(const Rect.fromLTWH(0, 0, 200, 200), _platformView(visibleViewId)),
        _at(
          const Rect.fromLTWH(10, 10, 80, 40),
          RenderPointerListener(behavior: HitTestBehavior.opaque),
        ),
      ],
    );
    layout(mixedRoot, phase: EnginePhase.composite);
    expect(attachedPlatformViewsFor(binding.rootPipelineOwner), hasLength(2));
    expect(hasAttachedPlatformViews(binding.rootPipelineOwner), isTrue);
    expect(
      debugLastHitTestRegionsFor(binding.rootPipelineOwner),
      Float64List.fromList(<double>[visibleViewId.toDouble(), 1.0, 10.0, 10.0, 90.0, 50.0]),
    );
  });
}
