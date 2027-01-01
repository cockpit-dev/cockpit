import 'dart:async';
import 'dart:io';

import 'package:cockpit/cockpit.dart';
import 'package:cockpit/src/runner/cockpit_case_driver_delegate.dart';
import 'package:cockpit/src/runner/cockpit_case_execution_kernel.dart';
import 'package:cockpit/src/runner/cockpit_case_operation_lease.dart';
import 'package:cockpit/src/test/cockpit_test_action_lowerer.dart';
import 'package:cockpit/src/test/cockpit_test_execution_plan.dart';
import 'package:cockpit/src/test/cockpit_test_secret_resolver.dart';
import 'package:cockpit/src/artifacts/cockpit_test_attempt_recorder.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:test/test.dart';

import '../support/cockpit_case_runner_test_support.dart';
import '../support/cockpit_case_runtime_test_support.dart';

void main() {
  test('residual recording is stopped and indexed inside cleanup', () async {
    final root = await Directory.systemTemp.createTemp('cockpit-v2-recording-');
    addTearDown(() => root.delete(recursive: true));
    final recording = _RecordingAdapter();
    final compiled = const CockpitTestDocumentCompiler()
        .compile(_recordingCase())
        .requireCase();
    final context = CockpitTestRunContext(
      projectId: 'projectOne',
      workspaceId: 'workspaceOne',
      runId: 'runOne',
      caseId: 'recordingCase',
      attemptId: 'attemptOne',
      engineVersion: '2.0.0',
    );
    final result =
        await CockpitCaseRunner(
          automationAdapter: RecordingAutomationAdapter(),
          recordingAdapter: recording,
          secretResolver: RecordingSecretResolver('unused'),
          safetyPolicy: RecordingSafetyPolicy(),
          clock: ManualCockpitClock(),
        ).run(
          compiled: compiled,
          context: context,
          targetId: 'emulatorOne',
          targetEnvironment: CockpitTestTargetEnvironment.test,
          reportRoot: root.path,
        );

    expect(result.outcome, CockpitTestOutcome.passed);
    expect(recording.startRequests.single.allowFallback, isFalse);
    expect(recording.startRequests.single.attachToStep, isFalse);
    expect(recording.stopCount, 1);
    final residual = result.steps.singleWhere(
      (step) => step.stepId == 'residualRecording',
    );
    expect(residual.section, 'finally');
    expect(residual.status, CockpitTestStepStatus.passed);
    expect(residual.evidence, hasLength(1));
    final manifest = await const CockpitTestAttemptBundleReader().readAndVerify(
      path: result.bundlePath!,
    );
    expect(manifest.artifacts.single.stepExecutionId, residual.executionId);
  });

  test(
    'residual recording timeout still publishes a complete report',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'cockpit-v2-recording-timeout-',
      );
      addTearDown(() => root.delete(recursive: true));
      final clock = ManualCockpitClock();
      final recording = _HangingRecordingAdapter();
      addTearDown(recording.completeStop);
      final future =
          CockpitCaseRunner(
            automationAdapter: RecordingAutomationAdapter(),
            recordingAdapter: recording,
            secretResolver: RecordingSecretResolver('unused'),
            safetyPolicy: RecordingSafetyPolicy(),
            clock: clock,
          ).run(
            compiled: const CockpitTestDocumentCompiler()
                .compile(_recordingCase(cleanupTimeoutMs: 50))
                .requireCase(),
            context: CockpitTestRunContext(
              projectId: 'projectOne',
              workspaceId: 'workspaceOne',
              runId: 'runOne',
              caseId: 'recordingCase',
              attemptId: 'attemptOne',
              engineVersion: '2.0.0',
            ),
            targetId: 'emulatorOne',
            targetEnvironment: CockpitTestTargetEnvironment.test,
            reportRoot: root.path,
          );
      for (var index = 0; index < 20 && recording.stopCount == 0; index += 1) {
        await Future<void>.value();
      }
      expect(recording.stopCount, 1);

      clock.elapse(const Duration(milliseconds: 50));
      final result = await future;

      expect(result.outcome, CockpitTestOutcome.failed);
      final residual = result.steps.singleWhere(
        (step) => step.stepId == 'residualRecording',
      );
      expect(residual.status, CockpitTestStepStatus.failed);
      expect(residual.error?.code, CockpitTestErrorCode.timeout);
      final manifest = await const CockpitTestAttemptBundleReader()
          .readAndVerify(path: result.bundlePath!);
      expect(manifest.artifacts, isEmpty);
    },
  );

  test(
    'concurrent recording and performance residuals both run with guaranteed budget after finally exhausts cleanupTimeoutMs',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'cockpit-v2-concurrent-residuals-',
      );
      addTearDown(() => root.delete(recursive: true));
      final clock = ManualCockpitClock();
      final automation = RecordingAutomationAdapter();
      final recording = _RaceStartRecordingAdapter();
      final performance = _RaceStartPerformanceAdapter();
      final compiled = const CockpitTestDocumentCompiler()
          .compile(_concurrentResidualCase())
          .requireCase();
      final plan = CockpitTestExecutionPlan(
        caseId: compiled.testCase.id,
        sourceSha256: compiled.sourceSha256,
        target: compiled.testCase.target,
        defaults: compiled.testCase.defaults,
        setup: const <CockpitTestExecutionNode>[],
        steps: <CockpitTestExecutionNode>[
          CockpitTestExecutionNode(
            stepId: 'goBack',
            executionId: 'steps/goBack',
            section: 'main',
            timeoutMs: 1000,
            evidence: const CockpitTestEvidencePolicy(),
            safety: CockpitTestSafetyDeclaration(),
            sourcePath: r'$.steps[0]',
            operation: CockpitTestActionPlanOperation(
              CockpitTestAction(kind: CockpitTestActionKind.back),
            ),
          ),
        ],
        finallySteps: <CockpitTestExecutionNode>[
          CockpitTestExecutionNode(
            stepId: 'slowFinally',
            executionId: 'finally/slowFinally',
            section: 'finally',
            timeoutMs: 1000,
            evidence: const CockpitTestEvidencePolicy(),
            safety: CockpitTestSafetyDeclaration(),
            sourcePath: r'$.finally[0]',
            operation: CockpitTestActionPlanOperation(
              CockpitTestAction(kind: CockpitTestActionKind.waitForUiIdle),
            ),
          ),
        ],
        resolvedInputs: const <String, Object?>{},
        secretBindings: CockpitTestSecretBindings(const <String, String>{}),
      );
      final recorder = CockpitTestAttemptRecorder(clock: clock);
      final runContext = CockpitTestRunContext(
        projectId: 'projectOne',
        workspaceId: 'workspaceOne',
        runId: 'runOne',
        caseId: 'concurrentResidualCase',
        attemptId: 'attemptOne',
        engineVersion: '2.0.0',
      );
      final delegate = CockpitCaseDriverDelegate(
        automationAdapter: automation,
        recordingAdapter: recording,
        performanceAdapter: performance,
        secretResolver: RecordingSecretResolver('unused'),
        safetyPolicy: RecordingSafetyPolicy(),
        lowerer: const CockpitTestActionLowerer(),
        recorder: recorder,
        runContext: runContext,
        plan: plan,
        capabilities: await automation.describeCapabilities(),
        targetEnvironment: CockpitTestTargetEnvironment.test,
      );
      final lease = CockpitCaseOperationLease();
      final startRec = delegate.startRecording(
        node: plan.steps.first,
        operation: const CockpitTestStartRecordingPlanOperation(
          name: 'rec',
          purpose: 'acceptance',
          mode: 'auto',
          allowFallback: false,
          attachToStep: false,
        ),
        timeout: const Duration(seconds: 5),
        cleanup: false,
        lease: lease,
      );
      final startPerf = delegate.startPerformance(
        node: plan.steps.first,
        operation: const CockpitTestStartPerformancePlanOperation(
          name: 'perf',
          mode: 'light',
        ),
        timeout: const Duration(seconds: 5),
        cleanup: false,
        lease: lease,
      );
      recording.gate.complete();
      performance.gate.complete();
      expect((await startRec).isSuccess, isTrue);
      expect((await startPerf).isSuccess, isTrue);

      expect(delegate.residualCleanupNodes.map((n) => n.stepId), const <String>[
        'residualRecording',
        'residualPerformance',
      ]);

      final result = await CockpitCaseExecutionKernel(
        clock: clock,
        delegate: _ExhaustingFinallyDelegate(delegate, clock),
        recorder: recorder,
      ).run(plan: plan, control: CockpitCaseExecutionControl());

      expect(recording.stopCount, 1);
      expect(performance.stopCount, 1);
      expect(
        result.cleanupErrors.map((e) => e.stepId).toList(),
        const <String>['slowFinally'],
        reason: result.cleanupErrors
            .map(
              (e) => '${e.stepId}: ${e.code.name}: ${e.message} ${e.details}',
            )
            .join(' | '),
      );
    },
  );
}

final class _RecordingAdapter implements CockpitRecordingAdapter {
  final List<CockpitRecordingRequest> startRequests =
      <CockpitRecordingRequest>[];
  var stopCount = 0;

  @override
  Future<CockpitRecordingSession> startRecording(
    CockpitRecordingRequest request,
  ) async {
    startRequests.add(request);
    return CockpitRecordingSession(
      request: request,
      state: CockpitRecordingState.recording,
    );
  }

  @override
  Future<CockpitRecordingResult> stopRecording() async {
    stopCount += 1;
    return CockpitRecordingResult(
      state: CockpitRecordingState.completed,
      artifact: const CockpitArtifactRef(
        role: 'recording',
        relativePath: 'recordings/acceptance.mp4',
      ),
      bytes: const <int>[0, 1, 2, 3],
    );
  }
}

final class _HangingRecordingAdapter implements CockpitRecordingAdapter {
  final Completer<CockpitRecordingResult> _stop =
      Completer<CockpitRecordingResult>();
  var stopCount = 0;

  @override
  Future<CockpitRecordingSession> startRecording(
    CockpitRecordingRequest request,
  ) async => CockpitRecordingSession(
    request: request,
    state: CockpitRecordingState.recording,
  );

  @override
  Future<CockpitRecordingResult> stopRecording() {
    stopCount += 1;
    return _stop.future;
  }

  void completeStop() {
    if (!_stop.isCompleted) {
      _stop.complete(
        CockpitRecordingResult(state: CockpitRecordingState.completed),
      );
    }
  }
}

String _recordingCase({int? cleanupTimeoutMs}) =>
    '''
schemaVersion: cockpit.test/v2
kind: case
id: recordingCase
target: {platform: android, targetKind: flutterApp, plane: semantic}
${cleanupTimeoutMs == null ? '' : 'defaults: {cleanupTimeoutMs: $cleanupTimeoutMs}'}
setup:
  - stepId: startRecording
    startRecording:
      name: acceptanceRun
      purpose: acceptance
      mode: auto
      allowFallback: false
      attachToStep: false
steps:
  - {stepId: goBack, action: {type: back}}
''';

String _concurrentResidualCase() => '''
schemaVersion: cockpit.test/v2
kind: case
id: concurrentResidualCase
target: {platform: android, targetKind: flutterApp, plane: semantic}
defaults: {cleanupTimeoutMs: 100}
steps:
  - {stepId: goBack, action: {type: back}}
finally:
  - {stepId: slowFinally, action: {type: waitForUiIdle}}
''';

final class _RaceStartRecordingAdapter implements CockpitRecordingAdapter {
  final Completer<void> gate = Completer<void>();
  var stopCount = 0;

  @override
  Future<CockpitRecordingSession> startRecording(
    CockpitRecordingRequest request,
  ) async {
    await gate.future;
    return CockpitRecordingSession(
      request: request,
      state: CockpitRecordingState.recording,
    );
  }

  @override
  Future<CockpitRecordingResult> stopRecording() async {
    stopCount += 1;
    return CockpitRecordingResult(
      state: CockpitRecordingState.completed,
      artifact: const CockpitArtifactRef(
        role: 'recording',
        relativePath: 'recordings/rec.mp4',
      ),
      bytes: const <int>[1, 2, 3],
    );
  }
}

final class _RaceStartPerformanceAdapter implements CockpitPerformanceAdapter {
  final Completer<void> gate = Completer<void>();
  var stopCount = 0;

  @override
  Future<CockpitPerformanceCaptureSession> startPerformance(
    CockpitPerformanceCaptureRequest request,
  ) async {
    await gate.future;
    return CockpitPerformanceCaptureSession(
      request: request,
      buildMode: 'profile',
      startedAt: DateTime.utc(2026, 12, 30, 12, 0),
    );
  }

  @override
  Future<CockpitPerformanceReport> stopPerformance() async {
    stopCount += 1;
    const emptyPhase = CockpitPerformancePhaseSummary(
      sampleCount: 0,
      averageUs: 0,
      p50Us: 0,
      p90Us: 0,
      p99Us: 0,
      worstUs: 0,
      budgetUs: 16667,
      missedBudget: 0,
    );
    return CockpitPerformanceReport(
      startedAt: DateTime.utc(2026, 12, 30, 12, 0),
      finishedAt: DateTime.utc(2026, 12, 30, 12, 0, 1),
      durationUs: 1000000,
      durationMs: 1000,
      platform: 'android',
      buildMode: 'profile',
      mode: CockpitPerformanceMode.light,
      summary: CockpitPerformanceSummary(
        frameCount: 0,
        jankCount: 0,
        build: emptyPhase,
        raster: emptyPhase,
        vsync: emptyPhase,
        total: emptyPhase,
        layerCacheMax: const <String, int>{'count': 0, 'bytes': 0},
        pictureCacheMax: const <String, int>{'count': 0, 'bytes': 0},
      ),
    );
  }
}

final class _ExhaustingFinallyDelegate implements CockpitCaseExecutionDelegate {
  const _ExhaustingFinallyDelegate(this._inner, this._clock);

  final CockpitCaseDriverDelegate _inner;
  final ManualCockpitClock _clock;

  @override
  Future<CockpitTestKernelOperationResult> executeAction({
    required CockpitTestExecutionNode node,
    required CockpitTestAction action,
    required Duration timeout,
    required bool cleanup,
    required CockpitCaseOperationLease lease,
  }) async {
    if (cleanup) {
      _clock.elapse(const Duration(milliseconds: 100));
      return const CockpitTestKernelOperationResult.success();
    }
    return const CockpitTestKernelOperationResult.success();
  }

  @override
  Future<CockpitTestKernelConditionResult> evaluateCondition({
    required CockpitTestExecutionNode node,
    required CockpitTestCondition condition,
    required Duration timeout,
    required bool cleanup,
    required CockpitCaseOperationLease lease,
  }) => _inner.evaluateCondition(
    node: node,
    condition: condition,
    timeout: timeout,
    cleanup: cleanup,
    lease: lease,
  );

  @override
  Future<CockpitTestKernelOperationResult> startRecording({
    required CockpitTestExecutionNode node,
    required CockpitTestStartRecordingPlanOperation operation,
    required Duration timeout,
    required bool cleanup,
    required CockpitCaseOperationLease lease,
  }) => _inner.startRecording(
    node: node,
    operation: operation,
    timeout: timeout,
    cleanup: cleanup,
    lease: lease,
  );

  @override
  Future<CockpitTestKernelOperationResult> stopRecording({
    required CockpitTestExecutionNode node,
    required CockpitTestStopRecordingPlanOperation operation,
    required Duration timeout,
    required bool cleanup,
    required CockpitCaseOperationLease lease,
  }) => _inner.stopRecording(
    node: node,
    operation: operation,
    timeout: timeout,
    cleanup: cleanup,
    lease: lease,
  );

  @override
  Future<CockpitTestKernelOperationResult> startPerformance({
    required CockpitTestExecutionNode node,
    required CockpitTestStartPerformancePlanOperation operation,
    required Duration timeout,
    required bool cleanup,
    required CockpitCaseOperationLease lease,
  }) => _inner.startPerformance(
    node: node,
    operation: operation,
    timeout: timeout,
    cleanup: cleanup,
    lease: lease,
  );

  @override
  Future<CockpitTestKernelOperationResult> stopPerformance({
    required CockpitTestExecutionNode node,
    required CockpitTestStopPerformancePlanOperation operation,
    required Duration timeout,
    required bool cleanup,
    required CockpitCaseOperationLease lease,
  }) => _inner.stopPerformance(
    node: node,
    operation: operation,
    timeout: timeout,
    cleanup: cleanup,
    lease: lease,
  );

  @override
  Future<CockpitTestKernelOperationResult> applyWorld({
    required CockpitTestExecutionNode node,
    required CockpitTestWorldPlanOperation operation,
    required Duration timeout,
    required bool cleanup,
    required CockpitCaseOperationLease lease,
  }) => _inner.applyWorld(
    node: node,
    operation: operation,
    timeout: timeout,
    cleanup: cleanup,
    lease: lease,
  );

  @override
  Future<CockpitTestKernelOperationResult> clearWorld({
    required CockpitTestExecutionNode node,
    required CockpitTestClearWorldPlanOperation operation,
    required Duration timeout,
    required bool cleanup,
    required CockpitCaseOperationLease lease,
  }) => _inner.clearWorld(
    node: node,
    operation: operation,
    timeout: timeout,
    cleanup: cleanup,
    lease: lease,
  );

  @override
  List<CockpitTestExecutionNode> get residualCleanupNodes =>
      _inner.residualCleanupNodes;

  @override
  Future<CockpitTestKernelOperationResult> cleanupResidual({
    required CockpitTestExecutionNode node,
    required Duration timeout,
    required CockpitCaseOperationLease lease,
  }) => _inner.cleanupResidual(node: node, timeout: timeout, lease: lease);
}
