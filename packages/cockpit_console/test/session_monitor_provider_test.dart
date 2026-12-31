import 'dart:convert';
import 'dart:io';

import 'package:cockpit/cockpit.dart';
import 'package:cockpit_console/src/providers/core_providers.dart';
import 'package:cockpit_console/src/providers/session_monitor_models.dart';
import 'package:cockpit_console/src/providers/session_monitor_provider.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test(
    'loadExtensions surfaces command failure and clears stale extensions',
    () => HttpOverrides.runWithHttpOverrides(() async {
      final created = await Directory.systemTemp.createTemp(
        'cockpit-console-session-ext-',
      );
      final home = Directory(p.normalize(await created.resolveSymbolicLinks()));
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
        if (await home.exists()) await home.delete(recursive: true);
      });

      var failCommand = false;
      server.listen((request) async {
        final response = request.response;
        final path = request.uri.path;
        if (request.method == 'GET' &&
            (path == '/_cockpit/health' || path == '/api/v2/server')) {
          response.statusCode = HttpStatus.ok;
          response.headers.contentType = ContentType.json;
          response.write(
            jsonEncode(
              CockpitServerInfo(
                instanceId: 'session-ext-test',
                apiVersion: CockpitApiVersion(major: 2, minor: 0),
                engineVersion: '4.10.0',
                startedAt: DateTime.now().toUtc(),
              ).toJson(),
            ),
          );
          await response.close();
          return;
        }
        if (request.method == 'GET' &&
            path == '/api/v2/workspaces/ws-1/operations') {
          final descriptors = <Map<String, Object?>>[
            _workspaceOperationDescriptor('command.run'),
          ];
          response.statusCode = HttpStatus.ok;
          response.headers.contentType = ContentType.json;
          response.write(
            jsonEncode(<String, Object?>{
              'items': descriptors,
              'totalCount': descriptors.length,
            }),
          );
          await response.close();
          return;
        }
        if (request.method == 'POST' &&
            path == '/api/v2/workspaces/ws-1/operations') {
          final now = DateTime.now().toUtc();
          final output = failCommand
              ? <String, Object?>{
                  'command': <String, Object?>{
                    'success': false,
                    'error': <String, Object?>{
                      'code': 'unsupported',
                      'message': 'describeApp failed on target',
                    },
                  },
                }
              : <String, Object?>{
                  'command': <String, Object?>{'success': true},
                  'appState': <String, Object?>{
                    'extensions': <Map<String, Object?>>[
                      <String, Object?>{'id': 'demo.ext'},
                    ],
                  },
                };
          response.statusCode = HttpStatus.ok;
          response.headers.contentType = ContentType.json;
          response.write(
            jsonEncode(
              CockpitOperationResult(
                operationId: 'op-command-run',
                kind: 'command.run',
                lifecycle: CockpitOperationLifecycle.completed,
                outcome: CockpitOperationOutcome.succeeded,
                submittedAt: now,
                startedAt: now,
                finishedAt: now,
                workspaceId: 'ws-1',
                output: output,
              ).toJson(),
            ),
          );
          await response.close();
          return;
        }
        response.statusCode = HttpStatus.notFound;
        await response.close();
      });

      final paths = CockpitHomePaths(home.path);
      final identity = await const CockpitSystemProcessIdentityProbe()
          .readStartIdentity(pid);
      await CockpitDaemonDiscoveryStore(
        paths: paths,
        permissionHardener: const CockpitPosixPermissionHardener(),
        directorySyncer: const _NoopDirectorySyncer(),
      ).write(
        CockpitDaemonDiscovery(
          instanceId: 'session-ext-test',
          processId: pid,
          processStartIdentity: identity!,
          endpoint: Uri.parse('http://127.0.0.1:${server.port}'),
          bearerToken: 'session-ext-token-0123456789abcdef',
          apiMajor: 2,
          apiMinor: 0,
          engineVersion: '4.10.0',
          startedAt: DateTime.now().toUtc(),
          authorizationMode: CockpitAuthorizationMode.yolo,
        ),
      );
      final api = CockpitSupervisorApiClient(
        lifecycle: CockpitDaemonLifecycleClient(
          paths: paths,
          executable: 'dart',
          daemonArguments: const <String>[],
          restartArguments: const <String>[],
          permissionHardener: const CockpitPosixPermissionHardener(),
          directorySyncer: const _NoopDirectorySyncer(),
          requiredEngineVersion: '4.10.0',
        ),
      );
      final supervisorClient = ConsoleSupervisorClient.fromApi(api);
      const key = SessionMonitorKey(workspaceId: 'ws-1', sessionId: 's-1');
      final container = ProviderContainer(
        overrides: [
          supervisorProvider.overrideWith(
            () => _StubSupervisorNotifier(supervisorClient),
          ),
          sessionMonitorProvider.overrideWith(
            () => _SelectedSessionMonitorNotifier(key),
          ),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(sessionMonitorProvider.notifier);
      await notifier.loadExtensions(key);
      var detail = container.read(sessionMonitorProvider).detail(key);
      expect(detail.sectionErrors[SessionMonitorSection.overview], isNull);
      expect(detail.extensions, isNotNull);

      failCommand = true;
      await notifier.loadExtensions(key);
      detail = container.read(sessionMonitorProvider).detail(key);
      expect(detail.extensions, isNull);
      expect(
        detail.sectionErrors[SessionMonitorSection.overview],
        'describeApp failed on target',
      );
    }, _RealHttpOverrides()),
  );
}

final class _RealHttpOverrides extends HttpOverrides {}

Map<String, Object?> _workspaceOperationDescriptor(String kind) =>
    CockpitOperationDescriptor(
      kind: kind,
      title: kind,
      description: kind,
      scope: CockpitOperationScope.workspace,
      mutationClass: CockpitMutationClass.mutating,
      idempotency: CockpitIdempotencyBehavior.optional,
      executionMode: CockpitOperationExecutionMode.synchronous,
      defaultTimeoutMs: 5000,
      maximumTimeoutMs: 30000,
      requestSchemaRef: r'#/$defs/request',
      responseSchemaRef: r'#/$defs/response',
    ).toJson();

final class _StubSupervisorNotifier extends SupervisorNotifier {
  _StubSupervisorNotifier(this._client);

  final ConsoleSupervisorClient _client;

  @override
  Future<ConsoleSupervisorClient> ensureClient() async => _client;
}

final class _SelectedSessionMonitorNotifier extends SessionMonitorNotifier {
  _SelectedSessionMonitorNotifier(this._key);

  final SessionMonitorKey _key;

  @override
  SessionMonitorState build() {
    ref.onDispose(stop);
    return SessionMonitorState(selected: _key);
  }
}

final class _NoopDirectorySyncer implements CockpitDirectorySyncer {
  const _NoopDirectorySyncer();

  @override
  Future<void> sync(String path) async {}
}
