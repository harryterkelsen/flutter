// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;

/// A `<flt-hit-test-proxy>` element, together with the rects (in physical
/// pixels) and device pixel ratio it was last built with.
typedef _HitTestProxy = ({DomElement element, List<ui.Rect> rects, double devicePixelRatio});

/// Cached merged hit-test rects per present platform view ID alongside the
/// ordered IDs of known visible platform views in the composition they were
/// computed for.
typedef _MergedHitTestRectsCache = ({List<int> viewIds, Map<int, List<ui.Rect>> rects});

/// This composites HTML views into the [ui.Scene].
class PlatformViewEmbedder {
  PlatformViewEmbedder(this.sceneHost, this.rasterizer);

  final DomElement sceneHost;
  final ViewRasterizer rasterizer;

  /// The context for the current frame.
  EmbedderFrameContext _context = EmbedderFrameContext();

  /// The context for the current frame. Should only be used in tests.
  @visibleForTesting
  EmbedderFrameContext get debugContext => _context;

  /// The most recent composition parameters for a given view id.
  ///
  /// If we receive a request to composite a view, but the composition
  /// parameters haven't changed, we can avoid having to recompute the
  /// element stack that correctly composites the view into the scene.
  final Map<int, EmbeddedViewParams> _currentCompositionParams = <int, EmbeddedViewParams>{};

  /// The clip chain for a view Id.
  ///
  /// This contains:
  /// * The root view in the stack of mutator elements for the view id.
  /// * The slot view in the stack (what shows the actual platform view contents).
  /// * The number of clipping elements used last time the view was composited.
  final Map<int, ViewClipChain> _viewClipChains = <int, ViewClipChain>{};

  /// The maximum number of canvases to create. Too many canvases can cause a
  /// performance burden.
  static int get maximumCanvases => configuration.canvasKitMaximumSurfaces;

  /// The views that need to be recomposited into the scene on the next frame.
  final Set<int> _viewsToRecomposite = <int>{};

  /// The list of view ids that should be composited, in order.
  final List<int> _compositionOrder = <int>[];

  /// The most recent composition order.
  final List<int> _activeCompositionOrder = <int>[];

  /// The device pixel ratio used to composite the views in
  /// [_activeCompositionOrder]. Valid only while [_hasActiveDevicePixelRatio]
  /// is true (unboxed to avoid `dart2wasm` nullable `double?` allocations).
  double _activeDevicePixelRatio = 0.0;
  bool _hasActiveDevicePixelRatio = false;

  /// The most recent composition.
  Composition _activeComposition = Composition();

  /// The most recent raw hit-test regions payload received by
  /// [updateHitTestRegions].
  Float64List? _lastHitTestRegionsPayload;

  /// The most recent hit-test regions, as groups of rects (in physical pixels)
  /// in paint order.
  ///
  /// See [updateHitTestRegions].
  List<HitTestProxyGroup> _hitTestRegionGroups = const <HitTestProxyGroup>[];

  /// Cached merged hit-test rects per present platform view ID alongside the
  /// ordered IDs of known visible platform views in the composition they were
  /// computed for, or `null` if invalidated.
  _MergedHitTestRectsCache? _mergedHitTestRectsCache;

  /// Per-view pool of detached `<flt-hit-test-proxy>` and child `<div>`
  /// elements reused across frames.
  final HitTestProxyPool _hitTestProxyPool = HitTestProxyPool();

  /// The `<flt-hit-test-proxy>` elements of the hit-test proxies in the scene,
  /// keyed by the id of the platform view they follow, together with the rects
  /// (in physical pixels) and device pixel ratio they were last built with.
  final Map<int, _HitTestProxy> _hitTestProxies = <int, _HitTestProxy>{};

  /// Returns the most recent composition. Only used in tests.
  Composition get debugActiveComposition => _activeComposition;

  /// The platform view IDs in the order committed by the last frame.
  @visibleForTesting
  Iterable<int> get debugActiveCompositionOrder => _activeCompositionOrder;

  /// If [debugOverlayOptimizationBounds] is true, this canvas will draw
  /// semitransparent rectangles showing the computed bounds of the platform
  /// views and pictures in the scene.
  DisplayCanvas? debugBoundsCanvas;

  /// The size of the frame, in physical pixels.
  late BitmapSize _frameSize;

  set frameSize(BitmapSize size) {
    _frameSize = size;
  }

  /// Returns a list of canvases for the optimized composition. These are used in
  /// the paint step.
  Iterable<LayerCanvas> getOptimizedCanvases() {
    return _context.optimizedCanvases!;
  }

  void prerollCompositeEmbeddedView(int viewId, EmbeddedViewParams params) {
    // Do nothing if the params didn't change.
    if (_currentCompositionParams[viewId] == params) {
      // If the view was prerolled but not composited, then it needs to be
      // recomposited.
      if (!_activeCompositionOrder.contains(viewId)) {
        _viewsToRecomposite.add(viewId);
      }
      return;
    }
    _currentCompositionParams[viewId] = params;
    _viewsToRecomposite.add(viewId);
  }

  /// Adds the picture recorder associated with [picture] to the unoptimized
  /// scene.
  void addPictureToUnoptimizedScene(PictureLayer picture) {
    _context.sceneElements.add(PictureSceneElement(picture));
  }

  /// Stores the hit-test [regions] attached to the [LayerScene] being rendered.
  ///
  /// Called by [ViewRasterizer.draw] right before [submitFrame] so the regions
  /// stay paired with their scene. A `<flt-hit-test-proxy>` element is placed
  /// right after each visible platform view in the scene that ends up with
  /// non-empty rects, including rects merged from missing or `isVisible: false`
  /// platform views (see below). Passing `null` or an empty list clears all
  /// active hit-test regions.
  ///
  /// The rects of a group whose platform view isn't in the scene or is marked
  /// `isVisible: false` are merged into the rects of the closest preceding
  /// group whose visible platform view is in the scene, as that content is
  /// still painted above it. Groups with no such preceding group are ignored.
  ///
  /// Reporting a payload equal to the previous one is a no-op: it is neither
  /// decoded again nor does it touch the proxies' child elements. The proxies
  /// are still inserted into every subsequent composition. Callers must not
  /// mutate a submitted [Float64List] in place (matching
  /// [LayerScene.hitTestRegions] across async [RenderQueue] frames), because
  /// this method retains the reference directly for `O(1)` identity checks.
  ///
  /// See [decodeHitTestRegions] for the encoding of [regions].
  void updateHitTestRegions(Float64List? regions) {
    if (regions == null || regions.isEmpty) {
      if (_lastHitTestRegionsPayload == null) {
        return;
      }
      _clearHitTestRegions();
      return;
    }
    final Float64List? lastPayload = _lastHitTestRegionsPayload;
    if (identical(lastPayload, regions)) {
      return;
    }
    if (_float64ListEquals(regions, lastPayload)) {
      _lastHitTestRegionsPayload = regions;
      return;
    }
    // Decode before recording the payload so a debug AssertionError on a
    // malformed buffer leaves cached state consistent with the prior frame.
    _hitTestRegionGroups = decodeHitTestRegions(regions);
    _lastHitTestRegionsPayload = regions;
    _mergedHitTestRectsCache = null;
  }

  void _clearHitTestRegions() {
    _lastHitTestRegionsPayload = null;
    _hitTestRegionGroups = const <HitTestProxyGroup>[];
    _mergedHitTestRectsCache = null;
  }

  /// Inserts a [CompositionHitTestProxy] right after each visible platform view
  /// in [composition] that has hit-test regions, including the regions merged
  /// from missing or `isVisible: false` platform views that follow it.
  ///
  /// Platform views registered with `isVisible: false` never receive a proxy;
  /// if a skipped invisible view is present in [composition] and has rects in
  /// `_hitTestRegionGroups` (for example, because a direct
  /// `PlatformViewSurface` attached before async `'create'` completed), its
  /// rects merge into the preceding visible platform view's proxy.
  ///
  /// DOM proxy elements are created and updated after rasterization succeeds,
  /// alongside platform view DOM updates.
  void _insertHitTestProxies(Composition composition) {
    if (_hitTestRegionGroups.isEmpty) {
      return;
    }
    // Views unknown to the PlatformViewManager (pruned after rasterization)
    // and invisible (`isVisible: false`) views never receive proxies. Newly
    // added views do not enter _viewClipChains until _compositeWithParams runs
    // after rasterization, so check knowsViewId and !isInvisible here to keep
    // the composition compared for canvas leasing equal to the one that is
    // published while merging invisible views' rects into the preceding
    // visible view.
    final List<CompositionEntity> entities = composition.entities;
    final PlatformViewManager viewManager = PlatformViewManager.instance;
    final _MergedHitTestRectsCache? cache = _mergedHitTestRectsCache;
    if (cache != null && _matchesPresentPlatformViewIds(entities, cache.viewIds, viewManager)) {
      _mergeHitTestProxyRects(composition, cache.rects);
      return;
    }

    final orderedPresentViewIds = <int>[];
    final presentViewIds = <int>{};
    for (var i = 0; i < entities.length; i++) {
      final CompositionEntity entity = entities[i];
      if (entity is CompositionPlatformView &&
          viewManager.knowsViewId(entity.viewId) &&
          !viewManager.isInvisible(entity.viewId)) {
        orderedPresentViewIds.add(entity.viewId);
        presentViewIds.add(entity.viewId);
      }
    }
    final mergedRects = <int, List<ui.Rect>>{};
    // Copy-on-write tracking so single-group views alias `group.rects` without
    // copying while multi-group merges never mutate `_hitTestRegionGroups`.
    Set<int>? ownedMergedIds;
    int? precedingViewId;
    for (final HitTestProxyGroup group in _hitTestRegionGroups) {
      if (presentViewIds.contains(group.viewId)) {
        precedingViewId = group.viewId;
      }
      if (precedingViewId != null && group.rects.isNotEmpty) {
        final List<ui.Rect>? existing = mergedRects[precedingViewId];
        if (existing == null) {
          mergedRects[precedingViewId] = group.rects;
        } else if (ownedMergedIds != null && ownedMergedIds.contains(precedingViewId)) {
          existing.addAll(group.rects);
        } else {
          (ownedMergedIds ??= <int>{}).add(precedingViewId);
          mergedRects[precedingViewId] = <ui.Rect>[...existing, ...group.rects];
        }
      }
    }
    _mergedHitTestRectsCache = (viewIds: orderedPresentViewIds, rects: mergedRects);
    _mergeHitTestProxyRects(composition, mergedRects);
  }

  static bool _matchesPresentPlatformViewIds(
    List<CompositionEntity> entities,
    List<int> cachedViewIds,
    PlatformViewManager viewManager,
  ) {
    var presentIndex = 0;
    for (var i = 0; i < entities.length; i++) {
      final CompositionEntity entity = entities[i];
      if (entity is CompositionPlatformView &&
          viewManager.knowsViewId(entity.viewId) &&
          !viewManager.isInvisible(entity.viewId)) {
        if (presentIndex >= cachedViewIds.length || cachedViewIds[presentIndex] != entity.viewId) {
          return false;
        }
        presentIndex++;
      }
    }
    return presentIndex == cachedViewIds.length;
  }

  // Monomorphic equality check to avoid generic List<T> double boxing under
  // dart2wasm.
  static bool _float64ListEquals(Float64List a, Float64List? b) {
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

  /// Adds [rects], keyed by platform view id, to the [CompositionHitTestProxy]
  /// right after each of those platform views in [composition], inserting a
  /// proxy where there isn't one yet.
  ///
  /// When [indexMap] is provided, each inserted proxy maps to the first
  /// unclaimed matching [CompositionHitTestProxy] index in
  /// [_activeComposition], or `-1` if none exists. When [insertedViewIds] is
  /// provided, each platform view id that received a newly inserted proxy is
  /// appended to it.
  void _mergeHitTestProxyRects(
    Composition composition,
    Map<int, List<ui.Rect>> rects, {
    List<int>? indexMap,
    List<int>? insertedViewIds,
  }) {
    if (rects.isEmpty) {
      return;
    }
    final List<CompositionEntity> entities = composition.entities;
    for (var i = 0; i < entities.length; i++) {
      final CompositionEntity entity = entities[i];
      if (entity is! CompositionPlatformView) {
        continue;
      }
      final List<ui.Rect>? viewRects = rects[entity.viewId];
      if (viewRects == null) {
        continue;
      }
      final CompositionEntity? next = i + 1 < entities.length ? entities[i + 1] : null;
      if (next is CompositionHitTestProxy && next.viewId == entity.viewId) {
        entities[i + 1] = CompositionHitTestProxy(entity.viewId, <ui.Rect>[
          ...next.rects,
          ...viewRects,
        ]);
      } else {
        entities.insert(i + 1, CompositionHitTestProxy(entity.viewId, viewRects));
        if (indexMap != null) {
          // Reuse any unclaimed matching proxy slot from _activeComposition so
          // _updateDomForNewComposition treats an already-mounted proxy as
          // static instead of detaching and reinserting it via insertBefore.
          var previousIndex = -1;
          final List<CompositionEntity> activeEntities = _activeComposition.entities;
          for (var j = 0; j < activeEntities.length; j++) {
            final CompositionEntity activeEntity = activeEntities[j];
            if (activeEntity is CompositionHitTestProxy &&
                activeEntity.viewId == entity.viewId &&
                !indexMap.contains(j)) {
              previousIndex = j;
              break;
            }
          }
          indexMap.insert(i + 1, previousIndex);
        }
        insertedViewIds?.add(entity.viewId);
      }
      i++;
    }
  }

  /// Creates or updates `<flt-hit-test-proxy>` DOM elements for all
  /// [CompositionHitTestProxy] entities in [composition] whose platform view
  /// still has a [ViewClipChain], scaled to logical pixels using
  /// [devicePixelRatio].
  void _updateHitTestProxyElements(Composition composition, double devicePixelRatio) {
    // Proxies are only inserted while there are hit-test regions.
    if (_hitTestRegionGroups.isEmpty) {
      return;
    }
    for (final CompositionEntity entity in composition.entities) {
      if (entity is! CompositionHitTestProxy) {
        continue;
      }
      // Skip views that were disposed mid-frame (between raster and DOM commit)
      // so we don't allocate detached proxies.
      if (!_viewClipChains.containsKey(entity.viewId)) {
        continue;
      }
      final _HitTestProxy? proxy = _hitTestProxies[entity.viewId];
      if (proxy != null && proxy.devicePixelRatio == devicePixelRatio) {
        if (identical(proxy.rects, entity.rects)) {
          continue;
        }
        if (listEquals(proxy.rects, entity.rects)) {
          // Adopt the live rect list reference so subsequent unchanged frames
          // take the O(1) identity path and the prior list can be collected.
          _hitTestProxies[entity.viewId] = (
            element: proxy.element,
            rects: entity.rects,
            devicePixelRatio: devicePixelRatio,
          );
          continue;
        }
      }
      final DomElement element = proxy?.element ?? _hitTestProxyPool.acquireProxyElement();
      _hitTestProxyPool.updateProxyElement(
        element,
        entity.rects,
        devicePixelRatio,
        previousRects: proxy?.rects,
        previousDevicePixelRatio: proxy?.devicePixelRatio,
      );
      _hitTestProxies[entity.viewId] = (
        element: element,
        rects: entity.rects,
        devicePixelRatio: devicePixelRatio,
      );
    }
  }

  /// Removes the `<flt-hit-test-proxy>` element that follows the platform view
  /// with id [viewId] from the DOM and returns it and its child `<div>`s to
  /// [_hitTestProxyPool].
  void _removeHitTestProxy(int viewId) {
    final DomElement? element = _hitTestProxies.remove(viewId)?.element;
    if (element != null) {
      _hitTestProxyPool.releaseProxyElement(element);
    }
  }

  /// Prepares to composite [viewId].
  void compositeEmbeddedView(int viewId) {
    _compositionOrder.add(viewId);
    _context.sceneElements.add(PlatformViewSceneElement(viewId));
  }

  void _compositeWithParams(
    int platformViewId,
    EmbeddedViewParams params,
    double devicePixelRatio,
  ) {
    // If we haven't seen this viewId yet, cache it for clips/transforms.
    final ViewClipChain clipChain = _viewClipChains.putIfAbsent(platformViewId, () {
      return ViewClipChain(view: createPlatformViewSlot(platformViewId));
    });

    final DomElement slot = clipChain.slot;

    // See `apply()` in the PersistedPlatformView class for the HTML version
    // of this code.
    slot.style
      ..width = '${params.size.width}px'
      ..height = '${params.size.height}px'
      ..position = 'absolute';

    // Recompute the position in the DOM of the `slot` element...
    final int currentClippingCount = _countClips(params.mutators);
    final int previousClippingCount = clipChain.clipCount;
    if (currentClippingCount != previousClippingCount) {
      final DomElement oldPlatformViewRoot = clipChain.root;
      final DomElement newPlatformViewRoot = _reconstructClipViewsChain(
        currentClippingCount,
        slot,
        oldPlatformViewRoot,
      );
      // Store the updated root element, and clip count
      clipChain.updateClipChain(root: newPlatformViewRoot, clipCount: currentClippingCount);
    }

    // Apply mutators to the slot
    _applyMutators(params, slot, platformViewId, devicePixelRatio);
  }

  int _countClips(MutatorsStack mutators) {
    var clipCount = 0;
    for (final mutator in mutators) {
      if (mutator.isClipType) {
        clipCount++;
      }
    }
    return clipCount;
  }

  DomElement _reconstructClipViewsChain(
    int numClips,
    DomElement platformView,
    DomElement headClipView,
  ) {
    DomNode? headClipViewNextSibling;
    var headClipViewWasAttached = false;
    if (headClipView.parentNode != null) {
      headClipViewWasAttached = true;
      headClipViewNextSibling = headClipView.nextSibling;
      headClipView.remove();
    }
    var head = platformView;
    var clipIndex = 0;
    // Re-use as much existing clip views as needed.
    while (head != headClipView && clipIndex < numClips) {
      head = head.parent!;
      clipIndex++;
    }
    // If there weren't enough existing clip views, add more.
    while (clipIndex < numClips) {
      final DomElement clippingView = createDomElement('flt-clip');
      clippingView.append(head);
      head = clippingView;
      clipIndex++;
    }
    head.remove();

    // If the chain was previously attached, attach it to the same position.
    if (headClipViewWasAttached) {
      sceneHost.insertBefore(head, headClipViewNextSibling);
    }
    return head;
  }

  void _applyMutators(
    EmbeddedViewParams params,
    DomElement embeddedView,
    int viewId,
    double devicePixelRatio,
  ) {
    final MutatorsStack mutators = params.mutators;
    var head = embeddedView;
    var headTransform = params.offset == ui.Offset.zero
        ? Matrix4.identity()
        : Matrix4.translationValues(params.offset.dx, params.offset.dy, 0);
    var embeddedOpacity = 1.0;
    _resetAnchor(head);

    for (final mutator in mutators) {
      switch (mutator.type) {
        case MutatorType.transform:
          headTransform = mutator.matrix!.multiplied(headTransform);
          head.style.transform = float64ListToCssTransform(headTransform.storage);
        case MutatorType.clipRect:
        case MutatorType.clipRRect:
        case MutatorType.clipPath:
          final DomElement clipView = head.parent!;
          clipView.style.clip = '';
          clipView.style.clipPath = '';
          headTransform = Matrix4.identity();
          clipView.style.transform = '';
          // We need to set width and height for the clipView to cover the
          // bounds of the path since Safari seem to incorrectly intersect
          // the element bounding rect with the clip path.
          clipView.style.width = '100%';
          clipView.style.height = '100%';
          if (mutator.rect != null) {
            final ui.Rect rect = mutator.rect!;
            clipView.style.clipPath =
                'rect(${rect.top}px ${rect.right}px '
                '${rect.bottom}px ${rect.left}px)';
          } else if (mutator.rrect != null) {
            final ui.RRect rrect = mutator.rrect!;
            if (rrect.blRadius == rrect.brRadius &&
                rrect.blRadius == rrect.tlRadius &&
                rrect.blRadius == rrect.trRadius &&
                rrect.blRadiusX == rrect.blRadiusY) {
              clipView.style.clipPath =
                  'rect(${rrect.top}px ${rrect.right}px '
                  '${rrect.bottom}px ${rrect.left}px '
                  'round ${rrect.blRadiusX}px)';
            } else {
              final path = ui.Path() as EnginePath;
              path.addRRect(mutator.rrect!);
              clipView.style.clipPath = 'path("${path.backendPath.toSvgString()}")';
              path.collect();
            }
          } else if (mutator.path != null) {
            clipView.style.clipPath = 'path("${mutator.path!.backendPath.toSvgString()}")';
          }
          _resetAnchor(clipView);
          head = clipView;
        case MutatorType.opacity:
          embeddedOpacity *= mutator.alphaFloat;
      }
    }

    embeddedView.style.opacity = embeddedOpacity.toString();

    // Reverse scale based on screen scale.
    //
    // HTML elements use logical (CSS) pixels, but we have been using physical
    // pixels, so scale down the head element to match the logical resolution.
    final double inverseScale = 1 / devicePixelRatio;
    final scaleMatrix = Matrix4.diagonal3Values(inverseScale, inverseScale, 1);
    headTransform = scaleMatrix.multiplied(headTransform);
    head.style.transform = float64ListToCssTransform(headTransform.storage);
  }

  /// Sets the transform origin and anchors the element to the top-left corner.
  ///
  /// By default, the transform origin is the center of the element, but
  /// Flutter assumes the transform origin is the top-left point.
  ///
  /// Without an explicit left/top, a `position: absolute` element falls back
  /// to its static position, which is at the right edge of its containing
  /// block in RTL documents (`dir="rtl"`).
  void _resetAnchor(DomElement element) {
    element.style
      ..transformOrigin = '0 0 0'
      ..position = 'absolute'
      ..top = '0'
      ..left = '0';
  }

  /// Optimizes the scene to use the fewest possible canvases. This sets up
  /// the final paint pass to paint the pictures into the optimized canvases.
  void optimizeComposition() {
    Composition composition = createOptimizedComposition(
      _context.sceneElements,
      _currentCompositionParams,
    );
    composition = _modifyCompositionForMaxCanvases(composition);
    _context.optimizedComposition = composition;
    // Create new picture recorders for the optimized canvases and record
    // which pictures go in which canvas.
    final optimizedCanvasRecorders = <EnginePictureRecorder>[];
    final optimizedCanvases = <LayerCanvas>[];
    final pictureToOptimizedCanvasMap = <PictureLayer, LayerCanvas>{};
    for (final CompositionCanvas canvas in composition.canvases) {
      final pictureRecorder = EnginePictureRecorder();
      optimizedCanvasRecorders.add(pictureRecorder);
      final layerCanvas =
          ui.Canvas(pictureRecorder, ui.Offset.zero & _frameSize.toSize()) as LayerCanvas;
      optimizedCanvases.add(layerCanvas);
      for (final PictureLayer picture in canvas.pictures) {
        pictureToOptimizedCanvasMap[picture] = layerCanvas;
      }
    }
    _context.optimizedCanvasRecorders = optimizedCanvasRecorders;
    _context.optimizedCanvases = optimizedCanvases;
    _context.pictureToOptimizedCanvasMap = pictureToOptimizedCanvasMap;
  }

  /// Returns the canvas that this picture layer should draw into in the
  /// optimized scene.
  LayerCanvas getOptimizedCanvasFor(PictureLayer picture) {
    assert(_context.optimizedComposition != null);
    return _context.pictureToOptimizedCanvasMap![picture]!;
  }

  /// Rasterizes the frame before publishing its platform views and canvas order.
  ///
  /// The previous composition stays in place while rasterization is pending.
  /// If rasterization fails, newly leased canvases are released. When provided,
  /// [recorder] records the frame's raster timing.
  Future<void> submitFrame(FrameTimingRecorder? recorder) async {
    final EmbedderFrameContext frameContext = _context;
    final Composition composition = frameContext.optimizedComposition!;
    // Insert hit-test proxy entities before comparing compositions so proxy
    // additions/removals participate in canvas leasing and DOM diffing.
    _insertHitTestProxies(composition);
    // Lease new canvases without removing or reordering the visible composition.
    // Its DOM stays in place while asynchronous rasterization runs.
    List<int>? indexMap = composition.equalsForCompositing(_activeComposition)
        ? null
        : _getIndexMapFromPreviousComposition(_activeComposition, composition);
    final displayCanvases = <DisplayCanvas>[];
    List<DisplayCanvas>? allocatedCanvases;
    final picturesToRasterize = <ui.Picture>[];

    try {
      for (var i = 0; i < composition.entities.length; i++) {
        final CompositionEntity entity = composition.entities[i];
        if (entity is! CompositionCanvas) {
          continue;
        }
        final int previousIndex = indexMap == null ? i : indexMap[i];
        if (previousIndex == -1) {
          entity.displayCanvas = rasterizer.getOverlay();
          (allocatedCanvases ??= <DisplayCanvas>[]).add(entity.displayCanvas!);
        } else {
          entity.displayCanvas =
              (_activeComposition.entities[previousIndex] as CompositionCanvas).displayCanvas;
        }
        displayCanvases.add(entity.displayCanvas!);
      }
      for (final ui.PictureRecorder pictureRecorder in frameContext.optimizedCanvasRecorders!) {
        picturesToRasterize.add(pictureRecorder.endRecording());
      }
      await rasterizer.rasterize(displayCanvases, picturesToRasterize, recorder);
    } catch (_) {
      if (!rasterizer.isDisposed) {
        allocatedCanvases?.forEach(rasterizer.releaseOverlay);
      }
      _context = EmbedderFrameContext();
      _compositionOrder.clear();
      rethrow;
    } finally {
      for (final picture in picturesToRasterize) {
        picture.dispose();
      }
      frameContext.disposeRecorders();
    }
    if (rasterizer.isDisposed) {
      // The factory still owns both the active and newly allocated canvases.
      return;
    }

    // Publish platform-view parameters and DOM order after rasterization.
    // Snapshot the view's device pixel ratio once at commit time (skipped on
    // canvas-only frames to avoid per-frame JS interop reads) so platform view
    // slots and hit-test proxies are scaled consistently, and recomposite
    // active views whenever it changes even if their physical params match.
    final bool hasPlatformViews = _compositionOrder.isNotEmpty;
    final double devicePixelRatio = hasPlatformViews ? rasterizer.view.devicePixelRatio : 1.0;
    final bool devicePixelRatioChanged =
        hasPlatformViews &&
        (!_hasActiveDevicePixelRatio || _activeDevicePixelRatio != devicePixelRatio);
    final PlatformViewManager viewManager = PlatformViewManager.instance;
    Set<int>? invalidViewIds;
    for (final int viewId in _compositionOrder) {
      if (!viewManager.knowsViewId(viewId)) {
        (invalidViewIds ??= <int>{}).add(viewId);
        disposeView(viewId);
        continue;
      }
      rasterizer.view.dom.injectPlatformView(viewId);
      // Always consume any pending recomposite flag so it does not leak across
      // DPR-change frames, and skip views whose params were cleared by a
      // mid-frame disposeView() during rasterize() (pruned via missingViewIds).
      final bool needsRecomposite =
          _viewsToRecomposite.isNotEmpty && _viewsToRecomposite.remove(viewId);
      if (needsRecomposite || devicePixelRatioChanged) {
        final EmbeddedViewParams? params = _currentCompositionParams[viewId];
        if (params != null) {
          _compositeWithParams(viewId, params, devicePixelRatio);
        }
      }
      // Disposing a view can detach its root even when the composition order
      // stays the same. Keep the canvas indices and reconcile the DOM.
      if (indexMap == null && _viewClipChains[viewId]?.root.parentNode != sceneHost) {
        indexMap = List<int>.generate(composition.entities.length, (int index) => index);
      }
    }
    Set<int>? invisibleProxyViewIds;
    if (hasPlatformViews && _hitTestRegionGroups.isNotEmpty) {
      final List<CompositionEntity> entities = composition.entities;
      for (var i = 0; i < entities.length; i++) {
        final CompositionEntity entity = entities[i];
        if (entity is CompositionHitTestProxy) {
          // A view can still carry a proxy here if it was disposed and
          // recreated with `isVisible: false` while
          // `await rasterizer.rasterize(...)` ran (leaving `knowsViewId` true
          // so it is not in `invalidViewIds`). Prune only its proxy below so
          // the surviving invisible view stays mounted.
          if ((invalidViewIds == null || !invalidViewIds.contains(entity.viewId)) &&
              viewManager.isInvisible(entity.viewId)) {
            (invisibleProxyViewIds ??= <int>{}).add(entity.viewId);
          } else if (indexMap == null &&
              _hitTestProxies[entity.viewId]?.element.parentNode != sceneHost) {
            // A hit-test proxy element can be missing from sceneHost even when
            // the composition order stays the same (for example, if it was
            // detached outside the embedder). Keep the canvas indices and
            // reconcile the DOM.
            indexMap = List<int>.generate(entities.length, (int index) => index);
          }
        }
      }
    }
    if (invalidViewIds != null || invisibleProxyViewIds != null) {
      indexMap ??= List<int>.generate(composition.entities.length, (int index) => index);
      if (invisibleProxyViewIds != null) {
        _mergedHitTestRectsCache = null;
      }
      _prunePlatformViews(
        composition,
        removedViewIds: invalidViewIds,
        removedProxyOnlyViewIds: invisibleProxyViewIds,
        indexMap: indexMap,
        devicePixelRatio: devicePixelRatio,
        reason: invalidViewIds == null
            ? null
            : 'These views have not been created, or they have been deleted.',
      );

    }
    _updateHitTestProxyElements(composition, devicePixelRatio);
    if (indexMap == null) {
      // The new composition now owns the same canvases in the same DOM order.
      for (final CompositionEntity entity in _activeComposition.entities) {
        if (entity is CompositionCanvas) {
          entity.displayCanvas = null;
        }
      }
    } else {
      _updateDomForNewComposition(composition, indexMap, devicePixelRatio);
    }
    _activeComposition = composition;
    if (!listEquals(_compositionOrder, _activeCompositionOrder)) {
      final unusedViews = Set<int>.of(_activeCompositionOrder)..removeAll(_compositionOrder);
      unusedViews.forEach(disposeView);
      _activeCompositionOrder
        ..clear()
        ..addAll(_compositionOrder);
    }
    if (_activeCompositionOrder.isEmpty) {
      _hasActiveDevicePixelRatio = false;
      _activeDevicePixelRatio = 0.0;
    } else if (devicePixelRatioChanged) {
      _hasActiveDevicePixelRatio = true;
      _activeDevicePixelRatio = devicePixelRatio;
    }
    _compositionOrder.clear();
    _context = EmbedderFrameContext();

    if (debugOverlayOptimizationBounds) {
      await _drawDebugBounds();
    }
  }

  /// Removes platform views (and their proxies) in [removedViewIds], together
  /// with hit-test proxies only for views in [removedProxyOnlyViewIds], in a
  /// single paint-ordered pass over [composition] so re-merged rects stay in
  /// paint order.
  ///
  /// The rects of each removed hit-test proxy are merged into the hit-test
  /// proxy of the closest preceding surviving visible (`!isInvisible`) platform
  /// view, as that content is still painted above it, or dropped if no such
  /// view precedes it. When [removedViewIds] is provided, those ids are also
  /// removed from `_compositionOrder` and logged with [reason].
  ///
  /// When [indexMap] is provided, it is updated to stay in lockstep with
  /// [composition]. Otherwise, [composition] is already in the DOM, so
  /// surviving proxy elements are updated (and any newly inserted proxies are
  /// placed into [sceneHost] right after their platform view) scaled using
  /// [devicePixelRatio].
  void _prunePlatformViews(
    Composition composition, {
    Set<int>? removedViewIds,
    Set<int>? removedProxyOnlyViewIds,
    List<int>? indexMap,
    required double devicePixelRatio,
    String? reason,
  }) {
    assert(removedViewIds == null || reason != null);
    bool isRemovedPlatformView(int viewId) =>
        removedViewIds != null && removedViewIds.contains(viewId);
    bool isRemovedProxy(int viewId) =>
        isRemovedPlatformView(viewId) ||
        (removedProxyOnlyViewIds != null && removedProxyOnlyViewIds.contains(viewId));
    bool shouldRemove(CompositionEntity entity) => switch (entity) {
      CompositionPlatformView(:final int viewId) => isRemovedPlatformView(viewId),
      CompositionHitTestProxy(:final int viewId) => isRemovedProxy(viewId),
      CompositionCanvas() => false,
    };

    final PlatformViewManager viewManager = PlatformViewManager.instance;
    final remergedRects = <int, List<ui.Rect>>{};
    int? precedingViewId;
    for (final CompositionEntity entity in composition.entities) {
      if (entity is CompositionPlatformView &&
          !isRemovedProxy(entity.viewId) &&
          !viewManager.isInvisible(entity.viewId)) {
        precedingViewId = entity.viewId;
      } else if (entity is CompositionHitTestProxy &&
          isRemovedProxy(entity.viewId) &&
          precedingViewId != null) {
        (remergedRects[precedingViewId] ??= <ui.Rect>[]).addAll(entity.rects);
      }
    }

    if (indexMap != null) {
      // Preserve the indices of canvases leased before rasterization.
      for (int i = composition.entities.length - 1; i >= 0; i--) {
        if (shouldRemove(composition.entities[i])) {
          indexMap.removeAt(i);
        }
      }
    }
    composition.entities.removeWhere(shouldRemove);
    removedViewIds?.forEach(_removeHitTestProxy);
    removedProxyOnlyViewIds?.forEach(_removeHitTestProxy);
    final List<int>? insertedViewIds = indexMap == null && remergedRects.isNotEmpty
        ? <int>[]
        : null;
    _mergeHitTestProxyRects(
      composition,
      remergedRects,
      indexMap: indexMap,
      insertedViewIds: insertedViewIds,
    );
    if (insertedViewIds != null) {
      _updateHitTestProxyElements(composition, devicePixelRatio);
      for (final int viewId in insertedViewIds) {
        final DomElement? root = _viewClipChains[viewId]?.root;
        final DomElement? element = _hitTestProxies[viewId]?.element;
        if (root != null && element != null && root.parentNode == sceneHost) {
          sceneHost.insertBefore(element, root.nextSibling);
        }
      }
    }
    if (removedViewIds != null) {
      _compositionOrder.removeWhere(removedViewIds.contains);
      printWarning('Cannot render platform views: ${removedViewIds.join(', ')}. $reason');
    }
  }

  Future<void> _drawDebugBounds() async {
    debugBoundsCanvas ??= rasterizer.getOverlay();
    final boundsRecorder = ui.PictureRecorder();
    final boundsCanvas = ui.Canvas(boundsRecorder, ui.Offset.zero & _frameSize.toSize());
    final platformViewBoundsPaint = ui.Paint()..color = const ui.Color.fromARGB(100, 0, 255, 0);
    final pictureBoundsPaint = ui.Paint()..color = const ui.Color.fromARGB(100, 0, 0, 255);
    for (final CompositionEntity entity in _activeComposition.entities) {
      if (entity is CompositionPlatformView) {
        if (entity.debugComputedBounds != null) {
          boundsCanvas.drawRect(entity.debugComputedBounds!, platformViewBoundsPaint);
        }
      } else if (entity is CompositionCanvas) {
        for (final PictureLayer picture in entity.pictures) {
          boundsCanvas.drawRect(picture.sceneBounds!, pictureBoundsPaint);
        }
      }
    }
    final ui.Picture boundsPicture = boundsRecorder.endRecording();
    try {
      await rasterizer.rasterize(
        <DisplayCanvas>[debugBoundsCanvas!],
        <ui.Picture>[boundsPicture],
        null,
      );
    } finally {
      boundsPicture.dispose();
    }
    if (!rasterizer.isDisposed) {
      sceneHost.append(debugBoundsCanvas!.hostElement);
    }
  }

  void disposeView(int viewId) {
    final ViewClipChain? clipChain = _viewClipChains.remove(viewId);
    clipChain?.root.remove();
    _removeHitTestProxy(viewId);
    // More cleanup
    _currentCompositionParams.remove(viewId);
    _viewsToRecomposite.remove(viewId);
  }

  /// Modify the given composition by removing canvases until the number of
  /// canvases is less than or equal to the maximum number of canvases.
  Composition _modifyCompositionForMaxCanvases(Composition composition) {
    final result = Composition();
    final int numCanvases = composition.canvases.length;
    if (numCanvases <= maximumCanvases) {
      return composition;
    }
    int numCanvasesToDelete = numCanvases - maximumCanvases;
    final picturesForLastCanvas = <PictureLayer>[];
    final modifiedEntities = List<CompositionEntity>.from(composition.entities);
    var sawLastCanvas = false;
    for (int i = composition.entities.length - 1; i >= 0; i--) {
      final CompositionEntity entity = modifiedEntities[i];
      if (entity is CompositionCanvas) {
        if (!sawLastCanvas) {
          sawLastCanvas = true;
          continue;
        }
        modifiedEntities.removeAt(i);
        picturesForLastCanvas.insertAll(0, entity.pictures);
        numCanvasesToDelete--;
        if (numCanvasesToDelete == 0) {
          break;
        }
      }
    }

    // Add all the pictures from the deleted canvases to the second-to-last
    // canvas (or the last canvas if there is only one).
    sawLastCanvas = (maximumCanvases == 1);
    for (int i = modifiedEntities.length - 1; i > 0; i--) {
      final CompositionEntity entity = modifiedEntities[i];
      if (entity is CompositionCanvas) {
        if (sawLastCanvas) {
          entity.pictures.addAll(picturesForLastCanvas);
          break;
        }
        sawLastCanvas = true;
      }
    }

    result.entities.addAll(modifiedEntities);
    return result;
  }

  void _updateDomForNewComposition(
    Composition composition,
    List<int> indexMap,
    double devicePixelRatio,
  ) {
    // A canvas needs to be stacked as an overlay (and thus styled with
    // `position: absolute`) whenever it shares the composition with a
    // platform view, since the platform view's DOM element sits between
    // canvases in the stacking order. It also needs overlay positioning
    // whenever there's more than one canvas, even without platform views,
    // since multiple canvases need to occupy the same area without
    // affecting each other's layout. A single canvas with no platform
    // views can use normal positioning, which is cheaper for the browser
    // to scroll.
    final bool hasPlatformViews = composition.entities.any(
      (CompositionEntity entity) => entity is CompositionPlatformView,
    );
    final bool needsOverlayPositioning = hasPlatformViews || composition.canvases.length > 1;
    final List<int> existingIndexMap = indexMap.where((int index) => index != -1).toList();

    final List<int> staticElements = longestIncreasingSubsequence(existingIndexMap);
    // Convert longest increasing subsequence from subsequence of indices of
    // `existingIndexMap` to a subsequence of indices in previous composition.
    for (var i = 0; i < staticElements.length; i++) {
      staticElements[i] = existingIndexMap[staticElements[i]];
    }

    // Populated lazily when an active hit-test proxy leaves the composition so
    // non-proxy composition updates stay zero-allocation. A hit-test proxy
    // inserted after the index map was computed reuses the element of the
    // previous proxy that follows the same platform view.
    Set<int>? proxyViewIds;

    // Remove elements which are in the active composition, but not in the new
    // composition.
    for (var i = 0; i < _activeComposition.entities.length; i++) {
      if (indexMap.contains(i)) {
        continue;
      }
      final CompositionEntity entity = _activeComposition.entities[i];
      if (entity is CompositionPlatformView) {
        disposeView(entity.viewId);
      } else if (entity is CompositionCanvas) {
        assert(
          entity.displayCanvas != null,
          'CompositionCanvas in previous composition was '
          'not assigned a DisplayCanvas',
        );
        rasterizer.releaseOverlay(entity.displayCanvas!);
        entity.displayCanvas = null;
      } else if (entity is CompositionHitTestProxy) {
        proxyViewIds ??= <int>{
          for (final CompositionEntity nextEntity in composition.entities)
            if (nextEntity is CompositionHitTestProxy) nextEntity.viewId,
        };
        if (!proxyViewIds.contains(entity.viewId)) {
          // Remove directly via _removeHitTestProxy rather than _getElement,
          // since disposeView may have already cleared _viewClipChains.
          _removeHitTestProxy(entity.viewId);
        }
      }
    }

    // Clear the previous composition's reference if this display canvas was
    // reused, then apply the positioning for the new composition.
    void handoffDisplayCanvas(CompositionCanvas canvas, int index) {
      if (indexMap[index] != -1) {
        final CompositionEntity previousEntity = _activeComposition.entities[indexMap[index]];
        assert(previousEntity is CompositionCanvas && previousEntity.displayCanvas != null);
        (previousEntity as CompositionCanvas).displayCanvas = null;
      }
      canvas.displayCanvas!.setIsOverlay(needsOverlayPositioning);
    }

    // Platform views which were disposed while they were still being
    // composited. They are left out of the DOM.
    final missingViewIds = <int>{};

    void placeEntity(int index, {DomElement? before}) {
      final CompositionEntity entity = composition.entities[index];
      if (entity is CompositionCanvas) {
        handoffDisplayCanvas(entity, index);
      }
      final DomElement? element = _getElement(entity);
      if (element != null) {
        // Passing null appends the element to the scene.
        sceneHost.insertBefore(element, before);
      } else if (entity is CompositionPlatformView) {
        missingViewIds.add(entity.viewId);
      }
    }

    // Insert moving elements before the next static element in the scene.
    var nextCompositionIndex = 0;
    for (final previousIndex in staticElements) {
      final DomElement? staticDomElement = _getElement(_activeComposition.entities[previousIndex]);
      if (staticDomElement == null || staticDomElement.parentNode != sceneHost) {
        continue;
      }
      while (indexMap[nextCompositionIndex] != previousIndex) {
        placeEntity(nextCompositionIndex, before: staticDomElement);
        nextCompositionIndex++;
      }
      final CompositionEntity staticEntity = composition.entities[nextCompositionIndex];
      if (staticEntity is CompositionCanvas) {
        handoffDisplayCanvas(staticEntity, nextCompositionIndex);
      }
      nextCompositionIndex++;
    }

    while (nextCompositionIndex < composition.entities.length) {
      placeEntity(nextCompositionIndex);
      nextCompositionIndex++;
    }

    if (missingViewIds.isNotEmpty) {
      _prunePlatformViews(
        composition,
        removedViewIds: missingViewIds,
        devicePixelRatio: devicePixelRatio,
        reason: 'These views were disposed while they were being composited.',
      );
    }
  }

  /// Returns the DOM element for [entity], or null if the platform view no
  /// longer has a clip chain because it was disposed.
  DomElement? _getElement(CompositionEntity entity) {
    return switch (entity) {
      CompositionCanvas() => entity.displayCanvas!.hostElement,
      CompositionPlatformView() => _viewClipChains[entity.viewId]?.root,
      CompositionHitTestProxy() =>
        _viewClipChains.containsKey(entity.viewId) ? _hitTestProxies[entity.viewId]?.element : null,
    };
  }

  /// Returns a [List] of ints mapping elements from the [next] composition to
  /// elements of the [previous] composition. If there is no matching element in
  /// the previous composition, then the index map for that element is `-1`.
  List<int> _getIndexMapFromPreviousComposition(Composition previous, Composition next) {
    assert(
      !previous.equalsForCompositing(next),
      'Should not be in this method if the Compositions are equal',
    );
    final result = <int>[];
    var index = 0;

    final int maxUnchangedLength = math.min(previous.entities.length, next.entities.length);

    // A canvas in the previous composition can only be used once in the next
    // composition. So if it is matched with one in the next composition, mark
    // it here so it is only matched once.
    final alreadyClaimedCanvases = <int>{};

    // Add the unchanged elements from the beginning of the list.
    while (index < maxUnchangedLength &&
        previous.entities[index].equalsForCompositing(next.entities[index])) {
      result.add(index);
      if (previous.entities[index] is CompositionCanvas) {
        alreadyClaimedCanvases.add(index);
      }
      index += 1;
    }

    while (index < next.entities.length) {
      var foundForIndex = false;
      for (var oldIndex = 0; oldIndex < previous.entities.length; oldIndex += 1) {
        if (previous.entities[oldIndex].equalsForCompositing(next.entities[index]) &&
            !alreadyClaimedCanvases.contains(oldIndex)) {
          result.add(oldIndex);
          if (previous.entities[oldIndex] is CompositionCanvas) {
            alreadyClaimedCanvases.add(oldIndex);
          }
          foundForIndex = true;
          break;
        }
      }
      if (!foundForIndex) {
        result.add(-1);
      }
      index += 1;
    }

    assert(result.length == next.entities.length);
    return result;
  }

  static void removeElement(DomElement element) {
    element.remove();
  }

  /// Detaches the current composition immediately. The rasterizer owns the
  /// display canvases and releases them once the pending frame completes.
  void dispose() {
    // Detach proxy roots directly before disposing views so child <div>s are
    // not recycled into a pool that is immediately cleared.
    for (final _HitTestProxy proxy in _hitTestProxies.values) {
      proxy.element.remove();
    }
    _hitTestProxies.clear();
    _hitTestProxyPool.clear();
    _clearHitTestRegions();
    _viewClipChains.keys.toList().forEach(disposeView);
    _context.disposeRecorders();
    _context = EmbedderFrameContext();
    _currentCompositionParams.clear();
    _viewClipChains.clear();
    _viewsToRecomposite.clear();
    _activeCompositionOrder.clear();
    _hasActiveDevicePixelRatio = false;
    _activeDevicePixelRatio = 0.0;
    _compositionOrder.clear();
    for (final CompositionCanvas canvas in _activeComposition.canvases) {
      canvas.displayCanvas?.hostElement.remove();
    }
    _activeComposition = Composition();
    debugBoundsCanvas?.hostElement.remove();
    debugBoundsCanvas = null;
  }

  /// Clears the state. Used in tests.
  void debugClear() {
    dispose();
    rasterizer.removeOverlaysFromDom();
    rasterizer.releaseOverlays();
  }
}

/// Represents a Clip Chain (for a view).
///
/// Objects of this class contain:
/// * The root view in the stack of mutator elements for the view id.
/// * The slot view in the stack (the actual contents of the platform view).
/// * The number of clipping elements used last time the view was composited.
class ViewClipChain {
  ViewClipChain({required DomElement view}) : _root = view, _slot = view;

  DomElement _root;
  final DomElement _slot;
  int _clipCount = -1;

  DomElement get root => _root;
  DomElement get slot => _slot;
  int get clipCount => _clipCount;

  void updateClipChain({required DomElement root, required int clipCount}) {
    _root = root;
    _clipCount = clipCount;
  }
}

/// The parameters passed to the platform view embedder.
class EmbeddedViewParams {
  EmbeddedViewParams(this.offset, this.size, MutatorsStack mutators)
    : mutators = MutatorsStack._copy(mutators);

  final ui.Offset offset;
  final ui.Size size;
  final MutatorsStack mutators;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is EmbeddedViewParams &&
        other.offset == offset &&
        other.size == size &&
        other.mutators == mutators;
  }

  @override
  int get hashCode => Object.hash(offset, size, mutators);
}

enum MutatorType { clipRect, clipRRect, clipPath, transform, opacity }

/// Stores mutation information like clipping or transform.
class Mutator {
  const Mutator.clipRect(ui.Rect rect) : this._(MutatorType.clipRect, rect, null, null, null, null);
  const Mutator.clipRRect(ui.RRect rrect)
    : this._(MutatorType.clipRRect, null, rrect, null, null, null);
  const Mutator.clipPath(EnginePath path)
    : this._(MutatorType.clipPath, null, null, path, null, null);
  const Mutator.transform(Matrix4 matrix)
    : this._(MutatorType.transform, null, null, null, matrix, null);
  const Mutator.opacity(int alpha) : this._(MutatorType.opacity, null, null, null, null, alpha);

  const Mutator._(this.type, this.rect, this.rrect, this.path, this.matrix, this.alpha);

  final MutatorType type;
  final ui.Rect? rect;
  final ui.RRect? rrect;
  final EnginePath? path;
  final Matrix4? matrix;
  final int? alpha;

  bool get isClipType =>
      type == MutatorType.clipRect || type == MutatorType.clipRRect || type == MutatorType.clipPath;

  double get alphaFloat => alpha! / 255.0;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! Mutator) {
      return false;
    }

    final Mutator typedOther = other;
    if (type != typedOther.type) {
      return false;
    }

    return switch (type) {
      MutatorType.clipRect => rect == typedOther.rect,
      MutatorType.clipRRect => rrect == typedOther.rrect,
      MutatorType.clipPath => path == typedOther.path,
      MutatorType.transform => matrix == typedOther.matrix,
      MutatorType.opacity => alpha == typedOther.alpha,
    };
  }

  @override
  int get hashCode => Object.hash(type, rect, rrect, path, matrix, alpha);
}

/// A stack of mutators that can be applied to an embedded view.
class MutatorsStack extends Iterable<Mutator> {
  MutatorsStack() : _mutators = <Mutator>[];

  MutatorsStack._copy(MutatorsStack original) : _mutators = List<Mutator>.from(original._mutators);

  final List<Mutator> _mutators;

  void pushClipRect(ui.Rect rect) {
    _mutators.add(Mutator.clipRect(rect));
  }

  void pushClipRRect(ui.RRect rrect) {
    _mutators.add(Mutator.clipRRect(rrect));
  }

  void pushClipRSuperellipse(ui.RSuperellipse rsuperellipse) {
    // RSuperellipse ops in PlatformView are approximated by RRect because they
    // are expensive.
    pushClipRRect(rsuperellipse.toApproximateRRect());
  }

  void pushClipPath(EnginePath path) {
    _mutators.add(Mutator.clipPath(path));
  }

  void pushTransform(Matrix4 matrix) {
    _mutators.add(Mutator.transform(matrix));
  }

  void pushOpacity(int alpha) {
    _mutators.add(Mutator.opacity(alpha));
  }

  void pop() {
    _mutators.removeLast();
  }

  @override
  bool operator ==(Object other) {
    if (identical(other, this)) {
      return true;
    }
    return other is MutatorsStack && listEquals<Mutator>(other._mutators, _mutators);
  }

  @override
  int get hashCode => Object.hashAll(_mutators);

  @override
  Iterator<Mutator> get iterator => _mutators.reversed.iterator;

  /// Iterate over the mutators in reverse.
  Iterable<Mutator> get reversed => _mutators;
}

sealed class SceneElement {}

class PictureSceneElement extends SceneElement {
  PictureSceneElement(this.picture);

  final PictureLayer picture;
}

class PlatformViewSceneElement extends SceneElement {
  PlatformViewSceneElement(this.viewId);

  final int viewId;
}

/// The state for the current frame.
class EmbedderFrameContext {
  /// Picture recorders which were created to measure the final bounds of the
  /// picture in the scene.
  final Map<PictureLayer, EnginePictureRecorder> measuringPictureRecorders =
      <PictureLayer, EnginePictureRecorder>{};

  /// List of picture recorders and platform view ids in the order they were
  /// painted.
  final List<SceneElement> sceneElements = <SceneElement>[];

  /// The optimized composition for this frame. This is set by calling
  /// [optimizeComposition].
  Composition? optimizedComposition;

  /// The picture recorders for the optimized composition. This is set by
  /// calling [optimizeComposition].
  List<EnginePictureRecorder>? optimizedCanvasRecorders;

  /// The Canvases which will be drawn into in the optimized composition. This
  /// is set by calling [optimizeComposition].
  List<LayerCanvas>? optimizedCanvases;

  /// A map from the original PictureLayer to the Canvas it should be drawn
  /// into in the optimized composition. This is set by calling
  /// [optimizeComposition].
  Map<PictureLayer, LayerCanvas>? pictureToOptimizedCanvasMap;

  /// Ends recordings left open when preparation or canvas allocation is interrupted.
  void disposeRecorders() {
    optimizedCanvasRecorders?.forEach(_disposeRecording);
    measuringPictureRecorders.values.forEach(_disposeRecording);
  }

  static void _disposeRecording(ui.PictureRecorder recorder) {
    if (recorder.isRecording) {
      recorder.endRecording().dispose();
    }
  }
}
