// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:ui' as ui;
import 'dart:ui_web' as ui_web;

import 'package:flutter/foundation.dart';

/// Attaches [regions] to [scene] so the web engine pairs them atomically with
/// [scene] when it renders.
///
/// Passing `null` clears any regions previously attached to [scene].
@internal
void attachHitTestRegionsToScene(ui.Scene scene, Float64List? regions) {
  ui_web.setSceneHitTestRegions(scene, regions);
}

/// Returns whether the web platform view with [viewId] was registered with
/// `isVisible: false`.
@internal
bool isInvisiblePlatformView(int viewId) {
  return ui_web.isPlatformViewInvisible(viewId);
}
