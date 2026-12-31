import '../foundation/cockpit_enum.dart';

enum CockpitEvidenceCapability {
  flutterScreenshot,
  nativeScreenshot,
  windowCapture,
  screenRecording,
  appLogs,
  deviceLogs,
  runtimeErrors,
  crashReports,
  networkSignals,
  domSnapshot,
  windowTree;

  static CockpitEvidenceCapability fromJson(
    Object? json, {
    String path = r'$.evidenceCapability',
  }) => cockpitEnumFromJson(json, values, path);
}
