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

  test(
    'cockpit report merge copies physical shard artifacts and rejects traversal or symlink escapes',
    () async {
      final shard1Dir = Directory(p.join(tempDir.path, 'art_s1'))..createSync();
      final shard2Dir = Directory(p.join(tempDir.path, 'art_s2'))..createSync();
      final outDir = p.join(tempDir.path, 'art_merged');
      final start = DateTime.utc(2026, 12, 30, 12, 0, 0);
      final suite = CockpitTestSuite(
        id: 'artifactCli',
        cases: <CockpitTestSuiteEntry>[
          CockpitTestSuiteEntry(
            id: 'c1',
            source: CockpitTestSuiteInlineCaseSource(testCase: _testCase('c1')),
          ),
          CockpitTestSuiteEntry(
            id: 'c2',
            source: CockpitTestSuiteInlineCaseSource(testCase: _testCase('c2')),
          ),
        ],
      );

      final png1 = <int>[137, 80, 78, 71, 13, 10, 26, 10, 11, 22, 33, 44];
      final png2 = <int>[137, 80, 78, 71, 13, 10, 26, 10, 55, 66, 77, 88];
      File(p.join(shard1Dir.path, 'cases', 'c1', 's1.png'))
        ..createSync(recursive: true)
        ..writeAsBytesSync(png1);
      File(p.join(shard2Dir.path, 'cases', 'c2', 'evidence', 's2.png'))
        ..createSync(recursive: true)
        ..writeAsBytesSync(png2);

      CockpitTestReportBundle shardBundle({
        required int shardIndex,
        required String runId,
        required String entryId,
        required String attemptId,
        required String relativePath,
        required int sizeBytes,
        required String sha,
      }) => CockpitTestReportBundle(
        generatedAt: start,
        report: CockpitTestSuiteReport(
          projectId: 'proj_1',
          workspaceId: 'ws_1',
          runId: runId,
          suiteId: suite.id,
          definition: suite,
          sourceSha256: 'a' * 64,
          outcome: CockpitRunOutcome.passed,
          stability: CockpitRunStability.stable,
          startedAt: start,
          finishedAt: start.add(const Duration(seconds: 1)),
          durationMs: 1000,
          execution: suite.execution,
          reportPolicy: suite.report,
          shard: CockpitTestReportShard(index: shardIndex, total: 2),
          cases: <CockpitTestCaseReport>[
            CockpitTestCaseReport(
              entryId: entryId,
              caseId: entryId,
              definition: _testCase(entryId),
              sourceSha256: sha,
              outcome: CockpitRunOutcome.passed,
              stability: CockpitRunStability.stable,
              targetId: 'macos',
              attempts: <CockpitTestAttemptReport>[
                CockpitTestAttemptReport(
                  attemptId: attemptId,
                  number: 1,
                  outcome: CockpitRunOutcome.passed,
                  startedAt: start,
                  finishedAt: start.add(const Duration(seconds: 1)),
                  durationMs: 1000,
                  targetId: 'macos',
                ),
              ],
            ),
          ],
        ),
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
                caseId: entryId,
                attemptId: attemptId,
                engineVersion: '5.0.0',
              ),
              lifecycle: CockpitTestLifecycle.completed,
              outcome: CockpitTestOutcome.passed,
              stability: CockpitTestStability.stable,
              startedAt: start,
              finishedAt: start,
              durationMs: 0,
              targetId: 'macos',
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
                createdAt: start,
              ),
            ],
          ),
        ],
      );

      final b1 = shardBundle(
        shardIndex: 1,
        runId: 'run_s1',
        entryId: 'c1',
        attemptId: 'at_1',
        relativePath: 'cases/c1/s1.png',
        sizeBytes: png1.length,
        sha: '1' * 64,
      );
      final b2 = shardBundle(
        shardIndex: 2,
        runId: 'run_s2',
        entryId: 'c2',
        attemptId: 'at_2',
        relativePath: 'cases/c2/evidence/s2.png',
        sizeBytes: png2.length,
        sha: '2' * 64,
      );
      File(
        p.join(shard1Dir.path, 'report.json'),
      ).writeAsStringSync(jsonEncode(b1.toJson()));
      File(
        p.join(shard2Dir.path, 'report.json'),
      ).writeAsStringSync(jsonEncode(b2.toJson()));

      final exitCode = await runReport(<String>[
        'report',
        'merge',
        '--inputs',
        '${shard1Dir.path},${shard2Dir.path}',
        '--out',
        outDir,
      ], stdout: StringBuffer());
      expect(exitCode, cockpitSuccessExitCode);
      expect(
        File(p.join(outDir, 'cases', 'c1', 's1.png')).readAsBytesSync(),
        png1,
      );
      expect(
        File(
          p.join(outDir, 'cases', 'c2', 'evidence', 's2.png'),
        ).readAsBytesSync(),
        png2,
      );
      final html = File(p.join(outDir, 'index.html')).readAsStringSync();
      expect(html, contains('cases/c1/s1.png'));
      expect(html, contains('cases/c2/evidence/s2.png'));

      // Crafted path-traversal relativePath in report.json is rejected.
      final traversalDir = Directory(p.join(tempDir.path, 'art_traversal'))
        ..createSync();
      final traversalJson =
          jsonDecode(jsonEncode(b1.toJson())) as Map<String, Object?>;
      final executions = traversalJson['executions']! as List<Object?>;
      final artifacts =
          (executions.first! as Map<String, Object?>)['artifacts']!
              as List<Object?>;
      (artifacts.first! as Map<String, Object?>)['relativePath'] =
          '../escape.png';
      File(
        p.join(traversalDir.path, 'report.json'),
      ).writeAsStringSync(jsonEncode(traversalJson));
      await expectLater(
        () => runReport(<String>[
          'report',
          'merge',
          '--inputs',
          '${traversalDir.path},${shard2Dir.path}',
          '--out',
          p.join(tempDir.path, 'art_traversal_out'),
        ], stdout: StringBuffer()),
        throwsFormatException,
      );
      expect(File(p.join(tempDir.path, 'escape.png')).existsSync(), isFalse);

      // Destination file symlink escaping outputDir is rejected without overwrite.
      final outsideFile = File(p.join(tempDir.path, 'outside_untouched.png'))
        ..writeAsBytesSync(const <int>[99]);
      final symOut = Directory(p.join(tempDir.path, 'art_sym_out'))
        ..createSync();
      Directory(p.join(symOut.path, 'cases', 'c1')).createSync(recursive: true);
      Link(
        p.join(symOut.path, 'cases', 'c1', 's1.png'),
      ).createSync(outsideFile.path);
      await expectLater(
        () => runReport(<String>[
          'report',
          'merge',
          '--inputs',
          '${shard1Dir.path},${shard2Dir.path}',
          '--out',
          symOut.path,
        ], stdout: StringBuffer()),
        throwsFormatException,
      );
      expect(outsideFile.readAsBytesSync(), const <int>[99]);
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
