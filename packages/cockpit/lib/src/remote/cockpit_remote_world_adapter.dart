import 'dart:async';

import 'package:cockpit_protocol/cockpit_protocol.dart';

import '../adapters/cockpit_active_operation_aborter.dart';
import '../adapters/cockpit_world_adapter.dart';
import '../foundation/cockpit_world_document.dart';
import '../foundation/cockpit_workspace_file_sandbox.dart';
import 'cockpit_remote_session_client.dart';

/// Applies and observes deterministic worlds over the flutter_cockpit bridge.
///
/// All case-run mutations are sent with `persist: false` so they cannot leak
/// across hot restarts or outlive the run.
final class CockpitRemoteWorldAdapter
    implements CockpitWorldAdapter, CockpitActiveOperationAborter {
  CockpitRemoteWorldAdapter({
    required CockpitRemoteSessionClient client,
    required Future<CockpitWorld?> Function() declaredWorld,
    CockpitWorkspaceFileSandbox? sandbox,
    CockpitWorkspaceFileSandbox? fallbackSandbox,
  }) : _client = client,
       _declaredWorld = declaredWorld,
       _sandbox = sandbox,
       _fallbackSandbox = fallbackSandbox;

  final CockpitRemoteSessionClient _client;
  final Future<CockpitWorld?> Function() _declaredWorld;
  final CockpitWorkspaceFileSandbox? _sandbox;
  final CockpitWorkspaceFileSandbox? _fallbackSandbox;
  final Set<Completer<void>> _activeCancellations = <Completer<void>>{};

  @override
  Future<CockpitWorldResult> apply(
    CockpitWorld world, {
    List<CockpitWorldAssetUpload> assets = const <CockpitWorldAssetUpload>[],
    required Duration timeout,
  }) => _cancellable((cancellation) async {
    final stopwatch = Stopwatch()..start();
    Duration remaining() {
      final left = timeout - stopwatch.elapsed;
      if (left <= Duration.zero) {
        throw TimeoutException('World apply timed out before completion.');
      }
      return left;
    }

    for (final asset in assets) {
      await _client.uploadWorldAsset(
        sha256: asset.sha256,
        bytes: asset.file.openRead(),
        contentLength: asset.byteLength,
        contentType: asset.contentType,
        requestTimeout: remaining(),
        cancellation: cancellation,
      );
    }
    return _client.applyWorld(
      world,
      requestTimeout: remaining(),
      persist: false,
      cancellation: cancellation,
    );
  });

  @override
  Future<CockpitWorldResult> clear({required Duration timeout}) => _cancellable(
    (cancellation) => _client.clearWorld(
      requestTimeout: timeout,
      persist: false,
      cancellation: cancellation,
    ),
  );

  @override
  Future<CockpitWorldResult> restore({required Duration timeout}) async {
    final declared = await _declaredWorld();
    if (declared == null) {
      return clear(timeout: timeout);
    }
    final sandbox = _sandbox;
    if (sandbox != null && declared.http.any((r) => r.bodyFile != null)) {
      final resolved = await cockpitResolveWorldAssets(
        declared,
        sandbox: sandbox,
        fallbackSandbox: _fallbackSandbox,
      );
      return apply(resolved.world, assets: resolved.assets, timeout: timeout);
    }
    return apply(declared, timeout: timeout);
  }

  @override
  Future<CockpitWorldState> readStatus({required Duration timeout}) =>
      _cancellable(
        (cancellation) => _client.readWorldStatus(
          requestTimeout: timeout,
          cancellation: cancellation,
        ),
      );

  @override
  Future<void> abortActiveOperation() async {
    for (final cancellation in _activeCancellations.toList(growable: false)) {
      if (!cancellation.isCompleted) {
        cancellation.complete();
      }
    }
  }

  Future<T> _cancellable<T>(
    Future<T> Function(Future<void> cancellation) operation,
  ) async {
    final cancellation = Completer<void>();
    _activeCancellations.add(cancellation);
    try {
      return await operation(cancellation.future);
    } finally {
      _activeCancellations.remove(cancellation);
    }
  }
}
