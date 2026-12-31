import '../foundation/cockpit_enum.dart';

enum CockpitCaptureFailurePolicy {
  failCommand,
  degradeCommand;

  static CockpitCaptureFailurePolicy fromJson(
    Object? json, {
    String path = r'$.captureFailurePolicy',
  }) => cockpitEnumFromJson(json, values, path);
}
