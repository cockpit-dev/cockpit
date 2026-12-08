import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/application/cockpit_app_handle.dart';
import 'package:cockpit/src/application/cockpit_app_temp_store.dart';
import 'package:cockpit/src/application/cockpit_application_service_exception.dart';
import 'package:cockpit/src/application/cockpit_read_network_service.dart';
import 'package:cockpit/src/application/cockpit_session_registry.dart';
import 'package:cockpit/src/foundation/cockpit_locked_json_store.dart';
import 'package:cockpit/src/foundation/cockpit_permissions.dart';
import 'package:cockpit/src/session/cockpit_remote_session_handle.dart';
import 'package:cockpit/src/worker/cockpit_case_run_adapter.dart';
import 'package:cockpit/src/worker/cockpit_json_rpc_peer.dart';
import 'package:cockpit/src/worker/cockpit_mock_declaration_store.dart';
import 'package:cockpit/src/worker/cockpit_worker_application_support.dart';
import 'package:cockpit/src/worker/cockpit_worker_artifact_retainer.dart';
import 'package:cockpit/src/worker/cockpit_worker_development_session_runtime.dart';
import 'package:cockpit/src/worker/cockpit_worker_document_index.dart';
import 'package:cockpit/src/worker/cockpit_worker_interactive_operations.dart';
import 'package:cockpit/src/worker/cockpit_worker_process_manager.dart';
import 'package:cockpit/src/worker/cockpit_worker_resource_grant.dart';
import 'package:cockpit/src/worker/cockpit_worker_runtime_registry.dart';
import 'package:cockpit/src/worker/cockpit_workspace_application_adapters.dart';
import 'package:cockpit/src/worker/cockpit_workspace_operation_registry.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Wire-level coverage for the worker's `mock.*` operations: every call runs
/// through the real adapters and the interactive backend to a loopback fake
/// app that serves the two mock routes.
void main() {
  test(
    'mock operations reach the app with URL paths and bodies intact',
    () async {
      final harness = await _Harness.create();
      addTearDown(harness.dispose);

      final applied = await harness.run('mock.apply', <String, Object?>{
        'sessionId': harness.sessionId,
        'scenario': 'checkout-error',
        'http': <Object?>[
          <String, Object?>{
            'id': 'cart',
            'path': '/api/cart*',
            'status': 500,
            'body': <String, Object?>{'file': '/etc/passwd', 'path': '/cart'},
          },
        ],
      });
      expect(applied, const <String, Object?>{
        'changed': true,
        'scenario': 'checkout-error',
        'http': <Object?>[
          <String, Object?>{'id': 'cart', 'hits': 0},
        ],
      });
      expect(harness.app.applyBodies.single, const <String, Object?>{
        'scenario': 'checkout-error',
        'http': <Object?>[
          <String, Object?>{
            'id': 'cart',
            'path': '/api/cart*',
            'status': 500,
            'body': <String, Object?>{'file': '/etc/passwd', 'path': '/cart'},
          },
        ],
      });

      final cleared = await harness.run('mock.clear', <String, Object?>{
        'sessionId': harness.sessionId,
      });
      expect(cleared, const <String, Object?>{'changed': true, 'http': []});
      expect(
        (await harness.run('mock.clear', <String, Object?>{
          'sessionId': harness.sessionId,
        }))['changed'],
        false,
      );
      expect(harness.app.requests, <String>[
        'POST /mock/apply',
        'POST /mock/clear',
        'POST /mock/clear',
      ]);
    },
  );

  test(
    'mock operations reject invalid scenarios before dialing the app',
    () async {
      final harness = await _Harness.create();
      addTearDown(harness.dispose);
      Future<Object?> Function() apply(Map<String, Object?> input) =>
          () => harness.run('mock.apply', <String, Object?>{
            'sessionId': harness.sessionId,
            ...input,
          });
      Map<String, Object?> rule({String id = 'a'}) => <String, Object?>{
        'id': id,
        'path': '/a',
      };

      await expectLater(
        apply(const <String, Object?>{}),
        throwsFormatException,
      );
      await expectLater(
        apply(const <String, Object?>{'scenario': ' '}),
        throwsFormatException,
      );
      await expectLater(
        apply(const <String, Object?>{'scenario': 'x', 'unexpected': true}),
        throwsFormatException,
      );
      for (final http in <Object?>[
        <Object?>[
          <String, Object?>{'id': 'a'},
        ],
        <Object?>[
          <String, Object?>{...rule(), 'status': 700},
        ],
        <Object?>[
          <String, Object?>{...rule(), 'abort': true, 'body': 'x'},
        ],
        <Object?>[rule(), rule()],
        <Object?>[
          for (var index = 0; index <= cockpitMockRuleMaximumCount; index += 1)
            rule(id: 'rule-$index'),
        ],
      ]) {
        await expectLater(
          apply(<String, Object?>{'scenario': 'x', 'http': http}),
          throwsFormatException,
          reason: '$http',
        );
      }
      await expectLater(
        harness.run('mock.clear', <String, Object?>{
          'sessionId': harness.sessionId,
          'scenario': 'x',
        }),
        throwsFormatException,
      );

      // The exemption is scoped to the scenario: other kinds still refuse to
      // carry a host path.
      await expectLater(
        harness.run('command.run', <String, Object?>{
          'sessionId': harness.sessionId,
          'command': <String, Object?>{
            'parameters': <String, Object?>{'sourcePath': '/tmp/private'},
          },
        }),
        throwsFormatException,
      );
      expect(harness.app.requestCount, 0);
    },
  );

  test('mock operations require a session grant', () async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);

    // Input is validated first, so each kind carries a valid scenario.
    for (final (kind, input) in const <(String, Map<String, Object?>)>[
      ('mock.apply', <String, Object?>{'scenario': 'x'}),
      ('mock.clear', <String, Object?>{}),
    ]) {
      await expectLater(
        harness.run(kind, <String, Object?>{
          'sessionId': harness.sessionId,
          ...input,
        }, grants: const <CockpitWorkerResourceGrant>[]),
        throwsA(
          isA<CockpitApplicationServiceException>().having(
            (error) => error.code,
            'code',
            'workerResourceGrantInvalid',
          ),
        ),
        reason: kind,
      );
    }
    expect(harness.app.requestCount, 0);
  });

  test("mock operations preserve the app's unavailability code", () async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    harness.app.unavailable = true;

    await expectLater(
      harness.run('mock.apply', <String, Object?>{
        'sessionId': harness.sessionId,
        'scenario': 'x',
      }),
      throwsA(
        isA<CockpitApplicationServiceException>().having(
          (error) => error.code,
          'code',
          'mockUnavailable',
        ),
      ),
    );
  });

  test('a change is declared for the next launch of the target', () async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);

    await harness.apply('relay-degraded');
    expect(await harness.declaredName(), 'relay-degraded');
    expect(harness.app.uris, <String>['/mock/apply']);
    // What is in effect needs no pointer to what the next launch starts with.
    expect((await harness.readNetwork())['declaredMock'], isNull);

    await harness.clear();
    expect(await harness.declaredName(), isNull);
    expect(harness.app.uris.last, '/mock/clear');
  });

  test('a transient change leaves the declaration alone', () async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    await harness.apply('relay-degraded');

    await harness.apply('checkout-error', persist: false);

    expect(await harness.declaredName(), 'relay-degraded');
    expect(harness.app.uris.last, '/mock/apply?persist=false');
    // The next launch starts from the declaration, not from what is in effect.
    final network = await harness.readNetwork();
    expect(network['declaredMock'], 'relay-degraded');
    expect(network['mock'], const <String, Object?>{
      'scenario': 'checkout-error',
      'http': <Object?>[
        <String, Object?>{'id': 'cart', 'hits': 0},
      ],
    });

    await harness.clear(persist: false);
    expect(await harness.declaredName(), 'relay-degraded');
    expect(harness.app.uris.last, '/mock/clear?persist=false');
    final cleared = await harness.readNetwork();
    expect(cleared['declaredMock'], 'relay-degraded');
    expect(cleared['mock'], const <String, Object?>{'http': <Object?>[]});
  });

  test('persist must be a boolean, and is asked for before dialing', () async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);

    for (final (kind, input) in const <(String, Map<String, Object?>)>[
      ('mock.apply', <String, Object?>{'scenario': 'x'}),
      ('mock.clear', <String, Object?>{}),
    ]) {
      for (final persist in <Object?>['false', 0]) {
        await expectLater(
          harness.run(kind, <String, Object?>{
            'sessionId': harness.sessionId,
            ...input,
            'persist': persist,
          }),
          throwsFormatException,
          reason: '$kind persist=$persist',
        );
      }
    }
    expect(harness.app.requestCount, 0);
  });

  test(
    'a session that can mock settles case runs on the declared scenario',
    () async {
      final harness = await _Harness.create();
      addTearDown(harness.dispose);
      await harness.apply('relay-degraded');

      final mock = (await harness.selectSession()).mockAdapter!;
      await mock.apply(
        const CockpitMockScenario(name: 'checkout-error'),
        timeout: const Duration(seconds: 5),
      );
      // A case run never decides what the next launch starts from.
      expect(harness.app.uris.last, '/mock/apply?persist=false');
      expect(await harness.declaredName(), 'relay-degraded');

      final restored = await mock.restore(timeout: const Duration(seconds: 5));

      expect(restored.changed, isTrue);
      expect(harness.app.uris.last, '/mock/apply?persist=false');
      expect(harness.app.applyBodies.last['scenario'], 'relay-degraded');
      expect(await harness.declaredName(), 'relay-degraded');
    },
  );

  test(
    'a session with nothing declared settles case runs on the real network',
    () async {
      final harness = await _Harness.create();
      addTearDown(harness.dispose);

      final mock = (await harness.selectSession()).mockAdapter!;
      await mock.apply(
        const CockpitMockScenario(name: 'checkout-error'),
        timeout: const Duration(seconds: 5),
      );
      await mock.restore(timeout: const Duration(seconds: 5));

      expect(harness.app.uris.last, '/mock/clear?persist=false');
    },
  );

  test('a session that cannot mock offers no mock adapter', () async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    harness.app.unavailable = true;

    final session = await harness.selectSession();

    expect(session.mockAdapter, isNull);
  });
}

final class _Harness {
  _Harness._(
    this._temporary,
    this.app,
    this._registry,
    this.declarations,
    this._adapters,
    this._context,
    this._grants,
    this.sessionId,
    this.targetId,
  );

  final Directory _temporary;
  final _FakeMockApp app;
  final CockpitWorkerRuntimeRegistry _registry;
  final CockpitMockDeclarationStore declarations;
  final List<CockpitWorkspaceOperationAdapter> _adapters;
  final CockpitWorkspaceOperationContext _context;
  final List<CockpitWorkerResourceGrant> _grants;
  final String sessionId;
  final String targetId;

  static Future<_Harness> create() async {
    final temporary = await Directory.systemTemp.createTemp(
      'cockpit-worker-mock-',
    );
    final workspaceRoot = await temporary.resolveSymbolicLinks();
    final stateRoot = p.join(workspaceRoot, 'state');
    await Directory(stateRoot).create();
    final app = await _FakeMockApp.start();
    final declarations = CockpitMockDeclarationStore.memory();
    final registry = CockpitWorkerRuntimeRegistry(
      workspaceId: 'workspaceA',
      workspaceRoot: workspaceRoot,
      stateRoot: stateRoot,
      stateStore: CockpitInMemoryWorkerRuntimeStateStore(),
      mockDeclarations: declarations,
    );
    final targetId = await registry.registerTarget(
      const CockpitWorkerTargetRegistration(
        workspaceId: 'workspaceA',
        platform: 'android',
        deviceId: 'emulator-5554',
      ),
    );
    final recorded = await registry.recordApp(
      targetId: targetId,
      handle: CockpitAppHandle.fromRemoteSession(
        CockpitRemoteSessionHandle(
          platform: 'android',
          deviceId: 'emulator-5554',
          projectDir: workspaceRoot,
          target: 'android',
          appId: 'mock-app',
          platformAppIdKnown: false,
          host: app.endpoint.host,
          hostPort: app.endpoint.port,
          devicePort: app.endpoint.port,
          baseUrl: app.endpoint.toString(),
          launchedAt: DateTime.utc(2026, 12, 8, 9),
        ),
      ),
    );
    final sessionId = await registry.sessionIdForApp(recorded.appId);
    final artifactRetainer = CockpitWorkerArtifactRetainer(
      stateRoot: stateRoot,
      producerRoot: p.join(stateRoot, 'producer'),
      permissionHardener: const CockpitPosixPermissionHardener(),
      directorySyncer: const _NoopDirectorySyncer(),
    );
    final sanitizer = CockpitWorkerResultSanitizer(
      workspaceRoot: workspaceRoot,
      registry: registry,
      artifactRetainer: artifactRetainer,
    );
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
      mockDeclarations: declarations,
      readNetworkService: CockpitReadNetworkService(
        registry: CockpitSessionRegistry(),
        // The fake app serves the mock routes only: its snapshot answers
        // with the scenario it was last given.
        readSnapshot: (baseUri, options) async => CockpitRemoteSnapshotResponse(
          snapshot: CockpitSnapshot(
            routeName: '/home',
            network: CockpitNetworkSnapshot(
              totalEntryCount: 0,
              failureCount: 0,
              entries: const <CockpitNetworkEntry>[],
              mock: app.mockState,
            ),
          ),
        ),
      ),
    );
    final binding = await registry.requireSession(sessionId);
    final now = DateTime.now().toUtc();
    return _Harness._(
      temporary,
      app,
      registry,
      declarations,
      CockpitWorkspaceApplicationAdapters(
        workspaceId: 'workspaceA',
        backend: _InteractiveBackend(operations, sanitizer),
        resourceResolver: registry,
      ).create(),
      CockpitWorkspaceOperationContext(
        workspaceId: 'workspaceA',
        workspaceRoot: workspaceRoot,
        requestId: 'request-mock-1',
        deadline: now.add(const Duration(minutes: 2)),
        idempotencyKey: 'idem-mock-1',
        requiredFeatures: const <String>[],
        cancellation: CockpitRpcCancellation.detached(),
      ),
      <CockpitWorkerResourceGrant>[
        CockpitWorkerResourceGrant(
          grantId: 'grant-mock-1',
          leaseId: 'lease-mock-1',
          workspaceId: 'workspaceA',
          holderId: 'holder-1',
          resourceKind: CockpitLeaseResourceKind.session,
          resourceId: binding.resourceId,
          expiresAt: now.add(const Duration(minutes: 5)),
        ),
      ],
      sessionId,
      targetId,
    );
  }

  /// Applies the one-rule scenario [name].
  Future<Map<String, Object?>> apply(String name, {bool persist = true}) =>
      run('mock.apply', <String, Object?>{
        'sessionId': sessionId,
        'scenario': name,
        'http': <Object?>[
          <String, Object?>{'id': 'cart', 'path': '/api/cart*'},
        ],
        'persist': persist,
      });

  Future<Map<String, Object?>> clear({bool persist = true}) => run(
    'mock.clear',
    <String, Object?>{'sessionId': sessionId, 'persist': persist},
  );

  Future<Map<String, Object?>> readNetwork() =>
      run('network.read', <String, Object?>{'sessionId': sessionId});

  /// The name of the scenario the next launch of the target starts with.
  Future<String?> declaredName() async {
    final target = await _registry.requireTarget(
      workspaceId: 'workspaceA',
      targetId: targetId,
    );
    return (await declarations.scenarioOf(
      cockpitMockDeclarationKey(target.registration),
    ))?.name;
  }

  /// The session a case run of this target would be given.
  Future<CockpitWorkerHealthySession> selectSession() =>
      _registry.selectHealthySession(
        targetId: targetId,
        requirements: CockpitTestTargetRequirements(
          platform: 'android',
          targetKind: 'flutterApp',
          plane: CockpitTestPlane.semantic,
        ),
      );

  /// Runs one operation the way the worker does: the adapter prepares it and
  /// the backend executes it.
  Future<Map<String, Object?>> run(
    String kind,
    Map<String, Object?> input, {
    List<CockpitWorkerResourceGrant>? grants,
  }) async {
    final prepared = await _adapters
        .singleWhere((adapter) => adapter.kind == kind)
        .prepare(_context, input);
    return prepared.execute(grants ?? _grants);
  }

  Future<void> dispose() async {
    await app.close();
    await _temporary.delete(recursive: true);
  }
}

/// The interactive slice of the retained worker backend.
final class _InteractiveBackend implements CockpitWorkerApplicationBackend {
  const _InteractiveBackend(this._operations, this._sanitizer);

  final CockpitWorkerInteractiveOperations _operations;
  final CockpitWorkerResultSanitizer _sanitizer;

  @override
  Future<Map<String, Object?>> execute({
    required String kind,
    required Map<String, Object?> input,
    required CockpitWorkspaceOperationContext context,
    required List<CockpitWorkerResourceGrant> grants,
  }) => _operations.execute(
    kind: kind,
    input: input,
    context: context,
    grants: grants,
    sanitizer: _sanitizer,
  );
}

final class _NoopDirectorySyncer implements CockpitDirectorySyncer {
  const _NoopDirectorySyncer();

  @override
  Future<void> sync(String directoryPath) async {}
}

/// Serves the health routes and the mock routes of one live app behind a
/// loopback port.
final class _FakeMockApp {
  _FakeMockApp._(this._server);

  final HttpServer _server;
  final List<String> requests = <String>[];
  final List<String> uris = <String>[];
  final List<Map<String, Object?>> applyBodies = <Map<String, Object?>>[];
  Map<String, Object?>? _scenario;
  int requestCount = 0;

  /// Answers every mock route with 501, like an app that cannot mock.
  bool unavailable = false;

  /// The mock state the app reports in its snapshot.
  CockpitMockState get mockState => CockpitMockState(
    scenario: _scenario?['scenario'] as String?,
    http: <CockpitMockRuleState>[
      for (final rule
          in _scenario?['http'] as List<Object?>? ?? const <Object?>[])
        CockpitMockRuleState(
          id: (rule as Map<Object?, Object?>)['id']! as String,
          hits: 0,
        ),
    ],
  );

  Uri get endpoint => Uri.parse('http://127.0.0.1:${_server.port}');

  static Future<_FakeMockApp> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final app = _FakeMockApp._(server);
    server.listen(app._handle);
    return app;
  }

  Future<void> close() => _server.close(force: true);

  Future<void> _handle(HttpRequest request) async {
    requestCount++;
    requests.add('${request.method} ${request.uri.path}');
    uris.add(request.uri.toString());
    request.response.headers.contentType = ContentType.json;
    if (request.uri.path == '/ping') {
      request.response.write(jsonEncode(const <String, Object?>{'ok': true}));
    } else if (request.uri.path == '/ready') {
      request.response.write(jsonEncode(const <String, Object?>{'ok': true}));
    } else if (request.uri.path == '/health') {
      request.response.write(
        jsonEncode(
          CockpitRemoteSessionStatus(
            sessionId: 'mock-app',
            platform: 'android',
            transportType: 'remoteHttp',
            currentRouteName: '/home',
            capabilities: CockpitCapabilities(
              platform: 'android',
              transportType: 'remoteHttp',
              supportsInAppControl: true,
              supportsFlutterViewCapture: true,
              supportsNativeScreenCapture: false,
              supportsHostAutomation: false,
              supportedCommands: const <CockpitCommandType>[],
              supportedLocatorStrategies: const <CockpitLocatorKind>[],
            ),
            recordingCapabilities: CockpitRecordingCapabilities(
              supportsNativeRecording: false,
            ),
            snapshot: CockpitSnapshot(routeName: '/home'),
            // What the session tells case runs about its mock routes.
            httpMock: !unavailable,
          ).toJson(),
        ),
      );
    } else if (unavailable) {
      request.response.statusCode = HttpStatus.notImplemented;
      request.response.write(
        jsonEncode(const <String, Object?>{
          'error': 'mockUnavailable',
          'message': 'This session cannot mock network traffic.',
        }),
      );
    } else if (request.uri.path == '/mock/apply') {
      final body = Map<String, Object?>.from(
        jsonDecode(await utf8.decoder.bind(request).join())
            as Map<Object?, Object?>,
      );
      applyBodies.add(body);
      _scenario = body;
      request.response.write(
        jsonEncode(<String, Object?>{
          'changed': true,
          'scenario': body['scenario'],
          'http': <Object?>[
            for (final rule
                in body['http'] as List<Object?>? ?? const <Object?>[])
              <String, Object?>{
                'id': (rule as Map<Object?, Object?>)['id'],
                'hits': 0,
              },
          ],
        }),
      );
    } else if (request.uri.path == '/mock/clear') {
      request.response.write(
        jsonEncode(<String, Object?>{
          'changed': _scenario != null,
          'http': <Object?>[],
        }),
      );
      _scenario = null;
    } else {
      request.response.statusCode = HttpStatus.notFound;
    }
    await request.response.close();
  }
}
