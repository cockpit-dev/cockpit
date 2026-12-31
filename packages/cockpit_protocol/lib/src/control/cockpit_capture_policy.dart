import '../foundation/cockpit_enum.dart';

enum CockpitCapturePolicy {
  none,
  afterAction,
  onFailure,
  afterActionAndFailure;

  static CockpitCapturePolicy fromJson(
    Object? json, {
    String path = r'$.capturePolicy',
  }) => cockpitEnumFromJson(json, values, path);
}
