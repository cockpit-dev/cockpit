import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_cockpit/src/remote/cockpit_remote_bridge_protocol.dart';
import 'package:flutter_cockpit/src/remote/cockpit_remote_session_endpoint_handler.dart';
import 'package:flutter_cockpit/src/remote/cockpit_remote_session_server.dart';
import 'package:flutter_cockpit/src/world/cockpit_http_world_transport.dart';
import 'package:flutter_cockpit/src/world/cockpit_world_restart_record.dart';
import 'package:test/test.dart';

const _degraded = <String, Object?>{
  'schemaVersion': cockpitWorldSchemaVersion,
  'world': 'relay-degraded',
  'http': <Object?>[
    <String, Object?>{'id': 'health', 'path': '/sync/health', 'status': 503},
  ],
};

void main() {
  test('world endpoints apply, report status, and clear cleanly', () async {
    final transport = CockpitHttpWorldTransport();
    final controller = CockpitWorldController(
      transports: <CockpitWorldTransport>[transport],
    );
    final handler = _handler(() => controller);

    final applied = await handler.handle(
      CockpitRemoteSessionEndpointRequest(
        method: 'POST',
        uri: Uri.parse('/world/apply'),
        jsonBody: _degraded,
      ),
    );
    expect(applied.statusCode, HttpStatus.ok);
    expect(applied.jsonBody?['changed'], isTrue);
    expect(applied.jsonBody?['active'], isTrue);
    expect(applied.jsonBody?['world'], 'relay-degraded');

    final status = await handler.handle(
      CockpitRemoteSessionEndpointRequest(
        method: 'GET',
        uri: Uri.parse('/world/status'),
      ),
    );
    expect(status.statusCode, HttpStatus.ok);
    expect(status.jsonBody?['world'], 'relay-degraded');
    expect(status.jsonBody?['transports'], const <String>['http']);

    final cleared = await handler.handle(
      CockpitRemoteSessionEndpointRequest(
        method: 'POST',
        uri: Uri.parse('/world/clear'),
      ),
    );
    expect(cleared.statusCode, HttpStatus.ok);
    expect(cleared.jsonBody?['changed'], isTrue);
    expect(cleared.jsonBody?['active'], isFalse);
  });

  test(
    'reports 501 for missing controller or unsupported transport layer',
    () async {
      final missing = await _handler().handle(
        CockpitRemoteSessionEndpointRequest(
          method: 'POST',
          uri: Uri.parse('/world/apply'),
          jsonBody: _degraded,
        ),
      );
      expect(missing.statusCode, HttpStatus.notImplemented);
      expect(missing.jsonBody?['error'], 'worldUnavailable');

      final controller = CockpitWorldController(
        transports: <CockpitWorldTransport>[CockpitHttpWorldTransport()],
      );
      final unsupported = await _handler(() => controller).handle(
        CockpitRemoteSessionEndpointRequest(
          method: 'POST',
          uri: Uri.parse('/world/apply'),
          jsonBody: const <String, Object?>{
            'schemaVersion': cockpitWorldSchemaVersion,
            'world': 'needs-channel',
            'channel': <Object?>[
              <String, Object?>{
                'id': 'c1',
                'name': 'plugins.flutter.io/shared_preferences',
                'method': 'getAll',
              },
            ],
          },
        ),
      );
      expect(unsupported.statusCode, HttpStatus.notImplemented);
      expect(unsupported.jsonBody?['error'], 'unsupportedWorldTransport');
      expect(unsupported.jsonBody?['unsupportedTransports'], const <String>[
        'channel',
      ]);
    },
  );

  test(
    'streams raw binary assets >1 MiB via PUT /world/assets/<sha256> and rejects mismatches',
    () async {
      final tempDir = Directory.systemTemp.createTempSync('cockpit-world-srv-');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final controller = CockpitWorldController(
        transports: <CockpitWorldTransport>[CockpitHttpWorldTransport()],
        assets: CockpitWorldAssetStore(directory: tempDir),
      );
      final server = CockpitRemoteSessionServer(
        configuration: const CockpitRemoteSessionConfiguration(
          enabled: true,
          autoStart: false,
          port: 0,
        ),
        statusProvider: () async => throw StateError('unused'),
        snapshotProvider: ({required options}) async =>
            throw StateError('unused'),
        commandExecutor: (_) async => throw StateError('unused'),
        startRecording: (_) async => throw StateError('unused'),
        stopRecording: () async => throw StateError('unused'),
        worldControllerProvider: () => controller,
      );
      await server.start();
      addTearDown(server.close);

      // 2 MiB binary asset exceeds the 1 MiB JSON cap and uses octet-stream.
      final payload = Uint8List.fromList(
        List<int>.generate(2 * 1024 * 1024, (i) => i & 0xff),
      );
      final digest = await _sha256(payload);

      final client = HttpClient();
      addTearDown(() => client.close(force: true));

      final req = await client.putUrl(
        server.baseUri!.resolve('/world/assets/$digest'),
      );
      req.headers.contentType = ContentType.binary;
      req.contentLength = payload.length;
      req.add(payload);
      final res = await req.close();
      final body =
          jsonDecode(await utf8.decoder.bind(res).join())
              as Map<String, Object?>;
      expect(res.statusCode, HttpStatus.ok);
      expect(body['sha256'], digest);
      expect(body['bytes'], payload.length);
      expect(await controller.assets.readBytes(digest), payload);

      // Digest mismatch returns 400.
      final badReq = await client.putUrl(
        server.baseUri!.resolve('/world/assets/${'0' * 64}'),
      );
      badReq.headers.contentType = ContentType.binary;
      badReq.add(utf8.encode('wrong'));
      final badRes = await badReq.close();
      await utf8.decoder.bind(badRes).join();
      expect(badRes.statusCode, HttpStatus.badRequest);

      // Oversized asset >8 MiB returns 413 immediately on declared length.
      final oversizedSocket = await Socket.connect(
        server.baseUri!.host,
        server.baseUri!.port,
      );
      addTearDown(oversizedSocket.destroy);
      oversizedSocket.write(
        'PUT /world/assets/${'1' * 64} HTTP/1.1\r\n'
        'Host: ${server.baseUri!.host}:${server.baseUri!.port}\r\n'
        'Content-Type: application/octet-stream\r\n'
        'Content-Length: ${cockpitWorldAssetMaximumBytes + 1}\r\n'
        'Connection: close\r\n\r\n',
      );
      await oversizedSocket.flush();
      final oversizedRaw = await utf8.decoder.bind(oversizedSocket).join();
      expect(oversizedRaw, startsWith('HTTP/1.1 413 '));
    },
  );

  test(
    'bridge protocol forwards binaryBody and contentType from cockpit_protocol request',
    () async {
      List<int>? seenBytes;
      String? seenContentType;
      final protocol = CockpitRemoteSessionBridgeProtocol(
        requestHandler: (request) async {
          seenBytes = request.binaryBody;
          seenContentType = request.contentType;
          return const CockpitRemoteSessionEndpointResponse.json(
            <String, Object?>{'ok': true},
          );
        },
      );

      final raw = await protocol.handleRawMessage(
        jsonEncode(
          CockpitRemoteBridgeRequest(
            requestId: 'req-bin',
            method: 'PUT',
            path: '/world/assets/${'a' * 64}',
            contentType: 'image/png',
            bytesBase64: base64Encode(const <int>[137, 80, 78, 71]),
          ).toJson(),
        ),
      );
      final response = CockpitRemoteBridgeResponse.fromJson(
        Map<String, Object?>.from(jsonDecode(raw) as Map<Object?, Object?>),
      );
      expect(response.statusCode, HttpStatus.ok);
      expect(seenBytes, const <int>[137, 80, 78, 71]);
      expect(seenContentType, 'image/png');
    },
  );

  test('persist=false leaves restart record untouched', () async {
    final directory = Directory.systemTemp.createTempSync('cockpit-world-ep-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final record = CockpitWorldRestartRecord.open(
      launchId: 'launch-1',
      directory: directory.path,
    )!;
    final controller = CockpitWorldController(
      transports: <CockpitWorldTransport>[CockpitHttpWorldTransport()],
      restartRecord: record,
    );
    final handler = _handler(() => controller);

    final transient = await handler.handle(
      CockpitRemoteSessionEndpointRequest(
        method: 'POST',
        uri: Uri.parse('/world/apply?persist=false'),
        jsonBody: _degraded,
      ),
    );
    expect(transient.statusCode, HttpStatus.ok);
    expect(controller.activeWorld?.world, 'relay-degraded');
    expect(
      CockpitWorldRestartRecord.open(
        launchId: 'launch-1',
        directory: directory.path,
      )!.exists,
      isFalse,
    );
  });

  test(
    'POST /bootstrap/release invokes hook and is idempotent without one',
    () async {
      var released = 0;
      final handler = _handler(null, () async {
        released += 1;
      });

      final response = await handler.handle(
        CockpitRemoteSessionEndpointRequest(
          method: 'POST',
          uri: Uri.parse('/bootstrap/release'),
        ),
      );
      expect(response.statusCode, HttpStatus.ok);
      expect(response.jsonBody, const <String, Object?>{'released': true});
      expect(released, 1);

      final noop = await _handler().handle(
        CockpitRemoteSessionEndpointRequest(
          method: 'POST',
          uri: Uri.parse('/bootstrap/release'),
        ),
      );
      expect(noop.statusCode, HttpStatus.ok);
      expect(noop.jsonBody, const <String, Object?>{'released': true});
    },
  );

  test(
    'GET /network/captured-body validates requestId and serves bounded body',
    () async {
      final handler = _handler(
        null,
        null,
        (requestId) => requestId == 'req-42'
            ? const <String, Object?>{
                'requestId': 'req-42',
                'requestBody': '{"ok":true}',
                'responseBody': '{"status":"done"}',
              }
            : null,
      );

      final missing = await handler.handle(
        CockpitRemoteSessionEndpointRequest(
          method: 'GET',
          uri: Uri.parse('/network/captured-body'),
        ),
      );
      expect(missing.statusCode, HttpStatus.badRequest);
      expect(missing.jsonBody?['error'], 'invalidRequestId');

      final absent = await handler.handle(
        CockpitRemoteSessionEndpointRequest(
          method: 'GET',
          uri: Uri.parse('/network/captured-body?requestId=req-missing'),
        ),
      );
      expect(absent.statusCode, HttpStatus.notFound);
      expect(absent.jsonBody?['error'], 'capturedBodyUnavailable');

      final found = await handler.handle(
        CockpitRemoteSessionEndpointRequest(
          method: 'GET',
          uri: Uri.parse('/network/captured-body?requestId=req-42'),
        ),
      );
      expect(found.statusCode, HttpStatus.ok);
      expect(found.jsonBody?['requestId'], 'req-42');
      expect(found.jsonBody?['responseBody'], '{"status":"done"}');
    },
  );

  test(
    'PUT /world/assets/<sha256> enforces idle bodyReadTimeout with 408 and Connection: close',
    () async {
      final controller = CockpitWorldController(
        transports: <CockpitWorldTransport>[CockpitHttpWorldTransport()],
      );
      final server = CockpitRemoteSessionServer(
        configuration: const CockpitRemoteSessionConfiguration(
          enabled: true,
          host: '127.0.0.1',
          port: 0,
        ),
        bodyReadTimeout: const Duration(milliseconds: 120),
        statusProvider: () async => throw StateError('unused'),
        snapshotProvider: ({required options}) async =>
            throw StateError('unused'),
        commandExecutor: (_) async => throw StateError('unused'),
        startRecording: (_) async => throw StateError('unused'),
        stopRecording: () async => throw StateError('unused'),
        worldControllerProvider: () => controller,
      );
      await server.start();
      addTearDown(server.close);

      final uri = server.baseUri!;
      const digest =
          'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';
      final socket = await Socket.connect(uri.host, uri.port);
      addTearDown(socket.destroy);
      socket.write(
        'PUT /world/assets/$digest HTTP/1.1\r\n'
        'Host: ${uri.host}:${uri.port}\r\n'
        'Content-Type: application/octet-stream\r\n'
        'Content-Length: 100\r\n'
        '\r\n',
      );
      await socket.flush();

      final raw = await utf8.decoder
          .bind(socket)
          .join()
          .timeout(const Duration(seconds: 2));
      expect(raw, contains('HTTP/1.1 408 Request Timeout'));
      expect(raw.toLowerCase(), contains('connection: close'));
      expect(controller.assets.contains(digest), isFalse);
    },
  );
}

CockpitRemoteSessionEndpointHandler _handler([
  CockpitWorldController? Function()? worldController,
  Future<void> Function()? onBootstrapRelease,
  Map<String, Object?>? Function(String requestId)? capturedBodyReader,
]) => CockpitRemoteSessionEndpointHandler(
  configuration: const CockpitRemoteSessionConfiguration(
    enabled: true,
    autoStart: false,
    port: 0,
  ),
  statusProvider: () async => throw StateError('unused'),
  snapshotProvider: ({required options}) async => throw StateError('unused'),
  commandExecutor: (_) async => throw StateError('unused'),
  startRecording: (_) async => throw StateError('unused'),
  stopRecording: () async => throw StateError('unused'),
  worldControllerProvider: worldController,
  onBootstrapRelease: onBootstrapRelease,
  capturedBodyReader: capturedBodyReader,
);

Future<String> _sha256(List<int> bytes) async {
  final process = await Process.start('openssl', const <String>[
    'dgst',
    '-sha256',
    '-hex',
  ]);
  final stdoutFuture = utf8.decoder.bind(process.stdout).join();
  process.stdin.add(bytes);
  await process.stdin.close();
  final exitCode = await process.exitCode;
  final out = (await stdoutFuture).trim();
  if (exitCode != 0) {
    throw StateError('openssl failed ($exitCode): $out');
  }
  return out.split(' ').last.trim().toLowerCase();
}
