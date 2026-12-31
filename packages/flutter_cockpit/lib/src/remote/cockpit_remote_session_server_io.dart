import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cockpit_protocol/cockpit_protocol.dart';

import 'cockpit_remote_session_configuration.dart';
import 'cockpit_remote_session_endpoint_handler.dart';

final class CockpitRemoteSessionServer {
  CockpitRemoteSessionServer({
    required CockpitRemoteSessionConfiguration configuration,
    required CockpitRemoteSessionStatusProvider statusProvider,
    CockpitRemoteSessionReadyProvider? readyProvider,
    required CockpitRemoteSessionSnapshotProvider snapshotProvider,
    required CockpitRemoteSessionCommandExecutor commandExecutor,
    CockpitRemoteViewportResizer? viewportResizer,
    CockpitRemoteRuntimeStepDrainer? runtimeStepDrainer,
    required CockpitRemoteRecordingStarter startRecording,
    required CockpitRemoteRecordingStopper stopRecording,
    CockpitRemoteInteractionRecorderProvider? recorderProvider,
    CockpitRemoteWorldControllerProvider? worldControllerProvider,
    CockpitRemoteUiIdleWaiter? waitForUiIdle,
    CockpitRemoteBootstrapReleaseHandler? onBootstrapRelease,
    CockpitRemoteCapturedBodyReader? capturedBodyReader,
    CockpitRemotePerformanceStarter? startPerformance,
    CockpitRemotePerformanceStopper? stopPerformance,
    CockpitRemoteArtifactTempFileFactory? artifactTempFileFactory,
    void Function(String reason)? onCommandTimeout,
    Duration bodyReadTimeout = _defaultBodyReadTimeout,
  }) : _configuration = configuration,
       _bodyReadTimeout = _validateBodyReadTimeout(bodyReadTimeout),
       _endpointHandler = CockpitRemoteSessionEndpointHandler(
         configuration: configuration,
         statusProvider: statusProvider,
         readyProvider: readyProvider,
         snapshotProvider: snapshotProvider,
         commandExecutor: commandExecutor,
         viewportResizer: viewportResizer,
         runtimeStepDrainer: runtimeStepDrainer,
         startRecording: startRecording,
         stopRecording: stopRecording,
         recorderProvider: recorderProvider,
         worldControllerProvider: worldControllerProvider,
         waitForUiIdle: waitForUiIdle,
         onBootstrapRelease: onBootstrapRelease,
         capturedBodyReader: capturedBodyReader,
         startPerformance: startPerformance,
         stopPerformance: stopPerformance,
         artifactTempFileFactory: artifactTempFileFactory,
         onCommandTimeout: onCommandTimeout,
       );

  final CockpitRemoteSessionConfiguration _configuration;
  final Duration _bodyReadTimeout;
  final CockpitRemoteSessionEndpointHandler _endpointHandler;

  HttpServer? _server;
  StreamSubscription<HttpRequest>? _subscription;
  Uri? _baseUri;

  bool get isRunning => _server != null;
  Uri? get baseUri => _baseUri;

  Future<void> start() async {
    if (isRunning || !_configuration.enabled) {
      return;
    }

    final server = await HttpServer.bind(
      _configuration.host,
      _configuration.port,
    );
    _server = server;
    _baseUri = Uri(
      scheme: 'http',
      host: _configuration.host,
      port: server.port,
      path: _configuration.normalizedRoutePrefix,
    );
    _subscription = server.listen(_handleRequest);
  }

  Future<void> close() async {
    await _endpointHandler.close();
    await _subscription?.cancel();
    await _server?.close(force: true);
    _subscription = null;
    _server = null;
    _baseUri = null;
  }

  Future<void> _handleRequest(HttpRequest request) async {
    try {
      final hostHeader = _readSingleHeader(
        request.headers,
        HttpHeaders.hostHeader,
      );
      if (hostHeader.status == _HeaderReadStatus.duplicate) {
        await _bestEffortErrorResponse(
          request.response,
          HttpStatus.badRequest,
          const <String, Object?>{
            'error': 'invalidHeaders',
            'message': 'Duplicate Host header is not allowed.',
          },
        );
        return;
      }
      if (hostHeader.status == _HeaderReadStatus.absent ||
          !_isAllowedHost(hostHeader.value!)) {
        await _bestEffortErrorResponse(
          request.response,
          HttpStatus.forbidden,
          const <String, Object?>{
            'error': 'invalidHost',
            'message': 'Request Host header is not allowed.',
          },
        );
        return;
      }

      final originHeader = _readSingleHeader(request.headers, 'origin');
      if (originHeader.status == _HeaderReadStatus.duplicate) {
        await _bestEffortErrorResponse(
          request.response,
          HttpStatus.badRequest,
          const <String, Object?>{
            'error': 'invalidHeaders',
            'message': 'Duplicate Origin header is not allowed.',
          },
        );
        return;
      }
      final allowedOrigin = _configuration.allowedOrigin;
      if (originHeader.status == _HeaderReadStatus.present) {
        final origin = originHeader.value!.trim();
        if (allowedOrigin == null ||
            origin.toLowerCase() == 'null' ||
            origin != allowedOrigin) {
          if (allowedOrigin != null) {
            request.response.headers.set(HttpHeaders.varyHeader, 'Origin');
          }
          await _bestEffortErrorResponse(
            request.response,
            HttpStatus.forbidden,
            const <String, Object?>{
              'error': 'originNotAllowed',
              'message': 'Request Origin header is not allowed.',
            },
          );
          return;
        }
      }

      if (allowedOrigin != null) {
        _applyCorsHeaders(request.response.headers, allowedOrigin);
        if (request.method == 'OPTIONS') {
          _applyCorsPreflightHeaders(request.response.headers);
          request.response.statusCode = HttpStatus.noContent;
          await request.response.close();
          return;
        }
      }

      final xTokenHeader = _readSingleHeader(
        request.headers,
        'x-cockpit-token',
      );
      final authHeader = _readSingleHeader(
        request.headers,
        HttpHeaders.authorizationHeader,
      );
      if (xTokenHeader.status == _HeaderReadStatus.duplicate ||
          authHeader.status == _HeaderReadStatus.duplicate ||
          !_isAuthorized(
            xToken: xTokenHeader.value,
            authorization: authHeader.value,
          )) {
        await _bestEffortErrorResponse(
          request.response,
          HttpStatus.unauthorized,
          const <String, Object?>{
            'error': 'unauthorized',
            'message': 'Missing or invalid remote session credentials.',
          },
        );
        return;
      }

      final contentTypeHeader = _readSingleHeader(
        request.headers,
        HttpHeaders.contentTypeHeader,
      );
      if (contentTypeHeader.status == _HeaderReadStatus.duplicate) {
        await _bestEffortErrorResponse(
          request.response,
          HttpStatus.badRequest,
          const <String, Object?>{
            'error': 'invalidHeaders',
            'message': 'Duplicate Content-Type header is not allowed.',
          },
        );
        return;
      }
      // Strictly bypass the 1 MiB JSON cap and application/json Content-Type
      // requirement on raw binary world asset uploads (PUT /world/assets/<sha256>).
      if (_isWorldAssetUpload(request.method, request.uri.path)) {
        if (request.contentLength > cockpitWorldAssetMaximumBytes) {
          await _bestEffortErrorResponse(
            request.response,
            HttpStatus.requestEntityTooLarge,
            const <String, Object?>{
              'error': 'assetTooLarge',
              'message':
                  'Asset exceeds the $cockpitWorldAssetMaximumBytes byte single-asset limit.',
            },
            closeConnection: true,
          );
          return;
        }
        var timedOut = false;
        final assetStream = _withIdleTimeout(
          request,
          _bodyReadTimeout,
          onTimeout: () => timedOut = true,
        );
        final response = await _endpointHandler.handle(
          CockpitRemoteSessionEndpointRequest(
            method: request.method,
            uri: request.uri,
            binaryStream: assetStream,
            contentType: contentTypeHeader.value,
            contentLength: request.contentLength >= 0
                ? request.contentLength
                : null,
          ),
        );
        if (timedOut) {
          await _writeCloseErrorResponse(
            request.response,
            HttpStatus.requestTimeout,
            const <String, Object?>{
              'error': 'requestTimeout',
              'message': 'Timed out while reading world asset body.',
            },
          );
          return;
        }
        if (response.statusCode == HttpStatus.requestEntityTooLarge) {
          await _writeCloseErrorResponse(
            request.response,
            response.statusCode,
            response.jsonBody ?? const <String, Object?>{},
          );
          return;
        }
        await _writeResponse(request.response, response);
        return;
      }

      if (request.contentLength > _maxRequestBytes) {
        throw const _CockpitRequestTooLarge();
      }
      final hasJsonContentType =
          contentTypeHeader.value != null &&
          _isJsonContentType(contentTypeHeader.value!);
      if (request.method == 'POST') {
        if (contentTypeHeader.status == _HeaderReadStatus.present &&
            !hasJsonContentType) {
          await _bestEffortErrorResponse(
            request.response,
            HttpStatus.unsupportedMediaType,
            const <String, Object?>{
              'error': 'unsupportedMediaType',
              'message':
                  'POST requests must use Content-Type: application/json.',
            },
          );
          return;
        }
        if (contentTypeHeader.status == _HeaderReadStatus.absent &&
            request.contentLength > 0) {
          await _bestEffortErrorResponse(
            request.response,
            HttpStatus.unsupportedMediaType,
            const <String, Object?>{
              'error': 'unsupportedMediaType',
              'message':
                  'POST requests with a JSON body must use Content-Type: application/json.',
            },
          );
          return;
        }
      }

      final bodyText = await _readRequestBody(request);
      if (request.method == 'POST' &&
          bodyText.isNotEmpty &&
          !hasJsonContentType) {
        await _bestEffortErrorResponse(
          request.response,
          HttpStatus.unsupportedMediaType,
          const <String, Object?>{
            'error': 'unsupportedMediaType',
            'message':
                'POST requests with a JSON body must use Content-Type: application/json.',
          },
        );
        return;
      }

      Map<String, Object?> jsonBody = const <String, Object?>{};
      if (bodyText.isNotEmpty) {
        final decoded = jsonDecode(bodyText);
        if (decoded is! Map<Object?, Object?>) {
          throw const FormatException('Request body must be a JSON object.');
        }
        jsonBody = Map<String, Object?>.from(decoded);
      }
      final response = await _endpointHandler.handle(
        CockpitRemoteSessionEndpointRequest(
          method: request.method,
          uri: request.uri,
          jsonBody: jsonBody,
        ),
      );
      await _writeResponse(request.response, response);
    } on _CockpitRequestTooLarge {
      await _bestEffortErrorResponse(
        request.response,
        HttpStatus.requestEntityTooLarge,
        const <String, Object?>{
          'error': 'requestTooLarge',
          'message': 'Request body exceeds the 1 MiB limit.',
        },
        closeConnection: true,
      );
    } on _CockpitRequestTimeout {
      await _bestEffortErrorResponse(
        request.response,
        HttpStatus.requestTimeout,
        const <String, Object?>{
          'error': 'requestTimeout',
          'message': 'Timed out while reading request body.',
        },
        closeConnection: true,
      );
    } on FormatException catch (error) {
      await _bestEffortErrorResponse(request.response, HttpStatus.badRequest, {
        'error': 'invalidPayload',
        'message': error.message,
      });
    } catch (error) {
      await _bestEffortErrorResponse(
        request.response,
        HttpStatus.internalServerError,
        {'error': 'serverError', 'message': error.toString()},
      );
    }
  }

  bool _isAllowedHost(String rawHost) {
    final host = _extractValidatedHost(rawHost);
    if (host == null) {
      return false;
    }
    return _allowedHosts().contains(host);
  }

  Set<String> _allowedHosts() {
    final allowed = <String>{'127.0.0.1', 'localhost', '[::1]'};
    void addHost(String? raw) {
      if (raw == null) return;
      final normalized = raw.trim().toLowerCase();
      if (normalized.isEmpty) return;
      if (normalized.contains(':') && !normalized.startsWith('[')) {
        allowed.add('[$normalized]');
      } else {
        allowed.add(normalized);
      }
    }

    addHost(_configuration.host);
    addHost(_server?.address.address);
    addHost(_server?.address.host);
    return allowed;
  }

  void _applyCorsHeaders(HttpHeaders headers, String allowedOrigin) {
    headers.set('access-control-allow-origin', allowedOrigin);
    headers.set(HttpHeaders.varyHeader, 'Origin');
  }

  bool _isWorldAssetUpload(String method, String path) {
    if (method != 'PUT') {
      return false;
    }
    final prefix = _configuration.normalizedRoutePrefix;
    final routePath = prefix.isEmpty
        ? path
        : (path.startsWith('$prefix/') ? path.substring(prefix.length) : null);
    if (routePath == null || !routePath.startsWith('/world/assets/')) {
      return false;
    }
    final remainder = routePath.substring('/world/assets/'.length);
    return remainder.isNotEmpty && !remainder.contains('/');
  }

  void _applyCorsPreflightHeaders(HttpHeaders headers) {
    headers.set('access-control-allow-methods', 'GET, POST, PUT, OPTIONS');
    headers.set(
      'access-control-allow-headers',
      'Authorization, Content-Type, X-Cockpit-Token',
    );
  }

  bool _isAuthorized({String? xToken, String? authorization}) {
    final expected = _configuration.authToken;
    if (expected.isEmpty) return true;
    // Native clients authenticate through headers. Query-string credentials
    // exist only for browser WebSocket handshakes, which never target the
    // in-app HTTP server.
    final provided = xToken ?? _extractBearerToken(authorization);
    if (provided == null) {
      return false;
    }
    return _constantTimeEquals(provided, expected);
  }

  Future<String> _readRequestBody(HttpRequest request) async {
    if (request.contentLength > _maxRequestBytes) {
      throw const _CockpitRequestTooLarge();
    }
    final bytes = BytesBuilder(copy: false);
    var length = 0;
    final completer = Completer<String>();
    StreamSubscription<Uint8List>? subscription;
    Timer? timer;

    void fail(Object error, StackTrace stackTrace) {
      if (completer.isCompleted) {
        return;
      }
      timer?.cancel();
      subscription?.pause();
      completer.completeError(error, stackTrace);
    }

    timer = Timer(_bodyReadTimeout, () {
      fail(const _CockpitRequestTimeout(), StackTrace.current);
    });

    subscription = request.listen(
      (chunk) {
        if (completer.isCompleted) {
          return;
        }
        length += chunk.length;
        if (length > _maxRequestBytes) {
          fail(const _CockpitRequestTooLarge(), StackTrace.current);
          return;
        }
        bytes.add(chunk);
      },
      onError: fail,
      onDone: () {
        if (completer.isCompleted) {
          return;
        }
        timer?.cancel();
        try {
          completer.complete(utf8.decode(bytes.takeBytes()));
        } on Object catch (error, stackTrace) {
          completer.completeError(error, stackTrace);
        }
      },
      cancelOnError: true,
    );

    return completer.future;
  }

  Future<void> _bestEffortErrorResponse(
    HttpResponse response,
    int statusCode,
    Map<String, Object?> body, {
    bool closeConnection = false,
  }) async {
    try {
      // HttpResponse exposes a default text/plain content type even before
      // any application response has been written. Do not use that header as
      // a proxy for "already committed": doing so would close malformed or
      // oversized requests with the default 200 status. Always attempt the
      // explicit structured error response and fall back to close only when
      // the peer has already committed/closed the response.
      if (closeConnection) {
        await _writeCloseErrorResponse(response, statusCode, body);
        return;
      }
      await _writeResponse(
        response,
        CockpitRemoteSessionEndpointResponse.json(body, statusCode: statusCode),
      );
    } on Object {
      try {
        await response.close();
      } on Object {
        // The peer may already have closed the socket.
      }
    }
  }

  Future<void> _writeCloseErrorResponse(
    HttpResponse response,
    int statusCode,
    Map<String, Object?> body,
  ) async {
    // dart:io waits for or drops HTTP responses when closing an unconsumed
    // request body via HttpResponse.close(). Detach first and write a
    // self-contained HTTP/1.1 response directly so 413/408 return immediately
    // with Connection: close.
    final reasonPhrase = switch (statusCode) {
      HttpStatus.requestEntityTooLarge => 'Payload Too Large',
      HttpStatus.requestTimeout => 'Request Timeout',
      _ => 'Error',
    };
    final allowOrigin = response.headers.value('access-control-allow-origin');
    final encoded = utf8.encode(
      jsonEncode(cockpitCompactRemoteJsonValue(body)),
    );
    final header = StringBuffer()
      ..write('HTTP/1.1 $statusCode $reasonPhrase\r\n')
      ..write('Content-Type: application/json; charset=utf-8\r\n')
      ..write('Content-Length: ${encoded.length}\r\n')
      ..write('Connection: close\r\n');
    if (allowOrigin != null) {
      header
        ..write('Access-Control-Allow-Origin: $allowOrigin\r\n')
        ..write('Vary: Origin\r\n');
    }
    header.write('\r\n');
    final socket = await response.detachSocket(writeHeaders: false);
    try {
      socket.write(header.toString());
      socket.add(encoded);
      await socket.flush();
      await socket.close();
    } finally {
      socket.destroy();
    }
  }

  Future<void> _writeResponse(
    HttpResponse response,
    CockpitRemoteSessionEndpointResponse endpointResponse,
  ) async {
    response.statusCode = endpointResponse.statusCode;
    if (endpointResponse.jsonBody != null) {
      response.headers.contentType = ContentType(
        'application',
        'json',
        charset: 'utf-8',
      );
      response.write(
        jsonEncode(cockpitCompactRemoteJsonValue(endpointResponse.jsonBody)),
      );
    } else if (endpointResponse.sourceFilePath != null) {
      response.headers.contentType = ContentType.parse(
        endpointResponse.contentType,
      );
      await response.addStream(
        File(endpointResponse.sourceFilePath!).openRead(),
      );
    } else {
      response.headers.contentType = ContentType.parse(
        endpointResponse.contentType,
      );
      response.add(endpointResponse.binaryBody ?? const <int>[]);
    }
    await response.close();
  }
}

const int _maxRequestBytes = 1 << 20;
const Duration _defaultBodyReadTimeout = Duration(seconds: 10);
final RegExp _bearerAuthPattern = RegExp(
  r'^bearer[ \t]+(.+)$',
  caseSensitive: false,
);
final RegExp _digitsOnlyPattern = RegExp(r'^[0-9]+$');

enum _HeaderReadStatus { absent, present, duplicate }

Duration _validateBodyReadTimeout(Duration timeout) {
  if (timeout <= Duration.zero) {
    throw ArgumentError.value(
      timeout,
      'bodyReadTimeout',
      'Must be greater than zero.',
    );
  }
  return timeout;
}

({_HeaderReadStatus status, String? value}) _readSingleHeader(
  HttpHeaders headers,
  String name,
) {
  final values = headers[name];
  if (values == null || values.isEmpty) {
    return (status: _HeaderReadStatus.absent, value: null);
  }
  if (values.length > 1) {
    return (status: _HeaderReadStatus.duplicate, value: null);
  }
  return (status: _HeaderReadStatus.present, value: values.single);
}

String? _extractBearerToken(String? authorization) {
  if (authorization == null) {
    return null;
  }
  final match = _bearerAuthPattern.firstMatch(authorization.trim());
  return match?.group(1);
}

bool _isJsonContentType(String raw) {
  try {
    final parsed = ContentType.parse(raw);
    return parsed.mimeType.toLowerCase() == 'application/json';
  } on Object {
    return false;
  }
}

String? _extractValidatedHost(String rawHost) {
  final trimmed = rawHost.trim();
  if (trimmed.isEmpty) {
    return null;
  }
  String host;
  String? portText;
  if (trimmed.startsWith('[')) {
    final closeBracket = trimmed.indexOf(']');
    if (closeBracket <= 1) {
      return null;
    }
    host = trimmed.substring(0, closeBracket + 1).toLowerCase();
    final remainder = trimmed.substring(closeBracket + 1);
    if (remainder.isNotEmpty) {
      if (!remainder.startsWith(':')) {
        return null;
      }
      portText = remainder.substring(1);
    }
  } else {
    final firstColon = trimmed.indexOf(':');
    if (firstColon == -1) {
      host = trimmed.toLowerCase();
    } else {
      if (trimmed.indexOf(':', firstColon + 1) != -1) {
        return null;
      }
      host = trimmed.substring(0, firstColon).toLowerCase();
      portText = trimmed.substring(firstColon + 1);
    }
  }
  if (host.isEmpty) {
    return null;
  }
  if (portText != null) {
    if (!_digitsOnlyPattern.hasMatch(portText)) {
      return null;
    }
    final port = int.tryParse(portText);
    if (port == null || port < 1 || port > 65535) {
      return null;
    }
  }
  return host;
}

final class _CockpitRequestTooLarge implements Exception {
  const _CockpitRequestTooLarge();
}

final class _CockpitRequestTimeout implements Exception {
  const _CockpitRequestTimeout();
}

Stream<List<int>> _withIdleTimeout(
  Stream<List<int>> source,
  Duration timeout, {
  required void Function() onTimeout,
}) {
  late final StreamController<List<int>> controller;
  StreamSubscription<List<int>>? subscription;
  Timer? timer;

  void resetTimer() {
    timer?.cancel();
    timer = Timer(timeout, () {
      timer = null;
      if (controller.isClosed) {
        return;
      }
      onTimeout();
      final sub = subscription;
      subscription = null;
      if (sub != null) {
        sub.pause();
      }
      controller.addError(const _CockpitRequestTimeout());
      unawaited(controller.close());
    });
  }

  controller = StreamController<List<int>>(
    onListen: () {
      resetTimer();
      subscription = source.listen(
        (chunk) {
          resetTimer();
          if (!controller.isClosed) {
            controller.add(chunk);
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          timer?.cancel();
          timer = null;
          if (!controller.isClosed) {
            controller.addError(error, stackTrace);
          }
        },
        onDone: () {
          timer?.cancel();
          timer = null;
          if (!controller.isClosed) {
            unawaited(controller.close());
          }
        },
        cancelOnError: true,
      );
    },
    onCancel: () {
      timer?.cancel();
      timer = null;
      final sub = subscription;
      subscription = null;
      return sub?.cancel();
    },
  );
  return controller.stream;
}

bool _constantTimeEquals(String actual, String expected) {
  var difference = actual.length ^ expected.length;
  final length = actual.length < expected.length
      ? actual.length
      : expected.length;
  for (var index = 0; index < length; index += 1) {
    difference |= actual.codeUnitAt(index) ^ expected.codeUnitAt(index);
  }
  return difference == 0;
}
