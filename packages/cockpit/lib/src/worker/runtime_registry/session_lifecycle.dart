part of '../cockpit_worker_runtime_registry.dart';

extension _CockpitWorkerRuntimeRegistrySessionLifecycle
    on CockpitWorkerRuntimeRegistry {
  Future<
    ({
      CockpitAutomationAdapter automation,
      CockpitCaptureAdapter? capture,
      CockpitRecordingAdapter? recording,
      CockpitCapabilities capabilities,
      Future<void> Function(DateTime deadline)? prepare,
    })?
  >
  _secondarySystemDriver(CockpitWorkerSessionBinding session) async {
    final binding = _targets[session.targetId];
    final app = _apps[session.appId];
    final appId = app?.handle.platformAppId ?? binding?.registration.appId;
    if (binding == null || appId == null || appId.trim().isEmpty) return null;
    final target = CockpitSystemTestTarget(
      platform: binding.registration.platform,
      deviceId: binding.registration.deviceId,
      appId: appId,
      targetKind: binding.registration.targetKind,
      processId: app?.handle.processId,
      metadata: <String, Object?>{
        if (binding.registration.wdaUrl != null)
          'wdaUrl': binding.registration.wdaUrl,
        if (binding.registration.cdpUrl != null)
          'cdpUrl': binding.registration.cdpUrl,
      },
    );
    final automation = CockpitSystemTestAutomationAdapter(
      target: target,
      controlService: _systemControlService,
      actionService: _systemActionService,
      workspaceRoot: workspaceRoot,
    );
    try {
      final capabilities = await automation.describeCapabilities();
      final profile = (await _systemControlService.describe(
        CockpitSystemControlDescribeRequest(
          platform: target.platform,
          deviceId: target.deviceId,
          appId: target.appId,
          processId: target.processId,
          metadata: target.metadata,
        ),
      )).profile;
      final actions = profile.availableActions.toSet();
      return (
        automation: automation,
        capabilities: capabilities,
        capture: actions.contains(CockpitSystemControlAction.captureScreenshot)
            ? CockpitSystemTestCaptureAdapter(
                target: target,
                actionService: _systemActionService,
              )
            : null,
        recording:
            actions.contains(CockpitSystemControlAction.startRecording) &&
                actions.contains(CockpitSystemControlAction.stopRecording)
            ? CockpitSystemTestRecordingAdapter(
                target: target,
                actionService: _systemActionService,
              )
            : null,
        prepare:
            actions.contains(CockpitSystemControlAction.activateWindow) &&
                _canPrepareInAppTarget(target)
            ? (deadline) => _activateTarget(target, deadline)
            : null,
      );
    } on Object {
      return null;
    }
  }

  Future<CockpitWorkerHealthySession> _selectHealthySystemSession({
    required String? targetId,
    required CockpitTestTargetRequirements requirements,
    required String? preferredResourceId,
  }) async {
    final candidates =
        _targets.values
            .where((candidate) {
              if (targetId != null && candidate.targetId != targetId) {
                return false;
              }
              final registration = candidate.registration;
              return registration.targetKind.name == requirements.targetKind &&
                  registration.platform.trim().toLowerCase() ==
                      requirements.platform.trim().toLowerCase();
            })
            .toList(growable: false)
          ..sort((left, right) => left.targetId.compareTo(right.targetId));
    for (final candidate in candidates) {
      final appMatches =
          _apps.values
              .where((binding) => binding.targetId == candidate.targetId)
              .toList(growable: false)
            ..sort((left, right) => right.updatedAt.compareTo(left.updatedAt));
      final app = appMatches.firstOrNull;
      final platformAppId =
          requirements.appId ??
          candidate.registration.appId ??
          app?.handle.platformAppId;
      if (_targetKindRequiresAppId(candidate.registration.targetKind) &&
          (platformAppId == null || platformAppId.trim().isEmpty)) {
        continue;
      }
      final target = CockpitSystemTestTarget(
        platform: candidate.registration.platform,
        deviceId: candidate.registration.deviceId,
        appId: platformAppId,
        targetKind: candidate.registration.targetKind,
        processId: app?.handle.processId,
        metadata: <String, Object?>{
          if (candidate.registration.wdaUrl != null)
            'wdaUrl': candidate.registration.wdaUrl,
          if (candidate.registration.cdpUrl != null)
            'cdpUrl': candidate.registration.cdpUrl,
        },
      );
      final automation = CockpitSystemTestAutomationAdapter(
        target: target,
        controlService: _systemControlService,
        actionService: _systemActionService,
        workspaceRoot: workspaceRoot,
      );
      try {
        final capabilities = await automation.describeCapabilities();
        final available = capabilities.supportedCommands
            .map((command) => command.name)
            .toSet();
        if (!available.containsAll(requirements.requiredCapabilities)) continue;
        final profile = (await _systemControlService.describe(
          CockpitSystemControlDescribeRequest(
            platform: target.platform,
            deviceId: target.deviceId,
            appId: target.appId,
            processId: target.processId,
            metadata: target.metadata,
          ),
        )).profile;
        final actions = profile.availableActions.toSet();
        final resourceId = cockpitCanonicalSystemSessionResourceId(
          deviceResourceId: candidate.deviceResourceId,
          targetId: candidate.targetId,
          targetKind: requirements.targetKind,
          appId: platformAppId,
        );
        if (preferredResourceId != null && resourceId != preferredResourceId) {
          continue;
        }
        return CockpitWorkerHealthySession(
          sessionId: 'system_${resourceId.substring('session_'.length)}',
          targetId: candidate.targetId,
          deviceResourceId: candidate.deviceResourceId,
          resourceId: resourceId,
          environment: candidate.registration.environment,
          automationAdapter: automation,
          captureAdapter:
              actions.contains(CockpitSystemControlAction.captureScreenshot)
              ? CockpitSystemTestCaptureAdapter(
                  target: target,
                  actionService: _systemActionService,
                )
              : null,
          recordingAdapter:
              actions.contains(CockpitSystemControlAction.startRecording) &&
                  actions.contains(CockpitSystemControlAction.stopRecording)
              ? CockpitSystemTestRecordingAdapter(
                  target: target,
                  actionService: _systemActionService,
                )
              : null,
          lowerer: const CockpitTestActionLowerer.system(),
          prepare: actions.contains(CockpitSystemControlAction.activateWindow)
              ? (deadline) => _activateTarget(target, deadline)
              : null,
          isolate: (isolation, deadline) =>
              _isolateSystemTarget(target, isolation, deadline),
          healthCheck: () async {
            final current = await automation.describeCapabilities();
            return current.supportedCommands
                .map((command) => command.name)
                .toSet()
                .containsAll(requirements.requiredCapabilities);
          },
        );
      } on Object {
        continue;
      }
    }
    throw const CockpitApplicationServiceException(
      code: 'healthySystemSessionNotFound',
      message: 'No compatible system automation target is available.',
    );
  }

  Future<void> _activateTarget(
    CockpitSystemTestTarget target,
    DateTime deadline,
  ) async {
    final remaining = deadline.difference(_utcNow());
    if (remaining <= Duration.zero) {
      throw TimeoutException('Session preparation deadline expired.');
    }
    const maximumTimeout = Duration(seconds: 30);
    final result = await _systemActionService.run(
      CockpitSystemControlActionRequest(
        platform: target.platform,
        deviceId: target.deviceId,
        appId: target.appId,
        processId: target.processId,
        metadata: target.metadata,
        action: CockpitSystemControlAction.activateWindow,
        timeout: remaining < maximumTimeout ? remaining : maximumTimeout,
      ),
    );
    if (result.success) return;
    throw CockpitApplicationServiceException(
      code: result.errorCode ?? 'sessionPreparationFailed',
      message:
          result.errorMessage ??
          'The selected application could not be brought to the foreground.',
      details: <String, Object?>{
        'action': CockpitSystemControlAction.activateWindow.name,
        'availability': result.availability.name,
        'recommendedNextStep': result.recommendedNextStep,
      },
    );
  }

  bool _canPrepareInAppTarget(CockpitSystemTestTarget target) {
    return switch (target.platform.trim().toLowerCase()) {
      'macos' || 'windows' || 'linux' => target.processId != null,
      'android' || 'ios' => target.appId?.trim().isNotEmpty ?? false,
      _ => false,
    };
  }

  Future<void> _isolateFlutterSession(
    String sessionId,
    CockpitTestSuiteIsolation isolation,
    DateTime deadline,
  ) async {
    if (isolation == CockpitTestSuiteIsolation.sharedSession) return;
    if (isolation == CockpitTestSuiteIsolation.resetAppData) {
      throw const CockpitApplicationServiceException(
        code: 'suiteIsolationUnsupported',
        message:
            'resetAppData is unavailable for an in-app Flutter session. Register the installed application as a nativeApp target.',
      );
    }
    final state = await _locked(() async {
      await _ensureLoaded();
      final session = _sessions[sessionId];
      if (session == null) throw _unknownReference('session', sessionId);
      final app = _apps[session.appId];
      if (app == null) throw _unknownReference('app', session.appId);
      return (session: session, app: app);
    });
    final developmentHandle = state.session.developmentHandle;
    final restarter = _developmentSessionRestarter;
    if (developmentHandle == null || restarter == null) {
      throw const CockpitApplicationServiceException(
        code: 'suiteIsolationUnsupported',
        message:
            'restartApp requires a live Flutter development session with hot-restart support.',
      );
    }
    final remaining = deadline.difference(_utcNow());
    if (remaining <= Duration.zero) {
      throw TimeoutException('Suite isolation deadline expired.');
    }
    final restarted = await restarter(developmentHandle).timeout(remaining);
    final remoteHandle = restarted.remoteSessionHandle;
    if (remoteHandle == null) {
      throw const CockpitApplicationServiceException(
        code: 'suiteIsolationFailed',
        message: 'Flutter hot restart did not retain a remote session handle.',
      );
    }
    await _locked(() async {
      await _ensureLoaded();
      final currentSession = _sessions[sessionId];
      final currentApp = _apps[state.app.appId];
      if (currentSession == null || currentApp == null) {
        throw _unknownReference('session', sessionId);
      }
      _sessions[sessionId] = CockpitWorkerSessionBinding(
        sessionId: currentSession.sessionId,
        appId: currentSession.appId,
        targetId: currentSession.targetId,
        deviceResourceId: currentSession.deviceResourceId,
        resourceId: currentSession.resourceId,
        remoteHandle: remoteHandle,
        developmentHandle: restarted,
        environment: currentSession.environment,
        updatedAt: _utcNow(),
      );
      final refreshedApp = CockpitAppHandle.fromDevelopmentSession(
        restarted,
        supervisorLogPath: currentApp.handle.supervisorLogPath,
      );
      _apps[currentApp.appId] = CockpitWorkerAppBinding(
        appId: currentApp.appId,
        targetId: currentApp.targetId,
        handle: refreshedApp,
        updatedAt: _utcNow(),
      );
      _syncTargetHandleFromApp(currentSession.targetId, refreshedApp);
      await _persist();
    });
  }

  bool _syncTargetHandleFromApp(String targetId, CockpitAppHandle app) {
    final target = _targets[targetId];
    final handle = target?.handle;
    if (target == null || handle == null) return false;
    final refreshedHandle = handle.withAppHandle(app);
    if (refreshedHandle == handle) return false;
    _targets[targetId] = CockpitWorkerTargetBinding(
      targetId: target.targetId,
      deviceResourceId: target.deviceResourceId,
      projectDir: target.projectDir,
      launchEntrypoint: target.launchEntrypoint,
      registration: target.registration,
      handle: refreshedHandle,
    );
    return true;
  }

  Future<void> _isolateSystemTarget(
    CockpitSystemTestTarget target,
    CockpitTestSuiteIsolation isolation,
    DateTime deadline,
  ) async {
    if (isolation == CockpitTestSuiteIsolation.sharedSession) return;
    final actions = isolation == CockpitTestSuiteIsolation.resetAppData
        ? const <CockpitSystemControlAction>[
            CockpitSystemControlAction.clearAppData,
            CockpitSystemControlAction.activateWindow,
          ]
        : const <CockpitSystemControlAction>[
            CockpitSystemControlAction.terminateApp,
            CockpitSystemControlAction.activateWindow,
          ];
    for (final action in actions) {
      final remaining = deadline.difference(_utcNow());
      if (remaining <= Duration.zero) {
        throw TimeoutException('Suite isolation deadline expired.');
      }
      final result = await _systemActionService.run(
        CockpitSystemControlActionRequest(
          platform: target.platform,
          deviceId: target.deviceId,
          appId: target.appId,
          processId: target.processId,
          metadata: target.metadata,
          action: action,
          timeout: remaining,
        ),
      );
      if (!result.success) {
        throw CockpitApplicationServiceException(
          code: result.errorCode ?? 'suiteIsolationFailed',
          message:
              result.errorMessage ??
              '${action.name} failed while preparing suite isolation.',
          details: <String, Object?>{
            'action': action.name,
            'availability': result.availability.name,
            'recommendedNextStep': result.recommendedNextStep,
          },
        );
      }
    }
  }

  void _recordSessionInMemory({
    required String appId,
    required String targetId,
    required CockpitRemoteSessionHandle remoteHandle,
    required CockpitDevelopmentSessionHandle? developmentHandle,
    required CockpitTestTargetEnvironment environment,
  }) {
    final existing = _sessions.values
        .where(
          (binding) =>
              binding.remoteHandle.baseUrl == remoteHandle.baseUrl &&
              binding.remoteHandle.appId == remoteHandle.appId,
        )
        .firstOrNull;
    final sessionId = existing?.sessionId ?? _newId('ss');
    _sessions[sessionId] = CockpitWorkerSessionBinding(
      sessionId: sessionId,
      appId: appId,
      targetId: targetId,
      deviceResourceId: _targets[targetId]!.deviceResourceId,
      resourceId: cockpitCanonicalSessionResourceId(
        deviceResourceId: _targets[targetId]!.deviceResourceId,
        handle: remoteHandle,
      ),
      remoteHandle: remoteHandle,
      developmentHandle: developmentHandle,
      environment: environment,
      updatedAt: _utcNow(),
    );
  }

  void _removeOwnedArtifacts({
    Set<String> sessionIds = const <String>{},
    Set<String> recordingIds = const <String>{},
  }) {
    _artifacts.removeWhere(
      (_, binding) =>
          binding.ownerKind == 'session' &&
              sessionIds.contains(binding.ownerId) ||
          binding.ownerKind == 'recording' &&
              recordingIds.contains(binding.ownerId),
    );
  }

  void _clearTargetHandleForApp(CockpitWorkerAppBinding app) {
    final target = _targets[app.targetId];
    final handle = target?.handle;
    if (target == null ||
        handle == null ||
        handle.metadata['appId'] != app.handle.appId) {
      return;
    }
    _targets[target.targetId] = CockpitWorkerTargetBinding(
      targetId: target.targetId,
      deviceResourceId: target.deviceResourceId,
      projectDir: target.projectDir,
      launchEntrypoint: target.launchEntrypoint,
      registration: target.registration,
    );
  }
}
