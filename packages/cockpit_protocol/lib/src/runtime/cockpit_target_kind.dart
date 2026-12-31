import '../foundation/cockpit_enum.dart';

enum CockpitTargetKind {
  flutterApp,
  nativeApp,
  desktopApp,
  browserPage,
  systemSurface,
  device,
  hostWorkspace;

  static CockpitTargetKind fromJson(
    Object? json, {
    String path = r'$.targetKind',
  }) => cockpitEnumFromJson(json, values, path);
}
