import 'package:flutter_cockpit/src/runtime/cockpit_ui_idle_waiter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('frame ensurer is followed by a fresh idle window', () async {
    var now = DateTime.utc(2026);
    var framePending = false;
    var ensureCount = 0;

    final settled = await waitForCockpitSchedulerQuiet(
      deadline: now.add(const Duration(seconds: 1)),
      quietWindow: const Duration(milliseconds: 16),
      waitTick: (duration) async {
        now = now.add(duration);
        framePending = false;
      },
      isIdle: () => !framePending,
      ensureVisualFrame: () async {
        ensureCount += 1;
        if (ensureCount == 1) framePending = true;
        return framePending;
      },
      clock: () => now,
    );

    expect(settled, isTrue);
    expect(ensureCount, 2);
  });

  test(
    'scheduled-frame waiter remains the fallback without an ensurer',
    () async {
      var now = DateTime.utc(2026);
      var framePending = true;
      var waitCount = 0;

      final settled = await waitForCockpitSchedulerQuiet(
        deadline: now.add(const Duration(seconds: 1)),
        quietWindow: const Duration(milliseconds: 16),
        waitTick: (duration) async => now = now.add(duration),
        isIdle: () => !framePending,
        waitForScheduledFrame: () async {
          waitCount += 1;
          framePending = false;
        },
        clock: () => now,
      );

      expect(settled, isTrue);
      expect(waitCount, 1);
    },
  );

  test(
    'waits for scheduled frame when visual frame ensurer returns false',
    () async {
      var now = DateTime.utc(2026);
      var framePending = true;
      var ensureCount = 0;
      var waitCount = 0;

      final settled = await waitForCockpitSchedulerQuiet(
        deadline: now.add(const Duration(seconds: 1)),
        quietWindow: const Duration(milliseconds: 16),
        waitTick: (duration) async => now = now.add(duration),
        isIdle: () => !framePending,
        ensureVisualFrame: () async {
          ensureCount += 1;
          return false;
        },
        waitForScheduledFrame: () async {
          waitCount += 1;
          framePending = false;
        },
        clock: () => now,
      );

      expect(settled, isTrue);
      expect(ensureCount, greaterThanOrEqualTo(1));
      expect(waitCount, 1);
    },
  );

  test(
    'exits early for repeating animations when no route transition is active',
    () async {
      final start = DateTime.utc(2026);
      var now = start;

      final settled = await waitForCockpitSchedulerQuiet(
        deadline: start.add(const Duration(milliseconds: 1600)),
        quietWindow: const Duration(milliseconds: 96),
        maxRepeatingFrameWait: const Duration(milliseconds: 128),
        isRouteTransitioning: () => false,
        waitTick: (duration) async => now = now.add(duration),
        isIdle: () => false,
        clock: () => now,
      );

      expect(settled, isTrue);
      expect(
        now.difference(start),
        lessThan(const Duration(milliseconds: 300)),
      );
    },
  );

  test(
    'keeps waiting past maxRepeatingFrameWait while a route transition is active',
    () async {
      final start = DateTime.utc(2026);
      var now = start;

      final settled = await waitForCockpitSchedulerQuiet(
        deadline: start.add(const Duration(milliseconds: 600)),
        quietWindow: const Duration(milliseconds: 64),
        maxRepeatingFrameWait: const Duration(milliseconds: 128),
        isRouteTransitioning: () =>
            now.difference(start) < const Duration(milliseconds: 320),
        waitTick: (duration) async => now = now.add(duration),
        isIdle: () =>
            now.difference(start) >= const Duration(milliseconds: 320),
        clock: () => now,
      );

      expect(settled, isTrue);
      expect(
        now.difference(start),
        greaterThanOrEqualTo(const Duration(milliseconds: 384)),
      );
    },
  );

  test(
    'returns false on timeout when maxRepeatingFrameWait is unset',
    () async {
      final start = DateTime.utc(2026);
      var now = start;

      final settled = await waitForCockpitSchedulerQuiet(
        deadline: start.add(const Duration(milliseconds: 200)),
        quietWindow: const Duration(milliseconds: 48),
        waitTick: (duration) async => now = now.add(duration),
        isIdle: () => false,
        clock: () => now,
      );

      expect(settled, isFalse);
    },
  );

  test(
    'flickering frames with gaps shorter than quietWindow settle at maxRepeatingFrameWait',
    () async {
      final start = DateTime.utc(2026);
      var now = start;
      var tick = 0;

      final settled = await waitForCockpitSchedulerQuiet(
        deadline: start.add(const Duration(milliseconds: 1600)),
        quietWindow: const Duration(milliseconds: 96),
        maxRepeatingFrameWait: const Duration(milliseconds: 128),
        isRouteTransitioning: () => false,
        waitTick: (duration) async {
          tick += 1;
          now = now.add(duration);
        },
        isIdle: () => tick % 3 != 0,
        clock: () => now,
      );

      expect(settled, isTrue);
      expect(
        now.difference(start),
        lessThan(const Duration(milliseconds: 300)),
      );
    },
  );

  test(
    'keeps waiting past maxRepeatingFrameWait while isBusy returns true',
    () async {
      final start = DateTime.utc(2026);
      var now = start;

      final settled = await waitForCockpitSchedulerQuiet(
        deadline: start.add(const Duration(milliseconds: 600)),
        quietWindow: const Duration(milliseconds: 48),
        maxRepeatingFrameWait: const Duration(milliseconds: 96),
        isBusy: () => now.difference(start) < const Duration(milliseconds: 240),
        waitTick: (duration) async => now = now.add(duration),
        isIdle: () => true,
        clock: () => now,
      );

      expect(settled, isTrue);
      expect(
        now.difference(start),
        greaterThanOrEqualTo(const Duration(milliseconds: 288)),
      );
    },
  );
}
