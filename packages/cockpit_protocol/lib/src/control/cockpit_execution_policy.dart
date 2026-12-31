import '../foundation/cockpit_enum.dart';

enum CockpitExecutionPolicy {
  auto,
  preferFlutter,
  preferNative,
  preferSystem,
  forcePlane,
  noFallback;

  static CockpitExecutionPolicy fromJson(
    Object? json, {
    String path = r'$.executionPolicy',
  }) => cockpitEnumFromJson(json, values, path);
}
