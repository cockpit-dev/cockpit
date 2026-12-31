import '../foundation/cockpit_enum.dart';

enum CockpitPlaneKind {
  flutterSemanticPlane,
  nativeUiPlane,
  deviceSystemPlane,
  hostPlane;

  static CockpitPlaneKind fromJson(
    Object? json, {
    String path = r'$.planeKind',
  }) => cockpitEnumFromJson(json, values, path);
}
