import 'cockpit_foundation_value_reader.dart';

Map<String, Object?> cockpitReadObject(Object? value, String path) =>
    CockpitFoundationValueReader.object(value, path);

Map<String, Object?>? cockpitReadOptionalObject(Object? value, String path) =>
    value == null ? null : cockpitReadObject(value, path);

String cockpitReadString(Object? value, String path) {
  if (value is! String) {
    throw FormatException('Expected a string at $path.');
  }
  return value;
}

String? cockpitReadOptionalString(Object? value, String path) =>
    value == null ? null : cockpitReadString(value, path);

int cockpitReadInt(Object? value, String path) {
  if (value is! int) {
    throw FormatException('Expected an integer at $path.');
  }
  return value;
}

int? cockpitReadOptionalInt(Object? value, String path) =>
    value == null ? null : cockpitReadInt(value, path);

double cockpitReadDouble(Object? value, String path) {
  if (value is! num || !value.isFinite) {
    throw FormatException('Expected a finite number at $path.');
  }
  return value.toDouble();
}

bool cockpitReadBool(Object? value, String path) {
  if (value is! bool) {
    throw FormatException('Expected a boolean at $path.');
  }
  return value;
}

bool? cockpitReadOptionalBool(Object? value, String path) =>
    value == null ? null : cockpitReadBool(value, path);

List<Object?> cockpitReadList(Object? value, String path) {
  if (value is! List<Object?>) {
    throw FormatException('Expected a list at $path.');
  }
  return value;
}

List<String> cockpitReadStringList(Object? value, String path) {
  final raw = cockpitReadList(value, path);
  return List<String>.unmodifiable(<String>[
    for (var index = 0; index < raw.length; index += 1)
      cockpitReadString(raw[index], '$path[$index]'),
  ]);
}

Map<String, String> cockpitReadStringMap(Object? value, String path) {
  final map = cockpitReadObject(value, path);
  return Map<String, String>.unmodifiable(<String, String>{
    for (final entry in map.entries)
      entry.key: cockpitReadString(entry.value, '$path.${entry.key}'),
  });
}

DateTime cockpitReadUtcDateTime(Object? value, String path) {
  final source = cockpitReadString(value, path);
  final parsed = DateTime.tryParse(source);
  if (parsed == null) {
    throw FormatException('Expected an ISO-8601 timestamp at $path.');
  }
  return parsed.toUtc();
}

DateTime? cockpitReadOptionalUtcDateTime(Object? value, String path) =>
    value == null ? null : cockpitReadUtcDateTime(value, path);

T cockpitReadJsonValueEnum<T extends Enum>(
  Object? value,
  List<T> values,
  String Function(T candidate) jsonValueOf,
  String path,
) {
  if (value is! String || value.isEmpty) {
    throw FormatException('Expected a non-empty enum value at $path.');
  }
  for (final candidate in values) {
    if (jsonValueOf(candidate) == value) return candidate;
  }
  throw FormatException(
    'Unsupported enum value "$value" at $path. Expected one of '
    '${values.map(jsonValueOf).join(', ')}.',
  );
}
