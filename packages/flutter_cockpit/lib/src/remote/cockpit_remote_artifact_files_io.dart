import 'dart:async';
import 'dart:io';

import '../model/cockpit_artifact_naming.dart';

typedef CockpitRemoteArtifactTempFileFactory =
    Future<File> Function(String basename);

/// Resolves [sourceFilePath] to its canonical path if it exists and is
/// non-empty, or returns null.
String? cockpitExistingNonEmptyArtifactPath(String sourceFilePath) {
  final file = File(sourceFilePath);
  return file.existsSync() && file.lengthSync() > 0 ? file.path : null;
}

/// Best-effort deletion of a generated diagnostic artifact file.
Future<void> cockpitDeleteArtifactFile(String sourceFilePath) async {
  try {
    final file = File(sourceFilePath);
    if (await file.exists()) {
      await file.delete();
    }
  } on Object {
    // Best-effort cleanup only for generated diagnostics artifacts.
  }
}

/// Persists [bytes] via [factory] and returns the created file path.
Future<String> cockpitWriteArtifactTempFile({
  required CockpitRemoteArtifactTempFileFactory factory,
  required String basename,
  required List<int> bytes,
}) async {
  final file = await factory(basename);
  await file.parent.create(recursive: true);
  await file.writeAsBytes(bytes, flush: true);
  return file.path;
}

/// Manages a lazily created per-launch temp directory for remote artifacts.
final class CockpitRemoteArtifactTempStorage {
  CockpitRemoteArtifactTempStorage({
    required this.launchId,
    required this.sanitizeBasename,
  });

  final String launchId;
  final String Function(String) sanitizeBasename;
  Future<Directory>? _directoryFuture;
  int _counter = 0;

  Future<File> createTempFile(String basename) async {
    final directory = await _ensureDirectory();
    final sequence = (++_counter).toString().padLeft(6, '0');
    final safeBasename = sanitizeBasename(basename);
    final fileName =
        '${sequence}_${cockpitSortableTimestampToken(DateTime.now())}_$safeBasename';
    return File('${directory.path}${Platform.pathSeparator}$fileName');
  }

  Future<void> dispose() async {
    final directoryFuture = _directoryFuture;
    _directoryFuture = null;
    if (directoryFuture == null) {
      return;
    }
    try {
      final directory = await directoryFuture;
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    } on Object {
      // Best-effort cleanup only for the handler's dedicated temp directory.
    }
  }

  Future<Directory> _ensureDirectory() {
    final existing = _directoryFuture;
    if (existing != null) {
      return existing;
    }
    final trimmed = launchId.trim();
    final launchToken = trimmed.isEmpty ? '' : '${sanitizeBasename(trimmed)}_';
    final future = Directory.systemTemp.createTemp(
      'flutter_cockpit_remote_$launchToken',
    );
    _directoryFuture = future;
    unawaited(
      future.then<void>(
        (_) {},
        onError: (Object _, StackTrace _) {
          if (identical(_directoryFuture, future)) {
            _directoryFuture = null;
          }
        },
      ),
    );
    return future;
  }
}
