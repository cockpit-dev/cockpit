import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../infrastructure/cockpit_monotonic_clock.dart';
import '../supervisor/cockpit_daemon_discovery.dart';
import 'cockpit_home.dart';
import 'cockpit_ids.dart';
import 'cockpit_locked_json_store.dart';
import 'cockpit_permissions.dart';

typedef CockpitStaleLeaseCleanup =
    FutureOr<void> Function(CockpitCoordinatorLease staleLease);

final class CockpitCoordinatorLease {
  CockpitCoordinatorLease({
    required this.leaseId,
    required this.resourceKey,
    required this.ownerPid,
    required this.ownerProcessIdentity,
    required this.workspacePath,
    required this.sessionLabel,
    required this.acquiredAtUtc,
    required this.expiresAtUtc,
    required this.heartbeatAtUtc,
  }) {
    _validateBoundedToken(leaseId, 'leaseId', maxLength: 128);
    _validateBoundedToken(resourceKey, 'resourceKey', maxLength: 512);
    if (ownerPid <= 0) {
      throw ArgumentError.value(ownerPid, 'ownerPid', 'Must be positive.');
    }
    _validateBoundedToken(
      ownerProcessIdentity,
      'ownerProcessIdentity',
      maxLength: 512,
    );
    if (workspacePath.trim().isEmpty) {
      throw ArgumentError.value(
        workspacePath,
        'workspacePath',
        'Must not be empty.',
      );
    }
    _validateBoundedToken(sessionLabel, 'sessionLabel', maxLength: 128);
    if (!acquiredAtUtc.isUtc || !expiresAtUtc.isUtc || !heartbeatAtUtc.isUtc) {
      throw ArgumentError('Lease timestamps must be UTC.');
    }
    if (expiresAtUtc.isBefore(acquiredAtUtc)) {
      throw ArgumentError('expiresAtUtc must not precede acquiredAtUtc.');
    }
  }

  final String leaseId;
  final String resourceKey;
  final int ownerPid;
  final String ownerProcessIdentity;
  final String workspacePath;
  final String sessionLabel;
  final DateTime acquiredAtUtc;
  final DateTime expiresAtUtc;
  final DateTime heartbeatAtUtc;

  bool isExpiredAt(DateTime utcNow) => !expiresAtUtc.isAfter(utcNow);

  Map<String, Object?> toJson() => <String, Object?>{
    'leaseId': leaseId,
    'resourceKey': resourceKey,
    'ownerPid': ownerPid,
    'ownerProcessIdentity': ownerProcessIdentity,
    'workspacePath': workspacePath,
    'sessionLabel': sessionLabel,
    'acquiredAtUtc': acquiredAtUtc.toUtc().toIso8601String(),
    'expiresAtUtc': expiresAtUtc.toUtc().toIso8601String(),
    'heartbeatAtUtc': heartbeatAtUtc.toUtc().toIso8601String(),
  };

  factory CockpitCoordinatorLease.fromJson(Object? value) {
    if (value is! Map<Object?, Object?> ||
        value.keys.any((key) => key is! String)) {
      throw const FormatException('Coordinator lease must be an object.');
    }
    final json = value.cast<String, Object?>();
    const fields = <String>{
      'leaseId',
      'resourceKey',
      'ownerPid',
      'ownerProcessIdentity',
      'workspacePath',
      'sessionLabel',
      'acquiredAtUtc',
      'expiresAtUtc',
      'heartbeatAtUtc',
    };
    if (json.length != fields.length ||
        !json.keys.toSet().containsAll(fields)) {
      throw const FormatException('Coordinator lease fields are invalid.');
    }
    final leaseId = json['leaseId'];
    final resourceKey = json['resourceKey'];
    final ownerPid = json['ownerPid'];
    final ownerProcessIdentity = json['ownerProcessIdentity'];
    final workspacePath = json['workspacePath'];
    final sessionLabel = json['sessionLabel'];
    final acquiredRaw = json['acquiredAtUtc'];
    final expiresRaw = json['expiresAtUtc'];
    final heartbeatRaw = json['heartbeatAtUtc'];
    if (leaseId is! String ||
        resourceKey is! String ||
        ownerPid is! int ||
        ownerProcessIdentity is! String ||
        workspacePath is! String ||
        sessionLabel is! String ||
        acquiredRaw is! String ||
        expiresRaw is! String ||
        heartbeatRaw is! String) {
      throw const FormatException('Coordinator lease value types are invalid.');
    }
    final acquiredAtUtc = DateTime.tryParse(acquiredRaw);
    final expiresAtUtc = DateTime.tryParse(expiresRaw);
    final heartbeatAtUtc = DateTime.tryParse(heartbeatRaw);
    if (acquiredAtUtc == null ||
        expiresAtUtc == null ||
        heartbeatAtUtc == null ||
        !acquiredAtUtc.isUtc ||
        !expiresAtUtc.isUtc ||
        !heartbeatAtUtc.isUtc) {
      throw const FormatException('Coordinator lease timestamps are invalid.');
    }
    try {
      return CockpitCoordinatorLease(
        leaseId: leaseId,
        resourceKey: resourceKey,
        ownerPid: ownerPid,
        ownerProcessIdentity: ownerProcessIdentity,
        workspacePath: workspacePath,
        sessionLabel: sessionLabel,
        acquiredAtUtc: acquiredAtUtc,
        expiresAtUtc: expiresAtUtc,
        heartbeatAtUtc: heartbeatAtUtc,
      );
    } on ArgumentError catch (error) {
      throw FormatException('Coordinator lease is invalid: ${error.message}');
    }
  }
}

final class CockpitHostResourceBusyException implements Exception {
  const CockpitHostResourceBusyException({
    required this.resourceKey,
    required this.ownerWorkspacePath,
    required this.ownerPid,
    required this.sessionLabel,
    required this.expiresAtUtc,
    this.leaseId,
    this.waited,
  });

  final String resourceKey;
  final String ownerWorkspacePath;
  final int ownerPid;
  final String sessionLabel;
  final DateTime expiresAtUtc;
  final String? leaseId;
  final Duration? waited;

  @override
  String toString() {
    final waitNote = waited == null
        ? ''
        : ' after waiting ${waited!.inMilliseconds}ms';
    return 'Resource "$resourceKey" is busy$waitNote: '
        'held by workspace "$ownerWorkspacePath" '
        '(pid: $ownerPid, session: $sessionLabel, '
        'expiresAtUtc: ${expiresAtUtc.toUtc().toIso8601String()}).';
  }
}

final class CockpitHostCoordinatorCancelledException implements Exception {
  const CockpitHostCoordinatorCancelledException(this.resourceKey);

  final String resourceKey;

  @override
  String toString() => 'Cancelled while waiting for resource "$resourceKey".';
}

final class CockpitCoordinatorLeaseHandle {
  CockpitCoordinatorLeaseHandle._({
    required CockpitHostCoordinator coordinator,
    required CockpitCoordinatorLease lease,
    required Duration defaultTtl,
    required bool isolated,
  }) : _coordinator = coordinator,
       _lease = lease,
       _defaultTtl = defaultTtl,
       _isolated = isolated;

  final CockpitHostCoordinator _coordinator;
  final Duration _defaultTtl;
  final bool _isolated;
  CockpitCoordinatorLease _lease;
  bool _released = false;
  Future<void>? _releaseFuture;

  CockpitCoordinatorLease get lease => _lease;

  Duration get defaultTtl => _defaultTtl;

  bool get isReleased => _released;

  Future<CockpitCoordinatorLease> renew({Duration? ttl}) async {
    if (_released) {
      throw StateError('Cannot renew released lease "${_lease.leaseId}".');
    }
    final effectiveTtl = ttl ?? _defaultTtl;
    if (effectiveTtl <= Duration.zero) {
      throw ArgumentError.value(effectiveTtl, 'ttl', 'Must be positive.');
    }
    final updated = _isolated
        ? _coordinator._renewInMemory(_lease, effectiveTtl)
        : await _coordinator._renewStored(_lease, effectiveTtl);
    _lease = updated;
    return updated;
  }

  Future<void> release() {
    if (_released) return Future<void>.value();
    if (_isolated) {
      _released = true;
      return Future<void>.value();
    }
    return _releaseFuture ??= _performRelease();
  }

  Future<void> _performRelease() async {
    try {
      await _coordinator._releaseStored(_lease);
      _released = true;
    } catch (_) {
      _releaseFuture = null;
      rethrow;
    }
  }
}

final class CockpitHostCoordinator {
  CockpitHostCoordinator({
    required File file,
    CockpitPermissionHardener? permissionHardener,
    CockpitDirectorySyncer? directorySyncer,
    CockpitProcessIdentityProbe? processIdentityProbe,
    CockpitMonotonicClock? clock,
    CockpitIdGenerator? idGenerator,
    int? currentPid,
    Duration initialPollInterval = defaultInitialPollInterval,
    Duration maxPollInterval = defaultMaxPollInterval,
  }) : _processIdentityProbe =
           processIdentityProbe ?? const CockpitSystemProcessIdentityProbe(),
       _clock = clock ?? CockpitSystemMonotonicClock(),
       _idGenerator = idGenerator ?? CockpitSecureIdGenerator(),
       _currentPid = currentPid ?? pid,
       _initialPollInterval = initialPollInterval,
       _maxPollInterval = maxPollInterval,
       _store = _createStore(
         file: file,
         permissionHardener: permissionHardener,
         directorySyncer: directorySyncer,
       ) {
    if (_currentPid <= 0) {
      throw ArgumentError.value(_currentPid, 'currentPid', 'Must be positive.');
    }
    if (initialPollInterval <= Duration.zero ||
        maxPollInterval < initialPollInterval) {
      throw ArgumentError(
        'Poll intervals must be positive with maxPollInterval >= initialPollInterval.',
      );
    }
  }

  factory CockpitHostCoordinator.forHome(
    CockpitHomePaths homePaths, {
    CockpitPermissionHardener? permissionHardener,
    CockpitDirectorySyncer? directorySyncer,
    CockpitProcessIdentityProbe? processIdentityProbe,
    CockpitMonotonicClock? clock,
    CockpitIdGenerator? idGenerator,
    int? currentPid,
    Duration initialPollInterval = defaultInitialPollInterval,
    Duration maxPollInterval = defaultMaxPollInterval,
  }) => CockpitHostCoordinator(
    file: File(p.join(homePaths.leasesDirectory, defaultFileName)),
    permissionHardener: permissionHardener,
    directorySyncer: directorySyncer,
    processIdentityProbe: processIdentityProbe,
    clock: clock,
    idGenerator: idGenerator,
    currentPid: currentPid,
    initialPollInterval: initialPollInterval,
    maxPollInterval: maxPollInterval,
  );

  static const String schemaVersion = 'cockpit.coordinator-leases/v1';
  static const String defaultFileName = 'coordinator-leases.json';
  static const Duration defaultLeaseTtl = Duration(minutes: 5);
  static const Duration defaultWaitTimeout = Duration(minutes: 2);
  static const Duration defaultInitialPollInterval = Duration(milliseconds: 25);
  static const Duration defaultMaxPollInterval = Duration(milliseconds: 250);
  static const String _isolatedProcessIdentity = 'isolated';

  static Duration renewalIntervalFor(Duration ttl) {
    final third = Duration(microseconds: ttl.inMicroseconds ~/ 3);
    if (ttl >= const Duration(seconds: 3)) {
      return third < const Duration(seconds: 1)
          ? const Duration(seconds: 1)
          : third;
    }
    return third < const Duration(milliseconds: 10)
        ? const Duration(milliseconds: 10)
        : third;
  }

  final CockpitLockedJsonStore<Map<String, CockpitCoordinatorLease>> _store;
  final CockpitProcessIdentityProbe _processIdentityProbe;
  final CockpitMonotonicClock _clock;
  final CockpitIdGenerator _idGenerator;
  final int _currentPid;
  final Duration _initialPollInterval;
  final Duration _maxPollInterval;
  String? _cachedProcessIdentity;

  String get path => _store.path;

  Future<List<CockpitCoordinatorLease>> listLeases() async {
    final now = _clock.utcNow;
    return _store.readOnly((state) {
      final active =
          state.values
              .where((lease) => !lease.isExpiredAt(now))
              .toList(growable: false)
            ..sort(
              (left, right) => left.resourceKey.compareTo(right.resourceKey),
            );
      return List<CockpitCoordinatorLease>.unmodifiable(active);
    });
  }

  Future<CockpitCoordinatorLease?> inspectResource(String resourceKey) async {
    _validateBoundedToken(resourceKey, 'resourceKey', maxLength: 512);
    final now = _clock.utcNow;
    return _store.readOnly((state) {
      final lease = state[resourceKey];
      if (lease == null || lease.isExpiredAt(now)) return null;
      return lease;
    });
  }

  Future<CockpitCoordinatorLeaseHandle> acquire({
    required String resourceKey,
    required String workspacePath,
    required String sessionLabel,
    Duration ttl = defaultLeaseTtl,
    bool wait = false,
    Duration waitTimeout = defaultWaitTimeout,
    bool isolated = false,
    Future<void>? cancellation,
    CockpitStaleLeaseCleanup? onReclaim,
  }) async {
    _validateBoundedToken(resourceKey, 'resourceKey', maxLength: 512);
    if (workspacePath.trim().isEmpty) {
      throw ArgumentError.value(
        workspacePath,
        'workspacePath',
        'Must not be empty.',
      );
    }
    _validateBoundedToken(sessionLabel, 'sessionLabel', maxLength: 128);
    if (ttl <= Duration.zero) {
      throw ArgumentError.value(ttl, 'ttl', 'Must be positive.');
    }
    if (waitTimeout.isNegative) {
      throw ArgumentError.value(
        waitTimeout,
        'waitTimeout',
        'Must not be negative.',
      );
    }

    var cancelled = false;
    final cancelCompleter = !isolated && cancellation != null
        ? Completer<bool>()
        : null;
    if (!isolated) {
      cancellation?.then<void>(
        (_) {
          cancelled = true;
          if (cancelCompleter != null && !cancelCompleter.isCompleted) {
            cancelCompleter.complete(true);
          }
        },
        onError: (Object _) {
          cancelled = true;
          if (cancelCompleter != null && !cancelCompleter.isCompleted) {
            cancelCompleter.complete(true);
          }
        },
      );
    }

    final canonicalWorkspace = await _canonicalizeWorkspacePath(workspacePath);
    if (isolated) {
      final now = _clock.utcNow;
      return CockpitCoordinatorLeaseHandle._(
        coordinator: this,
        lease: CockpitCoordinatorLease(
          leaseId: _idGenerator.next(CockpitIdKind.lease),
          resourceKey: resourceKey,
          ownerPid: _currentPid,
          ownerProcessIdentity: _isolatedProcessIdentity,
          workspacePath: canonicalWorkspace,
          sessionLabel: sessionLabel,
          acquiredAtUtc: now,
          expiresAtUtc: now.add(ttl),
          heartbeatAtUtc: now,
        ),
        defaultTtl: ttl,
        isolated: true,
      );
    }

    final ownerIdentity = await _resolveCurrentProcessIdentity();
    final startedAt = _clock.elapsed;
    final deadline = wait && waitTimeout > Duration.zero
        ? CockpitMonotonicDeadline.after(_clock, waitTimeout)
        : null;

    CockpitCoordinatorLease? confirmedDead;
    CockpitCoordinatorLease? contendedLease;
    var pollInterval = _initialPollInterval;

    while (true) {
      final existing =
          contendedLease ??
          await _store.readOnly((state) => state[resourceKey]);
      contendedLease = null;
      if (cancelled) {
        throw CockpitHostCoordinatorCancelledException(resourceKey);
      }

      if (existing != null && !existing.isExpiredAt(_clock.utcNow)) {
        final alreadyConfirmedDead =
            confirmedDead != null &&
            _sameLeaseIdentity(existing, confirmedDead);
        if (!alreadyConfirmedDead) {
          final alive = await _isHolderAlive(existing);
          if (cancelled) {
            throw CockpitHostCoordinatorCancelledException(resourceKey);
          }
          if (!alive) {
            confirmedDead = existing;
          } else {
            if (!wait || deadline == null || deadline.isExpired) {
              throw CockpitHostResourceBusyException(
                resourceKey: resourceKey,
                ownerWorkspacePath: existing.workspacePath,
                ownerPid: existing.ownerPid,
                sessionLabel: existing.sessionLabel,
                expiresAtUtc: existing.expiresAtUtc,
                leaseId: existing.leaseId,
                waited: wait ? _clock.elapsed - startedAt : null,
              );
            }
            final step = deadline.clamp(pollInterval);
            final wasCancelled = await _awaitPollDelay(step, cancelCompleter);
            if (wasCancelled || cancelled) {
              throw CockpitHostCoordinatorCancelledException(resourceKey);
            }
            final doubled = pollInterval * 2;
            pollInterval = doubled > _maxPollInterval
                ? _maxPollInterval
                : doubled;
            continue;
          }
        }
      }

      final attempt = await _store.transact<_AcquireAttempt>((state) {
        if (cancelled) {
          return CockpitLockedJsonUpdate.readOnly(
            state,
            const _AcquireCancelled(),
          );
        }
        final now = _clock.utcNow;
        final current = state[resourceKey];
        final canClaim =
            current == null ||
            current.isExpiredAt(now) ||
            (confirmedDead != null &&
                _sameLeaseIdentity(current, confirmedDead));
        if (!canClaim) {
          return CockpitLockedJsonUpdate.readOnly(
            state,
            _AcquireContended(current),
          );
        }
        final newLease = CockpitCoordinatorLease(
          leaseId: _idGenerator.next(CockpitIdKind.lease),
          resourceKey: resourceKey,
          ownerPid: _currentPid,
          ownerProcessIdentity: ownerIdentity,
          workspacePath: canonicalWorkspace,
          sessionLabel: sessionLabel,
          acquiredAtUtc: now,
          expiresAtUtc: now.add(ttl),
          heartbeatAtUtc: now,
        );
        final next = Map<String, CockpitCoordinatorLease>.of(state)
          ..[resourceKey] = newLease;
        return CockpitLockedJsonUpdate.write(
          next,
          _AcquireGranted(lease: newLease, reclaimed: current),
        );
      });

      switch (attempt) {
        case _AcquireCancelled():
          throw CockpitHostCoordinatorCancelledException(resourceKey);
        case _AcquireContended(:final existing):
          confirmedDead = null;
          contendedLease = existing;
          continue;
        case _AcquireGranted(:final lease, :final reclaimed):
          final handle = CockpitCoordinatorLeaseHandle._(
            coordinator: this,
            lease: lease,
            defaultTtl: ttl,
            isolated: false,
          );
          if (reclaimed != null && onReclaim != null) {
            try {
              await onReclaim(reclaimed);
            } catch (_) {
              await handle.release();
              rethrow;
            }
          }
          return handle;
      }
    }
  }

  Future<T> withLease<T>({
    required String resourceKey,
    required String workspacePath,
    required String sessionLabel,
    required FutureOr<T> Function(CockpitCoordinatorLeaseHandle handle) action,
    Duration ttl = defaultLeaseTtl,
    bool wait = false,
    Duration waitTimeout = defaultWaitTimeout,
    bool isolated = false,
    Future<void>? cancellation,
    CockpitStaleLeaseCleanup? onReclaim,
  }) async {
    final handle = await acquire(
      resourceKey: resourceKey,
      workspacePath: workspacePath,
      sessionLabel: sessionLabel,
      ttl: ttl,
      wait: wait,
      waitTimeout: waitTimeout,
      isolated: isolated,
      cancellation: cancellation,
      onReclaim: onReclaim,
    );
    Timer? renewTimer;
    Future<void>? inFlightRenew;
    var cancelled = false;
    if (!isolated) {
      renewTimer = Timer.periodic(renewalIntervalFor(ttl), (_) {
        if (cancelled || handle.isReleased || inFlightRenew != null) return;
        inFlightRenew = handle
            .renew(ttl: ttl)
            .then<void>(
              (_) {},
              onError: (Object error) {
                if (error is StateError) {
                  cancelled = true;
                  renewTimer?.cancel();
                }
              },
            )
            .whenComplete(() => inFlightRenew = null);
      });
    }
    try {
      return await action(handle);
    } finally {
      cancelled = true;
      renewTimer?.cancel();
      if (inFlightRenew != null) {
        await inFlightRenew;
      }
      await handle.release();
    }
  }

  CockpitCoordinatorLease _renewInMemory(
    CockpitCoordinatorLease lease,
    Duration ttl,
  ) {
    final now = _clock.utcNow;
    return CockpitCoordinatorLease(
      leaseId: lease.leaseId,
      resourceKey: lease.resourceKey,
      ownerPid: lease.ownerPid,
      ownerProcessIdentity: lease.ownerProcessIdentity,
      workspacePath: lease.workspacePath,
      sessionLabel: lease.sessionLabel,
      acquiredAtUtc: lease.acquiredAtUtc,
      expiresAtUtc: now.add(ttl),
      heartbeatAtUtc: now,
    );
  }

  Future<CockpitCoordinatorLease> _renewStored(
    CockpitCoordinatorLease lease,
    Duration ttl,
  ) => _store.transact<CockpitCoordinatorLease>((state) {
    final current = state[lease.resourceKey];
    if (current == null || current.leaseId != lease.leaseId) {
      throw StateError(
        'Lease "${lease.leaseId}" for "${lease.resourceKey}" is no longer held.',
      );
    }
    final now = _clock.utcNow;
    final updated = CockpitCoordinatorLease(
      leaseId: current.leaseId,
      resourceKey: current.resourceKey,
      ownerPid: current.ownerPid,
      ownerProcessIdentity: current.ownerProcessIdentity,
      workspacePath: current.workspacePath,
      sessionLabel: current.sessionLabel,
      acquiredAtUtc: current.acquiredAtUtc,
      expiresAtUtc: now.add(ttl),
      heartbeatAtUtc: now,
    );
    final next = Map<String, CockpitCoordinatorLease>.of(state)
      ..[current.resourceKey] = updated;
    return CockpitLockedJsonUpdate.write(next, updated);
  });

  Future<void> _releaseStored(CockpitCoordinatorLease lease) =>
      _store.transact<void>((state) {
        final current = state[lease.resourceKey];
        if (current == null || current.leaseId != lease.leaseId) {
          return CockpitLockedJsonUpdate.readOnly(state, null);
        }
        final next = Map<String, CockpitCoordinatorLease>.of(state)
          ..remove(lease.resourceKey);
        return CockpitLockedJsonUpdate.write(next, null);
      });

  Future<String> _resolveCurrentProcessIdentity() async {
    final cached = _cachedProcessIdentity;
    if (cached != null) return cached;
    final identity = await _processIdentityProbe.readStartIdentity(_currentPid);
    if (identity == null || identity.trim().isEmpty) {
      throw StateError(
        'Unable to determine process start identity for PID $_currentPid.',
      );
    }
    _cachedProcessIdentity = identity;
    return identity;
  }

  Future<bool> _isHolderAlive(CockpitCoordinatorLease lease) async {
    final observed = await _processIdentityProbe.readStartIdentity(
      lease.ownerPid,
    );
    return observed != null && observed == lease.ownerProcessIdentity;
  }

  Future<bool> _awaitPollDelay(
    Duration delay,
    Completer<bool>? cancelCompleter,
  ) {
    if (cancelCompleter == null) {
      return _clock.delay(delay).then<bool>((_) => false);
    }
    if (cancelCompleter.isCompleted) return cancelCompleter.future;
    final completer = Completer<bool>.sync();
    final timer = _clock.schedule(delay, () {
      scheduleMicrotask(() {
        if (!completer.isCompleted) completer.complete(false);
      });
    });
    cancelCompleter.future.then<void>((cancelled) {
      timer.cancel();
      if (!completer.isCompleted) completer.complete(cancelled);
    });
    return completer.future;
  }
}

CockpitLockedJsonStore<Map<String, CockpitCoordinatorLease>> _createStore({
  required File file,
  CockpitPermissionHardener? permissionHardener,
  CockpitDirectorySyncer? directorySyncer,
}) {
  final platform = CockpitHomeResolver.system().platform;
  final effectiveHardener =
      permissionHardener ??
      (platform == CockpitHostPlatform.windows
          ? const CockpitWindowsAclPermissionHardener()
          : const CockpitPosixPermissionHardener());
  final effectiveSyncer =
      directorySyncer ?? CockpitSystemDirectorySyncer(platform);
  return CockpitLockedJsonStore<Map<String, CockpitCoordinatorLease>>(
    path: p.normalize(p.absolute(file.path)),
    codec: const _CoordinatorLeasesCodec(),
    createInitial: () => <String, CockpitCoordinatorLease>{},
    permissionHardener: effectiveHardener,
    directorySyncer: effectiveSyncer,
  );
}

final class _CoordinatorLeasesCodec
    implements CockpitJsonCodec<Map<String, CockpitCoordinatorLease>> {
  const _CoordinatorLeasesCodec();

  @override
  Map<String, CockpitCoordinatorLease> decode(Object? json) {
    if (json is! Map<Object?, Object?> ||
        json.keys.any((key) => key is! String)) {
      throw const FormatException(
        'Coordinator leases document must be an object.',
      );
    }
    final document = json.cast<String, Object?>();
    if (document.length != 2 ||
        document['schemaVersion'] != CockpitHostCoordinator.schemaVersion ||
        document['leases'] is! Map<Object?, Object?>) {
      throw const FormatException('Coordinator leases document is invalid.');
    }
    final rawLeases = document['leases']! as Map<Object?, Object?>;
    final leases = <String, CockpitCoordinatorLease>{};
    for (final entry in rawLeases.entries) {
      final key = entry.key;
      if (key is! String) {
        throw const FormatException('Coordinator lease key must be a string.');
      }
      final lease = CockpitCoordinatorLease.fromJson(entry.value);
      if (lease.resourceKey != key) {
        throw FormatException(
          'Coordinator lease key "$key" does not match "${lease.resourceKey}".',
        );
      }
      leases[key] = lease;
    }
    return leases;
  }

  @override
  Object? encode(Map<String, CockpitCoordinatorLease> value) =>
      <String, Object?>{
        'schemaVersion': CockpitHostCoordinator.schemaVersion,
        'leases': <String, Object?>{
          for (final entry in value.entries) entry.key: entry.value.toJson(),
        },
      };
}

sealed class _AcquireAttempt {
  const _AcquireAttempt();
}

final class _AcquireGranted extends _AcquireAttempt {
  const _AcquireGranted({required this.lease, required this.reclaimed});

  final CockpitCoordinatorLease lease;
  final CockpitCoordinatorLease? reclaimed;
}

final class _AcquireContended extends _AcquireAttempt {
  const _AcquireContended(this.existing);

  final CockpitCoordinatorLease existing;
}

final class _AcquireCancelled extends _AcquireAttempt {
  const _AcquireCancelled();
}

bool _sameLeaseIdentity(
  CockpitCoordinatorLease left,
  CockpitCoordinatorLease right,
) =>
    left.leaseId == right.leaseId &&
    left.ownerPid == right.ownerPid &&
    left.ownerProcessIdentity == right.ownerProcessIdentity;

Future<String> _canonicalizeWorkspacePath(String workspacePath) async {
  final normalized = p.normalize(p.absolute(workspacePath));
  try {
    return p.normalize(await Directory(normalized).resolveSymbolicLinks());
  } on PathNotFoundException {
    return normalized;
  }
}

void _validateBoundedToken(
  String value,
  String name, {
  required int maxLength,
}) {
  if (value.isEmpty || value.trim() != value || value.length > maxLength) {
    throw ArgumentError.value(
      value,
      name,
      'Must be non-empty, trimmed, and at most $maxLength characters.',
    );
  }
}
