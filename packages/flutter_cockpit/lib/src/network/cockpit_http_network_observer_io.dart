import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../world/cockpit_deferred_http_request.dart';
import '../world/cockpit_http_world_headers.dart';
import '../world/cockpit_http_world_request.dart';
import '../world/cockpit_http_world_response.dart';
import '../world/cockpit_http_world_router.dart';
import '../world/cockpit_http_world_transport.dart';
import '../world/cockpit_ws_world_transport.dart';
import 'cockpit_http_network_observer_shared.dart';
import 'cockpit_network_entry.dart';
import 'cockpit_network_endpoint_summary.dart';
import 'cockpit_network_observer.dart';
import 'cockpit_network_query.dart';
import 'cockpit_network_snapshot.dart';
import 'cockpit_web_socket_frame_decoder.dart';

export 'cockpit_http_network_observer_shared.dart';

final class CockpitHttpNetworkObserver extends HttpOverrides
    implements CockpitNetworkObserver {
  CockpitHttpNetworkObserver({
    this.maxRetainedEntries = 200,
    this.maxHeaderCount = 24,
    this.maxHeaderValueLength = 256,
    this.maxBodyBytes = 4096,
    this.captureHeaders = true,
    this.captureBodies = true,
    this.retainCapturedBodies = false,
    this.maxCapturedBodyBytes = defaultMaxCapturedBodyBytes,
    this.maxCapturedBodyEntries = defaultMaxCapturedBodyEntries,
    this.redact = true,
    this.maxWebSocketFrames = 24,
    this.maxWebSocketPreviewBytes = 1024,
    this.captureFilter,
    this.wsWorld,
    CockpitNetworkTickHandler? tickHandler,
  }) : _tickHandler = tickHandler ?? _defaultTickHandler;

  static const int defaultMaxCapturedBodyBytes = 128 * 1024;
  static const int defaultMaxCapturedBodyEntries = 64;

  final int maxRetainedEntries;
  final int maxHeaderCount;
  final int maxHeaderValueLength;
  final int maxBodyBytes;
  final bool captureHeaders;
  final bool captureBodies;
  final bool retainCapturedBodies;
  final int maxCapturedBodyBytes;
  final int maxCapturedBodyEntries;
  final bool redact;
  final int maxWebSocketFrames;
  final int maxWebSocketPreviewBytes;
  final CockpitNetworkCaptureFilter? captureFilter;
  final CockpitNetworkTickHandler _tickHandler;
  static const CockpitNetworkRedactor _redactor = CockpitNetworkRedactor();

  /// The HTTP world transport consulted before a request reaches the network.
  ///
  /// Null leaves every request to the network; matching is independent of
  /// [captureFilter], so a filtered request is still handled by world rules.
  CockpitHttpWorldTransport? world;

  /// The WebSocket world transport consulted for matching `ws`/`wss` or
  /// `Upgrade: websocket` requests.
  CockpitWsWorldTransport? wsWorld;

  /// Optional callback fired for non-fatal world patching warnings (e.g. `br`
  /// encoding or oversized upstream responses).
  void Function(String message)? onWorldWarning;

  /// Loopback port excluded from network capture (Cockpit's own bridge port).
  int? excludedLoopbackPort;

  final ListQueue<CockpitNetworkEntry> _entries =
      ListQueue<CockpitNetworkEntry>();
  final LinkedHashMap<String, _CockpitPendingNetworkRecord> _pending =
      LinkedHashMap<String, _CockpitPendingNetworkRecord>();
  final LinkedHashMap<String, CockpitCapturedNetworkBody> _capturedBodies =
      LinkedHashMap<String, CockpitCapturedNetworkBody>();
  HttpOverrides? _parentOverrides;
  bool _parentOverridesLocked = false;
  int _requestCounter = 0;
  int _inFlightCount = 0;
  DateTime? _lastActivityAt;

  void attachParentOverrides(HttpOverrides? overrides) {
    _parentOverrides = overrides;
    _parentOverridesLocked = true;
  }

  bool get hasAttachedParentOverrides => _parentOverridesLocked;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final delegate =
        _parentOverrides?.createHttpClient(context) ??
        super.createHttpClient(context);
    return _CockpitObservedHttpClient(delegate, observer: this);
  }

  @override
  CockpitNetworkSnapshot snapshot({
    int maxEntries = 10,
    CockpitNetworkQuery query = const CockpitNetworkQuery(),
  }) {
    final allEntries = <CockpitNetworkEntry>[
      ..._entries,
      for (final pending in _pending.values) pending.buildEntry(this),
    ]..sort((left, right) => left.startedAt.compareTo(right.startedAt));
    final matchingEntries = allEntries
        .where((entry) => _matchesQuery(entry, query))
        .toList(growable: false);
    final boundedMax = maxEntries < 0 ? 0 : maxEntries;
    final startIndex = matchingEntries.length > boundedMax
        ? matchingEntries.length - boundedMax
        : 0;
    final visibleEntries = boundedMax == 0
        ? const <CockpitNetworkEntry>[]
        : matchingEntries.sublist(startIndex);
    return CockpitNetworkSnapshot(
      totalEntryCount: matchingEntries.length,
      failureCount: matchingEntries.where((entry) => entry.isFailure).length,
      entries: visibleEntries,
      endpointSummaries: _summariesFor(matchingEntries),
      capturedEntryCount: allEntries.length,
      inFlightCount: _inFlightCount,
      query: query,
      truncated: matchingEntries.length > visibleEntries.length,
      world: world?.worldState,
    );
  }

  /// Reads the bounded, redacted body capture retained for [requestId] when
  /// [retainCapturedBodies] and [captureBodies] are enabled.
  CockpitCapturedNetworkBody? readCapturedBody(String requestId) {
    final pending = _pending[requestId];
    if (pending != null && retainCapturedBodies && captureBodies) {
      return pending.buildCapturedBody(this);
    }
    return _capturedBodies[requestId];
  }

  @override
  Future<bool> waitForIdle({
    Duration quietWindow = const Duration(milliseconds: 150),
    Duration timeout = const Duration(seconds: 2),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      if (_isIdleFor(quietWindow)) {
        return true;
      }
      await _tickHandler(const Duration(milliseconds: 24));
    }
    return _isIdleFor(quietWindow);
  }

  @override
  void clear() {
    _entries.clear();
    _capturedBodies.clear();
    _lastActivityAt = DateTime.now().toUtc();
  }

  String nextRequestId() {
    _requestCounter += 1;
    return '$_requestCounter';
  }

  bool captures(String method, Uri uri) {
    if (_isInternalLoopback(uri)) {
      return false;
    }
    final filter = captureFilter;
    if (filter == null) return true;
    try {
      return filter(method, uri);
    } on Object {
      return true;
    }
  }

  bool _isInternalLoopback(Uri uri) {
    final selfPort = excludedLoopbackPort;
    if (selfPort != null && _isLoopbackUriToPort(uri, selfPort)) {
      return true;
    }
    final wsPort = wsWorld?.loopbackPort;
    if (wsPort != null && _isLoopbackUriToPort(uri, wsPort)) {
      return true;
    }
    return false;
  }

  static bool _isLoopbackUriToPort(Uri uri, int port) {
    if (!uri.hasPort || uri.port != port) {
      return false;
    }
    final host = uri.host.toLowerCase();
    return host == '127.0.0.1' ||
        host == 'localhost' ||
        host == '::1' ||
        host == '[::1]';
  }

  Map<String, String> snapshotHeaders(HttpHeaders headers) {
    if (!captureHeaders) {
      return const <String, String>{};
    }

    final captured = <String, String>{};
    headers.forEach((name, values) {
      if (captured.length >= maxHeaderCount) {
        return;
      }
      final safeValue = values
          .map((value) => redact ? _redactor.headerValue(name, value) : value)
          .join(', ');
      final boundedValue = safeValue.length > maxHeaderValueLength
          ? '${safeValue.substring(0, maxHeaderValueLength)}...'
          : safeValue;
      captured[name] = boundedValue;
    });
    return Map<String, String>.unmodifiable(captured);
  }

  void _finish(_CockpitPendingNetworkRecord pending) {
    if (pending.finished) return;
    pending.finished = true;
    _pending.remove(pending.requestId);
    if (pending.countsAsInFlight) {
      pending.countsAsInFlight = false;
      _decrementInFlight();
    }
    _lastActivityAt = DateTime.now().toUtc();
    _entries.add(pending.buildEntry(this));
    while (_entries.length > maxRetainedEntries) {
      _entries.removeFirst();
    }
    if (retainCapturedBodies && captureBodies && maxCapturedBodyEntries > 0) {
      _capturedBodies.remove(pending.requestId);
      _capturedBodies[pending.requestId] = pending.buildCapturedBody(this);
      while (_capturedBodies.length > maxCapturedBodyEntries) {
        _capturedBodies.remove(_capturedBodies.keys.first);
      }
    }
  }

  void _decrementInFlight() {
    if (_inFlightCount > 0) {
      _inFlightCount -= 1;
    }
  }

  void _markRequestStarted(_CockpitPendingNetworkRecord pending) {
    _pending[pending.requestId] = pending;
    _inFlightCount += 1;
    _lastActivityAt = DateTime.now().toUtc();
  }

  void _markActivity(_CockpitPendingNetworkRecord pending) {
    pending.updatedAt = DateTime.now().toUtc();
    _lastActivityAt = pending.updatedAt;
  }

  void _markWebSocketOpened(_CockpitPendingNetworkRecord pending) {
    if (pending.countsAsInFlight) {
      pending.countsAsInFlight = false;
      _decrementInFlight();
    }
    _markActivity(pending);
  }

  void _markSseOpened(_CockpitPendingNetworkRecord pending) {
    if (pending.countsAsInFlight) {
      pending.countsAsInFlight = false;
      _decrementInFlight();
    }
    _markActivity(pending);
  }

  String? previewBytes(
    List<int> bytes, {
    Map<String, String> headers = const <String, String>{},
  }) {
    if (!captureBodies || bytes.isEmpty) return null;
    final value = utf8
        .decode(bytes, allowMalformed: true)
        .replaceAll('\u0000', '');
    if (!redact) return value;
    return _redactor.body(value, contentType: _redactor.contentType(headers));
  }

  bool _matchesQuery(CockpitNetworkEntry entry, CockpitNetworkQuery query) {
    final id = query.id;
    if (id != null && id.isNotEmpty && entry.requestId != id) return false;
    final before = query.before;
    if (before != null && before.isNotEmpty) {
      final entrySequence = int.tryParse(entry.requestId);
      final beforeSequence = int.tryParse(before);
      if (entrySequence == null ||
          beforeSequence == null ||
          entrySequence >= beforeSequence) {
        return false;
      }
    }
    if (query.onlyFailures && !entry.isFailure) {
      return false;
    }
    final method = query.method;
    if (method != null &&
        method.isNotEmpty &&
        entry.method.toUpperCase() != method.toUpperCase()) {
      return false;
    }
    final uriContains = query.uriContains;
    if (uriContains != null &&
        uriContains.isNotEmpty &&
        !entry.uri.contains(uriContains)) {
      return false;
    }
    final statusCodeAtLeast = query.statusCodeAtLeast;
    if (statusCodeAtLeast != null) {
      final statusCode = entry.statusCode;
      if (statusCode == null || statusCode < statusCodeAtLeast) {
        return false;
      }
    }
    return true;
  }

  bool _isIdleFor(Duration quietWindow) {
    if (_inFlightCount != 0) {
      return false;
    }
    final lastActivityAt = _lastActivityAt;
    if (lastActivityAt == null) {
      return true;
    }
    return DateTime.now().toUtc().difference(lastActivityAt) >= quietWindow;
  }

  List<CockpitNetworkEndpointSummary> _summariesFor(
    List<CockpitNetworkEntry> entries,
  ) {
    final buckets = <String, List<CockpitNetworkEntry>>{};
    for (final entry in entries) {
      final pattern = _uriPatternFor(entry.uri);
      final bucketKey = '${entry.method} $pattern';
      buckets.putIfAbsent(bucketKey, () => <CockpitNetworkEntry>[]).add(entry);
    }

    final summaries = buckets.entries
        .map((bucket) {
          final bucketEntries = bucket.value;
          final latestEntry = bucketEntries.reduce((left, right) {
            return left.startedAt.isAfter(right.startedAt) ? left : right;
          });
          final averageDurationMs =
              bucketEntries
                  .map((entry) => entry.durationMs)
                  .fold<int>(0, (total, duration) => total + duration) ~/
              bucketEntries.length;
          return CockpitNetworkEndpointSummary(
            method: latestEntry.method,
            uriPattern: _uriPatternFor(latestEntry.uri),
            requestCount: bucketEntries.length,
            failureCount: bucketEntries
                .where((entry) => entry.isFailure)
                .length,
            averageDurationMs: averageDurationMs,
            lastStatusCode: latestEntry.statusCode,
            latestUri: latestEntry.uri,
          );
        })
        .toList(growable: false);

    summaries.sort((left, right) {
      final failureCompare = right.failureCount.compareTo(left.failureCount);
      if (failureCompare != 0) {
        return failureCompare;
      }
      return right.requestCount.compareTo(left.requestCount);
    });
    return summaries;
  }

  String _uriPatternFor(String rawUri) {
    final uri = Uri.tryParse(rawUri);
    final path = uri?.path;
    if (path == null || path.isEmpty) {
      return rawUri;
    }
    return path;
  }

  static Future<void> _defaultTickHandler(Duration duration) {
    return Future<void>.delayed(duration);
  }
}

final class _CockpitObservedHttpClient implements HttpClient {
  _CockpitObservedHttpClient(this._delegate, {required this.observer});

  final HttpClient _delegate;
  final CockpitHttpNetworkObserver observer;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    final normalizedMethod = method.toUpperCase();
    final pending = observer.captures(normalizedMethod, url)
        ? _CockpitPendingNetworkRecord(
            requestId: observer.nextRequestId(),
            method: normalizedMethod,
            uri: url,
          )
        : null;
    if (pending != null) {
      _captureSafely(() => observer._markRequestStarted(pending));
    }
    try {
      final isInternal = observer._isInternalLoopback(url);
      final wsTransport = observer.wsWorld;
      final HttpClientRequest request;
      if (isInternal) {
        request = await _delegate.openUrl(normalizedMethod, url);
      } else if (wsTransport != null &&
          (url.isScheme('ws') || url.isScheme('wss'))) {
        final match = wsTransport.matchUpgrade(url);
        if (match != null) {
          pending?.setWorldAnswer(
            match.worldName,
            match.ruleId,
            match.mode.name,
          );
          request = await _delegate.openUrl(
            normalizedMethod,
            match.uri.replace(scheme: 'http'),
          );
        } else {
          request = await _delegate.openUrl(normalizedMethod, url);
        }
      } else if (wsTransport != null &&
          normalizedMethod == 'GET' &&
          (url.isScheme('http') || url.isScheme('https')) &&
          wsTransport.hasMatchingRule(url)) {
        request = _CockpitWsUpgradeCandidateRequest(
          method: normalizedMethod,
          uri: url,
          wsTransport: wsTransport,
          delegate: _delegate,
          pending: pending,
          openHttp: () async =>
              await _routeWorld(
                normalizedMethod,
                url,
                pending,
                const <RedirectInfo>[],
                null,
              ) ??
              await _delegate.openUrl(normalizedMethod, url),
        );
      } else {
        final routed = await _routeWorld(
          normalizedMethod,
          url,
          pending,
          const <RedirectInfo>[],
          null,
        );
        request = routed ?? await _delegate.openUrl(normalizedMethod, url);
      }
      return pending == null
          ? request
          : _CockpitObservedHttpClientRequest(
              request,
              observer: observer,
              pending: pending,
            );
    } on Object catch (error) {
      if (pending != null) {
        pending.error = error.toString();
        _captureSafely(() => observer._finish(pending));
      }
      rethrow;
    }
  }

  /// Routes [url] against the active [CockpitHttpWorldTransport], or returns
  /// null when the request passes through to [_delegate].
  Future<HttpClientRequest?> _routeWorld(
    String method,
    Uri url,
    _CockpitPendingNetworkRecord? pending,
    List<RedirectInfo> redirects,
    List<RedirectInfo>? networkRedirects,
  ) async {
    if (observer._isInternalLoopback(url)) {
      return null;
    }
    final transport = observer.world;
    if (transport == null) {
      return null;
    }
    final router = transport.router;
    final assets = transport.assets;
    if (router == null || assets == null) {
      return null;
    }
    final generation = transport.generation;
    final decision = transport.evaluateHead(method, url);
    if (decision == null) {
      return null;
    }
    switch (decision) {
      case CockpitHttpRouteMatched(:final worldName, :final routed):
        final worldRequest = CockpitHttpWorldRequest(
          method: method,
          uri: url,
          worldName: worldName,
          routed: routed,
          assets: assets,
          delegate: _delegate,
          redirects: redirects,
          networkRedirects: networkRedirects,
          connectionTimeout: _delegate.connectionTimeout,
          onWarning: observer.onWorldWarning,
          openHop: (hopMethod, hopUri, hops, sharedRedirects) async =>
              await _routeWorld(
                hopMethod,
                hopUri,
                pending,
                hops,
                sharedRedirects,
              ) ??
              _delegate.openUrl(hopMethod, hopUri),
          answered: (answerWorld, ruleId, mode) {
            pending?.setWorldAnswer(answerWorld, ruleId, mode);
          },
        );
        _trackWorldRequest(transport, worldRequest, generation: generation);
        return worldRequest;
      case CockpitHttpRouteDeferred(:final worldName, :final candidates):
        return CockpitDeferredHttpRequest(
          method: method,
          uri: url,
          worldName: worldName,
          candidates: candidates,
          router: router,
          assets: assets,
          delegate: _delegate,
          networkRedirects: networkRedirects,
          connectionTimeout: _delegate.connectionTimeout,
          onWarning: observer.onWorldWarning,
          onWorldRequest: (worldRequest) => _trackWorldRequest(
            transport,
            worldRequest,
            generation: generation,
          ),
          openHop: (hopMethod, hopUri, hops, sharedRedirects) async =>
              await _routeWorld(
                hopMethod,
                hopUri,
                pending,
                hops,
                sharedRedirects,
              ) ??
              _delegate.openUrl(hopMethod, hopUri),
          answered: (answerWorld, ruleId, mode) {
            pending?.setWorldAnswer(answerWorld, ruleId, mode);
          },
          onUnmatched: (hints) {
            if (pending != null) {
              pending.unmatchedHints = hints;
            }
          },
          onUnmatchedFail: transport.recordUnmatchedFail,
        );
      case CockpitHttpRouteUnmatched(:final policy, :final hints):
        if (pending != null) {
          pending.unmatchedHints = hints;
        }
        switch (policy) {
          case CockpitWorldUnmatchedPolicy.passthrough:
            return null;
          case CockpitWorldUnmatchedPolicy.abort:
            throw HttpException(
              'Unmatched request blocked by world unmatchedPolicy: abort',
              uri: url,
            );
          case CockpitWorldUnmatchedPolicy.fail:
            transport.recordUnmatchedFail();
            throw HttpException(
              'Unmatched request blocked by world unmatchedPolicy: fail',
              uri: url,
            );
        }
    }
  }

  @override
  Future<HttpClientRequest> open(
    String method,
    String host,
    int port,
    String path,
  ) => openUrl(method, _httpUri(host, port, path));

  @override
  Future<HttpClientRequest> get(String host, int port, String path) =>
      open('GET', host, port, path);

  @override
  Future<HttpClientRequest> post(String host, int port, String path) =>
      open('POST', host, port, path);

  @override
  Future<HttpClientRequest> put(String host, int port, String path) =>
      open('PUT', host, port, path);

  @override
  Future<HttpClientRequest> patch(String host, int port, String path) =>
      open('PATCH', host, port, path);

  @override
  Future<HttpClientRequest> delete(String host, int port, String path) =>
      open('DELETE', host, port, path);

  @override
  Future<HttpClientRequest> head(String host, int port, String path) =>
      open('HEAD', host, port, path);

  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);

  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);

  @override
  Future<HttpClientRequest> putUrl(Uri url) => openUrl('PUT', url);

  @override
  Future<HttpClientRequest> patchUrl(Uri url) => openUrl('PATCH', url);

  @override
  Future<HttpClientRequest> deleteUrl(Uri url) => openUrl('DELETE', url);

  @override
  Future<HttpClientRequest> headUrl(Uri url) => openUrl('HEAD', url);

  @override
  set autoUncompress(bool value) => _delegate.autoUncompress = value;

  @override
  bool get autoUncompress => _delegate.autoUncompress;

  @override
  set userAgent(String? value) => _delegate.userAgent = value;

  @override
  String? get userAgent => _delegate.userAgent;

  @override
  set idleTimeout(Duration value) => _delegate.idleTimeout = value;

  @override
  Duration get idleTimeout => _delegate.idleTimeout;

  @override
  set connectionTimeout(Duration? value) => _delegate.connectionTimeout = value;

  @override
  Duration? get connectionTimeout => _delegate.connectionTimeout;

  @override
  set maxConnectionsPerHost(int? value) =>
      _delegate.maxConnectionsPerHost = value;

  @override
  int? get maxConnectionsPerHost => _delegate.maxConnectionsPerHost;

  @override
  set authenticate(
    Future<bool> Function(Uri url, String scheme, String? realm)? f,
  ) => _delegate.authenticate = f;

  @override
  set authenticateProxy(
    Future<bool> Function(String host, int port, String scheme, String? realm)?
    f,
  ) => _delegate.authenticateProxy = f;

  @override
  set badCertificateCallback(
    bool Function(X509Certificate cert, String host, int port)? callback,
  ) => _delegate.badCertificateCallback = callback;

  @override
  set findProxy(String Function(Uri url)? f) => _delegate.findProxy = f;

  @override
  set connectionFactory(
    Future<ConnectionTask<Socket>> Function(
      Uri url,
      String? proxyHost,
      int? proxyPort,
    )?
    f,
  ) => _delegate.connectionFactory = f;

  @override
  set keyLog(Function(String line)? callback) => _delegate.keyLog = callback;

  @override
  void addCredentials(
    Uri url,
    String realm,
    HttpClientCredentials credentials,
  ) => _delegate.addCredentials(url, realm, credentials);

  @override
  void addProxyCredentials(
    String host,
    int port,
    String realm,
    HttpClientCredentials credentials,
  ) => _delegate.addProxyCredentials(host, port, realm, credentials);

  @override
  void close({bool force = false}) => _delegate.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Uri _httpUri(String host, int port, String path) {
  final authorityHost = host.contains(':') && !host.startsWith('[')
      ? '[$host]'
      : host;
  final normalizedPath = path.startsWith('/') ? path : '/$path';
  return Uri.parse('http://$authorityHost:$port$normalizedPath');
}

void _trackWorldRequest(
  CockpitHttpWorldTransport transport,
  CockpitHttpWorldRequest request, {
  required int generation,
}) {
  void Function() unregister = () {};
  unregister = transport.registerActiveCancel((reason) {
    unregister();
    request.abort(HttpException(reason, uri: request.uri));
  }, expectedGeneration: generation);
  request.done.then(
    (response) {
      if (response is CockpitHttpWorldResponse &&
          response.isSseStream &&
          !response.isStreamClosed) {
        response.addOnStreamClosed(unregister);
      } else {
        unregister();
      }
    },
    onError: (Object _, StackTrace _) {
      unregister();
    },
  );
}

final class _CockpitObservedHttpClientRequest implements HttpClientRequest {
  _CockpitObservedHttpClientRequest(
    this._delegate, {
    required this.observer,
    required this.pending,
  });

  final HttpClientRequest _delegate;
  final CockpitHttpNetworkObserver observer;
  final _CockpitPendingNetworkRecord pending;
  Future<HttpClientResponse>? _observedResponseFuture;
  bool _closeCalled = false;

  @override
  HttpHeaders get headers => _delegate.headers;

  @override
  String get method => _delegate.method;

  @override
  Uri get uri => _delegate.uri;

  @override
  Encoding get encoding => _delegate.encoding;

  @override
  set encoding(Encoding value) => _delegate.encoding = value;

  @override
  bool get followRedirects => _delegate.followRedirects;

  @override
  set followRedirects(bool value) => _delegate.followRedirects = value;

  @override
  int get maxRedirects => _delegate.maxRedirects;

  @override
  set maxRedirects(int value) => _delegate.maxRedirects = value;

  @override
  bool get persistentConnection => _delegate.persistentConnection;

  @override
  set persistentConnection(bool value) =>
      _delegate.persistentConnection = value;

  @override
  int get contentLength => _delegate.contentLength;

  @override
  set contentLength(int value) => _delegate.contentLength = value;

  @override
  bool get bufferOutput => _delegate.bufferOutput;

  @override
  set bufferOutput(bool value) => _delegate.bufferOutput = value;

  @override
  HttpConnectionInfo? get connectionInfo => _delegate.connectionInfo;

  @override
  List<Cookie> get cookies => _delegate.cookies;

  @override
  Future<HttpClientResponse> get done =>
      _observedResponseFuture ??= _observeCompletion(_delegate.done);

  @override
  void add(List<int> data) {
    _delegate.add(data);
    _captureSafely(() => pending.captureRequestBytes(data, observer));
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {
    _captureSafely(() {
      pending.error = error.toString();
      observer._markActivity(pending);
      observer._finish(pending);
    });
    _delegate.addError(error, stackTrace);
  }

  @override
  void write(Object? object) {
    final value = '${object ?? ''}';
    _delegate.write(value);
    _captureSafely(
      () => pending.captureRequestBytes(encoding.encode(value), observer),
    );
  }

  @override
  void writeAll(Iterable<Object?> objects, [String separator = '']) {
    final materialized = objects
        .map((object) => '${object ?? ''}')
        .toList(growable: false);
    _delegate.writeAll(materialized, separator);
    if (materialized.isNotEmpty) {
      _captureSafely(
        () => pending.captureRequestBytes(
          encoding.encode(materialized.join(separator)),
          observer,
        ),
      );
    }
  }

  @override
  void writeCharCode(int charCode) {
    _delegate.writeCharCode(charCode);
    _captureSafely(
      () => pending.captureRequestBytes(
        encoding.encode(String.fromCharCode(charCode)),
        observer,
      ),
    );
  }

  @override
  void writeln([Object? object = '']) {
    final value = '${object ?? ''}';
    _delegate.writeln(value);
    _captureSafely(
      () => pending.captureRequestBytes(encoding.encode('$value\n'), observer),
    );
  }

  @override
  Future<void> addStream(Stream<List<int>> stream) {
    return _delegate.addStream(
      stream.map((chunk) {
        _captureSafely(() => pending.captureRequestBytes(chunk, observer));
        return chunk;
      }),
    );
  }

  @override
  Future<void> flush() => _delegate.flush();

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {
    _captureSafely(() {
      pending.error = exception?.toString() ?? 'Request aborted.';
      pending.captureRequestHeaders(
        observer.snapshotHeaders(_delegate.headers),
      );
      observer._markActivity(pending);
      observer._finish(pending);
    });
    _delegate.abort(exception, stackTrace);
  }

  @override
  Future<HttpClientResponse> close() {
    if (_closeCalled) {
      return _observedResponseFuture!;
    }
    _closeCalled = true;
    _captureSafely(
      () => pending.captureRequestHeaders(
        observer.snapshotHeaders(_delegate.headers),
      ),
    );
    pending.requestClosed = true;
    _captureSafely(() => observer._markActivity(pending));
    final closeFuture = _delegate.close();
    final existing = _observedResponseFuture;
    if (existing != null) {
      // _delegate.done is already being observed; suppress duplicate unhandled
      // errors from closeFuture while returning the single wrapped response.
      closeFuture.ignore();
      return existing;
    }
    return _observedResponseFuture = _observeCompletion(closeFuture);
  }

  Future<HttpClientResponse> _observeCompletion(
    Future<HttpClientResponse> completion,
  ) async {
    try {
      final response = await completion;
      pending.statusCode = response.statusCode;
      pending.responseStarted = true;
      _captureSafely(
        () => pending.captureResponseHeaders(
          observer.snapshotHeaders(response.headers),
        ),
      );
      _captureSafely(() => observer._markActivity(pending));
      final contentType = response.headers.value(HttpHeaders.contentTypeHeader);
      final isEventStream =
          contentType != null &&
          contentType.toLowerCase().contains('text/event-stream');
      if (isEventStream) {
        // Streaming SSE responses stay open indefinitely and must not wedge
        // waitForNetworkIdle().
        _captureSafely(() => observer._markSseOpened(pending));
      }
      final isNoBodyResponse =
          response.statusCode == HttpStatus.noContent ||
          response.statusCode == HttpStatus.notModified;
      if (response.statusCode != HttpStatus.switchingProtocols &&
          (response.contentLength == 0 ||
              isNoBodyResponse ||
              method == 'HEAD')) {
        _captureSafely(() => observer._finish(pending));
        return _CockpitObservedHttpClientResponse(
          response,
          observer: observer,
          pending: pending,
          hops: _hops,
          alreadyCompleted: true,
        );
      }
      return _CockpitObservedHttpClientResponse(
        response,
        observer: observer,
        pending: pending,
        hops: _hops,
      );
    } on Object catch (error) {
      pending.error = error.toString();
      _captureSafely(() => observer._finish(pending));
      rethrow;
    }
  }

  /// World redirect hops a handover to the network passed on.
  List<RedirectInfo> get _hops {
    final delegate = _delegate;
    if (delegate is CockpitHttpWorldRequest) {
      return delegate.networkRedirects;
    }
    if (delegate is CockpitDeferredHttpRequest) {
      return delegate.networkRedirects;
    }
    if (delegate is _CockpitWsUpgradeCandidateRequest) {
      return delegate.networkRedirects;
    }
    return const <RedirectInfo>[];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _CockpitObservedHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _CockpitObservedHttpClientResponse(
    this._delegate, {
    required this.observer,
    required this.pending,
    List<RedirectInfo> hops = const <RedirectInfo>[],
    bool alreadyCompleted = false,
  }) : _hops = hops,
       _completed = alreadyCompleted;

  final HttpClientResponse _delegate;
  final CockpitHttpNetworkObserver observer;
  final _CockpitPendingNetworkRecord pending;

  /// Redirect hops mocked before the real delegate took over.
  final List<RedirectInfo> _hops;
  bool _completed;

  @override
  X509Certificate? get certificate => _delegate.certificate;

  @override
  HttpClientResponseCompressionState get compressionState =>
      _delegate.compressionState;

  @override
  int get contentLength => _delegate.contentLength;

  @override
  List<Cookie> get cookies => _delegate.cookies;

  @override
  HttpHeaders get headers => _delegate.headers;

  @override
  bool get isRedirect => _delegate.isRedirect;

  @override
  bool get persistentConnection => _delegate.persistentConnection;

  @override
  String get reasonPhrase => _delegate.reasonPhrase;

  /// A mocked redirect that ends on the network comes with its earlier hops,
  /// because the real response can only list its own.
  @override
  List<RedirectInfo> get redirects => _hops.isEmpty
      ? _delegate.redirects
      : List<RedirectInfo>.unmodifiable(_hops.followedBy(_delegate.redirects));

  @override
  int get statusCode => _delegate.statusCode;

  @override
  Future<HttpClientResponse> redirect([
    String? method,
    Uri? url,
    bool? followLoops,
  ]) async {
    // A caller-driven redirect returns the raw delegate response, which
    // bypasses the observed transform-based finish paths in [listen].
    // The redirect response replaces the original stream, so the pending
    // record must finish now — otherwise it stays in `_pending` forever and
    // `countsAsInFlight` keeps `waitForIdle` timed out for the rest of the
    // session. Record the terminal status/headers of the redirect hop
    // before handing the raw response to the caller.
    try {
      final response = await _delegate.redirect(method, url, followLoops);
      if (!_completed) {
        _completed = true;
        pending.statusCode = response.statusCode;
        _captureSafely(
          () => pending.captureResponseHeaders(
            observer.snapshotHeaders(response.headers),
          ),
        );
        _captureSafely(() {
          observer._markActivity(pending);
          observer._finish(pending);
        });
      }
      return response;
    } on Object catch (error) {
      if (!_completed) {
        _completed = true;
        pending.error = error.toString();
        _captureSafely(() => observer._finish(pending));
      }
      rethrow;
    }
  }

  @override
  Future<Socket> detachSocket() async {
    try {
      pending.statusCode = _delegate.statusCode;
      pending.responseStarted = true;
      _captureSafely(
        () => pending.captureResponseHeaders(
          observer.snapshotHeaders(_delegate.headers),
        ),
      );
      if (_delegate.statusCode != HttpStatus.switchingProtocols) {
        _captureSafely(() => observer._finish(pending));
        return await _delegate.detachSocket();
      }
      pending.webSocketOpened = true;
      _captureSafely(() => observer._markWebSocketOpened(pending));
      final socket = await _delegate.detachSocket();
      return _CockpitObservedWebSocket(
        socket,
        observer: observer,
        pending: pending,
      );
    } on Object catch (error) {
      pending.error = error.toString();
      _captureSafely(() => observer._finish(pending));
      rethrow;
    }
  }

  @override
  HttpConnectionInfo? get connectionInfo => _delegate.connectionInfo;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    final observed = _delegate.transform<List<int>>(
      StreamTransformer<List<int>, List<int>>.fromHandlers(
        handleData: (chunk, sink) {
          _captureSafely(() => pending.captureResponseBytes(chunk, observer));
          sink.add(chunk);
        },
        handleError: (error, stackTrace, sink) {
          if (!_completed) {
            _completed = true;
            pending.statusCode = _delegate.statusCode;
            _captureSafely(
              () => pending.captureResponseHeaders(
                observer.snapshotHeaders(_delegate.headers),
              ),
            );
            pending.error = error.toString();
            _captureSafely(() {
              observer._markActivity(pending);
              observer._finish(pending);
            });
          }
          sink.addError(error, stackTrace);
        },
        handleDone: (sink) {
          if (!_completed) {
            _completed = true;
            pending.statusCode = _delegate.statusCode;
            _captureSafely(
              () => pending.captureResponseHeaders(
                observer.snapshotHeaders(_delegate.headers),
              ),
            );
            _captureSafely(() => observer._finish(pending));
          }
          sink.close();
        },
      ),
    );
    final subscription = observed.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
    return _CockpitObservedStreamSubscription<List<int>>(
      subscription,
      onCancel: () {
        if (_completed) return;
        _completed = true;
        pending.statusCode = _delegate.statusCode;
        pending.responseCancelled = true;
        _captureSafely(
          () => pending.captureResponseHeaders(
            observer.snapshotHeaders(_delegate.headers),
          ),
        );
        _captureSafely(() {
          observer._markActivity(pending);
          observer._finish(pending);
        });
      },
    );
  }

  @override
  Future<E> drain<E>([E? futureValue]) async {
    await listen(null).asFuture<void>();
    return futureValue as E;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _CockpitObservedStreamSubscription<T>
    implements StreamSubscription<T> {
  _CockpitObservedStreamSubscription(this._delegate, {required this.onCancel});

  final StreamSubscription<T> _delegate;
  final void Function() onCancel;
  bool _cancelled = false;

  @override
  Future<void> cancel() {
    if (!_cancelled) {
      _cancelled = true;
      _captureSafely(onCancel);
    }
    return _delegate.cancel();
  }

  @override
  void onData(void Function(T data)? handleData) =>
      _delegate.onData(handleData);

  @override
  void onError(Function? handleError) => _delegate.onError(handleError);

  @override
  void onDone(void Function()? handleDone) => _delegate.onDone(handleDone);

  @override
  void pause([Future<void>? resumeSignal]) => _delegate.pause(resumeSignal);

  @override
  void resume() => _delegate.resume();

  @override
  bool get isPaused => _delegate.isPaused;

  @override
  Future<E> asFuture<E>([E? futureValue]) => _delegate.asFuture(futureValue);
}

final class _CockpitObservedWebSocket extends Stream<Uint8List>
    implements Socket {
  _CockpitObservedWebSocket(
    this._delegate, {
    required this.observer,
    required this.pending,
  }) : _sent = CockpitWebSocketFrameDecoder(
         maxPreviewBytes: observer.maxWebSocketPreviewBytes,
         onFrame: (frame) => pending.captureWebSocketFrame(
           frame,
           CockpitWebSocketDirection.sent,
           observer,
         ),
       ),
       _received = CockpitWebSocketFrameDecoder(
         maxPreviewBytes: observer.maxWebSocketPreviewBytes,
         onFrame: (frame) => pending.captureWebSocketFrame(
           frame,
           CockpitWebSocketDirection.received,
           observer,
         ),
       );

  final Socket _delegate;
  final CockpitHttpNetworkObserver observer;
  final _CockpitPendingNetworkRecord pending;
  final CockpitWebSocketFrameDecoder _sent;
  final CockpitWebSocketFrameDecoder _received;

  @override
  InternetAddress get address => _delegate.address;

  @override
  InternetAddress get remoteAddress => _delegate.remoteAddress;

  @override
  int get port => _delegate.port;

  @override
  int get remotePort => _delegate.remotePort;

  @override
  Encoding get encoding => _delegate.encoding;

  @override
  set encoding(Encoding value) => _delegate.encoding = value;

  @override
  Future<dynamic> get done => _delegate.done;

  @override
  void add(List<int> data) {
    _delegate.add(data);
    _captureSafely(() => _sent.add(data));
  }

  @override
  void write(Object? object) {
    final value = '${object ?? ''}';
    _delegate.write(value);
    _captureSafely(() => _sent.add(encoding.encode(value)));
  }

  @override
  void writeAll(Iterable<Object?> objects, [String separator = '']) {
    var first = true;
    _delegate.writeAll(
      objects.map((object) {
        final value = '${object ?? ''}';
        _captureSafely(
          () => _sent.add(encoding.encode('${first ? '' : separator}$value')),
        );
        first = false;
        return value;
      }),
      separator,
    );
  }

  @override
  void writeCharCode(int charCode) {
    _delegate.writeCharCode(charCode);
    _captureSafely(
      () => _sent.add(encoding.encode(String.fromCharCode(charCode))),
    );
  }

  @override
  void writeln([Object? object = '']) {
    final value = '${object ?? ''}';
    _delegate.writeln(value);
    _captureSafely(() => _sent.add(encoding.encode('$value\n')));
  }

  @override
  Future<void> addStream(Stream<List<int>> stream) {
    return _delegate.addStream(
      stream.map((chunk) {
        _captureSafely(() => _sent.add(chunk));
        return chunk;
      }),
    );
  }

  @override
  Future<void> flush() => _delegate.flush();

  @override
  Future<dynamic> close() async {
    pending.webSocketClosing = true;
    _captureSafely(() => observer._markActivity(pending));
    try {
      return await _delegate.close();
    } finally {
      _captureSafely(_complete);
    }
  }

  @override
  void destroy() {
    _delegate.destroy();
    _captureSafely(_complete);
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {
    _delegate.addError(error, stackTrace);
  }

  @override
  bool setOption(SocketOption option, bool enabled) =>
      _delegate.setOption(option, enabled);

  @override
  Uint8List getRawOption(RawSocketOption option) =>
      _delegate.getRawOption(option);

  @override
  void setRawOption(RawSocketOption option) => _delegate.setRawOption(option);

  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    final observed = _delegate.transform<Uint8List>(
      StreamTransformer<Uint8List, Uint8List>.fromHandlers(
        handleData: (chunk, sink) {
          _captureSafely(() => _received.add(chunk));
          sink.add(chunk);
        },
        handleError: (error, stackTrace, sink) {
          _captureSafely(() => _complete(error: error));
          sink.addError(error, stackTrace);
        },
        handleDone: (sink) {
          _captureSafely(_complete);
          sink.close();
        },
      ),
    );
    final subscription = observed.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
    return _CockpitObservedStreamSubscription<Uint8List>(
      subscription,
      onCancel: _complete,
    );
  }

  void _complete({Object? error}) {
    if (pending.finished) return;
    pending.webSocketClosed = true;
    if (error != null) pending.error = error.toString();
    observer._markActivity(pending);
    observer._finish(pending);
  }
}

final class _CockpitWsUpgradeCandidateRequest implements HttpClientRequest {
  _CockpitWsUpgradeCandidateRequest({
    required this.method,
    required this.uri,
    required CockpitWsWorldTransport wsTransport,
    required HttpClient delegate,
    required _CockpitPendingNetworkRecord? pending,
    required Future<HttpClientRequest> Function() openHttp,
  }) : _wsTransport = wsTransport,
       _delegate = delegate,
       _pending = pending,
       _openHttp = openHttp;

  @override
  final String method;
  @override
  final Uri uri;
  final CockpitWsWorldTransport _wsTransport;
  final HttpClient _delegate;
  final _CockpitPendingNetworkRecord? _pending;
  final Future<HttpClientRequest> Function() _openHttp;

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
  final BytesBuilder _body = BytesBuilder(copy: false);
  final Completer<HttpClientResponse> _doneCompleter =
      Completer<HttpClientResponse>();
  HttpClientRequest? _activeRequest;
  bool _closeStarted = false;
  bool _aborted = false;
  Object? _abortError;
  StackTrace? _abortStackTrace;

  List<RedirectInfo> get networkRedirects {
    final active = _activeRequest;
    if (active is CockpitHttpWorldRequest) {
      return active.networkRedirects;
    }
    if (active is CockpitDeferredHttpRequest) {
      return active.networkRedirects;
    }
    return const <RedirectInfo>[];
  }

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
    if (!_aborted && data.isNotEmpty) {
      _body.add(data);
    }
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      abort(error, stackTrace);

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await for (final chunk in stream) {
      if (_aborted) {
        break;
      }
      _body.add(chunk);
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
  void writeCharCode(int charCode) =>
      add(_encoding.encode(String.fromCharCode(charCode)));

  @override
  void writeln([Object? object = '']) =>
      add(_encoding.encode('${object ?? ''}\n'));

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
    unawaited(_dispatch());
    return _doneCompleter.future;
  }

  Future<void> _dispatch() async {
    try {
      final upgradeValues = headers[HttpHeaders.upgradeHeader];
      final isWebSocketUpgrade =
          upgradeValues != null &&
          upgradeValues.any(
            (value) => value
                .split(',')
                .any((token) => token.trim().toLowerCase() == 'websocket'),
          );
      final match = isWebSocketUpgrade ? _wsTransport.matchUpgrade(uri) : null;

      final HttpClientRequest target;
      final bool isWsStub;
      if (match != null) {
        isWsStub = true;
        _pending?.setWorldAnswer(
          match.worldName,
          match.ruleId,
          match.mode.name,
        );
        target = await _delegate.openUrl(
          method,
          match.uri.replace(scheme: 'http'),
        );
      } else {
        isWsStub = false;
        target = await _openHttp();
      }

      _activeRequest = target;
      _copyTo(target, isWsStub: isWsStub);
      final bodyBytes = _body.takeBytes();
      if (!isWsStub && bodyBytes.isNotEmpty) {
        target.contentLength = bodyBytes.length;
        target.add(bodyBytes);
      } else if (!isWsStub && headers.contentLength == 0) {
        target.contentLength = 0;
      }
      if (_aborted) {
        target.abort(_abortError, _abortStackTrace);
        Error.throwWithStackTrace(
          _abortError ?? HttpException('Request aborted', uri: uri),
          _abortStackTrace ?? StackTrace.current,
        );
      }
      final response = await target.close();
      if (!_doneCompleter.isCompleted) {
        _doneCompleter.complete(response);
      }
    } on Object catch (error, stackTrace) {
      if (!_doneCompleter.isCompleted) {
        _doneCompleter.completeError(error, stackTrace);
      }
    }
  }

  void _copyTo(HttpClientRequest target, {required bool isWsStub}) {
    target
      ..followRedirects = followRedirects
      ..maxRedirects = maxRedirects
      ..persistentConnection = persistentConnection
      ..bufferOutput = bufferOutput;
    if (target is CockpitHttpWorldRequest ||
        target is CockpitDeferredHttpRequest) {
      target.encoding = _encoding;
    }
    headers.forEach((name, values) {
      if (isWsStub &&
          (name == HttpHeaders.hostHeader ||
              name == HttpHeaders.contentLengthHeader ||
              name == HttpHeaders.transferEncodingHeader)) {
        return;
      }
      target.headers.set(name, values);
    });
    if (cookies.isNotEmpty) {
      target.cookies.addAll(cookies);
    }
  }
}

void _captureSafely(void Function() capture) {
  try {
    capture();
  } on Object {
    // Diagnostics are strictly passive and must not enter the user data path.
  }
}

final class _CockpitPendingNetworkRecord {
  _CockpitPendingNetworkRecord({
    required this.requestId,
    required this.method,
    required this.uri,
  }) : startedAt = DateTime.now().toUtc();

  final String requestId;
  final String method;
  final Uri uri;
  final DateTime startedAt;
  DateTime updatedAt = DateTime.now().toUtc();
  final BytesBuilder _requestBytes = BytesBuilder(copy: false);
  final BytesBuilder _responseBytes = BytesBuilder(copy: false);
  final BytesBuilder _capturedRequestBytes = BytesBuilder(copy: false);
  final BytesBuilder _capturedResponseBytes = BytesBuilder(copy: false);
  final ListQueue<CockpitWebSocketFrame> _webSocketFrames =
      ListQueue<CockpitWebSocketFrame>();
  Map<String, String> requestHeaders = const <String, String>{};
  Map<String, String> responseHeaders = const <String, String>{};
  int? statusCode;
  String? error;
  bool requestTruncated = false;
  bool responseTruncated = false;
  bool capturedRequestTruncated = false;
  bool capturedResponseTruncated = false;
  bool requestClosed = false;
  bool responseStarted = false;
  bool responseCancelled = false;
  bool webSocketOpened = false;
  bool webSocketClosing = false;
  bool webSocketClosed = false;
  bool finished = false;
  bool countsAsInFlight = true;
  int requestBodyBytes = 0;
  int responseBodyBytes = 0;
  int sentWebSocketFrames = 0;
  int receivedWebSocketFrames = 0;
  int sentWebSocketBytes = 0;
  int receivedWebSocketBytes = 0;
  int _webSocketSequence = 0;

  /// Atomic world rule marker captured per answered hop.
  CockpitWorldMarker? worldMarker;

  /// Near-miss diagnostics when no active world rule matched.
  List<CockpitWorldUnmatchedHint> unmatchedHints =
      const <CockpitWorldUnmatchedHint>[];

  void setWorldAnswer(String worldName, String ruleId, String mode) {
    worldMarker = CockpitWorldMarker(
      world: worldName,
      ruleId: ruleId,
      mode: mode,
    );
  }

  void captureRequestHeaders(Map<String, String> headers) {
    requestHeaders = headers;
  }

  void captureResponseHeaders(Map<String, String> headers) {
    responseHeaders = headers;
  }

  void captureRequestBytes(
    List<int> bytes,
    CockpitHttpNetworkObserver observer,
  ) {
    requestBodyBytes += bytes.length;
    observer._markActivity(this);
    if (!observer.captureBodies) {
      return;
    }
    _appendBounded(
      _requestBytes,
      bytes,
      observer.maxBodyBytes,
      isTruncated: () => requestTruncated,
      markTruncated: () => requestTruncated = true,
    );
    if (observer.retainCapturedBodies) {
      _appendBounded(
        _capturedRequestBytes,
        bytes,
        observer.maxCapturedBodyBytes,
        isTruncated: () => capturedRequestTruncated,
        markTruncated: () => capturedRequestTruncated = true,
      );
    }
  }

  void captureResponseBytes(
    List<int> bytes,
    CockpitHttpNetworkObserver observer,
  ) {
    responseBodyBytes += bytes.length;
    observer._markActivity(this);
    if (!observer.captureBodies) {
      return;
    }
    _appendBounded(
      _responseBytes,
      bytes,
      observer.maxBodyBytes,
      isTruncated: () => responseTruncated,
      markTruncated: () => responseTruncated = true,
    );
    if (observer.retainCapturedBodies) {
      _appendBounded(
        _capturedResponseBytes,
        bytes,
        observer.maxCapturedBodyBytes,
        isTruncated: () => capturedResponseTruncated,
        markTruncated: () => capturedResponseTruncated = true,
      );
    }
  }

  static void _appendBounded(
    BytesBuilder builder,
    List<int> bytes,
    int maxBytes, {
    required bool Function() isTruncated,
    required void Function() markTruncated,
  }) {
    if (isTruncated()) {
      return;
    }
    final remaining = maxBytes - builder.length;
    if (remaining <= 0) {
      markTruncated();
      return;
    }
    if (bytes.length > remaining) {
      builder.add(bytes.sublist(0, remaining));
      markTruncated();
      return;
    }
    builder.add(bytes);
  }

  CockpitCapturedNetworkBody buildCapturedBody(
    CockpitHttpNetworkObserver observer,
  ) {
    return CockpitCapturedNetworkBody(
      requestId: requestId,
      requestBody: observer.previewBytes(
        _capturedRequestBytes.toBytes(),
        headers: requestHeaders,
      ),
      responseBody: observer.previewBytes(
        _capturedResponseBytes.toBytes(),
        headers: responseHeaders,
      ),
      requestBodyTruncated: capturedRequestTruncated,
      responseBodyTruncated: capturedResponseTruncated,
    );
  }

  void captureWebSocketFrame(
    CockpitDecodedWebSocketFrame decoded,
    CockpitWebSocketDirection direction,
    CockpitHttpNetworkObserver observer,
  ) {
    _webSocketSequence += 1;
    if (direction == CockpitWebSocketDirection.sent) {
      sentWebSocketFrames += 1;
      sentWebSocketBytes += decoded.payloadBytes;
    } else {
      receivedWebSocketFrames += 1;
      receivedWebSocketBytes += decoded.payloadBytes;
    }
    final preview =
        decoded.previewBytes.isEmpty ||
            !decoded.textPayload ||
            decoded.compressed
        ? null
        : utf8
              .decode(decoded.previewBytes, allowMalformed: true)
              .replaceAll('\u0000', '');
    _webSocketFrames.add(
      CockpitWebSocketFrame(
        sequence: _webSocketSequence,
        direction: direction,
        kind: _webSocketFrameKind(decoded.opcode),
        at: DateTime.now().toUtc(),
        payloadBytes: decoded.payloadBytes,
        finalFragment: decoded.finalFragment,
        compressed: decoded.compressed,
        preview: preview == null || !observer.redact
            ? preview
            : CockpitHttpNetworkObserver._redactor.text(preview),
      ),
    );
    final frameLimit = observer.maxWebSocketFrames < 0
        ? 0
        : observer.maxWebSocketFrames;
    while (_webSocketFrames.length > frameLimit) {
      _webSocketFrames.removeFirst();
    }
    if (decoded.opcode == 8) {
      if (direction == CockpitWebSocketDirection.received) {
        webSocketClosed = true;
        scheduleMicrotask(() => _captureSafely(() => observer._finish(this)));
      } else {
        webSocketClosing = true;
      }
    }
    observer._markActivity(this);
  }

  CockpitNetworkEntry buildEntry(CockpitHttpNetworkObserver observer) {
    final state = error != null
        ? CockpitNetworkState.failed
        : webSocketOpened
        ? (webSocketClosed
              ? CockpitNetworkState.closed
              : webSocketClosing
              ? CockpitNetworkState.closing
              : CockpitNetworkState.open)
        : responseCancelled
        ? CockpitNetworkState.cancelled
        : finished
        ? CockpitNetworkState.complete
        : responseStarted
        ? CockpitNetworkState.receiving
        : requestClosed
        ? CockpitNetworkState.waiting
        : CockpitNetworkState.sending;
    return CockpitNetworkEntry(
      requestId: requestId,
      method: method,
      uri: observer.redact
          ? CockpitHttpNetworkObserver._redactor.uri(uri).toString()
          : uri.toString(),
      startedAt: startedAt,
      durationMs: DateTime.now().toUtc().difference(startedAt).inMilliseconds,
      protocol: webSocketOpened
          ? CockpitNetworkProtocol.webSocket
          : CockpitNetworkProtocol.http,
      state: state,
      updatedAt: updatedAt,
      statusCode: statusCode,
      requestHeaders: requestHeaders,
      responseHeaders: responseHeaders,
      requestBodyPreview: observer.previewBytes(
        _requestBytes.toBytes(),
        headers: requestHeaders,
      ),
      responseBodyPreview: observer.previewBytes(
        _responseBytes.toBytes(),
        headers: responseHeaders,
      ),
      requestBodyBytes: requestBodyBytes,
      responseBodyBytes: responseBodyBytes,
      requestBodyTruncated: requestTruncated,
      responseBodyTruncated: responseTruncated,
      webSocket: webSocketOpened
          ? CockpitWebSocketActivity(
              sentFrames: sentWebSocketFrames,
              receivedFrames: receivedWebSocketFrames,
              sentBytes: sentWebSocketBytes,
              receivedBytes: receivedWebSocketBytes,
              recentFrames: List<CockpitWebSocketFrame>.unmodifiable(
                _webSocketFrames,
              ),
              framesTruncated:
                  sentWebSocketFrames + receivedWebSocketFrames >
                  _webSocketFrames.length,
            )
          : null,
      error: error == null || !observer.redact
          ? error
          : CockpitHttpNetworkObserver._redactor.text(error!),
      world: worldMarker,
      unmatchedHints: unmatchedHints,
    );
  }
}

CockpitWebSocketFrameKind _webSocketFrameKind(int opcode) => switch (opcode) {
  0 => CockpitWebSocketFrameKind.continuation,
  1 => CockpitWebSocketFrameKind.text,
  2 => CockpitWebSocketFrameKind.binary,
  8 => CockpitWebSocketFrameKind.close,
  9 => CockpitWebSocketFrameKind.ping,
  10 => CockpitWebSocketFrameKind.pong,
  _ => throw StateError('Unsupported WebSocket opcode $opcode.'),
};
