import 'package:collection/collection.dart';

import '../capture/cockpit_capture_kind.dart';
import '../capture/cockpit_capture_profile.dart';
import '../control/cockpit_command_status.dart';
import '../control/cockpit_command_type.dart';
import '../control/cockpit_locator.dart';
import '../control/cockpit_locator_resolution.dart';
import '../errors/cockpit_command_error.dart';
import '../foundation/cockpit_json_read.dart';
import '../runtime/cockpit_plane_kind.dart';
import '../runtime/cockpit_snapshot.dart';
import '../runtime/cockpit_surface_kind.dart';
import '../runtime/cockpit_target_kind.dart';
import 'cockpit_artifact_ref.dart';
import 'cockpit_observation.dart';

final class CockpitStepRecord {
  /// Creates a CockpitStepRecord.
  CockpitStepRecord({
    required this.index,
    required this.actionType,
    required Map<String, Object?> actionArgs,
    required this.observedAt,
    this.observation,
    this.snapshot,
    List<CockpitArtifactRef> artifactRefs = const [],
    this.commandType,
    this.locator,
    this.locatorResolution,
    this.commandError,
    this.durationMs,
    this.status,
    this.targetKind,
    this.executionPlane,
    this.surfaceKind,
    List<CockpitPlaneKind> fallbackTrail = const <CockpitPlaneKind>[],
    this.usedPlaneFallback = false,
    this.requestedCaptureProfile,
    this.resolvedCaptureKind,
    this.usedCaptureFallback = false,
    this.degradationReason,
    List<CockpitArtifactRef> captureRefs = const [],
  }) : actionArgs = Map.unmodifiable(actionArgs),
       artifactRefs = List.unmodifiable(artifactRefs),
       fallbackTrail = List.unmodifiable(fallbackTrail),
       captureRefs = List.unmodifiable(captureRefs);

  final int index;
  final String actionType;
  final Map<String, Object?> actionArgs;
  final DateTime observedAt;
  final CockpitObservation? observation;
  final CockpitSnapshot? snapshot;
  final List<CockpitArtifactRef> artifactRefs;
  final CockpitCommandType? commandType;
  final CockpitLocator? locator;
  final CockpitLocatorResolution? locatorResolution;
  final CockpitCommandError? commandError;
  final int? durationMs;
  final CockpitCommandStatus? status;
  final CockpitTargetKind? targetKind;
  final CockpitPlaneKind? executionPlane;
  final CockpitSurfaceKind? surfaceKind;
  final List<CockpitPlaneKind> fallbackTrail;
  final bool usedPlaneFallback;
  final CockpitCaptureProfile? requestedCaptureProfile;
  final CockpitCaptureKind? resolvedCaptureKind;
  final bool usedCaptureFallback;
  final String? degradationReason;
  final List<CockpitArtifactRef> captureRefs;

  static const MapEquality<String, Object?> _mapEquality =
      MapEquality<String, Object?>();
  static const ListEquality<CockpitArtifactRef> _artifactListEquality =
      ListEquality<CockpitArtifactRef>();
  static const ListEquality<CockpitPlaneKind> _planeListEquality =
      ListEquality<CockpitPlaneKind>();

  /// Encodes this CockpitStepRecord as a JSON object.
  Map<String, Object?> toJson() => {
    'index': index,
    'actionType': actionType,
    'actionArgs': actionArgs,
    'observedAt': observedAt.toUtc().toIso8601String(),
    if (observation != null) 'observation': observation!.toJson(),
    if (snapshot != null) 'snapshot': snapshot!.toJson(),
    'artifactRefs': artifactRefs.map((artifact) => artifact.toJson()).toList(),
    if (commandType != null) 'commandType': commandType!.name,
    if (locator != null) 'locator': locator!.toJson(),
    if (locatorResolution != null)
      'locatorResolution': locatorResolution!.toJson(),
    if (commandError != null) 'commandError': commandError!.toJson(),
    if (durationMs != null) 'durationMs': durationMs,
    if (status != null) 'status': status!.name,
    if (targetKind != null) 'targetKind': targetKind!.name,
    if (executionPlane != null) 'executionPlane': executionPlane!.name,
    if (surfaceKind != null) 'surfaceKind': surfaceKind!.name,
    if (fallbackTrail.isNotEmpty)
      'fallbackTrail': fallbackTrail.map((plane) => plane.name).toList(),
    if (usedPlaneFallback) 'usedPlaneFallback': usedPlaneFallback,
    if (requestedCaptureProfile != null)
      'requestedCaptureProfile': requestedCaptureProfile!.name,
    if (resolvedCaptureKind != null)
      'resolvedCaptureKind': resolvedCaptureKind!.name,
    'usedCaptureFallback': usedCaptureFallback,
    if (degradationReason != null) 'degradationReason': degradationReason,
    'captureRefs': captureRefs.map((artifact) => artifact.toJson()).toList(),
  };

  /// Decodes a CockpitStepRecord from a JSON object.
  factory CockpitStepRecord.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    final actionArgs =
        cockpitReadOptionalObject(json['actionArgs'], '$path.actionArgs') ??
        const <String, Object?>{};
    final rawArtifacts = json['artifactRefs'] == null
        ? const <Object?>[]
        : cockpitReadList(json['artifactRefs'], '$path.artifactRefs');
    final observationJson = cockpitReadOptionalObject(
      json['observation'],
      '$path.observation',
    );
    final snapshotJson = cockpitReadOptionalObject(
      json['snapshot'],
      '$path.snapshot',
    );
    final locatorJson = cockpitReadOptionalObject(
      json['locator'],
      '$path.locator',
    );
    final locatorResolutionJson = cockpitReadOptionalObject(
      json['locatorResolution'],
      '$path.locatorResolution',
    );
    final commandErrorJson = cockpitReadOptionalObject(
      json['commandError'],
      '$path.commandError',
    );
    final rawFallbackTrail = json['fallbackTrail'] == null
        ? const <Object?>[]
        : cockpitReadList(json['fallbackTrail'], '$path.fallbackTrail');
    final rawCaptureRefs = json['captureRefs'] == null
        ? const <Object?>[]
        : cockpitReadList(json['captureRefs'], '$path.captureRefs');

    return CockpitStepRecord(
      index: cockpitReadInt(json['index'], '$path.index'),
      actionType: cockpitReadString(json['actionType'], '$path.actionType'),
      actionArgs: actionArgs,
      observedAt: cockpitReadUtcDateTime(
        json['observedAt'],
        '$path.observedAt',
      ),
      observation: observationJson == null
          ? null
          : CockpitObservation.fromJson(
              observationJson,
              path: '$path.observation',
            ),
      snapshot: snapshotJson == null
          ? null
          : CockpitSnapshot.fromJson(snapshotJson, path: '$path.snapshot'),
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
      commandType: json['commandType'] == null
          ? null
          : CockpitCommandType.fromJson(
              json['commandType'],
              path: '$path.commandType',
            ),
      locator: locatorJson == null
          ? null
          : CockpitLocator.fromJson(locatorJson, path: '$path.locator'),
      locatorResolution: locatorResolutionJson == null
          ? null
          : CockpitLocatorResolution.fromJson(
              locatorResolutionJson,
              path: '$path.locatorResolution',
            ),
      commandError: commandErrorJson == null
          ? null
          : CockpitCommandError.fromJson(
              commandErrorJson,
              path: '$path.commandError',
            ),
      durationMs: cockpitReadOptionalInt(
        json['durationMs'],
        '$path.durationMs',
      ),
      status: json['status'] == null
          ? null
          : CockpitCommandStatus.fromJson(json['status'], path: '$path.status'),
      targetKind: json['targetKind'] == null
          ? null
          : CockpitTargetKind.fromJson(
              json['targetKind'],
              path: '$path.targetKind',
            ),
      executionPlane: json['executionPlane'] == null
          ? null
          : CockpitPlaneKind.fromJson(
              json['executionPlane'],
              path: '$path.executionPlane',
            ),
      surfaceKind: json['surfaceKind'] == null
          ? null
          : CockpitSurfaceKind.fromJson(
              json['surfaceKind'],
              path: '$path.surfaceKind',
            ),
      fallbackTrail: <CockpitPlaneKind>[
        for (var index = 0; index < rawFallbackTrail.length; index += 1)
          CockpitPlaneKind.fromJson(
            rawFallbackTrail[index],
            path: '$path.fallbackTrail[$index]',
          ),
      ],
      usedPlaneFallback:
          cockpitReadOptionalBool(
            json['usedPlaneFallback'],
            '$path.usedPlaneFallback',
          ) ??
          false,
      requestedCaptureProfile: json['requestedCaptureProfile'] == null
          ? null
          : CockpitCaptureProfile.fromJson(
              json['requestedCaptureProfile'],
              path: '$path.requestedCaptureProfile',
            ),
      resolvedCaptureKind: json['resolvedCaptureKind'] == null
          ? null
          : CockpitCaptureKind.fromJson(
              json['resolvedCaptureKind'],
              path: '$path.resolvedCaptureKind',
            ),
      usedCaptureFallback:
          cockpitReadOptionalBool(
            json['usedCaptureFallback'],
            '$path.usedCaptureFallback',
          ) ??
          false,
      degradationReason: cockpitReadOptionalString(
        json['degradationReason'],
        '$path.degradationReason',
      ),
      captureRefs: <CockpitArtifactRef>[
        for (var index = 0; index < rawCaptureRefs.length; index += 1)
          CockpitArtifactRef.fromJson(
            cockpitReadObject(
              rawCaptureRefs[index],
              '$path.captureRefs[$index]',
            ),
            path: '$path.captureRefs[$index]',
          ),
      ],
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitStepRecord &&
            other.index == index &&
            other.actionType == actionType &&
            _mapEquality.equals(other.actionArgs, actionArgs) &&
            other.observedAt == observedAt &&
            other.observation == observation &&
            other.snapshot == snapshot &&
            other.commandType == commandType &&
            other.locator == locator &&
            other.locatorResolution == locatorResolution &&
            other.commandError == commandError &&
            other.durationMs == durationMs &&
            other.status == status &&
            other.targetKind == targetKind &&
            other.executionPlane == executionPlane &&
            other.surfaceKind == surfaceKind &&
            other.usedPlaneFallback == usedPlaneFallback &&
            other.requestedCaptureProfile == requestedCaptureProfile &&
            other.resolvedCaptureKind == resolvedCaptureKind &&
            other.usedCaptureFallback == usedCaptureFallback &&
            other.degradationReason == degradationReason &&
            _planeListEquality.equals(other.fallbackTrail, fallbackTrail) &&
            _artifactListEquality.equals(other.artifactRefs, artifactRefs) &&
            _artifactListEquality.equals(other.captureRefs, captureRefs);
  }

  @override
  int get hashCode => Object.hashAll(<Object?>[
    index,
    actionType,
    _mapEquality.hash(actionArgs),
    observedAt,
    observation,
    snapshot,
    commandType,
    locator,
    locatorResolution,
    commandError,
    durationMs,
    status,
    targetKind,
    executionPlane,
    surfaceKind,
    _planeListEquality.hash(fallbackTrail),
    usedPlaneFallback,
    requestedCaptureProfile,
    resolvedCaptureKind,
    usedCaptureFallback,
    degradationReason,
    _artifactListEquality.hash(artifactRefs),
    _artifactListEquality.hash(captureRefs),
  ]);
}
