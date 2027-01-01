import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/foundation/cockpit_locked_json_store.dart';
import 'package:cockpit/src/foundation/cockpit_permissions.dart';
import 'package:cockpit/src/foundation/cockpit_version.dart';
import 'package:cockpit/src/infrastructure/cockpit_process_manager.dart';
import 'package:cockpit/src/supervisor/cockpit_local_worker_launcher.dart';
import 'package:cockpit/src/supervisor/cockpit_supervisor_run_projection.dart';
import 'package:cockpit/src/supervisor/cockpit_worker_pool.dart';
import 'package:cockpit/src/worker/cockpit_worker_protocol_request.dart';
import 'package:cockpit/src/worker/cockpit_worker_value_reader.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory temporary;
  late String stateRoot;

  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('cockpit-projection-');
    stateRoot = await temporary.resolveSymbolicLinks();
  });

  tearDown(() async {
    if (await temporary.exists()) await temporary.delete(recursive: true);
  });

  test(
    'duplicate publish converges after the persisted response is lost',
    () async {
      final request = _publish(
        'runA',
        afterSequence: 0,
        events: [_event('runA', 1)],
      );
      expect(
        (await _projection(
          stateRoot,
        ).publish(request)).highestContiguousSequence,
        1,
      );

      final restarted = _projection(stateRoot);
      final duplicate = await restarted.publish(request);

      expect(duplicate.highestContiguousSequence, 1);
      expect(
        (await restarted.readEvents('runA', afterSequence: 0)).events,
        hasLength(1),
      );
    },
  );

  test(
    'reads and locates multiple runs from one projection snapshot',
    () async {
      final projection = _projection(stateRoot);
      await projection.publish(
        _publish('runA', afterSequence: 0, events: [_event('runA', 1)]),
      );
      await projection.publish(
        _publish('runB', afterSequence: 0, events: [_event('runB', 1)]),
      );

      final replays = await projection.readEventsForRuns(const <String>[
        'runA',
        'runB',
        'runMissing',
      ], afterSequence: 0);
      final contained = await projection.containedRunIds(const <String>[
        'runA',
        'runB',
        'runMissing',
      ]);

      expect(replays['runA']!.events.single.runId, 'runA');
      expect(replays['runB']!.events.single.runId, 'runB');
      expect(replays['runMissing']!.events, isEmpty);
      expect(contained, <String>{'runA', 'runB'});
    },
  );

  test('rejects a global event id conflict across runs', () async {
    final projection = _projection(stateRoot);
    await projection.publish(
      _publish(
        'runA',
        afterSequence: 0,
        events: [_event('runA', 1, id: 'shared')],
      ),
    );

    await expectLater(
      projection.publish(
        _publish(
          'runB',
          afterSequence: 0,
          events: [_event('runB', 1, id: 'shared')],
        ),
      ),
      throwsA(isA<FormatException>()),
    );
  });

  test('reports an explicit contiguous publication gap', () async {
    final projection = _projection(stateRoot);
    await projection.publish(
      _publish('runA', afterSequence: 0, events: [_event('runA', 1)]),
    );

    final gap = await projection.publish(
      _publish('runA', afterSequence: 2, events: [_event('runA', 3)]),
    );

    expect(gap.highestContiguousSequence, 1);
    expect(gap.replayAfterSequence, 1);
  });

  test('terminal Supervisor truth stops conflicting worker replay', () async {
    final projection = _projection(stateRoot);
    await projection.publish(
      _publish('runA', afterSequence: 0, events: [_event('runA', 1)]),
    );
    await projection.publish(
      _publish(
        'runA',
        afterSequence: 1,
        events: <CockpitRunEvent>[
          _event(
            'runA',
            2,
            id: 'supervisor-terminal',
            kind: 'run.interrupted',
            lifecycle: CockpitRunLifecycle.completed,
            outcome: CockpitRunOutcome.interrupted,
            stability: CockpitRunStability.unknown,
            failure: _interruptedFailure(),
          ),
        ],
      ),
    );

    final replay = await projection.publish(
      _publish(
        'runA',
        afterSequence: 1,
        events: <CockpitRunEvent>[_event('runA', 2, id: 'worker-conflict')],
      ),
    );

    expect(replay.terminal, isTrue);
    expect(replay.highestContiguousSequence, 2);
    final events = await projection.readEvents('runA', afterSequence: 0);
    expect(events.events.last.eventId, 'supervisor-terminal');
  });

  test(
    'preflights the event owner bound without a partial projection write',
    () async {
      final projection = _projection(stateRoot, maximumEventOwners: 3);
      await projection.publish(
        _publish(
          'runA',
          afterSequence: 0,
          events: [_event('runA', 1), _event('runA', 2)],
        ),
      );

      await expectLater(
        projection.publish(
          _publish(
            'runA',
            afterSequence: 2,
            events: [_event('runA', 3), _event('runA', 4)],
          ),
        ),
        throwsA(isA<FormatException>()),
      );

      final reopened = _projection(stateRoot, maximumEventOwners: 3);
      final replay = await reopened.readEvents('runA', afterSequence: 0);
      expect(
        replay.events.map((event) => event.sequence),
        orderedEquals(<int>[1, 2]),
      );
    },
  );

  test('validates the persisted event owner bound when reopening', () async {
    final projection = _projection(stateRoot, maximumEventOwners: 2);
    await projection.publish(
      _publish(
        'runA',
        afterSequence: 0,
        events: [_event('runA', 1), _event('runA', 2)],
      ),
    );

    await expectLater(
      _projection(
        stateRoot,
        maximumEventOwners: 1,
      ).readEvents('runA', afterSequence: 0),
      throwsA(isA<FormatException>()),
    );
  });

  test(
    'exposes a retained-buffer replay boundary instead of skipping',
    () async {
      final projection = _projection(
        stateRoot,
        maximumRetainedEventsPerRun: 256,
      );
      await projection.publish(
        _publish(
          'runA',
          afterSequence: 0,
          events: [
            for (var sequence = 1; sequence <= 256; sequence++)
              _event('runA', sequence),
          ],
        ),
      );
      await projection.publish(
        _publish(
          'runA',
          afterSequence: 256,
          events: [
            for (var sequence = 257; sequence <= 300; sequence++)
              _event('runA', sequence),
          ],
        ),
      );

      final replay = await projection.readEvents('runA', afterSequence: 0);

      expect(replay.events, isEmpty);
      expect(replay.boundary?.hasGap, isTrue);
      expect(replay.boundary?.earliestAvailableSequence, 45);
      expect(replay.boundary?.latestAvailableSequence, 300);
      await expectLater(
        projection.publish(
          _publish(
            'runB',
            afterSequence: 0,
            events: <CockpitRunEvent>[_event('runB', 1, id: 'event-runA-1')],
          ),
        ),
        throwsA(isA<FormatException>()),
      );

      final exactReplay = await projection.publish(
        _publish(
          'runA',
          afterSequence: 0,
          events: <CockpitRunEvent>[_event('runA', 1)],
        ),
      );
      expect(exactReplay.highestContiguousSequence, 300);
      await expectLater(
        projection.publish(
          _publish(
            'runA',
            afterSequence: 0,
            events: <CockpitRunEvent>[
              _event('runA', 1, id: 'changed-event-id'),
            ],
          ),
        ),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        projection.publish(
          _publish(
            'runA',
            afterSequence: 0,
            events: <CockpitRunEvent>[
              _event('runA', 1, timestamp: DateTime.utc(2026, 7, 23)),
            ],
          ),
        ),
        throwsA(isA<FormatException>()),
      );
    },
  );

  test('rebuild indexes owners for events outside the replay buffer', () async {
    final projection = _projection(
      stateRoot,
      maximumRetainedEventsPerRun: 256,
      maximumEventOwners: 300,
    );
    await projection.rebuildRunFromWorkerTruth(
      runId: 'runA',
      events: <CockpitRunEvent>[
        for (var sequence = 1; sequence <= 300; sequence++)
          _event('runA', sequence),
      ],
    );

    final replay = await projection.readEvents('runA', afterSequence: 44);
    expect(replay.boundary?.earliestAvailableSequence, 45);
    await expectLater(
      projection.publish(
        _publish(
          'runB',
          afterSequence: 0,
          events: [_event('runB', 1, id: 'event-runA-1')],
        ),
      ),
      throwsA(isA<FormatException>()),
    );
  });

  test(
    'retains runningEvent across tail eviction, reopen, and passed completion',
    () async {
      final startedAt = DateTime.utc(2026, 7, 22, 12);
      final projection = _projection(
        stateRoot,
        maximumRetainedEventsPerRun: 256,
        maximumEventOwners: 400,
      );
      await projection.publish(
        _publish(
          'runA',
          afterSequence: 0,
          events: <CockpitRunEvent>[
            _event('runA', 1, kind: 'run.running', timestamp: startedAt),
            for (var sequence = 2; sequence <= 256; sequence += 1)
              _stepEvent(
                'runA',
                sequence,
                timestamp: startedAt.add(Duration(milliseconds: sequence)),
              ),
          ],
        ),
      );
      await projection.publish(
        _publish(
          'runA',
          afterSequence: 256,
          events: <CockpitRunEvent>[
            for (var sequence = 257; sequence <= 300; sequence += 1)
              _stepEvent(
                'runA',
                sequence,
                timestamp: startedAt.add(Duration(milliseconds: sequence)),
              ),
          ],
        ),
      );

      final reopened = _projection(
        stateRoot,
        maximumRetainedEventsPerRun: 256,
        maximumEventOwners: 400,
      );
      final inFlight = await reopened.readRunSummary('runA');
      expect(inFlight?.lifecycle, CockpitRunLifecycle.running);
      expect(inFlight?.runningEvent?.timestamp, startedAt);

      await reopened.publish(
        _publish(
          'runA',
          afterSequence: 300,
          events: <CockpitRunEvent>[
            _event(
              'runA',
              301,
              kind: 'run.passed',
              timestamp: startedAt.add(const Duration(seconds: 5)),
              lifecycle: CockpitRunLifecycle.completed,
              outcome: CockpitRunOutcome.passed,
              stability: CockpitRunStability.stable,
            ),
          ],
        ),
      );

      final afterPass = await _projection(
        stateRoot,
        maximumRetainedEventsPerRun: 256,
        maximumEventOwners: 400,
      ).readRunSummary('runA');
      expect(afterPass?.lifecycle, CockpitRunLifecycle.completed);
      expect(afterPass?.outcome, CockpitRunOutcome.passed);
      expect(afterPass?.runningEvent?.timestamp, startedAt);

      // Tampering with persisted runningEvent fails durable index validation.
      final file = File(
        p.join(stateRoot, 'supervisor_projection', 'projection.json'),
      );
      final decoded =
          jsonDecode(await file.readAsString()) as Map<String, Object?>;
      final run =
          (decoded['runs']! as Map<String, Object?>)['runA']!
              as Map<String, Object?>;
      final running = run['runningEvent']! as Map<String, Object?>;
      running['timestamp'] = startedAt
          .add(const Duration(minutes: 1))
          .toIso8601String();
      await file.writeAsString(jsonEncode(decoded), flush: true);
      await expectLater(
        _projection(
          stateRoot,
          maximumRetainedEventsPerRun: 256,
          maximumEventOwners: 400,
        ).readRunSummary('runA'),
        throwsA(isA<FormatException>()),
      );
    },
  );

  test('keeps a failed release durable and rejects further writes', () async {
    final retention = _FailingReleaseRetentionIndex(failBeforeRelease: true);
    final projection = _projection(stateRoot, retentionIndex: retention);
    await projection.publish(
      _publish(
        'runA',
        afterSequence: 0,
        events: [_event('runA', 1, id: 'shared')],
      ),
    );

    await expectLater(
      projection.releaseRetainedRun('runA'),
      throwsA(isA<StateError>()),
    );
    expect(
      (await projection.readEvents('runA', afterSequence: 0)).events,
      hasLength(1),
    );
    await expectLater(
      projection.publish(
        _publish('runA', afterSequence: 1, events: [_event('runA', 2)]),
      ),
      throwsA(isA<FormatException>()),
    );
    await expectLater(
      projection.rebuildRunFromWorkerTruth(
        runId: 'runA',
        events: [_event('runA', 1)],
      ),
      throwsA(isA<FormatException>()),
    );
    await expectLater(
      projection.publish(
        _publish(
          'runB',
          afterSequence: 0,
          events: [_event('runB', 1, id: 'shared')],
        ),
      ),
      throwsA(isA<FormatException>()),
    );

    await projection.releaseRetainedRun('runA');
    expect(retention.releaseAttempts, 2);
    expect(
      (await projection.publish(
        _publish(
          'runB',
          afterSequence: 0,
          events: [_event('runB', 1, id: 'shared')],
        ),
      )).highestContiguousSequence,
      1,
    );
  });

  test('resumes an ambiguous retention release after restart', () async {
    final retention = _FailingReleaseRetentionIndex(failAfterRelease: true);
    final projection = _projection(stateRoot, retentionIndex: retention);
    await projection.publish(
      _publish(
        'runA',
        afterSequence: 0,
        events: [_event('runA', 1, id: 'shared')],
      ),
    );

    await expectLater(
      projection.releaseRetainedRun('runA'),
      throwsA(isA<StateError>()),
    );
    expect(retention.releaseAttempts, 1);
    expect(retention.externalReleases, 1);

    final restarted = _projection(stateRoot, retentionIndex: retention);
    await restarted.resumePendingRetentionReleases();

    expect(retention.releaseAttempts, 2);
    expect(retention.externalReleases, 1);
    expect(
      (await restarted.readEvents('runA', afterSequence: 0)).events,
      isEmpty,
    );
    expect(
      (await restarted.publish(
        _publish(
          'runB',
          afterSequence: 0,
          events: [_event('runB', 1, id: 'shared')],
        ),
      )).highestContiguousSequence,
      1,
    );
  });

  test('launcher resumes pending releases before spawning a worker', () async {
    final retention = _FailingReleaseRetentionIndex(failAfterRelease: true);
    final projection = _projection(stateRoot, retentionIndex: retention);
    await projection.publish(
      _publish('runA', afterSequence: 0, events: [_event('runA', 1)]),
    );
    await expectLater(
      projection.releaseRetainedRun('runA'),
      throwsA(isA<StateError>()),
    );
    final processes = _RejectingProcessManager();
    final launcher = CockpitLocalWorkerLauncher(
      dartExecutable: 'dart',
      workerEntrypoint: 'worker.dart',
      retentionIndex: retention,
      resourceAuthorityFactory: (_, _) => throw StateError('unreachable'),
      permissionHardener: const _NoopPermissionHardener(),
      directorySyncer: const _NoopDirectorySyncer(),
      processManager: processes,
    );

    await expectLater(
      launcher.launch(
        CockpitWorkspaceWorkerSpec(
          key: CockpitWorkspaceWorkerKey(
            workspaceId: 'workspaceA',
            engineVersion: 'engineA',
          ),
          projectId: 'projectA',
          workspaceRoot: stateRoot,
          stateRoot: stateRoot,
          supportedFeatures: const <String>[],
        ),
      ),
      throwsA(isA<StateError>()),
    );

    expect(processes.startCalls, 1);
    final workerTemporaryPath = processes.startEnvironment!['TMPDIR']!;
    expect(processes.startEnvironment!['TMP'], workerTemporaryPath);
    expect(processes.startEnvironment!['TEMP'], workerTemporaryPath);
    if (!Platform.isWindows) {
      expect(p.dirname(workerTemporaryPath), '/tmp');
      expect(workerTemporaryPath.length, lessThan(64));
    }
    expect(await Directory(workerTemporaryPath).exists(), isFalse);
    final appTempArgument = processes.startArguments!.singleWhere(
      (argument) => argument.startsWith('--app-temp-root='),
    );
    expect(processes.startArguments, contains('--build-id=$cockpitBuildId'));
    final appTempRoot = appTempArgument.substring('--app-temp-root='.length);
    expect(appTempRoot, isNot(workerTemporaryPath));
    expect(
      p.dirname(appTempRoot),
      Platform.isWindows ? Directory.systemTemp.path : '/tmp',
    );
    expect(retention.releaseAttempts, 2);
    expect(
      (await _projection(
        stateRoot,
        retentionIndex: retention,
      ).readEvents('runA', afterSequence: 0)).events,
      isEmpty,
    );
  });

  test('retries a lost final response without releasing twice', () async {
    final retention = _FailingReleaseRetentionIndex();
    final projection = _projection(stateRoot, retentionIndex: retention);
    await projection.publish(
      _publish('runA', afterSequence: 0, events: [_event('runA', 1)]),
    );

    await projection.releaseRetainedRun('runA');
    await projection.releaseRetainedRun('runA');

    expect(retention.releaseAttempts, 1);
    expect(retention.externalReleases, 1);
  });

  test('validates durable event index ownership in both directions', () async {
    final projection = _projection(stateRoot);
    await projection.publish(
      _publish('runA', afterSequence: 0, events: [_event('runA', 1)]),
    );
    final file = File(
      p.join(stateRoot, 'supervisor_projection', 'projection.json'),
    );
    final original = jsonDecode(await file.readAsString());
    for (final mutate in <void Function(Map<String, Object?>)>[
      (value) {
        final owners = value['eventOwners']! as Map<String, Object?>;
        owners['event-runA-1'] = 'runA:2';
      },
      (value) {
        final runs = value['runs']! as Map<String, Object?>;
        final run = runs['runA']! as Map<String, Object?>;
        final index = run['eventIndex']! as Map<String, Object?>;
        final first = index['1']! as Map<String, Object?>;
        first['sha256'] = List<String>.filled(64, 'b').join();
      },
    ]) {
      final corrupted =
          jsonDecode(jsonEncode(original)) as Map<String, Object?>;
      mutate(corrupted);
      await file.writeAsString(jsonEncode(corrupted), flush: true);
      await expectLater(
        _projection(stateRoot).readEvents('runA', afterSequence: 0),
        throwsA(isA<FormatException>()),
      );
    }
  });

  test('rejects invalid event owner bounds at construction', () {
    expect(
      () => _projection(stateRoot, maximumEventOwners: 0),
      throwsArgumentError,
    );
    expect(
      () => _projection(stateRoot, maximumEventOwners: 1000001),
      throwsArgumentError,
    );
  });

  test(
    'caches decoded projection across reads and invalidates on file mutation',
    () async {
      final retention = _RecordingRetentionIndex();
      final projection = _projection(stateRoot, retentionIndex: retention);
      final notifications = <String>[];
      final sub = projection.changes.listen(notifications.add);
      addTearDown(sub.cancel);

      final publishRequest = _publish(
        'runA',
        afterSequence: 0,
        events: <CockpitRunEvent>[_event('runA', 1)],
      );
      await projection.publish(publishRequest);
      // Duplicate replay must not emit a redundant change notification.
      await projection.publish(publishRequest);
      expect(notifications, <String>['runA']);
      expect(retention.updates, hasLength(2));
      expect(retention.updates.first.active, isTrue);
      expect(retention.updates.first.artifactCount, 0);

      // Warm the projection decode cache.
      expect(
        (await projection.readEvents('runA', afterSequence: 0)).events,
        hasLength(1),
      );

      // Hold an exclusive lock on projection.json.lock in a child process:
      // a cache hit returns immediately without touching the lock or file.
      final projectionFile = File(
        p.join(stateRoot, 'supervisor_projection', 'projection.json'),
      );
      final script = await File(
        p.join(stateRoot, 'hold_projection_lock.dart'),
      ).writeAsString(_exclusiveProjectionLockSource);
      final holder = await Process.start(Platform.resolvedExecutable, <String>[
        script.path,
        '${projectionFile.path}.lock',
      ]);
      addTearDown(() => holder.kill());
      final lines = holder.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter());
      expect(await lines.first.timeout(const Duration(seconds: 5)), 'ready');

      final cachedReplay = await projection
          .readEvents('runA', afterSequence: 0)
          .timeout(const Duration(milliseconds: 500));
      expect(cachedReplay.events, hasLength(1));

      holder.stdin.writeln('release');
      await holder.stdin.close();
      expect(await holder.exitCode, 0);

      // External mutation (same size or different size) invalidates the cache.
      final beforeStat = await projectionFile.stat();
      final mutated =
          '${jsonEncode(jsonDecode(await projectionFile.readAsString()))}   \n';
      await projectionFile.writeAsString(mutated, flush: true);
      await projectionFile.setLastModified(
        beforeStat.modified.add(const Duration(seconds: 2)),
      );
      expect(
        (await projection.readEvents('runA', afterSequence: 0)).events,
        hasLength(1),
      );

      // Corrupting the file and advancing mtime invalidates and surfaces error.
      await projectionFile.writeAsString('{broken', flush: true);
      await projectionFile.setLastModified(
        beforeStat.modified.add(const Duration(seconds: 4)),
      );
      await expectLater(
        projection.readEvents('runA', afterSequence: 0),
        throwsA(isA<CockpitStorageException>()),
      );
    },
  );
}

CockpitSupervisorRunProjection _projection(
  String stateRoot, {
  int maximumRetainedEventsPerRun = 4096,
  int maximumEventOwners = 100000,
  CockpitSupervisorRunRetentionIndex retentionIndex = const _RetentionIndex(),
}) => CockpitSupervisorRunProjection(
  workspaceId: 'workspaceA',
  stateRoot: stateRoot,
  permissionHardener: const _NoopPermissionHardener(),
  directorySyncer: const _NoopDirectorySyncer(),
  retentionIndex: retentionIndex,
  maximumRetainedEventsPerRun: maximumRetainedEventsPerRun,
  maximumEventOwners: maximumEventOwners,
);

CockpitWorkerPublishEventBatchRequest _publish(
  String runId, {
  required int afterSequence,
  required List<CockpitRunEvent> events,
}) => CockpitWorkerPublishEventBatchRequest(
  protocolVersion: cockpitWorkerProtocolVersion,
  workspaceId: 'workspaceA',
  requestId: 'publish-$runId-$afterSequence',
  deadline: DateTime.now().toUtc().add(const Duration(minutes: 1)),
  idempotencyKey: 'publish-$runId-$afterSequence',
  runId: runId,
  afterSequence: afterSequence,
  events: events,
);

CockpitRunEvent _event(
  String runId,
  int sequence, {
  String? id,
  DateTime? timestamp,
  String kind = 'run.progress',
  CockpitRunLifecycle lifecycle = CockpitRunLifecycle.running,
  CockpitRunOutcome? outcome,
  CockpitRunStability? stability,
  CockpitFailure? failure,
}) => CockpitRunEvent(
  eventId: id ?? 'event-$runId-$sequence',
  sequence: sequence,
  timestamp: timestamp ?? DateTime.utc(2026, 7, 22),
  kind: kind,
  entityKind: CockpitRunEventEntityKind.run,
  projectId: 'projectA',
  workspaceId: 'workspaceA',
  runId: runId,
  lifecycle: lifecycle,
  outcome: outcome,
  stability: stability,
  failure: failure,
);

CockpitRunEvent _stepEvent(
  String runId,
  int sequence, {
  required DateTime timestamp,
}) => CockpitRunEvent(
  eventId: 'event-$runId-$sequence',
  sequence: sequence,
  timestamp: timestamp,
  kind: 'step.completed',
  entityKind: CockpitRunEventEntityKind.step,
  projectId: 'projectA',
  workspaceId: 'workspaceA',
  runId: runId,
  caseId: 'caseA',
  attemptId: 'attempt1',
  stepExecutionId: 'step_$sequence',
  stepStatus: CockpitTestStepStatus.passed,
);

CockpitFailure _interruptedFailure() => CockpitFailure(
  primary: CockpitApiError(
    code: CockpitErrorCode.interrupted,
    category: CockpitErrorCategory.interrupted,
    message: 'The worker stopped before the run reached a terminal state.',
    retryable: true,
    responsibleLayer: CockpitResponsibleLayer.worker,
  ),
);

final class _RetentionIndex implements CockpitSupervisorRunRetentionIndex {
  const _RetentionIndex();

  @override
  Future<void> releaseRun({
    required String workspaceId,
    required String runId,
  }) async {}

  @override
  Future<void> retainRun({
    required String workspaceId,
    required String runId,
    required bool active,
    required int artifactCount,
  }) async {}
}

final class _RecordingRetentionIndex
    implements CockpitSupervisorRunRetentionIndex {
  final List<({String runId, bool active, int artifactCount})> updates =
      <({String runId, bool active, int artifactCount})>[];

  @override
  Future<void> releaseRun({
    required String workspaceId,
    required String runId,
  }) async {}

  @override
  Future<void> retainRun({
    required String workspaceId,
    required String runId,
    required bool active,
    required int artifactCount,
  }) async {
    updates.add((runId: runId, active: active, artifactCount: artifactCount));
  }
}

const String _exclusiveProjectionLockSource = r'''
import 'dart:io';

Future<void> main(List<String> arguments) async {
  final lock = await File(arguments[0]).open(mode: FileMode.append);
  await lock.lock(FileLock.blockingExclusive);
  stdout.writeln('ready');
  await stdin.first;
  await lock.unlock();
  await lock.close();
}
''';

final class _FailingReleaseRetentionIndex
    implements CockpitSupervisorRunRetentionIndex {
  _FailingReleaseRetentionIndex({
    this.failBeforeRelease = false,
    this.failAfterRelease = false,
  });

  final bool failBeforeRelease;
  final bool failAfterRelease;
  int releaseAttempts = 0;
  int externalReleases = 0;

  @override
  Future<void> releaseRun({
    required String workspaceId,
    required String runId,
  }) async {
    releaseAttempts += 1;
    if (releaseAttempts == 1 && failBeforeRelease) {
      throw StateError('release failed before external mutation');
    }
    if (externalReleases == 0) externalReleases += 1;
    if (releaseAttempts == 1 && failAfterRelease) {
      throw StateError('release response lost after external mutation');
    }
  }

  @override
  Future<void> retainRun({
    required String workspaceId,
    required String runId,
    required bool active,
    required int artifactCount,
  }) async {}
}

final class _NoopPermissionHardener implements CockpitPermissionHardener {
  const _NoopPermissionHardener();

  @override
  CockpitPermissionPolicy get policy => CockpitPermissionPolicy.posixOwnerOnly;

  @override
  Future<void> hardenDirectory(Directory directory) async {}

  @override
  Future<void> hardenFile(File file) async {}
}

final class _NoopDirectorySyncer implements CockpitDirectorySyncer {
  const _NoopDirectorySyncer();

  @override
  Future<void> sync(String directoryPath) async {}
}

final class _RejectingProcessManager implements CockpitProcessManager {
  var startCalls = 0;
  List<String>? startArguments;
  Map<String, String>? startEnvironment;

  @override
  Future<ProcessResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool runInShell = false,
    Encoding? stdoutEncoding,
    Encoding? stderrEncoding,
  }) => throw StateError('process run is not expected');

  @override
  Future<Process> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool runInShell = false,
    ProcessStartMode mode = ProcessStartMode.normal,
  }) {
    startCalls += 1;
    startArguments = List<String>.unmodifiable(arguments);
    startEnvironment = environment;
    throw StateError('process start sentinel');
  }
}
