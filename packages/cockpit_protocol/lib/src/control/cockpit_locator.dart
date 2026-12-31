import 'package:collection/collection.dart';

import '../foundation/cockpit_enum.dart';
import '../foundation/cockpit_json_read.dart';

enum CockpitLocatorKind {
  ref,
  cockpitId,
  semanticId,
  key,
  text,
  tooltip,
  type,
  route,
  registrationId,
  path,
  nativeId,
  testId,
  role,
  coordinate,
  visual;

  static CockpitLocatorKind fromJson(
    Object? json, {
    String path = r'$.locator.kind',
  }) => cockpitEnumFromJson(json, values, path);
}

typedef CockpitLocatorSignal = ({CockpitLocatorKind kind, String value});

enum CockpitTextMatchMode {
  exact,
  contains,
  fuzzy,
  regex;

  static CockpitTextMatchMode fromJson(Object? json) {
    if (json is String) {
      for (final mode in values) {
        if (mode.name == json) return mode;
      }
    }
    throw const FormatException(
      'Text match mode must be exact, contains, fuzzy, or regex.',
    );
  }
}

const double cockpitFuzzyTextMatchThreshold = 0.72;

// Text matching normalizes both sides on every comparison, and probes run it
// per element, so the pattern is compiled once at module level.
final RegExp _whitespacePattern = RegExp(r'\s+');

bool cockpitTextMatches(
  String actual,
  String expected,
  CockpitTextMatchMode matchMode,
) {
  final normalizedActual = cockpitNormalizeText(actual);
  final normalizedExpected = cockpitNormalizeText(expected);
  if (normalizedActual.isEmpty || normalizedExpected.isEmpty) return false;
  return switch (matchMode) {
    CockpitTextMatchMode.exact => normalizedActual == normalizedExpected,
    CockpitTextMatchMode.contains => normalizedActual.contains(
      normalizedExpected,
    ),
    CockpitTextMatchMode.fuzzy => cockpitFuzzyTextMatches(
      normalizedActual,
      normalizedExpected,
    ),
    CockpitTextMatchMode.regex => RegExp(
      expected.trim(),
    ).hasMatch(normalizedActual),
  };
}

int cockpitTextMatchScore(
  String actual,
  String expected,
  CockpitTextMatchMode matchMode, {
  int sourceScore = 0,
}) {
  final normalizedActual = cockpitNormalizeText(actual);
  final normalizedExpected = cockpitNormalizeText(expected);
  if (!cockpitTextMatches(actual, expected, matchMode)) return 0;
  if (normalizedActual == normalizedExpected) {
    return (matchMode == CockpitTextMatchMode.fuzzy ? 1100000 : 10000) +
        sourceScore;
  }
  if (matchMode == CockpitTextMatchMode.contains) {
    return 5000 +
        sourceScore +
        (1000 - (normalizedActual.length - normalizedExpected.length))
            .clamp(0, 1000)
            .toInt();
  }
  if (matchMode == CockpitTextMatchMode.fuzzy) {
    final similarityScore =
        (cockpitFuzzyTextSimilarity(normalizedActual, normalizedExpected) *
                10000)
            .round();
    final lengthCloseness =
        (99 -
                (normalizedActual.length - normalizedExpected.length)
                    .abs()
                    .clamp(0, 99))
            .toInt();
    return similarityScore * 100 + lengthCloseness + sourceScore;
  }
  final match = RegExp(expected.trim()).firstMatch(normalizedActual)!;
  final fullMatch = match.start == 0 && match.end == normalizedActual.length;
  return (fullMatch ? 8000 : 6000) +
      sourceScore +
      (1000 - (normalizedActual.length - match.group(0)!.length))
          .clamp(0, 1000)
          .toInt();
}

String cockpitNormalizeText(String value) =>
    value.replaceAll(_whitespacePattern, ' ').trim();

bool cockpitFuzzyTextMatches(String actual, String expected) {
  final normalizedExpected = _normalizeFuzzyText(expected);
  if (normalizedExpected.isEmpty) return false;
  if (normalizedExpected.runes.length < 3) {
    return _normalizeFuzzyText(actual) == normalizedExpected;
  }
  return cockpitFuzzyTextSimilarity(actual, expected) >=
      cockpitFuzzyTextMatchThreshold;
}

double cockpitFuzzyTextSimilarity(String actual, String expected) {
  final normalizedActual = _normalizeFuzzyText(actual);
  final normalizedExpected = _normalizeFuzzyText(expected);
  if (normalizedActual == normalizedExpected) return 1;
  if (normalizedActual.isEmpty || normalizedExpected.isEmpty) return 0;

  final actualRunes = normalizedActual.runes.toList(growable: false);
  final expectedRunes = normalizedExpected.runes.toList(growable: false);
  final fullSimilarity = _fuzzyRuneSimilarity(actualRunes, expectedRunes);
  if (expectedRunes.length < 5 || actualRunes.length <= expectedRunes.length) {
    return fullSimilarity;
  }
  final substringDistance = _fuzzySubstringDistance(actualRunes, expectedRunes);
  final substringSimilarity = (1 - (substringDistance / expectedRunes.length))
      .clamp(0, 1)
      .toDouble();
  return substringSimilarity > fullSimilarity
      ? substringSimilarity
      : fullSimilarity;
}

double _fuzzyRuneSimilarity(List<int> actualRunes, List<int> expectedRunes) {
  final shorterLength = actualRunes.length < expectedRunes.length
      ? actualRunes.length
      : expectedRunes.length;
  final longerLength = actualRunes.length > expectedRunes.length
      ? actualRunes.length
      : expectedRunes.length;
  final actual = String.fromCharCodes(actualRunes);
  final expected = String.fromCharCodes(expectedRunes);
  final contains = actual.contains(expected) || expected.contains(actual);
  if (contains) {
    return 0.80 + (0.19 * shorterLength / longerLength);
  }

  final distance = _damerauLevenshteinDistance(actualRunes, expectedRunes);
  return (1 - (distance / longerLength)).clamp(0, 1).toDouble();
}

String _normalizeFuzzyText(String value) =>
    value.replaceAll(_whitespacePattern, ' ').trim().toLowerCase();

int _damerauLevenshteinDistance(List<int> left, List<int> right) {
  final rows = List<List<int>>.generate(
    left.length + 1,
    (row) => List<int>.filled(right.length + 1, 0),
    growable: false,
  );
  for (var row = 0; row <= left.length; row += 1) {
    rows[row][0] = row;
  }
  for (var column = 0; column <= right.length; column += 1) {
    rows[0][column] = column;
  }
  for (var row = 1; row <= left.length; row += 1) {
    for (var column = 1; column <= right.length; column += 1) {
      final substitutionCost = left[row - 1] == right[column - 1] ? 0 : 1;
      var distance = <int>[
        rows[row - 1][column] + 1,
        rows[row][column - 1] + 1,
        rows[row - 1][column - 1] + substitutionCost,
      ].reduce((minimum, value) => value < minimum ? value : minimum);
      if (row > 1 &&
          column > 1 &&
          left[row - 1] == right[column - 2] &&
          left[row - 2] == right[column - 1]) {
        final transposed = rows[row - 2][column - 2] + 1;
        if (transposed < distance) distance = transposed;
      }
      rows[row][column] = distance;
    }
  }
  return rows[left.length][right.length];
}

int _fuzzySubstringDistance(List<int> actual, List<int> expected) {
  var previous = List<int>.filled(actual.length + 1, 0);
  var beforePrevious = previous;
  for (
    var expectedIndex = 1;
    expectedIndex <= expected.length;
    expectedIndex += 1
  ) {
    final current = List<int>.filled(actual.length + 1, 0);
    current[0] = expectedIndex;
    for (var actualIndex = 1; actualIndex <= actual.length; actualIndex += 1) {
      final substitutionCost =
          expected[expectedIndex - 1] == actual[actualIndex - 1] ? 0 : 1;
      var distance = <int>[
        previous[actualIndex] + 1,
        current[actualIndex - 1] + 1,
        previous[actualIndex - 1] + substitutionCost,
      ].reduce((minimum, value) => value < minimum ? value : minimum);
      if (expectedIndex > 1 &&
          actualIndex > 1 &&
          expected[expectedIndex - 1] == actual[actualIndex - 2] &&
          expected[expectedIndex - 2] == actual[actualIndex - 1]) {
        final transposed = beforePrevious[actualIndex - 2] + 1;
        if (transposed < distance) distance = transposed;
      }
      current[actualIndex] = distance;
    }
    beforePrevious = previous;
    previous = current;
  }
  return previous.reduce((minimum, value) => value < minimum ? value : minimum);
}

final class CockpitLocator {
  /// Creates a CockpitLocator.
  const CockpitLocator({
    this.ref,
    this.cockpitId,
    this.semanticId,
    this.key,
    this.text,
    this.tooltip,
    this.type,
    this.role,
    this.route,
    this.registrationId,
    this.path,
    this.matchMode = CockpitTextMatchMode.exact,
    this.index,
    this.ancestor,
    this.fallbacks = const [],
  });

  final String? ref;
  final String? cockpitId;
  final String? semanticId;
  final String? key;
  final String? text;
  final String? tooltip;
  final String? type;
  final String? role;
  final String? route;
  final String? registrationId;
  final String? path;
  final CockpitTextMatchMode matchMode;
  final int? index;
  final CockpitLocator? ancestor;
  final List<CockpitLocator> fallbacks;

  static const ListEquality<CockpitLocator> _fallbackListEquality =
      ListEquality<CockpitLocator>();

  CockpitLocatorKind get kind {
    final primary = primarySignal;
    if (primary != null) {
      return primary.kind;
    }
    throw StateError('CockpitLocator does not define a primary signal.');
  }

  String get value {
    final primary = primarySignal;
    if (primary != null) {
      return primary.value;
    }
    throw StateError('CockpitLocator does not define a primary signal.');
  }

  CockpitLocatorSignal? get primarySignal {
    for (final signal in signals) {
      return signal;
    }
    return null;
  }

  bool get hasSignals => signals.isNotEmpty || ancestor != null;

  Iterable<CockpitLocatorSignal> get signals sync* {
    final emittedKinds = <CockpitLocatorKind>{};
    Iterable<CockpitLocatorSignal> emit(
      CockpitLocatorKind kind,
      String? candidate,
    ) sync* {
      final normalized = _normalizeSignal(candidate);
      if (normalized == null || !emittedKinds.add(kind)) {
        return;
      }
      yield (kind: kind, value: normalized);
    }

    yield* emit(CockpitLocatorKind.ref, ref);
    yield* emit(CockpitLocatorKind.cockpitId, cockpitId);
    yield* emit(CockpitLocatorKind.semanticId, semanticId);
    yield* emit(CockpitLocatorKind.key, key);
    yield* emit(CockpitLocatorKind.text, text);
    yield* emit(CockpitLocatorKind.tooltip, tooltip);
    yield* emit(CockpitLocatorKind.type, type);
    yield* emit(CockpitLocatorKind.role, role);
    yield* emit(CockpitLocatorKind.route, route);
    yield* emit(CockpitLocatorKind.registrationId, registrationId);
    yield* emit(CockpitLocatorKind.path, path);
  }

  Map<String, String> get signalMap {
    final map = <String, String>{};
    for (final signal in signals) {
      map[signal.kind.name] = signal.value;
    }
    return Map<String, String>.unmodifiable(map);
  }

  /// Encodes this CockpitLocator as a JSON object.
  Map<String, Object?> toJson() {
    final signals = signalMap;
    return <String, Object?>{
      'ref': ?signals[CockpitLocatorKind.ref.name],
      'cockpitId': ?signals[CockpitLocatorKind.cockpitId.name],
      'semanticId': ?signals[CockpitLocatorKind.semanticId.name],
      'key': ?signals[CockpitLocatorKind.key.name],
      'text': ?signals[CockpitLocatorKind.text.name],
      'tooltip': ?signals[CockpitLocatorKind.tooltip.name],
      'type': ?signals[CockpitLocatorKind.type.name],
      'role': ?signals[CockpitLocatorKind.role.name],
      'route': ?signals[CockpitLocatorKind.route.name],
      'registrationId': ?signals[CockpitLocatorKind.registrationId.name],
      'path': ?signals[CockpitLocatorKind.path.name],
      if (matchMode != CockpitTextMatchMode.exact) 'matchMode': matchMode.name,
      if (index != null) 'index': index,
      if (ancestor != null) 'ancestor': ancestor!.toJson(),
      'fallbacks': fallbacks.map((fallback) => fallback.toJson()).toList(),
    };
  }

  /// Decodes a CockpitLocator from a JSON object.
  factory CockpitLocator.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    if (json.containsKey('kind') || json.containsKey('value')) {
      throw const FormatException(
        'CockpitLocator JSON no longer supports legacy kind/value fields.',
      );
    }
    final rawFallbacks = json['fallbacks'] == null
        ? const <Object?>[]
        : cockpitReadList(json['fallbacks'], '$path.fallbacks');
    final fallbacks = <CockpitLocator>[
      for (var index = 0; index < rawFallbacks.length; index += 1)
        CockpitLocator.fromJson(
          cockpitReadObject(rawFallbacks[index], '$path.fallbacks[$index]'),
          path: '$path.fallbacks[$index]',
        ),
    ];
    final ancestorJson = cockpitReadOptionalObject(
      json['ancestor'],
      '$path.ancestor',
    );
    final matchMode = json['matchMode'] == null
        ? CockpitTextMatchMode.exact
        : CockpitTextMatchMode.fromJson(json['matchMode']);
    final text = cockpitReadOptionalString(json['text'], '$path.text');
    final semanticId = cockpitReadOptionalString(
      json['semanticId'],
      '$path.semanticId',
    );
    final tooltip = cockpitReadOptionalString(json['tooltip'], '$path.tooltip');
    final rawIndex = json['index'];
    int? index;
    if (rawIndex != null) {
      if (rawIndex is! num || !rawIndex.isFinite || rawIndex % 1 != 0) {
        throw const FormatException('Locator index must be an integer.');
      }
      index = rawIndex.toInt();
      if (index < 0 || index > 10000) {
        throw const FormatException(
          'Locator index must be between 0 and 10000.',
        );
      }
    }
    if (matchMode != CockpitTextMatchMode.exact &&
        text == null &&
        semanticId == null &&
        tooltip == null) {
      throw const FormatException(
        'Locator matchMode requires a semanticId, text, or tooltip signal.',
      );
    }
    if (matchMode == CockpitTextMatchMode.regex) {
      for (final pattern in <String?>[semanticId, text, tooltip]) {
        if (pattern != null) RegExp(pattern);
      }
    }

    return CockpitLocator(
      ref: cockpitReadOptionalString(json['ref'], '$path.ref'),
      cockpitId: cockpitReadOptionalString(
        json['cockpitId'],
        '$path.cockpitId',
      ),
      semanticId: semanticId,
      key: cockpitReadOptionalString(json['key'], '$path.key'),
      text: text,
      tooltip: tooltip,
      type: cockpitReadOptionalString(json['type'], '$path.type'),
      role: cockpitReadOptionalString(json['role'], '$path.role'),
      route: cockpitReadOptionalString(json['route'], '$path.route'),
      registrationId: cockpitReadOptionalString(
        json['registrationId'],
        '$path.registrationId',
      ),
      path: cockpitReadOptionalString(json['path'], '$path.path'),
      matchMode: matchMode,
      index: index,
      ancestor: ancestorJson == null
          ? null
          : CockpitLocator.fromJson(ancestorJson, path: '$path.ancestor'),
      fallbacks: fallbacks,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitLocator &&
            const MapEquality<String, String>().equals(
              other.signalMap,
              signalMap,
            ) &&
            other.matchMode == matchMode &&
            other.index == index &&
            other.ancestor == ancestor &&
            _fallbackListEquality.equals(other.fallbacks, fallbacks);
  }

  @override
  int get hashCode => Object.hash(
    const MapEquality<String, String>().hash(signalMap),
    matchMode,
    index,
    ancestor,
    _fallbackListEquality.hash(fallbacks),
  );

  static String? _normalizeSignal(String? value) {
    if (value == null) {
      return null;
    }
    final normalized = value.trim();
    return normalized.isEmpty ? null : normalized;
  }
}
