// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;

import 'common.dart';

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

typedef _PixelReader = int Function(int x, int y);

const ui.Color _kRed = ui.Color(0xFFFF0000);
const ui.Color _kGreen = ui.Color(0xFF00FF00);
const ui.Color _kBlue = ui.Color(0xFF0000FF);
const ui.Color _kYellow = ui.Color(0xFFFFFF00);
const ui.Color _kWhite = ui.Color(0xFFFFFFFF);
const ui.Color _kGray = ui.Color(0xFF808080);
const ui.Color _kTransparent = ui.Color(0x00000000);

const List<double> _kMatrix1ColMajor = <double>[
  11, 21, 31, 41, //
  12, 22, 32, 42, //
  13, 23, 33, 43, //
  14, 24, 34, 44, //
];

const List<double> _kMatrix1RowMajor = <double>[
  11, 12, 13, 14, //
  21, 22, 23, 24, //
  31, 32, 33, 34, //
  41, 42, 43, 44, //
];

int _rgba(ui.Color color) {
  final int argb = color.toARGB32();
  return (((argb & 0x00FFFFFF) << 8) | ((argb >>> 24) & 0xFF)).toUnsigned(32);
}

/// Counts calls to `flutterCanvasKit._malloc` and `flutterCanvasKit._free`,
/// restoring the original functions in [addTearDown].
class _MallocSpy {
  _MallocSpy._(this._canvasKit, this._origMalloc, this._origFree);

  factory _MallocSpy.install() {
    final ck = globalContext['flutterCanvasKit']! as JSObject;
    // Prime Emscripten's lazy self-replacing `_malloc`/`_free` wrappers before
    // capturing them so invoking the originals never overwrites our spies.
    final JSAny probe = ck.callMethod<JSAny>('Malloc'.toJS, globalContext['Float32Array'], 1.toJS);
    ck.callMethod<JSAny?>('Free'.toJS, probe);

    final origMalloc = ck['_malloc']! as JSFunction;
    final origFree = ck['_free']! as JSFunction;
    final spy = _MallocSpy._(ck, origMalloc, origFree);

    JSAny? wrappedMalloc(JSAny? byteLength) {
      spy.mallocCount++;
      return origMalloc.callAsFunction(ck, byteLength);
    }

    JSAny? wrappedFree(JSAny? ptr) {
      spy.freeCount++;
      return origFree.callAsFunction(ck, ptr);
    }

    ck['_malloc'] = wrappedMalloc.toJS;
    ck['_free'] = wrappedFree.toJS;
    addTearDown(spy.uninstall);
    return spy;
  }

  final JSObject _canvasKit;
  final JSFunction _origMalloc;
  final JSFunction _origFree;

  int mallocCount = 0;
  int freeCount = 0;

  void reset() {
    mallocCount = 0;
    freeCount = 0;
  }

  void uninstall() {
    _canvasKit['_malloc'] = _origMalloc;
    _canvasKit['_free'] = _origFree;
  }
}

/// Immutable snapshot of a JS typed array argument captured at call time.
class _TypedArraySnapshot {
  _TypedArraySnapshot({
    required this.raw,
    required this.isCkMalloc,
    required this.isFloat32Array,
    required this.isInt32Array,
    required this.length,
    required this.byteOffset,
    required this.values,
  });

  factory _TypedArraySnapshot.fromJs(JSAny? arg) {
    expect(arg, isNotNull, reason: 'Expected a non-null JS typed array argument.');
    final obj = arg! as JSObject;
    final JSAny? ckMarker = obj['_ck'];
    final bool isCkMalloc =
        ckMarker != null && ckMarker.isA<JSBoolean>() && (ckMarker as JSBoolean).toDart;
    final bool isFloat32 = obj.instanceOfString('Float32Array');
    final bool isInt32 = obj.instanceOfString('Int32Array');
    final int length = (obj['length']! as JSNumber).toDartInt;
    final int byteOffset = (obj['byteOffset']! as JSNumber).toDartInt;
    final values = isFloat32
        ? List<double>.of((obj as JSFloat32Array).toDart)
        : isInt32
        ? <double>[for (final int v in (obj as JSInt32Array).toDart) v.toDouble()]
        : <double>[for (var i = 0; i < length; i++) obj.getProperty<JSNumber>(i.toJS).toDartDouble];
    return _TypedArraySnapshot(
      raw: obj,
      isCkMalloc: isCkMalloc,
      isFloat32Array: isFloat32,
      isInt32Array: isInt32,
      length: length,
      byteOffset: byteOffset,
      values: values,
    );
  }

  final JSObject raw;
  final bool isCkMalloc;
  final bool isFloat32Array;
  final bool isInt32Array;
  final int length;
  final int byteOffset;
  final List<double> values;
}

/// Spies on `flutterCanvasKit.Canvas.prototype.<methodName>`, registering
/// restoration in [addTearDown] and returning an idempotent restore callback.
void Function() _spyCanvasMethod(
  String methodName,
  int arity,
  void Function(List<JSAny?> args) onCall,
) {
  assert(arity >= 1 && arity <= 6);
  final ck = globalContext['flutterCanvasKit']! as JSObject;
  final proto = (ck['Canvas']! as JSObject)['prototype']! as JSObject;
  final original = proto[methodName]! as JSFunction;
  var restored = false;

  void restore() {
    if (!restored) {
      restored = true;
      proto[methodName] = original;
    }
  }

  proto[methodName] =
      ((JSObject self, [JSAny? a0, JSAny? a1, JSAny? a2, JSAny? a3, JSAny? a4, JSAny? a5]) {
        final List<JSAny?> args = <JSAny?>[a0, a1, a2, a3, a4, a5].sublist(0, arity);
        onCall(args);
        return original.callMethod<JSAny?>('apply'.toJS, self, args.toJS);
      }).toJSCaptureThis;
  addTearDown(restore);
  return restore;
}

void _expectReusedFloat32Scratch(
  List<_TypedArraySnapshot> calls, {
  required String label,
  required int length,
  required List<double> firstValues,
  required List<double> secondValues,
  required int mallocCount,
  required int freeCount,
}) {
  expect(mallocCount, 0, reason: '$label called _malloc after warmup.');
  expect(freeCount, 0, reason: '$label called _free after warmup.');
  expect(calls, hasLength(2), reason: '$label should invoke native method twice.');
  expect(calls[0].isCkMalloc, isTrue, reason: '$label must pass a CanvasKit.Malloc buffer.');
  expect(calls[0].isFloat32Array, isTrue, reason: '$label buffer must be a Float32Array.');
  expect(calls[0].length, length, reason: '$label buffer length must be $length.');
  expect(
    calls[0].raw.strictEquals(calls[1].raw).toDart,
    isTrue,
    reason: '$label must reuse the exact same JS typed array across calls.',
  );
  expect(calls[0].values, firstValues, reason: '$label first call values.');
  expect(calls[1].values, secondValues, reason: '$label second call values.');
}

void _record(
  void Function(ui.Canvas canvas) draw, {
  ui.Rect bounds = const ui.Rect.fromLTRB(0, 0, 32, 32),
}) {
  final recorder = ui.PictureRecorder();
  draw(ui.Canvas(recorder, bounds));
  recorder.endRecording().dispose();
}

Future<_PixelReader> _rasterizePicture(ui.Picture picture, int width, int height) async {
  final ui.Image image = await picture.toImage(width, height);
  picture.dispose();
  final ByteData pixels = (await image.toByteData())!;
  image.dispose();
  return (int x, int y) => pixels.getUint32((y * width + x) * 4);
}

Future<_PixelReader> _renderPixels(int width, int height, void Function(ui.Canvas canvas) draw) {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder, ui.Rect.fromLTRB(0, 0, width.toDouble(), height.toDouble()));
  draw(canvas);
  return _rasterizePicture(recorder.endRecording(), width, height);
}

Future<ui.Image> _createImage(int width, int height, void Function(ui.Canvas canvas) draw) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder, ui.Rect.fromLTRB(0, 0, width.toDouble(), height.toDouble()));
  draw(canvas);
  final ui.Picture picture = recorder.endRecording();
  final ui.Image image = await picture.toImage(width, height);
  picture.dispose();
  addTearDown(image.dispose);
  return image;
}

Future<ui.Image> _createNineSliceImage() => _createImage(12, 12, (ui.Canvas canvas) {
  canvas.drawRect(const ui.Rect.fromLTRB(0, 0, 12, 12), ui.Paint()..color = _kGray);
  canvas.drawRect(const ui.Rect.fromLTRB(0, 0, 4, 4), ui.Paint()..color = _kRed);
  canvas.drawRect(const ui.Rect.fromLTRB(8, 0, 12, 4), ui.Paint()..color = _kGreen);
  canvas.drawRect(const ui.Rect.fromLTRB(0, 8, 4, 12), ui.Paint()..color = _kBlue);
  canvas.drawRect(const ui.Rect.fromLTRB(8, 8, 12, 12), ui.Paint()..color = _kYellow);
  canvas.drawRect(const ui.Rect.fromLTRB(4, 4, 8, 8), ui.Paint()..color = _kWhite);
});

List<double> _rectValues(ui.Rect r) => <double>[r.left, r.top, r.right, r.bottom];

ui.Paint _pointPaint(ui.Color color) => ui.Paint()
  ..color = color
  ..strokeWidth = 4
  ..strokeCap = ui.StrokeCap.square;

Float64List _translateM4(double tx, double ty) => Float64List.fromList(<double>[
  1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, tx, ty, 0, 1, //
]);

ui.RRect _rrect(double l, double t, double r, double b, [double radius = 0]) =>
    ui.RRect.fromLTRBXY(l, t, r, b, radius, radius);

List<double> _rrectValues(ui.RRect r) => <double>[
  r.left,
  r.top,
  r.right,
  r.bottom,
  r.tlRadiusX,
  r.tlRadiusY,
  r.trRadiusX,
  r.trRadiusY,
  r.brRadiusX,
  r.brRadiusY,
  r.blRadiusX,
  r.blRadiusY,
];

void testMain() {
  group('CkCanvas', () {
    setUpCanvasKitTest();

    test('reuses malloced scratch rect for single-rect canvas operations', () async {
      final paint = ui.Paint()..color = _kRed;
      const backdropFilter = ui.ColorFilter.mode(_kGreen, ui.BlendMode.srcIn);

      final _PixelReader clipPixels = await _renderPixels(24, 24, (ui.Canvas canvas) {
        canvas.clipRect(const ui.Rect.fromLTRB(4, 6, 16, 18));
        expect(canvas.getDestinationClipBounds(), const ui.Rect.fromLTRB(4, 6, 16, 18));
        expect(
          (canvas as EngineCanvas).quickReject(const ui.Rect.fromLTRB(10, 10, 20, 20)),
          isFalse,
        );
        expect(canvas.quickReject(const ui.Rect.fromLTRB(18, 18, 22, 22)), isTrue);
        canvas.drawPaint(paint);
      });
      expect(clipPixels(10, 12), _rgba(_kRed));
      expect(clipPixels(2, 2), _rgba(_kTransparent));
      expect(clipPixels(20, 20), _rgba(_kTransparent));

      final _PixelReader ovalPixels = await _renderPixels(24, 24, (ui.Canvas canvas) {
        canvas.drawOval(const ui.Rect.fromLTRB(2, 2, 22, 22), paint);
      });
      expect(ovalPixels(12, 12), _rgba(_kRed));
      expect(ovalPixels(2, 2), _rgba(_kTransparent));

      final _PixelReader arcPixels = await _renderPixels(24, 24, (ui.Canvas canvas) {
        canvas.drawArc(const ui.Rect.fromLTRB(2, 2, 22, 22), 0, math.pi / 2, true, paint);
      });
      expect(arcPixels(16, 16), _rgba(_kRed));
      expect(arcPixels(8, 8), _rgba(_kTransparent));

      final _PixelReader saveLayerPixels = await _renderPixels(24, 24, (ui.Canvas canvas) {
        canvas.saveLayer(
          const ui.Rect.fromLTRB(4, 4, 16, 16),
          ui.Paint()..colorFilter = const ui.ColorFilter.mode(_kBlue, ui.BlendMode.srcIn),
        );
        canvas.drawPaint(paint);
        canvas.restore();
        canvas.saveLayer(null, ui.Paint());
        canvas.restore();
      });
      expect(saveLayerPixels(10, 10), _rgba(_kBlue));
      expect(saveLayerPixels(1, 1), _rgba(_kTransparent));
      expect(saveLayerPixels(20, 20), _rgba(_kTransparent));

      final _PixelReader filterLayerPixels = await _renderPixels(24, 24, (ui.Canvas canvas) {
        canvas.drawPaint(paint);
        canvas.save();
        canvas.clipRect(const ui.Rect.fromLTRB(4, 4, 20, 20));
        (canvas as LayerCanvas).saveLayerWithFilter(
          const ui.Rect.fromLTRB(4, 4, 20, 20),
          ui.Paint(),
          backdropFilter,
        );
        canvas.restore();
        canvas.restore();
      });
      expect(filterLayerPixels(12, 12), _rgba(_kGreen));
      expect(filterLayerPixels(1, 1), _rgba(_kRed));
      expect(filterLayerPixels(22, 22), _rgba(_kRed));

      final mallocSpy = _MallocSpy.install();
      const rectWarmup = ui.Rect.fromLTRB(0, 0, 10, 10);
      const rect1 = ui.Rect.fromLTRB(2, 3, 18, 19);
      const rect2 = ui.Rect.fromLTRB(4, 5, 22, 23);

      final ops =
          <
            ({
              String label,
              String protoMethod,
              int arity,
              int argIndex,
              void Function(ui.Canvas canvas, ui.Rect rect) invoke,
            })
          >[
            (
              label: 'clipRect',
              protoMethod: 'clipRect',
              arity: 3,
              argIndex: 0,
              invoke: (canvas, rect) => canvas.clipRect(rect),
            ),
            (
              label: 'drawOval',
              protoMethod: 'drawOval',
              arity: 2,
              argIndex: 0,
              invoke: (canvas, rect) => canvas.drawOval(rect, paint),
            ),
            (
              label: 'drawArc',
              protoMethod: 'drawArc',
              arity: 5,
              argIndex: 0,
              invoke: (canvas, rect) => canvas.drawArc(rect, 0, math.pi / 2, true, paint),
            ),
            (
              label: 'saveLayer',
              protoMethod: 'saveLayer',
              arity: 2,
              argIndex: 1,
              invoke: (canvas, rect) {
                canvas.saveLayer(rect, paint);
                canvas.restore();
              },
            ),
            (
              label: 'saveLayerWithFilter',
              protoMethod: 'saveLayer',
              arity: 5,
              argIndex: 1,
              invoke: (canvas, rect) {
                (canvas as LayerCanvas).saveLayerWithFilter(rect, ui.Paint(), backdropFilter);
                canvas.restore();
              },
            ),
            (
              label: 'quickReject',
              protoMethod: 'quickReject',
              arity: 1,
              argIndex: 0,
              invoke: (canvas, rect) => (canvas as EngineCanvas).quickReject(rect),
            ),
          ];

      for (final op in ops) {
        final calls = <_TypedArraySnapshot>[];
        final void Function() restoreSpy = _spyCanvasMethod(op.protoMethod, op.arity, (args) {
          if (args[op.argIndex] case final JSAny rectArg) {
            calls.add(_TypedArraySnapshot.fromJs(rectArg));
          }
        });
        try {
          _record((canvas) {
            op.invoke(canvas, rectWarmup);
            calls.clear();
            mallocSpy.reset();

            op.invoke(canvas, rect1);
            op.invoke(canvas, rect2);

            _expectReusedFloat32Scratch(
              calls,
              label: op.label,
              length: 4,
              firstValues: _rectValues(rect1),
              secondValues: _rectValues(rect2),
              mallocCount: mallocSpy.mallocCount,
              freeCount: mallocSpy.freeCount,
            );
          });
        } finally {
          restoreSpy();
        }
      }
    });

    test('drawRect avoids per-call allocation and renders exact pixels', () async {
      final mallocSpy = _MallocSpy.install();
      final rectCalls = <_TypedArraySnapshot>[];
      final rect4fCalls = <List<double>>[];

      _spyCanvasMethod('drawRect', 2, (args) => rectCalls.add(_TypedArraySnapshot.fromJs(args[0])));
      _spyCanvasMethod('drawRect4f', 5, (args) {
        rect4fCalls.add(<double>[
          (args[0]! as JSNumber).toDartDouble,
          (args[1]! as JSNumber).toDartDouble,
          (args[2]! as JSNumber).toDartDouble,
          (args[3]! as JSNumber).toDartDouble,
        ]);
      });

      const rect1 = ui.Rect.fromLTRB(2, 2, 10, 10);
      const rect2 = ui.Rect.fromLTRB(12, 4, 20, 18);
      final redPaint = ui.Paint()..color = _kRed;
      final bluePaint = ui.Paint()..color = _kBlue;

      _record((canvas) => canvas.drawRect(const ui.Rect.fromLTRB(0, 0, 4, 4), redPaint));

      rectCalls.clear();
      rect4fCalls.clear();
      mallocSpy.reset();

      late int drawMallocs;
      late int drawFrees;
      final _PixelReader pixelAt = await _renderPixels(24, 24, (canvas) {
        canvas.drawRect(rect1, redPaint);
        canvas.drawRect(rect2, bluePaint);
        drawMallocs = mallocSpy.mallocCount;
        drawFrees = mallocSpy.freeCount;
      });
      expect(pixelAt(6, 6), _rgba(_kRed));
      expect(pixelAt(16, 10), _rgba(_kBlue));
      expect(pixelAt(0, 0), _rgba(_kTransparent));
      expect(pixelAt(11, 10), _rgba(_kTransparent));

      if (isWasm) {
        expect(drawMallocs, 0, reason: 'drawRect must not call _malloc after warmup.');
        expect(drawFrees, 0, reason: 'drawRect must not call _free after warmup.');
        expect(rectCalls, isEmpty);
        expect(rect4fCalls, <List<double>>[_rectValues(rect1), _rectValues(rect2)]);
      } else {
        expect(rect4fCalls, isEmpty);
        _expectReusedFloat32Scratch(
          rectCalls,
          label: 'drawRect',
          length: 4,
          firstValues: _rectValues(rect1),
          secondValues: _rectValues(rect2),
          mallocCount: drawMallocs,
          freeCount: drawFrees,
        );
      }
    });

    test('reuses malloced scratch rrect for clipRRect and drawRRect', () async {
      final paint = ui.Paint()..color = _kBlue;
      final ui.RRect rounded = _rrect(4, 4, 24, 24, 8);

      final _PixelReader clipPixels = await _renderPixels(28, 28, (ui.Canvas canvas) {
        canvas.clipRRect(rounded);
        expect(canvas.getDestinationClipBounds(), const ui.Rect.fromLTRB(4, 4, 24, 24));
        canvas.drawPaint(paint);
      });
      expect(clipPixels(14, 14), _rgba(_kBlue));
      expect(clipPixels(4, 4), _rgba(_kTransparent));
      expect(clipPixels(1, 1), _rgba(_kTransparent));

      final _PixelReader drawPixels = await _renderPixels(28, 28, (ui.Canvas canvas) {
        canvas.drawRRect(rounded, paint);
      });
      expect(drawPixels(14, 14), _rgba(_kBlue));
      expect(drawPixels(4, 4), _rgba(_kTransparent));
      expect(drawPixels(1, 1), _rgba(_kTransparent));

      final mallocSpy = _MallocSpy.install();
      final ui.RRect rrectWarmup = _rrect(0, 0, 10, 10, 2);
      final rrect1 = ui.RRect.fromLTRBAndCorners(
        1,
        2,
        20,
        21,
        topLeft: const ui.Radius.elliptical(3, 4),
        topRight: const ui.Radius.elliptical(5, 6),
        bottomRight: const ui.Radius.elliptical(7, 8),
        bottomLeft: const ui.Radius.elliptical(9, 10),
      );
      final rrect2 = ui.RRect.fromLTRBAndCorners(
        2,
        3,
        22,
        23,
        topLeft: const ui.Radius.elliptical(4, 5),
        topRight: const ui.Radius.elliptical(6, 7),
        bottomRight: const ui.Radius.elliptical(8, 9),
        bottomLeft: const ui.Radius.elliptical(10, 11),
      );

      final ops =
          <({String protoMethod, int arity, void Function(ui.Canvas canvas, ui.RRect rr) invoke})>[
            (protoMethod: 'clipRRect', arity: 3, invoke: (canvas, rr) => canvas.clipRRect(rr)),
            (
              protoMethod: 'drawRRect',
              arity: 2,
              invoke: (canvas, rr) => canvas.drawRRect(rr, paint),
            ),
          ];

      for (final op in ops) {
        final calls = <_TypedArraySnapshot>[];
        final void Function() restoreSpy = _spyCanvasMethod(
          op.protoMethod,
          op.arity,
          (args) => calls.add(_TypedArraySnapshot.fromJs(args[0])),
        );
        try {
          _record((canvas) {
            op.invoke(canvas, rrectWarmup);
            calls.clear();
            mallocSpy.reset();

            op.invoke(canvas, rrect1);
            op.invoke(canvas, rrect2);

            _expectReusedFloat32Scratch(
              calls,
              label: op.protoMethod,
              length: 12,
              firstValues: _rrectValues(rrect1),
              secondValues: _rrectValues(rrect2),
              mallocCount: mallocSpy.mallocCount,
              freeCount: mallocSpy.freeCount,
            );
          });
        } finally {
          restoreSpy();
        }
      }
    });

    test('drawDRRect uses two distinct reused malloced scratch rrects without aliasing', () async {
      final paint = ui.Paint()..color = _kGreen;

      final _PixelReader ringPixels = await _renderPixels(24, 24, (ui.Canvas canvas) {
        canvas.drawDRRect(_rrect(2, 2, 22, 22, 4), _rrect(8, 8, 16, 16, 2), paint);
      });
      expect(ringPixels(5, 12), _rgba(_kGreen));
      expect(ringPixels(12, 12), _rgba(_kTransparent));
      expect(ringPixels(2, 2), _rgba(_kTransparent));
      expect(ringPixels(0, 0), _rgba(_kTransparent));

      final mallocSpy = _MallocSpy.install();
      final outerCalls = <_TypedArraySnapshot>[];
      final innerCalls = <_TypedArraySnapshot>[];
      _spyCanvasMethod('drawDRRect', 3, (args) {
        outerCalls.add(_TypedArraySnapshot.fromJs(args[0]));
        innerCalls.add(_TypedArraySnapshot.fromJs(args[1]));
      });

      final outer1 = ui.RRect.fromLTRBAndCorners(
        2,
        2,
        22,
        22,
        topLeft: const ui.Radius.elliptical(4, 5),
        topRight: const ui.Radius.elliptical(3, 4),
        bottomRight: const ui.Radius.elliptical(5, 6),
        bottomLeft: const ui.Radius.elliptical(4, 3),
      );
      final inner1 = ui.RRect.fromLTRBAndCorners(
        8,
        8,
        16,
        16,
        topLeft: const ui.Radius.elliptical(1, 2),
        topRight: const ui.Radius.elliptical(2, 1),
        bottomRight: const ui.Radius.elliptical(2, 2),
        bottomLeft: const ui.Radius.elliptical(1, 1),
      );
      final ui.RRect outer2 = _rrect(1, 1, 23, 23, 3);
      final ui.RRect inner2 = _rrect(7, 7, 17, 17, 2);

      _record((canvas) {
        canvas.drawDRRect(outer1, inner1, paint); // Warmup.
        outerCalls.clear();
        innerCalls.clear();
        mallocSpy.reset();

        canvas.drawDRRect(outer1, inner1, paint);
        canvas.drawDRRect(outer2, inner2, paint);

        _expectReusedFloat32Scratch(
          outerCalls,
          label: 'drawDRRect outer',
          length: 12,
          firstValues: _rrectValues(outer1),
          secondValues: _rrectValues(outer2),
          mallocCount: mallocSpy.mallocCount,
          freeCount: mallocSpy.freeCount,
        );
        _expectReusedFloat32Scratch(
          innerCalls,
          label: 'drawDRRect inner',
          length: 12,
          firstValues: _rrectValues(inner1),
          secondValues: _rrectValues(inner2),
          mallocCount: mallocSpy.mallocCount,
          freeCount: mallocSpy.freeCount,
        );
        expect(
          outerCalls[0].raw.strictEquals(innerCalls[0].raw).toDart,
          isFalse,
          reason: 'drawDRRect outer and inner must not alias the same scratch buffer.',
        );
      }, bounds: const ui.Rect.fromLTRB(0, 0, 24, 24));
    });

    test(
      'drawImageRect uses two distinct non-malloced scratch rects for options and cubic paths',
      () async {
        final ui.Image quadrantImage = await _createImage(16, 16, (ui.Canvas canvas) {
          canvas.drawRect(const ui.Rect.fromLTRB(0, 0, 8, 8), ui.Paint()..color = _kRed);
          canvas.drawRect(const ui.Rect.fromLTRB(8, 0, 16, 8), ui.Paint()..color = _kGreen);
          canvas.drawRect(const ui.Rect.fromLTRB(0, 8, 8, 16), ui.Paint()..color = _kBlue);
          canvas.drawRect(const ui.Rect.fromLTRB(8, 8, 16, 16), ui.Paint()..color = _kYellow);
        });

        final mallocSpy = _MallocSpy.install();
        final variants = <({ui.FilterQuality quality, String protoMethod})>[
          (quality: ui.FilterQuality.low, protoMethod: 'drawImageRectOptions'),
          (quality: ui.FilterQuality.high, protoMethod: 'drawImageRectCubic'),
        ];

        for (final variant in variants) {
          final calls = <({_TypedArraySnapshot src, _TypedArraySnapshot dst})>[];
          final void Function() restoreSpy = _spyCanvasMethod(variant.protoMethod, 6, (args) {
            calls.add((
              src: _TypedArraySnapshot.fromJs(args[1]),
              dst: _TypedArraySnapshot.fromJs(args[2]),
            ));
          });
          try {
            final paint = ui.Paint()..filterQuality = variant.quality;
            const srcGreen = ui.Rect.fromLTRB(8, 0, 16, 8);
            const dst1 = ui.Rect.fromLTRB(2, 2, 10, 10);
            const srcBlue = ui.Rect.fromLTRB(0, 8, 8, 16);
            const dst2 = ui.Rect.fromLTRB(12, 12, 20, 20);

            _record((canvas) {
              canvas.clipRect(const ui.Rect.fromLTRB(0, 0, 24, 24));
              canvas.drawOval(const ui.Rect.fromLTRB(0, 0, 4, 4), ui.Paint()..color = _kYellow);
              canvas.drawImageRect(
                quadrantImage,
                const ui.Rect.fromLTRB(0, 0, 8, 8),
                const ui.Rect.fromLTRB(0, 0, 8, 8),
                paint,
              );
            }, bounds: const ui.Rect.fromLTRB(0, 0, 24, 24));

            // Seed CanvasKit's internal _scratchFourFloatsA/B with the Red quadrant
            // using plain arrays so passing _ck==true would render stale Red garbage.
            final poisonRecorder = SkPictureRecorder();
            final SkCanvas poisonSkCanvas = poisonRecorder.beginRecording(
              Float32List.fromList(<double>[0, 0, 24, 24]),
            );
            final SkImage skImage =
                ((quadrantImage as EngineImage).backendImage as CkImageDelegate).skImage;
            final poisonPaint = SkPaint();
            poisonSkCanvas.drawImageRectOptions(
              skImage,
              Float32List.fromList(<double>[0, 0, 8, 8]),
              Float32List.fromList(<double>[0, 0, 8, 8]),
              canvasKit.FilterMode.Nearest,
              canvasKit.MipmapMode.None,
              poisonPaint,
            );
            poisonPaint.delete();
            poisonRecorder.finishRecordingAsPicture().delete();
            poisonRecorder.delete();

            calls.clear();
            mallocSpy.reset();

            late int drawMallocs;
            late int drawFrees;
            final _PixelReader pixelAt = await _renderPixels(24, 24, (canvas) {
              canvas.clipRect(const ui.Rect.fromLTRB(0, 0, 24, 24));
              canvas.drawOval(const ui.Rect.fromLTRB(21, 21, 23, 23), ui.Paint()..color = _kYellow);
              canvas.drawImageRect(quadrantImage, srcGreen, dst1, paint);
              canvas.drawImageRect(quadrantImage, srcBlue, dst2, paint);
              drawMallocs = mallocSpy.mallocCount;
              drawFrees = mallocSpy.freeCount;
            });
            expect(pixelAt(6, 6), _rgba(_kGreen), reason: '${variant.protoMethod} dst1 center.');
            expect(pixelAt(16, 16), _rgba(_kBlue), reason: '${variant.protoMethod} dst2 center.');
            expect(pixelAt(0, 0), _rgba(_kTransparent), reason: '${variant.protoMethod} outside.');
            expect(pixelAt(16, 6), _rgba(_kTransparent), reason: '${variant.protoMethod} unused.');

            expect(drawMallocs, 0, reason: '${variant.protoMethod} called _malloc.');
            expect(drawFrees, 0, reason: '${variant.protoMethod} called _free.');
            expect(calls, hasLength(2));

            for (final call in calls) {
              expect(
                call.src.isCkMalloc,
                isFalse,
                reason: '${variant.protoMethod} src must NOT be malloced.',
              );
              expect(
                call.dst.isCkMalloc,
                isFalse,
                reason: '${variant.protoMethod} dst must NOT be malloced.',
              );
              expect(call.src.isFloat32Array, isTrue);
              expect(call.dst.isFloat32Array, isTrue);
              expect(call.src.length, 4);
              expect(call.dst.length, 4);
              expect(
                call.src.raw.strictEquals(call.dst.raw).toDart,
                isFalse,
                reason: 'src and dst must not alias.',
              );
            }

            expect(
              calls[0].src.raw.strictEquals(calls[1].src.raw).toDart,
              isTrue,
              reason: '${variant.protoMethod} must reuse src.',
            );
            expect(
              calls[0].dst.raw.strictEquals(calls[1].dst.raw).toDart,
              isTrue,
              reason: '${variant.protoMethod} must reuse dst.',
            );
            expect(calls[0].src.values, _rectValues(srcGreen));
            expect(calls[0].dst.values, _rectValues(dst1));
            expect(calls[1].src.values, _rectValues(srcBlue));
            expect(calls[1].dst.values, _rectValues(dst2));
          } finally {
            restoreSpy();
          }
        }
      },
    );

    test(
      'drawImageNine uses two distinct reused scratch buffers with valid int32 center',
      () async {
        final ui.Image nineSlice = await _createNineSliceImage();

        final paint = ui.Paint()..filterQuality = ui.FilterQuality.none;
        const center1 = ui.Rect.fromLTRB(4, 4, 8, 8);
        const dst1 = ui.Rect.fromLTRB(0, 0, 24, 24);
        const center2 = ui.Rect.fromLTRB(3, 3, 9, 9);
        const dst2 = ui.Rect.fromLTRB(2, 2, 22, 22);

        // Corners stay 4x4, center stretches to 16x16.
        final _PixelReader pixels = await _renderPixels(24, 24, (ui.Canvas canvas) {
          canvas.drawImageNine(nineSlice, center1, dst1, paint);
        });
        expect(pixels(2, 2), _rgba(_kRed));
        expect(pixels(22, 2), _rgba(_kGreen));
        expect(pixels(2, 22), _rgba(_kBlue));
        expect(pixels(22, 22), _rgba(_kYellow));
        expect(pixels(6, 2), _rgba(_kGray), reason: 'Top edge starts right after 4px corner.');
        expect(pixels(2, 6), _rgba(_kGray), reason: 'Left edge starts right after 4px corner.');
        expect(pixels(12, 12), _rgba(_kWhite));
        expect(pixels(6, 12), _rgba(_kWhite));
        expect(pixels(18, 12), _rgba(_kWhite));

        final mallocSpy = _MallocSpy.install();
        final calls = <({_TypedArraySnapshot center, _TypedArraySnapshot dst})>[];
        _spyCanvasMethod('drawImageNine', 5, (args) {
          calls.add((
            center: _TypedArraySnapshot.fromJs(args[1]),
            dst: _TypedArraySnapshot.fromJs(args[2]),
          ));
        });

        _record((canvas) {
          canvas.drawImageNine(nineSlice, center1, dst1, paint); // Warmup.
          calls.clear();
          mallocSpy.reset();

          canvas.drawImageNine(nineSlice, center1, dst1, paint);
          canvas.drawImageNine(nineSlice, center2, dst2, paint);

          expect(mallocSpy.mallocCount, 0);
          expect(mallocSpy.freeCount, 0);
          expect(calls, hasLength(2));
          for (final call in calls) {
            expect(call.center.length, 4);
            expect(call.dst.length, 4);
            expect(
              call.center.raw.strictEquals(call.dst.raw).toDart,
              isFalse,
              reason: 'center and dst must not alias.',
            );
            expect(
              !call.center.isCkMalloc || call.center.isInt32Array,
              isTrue,
              reason: 'drawImageNine center must not be a malloced Float32Array.',
            );
          }
          expect(
            calls[0].center.raw.strictEquals(calls[1].center.raw).toDart,
            isTrue,
            reason: 'center must be reused.',
          );
          expect(
            calls[0].dst.raw.strictEquals(calls[1].dst.raw).toDart,
            isTrue,
            reason: 'dst must be reused.',
          );
          expect(calls[0].center.values, _rectValues(center1));
          expect(calls[0].dst.values, _rectValues(dst1));
          expect(calls[1].center.values, _rectValues(center2));
          expect(calls[1].dst.values, _rectValues(dst2));
        }, bounds: const ui.Rect.fromLTRB(0, 0, 24, 24));
      },
    );

    test('transform reuses malloced scratch matrix in row-major order', () {
      final mallocSpy = _MallocSpy.install();
      final concatCalls = <_TypedArraySnapshot>[];
      _spyCanvasMethod('concat', 1, (args) => concatCalls.add(_TypedArraySnapshot.fromJs(args[0])));

      final matrix1 = Float64List.fromList(_kMatrix1ColMajor);
      final matrix2 = Float64List.fromList(<double>[
        2, 0, 0, 0, //
        1, 3, 0, 0, //
        0, 0, 1, 0, //
        10, 20, 0, 1, //
      ]);
      const matrix2RowMajor = <double>[2, 1, 0, 10, 0, 3, 0, 20, 0, 0, 1, 0, 0, 0, 0, 1];

      _record((canvas) {
        canvas.transform(matrix1); // Warmup.
        concatCalls.clear();
        mallocSpy.reset();

        canvas.transform(matrix1);
        canvas.transform(matrix2);

        _expectReusedFloat32Scratch(
          concatCalls,
          label: 'transform',
          length: 16,
          firstValues: _kMatrix1RowMajor,
          secondValues: matrix2RowMajor,
          mallocCount: mallocSpy.mallocCount,
          freeCount: mallocSpy.freeCount,
        );
      });
    });

    test('getTransform returns an independent Float64List per call', () {
      final matrix1 = Float64List.fromList(_kMatrix1ColMajor);

      _record((canvas) {
        canvas.transform(matrix1);

        final Float64List first = canvas.getTransform();
        expect(first, hasLength(16));
        expect(first, matrix1);

        first[0] = -999;
        final Float64List second = canvas.getTransform();
        expect(second, matrix1);

        canvas.translate(5, 6);
        final Float64List third = canvas.getTransform();
        expect(third, isNot(equals(matrix1)));
        expect(second, matrix1);
      });
    });

    test('getDestinationClipBounds reuses Int32Array output buffer', () {
      final mallocSpy = _MallocSpy.install();
      final rawArgs = <JSAny?>[];
      _spyCanvasMethod('getDeviceClipBounds', 1, (args) => rawArgs.add(args[0]));

      _record((canvas) {
        canvas.clipRect(const ui.Rect.fromLTRB(0, 0, 100, 100));
        canvas.getDestinationClipBounds(); // Warmup.
        rawArgs.clear();
        mallocSpy.reset();

        canvas.clipRect(const ui.Rect.fromLTRB(10, 12, 50, 60));
        final ui.Rect bounds1 = canvas.getDestinationClipBounds();
        canvas.clipRect(const ui.Rect.fromLTRB(15, 20, 40, 45));
        final ui.Rect bounds2 = canvas.getDestinationClipBounds();

        expect(mallocSpy.mallocCount, 0);
        expect(mallocSpy.freeCount, 0);
        expect(bounds1, const ui.Rect.fromLTRB(10, 12, 50, 60));
        expect(bounds2, const ui.Rect.fromLTRB(15, 20, 40, 45));
        expect(rawArgs, hasLength(2));

        final firstArg = _TypedArraySnapshot.fromJs(rawArgs[0]);
        final secondArg = _TypedArraySnapshot.fromJs(rawArgs[1]);
        expect(firstArg.isInt32Array, isTrue);
        expect(firstArg.length, 4);
        expect(
          firstArg.raw.strictEquals(secondArg.raw).toDart,
          isTrue,
          reason: 'getDestinationClipBounds must reuse the exact same Int32Array output buffer.',
        );
      }, bounds: const ui.Rect.fromLTRB(0, 0, 100, 100));
    });

    test(
      'drawPoints handles empty, reuse, growth to cap, shrink, and oversized fallback',
      () async {
        final mallocSpy = _MallocSpy.install();
        final calls = <_TypedArraySnapshot>[];
        _spyCanvasMethod('drawPoints', 3, (args) => calls.add(_TypedArraySnapshot.fromJs(args[1])));

        final ui.Paint redPointPaint = _pointPaint(_kRed);
        final ui.Paint bluePointPaint = _pointPaint(_kBlue);
        final ui.Paint greenPointPaint = _pointPaint(_kGreen);

        // Warm up initial 256-float scratch buffer, then verify empty input is a no-op.
        _record((canvas) {
          canvas.drawRawPoints(
            ui.PointMode.points,
            Float32List.fromList(<double>[2, 2, 6, 6]),
            redPointPaint,
          );
          calls.clear();
          mallocSpy.reset();
          canvas.drawRawPoints(ui.PointMode.points, Float32List(0), redPointPaint);
          expect(calls, isEmpty);
          expect(mallocSpy.mallocCount, 0);
          expect(mallocSpy.freeCount, 0);
        });

        // Repeated small calls via drawPoints and drawRawPoints reuse initial allocation.
        calls.clear();
        mallocSpy.reset();
        _record((canvas) {
          canvas.drawPoints(ui.PointMode.points, const <ui.Offset>[
            ui.Offset(4, 4),
            ui.Offset(10, 10),
          ], redPointPaint);
          canvas.drawRawPoints(
            ui.PointMode.points,
            Float32List.fromList(<double>[14, 14]),
            redPointPaint,
          );
        });
        expect(
          mallocSpy.mallocCount,
          0,
          reason: 'Repeated small drawPoints must not call _malloc.',
        );
        expect(mallocSpy.freeCount, 0, reason: 'Repeated small drawPoints must not call _free.');
        expect(calls, hasLength(2));
        expect(calls[0].isCkMalloc, isTrue);
        expect(calls[0].isFloat32Array, isTrue);
        expect(calls[0].length, 4);
        expect(calls[0].values, <double>[4, 4, 10, 10]);
        expect(calls[1].isCkMalloc, isTrue);
        expect(calls[1].isFloat32Array, isTrue);
        expect(calls[1].length, 2);
        expect(calls[1].values, <double>[14, 14]);
        expect(calls[0].byteOffset, calls[1].byteOffset);

        // Growth past initial 256-float capacity to 600 floats frees old and allocates once.
        final grownPoints = Float32List(600);
        for (var i = 0; i < 299; i++) {
          grownPoints[i * 2] = 4;
          grownPoints[i * 2 + 1] = 4;
        }
        grownPoints[598] = 24;
        grownPoints[599] = 24;

        calls.clear();
        mallocSpy.reset();
        late int grow600Mallocs;
        late int grow600Frees;
        late _TypedArraySnapshot grow600Call;
        final _PixelReader grownPixels = await _renderPixels(32, 32, (canvas) {
          canvas.drawRawPoints(ui.PointMode.points, grownPoints, redPointPaint);
          grow600Mallocs = mallocSpy.mallocCount;
          grow600Frees = mallocSpy.freeCount;
          grow600Call = calls.single;
        });
        expect(grow600Mallocs, 1);
        expect(grow600Frees, 1, reason: 'Growing must free the old WASM allocation.');
        expect(grow600Call.isCkMalloc, isTrue);
        expect(grow600Call.length, 600);
        expect(grownPixels(4, 4), _rgba(_kRed));
        expect(
          grownPixels(24, 24),
          _rgba(_kRed),
          reason: 'Last point of 600-float list must render.',
        );
        expect(grownPixels(14, 14), _rgba(_kTransparent));

        // Repeat 600-float call reuses grown buffer with zero allocations.
        calls.clear();
        mallocSpy.reset();
        _record((canvas) => canvas.drawRawPoints(ui.PointMode.points, grownPoints, redPointPaint));
        expect(mallocSpy.mallocCount, 0);
        expect(mallocSpy.freeCount, 0);
        expect(calls.single.isCkMalloc, isTrue);
        expect(calls.single.length, 600);
        expect(calls.single.byteOffset, grow600Call.byteOffset);

        // Shrink immediately to 4 floats while trailing memory still holds (24, 24).
        calls.clear();
        mallocSpy.reset();
        late int shrinkMallocs;
        late int shrinkFrees;
        late _TypedArraySnapshot shrinkCall;
        final _PixelReader shrinkPixels = await _renderPixels(32, 32, (canvas) {
          canvas.drawRawPoints(
            ui.PointMode.points,
            Float32List.fromList(<double>[4, 24, 14, 14]),
            bluePointPaint,
          );
          shrinkMallocs = mallocSpy.mallocCount;
          shrinkFrees = mallocSpy.freeCount;
          shrinkCall = calls.single;
        });
        expect(shrinkMallocs, 0);
        expect(shrinkFrees, 0);
        expect(shrinkCall.isCkMalloc, isTrue);
        expect(shrinkCall.length, 4);
        expect(shrinkCall.byteOffset, grow600Call.byteOffset);
        expect(shrinkPixels(4, 24), _rgba(_kBlue));
        expect(shrinkPixels(14, 14), _rgba(_kBlue));
        expect(
          shrinkPixels(24, 24),
          _rgba(_kTransparent),
          reason: 'Stale trailing coordinates must not draw.',
        );
        expect(shrinkPixels(4, 4), _rgba(_kTransparent));

        // Grow to exact cap (8192 floats): hits toJsTypedArray() path with _ck == true.
        const kMaxFloats = 8192;
        final capPoints = Float32List(kMaxFloats)..fillRange(0, kMaxFloats - 2, 4);
        capPoints[kMaxFloats - 2] = 24;
        capPoints[kMaxFloats - 1] = 24;

        late _TypedArraySnapshot capFirst;
        final _PixelReader capPixels = await _renderPixels(32, 32, (canvas) {
          calls.clear();
          mallocSpy.reset();
          canvas.drawRawPoints(ui.PointMode.points, capPoints, redPointPaint);
          expect(mallocSpy.mallocCount, 1);
          expect(mallocSpy.freeCount, 1);
          capFirst = calls.single;
          expect(capFirst.isCkMalloc, isTrue);
          expect(capFirst.length, kMaxFloats);

          calls.clear();
          mallocSpy.reset();
          canvas.drawRawPoints(ui.PointMode.points, capPoints, redPointPaint);
          expect(mallocSpy.mallocCount, 0);
          expect(mallocSpy.freeCount, 0);
          expect(calls.single.byteOffset, capFirst.byteOffset);
        });
        expect(capPixels(4, 4), _rgba(_kRed));
        expect(capPixels(24, 24), _rgba(_kRed));
        expect(capPixels(14, 14), _rgba(_kTransparent));

        // Oversized (10000 floats): fallback renders accurately without replacing scratch.
        final oversizedPoints = Float32List(10000)..fillRange(0, 9998, 4);
        oversizedPoints[9998] = 20;
        oversizedPoints[9999] = 12;
        final _PixelReader oversizedPixels = await _renderPixels(32, 32, (canvas) {
          calls.clear();
          mallocSpy.reset();
          canvas.drawRawPoints(ui.PointMode.points, oversizedPoints, bluePointPaint);
          expect(calls.single.isCkMalloc, isFalse);
          expect(calls.single.length, 10000);
          expect(mallocSpy.freeCount, mallocSpy.mallocCount);
        });
        expect(oversizedPixels(4, 4), _rgba(_kBlue));
        expect(oversizedPixels(20, 12), _rgba(_kBlue));
        expect(oversizedPixels(24, 24), _rgba(_kTransparent));

        // Subsequent small call still reuses the cached 8192-float scratch buffer.
        final _PixelReader afterFallbackPixels = await _renderPixels(32, 32, (canvas) {
          calls.clear();
          mallocSpy.reset();
          canvas.drawRawPoints(
            ui.PointMode.points,
            Float32List.fromList(<double>[12, 24, 24, 4]),
            greenPointPaint,
          );
          expect(mallocSpy.mallocCount, 0);
          expect(mallocSpy.freeCount, 0);
          expect(calls.single.isCkMalloc, isTrue);
          expect(calls.single.length, 4);
          expect(calls.single.byteOffset, capFirst.byteOffset);
        });
        expect(afterFallbackPixels(12, 24), _rgba(_kGreen));
        expect(afterFallbackPixels(24, 4), _rgba(_kGreen));
        expect(afterFallbackPixels(4, 4), _rgba(_kTransparent));
        expect(afterFallbackPixels(20, 12), _rgba(_kTransparent));
      },
    );

    test('recovers from WASM linear memory growth without detached scratch buffers', () async {
      final redPaint = ui.Paint()..color = _kRed;
      final ui.Paint greenPointPaint = _pointPaint(_kGreen);
      final nineSlicePaint = ui.Paint()..filterQuality = ui.FilterQuality.none;
      const centerRect = ui.Rect.fromLTRB(4, 4, 8, 8);
      final ui.Image nineSlice = await _createNineSliceImage();

      // Warm up every CanvasKit.Malloc-backed scratch buffer before growing memory.
      _record((warmupCanvas) {
        warmupCanvas
          ..clipRect(const ui.Rect.fromLTRB(0, 0, 24, 24))
          ..saveLayer(const ui.Rect.fromLTRB(0, 0, 12, 12), redPaint)
          ..restore()
          ..drawRRect(_rrect(0, 0, 8, 8, 2), redPaint)
          ..drawDRRect(_rrect(0, 0, 8, 8, 2), _rrect(2, 2, 6, 6, 1), redPaint)
          ..transform(_translateM4(1, 1))
          ..drawRawPoints(
            ui.PointMode.points,
            Float32List.fromList(<double>[2, 2]),
            greenPointPaint,
          )
          ..drawImageNine(
            nineSlice,
            centerRect,
            const ui.Rect.fromLTRB(0, 0, 12, 12),
            nineSlicePaint,
          );
        (warmupCanvas as EngineCanvas).quickReject(const ui.Rect.fromLTRB(0, 0, 4, 4));
      }, bounds: const ui.Rect.fromLTRB(0, 0, 24, 24));

      // Grow CanvasKit WASM linear memory until existing ArrayBuffer views detach.
      final SkFloat32List probe = mallocFloat32List(4);
      final JSObject beforeView = probe.toJsTypedArray();
      JSAny currentBuffer() => probe.toJsTypedArray().getProperty<JSAny>('buffer'.toJS);
      final JSAny beforeBuffer = beforeView.getProperty<JSAny>('buffer'.toJS);
      final chunks = <SkFloat32List>[];
      try {
        for (var i = 0; i < 64 && beforeBuffer.strictEquals(currentBuffer()).toDart; i++) {
          chunks.add(mallocFloat32List(1024 * 1024));
        }
        expect(beforeBuffer.strictEquals(currentBuffer()).toDart, isFalse);
        expect((beforeView['byteLength']! as JSNumber).toDartInt, 0);
      } finally {
        for (var i = 0; i < chunks.length; i++) {
          free(chunks[i]);
        }
        free(probe);
      }

      // Exercise every malloc-backed scratch op after growth and verify exact output.
      final Float64List translateBy4 = _translateM4(4, 4);
      final _PixelReader pixels = await _renderPixels(24, 24, (canvas) {
        canvas.clipRect(const ui.Rect.fromLTRB(2, 2, 22, 22));
        expect(canvas.getDestinationClipBounds(), const ui.Rect.fromLTRB(2, 2, 22, 22));
        expect(
          (canvas as EngineCanvas).quickReject(const ui.Rect.fromLTRB(23, 23, 24, 24)),
          isTrue,
        );
        expect(canvas.quickReject(const ui.Rect.fromLTRB(4, 4, 10, 10)), isFalse);
        canvas
          ..save()
          ..transform(translateBy4);
        expect(canvas.getTransform(), translateBy4);
        const blueFilter = ui.ColorFilter.mode(_kBlue, ui.BlendMode.srcIn);
        canvas
          ..saveLayer(const ui.Rect.fromLTRB(0, 0, 10, 10), ui.Paint()..colorFilter = blueFilter)
          ..drawRRect(_rrect(0, 0, 10, 10, 2), redPaint)
          ..restore()
          ..restore()
          ..drawDRRect(_rrect(14, 2, 22, 10, 1), _rrect(16, 4, 20, 8, 1), redPaint)
          ..drawImageNine(
            nineSlice,
            centerRect,
            const ui.Rect.fromLTRB(2, 12, 14, 24),
            nineSlicePaint,
          )
          ..drawRawPoints(
            ui.PointMode.points,
            Float32List.fromList(<double>[19, 19]),
            greenPointPaint,
          );
      });
      expect(pixels(9, 9), _rgba(_kBlue));
      expect(pixels(15, 6), _rgba(_kRed));
      expect(pixels(18, 6), _rgba(_kTransparent));
      expect(pixels(4, 14), _rgba(_kRed));
      expect(pixels(8, 18), _rgba(_kWhite));
      expect(pixels(19, 19), _rgba(_kGreen));
      expect(pixels(0, 0), _rgba(_kTransparent));
    });

    test('drawRawPoints and transform respect non-zero typed-data view offsets', () async {
      final ui.Paint redPointPaint = _pointPaint(_kRed);
      final backingPoints = Float32List(12)..fillRange(0, 12, 2);
      backingPoints.setRange(4, 8, <double>[12, 12, 20, 20]);
      final pointsView = Float32List.sublistView(backingPoints, 4, 8);

      final backingOversized = Float32List(10008)..fillRange(0, 10008, 2);
      backingOversized.fillRange(4, 10002, 16);
      backingOversized[10002] = 22;
      backingOversized[10003] = 8;
      final oversizedView = Float32List.sublistView(backingOversized, 4, 10004);
      expect(pointsView.offsetInBytes, 16);
      expect(oversizedView.offsetInBytes, 16);

      final calls = <_TypedArraySnapshot>[];
      _spyCanvasMethod('drawPoints', 3, (args) => calls.add(_TypedArraySnapshot.fromJs(args[1])));

      final _PixelReader smallPixels = await _renderPixels(28, 28, (canvas) {
        canvas.drawRawPoints(ui.PointMode.points, pointsView, redPointPaint);
      });
      expect(calls.single.values, <double>[12, 12, 20, 20]);
      expect(smallPixels(12, 12), _rgba(_kRed));
      expect(smallPixels(20, 20), _rgba(_kRed));
      expect(smallPixels(2, 2), _rgba(_kTransparent));

      calls.clear();
      final _PixelReader oversizedPixels = await _renderPixels(28, 28, (canvas) {
        canvas.drawRawPoints(ui.PointMode.points, oversizedView, redPointPaint);
      });
      expect(calls.single.length, 10000);
      expect(oversizedPixels(16, 16), _rgba(_kRed));
      expect(oversizedPixels(22, 8), _rgba(_kRed));
      expect(oversizedPixels(2, 2), _rgba(_kTransparent));

      final backingMatrix = Float64List(24)..fillRange(0, 24, 99);
      const expectedMatrix = <double>[2, 0, 0, 0, 0, 3, 0, 0, 0, 0, 1, 0, 6, 8, 0, 1];
      backingMatrix.setRange(4, 20, expectedMatrix);
      final matrixView = Float64List.sublistView(backingMatrix, 4, 20);
      expect(matrixView.offsetInBytes, 32);

      final _PixelReader matrixPixels = await _renderPixels(28, 28, (canvas) {
        canvas.transform(matrixView);
        expect(canvas.getTransform(), expectedMatrix);
        canvas.drawRect(const ui.Rect.fromLTRB(0, 0, 4, 4), ui.Paint()..color = _kBlue);
      });
      expect(matrixPixels(10, 14), _rgba(_kBlue));
      expect(matrixPixels(2, 2), _rgba(_kTransparent));
      expect(matrixPixels(16, 14), _rgba(_kTransparent));
    });

    test('saveLayer and saveLayerWithFilter pass null bounds rather than stale scratch', () async {
      final redPaint = ui.Paint()..color = _kRed;
      final saveBoundsArgs = <JSAny?>[];
      _spyCanvasMethod('saveLayer', 5, (args) => saveBoundsArgs.add(args[1]));

      final _PixelReader pixels = await _renderPixels(24, 24, (canvas) {
        const blueFilter = ui.ColorFilter.mode(_kBlue, ui.BlendMode.srcIn);
        const greenFilter = ui.ColorFilter.mode(_kGreen, ui.BlendMode.srcIn);
        canvas
          ..save()
          ..clipRect(const ui.Rect.fromLTRB(0, 0, 1, 1))
          ..restore()
          ..saveLayer(null, ui.Paint()..colorFilter = blueFilter)
          ..drawPaint(redPaint)
          ..restore();
        (canvas as LayerCanvas).saveLayerWithFilter(null, ui.Paint(), greenFilter);
        canvas.restore();
      });
      expect(saveBoundsArgs, <JSAny?>[null, null]);
      expect(pixels(18, 18), _rgba(_kGreen));
    });

    test('handles negative, zero-size, and inverted rects and degenerate rrects', () async {
      final redPaint = ui.Paint()..color = _kRed;
      final bluePaint = ui.Paint()..color = _kBlue;

      final _PixelReader pixels = await _renderPixels(24, 24, (canvas) {
        final ui.RRect identicalRRect = _rrect(0, 0, 6, 6, 2);
        canvas
          ..save()
          ..translate(12, 12)
          ..drawRect(const ui.Rect.fromLTRB(-10, -10, -4, -4), redPaint)
          ..drawRect(ui.Rect.zero, bluePaint)
          ..drawOval(ui.Rect.zero, bluePaint)
          ..drawArc(ui.Rect.zero, 0, math.pi, true, bluePaint)
          ..drawRRect(ui.RRect.zero, bluePaint)
          ..drawDRRect(identicalRRect, identicalRRect, bluePaint)
          ..restore()
          ..drawRect(const ui.Rect.fromLTRB(22, 22, 14, 14), bluePaint)
          ..save()
          ..clipRect(const ui.Rect.fromLTRB(10, 10, 10, 10));
        expect(canvas.getDestinationClipBounds().isEmpty, isTrue);
        expect((canvas as EngineCanvas).quickReject(const ui.Rect.fromLTRB(0, 0, 24, 24)), isTrue);
        canvas.restore();
      });
      expect(pixels(5, 5), _rgba(_kRed));
      expect(pixels(18, 18), _rgba(_kBlue));
      expect(pixels(14, 4), _rgba(_kTransparent));
    });

    test('concurrent canvases sharing static scratch buffers remain isolated', () async {
      final redPaint = ui.Paint()..color = _kRed;
      final bluePaint = ui.Paint()..color = _kBlue;
      final recorderA = ui.PictureRecorder();
      final recorderB = ui.PictureRecorder();
      final canvasA = ui.Canvas(recorderA, const ui.Rect.fromLTRB(0, 0, 24, 24));
      final canvasB = ui.Canvas(recorderB, const ui.Rect.fromLTRB(0, 0, 24, 24));

      final Float64List matrixA = _translateM4(2, 2);
      final Float64List matrixB = _translateM4(12, 12);
      final ui.RRect roundedSquare = _rrect(0, 0, 10, 10, 1);
      final ui.RRect ringOuter = _rrect(2, 2, 9, 9, 0.5);
      final ui.RRect ringInner = _rrect(4, 4, 7, 7);

      canvasA.transform(matrixA);
      canvasB.transform(matrixB);
      canvasA.clipRect(const ui.Rect.fromLTRB(0, 0, 10, 10));
      canvasB.clipRect(const ui.Rect.fromLTRB(0, 0, 10, 10));
      canvasA.drawRRect(roundedSquare, redPaint);
      canvasB.drawRRect(roundedSquare, bluePaint);
      canvasA.drawDRRect(ringOuter, ringInner, ui.Paint()..color = _kGreen);
      canvasB.drawDRRect(ringOuter, ringInner, ui.Paint()..color = _kYellow);

      expect(canvasA.getTransform(), matrixA);
      expect(canvasB.getTransform(), matrixB);
      expect(canvasA.getDestinationClipBounds(), const ui.Rect.fromLTRB(2, 2, 12, 12));
      expect(canvasB.getDestinationClipBounds(), const ui.Rect.fromLTRB(12, 12, 22, 22));

      final _PixelReader pixelsA = await _rasterizePicture(recorderA.endRecording(), 24, 24);
      final _PixelReader pixelsB = await _rasterizePicture(recorderB.endRecording(), 24, 24);
      expect(pixelsA(3, 7), _rgba(_kRed));
      expect(pixelsA(5, 7), _rgba(_kGreen));
      expect(pixelsA(7, 7), _rgba(_kRed));
      expect(pixelsA(17, 17), _rgba(_kTransparent));

      expect(pixelsB(13, 17), _rgba(_kBlue));
      expect(pixelsB(15, 17), _rgba(_kYellow));
      expect(pixelsB(17, 17), _rgba(_kBlue));
      expect(pixelsB(7, 7), _rgba(_kTransparent));
    });
  });
}
