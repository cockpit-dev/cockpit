import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/foundation/cockpit_home.dart';
import 'package:cockpit/src/foundation/cockpit_locked_json_store.dart'
    show CockpitDirectorySyncer;
import 'package:cockpit/src/foundation/cockpit_permissions.dart';
import 'package:cockpit/src/supervisor/cockpit_daemon_client.dart';
import 'package:cockpit/src/supervisor/cockpit_daemon_discovery.dart';
import 'package:cockpit/src/supervisor/cockpit_supervisor_api_client.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory homeDirectory;
  late CockpitHomePaths paths;
  late _ArtifactServer server;

  setUp(() async {
    final created = await Directory.systemTemp.createTemp(
      'cockpit-download-timeout-',
    );
    homeDirectory = Directory(
      p.normalize(await created.resolveSymbolicLinks()),
    );
    paths = CockpitHomePaths(homeDirectory.path);
    server = await _ArtifactServer.start();
    final identity = await const CockpitSystemProcessIdentityProbe()
        .readStartIdentity(pid);
    await CockpitDaemonDiscoveryStore(
      paths: paths,
      permissionHardener: const CockpitPosixPermissionHardener(),
      directorySyncer: const _NoopDirectorySyncer(),
    ).write(
      CockpitDaemonDiscovery(
        instanceId: 'download-timeout-test',
        processId: pid,
        processStartIdentity: identity!,
        endpoint: server.endpoint,
        bearerToken: 'download-timeout-token-0123456789',
        apiMajor: 2,
        apiMinor: 0,
        engineVersion: _ArtifactServer.engineVersion,
        startedAt: DateTime.now().toUtc(),
        authorizationMode: CockpitAuthorizationMode.yolo,
      ),
    );
  });

  tearDown(() async {
    await server.close();
    if (await homeDirectory.exists()) {
      await homeDirectory.delete(recursive: true);
    }
  });

  CockpitSupervisorApiClient buildClient({
    required Duration requestTimeout,
    required Duration downloadIdleTimeout,
    Duration downloadVerificationTimeout = const Duration(seconds: 5),
  }) => CockpitSupervisorApiClient(
    lifecycle: CockpitDaemonLifecycleClient(
      paths: paths,
      executable: 'dart',
      daemonArguments: const <String>[],
      restartArguments: const <String>[],
      permissionHardener: const CockpitPosixPermissionHardener(),
      directorySyncer: const _NoopDirectorySyncer(),
      requiredEngineVersion: _ArtifactServer.engineVersion,
    ),
    requestTimeout: requestTimeout,
    downloadIdleTimeout: downloadIdleTimeout,
    downloadVerificationTimeout: downloadVerificationTimeout,
  );

  test('validates download timeout bounds at construction', () {
    for (final invalid in <Duration>[
      Duration.zero,
      const Duration(milliseconds: -1),
      const Duration(hours: 24, microseconds: 1),
    ]) {
      expect(
        () => buildClient(
          requestTimeout: const Duration(seconds: 1),
          downloadIdleTimeout: invalid,
        ),
        throwsArgumentError,
      );
      expect(
        () => buildClient(
          requestTimeout: const Duration(seconds: 1),
          downloadIdleTimeout: const Duration(seconds: 1),
          downloadVerificationTimeout: invalid,
        ),
        throwsArgumentError,
      );
    }
  });

  test(
    'steady chunked transfer succeeds beyond request and idle timeouts',
    () async {
      final payload = List<int>.generate(700, (index) => index % 251);
      final digest = sha256.convert(payload).toString();
      server
        ..payload = payload
        ..chunkSize = 100
        ..interChunkDelay = const Duration(milliseconds: 90);
      final client = buildClient(
        requestTimeout: const Duration(milliseconds: 300),
        downloadIdleTimeout: const Duration(milliseconds: 350),
        downloadVerificationTimeout: const Duration(seconds: 2),
      );
      final destination = File(p.join(homeDirectory.path, 'artifact.bin'));

      // 7 chunks with 6x90ms pauses => ~540ms total, > 300ms requestTimeout
      // and > 350ms downloadIdleTimeout, while each chunk stays active.
      final receipt = await client.downloadArtifactToFile(
        artifact: _artifact(payload.length, digest),
        destination: destination,
      );

      expect(receipt.sizeBytes, payload.length);
      expect(receipt.sha256, digest);
      expect(await destination.readAsBytes(), payload);
    },
  );

  test(
    'stalled stream fails promptly with idle timeout and cleans up temp file',
    () async {
      final payload = List<int>.generate(200, (index) => index);
      final digest = sha256.convert(payload).toString();
      server
        ..payload = payload
        ..chunkSize = 50
        ..stallAfterFirstChunk = true;
      final client = buildClient(
        requestTimeout: const Duration(seconds: 5),
        downloadIdleTimeout: const Duration(milliseconds: 90),
      );
      final outputDir = await Directory(
        p.join(homeDirectory.path, 'out'),
      ).create();
      final destination = File(p.join(outputDir.path, 'stalled.bin'));

      await expectLater(
        client.downloadArtifactToFile(
          artifact: _artifact(payload.length, digest),
          destination: destination,
        ),
        throwsA(
          isA<CockpitSupervisorClientException>()
              .having((error) => error.code, 'code', 'requestTimeout')
              .having((error) => error.message, 'message', contains('stalled')),
        ),
      );
      expect(await destination.exists(), isFalse);
      expect(outputDir.listSync(), isEmpty);
    },
  );

  test('slow headers still fail with requestTimeout', () async {
    final payload = <int>[1, 2, 3, 4];
    final digest = sha256.convert(payload).toString();
    server
      ..payload = payload
      ..headerDelay = const Duration(milliseconds: 1200);
    final client = buildClient(
      requestTimeout: const Duration(milliseconds: 400),
      downloadIdleTimeout: const Duration(seconds: 5),
    );
    final destination = File(p.join(homeDirectory.path, 'slow-header.bin'));

    await expectLater(
      client.downloadArtifactToFile(
        artifact: _artifact(payload.length, digest),
        destination: destination,
      ),
      throwsA(
        isA<CockpitSupervisorClientException>().having(
          (error) => error.code,
          'code',
          'requestTimeout',
        ),
      ),
    );
    expect(await destination.exists(), isFalse);
  });

  test('corrupted body fails integrity check and removes temp file', () async {
    final payload = <int>[1, 2, 3, 4, 5, 6];
    final digest = sha256.convert(payload).toString();
    server
      ..payload = payload
      ..corruptPayloadByte = true;
    final client = buildClient(
      requestTimeout: const Duration(seconds: 2),
      downloadIdleTimeout: const Duration(seconds: 2),
    );
    final outputDir = await Directory(
      p.join(homeDirectory.path, 'corrupt'),
    ).create();
    final destination = File(p.join(outputDir.path, 'bad.bin'));

    await expectLater(
      client.downloadArtifactToFile(
        artifact: _artifact(payload.length, digest),
        destination: destination,
      ),
      throwsA(
        isA<CockpitSupervisorClientException>().having(
          (error) => error.code,
          'code',
          'artifactIntegrityMismatch',
        ),
      ),
    );
    expect(await destination.exists(), isFalse);
    expect(outputDir.listSync(), isEmpty);
  });
}

CockpitArtifactResource _artifact(int sizeBytes, String sha256) =>
    CockpitArtifactResource(
      artifactId: 'artifactA',
      workspaceId: 'workspaceA',
      runId: 'runA',
      kind: 'attempt.screenshot',
      relativePath: 'artifacts/bundle/file.bin',
      mediaType: 'application/octet-stream',
      sizeBytes: sizeBytes,
      sha256: sha256,
      createdAt: DateTime.utc(2026, 12, 30),
      downloadUrl: '/api/v2/runs/runA/artifacts/artifactA',
    );

final class _ArtifactServer {
  _ArtifactServer._(this._server);

  static const String engineVersion = '9.9.9-download-timeout';

  final HttpServer _server;
  List<int> payload = const <int>[];
  int chunkSize = 64;
  Duration headerDelay = Duration.zero;
  Duration interChunkDelay = Duration.zero;
  bool stallAfterFirstChunk = false;
  bool corruptPayloadByte = false;
  final List<Completer<void>> _stallers = <Completer<void>>[];

  Uri get endpoint => Uri.parse('http://127.0.0.1:${_server.port}');

  static Future<_ArtifactServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final wrapped = _ArtifactServer._(server);
    server.listen((request) => unawaited(wrapped._handle(request)));
    return wrapped;
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      if (request.uri.path == '/_cockpit/health' ||
          request.uri.path == '/api/v2/server') {
        request.response.statusCode = HttpStatus.ok;
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode(
            CockpitServerInfo(
              instanceId: 'download-timeout-test',
              apiVersion: CockpitApiVersion(major: 2, minor: 0),
              engineVersion: engineVersion,
              startedAt: DateTime.now().toUtc(),
            ).toJson(),
          ),
        );
        await request.response.close();
        return;
      }
      if (headerDelay > Duration.zero) {
        await Future<void>.delayed(headerDelay);
      }
      final digest = sha256.convert(payload).toString();
      request.response.bufferOutput = false;
      request.response.statusCode = HttpStatus.ok;
      request.response.headers
        ..contentType = ContentType.binary
        ..contentLength = payload.length
        ..set('Digest', 'sha-256=$digest');
      final bytes = List<int>.of(payload);
      if (corruptPayloadByte && bytes.isNotEmpty) {
        bytes[0] ^= 0xff;
      }
      for (var offset = 0; offset < bytes.length; offset += chunkSize) {
        if (offset > 0 && interChunkDelay > Duration.zero) {
          await Future<void>.delayed(interChunkDelay);
        }
        final end = offset + chunkSize < bytes.length
            ? offset + chunkSize
            : bytes.length;
        request.response.add(bytes.sublist(offset, end));
        await request.response.flush();
        if (stallAfterFirstChunk) {
          final stall = Completer<void>();
          _stallers.add(stall);
          await stall.future;
        }
      }
      await request.response.close();
    } on Object {
      // Client aborted on expected timeout.
    }
  }

  Future<void> close() async {
    for (final stall in _stallers) {
      if (!stall.isCompleted) stall.complete();
    }
    await _server.close(force: true);
  }
}

final class _NoopDirectorySyncer implements CockpitDirectorySyncer {
  const _NoopDirectorySyncer();

  @override
  Future<void> sync(String directoryPath) async {}
}
