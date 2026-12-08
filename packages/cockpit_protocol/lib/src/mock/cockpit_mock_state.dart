import 'package:collection/collection.dart';

import '../foundation/cockpit_foundation_value_reader.dart';

/// The mock state currently active inside the running application.
///
/// [scenario] is null when no scenario is active and every request reaches the
/// real network.
final class CockpitMockState {
  /// Creates a CockpitMockState.
  const CockpitMockState({
    this.scenario,
    this.http = const <CockpitMockRuleState>[],
  });

  /// A state with no active scenario.
  static const CockpitMockState inactive = CockpitMockState();

  final String? scenario;
  final List<CockpitMockRuleState> http;

  bool get isActive => scenario != null;

  /// Encodes this CockpitMockState as a JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    if (scenario != null) 'scenario': scenario,
    'http': http.map((rule) => rule.toJson()).toList(growable: false),
  };

  /// Decodes a CockpitMockState from a JSON object.
  factory CockpitMockState.fromJson(Map<String, Object?> json) {
    final scenario = json['scenario'];
    final http = json['http'];
    return CockpitMockState(
      scenario: scenario == null
          ? null
          : CockpitFoundationValueReader.string(scenario, r'$.scenario'),
      http: http == null
          ? const <CockpitMockRuleState>[]
          : CockpitFoundationValueReader.list(http, r'$.http')
                .map(
                  (rule) => CockpitMockRuleState.fromJson(
                    CockpitFoundationValueReader.object(rule, r'$.http'),
                  ),
                )
                .toList(growable: false),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitMockState &&
            other.scenario == scenario &&
            const ListEquality<CockpitMockRuleState>().equals(other.http, http);
  }

  @override
  int get hashCode => Object.hash(
    scenario,
    const ListEquality<CockpitMockRuleState>().hash(http),
  );
}

/// What applying or clearing a mock scenario left in the running application.
///
/// [changed] is false only when a clear found no active scenario.
final class CockpitMockResult {
  /// Creates a CockpitMockResult.
  const CockpitMockResult({required this.changed, required this.state});

  final bool changed;
  final CockpitMockState state;

  /// Encodes this CockpitMockResult as a JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'changed': changed,
    ...state.toJson(),
  };

  /// Decodes a CockpitMockResult from a JSON object.
  factory CockpitMockResult.fromJson(Map<String, Object?> json) {
    CockpitFoundationValueReader.keys(
      json,
      const <String>{'changed', 'scenario', 'http'},
      r'$',
      required: const <String>{'changed', 'http'},
    );
    return CockpitMockResult(
      changed: CockpitFoundationValueReader.boolean(
        json['changed'],
        r'$.changed',
      ),
      state: CockpitMockState.fromJson(json),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitMockResult &&
            other.changed == changed &&
            other.state == state;
  }

  @override
  int get hashCode => Object.hash(changed, state);
}

/// How often one rule of the active mock scenario has answered so far.
final class CockpitMockRuleState {
  /// Creates a CockpitMockRuleState.
  const CockpitMockRuleState({required this.id, required this.hits});

  final String id;
  final int hits;

  /// Encodes this CockpitMockRuleState as a JSON object.
  Map<String, Object?> toJson() => <String, Object?>{'id': id, 'hits': hits};

  /// Decodes a CockpitMockRuleState from a JSON object.
  factory CockpitMockRuleState.fromJson(Map<String, Object?> json) {
    return CockpitMockRuleState(
      id: CockpitFoundationValueReader.string(json['id'], r'$.id'),
      hits: CockpitFoundationValueReader.integer(
        json['hits'],
        r'$.hits',
        min: 0,
      ),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitMockRuleState && other.id == id && other.hits == hits;
  }

  @override
  int get hashCode => Object.hash(id, hits);
}
