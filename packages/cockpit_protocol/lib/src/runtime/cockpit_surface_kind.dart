import '../foundation/cockpit_enum.dart';

enum CockpitSurfaceKind {
  flutterSemantic,
  nativeUi,
  systemUi,
  desktopWindow,
  browserDom,
  deviceShell,
  hostShell;

  static CockpitSurfaceKind fromJson(
    Object? json, {
    String path = r'$.surfaceKind',
  }) => cockpitEnumFromJson(json, values, path);
}
