import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_cockpit/src/executor/cockpit_execution_cancellation_token.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('doubleTap cancellation preserves mouse device kind and id', (
    tester,
  ) async {
    final downEvents = <PointerDownEvent>[];
    final cancelEvents = <PointerCancelEvent>[];
    void record(PointerEvent event) {
      if (event is PointerDownEvent) downEvents.add(event);
      if (event is PointerCancelEvent) cancelEvents.add(event);
    }

    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            key: ValueKey<String>('mouse-double-tap'),
            width: 160,
            height: 160,
          ),
        ),
      ),
    );
    await tester.pump();

    GestureBinding.instance.pointerRouter.addGlobalRoute(record);
    addTearDown(
      () => GestureBinding.instance.pointerRouter.removeGlobalRoute(record),
    );

    final token = CockpitExecutionCancellationToken();
    var delayCalls = 0;
    final engine = CockpitGestureEngine(
      delay: ([duration]) {
        delayCalls += 1;
        if (delayCalls == 1) {
          token.cancel('cancel mid-doubleTap');
        }
        return Future<void>.value();
      },
    );

    Object? thrown;
    try {
      await engine.perform(
        CockpitGestureAction.doubleTap(
          target: _targetFor(tester, 'mouse-double-tap'),
          pointerDeviceKind: PointerDeviceKind.mouse,
        ),
        cancellationToken: token,
      );
    } on Object catch (error) {
      thrown = error;
    }

    expect(thrown, isA<CockpitExecutionCancelledException>());

    expect(downEvents, hasLength(1));
    expect(cancelEvents, hasLength(1));
    expect(cancelEvents.single.kind, PointerDeviceKind.mouse);
    expect(cancelEvents.single.device, downEvents.single.device);
    expect(cancelEvents.single.pointer, downEvents.single.pointer);
  });

  testWidgets(
    'pointer IDs and timestamps advance monotonically across gestures',
    (tester) async {
      final downEvents = <PointerDownEvent>[];
      void record(PointerEvent event) {
        if (event is PointerDownEvent) downEvents.add(event);
      }

      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              key: ValueKey<String>('monotonic-target'),
              width: 200,
              height: 200,
            ),
          ),
        ),
      );
      await tester.pump();

      GestureBinding.instance.pointerRouter.addGlobalRoute(record);
      addTearDown(
        () => GestureBinding.instance.pointerRouter.removeGlobalRoute(record),
      );

      final target = _targetFor(tester, 'monotonic-target');
      final engine = CockpitGestureEngine(delay: tester.pump);
      await engine.perform(CockpitGestureAction.tap(target: target));
      await engine.perform(CockpitGestureAction.doubleTap(target: target));
      await engine.perform(
        CockpitGestureAction.drag(
          target: target,
          delta: const Offset(24, 0),
          duration: const Duration(milliseconds: 50),
        ),
      );

      expect(downEvents.length, 4);
      for (var i = 1; i < downEvents.length; i += 1) {
        expect(downEvents[i].pointer, greaterThan(downEvents[i - 1].pointer));
        expect(
          downEvents[i].timeStamp,
          greaterThan(downEvents[i - 1].timeStamp),
        );
      }
    },
  );

  testWidgets(
    'cancellation cleans up drag, longPress, panZoom, and multiTouch',
    (tester) async {
      final cancels = <PointerCancelEvent>[];
      final panZoomEnds = <PointerPanZoomEndEvent>[];
      void record(PointerEvent event) {
        if (event is PointerCancelEvent) cancels.add(event);
        if (event is PointerPanZoomEndEvent) panZoomEnds.add(event);
      }

      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              key: ValueKey<String>('cancel-all-target'),
              width: 220,
              height: 220,
            ),
          ),
        ),
      );
      await tester.pump();

      GestureBinding.instance.pointerRouter.addGlobalRoute(record);
      addTearDown(
        () => GestureBinding.instance.pointerRouter.removeGlobalRoute(record),
      );

      final target = _targetFor(tester, 'cancel-all-target');
      final engine = CockpitGestureEngine();

      Future<void> runCancelled(CockpitGestureAction action) async {
        final token = CockpitExecutionCancellationToken();
        var steps = 0;
        Object? thrown;
        try {
          await engine.perform(
            action,
            delay: ([duration]) {
              steps += 1;
              if (steps == 1) {
                token.cancel('cancelled');
              }
              return Future<void>.value();
            },
            cancellationToken: token,
          );
        } on Object catch (error) {
          thrown = error;
        }
        expect(thrown, isA<CockpitExecutionCancelledException>());
      }

      await runCancelled(
        CockpitGestureAction.longPress(
          target: target,
          duration: const Duration(milliseconds: 200),
        ),
      );
      await runCancelled(
        CockpitGestureAction.drag(
          target: target,
          delta: const Offset(40, 0),
          duration: const Duration(milliseconds: 120),
        ),
      );
      await runCancelled(
        CockpitGestureAction.panZoom(
          target: target,
          delta: const Offset(40, 0),
          duration: const Duration(milliseconds: 120),
        ),
      );
      await runCancelled(
        CockpitGestureAction.multiTouch(
          target: target,
          sequence: const CockpitMultiTouchSequence(
            steps: <CockpitMultiTouchStep>[
              CockpitMultiTouchStep(
                pointer: 0,
                phase: CockpitMultiTouchPhase.down,
                atMs: 0,
                dx: -10,
                dy: 0,
              ),
              CockpitMultiTouchStep(
                pointer: 1,
                phase: CockpitMultiTouchPhase.down,
                atMs: 0,
                dx: 10,
                dy: 0,
              ),
              CockpitMultiTouchStep(
                pointer: 0,
                phase: CockpitMultiTouchPhase.up,
                atMs: 50,
                dx: -10,
                dy: 0,
              ),
              CockpitMultiTouchStep(
                pointer: 1,
                phase: CockpitMultiTouchPhase.up,
                atMs: 50,
                dx: 10,
                dy: 0,
              ),
            ],
          ),
        ),
      );

      // longPress (1) + drag (1) + multiTouch pointer 0 (1)
      expect(cancels.length, 3);
      expect(panZoomEnds, hasLength(1));
    },
  );

  testWidgets(
    'CockpitSurface preserves hover state across custom delays and updates gestureDelay dynamically',
    (tester) async {
      final hoverEvents = <PointerHoverEvent>[];
      void record(PointerEvent event) {
        if (event is PointerHoverEvent) hoverEvents.add(event);
      }

      var firstDelayCalls = 0;
      var secondDelayCalls = 0;
      Future<void> firstDelay([Duration? duration]) async {
        firstDelayCalls += 1;
        await tester.pump(duration);
      }

      Future<void> secondDelay([Duration? duration]) async {
        secondDelayCalls += 1;
        await tester.pump(duration);
      }

      Widget buildApp(CockpitGestureDelay delay) {
        return Directionality(
          textDirection: TextDirection.ltr,
          child: CockpitSurface(
            routeName: '/hover',
            gestureDelay: delay,
            child: const Center(
              child: SizedBox(
                key: ValueKey<String>('hover-box'),
                width: 120,
                height: 120,
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(buildApp(firstDelay));
      await tester.pump();
      GestureBinding.instance.pointerRouter.addGlobalRoute(record);
      addTearDown(
        () => GestureBinding.instance.pointerRouter.removeGlobalRoute(record),
      );

      final surfaceState = tester.state<CockpitSurfaceState>(
        find.byType(CockpitSurface),
      );
      final target = _targetFor(tester, 'hover-box');

      await surfaceState.performGesture(
        CockpitGestureAction.hover(target: target),
        delay: firstDelay,
      );
      await tester.pumpWidget(buildApp(secondDelay));
      await tester.pump();
      await surfaceState.performGesture(
        CockpitGestureAction.hover(target: target),
      );

      expect(firstDelayCalls, greaterThan(0));
      expect(secondDelayCalls, greaterThan(0));
      expect(hoverEvents, hasLength(2));
      expect(hoverEvents[1].pointer, hoverEvents[0].pointer);
      expect(hoverEvents[1].device, hoverEvents[0].device);
    },
  );
}

CockpitTarget _targetFor(WidgetTester tester, String keyValue) {
  final finder = find.byKey(ValueKey<String>(keyValue));
  final element = tester.element(finder);
  return CockpitTarget(
    registrationId: keyValue,
    keyValue: keyValue,
    routeName: '/',
    diagnosticNodeProvider: () => element,
  );
}
