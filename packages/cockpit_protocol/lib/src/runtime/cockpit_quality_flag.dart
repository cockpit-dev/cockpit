import '../foundation/cockpit_enum.dart';

enum CockpitQualityFlag {
  experimental,
  simulatorOnly,
  realDeviceOnly,
  requiresAccessibility,
  requiresDeveloperMode,
  requiresBrowserDriver,
  requiresForegroundWindow;

  static CockpitQualityFlag fromJson(
    Object? json, {
    String path = r'$.qualityFlag',
  }) => cockpitEnumFromJson(json, values, path);
}
