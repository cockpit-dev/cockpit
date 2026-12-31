import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';

import '../model/cockpit_environment.dart';
import '../capture/cockpit_native_capture.dart';
import '../extensions/cockpit_app_extension.dart';
import '../extensions/cockpit_extension_registry.dart';
import '../remote/cockpit_remote_session_endpoint_handler.dart';
import '../remote/cockpit_remote_session_server.dart';
import '../world/cockpit_channel_world_transport.dart';
import '../world/cockpit_environment_world_transport.dart';
import '../world/cockpit_fixtures_world_transport.dart';
import '../world/cockpit_http_world_transport.dart';
import '../world/cockpit_widgets_flutter_binding.dart';
import '../world/cockpit_world_asset_store.dart';
import '../world/cockpit_world_controller.dart';
import '../world/cockpit_world_restart_record.dart';
import '../world/cockpit_world_transport.dart';
import '../world/cockpit_ws_world_transport.dart';
import '../network/cockpit_http_network_observer.dart';
import '../network/cockpit_http_network_observer_configuration.dart';
import '../network/cockpit_network_observer.dart';
import '../recording/cockpit_native_recording.dart';
import '../recording/cockpit_recording_capabilities.dart';
import '../recording/cockpit_recording_kind.dart';
import '../recording/cockpit_recording_layer.dart';
import '../recording/cockpit_recording_request.dart';
import '../recording/cockpit_recording_result.dart';
import '../recording/cockpit_recording_session.dart';
import '../recording/cockpit_recording_state.dart';
import 'cockpit_capabilities.dart';
import 'cockpit_flutter_runtime_observer.dart';
import 'cockpit_io_support.dart';
import 'cockpit_native_viewport.dart';
import 'cockpit_process_id.dart';
import 'cockpit_remote_session_platform.dart';
import 'cockpit_short_id.dart';
import 'cockpit_snapshot.dart';
import 'cockpit_snapshot_options.dart';
import '../session/cockpit_session_controller.dart';
import 'flutter_cockpit_configuration.dart';
import '../model/cockpit_observation.dart';
import 'cockpit_rebuild_tracker.dart';
import 'cockpit_diagnostics_config.dart';
import 'cockpit_runtime_event.dart';
import 'cockpit_runtime_environment.dart';
import 'cockpit_runtime_observer.dart';
import 'cockpit_runtime_observer_configuration.dart';
import 'cockpit_runtime_step_buffer.dart';
import 'cockpit_target_registry.dart';
import 'cockpit_visual_frame_driver.dart';
import '../performance/cockpit_performance_collector.dart';
import '../performance/cockpit_performance_plugin.dart';

/// Live root callbacks attached to a binding-owned remote session server once
/// [FlutterCockpitRoot] mounts.
final class CockpitRemoteSessionRootDelegate {
  const CockpitRemoteSessionRootDelegate({
    required this.statusProvider,
    required this.readyProvider,
    required this.snapshotProvider,
    required this.commandExecutor,
    required this.viewportResizer,
    required this.startRecording,
    required this.stopRecording,
    required this.recorderProvider,
    this.waitForUiIdle,
    required this.startPerformance,
    required this.stopPerformance,
    required this.onCommandTimeout,
  });

  final CockpitRemoteSessionStatusProvider statusProvider;
  final CockpitRemoteSessionReadyProvider readyProvider;
  final CockpitRemoteSessionSnapshotProvider snapshotProvider;
  final CockpitRemoteSessionCommandExecutor commandExecutor;
  final CockpitRemoteViewportResizer viewportResizer;
  final CockpitRemoteRecordingStarter startRecording;
  final CockpitRemoteRecordingStopper stopRecording;
  final CockpitRemoteInteractionRecorderProvider recorderProvider;
  final CockpitRemoteUiIdleWaiter? waitForUiIdle;
  final CockpitRemotePerformanceStarter startPerformance;
  final CockpitRemotePerformanceStopper stopPerformance;
  final void Function(String reason) onCommandTimeout;
}

final class FlutterCockpitBinding {
  FlutterCockpitBinding(FlutterCockpitConfiguration configuration)
    : _configuration = configuration,
      registry =
          configuration.registry ??
          CockpitTargetRegistry(routeName: configuration.initialRouteName),
      nativeCapture =
          configuration.nativeCapture ?? const CockpitNativeCapture(),
      nativeRecording =
          configuration.nativeRecording ?? const CockpitNativeRecording(),
      sessionController =
          configuration.sessionController ??
          CockpitSessionController(
            sessionId: cockpitShortId('s'),
            taskId: 'runtime-session',
            platform: defaultTargetPlatform.name,
          ),
      networkObserver =
          configuration.networkObserver ??
          _buildHttpNetworkObserver(configuration.httpNetworkObserver),
      runtimeStepBuffer = CockpitRuntimeStepBuffer(),
      performanceCollector =
          configuration.performanceCollector ??
          CockpitPerformanceCollector(
            platform: kIsWeb ? 'web' : defaultTargetPlatform.name,
          ),
      performancePlugins = CockpitPerformancePluginRegistry(
        plugins: configuration.performancePlugins,
      ),
      currentRouteName = ValueNotifier<String>(
        _normalizeConfiguredRouteName(configuration.initialRouteName),
      ) {
    rebuildTracker = configuration.diagnostics.enableRebuildTracking
        ? CockpitRebuildTracker(
            routeNameProvider: () => currentRouteName.value,
            maxTrackedEntries:
                configuration.diagnostics.maxTrackedRebuildEntries,
          )
        : null;
    runtimeObserver =
        configuration.runtimeObserver ??
        (configuration.runtimeObserverConfiguration.enabled
            ? configuration.runtimeObserverConfiguration.buildObserver(
                routeNameProvider: () => currentRouteName.value,
                onCriticalEvent: _recordCriticalRuntimeEvent,
              )
            : null);
    _worldController = _createWorldController();
    _installNetworkOverridesIfEnabled();
    final primaryObserver = createNavigatorObserver();
    _primaryNavigatorObserver = primaryObserver;
    navigatorObserver = primaryObserver;
    registry.routeName = _normalizeConfiguredRouteName(
      configuration.initialRouteName,
    );
  }

  FlutterCockpitConfiguration _configuration;
  CockpitTargetRegistry registry;
  CockpitNativeCapture nativeCapture;
  CockpitNativeRecording nativeRecording;
  CockpitSessionController sessionController;
  CockpitNetworkObserver? networkObserver;
  CockpitRebuildTracker? rebuildTracker;
  CockpitRuntimeObserver? runtimeObserver;
  final CockpitRuntimeStepBuffer runtimeStepBuffer;
  CockpitPerformanceCollector performanceCollector;
  final CockpitPerformancePluginRegistry performancePlugins;
  final ValueNotifier<String> currentRouteName;
  late final NavigatorObserver navigatorObserver;
  NavigatorObserver? _primaryNavigatorObserver;
  final Set<_FlutterCockpitNavigatorObserver> _navigatorObservers =
      <_FlutterCockpitNavigatorObserver>{};
  final Map<_FlutterCockpitNavigatorObserver, int> _navigatorActivity =
      <_FlutterCockpitNavigatorObserver, int>{};
  final Map<Route<dynamic>, AnimationStatusListener> _routeTransitionListeners =
      <Route<dynamic>, AnimationStatusListener>{};
  final Set<_FlutterCockpitRouteInformationBinding> _routeInformationBindings =
      <_FlutterCockpitRouteInformationBinding>{};
  CockpitRecordingSession? _activeRecordingSession;
  CockpitRecordingFramePump? _activeRecordingFramePump;
  Future<CockpitRecordingResult>? _recordingStop;
  CockpitPerformanceCaptureSession? _activePerformanceSession;
  CockpitPerformancePluginCapture? _activePerformancePluginCapture;
  bool _recordingStarting = false;
  bool _performanceStarting = false;
  bool _isDisposed = false;
  Object? _previousHttpOverrides;
  bool _installedGlobalNetworkOverride = false;
  late final CockpitExtensionRegistry extensionRegistry;
  late final CockpitHttpWorldTransport _httpWorldTransport;
  late final CockpitWsWorldTransport wsWorldTransport;
  late final CockpitEnvironmentWorldTransport environmentWorldTransport;
  late CockpitFixturesWorldTransport _fixturesWorldTransport;
  CockpitChannelWorldTransport? _channelWorldTransport;
  CockpitPlatformChannelMockHost? _attachedChannelMockHost;
  final Map<String, CockpitWorldTransport> _registeredExtensionTransports =
      <String, CockpitWorldTransport>{};
  final Map<String, Future<void> Function()> _configExtensionDisposers =
      <String, Future<void> Function()>{};
  late final CockpitWorldController _worldController;
  CockpitWorldRestartRecord? _activeRestartRecord;
  Future<void>? _worldRestoreFuture;
  CockpitRemoteSessionServer? _ownedRemoteSessionServer;
  CockpitRemoteSessionRootDelegate? _rootDelegate;
  BuildContext? Function()? _rootContextProvider;
  GlobalKey? Function()? _repaintBoundaryKeyProvider;
  Completer<void>? _bootstrapReleaseCompleter;
  bool _bootstrapGateCompleted = false;
  ({int width, int height})? _savedNativeViewportSize;
  int? _remoteSessionPort;
  int _configurationVersion = 0;
  int _routeNameUpdateGeneration = 0;
  bool _isRouteTransitioning = false;
  Route<dynamic>? _pendingNavigatorRoute;
  bool _hasPendingNavigatorRoute = false;
  bool _pendingNavigatorPublicationScheduled = false;
  int _pendingNavigatorPublicationAttempts = 0;
  String? _lastRouteInformationName;
  String? _discoveredRouteName;

  bool get isRouteTransitioning => _isRouteTransitioning;

  int get configurationVersion => _configurationVersion;

  @visibleForTesting
  int get trackedNavigatorObserverCount => _navigatorObservers.length;

  @visibleForTesting
  int get trackedRouteTransitionListenerCount =>
      _routeTransitionListeners.length;

  FlutterCockpitConfiguration get configuration => _configuration;

  CockpitRecordingSession? get activeRecordingSession =>
      _activeRecordingSession;

  CockpitPerformanceCaptureSession? get activePerformanceSession =>
      _activePerformanceSession;

  /// The HTTP network observer when Cockpit's default `dart:io` observer is
  /// active, or null for web or custom observers.
  CockpitHttpNetworkObserver? get httpNetworkObserver =>
      !kIsWeb && networkObserver is CockpitHttpNetworkObserver
      ? networkObserver! as CockpitHttpNetworkObserver
      : null;

  /// The deterministic world controller owned by this binding.
  ///
  /// Transport layers honestly reflect runtime capability: `http` and `ws` are
  /// registered only when Cockpit owns a `dart:io` [CockpitHttpNetworkObserver],
  /// and `channel` is registered only when [CockpitWidgetsFlutterBinding] or a
  /// [CockpitPlatformChannelMockHost] is attached.
  CockpitWorldController get worldController => _worldController;

  bool get _canWorldHttp =>
      !kIsWeb && networkObserver is CockpitHttpNetworkObserver;

  /// Bound URI of the binding-owned bootstrap remote session server, if started.
  Uri? get remoteSessionBaseUri => _ownedRemoteSessionServer?.baseUri;

  /// Registers an application extension dynamically on [extensionRegistry].
  Future<void> Function() registerExtension(
    CockpitAppExtension extension, {
    bool replaceExisting = false,
  }) => extensionRegistry.register(extension, replaceExisting: replaceExisting);

  /// Attaches or clears an external [CockpitPlatformChannelMockHost] (such as
  /// `TestDefaultBinaryMessenger` in `cockpitTestWidgets`).
  void attachPlatformChannelMockHost(CockpitPlatformChannelMockHost? host) {
    if (_isDisposed || identical(_attachedChannelMockHost, host)) {
      return;
    }
    _attachedChannelMockHost = host;
    final previous = _channelWorldTransport;
    final useDefaultBinding =
        host == null && CockpitWidgetsFlutterBinding.maybeInstance != null;
    if (host != null || useDefaultBinding) {
      final next = CockpitChannelWorldTransport(host: host);
      _channelWorldTransport = next;
      if (previous != null) {
        _replaceWorldTransport(_worldController, next);
      } else {
        _worldController.registerTransport(next);
      }
    } else if (previous != null) {
      _channelWorldTransport = null;
      unawaited(_worldController.unregisterTransport(previous.id));
    }
  }

  /// Records the active [FlutterCockpitRoot] context provider for fallback
  /// environment and fixture actions.
  void setRootContextProvider(BuildContext? Function()? provider) {
    _rootContextProvider = provider;
  }

  /// Clears [provider] only if it is still the registered root context source.
  void clearRootContextProvider(BuildContext? Function() provider) {
    if (_rootContextProvider == provider) {
      _rootContextProvider = null;
    }
  }

  /// Records the active [CockpitSurface] repaint boundary key provider used for
  /// `flutterPush` recording on platforms whose native view capture is blank.
  void setRepaintBoundaryKeyProvider(GlobalKey? Function()? provider) {
    _repaintBoundaryKeyProvider = provider;
  }

  /// Clears [provider] only if it is still the registered boundary source.
  void clearRepaintBoundaryKeyProvider(GlobalKey? Function() provider) {
    if (_repaintBoundaryKeyProvider == provider) {
      _repaintBoundaryKeyProvider = null;
    }
  }

  /// Records the loopback port of Cockpit's remote session server so the
  /// network observer excludes Cockpit's own bridge traffic by default.
  void setRemoteSessionPort(int? port) {
    _remoteSessionPort = port;
    final observer = networkObserver;
    if (observer is CockpitHttpNetworkObserver) {
      observer.excludedLoopbackPort = port;
    }
  }

  /// Starts the binding-owned remote session server before `runApp()` when the
  /// cold-start bootstrap gate is enabled, and waits for `POST /bootstrap/release`
  /// (or [bootstrapTimeout]) unless the `<launchId>/bootstrapped` sentinel
  /// already exists from an earlier boot of the same launch.
  Future<void> prepareBootstrapRemoteSession({
    bool? awaitBootstrap,
    Duration? bootstrapTimeout,
  }) async {
    if (_isDisposed || kIsWeb) {
      return;
    }
    final remoteSession = configuration.remoteSession;
    if (remoteSession == null || !remoteSession.enabled) {
      return;
    }
    final shouldAwait =
        awaitBootstrap ??
        configuration.worldRestart.awaitBootstrap ??
        const bool.fromEnvironment(cockpitWorldAwaitBootstrapDartDefineName);
    if (!shouldAwait) {
      return;
    }

    if (_ownedRemoteSessionServer == null) {
      final server = CockpitRemoteSessionServer(
        configuration: remoteSession,
        statusProvider: () =>
            _rootDelegate?.statusProvider() ?? _buildBootstrapStatus(),
        readyProvider: () =>
            _rootDelegate?.readyProvider() ?? _buildBootstrapReady(),
        snapshotProvider: ({required options}) =>
            _rootDelegate?.snapshotProvider(options: options) ??
            CockpitSnapshot(
              routeName: currentRouteName.value,
              diagnosticLevel: options.profile,
            ),
        commandExecutor: (command) =>
            _rootDelegate?.commandExecutor(command) ??
            Future<CockpitCommandExecution>.value(
              CockpitCommandExecution(
                result: CockpitCommandResult(
                  success: false,
                  commandId: command.commandId,
                  commandType: command.commandType,
                  durationMs: 0,
                  error: CockpitCommandError(
                    code: 'sessionBootstrapping',
                    message: 'Application root is still bootstrapping.',
                  ),
                ),
              ),
            ),
        viewportResizer: (request) =>
            _rootDelegate?.viewportResizer(request) ??
            Future<CockpitViewportResizeResult>.value(
              CockpitViewportResizeResult(
                available: false,
                changed: false,
                requestedWidth: request.width,
                requestedHeight: request.height,
                platform: resolveCockpitRemoteSessionPlatform(
                  isWeb: kIsWeb,
                  targetPlatform: defaultTargetPlatform,
                ),
                logicalWidth: 0,
                logicalHeight: 0,
                physicalWidth: 0,
                physicalHeight: 0,
                devicePixelRatio: 1,
                reason: 'sessionBootstrapping',
              ),
            ),
        runtimeStepDrainer: ({required clear}) =>
            runtimeStepBuffer.drain(clear: clear),
        startRecording: (request) =>
            _rootDelegate?.startRecording(request) ??
            Future<CockpitRecordingSession>.error(
              StateError('Application root is still bootstrapping.'),
            ),
        stopRecording: () =>
            _rootDelegate?.stopRecording() ??
            Future<CockpitRecordingResult>.error(
              StateError('Application root is still bootstrapping.'),
            ),
        recorderProvider: () => _rootDelegate?.recorderProvider(),
        worldControllerProvider: () => _worldController,
        waitForUiIdle: ({quietWindow, timeout, includeNetworkIdle}) =>
            _rootDelegate?.waitForUiIdle?.call(
              quietWindow: quietWindow,
              timeout: timeout,
              includeNetworkIdle: includeNetworkIdle,
            ) ??
            Future<bool>.value(true),
        onBootstrapRelease: releaseBootstrap,
        capturedBodyReader: (id) =>
            httpNetworkObserver?.readCapturedBody(id)?.toJson(),
        startPerformance: (request) =>
            _rootDelegate?.startPerformance(request) ??
            Future<CockpitPerformanceCaptureSession>.error(
              StateError('Application root is still bootstrapping.'),
            ),
        stopPerformance: () =>
            _rootDelegate?.stopPerformance() ??
            Future<CockpitPerformanceReport>.error(
              StateError('Application root is still bootstrapping.'),
            ),
        onCommandTimeout: (reason) => _rootDelegate?.onCommandTimeout(reason),
      );
      await server.start();
      if (_isDisposed) {
        await server.close();
        return;
      }
      _ownedRemoteSessionServer = server;
      setRemoteSessionPort(server.baseUri?.port);
    }

    await _worldRestoreFuture;
    if (_isDisposed || _bootstrapGateCompleted) {
      return;
    }

    final record = _activeRestartRecord;
    final alreadyBootstrapped =
        record != null && await record.hasBootstrappedSentinel();
    if (_isDisposed || _bootstrapGateCompleted) {
      return;
    }
    if (alreadyBootstrapped) {
      _bootstrapGateCompleted = true;
      return;
    }

    final completer = _bootstrapReleaseCompleter ??= Completer<void>();
    final timeout =
        bootstrapTimeout ?? configuration.worldRestart.bootstrapTimeout;
    if (timeout > Duration.zero && !completer.isCompleted) {
      await completer.future.timeout(timeout, onTimeout: () {});
    }
    if (_isDisposed) {
      return;
    }
    _bootstrapGateCompleted = true;
    if (record != null) {
      try {
        await record.writeBootstrappedSentinel();
      } on Object catch (error) {
        if (!isCockpitFileSystemException(error)) rethrow;
        debugPrint(
          'flutter_cockpit could not write bootstrap sentinel: $error',
        );
      }
    }
  }

  /// Idempotently releases the cold-start bootstrap gate.
  Future<void> releaseBootstrap() async {
    _bootstrapGateCompleted = true;
    final completer = _bootstrapReleaseCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  /// Attaches [delegate] to the binding-owned remote session server if one was
  /// started during bootstrap, returning that server without re-binding its port.
  CockpitRemoteSessionServer? adoptRemoteSessionServer(
    CockpitRemoteSessionRootDelegate delegate,
  ) {
    final server = _ownedRemoteSessionServer;
    if (server == null) {
      return null;
    }
    _rootDelegate = delegate;
    return server;
  }

  /// Detaches [delegate] when its owning [FlutterCockpitRoot] unmounts while
  /// keeping the binding-owned server alive until [dispose].
  void detachRemoteSessionRoot(CockpitRemoteSessionRootDelegate delegate) {
    if (identical(_rootDelegate, delegate)) {
      _rootDelegate = null;
    }
  }

  Map<String, Object?> _buildBootstrapReady() => <String, Object?>{
    'ready': false,
    'phase': 'bootstrapping',
    'currentRouteName': currentRouteName.value,
    'supportsInAppControl': false,
  };

  Future<CockpitRemoteSessionStatus> _buildBootstrapStatus() async {
    final platform = resolveCockpitRemoteSessionPlatform(
      isWeb: kIsWeb,
      targetPlatform: defaultTargetPlatform,
    );
    final configuredLaunchId = configuration.remoteSession?.launchId.trim();
    final sessionId = configuredLaunchId == null || configuredLaunchId.isEmpty
        ? 'cockpit-$platform-${_ownedRemoteSessionServer?.baseUri?.port ?? 0}'
        : configuredLaunchId;
    return CockpitRemoteSessionStatus(
      sessionId: sessionId,
      platform: platform,
      transportType: 'remoteHttp',
      currentRouteName: currentRouteName.value,
      processId: cockpitCurrentProcessId(),
      capabilities: CockpitCapabilities(
        platform: platform,
        transportType: 'remoteHttp',
        supportsInAppControl: false,
        supportsFlutterViewCapture: false,
        supportsNativeScreenCapture: false,
        supportsHostAutomation: false,
      ),
      recordingCapabilities: CockpitRecordingCapabilities(
        supportsNativeRecording: false,
      ),
      performanceCapture: false,
      world: _worldController.state,
      worldTransports: _worldController.supportedTransports,
      phase: 'bootstrapping',
      buildMode: performanceCollector.buildMode,
      snapshot: CockpitSnapshot(
        routeName: currentRouteName.value,
        diagnosticLevel: CockpitSnapshotProfile.live,
      ),
      environment: resolveRuntimeEnvironment(
        platform: defaultTargetPlatform.name,
      ),
    );
  }

  CockpitWorldController _createWorldController() {
    extensionRegistry = CockpitExtensionRegistry(
      eventSink: _BindingEventSink(this),
    );
    _httpWorldTransport = CockpitHttpWorldTransport();
    wsWorldTransport = CockpitWsWorldTransport();
    environmentWorldTransport = CockpitEnvironmentWorldTransport(
      onViewportChange: _handleEnvironmentViewportChange,
      onFallbackAction: _invokeEnvironmentFallbackAction,
      onEnvironmentApplied: () async {
        await ensureCockpitVisualFrame(
          platform: resolveCockpitRemoteSessionPlatform(
            isWeb: kIsWeb,
            targetPlatform: defaultTargetPlatform,
          ),
          mayAnimate: true,
        ).timeout(const Duration(milliseconds: 750), onTimeout: () => false);
      },
    );
    _fixturesWorldTransport = CockpitFixturesWorldTransport(
      fixtures: configuration.worldFixtures,
      fallbackInvoker: _invokeFixtureFallback,
    );
    if (CockpitWidgetsFlutterBinding.maybeInstance != null) {
      _channelWorldTransport = CockpitChannelWorldTransport();
    }
    final controller = CockpitWorldController(
      transports: <CockpitWorldTransport>[
        if (_canWorldHttp) _httpWorldTransport,
        if (_canWorldHttp) wsWorldTransport,
        environmentWorldTransport,
        _fixturesWorldTransport,
        ?_channelWorldTransport,
      ],
      unappliedEnvironmentFieldsProvider: () =>
          environmentWorldTransport.unappliedEnvironmentFields,
    );
    for (final extension in configuration.extensions) {
      _configExtensionDisposers[extension.id.trim()] = extensionRegistry
          .register(extension);
    }
    _syncExtensionWorldTransportsOn(controller);
    extensionRegistry.addListener(_syncExtensionWorldTransports);
    _restoreWorld(controller, configuration);
    return controller;
  }

  void _syncExtensionWorldTransports() {
    _syncExtensionWorldTransportsOn(_worldController);
  }

  void _syncExtensionWorldTransportsOn(CockpitWorldController controller) {
    final desired = <String, CockpitWorldTransport>{
      for (final transport in extensionRegistry.worldTransports)
        transport.id: transport,
    };
    for (final entry in _registeredExtensionTransports.entries.toList()) {
      if (!desired.containsKey(entry.key)) {
        unawaited(controller.unregisterTransport(entry.key));
        _registeredExtensionTransports.remove(entry.key);
      }
    }
    for (final entry in desired.entries) {
      final previous = _registeredExtensionTransports[entry.key];
      if (!identical(previous, entry.value)) {
        if (previous != null) {
          _replaceWorldTransport(controller, entry.value);
        } else {
          controller.registerTransport(entry.value);
        }
        _registeredExtensionTransports[entry.key] = entry.value;
      }
    }
  }

  void _replaceWorldTransport(
    CockpitWorldController controller,
    CockpitWorldTransport transport,
  ) {
    unawaited(
      controller.replaceTransport(transport).catchError((
        Object error,
        StackTrace _,
      ) {
        if (!_isDisposed) {
          debugPrint(
            'flutter_cockpit could not replace world transport '
            '"${transport.id}": $error',
          );
        }
      }),
    );
  }

  void _syncHttpWorldTransports() {
    if (_canWorldHttp) {
      _worldController.registerTransport(_httpWorldTransport);
      _worldController.registerTransport(wsWorldTransport);
    } else {
      unawaited(_worldController.unregisterTransport(_httpWorldTransport.id));
      unawaited(_worldController.unregisterTransport(wsWorldTransport.id));
    }
  }

  Future<bool> _handleEnvironmentViewportChange(
    CockpitWorldViewport? viewport,
  ) async {
    if (kIsWeb) {
      return false;
    }
    final platform = resolveCockpitRemoteSessionPlatform(
      isWeb: kIsWeb,
      targetPlatform: defaultTargetPlatform,
    );
    final availability = await const CockpitNativeViewport().queryAvailability(
      platform: platform,
    );
    if (!availability.available) {
      return false;
    }
    if (viewport != null) {
      if (_savedNativeViewportSize == null) {
        final view =
            WidgetsBinding.instance.platformDispatcher.views.firstOrNull;
        if (view != null && view.devicePixelRatio > 0) {
          _savedNativeViewportSize = (
            width: (view.physicalSize.width / view.devicePixelRatio).round(),
            height: (view.physicalSize.height / view.devicePixelRatio).round(),
          );
        }
      }
      final result = await const CockpitNativeViewport().resize(
        width: viewport.width.round(),
        height: viewport.height.round(),
      );
      return result.accepted;
    }
    final saved = _savedNativeViewportSize;
    _savedNativeViewportSize = null;
    if (saved != null) {
      await const CockpitNativeViewport().resize(
        width: saved.width,
        height: saved.height,
      );
    }
    return false;
  }

  Future<bool> _invokeEnvironmentFallbackAction(
    String name,
    Map<String, Object?> arguments,
  ) async {
    if (extensionRegistry.findAction(name) == null) {
      return false;
    }
    final result = await extensionRegistry.invokeControlAction(
      name,
      arguments: arguments,
      context: _rootContextProvider?.call(),
    );
    return result.ok;
  }

  Future<void> _invokeFixtureFallback(
    String name,
    Map<String, Object?> arguments,
  ) async {
    final result = await extensionRegistry.invokeControlAction(
      name,
      arguments: arguments,
      context: _rootContextProvider?.call(),
    );
    if (!result.ok) {
      throw StateError(
        result.error?.message ?? 'Fixture action "$name" failed.',
      );
    }
  }

  void _restoreWorld(
    CockpitWorldController controller,
    FlutterCockpitConfiguration configuration,
  ) {
    final restart = configuration.worldRestart;
    final launchWorld = _decodeLaunchWorld(restart.launchWorld);
    final record = kIsWeb
        ? null
        : CockpitWorldRestartRecord.open(
            launchId: configuration.remoteSession?.launchId,
            directory: restart.directory,
          );
    _activeRestartRecord = record;
    if (record != null &&
        !record.exists &&
        launchWorld != null &&
        controller.supports(launchWorld)) {
      try {
        record.write(launchWorld);
      } on Object catch (error) {
        if (!isCockpitFileSystemException(error)) rethrow;
        debugPrint(
          'flutter_cockpit could not keep the world it started with for a '
          'restart: $error',
        );
      }
    }
    final validLaunchWorld =
        launchWorld != null && controller.supports(launchWorld)
        ? launchWorld
        : null;
    if (launchWorld != null && validLaunchWorld == null) {
      debugPrint(
        'flutter_cockpit ignored the launch world definition: unsupported '
        'transport layer(s).',
      );
    }
    final restoreFuture = controller
        .attachRestartRecord(
          record,
          launchWorld: validLaunchWorld,
          assets: record == null
              ? null
              : CockpitWorldAssetStore(directory: record.assetsDirectory),
        )
        .catchError((Object error, StackTrace _) {
          debugPrint(
            'flutter_cockpit could not restore the launch world: $error',
          );
        });
    _worldRestoreFuture = restoreFuture;
    unawaited(restoreFuture);
  }

  void _reconfigureWorldRestart(
    FlutterCockpitConfiguration previous,
    FlutterCockpitConfiguration next,
  ) {
    if (next.worldRestart.launchWorld == previous.worldRestart.launchWorld &&
        next.worldRestart.directory == previous.worldRestart.directory &&
        next.remoteSession?.launchId == previous.remoteSession?.launchId) {
      return;
    }
    _restoreWorld(_worldController, next);
  }

  void _reconfigureWorldFixtures(
    FlutterCockpitConfiguration previous,
    FlutterCockpitConfiguration next,
  ) {
    if (_sameIdentityList(previous.worldFixtures, next.worldFixtures)) {
      return;
    }
    _fixturesWorldTransport = CockpitFixturesWorldTransport(
      fixtures: next.worldFixtures,
      fallbackInvoker: _invokeFixtureFallback,
    );
    _replaceWorldTransport(_worldController, _fixturesWorldTransport);
  }

  void _reconfigureExtensions(
    FlutterCockpitConfiguration previous,
    FlutterCockpitConfiguration next,
  ) {
    if (_sameIdentityList(previous.extensions, next.extensions)) {
      return;
    }
    final nextById = <String, CockpitAppExtension>{
      for (final extension in next.extensions) extension.id.trim(): extension,
    };
    for (final entry in _configExtensionDisposers.entries.toList()) {
      if (!nextById.containsKey(entry.key)) {
        unawaited(entry.value());
        _configExtensionDisposers.remove(entry.key);
      }
    }
    final previousById = <String, CockpitAppExtension>{
      for (final extension in previous.extensions)
        extension.id.trim(): extension,
    };
    for (final entry in nextById.entries) {
      if (!identical(previousById[entry.key], entry.value)) {
        _configExtensionDisposers[entry.key] = extensionRegistry.register(
          entry.value,
          replaceExisting: true,
        );
      }
    }
  }

  Future<bool> queryNativeCaptureAvailability() async {
    try {
      return await nativeCapture.queryAvailability();
    } on Object {
      return false;
    }
  }

  Future<CockpitRecordingCapabilities> queryRecordingCapabilities() async {
    try {
      return await nativeRecording.queryCapabilities();
    } on Object catch (error) {
      return CockpitRecordingCapabilities(
        supportsNativeRecording: false,
        preferredAcceptanceRecordingKind: CockpitRecordingKind.nativeScreen,
        supportedLayers: const <CockpitRecordingLayer>[],
        recordingLimitations: <String>[_recordingProbeFailureMessage(error)],
      );
    }
  }

  Future<CockpitRecordingSession> startRecording(
    CockpitRecordingRequest request,
  ) async {
    if (_recordingStarting) {
      throw StateError('A screen recording is already starting.');
    }
    if (_activeRecordingSession != null) {
      throw StateError('A screen recording is already active.');
    }
    if (_performanceStarting ||
        _activePerformanceSession != null ||
        performanceCollector.isRunning) {
      throw StateError(
        'Screen recording cannot overlap a performance capture.',
      );
    }
    _recordingStarting = true;
    try {
      final initialBoundaryKey = _repaintBoundaryKeyProvider?.call();
      // Keep subclasses that only override `startRecording` untouched.
      final usesDefaultChannel =
          nativeRecording.runtimeType == CockpitNativeRecording;
      final started = usesDefaultChannel
          ? await nativeRecording.startRecordingWithFrameMode(
              request: request,
              supportsFlutterFramePush: initialBoundaryKey != null,
            )
          : (
              session: await nativeRecording.startRecording(request: request),
              usesFlutterFramePush: false,
            );
      final session = started.session;
      if (_isDisposed) {
        if (session.state == CockpitRecordingState.recording) {
          final recorder = nativeRecording;
          unawaited(
            Future<void>.sync(
              () => recorder.stopRecording(session: session),
            ).catchError((Object _, StackTrace _) {}),
          );
        }
        throw StateError(
          'FlutterCockpitBinding was disposed while starting recording.',
        );
      }
      if (session.state == CockpitRecordingState.recording) {
        _activeRecordingSession = session;
        final activeBoundaryKey = _repaintBoundaryKeyProvider?.call();
        if (started.usesFlutterFramePush) {
          if (activeBoundaryKey == null) {
            try {
              await nativeRecording.stopRecording(session: session);
            } on Object {
              // Best-effort cleanup before surfacing the missing boundary error.
            }
            _activeRecordingSession = null;
            throw StateError(
              'Recording selected flutterPush mode, but no active repaint '
              'boundary key is available.',
            );
          }
          final pump = CockpitRecordingFramePump(
            repaintBoundaryKey: activeBoundaryKey,
            onFrame: nativeRecording.appendFrame,
          );
          _activeRecordingFramePump = pump;
          pump.start();
        }
      } else {
        _activeRecordingSession = null;
      }
      return session;
    } finally {
      _recordingStarting = false;
    }
  }

  Future<bool> cancelRecordingStart() {
    return nativeRecording.cancelStart();
  }

  Future<CockpitRecordingResult> stopRecording() {
    final stopping = _recordingStop;
    if (stopping != null) return stopping;

    final session = _activeRecordingSession;
    if (session == null) {
      return Future<CockpitRecordingResult>.value(
        CockpitRecordingResult(
          state: CockpitRecordingState.failed,
          failureReason: 'recordingNotActive',
        ),
      );
    }

    final recorder = nativeRecording;
    final framePump = _activeRecordingFramePump;
    late final Future<CockpitRecordingResult> operation;
    operation =
        (framePump == null
                ? Future<CockpitRecordingResult>.sync(
                    () => recorder.stopRecording(session: session),
                  )
                : framePump.stop().then(
                    (_) => recorder.stopRecording(session: session),
                  ))
            .whenComplete(() {
              framePump?.cancel();
              if (identical(_activeRecordingFramePump, framePump)) {
                _activeRecordingFramePump = null;
              }
              if (identical(_activeRecordingSession, session)) {
                _activeRecordingSession = null;
              }
              if (identical(_recordingStop, operation)) {
                _recordingStop = null;
              }
            });
    _recordingStop = operation;
    return operation;
  }

  Future<CockpitPerformanceCaptureSession> startPerformance(
    CockpitPerformanceCaptureRequest request,
  ) async {
    if (_isDisposed) {
      throw StateError('FlutterCockpitBinding has been disposed.');
    }
    if (_performanceStarting ||
        _recordingStarting ||
        _activePerformanceSession != null ||
        performanceCollector.isRunning) {
      throw StateError('A performance capture is already active.');
    }
    if (_activeRecordingSession != null) {
      throw StateError(
        'Performance capture cannot overlap a screen recording.',
      );
    }
    _performanceStarting = true;
    CockpitPerformancePluginCapture? pluginCapture;
    try {
      if (performancePlugins.plugins.isNotEmpty) {
        pluginCapture = performancePlugins.capture();
        await pluginCapture.start();
        if (_isDisposed) {
          await pluginCapture.stop();
          throw StateError(
            'FlutterCockpitBinding was disposed while starting performance capture.',
          );
        }
      }
      performanceCollector.start(mode: request.mode);
      final startedAt = performanceCollector.startedAt;
      if (startedAt == null) {
        performanceCollector.dispose();
        if (pluginCapture != null) {
          await pluginCapture.stop();
        }
        throw StateError('Performance capture did not report a start time.');
      }
      pluginCapture?.beginWindow();
      final session = CockpitPerformanceCaptureSession(
        request: request,
        startedAt: startedAt,
        buildMode: performanceCollector.buildMode,
      );
      _activePerformancePluginCapture = pluginCapture;
      _activePerformanceSession = session;
      return session;
    } on Object {
      if (performanceCollector.isRunning) {
        performanceCollector.dispose();
      }
      if (pluginCapture != null && pluginCapture.isRunning) {
        try {
          pluginCapture.endWindow();
          await pluginCapture.stop();
        } on Object {
          // Best-effort plugin cleanup after failed startup.
        }
      }
      rethrow;
    } finally {
      _performanceStarting = false;
    }
  }

  Future<CockpitPerformanceReport> stopPerformance() async {
    final session = _activePerformanceSession;
    if (session == null || !performanceCollector.isRunning) {
      throw StateError('No performance capture is active.');
    }
    final pluginCapture = _activePerformancePluginCapture;
    _activePerformancePluginCapture = null;
    try {
      performanceCollector.endWindow();
      pluginCapture?.endWindow();
      final pluginEvents = pluginCapture == null
          ? const <CockpitPerformanceEvent>[]
          : await pluginCapture.stop();
      final pluginStats = pluginCapture == null
          ? const <CockpitPerformancePluginStats>[]
          : pluginCapture.stats();
      final droppedEvents = pluginCapture?.retentionDrops ?? 0;
      return performanceCollector.stop(
        stepId: session.request.name,
        events: pluginEvents,
        plugins: pluginStats,
        droppedEvents: droppedEvents,
      );
    } finally {
      _activePerformanceSession = null;
      _activePerformancePluginCapture = null;
      if (performanceCollector.isRunning) {
        performanceCollector.dispose();
      }
    }
  }

  CockpitEnvironment? resolveRuntimeEnvironment({required String platform}) {
    return resolveCockpitRuntimeEnvironment(
      platform: platform,
      configuredFlutterVersion: configuration.flutterVersion,
    );
  }

  void dispose() {
    _isDisposed = true;
    final completer = _bootstrapReleaseCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
    final ownedServer = _ownedRemoteSessionServer;
    _ownedRemoteSessionServer = null;
    _rootDelegate = null;
    _rootContextProvider = null;
    _repaintBoundaryKeyProvider = null;
    if (ownedServer != null) {
      unawaited(ownedServer.close());
    }
    final observer = networkObserver;
    if (observer is CockpitHttpNetworkObserver) {
      observer.world = null;
      observer.wsWorld = null;
      observer.excludedLoopbackPort = null;
    }
    if (_installedGlobalNetworkOverride ||
        identical(currentCockpitHttpOverrides(), networkObserver)) {
      restoreCockpitHttpOverrides(_previousHttpOverrides);
      _installedGlobalNetworkOverride = false;
    }
    extensionRegistry.removeListener(_syncExtensionWorldTransports);
    _registeredExtensionTransports.clear();
    _configExtensionDisposers.clear();
    unawaited(extensionRegistry.dispose());
    unawaited(
      _worldController.dispose().catchError((Object error, StackTrace _) {
        debugPrint(
          'flutter_cockpit could not dispose world controller: $error',
        );
      }),
    );
    currentRouteName.dispose();
    for (final observer in _navigatorObservers) {
      observer.detach();
    }
    _navigatorObservers.clear();
    _navigatorActivity.clear();
    for (final entry in _routeTransitionListeners.entries) {
      final animation = entry.key is ModalRoute<dynamic>
          ? (entry.key as ModalRoute<dynamic>).animation
          : null;
      animation?.removeStatusListener(entry.value);
    }
    _routeTransitionListeners.clear();
    _isRouteTransitioning = false;
    _pendingNavigatorRoute = null;
    _hasPendingNavigatorRoute = false;
    _pendingNavigatorPublicationScheduled = false;
    _pendingNavigatorPublicationAttempts = 0;
    for (final binding in _routeInformationBindings.toList()) {
      binding.dispose();
    }
    _routeInformationBindings.clear();
    final activeRecording = _activeRecordingSession;
    final activeFramePump = _activeRecordingFramePump;
    final inFlightRecordingStop = _recordingStop;
    _activeRecordingSession = null;
    _activeRecordingFramePump = null;
    _recordingStop = null;
    activeFramePump?.cancel();
    if (activeRecording != null && inFlightRecordingStop == null) {
      final recorder = nativeRecording;
      unawaited(
        Future<void>.sync(
          () => recorder.stopRecording(session: activeRecording),
        ).catchError((Object _, StackTrace _) {}),
      );
    }
    final activePluginCapture = _activePerformancePluginCapture;
    _activePerformancePluginCapture = null;
    if (activePluginCapture != null && activePluginCapture.isRunning) {
      activePluginCapture.endWindow();
      unawaited(
        activePluginCapture.stop().then<void>(
          (_) {},
          onError: (Object _, StackTrace _) {},
        ),
      );
    }
    _activePerformanceSession = null;
    rebuildTracker?.dispose();
    runtimeObserver?.dispose();
    performanceCollector.dispose();
  }

  void updateConfiguration(FlutterCockpitConfiguration nextConfiguration) {
    if (_isDisposed) {
      return;
    }

    final previousConfiguration = _configuration;
    final previousRuntimeObserverConfig =
        previousConfiguration.runtimeObserverConfiguration;
    final previousDiagnostics = previousConfiguration.diagnostics;

    final previousInitialRouteName = _normalizeConfiguredRouteName(
      previousConfiguration.initialRouteName,
    );
    final nextInitialRouteName = _normalizeConfiguredRouteName(
      nextConfiguration.initialRouteName,
    );
    if (currentRouteName.value == previousInitialRouteName &&
        nextInitialRouteName != currentRouteName.value) {
      _applyRouteName(nextInitialRouteName);
    }

    _reconfigureNetworkObserver(previousConfiguration, nextConfiguration);
    _reconfigureWorldFixtures(previousConfiguration, nextConfiguration);
    _reconfigureExtensions(previousConfiguration, nextConfiguration);
    _reconfigureWorldRestart(previousConfiguration, nextConfiguration);
    _reconfigureRuntimeObserver(
      previousConfig: previousRuntimeObserverConfig,
      nextConfiguration: nextConfiguration,
    );
    _reconfigureRebuildTracker(
      previousDiagnostics: previousDiagnostics,
      nextDiagnostics: nextConfiguration.diagnostics,
    );
    _reconfigureRuntimeReferences(nextConfiguration);
    performancePlugins.replace(nextConfiguration.performancePlugins);
    final nextPerformance = nextConfiguration.performanceCollector;
    if (nextPerformance != null &&
        !identical(nextPerformance, performanceCollector)) {
      if (!performanceCollector.isRunning) {
        performanceCollector.dispose();
        performanceCollector = nextPerformance;
      } else {
        nextPerformance.dispose();
      }
    }

    _configuration = nextConfiguration.copyWith(
      registry: registry,
      nativeCapture: nativeCapture,
      nativeRecording: nativeRecording,
      sessionController: sessionController,
      networkObserver: networkObserver,
      runtimeObserver: runtimeObserver,
      performanceCollector: performanceCollector,
    );
    _configurationVersion += 1;
  }

  void _reconfigureRuntimeReferences(
    FlutterCockpitConfiguration nextConfiguration,
  ) {
    final nextRegistry = nextConfiguration.registry;
    if (nextRegistry != null && !identical(nextRegistry, registry)) {
      nextRegistry.routeName = currentRouteName.value;
      registry = nextRegistry;
    } else {
      registry.routeName = currentRouteName.value;
    }

    final nextSessionController = nextConfiguration.sessionController;
    if (nextSessionController != null &&
        !identical(nextSessionController, sessionController)) {
      sessionController = nextSessionController;
    }

    final nextNativeCapture = nextConfiguration.nativeCapture;
    if (nextNativeCapture != null &&
        !identical(nextNativeCapture, nativeCapture)) {
      nativeCapture = nextNativeCapture;
    }

    final nextNativeRecording = nextConfiguration.nativeRecording;
    if (nextNativeRecording != null &&
        !identical(nextNativeRecording, nativeRecording)) {
      if (_recordingStarting ||
          _activeRecordingSession != null ||
          _recordingStop != null) {
        throw StateError(
          'Native recording cannot be reconfigured while recording is active.',
        );
      }
      nativeRecording = nextNativeRecording;
    }
  }

  void _installNetworkOverridesIfEnabled() {
    final observer = networkObserver;
    if (observer is! CockpitHttpNetworkObserver) {
      return;
    }
    if (!kIsWeb) {
      observer.world = _httpWorldTransport;
      observer.wsWorld = wsWorldTransport;
    }
    observer.excludedLoopbackPort = _remoteSessionPort;
    _previousHttpOverrides = installCockpitHttpOverrides(observer);
    _installedGlobalNetworkOverride = true;
  }

  void _reconfigureNetworkObserver(
    FlutterCockpitConfiguration previousConfiguration,
    FlutterCockpitConfiguration nextConfiguration,
  ) {
    // Keep the live observer instance when config is unchanged so active Dio
    // HttpClients are never stranded across unrelated configuration updates.
    if (nextConfiguration.networkObserver == null &&
        previousConfiguration.networkObserver == null &&
        networkObserver is CockpitHttpNetworkObserver &&
        previousConfiguration.httpNetworkObserver ==
            nextConfiguration.httpNetworkObserver) {
      return;
    }

    final nextObserver =
        nextConfiguration.networkObserver ??
        _buildHttpNetworkObserver(nextConfiguration.httpNetworkObserver);
    if (identical(networkObserver, nextObserver)) {
      return;
    }

    final oldObserver = networkObserver;
    if (oldObserver is CockpitHttpNetworkObserver) {
      oldObserver.world = null;
      oldObserver.wsWorld = null;
      oldObserver.excludedLoopbackPort = null;
    }

    if (_installedGlobalNetworkOverride ||
        identical(currentCockpitHttpOverrides(), networkObserver)) {
      restoreCockpitHttpOverrides(_previousHttpOverrides);
      _installedGlobalNetworkOverride = false;
    }

    networkObserver = nextObserver;
    _syncHttpWorldTransports();
    _installNetworkOverridesIfEnabled();
  }

  void _reconfigureRuntimeObserver({
    required CockpitRuntimeObserverConfiguration previousConfig,
    required FlutterCockpitConfiguration nextConfiguration,
  }) {
    if (nextConfiguration.runtimeObserver != null) {
      if (!identical(runtimeObserver, nextConfiguration.runtimeObserver)) {
        runtimeObserver?.dispose();
      }
      runtimeObserver = nextConfiguration.runtimeObserver;
      return;
    }

    final nextConfig = nextConfiguration.runtimeObserverConfiguration;
    if (previousConfig == nextConfig) {
      return;
    }

    runtimeObserver?.dispose();
    runtimeObserver = nextConfig.enabled
        ? nextConfig.buildObserver(
            routeNameProvider: () => currentRouteName.value,
            onCriticalEvent: _recordCriticalRuntimeEvent,
          )
        : null;
  }

  void _reconfigureRebuildTracker({
    required CockpitDiagnosticsConfig previousDiagnostics,
    required CockpitDiagnosticsConfig nextDiagnostics,
  }) {
    final changed =
        previousDiagnostics.enableRebuildTracking !=
            nextDiagnostics.enableRebuildTracking ||
        previousDiagnostics.maxTrackedRebuildEntries !=
            nextDiagnostics.maxTrackedRebuildEntries;
    if (!changed) {
      return;
    }

    rebuildTracker?.dispose();
    rebuildTracker = nextDiagnostics.enableRebuildTracking
        ? CockpitRebuildTracker(
            routeNameProvider: () => currentRouteName.value,
            maxTrackedEntries: nextDiagnostics.maxTrackedRebuildEntries,
          )
        : null;
  }

  void _setRouteName(Route<dynamic>? route) {
    if (_isDisposed) {
      return;
    }
    final nextRouteName = _normalizeObservedRouteName(route?.settings.name);
    if (currentRouteName.value == nextRouteName &&
        registry.routeName == nextRouteName) {
      return;
    }

    _setRouteNameValue(nextRouteName);
  }

  /// Binds a Flutter [RouteInformationProvider] without depending on a
  /// particular router package. This also covers go_router's public provider.
  ///
  /// The returned callback releases this caller's binding. Calling it more
  /// than once is harmless.
  VoidCallback bindRouteInformationProvider(RouteInformationProvider provider) {
    if (_isDisposed) {
      return () {};
    }
    for (final binding in _routeInformationBindings) {
      if (identical(binding.provider, provider)) {
        binding.retain();
        return _routeInformationReleaseCallback(binding);
      }
    }

    final binding = _FlutterCockpitRouteInformationBinding(
      provider: provider,
      onChanged: _setRouteInformation,
    );
    _routeInformationBindings.add(binding);
    binding.retain();
    return _routeInformationReleaseCallback(binding);
  }

  VoidCallback _routeInformationReleaseCallback(
    _FlutterCockpitRouteInformationBinding binding,
  ) {
    var released = false;
    return () {
      if (released) {
        return;
      }
      released = true;
      if (binding.release()) {
        _routeInformationBindings.remove(binding);
      }
    };
  }

  void _setRouteInformation(RouteInformation information) {
    if (_isDisposed) {
      return;
    }
    _clearPendingNavigatorRoute();
    final trimmedRouteName = information.uri.toString().trim();
    final routeName = trimmedRouteName.isEmpty
        ? _normalizeConfiguredRouteName(configuration.initialRouteName)
        : trimmedRouteName;
    if (_lastRouteInformationName == routeName &&
        _discoveredRouteName != null &&
        _discoveredRouteName != routeName &&
        currentRouteName.value == _discoveredRouteName) {
      return;
    }
    _lastRouteInformationName = routeName;
    _discoveredRouteName = null;
    _setRouteNameValue(routeName);
  }

  void _setRouteNameValue(String routeName) {
    if (SchedulerBinding.instance.schedulerPhase !=
        SchedulerPhase.persistentCallbacks) {
      _routeNameUpdateGeneration++;
      _applyRouteName(routeName);
      return;
    }

    final generation = ++_routeNameUpdateGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_isDisposed || generation != _routeNameUpdateGeneration) {
        return;
      }
      _applyRouteName(routeName);
    });
  }

  NavigatorObserver createNavigatorObserver() {
    _pruneDisposedNavigatorObservers();
    final observer = _FlutterCockpitNavigatorObserver(
      onRouteChanged: _handleNavigatorRouteChanged,
      onRouteRemoved: _untrackRouteTransition,
    );
    _navigatorObservers.add(observer);
    _navigatorActivity[observer] = 0;
    return observer;
  }

  /// Unregisters a nested observer created by [createNavigatorObserver],
  /// removing any tracked routes and transition listeners owned by it.
  bool unregisterNavigatorObserver(NavigatorObserver observer) {
    if (observer is! _FlutterCockpitNavigatorObserver ||
        identical(observer, navigatorObserver)) {
      return false;
    }
    final removed = _navigatorObservers.remove(observer);
    _navigatorActivity.remove(observer);
    if (!removed) {
      return false;
    }
    final routes = observer.detach();
    for (final route in routes) {
      _untrackRouteTransition(route);
    }
    _pruneDetachedRouteTransitions();
    return true;
  }

  void _pruneDisposedNavigatorObservers() {
    final disposedObservers = <_FlutterCockpitNavigatorObserver>[];
    for (final observer in _navigatorObservers) {
      if (_isPrimaryNavigatorObserver(observer)) {
        continue;
      }
      if (observer.isNavigatorDisposed) {
        disposedObservers.add(observer);
      }
    }
    for (final observer in disposedObservers) {
      _navigatorObservers.remove(observer);
      _navigatorActivity.remove(observer);
      final routes = observer.detach();
      for (final route in routes) {
        _untrackRouteTransition(route);
      }
    }
    _pruneDetachedRouteTransitions();
  }

  bool _isPrimaryNavigatorObserver(_FlutterCockpitNavigatorObserver observer) =>
      identical(observer, _primaryNavigatorObserver);

  void _pruneDetachedRouteTransitions() {
    if (_routeTransitionListeners.isEmpty) {
      return;
    }
    final staleRoutes = <Route<dynamic>>[];
    for (final route in _routeTransitionListeners.keys) {
      final navigator = route.navigator;
      final animation = route is ModalRoute<dynamic> ? route.animation : null;
      final isOffstageMeasurement =
          route is ModalRoute<dynamic> &&
          route.offstage &&
          route.isActive &&
          route.isCurrent;
      final finished =
          !isOffstageMeasurement &&
          (animation == null ||
              animation.status == AnimationStatus.completed ||
              animation.status == AnimationStatus.dismissed);
      if (navigator == null || !navigator.mounted || finished) {
        staleRoutes.add(route);
      }
    }
    for (final route in staleRoutes) {
      _untrackRouteTransition(route);
    }
  }

  Route<dynamic>? _mostRecentObservedRoute() {
    _pruneDisposedNavigatorObservers();
    Route<dynamic>? fallback;
    var fallbackActivity = -1;
    for (final candidate in _navigatorObservers) {
      final candidateRoute = candidate.effectiveNamedRoute;
      final candidateActivity = _navigatorActivity[candidate] ?? 0;
      if (candidateRoute != null && candidateActivity > fallbackActivity) {
        fallback = candidateRoute;
        fallbackActivity = candidateActivity;
      }
    }
    return fallback;
  }

  void _handleNavigatorRouteChanged(
    _FlutterCockpitNavigatorObserver observer,
    Route<dynamic>? transitionRoute,
  ) {
    if (_isDisposed || !_navigatorObservers.contains(observer)) {
      return;
    }
    _pruneDisposedNavigatorObservers();
    if (!_navigatorObservers.contains(observer)) {
      return;
    }
    final nextActivity =
        _navigatorActivity.values.fold<int>(
          0,
          (maximum, value) => value > maximum ? value : maximum,
        ) +
        1;
    _navigatorActivity[observer] = nextActivity;
    _trackRouteTransition(transitionRoute);
    final nextRoute =
        observer.effectiveNamedRoute ?? _mostRecentObservedRoute();
    if (_isRouteTransitioning) {
      _pendingNavigatorRoute = nextRoute;
      _hasPendingNavigatorRoute = true;
      _pendingNavigatorPublicationAttempts = 0;
      _schedulePendingNavigatorRoutePublication();
      return;
    }
    _setRouteName(nextRoute);
  }

  void _untrackRouteTransition(Route<dynamic>? route) {
    if (route == null) {
      return;
    }
    final listener = _routeTransitionListeners.remove(route);
    if (listener != null) {
      final animation = route is ModalRoute<dynamic> ? route.animation : null;
      animation?.removeStatusListener(listener);
    }
    _isRouteTransitioning = _routeTransitionListeners.isNotEmpty;
    if (!_isRouteTransitioning && _hasPendingNavigatorRoute) {
      _publishPendingNavigatorRoute();
    }
  }

  void _trackRouteTransition(Route<dynamic>? route) {
    final animation = route is ModalRoute<dynamic> ? route.animation : null;
    if (route == null || animation == null) {
      return;
    }
    final existingListener = _routeTransitionListeners.remove(route);
    if (existingListener != null) {
      animation.removeStatusListener(existingListener);
    }
    final status = animation.status;
    if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      _isRouteTransitioning = _routeTransitionListeners.isNotEmpty;
      return;
    }

    late final AnimationStatusListener listener;
    listener = (nextStatus) {
      if (nextStatus != AnimationStatus.completed &&
          nextStatus != AnimationStatus.dismissed) {
        return;
      }
      if (route is ModalRoute<dynamic> &&
          route.offstage &&
          route.isActive &&
          route.isCurrent) {
        return;
      }
      animation.removeStatusListener(listener);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_isDisposed ||
            !identical(_routeTransitionListeners[route], listener)) {
          return;
        }
        _routeTransitionListeners.remove(route);
        _isRouteTransitioning = _routeTransitionListeners.isNotEmpty;
        if (!_isRouteTransitioning && _hasPendingNavigatorRoute) {
          _publishPendingNavigatorRoute();
        }
      });
    };
    _routeTransitionListeners[route] = listener;
    animation.addStatusListener(listener);
    _isRouteTransitioning = true;
  }

  void _schedulePendingNavigatorRoutePublication() {
    if (_pendingNavigatorPublicationScheduled) {
      return;
    }
    _pendingNavigatorPublicationScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pendingNavigatorPublicationScheduled = false;
      if (_isDisposed || !_hasPendingNavigatorRoute) {
        return;
      }
      _pruneDetachedRouteTransitions();
      if (!_isRouteTransitioning ||
          _hasVisibleTargetsForRoute(_pendingNavigatorRoute)) {
        _publishPendingNavigatorRoute();
        return;
      }
      _pendingNavigatorPublicationAttempts += 1;
      if (_pendingNavigatorPublicationAttempts <
          _maxPendingNavigatorRouteProbeFrames) {
        _schedulePendingNavigatorRoutePublication();
      }
    });
  }

  bool _hasVisibleTargetsForRoute(Route<dynamic>? route) {
    final routeName = _normalizeObservedRouteName(route?.settings.name);
    final explicitMatch = registry.registeredTargets.any(
      (target) => target.isVisible && target.routeName == routeName,
    );
    final readinessProbe = registry.discoveredTargetsReadinessProbe;
    return explicitMatch ||
        (readinessProbe != null
            ? readinessProbe(allowRouteFallback: false, routeName: routeName)
            : registry.visibleTargets.any(
                (target) => target.isVisible && target.routeName == routeName,
              ));
  }

  void _publishPendingNavigatorRoute() {
    if (_isDisposed || !_hasPendingNavigatorRoute) {
      return;
    }
    final pendingRoute = _pendingNavigatorRoute;
    _pendingNavigatorRoute = null;
    _hasPendingNavigatorRoute = false;
    _pendingNavigatorPublicationAttempts = 0;
    _setRouteName(pendingRoute);
  }

  void _applyRouteName(String routeName) {
    if (_isDisposed) {
      return;
    }
    currentRouteName.value = routeName;
    registry.routeName = routeName;
  }

  void setCurrentRouteName(String routeName) {
    if (_isDisposed) {
      return;
    }
    _clearPendingNavigatorRoute();
    _setRouteNameValue(_normalizeExplicitRouteName(routeName));
  }

  void setObservedRouteName(String? routeName) {
    if (_isDisposed) {
      return;
    }
    _clearPendingNavigatorRoute();
    _setRouteNameValue(_normalizeObservedRouteName(routeName));
  }

  /// Synchronizes a route discovered from the current widget tree.
  void setDiscoveredRouteName(String? routeName) {
    if (_isDisposed || _isRouteTransitioning) {
      return;
    }
    final normalizedRouteName = _normalizeObservedRouteName(routeName);
    if (normalizedRouteName == currentRouteName.value) {
      return;
    }
    _discoveredRouteName = normalizedRouteName;
    // Discovery runs as part of a live target read. Apply this observation
    // synchronously so an expected-route wait can consume it in the same loop.
    _applyRouteName(normalizedRouteName);
  }

  void _clearPendingNavigatorRoute() {
    _pendingNavigatorRoute = null;
    _hasPendingNavigatorRoute = false;
    _pendingNavigatorPublicationAttempts = 0;
  }

  String _normalizeObservedRouteName(String? routeName) {
    final initialRouteName = _normalizeConfiguredRouteName(
      configuration.initialRouteName,
    );
    if (routeName == null) {
      return initialRouteName;
    }
    final trimmedRouteName = routeName.trim();
    if (trimmedRouteName.isEmpty) {
      return initialRouteName;
    }
    return trimmedRouteName == '/' && initialRouteName != '/'
        ? initialRouteName
        : trimmedRouteName;
  }

  String _normalizeExplicitRouteName(String routeName) {
    final trimmedRouteName = routeName.trim();
    return trimmedRouteName.isEmpty
        ? _normalizeConfiguredRouteName(configuration.initialRouteName)
        : trimmedRouteName;
  }

  void _recordCriticalRuntimeEvent(CockpitRuntimeEvent event) {
    final observation = CockpitObservation(
      routeName: event.routeName,
      phase: CockpitObservationPhase.failure,
      interactiveElements: const <String>[],
    );
    final actionArgs = <String, Object?>{
      'eventId': event.eventId,
      'kind': event.kind.jsonValue,
      'severity': event.severity.jsonValue,
      'message': event.message,
      'routeName': event.routeName,
      'source': event.source,
      'details': event.details,
      'stackTracePreview': event.stackTracePreview,
      'stackTraceTruncated': event.stackTraceTruncated,
      'recordedAt': event.recordedAt.toUtc().toIso8601String(),
    };
    runtimeStepBuffer.recordStep(
      actionType: 'runtime_event',
      actionArgs: actionArgs,
      observation: observation,
    );
    try {
      sessionController.recordStep(
        actionType: 'runtime_event',
        actionArgs: actionArgs,
        observation: observation,
      );
    } on CockpitSessionClosedError {
      // Runtime observation must never crash the app after a session has
      // closed. Other StateErrors are real invariant bugs and stay visible.
    }
  }
}

String _recordingProbeFailureMessage(Object error) {
  return switch (error) {
    MissingPluginException(:final message?) =>
      message.isEmpty ? 'Native recording plugin is unavailable.' : message,
    MissingPluginException() => 'Native recording plugin is unavailable.',
    PlatformException(:final message?, :final code) =>
      message.isNotEmpty ? message : code,
    StateError(:final message) => message,
    _ => '$error',
  };
}

CockpitHttpNetworkObserver? _buildHttpNetworkObserver(
  CockpitHttpNetworkObserverConfiguration? configuration,
) {
  if (configuration == null) {
    return null;
  }
  return CockpitHttpNetworkObserver(
    maxRetainedEntries: configuration.maxRetainedEntries,
    maxHeaderCount: configuration.maxHeaderCount,
    maxHeaderValueLength: configuration.maxHeaderValueLength,
    maxBodyBytes: configuration.maxBodyBytes,
    captureHeaders: configuration.captureHeaders,
    captureBodies: configuration.captureBodies,
    retainCapturedBodies: configuration.retainCapturedBodies,
    maxCapturedBodyBytes: configuration.maxCapturedBodyBytes,
    maxCapturedBodyEntries: configuration.maxCapturedBodyEntries,
    redact: configuration.redact,
    maxWebSocketFrames: configuration.maxWebSocketFrames,
    maxWebSocketPreviewBytes: configuration.maxWebSocketPreviewBytes,
  );
}

/// Decodes an optional launch world JSON string.
///
/// Invalid payloads are logged and ignored so a bad define never prevents the
/// application from starting.
CockpitWorld? _decodeLaunchWorld(String source) {
  final trimmed = source.trim();
  if (trimmed.isEmpty) {
    return null;
  }
  try {
    final json = jsonDecode(trimmed);
    if (json is! Map<String, Object?>) {
      throw const FormatException('A world declaration must be a JSON object.');
    }
    return CockpitWorld.fromJson(json);
  } on FormatException catch (error) {
    debugPrint(
      'flutter_cockpit ignored the launch world definition: ${error.message}',
    );
    return null;
  }
}

bool _sameIdentityList<T>(List<T> left, List<T> right) {
  if (identical(left, right)) return true;
  if (left.length != right.length) return false;
  for (var index = 0; index < left.length; index += 1) {
    if (!identical(left[index], right[index])) return false;
  }
  return true;
}

String _normalizeConfiguredRouteName(String routeName) {
  final trimmedRouteName = routeName.trim();
  return trimmedRouteName.isEmpty ? '/' : trimmedRouteName;
}

const int _maxPendingNavigatorRouteProbeFrames = 12;

final class _FlutterCockpitNavigatorObserver extends NavigatorObserver {
  _FlutterCockpitNavigatorObserver({
    required void Function(
      _FlutterCockpitNavigatorObserver observer,
      Route<dynamic>? transitionRoute,
    )
    onRouteChanged,
    required void Function(Route<dynamic>? route) onRouteRemoved,
  }) : _onRouteChanged = onRouteChanged,
       _onRouteRemoved = onRouteRemoved;

  final void Function(
    _FlutterCockpitNavigatorObserver observer,
    Route<dynamic>? transitionRoute,
  )
  _onRouteChanged;
  final void Function(Route<dynamic>? route) _onRouteRemoved;
  final List<Route<dynamic>> _routes = <Route<dynamic>>[];
  bool _hasAttachedNavigator = false;
  bool _detached = false;

  bool get isNavigatorDisposed {
    if (navigator != null) {
      _hasAttachedNavigator = true;
      return !navigator!.mounted;
    }
    return _hasAttachedNavigator;
  }

  List<Route<dynamic>> detach() {
    _detached = true;
    final snapshot = List<Route<dynamic>>.of(_routes);
    _routes.clear();
    return snapshot;
  }

  Route<dynamic>? get currentRoute => _routes.isEmpty ? null : _routes.last;

  /// The topmost route that carries a non-empty name, or the raw top route.
  ///
  /// Overlay entries such as dialogs, menus, and bottom sheets push unnamed
  /// routes above the page they cover. The addressable page below them stays
  /// the navigator's effective route, so route naming resolves through
  /// unnamed overlays instead of reporting the launch route for every dialog.
  Route<dynamic>? get effectiveNamedRoute {
    for (final route in _routes.reversed) {
      final name = route.settings.name?.trim();
      if (name != null && name.isNotEmpty) {
        return route;
      }
    }
    return currentRoute;
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_detached) return;
    _hasAttachedNavigator = true;
    _routes.remove(route);
    _routes.add(route);
    _onRouteChanged(this, route);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_detached) return;
    _hasAttachedNavigator = true;
    _routes.remove(route);
    if (previousRoute != null && !_routes.contains(previousRoute)) {
      _routes.add(previousRoute);
    }
    _onRouteChanged(this, route);
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_detached) return;
    _hasAttachedNavigator = true;
    _routes.remove(route);
    if (previousRoute != null && !_routes.contains(previousRoute)) {
      _routes.add(previousRoute);
    }
    _onRouteRemoved(route);
    _onRouteChanged(this, null);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (_detached) return;
    _hasAttachedNavigator = true;
    if (oldRoute != null) {
      _routes.remove(oldRoute);
      _onRouteRemoved(oldRoute);
    }
    if (newRoute != null) {
      _routes.add(newRoute);
    }
    _onRouteChanged(this, newRoute);
  }
}

final class _BindingEventSink implements CockpitEventSink {
  const _BindingEventSink(this._binding);

  final FlutterCockpitBinding _binding;

  @override
  void emit(
    String name, [
    Map<String, Object?> payload = const <String, Object?>{},
  ]) {
    final observer = _binding.runtimeObserver;
    if (observer is! CockpitFlutterRuntimeObserver) {
      return;
    }
    Map<String, Object?> sanitized;
    try {
      sanitized = sanitizeCockpitExtensionPayload(
        payload,
        maxChars: _binding.extensionRegistry.maxPayloadChars,
        maxDepth: _binding.extensionRegistry.maxPayloadDepth,
      );
    } on FormatException catch (error) {
      sanitized = <String, Object?>{'payloadError': error.message};
    } on Object catch (error) {
      sanitized = <String, Object?>{'payloadError': '$error'};
    }
    observer.recordEmittedEvent(name, sanitized);
  }
}

final class _FlutterCockpitRouteInformationBinding {
  _FlutterCockpitRouteInformationBinding({
    required this.provider,
    required this.onChanged,
  });

  final RouteInformationProvider provider;
  final void Function(RouteInformation information) onChanged;
  bool _attached = false;
  int _retainCount = 0;

  void _listener() {
    onChanged(provider.value);
  }

  void retain() {
    _retainCount++;
    if (!_attached) {
      _attached = true;
      provider.addListener(_listener);
      onChanged(provider.value);
    }
  }

  bool release() {
    if (_retainCount == 0) {
      return false;
    }
    _retainCount--;
    if (_retainCount > 0) {
      return false;
    }
    dispose();
    return true;
  }

  void dispose() {
    _retainCount = 0;
    if (!_attached) {
      return;
    }
    _attached = false;
    provider.removeListener(_listener);
  }
}
