import 'package:collection/collection.dart';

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
    final capabilitiesJson = json['capabilities'] as Map<Object?, Object?>;
    final recordingCapabilitiesJson =
        json['recordingCapabilities'] as Map<Object?, Object?>;
    final snapshotJson = json['snapshot'] as Map<Object?, Object?>;
    final environmentJson = json['environment'];
    final activeRecordingJson = json['activeRecording'];
    final activePerformanceJson = json['activePerformance'];
    final worldJson = json['world'];
    final rawTransports = json['worldTransports'];
    final phase = json['phase'];
    if (phase != null && phase != 'bootstrapping' && phase != 'ready') {
      throw FormatException(
        'Unsupported session phase "$phase" at $path.phase.',
      );
    }
    final worldTransports = rawTransports == null
        ? const <String>{}
        : (rawTransports as List<Object?>)
              .map((item) => item! as String)
              .toSet();
    final buildMode = json['build'];

    return CockpitRemoteSessionStatus(
      sessionId: json['sessionId']! as String,
      platform: json['platform']! as String,
      transportType: json['transportType']! as String,
      currentRouteName: json['currentRouteName'] as String?,
      capabilities: CockpitCapabilities.fromJson(
        Map<String, Object?>.from(capabilitiesJson),
        path: '$path.capabilities',
      ),
      recordingCapabilities: CockpitRecordingCapabilities.fromJson(
        Map<String, Object?>.from(recordingCapabilitiesJson),
      ),
      snapshot: CockpitSnapshot.fromJson(
        Map<String, Object?>.from(snapshotJson),
        path: '$path.snapshot',
      ),
      environment: environmentJson == null
          ? null
          : CockpitEnvironment.fromJson(
              Map<String, Object?>.from(
                environmentJson as Map<Object?, Object?>,
              ),
            ),
      processId: json['processId'] as int?,
      activeRecording: activeRecordingJson == null
          ? null
          : CockpitRecordingSession.fromJson(
              Map<String, Object?>.from(
                activeRecordingJson as Map<Object?, Object?>,
              ),
            ),
      activePerformance: activePerformanceJson == null
          ? null
          : CockpitPerformanceCaptureSession.fromJson(
              Map<String, Object?>.from(
                activePerformanceJson as Map<Object?, Object?>,
              ),
            ),
      performanceCapture: json['performanceCapture'] as bool? ?? false,
      world: worldJson == null
          ? null
          : CockpitWorldState.fromJson(
              Map<String, Object?>.from(worldJson as Map<Object?, Object?>),
              path: '$path.world',
            ),
      worldTransports: Set<String>.unmodifiable(worldTransports),
      phase: phase as String? ?? 'ready',
      buildMode: buildMode as String?,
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
