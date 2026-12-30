import 'dart:io';

import 'package:cockpit/src/supervisor/cockpit_lease_registry.dart';
import 'package:cockpit/src/supervisor/cockpit_lease_support.dart';
import 'package:cockpit/src/supervisor/cockpit_port_models.dart';
import 'package:cockpit/src/supervisor/cockpit_safe_port_allocator.dart';
import 'package:cockpit/src/supervisor/cockpit_supervisor_port_ownership_inspector.dart';
import 'package:cockpit/src/supervisor/cockpit_supervisor_worker_port_bridge.dart';
import 'package:cockpit/src/supervisor/cockpit_worker_resource_authority.dart';
import 'package:cockpit/src/worker/cockpit_worker_protocol_result.dart';
import 'package:cockpit/src/worker/cockpit_worker_resource_grant.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:test/test.dart';

import 'cockpit_lease_test_support.dart';

void main() {
  test('release clears grants, expected owners, and handoff tokens', () async {
    final fixture = await CockpitLeaseTestFixture.create();
    addTearDown(fixture.dispose);
    final harness = _AuthorityHarness(fixture);
    addTearDown(harness.dispose);

    final grant = await harness.acquirePort(
      key: 'port.normal',
      holderId: 'sessionA',
    );
    await harness.handoff(grant, sessionId: 'sessionA');
    await harness.release(grant.grantId);

    await harness.expectAllThreeMapsCleared(grant.grantId);
    expect(
      (await fixture.registry.get(grant.leaseId)).state,
      CockpitLeaseState.released,
    );
  });

  test(
    'expired handoff deadline fails without populating expected owners',
    () async {
      final fixture = await CockpitLeaseTestFixture.create();
      addTearDown(fixture.dispose);
      final harness = _AuthorityHarness(fixture);
      addTearDown(harness.dispose);

      final grant = await harness.acquirePort(
        key: 'port.expired-deadline',
        holderId: 'sessionA',
      );
      await expectLater(
        harness.handoff(
          grant,
          sessionId: 'sessionA',
          deadline: DateTime.now().toUtc().subtract(const Duration(seconds: 1)),
        ),
        throwsA(isA<FormatException>()),
      );

      await harness.expectBridgeMapsCleared(grant.grantId);
      await harness.release(grant.grantId, cancel: true);
      await harness.expectAllThreeMapsCleared(grant.grantId);
    },
  );

  test(
    'quarantined handoff failure cleans up grants and port bridge maps',
    () async {
      final fixture = await CockpitLeaseTestFixture.create();
      addTearDown(fixture.dispose);
      final harness = _AuthorityHarness(fixture, failBind: true);
      addTearDown(harness.dispose);

      final grant = await harness.acquirePort(
        key: 'port.fail-bind',
        holderId: 'sessionA',
      );
      await expectLater(
        harness.handoff(grant, sessionId: 'sessionA'),
        throwsA(isA<CockpitLeaseException>()),
      );

      harness.failBind = false;
      await harness.expectAllThreeMapsCleared(grant.grantId);
      expect(
        (await fixture.registry.get(grant.leaseId)).state,
        CockpitLeaseState.quarantined,
      );
    },
  );

  test(
    'releaseHolder releases only that holder grants and held port sockets',
    () async {
      final fixture = await CockpitLeaseTestFixture.create();
      addTearDown(fixture.dispose);
      final harness = _AuthorityHarness(fixture);
      addTearDown(harness.dispose);

      final portGrant = await harness.acquirePort(
        key: 'port.holder-a',
        holderId: 'sessionA',
      );
      final deviceGrantA = await harness.acquireDevice(
        key: 'device.holder-a',
        holderId: 'sessionA',
        resourceId: 'device-a',
      );
      final deviceGrantB = await harness.acquireDevice(
        key: 'device.holder-b',
        holderId: 'sessionB',
        resourceId: 'device-b',
      );

      await harness.handoff(portGrant, sessionId: 'sessionA');

      await harness.authority.releaseHolder('sessionA');

      await harness.expectAllThreeMapsCleared(portGrant.grantId);
      await harness.expectGrantCleared(deviceGrantA.grantId);
      expect(
        (await fixture.registry.get(portGrant.leaseId)).state,
        CockpitLeaseState.released,
      );
      expect(
        (await fixture.registry.get(deviceGrantA.leaseId)).state,
        CockpitLeaseState.released,
      );
      expect(
        (await fixture.registry.get(deviceGrantB.leaseId)).state,
        CockpitLeaseState.active,
      );

      await harness.authority.releaseAll();
      await harness.expectGrantCleared(deviceGrantB.grantId);
      expect(
        (await fixture.registry.get(deviceGrantB.leaseId)).state,
        CockpitLeaseState.released,
      );
    },
  );

  test(
    'external lease recovery evicts non-port grants via local cleanup',
    () async {
      final clock = TestLeaseClock();
      final fixture = await CockpitLeaseTestFixture.create(clock: clock);
      addTearDown(fixture.dispose);
      final harness = _AuthorityHarness(fixture);
      addTearDown(harness.dispose);

      final grant = await harness.acquireDevice(
        key: 'device.recover',
        holderId: 'sessionA',
        resourceId: 'device-recover',
        ttlMs: 1000,
      );
      clock.advance(const Duration(milliseconds: 1001));
      await fixture.registry.recover();

      await harness.expectGrantCleared(grant.grantId);
      expect(
        (await fixture.registry.get(grant.leaseId)).state,
        CockpitLeaseState.released,
      );
    },
  );

  test('heartbeat on expired lease evicts the stale grant', () async {
    final clock = TestLeaseClock();
    final fixture = await CockpitLeaseTestFixture.create(clock: clock);
    addTearDown(fixture.dispose);
    final harness = _AuthorityHarness(fixture);
    addTearDown(harness.dispose);

    final grant = await harness.acquireDevice(
      key: 'device.heartbeat-expired',
      holderId: 'sessionA',
      resourceId: 'device-hb',
      ttlMs: 1000,
    );
    clock.advance(const Duration(milliseconds: 1001));

    await expectLater(
      harness.heartbeat(grant.grantId),
      throwsA(
        isA<CockpitLeaseException>().having(
          (error) => error.code,
          'code',
          'leaseNotActive',
        ),
      ),
    );
    await harness.expectGrantCleared(grant.grantId);
  });

  test(
    'forceReleaseQuarantined evicts non-port grants via local cleanup',
    () async {
      final fixture = await CockpitLeaseTestFixture.create();
      addTearDown(fixture.dispose);
      final harness = _AuthorityHarness(fixture);
      addTearDown(harness.dispose);

      final grant = await harness.acquireDevice(
        key: 'device.force-release',
        holderId: 'sessionA',
        resourceId: 'device-force-release',
      );
      await fixture.registry.quarantine(
        grant.leaseId,
        holderId: grant.holderId,
        failure: testLeaseFailure('manualQuarantine'),
      );
      final released = await fixture.registry.forceReleaseQuarantined(
        leaseId: grant.leaseId,
        workspaceId: grant.workspaceId,
        resourceKind: grant.resourceKind,
        resourceId: grant.resourceId,
        holderId: grant.holderId,
      );

      expect(released.forceReleased, isTrue);
      expect(released.after.state, CockpitLeaseState.released);
      await harness.expectGrantCleared(grant.grantId);
    },
  );
}

final class _AuthorityHarness {
  _AuthorityHarness(CockpitLeaseTestFixture fixture, {this.failBind = false}) {
    bridge = CockpitSupervisorWorkerPortBridge(
      workspaceId: 'workspaceA',
      workerOwnerId: 'workerA',
      workerProcessId: 4242,
      processStartIdentity: 'processA',
      ownershipInspector: const _AlwaysOwnedInspector(),
      call: _handlePeerCall,
    );
    authority = CockpitLeaseWorkerResourceAuthority(
      workspaceId: 'workspaceA',
      leases: fixture.registry,
      ports: CockpitSafePortAllocator(leases: fixture.registry),
      portBridge: bridge,
    );
  }

  bool failBind;
  late final CockpitSupervisorWorkerPortBridge bridge;
  late final CockpitLeaseWorkerResourceAuthority authority;
  final List<ServerSocket> _sockets = <ServerSocket>[];

  Future<void> dispose() async {
    for (final socket in _sockets) {
      await socket.close();
    }
  }

  Future<CockpitWorkerResourceGrant> acquirePort({
    required String key,
    required String holderId,
  }) async {
    final result = await authority.execute(
      CockpitOperationInvocation(
        kind: 'resource.acquire',
        workspaceId: 'workspaceA',
        idempotencyKey: CockpitIdempotencyKey(key),
        deadline: _deadline(),
        input: <String, Object?>{
          'resourceKind': CockpitLeaseResourceKind.forwardedPort.name,
          'resourceId': 'workspaceA:app.launch',
          'requiresPort': true,
          'ttlMs': 30000,
          'holderId': holderId,
        },
      ),
    );
    return CockpitWorkerResourceGrant.fromJson(result.output!['grant']);
  }

  Future<CockpitWorkerResourceGrant> acquireDevice({
    required String key,
    required String holderId,
    required String resourceId,
    int ttlMs = 30000,
  }) async {
    final result = await authority.execute(
      CockpitOperationInvocation(
        kind: 'resource.acquire',
        workspaceId: 'workspaceA',
        idempotencyKey: CockpitIdempotencyKey(key),
        deadline: _deadline(),
        input: <String, Object?>{
          'resourceKind': CockpitLeaseResourceKind.device.name,
          'resourceId': resourceId,
          'requiresPort': false,
          'ttlMs': ttlMs,
          'holderId': holderId,
        },
      ),
    );
    return CockpitWorkerResourceGrant.fromJson(result.output!['grant']);
  }

  Future<void> handoff(
    CockpitWorkerResourceGrant grant, {
    required String sessionId,
    DateTime? deadline,
  }) => authority.execute(
    CockpitOperationInvocation(
      kind: 'resource.handoff',
      workspaceId: 'workspaceA',
      deadline: deadline ?? _deadline(),
      input: <String, Object?>{
        'grantId': grant.grantId,
        'sessionId': sessionId,
      },
    ),
  );

  Future<CockpitOperationResult> heartbeat(String grantId) => authority.execute(
    CockpitOperationInvocation(
      kind: 'resource.heartbeat',
      workspaceId: 'workspaceA',
      deadline: _deadline(),
      input: <String, Object?>{'grantId': grantId},
    ),
  );

  Future<CockpitOperationResult> release(
    String grantId, {
    bool cancel = false,
  }) => authority.execute(
    CockpitOperationInvocation(
      kind: 'resource.release',
      workspaceId: 'workspaceA',
      deadline: _deadline(),
      input: <String, Object?>{'grantId': grantId, 'cancel': cancel},
    ),
  );

  Future<void> expectGrantCleared(String grantId) async {
    await expectLater(
      heartbeat(grantId),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('stale'),
        ),
      ),
    );
    final result = await release(grantId);
    expect(result.output!['alreadyTerminal'], isTrue);
  }

  Future<void> expectBridgeMapsCleared(String grantId) async {
    await expectLater(
      bridge
          .ownerProbeFor(grantId)
          .inspect(
            address: InternetAddress.loopbackIPv4,
            port: 1,
            deadline: _deadline(),
          ),
      throwsLease('portHandoffEvidenceMissing'),
    );

    // Re-populating only _expectedOwners must still fail inspection, proving
    // _handoffTokens[grantId] was removed.
    bridge.expectedOwnerFor(grantId, sessionId: 'sessionCheck');
    await expectLater(
      bridge
          .ownerProbeFor(grantId)
          .inspect(
            address: InternetAddress.loopbackIPv4,
            port: 1,
            deadline: _deadline(),
          ),
      throwsLease('portHandoffEvidenceMissing'),
    );
    bridge.clearGrant(grantId);

    // Re-populating only _handoffTokens must still fail inspection, proving
    // _expectedOwners[grantId] was removed.
    await bridge
        .binderFor(grantId)
        .bind(
          CockpitPortBindRequest(
            address: InternetAddress.loopbackIPv4,
            port: 1,
            handoffToken: 'token-check-01234567890123456789',
            deadline: _deadline(),
          ),
        );
    await expectLater(
      bridge
          .ownerProbeFor(grantId)
          .inspect(
            address: InternetAddress.loopbackIPv4,
            port: 1,
            deadline: _deadline(),
          ),
      throwsLease('portHandoffEvidenceMissing'),
    );
    bridge.clearGrant(grantId);
  }

  Future<void> expectAllThreeMapsCleared(String grantId) async {
    await expectGrantCleared(grantId);
    await expectBridgeMapsCleared(grantId);
  }

  Future<Object?> _handlePeerCall({
    required String method,
    required Map<String, Object?> params,
    required DateTime deadline,
  }) async {
    final invocation = CockpitOperationInvocation.fromJson(
      params['invocation'],
    );
    if (invocation.kind == 'worker.port.bind' && !failBind) {
      final port = invocation.input['port']! as int;
      if (port > 1) {
        final socket = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          port,
          shared: false,
        );
        _sockets.add(socket);
      }
    }
    return CockpitWorkerOperationResult(
      CockpitOperationResult(
        operationId: 'op-bind',
        kind: invocation.kind,
        workspaceId: 'workspaceA',
        lifecycle: CockpitOperationLifecycle.completed,
        outcome: CockpitOperationOutcome.succeeded,
        submittedAt: DateTime.now().toUtc(),
        startedAt: DateTime.now().toUtc(),
        finishedAt: DateTime.now().toUtc(),
        output: <String, Object?>{'bound': !failBind},
      ),
    ).toJson();
  }
}

final class _AlwaysOwnedInspector
    implements CockpitSupervisorPortOwnershipInspector {
  const _AlwaysOwnedInspector();

  @override
  Future<CockpitSupervisorPortOwnershipEvidence?> inspect({
    required InternetAddress address,
    required int port,
    required DateTime deadline,
  }) async => const CockpitSupervisorPortOwnershipEvidence(
    listenerProcessId: 4343,
    listenerStartIdentity: 'listener-A',
    ownedByWorker: true,
  );
}

DateTime _deadline() => DateTime.now().toUtc().add(const Duration(seconds: 5));

Matcher throwsLease(String code) => throwsA(
  isA<CockpitLeaseException>().having((error) => error.code, 'code', code),
);
