import 'dart:io';

import 'package:cockpit/cockpit.dart';
import 'package:cockpit/src/worker/cockpit_case_run_adapter.dart';
import 'package:cockpit/src/worker/cockpit_case_scenario_files.dart';
import 'package:cockpit/src/worker/cockpit_json_rpc_peer.dart';
import 'package:cockpit/src/worker/cockpit_workspace_operation_registry.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Where a `mock` step's scenario file is read: when the run is bound, which
/// is before it reserves anything or asks for a session.
void main() {
  late Directory temporary;
  late _RecordingSessionProvider sessions;

  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('cockpit-case-mock-');
    sessions = _RecordingSessionProvider();
  });
  tearDown(() => temporary.delete(recursive: true));

  Future<Object?> prepare(String mock) async {
    final workspaceRoot = await temporary.resolveSymbolicLinks();
    final stateRoot = p.join(workspaceRoot, 'state');
    await Directory(stateRoot).create();
    final compiled = const CockpitTestDocumentCompiler().compile('''
schemaVersion: cockpit.test/v2
kind: case
id: mockBindingCase
target: {platform: android, targetKind: flutterApp, plane: semantic}
steps:
  - stepId: degradeRelay
    mock: $mock
''').requireCase();
    final submission = CockpitRunSubmission(
      workspaceId: 'workspaceA',
      source: CockpitInlineCaseSource(
        testCase: compiled.testCase,
        sourceSha256: compiled.sourceSha256,
      ),
      idempotencyKey: CockpitIdempotencyKey('idem-mock-1'),
    );
    final factory = CockpitCaseRunAdapterFactory(
      workspaceId: 'workspaceA',
      projectId: 'projectA',
      engineVersion: '1.0.0',
      runStateRoot: stateRoot,
      caseIndex: _NoCaseIndex(),
      sessions: sessions,
      secretResolver: _UnusedSecretResolver(),
      safetyPolicy: CockpitConfiguredSafetyPolicy(
        environments: const <CockpitTestTargetEnvironment>[
          CockpitTestTargetEnvironment.test,
        ],
      ),
      scenarioFileReader: cockpitWorkspaceScenarioFileReader(workspaceRoot),
    );
    final now = DateTime.now().toUtc();
    final context = CockpitWorkspaceOperationContext(
      workspaceId: 'workspaceA',
      workspaceRoot: workspaceRoot,
      requestId: 'run-mock-1',
      deadline: now.add(const Duration(minutes: 2)),
      idempotencyKey: 'idem-mock-1',
      requiredFeatures: const <String>[],
      cancellation: CockpitRpcCancellation.detached(),
    );
    return factory.runAdapter().prepare(context, submission.toJson());
  }

  test(
    'a scenario file that cannot be used fails the run before a session is picked',
    () async {
      await expectLater(
        prepare('{file: cockpit/mocks/missing.yaml}'),
        throwsA(
          isA<CockpitApplicationServiceException>()
              .having((error) => error.code, 'code', 'bindingFailed')
              .having(
                (error) => error.message,
                'message',
                'Mock scenario file cockpit/mocks/missing.yaml is not readable.',
              ),
        ),
      );
      expect(sessions.selections, 0);
    },
  );

  test('a usable scenario file lets the run go on to pick a session', () async {
    File(
      p.join(temporary.path, 'cockpit', 'mocks', 'relay.yaml'),
    ).createSync(recursive: true);
    File(
      p.join(temporary.path, 'cockpit', 'mocks', 'relay.yaml'),
    ).writeAsStringSync(
      'scenario: relay-degraded\n'
      'http:\n'
      '  - {id: health, path: /sync/health, status: 503}\n',
    );

    // The provider is the end of this test: the run got past binding.
    await expectLater(
      prepare('{file: cockpit/mocks/relay.yaml}'),
      throwsA(isA<_NoSession>()),
    );
    expect(sessions.selections, 1);
  });
}

final class _NoSession implements Exception {
  const _NoSession();
}

final class _RecordingSessionProvider implements CockpitWorkerSessionProvider {
  int selections = 0;

  @override
  Future<CockpitWorkerHealthySession> selectHealthySession({
    required String? targetId,
    required CockpitTestTargetRequirements requirements,
    String? preferredResourceId,
  }) async {
    selections += 1;
    throw const _NoSession();
  }
}

final class _NoCaseIndex implements CockpitWorkerCaseIndex {
  @override
  Future<CockpitCompiledTestCase> resolve(
    CockpitIndexedCaseReference reference,
  ) => throw UnsupportedError('This run submits its case inline.');
}

final class _UnusedSecretResolver implements CockpitTestSecretResolver {
  @override
  Future<String> resolve(String reference) =>
      throw UnsupportedError('This run declares no secret.');
}
