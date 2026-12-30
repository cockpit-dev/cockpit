import 'dart:io';

import 'package:cockpit/src/adapters/cockpit_recording_adapter.dart';
import 'package:cockpit/src/adapters/cockpit_world_adapter.dart';
import 'package:cockpit/src/foundation/cockpit_world_document.dart';
import 'package:cockpit/src/artifacts/cockpit_test_attempt_recorder.dart';
import 'package:cockpit/src/infrastructure/cockpit_monotonic_clock.dart';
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

import '../support/cockpit_case_runner_test_support.dart';

void main() {
  test(
    'preflight enforces safety policy on recording and world steps',
    () async {
      final tempDir = await Directory.systemTemp.createTemp('cockpit_safety_');
      addTearDown(() => tempDir.delete(recursive: true));

      final worldCase = CockpitTestCase(
        id: 'worldCase',
        target: CockpitTestTargetRequirements(
          platform: 'android',
          targetKind: 'flutterApp',
          plane: CockpitTestPlane.semantic,
        ),
        steps: <CockpitTestStepTemplate>[
          CockpitTestStepTemplate(
            stepId: 'applyWorld',
            operation: CockpitTestWorldOperationTemplate.inline(
              CockpitWorld(world: 'empty'),
            ),
          ),
        ],
      );
      final worldResult =
          await CockpitCaseRunner(
            automationAdapter: RecordingAutomationAdapter(),
            worldAdapter: _NoopWorldAdapter(),
            secretResolver: RecordingSecretResolver('unused'),
            safetyPolicy: const CockpitDenySensitiveSafetyPolicy(),
          ).run(
            compiled: _compiled(worldCase),
            context: _context('worldCase'),
            targetId: 'android_1',
            targetEnvironment: CockpitTestTargetEnvironment.production,
            reportRoot: '${tempDir.path}/world',
          );
      expect(worldResult.outcome, CockpitTestOutcome.blocked);
      expect(worldResult.primaryError?.code, CockpitTestErrorCode.safetyDenied);

      final recordCase = CockpitTestCase(
        id: 'recordCase',
        target: CockpitTestTargetRequirements(
          platform: 'android',
          targetKind: 'flutterApp',
          plane: CockpitTestPlane.semantic,
        ),
        steps: <CockpitTestStepTemplate>[
          CockpitTestStepTemplate(
            stepId: 'startRec',
            safety: CockpitTestSafetyDeclaration(
              effects: const <CockpitTestSafetyEffect>[
                CockpitTestSafetyEffect.credentialSensitive,
              ],
            ),
            operation: CockpitTestStartRecordingOperationTemplate(name: 'demo'),
          ),
        ],
      );
      final recResult =
          await CockpitCaseRunner(
            automationAdapter: RecordingAutomationAdapter(),
            recordingAdapter: _NoopRecordingAdapter(),
            secretResolver: RecordingSecretResolver('unused'),
            safetyPolicy: const CockpitDenySensitiveSafetyPolicy(),
          ).run(
            compiled: _compiled(recordCase),
            context: _context('recordCase'),
            targetId: 'android_1',
            targetEnvironment: CockpitTestTargetEnvironment.test,
            reportRoot: '${tempDir.path}/rec',
          );
      expect(recResult.outcome, CockpitTestOutcome.blocked);
      expect(recResult.primaryError?.code, CockpitTestErrorCode.safetyDenied);
    },
  );

  test('kernel preserves underlying exception type and message', () async {
    final clock = CockpitSystemMonotonicClock();
    final recorder = CockpitTestAttemptRecorder(clock: clock);
    final kernel = CockpitCaseExecutionKernel(
      clock: clock,
      delegate: _ThrowingDelegate(),
      recorder: recorder,
    );
    final plan = CockpitTestExecutionPlan(
      caseId: 'throwCase',
      sourceSha256: 'a' * 64,
      target: CockpitTestTargetRequirements(
        platform: 'android',
        targetKind: 'flutterApp',
        plane: CockpitTestPlane.semantic,
      ),
      defaults: CockpitTestCaseDefaults(),
      setup: const <CockpitTestExecutionNode>[],
      steps: <CockpitTestExecutionNode>[
        CockpitTestExecutionNode(
          stepId: 'boomStep',
          executionId: 'exec_1',
          section: 'main',
          timeoutMs: 5000,
          evidence: CockpitTestEvidencePolicy(),
          safety: CockpitTestSafetyDeclaration(),
          sourcePath: r'$.steps[0]',
          operation: CockpitTestActionPlanOperation(
            CockpitTestAction(kind: CockpitTestActionKind.waitForUiIdle),
          ),
        ),
      ],
      finallySteps: const <CockpitTestExecutionNode>[],
      resolvedInputs: const <String, Object?>{},
      secretBindings: CockpitTestSecretBindings(const <String, String>{}),
    );
    final result = await kernel.run(
      plan: plan,
      control: CockpitCaseExecutionControl(),
    );
    expect(result.primaryError?.code, CockpitTestErrorCode.internalFailure);
    expect(result.primaryError?.message, contains('StateError'));
    expect(result.primaryError?.message, contains('driver exploded'));
    expect(result.cleanupErrors.single.message, contains('ArgumentError'));
    expect(result.cleanupErrors.single.message, contains('cleanup exploded'));
  });
}

CockpitCompiledTestCase _compiled(CockpitTestCase testCase) =>
    CockpitCompiledTestCase(
      testCase: testCase,
      sourceSha256: 'a' * 64,
      sourceMap: const <String, CockpitTestSourceLocation>{},
    );

CockpitTestRunContext _context(String caseId) => CockpitTestRunContext(
  projectId: 'proj_1',
  workspaceId: 'ws_1',
  runId: 'run_1',
  caseId: caseId,
  attemptId: 'at_1',
  engineVersion: '5.0.0',
);

final class _NoopWorldAdapter implements CockpitWorldAdapter {
  @override
  Future<CockpitWorldResult> apply(
    CockpitWorld world, {
    List<CockpitWorldAssetUpload> assets = const <CockpitWorldAssetUpload>[],
    required Duration timeout,
  }) => throw UnimplementedError();

  @override
  Future<CockpitWorldResult> clear({required Duration timeout}) =>
      throw UnimplementedError();

  @override
  Future<CockpitWorldResult> restore({required Duration timeout}) =>
      throw UnimplementedError();

  @override
  Future<CockpitWorldState> readStatus({required Duration timeout}) =>
      throw UnimplementedError();
}

final class _NoopRecordingAdapter implements CockpitRecordingAdapter {
  @override
  Future<CockpitRecordingSession> startRecording(
    CockpitRecordingRequest request,
  ) => throw UnimplementedError();

  @override
  Future<CockpitRecordingResult> stopRecording() => throw UnimplementedError();
}

final class _ThrowingDelegate implements CockpitCaseExecutionDelegate {
  @override
  Future<CockpitTestKernelOperationResult> executeAction({
    required CockpitTestExecutionNode node,
    required CockpitTestAction action,
    required Duration timeout,
    required bool cleanup,
    required CockpitCaseOperationLease lease,
  }) async => throw StateError('driver exploded');

  @override
  List<CockpitTestExecutionNode> get residualCleanupNodes =>
      <CockpitTestExecutionNode>[
        CockpitTestExecutionNode(
          stepId: 'resCleanup',
          executionId: 'exec_res',
          section: 'finally',
          timeoutMs: 1000,
          evidence: CockpitTestEvidencePolicy(),
          safety: CockpitTestSafetyDeclaration(),
          sourcePath: r'$.finally[0]',
          operation: const CockpitTestClearWorldPlanOperation(),
        ),
      ];

  @override
  Future<CockpitTestKernelOperationResult> cleanupResidual({
    required CockpitTestExecutionNode node,
    required Duration timeout,
    required CockpitCaseOperationLease lease,
  }) async => throw ArgumentError('cleanup exploded');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
