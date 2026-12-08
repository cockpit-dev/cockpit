import 'dart:convert';

import 'package:collection/collection.dart';

import '../foundation/cockpit_foundation_value_reader.dart';
import 'cockpit_mock_limits.dart';

/// One HTTP rule of a mock scenario.
///
/// A rule matches when the request method, host, path pattern and query
/// constraints all hold. The first matching rule in scenario order answers
/// the request; every unmatched request reaches the real network.
///
/// [path] covers the whole request path: `*` matches within one segment and
/// `**` matches across segments. The path is compared as it appears in the
/// network index.
final class CockpitMockHttpRule {
  /// Creates a CockpitMockHttpRule.
  const CockpitMockHttpRule({
    required this.id,
    required this.path,
    this.method,
    this.host,
    this.port,
    this.query = const <String, String>{},
    this.status = defaultStatus,
    this.headers = const <String, String>{},
    this.body,
    this.delayMs = 0,
    this.times,
    this.abort = false,
  });

  /// Status a rule answers with when it declares none.
  static const int defaultStatus = 200;

  /// Header names a rule must not set: the runtime derives them from [body].
  static const Set<String> reservedHeaders = <String>{
    'content-encoding',
    'content-length',
    'transfer-encoding',
  };

  static final RegExp _pathPattern = RegExp(
    r'^/(?:\*\*?|[^*\s?\\#\x00-\x1f\x7f])*$',
  );
  static final RegExp _methodPattern = RegExp(
    r"^[A-Za-z!#$%&'*+.^_`|~-]{1,32}$",
  );
  static final RegExp _hostPattern = RegExp(
    r'^[a-z0-9](?:[a-z0-9._-]*[a-z0-9])?(?::([0-9]{1,5}))?$',
  );
  static final RegExp _headerNamePattern = RegExp(
    r"^[!#$%&'*+.^_`|~0-9A-Za-z-]+$",
  );
  static const DeepCollectionEquality _deep = DeepCollectionEquality();

  final String id;
  final String path;
  final String? method;
  final String? host;

  /// Port [host] has to serve on; null matches every port.
  final int? port;

  /// Query parameters a request has to carry, each with this exact value.
  final Map<String, String> query;
  final int status;

  /// Response headers, keyed by lowercase header name.
  final Map<String, String> headers;

  /// JSON value encoded as the body, or a string sent as raw text.
  final Object? body;
  final int delayMs;

  /// How many matching requests this rule answers; null answers every match.
  final int? times;

  /// Whether the rule fails the request instead of answering it.
  final bool abort;

  /// The body as it goes on the wire.
  String get encodedBody {
    final value = body;
    if (value == null) {
      return '';
    }
    return value is String ? value : jsonEncode(value);
  }

  /// The content type [body] implies; null when there is no body.
  String? get implicitContentType {
    final value = body;
    if (value == null) {
      return null;
    }
    return value is String
        ? 'text/plain; charset=utf-8'
        : 'application/json; charset=utf-8';
  }

  /// Encodes this CockpitMockHttpRule as a JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'path': path,
    if (method != null) 'method': method,
    if (host != null) 'host': port == null ? host : '$host:$port',
    if (query.isNotEmpty) 'query': query,
    if (status != defaultStatus) 'status': status,
    if (headers.isNotEmpty) 'headers': headers,
    if (body != null) 'body': body,
    if (delayMs != 0) 'delayMs': delayMs,
    if (times != null) 'times': times,
    if (abort) 'abort': true,
  };

  /// Decodes a CockpitMockHttpRule from a JSON object.
  factory CockpitMockHttpRule.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    CockpitFoundationValueReader.keys(
      json,
      const <String>{
        'id',
        'path',
        'method',
        'host',
        'query',
        'status',
        'headers',
        'body',
        'delayMs',
        'times',
        'abort',
      },
      path,
      required: const <String>{'id', 'path'},
    );

    final abort = json['abort'] == null
        ? false
        : CockpitFoundationValueReader.boolean(json['abort'], '$path.abort');
    if (abort &&
        (json.containsKey('status') ||
            json.containsKey('headers') ||
            json.containsKey('body'))) {
      throw FormatException(
        'An aborting mock rule cannot declare a response at $path.',
      );
    }

    final status = json['status'] == null
        ? defaultStatus
        : CockpitFoundationValueReader.integer(
            json['status'],
            '$path.status',
            min: 200,
            max: 599,
          );
    final body = json['body'] == null
        ? null
        : CockpitFoundationValueReader.jsonValue(json['body'], '$path.body');
    if (body != null && (status == 204 || status == 304)) {
      throw FormatException(
        'Mock status $status cannot carry a body at $path.',
      );
    }
    final target = json['host'] == null
        ? null
        : _target(json['host'], '$path.host');

    final rule = CockpitMockHttpRule(
      id: CockpitFoundationValueReader.id(json['id'], '$path.id'),
      path: _path(json['path'], '$path.path'),
      method: _method(json['method'], '$path.method'),
      host: target?.host,
      port: target?.port,
      query: _query(json['query'], '$path.query'),
      status: status,
      headers: _headers(json['headers'], '$path.headers'),
      body: body,
      delayMs: json['delayMs'] == null
          ? 0
          : CockpitFoundationValueReader.integer(
              json['delayMs'],
              '$path.delayMs',
              min: 0,
              max: cockpitMockDelayMaximumMs,
            ),
      times: json['times'] == null
          ? null
          : CockpitFoundationValueReader.integer(
              json['times'],
              '$path.times',
              min: 1,
            ),
      abort: abort,
    );
    if (utf8.encode(rule.encodedBody).length > cockpitMockBodyMaximumBytes) {
      throw FormatException(
        'Mock body exceeds $cockpitMockBodyMaximumBytes bytes at $path.body.',
      );
    }
    return rule;
  }

  static String _path(Object? value, String path) {
    final result = CockpitFoundationValueReader.string(
      value,
      path,
      maximum: 2048,
    );
    if (!_pathPattern.hasMatch(result) || result.contains('***')) {
      throw FormatException(
        'Expected an absolute path pattern at $path: start with "/", move the '
        'query into "query", and use at most "**" as a wildcard.',
      );
    }
    return result;
  }

  static String? _method(Object? value, String path) {
    if (value == null) {
      return null;
    }
    final result = CockpitFoundationValueReader.string(
      value,
      path,
      maximum: 32,
    );
    if (!_methodPattern.hasMatch(result)) {
      throw FormatException('Invalid HTTP method "$result" at $path.');
    }
    return result.toUpperCase();
  }

  static ({String host, int? port}) _target(Object? value, String path) {
    final result = CockpitFoundationValueReader.string(
      value,
      path,
      maximum: 255,
    ).toLowerCase();
    final match = _hostPattern.firstMatch(result);
    if (match == null) {
      throw FormatException('Invalid host "$result" at $path.');
    }
    final port = match.group(1);
    return (
      host: result.substring(
        0,
        match.end - (port == null ? 0 : port.length + 1),
      ),
      port: port == null
          ? null
          : CockpitFoundationValueReader.integer(
              int.parse(port),
              path,
              min: 1,
              max: 65535,
            ),
    );
  }

  static Map<String, String> _query(Object? value, String path) {
    if (value == null) {
      return const <String, String>{};
    }
    final result = <String, String>{};
    for (final entry in CockpitFoundationValueReader.object(
      value,
      path,
    ).entries) {
      final name = CockpitFoundationValueReader.string(
        entry.key,
        path,
        maximum: 256,
      );
      result[name] = CockpitFoundationValueReader.boundedString(
        entry.value,
        '$path.$name',
        maximum: 4096,
      );
    }
    return Map<String, String>.unmodifiable(result);
  }

  static Map<String, String> _headers(Object? value, String path) {
    if (value == null) {
      return const <String, String>{};
    }
    final result = <String, String>{};
    for (final entry in CockpitFoundationValueReader.object(
      value,
      path,
    ).entries) {
      final name = entry.key.toLowerCase();
      if (!_headerNamePattern.hasMatch(name)) {
        throw FormatException('Invalid header name "${entry.key}" at $path.');
      }
      if (reservedHeaders.contains(name)) {
        throw FormatException(
          'Header "$name" is derived from the body and cannot be set at $path.',
        );
      }
      final headerValue = CockpitFoundationValueReader.boundedString(
        entry.value,
        '$path.${entry.key}',
        maximum: 8192,
      );
      if (headerValue.contains('\r') || headerValue.contains('\n')) {
        throw FormatException(
          'Header values must not contain line breaks at $path.${entry.key}.',
        );
      }
      result[name] = headerValue;
    }
    return Map<String, String>.unmodifiable(result);
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitMockHttpRule &&
            other.id == id &&
            other.path == path &&
            other.method == method &&
            other.host == host &&
            other.port == port &&
            _deep.equals(other.query, query) &&
            other.status == status &&
            _deep.equals(other.headers, headers) &&
            _deep.equals(other.body, body) &&
            other.delayMs == delayMs &&
            other.times == times &&
            other.abort == abort;
  }

  @override
  int get hashCode => Object.hash(
    id,
    path,
    method,
    host,
    port,
    _deep.hash(query),
    status,
    _deep.hash(headers),
    _deep.hash(body),
    delayMs,
    times,
    abort,
  );
}
