// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// The internal hit-test region pass, which computes where Flutter content
/// that accepts pointer events paints on top of platform views.
///
/// This library is not exported from `package:flutter/rendering.dart`. The
/// pass only runs while the internal [isAutomaticPointerInterceptorsEnabled]
/// feature flag (in `package:flutter/src/foundation/_features.dart`) is on,
/// and only on the web (or in tests that enable
/// [debugEnableHitTestRegionsOnAllPlatforms]).
///
/// [PlatformViewRenderBox]es register themselves with the [PipelineOwner] they
/// are attached to through [registerAttachedPlatformView] and
/// [unregisterAttachedPlatformView], and [RenderView.compositeFrame] calls
/// [flushViewHitTestRegions] after building each view's scene. The render tree
/// of a pipeline owner without visible, interceptable platform views attached
/// is never walked.
///
/// @docImport 'package:flutter/services.dart';
/// @docImport 'package:flutter/widgets.dart';
///
/// @docImport 'flow.dart';
library;

import 'dart:collection';
import 'dart:ui' as ui show Scene;

import 'package:flutter/foundation.dart';
import 'package:vector_math/vector_math_64.dart';

import '../foundation/_features.dart';
import '_hit_test_regions_io.dart'
    if (dart.library.js_interop) '_hit_test_regions_web.dart'
    as hit_test_regions_platform;
import 'box.dart';
import 'custom_paint.dart';
import 'debug.dart';
import 'object.dart';
import 'platform_view.dart';
import 'proxy_box.dart';
import 'proxy_sliver.dart';
import 'sliver.dart';
import 'sliver_group.dart';
import 'sliver_multi_box_adaptor.dart';
import 'sliver_padding.dart';
import 'stack.dart';
import 'view.dart';
import 'viewport.dart';

/// Whether the hit-test region pass can run on the current platform.
///
/// True on the web, and on other platforms while
/// [debugEnableHitTestRegionsOnAllPlatforms] is true in debug builds. The debug
/// flag is only read inside an assert, so release builds do not depend on it.
@internal
bool get hitTestRegionsSupportedOnPlatform {
  bool supported = kIsWeb;
  assert(() {
    supported = supported || debugEnableHitTestRegionsOnAllPlatforms;
    return true;
  }());
  return supported;
}

const Object _finalizerToken = Object();

// The interceptable (non-transparent) platform views attached to each
// pipeline owner, not counting those attached to its child pipeline owners.
final Expando<Set<PlatformViewRenderBox>> _attachedPlatformViews =
    Expando<Set<PlatformViewRenderBox>>('attached platform views');

// Fast-path count of pipeline owners with non-empty registrations so
// [hasAttachedPlatformViews] avoids an Expando (JS WeakMap) lookup when no
// interceptable platform view is attached. Paired with a [Finalizer] so an
// owner collected without detaching its platform views does not leak the count.
int _attachedPlatformViewOwnerCount = 0;
final Finalizer<Object> _attachedPlatformViewsFinalizer = Finalizer<Object>((_) {
  if (_attachedPlatformViewOwnerCount > 0) {
    _attachedPlatformViewOwnerCount -= 1;
  }
});

// The payload computed by the most recent pass over each root render object
// (the RenderView in production), or null if it was cleared.
final Expando<Float64List> _lastHitTestRegions = Expando<Float64List>('hit-test regions');

// Fast-path count of cached non-null payloads so [_flushHitTestRegionsForRoot]
// and [clearHitTestRegionsForRoot] avoid touching the Expando (JS WeakMap) on
// every frame while the pass is disabled or idle. Paired with a [Finalizer] so
// a root collected without detaching does not leak the count.
int _cachedHitTestRegionCount = 0;
final Finalizer<Object> _lastHitTestRegionsFinalizer = Finalizer<Object>((_) {
  if (_cachedHitTestRegionCount > 0) {
    _cachedHitTestRegionCount -= 1;
  }
});

/// Records that [platformView], which is not
/// [PlatformViewHitTestBehavior.transparent], is attached to [owner].
///
/// Called by [PlatformViewRenderBox] when it is attached, or when it stops
/// being transparent while attached. It must not already be registered.
@internal
void registerAttachedPlatformView(PipelineOwner owner, PlatformViewRenderBox platformView) {
  Set<PlatformViewRenderBox>? platformViews = _attachedPlatformViews[owner];
  if (platformViews == null) {
    platformViews = HashSet<PlatformViewRenderBox>.identity();
    _attachedPlatformViews[owner] = platformViews;
    _attachedPlatformViewOwnerCount += 1;
    _attachedPlatformViewsFinalizer.attach(owner, _finalizerToken, detach: owner);
  }
  final bool added = platformViews.add(platformView);
  assert(added, '$platformView is already registered with $owner.');
}

/// Records that [platformView] is no longer an interceptable platform view
/// attached to [owner].
///
/// Called by [PlatformViewRenderBox] before it is detached, or when it becomes
/// [PlatformViewHitTestBehavior.transparent] while attached. It must have been
/// registered with [registerAttachedPlatformView].
@internal
void unregisterAttachedPlatformView(PipelineOwner owner, PlatformViewRenderBox platformView) {
  final Set<PlatformViewRenderBox>? platformViews = _attachedPlatformViews[owner];
  final bool removed = platformViews?.remove(platformView) ?? false;
  assert(removed, '$platformView is not registered with $owner.');
  if (platformViews != null && platformViews.isEmpty) {
    _attachedPlatformViews[owner] = null;
    _attachedPlatformViewsFinalizer.detach(owner);
    _attachedPlatformViewOwnerCount -= 1;
  }
}

/// Whether any visible, interceptable (non-transparent) platform view is
/// attached to [owner] (not counting those attached to its child pipeline
/// owners).
@internal
bool hasAttachedPlatformViews(PipelineOwner? owner) {
  if (owner == null || _attachedPlatformViewOwnerCount == 0) {
    return false;
  }
  final Set<PlatformViewRenderBox>? platformViews = _attachedPlatformViews[owner];
  if (platformViews == null || platformViews.isEmpty) {
    return false;
  }
  for (final PlatformViewRenderBox view in platformViews) {
    if (!isInvisiblePlatformView(view.controller.viewId)) {
      return true;
    }
  }
  return false;
}

/// Requests a visual update on [owner] so the hit-test regions over platform
/// views are recomputed on the next frame.
///
/// Called when a render object's hit-testing configuration changes in a way
/// that affects the hit-test regions computed over platform views without
/// otherwise needing a new frame (for example, toggling
/// [RenderIgnorePointer.ignoring] or [RenderAbsorbPointer.absorbing]).
///
/// Does nothing if the internal [isAutomaticPointerInterceptorsEnabled] feature
/// flag is off, if the hit-test region pass is not supported on the current
/// platform, or if no visible, interceptable platform view is attached to
/// [owner].
@internal
void requestHitTestRegionsUpdate(PipelineOwner? owner) {
  if (hitTestRegionsSupportedOnPlatform &&
      isAutomaticPointerInterceptorsEnabled &&
      hasAttachedPlatformViews(owner)) {
    owner!.requestVisualUpdate();
  }
}

/// The interceptable (non-transparent) platform views attached to [owner]
/// (not counting those attached to its child pipeline owners).
@visibleForTesting
Iterable<PlatformViewRenderBox> attachedPlatformViewsFor(PipelineOwner owner) {
  final Set<PlatformViewRenderBox>? platformViews = _attachedPlatformViews[owner];
  if (platformViews == null) {
    return const <PlatformViewRenderBox>[];
  }
  return UnmodifiableSetView<PlatformViewRenderBox>(platformViews);
}

/// Clears any cached hit-test regions for [root].
///
/// Called by [RenderView.detach] so unmounted or reused views do not retain
/// stale payloads or prevent the idle fast path from short-circuiting.
@internal
void clearHitTestRegionsForRoot(RenderObject root) {
  if (_cachedHitTestRegionCount > 0 && _lastHitTestRegions[root] != null) {
    _lastHitTestRegions[root] = null;
    _lastHitTestRegionsFinalizer.detach(root);
    _cachedHitTestRegionCount -= 1;
  }
}

int _countVisiblePlatformViews(Set<PlatformViewRenderBox> platformViews) {
  var visibleCount = 0;
  for (final view in platformViews) {
    if (!isInvisiblePlatformView(view.controller.viewId)) {
      visibleCount += 1;
    }
  }
  return visibleCount;
}

// Recomputes (or clears) the cached payload for [root], which belongs to
// [owner], and returns the resulting payload.
Float64List? _flushHitTestRegionsForRoot(PipelineOwner owner, RenderObject? root) {
  if (root == null) {
    return null;
  }
  Float64List? regions;
  var visiblePlatformViews = 0;
  if (isAutomaticPointerInterceptorsEnabled && _attachedPlatformViewOwnerCount > 0) {
    final Set<PlatformViewRenderBox>? attached = _attachedPlatformViews[owner];
    if (attached != null && attached.isNotEmpty) {
      visiblePlatformViews = _countVisiblePlatformViews(attached);
    }
  }
  if (visiblePlatformViews > 0) {
    if (!kReleaseMode) {
      FlutterTimeline.startSync('HIT TEST REGIONS');
    }
    try {
      regions = computeHitTestRegions(root, totalVisiblePlatformViews: visiblePlatformViews);
    } finally {
      if (!kReleaseMode) {
        FlutterTimeline.finishSync();
      }
    }
  }
  if (regions == null) {
    clearHitTestRegionsForRoot(root);
    return null;
  }
  final Float64List? previous = _lastHitTestRegions[root];
  if (_float64ListEquals(regions, previous)) {
    return previous;
  }
  if (previous == null) {
    _cachedHitTestRegionCount += 1;
    _lastHitTestRegionsFinalizer.attach(root, _finalizerToken, detach: root);
  }
  _lastHitTestRegions[root] = regions;
  return regions;
}

// Monomorphic equality check to avoid generic List<T> double boxing under
// dart2wasm.
bool _float64ListEquals(Float64List a, Float64List? b) {
  if (b == null || a.length != b.length) {
    return false;
  }
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}

/// Computes the hit-test regions that overlap the visible, interceptable
/// platform views attached to [owner] in [view], caches the encoded payload for
/// [view] (reusing the previous [Float64List] reference when values are
/// unchanged so the engine can take an `O(1)` identity fast path), and attaches
/// it to [scene].
///
/// Called by [RenderView.compositeFrame] immediately after building [scene]
/// and before rendering it, so that render objects whose paint depends on
/// layers resolved while building the scene (such as followers of a
/// `LayerLink`) are in their current-frame position. Attaching the payload
/// directly to [scene] pairs it atomically with that frame in the web engine's
/// render queue.
///
/// Clears the cached payload and attaches `null` instead if the internal
/// [isAutomaticPointerInterceptorsEnabled] feature flag is off, if no visible,
/// interceptable platform view is attached to [owner], or if
/// [computeHitTestRegions] returns null. Does nothing if [owner] is null, and
/// does not recurse into child pipeline owners (each view flushes its own).
@internal
void flushViewHitTestRegions(PipelineOwner? owner, RenderView view, ui.Scene scene) {
  if (owner == null) {
    return;
  }
  assert(view.owner == owner);
  final Float64List? regions = _flushHitTestRegionsForRoot(owner, view);
  attachHitTestRegionsToScene(scene, regions);
}

/// Computes (or clears, as described in [flushViewHitTestRegions]) the cached
/// hit-test regions for the root render object of [owner] and, recursively, of
/// all of its child pipeline owners.
///
/// Child pipeline owners are always visited, since in a multi-view app the
/// root pipeline owner has no render tree of its own. During frame
/// production, [RenderView.compositeFrame] calls [flushViewHitTestRegions] for
/// each view instead.
@visibleForTesting
void flushHitTestRegions(PipelineOwner owner) {
  _flushHitTestRegionsForRoot(owner, owner.rootNode);
  owner.visitChildren(flushHitTestRegions);
}

/// The payload cached by the most recent pass over the root render object of
/// [owner], or null if there is none.
///
/// If no payload is cached for [owner]'s root render object (for example,
/// because [owner] is the root pipeline owner of a multi-view app and has no
/// render tree), this returns the first non-null payload of its child pipeline
/// owners, searched recursively.
///
/// See [computeHitTestRegions] for the encoding of the payload.
@visibleForTesting
Float64List? debugLastHitTestRegionsFor(PipelineOwner owner) {
  final RenderObject? root = owner.rootNode;
  Float64List? regions = root == null ? null : _lastHitTestRegions[root];
  if (regions == null) {
    owner.visitChildren((PipelineOwner child) {
      regions ??= debugLastHitTestRegionsFor(child);
    });
  }
  return regions;
}

/// Test override for [isInvisiblePlatformView].
///
/// Only consulted when [kDebugMode] is true. Reset to `null` in test teardown.
@visibleForTesting
bool Function(int viewId)? debugIsInvisiblePlatformViewOverride;

/// Test override for [attachHitTestRegionsToScene].
///
/// Only consulted when [kDebugMode] is true. Reset to `null` in test teardown.
@visibleForTesting
void Function(ui.Scene scene, Float64List? regions)? debugAttachHitTestRegionsToSceneOverride;

/// Returns whether the platform view with [viewId] is marked invisible
/// (`isVisible: false`) by the web platform view registry.
@internal
bool isInvisiblePlatformView(int viewId) {
  if (kDebugMode && debugIsInvisiblePlatformViewOverride != null) {
    return debugIsInvisiblePlatformViewOverride!(viewId);
  }
  return hit_test_regions_platform.isInvisiblePlatformView(viewId);
}

/// Attaches [regions] to [scene] on the web so the engine pairs them
/// atomically with [scene] when rendering.
///
/// Passing `null` clears any regions previously attached to [scene]. This is a
/// no-op on non-web platforms.
@internal
void attachHitTestRegionsToScene(ui.Scene scene, Float64List? regions) {
  if (kDebugMode && debugAttachHitTestRegionsToSceneOverride != null) {
    debugAttachHitTestRegionsToSceneOverride!(scene, regions);
    return;
  }
  hit_test_regions_platform.attachHitTestRegionsToScene(scene, regions);
}

/// Signature for a function that is called with each rectangle in which a
/// [RenderBox] accepts pointer events.
///
/// The `localRect` is in the coordinate space of the render box that reports
/// it, and is clipped neither to that render box's bounds nor to any
/// ancestor's clip.
///
/// Used by [registerHitTestRegionVisitor] and
/// [registerPostOrderHitTestRegionVisitor]. Callbacks must invoke this
/// synchronously before returning and must not retain it or re-enter
/// [computeHitTestRegions]. Empty, inverted, or non-finite rectangles are
/// ignored; [Rect.largest] is finite and accepted.
@internal
typedef HitTestRegionVisitor = void Function(Rect localRect);

// Maximum number of uncovered remainder rects tracked per platform view group.
// Keeping this small caps per-claim work to O(1) while covering common layouts
// (top bar + body, side rail + content, dialogs, split panes, and several
// small overlays); when splitting a rect would exceed the cap, that rect is
// left unsplit so `uncoveredRects` remains a conservative superset of the true
// uncovered area.
const int _maxUncoveredRectsPerPlatformView = 8;

/// The hit-test regions collected for a single [PlatformViewRenderBox].
///
/// One group is created for every painted, visible, non-transparent platform
/// view whose clipped [platformViewRect] is finite and non-empty during the
/// paint-order walk in [computeHitTestRegions].
///
/// * [viewId] is the [PlatformViewController.viewId] of the platform view, so
///   the engine can tell which platform view the regions sit on top of.
/// * [platformViewRect] is the platform view's bounds in the root coordinate
///   space, intersected with any ancestor paint clip and, when the walk root is
///   a configured [RenderView], the view's physical bounds (clamped to its
///   transformed logical bounds), but not ancestor [RenderBox] hit-test bounds,
///   since the browser still delivers pointer events to the visible DOM
///   element. Always finite and non-empty (platform views whose clipped bounds
///   are empty or non-finite do not create a group). It initializes
///   [uncoveredRects] and is used by [_DebugHitTestRegionVerifier].
/// * [rects] are the regions, in the root coordinate space, of the render
///   boxes painted after this platform view (and before the next one) that
///   overlap an uncovered portion of a platform view and accept pointer events.
/// * [uncoveredRects] tracks a conservative superset of the portion of
///   [platformViewRect] not yet covered by claimed regions painted after this
///   platform view, capped at [_maxUncoveredRectsPerPlatformView] rectangles.
/// * [minRectWidth], [minRectHeight], [maxRectWidth], and [maxRectHeight] track
///   the minimum and maximum dimensions of the rectangles currently in [rects]
///   (initialized to [double.infinity] and `0.0` respectively when [rects] is
///   empty) so same-group containment deduplication can skip forward or
///   backward scans when [rects] cannot contain or be contained by a new claim.
class _PlatformViewHitTestGroup {
  _PlatformViewHitTestGroup({required this.viewId, required this.platformViewRect})
    : uncoveredRects = <Rect>[platformViewRect];

  final int viewId;
  final Rect platformViewRect;
  final List<Rect> rects = <Rect>[];
  final List<Rect> uncoveredRects;
  double minRectWidth = double.infinity;
  double minRectHeight = double.infinity;
  double maxRectWidth = 0.0;
  double maxRectHeight = 0.0;
}

// Per-render-object hit-test region overrides registered by render objects
// outside `rendering/` or those with library-private state (such as
// `RenderFlow`, `_RenderTheater`, and `RenderTwoDimensionalViewport`).
class _HitTestRegionHooks {
  bool Function()? hitTestsChildren;
  void Function(RenderObjectVisitor visitor)? visitChildrenInPaintOrder;
  bool Function()? hitTestsChildrenOutsideBounds;
  void Function(HitTestRegionVisitor visitor)? visitHitTestRegions;
  void Function(HitTestRegionVisitor visitor)? visitPostOrderHitTestRegions;
}

final Expando<_HitTestRegionHooks> _hitTestRegionHooks = Expando<_HitTestRegionHooks>(
  '_hitTestRegionHooks',
);

// Fast-path flags so [computeHitTestRegions], the standalone dispatch
// forwarders, and [_DebugHitTestRegionVerifier] skip Expando (JS WeakMap)
// lookups until a matching hook is registered. Once [_hasHitTestRegionHooks] is
// true, [computeHitTestRegions] looks up each visited non-platform-view render
// object once and passes the result to the internal dispatch helpers, each of
// which also short-circuits on its per-hook flag.
bool _hasHitTestRegionHooks = false;
bool _hasHitTestsChildrenHooks = false;
bool _hasPaintOrderHooks = false;
bool _hasOutsideBoundsHooks = false;
bool _hasVisitRegionsHooks = false;
bool _hasPostOrderHooks = false;

_HitTestRegionHooks _ensureHooksFor(RenderObject node) {
  _hasHitTestRegionHooks = true;
  return _hitTestRegionHooks[node] ??= _HitTestRegionHooks();
}

/// Registers whether pointer events can reach [node]'s children, to be used by
/// [computeHitTestRegions].
///
/// Render objects outside `rendering/` whose child hit-testing behavior cannot
/// be handled by top-level dispatch in this library call this in their
/// constructor instead of adding override points to [RenderObject]. A
/// registered callback takes precedence over built-in dispatch.
///
/// This is a no-op outside the web in profile and release builds so non-web
/// AOT builds can tree-shake hit-test region tracking.
@internal
void registerHitTestRegionChildrenFilter(RenderObject node, bool Function() hitTestsChildren) {
  if (!kIsWeb && !kDebugMode) {
    return;
  }
  _hasHitTestsChildrenHooks = true;
  _ensureHooksFor(node).hitTestsChildren = hitTestsChildren;
}

/// Registers a paint-order child visitor for [node] to be used by
/// [computeHitTestRegions].
///
/// Render objects outside `rendering/` (such as `_RenderTheater` and
/// [RenderTwoDimensionalViewport]) and render objects whose paint order relies
/// on library-private state (such as [RenderFlow]) call this in their
/// constructor instead of adding override points to [RenderObject]. A
/// registered callback takes precedence over built-in dispatch.
///
/// This is a no-op outside the web in profile and release builds so non-web
/// AOT builds can tree-shake hit-test region tracking.
@internal
void registerHitTestRegionPaintOrderVisitor(
  RenderObject node,
  void Function(RenderObjectVisitor visitor) visitor,
) {
  if (!kIsWeb && !kDebugMode) {
    return;
  }
  _hasPaintOrderHooks = true;
  _ensureHooksFor(node).visitChildrenInPaintOrder = visitor;
}

/// Registers whether [node]'s children can receive pointer events at positions
/// outside of [node]'s bounds, to be used by [computeHitTestRegions].
///
/// Render boxes outside `rendering/` whose `hitTest` forwards hits to children
/// without checking [RenderBox.size] call this in their constructor instead of
/// adding override points to [RenderBox]. A registered callback takes
/// precedence over built-in dispatch.
///
/// This is a no-op outside the web in profile and release builds so non-web
/// AOT builds can tree-shake hit-test region tracking.
@internal
void registerHitTestRegionOutsideBoundsFilter(
  RenderBox node,
  bool Function() hitTestsChildrenOutsideBounds,
) {
  if (!kIsWeb && !kDebugMode) {
    return;
  }
  _hasOutsideBoundsHooks = true;
  _ensureHooksFor(node).hitTestsChildrenOutsideBounds = hitTestsChildrenOutsideBounds;
}

/// Registers a pre-order hit-test region visitor for [node] to be used by
/// [computeHitTestRegions].
///
/// Render boxes outside `rendering/` whose hit-testable regions differ from
/// their bounds call this in their constructor instead of adding override
/// points to [RenderBox]. The visitor should report unclipped rectangles in
/// [node]'s local coordinate space and takes precedence over built-in dispatch.
///
/// This is a no-op outside the web in profile and release builds so non-web
/// AOT builds can tree-shake hit-test region tracking.
@internal
void registerHitTestRegionVisitor(
  RenderBox node,
  void Function(HitTestRegionVisitor visitor) visitor,
) {
  if (!kIsWeb && !kDebugMode) {
    return;
  }
  _hasVisitRegionsHooks = true;
  _ensureHooksFor(node).visitHitTestRegions = visitor;
}

/// Registers a post-order hit-test region visitor for [node] to be used by
/// [computeHitTestRegions].
///
/// Render boxes outside `rendering/` that claim pointer events on top of their
/// subtree (after descendants are visited) call this in their constructor
/// instead of adding override points to [RenderBox]. The visitor should report
/// unclipped rectangles in [node]'s local coordinate space and takes precedence
/// over built-in dispatch.
///
/// This is a no-op outside the web in profile and release builds so non-web
/// AOT builds can tree-shake hit-test region tracking.
@internal
void registerPostOrderHitTestRegionVisitor(
  RenderBox node,
  void Function(HitTestRegionVisitor visitor) visitor,
) {
  if (!kIsWeb && !kDebugMode) {
    return;
  }
  _hasPostOrderHooks = true;
  _ensureHooksFor(node).visitPostOrderHitTestRegions = visitor;
}

// Whether pointer events can reach [node]'s children.
//
// [hooks] must be the result of looking up [node] in [_hitTestRegionHooks]
// (or null if [node] has none); this function never looks it up itself.
bool _hitTestsChildrenFor(RenderObject node, {required _HitTestRegionHooks? hooks}) {
  final bool Function()? hook = _hasHitTestsChildrenHooks ? hooks?.hitTestsChildren : null;
  if (hook != null) {
    return hook();
  }
  return switch (node) {
    RenderIgnorePointer() => !node.ignoring,
    RenderAbsorbPointer() => !node.absorbing,
    RenderSliverIgnorePointer() => !node.ignoring,
    _ => true,
  };
}

// Whether [node]'s children can receive pointer events at positions outside
// of [node]'s bounds (because [node]'s `hitTest` does not check `size`).
//
// [hooks] must be the result of looking up [node] in [_hitTestRegionHooks]
// (or null if [node] has none); this function never looks it up itself.
bool _hitTestsChildrenOutsideBoundsFor(RenderBox node, {required _HitTestRegionHooks? hooks}) {
  final bool Function()? hook = _hasOutsideBoundsHooks
      ? hooks?.hitTestsChildrenOutsideBounds
      : null;
  if (hook != null) {
    return hook();
  }
  return switch (node) {
    RenderTransform() || RenderFractionalTranslation() || RenderFollowerLayer() => true,
    _ => false,
  };
}

/// Whether [node]'s children can receive pointer events at positions outside of
/// [node]'s bounds.
@visibleForTesting
bool hitTestsChildrenOutsideBoundsFor(RenderBox node) {
  return _hitTestsChildrenOutsideBoundsFor(
    node,
    hooks: _hasOutsideBoundsHooks ? _hitTestRegionHooks[node] : null,
  );
}

// Calls [visitor] with each unclipped local rectangle in which [node] itself
// accepts pointer events before its descendants are visited.
//
// [node] must be laid out (`hasSize`), and [hooks] must be the result of
// looking up [node] in [_hitTestRegionHooks] (or null if [node] has none);
// this function never looks it up itself.
void _visitHitTestRegionsFor(
  RenderBox node,
  HitTestRegionVisitor visitor, {
  required _HitTestRegionHooks? hooks,
}) {
  assert(node.hasSize);
  final void Function(HitTestRegionVisitor visitor)? hook = _hasVisitRegionsHooks
      ? hooks?.visitHitTestRegions
      : null;
  if (hook != null) {
    hook(visitor);
    return;
  }
  switch (node) {
    // When not opaque, RenderMouseRegion lets pointer events through to what is
    // painted behind it (hitTest returns false even though hitTestSelf is
    // true), so claiming its bounds would steal pointer events from a platform
    // view behind it. Its children are visited separately and still claim their
    // own regions.
    case RenderMouseRegion(opaque: false):
    // When absorbing, RenderAbsorbPointer.hitTest returns
    // size.contains(position) without calling hitTestSelf (its claim runs
    // post-order in _visitPostOrderHitTestRegionsFor). When ignoring,
    // RenderIgnorePointer.hitTest returns false without calling hitTestSelf.
    // Skip pre-order hitTestSelf so subclasses do not claim while gated.
    case RenderAbsorbPointer(absorbing: true):
    case RenderIgnorePointer(ignoring: true):
      return;
  }
  if (!node.size.isEmpty &&
      // ignore: invalid_use_of_protected_member
      node.hitTestSelf(node.size.center(Offset.zero))) {
    visitor(Offset.zero & node.size);
  }
}

// Calls [visitor] with each unclipped local rectangle in which [node] accepts
// pointer events on top of its subtree (after its descendants are visited).
//
// [node] must be laid out (`hasSize`), and [hooks] must be the result of
// looking up [node] in [_hitTestRegionHooks] (or null if [node] has none);
// this function never looks it up itself.
void _visitPostOrderHitTestRegionsFor(
  RenderBox node,
  HitTestRegionVisitor visitor, {
  required _HitTestRegionHooks? hooks,
}) {
  assert(node.hasSize);
  final void Function(HitTestRegionVisitor visitor)? hook = _hasPostOrderHooks
      ? hooks?.visitPostOrderHitTestRegions
      : null;
  if (hook != null) {
    hook(visitor);
    return;
  }
  final bool claims = switch (node) {
    RenderAbsorbPointer(absorbing: true) => !node.size.isEmpty,
    RenderCustomPaint(:final CustomPainter foregroundPainter) =>
      !node.size.isEmpty && (foregroundPainter.hitTest(node.size.center(Offset.zero)) ?? false),
    _ => false,
  };
  if (claims) {
    visitor(Offset.zero & node.size);
  }
}

// Visits the visible sliver children of [parent] in forward or reverse order.
void _visitVisibleSlivers(
  ContainerRenderObjectMixin<RenderSliver, ContainerParentDataMixin<RenderSliver>> parent,
  RenderObjectVisitor visitor, {
  required bool reverse,
}) {
  RenderSliver? child = reverse ? parent.lastChild : parent.firstChild;
  while (child != null) {
    if (child.geometry?.visible ?? false) {
      visitor(child);
    }
    child = reverse ? parent.childBefore(child) : parent.childAfter(child);
  }
}

// Visits [node]'s immediate children that are painted, in paint order.
//
// [hooks] must be the result of looking up [node] in [_hitTestRegionHooks]
// (or null if [node] has none); this function never looks it up itself.
void _visitChildrenInPaintOrderFor(
  RenderObject node,
  RenderObjectVisitor visitor, {
  required _HitTestRegionHooks? hooks,
}) {
  final void Function(RenderObjectVisitor visitor)? hook = _hasPaintOrderHooks
      ? hooks?.visitChildrenInPaintOrder
      : null;
  if (hook != null) {
    hook(visitor);
    return;
  }
  switch (node) {
    case RenderViewportBase():
      switch (node.paintOrder) {
        case SliverPaintOrder.firstIsTop:
          _visitVisibleSlivers(node, visitor, reverse: true);
        case SliverPaintOrder.lastIsTop:
          _visitVisibleSlivers(node, visitor, reverse: false);
      }
    case RenderSliverMainAxisGroup():
      _visitVisibleSlivers(node, visitor, reverse: true);
    case RenderSliverCrossAxisGroup():
      _visitVisibleSlivers(node, visitor, reverse: false);
    case RenderSliverEdgeInsetsPadding():
      final RenderSliver? child = node.child;
      if (child != null && (child.geometry?.visible ?? false)) {
        visitor(child);
      }
    case RenderSliverMultiBoxAdaptor():
      // Mirrors RenderSliverMultiBoxAdaptor.paint: skips unlaid-out or
      // invisible slivers, kept-alive children, and cache-extent children.
      if (!(node.geometry?.visible ?? false)) {
        return;
      }
      RenderBox? child = node.firstChild;
      while (child != null) {
        if (node.paintsChild(child) && child.hasSize) {
          final double? layoutOffset = node.childScrollOffset(child);
          if (layoutOffset != null) {
            final double mainAxisDelta = layoutOffset - node.constraints.scrollOffset;
            final double paintExtent = switch (node.constraints.axis) {
              Axis.horizontal => child.size.width,
              Axis.vertical => child.size.height,
            };
            if (mainAxisDelta < node.constraints.remainingPaintExtent &&
                mainAxisDelta + paintExtent > 0) {
              visitor(child);
            }
          }
        }
        child = node.childAfter(child);
      }
    case RenderIndexedStack():
      final int? index = node.index;
      if (index == null) {
        return;
      }
      RenderBox? child = node.firstChild;
      for (var i = 0; i < index && child != null; i += 1) {
        child = node.childAfter(child);
      }
      if (child != null) {
        visitor(child);
      }
    case RenderOffstage():
      if (!node.offstage) {
        node.visitChildren(visitor);
      }
    case RenderSliverOffstage():
      if (!node.offstage) {
        node.visitChildren(visitor);
      }
    case RenderFollowerLayer():
      if (node.link.leader != null || node.showWhenUnlinked) {
        node.visitChildren(visitor);
      }
    default:
      node.visitChildren(visitor);
  }
}

/// Visits the immediate children of [node] that are painted, in paint order.
@visibleForTesting
void visitChildrenInPaintOrder(RenderObject node, RenderObjectVisitor visitor) {
  _visitChildrenInPaintOrderFor(
    node,
    visitor,
    hooks: _hasPaintOrderHooks ? _hitTestRegionHooks[node] : null,
  );
}

// Whether [transform] is finite and invertible both in 3D (matching
// RenderTransform.paint and Matrix4.zero() skip cases) and in its 2D
// perspective-removed projection (matching BoxHitTestResult.addWithPaintTransform).
// For a positive 2D scale and translation (by far the most common case,
// since the root applies the device pixel ratio and most descendants only
// add offsets), both determinants equal the product of the two scales.
bool _hasInvertiblePaintTransform(Matrix4 transform, {required bool isSimple}) {
  if (isSimple) {
    final Float64List s = transform.storage;
    final double scaleProduct = s[0] * s[5];
    return scaleProduct != 0.0 && scaleProduct.isFinite;
  }
  final double det = transform.determinant();
  if (det == 0.0 || !det.isFinite) {
    return false;
  }
  final Float64List s = transform.storage;
  final double det2d =
      s[0] * (s[5] * s[15] - s[13] * s[7]) -
      s[4] * (s[1] * s[15] - s[13] * s[3]) +
      s[12] * (s[1] * s[7] - s[5] * s[3]);
  return det2d != 0.0 && det2d.isFinite;
}

// Returns the clip, in [parent]'s coordinate space, that [parent] applies
// when painting [child], or null if it does not clip it.
Rect? _paintClipOf(RenderObject parent, RenderObject child) {
  // A viewport describes the clip of a sliver that a pinned or floating
  // sliver overlaps as starting where the overlap ends, so that content
  // scrolled under a pinned header is not reported as visible to
  // accessibility. That content is still painted (under the header), so the
  // viewport's own bounds are used instead.
  if (parent is RenderViewportBase) {
    return parent.clipBehavior == Clip.none ? null : Offset.zero & parent.size;
  }
  return parent.describeApproximatePaintClip(child);
}

// Intersects [clip] (null meaning unclipped) with [globalRect], avoiding a
// new Rect allocation when one already contains the other (NaN coordinates
// fail the comparisons and fall through to Rect.intersect).
Rect _intersectClip(Rect? clip, Rect globalRect) {
  if (clip == null) {
    return globalRect;
  }
  if (_rectContains(globalRect, clip)) {
    return clip;
  }
  if (_rectContains(clip, globalRect)) {
    return globalRect;
  }
  return clip.intersect(globalRect);
}

// Flattens [groups] into [viewId, rectCount, left0, top0, right0, bottom0, ...].
Float64List _encodeHitTestRegionGroups(List<_PlatformViewHitTestGroup> groups) {
  var totalFloats = 0;
  for (final group in groups) {
    totalFloats += 2 + group.rects.length * 4;
  }
  final payload = Float64List(totalFloats);
  var index = 0;
  for (final group in groups) {
    payload[index++] = group.viewId.toDouble();
    payload[index++] = group.rects.length.toDouble();
    for (final Rect rect in group.rects) {
      payload[index++] = rect.left;
      payload[index++] = rect.top;
      payload[index++] = rect.right;
      payload[index++] = rect.bottom;
    }
  }
  return payload;
}

// Whether [outer] completely contains [inner] (including its edges).
bool _rectContains(Rect outer, Rect inner) {
  return outer.left <= inner.left &&
      outer.top <= inner.top &&
      outer.right >= inner.right &&
      outer.bottom >= inner.bottom;
}

// Subtracts [claimed] from the conservative list of [uncovered] rects in place.
//
// Pass 1 applies all non-growing updates first (keeping non-overlapping rects,
// dropping fully contained rects, and replacing 1-strip edge trims in place) so
// 1 -> 0 removals free slots before Pass 2 considers 2–4-strip splits. Pass 2
// splits a remaining overlapping rect into its disjoint remainder strips only
// when the resulting length stays within [_maxUncoveredRectsPerPlatformView];
// otherwise that rect is left unsplit so [uncovered] always remains a
// conservative superset of the true uncovered area.
void _subtractRectFromUncovered(List<Rect> uncovered, Rect claimed) {
  assert(claimed.isFinite && !claimed.isEmpty);
  var writeIndex = 0;
  var hasPendingSplits = false;
  for (var i = 0; i < uncovered.length; i++) {
    final Rect u = uncovered[i];
    if (!u.overlaps(claimed)) {
      if (writeIndex != i) {
        uncovered[writeIndex] = u;
      }
      writeIndex++;
      continue;
    }
    final bool hasTop = claimed.top > u.top;
    final bool hasBottom = claimed.bottom < u.bottom;
    final bool hasLeft = claimed.left > u.left;
    final bool hasRight = claimed.right < u.right;
    final int stripCount =
        (hasTop ? 1 : 0) + (hasBottom ? 1 : 0) + (hasLeft ? 1 : 0) + (hasRight ? 1 : 0);
    if (stripCount == 0) {
      // [claimed] completely contains [u]: drop it (1 -> 0).
      continue;
    }
    if (stripCount == 1) {
      // Single-edge overlap (1 -> 1): trim [u] in place without growing.
      final Rect trimmed;
      if (hasTop) {
        trimmed = Rect.fromLTRB(u.left, u.top, u.right, claimed.top);
      } else if (hasBottom) {
        trimmed = Rect.fromLTRB(u.left, claimed.bottom, u.right, u.bottom);
      } else if (hasLeft) {
        trimmed = Rect.fromLTRB(u.left, u.top, claimed.left, u.bottom);
      } else {
        trimmed = Rect.fromLTRB(claimed.right, u.top, u.right, u.bottom);
      }
      uncovered[writeIndex++] = trimmed;
      continue;
    }
    if (writeIndex != i) {
      uncovered[writeIndex] = u;
    }
    writeIndex++;
    hasPendingSplits = true;
  }
  uncovered.length = writeIndex;
  if (!hasPendingSplits || uncovered.length >= _maxUncoveredRectsPerPlatformView) {
    return;
  }

  final pass1Length = writeIndex;
  for (var i = 0; i < pass1Length; i++) {
    final Rect u = uncovered[i];
    if (!u.overlaps(claimed)) {
      continue;
    }
    final bool hasTop = claimed.top > u.top;
    final bool hasBottom = claimed.bottom < u.bottom;
    final bool hasLeft = claimed.left > u.left;
    final bool hasRight = claimed.right < u.right;
    final int stripCount =
        (hasTop ? 1 : 0) + (hasBottom ? 1 : 0) + (hasLeft ? 1 : 0) + (hasRight ? 1 : 0);
    assert(stripCount >= 2 && stripCount <= 4);
    if (uncovered.length - 1 + stripCount > _maxUncoveredRectsPerPlatformView) {
      // Leave this rect unsplit and keep scanning so a smaller subsequent split
      // (2 or 3 strips) can still fit within the cap.
      continue;
    }
    final double overlapTop = hasTop ? claimed.top : u.top;
    final double overlapBottom = hasBottom ? claimed.bottom : u.bottom;
    var replacedFirst = false;
    if (hasTop) {
      uncovered[i] = Rect.fromLTRB(u.left, u.top, u.right, overlapTop);
      replacedFirst = true;
    }
    if (hasBottom) {
      final bottom = Rect.fromLTRB(u.left, overlapBottom, u.right, u.bottom);
      if (!replacedFirst) {
        uncovered[i] = bottom;
        replacedFirst = true;
      } else {
        uncovered.add(bottom);
      }
    }
    if (hasLeft) {
      final left = Rect.fromLTRB(u.left, overlapTop, claimed.left, overlapBottom);
      if (!replacedFirst) {
        uncovered[i] = left;
        replacedFirst = true;
      } else {
        uncovered.add(left);
      }
    }
    if (hasRight) {
      assert(replacedFirst);
      uncovered.add(Rect.fromLTRB(claimed.right, overlapTop, u.right, overlapBottom));
    }
    if (uncovered.length >= _maxUncoveredRectsPerPlatformView) {
      break;
    }
  }
}

// Whether [transform] only scales by positive finite factors along the x and y
// axes and translates by finite offsets in the plane.
//
// Such a transform maps a rect to a rect without perspective, rotation, shear
// or mirroring, so its 2D determinant is simply the product of its x and y
// scales. Mirrored (negative) scales and non-finite entries are rejected.
bool _isSimple2dScaleTranslate(Matrix4 transform) {
  final Float64List s = transform.storage;
  final double sx = s[0];
  final double sy = s[5];
  return sx > 0.0 &&
      sx.isFinite &&
      sy > 0.0 &&
      sy.isFinite &&
      s[12].isFinite &&
      s[13].isFinite &&
      s[1] == 0.0 &&
      s[2] == 0.0 &&
      s[3] == 0.0 &&
      s[4] == 0.0 &&
      s[6] == 0.0 &&
      s[7] == 0.0 &&
      s[8] == 0.0 &&
      s[9] == 0.0 &&
      s[11] == 0.0 &&
      s[14] == 0.0 &&
      s[10] == 1.0 &&
      s[15] == 1.0;
}

/// Whether [transform] only scales by positive finite factors along the x and
/// y axes and translates by finite offsets in the plane, which lets
/// [computeHitTestRegions] map rects through it without a general [Matrix4]
/// transform.
@visibleForTesting
bool debugIsSimple2dScaleTranslate(Matrix4 transform) => _isSimple2dScaleTranslate(transform);

// Maps [localRect] by [transform] into the root coordinate space, using a fast
// path when [isSimple] (from [_isSimple2dScaleTranslate]) is true.
//
// Because [_isSimple2dScaleTranslate] guarantees positive finite scale factors
// and finite translations, scaling and translating preserves both infinite and
// NaN edges without producing `0.0 * infinity = NaN` off-diagonal terms.
Rect _toGlobal(Rect localRect, Matrix4 transform, {required bool isSimple}) {
  if (isSimple) {
    final Float64List s = transform.storage;
    final double sx = s[0];
    final double sy = s[5];
    final double dx = s[12];
    final double dy = s[13];
    if (sx == 1.0 && sy == 1.0 && dx == 0.0 && dy == 0.0) {
      return localRect;
    }
    return Rect.fromLTRB(
      dx + sx * localRect.left,
      dy + sy * localRect.top,
      dx + sx * localRect.right,
      dy + sy * localRect.bottom,
    );
  }
  return MatrixUtils.transformRect(transform, localRect);
}

// Maps [localRect] by [transform] into the root coordinate space,
// short-circuiting empty or NaN local rects to [Rect.zero] before transforming
// so rotation does not inflate a degenerate zero-area segment — or the finite
// corners of a partially-NaN rect — into a non-empty bounding box.
Rect _toGlobalOrZero(Rect localRect, Matrix4 transform, {required bool isSimple}) {
  return localRect.isEmpty || localRect.hasNaN
      ? Rect.zero
      : _toGlobal(localRect, transform, isSimple: isSimple);
}

bool _isInterceptablePlatformView(PlatformViewRenderBox view) {
  // Transparent platform views return false from hitTestSelf and invisible
  // (`isVisible: false`) views do not swallow Flutter pointer events on web.
  // ignore: invalid_use_of_protected_member
  return view.hitTestSelf(Offset.zero) && !isInvisiblePlatformView(view.controller.viewId);
}

// Collects every laid-out, visible, interceptable platform view in [attached]
// rooted under [root] along with its ancestor chain up to [root], or returns
// null when none exists.
({HashSet<RenderObject> ancestors, int visibleCount})? _collectPlatformViewAncestors(
  RenderObject root,
  Set<PlatformViewRenderBox>? attached, {
  required bool isOwnerRootNode,
}) {
  if (attached == null || attached.isEmpty) {
    return null;
  }
  HashSet<RenderObject>? ancestors;
  var visibleCount = 0;
  for (final PlatformViewRenderBox view in attached) {
    // Skip unlaid-out views before calling hitTestSelf, matching visit()/
    // visitChild(), so subclasses inspecting [size] do not throw.
    if (!view.hasSize || !_isInterceptablePlatformView(view)) {
      continue;
    }
    if (!isOwnerRootNode) {
      // Non-root subtree path (tests): confirm reachability to [root] or an
      // already-confirmed ancestor before inserting so sibling platform views
      // outside [root] are neither added nor counted without allocating a list.
      var underRoot = false;
      RenderObject? probe = view;
      while (probe != null) {
        if (identical(probe, root) || (ancestors != null && ancestors.contains(probe))) {
          underRoot = true;
          break;
        }
        probe = probe.parent;
      }
      if (!underRoot) {
        continue;
      }
    }
    ancestors ??= HashSet<RenderObject>.identity();
    visibleCount += 1;
    RenderObject? node = view;
    while (node != null) {
      if (!ancestors.add(node) || identical(node, root)) {
        break;
      }
      node = node.parent;
    }
  }
  if (ancestors == null || !ancestors.contains(root)) {
    return null;
  }
  return (ancestors: ancestors, visibleCount: visibleCount);
}

/// Walks the render tree rooted at [root] in paint order and encodes the
/// regions in which render objects that paint on top of one or more
/// [PlatformViewRenderBox] instances accept pointer events.
///
/// The rectangles are in [root]'s coordinate space, which is physical pixels
/// when [root] is a [RenderView].
///
/// On the web, a platform view is a DOM element that sits on top of (or
/// between) Flutter's canvases, so the browser routes pointer events over it
/// to the platform view rather than to Flutter, even where Flutter paints a
/// widget (for example, a button or a dialog) over it. The regions returned
/// here tell the engine where Flutter content that wants pointer events covers
/// a platform view, so that the engine can claim those events for Flutter.
///
/// ## How the regions are collected
///
/// In one sentence: walk the render tree in paint order, tracking the
/// accumulated paint transform and clips; every time a platform view is
/// painted with finite, non-empty clipped bounds, start a new group for it,
/// and every region in which a render box painted after that accepts pointer
/// events is transformed and clipped, and, if it overlaps an uncovered portion
/// of any platform view painted so far, added to the most recent group.
///
/// In more detail:
///
/// * The walk visits painted children in paint order and treats anything
///   visited after a platform view as painting on top of it. Render objects
///   whose paint order differs from their child order (for example, viewports,
///   which may paint their slivers in reverse order) are handled so their
///   children are visited in paint order, and children that are not painted
///   are skipped (for example, the child of an offstage [RenderOffstage] or
///   [RenderSliverOffstage], the child of an unlinked [RenderFollowerLayer]
///   whose [RenderFollowerLayer.showWhenUnlinked] is false, the hidden children
///   of a [RenderIndexedStack], the slivers of a sliver group that are not
///   visible, or children kept alive while scrolled out of view).
/// * Subtrees whose parent returns false from [RenderObject.paintsChild] (such
///   as a zero-opacity [RenderOpacity], [RenderAnimatedOpacity],
///   [RenderSliverOpacity], or [RenderSliverAnimatedOpacity], or a hidden
///   [Visibility] or [SliverVisibility] with `maintainSize: true`) are not
///   painted, so platform views inside them do not start a group, while render
///   boxes inside them that can still be hit still claim regions over earlier
///   painted platform views.
/// * Each child's transform is computed with [RenderObject.applyPaintTransform],
///   so the rectangles are in the same coordinate space as the root (physical
///   pixels when [root] is a [RenderView]). Two clips are tracked separately:
///   * A paint clip accumulated from [RenderObject.describeApproximatePaintClip]
///     (except for the children of a [RenderViewportBase], which are clipped to
///     the viewport's bounds unless [RenderViewportBase.clipBehavior] is
///     [Clip.none]), which clips both platform views and claimed Flutter
///     rectangles. When [root] is a configured [RenderView], each platform
///     view's bounds are also intersected with the view's physical bounds
///     clamped to its transformed logical bounds, while claimed Flutter
///     rectangles are not clipped to the view bounds. A platform view whose
///     clipped bounds are empty or non-finite (including one completely
///     outside the [RenderView]'s physical bounds) emits no group and does not
///     affect coverage checks.
///   * A hit-test clip accumulated from each ancestor [RenderBox]'s bounds,
///     matching [RenderBox.hitTest]'s `size.contains(position)` check. This
///     clips claimed Flutter rectangles (so content overflowing a non-clipping
///     ancestor such as a [RenderStack] with [Clip.none] does not claim outside
///     the area that can actually receive pointer events), except for render
///     boxes that override [RenderBox.hitTest] to hit-test children outside
///     their own bounds ([RenderTransform], [RenderFractionalTranslation],
///     [RenderFollowerLayer], and boxes registered via
///     [registerHitTestRegionOutsideBoundsFilter] when their callback returns
///     true). This restriction does not apply to platform views (which still
///     receive browser pointer events wherever they are visible), nor to a
///     render box's own reported regions (which may extend beyond its bounds).
/// * Subtrees that cannot be painted or receive pointer events do not claim
///   regions: render boxes that have never been laid out and subtrees with
///   singular or non-finite paint transforms are not visited at all, and no
///   descendant of a render object that blocks pointer events from reaching
///   its children — such as an ignoring [RenderIgnorePointer] or
///   [RenderSliverIgnorePointer], an absorbing [RenderAbsorbPointer], or a
///   render object registered via [registerHitTestRegionChildrenFilter] —
///   claims a region. Such a render object may still claim its own regions if
///   it is a box, and a platform view in its subtree still starts a group,
///   because the browser still delivers pointer events to the platform view.
/// * Each render box reports the regions in which it accepts pointer events in
///   two places: before its descendants are visited, and after them (covering
///   any platform view in the box's subtree). Render objects that are not
///   boxes (such as slivers) claim no regions themselves; the boxes inside
///   them do. By default, a render box claims its bounds before its
///   descendants if [RenderBox.hitTestSelf] returns true at its center, and
///   claims nothing after them. Boxes that only forward hits to their children
///   do not claim a region themselves; their children are visited instead. An
///   absorbing [RenderAbsorbPointer] and an ignoring [RenderIgnorePointer] skip
///   the default pre-order [RenderBox.hitTestSelf] check while active (matching
///   their `hitTest` implementations, so subclasses still claim pre-order when
///   not absorbing or ignoring); an absorbing [RenderAbsorbPointer] claims its
///   bounds after its subtree, which is still visited, as described above, so
///   that platform views inside it start their own groups and are covered by
///   its bounds. Likewise, a [RenderCustomPaint] whose
///   [RenderCustomPaint.foregroundPainter] accepts pointer events at the box's
///   center claims its bounds after its child's subtree, because the foreground
///   painter paints on top of its child. A [RenderMouseRegion] that is not
///   [RenderMouseRegion.opaque] claims nothing itself, but its children still
///   claim theirs. Render boxes outside `rendering/` can customize pre- and
///   post-order claims via [registerHitTestRegionVisitor] and
///   [registerPostOrderHitTestRegionVisitor].
/// * Empty, inverted, or non-finite local rectangles are skipped before
///   transforming and clipping ([Rect.largest] is finite and accepted). Each
///   group tracks a conservative list of uncovered remainder rectangles
///   initialized to the platform view's clipped bounds and capped at
///   [_maxUncoveredRectsPerPlatformView] entries: whenever a claimed rectangle
///   is kept, it is subtracted from every group painted so far
///   (dropping fully covered entries and trimming single-edge overlaps in
///   place, and only splitting into 2–4 strips when the group stays within the
///   cap so the tracked rectangles remain a conservative superset of the true
///   uncovered area). A claimed rectangle is kept only if it is finite and
///   non-empty after clipping and overlaps an uncovered rectangle of at least
///   one platform view painted before it. It is attributed to the most recently
///   painted platform view (even if it only overlaps an earlier one), because
///   that is the platform view directly beneath it in paint order. Within each
///   group, rectangles contained inside another rectangle in the same group are
///   deduplicated.
/// * When [enableEarlyStop] is true (the default), once claimed rectangles have
///   collectively emptied the uncovered rectangles of all earlier platform
///   views, subsequent render boxes skip pre- and post-order region visitors
///   until another platform view starts a new group; descendants whose
///   accumulated paint or hit clip misses all remaining uncovered platform-view
///   rectangles, or descendants of a box that only hit-tests within its own
///   bounds and has already claimed those bounds, likewise skip region visitors
///   in the current group. If [root] is attached to a [PipelineOwner], the pass
///   also builds an identity set of the laid-out, visible, non-transparent
///   platform views attached to that owner under [root] and their ancestors up
///   to [root] before walking. Subtrees with no remaining platform views (those
///   outside that ancestor set, or all subtrees once every attached visible
///   platform view has been visited) are skipped before the first platform view
///   group starts and pruned without descending whenever they cannot claim in
///   the current group (because all earlier platform views are already covered,
///   pointer events cannot reach the subtree, the node only hit-tests within
///   its own bounds and already claimed those bounds, or the subtree's paint or
///   hit-test clip misses all remaining uncovered platform-view rectangles).
///   Callers that have already counted the visible, interceptable platform
///   views attached to `root.owner` may pass [totalVisiblePlatformViews] when
///   [root] is `root.owner!.rootNode`; passing `0` returns `null` immediately
///   without scanning attached views or building the ancestor set, whereas
///   non-zero counts are retained while still scanning attached views to build
///   the ancestor set. When omitted, or when [root] is a non-root subtree, the
///   count is derived from the attached views rooted under [root]; unattached
///   roots (`root.owner == null`) ignore [totalVisiblePlatformViews] and fall
///   back to an unpruned walk.
/// * Platform views that are not registered with [root]'s [PipelineOwner] when
///   attached (such as [PlatformViewHitTestBehavior.transparent] platform
///   views), whose [PlatformViewRenderBox.hitTestSelf] returns false, which are
///   marked invisible (`isVisible: false`) on the web, or whose clipped bounds
///   are empty or non-finite (including off-screen platform views), do not
///   receive pointer events, so they are skipped and do not start a group or
///   affect coverage checks.
/// * Platform views themselves are leaves of the walk; their children (if any)
///   are not visited, registered hit-test region hooks on them are ignored, and
///   they do not claim regions.
/// * In debug builds, setting [debugCheckHitTestRegions] to true cross-checks
///   the computed regions against [RenderBox.hitTest] after the walk completes
///   to detect over-claimed and under-claimed regions.
///
/// ## Encoding
///
/// The groups are flattened into a single [Float64List] so the payload can be
/// handed to the engine without allocating an object per rectangle. Groups
/// appear in the order the walk visits their platform views, and each group is
/// encoded as:
///
/// ```ascii
/// [viewId, rectCount, left0, top0, right0, bottom0, ..., leftN, topN, rightN, bottomN]
/// ```
///
/// That is, two values (the platform view ID and the number of rectangles
/// that follow) and then four values (left, top, right, bottom) per rectangle.
/// A group with `rectCount == 0` means the platform view is present but no
/// Flutter content claims pointer events on top of it.
///
/// Returns `null` immediately without walking if [root] is a configured
/// [RenderView] whose physical bounds are empty or non-finite. Also returns
/// `null` if no painted, visible, non-transparent [PlatformViewRenderBox]
/// with finite, non-empty clipped bounds is encountered during the walk.
@internal
Float64List? computeHitTestRegions(
  RenderObject root, {
  bool enableEarlyStop = true,
  int? totalVisiblePlatformViews,
}) {
  assert(totalVisiblePlatformViews == null || totalVisiblePlatformViews >= 0);
  Rect? viewBounds;
  if (root is RenderView && root.hasConfiguration) {
    final Size physicalSize = root.configuration.toPhysicalSize(root.size);
    if (!physicalSize.isFinite || physicalSize.isEmpty) {
      return null;
    }
    final Rect physicalBounds = Offset.zero & physicalSize;
    // Intersect with the root's transformed logical bounds so 1-ULP IEEE 754
    // rounding between toPhysicalSize(size) and applyPaintTransform's
    // configuration.toMatrix() under fractional DPRs never leaves an unreachable
    // sliver past the full-view logical boundary.
    final Matrix4 rootTransform = root.configuration.toMatrix();
    final Rect transformedBounds = _toGlobalOrZero(
      Offset.zero & root.size,
      rootTransform,
      isSimple: _isSimple2dScaleTranslate(rootTransform),
    );
    viewBounds = _intersectClip(physicalBounds, transformedBounds);
    if (!viewBounds.isFinite || viewBounds.isEmpty) {
      return null;
    }
  }
  final PipelineOwner? owner = root.owner;
  // Matches PlatformViewRenderBox._tracksHitTestRegions (unlike
  // hitTestRegionsSupportedOnPlatform, which also checks the debug flag).
  const bool tracksAttachedPlatformViews = kIsWeb || kDebugMode;
  final bool ownerTracksPlatformViews = owner != null && tracksAttachedPlatformViews;
  final bool isOwnerRootNode = owner != null && identical(root, owner.rootNode);
  if (enableEarlyStop &&
      ownerTracksPlatformViews &&
      isOwnerRootNode &&
      totalVisiblePlatformViews == 0) {
    return null;
  }
  final Set<PlatformViewRenderBox>? attachedPlatformViews =
      ownerTracksPlatformViews && _attachedPlatformViewOwnerCount > 0
      ? _attachedPlatformViews[owner]
      : null;
  final HashSet<RenderObject>? ancestorsWithPlatformViews;
  if (enableEarlyStop && ownerTracksPlatformViews) {
    final ({HashSet<RenderObject> ancestors, int visibleCount})? collected =
        _collectPlatformViewAncestors(
          root,
          attachedPlatformViews,
          isOwnerRootNode: isOwnerRootNode,
        );
    if (collected == null) {
      return null;
    }
    // For non-root subtrees in tests, override any owner-wide count passed by
    // the caller with the count of visible views actually rooted under [root].
    if (isOwnerRootNode) {
      totalVisiblePlatformViews ??= collected.visibleCount;
    } else {
      totalVisiblePlatformViews = collected.visibleCount;
    }
    ancestorsWithPlatformViews = collected.ancestors;
  } else {
    // Clear any caller-supplied count so unattached test trees (owner == null)
    // and enableEarlyStop: false runs always fall back to the full walk.
    ancestorsWithPlatformViews = null;
    totalVisiblePlatformViews = null;
  }
  final groups = <_PlatformViewHitTestGroup>[];
  var visitedVisiblePlatformViews = 0;
  var currentGroupFullyCovered = false;

  _DebugHitTestRegionTracker? debugTracker;
  assert(
    !debugCheckHitTestRegions || (debugTracker = _DebugHitTestRegionTracker()).recordVisit(root),
  );

  bool allPlatformViewsVisited() {
    return totalVisiblePlatformViews != null &&
        visitedVisiblePlatformViews >= totalVisiblePlatformViews;
  }

  bool noMorePlatformViewsIn(RenderObject node) {
    return allPlatformViewsVisited() ||
        (ancestorsWithPlatformViews != null && !ancestorsWithPlatformViews.contains(node));
  }

  bool overlapsAnyUncoveredPlatformView(Rect rect) {
    assert(rect.isFinite && !rect.isEmpty);
    for (var i = 0; i < groups.length; i++) {
      final List<Rect> uncoveredRects = groups[i].uncoveredRects;
      for (var j = 0; j < uncoveredRects.length; j++) {
        final Rect uncovered = uncoveredRects[j];
        assert(uncovered.isFinite && !uncovered.isEmpty);
        if (rect.overlaps(uncovered)) {
          return true;
        }
      }
    }
    return false;
  }

  // Non-finite clips (such as single-axis infinite clips or clips whose scaled
  // edge overflows to infinity) must not prune subtrees because intersecting
  // them with a finite child rect can still overlap an uncovered platform view.
  // Transform-induced NaN clips fall through conservatively and drop child
  // claims or platform views individually.
  bool clipMissesAllUncoveredPlatformViews(Rect clip) {
    return clip.isEmpty || (clip.isFinite && !overlapsAnyUncoveredPlatformView(clip));
  }

  bool canClaimInCurrentGroup(bool canClaim, int? skippedAtGroupCount) {
    return groups.isNotEmpty &&
        canClaim &&
        !currentGroupFullyCovered &&
        skippedAtGroupCount != groups.length;
  }

  // True when [node] cannot add a claimed region in the current group
  // (including while [groups.isEmpty], so platform-view-free subtrees before
  // the first painted group — or after zero-size, unpainted (`Opacity(0.0)`),
  // paint-clipped-out/non-finite-clipped, off-screen (outside [RenderView]
  // physical bounds), or singular/non-finite-transform platform views — are
  // skipped) and no platform view remains in [node]'s subtree.
  bool canPruneSubtree(
    RenderObject node, {
    required bool canClaim,
    required int? skippedAtGroupCount,
  }) {
    return !canClaimInCurrentGroup(canClaim, skippedAtGroupCount) && noMorePlatformViewsIn(node);
  }

  // Per-depth Matrix4 stack reused across the walk so only one Matrix4 per tree
  // depth is allocated.
  final transformStack = <Matrix4>[Matrix4.identity()];

  // State of the node whose regions are currently being collected by
  // [claimRegion]. A single visitor is shared by the whole walk so that no
  // closure is allocated per node; this is safe because pre- and post-order
  // region visitors report synchronously and never re-enter the walk.
  Matrix4 currentTransform = transformStack[0];
  var currentTransformIsSimple = true;
  Rect? currentPaintClip;
  Rect? currentHitClip;
  Rect? lastGlobalRect;
  RenderBox? currentClaimingBox;
  _HitTestRegionHooks? currentClaimingHooks;
  bool? currentClaimingWithinBounds;
  var claimedOwnBounds = false;

  bool coversOwnBounds(Rect localRect, Rect claimedRect, Size size) {
    if (localRect.left == 0.0 &&
        localRect.top == 0.0 &&
        localRect.right == size.width &&
        localRect.bottom == size.height) {
      return true;
    }
    if (localRect.left > 0.0 ||
        localRect.top > 0.0 ||
        localRect.right < size.width ||
        localRect.bottom < size.height) {
      return false;
    }
    if (currentTransformIsSimple) {
      return true;
    }
    Rect clippedBounds = _toGlobalOrZero(Offset.zero & size, currentTransform, isSimple: false);
    clippedBounds = _intersectClip(currentPaintClip, clippedBounds);
    clippedBounds = _intersectClip(currentHitClip, clippedBounds);
    return _rectContains(claimedRect, clippedBounds);
  }

  void claimRegion(Rect localRect) {
    // Reject non-finite rects (NaN or infinite edges) and empty/inverted rects
    // up front: an empty or inverted rect's transformed bounding box can be
    // non-empty, Rect.isEmpty is false for NaN edges (which
    // MatrixUtils.transformRect can drop under rotation to yield a finite box),
    // and intersecting with [currentPaintClip] or [currentHitClip] can clamp an
    // infinite edge to a finite value. Rect.largest is finite and passes
    // through.
    if (!localRect.isFinite || localRect.isEmpty) {
      return;
    }
    // Map the local rect into the root coordinate space and clip it to what
    // can actually be hit.
    final Rect globalRect = _toGlobal(
      localRect,
      currentTransform,
      isSimple: currentTransformIsSimple,
    );
    lastGlobalRect = globalRect;
    Rect claimedRect = _intersectClip(currentPaintClip, globalRect);
    claimedRect = _intersectClip(currentHitClip, claimedRect);
    if (!claimedRect.isFinite || claimedRect.isEmpty) {
      return;
    }
    // Mark own bounds claimed only after the transformed, clipped claim is
    // finite and non-empty (so a dropped overflowing claim does not hide
    // finite child targets) and covers the transformed, clipped bounds (a
    // perspective transform crossing w = 0 can fold a larger local rect inside
    // a smaller transformed rect). Computed lazily here so non-claiming boxes
    // avoid allocating a Rect or querying outside-bounds hooks.
    final claimingBox = currentClaimingBox;
    if (claimingBox != null && !claimedOwnBounds) {
      final bool withinBounds = currentClaimingWithinBounds ??= !_hitTestsChildrenOutsideBoundsFor(
        claimingBox,
        hooks: currentClaimingHooks,
      );
      if (withinBounds && coversOwnBounds(localRect, claimedRect, claimingBox.size)) {
        claimedOwnBounds = true;
      }
    }
    // Only content that covers an uncovered portion of a platform view needs a
    // region; everywhere else Flutter already receives the pointer events.
    if (!overlapsAnyUncoveredPlatformView(claimedRect)) {
      return;
    }
    // Attribute the region to the topmost platform view painted so far,
    // deduplicating rectangles within the group in two dimension-guarded passes
    // so an early return never leaves in-place compaction partially applied.
    final _PlatformViewHitTestGroup group = groups.last;
    final List<Rect> rects = group.rects;
    final double w = claimedRect.width;
    final double h = claimedRect.height;

    // Pass 1 (read-only forward containment): if [claimedRect] can fit inside
    // any stored rect, check for an existing container before mutating [rects]
    // or [debugTracker].
    if (w <= group.maxRectWidth && h <= group.maxRectHeight) {
      for (var i = 0; i < rects.length; i++) {
        if (_rectContains(rects[i], claimedRect)) {
          return;
        }
      }
    }

    // Pass 2 (backward subsumption compaction): only scan for subsumed earlier
    // rects when [claimedRect] is at least as large in both dimensions and
    // strictly larger in at least one than the group's smallest stored rect, so
    // equal-size disjoint grids skip backward scans in O(1).
    //
    // In IEEE 754 float64 at 1e9-scale coordinates (where ulp(2e9) > ulp(1e9)),
    // two rects can have identical float64 width and height while the second
    // strictly contains the first within 1 ULP. Keeping the strict
    // larger-dimension guard leaves both in [rects], and the read-only Pass 1
    // above guarantees a later rect contained in the second and subsuming the
    // first returns cleanly without corrupting [rects] or [debugTracker].
    final int priorLength = rects.length;
    var writeIndex = priorLength;
    if ((w > group.minRectWidth && h >= group.minRectHeight) ||
        (w >= group.minRectWidth && h > group.minRectHeight)) {
      writeIndex = 0;
      for (var i = 0; i < priorLength; i++) {
        final Rect existing = rects[i];
        if (!_rectContains(claimedRect, existing)) {
          if (writeIndex != i) {
            rects[writeIndex] = existing;
          }
          assert(debugTracker == null || debugTracker.compactClaimer(i, writeIndex));
          writeIndex++;
        }
      }
      if (writeIndex < priorLength) {
        rects.length = writeIndex;
      }
    }
    rects.add(claimedRect);
    assert(debugTracker == null || debugTracker.finishAddClaim(writeIndex));

    if (writeIndex < priorLength) {
      double minW = double.infinity;
      double minH = double.infinity;
      var maxW = 0.0;
      var maxH = 0.0;
      for (var i = 0; i < rects.length; i++) {
        final Rect rect = rects[i];
        final double rw = rect.width;
        final double rh = rect.height;
        if (rw < minW) {
          minW = rw;
        }
        if (rh < minH) {
          minH = rh;
        }
        if (rw > maxW) {
          maxW = rw;
        }
        if (rh > maxH) {
          maxH = rh;
        }
      }
      group.minRectWidth = minW;
      group.minRectHeight = minH;
      group.maxRectWidth = maxW;
      group.maxRectHeight = maxH;
    } else {
      if (w < group.minRectWidth) {
        group.minRectWidth = w;
      }
      if (h < group.minRectHeight) {
        group.minRectHeight = h;
      }
      if (w > group.maxRectWidth) {
        group.maxRectWidth = w;
      }
      if (h > group.maxRectHeight) {
        group.maxRectHeight = h;
      }
    }

    // Subtract unconditionally (even when [enableEarlyStop] is false) so
    // [overlapsAnyUncoveredPlatformView] sees the same shrinking uncovered sets
    // in both modes and produces byte-identical output.
    var allCovered = true;
    for (var i = 0; i < groups.length; i++) {
      final List<Rect> uncoveredRects = groups[i].uncoveredRects;
      if (uncoveredRects.isEmpty) {
        continue;
      }
      _subtractRectFromUncovered(uncoveredRects, claimedRect);
      if (uncoveredRects.isNotEmpty) {
        allCovered = false;
      }
    }
    if (enableEarlyStop && allCovered) {
      currentGroupFullyCovered = true;
    }
  }

  // Cursor state hoisted outside [visit] so a single [visitChild] closure is
  // reused across the entire walk without per-node allocations. [visitChild]
  // snapshots the sibling-invariant fields below before recursing to
  // `depth + 1` and restores them afterwards.
  late RenderObject currentParent;
  var currentDepth = 0;
  var currentParentTransformIsSimple = true;
  Rect? currentWalkPaintClip;
  Rect? currentDescendantsHitClip;
  var currentNeedsDescendantsHitClip = false;
  var currentChildrenCanClaim = true;
  var currentIsPainted = true;
  int? currentClaimsSkippedAtGroupCount;

  // First-child-only cursor inputs consumed and cleared on the first laid-out
  // child when [currentNeedsDescendantsHitClip] is true.
  Rect? currentGlobalBounds;
  _HitTestRegionHooks? currentHooks;
  bool? currentHitTestsWithinBounds;

  // Visits [node] at tree [depth] and its descendants in paint order (see
  // above). [transform] maps [node]'s local coordinates to the root's,
  // [paintClip] is the accumulated paint clip in root coordinates (or null if
  // unclipped), [hitClip] is the accumulated RenderBox hit-test bounds clip
  // from ancestors in root coordinates (or null if none), [canClaim] is false
  // when pointer events cannot reach [node] because an ancestor blocks hits to
  // its children (see [_hitTestsChildrenFor]), [isPainted] is false when an
  // ancestor's [RenderObject.paintsChild] returned false (for example, a
  // zero-opacity [RenderOpacity] or [RenderSliverOpacity], or a hidden
  // [Visibility] or [SliverVisibility] with `maintainSize: true`), and
  // [claimsSkippedAtGroupCount] records the `groups.length` at which an
  // ancestor's paint or hit clip missed all remaining uncovered platform views
  // (or was already covered by the ancestor's own claimed bounds) when
  // [enableEarlyStop] is true, which automatically invalidates if a descendant
  // platform view appends a new group.
  late final void Function(RenderObject child) visitChild;
  void visit(
    RenderObject node,
    int depth,
    Matrix4 transform,
    Rect? paintClip,
    Rect? hitClip, {
    required bool canClaim,
    required bool isPainted,
    required int? claimsSkippedAtGroupCount,
  }) {
    assert(!(groups.isEmpty && noMorePlatformViewsIn(node)));
    // Boxes that have never been laid out and slivers that are not visible are
    // neither painted nor hit tested, and computing clips or transforms may
    // read their size or geometry.
    final RenderBox? box = node is RenderBox ? node : null;
    if (box != null) {
      if (!box.hasSize) {
        return;
      }
    } else if (node is RenderSliver && !(node.geometry?.visible ?? false)) {
      return;
    }

    final bool isSimpleTransform = _isSimple2dScaleTranslate(transform);
    if (!_hasInvertiblePaintTransform(transform, isSimple: isSimpleTransform)) {
      return;
    }

    // A painted, visible, non-transparent platform view with finite, non-empty
    // bounds (after intersecting with [paintClip] and [viewBounds]) starts a
    // new group. Everything visited after this point paints on top of it.
    // Unpainted platform views (such as those inside Opacity(0.0) or a hidden
    // Visibility with maintainSize: true), platform views whose clipped bounds
    // are empty or non-finite (including those completely outside
    // [viewBounds]), and platform views that do not hit-test themselves (such
    // as PlatformViewHitTestBehavior.transparent views) do not receive pointer
    // events, while invisible (`isVisible: false`) web platform views cooperate
    // with Flutter rather than swallowing pointer events; all are skipped
    // without emitting a group or resetting coverage checks. Platform views are
    // strictly leaves of the walk, so handle them before looking up or invoking
    // any hooks.
    //
    // Only [paintClip] and [viewBounds] apply to platform views, not [hitClip]:
    // a platform view overflowing a non-clipping RenderBox ancestor (such as an
    // OverflowBox or Stack with Clip.none) is still visible as a DOM element
    // and receives browser pointer events wherever it lies inside the
    // RenderView's physical output surface, while anything past [viewBounds] is
    // off-screen and cannot be hit.
    if (box is PlatformViewRenderBox) {
      // Skip attached views not registered with [owner] (e.g. a
      // PlatformViewHitTestBehavior.transparent subclass overriding
      // hitTestSelf) so unpruned walks match the pass-start ancestor set.
      if ((ownerTracksPlatformViews && !(attachedPlatformViews?.contains(box) ?? false)) ||
          !_isInterceptablePlatformView(box)) {
        return;
      }
      // Count before the [isPainted], size, and clipped-rect checks because
      // unpainted, empty-sized, paint-clipped-out, and off-screen views remain
      // registered in [attachedPlatformViews] and must still count toward
      // [allPlatformViewsVisited].
      if (attachedPlatformViews != null) {
        visitedVisiblePlatformViews += 1;
        assert(
          totalVisiblePlatformViews == null ||
              visitedVisiblePlatformViews <= totalVisiblePlatformViews,
        );
      }
      if (!isPainted) {
        return;
      }
      if (!box.size.isEmpty) {
        final Rect globalRect = _toGlobal(
          Offset.zero & box.size,
          transform,
          isSimple: isSimpleTransform,
        );
        if (!globalRect.isFinite || globalRect.isEmpty) {
          return;
        }
        final Rect platformViewRect = _intersectClip(
          viewBounds,
          _intersectClip(paintClip, globalRect),
        );
        if (!platformViewRect.isFinite || platformViewRect.isEmpty) {
          return;
        }
        groups.add(
          _PlatformViewHitTestGroup(
            viewId: box.controller.viewId,
            platformViewRect: platformViewRect,
          ),
        );
        assert(
          debugTracker == null ||
              debugTracker.addPlatformView(
                box,
                pointerEventsReachable: canClaim,
                hitTestClip: hitClip,
              ),
        );
        currentGroupFullyCovered = false;
      }
      return;
    }

    if (canPruneSubtree(node, canClaim: canClaim, skippedAtGroupCount: claimsSkippedAtGroupCount)) {
      return;
    }

    // This is the only hook lookup for [node].
    final _HitTestRegionHooks? hooks = _hasHitTestRegionHooks ? _hitTestRegionHooks[node] : null;

    // Pointer events reach [node]'s children only if they reach [node] and
    // [node] passes them on. A render object that stops them from reaching its
    // children (an ignoring RenderIgnorePointer or RenderSliverIgnorePointer,
    // or an absorbing RenderAbsorbPointer) may still claim its own regions (an
    // absorbing AbsorbPointer claims its bounds after its subtree), but
    // nothing in its subtree does.
    final bool childrenCanClaim = canClaim && _hitTestsChildrenFor(node, hooks: hooks);

    // Nothing can cover a platform view until one has been painted, and
    // render objects that pointer events cannot reach never claim a region.
    // Only boxes claim; regions on top of the subtree are claimed below.
    Rect? globalBounds;
    bool? hitTestsWithinBounds;
    var nodeClaimedOwnBounds = false;
    if (box != null && canClaimInCurrentGroup(canClaim, claimsSkippedAtGroupCount)) {
      currentTransform = transform;
      currentTransformIsSimple = isSimpleTransform;
      currentPaintClip = paintClip;
      currentHitClip = hitClip;
      lastGlobalRect = null;
      currentClaimingBox = enableEarlyStop ? box : null;
      currentClaimingHooks = hooks;
      currentClaimingWithinBounds = null;
      claimedOwnBounds = false;
      assert(debugTracker == null || debugTracker.setCurrentClaimer(box));
      _visitHitTestRegionsFor(box, claimRegion, hooks: hooks);
      // Reuse the transformed box bounds for descendantsHitClip below only
      // when the default path ran (custom region visitors may report rects
      // that differ from box.size).
      if (!_hasVisitRegionsHooks || hooks?.visitHitTestRegions == null) {
        globalBounds = lastGlobalRect;
      }
      hitTestsWithinBounds = currentClaimingWithinBounds;
      nodeClaimedOwnBounds = claimedOwnBounds;
    }

    // A box whose hitTest rejects positions outside of its bounds before hit
    // testing its children restricts where its descendants can be hit, even
    // if it does not clip their painting. Computed lazily on the first laid-out
    // child so leaf boxes and skipped containers avoid transforming and
    // intersecting their own bounds, and skipped when nothing in the subtree
    // can claim or [paintClip]/[hitClip] is already empty.
    final int? descendantsClaimsSkippedAtGroupCount = nodeClaimedOwnBounds
        ? groups.length
        : claimsSkippedAtGroupCount;
    final bool needsDescendantsHitClip =
        childrenCanClaim &&
        box != null &&
        (paintClip == null || !paintClip.isEmpty) &&
        (hitClip == null || !hitClip.isEmpty);

    // Descend into the painted children in paint order, accumulating each
    // child's paint transform and clips, unless no platform view remains in
    // this subtree and no descendant can add an uncovered region.
    final bool skipChildren = canPruneSubtree(
      node,
      canClaim: childrenCanClaim,
      skippedAtGroupCount: descendantsClaimsSkippedAtGroupCount,
    );
    if (!skipChildren) {
      currentParent = node;
      currentDepth = depth;
      currentParentTransformIsSimple = isSimpleTransform;
      currentWalkPaintClip = paintClip;
      currentDescendantsHitClip = hitClip;
      currentNeedsDescendantsHitClip = needsDescendantsHitClip;
      currentGlobalBounds = globalBounds;
      currentHooks = hooks;
      currentHitTestsWithinBounds = hitTestsWithinBounds;
      currentChildrenCanClaim = childrenCanClaim;
      currentIsPainted = isPainted;
      currentClaimsSkippedAtGroupCount = descendantsClaimsSkippedAtGroupCount;
      _visitChildrenInPaintOrderFor(node, visitChild, hooks: hooks);
    }

    // Regions that [node] claims on top of its subtree (for example, an
    // absorbing AbsorbPointer, or a foreground painter) are claimed after its
    // descendants, so that they cover any platform view in its subtree. The
    // groups are checked again because such a platform view may have just
    // started the first one, and the transform and clips are reset because
    // visiting the children overwrote them.
    if (box != null && canClaimInCurrentGroup(canClaim, claimsSkippedAtGroupCount)) {
      currentTransform = transform;
      currentTransformIsSimple = isSimpleTransform;
      currentPaintClip = paintClip;
      currentHitClip = hitClip;
      currentClaimingBox = null;
      assert(debugTracker == null || debugTracker.setCurrentClaimer(box));
      _visitPostOrderHitTestRegionsFor(box, claimRegion, hooks: hooks);
    }
  }

  visitChild = (RenderObject child) {
    assert(debugTracker == null || debugTracker.recordVisit(child));
    if (canPruneSubtree(
      child,
      canClaim: currentChildrenCanClaim,
      skippedAtGroupCount: currentClaimsSkippedAtGroupCount,
    )) {
      return;
    }
    // A box that has never been laid out (for example, an overlay entry
    // that has been offstage since it was inserted) is not painted, and
    // computing its clip or its children's transforms may read its size.
    if (child is RenderBox && !child.hasSize) {
      return;
    }
    final node = currentParent;
    final depth = currentDepth;
    final Matrix4 transform = transformStack[depth];
    final parentTransformIsSimple = currentParentTransformIsSimple;
    final paintClip = currentWalkPaintClip;
    var descendantsHitClip = currentDescendantsHitClip;
    final childrenCanClaim = currentChildrenCanClaim;
    final parentIsPainted = currentIsPainted;
    var claimsSkippedAtGroupCount = currentClaimsSkippedAtGroupCount;

    if (currentNeedsDescendantsHitClip) {
      currentNeedsDescendantsHitClip = false;
      final globalBounds = currentGlobalBounds;
      final hooks = currentHooks;
      final hitTestsWithinBounds = currentHitTestsWithinBounds;
      currentGlobalBounds = null;
      currentHooks = null;
      currentHitTestsWithinBounds = null;
      final box = node as RenderBox;
      final bool withinBounds =
          hitTestsWithinBounds ?? !_hitTestsChildrenOutsideBoundsFor(box, hooks: hooks);
      if (withinBounds) {
        descendantsHitClip = globalBounds != null
            ? _intersectClip(descendantsHitClip, globalBounds)
            : box.size.isEmpty
            ? Rect.zero
            : _intersectClip(
                descendantsHitClip,
                _toGlobal(Offset.zero & box.size, transform, isSimple: parentTransformIsSimple),
              );
        currentDescendantsHitClip = descendantsHitClip;
        if (enableEarlyStop &&
            groups.isNotEmpty &&
            claimsSkippedAtGroupCount != groups.length &&
            clipMissesAllUncoveredPlatformViews(descendantsHitClip)) {
          claimsSkippedAtGroupCount = groups.length;
          currentClaimsSkippedAtGroupCount = claimsSkippedAtGroupCount;
          if (noMorePlatformViewsIn(child)) {
            return;
          }
        }
      }
    }

    var childPaintClip = paintClip;
    var childClaimsSkippedAtGroupCount = claimsSkippedAtGroupCount;
    final Rect? localClip = _paintClipOf(node, child);
    if (localClip != null) {
      final Rect globalClip = _toGlobalOrZero(
        localClip,
        transform,
        isSimple: parentTransformIsSimple,
      );
      childPaintClip = _intersectClip(childPaintClip, globalClip);
    }
    // Re-check clips when [localClip] tightened [childPaintClip], or when an
    // earlier sibling discovered a new platform view (advancing [groups.length]
    // and invalidating [childClaimsSkippedAtGroupCount]), so claim skipping
    // re-arms if inherited clips (including empty Size.zero hit clips) still
    // miss all remaining uncovered platform views.
    if (enableEarlyStop &&
        (localClip != null ? groups.isNotEmpty : childClaimsSkippedAtGroupCount != null) &&
        childClaimsSkippedAtGroupCount != groups.length &&
        ((childPaintClip != null && clipMissesAllUncoveredPlatformViews(childPaintClip)) ||
            (descendantsHitClip != null &&
                clipMissesAllUncoveredPlatformViews(descendantsHitClip)))) {
      childClaimsSkippedAtGroupCount = groups.length;
      if (noMorePlatformViewsIn(child)) {
        return;
      }
    }

    final int nextDepth = depth + 1;
    final Matrix4 childTransform;
    if (nextDepth < transformStack.length) {
      childTransform = transformStack[nextDepth]..setFrom(transform);
    } else {
      childTransform = Matrix4.copy(transform);
      transformStack.add(childTransform);
    }
    node.applyPaintTransform(child, childTransform);
    visit(
      child,
      nextDepth,
      childTransform,
      childPaintClip,
      descendantsHitClip,
      canClaim: childrenCanClaim,
      isPainted: parentIsPainted && node.paintsChild(child),
      claimsSkippedAtGroupCount: childClaimsSkippedAtGroupCount,
    );

    currentParent = node;
    currentDepth = depth;
    currentParentTransformIsSimple = parentTransformIsSimple;
    currentWalkPaintClip = paintClip;
    currentDescendantsHitClip = descendantsHitClip;
    currentNeedsDescendantsHitClip = false;
    currentChildrenCanClaim = childrenCanClaim;
    currentIsPainted = parentIsPainted;
    currentClaimsSkippedAtGroupCount = claimsSkippedAtGroupCount;
  };

  visit(
    root,
    0,
    transformStack[0],
    null,
    null,
    canClaim: true,
    isPainted: true,
    claimsSkippedAtGroupCount: null,
  );

  if (groups.isEmpty) {
    return null;
  }

  assert(debugTracker == null || debugTracker.verify(root, groups));

  return _encodeHitTestRegionGroups(groups);
}

bool _isFiniteMatrix(Matrix4 matrix) {
  final Float64List storage = matrix.storage;
  for (var i = 0; i < 16; i++) {
    if (!storage[i].isFinite) {
      return false;
    }
  }
  return true;
}

bool _isDescendantOf(RenderObject node, RenderObject ancestor) {
  for (RenderObject? parent = node.parent; parent != null; parent = parent.parent) {
    if (identical(parent, ancestor)) {
      return true;
    }
  }
  return false;
}

Offset? _transformPointToDescendant(
  RenderObject descendant,
  RenderObject ancestor,
  Offset ancestorLocalPosition,
) {
  final Matrix4? toDescendant = Matrix4.tryInvert(
    PointerEvent.removePerspectiveTransform(descendant.getTransformTo(ancestor)),
  );
  if (toDescendant == null || !_isFiniteMatrix(toDescendant)) {
    return null;
  }
  final Offset localPosition = MatrixUtils.transformPoint(toDescendant, ancestorLocalPosition);
  return localPosition.isFinite ? localPosition : null;
}

bool _isPointInDescendant(
  RenderBox descendant,
  RenderObject ancestor,
  Offset ancestorLocalPosition,
) {
  if (!descendant.hasSize) {
    return false;
  }
  final Offset? localPosition = _transformPointToDescendant(
    descendant,
    ancestor,
    ancestorLocalPosition,
  );
  return localPosition != null && descendant.size.contains(localPosition);
}

bool _boxAcceptsAtAncestorPosition(
  RenderBox descendant,
  RenderObject ancestor,
  Offset ancestorLocalPosition,
) {
  if (!descendant.hasSize) {
    return false;
  }
  final Offset? localPosition = _transformPointToDescendant(
    descendant,
    ancestor,
    ancestorLocalPosition,
  );
  return localPosition != null && descendant.hitTest(BoxHitTestResult(), position: localPosition);
}

typedef _DebugPlatformViewInfo = ({
  PlatformViewRenderBox box,
  bool pointerEventsReachable,
  Rect? hitTestClip,
  List<RenderObject> claimers,
});

typedef _DebugHitProbeResult = ({
  BoxHitTestResult result,
  RenderObject? hitObject,
  bool shadowedByExcludedPlatformView,
});

typedef _DebugPathMatch = ({RenderObject? hitObject, bool shadowedByExcludedPlatformView});

// Mutators return `bool` so call sites live inside `assert(...)` and are
// stripped from release builds.
class _DebugHitTestRegionTracker {
  final List<_DebugPlatformViewInfo> platformViews = <_DebugPlatformViewInfo>[];
  final Map<RenderObject, int> visitOrder = <RenderObject, int>{};
  var _nextVisitOrder = 0;
  late RenderObject _currentClaimer;

  bool recordVisit(RenderObject node) {
    visitOrder[node] = _nextVisitOrder++;
    return true;
  }

  bool addPlatformView(
    PlatformViewRenderBox box, {
    required bool pointerEventsReachable,
    required Rect? hitTestClip,
  }) {
    platformViews.add((
      box: box,
      pointerEventsReachable: pointerEventsReachable,
      hitTestClip: hitTestClip,
      claimers: <RenderObject>[],
    ));
    return true;
  }

  bool setCurrentClaimer(RenderObject node) {
    _currentClaimer = node;
    return true;
  }

  bool compactClaimer(int sourceIndex, int targetIndex) {
    if (targetIndex != sourceIndex) {
      final List<RenderObject> claimers = platformViews.last.claimers;
      claimers[targetIndex] = claimers[sourceIndex];
    }
    return true;
  }

  bool finishAddClaim(int writeIndex) {
    platformViews.last.claimers
      ..length = writeIndex
      ..add(_currentClaimer);
    return true;
  }

  bool verify(RenderObject root, List<_PlatformViewHitTestGroup> groups) {
    _DebugHitTestRegionVerifier.verify(
      root: root,
      groups: groups,
      platformViews: platformViews,
      visitOrder: visitOrder,
    );
    return true;
  }
}

/// Cross-checks the [groups] produced by [computeHitTestRegions] against actual
/// [RenderBox.hitTest] results at sample points over each platform view.
///
/// Reports at most one [FlutterError] per over-claiming or under-claiming target
/// per pass, skipping sample points shadowed by a platform view painted later
/// (which owns hit-test routing at those points in its own group).
class _DebugHitTestRegionVerifier {
  _DebugHitTestRegionVerifier._({
    required this.rootBox,
    required this.rootToRootBox,
    required this.groups,
    required this.platformViews,
    required this.visitOrder,
    required this.platformViewAncestors,
  });

  static const List<(double, double)> _sampleFractions = <(double, double)>[
    (0.5, 0.5),
    (0.25, 0.25),
    (0.75, 0.25),
    (0.25, 0.75),
    (0.75, 0.75),
  ];

  static const int _gridDivisions = 16;

  static void verify({
    required RenderObject root,
    required List<_PlatformViewHitTestGroup> groups,
    required List<_DebugPlatformViewInfo> platformViews,
    required Map<RenderObject, int> visitOrder,
  }) {
    assert(platformViews.length == groups.length);
    final RenderBox rootBox;
    Matrix4? rootToRootBox;
    if (root is RenderView) {
      if (!root.hasConfiguration) {
        return;
      }
      final RenderBox? child = root.child;
      if (child == null || !child.hasSize) {
        return;
      }
      // Maps physical points to the child's logical coordinates; this inverts
      // the same matrix that [RenderView.applyPaintTransform] applies.
      final Matrix4? physicalToLogical = Matrix4.tryInvert(root.configuration.toMatrix());
      if (physicalToLogical == null || !_isFiniteMatrix(physicalToLogical)) {
        return;
      }
      rootBox = child;
      rootToRootBox = physicalToLogical;
    } else if (root is RenderBox) {
      if (!root.hasSize) {
        return;
      }
      rootBox = root;
    } else {
      return;
    }

    final platformViewAncestors = <Set<RenderObject>>[
      for (final _DebugPlatformViewInfo platformView in platformViews)
        <RenderObject>{
          for (
            RenderObject? ancestor = platformView.box.parent;
            ancestor != null;
            ancestor = ancestor.parent
          )
            ancestor,
        },
    ];

    final verifier = _DebugHitTestRegionVerifier._(
      rootBox: rootBox,
      rootToRootBox: rootToRootBox,
      groups: groups,
      platformViews: platformViews,
      visitOrder: visitOrder,
      platformViewAncestors: platformViewAncestors,
    );
    verifier._checkOverClaims();
    verifier._checkUnderClaims();
  }

  final RenderBox rootBox;
  final Matrix4? rootToRootBox;
  final List<_PlatformViewHitTestGroup> groups;
  final List<_DebugPlatformViewInfo> platformViews;
  final Map<RenderObject, int> visitOrder;
  final List<Set<RenderObject>> platformViewAncestors;
  final Set<({bool isOverClaim, Object target})> _reportedMismatches =
      <({bool isOverClaim, Object target})>{};

  Offset _toRootBoxLocal(Offset point) {
    return rootToRootBox == null ? point : MatrixUtils.transformPoint(rootToRootBox!, point);
  }

  (bool hit, BoxHitTestResult result) _hitTestAt(Offset point) {
    final result = BoxHitTestResult();
    final Offset localPoint = _toRootBoxLocal(point);
    if (!localPoint.isFinite) {
      return (false, result);
    }
    return (rootBox.hitTest(result, position: localPoint), result);
  }

  // Entries in [BoxHitTestResult.path] are ordered leaf-to-root, except when
  // translucent targets (such as HitTestBehavior.translucent) let hit testing
  // continue into earlier sibling branches before appending themselves at the
  // end. Walking from the root end while each entry descends from the previous
  // one isolates the primary opaque target chain that terminated hit testing.
  RenderObject? _opaqueHitRenderObject(BoxHitTestResult result) {
    final Iterable<HitTestEntry> path = result.path;
    final List<HitTestEntry> entries = path is List<HitTestEntry>
        ? path
        : path.toList(growable: false);
    final chain = <({RenderObject target, HitTestEntry entry})>[];
    final boxIndices = <int>[];
    RenderObject? current;
    for (int i = entries.length - 1; i >= 0; i--) {
      final HitTestEntry entry = entries[i];
      final Object target = entry.target;
      if (target is! RenderObject) {
        continue;
      }
      if (current != null && !identical(target, current) && !_isDescendantOf(target, current)) {
        break;
      }
      if (target is RenderBox) {
        if (!target.hasSize || (target is RenderMouseRegion && !target.opaque)) {
          break;
        }
        if (entry is BoxHitTestEntry && !identical(target, rootBox)) {
          boxIndices.add(chain.length);
        }
      }
      chain.add((target: target, entry: entry));
      current = target;
    }
    if (boxIndices.isEmpty) {
      return chain.isEmpty ? null : chain.last.target;
    }
    bool acceptsAt(int chainIndex) {
      final ({RenderObject target, HitTestEntry entry}) item = chain[chainIndex];
      return (item.target as RenderBox).hitTest(
        BoxHitTestResult(),
        position: (item.entry as BoxHitTestEntry).localPosition,
      );
    }

    if (acceptsAt(boxIndices.last)) {
      return chain.last.target;
    }
    var low = 0;
    int high = boxIndices.length - 1;
    while (low < high) {
      final int mid = (low + high) >> 1;
      if (acceptsAt(boxIndices[mid])) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    final int firstFailingChainIndex = boxIndices[low];
    return firstFailingChainIndex == 0 ? null : chain[firstFailingChainIndex - 1].target;
  }

  bool _isPlatformViewInRange(PlatformViewRenderBox box, int minIndex, int maxIndex) {
    for (var k = minIndex; k <= maxIndex; k++) {
      if (identical(box, platformViews[k].box)) {
        return true;
      }
    }
    return false;
  }

  bool _resultIncludesPlatformViewInRange(BoxHitTestResult result, int minIndex, int maxIndex) {
    for (final HitTestEntry entry in result.path) {
      final Object target = entry.target;
      if (target is PlatformViewRenderBox && _isPlatformViewInRange(target, minIndex, maxIndex)) {
        return true;
      }
    }
    return false;
  }

  // Returns the paint-order visit index of the child of the lowest common
  // ancestor of [node] and the platform view whose [ancestors] are given, or
  // null if [node] shares no ancestor with that platform view.
  int? _branchOrderBelowAncestors(RenderObject node, Set<RenderObject> ancestors) {
    var branch = node;
    RenderObject? parent = branch.parent;
    while (parent != null && !ancestors.contains(parent)) {
      branch = parent;
      parent = branch.parent;
    }
    return parent == null ? null : visitOrder[branch];
  }

  bool _isPaintedAfterPlatformView(RenderObject node, int platformViewIndex) {
    final int? branchOrder = _branchOrderBelowAncestors(
      node,
      platformViewAncestors[platformViewIndex],
    );
    final int? platformViewOrder = visitOrder[platformViews[platformViewIndex].box];
    return branchOrder != null && platformViewOrder != null && branchOrder > platformViewOrder;
  }

  bool _hitTestBoxChild(
    RenderBox parent,
    RenderBox child,
    Offset parentLocalPosition, [
    BoxHitTestResult? outResult,
  ]) {
    final transform = Matrix4.identity();
    parent.applyPaintTransform(child, transform);
    return (outResult ?? BoxHitTestResult()).addWithPaintTransform(
      transform: transform,
      position: parentLocalPosition,
      hitTest: (BoxHitTestResult r, Offset pos) => child.hitTest(r, position: pos),
    );
  }

  bool _hitTestViewportSliver(
    RenderViewportBase<ContainerParentDataMixin<RenderSliver>> viewport,
    RenderSliver sliver,
    Offset viewportLocalPosition, [
    BoxHitTestResult? outResult,
  ]) {
    if (!(sliver.geometry?.visible ?? false)) {
      return false;
    }
    final (double mainAxisPosition, double crossAxisPosition) = switch (viewport.axis) {
      Axis.vertical => (viewportLocalPosition.dy, viewportLocalPosition.dx),
      Axis.horizontal => (viewportLocalPosition.dx, viewportLocalPosition.dy),
    };
    final transform = Matrix4.identity();
    viewport.applyPaintTransform(sliver, transform);
    final Matrix4? rawTransform = Matrix4.tryInvert(
      PointerEvent.removePerspectiveTransform(transform),
    );
    if (rawTransform == null || !_isFiniteMatrix(rawTransform)) {
      return false;
    }
    final BoxHitTestResult boxResult = outResult ?? BoxHitTestResult();
    final sliverResult = SliverHitTestResult.wrap(boxResult);
    return boxResult.addWithOutOfBandPosition(
      rawTransform: rawTransform,
      hitTest: (BoxHitTestResult result) {
        return sliver.hitTest(
          sliverResult,
          // ignore: invalid_use_of_protected_member
          mainAxisPosition: viewport.computeChildMainAxisPosition(sliver, mainAxisPosition),
          crossAxisPosition: crossAxisPosition,
        );
      },
    );
  }

  ({RenderObject? branch, RenderBox? topmostChildBlocker}) _findBranchAndTopmostChildBlocker(
    PlatformViewRenderBox platformViewBox,
    RenderBox ancestor,
  ) {
    RenderBox? topmostChildBlocker;
    RenderObject? branch;
    RenderObject? child = platformViewBox;
    RenderObject? parent = child.parent;
    while (parent != null) {
      if (!_hitTestsChildrenFor(
        parent,
        hooks: _hasHitTestRegionHooks ? _hitTestRegionHooks[parent] : null,
      )) {
        topmostChildBlocker = parent is RenderBox ? parent : null;
      }
      if (identical(parent, ancestor)) {
        branch = child;
        break;
      }
      child = parent;
      parent = child.parent;
    }
    return (branch: branch, topmostChildBlocker: topmostChildBlocker);
  }

  bool _hasLaterAcceptingSibling(
    RenderBox ancestor,
    Offset ancestorLocalPosition,
    int platformViewOrder,
  ) {
    var siblingAccepted = false;
    _visitChildrenInPaintOrderFor(ancestor, (RenderObject sibling) {
      if (siblingAccepted) {
        return;
      }
      final int? order = visitOrder[sibling];
      if (order == null || order <= platformViewOrder) {
        return;
      }
      if (sibling is RenderBox) {
        if (sibling.hasSize &&
            sibling is! PlatformViewRenderBox &&
            _hitTestBoxChild(ancestor, sibling, ancestorLocalPosition)) {
          siblingAccepted = true;
        }
      } else if (ancestor is RenderViewportBase && sibling is RenderSliver) {
        if (_hitTestViewportSliver(ancestor, sibling, ancestorLocalPosition)) {
          siblingAccepted = true;
        }
      }
    }, hooks: _hasHitTestRegionHooks ? _hitTestRegionHooks[ancestor] : null);
    return siblingAccepted;
  }

  bool _hitClipPathContains(
    RenderObject descendant,
    RenderBox ancestor,
    Offset ancestorLocalPosition,
  ) {
    for (
      RenderObject? step = descendant.parent;
      step != null && !identical(step, ancestor);
      step = step.parent
    ) {
      if (step is RenderBox &&
          !_hitTestsChildrenOutsideBoundsFor(
            step,
            hooks: _hasHitTestRegionHooks ? _hitTestRegionHooks[step] : null,
          ) &&
          !_isPointInDescendant(step, ancestor, ancestorLocalPosition)) {
        return false;
      }
    }
    return true;
  }

  bool _branchResultAcceptedOnOrAbovePlatformView(
    BoxHitTestResult branchResult,
    int platformViewIndex,
  ) {
    if (branchResult.path.isEmpty) {
      return true;
    }
    final RenderObject? hitLeaf = _opaqueHitRenderObject(branchResult);
    if (hitLeaf == null) {
      return false;
    }
    if (platformViewAncestors[platformViewIndex].contains(hitLeaf)) {
      return true;
    }
    return hitLeaf is! PlatformViewRenderBox &&
        _isPaintedAfterPlatformView(hitLeaf, platformViewIndex);
  }

  // Returns whether an [ancestor] of [platformViewIndex] accepted a hit at
  // [ancestorLocalPosition] via a target painted above that platform view (a
  // foreground painter on [ancestor], a reachable platform-view branch when
  // [rootSampleForReachableBranch] is supplied, an absorbing child-blocking
  // box along the path to the platform view, or a later sibling branch under
  // [ancestor]).
  bool _ancestorAcceptedAbovePlatformView(
    RenderBox ancestor,
    Offset ancestorLocalPosition,
    int platformViewIndex, {
    Offset? rootSampleForReachableBranch,
  }) {
    final _DebugPlatformViewInfo platformViewInfo = platformViews[platformViewIndex];
    // A RenderCustomPaint ancestor's foregroundPainter hit-tests before its
    // children (above the platform view), unlike its background painter.
    if (ancestor is RenderCustomPaint &&
        ancestor.foregroundPainter != null &&
        ancestor.size.contains(ancestorLocalPosition) &&
        (ancestor.foregroundPainter!.hitTest(ancestorLocalPosition) ?? false)) {
      return true;
    }

    final (:RenderObject? branch, :RenderBox? topmostChildBlocker) =
        _findBranchAndTopmostChildBlocker(platformViewInfo.box, ancestor);
    var branchTestedFalse = false;
    if (rootSampleForReachableBranch != null &&
        platformViewInfo.pointerEventsReachable &&
        branch != null) {
      if (branch is RenderBox) {
        if (branch.hasSize) {
          final branchResult = BoxHitTestResult();
          final bool branchHit = _hitTestBoxChild(
            ancestor,
            branch,
            ancestorLocalPosition,
            branchResult,
          );
          if ((branchHit &&
                  _branchResultAcceptedOnOrAbovePlatformView(branchResult, platformViewIndex)) ||
              _resultIncludesPlatformViewInRange(
                branchResult,
                platformViewIndex,
                platformViewIndex,
              )) {
            return true;
          }
          branchTestedFalse = true;
        }
      } else if (ancestor is RenderViewportBase && branch is RenderSliver) {
        final branchResult = BoxHitTestResult();
        final bool branchHit = _hitTestViewportSliver(
          ancestor,
          branch,
          ancestorLocalPosition,
          branchResult,
        );
        if ((branchHit &&
                _branchResultAcceptedOnOrAbovePlatformView(branchResult, platformViewIndex)) ||
            _resultIncludesPlatformViewInRange(
              branchResult,
              platformViewIndex,
              platformViewIndex,
            )) {
          return true;
        }
        branchTestedFalse = true;
      } else {
        final Rect? platformViewClip = platformViewInfo.hitTestClip;
        if ((platformViewClip == null || platformViewClip.contains(rootSampleForReachableBranch)) &&
            _hitClipPathContains(platformViewInfo.box, ancestor, ancestorLocalPosition) &&
            _isPointInDescendant(platformViewInfo.box, ancestor, ancestorLocalPosition)) {
          return true;
        }
      }
    }
    if (topmostChildBlocker != null) {
      if (branch == null) {
        return false;
      }
      if (identical(topmostChildBlocker, ancestor)) {
        return ancestor.hitTest(BoxHitTestResult(), position: ancestorLocalPosition);
      }
      if (_hitClipPathContains(topmostChildBlocker, ancestor, ancestorLocalPosition) &&
          _boxAcceptsAtAncestorPosition(topmostChildBlocker, ancestor, ancestorLocalPosition)) {
        if (branch is RenderBox) {
          if (branch.hasSize && !branchTestedFalse) {
            final branchResult = BoxHitTestResult();
            if (_hitTestBoxChild(ancestor, branch, ancestorLocalPosition, branchResult) &&
                _branchResultAcceptedOnOrAbovePlatformView(branchResult, platformViewIndex)) {
              return true;
            }
          }
        } else if (ancestor is RenderViewportBase && branch is RenderSliver) {
          if (!branchTestedFalse) {
            final branchResult = BoxHitTestResult();
            if (_hitTestViewportSliver(ancestor, branch, ancestorLocalPosition, branchResult) &&
                _branchResultAcceptedOnOrAbovePlatformView(branchResult, platformViewIndex)) {
              return true;
            }
          }
        } else {
          return true;
        }
      }
    }

    // Re-test only sibling branches of [ancestor] painted after the platform
    // view so opaque ancestors or siblings painted behind it do not trigger
    // false under-claims.
    final int? platformViewOrder = visitOrder[platformViewInfo.box];
    return platformViewOrder != null &&
        _hasLaterAcceptingSibling(ancestor, ancestorLocalPosition, platformViewOrder);
  }

  bool _didOpaqueTargetAbovePlatformViewAccept(
    int platformViewIndex,
    Offset sample,
    BoxHitTestResult result,
    RenderObject? hitObject,
  ) {
    final Set<RenderObject> ancestors = platformViewAncestors[platformViewIndex];
    if (hitObject != null && !ancestors.contains(hitObject)) {
      if (hitObject is PlatformViewRenderBox) {
        return false;
      }
      // [hitObject] is on a sibling subtree of the platform view; compare
      // paint-order visit indices at the lowest common ancestor.
      return _isPaintedAfterPlatformView(hitObject, platformViewIndex);
    }

    // Otherwise [hitObject] is an ancestor of the platform view (for example,
    // an AbsorbPointer blocking children, or an opaque Scaffold painted behind
    // an ignored or hit-test-clipped platform view). Check whether the platform
    // view's branch itself would accept hits when unblocked, or whether an
    // ancestor foreground painter, absorbing child-blocking box, or later
    // sibling branch intercepted the hit above the platform view.
    final RenderObject ancestor = hitObject ?? rootBox;
    if (ancestor is! RenderBox || !ancestor.hasSize) {
      return false;
    }
    Offset? ancestorLocalPosition;
    if (hitObject != null) {
      for (final HitTestEntry entry in result.path) {
        if (identical(entry.target, ancestor) && entry is BoxHitTestEntry) {
          ancestorLocalPosition = entry.localPosition;
          break;
        }
      }
    } else {
      ancestorLocalPosition = _toRootBoxLocal(sample);
    }

    return ancestorLocalPosition != null &&
        _ancestorAcceptedAbovePlatformView(
          ancestor,
          ancestorLocalPosition,
          platformViewIndex,
          rootSampleForReachableBranch: sample,
        );
  }

  // Finds an opaque non-platform-view target in [result.path] painted above
  // [platformViewIndex] when hit testing still fell through (for example,
  // because a child accepted hits inside an ancestor RenderMouseRegion with
  // opaque: false).
  _DebugPathMatch _opaquePathTargetAbovePlatformView(
    int platformViewIndex,
    int maxBlockingPlatformViewIndex,
    BoxHitTestResult result, {
    RenderObject? alreadyCheckedAncestor,
  }) {
    const _DebugPathMatch noMatch = (hitObject: null, shadowedByExcludedPlatformView: false);
    final _DebugPlatformViewInfo platformViewInfo = platformViews[platformViewIndex];
    final Set<RenderObject> ancestors = platformViewAncestors[platformViewIndex];
    final int? platformViewOrder = visitOrder[platformViewInfo.box];
    if (platformViewOrder == null) {
      return noMatch;
    }
    RenderObject? lastNonAncestor;
    int? lastBranchOrder;
    RenderBox? lastTestedCandidate;
    Offset? lastTestedPosition;
    for (final HitTestEntry entry in result.path) {
      final Object target = entry.target;
      if (target is PlatformViewRenderBox) {
        if (_isPlatformViewInRange(target, platformViewIndex, maxBlockingPlatformViewIndex)) {
          return noMatch;
        }
        // An opaque platform view outside the active group range (such as an
        // invisible web view or an unpainted zero-opacity view) stops the path;
        // mark the sample shadowed only if it paints above [platformViewIndex].
        if (entry is BoxHitTestEntry &&
            target.hasSize &&
            target.hitTest(BoxHitTestResult(), position: entry.localPosition)) {
          return (
            hitObject: null,
            shadowedByExcludedPlatformView: _isPaintedAfterPlatformView(target, platformViewIndex),
          );
        }
        continue;
      }
      if (target is! RenderBox || !target.hasSize || entry is! BoxHitTestEntry) {
        continue;
      }
      if (ancestors.contains(target)) {
        // Entries in result.path are leaf-to-root, so the first ancestor of the
        // platform view is the lowest one reached; anything after it is either
        // a higher ancestor or an earlier sibling branch painted behind it.
        if (identical(target, alreadyCheckedAncestor)) {
          return noMatch;
        }
        return (
          hitObject:
              _ancestorAcceptedAbovePlatformView(target, entry.localPosition, platformViewIndex)
              ? target
              : null,
          shadowedByExcludedPlatformView: false,
        );
      }
      final int? branchOrder = identical(target, lastNonAncestor?.parent)
          ? lastBranchOrder
          : _branchOrderBelowAncestors(target, ancestors);
      lastNonAncestor = target;
      lastBranchOrder = branchOrder;
      if (branchOrder == null || branchOrder <= platformViewOrder) {
        continue;
      }
      // A non-opaque RenderMouseRegion returns false from hitTest even when an
      // opaque child that omits itself from result.path (such as an absorbing
      // RenderAbsorbPointer) accepted the hit. Unwrap nested non-opaque mouse
      // regions (which share entry.localPosition) to test the underlying child.
      RenderBox? hitCandidate = target;
      while (hitCandidate is RenderMouseRegion && !hitCandidate.opaque) {
        final RenderBox? child = hitCandidate.child;
        if (child == null || !child.hasSize || !hitCandidate.size.contains(entry.localPosition)) {
          hitCandidate = null;
          break;
        }
        hitCandidate = child;
      }
      if (hitCandidate != null &&
          hitCandidate is! PlatformViewRenderBox &&
          !(identical(hitCandidate, lastTestedCandidate) &&
              entry.localPosition == lastTestedPosition)) {
        lastTestedCandidate = hitCandidate;
        lastTestedPosition = entry.localPosition;
        if (hitCandidate.hitTest(BoxHitTestResult(), position: entry.localPosition)) {
          return (hitObject: hitCandidate, shadowedByExcludedPlatformView: false);
        }
      }
    }
    return noMatch;
  }

  _DebugHitProbeResult _probeOpaqueTargetAbovePlatformView(
    Offset point, {
    required int platformViewIndex,
    required int maxBlockingPlatformViewIndex,
  }) {
    final (bool hit, BoxHitTestResult result) = _hitTestAt(point);
    RenderObject? alreadyCheckedAncestor;
    if (hit &&
        !_resultIncludesPlatformViewInRange(
          result,
          platformViewIndex,
          maxBlockingPlatformViewIndex,
        )) {
      final RenderObject? hitObject = _opaqueHitRenderObject(result);
      if (_didOpaqueTargetAbovePlatformViewAccept(platformViewIndex, point, result, hitObject)) {
        return (
          result: result,
          hitObject: hitObject ?? rootBox,
          shadowedByExcludedPlatformView: false,
        );
      }
      if (hitObject == null || platformViewAncestors[platformViewIndex].contains(hitObject)) {
        alreadyCheckedAncestor = hitObject ?? rootBox;
      }
    }
    if (result.path.isEmpty) {
      return (result: result, hitObject: null, shadowedByExcludedPlatformView: false);
    }
    final _DebugPathMatch fallback = _opaquePathTargetAbovePlatformView(
      platformViewIndex,
      maxBlockingPlatformViewIndex,
      result,
      alreadyCheckedAncestor: alreadyCheckedAncestor,
    );
    return (
      result: result,
      hitObject: fallback.hitObject,
      shadowedByExcludedPlatformView: fallback.shadowedByExcludedPlatformView,
    );
  }

  // Points covered by a platform view painted later belong to that later
  // platform view's group rather than an earlier group underneath it.
  bool _isCoveredByLaterPlatformView(Offset point, int afterGroup) {
    for (int k = afterGroup + 1; k < groups.length; k++) {
      if (groups[k].platformViewRect.contains(point)) {
        return true;
      }
    }
    return false;
  }

  bool _isClaimedInOrAfterGroup(Offset point, int startGroup) {
    for (int g = groups.length - 1; g >= startGroup; g--) {
      final List<Rect> rects = groups[g].rects;
      for (var r = 0; r < rects.length; r++) {
        if (rects[r].contains(point)) {
          return true;
        }
      }
    }
    return false;
  }

  void _reportMismatch({
    required bool isOverClaim,
    required Object targetKey,
    required List<DiagnosticsNode> Function() buildParts,
  }) {
    if (!_reportedMismatches.add((isOverClaim: isOverClaim, target: targetKey))) {
      return;
    }
    FlutterError.reportError(
      FlutterErrorDetails(
        exception: FlutterError.fromParts(buildParts()),
        library: 'rendering library',
        context: ErrorDescription('while checking hit-test regions'),
      ),
    );
  }

  // Samples [overlap] between [claimRect] and the platform view at
  // [platformViewIndex], returning an unaccepted exposed sample point if
  // [claimRect] appears to over-claim, or null if an opaque target above that
  // platform view accepted or every sample was shadowed.
  Offset? _findUnacceptedOverlapSample(
    Rect claimRect,
    Rect overlap, {
    required int platformViewIndex,
    required int groupIndex,
  }) {
    Offset? exposedSample;
    for (final (double fx, double fy) in _sampleFractions) {
      final candidate = Offset(
        overlap.left + overlap.width * fx,
        overlap.top + overlap.height * fy,
      );
      if (!overlap.contains(candidate) || _isCoveredByLaterPlatformView(candidate, groupIndex)) {
        continue;
      }
      final _DebugHitProbeResult probe = _probeOpaqueTargetAbovePlatformView(
        candidate,
        platformViewIndex: platformViewIndex,
        maxBlockingPlatformViewIndex: groupIndex,
      );
      if (probe.shadowedByExcludedPlatformView) {
        continue;
      }
      if (probe.hitObject != null) {
        return null;
      }
      exposedSample = candidate;
      break;
    }
    if (exposedSample == null) {
      return null;
    }

    // Fallback for rounded or shaped targets (for example, StadiumBorder
    // buttons) that claim their rectangular bounding box when only a corner
    // slice overlaps the platform view: sample the point in [overlap] closest
    // to [claimRect.center] where the shape interior is most likely hit.
    final double dxMargin = overlap.width < 2.0 ? overlap.width * 0.25 : 0.5;
    final double dyMargin = overlap.height < 2.0 ? overlap.height * 0.25 : 0.5;
    final nearClaimCenter = Offset(
      clampDouble(claimRect.center.dx, overlap.left + dxMargin, overlap.right - dxMargin),
      clampDouble(claimRect.center.dy, overlap.top + dyMargin, overlap.bottom - dyMargin),
    );
    if (nearClaimCenter != exposedSample &&
        overlap.contains(nearClaimCenter) &&
        !_isCoveredByLaterPlatformView(nearClaimCenter, groupIndex)) {
      final _DebugHitProbeResult nearProbe = _probeOpaqueTargetAbovePlatformView(
        nearClaimCenter,
        platformViewIndex: platformViewIndex,
        maxBlockingPlatformViewIndex: groupIndex,
      );
      if (nearProbe.hitObject != null ||
          (!overlap.contains(claimRect.center) && nearProbe.shadowedByExcludedPlatformView)) {
        return null;
      }
    }
    return exposedSample;
  }

  // Over-claim check: each emitted proxy rect overlapping an earlier-or-same
  // platform view must correspond to an opaque Flutter hit target painted above
  // that platform view.
  void _checkOverClaims() {
    for (var groupIndex = 0; groupIndex < groups.length; groupIndex++) {
      final List<Rect> rects = groups[groupIndex].rects;
      final List<RenderObject> groupClaimers = platformViews[groupIndex].claimers;
      assert(groupClaimers.length == rects.length);
      for (var r = 0; r < rects.length; r++) {
        final Rect rect = rects[r];
        final RenderObject claimer = groupClaimers[r];
        if (_reportedMismatches.contains((isOverClaim: true, target: claimer))) {
          continue;
        }
        for (var platformViewIndex = 0; platformViewIndex <= groupIndex; platformViewIndex++) {
          final Rect platformViewRect = groups[platformViewIndex].platformViewRect;
          assert(platformViewRect.isFinite && !platformViewRect.isEmpty);
          if (!rect.overlaps(platformViewRect)) {
            continue;
          }
          final Rect overlap = rect.intersect(platformViewRect);
          if (!overlap.isFinite || overlap.isEmpty) {
            continue;
          }
          final Offset? exposedSample = _findUnacceptedOverlapSample(
            rect,
            overlap,
            platformViewIndex: platformViewIndex,
            groupIndex: groupIndex,
          );
          if (exposedSample == null) {
            continue;
          }

          _reportMismatch(
            isOverClaim: true,
            targetKey: claimer,
            buildParts: () => <DiagnosticsNode>[
              ErrorSummary('Hit-test region over-claim detected for ${describeIdentity(claimer)}.'),
              ErrorDescription(
                '${describeIdentity(claimer)} reported hit-test region $rect over platform view '
                '${groups[platformViewIndex].viewId}, but hitTest at $exposedSample did not resolve '
                'to an opaque target above that platform view.',
              ),
              ErrorHint(
                'Ensure that ${claimer.runtimeType} only claims hit-test regions '
                'where hitTest accepts pointer events.',
              ),
              claimer.describeForError('The render object that over-claimed a hit-test region was'),
            ],
          );
          break;
        }
      }
    }
  }

  // Under-claim check: sample an interior grid over each platform view's bounds
  // and verify that any unclaimed point does not hit an opaque Flutter target
  // painted above that platform view.
  void _checkUnderClaims() {
    for (var platformViewIndex = 0; platformViewIndex < groups.length; platformViewIndex++) {
      final Rect platformViewRect = groups[platformViewIndex].platformViewRect;
      assert(platformViewRect.isFinite && !platformViewRect.isEmpty);
      for (var gy = 0; gy < _gridDivisions; gy++) {
        final double y =
            platformViewRect.top + platformViewRect.height * ((gy + 0.5) / _gridDivisions);
        for (var gx = 0; gx < _gridDivisions; gx++) {
          final sample = Offset(
            platformViewRect.left + platformViewRect.width * ((gx + 0.5) / _gridDivisions),
            y,
          );
          if (!platformViewRect.contains(sample)) {
            continue;
          }

          if (_isCoveredByLaterPlatformView(sample, platformViewIndex) ||
              _isClaimedInOrAfterGroup(sample, platformViewIndex)) {
            continue;
          }

          final _DebugHitProbeResult probe = _probeOpaqueTargetAbovePlatformView(
            sample,
            platformViewIndex: platformViewIndex,
            maxBlockingPlatformViewIndex: groups.length - 1,
          );
          final RenderObject? hitObject = probe.hitObject;
          if (hitObject == null) {
            continue;
          }
          final BoxHitTestResult result = probe.result;
          final Object? firstTarget = result.path.isNotEmpty ? result.path.first.target : null;
          final Object topTarget = (firstTarget != null && firstTarget is! RenderObject)
              ? firstTarget
              : hitObject;
          _reportMismatch(
            isOverClaim: false,
            targetKey: topTarget,
            buildParts: () => <DiagnosticsNode>[
              ErrorSummary(
                'Hit-test region under-claim detected for ${describeIdentity(topTarget)}.',
              ),
              ErrorDescription(
                'Hit testing at $sample over platform view ${groups[platformViewIndex].viewId} '
                'accepted pointer events at ${describeIdentity(topTarget)}'
                '${identical(topTarget, hitObject) ? '' : ' (within ${describeIdentity(hitObject)})'}, '
                'but no hit-test region covered that point.',
              ),
              ErrorHint(
                'Ensure that ${hitObject.runtimeType} (or an ancestor) reports '
                'hit-test regions matching where its hitTest accepts pointer events.',
              ),
              hitObject.describeForError('The render object that accepted the hit test was'),
            ],
          );
        }
      }
    }
  }
}
