import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

abstract interface class CockpitHttpClient {
  Future<String> read(Uri uri, {Duration? timeout});

  Future<List<int>> readBytes(Uri uri, {Duration? timeout});

  Future<void> close({bool force = false}) async {}
}

final class DefaultCockpitHttpClient implements CockpitHttpClient {
  DefaultCockpitHttpClient({
    http.Client? client,
    HttpClient Function()? ioClientFactory,
  }) : _client = client,
       _ioClientFactory = ioClientFactory ?? HttpClient.new {
    if (client != null && ioClientFactory != null) {
      throw ArgumentError(
        'Provide either client or ioClientFactory, not both.',
      );
    }
  }

  final http.Client? _client;
  final HttpClient Function() _ioClientFactory;
  final Set<HttpClient> _activeIoClients = <HttpClient>{};
  bool _closed = false;

  @override
  Future<void> close({bool force = false}) {
    _closed = true;
    final activeClients = _activeIoClients.toList(growable: false);
    _activeIoClients.clear();
    for (final client in activeClients) {
      client.close(force: force);
    }
    _client?.close();
    return Future<void>.value();
  }

  @override
  Future<String> read(Uri uri, {Duration? timeout}) async {
    final client = _client;
    if (client != null) {
      _ensureOpen();
      final request = client.get(uri);
      final response = timeout == null
          ? await request
          : await request.timeout(timeout);
      _checkStatusCode(response.statusCode, uri);
      return response.body;
    }
    final bytes = await _readIoBytes(uri, timeout: timeout);
    return utf8.decode(bytes, allowMalformed: true);
  }

  @override
  Future<List<int>> readBytes(Uri uri, {Duration? timeout}) async {
    final client = _client;
    if (client != null) {
      _ensureOpen();
      final request = client.get(uri);
      final response = timeout == null
          ? await request
          : await request.timeout(timeout);
      _checkStatusCode(response.statusCode, uri);
      return response.bodyBytes;
    }
    return _readIoBytes(uri, timeout: timeout);
  }

  Future<Uint8List> _readIoBytes(Uri uri, {Duration? timeout}) async {
    _ensureOpen();
    final client = _ioClientFactory();
    _activeIoClients.add(client);
    if (timeout != null) {
      client.connectionTimeout = timeout;
    }
    try {
      final operation = () async {
        final request = await client.getUrl(uri);
        final response = await request.close();
        _checkStatusCode(response.statusCode, uri);
        final builder = BytesBuilder(copy: false);
        await for (final chunk in response) {
          builder.add(chunk);
        }
        return builder.takeBytes();
      }();
      if (timeout == null) {
        return await operation;
      }
      return await operation.timeout(
        timeout,
        onTimeout: () {
          client.close(force: true);
          throw TimeoutException('HTTP request to $uri timed out.', timeout);
        },
      );
    } finally {
      _activeIoClients.remove(client);
      client.close(force: true);
    }
  }

  void _ensureOpen() {
    if (_closed) {
      throw StateError('HTTP client is closed.');
    }
  }

  void _checkStatusCode(int statusCode, Uri uri) {
    if (statusCode >= 200 && statusCode < 300) {
      return;
    }
    throw StateError('HTTP request to $uri failed with status $statusCode.');
  }
}
