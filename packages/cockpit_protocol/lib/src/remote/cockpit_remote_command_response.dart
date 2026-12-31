import '../control/cockpit_command_execution.dart';
import '../control/cockpit_command_result.dart';
import '../foundation/cockpit_json_read.dart';
import '../model/cockpit_step_record.dart';
import 'cockpit_remote_artifact_download.dart';
import 'cockpit_remote_artifact_payload.dart';

final class CockpitRemoteCommandResponse {
  /// Creates a CockpitRemoteCommandResponse.
  CockpitRemoteCommandResponse({
    required this.result,
    List<CockpitRemoteArtifactPayload> artifactPayloads =
        const <CockpitRemoteArtifactPayload>[],
    List<CockpitStepRecord> runtimeSteps = const <CockpitStepRecord>[],
    List<CockpitRemoteArtifactDownload> artifactDownloads =
        const <CockpitRemoteArtifactDownload>[],
  }) : artifactPayloads = List.unmodifiable(artifactPayloads),
       runtimeSteps = List.unmodifiable(runtimeSteps),
       artifactDownloads = List.unmodifiable(artifactDownloads);

  final CockpitCommandResult result;
  final List<CockpitRemoteArtifactPayload> artifactPayloads;
  final List<CockpitStepRecord> runtimeSteps;
  final List<CockpitRemoteArtifactDownload> artifactDownloads;

  /// Creates a CockpitRemoteCommandResponse using the named constructor `fromExecution`.
  factory CockpitRemoteCommandResponse.fromExecution(
    CockpitCommandExecution execution,
  ) {
    final artifactsByPath = {
      for (final artifact in execution.result.artifacts)
        artifact.relativePath: artifact,
    };
    return CockpitRemoteCommandResponse(
      result: execution.result,
      artifactPayloads: execution.artifactPayloads.entries
          .where((entry) => artifactsByPath.containsKey(entry.key))
          .map(
            (entry) => CockpitRemoteArtifactPayload(
              artifact: artifactsByPath[entry.key]!,
              bytes: entry.value,
            ),
          )
          .toList(growable: false),
      runtimeSteps: execution.runtimeSteps,
    );
  }

  CockpitCommandExecution toExecution() {
    return CockpitCommandExecution(
      result: result,
      artifactPayloads: <String, List<int>>{
        for (final payload in artifactPayloads)
          payload.artifact.relativePath: payload.bytes,
      },
      runtimeSteps: runtimeSteps,
    );
  }

  /// Encodes this CockpitRemoteCommandResponse as a JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'result': result.toJson(),
    'artifactPayloads': artifactPayloads
        .map((payload) => payload.toJson())
        .toList(growable: false),
    'runtimeSteps': runtimeSteps
        .map((step) => step.toJson())
        .toList(growable: false),
    if (artifactDownloads.isNotEmpty)
      'artifactDownloads': artifactDownloads
          .map((download) => download.toJson())
          .toList(growable: false),
  };

  /// Decodes a CockpitRemoteCommandResponse from a JSON object.
  factory CockpitRemoteCommandResponse.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    final resultJson = cockpitReadObject(json['result'], '$path.result');
    final payloadJson = json['artifactPayloads'] == null
        ? const <Object?>[]
        : cockpitReadList(json['artifactPayloads'], '$path.artifactPayloads');
    final runtimeStepsJson = json['runtimeSteps'] == null
        ? const <Object?>[]
        : cockpitReadList(json['runtimeSteps'], '$path.runtimeSteps');
    final downloadsJson = json['artifactDownloads'] == null
        ? const <Object?>[]
        : cockpitReadList(json['artifactDownloads'], '$path.artifactDownloads');

    return CockpitRemoteCommandResponse(
      result: CockpitCommandResult.fromJson(resultJson, path: '$path.result'),
      artifactPayloads: <CockpitRemoteArtifactPayload>[
        for (var index = 0; index < payloadJson.length; index += 1)
          CockpitRemoteArtifactPayload.fromJson(
            cockpitReadObject(
              payloadJson[index],
              '$path.artifactPayloads[$index]',
            ),
            path: '$path.artifactPayloads[$index]',
          ),
      ],
      runtimeSteps: <CockpitStepRecord>[
        for (var index = 0; index < runtimeStepsJson.length; index += 1)
          CockpitStepRecord.fromJson(
            cockpitReadObject(
              runtimeStepsJson[index],
              '$path.runtimeSteps[$index]',
            ),
            path: '$path.runtimeSteps[$index]',
          ),
      ],
      artifactDownloads: <CockpitRemoteArtifactDownload>[
        for (var index = 0; index < downloadsJson.length; index += 1)
          CockpitRemoteArtifactDownload.fromJson(
            cockpitReadObject(
              downloadsJson[index],
              '$path.artifactDownloads[$index]',
            ),
            path: '$path.artifactDownloads[$index]',
          ),
      ],
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitRemoteCommandResponse &&
            other.result == result &&
            _listEquals(other.artifactPayloads, artifactPayloads) &&
            _stepListEquals(other.runtimeSteps, runtimeSteps) &&
            _downloadListEquals(other.artifactDownloads, artifactDownloads);
  }

  @override
  int get hashCode => Object.hash(
    result,
    Object.hashAll(artifactPayloads),
    Object.hashAll(runtimeSteps),
    Object.hashAll(artifactDownloads),
  );

  static bool _listEquals(
    List<CockpitRemoteArtifactPayload> left,
    List<CockpitRemoteArtifactPayload> right,
  ) {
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

  static bool _stepListEquals(
    List<CockpitStepRecord> left,
    List<CockpitStepRecord> right,
  ) {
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

  static bool _downloadListEquals(
    List<CockpitRemoteArtifactDownload> left,
    List<CockpitRemoteArtifactDownload> right,
  ) {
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
