import 'dart:async';
import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../application/cockpit_app_handle.dart';
import '../application/cockpit_application_service_exception.dart';
import '../application/cockpit_stop_app_service.dart';
import '../adapters/cockpit_automation_adapter.dart';
import '../adapters/cockpit_capture_adapter.dart';
import '../adapters/cockpit_recording_adapter.dart';
import '../development/cockpit_development_probe.dart';
import '../development/cockpit_development_session_handle.dart';
import '../foundation/cockpit_ids.dart';
import '../foundation/cockpit_workspace_file_sandbox.dart';
import '../remote/cockpit_remote_automation_adapter.dart';
import '../remote/cockpit_remote_capture_adapter.dart';
import '../remote/cockpit_remote_performance_adapter.dart';
import '../remote/cockpit_remote_recording_adapter.dart';
import '../remote/cockpit_remote_session_client.dart';
import '../remote/cockpit_remote_world_adapter.dart';
import '../session/cockpit_remote_session_handle.dart';
import '../targets/cockpit_target_handle.dart';
import '../test/cockpit_test_action_lowerer.dart';
import '../test/cockpit_test_safety_policy.dart';
import '../system_control/cockpit_system_control_action_service.dart';
import '../system_control/cockpit_system_control_service.dart';
import '../system_control/cockpit_system_test_automation_adapter.dart';
import '../system_control/cockpit_system_test_evidence_adapters.dart';
import '../system_control/cockpit_system_test_target.dart';
import 'cockpit_case_run_adapter.dart';
import 'cockpit_worker_artifact_registry.dart';
import 'cockpit_worker_document_index.dart';
import 'cockpit_worker_resource_identity.dart';
import 'cockpit_worker_run_ownership_authority.dart';
import 'cockpit_worker_runtime_state_store.dart';
import 'cockpit_worker_value_reader.dart';
import 'cockpit_workspace_application_adapters.dart';
import 'cockpit_world_declaration_store.dart';

export 'cockpit_worker_runtime_state_store.dart'
    show
        CockpitFileWorkerRuntimeStateStore,
        CockpitInMemoryWorkerRuntimeStateStore,
        CockpitWorkerRuntimeStateStore;

part 'runtime_registry/handle_codec.dart';
part 'runtime_registry/persistence.dart';
part 'runtime_registry/session_lifecycle.dart';
part 'runtime_registry/targets.dart';

abstract interface class CockpitWorkerTargetResolver {
  Future<CockpitWorkerTargetBinding> requireTarget({
    required String workspaceId,
    required String targetId,
  });
}

typedef CockpitWorkerDevelopmentSessionAborter =
    Future<void> Function(CockpitDevelopmentSessionHandle handle);
typedef CockpitWorkerDevelopmentSessionRestarter =
    Future<CockpitDevelopmentSessionHandle> Function(
      CockpitDevelopmentSessionHandle handle,
    );

abstract interface class CockpitWorkerTargetRegistrar {
  Future<String> registerTarget(CockpitWorkerTargetRegistration registration);
}

final class CockpitWorkerTargetRegistration {
  const CockpitWorkerTargetRegistration({
    required this.workspaceId,
    required this.platform,
    required this.deviceId,
    this.entrypoint,
    this.entrypointSha256,
    this.flavor,
    this.appId,
    this.wdaUrl,
    this.cdpUrl,
    this.targetKind = CockpitTargetKind.flutterApp,
    this.mode = CockpitAppMode.development,
    this.environment = CockpitTestTargetEnvironment.unknown,
  });

  final String workspaceId;
  final String platform;
  final String deviceId;
  final String? entrypoint;
  final String? entrypointSha256;
  final String? flavor;
  final String? appId;
  final String? wdaUrl;
  final String? cdpUrl;
  final CockpitTargetKind targetKind;
  final CockpitAppMode mode;
  final CockpitTestTargetEnvironment environment;

  bool get usesSystemControl =>
      targetKind != CockpitTargetKind.flutterApp ||
      (entrypoint == null && appId != null);
}

final class CockpitWorkerTargetBinding {
  const CockpitWorkerTargetBinding({
    required this.targetId,
    required this.deviceResourceId,
    required this.projectDir,
    required this.launchEntrypoint,
    required this.registration,
    this.handle,
  });

  final String targetId;
  final String deviceResourceId;
  final String projectDir;
  final String? launchEntrypoint;
  final CockpitWorkerTargetRegistration registration;
  final CockpitTargetHandle? handle;
}

final class CockpitWorkerAppBinding {
  const CockpitWorkerAppBinding({
    required this.appId,
    required this.targetId,
    required this.handle,
    required this.updatedAt,
  });

  final String appId;
  final String targetId;
  final CockpitAppHandle handle;
  final DateTime updatedAt;
}

final class CockpitWorkerSessionBinding {
  const CockpitWorkerSessionBinding({
    required this.sessionId,
    required this.appId,
    required this.targetId,
    required this.deviceResourceId,
    required this.resourceId,
    required this.remoteHandle,
    required this.environment,
    required this.updatedAt,
    this.developmentHandle,
  });

  final String sessionId;
  final String appId;
  final String targetId;
  final String deviceResourceId;
  final String resourceId;
  final CockpitRemoteSessionHandle remoteHandle;
  final CockpitDevelopmentSessionHandle? developmentHandle;
  final CockpitTestTargetEnvironment environment;
  final DateTime updatedAt;
}

final class CockpitWorkerRecordingBinding {
  const CockpitWorkerRecordingBinding({
    required this.recordingId,
    required this.sessionId,
    required this.appId,
    required this.resourceId,
    required this.createdAt,
  });

  final String recordingId;
  final String sessionId;
  final String appId;
  final String resourceId;
  final DateTime createdAt;
}

final class CockpitWorkerRuntimeRegistry
    implements
        CockpitWorkerTargetResolver,
        CockpitWorkerTargetRegistrar,
        CockpitWorkerSessionProvider,
        CockpitWorkerApplicationResourceResolver,
        CockpitWorkerArtifactRegistry {
  static const int maximumTargets = 10000;
  static const int maximumApps = 10000;
  static const int maximumSessions = 10000;
  static const int maximumRecordings = 10000;
  static const int maximumArtifacts = 100000;
  static const int maximumRetainedProbes = 10000;
  static const int maximumTransientSnapshots = 10000;

  CockpitWorkerRuntimeRegistry({
    required this.workspaceId,
    required this.workspaceRoot,
    required this.stateRoot,
    required CockpitWorkerRuntimeStateStore stateStore,
    CockpitStopAppService? stopAppService,
    CockpitWorkerDevelopmentSessionAborter? developmentSessionAborter,
    CockpitWorkerDevelopmentSessionRestarter? developmentSessionRestarter,
    CockpitWorkerRunOwnershipAuthority? runOwnershipAuthority,
    CockpitSystemControlService? systemControlService,
    CockpitSystemControlActionService? systemActionService,
    CockpitTokenGenerator? tokenGenerator,
    CockpitWorldDeclarationStore? worldDeclarations,
    DateTime Function()? utcNow,
  }) : _stateStore = stateStore,
       _stopAppService = stopAppService ?? CockpitStopAppService(),
       _developmentSessionAborter = developmentSessionAborter,
       _developmentSessionRestarter = developmentSessionRestarter,
       _runOwnershipAuthority =
           runOwnershipAuthority ??
           const CockpitDenyAllWorkerRunOwnershipAuthority(),
       _tokenGenerator = tokenGenerator ?? CockpitSecureTokenGenerator(),
       _worldDeclarations =
           worldDeclarations ?? CockpitWorldDeclarationStore.memory(),
       _utcNow = utcNow ?? (() => DateTime.now().toUtc()) {
    _systemControlService =
        systemControlService ?? CockpitSystemControlService();
    _systemActionService =
        systemActionService ??
        CockpitSystemControlActionService(
          systemControlService: _systemControlService,
        );
    workerId(workspaceId, r'$.workspaceId');
    workerString(workspaceRoot, r'$.workspaceRoot', maximum: 32768);
    workerString(stateRoot, r'$.stateRoot', maximum: 32768);
    if (!p.isAbsolute(stateRoot) || p.normalize(stateRoot) != stateRoot) {
      throw const FormatException(
        'Worker runtime state root must be absolute and normalized.',
      );
    }
  }

  final String workspaceId;
  final String workspaceRoot;
  final String stateRoot;
  final CockpitWorkerRuntimeStateStore _stateStore;
  final CockpitStopAppService _stopAppService;
  final CockpitWorkerDevelopmentSessionAborter? _developmentSessionAborter;
  final CockpitWorkerDevelopmentSessionRestarter? _developmentSessionRestarter;
  final CockpitWorkerRunOwnershipAuthority _runOwnershipAuthority;
  final CockpitTokenGenerator _tokenGenerator;
  final CockpitWorldDeclarationStore _worldDeclarations;
  final DateTime Function() _utcNow;
  late final CockpitSystemControlService _systemControlService;
  late final CockpitSystemControlActionService _systemActionService;

  final Map<String, CockpitWorkerTargetBinding> _targets =
      <String, CockpitWorkerTargetBinding>{};
  final Map<String, CockpitWorkerAppBinding> _apps =
      <String, CockpitWorkerAppBinding>{};
  final Map<String, CockpitWorkerSessionBinding> _sessions =
      <String, CockpitWorkerSessionBinding>{};
  final Map<String, CockpitWorkerRecordingBinding> _recordings =
      <String, CockpitWorkerRecordingBinding>{};
  final Map<String, CockpitWorkerArtifactBinding> _artifacts =
      <String, CockpitWorkerArtifactBinding>{};
  final Map<String, _ProbeBinding> _probes = <String, _ProbeBinding>{};
  final Set<String> _authorizedRunIds = <String>{};
  // Snapshot refs are process-lifetime capabilities, cleared on owner teardown
  // or worker restart and intentionally excluded from persisted state.
  final Map<String, _SnapshotBinding> _snapshots = <String, _SnapshotBinding>{};
  final Map<(String, String), String> _snapshotRefsByIdentity =
      <(String, String), String>{};
  Future<void> _tail = Future<void>.value();
  var _loaded = false;

  @override
  Future<String> registerTarget(CockpitWorkerTargetRegistration registration) =>
      _locked(() async {
        await _ensureLoaded();
        _validateRegistration(registration);
        await _validateTargetEntrypointCurrent(registration);
        final project = _resolveTargetProject(
          registration,
          requireProject: true,
        );
        final reusable = _selectReusableDevelopmentTarget(registration);
        if (reusable != null) {
          if (_pruneDevelopmentTargetRegistrations(
            registration,
            keepTargetId: reusable.targetId,
          )) {
            await _persist();
          }
          return reusable.targetId;
        }
        _pruneDevelopmentTargetRegistrations(registration);
        final targetId = _newId('tg');
        _targets[targetId] = CockpitWorkerTargetBinding(
          targetId: targetId,
          deviceResourceId: cockpitCanonicalDeviceResourceId(
            platform: registration.platform,
            deviceId: registration.deviceId,
          ),
          projectDir: project.projectDir,
          launchEntrypoint: project.launchEntrypoint,
          registration: registration,
        );
        await _persist();
        return targetId;
      });

  @override
  Future<CockpitWorkerTargetBinding> requireTarget({
    required String workspaceId,
    required String targetId,
  }) => _locked(() async {
    await _ensureLoaded();
    _requireWorkspace(workspaceId);
    workerId(targetId, r'$.targetId');
    final target =
        _targets[targetId] ?? (throw _unknownReference('target', targetId));
    return target;
  });

  Future<List<CockpitWorkerTargetBinding>> listTargets() => _locked(() async {
    await _ensureLoaded();
    final result = _targets.values.toList(growable: false)
      ..sort((left, right) => left.targetId.compareTo(right.targetId));
    return List<CockpitWorkerTargetBinding>.unmodifiable(result);
  });

  Future<CockpitWorkerTargetBinding> readTarget(String targetId) =>
      _locked(() async {
        await _ensureLoaded();
        workerId(targetId, r'$.targetId');
        return _targets[targetId] ??
            (throw _unknownReference('target', targetId));
      });

  Future<Map<String, String>> latestSessionIdsByTarget() => _locked(() async {
    await _ensureLoaded();
    final latest = <String, CockpitWorkerSessionBinding>{};
    for (final session in _sessions.values) {
      final current = latest[session.targetId];
      if (current == null || session.updatedAt.isAfter(current.updatedAt)) {
        latest[session.targetId] = session;
      }
    }
    return Map<String, String>.unmodifiable(<String, String>{
      for (final entry in latest.entries) entry.key: entry.value.sessionId,
    });
  });

  @override
  Future<CockpitWorkerApplicationResourcePlan> resolveApplicationResourcePlan({
    required String kind,
    required Map<String, Object?> input,
  }) => _locked(() async {
    await _ensureLoaded();
    if (kind == 'world.clear') {
      final sessionValue = input['sessionId'];
      final targetValue = input['targetId'];
      if ((sessionValue == null) == (targetValue == null)) {
        throw const FormatException(
          'world.clear requires exactly one of sessionId or targetId.',
        );
      }
      if (sessionValue != null) {
        final sessionId = workerId(sessionValue, r'$.input.sessionId');
        return _sessionResourcePlan(
          _sessions[sessionId] ??
              (throw _unknownReference('session', sessionId)),
        );
      }
      final targetId = workerId(targetValue, r'$.input.targetId');
      final target =
          _targets[targetId] ?? (throw _unknownReference('target', targetId));
      return CockpitWorkerApplicationResourcePlan(
        primaryResourceId: target.deviceResourceId,
        requiresPort: false,
      );
    }
    if (kind == 'system.action') {
      final targetId = _systemActionTargetId(input);
      final target =
          _targets[targetId] ?? (throw _unknownReference('target', targetId));
      return CockpitWorkerApplicationResourcePlan(
        primaryResourceId: target.deviceResourceId,
        requiresPort: false,
      );
    }
    if (_targetResourceKinds.contains(kind)) {
      final targetId = workerId(input['targetId'], r'$.input.targetId');
      final target =
          _targets[targetId] ?? (throw _unknownReference('target', targetId));
      if (kind != 'target.inspect') {
        await _validateTargetEntrypointCurrent(target.registration);
      }
      return CockpitWorkerApplicationResourcePlan(
        primaryResourceId: target.deviceResourceId,
        requiresPort:
            kind != 'target.launch' || !target.registration.usesSystemControl,
      );
    }
    if (kind == 'app.stop' || kind == 'app.get') {
      final appId = workerId(input['appId'], r'$.input.appId');
      final sessions = _sessions.values
          .where((binding) => binding.appId == appId)
          .toList(growable: false);
      if (sessions.length != 1) throw _unknownReference('app session', appId);
      return _sessionResourcePlan(sessions.single);
    }
    if (_sessionResourceKinds.contains(kind)) {
      final sessionId = workerId(input['sessionId'], r'$.input.sessionId');
      return _sessionResourcePlan(
        _sessions[sessionId] ?? (throw _unknownReference('session', sessionId)),
      );
    }
    if (kind == 'recording.stop') {
      final recordingId = workerId(
        input['recordingId'],
        r'$.input.recordingId',
      );
      final recording =
          _recordings[recordingId] ??
          (throw _unknownReference('recording', recordingId));
      return _sessionResourcePlan(
        _sessions[recording.sessionId] ??
            (throw _unknownReference('recording session', recordingId)),
      );
    }
    if (kind == 'shell.run') {
      return CockpitWorkerApplicationResourcePlan(
        primaryResourceId: cockpitCanonicalWorkspaceResourceId(workspaceId),
      );
    }
    throw FormatException('No canonical resource identity for $kind.');
  });

  String _systemActionTargetId(Map<String, Object?> input) {
    final targetValue = input['targetId'];
    final sessionValue = input['sessionId'];
    if ((targetValue == null) == (sessionValue == null)) {
      throw const FormatException(
        'system.action requires exactly one of targetId or sessionId.',
      );
    }
    if (sessionValue != null) {
      final sessionId = workerId(sessionValue, r'$.input.sessionId');
      return (_sessions[sessionId] ??
              (throw _unknownReference('session', sessionId)))
          .targetId;
    }
    return workerId(targetValue, r'$.input.targetId');
  }

  CockpitWorkerApplicationResourcePlan _sessionResourcePlan(
    CockpitWorkerSessionBinding session,
  ) => CockpitWorkerApplicationResourcePlan(
    primaryResourceId: session.resourceId,
    deviceResourceId: session.deviceResourceId,
  );

  Future<CockpitWorkerTargetBinding> recordTargetHandle({
    required String targetId,
    required CockpitTargetHandle handle,
  }) => _locked(() async {
    await _ensureLoaded();
    final current =
        _targets[targetId] ?? (throw _unknownReference('target', targetId));
    await _handlePersistence.validateTarget(handle);
    final updated = CockpitWorkerTargetBinding(
      targetId: targetId,
      deviceResourceId: current.deviceResourceId,
      projectDir: current.projectDir,
      launchEntrypoint: current.launchEntrypoint,
      registration: current.registration,
      handle: handle,
    );
    _targets[targetId] = updated;
    await _persist();
    return updated;
  });

  Future<CockpitWorkerAppBinding> recordApp({
    required String targetId,
    required CockpitAppHandle handle,
  }) => _locked(() async {
    await _ensureLoaded();
    final target =
        _targets[targetId] ?? (throw _unknownReference('target', targetId));
    await _handlePersistence.validateApp(handle);
    final binding = _recordAppInMemory(target: target, handle: handle);
    await _persist();
    return binding;
  });

  Future<CockpitWorkerAppBinding> recordLaunchedApp({
    required String targetId,
    required CockpitTargetHandle targetHandle,
    required CockpitAppHandle appHandle,
  }) => _locked(() async {
    await _ensureLoaded();
    final target =
        _targets[targetId] ?? (throw _unknownReference('target', targetId));
    await _handlePersistence.validateTarget(targetHandle);
    await _handlePersistence.validateApp(appHandle);
    final updatedTarget = CockpitWorkerTargetBinding(
      targetId: target.targetId,
      deviceResourceId: target.deviceResourceId,
      projectDir: target.projectDir,
      launchEntrypoint: target.launchEntrypoint,
      registration: target.registration,
      handle: targetHandle,
    );
    _targets[targetId] = updatedTarget;
    final binding = _recordAppInMemory(
      target: updatedTarget,
      handle: appHandle,
    );
    await _persist();
    return binding;
  });

  Future<CockpitWorkerAppBinding> recordSystemTargetLaunch({
    required String targetId,
    required DateTime launchedAt,
    int? processId,
  }) => _locked(() async {
    await _ensureLoaded();
    final target =
        _targets[targetId] ?? (throw _unknownReference('target', targetId));
    if (!target.registration.usesSystemControl) {
      throw const FormatException(
        'Remote targets must be recorded from their launched app handle.',
      );
    }
    final runtimeTarget =
        target.registration.entrypoint ??
        target.registration.appId ??
        target.registration.targetKind.name;
    final baseUrl = Uri(
      scheme: 'cockpit-system',
      path: '/$targetId',
    ).toString();
    final remote = CockpitRemoteSessionHandle(
      platform: target.registration.platform,
      deviceId: target.registration.deviceId,
      projectDir: target.projectDir,
      target: runtimeTarget,
      appId: targetId,
      platformAppId: target.registration.appId,
      processId: processId,
      host: 'system',
      hostPort: 0,
      devicePort: 0,
      baseUrl: baseUrl,
      launchedAt: launchedAt.toUtc(),
    );
    final app = CockpitAppHandle(
      appId: targetId,
      mode: CockpitAppMode.automation,
      platform: target.registration.platform,
      deviceId: target.registration.deviceId,
      projectDir: target.projectDir,
      target: runtimeTarget,
      baseUrl: baseUrl,
      launchedAt: launchedAt.toUtc(),
      platformAppId: target.registration.appId,
      processId: processId,
      remoteSession: remote,
    );
    final targetHandle = CockpitTargetHandle(
      targetId: targetId,
      targetKind: target.registration.targetKind,
      platform: target.registration.platform,
      deviceId: target.registration.deviceId,
      projectDir: target.projectDir,
      target: runtimeTarget,
      connection: CockpitTargetConnection(baseUrl: baseUrl),
      launchedAt: launchedAt.toUtc(),
      metadata: <String, Object?>{
        'appId': targetId,
        'appMode': CockpitAppMode.automation.jsonValue,
        if (target.registration.appId != null)
          'platformAppId': target.registration.appId,
        'processId': ?processId,
        'remoteSession': remote.toJson(),
      },
    );
    await _handlePersistence.validateTarget(targetHandle);
    await _handlePersistence.validateApp(app);
    final updatedTarget = CockpitWorkerTargetBinding(
      targetId: target.targetId,
      deviceResourceId: target.deviceResourceId,
      projectDir: target.projectDir,
      launchEntrypoint: target.launchEntrypoint,
      registration: target.registration,
      handle: targetHandle,
    );
    _targets[targetId] = updatedTarget;
    final binding = _recordAppInMemory(target: updatedTarget, handle: app);
    await _persist();
    return binding;
  });

  CockpitWorkerAppBinding _recordAppInMemory({
    required CockpitWorkerTargetBinding target,
    required CockpitAppHandle handle,
  }) {
    final existing = _apps.values
        .where((binding) => binding.handle.appId == handle.appId)
        .firstOrNull;
    final appId = existing?.appId ?? _newId('ap');
    if (existing != null &&
        !_sameOptionalRemoteHandle(
          existing.handle.remoteSession,
          handle.remoteSession,
        )) {
      _removeAppSessionsInMemory(appId);
    }
    final binding = CockpitWorkerAppBinding(
      appId: appId,
      targetId: target.targetId,
      handle: handle,
      updatedAt: _utcNow(),
    );
    _apps[appId] = binding;
    final remoteHandle = handle.remoteSession;
    if (remoteHandle != null) {
      _recordSessionInMemory(
        appId: appId,
        targetId: target.targetId,
        remoteHandle: remoteHandle,
        developmentHandle: handle.developmentSession,
        environment: target.registration.environment,
      );
    }
    return binding;
  }

  void _removeAppSessionsInMemory(String appId) {
    final sessionIds = <String>{
      for (final session in _sessions.values)
        if (session.appId == appId) session.sessionId,
    };
    if (sessionIds.isEmpty) {
      return;
    }
    final recordingIds = <String>{
      for (final recording in _recordings.values)
        if (recording.appId == appId ||
            sessionIds.contains(recording.sessionId))
          recording.recordingId,
    };
    _sessions.removeWhere(
      (_, session) => sessionIds.contains(session.sessionId),
    );
    _recordings.removeWhere(
      (_, recording) => recordingIds.contains(recording.recordingId),
    );
    _probes.removeWhere((_, probe) => sessionIds.contains(probe.sessionId));
    _removeSnapshotsForSessions(sessionIds);
    _removeOwnedArtifacts(sessionIds: sessionIds, recordingIds: recordingIds);
  }

  Future<CockpitWorkerAppBinding> requireApp(String appId) => _locked(() async {
    await _ensureLoaded();
    workerId(appId, r'$.appId');
    return _apps[appId] ?? (throw _unknownReference('app', appId));
  });

  Future<List<CockpitWorkerAppBinding>> listApps() => _locked(() async {
    await _ensureLoaded();
    final result = _apps.values.toList(growable: false)
      ..sort((left, right) => right.updatedAt.compareTo(left.updatedAt));
    return List<CockpitWorkerAppBinding>.unmodifiable(result);
  });

  Future<CockpitWorkerAppBinding?> latestAppForTarget(String targetId) =>
      _locked(() async {
        await _ensureLoaded();
        final matches =
            _apps.values
                .where((binding) => binding.targetId == targetId)
                .toList(growable: false)
              ..sort(
                (left, right) => right.updatedAt.compareTo(left.updatedAt),
              );
        return matches.firstOrNull;
      });

  Future<CockpitWorkerSessionBinding> requireSession(String sessionId) =>
      _locked(() async {
        await _ensureLoaded();
        workerId(sessionId, r'$.sessionId');
        return _sessions[sessionId] ??
            (throw _unknownReference('session', sessionId));
      });

  Future<String> sessionIdForApp(String appId) => _locked(() async {
    await _ensureLoaded();
    final matches =
        _sessions.values
            .where((binding) => binding.appId == appId)
            .toList(growable: false)
          ..sort((left, right) => right.updatedAt.compareTo(left.updatedAt));
    if (matches.isEmpty) throw _unknownReference('app session', appId);
    return matches.first.sessionId;
  });

  Future<CockpitWorkerSessionBinding> updateDevelopmentSession(
    String sessionId,
    CockpitDevelopmentSessionHandle handle,
  ) => _locked(() async {
    await _ensureLoaded();
    final current =
        _sessions[sessionId] ?? (throw _unknownReference('session', sessionId));
    final remote = handle.remoteSessionHandle;
    if (remote == null) {
      throw const CockpitApplicationServiceException(
        code: 'workerSessionInvalid',
        message: 'Development session has no remote automation handle.',
      );
    }
    final currentHandle = current.developmentHandle;
    if (currentHandle != null &&
        currentHandle.developmentSessionId == handle.developmentSessionId &&
        handle.reloadGeneration < currentHandle.reloadGeneration) {
      final app = _apps[current.appId];
      if (app != null &&
          _syncTargetHandleFromApp(current.targetId, app.handle)) {
        await _persist();
      }
      return current;
    }
    if (_sameOptionalDevelopmentHandle(current.developmentHandle, handle)) {
      final app = _apps[current.appId];
      if (app != null &&
          _syncTargetHandleFromApp(current.targetId, app.handle)) {
        await _persist();
      }
      return current;
    }
    await _handlePersistence.validateDevelopment(handle);
    final updated = CockpitWorkerSessionBinding(
      sessionId: current.sessionId,
      appId: current.appId,
      targetId: current.targetId,
      deviceResourceId: current.deviceResourceId,
      resourceId: current.resourceId,
      remoteHandle: remote,
      developmentHandle: handle,
      environment: current.environment,
      updatedAt: _utcNow(),
    );
    _sessions[sessionId] = updated;
    final app = _apps[current.appId];
    if (app != null) {
      final refreshedApp = CockpitAppHandle.fromDevelopmentSession(
        handle,
        supervisorLogPath: app.handle.supervisorLogPath,
      );
      _apps[current.appId] = CockpitWorkerAppBinding(
        appId: app.appId,
        targetId: app.targetId,
        handle: refreshedApp,
        updatedAt: updated.updatedAt,
      );
      _syncTargetHandleFromApp(current.targetId, refreshedApp);
    }
    await _persist();
    return updated;
  });

  Future<void> removeApp(String appId) => _locked(() async {
    await _ensureLoaded();
    final app = _apps.remove(appId);
    if (app == null) throw _unknownReference('app', appId);
    _clearTargetHandleForApp(app);
    final sessionIds = <String>{
      for (final binding in _sessions.values)
        if (binding.appId == appId) binding.sessionId,
    };
    final recordingIds = <String>{
      for (final binding in _recordings.values)
        if (binding.appId == appId || sessionIds.contains(binding.sessionId))
          binding.recordingId,
    };
    _sessions.removeWhere((_, binding) => binding.appId == appId);
    _recordings.removeWhere(
      (_, binding) =>
          binding.appId == appId || sessionIds.contains(binding.sessionId),
    );
    _probes.removeWhere((_, binding) => sessionIds.contains(binding.sessionId));
    _removeSnapshotsForSessions(sessionIds);
    _removeOwnedArtifacts(sessionIds: sessionIds, recordingIds: recordingIds);
    await _persist();
  });

  Future<void> removeSession(String sessionId) => _locked(() async {
    await _ensureLoaded();
    if (_sessions.remove(sessionId) == null) {
      throw _unknownReference('session', sessionId);
    }
    final recordingIds = <String>{
      for (final binding in _recordings.values)
        if (binding.sessionId == sessionId) binding.recordingId,
    };
    _recordings.removeWhere((_, binding) => binding.sessionId == sessionId);
    _probes.removeWhere((_, binding) => binding.sessionId == sessionId);
    _removeSnapshotsForSessions(<String>{sessionId});
    _removeOwnedArtifacts(
      sessionIds: <String>{sessionId},
      recordingIds: recordingIds,
    );
    await _persist();
  });

  Future<void> invalidateDevelopmentSessions() => _locked(() async {
    await _ensureLoaded();
    final appIds = <String>{
      for (final binding in _sessions.values)
        if (binding.developmentHandle != null) binding.appId,
    };
    final sessionIds = <String>{
      for (final binding in _sessions.values)
        if (binding.developmentHandle != null) binding.sessionId,
    };
    final recordingIds = <String>{
      for (final binding in _recordings.values)
        if (sessionIds.contains(binding.sessionId)) binding.recordingId,
    };
    for (final app in _apps.values) {
      if (appIds.contains(app.appId)) _clearTargetHandleForApp(app);
    }
    _apps.removeWhere((id, _) => appIds.contains(id));
    _sessions.removeWhere((id, _) => sessionIds.contains(id));
    _recordings.removeWhere(
      (_, binding) => sessionIds.contains(binding.sessionId),
    );
    _probes.removeWhere((_, binding) => sessionIds.contains(binding.sessionId));
    _removeSnapshotsForSessions(sessionIds);
    _removeOwnedArtifacts(sessionIds: sessionIds, recordingIds: recordingIds);
    await _persist();
  });

  Future<CockpitWorkerRecordingBinding> recordRecording({
    required String sessionId,
  }) => _locked(() async {
    await _ensureLoaded();
    final session =
        _sessions[sessionId] ?? (throw _unknownReference('session', sessionId));
    final binding = CockpitWorkerRecordingBinding(
      recordingId: _newId('rc'),
      sessionId: sessionId,
      appId: session.appId,
      resourceId: session.resourceId,
      createdAt: _utcNow(),
    );
    _recordings[binding.recordingId] = binding;
    await _persist();
    return binding;
  });

  Future<CockpitWorkerRecordingBinding> requireRecording(String recordingId) =>
      _locked(() async {
        await _ensureLoaded();
        workerId(recordingId, r'$.recordingId');
        return _recordings[recordingId] ??
            (throw _unknownReference('recording', recordingId));
      });

  Future<void> flush() => _locked(() async {
    await _ensureLoaded();
    await _persist();
  });

  Future<void> removeRecording(String recordingId) => _locked(() async {
    await _ensureLoaded();
    if (_recordings.remove(recordingId) == null) {
      throw _unknownReference('recording', recordingId);
    }
    _removeOwnedArtifacts(recordingIds: <String>{recordingId});
    await _persist();
  });

  @override
  Future<CockpitWorkerArtifactBinding> registerArtifact({
    required String ownerKind,
    required String ownerId,
    required String kind,
    required String name,
    required String mediaType,
    required String retainedPath,
  }) => _locked(() async {
    await _ensureLoaded();
    if (!const <String>{'run', 'session', 'recording'}.contains(ownerKind)) {
      throw const FormatException('Artifact owner kind is invalid.');
    }
    workerId(ownerId, r'$.ownerId');
    workerId(kind, r'$.kind');
    workerString(name, r'$.name', maximum: 512);
    workerString(mediaType, r'$.mediaType', maximum: 128);
    workerString(retainedPath, r'$.retainedPath', maximum: 32768);
    if (ownerKind == 'run') {
      await _requireOwnedRunIds(<String>{ownerId});
    }
    final normalizedPath = p.normalize(p.absolute(retainedPath));
    if (!p.isAbsolute(retainedPath) ||
        name.contains('/') ||
        name.contains(r'\')) {
      throw const FormatException('Artifact path metadata is invalid.');
    }
    await _validateRetainedArtifactPath(
      normalizedPath,
      allowDirectory: kind == 'caseAttemptBundle',
      ownerKind: ownerKind,
      ownerId: ownerId,
    );
    final existing = _artifacts.values
        .where(
          (binding) =>
              binding.ownerKind == ownerKind &&
              binding.ownerId == ownerId &&
              binding.kind == kind &&
              binding.retainedPath == normalizedPath,
        )
        .firstOrNull;
    if (existing != null) return existing;
    final binding = CockpitWorkerArtifactBinding(
      artifactId: _newId('ar'),
      ownerKind: ownerKind,
      ownerId: ownerId,
      kind: kind,
      name: name,
      mediaType: mediaType,
      retainedPath: normalizedPath,
      createdAt: _utcNow(),
    );
    _artifacts[binding.artifactId] = binding;
    await _persist();
    return binding;
  });

  @override
  Future<CockpitWorkerArtifactBinding> requireArtifact(String artifactId) =>
      _locked(() async {
        await _ensureLoaded();
        workerId(artifactId, r'$.artifactId');
        final binding =
            _artifacts[artifactId] ??
            (throw _unknownReference('artifact', artifactId));
        if (binding.ownerKind == 'run') {
          await _requireOwnedRunIds(<String>{binding.ownerId});
        }
        await _validateRetainedArtifactPath(
          binding.retainedPath,
          allowDirectory: binding.kind == 'caseAttemptBundle',
          ownerKind: binding.ownerKind,
          ownerId: binding.ownerId,
        );
        return binding;
      });

  Future<void> _requireOwnedRunIds(Set<String> runIds) async {
    if (runIds.isEmpty) return;
    final candidates = Set<String>.unmodifiable(runIds);
    final owned = await _runOwnershipAuthority.findOwnedRunIds(
      workspaceId: workspaceId,
      candidateRunIds: candidates,
    );
    if (owned.length != candidates.length || !owned.containsAll(candidates)) {
      throw const FormatException(
        'Run-owned artifact references an unknown case run.',
      );
    }
  }

  Future<void> _validateRetainedArtifactPath(
    String retainedPath, {
    required bool allowDirectory,
    required String ownerKind,
    required String ownerId,
  }) async {
    if (!_isLexicallyConfinedArtifactPath(retainedPath)) {
      throw const FormatException(
        'Retained artifact path escapes the worker state root.',
      );
    }
    final type = await FileSystemEntity.type(retainedPath, followLinks: false);
    final allowed =
        type == FileSystemEntityType.file ||
        allowDirectory && type == FileSystemEntityType.directory;
    if (!allowed) {
      throw FileSystemException(
        'Retained artifact has an invalid type.',
        retainedPath,
      );
    }
    final canonical = p.normalize(
      type == FileSystemEntityType.directory
          ? await Directory(retainedPath).resolveSymbolicLinks()
          : await File(retainedPath).resolveSymbolicLinks(),
    );
    if (!p.equals(canonical, retainedPath) ||
        !_isLexicallyConfinedArtifactPath(canonical)) {
      throw FileSystemException(
        'Retained artifact resolves outside the worker state root.',
        retainedPath,
      );
    }
    final retainedOwnerRoot = _artifactOwnerRoot(ownerKind, ownerId);
    if (!p.isWithin(retainedOwnerRoot, canonical)) {
      throw FileSystemException(
        'Retained artifact escapes its owner authority.',
        retainedPath,
      );
    }
    if (type == FileSystemEntityType.directory) {
      if (ownerKind != 'run' || !p.isWithin(retainedOwnerRoot, canonical)) {
        throw FileSystemException(
          'Retained bundle escapes its run owner authority.',
          retainedPath,
        );
      }
      await for (final entity in Directory(
        retainedPath,
      ).list(recursive: true, followLinks: false)) {
        final nestedType = await FileSystemEntity.type(
          entity.path,
          followLinks: false,
        );
        if (nestedType != FileSystemEntityType.file &&
            nestedType != FileSystemEntityType.directory) {
          throw FileSystemException(
            'Retained bundle contains an invalid entry.',
            entity.path,
          );
        }
        final nestedCanonical = p.normalize(
          nestedType == FileSystemEntityType.directory
              ? await Directory(entity.path).resolveSymbolicLinks()
              : await File(entity.path).resolveSymbolicLinks(),
        );
        if (!p.equals(nestedCanonical, entity.path) ||
            !p.isWithin(canonical, nestedCanonical)) {
          throw FileSystemException(
            'Retained bundle entry escapes its committed root.',
            entity.path,
          );
        }
      }
    }
    if (type == FileSystemEntityType.file) {
      RandomAccessFile? handle;
      try {
        handle = await File(retainedPath).open(mode: FileMode.read);
        await handle.read(1);
      } finally {
        await handle?.close();
      }
    }
  }

  bool _isLexicallyConfinedArtifactPath(String retainedPath) =>
      p.isAbsolute(retainedPath) &&
      p.normalize(retainedPath) == retainedPath &&
      p.isWithin(stateRoot, retainedPath);

  Future<String> recordProbe({
    required String sessionId,
    required CockpitDevelopmentProbe probe,
  }) => _locked(() async {
    await _ensureLoaded();
    final session = _sessions[sessionId];
    if (session == null) {
      throw _unknownReference('session', sessionId);
    }
    final developmentSessionId =
        session.developmentHandle?.developmentSessionId;
    if (developmentSessionId == null ||
        probe.sessionId != developmentSessionId) {
      throw const FormatException('Probe session ownership is invalid.');
    }
    if (_probes.length >= maximumRetainedProbes) {
      throw const CockpitApplicationServiceException(
        code: 'workerProbeCapacityExceeded',
        message: 'Worker probe retention capacity is exhausted.',
      );
    }
    final probeId = _newId('pb');
    _probes[probeId] = _ProbeBinding(
      probeId: probeId,
      sessionId: sessionId,
      probe: probe,
    );
    await _persist();
    return probeId;
  });

  Future<CockpitDevelopmentProbe> requireProbe({
    required String sessionId,
    required String probeId,
  }) => _locked(() async {
    await _ensureLoaded();
    workerId(probeId, r'$.probeId');
    final binding = _probes[probeId];
    if (binding == null || binding.sessionId != sessionId) {
      throw _unknownReference('probe', probeId);
    }
    return binding.probe;
  });

  Future<String> recordSnapshotRef({
    required String sessionId,
    required String retainedRef,
  }) => _serialized(() async {
    await _ensureLoaded();
    if (!_sessions.containsKey(sessionId)) {
      throw _unknownReference('session', sessionId);
    }
    workerString(retainedRef, r'$.snapshotRef', maximum: 512);
    final identity = (sessionId, retainedRef);
    final existing = _snapshotRefsByIdentity[identity];
    if (existing != null) return existing;
    if (_snapshots.length >= maximumTransientSnapshots) {
      throw const CockpitApplicationServiceException(
        code: 'workerSnapshotCapacityExceeded',
        message: 'Worker snapshot reference capacity is exhausted.',
      );
    }
    final snapshotRef = _newId('sn');
    _snapshots[snapshotRef] = _SnapshotBinding(
      snapshotRef: snapshotRef,
      sessionId: sessionId,
      retainedRef: retainedRef,
    );
    _snapshotRefsByIdentity[identity] = snapshotRef;
    return snapshotRef;
  });

  void _removeSnapshotsForSessions(Set<String> sessionIds) {
    if (sessionIds.isEmpty) return;
    _snapshots.removeWhere(
      (_, binding) => sessionIds.contains(binding.sessionId),
    );
    _snapshotRefsByIdentity.removeWhere(
      (identity, _) => sessionIds.contains(identity.$1),
    );
  }

  Future<String?> resolveSnapshotRef({
    required String sessionId,
    required Object? snapshotRef,
  }) => _serialized(() async {
    await _ensureLoaded();
    if (snapshotRef == null) return null;
    final opaque = workerId(snapshotRef, r'$.snapshotRef');
    final binding = _snapshots[opaque];
    if (binding == null || binding.sessionId != sessionId) {
      throw _unknownReference('snapshot', opaque);
    }
    return binding.retainedRef;
  });

  String? publicAppIdForInternal(String internalAppId) => _apps.values
      .where((binding) => binding.handle.appId == internalAppId)
      .firstOrNull
      ?.appId;

  String? publicSessionIdForInternal(String internalSessionId) => _sessions
      .values
      .where(
        (binding) =>
            binding.remoteHandle.appId == internalSessionId ||
            binding.developmentHandle?.developmentSessionId ==
                internalSessionId,
      )
      .firstOrNull
      ?.sessionId;

  @override
  Future<CockpitWorkerHealthySession> selectHealthySession({
    required String? targetId,
    required CockpitTestTargetRequirements requirements,
    String? preferredResourceId,
  }) => _locked(() async {
    await _ensureLoaded();
    if (requirements.targetKind != CockpitTargetKind.flutterApp.name) {
      return _selectHealthySystemSession(
        targetId: targetId,
        requirements: requirements,
        preferredResourceId: preferredResourceId,
      );
    }
    final candidates =
        _sessions.values
            .where((binding) {
              if (targetId != null && binding.targetId != targetId) {
                return false;
              }
              if (preferredResourceId != null &&
                  binding.resourceId != preferredResourceId) {
                return false;
              }
              if (requirements.appId != null &&
                  binding.appId != requirements.appId) {
                return false;
              }
              return requirements.platform == 'flutter' ||
                  binding.remoteHandle.platform == requirements.platform;
            })
            .toList(growable: false)
          ..sort((left, right) => right.updatedAt.compareTo(left.updatedAt));
    for (final candidate in candidates) {
      final client = CockpitRemoteSessionClient(
        baseUri: candidate.remoteHandle.baseUri,
        authToken: candidate.remoteHandle.authToken,
      );
      try {
        if (!await client.ping() || !await client.ready()) continue;
        final status = await client.readStatus();
        final registration = _targets[candidate.targetId]?.registration;
        if (requirements.buildMode != null &&
            status.buildMode != requirements.buildMode!.name) {
          continue;
        }
        final systemDriver = await _secondarySystemDriver(candidate);
        final available = <String>{
          ...status.capabilities.supportedCommands.map(
            (command) => command.name,
          ),
          ...?systemDriver?.capabilities.supportedCommands.map(
            (command) => command.name,
          ),
        };
        if (!available.containsAll(requirements.requiredCapabilities)) {
          continue;
        }
        return CockpitWorkerHealthySession(
          sessionId: candidate.sessionId,
          targetId: candidate.targetId,
          deviceResourceId: candidate.deviceResourceId,
          resourceId: candidate.resourceId,
          environment: candidate.environment,
          buildMode: status.buildMode,
          automationAdapter: CockpitRemoteAutomationAdapter(
            client: client,
            workspaceRoot: workspaceRoot,
          ),
          captureAdapter: CockpitRemoteCaptureAdapter(client: client),
          recordingAdapter: CockpitRemoteRecordingAdapter(client: client),
          performanceAdapter: status.performanceCapture
              ? CockpitRemotePerformanceAdapter(client: client)
              : null,
          // A case run leaves the application on the world its target declares,
          // which is read when the run ends rather than at selection time.
          worldAdapter: status.worldTransports.isNotEmpty
              ? CockpitRemoteWorldAdapter(
                  client: client,
                  sandbox: CockpitWorkspaceFileSandbox(workspaceRoot),
                  declaredWorld: () => registration == null
                      ? Future<CockpitWorld?>.value()
                      : _worldDeclarations.worldOf(
                          cockpitWorldDeclarationKey(registration),
                        ),
                )
              : null,
          systemAutomationAdapter: systemDriver?.automation,
          systemCaptureAdapter: systemDriver?.capture,
          systemRecordingAdapter: systemDriver?.recording,
          healthCheck: () async => await client.ping() && await client.ready(),
          prepare: systemDriver?.prepare,
          isolate: (isolation, deadline) =>
              _isolateFlutterSession(candidate.sessionId, isolation, deadline),
          forceAbort: () => forceAbortSession(candidate.sessionId),
        );
      } on Object {
        continue;
      }
    }
    if (requirements.plane != CockpitTestPlane.semantic) {
      return _selectHealthySystemSession(
        targetId: targetId,
        requirements: requirements,
        preferredResourceId: preferredResourceId,
      );
    }
    throw const CockpitApplicationServiceException(
      code: 'healthySessionNotFound',
      message: 'No compatible healthy session is owned by this workspace.',
    );
  });

  Future<void> forceAbortSession(String sessionId) async {
    final app = await _locked(() async {
      await _ensureLoaded();
      final session = _sessions[sessionId];
      if (session == null) return null;
      return _apps[session.appId];
    });
    if (app == null) return;
    try {
      final developmentHandle = app.handle.developmentSession;
      if (developmentHandle != null && _developmentSessionAborter != null) {
        await _developmentSessionAborter(developmentHandle);
      } else {
        await _stopAppService.stop(CockpitStopAppRequest(app: app.handle));
      }
    } finally {
      await _locked(() async {
        _sessions.remove(sessionId);
        final recordingIds = <String>{
          for (final binding in _recordings.values)
            if (binding.sessionId == sessionId) binding.recordingId,
        };
        _recordings.removeWhere((_, binding) => binding.sessionId == sessionId);
        _probes.removeWhere((_, binding) => binding.sessionId == sessionId);
        _removeSnapshotsForSessions(<String>{sessionId});
        _removeOwnedArtifacts(
          sessionIds: <String>{sessionId},
          recordingIds: recordingIds,
        );
        await _persist();
      });
    }
  }
}
