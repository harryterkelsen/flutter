// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

/// No-op on non-web platforms where hit-test regions are not attached to
/// scenes.
@internal
void attachHitTestRegionsToScene(ui.Scene scene, Float64List? regions) {}

/// Always returns `false` because non-web platforms do not register invisible
/// web platform views.
@internal
bool isInvisiblePlatformView(int viewId) => false;
