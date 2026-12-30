import 'dart:convert';

import '../foundation/cockpit_foundation_value_reader.dart';

/// Shared validation helpers for `cockpit.world/v1` protocol models.
final RegExp cockpitWorldPathPattern = RegExp(
  r'^/(?:\*\*?|[^*\s?\\#\x00-\x1f\x7f])*$',
);
final RegExp cockpitWorldControlCharPattern = RegExp(
  r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f\r\n]',
);
final RegExp cockpitWorldHeaderNamePattern = RegExp(
  r"^[!#$%&'*+.^_`|~0-9A-Za-z-]+$",
);
final RegExp cockpitWorldMethodPattern = RegExp(
  r"^[A-Za-z!#$%&'*+.^_`|~-]{1,32}$",
);
final RegExp cockpitWorldJsonPathPattern = RegExp(
  r'^\$(?:\.[A-Za-z_][A-Za-z0-9_-]*|\[(?:0|[1-9][0-9]*)\])+$',
);
final RegExp cockpitWorldStrictUtcIsoPattern = RegExp(
  r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,9})?Z$',
);
final RegExp cockpitWorldLocalePattern = RegExp(
  r'^[A-Za-z]{2,3}(?:[_-][A-Za-z]{4})?(?:[_-](?:[A-Za-z]{2}|[0-9]{3}))?$',
);
final RegExp cockpitWorldNamePattern = RegExp(r'^[^\s\x00-\x1f\x7f]{1,64}$');

final RegExp _hostnamePattern = RegExp(
  r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*$',
);
final RegExp _allNumericIpv4Like = RegExp(r'^[0-9]+(?:\.[0-9]+){3}$');
final RegExp _portPattern = RegExp(
  r'^(?:[1-9][0-9]{0,3}|[1-5][0-9]{4}|6[0-4][0-9]{3}|65[0-4][0-9]{2}|655[0-2][0-9]|6553[0-5])$',
);
final RegExp _nonWhitespaceNoControlPattern = RegExp(r'^[^\s\x00-\x1f\x7f]+$');

String validateWorldPath(Object? value, String path) {
  final result = CockpitFoundationValueReader.string(
    value,
    path,
    maximum: 2048,
  );
  if (!cockpitWorldPathPattern.hasMatch(result) || result.contains('***')) {
    throw FormatException(
      'Expected an absolute path pattern at $path: start with "/", move the '
      'query into "query", and use at most "**" as a wildcard.',
    );
  }
  return result;
}

({String host, int? port}) validateWorldHostAndPort(
  String? rawHost,
  int? explicitPort,
  String path,
) {
  if (explicitPort != null && (explicitPort < 1 || explicitPort > 65535)) {
    throw FormatException('Port must be between 1 and 65535 at $path.');
  }
  if (rawHost == null) {
    if (explicitPort != null) {
      throw FormatException('Port requires host to be set at $path.');
    }
    return (host: '', port: null);
  }
  if (rawHost.isEmpty || rawHost.length > 255) {
    throw FormatException('Invalid host "$rawHost" at $path.');
  }
  final lower = rawHost.toLowerCase();
  String hostPart;
  int? parsedPort;

  if (lower.startsWith('[')) {
    final closeIndex = lower.indexOf(']');
    if (closeIndex <= 1) {
      throw FormatException('Invalid IPv6 host "$rawHost" at $path.');
    }
    final literal = lower.substring(1, closeIndex);
    try {
      Uri.parseIPv6Address(literal);
    } on FormatException {
      throw FormatException('Invalid IPv6 host "$rawHost" at $path.');
    }
    hostPart = '[$literal]';
    final remainder = lower.substring(closeIndex + 1);
    if (remainder.isNotEmpty) {
      if (!remainder.startsWith(':')) {
        throw FormatException('Invalid host "$rawHost" at $path.');
      }
      parsedPort = _parsePort(remainder.substring(1), rawHost, path);
    }
  } else {
    final colonIndex = lower.indexOf(':');
    if (colonIndex >= 0) {
      if (lower.indexOf(':', colonIndex + 1) >= 0) {
        throw FormatException(
          'IPv6 host "$rawHost" must be enclosed in brackets at $path.',
        );
      }
      hostPart = lower.substring(0, colonIndex);
      parsedPort = _parsePort(lower.substring(colonIndex + 1), rawHost, path);
    } else {
      hostPart = lower;
    }
    if (!_hostnamePattern.hasMatch(hostPart) || hostPart.length > 253) {
      throw FormatException('Invalid host "$rawHost" at $path.');
    }
    if (_allNumericIpv4Like.hasMatch(hostPart)) {
      for (final octet in hostPart.split('.')) {
        if (octet.length > 1 && octet.startsWith('0')) {
          throw FormatException('Invalid IPv4 host "$rawHost" at $path.');
        }
        final value = int.parse(octet);
        if (value > 255) {
          throw FormatException('Invalid IPv4 host "$rawHost" at $path.');
        }
      }
    }
  }

  if (parsedPort != null &&
      explicitPort != null &&
      parsedPort != explicitPort) {
    throw FormatException(
      'Conflicting port in host "$rawHost" and port $explicitPort at $path.',
    );
  }
  return (host: hostPart, port: explicitPort ?? parsedPort);
}

int _parsePort(String rawPort, String rawHost, String path) {
  if (!_portPattern.hasMatch(rawPort)) {
    throw FormatException('Invalid port in host "$rawHost" at $path.');
  }
  return int.parse(rawPort);
}

String validateWorldTokenNoControl(
  Object? value,
  String path, {
  int maximum = 256,
}) {
  final result = CockpitFoundationValueReader.string(
    value,
    path,
    maximum: maximum,
  );
  if (!_nonWhitespaceNoControlPattern.hasMatch(result)) {
    throw FormatException(
      'Value must not contain whitespace or control characters at $path.',
    );
  }
  return result;
}

void rejectControlChars(String value, String path) {
  if (cockpitWorldControlCharPattern.hasMatch(value)) {
    throw FormatException(
      'Value must not contain control characters at $path.',
    );
  }
}

void rejectExplicitKeys(
  Map<String, Object?> json,
  Iterable<String> forbidden,
  String path,
  String reason,
) {
  for (final key in forbidden) {
    if (json.containsKey(key)) {
      throw FormatException('$reason (unexpected "$key") at $path.');
    }
  }
}

Map<String, String> normalizeWorldStringMap(
  Map<String, String> source,
  String path, {
  bool lowercaseKeys = false,
  bool validateHeaderNames = false,
  Set<String> reservedKeys = const <String>{},
  int maxKeyLength = 256,
  int maxValueLength = 8192,
}) {
  final result = <String, String>{};
  for (final entry in source.entries) {
    final rawKey = entry.key;
    final key = lowercaseKeys ? rawKey.toLowerCase() : rawKey;
    if (validateHeaderNames) {
      if (!cockpitWorldHeaderNamePattern.hasMatch(key)) {
        throw FormatException('Invalid header name "$rawKey" at $path.');
      }
      if (reservedKeys.contains(key)) {
        throw FormatException(
          'Header "$key" is reserved and cannot be set at $path.',
        );
      }
    } else if (rawKey.trim().isEmpty || rawKey.length > maxKeyLength) {
      throw FormatException('Invalid map key "$rawKey" at $path.');
    }
    if (result.containsKey(key)) {
      throw FormatException(
        'Duplicate key "$rawKey" (case-insensitive collision) at $path.',
      );
    }
    final value = entry.value;
    if (value.length > maxValueLength) {
      throw FormatException(
        'Value exceeds $maxValueLength characters at $path.$rawKey.',
      );
    }
    if (validateHeaderNames) {
      rejectControlChars(value, '$path.$rawKey');
    }
    result[key] = value;
  }
  return Map<String, String>.unmodifiable(result);
}

Map<String, List<String>> normalizeWorldHeaders(
  Map<String, List<String>> source,
  String path, {
  Set<String> reservedKeys = const <String>{},
}) {
  final result = <String, List<String>>{};
  for (final entry in source.entries) {
    final rawKey = entry.key;
    final name = rawKey.toLowerCase();
    if (!cockpitWorldHeaderNamePattern.hasMatch(name)) {
      throw FormatException('Invalid header name "$rawKey" at $path.');
    }
    if (reservedKeys.contains(name)) {
      throw FormatException(
        'Header "$name" is reserved and cannot be set at $path.',
      );
    }
    if (result.containsKey(name)) {
      throw FormatException(
        'Duplicate header "$rawKey" (case-insensitive collision) at $path.',
      );
    }
    final values = entry.value;
    if (values.isEmpty) {
      throw FormatException(
        'Header "$rawKey" must contain at least one value at $path.',
      );
    }
    final normalized = <String>[];
    for (var i = 0; i < values.length; i += 1) {
      final headerValue = values[i];
      if (headerValue.length > 8192) {
        throw FormatException(
          'Header value exceeds 8192 characters at $path.$rawKey[$i].',
        );
      }
      rejectControlChars(headerValue, '$path.$rawKey[$i]');
      normalized.add(headerValue);
    }
    result[name] = List<String>.unmodifiable(normalized);
  }
  return Map<String, List<String>>.unmodifiable(result);
}

Map<String, List<String>> readWorldHeadersJson(
  Object? value,
  String path, {
  Set<String> reservedKeys = const <String>{},
}) {
  final raw = CockpitFoundationValueReader.object(value, path);
  final seen = <String>{};
  final parsed = <String, List<String>>{};
  for (final entry in raw.entries) {
    final name = entry.key.toLowerCase();
    if (!seen.add(name)) {
      throw FormatException(
        'Duplicate header "${entry.key}" (case-insensitive collision) at $path.',
      );
    }
    final rawValue = entry.value;
    if (rawValue is String) {
      parsed[entry.key] = <String>[rawValue];
    } else if (rawValue is List<Object?>) {
      final values = <String>[];
      for (var i = 0; i < rawValue.length; i += 1) {
        values.add(
          CockpitFoundationValueReader.boundedString(
            rawValue[i],
            '$path.${entry.key}[$i]',
            maximum: 8192,
          ),
        );
      }
      parsed[entry.key] = values;
    } else {
      throw FormatException(
        'Header "${entry.key}" must be a string or list of strings at $path.',
      );
    }
  }
  return normalizeWorldHeaders(parsed, path, reservedKeys: reservedKeys);
}

Map<String, String> readWorldStringMapJson(
  Object? value,
  String path, {
  bool lowercaseKeys = false,
  bool validateHeaderNames = false,
  Set<String> reservedKeys = const <String>{},
  int maxKeyLength = 256,
  int maxValueLength = 4096,
}) {
  final raw = CockpitFoundationValueReader.object(value, path);
  final seen = <String>{};
  final parsed = <String, String>{};
  for (final entry in raw.entries) {
    final canonicalKey = lowercaseKeys ? entry.key.toLowerCase() : entry.key;
    if (!seen.add(canonicalKey)) {
      throw FormatException(
        'Duplicate key "${entry.key}" (case-insensitive collision) at $path.',
      );
    }
    parsed[entry.key] = CockpitFoundationValueReader.boundedString(
      entry.value,
      '$path.${entry.key}',
      maximum: maxValueLength,
    );
  }
  return normalizeWorldStringMap(
    parsed,
    path,
    lowercaseKeys: lowercaseKeys,
    validateHeaderNames: validateHeaderNames,
    reservedKeys: reservedKeys,
    maxKeyLength: maxKeyLength,
    maxValueLength: maxValueLength,
  );
}

DateTime parseStrictWorldUtcDateTime(Object? value, String path) {
  final source = CockpitFoundationValueReader.string(value, path, maximum: 64);
  if (!cockpitWorldStrictUtcIsoPattern.hasMatch(source)) {
    throw FormatException(
      'Expected a strict UTC ISO-8601 timestamp (YYYY-MM-DDTHH:MM:SSZ) at $path.',
    );
  }
  final parsed = DateTime.tryParse(source);
  if (parsed == null || !parsed.isUtc) {
    throw FormatException('Expected a strict UTC ISO-8601 timestamp at $path.');
  }
  // Reject calendar rollovers like 2026-02-30T00:00:00Z that DateTime.tryParse accepts.
  final year = int.parse(source.substring(0, 4));
  final month = int.parse(source.substring(5, 7));
  final day = int.parse(source.substring(8, 10));
  final hour = int.parse(source.substring(11, 13));
  final minute = int.parse(source.substring(14, 16));
  final second = int.parse(source.substring(17, 19));
  if (parsed.year != year ||
      parsed.month != month ||
      parsed.day != day ||
      parsed.hour != hour ||
      parsed.minute != minute ||
      parsed.second != second) {
    throw FormatException('Invalid UTC calendar timestamp "$source" at $path.');
  }
  return parsed;
}

void validateUtf8Length(String value, int maximumBytes, String path) {
  if (utf8.encode(value).length > maximumBytes) {
    throw FormatException('Value exceeds $maximumBytes UTF-8 bytes at $path.');
  }
}

void validateDelayMs(int value, int maximumMs, String path) {
  if (value < 0 || value > maximumMs) {
    throw FormatException('delayMs must be between 0 and $maximumMs at $path.');
  }
}

T parseWorldEnum<T extends Enum>(Object? value, List<T> values, String path) {
  final name = CockpitFoundationValueReader.string(value, path, maximum: 64);
  for (final candidate in values) {
    if (candidate.name == name) {
      return candidate;
    }
  }
  throw FormatException(
    'Unsupported value "$name" at $path. Expected one of '
    '${values.map((v) => v.name).join(', ')}.',
  );
}
