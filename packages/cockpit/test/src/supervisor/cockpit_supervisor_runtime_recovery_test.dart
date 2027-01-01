import 'dart:io';

import 'package:cockpit/src/foundation/cockpit_home.dart';
import 'package:cockpit/src/foundation/cockpit_locked_json_store.dart';
import 'package:cockpit/src/foundation/cockpit_permissions.dart';
import 'package:cockpit/src/foundation/cockpit_storage_key.dart';
import 'package:cockpit/src/supervisor/cockpit_supervisor_run_projection.dart';
import 'package:cockpit/src/supervisor/cockpit_supervisor_runtime.dart';
import 'package:cockpit/src/worker/cockpit_worker_protocol_request.dart';
import 'package:cockpit/src/worker/cockpit_worker_value_reader.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test(
    'cockpitConfinedRootPath rejects dangling symlinks pointing outside root',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'cockpit-confined-root-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final rootDir = await Directory(p.join(temp.path, 'root')).create();
      final canonicalRoot = await rootDir.resolveSymbolicLinks();
      final outsideMissing = p.join(temp.path, 'outside-missing');
      final danglingLink = p.join(canonicalRoot, 'escape-link');
      await Link(danglingLink).create(outsideMissing);

      await expectLater(
        cockpitConfinedRootPath(canonicalRoot, danglingLink),
        throwsA(isA<CockpitApiException>()),
      );
      await expectLater(
        cockpitConfinedRootPath(canonicalRoot, p.join(danglingLink, 'nested')),
        throwsA(isA<CockpitApiException>()),
      );
    },
  );

  test(
    'CockpitSupervisorRuntime recovers zombie queued and running runs on restart',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'cockpit-zombie-recovery-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final homeDir = await Directory(p.join(temp.path, 'home')).create();
      final canonicalHome = await homeDir.resolveSymbolicLinks();
      final rootDir = await Directory(p.join(temp.path, 'projects')).create();
      final workspaceDir = await Directory(
        p.join(rootDir.path, 'app'),
      ).create();
      await File(
        p.join(workspaceDir.path, 'pubspec.yaml'),
      ).writeAsString('name: zombie_sample\n');
      final workerStub = File(p.join(canonicalHome, 'worker_stub.dart'));
      await workerStub.writeAsString('void main() {}\n');

      final platform = Platform.isWindows
          ? CockpitHostPlatform.windows
          : Platform.isMacOS
          ? CockpitHostPlatform.macos
          : CockpitHostPlatform.linux;
      final resolver = CockpitHomeResolver(
        platform: platform,
        environment: <String, String>{'COCKPIT_HOME': canonicalHome},
        userHome: temp.path,
      );

      final first = await CockpitSupervisorRuntime.initialize(
        homeResolver: resolver,
        dartExecutable: Platform.resolvedExecutable,
        workerEntrypoint: workerStub.path,
      );
      final root = await first.registerRoot(
        CockpitRootRegistration(path: rootDir.path),
      );
      final workspace = await first.registerWorkspace(
        CockpitWorkspaceRegistration(
          rootId: root.rootId,
          path: workspaceDir.path,
        ),
      );
      final now = DateTime.now().toUtc();
      final queuedAdmit = await first.runAdmissions.admit(
        workspaceId: workspace.workspaceId,
        idempotencyKey: 'zombie-queued',
        fingerprint: '1' * 64,
        projectId: workspace.projectId,
        documentKind: CockpitRunDocumentKind.testCase,
        documentId: 'caseQueued',
        sourceSha256: 'a' * 64,
        submittedAt: now,
      );
      final runningAdmit = await first.runAdmissions.admit(
        workspaceId: workspace.workspaceId,
        idempotencyKey: 'zombie-running',
        fingerprint: '2' * 64,
        projectId: workspace.projectId,
        documentKind: CockpitRunDocumentKind.testCase,
        documentId: 'caseRunning',
        sourceSha256: 'b' * 64,
        submittedAt: now,
      );
      final hardener = platform == CockpitHostPlatform.windows
          ? const CockpitWindowsAclPermissionHardener()
          : const CockpitPosixPermissionHardener();
      final syncer = CockpitSystemDirectorySyncer(platform);
      final projection = CockpitSupervisorRunProjection(
        workspaceId: workspace.workspaceId,
        stateRoot: p.join(
          canonicalHome,
          'w',
          cockpitStorageKey(workspace.workspaceId),
        ),
        permissionHardener: hardener,
        directorySyncer: syncer,
        retentionIndex: CockpitScopedSupervisorRunRetentionIndex(
          first.resources.identity.references,
        ),
        admissionValidator:
            ({required runId, required projectId, required caseId}) =>
                first.runAdmissions.validateOwner(
                  workspaceId: workspace.workspaceId,
                  runId: runId,
                  projectId: projectId,
                  caseId: caseId,
                ),
      );
      await projection.publish(
        CockpitWorkerPublishEventBatchRequest(
          protocolVersion: cockpitWorkerProtocolVersion,
          workspaceId: workspace.workspaceId,
          requestId: 'publish-running',
          deadline: now.add(const Duration(seconds: 30)),
          idempotencyKey: 'publish-running',
          runId: runningAdmit.admission.runId,
          afterSequence: 0,
          events: <CockpitRunEvent>[
            CockpitRunEvent(
              eventId: 'event_running_1',
              sequence: 1,
              timestamp: now,
              kind: 'run.running',
              entityKind: CockpitRunEventEntityKind.run,
              projectId: workspace.projectId,
              workspaceId: workspace.workspaceId,
              runId: runningAdmit.admission.runId,
              lifecycle: CockpitRunLifecycle.running,
            ),
          ],
        ),
      );
      await first.shutdown(cancel: false, emergency: true);

      // Re-initialize simulating daemon restart.
      final restarted = await CockpitSupervisorRuntime.initialize(
        homeResolver: resolver,
        dartExecutable: Platform.resolvedExecutable,
        workerEntrypoint: workerStub.path,
      );
      addTearDown(() => restarted.shutdown(cancel: false, emergency: true));

      final queuedRun = await restarted.run(queuedAdmit.admission.runId);
      expect(queuedRun.lifecycle, CockpitRunLifecycle.completed);
      expect(queuedRun.outcome, CockpitRunOutcome.failed);
      expect(queuedRun.failure?.primary.code, 'daemonRestarted');

      final runningRun = await restarted.run(runningAdmit.admission.runId);
      expect(runningRun.lifecycle, CockpitRunLifecycle.completed);
      expect(runningRun.outcome, CockpitRunOutcome.failed);
      expect(runningRun.failure?.primary.code, 'daemonRestarted');
    },
  );

  test(
    'CockpitSupervisorRuntime recovers interrupted and preserves completed >4096-event runs on restart',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'cockpit-large-run-recovery-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final homeDir = await Directory(p.join(temp.path, 'home')).create();
      final canonicalHome = await homeDir.resolveSymbolicLinks();
      final rootDir = await Directory(p.join(temp.path, 'projects')).create();
      final workspaceDir = await Directory(
        p.join(rootDir.path, 'app'),
      ).create();
      await File(
        p.join(workspaceDir.path, 'pubspec.yaml'),
      ).writeAsString('name: large_run_sample\n');
      final workerStub = File(p.join(canonicalHome, 'worker_stub.dart'));
      await workerStub.writeAsString('void main() {}\n');

      final platform = Platform.isWindows
          ? CockpitHostPlatform.windows
          : Platform.isMacOS
          ? CockpitHostPlatform.macos
          : CockpitHostPlatform.linux;
      final resolver = CockpitHomeResolver(
        platform: platform,
        environment: <String, String>{'COCKPIT_HOME': canonicalHome},
        userHome: temp.path,
      );

      final first = await CockpitSupervisorRuntime.initialize(
        homeResolver: resolver,
        dartExecutable: Platform.resolvedExecutable,
        workerEntrypoint: workerStub.path,
      );
      final root = await first.registerRoot(
        CockpitRootRegistration(path: rootDir.path),
      );
      final workspace = await first.registerWorkspace(
        CockpitWorkspaceRegistration(
          rootId: root.rootId,
          path: workspaceDir.path,
        ),
      );
      final now = DateTime.now().toUtc();
      final interruptedAdmit = await first.runAdmissions.admit(
        workspaceId: workspace.workspaceId,
        idempotencyKey: 'large-interrupted',
        fingerprint: '3' * 64,
        projectId: workspace.projectId,
        documentKind: CockpitRunDocumentKind.testCase,
        documentId: 'caseLargeInterrupted',
        sourceSha256: 'c' * 64,
        submittedAt: now,
      );
      final completedAdmit = await first.runAdmissions.admit(
        workspaceId: workspace.workspaceId,
        idempotencyKey: 'large-completed',
        fingerprint: '4' * 64,
        projectId: workspace.projectId,
        documentKind: CockpitRunDocumentKind.testCase,
        documentId: 'caseLargeCompleted',
        sourceSha256: 'd' * 64,
        submittedAt: now,
      );
      final passedAdmit = await first.runAdmissions.admit(
        workspaceId: workspace.workspaceId,
        idempotencyKey: 'large-passed',
        fingerprint: '5' * 64,
        projectId: workspace.projectId,
        documentKind: CockpitRunDocumentKind.testCase,
        documentId: 'caseLargePassed',
        sourceSha256: 'e' * 64,
        submittedAt: now,
      );
      final hardener = platform == CockpitHostPlatform.windows
          ? const CockpitWindowsAclPermissionHardener()
          : const CockpitPosixPermissionHardener();
      final syncer = CockpitSystemDirectorySyncer(platform);
      final projection = CockpitSupervisorRunProjection(
        workspaceId: workspace.workspaceId,
        stateRoot: p.join(
          canonicalHome,
          'w',
          cockpitStorageKey(workspace.workspaceId),
        ),
        permissionHardener: hardener,
        directorySyncer: syncer,
        retentionIndex: CockpitScopedSupervisorRunRetentionIndex(
          first.resources.identity.references,
        ),
        admissionValidator:
            ({required runId, required projectId, required caseId}) =>
                first.runAdmissions.validateOwner(
                  workspaceId: workspace.workspaceId,
                  runId: runId,
                  projectId: projectId,
                  caseId: caseId,
                ),
      );

      List<CockpitRunEvent> buildEvents({
        required String runId,
        required String eventPrefix,
        required String caseId,
        required int total,
        CockpitRunOutcome? terminalOutcome,
      }) => <CockpitRunEvent>[
        CockpitRunEvent(
          eventId: '${eventPrefix}_1',
          sequence: 1,
          timestamp: now,
          kind: 'run.running',
          entityKind: CockpitRunEventEntityKind.run,
          projectId: workspace.projectId,
          workspaceId: workspace.workspaceId,
          runId: runId,
          lifecycle: CockpitRunLifecycle.running,
        ),
        for (var sequence = 2; sequence < total; sequence += 1)
          CockpitRunEvent(
            eventId: '${eventPrefix}_$sequence',
            sequence: sequence,
            timestamp: now.add(Duration(milliseconds: sequence)),
            kind: 'step.completed',
            entityKind: CockpitRunEventEntityKind.step,
            projectId: workspace.projectId,
            workspaceId: workspace.workspaceId,
            runId: runId,
            caseId: caseId,
            attemptId: '${eventPrefix}_attempt_1',
            stepExecutionId: 'step_$sequence',
            stepStatus: CockpitTestStepStatus.passed,
          ),
        CockpitRunEvent(
          eventId: '${eventPrefix}_$total',
          sequence: total,
          timestamp: now.add(Duration(milliseconds: total)),
          kind: terminalOutcome == null
              ? 'step.completed'
              : 'run.${terminalOutcome.name}',
          entityKind: terminalOutcome == null
              ? CockpitRunEventEntityKind.step
              : CockpitRunEventEntityKind.run,
          projectId: workspace.projectId,
          workspaceId: workspace.workspaceId,
          runId: runId,
          caseId: terminalOutcome == null ? caseId : null,
          attemptId: terminalOutcome == null
              ? '${eventPrefix}_attempt_1'
              : null,
          stepExecutionId: terminalOutcome == null ? 'step_$total' : null,
          lifecycle: terminalOutcome == null
              ? null
              : CockpitRunLifecycle.completed,
          outcome: terminalOutcome,
          stability: terminalOutcome == null
              ? null
              : CockpitRunStability.stable,
          stepStatus: terminalOutcome == null
              ? CockpitTestStepStatus.passed
              : null,
          failure: terminalOutcome == CockpitRunOutcome.failed
              ? CockpitFailure(
                  primary: CockpitApiError(
                    code: CockpitErrorCode.assertionFailed,
                    category: CockpitErrorCategory.assertion,
                    message: 'Assertion mismatch in final step.',
                    retryable: false,
                    responsibleLayer: CockpitResponsibleLayer.application,
                  ),
                )
              : null,
        ),
      ];

      await projection.rebuildRunFromWorkerTruth(
        runId: interruptedAdmit.admission.runId,
        events: buildEvents(
          runId: interruptedAdmit.admission.runId,
          eventPrefix: 'event_large_int',
          caseId: 'caseLargeInterrupted',
          total: 4100,
        ),
      );
      await projection.rebuildRunFromWorkerTruth(
        runId: completedAdmit.admission.runId,
        events: buildEvents(
          runId: completedAdmit.admission.runId,
          eventPrefix: 'event_large_done',
          caseId: 'caseLargeCompleted',
          total: 4100,
          terminalOutcome: CockpitRunOutcome.failed,
        ),
      );
      await projection.rebuildRunFromWorkerTruth(
        runId: passedAdmit.admission.runId,
        events: buildEvents(
          runId: passedAdmit.admission.runId,
          eventPrefix: 'event_large_pass',
          caseId: 'caseLargePassed',
          total: 4100,
          terminalOutcome: CockpitRunOutcome.passed,
        ),
      );

      // Before restart, an in-flight >4096-event run must remain running with
      // its original startedAt instead of regressing to queued.
      final inFlightBeforeRestart = await first.run(
        interruptedAdmit.admission.runId,
      );
      expect(inFlightBeforeRestart.lifecycle, CockpitRunLifecycle.running);
      expect(inFlightBeforeRestart.startedAt, now);

      // Confirm replay(afterSequence: 0) indeed hits the gap window.
      final intReplay = await projection.readEvents(
        interruptedAdmit.admission.runId,
        afterSequence: 0,
        maximumEvents: 4096,
      );
      expect(intReplay.hasGap, isTrue);
      expect(intReplay.events, isEmpty);
      final doneReplay = await projection.readEvents(
        completedAdmit.admission.runId,
        afterSequence: 0,
        maximumEvents: 4096,
      );
      expect(doneReplay.hasGap, isTrue);
      expect(doneReplay.events, isEmpty);
      final passReplay = await projection.readEvents(
        passedAdmit.admission.runId,
        afterSequence: 0,
        maximumEvents: 4096,
      );
      expect(passReplay.hasGap, isTrue);
      expect(passReplay.events, isEmpty);
      await first.shutdown(cancel: false, emergency: true);

      // Restart must not crash on sequence: 1 conflict and must preserve truth.
      final restarted = await CockpitSupervisorRuntime.initialize(
        homeResolver: resolver,
        dartExecutable: Platform.resolvedExecutable,
        workerEntrypoint: workerStub.path,
      );
      addTearDown(() => restarted.shutdown(cancel: false, emergency: true));

      final interruptedRun = await restarted.run(
        interruptedAdmit.admission.runId,
      );
      expect(interruptedRun.lifecycle, CockpitRunLifecycle.completed);
      expect(interruptedRun.outcome, CockpitRunOutcome.failed);
      expect(interruptedRun.failure?.primary.code, 'daemonRestarted');
      expect(interruptedRun.startedAt, now);
      final appendedTerminal = await restarted.events(
        interruptedAdmit.admission.runId,
        4100,
      );
      expect(appendedTerminal.events, hasLength(1));
      expect(appendedTerminal.events.single.sequence, 4101);
      expect(
        appendedTerminal.events.single.failure?.primary.code,
        'daemonRestarted',
      );

      final completedRun = await restarted.run(completedAdmit.admission.runId);
      expect(completedRun.lifecycle, CockpitRunLifecycle.completed);
      expect(completedRun.outcome, CockpitRunOutcome.failed);
      expect(completedRun.startedAt, now);
      expect(
        completedRun.failure?.primary.code,
        CockpitErrorCode.assertionFailed,
      );

      final passedRun = await restarted.run(passedAdmit.admission.runId);
      expect(passedRun.lifecycle, CockpitRunLifecycle.completed);
      expect(passedRun.outcome, CockpitRunOutcome.passed);
      expect(passedRun.startedAt, now);

      final listed = await restarted.runs(
        workspace.workspaceId,
        offset: 0,
        limit: 10,
      );
      expect(
        listed.items
            .singleWhere((r) => r.runId == completedAdmit.admission.runId)
            .lifecycle,
        CockpitRunLifecycle.completed,
      );
      final listedPassed = listed.items.singleWhere(
        (r) => r.runId == passedAdmit.admission.runId,
      );
      expect(listedPassed.lifecycle, CockpitRunLifecycle.completed);
      expect(listedPassed.outcome, CockpitRunOutcome.passed);
      expect(listedPassed.startedAt, now);

      final cancellation = await restarted.cancelRun(
        completedAdmit.admission.runId,
        CockpitRunCancellationRequest(
          idempotencyKey: CockpitIdempotencyKey('cancel-large-done'),
        ),
      );
      expect(cancellation.replayed, isTrue);
      final afterCancel = await restarted.events(
        completedAdmit.admission.runId,
        4100,
      );
      expect(afterCancel.events, isEmpty);

      final passedCancellation = await restarted.cancelRun(
        passedAdmit.admission.runId,
        CockpitRunCancellationRequest(
          idempotencyKey: CockpitIdempotencyKey('cancel-large-pass'),
        ),
      );
      expect(passedCancellation.replayed, isTrue);
      final afterPassedCancel = await restarted.events(
        passedAdmit.admission.runId,
        4100,
      );
      expect(afterPassedCancel.events, isEmpty);
    },
  );
}
