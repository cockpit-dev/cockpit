import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cockpit_protocol/cockpit_protocol.dart';

import 'cockpit_http_world_headers.dart';
import 'cockpit_http_world_response.dart';
import 'cockpit_http_world_router.dart';
import 'cockpit_world_asset_store.dart';

/// Opens the next hop of a redirected request, routed to a world rule or real
/// network delegate.
typedef CockpitHttpWorldHopOpener =
    Future<HttpClientRequest> Function(
      String method,
      Uri uri,
      List<RedirectInfo> redirects,
      List<RedirectInfo> networkRedirects,
    );

/// Callback invoked when a rule atomically answers this request or hop.
typedef CockpitHttpWorldAnswerCallback =
    void Function(String worldName, String ruleId, String mode);

/// Synthetic [HttpClientRequest] handling `respond`, `abort`, `patch`, and
/// `sse` rules with full `dart:io` lifecycle semantics.
final class CockpitHttpWorldRequest implements HttpClientRequest {
  CockpitHttpWorldRequest({
    required String method,
    required this.uri,
    required this.worldName,
    required this.routed,
    required CockpitWorldAssetStore assets,
    required HttpClient delegate,
    required CockpitHttpWorldHopOpener openHop,
    required CockpitHttpWorldAnswerCallback answered,
    this.redirects = const <RedirectInfo>[],
    List<RedirectInfo>? networkRedirects,
    this.connectionTimeout,
    List<int>? initialBodyBytes,
    this.onWarning,
  }) : method = method.toUpperCase(),
       _assets = assets,
       _delegate = delegate,
       _openHop = openHop,
       _answered = answered,
       networkRedirects = networkRedirects ?? <RedirectInfo>[],
       _bodyBuilder = initialBodyBytes != null
           ? (BytesBuilder(copy: false)..add(initialBodyBytes))
           : null;

  static const int _maxPatchResponseBytes = 2 * 1024 * 1024;
  static const Set<String> _framingHeaders = <String>{
    HttpHeaders.contentLengthHeader,
    HttpHeaders.transferEncodingHeader,
  };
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
  final String worldName;
  final CockpitRoutedHttpRule routed;
  final CockpitWorldAssetStore _assets;
  final HttpClient _delegate;
  final CockpitHttpWorldHopOpener _openHop;
  final CockpitHttpWorldAnswerCallback _answered;
  final Duration? connectionTimeout;
  final void Function(String message)? onWarning;

  /// Redirects followed before this request was opened.
  final List<RedirectInfo> redirects;

  /// Shared root-level collector of world hops before handing off to a real
  /// network delegate (fixes `mock1 -> mock2 -> real` and manual redirects).
  final List<RedirectInfo> networkRedirects;

  @override
  final CockpitHttpWorldHeaders headers = CockpitHttpWorldHeaders();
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
  final BytesBuilder? _bodyBuilder;
  BytesBuilder? _patchBody;
  final Completer<HttpClientResponse> _doneCompleter =
      Completer<HttpClientResponse>();
  bool _closeStarted = false;
  bool _aborted = false;
  bool _patchApplied = false;
  bool _patchHitRolledBack = false;
  Object? _abortError;
  StackTrace? _abortStackTrace;
  Timer? _delayTimer;
  Timer? _timeoutTimer;
  Completer<void>? _delayCompleter;
  HttpClientRequest? _activeHopRequest;
  void Function(Object error, StackTrace stackTrace)? _cancelActiveRead;
  CockpitHttpWorldResponse? _activeResponse;

  CockpitWorldHttpRule get rule => routed.rule;

  @override
  Encoding get encoding => _encoding;

  @override
  set encoding(Encoding value) => _encoding = value;

  @override
  bool get bufferOutput => _bufferOutput;

  @override
  set bufferOutput(bool value) => _bufferOutput = value;

  @override
  HttpConnectionInfo? get connectionInfo => null;

  @override
  int get contentLength => headers.contentLength;

  @override
  set contentLength(int value) => headers.contentLength = value;

  /// Independent completion future that resolves only on [close] or [abort].
  @override
  Future<HttpClientResponse> get done => _doneCompleter.future;

  @override
  Future<HttpClientResponse> close() {
    if (_closeStarted || _doneCompleter.isCompleted) {
      return _doneCompleter.future;
    }
    _closeStarted = true;
    unawaited(_execute());
    return _doneCompleter.future;
  }

  BytesBuilder? get _writablePatchBuffer {
    if (rule.mode != CockpitWorldHttpMode.patch) {
      return null;
    }
    return _patchBody ??= _bodyBuilder ?? BytesBuilder(copy: false);
  }

  @override
  void add(List<int> data) {
    _writablePatchBuffer?.add(data);
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {
    abort(error, stackTrace);
  }

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    final buffer = _writablePatchBuffer;
    if (buffer == null) {
      await stream.drain<void>();
      return;
    }
    await for (final chunk in stream) {
      if (_aborted) {
        break;
      }
      buffer.add(chunk);
    }
  }

  @override
  void write(Object? object) {
    final buffer = _writablePatchBuffer;
    if (buffer != null) {
      buffer.add(_encoding.encode('${object ?? ''}'));
    }
  }

  @override
  void writeAll(Iterable<Object?> objects, [String separator = '']) {
    final buffer = _writablePatchBuffer;
    if (buffer == null) {
      return;
    }
    final text = objects.map((item) => '${item ?? ''}').join(separator);
    if (text.isNotEmpty) {
      buffer.add(_encoding.encode(text));
    }
  }

  @override
  void writeCharCode(int charCode) {
    final buffer = _writablePatchBuffer;
    if (buffer != null) {
      buffer.add(_encoding.encode(String.fromCharCode(charCode)));
    }
  }

  @override
  void writeln([Object? object = '']) {
    final buffer = _writablePatchBuffer;
    if (buffer != null) {
      buffer.add(_encoding.encode('${object ?? ''}\n'));
    }
  }

  @override
  Future<void> flush() async {}

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {
    if (_aborted) {
      return;
    }
    _aborted = true;
    final error = exception ?? HttpException('Request aborted', uri: uri);
    final trace = stackTrace ?? StackTrace.current;
    _abortError = error;
    _abortStackTrace = trace;

    _delayTimer?.cancel();
    _delayTimer = null;
    _timeoutTimer?.cancel();
    _timeoutTimer = null;
    final delayCompleter = _delayCompleter;
    _delayCompleter = null;
    if (delayCompleter != null && !delayCompleter.isCompleted) {
      delayCompleter.completeError(error, trace);
    }
    _activeHopRequest?.abort(error, trace);
    _cancelActiveRead?.call(error, trace);
    _cancelActiveRead = null;
    _activeResponse?.cancelStream(error, trace);
    _rollbackPatchHit();

    if (!_doneCompleter.isCompleted) {
      _doneCompleter.completeError(error, trace);
      if (!_closeStarted) {
        _doneCompleter.future.ignore();
      }
    }
  }

  Future<void> _execute() async {
    try {
      final response = await _respond();
      if (_aborted) {
        if (response is CockpitHttpWorldResponse) {
          response.cancelStream(_abortError, _abortStackTrace);
        }
        return;
      }
      if (!_doneCompleter.isCompleted) {
        _doneCompleter.complete(response);
      }
    } on Object catch (error, stackTrace) {
      if (!_doneCompleter.isCompleted) {
        _doneCompleter.completeError(error, stackTrace);
      }
    } finally {
      _delayTimer?.cancel();
      _delayTimer = null;
      _timeoutTimer?.cancel();
      _timeoutTimer = null;
    }
  }

  Future<HttpClientResponse> _respond() async {
    final delayMs = rule.delayMs;
    if (delayMs > 0) {
      await _waitCancellableDelay(Duration(milliseconds: delayMs));
    }
    _throwIfAborted();

    switch (rule.mode) {
      case CockpitWorldHttpMode.abort:
        _answered(worldName, rule.id, rule.mode.name);
        throw SocketException(
          'Connection ${delayMs > 0 ? 'timed out' : 'refused'} by world '
          'rule "${rule.id}"',
          port: uri.hasPort ? uri.port : null,
        );
      case CockpitWorldHttpMode.patch:
        try {
          final result = await _executePatch();
          _patchApplied = result.applied;
          if (_patchApplied) {
            _answered(worldName, rule.id, rule.mode.name);
          }
          return result.response;
        } finally {
          _rollbackPatchHit();
        }
      case CockpitWorldHttpMode.sse:
        final headers = buildWorldRuleResponseHeaders(rule, bodyLength: null);
        final response = CockpitHttpWorldResponse.sse(
          statusCode: rule.status ?? CockpitWorldHttpRule.defaultStatus,
          requestMethod: method,
          headers: headers,
          events: rule.events,
          redirects: redirects,
          follow: _follow,
        );
        _activeResponse = response;
        _answered(worldName, rule.id, rule.mode.name);
        return response;
      case CockpitWorldHttpMode.respond:
        final status = rule.status ?? CockpitWorldHttpRule.defaultStatus;
        final isNoBody =
            status == HttpStatus.noContent || status == HttpStatus.notModified;
        final Uint8List bodyBytes;
        if (isNoBody) {
          bodyBytes = Uint8List(0);
        } else if (rule.assetSha256 != null) {
          bodyBytes = await _assets.readBytes(rule.assetSha256!);
          _throwIfAborted();
        } else if (rule.bodyFile != null) {
          throw CockpitWorldAssetException(
            code: 'assetMissing',
            message:
                'HTTP rule "${rule.id}" declares bodyFile "${rule.bodyFile}" '
                'without assetSha256.',
          );
        } else {
          bodyBytes = routed.preEncodedBody ?? Uint8List(0);
        }
        _answered(worldName, rule.id, rule.mode.name);
        final responseHeaders = buildWorldRuleResponseHeaders(
          rule,
          bodyLength: isNoBody ? null : bodyBytes.length,
        );
        if (rule.assetSha256 != null &&
            responseHeaders.value(HttpHeaders.contentTypeHeader) == null) {
          responseHeaders.set(
            HttpHeaders.contentTypeHeader,
            'application/octet-stream',
          );
        }
        final response = CockpitHttpWorldResponse.bytes(
          statusCode: status,
          requestMethod: method,
          headers: responseHeaders,
          body: bodyBytes,
          redirects: redirects,
          follow: _follow,
        );
        if (!followRedirects || !response.isRedirect) {
          return response;
        }
        if (redirects.length >= maxRedirects) {
          throw RedirectException(
            'Redirect limit exceeded',
            response.redirects,
          );
        }
        return _follow(response);
    }
  }

  void _rollbackPatchHit() {
    if (rule.mode != CockpitWorldHttpMode.patch ||
        _patchApplied ||
        _patchHitRolledBack) {
      return;
    }
    _patchHitRolledBack = true;
    if (routed.hits > 0) {
      routed.hits -= 1;
    }
  }

  Future<void> _waitCancellableDelay(Duration delay) async {
    _throwIfAborted();
    final timeout = connectionTimeout;
    if (timeout != null && delay > timeout) {
      final completer = Completer<void>();
      _delayCompleter = completer;
      _timeoutTimer = Timer(timeout, () {
        _timeoutTimer = null;
        if (!completer.isCompleted) {
          completer.completeError(
            SocketException(
              'Connection timed out after ${timeout.inMilliseconds}ms',
              port: uri.hasPort ? uri.port : null,
            ),
            StackTrace.current,
          );
        }
      });
      return completer.future;
    }

    final completer = Completer<void>();
    _delayCompleter = completer;
    _delayTimer = Timer(delay, () {
      _delayTimer = null;
      _delayCompleter = null;
      if (!completer.isCompleted) {
        completer.complete();
      }
    });
    return completer.future;
  }

  Future<({HttpClientResponse response, bool applied})> _executePatch() async {
    final patch = rule.patch!;
    final upstreamRequest = await _delegate.openUrl(method, uri);
    if (_aborted) {
      upstreamRequest.abort(_abortError, _abortStackTrace);
      _throwIfAborted();
    }
    _activeHopRequest = upstreamRequest;
    try {
      upstreamRequest
        ..followRedirects = followRedirects
        ..maxRedirects = (maxRedirects - redirects.length).clamp(
          0,
          maxRedirects,
        )
        ..persistentConnection = persistentConnection
        ..bufferOutput = bufferOutput;
      _copyHeadersTo(upstreamRequest, uri, preserveFraming: false);
      final bodyBytes =
          (_patchBody ?? _bodyBuilder)?.toBytes() ?? const <int>[];
      if (bodyBytes.isNotEmpty) {
        upstreamRequest.contentLength = bodyBytes.length;
        upstreamRequest.add(bodyBytes);
      } else if (headers.contentLength == 0) {
        upstreamRequest.contentLength = 0;
      }
      _throwIfAborted();
      final upstreamResponse = await upstreamRequest.close();
      _throwIfAborted();

      final contentType = upstreamResponse.headers.value(
        HttpHeaders.contentTypeHeader,
      );
      final mime = _mimeTypeOf(contentType);
      if (mime == 'text/event-stream') {
        return (
          response: _passthroughOrThrow(
            upstreamResponse,
            strict: patch.strict,
            reason: 'Cannot patch SSE (text/event-stream) response.',
          ),
          applied: false,
        );
      }
      if (upstreamResponse.statusCode < 200 ||
          upstreamResponse.statusCode >= 300) {
        return (
          response: _passthroughOrThrow(
            upstreamResponse,
            strict: patch.strict,
            reason:
                'Cannot patch non-2xx upstream status ${upstreamResponse.statusCode}.',
          ),
          applied: false,
        );
      }
      if (mime == null ||
          (mime != 'application/json' && !mime.endsWith('+json'))) {
        return (
          response: _passthroughOrThrow(
            upstreamResponse,
            strict: patch.strict,
            reason: 'Cannot patch non-JSON Content-Type "$contentType".',
          ),
          applied: false,
        );
      }
      if (method == 'HEAD') {
        return (response: upstreamResponse, applied: false);
      }

      final encodingHeader =
          upstreamResponse.headers
              .value(HttpHeaders.contentEncodingHeader)
              ?.trim()
              .toLowerCase() ??
          '';
      final compressionState = upstreamResponse.compressionState;
      // dart:io only auto-decompresses gzip (reporting `decompressed` while
      // leaving `Content-Encoding: gzip` intact). It reports `notCompressed`
      // for deflate and br, leaving their raw wire bytes untouched.
      final shouldDecompress = switch (encodingHeader) {
        'gzip' =>
          compressionState == HttpClientResponseCompressionState.compressed,
        'deflate' =>
          compressionState != HttpClientResponseCompressionState.decompressed,
        _ => false,
      };
      final hasUnsupportedEncoding =
          encodingHeader.isNotEmpty &&
          encodingHeader != 'identity' &&
          encodingHeader != 'gzip' &&
          encodingHeader != 'deflate' &&
          compressionState != HttpClientResponseCompressionState.decompressed;
      if (hasUnsupportedEncoding) {
        return (
          response: _passthroughOrThrow(
            upstreamResponse,
            strict: patch.strict,
            reason: 'Unsupported Content-Encoding "$encodingHeader" for patch.',
          ),
          applied: false,
        );
      }

      final collected = await _readUpToLimit(
        upstreamResponse,
        _maxPatchResponseBytes,
        onStarted: (cancelRead) {
          _cancelActiveRead = cancelRead;
        },
      );
      _cancelActiveRead = null;
      if (_aborted) {
        if (collected.overflowed) {
          await collected.remainderSubscription.cancel();
        }
        _throwIfAborted();
      }
      if (collected.overflowed) {
        if (patch.strict) {
          await collected.remainderSubscription.cancel();
          throw HttpException(
            'Upstream response exceeded $_maxPatchResponseBytes bytes for patch.',
            uri: uri,
          );
        }
        onWarning?.call(
          'Skipping world patch "${rule.id}": response exceeded $_maxPatchResponseBytes bytes.',
        );
        return (
          response: _ReplayHttpClientResponse(
            delegate: upstreamResponse,
            prefix: collected.bytes,
            remainder: collected.remainderStream!,
          ),
          applied: false,
        );
      }

      Uint8List decodedBytes = collected.bytes;
      if (shouldDecompress) {
        try {
          if (encodingHeader == 'gzip') {
            decodedBytes = Uint8List.fromList(gzip.decode(decodedBytes));
          } else if (encodingHeader == 'deflate') {
            decodedBytes = Uint8List.fromList(zlib.decode(decodedBytes));
          }
        } on Object catch (error) {
          return (
            response: _passthroughBytesOrThrow(
              upstreamResponse,
              collected.bytes,
              strict: patch.strict,
              reason: 'Failed to decompress "$encodingHeader" response: $error',
              stripContentEncoding: false,
            ),
            applied: false,
          );
        }
      }

      Object? jsonRoot;
      try {
        jsonRoot = jsonDecode(utf8.decode(decodedBytes));
      } on FormatException catch (error) {
        return (
          response: _passthroughBytesOrThrow(
            upstreamResponse,
            decodedBytes,
            strict: patch.strict,
            reason:
                'Upstream response was not valid UTF-8 JSON: ${error.message}',
          ),
          applied: false,
        );
      }

      try {
        jsonRoot = _applyJsonPatch(jsonRoot, patch);
      } on FormatException catch (error) {
        return (
          response: _passthroughBytesOrThrow(
            upstreamResponse,
            decodedBytes,
            strict: patch.strict,
            reason:
                'Failed to apply world patch "${rule.id}": ${error.message}',
          ),
          applied: false,
        );
      }

      final patchedBytes = Uint8List.fromList(
        utf8.encode(jsonEncode(jsonRoot)),
      );
      final responseHeaders = _copyResponseHeadersForPatch(
        upstreamResponse.headers,
        patchedLength: patchedBytes.length,
      );
      return (
        response: CockpitHttpWorldResponse.bytes(
          statusCode: upstreamResponse.statusCode,
          reasonPhrase: upstreamResponse.reasonPhrase,
          requestMethod: method,
          headers: responseHeaders,
          body: patchedBytes,
          redirects: upstreamResponse.redirects,
          follow: _follow,
        ),
        applied: true,
      );
    } finally {
      _cancelActiveRead = null;
      _activeHopRequest = null;
    }
  }

  HttpClientResponse _passthroughOrThrow(
    HttpClientResponse response, {
    required bool strict,
    required String reason,
  }) {
    if (strict) {
      unawaited(response.listen((_) {}, onError: (_) {}).cancel());
      throw HttpException(reason, uri: uri);
    }
    onWarning?.call('Skipping world patch "${rule.id}": $reason');
    return response;
  }

  HttpClientResponse _passthroughBytesOrThrow(
    HttpClientResponse upstream,
    Uint8List bytes, {
    required bool strict,
    required String reason,
    bool stripContentEncoding = true,
  }) {
    if (strict) {
      throw HttpException(reason, uri: uri);
    }
    onWarning?.call('Skipping world patch "${rule.id}": $reason');
    final CockpitHttpWorldHeaders copied;
    if (stripContentEncoding) {
      copied = _copyResponseHeadersForPatch(
        upstream.headers,
        patchedLength: bytes.length,
      );
    } else {
      copied = CockpitHttpWorldHeaders();
      upstream.headers.forEach((name, values) {
        final lower = name.toLowerCase();
        if (lower == HttpHeaders.transferEncodingHeader ||
            lower == HttpHeaders.contentLengthHeader) {
          return;
        }
        copied.set(lower, values);
      });
      copied.contentLength = bytes.length;
    }
    return CockpitHttpWorldResponse.bytes(
      statusCode: upstream.statusCode,
      reasonPhrase: upstream.reasonPhrase,
      requestMethod: method,
      headers: copied,
      body: bytes,
      redirects: upstream.redirects,
      follow: _follow,
    );
  }

  Future<HttpClientResponse> _follow(
    CockpitHttpWorldResponse response, {
    String? method,
    Uri? url,
    bool? followLoops,
  }) async {
    final nextMethod =
        (method ??
                (response.statusCode == HttpStatus.seeOther &&
                        this.method == 'POST'
                    ? 'GET'
                    : this.method))
            .toUpperCase();
    final target = url ?? _locationOf(response);
    final resolved = uri.resolveUri(target);
    if (followLoops != true) {
      for (final redirect in response.redirects) {
        if (uri.resolveUri(redirect.location) == resolved ||
            redirect.location == target) {
          throw RedirectException('Redirect loop detected', response.redirects);
        }
      }
    }
    final hops = <RedirectInfo>[
      ...response.redirects,
      _WorldRedirectInfo(response.statusCode, nextMethod, target),
    ];
    if (hops.length > maxRedirects) {
      throw RedirectException('Redirect limit exceeded', response.redirects);
    }
    final nextRequest = await _openHop(
      nextMethod,
      resolved,
      hops,
      networkRedirects,
    );
    if (_aborted) {
      nextRequest.abort(_abortError, _abortStackTrace);
      _throwIfAborted();
    }
    _activeHopRequest = nextRequest;
    try {
      final remainingRedirects = (maxRedirects - hops.length).clamp(
        0,
        maxRedirects,
      );
      nextRequest
        ..followRedirects = followRedirects
        ..maxRedirects = nextRequest is CockpitHttpWorldRequest
            ? maxRedirects
            : remainingRedirects;
      _copyHeadersTo(nextRequest, resolved, preserveFraming: false);
      if (nextRequest is! CockpitHttpWorldRequest) {
        networkRedirects
          ..clear()
          ..addAll(hops);
      }
      nextRequest.headers.chunkedTransferEncoding = false;
      nextRequest.contentLength = 0;
      _throwIfAborted();
      return await nextRequest.close();
    } finally {
      _activeHopRequest = null;
    }
  }

  Uri _locationOf(CockpitHttpWorldResponse response) {
    final location = response.headers.value(HttpHeaders.locationHeader);
    if (location == null) {
      throw RedirectException(
        'Server response has no Location header for redirect',
        response.redirects,
      );
    }
    return Uri.parse(location);
  }

  void _copyHeadersTo(
    HttpClientRequest request,
    Uri target, {
    required bool preserveFraming,
  }) {
    final keepsOrigin =
        uri.isScheme(target.scheme) &&
        uri.host.toLowerCase() == target.host.toLowerCase() &&
        uri.port == target.port;
    headers.forEach((name, values) {
      if (!preserveFraming && _framingHeaders.contains(name)) {
        return;
      }
      if (request.headers[name] != null) {
        return;
      }
      if (!keepsOrigin && _sensitiveHeaders.contains(name)) {
        return;
      }
      request.headers.set(name, values);
    });
    if (keepsOrigin && cookies.isNotEmpty) {
      request.cookies.addAll(cookies);
    }
  }

  void _throwIfAborted() {
    if (_aborted) {
      Error.throwWithStackTrace(
        _abortError ?? HttpException('Request aborted', uri: uri),
        _abortStackTrace ?? StackTrace.current,
      );
    }
  }
}

CockpitHttpWorldHeaders _copyResponseHeadersForPatch(
  HttpHeaders source, {
  required int patchedLength,
}) {
  final target = CockpitHttpWorldHeaders();
  source.forEach((name, values) {
    final lower = name.toLowerCase();
    if (lower == HttpHeaders.contentEncodingHeader ||
        lower == HttpHeaders.transferEncodingHeader ||
        lower == HttpHeaders.contentLengthHeader) {
      return;
    }
    target.set(lower, values);
  });
  target.contentLength = patchedLength;
  return target;
}

String? _mimeTypeOf(String? headerValue) {
  if (headerValue == null || headerValue.trim().isEmpty) {
    return null;
  }
  final semicolon = headerValue.indexOf(';');
  final raw = semicolon == -1
      ? headerValue
      : headerValue.substring(0, semicolon);
  return raw.trim().toLowerCase();
}

Future<
  ({
    Uint8List bytes,
    bool overflowed,
    Stream<List<int>>? remainderStream,
    StreamSubscription<List<int>> remainderSubscription,
  })
>
_readUpToLimit(
  HttpClientResponse response,
  int maxBytes, {
  void Function(void Function(Object error, StackTrace stackTrace) cancel)?
  onStarted,
}) {
  final builder = BytesBuilder(copy: false);
  final completer =
      Completer<
        ({
          Uint8List bytes,
          bool overflowed,
          Stream<List<int>>? remainderStream,
          StreamSubscription<List<int>> remainderSubscription,
        })
      >();
  StreamController<List<int>>? remainder;
  late final StreamSubscription<List<int>> subscription;
  var cancelled = false;

  subscription = response.listen(
    (chunk) {
      if (cancelled) {
        return;
      }
      if (remainder != null) {
        remainder!.add(chunk);
        return;
      }
      if (builder.length + chunk.length > maxBytes) {
        final ctrl = StreamController<List<int>>(
          onListen: () => subscription.resume(),
          onPause: () => subscription.pause(),
          onResume: () => subscription.resume(),
          onCancel: () => subscription.cancel(),
        );
        remainder = ctrl;
        ctrl.add(chunk);
        subscription.pause();
        if (!completer.isCompleted) {
          completer.complete((
            bytes: builder.takeBytes(),
            overflowed: true,
            remainderStream: ctrl.stream,
            remainderSubscription: subscription,
          ));
        }
        return;
      }
      builder.add(chunk);
    },
    onError: (Object error, StackTrace stackTrace) {
      if (cancelled) {
        return;
      }
      if (remainder != null) {
        remainder!.addError(error, stackTrace);
      } else if (!completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
    },
    onDone: () {
      if (cancelled) {
        return;
      }
      if (remainder != null) {
        unawaited(remainder!.close());
      } else if (!completer.isCompleted) {
        completer.complete((
          bytes: builder.takeBytes(),
          overflowed: false,
          remainderStream: null,
          remainderSubscription: subscription,
        ));
      }
    },
    cancelOnError: true,
  );
  onStarted?.call((error, stackTrace) {
    if (cancelled) {
      return;
    }
    cancelled = true;
    unawaited(subscription.cancel());
    final ctrl = remainder;
    if (ctrl != null && !ctrl.isClosed) {
      ctrl.addError(error, stackTrace);
      unawaited(ctrl.close());
    } else if (!completer.isCompleted) {
      completer.completeError(error, stackTrace);
    }
  });
  return completer.future;
}

final class _ReplayHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _ReplayHttpClientResponse({
    required this.delegate,
    required this.prefix,
    required this.remainder,
  });

  final HttpClientResponse delegate;
  final Uint8List prefix;
  final Stream<List<int>> remainder;
  bool _listened = false;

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
    final controller = StreamController<List<int>>();
    if (prefix.isNotEmpty) {
      controller.add(prefix);
    }
    final sub = remainder.listen(
      controller.add,
      onError: controller.addError,
      onDone: () => unawaited(controller.close()),
      cancelOnError: cancelOnError,
    );
    controller
      ..onPause = sub.pause
      ..onResume = sub.resume
      ..onCancel = sub.cancel;
    return controller.stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  X509Certificate? get certificate => delegate.certificate;

  @override
  HttpClientResponseCompressionState get compressionState =>
      delegate.compressionState;

  @override
  HttpConnectionInfo? get connectionInfo => delegate.connectionInfo;

  @override
  int get contentLength => delegate.contentLength;

  @override
  List<Cookie> get cookies => delegate.cookies;

  @override
  Future<Socket> detachSocket() => delegate.detachSocket();

  @override
  HttpHeaders get headers => delegate.headers;

  @override
  bool get isRedirect => delegate.isRedirect;

  @override
  bool get persistentConnection => delegate.persistentConnection;

  @override
  String get reasonPhrase => delegate.reasonPhrase;

  @override
  Future<HttpClientResponse> redirect([
    String? method,
    Uri? url,
    bool? followLoops,
  ]) => delegate.redirect(method, url, followLoops);

  @override
  List<RedirectInfo> get redirects => delegate.redirects;

  @override
  int get statusCode => delegate.statusCode;
}

Object? _applyJsonPatch(Object? root, CockpitWorldHttpPatch patch) {
  for (final target in patch.remove) {
    final segments = _parseJsonPath(target);
    _removeAtPath(root, segments, strict: patch.strict, path: target);
  }
  for (final entry in patch.set.entries) {
    final segments = _parseJsonPath(entry.key);
    _setAtPath(
      root,
      segments,
      entry.value,
      strict: patch.strict,
      path: entry.key,
    );
  }
  return root;
}

final RegExp _fullJsonPathPattern = RegExp(
  r'^\$(?:\.[A-Za-z_][A-Za-z0-9_-]*|\[(?:0|[1-9][0-9]*)\])+$',
);
final RegExp _jsonPathSegmentPattern = RegExp(
  r'\.([A-Za-z_][A-Za-z0-9_-]*)|\[((?:0|[1-9][0-9]*))\]',
);

List<Object> _parseJsonPath(String path) {
  if (!_fullJsonPathPattern.hasMatch(path)) {
    throw FormatException('Invalid JSONPath "$path".');
  }
  final segments = <Object>[];
  for (final match in _jsonPathSegmentPattern.allMatches(path)) {
    final key = match.group(1);
    if (key != null) {
      segments.add(key);
    } else {
      segments.add(int.parse(match.group(2)!));
    }
  }
  return segments;
}

void _setAtPath(
  Object? root,
  List<Object> segments,
  Object? value, {
  required bool strict,
  required String path,
}) {
  var current = root;
  for (var i = 0; i < segments.length - 1; i += 1) {
    final seg = segments[i];
    final nextSeg = segments[i + 1];
    if (seg is String) {
      if (current is! Map<Object?, Object?>) {
        if (strict) {
          throw FormatException('Path "$path" expects an object at "$seg".');
        }
        return;
      }
      if (!current.containsKey(seg) || current[seg] == null) {
        if (nextSeg is String) {
          current[seg] = <String, Object?>{};
        } else {
          if (strict) {
            throw FormatException('Path "$path" expects an array at "$seg".');
          }
          return;
        }
      }
      current = current[seg];
    } else if (seg is int) {
      if (current is! List<Object?> || seg < 0 || seg >= current.length) {
        if (strict) {
          throw FormatException(
            'Path "$path" array index [$seg] out of range.',
          );
        }
        return;
      }
      current = current[seg];
    }
  }

  final leaf = segments.last;
  if (leaf is String) {
    if (current is! Map<Object?, Object?>) {
      if (strict) {
        throw FormatException('Path "$path" expects an object for "$leaf".');
      }
      return;
    }
    current[leaf] = value;
  } else if (leaf is int) {
    if (current is! List<Object?> || leaf < 0 || leaf >= current.length) {
      if (strict) {
        throw FormatException('Path "$path" array index [$leaf] out of range.');
      }
      return;
    }
    current[leaf] = value;
  }
}

void _removeAtPath(
  Object? root,
  List<Object> segments, {
  required bool strict,
  required String path,
}) {
  var current = root;
  for (var i = 0; i < segments.length - 1; i += 1) {
    final seg = segments[i];
    if (seg is String) {
      if (current is! Map<Object?, Object?> || !current.containsKey(seg)) {
        if (strict) {
          throw FormatException('Path "$path" segment "$seg" not found.');
        }
        return;
      }
      current = current[seg];
    } else if (seg is int) {
      if (current is! List<Object?> || seg < 0 || seg >= current.length) {
        if (strict) {
          throw FormatException(
            'Path "$path" array index [$seg] out of range.',
          );
        }
        return;
      }
      current = current[seg];
    }
  }

  final leaf = segments.last;
  if (leaf is String) {
    if (current is Map<Object?, Object?>) {
      if (strict && !current.containsKey(leaf)) {
        throw FormatException('Path "$path" key "$leaf" not found.');
      }
      current.remove(leaf);
    } else if (strict) {
      throw FormatException('Path "$path" expects an object for "$leaf".');
    }
  } else if (leaf is int) {
    if (current is List<Object?> && leaf >= 0 && leaf < current.length) {
      current.removeAt(leaf);
    } else if (strict) {
      throw FormatException('Path "$path" array index [$leaf] out of range.');
    }
  }
}

final class _WorldRedirectInfo implements RedirectInfo {
  const _WorldRedirectInfo(this.statusCode, this.method, this.location);

  @override
  final int statusCode;
  @override
  final String method;
  @override
  final Uri location;

  @override
  String toString() => '$statusCode $method $location';
}
