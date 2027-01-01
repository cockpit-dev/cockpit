import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import '../../control/cockpit_command.dart';
import '../../control/cockpit_command_type.dart';
import '../../runtime/cockpit_ui_idle_waiter.dart';
import '../../runtime/cockpit_visual_frame_driver.dart';
import '../../runtime/flutter_cockpit.dart';
import 'cockpit_command_context.dart';

typedef CockpitRouteTargetsWaiter =
    Future<bool> Function(String? previousRouteName);
typedef CockpitUsesTestBindingProbe = bool Function();

const Duration _hiddenVisualFrameBudget = Duration(milliseconds: 640);
const Duration _minPreActionRepeatingFrameWait = Duration(milliseconds: 128);

final class CockpitPostActionSettleCoordinator {
  CockpitPostActionSettleCoordinator({
    required CockpitInAppCommandContext context,
    CockpitUsesTestBindingProbe? usesTestBinding,
    CockpitUiIdleStateProbe? isRouteTransitioning,
  }) : _context = context,
       _usesTestBinding = usesTestBinding ?? _defaultUsesTestBinding,
       _isRouteTransitioning =
           isRouteTransitioning ?? _defaultIsRouteTransitioning;

  final CockpitInAppCommandContext _context;
  final CockpitUsesTestBindingProbe _usesTestBinding;
  final CockpitUiIdleStateProbe _isRouteTransitioning;

  bool get isHiddenVisualSurface {
    if (!_supportsHiddenFrameDriving()) {
      return false;
    }
    try {
      final binding = WidgetsBinding.instance;
      return !_isTestBinding(binding) && !binding.framesEnabled;
    } on Object {
      return false;
    }
  }

  bool get isRouteTransitioning => _isRouteTransitioning();

  Future<void> settleBeforeObservation({
    Duration? timeout,
    bool mayAnimate = true,
  }) {
    return _settleScheduler(
      maxRepeatingFrameWait: _repeatingFrameWait(
        multiplier: 3,
        minimum: cockpitDefaultMinRepeatingFrameWait,
      ),
      timeout: timeout,
      mayAnimate: mayAnimate,
    );
  }

  bool _hasBusyIdleContributor() =>
      _context.extensionRegistry?.collectBusyReasons().isNotEmpty ?? false;

  Future<void> bestEffortWaitForUiIdle({
    required bool includeNetworkIdle,
  }) async {
    await waitForCockpitUiIdle(
      quietWindow: _context.interactionPolicy.uiIdleQuietWindow,
      timeout: _context.interactionPolicy.uiIdleTimeout,
      waitTick: _context.waitTickHandler,
      waitForNetworkIdle: _context.waitForNetworkIdleHandler,
      ensureVisualFrame: ensureVisualFrame,
      isRouteTransitioning: _isRouteTransitioning,
      isBusy: _hasBusyIdleContributor,
      maxRepeatingFrameWait: _repeatingFrameWait(
        multiplier: 3,
        minimum: cockpitDefaultMinRepeatingFrameWait,
      ),
      includeNetworkIdle: includeNetworkIdle,
    );
  }

  Future<void> prepareForAction(
    CockpitCommand command, {
    required CockpitCommandType commandType,
  }) async {
    await _context.postActionSettler();
    await _settleScheduler(
      maxRepeatingFrameWait: _repeatingFrameWait(
        multiplier: 1,
        minimum: _minPreActionRepeatingFrameWait,
      ),
    );
    await _waitForPreActionContinuity(command, commandType: commandType);
  }

  Future<void> _settleScheduler({
    required Duration maxRepeatingFrameWait,
    Duration? timeout,
    bool mayAnimate = false,
  }) async {
    final effectiveTimeout = timeout == null
        ? _context.interactionPolicy.uiIdleTimeout
        : _minDuration(timeout, _context.interactionPolicy.uiIdleTimeout);
    await waitForCockpitUiIdle(
      quietWindow: _context.interactionPolicy.uiIdleQuietWindow,
      timeout: effectiveTimeout,
      waitTick: _context.waitTickHandler,
      ensureVisualFrame: () => ensureVisualFrame(mayAnimate: mayAnimate),
      isRouteTransitioning: _isRouteTransitioning,
      isBusy: _hasBusyIdleContributor,
      isCancelled: () => _context.cancellationToken?.isCancelled ?? false,
      maxRepeatingFrameWait: _minDuration(
        maxRepeatingFrameWait,
        effectiveTimeout,
      ),
      includeNetworkIdle: false,
    );
  }

  Duration _repeatingFrameWait({
    required int multiplier,
    required Duration minimum,
  }) {
    return cockpitRepeatingFrameWait(
      quietWindow: _context.interactionPolicy.uiIdleQuietWindow,
      timeout: _context.interactionPolicy.uiIdleTimeout,
      multiplier: multiplier,
      minimum: minimum,
    );
  }

  Future<void> stabilizeAfterAction(
    String? previousRouteName, {
    required CockpitCommandType? commandType,
    required CockpitRouteTargetsWaiter waitForRouteTargets,
  }) async {
    await driveHiddenVisualFrames(commandType);
    await _context.postActionSettler();
    await _waitForGestureCommit(commandType);
    final routeChanged = await waitForRouteTargets(previousRouteName);
    await settleBeforeObservation();
    await _waitForVisualContinuity(
      commandType: commandType,
      routeChanged: routeChanged,
    );
  }

  Future<void> _waitForGestureCommit(CockpitCommandType? commandType) async {
    if (commandType != CockpitCommandType.tap &&
        commandType != CockpitCommandType.doubleTap &&
        commandType != CockpitCommandType.longPress) {
      return;
    }
    WidgetsBinding widgetsBinding;
    try {
      widgetsBinding = WidgetsBinding.instance;
    } on Object {
      return;
    }
    if (_isTestBinding(widgetsBinding)) {
      return;
    }
    if (isHiddenVisualSurface) {
      return;
    }
    final commitDelay = switch (commandType) {
      CockpitCommandType.longPress => const Duration(milliseconds: 32),
      CockpitCommandType.tap || CockpitCommandType.doubleTap =>
        kDoubleTapTimeout + const Duration(milliseconds: 32),
      _ => Duration.zero,
    };
    if (commitDelay > Duration.zero) {
      final cancellationToken = _context.cancellationToken;
      if (cancellationToken != null) {
        await cancellationToken.delay(commitDelay);
      } else {
        await Future<void>.delayed(commitDelay);
      }
    }
  }

  Future<void> _waitForVisualContinuity({
    required CockpitCommandType? commandType,
    required bool routeChanged,
  }) async {
    if (_usesTestBinding() && !_context.hasCustomWaitTickHandler) {
      return;
    }
    if (isHiddenVisualSurface) {
      return;
    }
    final delay = _visualContinuityDelay(
      commandType: commandType,
      routeChanged: routeChanged,
    );
    if (delay <= Duration.zero) {
      return;
    }
    await _context.waitTickHandler(delay);
  }

  Future<void> _waitForPreActionContinuity(
    CockpitCommand command, {
    required CockpitCommandType commandType,
  }) async {
    if (_usesTestBinding() && !_context.hasCustomWaitTickHandler) {
      return;
    }
    if (isHiddenVisualSurface) {
      return;
    }
    final delay = _preActionVisualDelay(command, commandType: commandType);
    if (delay <= Duration.zero) {
      return;
    }
    await _context.waitTickHandler(delay);
  }

  Duration _preActionVisualDelay(
    CockpitCommand command, {
    required CockpitCommandType commandType,
  }) {
    if (!_isVisualMutation(commandType)) {
      return Duration.zero;
    }
    return _durationFromOptionalPositiveInt(
      command,
      key: 'preActionVisualDelayMs',
      fallback: _context.isRecordingActive()
          ? _maxDuration(
              _context.interactionPolicy.preActionVisualDelay,
              _context.interactionPolicy.recordingPreActionVisualDelay,
            )
          : _context.interactionPolicy.preActionVisualDelay,
    );
  }

  Duration _visualContinuityDelay({
    required CockpitCommandType? commandType,
    required bool routeChanged,
  }) {
    if (!_isVisualMutation(commandType) && !routeChanged) {
      return Duration.zero;
    }
    if (_context.isRecordingActive()) {
      return routeChanged
          ? _maxDuration(
              _context.interactionPolicy.routeTransitionVisualDelay,
              _context.interactionPolicy.recordingActionVisualDelay,
            )
          : _context.interactionPolicy.recordingActionVisualDelay;
    }
    return routeChanged
        ? _context.interactionPolicy.routeTransitionVisualDelay
        : _context.interactionPolicy.actionVisualDelay;
  }

  Future<void> driveHiddenVisualFrames(CockpitCommandType? commandType) async {
    if (!_isVisualMutation(commandType)) return;
    await ensureVisualFrame(mayAnimate: _mayStartVisualTransition(commandType));
  }

  Future<bool> ensureVisualFrame({bool mayAnimate = false}) {
    final budget = _minDuration(
      _hiddenVisualFrameBudget,
      _context.interactionPolicy.actionCommitTimeout,
    );
    return ensureCockpitVisualFrame(
      platform: _context.platform,
      mayAnimate: mayAnimate,
      budget: budget,
    );
  }

  bool _mayStartVisualTransition(CockpitCommandType? commandType) {
    return switch (commandType) {
      CockpitCommandType.tap ||
      CockpitCommandType.hover ||
      CockpitCommandType.doubleTap ||
      CockpitCommandType.longPress ||
      CockpitCommandType.drag ||
      CockpitCommandType.fling ||
      CockpitCommandType.swipe ||
      CockpitCommandType.pinchZoom ||
      CockpitCommandType.rotate ||
      CockpitCommandType.panZoom ||
      CockpitCommandType.multiTouch ||
      CockpitCommandType.wheel ||
      CockpitCommandType.scrollUntilVisible ||
      CockpitCommandType.showOnScreen ||
      CockpitCommandType.increase ||
      CockpitCommandType.decrease ||
      CockpitCommandType.dismiss ||
      CockpitCommandType.back ||
      CockpitCommandType.navigate ||
      CockpitCommandType.openDeepLink => true,
      _ => false,
    };
  }

  bool _supportsHiddenFrameDriving() =>
      cockpitSupportsSyntheticVisualFrames(_context.platform);

  bool _isVisualMutation(CockpitCommandType? commandType) {
    return switch (commandType) {
      CockpitCommandType.tap ||
      CockpitCommandType.hover ||
      CockpitCommandType.focusTextInput ||
      CockpitCommandType.setTextEditingValue ||
      CockpitCommandType.sendTextInputAction ||
      CockpitCommandType.doubleTap ||
      CockpitCommandType.longPress ||
      CockpitCommandType.drag ||
      CockpitCommandType.fling ||
      CockpitCommandType.swipe ||
      CockpitCommandType.pinchZoom ||
      CockpitCommandType.rotate ||
      CockpitCommandType.panZoom ||
      CockpitCommandType.multiTouch ||
      CockpitCommandType.wheel ||
      CockpitCommandType.scrollUntilVisible ||
      CockpitCommandType.enterText ||
      CockpitCommandType.sendKeyEvent ||
      CockpitCommandType.sendKeyDownEvent ||
      CockpitCommandType.sendKeyUpEvent ||
      CockpitCommandType.showOnScreen ||
      CockpitCommandType.increase ||
      CockpitCommandType.decrease ||
      CockpitCommandType.dismiss ||
      CockpitCommandType.back ||
      CockpitCommandType.navigate ||
      CockpitCommandType.openDeepLink => true,
      _ => false,
    };
  }

  Duration _durationFromOptionalPositiveInt(
    CockpitCommand command, {
    required String key,
    required Duration fallback,
  }) {
    final value = command.parameters[key];
    final durationMs = switch (value) {
      int() => value,
      num() => value.toInt(),
      _ => null,
    };
    if (durationMs == null) {
      return fallback;
    }
    if (durationMs <= 0) {
      throw ArgumentError('$key must be positive.');
    }
    return Duration(milliseconds: durationMs);
  }

  Duration _maxDuration(Duration left, Duration right) {
    return left >= right ? left : right;
  }

  Duration _minDuration(Duration left, Duration right) {
    return left <= right ? left : right;
  }

  static bool _defaultIsRouteTransitioning() {
    return FlutterCockpit.isInitialized &&
        FlutterCockpit.binding.isRouteTransitioning;
  }

  static bool _defaultUsesTestBinding() {
    try {
      return _isTestBinding(WidgetsBinding.instance);
    } on Object {
      return false;
    }
  }

  static bool _isTestBinding(WidgetsBinding widgetsBinding) {
    return widgetsBinding.runtimeType.toString().contains(
      'TestWidgetsFlutterBinding',
    );
  }
}
