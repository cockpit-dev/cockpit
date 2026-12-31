import '../foundation/cockpit_enum.dart';

enum CockpitCaptureProfile {
  diagnostic,
  acceptance,
  flutterPreferred,
  nativePreferred;

  static CockpitCaptureProfile fromJson(
    Object? json, {
    String path = r'$.captureProfile',
  }) => cockpitEnumFromJson(json, values, path);
}
