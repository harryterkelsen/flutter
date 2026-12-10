// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/src/engine/skwasm/skwasm_impl.dart';
import 'package:ui/ui.dart' as ui;

import '../common/fake_asset_manager.dart';
import '../common/test_initialization.dart';
import '../ui/utils.dart';

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

/// Reads the live native object count at [index] in `skwasmGetLiveObjectCounts`.
///
/// Indices match the order in `SkwasmRenderer.dumpDebugInfo`.
int _liveObjectCount(int index) => withStackScope((StackScope scope) {
  final Pointer<Uint32> counts = scope.allocUint32Array(28);
  skwasmGetLiveObjectCounts(counts);
  return counts[index];
});

int _liveTextStyleCount() => _liveObjectCount(7);
int _liveTypefaceCount() => _liveObjectCount(15);
int _liveImageCount() => _liveObjectCount(17);
int _livePictureCount() => _liveObjectCount(20);
int _livePictureRecorderCount() => _liveObjectCount(21);
int _liveShaderCount() => _liveObjectCount(22);
int _liveRuntimeEffectCount() => _liveObjectCount(23);
int _liveStringCount() => _liveObjectCount(24);

String _shaderBundle(String source, {List<Object?> uniforms = const <Object?>[]}) =>
    jsonEncode(<String, Object?>{
      'sksl': <String, Object?>{
        'entrypoint': 'main',
        'shader': source,
        'stage': 1,
        'uniforms': uniforms,
      },
    });

void testMain() {
  setUpUnitTests(setUpTestViewDimensions: false);

  group('Skwasm native memory', () {
    test('EngineFragmentProgram.dispose releases its native runtime effect once', () {
      final int runtimeEffectsBefore = _liveRuntimeEffectCount();
      final program = EngineFragmentProgram.fromBytes(
        'valid',
        utf8.encode(_shaderBundle('half4 main(float2 fragCoord) { return half4(1.0); }')),
      );
      expect(_liveRuntimeEffectCount(), runtimeEffectsBefore + 1);

      program.dispose();
      expect(_liveRuntimeEffectCount(), runtimeEffectsBefore);

      program.dispose();
      expect(_liveRuntimeEffectCount(), runtimeEffectsBefore);
    });

    test('Rebuilding a FragmentShader after a uniform change releases the old native shader', () {
      final program = EngineFragmentProgram.fromBytes(
        'uniform',
        utf8.encode(
          _shaderBundle(
            'uniform float u_value;\nhalf4 main(float2 fragCoord) { return half4(u_value); }',
            uniforms: <Object?>[
              <String, Object?>{
                'array_elements': 0,
                'bit_width': 32,
                'columns': 1,
                'location': 0,
                'name': 'u_value',
                'rows': 1,
                'type': 10,
              },
            ],
          ),
        ),
      );
      final shader = program.fragmentShader() as EngineFragmentShader;
      final int shadersBefore = _liveShaderCount();

      for (var i = 0; i < 3; i++) {
        shader.setFloat(0, i.toDouble());
        expect(shader.backendShader.debugDisposed, isFalse);
        expect(_liveShaderCount(), shadersBefore + 1, reason: 'after rebuild $i');
      }

      shader.dispose();
      expect(_liveShaderCount(), shadersBefore);
      program.dispose();
    });

    test(
      'Invalid SkSL does not leak native runtime effects or strings',
      () {
        final int runtimeEffectsBefore = _liveRuntimeEffectCount();
        final int stringsBefore = _liveStringCount();
        expect(
          () => EngineFragmentProgram.fromBytes(
            'invalid',
            utf8.encode(_shaderBundle('half4 main(float2 fragCoord) { return undefinedColor; }')),
          ),
          throwsA(
            isA<Exception>().having(
              (Exception e) => e.toString(),
              'toString()',
              contains('\nSkSL Error:\n'),
            ),
          ),
        );
        expect(_liveRuntimeEffectCount(), runtimeEffectsBefore);
        expect(_liveStringCount(), stringsBefore);
      },
      skip: isWimp, // https://github.com/flutter/flutter/issues/175431
    );

    test('SkwasmImage.clone share same handle and box', () {
      final pixels = Uint8List(4);
      final SkwasmImage backendImage = createSkwasmImageFromPixels(
        pixels,
        1,
        1,
        ui.PixelFormat.rgba8888,
      );
      final image = EngineImage(backendImage, 1, 1);

      final EngineImage clone = image.clone();
      expect(
        (clone.backendImage as SkwasmImage).handle,
        (image.backendImage as SkwasmImage).handle,
      );
      expect(clone.box, image.box);
      expect(image.box.refCount, 2);

      image.dispose();
      expect(clone.debugDisposed, isFalse);
      expect(clone.box.refCount, 1);

      clone.dispose();
      expect(clone.debugDisposed, isTrue);
      expect(clone.box.refCount, 0);
    });

    test('EnginePicture.clone shares the same SkwasmPicture handle and box', () {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.drawRect(const ui.Rect.fromLTRB(0, 0, 10, 10), ui.Paint());
      final picture = recorder.endRecording() as EnginePicture;

      final EnginePicture clone = picture.clone();
      expect(
        (clone.backendPicture as SkwasmPicture).handle,
        (picture.backendPicture as SkwasmPicture).handle,
      );
      expect(clone.box, picture.box);
      expect(picture.box.refCount, 2);

      picture.dispose();
      expect(clone.isDisposed, isFalse);
      expect(clone.box.refCount, 1);

      clone.dispose();
      expect(clone.isDisposed, isTrue);
      expect(clone.box.refCount, 0);
    });

    test('SkwasmImage.dispose is idempotent and does not underflow live image count', () {
      final int baseline = _liveImageCount();
      final SkwasmImage backendImage = createSkwasmImageFromPixels(
        Uint8List(4),
        1,
        1,
        ui.PixelFormat.rgba8888,
      );
      expect(_liveImageCount(), baseline + 1);

      backendImage.dispose();
      expect(_liveImageCount(), baseline);

      backendImage.dispose();
      expect(_liveImageCount(), baseline);
    });

    test('Undisposed EnginePicture collected by finalizer frees the native SkwasmPicture and ImageSource', () async {
      final Finalizer originalFinalizer = UniqueRef.finalizer;
      final mockFinalizer = _MockFinalizer();
      UniqueRef.finalizer = mockFinalizer;
      try {
        final int baseline = _livePictureCount();

        // Plain picture with null imageTracker.
        final plainRecorder = ui.PictureRecorder();
        final plainCanvas = ui.Canvas(plainRecorder);
        plainCanvas.drawRect(const ui.Rect.fromLTRB(0, 0, 10, 10), ui.Paint());
        final plainPicture = plainRecorder.endRecording() as EnginePicture;
        expect(_livePictureCount(), baseline + 1);

        mockFinalizer.trigger(plainPicture.box);
        expect(_livePictureCount(), baseline);

        // Picture retaining an ImageSource via PictureImageTracker.
        final DomImageBitmap bitmap = await createImageBitmap(createBlankDomImageData(4, 4));
        final image = renderer.createImageFromImageBitmap(bitmap) as EngineImage;
        final ImageSource source = image.imageSource!;

        final imageRecorder = ui.PictureRecorder();
        final imageCanvas = ui.Canvas(imageRecorder);
        imageCanvas.drawImage(image, ui.Offset.zero, ui.Paint());
        final trackedPicture = imageRecorder.endRecording() as EnginePicture;
        expect(_livePictureCount(), baseline + 1);

        image.dispose();
        expect(source.debugIsClosed, isFalse);

        mockFinalizer.trigger(trackedPicture.box);
        expect(_livePictureCount(), baseline);
        expect(source.debugIsClosed, isTrue);
      } finally {
        UniqueRef.finalizer = originalFinalizer;
      }
    });

    test('Abandoned PictureRecorder releases retained ImageSource via finalizer', () async {
      final DomImageBitmap bitmap = await createImageBitmap(createBlankDomImageData(4, 4));
      final image = renderer.createImageFromImageBitmap(bitmap) as EngineImage;
      final ImageSource source = image.imageSource!;

      final Finalizer originalFinalizer = UniqueRef.finalizer;
      final mockFinalizer = _MockFinalizer();
      UniqueRef.finalizer = mockFinalizer;
      try {
        final int baseline = _livePictureRecorderCount();
        final recorder = ui.PictureRecorder();
        expect(_livePictureRecorderCount(), baseline);
        final canvas = ui.Canvas(recorder) as EngineCanvas;
        final BackendCanvas backendCanvas = canvas.backendCanvas;
        expect(_livePictureRecorderCount(), baseline + 1);
        canvas.drawImage(image, ui.Offset.zero, ui.Paint());

        image.dispose();
        expect(source.debugIsClosed, isFalse);

        expect(mockFinalizer.registeredPairs, hasLength(1));
        expect(mockFinalizer.registeredPairs.single.target, same(backendCanvas));
        expect(mockFinalizer.registeredPairs.single.value, isA<UniqueRef<Object?>>());

        mockFinalizer.trigger(backendCanvas);
        expect(_livePictureRecorderCount(), baseline);
        expect(source.debugIsClosed, isTrue);
      } finally {
        UniqueRef.finalizer = originalFinalizer;
      }
    });

    test(
      'SkwasmPicture.toImageSync retains ImageSource after picture and source image disposal',
      () async {
        final DomImageData greenData = createBlankDomImageData(4, 4);
        for (var i = 0; i < greenData.data.length; i += 4) {
          greenData.data[i] = 0;
          greenData.data[i + 1] = 255;
          greenData.data[i + 2] = 0;
          greenData.data[i + 3] = 255;
        }
        final DomImageBitmap bitmap = await createImageBitmap(greenData);
        final image = renderer.createImageFromImageBitmap(bitmap) as EngineImage;
        final ImageSource source = image.imageSource!;

        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder).drawImage(image, ui.Offset.zero, ui.Paint());
        final ui.Picture picture = recorder.endRecording();

        // Dispose source image before converting picture to a deferred image.
        image.dispose();
        expect(source.debugIsClosed, isFalse);

        final snapshot = picture.toImageSync(4, 4) as EngineImage;
        // Disposing the intermediate picture (as Scene.toImageSync does) must not
        // close the ImageSource while the deferred snapshot still needs it.
        picture.dispose();
        expect(source.debugIsClosed, isFalse);

        // Drawing snapshot into a second picture propagates the retained ImageSource.
        final secondRecorder = ui.PictureRecorder();
        ui.Canvas(secondRecorder).drawImage(snapshot, ui.Offset.zero, ui.Paint());
        final ui.Picture secondPicture = secondRecorder.endRecording();

        final ByteData? pixels = await snapshot.toByteData();
        expect(pixels, isNotNull);
        expect(pixels!.getUint8(0), 0);
        expect(pixels.getUint8(1), 255);
        expect(pixels.getUint8(2), 0);
        expect(pixels.getUint8(3), 255);

        snapshot.dispose();
        expect(source.debugIsClosed, isFalse);

        secondPicture.dispose();
        expect(source.debugIsClosed, isTrue);
      },
    );

    test(
      'Undisposed EnginePicture.toImageSync image releases retained ImageSource on GC',
      () async {
        final Finalizer originalFinalizer = UniqueRef.finalizer;
        final mockFinalizer = _MockFinalizer();
        UniqueRef.finalizer = mockFinalizer;
        try {
          final DomImageBitmap bitmap = await createImageBitmap(createBlankDomImageData(4, 4));
          final image = renderer.createImageFromImageBitmap(bitmap) as EngineImage;
          final ImageSource source = image.imageSource!;

          final recorder = ui.PictureRecorder();
          ui.Canvas(recorder).drawImage(image, ui.Offset.zero, ui.Paint());
          final picture = recorder.endRecording() as EnginePicture;
          final snapshot = picture.toImageSync(4, 4) as EngineImage;

          // Collect undisposed source image and dispose intermediate picture.
          mockFinalizer.trigger(image.box);
          picture.dispose();
          expect(source.debugIsClosed, isFalse);

          // Collecting the undisposed deferred snapshot releases the ImageSource.
          mockFinalizer.trigger(snapshot.box);
          expect(source.debugIsClosed, isTrue);
        } finally {
          UniqueRef.finalizer = originalFinalizer;
        }
      },
    );

    test('SkwasmTypeface skips finalizer registration, disposes idempotently, and asserts after disposal', () async {
      final Finalizer originalFinalizer = UniqueRef.finalizer;
      final mockFinalizer = _MockFinalizer();
      UniqueRef.finalizer = mockFinalizer;
      try {
        final skwasmRenderer = renderer as SkwasmRenderer;
        final Uint8List ahemBytes = (await httpFetchByteBuffer(ahemFontUrl)).asUint8List();
        final int baseline = _liveTypefaceCount();

        final typeface =
            (await skwasmRenderer.skwasmFontCollection.createTypeface(ahemBytes))!
                as SkwasmTypeface;
        try {
          expect(mockFinalizer.attachedPairs, isEmpty);
          expect(_liveTypefaceCount(), baseline + 1);
          expect(typeface.familyName, 'Ahem');
        } finally {
          typeface.dispose();
        }
        expect(_liveTypefaceCount(), baseline);

        // Second dispose must be a no-op and not underflow the native counter.
        typeface.dispose();
        expect(_liveTypefaceCount(), baseline);

        expect(() => typeface.familyName, throwsA(isA<AssertionError>()));
        expect(
          () => skwasmRenderer.skwasmFontCollection.registerTypeface(typeface, 'DisposedFamily'),
          throwsA(isA<AssertionError>()),
        );

        expect(
          await skwasmRenderer.fontCollection.loadFontFromBytes(
            ahemBytes,
            fontFamily: 'NativeMemoryTestAhem',
          ),
          isTrue,
        );
        expect(await skwasmRenderer.fontCollection.loadFontFromBytes(ahemBytes), isTrue);
        expect(mockFinalizer.attachedPairs, isEmpty);
        expect(_liveTypefaceCount(), baseline);
      } finally {
        UniqueRef.finalizer = originalFinalizer;
      }
    });

    test(
      'EngineFontCollection disposes typeface when familyName or registerTypeface throws',
      () async {
        final familyNameErrorTypeface = _FakeTypeface(throwOnFamilyName: true);
        final familyNameCollection = EngineFontCollection(
          _FakeBackendFontCollection(typeface: familyNameErrorTypeface),
        );
        await expectLater(familyNameCollection.loadFontFromBytes(Uint8List(4)), throwsStateError);
        expect(familyNameErrorTypeface.disposeCount, greaterThanOrEqualTo(1));

        final registerErrorTypeface = _FakeTypeface();
        final registerCollection = EngineFontCollection(
          _FakeBackendFontCollection(typeface: registerErrorTypeface, throwOnRegister: true),
        );
        final FakeAssetScope scope = fakeAssetManager.pushAssetScope();
        try {
          const assetPath = 'assets/failing_register.ttf';
          scope.setAsset(assetPath, ByteData(4));
          final manifest = FontManifest(<FontFamily>[
            FontFamily(robotoFontFamily, <FontAsset>[FontAsset(assetPath, <String, String>{})]),
          ]);
          await expectLater(registerCollection.loadAssetFonts(manifest), throwsStateError);
        } finally {
          fakeAssetManager.popAssetScope(scope);
        }
        expect(registerErrorTypeface.disposeCount, greaterThanOrEqualTo(1));
      },
    );

    test('SkwasmNativeTextStyle skips finalizer registration, disposes idempotently, and asserts after disposal', () {
      final Finalizer originalFinalizer = UniqueRef.finalizer;
      final mockFinalizer = _MockFinalizer();
      UniqueRef.finalizer = mockFinalizer;
      try {
        final int baseline = _liveTextStyleCount();
        final defaultStyle = SkwasmNativeTextStyle.defaultTextStyle();
        SkwasmNativeTextStyle? copiedStyle;
        try {
          copiedStyle = defaultStyle.copy();
          expect(mockFinalizer.attachedPairs, isEmpty);
          expect(_liveTextStyleCount(), baseline + 2);

          copiedStyle.dispose();
          expect(_liveTextStyleCount(), baseline + 1);

          // Second dispose must be a no-op and not underflow the native counter.
          copiedStyle.dispose();
          expect(_liveTextStyleCount(), baseline + 1);
          expect(copiedStyle.copy, throwsA(isA<AssertionError>()));
        } finally {
          copiedStyle?.dispose();
          defaultStyle.dispose();
        }
        expect(_liveTextStyleCount(), baseline);
      } finally {
        UniqueRef.finalizer = originalFinalizer;
      }
    });

    test('ParagraphBuilder skips text style finalizers and frees scratch text styles', () {
      final Finalizer originalFinalizer = UniqueRef.finalizer;
      final mockFinalizer = _MockFinalizer();
      UniqueRef.finalizer = mockFinalizer;
      try {
        final skwasmRenderer = renderer as SkwasmRenderer;
        final int baseline = _liveTextStyleCount();

        final rawBuilder = SkwasmParagraphBuilder(
          const EngineParagraphStyle(fontSize: 16),
          skwasmRenderer.skwasmFontCollection,
        );
        try {
          rawBuilder.pushStyle(EngineTextStyle(fontSize: 20));
          rawBuilder.addText('hello');
          final SkwasmParagraph rawParagraph = rawBuilder.build();
          rawParagraph.dispose();
        } finally {
          rawBuilder.dispose();
        }
        expect(mockFinalizer.attachedPairs, isEmpty);
        expect(_liveTextStyleCount(), baseline);

        final builder = EngineParagraphBuilder(const EngineParagraphStyle(fontSize: 16));
        expect(mockFinalizer.attachedPairs, hasLength(1));
        expect(mockFinalizer.attachedPairs.single.target, same(builder));

        builder.pushStyle(EngineTextStyle(fontSize: 20));
        expect(mockFinalizer.attachedPairs, hasLength(1));
        builder.addText('hello');
        final EngineParagraph paragraph = builder.build();
        paragraph.dispose();
        expect(
          mockFinalizer.attachedPairs.where((pair) => pair.target is SkwasmNativeTextStyle),
          isEmpty,
        );
        expect(_liveTextStyleCount(), baseline);

        // Scratch text styles must still be freed when applying style properties throws.
        expect(
          () => SkwasmParagraphBuilder(
            _ThrowingParagraphStyle(),
            skwasmRenderer.skwasmFontCollection,
          ),
          throwsStateError,
        );
        expect(_liveTextStyleCount(), baseline);

        final errorBuilder = SkwasmParagraphBuilder(
          const EngineParagraphStyle(),
          skwasmRenderer.skwasmFontCollection,
        );
        try {
          expect(() => errorBuilder.pushStyle(_ThrowingTextStyle()), throwsStateError);
        } finally {
          errorBuilder.dispose();
        }
        expect(_liveTextStyleCount(), baseline);
      } finally {
        UniqueRef.finalizer = originalFinalizer;
      }
    });

    test(
      'SkwasmFontCollection handles empty font bytes and empty fallback families without leaks',
      () async {
        final Finalizer originalFinalizer = UniqueRef.finalizer;
        final void Function(String) originalPrintWarning = printWarning;
        final mockFinalizer = _MockFinalizer();
        UniqueRef.finalizer = mockFinalizer;
        printWarning = (_) {};
        try {
          final skwasmRenderer = renderer as SkwasmRenderer;
          final int typefacesBefore = _liveTypefaceCount();
          final int textStylesBefore = _liveTextStyleCount();
          final int stringsBefore = _liveStringCount();

          expect(await skwasmRenderer.skwasmFontCollection.createTypeface(Uint8List(0)), isNull);
          expect(
            await skwasmRenderer.fontCollection.loadFontFromBytes(
              Uint8List(0),
              fontFamily: 'EmptyBytes',
            ),
            isFalse,
          );

          skwasmRenderer.skwasmFontCollection.setFallbackFontFamilies(const <String>[]);
          expect(_liveTypefaceCount(), typefacesBefore);
          expect(_liveTextStyleCount(), textStylesBefore);
          expect(_liveStringCount(), stringsBefore);
          expect(mockFinalizer.attachedPairs, isEmpty);
        } finally {
          (renderer as SkwasmRenderer).fontCollection.debugResetFallbackFonts();
          printWarning = originalPrintWarning;
          UniqueRef.finalizer = originalFinalizer;
        }
      },
    );

    test('EngineFontCollection.loadFontFromBytes disposes typeface when register or debug familyName throws with explicit fontFamily', () async {
      final registerErrorTypeface = _FakeTypeface();
      final registerCollection = EngineFontCollection(
        _FakeBackendFontCollection(typeface: registerErrorTypeface, throwOnRegister: true),
      );
      await expectLater(
        registerCollection.loadFontFromBytes(Uint8List(4), fontFamily: 'ExplicitFamily'),
        throwsStateError,
      );
      expect(registerErrorTypeface.disposeCount, greaterThanOrEqualTo(1));
      expect(registerCollection.debugRegisteredFonts, isEmpty);

      final debugFamilyErrorTypeface = _FakeTypeface(throwOnFamilyName: true);
      final debugFamilyCollection = EngineFontCollection(
        _FakeBackendFontCollection(typeface: debugFamilyErrorTypeface),
      );
      await expectLater(
        debugFamilyCollection.loadFontFromBytes(Uint8List(4), fontFamily: 'ExplicitFamily'),
        throwsStateError,
      );
      expect(debugFamilyErrorTypeface.disposeCount, greaterThanOrEqualTo(1));
      expect(debugFamilyCollection.debugRegisteredFonts, isEmpty);
    });

    test('Disposing a parent SkwasmNativeTextStyle leaves its copied child alive and copyable', () {
      final Finalizer originalFinalizer = UniqueRef.finalizer;
      final mockFinalizer = _MockFinalizer();
      UniqueRef.finalizer = mockFinalizer;
      try {
        final int baseline = _liveTextStyleCount();
        final parent = SkwasmNativeTextStyle.defaultTextStyle();
        SkwasmNativeTextStyle? child;
        SkwasmNativeTextStyle? grandchild;
        try {
          child = parent.copy();
          expect(_liveTextStyleCount(), baseline + 2);

          parent.dispose();
          expect(_liveTextStyleCount(), baseline + 1);
          expect(parent.copy, throwsA(isA<AssertionError>()));

          grandchild = child.copy();
          expect(_liveTextStyleCount(), baseline + 2);
          expect(mockFinalizer.attachedPairs, isEmpty);
        } finally {
          grandchild?.dispose();
          child?.dispose();
          parent.dispose();
        }
        expect(_liveTextStyleCount(), baseline);
      } finally {
        UniqueRef.finalizer = originalFinalizer;
      }
    });

    test(
      'SkwasmParagraphBuilder frees scratch text styles across nested pushStyle and pop cycles',
      () {
        final Finalizer originalFinalizer = UniqueRef.finalizer;
        final mockFinalizer = _MockFinalizer();
        UniqueRef.finalizer = mockFinalizer;
        try {
          final skwasmRenderer = renderer as SkwasmRenderer;
          final int baseline = _liveTextStyleCount();
          final builder = SkwasmParagraphBuilder(
            const EngineParagraphStyle(fontSize: 14),
            skwasmRenderer.skwasmFontCollection,
          );
          try {
            for (var i = 0; i < 4; i++) {
              builder.pushStyle(EngineTextStyle(fontSize: 14.0 + i));
            }
            builder.pop();
            builder.pop();
            builder.pushStyle(EngineTextStyle(fontSize: 22));
            for (var i = 0; i < 4; i++) {
              builder.pop();
            }
            final SkwasmParagraph paragraph = builder.build();
            paragraph.dispose();
          } finally {
            builder.dispose();
          }
          expect(mockFinalizer.attachedPairs, isEmpty);
          expect(_liveTextStyleCount(), baseline);
        } finally {
          UniqueRef.finalizer = originalFinalizer;
        }
      },
    );

    test('Concurrent loadFontFromBytes calls keep live SkwasmTypeface count balanced', () async {
      final Finalizer originalFinalizer = UniqueRef.finalizer;
      final void Function(String) originalPrintWarning = printWarning;
      final mockFinalizer = _MockFinalizer();
      UniqueRef.finalizer = mockFinalizer;
      printWarning = (_) {};
      try {
        final skwasmRenderer = renderer as SkwasmRenderer;
        final Uint8List ahemBytes = (await httpFetchByteBuffer(ahemFontUrl)).asUint8List();
        final int baseline = _liveTypefaceCount();

        final List<bool> results = await Future.wait<bool>(<Future<bool>>[
          skwasmRenderer.fontCollection.loadFontFromBytes(ahemBytes, fontFamily: 'ConcurrentAhem1'),
          skwasmRenderer.fontCollection.loadFontFromBytes(ahemBytes),
          skwasmRenderer.fontCollection.loadFontFromBytes(
            Uint8List(0),
            fontFamily: 'ConcurrentEmpty',
          ),
          skwasmRenderer.fontCollection.loadFontFromBytes(ahemBytes, fontFamily: 'ConcurrentAhem2'),
          skwasmRenderer.fontCollection.loadFontFromBytes(
            Uint8List.fromList(utf8.encode('invalid font bytes')),
            fontFamily: 'ConcurrentInvalid',
          ),
        ]);

        expect(results, <bool>[true, true, false, true, false]);
        expect(mockFinalizer.attachedPairs, isEmpty);
        expect(_liveTypefaceCount(), baseline);
      } finally {
        printWarning = originalPrintWarning;
        UniqueRef.finalizer = originalFinalizer;
      }
    });
  });
}

class _FakeTypeface implements BackendTypeface {
  _FakeTypeface({this.throwOnFamilyName = false});

  final bool throwOnFamilyName;
  int disposeCount = 0;

  @override
  String get familyName {
    if (throwOnFamilyName) {
      throw StateError('familyName failed');
    }
    return 'FakeFont';
  }

  @override
  void dispose() {
    disposeCount++;
  }
}

class _FakeBackendFontCollection implements BackendFontCollection {
  _FakeBackendFontCollection({required this.typeface, this.throwOnRegister = false});

  final BackendTypeface typeface;
  final bool throwOnRegister;

  @override
  Future<BackendTypeface?> createTypeface(Uint8List bytes) async => typeface;

  @override
  void registerTypeface(BackendTypeface typeface, String family) {
    if (throwOnRegister) {
      throw StateError('registerTypeface failed');
    }
  }

  @override
  void setFallbackFontFamilies(List<String> families) {}

  @override
  void clear() {}
}

class _ThrowingTextStyle implements EngineTextStyle {
  @override
  ui.Color? get color => throw StateError('text style failed');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ThrowingParagraphStyle extends EngineParagraphStyle {
  @override
  EngineTextStyle getTextStyle() => _ThrowingTextStyle();
}

class _MockFinalizer extends NativeMemoryFinalizer {
  _MockFinalizer() : super((_) {});
  final List<({Object target, Object value, Object? detach})> attachedPairs =
      <({Object target, Object value, Object? detach})>[];
  final List<({Object target, Object value, Object? detach})> registeredPairs =
      <({Object target, Object value, Object? detach})>[];

  @override
  void attach(Object target, Object value, {Object? detach}) {
    attachedPairs.add((target: target, value: value, detach: detach));
    registeredPairs.add((target: target, value: value, detach: detach));
  }

  @override
  void detach(Object detach) {
    registeredPairs.removeWhere((pair) => identical(pair.detach, detach));
  }

  void trigger(Object target) {
    final List<({Object target, Object value, Object? detach})> matches = registeredPairs
        .where((pair) => identical(pair.target, target))
        .toList();
    for (final match in matches) {
      if (match.value is UniqueRef<Object?>) {
        (match.value as UniqueRef<Object?>).collect();
      }
    }
  }
}
