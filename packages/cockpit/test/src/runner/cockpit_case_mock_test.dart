import 'dart:io';

import 'package:cockpit/cockpit.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:test/test.dart';

import '../support/cockpit_case_runner_test_support.dart';
import '../support/cockpit_case_runtime_test_support.dart';

const _scenarioFile =
    'scenario: relay-degraded\n'
    'http:\n'
    '  - {id: health, path: /sync/health, status: 503}\n';

const _relayDegraded = CockpitMockScenario(
  name: 'relay-degraded',
  http: <CockpitMockHttpRule>[
    CockpitMockHttpRule(id: 'health', path: '/sync/health', status: 503),
  ],
);

/// How a case run owns its mock steps: they reach the target through the mock
/// adapter, are reported by name, and the run settles the target when it ends.
void main() {
  const compiler = CockpitTestDocumentCompiler();

  Future<CockpitTestAttemptResult> run(
    String source, {
    required RecordingAutomationAdapter automation,
    _RecordingMockAdapter? mock,
  }) async {
    final root = await Directory.systemTemp.createTemp('cockpit-v2-mock-');
    addTearDown(() => root.delete(recursive: true));
    return CockpitCaseRunner(
      automationAdapter: automation,
      mockAdapter: mock,
      secretResolver: RecordingSecretResolver('unused'),
      safetyPolicy: RecordingSafetyPolicy(),
      scenarioFileReader: (_) => _scenarioFile,
      clock: ManualCockpitClock(),
    ).run(
      compiled: compiler.compile(source).requireCase(),
      context: _context('mockCase'),
      targetId: 'emulatorOne',
      targetEnvironment: CockpitTestTargetEnvironment.test,
      reportRoot: root.path,
    );
  }

  Iterable<String?> operationsOf(CockpitTestAttemptResult result) =>
      result.steps.map((step) => step.operation);

  Iterable<CockpitTestStepStatus> statusesOf(CockpitTestAttemptResult result) =>
      result.steps.map((step) => step.status);

  test(
    'a run that mocks returns the target to its declared scenario',
    () async {
      final mock = _RecordingMockAdapter();

      final result = await run(
        _mockCase,
        automation: RecordingAutomationAdapter(),
        mock: mock,
      );

      expect(result.outcome, CockpitTestOutcome.passed);
      // The scenario came from the workspace file the step named.
      expect(mock.applied, <CockpitMockScenario>[_relayDegraded]);
      expect(mock.calls, <String>['apply:relay-degraded', 'restore']);
      expect(operationsOf(result), <String>[
        'mock.apply',
        'action.back',
        'mock.restore',
      ]);
      expect(result.steps.first.driverId, 'httpMock');
      expect(result.steps.last.section, 'finally');
      expect(result.steps.last.executionId, 'finally/residualMock');
      expect(result.steps.last.status, CockpitTestStepStatus.passed);
    },
  );

  test('a run that never mocks leaves the target alone', () async {
    final mock = _RecordingMockAdapter();

    final result = await run(
      _plainCase,
      automation: RecordingAutomationAdapter(),
      mock: mock,
    );

    expect(result.outcome, CockpitTestOutcome.passed);
    expect(mock.calls, isEmpty);
    expect(operationsOf(result), <String>['action.back']);
  });

  test('a failed run still returns what it mocked', () async {
    final mock = _RecordingMockAdapter();

    final result = await run(
      _mockCase,
      automation: RecordingAutomationAdapter(outcomes: <bool>[false]),
      mock: mock,
    );

    expect(result.outcome, CockpitTestOutcome.failed);
    expect(result.primaryError?.stepId, 'openCart');
    expect(mock.calls, <String>['apply:relay-degraded', 'restore']);
    expect(operationsOf(result), <String>[
      'mock.apply',
      'action.back',
      'mock.restore',
    ]);
    expect(statusesOf(result), <CockpitTestStepStatus>[
      CockpitTestStepStatus.passed,
      CockpitTestStepStatus.failed,
      CockpitTestStepStatus.passed,
    ]);
  });

  test(
    'a clearMock step is reported by name and settles the same way',
    () async {
      final mock = _RecordingMockAdapter();

      final result = await run(
        _clearCase,
        automation: RecordingAutomationAdapter(),
        mock: mock,
      );

      expect(result.outcome, CockpitTestOutcome.passed);
      expect(mock.calls, <String>['clear', 'restore']);
      expect(operationsOf(result), <String>['mock.clear', 'mock.restore']);
    },
  );

  test('a target that cannot mock is blocked before any step runs', () async {
    final automation = RecordingAutomationAdapter();

    final result = await run(
      _mockCase,
      automation: automation,
      // No mock adapter: the target reports that it cannot mock.
    );

    expect(result.outcome, CockpitTestOutcome.blocked);
    expect(result.primaryError?.code, CockpitTestErrorCode.unsupportedAction);
    expect(result.primaryError?.stepId, 'degradeRelay');
    expect(result.primaryError?.message, contains('cannot mock HTTP'));
    expect(result.steps, isEmpty);
    expect(automation.commands, isEmpty);
  });

  test(
    'a scenario that fails to apply fails its step and is still settled',
    () async {
      final mock = _RecordingMockAdapter()
        ..applyError = StateError('The application refused the scenario.');

      final result = await run(
        _mockCase,
        automation: RecordingAutomationAdapter(),
        mock: mock,
      );

      expect(result.outcome, CockpitTestOutcome.failed);
      expect(result.primaryError?.code, CockpitTestErrorCode.driverFailed);
      expect(result.primaryError?.stepId, 'degradeRelay');
      expect(result.primaryError?.message, contains('failed to be applied'));
      expect(
        result.primaryError?.details['reason'],
        contains('The application refused the scenario.'),
      );
      // The application may be halfway through the change.
      expect(mock.calls, <String>['apply:relay-degraded', 'restore']);
      expect(statusesOf(result), <CockpitTestStepStatus>[
        CockpitTestStepStatus.failed,
        CockpitTestStepStatus.passed,
      ]);
    },
  );

  test('a restore that fails fails the run', () async {
    final mock = _RecordingMockAdapter()
      ..restoreError = StateError('The application went away.');

    final result = await run(
      _mockCase,
      automation: RecordingAutomationAdapter(),
      mock: mock,
    );

    expect(result.outcome, CockpitTestOutcome.failed);
    expect(result.cleanupErrors.map((error) => error.stepId), <String?>[
      'residualMock',
    ]);
    expect(result.steps.last.operation, 'mock.restore');
    expect(result.steps.last.status, CockpitTestStepStatus.failed);
    expect(result.steps.last.error?.message, contains('failed to be restored'));
  });
}

CockpitTestRunContext _context(String caseId) => CockpitTestRunContext(
  projectId: 'projectOne',
  workspaceId: 'workspaceOne',
  runId: 'runOne',
  caseId: caseId,
  attemptId: 'attemptOne',
  engineVersion: '2.0.0',
);

String _case(String body) => '''
schemaVersion: cockpit.test/v2
kind: case
id: mockCase
target: {platform: android, targetKind: flutterApp, plane: semantic}
defaults:
  evidence: {screenshot: none, snapshot: none, failurePolicy: failStep}
$body''';

final String _mockCase = _case('''
setup:
  - stepId: degradeRelay
    mock: {file: cockpit/mocks/relay-degraded.yaml}
steps:
  - {stepId: openCart, action: {type: back}}
''');

final String _plainCase = _case('''
steps:
  - {stepId: openCart, action: {type: back}}
''');

final String _clearCase = _case('''
steps:
  - {stepId: backToRealNetwork, clearMock: {}}
''');

final class _RecordingMockAdapter implements CockpitMockAdapter {
  final List<String> calls = <String>[];
  final List<CockpitMockScenario> applied = <CockpitMockScenario>[];
  Object? applyError;
  Object? restoreError;

  @override
  Future<CockpitMockResult> apply(
    CockpitMockScenario scenario, {
    required Duration timeout,
  }) async {
    calls.add('apply:${scenario.name}');
    applied.add(scenario);
    if (applyError case final error?) throw error;
    return CockpitMockResult(
      changed: true,
      state: CockpitMockState(scenario: scenario.name),
    );
  }

  @override
  Future<CockpitMockResult> clear({required Duration timeout}) async {
    calls.add('clear');
    return const CockpitMockResult(
      changed: true,
      state: CockpitMockState.inactive,
    );
  }

  @override
  Future<CockpitMockResult> restore({required Duration timeout}) async {
    calls.add('restore');
    if (restoreError case final error?) throw error;
    return const CockpitMockResult(
      changed: false,
      state: CockpitMockState.inactive,
    );
  }
}
