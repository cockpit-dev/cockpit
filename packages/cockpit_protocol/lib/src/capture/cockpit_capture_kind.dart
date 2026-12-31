import '../foundation/cockpit_enum.dart';

enum CockpitCaptureKind {
  flutterView,
  appNative,
  hostSystem,
  nativeAcceptance;

  static CockpitCaptureKind fromJson(
    Object? json, {
    String path = r'$.captureKind',
  }) => cockpitEnumFromJson(json, values, path);
}
