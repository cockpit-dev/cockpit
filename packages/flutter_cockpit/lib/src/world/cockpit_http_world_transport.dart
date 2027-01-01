import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import 'cockpit_http_world_router.dart';
import 'cockpit_world_asset_store.dart';
import 'cockpit_world_transport.dart';

/// Transport driving L1 HTTP interception, deferred matching, `patch`, `sse`,
/// binary assets, and `unmatchedPolicy` enforcement.
final class CockpitHttpWorldTransport implements CockpitWorldTransport {
  CockpitWorld? _world;
  CockpitHttpWorldRouter? _router;
  CockpitWorldAssetStore? _assets;
  int _unmatchedCount = 0;
  int _generation = 0;
  bool _disposed = false;
  final Set<void Function(String reason)> _activeCancels =
      <void Function(String reason)>{};

  @override
  String get id => 'http';

  /// Current world generation, incremented on every [apply] and [dispose].
  int get generation => _generation;

  /// Number of active request cancellation callbacks currently retained.
  @visibleForTesting
  int get activeCancelCount => _activeCancels.length;

  /// Active world installed on this transport, or null when cleared.
  CockpitWorld? get activeWorld => _world;

  /// Active HTTP router, or null when no world is installed.
  CockpitHttpWorldRouter? get router => _router;

  /// Asset store bound to the current world.
  CockpitWorldAssetStore? get assets => _assets;

  /// Policy for unmatched requests when a world is active.
  CockpitWorldUnmatchedPolicy get unmatchedPolicy =>
      _world?.unmatchedPolicy ?? CockpitWorldUnmatchedPolicy.passthrough;

  /// Registers [onCancel] for the current world generation so hot-swap, clear,
  /// and dispose cancel delayed requests, in-flight patches, and open SSE
  /// streams immediately.
  ///
  /// Returns an unregister callback. If this transport is already disposed or
  /// [expectedGeneration] does not match [generation], [onCancel] is invoked
  /// immediately and is not retained.
  void Function() registerActiveCancel(
    void Function(String reason) onCancel, {
    int? expectedGeneration,
  }) {
    if (_disposed ||
        (expectedGeneration != null && expectedGeneration != _generation)) {
      onCancel(
        _disposed
            ? 'World transport disposed'
            : 'World switched before request registered',
      );
      return () {};
    }
    _activeCancels.add(onCancel);
    return () => _activeCancels.remove(onCancel);
  }

  /// Installs [world] synchronously before returning so callers immediately
  /// issuing HTTP requests observe the updated rules without a microtask gap.
  @override
  Future<void> apply(CockpitWorld? world, CockpitWorldAssetStore assets) {
    final reason = world == null
        ? 'World cleared'
        : 'World switched to "${world.world}"';
    _generation += 1;
    _world = world;
    _assets = assets;
    _unmatchedCount = 0;
    _router = world == null
        ? null
        : CockpitHttpWorldRouter(
            worldName: world.world,
            unmatchedPolicy: world.unmatchedPolicy,
            rules: world.http,
          );
    _cancelActive(reason);
    return Future<void>.value();
  }

  /// Evaluates `(method, host, port, path, query)` at `openUrl()`.
  ///
  /// Returns null when no world is active.
  CockpitHttpRouteDecision? evaluateHead(String method, Uri uri) =>
      _router?.evaluateHead(method, uri);

  /// Records a request blocked by `unmatchedPolicy: fail`.
  void recordUnmatchedFail() {
    _unmatchedCount += 1;
  }

  @override
  int get unmatchedCount => _unmatchedCount;

  @override
  List<CockpitWorldRuleState> get ruleStates =>
      _router?.ruleStates ?? const <CockpitWorldRuleState>[];

  /// Lightweight world state snapshot for [CockpitNetworkSnapshot.world].
  CockpitWorldState get worldState {
    final active = _world;
    if (active == null) {
      return CockpitWorldState.inactive;
    }
    return CockpitWorldState(
      active: true,
      world: active.world,
      unmatchedPolicy: active.unmatchedPolicy,
      transports: const <String>{'http'},
      rules: ruleStates,
      unmatchedCount: _unmatchedCount,
    );
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _generation += 1;
    _world = null;
    _router = null;
    _assets = null;
    _unmatchedCount = 0;
    _cancelActive('World transport disposed');
  }

  void _cancelActive(String reason) {
    if (_activeCancels.isEmpty) {
      return;
    }
    final cancels = _activeCancels.toList(growable: false);
    _activeCancels.clear();
    for (final cancel in cancels) {
      cancel(reason);
    }
  }
}
