import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/application/cockpit_app_handle.dart';
import 'package:cockpit/src/application/cockpit_app_temp_store.dart';
import 'package:cockpit/src/cli/cockpit_cli_runtime.dart';
import 'package:cockpit/src/cli/cockpit_cli_session_handles.dart';
import 'package:cockpit/src/cli/cockpit_command_runner.dart';
import 'package:cockpit/src/cli/cockpit_dev_world.dart';
import 'package:cockpit/src/cli/cockpit_dev_runtime.dart';
import 'package:cockpit/src/foundation/cockpit_locked_json_store.dart';
import 'package:cockpit/src/foundation/cockpit_permissions.dart';
import 'package:cockpit/src/foundation/cockpit_world_document.dart';
import 'package:cockpit/src/session/cockpit_remote_session_handle.dart';
import 'package:cockpit/src/worker/cockpit_json_rpc_peer.dart';
import 'package:cockpit/src/worker/cockpit_worker_application_support.dart';
import 'package:cockpit/src/worker/cockpit_worker_artifact_retainer.dart';
import 'package:cockpit/src/worker/cockpit_worker_development_session_runtime.dart';
import 'package:cockpit/src/worker/cockpit_worker_document_index.dart';
import 'package:cockpit/src/worker/cockpit_worker_interactive_operations.dart';
import 'package:cockpit/src/worker/cockpit_worker_process_manager.dart';
import 'package:cockpit/src/worker/cockpit_worker_resource_grant.dart';
import 'package:cockpit/src/worker/cockpit_worker_runtime_registry.dart';
import 'package:cockpit/src/worker/cockpit_workspace_operation_registry.dart';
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

  test(
    'dev world apply forwards relative sourceFile and worker resolves sibling bodyFile safely',
    () async {
      final tempDir = Directory(
        p.normalize(
          (await Directory.systemTemp.createTemp(
            'cockpit-dev-world-apply-',
          )).resolveSymbolicLinksSync(),
        ),
      );
      addTearDown(() => tempDir.delete(recursive: true));

      final worldDir = Directory(p.join(tempDir.path, 'cockpit', 'worlds'))
        ..createSync(recursive: true);
      final assetDir = Directory(p.join(worldDir.path, 'assets'))
        ..createSync(recursive: true);
      final assetBytes = <int>[10, 20, 30, 40];
      File(p.join(assetDir.path, 'foo.png')).writeAsBytesSync(assetBytes);
      final worldFile = File(p.join(worldDir.path, 'captured.yaml'))
        ..writeAsStringSync('''
schemaVersion: cockpit.world/v1
world: captured-apply
http:
  - id: img
    path: /img.png
    status: 200
    bodyFile: assets/foo.png
''');

      final store = CockpitCliSessionHandleStore.file(
        path: p.join(tempDir.path, 'sessions.json'),
        permissionHardener: const _NoopPermissionHardener(),
        directorySyncer: const _NoopDirectorySyncer(),
      );
      await store.bindDevelopment(
        checkoutIdentity: 'b' * 64,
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
      Map<String, Object?>? appliedInput;
      final submittedAt = DateTime.utc(2026);
      final runtime = CockpitCliRuntime(
        workingDirectory: tempDir.path,
        stdoutSink: StringBuffer(),
        stderrSink: StringBuffer(),
        sessionHandleStoreProvider: () async => store,
      );
      final dev = CockpitDevRuntime(
        runtime,
        operationInvoker: (handle, kind, input) async {
          if (kind == 'world.apply') {
            appliedInput = input;
          }
          return CockpitOperationResult(
            operationId: 'op-$kind',
            workspaceId: handle.workspaceId,
            kind: kind,
            lifecycle: CockpitOperationLifecycle.completed,
            outcome: CockpitOperationOutcome.succeeded,
            submittedAt: submittedAt,
            startedAt: submittedAt,
            finishedAt: submittedAt,
            output: kind == 'session.development.get'
                ? <String, Object?>{
                    'sessionId': handle.sessionId,
                    'targetId': handle.targetId,
                    'appId': handle.appId,
                    'status': const <String, Object?>{
                      'state': 'ready',
                      'appReachable': true,
                      'remoteSessionReachable': true,
                    },
                  }
                : const <String, Object?>{'changed': true},
          );
        },
      );
      final service = CockpitDevWorldService(runtime, dev);
      final decoded = service.world('cockpit/worlds/captured.yaml', null);
      final exitCode = await service.apply(
        decoded,
        sessionReference: '1',
        sourceFile: worldFile.path,
      );
      expect(exitCode, 0);
      expect(appliedInput?['sourceFile'], 'cockpit/worlds/captured.yaml');

      // Exercise the worker handler end-to-end against a loopback app bridge.
      final uploadedAssets = <List<int>>[];
      Map<String, Object?>? appliedWorldPayload;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        if (request.method == 'PUT' &&
            request.uri.path.startsWith('/world/assets/')) {
          final bytes = <int>[];
          await for (final chunk in request) {
            bytes.addAll(chunk);
          }
          uploadedAssets.add(bytes);
          request.response.statusCode = HttpStatus.noContent;
          await request.response.close();
          return;
        }
        if (request.method == 'POST' && request.uri.path == '/world/apply') {
          appliedWorldPayload = Map<String, Object?>.from(
            jsonDecode(await utf8.decoder.bind(request).join())
                as Map<Object?, Object?>,
          );
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode(
              CockpitWorldResult(
                changed: true,
                state: CockpitWorldState(
                  active: true,
                  world: appliedWorldPayload!['world']! as String,
                ),
              ).toJson(),
            ),
          );
          await request.response.close();
          return;
        }
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      });

      final stateRoot = p.join(tempDir.path, 'state');
      final registry = CockpitWorkerRuntimeRegistry(
        workspaceId: 'ws-1',
        workspaceRoot: tempDir.path,
        stateRoot: stateRoot,
        stateStore: CockpitInMemoryWorkerRuntimeStateStore(),
      );
      final targetId = await registry.registerTarget(
        CockpitWorkerTargetRegistration(
          workspaceId: 'ws-1',
          platform: 'macos',
          deviceId: 'macos',
        ),
      );
      final app = await registry.recordApp(
        targetId: targetId,
        handle: CockpitAppHandle.fromRemoteSession(
          CockpitRemoteSessionHandle(
            platform: 'macos',
            deviceId: 'macos',
            projectDir: tempDir.path,
            target: 'cockpit/main.dart',
            appId: 'app-1',
            platformAppIdKnown: false,
            host: '127.0.0.1',
            hostPort: server.port,
            devicePort: server.port,
            baseUrl: 'http://127.0.0.1:${server.port}',
            launchedAt: submittedAt,
          ),
        ),
      );
      final sessionId = await registry.sessionIdForApp(app.appId);
      final binding = await registry.requireSession(sessionId);
      final ops = CockpitWorkerInteractiveOperations(
        workspaceId: 'ws-1',
        workspaceRoot: tempDir.path,
        registry: registry,
        developmentRuntime: CockpitWorkerDevelopmentSessionRuntime(
          appTempStore: CockpitAppTempStore(
            root: p.join(stateRoot, 'app-temp'),
            permissionHardener: const _NoopPermissionHardener(),
          ),
        ),
        documents: CockpitWorkerDocumentIndex(
          workspaceId: 'ws-1',
          workspaceRoot: tempDir.path,
          stateRoot: stateRoot,
          permissionHardener: const _NoopPermissionHardener(),
          directorySyncer: const _NoopDirectorySyncer(),
        ),
        producerRoot: p.join(stateRoot, 'producer'),
        targets: registry,
        processManager: CockpitWorkerProcessManager(),
      );
      final now = DateTime.now().toUtc();
      final context = CockpitWorkspaceOperationContext(
        workspaceId: 'ws-1',
        workspaceRoot: tempDir.path,
        requestId: 'req-1',
        deadline: now.add(const Duration(minutes: 1)),
        idempotencyKey: 'idem-1',
        requiredFeatures: const <String>[],
        cancellation: CockpitRpcCancellation.detached(),
      );
      final grants = <CockpitWorkerResourceGrant>[
        CockpitWorkerResourceGrant(
          grantId: 'g-1',
          leaseId: 'l-1',
          workspaceId: 'ws-1',
          holderId: 'h-1',
          resourceKind: CockpitLeaseResourceKind.session,
          resourceId: binding.resourceId,
          expiresAt: now.add(const Duration(minutes: 5)),
        ),
      ];
      final sanitizer = CockpitWorkerResultSanitizer(
        workspaceRoot: tempDir.path,
        registry: registry,
        artifactRetainer: CockpitWorkerArtifactRetainer(
          stateRoot: stateRoot,
          producerRoot: p.join(stateRoot, 'producer'),
          permissionHardener: const _NoopPermissionHardener(),
          directorySyncer: const _NoopDirectorySyncer(),
        ),
      );

      await ops.execute(
        kind: 'world.apply',
        input: <String, Object?>{
          'sessionId': sessionId,
          ...decoded.toJson(),
          'sourceFile': 'cockpit/worlds/captured.yaml',
        },
        context: context,
        grants: grants,
        sanitizer: sanitizer,
      );
      expect(uploadedAssets, hasLength(1));
      expect(uploadedAssets.single, assetBytes);
      expect(appliedWorldPayload?['world'], 'captured-apply');

      await expectLater(
        ops.execute(
          kind: 'world.apply',
          input: <String, Object?>{
            'sessionId': sessionId,
            'world': 'escape',
            'http': const <Object?>[
              <String, Object?>{
                'id': 'img',
                'path': '/img.png',
                'status': 200,
                'bodyFile': '../escape.png',
              },
            ],
            'sourceFile': 'cockpit/worlds/captured.yaml',
          },
          context: context,
          grants: grants,
          sanitizer: sanitizer,
        ),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        ops.execute(
          kind: 'world.apply',
          input: <String, Object?>{
            'sessionId': sessionId,
            'world': 'bad-source',
            'sourceFile': '../escape.yaml',
          },
          context: context,
          grants: grants,
          sanitizer: sanitizer,
        ),
        throwsA(isA<FormatException>()),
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
