import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/foundation/cockpit_home.dart';
import 'package:cockpit/src/foundation/cockpit_locked_json_store.dart';
import 'package:cockpit/src/foundation/cockpit_permissions.dart';
import 'package:cockpit/src/supervisor/cockpit_daemon_host.dart';
import 'package:cockpit/src/supervisor/cockpit_supervisor_authorization.dart';
import 'package:cockpit/src/supervisor/cockpit_supervisor_http_support.dart';
import 'package:cockpit/src/supervisor/cockpit_supervisor_operation_catalog.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test(
    'oversized FormatException messages are bounded to 4096 chars',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final support = CockpitSupervisorHttpSupport(
        CockpitServerInfo(
          instanceId: 'instance-1',
          apiVersion: CockpitApiVersion(major: 2, minor: 0),
          engineVersion: '5.0.0',
          startedAt: DateTime.utc(2026),
        ),
      );
      server.listen((request) async {
        await support.error(request, FormatException('x' * 9000));
      });

      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final request = await client.getUrl(
        Uri.parse('http://127.0.0.1:${server.port}/test'),
      );
      final response = await request.close();
      final body =
          jsonDecode(await utf8.decoder.bind(response).join())
              as Map<String, Object?>;
      final error = body['error']! as Map<String, Object?>;
      final message = error['message']! as String;

      expect(response.statusCode, HttpStatus.badRequest);
      expect(error['code'], CockpitErrorCode.invalidRequest);
      expect(message.length, 4096);
      expect(message, endsWith('...'));
    },
  );

  test('target registration URLs enforce a strict loopback boundary', () {
    for (final valid in <Map<String, Object?>>[
      <String, Object?>{'wdaUrl': 'http://127.0.0.1:8100'},
      <String, Object?>{'wdaUrl': 'https://localhost:8100/status'},
      <String, Object?>{'wdaUrl': 'http://[::1]:8100'},
      <String, Object?>{'cdpUrl': 'ws://127.0.0.1:9222/devtools/page/1'},
      <String, Object?>{'cdpUrl': 'wss://localhost:9222/devtools/page/1'},
      <String, Object?>{'cdpUrl': 'http://127.0.0.2:9222/json'},
    ]) {
      expect(
        () => cockpitValidateTargetRegistrationUrls(valid),
        returnsNormally,
        reason: '$valid',
      );
    }

    for (final invalid in <Map<String, Object?>>[
      <String, Object?>{'wdaUrl': 'http://169.254.169.254/latest/meta-data/'},
      <String, Object?>{'wdaUrl': 'http://10.0.0.5:8100'},
      <String, Object?>{'wdaUrl': 'http://evil.example:8100'},
      <String, Object?>{'wdaUrl': 'http://user:pass@127.0.0.1:8100'},
      <String, Object?>{'wdaUrl': 'http://0.0.0.0:8100'},
      <String, Object?>{'wdaUrl': 'http://[::]:8100'},
      <String, Object?>{'wdaUrl': 'http://2130706433:8100'},
      <String, Object?>{'cdpUrl': 'ws://evil.example:9222/devtools'},
      <String, Object?>{'cdpUrl': 'http://192.168.1.20:9222/json'},
      <String, Object?>{'cdpUrl': 'file:///etc/passwd'},
    ]) {
      expect(
        () => cockpitValidateTargetRegistrationUrls(invalid),
        throwsA(
          isA<CockpitApiException>().having(
            (error) => error.error.code,
            'code',
            CockpitErrorCode.invalidRequest,
          ),
        ),
        reason: '$invalid',
      );
    }
  });

  test('sensitive workspace operations require explicit authorization', () {
    final policy = CockpitSupervisorAuthorizationPolicy();
    for (final kind in const <String>[
      'world.apply',
      'world.clear',
      'target.register',
      'viewport.set',
      'recorder.export',
    ]) {
      final metadata = CockpitSupervisorOperationCatalog.require(kind);
      expect(metadata.descriptor.safetyEffects, isNotEmpty, reason: kind);
      expect(metadata.requiresExplicitAuthorization, isTrue, reason: kind);
      expect(
        () => policy.authorizeOperation(
          metadata,
          CockpitOperationInvocation(kind: kind, workspaceId: 'workspace-1'),
        ),
        throwsA(
          isA<CockpitApiException>().having(
            (error) => error.error.code,
            'code',
            'operationNotAuthorized',
          ),
        ),
        reason: kind,
      );
    }
  });

  test(
    'daemon host rejects mismatched lengths and aborts committed errors cleanly',
    () async {
      final home = await Directory.systemTemp.createTemp('cockpit-daemon-sec-');
      addTearDown(() => home.delete(recursive: true));
      final paths = CockpitHomePaths(
        p.normalize(await home.resolveSymbolicLinks()),
      );
      await Directory(paths.home).create(recursive: true);
      final host = CockpitDaemonHost(
        paths: paths,
        serverInfo: CockpitServerInfo(
          instanceId: 'daemon-sec',
          apiVersion: CockpitApiVersion(major: 2, minor: 0),
          engineVersion: '5.0.0',
          startedAt: DateTime.utc(2026),
        ),
        requestHandler: (request) async {
          if (request.uri.path == '/committed-failure') {
            request.response.statusCode = HttpStatus.ok;
            request.response.headers.contentType = ContentType.text;
            request.response.write('partial');
            await request.response.flush();
            throw const SocketException('simulated mid-stream failure');
          }
          request.response.statusCode = HttpStatus.ok;
          request.response.write('ok');
          await request.response.close();
        },
        shutdownHandler: (_) async {},
        permissionHardener: Platform.isWindows
            ? const CockpitWindowsAclPermissionHardener()
            : const CockpitPosixPermissionHardener(),
        directorySyncer: const _NoopDirectorySyncer(),
      );
      final discovery = await host.start();
      addTearDown(() => host.stop(CockpitDaemonShutdownMode.emergency));

      final client = HttpClient();
      addTearDown(() => client.close(force: true));

      for (final token in <String>[
        '',
        'short',
        '${discovery.bearerToken}extra',
        '${discovery.bearerToken.substring(0, discovery.bearerToken.length - 1)}!',
      ]) {
        final request = await client.getUrl(
          discovery.endpoint.replace(path: '/_cockpit/health'),
        );
        if (token.isNotEmpty) {
          request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        }
        final response = await request.close();
        await response.drain<void>();
        expect(response.statusCode, HttpStatus.unauthorized, reason: token);
      }

      // Valid bearer token still reaches health cleanly.
      final okRequest = await client.getUrl(
        discovery.endpoint.replace(path: '/_cockpit/health'),
      );
      okRequest.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${discovery.bearerToken}',
      );
      final okResponse = await okRequest.close();
      await okResponse.drain<void>();
      expect(okResponse.statusCode, HttpStatus.ok);

      // Post-commit failure aborts cleanly without throwing or poisoning host.
      final streamRequest = await client.getUrl(
        discovery.endpoint.replace(path: '/committed-failure'),
      );
      streamRequest.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${discovery.bearerToken}',
      );
      final streamResponse = await streamRequest.close();
      final chunks = await utf8.decoder.bind(streamResponse).join();
      expect(streamResponse.statusCode, HttpStatus.ok);
      expect(chunks, 'partial');

      // Daemon remains healthy after handling the committed stream error.
      final afterRequest = await client.getUrl(
        discovery.endpoint.replace(path: '/_cockpit/health'),
      );
      afterRequest.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${discovery.bearerToken}',
      );
      final afterResponse = await afterRequest.close();
      await afterResponse.drain<void>();
      expect(afterResponse.statusCode, HttpStatus.ok);
    },
  );
}

final class _NoopDirectorySyncer implements CockpitDirectorySyncer {
  const _NoopDirectorySyncer();

  @override
  Future<void> sync(String directoryPath) async {}
}
