import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/cli/cockpit_cli_runtime.dart';
import 'package:cockpit/src/cli/cockpit_cli_session_handles.dart';
import 'package:cockpit/src/cli/cockpit_command_runner.dart';
import 'package:cockpit/src/cli/cockpit_dev_world.dart';
import 'package:cockpit/src/cli/cockpit_dev_runtime.dart';
import 'package:cockpit/src/foundation/cockpit_locked_json_store.dart';
import 'package:cockpit/src/foundation/cockpit_permissions.dart';
import 'package:cockpit/src/foundation/cockpit_world_document.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test(
    'dev exposes world apply/clear/status and decodes cockpit.world/v1 files',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'cockpit-dev-world-',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      final runtime = CockpitCliRuntime(
        workingDirectory: tempDir.path,
        stdoutSink: StringBuffer(),
        stderrSink: StringBuffer(),
      );
      final runner = CockpitCommandRunner(runtime: runtime);
      final dev = runner.commands['dev']!;
      expect(dev.subcommands.containsKey('world'), isTrue);
      expect(dev.subcommands.containsKey('mock'), isFalse);
      final worldParser = dev.subcommands['world']!.argParser;
      expect(worldParser.options.containsKey('name'), isTrue);
      expect(worldParser.options.containsKey('out'), isTrue);

      final service = CockpitDevWorldService(
        runtime,
        CockpitDevRuntime(runtime),
      );
      final worldFile = File(p.join(tempDir.path, 'worlds', 'demo.yaml'));
      await worldFile.parent.create(recursive: true);
      await worldFile.writeAsString(
        'schemaVersion: cockpit.world/v1\nworld: demo\n',
      );
      expect(service.world('worlds/demo.yaml', null).world, 'demo');
      expect(
        () => service.world('worlds/demo.yaml', '{"world":"demo"}'),
        throwsA(isA<FormatException>()),
      );
      expect(() => service.world(null, null), throwsA(isA<FormatException>()));
    },
  );

  test(
    'dev world capture reads network.read and network.body and writes valid YAML',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'cockpit-dev-world-capture-',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      final store = CockpitCliSessionHandleStore.file(
        path: p.join(tempDir.path, 'sessions.json'),
        permissionHardener: const _NoopPermissionHardener(),
        directorySyncer: const _NoopDirectorySyncer(),
      );
      await store.bindDevelopment(
        checkoutIdentity: 'a' * 64,
        checkoutPath: tempDir.path,
        projectPath: tempDir.path,
        workspaceId: 'ws-1',
        sessionId: 'sess-1',
        targetId: 'target-1',
        appId: 'app-1',
        entrypoint: 'cockpit/main.dart',
        platform: 'macos',
        deviceId: 'macos',
      );
      final stdout = StringBuffer();
      final runtime = CockpitCliRuntime(
        workingDirectory: tempDir.path,
        stdoutSink: stdout,
        stderrSink: StringBuffer(),
        sessionHandleStoreProvider: () async => store,
      );
      final submittedAt = DateTime.utc(2026);

      final dev = CockpitDevRuntime(
        runtime,
        operationInvoker: (handle, kind, input) async {
          return switch (kind) {
            'session.development.get' => CockpitOperationResult(
              operationId: 'op-get',
              workspaceId: handle.workspaceId,
              kind: kind,
              lifecycle: CockpitOperationLifecycle.completed,
              outcome: CockpitOperationOutcome.succeeded,
              submittedAt: submittedAt,
              startedAt: submittedAt,
              finishedAt: submittedAt,
              output: <String, Object?>{
                'sessionId': handle.sessionId,
                'targetId': handle.targetId,
                'appId': handle.appId,
                'status': const <String, Object?>{
                  'state': 'ready',
                  'appReachable': true,
                  'remoteSessionReachable': true,
                },
              },
            ),
            'network.read' => CockpitOperationResult(
              operationId: 'op-net',
              workspaceId: handle.workspaceId,
              kind: kind,
              lifecycle: CockpitOperationLifecycle.completed,
              outcome: CockpitOperationOutcome.succeeded,
              submittedAt: submittedAt,
              startedAt: submittedAt,
              finishedAt: submittedAt,
              output: <String, Object?>{
                'entries': <Object?>[
                  CockpitNetworkEntry(
                    requestId: '1',
                    method: 'GET',
                    uri: 'https://api.example.com/v1/profile',
                    startedAt: DateTime.utc(2026),
                    durationMs: 12,
                    statusCode: 200,
                    responseHeaders: const <String, String>{
                      'content-type': 'application/json; charset=utf-8',
                      'set-cookie': 'sid=drop-me',
                    },
                    responseBodyTruncated: true,
                  ).toJson(),
                ],
              },
            ),
            'network.body' => CockpitOperationResult(
              operationId: 'op-body',
              workspaceId: handle.workspaceId,
              kind: kind,
              lifecycle: CockpitOperationLifecycle.completed,
              outcome: CockpitOperationOutcome.succeeded,
              submittedAt: submittedAt,
              startedAt: submittedAt,
              finishedAt: submittedAt,
              output: const <String, Object?>{
                'response': <String, Object?>{
                  'artifact': <String, Object?>{
                    'artifactRef': <String, Object?>{
                      'artifactId': 'art-1',
                      'name': 'network-1-response.json',
                      'mediaType': 'application/json',
                    },
                  },
                },
              },
            ),
            _ => throw StateError('Unexpected operation: $kind'),
          };
        },
      );

      final service = CockpitDevWorldService(
        runtime,
        dev,
        artifactReader:
            (
              handle, {
              required artifactId,
              required name,
              required mediaType,
            }) async {
              expect(artifactId, 'art-1');
              return utf8.encode('{"access_token":"live-jwt","name":"Ada"}');
            },
      );

      final outFile = p.join(tempDir.path, 'worlds', 'captured.yaml');
      final exitCode = await service.capture(
        sessionReference: '1',
        name: 'profile-world',
        out: outFile,
      );
      expect(exitCode, 0);
      expect(File(outFile).existsSync(), isTrue);

      final decoded = cockpitDecodeWorld(
        await File(outFile).readAsString(),
        path: outFile,
      );
      expect(decoded.world, 'profile-world');
      expect(decoded.http, hasLength(1));
      expect(decoded.http.single.headers, isEmpty);
      expect(decoded.http.single.json, <String, Object?>{
        'access_token': 'mock-token-1',
        'name': 'Ada',
      });

      // --include-assets requires --out so bodyFile assets are never dangling.
      await expectLater(
        service.capture(sessionReference: '1', includeAssets: true),
        throwsFormatException,
      );
    },
  );
}

final class _NoopPermissionHardener implements CockpitPermissionHardener {
  const _NoopPermissionHardener();

  @override
  CockpitPermissionPolicy get policy => CockpitPermissionPolicy.posixOwnerOnly;

  @override
  Future<void> hardenDirectory(Directory directory) async {}

  @override
  Future<void> hardenFile(File file) async {}
}

final class _NoopDirectorySyncer implements CockpitDirectorySyncer {
  const _NoopDirectorySyncer();

  @override
  Future<void> sync(String directoryPath) async {}
}
