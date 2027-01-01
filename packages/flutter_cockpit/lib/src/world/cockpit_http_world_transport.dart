import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';

import 'cockpit_http_world_request.dart';
import 'cockpit_http_world_response.dart';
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
  final Set<CockpitHttpWorldRequest> _activeRequests =
      <CockpitHttpWorldRequest>{};
  final Set<CockpitHttpWorldResponse> _activeSseResponses =
      <CockpitHttpWorldResponse>{};

  @override
  String get id => 'http';

  /// Active world installed on this transport, or null when cleared.
  CockpitWorld? get activeWorld => _world;

  /// Active HTTP router, or null when no world is installed.
  CockpitHttpWorldRouter? get router => _router;

  /// Asset store bound to the current world.
  CockpitWorldAssetStore? get assets => _assets;

  /// Policy for unmatched requests when a world is active.
  CockpitWorldUnmatchedPolicy get unmatchedPolicy =>
      _world?.unmatchedPolicy ?? CockpitWorldUnmatchedPolicy.passthrough;

  /// Tracks an active world HTTP request (and any resulting SSE stream) so
  /// hot-swap, clear, and dispose cancel delayed timers, in-flight patches,
  /// and open SSE streams immediately.
  void trackRequest(CockpitHttpWorldRequest request) {
    _activeRequests.add(request);
    request.done.then(
      (response) {
        _activeRequests.remove(request);
        if (response is CockpitHttpWorldResponse && response.isSseStream) {
          _activeSseResponses.add(response);
          response.onStreamClosed = () {
            _activeSseResponses.remove(response);
          };
        }
      },
      onError: (Object _, StackTrace _) {
        _activeRequests.remove(request);
      },
    );
  }

  /// Installs [world] synchronously before returning so callers immediately
  /// issuing HTTP requests observe the updated rules without a microtask gap.
  @override
  Future<void> apply(CockpitWorld? world, CockpitWorldAssetStore assets) {
    final reason = world == null
        ? 'World cleared'
        : 'World switched to "${world.world}"';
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
    _world = null;
    _router = null;
    _assets = null;
    _unmatchedCount = 0;
    _cancelActive('World transport disposed');
  }

  void _cancelActive(String reason) {
    if (_activeRequests.isEmpty && _activeSseResponses.isEmpty) {
      return;
    }
    final requests = _activeRequests.toList(growable: false);
    final responses = _activeSseResponses.toList(growable: false);
    _activeRequests.clear();
    _activeSseResponses.clear();
    for (final request in requests) {
      request.abort(HttpException(reason, uri: request.uri));
    }
    for (final response in responses) {
      response.cancelStream(HttpException(reason));
    }
  }
}
