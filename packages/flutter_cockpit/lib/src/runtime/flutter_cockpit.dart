import 'package:flutter/foundation.dart' as foundation;
import 'package:flutter/widgets.dart' as widgets;

import '../capture/cockpit_capture_kind.dart';
import '../capture/cockpit_capture_profile.dart';
import '../control/cockpit_command_status.dart';
import '../control/cockpit_command_type.dart';
import '../control/cockpit_locator.dart';
import '../control/cockpit_locator_resolution.dart';
import '../extensions/cockpit_app_extension.dart';
import '../extensions/cockpit_extension_registry.dart';
import '../model/cockpit_artifact_ref.dart';
import '../model/cockpit_observation.dart';
import '../runtime/cockpit_snapshot.dart';
import '../model/cockpit_step_record.dart';
import '../world/cockpit_environment_world_transport.dart';
import '../world/cockpit_widgets_flutter_binding.dart';
import '../world/cockpit_world_controller.dart';
import 'cockpit_flutter_runtime_observer.dart';
import 'flutter_cockpit_binding.dart';
import 'flutter_cockpit_config.dart';
import 'flutter_cockpit_configuration.dart';
import 'flutter_cockpit_recorder_config.dart';
import 'flutter_cockpit_root.dart';
import '../performance/cockpit_performance_collector.dart';
import '../performance/cockpit_performance_plugin.dart';

abstract final class FlutterCockpit {
  static FlutterCockpitBinding? _binding;

  static FlutterCockpitBinding initialize([
    FlutterCockpitConfiguration configuration =
        const FlutterCockpitConfiguration(),
  ]) {
    assertFlutterCockpitRecorderBuildMode(
      config: configuration.recorder,
      releaseMode: foundation.kReleaseMode,
    );
    final existing = _binding;
    if (existing != null) {
      existing.updateConfiguration(configuration);
      return existing;
    }
    _binding = FlutterCockpitBinding(configuration);
    return _binding!;
  }

  static FlutterCockpitBinding get binding {
    return _binding ?? initialize();
  }

  static bool get isInitialized => _binding != null;

  /// Reactive L2 environment overrides for collaborative app-shell bindings
  /// (for example `locale` and `themeMode`).
  static foundation.ValueListenable<CockpitEnvironmentOverride>
  get environment => binding.environmentWorldTransport.listenable;

  /// Marks collaborative L2 environment fields as bound by the app shell.
  static void markEnvironmentBound({bool? locale, bool? themeMode}) {
    final transport = binding.environmentWorldTransport;
    if (locale == true) {
      transport.markLocaleBound();
    }
    if (themeMode == true) {
      transport.markThemeModeBound();
    }
  }

  /// The deterministic world controller owned by the active runtime binding.
  static CockpitWorldController get worldController => binding.worldController;

  /// The dynamic extension registry owned by the active runtime binding.
  static CockpitExtensionRegistry get extensionRegistry =>
      binding.extensionRegistry;

  /// Dynamically registers [extension] on the active runtime binding.
  static Future<void> Function() registerExtension(
    CockpitAppExtension extension, {
    bool replaceExisting = false,
  }) => binding.registerExtension(extension, replaceExisting: replaceExisting);

  /// Attaches or clears an external [CockpitPlatformChannelMockHost] (for
  /// example a `TestDefaultBinaryMessenger` adapter in widget/integration tests).
  static void attachPlatformChannelMockHost(
    CockpitPlatformChannelMockHost? host,
  ) => binding.attachPlatformChannelMockHost(host);

  static FlutterCockpitBinding bootstrap([
    FlutterCockpitConfig config = const FlutterCockpitConfig.production(),
  ]) {
    return initialize(config.toRuntimeConfiguration());
  }

  static Future<FlutterCockpitBinding> ensureInitialized([
    FlutterCockpitConfig config = const FlutterCockpitConfig.production(),
  ]) async {
    widgets.WidgetsFlutterBinding.ensureInitialized();
    final activeBinding = bootstrap(config);
    await activeBinding.prepareBootstrapRemoteSession();
    return activeBinding;
  }

  static void runApp(
    widgets.Widget child, {
    FlutterCockpitConfig config = const FlutterCockpitConfig.production(),
  }) {
    final binding = bootstrap(config);
    final observer = binding.runtimeObserver;

    void mount() {
      widgets.WidgetsFlutterBinding.ensureInitialized();
      widgets.runApp(FlutterCockpitRoot(child: child));
    }

    if (observer case final CockpitFlutterRuntimeObserver runtimeObserver
        when !_isWidgetsBindingInitialized()) {
      runtimeObserver.runWithDiagnosticsZone(mount);
      return;
    }
    mount();
  }

  static bool _isWidgetsBindingInitialized() {
    try {
      widgets.WidgetsBinding.instance;
      return true;
    } on Object {
      return false;
    }
  }

  static void dispose() {
    _binding?.dispose();
    _binding = null;
  }

  static widgets.NavigatorObserver get navigatorObserver =>
      binding.navigatorObserver;

  /// The explicit performance collector owned by this runtime session.
  static CockpitPerformanceCollector get performanceCollector =>
      binding.performanceCollector;

  /// Plugins configured for the current development runtime.
  static CockpitPerformancePluginRegistry get performancePlugins =>
      binding.performancePlugins;

  /// Creates a navigator observer for a nested Navigator or router-managed
  /// navigator. Each Navigator must receive its own observer instance.
  static widgets.NavigatorObserver createNavigatorObserver() =>
      binding.createNavigatorObserver();

  /// Unregisters a navigator observer previously created by
  /// [createNavigatorObserver].
  static bool unregisterNavigatorObserver(widgets.NavigatorObserver observer) =>
      binding.unregisterNavigatorObserver(observer);

  /// Binds a public Flutter router provider, including providers exposed by
  /// go_router and other Router-based packages.
  static foundation.VoidCallback bindRouteInformationProvider(
    widgets.RouteInformationProvider provider,
  ) => binding.bindRouteInformationProvider(provider);

  static void setCurrentRouteName(String routeName) {
    binding.setCurrentRouteName(routeName);
  }

  static void recordStep({
    required String actionType,
    required Map<String, Object?> actionArgs,
    CockpitObservation? observation,
    CockpitSnapshot? snapshot,
    List<CockpitArtifactRef> artifactRefs = const [],
    CockpitCommandType? commandType,
    CockpitLocator? locator,
    CockpitLocatorResolution? locatorResolution,
    int? durationMs,
    CockpitCommandStatus? status,
    CockpitCaptureProfile? requestedCaptureProfile,
    CockpitCaptureKind? resolvedCaptureKind,
    bool usedCaptureFallback = false,
    String? degradationReason,
    List<CockpitArtifactRef> captureRefs = const [],
  }) {
    binding.runtimeStepBuffer.recordStep(
      actionType: actionType,
      actionArgs: actionArgs,
      observation: observation,
      snapshot: snapshot,
      artifactRefs: artifactRefs,
      commandType: commandType,
      locator: locator,
      locatorResolution: locatorResolution,
      durationMs: durationMs,
      status: status,
      requestedCaptureProfile: requestedCaptureProfile,
      resolvedCaptureKind: resolvedCaptureKind,
      usedCaptureFallback: usedCaptureFallback,
      degradationReason: degradationReason,
      captureRefs: captureRefs,
    );
    try {
      binding.sessionController.recordStep(
        actionType: actionType,
        actionArgs: actionArgs,
        observation: observation,
        snapshot: snapshot,
        artifactRefs: artifactRefs,
        commandType: commandType,
        locator: locator,
        locatorResolution: locatorResolution,
        durationMs: durationMs,
        status: status,
        requestedCaptureProfile: requestedCaptureProfile,
        resolvedCaptureKind: resolvedCaptureKind,
        usedCaptureFallback: usedCaptureFallback,
        degradationReason: degradationReason,
        captureRefs: captureRefs,
      );
    } on CockpitSessionClosedError {
      // Runtime observation remains best-effort after a session closes.
      // Other StateErrors are real invariant bugs and must stay visible.
    }
  }

  static List<CockpitStepRecord> drainRecordedSteps({bool clear = true}) {
    return binding.runtimeStepBuffer.drain(clear: clear);
  }

  static void clearRecordedSteps() {
    binding.runtimeStepBuffer.clear();
  }
}
