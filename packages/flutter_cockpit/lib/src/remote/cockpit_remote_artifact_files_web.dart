typedef CockpitRemoteArtifactTempFileFactory =
    Future<Object> Function(String basename);

String? cockpitExistingNonEmptyArtifactPath(String sourceFilePath) => null;

Future<void> cockpitDeleteArtifactFile(String sourceFilePath) {
  return Future<void>.value();
}

Future<String> cockpitWriteArtifactTempFile({
  required CockpitRemoteArtifactTempFileFactory factory,
  required String basename,
  required List<int> bytes,
}) {
  throw UnsupportedError(
    'Artifact temp file persistence is unavailable on Web/Wasm.',
  );
}

final class CockpitRemoteArtifactTempStorage {
  CockpitRemoteArtifactTempStorage({
    required this.launchId,
    required this.sanitizeBasename,
  });

  final String launchId;
  final String Function(String) sanitizeBasename;

  Future<Object> createTempFile(String basename) {
    throw UnsupportedError(
      'Artifact temp file persistence is unavailable on Web/Wasm.',
    );
  }

  Future<void> dispose() => Future<void>.value();
}
