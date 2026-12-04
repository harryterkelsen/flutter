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

final List<DomElement> _proxyElementPool = <DomElement>[];
final List<DomElement> _rectElementPool = <DomElement>[];

/// Creates an empty `<flt-hit-test-proxy>` element, reusing a pooled element if
/// available.
///
/// Like platform views, the element is anchored to the top-left corner of the
/// scene and scales its children from its top-left corner, so that they can be
/// positioned in physical pixels. The element doesn't receive pointer events
/// itself. Its children, added by [updateHitTestProxyElement], receive pointer
/// events in place of the platform views painted below them. The events then
/// bubble up to the Flutter view, which forwards them to the framework.
DomElement createHitTestProxyElement() {
  if (_proxyElementPool.isNotEmpty) {
    return _proxyElementPool.removeLast();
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

/// Detaches any child rect elements of [element] and returns both the children
/// and [element] to the hit-test proxy pools for reuse.
void releaseHitTestProxyElement(DomElement element) {
  while (element.lastElementChild != null) {
    final DomElement child = element.lastElementChild!;
    child.remove();
    _rectElementPool.add(child);
  }
  _proxyElementPool.add(element);
}

/// Clears the pooled `<flt-hit-test-proxy>` and child `<div>` elements.
void clearHitTestProxyPool() {
  _proxyElementPool.clear();
  _rectElementPool.clear();
}

DomElement _createOrTakeRectElement() {
  if (_rectElementPool.isNotEmpty) {
    return _rectElementPool.removeLast();
  }
  final DomElement rectElement = createDomHTMLDivElement();
  rectElement.style
    ..position = 'absolute'
    ..pointerEvents = 'auto';
  return rectElement;
}

/// Updates the children of a `<flt-hit-test-proxy>` [element] in-place with one
/// child element per rect in [rects], reusing existing and pooled `<div>`
/// elements.
///
/// The children are positioned using the [rects], in physical pixels, and
/// [element] scales them down to CSS pixels using [devicePixelRatio].
///
/// If [previousRects] describes what the existing children of [element] were
/// last built with, children whose rect is unchanged are left untouched.
/// Comparing the numbers avoids reading the styles back from the browser, which
/// serializes them differently from Dart (for example, `10px` rather than
/// `10.0px`).
void updateHitTestProxyElement(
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
    final DomElement rectElement;
    if (currentChild != null) {
      rectElement = currentChild;
      currentChild = currentChild.nextElementSibling;
      if (previousRects != null && i < previousRects.length && previousRects[i] == rect) {
        continue;
      }
    } else {
      rectElement = _createOrTakeRectElement();
      element.append(rectElement);
    }
    rectElement.style
      ..left = '${rect.left}px'
      ..top = '${rect.top}px'
      ..width = '${rect.width}px'
      ..height = '${rect.height}px';
  }
  while (currentChild != null) {
    final DomElement? next = currentChild.nextElementSibling;
    currentChild.remove();
    _rectElementPool.add(currentChild);
    currentChild = next;
  }
}
