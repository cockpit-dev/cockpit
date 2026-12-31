import 'dart:convert';

import 'package:collection/collection.dart';

import '../foundation/cockpit_foundation_value_reader.dart';
import 'cockpit_world_limits.dart';
import 'cockpit_world_validation.dart';

/// How a matched HTTP rule handles the request.
enum CockpitWorldHttpMode { respond, patch, sse, abort }

/// Deferred request-body matcher (triggers buffering at `request.close()`).
///
/// Exactly one of [jsonSubset], [contains], or [formSubset] must be set.
final class CockpitWorldHttpBodyMatch {
  CockpitWorldHttpBodyMatch({
    Object? jsonSubset,
    this.contains,
    Map<String, String>? formSubset,
  }) : jsonSubset = jsonSubset == null
           ? null
           : _validateJsonSubset(jsonSubset, r'$.jsonSubset'),
       formSubset = formSubset == null
           ? null
           : _validateFormSubset(formSubset, r'$.formSubset') {
    final count =
        (this.jsonSubset != null ? 1 : 0) +
        (contains != null ? 1 : 0) +
        (this.formSubset != null ? 1 : 0);
    if (count != 1) {
      throw const FormatException(
        'matchBody requires exactly one of jsonSubset, contains, or formSubset.',
      );
    }
    if (contains != null && contains!.isEmpty) {
      throw const FormatException('matchBody.contains must be non-empty.');
    }
    if (contains != null) {
      validateUtf8Length(
        contains!,
        cockpitWorldInlineBodyMaximumBytes,
        r'$.contains',
      );
    }
  }

  /// JSON object or array (for GraphQL batching) that must be a subset of the
  /// parsed request JSON body.
  final Object? jsonSubset;

  /// Substring that must occur in the UTF-8 request body.
  final String? contains;

  /// Key/value pairs that must be present in an
  /// `application/x-www-form-urlencoded` request body.
  final Map<String, String>? formSubset;

  static const DeepCollectionEquality _deep = DeepCollectionEquality();

  static Object _validateJsonSubset(Object value, String path) {
    final frozen = CockpitFoundationValueReader.jsonValue(value, path);
    if (frozen is! Map<String, Object?> && frozen is! List<Object?>) {
      throw FormatException(
        'matchBody.jsonSubset must be a JSON object or array at $path.',
      );
    }
    validateUtf8Length(
      jsonEncode(frozen),
      cockpitWorldInlineBodyMaximumBytes,
      path,
    );
    return frozen!;
  }

  static Map<String, String> _validateFormSubset(
    Map<String, String> value,
    String path,
  ) {
    if (value.isEmpty) {
      throw FormatException('matchBody.formSubset must be non-empty at $path.');
    }
    return normalizeWorldStringMap(
      value,
      path,
      maxKeyLength: 256,
      maxValueLength: 4096,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    if (jsonSubset != null) 'jsonSubset': jsonSubset,
    if (contains != null) 'contains': contains,
    if (formSubset != null) 'formSubset': formSubset,
  };

  factory CockpitWorldHttpBodyMatch.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    CockpitFoundationValueReader.keys(json, const <String>{
      'jsonSubset',
      'contains',
      'formSubset',
    }, path);
    if (json.length != 1) {
      throw FormatException(
        'matchBody requires exactly one of jsonSubset, contains, or formSubset at $path.',
      );
    }
    if (json.containsKey('jsonSubset')) {
      final raw = json['jsonSubset'];
      if (raw == null) {
        throw FormatException(
          'matchBody.jsonSubset must not be null at $path.jsonSubset.',
        );
      }
      return CockpitWorldHttpBodyMatch(
        jsonSubset: _validateJsonSubset(raw, '$path.jsonSubset'),
      );
    }
    if (json.containsKey('contains')) {
      final raw = json['contains'];
      if (raw is! String || raw.isEmpty) {
        throw FormatException(
          'matchBody.contains must be a non-empty string at $path.contains.',
        );
      }
      validateUtf8Length(
        raw,
        cockpitWorldInlineBodyMaximumBytes,
        '$path.contains',
      );
      return CockpitWorldHttpBodyMatch(contains: raw);
    }
    return CockpitWorldHttpBodyMatch(
      formSubset: _validateFormSubset(
        readWorldStringMapJson(
          json['formSubset'],
          '$path.formSubset',
          maxKeyLength: 256,
          maxValueLength: 4096,
        ),
        '$path.formSubset',
      ),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitWorldHttpBodyMatch &&
            _deep.equals(other.jsonSubset, jsonSubset) &&
            other.contains == contains &&
            _deep.equals(other.formSubset, formSubset);
  }

  @override
  int get hashCode =>
      Object.hash(_deep.hash(jsonSubset), contains, _deep.hash(formSubset));
}

/// JSONPath patch applied to an upstream JSON HTTP response when
/// [CockpitWorldHttpRule.mode] is [CockpitWorldHttpMode.patch].
final class CockpitWorldHttpPatch {
  CockpitWorldHttpPatch({
    Map<String, Object?> set = const <String, Object?>{},
    List<String> remove = const <String>[],
    this.strict = false,
  }) : set = _validateSet(set, r'$.set'),
       remove = _validateRemove(remove, r'$.remove') {
    if (this.set.isEmpty && this.remove.isEmpty) {
      throw const FormatException(
        'patch requires at least one entry in set or remove.',
      );
    }
  }

  final Map<String, Object?> set;
  final List<String> remove;
  final bool strict;

  static const DeepCollectionEquality _deep = DeepCollectionEquality();

  static Map<String, Object?> _validateSet(
    Map<String, Object?> raw,
    String path,
  ) {
    final result = <String, Object?>{};
    for (final entry in raw.entries) {
      if (!cockpitWorldJsonPathPattern.hasMatch(entry.key)) {
        throw FormatException('Invalid JSONPath "${entry.key}" at $path.');
      }
      result[entry.key] = CockpitFoundationValueReader.jsonValue(
        entry.value,
        '$path.${entry.key}',
      );
    }
    return Map<String, Object?>.unmodifiable(result);
  }

  static List<String> _validateRemove(List<String> raw, String path) {
    final result = <String>[];
    for (var i = 0; i < raw.length; i += 1) {
      final target = raw[i];
      if (!cockpitWorldJsonPathPattern.hasMatch(target)) {
        throw FormatException('Invalid JSONPath "$target" at $path[$i].');
      }
      result.add(target);
    }
    return List<String>.unmodifiable(result);
  }

  Map<String, Object?> toJson() => <String, Object?>{
    if (set.isNotEmpty) 'set': set,
    if (remove.isNotEmpty) 'remove': remove,
    if (strict) 'strict': true,
  };

  factory CockpitWorldHttpPatch.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    CockpitFoundationValueReader.keys(json, const <String>{
      'set',
      'remove',
      'strict',
    }, path);
    final setMap = json.containsKey('set')
        ? CockpitFoundationValueReader.object(json['set'], '$path.set')
        : const <String, Object?>{};
    final removeList = <String>[];
    if (json.containsKey('remove')) {
      final raw = CockpitFoundationValueReader.list(
        json['remove'],
        '$path.remove',
      );
      for (var i = 0; i < raw.length; i += 1) {
        removeList.add(
          CockpitFoundationValueReader.string(
            raw[i],
            '$path.remove[$i]',
            maximum: 512,
          ),
        );
      }
    }
    final strict = json.containsKey('strict')
        ? CockpitFoundationValueReader.boolean(json['strict'], '$path.strict')
        : false;
    return CockpitWorldHttpPatch(
      set: setMap,
      remove: removeList,
      strict: strict,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitWorldHttpPatch &&
            _deep.equals(other.set, set) &&
            const ListEquality<String>().equals(other.remove, remove) &&
            other.strict == strict;
  }

  @override
  int get hashCode => Object.hash(
    _deep.hash(set),
    const ListEquality<String>().hash(remove),
    strict,
  );
}

/// One scripted Server-Sent Event for [CockpitWorldHttpMode.sse].
final class CockpitWorldSseEvent {
  CockpitWorldSseEvent({
    this.delayMs = 0,
    this.event,
    this.id,
    required this.data,
  }) {
    validateDelayMs(delayMs, cockpitWorldDelayMaximumMs, r'$.delayMs');
    if (event != null) {
      if (event!.trim().isEmpty || event!.length > 256) {
        throw const FormatException(
          'SSE event name must be 1..256 non-whitespace characters.',
        );
      }
      rejectControlChars(event!, r'$.event');
    }
    if (id != null) {
      if (id!.trim().isEmpty || id!.length > 256) {
        throw const FormatException(
          'SSE event id must be 1..256 non-whitespace characters.',
        );
      }
      rejectControlChars(id!, r'$.id');
    }
    validateUtf8Length(data, cockpitWorldInlineBodyMaximumBytes, r'$.data');
  }

  final int delayMs;
  final String? event;
  final String? id;
  final String data;

  Map<String, Object?> toJson() => <String, Object?>{
    if (delayMs != 0) 'delayMs': delayMs,
    if (event != null) 'event': event,
    if (id != null) 'id': id,
    'data': data,
  };

  factory CockpitWorldSseEvent.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    CockpitFoundationValueReader.keys(
      json,
      const <String>{'delayMs', 'event', 'id', 'data'},
      path,
      required: const <String>{'data'},
    );
    final delayMs = json.containsKey('delayMs')
        ? CockpitFoundationValueReader.integer(
            json['delayMs'],
            '$path.delayMs',
            min: 0,
            max: cockpitWorldDelayMaximumMs,
          )
        : 0;
    final event = json.containsKey('event')
        ? CockpitFoundationValueReader.string(
            json['event'],
            '$path.event',
            maximum: 256,
          )
        : null;
    if (event != null) {
      rejectControlChars(event, '$path.event');
    }
    final id = json.containsKey('id')
        ? CockpitFoundationValueReader.string(
            json['id'],
            '$path.id',
            maximum: 256,
          )
        : null;
    if (id != null) {
      rejectControlChars(id, '$path.id');
    }
    final data = CockpitFoundationValueReader.boundedString(
      json['data'],
      '$path.data',
      maximum: cockpitWorldInlineBodyMaximumBytes,
    );
    validateUtf8Length(data, cockpitWorldInlineBodyMaximumBytes, '$path.data');
    return CockpitWorldSseEvent(
      delayMs: delayMs,
      event: event,
      id: id,
      data: data,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitWorldSseEvent &&
            other.delayMs == delayMs &&
            other.event == event &&
            other.id == id &&
            other.data == data;
  }

  @override
  int get hashCode => Object.hash(delayMs, event, id, data);
}

/// One HTTP rule in a `cockpit.world/v1` declaration.
final class CockpitWorldHttpRule {
  CockpitWorldHttpRule._({
    required this.id,
    required this.path,
    required this.method,
    required this.host,
    required this.port,
    required this.query,
    required this.matchHeaders,
    required this.matchBody,
    required this.mode,
    required this.status,
    required this.headers,
    required this.body,
    required this.json,
    required this.bodyFile,
    required this.assetSha256,
    required this.patch,
    required this.events,
    required this.delayMs,
    required this.times,
  });

  factory CockpitWorldHttpRule({
    required String id,
    required String path,
    String? method,
    String? host,
    int? port,
    Map<String, String> query = const <String, String>{},
    Map<String, String> matchHeaders = const <String, String>{},
    CockpitWorldHttpBodyMatch? matchBody,
    CockpitWorldHttpMode mode = CockpitWorldHttpMode.respond,
    int? status,
    Map<String, List<String>> headers = const <String, List<String>>{},
    String? body,
    Object? json,
    String? bodyFile,
    String? assetSha256,
    CockpitWorldHttpPatch? patch,
    List<CockpitWorldSseEvent> events = const <CockpitWorldSseEvent>[],
    int delayMs = 0,
    int? times,
  }) {
    final normalizedId = CockpitFoundationValueReader.id(id, r'$.id');
    final normalizedPath = validateWorldPath(path, r'$.path');
    final normalizedMethod = _normalizeMethod(method, r'$.method');
    final target = validateWorldHostAndPort(host, port, r'$.host');
    final normalizedQuery = normalizeWorldStringMap(
      query,
      r'$.query',
      maxKeyLength: 256,
      maxValueLength: 4096,
    );
    final normalizedMatchHeaders = normalizeWorldStringMap(
      matchHeaders,
      r'$.matchHeaders',
      lowercaseKeys: true,
      validateHeaderNames: true,
      maxValueLength: 8192,
    );
    final normalizedHeaders = normalizeWorldHeaders(
      headers,
      r'$.headers',
      reservedKeys: reservedHeaders,
    );
    final frozenJson = json == null
        ? null
        : CockpitFoundationValueReader.jsonValue(json, r'$.json');
    final normalizedBodyFile = bodyFile == null
        ? null
        : CockpitFoundationValueReader.relativePath(bodyFile, r'$.bodyFile');
    final normalizedAssetSha256 = assetSha256 == null
        ? null
        : CockpitFoundationValueReader.sha256(assetSha256, r'$.assetSha256');
    final frozenEvents = List<CockpitWorldSseEvent>.unmodifiable(events);
    if (frozenEvents.length > cockpitWorldEventMaximumCount) {
      throw const FormatException(
        'HTTP SSE rule declares at most $cockpitWorldEventMaximumCount events.',
      );
    }
    validateDelayMs(delayMs, cockpitWorldDelayMaximumMs, r'$.delayMs');
    if (times != null && times < 1) {
      throw const FormatException('times must be at least 1.');
    }

    final resolvedStatus = _validateModeAndPayload(
      mode: mode,
      status: status,
      headers: normalizedHeaders,
      body: body,
      json: frozenJson,
      bodyFile: normalizedBodyFile,
      assetSha256: normalizedAssetSha256,
      patch: patch,
      events: frozenEvents,
      path: r'$',
    );

    if (body != null) {
      validateUtf8Length(body, cockpitWorldInlineBodyMaximumBytes, r'$.body');
    } else if (frozenJson != null) {
      validateUtf8Length(
        jsonEncode(frozenJson),
        cockpitWorldInlineBodyMaximumBytes,
        r'$.json',
      );
    }

    return CockpitWorldHttpRule._(
      id: normalizedId,
      path: normalizedPath,
      method: normalizedMethod,
      host: host == null ? null : target.host,
      port: target.port,
      query: normalizedQuery,
      matchHeaders: normalizedMatchHeaders,
      matchBody: matchBody,
      mode: mode,
      status: resolvedStatus,
      headers: normalizedHeaders,
      body: body,
      json: frozenJson,
      bodyFile: normalizedBodyFile,
      assetSha256: normalizedAssetSha256,
      patch: patch,
      events: frozenEvents,
      delayMs: delayMs,
      times: times,
    );
  }

  /// Default HTTP status for `respond` and `sse` rules.
  static const int defaultStatus = 200;

  /// Framing and hop-by-hop response headers managed by the runtime.
  static const Set<String> reservedHeaders = <String>{
    'content-length',
    'transfer-encoding',
    'host',
    'connection',
    'upgrade',
  };

  final String id;
  final String path;

  /// Uppercase HTTP method filter, or null to match every method.
  final String? method;

  /// Lowercase hostname, IPv4 literal, or bracketed IPv6 literal (`[::1]`).
  final String? host;

  /// Optional port for [host]; null matches every port.
  final int? port;
  final Map<String, String> query;

  /// Lowercase header matchers triggering deferred request matching.
  final Map<String, String> matchHeaders;

  /// Body matcher triggering deferred request matching.
  final CockpitWorldHttpBodyMatch? matchBody;
  final CockpitWorldHttpMode mode;

  /// HTTP status for `respond` / `sse`; null for `patch` / `abort`.
  final int? status;

  /// Lowercase response headers mapped to one or more header values.
  final Map<String, List<String>> headers;

  /// Raw UTF-8 text body for `respond`.
  final String? body;

  /// Non-null JSON payload encoded for `respond`.
  final Object? json;

  /// Confined workspace-relative asset path for binary `respond`.
  final String? bodyFile;

  /// Lowercase SHA-256 hex digest of the uploaded asset bytes.
  final String? assetSha256;
  final CockpitWorldHttpPatch? patch;
  final List<CockpitWorldSseEvent> events;
  final int delayMs;
  final int? times;

  /// Whether matching this rule requires inspecting headers or body at close.
  bool get requiresDeferredMatch =>
      matchHeaders.isNotEmpty || matchBody != null;

  /// Inline body encoded on the wire (empty for `bodyFile` or bodyless rules).
  String get encodedBody {
    if (body != null) {
      return body!;
    }
    if (json != null) {
      return jsonEncode(json);
    }
    return '';
  }

  /// Content-Type implied by [body] or [json], or null if none is implied.
  String? get implicitContentType {
    if (body != null) {
      return 'text/plain; charset=utf-8';
    }
    if (json != null) {
      return 'application/json; charset=utf-8';
    }
    return null;
  }

  static const DeepCollectionEquality _deep = DeepCollectionEquality();

  static String? _normalizeMethod(String? method, String path) {
    if (method == null) {
      return null;
    }
    final value = CockpitFoundationValueReader.string(
      method,
      path,
      maximum: 32,
    );
    if (!cockpitWorldMethodPattern.hasMatch(value)) {
      throw FormatException('Invalid HTTP method "$value" at $path.');
    }
    return value.toUpperCase();
  }

  static int? _validateModeAndPayload({
    required CockpitWorldHttpMode mode,
    required int? status,
    required Map<String, List<String>> headers,
    required String? body,
    required Object? json,
    required String? bodyFile,
    required String? assetSha256,
    required CockpitWorldHttpPatch? patch,
    required List<CockpitWorldSseEvent> events,
    required String path,
  }) {
    final hasAsset = bodyFile != null || assetSha256 != null;
    final payloadKinds =
        (body != null ? 1 : 0) + (json != null ? 1 : 0) + (hasAsset ? 1 : 0);
    if (payloadKinds > 1) {
      throw FormatException(
        'HTTP rule accepts at most one of body, json, or bodyFile/assetSha256 at $path.',
      );
    }

    switch (mode) {
      case CockpitWorldHttpMode.abort:
        if (status != null ||
            headers.isNotEmpty ||
            payloadKinds > 0 ||
            patch != null ||
            events.isNotEmpty) {
          throw FormatException(
            'An aborting HTTP rule cannot declare response, patch, or events at $path.',
          );
        }
        return null;
      case CockpitWorldHttpMode.patch:
        if (patch == null) {
          throw FormatException('A patch HTTP rule requires "patch" at $path.');
        }
        if (status != null ||
            headers.isNotEmpty ||
            payloadKinds > 0 ||
            events.isNotEmpty) {
          throw FormatException(
            'A patch HTTP rule cannot declare status, headers, body, json, bodyFile, or events at $path.',
          );
        }
        return null;
      case CockpitWorldHttpMode.sse:
        if (events.isEmpty) {
          throw FormatException(
            'An sse HTTP rule requires non-empty "events" at $path.',
          );
        }
        if (payloadKinds > 0 || patch != null) {
          throw FormatException(
            'An sse HTTP rule cannot declare body, json, bodyFile, or patch at $path.',
          );
        }
        final resolvedStatus = status ?? defaultStatus;
        if (resolvedStatus < 200 || resolvedStatus > 599) {
          throw FormatException(
            'HTTP status must be between 200 and 599 at $path.status.',
          );
        }
        if (resolvedStatus == 204 || resolvedStatus == 304) {
          throw FormatException(
            'HTTP status $resolvedStatus cannot stream SSE events at $path.',
          );
        }
        return resolvedStatus;
      case CockpitWorldHttpMode.respond:
        if (patch != null || events.isNotEmpty) {
          throw FormatException(
            'A respond HTTP rule cannot declare patch or events at $path.',
          );
        }
        final resolvedStatus = status ?? defaultStatus;
        if (resolvedStatus < 200 || resolvedStatus > 599) {
          throw FormatException(
            'HTTP status must be between 200 and 599 at $path.status.',
          );
        }
        if (payloadKinds > 0 &&
            (resolvedStatus == 204 || resolvedStatus == 304)) {
          throw FormatException(
            'HTTP status $resolvedStatus cannot carry a body, json, or bodyFile at $path.',
          );
        }
        return resolvedStatus;
    }
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'path': path,
    if (method != null) 'method': method,
    if (host != null) 'host': port == null ? host : '$host:$port',
    if (query.isNotEmpty) 'query': query,
    if (matchHeaders.isNotEmpty) 'matchHeaders': matchHeaders,
    if (matchBody != null) 'matchBody': matchBody!.toJson(),
    if (mode != CockpitWorldHttpMode.respond) 'mode': mode.name,
    if (status != null && status != defaultStatus) 'status': status,
    if (headers.isNotEmpty) 'headers': headers,
    if (body != null) 'body': body,
    if (json != null) 'json': json,
    if (bodyFile != null) 'bodyFile': bodyFile,
    if (assetSha256 != null) 'assetSha256': assetSha256,
    if (patch != null) 'patch': patch!.toJson(),
    if (events.isNotEmpty)
      'events': events.map((e) => e.toJson()).toList(growable: false),
    if (delayMs != 0) 'delayMs': delayMs,
    if (times != null) 'times': times,
  };

  factory CockpitWorldHttpRule.fromJson(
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
        'matchHeaders',
        'matchBody',
        'mode',
        'status',
        'headers',
        'body',
        'json',
        'bodyFile',
        'assetSha256',
        'patch',
        'events',
        'delayMs',
        'times',
      },
      path,
      required: const <String>{'id', 'path'},
    );

    final mode = json.containsKey('mode')
        ? parseWorldEnum(
            json['mode'],
            CockpitWorldHttpMode.values,
            '$path.mode',
          )
        : CockpitWorldHttpMode.respond;

    // Inspect key presence before reading values so explicit null conflicts fail loudly.
    final hasStatus = json.containsKey('status');
    final hasHeaders = json.containsKey('headers');
    final hasBody = json.containsKey('body');
    final hasJson = json.containsKey('json');
    final hasBodyFile = json.containsKey('bodyFile');
    final hasAssetSha256 = json.containsKey('assetSha256');
    final hasPatch = json.containsKey('patch');
    final hasEvents = json.containsKey('events');

    final hasAsset = hasBodyFile || hasAssetSha256;
    if ((hasBody ? 1 : 0) + (hasJson ? 1 : 0) + (hasAsset ? 1 : 0) > 1) {
      throw FormatException(
        'HTTP rule accepts at most one of body, json, or bodyFile/assetSha256 at $path.',
      );
    }

    switch (mode) {
      case CockpitWorldHttpMode.abort:
        rejectExplicitKeys(
          json,
          const <String>[
            'status',
            'headers',
            'body',
            'json',
            'bodyFile',
            'assetSha256',
            'patch',
            'events',
          ],
          path,
          'An aborting HTTP rule cannot declare response, patch, or events',
        );
      case CockpitWorldHttpMode.patch:
        if (!hasPatch || json['patch'] == null) {
          throw FormatException('A patch HTTP rule requires "patch" at $path.');
        }
        rejectExplicitKeys(
          json,
          const <String>[
            'status',
            'headers',
            'body',
            'json',
            'bodyFile',
            'assetSha256',
            'events',
          ],
          path,
          'A patch HTTP rule cannot declare response or events',
        );
      case CockpitWorldHttpMode.sse:
        if (!hasEvents || json['events'] == null) {
          throw FormatException(
            'An sse HTTP rule requires non-empty "events" at $path.',
          );
        }
        rejectExplicitKeys(
          json,
          const <String>['body', 'json', 'bodyFile', 'assetSha256', 'patch'],
          path,
          'An sse HTTP rule cannot declare body, json, bodyFile, or patch',
        );
      case CockpitWorldHttpMode.respond:
        rejectExplicitKeys(
          json,
          const <String>['patch', 'events'],
          path,
          'A respond HTTP rule cannot declare patch or events',
        );
    }

    final status = hasStatus
        ? CockpitFoundationValueReader.integer(
            json['status'],
            '$path.status',
            min: 200,
            max: 599,
          )
        : null;
    if ((status == 204 || status == 304) &&
        (hasBody || hasJson || hasBodyFile || hasAssetSha256)) {
      throw FormatException(
        'HTTP status $status cannot declare body, json, or bodyFile at $path.',
      );
    }

    if (hasBody && json['body'] == null) {
      throw FormatException('HTTP body must not be null at $path.body.');
    }
    if (hasJson && json['json'] == null) {
      throw FormatException('HTTP json must not be null at $path.json.');
    }
    if (hasBodyFile && json['bodyFile'] == null) {
      throw FormatException(
        'HTTP bodyFile must not be null at $path.bodyFile.',
      );
    }
    if (hasAssetSha256 && json['assetSha256'] == null) {
      throw FormatException(
        'HTTP assetSha256 must not be null at $path.assetSha256.',
      );
    }
    if (hasHeaders && json['headers'] == null) {
      throw FormatException('HTTP headers must not be null at $path.headers.');
    }

    final rawHost = json['host'];
    ({String host, int? port})? target;
    if (rawHost != null) {
      target = validateWorldHostAndPort(
        CockpitFoundationValueReader.string(
          rawHost,
          '$path.host',
          maximum: 255,
        ),
        null,
        '$path.host',
      );
    }

    final events = <CockpitWorldSseEvent>[];
    if (hasEvents) {
      final rawEvents = CockpitFoundationValueReader.list(
        json['events'],
        '$path.events',
      );
      if (rawEvents.length > cockpitWorldEventMaximumCount) {
        throw FormatException(
          'HTTP SSE rule declares at most $cockpitWorldEventMaximumCount events at $path.events.',
        );
      }
      for (var i = 0; i < rawEvents.length; i += 1) {
        final eventPath = '$path.events[$i]';
        events.add(
          CockpitWorldSseEvent.fromJson(
            CockpitFoundationValueReader.object(rawEvents[i], eventPath),
            path: eventPath,
          ),
        );
      }
    }

    return CockpitWorldHttpRule(
      id: CockpitFoundationValueReader.id(json['id'], '$path.id'),
      path: validateWorldPath(json['path'], '$path.path'),
      method: json['method'] == null
          ? null
          : _normalizeMethod(
              CockpitFoundationValueReader.string(
                json['method'],
                '$path.method',
                maximum: 32,
              ),
              '$path.method',
            ),
      host: rawHost == null ? null : target!.host,
      port: target?.port,
      query: json['query'] == null
          ? const <String, String>{}
          : readWorldStringMapJson(
              json['query'],
              '$path.query',
              maxKeyLength: 256,
              maxValueLength: 4096,
            ),
      matchHeaders: json['matchHeaders'] == null
          ? const <String, String>{}
          : readWorldStringMapJson(
              json['matchHeaders'],
              '$path.matchHeaders',
              lowercaseKeys: true,
              validateHeaderNames: true,
              maxValueLength: 8192,
            ),
      matchBody: json['matchBody'] == null
          ? null
          : CockpitWorldHttpBodyMatch.fromJson(
              CockpitFoundationValueReader.object(
                json['matchBody'],
                '$path.matchBody',
              ),
              path: '$path.matchBody',
            ),
      mode: mode,
      status: status,
      headers: hasHeaders
          ? readWorldHeadersJson(
              json['headers'],
              '$path.headers',
              reservedKeys: reservedHeaders,
            )
          : const <String, List<String>>{},
      body: hasBody
          ? CockpitFoundationValueReader.boundedString(
              json['body'],
              '$path.body',
              maximum: cockpitWorldInlineBodyMaximumBytes,
            )
          : null,
      json: hasJson
          ? CockpitFoundationValueReader.jsonValue(json['json'], '$path.json')
          : null,
      bodyFile: hasBodyFile
          ? CockpitFoundationValueReader.relativePath(
              json['bodyFile'],
              '$path.bodyFile',
            )
          : null,
      assetSha256: hasAssetSha256
          ? CockpitFoundationValueReader.sha256(
              json['assetSha256'],
              '$path.assetSha256',
            )
          : null,
      patch: hasPatch
          ? CockpitWorldHttpPatch.fromJson(
              CockpitFoundationValueReader.object(json['patch'], '$path.patch'),
              path: '$path.patch',
            )
          : null,
      events: events,
      delayMs: json.containsKey('delayMs')
          ? CockpitFoundationValueReader.integer(
              json['delayMs'],
              '$path.delayMs',
              min: 0,
              max: cockpitWorldDelayMaximumMs,
            )
          : 0,
      times: json['times'] == null
          ? null
          : CockpitFoundationValueReader.integer(
              json['times'],
              '$path.times',
              min: 1,
            ),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitWorldHttpRule &&
            other.id == id &&
            other.path == path &&
            other.method == method &&
            other.host == host &&
            other.port == port &&
            _deep.equals(other.query, query) &&
            _deep.equals(other.matchHeaders, matchHeaders) &&
            other.matchBody == matchBody &&
            other.mode == mode &&
            other.status == status &&
            _deep.equals(other.headers, headers) &&
            other.body == body &&
            _deep.equals(other.json, json) &&
            other.bodyFile == bodyFile &&
            other.assetSha256 == assetSha256 &&
            other.patch == patch &&
            const ListEquality<CockpitWorldSseEvent>().equals(
              other.events,
              events,
            ) &&
            other.delayMs == delayMs &&
            other.times == times;
  }

  @override
  int get hashCode => Object.hashAll(<Object?>[
    id,
    path,
    method,
    host,
    port,
    _deep.hash(query),
    _deep.hash(matchHeaders),
    matchBody,
    mode,
    status,
    _deep.hash(headers),
    body,
    _deep.hash(json),
    bodyFile,
    assetSha256,
    patch,
    const ListEquality<CockpitWorldSseEvent>().hash(events),
    delayMs,
    times,
  ]);
}
