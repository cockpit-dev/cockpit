import 'package:flutter/material.dart';
import 'package:flutter_cockpit/src/runtime/cockpit_visual_frame_driver.dart';
import 'package:flutter_test/flutter_test.dart';

// A locally named AutomatedTestWidgetsFlutterBinding subclass bypasses the
// framework-binding short-circuit so the production synthetic frame loop runs
// while keeping full test harness assertions.
class _SyntheticFrameEpochBinding extends AutomatedTestWidgetsFlutterBinding {
  int beginFrameCalls = 0;
  int drawFrameCalls = 0;
  int resetEpochCalls = 0;
  Duration? pinnedSystemTimeStamp;
  final List<Duration?> recordedBeginTimeStamps = <Duration?>[];

  @override
  Duration get currentSystemFrameTimeStamp =>
      pinnedSystemTimeStamp ?? super.currentSystemFrameTimeStamp;

  @override
  void handleBeginFrame(Duration? rawTimeStamp) {
    beginFrameCalls += 1;
    recordedBeginTimeStamps.add(rawTimeStamp);
    super.handleBeginFrame(rawTimeStamp);
  }

  @override
  void handleDrawFrame() {
    drawFrameCalls += 1;
    super.handleDrawFrame();
  }

  @override
  void resetEpoch() {
    resetEpochCalls += 1;
    super.resetEpoch();
  }
}

void main() {
  final binding = _SyntheticFrameEpochBinding();

  tearDown(() {
    binding.pinnedSystemTimeStamp = null;
    binding.recordedBeginTimeStamps.clear();
  });

  testWidgets('synthetic frame driving does not call resetEpoch', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: Text('Synthetic frame'))),
    );
    await tester.pumpAndSettle();

    binding.beginFrameCalls = 0;
    binding.drawFrameCalls = 0;
    binding.resetEpochCalls = 0;

    final driven = await tester.runAsync(
      () => ensureCockpitVisualFrame(
        platform: 'macos',
        mayAnimate: true,
        force: true,
        stallTimeout: const Duration(milliseconds: 10),
      ),
    );

    expect(driven, isTrue);
    expect(binding.beginFrameCalls, 1);
    expect(binding.drawFrameCalls, 1);
    expect(binding.resetEpochCalls, 0);
  });

  testWidgets(
    'mayAnimate false never advances past currentSystemFrameTimeStamp',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: _RepeatingTickerBox())),
      );
      await tester.pump();

      final anchor =
          binding.currentSystemFrameTimeStamp +
          const Duration(milliseconds: 500);
      binding.pinnedSystemTimeStamp = anchor;
      binding.recordedBeginTimeStamps.clear();

      final errors = <FlutterErrorDetails>[];
      final previousOnError = FlutterError.onError;
      try {
        FlutterError.onError = errors.add;
        final driven = await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 40));
          return ensureCockpitVisualFrame(
            platform: 'macos',
            mayAnimate: false,
            force: true,
            stallTimeout: const Duration(milliseconds: 10),
          );
        });
        expect(driven, isTrue);
        expect(binding.recordedBeginTimeStamps, <Duration?>[anchor]);

        // A queued real engine frame shortly after anchor must never precede it.
        final queuedVsync = anchor + const Duration(milliseconds: 16);
        binding.pinnedSystemTimeStamp = queuedVsync;
        binding.handleBeginFrame(queuedVsync);
        binding.handleDrawFrame();
      } finally {
        FlutterError.onError = previousOnError;
      }
      expect(
        errors,
        isEmpty,
        reason: errors.map((e) => e.exceptionAsString()).join('\n'),
      );
    },
  );

  testWidgets(
    'mayAnimate true lags safely behind wall time so queued real frames stay non-negative',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: _RepeatingTickerBox())),
      );
      await tester.pump();

      final anchor =
          binding.currentSystemFrameTimeStamp +
          const Duration(milliseconds: 1000);
      binding.pinnedSystemTimeStamp = anchor;
      binding.recordedBeginTimeStamps.clear();

      final errors = <FlutterErrorDetails>[];
      final previousOnError = FlutterError.onError;
      final wallWatch = Stopwatch()..start();
      try {
        FlutterError.onError = errors.add;
        final driven = await tester.runAsync(
          () => ensureCockpitVisualFrame(
            platform: 'macos',
            mayAnimate: true,
            force: true,
            stallTimeout: const Duration(milliseconds: 180),
            budget: const Duration(milliseconds: 20),
          ),
        );
        expect(driven, isTrue);
        final stamps = binding.recordedBeginTimeStamps
            .whereType<Duration>()
            .toList();
        expect(stamps, isNotEmpty);
        final queuedVsync =
            anchor + wallWatch.elapsed - const Duration(milliseconds: 100);
        for (final stamp in stamps) {
          expect(stamp, lessThanOrEqualTo(queuedVsync));
          expect(stamp, lessThanOrEqualTo(anchor + wallWatch.elapsed));
        }

        // Simulate a queued CVDisplayLink frame sampled 100ms behind wall time
        // arriving immediately after the synthetic batch ends.
        binding.pinnedSystemTimeStamp = queuedVsync;
        binding.handleBeginFrame(queuedVsync);
        binding.handleDrawFrame();
      } finally {
        FlutterError.onError = previousOnError;
      }
      expect(
        errors,
        isEmpty,
        reason: errors.map((e) => e.exceptionAsString()).join('\n'),
      );
    },
  );
}

final class _RepeatingTickerBox extends StatefulWidget {
  const _RepeatingTickerBox();

  @override
  State<_RepeatingTickerBox> createState() => _RepeatingTickerBoxState();
}

final class _RepeatingTickerBoxState extends State<_RepeatingTickerBox>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 600),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _controller,
      child: const SizedBox(width: 24, height: 24),
    );
  }
}
