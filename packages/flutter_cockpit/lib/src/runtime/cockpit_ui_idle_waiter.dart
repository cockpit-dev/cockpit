import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

typedef CockpitUiIdleTickHandler = Future<void> Function(Duration duration);
typedef CockpitUiIdleNetworkWaiter =
    Future<bool> Function({
      required Duration quietWindow,
      required Duration timeout,
    });
typedef CockpitUiIdleVisualFrameEnsurer = Future<bool> Function();
typedef CockpitUiIdleStateProbe = bool Function();
typedef CockpitUiIdleClock = DateTime Function();
typedef CockpitUiIdleScheduledFrameWaiter = Future<void> Function();

const Duration cockpitDefaultMinRepeatingFrameWait = Duration(
  milliseconds: 288,
);

/// Computes a bounded wait budget for steadily repeating frames (such as
/// spinners or blinking cursors) when neither a route transition nor a busy
/// contributor is active.
Duration cockpitRepeatingFrameWait({
  required Duration quietWindow,
  required Duration timeout,
  int multiplier = 3,
  Duration minimum = cockpitDefaultMinRepeatingFrameWait,
}) {
  final scaled = quietWindow * multiplier;
  final candidate = scaled >= minimum ? scaled : minimum;
  return candidate <= timeout ? candidate : timeout;
}

Future<bool> waitForCockpitUiIdle({
  required Duration quietWindow,
  required Duration timeout,
  required CockpitUiIdleTickHandler waitTick,
  CockpitUiIdleNetworkWaiter? waitForNetworkIdle,
  CockpitUiIdleVisualFrameEnsurer? ensureVisualFrame,
  CockpitUiIdleStateProbe? isRouteTransitioning,
  CockpitUiIdleStateProbe? isBusy,
  CockpitUiIdleStateProbe? isCancelled,
  Duration? maxRepeatingFrameWait,
  bool includeNetworkIdle = true,
}) async {
  final deadline = DateTime.now().add(timeout);

  final schedulerSettled = await _waitForSchedulerQuiet(
    deadline: deadline,
    quietWindow: quietWindow,
    waitTick: waitTick,
    ensureVisualFrame: ensureVisualFrame,
    isRouteTransitioning: isRouteTransitioning,
    isBusy: isBusy,
    isCancelled: isCancelled,
    maxRepeatingFrameWait: maxRepeatingFrameWait,
  );
  if (!schedulerSettled) {
    return false;
  }

  if (!includeNetworkIdle || waitForNetworkIdle == null) {
    return true;
  }

  if (isCancelled?.call() ?? false) {
    return false;
  }
  final remainingBeforeNetwork = deadline.difference(DateTime.now());
  if (remainingBeforeNetwork <= Duration.zero) {
    return false;
  }

  final networkSettled = await waitForNetworkIdle(
    quietWindow: quietWindow,
    timeout: remainingBeforeNetwork,
  );
  if (!networkSettled) {
    return false;
  }

  return _waitForSchedulerQuiet(
    deadline: deadline,
    quietWindow: quietWindow,
    waitTick: waitTick,
    ensureVisualFrame: ensureVisualFrame,
    isRouteTransitioning: isRouteTransitioning,
    isBusy: isBusy,
    isCancelled: isCancelled,
    maxRepeatingFrameWait: maxRepeatingFrameWait,
  );
}

Future<bool> _waitForSchedulerQuiet({
  required DateTime deadline,
  required Duration quietWindow,
  required CockpitUiIdleTickHandler waitTick,
  required CockpitUiIdleVisualFrameEnsurer? ensureVisualFrame,
  required CockpitUiIdleStateProbe? isRouteTransitioning,
  required CockpitUiIdleStateProbe? isBusy,
  required CockpitUiIdleStateProbe? isCancelled,
  required Duration? maxRepeatingFrameWait,
}) async {
  SchedulerBinding schedulerBinding;
  WidgetsBinding widgetsBinding;
  try {
    schedulerBinding = SchedulerBinding.instance;
    widgetsBinding = WidgetsBinding.instance;
  } on Object {
    return true;
  }

  if (_isTestBinding(widgetsBinding)) {
    if (isBusy == null) {
      return !(isCancelled?.call() ?? false);
    }
    while (DateTime.now().isBefore(deadline)) {
      if (isCancelled?.call() ?? false) {
        return false;
      }
      if (!isBusy()) {
        return true;
      }
      await waitTick(const Duration(milliseconds: 16));
    }
    return !(isCancelled?.call() ?? false) && !isBusy();
  }

  return waitForCockpitSchedulerQuiet(
    deadline: deadline,
    quietWindow: quietWindow,
    waitTick: waitTick,
    isIdle: () =>
        schedulerBinding.schedulerPhase == SchedulerPhase.idle &&
        !schedulerBinding.hasScheduledFrame,
    ensureVisualFrame: ensureVisualFrame,
    waitForScheduledFrame: () =>
        _awaitFrameIfScheduled(schedulerBinding, widgetsBinding),
    isRouteTransitioning: isRouteTransitioning,
    isBusy: isBusy,
    isCancelled: isCancelled,
    maxRepeatingFrameWait: maxRepeatingFrameWait,
  );
}

Future<bool> waitForCockpitSchedulerQuiet({
  required DateTime deadline,
  required Duration quietWindow,
  required CockpitUiIdleTickHandler waitTick,
  required CockpitUiIdleStateProbe isIdle,
  CockpitUiIdleVisualFrameEnsurer? ensureVisualFrame,
  CockpitUiIdleScheduledFrameWaiter? waitForScheduledFrame,
  CockpitUiIdleStateProbe? isRouteTransitioning,
  CockpitUiIdleStateProbe? isBusy,
  CockpitUiIdleStateProbe? isCancelled,
  Duration? maxRepeatingFrameWait,
  CockpitUiIdleClock clock = DateTime.now,
}) async {
  DateTime? quietSince;
  DateTime? firstNonIdleAt;
  var nonIdleSamples = 0;
  while (clock().isBefore(deadline)) {
    if (isCancelled?.call() ?? false) {
      return false;
    }
    await Future<void>.microtask(() {});
    if (isCancelled?.call() ?? false) {
      return false;
    }
    final blocked =
        (isRouteTransitioning?.call() ?? false) || (isBusy?.call() ?? false);
    if (!blocked && isIdle()) {
      quietSince ??= clock();
      if (clock().difference(quietSince) >= quietWindow) {
        await ensureVisualFrame?.call();
        if (isCancelled?.call() ?? false) {
          return false;
        }
        await Future<void>.microtask(() {});
        if (isCancelled?.call() ?? false) {
          return false;
        }
        final stillBlocked =
            (isRouteTransitioning?.call() ?? false) ||
            (isBusy?.call() ?? false);
        if (!stillBlocked && isIdle()) return true;
        quietSince = null;
      }
    } else {
      quietSince = null;
      if (blocked) {
        firstNonIdleAt = null;
        nonIdleSamples = 0;
      } else if (maxRepeatingFrameWait != null) {
        final now = clock();
        firstNonIdleAt ??= now;
        nonIdleSamples += 1;
        // Stop waiting early when frames repeat steadily without an active
        // route transition or business busy contributor (e.g. a spinner or
        // blinking cursor).
        if (nonIdleSamples >= 2 &&
            now.difference(firstNonIdleAt) >= maxRepeatingFrameWait) {
          return true;
        }
      }
      final ensured = await ensureVisualFrame?.call() ?? false;
      if (!ensured) {
        await waitForScheduledFrame?.call();
      }
    }
    if (isCancelled?.call() ?? false) {
      return false;
    }
    await waitTick(const Duration(milliseconds: 16));
  }
  return false;
}

Future<void> _awaitFrameIfScheduled(
  SchedulerBinding schedulerBinding,
  WidgetsBinding widgetsBinding,
) async {
  if (!schedulerBinding.hasScheduledFrame) {
    return;
  }
  try {
    await widgetsBinding.endOfFrame.timeout(const Duration(milliseconds: 50));
  } on TimeoutException {
    return;
  }
}

bool _isTestBinding(WidgetsBinding widgetsBinding) {
  return widgetsBinding.runtimeType.toString().contains(
    'TestWidgetsFlutterBinding',
  );
}

/// Pumps a Flutter test binding until its frame queue settles, bounded by
/// [timeout]. Returns whether the queue settled.
///
/// A test binding renders only frames somebody pumps, and
/// [waitForCockpitUiIdle] intentionally skips its scheduler-quiet sampling
/// there because the test clock governs. App-side flows that settle through
/// production idle waits (for example interaction-recorder replay) still
/// need navigation and animation transitions to render between their steps,
/// so they call this first. Bindings expose no `pumpAndSettle` (that lives
/// on `WidgetTester`), so this drives `binding.pump` in a loop the same way
/// the tester does. Production bindings have nothing to pump and complete
/// immediately with `true`.
Future<bool> settleCockpitTestBindingFrames({
  Duration timeout = const Duration(seconds: 10),
}) async {
  WidgetsBinding widgetsBinding;
  try {
    widgetsBinding = WidgetsBinding.instance;
  } on Object {
    return true;
  }
  if (!_isTestBinding(widgetsBinding)) {
    return true;
  }
  final dynamic dynamicBinding = widgetsBinding;
  final stopwatch = Stopwatch()..start();
  try {
    do {
      if (stopwatch.elapsed > timeout) {
        return false;
      }
      await dynamicBinding.pump(const Duration(milliseconds: 100));
    } while (SchedulerBinding.instance.hasScheduledFrame);
    return true;
  } on Object {
    return false;
  }
}
