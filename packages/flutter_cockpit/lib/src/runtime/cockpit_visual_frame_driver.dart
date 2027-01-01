import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

const Duration _frameInterval = Duration(milliseconds: 16);
const Duration _syntheticTimeStampLag = Duration(milliseconds: 120);
const Duration _maxAnimateDuration = Duration(milliseconds: 480);
const Duration _defaultBudget = Duration(milliseconds: 800);
const Duration _defaultStallTimeout = Duration(milliseconds: 150);

Future<bool>? _visualFrameFlight;
bool _visualFrameFlightMayAnimate = false;
bool _visualFrameFlightForced = false;
final Expando<_SyntheticFrameClock> _frameClocks =
    Expando<_SyntheticFrameClock>('cockpitSyntheticFrameClock');

final class _SyntheticFrameClock {
  Duration? lastSyntheticTimeStamp;
  Duration? lastObservedRealSystemTimeStamp;
  Duration? realAnchorSystemTimeStamp;
  Stopwatch? realAnchorStopwatch;

  Duration? get estimatedRealTimeStamp {
    final anchor = realAnchorSystemTimeStamp;
    final watch = realAnchorStopwatch;
    if (anchor == null || watch == null) {
      return null;
    }
    return anchor + watch.elapsed;
  }

  /// Conservative synthetic timestamp trailing wall-clock engine time by
  /// [_syntheticTimeStampLag] so queued CVDisplayLink/vsync frames cannot
  /// precede a synthetic frame and trigger negative AnimationController elapsed time.
  Duration? get laggedEstimatedRealTimeStamp {
    final estimated = estimatedRealTimeStamp;
    if (estimated == null) {
      return null;
    }
    final lagged = estimated - _syntheticTimeStampLag;
    return lagged < Duration.zero ? Duration.zero : lagged;
  }

  void observeRealFrame(Duration systemTimeStamp, {Stopwatch? elapsedSince}) {
    final lastObserved = lastObservedRealSystemTimeStamp;
    final lastSynthetic = lastSyntheticTimeStamp;
    final isFreshReal =
        lastObserved == null ||
        (systemTimeStamp != lastObserved &&
            systemTimeStamp != lastSynthetic &&
            systemTimeStamp > (lastSynthetic ?? Duration.zero));
    if (!isFreshReal) {
      return;
    }
    lastObservedRealSystemTimeStamp = systemTimeStamp;
    realAnchorSystemTimeStamp = systemTimeStamp;
    realAnchorStopwatch = elapsedSince ?? (Stopwatch()..start());
  }
}

_SyntheticFrameClock _clockFor(WidgetsBinding binding) =>
    _frameClocks[binding] ??= _SyntheticFrameClock();

bool cockpitSupportsSyntheticVisualFrames(String platform) {
  return switch (platform.trim().toLowerCase()) {
    'macos' || 'windows' || 'linux' || 'web' => true,
    _ => false,
  };
}

/// Commits pending Flutter work when a desktop or web engine has stopped
/// delivering vsync because its surface is hidden, occluded, or backgrounded.
///
/// A normally delivered frame always wins. Synthetic frames are considered
/// only after a pending frame misses [stallTimeout], or when Flutter has
/// explicitly disabled frames. Mobile platforms and test bindings are never
/// driven this way.
Future<bool> ensureCockpitVisualFrame({
  required String platform,
  bool mayAnimate = false,
  bool force = false,
  Duration budget = _defaultBudget,
  Duration stallTimeout = _defaultStallTimeout,
}) async {
  final active = _visualFrameFlight;
  if (active != null) {
    final activeMayAnimate = _visualFrameFlightMayAnimate;
    final activeForced = _visualFrameFlightForced;
    final result = await active;
    if ((!mayAnimate || activeMayAnimate) && (!force || activeForced)) {
      return result;
    }
    return ensureCockpitVisualFrame(
      platform: platform,
      mayAnimate: mayAnimate,
      force: force,
      budget: budget,
      stallTimeout: stallTimeout,
    );
  }

  final future = Future<bool>.microtask(
    () => _ensureCockpitVisualFrame(
      platform: platform,
      mayAnimate: mayAnimate,
      force: force,
      budget: budget,
      stallTimeout: stallTimeout,
    ),
  );
  _visualFrameFlight = future;
  _visualFrameFlightMayAnimate = mayAnimate;
  _visualFrameFlightForced = force;
  try {
    return await future;
  } finally {
    if (identical(_visualFrameFlight, future)) {
      _visualFrameFlight = null;
      _visualFrameFlightMayAnimate = false;
      _visualFrameFlightForced = false;
    }
  }
}

Future<bool> _ensureCockpitVisualFrame({
  required String platform,
  required bool mayAnimate,
  required bool force,
  required Duration budget,
  required Duration stallTimeout,
}) async {
  if (!cockpitSupportsSyntheticVisualFrames(platform)) return false;

  WidgetsBinding binding;
  try {
    binding = WidgetsBinding.instance;
  } on Object {
    return false;
  }
  if (_isTestBinding(binding)) return false;

  final clock = _clockFor(binding);
  if (binding.framesEnabled) {
    final preWaitTs = binding.currentSystemFrameTimeStamp;
    final waitWatch = Stopwatch()..start();
    var pending =
        binding.hasScheduledFrame ||
        binding.schedulerPhase != SchedulerPhase.idle;
    if (!pending && force && binding.schedulerPhase == SchedulerPhase.idle) {
      binding.scheduleFrame();
      pending = true;
    }
    if (pending) {
      try {
        await binding.endOfFrame.timeout(stallTimeout);
        clock.observeRealFrame(binding.currentSystemFrameTimeStamp);
        return true;
      } on TimeoutException {
        // A hidden or occluded engine can retain a scheduled frame
        // indefinitely. Anchor to preWaitTs + waitWatch so synthetic
        // timestamps never exceed real monotonic engine time.
        clock.observeRealFrame(preWaitTs, elapsedSince: waitWatch);
      }
    } else if (!force) {
      return false;
    }
  }

  if (binding.schedulerPhase != SchedulerPhase.idle) return false;
  return _driveSyntheticFrames(
    binding,
    clock: clock,
    mayAnimate: mayAnimate,
    budget: budget,
  );
}

Future<bool> _driveSyntheticFrames(
  WidgetsBinding binding, {
  required _SyntheticFrameClock clock,
  required bool mayAnimate,
  required Duration budget,
}) async {
  if (budget <= Duration.zero) return false;
  clock.observeRealFrame(binding.currentSystemFrameTimeStamp);

  if (!mayAnimate) {
    final systemTs = binding.currentSystemFrameTimeStamp;
    final lastSynthetic = clock.lastSyntheticTimeStamp;
    // Never advance past the engine's last delivered frame timestamp (and
    // never step backward below an earlier synthetic frame timestamp) so a
    // queued real vsync frame cannot precede this synthetic commit.
    final commitTs = lastSynthetic != null && lastSynthetic > systemTs
        ? lastSynthetic
        : systemTs;
    binding.handleBeginFrame(commitTs);
    await Future<void>.microtask(() {});
    if (binding.schedulerPhase == SchedulerPhase.midFrameMicrotasks) {
      binding.handleDrawFrame();
    }
    await Future<void>.microtask(() {});
    return true;
  }

  final maxDriveDuration = _maxAnimateDuration <= budget
      ? _maxAnimateDuration
      : budget;
  final driveWatch = Stopwatch()..start();
  var driven = 0;

  while (driven == 0 || driveWatch.elapsed < maxDriveDuration) {
    if (binding.schedulerPhase != SchedulerPhase.idle) break;
    final systemTs = binding.currentSystemFrameTimeStamp;
    clock.observeRealFrame(systemTs);
    final lastSynthetic = clock.lastSyntheticTimeStamp;
    final floorTs = lastSynthetic != null && lastSynthetic > systemTs
        ? lastSynthetic
        : systemTs;
    var candidateTs = clock.laggedEstimatedRealTimeStamp!;
    if (driven == 0 && (lastSynthetic == null || systemTs > lastSynthetic)) {
      if (candidateTs < floorTs) {
        candidateTs = floorTs;
      }
    } else if (lastSynthetic != null && candidateTs <= lastSynthetic) {
      final delta = lastSynthetic - candidateTs;
      final waitDuration = delta < _frameInterval
          ? delta + const Duration(milliseconds: 1)
          : _frameInterval;
      await Future<void>.delayed(waitDuration);
      if (binding.schedulerPhase != SchedulerPhase.idle) break;
      clock.observeRealFrame(binding.currentSystemFrameTimeStamp);
      candidateTs = clock.laggedEstimatedRealTimeStamp!;
      if (candidateTs <= lastSynthetic) {
        continue;
      }
    } else if (candidateTs < floorTs) {
      candidateTs = floorTs;
    }

    clock.lastSyntheticTimeStamp = candidateTs;
    binding.handleBeginFrame(candidateTs);
    await Future<void>.microtask(() {});
    if (binding.schedulerPhase == SchedulerPhase.midFrameMicrotasks) {
      binding.handleDrawFrame();
    }
    await Future<void>.microtask(() {});
    driven += 1;

    if (!mayAnimate) break;
    if (!binding.hasScheduledFrame &&
        binding.schedulerPhase == SchedulerPhase.idle) {
      break;
    }
    if (driveWatch.elapsed >= maxDriveDuration) break;

    if (binding.framesEnabled && binding.hasScheduledFrame) {
      try {
        await binding.endOfFrame.timeout(_frameInterval);
        clock.observeRealFrame(binding.currentSystemFrameTimeStamp);
        return true;
      } on TimeoutException {
        // Still stalled; continue driving paced by real wall-clock time.
      }
    } else {
      await Future<void>.delayed(_frameInterval);
    }
  }
  return driven > 0;
}

bool _isTestBinding(WidgetsBinding binding) {
  return binding.runtimeType.toString().contains('TestWidgetsFlutterBinding');
}
