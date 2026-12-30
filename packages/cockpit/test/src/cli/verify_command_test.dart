import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:cockpit/src/cli/cockpit_cli_runtime.dart';
import 'package:cockpit/src/cli/cockpit_command_runner.dart';
import 'package:cockpit/src/cli/commands/verify_command.dart';
import 'package:cockpit/src/foundation/cockpit_host_coordinator.dart';
import 'package:cockpit/src/supervisor/cockpit_daemon_discovery.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:lon/lon.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('cockpit_verify_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  void writeCase(
    String name,
    String id, {
    List<String> tags = const <String>[],
  }) {
    final tagLine = tags.isEmpty ? '[]' : '[${tags.join(', ')}]';
    File(p.join(tempDir.path, 'cockpit', 'e2e', 'cases', name))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('''
schemaVersion: cockpit.test/v2
kind: case
id: $id
name: $id
tags: $tagLine
target:
  platform: flutter
  targetKind: flutterApp
  plane: semantic
steps:
  - stepId: idle
    action:
      type: waitForUiIdle
''');
  }

  Future<int> runVerify(
    List<String> args, {
    required StringBuffer stdout,
    required StringBuffer stderr,
    CockpitVerifyExecutor? executor,
    CockpitHostCoordinator? coordinator,
    Map<String, String>? environment,
  }) async {
    final runtime = CockpitCliRuntime(
      workingDirectory: tempDir.path,
      stdoutSink: stdout,
      stderrSink: stderr,
    );
    if (environment != null || coordinator != null) {
      final runner = CommandRunner<int>('cockpit', 'test')
        ..addCommand(
          cockpitVerifyCommand(
            runtime,
            executor: executor,
            coordinator: coordinator,
            environment: environment,
          ),
        );
      return await runner.run(args) ?? 0;
    }
    final runner = CockpitCommandRunner(
      runtime: runtime,
      verifyExecutor: executor,
    );
    return runner.run(args);
  }

  test('CockpitShardSpec validates k/N strictly', () {
    final spec = CockpitShardSpec.parse('2/3');
    expect(spec.index, 2);
    expect(spec.total, 3);
    expect(spec.toString(), '2/3');

    for (final invalid in <String>['0/2', '3/2', '1/0', '1', 'a/b', '1/2/3']) {
      expect(() => CockpitShardSpec.parse(invalid), throwsFormatException);
    }
  });

  test('zero-config verify passes and allows valid empty shard', () async {
    writeCase('only.case.yaml', 'onlyCase', tags: const <String>['smoke']);
    final outDir = p.join(tempDir.path, 'out');
    final summaryFile = p.join(tempDir.path, 'gh_summary.md');
    final stdout = StringBuffer();
    final stderr = StringBuffer();
    final exitCode = await runVerify(
      <String>[
        'verify',
        '--shard',
        '2/2',
        '--output-dir',
        outDir,
        '--github-summary',
        '--format',
        'json',
        '--view',
        'full',
      ],
      stdout: stdout,
      stderr: stderr,
      environment: <String, String>{'GITHUB_STEP_SUMMARY': summaryFile},
    );

    expect(exitCode, cockpitVerifyPassedExitCode);
    final payload = jsonDecode(stdout.toString()) as Map<String, Object?>;
    expect(payload['outcome'], 'passed');
    expect(payload['shard'], '2/2');
    expect(payload['selectedCases'], isEmpty);
    expect(File(p.join(outDir, 'report.json')).existsSync(), isTrue);
    expect(File(p.join(outDir, 'junit.xml')).existsSync(), isTrue);
    expect(File(p.join(outDir, 'summary.md')).existsSync(), isTrue);
    expect(File(summaryFile).readAsStringSync(), contains('Shard: `2/2`'));
  });

  test('verify filters tags and respects CI exit codes', () async {
    writeCase('a.case.yaml', 'alpha', tags: const <String>['smoke']);
    writeCase('b.case.yaml', 'beta', tags: const <String>['smoke', 'slow']);
    final stdout = StringBuffer();
    final stderr = StringBuffer();
    final exitCode = await runVerify(
      const <String>[
        'verify',
        '--tag',
        'smoke',
        '--exclude-tag',
        'slow',
        '--format',
        'json',
        '--view',
        'full',
      ],
      stdout: stdout,
      stderr: stderr,
    );
    expect(exitCode, cockpitVerifyPassedExitCode);
    final payload = jsonDecode(stdout.toString()) as Map<String, Object?>;
    expect(payload['selectedCases'], hasLength(1));
    expect(
      (payload['selectedCases']! as List<Object?>).single,
      contains('a.case.yaml'),
    );
  });

  test(
    'verify returns 2 on config/document errors and 3 on infrastructure error',
    () async {
      final stdout = StringBuffer();
      final stderr = StringBuffer();

      expect(
        await runVerify(
          const <String>['verify', '--shard', '5/2'],
          stdout: stdout,
          stderr: stderr,
        ),
        cockpitVerifyBlockedExitCode,
      );

      expect(
        await runVerify(
          const <String>['verify'],
          stdout: stdout,
          stderr: stderr,
        ),
        cockpitVerifyBlockedExitCode,
      );

      stderr.clear();
      writeCase('c.case.yaml', 'caseC');
      expect(
        await runVerify(
          const <String>['verify'],
          stdout: stdout,
          stderr: stderr,
          executor: (_) async => throw StateError('simulated crash'),
        ),
        cockpitVerifyInfrastructureExitCode,
      );
      expect(stderr.toString(), contains('internalError'));
    },
  );

  test('verify returns 1 from executor assertion failure', () async {
    writeCase('fail.case.yaml', 'failCase');
    final stdout = StringBuffer();
    expect(
      await runVerify(
        const <String>['verify'],
        stdout: stdout,
        stderr: StringBuffer(),
        executor: (request) async => CockpitVerifyResult(
          exitCode: cockpitVerifyFailedExitCode,
          outcome: 'failed',
          summary: 'Assertion failed',
          layout: request.layout,
        ),
      ),
      cockpitVerifyFailedExitCode,
    );
  });

  test('auto-registers sensitive CI env vars and redacts outputs', () async {
    const canarySecret = 'canary-super-secret-value-9988';
    const shortVal = '12345';
    final stdout = StringBuffer();
    final stderr = StringBuffer();
    final outDir = p.join(tempDir.path, 'reports');
    final env = <String, String>{
      'COCKPIT_CI_CANARY_SECRET': canarySecret,
      'API_TOKEN': 'tok-abcdef123456',
      'SHORT_KEY': shortVal,
      'PUBLIC_NAME': 'keep-me-visible',
    };
    writeCase('sec.case.yaml', 'secCase');

    final exitCode = await runVerify(
      const <String>['verify', '--format', 'json', '--view', 'full'],
      stdout: stdout,
      stderr: stderr,
      environment: env,
      executor: (request) async {
        expect(request.registeredSecretEnvNames, <String>[
          'API_TOKEN',
          'COCKPIT_CI_CANARY_SECRET',
        ]);
        expect(request.redactor.redactText('keep $shortVal'), 'keep $shortVal');
        return CockpitVerifyResult(
          exitCode: cockpitVerifyFailedExitCode,
          outcome: 'failed',
          summary:
              'leaked $canarySecret and tok-abcdef123456 and keep-me-visible',
          layout: request.layout,
          outputDirectory: outDir,
        );
      },
    );
    expect(exitCode, cockpitVerifyFailedExitCode);
    final rendered = stdout.toString();
    expect(rendered, isNot(contains(canarySecret)));
    expect(rendered, isNot(contains('tok-abcdef123456')));
    expect(rendered, contains('[REDACTED]'));
    expect(rendered, contains('keep-me-visible'));
  });

  test('verify --init scaffolds project files', () async {
    final stdout = StringBuffer();
    final exitCode = await runVerify(
      const <String>['verify', '--init'],
      stdout: stdout,
      stderr: StringBuffer(),
    );
    expect(exitCode, cockpitVerifyPassedExitCode);
    expect(File(p.join(tempDir.path, 'cockpit.yaml')).existsSync(), isTrue);
    expect(
      File(p.join(tempDir.path, 'cockpit', 'main.dart')).existsSync(),
      isTrue,
    );
  });

  test(
    'suite verification uses CockpitSuiteCompiler for DAG-safe sharding and 0-case shards',
    () async {
      writeCase('chain_a.case.yaml', 'chainACase');
      writeCase('chain_b.case.yaml', 'chainBCase');
      writeCase('solo.case.yaml', 'soloCase');
      File(p.join(tempDir.path, 'cockpit', 'e2e', 'suites', 'dag.suite.yaml'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('''
schemaVersion: cockpit.test/v2
kind: suite
id: dagSuite
matrix:
  axes:
    env: [a, b]
cases:
  - id: chainA
    source:
      kind: file
      relativePath: cockpit/e2e/cases/chain_a.case.yaml
      caseId: chainACase
  - id: chainB
    dependsOn: [chainA]
    source:
      kind: file
      relativePath: cockpit/e2e/cases/chain_b.case.yaml
      caseId: chainBCase
  - id: solo
    matrixAxes: [env]
    source:
      kind: file
      relativePath: cockpit/e2e/cases/solo.case.yaml
      caseId: soloCase
''');

      Future<Map<String, Object?>> runShard(String shard) async {
        final stdout = StringBuffer();
        final stderr = StringBuffer();
        final code = await runVerify(
          <String>[
            'verify',
            '--shard',
            shard,
            '--format',
            'json',
            '--view',
            'full',
          ],
          stdout: stdout,
          stderr: stderr,
        );
        expect(code, cockpitVerifyPassedExitCode, reason: stderr.toString());
        return jsonDecode(stdout.toString()) as Map<String, Object?>;
      }

      final s1 = await runShard('1/2');
      final s2 = await runShard('2/2');
      final s1Cases = (s1['selectedCases']! as List<Object?>).cast<String>();
      final s2Cases = (s2['selectedCases']! as List<Object?>).cast<String>();
      expect(
        s1Cases,
        containsAll(<String>['dagSuite:chainA', 'dagSuite:chainB']),
      );
      expect(s2Cases, isNot(contains('dagSuite:chainA')));
      expect(s2Cases, isNot(contains('dagSuite:chainB')));
      expect(s2Cases, contains('dagSuite:solo'));
      expect((s1['counts']! as Map<String, Object?>)['total']! as int, 2);
      expect((s2['counts']! as Map<String, Object?>)['total']! as int, 2);

      final emptyOut = p.join(tempDir.path, 'empty_shard');
      final stdout = StringBuffer();
      final emptyCode = await runVerify(
        <String>[
          'verify',
          '--shard',
          '5/5',
          '--output-dir',
          emptyOut,
          '--format',
          'json',
          '--view',
          'full',
        ],
        stdout: stdout,
        stderr: StringBuffer(),
      );
      expect(emptyCode, cockpitVerifyPassedExitCode);
      final emptyPayload =
          jsonDecode(stdout.toString()) as Map<String, Object?>;
      expect(emptyPayload['selectedSuites'], isEmpty);
      expect(emptyPayload['selectedCases'], isEmpty);
      expect((emptyPayload['counts']! as Map<String, Object?>)['total'], 0);
      expect(File(p.join(emptyOut, 'report.json')).existsSync(), isTrue);
    },
  );

  test(
    'device-targeted verify coordinates leases, maps busy to exit 2, honors --isolated, and releases on failure',
    () async {
      writeCase('dev.case.yaml', 'devCase');
      final leaseFile = File(
        p.join(tempDir.path, 'leases', 'coordinator.json'),
      );
      const ownerPid = 4242;
      final otherWorkspace = Directory(p.join(tempDir.path, 'other_ws'))
        ..createSync();
      final probe = _FakeProcessIdentityProbe(<int, String>{
        pid: 'self-identity',
        ownerPid: 'other-identity',
      });
      final ownerCoordinator = CockpitHostCoordinator(
        file: leaseFile,
        processIdentityProbe: probe,
        currentPid: ownerPid,
      );
      final verifyCoordinator = CockpitHostCoordinator(
        file: leaseFile,
        processIdentityProbe: probe,
        currentPid: pid,
      );

      final held = await ownerCoordinator.acquire(
        resourceKey: 'device:sim-1',
        workspacePath: otherWorkspace.path,
        sessionLabel: 'other-run',
      );
      try {
        final busyStderr = StringBuffer();
        final busyCode = await runVerify(
          const <String>['verify', '--device', 'sim-1', '--format', 'json'],
          stdout: StringBuffer(),
          stderr: busyStderr,
          coordinator: verifyCoordinator,
          executor: (request) async => CockpitVerifyResult(
            exitCode: cockpitVerifyPassedExitCode,
            outcome: 'passed',
            summary: 'should not run',
            layout: request.layout,
          ),
        );
        expect(busyCode, cockpitVerifyBlockedExitCode);
        expect(busyStderr.toString(), contains('deviceBusy'));
        expect(busyStderr.toString(), contains('other_ws'));
        expect(busyStderr.toString(), contains('$ownerPid'));

        final isolatedCode = await runVerify(
          const <String>[
            'verify',
            '--device',
            'sim-1',
            '--isolated',
            '--format',
            'json',
          ],
          stdout: StringBuffer(),
          stderr: StringBuffer(),
          coordinator: verifyCoordinator,
          executor: (request) async => CockpitVerifyResult(
            exitCode: cockpitVerifyPassedExitCode,
            outcome: 'passed',
            summary: 'isolated ok',
            layout: request.layout,
          ),
        );
        expect(isolatedCode, cockpitVerifyPassedExitCode);
      } finally {
        await held.release();
      }

      // Lease must be acquired around execution and released even when throwing.
      final thrownCode = await runVerify(
        const <String>['verify', '--device', 'sim-1', '--format', 'json'],
        stdout: StringBuffer(),
        stderr: StringBuffer(),
        coordinator: verifyCoordinator,
        executor: (_) async {
          final active = await verifyCoordinator.inspectResource(
            'device:sim-1',
          );
          expect(active, isNotNull);
          expect(active!.ownerPid, pid);
          throw StateError('boom inside leased run');
        },
      );
      expect(thrownCode, cockpitVerifyInfrastructureExitCode);
      expect(await verifyCoordinator.inspectResource('device:sim-1'), isNull);
    },
  );

  test(
    'writes redacted handoff.lon and handoff.json into --output-dir on exitCode 1',
    () async {
      const canarySecret = 'ci-handoff-canary-secret-7766';
      writeCase('handoff.case.yaml', 'handoffCase');
      final outDir = p.join(tempDir.path, 'handoff_out');
      final now = DateTime.utc(2026, 12, 30, 12, 0);
      final testCase = CockpitTestCase(
        id: 'handoffCase',
        target: CockpitTestTargetRequirements(
          platform: 'flutter',
          targetKind: 'flutterApp',
          plane: CockpitTestPlane.semantic,
        ),
        steps: <CockpitTestStepTemplate>[
          CockpitTestStepTemplate(
            stepId: 'tapBtn',
            operation: CockpitTestActionOperationTemplate(
              CockpitTestActionTemplate(
                kind: CockpitTestActionKind.waitForUiIdle,
              ),
            ),
          ),
        ],
      );
      final suite = CockpitTestSuite(
        id: 'handoffSuite',
        cases: <CockpitTestSuiteEntry>[
          CockpitTestSuiteEntry(
            id: 'login',
            source: CockpitTestSuiteInlineCaseSource(testCase: testCase),
          ),
        ],
      );
      final report = CockpitTestSuiteReport(
        projectId: 'proj_1',
        workspaceId: 'ws_1',
        runId: 'run_fail',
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
            caseId: 'handoffCase',
            definition: testCase,
            sourceSha256: 'b' * 64,
            outcome: CockpitRunOutcome.failed,
            stability: CockpitRunStability.stable,
            targetId: 'sim-1',
            attempts: <CockpitTestAttemptReport>[
              CockpitTestAttemptReport(
                attemptId: 'at_1',
                number: 1,
                outcome: CockpitRunOutcome.failed,
                startedAt: now,
                finishedAt: now,
                durationMs: 0,
                targetId: 'sim-1',
                failure: CockpitFailure(
                  primary: CockpitApiError(
                    code: CockpitErrorCode.assertionFailed,
                    category: CockpitErrorCategory.assertion,
                    message: 'Assertion boom with $canarySecret',
                    retryable: false,
                    responsibleLayer: CockpitResponsibleLayer.worker,
                    redactedDetails: const <String, Object?>{
                      'stepId': 'tapBtn',
                      'selector': 'key:login_submit',
                    },
                  ),
                ),
              ),
            ],
          ),
        ],
      );

      final stdout = StringBuffer();
      final exitCode = await runVerify(
        <String>[
          'verify',
          '--device',
          'sim-1',
          '--isolated',
          '--output-dir',
          outDir,
          '--format',
          'json',
          '--view',
          'full',
        ],
        stdout: stdout,
        stderr: StringBuffer(),
        environment: <String, String>{'COCKPIT_API_SECRET': canarySecret},
        executor: (request) async => CockpitVerifyResult(
          exitCode: cockpitVerifyFailedExitCode,
          outcome: 'failed',
          summary: 'Login failed leaking $canarySecret',
          layout: request.layout,
          outputDirectory: outDir,
          report: report,
        ),
      );
      expect(exitCode, cockpitVerifyFailedExitCode);
      final lonFile = File(p.join(outDir, 'handoff.lon'));
      final jsonFile = File(p.join(outDir, 'handoff.json'));
      expect(lonFile.existsSync(), isTrue);
      expect(jsonFile.existsSync(), isTrue);
      final lonText = lonFile.readAsStringSync();
      final jsonText = jsonFile.readAsStringSync();
      expect(lonText, isNot(contains(canarySecret)));
      expect(jsonText, isNot(contains(canarySecret)));
      expect(stdout.toString(), isNot(contains(canarySecret)));
      expect(lonText, contains('[REDACTED]'));
      final decodedLon = lon.decode(lonText) as Map<Object?, Object?>;
      expect(decodedLon['outcome'], 'failed');
      expect(decodedLon['reproduceCommand'], contains('--device sim-1'));
      final failedCases = decodedLon['failedCases']! as List<Object?>;
      final first = failedCases.single! as Map<Object?, Object?>;
      expect(first['stepId'], 'tapBtn');
      expect(first['selectorHint'], 'key:login_submit');
      final payload = jsonDecode(stdout.toString()) as Map<String, Object?>;
      final reportPaths = payload['reportPaths']! as Map<String, Object?>;
      expect(reportPaths['handoffLon'], lonFile.path);
      expect(reportPaths['handoffJson'], jsonFile.path);
    },
  );
}

final class _FakeProcessIdentityProbe implements CockpitProcessIdentityProbe {
  const _FakeProcessIdentityProbe(this._identities);

  final Map<int, String> _identities;

  @override
  Future<String?> readStartIdentity(int pid) async => _identities[pid];
}
