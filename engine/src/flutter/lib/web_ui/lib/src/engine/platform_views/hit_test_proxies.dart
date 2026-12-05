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

/// Creates an empty `<flt-hit-test-proxy>` element.
///
/// Like platform views, the element is anchored to the top-left corner of the
/// scene and scales its children from its top-left corner, so that they can be
/// positioned in physical pixels. The element doesn't receive pointer events
/// itself. Its children, added by [updateHitTestProxyElement], receive pointer
/// events in place of the platform views painted below them. The events then
/// bubble up to the Flutter view, which forwards them to the framework.
DomElement createHitTestProxyElement() {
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

/// Replaces the children of a `<flt-hit-test-proxy>` [element] with one child
/// element per rect in [rects].
///
/// The children are positioned using the [rects], in physical pixels, and
/// [element] scales them down to CSS pixels using [devicePixelRatio].
void updateHitTestProxyElement(DomElement element, List<ui.Rect> rects, double devicePixelRatio) {
  element.style.transform = 'scale(${1 / devicePixelRatio})';
  element.clearChildren();
  for (final rect in rects) {
    final DomElement rectElement = createDomHTMLDivElement();
    rectElement.style
      ..position = 'absolute'
      ..pointerEvents = 'auto'
      ..left = '${rect.left}px'
      ..top = '${rect.top}px'
      ..width = '${rect.width}px'
      ..height = '${rect.height}px';
    element.append(rectElement);
  }
}
