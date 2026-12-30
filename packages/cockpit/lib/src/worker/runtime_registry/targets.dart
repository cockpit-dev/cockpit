part of '../cockpit_worker_runtime_registry.dart';

extension _CockpitWorkerRuntimeRegistryTargets on CockpitWorkerRuntimeRegistry {
  CockpitWorkerTargetBinding? _selectReusableDevelopmentTarget(
    CockpitWorkerTargetRegistration registration,
  ) {
    if (!_isReusableDevelopmentRegistration(registration)) return null;
    final matches = _targets.values
        .where(
          (target) =>
              _sameTargetRegistration(target.registration, registration),
        )
        .toList(growable: false);
    if (matches.isEmpty) return null;
    matches.sort(_compareTargetRuntimePriority);
    return matches.first;
  }

  bool _pruneDevelopmentTargetRegistrations(
    CockpitWorkerTargetRegistration registration, {
    String? keepTargetId,
  }) {
    if (!_isReusableDevelopmentRegistration(registration)) return false;
    var changed = false;
    final candidates = _targets.values
        .where(
          (target) =>
              target.targetId != keepTargetId &&
              _sameDevelopmentLaunchIdentity(
                target.registration,
                registration,
              ) &&
              !_targetOwnsRuntime(target.targetId),
        )
        .map((target) => target.targetId)
        .toList(growable: false);
    for (final targetId in candidates) {
      changed = _targets.remove(targetId) != null || changed;
    }
    return changed;
  }

  bool _targetOwnsRuntime(String targetId) =>
      _targets[targetId]?.handle != null ||
      _apps.values.any((app) => app.targetId == targetId) ||
      _sessions.values.any((session) => session.targetId == targetId);

  int _compareTargetRuntimePriority(
    CockpitWorkerTargetBinding left,
    CockpitWorkerTargetBinding right,
  ) {
    final runtime = _targetRuntimePriority(
      right.targetId,
    ).compareTo(_targetRuntimePriority(left.targetId));
    if (runtime != 0) return runtime;
    final launched = right.handle?.launchedAt.compareTo(
      left.handle?.launchedAt ?? DateTime.fromMillisecondsSinceEpoch(0),
    );
    if (launched != null && launched != 0) return launched;
    return left.targetId.compareTo(right.targetId);
  }

  int _targetRuntimePriority(String targetId) {
    var priority = _targets[targetId]?.handle == null ? 0 : 1;
    if (_apps.values.any((app) => app.targetId == targetId)) priority += 2;
    if (_sessions.values.any((session) => session.targetId == targetId)) {
      priority += 4;
    }
    return priority;
  }

  bool _isReusableDevelopmentRegistration(
    CockpitWorkerTargetRegistration registration,
  ) =>
      registration.targetKind == CockpitTargetKind.flutterApp &&
      registration.mode == CockpitAppMode.development &&
      registration.entrypoint != null &&
      registration.entrypointSha256 != null &&
      (registration.environment == CockpitTestTargetEnvironment.development ||
          registration.environment == CockpitTestTargetEnvironment.test);

  bool _sameDevelopmentLaunchIdentity(
    CockpitWorkerTargetRegistration left,
    CockpitWorkerTargetRegistration right,
  ) =>
      _isReusableDevelopmentRegistration(left) &&
      _isReusableDevelopmentRegistration(right) &&
      left.workspaceId == right.workspaceId &&
      left.platform == right.platform &&
      left.deviceId == right.deviceId &&
      left.entrypoint == right.entrypoint &&
      left.flavor == right.flavor &&
      left.appId == right.appId &&
      left.wdaUrl == right.wdaUrl &&
      left.cdpUrl == right.cdpUrl &&
      left.targetKind == right.targetKind &&
      left.mode == right.mode &&
      left.environment == right.environment;

  bool _sameTargetRegistration(
    CockpitWorkerTargetRegistration left,
    CockpitWorkerTargetRegistration right,
  ) =>
      _sameDevelopmentLaunchIdentity(left, right) &&
      left.entrypointSha256 == right.entrypointSha256;

  void _validateRegistration(CockpitWorkerTargetRegistration registration) {
    _requireWorkspace(registration.workspaceId);
    workerString(registration.platform, r'$.platform', maximum: 32);
    workerString(registration.deviceId, r'$.deviceId', maximum: 512);
    if (registration.flavor != null) {
      workerString(registration.flavor, r'$.flavor', maximum: 256);
    }
    final appId = registration.appId;
    if (appId != null) {
      workerString(appId, r'$.appId', maximum: 512);
      if (appId.trim().isEmpty) {
        throw const CockpitApplicationServiceException(
          code: 'targetAppIdInvalid',
          message: 'Target appId must not be blank.',
        );
      }
    } else if (_targetKindRequiresAppId(registration.targetKind)) {
      throw const CockpitApplicationServiceException(
        code: 'targetAppIdRequired',
        message: 'Target kind requires an appId.',
      );
    }
    if (registration.wdaUrl case final wdaUrl?) {
      workerString(wdaUrl, r'$.wdaUrl', maximum: 2048);
      final uri = Uri.tryParse(wdaUrl);
      if (uri == null ||
          !const <String>{'http', 'https'}.contains(uri.scheme) ||
          uri.host.isEmpty) {
        throw const CockpitApplicationServiceException(
          code: 'targetWdaUrlInvalid',
          message: 'Target wdaUrl must be an absolute HTTP(S) URL.',
        );
      }
    }
    if (registration.cdpUrl case final cdpUrl?) {
      workerString(cdpUrl, r'$.cdpUrl', maximum: 2048);
      final uri = Uri.tryParse(cdpUrl);
      if (uri == null ||
          !const <String>{'http', 'https', 'ws', 'wss'}.contains(uri.scheme) ||
          uri.host.isEmpty) {
        throw const CockpitApplicationServiceException(
          code: 'targetCdpUrlInvalid',
          message: 'Target cdpUrl must be an absolute HTTP(S) or WS(S) URL.',
        );
      }
    }
    final entrypoint = registration.entrypoint;
    final entrypointSha256 = registration.entrypointSha256;
    if ((entrypoint == null) != (entrypointSha256 == null)) {
      throw const CockpitApplicationServiceException(
        code: 'targetEntrypointIdentityInvalid',
        message: 'Target entrypoint path and digest must be bound together.',
      );
    }
    if (entrypoint != null && entrypointSha256 != null) {
      workerString(entrypoint, r'$.entrypoint', maximum: 4096);
      if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(entrypointSha256)) {
        throw const CockpitApplicationServiceException(
          code: 'targetEntrypointIdentityInvalid',
          message: 'Target entrypoint digest is invalid.',
        );
      }
      final normalized = p.normalize(entrypoint);
      if (p.isAbsolute(entrypoint) ||
          normalized == '..' ||
          normalized.startsWith('../') ||
          normalized.startsWith('..${p.separator}')) {
        throw const CockpitApplicationServiceException(
          code: 'targetOutsideWorkspace',
          message: 'Target entrypoint must be workspace-relative and confined.',
        );
      }
    }
  }

  Future<void> _validateTargetEntrypointCurrent(
    CockpitWorkerTargetRegistration registration,
  ) async {
    if (registration.targetKind != CockpitTargetKind.flutterApp) return;
    final relative = registration.entrypoint;
    final expectedSha256 = registration.entrypointSha256;
    if (relative == null || expectedSha256 == null) return;
    final root = p.normalize(
      await Directory(workspaceRoot).resolveSymbolicLinks(),
    );
    final candidate = p.normalize(p.join(root, relative));
    if (!p.equals(root, p.normalize(workspaceRoot)) ||
        !p.isWithin(root, candidate) ||
        await FileSystemEntity.type(candidate, followLinks: false) !=
            FileSystemEntityType.file) {
      throw const CockpitApplicationServiceException(
        code: 'targetEntrypointStale',
        message: 'Target entrypoint is no longer a confined regular file.',
      );
    }
    final canonical = p.normalize(await File(candidate).resolveSymbolicLinks());
    if (!p.equals(canonical, candidate) || !p.isWithin(root, canonical)) {
      throw const CockpitApplicationServiceException(
        code: 'targetEntrypointStale',
        message: 'Target entrypoint resolves outside the workspace.',
      );
    }
    RandomAccessFile? handle;
    try {
      handle = await File(canonical).open(mode: FileMode.read);
      final length = await handle.length();
      if (length > CockpitWorkerDocumentIndex.maximumIndexedFileBytes) {
        throw const CockpitApplicationServiceException(
          code: 'targetEntrypointStale',
          message: 'Target entrypoint exceeds the indexed size bound.',
        );
      }
      final bytes = await handle.read(length);
      final afterType = await FileSystemEntity.type(
        candidate,
        followLinks: false,
      );
      final afterCanonical = afterType == FileSystemEntityType.file
          ? p.normalize(await File(candidate).resolveSymbolicLinks())
          : null;
      if (bytes.length != length ||
          afterCanonical == null ||
          !p.equals(afterCanonical, canonical) ||
          sha256.convert(bytes).toString() != expectedSha256) {
        throw const CockpitApplicationServiceException(
          code: 'targetEntrypointStale',
          message: 'Target entrypoint changed after registration.',
        );
      }
    } finally {
      await handle?.close();
    }
  }

  ({String projectDir, String? launchEntrypoint}) _resolveTargetProject(
    CockpitWorkerTargetRegistration registration, {
    required bool requireProject,
  }) {
    final entrypoint = registration.entrypoint;
    if (registration.targetKind != CockpitTargetKind.flutterApp ||
        entrypoint == null) {
      return (projectDir: workspaceRoot, launchEntrypoint: entrypoint);
    }
    final absoluteEntrypoint = p.normalize(p.join(workspaceRoot, entrypoint));
    var directory = p.dirname(absoluteEntrypoint);
    while (p.equals(directory, workspaceRoot) ||
        p.isWithin(workspaceRoot, directory)) {
      final manifest = p.join(directory, 'pubspec.yaml');
      if (FileSystemEntity.typeSync(manifest, followLinks: false) ==
          FileSystemEntityType.file) {
        final canonicalManifest = p.normalize(
          File(manifest).resolveSymbolicLinksSync(),
        );
        if (p.equals(canonicalManifest, manifest)) {
          return (
            projectDir: directory,
            launchEntrypoint: p.relative(absoluteEntrypoint, from: directory),
          );
        }
      }
      if (p.equals(directory, workspaceRoot)) break;
      directory = p.dirname(directory);
    }
    if (!requireProject) {
      return (projectDir: workspaceRoot, launchEntrypoint: entrypoint);
    }
    throw CockpitApplicationServiceException(
      code: 'flutterProjectNotFound',
      message: 'No Flutter pubspec.yaml contains the selected entrypoint.',
      details: <String, Object?>{'entrypoint': entrypoint},
    );
  }

  void _requireWorkspace(String candidate) {
    if (candidate != workspaceId) {
      throw const CockpitApplicationServiceException(
        code: 'workspaceMismatch',
        message: 'Opaque reference belongs to another workspace.',
      );
    }
  }
}
