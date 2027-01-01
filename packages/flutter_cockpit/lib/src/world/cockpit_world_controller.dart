import 'dart:async';

import 'package:cockpit_protocol/cockpit_protocol.dart';

import 'cockpit_world_asset_store.dart';
import 'cockpit_world_restart_record.dart';
import 'cockpit_world_transport.dart';

/// Structured error raised when a world declares layers that have no registered
/// [CockpitWorldTransport].
final class CockpitUnsupportedWorldTransportException implements Exception {
  const CockpitUnsupportedWorldTransportException({
    required this.unsupportedTransports,
    required this.supportedTransports,
  });

  final Set<String> unsupportedTransports;
  final Set<String> supportedTransports;

  String get message =>
      'Unsupported world transport layer(s): '
      '${(unsupportedTransports.toList()..sort()).join(', ')}. '
      'Supported: '
      '${supportedTransports.isEmpty ? 'none' : (supportedTransports.toList()..sort()).join(', ')}.';

  @override
  String toString() => 'CockpitUnsupportedWorldTransportException: $message';
}

/// Coordinates registered [CockpitWorldTransport] layers, asset lifecycle, and
/// isolated hot-restart persistence for one running application.
final class CockpitWorldController {
  CockpitWorldController({
    required List<CockpitWorldTransport> transports,
    CockpitWorldAssetStore? assets,
    CockpitWorldRestartRecord? restartRecord,
    List<String> Function()? unappliedEnvironmentFieldsProvider,
  }) : _transports = List<CockpitWorldTransport>.of(transports),
       _transportsById = _indexTransports(transports),
       _assets = assets ?? CockpitWorldAssetStore(),
       _restartRecord = restartRecord,
       _unappliedEnvironmentFieldsProvider = unappliedEnvironmentFieldsProvider;

  static const String _disposedMessage =
      'CockpitWorldController has been disposed.';

  final List<CockpitWorldTransport> _transports;
  final Map<String, CockpitWorldTransport> _transportsById;
  CockpitWorldAssetStore _assets;
  CockpitWorldRestartRecord? _restartRecord;
  final List<String> Function()? _unappliedEnvironmentFieldsProvider;
  CockpitWorld? _activeWorld;
  CockpitWorld? _recordedWorld;
  DateTime? _appliedAt;
  Future<void>? _operationChain;
  bool _disposed = false;
  Future<void>? _disposeFuture;

  /// Currently active world, or null when every transport is cleared.
  CockpitWorld? get activeWorld => _activeWorld;

  /// Transport layer IDs supported by this controller.
  Set<String> get supportedTransports =>
      Set<String>.unmodifiable(_transportsById.keys);

  /// Binary asset store backing `bodyFile` / `assetSha256` HTTP rules.
  CockpitWorldAssetStore get assets => _assets;

  /// Snapshot of the active world and rule counters across all transports.
  CockpitWorldState get state {
    final active = _activeWorld;
    final rules = <CockpitWorldRuleState>[
      for (final transport in _transports) ...transport.ruleStates,
    ];
    final unmatched = _transports.fold<int>(
      0,
      (total, transport) => total + transport.unmatchedCount,
    );
    if (active == null) {
      return CockpitWorldState(
        active: false,
        transports: supportedTransports,
        rules: List<CockpitWorldRuleState>.unmodifiable(rules),
        unmatchedCount: unmatched,
      );
    }
    final unappliedEnvironmentFields = List<String>.unmodifiable(
      _unappliedEnvironmentFieldsProvider?.call() ?? const <String>[],
    );
    return CockpitWorldState(
      active: true,
      world: active.world,
      unmatchedPolicy: active.unmatchedPolicy,
      appliedAt: _appliedAt,
      transports: supportedTransports,
      rules: List<CockpitWorldRuleState>.unmodifiable(rules),
      unmatchedCount: unmatched,
      unappliedEnvironmentFields: unappliedEnvironmentFields,
    );
  }

  /// Dynamically registers a [CockpitWorldTransport] (for example from a
  /// [CockpitAppExtension]) so `world.extensions.<id>` and capability reports
  /// reflect it immediately.
  void registerTransport(CockpitWorldTransport transport) {
    _throwIfDisposed();
    final existing = _transportsById[transport.id];
    if (identical(existing, transport)) {
      return;
    }
    if (existing != null) {
      throw ArgumentError.value(
        transport.id,
        'transport',
        'Duplicate world transport id "${transport.id}".',
      );
    }
    _transports.add(transport);
    _transportsById[transport.id] = transport;
  }

  /// Dynamically unregisters the transport with [id] and clears it if active.
  Future<void> unregisterTransport(String id) {
    if (_disposed) {
      return Future<void>.error(StateError(_disposedMessage));
    }
    final removed = _transportsById.remove(id);
    if (removed == null) {
      return Future<void>.value();
    }
    _transports.remove(removed);
    return _serialize(() => removed.apply(null, _assets));
  }

  /// Replaces any registered transport sharing [transport.id] (or registers
  /// it if none exists), clearing the previous instance and applying the
  /// active world to the replacement in the serialized operation queue.
  Future<void> replaceTransport(CockpitWorldTransport transport) {
    if (_disposed) {
      return Future<void>.error(StateError(_disposedMessage));
    }
    final previous = _transportsById[transport.id];
    if (identical(previous, transport)) {
      return Future<void>.value();
    }
    if (previous != null) {
      _transports.remove(previous);
    }
    _transports.add(transport);
    _transportsById[transport.id] = transport;
    return _serialize(() async {
      if (previous != null) {
        await previous.apply(null, _assets);
      }
      final active = _activeWorld;
      if (active != null &&
          identical(_transportsById[transport.id], transport)) {
        await transport.apply(active, _assets);
      }
    });
  }

  /// Restores the world this launch should run with.
  ///
  /// A persisted restart record (including an explicit clear written as null)
  /// always outranks [launchWorld]. Passing `launchWorld: null` when no record
  /// exists explicitly clears any currently active world.
  Future<void> restore({CockpitWorld? launchWorld}) {
    if (_disposed) {
      return Future<void>.error(StateError(_disposedMessage));
    }
    return _serialize(() => _restoreUnlocked(launchWorld: launchWorld));
  }

  Future<void> _restoreUnlocked({CockpitWorld? launchWorld}) async {
    final record = _restartRecord;
    _recordedWorld = record?.exists == true ? record!.world : null;
    final target = record?.exists == true ? record!.world : launchWorld;
    if (target == null) {
      await _install(null);
      await _assets.retainOnly(_referencedAssets(null, _recordedWorld));
      return;
    }
    _validateSupported(target);
    _validateAssetsPresent(target);
    await _install(target);
    await _assets.retainOnly(_referencedAssets(target, _recordedWorld));
  }

  /// Attaches [record] (and optionally migrates [assets] to [record.assetsDirectory])
  /// and restores state from it.
  Future<void> attachRestartRecord(
    CockpitWorldRestartRecord? record, {
    CockpitWorld? launchWorld,
    CockpitWorldAssetStore? assets,
  }) {
    if (_disposed) {
      return Future<void>.error(StateError(_disposedMessage));
    }
    return _serialize(() async {
      if (assets != null) {
        _assets = assets;
      } else if (record != null) {
        await _assets.attachDirectory(record.assetsDirectory);
      }
      _restartRecord = record;
      await _restoreUnlocked(launchWorld: launchWorld);
    });
  }

  /// Validates and activates [world] atomically across all transports.
  ///
  /// Throws [CockpitUnsupportedWorldTransportException] if any non-empty
  /// layer in [world] has no registered transport, and
  /// [CockpitWorldAssetException] if any referenced `assetSha256` is missing.
  Future<CockpitWorldResult> apply(CockpitWorld world, {bool persist = true}) {
    if (_disposed) {
      return Future<CockpitWorldResult>.error(StateError(_disposedMessage));
    }
    return _serialize(() async {
      _validateSupported(world);
      _validateAssetsPresent(world);

      final previousWorld = _activeWorld;
      final previousAppliedAt = _appliedAt;
      final previousRecorded = _recordedWorld;

      if (persist) {
        // Persist first so a write failure leaves the active world unchanged.
        _restartRecord?.write(world);
        if (_restartRecord != null) {
          _recordedWorld = world;
        }
      }

      try {
        await _install(world);
      } on Object {
        if (persist) {
          try {
            _restartRecord?.write(previousRecorded);
            _recordedWorld = previousRecorded;
          } on Object {
            // Preserve the original transport failure.
          }
        }
        try {
          await _install(previousWorld, appliedAtOverride: previousAppliedAt);
        } on Object {
          // Best-effort rollback only.
        }
        rethrow;
      }

      await _assets.retainOnly(_referencedAssets(world, _recordedWorld));
      return CockpitWorldResult(changed: true, state: state);
    });
  }

  /// Clears every registered transport and garbage-collects unreferenced assets.
  Future<CockpitWorldResult> clear({bool persist = true}) {
    if (_disposed) {
      return Future<CockpitWorldResult>.error(StateError(_disposedMessage));
    }
    return _serialize(() async {
      if (persist) {
        _restartRecord?.write(null);
        if (_restartRecord != null) {
          _recordedWorld = null;
        }
      }
      final wasActive = _activeWorld != null;
      await _install(null);
      await _assets.retainOnly(_referencedAssets(null, _recordedWorld));
      return CockpitWorldResult(changed: wasActive, state: state);
    });
  }

  /// Disposes every registered transport after in-flight operations complete.
  ///
  /// Every transport is disposed even if one throws; the first error is
  /// rethrown after all transports finish disposing.
  Future<void> dispose() {
    if (_disposed) {
      return _disposeFuture ?? Future<void>.value();
    }
    _disposed = true;
    final disposeFuture = _serialize(() async {
      _activeWorld = null;
      _appliedAt = null;
      Object? firstError;
      StackTrace? firstStackTrace;
      for (final transport in List<CockpitWorldTransport>.of(_transports)) {
        try {
          await transport.dispose();
        } on Object catch (error, stackTrace) {
          firstError ??= error;
          firstStackTrace ??= stackTrace;
        }
      }
      if (firstError != null) {
        Error.throwWithStackTrace(firstError, firstStackTrace!);
      }
    });
    _disposeFuture = disposeFuture;
    return disposeFuture;
  }

  void _throwIfDisposed() {
    if (_disposed) {
      throw StateError(_disposedMessage);
    }
  }

  /// Whether every non-empty layer in [world] has a registered transport.
  bool supports(CockpitWorld world) => _unsupportedTransports(world).isEmpty;

  void _validateSupported(CockpitWorld world) {
    final unsupported = _unsupportedTransports(world);
    if (unsupported.isNotEmpty) {
      throw CockpitUnsupportedWorldTransportException(
        unsupportedTransports: unsupported,
        supportedTransports: supportedTransports,
      );
    }
  }

  Set<String> _unsupportedTransports(CockpitWorld world) {
    final required = <String>{
      if (world.http.isNotEmpty) 'http',
      if (world.ws.isNotEmpty) 'ws',
      if (world.channel.isNotEmpty) 'channel',
      if (world.environment != null && !world.environment!.isEmpty)
        'environment',
      if (world.fixtures.isNotEmpty) 'fixtures',
      ...world.extensions.keys,
    };
    return required.difference(_transportsById.keys.toSet());
  }

  void _validateAssetsPresent(CockpitWorld world) {
    for (final rule in world.http) {
      final sha256 = rule.assetSha256;
      if (rule.bodyFile != null && sha256 == null) {
        throw CockpitWorldAssetException(
          code: 'assetMissing',
          message:
              'HTTP rule "${rule.id}" declares bodyFile "${rule.bodyFile}" '
              'without assetSha256.',
        );
      }
      if (sha256 != null && !_assets.contains(sha256)) {
        throw CockpitWorldAssetException(
          code: 'assetMissing',
          message: 'HTTP rule "${rule.id}" references missing asset "$sha256".',
        );
      }
    }
  }

  Future<void> _install(
    CockpitWorld? world, {
    DateTime? appliedAtOverride,
  }) async {
    for (final transport in List<CockpitWorldTransport>.of(_transports)) {
      await transport.apply(world, _assets);
    }
    _activeWorld = world;
    _appliedAt = world == null
        ? null
        : (appliedAtOverride ?? DateTime.now().toUtc());
  }

  Future<T> _serialize<T>(Future<T> Function() action) {
    final previous = _operationChain;
    final completer = Completer<void>();
    final nextChain = completer.future;
    _operationChain = nextChain;

    // Run synchronously when idle so binding construction restores in-memory
    // routers before returning to callers that make requests immediately.
    if (previous == null) {
      late final Future<T> result;
      try {
        result = action();
      } on Object {
        if (identical(_operationChain, nextChain)) {
          _operationChain = null;
        }
        completer.complete();
        rethrow;
      }
      return result.whenComplete(() {
        if (identical(_operationChain, nextChain)) {
          _operationChain = null;
        }
        completer.complete();
      });
    }

    return previous
        .catchError((Object _, StackTrace _) {})
        .then((_) => action())
        .whenComplete(() {
          if (identical(_operationChain, nextChain)) {
            _operationChain = null;
          }
          completer.complete();
        });
  }

  static Map<String, CockpitWorldTransport> _indexTransports(
    List<CockpitWorldTransport> transports,
  ) {
    final indexed = <String, CockpitWorldTransport>{};
    for (final transport in transports) {
      if (indexed.containsKey(transport.id)) {
        throw ArgumentError.value(
          transport.id,
          'transports',
          'Duplicate world transport id "${transport.id}".',
        );
      }
      indexed[transport.id] = transport;
    }
    return indexed;
  }

  static Set<String> _referencedAssets(
    CockpitWorld? active,
    CockpitWorld? recorded,
  ) {
    final retained = <String>{};
    void collect(CockpitWorld? world) {
      if (world == null) {
        return;
      }
      for (final rule in world.http) {
        final sha256 = rule.assetSha256;
        if (sha256 != null) {
          retained.add(sha256);
        }
      }
    }

    collect(active);
    collect(recorded);
    return retained;
  }
}
