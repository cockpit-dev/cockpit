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

  @override
  void handleBeginFrame(Duration? rawTimeStamp) {
    beginFrameCalls += 1;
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
}
