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

const ui.Color _kRed = ui.Color(0xFFFF0000);
const ui.Color _kGreen = ui.Color(0xFF00FF00);
const ui.Color _kBlue = ui.Color(0xFF0000FF);
const ui.Color _kYellow = ui.Color(0xFFFFFF00);
const ui.Color _kTransparent = ui.Color(0x00000000);

int _rgba(ui.Color color) {
  final int argb = color.toARGB32();
  return (((argb & 0x00FFFFFF) << 8) | ((argb >>> 24) & 0xFF)).toUnsigned(32);
}

/// Records calls to `flutterCanvasKit._malloc` and `flutterCanvasKit._free`,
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
      spy.frees.add((ptr! as JSNumber).toDartInt);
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

  /// The pointers passed to `_free`, in call order.
  final List<int> frees = <int>[];

  void reset() {
    mallocCount = 0;
    frees.clear();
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
    required this.byteOffset,
    required this.values,
  });

  factory _TypedArraySnapshot.fromJs(JSAny? arg) {
    expect(arg, isNotNull, reason: 'Expected a non-null JS typed array argument.');
    final obj = arg! as JSObject;
    final JSAny? ckMarker = obj['_ck'];
    final bool isFloat32 = obj.instanceOfString('Float32Array');
    final bool isInt32 = obj.instanceOfString('Int32Array');
    return _TypedArraySnapshot(
      raw: obj,
      isCkMalloc: ckMarker != null && ckMarker.isA<JSBoolean>() && (ckMarker as JSBoolean).toDart,
      isFloat32Array: isFloat32,
      isInt32Array: isInt32,
      byteOffset: (obj['byteOffset']! as JSNumber).toDartInt,
      values: isFloat32
          ? List<double>.of((obj as JSFloat32Array).toDart)
          : isInt32
          ? <double>[for (final int v in (obj as JSInt32Array).toDart) v.toDouble()]
          : const <double>[],
    );
  }

  /// The JS object itself, for identity checks.
  final JSObject raw;

  /// Whether the array is tagged `_ck`, i.e. backed by a `CanvasKit.Malloc`
  /// allocation that CanvasKit reads in place instead of copying.
  final bool isCkMalloc;
  final bool isFloat32Array;
  final bool isInt32Array;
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

/// Expects [calls], the snapshots of one argument over two consecutive calls,
/// to be the same plain (not `CanvasKit.Malloc`) JS typed array, holding
/// `values[i]` at the time of the i-th call.
void _expectReusedPlainArray(
  List<_TypedArraySnapshot> calls, {
  required String label,
  required List<List<double>> values,
  bool isInt32 = false,
}) {
  expect(calls, hasLength(2), reason: '$label must reach CanvasKit once per call.');
  for (final (int i, _TypedArraySnapshot call) in calls.indexed) {
    expect(call.isCkMalloc, isFalse, reason: '$label must not be a CanvasKit.Malloc buffer.');
    expect(
      isInt32 ? call.isInt32Array : call.isFloat32Array,
      isTrue,
      reason: '$label must be ${isInt32 ? 'an Int32Array' : 'a Float32Array'}.',
    );
    expect(call.values, values[i], reason: '$label values on call $i.');
  }
  expect(
    calls[0].raw.strictEquals(calls[1].raw).toDart,
    isTrue,
    reason: '$label must be the same JS typed array on every call.',
  );
}

void _record(
  void Function(ui.Canvas canvas) draw, {
  ui.Rect bounds = const ui.Rect.fromLTRB(0, 0, 32, 32),
}) {
  final recorder = ui.PictureRecorder();
  draw(ui.Canvas(recorder, bounds));
  recorder.endRecording().dispose();
}

/// Rasterizes what [draw] paints and returns the picture as an image.
Future<ui.Image> _renderImage(int width, int height, void Function(ui.Canvas canvas) draw) async {
  final recorder = ui.PictureRecorder();
  draw(ui.Canvas(recorder, ui.Rect.fromLTRB(0, 0, width.toDouble(), height.toDouble())));
  final ui.Picture picture = recorder.endRecording();
  final ui.Image image = await picture.toImage(width, height);
  picture.dispose();
  return image;
}

/// Draws [points] with `ui.Canvas.drawRawPoints` and returns a snapshot of the
/// typed array that reached `Canvas.prototype.drawPoints`, or null if CanvasKit
/// was not called.
_TypedArraySnapshot? _drawRawPoints(Float32List points) {
  _TypedArraySnapshot? received;
  final void Function() restoreSpy = _spyCanvasMethod(
    'drawPoints',
    3,
    (args) => received = _TypedArraySnapshot.fromJs(args[1]),
  );
  _record((canvas) => canvas.drawRawPoints(ui.PointMode.points, points, ui.Paint()));
  restoreSpy();
  return received;
}

/// Coordinates that differ between any two lengths used in a test, so stale
/// scratch contents never match the expected values.
Float32List _testPoints(int length) => Float32List.fromList(<double>[
  for (var i = 0; i < length; i++) (i % 251 + length % 13).toDouble(),
]);

List<double> _ltrb(ui.Rect r) => <double>[r.left, r.top, r.right, r.bottom];

/// A rounded rect whose 12 components are all different.
ui.RRect _rrect(double l, double t, double r, double b, double radius) =>
    ui.RRect.fromLTRBAndCorners(
      l,
      t,
      r,
      b,
      topLeft: ui.Radius.elliptical(radius, radius + 1),
      topRight: ui.Radius.elliptical(radius + 2, radius + 3),
      bottomRight: ui.Radius.elliptical(radius + 4, radius + 5),
      bottomLeft: ui.Radius.elliptical(radius + 6, radius + 7),
    );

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

// Inputs of the two consecutive calls that each scratch-buffer test makes.
const List<ui.Rect> _kRects = <ui.Rect>[
  ui.Rect.fromLTRB(2, 3, 18, 19),
  ui.Rect.fromLTRB(4, 5, 22, 23),
];
const List<ui.Rect> _kNineSliceCenters = <ui.Rect>[
  ui.Rect.fromLTRB(4, 5, 8, 9),
  ui.Rect.fromLTRB(3, 4, 10, 11),
];
final List<ui.RRect> _rrects = <ui.RRect>[_rrect(1, 2, 22, 23, 1), _rrect(0, 1, 23, 24, 2)];
final List<ui.RRect> _innerRRects = <ui.RRect>[
  _rrect(6, 7, 18, 19, 0.5),
  _rrect(5, 6, 19, 20, 0.25),
];
const List<List<double>> _kMatricesColumnMajor = <List<double>>[
  <double>[11, 21, 31, 41, 12, 22, 32, 42, 13, 23, 33, 43, 14, 24, 34, 44],
  <double>[2, 0, 0, 0, 1, 3, 0, 0, 0, 0, 1, 0, 10, 20, 0, 1],
];
const List<List<double>> _kMatricesRowMajor = <List<double>>[
  <double>[11, 12, 13, 14, 21, 22, 23, 24, 31, 32, 33, 34, 41, 42, 43, 44],
  <double>[2, 1, 0, 10, 0, 3, 0, 20, 0, 0, 1, 0, 0, 0, 0, 1],
];

/// A typed-array argument that a [_ScratchOp] hands to CanvasKit at position
/// [index], holding `values[i]` on the i-th call.
typedef _ScratchArg = ({int index, bool isInt32, List<List<double>> values});

/// A canvas operation whose fixed-size arguments go through scratch buffers.
///
/// [invoke] performs the operation with the i-th set of inputs, which reaches
/// `Canvas.prototype.<method>` with [arity] arguments.
typedef _ScratchOp = ({
  String name,
  String method,
  int arity,
  List<_ScratchArg> args,
  void Function(ui.Canvas canvas, int i) invoke,
});

_ScratchArg _rectArg(int index) =>
    (index: index, isInt32: false, values: _kRects.map(_ltrb).toList());

_ScratchArg _rrectArg(int index, List<ui.RRect> rrects) =>
    (index: index, isInt32: false, values: rrects.map(_rrectValues).toList());

void testMain() {
  group('CkCanvas', () {
    setUpCanvasKitTest();

    // A 16x16 image with one color per 8x8 quadrant.
    late ui.Image quadrants;
    setUpAll(() async {
      quadrants = await _renderImage(16, 16, (ui.Canvas canvas) {
        canvas.drawRect(const ui.Rect.fromLTRB(0, 0, 8, 8), ui.Paint()..color = _kRed);
        canvas.drawRect(const ui.Rect.fromLTRB(8, 0, 16, 8), ui.Paint()..color = _kGreen);
        canvas.drawRect(const ui.Rect.fromLTRB(0, 8, 8, 16), ui.Paint()..color = _kBlue);
        canvas.drawRect(const ui.Rect.fromLTRB(8, 8, 16, 16), ui.Paint()..color = _kYellow);
      });
    });
    tearDownAll(() => quadrants.dispose());

    const backdropFilter = ui.ColorFilter.mode(_kGreen, ui.BlendMode.srcIn);
    final scratchOps = <_ScratchOp>[
      (
        name: 'clipRect',
        method: 'clipRect',
        arity: 3,
        args: <_ScratchArg>[_rectArg(0)],
        invoke: (canvas, i) => canvas.clipRect(_kRects[i]),
      ),
      (
        name: 'drawRect',
        method: 'drawRect',
        arity: 2,
        args: <_ScratchArg>[_rectArg(0)],
        invoke: (canvas, i) => canvas.drawRect(_kRects[i], ui.Paint()),
      ),
      (
        name: 'drawOval',
        method: 'drawOval',
        arity: 2,
        args: <_ScratchArg>[_rectArg(0)],
        invoke: (canvas, i) => canvas.drawOval(_kRects[i], ui.Paint()),
      ),
      (
        name: 'drawArc',
        method: 'drawArc',
        arity: 5,
        args: <_ScratchArg>[_rectArg(0)],
        invoke: (canvas, i) => canvas.drawArc(_kRects[i], 0, math.pi / 2, true, ui.Paint()),
      ),
      (
        name: 'saveLayer',
        method: 'saveLayer',
        arity: 2,
        args: <_ScratchArg>[_rectArg(1)],
        invoke: (canvas, i) {
          canvas.saveLayer(_kRects[i], ui.Paint());
          canvas.restore();
        },
      ),
      (
        name: 'saveLayerWithFilter',
        method: 'saveLayer',
        arity: 5,
        args: <_ScratchArg>[_rectArg(1)],
        invoke: (canvas, i) {
          (canvas as LayerCanvas).saveLayerWithFilter(_kRects[i], ui.Paint(), backdropFilter);
          canvas.restore();
        },
      ),
      (
        name: 'quickReject',
        method: 'quickReject',
        arity: 1,
        args: <_ScratchArg>[_rectArg(0)],
        invoke: (canvas, i) => (canvas as EngineCanvas).quickReject(_kRects[i]),
      ),
      (
        name: 'clipRRect',
        method: 'clipRRect',
        arity: 3,
        args: <_ScratchArg>[_rrectArg(0, _rrects)],
        invoke: (canvas, i) => canvas.clipRRect(_rrects[i]),
      ),
      (
        name: 'drawRRect',
        method: 'drawRRect',
        arity: 2,
        args: <_ScratchArg>[_rrectArg(0, _rrects)],
        invoke: (canvas, i) => canvas.drawRRect(_rrects[i], ui.Paint()),
      ),
      (
        name: 'drawDRRect',
        method: 'drawDRRect',
        arity: 3,
        args: <_ScratchArg>[_rrectArg(0, _rrects), _rrectArg(1, _innerRRects)],
        invoke: (canvas, i) => canvas.drawDRRect(_rrects[i], _innerRRects[i], ui.Paint()),
      ),
      (
        name: 'transform',
        method: 'concat',
        arity: 1,
        args: <_ScratchArg>[(index: 0, isInt32: false, values: _kMatricesRowMajor)],
        invoke: (canvas, i) => canvas.transform(Float64List.fromList(_kMatricesColumnMajor[i])),
      ),
      (
        name: 'drawImageNine',
        method: 'drawImageNine',
        arity: 5,
        args: <_ScratchArg>[
          (index: 1, isInt32: true, values: _kNineSliceCenters.map(_ltrb).toList()),
          _rectArg(2),
        ],
        invoke: (canvas, i) =>
            canvas.drawImageNine(quadrants, _kNineSliceCenters[i], _kRects[i], ui.Paint()),
      ),
    ];

    for (final op in scratchOps) {
      test('${op.name} passes the same plain typed arrays to CanvasKit on every call', () {
        final mallocSpy = _MallocSpy.install();
        final calls = <List<_TypedArraySnapshot>>[];
        _spyCanvasMethod(op.method, op.arity, (args) {
          calls.add(<_TypedArraySnapshot>[
            for (final _ScratchArg arg in op.args) _TypedArraySnapshot.fromJs(args[arg.index]),
          ]);
        });

        _record((canvas) {
          // Leaves the inputs of the second call in the scratch buffers, so
          // the first measured call has to overwrite them.
          op.invoke(canvas, 1);
          calls.clear();
          mallocSpy.reset();

          op.invoke(canvas, 0);
          op.invoke(canvas, 1);
          expect(mallocSpy.mallocCount, 0, reason: '${op.name} must not call _malloc.');
          expect(mallocSpy.frees, isEmpty, reason: '${op.name} must not call _free.');
        });

        expect(calls, hasLength(2));
        for (final (int a, _ScratchArg arg) in op.args.indexed) {
          _expectReusedPlainArray(
            <_TypedArraySnapshot>[calls[0][a], calls[1][a]],
            label: '${op.name} argument ${arg.index}',
            values: arg.values,
            isInt32: arg.isInt32,
          );
        }
        if (op.args.length == 2) {
          expect(
            calls[0][0].raw.strictEquals(calls[0][1].raw).toDart,
            isFalse,
            reason: 'The two ${op.name} arguments must not share one scratch buffer.',
          );
        }
      });
    }

    for (final (ui.FilterQuality quality, String method) in <(ui.FilterQuality, String)>[
      (ui.FilterQuality.low, 'drawImageRectOptions'),
      (ui.FilterQuality.high, 'drawImageRectCubic'),
    ]) {
      test('drawImageRect passes two distinct reused plain rects to $method', () async {
        final mallocSpy = _MallocSpy.install();
        final srcCalls = <_TypedArraySnapshot>[];
        final dstCalls = <_TypedArraySnapshot>[];
        _spyCanvasMethod(method, 6, (args) {
          srcCalls.add(_TypedArraySnapshot.fromJs(args[1]));
          dstCalls.add(_TypedArraySnapshot.fromJs(args[2]));
        });

        final paint = ui.Paint()..filterQuality = quality;
        const srcRed = ui.Rect.fromLTRB(0, 0, 8, 8);
        const srcGreen = ui.Rect.fromLTRB(8, 0, 16, 8);
        const srcBlue = ui.Rect.fromLTRB(0, 8, 8, 16);
        const dst1 = ui.Rect.fromLTRB(2, 2, 10, 10);
        const dst2 = ui.Rect.fromLTRB(12, 12, 20, 20);

        // CanvasKit ignores the pointer of these two rects and reads its own
        // scratch copies, which this call leaves pointing at the red quadrant.
        // Passing `CanvasKit.Malloc` buffers below would skip the copy and draw
        // the red quadrant again.
        _record((canvas) => canvas.drawImageRect(quadrants, srcRed, srcRed, paint));
        srcCalls.clear();
        dstCalls.clear();
        mallocSpy.reset();

        late int mallocs;
        late int frees;
        final ui.Image image = await _renderImage(24, 24, (canvas) {
          canvas.drawImageRect(quadrants, srcGreen, dst1, paint);
          canvas.drawImageRect(quadrants, srcBlue, dst2, paint);
          mallocs = mallocSpy.mallocCount;
          frees = mallocSpy.frees.length;
        });
        final ByteData pixels = (await image.toByteData())!;
        image.dispose();
        int pixelAt(int x, int y) => pixels.getUint32((y * 24 + x) * 4);

        expect(mallocs, 0, reason: '$method must not call _malloc.');
        expect(frees, 0, reason: '$method must not call _free.');
        _expectReusedPlainArray(
          srcCalls,
          label: '$method src',
          values: <List<double>>[_ltrb(srcGreen), _ltrb(srcBlue)],
        );
        _expectReusedPlainArray(
          dstCalls,
          label: '$method dst',
          values: <List<double>>[_ltrb(dst1), _ltrb(dst2)],
        );
        expect(
          srcCalls[0].raw.strictEquals(dstCalls[0].raw).toDart,
          isFalse,
          reason: '$method src and dst must not share one scratch buffer.',
        );
        expect(pixelAt(6, 6), _rgba(_kGreen), reason: '$method dst1 center.');
        expect(pixelAt(16, 16), _rgba(_kBlue), reason: '$method dst2 center.');
        expect(pixelAt(0, 0), _rgba(_kTransparent), reason: '$method outside both rects.');
        expect(pixelAt(16, 6), _rgba(_kTransparent), reason: '$method outside both rects.');
      });
    }

    test('getDestinationClipBounds reuses one plain Int32Array output buffer', () {
      final mallocSpy = _MallocSpy.install();
      final outputs = <_TypedArraySnapshot>[];
      _spyCanvasMethod(
        'getDeviceClipBounds',
        1,
        (args) => outputs.add(_TypedArraySnapshot.fromJs(args[0])),
      );

      _record((canvas) {
        canvas.clipRect(const ui.Rect.fromLTRB(0, 0, 100, 100));
        canvas.getDestinationClipBounds();
        outputs.clear();
        mallocSpy.reset();

        canvas.clipRect(const ui.Rect.fromLTRB(10, 12, 50, 60));
        expect(canvas.getDestinationClipBounds(), const ui.Rect.fromLTRB(10, 12, 50, 60));
        canvas.clipRect(const ui.Rect.fromLTRB(15, 20, 40, 45));
        expect(canvas.getDestinationClipBounds(), const ui.Rect.fromLTRB(15, 20, 40, 45));
        expect(mallocSpy.mallocCount, 0);
        expect(mallocSpy.frees, isEmpty);
      }, bounds: const ui.Rect.fromLTRB(0, 0, 100, 100));

      expect(outputs, hasLength(2));
      expect(outputs[0].isInt32Array, isTrue);
      expect(outputs[0].isCkMalloc, isFalse);
      expect(outputs[0].values, hasLength(4));
      expect(
        outputs[0].raw.strictEquals(outputs[1].raw).toDart,
        isTrue,
        reason: 'getDestinationClipBounds must reuse the same Int32Array output buffer.',
      );
    });

    test('saveLayer and saveLayerWithFilter pass null bounds rather than stale scratch', () {
      final variants = <({int arity, void Function(ui.Canvas canvas) saveLayer})>[
        (arity: 2, saveLayer: (canvas) => canvas.saveLayer(null, ui.Paint())),
        (
          arity: 5,
          saveLayer: (canvas) =>
              (canvas as LayerCanvas).saveLayerWithFilter(null, ui.Paint(), backdropFilter),
        ),
      ];

      for (final variant in variants) {
        final boundsArgs = <JSAny?>[];
        final void Function() restoreSpy = _spyCanvasMethod(
          'saveLayer',
          variant.arity,
          (args) => boundsArgs.add(args[1]),
        );
        _record((canvas) {
          // Leaves a rect in the scratch buffer that saveLayer bounds share.
          canvas.clipRect(const ui.Rect.fromLTRB(0, 0, 1, 1));
          variant.saveLayer(canvas);
          canvas.restore();
        });
        restoreSpy();
        expect(boundsArgs, <JSAny?>[null], reason: '${variant.arity}-argument saveLayer bounds.');
      }
    });

    test('drawRawPoints and transform respect non-zero typed-data view offsets', () {
      // 4 floats fit the points scratch buffer, 8194 take the fallback path.
      for (final length in <int>[4, 8194]) {
        final backing = Float32List(length + 8)..fillRange(0, length + 8, -1);
        backing.setRange(4, 4 + length, _testPoints(length));
        final pointsView = Float32List.sublistView(backing, 4, 4 + length);

        final _TypedArraySnapshot call = _drawRawPoints(pointsView)!;
        expect(call.isCkMalloc, length == 4, reason: '$length floats.');
        expect(call.values, _testPoints(length), reason: '$length floats.');
      }

      final concatCalls = <_TypedArraySnapshot>[];
      _spyCanvasMethod('concat', 1, (args) => concatCalls.add(_TypedArraySnapshot.fromJs(args[0])));
      final backingMatrix = Float64List(24)..fillRange(0, 24, 99);
      backingMatrix.setRange(4, 20, _kMatricesColumnMajor[1]);
      _record((canvas) {
        canvas.transform(Float64List.sublistView(backingMatrix, 4, 20));
        expect(canvas.getTransform(), _kMatricesColumnMajor[1]);
      });
      expect(concatCalls.single.values, _kMatricesRowMajor[1]);
    });

    test('drawPoints grows its malloced scratch buffer by doubling up to 8192 floats', () {
      // Start without a points buffer, whatever earlier tests (or an earlier
      // run of this test in the same page) drew.
      CkCanvas.debugResetScratchBuffers();
      addTearDown(CkCanvas.debugResetScratchBuffers);
      final mallocSpy = _MallocSpy.install();

      // Each step draws `length` floats and expects `mallocs` allocations. An
      // allocation must free the buffer of the previous step, and a step
      // without one must reuse it.
      final steps = <(String label, int length, int mallocs)>[
        ('The first draw allocates the buffer', 4, 1),
        ('A shorter input reuses the buffer', 2, 0),
        ('The initial capacity is 256 floats', 256, 0),
        ('Exceeding the capacity reallocates once', 258, 1),
        ('Doubling once makes room for 512 floats, not 514', 514, 1),
        ('Shrinking reuses the grown buffer', 4, 0),
        ('The capacity doubles until the input fits', 4098, 1),
        ('Doubling 1024 floats until 4098 fit makes room for 8192', 8192, 0),
      ];
      late _TypedArraySnapshot cached;
      for (final (int i, (String label, int length, int mallocs)) in steps.indexed) {
        final Float32List points = _testPoints(length);
        mallocSpy.reset();
        final _TypedArraySnapshot call = _drawRawPoints(points)!;
        expect(call.isCkMalloc, isTrue, reason: label);
        expect(call.values, points, reason: label);
        expect(mallocSpy.mallocCount, mallocs, reason: label);
        if (mallocs == 0) {
          expect(mallocSpy.frees, isEmpty, reason: label);
          expect(call.byteOffset, cached.byteOffset, reason: label);
        } else {
          expect(mallocSpy.frees, <int>[if (i > 0) cached.byteOffset], reason: label);
        }
        cached = call;
      }

      // `CkCanvas.drawPoints` has no guard of its own against empty input.
      var emptyCalls = 0;
      final void Function() restoreSpy = _spyCanvasMethod('drawPoints', 3, (_) => emptyCalls++);
      _record((canvas) {
        canvas.drawRawPoints(ui.PointMode.points, Float32List(0), ui.Paint());
        canvas.drawPoints(ui.PointMode.points, const <ui.Offset>[], ui.Paint());
      });
      restoreSpy();
      expect(emptyCalls, 0, reason: 'Empty input must not reach CanvasKit.');

      // Above the cap the points bypass the scratch buffer, which stays cached.
      final Float32List oversized = _testPoints(8194);
      mallocSpy.reset();
      final _TypedArraySnapshot fallback = _drawRawPoints(oversized)!;
      expect(fallback.isCkMalloc, isFalse);
      expect(fallback.values, oversized);
      expect(mallocSpy.frees, isNot(contains(cached.byteOffset)));
      mallocSpy.reset();
      final _TypedArraySnapshot afterFallback = _drawRawPoints(_testPoints(4))!;
      expect(afterFallback.isCkMalloc, isTrue);
      expect(afterFallback.byteOffset, cached.byteOffset);
      expect(mallocSpy.mallocCount, 0);
      expect(mallocSpy.frees, isEmpty);

      // Resetting frees the cached buffer once, and only once.
      CkCanvas.debugResetScratchBuffers();
      CkCanvas.debugResetScratchBuffers();
      expect(mallocSpy.frees, <int>[cached.byteOffset]);
      expect(mallocSpy.mallocCount, 0);

      // The next draw starts over from the initial 256-float capacity.
      mallocSpy.reset();
      final _TypedArraySnapshot fresh = _drawRawPoints(_testPoints(4))!;
      expect(fresh.isCkMalloc, isTrue);
      expect(mallocSpy.mallocCount, 1);
      expect(mallocSpy.frees, isEmpty);
      mallocSpy.reset();
      _drawRawPoints(_testPoints(258));
      expect(mallocSpy.mallocCount, 1);
      expect(mallocSpy.frees, <int>[fresh.byteOffset]);
    });

    test('drawPoints keeps using its malloced scratch buffer after WASM memory growth', () {
      // 256 floats fill a new buffer and 2 floats use a subarray of it, so a
      // view of either kind that was kept from here is detached below.
      CkCanvas.debugResetScratchBuffers();
      final _TypedArraySnapshot before = _drawRawPoints(_testPoints(256))!;
      _drawRawPoints(_testPoints(2));
      int byteLengthOf(JSObject typedArray) => (typedArray['byteLength']! as JSNumber).toDartInt;
      final JSAny beforeBuffer = before.raw['buffer']!;

      // Grow CanvasKit's linear memory until the views into it detach.
      final chunks = <SkFloat32List>[];
      try {
        for (var i = 0; i < 64 && byteLengthOf(before.raw) != 0; i++) {
          chunks.add(mallocFloat32List(1024 * 1024));
        }
      } finally {
        for (var i = 0; i < chunks.length; i++) {
          free(chunks[i]);
        }
      }
      expect(byteLengthOf(before.raw), 0, reason: 'Memory growth must detach the earlier view.');

      final mallocSpy = _MallocSpy.install();
      for (final length in <int>[2, 256]) {
        // Reversed, so that they differ from what the buffer already holds.
        final points = Float32List.fromList(_testPoints(length).reversed.toList());
        final _TypedArraySnapshot after = _drawRawPoints(points)!;
        expect(mallocSpy.mallocCount, 0);
        expect(mallocSpy.frees, isEmpty);
        expect(after.isCkMalloc, isTrue);
        expect(after.byteOffset, before.byteOffset);
        expect(after.values, points, reason: '$length floats.');
        expect(after.raw['buffer'].strictEquals(beforeBuffer).toDart, isFalse);
      }
    });

    // Keep this test last. `debugEmulateHotRestart` runs every hot-restart
    // listener of the engine, which also disposes the rasterizer that
    // `Picture.toImage` relies on, and it empties the listener list, so a
    // second emulation in the same page would no longer free anything.
    test('hot restart frees the points scratch buffer and the next drawPoints reallocates', () {
      // The emulation does not reset Dart statics, so the buffer that this
      // test allocates afterwards has no listener left to free it.
      addTearDown(CkCanvas.debugResetScratchBuffers);
      final _TypedArraySnapshot allocated = _drawRawPoints(_testPoints(4))!;
      expect(allocated.isCkMalloc, isTrue);
      final mallocSpy = _MallocSpy.install();

      debugEmulateHotRestart();
      expect(mallocSpy.frees, <int>[
        allocated.byteOffset,
      ], reason: 'Hot restart must free the points scratch buffer exactly once.');
      expect(mallocSpy.mallocCount, 0);

      mallocSpy.reset();
      final Float32List points = _testPoints(6);
      final _TypedArraySnapshot reallocated = _drawRawPoints(points)!;
      expect(mallocSpy.mallocCount, 1);
      expect(mallocSpy.frees, isEmpty);
      expect(reallocated.isCkMalloc, isTrue);
      expect(reallocated.values, points);
    });
  });
}
