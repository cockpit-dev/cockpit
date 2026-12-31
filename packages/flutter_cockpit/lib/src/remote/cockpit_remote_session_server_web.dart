import 'cockpit_remote_session_configuration.dart';
import 'cockpit_remote_session_endpoint_handler.dart';

/// Web/Wasm stub for [CockpitRemoteSessionServer]; embedded HTTP servers
/// require `dart:io`. Web apps communicate through the WebSocket bridge client.
final class CockpitRemoteSessionServer {
  CockpitRemoteSessionServer({
    required CockpitRemoteSessionConfiguration configuration,
    required CockpitRemoteSessionStatusProvider statusProvider,
    CockpitRemoteSessionReadyProvider? readyProvider,
    required CockpitRemoteSessionSnapshotProvider snapshotProvider,
    required CockpitRemoteSessionCommandExecutor commandExecutor,
    CockpitRemoteViewportResizer? viewportResizer,
    CockpitRemoteRuntimeStepDrainer? runtimeStepDrainer,
    required CockpitRemoteRecordingStarter startRecording,
    required CockpitRemoteRecordingStopper stopRecording,
    CockpitRemoteInteractionRecorderProvider? recorderProvider,
    CockpitRemoteWorldControllerProvider? worldControllerProvider,
    CockpitRemoteUiIdleWaiter? waitForUiIdle,
    CockpitRemoteBootstrapReleaseHandler? onBootstrapRelease,
    CockpitRemoteCapturedBodyReader? capturedBodyReader,
    CockpitRemotePerformanceStarter? startPerformance,
    CockpitRemotePerformanceStopper? stopPerformance,
    CockpitRemoteArtifactTempFileFactory? artifactTempFileFactory,
    void Function(String reason)? onCommandTimeout,
    Duration bodyReadTimeout = const Duration(seconds: 10),
    int bindMaxAttempts = 20,
    Duration bindRetryDelay = const Duration(milliseconds: 100),
  });

  bool get isRunning => false;

  Uri? get baseUri => null;

  Future<void> start() => Future<void>.value();

  Future<void> close() => Future<void>.value();
}
