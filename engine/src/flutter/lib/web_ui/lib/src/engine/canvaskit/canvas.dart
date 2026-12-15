// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;

/// Memoized value for ClipOp.Intersect, so we don't have to hit JS-interop
/// every time we need it.
final SkClipOp _clipOpIntersect = canvasKit.ClipOp.Intersect;

/// Reusable scratch buffers for [CkCanvas] JS-interop calls.
///
/// Rects, rounded rects and matrices are written into plain persistent JS
/// typed arrays, because CanvasKit copies fixed-size arguments into its own
/// pre-allocated WASM scratch slots without calling `_malloc`.
///
/// Only the points buffer uses `CanvasKit.Malloc`, because `Canvas.drawPoints`
/// otherwise mallocs and frees a WASM copy of a plain array on every call.
class _CkCanvasScratchBuffers {
  _CkCanvasScratchBuffers() {
    // The CanvasKit module outlives a hot restart while Dart statics are
    // reset, so the WASM allocation behind `_points` would leak if it was not
    // freed here.
    assert(() {
      registerHotRestartListener(resetPoints);
      return true;
    }());
  }

  static const int _kInitialPointsFloats = 256;
  static const int _kMaxPointsFloats = 8192;

  // A call that takes two rects or two rounded rects writes each of them into
  // its own buffer.
  final JSFloat32Array _rect1 = JSFloat32Array.withLength(4);
  final JSFloat32Array _rect2 = JSFloat32Array.withLength(4);
  final JSFloat32Array _rrect1 = JSFloat32Array.withLength(12);
  final JSFloat32Array _rrect2 = JSFloat32Array.withLength(12);
  final JSFloat32Array _matrix = JSFloat32Array.withLength(16);

  // The nine-slice center of `drawImageNine`.
  final JSInt32Array _iRect = JSInt32Array.withLength(4);

  // The array that `getDeviceClipBounds` writes its result into, instead of
  // allocating a new `Int32Array` per call.
  final JSInt32Array _deviceClipBounds = JSInt32Array.withLength(4);

  // Dart views of the arrays above, created once so that reading and writing
  // their elements does not go through `toDart` on every call.
  late final Float32List _rect1View = _rect1.toDart;
  late final Float32List _rect2View = _rect2.toDart;
  late final Float32List _rrect1View = _rrect1.toDart;
  late final Float32List _rrect2View = _rrect2.toDart;
  late final Float32List _matrixView = _matrix.toDart;
  late final Int32List _iRectView = _iRect.toDart;
  late final Int32List _deviceClipBoundsView = _deviceClipBounds.toDart;

  SkFloat32List? _points;
  int _pointsCapacity = 0;

  void _writeRect(Float32List view, ui.Rect r) {
    view[0] = r.left;
    view[1] = r.top;
    view[2] = r.right;
    view[3] = r.bottom;
  }

  JSFloat32Array writeRect1(ui.Rect r) {
    _writeRect(_rect1View, r);
    return _rect1;
  }

  JSFloat32Array writeRect2(ui.Rect r) {
    _writeRect(_rect2View, r);
    return _rect2;
  }

  JSInt32Array writeIRect(Int32List rect) {
    _iRectView[0] = rect[0];
    _iRectView[1] = rect[1];
    _iRectView[2] = rect[2];
    _iRectView[3] = rect[3];
    return _iRect;
  }

  /// The array for `SkCanvas.getDeviceClipBoundsIntoJs` to fill. Read the
  /// result back with [readDeviceClipBounds].
  JSInt32Array get deviceClipBoundsOutput => _deviceClipBounds;

  ui.Rect readDeviceClipBounds() => rectFromSkIRect(_deviceClipBoundsView);

  void _writeRRect(Float32List view, ui.RRect r) {
    view[0] = r.left;
    view[1] = r.top;
    view[2] = r.right;
    view[3] = r.bottom;
    view[4] = r.tlRadiusX;
    view[5] = r.tlRadiusY;
    view[6] = r.trRadiusX;
    view[7] = r.trRadiusY;
    view[8] = r.brRadiusX;
    view[9] = r.brRadiusY;
    view[10] = r.blRadiusX;
    view[11] = r.blRadiusY;
  }

  JSFloat32Array writeRRect1(ui.RRect r) {
    _writeRRect(_rrect1View, r);
    return _rrect1;
  }

  JSFloat32Array writeRRect2(ui.RRect r) {
    _writeRRect(_rrect2View, r);
    return _rrect2;
  }

  JSFloat32Array writeMatrix4(Float64List matrix4) {
    final Float32List view = _matrixView;
    for (var r = 0; r < 4; r++) {
      for (var c = 0; c < 4; c++) {
        view[c * 4 + r] = matrix4[r * 4 + c];
      }
    }
    return _matrix;
  }

  JSFloat32Array? writePoints(Float32List points) {
    final int len = points.length;
    if (len > _kMaxPointsFloats) {
      return null;
    }
    if (_points == null || len > _pointsCapacity) {
      int newCapacity = _pointsCapacity == 0 ? _kInitialPointsFloats : _pointsCapacity * 2;
      while (newCapacity < len) {
        newCapacity *= 2;
      }
      assert(newCapacity <= _kMaxPointsFloats);
      resetPoints();
      _points = mallocFloat32List(newCapacity);
      _pointsCapacity = newCapacity;
    }
    final JSFloat32Array target = len == _pointsCapacity
        ? _points!.toJsTypedArray()
        : _points!.subarrayJs(0, len);
    target.set(points.toJS, 0);
    return target;
  }

  /// Frees the points buffer, so that the next [writePoints] allocates a new
  /// one of the initial capacity.
  void resetPoints() {
    if (_points != null) {
      free(_points!);
      _points = null;
      _pointsCapacity = 0;
    }
  }
}

/// The CanvasKit [BackendCanvas]: translates canvas operations into calls on
/// an [SkCanvas].
///
/// This class is stateless apart from the [SkCanvas] it wraps. Validation,
/// image tracking and paint lifetimes are handled by [EngineCanvas].
///
/// This is intentionally not memory-managing the underlying [SkCanvas]. See
/// the docs on [SkCanvas], which explain the reason.
class CkCanvas implements BackendCanvas {
  /// Creates a backend canvas that draws into [skCanvas].
  CkCanvas(SkCanvas skCanvas) : _skCanvas = skCanvas;

  // Cubic equation coefficients recommended by Mitchell & Netravali
  // in their paper on cubic interpolation.
  static const double _kMitchellNetravali_B = 1.0 / 3.0;
  static const double _kMitchellNetravali_C = 1.0 / 3.0;

  static final _CkCanvasScratchBuffers _scratch = _CkCanvasScratchBuffers();

  /// Frees the scratch buffer that [drawPoints] reuses, so that a test can
  /// start without one regardless of what was drawn before it.
  @visibleForTesting
  static void debugResetPointsBuffer() => _scratch.resetPoints();

  final SkCanvas _skCanvas;

  static SkImage _getSkImage(BackendImage image) {
    if (image is CkImageDelegate) {
      return image.skImage;
    }
    throw ArgumentError('The image being drawn must be a CanvasKit image.');
  }

  @override
  void save() {
    _skCanvas.save();
  }

  @override
  void saveLayer(ui.Rect? bounds, BackendPaint paint) {
    _skCanvas.saveLayerJs(
      (paint as CkPaint).skiaObject,
      bounds == null ? null : _scratch.writeRect1(bounds),
    );
  }

  @override
  void saveLayerWithFilter(
    ui.Rect? bounds,
    BackendPaint paint,
    BackendImageFilter backdropFilter,
    ui.TileMode backdropTileMode,
  ) {
    _skCanvas.saveLayerJs(
      (paint as CkPaint).skiaObject,
      bounds == null ? null : _scratch.writeRect1(bounds),
      (backdropFilter as CkImageFilter).nativeFilter,
      0,
      toSkTileMode(backdropTileMode),
    );
  }

  @override
  void restore() {
    _skCanvas.restore();
  }

  @override
  void restoreToCount(int count) {
    _skCanvas.restoreToCount(count.toDouble());
  }

  @override
  int getSaveCount() {
    return _skCanvas.getSaveCount().toInt();
  }

  @override
  void translate(double dx, double dy) {
    _skCanvas.translate(dx, dy);
  }

  @override
  void scale(double sx, double sy) {
    _skCanvas.scale(sx, sy);
  }

  @override
  void rotate(double radians) {
    _skCanvas.rotate(radians * 180.0 / math.pi, 0.0, 0.0);
  }

  @override
  void skew(double sx, double sy) {
    _skCanvas.skew(sx, sy);
  }

  @override
  void transform(Float64List matrix4) {
    _skCanvas.concatJs(_scratch.writeMatrix4(matrix4));
  }

  @override
  Float64List getTransform() {
    final SkFloatArray list = _skCanvas.getLocalToDeviceJs();
    final matrix4 = Float64List(16);
    for (var r = 0; r < 4; r++) {
      for (var c = 0; c < 4; c++) {
        matrix4[c * 4 + r] = list[r * 4 + c];
      }
    }
    return matrix4;
  }

  @override
  void clipRect(ui.Rect rect, ui.ClipOp clipOp, bool doAntiAlias) {
    _skCanvas.clipRectJs(_scratch.writeRect1(rect), toSkClipOp(clipOp), doAntiAlias);
  }

  @override
  void clipRRect(ui.RRect rrect, bool doAntiAlias) {
    _skCanvas.clipRRectJs(_scratch.writeRRect1(rrect), _clipOpIntersect, doAntiAlias);
  }

  @override
  void clipPath(BackendPath path, bool doAntiAlias) {
    _skCanvas.clipPath((path as CkPath).skiaObject, _clipOpIntersect, doAntiAlias);
  }

  @override
  ui.Rect getDestinationClipBounds() {
    final _CkCanvasScratchBuffers scratch = _scratch;
    _skCanvas.getDeviceClipBoundsIntoJs(scratch.deviceClipBoundsOutput);
    return scratch.readDeviceClipBounds();
  }

  @override
  void clear(ui.Color color) {
    _skCanvas.clear(toSharedSkColor1(color));
  }

  @override
  bool quickReject(ui.Rect rect) {
    return _skCanvas.quickRejectJs(_scratch.writeRect1(rect));
  }

  @override
  void drawColor(ui.Color color, ui.BlendMode blendMode) {
    _skCanvas.drawColorInt(color.value.toDouble(), toSkBlendMode(blendMode));
  }

  @override
  void drawLine(ui.Offset p1, ui.Offset p2, BackendPaint paint) {
    _skCanvas.drawLine(p1.dx, p1.dy, p2.dx, p2.dy, (paint as CkPaint).skiaObject);
  }

  @override
  void drawPaint(BackendPaint paint) {
    _skCanvas.drawPaint((paint as CkPaint).skiaObject);
  }

  @override
  void drawRect(ui.Rect rect, BackendPaint paint) {
    _skCanvas.drawRectJs(_scratch.writeRect1(rect), (paint as CkPaint).skiaObject);
  }

  @override
  void drawRRect(ui.RRect rrect, BackendPaint paint) {
    _skCanvas.drawRRectJs(_scratch.writeRRect1(rrect), (paint as CkPaint).skiaObject);
  }

  @override
  void drawDRRect(ui.RRect outer, ui.RRect inner, BackendPaint paint) {
    final _CkCanvasScratchBuffers scratch = _scratch;
    _skCanvas.drawDRRectJs(
      scratch.writeRRect1(outer),
      scratch.writeRRect2(inner),
      (paint as CkPaint).skiaObject,
    );
  }

  @override
  void drawOval(ui.Rect rect, BackendPaint paint) {
    _skCanvas.drawOvalJs(_scratch.writeRect1(rect), (paint as CkPaint).skiaObject);
  }

  @override
  void drawCircle(ui.Offset center, double radius, BackendPaint paint) {
    _skCanvas.drawCircle(center.dx, center.dy, radius, (paint as CkPaint).skiaObject);
  }

  @override
  void drawArc(
    ui.Rect rect,
    double startAngle,
    double sweepAngle,
    bool useCenter,
    BackendPaint paint,
  ) {
    const double toDegrees = 180 / math.pi;
    _skCanvas.drawArcJs(
      _scratch.writeRect1(rect),
      startAngle * toDegrees,
      sweepAngle * toDegrees,
      useCenter,
      (paint as CkPaint).skiaObject,
    );
  }

  @override
  void drawPath(BackendPath path, BackendPaint paint) {
    _skCanvas.drawPath((path as CkPath).skiaObject, (paint as CkPaint).skiaObject);
  }

  @override
  void drawImage(
    BackendImage image,
    ui.Offset offset,
    BackendPaint paint,
    ui.FilterQuality filterQuality,
  ) {
    final SkImage skImage = _getSkImage(image);
    final SkPaint skPaint = (paint as CkPaint).skiaObject;
    if (filterQuality == ui.FilterQuality.high) {
      _skCanvas.drawImageCubic(
        skImage,
        offset.dx,
        offset.dy,
        _kMitchellNetravali_B,
        _kMitchellNetravali_C,
        skPaint,
      );
    } else {
      _skCanvas.drawImageOptions(
        skImage,
        offset.dx,
        offset.dy,
        toSkFilterMode(filterQuality),
        toSkMipmapMode(filterQuality),
        skPaint,
      );
    }
  }

  @override
  void drawImageRect(
    BackendImage image,
    ui.Rect src,
    ui.Rect dst,
    BackendPaint paint,
    ui.FilterQuality filterQuality,
  ) {
    final SkImage skImage = _getSkImage(image);
    final SkPaint skPaint = (paint as CkPaint).skiaObject;
    final _CkCanvasScratchBuffers scratch = _scratch;
    final JSFloat32Array skSrc = scratch.writeRect1(src);
    final JSFloat32Array skDst = scratch.writeRect2(dst);
    if (filterQuality == ui.FilterQuality.high) {
      _skCanvas.drawImageRectCubicJs(
        skImage,
        skSrc,
        skDst,
        _kMitchellNetravali_B,
        _kMitchellNetravali_C,
        skPaint,
      );
    } else {
      _skCanvas.drawImageRectOptionsJs(
        skImage,
        skSrc,
        skDst,
        toSkFilterMode(filterQuality),
        toSkMipmapMode(filterQuality),
        skPaint,
      );
    }
  }

  @override
  void drawImageNine(
    BackendImage image,
    Int32List center,
    ui.Rect dst,
    BackendPaint paint,
    ui.FilterQuality filterQuality,
  ) {
    final _CkCanvasScratchBuffers scratch = _scratch;
    _skCanvas.drawImageNineJs(
      _getSkImage(image),
      scratch.writeIRect(center),
      scratch.writeRect1(dst),
      toSkFilterMode(filterQuality),
      (paint as CkPaint).skiaObject,
    );
  }

  @override
  void drawPicture(BackendPicture picture) {
    _skCanvas.drawPicture((picture as CkPicture).skiaObject);
  }

  @override
  void drawParagraph(BackendParagraph paragraph, ui.Offset offset) {
    _skCanvas.drawParagraph((paragraph as CkParagraph).skiaObject, offset.dx, offset.dy);
  }

  @override
  void drawPoints(ui.PointMode pointMode, Float32List points, BackendPaint paint) {
    final SkPointMode skPointMode = toSkPointMode(pointMode);
    final SkPaint skPaint = (paint as CkPaint).skiaObject;
    final JSFloat32Array? scratchPoints = _scratch.writePoints(points);
    if (scratchPoints != null) {
      _skCanvas.drawPointsJs(skPointMode, scratchPoints, skPaint);
    } else {
      _skCanvas.drawPoints(skPointMode, points, skPaint);
    }
  }

  @override
  void drawVertices(BackendVertices vertices, ui.BlendMode blendMode, BackendPaint paint) {
    _skCanvas.drawVertices(
      (vertices as CkVertices).skiaObject,
      toSkBlendMode(blendMode),
      (paint as CkPaint).skiaObject,
    );
  }

  /// Draws sprites from [atlas].
  ///
  /// [cullRect] is ignored, because the CanvasKit API has no such parameter.
  /// It is only a hint, so ignoring it doesn't change what is drawn.
  @override
  void drawAtlas(
    BackendImage atlas,
    Float32List rstTransforms,
    Float32List rects,
    Uint32List? colors,
    ui.BlendMode blendMode,
    ui.Rect? cullRect,
    BackendPaint paint,
    ui.FilterQuality filterQuality,
  ) {
    _skCanvas.drawAtlas(
      _getSkImage(atlas),
      rects,
      rstTransforms,
      (paint as CkPaint).skiaObject,
      toSkBlendMode(blendMode),
      colors,
      toSkFilterOptions(filterQuality),
    );
  }

  @override
  void drawShadow(
    BackendPath path,
    ui.Color color,
    double elevation,
    bool transparentOccluder,
    double devicePixelRatio,
  ) {
    drawSkShadow(
      _skCanvas,
      (path as CkPath).skiaObject,
      color,
      elevation,
      transparentOccluder,
      devicePixelRatio,
    );
  }
}
