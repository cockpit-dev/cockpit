import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/foundation/cockpit_host_coordinator.dart';
import 'package:cockpit/src/foundation/cockpit_locked_json_store.dart';
import 'package:cockpit/src/foundation/cockpit_permissions.dart';
import 'package:cockpit/src/infrastructure/cockpit_monotonic_clock.dart';
import 'package:cockpit/src/supervisor/cockpit_daemon_discovery.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory temporary;
  late String root;
  late File leaseFile;

  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('cockpit-coordinator-');
    root = await temporary.resolveSymbolicLinks();
    leaseFile = File(p.join(root, 'leases', 'coordinator-leases.json'));
  });

  tearDown(() async {
    if (await temporary.exists()) await temporary.delete(recursive: true);
  });

  test('pure read operations perform zero disk creation or writes', () async {
    final hardener = _CountingPermissionHardener();
    final syncer = _CountingDirectorySyncer();
    final coordinator = CockpitHostCoordinator(
      file: leaseFile,
      permissionHardener: hardener,
      directorySyncer: syncer,
      processIdentityProbe: _FakeProcessIdentityProbe(<int, String>{
        101: 'id1',
      }),
      currentPid: 101,
    );

    expect(await coordinator.listLeases(), isEmpty);
    expect(await coordinator.inspectResource('device:ios:sim-1'), isNull);
    expect(await leaseFile.parent.exists(), isFalse);
    expect(await leaseFile.exists(), isFalse);
    expect(await File('${leaseFile.path}.lock').exists(), isFalse);
    expect(hardener.calls, 0);
    expect(syncer.calls, 0);

    final handle = await coordinator.acquire(
      resourceKey: 'device:ios:sim-1',
      workspacePath: p.join(root, 'wt-a'),
      sessionLabel: 'verify',
    );
    final dataStatBefore = await leaseFile.stat();
    final lockStatBefore = await File('${leaseFile.path}.lock').stat();
    final hardenerBefore = hardener.calls;
    final syncerBefore = syncer.calls;

    await Future<void>.delayed(const Duration(milliseconds: 20));
    final listed = await coordinator.listLeases();
    final inspected = await coordinator.inspectResource('device:ios:sim-1');

    expect(listed.single.leaseId, handle.lease.leaseId);
    expect(inspected?.leaseId, handle.lease.leaseId);
    expect((await leaseFile.stat()).modified, dataStatBefore.modified);
    expect(
      (await File('${leaseFile.path}.lock').stat()).modified,
      lockStatBefore.modified,
    );
    expect(hardener.calls, hardenerBefore);
    expect(syncer.calls, syncerBefore);
  });

  test('different devices and worktrees acquire concurrently', () async {
    final wtA = await Directory(p.join(root, 'wt-a')).create(recursive: true);
    final wtB = await Directory(p.join(root, 'wt-b')).create(recursive: true);
    final probe = _FakeProcessIdentityProbe(<int, String>{
      101: 'start-101',
      202: 'start-202',
    });
    final coordinatorA = _fakeCoordinator(leaseFile, probe: probe, pid: 101);
    final coordinatorB = _fakeCoordinator(leaseFile, probe: probe, pid: 202);

    final handles = await Future.wait<CockpitCoordinatorLeaseHandle>(
      <Future<CockpitCoordinatorLeaseHandle>>[
        coordinatorA.acquire(
          resourceKey: 'device:ios:udid-1',
          workspacePath: wtA.path,
          sessionLabel: 'verify',
        ),
        coordinatorB.acquire(
          resourceKey: 'device:android:serial-2',
          workspacePath: wtB.path,
          sessionLabel: 'dev',
        ),
      ],
    );

    final leases = await coordinatorA.listLeases();
    expect(
      leases.map((lease) => lease.resourceKey),
      orderedEquals(<String>['device:android:serial-2', 'device:ios:udid-1']),
    );
    expect(handles[0].lease.workspacePath, await wtA.resolveSymbolicLinks());
    expect(handles[1].lease.workspacePath, await wtB.resolveSymbolicLinks());

    await Future.wait(handles.map((handle) => handle.release()));
    expect(await coordinatorA.listLeases(), isEmpty);
  });

  test(
    'same resource fails fast with owner workspace, pid, session, and expiry',
    () async {
      final clock = _FakeClock(DateTime.utc(2026, 12, 30, 12));
      final probe = _FakeProcessIdentityProbe(<int, String>{
        111: 'start-111',
        222: 'start-222',
      });
      final wtA = p.join(root, 'wt-owner');
      final wtB = p.join(root, 'wt-waiter');
      final owner = _fakeCoordinator(
        leaseFile,
        probe: probe,
        clock: clock,
        pid: 111,
      );
      final contender = _fakeCoordinator(
        leaseFile,
        probe: probe,
        clock: clock,
        pid: 222,
      );

      final handle = await owner.acquire(
        resourceKey: 'device:ios:shared',
        workspacePath: wtA,
        sessionLabel: 'dev',
        ttl: const Duration(minutes: 5),
      );

      CockpitHostResourceBusyException? caught;
      try {
        await contender.acquire(
          resourceKey: 'device:ios:shared',
          workspacePath: wtB,
          sessionLabel: 'verify',
        );
      } on CockpitHostResourceBusyException catch (error) {
        caught = error;
      }

      expect(caught, isNotNull);
      expect(caught!.resourceKey, 'device:ios:shared');
      expect(caught.ownerWorkspacePath, p.normalize(p.absolute(wtA)));
      expect(caught.ownerPid, 111);
      expect(caught.sessionLabel, 'dev');
      expect(caught.expiresAtUtc, handle.lease.expiresAtUtc);
      expect(caught.leaseId, handle.lease.leaseId);
      expect(caught.toString(), contains(p.normalize(p.absolute(wtA))));
      expect(caught.toString(), contains('111'));
      expect(caught.toString(), contains('device:ios:shared'));
      expect(caught.toString(), contains('dev'));
    },
  );

  test(
    'wait mode polls readOnly with zero disk writes and acquires upon release',
    () async {
      final probe = _FakeProcessIdentityProbe(<int, String>{
        111: 'start-111',
        222: 'start-222',
      });
      final ownerHardener = _CountingPermissionHardener();
      final ownerSyncer = _CountingDirectorySyncer();
      final waiterHardener = _CountingPermissionHardener();
      final waiterSyncer = _CountingDirectorySyncer();

      final owner = CockpitHostCoordinator(
        file: leaseFile,
        permissionHardener: ownerHardener,
        directorySyncer: ownerSyncer,
        processIdentityProbe: probe,
        currentPid: 111,
        initialPollInterval: const Duration(milliseconds: 10),
        maxPollInterval: const Duration(milliseconds: 20),
      );
      final waiter = CockpitHostCoordinator(
        file: leaseFile,
        permissionHardener: waiterHardener,
        directorySyncer: waiterSyncer,
        processIdentityProbe: probe,
        currentPid: 222,
        initialPollInterval: const Duration(milliseconds: 10),
        maxPollInterval: const Duration(milliseconds: 20),
      );

      final first = await owner.acquire(
        resourceKey: 'device:ios:shared',
        workspacePath: p.join(root, 'wt-a'),
        sessionLabel: 'dev',
      );
      final dataStatBefore = await leaseFile.stat();
      final lockStatBefore = await File('${leaseFile.path}.lock').stat();

      var waiterAcquired = false;
      final waitFuture = waiter
          .acquire(
            resourceKey: 'device:ios:shared',
            workspacePath: p.join(root, 'wt-b'),
            sessionLabel: 'verify',
            wait: true,
            waitTimeout: const Duration(seconds: 5),
          )
          .then((handle) {
            waiterAcquired = true;
            return handle;
          });

      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(waiterAcquired, isFalse);
      expect(waiterHardener.calls, 0);
      expect(waiterSyncer.calls, 0);
      expect((await leaseFile.stat()).modified, dataStatBefore.modified);
      expect(
        (await File('${leaseFile.path}.lock').stat()).modified,
        lockStatBefore.modified,
      );

      await first.release();
      final second = await waitFuture;
      expect(second.lease.ownerPid, 222);
      expect(second.lease.leaseId, isNot(first.lease.leaseId));
      await second.release();
    },
  );

  test(
    'wait mode times out with busy exception and supports cancellation',
    () async {
      final clock = _FakeClock(DateTime.utc(2026, 12, 30, 12));
      final probe = _FakeProcessIdentityProbe(<int, String>{
        111: 'start-111',
        222: 'start-222',
      });
      final owner = _fakeCoordinator(
        leaseFile,
        probe: probe,
        clock: clock,
        pid: 111,
      );
      final waiter = _fakeCoordinator(
        leaseFile,
        probe: probe,
        clock: clock,
        pid: 222,
      );

      await owner.acquire(
        resourceKey: 'port:9123',
        workspacePath: p.join(root, 'wt-a'),
        sessionLabel: 'daemon',
      );

      await expectLater(
        waiter.acquire(
          resourceKey: 'port:9123',
          workspacePath: p.join(root, 'wt-b'),
          sessionLabel: 'verify',
          wait: true,
          waitTimeout: const Duration(milliseconds: 60),
        ),
        throwsA(
          isA<CockpitHostResourceBusyException>()
              .having((error) => error.ownerPid, 'ownerPid', 111)
              .having(
                (error) => error.waited,
                'waited',
                const Duration(milliseconds: 60),
              ),
        ),
      );

      final cancel = Completer<void>();
      final cancelledFuture = waiter.acquire(
        resourceKey: 'port:9123',
        workspacePath: p.join(root, 'wt-b'),
        sessionLabel: 'verify',
        wait: true,
        waitTimeout: const Duration(seconds: 30),
        cancellation: cancel.future,
      );
      cancel.complete();
      await expectLater(
        cancelledFuture,
        throwsA(isA<CockpitHostCoordinatorCancelledException>()),
      );

      final alreadyCancelled = Completer<void>()..complete();
      await expectLater(
        waiter.acquire(
          resourceKey: 'port:9999',
          workspacePath: p.join(root, 'wt-b'),
          sessionLabel: 'verify',
          cancellation: alreadyCancelled.future,
        ),
        throwsA(isA<CockpitHostCoordinatorCancelledException>()),
      );
      expect(await waiter.inspectResource('port:9999'), isNull);
    },
  );

  test(
    'immediately reclaims dead PID lease before TTL and invokes onReclaim',
    () async {
      final clock = _FakeClock(DateTime.utc(2026, 12, 30, 12));
      final probe = _FakeProcessIdentityProbe(<int, String>{
        111: 'start-111',
        222: 'start-222',
      });
      final owner = _fakeCoordinator(
        leaseFile,
        probe: probe,
        clock: clock,
        pid: 111,
      );
      final contender = _fakeCoordinator(
        leaseFile,
        probe: probe,
        clock: clock,
        pid: 222,
      );

      final deadHandle = await owner.acquire(
        resourceKey: 'device:android:emu-1',
        workspacePath: p.join(root, 'wt-dead'),
        sessionLabel: 'verify',
        ttl: const Duration(minutes: 5),
      );

      // Simulate SIGKILL: process disappears while TTL still has 5 minutes left.
      probe.identities.remove(111);

      CockpitCoordinatorLease? reclaimed;
      final newHandle = await contender.acquire(
        resourceKey: 'device:android:emu-1',
        workspacePath: p.join(root, 'wt-new'),
        sessionLabel: 'verify',
        onReclaim: (stale) => reclaimed = stale,
      );

      expect(reclaimed?.leaseId, deadHandle.lease.leaseId);
      expect(newHandle.lease.ownerPid, 222);
      expect(newHandle.lease.ownerProcessIdentity, 'start-222');

      // Releasing the stale handle must NOT remove the new owner's lease.
      await deadHandle.release();
      expect(
        (await contender.inspectResource('device:android:emu-1'))?.leaseId,
        newHandle.lease.leaseId,
      );
      await expectLater(deadHandle.renew(), throwsStateError);
    },
  );

  test('releases reclaimed lease if onReclaim throws', () async {
    final probe = _FakeProcessIdentityProbe(<int, String>{
      111: 'start-111',
      222: 'start-222',
    });
    final owner = _fakeCoordinator(leaseFile, probe: probe, pid: 111);
    final contender = _fakeCoordinator(leaseFile, probe: probe, pid: 222);

    await owner.acquire(
      resourceKey: 'port:8080',
      workspacePath: p.join(root, 'wt-a'),
      sessionLabel: 'dev',
    );
    probe.identities.remove(111);

    await expectLater(
      contender.acquire(
        resourceKey: 'port:8080',
        workspacePath: p.join(root, 'wt-b'),
        sessionLabel: 'verify',
        onReclaim: (_) => throw StateError('cleanup boom'),
      ),
      throwsStateError,
    );

    expect(await contender.inspectResource('port:8080'), isNull);
  });

  test(
    'wait mode detects holder death immediately without waiting TTL',
    () async {
      final probe = _FakeProcessIdentityProbe(<int, String>{
        111: 'start-111',
        222: 'start-222',
      });
      final owner = _fakeCoordinator(leaseFile, probe: probe, pid: 111);
      final waiter = _fakeCoordinator(leaseFile, probe: probe, pid: 222);

      await owner.acquire(
        resourceKey: 'device:ios:sim-live',
        workspacePath: p.join(root, 'wt-a'),
        sessionLabel: 'verify',
        ttl: const Duration(minutes: 5),
      );

      Timer(
        const Duration(milliseconds: 35),
        () => probe.identities.remove(111),
      );
      final stopwatch = Stopwatch()..start();
      final acquired = await waiter.acquire(
        resourceKey: 'device:ios:sim-live',
        workspacePath: p.join(root, 'wt-b'),
        sessionLabel: 'verify',
        wait: true,
        waitTimeout: const Duration(seconds: 5),
      );
      stopwatch.stop();

      expect(acquired.lease.ownerPid, 222);
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 1)));
    },
  );

  test(
    'reclaims lease when PID is reused with a different start identity',
    () async {
      final probe = _FakeProcessIdentityProbe(<int, String>{
        500: 'boot-epoch-1',
      });
      final previousProcess = _fakeCoordinator(
        leaseFile,
        probe: probe,
        pid: 500,
      );
      final stale = await previousProcess.acquire(
        resourceKey: 'device:ios:reused',
        workspacePath: p.join(root, 'wt-old'),
        sessionLabel: 'verify',
        ttl: const Duration(minutes: 5),
      );

      // Same PID 500, different OS start identity -> old process is dead.
      probe.identities[500] = 'boot-epoch-2';
      final reusedProcess = _fakeCoordinator(leaseFile, probe: probe, pid: 500);
      CockpitCoordinatorLease? reclaimed;
      final current = await reusedProcess.acquire(
        resourceKey: 'device:ios:reused',
        workspacePath: p.join(root, 'wt-new'),
        sessionLabel: 'dev',
        onReclaim: (lease) => reclaimed = lease,
      );

      expect(reclaimed?.leaseId, stale.lease.leaseId);
      expect(current.lease.ownerPid, 500);
      expect(current.lease.ownerProcessIdentity, 'boot-epoch-2');
      expect(current.lease.leaseId, isNot(stale.lease.leaseId));
    },
  );

  test('reclaims real killed child process lease in under 1s', () async {
    final script = await File(
      p.join(root, 'hold_lease.dart'),
    ).writeAsString(_childLeaseHolderSource);
    final args = <String>[
      if (Platform.packageConfig != null)
        '--packages=${Platform.packageConfig}',
      script.path,
      leaseFile.path,
      'device:ios:real-child',
      p.join(root, 'wt-child'),
    ];
    final child = await Process.start(Platform.resolvedExecutable, args);
    addTearDown(() => child.kill(ProcessSignal.sigkill));
    final stderrLines = <String>[];
    child.stderr
        .transform(const SystemEncoding().decoder)
        .listen(stderrLines.add);
    final firstLine = await child.stdout
        .transform(const SystemEncoding().decoder)
        .expand((chunk) => chunk.split('\n'))
        .firstWhere((line) => line.trim().isNotEmpty)
        .timeout(
          const Duration(seconds: 10),
          onTimeout: () => fail(
            'Child failed to acquire lease. stderr: ${stderrLines.join()}',
          ),
        );
    expect(firstLine.trim(), startsWith('ACQUIRED:'));
    final childLeaseId = firstLine.trim().substring('ACQUIRED:'.length);

    final coordinator = CockpitHostCoordinator(
      file: leaseFile,
      permissionHardener: _CountingPermissionHardener(),
      directorySyncer: _CountingDirectorySyncer(),
      processIdentityProbe: const CockpitSystemProcessIdentityProbe(),
    );

    // While child is alive, parent must fail fast with busy naming child PID.
    await expectLater(
      coordinator.acquire(
        resourceKey: 'device:ios:real-child',
        workspacePath: p.join(root, 'wt-parent'),
        sessionLabel: 'verify',
      ),
      throwsA(
        isA<CockpitHostResourceBusyException>().having(
          (error) => error.ownerPid,
          'ownerPid',
          child.pid,
        ),
      ),
    );

    // Kill child abruptly (SIGKILL) so it cannot release its 5-minute lease.
    expect(child.kill(ProcessSignal.sigkill), isTrue);
    await child.exitCode;

    final stopwatch = Stopwatch()..start();
    CockpitCoordinatorLease? reclaimed;
    final handle = await coordinator.acquire(
      resourceKey: 'device:ios:real-child',
      workspacePath: p.join(root, 'wt-parent'),
      sessionLabel: 'verify',
      onReclaim: (stale) => reclaimed = stale,
    );
    stopwatch.stop();

    expect(reclaimed?.leaseId, childLeaseId);
    expect(reclaimed?.ownerPid, child.pid);
    expect(handle.lease.ownerPid, pid);
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 1)));
    await handle.release();
  });

  test(
    'isolated mode skips global locking, disk I/O, and process probing',
    () async {
      final hardener = _CountingPermissionHardener();
      final syncer = _CountingDirectorySyncer();
      final probe = _FailingProcessIdentityProbe();
      final clock = _FakeClock(DateTime.utc(2026, 12, 30, 12));
      final coordinator = CockpitHostCoordinator(
        file: leaseFile,
        permissionHardener: hardener,
        directorySyncer: syncer,
        processIdentityProbe: probe,
        clock: clock,
      );

      final handle = await coordinator.acquire(
        resourceKey: 'device:ios:ephemeral',
        workspacePath: p.join(root, 'wt-ci'),
        sessionLabel: 'verify',
        ttl: const Duration(minutes: 2),
        isolated: true,
      );
      clock.advance(const Duration(minutes: 1));
      final renewed = await handle.renew(ttl: const Duration(minutes: 3));
      expect(renewed.expiresAtUtc, DateTime.utc(2026, 12, 30, 12, 4));
      expect(renewed.acquiredAtUtc, DateTime.utc(2026, 12, 30, 12));

      await handle.release();
      await handle.release();
      expect(handle.isReleased, isTrue);
      await expectLater(handle.renew(), throwsStateError);
      expect(await leaseFile.parent.exists(), isFalse);
      expect(hardener.calls, 0);
      expect(syncer.calls, 0);
    },
  );

  test('withLease releases on normal return and thrown exceptions', () async {
    final probe = _FakeProcessIdentityProbe(<int, String>{101: 'start-101'});
    final coordinator = _fakeCoordinator(leaseFile, probe: probe, pid: 101);

    final value = await coordinator.withLease<int>(
      resourceKey: 'device:macos:host',
      workspacePath: p.join(root, 'wt-a'),
      sessionLabel: 'verify',
      action: (handle) async {
        expect(
          (await coordinator.inspectResource('device:macos:host'))?.leaseId,
          handle.lease.leaseId,
        );
        return 42;
      },
    );
    expect(value, 42);
    expect(await coordinator.inspectResource('device:macos:host'), isNull);

    await expectLater(
      coordinator.withLease<void>(
        resourceKey: 'device:macos:host',
        workspacePath: p.join(root, 'wt-a'),
        sessionLabel: 'verify',
        action: (_) async => throw StateError('boom'),
      ),
      throwsStateError,
    );
    expect(await coordinator.inspectResource('device:macos:host'), isNull);
  });

  test(
    'concurrent acquire calls serialize safely without double-granting',
    () async {
      final probe = _FakeProcessIdentityProbe(<int, String>{
        for (var i = 1; i <= 12; i += 1) i: 'start-$i',
      });
      final results = await Future.wait<CockpitCoordinatorLeaseHandle?>(
        <Future<CockpitCoordinatorLeaseHandle?>>[
          for (var i = 1; i <= 12; i += 1)
            _fakeCoordinator(leaseFile, probe: probe, pid: i)
                .acquire(
                  resourceKey: 'device:ios:hot-target',
                  workspacePath: p.join(root, 'wt-$i'),
                  sessionLabel: 'verify',
                )
                .then<CockpitCoordinatorLeaseHandle?>((handle) => handle)
                .catchError(
                  (_) => null,
                  test: (error) => error is CockpitHostResourceBusyException,
                ),
        ],
      );

      final winners = results
          .whereType<CockpitCoordinatorLeaseHandle>()
          .toList();
      expect(winners, hasLength(1));
      await winners.single.release();
      await winners.single.release();
    },
  );

  test(
    'concurrent acquire calls across separate OS processes grant exactly one holder',
    () async {
      final script = await File(
        p.join(root, 'race_acquire.dart'),
      ).writeAsString(_childRaceSource);
      final processes = await Future.wait<Process>(<Future<Process>>[
        for (var i = 0; i < 6; i += 1)
          Process.start(Platform.resolvedExecutable, <String>[
            if (Platform.packageConfig != null)
              '--packages=${Platform.packageConfig}',
            script.path,
            leaseFile.path,
            'device:ios:cross-proc',
            p.join(root, 'wt-$i'),
          ]),
      ]);
      addTearDown(() async {
        for (final process in processes) {
          process.kill(ProcessSignal.sigkill);
        }
      });

      final outcomes = await Future.wait<String>(
        processes.map(
          (process) => process.stdout
              .transform(const SystemEncoding().decoder)
              .expand((chunk) => chunk.split('\n'))
              .firstWhere((line) => line.trim().isNotEmpty)
              .then((line) => line.trim())
              .timeout(const Duration(seconds: 10)),
        ),
      );
      expect(outcomes.where((line) => line == 'WON'), hasLength(1));
      expect(outcomes.where((line) => line == 'BUSY'), hasLength(5));

      for (final process in processes) {
        process.stdin.writeln('release');
        await process.stdin.close();
        expect(await process.exitCode, 0);
      }
    },
  );

  test(
    'renew updates expiry and expired leases are reclaimed cleanly',
    () async {
      final clock = _FakeClock(DateTime.utc(2026, 12, 30, 12));
      final probe = _FakeProcessIdentityProbe(<int, String>{
        101: 'start-101',
        202: 'start-202',
      });
      final owner = _fakeCoordinator(
        leaseFile,
        probe: probe,
        clock: clock,
        pid: 101,
      );
      final contender = _fakeCoordinator(
        leaseFile,
        probe: probe,
        clock: clock,
        pid: 202,
      );

      final handle = await owner.acquire(
        resourceKey: 'port:5000',
        workspacePath: p.join(root, 'wt-a'),
        sessionLabel: 'dev',
        ttl: const Duration(seconds: 30),
      );
      clock.advance(const Duration(seconds: 20));
      final renewed = await handle.renew();
      expect(renewed.acquiredAtUtc, DateTime.utc(2026, 12, 30, 12));
      expect(renewed.heartbeatAtUtc, DateTime.utc(2026, 12, 30, 12, 0, 20));
      expect(renewed.expiresAtUtc, DateTime.utc(2026, 12, 30, 12, 0, 50));

      clock.advance(const Duration(seconds: 30));
      expect(await contender.inspectResource('port:5000'), isNull);
      expect(await contender.listLeases(), isEmpty);

      CockpitCoordinatorLease? reclaimed;
      final replacement = await contender.acquire(
        resourceKey: 'port:5000',
        workspacePath: p.join(root, 'wt-b'),
        sessionLabel: 'verify',
        onReclaim: (stale) => reclaimed = stale,
      );
      expect(reclaimed?.leaseId, handle.lease.leaseId);
      expect(replacement.lease.ownerPid, 202);
    },
  );

  test('reports corrupt lease document without dropping entries', () async {
    await leaseFile.parent.create(recursive: true);
    await leaseFile.writeAsString('{broken');
    final coordinator = _fakeCoordinator(
      leaseFile,
      probe: _FakeProcessIdentityProbe(<int, String>{101: 'start-101'}),
      pid: 101,
    );

    await expectLater(
      coordinator.listLeases(),
      throwsA(
        isA<CockpitStorageException>().having(
          (error) => error.code,
          'code',
          'storageCorrupt',
        ),
      ),
    );
  });

  test(
    'withLease renews held lease periodically and cancels in finally',
    () async {
      final coordinator = _fakeCoordinator(
        leaseFile,
        probe: _FakeProcessIdentityProbe(<int, String>{101: 'start-101'}),
        pid: 101,
      );
      DateTime? initialHeartbeat;
      DateTime? renewedHeartbeat;

      await coordinator.withLease(
        resourceKey: 'device:macos:renew-test',
        workspacePath: p.join(root, 'wt-renew'),
        sessionLabel: 'verify',
        ttl: const Duration(milliseconds: 120),
        action: (handle) async {
          initialHeartbeat = handle.lease.heartbeatAtUtc;
          await Future<void>.delayed(const Duration(milliseconds: 150));
          renewedHeartbeat = handle.lease.heartbeatAtUtc;
        },
      );

      expect(renewedHeartbeat, isNotNull);
      expect(renewedHeartbeat!.isAfter(initialHeartbeat!), isTrue);
      expect(
        await coordinator.inspectResource('device:macos:renew-test'),
        isNull,
      );
    },
  );

  test(
    'acquire handles cancellation completed with error without unhandled async error',
    () async {
      final holder = _fakeCoordinator(
        leaseFile,
        probe: _FakeProcessIdentityProbe(<int, String>{101: 'start-101'}),
        pid: 101,
      );
      final waiter = _fakeCoordinator(
        leaseFile,
        probe: _FakeProcessIdentityProbe(<int, String>{
          101: 'start-101',
          202: 'start-202',
        }),
        pid: 202,
      );
      final lease = await holder.acquire(
        resourceKey: 'device:macos:err-cancel',
        workspacePath: p.join(root, 'wt-holder'),
        sessionLabel: 'holder',
      );
      addTearDown(lease.release);

      final errors = <Object>[];
      Object? caught;
      await runZonedGuarded(() async {
        final cancel = Completer<void>();
        final pending = waiter.acquire(
          resourceKey: 'device:macos:err-cancel',
          workspacePath: p.join(root, 'wt-waiter'),
          sessionLabel: 'waiter',
          wait: true,
          waitTimeout: const Duration(seconds: 2),
          cancellation: cancel.future,
        );
        cancel.completeError(StateError('boom'));
        try {
          await pending;
        } on Object catch (error) {
          caught = error;
        }
      }, (error, _) => errors.add(error));
      expect(caught, isA<CockpitHostCoordinatorCancelledException>());
      expect(errors, isEmpty);
    },
  );

  test(
    'withLease stops renewing once renew throws StateError for lost lease',
    () async {
      final probe = _FakeProcessIdentityProbe(<int, String>{101: 'start-101'});
      final coordinator = _fakeCoordinator(leaseFile, probe: probe, pid: 101);
      var readCount = 0;
      await coordinator.withLease(
        resourceKey: 'device:macos:lost-lease',
        workspacePath: p.join(root, 'wt-lost'),
        sessionLabel: 'verify',
        ttl: const Duration(milliseconds: 90),
        action: (handle) async {
          // Overwrite lease file so the stored leaseId no longer matches,
          // causing handle.renew() to throw StateError while isReleased == false.
          final replacement = CockpitCoordinatorLease(
            leaseId: 'lease-replacement',
            resourceKey: 'device:macos:lost-lease',
            ownerPid: 999,
            ownerProcessIdentity: 'start-999',
            workspacePath: p.join(root, 'wt-other'),
            sessionLabel: 'other',
            acquiredAtUtc: DateTime.now().toUtc(),
            expiresAtUtc: DateTime.now().toUtc().add(
              const Duration(minutes: 5),
            ),
            heartbeatAtUtc: DateTime.now().toUtc(),
          );
          await leaseFile.writeAsString(
            jsonEncode(<String, Object?>{
              'schemaVersion': CockpitHostCoordinator.schemaVersion,
              'leases': <String, Object?>{
                'device:macos:lost-lease': replacement.toJson(),
              },
            }),
          );
          await Future<void>.delayed(const Duration(milliseconds: 120));
          final after = await coordinator.inspectResource(
            'device:macos:lost-lease',
          );
          expect(after?.leaseId, 'lease-replacement');
          readCount += 1;
        },
      );
      expect(readCount, 1);
    },
  );
}

CockpitHostCoordinator _fakeCoordinator(
  File leaseFile, {
  required CockpitProcessIdentityProbe probe,
  CockpitMonotonicClock? clock,
  required int pid,
}) => CockpitHostCoordinator(
  file: leaseFile,
  permissionHardener: _CountingPermissionHardener(),
  directorySyncer: _CountingDirectorySyncer(),
  processIdentityProbe: probe,
  clock: clock,
  currentPid: pid,
  initialPollInterval: const Duration(milliseconds: 10),
  maxPollInterval: const Duration(milliseconds: 25),
);

final class _FakeProcessIdentityProbe implements CockpitProcessIdentityProbe {
  _FakeProcessIdentityProbe(this.identities);

  final Map<int, String> identities;

  @override
  Future<String?> readStartIdentity(int processId) async =>
      identities[processId];
}

final class _FailingProcessIdentityProbe
    implements CockpitProcessIdentityProbe {
  @override
  Future<String?> readStartIdentity(int processId) {
    throw StateError('Process probe should not be invoked in isolated mode.');
  }
}

final class _FakeClock implements CockpitMonotonicClock {
  _FakeClock(this._utcNow);

  DateTime _utcNow;
  Duration _elapsed = Duration.zero;

  void advance(Duration delta) {
    _elapsed += delta;
    _utcNow = _utcNow.add(delta);
  }

  @override
  Duration get elapsed => _elapsed;

  @override
  DateTime get utcNow => _utcNow;

  @override
  Future<void> delay(Duration duration) async {
    advance(duration);
  }

  @override
  CockpitCancellable schedule(Duration duration, void Function() callback) {
    final timer = _FakeTimer();
    scheduleMicrotask(() {
      if (timer.cancelled) return;
      advance(duration);
      callback();
    });
    return timer;
  }
}

final class _FakeTimer implements CockpitCancellable {
  bool cancelled = false;

  @override
  void cancel() {
    cancelled = true;
  }
}

final class _CountingPermissionHardener implements CockpitPermissionHardener {
  int calls = 0;

  @override
  CockpitPermissionPolicy get policy => CockpitPermissionPolicy.posixOwnerOnly;

  @override
  Future<void> hardenDirectory(Directory directory) async {
    calls += 1;
  }

  @override
  Future<void> hardenFile(File file) async {
    calls += 1;
  }
}

final class _CountingDirectorySyncer implements CockpitDirectorySyncer {
  int calls = 0;

  @override
  Future<void> sync(String directoryPath) async {
    calls += 1;
  }
}

const String _childLeaseHolderSource = r'''
import 'dart:io';

import 'package:cockpit/src/foundation/cockpit_host_coordinator.dart';
import 'package:cockpit/src/foundation/cockpit_locked_json_store.dart';
import 'package:cockpit/src/foundation/cockpit_permissions.dart';

Future<void> main(List<String> args) async {
  final coordinator = CockpitHostCoordinator(
    file: File(args[0]),
    permissionHardener: const _NoopHardener(),
    directorySyncer: const _NoopSyncer(),
  );
  final handle = await coordinator.acquire(
    resourceKey: args[1],
    workspacePath: args[2],
    sessionLabel: 'verify',
    ttl: const Duration(minutes: 5),
  );
  stdout.writeln('ACQUIRED:${handle.lease.leaseId}');
  await stdout.flush();
  await stdin.first;
}

final class _NoopHardener implements CockpitPermissionHardener {
  const _NoopHardener();

  @override
  CockpitPermissionPolicy get policy => CockpitPermissionPolicy.posixOwnerOnly;

  @override
  Future<void> hardenDirectory(Directory directory) async {}

  @override
  Future<void> hardenFile(File file) async {}
}

final class _NoopSyncer implements CockpitDirectorySyncer {
  const _NoopSyncer();

  @override
  Future<void> sync(String directoryPath) async {}
}
''';

const String _childRaceSource = r'''
import 'dart:io';

import 'package:cockpit/src/foundation/cockpit_host_coordinator.dart';
import 'package:cockpit/src/foundation/cockpit_locked_json_store.dart';
import 'package:cockpit/src/foundation/cockpit_permissions.dart';

Future<void> main(List<String> args) async {
  final coordinator = CockpitHostCoordinator(
    file: File(args[0]),
    permissionHardener: const _NoopHardener(),
    directorySyncer: const _NoopSyncer(),
  );
  CockpitCoordinatorLeaseHandle? handle;
  try {
    handle = await coordinator.acquire(
      resourceKey: args[1],
      workspacePath: args[2],
      sessionLabel: 'verify',
      ttl: const Duration(minutes: 5),
    );
    stdout.writeln('WON');
  } on CockpitHostResourceBusyException {
    stdout.writeln('BUSY');
  }
  await stdout.flush();
  await stdin.first;
  await handle?.release();
}

final class _NoopHardener implements CockpitPermissionHardener {
  const _NoopHardener();

  @override
  CockpitPermissionPolicy get policy => CockpitPermissionPolicy.posixOwnerOnly;

  @override
  Future<void> hardenDirectory(Directory directory) async {}

  @override
  Future<void> hardenFile(File file) async {}
}

final class _NoopSyncer implements CockpitDirectorySyncer {
  const _NoopSyncer();

  @override
  Future<void> sync(String directoryPath) async {}
}
''';
