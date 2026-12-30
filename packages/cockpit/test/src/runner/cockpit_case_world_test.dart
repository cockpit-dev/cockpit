import 'dart:io';

import 'package:cockpit/src/adapters/cockpit_automation_adapter.dart';
import 'package:cockpit/src/adapters/cockpit_world_adapter.dart';
import 'package:cockpit/src/artifacts/cockpit_test_attempt_recorder.dart';
import 'package:cockpit/src/foundation/cockpit_world_document.dart';
import 'package:cockpit/src/runner/cockpit_case_execution_control.dart';
import 'package:cockpit/src/runner/cockpit_case_execution_kernel.dart';
import 'package:cockpit/src/runner/cockpit_case_operation_lease.dart';
import 'package:cockpit/src/runner/cockpit_case_runner.dart';
import 'package:cockpit/src/test/cockpit_test_document_compiler.dart';
import 'package:cockpit/src/test/cockpit_test_execution_plan.dart';
import 'package:cockpit/src/test/cockpit_test_safety_policy.dart';
import 'package:cockpit/src/test/cockpit_test_secret_resolver.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:test/test.dart';

import '../support/cockpit_case_runtime_test_support.dart';

void main() {
  test(
    'executes world, waitFor(worldRuleHit), assertWorldHits, clearWorld, and residualWorld',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'cockpit-case-world-',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      final compiled = const CockpitTestDocumentCompiler().compile('''
schemaVersion: cockpit.test/v2
kind: case
id: worldFlow
target: {platform: android, targetKind: flutterApp, plane: semantic}
steps:
  - stepId: applyWorld
    world:
      world: sync-degraded
      http: [{id: health, path: /sync/health, status: 503}]
  - stepId: waitHit
    action:
      type: waitFor
      condition: {type: worldRuleHit, ruleId: health, minHits: 1}
  - stepId: checkHits
    action:
      type: assertWorldHits
      ruleId: health
      minHits: 1
      maxHits: 2
      assertNoUnmatched: true
  - stepId: clear
    clearWorld: {}
''').requireCase();

      final adapter = _FakeWorldAdapter(
        state: const CockpitWorldState(
          active: true,
          world: 'sync-degraded',
          rules: <CockpitWorldRuleState>[
            CockpitWorldRuleState(id: 'health', transport: 'http', hits: 1),
          ],
        ),
      );
      final result =
          await CockpitCaseRunner(
            automationAdapter: _NoopAutomationAdapter(),
            worldAdapter: adapter,
            secretResolver: _UnusedSecretResolver(),
            safetyPolicy: CockpitConfiguredSafetyPolicy(
              environments: const <CockpitTestTargetEnvironment>{
                CockpitTestTargetEnvironment.test,
              },
              allowedEffects: CockpitTestSafetyEffect.values,
            ),
          ).run(
            compiled: compiled,
            context: CockpitTestRunContext(
              projectId: 'p1',
              workspaceId: 'w1',
              runId: 'r1',
              caseId: 'worldFlow',
              attemptId: 'a1',
              engineVersion: '5.0.0',
            ),
            targetId: 't1',
            targetEnvironment: CockpitTestTargetEnvironment.test,
            reportRoot: '${tempDir.path}/report',
          );

      expect(
        result.outcome,
        CockpitTestOutcome.passed,
        reason: '${result.primaryError?.toJson()}',
      );
      expect(adapter.events, <String>[
        'apply:sync-degraded',
        'status',
        'status',
        'clear',
        'restore',
      ]);
      expect(result.steps.map((step) => step.operation), <String>[
        'world.apply',
        'action.waitFor',
        'action.assertWorldHits',
        'world.clear',
        'world.restore',
      ]);
    },
  );

  test(
    'residualWorld gets an independent minimum 5s timeout after prior cleanup exhausts deadline',
    () async {
      final clock = ManualCockpitClock();
      final delegate = _TimeoutRecordingDelegate(
        clock: clock,
        residualCleanupNodes: <CockpitTestExecutionNode>[
          _node(
            'residualRecording',
            const CockpitTestStopRecordingPlanOperation(settleMs: 0),
            timeoutMs: 1000,
          ),
          _node(
            'residualWorld',
            const CockpitTestRestoreWorldPlanOperation(),
            timeoutMs: 1000,
          ),
        ],
      );
      final recorder = CockpitTestAttemptRecorder(clock: clock);
      final kernel = CockpitCaseExecutionKernel(
        clock: clock,
        delegate: delegate,
        recorder: recorder,
      );
      final plan = CockpitTestExecutionPlan(
        caseId: 'timeoutCase',
        sourceSha256: 'abc',
        target: CockpitTestTargetRequirements(
          platform: 'android',
          targetKind: 'flutterApp',
          plane: CockpitTestPlane.semantic,
        ),
        defaults: CockpitTestCaseDefaults(cleanupTimeoutMs: 1000),
        setup: const <CockpitTestExecutionNode>[],
        steps: const <CockpitTestExecutionNode>[],
        finallySteps: const <CockpitTestExecutionNode>[],
        resolvedInputs: const <String, Object?>{},
        secretBindings: CockpitTestSecretBindings(const <String, String>{}),
      );

      await kernel.run(plan: plan, control: CockpitCaseExecutionControl());

      expect(delegate.worldTimeout, isNotNull);
      expect(delegate.worldTimeout!.inMilliseconds, greaterThanOrEqualTo(4900));
      expect(
        recorder.steps.lastWhere((s) => s.stepId == 'residualWorld').status,
        CockpitTestStepStatus.passed,
      );
    },
  );
}

CockpitTestExecutionNode _node(
  String stepId,
  CockpitTestPlanOperation operation, {
  required int timeoutMs,
}) => CockpitTestExecutionNode(
  stepId: stepId,
  executionId: 'finally/$stepId',
  section: 'finally',
  timeoutMs: timeoutMs,
  evidence: CockpitTestEvidencePolicy(),
  safety: CockpitTestSafetyDeclaration(),
  sourcePath: r'$.finally',
  operation: operation,
);

final class _TimeoutRecordingDelegate implements CockpitCaseExecutionDelegate {
  _TimeoutRecordingDelegate({
    required this.clock,
    required this.residualCleanupNodes,
  });

  final ManualCockpitClock clock;
  Duration? worldTimeout;

  @override
  final List<CockpitTestExecutionNode> residualCleanupNodes;

  @override
  Future<CockpitTestKernelOperationResult> cleanupResidual({
    required CockpitTestExecutionNode node,
    required Duration timeout,
    required CockpitCaseOperationLease lease,
  }) async {
    if (node.stepId == 'residualRecording') {
      clock.elapse(const Duration(seconds: 10));
      return const CockpitTestKernelOperationResult.success();
    }
    if (node.stepId == 'residualWorld') {
      worldTimeout = timeout;
      return const CockpitTestKernelOperationResult.success();
    }
    return const CockpitTestKernelOperationResult.success();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _NoopAutomationAdapter implements CockpitAutomationAdapter {
  @override
  Future<CockpitCapabilities> describeCapabilities() async =>
      CockpitCapabilities(
        platform: 'android',
        transportType: 'http',
        supportsInAppControl: true,
        supportsFlutterViewCapture: true,
        supportsNativeScreenCapture: false,
        supportsHostAutomation: false,
        supportedCommands: const <CockpitCommandType>[],
      );

  @override
  Future<CockpitCommandExecution> execute(CockpitCommand command) =>
      throw UnimplementedError();
}

final class _UnusedSecretResolver implements CockpitTestSecretResolver {
  @override
  Future<String> resolve(String reference) => throw UnimplementedError();
}

final class _FakeWorldAdapter implements CockpitWorldAdapter {
  _FakeWorldAdapter({required this.state});

  final CockpitWorldState state;
  final List<String> events = <String>[];

  @override
  Future<CockpitWorldResult> apply(
    CockpitWorld world, {
    List<CockpitWorldAssetUpload> assets = const <CockpitWorldAssetUpload>[],
    required Duration timeout,
  }) async {
    events.add('apply:${world.world}');
    return CockpitWorldResult(changed: true, state: state);
  }

  @override
  Future<CockpitWorldResult> clear({required Duration timeout}) async {
    events.add('clear');
    return const CockpitWorldResult(
      changed: true,
      state: CockpitWorldState.inactive,
    );
  }

  @override
  Future<CockpitWorldResult> restore({required Duration timeout}) async {
    events.add('restore');
    return const CockpitWorldResult(
      changed: true,
      state: CockpitWorldState.inactive,
    );
  }

  @override
  Future<CockpitWorldState> readStatus({required Duration timeout}) async {
    events.add('status');
    return state;
  }
}
