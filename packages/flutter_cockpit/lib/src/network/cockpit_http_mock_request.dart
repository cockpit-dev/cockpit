import 'dart:convert';
import 'dart:io';

import '../mock/cockpit_mock_http_rule.dart';
import 'cockpit_http_mock_headers.dart';
import 'cockpit_http_mock_response.dart';

/// Opens the next hop of a redirected request.
///
/// The returned request is already routed to a mock rule or to the network.
/// [redirects] lists the hops followed so far, oldest first.
typedef CockpitHttpMockHopOpener =
    Future<HttpClientRequest> Function(
      String method,
      Uri uri,
      List<RedirectInfo> redirects,
    );

/// The [HttpClientRequest] a mock rule answers in place of the network.
///
/// The application uses it like any other request. It accepts whatever body
/// is written and discards it, because neither a mock rule nor a dart:io
/// redirect ever reads it. [close] answers with the rule's response and
/// follows a mocked redirect the way dart:io follows a real one.
final class CockpitHttpMockRequest implements HttpClientRequest {
  CockpitHttpMockRequest({
    required this.method,
    required this.uri,
    required this.rule,
    required CockpitHttpMockHopOpener open,
    required void Function(String ruleId) answered,
    this.redirects = const <RedirectInfo>[],
  }) : _open = open,
       _answered = answered;

  /// Headers a redirect leaves behind: the hop resets the body framing.
  static const Set<String> _framingHeaders = <String>{
    HttpHeaders.contentLengthHeader,
    HttpHeaders.transferEncodingHeader,
  };

  /// Headers dart:io only carries across a redirect that keeps the origin.
  static const Set<String> _sensitiveHeaders = <String>{
    HttpHeaders.authorizationHeader,
    HttpHeaders.proxyAuthorizationHeader,
    'cookie',
    'cookie2',
    'www-authenticate',
    'proxy-authenticate',
  };

  @override
  final String method;
  @override
  final Uri uri;
  final CockpitMockHttpRule rule;
  final CockpitHttpMockHopOpener _open;
  final void Function(String ruleId) _answered;

  /// Redirects followed before this request was opened.
  final List<RedirectInfo> redirects;

  /// Mocked hops a handover to the network passed on, oldest first.
  final List<RedirectInfo> networkRedirects = <RedirectInfo>[];

  @override
  final CockpitMockHttpHeaders headers = CockpitMockHttpHeaders();
  @override
  bool followRedirects = true;
  @override
  int maxRedirects = 5;
  @override
  bool persistentConnection = true;
  @override
  final List<Cookie> cookies = <Cookie>[];
  Encoding _encoding = utf8;
  bool _bufferOutput = true;
  Future<HttpClientResponse>? _completion;
  Object? _abortError;

  @override
  Encoding get encoding => _encoding;

  @override
  set encoding(Encoding value) => _encoding = value;

  @override
  bool get bufferOutput => _bufferOutput;

  @override
  set bufferOutput(bool value) => _bufferOutput = value;

  /// A mocked request has no connection to describe.
  @override
  HttpConnectionInfo? get connectionInfo => null;

  @override
  int get contentLength => headers.contentLength;

  @override
  set contentLength(int value) => headers.contentLength = value;

  @override
  Future<HttpClientResponse> get done => _completion ??= _respond();

  @override
  Future<HttpClientResponse> close() => _completion ??= _respond();

  @override
  void add(List<int> data) {}

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future<void> addStream(Stream<List<int>> stream) => stream.drain<void>();

  @override
  void write(Object? object) {}

  @override
  void writeAll(Iterable<Object?> objects, [String separator = '']) {}

  @override
  void writeCharCode(int charCode) {}

  @override
  void writeln([Object? object = '']) {}

  @override
  Future<void> flush() async {}

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {
    _abortError ??= exception ?? Exception('Request aborted');
  }

  Future<HttpClientResponse> _respond() async {
    _answered(rule.id);
    if (rule.delayMs > 0) {
      await Future<void>.delayed(Duration(milliseconds: rule.delayMs));
    }
    final abortError = _abortError;
    if (abortError != null) {
      throw abortError;
    }
    final response = CockpitHttpMockResponse(
      rule: rule,
      requestMethod: method,
      redirects: redirects,
      follow: _follow,
    );
    if (!followRedirects || !response.isRedirect) {
      return response;
    }
    if (redirects.length >= maxRedirects) {
      throw RedirectException('Redirect limit exceeded', response.redirects);
    }
    return _follow(response);
  }

  /// Follows [response] the way dart:io does: a 303 answers a POST with a GET,
  /// the headers carry over, and the body is dropped.
  Future<HttpClientResponse> _follow(
    CockpitHttpMockResponse response, {
    String? method,
    Uri? url,
    bool? followLoops,
  }) async {
    final nextMethod =
        method ??
        (response.statusCode == HttpStatus.seeOther && this.method == 'POST'
            ? 'GET'
            : this.method);
    final target = url ?? _locationOf(response);
    if (followLoops != true) {
      for (final redirect in response.redirects) {
        if (redirect.location == target) {
          throw RedirectException('Redirect loop detected', response.redirects);
        }
      }
    }
    final hops = <RedirectInfo>[
      ...response.redirects,
      _MockRedirectInfo(response.statusCode, nextMethod, target),
    ];
    final resolved = uri.resolveUri(target);
    final request = await _open(nextMethod, resolved, hops);
    request
      ..followRedirects = followRedirects
      ..maxRedirects = maxRedirects;
    _copyHeadersTo(request, resolved);
    if (request is! CockpitHttpMockRequest) {
      networkRedirects
        ..clear()
        ..addAll(hops);
    }
    return request.close();
  }

  Uri _locationOf(CockpitHttpMockResponse response) {
    final location = response.headers.value(HttpHeaders.locationHeader);
    if (location == null) {
      throw RedirectException(
        'Server response has no Location header for redirect',
        response.redirects,
      );
    }
    return Uri.parse(location);
  }

  /// Sensitive headers only survive a redirect that keeps the origin.
  void _copyHeadersTo(HttpClientRequest request, Uri target) {
    final keepsOrigin =
        uri.isScheme(target.scheme) &&
        uri.host == target.host &&
        uri.port == target.port;
    headers.forEach((name, values) {
      if (_framingHeaders.contains(name) || request.headers[name] != null) {
        return;
      }
      if (!keepsOrigin && _sensitiveHeaders.contains(name)) {
        return;
      }
      request.headers.set(name, values);
    });
    request.headers.chunkedTransferEncoding = false;
    request.contentLength = 0;
  }
}

/// [RedirectInfo] is abstract in dart:io; this is the record a hop carries.
final class _MockRedirectInfo implements RedirectInfo {
  const _MockRedirectInfo(this.statusCode, this.method, this.location);

  @override
  final int statusCode;
  @override
  final String method;
  @override
  final Uri location;

  @override
  String toString() => '$statusCode $method $location';
}
