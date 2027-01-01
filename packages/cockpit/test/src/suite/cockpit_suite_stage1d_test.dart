import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/foundation/cockpit_crash_evidence_collector.dart';
import 'package:cockpit/src/suite/cockpit_handoff_builder.dart';
import 'package:cockpit/src/suite/cockpit_suite_compiler.dart';
import 'package:cockpit/src/suite/cockpit_suite_execution_plan.dart';
import 'package:cockpit/src/suite/cockpit_suite_matrix_expander.dart';
import 'package:cockpit/src/suite/cockpit_suite_report_assembler.dart';
import 'package:cockpit/src/suite/cockpit_suite_report_merger.dart';
import 'package:cockpit/src/suite/cockpit_suite_report_renderer.dart';
import 'package:cockpit/src/suite/cockpit_suite_report_writer.dart';
import 'package:cockpit/src/suite/cockpit_suite_row_attempt_executor.dart';
import 'package:cockpit/src/suite/cockpit_suite_scheduler.dart';
import 'package:cockpit/src/test/cockpit_test_document_compiler.dart';
import 'package:cockpit/src/worker/cockpit_case_run_adapter.dart';
import 'package:cockpit/src/worker/cockpit_worker_logger.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:lon/lon.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xml/xml.dart';

void main() {
  group('CockpitSuiteMatrixExpander', () {
    test('expands only active axes and respects exclude/include', () {
      final matrix = CockpitTestMatrix(
        axes: const <String, List<Object?>>{
          'locale': <Object?>['en', 'zh'],
          'theme': <Object?>['light', 'dark'],
        },
        exclude: const <Map<String, Object?>>[
          <String, Object?>{'locale': 'zh', 'theme': 'dark'},
        ],
        maxCombinations: 16,
      );
      final rows = const CockpitSuiteMatrixExpander().expand(
        matrix,
        selectedAxes: const <String>['locale'],
      );
      expect(rows, hasLength(2));
      expect(
        rows.map((row) => row['locale']),
        containsAll(<String>['en', 'zh']),
      );
    });
  });

  group('CockpitTestDocumentCompiler suite schema parity', () {
    test('accepts retryOn failed and after in suite YAML', () {
      const yaml = '''
schemaVersion: cockpit.test/v2
kind: suite
id: paritySuite
execution:
  retry:
    maxAttempts: 2
    retryOn:
      - failed
cases:
  - id: first
    source:
      kind: inline
      case:
        schemaVersion: cockpit.test/v2
        kind: case
        id: firstCase
        target:
          platform: android
          targetKind: flutterApp
          plane: semantic
        steps:
          - stepId: idle
            action:
              type: waitForUiIdle
  - id: second
    after:
      - first
    source:
      kind: inline
      case:
        schemaVersion: cockpit.test/v2
        kind: case
        id: secondCase
        target:
          platform: android
          targetKind: flutterApp
          plane: semantic
        steps:
          - stepId: idle
            action:
              type: waitForUiIdle
''';
      final result = const CockpitTestDocumentCompiler().compile(yaml);
      expect(result.diagnostics, isEmpty);
      final suite = result.requireSuite().suite;
      expect(
        suite.execution.retry.retryOn,
        contains(CockpitTestSuiteRetryReason.failed),
      );
      expect(suite.cases[1].after, const <String>['first']);
    });
  });

  group('CockpitSuiteCompiler dependencies, after, and sharding', () {
    test('rejects dependsOn referencing an excluded case', () async {
      final suite = CockpitTestSuite(
        id: 'conflictSuite',
        excludeTags: const <String>['slow'],
        cases: <CockpitTestSuiteEntry>[
          CockpitTestSuiteEntry(
            id: 'base',
            tags: const <String>['slow'],
            source: _source('baseCase'),
          ),
          CockpitTestSuiteEntry(
            id: 'dependent',
            dependsOn: const <String>['base'],
            source: _source('depCase'),
          ),
        ],
      );
      await expectLater(
        _compile(suite),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('depends on excluded case base'),
          ),
        ),
      );
    });

    test(
      'soft after ordering does not pull excluded case or block on failure',
      () async {
        final excludedSuite = CockpitTestSuite(
          id: 'afterExcluded',
          excludeTags: const <String>['skipMe'],
          cases: <CockpitTestSuiteEntry>[
            CockpitTestSuiteEntry(
              id: 'excluded',
              tags: const <String>['skipMe'],
              source: _source('excludedCase'),
            ),
            CockpitTestSuiteEntry(
              id: 'selected',
              after: const <String>['excluded'],
              source: _source('selectedCase'),
            ),
          ],
        );
        final excludedPlan = await _compile(excludedSuite);
        final selectedNode = excludedPlan.caseNodes.singleWhere(
          (node) => node.entryId == 'selected',
        );
        expect(selectedNode.orderAfter, isEmpty);

        final orderSuite = CockpitTestSuite(
          id: 'afterOrder',
          execution: CockpitTestSuiteExecutionPolicy(maxConcurrency: 2),
          cases: <CockpitTestSuiteEntry>[
            CockpitTestSuiteEntry(id: 'first', source: _source('firstCase')),
            CockpitTestSuiteEntry(
              id: 'second',
              after: const <String>['first'],
              source: _source('secondCase'),
            ),
          ],
        );
        final orderPlan = await _compile(orderSuite);
        final executed = <String>[];
        final schedule =
            await CockpitSuiteScheduler(
              executor: _DelegateExecutor((node, attemptId, number) async {
                executed.add(node.entryId);
                if (node.entryId == 'first') {
                  return _attempt(
                    attemptId,
                    number,
                    outcome: CockpitRunOutcome.failed,
                  );
                }
                return _attempt(attemptId, number);
              }),
            ).run(
              runId: 'run_after',
              plan: orderPlan,
              cancellation: const _NeverCancel(),
            );
        expect(executed, const <String>['first', 'second']);
        final secondNode = orderPlan.caseNodes.singleWhere(
          (node) => node.entryId == 'second',
        );
        expect(
          schedule.executionFor(secondNode.nodeId).outcome,
          CockpitRunOutcome.passed,
        );
      },
    );

    test(
      'DAG-component-safe sharding keeps chains together and allows 0-case shard',
      () async {
        final suite = CockpitTestSuite(
          id: 'shardedSuite',
          matrix: CockpitTestMatrix(
            axes: const <String, List<Object?>>{
              'env': <Object?>['a', 'b'],
            },
          ),
          fixtures: <CockpitTestFixture>[
            CockpitTestFixture(id: 'fxChain', setup: _source('fxChainCase')),
            CockpitTestFixture(id: 'fxSolo', setup: _source('fxSoloCase')),
          ],
          cases: <CockpitTestSuiteEntry>[
            CockpitTestSuiteEntry(
              id: 'chainA',
              fixtures: const <String>['fxChain'],
              source: _source('chainACase'),
            ),
            CockpitTestSuiteEntry(
              id: 'chainB',
              dependsOn: const <String>['chainA'],
              source: _source('chainBCase'),
            ),
            CockpitTestSuiteEntry(
              id: 'solo',
              fixtures: const <String>['fxSolo'],
              matrixAxes: const <String>['env'],
              source: _source('soloCase'),
            ),
          ],
        );

        final shard1 = await _compile(suite, shardIndex: 1, shardCount: 2);
        final shard2 = await _compile(suite, shardIndex: 2, shardCount: 2);

        expect(shard1.shard?.index, 1);
        expect(shard2.shard?.index, 2);
        final s1Entries = shard1.caseNodes.map((n) => n.entryId).toSet();
        final s2Entries = shard2.caseNodes.map((n) => n.entryId).toSet();
        expect(s1Entries, containsAll(<String>['chainA', 'chainB']));
        expect(s2Entries.contains('chainA'), isFalse);
        expect(s2Entries.contains('chainB'), isFalse);
        expect(shard1.caseNodes.length + shard2.caseNodes.length, 4);
        final s1Fixtures = shard1.attemptNodes
            .where((node) => node.kind == CockpitSuitePlanNodeKind.fixtureSetup)
            .map((node) => node.entryId)
            .toSet();
        final s2Fixtures = shard2.attemptNodes
            .where((node) => node.kind == CockpitSuitePlanNodeKind.fixtureSetup)
            .map((node) => node.entryId)
            .toSet();
        expect(s1Fixtures, contains('chainA'));
        expect(s1Fixtures, isNot(contains('solo')));
        expect(s2Fixtures, const <String>{'solo'});

        final emptyShard = await _compile(suite, shardIndex: 5, shardCount: 5);
        expect(emptyShard.nodes, isEmpty);
        expect(emptyShard.shard?.index, 5);
        expect(emptyShard.shard?.total, 5);

        final schedule =
            await CockpitSuiteScheduler(
              executor: _DelegateExecutor(
                (node, attemptId, number) async => _attempt(attemptId, number),
              ),
            ).run(
              runId: 'run_empty_shard',
              plan: emptyShard,
              cancellation: const _NeverCancel(),
            );
        final now = DateTime.utc(2026, 12, 30, 12, 0);
        final report = const CockpitSuiteReportAssembler().assemble(
          projectId: 'proj_1',
          workspaceId: 'ws_1',
          runId: 'run_empty_shard',
          plan: emptyShard,
          schedule: schedule,
          startedAt: now,
          finishedAt: now,
        );
        expect(report.cases, isEmpty);
        expect(report.outcome, CockpitRunOutcome.passed);
        expect(report.shard?.index, 5);
        final parsed = XmlDocument.parse(
          const CockpitSuiteReportRenderer().junit(report),
        );
        expect(parsed.rootElement.getAttribute('tests'), '0');

        await expectLater(
          _compile(suite, shardIndex: 1),
          throwsFormatException,
        );
      },
    );
  });

  group(
    'Scheduler retry, step stability, clock skew, and exception causes',
    () {
      test(
        'retries non-retryable assertion failure when failed reason opted in',
        () async {
          final suite = CockpitTestSuite(
            id: 'retryFailedSuite',
            execution: CockpitTestSuiteExecutionPolicy(
              retry: CockpitTestSuiteRetryPolicy(
                maxAttempts: 2,
                retryOn: const <CockpitTestSuiteRetryReason>[
                  CockpitTestSuiteRetryReason.failed,
                ],
              ),
            ),
            cases: <CockpitTestSuiteEntry>[
              CockpitTestSuiteEntry(id: 'only', source: _source('onlyCase')),
            ],
          );
          final plan = await _compile(suite);
          var calls = 0;
          final schedule =
              await CockpitSuiteScheduler(
                executor: _DelegateExecutor((node, attemptId, number) async {
                  calls += 1;
                  if (number == 1) {
                    return _attempt(
                      attemptId,
                      number,
                      outcome: CockpitRunOutcome.failed,
                      code: CockpitErrorCode.assertionFailed,
                      message: 'Text mismatch',
                      retryable: false,
                    );
                  }
                  return _attempt(attemptId, number);
                }),
              ).run(
                runId: 'run_retry_failed',
                plan: plan,
                cancellation: const _NeverCancel(),
              );
          expect(calls, 2);
          final execution = schedule.executions.single;
          expect(execution.outcome, CockpitRunOutcome.passed);
          expect(execution.stability, CockpitRunStability.flaky);
        },
      );

      test(
        'propagates step-level flaky stability and clamps clock skew',
        () async {
          final suite = CockpitTestSuite(
            id: 'flakyStepSuite',
            cases: <CockpitTestSuiteEntry>[
              CockpitTestSuiteEntry(id: 'only', source: _source('onlyCase')),
            ],
          );
          final plan = await _compile(suite);
          final t1 = DateTime.utc(2026, 12, 30, 12, 0, 10);
          final t0 = DateTime.utc(2026, 12, 30, 12, 0, 5);
          final clock = <DateTime>[t1, t1, t0, t0, t0, t0];
          var tick = 0;
          DateTime now() => clock[(tick++).clamp(0, clock.length - 1)];

          final schedule =
              await CockpitSuiteScheduler(
                executor: CockpitSuiteRowAttemptExecutor(
                  plan: plan,
                  utcNow: now,
                  delegate: _DelegateExecutor((node, attemptId, number) async {
                    return _attempt(
                      attemptId,
                      number,
                      stability: node.kind == CockpitSuitePlanNodeKind.testCase
                          ? CockpitTestStability.flaky
                          : null,
                    );
                  }),
                ),
                utcNow: now,
              ).run(
                runId: 'run_flaky_step',
                plan: plan,
                cancellation: const _NeverCancel(),
              );
          final report = const CockpitSuiteReportAssembler().assemble(
            projectId: 'proj_1',
            workspaceId: 'ws_1',
            runId: 'run_flaky_step',
            plan: plan,
            schedule: schedule,
            startedAt: t1,
            finishedAt: t0,
          );
          expect(report.durationMs, 0);
          expect(report.stability, CockpitRunStability.flaky);
          expect(report.counts.flaky, 1);
          expect(
            report.cases.single.attempts.single.stability,
            CockpitTestStability.flaky,
          );
        },
      );

      test(
        'preserves exception type and concise message on executor failure',
        () async {
          final suite = CockpitTestSuite(
            id: 'errorCauseSuite',
            cases: <CockpitTestSuiteEntry>[
              CockpitTestSuiteEntry(id: 'boom', source: _source('boomCase')),
            ],
          );
          final plan = await _compile(suite);
          final schedule =
              await CockpitSuiteScheduler(
                executor: _DelegateExecutor(
                  (node, attemptId, number) async =>
                      throw StateError('adb socket closed unexpectedly'),
                ),
              ).run(
                runId: 'run_boom',
                plan: plan,
                cancellation: const _NeverCancel(),
              );
          final message = schedule
              .executions
              .single
              .attempts
              .single
              .failure!
              .primary
              .message;
          expect(message, contains('StateError'));
          expect(message, contains('adb socket closed unexpectedly'));
        },
      );
    },
  );

  group('Report assembler, renderer, writer, merger, and handoff', () {
    test(
      'assembler handles suite failure even when all cases passed',
      () async {
        final suite = CockpitTestSuite(
          id: 'suiteFailurePassedCases',
          cases: <CockpitTestSuiteEntry>[
            CockpitTestSuiteEntry(id: 'ok', source: _source('okCase')),
          ],
        );
        final plan = await _compile(suite);
        final schedule =
            await CockpitSuiteScheduler(
              executor: _DelegateExecutor(
                (node, attemptId, number) async => _attempt(attemptId, number),
              ),
            ).run(
              runId: 'run_suite_fail',
              plan: plan,
              cancellation: const _NeverCancel(),
            );
        final now = DateTime.utc(2026, 12, 30, 12, 0);
        final report = const CockpitSuiteReportAssembler().assemble(
          projectId: 'proj_1',
          workspaceId: 'ws_1',
          runId: 'run_suite_fail',
          plan: plan,
          schedule: schedule,
          startedAt: now,
          finishedAt: now,
          failure: CockpitFailure(
            primary: CockpitApiError(
              code: 'suiteExecutionInternalError',
              category: CockpitErrorCategory.internal,
              message: 'Scheduler crashed after cases finished.',
              retryable: false,
              responsibleLayer: CockpitResponsibleLayer.worker,
            ),
          ),
        );
        expect(report.outcome, CockpitRunOutcome.internalError);
        final junit = const CockpitSuiteReportRenderer().junit(report);
        expect(junit, contains('[suite failure]'));
        expect(junit, isNot(contains('[suite cleanup]')));
        expect(
          XmlDocument.parse(junit).rootElement.getAttribute('errors'),
          '1',
        );
      },
    );

    test(
      'renderer strips illegal XML chars, handles missing artifacts, and renders GitHub CI output',
      () async {
        final suite = CockpitTestSuite(
          id: 'renderSuite',
          cases: <CockpitTestSuiteEntry>[
            CockpitTestSuiteEntry(
              id: 'failCase',
              source: _source('failCaseDoc'),
            ),
            CockpitTestSuiteEntry(
              id: 'skipCase',
              source: _source('skipCaseDoc'),
            ),
            CockpitTestSuiteEntry(
              id: 'flakyCase',
              source: _source('flakyCaseDoc'),
            ),
          ],
        );
        final now = DateTime.utc(2026, 12, 30, 12, 0);
        final failCase = CockpitTestCaseReport(
          entryId: 'failCase',
          caseId: 'failCaseDoc',
          definition: _testCase('failCaseDoc'),
          sourceSha256: 'b' * 64,
          outcome: CockpitRunOutcome.failed,
          stability: CockpitRunStability.stable,
          targetId: 'android_1',
          attempts: <CockpitTestAttemptReport>[
            CockpitTestAttemptReport(
              attemptId: 'at_fail',
              number: 1,
              outcome: CockpitRunOutcome.failed,
              startedAt: now,
              finishedAt: now.add(const Duration(milliseconds: 250)),
              durationMs: 250,
              targetId: 'android_1',
              failure: CockpitFailure(
                primary: CockpitApiError(
                  code: CockpitErrorCode.assertionFailed,
                  category: CockpitErrorCategory.assertion,
                  message: '\x1b[31mBoom\x00\x08 | line1\nline2\x1b[0m',
                  retryable: false,
                  responsibleLayer: CockpitResponsibleLayer.worker,
                  redactedDetails: const <String, Object?>{
                    'stepId': 'tapSubmit',
                    'selector': 'key:submit_btn',
                    'location': <String, Object?>{
                      'path': 'e2e/login.yaml',
                      'line': 42,
                    },
                  },
                ),
              ),
            ),
          ],
        );
        final skipCase = CockpitTestCaseReport(
          entryId: 'skipCase',
          caseId: 'skipCaseDoc',
          definition: _testCase('skipCaseDoc'),
          sourceSha256: 'c' * 64,
          outcome: CockpitRunOutcome.skipped,
          stability: CockpitRunStability.stable,
          targetId: 'android_1',
        );
        final flakyCase = CockpitTestCaseReport(
          entryId: 'flakyCase',
          caseId: 'flakyCaseDoc',
          definition: _testCase('flakyCaseDoc'),
          sourceSha256: 'd' * 64,
          outcome: CockpitRunOutcome.passed,
          stability: CockpitRunStability.flaky,
          targetId: 'android_1',
          attempts: <CockpitTestAttemptReport>[
            CockpitTestAttemptReport(
              attemptId: 'at_flaky',
              number: 1,
              outcome: CockpitRunOutcome.passed,
              stability: CockpitTestStability.flaky,
              startedAt: now,
              finishedAt: now,
              durationMs: 0,
              targetId: 'android_1',
            ),
          ],
        );
        final report = CockpitTestSuiteReport(
          projectId: 'proj_1',
          workspaceId: 'ws_1',
          runId: 'run_render',
          suiteId: suite.id,
          definition: suite,
          sourceSha256: 'a' * 64,
          outcome: CockpitRunOutcome.failed,
          stability: CockpitRunStability.flaky,
          startedAt: now,
          finishedAt: now.add(const Duration(seconds: 1)),
          durationMs: 1000,
          execution: suite.execution,
          reportPolicy: suite.report,
          shard: CockpitTestReportShard(index: 1, total: 3),
          cases: <CockpitTestCaseReport>[failCase, skipCase, flakyCase],
        );
        const renderer = CockpitSuiteReportRenderer();
        final junit = renderer.junit(report);
        expect(junit, isNot(contains('\x1b')));
        expect(junit, isNot(contains('\x00')));
        expect(junit, isNot(contains('\x08')));
        expect(junit, contains('stepId: tapSubmit'));
        expect(junit, contains('selector: key:submit_btn'));
        expect(junit, contains('cockpit.shard" value="1/3"'));
        expect(junit, contains('<skipped message="'));
        expect(junit, contains('name="flaky" value="true"'));
        XmlDocument.parse(junit);

        final annotations = renderer.renderGitHubAnnotations(report);
        expect(
          annotations,
          contains('::error file=e2e/login.yaml,line=42,title='),
        );
        expect(annotations, contains('%0Aline2'));
        expect(annotations, contains('::warning title='));

        final stepSummary = renderer.renderGitHubStepSummary(report);
        expect(stepSummary, contains('`1/3`'));
        expect(stepSummary, contains(r'\|'));
        expect(stepSummary, contains('`tapSubmit`'));

        final bundle = CockpitTestReportBundle(
          generatedAt: now,
          report: report,
          executions: <CockpitTestReportExecution>[
            CockpitTestReportExecution(
              role: CockpitTestReportExecutionRole.testCase,
              entryId: 'failCase',
              attemptNumber: 1,
              result: CockpitTestAttemptResult(
                context: CockpitTestRunContext(
                  projectId: 'proj_1',
                  workspaceId: 'ws_1',
                  runId: 'run_render',
                  caseId: 'failCaseDoc',
                  attemptId: 'at_fail',
                  engineVersion: '5.0.0',
                ),
                lifecycle: CockpitTestLifecycle.completed,
                outcome: CockpitTestOutcome.failed,
                stability: CockpitTestStability.stable,
                startedAt: now,
                finishedAt: now,
                durationMs: 0,
                targetId: 'android_1',
                platform: 'android',
                requestedPlane: CockpitTestPlane.semantic,
                steps: <CockpitTestStepResult>[
                  CockpitTestStepResult(
                    stepId: 'tapSubmit',
                    executionId: 'exec_1',
                    section: 'main',
                    status: CockpitTestStepStatus.passed,
                    startedAt: now,
                    durationMs: 0,
                    evidence: const <String>['ev_1'],
                  ),
                ],
                primaryError: CockpitTestError(
                  code: CockpitTestErrorCode.assertionFailed,
                  message: 'Boom',
                ),
              ),
              artifacts: <CockpitTestReportArtifact>[
                CockpitTestReportArtifact(
                  evidenceId: 'ev_1',
                  resourceId: 'res_1',
                  attemptId: 'at_fail',
                  stepExecutionId: 'exec_1',
                  kind: 'screenshot',
                  relativePath: 'cases/001-fail/screenshots/001.png',
                  mediaType: 'image/png',
                  sizeBytes: 4,
                  sha256: 'e' * 64,
                  createdAt: now,
                ),
              ],
            ),
          ],
        );
        expect(() => renderer.eventsJsonl(bundle), returnsNormally);
        expect(() => renderer.html(bundle), returnsNormally);
      },
    );

    test(
      'CockpitSuiteReportWriter cleans temp files on copy failure',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'cockpit_writer_',
        );
        addTearDown(() => tempDir.delete(recursive: true));
        final suite = CockpitTestSuite(
          id: 'writerSuite',
          cases: <CockpitTestSuiteEntry>[
            CockpitTestSuiteEntry(id: 'only', source: _source('onlyCase')),
          ],
        );
        final now = DateTime.utc(2026, 12, 30, 12, 0);
        final report = CockpitTestSuiteReport(
          projectId: 'proj_1',
          workspaceId: 'ws_1',
          runId: 'run_writer',
          suiteId: suite.id,
          definition: suite,
          sourceSha256: 'a' * 64,
          outcome: CockpitRunOutcome.passed,
          stability: CockpitRunStability.stable,
          startedAt: now,
          finishedAt: now,
          durationMs: 0,
          execution: suite.execution,
          reportPolicy: suite.report,
          cases: <CockpitTestCaseReport>[
            CockpitTestCaseReport(
              entryId: 'only',
              caseId: 'onlyCase',
              definition: _testCase('onlyCase'),
              sourceSha256: 'b' * 64,
              outcome: CockpitRunOutcome.passed,
              stability: CockpitRunStability.stable,
              targetId: 't1',
              attempts: <CockpitTestAttemptReport>[_attempt('at_1', 1)],
            ),
          ],
        );
        final runRoot = p.join(tempDir.path, 'out');
        await expectLater(
          const CockpitSuiteReportWriter().write(
            report: report,
            runRoot: runRoot,
            sourceRunRoot: tempDir.path,
            artifactResources: <CockpitArtifactResource>[
              CockpitArtifactResource(
                artifactId: 'art_1',
                workspaceId: 'ws_1',
                runId: 'run_writer',
                attemptId: 'at_1',
                kind: 'attempt.manifest',
                relativePath: 'missing/manifest.json',
                mediaType: 'application/json',
                sizeBytes: 10,
                sha256: '0' * 64,
                createdAt: now,
                downloadUrl: '/api/v2/runs/run_writer/artifacts/art_1',
              ),
            ],
          ),
          throwsA(isA<Object>()),
        );
        final leftoverTmp = Directory(tempDir.path)
            .listSync(recursive: true)
            .where((entity) => entity.path.endsWith('.tmp'));
        expect(leftoverTmp, isEmpty);
      },
    );

    test(
      'CockpitSuiteReportWriter emits redacted handoff files and crash evidence on failure',
      () async {
        const canarySecret = 'writer-handoff-secret-443322';
        final tempDir = await Directory.systemTemp.createTemp(
          'cockpit_writer_handoff_',
        );
        addTearDown(() => tempDir.delete(recursive: true));
        final crashDir = Directory(p.join(tempDir.path, 'crashes'))
          ..createSync();
        File(
          p.join(crashDir.path, 'demo_app-2026-12-30.ips'),
        ).writeAsStringSync(
          '{"app_name":"demo_app"}\n'
          '{"procName":"demo_app","exception":{"type":"EXC_CRASH","signal":"SIGABRT"},'
          '"termination":{"indicator":"Abort trap: 6"},"faultingThread":0}',
        );
        final suite = CockpitTestSuite(
          id: 'writerFailSuite',
          cases: <CockpitTestSuiteEntry>[
            CockpitTestSuiteEntry(id: 'login', source: _source('loginCase')),
          ],
        );
        final now = DateTime.utc(2026, 12, 30, 12, 0);
        final report = CockpitTestSuiteReport(
          projectId: 'proj_1',
          workspaceId: 'ws_1',
          runId: 'run_fail_writer',
          suiteId: suite.id,
          definition: suite,
          sourceSha256: 'a' * 64,
          outcome: CockpitRunOutcome.failed,
          stability: CockpitRunStability.stable,
          startedAt: now.subtract(const Duration(minutes: 5)),
          finishedAt: now,
          durationMs: 120,
          execution: suite.execution,
          reportPolicy: suite.report,
          environment: const <String, Object?>{
            'platform': 'macos',
            'appId': 'demo_app',
            'world': 'seeded',
          },
          cases: <CockpitTestCaseReport>[
            CockpitTestCaseReport(
              entryId: 'login',
              caseId: 'loginCase',
              definition: _testCase('loginCase'),
              sourceSha256: 'b' * 64,
              outcome: CockpitRunOutcome.failed,
              stability: CockpitRunStability.stable,
              targetId: 'macos-macos',
              attempts: <CockpitTestAttemptReport>[
                CockpitTestAttemptReport(
                  attemptId: 'at_fail',
                  number: 1,
                  outcome: CockpitRunOutcome.failed,
                  startedAt: now,
                  finishedAt: now,
                  durationMs: 120,
                  targetId: 'macos-macos',
                  failure: CockpitFailure(
                    primary: CockpitApiError(
                      code: CockpitErrorCode.assertionFailed,
                      category: CockpitErrorCategory.assertion,
                      message: 'Failed with $canarySecret',
                      retryable: false,
                      responsibleLayer: CockpitResponsibleLayer.worker,
                    ),
                  ),
                ),
              ],
            ),
          ],
        );
        final redactor = CockpitWorkerLogRedactor()
          ..registerSensitiveValue(canarySecret);
        final collector = CockpitCrashEvidenceCollector(
          runCommand: (_, _) async => ProcessResult(0, 0, '', ''),
        );
        final crashSummaries = await collector.collectPlatformCrashSummaries(
          platform: 'macos',
          appIdentifier: 'demo_app',
          searchDirectories: <String>[crashDir.path],
        );
        final runRoot = p.join(tempDir.path, 'out');
        final files =
            await CockpitSuiteReportWriter(
              crashEvidenceCollector: collector,
            ).write(
              report: report,
              runRoot: runRoot,
              sourceRunRoot: tempDir.path,
              artifactResources: const <CockpitArtifactResource>[],
              redactor: redactor,
              crashSummaries: crashSummaries,
              reproduceCommand: 'cockpit verify --suite writer.suite.yaml',
            );

        expect(files.handoffLonPath, isNotNull);
        expect(files.handoffJsonPath, isNotNull);
        final lonText = File(files.handoffLonPath!).readAsStringSync();
        final jsonText = File(files.handoffJsonPath!).readAsStringSync();
        expect(lonText, isNot(contains(canarySecret)));
        expect(jsonText, isNot(contains(canarySecret)));
        expect(jsonText, contains('[REDACTED]'));
        expect(jsonText, contains('SIGABRT'));
        expect(jsonText, contains('seeded'));
        final manifest = CockpitTestReportBundleManifest.fromJson(
          jsonDecode(File(files.manifestPath).readAsStringSync()),
        );
        final kindsByPath = <String, String>{
          for (final file in manifest.files) file.relativePath: file.kind,
        };
        expect(kindsByPath['handoff.lon'], 'report.handoff.lon');
        expect(kindsByPath['handoff.json'], 'report.handoff.json');
      },
    );

    test(
      'CockpitSuiteReportMerger merges shard directories and validates coverage',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('cockpit_merge_');
        addTearDown(() => tempDir.delete(recursive: true));
        final suite = CockpitTestSuite(
          id: 'mergeSuite',
          cases: <CockpitTestSuiteEntry>[
            CockpitTestSuiteEntry(id: 'c1', source: _source('c1Doc')),
            CockpitTestSuiteEntry(id: 'c2', source: _source('c2Doc')),
          ],
        );
        final start = DateTime.utc(2026, 12, 30, 12, 0, 0);
        final shard1 = CockpitTestSuiteReport(
          projectId: 'proj_1',
          workspaceId: 'ws_1',
          runId: 'run_s1',
          suiteId: suite.id,
          definition: suite,
          sourceSha256: 'e' * 64,
          outcome: CockpitRunOutcome.passed,
          stability: CockpitRunStability.stable,
          startedAt: start,
          finishedAt: start.add(const Duration(seconds: 2)),
          durationMs: 2000,
          execution: suite.execution,
          reportPolicy: suite.report,
          shard: CockpitTestReportShard(index: 1, total: 3),
          cases: <CockpitTestCaseReport>[
            CockpitTestCaseReport(
              entryId: 'c1',
              caseId: 'c1Doc',
              definition: _testCase('c1Doc'),
              sourceSha256: '1' * 64,
              outcome: CockpitRunOutcome.passed,
              stability: CockpitRunStability.stable,
              targetId: 't1',
              attempts: <CockpitTestAttemptReport>[_attempt('at_c1', 1)],
            ),
          ],
        );
        final shard2 = CockpitTestSuiteReport(
          projectId: 'proj_1',
          workspaceId: 'ws_1',
          runId: 'run_s2',
          suiteId: suite.id,
          definition: suite,
          sourceSha256: 'e' * 64,
          outcome: CockpitRunOutcome.failed,
          stability: CockpitRunStability.stable,
          startedAt: start.add(const Duration(seconds: 1)),
          finishedAt: start.add(const Duration(seconds: 5)),
          durationMs: 4000,
          execution: suite.execution,
          reportPolicy: suite.report,
          shard: CockpitTestReportShard(index: 2, total: 3),
          cases: <CockpitTestCaseReport>[
            CockpitTestCaseReport(
              entryId: 'c2',
              caseId: 'c2Doc',
              definition: _testCase('c2Doc'),
              sourceSha256: '2' * 64,
              outcome: CockpitRunOutcome.failed,
              stability: CockpitRunStability.stable,
              targetId: 't1',
              attempts: <CockpitTestAttemptReport>[
                _attempt(
                  'at_c2',
                  1,
                  outcome: CockpitRunOutcome.failed,
                  code: CockpitErrorCode.timeout,
                  message: 'Timed out waiting',
                ),
              ],
            ),
          ],
        );
        final shard3 = CockpitTestSuiteReport(
          projectId: 'proj_1',
          workspaceId: 'ws_1',
          runId: 'run_s3',
          suiteId: suite.id,
          definition: suite,
          sourceSha256: 'e' * 64,
          outcome: CockpitRunOutcome.passed,
          stability: CockpitRunStability.stable,
          startedAt: start,
          finishedAt: start.add(const Duration(seconds: 1)),
          durationMs: 1000,
          execution: suite.execution,
          reportPolicy: suite.report,
          shard: CockpitTestReportShard(index: 3, total: 3),
          cases: const <CockpitTestCaseReport>[],
        );

        expect(
          () => const CockpitSuiteReportMerger().merge(<CockpitTestSuiteReport>[
            shard1,
            shard2,
          ]),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains('3/3'),
            ),
          ),
        );
        expect(
          () => const CockpitSuiteReportMerger().merge(<CockpitTestSuiteReport>[
            shard1,
            shard1,
            shard2,
          ]),
          throwsFormatException,
        );

        final dir1 = Directory(p.join(tempDir.path, 's1'))..createSync();
        final dir2 = Directory(p.join(tempDir.path, 's2'))..createSync();
        final dir3 = Directory(p.join(tempDir.path, 's3'))..createSync();
        final outDir = Directory(p.join(tempDir.path, 'merged'));
        File(p.join(dir1.path, 'report.json')).writeAsStringSync(
          jsonEncode(
            CockpitTestReportBundle(
              generatedAt: shard1.finishedAt,
              report: shard1,
              executions: const <CockpitTestReportExecution>[],
            ).toJson(),
          ),
        );
        File(
          p.join(dir2.path, 'report.json'),
        ).writeAsStringSync(jsonEncode(shard2.toJson()));
        File(
          p.join(dir3.path, 'report.json'),
        ).writeAsStringSync(jsonEncode(shard3.toJson()));

        final merged = await const CockpitSuiteReportMerger().mergeDirectories(
          <Directory>[dir1, dir2, dir3],
          outDir,
          writeGitHubStepSummary: true,
        );
        expect(merged.counts.total, 2);
        expect(merged.counts.passed, 1);
        expect(merged.counts.failed, 1);
        expect(merged.outcome, CockpitRunOutcome.failed);
        expect(merged.durationMs, 5000);
        expect(merged.shard, isNull);
        for (final fileName in const <String>[
          'report.json',
          'junit.xml',
          'index.html',
          'summary.md',
          'github-step-summary.md',
        ]) {
          expect(File(p.join(outDir.path, fileName)).existsSync(), isTrue);
        }
        final parsedBundle = CockpitTestReportBundle.fromJson(
          jsonDecode(
            File(p.join(outDir.path, 'report.json')).readAsStringSync(),
          ),
        );
        expect(parsedBundle.report.counts.total, 2);
      },
    );

    test(
      'CockpitSuiteReportMerger preserves artifacts and executions from all shards',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'cockpit_merge_artifacts_',
        );
        addTearDown(() => tempDir.delete(recursive: true));
        final now = DateTime.utc(2026, 12, 30, 12, 0, 0);
        final suite = CockpitTestSuite(
          id: 'artifactSuite',
          cases: <CockpitTestSuiteEntry>[
            CockpitTestSuiteEntry(id: 'c1', source: _source('c1Doc')),
            CockpitTestSuiteEntry(id: 'c2', source: _source('c2Doc')),
          ],
        );

        CockpitTestReportBundle buildShardBundle({
          required int shardIndex,
          required String runId,
          required String entryId,
          required String caseId,
          required String attemptId,
          required String artifactId,
          required String sha,
          required String resourceId,
          required String relativePath,
        }) {
          final report = CockpitTestSuiteReport(
            projectId: 'proj_1',
            workspaceId: 'ws_1',
            runId: runId,
            suiteId: suite.id,
            definition: suite,
            sourceSha256: 'e' * 64,
            outcome: CockpitRunOutcome.passed,
            stability: CockpitRunStability.stable,
            startedAt: now,
            finishedAt: now.add(const Duration(seconds: 1)),
            durationMs: 1000,
            execution: suite.execution,
            reportPolicy: suite.report,
            shard: CockpitTestReportShard(index: shardIndex, total: 2),
            cases: <CockpitTestCaseReport>[
              CockpitTestCaseReport(
                entryId: entryId,
                caseId: caseId,
                definition: _testCase(caseId),
                sourceSha256: sha,
                outcome: CockpitRunOutcome.passed,
                stability: CockpitRunStability.stable,
                targetId: 't1',
                attempts: <CockpitTestAttemptReport>[_attempt(attemptId, 1)],
              ),
            ],
            artifacts: <CockpitArtifactReference>[
              CockpitArtifactReference(
                artifactId: artifactId,
                runId: runId,
                sha256: sha,
              ),
            ],
          );
          final execution = CockpitTestReportExecution(
            role: CockpitTestReportExecutionRole.testCase,
            entryId: entryId,
            attemptNumber: 1,
            result: CockpitTestAttemptResult(
              context: CockpitTestRunContext(
                projectId: 'proj_1',
                workspaceId: 'ws_1',
                runId: runId,
                caseId: caseId,
                attemptId: attemptId,
                engineVersion: '5.0.0',
              ),
              lifecycle: CockpitTestLifecycle.completed,
              outcome: CockpitTestOutcome.passed,
              stability: CockpitTestStability.stable,
              startedAt: now,
              finishedAt: now,
              durationMs: 0,
              targetId: 't1',
              platform: 'macos',
              requestedPlane: CockpitTestPlane.semantic,
              steps: const <CockpitTestStepResult>[],
            ),
            artifacts: <CockpitTestReportArtifact>[
              CockpitTestReportArtifact(
                evidenceId: 'ev_$shardIndex',
                resourceId: resourceId,
                attemptId: attemptId,
                kind: 'screenshot',
                relativePath: relativePath,
                mediaType: 'image/png',
                sizeBytes: 12,
                sha256: sha,
                createdAt: now,
              ),
            ],
          );
          return CockpitTestReportBundle(
            generatedAt: now,
            report: report,
            executions: <CockpitTestReportExecution>[execution],
          );
        }

        final b1 = buildShardBundle(
          shardIndex: 1,
          runId: 'run_s1',
          entryId: 'c1',
          caseId: 'c1Doc',
          attemptId: 'at_1',
          artifactId: 'art_shared',
          sha: '1' * 64,
          resourceId: 'res_1',
          relativePath: 'cases/c1/shot.png',
        );
        final b2 = buildShardBundle(
          shardIndex: 2,
          runId: 'run_s2',
          entryId: 'c2',
          caseId: 'c2Doc',
          attemptId: 'at_2',
          artifactId: 'art_shared',
          sha: '2' * 64,
          resourceId: 'res_2',
          relativePath: 'cases/c2/shot.png',
        );

        final dir1 = Directory(p.join(tempDir.path, 's1'))..createSync();
        final dir2 = Directory(p.join(tempDir.path, 's2'))..createSync();
        final outDir = Directory(p.join(tempDir.path, 'out'));
        File(
          p.join(dir1.path, 'report.json'),
        ).writeAsStringSync(jsonEncode(b1.toJson()));
        File(
          p.join(dir2.path, 'report.json'),
        ).writeAsStringSync(jsonEncode(b2.toJson()));

        final merged = await const CockpitSuiteReportMerger().mergeDirectories(
          <Directory>[dir1, dir2],
          outDir,
          runId: 'run_merged',
        );
        expect(merged.artifacts, hasLength(2));
        expect(merged.artifacts.every((a) => a.runId == 'run_merged'), isTrue);
        expect(merged.artifacts.map((a) => a.sha256).toSet(), <String>{
          '1' * 64,
          '2' * 64,
        });
        final bundle = CockpitTestReportBundle.fromJson(
          jsonDecode(
            File(p.join(outDir.path, 'report.json')).readAsStringSync(),
          ),
        );
        expect(bundle.executions, hasLength(2));
        expect(
          bundle.executions.map((e) => e.result.context.attemptId).toSet(),
          <String>{'at_1', 'at_2'},
        );
        expect(
          bundle.executions.every(
            (e) => e.result.context.runId == 'run_merged',
          ),
          isTrue,
        );
      },
    );

    test(
      'CockpitSuiteReportMerger.mergeDirectories copies physical shard artifacts and blocks symlink escapes',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'cockpit_merge_copy_',
        );
        addTearDown(() => tempDir.delete(recursive: true));
        final now = DateTime.utc(2026, 12, 30, 12, 0, 0);
        final suite = CockpitTestSuite(
          id: 'copySuite',
          cases: <CockpitTestSuiteEntry>[
            CockpitTestSuiteEntry(id: 'c1', source: _source('c1Doc')),
            CockpitTestSuiteEntry(id: 'c2', source: _source('c2Doc')),
          ],
        );

        CockpitTestReportBundle buildBundle({
          required int shardIndex,
          required String runId,
          required String entryId,
          required String caseId,
          required String attemptId,
          required String relativePath,
          required int sizeBytes,
          required String sha,
        }) {
          final report = CockpitTestSuiteReport(
            projectId: 'proj_1',
            workspaceId: 'ws_1',
            runId: runId,
            suiteId: suite.id,
            definition: suite,
            sourceSha256: 'e' * 64,
            outcome: CockpitRunOutcome.passed,
            stability: CockpitRunStability.stable,
            startedAt: now,
            finishedAt: now.add(const Duration(seconds: 1)),
            durationMs: 1000,
            execution: suite.execution,
            reportPolicy: suite.report,
            shard: CockpitTestReportShard(index: shardIndex, total: 2),
            cases: <CockpitTestCaseReport>[
              CockpitTestCaseReport(
                entryId: entryId,
                caseId: caseId,
                definition: _testCase(caseId),
                sourceSha256: sha,
                outcome: CockpitRunOutcome.passed,
                stability: CockpitRunStability.stable,
                targetId: 't1',
                attempts: <CockpitTestAttemptReport>[_attempt(attemptId, 1)],
              ),
            ],
          );
          return CockpitTestReportBundle(
            generatedAt: now,
            report: report,
            executions: <CockpitTestReportExecution>[
              CockpitTestReportExecution(
                role: CockpitTestReportExecutionRole.testCase,
                entryId: entryId,
                attemptNumber: 1,
                result: CockpitTestAttemptResult(
                  context: CockpitTestRunContext(
                    projectId: 'proj_1',
                    workspaceId: 'ws_1',
                    runId: runId,
                    caseId: caseId,
                    attemptId: attemptId,
                    engineVersion: '5.0.0',
                  ),
                  lifecycle: CockpitTestLifecycle.completed,
                  outcome: CockpitTestOutcome.passed,
                  stability: CockpitTestStability.stable,
                  startedAt: now,
                  finishedAt: now,
                  durationMs: 0,
                  targetId: 't1',
                  platform: 'macos',
                  requestedPlane: CockpitTestPlane.semantic,
                  steps: const <CockpitTestStepResult>[],
                ),
                artifacts: <CockpitTestReportArtifact>[
                  CockpitTestReportArtifact(
                    evidenceId: 'ev_$shardIndex',
                    resourceId: 'res_$shardIndex',
                    attemptId: attemptId,
                    kind: 'screenshot',
                    relativePath: relativePath,
                    mediaType: 'image/png',
                    sizeBytes: sizeBytes,
                    sha256: sha,
                    createdAt: now,
                  ),
                ],
              ),
            ],
          );
        }

        final dir1 = Directory(p.join(tempDir.path, 's1'))..createSync();
        final dir2 = Directory(p.join(tempDir.path, 's2'))..createSync();
        final outDir = Directory(p.join(tempDir.path, 'out'));
        final png1 = <int>[137, 80, 78, 71, 13, 10, 26, 10, 1, 2, 3, 4];
        final png2 = <int>[137, 80, 78, 71, 13, 10, 26, 10, 9, 8, 7, 6];
        File(p.join(dir1.path, 'cases', 'c1', 'shot.png'))
          ..createSync(recursive: true)
          ..writeAsBytesSync(png1);
        File(p.join(dir2.path, 'cases', 'c2', 'nested', 'shot.png'))
          ..createSync(recursive: true)
          ..writeAsBytesSync(png2);

        final b1 = buildBundle(
          shardIndex: 1,
          runId: 'run_s1',
          entryId: 'c1',
          caseId: 'c1Doc',
          attemptId: 'at_1',
          relativePath: 'cases/c1/shot.png',
          sizeBytes: png1.length,
          sha: '1' * 64,
        );
        final b2 = buildBundle(
          shardIndex: 2,
          runId: 'run_s2',
          entryId: 'c2',
          caseId: 'c2Doc',
          attemptId: 'at_2',
          relativePath: 'cases/c2/nested/shot.png',
          sizeBytes: png2.length,
          sha: '2' * 64,
        );
        File(
          p.join(dir1.path, 'report.json'),
        ).writeAsStringSync(jsonEncode(b1.toJson()));
        File(
          p.join(dir2.path, 'report.json'),
        ).writeAsStringSync(jsonEncode(b2.toJson()));

        await const CockpitSuiteReportMerger().mergeDirectories(
          <Directory>[dir1, dir2],
          outDir,
          runId: 'run_merged',
        );

        final copied1 = File(p.join(outDir.path, 'cases', 'c1', 'shot.png'));
        final copied2 = File(
          p.join(outDir.path, 'cases', 'c2', 'nested', 'shot.png'),
        );
        expect(copied1.readAsBytesSync(), png1);
        expect(copied2.readAsBytesSync(), png2);
        final html = File(p.join(outDir.path, 'index.html')).readAsStringSync();
        expect(html, contains('cases/c1/shot.png'));
        expect(html, contains('cases/c2/nested/shot.png'));

        // Same-directory merge stays idempotent without corrupting artifacts.
        await const CockpitSuiteReportMerger().mergeDirectories(
          <Directory>[outDir],
          outDir,
          runId: 'run_merged',
        );
        expect(copied1.readAsBytesSync(), png1);

        // Source symlink escape must be rejected.
        final outsideDir = Directory(p.join(tempDir.path, 'outside'))
          ..createSync();
        final secretFile = File(p.join(outsideDir.path, 'secret.png'))
          ..writeAsBytesSync(const <int>[42]);
        final symSourceDir = Directory(p.join(tempDir.path, 'sym_s1'))
          ..createSync();
        Directory(
          p.join(symSourceDir.path, 'cases', 'c1'),
        ).createSync(recursive: true);
        Link(
          p.join(symSourceDir.path, 'cases', 'c1', 'shot.png'),
        ).createSync(secretFile.path);
        File(
          p.join(symSourceDir.path, 'report.json'),
        ).writeAsStringSync(jsonEncode(b1.toJson()));
        await expectLater(
          () => const CockpitSuiteReportMerger().mergeDirectories(
            <Directory>[symSourceDir, dir2],
            Directory(p.join(tempDir.path, 'out_sym_src')),
            runId: 'run_merged',
          ),
          throwsFormatException,
        );

        // Source symlinked parent directory must be rejected.
        final symParentDir = Directory(p.join(tempDir.path, 'sym_parent_s1'))
          ..createSync();
        final outsideCaseDir = Directory(p.join(outsideDir.path, 'c1'))
          ..createSync();
        File(p.join(outsideCaseDir.path, 'shot.png')).writeAsBytesSync(png1);
        Directory(p.join(symParentDir.path, 'cases')).createSync();
        Link(
          p.join(symParentDir.path, 'cases', 'c1'),
        ).createSync(outsideCaseDir.path);
        File(
          p.join(symParentDir.path, 'report.json'),
        ).writeAsStringSync(jsonEncode(b1.toJson()));
        await expectLater(
          () => const CockpitSuiteReportMerger().mergeDirectories(
            <Directory>[symParentDir, dir2],
            Directory(p.join(tempDir.path, 'out_sym_parent')),
            runId: 'run_merged',
          ),
          throwsFormatException,
        );

        // Destination symlink escape must never write outside outputDir.
        final symOutDir = Directory(p.join(tempDir.path, 'out_sym_dst'))
          ..createSync();
        Directory(p.join(symOutDir.path, 'cases')).createSync();
        final escapeTargetDir = Directory(p.join(outsideDir.path, 'escape'))
          ..createSync();
        Link(
          p.join(symOutDir.path, 'cases', 'c1'),
        ).createSync(escapeTargetDir.path);
        await expectLater(
          () => const CockpitSuiteReportMerger().mergeDirectories(
            <Directory>[dir1, dir2],
            symOutDir,
            runId: 'run_merged',
          ),
          throwsFormatException,
        );
        expect(
          File(p.join(escapeTargetDir.path, 'shot.png')).existsSync(),
          isFalse,
        );
      },
    );

    test(
      'CockpitSuiteCompiler merges referenced testCase tags with entry tags',
      () async {
        final taggedCase = CockpitTestCase(
          id: 'taggedDoc',
          tags: const <String>['smoke'],
          target: CockpitTestTargetRequirements(
            platform: 'macos',
            targetKind: 'flutterApp',
            plane: CockpitTestPlane.semantic,
          ),
          steps: <CockpitTestStepTemplate>[
            CockpitTestStepTemplate(
              stepId: 'idle',
              operation: CockpitTestActionOperationTemplate(
                CockpitTestActionTemplate(
                  kind: CockpitTestActionKind.waitForUiIdle,
                ),
              ),
            ),
          ],
        );
        final excludedCase = CockpitTestCase(
          id: 'slowDoc',
          tags: const <String>['smoke', 'slow'],
          target: taggedCase.target,
          steps: taggedCase.steps,
        );
        final suite = CockpitTestSuite(
          id: 'tagMergeSuite',
          includeTags: const <String>['smoke'],
          excludeTags: const <String>['slow'],
          cases: <CockpitTestSuiteEntry>[
            CockpitTestSuiteEntry(
              id: 'keepMe',
              source: CockpitTestSuiteInlineCaseSource(testCase: taggedCase),
            ),
            CockpitTestSuiteEntry(
              id: 'dropMe',
              source: CockpitTestSuiteInlineCaseSource(testCase: excludedCase),
            ),
          ],
        );

        final plan = await const CockpitSuiteCompiler().compile(
          compiledSuite: CockpitCompiledTestSuite(
            suite: suite,
            sourceSha256: 'f' * 64,
            sourceMap: const <String, CockpitTestSourceLocation>{},
          ),
          resolver: const _NoFileResolver(),
        );
        final selectedIds = plan.caseNodes
            .where((node) => node.selected)
            .map((node) => node.entryId)
            .toList();
        expect(selectedIds, const <String>['keepMe']);
      },
    );

    test(
      'CockpitHandoffBuilder emits redacted handoff.lon and handoff.json',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'cockpit_handoff_',
        );
        addTearDown(() => tempDir.delete(recursive: true));
        final suite = CockpitTestSuite(
          id: 'handoffSuite',
          cases: <CockpitTestSuiteEntry>[
            CockpitTestSuiteEntry(id: 'login', source: _source('loginCase')),
          ],
        );
        final now = DateTime.utc(2026, 12, 30, 12, 0);
        const secret = 'super-secret-value-98765';
        final report = CockpitTestSuiteReport(
          projectId: 'proj_1',
          workspaceId: 'ws_1',
          runId: 'run_handoff',
          suiteId: suite.id,
          definition: suite,
          sourceSha256: 'a' * 64,
          outcome: CockpitRunOutcome.failed,
          stability: CockpitRunStability.stable,
          startedAt: now,
          finishedAt: now,
          durationMs: 0,
          execution: suite.execution,
          reportPolicy: suite.report,
          cases: <CockpitTestCaseReport>[
            CockpitTestCaseReport(
              entryId: 'login',
              caseId: 'loginCase',
              definition: _testCase('loginCase'),
              sourceSha256: 'b' * 64,
              outcome: CockpitRunOutcome.failed,
              stability: CockpitRunStability.stable,
              targetId: 'ios_sim',
              attempts: <CockpitTestAttemptReport>[
                CockpitTestAttemptReport(
                  attemptId: 'at_login',
                  number: 1,
                  outcome: CockpitRunOutcome.failed,
                  startedAt: now,
                  finishedAt: now,
                  durationMs: 0,
                  targetId: 'ios_sim',
                  failure: CockpitFailure(
                    primary: CockpitApiError(
                      code: CockpitErrorCode.timeout,
                      category: CockpitErrorCategory.driver,
                      message: 'Failed with token=$secret',
                      retryable: true,
                      responsibleLayer: CockpitResponsibleLayer.driver,
                      redactedDetails: const <String, Object?>{
                        'stepId': 'submitLogin',
                        'selector': 'text:Sign in',
                      },
                    ),
                  ),
                ),
              ],
            ),
          ],
        );
        final redactor = CockpitWorkerLogRedactor(
          sensitiveValues: const <String>[secret],
        );
        final files = await const CockpitHandoffBuilder().writeToDirectory(
          tempDir,
          report: report,
          redactor: redactor,
          activeWorld: 'worlds/degraded.yaml',
          recentErrors: <String>['Bearer $secret'],
          crashSummaries: const <CockpitCrashEvidenceSummary>[
            CockpitCrashEvidenceSummary(
              source: 'process',
              kind: 'processCrash',
              summary: 'app terminated by SIGSEGV',
              exitCode: 139,
            ),
          ],
          reproduceCommand: 'cockpit verify --suite handoffSuite',
          verifiedArtifacts: const <String>['screenshots/001-fail.png'],
        );
        final lonText = await files.lonFile.readAsString();
        final jsonText = await files.jsonFile.readAsString();
        expect(lonText, isNot(contains(secret)));
        expect(jsonText, isNot(contains(secret)));
        expect(lonText, contains('[REDACTED]'));
        final decodedLon = lon.decode(lonText) as Map<Object?, Object?>;
        expect(decodedLon['outcome'], 'failed');
        expect(decodedLon['world'], 'worlds/degraded.yaml');
        expect(
          decodedLon['reproduceCommand'],
          'cockpit verify --suite handoffSuite',
        );
        final decodedJson = jsonDecode(jsonText) as Map<String, Object?>;
        expect(decodedJson['artifacts'], const <String>[
          'screenshots/001-fail.png',
        ]);
        final failedCases = decodedJson['failedCases']! as List<Object?>;
        final first = failedCases.single! as Map<String, Object?>;
        expect(first['stepId'], 'submitLogin');
        expect(first['errorCode'], CockpitErrorCode.timeout);
        expect(first['selectorHint'], 'text:Sign in');
      },
    );

    test(
      'cockpitMapTestErrorToApiError maps timeout, safetyDenied, and secretResolutionFailed',
      () {
        final redactor = CockpitWorkerLogRedactor();
        final timeout = cockpitMapTestErrorToApiError(
          CockpitTestError(
            code: CockpitTestErrorCode.timeout,
            message: 'Timed out',
          ),
          redactor,
        );
        expect(timeout.code, CockpitErrorCode.timeout);
        expect(timeout.retryable, isTrue);

        final denied = cockpitMapTestErrorToApiError(
          CockpitTestError(
            code: CockpitTestErrorCode.safetyDenied,
            message: 'Denied',
          ),
          redactor,
        );
        expect(denied.code, CockpitErrorCode.authorizationDenied);

        final secret = cockpitMapTestErrorToApiError(
          CockpitTestError(
            code: CockpitTestErrorCode.secretResolutionFailed,
            message: 'Missing secret',
          ),
          redactor,
        );
        expect(secret.code, CockpitErrorCode.authenticationRequired);
      },
    );

    test(
      'CockpitSuiteReportMerger preserves colliding suite-fixture attempts, remaps colliding paths, keeps runId prefix on >128-char artifactIds, and rejects symlinked top-level outputs',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'cockpit_merge_collisions_',
        );
        addTearDown(() => tempDir.delete(recursive: true));
        final now = DateTime.utc(2026, 12, 30, 12, 0, 0);
        final suite = CockpitTestSuite(
          id: 'collisionSuite',
          cases: <CockpitTestSuiteEntry>[
            CockpitTestSuiteEntry(id: 'c1', source: _source('c1Doc')),
            CockpitTestSuiteEntry(id: 'c2', source: _source('c2Doc')),
          ],
        );
        final longArtifactId = 'a' * 128;
        final png1 = <int>[1, 2, 3, 4];
        final png2 = <int>[5, 6, 7, 8];

        CockpitTestReportBundle buildBundle({
          required int shardIndex,
          required String runId,
          required String entryId,
          required String caseId,
          required String sha,
          required CockpitTestOutcome fixtureOutcome,
        }) {
          final report = CockpitTestSuiteReport(
            projectId: 'proj_1',
            workspaceId: 'ws_1',
            runId: runId,
            suiteId: suite.id,
            definition: suite,
            sourceSha256: 'e' * 64,
            outcome: fixtureOutcome == CockpitTestOutcome.failed
                ? CockpitRunOutcome.failed
                : CockpitRunOutcome.passed,
            failure: fixtureOutcome == CockpitTestOutcome.failed
                ? CockpitFailure(
                    primary: CockpitApiError(
                      code: CockpitErrorCode.assertionFailed,
                      category: CockpitErrorCategory.assertion,
                      message: 'Shard 2 fixture failed',
                      retryable: false,
                      responsibleLayer: CockpitResponsibleLayer.worker,
                    ),
                  )
                : null,
            stability: CockpitRunStability.stable,
            startedAt: now,
            finishedAt: now.add(const Duration(seconds: 1)),
            durationMs: 1000,
            execution: suite.execution,
            reportPolicy: suite.report,
            shard: CockpitTestReportShard(index: shardIndex, total: 2),
            cases: <CockpitTestCaseReport>[
              CockpitTestCaseReport(
                entryId: entryId,
                caseId: caseId,
                definition: _testCase(caseId),
                sourceSha256: sha,
                outcome: CockpitRunOutcome.passed,
                stability: CockpitRunStability.stable,
                targetId: 't1',
                attempts: <CockpitTestAttemptReport>[
                  _attempt('at_$entryId', 1),
                ],
              ),
            ],
            artifacts: <CockpitArtifactReference>[
              CockpitArtifactReference(
                artifactId: longArtifactId,
                runId: runId,
                sha256: sha,
              ),
            ],
          );
          final fixtureExecution = CockpitTestReportExecution(
            role: CockpitTestReportExecutionRole.fixture,
            entryId: 'sharedFixture',
            attemptNumber: 1,
            result: CockpitTestAttemptResult(
              context: CockpitTestRunContext(
                projectId: 'proj_1',
                workspaceId: 'ws_1',
                runId: runId,
                caseId: 'sharedFixtureDoc',
                attemptId: 'at_suite_fixture',
                engineVersion: '5.0.0',
              ),
              lifecycle: CockpitTestLifecycle.completed,
              outcome: fixtureOutcome,
              stability: CockpitTestStability.stable,
              startedAt: now,
              finishedAt: now,
              durationMs: 0,
              targetId: 't1',
              platform: 'macos',
              requestedPlane: CockpitTestPlane.semantic,
              steps: const <CockpitTestStepResult>[],
              primaryError: fixtureOutcome == CockpitTestOutcome.failed
                  ? CockpitTestError(
                      code: CockpitTestErrorCode.assertionFailed,
                      message: 'Shard 2 fixture failed',
                    )
                  : null,
            ),
            artifacts: <CockpitTestReportArtifact>[
              CockpitTestReportArtifact(
                evidenceId: 'ev_fixture',
                resourceId: 'res_fixture',
                attemptId: 'at_suite_fixture',
                kind: 'screenshot',
                relativePath: 'run/fixtures/001-shared/shot.png',
                mediaType: 'image/png',
                sizeBytes: 4,
                sha256: sha,
                createdAt: now,
              ),
            ],
          );
          return CockpitTestReportBundle(
            generatedAt: now,
            report: report,
            executions: <CockpitTestReportExecution>[fixtureExecution],
          );
        }

        final dir1 = Directory(p.join(tempDir.path, 's1'))..createSync();
        final dir2 = Directory(p.join(tempDir.path, 's2'))..createSync();
        final outDir = Directory(p.join(tempDir.path, 'out'));
        File(p.join(dir1.path, 'run', 'fixtures', '001-shared', 'shot.png'))
          ..createSync(recursive: true)
          ..writeAsBytesSync(png1);
        File(p.join(dir2.path, 'run', 'fixtures', '001-shared', 'shot.png'))
          ..createSync(recursive: true)
          ..writeAsBytesSync(png2);
        File(p.join(dir1.path, 'report.json')).writeAsStringSync(
          jsonEncode(
            buildBundle(
              shardIndex: 1,
              runId: 'run_s1',
              entryId: 'c1',
              caseId: 'c1Doc',
              sha: '1' * 64,
              fixtureOutcome: CockpitTestOutcome.passed,
            ).toJson(),
          ),
        );
        File(p.join(dir2.path, 'report.json')).writeAsStringSync(
          jsonEncode(
            buildBundle(
              shardIndex: 2,
              runId: 'run_s2',
              entryId: 'c2',
              caseId: 'c2Doc',
              sha: '2' * 64,
              fixtureOutcome: CockpitTestOutcome.failed,
            ).toJson(),
          ),
        );

        final merged = await const CockpitSuiteReportMerger().mergeDirectories(
          <Directory>[dir1, dir2],
          outDir,
          runId: 'run_merged',
        );
        // Both >128-char colliding artifactIds stay distinct and <=128 chars,
        // and the colliding second entry retains the run_s2_ prefix.
        expect(merged.artifacts, hasLength(2));
        expect(
          merged.artifacts.every((a) => a.artifactId.length <= 128),
          isTrue,
        );
        expect(
          merged.artifacts.any((a) => a.artifactId.startsWith('run_s2_')),
          isTrue,
        );

        final bundle = CockpitTestReportBundle.fromJson(
          jsonDecode(
            File(p.join(outDir.path, 'report.json')).readAsStringSync(),
          ),
        );
        expect(bundle.executions, hasLength(2));
        final failedExec = bundle.executions.singleWhere(
          (e) => e.result.outcome == CockpitTestOutcome.failed,
        );
        expect(failedExec.result.context.attemptId, 'run_s2__at_suite_fixture');
        final path1 = bundle.executions
            .firstWhere((e) => e.result.outcome == CockpitTestOutcome.passed)
            .artifacts
            .single
            .relativePath;
        final path2 = failedExec.artifacts.single.relativePath;
        expect(path1, 'run/fixtures/001-shared/shot.png');
        expect(path2, isNot(path1));
        expect(File(p.join(outDir.path, path1)).readAsBytesSync(), png1);
        expect(File(p.join(outDir.path, path2)).readAsBytesSync(), png2);

        // Symlinked top-level output file must be rejected.
        final outsideFile = File(p.join(tempDir.path, 'outside.xml'))
          ..writeAsStringSync('keep');
        final symOutDir = Directory(p.join(tempDir.path, 'out_top_sym'))
          ..createSync();
        Link(p.join(symOutDir.path, 'junit.xml')).createSync(outsideFile.path);
        await expectLater(
          () => const CockpitSuiteReportMerger().mergeDirectories(
            <Directory>[dir1, dir2],
            symOutDir,
            runId: 'run_merged',
          ),
          throwsFormatException,
        );
        expect(outsideFile.readAsStringSync(), 'keep');

        // Symlinked shard report.json must be rejected.
        final symReportDir = Directory(p.join(tempDir.path, 's1_sym_report'))
          ..createSync();
        Link(
          p.join(symReportDir.path, 'report.json'),
        ).createSync(p.join(dir1.path, 'report.json'));
        await expectLater(
          () => const CockpitSuiteReportMerger().mergeDirectories(
            <Directory>[symReportDir, dir2],
            Directory(p.join(tempDir.path, 'out_sym_report')),
            runId: 'run_merged',
          ),
          throwsFormatException,
        );
      },
    );

    test(
      'CockpitSuiteReportMerger qualifies colliding case-row attemptIds consistently across report, executions, and HTML coverage',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'cockpit_merge_case_attempt_collision_',
        );
        addTearDown(() => tempDir.delete(recursive: true));
        final now = DateTime.utc(2026, 12, 30, 12, 0, 0);
        final suite = CockpitTestSuite(
          id: 'caseAttemptCollisionSuite',
          cases: <CockpitTestSuiteEntry>[
            CockpitTestSuiteEntry(id: 'c1', source: _source('c1Doc')),
            CockpitTestSuiteEntry(id: 'c2', source: _source('c2Doc')),
          ],
        );

        CockpitTestReportBundle buildBundle({
          required int shardIndex,
          required String runId,
          required String entryId,
          required String caseId,
          required String sha,
        }) {
          final report = CockpitTestSuiteReport(
            projectId: 'proj_1',
            workspaceId: 'ws_1',
            runId: runId,
            suiteId: suite.id,
            definition: suite,
            sourceSha256: 'e' * 64,
            outcome: CockpitRunOutcome.passed,
            stability: CockpitRunStability.stable,
            startedAt: now,
            finishedAt: now.add(const Duration(seconds: 1)),
            durationMs: 1000,
            execution: suite.execution,
            reportPolicy: suite.report,
            shard: CockpitTestReportShard(index: shardIndex, total: 2),
            cases: <CockpitTestCaseReport>[
              CockpitTestCaseReport(
                entryId: entryId,
                caseId: caseId,
                definition: _testCase(caseId),
                sourceSha256: sha,
                outcome: CockpitRunOutcome.passed,
                stability: CockpitRunStability.stable,
                targetId: 't1',
                attempts: <CockpitTestAttemptReport>[_attempt('at_shared', 1)],
              ),
            ],
          );
          final execution = CockpitTestReportExecution(
            role: CockpitTestReportExecutionRole.testCase,
            entryId: entryId,
            attemptNumber: 1,
            result: CockpitTestAttemptResult(
              context: CockpitTestRunContext(
                projectId: 'proj_1',
                workspaceId: 'ws_1',
                runId: runId,
                caseId: caseId,
                attemptId: 'at_shared',
                engineVersion: '5.0.0',
              ),
              lifecycle: CockpitTestLifecycle.completed,
              outcome: CockpitTestOutcome.passed,
              stability: CockpitTestStability.stable,
              startedAt: now,
              finishedAt: now,
              durationMs: 0,
              targetId: 't1',
              platform: 'macos',
              requestedPlane: CockpitTestPlane.semantic,
              steps: const <CockpitTestStepResult>[],
            ),
            artifacts: <CockpitTestReportArtifact>[
              CockpitTestReportArtifact(
                evidenceId: 'ev_$shardIndex',
                resourceId: 'res_$shardIndex',
                attemptId: 'at_shared',
                kind: 'screenshot',
                relativePath: 'cases/$entryId/shot.png',
                mediaType: 'image/png',
                sizeBytes: 4,
                sha256: sha,
                createdAt: now,
              ),
            ],
          );
          return CockpitTestReportBundle(
            generatedAt: now,
            report: report,
            executions: <CockpitTestReportExecution>[execution],
          );
        }

        final dir1 = Directory(p.join(tempDir.path, 's1'))..createSync();
        final dir2 = Directory(p.join(tempDir.path, 's2'))..createSync();
        final outDir = Directory(p.join(tempDir.path, 'out'));
        File(p.join(dir1.path, 'report.json')).writeAsStringSync(
          jsonEncode(
            buildBundle(
              shardIndex: 1,
              runId: 'run_s1',
              entryId: 'c1',
              caseId: 'c1Doc',
              sha: '1' * 64,
            ).toJson(),
          ),
        );
        File(p.join(dir2.path, 'report.json')).writeAsStringSync(
          jsonEncode(
            buildBundle(
              shardIndex: 2,
              runId: 'run_s2',
              entryId: 'c2',
              caseId: 'c2Doc',
              sha: '2' * 64,
            ).toJson(),
          ),
        );

        final merged = await const CockpitSuiteReportMerger().mergeDirectories(
          <Directory>[dir1, dir2],
          outDir,
          runId: 'run_merged',
        );
        final bundle = CockpitTestReportBundle.fromJson(
          jsonDecode(
            File(p.join(outDir.path, 'report.json')).readAsStringSync(),
          ),
        );
        final c1AttemptId = merged.cases
            .singleWhere((row) => row.entryId == 'c1')
            .attempts
            .single
            .attemptId;
        final c2AttemptId = merged.cases
            .singleWhere((row) => row.entryId == 'c2')
            .attempts
            .single
            .attemptId;
        expect(c1AttemptId, 'at_shared');
        expect(c2AttemptId, 'run_s2__at_shared');

        final c1Exec = bundle.executions.singleWhere((e) => e.entryId == 'c1');
        final c2Exec = bundle.executions.singleWhere((e) => e.entryId == 'c2');
        expect(c1Exec.result.context.attemptId, c1AttemptId);
        expect(c1Exec.artifacts.single.attemptId, c1AttemptId);
        expect(c2Exec.result.context.attemptId, c2AttemptId);
        expect(c2Exec.artifacts.single.attemptId, c2AttemptId);

        final html = File(p.join(outDir.path, 'index.html')).readAsStringSync();
        expect(html, contains('cases/c1/shot.png'));
        expect(html, contains('cases/c2/shot.png'));
        expect(html, contains('run_s2__at_shared'));
      },
    );

    test(
      'CockpitSuiteCompiler rejects sharded suite when filters match zero cases',
      () async {
        final suite = CockpitTestSuite(
          id: 'emptyFilteredShard',
          includeTags: const <String>['does-not-exist'],
          cases: <CockpitTestSuiteEntry>[
            CockpitTestSuiteEntry(
              id: 'only',
              tags: const <String>['smoke'],
              source: _source('onlyCase'),
            ),
          ],
        );
        await expectLater(
          _compile(suite, shardIndex: 1, shardCount: 2),
          throwsFormatException,
        );
      },
    );
  });
}

Future<CockpitSuiteExecutionPlan> _compile(
  CockpitTestSuite suite, {
  int? shardIndex,
  int? shardCount,
}) => const CockpitSuiteCompiler().compile(
  compiledSuite: CockpitCompiledTestSuite(
    suite: suite,
    sourceSha256: 'a' * 64,
    sourceMap: const <String, CockpitTestSourceLocation>{},
  ),
  resolver: const _NoFileResolver(),
  shardIndex: shardIndex,
  shardCount: shardCount,
);

CockpitTestSuiteInlineCaseSource _source(String id) =>
    CockpitTestSuiteInlineCaseSource(testCase: _testCase(id));

CockpitTestCase _testCase(String id) => CockpitTestCase(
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

CockpitTestAttemptReport _attempt(
  String attemptId,
  int number, {
  CockpitRunOutcome outcome = CockpitRunOutcome.passed,
  CockpitTestStability? stability,
  String code = CockpitErrorCode.internalError,
  String message = 'Failed',
  bool retryable = false,
}) {
  final now = DateTime.utc(2026, 12, 30, 12, 0);
  return CockpitTestAttemptReport(
    attemptId: attemptId,
    number: number,
    outcome: outcome,
    stability: stability,
    startedAt: now,
    finishedAt: now,
    durationMs: 0,
    targetId: 't1',
    failure: outcome == CockpitRunOutcome.passed
        ? null
        : CockpitFailure(
            primary: CockpitApiError(
              code: code,
              category: CockpitErrorCategory.assertion,
              message: message,
              retryable: retryable,
              responsibleLayer: CockpitResponsibleLayer.worker,
            ),
          ),
  );
}

final class _NoFileResolver implements CockpitSuiteCaseResolver {
  const _NoFileResolver();

  @override
  Future<CockpitCompiledTestCase> resolveFile(
    CockpitTestSuiteFileCaseSource source,
  ) => throw UnimplementedError();
}

final class _DelegateExecutor implements CockpitSuiteAttemptExecutor {
  const _DelegateExecutor(this._handler);

  final Future<CockpitTestAttemptReport> Function(
    CockpitSuitePlanNode node,
    String attemptId,
    int number,
  )
  _handler;

  @override
  Future<CockpitTestAttemptReport> execute({
    required CockpitSuitePlanNode node,
    required String runId,
    required String attemptId,
    required int attemptNumber,
    required CockpitSuiteCancellation cancellation,
  }) => _handler(node, attemptId, attemptNumber);
}

final class _NeverCancel implements CockpitSuiteCancellation {
  const _NeverCancel();

  static final Completer<void> _never = Completer<void>();

  @override
  bool get isCancelled => false;

  @override
  Future<void> get whenCancelled => _never.future;
}
