import 'dart:convert';
import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';

/// Isolated per-launch restart record storing the last active [CockpitWorld]
/// under `<baseDir>/cockpit-world/<launchId>/state.json` alongside its binary
/// assets in `<baseDir>/cockpit-world/<launchId>/assets/`.
///
/// Only sibling `<launchId>` directories older than [defaultStaleAge] (24h) are
/// pruned on startup so concurrent desktop sessions never delete each other's
/// state.
final class CockpitWorldRestartRecord {
  CockpitWorldRestartRecord._(
    this._stateFile,
    this.assetsDirectory, {
    required this.exists,
    this.world,
  });

  static const String rootFolderName = 'cockpit-world';
  static const String stateFileName = 'state.json';
  static const String bootstrappedSentinelFileName = 'bootstrapped';
  static const String assetsFolderName = 'assets';
  static const Duration defaultStaleAge = Duration(hours: 24);
  static final RegExp _launchIdPattern = RegExp(r'^[A-Za-z0-9._-]{1,128}$');

  final File _stateFile;

  File get _bootstrappedSentinelFile =>
      File(_join(_stateFile.parent.path, bootstrappedSentinelFileName));

  /// Directory holding uploaded binary assets for this launch.
  final Directory assetsDirectory;

  /// Whether this launch left a readable record on disk (including an explicit
  /// clear recorded as `{"world": null}`).
  final bool exists;

  /// The world last recorded for this launch, or null when cleared/absent.
  final CockpitWorld? world;

  /// Opens the isolated record for [launchId] inside [directory] (defaulting to
  /// [Directory.systemTemp.path] when null or blank).
  ///
  /// Returns null when [launchId] is empty or unsafe.
  static CockpitWorldRestartRecord? open({
    String? launchId,
    String? directory,
    Duration staleAge = defaultStaleAge,
    DateTime Function()? now,
  }) {
    final id = launchId?.trim() ?? '';
    if (id == '.' || id == '..' || !_launchIdPattern.hasMatch(id)) {
      return null;
    }
    final trimmedDirectory = directory?.trim() ?? '';
    final basePath = trimmedDirectory.isEmpty
        ? Directory.systemTemp.path
        : trimmedDirectory;
    final namespaceDir = Directory(_join(basePath, rootFolderName));
    final launchDir = Directory(_join(namespaceDir.path, id));
    final stateFile = File(_join(launchDir.path, stateFileName));
    final assetsDir = Directory(_join(launchDir.path, assetsFolderName));

    _pruneStaleSiblings(
      namespaceDir,
      keepLaunchId: id,
      staleAge: staleAge,
      now: (now ?? DateTime.now)(),
    );

    CockpitWorld? world;
    var exists = false;
    try {
      if (stateFile.existsSync()) {
        world = _readWorld(stateFile);
        exists = true;
      }
    } on FileSystemException {
      // Unreadable record falls back to launchWorld/inactive.
    } on FormatException {
      // Corrupt record is not trusted to describe a world.
    }
    return CockpitWorldRestartRecord._(
      stateFile,
      assetsDir,
      exists: exists,
      world: world,
    );
  }

  /// Atomically writes [world] (or null when cleared) for the next isolate of
  /// this launch.
  void write(CockpitWorld? world) {
    final temporary = File('${_stateFile.path}.tmp');
    _stateFile.parent.createSync(recursive: true);
    temporary.writeAsStringSync(
      jsonEncode(<String, Object?>{'world': world?.toJson()}),
    );
    temporary.renameSync(_stateFile.path);
  }

  /// Whether cold-start bootstrap has already completed for this launch id.
  Future<bool> hasBootstrappedSentinel() => _bootstrappedSentinelFile.exists();

  /// Atomically writes `<baseDir>/cockpit-world/<launchId>/bootstrapped` so
  /// subsequent hot restarts with the same launch id skip the cold-start gate.
  Future<void> writeBootstrappedSentinel() async {
    final sentinel = _bootstrappedSentinelFile;
    final temporary = File('${sentinel.path}.tmp');
    await sentinel.parent.create(recursive: true);
    await temporary.writeAsString(DateTime.now().toUtc().toIso8601String());
    await temporary.rename(sentinel.path);
  }

  static CockpitWorld? _readWorld(File file) {
    final json = jsonDecode(file.readAsStringSync());
    if (json is! Map<String, Object?>) {
      throw const FormatException('A world restart record must be an object.');
    }
    final world = json['world'];
    if (world == null) {
      return null;
    }
    if (world is! Map<String, Object?>) {
      throw const FormatException(
        'The world field of a restart record must be an object.',
      );
    }
    return CockpitWorld.fromJson(world);
  }

  static void _pruneStaleSiblings(
    Directory namespaceDir, {
    required String keepLaunchId,
    required Duration staleAge,
    required DateTime now,
  }) {
    if (!namespaceDir.existsSync()) {
      return;
    }
    final cutoff = now.subtract(staleAge);
    try {
      for (final entity in namespaceDir.listSync()) {
        if (entity is! Directory) {
          continue;
        }
        final name = entity.uri.pathSegments
            .where((segment) => segment.isNotEmpty)
            .lastOrNull;
        if (name == null ||
            name == keepLaunchId ||
            name == '.' ||
            name == '..' ||
            !_launchIdPattern.hasMatch(name)) {
          continue;
        }
        try {
          var latestModified = entity.statSync().modified;
          final stateFile = File(_join(entity.path, stateFileName));
          if (stateFile.existsSync()) {
            final stateModified = stateFile.statSync().modified;
            if (stateModified.isAfter(latestModified)) {
              latestModified = stateModified;
            }
          }
          if (latestModified.isBefore(cutoff)) {
            entity.deleteSync(recursive: true);
          }
        } on FileSystemException {
          // Concurrent session activity or OS locks must never fail startup.
        }
      }
    } on FileSystemException {
      // Best-effort pruning only.
    }
  }

  static String _join(String directory, String name) {
    return directory.endsWith(Platform.pathSeparator)
        ? '$directory$name'
        : '$directory${Platform.pathSeparator}$name';
  }
}
