import 'dart:io';

import 'package:cockpit/src/application/cockpit_application_service_exception.dart';
import 'package:cockpit/src/foundation/cockpit_crash_evidence_collector.dart';
import 'package:cockpit/src/foundation/cockpit_host_coordinator.dart';
import 'package:cockpit/src/supervisor/cockpit_daemon_discovery.dart';
import 'package:cockpit/src/test/cockpit_test_document_compiler.dart';
import 'package:cockpit/src/test/cockpit_test_safety_policy.dart';
import 'package:cockpit/src/worker/cockpit_case_run_adapter.dart';
import 'package:cockpit/src/worker/cockpit_json_rpc_peer.dart';
import 'package:cockpit/src/worker/cockpit_worker_resource_grant.dart';
import 'package:cockpit/src/worker/cockpit_workspace_operation_registry.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support/cockpit_case_runner_test_support.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory(
      Directory.systemTemp
          .createTempSync('cockpit_case_adapter_test_')
          .resolveSymbolicLinksSync(),
    );
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  CockpitCompiledTestCase compileCase({String platform = 'macos'}) =>
      const CockpitTestDocumentCompiler().compile('''
schemaVersion: cockpit.test/v2
kind: case
id: sampleCase
target:
  platform: $platform
  targetKind: flutterApp
  plane: semantic
steps:
  - stepId: idle
    action:
      type: waitForUiIdle
''').compiled!
          as CockpitCompiledTestCase;

  List<CockpitWorkerResourceGrant> grants({
    required String deviceResourceId,
    required String sessionResourceId,
  }) {
    final expiresAt = DateTime.now().toUtc().add(const Duration(minutes: 5));
    return <CockpitWorkerResourceGrant>[
      CockpitWorkerResourceGrant(
        grantId: 'g_dev',
        leaseId: 'l_dev',
        workspaceId: 'ws_1',
        holderId: 'h_1',
        resourceKind: CockpitLeaseResourceKind.device,
        resourceId: deviceResourceId,
        expiresAt: expiresAt,
      ),
      CockpitWorkerResourceGrant(
        grantId: 'g_ses',
        leaseId: 'l_ses',
        workspaceId: 'ws_1',
        holderId: 'h_1',
        resourceKind: CockpitLeaseResourceKind.session,
        resourceId: sessionResourceId,
        expiresAt: expiresAt,
      ),
      CockpitWorkerResourceGrant(
        grantId: 'g_cap',
        leaseId: 'l_cap',
        workspaceId: 'ws_1',
        holderId: 'h_1',
        resourceKind: CockpitLeaseResourceKind.capture,
        resourceId: sessionResourceId,
        expiresAt: expiresAt,
      ),
      CockpitWorkerResourceGrant(
        grantId: 'g_rec',
        leaseId: 'l_rec',
        workspaceId: 'ws_1',
        holderId: 'h_1',
        resourceKind: CockpitLeaseResourceKind.recording,
        resourceId: sessionResourceId,
        expiresAt: expiresAt,
      ),
    ];
  }

  CockpitWorkspaceOperationContext contextFor(String idempotencyKey) =>
      CockpitWorkspaceOperationContext(
        workspaceId: 'ws_1',
        workspaceRoot: tempDir.path,
        requestId: 'run_${idempotencyKey.replaceAll('-', '_')}',
        deadline: DateTime.now().toUtc().add(const Duration(seconds: 5)),
        idempotencyKey: idempotencyKey,
        requiredFeatures: const <String>[],
        cancellation: CockpitRpcCancellation.detached(),
      );

  Map<String, Object?> submissionJson({
    required String idempotencyKey,
    required CockpitCompiledTestCase compiled,
  }) => CockpitRunSubmission(
    workspaceId: 'ws_1',
    idempotencyKey: CockpitIdempotencyKey(idempotencyKey),
    source: CockpitInlineCaseSource(
      testCase: compiled.testCase,
      sourceSha256: compiled.sourceSha256,
    ),
  ).toJson();

  test(
    'acquires and releases device lease, rejects busy contention with deviceBusy, and honors isolated',
    () async {
      final leaseFile = File(p.join(tempDir.path, 'leases', 'coord.json'));
      const ownerPid = 8181;
      final probe = _FakeProcessIdentityProbe(<int, String>{
        pid: 'self-id',
        ownerPid: 'other-id',
      });
      final owner = CockpitHostCoordinator(
        file: leaseFile,
        processIdentityProbe: probe,
        currentPid: ownerPid,
      );
      final coordinator = CockpitHostCoordinator(
        file: leaseFile,
        processIdentityProbe: probe,
        currentPid: pid,
      );
      final compiled = compileCase(platform: 'macos');
      final session = CockpitWorkerHealthySession(
        sessionId: 's_1',
        targetId: 't_1',
        deviceResourceId: 'device:macos-1',
        resourceId: 'res_1',
        environment: CockpitTestTargetEnvironment.test,
        automationAdapter: RecordingAutomationAdapter(),
        healthCheck: () async => true,
      );
      final sessions = _SingleSessionProvider(session);

      final held = await owner.acquire(
        resourceKey: 'device:macos:macos-1',
        workspacePath: tempDir.path,
        sessionLabel: 'other-run',
      );
      try {
        final busyFactory = CockpitCaseRunAdapterFactory(
          workspaceId: 'ws_1',
          projectId: 'proj_1',
          engineVersion: '1.0.0',
          runStateRoot: tempDir.path,
          caseIndex: _UnusedCaseIndex(),
          sessions: sessions,
          secretResolver: RecordingSecretResolver(''),
          safetyPolicy: const CockpitDenySensitiveSafetyPolicy(),
          hostCoordinator: coordinator,
        );
        final preparedBusy = await busyFactory.runAdapter().prepare(
          contextFor('idem-busy-01'),
          submissionJson(idempotencyKey: 'idem-busy-01', compiled: compiled),
        );
        await expectLater(
          preparedBusy.execute(
            grants(
              deviceResourceId: session.deviceResourceId,
              sessionResourceId: session.resourceId,
            ),
          ),
          throwsA(
            isA<CockpitApplicationServiceException>().having(
              (e) => e.code,
              'code',
              'deviceBusy',
            ),
          ),
        );

        final isolatedFactory = CockpitCaseRunAdapterFactory(
          workspaceId: 'ws_1',
          projectId: 'proj_1',
          engineVersion: '1.0.0',
          runStateRoot: tempDir.path,
          caseIndex: _UnusedCaseIndex(),
          sessions: sessions,
          secretResolver: RecordingSecretResolver(''),
          safetyPolicy: const CockpitDenySensitiveSafetyPolicy(),
          hostCoordinator: coordinator,
          isolated: true,
        );
        final preparedIsolated = await isolatedFactory.runAdapter().prepare(
          contextFor('idem-iso-01'),
          submissionJson(idempotencyKey: 'idem-iso-01', compiled: compiled),
        );
        final isolatedOutput = await preparedIsolated.execute(
          grants(
            deviceResourceId: session.deviceResourceId,
            sessionResourceId: session.resourceId,
          ),
        );
        expect(isolatedOutput['runId'], isNotNull);
      } finally {
        await held.release();
      }

      // Lease is acquired around execution and released even when execution throws.
      final failingSession = CockpitWorkerHealthySession(
        sessionId: 's_2',
        targetId: 't_1',
        deviceResourceId: 'device:macos-1',
        resourceId: 'res_2',
        environment: CockpitTestTargetEnvironment.test,
        automationAdapter: RecordingAutomationAdapter(),
        healthCheck: () async {
          final active = await coordinator.inspectResource(
            'device:macos:macos-1',
          );
          expect(active, isNotNull);
          expect(active!.ownerPid, pid);
          throw const CockpitApplicationServiceException(
            code: 'driverCrash',
            message: 'app died with abort',
            details: <String, Object?>{'exitCode': -6, 'stderr': 'boom abort'},
          );
        },
      );
      final crashFactory = CockpitCaseRunAdapterFactory(
        workspaceId: 'ws_1',
        projectId: 'proj_1',
        engineVersion: '1.0.0',
        runStateRoot: tempDir.path,
        caseIndex: _UnusedCaseIndex(),
        sessions: _SingleSessionProvider(failingSession),
        secretResolver: RecordingSecretResolver(''),
        safetyPolicy: const CockpitDenySensitiveSafetyPolicy(),
        hostCoordinator: coordinator,
        crashEvidenceCollector: CockpitCrashEvidenceCollector(
          runCommand: (_, _) async => ProcessResult(0, 0, '', ''),
        ),
      );
      final preparedCrash = await crashFactory.runAdapter().prepare(
        contextFor('idem-crash-01'),
        submissionJson(idempotencyKey: 'idem-crash-01', compiled: compiled),
      );
      await expectLater(
        preparedCrash.execute(
          grants(
            deviceResourceId: failingSession.deviceResourceId,
            sessionResourceId: failingSession.resourceId,
          ),
        ),
        throwsA(isA<CockpitApplicationServiceException>()),
      );
      expect(await coordinator.inspectResource('device:macos:macos-1'), isNull);
      final crashFile = File(
        p.join(tempDir.path, 'runs', 'run_idem_crash_01', 'cases'),
      );
      final crashEvidenceFiles = Directory(crashFile.path)
          .listSync(recursive: true)
          .whereType<File>()
          .where((file) => p.basename(file.path) == 'crash-evidence.json')
          .toList(growable: false);
      expect(crashEvidenceFiles, hasLength(1));
      final crashJson = crashEvidenceFiles.single.readAsStringSync();
      expect(crashJson, contains('SIGABRT'));
      expect(crashJson, contains('boom abort'));
    },
  );
}

final class _FakeProcessIdentityProbe implements CockpitProcessIdentityProbe {
  const _FakeProcessIdentityProbe(this._identities);

  final Map<int, String> _identities;

  @override
  Future<String?> readStartIdentity(int pid) async => _identities[pid];
}

final class _SingleSessionProvider implements CockpitWorkerSessionProvider {
  const _SingleSessionProvider(this.session);

  final CockpitWorkerHealthySession session;

  @override
  Future<CockpitWorkerHealthySession> selectHealthySession({
    required String? targetId,
    required CockpitTestTargetRequirements requirements,
    String? preferredResourceId,
  }) async => session;
}

final class _UnusedCaseIndex implements CockpitWorkerCaseIndex {
  @override
  Future<CockpitCompiledTestCase> resolve(
    CockpitIndexedCaseReference reference,
  ) => throw UnimplementedError();
}
