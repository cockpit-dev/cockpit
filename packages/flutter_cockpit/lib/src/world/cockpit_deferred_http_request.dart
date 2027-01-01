import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cockpit_protocol/cockpit_protocol.dart';

import 'cockpit_http_world_headers.dart';
import 'cockpit_http_world_request.dart';
import 'cockpit_http_world_router.dart';
import 'cockpit_world_asset_store.dart';

/// Buffers headers and request body up to 1 MiB so rules declaring
/// `matchHeaders` or `matchBody` can match at `close()`.
///
/// If a streaming body exceeds 1 MiB (e.g. multipart uploads), the request
/// spills seamlessly in FIFO order to [_delegate] as unmatched without
/// throwing or truncating the upload.
final class CockpitDeferredHttpRequest implements HttpClientRequest {
  CockpitDeferredHttpRequest({
    required String method,
    required this.uri,
    required this.worldName,
    required this.candidates,
    required CockpitHttpWorldRouter router,
    required CockpitWorldAssetStore assets,
    required HttpClient delegate,
    required CockpitHttpWorldHopOpener openHop,
    required CockpitHttpWorldAnswerCallback answered,
    required void Function(List<CockpitWorldUnmatchedHint> hints) onUnmatched,
    required void Function() onUnmatchedFail,
    void Function(CockpitHttpWorldRequest request)? onWorldRequest,
    List<RedirectInfo>? networkRedirects,
    this.connectionTimeout,
    this.onWarning,
    this.maxBufferBytes = defaultMaxBufferBytes,
  }) : method = method.toUpperCase(),
       _router = router,
       _assets = assets,
       _delegate = delegate,
       _openHop = openHop,
       _answered = answered,
       _onUnmatched = onUnmatched,
       _onUnmatchedFail = onUnmatchedFail,
       _onWorldRequest = onWorldRequest,
       networkRedirects = networkRedirects ?? <RedirectInfo>[];

  static const int defaultMaxBufferBytes = 1024 * 1024;

  @override
  final String method;
  @override
  final Uri uri;
  final String worldName;
  final List<CockpitRoutedHttpRule> candidates;
  final CockpitHttpWorldRouter _router;
  final CockpitWorldAssetStore _assets;
  final HttpClient _delegate;
  final CockpitHttpWorldHopOpener _openHop;
  final CockpitHttpWorldAnswerCallback _answered;
  final void Function(List<CockpitWorldUnmatchedHint> hints) _onUnmatched;
  final void Function() _onUnmatchedFail;
  final void Function(CockpitHttpWorldRequest request)? _onWorldRequest;
  final Duration? connectionTimeout;
  final void Function(String message)? onWarning;
  final int maxBufferBytes;

  /// Shared collector of world redirect hops before handing off to `_delegate`.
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
  final BytesBuilder _buffer = BytesBuilder(copy: false);
  final List<List<int>> _spillQueue = <List<int>>[];
  final Completer<HttpClientResponse> _doneCompleter =
      Completer<HttpClientResponse>();
  Future<HttpClientRequest>? _spillOpenFuture;
  Object? _spillOpenError;
  HttpClientRequest? _activeRequest;
  bool _spilled = false;
  bool _closeStarted = false;
  bool _aborted = false;
  Object? _abortError;
  StackTrace? _abortStackTrace;

  @override
  Encoding get encoding => _encoding;

  @override
  set encoding(Encoding value) => _encoding = value;

  @override
  bool get bufferOutput => _bufferOutput;

  @override
  set bufferOutput(bool value) => _bufferOutput = value;

  @override
  HttpConnectionInfo? get connectionInfo => _activeRequest?.connectionInfo;

  @override
  int get contentLength => headers.contentLength;

  @override
  set contentLength(int value) => headers.contentLength = value;

  @override
  Future<HttpClientResponse> get done => _doneCompleter.future;

  @override
  void add(List<int> data) {
    if (_aborted || data.isEmpty) {
      return;
    }
    if (_spilled) {
      final active = _activeRequest;
      if (active != null) {
        active.add(data);
      } else if (_spillOpenError == null) {
        _spillQueue.add(Uint8List.fromList(data));
      }
      return;
    }
    if (_buffer.length + data.length > maxBufferBytes) {
      _beginSpill(data);
      return;
    }
    _buffer.add(data);
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {
    abort(error, stackTrace);
  }

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await for (final chunk in stream) {
      if (_aborted) {
        break;
      }
      add(chunk);
      final openFuture = _spillOpenFuture;
      if (openFuture != null && _activeRequest == null) {
        await openFuture;
      }
    }
  }

  @override
  void write(Object? object) {
    final text = '${object ?? ''}';
    if (text.isNotEmpty) {
      add(_encoding.encode(text));
    }
  }

  @override
  void writeAll(Iterable<Object?> objects, [String separator = '']) {
    final text = objects.map((item) => '${item ?? ''}').join(separator);
    if (text.isNotEmpty) {
      add(_encoding.encode(text));
    }
  }

  @override
  void writeCharCode(int charCode) {
    add(_encoding.encode(String.fromCharCode(charCode)));
  }

  @override
  void writeln([Object? object = '']) {
    add(_encoding.encode('${object ?? ''}\n'));
  }

  @override
  Future<void> flush() async {
    if (!_spilled) {
      return;
    }
    final request = await _ensureSpilledRequest();
    _drainSpillQueue(request);
    await request.flush();
  }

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
    _buffer.clear();
    _spillQueue.clear();
    _activeRequest?.abort(error, trace);
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.completeError(error, trace);
      if (!_closeStarted) {
        _doneCompleter.future.ignore();
      }
    }
  }

  @override
  Future<HttpClientResponse> close() {
    if (_closeStarted || _doneCompleter.isCompleted) {
      return _doneCompleter.future;
    }
    _closeStarted = true;
    unawaited(_resolveAndClose());
    return _doneCompleter.future;
  }

  Future<void> _resolveAndClose() async {
    try {
      final response = _spilled
          ? await _closeSpilled()
          : await _evaluateAndDispatch();
      if (!_doneCompleter.isCompleted) {
        _doneCompleter.complete(response);
      }
    } on Object catch (error, stackTrace) {
      if (!_doneCompleter.isCompleted) {
        _doneCompleter.completeError(error, stackTrace);
      }
    }
  }

  void _beginSpill(List<int> overflowChunk) {
    _onUnmatched(<CockpitWorldUnmatchedHint>[
      CockpitWorldUnmatchedHint(
        ruleId: candidates.first.rule.id,
        mismatchField: CockpitWorldMismatchField.body,
        detail: 'Request body exceeded $maxBufferBytes byte deferred buffer.',
      ),
    ]);
    switch (_router.unmatchedPolicy) {
      case CockpitWorldUnmatchedPolicy.abort:
        abort(
          HttpException(
            'Unmatched request blocked by world unmatchedPolicy: abort',
            uri: uri,
          ),
        );
        return;
      case CockpitWorldUnmatchedPolicy.fail:
        _onUnmatchedFail();
        abort(
          HttpException(
            'Unmatched request blocked by world unmatchedPolicy: fail',
            uri: uri,
          ),
        );
        return;
      case CockpitWorldUnmatchedPolicy.passthrough:
        break;
    }
    _spilled = true;
    final existing = _buffer.takeBytes();
    if (existing.isNotEmpty) {
      _spillQueue.add(existing);
    }
    _spillQueue.add(Uint8List.fromList(overflowChunk));
    _spillOpenFuture = _openSpilledRequest()..ignore();
  }

  Future<HttpClientRequest> _openSpilledRequest() async {
    try {
      final request = await _delegate.openUrl(method, uri);
      _copyTo(request);
      _drainSpillQueue(request);
      _activeRequest = request;
      if (_aborted) {
        request.abort(_abortError, _abortStackTrace);
      }
      return request;
    } on Object catch (error) {
      _spillOpenError = error;
      _spillQueue.clear();
      rethrow;
    }
  }

  Future<HttpClientRequest> _ensureSpilledRequest() =>
      _spillOpenFuture ??= _openSpilledRequest();

  void _drainSpillQueue(HttpClientRequest target) {
    for (final chunk in _spillQueue) {
      target.add(chunk);
    }
    _spillQueue.clear();
  }

  Future<HttpClientResponse> _closeSpilled() async {
    final request = await _ensureSpilledRequest();
    _drainSpillQueue(request);
    if (_aborted) {
      Error.throwWithStackTrace(
        _abortError ?? HttpException('Request aborted', uri: uri),
        _abortStackTrace ?? StackTrace.current,
      );
    }
    return request.close();
  }

  Future<HttpClientResponse> _evaluateAndDispatch() async {
    final bodyBytes = _buffer.takeBytes();
    final contentTypeValues = headers[HttpHeaders.contentTypeHeader];
    final contentType = contentTypeValues == null || contentTypeValues.isEmpty
        ? null
        : contentTypeValues.first;
    final headerMap = <String, List<String>>{};
    headers.forEach((name, values) => headerMap[name] = values);
    final result = _router.evaluateDeferredHeaders(
      candidates: candidates,
      headers: headerMap,
      bodyBytes: bodyBytes,
      contentType: contentType,
    );
    final matched = result.matched;
    if (matched != null) {
      final worldRequest = CockpitHttpWorldRequest(
        method: method,
        uri: uri,
        worldName: worldName,
        routed: matched,
        assets: _assets,
        delegate: _delegate,
        openHop: _openHop,
        answered: _answered,
        networkRedirects: networkRedirects,
        connectionTimeout: connectionTimeout,
        initialBodyBytes: bodyBytes,
        onWarning: onWarning,
      );
      _copyTo(worldRequest);
      _activeRequest = worldRequest;
      _onWorldRequest?.call(worldRequest);
      if (_aborted) {
        worldRequest.abort(_abortError, _abortStackTrace);
      }
      return worldRequest.close();
    }

    _onUnmatched(result.hints);
    switch (_router.unmatchedPolicy) {
      case CockpitWorldUnmatchedPolicy.passthrough:
        final realRequest = await _delegate.openUrl(method, uri);
        _copyTo(realRequest);
        if (bodyBytes.isNotEmpty) {
          realRequest.contentLength = bodyBytes.length;
          realRequest.add(bodyBytes);
        } else if (headers.contentLength == 0) {
          realRequest.contentLength = 0;
        }
        _activeRequest = realRequest;
        if (_aborted) {
          realRequest.abort(_abortError, _abortStackTrace);
          Error.throwWithStackTrace(
            _abortError ?? HttpException('Request aborted', uri: uri),
            _abortStackTrace ?? StackTrace.current,
          );
        }
        return realRequest.close();
      case CockpitWorldUnmatchedPolicy.abort:
        throw HttpException(
          'Unmatched request blocked by world unmatchedPolicy: abort',
          uri: uri,
        );
      case CockpitWorldUnmatchedPolicy.fail:
        _onUnmatchedFail();
        throw HttpException(
          'Unmatched request blocked by world unmatchedPolicy: fail',
          uri: uri,
        );
    }
  }

  void _copyTo(HttpClientRequest target) {
    target
      ..followRedirects = followRedirects
      ..maxRedirects = maxRedirects
      ..persistentConnection = persistentConnection
      ..bufferOutput = bufferOutput;
    if (target is CockpitHttpWorldRequest) {
      target.encoding = encoding;
    }
    headers.forEach((name, values) => target.headers.set(name, values));
    if (cookies.isNotEmpty) {
      target.cookies.addAll(cookies);
    }
  }
}
