import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:cockpit/src/application/cockpit_application_service_exception.dart';
import 'package:cockpit/src/bridge/cockpit_web_remote_session_bridge_server.dart';
import 'package:cockpit/src/cli/cockpit_cli_runtime.dart';
import 'package:cockpit/src/cli/cockpit_command_runner.dart';
import 'package:cockpit/src/cli/commands/verify_command.dart';
import 'package:cockpit/src/config/cockpit_project_config.dart';
import 'package:cockpit/src/development/cockpit_development_session_machine_launcher.dart';
import 'package:cockpit/src/development/cockpit_flutter_run_machine_client.dart';
import 'package:cockpit/src/foundation/cockpit_crash_evidence_collector.dart';
import 'package:cockpit/src/foundation/cockpit_host_coordinator.dart';
import 'package:cockpit/src/foundation/cockpit_world_document.dart';
import 'package:cockpit/src/supervisor/cockpit_daemon_discovery.dart';
import 'package:cockpit/src/test/cockpit_test_safety_policy.dart';
import 'package:cockpit/src/worker/cockpit_case_run_adapter.dart';
import 'package:cockpit/src/worker/cockpit_worker_logger.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:cockpit_protocol/cockpit_remote_bridge_protocol.dart';
import 'package:lon/lon.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support/cockpit_case_runner_test_support.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory(
      Directory.systemTemp
          .createTempSync('cockpit_verify_test_')
          .resolveSymbolicLinksSync(),
    );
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
    CockpitVerifySessionLauncher? sessionLauncher,
    CockpitCrashEvidenceCollector? crashEvidenceCollector,
    Map<String, String>? environment,
  }) async {
    final runtime = CockpitCliRuntime(
      workingDirectory: tempDir.path,
      stdoutSink: stdout,
      stderrSink: stderr,
    );
    if (environment != null ||
        coordinator != null ||
        sessionLauncher != null ||
        crashEvidenceCollector != null) {
      final runner = CommandRunner<int>('cockpit', 'test')
        ..addCommand(
          cockpitVerifyCommand(
            runtime,
            executor: executor,
            coordinator: coordinator,
            sessionLauncher: sessionLauncher,
            crashEvidenceCollector: crashEvidenceCollector,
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
        '--preflight',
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
        '--preflight',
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
    'CLI --exclude-tag unions with profile.excludeTags without replacing them',
    () async {
      writeCase('keep.case.yaml', 'keepCase');
      writeCase('sys.case.yaml', 'sysCase');
      writeCase('http.case.yaml', 'httpCase');
      File(p.join(tempDir.path, 'cockpit', 'e2e', 'suites', 's.suite.yaml'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('''
schemaVersion: cockpit.test/v2
kind: suite
id: unionSuite
tags: [acceptance]
cases:
  - id: keep
    source:
      kind: file
      relativePath: cockpit/e2e/cases/keep.case.yaml
      caseId: keepCase
  - id: sys
    tags: [requires-system-control]
    source:
      kind: file
      relativePath: cockpit/e2e/cases/sys.case.yaml
      caseId: sysCase
  - id: http
    tags: [requires-world-http]
    source:
      kind: file
      relativePath: cockpit/e2e/cases/http.case.yaml
      caseId: httpCase
''');
      File(p.join(tempDir.path, 'cockpit.yaml')).writeAsStringSync('''
schemaVersion: cockpit.config/v1
project:
  name: union_demo
profiles:
  smoke:
    suites: [cockpit/e2e/suites/s.suite.yaml]
    tags: [acceptance]
    excludeTags:
      - requires-system-control
      - requires-location-travel
''');

      CockpitVerifyRequest? captured;
      final exitCode = await runVerify(
        const <String>[
          'verify',
          '--profile',
          'smoke',
          '--exclude-tag',
          'requires-world-http',
          '--exclude-tag',
          'requires-system-control',
          '--isolated',
        ],
        stdout: StringBuffer(),
        stderr: StringBuffer(),
        executor: (request) async {
          captured = request;
          return CockpitVerifyResult(
            exitCode: cockpitVerifyPassedExitCode,
            outcome: 'passed',
            summary: 'ok',
            layout: request.layout,
          );
        },
      );
      expect(exitCode, cockpitVerifyPassedExitCode);
      expect(captured!.excludeTags, const <String>[
        'requires-system-control',
        'requires-location-travel',
        'requires-world-http',
      ]);

      final preflightOut = StringBuffer();
      final preflightCode = await runVerify(
        const <String>[
          'verify',
          '--preflight',
          '--profile',
          'smoke',
          '--exclude-tag',
          'requires-world-http',
          '--format',
          'json',
          '--view',
          'full',
        ],
        stdout: preflightOut,
        stderr: StringBuffer(),
      );
      expect(preflightCode, cockpitVerifyPassedExitCode);
      final payload =
          jsonDecode(preflightOut.toString()) as Map<String, Object?>;
      expect(payload['selectedCases'], const <Object?>['unionSuite:keep']);
    },
  );

  test(
    'verify returns 2 on config/document errors and 3 on infrastructure error',
    () async {
      final stdout = StringBuffer();
      final stderr = StringBuffer();

      expect(
        await runVerify(
          const <String>['verify', '--preflight', '--shard', '5/2'],
          stdout: stdout,
          stderr: stderr,
        ),
        cockpitVerifyBlockedExitCode,
      );

      expect(
        await runVerify(
          const <String>['verify', '--preflight'],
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
      const <String>[
        'verify',
        '--isolated',
        '--format',
        'json',
        '--view',
        'full',
      ],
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
    expect(
      exitCode,
      cockpitVerifyFailedExitCode,
      reason: 'stdout=${stdout.toString()} stderr=${stderr.toString()}',
    );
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
            '--preflight',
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
          '--preflight',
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
        resourceKey: 'device:ios:sim-1',
        workspacePath: otherWorkspace.path,
        sessionLabel: 'other-run',
      );
      try {
        final busyStderr = StringBuffer();
        final busyCode = await runVerify(
          const <String>[
            'verify',
            '--platform',
            'ios',
            '--device',
            'sim-1',
            '--format',
            'json',
          ],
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
            '--platform',
            'ios',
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
        const <String>[
          'verify',
          '--platform',
          'ios',
          '--device',
          'sim-1',
          '--format',
          'json',
        ],
        stdout: StringBuffer(),
        stderr: StringBuffer(),
        coordinator: verifyCoordinator,
        executor: (_) async {
          final active = await verifyCoordinator.inspectResource(
            'device:ios:sim-1',
          );
          expect(active, isNotNull);
          expect(active!.ownerPid, pid);
          throw StateError('boom inside leased run');
        },
      );
      expect(thrownCode, cockpitVerifyInfrastructureExitCode);
      expect(
        await verifyCoordinator.inspectResource('device:ios:sim-1'),
        isNull,
      );

      // Default desktop platform/device also acquires a lease when --device is omitted.
      final defaultPlatform = Platform.isMacOS
          ? 'macos'
          : Platform.isLinux
          ? 'linux'
          : 'windows';
      final defaultKey = 'device:$defaultPlatform:$defaultPlatform';
      final defaultCode = await runVerify(
        const <String>['verify', '--format', 'json'],
        stdout: StringBuffer(),
        stderr: StringBuffer(),
        coordinator: verifyCoordinator,
        executor: (request) async {
          final active = await verifyCoordinator.inspectResource(defaultKey);
          expect(active, isNotNull);
          return CockpitVerifyResult(
            exitCode: cockpitVerifyPassedExitCode,
            outcome: 'passed',
            summary: 'desktop default leased',
            layout: request.layout,
          );
        },
      );
      expect(defaultCode, cockpitVerifyPassedExitCode);
      expect(await verifyCoordinator.inspectResource(defaultKey), isNull);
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
      expect(
        exitCode,
        cockpitVerifyFailedExitCode,
        reason: 'stdout=${stdout.toString()} stderr=${stderr.toString()}',
      );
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

  test(
    'rejects unexpected positional arguments with usage error referencing --case/--suite',
    () async {
      final stderr = StringBuffer();
      final exitCode = await runVerify(
        const <String>['verify', 'foo.yaml'],
        stdout: StringBuffer(),
        stderr: stderr,
      );
      expect(exitCode, cockpitUsageExitCode);
      expect(stderr.toString(), contains('foo.yaml'));
      expect(stderr.toString(), contains('--case'));
      expect(stderr.toString(), contains('--suite'));
    },
  );

  test(
    'real stateless verify runs DAG suite, loads profile world, writes canonical v2 bundle, and closes app',
    () async {
      writeCase('first.case.yaml', 'firstCase', tags: const <String>['smoke']);
      writeCase(
        'second.case.yaml',
        'secondCase',
        tags: const <String>['smoke'],
      );
      writeCase(
        'excluded.case.yaml',
        'excludedCase',
        tags: const <String>['slow'],
      );
      File(
          p.join(tempDir.path, 'cockpit', 'e2e', 'worlds', 'seeded.world.yaml'),
        )
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('''
schemaVersion: cockpit.world/v1
world: seeded
http: []
''');
      File(p.join(tempDir.path, 'cockpit', 'e2e', 'suites', 'real.suite.yaml'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('''
schemaVersion: cockpit.test/v2
kind: suite
id: realSuite
execution:
  isolation: sharedSession
cases:
  - id: first
    tags: [smoke]
    source:
      kind: file
      relativePath: cockpit/e2e/cases/first.case.yaml
      caseId: firstCase
  - id: second
    dependsOn: [first]
    tags: [smoke]
    source:
      kind: file
      relativePath: cockpit/e2e/cases/second.case.yaml
      caseId: secondCase
  - id: excluded
    tags: [slow]
    source:
      kind: file
      relativePath: cockpit/e2e/cases/excluded.case.yaml
      caseId: excludedCase
''');
      File(p.join(tempDir.path, 'cockpit.yaml')).writeAsStringSync('''
schemaVersion: cockpit.config/v1
project:
  name: real_demo
profiles:
  ci:
    platform: macos
    device: macos-ci
    world: seeded
    suites: [cockpit/e2e/suites/real.suite.yaml]
    excludeTags: [slow]
    reports: [json, junit, html, summary]
''');

      var launchedCount = 0;
      var closedCount = 0;
      CockpitDecodedWorldDocument? seenWorld;
      final outDir = p.join(tempDir.path, 'real_out');
      final stdout = StringBuffer();
      final stderr = StringBuffer();
      final exitCode = await runVerify(
        <String>[
          'verify',
          '--profile',
          'ci',
          '--isolated',
          '--output-dir',
          outDir,
          '--format',
          'json',
          '--view',
          'full',
        ],
        stdout: stdout,
        stderr: stderr,
        sessionLauncher:
            ({
              required request,
              required platform,
              required deviceId,
              required world,
              required timeout,
            }) async {
              launchedCount += 1;
              seenWorld = world;
              return CockpitVerifyLaunchedSession(
                appId: 'dev.example.real',
                session: CockpitWorkerHealthySession(
                  sessionId: 's_real',
                  targetId: '${platform}_$deviceId',
                  deviceResourceId: 'device:$platform:$deviceId',
                  resourceId: 'session:real',
                  environment: CockpitTestTargetEnvironment.test,
                  automationAdapter: RecordingAutomationAdapter(),
                  healthCheck: () async => true,
                ),
                close: () async => closedCount += 1,
              );
            },
      );

      expect(exitCode, cockpitVerifyPassedExitCode, reason: stderr.toString());
      expect(launchedCount, 1);
      expect(closedCount, 1);
      expect(seenWorld?.world.world, 'seeded');
      final payload = jsonDecode(stdout.toString()) as Map<String, Object?>;
      expect(payload['mode'], 'statelessExecution');
      expect(payload['selectedCases'], const <Object?>[
        'realSuite:first',
        'realSuite:second',
      ]);
      final bundle = CockpitTestReportBundle.fromJson(
        jsonDecode(File(p.join(outDir, 'report.json')).readAsStringSync()),
      );
      expect(bundle.schemaVersion, 'cockpit.report.bundle/v2');
      final outcomes = <String, CockpitRunOutcome>{
        for (final testCase in bundle.report.cases)
          testCase.entryId: testCase.outcome,
      };
      expect(outcomes, const <String, CockpitRunOutcome>{
        'first': CockpitRunOutcome.passed,
        'second': CockpitRunOutcome.passed,
        'excluded': CockpitRunOutcome.skipped,
      });
      expect(File(p.join(outDir, 'index.html')).existsSync(), isTrue);
      expect(File(p.join(outDir, 'junit.xml')).existsSync(), isTrue);
      expect(File(p.join(outDir, 'summary.md')).existsSync(), isTrue);
      expect(File(p.join(outDir, 'manifest.json')).existsSync(), isTrue);
    },
  );

  test(
    'real stateless verify handles assertion failure, --github-annotations, crash exit 3, budget exit 1, 0-case shard, web exit 2, and symlink rejection',
    () async {
      writeCase('assert_fail.case.yaml', 'assertFailCase');
      File(
        p.join(
          tempDir.path,
          'cockpit',
          'e2e',
          'cases',
          'assert_fail.case.yaml',
        ),
      ).writeAsStringSync('''
schemaVersion: cockpit.test/v2
kind: case
id: assertFailCase
target:
  platform: flutter
  targetKind: flutterApp
  plane: semantic
steps:
  - stepId: checkMissing
    action:
      type: assertVisible
      locator:
        text: Missing Widget
''');
      final failOut = p.join(tempDir.path, 'fail_out');
      final failStdout = StringBuffer();
      final failStderr = StringBuffer();
      final failCode = await runVerify(
        <String>[
          'verify',
          '--case',
          'cockpit/e2e/cases/assert_fail.case.yaml',
          '--platform',
          'macos',
          '--isolated',
          '--github-annotations',
          '--output-dir',
          failOut,
          '--format',
          'json',
        ],
        stdout: failStdout,
        stderr: failStderr,
        sessionLauncher:
            ({
              required request,
              required platform,
              required deviceId,
              required world,
              required timeout,
            }) async {
              return CockpitVerifyLaunchedSession(
                appId: 'dev.example.fail',
                session: CockpitWorkerHealthySession(
                  sessionId: 's_fail',
                  targetId: '${platform}_$deviceId',
                  deviceResourceId: 'device:$platform:$deviceId',
                  resourceId: 'session:fail',
                  environment: CockpitTestTargetEnvironment.test,
                  automationAdapter: RecordingAutomationAdapter(
                    outcomes: const <bool>[false],
                  ),
                  healthCheck: () async => true,
                ),
                close: () async {},
              );
            },
      );
      expect(
        failCode,
        cockpitVerifyFailedExitCode,
        reason:
            'stdout=${failStdout.toString()} stderr=${failStderr.toString()}',
      );
      expect(jsonDecode(failStdout.toString()), isA<Map<String, Object?>>());
      expect(failStderr.toString(), contains('::error '));
      expect(File(p.join(failOut, 'handoff.lon')).existsSync(), isTrue);
      expect(File(p.join(failOut, 'handoff.json')).existsSync(), isTrue);

      // Abnormal app exit collects crash evidence and returns exit code 3.
      final crashOut = p.join(tempDir.path, 'crash_out');
      final crashCode = await runVerify(
        <String>[
          'verify',
          '--case',
          'cockpit/e2e/cases/assert_fail.case.yaml',
          '--platform',
          'macos',
          '--isolated',
          '--output-dir',
          crashOut,
          '--format',
          'json',
        ],
        stdout: StringBuffer(),
        stderr: StringBuffer(),
        crashEvidenceCollector: CockpitCrashEvidenceCollector(
          runCommand: (_, _) async => ProcessResult(0, 0, '', ''),
        ),
        sessionLauncher:
            ({
              required request,
              required platform,
              required deviceId,
              required world,
              required timeout,
            }) async {
              return CockpitVerifyLaunchedSession(
                appId: 'dev.example.crash',
                processName: 'demo_app',
                appExitCode: () => -6,
                stderrOutput: () => 'fatal native abort',
                session: CockpitWorkerHealthySession(
                  sessionId: 's_crash',
                  targetId: '${platform}_$deviceId',
                  deviceResourceId: 'device:$platform:$deviceId',
                  resourceId: 'session:crash',
                  environment: CockpitTestTargetEnvironment.test,
                  automationAdapter: RecordingAutomationAdapter(),
                  healthCheck: () async => false,
                ),
                close: () async {},
              );
            },
      );
      expect(crashCode, cockpitVerifyInfrastructureExitCode);
      final crashHandoff = File(
        p.join(crashOut, 'handoff.json'),
      ).readAsStringSync();
      expect(crashHandoff, contains('SIGABRT'));
      expect(crashHandoff, contains('fatal native abort'));

      // Performance budget violation returns exit code 1.
      writeCase('perf_ok.case.yaml', 'perfOkCase');
      File(p.join(tempDir.path, 'perf.yaml')).writeAsStringSync('''
schemaVersion: cockpit.config/v1
profiles:
  perf:
    platform: macos
    device: macos
    cases: [cockpit/e2e/cases/perf_ok.case.yaml]
    performanceBudget:
      maxColdStartFirstFrameMs: 300
''');
      final perfOut = p.join(tempDir.path, 'perf_out');
      final perfCode = await runVerify(
        <String>[
          'verify',
          '--config',
          'perf.yaml',
          '--profile',
          'perf',
          '--isolated',
          '--output-dir',
          perfOut,
          '--format',
          'json',
        ],
        stdout: StringBuffer(),
        stderr: StringBuffer(),
        sessionLauncher:
            ({
              required request,
              required platform,
              required deviceId,
              required world,
              required timeout,
            }) async {
              return CockpitVerifyLaunchedSession(
                performanceReports: <Map<String, Object?>>[
                  <String, Object?>{
                    'schema': 'cockpit.performance/v2',
                    'startup': const <String, Object?>{
                      'appMs': 10,
                      'firstMs': 450,
                      'readyMs': 500,
                    },
                    'summary': const <String, Object?>{
                      'frames': 10,
                      'jank': 0,
                      'total': <String, Object?>{
                        'n': 10,
                        'p90': 8000,
                        'p99': 10000,
                      },
                    },
                  },
                ],
                session: CockpitWorkerHealthySession(
                  sessionId: 's_perf',
                  targetId: '${platform}_$deviceId',
                  deviceResourceId: 'device:$platform:$deviceId',
                  resourceId: 'session:perf',
                  environment: CockpitTestTargetEnvironment.test,
                  automationAdapter: RecordingAutomationAdapter(),
                  healthCheck: () async => true,
                ),
                close: () async {},
              );
            },
      );
      expect(perfCode, cockpitVerifyFailedExitCode);
      expect(
        File(p.join(perfOut, 'handoff.json')).readAsStringSync(),
        contains('performanceBudgetExceeded'),
      );

      // Valid 0-case shard writes canonical v2 bundle without launching an app.
      var emptyLaunched = false;
      final emptyOut = p.join(tempDir.path, 'empty_real_out');
      final emptyCode = await runVerify(
        <String>[
          'verify',
          '--case',
          'cockpit/e2e/cases/perf_ok.case.yaml',
          '--shard',
          '2/2',
          '--isolated',
          '--output-dir',
          emptyOut,
          '--format',
          'json',
        ],
        stdout: StringBuffer(),
        stderr: StringBuffer(),
        sessionLauncher:
            ({
              required request,
              required platform,
              required deviceId,
              required world,
              required timeout,
            }) async {
              emptyLaunched = true;
              throw StateError('Should not launch for 0-case shard');
            },
      );
      expect(emptyCode, cockpitVerifyPassedExitCode);
      expect(emptyLaunched, isFalse);
      final emptyBundle = CockpitTestReportBundle.fromJson(
        jsonDecode(File(p.join(emptyOut, 'report.json')).readAsStringSync()),
      );
      expect(emptyBundle.schemaVersion, 'cockpit.report.bundle/v2');
      expect(emptyBundle.report.cases, isEmpty);

      // Web automation platform returns exit code 2.
      final webCode = await runVerify(
        const <String>[
          'verify',
          '--case',
          'cockpit/e2e/cases/perf_ok.case.yaml',
          '--platform',
          'web',
          '--isolated',
        ],
        stdout: StringBuffer(),
        stderr: StringBuffer(),
      );
      expect(webCode, cockpitVerifyBlockedExitCode);

      // Symlinked case file is rejected with exit code 2.
      final linkTarget = File(p.join(tempDir.path, 'outside.case.yaml'))
        ..writeAsStringSync(
          File(
            p.join(
              tempDir.path,
              'cockpit',
              'e2e',
              'cases',
              'perf_ok.case.yaml',
            ),
          ).readAsStringSync(),
        );
      final symlinkPath = p.join(
        tempDir.path,
        'cockpit',
        'e2e',
        'cases',
        'linked.case.yaml',
      );
      Link(symlinkPath).createSync(linkTarget.path);
      final symlinkStderr = StringBuffer();
      final symlinkStdout = StringBuffer();
      final symlinkCode = await runVerify(
        <String>[
          'verify',
          '--preflight',
          '--case',
          'cockpit/e2e/cases/linked.case.yaml',
          '--format',
          'json',
          '--view',
          'full',
        ],
        stdout: symlinkStdout,
        stderr: symlinkStderr,
      );
      expect(symlinkCode, cockpitVerifyBlockedExitCode);
      expect(symlinkStdout.toString(), contains('symlinkRejected'));
    },
  );

  test(
    'launch failure writes report.json and handoff.lon without empty-suite FormatException',
    () async {
      writeCase('launch_fail.case.yaml', 'launchFailCase');
      final blockedOut = p.join(tempDir.path, 'launch_blocked_out');
      final blockedStdout = StringBuffer();
      final blockedStderr = StringBuffer();
      final blockedCode = await runVerify(
        <String>[
          'verify',
          '--case',
          'cockpit/e2e/cases/launch_fail.case.yaml',
          '--platform',
          'android',
          '--device',
          'missing-emulator',
          '--isolated',
          '--output-dir',
          blockedOut,
          '--format',
          'json',
        ],
        stdout: blockedStdout,
        stderr: blockedStderr,
        sessionLauncher:
            ({
              required request,
              required platform,
              required deviceId,
              required world,
              required timeout,
            }) async {
              throw const CockpitApplicationServiceException(
                code: 'androidDeviceOffline',
                message: 'missing-emulator',
              );
            },
      );
      expect(
        blockedCode,
        cockpitVerifyBlockedExitCode,
        reason: 'stdout=$blockedStdout stderr=$blockedStderr',
      );
      expect(
        File(p.join(blockedOut, 'report.json')).existsSync(),
        isTrue,
        reason: 'stdout=$blockedStdout stderr=$blockedStderr',
      );
      expect(File(p.join(blockedOut, 'handoff.lon')).existsSync(), isTrue);
      expect(
        File(p.join(blockedOut, 'report.json')).readAsStringSync(),
        contains('missing-emulator'),
      );

      final crashOut = p.join(tempDir.path, 'launch_internal_out');
      final crashCode = await runVerify(
        <String>[
          'verify',
          '--case',
          'cockpit/e2e/cases/launch_fail.case.yaml',
          '--platform',
          'macos',
          '--isolated',
          '--output-dir',
          crashOut,
          '--format',
          'json',
        ],
        stdout: StringBuffer(),
        stderr: StringBuffer(),
        sessionLauncher:
            ({
              required request,
              required platform,
              required deviceId,
              required world,
              required timeout,
            }) async {
              throw StateError('flutter build exploded');
            },
      );
      expect(crashCode, cockpitVerifyInfrastructureExitCode);
      expect(File(p.join(crashOut, 'report.json')).existsSync(), isTrue);
      expect(File(p.join(crashOut, 'handoff.lon')).existsSync(), isTrue);
    },
  );

  test(
    'verify supports --platform web --device chrome and tears down bridge + process',
    () async {
      writeCase('web_ok.case.yaml', 'webOkCase');
      final webOut = p.join(tempDir.path, 'web_out');
      String? seenPlatform;
      String? seenDevice;
      final webCode = await runVerify(
        <String>[
          'verify',
          '--case',
          'cockpit/e2e/cases/web_ok.case.yaml',
          '--platform',
          'web',
          '--device',
          'chrome',
          '--isolated',
          '--output-dir',
          webOut,
          '--format',
          'json',
        ],
        stdout: StringBuffer(),
        stderr: StringBuffer(),
        sessionLauncher:
            ({
              required request,
              required platform,
              required deviceId,
              required world,
              required timeout,
            }) async {
              seenPlatform = platform;
              seenDevice = deviceId;
              return CockpitVerifyLaunchedSession(
                appId: 'web-chrome',
                session: CockpitWorkerHealthySession(
                  sessionId: 's_web',
                  targetId: 'web_chrome',
                  deviceResourceId: 'device:web:chrome',
                  resourceId: 'session:web',
                  environment: CockpitTestTargetEnvironment.test,
                  automationAdapter: RecordingAutomationAdapter(),
                  healthCheck: () async => true,
                ),
                close: () async {},
              );
            },
      );
      expect(webCode, cockpitVerifyPassedExitCode);
      expect(seenPlatform, 'web');
      expect(seenDevice, 'chrome');

      // Exercise launchCockpitWebVerifySession directly with a real loopback
      // bridge server + WebSocket browser peer.
      WebSocket? peerSocket;
      late CockpitWebRemoteSessionBridgeServer createdBridge;
      var processClosed = false;
      final stdoutLines = StreamController<String>();
      final exitCodeCompleter = Completer<int>();
      final sentRequests = <String>[];
      var expectedSessionId = '';
      var worldApplied = false;

      final fakeLauncher = CockpitDevelopmentSessionMachineLauncher(
        machineClientStarter:
            ({
              required projectDir,
              required target,
              required deviceId,
              flavor,
              flutterCommand,
              extraArgs = const <String>[],
              environment,
            }) async {
              expect(deviceId, 'chrome');
              for (final arg in extraArgs) {
                const prefix =
                    '--dart-define=FLUTTER_COCKPIT_REMOTE_LAUNCH_ID=';
                if (arg.startsWith(prefix)) {
                  expectedSessionId = arg.substring(prefix.length);
                }
              }
              peerSocket = await WebSocket.connect(
                createdBridge.connectUri.toString(),
              );
              peerSocket!.listen((raw) {
                final req = CockpitRemoteBridgeRequest.fromJson(
                  Map<String, Object?>.from(
                    jsonDecode(raw as String) as Map<Object?, Object?>,
                  ),
                );
                final path = Uri.parse(req.path).path;
                sentRequests.add(path);
                final Map<String, Object?> body = switch (path) {
                  '/status' || '/health' => CockpitRemoteSessionStatus(
                    sessionId: expectedSessionId,
                    platform: 'web',
                    transportType: 'remoteHttp',
                    currentRouteName: '/inbox',
                    capabilities: CockpitCapabilities(
                      platform: 'web',
                      transportType: 'remoteHttp',
                      supportsInAppControl: true,
                      supportsFlutterViewCapture: true,
                      supportsNativeScreenCapture: false,
                      supportsHostAutomation: false,
                    ),
                    recordingCapabilities: CockpitRecordingCapabilities(
                      supportsNativeRecording: false,
                    ),
                    snapshot: CockpitSnapshot(routeName: '/inbox'),
                    buildMode: 'debug',
                    worldTransports: const <String>{'http'},
                  ).toJson(),
                  '/ready' => <String, Object?>{'ok': true, 'ready': true},
                  '/world/apply' => () {
                    worldApplied = true;
                    return const <String, Object?>{
                      'changed': true,
                      'active': true,
                      'world': 'demo-world',
                    };
                  }(),
                  '/bootstrap/release' => const <String, Object?>{
                    'released': true,
                  },
                  _ => const <String, Object?>{'ok': true},
                };
                peerSocket!.add(
                  jsonEncode(
                    CockpitRemoteBridgeResponse(
                      requestId: req.requestId,
                      statusCode: HttpStatus.ok,
                      jsonBody: body,
                    ).toJson(),
                  ),
                );
              });
              Timer.run(() {
                stdoutLines.add(
                  jsonEncode(<Object?>[
                    <String, Object?>{
                      'event': 'app.start',
                      'params': const <String, Object?>{'appId': 'web-app-1'},
                    },
                  ]),
                );
              });
              return CockpitFlutterRunMachineClient(
                stdoutLines: stdoutLines.stream,
                stderrLines: const Stream<String>.empty(),
                exitCode: exitCodeCompleter.future,
                requestWriter: (_) async {},
                closeProcess: () async {
                  processClosed = true;
                  await peerSocket?.close();
                  if (!exitCodeCompleter.isCompleted) {
                    exitCodeCompleter.complete(0);
                  }
                },
              );
            },
      );

      final request = CockpitVerifyRequest(
        layout: CockpitProjectLayout(
          mode: CockpitProjectLayoutMode.direct,
          projectRoot: tempDir.path,
          workspaceRoot: tempDir.path,
          shellDirectory: '.',
          suitesDirectory: p.join(tempDir.path, 'cockpit', 'e2e', 'suites'),
          casesDirectory: p.join(tempDir.path, 'cockpit', 'e2e', 'cases'),
          entrypoint: 'lib/main.dart',
        ),
        config: null,
        profileName: null,
        profile: null,
        suitePaths: const <String>[],
        casePaths: const <String>[],
        platform: 'web',
        device: 'chrome',
        world: null,
        tags: const <String>[],
        excludeTags: const <String>[],
        shard: null,
        waitDevice: false,
        isolated: true,
        outputDirectory: null,
        githubSummary: false,
        githubAnnotations: false,
        preflight: false,
        redactor: CockpitWorkerLogRedactor(),
        timeout: const Duration(seconds: 15),
        registeredSecretEnvNames: const <String>[],
        environment: const <String, String>{},
      );
      final worldDoc = CockpitDecodedWorldDocument(
        world: cockpitDecodeWorld(
          'schemaVersion: cockpit.world/v1\nworld: demo-world\n',
          path: 'demo.yaml',
        ),
        assets: const <CockpitWorldAssetUpload>[],
      );
      final launched = await launchCockpitWebVerifySession(
        request: request,
        deviceId: 'chrome',
        world: worldDoc,
        timeout: const Duration(seconds: 15),
        machineLauncher: fakeLauncher,
        flutterVersionReader: (_, {workingDirectory}) async => '3.47.1',
        bridgeFactory: ({required deviceId, required authToken}) {
          createdBridge = CockpitWebRemoteSessionBridgeServer(
            bindHost: '127.0.0.1',
            bindPort: 0,
            authToken: authToken,
          );
          return createdBridge;
        },
      );
      expect(launched.appId, 'web-app-1');
      expect(worldApplied, isTrue);
      expect(sentRequests, contains('/ready'));
      expect(await launched.session.healthCheck(), isTrue);
      final bridgeUri = createdBridge.baseUri;
      await launched.close();
      expect(processClosed, isTrue);
      await stdoutLines.close();
      await expectLater(
        HttpClient().getUrl(bridgeUri.replace(path: '/health')),
        throwsA(isA<SocketException>()),
      );
    },
  );

  test(
    'preflight validates profile and case world files and blocks empty unsharded or zero-match sharded selections',
    () async {
      File(
          p.join(tempDir.path, 'cockpit', 'e2e', 'worlds', 'broken.world.yaml'),
        )
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('schemaVersion: cockpit.world/v99\nworld: bad\n');
      File(
          p.join(
            tempDir.path,
            'cockpit',
            'e2e',
            'cases',
            'world_ref.case.yaml',
          ),
        )
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('''
schemaVersion: cockpit.test/v2
kind: case
id: worldRefCase
tags: [smoke]
target:
  platform: macos
  targetKind: flutterApp
  plane: semantic
steps:
  - stepId: loadWorld
    world:
      file: cockpit/e2e/worlds/broken.world.yaml
''');
      File(p.join(tempDir.path, 'bad_profile_world.yaml')).writeAsStringSync('''
schemaVersion: cockpit.config/v1
profiles:
  bad:
    world: missing-world
    cases: [cockpit/e2e/cases/world_ref.case.yaml]
''');

      final profileOut = StringBuffer();
      final profileCode = await runVerify(
        const <String>[
          'verify',
          '--config',
          'bad_profile_world.yaml',
          '--profile',
          'bad',
          '--preflight',
          '--format',
          'json',
          '--view',
          'full',
        ],
        stdout: profileOut,
        stderr: StringBuffer(),
      );
      expect(profileCode, cockpitVerifyBlockedExitCode);
      expect(profileOut.toString(), contains('invalidWorld'));

      final caseOut = StringBuffer();
      final caseCode = await runVerify(
        const <String>[
          'verify',
          '--case',
          'cockpit/e2e/cases/world_ref.case.yaml',
          '--preflight',
          '--format',
          'json',
          '--view',
          'full',
        ],
        stdout: caseOut,
        stderr: StringBuffer(),
      );
      expect(caseCode, cockpitVerifyBlockedExitCode);
      expect(caseOut.toString(), contains('broken.world.yaml'));

      final outsideDir = await Directory.systemTemp.createTemp(
        'cockpit-verify-export-',
      );
      addTearDown(() => outsideDir.delete(recursive: true));
      final outsideCase =
          File(p.join(outsideDir.path, 'exported_replay.case.yaml'))
            ..writeAsStringSync('''
schemaVersion: cockpit.test/v2
kind: case
id: exportedReplayCase
target:
  platform: macos
  targetKind: flutterApp
  plane: semantic
steps:
  - stepId: loadWorld
    world:
      file: exported_replay.world.yaml
''');
      File(
        p.join(outsideDir.path, 'exported_replay.world.yaml'),
      ).writeAsStringSync('''
schemaVersion: cockpit.world/v1
world: exported-replay
http:
  - id: ok
    path: /ok
    status: 200
''');
      final outsideOut = StringBuffer();
      final outsideCode = await runVerify(
        <String>[
          'verify',
          '--case',
          outsideCase.path,
          '--preflight',
          '--format',
          'json',
          '--view',
          'full',
        ],
        stdout: outsideOut,
        stderr: StringBuffer(),
      );
      expect(outsideCode, cockpitVerifyPassedExitCode, reason: '$outsideOut');

      final traversalCase = File(p.join(outsideDir.path, 'escape.case.yaml'))
        ..writeAsStringSync('''
schemaVersion: cockpit.test/v2
kind: case
id: escapeCase
target:
  platform: macos
  targetKind: flutterApp
  plane: semantic
steps:
  - stepId: loadWorld
    world:
      file: ../escape.world.yaml
''');
      final traversalOut = StringBuffer();
      final traversalCode = await runVerify(
        <String>[
          'verify',
          '--case',
          traversalCase.path,
          '--preflight',
          '--format',
          'json',
          '--view',
          'full',
        ],
        stdout: traversalOut,
        stderr: StringBuffer(),
      );
      expect(traversalCode, cockpitVerifyBlockedExitCode);
      expect(traversalOut.toString(), contains('validationFailed'));
      expect(
        traversalOut.toString(),
        contains('Expected a confined relative path'),
      );

      writeCase('plain.case.yaml', 'plainCase', tags: const <String>['smoke']);
      final emptyUnshardedOut = StringBuffer();
      final emptyUnshardedCode = await runVerify(
        const <String>[
          'verify',
          '--case',
          'cockpit/e2e/cases/plain.case.yaml',
          '--tag',
          'nonexistent',
          '--preflight',
          '--format',
          'json',
          '--view',
          'full',
        ],
        stdout: emptyUnshardedOut,
        stderr: StringBuffer(),
      );
      expect(emptyUnshardedCode, cockpitVerifyBlockedExitCode);
      expect(emptyUnshardedOut.toString(), contains('emptySelection'));

      final emptyShardedZeroPreShardCode = await runVerify(
        const <String>[
          'verify',
          '--case',
          'cockpit/e2e/cases/plain.case.yaml',
          '--tag',
          'nonexistent',
          '--shard',
          '1/2',
          '--preflight',
          '--format',
          'json',
          '--view',
          'full',
        ],
        stdout: StringBuffer(),
        stderr: StringBuffer(),
      );
      expect(emptyShardedZeroPreShardCode, cockpitVerifyBlockedExitCode);

      final realEmptyCode = await runVerify(
        const <String>[
          'verify',
          '--case',
          'cockpit/e2e/cases/plain.case.yaml',
          '--tag',
          'nonexistent',
          '--isolated',
          '--format',
          'json',
        ],
        stdout: StringBuffer(),
        stderr: StringBuffer(),
        sessionLauncher:
            ({
              required request,
              required platform,
              required deviceId,
              required world,
              required timeout,
            }) async => throw StateError('Must not launch for empty selection'),
      );
      expect(realEmptyCode, cockpitVerifyBlockedExitCode);
    },
  );

  test(
    'verify merges referenced case tags when filtering suites and fails missing or regression-only performance budgets',
    () async {
      writeCase(
        'suite_tagged.case.yaml',
        'suiteTaggedCase',
        tags: const <String>['smoke'],
      );
      File(
          p.join(tempDir.path, 'cockpit', 'e2e', 'suites', 'tagged.suite.yaml'),
        )
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('''
schemaVersion: cockpit.test/v2
kind: suite
id: taggedSuite
cases:
  - id: entryOne
    source:
      kind: file
      relativePath: cockpit/e2e/cases/suite_tagged.case.yaml
      caseId: suiteTaggedCase
''');

      final tagOut = StringBuffer();
      final tagCode = await runVerify(
        const <String>[
          'verify',
          '--suite',
          'cockpit/e2e/suites/tagged.suite.yaml',
          '--tag',
          'smoke',
          '--preflight',
          '--format',
          'json',
          '--view',
          'full',
        ],
        stdout: tagOut,
        stderr: StringBuffer(),
      );
      expect(tagCode, cockpitVerifyPassedExitCode);
      final tagPayload = jsonDecode(tagOut.toString()) as Map<String, Object?>;
      expect(tagPayload['selectedCases'], <String>['taggedSuite:entryOne']);

      // Missing performance report fails configured budget.
      File(p.join(tempDir.path, 'missing_perf.yaml')).writeAsStringSync('''
schemaVersion: cockpit.config/v1
profiles:
  perf:
    platform: macos
    device: macos
    cases: [cockpit/e2e/cases/suite_tagged.case.yaml]
    performanceBudget:
      maxP95FrameMs: 16
''');
      final missingPerfOut = p.join(tempDir.path, 'missing_perf_out');
      final missingPerfCode = await runVerify(
        <String>[
          'verify',
          '--config',
          'missing_perf.yaml',
          '--profile',
          'perf',
          '--isolated',
          '--output-dir',
          missingPerfOut,
          '--format',
          'json',
        ],
        stdout: StringBuffer(),
        stderr: StringBuffer(),
        sessionLauncher:
            ({
              required request,
              required platform,
              required deviceId,
              required world,
              required timeout,
            }) async => CockpitVerifyLaunchedSession(
              session: CockpitWorkerHealthySession(
                sessionId: 's_no_perf',
                targetId: '${platform}_$deviceId',
                deviceResourceId: 'device:$platform:$deviceId',
                resourceId: 'session:no_perf',
                environment: CockpitTestTargetEnvironment.test,
                automationAdapter: RecordingAutomationAdapter(),
                healthCheck: () async => true,
              ),
              close: () async {},
            ),
      );
      expect(missingPerfCode, cockpitVerifyFailedExitCode);
      expect(
        File(p.join(missingPerfOut, 'handoff.json')).readAsStringSync(),
        contains('no performance report was captured'),
      );

      // Relative regression rule without external baseline fails explicitly.
      File(p.join(tempDir.path, 'regression_perf.yaml')).writeAsStringSync('''
schemaVersion: cockpit.config/v1
profiles:
  perf:
    platform: macos
    device: macos
    cases: [cockpit/e2e/cases/suite_tagged.case.yaml]
    performanceBudget:
      maxP95RegressionRatio: 0.1
''');
      final regPerfOut = p.join(tempDir.path, 'reg_perf_out');
      final regPerfCode = await runVerify(
        <String>[
          'verify',
          '--config',
          'regression_perf.yaml',
          '--profile',
          'perf',
          '--isolated',
          '--output-dir',
          regPerfOut,
          '--format',
          'json',
        ],
        stdout: StringBuffer(),
        stderr: StringBuffer(),
        sessionLauncher:
            ({
              required request,
              required platform,
              required deviceId,
              required world,
              required timeout,
            }) async => CockpitVerifyLaunchedSession(
              performanceReports: <Map<String, Object?>>[
                <String, Object?>{
                  'schema': 'cockpit.performance/v2',
                  'summary': const <String, Object?>{
                    'frames': 10,
                    'jank': 0,
                    'total': <String, Object?>{
                      'n': 10,
                      'p90': 8000,
                      'p99': 10000,
                    },
                  },
                },
              ],
              session: CockpitWorkerHealthySession(
                sessionId: 's_reg_perf',
                targetId: '${platform}_$deviceId',
                deviceResourceId: 'device:$platform:$deviceId',
                resourceId: 'session:reg_perf',
                environment: CockpitTestTargetEnvironment.test,
                automationAdapter: RecordingAutomationAdapter(),
                healthCheck: () async => true,
              ),
              close: () async {},
            ),
      );
      expect(regPerfCode, cockpitVerifyFailedExitCode);
      expect(
        File(p.join(regPerfOut, 'handoff.json')).readAsStringSync(),
        contains('maxP95RegressionRatio'),
      );
    },
  );

  test(
    '--world overrides profile.world, supports standalone --case --preflight, and resolves sibling bodyFile safely',
    () async {
      writeCase('world_override.case.yaml', 'worldOverrideCase');
      final worldsDir = Directory(p.join(tempDir.path, 'cockpit', 'worlds'))
        ..createSync(recursive: true);
      final assetDir = Directory(p.join(worldsDir.path, 'assets'))
        ..createSync(recursive: true);
      File(p.join(assetDir.path, 'foo.png')).writeAsBytesSync(<int>[1, 2, 3]);
      File(p.join(worldsDir.path, 'captured.yaml')).writeAsStringSync('''
schemaVersion: cockpit.world/v1
world: captured-world
http:
  - id: img
    path: /img.png
    status: 200
    bodyFile: assets/foo.png
''');
      File(p.join(worldsDir.path, 'escape.yaml')).writeAsStringSync('''
schemaVersion: cockpit.world/v1
world: escape-world
http:
  - id: img
    path: /img.png
    status: 200
    bodyFile: ../escape.png
''');
      File(p.join(worldsDir.path, 'missing_asset.yaml')).writeAsStringSync('''
schemaVersion: cockpit.world/v1
world: missing-asset-world
http:
  - id: img
    path: /img.png
    status: 200
    bodyFile: assets/missing.png
''');
      File(p.join(tempDir.path, 'cockpit.yaml')).writeAsStringSync('''
schemaVersion: cockpit.config/v1
profiles:
  smoke:
    platform: macos
    device: macos
    world: does-not-exist
    cases: [cockpit/e2e/cases/world_override.case.yaml]
''');

      // Override profile.world during preflight.
      final preflightOut = StringBuffer();
      final preflightCode = await runVerify(
        const <String>[
          'verify',
          '--profile',
          'smoke',
          '--world',
          'cockpit/worlds/captured.yaml',
          '--preflight',
          '--format',
          'json',
        ],
        stdout: preflightOut,
        stderr: StringBuffer(),
      );
      expect(
        preflightCode,
        cockpitVerifyPassedExitCode,
        reason: '$preflightOut',
      );

      // Override profile.world during live launch.
      CockpitDecodedWorldDocument? seenWorld;
      final liveCode = await runVerify(
        const <String>[
          'verify',
          '--profile',
          'smoke',
          '--world',
          'cockpit/worlds/captured.yaml',
          '--isolated',
          '--format',
          'json',
        ],
        stdout: StringBuffer(),
        stderr: StringBuffer(),
        sessionLauncher:
            ({
              required request,
              required platform,
              required deviceId,
              required world,
              required timeout,
            }) async {
              seenWorld = world;
              return CockpitVerifyLaunchedSession(
                session: CockpitWorkerHealthySession(
                  sessionId: 's_world_override',
                  targetId: '${platform}_$deviceId',
                  deviceResourceId: 'device:$platform:$deviceId',
                  resourceId: 'session:world_override',
                  environment: CockpitTestTargetEnvironment.test,
                  automationAdapter: RecordingAutomationAdapter(),
                  healthCheck: () async => true,
                ),
                close: () async {},
              );
            },
      );
      expect(liveCode, cockpitVerifyPassedExitCode);
      expect(seenWorld?.world.world, 'captured-world');
      expect(seenWorld?.assets, hasLength(1));

      // Standalone --case ... --world ... --preflight.
      final standaloneCode = await runVerify(
        const <String>[
          'verify',
          '--case',
          'cockpit/e2e/cases/world_override.case.yaml',
          '--world',
          'cockpit/worlds/captured.yaml',
          '--preflight',
          '--format',
          'json',
        ],
        stdout: StringBuffer(),
        stderr: StringBuffer(),
      );
      expect(standaloneCode, cockpitVerifyPassedExitCode);

      // Traversal bodyFile and missing sibling asset fail fast in preflight.
      final escapeCode = await runVerify(
        const <String>[
          'verify',
          '--case',
          'cockpit/e2e/cases/world_override.case.yaml',
          '--world',
          'cockpit/worlds/escape.yaml',
          '--preflight',
          '--format',
          'json',
        ],
        stdout: StringBuffer(),
        stderr: StringBuffer(),
      );
      expect(escapeCode, cockpitVerifyBlockedExitCode);

      // Case step referencing world file with missing sibling asset fails preflight.
      File(
        p.join(
          tempDir.path,
          'cockpit',
          'e2e',
          'cases',
          'missing_asset.case.yaml',
        ),
      ).writeAsStringSync('''
schemaVersion: cockpit.test/v2
kind: case
id: missingAssetCase
target:
  platform: macos
  targetKind: flutterApp
  plane: semantic
steps:
  - stepId: loadWorld
    world:
      file: cockpit/worlds/missing_asset.yaml
''');
      final missingOut = StringBuffer();
      final missingCode = await runVerify(
        const <String>[
          'verify',
          '--case',
          'cockpit/e2e/cases/missing_asset.case.yaml',
          '--preflight',
          '--format',
          'json',
        ],
        stdout: missingOut,
        stderr: StringBuffer(),
      );
      expect(missingCode, cockpitVerifyBlockedExitCode);
      expect(missingOut.toString(), contains('invalidWorld'));

      // Case step referencing world file with sibling asset passes preflight.
      File(
        p.join(
          tempDir.path,
          'cockpit',
          'e2e',
          'cases',
          'sibling_asset.case.yaml',
        ),
      ).writeAsStringSync('''
schemaVersion: cockpit.test/v2
kind: case
id: siblingAssetCase
target:
  platform: macos
  targetKind: flutterApp
  plane: semantic
steps:
  - stepId: loadWorld
    world:
      file: cockpit/worlds/captured.yaml
''');
      final siblingCode = await runVerify(
        const <String>[
          'verify',
          '--case',
          'cockpit/e2e/cases/sibling_asset.case.yaml',
          '--preflight',
          '--format',
          'json',
        ],
        stdout: StringBuffer(),
        stderr: StringBuffer(),
      );
      expect(siblingCode, cockpitVerifyPassedExitCode);
    },
  );

  test(
    'profile.world rejects absolute paths while CLI --world allows absolute paths outside the workspace',
    () async {
      final outsideDir = Directory(
        Directory.systemTemp
            .createTempSync('cockpit_verify_outside_world_')
            .resolveSymbolicLinksSync(),
      );
      addTearDown(() {
        if (outsideDir.existsSync()) outsideDir.deleteSync(recursive: true);
      });
      final outsideWorld = File(p.join(outsideDir.path, 'ext.world.yaml'))
        ..writeAsStringSync('''
schemaVersion: cockpit.world/v1
world: external-cli-world
''');
      writeCase('abs_world.case.yaml', 'absWorldCase');

      File(p.join(tempDir.path, 'cockpit.yaml')).writeAsStringSync('''
schemaVersion: cockpit.config/v1
project:
  name: abs_world_demo
profiles:
  badAbs:
    cases: [cockpit/e2e/cases/abs_world.case.yaml]
    world: ${jsonEncode(outsideWorld.path)}
  badInsideAbs:
    cases: [cockpit/e2e/cases/abs_world.case.yaml]
    world: ${jsonEncode(p.join(tempDir.path, 'cockpit', 'worlds', 'in.yaml'))}
''');
      File(p.join(tempDir.path, 'cockpit', 'worlds', 'in.yaml'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('schemaVersion: cockpit.world/v1\nworld: in\n');

      for (final profileName in const <String>['badAbs', 'badInsideAbs']) {
        final stderr = StringBuffer();
        final exitCode = await runVerify(
          <String>[
            'verify',
            '--profile',
            profileName,
            '--platform',
            'macos',
            '--device',
            'macos',
            '--isolated',
            '--format',
            'json',
          ],
          stdout: StringBuffer(),
          stderr: stderr,
          sessionLauncher:
              ({
                required request,
                required platform,
                required deviceId,
                required world,
                required timeout,
              }) async => throw StateError(
                'Session must not launch for rejected profile.world.',
              ),
        );
        expect(exitCode, isNot(cockpitVerifyPassedExitCode));
        expect(stderr.toString(), contains('workspace-relative'));
      }

      CockpitDecodedWorldDocument? seenWorld;
      final cliExitCode = await runVerify(
        <String>[
          'verify',
          '--case',
          'cockpit/e2e/cases/abs_world.case.yaml',
          '--world',
          outsideWorld.path,
          '--platform',
          'macos',
          '--device',
          'macos',
          '--isolated',
          '--format',
          'json',
        ],
        stdout: StringBuffer(),
        stderr: StringBuffer(),
        sessionLauncher:
            ({
              required request,
              required platform,
              required deviceId,
              required world,
              required timeout,
            }) async {
              seenWorld = world;
              return CockpitVerifyLaunchedSession(
                session: CockpitWorkerHealthySession(
                  sessionId: 's_abs_cli_world',
                  targetId: '${platform}_$deviceId',
                  deviceResourceId: 'device:$platform:$deviceId',
                  resourceId: 'session:abs_cli_world',
                  environment: CockpitTestTargetEnvironment.test,
                  automationAdapter: RecordingAutomationAdapter(),
                  healthCheck: () async => true,
                ),
                close: () async {},
              );
            },
      );
      expect(cliExitCode, cockpitVerifyPassedExitCode);
      expect(seenWorld?.world.world, 'external-cli-world');
    },
  );

  test(
    'profile.reports overrides suite report.formats on executed and empty-shard reports',
    () async {
      writeCase('report_override.case.yaml', 'reportOverrideCase');
      File(
          p.join(
            tempDir.path,
            'cockpit',
            'e2e',
            'suites',
            'report_override.suite.yaml',
          ),
        )
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('''
schemaVersion: cockpit.test/v2
kind: suite
id: reportOverrideSuite
report:
  formats: [json, junit, html, summary]
  includePassedAttempts: true
cases:
  - id: onlyCase
    source:
      kind: file
      relativePath: cockpit/e2e/cases/report_override.case.yaml
      caseId: reportOverrideCase
''');
      File(p.join(tempDir.path, 'cockpit.yaml')).writeAsStringSync('''
schemaVersion: cockpit.config/v1
project:
  name: report_override_demo
profiles:
  noJunit:
    suites: [cockpit/e2e/suites/report_override.suite.yaml]
    reports: [json, html, summary]
''');

      CockpitVerifyLaunchedSession fakeLauncher({
        required CockpitVerifyRequest request,
        required String platform,
        required String deviceId,
        required CockpitDecodedWorldDocument? world,
        required Duration timeout,
      }) => CockpitVerifyLaunchedSession(
        session: CockpitWorkerHealthySession(
          sessionId: 's_report_override',
          targetId: '${platform}_$deviceId',
          deviceResourceId: 'device:$platform:$deviceId',
          resourceId: 'session:report_override',
          environment: CockpitTestTargetEnvironment.test,
          automationAdapter: RecordingAutomationAdapter(),
          healthCheck: () async => true,
        ),
        close: () async {},
      );

      final outDir = p.join(tempDir.path, 'out-run');
      final stderr = StringBuffer();
      final exitCode = await runVerify(
        <String>[
          'verify',
          '--profile',
          'noJunit',
          '--platform',
          'macos',
          '--device',
          'macos',
          '--isolated',
          '--output-dir',
          outDir,
          '--format',
          'json',
        ],
        stdout: StringBuffer(),
        stderr: stderr,
        sessionLauncher:
            ({
              required request,
              required platform,
              required deviceId,
              required world,
              required timeout,
            }) async => fakeLauncher(
              request: request,
              platform: platform,
              deviceId: deviceId,
              world: world,
              timeout: timeout,
            ),
      );
      expect(exitCode, cockpitVerifyPassedExitCode, reason: stderr.toString());
      expect(File(p.join(outDir, 'report.json')).existsSync(), isTrue);
      expect(File(p.join(outDir, 'index.html')).existsSync(), isTrue);
      expect(File(p.join(outDir, 'summary.md')).existsSync(), isTrue);
      expect(File(p.join(outDir, 'junit.xml')).existsSync(), isFalse);

      final emptyOutDir = p.join(tempDir.path, 'out-empty-shard');
      final emptyStderr = StringBuffer();
      final emptyExitCode = await runVerify(
        <String>[
          'verify',
          '--profile',
          'noJunit',
          '--shard',
          '2/2',
          '--platform',
          'macos',
          '--device',
          'macos',
          '--isolated',
          '--output-dir',
          emptyOutDir,
          '--format',
          'json',
        ],
        stdout: StringBuffer(),
        stderr: emptyStderr,
        sessionLauncher:
            ({
              required request,
              required platform,
              required deviceId,
              required world,
              required timeout,
            }) async =>
                throw StateError('Empty shard must not launch a session.'),
      );
      expect(
        emptyExitCode,
        cockpitVerifyPassedExitCode,
        reason: emptyStderr.toString(),
      );
      expect(File(p.join(emptyOutDir, 'report.json')).existsSync(), isTrue);
      expect(File(p.join(emptyOutDir, 'index.html')).existsSync(), isTrue);
      expect(File(p.join(emptyOutDir, 'summary.md')).existsSync(), isTrue);
      expect(File(p.join(emptyOutDir, 'junit.xml')).existsSync(), isFalse);
    },
  );
}

final class _FakeProcessIdentityProbe implements CockpitProcessIdentityProbe {
  const _FakeProcessIdentityProbe(this._identities);

  final Map<int, String> _identities;

  @override
  Future<String?> readStartIdentity(int pid) async => _identities[pid];
}
