import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../control/cockpit_command_type.dart';
import '../executor/cockpit_execution_cancellation_token.dart';
import '../runtime/cockpit_target_geometry.dart';
import '../runtime/cockpit_target_geometry_resolver.dart';
import 'cockpit_gesture_action.dart';
import 'cockpit_gesture_anchor.dart';
import 'cockpit_gesture_profile.dart';
import 'cockpit_multi_touch_sequence.dart';

typedef CockpitGestureDelay = Future<void> Function([Duration? duration]);
typedef CockpitViewportGeometryProvider = CockpitTargetGeometry? Function();
typedef _ActivePointer = ({
  Offset position,
  PointerDeviceKind kind,
  int device,
});

final class CockpitGestureEngine {
  CockpitGestureEngine({
    CockpitGestureDelay? delay,
    CockpitViewportGeometryProvider? viewportGeometryProvider,
  }) : _delay = delay,
       _viewportGeometryProvider = viewportGeometryProvider;

  final CockpitGestureDelay? _delay;
  final CockpitViewportGeometryProvider? _viewportGeometryProvider;
  int? _hoverViewId;
  PointerDeviceKind? _hoverDeviceKind;
  int? _hoverDevice;
  int? _hoverPointerId;
  int _nextPointerId = 1;
  bool _hasDispatchedPointer = false;
  Duration _lastTimeStamp = Duration.zero;
  bool _hasTimeStamp = false;

  Future<void> perform(
    CockpitGestureAction action, {
    CockpitGestureDelay? delay,
    CockpitExecutionCancellationToken? cancellationToken,
  }) async {
    cancellationToken?.throwIfCancelled();
    final geometry = _resolveGeometry(action);
    final origin = _resolvePrimaryOrigin(action, geometry);
    switch (action.type) {
      case CockpitGestureActionType.tap:
        await _performTap(
          geometry,
          action: action,
          origin: origin,
          pointerDeviceKind: action.pointerDeviceKind,
          buttons: action.buttons,
          delay: delay,
          cancellationToken: cancellationToken,
        );
      case CockpitGestureActionType.hover:
        await _performHover(
          geometry,
          origin: origin,
          pointerDeviceKind: action.pointerDeviceKind,
          delay: delay,
          cancellationToken: cancellationToken,
        );
      case CockpitGestureActionType.wheel:
        await _performWheel(
          geometry,
          origin: origin,
          delta: action.delta,
          steps: action.steps,
          interval: action.interval,
          pointerDeviceKind: action.pointerDeviceKind,
          delay: delay,
          cancellationToken: cancellationToken,
        );
      case CockpitGestureActionType.longPress:
        await _performLongPress(
          geometry,
          action.duration,
          origin: origin,
          pointerDeviceKind: action.pointerDeviceKind,
          buttons: action.buttons,
          delay: delay,
          cancellationToken: cancellationToken,
        );
      case CockpitGestureActionType.doubleTap:
        await _performDoubleTap(
          geometry,
          action.interval,
          origin: origin,
          pointerDeviceKind: action.pointerDeviceKind,
          buttons: action.buttons,
          delay: delay,
          cancellationToken: cancellationToken,
        );
      case CockpitGestureActionType.drag:
        await _performDrag(
          geometry: geometry,
          origin: origin,
          delta: action.delta,
          duration: action.duration,
          holdDuration: action.holdDuration,
          touchSlopX: action.touchSlopX,
          touchSlopY: action.touchSlopY,
          moveEventCount: action.moveEventCount,
          profile: action.profile,
          sampleHz: action.sampleHz,
          frameInterval: action.frameInterval,
          initialHoldDuration: action.initialHoldDuration,
          pointerDeviceKind: action.pointerDeviceKind,
          buttons: action.buttons,
          delay: delay,
          cancellationToken: cancellationToken,
        );
      case CockpitGestureActionType.fling:
        await _performFling(
          geometry: geometry,
          origin: origin,
          delta: action.delta,
          duration: action.duration,
          moveEventCount: action.moveEventCount,
          profile: action.profile,
          sampleHz: action.sampleHz,
          frameInterval: action.frameInterval,
          initialHoldDuration: action.initialHoldDuration,
          pointerDeviceKind: action.pointerDeviceKind,
          buttons: action.buttons,
          releaseVelocity: action.velocity,
          delay: delay,
          cancellationToken: cancellationToken,
        );
      case CockpitGestureActionType.swipe:
        await _performSwipe(
          geometry: geometry,
          origin: origin,
          useExplicitOrigin:
              action.origin != null ||
              action.anchor != CockpitGestureAnchor.center,
          direction: action.direction,
          distanceFactor: action.distanceFactor,
          duration: action.duration,
          moveEventCount: action.moveEventCount,
          profile: action.profile,
          sampleHz: action.sampleHz,
          frameInterval: action.frameInterval,
          initialHoldDuration: action.initialHoldDuration,
          pointerDeviceKind: action.pointerDeviceKind,
          buttons: action.buttons,
          delay: delay,
          cancellationToken: cancellationToken,
        );
      case CockpitGestureActionType.pinchZoom:
        await _performPinchZoom(
          geometry: geometry,
          origin: origin,
          scale: action.scale,
          startSpan: action.startSpan,
          useRecognitionPrelude:
              action.target?.locatorAncestors.any(
                (ancestor) => ancestor.typeName == 'Scrollable',
              ) ??
              false,
          duration: action.duration,
          moveEventCount: action.moveEventCount,
          profile: action.profile,
          sampleHz: action.sampleHz,
          frameInterval: action.frameInterval,
          initialHoldDuration: action.initialHoldDuration,
          delay: delay,
          cancellationToken: cancellationToken,
        );
      case CockpitGestureActionType.rotate:
        await _performRotate(
          geometry: geometry,
          origin: origin,
          rotation: action.rotation,
          startSpan: action.startSpan,
          duration: action.duration,
          moveEventCount: action.moveEventCount,
          profile: action.profile,
          sampleHz: action.sampleHz,
          frameInterval: action.frameInterval,
          initialHoldDuration: action.initialHoldDuration,
          delay: delay,
          cancellationToken: cancellationToken,
        );
      case CockpitGestureActionType.panZoom:
        await _performPanZoom(
          geometry: geometry,
          origin: origin,
          delta: action.delta,
          scale: action.scale,
          rotation: action.rotation,
          duration: action.duration,
          moveEventCount: action.moveEventCount,
          profile: action.profile,
          sampleHz: action.sampleHz,
          frameInterval: action.frameInterval,
          initialHoldDuration: action.initialHoldDuration,
          delay: delay,
          cancellationToken: cancellationToken,
        );
      case CockpitGestureActionType.multiTouch:
        final sequence = action.sequence;
        if (sequence == null) {
          throw ArgumentError.value(
            action.sequence,
            'action.sequence',
            'Multi-touch actions require a sequence.',
          );
        }
        await _performMultiTouch(
          geometry: geometry,
          origin: origin,
          sequence: sequence,
          delay: delay,
          cancellationToken: cancellationToken,
        );
    }
  }

  Future<void> _performHover(
    CockpitTargetGeometry geometry, {
    required Offset origin,
    required PointerDeviceKind pointerDeviceKind,
    CockpitGestureDelay? delay,
    CockpitExecutionCancellationToken? cancellationToken,
  }) async {
    cancellationToken?.throwIfCancelled();
    final position = _clampToViewport(geometry, origin);
    final device = _deviceForKind(pointerDeviceKind);
    final baseTime = _gestureBaseTime();
    // A hover is persistent input. Keep the synthetic mouse in the same view
    // so a later hover naturally produces exit/enter transitions instead of
    // leaving the previous view's MouseRegion active.
    if (_hoverViewId != null &&
        (_hoverViewId != geometry.viewId ||
            _hoverDeviceKind != pointerDeviceKind ||
            _hoverDevice != device)) {
      _handlePointerEvent(
        PointerRemovedEvent(
          timeStamp: _recordTimeStamp(baseTime),
          pointer: _hoverPointerId ?? _allocatePointerId(),
          device: _hoverDevice ?? 1,
          kind: _hoverDeviceKind ?? PointerDeviceKind.mouse,
          position: position,
          viewId: _hoverViewId!,
        ),
      );
      _hoverViewId = null;
      _hoverDeviceKind = null;
      _hoverDevice = null;
      _hoverPointerId = null;
    }
    if (_hoverViewId == null) {
      // MouseTracker accepts a first hover event without an Added event. This
      // is important on desktop where the host may already have reported a
      // mouse event before Cockpit's synthetic stream starts; injecting Added
      // in that state violates Flutter's Added/Removed lifecycle assertion.
      _hoverViewId = geometry.viewId;
      _hoverDeviceKind = pointerDeviceKind;
      _hoverDevice = device;
      _hoverPointerId = _allocatePointerId();
    }
    _handlePointerEvent(
      PointerHoverEvent(
        timeStamp: _recordTimeStamp(baseTime),
        pointer: _hoverPointerId!,
        device: device,
        kind: pointerDeviceKind,
        position: position,
        delta: Offset.zero,
        buttons: 0,
        viewId: geometry.viewId,
      ),
    );
    await _awaitDelay(
      Duration.zero,
      delay: delay,
      cancellationToken: cancellationToken,
    );
  }

  Future<void> _performWheel(
    CockpitTargetGeometry geometry, {
    required Offset origin,
    required Offset delta,
    required int steps,
    required Duration interval,
    required PointerDeviceKind pointerDeviceKind,
    CockpitGestureDelay? delay,
    CockpitExecutionCancellationToken? cancellationToken,
  }) async {
    if (!delta.dx.isFinite || !delta.dy.isFinite || delta == Offset.zero) {
      throw ArgumentError.value(
        delta,
        'delta',
        'Wheel delta must be finite and non-zero.',
      );
    }
    if (steps < 1 || steps > 1000) {
      throw ArgumentError.value(
        steps,
        'steps',
        'Wheel steps must be between 1 and 1000.',
      );
    }
    if (interval < Duration.zero) {
      throw ArgumentError.value(
        interval,
        'interval',
        'Wheel interval must not be negative.',
      );
    }
    final position = _clampToViewport(geometry, origin);
    final device = _deviceForKind(pointerDeviceKind);
    final baseTime = _gestureBaseTime();
    for (var step = 0; step < steps; step += 1) {
      cancellationToken?.throwIfCancelled();
      _handlePointerEvent(
        PointerScrollEvent(
          timeStamp: _recordTimeStamp(baseTime + (interval * step)),
          device: device,
          kind: pointerDeviceKind,
          position: position,
          scrollDelta: delta,
          viewId: geometry.viewId,
        ),
      );
      await _awaitDelay(
        interval,
        delay: delay,
        cancellationToken: cancellationToken,
      );
    }
    await _awaitDelay(
      Duration.zero,
      delay: delay,
      cancellationToken: cancellationToken,
    );
  }

  Future<void> _performTap(
    CockpitTargetGeometry geometry, {
    CockpitGestureAction? action,
    required Offset origin,
    required PointerDeviceKind pointerDeviceKind,
    required int buttons,
    CockpitGestureDelay? delay,
    CockpitExecutionCancellationToken? cancellationToken,
  }) async {
    final pointer = _allocatePointerId();
    final device = _deviceForKind(pointerDeviceKind);
    final baseTime = _gestureBaseTime();
    final active = <int, _ActivePointer>{};
    try {
      cancellationToken?.throwIfCancelled();
      _dispatchDown(
        pointer: pointer,
        geometry: geometry,
        position: origin,
        pointerDeviceKind: pointerDeviceKind,
        buttons: buttons,
        timeStamp: baseTime,
      );
      active[pointer] = (
        position: origin,
        kind: pointerDeviceKind,
        device: device,
      );
      await _awaitDelay(
        Duration.zero,
        delay: delay,
        cancellationToken: cancellationToken,
      );
      _dispatchUp(
        pointer: pointer,
        geometry: geometry,
        position: origin,
        pointerDeviceKind: pointerDeviceKind,
        timeStamp: baseTime + const Duration(milliseconds: 32),
      );
      active.remove(pointer);
    } catch (_) {
      _cancelActivePointers(
        active,
        geometry: geometry,
        timeStamp: _cancelTimeStamp(
          baseTime + const Duration(milliseconds: 32),
        ),
      );
      rethrow;
    }
    await _awaitDelay(
      Duration.zero,
      delay: delay,
      cancellationToken: cancellationToken,
    );
    // Flutter keeps a first tap in the gesture arena while a sibling
    // DoubleTapGestureRecognizer waits for a possible second contact. A
    // synthetic tap must observe that same decision window or it can report
    // success before the widget's onTap callback is committed. Only wait when
    // the resolved target actually advertises double-tap support; ordinary
    // controls retain the fast path.
    if (action?.target?.supportedCommands.contains(
          CockpitCommandType.doubleTap,
        ) ==
        true) {
      await _awaitDelay(
        kDoubleTapTimeout,
        delay: delay,
        cancellationToken: cancellationToken,
      );
    }
  }

  Future<void> _performLongPress(
    CockpitTargetGeometry geometry,
    Duration duration, {
    required Offset origin,
    required PointerDeviceKind pointerDeviceKind,
    required int buttons,
    CockpitGestureDelay? delay,
    CockpitExecutionCancellationToken? cancellationToken,
  }) async {
    final pointer = _allocatePointerId();
    final device = _deviceForKind(pointerDeviceKind);
    final baseTime = _gestureBaseTime();
    final active = <int, _ActivePointer>{};
    try {
      cancellationToken?.throwIfCancelled();
      _dispatchDown(
        pointer: pointer,
        geometry: geometry,
        position: origin,
        pointerDeviceKind: pointerDeviceKind,
        buttons: buttons,
        timeStamp: baseTime,
      );
      active[pointer] = (
        position: origin,
        kind: pointerDeviceKind,
        device: device,
      );
      await _awaitDelay(
        Duration.zero,
        delay: delay,
        cancellationToken: cancellationToken,
      );
      await _awaitDelay(
        duration,
        delay: delay,
        cancellationToken: cancellationToken,
      );
      _dispatchUp(
        pointer: pointer,
        geometry: geometry,
        position: origin,
        pointerDeviceKind: pointerDeviceKind,
        timeStamp: baseTime + duration,
      );
      active.remove(pointer);
    } catch (_) {
      _cancelActivePointers(
        active,
        geometry: geometry,
        timeStamp: _cancelTimeStamp(baseTime + duration),
      );
      rethrow;
    }
    await _awaitDelay(
      Duration.zero,
      delay: delay,
      cancellationToken: cancellationToken,
    );
  }

  Future<void> _performDoubleTap(
    CockpitTargetGeometry geometry,
    Duration interval, {
    required Offset origin,
    required PointerDeviceKind pointerDeviceKind,
    required int buttons,
    CockpitGestureDelay? delay,
    CockpitExecutionCancellationToken? cancellationToken,
  }) async {
    // Flutter's DoubleTapGestureRecognizer keeps the first tap's recognizer
    // state alive while it waits for the second contact. Reusing the same
    // pointer id for that second contact makes the framework treat it as a
    // duplicate pointer stream and assert in debug/profile builds. A real
    // platform stream allocates a fresh contact id for each tap, so mirror
    // that lifecycle here.
    final firstPointer = _allocatePointerId();
    final secondPointer = _allocatePointerId();
    final device = _deviceForKind(pointerDeviceKind);
    final baseTime = _gestureBaseTime();
    final active = <int, _ActivePointer>{};
    try {
      cancellationToken?.throwIfCancelled();
      _dispatchDown(
        pointer: firstPointer,
        geometry: geometry,
        position: origin,
        pointerDeviceKind: pointerDeviceKind,
        buttons: buttons,
        timeStamp: baseTime,
      );
      active[firstPointer] = (
        position: origin,
        kind: pointerDeviceKind,
        device: device,
      );
      await _awaitDelay(
        Duration.zero,
        delay: delay,
        cancellationToken: cancellationToken,
      );
      _dispatchUp(
        pointer: firstPointer,
        geometry: geometry,
        position: origin,
        pointerDeviceKind: pointerDeviceKind,
        timeStamp: baseTime + const Duration(milliseconds: 32),
      );
      active.remove(firstPointer);
      await _awaitDelay(
        interval,
        delay: delay,
        cancellationToken: cancellationToken,
      );
      _dispatchDown(
        pointer: secondPointer,
        geometry: geometry,
        position: origin,
        pointerDeviceKind: pointerDeviceKind,
        buttons: buttons,
        timeStamp: baseTime + interval + const Duration(milliseconds: 32),
      );
      active[secondPointer] = (
        position: origin,
        kind: pointerDeviceKind,
        device: device,
      );
      await _awaitDelay(
        Duration.zero,
        delay: delay,
        cancellationToken: cancellationToken,
      );
      _dispatchUp(
        pointer: secondPointer,
        geometry: geometry,
        position: origin,
        pointerDeviceKind: pointerDeviceKind,
        timeStamp: baseTime + interval + const Duration(milliseconds: 64),
      );
      active.remove(secondPointer);
    } catch (_) {
      _cancelActivePointers(
        active,
        geometry: geometry,
        timeStamp: _cancelTimeStamp(
          baseTime + interval + const Duration(milliseconds: 64),
        ),
      );
      rethrow;
    }
    await _awaitDelay(
      Duration.zero,
      delay: delay,
      cancellationToken: cancellationToken,
    );
  }

  Future<void> _performDrag({
    required CockpitTargetGeometry geometry,
    required Offset origin,
    required Offset delta,
    required Duration duration,
    required Duration holdDuration,
    double touchSlopX = cockpitDefaultDragTouchSlop,
    double touchSlopY = cockpitDefaultDragTouchSlop,
    int moveEventCount = 0,
    required CockpitGestureProfile profile,
    double? sampleHz,
    Duration? frameInterval,
    required Duration initialHoldDuration,
    required PointerDeviceKind pointerDeviceKind,
    required int buttons,
    CockpitGestureDelay? delay,
    CockpitExecutionCancellationToken? cancellationToken,
  }) async {
    final start = origin;
    final end = origin + delta;
    await _dispatchPolylineDrag(
      geometry: geometry,
      waypoints: _buildSlopAwareDragWaypoints(
        start,
        end,
        touchSlopX: touchSlopX,
        touchSlopY: touchSlopY,
      ),
      duration: duration,
      holdDuration: holdDuration + initialHoldDuration,
      moveEventCount: moveEventCount,
      profile: profile,
      sampleHz: sampleHz,
      frameInterval: frameInterval,
      pointerDeviceKind: pointerDeviceKind,
      buttons: buttons,
      delay: delay,
      cancellationToken: cancellationToken,
    );
  }

  Future<void> _performSwipe({
    required CockpitTargetGeometry geometry,
    required Offset origin,
    required bool useExplicitOrigin,
    required AxisDirection direction,
    required double distanceFactor,
    required Duration duration,
    required int moveEventCount,
    required CockpitGestureProfile profile,
    double? sampleHz,
    Duration? frameInterval,
    required Duration initialHoldDuration,
    required PointerDeviceKind pointerDeviceKind,
    required int buttons,
    CockpitGestureDelay? delay,
    CockpitExecutionCancellationToken? cancellationToken,
  }) {
    final clampedFactor = distanceFactor.clamp(0.15, 0.95);
    final distance = switch (direction) {
      AxisDirection.left ||
      AxisDirection.right => math.max(geometry.width * clampedFactor, 96),
      AxisDirection.up ||
      AxisDirection.down => math.max(geometry.height * clampedFactor, 96),
    }.toDouble();
    final start = useExplicitOrigin
        ? origin
        : switch (direction) {
            AxisDirection.left => Offset(
              geometry.right - (geometry.width * 0.18),
              geometry.centerY,
            ),
            AxisDirection.right => Offset(
              geometry.left + (geometry.width * 0.18),
              geometry.centerY,
            ),
            AxisDirection.up => Offset(
              geometry.centerX,
              geometry.bottom - (geometry.height * 0.18),
            ),
            AxisDirection.down => Offset(
              geometry.centerX,
              geometry.top + (geometry.height * 0.18),
            ),
          };
    final end = switch (direction) {
      AxisDirection.left => Offset(start.dx - distance, start.dy),
      AxisDirection.right => Offset(start.dx + distance, start.dy),
      AxisDirection.up => Offset(start.dx, start.dy - distance),
      AxisDirection.down => Offset(start.dx, start.dy + distance),
    };
    return _dispatchPolylineDrag(
      geometry: geometry,
      waypoints: <Offset>[start, end],
      duration: duration,
      holdDuration: initialHoldDuration,
      moveEventCount: moveEventCount,
      profile: profile,
      sampleHz: sampleHz,
      frameInterval: frameInterval,
      pointerDeviceKind: pointerDeviceKind,
      buttons: buttons,
      delay: delay,
      cancellationToken: cancellationToken,
    );
  }

  Future<void> _performFling({
    required CockpitTargetGeometry geometry,
    required Offset origin,
    required Offset delta,
    required Duration duration,
    int moveEventCount = 50,
    required CockpitGestureProfile profile,
    double? sampleHz,
    Duration? frameInterval,
    required Duration initialHoldDuration,
    required PointerDeviceKind pointerDeviceKind,
    required int buttons,
    double? releaseVelocity,
    CockpitGestureDelay? delay,
    CockpitExecutionCancellationToken? cancellationToken,
  }) {
    return _dispatchPolylineDrag(
      geometry: geometry,
      waypoints: <Offset>[origin, origin + delta],
      duration: duration,
      holdDuration: initialHoldDuration,
      moveEventCount: moveEventCount,
      profile: profile,
      sampleHz: sampleHz,
      frameInterval: frameInterval,
      pointerDeviceKind: pointerDeviceKind,
      buttons: buttons,
      releaseVelocity: releaseVelocity,
      delay: delay,
      cancellationToken: cancellationToken,
    );
  }

  Future<void> _performPinchZoom({
    required CockpitTargetGeometry geometry,
    required Offset origin,
    required double scale,
    required double startSpan,
    required bool useRecognitionPrelude,
    required Duration duration,
    int moveEventCount = 0,
    required CockpitGestureProfile profile,
    double? sampleHz,
    Duration? frameInterval,
    required Duration initialHoldDuration,
    CockpitGestureDelay? delay,
    CockpitExecutionCancellationToken? cancellationToken,
  }) async {
    final clampedScale = scale.clamp(0.25, 4.0).toDouble();
    final requestedSpan = _resolveGestureSpan(geometry, startSpan);
    var baseSpan = requestedSpan;
    var recognitionRadius = baseSpan / 2;
    if (useRecognitionPrelude) {
      // ScaleGestureRecognizer measures span as the average distance from
      // each pointer to the focal point (half of the finger-to-finger
      // distance). It resets that span when a competing scroll recognizer
      // loses the arena, so establish a symmetric baseline first and apply
      // the authored ratio from that baseline.
      //
      // Keep the intermediate move just above scale slop. The first pointer
      // is dispatched before the second at each timestamp, so a larger
      // overshoot can cross slop on that asymmetric half-step and reset the
      // baseline too early.
      const recognitionDelta = kScaleSlop + 1;
      if (clampedScale < 1 && baseSpan / 2 <= recognitionDelta) {
        baseSpan = _resolveGestureSpan(
          geometry,
          math.max(baseSpan, 2 * (recognitionDelta + 4)),
        );
      }
      final baseRadius = baseSpan / 2;
      recognitionRadius = clampedScale > 1
          ? baseRadius + recognitionDelta
          : baseRadius - recognitionDelta;
    }
    final endRadius =
        (useRecognitionPrelude ? recognitionRadius : baseSpan / 2) *
        clampedScale;
    final firstPointer = _allocatePointerId();
    final secondPointer = _allocatePointerId();
    final startOffsets = <int, Offset>{
      firstPointer: Offset(-baseSpan / 2, 0),
      secondPointer: Offset(baseSpan / 2, 0),
    };
    final recognitionOffsets = useRecognitionPrelude
        ? <int, Offset>{
            firstPointer: Offset(-recognitionRadius, 0),
            secondPointer: Offset(recognitionRadius, 0),
          }
        : null;
    final endOffsets = <int, Offset>{
      firstPointer: Offset(-endRadius, 0),
      secondPointer: Offset(endRadius, 0),
    };
    await _performInterpolatedMultiPointerGesture(
      geometry: geometry,
      origin: _fitMultiPointerOrigin(geometry, origin, <Offset>[
        ...startOffsets.values,
        ...?recognitionOffsets?.values,
        ...endOffsets.values,
      ]),
      startOffsets: startOffsets,
      recognitionOffsets: recognitionOffsets,
      endOffsets: endOffsets,
      duration: duration,
      moveEventCount: moveEventCount,
      profile: profile,
      sampleHz: sampleHz,
      frameInterval: frameInterval,
      initialHoldDuration: initialHoldDuration,
      delay: delay,
      cancellationToken: cancellationToken,
    );
  }

  Future<void> _performRotate({
    required CockpitTargetGeometry geometry,
    required Offset origin,
    required double rotation,
    required double startSpan,
    required Duration duration,
    int moveEventCount = 0,
    required CockpitGestureProfile profile,
    double? sampleHz,
    Duration? frameInterval,
    required Duration initialHoldDuration,
    CockpitGestureDelay? delay,
    CockpitExecutionCancellationToken? cancellationToken,
  }) async {
    final span = _resolveGestureSpan(geometry, startSpan);
    final radius = span / 2;
    // A mathematically pure rotation changes neither span nor focal point, so
    // Flutter's scale recognizer cannot win against an enclosing scrollable.
    // Cross scale slop first, then rotate from the recognizer's new baseline.
    final recognitionRadius = radius + kScaleSlop + 4;
    final endLeft = Offset(
      -recognitionRadius * math.cos(rotation),
      -recognitionRadius * math.sin(rotation),
    );
    final endRight = Offset(
      recognitionRadius * math.cos(rotation),
      recognitionRadius * math.sin(rotation),
    );
    final firstPointer = _allocatePointerId();
    final secondPointer = _allocatePointerId();
    final startOffsets = <int, Offset>{
      firstPointer: Offset(-radius, 0),
      secondPointer: Offset(radius, 0),
    };
    final recognitionOffsets = <int, Offset>{
      firstPointer: Offset(-recognitionRadius, 0),
      secondPointer: Offset(recognitionRadius, 0),
    };
    final endOffsets = <int, Offset>{
      firstPointer: endLeft,
      secondPointer: endRight,
    };
    await _performInterpolatedMultiPointerGesture(
      geometry: geometry,
      origin: _fitMultiPointerOrigin(geometry, origin, <Offset>[
        ...startOffsets.values,
        ...recognitionOffsets.values,
        ...endOffsets.values,
      ]),
      startOffsets: startOffsets,
      recognitionOffsets: recognitionOffsets,
      endOffsets: endOffsets,
      duration: duration,
      moveEventCount: moveEventCount,
      profile: profile,
      sampleHz: sampleHz,
      frameInterval: frameInterval,
      initialHoldDuration: initialHoldDuration,
      delay: delay,
      cancellationToken: cancellationToken,
    );
  }

  double _resolveGestureSpan(
    CockpitTargetGeometry geometry,
    double requestedSpan,
  ) {
    final referenceShortestSide = geometry.shortestSide > 0
        ? geometry.shortestSide
        : math.min(geometry.viewportWidth, geometry.viewportHeight);
    final maxSpan = math.max(12.0, referenceShortestSide * 0.85);
    return requestedSpan.clamp(12.0, maxSpan).toDouble();
  }

  /// Keeps generated two-finger gestures inside the active viewport. A target
  /// can legitimately be near an edge, but independently clamping each finger
  /// would collapse the span and change the authored scale/rotation. Move the
  /// focal point inward as needed while preserving the target's position when
  /// the complete gesture already fits.
  Offset _fitMultiPointerOrigin(
    CockpitTargetGeometry geometry,
    Offset origin,
    Iterable<Offset> offsets,
  ) {
    var minDx = 0.0;
    var maxDx = 0.0;
    var minDy = 0.0;
    var maxDy = 0.0;
    for (final offset in offsets) {
      minDx = math.min(minDx, offset.dx);
      maxDx = math.max(maxDx, offset.dx);
      minDy = math.min(minDy, offset.dy);
      maxDy = math.max(maxDy, offset.dy);
    }
    final minOriginX = geometry.viewportLeft + 1 - minDx;
    final maxOriginX = geometry.viewportRight - 1 - maxDx;
    final minOriginY = geometry.viewportTop + 1 - minDy;
    final maxOriginY = geometry.viewportBottom - 1 - maxDy;
    final fittedX = minOriginX <= maxOriginX
        ? origin.dx.clamp(minOriginX, maxOriginX).toDouble()
        : geometry.viewportLeft + geometry.viewportWidth / 2;
    final fittedY = minOriginY <= maxOriginY
        ? origin.dy.clamp(minOriginY, maxOriginY).toDouble()
        : geometry.viewportTop + geometry.viewportHeight / 2;
    return Offset(fittedX, fittedY);
  }

  Future<void> _performPanZoom({
    required CockpitTargetGeometry geometry,
    required Offset origin,
    required Offset delta,
    required double scale,
    required double rotation,
    required Duration duration,
    int moveEventCount = 0,
    required CockpitGestureProfile profile,
    double? sampleHz,
    Duration? frameInterval,
    required Duration initialHoldDuration,
    CockpitGestureDelay? delay,
    CockpitExecutionCancellationToken? cancellationToken,
  }) async {
    final pointer = _allocatePointerId();
    final baseTime = _gestureBaseTime();
    final stepCount = _resolvedMoveEventCount(
      duration,
      moveEventCount,
      profile: profile,
      sampleHz: sampleHz,
      frameInterval: frameInterval,
    );
    var active = false;
    try {
      cancellationToken?.throwIfCancelled();
      _dispatchPanZoomStart(
        pointer: pointer,
        geometry: geometry,
        position: origin,
        timeStamp: baseTime,
      );
      active = true;
      await _awaitDelay(
        Duration.zero,
        delay: delay,
        cancellationToken: cancellationToken,
      );
      if (initialHoldDuration > Duration.zero) {
        await _awaitDelay(
          initialHoldDuration,
          delay: delay,
          cancellationToken: cancellationToken,
        );
      }
      var previousPan = Offset.zero;
      var previousUs = 0;
      for (var step = 1; step <= stepCount; step += 1) {
        cancellationToken?.throwIfCancelled();
        final t = step / stepCount;
        final nextUs = (duration.inMicroseconds * t).round();
        final pan = delta * t;
        _dispatchPanZoomUpdate(
          pointer: pointer,
          geometry: geometry,
          position: origin,
          pan: pan,
          panDelta: pan - previousPan,
          scale: 1 + ((scale - 1) * t),
          rotation: rotation * t,
          timeStamp:
              baseTime + initialHoldDuration + Duration(microseconds: nextUs),
        );
        previousPan = pan;
        await _awaitDelay(
          Duration(microseconds: nextUs - previousUs),
          delay: delay,
          cancellationToken: cancellationToken,
        );
        previousUs = nextUs;
      }
      _dispatchPanZoomEnd(
        pointer: pointer,
        geometry: geometry,
        position: origin,
        timeStamp:
            baseTime +
            initialHoldDuration +
            duration +
            const Duration(milliseconds: 24),
      );
      active = false;
    } catch (_) {
      if (active) {
        try {
          _dispatchPanZoomEnd(
            pointer: pointer,
            geometry: geometry,
            position: origin,
            timeStamp: _cancelTimeStamp(
              baseTime +
                  initialHoldDuration +
                  duration +
                  const Duration(milliseconds: 24),
            ),
          );
        } on Object {
          // Best effort: preserve the original gesture failure.
        }
      }
      rethrow;
    }
    await _awaitDelay(
      Duration.zero,
      delay: delay,
      cancellationToken: cancellationToken,
    );
  }

  Future<void> _performMultiTouch({
    required CockpitTargetGeometry geometry,
    required Offset origin,
    required CockpitMultiTouchSequence sequence,
    CockpitGestureDelay? delay,
    CockpitExecutionCancellationToken? cancellationToken,
  }) async {
    if (sequence.steps.isEmpty) {
      throw ArgumentError.value(
        sequence.steps,
        'sequence.steps',
        'Multi-touch sequences must contain at least one step.',
      );
    }

    final indexedSteps = <({int index, CockpitMultiTouchStep step})>[];
    for (var index = 0; index < sequence.steps.length; index += 1) {
      indexedSteps.add((index: index, step: sequence.steps[index]));
    }
    indexedSteps.sort((left, right) {
      final timeCompare = left.step.atMs.compareTo(right.step.atMs);
      if (timeCompare != 0) {
        return timeCompare;
      }
      final pointerCompare = left.step.pointer.compareTo(right.step.pointer);
      if (pointerCompare != 0) {
        return pointerCompare;
      }
      // List.sort is not stable. Preserve authored order when two events have
      // the same timestamp and pointer so down/move/up sequences remain
      // deterministic.
      return left.index.compareTo(right.index);
    });
    final orderedSteps = indexedSteps
        .map((entry) => entry.step)
        .toList(growable: false);
    _validateMultiTouchSequence(orderedSteps);

    final pointerOffset = _hasDispatchedPointer ? _nextPointerId : 0;
    var maxPointerId = _nextPointerId - 1;
    final touchDevice = _deviceForKind(PointerDeviceKind.touch);
    final baseTime = _gestureBaseTime();
    final activePointers = <int, _ActivePointer>{};
    var currentAtMs = 0;
    try {
      for (final step in orderedSteps) {
        cancellationToken?.throwIfCancelled();
        final deltaMs = step.atMs - currentAtMs;
        if (deltaMs > 0) {
          await _awaitDelay(
            Duration(milliseconds: deltaMs),
            delay: delay,
            cancellationToken: cancellationToken,
          );
        }
        currentAtMs = step.atMs;

        final pointerId = step.pointer + pointerOffset;
        if (pointerId > maxPointerId) {
          maxPointerId = pointerId;
        }
        final position = Offset(origin.dx + step.dx, origin.dy + step.dy);
        final eventTime = baseTime + Duration(milliseconds: step.atMs);
        switch (step.phase) {
          case CockpitMultiTouchPhase.down:
            _dispatchDown(
              pointer: pointerId,
              geometry: geometry,
              position: position,
              pointerDeviceKind: PointerDeviceKind.touch,
              buttons: kPrimaryButton,
              timeStamp: eventTime,
            );
            activePointers[pointerId] = (
              position: position,
              kind: PointerDeviceKind.touch,
              device: touchDevice,
            );
          case CockpitMultiTouchPhase.move:
            _dispatchMove(
              pointer: pointerId,
              geometry: geometry,
              previousPosition: activePointers[pointerId]!.position,
              nextPosition: position,
              pointerDeviceKind: PointerDeviceKind.touch,
              buttons: kPrimaryButton,
              timeStamp: eventTime,
            );
            activePointers[pointerId] = (
              position: position,
              kind: PointerDeviceKind.touch,
              device: touchDevice,
            );
          case CockpitMultiTouchPhase.up:
            _dispatchUp(
              pointer: pointerId,
              geometry: geometry,
              position: position,
              pointerDeviceKind: PointerDeviceKind.touch,
              timeStamp: eventTime,
            );
            activePointers.remove(pointerId);
        }

        await _awaitDelay(
          Duration.zero,
          delay: delay,
          cancellationToken: cancellationToken,
        );
      }
    } on Object {
      // Release every still-active pointer so a failed sequence cannot leave
      // phantom pointers stuck in GestureBinding.
      _cancelActivePointers(
        activePointers,
        geometry: geometry,
        timeStamp: _cancelTimeStamp(
          baseTime + Duration(milliseconds: currentAtMs),
        ),
      );
      rethrow;
    } finally {
      if (maxPointerId >= _nextPointerId) {
        _nextPointerId = maxPointerId + 1;
      }
      _hasDispatchedPointer = true;
    }

    await _awaitDelay(
      Duration.zero,
      delay: delay,
      cancellationToken: cancellationToken,
    );
  }

  void _validateMultiTouchSequence(List<CockpitMultiTouchStep> orderedSteps) {
    if (orderedSteps.length > 10000) {
      throw ArgumentError.value(
        orderedSteps.length,
        'sequence.steps',
        'Multi-touch sequences must contain no more than 10000 steps.',
      );
    }
    final activePointers = <int>{};
    for (final step in orderedSteps) {
      if (step.pointer < 0) {
        throw ArgumentError.value(
          step.pointer,
          'step.pointer',
          'Multi-touch pointer IDs must be non-negative.',
        );
      }
      if (step.atMs < 0) {
        throw ArgumentError.value(
          step.atMs,
          'step.atMs',
          'Multi-touch timestamps must not be negative.',
        );
      }
      if (!step.dx.isFinite || !step.dy.isFinite) {
        throw ArgumentError('Multi-touch coordinates must be finite numbers.');
      }
      switch (step.phase) {
        case CockpitMultiTouchPhase.down:
          if (!activePointers.add(step.pointer)) {
            throw ArgumentError.value(
              step.pointer,
              'step.pointer',
              'Down events require a pointer that is not already active.',
            );
          }
        case CockpitMultiTouchPhase.move:
          if (!activePointers.contains(step.pointer)) {
            throw ArgumentError.value(
              step.pointer,
              'step.pointer',
              'Move events require an active pointer.',
            );
          }
        case CockpitMultiTouchPhase.up:
          if (!activePointers.remove(step.pointer)) {
            throw ArgumentError.value(
              step.pointer,
              'step.pointer',
              'Up events require an active pointer.',
            );
          }
      }
    }
    if (activePointers.isNotEmpty) {
      throw ArgumentError(
        'Multi-touch sequences must release all active pointers before completion.',
      );
    }
  }

  void _cancelActivePointers(
    Map<int, _ActivePointer> activePointers, {
    required CockpitTargetGeometry geometry,
    required Duration timeStamp,
  }) {
    for (final entry in activePointers.entries) {
      try {
        _dispatchCancel(
          pointer: entry.key,
          geometry: geometry,
          position: entry.value.position,
          pointerDeviceKind: entry.value.kind,
          device: entry.value.device,
          timeStamp: timeStamp,
        );
      } on Object {
        // Best effort: keep cancelling the remaining pointers.
      }
    }
    activePointers.clear();
  }

  Future<void> _performInterpolatedMultiPointerGesture({
    required CockpitTargetGeometry geometry,
    required Offset origin,
    required Map<int, Offset> startOffsets,
    Map<int, Offset>? recognitionOffsets,
    required Map<int, Offset> endOffsets,
    required Duration duration,
    required int moveEventCount,
    required CockpitGestureProfile profile,
    double? sampleHz,
    Duration? frameInterval,
    required Duration initialHoldDuration,
    CockpitGestureDelay? delay,
    CockpitExecutionCancellationToken? cancellationToken,
  }) async {
    final pointerIds = startOffsets.keys.toList(growable: false)..sort();
    final stepCount = _resolvedMoveEventCount(
      duration,
      moveEventCount,
      profile: profile,
      sampleHz: sampleHz,
      frameInterval: frameInterval,
    );
    final touchDevice = _deviceForKind(PointerDeviceKind.touch);
    final baseTime = _gestureBaseTime();
    final previousPositions = <int, Offset>{};
    final activePointers = <int, _ActivePointer>{};
    try {
      cancellationToken?.throwIfCancelled();
      for (final pointer in pointerIds) {
        final start = startOffsets[pointer];
        final end = endOffsets[pointer];
        if (start == null || end == null) {
          throw ArgumentError(
            'Multi-pointer gestures require matching start and end offsets.',
          );
        }
        previousPositions[pointer] = start;
        final position = Offset(origin.dx + start.dx, origin.dy + start.dy);
        _dispatchDown(
          pointer: pointer,
          geometry: geometry,
          position: position,
          pointerDeviceKind: PointerDeviceKind.touch,
          buttons: kPrimaryButton,
          timeStamp: baseTime,
        );
        activePointers[pointer] = (
          position: position,
          kind: PointerDeviceKind.touch,
          device: touchDevice,
        );
      }
      await _awaitDelay(
        Duration.zero,
        delay: delay,
        cancellationToken: cancellationToken,
      );
      if (initialHoldDuration > Duration.zero) {
        await _awaitDelay(
          initialHoldDuration,
          delay: delay,
          cancellationToken: cancellationToken,
        );
      }
      var previousUs = 0;
      Future<void> dispatchPhase({
        required Map<int, Offset> phaseStart,
        required Map<int, Offset> phaseEnd,
        required int eventCount,
        required int durationUs,
      }) async {
        final phaseStartUs = previousUs;
        for (var step = 1; step <= eventCount; step += 1) {
          cancellationToken?.throwIfCancelled();
          final t = step / eventCount;
          final nextUs = phaseStartUs + (durationUs * t).round();
          for (final pointer in pointerIds) {
            final start = phaseStart[pointer];
            final end = phaseEnd[pointer];
            if (start == null || end == null) {
              throw ArgumentError(
                'Multi-pointer gesture phases require matching pointer offsets.',
              );
            }
            final previousOffset = previousPositions[pointer]!;
            final nextOffset = Offset.lerp(start, end, t)!;
            final nextPosition = Offset(
              origin.dx + nextOffset.dx,
              origin.dy + nextOffset.dy,
            );
            _dispatchMove(
              pointer: pointer,
              geometry: geometry,
              previousPosition: Offset(
                origin.dx + previousOffset.dx,
                origin.dy + previousOffset.dy,
              ),
              nextPosition: nextPosition,
              pointerDeviceKind: PointerDeviceKind.touch,
              buttons: kPrimaryButton,
              timeStamp:
                  baseTime +
                  initialHoldDuration +
                  Duration(microseconds: nextUs),
            );
            previousPositions[pointer] = nextOffset;
            activePointers[pointer] = (
              position: nextPosition,
              kind: PointerDeviceKind.touch,
              device: touchDevice,
            );
          }
          await _awaitDelay(
            Duration(microseconds: nextUs - previousUs),
            delay: delay,
            cancellationToken: cancellationToken,
          );
          previousUs = nextUs;
        }
      }

      if (recognitionOffsets == null) {
        await dispatchPhase(
          phaseStart: startOffsets,
          phaseEnd: endOffsets,
          eventCount: stepCount,
          durationUs: duration.inMicroseconds,
        );
      } else {
        final recognitionStepCount = math.max(2, (stepCount * 0.35).round());
        final actionStepCount = math.max(2, stepCount - recognitionStepCount);
        final recognitionDurationUs = (duration.inMicroseconds * 0.35).round();
        await dispatchPhase(
          phaseStart: startOffsets,
          phaseEnd: recognitionOffsets,
          eventCount: recognitionStepCount,
          durationUs: recognitionDurationUs,
        );
        await _awaitDelay(
          Duration.zero,
          delay: delay,
          cancellationToken: cancellationToken,
        );
        await dispatchPhase(
          phaseStart: recognitionOffsets,
          phaseEnd: endOffsets,
          eventCount: actionStepCount,
          durationUs: duration.inMicroseconds - recognitionDurationUs,
        );
      }

      for (final pointer in pointerIds.reversed) {
        final end = previousPositions[pointer]!;
        _dispatchUp(
          pointer: pointer,
          geometry: geometry,
          position: Offset(origin.dx + end.dx, origin.dy + end.dy),
          pointerDeviceKind: PointerDeviceKind.touch,
          timeStamp:
              baseTime +
              initialHoldDuration +
              duration +
              const Duration(milliseconds: 24),
        );
        activePointers.remove(pointer);
      }
      await _awaitDelay(
        Duration.zero,
        delay: delay,
        cancellationToken: cancellationToken,
      );
    } catch (_) {
      _cancelActivePointers(
        activePointers,
        geometry: geometry,
        timeStamp: _cancelTimeStamp(
          baseTime +
              initialHoldDuration +
              duration +
              const Duration(milliseconds: 24),
        ),
      );
      rethrow;
    }
  }

  Future<void> _dispatchPolylineDrag({
    required CockpitTargetGeometry geometry,
    required List<Offset> waypoints,
    required Duration duration,
    required Duration holdDuration,
    int moveEventCount = 0,
    required CockpitGestureProfile profile,
    double? sampleHz,
    Duration? frameInterval,
    required PointerDeviceKind pointerDeviceKind,
    required int buttons,
    double? releaseVelocity,
    CockpitGestureDelay? delay,
    CockpitExecutionCancellationToken? cancellationToken,
  }) async {
    final normalizedWaypoints = _normalizeWaypoints(waypoints);
    if (normalizedWaypoints.length < 2) {
      throw ArgumentError.value(
        waypoints,
        'waypoints',
        'Gesture paths must contain at least two unique points.',
      );
    }
    final start = normalizedWaypoints.first;
    final end = normalizedWaypoints.last;
    final sampledPositions = _samplePolyline(
      normalizedWaypoints,
      _resolvedMoveEventCount(
        duration,
        moveEventCount,
        profile: profile,
        sampleHz: sampleHz,
        frameInterval: frameInterval,
      ),
    );

    final pointer = _allocatePointerId();
    final device = _deviceForKind(pointerDeviceKind);
    final baseTime = _gestureBaseTime();
    final active = <int, _ActivePointer>{};
    var previous = start;
    try {
      cancellationToken?.throwIfCancelled();
      _dispatchDown(
        pointer: pointer,
        geometry: geometry,
        position: start,
        pointerDeviceKind: pointerDeviceKind,
        buttons: buttons,
        timeStamp: baseTime,
      );
      active[pointer] = (
        position: start,
        kind: pointerDeviceKind,
        device: device,
      );
      await _awaitDelay(
        Duration.zero,
        delay: delay,
        cancellationToken: cancellationToken,
      );
      if (holdDuration > Duration.zero) {
        await _awaitDelay(
          holdDuration,
          delay: delay,
          cancellationToken: cancellationToken,
        );
      }

      var previousUs = 0;
      // A velocity-bearing gesture must carry motion through the whole
      // trailing window VelocityTracker samples (~40ms), not just a single
      // terminal jump — a last-sample spike averages out against the earlier
      // stationary samples. When a release velocity is requested, the sampled
      // path covers only `bulkDistance` over `duration`, then a short
      // constant-velocity release tail travels `releaseVelocity *
      // releaseWindow` across several moves ending at `end`, so every sample
      // in the tracker's history window moves at the release velocity. The
      // tail is anchored to the CLAMPED end so it stays on-screen even when
      // the authored delta overshoots the edge.
      final totalUs = duration.inMicroseconds;
      final stepCount = sampledPositions.length;
      const releaseWindowUs = 40000; // ~VelocityTracker history window.
      const releaseSteps = 6;
      int releaseWindowEffectiveUs = 0;
      Offset releaseTo = end;
      if (releaseVelocity != null && releaseVelocity > 0 && totalUs > 0) {
        releaseWindowEffectiveUs = releaseWindowUs;
        releaseTo = _clampToViewport(geometry, end);
      }
      for (var index = 0; index < stepCount; index += 1) {
        cancellationToken?.throwIfCancelled();
        final t = (index + 1) / stepCount;
        final nextUs = (totalUs * t).round();
        var next = sampledPositions[index];
        if (releaseWindowEffectiveUs > 0) {
          // Pull the whole sampled path back by the release-tail distance so
          // it ends `releaseVelocity * releaseWindow` short of `releaseTo`;
          // the appended tail then carries the rest at the release velocity.
          final ray = releaseTo - start;
          final rayLength = ray.distance;
          final releaseDist =
              releaseVelocity! * (releaseWindowEffectiveUs / 1000000);
          final bulkFraction = rayLength > 0
              ? ((rayLength - releaseDist) / rayLength).clamp(0.0, 1.0)
              : 0.0;
          next = start + ((releaseTo - start) * (t * bulkFraction));
        }
        _dispatchMove(
          pointer: pointer,
          geometry: geometry,
          previousPosition: previous,
          nextPosition: next,
          pointerDeviceKind: pointerDeviceKind,
          buttons: buttons,
          timeStamp: baseTime + holdDuration + Duration(microseconds: nextUs),
        );
        previous = next;
        active[pointer] = (
          position: previous,
          kind: pointerDeviceKind,
          device: device,
        );
        await _awaitDelay(
          Duration(microseconds: nextUs - previousUs),
          delay: delay,
          cancellationToken: cancellationToken,
        );
        previousUs = nextUs;
      }
      if (releaseWindowEffectiveUs > 0) {
        // Emit the constant-velocity release tail: `releaseSteps` moves over
        // `releaseWindowEffectiveUs` each advancing `releaseVelocity *
        // (window/steps)` along the ray, ending at `releaseTo`.
        final ray = releaseTo - start;
        final rayLength = ray.distance;
        final releaseDist =
            releaseVelocity! * (releaseWindowEffectiveUs / 1000000);
        final tailFrom = rayLength > 0
            ? releaseTo - (ray / rayLength * math.min(releaseDist, rayLength))
            : releaseTo;
        for (var step = 1; step <= releaseSteps; step += 1) {
          cancellationToken?.throwIfCancelled();
          final stepT = step / releaseSteps;
          final nextUs = totalUs + (releaseWindowEffectiveUs * stepT).round();
          final next = tailFrom + ((releaseTo - tailFrom) * stepT);
          _dispatchMove(
            pointer: pointer,
            geometry: geometry,
            previousPosition: previous,
            nextPosition: next,
            pointerDeviceKind: pointerDeviceKind,
            buttons: buttons,
            timeStamp: baseTime + holdDuration + Duration(microseconds: nextUs),
          );
          previous = next;
          active[pointer] = (
            position: previous,
            kind: pointerDeviceKind,
            device: device,
          );
          await _awaitDelay(
            Duration(microseconds: nextUs - previousUs),
            delay: delay,
            cancellationToken: cancellationToken,
          );
          previousUs = nextUs;
        }
      }

      _dispatchUp(
        pointer: pointer,
        geometry: geometry,
        position: releaseTo,
        pointerDeviceKind: pointerDeviceKind,
        timeStamp:
            baseTime +
            holdDuration +
            Duration(microseconds: totalUs + releaseWindowEffectiveUs),
      );
      active.remove(pointer);
    } catch (_) {
      _cancelActivePointers(
        active,
        geometry: geometry,
        timeStamp: _cancelTimeStamp(baseTime + holdDuration + duration),
      );
      rethrow;
    }
    await _awaitDelay(
      Duration.zero,
      delay: delay,
      cancellationToken: cancellationToken,
    );
  }

  List<Offset> _buildSlopAwareDragWaypoints(
    Offset start,
    Offset end, {
    required double touchSlopX,
    required double touchSlopY,
  }) {
    final offset = end - start;
    final separateX = offset.dx.abs() > touchSlopX && touchSlopX > 0;
    final separateY = offset.dy.abs() > touchSlopY && touchSlopY > 0;
    if (!separateX && !separateY) {
      return <Offset>[start, end];
    }

    final xSign = offset.dx.sign;
    final ySign = offset.dy.sign;
    final offsetX = offset.dx;
    final offsetY = offset.dy;
    final waypoints = <Offset>[start];

    if (offsetX == 0) {
      waypoints.add(start + Offset(0, touchSlopY * ySign));
      waypoints.add(end);
      return _normalizeWaypoints(waypoints);
    }
    if (offsetY == 0) {
      waypoints.add(start + Offset(touchSlopX * xSign, 0));
      waypoints.add(end);
      return _normalizeWaypoints(waypoints);
    }

    final offsetSlope = offsetY / offsetX;
    final inverseOffsetSlope = offsetX / offsetY;
    final slopSlope = touchSlopY / touchSlopX;
    final absoluteOffsetSlope = offsetSlope.abs();
    final signedSlopX = touchSlopX * xSign;
    final signedSlopY = touchSlopY * ySign;

    if (absoluteOffsetSlope != slopSlope) {
      if (absoluteOffsetSlope < slopSlope) {
        final diffY = offsetSlope.abs() * touchSlopX * ySign;
        waypoints.add(start + Offset(signedSlopX, diffY));
        if (offsetY.abs() > touchSlopY) {
          final diffY2 = signedSlopY - diffY;
          final diffX2 = inverseOffsetSlope * diffY2;
          waypoints.add(start + Offset(signedSlopX + diffX2, signedSlopY));
        }
      } else {
        final diffX = inverseOffsetSlope.abs() * touchSlopY * xSign;
        waypoints.add(start + Offset(diffX, signedSlopY));
        if (offsetX.abs() > touchSlopX) {
          final diffX2 = signedSlopX - diffX;
          final diffY2 = offsetSlope * diffX2;
          waypoints.add(start + Offset(signedSlopX, signedSlopY + diffY2));
        }
      }
    } else {
      waypoints.add(start + Offset(signedSlopX, signedSlopY));
    }
    waypoints.add(end);
    return _normalizeWaypoints(waypoints);
  }

  List<Offset> _normalizeWaypoints(List<Offset> waypoints) {
    final normalized = <Offset>[];
    for (final waypoint in waypoints) {
      if (normalized.isEmpty ||
          (normalized.last - waypoint).distanceSquared > 0.01) {
        normalized.add(waypoint);
      }
    }
    return normalized;
  }

  List<Offset> _samplePolyline(List<Offset> waypoints, int moveEventCount) {
    if (moveEventCount <= 0) {
      return <Offset>[waypoints.last];
    }
    final segmentLengths = <double>[];
    var totalLength = 0.0;
    for (var index = 0; index < waypoints.length - 1; index += 1) {
      final length = (waypoints[index + 1] - waypoints[index]).distance;
      segmentLengths.add(length);
      totalLength += length;
    }
    if (totalLength <= 0) {
      return List<Offset>.filled(
        moveEventCount,
        waypoints.last,
        growable: false,
      );
    }

    final sampled = <Offset>[];
    for (var step = 1; step <= moveEventCount; step += 1) {
      final targetDistance = totalLength * (step / moveEventCount);
      var traversed = 0.0;
      for (
        var segmentIndex = 0;
        segmentIndex < segmentLengths.length;
        segmentIndex += 1
      ) {
        final segmentLength = segmentLengths[segmentIndex];
        final nextTraversed = traversed + segmentLength;
        if (segmentIndex == segmentLengths.length - 1 ||
            targetDistance <= nextTraversed) {
          final localT = segmentLength == 0
              ? 1.0
              : ((targetDistance - traversed) / segmentLength).clamp(0.0, 1.0);
          sampled.add(
            Offset.lerp(
              waypoints[segmentIndex],
              waypoints[segmentIndex + 1],
              localT,
            )!,
          );
          break;
        }
        traversed = nextTraversed;
      }
    }
    return sampled;
  }

  int _resolvedMoveEventCount(
    Duration duration,
    int requestedCount, {
    required CockpitGestureProfile profile,
    double? sampleHz,
    Duration? frameInterval,
  }) {
    if (requestedCount > 0) {
      return requestedCount.clamp(1, 10000);
    }
    final hasExplicitSampling =
        (sampleHz != null && sampleHz > 0) ||
        (frameInterval != null && frameInterval > Duration.zero);
    final rawEstimate = switch ((sampleHz, frameInterval)) {
      (final hz?, _) when hz > 0 => duration.inMicroseconds / (1000000 / hz),
      (_, final interval?) when interval > Duration.zero =>
        duration.inMicroseconds / interval.inMicroseconds,
      _ =>
        duration.inMicroseconds /
            _defaultFrameIntervalFor(profile).inMicroseconds,
    };
    final estimated = rawEstimate.ceil();
    final minimum = hasExplicitSampling
        ? 1
        : switch (profile) {
            CockpitGestureProfile.fast => 6,
            CockpitGestureProfile.userLike => 10,
            CockpitGestureProfile.precise => 14,
          };
    final maximum = switch (profile) {
      CockpitGestureProfile.fast => 72,
      CockpitGestureProfile.userLike => 120,
      CockpitGestureProfile.precise => 180,
    };
    return math.max(minimum, math.min(maximum, estimated));
  }

  Duration _defaultFrameIntervalFor(CockpitGestureProfile profile) {
    return switch (profile) {
      CockpitGestureProfile.fast => const Duration(milliseconds: 22),
      CockpitGestureProfile.userLike => const Duration(milliseconds: 16),
      CockpitGestureProfile.precise => const Duration(milliseconds: 10),
    };
  }

  Offset _resolvePrimaryOrigin(
    CockpitGestureAction action,
    CockpitTargetGeometry geometry,
  ) {
    final explicitOrigin = action.origin;
    if (explicitOrigin != null) {
      return Offset(
        geometry.clampXToViewport(explicitOrigin.dx),
        geometry.clampYToViewport(explicitOrigin.dy),
      );
    }
    if (action.anchor == CockpitGestureAnchor.textHitTestable) {
      final textOrigin = _resolveTextHitTestableOrigin(action, geometry);
      if (textOrigin != null) {
        return textOrigin;
      }
    }
    final anchor = geometry.resolveAnchorPosition(action.anchor);
    return Offset(anchor.dx, anchor.dy);
  }

  Offset? _resolveTextHitTestableOrigin(
    CockpitGestureAction action,
    CockpitTargetGeometry geometry,
  ) {
    final diagnosticNode = action.target?.diagnosticNodeProvider?.call();
    final element = diagnosticNode is Element ? diagnosticNode : null;
    if (element == null || !element.mounted) {
      return null;
    }
    final renderObject = element.findRenderObject();
    if (renderObject is! RenderParagraph) {
      return null;
    }
    final plainText = renderObject.text.toPlainText();
    if (plainText.isEmpty) {
      return null;
    }
    final boxes = renderObject.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: plainText.length),
    );
    if (boxes.isEmpty) {
      return null;
    }
    final paragraphOrigin = renderObject.localToGlobal(Offset.zero);
    for (final box in boxes) {
      final globalCenter = box.toRect().center + paragraphOrigin;
      final clamped = Offset(
        geometry.clampXToViewport(globalCenter.dx),
        geometry.clampYToViewport(globalCenter.dy),
      );
      final hitTestResult = HitTestResult();
      GestureBinding.instance.hitTestInView(
        hitTestResult,
        clamped,
        geometry.viewId,
      );
      if (hitTestResult.path.any(
        (entry) => identical(entry.target, renderObject),
      )) {
        return clamped;
      }
    }
    return null;
  }

  CockpitTargetGeometry _resolveGeometry(CockpitGestureAction action) {
    final explicitGeometry = action.geometry;
    if (explicitGeometry != null) {
      return explicitGeometry;
    }

    final target = action.target;
    if (target != null) {
      final targetGeometry = CockpitTargetGeometryResolver.maybeFromTarget(
        target,
      );
      if (targetGeometry != null) {
        return targetGeometry;
      }
    }

    final viewportGeometry = _viewportGeometryProvider?.call();
    final origin = action.origin;
    if (viewportGeometry != null && origin != null) {
      return CockpitTargetGeometry.atPoint(
        x: origin.dx,
        y: origin.dy,
        viewportGeometry: viewportGeometry,
      );
    }
    if (viewportGeometry != null &&
        (action.type == CockpitGestureActionType.drag ||
            action.type == CockpitGestureActionType.fling ||
            action.type == CockpitGestureActionType.swipe ||
            action.type == CockpitGestureActionType.pinchZoom ||
            action.type == CockpitGestureActionType.rotate ||
            action.type == CockpitGestureActionType.panZoom ||
            action.type == CockpitGestureActionType.multiTouch ||
            action.type == CockpitGestureActionType.wheel)) {
      return viewportGeometry;
    }

    throw StateError(
      'Unable to resolve gesture geometry for ${action.type.name}.',
    );
  }

  int _allocatePointerId() {
    _hasDispatchedPointer = true;
    return _nextPointerId++;
  }

  Duration _gestureBaseTime() {
    if (!_hasTimeStamp) {
      _hasTimeStamp = true;
      return Duration.zero;
    }
    _lastTimeStamp += const Duration(milliseconds: 1);
    return _lastTimeStamp;
  }

  Duration _recordTimeStamp(Duration timeStamp) {
    if (timeStamp > _lastTimeStamp) {
      _lastTimeStamp = timeStamp;
    }
    _hasTimeStamp = true;
    return timeStamp;
  }

  Duration _cancelTimeStamp(Duration candidate) {
    return candidate >= _lastTimeStamp ? candidate : _lastTimeStamp;
  }

  Future<void> _awaitDelay(
    Duration duration, {
    CockpitGestureDelay? delay,
    CockpitExecutionCancellationToken? cancellationToken,
  }) {
    cancellationToken?.throwIfCancelled();
    final effectiveDelay = delay ?? _delay;
    if (cancellationToken == null) {
      return (effectiveDelay ?? _defaultDelay)(duration);
    }
    WidgetsBinding? binding;
    try {
      binding = WidgetsBinding.instance;
    } on Object {
      binding = null;
    }
    if (effectiveDelay == null &&
        (binding == null || !_isTestBinding(binding))) {
      return cancellationToken.delay(duration);
    }
    final completer = Completer<void>();
    late final void Function() removeListener;
    removeListener = cancellationToken.addListener(() {
      if (!completer.isCompleted) {
        completer.completeError(
          CockpitExecutionCancelledException(cancellationToken.reason),
        );
      }
    });
    Future<void>.sync(() => (effectiveDelay ?? _defaultDelay)(duration)).then(
      (_) {
        removeListener();
        if (!completer.isCompleted) {
          completer.complete();
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        removeListener();
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      },
    );
    return completer.future;
  }

  void _dispatchDown({
    required int pointer,
    required CockpitTargetGeometry geometry,
    required Offset position,
    required PointerDeviceKind pointerDeviceKind,
    required int buttons,
    required Duration timeStamp,
  }) {
    final clampedPosition = _clampToViewport(geometry, position);
    _handlePointerEvent(
      PointerDownEvent(
        timeStamp: _recordTimeStamp(timeStamp),
        pointer: pointer,
        device: _deviceForKind(pointerDeviceKind),
        kind: pointerDeviceKind,
        buttons: buttons,
        position: clampedPosition,
        viewId: geometry.viewId,
      ),
    );
  }

  void _dispatchMove({
    required int pointer,
    required CockpitTargetGeometry geometry,
    required Offset previousPosition,
    required Offset nextPosition,
    required PointerDeviceKind pointerDeviceKind,
    required int buttons,
    required Duration timeStamp,
  }) {
    final clampedPrevious = _clampToViewport(geometry, previousPosition);
    final clampedNext = _clampToViewport(geometry, nextPosition);
    _handlePointerEvent(
      PointerMoveEvent(
        timeStamp: _recordTimeStamp(timeStamp),
        pointer: pointer,
        device: _deviceForKind(pointerDeviceKind),
        kind: pointerDeviceKind,
        position: clampedNext,
        delta: clampedNext - clampedPrevious,
        buttons: buttons,
        viewId: geometry.viewId,
      ),
    );
  }

  void _dispatchUp({
    required int pointer,
    required CockpitTargetGeometry geometry,
    required Offset position,
    required PointerDeviceKind pointerDeviceKind,
    required Duration timeStamp,
  }) {
    final clampedPosition = _clampToViewport(geometry, position);
    _handlePointerEvent(
      PointerUpEvent(
        timeStamp: _recordTimeStamp(timeStamp),
        pointer: pointer,
        device: _deviceForKind(pointerDeviceKind),
        kind: pointerDeviceKind,
        position: clampedPosition,
        viewId: geometry.viewId,
      ),
    );
  }

  void _dispatchCancel({
    required int pointer,
    required CockpitTargetGeometry geometry,
    required Offset position,
    required PointerDeviceKind pointerDeviceKind,
    int? device,
    required Duration timeStamp,
  }) {
    final clampedPosition = _clampToViewport(geometry, position);
    _handlePointerEvent(
      PointerCancelEvent(
        timeStamp: _recordTimeStamp(timeStamp),
        pointer: pointer,
        device: device ?? _deviceForKind(pointerDeviceKind),
        kind: pointerDeviceKind,
        position: clampedPosition,
        viewId: geometry.viewId,
      ),
    );
  }

  int _deviceForKind(PointerDeviceKind kind) {
    // Keep synthetic devices separate from host input devices. Reusing device
    // id 1 can collide with the desktop mouse already tracked by MouseTracker,
    // which makes the first synthetic PointerAddedEvent violate its lifecycle
    // assertion. Pointer ids identify contacts; these stable device ids identify
    // Cockpit's own input streams.
    return switch (kind) {
      PointerDeviceKind.mouse => 0x434f01,
      PointerDeviceKind.touch => 0x434f02,
      PointerDeviceKind.stylus => 0x434f03,
      PointerDeviceKind.invertedStylus => 0x434f04,
      PointerDeviceKind.trackpad => 0x434f05,
      PointerDeviceKind.unknown => 0x434f06,
    };
  }

  void _dispatchPanZoomStart({
    required int pointer,
    required CockpitTargetGeometry geometry,
    required Offset position,
    required Duration timeStamp,
  }) {
    _handlePointerEvent(
      PointerPanZoomStartEvent(
        timeStamp: _recordTimeStamp(timeStamp),
        pointer: pointer,
        device: _deviceForKind(PointerDeviceKind.trackpad),
        position: _clampToViewport(geometry, position),
        viewId: geometry.viewId,
      ),
    );
  }

  void _dispatchPanZoomUpdate({
    required int pointer,
    required CockpitTargetGeometry geometry,
    required Offset position,
    required Offset pan,
    required Offset panDelta,
    required double scale,
    required double rotation,
    required Duration timeStamp,
  }) {
    _handlePointerEvent(
      PointerPanZoomUpdateEvent(
        timeStamp: _recordTimeStamp(timeStamp),
        pointer: pointer,
        device: _deviceForKind(PointerDeviceKind.trackpad),
        position: _clampToViewport(geometry, position),
        pan: pan,
        panDelta: panDelta,
        scale: scale,
        rotation: rotation,
        viewId: geometry.viewId,
      ),
    );
  }

  void _dispatchPanZoomEnd({
    required int pointer,
    required CockpitTargetGeometry geometry,
    required Offset position,
    required Duration timeStamp,
  }) {
    _handlePointerEvent(
      PointerPanZoomEndEvent(
        timeStamp: _recordTimeStamp(timeStamp),
        pointer: pointer,
        device: _deviceForKind(PointerDeviceKind.trackpad),
        position: _clampToViewport(geometry, position),
        viewId: geometry.viewId,
      ),
    );
  }

  /// Test bindings classify direct framework pointer events as device input
  /// and drop them unless propagation is enabled. Cockpit gestures are
  /// synthetic test/control input, so temporarily opt in when that optional
  /// test-binding switch is available without importing flutter_test into the
  /// production package.
  static void _handlePointerEvent(PointerEvent event) {
    final binding = WidgetsBinding.instance;
    final dynamic dynamicBinding = binding;
    var restoredPropagation = false;
    var previousPropagation = false;
    try {
      previousPropagation =
          dynamicBinding.shouldPropagateDevicePointerEvents as bool;
      if (!previousPropagation) {
        dynamicBinding.shouldPropagateDevicePointerEvents = true;
        restoredPropagation = true;
      }
    } on Object {
      // Normal application bindings do not expose the test-only switch.
    }
    try {
      GestureBinding.instance.handlePointerEvent(event);
    } finally {
      if (restoredPropagation) {
        try {
          dynamicBinding.shouldPropagateDevicePointerEvents =
              previousPropagation;
        } on Object {
          // The binding may have been torn down during an integration test.
        }
      }
    }
  }

  static Offset _clampToViewport(
    CockpitTargetGeometry geometry,
    Offset position,
  ) {
    return Offset(
      geometry.clampXToViewport(position.dx),
      geometry.clampYToViewport(position.dy),
    );
  }

  static Future<void> _defaultDelay([Duration? duration]) {
    final resolvedDuration = duration ?? Duration.zero;
    WidgetsBinding widgetsBinding;
    try {
      widgetsBinding = WidgetsBinding.instance;
    } on Object {
      return Future<void>.delayed(resolvedDuration);
    }
    if (_isTestBinding(widgetsBinding)) {
      final dynamic dynamicBinding = widgetsBinding;
      return dynamicBinding.pump(resolvedDuration) as Future<void>;
    }
    return Future<void>.delayed(resolvedDuration);
  }

  static bool _isTestBinding(WidgetsBinding widgetsBinding) {
    return widgetsBinding.runtimeType.toString().contains(
      'TestWidgetsFlutterBinding',
    );
  }
}
