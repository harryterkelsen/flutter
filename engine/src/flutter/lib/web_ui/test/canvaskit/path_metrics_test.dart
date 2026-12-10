// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;

import 'common.dart';

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

/// Replaces `flutterCanvasKit.ContourMeasure.prototype[methodName]` with the
/// function returned by [wrap] for the duration of the current test.
///
/// The original method (which may be inherited from the embind base class
/// rather than defined on the `ContourMeasure` prototype itself) is restored in
/// [addTearDown].
void _spyOnContourMeasure(String methodName, JSFunction Function(JSFunction original) wrap) {
  final canvasKit = globalContext['flutterCanvasKit']! as JSObject;
  final contourMeasure = canvasKit['ContourMeasure']! as JSObject;
  final prototype = contourMeasure['prototype']! as JSObject;
  final bool hadOwnMethod = prototype
      .callMethod<JSBoolean>('hasOwnProperty'.toJS, methodName.toJS)
      .toDart;
  final original = prototype[methodName]! as JSFunction;

  prototype[methodName] = wrap(original);
  addTearDown(() {
    if (hadOwnMethod) {
      prototype[methodName] = original;
    } else {
      prototype.delete(methodName.toJS);
    }
  });
}

/// Intercepts `flutterCanvasKit.ContourMeasure.prototype.getSegment` to record
/// every WASM-heap `SkPath` returned during the current test.
List<SkDeletable> _spyOnGetSegment() {
  final segments = <SkDeletable>[];
  _spyOnContourMeasure('getSegment', (JSFunction originalGetSegment) {
    JSObject wrappedGetSegment(
      JSObject self,
      JSNumber start,
      JSNumber end,
      JSBoolean startWithMoveTo,
    ) {
      final segment =
          originalGetSegment.callAsFunction(self, start, end, startWithMoveTo)! as SkDeletable;
      segments.add(segment);
      return segment;
    }

    return wrappedGetSegment.toJSCaptureThis;
  });
  return segments;
}

/// Intercepts `flutterCanvasKit.ContourMeasure.prototype.delete` to record
/// every `SkContourMeasure` deleted during the current test.
List<JSObject> _spyOnContourMeasureDelete() {
  final deleted = <JSObject>[];
  _spyOnContourMeasure('delete', (JSFunction originalDelete) {
    void wrappedDelete(JSObject self) {
      deleted.add(self);
      originalDelete.callAsFunction(self);
    }

    return wrappedDelete.toJSCaptureThis;
  });
  return deleted;
}

/// Number of times [measure] appears in [deleted].
int _deleteCount(List<JSObject> deleted, SkContourMeasure measure) {
  return deleted.where((JSObject object) => object.strictEquals(measure).toDart).length;
}

/// Returns the `SkContourMeasure` currently backing [metric].
///
/// Reading it materializes the backend metric if it was collected.
SkContourMeasure _skContourMeasureOf(ui.PathMetric metric) {
  return ((metric as EnginePathMetric).backendMetric as CkContourMeasure).skiaObject;
}

/// Records the target of every [UniqueRef.finalizer] registration made during
/// the current test, forwarding to the original finalizer.
List<Object> _recordFinalizerTargets() {
  final Finalizer originalFinalizer = UniqueRef.finalizer;
  final recorder = _RecordingFinalizer(originalFinalizer);
  UniqueRef.finalizer = recorder;
  addTearDown(() {
    UniqueRef.finalizer = originalFinalizer;
  });
  return recorder.targets;
}

class _RecordingFinalizer implements Finalizer {
  _RecordingFinalizer(this._delegate);

  final Finalizer _delegate;
  final List<Object> targets = <Object>[];

  @override
  void attach(Object target, Object value, {Object? detach}) {
    targets.add(target);
    _delegate.attach(target, value, detach: detach);
  }

  @override
  void detach(Object detach) {
    _delegate.detach(detach);
  }
}

/// A path with two contours: a closed 10x10 square (length 40) and an open
/// 30-pixel line.
ui.Path _twoContourPath() {
  return ui.Path()
    ..addRect(const ui.Rect.fromLTRB(10, 10, 20, 20))
    ..moveTo(0, 50)
    ..lineTo(30, 50);
}

void testMain() {
  group('CkContourMeasure', () {
    setUpCanvasKitTest();

    test('extractPath deletes temporary SkPath and preserves extracted segment', () {
      final List<SkDeletable> segments = _spyOnGetSegment();

      final path = ui.Path()
        ..fillType = ui.PathFillType.evenOdd
        ..addRect(const ui.Rect.fromLTRB(10, 10, 20, 20));
      final ui.PathMetric metric = path.computeMetrics().single;

      // Extract the top-right corner: (15, 10) -> (20, 10) -> (20, 15).
      final ui.Path extracted = metric.extractPath(5, 15);
      expect(segments, isEmpty, reason: 'EnginePath.extracted is lazy until materialized.');

      final ui.Rect bounds = extracted.getBounds();
      expect(segments, hasLength(1));
      expect(segments.single.isDeleted(), isTrue);

      expect(bounds, const ui.Rect.fromLTRB(15, 10, 20, 15));
      expect(extracted.fillType, ui.PathFillType.evenOdd);
      final ui.PathMetric extractedMetric = extracted.computeMetrics().single;
      expect(extractedMetric.length, 10);
      expect(extractedMetric.isClosed, isFalse);
    });

    test('repeated extractPath calls over varied ranges delete every temporary SkPath', () {
      final List<SkDeletable> segments = _spyOnGetSegment();

      final path = ui.Path()
        ..moveTo(0, 0)
        ..lineTo(600, 0)
        ..lineTo(600, 400);
      final ui.PathMetric metric = path.computeMetrics().single;

      const dashCount = 100;
      for (var i = 0; i < dashCount; i++) {
        final double start = i * 10.0;
        final double end = start + 4.0 + (i % 5);
        final ui.Path dash = metric.extractPath(start, end);
        final ui.Rect dashBounds = dash.getBounds();
        expect(dashBounds.width + dashBounds.height, closeTo(end - start, 1e-3));
      }

      expect(segments, hasLength(dashCount));
      for (var i = 0; i < segments.length; i++) {
        expect(segments[i].isDeleted(), isTrue, reason: 'Segment $i was not deleted.');
      }
    });

    test('computeMetrics does not register path metrics with the finalizer', () {
      final ui.Path path = _twoContourPath();
      // Build the backend path up front so that only path metric work happens
      // while finalizer registrations are recorded.
      (path as EnginePath).backendPath;
      final List<Object> finalizerTargets = _recordFinalizerTargets();

      final List<ui.PathMetric> metrics = path.computeMetrics().toList();
      expect(metrics.map((ui.PathMetric metric) => metric.length), <double>[40, 30]);
      expect(
        finalizerTargets,
        isEmpty,
        reason: 'Path metrics are owned by the frame arena and must not use UniqueRef.',
      );

      EnginePlatformDispatcher.instance.frameArena.collect();

      // Reading the metrics across a frame boundary re-materializes them.
      expect(metrics.map((ui.PathMetric metric) => metric.isClosed), <bool>[true, false]);
      EnginePlatformDispatcher.instance.frameArena.collect();
      expect(
        finalizerTargets,
        isEmpty,
        reason: 'Re-materialized path metrics must not use UniqueRef either.',
      );
    });

    test('frame arena deletes every SkContourMeasure, including re-materialized ones', () {
      // Flush collectables left over from earlier tests.
      EnginePlatformDispatcher.instance.frameArena.collect();
      final List<JSObject> deleted = _spyOnContourMeasureDelete();

      final List<ui.PathMetric> metrics = _twoContourPath().computeMetrics().toList();
      final List<SkContourMeasure> firstFrame = metrics.map(_skContourMeasureOf).toList();
      expect(deleted, isEmpty);

      EnginePlatformDispatcher.instance.frameArena.collect();
      expect(deleted, hasLength(2));
      for (final measure in firstFrame) {
        expect(_deleteCount(deleted, measure), 1);
      }

      expect(metrics.map((ui.PathMetric metric) => metric.length), <double>[40, 30]);
      final List<SkContourMeasure> secondFrame = metrics.map(_skContourMeasureOf).toList();
      for (final measure in secondFrame) {
        expect(_deleteCount(deleted, measure), 0, reason: 'Expected a fresh SkContourMeasure.');
      }

      EnginePlatformDispatcher.instance.frameArena.collect();
      expect(deleted, hasLength(4));
      for (final measure in secondFrame) {
        expect(_deleteCount(deleted, measure), 1);
      }
    });

    test('disposing a CkContourMeasure twice throws without deleting twice', () {
      final ui.Path path = _twoContourPath();
      final iterator = SkContourMeasureIter(
        ((path as EnginePath).backendPath as CkPath).skiaObject,
        false,
        1.0,
      );
      addTearDown(() => iterator.delete());
      final SkContourMeasure skContourMeasure = iterator.next()!;
      final List<JSObject> deleted = _spyOnContourMeasureDelete();

      final measure = CkContourMeasure(ui.PathFillType.nonZero, skContourMeasure);
      expect(measure.length, 40);

      measure.dispose();
      expect(_deleteCount(deleted, skContourMeasure), 1);
      expect((skContourMeasure as SkDeletable).isDeleted(), isTrue);
      expect(() => measure.length, throwsA(isA<AssertionError>()));
      expect(() => measure.dispose(), throwsA(isA<AssertionError>()));
      expect(_deleteCount(deleted, skContourMeasure), 1);
    });
  });
}
