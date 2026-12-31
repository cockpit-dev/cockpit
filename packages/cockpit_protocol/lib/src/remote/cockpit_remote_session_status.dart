import 'package:collection/collection.dart';

import '../foundation/cockpit_json_read.dart';
import '../recording/cockpit_recording_capabilities.dart';
import '../recording/cockpit_recording_session.dart';
import '../model/cockpit_environment.dart';
import '../runtime/cockpit_capabilities.dart';
import '../runtime/cockpit_snapshot.dart';
import '../performance/cockpit_performance_capture.dart';
import '../world/cockpit_world_state.dart';

final class CockpitRemoteSessionStatus {
  /// Creates a CockpitRemoteSessionStatus.
  CockpitRemoteSessionStatus({
    required this.sessionId,
    required this.platform,
    required this.transportType,
    required this.currentRouteName,
    required this.capabilities,
    required this.recordingCapabilities,
    required this.snapshot,
    this.environment,
    this.processId,
    this.activeRecording,
    this.activePerformance,
    this.performanceCapture = false,
    this.world,
    this.worldTransports = const <String>{},
    this.phase = 'ready',
    this.buildMode,
  }) {
    if (phase != 'bootstrapping' && phase != 'ready') {
      throw FormatException(
        'Unsupported session phase "$phase". Expected bootstrapping or ready.',
      );
    }
  }

  final String sessionId;
  final String platform;
  final String transportType;
  final String? currentRouteName;
  final CockpitCapabilities capabilities;
  final CockpitRecordingCapabilities recordingCapabilities;
  final CockpitSnapshot snapshot;
  final CockpitEnvironment? environment;
  final int? processId;
  final CockpitRecordingSession? activeRecording;
  final CockpitPerformanceCaptureSession? activePerformance;
  final bool performanceCapture;

  /// Active deterministic world state inside the running application.
  final CockpitWorldState? world;

  /// World transport layers supported by the running application (e.g. `http`,
  /// `ws`, `channel`, `environment`, `fixtures`).
  final Set<String> worldTransports;

  /// Remote session lifecycle phase (`bootstrapping` or `ready`).
  final String phase;
  final String? buildMode;

  static const SetEquality<String> _setEquality = SetEquality<String>();

  /// Encodes this CockpitRemoteSessionStatus as a JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'sessionId': sessionId,
    'platform': platform,
    'transportType': transportType,
    if (currentRouteName != null) 'currentRouteName': currentRouteName,
    'capabilities': capabilities.toJson(),
    'recordingCapabilities': recordingCapabilities.toJson(),
    'snapshot': snapshot.toJson(),
    if (environment != null) 'environment': environment!.toJson(),
    if (processId != null) 'processId': processId,
    if (activeRecording != null) 'activeRecording': activeRecording!.toJson(),
    if (activePerformance != null)
      'activePerformance': activePerformance!.toJson(),
    if (performanceCapture) 'performanceCapture': true,
    if (world != null) 'world': world!.toJson(),
    if (worldTransports.isNotEmpty)
      'worldTransports': (worldTransports.toList(growable: false)..sort()),
    if (phase != 'ready') 'phase': phase,
    if (buildMode != null) 'build': buildMode,
  };

  /// Decodes a CockpitRemoteSessionStatus from a JSON object.
  factory CockpitRemoteSessionStatus.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    final capabilitiesJson = cockpitReadObject(
      json['capabilities'],
      '$path.capabilities',
    );
    final recordingCapabilitiesJson = cockpitReadObject(
      json['recordingCapabilities'],
      '$path.recordingCapabilities',
    );
    final snapshotJson = cockpitReadObject(json['snapshot'], '$path.snapshot');
    final environmentJson = cockpitReadOptionalObject(
      json['environment'],
      '$path.environment',
    );
    final activeRecordingJson = cockpitReadOptionalObject(
      json['activeRecording'],
      '$path.activeRecording',
    );
    final activePerformanceJson = cockpitReadOptionalObject(
      json['activePerformance'],
      '$path.activePerformance',
    );
    final worldJson = cockpitReadOptionalObject(json['world'], '$path.world');
    final phase = cockpitReadOptionalString(json['phase'], '$path.phase');
    if (phase != null && phase != 'bootstrapping' && phase != 'ready') {
      throw FormatException(
        'Unsupported session phase "$phase" at $path.phase.',
      );
    }
    final worldTransports = json['worldTransports'] == null
        ? const <String>{}
        : cockpitReadStringList(
            json['worldTransports'],
            '$path.worldTransports',
          ).toSet();
    final buildMode = cockpitReadOptionalString(json['build'], '$path.build');

    return CockpitRemoteSessionStatus(
      sessionId: cockpitReadString(json['sessionId'], '$path.sessionId'),
      platform: cockpitReadString(json['platform'], '$path.platform'),
      transportType: cockpitReadString(
        json['transportType'],
        '$path.transportType',
      ),
      currentRouteName: cockpitReadOptionalString(
        json['currentRouteName'],
        '$path.currentRouteName',
      ),
      capabilities: CockpitCapabilities.fromJson(
        capabilitiesJson,
        path: '$path.capabilities',
      ),
      recordingCapabilities: CockpitRecordingCapabilities.fromJson(
        recordingCapabilitiesJson,
      ),
      snapshot: CockpitSnapshot.fromJson(snapshotJson, path: '$path.snapshot'),
      environment: environmentJson == null
          ? null
          : CockpitEnvironment.fromJson(
              environmentJson,
              path: '$path.environment',
            ),
      processId: cockpitReadOptionalInt(json['processId'], '$path.processId'),
      activeRecording: activeRecordingJson == null
          ? null
          : CockpitRecordingSession.fromJson(
              activeRecordingJson,
              path: '$path.activeRecording',
            ),
      activePerformance: activePerformanceJson == null
          ? null
          : CockpitPerformanceCaptureSession.fromJson(activePerformanceJson),
      performanceCapture:
          cockpitReadOptionalBool(
            json['performanceCapture'],
            '$path.performanceCapture',
          ) ??
          false,
      world: worldJson == null
          ? null
          : CockpitWorldState.fromJson(worldJson, path: '$path.world'),
      worldTransports: Set<String>.unmodifiable(worldTransports),
      phase: phase ?? 'ready',
      buildMode: buildMode,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitRemoteSessionStatus &&
            other.sessionId == sessionId &&
            other.platform == platform &&
            other.transportType == transportType &&
            other.currentRouteName == currentRouteName &&
            other.capabilities == capabilities &&
            other.recordingCapabilities == recordingCapabilities &&
            other.snapshot == snapshot &&
            other.environment == environment &&
            other.processId == processId &&
            other.activeRecording == activeRecording &&
            other.activePerformance == activePerformance &&
            other.performanceCapture == performanceCapture &&
            other.world == world &&
            _setEquality.equals(other.worldTransports, worldTransports) &&
            other.phase == phase &&
            other.buildMode == buildMode;
  }

  @override
  int get hashCode => Object.hash(
    sessionId,
    platform,
    transportType,
    currentRouteName,
    capabilities,
    recordingCapabilities,
    snapshot,
    environment,
    processId,
    activeRecording,
    activePerformance,
    performanceCapture,
    world,
    _setEquality.hash(worldTransports),
    phase,
    buildMode,
  );
}
