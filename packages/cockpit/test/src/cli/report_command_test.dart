import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:cockpit/src/cli/cockpit_cli_runtime.dart';
import 'package:cockpit/src/cli/commands/report_command.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xml/xml.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('cockpit_report_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Future<int> runReport(
    List<String> args, {
    required StringBuffer stdout,
    StringBuffer? stderr,
    CockpitReportMergeHandler? mergeHandler,
    Map<String, String>? environment,
  }) async {
    final runtime = CockpitCliRuntime(
      workingDirectory: tempDir.path,
      stdoutSink: stdout,
      stderrSink: stderr ?? StringBuffer(),
    );
    final runner = CommandRunner<int>('cockpit', 'test')
      ..addCommand(
        CockpitReportCommand(
          runtime,
          mergeHandler: mergeHandler,
          environment: environment,
        ),
      );
    return await runner.run(args) ?? 0;
  }

  test(
    'merges canonical multi-shard v2 directories (including 0-case shard), strips control chars, redacts secrets, and writes GitHub summary',
    () async {
      const secret = 'super-secret-canary-987654';
      final shard1Dir = Directory(p.join(tempDir.path, 'shard1'))..createSync();
      final shard2Dir = Directory(p.join(tempDir.path, 'shard2'))..createSync();
      final shard3Dir = Directory(p.join(tempDir.path, 'shard3'))..createSync();
      final outDir = p.join(tempDir.path, 'merged');
      final ghSummary = p.join(tempDir.path, 'github_summary.md');

      final start = DateTime.utc(2026, 12, 30, 12, 0, 0);
      final suite = CockpitTestSuite(
        id: 'regression',
        cases: <CockpitTestSuiteEntry>[
          CockpitTestSuiteEntry(
            id: 'loginFlow',
            source: CockpitTestSuiteInlineCaseSource(
              testCase: _testCase('loginFlowDoc'),
            ),
          ),
          CockpitTestSuiteEntry(
            id: 'checkoutFlow',
            source: CockpitTestSuiteInlineCaseSource(
              testCase: _testCase('checkoutFlowDoc'),
            ),
          ),
        ],
      );

      final shard1Report = CockpitTestSuiteReport(
        projectId: 'proj_1',
        workspaceId: 'ws_1',
        runId: 'run_s1',
        suiteId: suite.id,
        definition: suite,
        sourceSha256: 'a' * 64,
        outcome: CockpitRunOutcome.passed,
        stability: CockpitRunStability.flaky,
        startedAt: start,
        finishedAt: start.add(const Duration(milliseconds: 1200)),
        durationMs: 1200,
        execution: suite.execution,
        reportPolicy: suite.report,
        shard: CockpitTestReportShard(index: 1, total: 3),
        cases: <CockpitTestCaseReport>[
          CockpitTestCaseReport(
            entryId: 'loginFlow',
            caseId: 'loginFlowDoc',
            definition: _testCase('loginFlowDoc'),
            sourceSha256: 'b' * 64,
            outcome: CockpitRunOutcome.passed,
            stability: CockpitRunStability.flaky,
            targetId: 'macos',
            attempts: <CockpitTestAttemptReport>[
              CockpitTestAttemptReport(
                attemptId: 'at_login',
                number: 1,
                outcome: CockpitRunOutcome.passed,
                stability: CockpitTestStability.flaky,
                startedAt: start,
                finishedAt: start.add(const Duration(milliseconds: 1200)),
                durationMs: 1200,
                targetId: 'macos',
              ),
            ],
          ),
        ],
      );
      final shard2Report = CockpitTestSuiteReport(
        projectId: 'proj_1',
        workspaceId: 'ws_1',
        runId: 'run_s2',
        suiteId: suite.id,
        definition: suite,
        sourceSha256: 'a' * 64,
        outcome: CockpitRunOutcome.failed,
        stability: CockpitRunStability.stable,
        startedAt: start.add(const Duration(milliseconds: 100)),
        finishedAt: start.add(const Duration(milliseconds: 900)),
        durationMs: 800,
        execution: suite.execution,
        reportPolicy: suite.report,
        shard: CockpitTestReportShard(index: 2, total: 3),
        cases: <CockpitTestCaseReport>[
          CockpitTestCaseReport(
            entryId: 'checkoutFlow',
            caseId: 'checkoutFlowDoc',
            definition: _testCase('checkoutFlowDoc'),
            sourceSha256: 'c' * 64,
            outcome: CockpitRunOutcome.failed,
            stability: CockpitRunStability.stable,
            targetId: 'macos',
            attempts: <CockpitTestAttemptReport>[
              CockpitTestAttemptReport(
                attemptId: 'at_checkout',
                number: 1,
                outcome: CockpitRunOutcome.failed,
                startedAt: start.add(const Duration(milliseconds: 100)),
                finishedAt: start.add(const Duration(milliseconds: 900)),
                durationMs: 800,
                targetId: 'macos',
                failure: CockpitFailure(
                  primary: CockpitApiError(
                    code: CockpitErrorCode.assertionFailed,
                    category: CockpitErrorCategory.assertion,
                    message:
                        '\u001b[31mBoom\x00\x08\u001b[0m with token $secret <bad>&',
                    retryable: false,
                    responsibleLayer: CockpitResponsibleLayer.worker,
                  ),
                ),
              ),
            ],
          ),
        ],
      );
      final emptyShard3Report = CockpitTestSuiteReport(
        projectId: 'proj_1',
        workspaceId: 'ws_1',
        runId: 'run_s3',
        suiteId: suite.id,
        definition: suite,
        sourceSha256: 'a' * 64,
        outcome: CockpitRunOutcome.passed,
        stability: CockpitRunStability.stable,
        startedAt: start,
        finishedAt: start.add(const Duration(milliseconds: 50)),
        durationMs: 50,
        execution: suite.execution,
        reportPolicy: suite.report,
        shard: CockpitTestReportShard(index: 3, total: 3),
        cases: const <CockpitTestCaseReport>[],
      );

      File(
        p.join(shard1Dir.path, 'report.json'),
      ).writeAsStringSync(jsonEncode(shard1Report.toJson()));
      File(p.join(shard2Dir.path, 'report.json')).writeAsStringSync(
        jsonEncode(
          CockpitTestReportBundle(
            generatedAt: shard2Report.finishedAt,
            report: shard2Report,
            executions: const <CockpitTestReportExecution>[],
          ).toJson(),
        ),
      );
      File(
        p.join(shard3Dir.path, 'report.json'),
      ).writeAsStringSync(jsonEncode(emptyShard3Report.toJson()));

      final stdout = StringBuffer();
      final exitCode = await runReport(
        <String>[
          'report',
          'merge',
          '--inputs',
          '${shard1Dir.path},${shard2Dir.path},${shard3Dir.path}',
          '--out',
          outDir,
          '--github-summary',
          '--format',
          'json',
          '--view',
          'full',
        ],
        stdout: stdout,
        environment: <String, String>{
          'COCKPIT_CI_SECRET': secret,
          'GITHUB_STEP_SUMMARY': ghSummary,
        },
      );

      expect(exitCode, cockpitSuccessExitCode);
      final result = jsonDecode(stdout.toString()) as Map<String, Object?>;
      expect(result['inputCount'], 3);
      expect(result['outcome'], 'failed');
      expect(result['stability'], 'flaky');
      expect(result['counts'], <String, int>{
        'total': 2,
        'passed': 1,
        'failed': 1,
        'blocked': 0,
        'skipped': 0,
        'cancelled': 0,
        'interrupted': 0,
        'internalError': 0,
        'flaky': 1,
      });

      final jsonOut = File(p.join(outDir, 'report.json')).readAsStringSync();
      final junitOut = File(p.join(outDir, 'junit.xml')).readAsStringSync();
      final htmlOut = File(p.join(outDir, 'index.html')).readAsStringSync();
      final summaryOut = File(p.join(outDir, 'summary.md')).readAsStringSync();
      final ghStepFile = File(p.join(outDir, 'github-step-summary.md'));
      expect(ghStepFile.existsSync(), isTrue);
      final ghStepOut = ghStepFile.readAsStringSync();
      final ghEnvOut = File(ghSummary).readAsStringSync();

      for (final text in <String>[
        jsonOut,
        junitOut,
        htmlOut,
        summaryOut,
        ghStepOut,
        ghEnvOut,
      ]) {
        expect(text, isNot(contains(secret)));
      }
      final parsedBundle = CockpitTestReportBundle.fromJson(
        jsonDecode(jsonOut),
      );
      expect(parsedBundle.report.counts.total, 2);
      expect(parsedBundle.report.shard, isNull);
      expect(junitOut, isNot(contains('\u001b')));
      expect(junitOut, isNot(contains('\x00')));
      expect(junitOut, isNot(contains('\x08')));
      final parsedXml = XmlDocument.parse(junitOut);
      expect(parsedXml.findAllElements('testcase'), hasLength(2));
      expect(parsedXml.findAllElements('failure'), hasLength(1));
      expect(htmlOut, contains('&lt;bad&gt;&amp;'));
      expect(summaryOut, contains('1 failed'));
      expect(ghStepOut, contains('Cockpit Suite Summary'));
      expect(ghEnvOut, contains('Cockpit Suite Summary'));
    },
  );

  test(
    'continues merging legacy verify/v1 reports and rejects duplicates, mixed versions, or unsupported schemas',
    () async {
      final a = File(p.join(tempDir.path, 'a.json'))
        ..writeAsStringSync(
          jsonEncode(<String, Object?>{
            'schemaVersion': cockpitVerifyReportSchemaVersion,
            'suiteId': 's1',
            'durationMs': 100,
            'cases': <Map<String, Object?>>[
              <String, Object?>{'entryId': 'c1', 'outcome': 'passed'},
            ],
          }),
        );
      final b = File(p.join(tempDir.path, 'b.json'))
        ..writeAsStringSync(
          jsonEncode(<String, Object?>{
            'schemaVersion': cockpitVerifyReportSchemaVersion,
            'suiteId': 's1',
            'durationMs': 200,
            'cases': <Map<String, Object?>>[
              <String, Object?>{'entryId': 'c2', 'outcome': 'passed'},
            ],
          }),
        );
      final okOut = p.join(tempDir.path, 'v1_out');
      final stdout = StringBuffer();
      expect(
        await runReport(<String>[
          'report',
          'merge',
          '--input',
          a.path,
          '--input',
          b.path,
          '--out',
          okOut,
          '--format',
          'json',
          '--view',
          'full',
        ], stdout: stdout),
        cockpitSuccessExitCode,
      );
      final v1Result = jsonDecode(stdout.toString()) as Map<String, Object?>;
      expect(v1Result['outcome'], 'passed');
      expect((v1Result['counts']! as Map<String, Object?>)['total'], 2);

      final dupOut = p.join(tempDir.path, 'dup_out');
      await expectLater(
        () => runReport(<String>[
          'report',
          'merge',
          '--input',
          a.path,
          '--input',
          a.path,
          '--out',
          dupOut,
        ], stdout: StringBuffer()),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('Duplicate case entry'),
          ),
        ),
      );

      final suite = CockpitTestSuite(
        id: 'mixedSuite',
        cases: <CockpitTestSuiteEntry>[
          CockpitTestSuiteEntry(
            id: 'c1',
            source: CockpitTestSuiteInlineCaseSource(testCase: _testCase('c1')),
          ),
        ],
      );
      final now = DateTime.utc(2026, 12, 30, 12, 0);
      final v2 = File(p.join(tempDir.path, 'v2.json'))
        ..writeAsStringSync(
          jsonEncode(
            CockpitTestSuiteReport(
              projectId: 'proj_1',
              workspaceId: 'ws_1',
              runId: 'run_v2',
              suiteId: suite.id,
              definition: suite,
              sourceSha256: 'd' * 64,
              outcome: CockpitRunOutcome.passed,
              stability: CockpitRunStability.stable,
              startedAt: now,
              finishedAt: now,
              durationMs: 0,
              execution: suite.execution,
              reportPolicy: suite.report,
              cases: const <CockpitTestCaseReport>[],
            ).toJson(),
          ),
        );
      await expectLater(
        () => runReport(<String>[
          'report',
          'merge',
          '--input',
          a.path,
          '--input',
          v2.path,
          '--out',
          dupOut,
        ], stdout: StringBuffer()),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('Cannot mix'),
          ),
        ),
      );

      final bad = File(
        p.join(tempDir.path, 'bad.json'),
      )..writeAsStringSync(jsonEncode(<String, Object?>{'schemaVersion': 'x'}));
      await expectLater(
        () => runReport(<String>[
          'report',
          'merge',
          '--input',
          bad.path,
          '--out',
          dupOut,
        ], stdout: StringBuffer()),
        throwsFormatException,
      );
    },
  );

  test('cockpitSanitizeXmlText strips illegal XML 1.0 control characters', () {
    expect(
      cockpitSanitizeXmlText('ok\x00\x08\x0B\x0C\x1b[32m\x7f\n\t\r!'),
      'ok[32m\n\t\r!',
    );
  });
}

CockpitTestCase _testCase(String id) => CockpitTestCase(
  id: id,
  target: CockpitTestTargetRequirements(
    platform: 'macos',
    targetKind: 'flutterApp',
    plane: CockpitTestPlane.semantic,
  ),
  steps: <CockpitTestStepTemplate>[
    CockpitTestStepTemplate(
      stepId: 'idle',
      operation: CockpitTestActionOperationTemplate(
        CockpitTestActionTemplate(kind: CockpitTestActionKind.waitForUiIdle),
      ),
    ),
  ],
);
