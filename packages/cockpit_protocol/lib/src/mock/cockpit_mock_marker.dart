import '../foundation/cockpit_foundation_value_reader.dart';

/// Marks a network entry as answered by a mock rule instead of the network.
final class CockpitMockMarker {
  /// Creates a CockpitMockMarker.
  const CockpitMockMarker({required this.scenario, required this.rule});

  final String scenario;

  /// The id of the rule that produced the response.
  ///
  /// When a mocked redirect ends on the real network, this is the rule that
  /// issued the last redirect.
  final String rule;

  /// Encodes this CockpitMockMarker as a JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'scenario': scenario,
    'rule': rule,
  };

  /// Decodes a CockpitMockMarker from a JSON object.
  factory CockpitMockMarker.fromJson(Map<String, Object?> json) {
    return CockpitMockMarker(
      scenario: CockpitFoundationValueReader.string(
        json['scenario'],
        r'$.scenario',
      ),
      rule: CockpitFoundationValueReader.string(json['rule'], r'$.rule'),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitMockMarker &&
            other.scenario == scenario &&
            other.rule == rule;
  }

  @override
  int get hashCode => Object.hash(scenario, rule);
}
