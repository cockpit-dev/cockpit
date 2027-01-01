import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';

import '../capture/cockpit_capture_kind.dart';
import '../capture/cockpit_capture_profile.dart';
import '../capture/cockpit_capture_fallback_exception.dart';
import '../capture/cockpit_capture_result.dart';
import '../control/cockpit_screenshot_request.dart';
import '../executor/cockpit_execution_cancellation_token.dart';
import '../executor/in_app/cockpit_command_context.dart';
import '../executor/in_app_cockpit_command_executor.dart';
import '../gesture/cockpit_gesture_action.dart';
import '../gesture/cockpit_gesture_engine.dart';
import '../model/cockpit_environment.dart';
import '../network/cockpit_network_query.dart';
import '../remote/cockpit_remote_bridge_protocol.dart';
import '../remote/cockpit_remote_bridge_binary_file_reader.dart';
import '../remote/cockpit_remote_session_configuration.dart';
import '../remote/cockpit_remote_session_server.dart';
import '../remote/cockpit_remote_session_status.dart';
import '../remote/cockpit_remote_session_bridge_client.dart';
import '../remote/cockpit_remote_session_endpoint_handler.dart';
import '../recording/cockpit_recording_capabilities.dart';
import '../recording/cockpit_recording_kind.dart';
import '../recording/cockpit_recording_layer.dart';
import '../recording/cockpit_recording_request.dart';
import '../recording/cockpit_recording_result.dart';
import '../recording/cockpit_recording_session.dart';
import '../recorder/cockpit_interaction_capture.dart';
import '../recorder/cockpit_interaction_recorder.dart';
import '../recorder/ui/cockpit_recorder_controller.dart';
import '../recorder/ui/cockpit_recorder_host.dart';
import '../recorder/ui/cockpit_recorder_scope.dart';
import '../world/cockpit_environment_world_transport.dart';
import 'cockpit_target_geometry_resolver.dart';
import 'cockpit_flutter_runtime_observer.dart';
import 'flutter_cockpit.dart';
import 'flutter_cockpit_binding.dart';
import 'flutter_cockpit_recorder_config.dart';
import 'cockpit_derived_app_state.dart';
import 'cockpit_tap_feedback_overlay.dart';
import 'cockpit_capabilities.dart';
import 'cockpit_native_semantics.dart';
import 'cockpit_process_id.dart';
import 'cockpit_pending_frame_waiter.dart';
import 'cockpit_native_viewport.dart';
import 'cockpit_runtime_query.dart';
import 'cockpit_remote_session_platform.dart';
import 'cockpit_runtime_tree_visibility.dart';
import 'cockpit_scroll_step_result.dart';
import 'cockpit_snapshot.dart';
import 'cockpit_snapshot_options.dart';
import 'cockpit_surface.dart';
import 'cockpit_ui_idle_waiter.dart';
import 'cockpit_visual_frame_driver.dart';

const int _routeInformationImmediateDiscoveryRetries = 4;
const Duration _routeInformationDiscoveryRetryDelay = Duration(seconds: 1);

/// Total backoff budget for timer-based route-information discovery. After
/// the immediate post-frame retries exhaust, the discovery reschedules on a
/// one-second timer — but a host that genuinely has no
/// `RouteInformationProvider` (a plain `MaterialApp`, or a headless embed)
/// would reschedule forever. Cap the total retry window at this duration so
/// the timer self-terminates instead of polling the tree every second for
/// the app's lifetime.
const Duration _routeInformationDiscoveryRetryBudget = Duration(seconds: 60);

/// Handles one app-registered action invoked through the `appAction` command.
///
/// The application decides what each named action does — applying a setting,
/// toggling a feature flag, preparing state for a test — and may return a
/// result map that is normalized, redacted, and size-bounded before it leaves
/// the app process. Handlers may be asynchronous; the command settles the UI
/// once the returned future completes.
typedef CockpitAppAction =
    FutureOr<Map<String, Object?>?> Function(
      BuildContext context,
      Map<String, Object?> arguments,
    );

final class FlutterCockpitRoot extends StatefulWidget {
  const FlutterCockpitRoot({
    required this.child,
    this.appStateProvider,
    this.appActions,
    super.key,
  });

  final Widget child;

  /// App-authored state served to `describeApp` commands on every execution
  /// surface. The application decides what to expose — feature flags,
  /// environment, account tier — and the callback runs on demand, so the
  /// value always reflects the moment the command executes. Payloads are
  /// normalized, redacted, and size-bounded before leaving the app process.
  ///
  /// These values are layered over the standard settings Cockpit derives from
  /// the widget tree (locale, brightness, theme color, text scale, platform),
  /// so app-authored keys with those names win. `describeApp` also answers
  /// with the derived settings alone when no provider is configured.
  final Map<String, Object?> Function(BuildContext context)? appStateProvider;

  /// App-registered actions served to `appAction` commands on every execution
  /// surface. Each entry maps an action name to its handler; `describeApp`
  /// reports the registered names so callers can discover what is callable.
  /// Only explicitly registered actions can be invoked — there is no generic
  /// write surface — and unknown names fail with a structured command error.
  final Map<String, CockpitAppAction>? appActions;

  @override
  State<FlutterCockpitRoot> createState() => FlutterCockpitRootState();
}

final class FlutterCockpitRootState extends State<FlutterCockpitRoot> {
  // Keep this key untyped. Flutter web hot restart can keep this State object
  // while remounting CockpitSurface from a new code generation; a typed
  // GlobalKey<CockpitSurfaceState> can then reject the fresh State by stale
  // generic type identity and make the remote bridge look ready but unusable.
  final GlobalKey _surfaceKey = GlobalKey();
  CockpitRemoteSessionServer? _remoteSessionServer;
  CockpitRemoteSessionRootDelegate? _adoptedRootDelegate;
  bool _adoptedRemoteSession = false;
  Future<void> Function()? _legacyHooksDisposer;
  BuildContext? _rootContextProvider() => mounted ? context : null;
  GlobalKey? _repaintBoundaryKeyProvider() {
    if (!mounted) {
      return null;
    }
    return _surfaceStateOrNull?.repaintBoundaryKey as GlobalKey?;
  }

  CockpitRemoteSessionBridgeClient? _remoteSessionBridgeClient;
  CockpitRemoteSessionEndpointHandler? _remoteSessionEndpointHandler;
  Future<void>? _remoteSessionStartFuture;
  InAppCockpitCommandExecutor? _cachedRemoteCommandExecutor;
  FlutterCockpitBinding? _cachedRemoteExecutorBinding;
  int _cachedRemoteExecutorVersion = -1;
  String? _cachedRemoteExecutorPlatform;
  Set<String>? _cachedRemoteExecutorActionNames;
  CockpitCapabilities? _cachedBaseCapabilities;
  bool? _cachedSemanticPlaneEnabled;
  int _remoteExecutorAllocationCount = 0;

  @visibleForTesting
  int get remoteExecutorAllocationCount => _remoteExecutorAllocationCount;
  CockpitTapFeedbackController? _tapFeedbackController;
  bool _tapFeedbackRouteListenerAttached = false;
  CockpitInteractionRecorder? _interactionRecorder;
  CockpitRecorderController? _recorderController;
  final Map<RouteInformationProvider, VoidCallback> _routeInformationUnbinders =
      <RouteInformationProvider, VoidCallback>{};
  bool _routeInformationDiscoveryScheduled = false;
  Timer? _routeInformationDiscoveryRetryTimer;
  int _routeInformationDiscoveryRetryCount = 0;
  int _routeInformationDiscoveryRetryTimerTicks = 0;
  Object? _remoteSessionStartError;
  StackTrace? _remoteSessionStartErrorStackTrace;
  bool _reportedRemoteSessionStartFailure = false;
  SemanticsHandle? _semanticsHandle;
  final CockpitNativeSemantics _nativeSemantics =
      const CockpitNativeSemantics();
  final CockpitNativeViewport _nativeViewport = const CockpitNativeViewport();

  @override
  void initState() {
    super.initState();
    FlutterCockpit.binding.setRootContextProvider(_rootContextProvider);
    FlutterCockpit.binding.setRepaintBoundaryKeyProvider(
      _repaintBoundaryKeyProvider,
    );
    _syncLegacyExtensionHooks();
    _scheduleRouteInformationDiscovery(restart: true);
    _syncTapFeedbackController();
    _syncInteractionRecorder();
    final binding = FlutterCockpit.binding;
    final configuration = binding.configuration.remoteSession;
    if (configuration != null &&
        configuration.enabled &&
        (configuration.autoStart || binding.remoteSessionBaseUri != null)) {
      _remoteSessionStartFuture = _beginRemoteSessionStart(ignoreFailure: true);
    }
  }

  @override
  void didUpdateWidget(covariant FlutterCockpitRoot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.appStateProvider, widget.appStateProvider) ||
        !identical(oldWidget.appActions, widget.appActions)) {
      _syncLegacyExtensionHooks();
    }
    _syncTapFeedbackController();
    _syncInteractionRecorder();
    _scheduleRouteInformationDiscovery(restart: true);
  }

  void _syncLegacyExtensionHooks() {
    _legacyHooksDisposer = FlutterCockpit.binding.extensionRegistry
        .registerLegacyHooks(
          appStateProvider: widget.appStateProvider,
          appActions: widget.appActions,
        );
  }

  @override
  void reassemble() {
    super.reassemble();
    FlutterCockpit.binding.runtimeObserver?.clear();
    FlutterCockpit.clearRecordedSteps();
  }

  void _scheduleRouteInformationDiscovery({bool restart = false}) {
    if (!mounted) {
      return;
    }
    if (restart) {
      _routeInformationDiscoveryRetryTimer?.cancel();
      _routeInformationDiscoveryRetryTimer = null;
      _routeInformationDiscoveryRetryCount = 0;
      _routeInformationDiscoveryRetryTimerTicks = 0;
    }
    if (_routeInformationDiscoveryScheduled) {
      return;
    }
    _routeInformationDiscoveryScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _routeInformationDiscoveryScheduled = false;
      if (!mounted) {
        return;
      }
      final providers = cockpitRouteInformationProvidersInRuntimeTree(
        context as Element,
      ).toSet();
      for (final entry in _routeInformationUnbinders.entries.toList()) {
        if (!providers.contains(entry.key)) {
          entry.value();
          _routeInformationUnbinders.remove(entry.key);
        }
      }
      for (final provider in providers) {
        _routeInformationUnbinders.putIfAbsent(
          provider,
          () => FlutterCockpit.bindRouteInformationProvider(provider),
        );
      }

      if (providers.isNotEmpty) {
        _routeInformationDiscoveryRetryTimer?.cancel();
        _routeInformationDiscoveryRetryTimer = null;
        _routeInformationDiscoveryRetryCount = 0;
        _routeInformationDiscoveryRetryTimerTicks = 0;
        return;
      }

      // A host can mount its real app subtree asynchronously (for example,
      // go_router's MaterialApp.router can appear after a delayed setState).
      // Descendant rebuilds do not invoke this State's lifecycle hooks, so a
      // single post-frame scan would miss the provider permanently. Retry a
      // few frames during startup for fast convergence, then back off while
      // still allowing a later frame to complete the discovery — but only
      // within a bounded budget so a provider-less app does not reschedule
      // the timer forever. The timer only queues a post-frame callback; it
      // never forces a new frame.
      if (_routeInformationDiscoveryRetryCount <
          _routeInformationImmediateDiscoveryRetries) {
        _routeInformationDiscoveryRetryCount++;
        _scheduleRouteInformationDiscovery();
      } else if (_routeInformationDiscoveryRetryTimer == null && mounted) {
        final maxTimerTicks =
            _routeInformationDiscoveryRetryBudget.inMicroseconds ~/
            _routeInformationDiscoveryRetryDelay.inMicroseconds;
        if (_routeInformationDiscoveryRetryTimerTicks < maxTimerTicks) {
          _routeInformationDiscoveryRetryTimerTicks += 1;
          _routeInformationDiscoveryRetryTimer = Timer(
            _routeInformationDiscoveryRetryDelay,
            () {
              _routeInformationDiscoveryRetryTimer = null;
              _scheduleRouteInformationDiscovery();
            },
          );
        }
      }
    });
  }

  CockpitSnapshot snapshot({
    CockpitSnapshotOptions options = const CockpitSnapshotOptions(),
  }) {
    final surfaceState = _requireSurfaceState();
    final snapshot = surfaceState.snapshot(options: options);
    final networkObserver = FlutterCockpit.binding.networkObserver;
    final runtimeObserver = FlutterCockpit.binding.runtimeObserver;
    return snapshot.copyWith(
      network: !options.includeNetworkActivity || networkObserver == null
          ? snapshot.network
          : networkObserver.snapshot(
              maxEntries: options.maxNetworkEntries,
              query: options.networkQuery,
            ),
      runtime: !options.includeRuntimeActivity || runtimeObserver == null
          ? snapshot.runtime
          : runtimeObserver.snapshot(
              maxEntries: options.maxRuntimeEntries,
              query: options.runtimeQuery,
            ),
    );
  }

  /// Creates the same in-app command executor used by the remote Cockpit
  /// bridge.
  ///
  /// This is intentionally exposed for development-only test adapters. It
  /// keeps Dart integration tests on the exact Element traversal, hit testing,
  /// reveal, gesture, wait, assertion, capture, and diagnostic paths used by
  /// `cockpit dev`, without requiring a loopback server or a second runner.
  InAppCockpitCommandExecutor createCommandExecutor({
    String? platform,
    String transportType = 'inAppTest',
    Future<void> Function()? postActionSettler,
    Future<void> Function(Duration duration)? waitTickHandler,
    CockpitGestureDelay? gestureDelay,
  }) {
    return _buildRemoteCommandExecutor(
      platform ??
          resolveCockpitRemoteSessionPlatform(
            isWeb: kIsWeb,
            targetPlatform: defaultTargetPlatform,
          ),
      transportType: transportType,
      postActionSettler: postActionSettler,
      waitTickHandler: waitTickHandler,
      gestureDelay: gestureDelay,
    );
  }

  /// Serves remote snapshot requests after flushing any pending frame work.
  ///
  /// This is the snapshot provider wired into the remote session endpoint. It
  /// is intentionally exposed for development-only frame-regression tests,
  /// like [createCommandExecutor].
  @visibleForTesting
  Future<CockpitSnapshot> remoteSnapshot({
    required CockpitSnapshotOptions options,
  }) async {
    final binding = WidgetsBinding.instance;
    if (_isTestBinding(binding)) {
      return snapshot(options: options);
    }
    // The visual-frame flight is shared process-wide and joined without a
    // bound of its own, so a flight parked on a frame a wedged engine will
    // never produce must not park the snapshot behind it.
    String? degradationReason;
    try {
      await ensureCockpitVisualFrame(
        platform: resolveCockpitRemoteSessionPlatform(
          isWeb: kIsWeb,
          targetPlatform: defaultTargetPlatform,
        ),
      ).timeout(const Duration(milliseconds: 750));
    } on TimeoutException {
      degradationReason = cockpitFrameTimeoutDegradationReason;
    }
    final frameWait = await waitForPendingCockpitFrame(
      phase: binding.schedulerPhase,
      hasScheduledFrame: binding.hasScheduledFrame,
      waitForEndOfFrame: () => binding.endOfFrame,
    );
    if (frameWait == CockpitPendingFrameWaitResult.timedOut) {
      degradationReason = cockpitFrameTimeoutDegradationReason;
    }
    final currentSnapshot = snapshot(options: options);
    return currentSnapshot.copyWith(
      degradationReason: _mergeDegradationReasons(
        currentSnapshot.degradationReason,
        degradationReason,
      ),
    );
  }

  Future<bool> waitForUiIdle({
    Duration? quietWindow,
    Duration? timeout,
    bool? includeNetworkIdle,
  }) {
    final interactionPolicy =
        FlutterCockpit.binding.configuration.interactionPolicy;
    final effectiveQuietWindow =
        quietWindow ?? interactionPolicy.uiIdleQuietWindow;
    final effectiveTimeout = timeout ?? interactionPolicy.uiIdleTimeout;
    return waitForCockpitUiIdle(
      quietWindow: effectiveQuietWindow,
      timeout: effectiveTimeout,
      waitTick: (duration) => Future<void>.delayed(duration),
      waitForNetworkIdle: FlutterCockpit.binding.networkObserver?.waitForIdle,
      ensureVisualFrame: () => ensureCockpitVisualFrame(
        platform: resolveCockpitRemoteSessionPlatform(
          isWeb: kIsWeb,
          targetPlatform: defaultTargetPlatform,
        ),
      ),
      isRouteTransitioning: () => FlutterCockpit.binding.isRouteTransitioning,
      isBusy: () => FlutterCockpit.binding.extensionRegistry
          .collectBusyReasons()
          .isNotEmpty,
      maxRepeatingFrameWait: cockpitRepeatingFrameWait(
        quietWindow: effectiveQuietWindow,
        timeout: effectiveTimeout,
      ),
      includeNetworkIdle:
          includeNetworkIdle ??
          interactionPolicy.waitForNetworkIdleDuringAcceptanceCapture,
    );
  }

  Future<CockpitCaptureResult> captureScreenshot(
    CockpitScreenshotRequest request, {
    CockpitCaptureProfile? profile,
    bool? allowFallback,
    bool waitForIdle = true,
  }) async {
    final effectiveProfile =
        profile ?? request.profile ?? _defaultProfileFor(request);
    final effectiveAllowFallback = allowFallback ?? request.allowsFallback;
    final effectiveRequest = request.snapshotOptions == null
        ? request.copyWith(
            snapshotOptions: _defaultSnapshotOptionsFor(request.reason),
          )
        : request;
    final surfaceState = _requireSurfaceState();

    if (waitForIdle &&
        effectiveRequest.reason == CockpitScreenshotReason.acceptance) {
      try {
        await waitForUiIdle();
      } on Object {
        // Idle observation improves capture stability but is not a prerequisite.
      }
    }

    return FlutterCockpit.binding.environmentWorldTransport.runWithCaptureFreeze(
      () async {
        final snapshotData = effectiveRequest.includeSnapshot
            ? surfaceState.snapshot(
                options:
                    effectiveRequest.snapshotOptions ??
                    _defaultSnapshotOptionsFor(effectiveRequest.reason),
              )
            : null;

        final prefersNativeCapture = cockpitCaptureProfilePrefersNative(
          effectiveProfile,
          isWeb: kIsWeb,
          platform: defaultTargetPlatform,
        );
        // Platform-view reroute for the default chain only: `toImage` silently
        // drops native content, so when the caller left the profile unspecified,
        // allows fallback, and the running platform is a mobile one, a detected
        // PlatformViewLayer upgrades the capture into the native branch below
        // (which still checks availability and falls back to the Flutter view on
        // failure, with the platformViewExcluded annotation applied by the
        // surface capture). Explicit profiles always force the requested chain;
        // desktop and web never reroute and rely on the annotation instead.
        final preferNativeForPlatformViews =
            profile == null &&
            request.profile == null &&
            effectiveAllowFallback &&
            !prefersNativeCapture &&
            !kIsWeb &&
            switch (defaultTargetPlatform) {
              TargetPlatform.android || TargetPlatform.iOS => true,
              _ => false,
            } &&
            surfaceState.hasPlatformViewLayers() as bool;
        if (prefersNativeCapture || preferNativeForPlatformViews) {
          if (effectiveRequest.cropLocator != null) {
            if (!effectiveAllowFallback) {
              throw PlatformException(
                code: 'nativeElementCropUnavailable',
                message:
                    'Element-scoped capture requires the Flutter view capture profile.',
              );
            }
            final screenshot = await surfaceState.captureScreenshot(
              effectiveRequest,
            );
            return CockpitCaptureResult(
              screenshot: screenshot,
              requestedProfile: effectiveProfile,
              resolvedCaptureKind: CockpitCaptureKind.flutterView,
              usedFallback: true,
              degradationReason: _mergeDegradationReasons(
                'nativeElementCropUnavailable',
                screenshot.degradationReason,
              ),
            );
          }
          final nativeCaptureAvailable = await FlutterCockpit.binding
              .queryNativeCaptureAvailability();
          if (!nativeCaptureAvailable) {
            if (!effectiveAllowFallback) {
              throw PlatformException(
                code: 'nativeCaptureUnavailable',
                message: 'Native screenshot capture is unavailable.',
              );
            }
            final screenshot = await surfaceState.captureScreenshot(
              effectiveRequest,
            );
            return CockpitCaptureResult(
              screenshot: screenshot,
              requestedProfile: effectiveProfile,
              resolvedCaptureKind: CockpitCaptureKind.flutterView,
              usedFallback: true,
              degradationReason: _mergeDegradationReasons(
                'nativeCaptureUnavailable',
                screenshot.degradationReason,
              ),
            );
          }

          try {
            final screenshot = await FlutterCockpit.binding.nativeCapture
                .capture(
                  request: effectiveRequest,
                  profile: effectiveProfile,
                  snapshot: snapshotData,
                );
            return CockpitCaptureResult(
              screenshot: screenshot,
              requestedProfile: effectiveProfile,
              resolvedCaptureKind: CockpitCaptureKind.appNative,
            );
          } on Object catch (error, stackTrace) {
            if (!effectiveAllowFallback) {
              rethrow;
            }

            final CockpitCapturedScreenshot screenshot;
            try {
              screenshot = await surfaceState.captureScreenshot(
                effectiveRequest,
              );
            } on Object catch (fallbackError, fallbackStackTrace) {
              Error.throwWithStackTrace(
                CockpitCaptureFallbackException(
                  primaryError: error,
                  primaryStackTrace: stackTrace,
                  fallbackError: fallbackError,
                  fallbackStackTrace: fallbackStackTrace,
                ),
                stackTrace,
              );
            }
            return CockpitCaptureResult(
              screenshot: screenshot,
              requestedProfile: effectiveProfile,
              resolvedCaptureKind: CockpitCaptureKind.flutterView,
              usedFallback: true,
              degradationReason: _mergeDegradationReasons(
                _captureFailureReason(error),
                screenshot.degradationReason,
              ),
            );
          }
        }

        final screenshot = await surfaceState.captureScreenshot(
          effectiveRequest,
        );
        return CockpitCaptureResult(
          screenshot: screenshot,
          requestedProfile: effectiveProfile,
          resolvedCaptureKind: CockpitCaptureKind.flutterView,
          degradationReason: screenshot.degradationReason,
        );
      },
    );
  }

  String? _mergeDegradationReasons(String? primary, String? secondary) {
    if (primary == null || primary.isEmpty) return secondary;
    if (secondary == null || secondary.isEmpty || primary == secondary) {
      return primary;
    }
    return '$primary; $secondary';
  }

  String _captureFailureReason(Object error) {
    return switch (error) {
      PlatformException(:final code, :final message) => message ?? code,
      MissingPluginException(:final message) =>
        message ?? 'nativePluginMissing',
      _ => error.toString(),
    };
  }

  Future<CockpitRecordingCapabilities> queryRecordingCapabilities() {
    return FlutterCockpit.binding.queryRecordingCapabilities();
  }

  Future<CockpitRecordingSession> startRecording(
    CockpitRecordingRequest request,
  ) {
    return FlutterCockpit.binding.startRecording(request);
  }

  Future<CockpitRecordingResult> stopRecording() {
    return FlutterCockpit.binding.stopRecording();
  }

  Future<CockpitPerformanceCaptureSession> startPerformance(
    CockpitPerformanceCaptureRequest request,
  ) {
    return FlutterCockpit.binding.startPerformance(request);
  }

  Future<CockpitPerformanceReport> stopPerformance() {
    return FlutterCockpit.binding.stopPerformance();
  }

  /// Resizes the native viewport when the current platform exposes that
  /// capability. The result reports an unavailable capability instead of
  /// pretending that the logical size changed.
  Future<CockpitViewportResizeResult> resizeViewport(
    CockpitViewportResizeRequest request,
  ) {
    return _resizeRemoteViewport(request);
  }

  Future<void> performGesture(CockpitGestureAction action) {
    final surfaceState = _requireSurfaceState();
    return surfaceState.performGesture(action);
  }

  Uri? get remoteSessionBaseUri =>
      _remoteSessionServer?.baseUri ??
      _remoteSessionBridgeClient?.publicBaseUri;

  Future<Uri?> waitForRemoteSession() async {
    await _ensureRemoteSessionStarted();
    return remoteSessionBaseUri;
  }

  Future<CockpitRemoteSessionStatus> remoteSessionStatus() {
    return _withRemoteSessionStarted(_buildRemoteSessionStatus);
  }

  dynamic get _surfaceStateOrNull => _surfaceKey.currentState;

  dynamic _requireSurfaceState() {
    final surfaceState = _surfaceStateOrNull;
    if (surfaceState == null) {
      throw StateError('FlutterCockpitRoot is not mounted.');
    }
    return surfaceState;
  }

  @override
  void dispose() {
    _routeInformationDiscoveryRetryTimer?.cancel();
    _routeInformationDiscoveryRetryTimer = null;
    for (final unbind in _routeInformationUnbinders.values) {
      unbind();
    }
    _routeInformationUnbinders.clear();
    FlutterCockpit.binding.clearRootContextProvider(_rootContextProvider);
    FlutterCockpit.binding.clearRepaintBoundaryKeyProvider(
      _repaintBoundaryKeyProvider,
    );
    final legacyDisposer = _legacyHooksDisposer;
    _legacyHooksDisposer = null;
    if (legacyDisposer != null) {
      unawaited(legacyDisposer());
    }
    final adoptedDelegate = _adoptedRootDelegate;
    if (_adoptedRemoteSession && adoptedDelegate != null) {
      FlutterCockpit.binding.detachRemoteSessionRoot(adoptedDelegate);
    } else {
      unawaited(_remoteSessionServer?.close());
      FlutterCockpit.binding.setRemoteSessionPort(null);
    }
    unawaited(_remoteSessionBridgeClient?.close());
    unawaited(_remoteSessionEndpointHandler?.close());
    _adoptedRootDelegate = null;
    _adoptedRemoteSession = false;
    _remoteSessionServer = null;
    _remoteSessionBridgeClient = null;
    _remoteSessionEndpointHandler = null;
    _cachedRemoteCommandExecutor = null;
    _cachedRemoteExecutorBinding = null;
    _cachedBaseCapabilities = null;
    unawaited(_nativeSemantics.disable().catchError((_) {}));
    _semanticsHandle?.dispose();
    _tapFeedbackController?.dispose();
    _recorderController?.dispose();
    _recorderController = null;
    _interactionRecorder?.dispose();
    _interactionRecorder = null;
    super.dispose();
  }

  /// The interaction recorder owned by this root, or `null` when the
  /// recorder is disabled in configuration. Exposed as the mounting seam for
  /// the recorder HUD host, which a later phase adds beside the capture
  /// subtree.
  CockpitInteractionRecorder? get interactionRecorder => _interactionRecorder;

  /// The panel-facing controller over [interactionRecorder], or `null` when
  /// the recorder is disabled. Provided to widget subtrees through
  /// [CockpitRecorderScope].
  CockpitRecorderController? get recorderController => _recorderController;

  @override
  Widget build(BuildContext context) {
    final binding = FlutterCockpit.binding;
    return CockpitEnvironmentScope(
      transport: binding.environmentWorldTransport,
      child: ValueListenableBuilder<String>(
        valueListenable: binding.currentRouteName,
        builder: (context, routeName, child) {
          final surface = CockpitSurface(
            key: _surfaceKey,
            routeName: routeName,
            registry: binding.registry,
            gestureDelay: binding.configuration.gestureDelay,
            discoveryPolicy: binding.configuration.discoveryPolicy,
            rebuildTracker: binding.rebuildTracker,
            tapFeedbackController: _tapFeedbackController,
            extensionRegistry: binding.extensionRegistry,
            child: child ?? const SizedBox.shrink(),
          );
          // The capture layer wraps the surface so its translucent Listener is
          // an ancestor of every app hit; the recorder HUD host mounts as a
          // later Stack sibling above both, keeping its taps out of the
          // recorded stream and out of the surface repaint boundary.
          final interactionRecorder = _interactionRecorder;
          final observedSurface = interactionRecorder == null
              ? surface
              : CockpitInteractionCapture(
                  recorder: interactionRecorder,
                  registry: binding.registry,
                  routeName: routeName,
                  defaults: binding.configuration.recorder.defaults,
                  child: surface,
                );
          final tapFeedbackController = _tapFeedbackController;
          final recorderController = _recorderController;
          final recorderConfiguration = binding.configuration.recorder;
          // Host modes guest and headless mount no HUD: apps embed
          // CockpitRecorderPanel themselves or drive the recorder through
          // commands only, while the scope below still provides the
          // controller.
          final recorderHost =
              recorderController != null &&
                  recorderConfiguration.host ==
                      CockpitRecorderHostMode.floatingBall
              ? CockpitRecorderHost(controller: recorderController)
              : null;
          if (tapFeedbackController == null &&
              interactionRecorder == null &&
              recorderHost == null) {
            return observedSurface;
          }
          Widget content = Stack(
            // Non-directional alignment: the root sits above the app's
            // MaterialApp, so no Directionality ancestor exists here, and all
            // children fill the stack anyway.
            alignment: Alignment.topLeft,
            fit: StackFit.expand,
            children: <Widget>[
              observedSurface,
              if (tapFeedbackController != null)
                Positioned.fill(
                  child: CockpitTapFeedbackOverlay(
                    controller: tapFeedbackController,
                  ),
                ),
              if (recorderHost != null) Positioned.fill(child: recorderHost),
            ],
          );
          // The scope wraps the whole Stack so both the app (an embedded panel
          // needs the controller) and the HUD host resolve the same scope.
          if (recorderController == null) {
            return content;
          }
          return CockpitRecorderScope(
            controller: recorderController,
            child: content,
          );
        },
        child: widget.child,
      ),
    );
  }

  void _syncInteractionRecorder() {
    // The build-mode guard at initialization already rejects an enabled
    // recorder in release builds; the mode check here keeps release disabled
    // even for configurations injected after initialization.
    final shouldEnable =
        FlutterCockpit.binding.configuration.recorder.enabled && !kReleaseMode;
    if (shouldEnable) {
      if (_interactionRecorder == null) {
        _interactionRecorder = CockpitInteractionRecorder(
          registry: FlutterCockpit.binding.registry,
          // Recorded route changes act as navigation sync points during
          // replay: they need the live route to await the destination the
          // flow documented.
          routeNameProvider: () =>
              FlutterCockpit.binding.currentRouteName.value,
          // Reveal swipes replay from recorded press coordinates, so the
          // internal gesture engine needs the live viewport to resolve
          // that point into gesture geometry.
          viewportGeometryProvider: () {
            final surfaceContext = _surfaceKey.currentContext;
            return surfaceContext is Element
                ? CockpitTargetGeometryResolver.maybeFromViewport(
                    surfaceContext,
                  )
                : null;
          },
          // Replay settles through the root's idle wait (network-aware)
          // rather than the recorder's scheduler-only default. That wait is
          // a no-op under a Flutter test binding by design, so pump the
          // binding's frame queue first — otherwise replay resolves steps
          // against routes the replayed gestures pushed but never rendered.
          // Production bindings have nothing to pump, so only the network
          // wait runs there.
          waitForIdle:
              ({
                required Duration quietWindow,
                required Duration timeout,
              }) async {
                await settleCockpitTestBindingFrames(timeout: timeout);
                return waitForUiIdle(
                  quietWindow: quietWindow,
                  timeout: timeout,
                );
              },
        );
        _recorderController = CockpitRecorderController(
          recorder: _interactionRecorder!,
        );
      }
      return;
    }
    _recorderController?.dispose();
    _recorderController = null;
    _interactionRecorder?.dispose();
    _interactionRecorder = null;
  }

  void _recordBackStep(String previousRouteName) {
    final recorder = _interactionRecorder;
    if (recorder == null ||
        recorder.phase != CockpitRecorderPhase.recording ||
        recorder.isReplaying) {
      return;
    }
    recorder.recordInteractionStep(
      CockpitInteractionStep(
        stepId: 'pending',
        kind: CockpitInteractionStepKind.back,
        routeName: previousRouteName,
        phase: CockpitRecorderPhase.recording,
        recordedAt: DateTime.now(),
      ),
    );
  }

  void _syncTapFeedbackController() {
    final shouldEnable =
        kDebugMode &&
        FlutterCockpit.binding.configuration.diagnostics.enableTapFeedback;
    if (shouldEnable) {
      final controller = _tapFeedbackController ??=
          CockpitTapFeedbackController();
      if (!_tapFeedbackRouteListenerAttached) {
        FlutterCockpit.binding.currentRouteName.addListener(controller.clear);
        _tapFeedbackRouteListenerAttached = true;
      }
      return;
    }
    final controller = _tapFeedbackController;
    if (controller != null && _tapFeedbackRouteListenerAttached) {
      FlutterCockpit.binding.currentRouteName.removeListener(controller.clear);
      _tapFeedbackRouteListenerAttached = false;
    }
    _tapFeedbackController?.dispose();
    _tapFeedbackController = null;
  }

  CockpitCaptureProfile _defaultProfileFor(CockpitScreenshotRequest request) {
    return request.reason == CockpitScreenshotReason.acceptance
        ? CockpitCaptureProfile.acceptance
        : CockpitCaptureProfile.diagnostic;
  }

  CockpitSnapshotOptions _defaultSnapshotOptionsFor(
    CockpitScreenshotReason reason,
  ) {
    return switch (reason) {
      CockpitScreenshotReason.assertionFailure =>
        const CockpitSnapshotOptions.investigate(),
      CockpitScreenshotReason.baseline =>
        const CockpitSnapshotOptions.baseline(),
      CockpitScreenshotReason.acceptance =>
        const CockpitSnapshotOptions.investigate(),
      CockpitScreenshotReason.beforeAction ||
      CockpitScreenshotReason.afterAction =>
        const CockpitSnapshotOptions.live(),
    };
  }

  InAppCockpitCommandExecutor _buildRemoteCommandExecutor(
    String platform, {
    String transportType = 'remoteHttp',
    Future<void> Function()? postActionSettler,
    Future<void> Function(Duration duration)? waitTickHandler,
    CockpitGestureDelay? gestureDelay,
  }) {
    late final InAppCockpitCommandExecutor executor;
    executor = InAppCockpitCommandExecutor(
      registry: FlutterCockpit.binding.registry,
      captureHandler: (request) =>
          captureScreenshot(request, waitForIdle: false),
      snapshotProvider: snapshot,
      locatorProbe: (locator, {requiredCommand}) {
        final surface = _surfaceStateOrNull;
        return surface == null
            ? FlutterCockpit.binding.registry.resolve(
                locator,
                requiredCommand: requiredCommand,
              )
            : surface.probeVisibleLocator(
                locator,
                requiredCommand: requiredCommand,
              );
      },
      routeNameSynchronizer: FlutterCockpit.binding.setDiscoveredRouteName,
      scrollStepProbesTarget: true,
      scrollStepHandler:
          ({
            required reverse,
            required viewportFraction,
            scrollableKey,
            targetLocator,
            scrollableLocator,
            required duration,
            required gestureProfile,
            required continuous,
            required postScrollEnsureVisible,
          }) async {
            final surfaceState = _surfaceStateOrNull;
            if (surfaceState == null) {
              return const CockpitScrollStepResult(didScroll: false);
            }
            final result = await surfaceState.scrollByViewport(
              reverse: reverse,
              viewportFraction: viewportFraction,
              scrollableKey: scrollableKey,
              targetLocator: targetLocator,
              scrollableLocator: scrollableLocator,
              duration: duration,
              gestureProfile: gestureProfile,
              continuous: continuous,
              postScrollEnsureVisible: postScrollEnsureVisible,
              cancellationToken: executor.activeCancellationToken,
            );
            // Test bindings do not expose a live endOfFrame future. The
            // injected settler is the authoritative frame pump for lazy
            // children after jumpTo/gesture scrolling.
            if (postActionSettler != null && result.didScroll) {
              await postActionSettler();
            }
            return result;
          },
      ensureVisibleHandler:
          ({
            required locator,
            required duration,
            required alignment,
            required padding,
            required offset,
          }) {
            final surfaceState = _surfaceStateOrNull;
            if (surfaceState == null) {
              return Future<bool>.value(false);
            }
            return surfaceState.ensureLocatorVisible(
              locator,
              duration: duration,
              alignment: alignment,
              padding: padding,
              offset: offset,
            );
          },
      gestureHandler: (action) {
        final surfaceState = _surfaceStateOrNull;
        if (surfaceState == null) {
          return Future<void>.error(
            StateError('FlutterCockpitRoot surface is not mounted.'),
          );
        }
        return surfaceState.performGesture(
          action,
          delay: gestureDelay,
          cancellationToken: executor.activeCancellationToken,
        );
      },
      clearNetworkActivityHandler:
          FlutterCockpit.binding.networkObserver == null
          ? null
          : () {
              FlutterCockpit.binding.networkObserver?.clear();
            },
      waitForNetworkIdleHandler: FlutterCockpit.binding.networkObserver == null
          ? null
          : ({required quietWindow, required timeout}) {
              return FlutterCockpit.binding.networkObserver?.waitForIdle(
                    quietWindow: quietWindow,
                    timeout: timeout,
                  ) ??
                  Future<bool>.value(true);
            },
      postActionSettler: postActionSettler,
      waitTickHandler:
          waitTickHandler ??
          (FlutterCockpit.binding.configuration.gestureDelay == null
              ? null
              : (duration) {
                  final delay =
                      FlutterCockpit.binding.configuration.gestureDelay;
                  return delay != null
                      ? delay(duration)
                      : Future<void>.delayed(duration);
                }),
      interactionPolicy: FlutterCockpit.binding.configuration.interactionPolicy,
      isRecordingActive: () =>
          FlutterCockpit.binding.activeRecordingSession != null,
      interactionRecorderActive: () =>
          _interactionRecorder?.phase == CockpitRecorderPhase.recording,
      backNavigationHandler: () async {
        final previousRouteName = FlutterCockpit.binding.currentRouteName.value;
        var didHandle = false;
        if (mounted &&
            await cockpitMaybePopCurrentNavigator(context as Element)) {
          didHandle = true;
        } else {
          final navigator = FlutterCockpit.binding.navigatorObserver.navigator;
          if (navigator != null && navigator.mounted) {
            didHandle = await navigator.maybePop();
          }
        }
        if (didHandle) {
          _recordBackStep(previousRouteName);
        }
        return didHandle;
      },
      dismissActionResolver: () => _surfaceStateOrNull?.resolveDismissAction(),
      appStateProvider: _rootAppStateProvider,
      appActions: _rootAppActions,
      extensionRegistry: FlutterCockpit.binding.extensionRegistry,
      runtimeObserver: FlutterCockpit.binding.runtimeObserver,
      rootContextProvider: _rootContextProvider,
      platform: platform,
      transportType: transportType,
    );
    return executor;
  }

  /// Bridges the widget-level provider, which wants a [BuildContext], into the
  /// context-free executor signature. The callback runs on the root State's
  /// context on demand, never cached, so it observes the app state at command
  /// time.
  ///
  /// The payload always carries the standard settings derived from the widget
  /// tree (locale, effective brightness, theme color, text scale, platform);
  /// values from the app's [FlutterCockpitRoot.appStateProvider] are layered
  /// on top, so app-authored keys win.
  CockpitAppStateProvider get _rootAppStateProvider {
    return () {
      final derived = cockpitDerivedAppState(context as Element);
      final provider = widget.appStateProvider;
      if (provider == null) return derived;
      return <String, Object?>{...derived, ...provider(context)};
    };
  }

  /// Bridges the widget-level action handlers, which want a [BuildContext],
  /// into the context-free executor registry. Invocations resolve through
  /// `widget.appActions` on demand, so a rebuilt registration map keeps
  /// serving current handlers under the names captured at executor creation.
  Map<String, CockpitAppActionHandler>? get _rootAppActions {
    final actions = widget.appActions;
    if (actions == null || actions.isEmpty) return null;
    return <String, CockpitAppActionHandler>{
      for (final name in actions.keys)
        name: (arguments) {
          final handler = widget.appActions?[name];
          if (handler == null) {
            throw StateError('Action "$name" is no longer registered.');
          }
          return handler(context, arguments);
        },
    };
  }

  InAppCockpitCommandExecutor _resolveRemoteCommandExecutor(String platform) {
    final binding = FlutterCockpit.binding;
    final version = binding.configurationVersion;
    final currentActionNames = widget.appActions?.keys.toSet();
    final existing = _cachedRemoteCommandExecutor;
    if (existing != null &&
        identical(_cachedRemoteExecutorBinding, binding) &&
        _cachedRemoteExecutorVersion == version &&
        _cachedRemoteExecutorPlatform == platform &&
        setEquals(_cachedRemoteExecutorActionNames, currentActionNames)) {
      return existing;
    }
    _remoteExecutorAllocationCount += 1;
    final executor = _buildRemoteCommandExecutor(platform);
    _cachedRemoteCommandExecutor = executor;
    _cachedRemoteExecutorBinding = binding;
    _cachedRemoteExecutorVersion = version;
    _cachedRemoteExecutorPlatform = platform;
    _cachedRemoteExecutorActionNames = currentActionNames;
    _cachedBaseCapabilities = null;
    _cachedSemanticPlaneEnabled = null;
    return executor;
  }

  Future<CockpitCapabilities> _remoteBaseCapabilities(String platform) async {
    final executor = _resolveRemoteCommandExecutor(platform);
    final semanticsEnabled = kReleaseMode ? _isSemanticsEnabled() : true;
    final cached = _cachedBaseCapabilities;
    if (cached != null && _cachedSemanticPlaneEnabled == semanticsEnabled) {
      return cached;
    }
    final capabilities = await executor.describeCapabilities();
    _cachedBaseCapabilities = capabilities;
    _cachedSemanticPlaneEnabled = semanticsEnabled;
    return capabilities;
  }

  bool _isSemanticsEnabled() {
    try {
      return SemanticsBinding.instance.semanticsEnabled;
    } on Object {
      return false;
    }
  }

  Future<void> _startRemoteSessionIfEnabled() async {
    final configuration = FlutterCockpit.binding.configuration.remoteSession;
    if (configuration == null || !configuration.enabled) {
      return;
    }
    if (_remoteSessionServer != null || _remoteSessionBridgeClient != null) {
      return;
    }

    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS) {
      try {
        await _nativeSemantics.enable();
      } on Object catch (error) {
        final message =
            'flutter_cockpit could not enable native macOS semantics: $error';
        debugPrint(message);
        final observer = FlutterCockpit.binding.runtimeObserver;
        if (observer case final CockpitFlutterRuntimeObserver runtimeObserver) {
          runtimeObserver.recordWarning(
            message,
            source: 'CockpitNativeSemantics',
          );
        }
      }
      try {
        _semanticsHandle ??= SemanticsBinding.instance.ensureSemantics();
      } on Object catch (error) {
        final message =
            'flutter_cockpit could not ensure Flutter semantics: $error';
        debugPrint(message);
        final observer = FlutterCockpit.binding.runtimeObserver;
        if (observer case final CockpitFlutterRuntimeObserver runtimeObserver) {
          runtimeObserver.recordWarning(
            message,
            source: 'CockpitNativeSemantics',
          );
        }
      }
    }

    CockpitExecutionCancellationToken? activeCommandCancellationToken;
    Future<CockpitCommandExecution> executeRemoteCommand(
      CockpitCommand command,
    ) async {
      final platform = resolveCockpitRemoteSessionPlatform(
        isWeb: kIsWeb,
        targetPlatform: defaultTargetPlatform,
      );
      final token = CockpitExecutionCancellationToken();
      activeCommandCancellationToken = token;
      try {
        return await _resolveRemoteCommandExecutor(
          platform,
        ).executeWithArtifacts(command, cancellationToken: token);
      } finally {
        if (identical(activeCommandCancellationToken, token)) {
          activeCommandCancellationToken = null;
        }
      }
    }

    void cancelActiveRemoteCommand(String reason) {
      activeCommandCancellationToken?.cancel(reason);
    }

    if (!kIsWeb) {
      final delegate = CockpitRemoteSessionRootDelegate(
        statusProvider: _buildRemoteSessionStatus,
        readyProvider: _buildRemoteSessionReady,
        snapshotProvider: remoteSnapshot,
        commandExecutor: executeRemoteCommand,
        viewportResizer: _resizeRemoteViewport,
        startRecording: startRecording,
        stopRecording: stopRecording,
        recorderProvider: () => _interactionRecorder,
        waitForUiIdle: waitForUiIdle,
        startPerformance: startPerformance,
        stopPerformance: stopPerformance,
        onCommandTimeout: cancelActiveRemoteCommand,
      );
      final adopted = FlutterCockpit.binding.adoptRemoteSessionServer(delegate);
      if (adopted != null) {
        _adoptedRootDelegate = delegate;
        _adoptedRemoteSession = true;
        _remoteSessionServer = adopted;
        return;
      }
    }

    if (kIsWeb) {
      final endpointHandler = CockpitRemoteSessionEndpointHandler(
        configuration: configuration,
        statusProvider: _buildRemoteSessionStatus,
        readyProvider: _buildRemoteSessionReady,
        snapshotProvider: remoteSnapshot,
        commandExecutor: executeRemoteCommand,
        viewportResizer: _resizeRemoteViewport,
        runtimeStepDrainer: ({required clear}) {
          return FlutterCockpit.drainRecordedSteps(clear: clear);
        },
        startRecording: startRecording,
        stopRecording: stopRecording,
        recorderProvider: () => _interactionRecorder,
        worldControllerProvider: () => FlutterCockpit.binding.worldController,
        waitForUiIdle: waitForUiIdle,
        onBootstrapRelease: FlutterCockpit.binding.releaseBootstrap,
        capturedBodyReader: (id) => FlutterCockpit.binding.httpNetworkObserver
            ?.readCapturedBody(id)
            ?.toJson(),
        startPerformance: startPerformance,
        stopPerformance: stopPerformance,
        onCommandTimeout: cancelActiveRemoteCommand,
      );
      final bridgeClient = CockpitRemoteSessionBridgeClient(
        configuration: configuration,
        protocol: CockpitRemoteSessionBridgeProtocol(
          requestHandler: endpointHandler.handle,
          binaryFileReader: cockpitRemoteBridgeBinaryFileReader(),
        ),
      );
      try {
        await bridgeClient.start();
      } on Object {
        await endpointHandler.close();
        rethrow;
      }
      if (!mounted) {
        await bridgeClient.close();
        await endpointHandler.close();
        return;
      }
      _remoteSessionEndpointHandler = endpointHandler;
      _remoteSessionBridgeClient = bridgeClient;
      return;
    }
    final server = CockpitRemoteSessionServer(
      configuration: configuration,
      statusProvider: _buildRemoteSessionStatus,
      readyProvider: _buildRemoteSessionReady,
      snapshotProvider: remoteSnapshot,
      commandExecutor: executeRemoteCommand,
      viewportResizer: _resizeRemoteViewport,
      runtimeStepDrainer: ({required clear}) {
        return FlutterCockpit.drainRecordedSteps(clear: clear);
      },
      startRecording: startRecording,
      stopRecording: stopRecording,
      recorderProvider: () => _interactionRecorder,
      worldControllerProvider: () => FlutterCockpit.binding.worldController,
      waitForUiIdle: waitForUiIdle,
      onBootstrapRelease: FlutterCockpit.binding.releaseBootstrap,
      capturedBodyReader: (id) => FlutterCockpit.binding.httpNetworkObserver
          ?.readCapturedBody(id)
          ?.toJson(),
      startPerformance: startPerformance,
      stopPerformance: stopPerformance,
      onCommandTimeout: cancelActiveRemoteCommand,
    );
    await server.start();
    if (!mounted) {
      await server.close();
      return;
    }
    _remoteSessionServer = server;
    FlutterCockpit.binding.setRemoteSessionPort(server.baseUri?.port);
  }

  Map<String, Object?> _buildRemoteSessionReady() {
    final surfaceMounted = _surfaceStateOrNull != null;
    return <String, Object?>{
      'ready': surfaceMounted,
      'phase': surfaceMounted ? 'ready' : 'bootstrapping',
      'currentRouteName': FlutterCockpit.binding.currentRouteName.value,
      'supportsInAppControl': surfaceMounted,
    };
  }

  Future<void> _beginRemoteSessionStart({bool ignoreFailure = false}) async {
    try {
      await _startRemoteSessionIfEnabled();
      _remoteSessionStartError = null;
      _remoteSessionStartErrorStackTrace = null;
    } on Object catch (error, stackTrace) {
      _remoteSessionStartError = error;
      _remoteSessionStartErrorStackTrace = stackTrace;
      _reportRemoteSessionStartFailure(error, stackTrace);
      if (!ignoreFailure) {
        rethrow;
      }
    }
  }

  Future<void> _ensureRemoteSessionStarted() async {
    final configuration = FlutterCockpit.binding.configuration.remoteSession;
    if (configuration == null || !configuration.enabled) {
      return;
    }
    if (_remoteSessionStartError != null) {
      Error.throwWithStackTrace(
        _remoteSessionStartError!,
        _remoteSessionStartErrorStackTrace ?? StackTrace.current,
      );
    }

    final startFuture = _remoteSessionStartFuture ??=
        _beginRemoteSessionStart();
    await startFuture;
    if (_remoteSessionStartError != null) {
      Error.throwWithStackTrace(
        _remoteSessionStartError!,
        _remoteSessionStartErrorStackTrace ?? StackTrace.current,
      );
    }
  }

  Future<T> _withRemoteSessionStarted<T>(Future<T> Function() action) async {
    await _ensureRemoteSessionStarted();
    return action();
  }

  void _reportRemoteSessionStartFailure(Object error, StackTrace stackTrace) {
    if (_reportedRemoteSessionStartFailure) {
      return;
    }
    _reportedRemoteSessionStartFailure = true;

    final configuration = FlutterCockpit.binding.configuration.remoteSession;
    final message = 'flutter_cockpit remote session startup failed: $error';
    debugPrint(message);
    if (defaultTargetPlatform == TargetPlatform.iOS &&
        configuration != null &&
        configuration.host != '127.0.0.1' &&
        configuration.host != 'localhost') {
      debugPrint(
        'flutter_cockpit iOS hint: remote-session host ${configuration.host} '
        'may require local network access and a reachable device-side bind.',
      );
    }
    FlutterError.reportError(
      FlutterErrorDetails(
        exception: StateError(
          'Failed to start the flutter_cockpit remote session: $error',
        ),
        stack: stackTrace,
        library: 'flutter_cockpit',
        context: ErrorDescription(
          'while starting the flutter_cockpit remote session',
        ),
        informationCollector: () sync* {
          if (configuration != null) {
            yield DiagnosticsProperty<CockpitRemoteSessionConfiguration>(
              'remoteSessionConfiguration',
              configuration,
            );
            final host = configuration.host;
            if (defaultTargetPlatform == TargetPlatform.iOS &&
                host != '127.0.0.1' &&
                host != 'localhost') {
              yield ErrorHint(
                'Physical iOS apps that expose flutter_cockpit over the '
                'device network must declare NSLocalNetworkUsageDescription '
                'in Info.plist and allow local network access.',
              );
            }
          }
        },
      ),
    );
  }

  Future<CockpitRemoteSessionStatus> _buildRemoteSessionStatus() async {
    final remoteSessionPlatform = resolveCockpitRemoteSessionPlatform(
      isWeb: kIsWeb,
      targetPlatform: defaultTargetPlatform,
    );
    final currentRouteName = FlutterCockpit.binding.currentRouteName.value;
    final baseCapabilities = await _remoteBaseCapabilities(
      remoteSessionPlatform,
    );
    final supportsNativeCapture = await FlutterCockpit.binding
        .queryNativeCaptureAvailability();
    final viewportAvailability = await _nativeViewport.queryAvailability(
      platform: remoteSessionPlatform,
    );
    final configuredLaunchId = FlutterCockpit
        .binding
        .configuration
        .remoteSession
        ?.launchId
        .trim();
    final sessionId = configuredLaunchId == null || configuredLaunchId.isEmpty
        ? 'cockpit-$remoteSessionPlatform-${remoteSessionBaseUri?.port ?? 0}'
        : configuredLaunchId;
    return CockpitRemoteSessionStatus(
      sessionId: sessionId,
      platform: remoteSessionPlatform,
      transportType: 'remoteHttp',
      currentRouteName: currentRouteName,
      processId: cockpitCurrentProcessId(),
      capabilities: CockpitCapabilities(
        platform: baseCapabilities.platform,
        transportType: baseCapabilities.transportType,
        supportsInAppControl: baseCapabilities.supportsInAppControl,
        supportsFlutterViewCapture: baseCapabilities.supportsFlutterViewCapture,
        supportsNativeScreenCapture: supportsNativeCapture,
        supportsHostAutomation: baseCapabilities.supportsHostAutomation,
        supportsViewportResize: viewportAvailability.available,
        viewportResizeAlternative:
            viewportAvailability.alternatives.firstOrNull,
        supportedCommands: baseCapabilities.supportedCommands,
        supportedLocatorStrategies: baseCapabilities.supportedLocatorStrategies,
      ),
      recordingCapabilities:
          await _recordingCapabilitiesForRemoteSessionHealth(),
      performanceCapture: true,
      world: FlutterCockpit.binding.worldController.state,
      worldTransports:
          FlutterCockpit.binding.worldController.supportedTransports,
      phase: _surfaceStateOrNull != null ? 'ready' : 'bootstrapping',
      buildMode: FlutterCockpit.binding.performanceCollector.buildMode,
      snapshot: _snapshotForRemoteSessionHealth(currentRouteName),
      environment: _runtimeEnvironmentForRemoteSessionHealth(),
      activeRecording: FlutterCockpit.binding.activeRecordingSession,
      activePerformance: FlutterCockpit.binding.activePerformanceSession,
    );
  }

  Future<CockpitViewportResizeResult> _resizeRemoteViewport(
    CockpitViewportResizeRequest request,
  ) async {
    final platform = resolveCockpitRemoteSessionPlatform(
      isWeb: kIsWeb,
      targetPlatform: defaultTargetPlatform,
    );
    final before = _currentViewportMetrics();
    final availability = await _nativeViewport.queryAvailability(
      platform: platform,
    );
    if (!availability.available) {
      return CockpitViewportResizeResult(
        available: false,
        changed: false,
        requestedWidth: request.width,
        requestedHeight: request.height,
        platform: platform,
        logicalWidth: before.logicalWidth,
        logicalHeight: before.logicalHeight,
        physicalWidth: before.physicalWidth,
        physicalHeight: before.physicalHeight,
        devicePixelRatio: before.devicePixelRatio,
        reason: availability.reason ?? 'viewportUnavailable',
        alternatives: availability.alternatives,
      );
    }

    final resize = await _nativeViewport.resize(
      width: request.width,
      height: request.height,
    );
    if (!resize.accepted) {
      return CockpitViewportResizeResult(
        available: false,
        changed: false,
        requestedWidth: request.width,
        requestedHeight: request.height,
        platform: platform,
        logicalWidth: before.logicalWidth,
        logicalHeight: before.logicalHeight,
        physicalWidth: before.physicalWidth,
        physicalHeight: before.physicalHeight,
        devicePixelRatio: before.devicePixelRatio,
        reason: resize.reason ?? 'viewportResizeRejected',
        alternatives: resize.alternatives,
      );
    }
    final effective = await _waitForViewport(
      width: request.width,
      height: request.height,
    );
    return CockpitViewportResizeResult(
      available: true,
      changed:
          (before.logicalWidth - effective.logicalWidth).abs() > 0.5 ||
          (before.logicalHeight - effective.logicalHeight).abs() > 0.5,
      requestedWidth: request.width,
      requestedHeight: request.height,
      platform: platform,
      logicalWidth: effective.logicalWidth,
      logicalHeight: effective.logicalHeight,
      physicalWidth: effective.physicalWidth,
      physicalHeight: effective.physicalHeight,
      devicePixelRatio: effective.devicePixelRatio,
    );
  }

  Future<_CockpitViewportMetrics> _waitForViewport({
    required int width,
    required int height,
  }) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    var settledFrames = 0;
    var metrics = _currentViewportMetrics();
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 32));
      metrics = _currentViewportMetrics();
      final matches =
          (metrics.logicalWidth - width).abs() <= 1 &&
          (metrics.logicalHeight - height).abs() <= 1;
      if (!matches) {
        settledFrames = 0;
        continue;
      }
      settledFrames += 1;
      if (settledFrames >= 2) return metrics;
    }
    throw StateError(
      'Viewport resize did not settle at ${width}x$height logical pixels; '
      'effective size is ${metrics.logicalWidth}x${metrics.logicalHeight}.',
    );
  }

  _CockpitViewportMetrics _currentViewportMetrics() {
    final view = View.of(context);
    final dpr = view.devicePixelRatio;
    return _CockpitViewportMetrics(
      logicalWidth: view.physicalSize.width / dpr,
      logicalHeight: view.physicalSize.height / dpr,
      physicalWidth: view.physicalSize.width.round(),
      physicalHeight: view.physicalSize.height.round(),
      devicePixelRatio: dpr,
    );
  }

  Future<CockpitRecordingCapabilities>
  _recordingCapabilitiesForRemoteSessionHealth() async {
    try {
      return await queryRecordingCapabilities();
    } on Object catch (error) {
      return CockpitRecordingCapabilities(
        supportsNativeRecording: false,
        preferredAcceptanceRecordingKind: CockpitRecordingKind.nativeScreen,
        supportedLayers: const <CockpitRecordingLayer>[],
        recordingLimitations: <String>[error.toString()],
      );
    }
  }

  CockpitSnapshot _snapshotForRemoteSessionHealth(String currentRouteName) {
    try {
      return snapshot(
        options: const CockpitSnapshotOptions(
          profile: CockpitSnapshotProfile.live,
          includeNetworkActivity: true,
          maxNetworkEntries: 4,
          networkQuery: CockpitNetworkQuery(onlyFailures: true),
          includeRuntimeActivity: true,
          maxRuntimeEntries: 4,
          runtimeQuery: CockpitRuntimeQuery(onlyErrors: true),
        ),
      );
    } on Object {
      return CockpitSnapshot(
        routeName: currentRouteName,
        diagnosticLevel: CockpitSnapshotProfile.live,
      );
    }
  }

  CockpitEnvironment? _runtimeEnvironmentForRemoteSessionHealth() {
    try {
      return FlutterCockpit.binding.resolveRuntimeEnvironment(
        platform: defaultTargetPlatform.name,
      );
    } on Object {
      return null;
    }
  }
}

bool _isTestBinding(WidgetsBinding binding) {
  return binding.runtimeType.toString().contains('TestWidgetsFlutterBinding');
}

final class _CockpitViewportMetrics {
  const _CockpitViewportMetrics({
    required this.logicalWidth,
    required this.logicalHeight,
    required this.physicalWidth,
    required this.physicalHeight,
    required this.devicePixelRatio,
  });

  final double logicalWidth;
  final double logicalHeight;
  final int physicalWidth;
  final int physicalHeight;
  final double devicePixelRatio;
}

bool cockpitCaptureProfilePrefersNative(
  CockpitCaptureProfile profile, {
  required bool isWeb,
  TargetPlatform? platform,
}) {
  if (profile == CockpitCaptureProfile.nativePreferred) return true;
  if (isWeb || profile != CockpitCaptureProfile.acceptance) return false;
  return switch (platform ?? defaultTargetPlatform) {
    TargetPlatform.android || TargetPlatform.iOS => true,
    TargetPlatform.fuchsia ||
    TargetPlatform.linux ||
    TargetPlatform.macOS ||
    TargetPlatform.windows => false,
  };
}
