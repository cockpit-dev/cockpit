import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;

import '../foundation/cockpit_ids.dart';
import '../foundation/cockpit_locked_json_store.dart';
import '../foundation/cockpit_permissions.dart';
import 'cockpit_worker_case_completion.dart';
import 'cockpit_worker_case_run_store.dart';
import 'cockpit_json_rpc_peer.dart';
import 'cockpit_worker_protocol_request.dart';
import 'cockpit_worker_protocol_result.dart';
import 'cockpit_worker_server.dart';
import 'cockpit_worker_value_reader.dart';

typedef CockpitWorkerEventRedactor = Object? Function(Object? value);

final class CockpitWorkerEventDraft {
  const CockpitWorkerEventDraft({
    required this.kind,
    required this.entityKind,
    this.caseId,
    this.attemptId,
    this.stepExecutionId,
    this.stepStatus,
    this.lifecycle,
    this.outcome,
    this.stability,
    this.sourceLocation,
    this.targetId,
    this.requestedPlane,
    this.actualPlane,
    this.driverId,
    this.degradation,
    this.locatorSummary = const <String, Object?>{},
    this.failure,
    this.artifacts = const <CockpitArtifactReference>[],
  });

  final String kind;
  final CockpitRunEventEntityKind entityKind;
  final String? caseId;
  final String? attemptId;
  final String? stepExecutionId;
  final CockpitTestStepStatus? stepStatus;
  final CockpitRunLifecycle? lifecycle;
  final CockpitRunOutcome? outcome;
  final CockpitRunStability? stability;
  final CockpitTestSourceLocation? sourceLocation;
  final String? targetId;
  final CockpitTestPlane? requestedPlane;
  final CockpitTestPlane? actualPlane;
  final String? driverId;
  final String? degradation;
  final Map<String, Object?> locatorSummary;
  final CockpitFailure? failure;
  final List<CockpitArtifactReference> artifacts;
}

abstract interface class CockpitWorkerEventPublisher {
  Future<CockpitWorkerPublishEventBatchResult> publish(
    CockpitWorkerPublishEventBatchRequest request,
  );
}

final class CockpitRpcWorkerEventPublisher
    implements CockpitWorkerEventPublisher {
  CockpitRpcWorkerEventPublisher({
    required this.workspaceId,
    required CockpitJsonRpcPeer peer,
    DateTime Function()? utcNow,
  }) : _peer = peer,
       _utcNow = utcNow ?? (() => DateTime.now().toUtc()) {
    workerId(workspaceId, r'$.workspaceId');
  }

  final String workspaceId;
  final CockpitJsonRpcPeer _peer;
  final DateTime Function() _utcNow;
  var _sequence = 0;

  @override
  Future<CockpitWorkerPublishEventBatchResult> publish(
    CockpitWorkerPublishEventBatchRequest request,
  ) async {
    if (request.workspaceId != workspaceId) {
      throw const FormatException(
        'Published events cross workspace authority.',
      );
    }
    final raw = await _peer.call(
      method: request.method,
      params: <String, Object?>{
        'protocolVersion': cockpitWorkerProtocolVersion,
        'workspaceId': workspaceId,
        'idempotencyKey':
            'event-${request.runId}-${request.afterSequence}-${++_sequence}',
        'runId': request.runId,
        'afterSequence': request.afterSequence,
        'events': request.events.map((event) => event.toJson()).toList(),
      },
      deadline: _utcNow().add(const Duration(seconds: 10)),
    );
    return CockpitWorkerPublishEventBatchResult.fromJson(raw);
  }
}

final class CockpitWorkerRunEventStore implements CockpitWorkerEventExchange {
  CockpitWorkerRunEventStore({
    required this.projectId,
    required this.workspaceId,
    required String stateRoot,
    required CockpitPermissionHardener permissionHardener,
    required CockpitDirectorySyncer directorySyncer,
    required CockpitWorkerEventRedactor redactor,
    CockpitWorkerEventPublisher? publisher,
    CockpitTokenGenerator? tokenGenerator,
    DateTime Function()? utcNow,
    CockpitWorkerCaseCompletionObserver? completionObserver,
    this.maximumEventsPerRun = 100000,
    this.maximumLogBytes = 64 * 1024 * 1024,
    this.maximumCachedRuns = 32,
    this.maximumCachedEventsPerRun = 1024,
    this.maximumCachedEvents = 16384,
  }) : stateRoot = p.normalize(stateRoot),
       _permissionHardener = permissionHardener,
       _directorySyncer = directorySyncer,
       _redactor = redactor,
       _publisher = publisher,
       _tokenGenerator = tokenGenerator ?? CockpitSecureTokenGenerator(),
       _utcNow = utcNow ?? (() => DateTime.now().toUtc()),
       _completionObserver = completionObserver {
    workerId(projectId, r'$.projectId');
    workerId(workspaceId, r'$.workspaceId');
    if (!p.isAbsolute(stateRoot) || p.normalize(stateRoot) != stateRoot) {
      throw const FormatException('Worker event state root is invalid.');
    }
    if (maximumEventsPerRun < 256 ||
        maximumEventsPerRun > 1000000 ||
        maximumLogBytes < 1024 * 1024 ||
        maximumLogBytes > 1024 * 1024 * 1024) {
      throw ArgumentError('Worker event store bounds are invalid.');
    }
    if (maximumCachedRuns < 1 ||
        maximumCachedEventsPerRun < 1 ||
        maximumCachedEvents < 1) {
      throw ArgumentError('Worker event store cache bounds are invalid.');
    }
  }

  final String projectId;
  final String workspaceId;
  final String stateRoot;
  final int maximumEventsPerRun;
  final int maximumLogBytes;
  final int maximumCachedRuns;
  final int maximumCachedEventsPerRun;
  final int maximumCachedEvents;
  final CockpitPermissionHardener _permissionHardener;
  final CockpitDirectorySyncer _directorySyncer;
  final CockpitWorkerEventRedactor _redactor;
  final CockpitWorkerEventPublisher? _publisher;
  final CockpitTokenGenerator _tokenGenerator;
  final DateTime Function() _utcNow;
  final CockpitWorkerCaseCompletionObserver? _completionObserver;
  final LinkedHashMap<String, _CachedRunEvents> _events =
      LinkedHashMap<String, _CachedRunEvents>();
  final Set<String> _eventIds = <String>{};
  final Map<String, int> _runEventCounts = <String, int>{};
  final Map<String, int> _acknowledged = <String, int>{};
  final Set<String> _probedSupervisorCursors = <String>{};
  final Set<String> _terminalSupervisorRuns = <String>{};
  final Map<String, Future<void>> _runLocks = <String, Future<void>>{};
  var _totalCachedEvents = 0;
  var _initialized = false;
  Future<void>? _initialization;

  int get cachedRunCount => _events.length;

  int get cachedEventCount => _totalCachedEvents;

  int get cachedEventIdCount => _eventIds.length;

  Future<void> initialize() async {
    if (_initialized) return;
    final active = _initialization;
    if (active != null) return active;
    late final Future<void> operation;
    operation = _initialize().whenComplete(() {
      if (identical(_initialization, operation)) _initialization = null;
    });
    _initialization = operation;
    return operation;
  }

  Future<List<CockpitRunEvent>> eventsForRun(String runId) async {
    workerId(runId, r'$.runId');
    await initialize();
    final totalCount = _runEventCounts[runId] ?? 0;
    if (totalCount == 0) return const <CockpitRunEvent>[];
    final cached = _events[runId];
    if (cached != null && cached.startSequence == 1) {
      _touchRun(runId);
      return List<CockpitRunEvent>.unmodifiable(cached.events);
    }
    return List<CockpitRunEvent>.unmodifiable(
      await _readEventSliceFromDisk(runId, afterSequence: 0, limit: totalCount),
    );
  }

  Future<void> _initialize() async {
    await _validateStateRoot();
    final runsRoot = Directory(p.join(stateRoot, 'runs'));
    await runsRoot.create(recursive: true);
    await _permissionHardener.hardenDirectory(runsRoot);
    await _directorySyncer.sync(runsRoot.parent.path);
    await for (final entity in runsRoot.list(followLinks: false)) {
      final type = await FileSystemEntity.type(entity.path, followLinks: false);
      if (type != FileSystemEntityType.directory) {
        throw FileSystemException(
          'Worker run root contains an invalid entry.',
          entity.path,
        );
      }
      final runId = p.basename(entity.path);
      workerId(runId, r'$.runId');
      await _validateCanonicalDirectory(entity.path, runsRoot.path);
      final eventPath = p.join(entity.path, 'events.ndjson');
      if (await FileSystemEntity.type(eventPath, followLinks: false) ==
          FileSystemEntityType.notFound) {
        continue;
      }
      final loaded = await _readAndRepair(runId, eventPath);
      _runEventCounts[runId] = loaded.totalCount;
      _cacheSeededRun(runId, loaded.tail, totalCount: loaded.totalCount);
      _acknowledged[runId] = await _readAcknowledgement(
        runId,
        eventCount: loaded.totalCount,
      );
    }
    _initialized = true;
  }

  Future<CockpitRunEvent> append(
    String runId,
    CockpitWorkerEventDraft draft, {
    bool publishImmediately = true,
  }) async {
    await initialize();
    return _locked(
      runId,
      () => _appendInitialized(
        runId,
        draft,
        publishImmediately: publishImmediately,
      ),
    );
  }

  Future<List<CockpitRunEvent>> appendBatch(
    String runId,
    List<CockpitWorkerEventDraft> drafts, {
    bool publishImmediately = true,
  }) async {
    await initialize();
    return _locked(
      runId,
      () => _appendBatchInitialized(
        runId,
        drafts,
        publishImmediately: publishImmediately,
      ),
    );
  }

  Future<CockpitRunEvent> _appendInitialized(
    String runId,
    CockpitWorkerEventDraft draft, {
    required bool publishImmediately,
  }) async {
    if (!_initialized) {
      throw StateError('Worker event store is not initialized.');
    }
    workerId(runId, r'$.runId');
    final currentCount = _runEventCounts[runId] ?? 0;
    final safeEvent = _buildEvent(runId, draft, currentCount + 1);
    await _appendExactInitialized(safeEvent);
    if (publishImmediately) await _publishPending(runId);
    return safeEvent;
  }

  Future<List<CockpitRunEvent>> _appendBatchInitialized(
    String runId,
    List<CockpitWorkerEventDraft> drafts, {
    required bool publishImmediately,
  }) async {
    if (!_initialized) {
      throw StateError('Worker event store is not initialized.');
    }
    workerId(runId, r'$.runId');
    if (drafts.isEmpty) return const <CockpitRunEvent>[];
    final currentCount = _runEventCounts[runId] ?? 0;
    final exact = <CockpitRunEvent>[
      for (var index = 0; index < drafts.length; index += 1)
        _buildEvent(runId, drafts[index], currentCount + index + 1),
    ];
    await _preflightExactEvents(runId, exact);
    await _appendExactBatchInitialized(exact);
    if (publishImmediately) await _publishPending(runId);
    return List<CockpitRunEvent>.unmodifiable(exact);
  }

  CockpitRunEvent _buildEvent(
    String runId,
    CockpitWorkerEventDraft draft,
    int sequence,
  ) {
    final event = CockpitRunEvent(
      eventId: _tokenGenerator.nextResourceId('e'),
      sequence: sequence,
      timestamp: _utcNow().toUtc(),
      kind: draft.kind,
      entityKind: draft.entityKind,
      projectId: projectId,
      workspaceId: workspaceId,
      runId: runId,
      caseId: draft.caseId,
      attemptId: draft.attemptId,
      stepExecutionId: draft.stepExecutionId,
      stepStatus: draft.stepStatus,
      lifecycle: draft.lifecycle,
      outcome: draft.outcome,
      stability: draft.stability,
      sourceLocation: draft.sourceLocation,
      targetId: draft.targetId,
      requestedPlane: draft.requestedPlane,
      actualPlane: draft.actualPlane,
      driverId: draft.driverId,
      degradation: draft.degradation,
      locatorSummary: draft.locatorSummary,
      failure: draft.failure,
      artifacts: draft.artifacts,
    );
    return _redactedEvent(event);
  }

  Future<void> _appendExactInitialized(CockpitRunEvent event) async {
    await _preflightExactEvents(event.runId, <CockpitRunEvent>[event]);
    await _appendExactBatchInitialized(<CockpitRunEvent>[event]);
  }

  Future<CockpitWorkerCaseCompletionIntent> appendCompletionBatch({
    required String runId,
    required List<CockpitWorkerEventDraft> drafts,
    required Future<CockpitWorkerCaseCompletionIntent> Function(
      List<CockpitRunEvent> events,
    )
    persistIntent,
  }) async {
    await initialize();
    return _locked(runId, () async {
      if (drafts.isEmpty) {
        throw const FormatException('Case completion event batch is empty.');
      }
      final currentCount = _runEventCounts[runId] ?? 0;
      final exact = <CockpitRunEvent>[];
      final generatedIds = <String>{};
      for (var index = 0; index < drafts.length; index += 1) {
        final event = _buildEvent(
          runId,
          drafts[index],
          currentCount + index + 1,
        );
        if (_eventIds.contains(event.eventId) ||
            !generatedIds.add(event.eventId)) {
          throw const FormatException(
            'Worker generated a duplicate completion event id.',
          );
        }
        exact.add(event);
      }
      await _preflightExactEvents(runId, exact);
      final intent = await persistIntent(
        List<CockpitRunEvent>.unmodifiable(exact),
      );
      _requireIntentEvents(intent, exact);
      await _reconcileExactEventsInitialized(runId, exact);
      await _observeCompletion(intent, recovering: false);
      return intent;
    });
  }

  Future<void> reconcileCompletionIntent(
    CockpitWorkerCaseCompletionIntent intent,
  ) async {
    await initialize();
    await _locked(intent.runId, () async {
      _requireIntentEvents(intent, intent.events);
      await _reconcileExactEventsInitialized(intent.runId, intent.events);
      await _observeCompletion(intent, recovering: true);
    });
  }

  Future<void> publishRun(String runId) async {
    await initialize();
    await _locked(runId, () => _publishPending(runId));
  }

  Future<void> _reconcileExactEventsInitialized(
    String runId,
    List<CockpitRunEvent> exact,
  ) async {
    final currentCount = _runEventCounts[runId] ?? 0;
    if (exact.isEmpty ||
        exact.first.sequence > currentCount + 1 ||
        currentCount > exact.last.sequence) {
      throw const FormatException(
        'Case completion event batch does not meet worker truth.',
      );
    }
    CockpitRunEvent.validateSequence(
      exact,
      afterSequence: exact.first.sequence - 1,
    );
    final overlapCount = currentCount >= exact.first.sequence
        ? math.min(currentCount, exact.last.sequence) - exact.first.sequence + 1
        : 0;
    final overlap = overlapCount == 0
        ? const <CockpitRunEvent>[]
        : await _readEventRange(
            runId,
            afterSequence: exact.first.sequence - 1,
            limit: overlapCount,
          );
    for (var index = 0; index < exact.length; index += 1) {
      final event = exact[index];
      if (event.runId != runId ||
          event.projectId != projectId ||
          event.workspaceId != workspaceId) {
        throw const FormatException(
          'Case completion events cross worker authority.',
        );
      }
      if (index < overlap.length &&
          _canonicalEvent(overlap[index]) != _canonicalEvent(event)) {
        throw const FormatException(
          'Case completion event conflicts with worker truth.',
        );
      }
    }
    final missing = exact
        .where((event) => event.sequence > currentCount)
        .toList(growable: false);
    await _preflightExactEvents(runId, missing);
    await _appendExactBatchInitialized(missing);
  }

  Future<void> _appendExactBatchInitialized(List<CockpitRunEvent> exact) async {
    if (exact.isEmpty) return;
    final runId = exact.first.runId;
    final currentCount = _runEventCounts[runId] ?? 0;
    final generatedIds = <String>{};
    for (var index = 0; index < exact.length; index += 1) {
      final event = exact[index];
      if (event.runId != runId || event.sequence != currentCount + index + 1) {
        throw const FormatException(
          'Worker exact event batch sequence has a gap.',
        );
      }
      if (_eventIds.contains(event.eventId) ||
          !generatedIds.add(event.eventId)) {
        throw const FormatException('Worker generated a duplicate event id.');
      }
    }
    await _appendDurablyBatch(exact);
    _runEventCounts[runId] = exact.last.sequence;
    _cacheAppend(runId, exact);
  }

  Future<void> _preflightExactEvents(
    String runId,
    List<CockpitRunEvent> events,
  ) async {
    if (events.isEmpty) return;
    final currentCount = _runEventCounts[runId] ?? 0;
    if (currentCount + events.length > maximumEventsPerRun) {
      throw const FormatException('Worker event count bound was exceeded.');
    }
    final existingIds = <String>{};
    var additionalBytes = 0;
    for (final event in events) {
      if ((_eventIds.contains(event.eventId) &&
              event.sequence > currentCount) ||
          !existingIds.add(event.eventId)) {
        throw const FormatException('Completion event id is not unique.');
      }
      additionalBytes += utf8.encode('${jsonEncode(event.toJson())}\n').length;
    }
    final directory = await _prepareRunDirectory(runId);
    final file = File(p.join(directory.path, 'events.ndjson'));
    final existingLength = await file.exists() ? await file.length() : 0;
    if (existingLength + additionalBytes > maximumLogBytes) {
      throw const FormatException('Worker event log byte bound was exceeded.');
    }
  }

  void _requireIntentEvents(
    CockpitWorkerCaseCompletionIntent intent,
    List<CockpitRunEvent> events,
  ) {
    if (intent.runId != events.first.runId ||
        intent.caseId != events.first.caseId ||
        intent.attemptId != events.first.attemptId ||
        intent.events.length != events.length) {
      throw const FormatException(
        'Case completion intent identity is inconsistent.',
      );
    }
    for (var index = 0; index < events.length; index += 1) {
      if (_canonicalEvent(intent.events[index]) !=
          _canonicalEvent(events[index])) {
        throw const FormatException(
          'Case completion intent changed its exact event batch.',
        );
      }
    }
  }

  Future<void> _observeCompletion(
    CockpitWorkerCaseCompletionIntent intent, {
    required bool recovering,
  }) => notifyCockpitWorkerCaseCompletion(
    _completionObserver,
    CockpitWorkerCaseCompletionObservation(
      phase: CockpitWorkerCaseCompletionPhase.eventsReconciled,
      idempotencyKey: intent.idempotencyKey,
      runId: intent.runId,
      caseId: intent.caseId,
      attemptId: intent.attemptId,
      intentId: intent.intentId,
      recovering: recovering,
    ),
  );

  Future<void> resume() async {
    await initialize();
    for (final runId in _runEventCounts.keys.toList(growable: false)..sort()) {
      await _locked(runId, () => _publishPending(runId));
    }
  }

  Future<bool> containsArtifact(String runId, String artifactId) async {
    await initialize();
    workerId(runId, r'$.runId');
    workerId(artifactId, r'$.artifactId');
    final totalCount = _runEventCounts[runId] ?? 0;
    if (totalCount == 0) return false;
    final cached = _events[runId];
    if (cached != null && cached.startSequence == 1) {
      _touchRun(runId);
      return cached.events.any(
        (event) => event.artifacts.any(
          (artifact) => artifact.artifactId == artifactId,
        ),
      );
    }
    return _diskContainsArtifact(runId, artifactId);
  }

  Future<void> recoverInterruptedAttempt({
    required String runId,
    required String caseId,
    required String attemptId,
  }) async {
    await initialize();
    final events = await eventsForRun(runId);
    final terminal = events.any(
      (event) =>
          event.entityKind == CockpitRunEventEntityKind.run &&
          event.lifecycle == CockpitRunLifecycle.completed,
    );
    if (terminal) return;
    final failure = _interruptedFailure();
    final attemptTerminal = events.any(
      (event) =>
          event.attemptId == attemptId &&
          event.entityKind == CockpitRunEventEntityKind.attempt &&
          event.outcome != null,
    );
    if (!attemptTerminal) {
      await append(
        runId,
        CockpitWorkerEventDraft(
          kind: 'recovery.attempt.interrupted',
          entityKind: CockpitRunEventEntityKind.attempt,
          caseId: caseId,
          attemptId: attemptId,
          outcome: CockpitRunOutcome.interrupted,
          failure: failure,
        ),
        publishImmediately: false,
      );
    }
    await append(
      runId,
      CockpitWorkerEventDraft(
        kind: 'recovery.run.interrupted',
        entityKind: CockpitRunEventEntityKind.run,
        lifecycle: CockpitRunLifecycle.completed,
        outcome: CockpitRunOutcome.interrupted,
        stability: CockpitRunStability.unknown,
        failure: failure,
      ),
      publishImmediately: false,
    );
  }

  @override
  Future<CockpitWorkerReplayEventsResult> replay(
    CockpitWorkerReplayEventsRequest request,
  ) async {
    if (request.workspaceId != workspaceId) {
      throw const FormatException('Event replay crosses workspace authority.');
    }
    await initialize();
    final totalCount = _runEventCounts[request.runId] ?? 0;
    if (request.afterSequence > totalCount) {
      throw const FormatException('Event replay cursor exceeds worker truth.');
    }
    return CockpitWorkerReplayEventsResult(
      runId: request.runId,
      afterSequence: request.afterSequence,
      events: await _readEventRange(
        request.runId,
        afterSequence: request.afterSequence,
        limit: 256,
      ),
    );
  }

  @override
  Future<CockpitWorkerPublishEventBatchResult> publish(
    CockpitWorkerPublishEventBatchRequest request,
  ) async {
    if (request.workspaceId != workspaceId) {
      throw const FormatException(
        'Event publication crosses workspace authority.',
      );
    }
    await initialize();
    final totalCount = _runEventCounts[request.runId] ?? 0;
    final knownEvents = <CockpitRunEvent>[];
    for (final event in request.events) {
      if (event.sequence > totalCount) break;
      knownEvents.add(event);
    }
    if (knownEvents.isNotEmpty) {
      var minSequence = knownEvents.first.sequence;
      var maxSequence = knownEvents.first.sequence;
      for (final event in knownEvents.skip(1)) {
        if (event.sequence < minSequence) minSequence = event.sequence;
        if (event.sequence > maxSequence) maxSequence = event.sequence;
      }
      final existing = await _readEventRange(
        request.runId,
        afterSequence: minSequence - 1,
        limit: maxSequence - minSequence + 1,
      );
      for (final event in knownEvents) {
        if (jsonEncode(existing[event.sequence - minSequence].toJson()) !=
            jsonEncode(event.toJson())) {
          throw const FormatException(
            'Published event conflicts with worker truth.',
          );
        }
      }
    }
    if (knownEvents.length < request.events.length) {
      return CockpitWorkerPublishEventBatchResult(
        runId: request.runId,
        highestContiguousSequence: totalCount,
        terminal: false,
        replayAfterSequence: totalCount,
      );
    }
    return CockpitWorkerPublishEventBatchResult(
      runId: request.runId,
      highestContiguousSequence: totalCount,
      terminal: false,
    );
  }

  Future<void> _publishPending(String runId) async {
    final publisher = _publisher;
    if (publisher == null || _terminalSupervisorRuns.contains(runId)) return;
    final totalCount = _runEventCounts[runId] ?? 0;
    var cursor = _probedSupervisorCursors.contains(runId)
        ? _acknowledged[runId] ?? 0
        : 0;
    while (cursor < totalCount) {
      final batch = await _readEventRange(
        runId,
        afterSequence: cursor,
        limit: 256,
      );
      final request = CockpitWorkerPublishEventBatchRequest(
        protocolVersion: cockpitWorkerProtocolVersion,
        workspaceId: workspaceId,
        requestId: _tokenGenerator.nextResourceId('e'),
        deadline: _utcNow().add(const Duration(seconds: 10)),
        idempotencyKey: 'event_${runId}_$cursor',
        runId: runId,
        afterSequence: cursor,
        events: batch,
      );
      final result = await publisher.publish(request);
      if (result.runId != runId) {
        throw const FormatException(
          'Supervisor event acknowledgement is invalid.',
        );
      }
      if (result.terminal) {
        _terminalSupervisorRuns.add(runId);
        _acknowledged.remove(runId);
        _probedSupervisorCursors.remove(runId);
        _evictRun(runId);
        await _writeAcknowledgement(runId, totalCount);
        return;
      }
      if (result.highestContiguousSequence < cursor) {
        throw const FormatException(
          'Supervisor event acknowledgement is invalid.',
        );
      }
      if (result.hasGap) {
        throw const FormatException(
          'Supervisor returned an unresolved event publication gap.',
        );
      }
      final next = result.highestContiguousSequence > totalCount
          ? totalCount
          : result.highestContiguousSequence;
      if (next == cursor && cursor != totalCount) {
        throw const FormatException(
          'Supervisor event replay cursor made no progress.',
        );
      }
      cursor = next;
      _acknowledged[runId] = cursor;
      _probedSupervisorCursors.add(runId);
      await _writeAcknowledgement(runId, cursor);
    }
  }

  Future<int> _readAcknowledgement(
    String runId, {
    required int eventCount,
  }) async {
    final json = await _acknowledgementStore(runId).read();
    workerKeys(
      json,
      const <String>{'schemaVersion', 'workspaceId', 'runId', 'sequence'},
      r'$',
      required: const <String>{
        'schemaVersion',
        'workspaceId',
        'runId',
        'sequence',
      },
    );
    if (json['schemaVersion'] != 'cockpit.worker.event-ack/v1' ||
        json['workspaceId'] != workspaceId ||
        json['runId'] != runId) {
      throw const FormatException('Worker event acknowledgement is corrupt.');
    }
    final sequence = workerInteger(json['sequence'], r'$.sequence', minimum: 0);
    if (sequence > eventCount) {
      throw const FormatException(
        'Worker event acknowledgement exceeds durable truth.',
      );
    }
    return sequence;
  }

  Future<void> _writeAcknowledgement(String runId, int sequence) =>
      _acknowledgementStore(runId).transact<void>(
        (_) => CockpitLockedJsonUpdate.write(
          _acknowledgementJson(runId, sequence),
          null,
        ),
      );

  CockpitLockedJsonStore<Map<String, Object?>> _acknowledgementStore(
    String runId,
  ) => CockpitLockedJsonStore<Map<String, Object?>>(
    path: p.join(stateRoot, 'runs', runId, 'relay.json'),
    codec: const _EventAcknowledgementCodec(),
    createInitial: () => _acknowledgementJson(runId, 0),
    permissionHardener: _permissionHardener,
    directorySyncer: _directorySyncer,
    maximumBytes: 16 * 1024,
  );

  Map<String, Object?> _acknowledgementJson(String runId, int sequence) =>
      <String, Object?>{
        'schemaVersion': 'cockpit.worker.event-ack/v1',
        'workspaceId': workspaceId,
        'runId': runId,
        'sequence': sequence,
      };

  CockpitRunEvent _redactedEvent(CockpitRunEvent event) {
    final redacted = _redactor(event.toJson());
    if (redacted is! Map<Object?, Object?>) {
      throw const FormatException('Event redaction did not return metadata.');
    }
    final safe = CockpitRunEvent.fromJson(Map<String, Object?>.from(redacted));
    if (safe.eventId != event.eventId ||
        safe.sequence != event.sequence ||
        safe.projectId != projectId ||
        safe.workspaceId != workspaceId ||
        safe.runId != event.runId ||
        safe.caseId != event.caseId ||
        safe.attemptId != event.attemptId ||
        safe.stepExecutionId != event.stepExecutionId) {
      throw const FormatException(
        'Event redaction changed ownership metadata.',
      );
    }
    return safe;
  }

  Future<void> _appendDurablyBatch(List<CockpitRunEvent> events) async {
    if (events.isEmpty) return;
    final directory = await _prepareRunDirectory(events.first.runId);
    final file = File(p.join(directory.path, 'events.ndjson'));
    final bytes = utf8.encode(
      '${events.map((event) => jsonEncode(event.toJson())).join('\n')}\n',
    );
    final existingLength = await file.exists() ? await file.length() : 0;
    if (existingLength + bytes.length > maximumLogBytes) {
      throw const FormatException('Worker event log byte bound was exceeded.');
    }
    RandomAccessFile? handle;
    try {
      handle = await file.open(mode: FileMode.append);
      await handle.writeFrom(bytes);
      await handle.flush();
      await handle.close();
      handle = null;
      await _permissionHardener.hardenFile(file);
      await _directorySyncer.sync(directory.path);
    } finally {
      await handle?.close();
    }
  }

  Future<({int totalCount, List<CockpitRunEvent> tail})> _readAndRepair(
    String runId,
    String eventPath,
  ) async {
    await _validateCanonicalFile(eventPath, p.join(stateRoot, 'runs', runId));
    final file = File(eventPath);
    final length = await file.length();
    if (length > maximumLogBytes) {
      throw const FormatException('Worker event log byte bound was exceeded.');
    }
    final bytes = await file.readAsBytes();
    var validLength = bytes.length;
    if (bytes.isNotEmpty && bytes.last != 0x0a) {
      validLength = bytes.lastIndexOf(0x0a) + 1;
      final handle = await file.open(mode: FileMode.append);
      try {
        await handle.truncate(validLength);
        await handle.flush();
      } finally {
        await handle.close();
      }
      await _directorySyncer.sync(file.parent.path);
    }
    final seenIds = <String>{};
    final tail = <CockpitRunEvent>[];
    final maxTail = _effectivePerRunCacheLimit;
    var totalCount = 0;
    final prefix = Uint8List.sublistView(bytes, 0, validLength);
    final text = utf8.decode(prefix, allowMalformed: false);
    for (final line in const LineSplitter().convert(text)) {
      if (line.isEmpty) {
        throw const FormatException(
          'Worker event log contains an empty record.',
        );
      }
      final event = _decodeValidatedEvent(
        line,
        runId: runId,
        expectedSequence: totalCount + 1,
      );
      if (!seenIds.add(event.eventId)) {
        throw const FormatException(
          'Worker event log ownership or sequence is corrupt.',
        );
      }
      totalCount += 1;
      if (totalCount > maximumEventsPerRun) {
        throw const FormatException('Worker event count bound was exceeded.');
      }
      tail.add(event);
      if (tail.length > maxTail) {
        tail.removeRange(0, tail.length - maxTail);
      }
    }
    return (totalCount: totalCount, tail: tail);
  }

  int get _effectivePerRunCacheLimit =>
      math.min(maximumCachedEventsPerRun, maximumCachedEvents);

  void _touchRun(String runId) {
    final entry = _events.remove(runId);
    if (entry != null) {
      _events[runId] = entry;
    }
  }

  void _evictRun(String runId) {
    final removed = _events.remove(runId);
    if (removed == null) return;
    for (final event in removed.events) {
      _eventIds.remove(event.eventId);
    }
    _totalCachedEvents -= removed.events.length;
  }

  void _trimRunPrefix(_CachedRunEvents entry, int maxLength) {
    final excess = entry.events.length - maxLength;
    if (excess <= 0) return;
    for (var index = 0; index < excess; index += 1) {
      _eventIds.remove(entry.events[index].eventId);
    }
    entry.events.removeRange(0, excess);
    entry.startSequence += excess;
    _totalCachedEvents -= excess;
  }

  void _cacheSeededRun(
    String runId,
    List<CockpitRunEvent> tail, {
    required int totalCount,
  }) {
    if (tail.isEmpty) return;
    for (final event in tail) {
      if (_eventIds.contains(event.eventId)) {
        throw const FormatException(
          'Worker event log ownership or sequence is corrupt.',
        );
      }
    }
    _evictRun(runId);
    final entry = _CachedRunEvents(
      startSequence: totalCount - tail.length + 1,
      totalCount: totalCount,
      events: List<CockpitRunEvent>.from(tail),
    );
    _events[runId] = entry;
    for (final event in tail) {
      _eventIds.add(event.eventId);
    }
    _totalCachedEvents += tail.length;
    _enforceCacheBounds(pinnedRunId: runId);
  }

  void _cacheAppend(String runId, List<CockpitRunEvent> exact) {
    if (exact.isEmpty) return;
    final existing = _events.remove(runId);
    final entry =
        existing ??
        _CachedRunEvents(
          startSequence: exact.first.sequence,
          totalCount: exact.last.sequence,
          events: <CockpitRunEvent>[],
        );
    entry.totalCount = exact.last.sequence;
    entry.events.addAll(exact);
    for (final event in exact) {
      _eventIds.add(event.eventId);
    }
    _totalCachedEvents += exact.length;
    _events[runId] = entry;
    _enforceCacheBounds(pinnedRunId: runId);
  }

  void _enforceCacheBounds({String? pinnedRunId}) {
    if (pinnedRunId != null) {
      final pinned = _events[pinnedRunId];
      if (pinned != null) {
        _trimRunPrefix(pinned, _effectivePerRunCacheLimit);
      }
    }
    while (_events.length > maximumCachedRuns ||
        _totalCachedEvents > maximumCachedEvents) {
      String? victim;
      for (final candidate in _events.keys) {
        if (candidate != pinnedRunId) {
          victim = candidate;
          break;
        }
      }
      if (victim == null) {
        if (pinnedRunId != null) {
          final pinned = _events[pinnedRunId];
          if (pinned != null) {
            final overflow = _totalCachedEvents - maximumCachedEvents;
            if (overflow > 0) {
              _trimRunPrefix(
                pinned,
                math.max(0, pinned.events.length - overflow),
              );
            }
          }
        }
        break;
      }
      _evictRun(victim);
    }
  }

  Future<List<CockpitRunEvent>> _readEventRange(
    String runId, {
    required int afterSequence,
    required int limit,
  }) async {
    final totalCount = _runEventCounts[runId] ?? 0;
    if (afterSequence >= totalCount || limit <= 0) {
      return const <CockpitRunEvent>[];
    }
    final end = (afterSequence + limit).clamp(0, totalCount);
    final cached = _events[runId];
    if (cached != null && afterSequence + 1 >= cached.startSequence) {
      _touchRun(runId);
      final startOffset = afterSequence + 1 - cached.startSequence;
      final endOffset = end - cached.startSequence + 1;
      return List<CockpitRunEvent>.unmodifiable(
        cached.events.sublist(startOffset, endOffset),
      );
    }
    return _readEventSliceFromDisk(
      runId,
      afterSequence: afterSequence,
      limit: end - afterSequence,
    );
  }

  Future<List<CockpitRunEvent>> _readEventSliceFromDisk(
    String runId, {
    required int afterSequence,
    required int limit,
  }) async {
    if (limit <= 0) return const <CockpitRunEvent>[];
    final eventPath = p.join(stateRoot, 'runs', runId, 'events.ndjson');
    if (await FileSystemEntity.type(eventPath, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return const <CockpitRunEvent>[];
    }
    await _validateCanonicalFile(eventPath, p.join(stateRoot, 'runs', runId));
    final result = <CockpitRunEvent>[];
    var sequence = 0;
    final lines = File(
      eventPath,
    ).openRead().transform(utf8.decoder).transform(const LineSplitter());
    await for (final line in lines) {
      if (line.isEmpty) {
        throw const FormatException(
          'Worker event log contains an empty record.',
        );
      }
      sequence += 1;
      if (sequence <= afterSequence) continue;
      result.add(
        _decodeValidatedEvent(line, runId: runId, expectedSequence: sequence),
      );
      if (result.length >= limit) break;
    }
    return List<CockpitRunEvent>.unmodifiable(result);
  }

  Future<bool> _diskContainsArtifact(String runId, String artifactId) async {
    final eventPath = p.join(stateRoot, 'runs', runId, 'events.ndjson');
    if (await FileSystemEntity.type(eventPath, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return false;
    }
    await _validateCanonicalFile(eventPath, p.join(stateRoot, 'runs', runId));
    var sequence = 0;
    final lines = File(
      eventPath,
    ).openRead().transform(utf8.decoder).transform(const LineSplitter());
    await for (final line in lines) {
      if (line.isEmpty) {
        throw const FormatException(
          'Worker event log contains an empty record.',
        );
      }
      sequence += 1;
      final event = _decodeValidatedEvent(
        line,
        runId: runId,
        expectedSequence: sequence,
      );
      if (event.artifacts.any(
        (artifact) => artifact.artifactId == artifactId,
      )) {
        return true;
      }
    }
    return false;
  }

  CockpitRunEvent _decodeValidatedEvent(
    String line, {
    required String runId,
    required int expectedSequence,
  }) {
    final decoded = jsonDecode(line);
    final event = CockpitRunEvent.fromJson(decoded);
    if (event.projectId != projectId ||
        event.workspaceId != workspaceId ||
        event.runId != runId ||
        event.sequence != expectedSequence) {
      throw const FormatException(
        'Worker event log ownership or sequence is corrupt.',
      );
    }
    return event;
  }

  CockpitFailure _interruptedFailure() => CockpitFailure(
    primary: CockpitApiError(
      code: CockpitErrorCode.interrupted,
      category: CockpitErrorCategory.interrupted,
      message: 'The worker stopped before the run reached a terminal state.',
      retryable: true,
      responsibleLayer: CockpitResponsibleLayer.worker,
    ),
  );

  Future<Directory> _prepareRunDirectory(String runId) async {
    workerId(runId, r'$.runId');
    final runsRoot = p.join(stateRoot, 'runs');
    final directory = Directory(p.join(runsRoot, runId));
    final type = await FileSystemEntity.type(
      directory.path,
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound) {
      await directory.create();
      await _permissionHardener.hardenDirectory(directory);
      await _directorySyncer.sync(runsRoot);
    } else if (type != FileSystemEntityType.directory) {
      throw FileSystemException(
        'Worker run authority is invalid.',
        directory.path,
      );
    }
    await _validateCanonicalDirectory(directory.path, runsRoot);
    return directory;
  }

  Future<void> _validateStateRoot() async {
    final directory = Directory(stateRoot);
    if (!await directory.exists()) {
      throw FileSystemException('Worker state root is unavailable.', stateRoot);
    }
    final canonical = p.normalize(await directory.resolveSymbolicLinks());
    if (!p.equals(canonical, stateRoot)) {
      throw FileSystemException(
        'Worker state root is not canonical.',
        stateRoot,
      );
    }
  }

  Future<void> _validateCanonicalDirectory(
    String path,
    String authority,
  ) async {
    final canonical = p.normalize(await Directory(path).resolveSymbolicLinks());
    if (!p.equals(canonical, path) || !p.isWithin(authority, canonical)) {
      throw FileSystemException(
        'Worker event directory escapes authority.',
        path,
      );
    }
  }

  Future<void> _validateCanonicalFile(String path, String authority) async {
    if (await FileSystemEntity.type(path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw FileSystemException(
        'Worker event log is not a regular file.',
        path,
      );
    }
    final canonical = p.normalize(await File(path).resolveSymbolicLinks());
    if (!p.equals(canonical, path) || !p.isWithin(authority, canonical)) {
      throw FileSystemException('Worker event log escapes authority.', path);
    }
  }

  Future<T> _locked<T>(String runId, Future<T> Function() operation) {
    final previous = _runLocks[runId] ?? Future<void>.value();
    final completer = Completer<T>();
    late final Future<void> current;
    current = previous
        .catchError((Object _) {})
        .then((_) => operation())
        .then(completer.complete, onError: completer.completeError)
        .whenComplete(() {
          if (identical(_runLocks[runId], current)) _runLocks.remove(runId);
        });
    _runLocks[runId] = current;
    return completer.future;
  }
}

String _canonicalEvent(CockpitRunEvent event) => jsonEncode(event.toJson());

final class _CachedRunEvents {
  _CachedRunEvents({
    required this.startSequence,
    required this.totalCount,
    required this.events,
  });

  int startSequence;
  int totalCount;
  final List<CockpitRunEvent> events;
}

final class _EventAcknowledgementCodec
    implements CockpitJsonCodec<Map<String, Object?>> {
  const _EventAcknowledgementCodec();

  @override
  Map<String, Object?> decode(Object? json) => workerObject(json, r'$');

  @override
  Object? encode(Map<String, Object?> value) => value;
}
