import 'dart:async';

abstract interface class CockpitCancellable {
  void cancel();
}

abstract interface class CockpitMonotonicClock {
  Duration get elapsed;
  DateTime get utcNow;
  Future<void> delay(Duration duration);
  CockpitCancellable schedule(Duration duration, void Function() callback);
}

final class CockpitSystemMonotonicClock implements CockpitMonotonicClock {
  CockpitSystemMonotonicClock() : _stopwatch = Stopwatch()..start();

  final Stopwatch _stopwatch;

  @override
  Duration get elapsed => _stopwatch.elapsed;

  @override
  DateTime get utcNow => DateTime.now().toUtc();

  @override
  Future<void> delay(Duration duration) => Future<void>.delayed(duration);

  @override
  CockpitCancellable schedule(Duration duration, void Function() callback) =>
      _SystemCockpitTimer(Timer(duration, callback));
}

final class _SystemCockpitTimer implements CockpitCancellable {
  const _SystemCockpitTimer(this._timer);

  final Timer _timer;

  @override
  void cancel() => _timer.cancel();
}

final class CockpitMonotonicDeadline {
  CockpitMonotonicDeadline.after(CockpitMonotonicClock clock, Duration budget)
    : _clock = clock,
      _expiresAt = clock.elapsed + budget {
    if (budget <= Duration.zero) {
      throw ArgumentError.value(budget, 'budget', 'Must be positive.');
    }
  }

  final CockpitMonotonicClock _clock;
  final Duration _expiresAt;

  Duration get remaining {
    final value = _expiresAt - _clock.elapsed;
    return value.isNegative ? Duration.zero : value;
  }

  bool get isExpired => remaining == Duration.zero;

  Duration clamp(Duration requested) {
    final available = remaining;
    return requested < available ? requested : available;
  }
}

final class CockpitDeadlineExceeded implements Exception {
  const CockpitDeadlineExceeded();
}

Future<T> cockpitRaceDeadline<T>({
  required Future<T> operation,
  required CockpitMonotonicClock clock,
  required CockpitMonotonicDeadline deadline,
}) {
  final remaining = deadline.remaining;
  if (remaining == Duration.zero) {
    return Future<T>.error(const CockpitDeadlineExceeded());
  }
  final completer = Completer<T>.sync();
  final timer = clock.schedule(remaining, () {
    scheduleMicrotask(() {
      if (!completer.isCompleted) {
        completer.completeError(const CockpitDeadlineExceeded());
      }
    });
  });
  operation.then<void>(
    (value) {
      timer.cancel();
      if (!completer.isCompleted) {
        completer.complete(value);
      }
    },
    onError: (Object error, StackTrace stackTrace) {
      timer.cancel();
      if (!completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
    },
  );
  return completer.future;
}
