import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cockpit_protocol/cockpit_protocol.dart';

import 'cockpit_http_world_headers.dart';

/// Moves a redirected response on to its next hop.
typedef CockpitHttpWorldRedirectFollower =
    Future<HttpClientResponse> Function(
      CockpitHttpWorldResponse response, {
      String? method,
      Uri? url,
      bool? followLoops,
    });

/// Synthetic [HttpClientResponse] returned by `respond`, `patch`, and `sse`
/// world rules.
///
/// Guarantees a strict single-subscription body stream, immutable response
/// headers, omitted `Content-Length` on 204/304, and cancellable SSE timers.
final class CockpitHttpWorldResponse extends Stream<List<int>>
    implements HttpClientResponse {
  CockpitHttpWorldResponse.bytes({
    required this.statusCode,
    required this.requestMethod,
    required CockpitHttpWorldHeaders headers,
    required Uint8List body,
    required CockpitHttpWorldRedirectFollower follow,
    this.redirects = const <RedirectInfo>[],
    String? reasonPhrase,
  }) : _headers = headers..freeze(),
       _body = body,
       _sseEvents = null,
       _follow = follow,
       _reasonPhrase = reasonPhrase ?? _reasonPhrases[statusCode] ?? '';

  CockpitHttpWorldResponse.sse({
    required this.statusCode,
    required this.requestMethod,
    required CockpitHttpWorldHeaders headers,
    required List<CockpitWorldSseEvent> events,
    required CockpitHttpWorldRedirectFollower follow,
    this.redirects = const <RedirectInfo>[],
    String? reasonPhrase,
  }) : _headers = headers..freeze(),
       _body = null,
       _sseEvents = events,
       _follow = follow,
       _reasonPhrase = reasonPhrase ?? _reasonPhrases[statusCode] ?? '';

  @override
  final int statusCode;
  final String requestMethod;
  final CockpitHttpWorldHeaders _headers;
  final Uint8List? _body;
  final List<CockpitWorldSseEvent>? _sseEvents;
  final CockpitHttpWorldRedirectFollower _follow;
  final String _reasonPhrase;

  bool _listened = false;
  Timer? _activeSseTimer;
  StreamController<List<int>>? _sseController;
  bool _cancelled = false;
  bool _streamClosed = false;
  Object? _cancelError;
  StackTrace? _cancelStackTrace;
  final List<void Function()> _onStreamClosedCallbacks = <void Function()>[];

  /// Registers [callback] to run once when this SSE stream ends or is
  /// cancelled. If the stream is already closed, [callback] runs immediately.
  void addOnStreamClosed(void Function() callback) {
    if (_streamClosed) {
      callback();
      return;
    }
    _onStreamClosedCallbacks.add(callback);
  }

  /// Whether this SSE stream has already ended or been cancelled.
  bool get isStreamClosed => _streamClosed;

  /// Whether this response represents a potentially long-lived SSE stream.
  bool get isSseStream =>
      _sseEvents != null &&
      requestMethod != 'HEAD' &&
      statusCode != HttpStatus.noContent &&
      statusCode != HttpStatus.notModified;

  @override
  final List<RedirectInfo> redirects;

  @override
  CockpitHttpWorldHeaders get headers => _headers;

  @override
  String get reasonPhrase => _reasonPhrase;

  @override
  int get contentLength => _headers.contentLength;

  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  /// Mirrors `dart:io`: redirects GET/HEAD on 301/302/303/307/308 and POST on
  /// 303.
  @override
  bool get isRedirect => switch (requestMethod) {
    'GET' ||
    'HEAD' => const <int>{301, 302, 303, 307, 308}.contains(statusCode),
    'POST' => statusCode == HttpStatus.seeOther,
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
        in _headers[HttpHeaders.setCookieHeader] ?? const <String>[])
      Cookie.fromSetCookieValue(value),
  ];

  /// Cancels any active SSE timer and terminates the stream immediately.
  void cancelStream([Object? error, StackTrace? stackTrace]) {
    _cancelled = true;
    _cancelError ??= error;
    _cancelStackTrace ??= stackTrace;
    _activeSseTimer?.cancel();
    _activeSseTimer = null;
    _notifyStreamClosed();
    final controller = _sseController;
    if (controller != null && !controller.isClosed) {
      if (error != null) {
        controller.addError(error, stackTrace);
      }
      unawaited(controller.close());
    }
  }

  void _notifyStreamClosed() {
    if (_streamClosed) {
      return;
    }
    _streamClosed = true;
    final callbacks = List<void Function()>.of(_onStreamClosedCallbacks);
    _onStreamClosedCallbacks.clear();
    for (final callback in callbacks) {
      callback();
    }
  }

  /// Strict single-subscription response body stream.
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    if (_listened) {
      throw StateError('Stream has already been listened to.');
    }
    _listened = true;

    final isNoBody =
        requestMethod == 'HEAD' ||
        statusCode == HttpStatus.noContent ||
        statusCode == HttpStatus.notModified;
    final sseEvents = _sseEvents;
    if (sseEvents != null && !isNoBody) {
      return _listenSse(
        sseEvents,
        onData: onData,
        onError: onError,
        onDone: onDone,
        cancelOnError: cancelOnError,
      );
    }

    final body = _body;
    final chunks = isNoBody || body == null || body.isEmpty
        ? const <List<int>>[]
        : <List<int>>[body];
    return Stream<List<int>>.fromIterable(chunks).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  StreamSubscription<List<int>> _listenSse(
    List<CockpitWorldSseEvent> events, {
    void Function(List<int> event)? onData,
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    late final StreamController<List<int>> controller;
    controller = StreamController<List<int>>(
      onListen: () {
        if (_cancelled) {
          final error = _cancelError;
          if (error != null) {
            controller.addError(error, _cancelStackTrace);
          }
          unawaited(controller.close());
          _notifyStreamClosed();
          return;
        }
        _scheduleSseEvent(controller, events, 0);
      },
      onCancel: () {
        _cancelled = true;
        _activeSseTimer?.cancel();
        _activeSseTimer = null;
        _notifyStreamClosed();
      },
    );
    _sseController = controller;
    return controller.stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  void _scheduleSseEvent(
    StreamController<List<int>> controller,
    List<CockpitWorldSseEvent> events,
    int index,
  ) {
    if (_cancelled || controller.isClosed) {
      return;
    }
    if (index >= events.length) {
      _notifyStreamClosed();
      unawaited(controller.close());
      return;
    }
    final event = events[index];
    void emit() {
      if (_cancelled || controller.isClosed) {
        return;
      }
      controller.add(utf8.encode(_formatSseEvent(event)));
      _scheduleSseEvent(controller, events, index + 1);
    }

    if (event.delayMs <= 0) {
      scheduleMicrotask(emit);
      return;
    }
    _activeSseTimer = Timer(Duration(milliseconds: event.delayMs), () {
      _activeSseTimer = null;
      emit();
    });
  }

  static String _formatSseEvent(CockpitWorldSseEvent event) {
    final buffer = StringBuffer();
    if (event.id != null) {
      buffer.writeln('id: ${event.id}');
    }
    if (event.event != null) {
      buffer.writeln('event: ${event.event}');
    }
    for (final line in event.data.split('\n')) {
      buffer.writeln('data: $line');
    }
    buffer.writeln();
    return buffer.toString();
  }

  @override
  Future<HttpClientResponse> redirect([
    String? method,
    Uri? url,
    bool? followLoops,
  ]) => _follow(this, method: method, url: url, followLoops: followLoops);

  @override
  Future<Socket> detachSocket() async {
    throw UnsupportedError('A world response has no socket to detach.');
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
