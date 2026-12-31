import '../foundation/cockpit_json_read.dart';

final class CockpitEnvironment {
  /// Creates a CockpitEnvironment.
  const CockpitEnvironment({
    required this.platform,
    required this.flutterVersion,
    required this.dartVersion,
  });

  final String platform;
  final String flutterVersion;
  final String dartVersion;

  /// Encodes this CockpitEnvironment as a JSON object.
  Map<String, Object?> toJson() => {
    'platform': platform,
    'flutterVersion': flutterVersion,
    'dartVersion': dartVersion,
  };

  /// Decodes a CockpitEnvironment from a JSON object.
  factory CockpitEnvironment.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    return CockpitEnvironment(
      platform: cockpitReadString(json['platform'], '$path.platform'),
      flutterVersion: cockpitReadString(
        json['flutterVersion'],
        '$path.flutterVersion',
      ),
      dartVersion: cockpitReadString(json['dartVersion'], '$path.dartVersion'),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitEnvironment &&
            other.platform == platform &&
            other.flutterVersion == flutterVersion &&
            other.dartVersion == dartVersion;
  }

  @override
  int get hashCode => Object.hash(platform, flutterVersion, dartVersion);
}
