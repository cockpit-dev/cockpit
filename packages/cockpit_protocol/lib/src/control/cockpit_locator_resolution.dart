import 'package:collection/collection.dart';

import '../foundation/cockpit_json_read.dart';
import 'cockpit_locator.dart';

final class CockpitLocatorResolution {
  /// Creates a CockpitLocatorResolution.
  const CockpitLocatorResolution({
    required this.matchedKind,
    required this.matchedValue,
    this.matchedSignals = const <String, String>{},
  });

  final CockpitLocatorKind matchedKind;
  final String matchedValue;
  final Map<String, String> matchedSignals;

  /// Encodes this CockpitLocatorResolution as a JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'matchedKind': matchedKind.name,
    'matchedValue': matchedValue,
    if (matchedSignals.isNotEmpty) 'matchedSignals': matchedSignals,
  };

  /// Decodes a CockpitLocatorResolution from a JSON object.
  factory CockpitLocatorResolution.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    final matchedSignalsJson = cockpitReadOptionalObject(
      json['matchedSignals'],
      '$path.matchedSignals',
    );
    return CockpitLocatorResolution(
      matchedKind: CockpitLocatorKind.fromJson(
        json['matchedKind'],
        path: '$path.matchedKind',
      ),
      matchedValue: cockpitReadString(
        json['matchedValue'],
        '$path.matchedValue',
      ),
      matchedSignals: matchedSignalsJson == null
          ? const <String, String>{}
          : Map<String, String>.unmodifiable(
              matchedSignalsJson.map((key, value) => MapEntry(key, '$value')),
            ),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitLocatorResolution &&
            other.matchedKind == matchedKind &&
            other.matchedValue == matchedValue &&
            const MapEquality<String, String>().equals(
              other.matchedSignals,
              matchedSignals,
            );
  }

  @override
  int get hashCode => Object.hash(
    matchedKind,
    matchedValue,
    const MapEquality<String, String>().hash(matchedSignals),
  );
}
