import 'dart:async';

import 'package:cockpit_protocol/cockpit_protocol.dart';

import '../foundation/cockpit_world_document.dart';
import '../remote/cockpit_app_session_client.dart';
import '../remote/cockpit_remote_session_client.dart';
import 'cockpit_app_handle.dart';
import 'cockpit_interactive_session_lock.dart';

/// Request to upload required assets and apply [world] in an application.
final class CockpitWorldApplyRequest {
  const CockpitWorldApplyRequest({
    required this.app,
    required this.world,
    required this.timeout,
    this.assets = const <CockpitWorldAssetUpload>[],
    this.persist = true,
    this.cancellation,
  });

  final CockpitAppHandle app;
  final CockpitWorld world;
  final List<CockpitWorldAssetUpload> assets;
  final Duration timeout;
  final bool persist;
  final Future<void>? cancellation;
}

/// Request to clear the active deterministic world in an application.
final class CockpitWorldClearRequest {
  const CockpitWorldClearRequest({
    required this.app,
    required this.timeout,
    this.persist = true,
    this.cancellation,
  });

  final CockpitAppHandle app;
  final Duration timeout;
  final bool persist;
  final Future<void>? cancellation;
}

/// Request to read the active deterministic world status from an application.
final class CockpitWorldStatusRequest {
  const CockpitWorldStatusRequest({
    required this.app,
    required this.timeout,
    this.cancellation,
  });

  final CockpitAppHandle app;
  final Duration timeout;
  final Future<void>? cancellation;
}

/// Routes deterministic world control requests through [CockpitAppSessionClient]
/// so `authToken`, per-session locking, and cancellation are always enforced.
final class CockpitWorldService {
  CockpitWorldService({
    CockpitInteractiveSessionLock? sessionLock,
    CockpitAppSessionClient Function(
      CockpitAppHandle app,
      CockpitInteractiveSessionLock sessionLock,
    )?
    clientFactory,
  }) : _sessionLock = sessionLock ?? CockpitInteractiveSessionLock(),
       _clientFactory = clientFactory;

  final CockpitInteractiveSessionLock _sessionLock;
  final CockpitAppSessionClient Function(
    CockpitAppHandle app,
    CockpitInteractiveSessionLock sessionLock,
  )?
  _clientFactory;

  CockpitAppSessionClient _clientFor(CockpitAppHandle app) =>
      _clientFactory?.call(app, _sessionLock) ??
      CockpitAppSessionClient.forApp(app, sessionLock: _sessionLock);

  Future<CockpitWorldResult> apply(CockpitWorldApplyRequest request) async {
    final client = _clientFor(request.app);
    final stopwatch = Stopwatch()..start();
    Duration remaining() {
      final left = request.timeout - stopwatch.elapsed;
      if (left <= Duration.zero) {
        throw TimeoutException('World apply timed out before completion.');
      }
      return left;
    }

    for (final asset in request.assets) {
      await client.uploadWorldAsset(
        sha256: asset.sha256,
        bytes: asset.file.openRead(),
        contentLength: asset.byteLength,
        contentType: asset.contentType,
        requestTimeout: remaining(),
        cancellation: request.cancellation,
      );
    }
    return client.applyWorld(
      request.world,
      requestTimeout: remaining(),
      persist: request.persist,
      cancellation: request.cancellation,
    );
  }

  Future<CockpitWorldResult> clear(CockpitWorldClearRequest request) =>
      _clientFor(request.app).clearWorld(
        requestTimeout: request.timeout,
        persist: request.persist,
        cancellation: request.cancellation,
      );

  Future<CockpitWorldState> status(CockpitWorldStatusRequest request) =>
      _clientFor(request.app).readWorldStatus(
        requestTimeout: request.timeout,
        cancellation: request.cancellation,
      );
}

/// Uploads [assets], applies [world] (persisting for hot restarts), and
/// optionally calls `/bootstrap/release` to exit the cold-start gate.
Future<void> cockpitBootstrapWorld({
  required Uri baseUri,
  required String authToken,
  required CockpitWorld world,
  List<CockpitWorldAssetUpload> assets = const <CockpitWorldAssetUpload>[],
  required Duration timeout,
  bool releaseBootstrap = false,
  CockpitRemoteSessionClient? client,
}) async {
  final effectiveClient =
      client ??
      CockpitRemoteSessionClient(baseUri: baseUri, authToken: authToken);
  final stopwatch = Stopwatch()..start();
  Duration remaining() {
    final left = timeout - stopwatch.elapsed;
    if (left <= Duration.zero) {
      throw TimeoutException('World bootstrap timed out before completion.');
    }
    return left;
  }

  for (final asset in assets) {
    await effectiveClient.uploadWorldAsset(
      sha256: asset.sha256,
      bytes: asset.file.openRead(),
      contentLength: asset.byteLength,
      contentType: asset.contentType,
      requestTimeout: remaining(),
    );
  }
  await effectiveClient.applyWorld(
    world,
    requestTimeout: remaining(),
    persist: true,
  );
  if (releaseBootstrap) {
    await effectiveClient.releaseBootstrap(requestTimeout: remaining());
  }
}
