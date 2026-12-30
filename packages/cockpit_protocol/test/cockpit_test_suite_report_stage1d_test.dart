import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:test/test.dart';

void main() {
  test('CockpitTestSuiteRetryReason supports opt-in failed retry', () {
    expect(
      CockpitTestSuiteRetryPolicy.standard.retryOn,
      isNot(contains(CockpitTestSuiteRetryReason.failed)),
    );
    final policy = CockpitTestSuiteRetryPolicy(
      maxAttempts: 3,
      retryOn: const <CockpitTestSuiteRetryReason>[
        CockpitTestSuiteRetryReason.failed,
      ],
    );
    final decoded = CockpitTestSuiteRetryPolicy.fromJson(
      policy.toJson(),
      path: r'$.retry',
    );
    expect(decoded.retryOn, <CockpitTestSuiteRetryReason>{
      CockpitTestSuiteRetryReason.failed,
    });
    expect(
      () => CockpitTestSuiteRetryPolicy.fromJson(const <String, Object?>{
        'retryOn': <String>['failed', 'failed'],
      }, path: r'$.retry'),
      throwsFormatException,
    );
  });

  test('CockpitTestSuiteEntry.after round-trips and validates graph', () {
    final caseA = _case('caseA');
    final caseB = _case('caseB');
    final entryA = CockpitTestSuiteEntry(
      id: 'entryA',
      source: CockpitTestSuiteInlineCaseSource(testCase: caseA),
    );
    expect(entryA.toJson().containsKey('after'), isFalse);

    final entryB = CockpitTestSuiteEntry(
      id: 'entryB',
      source: CockpitTestSuiteInlineCaseSource(testCase: caseB),
      after: const <String>['entryA'],
    );
    final suite = CockpitTestSuite(
      id: 'afterSuite',
      cases: <CockpitTestSuiteEntry>[entryA, entryB],
    );
    final roundTripped = CockpitTestSuite.fromJson(suite.toJson());
    expect(roundTripped.cases[1].after, const <String>['entryA']);

    expect(
      () => CockpitTestSuite(
        id: 'unknownAfter',
        cases: <CockpitTestSuiteEntry>[
          CockpitTestSuiteEntry(
            id: 'entryB',
            source: CockpitTestSuiteInlineCaseSource(testCase: caseB),
            after: const <String>['missing'],
          ),
        ],
      ),
      throwsFormatException,
    );

    expect(
      () => CockpitTestSuite(
        id: 'cycleAfter',
        cases: <CockpitTestSuiteEntry>[
          CockpitTestSuiteEntry(
            id: 'entryA',
            source: CockpitTestSuiteInlineCaseSource(testCase: caseA),
            dependsOn: const <String>['entryB'],
          ),
          CockpitTestSuiteEntry(
            id: 'entryB',
            source: CockpitTestSuiteInlineCaseSource(testCase: caseB),
            after: const <String>['entryA'],
          ),
        ],
      ),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('ordering graph contains a cycle'),
        ),
      ),
    );
  });

  test('CockpitTestSuiteReport supports 0-case shard reports', () {
    final suite = CockpitTestSuite(
      id: 'emptyShardSuite',
      cases: <CockpitTestSuiteEntry>[
        CockpitTestSuiteEntry(
          id: 'onlyEntry',
          source: CockpitTestSuiteInlineCaseSource(testCase: _case('onlyCase')),
        ),
      ],
    );
    final startedAt = DateTime.utc(2026, 12, 30, 12, 0, 0);
    final finishedAt = startedAt.add(const Duration(seconds: 1));
    final report = CockpitTestSuiteReport(
      projectId: 'proj_1',
      workspaceId: 'ws_1',
      runId: 'run_shard_2',
      suiteId: suite.id,
      definition: suite,
      sourceSha256: 'a' * 64,
      outcome: CockpitRunOutcome.passed,
      stability: CockpitRunStability.stable,
      startedAt: startedAt,
      finishedAt: finishedAt,
      durationMs: 1000,
      execution: suite.execution,
      reportPolicy: suite.report,
      shard: CockpitTestReportShard(index: 2, total: 2),
      cases: const <CockpitTestCaseReport>[],
    );
    final decoded = CockpitTestSuiteReport.fromJson(report.toJson());
    expect(decoded.cases, isEmpty);
    expect(decoded.outcome, CockpitRunOutcome.passed);
    expect(decoded.shard?.index, 2);
    expect(decoded.shard?.total, 2);

    expect(
      () => CockpitTestReportShard(index: 0, total: 2),
      throwsFormatException,
    );
    expect(
      () => CockpitTestReportShard(index: 3, total: 2),
      throwsFormatException,
    );
    expect(
      () => CockpitTestReportShard(index: 1, total: 0),
      throwsFormatException,
    );
  });

  test('CockpitTestAttemptReport preserves optional stability', () {
    final startedAt = DateTime.utc(2026, 12, 30, 12, 0, 0);
    final withoutStability = CockpitTestAttemptReport(
      attemptId: 'at_1',
      number: 1,
      outcome: CockpitRunOutcome.passed,
      startedAt: startedAt,
      finishedAt: startedAt,
      durationMs: 0,
      targetId: 'target_1',
    );
    expect(withoutStability.toJson().containsKey('stability'), isFalse);

    final withStability = CockpitTestAttemptReport(
      attemptId: 'at_2',
      number: 1,
      outcome: CockpitRunOutcome.passed,
      stability: CockpitTestStability.flaky,
      startedAt: startedAt,
      finishedAt: startedAt,
      durationMs: 0,
      targetId: 'target_1',
    );
    final decoded = CockpitTestAttemptReport.fromJson(
      withStability.toJson(),
      path: r'$',
    );
    expect(decoded.stability, CockpitTestStability.flaky);
  });

  test('CockpitErrorCode.timeout constant is defined', () {
    expect(CockpitErrorCode.timeout, 'timeout');
  });
}

CockpitTestCase _case(String id) => CockpitTestCase(
  id: id,
  target: CockpitTestTargetRequirements(
    platform: 'android',
    targetKind: 'flutterApp',
    plane: CockpitTestPlane.semantic,
  ),
  steps: <CockpitTestStepTemplate>[
    CockpitTestStepTemplate(
      stepId: 'step1',
      operation: CockpitTestActionOperationTemplate(
        CockpitTestActionTemplate(kind: CockpitTestActionKind.waitForUiIdle),
      ),
    ),
  ],
);
