// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;
import 'package:ui/ui_web/src/ui_web.dart' as ui_web;

import '../common/rendering.dart';
import '../common/test_initialization.dart';
import 'utils.dart';

EngineFlutterWindow get implicitView => EnginePlatformDispatcher.instance.implicitView!;

DomElement get sceneHost => implicitView.dom.sceneHost;

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

const String _platformViewType = 'test-hit-test-proxy-platform-view';
const String _invisiblePlatformViewType = 'test-hit-test-proxy-invisible-platform-view';

// Platform view ids used throughout the tests.
const int _pv1 = 1;
const int _pv2 = 2;
const int _pv3 = 3;
const int _unknownViewId = 99;

// Geometry in CSS (logical) pixels. Each test multiplies these by the device
// pixel ratio to obtain the physical pixels used by the scene and the payload.
//
//   * PV1 is a large platform view painted first.
//   * The barrier covers PV1 entirely and is painted after PV1.
//   * The dialog is painted on top of the barrier.
//   * PV2 is a smaller platform view painted inside the dialog, after it.
const ui.Rect _pv1Rect = ui.Rect.fromLTWH(0, 0, 400, 300);
const ui.Rect _barrierRect = ui.Rect.fromLTWH(0, 0, 400, 300);
const ui.Rect _dialogRect = ui.Rect.fromLTWH(100, 75, 200, 150);
const ui.Rect _pv2Rect = ui.Rect.fromLTWH(150, 100, 100, 100);
// A rect over PV1 that is outside of the dialog and PV2.
const ui.Rect _cornerRect = ui.Rect.fromLTWH(320, 220, 60, 60);

// Points in CSS pixels, relative to the Flutter view.
const ui.Offset _barrierPoint = ui.Offset(20, 20);
const ui.Offset _dialogPoint = ui.Offset(120, 90);
const ui.Offset _pv2Point = ui.Offset(200, 150);
const ui.Offset _cornerPoint = ui.Offset(350, 250);

Future<void> testMain() async {
  setUpUnitTests(withImplicitView: true, setUpTestViewDimensions: false);

  DomElement createPlatformViewDiv(int viewId) {
    return createDomHTMLDivElement()
      ..id = 'view-$viewId'
      ..style.width = '100%'
      ..style.height = '100%';
  }

  setUp(() {
    ui_web.platformViewRegistry.registerViewFactory(_platformViewType, createPlatformViewDiv);
    ui_web.platformViewRegistry.registerViewFactory(
      _invisiblePlatformViewType,
      createPlatformViewDiv,
      isVisible: false,
    );
  });

  tearDown(() {
    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(null);
    PlatformViewManager.instance.debugClear();
    renderer.debugClear();
  });

  for (final dpr in <double>[1, 2]) {
    group('at device pixel ratio ${dpr.toInt()}', () {
      setUp(() async {
        EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(dpr);
        await createPlatformView(_pv1, _platformViewType);
        await createPlatformView(_pv2, _platformViewType);
      });

      Future<void> renderDialogOverPlatformView() {
        return _renderWithHitTestRegions(
          _buildDialogScene(dpr),
          _payload(<(int, List<ui.Rect>)>[
            (_pv1, <ui.Rect>[_barrierRect, _dialogRect]),
            (_pv2, <ui.Rect>[]),
          ], dpr),
        );
      }

      test('places the hit-test proxy between the platform views it separates', () async {
        await renderDialogOverPlatformView();

        expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2']);
      });

      test('sizes and positions proxy rects in CSS pixels', () async {
        await renderDialogOverPlatformView();

        _expectSingleProxyRects(<ui.Rect>[_barrierRect, _dialogRect]);

        // Like platform views, the proxy is anchored to the top-left corner of
        // the scene and positions its rects in physical pixels, scaled down to
        // CSS pixels by the device pixel ratio.
        final DomElement proxy = _singleProxy();
        expect(proxy.style.position, 'absolute');
        expect(proxy.style.left, '0px');
        expect(proxy.style.top, '0px');
        _expectElementScale(proxy, dpr);
        final List<DomElement> rects = proxy.children.toList();
        for (final (int i, ui.Rect rect) in <ui.Rect>[_barrierRect, _dialogRect].indexed) {
          final ui.Rect physical = _scale(rect, dpr);
          expect(rects[i].style.left, '${physical.left.round()}px');
          expect(rects[i].style.top, '${physical.top.round()}px');
          expect(rects[i].style.width, '${physical.width.round()}px');
          expect(rects[i].style.height, '${physical.height.round()}px');
        }
      });

      test('proxies win hit tests over the platform view below them', () async {
        await renderDialogOverPlatformView();

        final List<DomElement> rects = _singleProxy().children.toList();
        expect(_elementAt(_barrierPoint), rects[0]);
        expect(_elementAt(_dialogPoint), rects[1]);
        expect(_platformViewIdOf(_elementAt(_pv2Point)), _pv2);
      });

      test('forwards pointer events on a proxy to the framework', () async {
        await renderDialogOverPlatformView();

        final packets = <ui.PointerDataPacket>[];
        final ui.PointerDataPacketCallback? oldCallback =
            ui.PlatformDispatcher.instance.onPointerDataPacket;
        ui.PlatformDispatcher.instance.onPointerDataPacket = packets.add;
        addTearDown(() {
          ui.PlatformDispatcher.instance.onPointerDataPacket = oldCallback;
        });

        // An <iframe> inside PV1, below the proxy, has the keyboard focus.
        final DomElement iframe = createDomHTMLIFrameElement();
        implicitView.dom.platformViewsHost.querySelector('#view-$_pv1')!.append(iframe);
        iframe.focusWithoutScroll();
        expect(domDocument.activeElement, iframe);

        final DomElement dialogProxyRect = _singleProxy().children.toList()[1];
        final ui.Offset client = _toClient(_dialogPoint);
        final DomPointerEvent pointerDown = _pointerEvent('pointerdown', client, buttons: 1);
        dialogProxyRect.dispatchEvent(pointerDown);
        dialogProxyRect.dispatchEvent(_pointerEvent('pointerup', client, buttons: 0));

        final ui.PointerData down = packets
            .expand((ui.PointerDataPacket packet) => packet.data)
            .singleWhere((ui.PointerData data) => data.change == ui.PointerChange.down);
        expect(down.viewId, implicitView.viewId);
        expect(down.physicalX, _dialogPoint.dx * dpr);
        expect(down.physicalY, _dialogPoint.dy * dpr);

        // Pressing the proxy moves the keyboard focus from the <iframe> back to
        // the Flutter view, like pressing any other Flutter content.
        expect(pointerDown.defaultPrevented, isTrue);
        await Future<void>.delayed(Duration.zero);
        expect(domDocument.activeElement, implicitView.dom.rootElement);

        // The proxy doesn't prevent the default of `mousedown` itself.
        final DomMouseEvent mouseDown = createDomMouseEvent('mousedown', <String, Object>{
          'bubbles': true,
          'cancelable': true,
          'composed': true,
        });
        dialogProxyRect.dispatchEvent(mouseDown);
        expect(mouseDown.defaultPrevented, isFalse);
      });

      test('removes proxies when the payload becomes empty', () async {
        await renderDialogOverPlatformView();
        expect(_proxies(), hasLength(1));

        await _renderWithHitTestRegions(_buildDialogScene(dpr), Float64List(0));

        expect(_proxies(), isEmpty);
        expect(_sceneChildren(), <String>['pv-$_pv1', 'pv-$_pv2']);
        expect(_platformViewIdOf(_elementAt(_barrierPoint)), _pv1);
      });

      test('removes proxies when a rendered scene has null hit-test regions', () async {
        await renderDialogOverPlatformView();
        expect(_proxies(), hasLength(1));

        // A freshly built scene has null hitTestRegions by default.
        await renderScene(_buildDialogScene(dpr));
        expect(_proxies(), isEmpty);
        expect(_sceneChildren(), <String>['pv-$_pv1', 'pv-$_pv2']);
        expect(_platformViewIdOf(_elementAt(_barrierPoint)), _pv1);

        // Explicitly clearing a scene's hit-test regions back to null also
        // removes active proxies when that scene renders.
        await renderDialogOverPlatformView();
        expect(_proxies(), hasLength(1));

        final ui.Scene clearedScene = _buildDialogScene(dpr);
        ui_web.setSceneHitTestRegions(
          clearedScene,
          _payload(<(int, List<ui.Rect>)>[
            (_pv1, <ui.Rect>[_dialogRect]),
          ], dpr),
        );
        ui_web.setSceneHitTestRegions(clearedScene, null);
        await renderScene(clearedScene);

        expect(_proxies(), isEmpty);
        expect(_sceneChildren(), <String>['pv-$_pv1', 'pv-$_pv2']);
        expect(_platformViewIdOf(_elementAt(_barrierPoint)), _pv1);
      });

      test('merges rects of platform views missing from the scene into the proxy of the '
          'preceding platform view', () async {
        // Neither PV2 nor the unknown view is in the scene. The leading group
        // has no platform view before it, so its rects are dropped, while the
        // rects of the group following PV1 merge into PV1's proxy.
        await _renderWithHitTestRegions(
          _buildDialogScene(dpr, includePv2: false),
          _payload(<(int, List<ui.Rect>)>[
            (_unknownViewId, <ui.Rect>[_barrierRect]),
            (_pv1, <ui.Rect>[_dialogRect]),
            (_pv2, <ui.Rect>[_cornerRect]),
          ], dpr),
        );

        expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy']);
        _expectSingleProxyRects(<ui.Rect>[_dialogRect, _cornerRect]);
        expect(_platformViewIdOf(_elementAt(_barrierPoint)), _pv1);
        expect(_elementAt(_cornerPoint), _singleProxy().children.toList()[1]);

        // Merged rects create a proxy for PV1 even when its own group is empty.
        await _renderWithHitTestRegions(
          _buildDialogScene(dpr, includePv2: false),
          _payload(<(int, List<ui.Rect>)>[
            (_pv1, <ui.Rect>[]),
            (_unknownViewId, <ui.Rect>[_cornerRect]),
          ], dpr),
        );

        expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy']);
        _expectSingleProxyRects(<ui.Rect>[_cornerRect]);
        expect(_elementAt(_cornerPoint), _singleProxy().children.single);
        expect(_platformViewIdOf(_elementAt(_barrierPoint)), _pv1);

        // Consecutive missing groups merge in paint order into the closest
        // preceding platform view, and a later platform view without rects of
        // its own takes the missing groups that follow it.
        await _renderWithHitTestRegions(
          _buildDialogScene(dpr),
          _payload(<(int, List<ui.Rect>)>[
            (_unknownViewId, <ui.Rect>[_barrierRect]),
            (_pv1, <ui.Rect>[]),
            (_unknownViewId + 1, <ui.Rect>[_dialogRect]),
            (_unknownViewId + 2, <ui.Rect>[_cornerRect]),
            (_pv2, <ui.Rect>[]),
            (_unknownViewId + 3, <ui.Rect>[_pv2Rect]),
          ], dpr),
        );

        expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2', 'proxy']);
        final List<DomElement> proxies = _proxies();
        _expectProxyRects(proxies[0], <ui.Rect>[_dialogRect, _cornerRect]);
        _expectProxyRects(proxies[1], <ui.Rect>[_pv2Rect]);
        expect(_platformViewIdOf(_elementAt(_barrierPoint)), _pv1);
        expect(_elementAt(_dialogPoint), proxies[0].children.toList()[0]);
        expect(_elementAt(_cornerPoint), proxies[0].children.toList()[1]);
        expect(_elementAt(_pv2Point), proxies[1].children.single);
      });

      test('updates proxy rects when only the regions or device pixel ratio change', () async {
        await renderDialogOverPlatformView();
        expect(_singleProxy().children.toList(), hasLength(2));

        // Same scene, so the composition is unchanged; only the regions differ.
        final Float64List updatedRegions = _payload(<(int, List<ui.Rect>)>[
          (_pv1, <ui.Rect>[_pv2Rect]),
        ], dpr);
        await _renderWithHitTestRegions(_buildDialogScene(dpr), updatedRegions);

        expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2']);
        _expectSingleProxyRects(<ui.Rect>[_pv2Rect]);
        expect(_platformViewIdOf(_elementAt(_barrierPoint)), _pv1);

        // The device pixel ratio swaps between 1 and 2 while the same
        // physical-pixel regions are attached to the next scene.
        final double newDpr = 3 - dpr;
        EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(newDpr);
        await _renderWithHitTestRegions(_buildDialogScene(newDpr), updatedRegions);

        _expectSingleProxyRects(<ui.Rect>[_scale(_pv2Rect, dpr / newDpr)]);
        _expectElementScale(_singleProxy(), newDpr);
      });

      test('attaching regions to a scene overwrites earlier regions and does not mutate the DOM until rendered', () async {
        final ui.Scene firstScene = _buildDialogScene(dpr);
        ui_web.setSceneHitTestRegions(
          firstScene,
          _payload(<(int, List<ui.Rect>)>[
            (_pv1, <ui.Rect>[_barrierRect, _dialogRect]),
          ], dpr),
        );
        ui_web.setSceneHitTestRegions(
          firstScene,
          _payload(<(int, List<ui.Rect>)>[
            (_pv1, <ui.Rect>[_dialogRect]),
          ], dpr),
        );
        expect(_proxies(), isEmpty);
        expect(
          (firstScene as LayerScene).hitTestRegions,
          _payload(<(int, List<ui.Rect>)>[
            (_pv1, <ui.Rect>[_dialogRect]),
          ], dpr),
        );

        await renderScene(firstScene);
        _expectSingleProxyRects(<ui.Rect>[_dialogRect]);

        // Attaching regions to a future scene does not touch the DOM until
        // that scene is rendered.
        final ui.Scene secondScene = _buildDialogScene(dpr);
        ui_web.setSceneHitTestRegions(
          secondScene,
          _payload(<(int, List<ui.Rect>)>[
            (_pv1, <ui.Rect>[_barrierRect]),
          ], dpr),
        );
        _expectSingleProxyRects(<ui.Rect>[_dialogRect]);

        await renderScene(secondScene);
        _expectSingleProxyRects(<ui.Rect>[_barrierRect]);
      });

      test('proxies follow their platform views as the scene changes', () async {
        final Float64List regions = _payload(<(int, List<ui.Rect>)>[
          (_pv1, <ui.Rect>[_barrierRect]),
          (_pv2, <ui.Rect>[_pv2Rect]),
        ], dpr);
        void expectProxyFor(int index, ui.Rect rect) {
          _expectProxyRects(_proxies()[index], <ui.Rect>[rect]);
        }

        await _renderWithHitTestRegions(_buildDialogScene(dpr), regions);
        expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2', 'proxy']);

        // The platform views swap places; proxies remain keyed by platform
        // view id rather than position in the scene.
        await _renderWithHitTestRegions(_buildDialogScene(dpr, pv2First: true), regions);
        expect(_sceneChildren(), <String>['pv-$_pv2', 'proxy', 'pv-$_pv1', 'proxy']);
        expectProxyFor(0, _pv2Rect);
        expectProxyFor(1, _barrierRect);

        // PV2 leaves the scene, taking its proxy with it. Its rects merge into
        // the proxy of PV1, which precedes it.
        await _renderWithHitTestRegions(_buildDialogScene(dpr, includePv2: false), regions);
        expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy']);
        expect(_proxies(), hasLength(1));
        _expectProxyRects(_proxies()[0], <ui.Rect>[_barrierRect, _pv2Rect]);

        // PV2 comes back, and so does its proxy.
        await _renderWithHitTestRegions(_buildDialogScene(dpr), regions);
        expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2', 'proxy']);
        expectProxyFor(0, _barrierRect);
        expectProxyFor(1, _pv2Rect);

        // Disposing the view's rendering state removes every proxy.
        renderer.debugClear();
        expect(_proxies(), isEmpty);
      });

      test('reuses <flt-hit-test-proxy> and child <div> elements across frames', () async {
        // Frame 1: render with 2 rects and record the proxy and its 2 child <div> elements.
        await renderDialogOverPlatformView();
        final DomElement proxy = _singleProxy();
        final List<DomElement> frame1Children = proxy.children.toList();
        expect(frame1Children, hasLength(2));
        final DomElement child0 = frame1Children[0];
        final DomElement child1 = frame1Children[1];

        // Frame 2: update with 2 different rect coordinates; proxy and both child <div>
        // elements are mutated in-place rather than destroyed and recreated.
        const rectA = ui.Rect.fromLTWH(10, 20, 120, 80);
        const rectB = ui.Rect.fromLTWH(50, 60, 140, 90);
        await _renderWithHitTestRegions(
          _buildDialogScene(dpr),
          _payload(<(int, List<ui.Rect>)>[
            (_pv1, <ui.Rect>[rectA, rectB]),
          ], dpr),
        );
        expect(_singleProxy(), proxy);
        final List<DomElement> frame2Children = proxy.children.toList();
        expect(frame2Children, hasLength(2));
        expect(frame2Children[0], child0);
        expect(frame2Children[1], child1);
        _expectElementRect(child0, rectA);
        _expectElementRect(child1, rectB);

        // Frame 3: shrink to 1 rect; child0 remains attached.
        await _renderWithHitTestRegions(
          _buildDialogScene(dpr),
          _payload(<(int, List<ui.Rect>)>[
            (_pv1, <ui.Rect>[_dialogRect]),
          ], dpr),
        );
        expect(_singleProxy(), proxy);
        final List<DomElement> frame3Children = proxy.children.toList();
        expect(frame3Children, hasLength(1));
        expect(frame3Children.first, child0);
        _expectElementRect(child0, _dialogRect);

        // Frame 4: grow back to 2 rects; child0 stays and child1 is reused from the pool.
        await _renderWithHitTestRegions(
          _buildDialogScene(dpr),
          _payload(<(int, List<ui.Rect>)>[
            (_pv1, <ui.Rect>[_barrierRect, _pv2Rect]),
          ], dpr),
        );
        expect(_singleProxy(), proxy);
        final List<DomElement> frame4Children = proxy.children.toList();
        expect(frame4Children, hasLength(2));
        expect(frame4Children[0], child0);
        expect(frame4Children[1], child1);
        _expectElementRect(child0, _barrierRect);
        _expectElementRect(child1, _pv2Rect);
      });

      test('unchanged payload across frames causes zero DOM mutations', () async {
        final Float64List initialPayload = _payload(<(int, List<ui.Rect>)>[
          (_pv1, <ui.Rect>[_barrierRect, _dialogRect]),
          (_pv2, <ui.Rect>[]),
        ], dpr);
        await _renderWithHitTestRegions(_buildDialogScene(dpr), initialPayload);
        final DomElement proxy = _singleProxy();

        final records = <_DomMutationRecord>[];
        final _DomMutationObserver observer = _createDomMutationObserver(records);
        addTearDown(() => observer.disconnect());
        observer.observe(
          sceneHost,
          <String, Object>{'childList': true, 'attributes': true, 'subtree': true}.toJSAnyDeep,
        );

        // Web's Matrix4 lacks value equality, so _buildDialogScene's
        // pushOffset(0, 0) recomposites platform view slots each frame and
        // _applyMutators writes an unscaled then 1 / dpr scaled transform on
        // <flt-platform-view-slot>, emitting style-attribute records at
        // dpr != 1. Exclude only those unrelated slot attribute records while
        // still asserting zero childList mutations anywhere under sceneHost and
        // zero attribute mutations on proxies, their children, canvases, and
        // host elements.
        List<_DomMutationRecord> takeRelevantMutations() {
          records.addAll(observer.takeRecords());
          final List<_DomMutationRecord> relevant = records
              .where(
                (_DomMutationRecord record) =>
                    record.type != 'attributes' ||
                    record.target.tagName.toLowerCase() != 'flt-platform-view-slot',
              )
              .toList();
          records.clear();
          return relevant;
        }

        // Frame 2: reusing the identical Float64List reference -> zero DOM mutations.
        await _renderWithHitTestRegions(_buildDialogScene(dpr), initialPayload);
        expect(takeRelevantMutations(), isEmpty);
        expect(_singleProxy(), proxy);

        // Frame 3: new Float64List with the exact same double values -> zero DOM mutations.
        await _renderWithHitTestRegions(
          _buildDialogScene(dpr),
          _payload(<(int, List<ui.Rect>)>[
            (_pv1, <ui.Rect>[_barrierRect, _dialogRect]),
            (_pv2, <ui.Rect>[]),
          ], dpr),
        );
        expect(takeRelevantMutations(), isEmpty);
        expect(_singleProxy(), proxy);

        // Frame 4: updating the second rect in-place mutates only style attributes,
        // without any childList (node removal/addition) mutations on sceneHost.
        await _renderWithHitTestRegions(
          _buildDialogScene(dpr),
          _payload(<(int, List<ui.Rect>)>[
            (_pv1, <ui.Rect>[_barrierRect, _pv2Rect]),
            (_pv2, <ui.Rect>[]),
          ], dpr),
        );
        final List<_DomMutationRecord> updateMutations = takeRelevantMutations();
        expect(
          updateMutations.where((_DomMutationRecord record) => record.type == 'childList'),
          isEmpty,
        );
        expect(
          updateMutations.where((_DomMutationRecord record) => record.type == 'attributes'),
          isNotEmpty,
        );
        expect(_singleProxy(), proxy);

        // Merged rects from a missing view stay cached across frames with zero
        // DOM mutations for both identical and distinct byte-equal payloads.
        final Float64List mergedPayload = _payload(<(int, List<ui.Rect>)>[
          (_pv1, <ui.Rect>[_dialogRect]),
          (_pv2, <ui.Rect>[_cornerRect]),
        ], dpr);
        await _renderWithHitTestRegions(_buildDialogScene(dpr, includePv2: false), mergedPayload);
        final DomElement mergedProxy = _singleProxy();
        _expectProxyRects(mergedProxy, <ui.Rect>[_dialogRect, _cornerRect]);
        takeRelevantMutations();

        await _renderWithHitTestRegions(_buildDialogScene(dpr, includePv2: false), mergedPayload);
        expect(takeRelevantMutations(), isEmpty);
        expect(_singleProxy(), mergedProxy);

        await _renderWithHitTestRegions(
          _buildDialogScene(dpr, includePv2: false),
          _payload(<(int, List<ui.Rect>)>[
            (_pv1, <ui.Rect>[_dialogRect]),
            (_pv2, <ui.Rect>[_cornerRect]),
          ], dpr),
        );
        expect(takeRelevantMutations(), isEmpty);
        expect(_singleProxy(), mergedProxy);
      });

      test(
        'updates proxies when a platform view becomes known while reusing the same payload',
        () async {
          ui.Scene buildWithUnknownView() => _buildPlatformViewsScene(<(int, ui.Rect)>[
            (_pv1, _pv1Rect),
            (_unknownViewId, _pv2Rect),
          ], dpr);

          final Float64List payload = _payload(<(int, List<ui.Rect>)>[
            (_pv1, <ui.Rect>[_barrierRect]),
            (_unknownViewId, <ui.Rect>[_pv2Rect]),
          ], dpr);

          // Frame 1: _unknownViewId is not known yet, so its rects merge into _pv1's proxy.
          await _renderWithHitTestRegions(buildWithUnknownView(), payload);
          expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy']);
          _expectSingleProxyRects(<ui.Rect>[_barrierRect, _pv2Rect]);

          // Frame 2: _unknownViewId becomes known while the exact same payload
          // reference is reused; its proxy is now inserted separately.
          await createPlatformView(_unknownViewId, _platformViewType);
          await _renderWithHitTestRegions(buildWithUnknownView(), payload);
          expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_unknownViewId', 'proxy']);
          final List<DomElement> proxies = _proxies();
          _expectProxyRects(proxies[0], <ui.Rect>[_barrierRect]);
          _expectProxyRects(proxies[1], <ui.Rect>[_pv2Rect]);

          // Frame 3: _unknownViewId is disposed (knowsViewId: true -> false)
          // while reusing the exact same payload reference; its rects re-merge
          // into _pv1's proxy.
          final DomElement unknownProxy = proxies[1];
          await disposePlatformView(_unknownViewId);
          await _renderWithHitTestRegions(buildWithUnknownView(), payload);
          expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy']);
          expect(unknownProxy.isConnected, isFalse);
          final DomElement remergedProxy = _singleProxy();
          _expectProxyRects(remergedProxy, <ui.Rect>[_barrierRect, _pv2Rect]);

          // Frame 4: devicePixelRatio changes while reusing the exact same
          // payload reference; the proxy updates its transform without
          // replacing its child <div> elements.
          final List<DomElement> childrenBeforeDpr = remergedProxy.children.toList();
          expect(childrenBeforeDpr, hasLength(2));
          final double newDpr = 3 - dpr;
          EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(newDpr);
          await _renderWithHitTestRegions(buildWithUnknownView(), payload);
          expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy']);
          expect(_singleProxy(), remergedProxy);
          final List<DomElement> childrenAfterDpr = remergedProxy.children.toList();
          expect(childrenAfterDpr, hasLength(2));
          expect(childrenAfterDpr[0], childrenBeforeDpr[0]);
          expect(childrenAfterDpr[1], childrenBeforeDpr[1]);
          _expectElementScale(remergedProxy, newDpr);
          _expectProxyRects(remergedProxy, <ui.Rect>[
            _scale(_barrierRect, dpr / newDpr),
            _scale(_pv2Rect, dpr / newDpr),
          ]);
        },
      );

      test('reuses pooled <flt-hit-test-proxy> and child <div> elements across view removal and new view proxy creation', () async {
        // Frame 1: render PV1 with 2 rects and capture its proxy and child <div> elements.
        await renderDialogOverPlatformView();
        final DomElement pv1Proxy = _singleProxy();
        final List<DomElement> pv1Children = pv1Proxy.children.toList();
        expect(pv1Children, hasLength(2));

        // Frame 2: remove PV1 from the scene and clear regions so PV1's proxy and
        // its 2 child <div> elements are released into the pools.
        ui.Scene buildPv2OnlyScene() =>
            _buildPlatformViewsScene(<(int, ui.Rect)>[(_pv2, _pv2Rect)], dpr);

        await _renderWithHitTestRegions(buildPv2OnlyScene(), Float64List(0));
        expect(_proxies(), isEmpty);

        // Frame 3: render PV2 with 1 rect; the pooled <flt-hit-test-proxy> from PV1
        // is reused for PV2 with only 1 pooled child <div> attached (no stale rects).
        await _renderWithHitTestRegions(
          buildPv2OnlyScene(),
          _payload(<(int, List<ui.Rect>)>[
            (_pv2, <ui.Rect>[_pv2Rect]),
          ], dpr),
        );
        expect(_sceneChildren(), <String>['pv-$_pv2', 'proxy']);
        final DomElement pv2Proxy = _singleProxy();
        expect(pv2Proxy, pv1Proxy);
        final List<DomElement> pv2Children = pv2Proxy.children.toList();
        expect(pv2Children, hasLength(1));
        expect(pv2Children.single, isIn(pv1Children));
        _expectElementRect(pv2Children.single, _pv2Rect);
      });

      test('rebuilds proxies for an identical payload reference after null, empty, and embedder '
          'disposal', () async {
        final Float64List payload = _payload(<(int, List<ui.Rect>)>[
          (_pv1, <ui.Rect>[_barrierRect, _dialogRect]),
          (_pv2, <ui.Rect>[]),
        ], dpr);

        await _renderWithHitTestRegions(_buildDialogScene(dpr), payload);
        final DomElement initialProxy = _singleProxy();
        final List<DomElement> initialChildren = initialProxy.children.toList();
        expect(initialChildren, hasLength(2));

        // Clearing via null resets the retained payload reference and returns
        // elements to the pool; reusing the identical reference rebuilds them.
        await renderScene(_buildDialogScene(dpr));
        expect(_proxies(), isEmpty);
        expect(_sceneChildren(), <String>['pv-$_pv1', 'pv-$_pv2']);

        await _renderWithHitTestRegions(_buildDialogScene(dpr), payload);
        expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2']);
        expect(_singleProxy(), initialProxy);
        final List<DomElement> afterNullChildren = _singleProxy().children.toList();
        expect(afterNullChildren, hasLength(2));
        expect(afterNullChildren[0], isIn(initialChildren));
        expect(afterNullChildren[1], isIn(initialChildren));
        _expectSingleProxyRects(<ui.Rect>[_barrierRect, _dialogRect]);

        // Clearing via an empty Float64List also resets the retained reference.
        await _renderWithHitTestRegions(_buildDialogScene(dpr), Float64List(0));
        expect(_proxies(), isEmpty);

        await _renderWithHitTestRegions(_buildDialogScene(dpr), payload);
        expect(_singleProxy(), initialProxy);
        _expectSingleProxyRects(<ui.Rect>[_barrierRect, _dialogRect]);

        // Disposing the same embedder (including redundant dispose calls)
        // clears cached payload/merged-rect state and the element pools; the
        // identical payload reference rebuilds with fresh DOM elements.
        final PlatformViewEmbedder embedder =
            renderer.rasterizers[implicitView.viewId]!.viewEmbedder;
        embedder.debugClear();
        embedder.dispose();
        expect(_proxies(), isEmpty);

        await _renderWithHitTestRegions(_buildDialogScene(dpr), payload);
        expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2']);
        final DomElement rebuiltProxy = _singleProxy();
        expect(rebuiltProxy, isNot(initialProxy));
        _expectProxyRects(rebuiltProxy, <ui.Rect>[_barrierRect, _dialogRect]);
        expect(_elementAt(_dialogPoint), rebuiltProxy.children.toList()[1]);
      });

      test('reordering present platform views with a missing view updates proxies for an identical '
          'payload reference', () async {
        const pv3 = 3;
        final Float64List payload = _payload(<(int, List<ui.Rect>)>[
          (_pv1, <ui.Rect>[_barrierRect]),
          (pv3, <ui.Rect>[_cornerRect]),
          (_pv2, <ui.Rect>[_pv2Rect]),
        ], dpr);

        // Frame 1: [pv1, pv2] with missing pv3 -> pv3 merges into preceding pv1.
        await _renderWithHitTestRegions(_buildDialogScene(dpr), payload);
        expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2', 'proxy']);
        List<DomElement> proxies = _proxies();
        _expectProxyRects(proxies[0], <ui.Rect>[_barrierRect, _cornerRect]);
        _expectProxyRects(proxies[1], <ui.Rect>[_pv2Rect]);

        // Frame 2: reorder to [pv2, pv1] reusing the identical payload reference.
        await _renderWithHitTestRegions(_buildDialogScene(dpr, pv2First: true), payload);
        expect(_sceneChildren(), <String>['pv-$_pv2', 'proxy', 'pv-$_pv1', 'proxy']);
        proxies = _proxies();
        _expectProxyRects(proxies[0], <ui.Rect>[_pv2Rect]);
        _expectProxyRects(proxies[1], <ui.Rect>[_barrierRect, _cornerRect]);
        expect(_elementAt(_pv2Point), proxies[1].children.toList()[0]);
        expect(_elementAt(_cornerPoint), proxies[1].children.toList()[1]);

        // Frame 3: pv3 becomes present and known in [pv2, pv1, pv3] with the
        // identical payload reference -> pv3 gets its own proxy instead of merging.
        await createPlatformView(pv3, _platformViewType);
        await _renderWithHitTestRegions(
          _buildPlatformViewsScene(<(int, ui.Rect)>[
            (_pv2, _pv2Rect),
            (_pv1, _pv1Rect),
            (pv3, _cornerRect),
          ], dpr),
          payload,
        );
        expect(_sceneChildren(), <String>[
          'pv-$_pv2',
          'proxy',
          'pv-$_pv1',
          'proxy',
          'pv-$pv3',
          'proxy',
        ]);
        proxies = _proxies();
        _expectProxyRects(proxies[0], <ui.Rect>[_pv2Rect]);
        _expectProxyRects(proxies[1], <ui.Rect>[_barrierRect]);
        _expectProxyRects(proxies[2], <ui.Rect>[_cornerRect]);

        // Frame 4: only [pv2] remains with the identical payload reference ->
        // leading missing groups (pv1 and pv3) have no preceding view and drop.
        await _renderWithHitTestRegions(
          _buildPlatformViewsScene(<(int, ui.Rect)>[(_pv2, _pv2Rect)], dpr),
          payload,
        );
        expect(_sceneChildren(), <String>['pv-$_pv2', 'proxy']);
        _expectSingleProxyRects(<ui.Rect>[_pv2Rect]);
      });

      test('manages hit-test proxies and per-view device pixel ratio independently across multiple FlutterViews, moving platform views, and view removal', () async {
        final initialView2Dpr = dpr == 1 ? 2.0 : 1.0;
        final _CustomDprEngineFlutterView view2 = _registerCustomDprView(initialView2Dpr);

        const view2ProxyRect = ui.Rect.fromLTWH(100, 75, 40, 40);
        final Float64List implicitPayload = _payload(<(int, List<ui.Rect>)>[
          (_pv1, <ui.Rect>[_barrierRect]),
        ], dpr);
        final Float64List view2Payload = _payload(<(int, List<ui.Rect>)>[
          (_pv2, <ui.Rect>[view2ProxyRect]),
        ], initialView2Dpr);

        Future<void> renderImplicitPv1() => _renderViewWithHitTestRegions(
          implicitView,
          _buildPlatformViewsScene(<(int, ui.Rect)>[(_pv1, _pv1Rect)], dpr, pushOffset: false),
          implicitPayload,
        );

        Future<void> renderView2Pv2(Float64List? regions) => _renderViewWithHitTestRegions(
          view2,
          _buildPlatformViewsScene(
            <(int, ui.Rect)>[(_pv2, _pv2Rect)],
            initialView2Dpr,
            pushOffset: false,
          ),
          regions,
        );

        void expectImplicitPv1Intact() {
          final DomElement proxy = _proxies(implicitView).single;
          _expectElementRect(_platformViewSlot(_pv1, implicitView), _pv1Rect, view: implicitView);
          _expectElementScale(proxy, dpr);
          _expectProxyRects(proxy, <ui.Rect>[_barrierRect], view: implicitView);
        }

        // 1. Render separate platform views and payloads into implicitView (at
        // dpr) and view2 (at initialView2Dpr != dpr).
        await renderImplicitPv1();
        await renderView2Pv2(view2Payload);

        expect(_sceneChildren(implicitView), <String>['pv-$_pv1', 'proxy']);
        expectImplicitPv1Intact();

        expect(_sceneChildren(view2), <String>['pv-$_pv2', 'proxy']);
        final DomElement initialView2Proxy = _proxies(view2).single;
        final DomElement initialView2ProxyChild = initialView2Proxy.children.single;
        _expectElementRect(_platformViewSlot(_pv2, view2), _pv2Rect, view: view2);
        _expectElementScale(initialView2Proxy, initialView2Dpr);
        _expectProxyRects(initialView2Proxy, <ui.Rect>[view2ProxyRect], view: view2);

        // Overlapping FlutterViews keep pointer-events: auto on <flutter-view> and
        // <flt-glass-pane>, so view2 stacks above implicitView in DOM hit testing.
        expect(view2.dom.rootElement.style.pointerEvents, isNot('none'));
        expect(view2.dom.platformViewsHost.style.pointerEvents, isNot('none'));
        expect(view2.dom.sceneHost.style.pointerEvents, 'none');
        final ui.Offset dialogClient = _toClient(_dialogPoint, view: view2);
        expect(
          domDocument.elementFromPoint(dialogClient.dx.round(), dialogClient.dy.round()),
          view2.dom.platformViewsHost,
        );
        expect(_elementAt(_dialogPoint, view: view2), initialView2ProxyChild);
        expect(_platformViewIdOf(_elementAt(_pv2Point, view: view2)), _pv2);

        // Changing view2's DPR independently while re-rendering the same
        // physical scene and payload reference rescales both its platform view
        // slot and its proxy (reusing child <div> elements) without affecting
        // implicitView.
        const updatedView2Dpr = 4.0;
        view2.devicePixelRatio = updatedView2Dpr;
        await renderView2Pv2(view2Payload);
        final double dprRatio = initialView2Dpr / updatedView2Dpr;
        expect(_proxies(view2).single, initialView2Proxy);
        expect(initialView2Proxy.children.single, initialView2ProxyChild);
        _expectElementScale(initialView2Proxy, updatedView2Dpr);
        _expectProxyRects(initialView2Proxy, <ui.Rect>[
          _scale(view2ProxyRect, dprRatio),
        ], view: view2);
        _expectElementRect(_platformViewSlot(_pv2, view2), _scale(_pv2Rect, dprRatio), view: view2);
        expectImplicitPv1Intact();
        view2.devicePixelRatio = initialView2Dpr;

        // 2. Move _pv2 from view2 to implicitView.
        await _renderViewWithHitTestRegions(
          implicitView,
          _buildPlatformViewsScene(
            <(int, ui.Rect)>[(_pv1, _pv1Rect), (_pv2, _pv2Rect)],
            dpr,
            pushOffset: false,
          ),
          _payload(<(int, List<ui.Rect>)>[
            (_pv1, <ui.Rect>[_barrierRect]),
            (_pv2, <ui.Rect>[view2ProxyRect]),
          ], dpr),
        );
        await _renderViewWithHitTestRegions(
          view2,
          _buildPlatformViewsScene(const <(int, ui.Rect)>[], initialView2Dpr, pushOffset: false),
          null,
        );

        expect(_proxies(view2), isEmpty);
        expect(_sceneChildren(view2), isEmpty);
        expect(_sceneChildren(implicitView), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2', 'proxy']);
        expect(_proxies(implicitView), hasLength(2));

        // 3. Move _pv2 back into view2, then render view2 with a zero-rect group
        // ([_pv2, 0]) -> view2's proxies are cleared while implicitView stays intact.
        await renderImplicitPv1();
        await renderView2Pv2(view2Payload);
        expect(_proxies(view2), hasLength(1));

        await renderView2Pv2(Float64List.fromList(<double>[_pv2.toDouble(), 0]));
        expect(_proxies(view2), isEmpty);
        expect(_sceneChildren(view2), <String>['pv-$_pv2']);
        expect(_proxies(implicitView), hasLength(1));

        // 4. Re-render view2 with a proxy, clear it via an unattached Scene
        // while _pv2 stays in view2, re-apply with the identical payload
        // reference, then dispose and unregister view2.
        await renderView2Pv2(view2Payload);
        expect(_proxies(view2), hasLength(1));

        final ui.Scene unattachedScene = _buildPlatformViewsScene(
          <(int, ui.Rect)>[(_pv2, _pv2Rect)],
          initialView2Dpr,
          pushOffset: false,
        );
        addTearDown(unattachedScene.dispose);
        await renderer.renderScene(
          unattachedScene,
          view2,
          size: ui.Size(800 * initialView2Dpr, 600 * initialView2Dpr),
        );
        expect(_proxies(view2), isEmpty);
        expect(_sceneChildren(view2), <String>['pv-$_pv2']);
        expect(_proxies(implicitView), hasLength(1));

        await renderView2Pv2(view2Payload);
        final DomElement view2Proxy = _proxies(view2).single;
        _expectElementScale(view2Proxy, initialView2Dpr);
        _expectProxyRects(view2Proxy, <ui.Rect>[view2ProxyRect], view: view2);

        EnginePlatformDispatcher.instance.viewManager.disposeAndUnregisterView(view2.viewId);
        expect(renderer.rasterizers[view2.viewId], isNull);
        expect(view2Proxy.isConnected, isFalse);
        expect(_proxies(view2), isEmpty);
        expect(_proxies(implicitView), hasLength(1));
        expect(_sceneChildren(implicitView), <String>['pv-$_pv1', 'proxy']);
      });
    });
  }

  // Queues Frame N (holding in `prepareToDraw` then `rasterize`), drops Frame
  // N + 1 from `renderQueue.next` by queuing Frame N + 2 with [finalRegions],
  // verifies Frame N commits its own regions first, and then lets Frame N + 2
  // commit [finalRegions].
  Future<void> expectAtomicRenderQueuePairing({
    required Float64List? finalRegions,
    required void Function() expectAfterFinalScene,
  }) async {
    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
    await createPlatformView(_pv1, _platformViewType);
    await createPlatformView(_pv2, _platformViewType);

    final _HoldingViewRasterizer holdingRasterizer = _installHoldingRasterizer();
    const frameSize = ui.Size(400, 300);

    // Frame N: pauses in prepareToDraw() before updateHitTestRegions/submitFrame.
    final scene1PrepareStarted = Completer<void>();
    final scene1PrepareHold = Completer<void>();
    holdingRasterizer
      ..prepareStarted = scene1PrepareStarted
      ..prepareCompleter = scene1PrepareHold;

    final ui.Scene scene1 = _buildDialogScene(1);
    addTearDown(scene1.dispose);
    ui_web.setSceneHitTestRegions(
      scene1,
      _payload(<(int, List<ui.Rect>)>[
        (_pv1, <ui.Rect>[_barrierRect]),
      ], 1),
    );
    final Future<void> frame1Done = renderer.renderScene(scene1, implicitView, size: frameSize);
    await scene1PrepareStarted.future;
    expect(_proxies(), isEmpty);

    // While Frame N awaits prepareToDraw(), queue Frame N + 1 and then replace
    // it in renderQueue.next with Frame N + 2.
    final ui.Scene scene2 = _buildDialogScene(1);
    addTearDown(scene2.dispose);
    ui_web.setSceneHitTestRegions(
      scene2,
      _payload(<(int, List<ui.Rect>)>[
        (_pv1, <ui.Rect>[_pv2Rect]),
      ], 1),
    );
    final Future<void> frame2Done = renderer.renderScene(scene2, implicitView, size: frameSize);

    final ui.Scene scene3 = _buildDialogScene(1);
    addTearDown(scene3.dispose);
    if (finalRegions != null) {
      ui_web.setSceneHitTestRegions(scene3, finalRegions);
    }
    final Future<void> frame3Done = renderer.renderScene(scene3, implicitView, size: frameSize);

    // Frame N + 1 was dropped from renderQueue.next without rendering.
    await expectLater(frame2Done, completes);
    expect(_proxies(), isEmpty);

    // Hold Frame N inside rasterize() to verify it does not commit proxies
    // until rasterization completes, then hold Frame N + 2 in prepareToDraw()
    // so we can verify Frame N committed its own regions before Frame N + 2
    // updates them.
    final scene1RasterizeStarted = Completer<void>();
    final scene1RasterizeHold = Completer<void>();
    holdingRasterizer
      ..prepareStarted = null
      ..prepareCompleter = null
      ..rasterizeStarted = scene1RasterizeStarted
      ..rasterizeCompleter = scene1RasterizeHold;
    scene1PrepareHold.complete();

    await scene1RasterizeStarted.future;
    expect(holdingRasterizer.rasterizeCallCount, 1);
    expect(_proxies(), isEmpty);

    final scene3PrepareStarted = Completer<void>();
    final scene3PrepareHold = Completer<void>();
    holdingRasterizer
      ..prepareStarted = scene3PrepareStarted
      ..prepareCompleter = scene3PrepareHold
      ..rasterizeStarted = null
      ..rasterizeCompleter = null;
    scene1RasterizeHold.complete();

    await Future.wait(<Future<void>>[frame1Done, scene3PrepareStarted.future]);
    expect(holdingRasterizer.rasterizeCallCount, 1);
    expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2']);
    _expectSingleProxyRects(<ui.Rect>[_barrierRect]);

    // Release Frame N + 2; it renders next and applies its own regions.
    holdingRasterizer
      ..prepareStarted = null
      ..prepareCompleter = null;
    scene3PrepareHold.complete();

    await frame3Done;
    expect(holdingRasterizer.rasterizeCallCount, 2);
    expectAfterFinalScene();
  }

  test(
    'pairs hit-test regions atomically with each queued scene across RenderQueue and prepareToDraw',
    () => expectAtomicRenderQueuePairing(
      finalRegions: _payload(<(int, List<ui.Rect>)>[
        (_pv1, <ui.Rect>[_dialogRect]),
      ], 1),
      expectAfterFinalScene: () {
        expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2']);
        _expectSingleProxyRects(<ui.Rect>[_dialogRect]);
      },
    ),
  );

  ui.Scene buildPlatformViewsScene(List<int> viewIds) {
    final sb = ui.SceneBuilder();
    sb.pushOffset(0, 0);
    for (final viewId in viewIds) {
      sb.addPlatformView(
        viewId,
        offset: _pv1Rect.topLeft,
        width: _pv1Rect.width,
        height: _pv1Rect.height,
      );
    }
    sb.pop();
    return sb.build();
  }

  test('does not emit hit-test proxies for isVisible: false platform views', () async {
    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
    await createPlatformView(_pv1, _platformViewType);
    await createPlatformView(_pv3, _invisiblePlatformViewType);

    expect(ui_web.isPlatformViewInvisible(_pv1), isFalse);
    expect(ui_web.isPlatformViewInvisible(_pv3), isTrue);
    expect(ui_web.isPlatformViewInvisible(_unknownViewId), isFalse);

    // A scene containing only an invisible platform view emits no proxy even
    // when hit-test regions target its viewId.
    await _renderWithHitTestRegions(
      buildPlatformViewsScene(<int>[_pv3]),
      _payload(<(int, List<ui.Rect>)>[
        (_pv3, <ui.Rect>[_barrierRect]),
      ], 1),
    );
    expect(_proxies(), isEmpty);
    expect(_sceneChildren(), <String>['pv-$_pv3']);

    // In a scene with an invisible platform view followed by a visible sibling,
    // only the visible platform view receives a proxy (and the leading
    // invisible view's rects are dropped because no visible view precedes it).
    await _renderWithHitTestRegions(
      buildPlatformViewsScene(<int>[_pv3, _pv1]),
      _payload(<(int, List<ui.Rect>)>[
        (_pv3, <ui.Rect>[_barrierRect]),
        (_pv1, <ui.Rect>[_dialogRect]),
      ], 1),
    );
    expect(_sceneChildren(), <String>['pv-$_pv3', 'pv-$_pv1', 'proxy']);
    _expectSingleProxyRects(<ui.Rect>[_dialogRect]);
  });

  test('merges hit-test regions of skipped isVisible: false platform views into the preceding visible platform view', () async {
    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
    await createPlatformView(_pv1, _platformViewType);
    await createPlatformView(_pv2, _invisiblePlatformViewType);
    await createPlatformView(_pv3, _invisiblePlatformViewType);

    // When a visible platform view has rects and is followed by an invisible
    // platform view whose group also has rects (for example if async 'create'
    // completed after the framework walk), the skipped view's rects merge
    // into the preceding visible platform view's proxy.
    await _renderWithHitTestRegions(
      buildPlatformViewsScene(<int>[_pv1, _pv2, _pv3]),
      _payload(<(int, List<ui.Rect>)>[
        (_pv1, <ui.Rect>[_barrierRect]),
        (_pv2, <ui.Rect>[_dialogRect]),
        (_pv3, <ui.Rect>[_pv2Rect]),
      ], 1),
    );
    expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2', 'pv-$_pv3']);
    _expectSingleProxyRects(<ui.Rect>[_barrierRect, _dialogRect, _pv2Rect]);

    // Even when the preceding visible platform view had no rects of its own,
    // rects from a following skipped invisible view create a proxy right
    // after that visible platform view.
    await _renderWithHitTestRegions(
      buildPlatformViewsScene(<int>[_pv1, _pv2]),
      _payload(<(int, List<ui.Rect>)>[
        (_pv1, <ui.Rect>[]),
        (_pv2, <ui.Rect>[_dialogRect]),
      ], 1),
    );
    expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2']);
    _expectSingleProxyRects(<ui.Rect>[_dialogRect]);
  });

  test(
    'disposing and recreating platform views with flipped isVisible updates hit-test proxies',
    () async {
      EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
      await createPlatformView(_pv1, _platformViewType);
      await createPlatformView(_pv3, _invisiblePlatformViewType);

      await _renderWithHitTestRegions(
        buildPlatformViewsScene(<int>[_pv3, _pv1]),
        _payload(<(int, List<ui.Rect>)>[
          (_pv3, <ui.Rect>[_barrierRect]),
          (_pv1, <ui.Rect>[_dialogRect]),
        ], 1),
      );
      expect(_sceneChildren(), <String>['pv-$_pv3', 'pv-$_pv1', 'proxy']);
      _expectSingleProxyRects(<ui.Rect>[_dialogRect]);

      // Disposing the invisible view and rendering without it keeps _pv1's proxy
      // intact even when stale regions still reference _pv3.
      await disposePlatformView(_pv3);
      await _renderWithHitTestRegions(
        buildPlatformViewsScene(<int>[_pv1]),
        _payload(<(int, List<ui.Rect>)>[
          (_pv3, <ui.Rect>[_barrierRect]),
          (_pv1, <ui.Rect>[_dialogRect]),
        ], 1),
      );
      expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy']);
      _expectSingleProxyRects(<ui.Rect>[_dialogRect]);

      // Recreating _pv3 with a visible factory allows proxies for it, while
      // recreating _pv1 with an invisible factory removes its own proxy and
      // merges its rects into the preceding visible _pv3 proxy.
      await createPlatformView(_pv3, _platformViewType);
      expect(ui_web.isPlatformViewInvisible(_pv3), isFalse);

      await disposePlatformView(_pv1);
      await createPlatformView(_pv1, _invisiblePlatformViewType);
      expect(ui_web.isPlatformViewInvisible(_pv1), isTrue);

      await _renderWithHitTestRegions(
        buildPlatformViewsScene(<int>[_pv3, _pv1]),
        _payload(<(int, List<ui.Rect>)>[
          (_pv3, <ui.Rect>[_pv2Rect]),
          (_pv1, <ui.Rect>[_barrierRect]),
        ], 1),
      );
      expect(_sceneChildren(), <String>['pv-$_pv3', 'proxy', 'pv-$_pv1']);
      _expectSingleProxyRects(<ui.Rect>[_pv2Rect, _barrierRect]);
    },
  );

  test('reordered scenes, omitted visible views, and unchanged-payload visibility flips preserve hit-test proxy order', () async {
    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
    await createPlatformView(_pv1, _platformViewType);
    await createPlatformView(_pv2, _invisiblePlatformViewType);
    await createPlatformView(_pv3, _platformViewType);

    // Reordered scene with both visible views in the payload: _pv3 keeps its
    // own proxy in scene order while invisible _pv2 merges into _pv1.
    await _renderWithHitTestRegions(
      buildPlatformViewsScene(<int>[_pv3, _pv1, _pv2]),
      _payload(<(int, List<ui.Rect>)>[
        (_pv1, <ui.Rect>[_barrierRect]),
        (_pv2, <ui.Rect>[_dialogRect]),
        (_pv3, <ui.Rect>[_pv2Rect]),
      ], 1),
    );
    expect(_sceneChildren(), <String>['pv-$_pv3', 'proxy', 'pv-$_pv1', 'proxy', 'pv-$_pv2']);
    List<DomElement> proxies = _proxies();
    _expectProxyRects(proxies[0], <ui.Rect>[_pv2Rect]);
    _expectProxyRects(proxies[1], <ui.Rect>[_barrierRect, _dialogRect]);

    // When invisible _pv2 follows _pv3 in scene order ([_pv3, _pv2, _pv1]) but
    // follows _pv1 in payload order, pre-rasterize skipping merges _pv2 into
    // _pv1 rather than post-rasterize scene predecessor _pv3.
    await _renderWithHitTestRegions(
      buildPlatformViewsScene(<int>[_pv3, _pv2, _pv1]),
      _payload(<(int, List<ui.Rect>)>[
        (_pv1, <ui.Rect>[_barrierRect]),
        (_pv2, <ui.Rect>[_dialogRect]),
        (_pv3, <ui.Rect>[_pv2Rect]),
      ], 1),
    );
    expect(_sceneChildren(), <String>['pv-$_pv3', 'proxy', 'pv-$_pv2', 'pv-$_pv1', 'proxy']);
    proxies = _proxies();
    _expectProxyRects(proxies[0], <ui.Rect>[_pv2Rect]);
    _expectProxyRects(proxies[1], <ui.Rect>[_barrierRect, _dialogRect]);

    // Scene order has visible _pv3 (omitted from payload) before visible
    // _pv1 and invisible _pv2. Payload order merges _pv2 into _pv1, places
    // the merged proxy after _pv1, and creates no proxy for _pv3 or _pv2.
    final Float64List payload = _payload(<(int, List<ui.Rect>)>[
      (_pv1, <ui.Rect>[_barrierRect]),
      (_pv2, <ui.Rect>[_dialogRect]),
    ], 1);
    await _renderWithHitTestRegions(buildPlatformViewsScene(<int>[_pv3, _pv1, _pv2]), payload);
    expect(_sceneChildren(), <String>['pv-$_pv3', 'pv-$_pv1', 'proxy', 'pv-$_pv2']);
    _expectSingleProxyRects(<ui.Rect>[_barrierRect, _dialogRect]);

    // Flipping _pv2 to visible and re-submitting the exact same Float64List
    // payload instance invalidates _mergedHitTestRectsCache and emits
    // separate proxies for _pv1 and _pv2.
    await disposePlatformView(_pv2);
    await createPlatformView(_pv2, _platformViewType);
    await _renderWithHitTestRegions(buildPlatformViewsScene(<int>[_pv3, _pv1, _pv2]), payload);
    expect(_sceneChildren(), <String>['pv-$_pv3', 'pv-$_pv1', 'proxy', 'pv-$_pv2', 'proxy']);
    proxies = _proxies();
    _expectProxyRects(proxies[0], <ui.Rect>[_barrierRect]);
    _expectProxyRects(proxies[1], <ui.Rect>[_dialogRect]);
  });

  for (final (String description, void Function(int viewId) pruneView)
      in <(String, void Function(int viewId))>[
        ('cleared from the PlatformViewManager', PlatformViewManager.instance.clearPlatformView),
        (
          'disposed by the embedder',
          (int viewId) =>
              renderer.rasterizers[implicitView.viewId]!.viewEmbedder.disposeView(viewId),
        ),
      ]) {
    test('pruning a visible view $description mid-composition skips surviving isVisible: false '
        'views when re-merging rects', () async {
      EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
      const frameSize = ui.Size(400, 300);

      // Case 1: only an invisible view (_pv2) precedes pruned visible _pv3.
      // _pv2 must never receive _pv3's re-merged rects.
      await createPlatformView(_pv2, _invisiblePlatformViewType);
      await createPlatformView(_pv3, _platformViewType);

      final _HoldingViewRasterizer holdingRasterizer = _installHoldingRasterizer();
      final rasterizeStarted1 = Completer<void>();
      final rasterizeHold1 = Completer<void>();
      holdingRasterizer
        ..rasterizeStarted = rasterizeStarted1
        ..rasterizeCompleter = rasterizeHold1;

      final ui.Scene scene1 = buildPlatformViewsScene(<int>[_pv2, _pv3]);
      addTearDown(scene1.dispose);
      ui_web.setSceneHitTestRegions(
        scene1,
        _payload(<(int, List<ui.Rect>)>[
          (_pv3, <ui.Rect>[_cornerRect]),
        ], 1),
      );
      final Future<void> rendered1 = renderer.renderScene(scene1, implicitView, size: frameSize);
      await rasterizeStarted1.future;

      pruneView(_pv3);
      rasterizeHold1.complete();
      await rendered1;

      expect(_sceneChildren(), <String>['pv-$_pv2']);
      expect(_proxies(), isEmpty);

      // Case 2: visible _pv1 -> surviving invisible _pv2 -> pruned visible _pv3.
      // _pv3's rects must skip _pv2 and merge into _pv1.
      await disposePlatformView(_pv3);
      await createPlatformView(_pv1, _platformViewType);
      await createPlatformView(_pv3, _platformViewType);

      final rasterizeStarted2 = Completer<void>();
      final rasterizeHold2 = Completer<void>();
      holdingRasterizer
        ..rasterizeStarted = rasterizeStarted2
        ..rasterizeCompleter = rasterizeHold2;

      final ui.Scene scene2 = _buildPlatformViewsScene(<(int, ui.Rect)>[
        (_pv1, _pv1Rect),
        (_pv2, _pv2Rect),
        (_pv3, _pv2Rect),
      ], 1);
      addTearDown(scene2.dispose);
      ui_web.setSceneHitTestRegions(
        scene2,
        _payload(<(int, List<ui.Rect>)>[
          (_pv1, <ui.Rect>[_dialogRect]),
          (_pv3, <ui.Rect>[_cornerRect]),
        ], 1),
      );
      final Future<void> rendered2 = renderer.renderScene(scene2, implicitView, size: frameSize);
      await rasterizeStarted2.future;

      pruneView(_pv3);
      rasterizeHold2.complete();
      await rendered2;

      expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2']);
      _expectSingleProxyRects(<ui.Rect>[_dialogRect, _cornerRect]);
      expect(_elementAt(_cornerPoint), _singleProxy().children.toList().last);
    });
  }

  test('flipping a view to isVisible: false during async rasterize() prunes its proxy without '
      'disposing the platform view', () async {
    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
    await createPlatformView(_pv1, _platformViewType);
    await createPlatformView(_pv2, _platformViewType);
    const frameSize = ui.Size(400, 300);

    final Float64List regions = _payload(<(int, List<ui.Rect>)>[
      (_pv1, <ui.Rect>[_dialogRect]),
      (_pv2, <ui.Rect>[_cornerRect]),
    ], 1);

    final _HoldingViewRasterizer holdingRasterizer = _installHoldingRasterizer();
    final ui.Scene initialScene = _buildPlatformViewsScene(<(int, ui.Rect)>[
      (_pv1, _pv1Rect),
      (_pv2, _pv2Rect),
    ], 1);
    addTearDown(initialScene.dispose);
    ui_web.setSceneHitTestRegions(initialScene, regions);
    await renderer.renderScene(initialScene, implicitView, size: frameSize);
    expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2', 'proxy']);
    final DomElement oldPv2Proxy = _proxies()[1];

    // Frame 2 starts with _pv2 visible, then _pv2 is disposed and recreated as
    // isVisible: false while rasterize() awaits (so knowsViewId(_pv2) stays true).
    final rasterizeStarted = Completer<void>();
    final rasterizeHold = Completer<void>();
    holdingRasterizer
      ..rasterizeStarted = rasterizeStarted
      ..rasterizeCompleter = rasterizeHold;

    final ui.Scene nextScene = _buildPlatformViewsScene(<(int, ui.Rect)>[
      (_pv1, _pv1Rect),
      (_pv2, _pv2Rect),
    ], 1);
    addTearDown(nextScene.dispose);
    ui_web.setSceneHitTestRegions(nextScene, regions);
    final Future<void> rendered = renderer.renderScene(nextScene, implicitView, size: frameSize);
    await rasterizeStarted.future;

    await disposePlatformView(_pv2);
    await createPlatformView(_pv2, _invisiblePlatformViewType);
    expect(PlatformViewManager.instance.knowsViewId(_pv2), isTrue);
    expect(PlatformViewManager.instance.isInvisible(_pv2), isTrue);

    rasterizeHold.complete();
    await rendered;

    // _pv2 remains mounted, its old DOM proxy is removed, and its rects merge
    // into _pv1's proxy.
    expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2']);
    _expectSingleProxyRects(<ui.Rect>[_dialogRect, _cornerRect]);
    expect(oldPv2Proxy.isConnected, isFalse);
    expect(_elementAt(_cornerPoint), _singleProxy().children.toList().last);
  });

  for (final (
        String description,
        Future<void> Function() mutatePv2,
        List<String> expectedSceneChildren,
      )
      in <(String, Future<void> Function(), List<String>)>[
        (
          'cleared from the PlatformViewManager',
          () async => PlatformViewManager.instance.clearPlatformView(_pv2),
          <String>['pv-$_pv1', 'proxy'],
        ),
        (
          'flipped to isVisible: false',
          () async {
            await disposePlatformView(_pv2);
            await createPlatformView(_pv2, _invisiblePlatformViewType);
          },
          <String>['pv-$_pv1', 'proxy', 'pv-$_pv2'],
        ),
      ]) {
    test('reuses unclaimed preceding proxy without reinserting it when a view is $description '
        'during async rasterize()', () async {
      EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
      await createPlatformView(_pv1, _platformViewType);
      await createPlatformView(_pv2, _platformViewType);
      const frameSize = ui.Size(400, 300);

      final _HoldingViewRasterizer holdingRasterizer = _installHoldingRasterizer();
      final ui.Scene frame1 = _buildPlatformViewsScene(<(int, ui.Rect)>[
        (_pv1, _pv1Rect),
        (_pv2, _pv2Rect),
      ], 1);
      addTearDown(frame1.dispose);
      ui_web.setSceneHitTestRegions(
        frame1,
        _payload(<(int, List<ui.Rect>)>[
          (_pv1, <ui.Rect>[_dialogRect]),
          (_pv2, <ui.Rect>[_cornerRect]),
        ], 1),
      );
      await renderer.renderScene(frame1, implicitView, size: frameSize);
      expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2', 'proxy']);
      final List<DomElement> initialProxies = _proxies();
      final DomElement oldPv1Proxy = initialProxies[0];
      final DomElement oldPv2Proxy = initialProxies[1];

      // Frame 2 omits rects for _pv1 before rasterization, leaving _pv1's
      // previous proxy entry unclaimed in _activeComposition until _pv2 is
      // pruned post-rasterization and re-merged into _pv1.
      final rasterizeStarted = Completer<void>();
      final rasterizeHold = Completer<void>();
      addTearDown(() {
        if (!rasterizeHold.isCompleted) {
          rasterizeHold.complete();
        }
      });
      holdingRasterizer
        ..rasterizeStarted = rasterizeStarted
        ..rasterizeCompleter = rasterizeHold;

      final ui.Scene frame2 = _buildPlatformViewsScene(<(int, ui.Rect)>[
        (_pv1, _pv1Rect),
        (_pv2, _pv2Rect),
      ], 1);
      addTearDown(frame2.dispose);
      ui_web.setSceneHitTestRegions(
        frame2,
        _payload(<(int, List<ui.Rect>)>[
          (_pv1, <ui.Rect>[]),
          (_pv2, <ui.Rect>[_cornerRect]),
        ], 1),
      );
      final Future<void> rendered = renderer.renderScene(frame2, implicitView, size: frameSize);
      await rasterizeStarted.future;

      final records = <_DomMutationRecord>[];
      final _DomMutationObserver observer = _createDomMutationObserver(records);
      addTearDown(() => observer.disconnect());
      observer.observe(
        holdingRasterizer.sceneElement,
        <String, Object>{'childList': true}.toJSAnyDeep,
      );

      await mutatePv2();
      rasterizeHold.complete();
      await rendered;

      records.addAll(observer.takeRecords());
      expect(_sceneChildren(), expectedSceneChildren);
      expect(oldPv2Proxy.isConnected, isFalse);
      expect(oldPv1Proxy.isConnected, isTrue);
      expect(_singleProxy(), oldPv1Proxy);
      _expectSingleProxyRects(<ui.Rect>[_cornerRect]);
      expect(_elementAt(_cornerPoint), oldPv1Proxy.children.single);
      expect(
        records.where((_DomMutationRecord record) => record.removedNodes.contains(oldPv1Proxy)),
        isEmpty,
        reason: 'Expected existing _pv1 proxy not to be detached from sceneHost.',
      );
      expect(
        records.where((_DomMutationRecord record) => record.addedNodes.contains(oldPv1Proxy)),
        isEmpty,
        reason: 'Expected existing _pv1 proxy not to be reinserted into sceneHost.',
      );
    });
  }

  test('preserves paint order when one view flips to isVisible: false and a later view is cleared '
      'during the same async rasterize()', () async {
    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
    await createPlatformView(_pv1, _platformViewType);
    await createPlatformView(_pv2, _platformViewType);
    await createPlatformView(_pv3, _platformViewType);
    const frameSize = ui.Size(400, 300);

    final _HoldingViewRasterizer holdingRasterizer = _installHoldingRasterizer();
    final rasterizeStarted = Completer<void>();
    final rasterizeHold = Completer<void>();
    addTearDown(() {
      if (!rasterizeHold.isCompleted) {
        rasterizeHold.complete();
      }
    });
    holdingRasterizer
      ..rasterizeStarted = rasterizeStarted
      ..rasterizeCompleter = rasterizeHold;

    final ui.Scene scene = _buildPlatformViewsScene(<(int, ui.Rect)>[
      (_pv1, _pv1Rect),
      (_pv2, _pv2Rect),
      (_pv3, _pv2Rect),
    ], 1);
    addTearDown(scene.dispose);
    ui_web.setSceneHitTestRegions(
      scene,
      _payload(<(int, List<ui.Rect>)>[
        (_pv1, <ui.Rect>[_barrierRect]),
        (_pv2, <ui.Rect>[_dialogRect]),
        (_pv3, <ui.Rect>[_cornerRect]),
      ], 1),
    );
    final Future<void> rendered = renderer.renderScene(scene, implicitView, size: frameSize);
    await rasterizeStarted.future;

    await disposePlatformView(_pv2);
    await createPlatformView(_pv2, _invisiblePlatformViewType);
    PlatformViewManager.instance.clearPlatformView(_pv3);
    expect(PlatformViewManager.instance.knowsViewId(_pv2), isTrue);
    expect(PlatformViewManager.instance.isInvisible(_pv2), isTrue);
    expect(PlatformViewManager.instance.knowsViewId(_pv3), isFalse);

    rasterizeHold.complete();
    await rendered;

    expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2']);
    _expectSingleProxyRects(<ui.Rect>[_barrierRect, _dialogRect, _cornerRect]);
    expect(_elementAt(_dialogPoint), _singleProxy().children.toList()[1]);
    expect(_elementAt(_cornerPoint), _singleProxy().children.toList()[2]);
  });

  test(
    'flipping the only visible view to isVisible: false during async rasterize() drops its proxy '
    'and leaves invisible views mounted',
    () async {
      EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
      await createPlatformView(_pv1, _platformViewType);
      const frameSize = ui.Size(400, 300);
      final Float64List regions = _payload(<(int, List<ui.Rect>)>[
        (_pv1, <ui.Rect>[_dialogRect]),
      ], 1);
      final _HoldingViewRasterizer holdingRasterizer = _installHoldingRasterizer();

      // Sole platform view flipping invisible on a same-order frame.
      final ui.Scene soleInitial = _buildPlatformViewsScene(<(int, ui.Rect)>[(_pv1, _pv1Rect)], 1);
      addTearDown(soleInitial.dispose);
      ui_web.setSceneHitTestRegions(soleInitial, regions);
      await renderer.renderScene(soleInitial, implicitView, size: frameSize);
      expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy']);
      final DomElement oldSoleProxy = _singleProxy();

      final ui.Scene soleNext = _buildPlatformViewsScene(<(int, ui.Rect)>[(_pv1, _pv1Rect)], 1);
      addTearDown(soleNext.dispose);
      await _renderDuringRasterize(holdingRasterizer, soleNext, regions, () async {
        await disposePlatformView(_pv1);
        await createPlatformView(_pv1, _invisiblePlatformViewType);
      });
      expect(_sceneChildren(), <String>['pv-$_pv1']);
      expect(_proxies(), isEmpty);
      expect(oldSoleProxy.isConnected, isFalse);

      // Visible view preceded only by an already-invisible view must not leak
      // rects onto the invisible sibling when it flips to isVisible: false.
      await disposePlatformView(_pv1);
      await createPlatformView(_pv1, _platformViewType);
      await createPlatformView(_pv2, _invisiblePlatformViewType);
      final ui.Scene pairInitial = _buildPlatformViewsScene(<(int, ui.Rect)>[
        (_pv2, _pv2Rect),
        (_pv1, _pv1Rect),
      ], 1);
      addTearDown(pairInitial.dispose);
      ui_web.setSceneHitTestRegions(pairInitial, regions);
      await renderer.renderScene(pairInitial, implicitView, size: frameSize);
      expect(_sceneChildren(), <String>['pv-$_pv2', 'pv-$_pv1', 'proxy']);
      final DomElement oldPairProxy = _singleProxy();

      final ui.Scene pairNext = _buildPlatformViewsScene(<(int, ui.Rect)>[
        (_pv2, _pv2Rect),
        (_pv1, _pv1Rect),
      ], 1);
      addTearDown(pairNext.dispose);
      await _renderDuringRasterize(holdingRasterizer, pairNext, regions, () async {
        await disposePlatformView(_pv1);
        await createPlatformView(_pv1, _invisiblePlatformViewType);
      });
      expect(_sceneChildren(), <String>['pv-$_pv2', 'pv-$_pv1']);
      expect(_proxies(), isEmpty);
      expect(oldPairProxy.isConnected, isFalse);
    },
  );

  test('preserves paint order when a view is pruned and a later view flips to isVisible: false '
      'during the same async rasterize()', () async {
    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
    await createPlatformView(_pv1, _platformViewType);
    final _HoldingViewRasterizer holdingRasterizer = _installHoldingRasterizer();
    final Float64List regions = _payload(<(int, List<ui.Rect>)>[
      (_pv1, <ui.Rect>[_barrierRect]),
      (_pv2, <ui.Rect>[_dialogRect]),
      (_pv3, <ui.Rect>[_cornerRect]),
    ], 1);

    for (final prunePv2 in <void Function()>[
      () => PlatformViewManager.instance.clearPlatformView(_pv2),
      () => holdingRasterizer.viewEmbedder.disposeView(_pv2),
    ]) {
      await disposePlatformView(_pv2);
      await disposePlatformView(_pv3);
      await createPlatformView(_pv2, _platformViewType);
      await createPlatformView(_pv3, _platformViewType);

      final ui.Scene scene = _buildPlatformViewsScene(<(int, ui.Rect)>[
        (_pv1, _pv1Rect),
        (_pv2, _pv2Rect),
        (_pv3, _pv2Rect),
      ], 1);
      addTearDown(scene.dispose);
      await _renderDuringRasterize(holdingRasterizer, scene, regions, () async {
        prunePv2();
        await disposePlatformView(_pv3);
        await createPlatformView(_pv3, _invisiblePlatformViewType);
      });

      expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_pv3']);
      _expectSingleProxyRects(<ui.Rect>[_barrierRect, _dialogRect, _cornerRect]);
      expect(_elementAt(_dialogPoint), _singleProxy().children.toList()[1]);
      expect(_elementAt(_cornerPoint), _singleProxy().children.toList()[2]);
    }
  });

  test('inserts a new proxy before a surviving isVisible: false view when a later view is disposed '
      'mid-composition and the preceding visible view has no rects', () async {
    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
    await createPlatformView(_pv1, _platformViewType);
    await createPlatformView(_pv2, _invisiblePlatformViewType);
    await createPlatformView(_pv3, _platformViewType);
    final _HoldingViewRasterizer holdingRasterizer = _installHoldingRasterizer();

    final ui.Scene scene = _buildPlatformViewsScene(<(int, ui.Rect)>[
      (_pv1, _pv1Rect),
      (_pv2, _pv2Rect),
      (_pv3, _pv2Rect),
    ], 1);
    addTearDown(scene.dispose);
    await _renderDuringRasterize(
      holdingRasterizer,
      scene,
      _payload(<(int, List<ui.Rect>)>[
        (_pv1, <ui.Rect>[]),
        (_pv3, <ui.Rect>[_cornerRect]),
      ], 1),
      () async => holdingRasterizer.viewEmbedder.disposeView(_pv3),
    );

    expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2']);
    _expectSingleProxyRects(<ui.Rect>[_cornerRect]);
    expect(_elementAt(_cornerPoint), _singleProxy().children.single);
  });

  test('reinserts an externally detached unclaimed preceding proxy when a following view flips to '
      'isVisible: false during async rasterize()', () async {
    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
    await createPlatformView(_pv1, _platformViewType);
    await createPlatformView(_pv2, _platformViewType);
    const frameSize = ui.Size(400, 300);
    final _HoldingViewRasterizer holdingRasterizer = _installHoldingRasterizer();

    final ui.Scene frame1 = _buildPlatformViewsScene(<(int, ui.Rect)>[
      (_pv1, _pv1Rect),
      (_pv2, _pv2Rect),
    ], 1);
    addTearDown(frame1.dispose);
    ui_web.setSceneHitTestRegions(
      frame1,
      _payload(<(int, List<ui.Rect>)>[
        (_pv1, <ui.Rect>[_dialogRect]),
        (_pv2, <ui.Rect>[_cornerRect]),
      ], 1),
    );
    await renderer.renderScene(frame1, implicitView, size: frameSize);
    final List<DomElement> initialProxies = _proxies();
    final DomElement oldPv1Proxy = initialProxies[0];
    final DomElement oldPv2Proxy = initialProxies[1];

    final ui.Scene frame2 = _buildPlatformViewsScene(<(int, ui.Rect)>[
      (_pv1, _pv1Rect),
      (_pv2, _pv2Rect),
    ], 1);
    addTearDown(frame2.dispose);
    await _renderDuringRasterize(
      holdingRasterizer,
      frame2,
      _payload(<(int, List<ui.Rect>)>[
        (_pv1, <ui.Rect>[]),
        (_pv2, <ui.Rect>[_cornerRect]),
      ], 1),
      () async {
        oldPv1Proxy.remove();
        await disposePlatformView(_pv2);
        await createPlatformView(_pv2, _invisiblePlatformViewType);
      },
    );

    expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2']);
    expect(oldPv2Proxy.isConnected, isFalse);
    expect(oldPv1Proxy.isConnected, isTrue);
    expect(_singleProxy(), oldPv1Proxy);
    _expectSingleProxyRects(<ui.Rect>[_cornerRect]);
    expect(_elementAt(_cornerPoint), oldPv1Proxy.children.single);
  });

  test('disposing ViewRasterizer while prepareToDraw awaits skips proxy injection and drains queued frames', () async {
    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
    await createPlatformView(_pv1, _platformViewType);
    await createPlatformView(_pv2, _platformViewType);

    final _HoldingViewRasterizer holdingRasterizer = _installHoldingRasterizer();
    const frameSize = ui.Size(400, 300);

    final prepareStarted = Completer<void>();
    final prepareHold = Completer<void>();
    holdingRasterizer
      ..prepareStarted = prepareStarted
      ..prepareCompleter = prepareHold;

    final ui.Scene scene1 = _buildDialogScene(1);
    addTearDown(scene1.dispose);
    ui_web.setSceneHitTestRegions(
      scene1,
      _payload(<(int, List<ui.Rect>)>[
        (_pv1, <ui.Rect>[_barrierRect]),
      ], 1),
    );
    final Future<void> frame1Done = renderer.renderScene(scene1, implicitView, size: frameSize);
    await prepareStarted.future;

    final ui.Scene scene2 = _buildDialogScene(1);
    addTearDown(scene2.dispose);
    ui_web.setSceneHitTestRegions(
      scene2,
      _payload(<(int, List<ui.Rect>)>[
        (_pv1, <ui.Rect>[_dialogRect]),
      ], 1),
    );
    final Future<void> frame2Done = renderer.renderScene(scene2, implicitView, size: frameSize);

    // Dispose the rasterizer twice while Frame 1 is suspended in prepareToDraw.
    holdingRasterizer.dispose();
    holdingRasterizer.dispose();
    prepareHold.complete();

    await Future.wait(<Future<void>>[frame1Done, frame2Done]);
    expect(holdingRasterizer.rasterizeCallCount, 0);
    expect(_proxies(), isEmpty);
  });

  test('disposing a platform view removes its hit-test proxy and skips orphaned proxies mid-composition', () async {
    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
    await createPlatformView(_pv1, _platformViewType);
    await createPlatformView(_pv2, _platformViewType);

    final Float64List regions = _payload(<(int, List<ui.Rect>)>[
      (_pv1, <ui.Rect>[_barrierRect]),
      (_pv2, <ui.Rect>[_pv2Rect]),
    ], 1);

    // Disposing an active platform view immediately removes its proxy while
    // leaving sibling platform views and proxies intact.
    await _renderWithHitTestRegions(_buildDialogScene(1), regions);
    expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2', 'proxy']);

    renderer.rasterizers[implicitView.viewId]!.viewEmbedder.disposeView(_pv1);
    expect(_sceneChildren(), <String>['pv-$_pv2', 'proxy']);
    _expectSingleProxyRects(<ui.Rect>[_pv2Rect]);

    // Disposing a platform view while prepareToDraw() is suspended (even when
    // that view was already present in the previous active composition) must
    // drop both the view and its proxy from the active composition instead of
    // short-circuiting on equalsForCompositing or retaining a detached proxy.
    final _HoldingViewRasterizer holdingRasterizer = _installHoldingRasterizer();
    final ui.Scene initialScene = _buildDialogScene(1);
    addTearDown(initialScene.dispose);
    ui_web.setSceneHitTestRegions(initialScene, regions);
    await renderer.renderScene(initialScene, implicitView, size: const ui.Size(400, 300));
    expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2', 'proxy']);

    final prepareStarted = Completer<void>();
    final prepareHold = Completer<void>();
    holdingRasterizer
      ..prepareStarted = prepareStarted
      ..prepareCompleter = prepareHold;

    final ui.Scene scene = _buildDialogScene(1);
    addTearDown(scene.dispose);
    ui_web.setSceneHitTestRegions(scene, regions);
    final Future<void> rendered = renderer.renderScene(
      scene,
      implicitView,
      size: const ui.Size(400, 300),
    );
    await prepareStarted.future;

    holdingRasterizer.viewEmbedder.disposeView(_pv1);
    prepareHold.complete();
    await rendered;

    expect(_sceneChildren(), <String>['pv-$_pv2', 'proxy']);
    expect(
      holdingRasterizer.viewEmbedder.debugActiveComposition.entities.where(
        (CompositionEntity e) =>
            (e is CompositionPlatformView && e.viewId == _pv1) ||
            (e is CompositionHitTestProxy && e.viewId == _pv1),
      ),
      isEmpty,
    );
    _expectSingleProxyRects(<ui.Rect>[_pv2Rect]);
  });

  for (final (String description, List<ui.Rect> pv1Rects, void Function() prunePv2)
      in <(String, List<ui.Rect>, void Function())>[
        (
          'disposed by the embedder',
          <ui.Rect>[_dialogRect],
          () => renderer.rasterizers[implicitView.viewId]!.viewEmbedder.disposeView(_pv2),
        ),
        (
          'disposed by the embedder',
          <ui.Rect>[],
          () => renderer.rasterizers[implicitView.viewId]!.viewEmbedder.disposeView(_pv2),
        ),
        (
          'cleared from the PlatformViewManager',
          <ui.Rect>[],
          () => PlatformViewManager.instance.clearPlatformView(_pv2),
        ),
        (
          'cleared from the PlatformViewManager',
          <ui.Rect>[_dialogRect],
          () => PlatformViewManager.instance.clearPlatformView(_pv2),
        ),
      ]) {
    final pv1Description = pv1Rects.isEmpty ? ' with no rects of its own' : '';
    test('merges the rects of a platform view $description mid-composition into the proxy of '
        'the preceding platform view$pv1Description', () async {
      EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
      await createPlatformView(_pv1, _platformViewType);
      await createPlatformView(_pv2, _platformViewType);

      final Float64List regions = _payload(<(int, List<ui.Rect>)>[
        (_pv1, pv1Rects),
        (_pv2, <ui.Rect>[_cornerRect]),
      ], 1);
      const frameSize = ui.Size(400, 300);

      final _HoldingViewRasterizer holdingRasterizer = _installHoldingRasterizer();
      final ui.Scene initialScene = _buildDialogScene(1);
      addTearDown(initialScene.dispose);
      ui_web.setSceneHitTestRegions(initialScene, regions);
      await renderer.renderScene(initialScene, implicitView, size: frameSize);
      expect(_sceneChildren().last, 'proxy');

      // PV2 is pruned after its proxy entity was inserted into the composition
      // but before the composition reaches the DOM.
      final rasterizeStarted = Completer<void>();
      final rasterizeHold = Completer<void>();
      holdingRasterizer
        ..rasterizeStarted = rasterizeStarted
        ..rasterizeCompleter = rasterizeHold;
      final ui.Scene scene = _buildDialogScene(1);
      addTearDown(scene.dispose);
      ui_web.setSceneHitTestRegions(scene, regions);
      final Future<void> rendered = renderer.renderScene(scene, implicitView, size: frameSize);
      await rasterizeStarted.future;

      prunePv2();
      rasterizeHold.complete();
      await rendered;

      expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy']);
      _expectSingleProxyRects(<ui.Rect>[...pv1Rects, _cornerRect]);
      expect(_elementAt(_cornerPoint), _singleProxy().children.toList().last);
      expect(
        holdingRasterizer.viewEmbedder.debugActiveComposition.entities.where(
          (CompositionEntity e) =>
              (e is CompositionPlatformView && e.viewId == _pv2) ||
              (e is CompositionHitTestProxy && e.viewId == _pv2),
        ),
        isEmpty,
      );
    });
  }

  test('merges the rects of a platform view disposed before a frame that still paints it into '
      'the proxy of the preceding platform view', () async {
    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
    await createPlatformView(_pv1, _platformViewType);
    await createPlatformView(_pv2, _platformViewType);

    final Float64List regions = _payload(<(int, List<ui.Rect>)>[
      (_pv1, <ui.Rect>[_dialogRect]),
      (_pv2, <ui.Rect>[_cornerRect]),
    ], 1);
    await _renderWithHitTestRegions(_buildDialogScene(1), regions);
    expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2', 'proxy']);
    final DomElement pv2Proxy = _proxies()[1];

    // PV2 is disposed, but the next scene is stale and still paints it and
    // carries its regions.
    PlatformViewManager.instance.clearPlatformView(_pv2);
    await _renderWithHitTestRegions(_buildDialogScene(1), regions);

    expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy']);
    _expectSingleProxyRects(<ui.Rect>[_dialogRect, _cornerRect]);
    expect(pv2Proxy.isConnected, isFalse);
    expect(_elementAt(_cornerPoint), _singleProxy().children.toList().last);

    // The next scene leaves PV2 and its regions out.
    await _renderWithHitTestRegions(
      _buildDialogScene(1, includePv2: false),
      _payload(<(int, List<ui.Rect>)>[
        (_pv1, <ui.Rect>[_dialogRect]),
      ], 1),
    );

    expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy']);
    _expectSingleProxyRects(<ui.Rect>[_dialogRect]);
    expect(_platformViewIdOf(_elementAt(_cornerPoint)), _pv1);
  });

  test('setSceneHitTestRegions ignores scenes not built by the engine', () {
    expect(
      () => ui_web.setSceneHitTestRegions(
        _FakeScene(),
        _payload(<(int, List<ui.Rect>)>[
          (_pv1, <ui.Rect>[_barrierRect]),
        ], 1),
      ),
      returnsNormally,
    );
  });

  // Synthetic events have no native default actions, so this only checks that
  // the engine cancels the press and doesn't move the focus itself.
  test('pressing a proxy does not move the focus from a focused Flutter text field', () async {
    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
    await createPlatformView(_pv1, _platformViewType);
    await createPlatformView(_pv2, _platformViewType);
    await _renderWithHitTestRegions(
      _buildDialogScene(1),
      _payload(<(int, List<ui.Rect>)>[
        (_pv1, <ui.Rect>[_barrierRect, _dialogRect]),
      ], 1),
    );

    final DomElement textField = createDomHTMLInputElement();
    implicitView.dom.textEditingHost.append(textField);
    addTearDown(() => textField.remove());
    textField.focusWithoutScroll();
    expect(domDocument.activeElement, textField);

    final DomElement dialogProxyRect = _singleProxy().children.toList()[1];
    final ui.Offset client = _toClient(_dialogPoint);
    final DomPointerEvent pointerDown = _pointerEvent('pointerdown', client, buttons: 1);
    dialogProxyRect.dispatchEvent(pointerDown);
    dialogProxyRect.dispatchEvent(_pointerEvent('pointerup', client, buttons: 0));
    await Future<void>.delayed(Duration.zero);

    expect(pointerDown.defaultPrevented, isTrue);
    expect(domDocument.activeElement, textField);
  });

  test(
    'clears proxies only after an in-flight scene finishes when a queued scene has null regions',
    () => expectAtomicRenderQueuePairing(
      finalRegions: null,
      expectAfterFinalScene: () {
        expect(_proxies(), isEmpty);
        expect(_sceneChildren(), <String>['pv-$_pv1', 'pv-$_pv2']);
      },
    ),
  );

  test('removes proxies when all groups have zero rects and ignores zero-size frames', () async {
    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
    await createPlatformView(_pv1, _platformViewType);
    await createPlatformView(_pv2, _platformViewType);

    final Float64List activeRegions = _payload(<(int, List<ui.Rect>)>[
      (_pv1, <ui.Rect>[_barrierRect]),
      (_pv2, <ui.Rect>[_pv2Rect]),
    ], 1);
    await _renderWithHitTestRegions(_buildDialogScene(1), activeRegions);
    expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2', 'proxy']);

    // A non-empty payload where every group has rectCount == 0 removes all
    // active proxies instead of emitting empty <flt-hit-test-proxy> nodes.
    await _renderWithHitTestRegions(
      _buildDialogScene(1),
      _payload(<(int, List<ui.Rect>)>[(_pv1, <ui.Rect>[]), (_pv2, <ui.Rect>[])], 1),
    );
    expect(_proxies(), isEmpty);
    expect(_sceneChildren(), <String>['pv-$_pv1', 'pv-$_pv2']);

    // A zero-size frame returns early without touching active proxies or
    // breaking subsequent normal frames.
    await _renderWithHitTestRegions(_buildDialogScene(1), activeRegions);
    expect(_proxies(), hasLength(2));

    final ui.Scene zeroSizeScene = _buildDialogScene(1);
    addTearDown(zeroSizeScene.dispose);
    await renderer.renderScene(zeroSizeScene, implicitView, size: ui.Size.zero);
    expect(_proxies(), hasLength(2));

    await renderScene(_buildDialogScene(1));
    expect(_proxies(), isEmpty);
    expect(_sceneChildren(), <String>['pv-$_pv1', 'pv-$_pv2']);
  });

  test('preserves existing hit-test proxy DOM on rasterization failure', () async {
    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
    await createPlatformView(_pv1, _platformViewType);
    await createPlatformView(_pv2, _platformViewType);

    final _HoldingViewRasterizer holdingRasterizer = _installHoldingRasterizer();
    const frameSize = ui.Size(400, 300);

    final ui.Scene scene1 = _buildDialogScene(1);
    addTearDown(scene1.dispose);
    ui_web.setSceneHitTestRegions(
      scene1,
      _payload(<(int, List<ui.Rect>)>[
        (_pv1, <ui.Rect>[_barrierRect]),
      ], 1),
    );
    await renderer.renderScene(scene1, implicitView, size: frameSize);
    expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2']);
    _expectSingleProxyRects(<ui.Rect>[_barrierRect]);

    // A rasterization failure must leave the existing proxy DOM and active
    // composition untouched while allowing subsequent frames to update them.
    holdingRasterizer.failNextFrame = true;
    final ui.Scene failedScene = _buildDialogScene(1);
    addTearDown(failedScene.dispose);
    ui_web.setSceneHitTestRegions(
      failedScene,
      _payload(<(int, List<ui.Rect>)>[
        (_pv1, <ui.Rect>[_dialogRect]),
        (_pv2, <ui.Rect>[_pv2Rect]),
      ], 1),
    );
    await expectLater(
      renderer.renderScene(failedScene, implicitView, size: frameSize),
      throwsStateError,
    );
    expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2']);
    _expectSingleProxyRects(<ui.Rect>[_barrierRect]);

    final ui.Scene scene2 = _buildDialogScene(1);
    addTearDown(scene2.dispose);
    ui_web.setSceneHitTestRegions(
      scene2,
      _payload(<(int, List<ui.Rect>)>[
        (_pv1, <ui.Rect>[_dialogRect]),
        (_pv2, <ui.Rect>[_pv2Rect]),
      ], 1),
    );
    await renderer.renderScene(scene2, implicitView, size: frameSize);
    expect(_sceneChildren(), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2', 'proxy']);
    final List<DomElement> proxies = _proxies();
    _expectProxyRects(proxies[0], <ui.Rect>[_dialogRect]);
    _expectProxyRects(proxies[1], <ui.Rect>[_pv2Rect]);
  });

  test(
    'updates transform when reusing a pooled hit-test proxy after a device pixel ratio change',
    () async {
      EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
      await createPlatformView(_pv1, _platformViewType);
      await createPlatformView(_pv2, _platformViewType);

      // Frame 1 at dpr 1: create a proxy with 2 rects and capture its DOM node.
      await _renderWithHitTestRegions(
        _buildDialogScene(1),
        _payload(<(int, List<ui.Rect>)>[
          (_pv1, <ui.Rect>[_barrierRect, _dialogRect]),
        ], 1),
      );
      final DomElement pooledProxy = _singleProxy();
      final List<DomElement> pooledChildren = pooledProxy.children.toList();
      expect(pooledChildren, hasLength(2));
      _expectElementScale(pooledProxy, 1);

      // Frame 2 at dpr 1: clear regions via null so pooledProxy returns to the
      // pool retaining its scale(1) inline transform.
      await renderScene(_buildDialogScene(1));
      expect(_proxies(), isEmpty);

      // Change devicePixelRatio to 2 while pooledProxy sits in the pool.
      EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(2);

      // Frame 3 at dpr 2: re-acquire pooledProxy and verify its transform and
      // child rect update for dpr 2 rather than retaining stale scale(1).
      await _renderWithHitTestRegions(
        _buildDialogScene(2),
        _payload(<(int, List<ui.Rect>)>[
          (_pv1, <ui.Rect>[_dialogRect]),
        ], 2),
      );
      expect(_singleProxy(), pooledProxy);
      _expectElementScale(pooledProxy, 2);
      _expectSingleProxyRects(<ui.Rect>[_dialogRect]);
      expect(pooledProxy.children.single, isIn(pooledChildren));
      expect(_elementAt(_dialogPoint), pooledProxy.children.single);

      // Frame 4 at dpr 2: release back to pool via empty payload, then switch
      // back to dpr 1 while pooled.
      await _renderWithHitTestRegions(_buildDialogScene(2), Float64List(0));
      expect(_proxies(), isEmpty);
      EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);

      // Frame 5 at dpr 1: re-acquire pooledProxy and verify transform updates
      // from scale(0.5) back to scale(1).
      await _renderWithHitTestRegions(
        _buildDialogScene(1),
        _payload(<(int, List<ui.Rect>)>[
          (_pv1, <ui.Rect>[_cornerRect]),
        ], 1),
      );
      expect(_singleProxy(), pooledProxy);
      _expectElementScale(pooledProxy, 1);
      _expectSingleProxyRects(<ui.Rect>[_cornerRect]);
      expect(pooledProxy.children.single, isIn(pooledChildren));
      expect(_elementAt(_cornerPoint), pooledProxy.children.single);
    },
  );

  test(
    'caps pooled hit-test proxies and rect divs on burst release without retaining stale children',
    () async {
      EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
      const viewCount = 18;
      const burstRectCount = 135;
      const baseViewId = 100;
      final views = <(int, ui.Rect)>[];
      for (var i = 0; i < viewCount; i++) {
        final int viewId = baseViewId + i;
        await createPlatformView(viewId, _platformViewType);
        views.add((viewId, const ui.Rect.fromLTWH(0, 0, 400, 300)));
      }

      List<ui.Rect> buildBurstRects(double offsetX) {
        return <ui.Rect>[
          for (var i = 0; i < burstRectCount; i++)
            ui.Rect.fromLTWH(offsetX + (i % 10) * 20, (i ~/ 10) * 15, 16, 12),
        ];
      }

      Float64List buildBurstPayload(double offsetX) {
        return _payload(<(int, List<ui.Rect>)>[
          (baseViewId, buildBurstRects(offsetX)),
          for (var i = 1; i < viewCount; i++)
            (baseViewId + i, <ui.Rect>[ui.Rect.fromLTWH(offsetX + i * 2, 10, 20, 20)]),
        ], 1);
      }

      // Frame 1: allocate 18 proxies (>16 cap) and 152 rect divs (>128 cap).
      await _renderWithHitTestRegions(_buildPlatformViewsScene(views, 1), buildBurstPayload(0));
      final List<DomElement> frame1Proxies = _proxies();
      expect(frame1Proxies, hasLength(viewCount));
      expect(frame1Proxies.first.children.toList(), hasLength(burstRectCount));
      final frame1Rects = <DomElement>[
        for (final DomElement proxy in frame1Proxies) ...proxy.children,
      ];
      expect(frame1Rects, hasLength(burstRectCount + viewCount - 1));

      // Frame 2: burst release clears every proxy's children, including proxies
      // dropped past the pool cap.
      await _renderWithHitTestRegions(_buildPlatformViewsScene(views, 1), Float64List(0));
      expect(_proxies(), isEmpty);
      for (final proxy in frame1Proxies) {
        expect(proxy.isConnected, isFalse);
        expect(proxy.children, isEmpty);
      }

      // Frame 3: re-acquiring 18 proxies and 152 rects reuses exactly the
      // capped pool sizes (16 proxies and 128 rect divs) with updated geometry.
      await _renderWithHitTestRegions(_buildPlatformViewsScene(views, 1), buildBurstPayload(5));
      final List<DomElement> frame3Proxies = _proxies();
      expect(frame3Proxies, hasLength(viewCount));
      final List<DomElement> frame3Proxy0Children = frame3Proxies.first.children.toList();
      expect(frame3Proxy0Children, hasLength(burstRectCount));
      final frame3Rects = <DomElement>[
        for (final DomElement proxy in frame3Proxies) ...proxy.children,
      ];
      expect(frame3Rects, hasLength(burstRectCount + viewCount - 1));
      expect(frame3Proxies.where(frame1Proxies.contains).length, 16);
      expect(frame3Rects.where(frame1Rects.contains).length, 128);
      final List<ui.Rect> frame3ExpectedRects = buildBurstRects(5);
      _expectElementRect(frame3Proxy0Children.first, frame3ExpectedRects.first);
      _expectElementRect(frame3Proxy0Children.last, frame3ExpectedRects.last);
      _expectElementRect(
        frame3Proxies.last.children.single,
        const ui.Rect.fromLTWH(5 + 17 * 2, 10, 20, 20),
      );

      // Frame 4: shrinking proxy 0 in-place from 135 rects to 1 rect releases
      // 134 children while capping the rect pool at 128.
      const shrunkRect = ui.Rect.fromLTWH(10, 10, 30, 30);
      await _renderWithHitTestRegions(
        _buildPlatformViewsScene(views, 1),
        _payload(<(int, List<ui.Rect>)>[
          (baseViewId, <ui.Rect>[shrunkRect]),
          for (var i = 1; i < viewCount; i++)
            (baseViewId + i, <ui.Rect>[ui.Rect.fromLTWH(5 + i * 2, 10, 20, 20)]),
        ], 1),
      );
      final DomElement frame4Proxy0 = _proxies().first;
      expect(frame4Proxy0, frame3Proxies.first);
      expect(frame4Proxy0.children.toList(), hasLength(1));
      _expectElementRect(frame4Proxy0.children.single, shrunkRect);

      // Frame 5: growing proxy 0 back to 135 rects reuses the 1 kept child plus
      // the 128 pooled children (129 total) and allocates 6 fresh rect divs.
      await _renderWithHitTestRegions(_buildPlatformViewsScene(views, 1), buildBurstPayload(12));
      final DomElement frame5Proxy0 = _proxies().first;
      expect(frame5Proxy0, frame3Proxies.first);
      final List<DomElement> frame5Proxy0Children = frame5Proxy0.children.toList();
      expect(frame5Proxy0Children, hasLength(burstRectCount));
      expect(frame5Proxy0Children.where(frame3Proxy0Children.contains).length, 129);
      final List<ui.Rect> frame5ExpectedRects = buildBurstRects(12);
      _expectElementRect(frame5Proxy0Children.first, frame5ExpectedRects.first);
      _expectElementRect(frame5Proxy0Children.last, frame5ExpectedRects.last);
    },
  );

  test('rescales clipped platform view root transform and hit-test proxy together when view DPR changes with identical params', () async {
    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
    await createPlatformView(_pv1, _platformViewType);

    final _CustomDprEngineFlutterView view = _registerCustomDprView(2.0);
    const clipRect = ui.Rect.fromLTWH(0, 0, 240, 200);
    const proxyRect = ui.Rect.fromLTWH(40, 40, 80, 80);
    final Float64List payload = _payload(<(int, List<ui.Rect>)>[
      (_pv1, <ui.Rect>[proxyRect]),
    ], 2.0);

    ui.Scene buildClippedScene() {
      final ui.Rect physicalPv = _scale(_pv1Rect, 2.0);
      final sb = ui.SceneBuilder();
      sb.pushClipRect(_scale(clipRect, 2.0));
      sb.addPlatformView(
        _pv1,
        offset: physicalPv.topLeft,
        width: physicalPv.width,
        height: physicalPv.height,
      );
      sb.pop();
      return sb.build();
    }

    await _renderViewWithHitTestRegions(view, buildClippedScene(), payload);

    final DomElement slot = _platformViewSlot(_pv1, view);
    final DomElement clipRoot = slot.parent!;
    expect(clipRoot.tagName.toLowerCase(), 'flt-clip');
    final DomElement proxy = _proxies(view).single;
    _expectElementScale(clipRoot, 2.0);
    _expectElementRect(slot, _pv1Rect, view: view);
    _expectElementScale(proxy, 2.0);
    _expectElementRect(proxy.children.single, proxyRect, view: view);
    expect(_elementAt(const ui.Offset(60, 60), view: view), proxy.children.single);
    expect(_platformViewIdOf(_elementAt(const ui.Offset(160, 120), view: view)), _pv1);
    expect(_platformViewIdOf(_elementAt(const ui.Offset(300, 250), view: view)), isNull);

    // Re-render the exact same physical clipped scene and payload at DPR 4.0.
    // (160, 120) remains inside the halved slot (200x150) but falls outside
    // the halved clip (120x100), confirming the clip root itself rescaled.
    view.devicePixelRatio = 4.0;
    await _renderViewWithHitTestRegions(view, buildClippedScene(), payload);

    expect(_platformViewSlot(_pv1, view).parent, clipRoot);
    expect(_proxies(view).single, proxy);
    _expectElementScale(clipRoot, 4.0);
    _expectElementRect(slot, _scale(_pv1Rect, 0.5), view: view);
    _expectElementScale(proxy, 4.0);
    _expectElementRect(proxy.children.single, _scale(proxyRect, 0.5), view: view);
    expect(_elementAt(const ui.Offset(30, 30), view: view), proxy.children.single);
    expect(_platformViewIdOf(_elementAt(const ui.Offset(90, 80), view: view)), _pv1);
    expect(_platformViewIdOf(_elementAt(const ui.Offset(160, 120), view: view)), isNull);
  });

  test(
    'recomposites platform view slot and proxy after a rasterization failure on a DPR change',
    () async {
      EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
      await createPlatformView(_pv2, _platformViewType);

      final _CustomDprEngineFlutterView view = _registerCustomDprView(2.0);
      final _HoldingViewRasterizer holdingRasterizer = _installHoldingRasterizer(view);
      const proxyRect = ui.Rect.fromLTWH(160, 110, 40, 40);
      final Float64List payload = _payload(<(int, List<ui.Rect>)>[
        (_pv2, <ui.Rect>[proxyRect]),
      ], 2.0);

      Future<void> renderPv2() => _renderViewWithHitTestRegions(
        view,
        _buildPlatformViewsScene(<(int, ui.Rect)>[(_pv2, _pv2Rect)], 2.0, pushOffset: false),
        payload,
      );

      void expectSlotAndProxy(DomElement proxy, double expectedDpr, double scale) {
        _expectElementRect(_platformViewSlot(_pv2, view), _scale(_pv2Rect, scale), view: view);
        _expectElementScale(proxy, expectedDpr);
        _expectProxyRects(proxy, <ui.Rect>[_scale(proxyRect, scale)], view: view);
      }

      await renderPv2();
      final DomElement proxy = _proxies(view).single;
      expectSlotAndProxy(proxy, 2.0, 1.0);

      view.devicePixelRatio = 4.0;
      holdingRasterizer.failNextFrame = true;
      await expectLater(renderPv2(), throwsStateError);
      expectSlotAndProxy(proxy, 2.0, 1.0);

      // A subsequent successful frame at the same new DPR must still
      // recomposite both the slot and the proxy.
      await renderPv2();
      expect(_proxies(view).single, proxy);
      expectSlotAndProxy(proxy, 4.0, 0.5);
    },
  );

  test(
    'handles mid-frame disposeView during a DPR change and re-merges proxy rects at the new DPR',
    () async {
      EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
      await createPlatformView(_pv1, _platformViewType);
      await createPlatformView(_pv2, _platformViewType);

      final _CustomDprEngineFlutterView view = _registerCustomDprView(2.0);
      final _HoldingViewRasterizer holdingRasterizer = _installHoldingRasterizer(view);
      final Float64List payload = _payload(<(int, List<ui.Rect>)>[
        (_pv1, <ui.Rect>[]),
        (_pv2, <ui.Rect>[_cornerRect]),
      ], 2.0);
      final views = <(int, ui.Rect)>[(_pv1, _pv1Rect), (_pv2, _pv2Rect)];

      await _renderViewWithHitTestRegions(
        view,
        _buildPlatformViewsScene(views, 2.0, pushOffset: false),
        payload,
      );
      expect(_sceneChildren(view), <String>['pv-$_pv1', 'pv-$_pv2', 'proxy']);
      _expectElementRect(_platformViewSlot(_pv1, view), _pv1Rect, view: view);
      _expectElementScale(_proxies(view).single, 2.0);

      final (:Future<void> started, :void Function() release) = _holdNextRasterize(
        holdingRasterizer,
      );
      final Future<void> rendered = _renderViewWithHitTestRegions(
        view,
        _buildPlatformViewsScene(views, 2.0, pushOffset: false),
        payload,
      );
      await started;

      view.devicePixelRatio = 4.0;
      holdingRasterizer.viewEmbedder.disposeView(_pv2);
      release();
      await rendered;

      expect(_sceneChildren(view), <String>['pv-$_pv1', 'proxy']);
      final DomElement mergedProxy = _proxies(view).single;
      _expectElementRect(_platformViewSlot(_pv1, view), _scale(_pv1Rect, 0.5), view: view);
      _expectElementScale(mergedProxy, 4.0);
      _expectProxyRects(mergedProxy, <ui.Rect>[_scale(_cornerRect, 0.5)], view: view);
      expect(_elementAt(_cornerPoint * 0.5, view: view), mergedProxy.children.single);
      _expectViewAbsentFromComposition(holdingRasterizer.viewEmbedder, _pv2);
    },
  );

  test(
    'commits slot and proxy at the post-rasterize DPR snapshot when DPR changes during rasterize',
    () async {
      EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
      await createPlatformView(_pv2, _platformViewType);

      final _CustomDprEngineFlutterView view = _registerCustomDprView(2.0);
      final _HoldingViewRasterizer holdingRasterizer = _installHoldingRasterizer(view);
      const proxyRect = ui.Rect.fromLTWH(160, 110, 40, 40);
      final Float64List payload = _payload(<(int, List<ui.Rect>)>[
        (_pv2, <ui.Rect>[proxyRect]),
      ], 2.0);

      Future<void> renderPv2() => _renderViewWithHitTestRegions(
        view,
        _buildPlatformViewsScene(<(int, ui.Rect)>[(_pv2, _pv2Rect)], 2.0, pushOffset: false),
        payload,
      );

      void expectSlotAndProxy(DomElement proxy, double expectedDpr, double scale) {
        _expectElementRect(_platformViewSlot(_pv2, view), _scale(_pv2Rect, scale), view: view);
        _expectElementScale(proxy, expectedDpr);
        _expectProxyRects(proxy, <ui.Rect>[_scale(proxyRect, scale)], view: view);
      }

      await renderPv2();
      final DomElement proxy = _proxies(view).single;
      expectSlotAndProxy(proxy, 2.0, 1.0);

      final (:Future<void> started, :void Function() release) = _holdNextRasterize(
        holdingRasterizer,
      );
      final Future<void> rendered = renderPv2();
      await started;

      // Active DOM remains at the prior DPR while rasterization is pending.
      expectSlotAndProxy(proxy, 2.0, 1.0);

      view.devicePixelRatio = 4.0;
      release();
      await rendered;

      expect(_proxies(view).single, proxy);
      expectSlotAndProxy(proxy, 4.0, 0.5);

      // Returning to DPR 2.0 recomposites because the commit recorded 4.0.
      view.devicePixelRatio = 2.0;
      await renderPv2();
      expectSlotAndProxy(proxy, 2.0, 1.0);
    },
  );

  test('preserves a moved platform view and proxy when the source FlutterView is disposed without an empty frame', () async {
    EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(1);
    await createPlatformView(_pv1, _platformViewType);
    await createPlatformView(_pv2, _platformViewType);

    final _CustomDprEngineFlutterView view2 = _registerCustomDprView(2.0);
    final DomElement host2 = view2.embeddingStrategy.hostElement;
    const view2ProxyRect = ui.Rect.fromLTWH(150, 100, 40, 40);

    await _renderViewWithHitTestRegions(
      implicitView,
      _buildPlatformViewsScene(<(int, ui.Rect)>[(_pv1, _pv1Rect)], 1.0, pushOffset: false),
      _payload(<(int, List<ui.Rect>)>[
        (_pv1, <ui.Rect>[_barrierRect]),
      ], 1.0),
    );
    await _renderViewWithHitTestRegions(
      view2,
      _buildPlatformViewsScene(<(int, ui.Rect)>[(_pv2, _pv2Rect)], 2.0, pushOffset: false),
      _payload(<(int, List<ui.Rect>)>[
        (_pv2, <ui.Rect>[view2ProxyRect]),
      ], 2.0),
    );
    final DomElement view2Proxy = _proxies(view2).single;

    // Move _pv2 into implicitView and immediately dispose view2 without
    // rendering an empty frame on view2 first.
    await _renderViewWithHitTestRegions(
      implicitView,
      _buildPlatformViewsScene(
        <(int, ui.Rect)>[(_pv1, _pv1Rect), (_pv2, _pv2Rect)],
        1.0,
        pushOffset: false,
      ),
      _payload(<(int, List<ui.Rect>)>[
        (_pv1, <ui.Rect>[_barrierRect]),
        (_pv2, <ui.Rect>[view2ProxyRect]),
      ], 1.0),
    );
    EnginePlatformDispatcher.instance.viewManager.disposeAndUnregisterView(view2.viewId);

    expect(renderer.rasterizers[view2.viewId], isNull);
    expect(view2Proxy.isConnected, isFalse);
    // Remove the now-empty overlay host container before viewport hit tests.
    host2.remove();

    final DomElement slottedPv2 = PlatformViewManager.instance.getSlottedContent(_pv2)!;
    expect(slottedPv2.isConnected, isTrue);
    expect(slottedPv2.parent, implicitView.dom.platformViewsHost);
    expect(_sceneChildren(implicitView), <String>['pv-$_pv1', 'proxy', 'pv-$_pv2', 'proxy']);
    final List<DomElement> proxies = _proxies(implicitView);
    expect(proxies, hasLength(2));
    _expectElementRect(_platformViewSlot(_pv2, implicitView), _pv2Rect, view: implicitView);
    _expectElementScale(proxies[1], 1.0);
    _expectProxyRects(proxies[1], <ui.Rect>[view2ProxyRect], view: implicitView);
    expect(_elementAt(const ui.Offset(170, 120), view: implicitView), proxies[1].children.single);
    expect(_platformViewIdOf(_elementAt(const ui.Offset(220, 170), view: implicitView)), _pv2);
  });
}

({Future<void> started, void Function() release}) _holdNextRasterize(
  _HoldingViewRasterizer rasterizer,
) {
  final rasterizeStarted = Completer<void>();
  final rasterizeHold = Completer<void>();
  addTearDown(() {
    if (!rasterizeHold.isCompleted) {
      rasterizeHold.complete();
    }
  });
  rasterizer
    ..rasterizeStarted = rasterizeStarted
    ..rasterizeCompleter = rasterizeHold;
  return (
    started: rasterizeStarted.future,
    release: () {
      rasterizer
        ..rasterizeStarted = null
        ..rasterizeCompleter = null;
      if (!rasterizeHold.isCompleted) {
        rasterizeHold.complete();
      }
    },
  );
}

void _expectViewAbsentFromComposition(PlatformViewEmbedder embedder, int viewId) {
  expect(
    embedder.debugActiveComposition.entities.where(
      (CompositionEntity e) =>
          (e is CompositionPlatformView && e.viewId == viewId) ||
          (e is CompositionHitTestProxy && e.viewId == viewId),
    ),
    isEmpty,
  );
}

_CustomDprEngineFlutterView _registerCustomDprView(double devicePixelRatio) {
  final DomElement host = createDomElement('div');
  host.style
    ..position = 'absolute'
    ..left = '0px'
    ..top = '0px'
    ..width = '800px'
    ..height = '600px';
  domDocument.body!.append(host);
  final view = _CustomDprEngineFlutterView(
    EngineFlutterView(EnginePlatformDispatcher.instance, host),
    devicePixelRatio: devicePixelRatio,
  );
  EnginePlatformDispatcher.instance.viewManager.registerView(view);
  addTearDown(() {
    if (EnginePlatformDispatcher.instance.viewManager[view.viewId] != null) {
      EnginePlatformDispatcher.instance.viewManager.disposeAndUnregisterView(view.viewId);
    } else if (!view.isDisposed) {
      view.dispose();
    }
    host.remove();
  });
  return view;
}

Future<void> _renderViewWithHitTestRegions(
  EngineFlutterView view,
  ui.Scene scene,
  Float64List? regions,
) async {
  addTearDown(scene.dispose);
  ui_web.setSceneHitTestRegions(scene, regions);
  await renderer.renderScene(
    scene,
    view,
    size: ui.Size(800 * view.devicePixelRatio, 600 * view.devicePixelRatio),
  );
}

_HoldingViewRasterizer _installHoldingRasterizer([EngineFlutterView? view]) {
  final EngineFlutterView targetView = view ?? implicitView;
  final ViewRasterizer originalRasterizer = renderer.rasterizers[targetView.viewId]!;
  final displayFactory = DisplayCanvasFactory<DisplayCanvas>(
    createCanvas: () => _FakeDisplayCanvas(),
  );
  final holdingRasterizer = _HoldingViewRasterizer(targetView, displayFactory);
  renderer.rasterizers[targetView.viewId] = holdingRasterizer;
  addTearDown(() {
    if (!targetView.isDisposed &&
        EnginePlatformDispatcher.instance.viewManager[targetView.viewId] != null) {
      renderer.rasterizers[targetView.viewId] = originalRasterizer;
      targetView.dom.setScene(originalRasterizer.sceneElement);
    } else {
      originalRasterizer.dispose();
    }
    holdingRasterizer.dispose();
  });
  return holdingRasterizer;
}

class _FakeDisplayCanvas extends DisplayCanvas {
  @override
  final DomElement hostElement = domDocument.createElement('div');
  @override
  bool get isConnected => true;
  @override
  void initialize() {}
  @override
  void dispose() {}
}

class _HoldingViewRasterizer extends ViewRasterizer {
  _HoldingViewRasterizer(super.view, this.displayFactory);

  @override
  final DisplayCanvasFactory<DisplayCanvas> displayFactory;

  Completer<void>? prepareStarted;
  Completer<void>? prepareCompleter;
  Completer<void>? rasterizeStarted;
  Completer<void>? rasterizeCompleter;
  bool failNextFrame = false;
  int rasterizeCallCount = 0;

  @override
  Future<void> prepareToDraw() async {
    if (prepareStarted != null && !prepareStarted!.isCompleted) {
      prepareStarted!.complete();
    }
    if (prepareCompleter != null) {
      await prepareCompleter!.future;
    }
  }

  @override
  Future<void> rasterize(
    List<DisplayCanvas> displayCanvases,
    List<ui.Picture> pictures,
    FrameTimingRecorder? recorder,
  ) async {
    rasterizeCallCount++;
    if (rasterizeStarted != null && !rasterizeStarted!.isCompleted) {
      rasterizeStarted!.complete();
    }
    if (rasterizeCompleter != null) {
      await rasterizeCompleter!.future;
    }
    if (failNextFrame) {
      failNextFrame = false;
      throw StateError('Simulated rasterization failure.');
    }
    recorder?.recordRasterFinish();
  }
}

/// Attaches [regions] to [scene] and renders it to the implicit view, in the
/// same order the framework does during `RenderView.compositeFrame`.
Future<void> _renderWithHitTestRegions(ui.Scene scene, Float64List? regions) async {
  ui_web.setSceneHitTestRegions(scene, regions);
  await renderScene(scene);
}

/// Renders [scene] with [regions] on [holdingRasterizer], invokes
/// [duringRasterize] while `rasterize()` is suspended, then completes the frame.
Future<void> _renderDuringRasterize(
  _HoldingViewRasterizer holdingRasterizer,
  ui.Scene scene,
  Float64List regions,
  Future<void> Function() duringRasterize,
) async {
  final rasterizeStarted = Completer<void>();
  final rasterizeHold = Completer<void>();
  addTearDown(() {
    if (!rasterizeHold.isCompleted) {
      rasterizeHold.complete();
    }
  });
  holdingRasterizer
    ..rasterizeStarted = rasterizeStarted
    ..rasterizeCompleter = rasterizeHold;
  try {
    ui_web.setSceneHitTestRegions(scene, regions);
    final Future<void> rendered = renderer.renderScene(
      scene,
      implicitView,
      size: const ui.Size(400, 300),
    );
    await rasterizeStarted.future;
    await duringRasterize();
    rasterizeHold.complete();
    await rendered;
  } finally {
    holdingRasterizer
      ..rasterizeStarted = null
      ..rasterizeCompleter = null;
  }
}

/// Builds a scene with PV1, a dialog picture over it, and (optionally) PV2
/// inside the dialog. All coordinates are in physical pixels.
///
/// If [pv2First] is true, PV2 is added before the dialog and PV1 after it.
ui.Scene _buildDialogScene(double dpr, {bool includePv2 = true, bool pv2First = false}) {
  final ui.Rect pv1 = _scale(_pv1Rect, dpr);
  final ui.Rect pv2 = _scale(_pv2Rect, dpr);
  final ui.Picture dialog = drawPicture((ui.Canvas canvas) {
    canvas.drawRect(_scale(_barrierRect, dpr), ui.Paint()..color = const ui.Color(0x80000000));
    canvas.drawRect(_scale(_dialogRect, dpr), ui.Paint()..color = const ui.Color(0xFFFFFFFF));
  });

  final sb = ui.SceneBuilder();
  void addPv1() {
    sb.addPlatformView(_pv1, offset: pv1.topLeft, width: pv1.width, height: pv1.height);
  }

  void addPv2() {
    if (includePv2) {
      sb.addPlatformView(_pv2, offset: pv2.topLeft, width: pv2.width, height: pv2.height);
    }
  }

  sb.pushOffset(0, 0);
  pv2First ? addPv2() : addPv1();
  sb.addPicture(ui.Offset.zero, dialog);
  pv2First ? addPv1() : addPv2();
  sb.pop();
  return sb.build();
}

/// Builds a scene containing only the given `(viewId, logicalRect)` platform
/// views scaled by [dpr].
///
/// Pass `pushOffset: false` to omit the wrapping `pushOffset(0, 0)` layer so
/// identical physical coordinates yield equal [EmbeddedViewParams] across
/// frames.
ui.Scene _buildPlatformViewsScene(
  List<(int, ui.Rect)> views,
  double dpr, {
  bool pushOffset = true,
}) {
  final sb = ui.SceneBuilder();
  if (pushOffset) {
    sb.pushOffset(0, 0);
  }
  for (final (int viewId, ui.Rect logicalRect) in views) {
    final ui.Rect physical = _scale(logicalRect, dpr);
    sb.addPlatformView(
      viewId,
      offset: physical.topLeft,
      width: physical.width,
      height: physical.height,
    );
  }
  if (pushOffset) {
    sb.pop();
  }
  return sb.build();
}

/// Encodes `[platformViewId, n, l, t, r, b × n, …]` in physical pixels.
Float64List _payload(List<(int, List<ui.Rect>)> groups, double dpr) {
  return Float64List.fromList(<double>[
    for (final (int viewId, List<ui.Rect> rects) in groups) ...<double>[
      viewId.toDouble(),
      rects.length.toDouble(),
      for (final ui.Rect rect in rects) ...<double>[
        rect.left * dpr,
        rect.top * dpr,
        rect.right * dpr,
        rect.bottom * dpr,
      ],
    ],
  ]);
}

ui.Rect _scale(ui.Rect rect, double factor) {
  return ui.Rect.fromLTRB(
    rect.left * factor,
    rect.top * factor,
    rect.right * factor,
    rect.bottom * factor,
  );
}

DomElement _fltSceneOf(EngineFlutterView view) => view.dom.sceneHost.querySelector('flt-scene')!;

/// All `<flt-hit-test-proxy>` elements rendered in [view]'s scene.
List<DomElement> _proxies([EngineFlutterView? view]) =>
    (view ?? implicitView).dom.sceneHost.querySelectorAll('flt-hit-test-proxy').toList();

/// The `<flt-platform-view-slot>` element for [viewId] in [view]'s scene.
DomElement _platformViewSlot(int viewId, EngineFlutterView view) =>
    _fltSceneOf(view).querySelector('slot[name="flt-pv-slot-$viewId"]')!.parent!;

/// The only `<flt-hit-test-proxy>` element rendered in the scene.
DomElement _singleProxy() {
  final List<DomElement> proxies = _proxies();
  expect(proxies, hasLength(1), reason: 'Expected exactly one <flt-hit-test-proxy> in the scene.');
  return proxies.single;
}

/// Describes the children of [view]'s `<flt-scene>` (defaulting to
/// [implicitView]) that take part in hit testing, in DOM order: `pv-<id>` for
/// platform views and `proxy` for hit-test proxies. Canvases are omitted
/// because they never receive pointer events.
List<String> _sceneChildren([EngineFlutterView? view]) {
  final result = <String>[];
  for (final DomElement child in _fltSceneOf(view ?? implicitView).children) {
    switch (child.tagName.toLowerCase()) {
      case 'flt-hit-test-proxy':
        result.add('proxy');
      case 'flt-platform-view-slot':
      case 'flt-clip':
        result.add('pv-${_platformViewIdOf(child)}');
    }
  }
  return result;
}

/// Returns the id of the platform view that [element] belongs to, or null if
/// [element] isn't part of a platform view.
///
/// [element] may be part of the platform view's slot inside the rendering
/// shadow root, or part of its slotted contents in the light DOM (which is what
/// Chrome returns when hit testing a slotted platform view through the shadow
/// root).
int? _platformViewIdOf(DomElement? element) {
  const slotPrefix = 'flt-pv-slot-';
  var current = element;
  while (current != null) {
    switch (current.tagName.toLowerCase()) {
      case 'flt-platform-view-slot':
        final String name = current.querySelector('slot')!.getAttribute('name')!;
        return int.parse(name.substring(slotPrefix.length));
      case 'flt-clip':
        return _platformViewIdOf(current.querySelector('flt-platform-view-slot'));
      case 'flt-platform-view':
        return int.parse(current.getAttribute('slot')!.substring(slotPrefix.length));
    }
    current = current.parent;
  }
  return null;
}

/// Converts a point relative to [view] into viewport coordinates.
ui.Offset _toClient(ui.Offset point, {EngineFlutterView? view}) {
  final DomRect origin = (view ?? implicitView).dom.rootElement.getBoundingClientRect();
  return ui.Offset(origin.left + point.dx, origin.top + point.dy);
}

/// Hit tests [view]'s rendering shadow root at [point] (relative to the view).
DomElement? _elementAt(ui.Offset point, {EngineFlutterView? view}) {
  final EngineFlutterView targetView = view ?? implicitView;
  final ui.Offset client = _toClient(point, view: targetView);
  return targetView.dom.renderingHost.elementFromPoint(client.dx.round(), client.dy.round());
}

void _expectProxyRects(DomElement proxy, List<ui.Rect> expected, {EngineFlutterView? view}) {
  final List<DomElement> rects = proxy.children.toList();
  expect(rects, hasLength(expected.length));
  for (var i = 0; i < expected.length; i++) {
    _expectElementRect(rects[i], expected[i], view: view);
  }
}

void _expectSingleProxyRects(List<ui.Rect> expected) {
  _expectProxyRects(_singleProxy(), expected);
}

void _expectElementRect(DomElement element, ui.Rect expected, {EngineFlutterView? view}) {
  final DomRect bounds = element.getBoundingClientRect();
  final ui.Offset origin = _toClient(ui.Offset.zero, view: view);
  expect(bounds.left - origin.dx, expected.left);
  expect(bounds.top - origin.dy, expected.top);
  expect(bounds.width, expected.width);
  expect(bounds.height, expected.height);
}

/// Expects the DPR-scaled container [element] (such as a `<flt-hit-test-proxy>`
/// or `<flt-clip>`) to scale its physical-pixel children down to CSS pixels from
/// its top-left corner.
void _expectElementScale(DomElement element, double devicePixelRatio) {
  // Some containers (such as `<flt-hit-test-proxy>`) have no size, so their
  // computed origin is `0px 0px` regardless. Check the inline style instead.
  expect(element.style.transformOrigin, startsWith('0px 0px'));
  final double scale = 1 / devicePixelRatio;
  expect(
    domWindow.getComputedStyle(element).transform,
    devicePixelRatio == 1
        ? anyOf('none', 'matrix(1, 0, 0, 1, 0, 0)')
        : 'matrix($scale, 0, 0, $scale, 0, 0)',
  );
}

/// An [EngineFlutterView] wrapper exposing an independent mutable
/// [devicePixelRatio] distinct from [EngineFlutterDisplay.instance].
class _CustomDprEngineFlutterView implements EngineFlutterView {
  _CustomDprEngineFlutterView(this._delegate, {required this.devicePixelRatio});

  final EngineFlutterView _delegate;

  @override
  double devicePixelRatio;

  @override
  int get viewId => _delegate.viewId;

  @override
  DomManager get dom => _delegate.dom;

  @override
  EmbeddingStrategy get embeddingStrategy => _delegate.embeddingStrategy;

  @override
  EnginePlatformDispatcher get platformDispatcher => _delegate.platformDispatcher;

  @override
  bool get isDisposed => _delegate.isDisposed;

  @override
  void dispose() => _delegate.dispose();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A [ui.Scene] that isn't a [LayerScene].
class _FakeScene implements ui.Scene {
  @override
  Future<ui.Image> toImage(int width, int height) => throw UnimplementedError();

  @override
  ui.Image toImageSync(int width, int height) => throw UnimplementedError();

  @override
  void dispose() {}
}

DomPointerEvent _pointerEvent(String type, ui.Offset client, {required int buttons}) {
  return createDomPointerEvent(type, <String, dynamic>{
    'bubbles': true,
    'composed': true,
    'cancelable': true,
    'pointerId': 1,
    'pointerType': 'mouse',
    'button': 0,
    'buttons': buttons,
    'clientX': client.dx,
    'clientY': client.dy,
  });
}

@JS('MutationObserver')
extension type _DomMutationObserver._(JSObject _) implements JSObject {
  external _DomMutationObserver(JSFunction callback);
  external void observe(DomNode target, JSAny options);
  external void disconnect();
  @JS('takeRecords')
  external JSArray<_DomMutationRecord> _takeRecords();
  List<_DomMutationRecord> takeRecords() => _takeRecords().toDart;
}

@JS('NodeList')
extension type _DomNodeList._(JSObject _) implements JSObject {
  external int get length;
  external DomNode? item(int index);
  List<DomNode> toList() => <DomNode>[for (var i = 0; i < length; i++) item(i)!];
}

@JS('MutationRecord')
extension type _DomMutationRecord._(JSObject _) implements JSObject {
  external String get type;
  external DomElement get target;
  @JS('addedNodes')
  external _DomNodeList get _addedNodes;
  @JS('removedNodes')
  external _DomNodeList get _removedNodes;
  List<DomNode> get addedNodes => _addedNodes.toList();
  List<DomNode> get removedNodes => _removedNodes.toList();
}

_DomMutationObserver _createDomMutationObserver(List<_DomMutationRecord> records) {
  return _DomMutationObserver(
    (JSArray<_DomMutationRecord> delivered, _DomMutationObserver _) {
      records.addAll(delivered.toDart);
    }.toJS,
  );
}
