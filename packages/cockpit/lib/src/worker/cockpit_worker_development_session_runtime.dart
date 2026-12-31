import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;

import '../application/cockpit_app_temp_store.dart';
import '../application/cockpit_app_handle.dart';
import '../application/cockpit_application_service_exception.dart';
import '../application/cockpit_entrypoint_resolver.dart';
import '../application/cockpit_launch_development_session_service.dart';
import '../application/cockpit_platform_app_stopper.dart';
import '../application/cockpit_world_service.dart';
import '../bridge/cockpit_web_remote_session_bridge_server.dart';
import '../development/cockpit_development_session_handle.dart';
import '../development/cockpit_development_session_machine_launcher.dart';
import '../development/cockpit_platform_app_reachability.dart';
import '../development/cockpit_development_session_status.dart';
import '../development/cockpit_development_session_supervisor.dart';
import '../development/cockpit_flutter_run_machine_client.dart';
import '../development/cockpit_vm_network_profiler.dart';
import '../platform/android/cockpit_android_device_readiness.dart';
import '../platform/ios/cockpit_ios_device_connection.dart';
import '../foundation/cockpit_home.dart';
import '../foundation/cockpit_host_coordinator.dart';
import '../foundation/cockpit_ids.dart';
import '../infrastructure/cockpit_process_manager.dart';
import '../infrastructure/cockpit_sdk_environment.dart';
import '../remote/cockpit_android_port_forwarder.dart';
import '../remote/cockpit_ios_port_forwarder.dart';
import '../remote/cockpit_remote_session_client.dart';
import '../session/cockpit_remote_auth_dart_define_file.dart';
import '../session/cockpit_remote_session_launcher.dart';
import '../session/cockpit_flutter_launch_configuration.dart';
import '../session/cockpit_session_process_runner.dart';
import 'cockpit_remote_control_define_file.dart';
import 'cockpit_worker_session_log_store.dart';

final class CockpitWorkerDevelopmentSessionSnapshot {
  const CockpitWorkerDevelopmentSessionSnapshot({
    required this.handle,
    required this.status,
    this.supervisorLogPath,
  });

  final CockpitDevelopmentSessionHandle handle;
  final CockpitDevelopmentSessionStatus status;
  final String? supervisorLogPath;
}

final class CockpitWorkerDevelopmentSessionRuntime {
  CockpitWorkerDevelopmentSessionRuntime({
    required CockpitAppTempStore appTempStore,
    CockpitDevelopmentSessionMachineLauncher? machineLauncher,
    CockpitAndroidPortForwarder portForwarder =
        const CockpitAndroidPortForwarder(),
    CockpitIosPortForwarder? iosPortForwarder,
    CockpitEntrypointResolver? entrypointResolver,
    CockpitSdkEnvironment? sdkEnvironment,
    CockpitFlutterCommandVersionReader? flutterVersionReader,
    CockpitTokenGenerator? tokenGenerator,
    CockpitDevelopmentMachineDiagnosticLogger? logger,
    void Function(String value)? sensitiveValueRegistrar,
    CockpitWorkerSessionLogStore? sessionLogStore,
    CockpitAndroidDeviceProbeRunner androidDeviceProbeRunner =
        cockpitRunProcessWithTimeout,
    CockpitNetworkProfiler? networkProfiler,
    CockpitPlatformAppStopper? platformAppStopper,
    CockpitDevelopmentAppReachabilityProbe? appReachabilityProbe,
    Future<CockpitFlutterRunMachineClient> Function(
      CockpitDevelopmentSessionHandle handle,
      Map<String, String>? environment,
    )?
    machineClientAttacher,
    CockpitHostCoordinator? hostCoordinator,
    Duration deviceLeaseTtl = CockpitHostCoordinator.defaultLeaseTtl,
    Future<String> Function(
      List<String> flutterCommand, {
      String? workingDirectory,
    })?
    flutterRootExecutableResolver,
    DateTime Function()? utcNow,
  }) : _appTempStore = appTempStore,
       _defineFile = CockpitRemoteControlDefineFile(appTempStore),
       _portForwarder = portForwarder,
       _iosPortForwarder = iosPortForwarder ?? CockpitIosPortForwarder(),
       _machineLauncher =
           machineLauncher ??
           CockpitDevelopmentSessionMachineLauncher(
             portForwarder: portForwarder,
             diagnosticLogger: logger,
             probeAndroidDevice: false,
           ),
       _entrypointResolver = entrypointResolver ?? CockpitEntrypointResolver(),
       _sdkEnvironment = sdkEnvironment ?? CockpitSdkEnvironment.current(),
       _flutterVersionReader = flutterVersionReader,
       _tokenGenerator = tokenGenerator ?? CockpitSecureTokenGenerator(),
       _logger = logger,
       _sensitiveValueRegistrar = sensitiveValueRegistrar,
       _sessionLogStore = sessionLogStore,
       _androidDeviceProbeRunner = androidDeviceProbeRunner,
       _networkProfiler = networkProfiler,
       _platformAppStopper = platformAppStopper ?? CockpitPlatformAppStopper(),
       _appReachabilityProbe =
           appReachabilityProbe ?? const CockpitPlatformAppReachability().probe,
       _machineClientAttacher = machineClientAttacher,
       _hostCoordinator = hostCoordinator,
       _deviceLeaseTtl = deviceLeaseTtl,
       _flutterRootExecutableResolver = flutterRootExecutableResolver,
       _utcNow = utcNow ?? (() => DateTime.now().toUtc());

  final CockpitAppTempStore _appTempStore;
  final CockpitRemoteControlDefineFile _defineFile;
  final CockpitDevelopmentSessionMachineLauncher _machineLauncher;
  final CockpitAndroidPortForwarder _portForwarder;
  final CockpitIosPortForwarder _iosPortForwarder;
  final CockpitEntrypointResolver _entrypointResolver;
  final CockpitSdkEnvironment _sdkEnvironment;
  final CockpitFlutterCommandVersionReader? _flutterVersionReader;
  final CockpitTokenGenerator _tokenGenerator;
  final CockpitDevelopmentMachineDiagnosticLogger? _logger;
  final void Function(String value)? _sensitiveValueRegistrar;
  final CockpitWorkerSessionLogStore? _sessionLogStore;
  final CockpitAndroidDeviceProbeRunner _androidDeviceProbeRunner;
  final CockpitNetworkProfiler? _networkProfiler;
  final CockpitPlatformAppStopper _platformAppStopper;
  final CockpitDevelopmentAppReachabilityProbe _appReachabilityProbe;
  final Future<CockpitFlutterRunMachineClient> Function(
    CockpitDevelopmentSessionHandle handle,
    Map<String, String>? environment,
  )?
  _machineClientAttacher;
  final CockpitHostCoordinator? _hostCoordinator;
  final Duration _deviceLeaseTtl;
  final Future<String> Function(
    List<String> flutterCommand, {
    String? workingDirectory,
  })?
  _flutterRootExecutableResolver;
  final DateTime Function() _utcNow;
  final Map<String, CockpitDevelopmentSessionSupervisor> _sessions =
      <String, CockpitDevelopmentSessionSupervisor>{};
  final Map<String, CockpitCoordinatorLeaseHandle> _deviceLeases =
      <String, CockpitCoordinatorLeaseHandle>{};
  final Map<String, _DeviceLeaseRenewer> _deviceLeaseRenewers =
      <String, _DeviceLeaseRenewer>{};
  final Map<String, Future<CockpitDevelopmentSessionSupervisor>> _recoveries =
      <String, Future<CockpitDevelopmentSessionSupervisor>>{};
  final Set<String> _reloadsNeedingRelaunch = <String>{};

  Future<CockpitLaunchDevelopmentSessionResult> launch(
    CockpitLaunchDevelopmentSessionRequest request, {
    bool waitDevice = false,
    bool isolated = false,
  }) async {
    if (request.authenticationEnabled && request.authToken.isEmpty) {
      throw const FormatException(
        'authenticationEnabled requires a non-empty authToken.',
      );
    }
    if (!request.authenticationEnabled && request.authToken.isNotEmpty) {
      throw const FormatException(
        'authToken requires authenticationEnabled to be true.',
      );
    }
    final projectDir = cockpitNormalizeProjectDir(request.projectDir);
    final target = _entrypointResolver.resolve(
      projectDir: projectDir,
      target: request.target,
    );
    final developmentSessionId = _tokenGenerator.nextResourceId('s');
    final authToken = request.authToken;
    if (authToken.isNotEmpty) {
      _sensitiveValueRegistrar?.call(authToken);
    }
    final supervisorLogPath = _sessionLogStore?.pathFor(developmentSessionId);
    CockpitDevelopmentSessionSupervisor? startupSupervisor;
    CockpitCoordinatorLeaseHandle? deviceLease;
    var hostPort = request.sessionPort;
    var iosPortForwarded = false;
    try {
      final leaseKey = _deviceLeaseKey(request.platform, request.deviceId);
      if (leaseKey != null && !isolated) {
        final coordinator = _hostCoordinator ?? _defaultHostCoordinator();
        try {
          deviceLease = await coordinator.acquire(
            resourceKey: leaseKey,
            workspacePath: projectDir,
            sessionLabel: developmentSessionId,
            ttl: _deviceLeaseTtl,
            wait: waitDevice,
            waitTimeout: request.launchTimeout,
            isolated: isolated,
          );
          _startDeviceLeaseRenewer(developmentSessionId, deviceLease);
        } on CockpitHostResourceBusyException catch (error) {
          throw CockpitApplicationServiceException(
            code: 'deviceBusy',
            message: error.toString(),
            details: <String, Object?>{
              'resourceKey': error.resourceKey,
              'ownerWorkspacePath': error.ownerWorkspacePath,
              'ownerPid': error.ownerPid,
              'sessionLabel': error.sessionLabel,
              'expiresAtUtc': error.expiresAtUtc.toUtc().toIso8601String(),
              if (error.leaseId != null) 'leaseId': error.leaseId,
              if (error.waited != null)
                'waitedMs': error.waited!.inMilliseconds,
            },
          );
        }
      }
      await _createSessionLog(developmentSessionId);
      await _logSession(
        developmentSessionId,
        'launch requested platform=${request.platform} '
        'device=${request.deviceId} target=$target',
      );
      final flutterCommand = request.launchConfiguration.resolveFlutterCommand(
        _sdkEnvironment.flutterExecutable,
      );
      final flutterVersion = await (_flutterVersionReader == null
          ? cockpitReadFlutterVersionForCommand(
              flutterCommand,
              workingDirectory: projectDir,
            )
          : _flutterVersionReader(flutterCommand));
      if (request.platform == 'android') {
        try {
          await cockpitRequireAndroidDeviceReady(
            deviceId: request.deviceId,
            timeout: request.launchTimeout < const Duration(seconds: 8)
                ? request.launchTimeout
                : const Duration(seconds: 8),
            processRunner: _androidDeviceProbeRunner,
          );
        } on CockpitAndroidDeviceReadinessException catch (error) {
          throw CockpitApplicationServiceException(
            code: error.code,
            message: error.message,
          );
        }
      }
      hostPort = request.platform == 'android'
          ? await _portForwarder.ensureForwarded(
              deviceId: request.deviceId,
              preferredHostPort: request.sessionPort,
              devicePort: request.sessionPort,
            )
          : request.sessionPort;
      final dartDefineFile = await _defineFile.write(
        developmentSessionId,
        <String, String>{
          if (authToken.isNotEmpty) cockpitRemoteAuthDartDefineName: authToken,
        },
      );
      final declaredWorld = request.world;
      final endpointRequest = CockpitLaunchDevelopmentMachineSessionRequest(
        projectDir: projectDir,
        target: target,
        flavor: request.flavor,
        platform: request.platform,
        deviceId: request.deviceId,
        sessionPort: request.sessionPort,
        hostPort: hostPort,
        launchTimeout: request.launchTimeout,
        flutterCommand: flutterCommand,
        flutterVersion: flutterVersion,
        launchId: developmentSessionId,
        authToken: authToken,
        authTokenDartDefineFile: dartDefineFile,
        awaitBootstrap: declaredWorld != null,
        launchConfiguration: request.launchConfiguration,
      );
      final endpoint = await _machineLauncher.resolveRemoteSessionEndpoint(
        endpointRequest,
      );
      if (endpoint.usePortForward) {
        try {
          hostPort = await _iosPortForwarder.ensureForwarded(
            deviceId: request.deviceId,
            preferredHostPort: hostPort,
            devicePort: request.sessionPort,
            flutterExecutable: await _resolveIosPortForwardFlutterExecutable(
              flutterCommand,
              workingDirectory: projectDir,
            ),
          );
          iosPortForwarded = true;
        } on Object catch (error) {
          await _logSession(
            developmentSessionId,
            'iOS port forwarding failed: $error',
          );
          rethrow;
        }
      }
      final machineRequest = CockpitLaunchDevelopmentMachineSessionRequest(
        projectDir: projectDir,
        target: target,
        flavor: request.flavor,
        platform: request.platform,
        deviceId: request.deviceId,
        sessionPort: request.sessionPort,
        hostPort: hostPort,
        launchTimeout: request.launchTimeout,
        flutterCommand: flutterCommand,
        flutterVersion: flutterVersion,
        launchId: developmentSessionId,
        authToken: authToken,
        authTokenDartDefineFile: dartDefineFile,
        awaitBootstrap: declaredWorld != null,
        launchConfiguration: await _launchConfiguration(
          developmentSessionId: developmentSessionId,
          platform: request.platform,
          configuration: request.launchConfiguration,
        ),
      );
      final deadline = _utcNow().add(request.launchTimeout);
      var worldBootstrapped = false;
      Future<void>? worldBootstrapInFlight;
      Future<void> bootstrapIfNeeded(Uri baseUri, {required bool release}) {
        if (declaredWorld == null || worldBootstrapped) {
          return Future<void>.value();
        }
        return worldBootstrapInFlight ??= (() async {
          try {
            await cockpitBootstrapWorld(
              baseUri: baseUri,
              authToken: authToken,
              world: declaredWorld,
              assets: request.worldAssets,
              timeout: _remaining(deadline),
              releaseBootstrap: release,
            );
            worldBootstrapped = true;
          } finally {
            worldBootstrapInFlight = null;
          }
        })();
      }

      final supervisor = CockpitDevelopmentSessionSupervisor(
        initialHandle: CockpitDevelopmentSessionHandle(
          developmentSessionId: developmentSessionId,
          platform: request.platform,
          deviceId: request.deviceId,
          projectDir: projectDir,
          target: target,
          appId: '',
          appBaseUrl: Uri(
            scheme: 'http',
            host: endpoint.publicHost,
            port: hostPort,
          ).toString(),
          supervisorBaseUrl:
              'cockpit-worker://development/$developmentSessionId',
          flavor: request.flavor,
          flutterVersion: flutterVersion,
          bindHost: endpoint.bindHost,
          reloadRecoverable: request.launchConfiguration.isEmpty,
          launchedAt: _utcNow(),
          reloadGeneration: 0,
        ),
        machineClient: null,
        remoteReachabilityProbe: (baseUri) => _probe(
          platform: request.platform,
          deviceId: request.deviceId,
          hostPort: hostPort,
          devicePort: request.sessionPort,
          baseUri: baseUri,
          authToken: authToken,
          readiness: false,
        ),
        remoteControlReadinessProbe: (baseUri) => _probe(
          platform: request.platform,
          deviceId: request.deviceId,
          hostPort: hostPort,
          devicePort: request.sessionPort,
          baseUri: baseUri,
          authToken: authToken,
          readiness: true,
          onBootstrapping: declaredWorld == null
              ? null
              : () => bootstrapIfNeeded(baseUri, release: true),
        ),
        prepareRestart: request.platform == 'web'
            ? null
            : (baseUri) => CockpitRemoteSessionClient(
                baseUri: baseUri,
                authToken: authToken,
              ).prepareRestart(requestTimeout: const Duration(seconds: 2)),
        appReachabilityProbe: _appReachabilityProbe,
        webBridgeServerFactory: ({required handle}) =>
            cockpitCreateWebRemoteSessionBridgeServer(
              handle: handle,
              authToken: authToken,
            ),
        logger: (message) => _logSession(developmentSessionId, message),
        vmServiceObserver: (uri) {
          final profiler = _networkProfiler;
          if (profiler == null) return;
          unawaited(
            profiler
                .enable(sessionId: developmentSessionId, vmServiceUri: uri)
                .catchError((Object error) async {
                  await _logger?.call(
                    'VM network profiling unavailable: $error',
                  );
                }),
          );
        },
        bindControlPlane: false,
        settleTimeout: request.launchTimeout,
      );
      startupSupervisor = supervisor;
      await supervisor.start();
      final launched = await _machineLauncher.launchWithLifecycle(
        machineRequest,
        endpoint: endpoint,
        onMachineClientStarted: supervisor.bindMachineClient,
      );
      await supervisor.bindRemoteSession(launched.remoteSessionHandle);
      await supervisor.waitForState(
        CockpitDevelopmentSessionState.ready,
        timeout: _remaining(deadline),
      );
      final initialSnapshot = await _snapshot(supervisor);
      if (declaredWorld != null && !worldBootstrapped) {
        await bootstrapIfNeeded(
          initialSnapshot.handle.remoteSessionHandle?.baseUri ??
              initialSnapshot.handle.baseUri,
          release: false,
        );
      }
      // `app.debugPort` normally precedes the settled-ready state, but the
      // event can still be in flight; a bounded grace lets the launch receipt
      // carry the debug-attach URI whenever the build exposes one.
      await supervisor.waitForVmServiceUri();
      final snapshot = await _snapshot(supervisor);
      await _enableNetworkProfiling(snapshot.handle);
      _sessions[developmentSessionId] = supervisor;
      if (deviceLease != null) {
        _deviceLeases[developmentSessionId] = deviceLease;
        deviceLease = null;
      }
      _reloadsNeedingRelaunch.remove(developmentSessionId);
      return CockpitLaunchDevelopmentSessionResult(
        sessionHandle: snapshot.handle,
        status: snapshot.status,
        app: CockpitAppHandle.fromDevelopmentSession(
          snapshot.handle,
          supervisorLogPath: supervisorLogPath,
        ),
        supervisorLogPath: supervisorLogPath,
      );
    } on Object catch (error, stackTrace) {
      final supervisor = startupSupervisor;
      if (supervisor != null) {
        try {
          supervisor.reportStartupFailure(error);
        } on Object catch (reportError) {
          await _logCleanupFailure(
            'Development session startup failure reporting failed: '
            '$reportError',
          );
        }
        try {
          await supervisor.dispose();
        } on Object catch (disposeError) {
          await _logCleanupFailure(
            'Development session startup cleanup failed: $disposeError',
          );
        }
      }
      await _releaseAppTemp(developmentSessionId);
      if (deviceLease != null) {
        await _cancelDeviceLeaseRenewer(developmentSessionId);
        await _releaseDeviceLeaseHandle(deviceLease);
      }
      if (iosPortForwarded) {
        await _releasePortForward(
          platform: request.platform,
          deviceId: request.deviceId,
          hostPort: hostPort,
        );
      }
      await _flushSessionLog(developmentSessionId);
      final mapped = _developmentLaunchFailure(error);
      if (identical(mapped, error)) {
        Error.throwWithStackTrace(error, stackTrace);
      }
      Error.throwWithStackTrace(mapped, stackTrace);
    }
  }

  Future<CockpitWorkerDevelopmentSessionSnapshot> query(
    CockpitDevelopmentSessionHandle handle,
  ) async {
    final supervisor = await _require(handle);
    await supervisor.refreshStartupRecovery();
    return _snapshot(supervisor);
  }

  Future<CockpitWorkerDevelopmentSessionSnapshot> reload(
    CockpitDevelopmentSessionHandle handle,
    CockpitDevelopmentReloadMode mode,
  ) async {
    final supervisor = await _require(handle);
    if (_reloadsNeedingRelaunch.contains(handle.developmentSessionId)) {
      throw CockpitApplicationServiceException(
        code: 'reloadNeedsRelaunch',
        message:
            'Cockpit reattached to this app after its worker restarted, but '
            'the original custom launch values were intentionally not '
            'persisted. Relaunch with `cockpit dev start` and the original '
            'launch options before reloading or restarting.',
        details: <String, Object?>{'mode': mode.jsonValue},
      );
    }
    try {
      await supervisor.reload(mode);
    } on CockpitApplicationServiceException {
      rethrow;
    } on Object catch (error) {
      final status = await supervisor.currentStatus();
      final restart = mode == CockpitDevelopmentReloadMode.hotRestart;
      throw CockpitApplicationServiceException(
        code: restart ? 'hotRestartFailed' : 'hotReloadFailed',
        message:
            status.lastError ??
            (restart ? 'Hot restart failed.' : 'Hot reload failed.'),
        details: <String, Object?>{
          'state': status.state.jsonValue,
          'cause': error.runtimeType.toString(),
        },
      );
    }
    return _snapshot(supervisor);
  }

  Future<CockpitWorkerDevelopmentSessionSnapshot> stop(
    CockpitDevelopmentSessionHandle handle,
  ) async {
    final supervisor = await _require(handle);
    try {
      await supervisor.stop();
      await _stopPlatformApp(await supervisor.currentHandle());
    } finally {
      _sessions.remove(handle.developmentSessionId);
      _reloadsNeedingRelaunch.remove(handle.developmentSessionId);
      await _releaseAppTemp(handle.developmentSessionId);
      await _releasePortForwardForHandle(handle);
      await _releaseDeviceLease(handle.developmentSessionId);
      await _flushSessionLog(handle.developmentSessionId);
    }
    return _snapshot(supervisor);
  }

  Future<void> forceStop(CockpitDevelopmentSessionHandle handle) async {
    final supervisor = await _require(handle);
    try {
      await supervisor.stop();
      await _stopPlatformApp(await supervisor.currentHandle());
    } finally {
      _sessions.remove(handle.developmentSessionId);
      _reloadsNeedingRelaunch.remove(handle.developmentSessionId);
      await _releaseAppTemp(handle.developmentSessionId);
      await _releasePortForwardForHandle(handle);
      await _releaseDeviceLease(handle.developmentSessionId);
      await _flushSessionLog(handle.developmentSessionId);
    }
  }

  Future<void> _stopPlatformApp(CockpitDevelopmentSessionHandle handle) async {
    if (handle.platform == 'web') {
      return;
    }
    try {
      await _platformAppStopper
          .stop(CockpitAppHandle.fromDevelopmentSession(handle))
          .timeout(const Duration(seconds: 10));
    } on Object catch (error) {
      await _logger?.call('Development platform stop failed: $error');
    }
  }

  Future<void> dispose() async {
    final supervisors = _sessions.values.toList(growable: false);
    final renewers = _deviceLeaseRenewers.values.toList(growable: false);
    final leases = _deviceLeases.values.toList(growable: false);
    _sessions.clear();
    _deviceLeaseRenewers.clear();
    _deviceLeases.clear();
    _recoveries.clear();
    _reloadsNeedingRelaunch.clear();
    await Future.wait<void>(
      supervisors.map((supervisor) async {
        try {
          await supervisor.detach();
        } on Object catch (error) {
          await _logger?.call('Development session detach failed: $error');
        }
      }),
    );
    await Future.wait<void>(renewers.map((renewer) => renewer.cancel()));
    await Future.wait<void>(leases.map(_releaseDeviceLeaseHandle));
    await _iosPortForwarder.close();
    await _flushAllSessionLogs();
  }

  Future<CockpitDevelopmentSessionSupervisor> _require(
    CockpitDevelopmentSessionHandle handle,
  ) async {
    final existing = _sessions[handle.developmentSessionId];
    if (existing != null) {
      return existing;
    }
    final pending = _recoveries[handle.developmentSessionId];
    if (pending != null) {
      return pending;
    }
    final recovery = _recover(handle);
    _recoveries[handle.developmentSessionId] = recovery;
    try {
      return await recovery;
    } finally {
      _recoveries.remove(handle.developmentSessionId);
    }
  }

  Future<CockpitDevelopmentSessionSupervisor> _recover(
    CockpitDevelopmentSessionHandle handle,
  ) async {
    if (handle.remoteSessionHandle == null) {
      throw const CockpitApplicationServiceException(
        code: 'developmentSessionRecoveryUnavailable',
        message: 'Development session has no remote runtime identity.',
      );
    }
    final recoveredAuthToken = handle.authToken;
    if (recoveredAuthToken.isNotEmpty) {
      _sensitiveValueRegistrar?.call(recoveredAuthToken);
    }
    await _logSession(
      handle.developmentSessionId,
      'recovery requested platform=${handle.platform} '
      'device=${handle.deviceId} target=${handle.target}',
    );
    final supervisor = CockpitDevelopmentSessionSupervisor(
      initialHandle: handle,
      machineClient: null,
      machineClientConnector: () => _attachMachineClient(handle),
      remoteReachabilityProbe: (baseUri) =>
          _probeHandle(handle, baseUri: baseUri, readiness: false),
      remoteControlReadinessProbe: (baseUri) =>
          _probeHandle(handle, baseUri: baseUri, readiness: true),
      prepareRestart: handle.platform == 'web'
          ? null
          : (baseUri) => CockpitRemoteSessionClient(
              baseUri: baseUri,
              authToken: recoveredAuthToken,
            ).prepareRestart(requestTimeout: const Duration(seconds: 2)),
      webBridgeServerFactory: ({required handle}) =>
          cockpitCreateWebRemoteSessionBridgeServer(
            handle: handle,
            authToken: recoveredAuthToken,
          ),
      appReachabilityProbe: _appReachabilityProbe,
      logger: (message) => _logSession(handle.developmentSessionId, message),
      vmServiceObserver: (uri) {
        final profiler = _networkProfiler;
        if (profiler == null) return;
        unawaited(
          profiler
              .enable(sessionId: handle.developmentSessionId, vmServiceUri: uri)
              .catchError((Object error) async {
                await _logger?.call('VM network profiling unavailable: $error');
              }),
        );
      },
      bindControlPlane: false,
      startupSettleTimeout: const Duration(seconds: 15),
    );
    _sessions[handle.developmentSessionId] = supervisor;
    if (handle.reloadRecoverable) {
      _reloadsNeedingRelaunch.remove(handle.developmentSessionId);
    } else {
      _reloadsNeedingRelaunch.add(handle.developmentSessionId);
    }
    try {
      await supervisor.start();
      final appReachability = supervisor.refreshAppReachability();
      final startup = await supervisor.refreshStartupRecovery(
        maximumWait: const Duration(milliseconds: 1500),
      );
      if (startup.state != CockpitDevelopmentSessionState.ready) {
        await appReachability;
      } else {
        unawaited(appReachability);
      }
      final recoveredHandle = (await _snapshot(supervisor)).handle;
      await _acquireRecoveredDeviceLease(recoveredHandle);
      unawaited(_enableNetworkProfiling(recoveredHandle));
      return supervisor;
    } on Object {
      _sessions.remove(handle.developmentSessionId);
      _reloadsNeedingRelaunch.remove(handle.developmentSessionId);
      await supervisor.dispose();
      rethrow;
    }
  }

  Future<CockpitFlutterRunMachineClient> _attachMachineClient(
    CockpitDevelopmentSessionHandle handle,
  ) async {
    final injected = _machineClientAttacher;
    final environment = await _appProcessEnvironment(
      developmentSessionId: handle.developmentSessionId,
      platform: handle.platform,
    );
    late final CockpitFlutterRunMachineClient client;
    if (injected != null) {
      client = await injected(handle, environment);
    } else {
      final remote = handle.remoteSessionHandle!;
      final platform = handle.platform.trim().toLowerCase();
      final usePlatformAppId = platform == 'android' || platform == 'ios';
      final debugUrl = usePlatformAppId || handle.vmServiceUri == null
          ? null
          : cockpitFlutterAttachDebugUri(handle.vmServiceUri!);
      final platformAppId = usePlatformAppId
          ? remote.effectivePlatformAppId
          : null;
      if (debugUrl == null && platformAppId == null) {
        throw const CockpitApplicationServiceException(
          code: 'developmentSessionRecoveryUnavailable',
          message: 'Development session has no safe Flutter attach identity.',
        );
      }
      final extraArgs = await _recoveryFlutterArguments(handle);
      client = await CockpitFlutterRunMachineClient.attach(
        projectDir: handle.projectDir,
        target: handle.target,
        deviceId: handle.deviceId,
        platformAppId: platformAppId,
        debugUrl: debugUrl,
        flavor: handle.flavor,
        flutterCommand: <String>[_sdkEnvironment.flutterExecutable],
        extraArgs: extraArgs,
        environment: environment,
      );
    }
    try {
      await client.waitForAppId();
      await client.waitForAppStarted();
      return client;
    } on Object {
      await client.dispose();
      rethrow;
    }
  }

  Future<void> _enableNetworkProfiling(
    CockpitDevelopmentSessionHandle handle,
  ) async {
    final profiler = _networkProfiler;
    final vmServiceUri = handle.vmServiceUri;
    if (profiler == null || vmServiceUri == null) return;
    try {
      await profiler.enable(
        sessionId: handle.developmentSessionId,
        vmServiceUri: vmServiceUri,
      );
    } on Object catch (error) {
      await _logger?.call('VM network profiling unavailable: $error');
    }
  }

  Future<List<String>> _recoveryFlutterArguments(
    CockpitDevelopmentSessionHandle handle,
  ) async {
    if (!handle.reloadRecoverable) {
      return const <String>[];
    }
    final remote = handle.remoteSessionHandle!;
    final flutterCommand = <String>[_sdkEnvironment.flutterExecutable];
    final flutterVersion =
        handle.flutterVersion ??
        await (_flutterVersionReader == null
            ? cockpitReadFlutterVersionForCommand(
                flutterCommand,
                workingDirectory: handle.projectDir,
              )
            : _flutterVersionReader(flutterCommand));
    final bindHost =
        handle.bindHost ?? cockpitRemoteBindHostForPlatform(handle.platform);
    final disableIpv6UnsafeObservers =
        handle.platform == 'ios' && bindHost == '::';
    return <String>[
      ...cockpitBuildRemoteControlDartDefineArguments(
        host: bindHost,
        port: remote.devicePort,
        flutterVersion: flutterVersion,
        launchId: handle.developmentSessionId,
        authTokenDartDefineFile: await _defineFile.ofLaunch(
          handle.developmentSessionId,
          authToken: handle.authToken,
        ),
        disableHttpNetworkObserver: disableIpv6UnsafeObservers,
        disableRuntimeObserver: disableIpv6UnsafeObservers,
      ),
    ];
  }

  Future<CockpitFlutterLaunchConfiguration> _launchConfiguration({
    required String developmentSessionId,
    required String platform,
    required CockpitFlutterLaunchConfiguration configuration,
  }) async {
    final environment = await _appProcessEnvironment(
      developmentSessionId: developmentSessionId,
      platform: platform,
    );
    if (environment == null) return configuration;
    return configuration.withManagedEnvironment(environment);
  }

  Future<Map<String, String>?> _appProcessEnvironment({
    required String developmentSessionId,
    required String platform,
  }) async {
    if (!cockpitUsesManagedAppTemp(platform)) return null;
    final path = await _appTempStore.prepare(developmentSessionId);
    return cockpitAppTempEnvironment(path);
  }

  Future<void> _releaseAppTemp(String developmentSessionId) async {
    try {
      await _appTempStore.release(developmentSessionId);
    } on Object catch (error) {
      await _logCleanupFailure(
        'Development application temporary directory cleanup failed: $error',
      );
    }
  }

  Future<bool> _probeHandle(
    CockpitDevelopmentSessionHandle handle, {
    required Uri baseUri,
    required bool readiness,
  }) {
    final remote = handle.remoteSessionHandle!;
    return _probe(
      platform: handle.platform,
      deviceId: handle.deviceId,
      hostPort: remote.hostPort,
      devicePort: remote.devicePort,
      baseUri: baseUri,
      authToken: handle.authToken,
      readiness: readiness,
    );
  }

  Future<CockpitWorkerDevelopmentSessionSnapshot> _snapshot(
    CockpitDevelopmentSessionSupervisor supervisor,
  ) async {
    for (var attempt = 0; attempt < 3; attempt += 1) {
      final handle = await supervisor.currentHandle();
      final status = await supervisor.currentStatus();
      if (handle.reloadGeneration == status.reloadGeneration) {
        return CockpitWorkerDevelopmentSessionSnapshot(
          handle: handle,
          status: status,
          supervisorLogPath: _sessionLogStore?.pathFor(
            handle.developmentSessionId,
          ),
        );
      }
    }
    throw StateError('Development session snapshot did not stabilize.');
  }

  Future<bool> _probe({
    required String platform,
    required String deviceId,
    required int hostPort,
    required int devicePort,
    required Uri baseUri,
    required String authToken,
    required bool readiness,
    Future<void> Function()? onBootstrapping,
  }) async {
    if (platform == 'android') {
      await _portForwarder.ensureForwarded(
        deviceId: deviceId,
        preferredHostPort: hostPort,
        devicePort: devicePort,
      );
    } else if (platform == 'ios' &&
        !cockpitLooksLikeIosSimulatorDeviceId(deviceId) &&
        baseUri.host == '127.0.0.1') {
      await _iosPortForwarder.ensureForwarded(
        deviceId: deviceId,
        preferredHostPort: hostPort,
        devicePort: devicePort,
        flutterExecutable: _sdkEnvironment.flutterExecutable,
      );
    }
    CockpitRemoteSessionStatus? status;
    try {
      final client = CockpitRemoteSessionClient(
        baseUri: baseUri,
        authToken: authToken,
      );
      if (!readiness) {
        return await client.ping();
      }
      if (onBootstrapping != null) {
        status = await client.readStatus();
      } else {
        return await client.ready();
      }
    } on Object {
      return false;
    }
    if (status.phase == 'bootstrapping') {
      await onBootstrapping();
    }
    try {
      return await CockpitRemoteSessionClient(
        baseUri: baseUri,
        authToken: authToken,
      ).ready();
    } on Object {
      return false;
    }
  }

  Future<void> _releasePortForwardForHandle(
    CockpitDevelopmentSessionHandle handle,
  ) async {
    final remote = handle.remoteSessionHandle;
    if (remote == null) return;
    await _releasePortForward(
      platform: handle.platform,
      deviceId: handle.deviceId,
      hostPort: remote.hostPort,
    );
  }

  Future<void> _releasePortForward({
    required String platform,
    required String deviceId,
    required int hostPort,
  }) async {
    if (platform != 'ios' ||
        cockpitLooksLikeIosSimulatorDeviceId(deviceId) ||
        hostPort <= 0) {
      return;
    }
    try {
      await _iosPortForwarder.removeForwarded(
        deviceId: deviceId,
        hostPort: hostPort,
      );
    } on Object catch (error) {
      await _logCleanupFailure('iOS port forwarding cleanup failed: $error');
    }
  }

  Future<void> _acquireRecoveredDeviceLease(
    CockpitDevelopmentSessionHandle handle,
  ) async {
    final leaseKey = _deviceLeaseKey(handle.platform, handle.deviceId);
    if (leaseKey == null ||
        _deviceLeases.containsKey(handle.developmentSessionId)) {
      return;
    }
    try {
      final coordinator = _hostCoordinator ?? _defaultHostCoordinator();
      final lease = await coordinator.acquire(
        resourceKey: leaseKey,
        workspacePath: handle.projectDir,
        sessionLabel: handle.developmentSessionId,
        ttl: _deviceLeaseTtl,
        wait: false,
      );
      _deviceLeases[handle.developmentSessionId] = lease;
      _startDeviceLeaseRenewer(handle.developmentSessionId, lease);
    } on CockpitHostResourceBusyException catch (error) {
      await _logCleanupFailure(
        'Device lease re-acquisition skipped during recovery: $error',
      );
    } on Object catch (error) {
      await _logCleanupFailure(
        'Device lease re-acquisition failed during recovery: $error',
      );
    }
  }

  void _startDeviceLeaseRenewer(
    String developmentSessionId,
    CockpitCoordinatorLeaseHandle lease,
  ) {
    final previous = _deviceLeaseRenewers.remove(developmentSessionId);
    if (previous != null) {
      unawaited(previous.cancel());
    }
    final ttl = lease.defaultTtl;
    final renewer = _DeviceLeaseRenewer();
    renewer.timer = Timer.periodic(
      CockpitHostCoordinator.renewalIntervalFor(ttl),
      (_) {
        if (renewer.cancelled || lease.isReleased || renewer.inFlight != null) {
          return;
        }
        renewer.inFlight = lease
            .renew(ttl: ttl)
            .then<void>(
              (_) {},
              onError: (Object error) =>
                  _logCleanupFailure('Device lease renewal failed: $error'),
            )
            .whenComplete(() => renewer.inFlight = null);
      },
    );
    _deviceLeaseRenewers[developmentSessionId] = renewer;
  }

  Future<void> _cancelDeviceLeaseRenewer(String developmentSessionId) async {
    final renewer = _deviceLeaseRenewers.remove(developmentSessionId);
    if (renewer != null) {
      await renewer.cancel();
    }
  }

  Future<void> _releaseDeviceLease(String developmentSessionId) async {
    await _cancelDeviceLeaseRenewer(developmentSessionId);
    final lease = _deviceLeases.remove(developmentSessionId);
    if (lease != null) {
      await _releaseDeviceLeaseHandle(lease);
    }
  }

  Future<void> _releaseDeviceLeaseHandle(
    CockpitCoordinatorLeaseHandle lease,
  ) async {
    try {
      await lease.release();
    } on Object catch (error) {
      await _logCleanupFailure('Device lease release failed: $error');
    }
  }

  Future<String> _resolveIosPortForwardFlutterExecutable(
    List<String> flutterCommand, {
    required String workingDirectory,
  }) async {
    if (flutterCommand.isEmpty) {
      return _sdkEnvironment.flutterExecutable;
    }
    if (flutterCommand.length == 1) {
      return flutterCommand.first;
    }
    final resolver = _flutterRootExecutableResolver;
    if (resolver != null) {
      return resolver(flutterCommand, workingDirectory: workingDirectory);
    }
    final result = await cockpitRunIsolatedProcess(
      flutterCommand.first,
      <String>[...flutterCommand.skip(1), '--version', '--machine'],
      workingDirectory: Directory(workingDirectory).existsSync()
          ? workingDirectory
          : null,
    );
    if (result.exitCode != 0) {
      throw StateError(
        'Unable to resolve Flutter SDK root from ${flutterCommand.join(' ')}: '
        '${result.stderr ?? result.stdout}',
      );
    }
    final decoded = jsonDecode('${result.stdout}');
    if (decoded is! Map<Object?, Object?>) {
      throw StateError(
        'Flutter machine output was not an object for '
        '${flutterCommand.join(' ')}.',
      );
    }
    final root = decoded['flutterRoot'];
    if (root is! String || root.trim().isEmpty) {
      throw StateError(
        'Flutter machine output did not include flutterRoot for '
        '${flutterCommand.join(' ')}.',
      );
    }
    return p.join(
      root.trim(),
      'bin',
      Platform.isWindows ? 'flutter.bat' : 'flutter',
    );
  }

  CockpitHostCoordinator _defaultHostCoordinator() =>
      CockpitHostCoordinator.forHome(
        CockpitHomePaths(CockpitHomeResolver.system().resolve()),
      );

  static String? _deviceLeaseKey(String platform, String deviceId) {
    final normalizedPlatform = platform.trim().toLowerCase();
    final normalizedDevice = deviceId.trim();
    if (normalizedDevice.isEmpty ||
        normalizedPlatform == 'web' ||
        normalizedPlatform == 'virtual' ||
        normalizedDevice.startsWith('remote:')) {
      return null;
    }
    return 'device:$normalizedPlatform:$normalizedDevice';
  }

  Future<void> _logCleanupFailure(String message) async {
    try {
      await _logger?.call(message);
    } on Object {
      // Cleanup diagnostics must never replace the authoritative launch error.
    }
  }

  Duration _remaining(DateTime deadline) {
    final remaining = deadline.difference(_utcNow());
    if (remaining <= Duration.zero) {
      throw TimeoutException('Development session launch timed out.');
    }
    return remaining;
  }

  Object _developmentLaunchFailure(Object error) {
    if (error is CockpitApplicationServiceException ||
        error is CockpitDevelopmentSessionFallbackException ||
        error is TimeoutException) {
      return error;
    }
    if (error is CockpitAndroidDeviceReadinessException) {
      return CockpitApplicationServiceException(
        code: error.code,
        message: error.message,
      );
    }
    if (error is StateError ||
        error is ProcessException ||
        error is FileSystemException ||
        error is CockpitFlutterRunMachineRequestException) {
      return CockpitApplicationServiceException(
        code: 'flutterLaunchFailed',
        message: _developmentLaunchFailureMessage(error),
        details: <String, Object?>{'cause': error.runtimeType.toString()},
      );
    }
    return error;
  }

  String _developmentLaunchFailureMessage(Object error) {
    if (error is StateError) return error.message.toString();
    if (error is CockpitFlutterRunMachineRequestException) {
      return error.message;
    }
    if (error is FileSystemException) {
      final path = error.path;
      return path == null ? error.message : '${error.message}: $path';
    }
    return '$error';
  }

  Future<void> _createSessionLog(String developmentSessionId) async {
    final store = _sessionLogStore;
    if (store == null) return;
    try {
      await store.create(developmentSessionId);
    } on Object catch (error) {
      await _logger?.call('Development session log creation failed: $error');
    }
  }

  Future<void> _logSession(String developmentSessionId, String message) async {
    final store = _sessionLogStore;
    final write = store?.append(developmentSessionId, message);
    await _logger?.call(message);
    if (write == null) return;
    try {
      await write;
    } on Object catch (error) {
      await _logger?.call('Development session log write failed: $error');
    }
  }

  Future<void> _flushSessionLog(String developmentSessionId) async {
    final store = _sessionLogStore;
    if (store == null) return;
    try {
      await store.flush(developmentSessionId);
    } on Object catch (error) {
      await _logCleanupFailure('Development session log flush failed: $error');
    }
  }

  Future<void> _flushAllSessionLogs() async {
    final store = _sessionLogStore;
    if (store == null) return;
    try {
      await store.flushAll();
    } on Object catch (error) {
      await _logCleanupFailure('Development session log flush failed: $error');
    }
  }
}

final class _DeviceLeaseRenewer {
  Timer? timer;
  Future<void>? inFlight;
  bool cancelled = false;

  Future<void> cancel() async {
    cancelled = true;
    timer?.cancel();
    timer = null;
    if (inFlight != null) {
      await inFlight;
    }
  }
}
