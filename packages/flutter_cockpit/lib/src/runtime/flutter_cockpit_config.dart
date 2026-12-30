import '../capture/cockpit_native_capture.dart';
import '../extensions/cockpit_app_extension.dart';
import '../gesture/cockpit_gesture_engine.dart';
import '../network/cockpit_http_network_observer_configuration.dart';
import '../network/cockpit_network_observer.dart';
import '../recording/cockpit_native_recording.dart';
import '../remote/cockpit_remote_session_configuration.dart';
import '../session/cockpit_session_controller.dart';
import '../world/cockpit_fixtures_world_transport.dart';
import 'cockpit_discovery_policy.dart';
import 'cockpit_diagnostics_config.dart';
import 'flutter_cockpit_configuration.dart';
import 'flutter_cockpit_world_restart_configuration.dart';
import 'cockpit_interaction_policy.dart';
import 'cockpit_runtime_observer.dart';
import 'cockpit_runtime_observer_configuration.dart';
import 'cockpit_target_registry.dart';
import 'flutter_cockpit_recorder_config.dart';
import '../performance/cockpit_performance_collector.dart';
import '../performance/cockpit_performance_plugin.dart';

final class FlutterCockpitConfig {
  const FlutterCockpitConfig({
    this.initialRouteName = '/',
    this.flutterVersion,
    this.registry,
    this.nativeCapture,
    this.nativeRecording,
    this.remoteSession,
    this.gestureDelay,
    this.sessionController,
    this.networkObserver,
    this.httpNetworkObserver,
    this.performanceCollector,
    this.performancePlugins = const <CockpitPerformancePlugin>[],
    this.extensions = const <CockpitAppExtension>[],
    this.worldFixtures = const <CockpitWorldFixtureHandler>[],
    this.runtimeObserver,
    this.runtimeObserverConfiguration =
        const CockpitRuntimeObserverConfiguration(),
    this.interactionPolicy = const CockpitInteractionPolicy(),
    this.discoveryPolicy = const CockpitDiscoveryPolicy(),
    this.diagnostics = const CockpitDiagnosticsConfig(),
    this.recorder = const FlutterCockpitRecorderConfig(),
    this.worldRestart = const FlutterCockpitWorldRestartConfiguration(),
  });

  const FlutterCockpitConfig.production({
    this.initialRouteName = '/',
    this.flutterVersion,
    this.registry,
    this.nativeCapture,
    this.nativeRecording,
    this.remoteSession,
    this.gestureDelay,
    this.sessionController,
    this.networkObserver,
    this.httpNetworkObserver,
    this.performanceCollector,
    this.performancePlugins = const <CockpitPerformancePlugin>[],
    this.extensions = const <CockpitAppExtension>[],
    this.worldFixtures = const <CockpitWorldFixtureHandler>[],
    this.runtimeObserver,
    this.runtimeObserverConfiguration =
        const CockpitRuntimeObserverConfiguration(),
    this.interactionPolicy = const CockpitInteractionPolicy(),
    this.discoveryPolicy = const CockpitDiscoveryPolicy(),
    this.diagnostics = const CockpitDiagnosticsConfig(),
    this.recorder = const FlutterCockpitRecorderConfig(),
    this.worldRestart = const FlutterCockpitWorldRestartConfiguration(),
  });

  factory FlutterCockpitConfig.fromRuntimeConfiguration(
    FlutterCockpitConfiguration configuration,
  ) {
    return FlutterCockpitConfig(
      initialRouteName: configuration.initialRouteName,
      flutterVersion: configuration.flutterVersion,
      registry: configuration.registry,
      nativeCapture: configuration.nativeCapture,
      nativeRecording: configuration.nativeRecording,
      remoteSession: configuration.remoteSession,
      gestureDelay: configuration.gestureDelay,
      sessionController: configuration.sessionController,
      networkObserver: configuration.networkObserver,
      httpNetworkObserver: configuration.httpNetworkObserver,
      performanceCollector: configuration.performanceCollector,
      performancePlugins: configuration.performancePlugins,
      extensions: configuration.extensions,
      worldFixtures: configuration.worldFixtures,
      runtimeObserver: configuration.runtimeObserver,
      runtimeObserverConfiguration: configuration.runtimeObserverConfiguration,
      interactionPolicy: configuration.interactionPolicy,
      discoveryPolicy: configuration.discoveryPolicy,
      diagnostics: configuration.diagnostics,
      recorder: configuration.recorder,
      worldRestart: configuration.worldRestart,
    );
  }

  final String initialRouteName;
  final String? flutterVersion;
  final CockpitTargetRegistry? registry;
  final CockpitNativeCapture? nativeCapture;
  final CockpitNativeRecording? nativeRecording;
  final CockpitRemoteSessionConfiguration? remoteSession;
  final CockpitGestureDelay? gestureDelay;
  final CockpitSessionController? sessionController;
  final CockpitNetworkObserver? networkObserver;
  final CockpitHttpNetworkObserverConfiguration? httpNetworkObserver;
  final CockpitPerformanceCollector? performanceCollector;
  final List<CockpitPerformancePlugin> performancePlugins;
  final List<CockpitAppExtension> extensions;
  final List<CockpitWorldFixtureHandler> worldFixtures;
  final CockpitRuntimeObserver? runtimeObserver;
  final CockpitRuntimeObserverConfiguration runtimeObserverConfiguration;
  final CockpitInteractionPolicy interactionPolicy;
  final CockpitDiscoveryPolicy discoveryPolicy;
  final CockpitDiagnosticsConfig diagnostics;
  final FlutterCockpitRecorderConfig recorder;
  final FlutterCockpitWorldRestartConfiguration worldRestart;

  FlutterCockpitConfiguration toRuntimeConfiguration() {
    return FlutterCockpitConfiguration(
      initialRouteName: initialRouteName,
      flutterVersion: flutterVersion,
      registry: registry,
      nativeCapture: nativeCapture,
      nativeRecording: nativeRecording,
      remoteSession: remoteSession,
      gestureDelay: gestureDelay,
      sessionController: sessionController,
      networkObserver: networkObserver,
      httpNetworkObserver: httpNetworkObserver,
      performanceCollector: performanceCollector,
      performancePlugins: performancePlugins,
      extensions: extensions,
      worldFixtures: worldFixtures,
      runtimeObserver: runtimeObserver,
      runtimeObserverConfiguration: runtimeObserverConfiguration,
      interactionPolicy: interactionPolicy,
      discoveryPolicy: discoveryPolicy,
      diagnostics: diagnostics,
      recorder: recorder,
      worldRestart: worldRestart,
    );
  }

  FlutterCockpitConfig copyWith({
    String? initialRouteName,
    String? flutterVersion,
    CockpitTargetRegistry? registry,
    CockpitNativeCapture? nativeCapture,
    CockpitNativeRecording? nativeRecording,
    CockpitRemoteSessionConfiguration? remoteSession,
    CockpitGestureDelay? gestureDelay,
    CockpitSessionController? sessionController,
    CockpitNetworkObserver? networkObserver,
    CockpitHttpNetworkObserverConfiguration? httpNetworkObserver,
    CockpitPerformanceCollector? performanceCollector,
    Iterable<CockpitPerformancePlugin>? performancePlugins,
    Iterable<CockpitAppExtension>? extensions,
    Iterable<CockpitWorldFixtureHandler>? worldFixtures,
    CockpitRuntimeObserver? runtimeObserver,
    CockpitRuntimeObserverConfiguration? runtimeObserverConfiguration,
    CockpitInteractionPolicy? interactionPolicy,
    CockpitDiscoveryPolicy? discoveryPolicy,
    CockpitDiagnosticsConfig? diagnostics,
    FlutterCockpitRecorderConfig? recorder,
    FlutterCockpitWorldRestartConfiguration? worldRestart,
  }) {
    return FlutterCockpitConfig(
      initialRouteName: initialRouteName ?? this.initialRouteName,
      flutterVersion: flutterVersion ?? this.flutterVersion,
      registry: registry ?? this.registry,
      nativeCapture: nativeCapture ?? this.nativeCapture,
      nativeRecording: nativeRecording ?? this.nativeRecording,
      remoteSession: remoteSession ?? this.remoteSession,
      gestureDelay: gestureDelay ?? this.gestureDelay,
      sessionController: sessionController ?? this.sessionController,
      networkObserver: networkObserver ?? this.networkObserver,
      httpNetworkObserver: httpNetworkObserver ?? this.httpNetworkObserver,
      performanceCollector: performanceCollector ?? this.performanceCollector,
      performancePlugins: performancePlugins == null
          ? this.performancePlugins
          : List<CockpitPerformancePlugin>.unmodifiable(performancePlugins),
      extensions: extensions == null
          ? this.extensions
          : List<CockpitAppExtension>.unmodifiable(extensions),
      worldFixtures: worldFixtures == null
          ? this.worldFixtures
          : List<CockpitWorldFixtureHandler>.unmodifiable(worldFixtures),
      runtimeObserver: runtimeObserver ?? this.runtimeObserver,
      runtimeObserverConfiguration:
          runtimeObserverConfiguration ?? this.runtimeObserverConfiguration,
      interactionPolicy: interactionPolicy ?? this.interactionPolicy,
      discoveryPolicy: discoveryPolicy ?? this.discoveryPolicy,
      diagnostics: diagnostics ?? this.diagnostics,
      recorder: recorder ?? this.recorder,
      worldRestart: worldRestart ?? this.worldRestart,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is FlutterCockpitConfig &&
            other.initialRouteName == initialRouteName &&
            other.flutterVersion == flutterVersion &&
            other.registry == registry &&
            other.nativeCapture == nativeCapture &&
            other.nativeRecording == nativeRecording &&
            other.remoteSession == remoteSession &&
            other.gestureDelay == gestureDelay &&
            other.sessionController == sessionController &&
            other.networkObserver == networkObserver &&
            other.httpNetworkObserver == httpNetworkObserver &&
            other.performanceCollector == performanceCollector &&
            _sameList(other.performancePlugins, performancePlugins) &&
            _sameList(other.extensions, extensions) &&
            _sameList(other.worldFixtures, worldFixtures) &&
            other.runtimeObserver == runtimeObserver &&
            other.runtimeObserverConfiguration ==
                runtimeObserverConfiguration &&
            other.interactionPolicy == interactionPolicy &&
            other.discoveryPolicy == discoveryPolicy &&
            other.diagnostics == diagnostics &&
            other.recorder == recorder &&
            other.worldRestart == worldRestart;
  }

  @override
  int get hashCode => Object.hashAll(<Object?>[
    initialRouteName,
    flutterVersion,
    registry,
    nativeCapture,
    nativeRecording,
    remoteSession,
    gestureDelay,
    sessionController,
    networkObserver,
    httpNetworkObserver,
    performanceCollector,
    Object.hashAll(performancePlugins),
    Object.hashAll(extensions),
    Object.hashAll(worldFixtures),
    runtimeObserver,
    runtimeObserverConfiguration,
    interactionPolicy,
    discoveryPolicy,
    diagnostics,
    recorder,
    worldRestart,
  ]);
}

bool _sameList<T>(List<T> left, List<T> right) {
  if (identical(left, right)) return true;
  if (left.length != right.length) return false;
  for (var index = 0; index < left.length; index += 1) {
    if (!identical(left[index], right[index])) return false;
  }
  return true;
}
