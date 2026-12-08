import 'dart:convert';

import 'package:collection/collection.dart';

import '../foundation/cockpit_foundation_value_reader.dart';
import 'cockpit_mock_http_rule.dart';
import 'cockpit_mock_limits.dart';

/// A named set of mock rules, grouped by transport.
///
/// A scenario document is the same JSON for every entry point: the `mock.apply`
/// operation, a file under `cockpit/mocks/`, and a `mock` case step.
///
/// Rules are grouped by transport and only `http` exists today. Any other
/// group is rejected, so a document never installs mocks silently.
final class CockpitMockScenario {
  /// Creates a CockpitMockScenario.
  const CockpitMockScenario({
    required this.name,
    this.http = const <CockpitMockHttpRule>[],
  });

  static final RegExp _namePattern = RegExp(r'^[^\s\x00-\x1f\x7f]{1,64}$');

  final String name;
  final List<CockpitMockHttpRule> http;

  /// Encodes this CockpitMockScenario as a compact JSON document.
  String toJsonText() => jsonEncode(toJson());

  /// The size of [toJsonText] in UTF-8 bytes.
  int get encodedByteLength => utf8.encode(toJsonText()).length;

  /// Encodes this CockpitMockScenario as a JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'scenario': name,
    if (http.isNotEmpty)
      'http': http.map((rule) => rule.toJson()).toList(growable: false),
  };

  /// Decodes a CockpitMockScenario from a JSON object.
  factory CockpitMockScenario.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    CockpitFoundationValueReader.keys(
      json,
      const <String>{'scenario', 'http'},
      path,
      required: const <String>{'scenario'},
    );
    final name = CockpitFoundationValueReader.string(
      json['scenario'],
      '$path.scenario',
      maximum: 64,
    );
    if (!_namePattern.hasMatch(name)) {
      throw FormatException(
        'Invalid scenario name "$name" at $path.scenario: use 1-64 characters '
        'without whitespace or control characters.',
      );
    }

    final http = <CockpitMockHttpRule>[];
    final httpJson = json['http'];
    if (httpJson != null) {
      final raw = CockpitFoundationValueReader.list(httpJson, '$path.http');
      if (raw.length > cockpitMockRuleMaximumCount) {
        throw FormatException(
          'A mock scenario declares at most $cockpitMockRuleMaximumCount rules '
          'at $path.http.',
        );
      }
      final seen = <String>{};
      for (var index = 0; index < raw.length; index += 1) {
        final rulePath = '$path.http[$index]';
        final rule = CockpitMockHttpRule.fromJson(
          CockpitFoundationValueReader.object(raw[index], rulePath),
          path: rulePath,
        );
        if (!seen.add(rule.id)) {
          throw FormatException(
            'Duplicate mock rule id "${rule.id}" at $rulePath.',
          );
        }
        http.add(rule);
      }
    }

    final scenario = CockpitMockScenario(
      name: name,
      http: List<CockpitMockHttpRule>.unmodifiable(http),
    );
    if (scenario.encodedByteLength > cockpitMockScenarioMaximumBytes) {
      throw FormatException(
        'Mock scenario exceeds $cockpitMockScenarioMaximumBytes bytes at $path.',
      );
    }
    return scenario;
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitMockScenario &&
            other.name == name &&
            const ListEquality<CockpitMockHttpRule>().equals(other.http, http);
  }

  @override
  int get hashCode =>
      Object.hash(name, const ListEquality<CockpitMockHttpRule>().hash(http));
}
