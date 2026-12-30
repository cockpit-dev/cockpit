part of '../cockpit_worker_runtime_registry.dart';

bool _sameOptionalRemoteHandle(
  CockpitRemoteSessionHandle? left,
  CockpitRemoteSessionHandle? right,
) => left == null
    ? right == null
    : right != null && _sameRemoteHandle(left, right);

bool _sameRemoteHandle(
  CockpitRemoteSessionHandle left,
  CockpitRemoteSessionHandle right,
) =>
    left.platform == right.platform &&
    left.deviceId == right.deviceId &&
    left.projectDir == right.projectDir &&
    left.target == right.target &&
    left.appId == right.appId &&
    left.platformAppId == right.platformAppId &&
    left.platformAppIdKnown == right.platformAppIdKnown &&
    left.processId == right.processId &&
    left.host == right.host &&
    left.hostPort == right.hostPort &&
    left.devicePort == right.devicePort &&
    left.baseUrl == right.baseUrl &&
    left.launchedAt == right.launchedAt;

bool _sameOptionalDevelopmentHandle(
  CockpitDevelopmentSessionHandle? left,
  CockpitDevelopmentSessionHandle? right,
) => left == null
    ? right == null
    : right != null &&
          left.developmentSessionId == right.developmentSessionId &&
          left.platform == right.platform &&
          left.deviceId == right.deviceId &&
          left.projectDir == right.projectDir &&
          left.target == right.target &&
          left.appId == right.appId &&
          left.appBaseUrl == right.appBaseUrl &&
          left.supervisorBaseUrl == right.supervisorBaseUrl &&
          left.launchMode == right.launchMode &&
          _sameOptionalRemoteHandle(
            left.remoteSessionHandle,
            right.remoteSessionHandle,
          ) &&
          left.vmServiceUri == right.vmServiceUri &&
          left.launchedAt == right.launchedAt &&
          left.lastReloadAt == right.lastReloadAt &&
          left.reloadGeneration == right.reloadGeneration;

final class _RegistryMemorySnapshot {
  const _RegistryMemorySnapshot({
    required this.targets,
    required this.apps,
    required this.sessions,
    required this.recordings,
    required this.artifacts,
    required this.probes,
    required this.authorizedRunIds,
    required this.snapshots,
  });

  final Map<String, CockpitWorkerTargetBinding> targets;
  final Map<String, CockpitWorkerAppBinding> apps;
  final Map<String, CockpitWorkerSessionBinding> sessions;
  final Map<String, CockpitWorkerRecordingBinding> recordings;
  final Map<String, CockpitWorkerArtifactBinding> artifacts;
  final Map<String, _ProbeBinding> probes;
  final Set<String> authorizedRunIds;
  final Map<String, _SnapshotBinding> snapshots;
}

final class _ProbeBinding {
  const _ProbeBinding({
    required this.probeId,
    required this.sessionId,
    required this.probe,
  });

  final String probeId;
  final String sessionId;
  final CockpitDevelopmentProbe probe;
}

final class _SnapshotBinding {
  const _SnapshotBinding({
    required this.snapshotRef,
    required this.sessionId,
    required this.retainedRef,
  });

  final String snapshotRef;
  final String sessionId;
  final String retainedRef;
}

Map<String, Object?> _deepCopy(Map<String, Object?> value) =>
    workerObject(_copyJsonValue(value), r'$');

Object? _copyJsonValue(Object? value) => switch (value) {
  Map<Object?, Object?>() => <String, Object?>{
    for (final entry in value.entries)
      entry.key! as String: _copyJsonValue(entry.value),
  },
  List<Object?>() => value.map(_copyJsonValue).toList(growable: false),
  _ => value,
};

String? _optionalString(Object? value, String path, {required int maximum}) =>
    value == null ? null : workerString(value, path, maximum: maximum);

CockpitTestTargetEnvironment _targetEnvironment(Object? value, String path) {
  final name = workerString(value, path, maximum: 32);
  final matches = CockpitTestTargetEnvironment.values
      .where((candidate) => candidate.name == name)
      .toList(growable: false);
  if (matches.length != 1) {
    throw FormatException('Invalid target environment at $path.');
  }
  return matches.single;
}

void _putUnique<T>(
  Map<String, T> destination,
  String id,
  T value,
  String path,
) {
  if (destination.containsKey(id)) {
    throw FormatException('Duplicate opaque reference at $path.');
  }
  destination[id] = value;
}

final class _CockpitWorkerHandlePersistenceCodec {
  _CockpitWorkerHandlePersistenceCodec({
    required String workspaceRoot,
    required String stateRoot,
  }) : _workspaceRoot = _authorityRoot(workspaceRoot, 'workspaceRoot'),
       _stateRoot = _authorityRoot(stateRoot, 'stateRoot');

  final String _workspaceRoot;
  final String _stateRoot;

  Future<void> validateTarget(CockpitTargetHandle handle) async {
    await _validateWorkspaceProject(handle.projectDir);
    final remote = handle.metadata['remoteSession'];
    if (remote != null) {
      if (remote is! Map<Object?, Object?>) {
        throw const FormatException(
          'Target remote session metadata is invalid.',
        );
      }
      await validateRemote(
        CockpitRemoteSessionHandle.fromJson(Map<String, Object?>.from(remote)),
      );
    }
    final supervisorLogPath = handle.metadata['supervisorLogPath'];
    if (supervisorLogPath != null) {
      await _validateStateLogPath(
        workerString(
          supervisorLogPath,
          r'$.handle.metadata.supervisorLogPath',
          maximum: 32768,
        ),
      );
    }
  }

  Future<void> validateApp(CockpitAppHandle handle) async {
    await _validateWorkspaceProject(handle.projectDir);
    if (handle.supervisorLogPath case final path?) {
      await _validateStateLogPath(path);
    }
    if (handle.developmentSession case final development?) {
      await validateDevelopment(development);
    }
    if (handle.remoteSession case final remote?) {
      await validateRemote(remote);
    }
  }

  Future<void> validateDevelopment(
    CockpitDevelopmentSessionHandle handle,
  ) async {
    await _validateWorkspaceProject(handle.projectDir);
    if (handle.remoteSessionHandle case final remote?) {
      await validateRemote(remote);
    }
  }

  Future<void> validateRemote(CockpitRemoteSessionHandle handle) =>
      _validateWorkspaceProject(handle.projectDir);

  Map<String, Object?> encodeTarget(CockpitTargetHandle handle) {
    final json = Map<String, Object?>.from(handle.toJson());
    json['projectIdentity'] = _encodeWorkspaceProject(handle.projectDir);
    json.remove('projectDir');
    final metadata = Map<String, Object?>.from(handle.metadata);
    final remote = metadata['remoteSession'];
    if (remote != null) {
      if (remote is! Map<Object?, Object?>) {
        throw const FormatException(
          'Target remote session metadata is invalid.',
        );
      }
      metadata['remoteSession'] = encodeRemote(
        CockpitRemoteSessionHandle.fromJson(Map<String, Object?>.from(remote)),
      );
    }
    final supervisorLogPath = metadata.remove('supervisorLogPath');
    if (supervisorLogPath != null) {
      metadata['supervisorLogIdentity'] = _encodeStatePath(
        workerString(
          supervisorLogPath,
          r'$.handle.metadata.supervisorLogPath',
          maximum: 32768,
        ),
      );
    }
    json['metadata'] = metadata;
    return json;
  }

  CockpitTargetHandle decodeTarget(
    Map<String, Object?> persisted,
    String path,
  ) {
    final json = Map<String, Object?>.from(persisted);
    json['projectDir'] = _decodeWorkspaceProject(
      _takeIdentity(json, 'projectIdentity', 'projectDir', path),
      '$path.projectIdentity',
    );
    final metadata = workerObject(json['metadata'], '$path.metadata');
    final remote = metadata['remoteSession'];
    if (remote != null) {
      metadata['remoteSession'] = decodeRemote(
        workerObject(remote, '$path.metadata.remoteSession'),
        '$path.metadata.remoteSession',
      ).toPrivateJson();
    }
    if (metadata.containsKey('supervisorLogPath')) {
      throw FormatException(
        'Absolute supervisor log path is forbidden at $path.metadata.',
      );
    }
    final logIdentity = metadata.remove('supervisorLogIdentity');
    if (logIdentity != null) {
      metadata['supervisorLogPath'] = _decodeStatePath(
        workerString(
          logIdentity,
          '$path.metadata.supervisorLogIdentity',
          maximum: 32768,
        ),
        '$path.metadata.supervisorLogIdentity',
      );
    }
    json['metadata'] = metadata;
    return CockpitTargetHandle.fromJson(json);
  }

  Map<String, Object?> encodeApp(CockpitAppHandle handle) {
    final json = Map<String, Object?>.from(handle.toJson());
    json['projectIdentity'] = _encodeWorkspaceProject(handle.projectDir);
    json.remove('projectDir');
    json.remove('supervisorLogPath');
    if (handle.supervisorLogPath case final path?) {
      json['supervisorLogIdentity'] = _encodeStatePath(path);
    }
    if (handle.developmentSession case final development?) {
      json['developmentSession'] = encodeDevelopment(development);
    }
    if (handle.remoteSession case final remote?) {
      json['remoteSession'] = encodeRemote(remote);
    }
    return json;
  }

  CockpitAppHandle decodeApp(Map<String, Object?> persisted, String path) {
    final json = Map<String, Object?>.from(persisted);
    json['projectDir'] = _decodeWorkspaceProject(
      _takeIdentity(json, 'projectIdentity', 'projectDir', path),
      '$path.projectIdentity',
    );
    _decodeSupervisorLog(json, path);
    final development = json['developmentSession'];
    if (development != null) {
      json['developmentSession'] = decodeDevelopment(
        workerObject(development, '$path.developmentSession'),
        '$path.developmentSession',
      ).toPrivateJson();
    }
    final remote = json['remoteSession'];
    if (remote != null) {
      json['remoteSession'] = decodeRemote(
        workerObject(remote, '$path.remoteSession'),
        '$path.remoteSession',
      ).toPrivateJson();
    }
    return CockpitAppHandle.fromJson(json);
  }

  Map<String, Object?> encodeDevelopment(
    CockpitDevelopmentSessionHandle handle,
  ) {
    final json = Map<String, Object?>.from(handle.toJson());
    json['projectIdentity'] = _encodeWorkspaceProject(handle.projectDir);
    json.remove('projectDir');
    if (handle.remoteSessionHandle case final remote?) {
      json['remoteSessionHandle'] = encodeRemote(remote);
    }
    return json;
  }

  CockpitDevelopmentSessionHandle decodeDevelopment(
    Map<String, Object?> persisted,
    String path,
  ) {
    final json = Map<String, Object?>.from(persisted);
    json['projectDir'] = _decodeWorkspaceProject(
      _takeIdentity(json, 'projectIdentity', 'projectDir', path),
      '$path.projectIdentity',
    );
    final remote = json['remoteSessionHandle'];
    if (remote != null) {
      json['remoteSessionHandle'] = decodeRemote(
        workerObject(remote, '$path.remoteSessionHandle'),
        '$path.remoteSessionHandle',
      ).toPrivateJson();
    }
    return CockpitDevelopmentSessionHandle.fromJson(json);
  }

  Map<String, Object?> encodeRemote(CockpitRemoteSessionHandle handle) {
    final json = Map<String, Object?>.from(handle.toPrivateJson());
    json['projectIdentity'] = _encodeWorkspaceProject(handle.projectDir);
    json.remove('projectDir');
    return json;
  }

  CockpitRemoteSessionHandle decodeRemote(
    Map<String, Object?> persisted,
    String path,
  ) {
    final json = Map<String, Object?>.from(persisted);
    json['projectDir'] = _decodeWorkspaceProject(
      _takeIdentity(json, 'projectIdentity', 'projectDir', path),
      '$path.projectIdentity',
    );
    return CockpitRemoteSessionHandle.fromJson(json);
  }

  String _encodeWorkspaceProject(String value) =>
      _encodeIdentity(value, _workspaceRoot, allowRoot: true);

  String _encodeStatePath(String value) =>
      _encodeIdentity(value, _stateRoot, allowRoot: false);

  String _decodeWorkspaceProject(String value, String path) =>
      _decodeIdentity(value, _workspaceRoot, path, allowRoot: true);

  String _decodeStatePath(String value, String path) =>
      _decodeIdentity(value, _stateRoot, path, allowRoot: false);

  Future<void> _validateWorkspaceProject(String value) async {
    await _validateCanonicalEntity(
      value,
      root: _workspaceRoot,
      requiredType: FileSystemEntityType.directory,
      allowRoot: true,
    );
  }

  Future<void> _validateStateLogPath(String value) async {
    _encodeStatePath(value);
    final type = await FileSystemEntity.type(value, followLinks: false);
    if (type == FileSystemEntityType.file) {
      await _validateCanonicalEntity(
        value,
        root: _stateRoot,
        requiredType: FileSystemEntityType.file,
        allowRoot: false,
      );
      return;
    }
    if (type != FileSystemEntityType.notFound) {
      throw FileSystemException(
        'Persisted supervisor log has an invalid type.',
        value,
      );
    }

    var ancestor = p.dirname(value);
    while (true) {
      final ancestorType = await FileSystemEntity.type(
        ancestor,
        followLinks: false,
      );
      if (ancestorType != FileSystemEntityType.notFound) {
        if (ancestorType != FileSystemEntityType.directory) {
          throw FileSystemException(
            'Persisted supervisor log parent has an invalid type.',
            ancestor,
          );
        }
        await _validateCanonicalEntity(
          ancestor,
          root: _stateRoot,
          requiredType: FileSystemEntityType.directory,
          allowRoot: true,
        );
        return;
      }
      if (p.equals(ancestor, _stateRoot)) {
        throw FileSystemException(
          'Worker state root is unavailable.',
          _stateRoot,
        );
      }
      ancestor = p.dirname(ancestor);
    }
  }

  Future<void> _validateCanonicalEntity(
    String value, {
    required String root,
    required FileSystemEntityType requiredType,
    required bool allowRoot,
  }) async {
    final normalized = p.normalize(value);
    final confined =
        allowRoot && p.equals(normalized, root) || p.isWithin(root, normalized);
    final type = await FileSystemEntity.type(normalized, followLinks: false);
    if (!p.isAbsolute(value) ||
        normalized != value ||
        !confined ||
        type != requiredType) {
      throw FileSystemException(
        'Persisted handle entity has an invalid authority or type.',
        value,
      );
    }
    final canonical = p.normalize(
      requiredType == FileSystemEntityType.directory
          ? await Directory(normalized).resolveSymbolicLinks()
          : await File(normalized).resolveSymbolicLinks(),
    );
    if (!p.equals(canonical, normalized) ||
        !(allowRoot && p.equals(canonical, root) ||
            p.isWithin(root, canonical))) {
      throw FileSystemException(
        'Persisted handle entity escapes its worker authority.',
        value,
      );
    }
  }

  void _decodeSupervisorLog(Map<String, Object?> json, String path) {
    if (json.containsKey('supervisorLogPath')) {
      throw FormatException(
        'Absolute supervisor log path is forbidden at $path.',
      );
    }
    final identity = json.remove('supervisorLogIdentity');
    if (identity != null) {
      json['supervisorLogPath'] = _decodeStatePath(
        workerString(identity, '$path.supervisorLogIdentity', maximum: 32768),
        '$path.supervisorLogIdentity',
      );
    }
  }

  String _takeIdentity(
    Map<String, Object?> json,
    String identityKey,
    String forbiddenKey,
    String path,
  ) {
    if (json.containsKey(forbiddenKey)) {
      throw FormatException('Absolute $forbiddenKey is forbidden at $path.');
    }
    return workerString(
      json.remove(identityKey),
      '$path.$identityKey',
      minimum: 1,
      maximum: 32768,
    );
  }

  String _encodeIdentity(String value, String root, {required bool allowRoot}) {
    final normalized = p.normalize(value);
    if (!p.isAbsolute(value) || normalized != value) {
      throw const FormatException(
        'Persisted handle path must be absolute and normalized in memory.',
      );
    }
    if (p.equals(normalized, root)) {
      if (allowRoot) return '.';
      throw const FormatException(
        'Persisted handle path cannot name its root.',
      );
    }
    if (!p.isWithin(root, normalized)) {
      throw const FormatException(
        'Persisted handle path escapes its worker authority.',
      );
    }
    return p.relative(normalized, from: root);
  }

  String _decodeIdentity(
    String value,
    String root,
    String path, {
    required bool allowRoot,
  }) {
    final normalized = p.normalize(value);
    if (p.isAbsolute(value) || normalized != value) {
      throw FormatException('Handle identity is invalid at $path.');
    }
    final candidate = p.normalize(p.join(root, normalized));
    if (p.equals(candidate, root)) {
      if (allowRoot && normalized == '.') return root;
      throw FormatException('Handle identity names its authority at $path.');
    }
    if (!p.isWithin(root, candidate)) {
      throw FormatException('Handle identity escapes its authority at $path.');
    }
    return candidate;
  }

  static String _authorityRoot(String value, String name) {
    final normalized = p.normalize(value);
    if (!p.isAbsolute(value) || normalized != value) {
      throw FormatException('$name must be absolute and normalized.');
    }
    return normalized;
  }
}

Map<String, Object?> _encodeTarget(
  CockpitWorkerTargetBinding binding,
  _CockpitWorkerHandlePersistenceCodec handles,
) => <String, Object?>{
  'targetId': binding.targetId,
  'deviceResourceId': binding.deviceResourceId,
  'projectIdentity': handles._encodeWorkspaceProject(binding.projectDir),
  'registration': <String, Object?>{
    'workspaceId': binding.registration.workspaceId,
    'platform': binding.registration.platform,
    'deviceId': binding.registration.deviceId,
    if (binding.registration.entrypoint != null)
      'entrypoint': binding.registration.entrypoint,
    if (binding.registration.entrypointSha256 != null)
      'entrypointSha256': binding.registration.entrypointSha256,
    if (binding.registration.flavor != null)
      'flavor': binding.registration.flavor,
    if (binding.registration.appId != null) 'appId': binding.registration.appId,
    if (binding.registration.wdaUrl != null)
      'wdaUrl': binding.registration.wdaUrl,
    if (binding.registration.cdpUrl != null)
      'cdpUrl': binding.registration.cdpUrl,
    'targetKind': binding.registration.targetKind.name,
    'mode': binding.registration.mode.jsonValue,
    'environment': binding.registration.environment.name,
  },
  if (binding.handle != null) 'handle': handles.encodeTarget(binding.handle!),
};

Map<String, Object?> _encodeApp(
  CockpitWorkerAppBinding binding,
  _CockpitWorkerHandlePersistenceCodec handles,
) => <String, Object?>{
  'appId': binding.appId,
  'targetId': binding.targetId,
  'handle': handles.encodeApp(binding.handle),
  'updatedAt': binding.updatedAt.toUtc().toIso8601String(),
};

Map<String, Object?> _encodeSession(
  CockpitWorkerSessionBinding binding,
  _CockpitWorkerHandlePersistenceCodec handles,
) => <String, Object?>{
  'sessionId': binding.sessionId,
  'appId': binding.appId,
  'resourceId': binding.resourceId,
  'targetId': binding.targetId,
  'deviceResourceId': binding.deviceResourceId,
  'remoteHandle': handles.encodeRemote(binding.remoteHandle),
  if (binding.developmentHandle != null)
    'developmentHandle': handles.encodeDevelopment(binding.developmentHandle!),
  'environment': binding.environment.name,
  'updatedAt': binding.updatedAt.toUtc().toIso8601String(),
};

Map<String, Object?> _encodeRecording(CockpitWorkerRecordingBinding binding) =>
    <String, Object?>{
      'recordingId': binding.recordingId,
      'sessionId': binding.sessionId,
      'appId': binding.appId,
      'resourceId': binding.resourceId,
      'createdAt': binding.createdAt.toUtc().toIso8601String(),
    };

Map<String, Object?> _encodeArtifact(CockpitWorkerArtifactBinding binding) =>
    <String, Object?>{
      'artifactId': binding.artifactId,
      'ownerKind': binding.ownerKind,
      'ownerId': binding.ownerId,
      'kind': binding.kind,
      'name': binding.name,
      'mediaType': binding.mediaType,
      'retainedPath': binding.retainedPath,
      'createdAt': binding.createdAt.toUtc().toIso8601String(),
    };

const Set<String> _targetResourceKinds = <String>{
  'target.inspect',
  'app.launch',
  'target.launch',
  'session.remote.launch',
  'session.development.launch',
};

bool _targetKindRequiresAppId(CockpitTargetKind kind) => switch (kind) {
  CockpitTargetKind.nativeApp || CockpitTargetKind.desktopApp => true,
  CockpitTargetKind.browserPage ||
  CockpitTargetKind.systemSurface ||
  CockpitTargetKind.device ||
  CockpitTargetKind.hostWorkspace ||
  CockpitTargetKind.flutterApp => false,
};

const Set<String> _sessionResourceKinds = <String>{
  'session.remote.get',
  'session.remote.status',
  'snapshot.remote.read',
  'snapshot.remote.collect',
  'command.remote.execute',
  'command.remote.batch',
  'ui.remote.waitIdle',
  'session.development.get',
  'session.development.reload',
  'session.development.stop',
  'development.probe.collect',
  'ui.inspect',
  'ui.inspectStyle',
  'surface.inspect',
  'logs.read',
  'network.read',
  'network.body',
  'errors.read',
  'session.logs.read',
  'evidence.screenshot.capture',
  'command.run',
  'command.batch',
  'app.reload',
  'app.restart',
  'ui.waitIdle',
  'viewport.set',
  'world.apply',
  'world.clear',
  'world.status',
  'recording.start',
  'recorder.start',
  'recorder.pause',
  'recorder.resume',
  'recorder.stop',
  'recorder.get',
  'recorder.steps',
  'recorder.export',
};

Map<String, Object?> _encodeProbe(_ProbeBinding binding) => <String, Object?>{
  'probeId': binding.probeId,
  'sessionId': binding.sessionId,
  'probe': binding.probe.toJson(),
};
