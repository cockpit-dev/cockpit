part of '../cockpit_worker_runtime_registry.dart';

extension _CockpitWorkerRuntimeRegistryPersistence
    on CockpitWorkerRuntimeRegistry {
  Future<void> _ensureLoaded() async {
    if (_loaded) return;
    final json = await _stateStore.read();
    if (json.isNotEmpty) {
      try {
        _replacePersistentState(json);
        await _validateLoadedHandleAuthorities();
        await _refreshRunArtifactAuthorities();
        _validatePersistentState();
      } catch (_) {
        _clearPersistentState();
        rethrow;
      }
    }
    _loaded = true;
  }

  Future<void> _validateLoadedHandleAuthorities() async {
    final handles = _handlePersistence;
    for (final target in _targets.values) {
      if (target.handle case final handle?) {
        await handles.validateTarget(handle);
      }
    }
    for (final app in _apps.values) {
      await handles.validateApp(app.handle);
    }
    for (final session in _sessions.values) {
      await handles.validateRemote(session.remoteHandle);
      if (session.developmentHandle case final development?) {
        await handles.validateDevelopment(development);
      }
    }
  }

  void _validatePersistentState({bool requireRunAuthority = true}) {
    _validateCollectionLimit(
      'targets',
      _targets.length,
      CockpitWorkerRuntimeRegistry.maximumTargets,
    );
    _validateCollectionLimit(
      'apps',
      _apps.length,
      CockpitWorkerRuntimeRegistry.maximumApps,
    );
    _validateCollectionLimit(
      'sessions',
      _sessions.length,
      CockpitWorkerRuntimeRegistry.maximumSessions,
    );
    _validateCollectionLimit(
      'recordings',
      _recordings.length,
      CockpitWorkerRuntimeRegistry.maximumRecordings,
    );
    _validateCollectionLimit(
      'artifacts',
      _artifacts.length,
      CockpitWorkerRuntimeRegistry.maximumArtifacts,
    );
    _validateCollectionLimit(
      'probes',
      _probes.length,
      CockpitWorkerRuntimeRegistry.maximumRetainedProbes,
    );
    _validateCollectionLimit(
      'transient snapshots',
      _snapshots.length,
      CockpitWorkerRuntimeRegistry.maximumTransientSnapshots,
    );
    if (_snapshotRefsByIdentity.length != _snapshots.length ||
        _snapshots.values.any(
          (binding) =>
              _snapshotRefsByIdentity[(
                binding.sessionId,
                binding.retainedRef,
              )] !=
              binding.snapshotRef,
        )) {
      throw const FormatException(
        'Worker transient snapshot identity is inconsistent.',
      );
    }

    for (final entry in _targets.entries) {
      final target = entry.value;
      if (entry.key != target.targetId ||
          !(p.equals(target.projectDir, workspaceRoot) ||
              p.isWithin(workspaceRoot, target.projectDir)) ||
          target.registration.workspaceId != workspaceId ||
          target.deviceResourceId !=
              cockpitCanonicalDeviceResourceId(
                platform: target.registration.platform,
                deviceId: target.registration.deviceId,
              )) {
        throw FormatException(
          'Target ownership is invalid for ${target.targetId}.',
        );
      }
      _validateRegistration(target.registration);
      final handle = target.handle;
      if (handle != null &&
          (!_targetHandleKindMatchesRegistration(
                registration: target.registration.targetKind,
                launched: handle.targetKind,
              ) ||
              handle.platform != target.registration.platform ||
              handle.deviceId != target.registration.deviceId ||
              !_projectOwnedByTarget(target, handle.projectDir))) {
        throw FormatException(
          'Target handle ownership is invalid for ${target.targetId}.',
        );
      }
      if (handle != null) {
        _validateTargetHandleOwnership(handle);
      }
    }

    for (final entry in _apps.entries) {
      final app = entry.value;
      final target = _targets[app.targetId];
      if (entry.key != app.appId ||
          target == null ||
          app.handle.platform != target.registration.platform ||
          app.handle.deviceId != target.registration.deviceId ||
          (target.handle == null
              ? !_projectOwnedByTarget(target, app.handle.projectDir)
              : app.handle.projectDir != target.handle!.projectDir) ||
          target.handle != null && app.handle.target != target.handle!.target) {
        throw FormatException('App ownership is invalid for ${app.appId}.');
      }
      _validateAppHandleOwnership(app.handle);
    }

    for (final entry in _sessions.entries) {
      final session = entry.value;
      final app = _apps[session.appId];
      final target = _targets[session.targetId];
      final appRemote = app?.handle.remoteSession;
      final appDevelopment = app?.handle.developmentSession;
      final canonicalDeviceResourceId = target?.deviceResourceId;
      if (entry.key != session.sessionId ||
          app == null ||
          target == null ||
          app.targetId != session.targetId ||
          session.environment != target.registration.environment ||
          session.deviceResourceId != canonicalDeviceResourceId ||
          appRemote == null ||
          !_sameRemoteHandle(session.remoteHandle, appRemote) ||
          !_sameOptionalDevelopmentHandle(
            session.developmentHandle,
            appDevelopment,
          ) ||
          session.resourceId !=
              cockpitCanonicalSessionResourceId(
                deviceResourceId: canonicalDeviceResourceId!,
                handle: session.remoteHandle,
              )) {
        throw FormatException(
          'Session ownership is invalid for ${session.sessionId}.',
        );
      }
    }

    for (final entry in _recordings.entries) {
      final recording = entry.value;
      final session = _sessions[recording.sessionId];
      if (entry.key != recording.recordingId ||
          session == null ||
          recording.appId != session.appId ||
          recording.resourceId != session.resourceId) {
        throw FormatException(
          'Recording ownership is invalid for ${recording.recordingId}.',
        );
      }
    }

    for (final entry in _artifacts.entries) {
      final artifact = entry.value;
      final ownerExists = switch (artifact.ownerKind) {
        'run' =>
          !requireRunAuthority || _authorizedRunIds.contains(artifact.ownerId),
        'session' => _sessions.containsKey(artifact.ownerId),
        'recording' => _recordings.containsKey(artifact.ownerId),
        _ => false,
      };
      final ownerRoot = _artifactOwnerRoot(
        artifact.ownerKind,
        artifact.ownerId,
      );
      if (entry.key != artifact.artifactId ||
          !ownerExists ||
          !p.isWithin(ownerRoot, artifact.retainedPath) ||
          artifact.kind == 'caseAttemptBundle' && artifact.ownerKind != 'run') {
        throw FormatException(
          'Artifact ownership is invalid for ${artifact.artifactId}.',
        );
      }
    }

    for (final entry in _probes.entries) {
      final probe = entry.value;
      final session = _sessions[probe.sessionId];
      if (entry.key != probe.probeId ||
          session == null ||
          session.developmentHandle == null ||
          probe.probe.sessionId !=
              session.developmentHandle!.developmentSessionId) {
        throw FormatException(
          'Probe ownership is invalid for ${probe.probeId}.',
        );
      }
    }
  }

  String _artifactOwnerRoot(String ownerKind, String ownerId) =>
      ownerKind == 'run'
      ? p.join(stateRoot, 'runs', ownerId, 'artifacts')
      : p.join(stateRoot, 'retained_artifacts', ownerKind, ownerId);

  void _validateTargetHandleOwnership(CockpitTargetHandle handle) {
    final remoteJson = handle.metadata['remoteSession'];
    if (remoteJson == null) return;
    if (remoteJson is! Map<Object?, Object?>) {
      throw const FormatException('Target remote handle ownership is invalid.');
    }
    final remote = CockpitRemoteSessionHandle.fromJson(
      Map<String, Object?>.from(remoteJson),
    );
    final metadataAppId = handle.metadata['appId'];
    if (metadataAppId is! String ||
        remote.appId != metadataAppId ||
        remote.platform != handle.platform ||
        remote.deviceId != handle.deviceId ||
        remote.projectDir != handle.projectDir ||
        remote.target != handle.target ||
        remote.baseUrl != handle.connection.baseUrl) {
      throw const FormatException('Target remote handle ownership is invalid.');
    }
  }

  void _validateAppHandleOwnership(CockpitAppHandle handle) {
    final remote = handle.remoteSession;
    if (remote != null &&
        (remote.appId != handle.appId ||
            remote.platform != handle.platform ||
            remote.deviceId != handle.deviceId ||
            remote.projectDir != handle.projectDir ||
            remote.target != handle.target ||
            remote.baseUrl != handle.baseUrl)) {
      throw FormatException('App remote handle ownership is invalid.');
    }
    final development = handle.developmentSession;
    if (development != null &&
        (development.appId != handle.appId ||
            development.platform != handle.platform ||
            development.deviceId != handle.deviceId ||
            development.projectDir != handle.projectDir ||
            development.target != handle.target ||
            development.appBaseUrl != handle.baseUrl ||
            !_sameOptionalRemoteHandle(
              development.remoteSessionHandle,
              remote,
            ))) {
      throw FormatException('App development handle ownership is invalid.');
    }
  }

  bool _projectOwnedByTarget(
    CockpitWorkerTargetBinding target,
    String projectDir,
  ) =>
      p.equals(projectDir, target.projectDir) ||
      p.isWithin(target.projectDir, projectDir);

  bool _targetHandleKindMatchesRegistration({
    required CockpitTargetKind registration,
    required CockpitTargetKind launched,
  }) =>
      registration == launched ||
      registration == CockpitTargetKind.flutterApp &&
          (launched == CockpitTargetKind.desktopApp ||
              launched == CockpitTargetKind.browserPage);

  void _validateCollectionLimit(String name, int length, int maximum) {
    if (length > maximum) {
      throw FormatException('Worker runtime $name capacity is exceeded.');
    }
  }

  Future<void> _persist() async {
    await _refreshRunArtifactAuthorities();
    _validatePersistentState();
    await _stateStore.write(_encode());
  }

  Future<void> _refreshRunArtifactAuthorities() async {
    final runIds = <String>{
      for (final artifact in _artifacts.values)
        if (artifact.ownerKind == 'run') artifact.ownerId,
    };
    await _requireOwnedRunIds(runIds);
    _authorizedRunIds
      ..clear()
      ..addAll(runIds);
  }

  _CockpitWorkerHandlePersistenceCodec get _handlePersistence =>
      _CockpitWorkerHandlePersistenceCodec(
        workspaceRoot: workspaceRoot,
        stateRoot: stateRoot,
      );

  void _replacePersistentState(Map<String, Object?> json) {
    _clearPersistentState();
    try {
      _decode(_deepCopy(json));
    } catch (_) {
      _clearPersistentState();
      rethrow;
    }
  }

  void _clearPersistentState() {
    _targets.clear();
    _apps.clear();
    _sessions.clear();
    _recordings.clear();
    _artifacts.clear();
    _probes.clear();
    _authorizedRunIds.clear();
    _snapshots.clear();
    _snapshotRefsByIdentity.clear();
  }

  Future<T> _locked<T>(Future<T> Function() action) => _serialized(() async {
    await _ensureLoaded();
    final before = _captureMemory();
    try {
      return await action();
    } catch (_) {
      _restoreMemory(before);
      rethrow;
    }
  });

  Future<T> _serialized<T>(Future<T> Function() action) {
    final previous = _tail;
    final turn = Completer<void>();
    _tail = turn.future;
    return (() async {
      await previous;
      try {
        return await action();
      } finally {
        turn.complete();
      }
    })();
  }

  _RegistryMemorySnapshot _captureMemory() => _RegistryMemorySnapshot(
    targets: Map<String, CockpitWorkerTargetBinding>.from(_targets),
    apps: Map<String, CockpitWorkerAppBinding>.from(_apps),
    sessions: Map<String, CockpitWorkerSessionBinding>.from(_sessions),
    recordings: Map<String, CockpitWorkerRecordingBinding>.from(_recordings),
    artifacts: Map<String, CockpitWorkerArtifactBinding>.from(_artifacts),
    probes: Map<String, _ProbeBinding>.from(_probes),
    authorizedRunIds: Set<String>.from(_authorizedRunIds),
    snapshots: Map<String, _SnapshotBinding>.from(_snapshots),
  );

  void _restoreMemory(_RegistryMemorySnapshot snapshot) {
    _targets
      ..clear()
      ..addAll(snapshot.targets);
    _apps
      ..clear()
      ..addAll(snapshot.apps);
    _sessions
      ..clear()
      ..addAll(snapshot.sessions);
    _recordings
      ..clear()
      ..addAll(snapshot.recordings);
    _artifacts
      ..clear()
      ..addAll(snapshot.artifacts);
    _probes
      ..clear()
      ..addAll(snapshot.probes);
    _authorizedRunIds
      ..clear()
      ..addAll(snapshot.authorizedRunIds);
    _snapshots
      ..clear()
      ..addAll(snapshot.snapshots);
    _snapshotRefsByIdentity
      ..clear()
      ..addEntries(
        _snapshots.values.map(
          (binding) => MapEntry((
            binding.sessionId,
            binding.retainedRef,
          ), binding.snapshotRef),
        ),
      );
  }

  String _newId(String prefix) =>
      _tokenGenerator.nextResourceId(prefix.substring(0, 1));

  CockpitApplicationServiceException _unknownReference(
    String kind,
    String id,
  ) => CockpitApplicationServiceException(
    code: 'opaqueReferenceNotFound',
    message: 'Worker-owned $kind reference was not found in this workspace.',
    details: <String, Object?>{'referenceId': id},
  );

  Map<String, Object?> _encode() => <String, Object?>{
    'schemaVersion': 'cockpit.worker.runtime/v4',
    'workspaceId': workspaceId,
    'targets': _targets.values
        .map((binding) => _encodeTarget(binding, _handlePersistence))
        .toList(growable: false),
    'apps': _apps.values
        .map((binding) => _encodeApp(binding, _handlePersistence))
        .toList(growable: false),
    'sessions': _sessions.values
        .map((binding) => _encodeSession(binding, _handlePersistence))
        .toList(growable: false),
    'recordings': _recordings.values
        .map(_encodeRecording)
        .toList(growable: false),
    'artifacts': _artifacts.values.map(_encodeArtifact).toList(growable: false),
    'probes': _probes.values.map(_encodeProbe).toList(growable: false),
  };

  void _decode(Map<String, Object?> json) {
    workerKeys(
      json,
      const <String>{
        'schemaVersion',
        'workspaceId',
        'targets',
        'apps',
        'sessions',
        'recordings',
        'artifacts',
        'probes',
      },
      r'$',
      required: const <String>{
        'schemaVersion',
        'workspaceId',
        'targets',
        'apps',
        'sessions',
        'recordings',
        'artifacts',
        'probes',
      },
    );
    if (json['schemaVersion'] != 'cockpit.worker.runtime/v4' ||
        json['workspaceId'] != workspaceId) {
      throw const FormatException('Worker runtime state identity is invalid.');
    }
    _decodeTargets(json['targets']);
    _decodeApps(json['apps']);
    _decodeSessions(json['sessions']);
    _decodeRecordings(json['recordings']);
    _decodeArtifacts(json['artifacts']);
    _decodeProbes(json['probes']);
    _validatePersistentState(requireRunAuthority: false);
  }

  // Decoding and encoding helpers are kept below the registry API so the
  // operation-facing ownership rules remain easy to audit.
  void _decodeTargets(Object? value) {
    final values = workerList(
      value,
      r'$.targets',
      maximum: CockpitWorkerRuntimeRegistry.maximumTargets,
    );
    for (var index = 0; index < values.length; index += 1) {
      final path = '\$.targets[$index]';
      final json = workerObject(values[index], path);
      workerKeys(
        json,
        const <String>{
          'targetId',
          'deviceResourceId',
          'projectIdentity',
          'registration',
          'handle',
        },
        path,
        required: const <String>{
          'targetId',
          'deviceResourceId',
          'registration',
        },
      );
      final targetId = workerId(json['targetId'], '$path.targetId');
      final registrationJson = workerObject(
        json['registration'],
        '$path.registration',
      );
      workerKeys(
        registrationJson,
        const <String>{
          'workspaceId',
          'platform',
          'deviceId',
          'entrypoint',
          'entrypointSha256',
          'flavor',
          'appId',
          'wdaUrl',
          'cdpUrl',
          'targetKind',
          'mode',
          'environment',
        },
        '$path.registration',
        required: const <String>{
          'workspaceId',
          'platform',
          'deviceId',
          'targetKind',
          'mode',
          'environment',
        },
      );
      final registration = CockpitWorkerTargetRegistration(
        workspaceId: workerId(
          registrationJson['workspaceId'],
          '$path.registration.workspaceId',
        ),
        platform: workerString(
          registrationJson['platform'],
          '$path.registration.platform',
          maximum: 32,
        ),
        deviceId: workerString(
          registrationJson['deviceId'],
          '$path.registration.deviceId',
          maximum: 512,
        ),
        entrypoint: _optionalString(
          registrationJson['entrypoint'],
          '$path.registration.entrypoint',
          maximum: 4096,
        ),
        entrypointSha256: _optionalString(
          registrationJson['entrypointSha256'],
          '$path.registration.entrypointSha256',
          maximum: 64,
        ),
        flavor: _optionalString(
          registrationJson['flavor'],
          '$path.registration.flavor',
          maximum: 256,
        ),
        appId: _optionalString(
          registrationJson['appId'],
          '$path.registration.appId',
          maximum: 512,
        ),
        wdaUrl: _optionalString(
          registrationJson['wdaUrl'],
          '$path.registration.wdaUrl',
          maximum: 2048,
        ),
        cdpUrl: _optionalString(
          registrationJson['cdpUrl'],
          '$path.registration.cdpUrl',
          maximum: 2048,
        ),
        targetKind: CockpitTargetKind.fromJson(
          workerString(
            registrationJson['targetKind'],
            '$path.registration.targetKind',
            maximum: 64,
          ),
        ),
        mode: CockpitAppMode.fromJson(
          workerString(
            registrationJson['mode'],
            '$path.registration.mode',
            maximum: 32,
          ),
        ),
        environment: _targetEnvironment(
          registrationJson['environment'],
          '$path.registration.environment',
        ),
      );
      _validateRegistration(registration);
      final canonicalDeviceResourceId = cockpitCanonicalDeviceResourceId(
        platform: registration.platform,
        deviceId: registration.deviceId,
      );
      final persistedDeviceResourceId = workerId(
        json['deviceResourceId'],
        '$path.deviceResourceId',
      );
      if (persistedDeviceResourceId != canonicalDeviceResourceId) {
        throw FormatException(
          'Target physical resource identity is invalid at $path.',
        );
      }
      final project = json['projectIdentity'] == null
          ? _resolveTargetProject(registration, requireProject: false)
          : (
              projectDir: _handlePersistence._decodeWorkspaceProject(
                workerString(
                  json['projectIdentity'],
                  '$path.projectIdentity',
                  maximum: 4096,
                ),
                '$path.projectIdentity',
              ),
              launchEntrypoint: null,
            );
      final launchEntrypoint = registration.entrypoint == null
          ? null
          : p.relative(
              p.join(workspaceRoot, registration.entrypoint),
              from: project.projectDir,
            );
      if (launchEntrypoint != null &&
          (launchEntrypoint == '..' ||
              launchEntrypoint.startsWith('../') ||
              launchEntrypoint.startsWith('..${p.separator}'))) {
        throw FormatException(
          'Target entrypoint escapes its project at $path.',
        );
      }
      final handleJson = json['handle'];
      _putUnique(
        _targets,
        targetId,
        CockpitWorkerTargetBinding(
          targetId: targetId,
          deviceResourceId: canonicalDeviceResourceId,
          projectDir: project.projectDir,
          launchEntrypoint: launchEntrypoint,
          registration: registration,
          handle: handleJson == null
              ? null
              : _handlePersistence.decodeTarget(
                  workerObject(handleJson, '$path.handle'),
                  '$path.handle',
                ),
        ),
        path,
      );
    }
  }

  void _decodeApps(Object? value) {
    final values = workerList(
      value,
      r'$.apps',
      maximum: CockpitWorkerRuntimeRegistry.maximumApps,
    );
    for (var index = 0; index < values.length; index += 1) {
      final path = '\$.apps[$index]';
      final json = workerObject(values[index], path);
      workerKeys(
        json,
        const <String>{'appId', 'targetId', 'handle', 'updatedAt'},
        path,
        required: const <String>{'appId', 'targetId', 'handle', 'updatedAt'},
      );
      final appId = workerId(json['appId'], '$path.appId');
      final targetId = workerId(json['targetId'], '$path.targetId');
      _putUnique(
        _apps,
        appId,
        CockpitWorkerAppBinding(
          appId: appId,
          targetId: targetId,
          handle: _handlePersistence.decodeApp(
            workerObject(json['handle'], '$path.handle'),
            '$path.handle',
          ),
          updatedAt: workerUtcDateTime(json['updatedAt'], '$path.updatedAt'),
        ),
        path,
      );
    }
  }

  void _decodeSessions(Object? value) {
    final values = workerList(
      value,
      r'$.sessions',
      maximum: CockpitWorkerRuntimeRegistry.maximumSessions,
    );
    for (var index = 0; index < values.length; index += 1) {
      final path = '\$.sessions[$index]';
      final json = workerObject(values[index], path);
      workerKeys(
        json,
        const <String>{
          'sessionId',
          'appId',
          'targetId',
          'deviceResourceId',
          'resourceId',
          'remoteHandle',
          'developmentHandle',
          'environment',
          'updatedAt',
        },
        path,
        required: const <String>{
          'sessionId',
          'appId',
          'targetId',
          'deviceResourceId',
          'resourceId',
          'remoteHandle',
          'environment',
          'updatedAt',
        },
      );
      final sessionId = workerId(json['sessionId'], '$path.sessionId');
      final appId = workerId(json['appId'], '$path.appId');
      final targetId = workerId(json['targetId'], '$path.targetId');
      final remoteHandle = _handlePersistence.decodeRemote(
        workerObject(json['remoteHandle'], '$path.remoteHandle'),
        '$path.remoteHandle',
      );
      final persistedDeviceResourceId = workerId(
        json['deviceResourceId'],
        '$path.deviceResourceId',
      );
      final persistedResourceId = workerId(
        json['resourceId'],
        '$path.resourceId',
      );
      _putUnique(
        _sessions,
        sessionId,
        CockpitWorkerSessionBinding(
          sessionId: sessionId,
          appId: appId,
          targetId: targetId,
          deviceResourceId: persistedDeviceResourceId,
          resourceId: persistedResourceId,
          remoteHandle: remoteHandle,
          developmentHandle: json['developmentHandle'] == null
              ? null
              : _handlePersistence.decodeDevelopment(
                  workerObject(
                    json['developmentHandle'],
                    '$path.developmentHandle',
                  ),
                  '$path.developmentHandle',
                ),
          environment: _targetEnvironment(
            json['environment'],
            '$path.environment',
          ),
          updatedAt: workerUtcDateTime(json['updatedAt'], '$path.updatedAt'),
        ),
        path,
      );
    }
  }

  void _decodeRecordings(Object? value) {
    final values = workerList(
      value,
      r'$.recordings',
      maximum: CockpitWorkerRuntimeRegistry.maximumRecordings,
    );
    for (var index = 0; index < values.length; index += 1) {
      final path = '\$.recordings[$index]';
      final json = workerObject(values[index], path);
      workerKeys(
        json,
        const <String>{
          'recordingId',
          'sessionId',
          'appId',
          'resourceId',
          'createdAt',
        },
        path,
        required: const <String>{
          'recordingId',
          'sessionId',
          'appId',
          'resourceId',
          'createdAt',
        },
      );
      final recordingId = workerId(json['recordingId'], '$path.recordingId');
      final sessionId = workerId(json['sessionId'], '$path.sessionId');
      final appId = workerId(json['appId'], '$path.appId');
      final persistedResourceId = workerId(
        json['resourceId'],
        '$path.resourceId',
      );
      _putUnique(
        _recordings,
        recordingId,
        CockpitWorkerRecordingBinding(
          recordingId: recordingId,
          sessionId: sessionId,
          appId: appId,
          resourceId: persistedResourceId,
          createdAt: workerUtcDateTime(json['createdAt'], '$path.createdAt'),
        ),
        path,
      );
    }
  }

  void _decodeArtifacts(Object? value) {
    final values = workerList(
      value,
      r'$.artifacts',
      maximum: CockpitWorkerRuntimeRegistry.maximumArtifacts,
    );
    for (var index = 0; index < values.length; index += 1) {
      final path = '\$.artifacts[$index]';
      final json = workerObject(values[index], path);
      workerKeys(
        json,
        const <String>{
          'artifactId',
          'ownerKind',
          'ownerId',
          'kind',
          'name',
          'mediaType',
          'retainedPath',
          'createdAt',
        },
        path,
        required: const <String>{
          'artifactId',
          'ownerKind',
          'ownerId',
          'kind',
          'name',
          'mediaType',
          'retainedPath',
          'createdAt',
        },
      );
      final ownerKind = workerString(
        json['ownerKind'],
        '$path.ownerKind',
        maximum: 32,
      );
      if (!const <String>{'run', 'session', 'recording'}.contains(ownerKind)) {
        throw FormatException('Invalid artifact owner at $path.ownerKind.');
      }
      final retainedPath = workerString(
        json['retainedPath'],
        '$path.retainedPath',
        maximum: 32768,
      );
      if (!_isLexicallyConfinedArtifactPath(retainedPath)) {
        throw FormatException('Invalid retained artifact path at $path.');
      }
      final name = workerString(json['name'], '$path.name', maximum: 512);
      if (name.contains('/') || name.contains(r'\')) {
        throw FormatException('Invalid artifact name at $path.name.');
      }
      final artifactId = workerId(json['artifactId'], '$path.artifactId');
      _putUnique(
        _artifacts,
        artifactId,
        CockpitWorkerArtifactBinding(
          artifactId: artifactId,
          ownerKind: ownerKind,
          ownerId: workerId(json['ownerId'], '$path.ownerId'),
          kind: workerId(json['kind'], '$path.kind'),
          name: name,
          mediaType: workerString(
            json['mediaType'],
            '$path.mediaType',
            maximum: 128,
          ),
          retainedPath: retainedPath,
          createdAt: workerUtcDateTime(json['createdAt'], '$path.createdAt'),
        ),
        path,
      );
    }
  }

  void _decodeProbes(Object? value) {
    final values = workerList(
      value,
      r'$.probes',
      maximum: CockpitWorkerRuntimeRegistry.maximumRetainedProbes,
    );
    for (var index = 0; index < values.length; index += 1) {
      final path = '\$.probes[$index]';
      final json = workerObject(values[index], path);
      workerKeys(
        json,
        const <String>{'probeId', 'sessionId', 'probe'},
        path,
        required: const <String>{'probeId', 'sessionId', 'probe'},
      );
      final probeId = workerId(json['probeId'], '$path.probeId');
      final sessionId = workerId(json['sessionId'], '$path.sessionId');
      _putUnique(
        _probes,
        probeId,
        _ProbeBinding(
          probeId: probeId,
          sessionId: sessionId,
          probe: CockpitDevelopmentProbe.fromJson(
            workerObject(json['probe'], '$path.probe'),
          ),
        ),
        path,
      );
    }
  }
}
