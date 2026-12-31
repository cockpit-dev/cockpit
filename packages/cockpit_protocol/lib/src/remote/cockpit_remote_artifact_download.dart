import '../foundation/cockpit_json_read.dart';
import '../model/cockpit_artifact_ref.dart';

final class CockpitRemoteArtifactDownload {
  /// Creates a CockpitRemoteArtifactDownload.
  const CockpitRemoteArtifactDownload({
    required this.artifact,
    required this.downloadPath,
  });

  final CockpitArtifactRef artifact;
  final String downloadPath;

  /// Encodes this CockpitRemoteArtifactDownload as a JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'artifact': artifact.toJson(),
    'downloadPath': downloadPath,
  };

  /// Decodes a CockpitRemoteArtifactDownload from a JSON object.
  factory CockpitRemoteArtifactDownload.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    final artifactJson = cockpitReadObject(json['artifact'], '$path.artifact');
    return CockpitRemoteArtifactDownload(
      artifact: CockpitArtifactRef.fromJson(
        artifactJson,
        path: '$path.artifact',
      ),
      downloadPath: cockpitReadString(
        json['downloadPath'],
        '$path.downloadPath',
      ),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitRemoteArtifactDownload &&
            other.artifact == artifact &&
            other.downloadPath == downloadPath;
  }

  @override
  int get hashCode => Object.hash(artifact, downloadPath);
}
