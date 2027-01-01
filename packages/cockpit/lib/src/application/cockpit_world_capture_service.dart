import 'dart:convert';
import 'dart:typed_data';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:crypto/crypto.dart';

/// One captured HTTP exchange distilled into a `cockpit.world/v1` rule.
final class CockpitCapturedHttpExchange {
  const CockpitCapturedHttpExchange({
    required this.method,
    required this.uri,
    this.requestId,
    this.statusCode,
    this.responseHeaders = const <String, String>{},
    this.responseBody,
    this.responseBodyBytes,
    this.responseBodyTruncated = false,
    this.isBinary = false,
    this.worldAnswered = false,
  });

  final String? requestId;
  final String method;
  final Uri uri;
  final int? statusCode;
  final Map<String, String> responseHeaders;
  final String? responseBody;
  final List<int>? responseBodyBytes;
  final bool responseBodyTruncated;
  final bool isBinary;
  final bool worldAnswered;
}

/// One externalized response body emitted as a `bodyFile` asset.
final class CockpitCapturedWorldAsset {
  const CockpitCapturedWorldAsset({
    required this.relativePath,
    required this.bytes,
    required this.contentType,
  });

  final String relativePath;
  final Uint8List bytes;
  final String contentType;
}

/// Reason a captured exchange was omitted from the generated world document.
final class CockpitCapturedWorldSkip {
  const CockpitCapturedWorldSkip({required this.uri, required this.reason});

  final String uri;
  final String reason;

  Map<String, Object?> toJson() => <String, Object?>{
    'uri': uri,
    'reason': reason,
  };
}

/// Output produced by [cockpitBuildCapturedWorld].
final class CockpitCapturedWorldResult {
  const CockpitCapturedWorldResult({
    required this.world,
    required this.yaml,
    required this.includedExchangeCount,
    required this.skipped,
    this.assets = const <CockpitCapturedWorldAsset>[],
  });

  final CockpitWorld world;
  final String yaml;
  final int includedExchangeCount;
  final List<CockpitCapturedWorldSkip> skipped;
  final List<CockpitCapturedWorldAsset> assets;
}

/// Builds a valid, redacted, deduplicated `cockpit.world/v1` document and YAML
/// representation from live captured HTTP exchanges.
CockpitCapturedWorldResult cockpitBuildCapturedWorld({
  required String worldName,
  required List<CockpitCapturedHttpExchange> exchanges,
  Set<String> excludedHosts = const <String>{},
  Set<int> excludedPorts = const <int>{},
  bool includeBinary = false,
  bool includeAssets = false,
  String assetsPrefix = 'assets',
  int maxInlineBodyBytes = cockpitWorldInlineBodyMaximumBytes,
  CockpitWorldUnmatchedPolicy unmatchedPolicy =
      CockpitWorldUnmatchedPolicy.passthrough,
}) {
  final boundedMaxBody = maxInlineBodyBytes.clamp(
    0,
    cockpitWorldInlineBodyMaximumBytes,
  );
  final normalizedExcluded = <_HostFilter>[
    for (final raw in excludedHosts)
      if (raw.trim().isNotEmpty) _HostFilter.parse(raw),
  ];
  final placeholders = _SecretPlaceholderMap();
  final skipped = <CockpitCapturedWorldSkip>[];
  final groups = <String, List<_PreparedExchange>>{};
  final assetsByDigest = <String, CockpitCapturedWorldAsset>{};
  var totalAssetBytes = 0;
  var includedCount = 0;

  CockpitCapturedWorldAsset? stageAsset({
    required List<int> rawBytes,
    required String? contentType,
    required String method,
    required String path,
  }) {
    final bytes = rawBytes is Uint8List
        ? rawBytes
        : Uint8List.fromList(rawBytes);
    if (bytes.length > cockpitWorldAssetMaximumBytes) {
      return null;
    }
    final digest = sha256.convert(bytes).toString();
    final existing = assetsByDigest[digest];
    if (existing != null) return existing;
    if (totalAssetBytes + bytes.length > cockpitWorldAssetsTotalMaximumBytes) {
      return null;
    }
    final ext = _assetExtension(contentType);
    final shortHash = digest.substring(0, 12);
    final slug = _assetSlug(method, path);
    final prefix = assetsPrefix
        .replaceAll('\\', '/')
        .replaceAll(RegExp(r'^/+|/+$'), '');
    final relativePath = prefix.isEmpty
        ? '$slug-$shortHash$ext'
        : '$prefix/$slug-$shortHash$ext';
    final asset = CockpitCapturedWorldAsset(
      relativePath: relativePath,
      bytes: bytes,
      contentType: contentType ?? 'application/octet-stream',
    );
    assetsByDigest[digest] = asset;
    totalAssetBytes += bytes.length;
    return asset;
  }

  for (final exchange in exchanges) {
    final uri = exchange.uri;
    final uriText = uri.toString();
    if (exchange.worldAnswered) {
      skipped.add(
        CockpitCapturedWorldSkip(uri: uriText, reason: 'worldAnswered'),
      );
      continue;
    }
    if (!uri.isScheme('http') && !uri.isScheme('https')) {
      skipped.add(
        CockpitCapturedWorldSkip(uri: uriText, reason: 'unsupportedScheme'),
      );
      continue;
    }
    if (_matchesExcludedHost(uri, normalizedExcluded)) {
      skipped.add(
        CockpitCapturedWorldSkip(uri: uriText, reason: 'excludedHost'),
      );
      continue;
    }
    if (_isLoopbackNoise(uri, excludedPorts)) {
      skipped.add(CockpitCapturedWorldSkip(uri: uriText, reason: 'noise'));
      continue;
    }
    final status = exchange.statusCode;
    if (status == null || status < 200 || status > 599) {
      skipped.add(
        CockpitCapturedWorldSkip(uri: uriText, reason: 'missingStatus'),
      );
      continue;
    }
    final isNoBody = status == 204 || status == 304;
    final headers = _sanitizeHeaders(exchange.responseHeaders);
    final contentType = headers['content-type']?.first;
    final method = exchange.method.toUpperCase();
    final path = uri.path.isEmpty ? '/' : uri.path;

    if (!isNoBody && exchange.responseBodyTruncated) {
      skipped.add(CockpitCapturedWorldSkip(uri: uriText, reason: 'truncated'));
      continue;
    }

    String? bodyText;
    String? bodyFile;
    Object? jsonPayload;
    final hasBytes = exchange.responseBodyBytes != null;
    if (!isNoBody && (exchange.responseBody != null || hasBytes)) {
      final rawBody = exchange.responseBody;
      final isBinaryContent =
          exchange.isBinary ||
          _looksBinaryContentType(contentType) ||
          (rawBody?.contains('\u0000') ?? false);
      if (isBinaryContent) {
        if (!includeBinary && !includeAssets) {
          skipped.add(CockpitCapturedWorldSkip(uri: uriText, reason: 'binary'));
          continue;
        }
        final rawBytes =
            exchange.responseBodyBytes ??
            (rawBody == null ? null : utf8.encode(rawBody));
        if (includeAssets && rawBytes != null) {
          final asset = stageAsset(
            rawBytes: rawBytes,
            contentType: contentType,
            method: method,
            path: path,
          );
          if (asset == null) {
            skipped.add(
              CockpitCapturedWorldSkip(uri: uriText, reason: 'bodyTooLarge'),
            );
            continue;
          }
          bodyFile = asset.relativePath;
        } else if (rawBody != null) {
          if (utf8.encode(rawBody).length > boundedMaxBody) {
            skipped.add(
              CockpitCapturedWorldSkip(uri: uriText, reason: 'bodyTooLarge'),
            );
            continue;
          }
          bodyText = rawBody;
        } else {
          skipped.add(
            CockpitCapturedWorldSkip(
              uri: uriText,
              reason: includeBinary ? 'assetsRequired' : 'binary',
            ),
          );
          continue;
        }
      } else {
        final effectiveText =
            rawBody ??
            utf8.decode(exchange.responseBodyBytes!, allowMalformed: true);
        final parsedJson = _tryDecodeJson(effectiveText, contentType);
        if (parsedJson != null) {
          final redacted = _redactJsonValue(parsedJson, placeholders);
          final encoded = jsonEncode(redacted);
          final encodedBytes = utf8.encode(encoded);
          if (encodedBytes.length > boundedMaxBody) {
            if (includeAssets) {
              final asset = stageAsset(
                rawBytes: encodedBytes,
                contentType: contentType ?? 'application/json; charset=utf-8',
                method: method,
                path: path,
              );
              if (asset == null) {
                skipped.add(
                  CockpitCapturedWorldSkip(
                    uri: uriText,
                    reason: 'bodyTooLarge',
                  ),
                );
                continue;
              }
              bodyFile = asset.relativePath;
            } else {
              skipped.add(
                CockpitCapturedWorldSkip(uri: uriText, reason: 'bodyTooLarge'),
              );
              continue;
            }
          } else {
            jsonPayload = redacted;
          }
        } else {
          final rawBytes = utf8.encode(effectiveText);
          if (rawBytes.length > boundedMaxBody) {
            if (includeAssets) {
              final asset = stageAsset(
                rawBytes: rawBytes,
                contentType: contentType ?? 'text/plain; charset=utf-8',
                method: method,
                path: path,
              );
              if (asset == null) {
                skipped.add(
                  CockpitCapturedWorldSkip(
                    uri: uriText,
                    reason: 'bodyTooLarge',
                  ),
                );
                continue;
              }
              bodyFile = asset.relativePath;
            } else {
              skipped.add(
                CockpitCapturedWorldSkip(uri: uriText, reason: 'bodyTooLarge'),
              );
              continue;
            }
          } else {
            bodyText = effectiveText;
          }
        }
      }
    }

    final normalizedHost = _normalizeHostForRule(uri);
    final port = _nonDefaultPort(uri, normalizedHost: normalizedHost);
    final extractedQuery = _extractQuery(uri, placeholders);
    final query = extractedQuery.ruleQuery;

    // Omit content-type when it equals the rule's implicit default.
    final implicitContentType = jsonPayload != null
        ? 'application/json; charset=utf-8'
        : bodyText != null
        ? 'text/plain; charset=utf-8'
        : null;
    if (implicitContentType != null &&
        headers['content-type']?.length == 1 &&
        headers['content-type']!.single.toLowerCase() == implicitContentType) {
      headers.remove('content-type');
    }

    final canonicalResponse = bodyFile != null
        ? '$status|file|$bodyFile'
        : jsonPayload != null
        ? '$status|json|${jsonEncode(jsonPayload)}'
        : '$status|text|${bodyText ?? ''}';
    final groupKey = _groupKey(
      method,
      normalizedHost,
      port,
      path,
      extractedQuery.groupQuery,
    );
    groups
        .putIfAbsent(groupKey, () => <_PreparedExchange>[])
        .add(
          _PreparedExchange(
            method: method,
            host: normalizedHost,
            port: port,
            path: path,
            query: query,
            status: status,
            headers: headers,
            body: bodyText,
            bodyFile: bodyFile,
            json: jsonPayload,
            responseSignature: canonicalResponse,
            uriText: uriText,
          ),
        );
    includedCount += 1;
  }

  final rules = <CockpitWorldHttpRule>[];
  final usedIds = <String>{};
  var currentSize = CockpitWorld(
    world: worldName,
    unmatchedPolicy: unmatchedPolicy,
  ).encodedByteLength;

  for (final group in groups.values) {
    final firstSignature = group.first.responseSignature;
    final allIdentical = group.every(
      (item) => item.responseSignature == firstSignature,
    );
    final List<_PreparedExchange> sequence;
    if (allIdentical) {
      sequence = <_PreparedExchange>[group.first];
    } else {
      sequence = <_PreparedExchange>[];
      for (final item in group) {
        if (sequence.isEmpty ||
            sequence.last.responseSignature != item.responseSignature) {
          sequence.add(item);
        }
      }
    }

    for (var i = 0; i < sequence.length; i += 1) {
      final item = sequence[i];
      if (rules.length >= cockpitWorldRuleMaximumCount) {
        skipped.add(
          CockpitCapturedWorldSkip(uri: item.uriText, reason: 'ruleLimit'),
        );
        continue;
      }
      final isTerminal = i == sequence.length - 1;
      final ruleTimes = allIdentical || isTerminal ? null : 1;
      final id = _uniqueRuleId(item.method, item.path, usedIds);
      final rule = CockpitWorldHttpRule(
        id: id,
        method: item.method,
        host: item.host,
        port: item.port,
        path: item.path,
        query: item.query,
        status: item.status,
        headers: item.headers,
        body: item.body,
        bodyFile: item.bodyFile,
        json: item.json,
        times: ruleTimes,
      );
      final ruleSize = utf8.encode(jsonEncode(rule.toJson())).length + 2;
      if (currentSize + ruleSize > cockpitWorldMaximumBytes) {
        skipped.add(
          CockpitCapturedWorldSkip(uri: item.uriText, reason: 'worldSizeLimit'),
        );
        continue;
      }
      rules.add(rule);
      currentSize += ruleSize;
    }
  }

  final world = CockpitWorld(
    world: worldName,
    unmatchedPolicy: unmatchedPolicy,
    http: rules,
  );
  return CockpitCapturedWorldResult(
    world: world,
    yaml: encodeCockpitWorldYaml(world),
    includedExchangeCount: includedCount,
    skipped: List<CockpitCapturedWorldSkip>.unmodifiable(skipped),
    assets: List<CockpitCapturedWorldAsset>.unmodifiable(assetsByDigest.values),
  );
}

/// Encodes [world] as clean, deterministic YAML that round-trips losslessly
/// through `cockpitDecodeWorld`.
String encodeCockpitWorldYaml(CockpitWorld world) {
  final buffer = StringBuffer();
  _writeYamlNode(buffer, world.toJson(), 0);
  if (!buffer.toString().endsWith('\n')) {
    buffer.writeln();
  }
  return buffer.toString();
}

const Set<String> _strippedHeaders = <String>{
  'authorization',
  'proxy-authorization',
  'cookie',
  'cookie2',
  'set-cookie',
  'x-api-key',
  'x-cockpit-token',
  'www-authenticate',
  'proxy-authenticate',
  'content-encoding',
  ...CockpitWorldHttpRule.reservedHeaders,
};

final RegExp _headerNamePattern = RegExp(r"^[!#$%&'*+.^_`|~0-9A-Za-z-]+$");
final RegExp _controlCharPattern = RegExp(
  r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f\r\n]',
);

Map<String, List<String>> _sanitizeHeaders(Map<String, String> source) {
  final sanitized = <String, List<String>>{};
  for (final entry in source.entries) {
    final name = entry.key.toLowerCase();
    if (_strippedHeaders.contains(name) || !_headerNamePattern.hasMatch(name)) {
      continue;
    }
    final value = entry.value;
    if (value.isEmpty ||
        value.length > 8192 ||
        _controlCharPattern.hasMatch(value)) {
      continue;
    }
    sanitized[name] = <String>[value];
  }
  return sanitized;
}

const Set<String> _sensitiveExactKeys = <String>{
  'token',
  'accesstoken',
  'refreshtoken',
  'idtoken',
  'authtoken',
  'bearertoken',
  'csrftoken',
  'xsrftoken',
  'sessionid',
  'sessiontoken',
  'authorization',
  'cookie',
  'setcookie',
  'pin',
  'otp',
  'cvv',
};

const List<String> _passwordKeyFragments = <String>[
  'password',
  'passwd',
  'pwd',
];
const List<String> _secretKeyFragments = <String>['privatekey', 'secret'];
const List<String> _apiKeyFragments = <String>[
  'apikey',
  'accesskey',
  'signature',
];

final class _SecretPlaceholderMap {
  final Map<String, String> _assigned = <String, String>{};
  final Map<String, int> _counters = <String, int>{};

  String placeholderFor(String prefix, String normalizedKey, String rawValue) {
    final cacheKey = rawValue == CockpitNetworkRedactor.masked
        ? '$prefix:masked:$normalizedKey'
        : '$prefix:value:$rawValue';
    final existing = _assigned[cacheKey];
    if (existing != null) {
      return existing;
    }
    final count = (_counters[prefix] ?? 0) + 1;
    _counters[prefix] = count;
    final generated = '$prefix-$count';
    _assigned[cacheKey] = generated;
    return generated;
  }
}

Object? _redactJsonValue(Object? value, _SecretPlaceholderMap placeholders) {
  if (value is Map<Object?, Object?>) {
    final out = <String, Object?>{};
    for (final entry in value.entries) {
      final key = entry.key;
      if (key is! String) {
        continue;
      }
      final child = entry.value;
      final prefix = _sensitivePlaceholderPrefix(key);
      if (prefix != null &&
          (child is String || child is num || child is bool)) {
        final normalized = _normalizeKey(key);
        out[key] = placeholders.placeholderFor(prefix, normalized, '$child');
      } else {
        out[key] = _redactJsonValue(child, placeholders);
      }
    }
    return out;
  }
  if (value is List<Object?>) {
    return <Object?>[
      for (final item in value) _redactJsonValue(item, placeholders),
    ];
  }
  return value;
}

String? _sensitivePlaceholderPrefix(String key) {
  final normalized = _normalizeKey(key);
  if (_passwordKeyFragments.any(normalized.contains)) {
    return 'mock-password';
  }
  if (_secretKeyFragments.any(normalized.contains)) {
    return 'mock-secret';
  }
  if (_apiKeyFragments.any(normalized.contains)) {
    return 'mock-key';
  }
  if (_sensitiveExactKeys.contains(normalized)) {
    return 'mock-token';
  }
  return null;
}

String _normalizeKey(String key) =>
    key.toLowerCase().replaceAll(RegExp(r'[_.\-]'), '');

final class _HostFilter {
  const _HostFilter({required this.host, required this.port});

  factory _HostFilter.parse(String raw) {
    final trimmed = raw.trim().toLowerCase();
    if (trimmed.startsWith('[')) {
      final close = trimmed.indexOf(']');
      if (close > 1) {
        final host = trimmed.substring(0, close + 1);
        final rest = trimmed.substring(close + 1);
        final port = rest.startsWith(':')
            ? int.tryParse(rest.substring(1))
            : null;
        return _HostFilter(host: host, port: port);
      }
    }
    final colon = trimmed.indexOf(':');
    if (colon > 0 && trimmed.indexOf(':', colon + 1) == -1) {
      final port = int.tryParse(trimmed.substring(colon + 1));
      if (port != null) {
        return _HostFilter(host: trimmed.substring(0, colon), port: port);
      }
    }
    return _HostFilter(
      host: trimmed.contains(':') && !trimmed.startsWith('[')
          ? '[$trimmed]'
          : trimmed,
      port: null,
    );
  }

  final String host;
  final int? port;

  bool matches(String uriHost, int uriPort) =>
      uriHost == host && (port == null || port == uriPort);
}

bool _matchesExcludedHost(Uri uri, List<_HostFilter> excluded) {
  if (excluded.isEmpty) {
    return false;
  }
  final host = _normalizeHostForRule(uri);
  return excluded.any((filter) => filter.matches(host, uri.port));
}

const Set<String> _loopbackHosts = <String>{'127.0.0.1', 'localhost', '[::1]'};

// Covers both Linux (32768..60999) and IANA/macOS/Windows (49152..65535)
// OS-assigned ephemeral port ranges.
const int _ephemeralPortStart = 32768;

bool _isLoopbackNoise(Uri uri, Set<int> excludedPorts) {
  final host = _normalizeHostForRule(uri);
  if (!_loopbackHosts.contains(host)) {
    return false;
  }
  if (excludedPorts.contains(uri.port)) {
    return true;
  }
  final path = uri.path;
  if (path == '/health' ||
      path == '/ready' ||
      path == '/ping' ||
      path == '/bootstrap/release' ||
      path.startsWith('/world/') ||
      path.startsWith('/commands/') ||
      path.startsWith('/artifacts/') ||
      path.startsWith('/recording/') ||
      path.startsWith('/performance/') ||
      path.startsWith('/recorder/') ||
      path.contains('/devtools') ||
      path.contains('/observatory')) {
    return true;
  }
  return path.contains('=') && (path.endsWith('/ws') || path.endsWith('='));
}

String _normalizeHostForRule(Uri uri) {
  final lower = uri.host.toLowerCase();
  return lower.contains(':') && !lower.startsWith('[') ? '[$lower]' : lower;
}

int? _nonDefaultPort(Uri uri, {required String normalizedHost}) {
  if (!uri.hasPort) {
    return null;
  }
  if ((uri.isScheme('http') && uri.port == 80) ||
      (uri.isScheme('https') && uri.port == 443)) {
    return null;
  }
  if (_loopbackHosts.contains(normalizedHost) &&
      uri.port >= _ephemeralPortStart) {
    return null;
  }
  return uri.port;
}

({Map<String, String> ruleQuery, String groupQuery}) _extractQuery(
  Uri uri,
  _SecretPlaceholderMap placeholders,
) {
  if (!uri.hasQuery) {
    return (ruleQuery: const <String, String>{}, groupQuery: '');
  }
  try {
    final ruleQuery = <String, String>{};
    final groupParts = <String>[];
    final entries = uri.queryParametersAll.entries.toList()
      ..sort((left, right) => left.key.compareTo(right.key));
    for (final entry in entries) {
      final key = entry.key;
      if (key.trim().isEmpty || key.length > 256) {
        continue;
      }
      final prefix = _sensitivePlaceholderPrefix(key);
      final values = <String>[
        for (final value in entry.value)
          if (value.length <= 4096)
            prefix != null
                ? placeholders.placeholderFor(prefix, _normalizeKey(key), value)
                : value,
      ];
      if (values.isEmpty) {
        continue;
      }
      // CockpitWorldHttpRule.query is Map<String, String> and matches via
      // queryParametersAll[key].contains(value); keep the first value for
      // matching while preserving every value in the grouping key.
      ruleQuery[key] = values.first;
      for (final value in values) {
        groupParts.add('$key=$value');
      }
    }
    return (ruleQuery: ruleQuery, groupQuery: groupParts.join('&'));
  } on FormatException {
    return (ruleQuery: const <String, String>{}, groupQuery: '');
  }
}

bool _looksBinaryContentType(String? contentType) {
  if (contentType == null) {
    return false;
  }
  final mime = contentType.split(';').first.trim().toLowerCase();
  return mime.startsWith('image/') ||
      mime.startsWith('audio/') ||
      mime.startsWith('video/') ||
      mime.startsWith('font/') ||
      mime == 'application/octet-stream' ||
      mime == 'application/pdf' ||
      mime == 'application/wasm';
}

Object? _tryDecodeJson(String rawBody, String? contentType) {
  final trimmed = rawBody.trim();
  if (trimmed.isEmpty) {
    return null;
  }
  final mime = contentType?.split(';').first.trim().toLowerCase();
  final declaresJson =
      mime != null && (mime == 'application/json' || mime.endsWith('+json'));
  final looksJsonContainer = trimmed.startsWith('{') || trimmed.startsWith('[');
  if (!declaresJson && !looksJsonContainer) {
    return null;
  }
  try {
    return jsonDecode(trimmed);
  } on FormatException {
    return null;
  }
}

String _groupKey(
  String method,
  String host,
  int? port,
  String path,
  String queryPart,
) {
  return '$method|${port == null ? host : '$host:$port'}|$path|$queryPart';
}

String _uniqueRuleId(String method, String path, Set<String> usedIds) {
  final slugSegments = <String>[
    method.toLowerCase(),
    for (final seg in path.split('/'))
      if (seg.isNotEmpty)
        seg.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_-]+'), '-'),
  ];
  var base = slugSegments
      .where((seg) => seg.isNotEmpty && seg != '-')
      .join('-')
      .replaceAll(RegExp(r'-+'), '-');
  if (base.isEmpty || !RegExp(r'^[a-z]').hasMatch(base)) {
    base = 'rule-$base';
  }
  if (base.length > 96) {
    base = base.substring(0, 96);
  }
  if (usedIds.add(base)) {
    return base;
  }
  var suffix = 2;
  while (true) {
    final candidate = '$base-$suffix';
    if (usedIds.add(candidate)) {
      return candidate;
    }
    suffix += 1;
  }
}

final class _PreparedExchange {
  const _PreparedExchange({
    required this.method,
    required this.host,
    required this.port,
    required this.path,
    required this.query,
    required this.status,
    required this.headers,
    required this.body,
    required this.bodyFile,
    required this.json,
    required this.responseSignature,
    required this.uriText,
  });

  final String method;
  final String host;
  final int? port;
  final String path;
  final Map<String, String> query;
  final int status;
  final Map<String, List<String>> headers;
  final String? body;
  final String? bodyFile;
  final Object? json;
  final String responseSignature;
  final String uriText;
}

String _assetSlug(String method, String path) {
  final segments = <String>[
    method.toLowerCase(),
    for (final seg in path.split('/'))
      if (seg.isNotEmpty)
        seg.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_-]+'), '-'),
  ].where((seg) => seg.isNotEmpty && seg != '-').join('-');
  final collapsed = segments.replaceAll(RegExp(r'-+'), '-');
  if (collapsed.isEmpty) return 'asset';
  return collapsed.length > 48 ? collapsed.substring(0, 48) : collapsed;
}

String _assetExtension(String? contentType) {
  final mime = contentType?.split(';').first.trim().toLowerCase();
  return switch (mime) {
    'application/json' => '.json',
    'text/plain' => '.txt',
    'text/html' => '.html',
    'image/png' => '.png',
    'image/jpeg' => '.jpg',
    'image/webp' => '.webp',
    'image/gif' => '.gif',
    'image/svg+xml' => '.svg',
    'application/pdf' => '.pdf',
    'application/wasm' => '.wasm',
    _ when mime != null && mime.endsWith('+json') => '.json',
    _ => '.bin',
  };
}

void _writeYamlNode(StringBuffer out, Object? value, int indent) {
  final pad = '  ' * indent;
  if (value is Map<Object?, Object?>) {
    if (value.isEmpty) {
      out.writeln('{}');
      return;
    }
    for (final entry in value.entries) {
      final key = _yamlKey('${entry.key}');
      final child = entry.value;
      if (_isContainer(child) && !_isEmptyContainer(child)) {
        out.writeln('$pad$key:');
        _writeYamlNode(out, child, indent + 1);
      } else {
        out.write('$pad$key: ');
        _writeYamlScalarOrEmpty(out, child);
      }
    }
    return;
  }
  if (value is List<Object?>) {
    if (value.isEmpty) {
      out.writeln('[]');
      return;
    }
    for (final item in value) {
      if (item is Map<Object?, Object?> && item.isNotEmpty) {
        final entries = item.entries.toList(growable: false);
        final first = entries.first;
        final firstKey = _yamlKey('${first.key}');
        final firstValue = first.value;
        if (_isContainer(firstValue) && !_isEmptyContainer(firstValue)) {
          out.writeln('$pad- $firstKey:');
          _writeYamlNode(out, firstValue, indent + 2);
        } else {
          out.write('$pad- $firstKey: ');
          _writeYamlScalarOrEmpty(out, firstValue);
        }
        for (var i = 1; i < entries.length; i += 1) {
          final entry = entries[i];
          final key = _yamlKey('${entry.key}');
          final child = entry.value;
          if (_isContainer(child) && !_isEmptyContainer(child)) {
            out.writeln('$pad  $key:');
            _writeYamlNode(out, child, indent + 2);
          } else {
            out.write('$pad  $key: ');
            _writeYamlScalarOrEmpty(out, child);
          }
        }
      } else if (_isContainer(item) && !_isEmptyContainer(item)) {
        out.writeln('$pad-');
        _writeYamlNode(out, item, indent + 1);
      } else {
        out.write('$pad- ');
        _writeYamlScalarOrEmpty(out, item);
      }
    }
    return;
  }
  _writeYamlScalarOrEmpty(out, value);
}

bool _isContainer(Object? value) =>
    value is Map<Object?, Object?> || value is List<Object?>;

bool _isEmptyContainer(Object? value) =>
    (value is Map<Object?, Object?> && value.isEmpty) ||
    (value is List<Object?> && value.isEmpty);

void _writeYamlScalarOrEmpty(StringBuffer out, Object? value) {
  if (value is Map<Object?, Object?> && value.isEmpty) {
    out.writeln('{}');
  } else if (value is List<Object?> && value.isEmpty) {
    out.writeln('[]');
  } else if (value == null) {
    out.writeln('null');
  } else if (value is bool || value is num) {
    out.writeln(value);
  } else {
    out.writeln(_yamlString('$value'));
  }
}

final RegExp _yamlPlainSafe = RegExp(r'^[A-Za-z0-9_./:-]+$');
final RegExp _yamlNumericLike = RegExp(
  r'^(?:[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?|0x[0-9a-fA-F]+|0o[0-7]+)$',
);
const Set<String> _yamlReservedWords = <String>{
  'true',
  'false',
  'null',
  'yes',
  'no',
  'on',
  'off',
  'y',
  'n',
};

String _yamlKey(String key) => _yamlString(key);

String _yamlString(String value) {
  if (value.isEmpty ||
      !_yamlPlainSafe.hasMatch(value) ||
      value.startsWith('-') ||
      value.startsWith(':') ||
      value.contains(': ') ||
      value.endsWith(':') ||
      _yamlReservedWords.contains(value.toLowerCase()) ||
      _yamlNumericLike.hasMatch(value)) {
    return jsonEncode(value);
  }
  return value;
}
