import 'dart:io';

import 'package:cockpit/src/foundation/cockpit_locked_json_store.dart';
import 'package:cockpit/src/foundation/cockpit_permissions.dart';
import 'package:cockpit/src/operations/cockpit_operation_contract.dart';
import 'package:cockpit/src/supervisor/cockpit_supervisor_operation_catalog.dart';
import 'package:cockpit/src/supervisor/cockpit_supervisor_operation_schema.dart';
import 'package:cockpit/src/test/cockpit_test_safety_policy.dart';
import 'package:cockpit/src/test/cockpit_test_secret_resolver.dart';
import 'package:cockpit/src/worker/cockpit_case_run_adapter.dart';
import 'package:cockpit/src/worker/cockpit_json_rpc_peer.dart';
import 'package:cockpit/src/worker/cockpit_suite_run_adapter.dart';
import 'package:cockpit/src/worker/cockpit_worker_document_index.dart';
import 'package:cockpit/src/worker/cockpit_worker_logger.dart';
import 'package:cockpit/src/worker/cockpit_worker_operation_journal.dart';
import 'package:cockpit/src/worker/cockpit_worker_resource_grant.dart';
import 'package:cockpit/src/worker/cockpit_worker_run_event_store.dart';
import 'package:cockpit/src/worker/cockpit_worker_runtime_registry.dart';
import 'package:cockpit/src/worker/cockpit_worker_suite_run_store.dart';
import 'package:cockpit/src/worker/cockpit_worker_target_registration_dispatcher.dart';
import 'package:cockpit/src/worker/cockpit_workspace_application_adapters.dart';
import 'package:cockpit/src/worker/cockpit_workspace_operation_registry.dart';
import 'package:cockpit/src/worker/cockpit_workspace_tooling_adapters.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart'
    hide CockpitOperationContract;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test(
    'workspace and supervisor handlers form a strict 1-to-1 bijection with the live operation catalog',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'cockpit-operation-bijection-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final workspaceRoot = await temp.resolveSymbolicLinks();
      final stateRoot = p.join(workspaceRoot, 'state');

      final adapters = _realWorkspaceAdapters(
        workspaceRoot: workspaceRoot,
        stateRoot: stateRoot,
      );
      final workspaceRegistry = CockpitOperationRegistry(
        contracts:
            CockpitSupervisorOperationCatalog.registry.workspaceContracts,
        bindings: <CockpitOperationBinding>[
          for (final adapter in adapters)
            CockpitOperationBinding(
              contract: CockpitSupervisorOperationCatalog.require(
                adapter.kind,
              ).contract,
              execute: (input) async => input,
            ),
        ],
      );
      expect(() => workspaceRegistry.validateBindings(), returnsNormally);
      expect(
        adapters.map((adapter) => adapter.kind).toSet(),
        hasLength(adapters.length),
      );
      for (final adapter in adapters) {
        final contract = CockpitSupervisorOperationCatalog.require(
          adapter.kind,
        ).contract;
        expect(
          adapter.mutationClass,
          contract.mutationClass.protocolMutationClass,
          reason: adapter.kind,
        );
      }

      final supervisorSwitchKinds = _supervisorDispatchKinds();
      final supervisorRegistry = CockpitOperationRegistry(
        contracts:
            CockpitSupervisorOperationCatalog.registry.supervisorContracts,
      );
      expect(
        () => supervisorRegistry.validateBijection(supervisorSwitchKinds),
        returnsNormally,
      );

      final document = CockpitSupervisorOperationSchema.document();
      final definitions = Map<String, Object?>.from(
        document[r'$defs']! as Map<Object?, Object?>,
      );
      final expectedSchemaKeys = <String>{
        for (final contract
            in CockpitSupervisorOperationCatalog.registry.allContracts) ...<
          String
        >['${contract.kind}.request', '${contract.kind}.response'],
      };
      expect(definitions.keys.toSet(), expectedSchemaKeys);
    },
  );

  test(
    'operation registry rejects missing, orphan, duplicate, and mismatched bindings',
    () {
      const alpha = CockpitOperationContract(
        kind: 'alpha.read',
        title: 'Alpha',
        description: 'Alpha read operation.',
        scope: CockpitOperationScope.workspace,
        mutationClass: CockpitOperationMutationClass.read,
      );
      const beta = CockpitOperationContract(
        kind: 'beta.read',
        title: 'Beta',
        description: 'Beta read operation.',
        scope: CockpitOperationScope.workspace,
        mutationClass: CockpitOperationMutationClass.read,
      );
      final registry = CockpitOperationRegistry(
        contracts: const <CockpitOperationContract>[alpha, beta],
      );

      expect(
        () => registry.validateBijection(const <String>['alpha.read']),
        throwsStateError,
      );
      expect(
        () => registry.validateBijection(const <String>[
          'alpha.read',
          'beta.read',
          'gamma.orphan',
        ]),
        throwsStateError,
      );
      expect(
        () => registry.validateBijection(const <String>[
          'alpha.read',
          'beta.read',
          'alpha.read',
        ]),
        throwsStateError,
      );
      expect(
        () => CockpitOperationRegistry(
          contracts: const <CockpitOperationContract>[alpha],
          bindings: <CockpitOperationBinding>[
            CockpitOperationBinding(
              contract: beta,
              execute: (_) async => const <String, Object?>{},
            ),
          ],
        ),
        throwsStateError,
      );
      expect(
        () => CockpitOperationRegistry(
          contracts: const <CockpitOperationContract>[alpha],
          bindings: <CockpitOperationBinding>[
            CockpitOperationBinding(
              contract: const CockpitOperationContract(
                kind: 'alpha.read',
                title: 'Alpha',
                description: 'Copy.',
                scope: CockpitOperationScope.workspace,
                mutationClass: CockpitOperationMutationClass.read,
              ),
              execute: (_) async => const <String, Object?>{},
            ),
          ],
        ),
        throwsStateError,
      );
    },
  );

  test(
    'worker operation registry forbids every supervisor and root scoped operation',
    () {
      final nonWorkspaceContracts =
          CockpitSupervisorOperationCatalog.registry.supervisorContracts;
      expect(
        nonWorkspaceContracts.map((contract) => contract.kind),
        containsAll(const <String>['lease.list', 'lease.recover']),
      );
      for (final contract in nonWorkspaceContracts) {
        expect(
          () => CockpitWorkspaceOperationRegistry(
            workspaceId: 'workspace-a',
            workspaceRoot: '/tmp/workspace-a',
            adapters: <CockpitWorkspaceOperationAdapter>[
              CockpitWorkspaceOperationAdapter(
                kind: contract.kind,
                mutationClass: contract.mutationClass.protocolMutationClass,
                resourceKinds: const <String>['workspace.test'],
                prepare: (_, _) => CockpitPreparedWorkspaceOperation(
                  resources: const <CockpitWorkerResourceRequest>[],
                  execute: (_) async => const <String, Object?>{},
                ),
              ),
            ],
            resourceAuthority: _FakeResourceAuthority(),
            operationJournal: CockpitInMemoryWorkerOperationJournal(),
            terminateUnsafeWorker: () async {},
          ),
          throwsFormatException,
          reason: contract.kind,
        );
      }
    },
  );

  group('secretCheckScope enforcement', () {
    CockpitWorkspaceOperationRegistry registryFor(
      List<CockpitWorkspaceOperationAdapter> adapters,
    ) => CockpitWorkspaceOperationRegistry(
      workspaceId: 'workspace-a',
      workspaceRoot: '/tmp/workspace-a',
      adapters: adapters,
      resourceAuthority: _FakeResourceAuthority(),
      operationJournal: CockpitInMemoryWorkerOperationJournal(),
      terminateUnsafeWorker: () async {},
      redactor: CockpitWorkerLogRedactor(),
    );

    CockpitWorkspaceOperationAdapter worldApplyAdapter({
      Map<String, Object?> output = const <String, Object?>{'applied': true},
    }) => CockpitWorkspaceOperationAdapter(
      kind: 'world.apply',
      mutationClass: CockpitMutationClass.mutating,
      resourceKinds: const <String>['workspace.sessions'],
      prepare: (context, _) => CockpitPreparedWorkspaceOperation(
        resources: <CockpitWorkerResourceRequest>[
          CockpitWorkerResourceRequest(
            resourceKind: CockpitLeaseResourceKind.session,
            resourceId: 'session-1',
            ttl: const Duration(seconds: 30),
          ),
        ],
        execute: (_) async => output,
      ),
    );

    CockpitWorkspaceOperationAdapter uiInspectAdapter() =>
        CockpitWorkspaceOperationAdapter(
          kind: 'ui.inspect',
          mutationClass: CockpitMutationClass.readOnly,
          resourceKinds: const <String>['workspace.ui'],
          prepare: (_, _) => CockpitPreparedWorkspaceOperation(
            resources: const <CockpitWorkerResourceRequest>[],
            execute: (_) async => const <String, Object?>{'ok': true},
          ),
        );

    CockpitOperationInvocation invocation({
      required String kind,
      required Map<String, Object?> input,
      bool mutating = false,
      String idempotencyKey = 'idem-1',
    }) => CockpitOperationInvocation(
      kind: kind,
      workspaceId: 'workspace-a',
      idempotencyKey: mutating ? CockpitIdempotencyKey(idempotencyKey) : null,
      deadline: DateTime.now().toUtc().add(const Duration(seconds: 30)),
      input: input,
    );

    test(
      'allows synthetic secret-like keys inside world.apply payload subtrees',
      () async {
        final registry = registryFor(<CockpitWorkspaceOperationAdapter>[
          worldApplyAdapter(),
        ]);
        final result = await registry.execute(
          invocation(
            kind: 'world.apply',
            mutating: true,
            input: <String, Object?>{
              'sessionId': 'session-1',
              'world': 'auth-stub',
              'http': <Object?>[
                <String, Object?>{
                  'id': 'login',
                  'path': '/auth/login',
                  'status': 200,
                  'headers': <String, Object?>{'authorization': 'Bearer stub'},
                  'json': <String, Object?>{
                    'token': 'fake-jwt',
                    'password': 'test',
                  },
                },
              ],
            },
          ),
          requestId: 'req-1',
          cancellation: CockpitRpcCancellation.detached(),
        );

        expect(result.outcome, CockpitOperationOutcome.succeeded);
        expect(result.output, const <String, Object?>{'applied': true});
      },
    );

    test(
      'rejects control-plane plaintext secrets on world.apply including top-level headers/body',
      () async {
        final registry = registryFor(<CockpitWorkspaceOperationAdapter>[
          worldApplyAdapter(),
        ]);
        final cases = <Map<String, Object?>>[
          const <String, Object?>{'token': 'real-token'},
          const <String, Object?>{'password': 'real-password'},
          const <String, Object?>{'authorization': 'Bearer real'},
          const <String, Object?>{
            'headers': <String, Object?>{'authorization': 'Bearer stub'},
          },
          const <String, Object?>{
            'body': <String, Object?>{'token': 'fake-jwt'},
          },
        ];
        for (var index = 0; index < cases.length; index += 1) {
          final extra = cases[index];
          final result = await registry.execute(
            invocation(
              kind: 'world.apply',
              mutating: true,
              idempotencyKey: 'idem-$index',
              input: <String, Object?>{
                'sessionId': 'session-1',
                'world': 'auth-stub',
                ...extra,
              },
            ),
            requestId: 'req-${extra.keys.first}',
            cancellation: CockpitRpcCancellation.detached(),
          );

          expect(result.outcome, CockpitOperationOutcome.failed);
          expect(
            result.failure?.primary.code,
            'plaintextSecretRejected',
            reason: 'extra=$extra',
          );
        }
      },
    );

    test(
      'keeps strict secret rejection for operations without syntheticPayload policy',
      () async {
        final registry = registryFor(<CockpitWorkspaceOperationAdapter>[
          uiInspectAdapter(),
        ]);
        final result = await registry.execute(
          invocation(
            kind: 'ui.inspect',
            input: <String, Object?>{
              'sessionId': 'session-1',
              'http': <Object?>[
                <String, Object?>{
                  'body': <String, Object?>{'token': 'fake-jwt'},
                },
              ],
            },
          ),
          requestId: 'req-strict',
          cancellation: CockpitRpcCancellation.detached(),
        );

        expect(result.outcome, CockpitOperationOutcome.failed);
        expect(result.failure?.primary.code, 'plaintextSecretRejected');
      },
    );
  });
}

List<CockpitWorkspaceOperationAdapter> _realWorkspaceAdapters({
  required String workspaceRoot,
  required String stateRoot,
}) {
  const workspaceId = 'workspace-a';
  const permissionHardener = CockpitPosixPermissionHardener();
  const directorySyncer = _NoopDirectorySyncer();
  final redactor = CockpitWorkerLogRedactor();
  final documents = CockpitWorkerDocumentIndex(
    workspaceId: workspaceId,
    workspaceRoot: workspaceRoot,
    stateRoot: stateRoot,
    permissionHardener: permissionHardener,
    directorySyncer: directorySyncer,
  );
  final journal = CockpitInMemoryWorkerOperationJournal();
  final eventStore = CockpitWorkerRunEventStore(
    projectId: 'project-a',
    workspaceId: workspaceId,
    stateRoot: stateRoot,
    permissionHardener: permissionHardener,
    directorySyncer: directorySyncer,
    redactor: redactor.redact,
  );
  final caseAdapters = CockpitCaseRunAdapterFactory(
    workspaceId: workspaceId,
    projectId: 'project-a',
    engineVersion: '5.0.0',
    runStateRoot: stateRoot,
    caseIndex: documents,
    sessions: _FakeSessionProvider(),
    secretResolver: _FakeSecretResolver(),
    safetyPolicy: const CockpitDenySensitiveSafetyPolicy(),
    redactor: redactor,
    eventStore: eventStore,
  );
  final suiteAdapters = CockpitSuiteRunAdapterFactory(
    workspaceId: workspaceId,
    projectId: 'project-a',
    engineVersion: '5.0.0',
    runStateRoot: stateRoot,
    documents: documents,
    sessions: _FakeSessionProvider(),
    resourceAuthority: _FakeResourceAuthority(),
    secretResolver: _FakeSecretResolver(),
    safetyPolicy: const CockpitDenySensitiveSafetyPolicy(),
    redactor: redactor,
    logger: CockpitWorkerLogger(redactor: redactor),
    eventStore: eventStore,
    runStore: CockpitWorkerSuiteRunStore(
      workspaceId: workspaceId,
      path: p.join(stateRoot, 'suite_runs', 'runs.json'),
      permissionHardener: permissionHardener,
      directorySyncer: directorySyncer,
    ),
  );
  final targetRegistration = CockpitWorkerTargetRegistrationDispatcher(
    workspaceId: workspaceId,
    workspaceRoot: workspaceRoot,
    registrar: _FakeTargetRegistrar(),
    documents: documents,
    operationJournal: journal,
    terminateUnsafeWorker: () async {},
  );
  return <CockpitWorkspaceOperationAdapter>[
    documents.operationAdapter(),
    documents.listOperationAdapter(),
    targetRegistration.workspaceAdapter(),
    ...CockpitWorkspaceToolingAdapters(
      workspaceId: workspaceId,
      workspaceRoot: workspaceRoot,
      documents: documents,
    ).create(),
    ...CockpitWorkspaceApplicationAdapters(
      workspaceId: workspaceId,
      backend: _FakeApplicationBackend(),
      resourceResolver: _FakeResourceResolver(),
    ).create(),
    caseAdapters.validationAdapter(),
    caseAdapters.runAdapter(),
    suiteAdapters.runAdapter(),
  ];
}

Set<String> _supervisorDispatchKinds() {
  final source = File(
    'lib/src/supervisor/cockpit_supervisor_runtime.dart',
  ).readAsStringSync();
  final match = RegExp(
    r'switch \(normalizedInvocation\.kind\)\s*\{([\s\S]*?)_ =>',
  ).firstMatch(source);
  expect(match, isNotNull);
  return RegExp(
    r"'([a-z]+\.[a-zA-Z.]+)'\s*=>",
  ).allMatches(match!.group(1)!).map((m) => m.group(1)!).toSet();
}

final class _NoopDirectorySyncer implements CockpitDirectorySyncer {
  const _NoopDirectorySyncer();

  @override
  Future<void> sync(String directoryPath) async {}
}

final class _FakeResourceAuthority
    implements CockpitWorkerResourceAuthorityClient {
  @override
  Future<CockpitWorkerResourceGrant> acquire(
    CockpitWorkerResourceRequest request, {
    required String workspaceId,
    required String holderId,
    required String idempotencyKey,
    required DateTime deadline,
  }) async => CockpitWorkerResourceGrant(
    grantId: 'grant-$idempotencyKey',
    leaseId: 'lease-$idempotencyKey',
    workspaceId: workspaceId,
    holderId: holderId,
    resourceKind: request.resourceKind,
    resourceId: request.resourceId,
    expiresAt: DateTime.now().toUtc().add(const Duration(minutes: 1)),
  );

  @override
  Future<void> heartbeat(CockpitWorkerResourceGrant grant) async {}

  @override
  Future<void> release(
    CockpitWorkerResourceGrant grant, {
    required bool cancel,
  }) async {}
}

final class _FakeSessionProvider implements CockpitWorkerSessionProvider {
  @override
  Future<CockpitWorkerHealthySession> selectHealthySession({
    required String? targetId,
    required CockpitTestTargetRequirements requirements,
    String? preferredResourceId,
  }) => throw UnimplementedError();
}

final class _FakeSecretResolver implements CockpitTestSecretResolver {
  @override
  Future<String> resolve(String reference) => throw UnimplementedError();
}

final class _FakeTargetRegistrar implements CockpitWorkerTargetRegistrar {
  @override
  Future<String> registerTarget(CockpitWorkerTargetRegistration registration) =>
      throw UnimplementedError();
}

final class _FakeApplicationBackend implements CockpitWorkerApplicationBackend {
  @override
  Future<Map<String, Object?>> execute({
    required String kind,
    required Map<String, Object?> input,
    required CockpitWorkspaceOperationContext context,
    required List<CockpitWorkerResourceGrant> grants,
  }) => throw UnimplementedError();
}

final class _FakeResourceResolver
    implements CockpitWorkerApplicationResourceResolver {
  @override
  Future<CockpitWorkerApplicationResourcePlan> resolveApplicationResourcePlan({
    required String kind,
    required Map<String, Object?> input,
  }) => throw UnimplementedError();
}
