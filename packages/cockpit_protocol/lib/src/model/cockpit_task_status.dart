import '../foundation/cockpit_enum.dart';

enum CockpitTaskStatus {
  running,
  completed,
  failed;

  static CockpitTaskStatus fromJson(
    Object? value, {
    String path = r'$.status',
  }) => cockpitEnumFromJson(value, values, path);
}
