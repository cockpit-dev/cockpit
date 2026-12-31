import 'dart:async';

import 'package:cockpit/src/infrastructure/cockpit_monotonic_clock.dart';
import 'package:test/test.dart';

void main() {
  test('deadline race absorbs a losing operation error', () async {
    final clock = _ControlledClock();
    final operation = Completer<int>();
    final raced = cockpitRaceDeadline<int>(
      operation: operation.future,
      clock: clock,
      deadline: CockpitMonotonicDeadline.after(
        clock,
        const Duration(seconds: 1),
      ),
    );

    clock.advance(const Duration(seconds: 1));
    await expectLater(raced, throwsA(isA<CockpitDeadlineExceeded>()));

    operation.completeError(StateError('late operation failure'));
    await Future<void>.delayed(Duration.zero);
  });

  test('deadline race preserves an operation error that wins', () async {
    final clock = _ControlledClock();
    final operation = Completer<int>();
    final raced = cockpitRaceDeadline<int>(
      operation: operation.future,
      clock: clock,
      deadline: CockpitMonotonicDeadline.after(
        clock,
        const Duration(seconds: 1),
      ),
    );

    operation.completeError(ArgumentError('primary failure'));

    await expectLater(
      raced,
      throwsA(
        isA<ArgumentError>().having(
          (error) => error.message,
          'message',
          'primary failure',
        ),
      ),
    );
    expect(clock.activeTimers, 0);
  });

  test(
    'deadline race cancels pending timer immediately when operation wins',
    () async {
      final clock = _ControlledClock();
      final result = await cockpitRaceDeadline<String>(
        operation: Future<String>.value('done'),
        clock: clock,
        deadline: CockpitMonotonicDeadline.after(
          clock,
          const Duration(hours: 1),
        ),
      );

      expect(result, 'done');
      expect(clock.activeTimers, 0);
    },
  );

  test(
    'system monotonic clock cancels underlying dart Timer when operation wins',
    () async {
      final created = <Timer>[];
      await runZoned(
        () async {
          final clock = CockpitSystemMonotonicClock();
          final result = await cockpitRaceDeadline<int>(
            operation: Future<int>.value(42),
            clock: clock,
            deadline: CockpitMonotonicDeadline.after(
              clock,
              const Duration(hours: 1),
            ),
          );
          expect(result, 42);
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, duration, callback) {
            final timer = parent.createTimer(zone, duration, callback);
            created.add(timer);
            return timer;
          },
        ),
      );

      expect(created, hasLength(1));
      expect(created.single.isActive, isFalse);
    },
  );
}

final class _ControlledClock implements CockpitMonotonicClock {
  Duration _elapsed = Duration.zero;
  final List<_ControlledDelay> _delays = <_ControlledDelay>[];

  int get activeTimers => _delays.where((delay) => !delay.cancelled).length;

  @override
  Duration get elapsed => _elapsed;

  @override
  DateTime get utcNow => DateTime.utc(2026).add(_elapsed);

  @override
  Future<void> delay(Duration duration) {
    final completer = Completer<void>();
    _delays.add(_ControlledDelay(_elapsed + duration, completer.complete));
    return completer.future;
  }

  @override
  CockpitCancellable schedule(Duration duration, void Function() callback) {
    final delay = _ControlledDelay(_elapsed + duration, callback);
    _delays.add(delay);
    return delay;
  }

  void advance(Duration duration) {
    _elapsed += duration;
    for (final delay in _delays.toList(growable: false)) {
      if (!delay.cancelled && delay.deadline <= _elapsed) {
        delay.cancelled = true;
        _delays.remove(delay);
        delay.callback();
      }
    }
  }
}

final class _ControlledDelay implements CockpitCancellable {
  _ControlledDelay(this.deadline, this.callback);

  final Duration deadline;
  final void Function() callback;
  bool cancelled = false;

  @override
  void cancel() {
    cancelled = true;
  }
}
