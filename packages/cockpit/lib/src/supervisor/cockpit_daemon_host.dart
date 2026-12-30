import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:crypto/crypto.dart';

import '../foundation/cockpit_home.dart';
import '../foundation/cockpit_ids.dart';
import '../foundation/cockpit_locked_json_store.dart';
import '../foundation/cockpit_permissions.dart';
import 'cockpit_daemon_discovery.dart';

enum CockpitDaemonShutdownMode { drain, cancel, emergency }

typedef CockpitDaemonRequestHandler =
    Future<void> Function(HttpRequest request);
typedef CockpitDaemonShutdownHandler =
    Future<void> Function(CockpitDaemonShutdownMode mode);

final class CockpitDaemonAlreadyRunningException implements Exception {
  const CockpitDaemonAlreadyRunningException();

  @override
  String toString() => 'CockpitDaemonAlreadyRunningException';
}

final class CockpitDaemonHost {
  CockpitDaemonHost({
    required this.paths,
    required this.serverInfo,
    required this.requestHandler,
    required this.shutdownHandler,
    required this.permissionHardener,
    required this.directorySyncer,
    this.authorizationMode = CockpitAuthorizationMode.restricted,
    CockpitTokenGenerator? tokenGenerator,
  }) : _tokenGenerator = tokenGenerator ?? CockpitSecureTokenGenerator();

  final CockpitHomePaths paths;
  final CockpitServerInfo serverInfo;
  final CockpitDaemonRequestHandler requestHandler;
  final CockpitDaemonShutdownHandler shutdownHandler;
  final CockpitPermissionHardener permissionHardener;
  final CockpitDirectorySyncer directorySyncer;
  final CockpitAuthorizationMode authorizationMode;
  final CockpitTokenGenerator _tokenGenerator;
  final Completer<void> _closed = Completer<void>();
  HttpServer? _server;
  RandomAccessFile? _daemonLock;
  CockpitDaemonDiscovery? _discovery;
  bool _stopping = false;
  Future<void>? _stopOperation;
  CockpitDaemonShutdownMode? _requestedStopMode;

  CockpitDaemonDiscovery get discovery =>
      _discovery ?? (throw StateError('Daemon host has not started.'));
  Future<void> get closed => _closed.future;

  Future<CockpitDaemonDiscovery> start() async {
    if (_server != null) throw StateError('Daemon host is already started.');
    final lockFile = File(paths.daemonLock);
    final daemonLock = await lockFile.open(mode: FileMode.append);
    try {
      await permissionHardener.hardenFile(lockFile);
    } on Object {
      await daemonLock.close();
      rethrow;
    }
    try {
      await daemonLock.lock(FileLock.exclusive);
    } on FileSystemException {
      await daemonLock.close();
      throw const CockpitDaemonAlreadyRunningException();
    }
    _daemonLock = daemonLock;
    late final String identity;
    HttpServer? server;
    try {
      identity = await const CockpitSystemProcessIdentityProbe().current();
      server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
        shared: false,
      );
    } on Object {
      await _releaseDaemonLock();
      rethrow;
    }
    final discovery = CockpitDaemonDiscovery(
      instanceId: serverInfo.instanceId,
      processId: pid,
      processStartIdentity: identity,
      endpoint: Uri(
        scheme: 'http',
        host: InternetAddress.loopbackIPv4.address,
        port: server.port,
      ),
      bearerToken: _tokenGenerator.nextToken(),
      apiMajor: serverInfo.apiVersion.major,
      apiMinor: serverInfo.apiVersion.minor,
      engineVersion: serverInfo.engineVersion,
      startedAt: serverInfo.startedAt,
      authorizationMode: authorizationMode,
    );
    _server = server;
    _discovery = discovery;
    try {
      await CockpitDaemonDiscoveryStore(
        paths: paths,
        permissionHardener: permissionHardener,
        directorySyncer: directorySyncer,
      ).write(discovery);
    } on Object {
      await server.close(force: true);
      _server = null;
      _discovery = null;
      await _releaseDaemonLock();
      rethrow;
    }
    server.listen(
      _handle,
      onError: (_) {},
      onDone: () {
        if (!_stopping) {
          unawaited(stop(CockpitDaemonShutdownMode.drain));
        }
      },
      cancelOnError: false,
    );
    return discovery;
  }

  Future<void> stop(CockpitDaemonShutdownMode mode) {
    final existing = _stopOperation;
    final requested = _requestedStopMode;
    if (requested == null ||
        _shutdownSeverity(mode) > _shutdownSeverity(requested)) {
      _requestedStopMode = mode;
    }
    if (existing != null) {
      if (mode == CockpitDaemonShutdownMode.emergency && _server != null) {
        // Do not silently downgrade a later emergency request to an earlier
        // drain. Force-closing the listener immediately stops accepting new
        // control requests while the original shutdown future finishes its
        // cleanup and releases the daemon lock.
        unawaited(_server!.close(force: true));
      }
      return existing;
    }
    final operation = _stop(mode);
    _stopOperation = operation;
    return operation;
  }

  Future<void> _stop(CockpitDaemonShutdownMode mode) async {
    _stopping = true;
    try {
      await shutdownHandler(mode);
    } finally {
      try {
        final effectiveMode = _requestedStopMode ?? mode;
        await _server?.close(
          force: effectiveMode == CockpitDaemonShutdownMode.emergency,
        );
        final discovery = _discovery;
        if (discovery != null) {
          await CockpitDaemonDiscoveryStore(
            paths: paths,
            permissionHardener: permissionHardener,
            directorySyncer: directorySyncer,
          ).deleteIfMatches(discovery);
        }
      } finally {
        await _releaseDaemonLock();
        if (!_closed.isCompleted) _closed.complete();
      }
    }
  }

  int _shutdownSeverity(CockpitDaemonShutdownMode mode) => switch (mode) {
    CockpitDaemonShutdownMode.drain => 0,
    CockpitDaemonShutdownMode.cancel => 1,
    CockpitDaemonShutdownMode.emergency => 2,
  };

  Future<void> _releaseDaemonLock() async {
    final lock = _daemonLock;
    _daemonLock = null;
    if (lock == null) return;
    try {
      await lock.unlock();
    } finally {
      await lock.close();
    }
  }

  Future<void> _handle(HttpRequest request) async {
    request.response.headers.set('Cache-Control', 'no-store');
    request.response.headers.set('X-Content-Type-Options', 'nosniff');
    try {
      final remoteAddress = request.connectionInfo?.remoteAddress;
      if (remoteAddress == null || !remoteAddress.isLoopback) {
        return await _error(request, HttpStatus.forbidden, 'loopbackRequired');
      }
      if (request.headers.value('origin') != null ||
          request.method == 'OPTIONS') {
        return await _error(request, HttpStatus.forbidden, 'corsDenied');
      }
      final authorization = request.headers.value(
        HttpHeaders.authorizationHeader,
      );
      final bearer =
          authorization != null && authorization.startsWith('Bearer ')
          ? authorization.substring('Bearer '.length)
          : '';
      if (!_constantTimeEquals(bearer, discovery.bearerToken)) {
        request.response.headers.set(
          HttpHeaders.wwwAuthenticateHeader,
          'Bearer',
        );
        return await _error(request, HttpStatus.unauthorized, 'unauthorized');
      }
      if (request.uri.path == '/_cockpit/health') {
        if (request.method != 'GET') {
          return await _error(
            request,
            HttpStatus.methodNotAllowed,
            'methodNotAllowed',
          );
        }
        return await _json(request, HttpStatus.ok, serverInfo.toJson());
      }
      if (request.uri.path == '/_cockpit/lifecycle') {
        if (request.method != 'POST') {
          return await _error(
            request,
            HttpStatus.methodNotAllowed,
            'methodNotAllowed',
          );
        }
        final value = await _readLifecycleBody(request);
        final mode = switch (value) {
          'drain' => CockpitDaemonShutdownMode.drain,
          'cancel' => CockpitDaemonShutdownMode.cancel,
          'emergency' => CockpitDaemonShutdownMode.emergency,
          _ => throw const FormatException('Invalid shutdown mode.'),
        };
        await _json(request, HttpStatus.accepted, <String, Object?>{
          'accepted': true,
          'mode': mode.name,
        });
        unawaited(stop(mode));
        return;
      }
      if (_stopping) {
        return await _error(
          request,
          HttpStatus.serviceUnavailable,
          'daemonDraining',
        );
      }
      await requestHandler(request);
    } on FormatException catch (error) {
      await _error(
        request,
        HttpStatus.badRequest,
        'invalidRequest',
        message: error.message.length <= 4096
            ? error.message
            : '${error.message.substring(0, 4093)}...',
      );
    } on Object {
      await _error(request, HttpStatus.internalServerError, 'internalError');
    }
  }

  Future<String> _readLifecycleBody(HttpRequest request) async {
    if (request.headers.contentType?.mimeType != ContentType.json.mimeType) {
      throw const FormatException('Content-Type must be application/json.');
    }
    final bytes = <int>[];
    await for (final chunk in request) {
      bytes.addAll(chunk);
      if (bytes.length > 4096) {
        throw const FormatException('Lifecycle body is too large.');
      }
    }
    final value = jsonDecode(utf8.decode(bytes));
    if (value is! Map<Object?, Object?> ||
        value.length != 1 ||
        value['mode'] is! String) {
      throw const FormatException('Invalid lifecycle request.');
    }
    return value['mode']! as String;
  }

  Future<void> _json(HttpRequest request, int status, Object? body) async {
    try {
      request.response.statusCode = status;
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode(body));
      await request.response.close();
    } on Object {
      await _abortResponse(request.response);
    }
  }

  Future<void> _abortResponse(HttpResponse response) async {
    try {
      final socket = await response.detachSocket(writeHeaders: false);
      socket.destroy();
    } on Object {
      try {
        await response.close();
      } on Object {
        // Response or socket is already closed.
      }
    }
  }

  Future<void> _error(
    HttpRequest request,
    int status,
    String code, {
    String? message,
  }) => _json(request, status, <String, Object?>{
    'error': <String, Object?>{
      'code': code,
      'category': status >= 500 ? 'internal' : 'invalidInput',
      'message': message ?? code,
      'retryable': status >= 500,
      'responsibleLayer': 'supervisor',
      'redactedDetails': <String, Object?>{},
    },
  });
}

bool _constantTimeEquals(String actual, String expected) {
  final actualDigest = sha256.convert(utf8.encode(actual)).bytes;
  final expectedDigest = sha256.convert(utf8.encode(expected)).bytes;
  var difference = 0;
  for (var index = 0; index < expectedDigest.length; index += 1) {
    difference |= actualDigest[index] ^ expectedDigest[index];
  }
  return difference == 0;
}
