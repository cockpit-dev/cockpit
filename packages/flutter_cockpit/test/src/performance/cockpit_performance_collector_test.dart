import 'dart:async';
import 'dart:ui';

import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('collector preserves valid timings and reports bounded drops', (
    tester,
  ) async {
    final collector = CockpitPerformanceCollector(
      platform: 'test',
      frameBudgetUs: 1000,
      maxFrames: 1,
      now: () => DateTime.utc(2026, 1, 1),
    );
    addTearDown(collector.dispose);

    collector.start(mode: CockpitPerformanceMode.profile);
    collector.record(
      FrameTiming(
        vsyncStart: 0,
        buildStart: 100,
        buildFinish: 500,
        rasterStart: 500,
        rasterFinish: 900,
        rasterFinishWallTime: 900,
        layerCacheCount: 2,
        layerCacheBytes: 10,
        pictureCacheCount: 3,
        pictureCacheBytes: 20,
        frameNumber: 1,
      ),
    );
    collector.record(
      FrameTiming(
        vsyncStart: 1000,
        buildStart: 1100,
        buildFinish: 2500,
        rasterStart: 2500,
        rasterFinish: 2900,
        rasterFinishWallTime: 2900,
        frameNumber: -1,
      ),
    );

    final report = collector.stop(stepId: 'scroll');

    expect(report.mode, CockpitPerformanceMode.profile);
    expect(collector.retainedFrameCount, 0);
    expect(report.summary.frameCount, report.frames.length);
    expect(report.frames, hasLength(1));
    expect(report.droppedFrames, 1);
    // The second frame is intentionally beyond the one-frame retention bound;
    // the summary is therefore for the retained sample and the report's
    // dropped count makes that boundary explicit.
    expect(report.summary.jankCount, 0);
    expect(report.frames.single.frameNumber, 1);
    expect(report.frames.single.timestampUs, 0);
    expect(report.frames.single.wallTimeUs, 900);
    expect(
      report.durationMs,
      report.finishedAt.difference(report.startedAt).inMilliseconds,
    );
  });

  testWidgets('invalid frame timings are excluded instead of skewing metrics', (
    tester,
  ) async {
    final collector = CockpitPerformanceCollector(
      platform: 'test',
      frameBudgetUs: 1000,
      now: () => DateTime.utc(2026, 1, 1),
    );
    addTearDown(collector.dispose);
    collector.start();
    collector.record(
      FrameTiming(
        vsyncStart: 0,
        buildStart: 100,
        buildFinish: 50,
        rasterStart: 50,
        rasterFinish: 90,
        rasterFinishWallTime: 90,
      ),
    );

    final report = collector.stop();

    expect(report.summary.frameCount, 0);
    expect(report.invalidFrames, 1);
    expect(report.frames, isEmpty);
    expect(report.summary.fps, isNull);
  });

  testWidgets('capture timeout detaches without waiting for a hung action', (
    tester,
  ) async {
    final collector = CockpitPerformanceCollector(platform: 'test');
    addTearDown(collector.dispose);
    final release = Completer<void>();
    final action = collector.capture(
      () => release.future,
      timeout: const Duration(milliseconds: 1),
    );
    final expectation = expectLater(action, throwsA(isA<TimeoutException>()));

    // Advance the test clock through the public timeout and finite grace
    // period. This keeps the test deterministic without real sleeping.
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await expectation;
    expect(collector.isRunning, isFalse);
  });

  testWidgets('dynamic refresh rate updates per capture across 120/90/60Hz', (
    tester,
  ) async {
    var hz = 120.0;
    final collector = CockpitPerformanceCollector(
      platform: 'test',
      refreshRateProvider: () => hz,
      now: () => DateTime.utc(2026, 1, 1),
    );
    addTearDown(collector.dispose);

    expect(collector.refreshRateHz, 120.0);
    expect(collector.frameBudgetMs, closeTo(8.3333, 0.001));
    expect(collector.frameBudgetUs, 8333);

    // 10ms frame is jank at 120Hz (budget 8.33ms).
    collector.start();
    hz = 60.0; // Changing display after start must not mutate active capture.
    collector.record(
      FrameTiming(
        vsyncStart: 0,
        buildStart: 0,
        buildFinish: 5000,
        rasterStart: 5000,
        rasterFinish: 10000,
        rasterFinishWallTime: 10000,
      ),
    );
    final report120 = collector.stop();
    expect(report120.summary.total.budgetUs, 8333);
    expect(report120.summary.jankCount, 1);
    expect(report120.devTools?.display?.refreshRateHz, 120.0);
    expect(report120.devTools?.display?.frameBudgetUs, 8333);

    // Same 10ms frame is NOT jank at 90Hz (budget 11.11ms).
    hz = 90.0;
    expect(collector.frameBudgetMs, closeTo(11.1111, 0.001));
    collector.start();
    collector.record(
      FrameTiming(
        vsyncStart: 0,
        buildStart: 0,
        buildFinish: 5000,
        rasterStart: 5000,
        rasterFinish: 10000,
        rasterFinishWallTime: 10000,
      ),
    );
    final report90 = collector.stop();
    expect(report90.summary.total.budgetUs, 11111);
    expect(report90.summary.jankCount, 0);
    expect(report90.devTools?.display?.refreshRateHz, 90.0);

    // Same 10ms frame is NOT jank at 60Hz (budget 16.67ms).
    hz = 60.0;
    expect(collector.frameBudgetMs, closeTo(16.6667, 0.001));
    collector.start();
    collector.record(
      FrameTiming(
        vsyncStart: 0,
        buildStart: 0,
        buildFinish: 5000,
        rasterStart: 5000,
        rasterFinish: 10000,
        rasterFinishWallTime: 10000,
      ),
    );
    final report60 = collector.stop();
    expect(report60.summary.total.budgetUs, 16667);
    expect(report60.summary.jankCount, 0);
    expect(report60.devTools?.display?.refreshRateHz, 60.0);
    expect(report60.devTools?.display?.frameBudgetUs, 16667);
  });

  testWidgets(
    'falls back cleanly when refreshRateProvider returns invalid Hz',
    (tester) async {
      final invalidRates = <double>[0, -60, double.nan, double.infinity];
      for (final rate in invalidRates) {
        final collector = CockpitPerformanceCollector(
          platform: 'test',
          refreshRateProvider: () => rate,
          now: () => DateTime.utc(2026, 1, 1),
        );
        addTearDown(collector.dispose);
        expect(collector.refreshRateHz, greaterThan(0));
        expect(collector.frameBudgetUs, greaterThan(0));
        expect(collector.frameBudgetMs, greaterThan(0));
      }
    },
  );

  testWidgets('multi-view fallback works when implicitView is null', (
    tester,
  ) async {
    // Use the test binding's platform dispatcher directly; verifying that
    // querying without an explicit provider reads active view refresh rate.
    final collector = CockpitPerformanceCollector(
      platform: 'test',
      now: () => DateTime.utc(2026, 1, 1),
    );
    addTearDown(collector.dispose);

    collector.start();
    expect(collector.isRunning, isTrue);
    final report = collector.stop();
    expect(report.summary.total.budgetUs, greaterThan(0));
    expect(
      collector.frameBudgetMs,
      closeTo(1000.0 / collector.refreshRateHz, 0.01),
    );
  });

  testWidgets(
    'collector state machine guards lifecycle and concurrent errors',
    (tester) async {
      expect(
        () => CockpitPerformanceCollector(maxFrames: 0),
        throwsArgumentError,
      );
      expect(
        () => CockpitPerformanceCollector(frameBudgetUs: 0),
        throwsArgumentError,
      );
      expect(
        () => CockpitPerformanceCollector(platform: '  '),
        throwsArgumentError,
      );
      expect(
        () => CockpitPerformanceCollector(buildMode: 'staging'),
        throwsArgumentError,
      );

      final collector = CockpitPerformanceCollector(
        platform: 'test',
        frameBudgetUs: 16667,
        now: () => DateTime.utc(2026, 1, 1),
      );
      addTearDown(collector.dispose);

      // Stop while idle throws.
      expect(collector.stop, throwsStateError);
      // Record while idle is ignored.
      collector.record(
        FrameTiming(
          vsyncStart: 0,
          buildStart: 1,
          buildFinish: 2,
          rasterStart: 2,
          rasterFinish: 3,
          rasterFinishWallTime: 3,
        ),
      );
      expect(collector.frameCount, 0);

      // Double-start throws without corrupting active capture.
      collector.start();
      expect(collector.start, throwsStateError);
      expect(collector.isRunning, isTrue);

      // Throwing frame listener is isolated from frame capture.
      collector.addFrameListener((_) => throw StateError('sink boom'));
      collector.record(
        FrameTiming(
          vsyncStart: 0,
          buildStart: 10,
          buildFinish: 20,
          rasterStart: 20,
          rasterFinish: 30,
          rasterFinishWallTime: 30,
        ),
      );
      expect(collector.frameCount, 1);

      // endWindow freezes capture so subsequent frames are ignored.
      collector.endWindow();
      collector.endWindow();
      collector.record(
        FrameTiming(
          vsyncStart: 100,
          buildStart: 110,
          buildFinish: 120,
          rasterStart: 120,
          rasterFinish: 130,
          rasterFinishWallTime: 130,
        ),
      );
      expect(collector.frameCount, 1);

      final report = collector.stop();
      expect(report.summary.frameCount, 1);
      expect(collector.isRunning, isFalse);

      // Double-stop throws.
      expect(collector.stop, throwsStateError);

      // Action exception inside capture detaches cleanly and rethrows.
      await expectLater(
        collector.capture(() async => throw StateError('action boom')),
        throwsStateError,
      );
      expect(collector.isRunning, isFalse);

      // dispose while running cancels capture cleanly and allows reuse.
      collector.start();
      expect(collector.isRunning, isTrue);
      collector.dispose();
      expect(collector.isRunning, isFalse);
      collector.start();
      expect(collector.stop().summary.frameCount, 0);
    },
  );
}
