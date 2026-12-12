// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:ui/ui.dart' as ui;

import '../dom.dart';

/// The rects of Flutter content that is hit tested above the platform view
/// with id `viewId`, in physical pixels.
typedef HitTestProxyGroup = ({int viewId, List<ui.Rect> rects});

/// Decodes the hit-test regions attached to a `LayerScene` via
/// `setSceneHitTestRegions`.
///
/// The [regions] are encoded as a flat, paint-ordered list of groups,
/// `[platformViewId, n, (left, top, right, bottom) × n, …]`, in physical
/// pixels.
List<HitTestProxyGroup> decodeHitTestRegions(Float64List regions) {
  final groups = <HitTestProxyGroup>[];
  var index = 0;
  while (index + 2 <= regions.length) {
    final double rawViewId = regions[index];
    final double rawCount = regions[index + 1];
    if (!rawViewId.isFinite || !rawCount.isFinite) {
      assert(false, 'Malformed hit-test regions: $regions');
      break;
    }
    final int viewId = rawViewId.toInt();
    final int count = rawCount.toInt();
    index += 2;
    final int remainingRects = (regions.length - index) ~/ 4;
    assert(count >= 0 && count <= remainingRects, 'Malformed hit-test regions: $regions');
    if (count < 0 || count > remainingRects) {
      break;
    }
    final rects = <ui.Rect>[
      for (var i = 0; i < count; i++, index += 4)
        ui.Rect.fromLTRB(
          regions[index],
          regions[index + 1],
          regions[index + 2],
          regions[index + 3],
        ),
    ];
    groups.add((viewId: viewId, rects: rects));
  }
  assert(index == regions.length, 'Malformed hit-test regions: $regions');
  return groups;
}

const int _kMaxProxyElementPoolSize = 16;
const int _kMaxRectElementPoolSize = 128;

/// Per-view pool of detached `<flt-hit-test-proxy>` containers and child
/// `<div>` elements reused across frames by `PlatformViewEmbedder`.
///
/// Pool sizes are capped so a transient burst of hit-testable overlays does not
/// pin detached DOM nodes indefinitely.
class HitTestProxyPool {
  final List<DomElement> _proxyElements = <DomElement>[];
  final List<DomElement> _rectElements = <DomElement>[];

  /// Returns an empty `<flt-hit-test-proxy>` element, reusing a pooled element
  /// if available.
  ///
  /// Like platform views, the element is anchored to the top-left corner of the
  /// scene and scales its children from its top-left corner, so that they can
  /// be positioned in physical pixels. The element doesn't receive pointer
  /// events itself. Its children, added by [updateProxyElement], receive
  /// pointer events in place of the platform views painted below them. The
  /// events then bubble up to the Flutter view, which forwards them to the
  /// framework.
  ///
  /// Pooled elements retain the `style.transform` from their prior use; callers
  /// must pass `previousDevicePixelRatio: null` (or omit it) on the first
  /// [updateProxyElement] call after acquiring an element.
  DomElement acquireProxyElement() {
    if (_proxyElements.isNotEmpty) {
      return _proxyElements.removeLast();
    }
    final DomElement element = createDomElement('flt-hit-test-proxy');
    // Without an explicit left/top, WebKit places an absolutely positioned
    // element at its static position, after the preceding siblings. The origin
    // is explicit so children keep scaling from the top-left corner even if the
    // element is ever given a size.
    element.style
      ..position = 'absolute'
      ..left = '0'
      ..top = '0'
      ..transformOrigin = '0 0 0'
      ..pointerEvents = 'none';
    return element;
  }

  /// Detaches any child rect elements of [element] and returns both the
  /// children and [element] to this pool for reuse, up to the pool caps.
  void releaseProxyElement(DomElement element) {
    for (
      DomElement? child = element.lastElementChild;
      child != null;
      child = element.lastElementChild
    ) {
      child.remove();
      if (_rectElements.length < _kMaxRectElementPoolSize) {
        _rectElements.add(child);
      }
    }
    if (_proxyElements.length < _kMaxProxyElementPoolSize) {
      _proxyElements.add(element);
    }
  }

  /// Clears all pooled `<flt-hit-test-proxy>` and child `<div>` elements.
  void clear() {
    _proxyElements.clear();
    _rectElements.clear();
  }

  DomElement _acquireRectElement() {
    if (_rectElements.isNotEmpty) {
      return _rectElements.removeLast();
    }
    final DomElement rectElement = createDomHTMLDivElement();
    rectElement.style
      ..position = 'absolute'
      ..pointerEvents = 'auto';
    return rectElement;
  }

  /// Updates the children of a `<flt-hit-test-proxy>` [element] in-place with
  /// one child element per rect in [rects], reusing existing and pooled `<div>`
  /// elements.
  ///
  /// The children are positioned using the [rects], in physical pixels, and
  /// [element] scales them down to CSS pixels using [devicePixelRatio].
  ///
  /// Writing `element.style.transform` is skipped when
  /// [previousDevicePixelRatio] equals [devicePixelRatio]. Callers must pass
  /// `null` (or omit it) for newly created or pooled elements returned by
  /// [acquireProxyElement].
  ///
  /// If [previousRects] describes what the existing children of [element] were
  /// last built with, children whose rect is unchanged are left untouched.
  /// Comparing the numbers avoids reading the styles back from the browser,
  /// which serializes them differently from Dart (for example, `10px` rather
  /// than `10.0px`).
  void updateProxyElement(
    DomElement element,
    List<ui.Rect> rects,
    double devicePixelRatio, {
    List<ui.Rect>? previousRects,
    double? previousDevicePixelRatio,
  }) {
    if (previousDevicePixelRatio != devicePixelRatio) {
      element.style.transform = 'scale(${1 / devicePixelRatio})';
    }
    DomElement? currentChild = element.firstElementChild;
    for (var i = 0; i < rects.length; i++) {
      final ui.Rect rect = rects[i];
      final shouldAppend = currentChild == null;
      final DomElement rectElement;
      if (currentChild != null) {
        rectElement = currentChild;
        currentChild = currentChild.nextElementSibling;
        if (previousRects != null && i < previousRects.length && previousRects[i] == rect) {
          continue;
        }
      } else {
        rectElement = _acquireRectElement();
      }
      rectElement.style
        ..left = '${rect.left}px'
        ..top = '${rect.top}px'
        ..width = '${rect.width}px'
        ..height = '${rect.height}px';
      if (shouldAppend) {
        element.append(rectElement);
      }
    }
    while (currentChild != null) {
      final DomElement? next = currentChild.nextElementSibling;
      currentChild.remove();
      if (_rectElements.length < _kMaxRectElementPoolSize) {
        _rectElements.add(currentChild);
      }
      currentChild = next;
    }
  }
}
