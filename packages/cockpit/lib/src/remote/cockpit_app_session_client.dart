import 'dart:async';
import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';

import '../adapters/cockpit_active_operation_aborter.dart';
import '../application/cockpit_app_handle.dart';
import '../application/cockpit_interactive_session_lock.dart';
import 'cockpit_remote_endpoint.dart';
import 'cockpit_remote_session_client.dart';

/// Unified facade for talking to an app-owned remote HTTP bridge.
///
/// Combines mandatory [authToken] forwarding, per-session serialization via
/// [CockpitInteractiveSessionLock], system-target (`cockpit-system://`)
/// rejection, and active-operation cancellation via
/// [CockpitActiveOperationAborter].
final class CockpitAppSessionClient implements CockpitActiveOperationAborter {
  CockpitAppSessionClient({
    required Uri baseUri,
    required String authToken,
    CockpitInteractiveSessionLock? sessionLock,
    String? sessionKey,
    HttpClient Function()? httpClientFactory,
    Duration? requestTimeout,
    Duration? artifactDownloadTimeout,
    CockpitRemoteArtifactTempFileFactory? artifactTempFileFactory,
    bool downloadDiagnosticsArtifacts = false,
    String? origin,
  }) : this._resolved(
         cockpitResolveRemoteEndpoint(
           baseUri: baseUri,
           authTokens: <String?>[authToken],
           path: 'CockpitAppSessionClient.baseUri',
         ),
         sessionLock: sessionLock,
         sessionKey: sessionKey,
         httpClientFactory: httpClientFactory,
         requestTimeout: requestTimeout,
         artifactDownloadTimeout: artifactDownloadTimeout,
         artifactTempFileFactory: artifactTempFileFactory,
         downloadDiagnosticsArtifacts: downloadDiagnosticsArtifacts,
         origin: origin,
       );

  factory CockpitAppSessionClient.forApp(
    CockpitAppHandle app, {
    CockpitInteractiveSessionLock? sessionLock,
    HttpClient Function()? httpClientFactory,
    Duration? requestTimeout,
    Duration? artifactDownloadTimeout,
    CockpitRemoteArtifactTempFileFactory? artifactTempFileFactory,
    bool downloadDiagnosticsArtifacts = false,
    String? origin,
  }) => CockpitAppSessionClient(
    baseUri: app.baseUri,
    authToken: app.authToken,
    sessionLock: sessionLock,
    sessionKey: app.baseUrl,
    httpClientFactory: httpClientFactory,
    requestTimeout: requestTimeout,
    artifactDownloadTimeout: artifactDownloadTimeout,
    artifactTempFileFactory: artifactTempFileFactory,
    downloadDiagnosticsArtifacts: downloadDiagnosticsArtifacts,
    origin: origin,
  );

  CockpitAppSessionClient._resolved(
    CockpitRemoteEndpoint endpoint, {
    CockpitInteractiveSessionLock? sessionLock,
    String? sessionKey,
    HttpClient Function()? httpClientFactory,
    Duration? requestTimeout,
    Duration? artifactDownloadTimeout,
    CockpitRemoteArtifactTempFileFactory? artifactTempFileFactory,
    bool downloadDiagnosticsArtifacts = false,
    String? origin,
  }) : _baseUri = endpoint.baseUri,
       _sessionKey = sessionKey ?? endpoint.baseUri.toString(),
       _sessionLock = sessionLock ?? CockpitInteractiveSessionLock(),
       _client = CockpitRemoteSessionClient(
         baseUri: endpoint.baseUri,
         authToken: endpoint.authToken,
         httpClientFactory: httpClientFactory,
         requestTimeout: requestTimeout,
         artifactDownloadTimeout: artifactDownloadTimeout,
         artifactTempFileFactory: artifactTempFileFactory,
         downloadDiagnosticsArtifacts: downloadDiagnosticsArtifacts,
         origin: origin,
       );

  final Uri _baseUri;
  final String _sessionKey;
  final CockpitInteractiveSessionLock _sessionLock;
  final CockpitRemoteSessionClient _client;
  final Set<Completer<void>> _activeCancellations = <Completer<void>>{};

  Uri get baseUri => _baseUri;

  String get sessionKey => _sessionKey;

  Future<bool> ping({Future<void>? cancellation}) => _run(
    (effectiveCancellation) =>
        _client.ping(cancellation: effectiveCancellation),
    cancellation: cancellation,
  );

  Future<bool> ready({Future<void>? cancellation}) => _run(
    (effectiveCancellation) =>
        _client.ready(cancellation: effectiveCancellation),
    cancellation: cancellation,
  );

  Future<CockpitRemoteSessionStatus> readStatus({Future<void>? cancellation}) =>
      _run(
        (effectiveCancellation) =>
            _client.readStatus(cancellation: effectiveCancellation),
        cancellation: cancellation,
      );

  Future<CockpitViewportResizeResult> resizeViewport(
    CockpitViewportResizeRequest request, {
    Duration? requestTimeout,
    Future<void>? cancellation,
  }) => _run(
    (effectiveCancellation) => _client.resizeViewport(
      request,
      requestTimeout: requestTimeout,
      cancellation: effectiveCancellation,
    ),
    cancellation: cancellation,
  );

  Future<void> uploadWorldAsset({
    required String sha256,
    required Stream<List<int>> bytes,
    int? contentLength,
    String contentType = 'application/octet-stream',
    Duration? requestTimeout,
    Future<void>? cancellation,
  }) => _run(
    (effectiveCancellation) => _client.uploadWorldAsset(
      sha256: sha256,
      bytes: bytes,
      contentLength: contentLength,
      contentType: contentType,
      requestTimeout: requestTimeout,
      cancellation: effectiveCancellation,
    ),
    cancellation: cancellation,
  );

  Future<CockpitWorldResult> applyWorld(
    CockpitWorld world, {
    Duration? requestTimeout,
    bool persist = true,
    Future<void>? cancellation,
  }) => _run(
    (effectiveCancellation) => _client.applyWorld(
      world,
      requestTimeout: requestTimeout,
      persist: persist,
      cancellation: effectiveCancellation,
    ),
    cancellation: cancellation,
  );

  Future<CockpitWorldResult> clearWorld({
    Duration? requestTimeout,
    bool persist = true,
    Future<void>? cancellation,
  }) => _run(
    (effectiveCancellation) => _client.clearWorld(
      requestTimeout: requestTimeout,
      persist: persist,
      cancellation: effectiveCancellation,
    ),
    cancellation: cancellation,
  );

  Future<CockpitWorldState> readWorldStatus({
    Duration? requestTimeout,
    Future<void>? cancellation,
  }) => _run(
    (effectiveCancellation) => _client.readWorldStatus(
      requestTimeout: requestTimeout,
      cancellation: effectiveCancellation,
    ),
    cancellation: cancellation,
  );

  Future<void> releaseBootstrap({
    Duration? requestTimeout,
    Future<void>? cancellation,
  }) => _run(
    (effectiveCancellation) => _client.releaseBootstrap(
      requestTimeout: requestTimeout,
      cancellation: effectiveCancellation,
    ),
    cancellation: cancellation,
  );

  Future<CockpitSnapshot> readSnapshot({
    CockpitSnapshotOptions options = const CockpitSnapshotOptions.live(),
    bool? downloadDiagnosticsArtifacts,
    Future<void>? cancellation,
  }) => _run(
    (effectiveCancellation) => _client.readSnapshot(
      options: options,
      downloadDiagnosticsArtifacts: downloadDiagnosticsArtifacts,
      cancellation: effectiveCancellation,
    ),
    cancellation: cancellation,
  );

  Future<CockpitStyleSnapshot> readStyle({
    int? maxNodes,
    CockpitLocator? selector,
    Duration? requestTimeout,
    Future<void>? cancellation,
  }) => _run(
    (effectiveCancellation) => _client.readStyle(
      maxNodes: maxNodes,
      selector: selector,
      requestTimeout: requestTimeout,
      cancellation: effectiveCancellation,
    ),
    cancellation: cancellation,
  );

  Future<CockpitRemoteSnapshotResponse> readSnapshotDetailed({
    CockpitSnapshotOptions options = const CockpitSnapshotOptions.live(),
    bool? downloadDiagnosticsArtifacts,
    Future<void>? cancellation,
  }) => _run(
    (effectiveCancellation) => _client.readSnapshotDetailed(
      options: options,
      downloadDiagnosticsArtifacts: downloadDiagnosticsArtifacts,
      cancellation: effectiveCancellation,
    ),
    cancellation: cancellation,
  );

  Future<CockpitCommandResult> execute(
    CockpitCommand command, {
    Duration? requestTimeout,
    Future<void>? cancellation,
  }) => _run(
    (effectiveCancellation) => _client.execute(
      command,
      requestTimeout: requestTimeout,
      cancellation: effectiveCancellation,
    ),
    cancellation: cancellation,
  );

  Future<CockpitCommandExecution> executeDetailed(
    CockpitCommand command, {
    Duration? requestTimeout,
    Future<void>? cancellation,
  }) => _run(
    (effectiveCancellation) => _client.executeDetailed(
      command,
      requestTimeout: requestTimeout,
      cancellation: effectiveCancellation,
    ),
    cancellation: cancellation,
  );

  Future<bool> waitForUiIdle({
    Duration quietWindow = const Duration(milliseconds: 96),
    Duration timeout = const Duration(milliseconds: 1600),
    bool includeNetworkIdle = true,
    Future<void>? cancellation,
  }) => _run(
    (effectiveCancellation) => _client.waitForUiIdle(
      quietWindow: quietWindow,
      timeout: timeout,
      includeNetworkIdle: includeNetworkIdle,
      cancellation: effectiveCancellation,
    ),
    cancellation: cancellation,
  );

  Future<CockpitRecordingSession> startRecording(
    CockpitRecordingRequest request, {
    Future<void>? cancellation,
  }) => _run(
    (effectiveCancellation) =>
        _client.startRecording(request, cancellation: effectiveCancellation),
    cancellation: cancellation,
  );

  Future<CockpitRecordingResult> stopRecording({Future<void>? cancellation}) =>
      _run(
        (effectiveCancellation) =>
            _client.stopRecording(cancellation: effectiveCancellation),
        cancellation: cancellation,
      );

  Future<CockpitRemoteRecordingResponse> stopRecordingDetailed({
    Future<void>? cancellation,
  }) => _run(
    (effectiveCancellation) =>
        _client.stopRecordingDetailed(cancellation: effectiveCancellation),
    cancellation: cancellation,
  );

  Future<CockpitPerformanceCaptureSession> startPerformance(
    CockpitPerformanceCaptureRequest request, {
    Future<void>? cancellation,
  }) => _run(
    (effectiveCancellation) =>
        _client.startPerformance(request, cancellation: effectiveCancellation),
    cancellation: cancellation,
  );

  Future<CockpitPerformanceReport> stopPerformance({
    Future<void>? cancellation,
  }) => _run(
    (effectiveCancellation) =>
        _client.stopPerformance(cancellation: effectiveCancellation),
    cancellation: cancellation,
  );

  @override
  Future<void> abortActiveOperation() async {
    for (final cancellation in _activeCancellations.toList(growable: false)) {
      if (!cancellation.isCompleted) {
        cancellation.complete();
      }
    }
  }

  static final Expando<_CancellationFanout> _externalCancellations =
      Expando<_CancellationFanout>('cockpit.appSession.externalCancellation');

  Future<T> _run<T>(
    Future<T> Function(Future<void> cancellation) action, {
    Future<void>? cancellation,
  }) async {
    cockpitEnsureHttpRemoteBaseUri(_baseUri);
    final localCancellation = Completer<void>();
    _activeCancellations.add(localCancellation);
    final fanout = cancellation == null
        ? null
        : (_externalCancellations[cancellation] ??= _CancellationFanout(
            cancellation,
          ));
    void onExternalCancel() {
      if (!localCancellation.isCompleted) {
        localCancellation.complete();
      }
    }

    fanout?.add(onExternalCancel);
    try {
      return await _runLocked(
        () => action(localCancellation.future),
        cancellation: localCancellation.future,
      );
    } finally {
      fanout?.remove(onExternalCancel);
      _activeCancellations.remove(localCancellation);
      if (!localCancellation.isCompleted) {
        localCancellation.complete();
      }
    }
  }

  Future<T> _runLocked<T>(
    Future<T> Function() action, {
    required Future<void> cancellation,
  }) {
    final completer = Completer<T>();
    var cancelled = false;

    void cancel() {
      cancelled = true;
      if (!completer.isCompleted) {
        completer.completeError(const CockpitRemoteCommandCancelledException());
      }
    }

    cancellation.then((_) => cancel(), onError: (_, _) => cancel());

    _sessionLock
        .run(_sessionKey, () async {
          if (cancelled) {
            throw const CockpitRemoteCommandCancelledException();
          }
          return action();
        })
        .then(
          (value) {
            if (!completer.isCompleted) {
              completer.complete(value);
            }
          },
          onError: (Object error, StackTrace stackTrace) {
            if (!completer.isCompleted) {
              completer.completeError(error, stackTrace);
            }
          },
        );
    return completer.future;
  }
}

final class _CancellationFanout {
  _CancellationFanout(Future<void> source) {
    source.then<void>((_) => _cancelAll(), onError: (_, _) => _cancelAll());
  }

  final Set<void Function()> _listeners = <void Function()>{};
  bool _cancelled = false;

  void add(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void remove(void Function() listener) {
    _listeners.remove(listener);
  }

  void _cancelAll() {
    if (_cancelled) return;
    _cancelled = true;
    final listeners = _listeners.toList(growable: false);
    _listeners.clear();
    for (final listener in listeners) {
      listener();
    }
  }
}
