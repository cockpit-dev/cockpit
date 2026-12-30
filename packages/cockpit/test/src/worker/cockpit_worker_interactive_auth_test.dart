import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cockpit/src/application/cockpit_app_handle.dart';
import 'package:cockpit/src/application/cockpit_app_temp_store.dart';
import 'package:cockpit/src/development/cockpit_app_pause_guard.dart';
import 'package:cockpit/src/development/cockpit_development_session_handle.dart';
import 'package:cockpit/src/development/cockpit_vm_network_profiler.dart';
import 'package:cockpit/src/foundation/cockpit_locked_json_store.dart';
import 'package:cockpit/src/foundation/cockpit_permissions.dart';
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
  test('worker interactive read operations forward remote authToken', () async {
    const secret = 'worker-read-auth-token';
    final observedTokens = <String?>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      final token = request.headers.value('x-cockpit-token');
      observedTokens.add(token);
      request.response.headers.contentType = ContentType.json;
      if (token != secret) {
        request.response.statusCode = HttpStatus.unauthorized;
        request.response.write('{"error":"unauthorized","message":"denied"}');
        await request.response.close();
        return;
      }
      request.response.write(
        jsonEncode(
          CockpitSnapshot(
            routeName: '/auth-check',
            runtime: CockpitRuntimeSnapshot(
              totalEntryCount: 1,
              errorCount: 1,
              warningCount: 0,
              capturedEntryCount: 1,
              entries: <CockpitRuntimeEvent>[
                CockpitRuntimeEvent(
                  eventId: 'runtime-1',
                  kind: CockpitRuntimeEventKind.flutterError,
                  severity: CockpitRuntimeEventSeverity.error,
                  message: 'auth-protected error',
                  recordedAt: DateTime.utc(2026, 12, 30),
                ),
              ],
            ),
            network: CockpitNetworkSnapshot(
              totalEntryCount: 1,
              failureCount: 0,
              capturedEntryCount: 1,
              entries: <CockpitNetworkEntry>[
                CockpitNetworkEntry(
                  requestId: '42',
                  method: 'GET',
                  uri: 'https://example.test/data',
                  startedAt: DateTime.utc(2026, 12, 30),
                  durationMs: 12,
                  statusCode: 200,
                ),
              ],
            ),
          ).toJson(),
        ),
      );
      await request.response.close();
    });

    final temporary = await Directory.systemTemp.createTemp(
      'cockpit-worker-auth-reads-',
    );
    addTearDown(() => temporary.delete(recursive: true));
    final workspaceRoot = await temporary.resolveSymbolicLinks();
    final stateRoot = p.join(workspaceRoot, 'state');
    await Directory(
      p.join(stateRoot, 'producer', 'tmp'),
    ).create(recursive: true);

    final registry = CockpitWorkerRuntimeRegistry(
      workspaceId: 'workspaceA',
      workspaceRoot: workspaceRoot,
      stateRoot: stateRoot,
      stateStore: CockpitInMemoryWorkerRuntimeStateStore(),
    );
    final targetId = await registry.registerTarget(
      const CockpitWorkerTargetRegistration(
        workspaceId: 'workspaceA',
        platform: 'macos',
        deviceId: 'macos-1',
      ),
    );
    final endpoint = Uri.parse('http://127.0.0.1:${server.port}');
    final remote = CockpitRemoteSessionHandle(
      platform: 'macos',
      deviceId: 'macos-1',
      projectDir: workspaceRoot,
      target: 'lib/main.dart',
      appId: 'auth-app',
      platformAppIdKnown: false,
      host: endpoint.host,
      hostPort: endpoint.port,
      devicePort: endpoint.port,
      baseUrl: endpoint.toString(),
      authToken: secret,
      launchedAt: DateTime.utc(2026, 12, 30),
    );
    final recorded = await registry.recordApp(
      targetId: targetId,
      handle: CockpitAppHandle.fromDevelopmentSession(
        CockpitDevelopmentSessionHandle(
          developmentSessionId: 's_auth1',
          platform: 'macos',
          deviceId: 'macos-1',
          projectDir: workspaceRoot,
          target: 'lib/main.dart',
          appId: 'auth-app',
          appBaseUrl: endpoint.toString(),
          supervisorBaseUrl: 'cockpit-worker://development/s_auth1',
          launchedAt: DateTime.utc(2026, 12, 30),
          reloadGeneration: 0,
          remoteSessionHandle: remote,
          vmServiceUri: Uri.parse('ws://127.0.0.1:9/ws'),
        ),
      ),
    );
    final sessionId = await registry.sessionIdForApp(recorded.appId);
    final binding = await registry.requireSession(sessionId);
    final now = DateTime.now().toUtc();
    final operations = CockpitWorkerInteractiveOperations(
      workspaceId: 'workspaceA',
      workspaceRoot: workspaceRoot,
      registry: registry,
      developmentRuntime: CockpitWorkerDevelopmentSessionRuntime(
        appTempStore: CockpitAppTempStore(
          root: p.join(stateRoot, 'app-temp'),
          permissionHardener: const CockpitPosixPermissionHardener(),
        ),
      ),
      documents: CockpitWorkerDocumentIndex(
        workspaceId: 'workspaceA',
        workspaceRoot: workspaceRoot,
        stateRoot: stateRoot,
        permissionHardener: const CockpitPosixPermissionHardener(),
        directorySyncer: const _NoopDirectorySyncer(),
      ),
      producerRoot: p.join(stateRoot, 'producer'),
      targets: registry,
      processManager: CockpitWorkerProcessManager(),
      appPauseGuard: const _RunningPauseGuard(),
      networkProfiler: _FakeNetworkProfiler(),
    );
    final sanitizer = CockpitWorkerResultSanitizer(
      workspaceRoot: workspaceRoot,
      registry: registry,
      artifactRetainer: CockpitWorkerArtifactRetainer(
        stateRoot: stateRoot,
        producerRoot: p.join(stateRoot, 'producer'),
        permissionHardener: const CockpitPosixPermissionHardener(),
        directorySyncer: const _NoopDirectorySyncer(),
      ),
    );
    final context = CockpitWorkspaceOperationContext(
      workspaceId: 'workspaceA',
      workspaceRoot: workspaceRoot,
      requestId: 'request-auth-1',
      deadline: now.add(const Duration(minutes: 2)),
      idempotencyKey: 'idem-auth-1',
      requiredFeatures: const <String>[],
      cancellation: CockpitRpcCancellation.detached(),
    );
    final captureGrants = <CockpitWorkerResourceGrant>[
      CockpitWorkerResourceGrant(
        grantId: 'grant-capture-1',
        leaseId: 'lease-capture-1',
        workspaceId: 'workspaceA',
        holderId: 'holder-1',
        resourceKind: CockpitLeaseResourceKind.capture,
        resourceId: binding.resourceId,
        expiresAt: now.add(const Duration(minutes: 5)),
      ),
    ];

    final logs = await operations.execute(
      kind: 'logs.read',
      input: <String, Object?>{'sessionId': sessionId},
      context: context,
      grants: const <CockpitWorkerResourceGrant>[],
      sanitizer: sanitizer,
    );
    expect(logs['source'], 'app_snapshot');
    expect(logs['lines'], <Object?>[
      'error flutterError: auth-protected error',
    ]);

    final network = await operations.execute(
      kind: 'network.read',
      input: <String, Object?>{'sessionId': sessionId},
      context: context,
      grants: const <CockpitWorkerResourceGrant>[],
      sanitizer: sanitizer,
    );
    expect((network['summary']! as Map<String, Object?>)['totalEntryCount'], 1);

    final body = await operations.execute(
      kind: 'network.body',
      input: <String, Object?>{
        'sessionId': sessionId,
        'requestId': '42',
        'body': 'response',
      },
      context: context,
      grants: captureGrants,
      sanitizer: sanitizer,
    );
    expect(body['requestId'], '42');
    expect(body['response'], isNotNull);

    final errors = await operations.execute(
      kind: 'errors.read',
      input: <String, Object?>{'sessionId': sessionId},
      context: context,
      grants: const <CockpitWorkerResourceGrant>[],
      sanitizer: sanitizer,
    );
    expect(errors['hasErrors'], isTrue);
    expect(
      ((errors['errors']! as List<Object?>).single!
          as Map<String, Object?>)['message'],
      'auth-protected error',
    );

    expect(observedTokens, hasLength(4));
    expect(observedTokens, everyElement(secret));
  });
}

final class _RunningPauseGuard implements CockpitAppPauseGuard {
  const _RunningPauseGuard();

  @override
  Future<void> ensureRunning({required Uri vmServiceUri}) async {}
}

final class _FakeNetworkProfiler implements CockpitNetworkProfiler {
  @override
  Future<void> enable({
    required String sessionId,
    required Uri vmServiceUri,
  }) async {}

  @override
  Future<CockpitVmNetworkBodies> readBodies({
    required String sessionId,
    required Uri vmServiceUri,
    required CockpitNetworkEntry entry,
  }) async => CockpitVmNetworkBodies(
    request: CockpitVmNetworkBody(
      bytes: Uint8List(0),
      complete: true,
      present: false,
    ),
    response: CockpitVmNetworkBody(
      bytes: Uint8List.fromList(utf8.encode('{"ok":true}')),
      complete: true,
      present: true,
      mediaType: 'application/json',
    ),
  );
}

final class _NoopDirectorySyncer implements CockpitDirectorySyncer {
  const _NoopDirectorySyncer();

  @override
  Future<void> sync(String directoryPath) async {}
}
