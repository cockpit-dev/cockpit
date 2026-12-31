import 'package:flutter/material.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_cockpit/src/executor/cockpit_execution_cancellation_token.dart';
import 'package:flutter_cockpit/src/executor/in_app/cockpit_post_action_settle_coordinator.dart';
import 'package:flutter_test/flutter_test.dart';

// Bypasses the framework test-binding guard so CockpitPostActionSettleCoordinator
// executes its real waitForCockpitUiIdle path with a controlled frame queue.
class _SettleCoordinatorBinding extends AutomatedTestWidgetsFlutterBinding {}

void main() {
  final binding = _SettleCoordinatorBinding();

  testWidgets(
    'settle coordinator bounds repeating animations without burning full timeout twice',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: CircularProgressIndicator())),
      );
      await tester.pump();
      // Keep a frame continuously scheduled so the scheduler never reports idle.
      binding.scheduleFrame();

      var routeTransitioning = false;
      final elapsed = <Duration>[];
      final context = _buildContext(
        policy: const CockpitInteractionPolicy(
          uiIdleQuietWindow: Duration(milliseconds: 96),
          uiIdleTimeout: Duration(milliseconds: 1600),
          preActionVisualDelay: Duration.zero,
          actionVisualDelay: Duration.zero,
          routeTransitionVisualDelay: Duration.zero,
        ),
        onWaitTick: (duration) async {
          elapsed.add(duration);
          await Future<void>.delayed(const Duration(milliseconds: 40));
          if (!binding.hasScheduledFrame) {
            binding.scheduleFrame();
          }
        },
      );
      final coordinator = CockpitPostActionSettleCoordinator(
        context: context,
        usesTestBinding: () => false,
        isRouteTransitioning: () => routeTransitioning,
      );

      final preWatch = Stopwatch()..start();
      await tester.runAsync(
        () => coordinator.prepareForAction(
          CockpitCommand(
            commandId: 'tap-1',
            commandType: CockpitCommandType.tap,
          ),
          commandType: CockpitCommandType.tap,
        ),
      );
      final preElapsed = preWatch.elapsed;

      final postWatch = Stopwatch()..start();
      await tester.runAsync(
        () => coordinator.stabilizeAfterAction(
          '/',
          commandType: CockpitCommandType.tap,
          waitForRouteTargets: (_) async => false,
        ),
      );
      final postElapsed = postWatch.elapsed;

      expect(preElapsed, lessThan(const Duration(milliseconds: 1000)));
      expect(postElapsed, lessThan(const Duration(milliseconds: 1200)));
      expect(elapsed, isNotEmpty);

      // When a route transition is active, the coordinator must keep waiting
      // until the transition ends (or hits uiIdleTimeout).
      routeTransitioning = true;
      final shortCoordinator = CockpitPostActionSettleCoordinator(
        context: _buildContext(
          policy: const CockpitInteractionPolicy(
            uiIdleQuietWindow: Duration(milliseconds: 32),
            uiIdleTimeout: Duration(milliseconds: 180),
            preActionVisualDelay: Duration.zero,
            actionVisualDelay: Duration.zero,
            routeTransitionVisualDelay: Duration.zero,
          ),
          onWaitTick: (_) async {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          },
        ),
        usesTestBinding: () => false,
        isRouteTransitioning: () => routeTransitioning,
      );
      final transitionWatch = Stopwatch()..start();
      await tester.runAsync(() => shortCoordinator.settleBeforeObservation());
      expect(
        transitionWatch.elapsed,
        greaterThanOrEqualTo(const Duration(milliseconds: 160)),
      );
      final token = CockpitExecutionCancellationToken();
      final cancelContext = _buildContext(
        policy: const CockpitInteractionPolicy(
          uiIdleQuietWindow: Duration(milliseconds: 16),
          uiIdleTimeout: Duration(milliseconds: 100),
          preActionVisualDelay: Duration.zero,
          actionVisualDelay: Duration.zero,
          routeTransitionVisualDelay: Duration.zero,
        ),
        onWaitTick: (_) async {},
        cancellationToken: token,
      );
      final cancelCoordinator = CockpitPostActionSettleCoordinator(
        context: cancelContext,
        usesTestBinding: () => false,
        isRouteTransitioning: () => false,
      );
      token.cancel('abort-commit');
      await expectLater(
        cancelCoordinator.stabilizeAfterAction(
          '/',
          commandType: CockpitCommandType.tap,
          waitForRouteTargets: (_) async => false,
        ),
        throwsA(isA<CockpitExecutionCancelledException>()),
      );
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );
}

CockpitInAppCommandContext _buildContext({
  required CockpitInteractionPolicy policy,
  required CockpitWaitTickHandler onWaitTick,
  CockpitExecutionCancellationToken? cancellationToken,
}) {
  final registry = CockpitTargetRegistry(routeName: '/');
  return CockpitInAppCommandContext(
    registry: registry,
    captureHandler: null,
    snapshotProvider:
        ({
          CockpitSnapshotOptions options = const CockpitSnapshotOptions.live(),
        }) {
          return CockpitSnapshot(routeName: '/');
        },
    locatorProbe: null,
    postActionSettler: () async {},
    scrollStepHandler: null,
    scrollStepProbesTarget: false,
    ensureVisibleHandler: null,
    gestureHandler: null,
    clearNetworkActivityHandler: null,
    waitForNetworkIdleHandler: null,
    backNavigationHandler: null,
    dismissActionResolver: null,
    hasCustomWaitTickHandler: true,
    waitTickHandler: onWaitTick,
    keyEventHandler: (_, _) async => false,
    interactionPolicy: policy,
    isRecordingActive: () => false,
    interactionRecorderActive: () => false,
    routeNameSynchronizer: null,
    platform: 'android',
    transportType: 'test',
    cancellationToken: cancellationToken,
  );
}
