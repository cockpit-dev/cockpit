import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../mock/cockpit_mock_http_rule.dart';
import 'cockpit_http_mock_headers.dart';

/// Moves a redirected response on to its next hop.
///
/// [method], [url], and [followLoops] carry the arguments of
/// [HttpClientResponse.redirect].
typedef CockpitHttpMockRedirectFollower =
    Future<HttpClientResponse> Function(
      CockpitHttpMockResponse response, {
      String? method,
      Uri? url,
      bool? followLoops,
    });

/// The [HttpClientResponse] a mock rule answers with.
final class CockpitHttpMockResponse extends Stream<List<int>>
    implements HttpClientResponse {
  CockpitHttpMockResponse({
    required this.rule,
    required this.requestMethod,
    this.redirects = const <RedirectInfo>[],
    required CockpitHttpMockRedirectFollower follow,
  }) : _follow = follow;

  final CockpitMockHttpRule rule;
  final String requestMethod;
  final CockpitHttpMockRedirectFollower _follow;
  Uint8List? _bytes;
  CockpitMockHttpHeaders? _headers;

  /// Redirects followed before this response, oldest first.
  @override
  final List<RedirectInfo> redirects;

  Uint8List get _body =>
      _bytes ??= Uint8List.fromList(utf8.encode(rule.encodedBody));

  /// The rule's headers plus the framing a real server adds for the body.
  /// A 304 never carries a body length, as a real server omits it.
  @override
  CockpitMockHttpHeaders get headers {
    final existing = _headers;
    if (existing != null) {
      return existing;
    }
    final headers = CockpitMockHttpHeaders.of(rule.headers);
    final contentType = rule.implicitContentType;
    if (contentType != null &&
        headers.value(HttpHeaders.contentTypeHeader) == null) {
      headers.set(HttpHeaders.contentTypeHeader, contentType);
    }
    if (rule.status != HttpStatus.notModified) {
      headers.set(HttpHeaders.contentLengthHeader, '${_body.length}');
    }
    return _headers = headers;
  }

  @override
  int get statusCode => rule.status;

  @override
  String get reasonPhrase => _reasonPhrases[rule.status] ?? '';

  @override
  int get contentLength => headers.contentLength;

  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  /// Mirrors dart:io, which only redirects GET and HEAD on every redirect
  /// status and POST on 303.
  @override
  bool get isRedirect => switch (requestMethod) {
    'GET' ||
    'HEAD' => const <int>{301, 302, 303, 307, 308}.contains(rule.status),
    'POST' => rule.status == HttpStatus.seeOther,
    _ => false,
  };

  @override
  bool get persistentConnection => true;

  @override
  X509Certificate? get certificate => null;

  @override
  HttpConnectionInfo? get connectionInfo => null;

  @override
  List<Cookie> get cookies => <Cookie>[
    for (final value
        in headers[HttpHeaders.setCookieHeader] ?? const <String>[])
      Cookie.fromSetCookieValue(value),
  ];

  /// The body as one chunk. A HEAD request receives the headers alone.
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    final chunks = requestMethod == 'HEAD' || _body.isEmpty
        ? const <List<int>>[]
        : <List<int>>[_body];
    return Stream<List<int>>.fromIterable(chunks).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  Future<HttpClientResponse> redirect([
    String? method,
    Uri? url,
    bool? followLoops,
  ]) => _follow(this, method: method, url: url, followLoops: followLoops);

  @override
  Future<Socket> detachSocket() async {
    throw UnsupportedError('A mocked response has no socket to detach.');
  }
}

const Map<int, String> _reasonPhrases = <int, String>{
  200: 'OK',
  201: 'Created',
  202: 'Accepted',
  203: 'Non-Authoritative Information',
  204: 'No Content',
  205: 'Reset Content',
  206: 'Partial Content',
  300: 'Multiple Choices',
  301: 'Moved Permanently',
  302: 'Found',
  303: 'See Other',
  304: 'Not Modified',
  305: 'Use Proxy',
  307: 'Temporary Redirect',
  308: 'Permanent Redirect',
  400: 'Bad Request',
  401: 'Unauthorized',
  402: 'Payment Required',
  403: 'Forbidden',
  404: 'Not Found',
  405: 'Method Not Allowed',
  406: 'Not Acceptable',
  407: 'Proxy Authentication Required',
  408: 'Request Timeout',
  409: 'Conflict',
  410: 'Gone',
  411: 'Length Required',
  412: 'Precondition Failed',
  413: 'Payload Too Large',
  414: 'URI Too Long',
  415: 'Unsupported Media Type',
  416: 'Range Not Satisfiable',
  417: 'Expectation Failed',
  418: "I'm a teapot",
  421: 'Misdirected Request',
  422: 'Unprocessable Entity',
  425: 'Too Early',
  426: 'Upgrade Required',
  428: 'Precondition Required',
  429: 'Too Many Requests',
  431: 'Request Header Fields Too Large',
  451: 'Unavailable For Legal Reasons',
  500: 'Internal Server Error',
  501: 'Not Implemented',
  502: 'Bad Gateway',
  503: 'Service Unavailable',
  504: 'Gateway Timeout',
  505: 'HTTP Version Not Supported',
  506: 'Variant Also Negotiates',
  507: 'Insufficient Storage',
  508: 'Loop Detected',
  510: 'Not Extended',
  511: 'Network Authentication Required',
};
