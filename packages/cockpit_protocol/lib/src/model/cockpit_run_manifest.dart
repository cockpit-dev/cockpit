import 'package:collection/collection.dart';

import '../foundation/cockpit_json_read.dart';
import 'cockpit_artifact_ref.dart';
import 'cockpit_task_status.dart';
import '../runtime/cockpit_plane_kind.dart';
import '../runtime/cockpit_surface_kind.dart';
import '../runtime/cockpit_target_kind.dart';

final class CockpitRunManifest {
  /// Creates a CockpitRunManifest.
  CockpitRunManifest({
    required this.sessionId,
    required this.taskId,
    required this.platform,
    required this.status,
    required this.startedAt,
    this.finishedAt,
    List<CockpitArtifactRef> artifactRefs = const [],
    this.failureSummary,
    this.targetKind,
    this.primaryExecutionPlane,
    List<CockpitPlaneKind> planesUsed = const [],
    List<CockpitSurfaceKind> surfaceKindsUsed = const [],
    this.fallbackCount = 0,
    List<String> capabilitiesUsed = const [],
    this.commandCount = 0,
    this.screenshotCount = 0,
    this.failureCount = 0,
    this.nativeScreenshotCount = 0,
    this.flutterScreenshotCount = 0,
    this.deliveryArtifactsReady = false,
    List<String> deliveryArtifactFailureCodes = const [],
    this.recordingCount = 0,
    this.nativeRecordingCount = 0,
    this.deliveryVideoReady = false,
    List<String> deliveryVideoFailureCodes = const [],
    this.runtimeEventCount = 0,
    this.runtimeErrorCount = 0,
    this.runtimeWarningCount = 0,
  }) : artifactRefs = List.unmodifiable(artifactRefs),
       planesUsed = List.unmodifiable(planesUsed),
       surfaceKindsUsed = List.unmodifiable(surfaceKindsUsed),
       capabilitiesUsed = List.unmodifiable(capabilitiesUsed),
       deliveryArtifactFailureCodes = List.unmodifiable(
         deliveryArtifactFailureCodes,
       ),
       deliveryVideoFailureCodes = List.unmodifiable(deliveryVideoFailureCodes);

  final String sessionId;
  final String taskId;
  final String platform;
  final CockpitTaskStatus status;
  final DateTime startedAt;
  final DateTime? finishedAt;
  final List<CockpitArtifactRef> artifactRefs;
  final String? failureSummary;
  final CockpitTargetKind? targetKind;
  final CockpitPlaneKind? primaryExecutionPlane;
  final List<CockpitPlaneKind> planesUsed;
  final List<CockpitSurfaceKind> surfaceKindsUsed;
  final int fallbackCount;
  final List<String> capabilitiesUsed;
  final int commandCount;
  final int screenshotCount;
  final int failureCount;
  final int nativeScreenshotCount;
  final int flutterScreenshotCount;
  final bool deliveryArtifactsReady;
  final List<String> deliveryArtifactFailureCodes;
  final int recordingCount;
  final int nativeRecordingCount;
  final bool deliveryVideoReady;
  final List<String> deliveryVideoFailureCodes;
  final int runtimeEventCount;
  final int runtimeErrorCount;
  final int runtimeWarningCount;

  static const ListEquality<CockpitArtifactRef> _artifactListEquality =
      ListEquality<CockpitArtifactRef>();
  static const ListEquality<CockpitPlaneKind> _planeListEquality =
      ListEquality<CockpitPlaneKind>();
  static const ListEquality<CockpitSurfaceKind> _surfaceListEquality =
      ListEquality<CockpitSurfaceKind>();
  static const ListEquality<String> _stringListEquality =
      ListEquality<String>();

  /// Encodes this CockpitRunManifest as a JSON object.
  Map<String, Object?> toJson() => {
    'sessionId': sessionId,
    'taskId': taskId,
    'platform': platform,
    'status': status.name,
    'startedAt': startedAt.toUtc().toIso8601String(),
    if (finishedAt != null) 'finishedAt': finishedAt!.toUtc().toIso8601String(),
    'artifactRefs': artifactRefs.map((artifact) => artifact.toJson()).toList(),
    if (failureSummary != null) 'failureSummary': failureSummary,
    if (targetKind != null) 'targetKind': targetKind!.name,
    if (primaryExecutionPlane != null)
      'primaryExecutionPlane': primaryExecutionPlane!.name,
    if (planesUsed.isNotEmpty)
      'planesUsed': planesUsed.map((plane) => plane.name).toList(),
    if (surfaceKindsUsed.isNotEmpty)
      'surfaceKindsUsed': surfaceKindsUsed
          .map((surface) => surface.name)
          .toList(),
    if (fallbackCount > 0) 'fallbackCount': fallbackCount,
    'capabilitiesUsed': capabilitiesUsed,
    'commandCount': commandCount,
    'screenshotCount': screenshotCount,
    'failureCount': failureCount,
    'nativeScreenshotCount': nativeScreenshotCount,
    'flutterScreenshotCount': flutterScreenshotCount,
    'deliveryArtifactsReady': deliveryArtifactsReady,
    'deliveryArtifactFailureCodes': deliveryArtifactFailureCodes,
    'recordingCount': recordingCount,
    'nativeRecordingCount': nativeRecordingCount,
    'deliveryVideoReady': deliveryVideoReady,
    'deliveryVideoFailureCodes': deliveryVideoFailureCodes,
    'runtimeEventCount': runtimeEventCount,
    'runtimeErrorCount': runtimeErrorCount,
    'runtimeWarningCount': runtimeWarningCount,
  };

  /// Decodes a CockpitRunManifest from a JSON object.
  factory CockpitRunManifest.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    final rawArtifacts = json['artifactRefs'] == null
        ? const <Object?>[]
        : cockpitReadList(json['artifactRefs'], '$path.artifactRefs');
    final rawPlanes = json['planesUsed'] == null
        ? const <Object?>[]
        : cockpitReadList(json['planesUsed'], '$path.planesUsed');
    final rawSurfaces = json['surfaceKindsUsed'] == null
        ? const <Object?>[]
        : cockpitReadList(json['surfaceKindsUsed'], '$path.surfaceKindsUsed');

    return CockpitRunManifest(
      sessionId: cockpitReadString(json['sessionId'], '$path.sessionId'),
      taskId: cockpitReadString(json['taskId'], '$path.taskId'),
      platform: cockpitReadString(json['platform'], '$path.platform'),
      status: CockpitTaskStatus.fromJson(json['status'], path: '$path.status'),
      startedAt: cockpitReadUtcDateTime(json['startedAt'], '$path.startedAt'),
      finishedAt: cockpitReadOptionalUtcDateTime(
        json['finishedAt'],
        '$path.finishedAt',
      ),
      artifactRefs: <CockpitArtifactRef>[
        for (var index = 0; index < rawArtifacts.length; index += 1)
          CockpitArtifactRef.fromJson(
            cockpitReadObject(
              rawArtifacts[index],
              '$path.artifactRefs[$index]',
            ),
            path: '$path.artifactRefs[$index]',
          ),
      ],
      failureSummary: cockpitReadOptionalString(
        json['failureSummary'],
        '$path.failureSummary',
      ),
      targetKind: json['targetKind'] == null
          ? null
          : CockpitTargetKind.fromJson(
              json['targetKind'],
              path: '$path.targetKind',
            ),
      primaryExecutionPlane: json['primaryExecutionPlane'] == null
          ? null
          : CockpitPlaneKind.fromJson(
              json['primaryExecutionPlane'],
              path: '$path.primaryExecutionPlane',
            ),
      planesUsed: <CockpitPlaneKind>[
        for (var index = 0; index < rawPlanes.length; index += 1)
          CockpitPlaneKind.fromJson(
            rawPlanes[index],
            path: '$path.planesUsed[$index]',
          ),
      ],
      surfaceKindsUsed: <CockpitSurfaceKind>[
        for (var index = 0; index < rawSurfaces.length; index += 1)
          CockpitSurfaceKind.fromJson(
            rawSurfaces[index],
            path: '$path.surfaceKindsUsed[$index]',
          ),
      ],
      fallbackCount:
          cockpitReadOptionalInt(
            json['fallbackCount'],
            '$path.fallbackCount',
          ) ??
          0,
      capabilitiesUsed: json['capabilitiesUsed'] == null
          ? const <String>[]
          : cockpitReadStringList(
              json['capabilitiesUsed'],
              '$path.capabilitiesUsed',
            ),
      commandCount:
          cockpitReadOptionalInt(json['commandCount'], '$path.commandCount') ??
          0,
      screenshotCount:
          cockpitReadOptionalInt(
            json['screenshotCount'],
            '$path.screenshotCount',
          ) ??
          0,
      failureCount:
          cockpitReadOptionalInt(json['failureCount'], '$path.failureCount') ??
          0,
      nativeScreenshotCount:
          cockpitReadOptionalInt(
            json['nativeScreenshotCount'],
            '$path.nativeScreenshotCount',
          ) ??
          0,
      flutterScreenshotCount:
          cockpitReadOptionalInt(
            json['flutterScreenshotCount'],
            '$path.flutterScreenshotCount',
          ) ??
          0,
      deliveryArtifactsReady:
          cockpitReadOptionalBool(
            json['deliveryArtifactsReady'],
            '$path.deliveryArtifactsReady',
          ) ??
          false,
      deliveryArtifactFailureCodes: json['deliveryArtifactFailureCodes'] == null
          ? const <String>[]
          : cockpitReadStringList(
              json['deliveryArtifactFailureCodes'],
              '$path.deliveryArtifactFailureCodes',
            ),
      recordingCount:
          cockpitReadOptionalInt(
            json['recordingCount'],
            '$path.recordingCount',
          ) ??
          0,
      nativeRecordingCount:
          cockpitReadOptionalInt(
            json['nativeRecordingCount'],
            '$path.nativeRecordingCount',
          ) ??
          0,
      deliveryVideoReady:
          cockpitReadOptionalBool(
            json['deliveryVideoReady'],
            '$path.deliveryVideoReady',
          ) ??
          false,
      deliveryVideoFailureCodes: json['deliveryVideoFailureCodes'] == null
          ? const <String>[]
          : cockpitReadStringList(
              json['deliveryVideoFailureCodes'],
              '$path.deliveryVideoFailureCodes',
            ),
      runtimeEventCount:
          cockpitReadOptionalInt(
            json['runtimeEventCount'],
            '$path.runtimeEventCount',
          ) ??
          0,
      runtimeErrorCount:
          cockpitReadOptionalInt(
            json['runtimeErrorCount'],
            '$path.runtimeErrorCount',
          ) ??
          0,
      runtimeWarningCount:
          cockpitReadOptionalInt(
            json['runtimeWarningCount'],
            '$path.runtimeWarningCount',
          ) ??
          0,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitRunManifest &&
            other.sessionId == sessionId &&
            other.taskId == taskId &&
            other.platform == platform &&
            other.status == status &&
            other.startedAt == startedAt &&
            other.finishedAt == finishedAt &&
            other.failureSummary == failureSummary &&
            other.targetKind == targetKind &&
            other.primaryExecutionPlane == primaryExecutionPlane &&
            _planeListEquality.equals(other.planesUsed, planesUsed) &&
            _surfaceListEquality.equals(
              other.surfaceKindsUsed,
              surfaceKindsUsed,
            ) &&
            other.fallbackCount == fallbackCount &&
            other.commandCount == commandCount &&
            other.screenshotCount == screenshotCount &&
            other.failureCount == failureCount &&
            other.nativeScreenshotCount == nativeScreenshotCount &&
            other.flutterScreenshotCount == flutterScreenshotCount &&
            other.deliveryArtifactsReady == deliveryArtifactsReady &&
            _stringListEquality.equals(
              other.deliveryArtifactFailureCodes,
              deliveryArtifactFailureCodes,
            ) &&
            other.recordingCount == recordingCount &&
            other.nativeRecordingCount == nativeRecordingCount &&
            other.deliveryVideoReady == deliveryVideoReady &&
            _stringListEquality.equals(
              other.deliveryVideoFailureCodes,
              deliveryVideoFailureCodes,
            ) &&
            other.runtimeEventCount == runtimeEventCount &&
            other.runtimeErrorCount == runtimeErrorCount &&
            other.runtimeWarningCount == runtimeWarningCount &&
            _stringListEquality.equals(
              other.capabilitiesUsed,
              capabilitiesUsed,
            ) &&
            _artifactListEquality.equals(other.artifactRefs, artifactRefs);
  }

  @override
  int get hashCode => Object.hashAll(<Object?>[
    sessionId,
    taskId,
    platform,
    status,
    startedAt,
    finishedAt,
    failureSummary,
    targetKind,
    primaryExecutionPlane,
    _planeListEquality.hash(planesUsed),
    _surfaceListEquality.hash(surfaceKindsUsed),
    fallbackCount,
    commandCount,
    screenshotCount,
    failureCount,
    nativeScreenshotCount,
    flutterScreenshotCount,
    deliveryArtifactsReady,
    _stringListEquality.hash(deliveryArtifactFailureCodes),
    recordingCount,
    nativeRecordingCount,
    deliveryVideoReady,
    _stringListEquality.hash(deliveryVideoFailureCodes),
    runtimeEventCount,
    runtimeErrorCount,
    runtimeWarningCount,
    _stringListEquality.hash(capabilitiesUsed),
    _artifactListEquality.hash(artifactRefs),
  ]);
}
