import 'package:collection/collection.dart';

import '../capture/cockpit_capture_kind.dart';
import '../capture/cockpit_capture_profile.dart';
import '../errors/cockpit_command_error.dart';
import '../foundation/cockpit_json_read.dart';
import '../model/cockpit_artifact_ref.dart';
import 'cockpit_command_type.dart';
import 'cockpit_locator_resolution.dart';

final class CockpitCommandResult {
  /// Creates a CockpitCommandResult.
  CockpitCommandResult({
    required this.success,
    required this.commandId,
    required this.commandType,
    this.locatorResolution,
    required this.durationMs,
    List<CockpitArtifactRef> artifacts = const <CockpitArtifactRef>[],
    Map<String, Object?>? snapshot,
    this.requestedCaptureProfile,
    this.resolvedCaptureKind,
    this.usedCaptureFallback = false,
    this.degradationReason,
    Map<String, Object?>? surface,
    Map<String, Object?>? appState,
    Map<String, Object?>? actionResult,
    this.changed,
    this.error,
  }) : artifacts = List.unmodifiable(artifacts),
       snapshot = snapshot == null ? null : Map.unmodifiable(snapshot),
       surface = surface == null ? null : Map.unmodifiable(surface),
       appState = appState == null ? null : Map.unmodifiable(appState),
       actionResult = actionResult == null
           ? null
           : Map.unmodifiable(actionResult);

  final bool success;
  final String commandId;
  final CockpitCommandType commandType;
  final CockpitLocatorResolution? locatorResolution;
  final int durationMs;
  final List<CockpitArtifactRef> artifacts;
  final Map<String, Object?>? snapshot;
  final CockpitCaptureProfile? requestedCaptureProfile;
  final CockpitCaptureKind? resolvedCaptureKind;
  final bool usedCaptureFallback;
  final String? degradationReason;
  final Map<String, Object?>? surface;

  /// App-authored state returned by `describeApp` commands. The application
  /// decides what to expose; the payload is bounded and redacted before it
  /// leaves the app process.
  final Map<String, Object?>? appState;

  /// Value returned by the app-registered handler of an `appAction` command.
  /// Null when the handler returns nothing; the payload is bounded and
  /// redacted before it leaves the app process.
  final Map<String, Object?>? actionResult;
  final bool? changed;
  final CockpitCommandError? error;

  static const ListEquality<CockpitArtifactRef> _artifactListEquality =
      ListEquality<CockpitArtifactRef>();
  static const MapEquality<String, Object?> _mapEquality =
      MapEquality<String, Object?>();

  /// Encodes this CockpitCommandResult as a JSON object.
  Map<String, Object?> toJson() => {
    'success': success,
    'commandId': commandId,
    'commandType': commandType.name,
    if (locatorResolution != null)
      'locatorResolution': locatorResolution!.toJson(),
    'durationMs': durationMs,
    'artifacts': artifacts.map((artifact) => artifact.toJson()).toList(),
    if (snapshot != null) 'snapshot': snapshot,
    if (requestedCaptureProfile != null)
      'requestedCaptureProfile': requestedCaptureProfile!.name,
    if (resolvedCaptureKind != null)
      'resolvedCaptureKind': resolvedCaptureKind!.name,
    'usedCaptureFallback': usedCaptureFallback,
    if (degradationReason != null) 'degradationReason': degradationReason,
    if (surface != null) 'surface': surface,
    if (appState != null) 'appState': appState,
    if (actionResult != null) 'actionResult': actionResult,
    if (changed != null) 'changed': changed,
    if (error != null) 'error': error!.toJson(),
  };

  /// Decodes a CockpitCommandResult from a JSON object.
  factory CockpitCommandResult.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    final locatorResolutionJson = cockpitReadOptionalObject(
      json['locatorResolution'],
      '$path.locatorResolution',
    );
    final errorJson = cockpitReadOptionalObject(json['error'], '$path.error');
    final snapshotJson = cockpitReadOptionalObject(
      json['snapshot'],
      '$path.snapshot',
    );
    final surfaceJson = cockpitReadOptionalObject(
      json['surface'],
      '$path.surface',
    );
    final appStateJson = cockpitReadOptionalObject(
      json['appState'],
      '$path.appState',
    );
    final actionResultJson = cockpitReadOptionalObject(
      json['actionResult'],
      '$path.actionResult',
    );
    final rawArtifacts = json['artifacts'] == null
        ? const <Object?>[]
        : cockpitReadList(json['artifacts'], '$path.artifacts');
    final requestedCaptureProfile = json['requestedCaptureProfile'];
    final resolvedCaptureKind = json['resolvedCaptureKind'];

    return CockpitCommandResult(
      success: cockpitReadBool(json['success'], '$path.success'),
      commandId: cockpitReadString(json['commandId'], '$path.commandId'),
      commandType: CockpitCommandType.fromJson(
        json['commandType'],
        path: '$path.commandType',
      ),
      locatorResolution: locatorResolutionJson == null
          ? null
          : CockpitLocatorResolution.fromJson(
              locatorResolutionJson,
              path: '$path.locatorResolution',
            ),
      durationMs: cockpitReadInt(json['durationMs'], '$path.durationMs'),
      artifacts: <CockpitArtifactRef>[
        for (var index = 0; index < rawArtifacts.length; index += 1)
          CockpitArtifactRef.fromJson(
            cockpitReadObject(rawArtifacts[index], '$path.artifacts[$index]'),
            path: '$path.artifacts[$index]',
          ),
      ],
      snapshot: snapshotJson,
      requestedCaptureProfile: requestedCaptureProfile == null
          ? null
          : CockpitCaptureProfile.fromJson(
              requestedCaptureProfile,
              path: '$path.requestedCaptureProfile',
            ),
      resolvedCaptureKind: resolvedCaptureKind == null
          ? null
          : CockpitCaptureKind.fromJson(
              resolvedCaptureKind,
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
      surface: surfaceJson,
      appState: appStateJson,
      actionResult: actionResultJson,
      changed: cockpitReadOptionalBool(json['changed'], '$path.changed'),
      error: errorJson == null
          ? null
          : CockpitCommandError.fromJson(errorJson, path: '$path.error'),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitCommandResult &&
            other.success == success &&
            other.commandId == commandId &&
            other.commandType == commandType &&
            other.locatorResolution == locatorResolution &&
            other.durationMs == durationMs &&
            _artifactListEquality.equals(other.artifacts, artifacts) &&
            _mapEquality.equals(other.snapshot, snapshot) &&
            other.requestedCaptureProfile == requestedCaptureProfile &&
            other.resolvedCaptureKind == resolvedCaptureKind &&
            other.usedCaptureFallback == usedCaptureFallback &&
            other.degradationReason == degradationReason &&
            _mapEquality.equals(other.surface, surface) &&
            _mapEquality.equals(other.appState, appState) &&
            _mapEquality.equals(other.actionResult, actionResult) &&
            other.changed == changed &&
            other.error == error;
  }

  @override
  int get hashCode => Object.hash(
    success,
    commandId,
    commandType,
    locatorResolution,
    durationMs,
    _artifactListEquality.hash(artifacts),
    snapshot == null ? null : _mapEquality.hash(snapshot!),
    requestedCaptureProfile,
    resolvedCaptureKind,
    usedCaptureFallback,
    degradationReason,
    surface == null ? null : _mapEquality.hash(surface!),
    appState == null ? null : _mapEquality.hash(appState!),
    actionResult == null ? null : _mapEquality.hash(actionResult!),
    changed,
    error,
  );
}
