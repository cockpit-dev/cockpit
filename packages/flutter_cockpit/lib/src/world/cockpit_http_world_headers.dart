import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';

/// Header storage for synthetic HTTP requests and responses.
///
/// Matches the `dart:io` [HttpHeaders] contract: case-insensitive field names,
/// framing exclusivity between `content-length` and `transfer-encoding`,
/// proper `contentLength = 0` handling, parsed `host:port`, control-character
/// parity with `cockpit.world/v1`, and optional immutability for responses.
final class CockpitHttpWorldHeaders implements HttpHeaders {
  CockpitHttpWorldHeaders();

  /// Creates headers holding multi-value entries keyed by header name.
  CockpitHttpWorldHeaders.of(Map<String, List<String>> values) {
    for (final entry in values.entries) {
      set(entry.key, entry.value);
    }
  }

  static final RegExp _namePattern = RegExp(r"^[!#$%&'*+.^_`|~0-9A-Za-z-]+$");
  static final RegExp _controlPattern = RegExp(
    r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f\r\n]',
  );

  final Map<String, List<String>> _values = <String, List<String>>{};
  final Set<String> _noFolding = <String>{};
  int _contentLength = -1;
  bool _chunked = false;
  bool _persistent = true;
  String? _host;
  int? _port;
  bool _immutable = false;

  /// Marks this header map immutable so subsequent mutations throw
  /// [HttpException], matching `dart:io` response headers.
  void freeze() {
    _immutable = true;
  }

  bool get isImmutable => _immutable;

  @override
  List<String>? operator [](String name) {
    final values = _values[_fieldName(name)];
    return values == null ? null : List<String>.unmodifiable(values);
  }

  @override
  String? value(String name) {
    final values = this[name];
    if (values == null) {
      return null;
    }
    if (values.length > 1) {
      throw HttpException('More than one value for header $name');
    }
    return values.single;
  }

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    _checkMutable();
    _addAll(_fieldName(name), value);
  }

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _checkMutable();
    final field = _fieldName(name);
    _values.remove(field);
    _resetDerivedState(field);
    _addAll(field, value);
  }

  @override
  void remove(String name, Object value) {
    _checkMutable();
    final field = _fieldName(name);
    final values = _values[field];
    if (values == null) {
      return;
    }
    values.remove(_text(value));
    if (values.isEmpty) {
      _values.remove(field);
    }
    _syncDerivedState(field);
  }

  @override
  void removeAll(String name) {
    _checkMutable();
    final field = _fieldName(name);
    _values.remove(field);
    _resetDerivedState(field);
  }

  @override
  void forEach(void Function(String name, List<String> values) action) {
    for (final entry in _values.entries) {
      action(entry.key, List<String>.unmodifiable(entry.value));
    }
  }

  @override
  void noFolding(String name) {
    _checkMutable();
    _noFolding.add(_fieldName(name));
  }

  @override
  void clear() {
    _checkMutable();
    _values.clear();
    _noFolding.clear();
    _contentLength = -1;
    _chunked = false;
    _persistent = true;
    _host = null;
    _port = null;
  }

  @override
  DateTime? get date => _date(HttpHeaders.dateHeader);

  @override
  set date(DateTime? value) => _setDate(HttpHeaders.dateHeader, value);

  @override
  DateTime? get expires => _date(HttpHeaders.expiresHeader);

  @override
  set expires(DateTime? value) => _setDate(HttpHeaders.expiresHeader, value);

  @override
  DateTime? get ifModifiedSince => _date(HttpHeaders.ifModifiedSinceHeader);

  @override
  set ifModifiedSince(DateTime? value) =>
      _setDate(HttpHeaders.ifModifiedSinceHeader, value);

  @override
  String? get host => _host;

  @override
  set host(String? value) {
    _checkMutable();
    if (value == null) {
      _host = null;
      _port = null;
      _values.remove(HttpHeaders.hostHeader);
      return;
    }
    final parsed = _parseHostHeader(value);
    _host = parsed.host;
    if (parsed.port != null) {
      _port = parsed.port;
    }
    _writeHost();
  }

  @override
  int? get port => _port;

  @override
  set port(int? value) {
    _checkMutable();
    if (value != null && (value < 1 || value > 65535)) {
      throw RangeError.range(value, 1, 65535, 'port');
    }
    _port = value;
    _writeHost();
  }

  @override
  ContentType? get contentType {
    final text = value(HttpHeaders.contentTypeHeader);
    return text == null ? null : ContentType.parse(text);
  }

  @override
  set contentType(ContentType? value) {
    _checkMutable();
    if (value == null) {
      _values.remove(HttpHeaders.contentTypeHeader);
    } else {
      set(HttpHeaders.contentTypeHeader, value.toString());
    }
  }

  @override
  int get contentLength => _contentLength;

  @override
  set contentLength(int value) {
    _checkMutable();
    if (value < 0) {
      _contentLength = -1;
      _values.remove(HttpHeaders.contentLengthHeader);
      return;
    }
    _contentLength = value;
    _values[HttpHeaders.contentLengthHeader] = <String>['$value'];
    _chunked = false;
    _values.remove(HttpHeaders.transferEncodingHeader);
  }

  @override
  bool get chunkedTransferEncoding => _chunked;

  @override
  set chunkedTransferEncoding(bool value) {
    _checkMutable();
    _chunked = value;
    if (value) {
      _contentLength = -1;
      _values.remove(HttpHeaders.contentLengthHeader);
      _values[HttpHeaders.transferEncodingHeader] = <String>['chunked'];
    } else {
      _values.remove(HttpHeaders.transferEncodingHeader);
    }
  }

  @override
  bool get persistentConnection => _persistent;

  @override
  set persistentConnection(bool value) {
    _checkMutable();
    _persistent = value;
    _values[HttpHeaders.connectionHeader] = <String>[
      value ? 'keep-alive' : 'close',
    ];
  }

  @override
  String toString() => _values.entries
      .map(
        (entry) =>
            entry.value.map((value) => '${entry.key}: $value').join('\r\n'),
      )
      .join('\r\n');

  void _checkMutable() {
    if (_immutable) {
      throw const HttpException('HTTP headers are not mutable');
    }
  }

  void _resetDerivedState(String field) {
    switch (field) {
      case HttpHeaders.contentLengthHeader:
        _contentLength = -1;
      case HttpHeaders.transferEncodingHeader:
        _chunked = false;
      case HttpHeaders.connectionHeader:
        _persistent = true;
      case HttpHeaders.hostHeader:
        _host = null;
        _port = null;
    }
  }

  void _syncDerivedState(String field) {
    final values = _values[field];
    switch (field) {
      case HttpHeaders.contentLengthHeader:
        if (values == null || values.isEmpty) {
          _contentLength = -1;
        } else {
          final parsed = int.tryParse(values.last);
          _contentLength = parsed != null && parsed >= 0 ? parsed : -1;
        }
      case HttpHeaders.transferEncodingHeader:
        _chunked =
            values != null &&
            values.any((item) => item.toLowerCase().contains('chunked'));
      case HttpHeaders.connectionHeader:
        _persistent = true;
        if (values != null) {
          for (final item in values) {
            _applyConnectionDirectives(item);
          }
        }
      case HttpHeaders.hostHeader:
        if (values == null || values.isEmpty) {
          _host = null;
          _port = null;
        } else {
          final parsed = _parseHostHeader(values.last);
          _host = parsed.host;
          _port = parsed.port;
        }
    }
  }

  void _addAll(String field, Object value) {
    if (value is Iterable) {
      for (final item in value) {
        _add(field, item);
      }
      return;
    }
    _add(field, value);
  }

  void _add(String field, Object value) {
    final text = _text(value);
    switch (field) {
      case HttpHeaders.contentLengthHeader:
        final parsed = int.parse(text);
        if (parsed < 0) {
          throw FormatException('Invalid content-length: "$text"');
        }
        _contentLength = parsed;
        _values[field] = <String>['$parsed'];
        _chunked = false;
        _values.remove(HttpHeaders.transferEncodingHeader);
        return;
      case HttpHeaders.transferEncodingHeader:
        final isChunked = text.toLowerCase().contains('chunked');
        if (isChunked) {
          _chunked = true;
          _contentLength = -1;
          _values.remove(HttpHeaders.contentLengthHeader);
        }
      case HttpHeaders.connectionHeader:
        _applyConnectionDirectives(text);
      case HttpHeaders.hostHeader:
        final parsed = _parseHostHeader(text);
        _host = parsed.host;
        _port = parsed.port;
        _writeHost();
        return;
    }
    (_values[field] ??= <String>[]).add(text);
  }

  void _applyConnectionDirectives(String text) {
    for (final directive in text.split(',')) {
      switch (directive.trim().toLowerCase()) {
        case 'close':
          _persistent = false;
        case 'keep-alive':
          _persistent = true;
      }
    }
  }

  DateTime? _date(String field) {
    final text = value(field);
    return text == null ? null : HttpDate.parse(text);
  }

  void _setDate(String field, DateTime? value) {
    _checkMutable();
    if (value == null) {
      _values.remove(field);
    } else {
      _values[field] = <String>[HttpDate.format(value)];
    }
  }

  void _writeHost() {
    final host = _host;
    if (host == null) {
      _values.remove(HttpHeaders.hostHeader);
      return;
    }
    final formattedHost = host.contains(':') && !host.startsWith('[')
        ? '[$host]'
        : host;
    _values[HttpHeaders.hostHeader] = <String>[
      _port == null || _port == 80 ? formattedHost : '$formattedHost:$_port',
    ];
  }

  static ({String host, int? port}) _parseHostHeader(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Host header cannot be empty.');
    }
    if (trimmed.startsWith('[')) {
      final closeIndex = trimmed.indexOf(']');
      if (closeIndex <= 1) {
        throw FormatException('Invalid IPv6 host header: "$raw"');
      }
      final host = trimmed.substring(0, closeIndex + 1);
      final remainder = trimmed.substring(closeIndex + 1);
      if (remainder.isEmpty) {
        return (host: host, port: null);
      }
      if (!remainder.startsWith(':')) {
        throw FormatException('Invalid host header: "$raw"');
      }
      return (host: host, port: _parsePort(remainder.substring(1), raw));
    }
    final colonIndex = trimmed.indexOf(':');
    if (colonIndex == -1) {
      return (host: trimmed, port: null);
    }
    if (trimmed.indexOf(':', colonIndex + 1) != -1) {
      return (host: '[$trimmed]', port: null);
    }
    return (
      host: trimmed.substring(0, colonIndex),
      port: _parsePort(trimmed.substring(colonIndex + 1), raw),
    );
  }

  static int _parsePort(String rawPort, String rawHost) {
    final port = int.tryParse(rawPort);
    if (port == null || port < 1 || port > 65535) {
      throw FormatException('Invalid port in host header: "$rawHost"');
    }
    return port;
  }

  static String _fieldName(String name) {
    if (!_namePattern.hasMatch(name)) {
      throw FormatException('Invalid HTTP header field name: "$name"', name);
    }
    return name.toLowerCase();
  }

  static String _text(Object value) {
    final text = value is DateTime
        ? HttpDate.format(value)
        : value is String
        ? value
        : value.toString();
    if (_controlPattern.hasMatch(text)) {
      throw FormatException('Invalid HTTP header field value: "$text"', text);
    }
    return text;
  }
}

/// Copies a header map from [CockpitWorldHttpRule.headers] into mutable
/// [CockpitHttpWorldHeaders] using the exact lowercase contract.
CockpitHttpWorldHeaders buildWorldRuleResponseHeaders(
  CockpitWorldHttpRule rule, {
  required int? bodyLength,
}) {
  final headers = CockpitHttpWorldHeaders.of(rule.headers);
  final implicitContentType = rule.mode == CockpitWorldHttpMode.sse
      ? 'text/event-stream; charset=utf-8'
      : rule.implicitContentType;
  if (implicitContentType != null &&
      headers.value(HttpHeaders.contentTypeHeader) == null) {
    headers.set(HttpHeaders.contentTypeHeader, implicitContentType);
  }
  final isNoBodyStatus =
      rule.status == HttpStatus.noContent ||
      rule.status == HttpStatus.notModified;
  if (rule.mode != CockpitWorldHttpMode.sse &&
      !isNoBodyStatus &&
      bodyLength != null) {
    headers.contentLength = bodyLength;
  }
  return headers;
}
