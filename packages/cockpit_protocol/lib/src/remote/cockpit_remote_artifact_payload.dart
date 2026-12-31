import 'dart:convert';

import '../foundation/cockpit_json_read.dart';
import '../model/cockpit_artifact_ref.dart';

final class CockpitRemoteArtifactPayload {
  /// Creates a CockpitRemoteArtifactPayload.
  const CockpitRemoteArtifactPayload({
    required this.artifact,
    required this.bytes,
  });

  final CockpitArtifactRef artifact;
  final List<int> bytes;

  /// Encodes this CockpitRemoteArtifactPayload as a JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'artifact': artifact.toJson(),
    'bytesBase64': base64Encode(bytes),
  };

  /// Decodes a CockpitRemoteArtifactPayload from a JSON object.
  factory CockpitRemoteArtifactPayload.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    final artifactJson = cockpitReadObject(json['artifact'], '$path.artifact');
    final bytesBase64 = cockpitReadString(
      json['bytesBase64'],
      '$path.bytesBase64',
    );
    return CockpitRemoteArtifactPayload(
      artifact: CockpitArtifactRef.fromJson(
        artifactJson,
        path: '$path.artifact',
      ),
      bytes: base64Decode(bytesBase64),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitRemoteArtifactPayload &&
            other.artifact == artifact &&
            _listEquals(other.bytes, bytes);
  }

  @override
  int get hashCode => Object.hash(artifact, Object.hashAll(bytes));

  static bool _listEquals(List<int> left, List<int> right) {
    if (left.length != right.length) {
      return false;
    }
    for (var index = 0; index < left.length; index += 1) {
      if (left[index] != right[index]) {
        return false;
      }
    }
    return true;
  }
}
