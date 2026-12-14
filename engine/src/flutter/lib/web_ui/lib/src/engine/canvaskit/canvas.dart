// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;

/// Memoized value for ClipOp.Intersect, so we don't have to hit JS-interop
/// every time we need it.
final SkClipOp _clipOpIntersect = canvasKit.ClipOp.Intersect;

/// Reusable scratch buffers for [CkCanvas] JS-interop calls.
///
/// Grouping all fixed-size `CanvasKit.Malloc` allocations into a single lazy
/// holder ensures they are allocated together once on first use, so a two-arg
/// call like `drawDRRect` never triggers a lazy `_malloc` (and potential WASM
/// memory growth / typed-array detachment) between populating its two buffers.
class _CkCanvasScratchBuffers {
  static const int _kInitialPointsFloats = 256;
  static const int _kMaxPointsFloats = 8192;

  final SkFloat32List _rect = mallocFloat32List(4);
  final SkFloat32List _rrect1 = mallocFloat32List(12);
  final SkFloat32List _rrect2 = mallocFloat32List(12);
  final SkFloat32List _matrix = mallocFloat32List(16);

  // Plain JS typed arrays (intentionally NOT CanvasKit.Malloc'd):
  // - Skia's `drawImageRectOptions` and `drawImageRectCubic` ignore the pointer
  //   returned by `copyRectToWasm` and read `_scratchFourFloatsA/B`, so passing
  //   a `_ck`-tagged buffer would skip the copy and render stale scratch data.
  // - `drawImageNine` copies `Int32List center` into a plain `Int32Array`
  //   before calling `copyIRectToWasm` (`HEAP32`), avoiding per-call `.toJS`
  //   allocation on `dart2wasm`.
  // - `getDeviceClipBounds` writes output directly into a caller-supplied JS
  //   `Int32Array` (not read from WASM memory), avoiding a fresh `Int32Array`
  //   allocation per call.
  final JSFloat32Array _plainRect1 = JSFloat32Array.withLength(4);
  final JSFloat32Array _plainRect2 = JSFloat32Array.withLength(4);
  final JSInt32Array _iRect = JSInt32Array.withLength(4);
  final JSInt32Array deviceClipBounds = JSInt32Array.withLength(4);

  SkFloat32List? _points;
  int _pointsCapacity = 0;

  JSFloat32Array _writeRect(JSFloat32Array target, ui.Rect r) {
    target[0] = r.left;
    target[1] = r.top;
    target[2] = r.right;
    target[3] = r.bottom;
    return target;
  }

  JSFloat32Array writeRect(ui.Rect r) => _writeRect(_rect.toJsTypedArray(), r);

  JSFloat32Array writePlainRect1(ui.Rect r) => _writeRect(_plainRect1, r);

  JSFloat32Array writePlainRect2(ui.Rect r) => _writeRect(_plainRect2, r);

  JSInt32Array writeIRect(Int32List rect) {
    _iRect[0] = rect[0];
    _iRect[1] = rect[1];
    _iRect[2] = rect[2];
    _iRect[3] = rect[3];
    return _iRect;
  }

  JSFloat32Array _writeRRect(SkFloat32List target, ui.RRect r) {
    final JSFloat32Array arr = target.toJsTypedArray();
    arr[0] = r.left;
    arr[1] = r.top;
    arr[2] = r.right;
    arr[3] = r.bottom;
    arr[4] = r.tlRadiusX;
    arr[5] = r.tlRadiusY;
    arr[6] = r.trRadiusX;
    arr[7] = r.trRadiusY;
    arr[8] = r.brRadiusX;
    arr[9] = r.brRadiusY;
    arr[10] = r.blRadiusX;
    arr[11] = r.blRadiusY;
    return arr;
  }

  JSFloat32Array writeRRect1(ui.RRect r) => _writeRRect(_rrect1, r);

  JSFloat32Array writeRRect2(ui.RRect r) => _writeRRect(_rrect2, r);

  JSFloat32Array writeMatrix4(Float64List matrix4) {
    final JSFloat32Array arr = _matrix.toJsTypedArray();
    for (var r = 0; r < 4; r++) {
      for (var c = 0; c < 4; c++) {
        arr[c * 4 + r] = matrix4[r * 4 + c];
      }
    }
    return arr;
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
      if (newCapacity > _kMaxPointsFloats) {
        newCapacity = _kMaxPointsFloats;
      }
      if (_points != null) {
        free(_points!);
        _points = null;
        _pointsCapacity = 0;
      }
      _points = mallocFloat32List(newCapacity);
      _pointsCapacity = newCapacity;
    }
    final JSFloat32Array target = len == _pointsCapacity
        ? _points!.toJsTypedArray()
        : _points!.subarrayJs(0, len);
    // On dart2wasm, `points.toJS` allocates a fresh JS typed-array copy of the
    // Dart `Float32List`, whereas direct element writes copy into the WASM
    // scratch buffer without extra JS allocations. On dart2js, `points` is
    // already a JS `Float32Array`, so `target.set` performs a single bulk copy.
    if (isWasm) {
      for (var i = 0; i < len; i++) {
        target[i] = points[i];
      }
    } else {
      target.set(points.toJS, 0);
    }
    return target;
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
      bounds == null ? null : _scratch.writeRect(bounds),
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
      bounds == null ? null : _scratch.writeRect(bounds),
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
    _skCanvas.clipRectJs(_scratch.writeRect(rect), toSkClipOp(clipOp), doAntiAlias);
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
    final JSInt32Array bounds = _scratch.deviceClipBounds;
    _skCanvas.getDeviceClipBoundsIntoJs(bounds);
    return ui.Rect.fromLTRB(
      bounds[0].toDouble(),
      bounds[1].toDouble(),
      bounds[2].toDouble(),
      bounds[3].toDouble(),
    );
  }

  @override
  void clear(ui.Color color) {
    _skCanvas.clear(toSharedSkColor1(color));
  }

  @override
  bool quickReject(ui.Rect rect) {
    return _skCanvas.quickRejectJs(_scratch.writeRect(rect));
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
    final SkPaint skPaint = (paint as CkPaint).skiaObject;
    // On dart2wasm, `drawRect4f` lowers to a single unboxed Wasm->JS call,
    // avoiding five extra boundary crossings (6 total: `toJsTypedArray`, 4
    // element writes, and `drawRectJs`). On dart2js, external JS methods with
    // >=5 arguments box their args into a temporary JS Array via `.apply`, so
    // the 2-arg `drawRectJs` call with the malloc'd scratch buffer avoids
    // per-call allocation.
    if (isWasm) {
      _skCanvas.drawRect4f(rect.left, rect.top, rect.right, rect.bottom, skPaint);
    } else {
      _skCanvas.drawRectJs(_scratch.writeRect(rect), skPaint);
    }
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
    _skCanvas.drawOvalJs(_scratch.writeRect(rect), (paint as CkPaint).skiaObject);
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
      _scratch.writeRect(rect),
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
    final JSFloat32Array skSrc = scratch.writePlainRect1(src);
    final JSFloat32Array skDst = scratch.writePlainRect2(dst);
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
      scratch.writeRect(dst),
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
    if (points.isEmpty) {
      return;
    }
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
