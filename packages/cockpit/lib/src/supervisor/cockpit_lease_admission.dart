part of 'cockpit_lease_registry.dart';

extension CockpitLeaseAdmissionOperations on CockpitLeaseRegistry {
  Future<R> withActiveWorkspaceAdmission<R>(
    String workspaceId,
    Future<R> Function() action,
  ) async {
    final initialScope = await _workspaceAuthority.resolveActive(workspaceId);
    return _admissionLocks.run(
      <String>{initialScope.rootId},
      <String>{workspaceId},
      () async {
        final currentScope = await _workspaceAuthority.resolveActive(
          workspaceId,
        );
        if (currentScope.rootId != initialScope.rootId ||
            currentScope.workspaceId != initialScope.workspaceId) {
          throw const CockpitLeaseException(
            code: 'leaseAuthorityChanged',
            message: 'Workspace lease authority changed during admission.',
          );
        }
        return action();
      },
    );
  }

  Future<CockpitLeaseResource> acquire(
    CockpitLeaseRequest request, {
    CockpitLeaseCancellationSignal? cancellation,
    String? handoffToken,
  }) async {
    _cleanupProbes.resolve(request.resourceKind);
    if (handoffToken != null &&
        (request.resourceKind != CockpitLeaseResourceKind.forwardedPort ||
            !cockpitIsValidPortHandoffToken(handoffToken) ||
            !cockpitIsValidLoopbackPortResource(request.resourceId))) {
      throw const CockpitLeaseException(
        code: 'invalidPortHandoff',
        message: 'Port handoff metadata is invalid.',
      );
    }
    if (cancellation?.isCancelled ?? false) {
      throw const CockpitLeaseException(
        code: 'leaseCancelled',
        message: 'Lease acquisition was cancelled before admission.',
      );
    }
    final admitted = await withActiveWorkspaceAdmission(
      request.workspaceId,
      () async {
        if (cancellation?.isCancelled ?? false) {
          throw const CockpitLeaseException(
            code: 'leaseCancelled',
            message: 'Lease acquisition was cancelled during admission.',
          );
        }
        return _submit(request, handoffToken);
      },
    );
    if (cancellation?.isCancelled ?? false) {
      return _cancelWaitingLease(admitted.leaseId, request.holderId);
    }
    if (admitted.state == CockpitLeaseState.active) return admitted;
    return _waitForAdmission(admitted.leaseId, request, cancellation);
  }

  Future<CockpitLeaseResource> _submit(
    CockpitLeaseRequest request,
    String? handoffToken,
  ) => _database.transact<CockpitLeaseResource>((state) async {
    final now = _now;
    _pruneReleased(state, now);
    _expireDue(state, now);
    final matches = state.leases
        .where(
          (record) =>
              record.workspaceId == request.workspaceId &&
              record.idempotencyKey == request.idempotencyKey.value,
        )
        .toList();
    late final CockpitLeaseRecord record;
    if (matches.isNotEmpty) {
      if (matches.length != 1 ||
          !matches.single.matchesRequest(request, handoffToken: handoffToken)) {
        throw const CockpitLeaseException(
          code: 'idempotencyConflict',
          message:
              'Idempotency key was already used for another lease request.',
        );
      }
      record = matches.single;
    } else {
      final quarantined = state.leases
          .where(
            (candidate) =>
                candidate.resourceKind == request.resourceKind &&
                candidate.resourceId == request.resourceId &&
                candidate.state == CockpitLeaseState.quarantined,
          )
          .firstOrNull;
      if (quarantined != null) {
        throw CockpitLeaseException(
          code: 'resourceQuarantined',
          message: 'Lease resource is quarantined.',
          lease: _resource(state, quarantined),
        );
      }
      record = CockpitLeaseRecord(
        leaseId: _newId(state, CockpitIdKind.lease),
        workspaceId: request.workspaceId,
        resourceKind: request.resourceKind,
        resourceId: request.resourceId,
        holderId: request.holderId,
        idempotencyKey: request.idempotencyKey.value,
        waitTimeoutMs: request.waitTimeoutMs,
        ttlMs: request.ttlMs,
        sequence: state.nextSequence,
        state: CockpitLeaseState.queued,
        requestedAt: now,
        handoffToken: handoffToken,
        portPhase: handoffToken == null
            ? null
            : CockpitDurablePortPhase.reserved,
      );
      state.nextSequence += 1;
      state.leases.add(record);
    }
    _grantAvailable(state, now);
    final current = state.byId(record.leaseId);
    return CockpitLockedJsonUpdate.write(state, _resource(state, current));
  });

  Future<R?> replayPortReservation<R>({
    required String workspaceId,
    required CockpitIdempotencyKey idempotencyKey,
    required FutureOr<R> Function(CockpitDurablePortReservation reservation)
    replay,
  }) async {
    return withActiveWorkspaceAdmission(workspaceId, () async {
      final reservation = await _findPortReservation(
        workspaceId: workspaceId,
        idempotencyKey: idempotencyKey,
      );
      if (reservation == null) return null;
      return replay(reservation);
    });
  }

  Future<CockpitDurablePortReservation?> _findPortReservation({
    required String workspaceId,
    required CockpitIdempotencyKey idempotencyKey,
  }) => _database.transact<CockpitDurablePortReservation?>((state) async {
    final now = _now;
    _pruneReleased(state, now);
    _expireDue(state, now);
    _grantAvailable(state, now);
    final matches = state.leases
        .where(
          (record) =>
              record.workspaceId == workspaceId &&
              record.idempotencyKey == idempotencyKey.value,
        )
        .toList();
    if (matches.isEmpty) {
      return CockpitLockedJsonUpdate.write(state, null);
    }
    final record = matches.single;
    if (record.resourceKind != CockpitLeaseResourceKind.forwardedPort ||
        record.handoffToken == null) {
      throw const CockpitLeaseException(
        code: 'idempotencyConflict',
        message: 'Idempotency key belongs to another lease operation.',
      );
    }
    return CockpitLockedJsonUpdate.write(
      state,
      CockpitDurablePortReservation(
        lease: _resource(state, record),
        handoffToken: record.handoffToken!,
        ttlMs: record.ttlMs,
        phase: record.portPhase!,
        expectedOwner: record.portOwner,
      ),
    );
  });

  Future<CockpitLeaseResource> _waitForAdmission(
    String leaseId,
    CockpitLeaseRequest request,
    CockpitLeaseCancellationSignal? cancellation,
  ) async {
    final deadline = request.waitTimeoutMs == 0
        ? null
        : CockpitMonotonicDeadline.after(
            _clock,
            Duration(milliseconds: request.waitTimeoutMs),
          );
    while (true) {
      final snapshot = await _pollAdmissionState(
        leaseId,
        request.resourceKind,
        request.resourceId,
      );
      if (cancellation?.isCancelled ?? false) {
        return _cancelWaitingLease(leaseId, request.holderId);
      }
      final current = snapshot.lease;
      switch (current.state) {
        case CockpitLeaseState.active:
          if (snapshot.persistedActive) return current;
          final confirmed = await _ensureActivePersisted(leaseId);
          if (confirmed.state == CockpitLeaseState.active) return confirmed;
          continue;
        case CockpitLeaseState.queued:
          final quarantined = snapshot.quarantined;
          if (quarantined != null) {
            final finished = await _finishQueuedWait(leaseId, request.holderId);
            if (finished.state == CockpitLeaseState.active) return finished;
            throw CockpitLeaseException(
              code: 'resourceQuarantined',
              message: 'Lease resource is quarantined.',
              lease: quarantined,
            );
          }
          break;
        case CockpitLeaseState.quarantined:
          throw CockpitLeaseException(
            code: 'resourceQuarantined',
            message: 'Lease resource is quarantined.',
            lease: current,
          );
        case CockpitLeaseState.releasing || CockpitLeaseState.expired:
          break;
        case CockpitLeaseState.released:
          if (snapshot.persistedReleased) {
            throw CockpitLeaseException(
              code: 'resourceBusy',
              message: 'Lease wait ended before the resource became available.',
              lease: current,
            );
          }
          return _timeoutWaitingLease(leaseId, request.holderId);
      }
      if (deadline == null || deadline.isExpired) {
        return _timeoutWaitingLease(leaseId, request.holderId);
      }
      final delay = deadline.clamp(_pollInterval);
      final recovery = snapshot.needsRecovery
          ? await _beginResourceRecovery(
              request.resourceKind,
              request.resourceId,
              includeQuarantined: false,
            )
          : null;
      final waits = <Future<void>>[
        ?recovery,
        if (cancellation != null) cancellation.whenCancelled,
      ];
      if (waits.isEmpty) {
        await _clock.delay(delay);
      } else {
        final done = Completer<void>.sync();
        final timer = _clock.schedule(delay, () {
          scheduleMicrotask(() {
            if (!done.isCompleted) done.complete();
          });
        });
        for (final wait in waits) {
          unawaited(
            wait.then<void>(
              (_) {
                timer.cancel();
                if (!done.isCompleted) done.complete();
              },
              onError: (Object error, StackTrace stackTrace) {
                timer.cancel();
                if (!done.isCompleted) done.completeError(error, stackTrace);
              },
            ),
          );
        }
        await done.future;
      }
    }
  }

  Future<
    ({
      CockpitLeaseResource lease,
      bool persistedActive,
      bool persistedReleased,
      bool needsRecovery,
      CockpitLeaseResource? quarantined,
    })
  >
  _pollAdmissionState(
    String leaseId,
    CockpitLeaseResourceKind resourceKind,
    String resourceId,
  ) => _database.readOnly((state) {
    final now = _now;
    final storedState = state.byId(leaseId).state;
    _pruneReleased(state, now);
    _expireDue(state, now);
    final quarantined = state.leases
        .where(
          (record) =>
              record.resourceKind == resourceKind &&
              record.resourceId == resourceId &&
              record.state == CockpitLeaseState.quarantined,
        )
        .firstOrNull;
    final needsRecovery = state.leases.any(
      (record) =>
          record.resourceKind == resourceKind &&
          record.resourceId == resourceId &&
          record.needsCleanup &&
          record.state != CockpitLeaseState.quarantined &&
          !_isClaimActive(record, now),
    );
    _grantAvailable(state, now);
    return (
      lease: _resource(state, state.byId(leaseId)),
      persistedActive: storedState == CockpitLeaseState.active,
      persistedReleased: storedState == CockpitLeaseState.released,
      needsRecovery: needsRecovery,
      quarantined: quarantined == null ? null : _resource(state, quarantined),
    );
  });

  Future<CockpitLeaseResource> _ensureActivePersisted(String leaseId) =>
      _database.transact<CockpitLeaseResource>((state) async {
        final now = _now;
        final before = state.byId(leaseId);
        if (before.state == CockpitLeaseState.active &&
            before.expiresAt!.isAfter(now)) {
          return CockpitLockedJsonUpdate.readOnly(
            state,
            _resource(state, before),
          );
        }
        _pruneReleased(state, now);
        _expireDue(state, now);
        _grantAvailable(state, now);
        final after = state.byId(leaseId);
        return CockpitLockedJsonUpdate.write(state, _resource(state, after));
      });

  Future<CockpitLeaseResource> _timeoutWaitingLease(
    String leaseId,
    String holderId,
  ) async {
    final current = await _finishQueuedWait(leaseId, holderId);
    if (current.state == CockpitLeaseState.active) return current;
    throw CockpitLeaseException(
      code: 'resourceBusy',
      message: 'Lease wait timeout expired.',
      lease: current,
    );
  }

  Future<CockpitLeaseResource> _cancelWaitingLease(
    String leaseId,
    String holderId,
  ) async {
    final current = await cancel(leaseId, holderId: holderId);
    throw CockpitLeaseException(
      code: 'leaseCancelled',
      message: 'Lease acquisition was cancelled.',
      lease: current,
    );
  }
}
