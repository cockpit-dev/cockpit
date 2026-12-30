import 'dart:async';

import 'package:cockpit_protocol/cockpit_protocol.dart';

import '../foundation/cockpit_ids.dart';
import '../worker/cockpit_worker_resource_grant.dart';
import '../worker/cockpit_worker_value_reader.dart';
import 'cockpit_lease_registry.dart';
import 'cockpit_lease_support.dart';
import 'cockpit_safe_port_allocator.dart';
import 'cockpit_supervisor_worker_port_bridge.dart';

abstract interface class CockpitSupervisorWorkerResourceAuthority {
  Future<CockpitOperationResult> execute(CockpitOperationInvocation invocation);
}

final class CockpitLeaseWorkerResourceAuthority
    implements CockpitSupervisorWorkerResourceAuthority {
  CockpitLeaseWorkerResourceAuthority({
    required this.workspaceId,
    required CockpitLeaseRegistry leases,
    required CockpitSafePortAllocator ports,
    required CockpitSupervisorWorkerPortBridge portBridge,
    CockpitTokenGenerator? tokenGenerator,
    DateTime Function()? utcNow,
  }) : _leases = leases,
       _ports = ports,
       _portBridge = portBridge,
       _tokenGenerator = tokenGenerator ?? CockpitSecureTokenGenerator(),
       _utcNow = utcNow ?? (() => DateTime.now().toUtc()) {
    workerId(workspaceId, r'$.workspaceId');
  }

  final String workspaceId;
  final CockpitLeaseRegistry _leases;
  final CockpitSafePortAllocator _ports;
  final CockpitSupervisorWorkerPortBridge _portBridge;
  final CockpitTokenGenerator _tokenGenerator;
  final DateTime Function() _utcNow;
  final Map<String, _AuthorityGrant> _grants = <String, _AuthorityGrant>{};
  final Map<String, Future<Map<String, Object?>>> _releaseOperations =
      <String, Future<Map<String, Object?>>>{};

  @override
  Future<CockpitOperationResult> execute(
    CockpitOperationInvocation invocation,
  ) async {
    if (invocation.workspaceId != workspaceId || invocation.rootId != null) {
      throw const FormatException('Resource authority workspace mismatch.');
    }
    final submittedAt = _utcNow();
    final operationId = _newId('ro');
    final output = switch (invocation.kind) {
      'resource.acquire' => await _acquire(invocation),
      'resource.handoff' => await _handoff(invocation),
      'resource.heartbeat' => await _heartbeat(invocation),
      'resource.release' => await _release(invocation),
      _ => throw const FormatException('Unknown resource authority operation.'),
    };
    final finishedAt = _utcNow();
    return CockpitOperationResult(
      operationId: operationId,
      kind: invocation.kind,
      workspaceId: workspaceId,
      lifecycle: CockpitOperationLifecycle.completed,
      outcome: CockpitOperationOutcome.succeeded,
      submittedAt: submittedAt,
      startedAt: submittedAt,
      finishedAt: finishedAt,
      output: output,
    );
  }

  Future<Map<String, Object?>> _acquire(
    CockpitOperationInvocation invocation,
  ) async {
    final input = workerObject(invocation.input, r'$.input');
    workerKeys(
      input,
      const <String>{
        'resourceKind',
        'resourceId',
        'requiresPort',
        'ttlMs',
        'waitMs',
        'holderId',
      },
      r'$.input',
      required: const <String>{
        'resourceKind',
        'resourceId',
        'requiresPort',
        'ttlMs',
        'holderId',
      },
    );
    final kind = _resourceKind(input['resourceKind']);
    final resourceId = workerString(
      input['resourceId'],
      r'$.input.resourceId',
      maximum: 512,
    );
    final holderId = workerId(input['holderId'], r'$.input.holderId');
    final ttlMs = workerInteger(
      input['ttlMs'],
      r'$.input.ttlMs',
      minimum: 1000,
      maximum: cockpitMaximumLeaseTtlMs,
    );
    final requiresPort = workerBoolean(
      input['requiresPort'],
      r'$.input.requiresPort',
    );
    final waitMs = input['waitMs'] == null
        ? null
        : workerInteger(
            input['waitMs'],
            r'$.input.waitMs',
            minimum: 0,
            maximum: 300000,
          );
    final key = invocation.idempotencyKey;
    if (key == null) {
      throw const FormatException('Resource acquisition requires idempotency.');
    }
    CockpitLeaseResource lease;
    CockpitPortReservation? reservation;
    if (requiresPort) {
      if (kind != CockpitLeaseResourceKind.forwardedPort) {
        throw const FormatException('Port resource kind is inconsistent.');
      }
      reservation = await _ports.reserve(
        workspaceId: workspaceId,
        holderId: holderId,
        idempotencyKey: key,
        ttl: Duration(milliseconds: ttlMs),
      );
      lease = reservation.lease;
    } else {
      lease = await _leases.acquire(
        CockpitLeaseRequest(
          workspaceId: workspaceId,
          resourceKind: kind,
          resourceId: resourceId,
          holderId: holderId,
          idempotencyKey: key,
          waitTimeoutMs: _waitTimeout(invocation.deadline, requestedMs: waitMs),
          ttlMs: ttlMs,
        ),
      );
    }
    final expiresAt = lease.expiresAt;
    if (expiresAt == null || lease.state != CockpitLeaseState.active) {
      throw const FormatException('Resource lease is not active.');
    }
    final grantId = _newId('gr');
    final grant = CockpitWorkerResourceGrant(
      grantId: grantId,
      leaseId: lease.leaseId,
      workspaceId: workspaceId,
      holderId: holderId,
      resourceKind: kind,
      resourceId: resourceId,
      expiresAt: expiresAt,
      port: reservation?.port,
      handoffToken: reservation?.handoffToken,
    );
    Future<void> Function()? localCleanup;
    if (reservation == null) {
      Future<void> cleanup() async {
        _evictGrant(grantId, expectedLeaseId: lease.leaseId);
      }

      localCleanup = cleanup;
      _leases.registerLocalCleanup(lease.leaseId, cleanup);
    }
    _grants[grantId] = _AuthorityGrant(
      grant,
      reservation,
      localCleanup: localCleanup,
    );
    return <String, Object?>{'grant': grant.toJson()};
  }

  Future<Map<String, Object?>> _heartbeat(
    CockpitOperationInvocation invocation,
  ) async {
    final active = _grant(invocation.input);
    final CockpitLeaseResource lease;
    try {
      lease = await _leases.heartbeat(
        active.grant.leaseId,
        holderId: active.grant.holderId,
      );
    } on CockpitLeaseException catch (error) {
      if (error.code == 'leaseNotActive') {
        _evictGrant(active.grant.grantId, expected: active);
      }
      rethrow;
    }
    final refreshed = CockpitWorkerResourceGrant(
      grantId: active.grant.grantId,
      leaseId: lease.leaseId,
      workspaceId: workspaceId,
      holderId: lease.holderId,
      resourceKind: lease.resourceKind,
      resourceId: active.grant.resourceId,
      expiresAt: lease.expiresAt!,
      port: active.grant.port,
      handoffToken: active.grant.handoffToken,
    );
    _grants[refreshed.grantId] = active.withGrant(refreshed);
    return <String, Object?>{'grant': refreshed.toJson()};
  }

  Future<Map<String, Object?>> _handoff(
    CockpitOperationInvocation invocation,
  ) async {
    final input = workerObject(invocation.input, r'$.input');
    workerKeys(
      input,
      const <String>{'grantId', 'sessionId'},
      r'$.input',
      required: const <String>{'grantId', 'sessionId'},
    );
    final grantId = workerId(input['grantId'], r'$.input.grantId');
    final active = _grants[grantId];
    final reservation = active?.reservation;
    if (active == null || reservation == null) {
      throw const FormatException(
        'Forwarded-port handoff grant is stale or invalid.',
      );
    }
    final sessionId = workerId(input['sessionId'], r'$.input.sessionId');
    if (sessionId != active.grant.holderId) {
      throw const FormatException('Port handoff session owner is invalid.');
    }
    final remaining = invocation.deadline?.difference(_utcNow());
    if (remaining == null || remaining <= Duration.zero) {
      throw const FormatException('Port handoff deadline has expired.');
    }
    final expectedOwner = _portBridge.expectedOwnerFor(
      grantId,
      sessionId: sessionId,
    );
    const maximum = Duration(milliseconds: cockpitMaximumLeaseTtlMs);
    final timeout = remaining > maximum ? maximum : remaining;
    final CockpitVerifiedPortLease verified;
    try {
      verified = await reservation.handoff(
        binder: _portBridge.binderFor(grantId),
        ownerProbe: _portBridge.ownerProbeFor(grantId),
        expectedOwner: expectedOwner,
        timeout: timeout,
      );
    } on Object {
      if (reservation.state == CockpitPortReservationState.quarantined ||
          reservation.state == CockpitPortReservationState.released) {
        _evictGrant(grantId, expected: active);
      } else if (reservation.state == CockpitPortReservationState.reserved) {
        _portBridge.clearGrant(grantId);
      }
      rethrow;
    }
    final lease = verified.lease;
    final refreshed = CockpitWorkerResourceGrant(
      grantId: active.grant.grantId,
      leaseId: lease.leaseId,
      workspaceId: workspaceId,
      holderId: lease.holderId,
      resourceKind: lease.resourceKind,
      resourceId: active.grant.resourceId,
      expiresAt: lease.expiresAt!,
      port: active.grant.port,
      handoffToken: active.grant.handoffToken,
    );
    _grants[grantId] = active.withGrant(refreshed);
    return <String, Object?>{'verified': true, 'grant': refreshed.toJson()};
  }

  Future<void> releaseGrant(String grantId, {bool cancel = true}) async {
    workerId(grantId, r'$.grantId');
    await _runRelease(grantId, cancel: cancel);
  }

  Future<void> releaseHolder(String holderId, {bool cancel = true}) async {
    workerId(holderId, r'$.holderId');
    final grantIds = _grants.entries
        .where((entry) => entry.value.grant.holderId == holderId)
        .map((entry) => entry.key)
        .toList(growable: false);
    await _releaseGrantIds(grantIds, cancel: cancel);
  }

  Future<void> releaseAll({bool cancel = true}) async {
    final grantIds = _grants.keys.toList(growable: false);
    await _releaseGrantIds(grantIds, cancel: cancel);
    if (_grants.isEmpty) {
      _portBridge.clearAll();
    }
  }

  Future<void> _releaseGrantIds(
    List<String> grantIds, {
    required bool cancel,
  }) async {
    Object? firstError;
    StackTrace? firstStackTrace;
    for (final grantId in grantIds) {
      try {
        await _runRelease(grantId, cancel: cancel);
      } on Object catch (error, stackTrace) {
        firstError ??= error;
        firstStackTrace ??= stackTrace;
      }
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStackTrace!);
    }
  }

  Future<Map<String, Object?>> _release(
    CockpitOperationInvocation invocation,
  ) async {
    final input = workerObject(invocation.input, r'$.input');
    workerKeys(
      input,
      const <String>{'grantId', 'cancel'},
      r'$.input',
      required: const <String>{'grantId', 'cancel'},
    );
    final grantId = workerId(input['grantId'], r'$.input.grantId');
    final cancel = workerBoolean(input['cancel'], r'$.input.cancel');
    return _runRelease(grantId, cancel: cancel);
  }

  Future<Map<String, Object?>> _runRelease(
    String grantId, {
    required bool cancel,
  }) {
    final inFlight = _releaseOperations[grantId];
    if (inFlight != null) return inFlight;
    late final Future<Map<String, Object?>> operation;
    operation = _releaseGrant(grantId, cancel: cancel).whenComplete(() {
      if (identical(_releaseOperations[grantId], operation)) {
        _releaseOperations.remove(grantId);
      }
    });
    _releaseOperations[grantId] = operation;
    return operation;
  }

  Future<Map<String, Object?>> _releaseGrant(
    String grantId, {
    required bool cancel,
  }) async {
    final active = _grants[grantId];
    if (active == null) {
      _portBridge.clearGrant(grantId);
      return <String, Object?>{'released': true, 'alreadyTerminal': true};
    }
    try {
      if (active.reservation != null) {
        final reservation = active.reservation!;
        if (!cancel &&
            reservation.state == CockpitPortReservationState.handedOff) {
          await reservation.relinquish();
        } else {
          await reservation.release();
        }
      } else if (cancel) {
        await _leases.cancel(
          active.grant.leaseId,
          holderId: active.grant.holderId,
        );
      } else {
        await _leases.release(
          active.grant.leaseId,
          holderId: active.grant.holderId,
        );
      }
    } on CockpitLeaseException catch (error) {
      if (error.code == 'leaseNotFound' ||
          error.code == 'leaseHolderMismatch') {
        _evictGrant(grantId, expected: active);
      }
      rethrow;
    }
    _evictGrant(grantId, expected: active);
    return <String, Object?>{'released': true, 'alreadyTerminal': false};
  }

  void _evictGrant(
    String grantId, {
    _AuthorityGrant? expected,
    String? expectedLeaseId,
  }) {
    final current = _grants[grantId];
    if (current != null &&
        (expected == null || identical(current, expected)) &&
        (expectedLeaseId == null || current.grant.leaseId == expectedLeaseId)) {
      final cleanup = current.localCleanup;
      if (cleanup != null) {
        _leases.unregisterLocalCleanup(current.grant.leaseId, cleanup);
      }
      _grants.remove(grantId);
    }
    _portBridge.clearGrant(grantId);
  }

  _AuthorityGrant _grant(Map<String, Object?> input) {
    workerKeys(
      input,
      const <String>{'grantId'},
      r'$.input',
      required: const <String>{'grantId'},
    );
    final grantId = workerId(input['grantId'], r'$.input.grantId');
    final grant = _grants[grantId];
    if (grant == null) throw const FormatException('Resource grant is stale.');
    return grant;
  }

  CockpitLeaseResourceKind _resourceKind(Object? value) {
    final name = workerString(value, r'$.input.resourceKind', maximum: 64);
    final matches = CockpitLeaseResourceKind.values
        .where((kind) => kind.name == name)
        .toList(growable: false);
    if (matches.length != 1) {
      throw const FormatException('Unknown resource kind.');
    }
    return matches.single;
  }

  int _waitTimeout(DateTime? deadline, {int? requestedMs}) {
    if (deadline == null) return 0;
    final remaining = deadline
        .difference(_utcNow())
        .inMilliseconds
        .clamp(0, 300000);
    if (requestedMs == null) return remaining;
    return requestedMs < remaining ? requestedMs : remaining;
  }

  String _newId(String prefix) =>
      _tokenGenerator.nextResourceId(prefix.substring(0, 1));
}

final class _AuthorityGrant {
  const _AuthorityGrant(this.grant, this.reservation, {this.localCleanup});

  final CockpitWorkerResourceGrant grant;
  final CockpitPortReservation? reservation;
  final Future<void> Function()? localCleanup;

  _AuthorityGrant withGrant(CockpitWorkerResourceGrant next) =>
      _AuthorityGrant(next, reservation, localCleanup: localCleanup);
}
