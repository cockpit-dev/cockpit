import 'dart:io';

/// Header storage for requests and responses that never touch a socket.
///
/// It keeps the [HttpHeaders] contract applications rely on: header names
/// match case-insensitively, and the typed accessors stay in sync with the
/// `content-length`, `content-type`, `date`, and `connection` headers.
final class CockpitMockHttpHeaders implements HttpHeaders {
  /// Creates empty headers.
  CockpitMockHttpHeaders();

  /// Creates headers holding [values], keyed by lowercase name.
  CockpitMockHttpHeaders.of(Map<String, String> values) {
    for (final entry in values.entries) {
      set(entry.key, entry.value);
    }
  }

  static final RegExp _namePattern = RegExp(r"^[!#$%&'*+.^_`|~0-9A-Za-z-]+$");
  static final RegExp _controlPattern = RegExp(
    r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]',
  );

  final Map<String, List<String>> _values = <String, List<String>>{};
  final Set<String> _noFolding = <String>{};
  int _contentLength = -1;
  bool _chunked = false;
  bool _persistent = true;
  String? _host;
  int? _port;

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
    _addAll(_fieldName(name), value);
  }

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    final field = _fieldName(name);
    _values.remove(field);
    if (field == HttpHeaders.contentLengthHeader) {
      _contentLength = -1;
    }
    if (field == HttpHeaders.transferEncodingHeader) {
      _chunked = false;
    }
    _addAll(field, value);
  }

  @override
  void remove(String name, Object value) {
    final field = _fieldName(name);
    final values = _values[field];
    if (values == null) {
      return;
    }
    values.remove(_text(value));
    if (values.isEmpty) {
      _values.remove(field);
    }
    if (field == HttpHeaders.contentLengthHeader) {
      _contentLength = -1;
    }
    if (field == HttpHeaders.transferEncodingHeader) {
      _chunked = false;
    }
  }

  @override
  void removeAll(String name) {
    final field = _fieldName(name);
    _values.remove(field);
    if (field == HttpHeaders.contentLengthHeader) {
      _contentLength = -1;
    }
    if (field == HttpHeaders.transferEncodingHeader) {
      _chunked = false;
    }
  }

  @override
  void forEach(void Function(String name, List<String> values) action) {
    for (final entry in _values.entries) {
      action(entry.key, List<String>.unmodifiable(entry.value));
    }
  }

  @override
  void noFolding(String name) {
    _noFolding.add(_fieldName(name));
  }

  @override
  void clear() {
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
    _host = value;
    _writeHost();
  }

  @override
  int? get port => _port;

  @override
  set port(int? value) {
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
    if (value <= 0) {
      _contentLength = -1;
      _values.remove(HttpHeaders.contentLengthHeader);
      return;
    }
    _contentLength = value;
    _values[HttpHeaders.contentLengthHeader] = <String>['$value'];
  }

  @override
  bool get chunkedTransferEncoding => _chunked;

  @override
  set chunkedTransferEncoding(bool value) {
    _chunked = value;
    if (value) {
      set(HttpHeaders.transferEncodingHeader, 'chunked');
    } else {
      _values.remove(HttpHeaders.transferEncodingHeader);
    }
  }

  @override
  bool get persistentConnection => _persistent;

  @override
  set persistentConnection(bool value) {
    _persistent = value;
    _values[HttpHeaders.connectionHeader] = <String>[
      value ? 'keep-alive' : 'close',
    ];
    _writeHost();
  }

  @override
  String toString() => _values.entries
      .map(
        (entry) =>
            entry.value.map((value) => '${entry.key}: $value').join('\r\n'),
      )
      .join('\r\n');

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
        _contentLength = int.parse(text);
      case HttpHeaders.transferEncodingHeader:
        _chunked = text.toLowerCase().contains('chunked');
      case HttpHeaders.connectionHeader:
        for (final directive in text.split(',')) {
          switch (directive.trim().toLowerCase()) {
            case 'close':
              _persistent = false;
            case 'keep-alive':
              _persistent = true;
          }
        }
      case HttpHeaders.hostHeader:
        _host = text;
        _writeHost();
        return;
    }
    (_values[field] ??= <String>[]).add(text);
  }

  DateTime? _date(String field) {
    final text = value(field);
    return text == null ? null : HttpDate.parse(text);
  }

  void _setDate(String field, DateTime? value) {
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
    } else {
      _values[HttpHeaders.hostHeader] = <String>[
        _port == null || _port == 80 ? host : '$host:$_port',
      ];
    }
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
    if (text.contains('\r') ||
        text.contains('\n') ||
        _controlPattern.hasMatch(text)) {
      throw FormatException('Invalid HTTP header field value: "$text"', text);
    }
    return text;
  }
}
