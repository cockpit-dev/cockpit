import 'dart:convert';

final class CockpitNetworkRedactor {
  /// Creates a CockpitNetworkRedactor.
  const CockpitNetworkRedactor();

  static const String masked = '********';

  static final RegExp _quotedInlineCredential = RegExp(
    r'''((?:authorization|password|passwd|pwd|secret|token|api[-_ ]?key|access[-_ ]?key|private[-_ ]?key|authorization[-_ ]?code|credential|signature|csrf|xsrf)\s*["']?\s*[=:]\s*)(["'])((?:\\.|(?!\2)[^\r\n])*)(\2|(?=\r|\n)|$)''',
    caseSensitive: false,
  );
  static final RegExp _inlineCredential = RegExp(
    r'''((?:bearer|basic)\s+|(?:authorization|password|passwd|pwd|secret|token|api[-_ ]?key|access[-_ ]?key|private[-_ ]?key|authorization[-_ ]?code|credential|signature|csrf|xsrf)\s*["']?\s*[=:]\s*["']?)([^"'\s,;&]+)''',
    caseSensitive: false,
  );
  static final RegExp _quotedCookieCredential = RegExp(
    r'''(cookie\s*["']?\s*[=:]\s*)(["'])([^"'\r\n]*)\2''',
    caseSensitive: false,
  );
  static final RegExp _cookieCredential = RegExp(
    r'''(cookie\s*[=:]\s*)([^\r\n"']+)''',
    caseSensitive: false,
  );
  static final RegExp _privateKey = RegExp(
    r'-----BEGIN [^-\r\n]*PRIVATE KEY-----[\s\S]*?(?:-----END [^-\r\n]*PRIVATE KEY-----|$)',
    caseSensitive: false,
  );
  static final RegExp _urlUserInfo = RegExp(
    r'((?:https?|wss?)://)[^/@\s:]+:[^/@\s]+@',
    caseSensitive: false,
  );

  String headerValue(String name, String value) {
    final normalized = _normalizedName(name);
    if (!isSensitiveName(name)) return text(value);
    if (normalized.endsWith('authorization')) {
      final match = RegExp(
        r'^\s*([A-Za-z][A-Za-z0-9._~-]{0,31})\s+\S',
      ).firstMatch(value);
      return match == null ? masked : '${match.group(1)} $masked';
    }
    if (normalized.endsWith('setcookie')) {
      final name = _cookieName(value);
      return name == null ? masked : '$name=$masked';
    }
    if (normalized.endsWith('cookie')) {
      final cookies = <String>[];
      for (final part in value.split(';')) {
        final name = _cookieName(part);
        if (name == null) return masked;
        cookies.add('$name=$masked');
      }
      return cookies.isEmpty ? masked : cookies.join('; ');
    }
    return masked;
  }

  Map<String, String> headers(Map<Object?, Object?> values) {
    return Map<String, String>.unmodifiable(<String, String>{
      for (final entry in values.entries)
        if (entry.key case final String key)
          key: headerValue(key, _headerText(entry.value)),
    });
  }

  String? contentType(Map<String, String> headers) {
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == 'content-type') return entry.value;
    }
    return null;
  }

  Uri uri(Uri value) {
    var result = value;
    if (result.userInfo.isNotEmpty) {
      result = result.replace(userInfo: Uri.encodeComponent(masked));
    }
    if (result.query.isNotEmpty) {
      result = result.replace(
        queryParameters: <String, Object?>{
          for (final entry in result.queryParametersAll.entries)
            entry.key: isSensitiveName(entry.key)
                ? <String>[for (final _ in entry.value) masked]
                : <String>[for (final item in entry.value) text(item)],
        },
      );
    }
    if (result.fragment.isNotEmpty) {
      result = result.replace(fragment: text(result.fragment));
    }
    return result;
  }

  String body(String value, {String? contentType}) {
    final mediaType = contentType?.split(';').first.trim().toLowerCase();
    if (mediaType?.startsWith('multipart/') == true) return masked;

    final trimmed = value.trimLeft();
    if (mediaType?.contains('json') == true ||
        trimmed.startsWith('{') ||
        trimmed.startsWith('[')) {
      final redactedJson = _redactJsonText(value);
      if (redactedJson != null) return redactedJson;
    }
    if (mediaType == 'application/x-www-form-urlencoded') {
      try {
        final parameters = Uri(query: value).queryParametersAll;
        return Uri(
          queryParameters: <String, Object?>{
            for (final entry in parameters.entries)
              entry.key: isSensitiveName(entry.key)
                  ? <String>[for (final _ in entry.value) masked]
                  : <String>[for (final item in entry.value) text(item)],
          },
        ).query;
      } on FormatException {
        // A partial form still receives the textual pass below.
      }
    }
    return text(value);
  }

  String text(String value) => value
      .replaceAll(_privateKey, masked)
      .replaceAllMapped(_urlUserInfo, (match) => '${match.group(1)}$masked@')
      .replaceAllMapped(
        _quotedCookieCredential,
        (match) => '${match.group(1)}${match.group(2)}$masked${match.group(2)}',
      )
      .replaceAllMapped(
        _cookieCredential,
        (match) => '${match.group(1)}$masked',
      )
      .replaceAllMapped(
        _quotedInlineCredential,
        (match) => '${match.group(1)}${match.group(2)}$masked${match.group(4)}',
      )
      .replaceAllMapped(
        _inlineCredential,
        (match) => '${match.group(1)}$masked',
      );

  bool isSensitiveName(String name) {
    final normalized = _normalizedName(name);
    // Bare "key" and "code" are deliberately excluded: they name ordinary
    // data (map keys, country or status codes) far more often than
    // credentials. Only high-confidence compound names are masked.
    return normalized.endsWith('authorization') ||
        normalized.endsWith('cookie') ||
        normalized.endsWith('apikey') ||
        normalized.endsWith('privatekey') ||
        normalized.endsWith('accesskey') ||
        normalized.endsWith('authorizationcode') ||
        normalized.endsWith('signature') ||
        normalized == 'bearer' ||
        normalized == 'sig' ||
        normalized == 'hmac' ||
        normalized == 'csrf' ||
        normalized == 'xsrf' ||
        normalized == 'pwd' ||
        normalized.contains('password') ||
        normalized.contains('passwd') ||
        normalized.contains('secret') ||
        normalized.contains('token') ||
        normalized.contains('credential');
  }

  String _normalizedName(String name) =>
      name.replaceAll(RegExp('[^A-Za-z0-9]'), '').toLowerCase();

  String? _cookieName(String value) {
    final separator = value.indexOf('=');
    if (separator <= 0) return null;
    final name = value.substring(0, separator).trim();
    return name.isNotEmpty &&
            !name.contains(RegExp(r'[\x00-\x20\x7f()<>@,;:\\"/\[\]?={}]'))
        ? name
        : null;
  }

  String _headerText(Object? value) => switch (value) {
    Iterable<Object?>() => value.map(_headerText).join(', '),
    _ => '${value ?? ''}',
  };

  String? _redactJsonText(String source) {
    final scanner = _JsonRedactorScanner(source, this);
    try {
      final output = scanner.redact();
      scanner.skipWhitespace();
      if (!scanner.isDone) return null;
      return output;
    } on FormatException {
      return null;
    }
  }
}

/// Performs in-place JSON redaction without decoding/re-encoding untouched
/// tokens, preserving key order, whitespace, escapes, and numeric precision.
final class _JsonRedactorScanner {
  _JsonRedactorScanner(this.source, this.redactor);

  static const int _maxDepth = 32;
  static final String _quotedMask = jsonEncode(CockpitNetworkRedactor.masked);

  final String source;
  final CockpitNetworkRedactor redactor;
  int _offset = 0;

  bool get isDone => _offset >= source.length;

  String redact() {
    final buffer = StringBuffer();
    skipWhitespace(copyTo: buffer);
    _writeValue(buffer, depth: 0, redactValue: false);
    skipWhitespace(copyTo: buffer);
    return buffer.toString();
  }

  void skipWhitespace({StringBuffer? copyTo}) {
    final start = _offset;
    while (_offset < source.length) {
      switch (source.codeUnitAt(_offset)) {
        case 0x20 || 0x09 || 0x0a || 0x0d:
          _offset += 1;
        default:
          if (copyTo != null && _offset > start) {
            copyTo.write(source.substring(start, _offset));
          }
          return;
      }
    }
    if (copyTo != null && _offset > start) {
      copyTo.write(source.substring(start, _offset));
    }
  }

  void _writeValue(
    StringBuffer out, {
    required int depth,
    required bool redactValue,
  }) {
    if (isDone) throw const FormatException('Unexpected end of JSON.');
    if (redactValue || depth >= _maxDepth) {
      _skipValue();
      out.write(_quotedMask);
      return;
    }
    final code = source.codeUnitAt(_offset);
    switch (code) {
      case 0x7b: // {
        _writeObject(out, depth: depth + 1);
      case 0x5b: // [
        _writeArray(out, depth: depth + 1);
      case 0x22: // "
        final start = _offset;
        final decoded = _readString();
        final redacted = redactor.text(decoded);
        out.write(
          redacted == decoded
              ? source.substring(start, _offset)
              : jsonEncode(redacted),
        );
      default:
        final start = _offset;
        _skipPrimitive();
        out.write(source.substring(start, _offset));
    }
  }

  void _writeObject(StringBuffer out, {required int depth}) {
    _expect(0x7b);
    out.writeCharCode(0x7b);
    skipWhitespace(copyTo: out);
    if (_tryConsume(0x7d)) {
      out.writeCharCode(0x7d);
      return;
    }
    while (true) {
      skipWhitespace(copyTo: out);
      final keyStart = _offset;
      final key = _readString();
      out.write(source.substring(keyStart, _offset));
      skipWhitespace(copyTo: out);
      _expect(0x3a); // :
      out.writeCharCode(0x3a);
      skipWhitespace(copyTo: out);
      _writeValue(
        out,
        depth: depth,
        redactValue: redactor.isSensitiveName(key),
      );
      skipWhitespace(copyTo: out);
      if (_tryConsume(0x2c)) {
        out.writeCharCode(0x2c);
        continue;
      }
      _expect(0x7d);
      out.writeCharCode(0x7d);
      return;
    }
  }

  void _writeArray(StringBuffer out, {required int depth}) {
    _expect(0x5b);
    out.writeCharCode(0x5b);
    skipWhitespace(copyTo: out);
    if (_tryConsume(0x5d)) {
      out.writeCharCode(0x5d);
      return;
    }
    while (true) {
      skipWhitespace(copyTo: out);
      _writeValue(out, depth: depth, redactValue: false);
      skipWhitespace(copyTo: out);
      if (_tryConsume(0x2c)) {
        out.writeCharCode(0x2c);
        continue;
      }
      _expect(0x5d);
      out.writeCharCode(0x5d);
      return;
    }
  }

  void _skipValue() {
    skipWhitespace();
    if (isDone) throw const FormatException('Unexpected end of JSON.');
    final stack = <int>[];
    do {
      skipWhitespace();
      if (isDone) throw const FormatException('Unexpected end of JSON.');
      final code = source.codeUnitAt(_offset);
      if (code == 0x7b) {
        _offset += 1;
        skipWhitespace();
        if (!_tryConsume(0x7d)) {
          stack.add(0x7d);
          _readString();
          skipWhitespace();
          _expect(0x3a);
          continue;
        }
      } else if (code == 0x5b) {
        _offset += 1;
        skipWhitespace();
        if (!_tryConsume(0x5d)) {
          stack.add(0x5d);
          continue;
        }
      } else if (code == 0x22) {
        _readString();
      } else {
        _skipPrimitive();
      }
      while (stack.isNotEmpty) {
        skipWhitespace();
        if (_tryConsume(0x2c)) {
          if (stack.last == 0x7d) {
            skipWhitespace();
            _readString();
            skipWhitespace();
            _expect(0x3a);
          }
          break;
        }
        _expect(stack.removeLast());
      }
    } while (stack.isNotEmpty);
  }

  String _readString() {
    final start = _offset;
    _expect(0x22);
    while (_offset < source.length) {
      final code = source.codeUnitAt(_offset++);
      if (code == 0x5c) {
        if (_offset >= source.length) {
          throw const FormatException('Unterminated escape sequence.');
        }
        _offset += 1;
      } else if (code == 0x22) {
        return jsonDecode(source.substring(start, _offset)) as String;
      }
    }
    throw const FormatException('Unterminated JSON string.');
  }

  void _skipPrimitive() {
    final start = _offset;
    while (_offset < source.length) {
      switch (source.codeUnitAt(_offset)) {
        case 0x20 || 0x09 || 0x0a || 0x0d || 0x2c || 0x5d || 0x7d:
          final token = source.substring(start, _offset);
          jsonDecode(token);
          return;
        default:
          _offset += 1;
      }
    }
    final token = source.substring(start, _offset);
    jsonDecode(token);
  }

  bool _tryConsume(int code) {
    if (_offset < source.length && source.codeUnitAt(_offset) == code) {
      _offset += 1;
      return true;
    }
    return false;
  }

  void _expect(int code) {
    if (!_tryConsume(code)) {
      throw FormatException('Unexpected JSON token at offset $_offset.');
    }
  }
}
