import '../foundation/cockpit_enum.dart';

enum CockpitCommandStatus {
  succeeded,
  failed;

  static CockpitCommandStatus fromJson(
    Object? json, {
    String path = r'$.status',
  }) => cockpitEnumFromJson(json, values, path);
}
