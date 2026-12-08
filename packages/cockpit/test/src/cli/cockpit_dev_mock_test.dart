import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/cli/cockpit_cli_output.dart';
import 'package:cockpit/src/cli/cockpit_cli_runtime.dart';
import 'package:cockpit/src/cli/cockpit_cli_session_handles.dart';
import 'package:cockpit/src/cli/cockpit_command_runner.dart';
import 'package:cockpit/src/cli/cockpit_dev_mock.dart';
import 'package:cockpit/src/cli/cockpit_dev_runtime.dart';
import 'package:cockpit/src/development/cockpit_checkout_identity.dart';
import 'package:cockpit/src/foundation/cockpit_locked_json_store.dart';
import 'package:cockpit/src/foundation/cockpit_permissions.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:lon/lon.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory temporaryDirectory;
  late String workingDirectory;
  late Directory projectDirectory;
  late CockpitCliSessionHandleStore store;
  late CockpitCliRuntime runtime;
  late CockpitCliSessionHandle session;
  late StringBuffer stdout;

  setUp(() async {
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'cockpit-dev-mock-',
    );
    // A session's project must sit inside its checkout, which is the
    // canonical working directory.
    workingDirectory = await temporaryDirectory.resolveSymbolicLinks();
    projectDirectory = await Directory(
      p.join(workingDirectory, 'app'),
    ).create();
    store = CockpitCliSessionHandleStore.file(
      path: p.join(workingDirectory, 'sessions.json'),
      permissionHardener: const _NoopPermissionHardener(),
      directorySyncer: const _NoopDirectorySyncer(),
    );
    stdout = StringBuffer();
    runtime = CockpitCliRuntime(
      workingDirectory: workingDirectory,
      stdoutSink: stdout,
      stderrSink: StringBuffer(),
      sessionHandleStoreProvider: () async => store,
      checkoutIdentityResolver: CockpitCheckoutIdentityResolver(
        processRunner: (_, _, {workingDirectory, environment}) async =>
            ProcessResult(1, 1, '', ''),
      ),
    );
    final checkout = await runtime.checkoutIdentity();
    session = await runtime.bindDevelopmentSession(
      checkout: checkout,
      projectPath: projectDirectory.path,
      workspaceId: 'workspace-1',
      sessionId: 'session-old',
      targetId: 'target-1',
      appId: 'app-old',
      entrypoint: 'lib/main.dart',
      platform: 'macos',
      deviceId: 'macos',
    );
    runtime.configureOutput(
      command: 'dev.mock',
      selection: const CockpitCliOutputSelection(),
    );
  });

  tearDown(() => temporaryDirectory.delete(recursive: true));

  test('dev mock validates its arguments before resolving a session', () async {
    Future<Map<Object?, Object?>> failure(List<String> arguments) async {
      final stderr = StringBuffer();
      final runner = CockpitCommandRunner(
        runtime: CockpitCliRuntime(
          workingDirectory: workingDirectory,
          stdoutSink: StringBuffer(),
          stderrSink: stderr,
          sessionHandleStoreProvider: () async => throw StateError(
            'Arguments must be validated before a session is looked up.',
          ),
        ),
      );

      final exitCode = await runner.run(<String>[
        'dev',
        'mock',
        ...arguments,
        '--format',
        'json',
      ]);

      expect(exitCode, cockpitDataExitCode);
      final error =
          (jsonDecode(stderr.toString())! as Map<String, Object?>)['error']!
              as Map<Object?, Object?>;
      expect(error['code'], 'invalidInput');
      return error;
    }

    expect(
      await failure(const <String>['apply']),
      containsPair('message', contains('only `clear`')),
    );
    expect(
      await failure(const <String>['clear', '--file', 'relay.yaml']),
      containsPair('message', contains('takes no scenario')),
    );
    expect(
      await failure(const <String>[
        '--file',
        'relay.yaml',
        '--input',
        '{scenario: relay}',
      ]),
      containsPair('message', contains('only one of --file and --input')),
    );
    expect(
      await failure(const <String>['relay', 'extra']),
      containsPair('message', contains('at most one argument')),
    );
    expect(
      await failure(const <String>['--transient']),
      containsPair('message', contains('changes nothing')),
    );
    expect(
      await failure(const <String>['--input', '- not an object']),
      containsPair('message', contains('must be an object')),
    );
    expect(
      await failure(const <String>['--input', '{scenario: "has space"}']),
      containsPair('message', contains('scenario name')),
    );

    final stderr = StringBuffer();
    final runner = CockpitCommandRunner(
      runtime: CockpitCliRuntime(
        workingDirectory: workingDirectory,
        stdoutSink: StringBuffer(),
        stderrSink: stderr,
        sessionHandleStoreProvider: () async => throw StateError(
          'Arguments must be validated before a session is looked up.',
        ),
      ),
    );
    expect(
      await runner.run(const <String>[
        'dev',
        'mock',
        '--file',
        'missing.yaml',
        '--format',
        'json',
      ]),
      cockpitNoInputExitCode,
    );
    final error =
        (jsonDecode(stderr.toString())! as Map<String, Object?>)['error']!
            as Map<Object?, Object?>;
    expect(error['code'], 'fileSystemError');
    // The cause reaches the envelope: the path the user typed, and why the
    // operating system refused it.
    expect(error['message'], startsWith('Mock scenario file is not readable:'));
    expect(error['info'], containsPair('path', 'missing.yaml'));
  });

  test('dev mock applies a scenario file to the session', () async {
    await File(p.join(workingDirectory, 'relay.yaml')).writeAsString('''
scenario: relay-degraded
http:
  - id: health
    path: /sync/health
    status: 503
    body: {status: degraded}
''');
    final calls = <(String, Map<String, Object?>)>[];
    final dev = CockpitDevRuntime(
      runtime,
      operationInvoker: (_, kind, input) async {
        calls.add((kind, input));
        if (kind == 'session.development.get') return _ready(kind);
        expect(kind, 'mock.apply');
        return _result(
          kind,
          output: const <String, Object?>{
            'changed': true,
            'scenario': 'relay-degraded',
            'http': <Object?>[
              <String, Object?>{'id': 'health', 'hits': 0},
            ],
          },
        );
      },
    );
    final service = CockpitDevMockService(runtime, dev);

    expect(
      await service.apply(
        service.scenario('relay.yaml', null),
        sessionReference: session.handleId,
      ),
      cockpitSuccessExitCode,
    );

    expect(calls.map((call) => call.$1), <String>[
      'session.development.get',
      'mock.apply',
    ]);
    expect(calls.last.$2, <String, Object?>{
      'sessionId': 'session-old',
      'scenario': 'relay-degraded',
      'http': <Object?>[
        <String, Object?>{
          'id': 'health',
          'path': '/sync/health',
          'status': 503,
          'body': <String, Object?>{'status': 'degraded'},
        },
      ],
    });
    final output = lon.decode(stdout.toString())! as Map<Object?, Object?>;
    expect(output, <String, Object?>{
      'scenario': 'relay-degraded',
      'http': <Object?>[
        <String, Object?>{'id': 'health', 'hits': 0},
      ],
      'changed': 'applied',
      'session': 1,
    });
  });

  test('dev mock applies a scenario passed inline', () async {
    Map<String, Object?>? applied;
    final dev = CockpitDevRuntime(
      runtime,
      operationInvoker: (_, kind, input) async {
        if (kind == 'session.development.get') return _ready(kind);
        applied = input;
        return _result(
          kind,
          output: const <String, Object?>{'changed': true, 'http': <Object?>[]},
        );
      },
    );

    final service = CockpitDevMockService(runtime, dev);

    expect(
      await service.apply(
        service.scenario(null, '{scenario: idle}'),
        sessionReference: session.handleId,
      ),
      cockpitSuccessExitCode,
    );

    expect(applied, <String, Object?>{
      'sessionId': 'session-old',
      'scenario': 'idle',
    });
  });

  test(
    'dev mock keeps a change for the next launch unless told not to',
    () async {
      final inputs = <Map<String, Object?>?>[];
      final dev = CockpitDevRuntime(
        runtime,
        operationInvoker: (_, kind, input) async {
          if (kind == 'session.development.get') return _ready(kind);
          inputs.add(input);
          return _result(
            kind,
            output: const <String, Object?>{
              'changed': true,
              'http': <Object?>[],
            },
          );
        },
      );
      final service = CockpitDevMockService(runtime, dev);
      final idle = service.scenario(null, '{scenario: idle}');

      await service.apply(idle, sessionReference: session.handleId);
      await service.clear(sessionReference: session.handleId);
      await service.apply(
        idle,
        sessionReference: session.handleId,
        persist: false,
      );
      await service.clear(sessionReference: session.handleId, persist: false);

      expect(inputs, <Object?>[
        <String, Object?>{'sessionId': 'session-old', 'scenario': 'idle'},
        <String, Object?>{'sessionId': 'session-old'},
        <String, Object?>{
          'sessionId': 'session-old',
          'scenario': 'idle',
          'persist': false,
        },
        <String, Object?>{'sessionId': 'session-old', 'persist': false},
      ]);
    },
  );

  test('dev mock names the scenario the next launch starts from while it is '
      'another', () async {
    final dev = CockpitDevRuntime(
      runtime,
      operationInvoker: (_, kind, _) async => _result(
        kind,
        output: const <String, Object?>{
          'available': true,
          'mock': <String, Object?>{
            'scenario': 'checkout-error',
            'http': <Object?>[],
          },
          'declaredMock': 'relay-degraded',
        },
      ),
    );

    expect(
      await CockpitDevMockService(
        runtime,
        dev,
      ).status(sessionReference: session.handleId),
      cockpitSuccessExitCode,
    );

    final output = lon.decode(stdout.toString())! as Map<Object?, Object?>;
    expect(output, <String, Object?>{
      'available': true,
      'scenario': 'checkout-error',
      'declaredMock': 'relay-degraded',
      'scenarios': <Object?>[],
      'session': 1,
    });
  });

  test(
    'dev mock clear claims a change only when a scenario was active',
    () async {
      for (final (active, changed) in const <(bool, Object?)>[
        (true, 'cleared'),
        (false, null),
      ]) {
        stdout.clear();
        final dev = CockpitDevRuntime(
          runtime,
          operationInvoker: (_, kind, _) async =>
              kind == 'session.development.get'
              ? _ready(kind)
              : _result(
                  kind,
                  output: <String, Object?>{
                    'changed': active,
                    'http': <Object?>[],
                  },
                ),
        );

        expect(
          await CockpitDevMockService(
            runtime,
            dev,
          ).clear(sessionReference: session.handleId),
          cockpitSuccessExitCode,
          reason: '$active',
        );

        final output = lon.decode(stdout.toString())! as Map<Object?, Object?>;
        if (changed == null) {
          expect(output, isNot(contains('changed')), reason: '$active');
        } else {
          expect(output['changed'], changed, reason: '$active');
        }
      }
    },
  );

  test(
    'dev mock reports the files on disk and points at one that applies',
    () async {
      final mocks = await Directory(
        p.join(projectDirectory.path, 'cockpit', 'mocks'),
      ).create(recursive: true);
      await File(
        p.join(mocks.path, 'relay.yaml'),
      ).writeAsString('scenario: relay-degraded\nhttp: []\n');
      await File(p.join(mocks.path, 'broken.yaml')).writeAsString('- a list\n');
      await File(
        p.join(mocks.path, 'notes.txt'),
      ).writeAsString('scenario: x\n');
      final dev = CockpitDevRuntime(
        runtime,
        operationInvoker: (_, kind, input) async {
          expect(kind, 'network.read');
          expect(input, <String, Object?>{
            'sessionId': 'session-old',
            'includeEntries': false,
          });
          return _result(
            kind,
            // An app that can mock reports an empty state, not none.
            output: const <String, Object?>{
              'available': true,
              'mock': <String, Object?>{'http': <Object?>[]},
            },
          );
        },
      );

      expect(
        await CockpitDevMockService(
          runtime,
          dev,
        ).status(sessionReference: session.handleId),
        cockpitSuccessExitCode,
      );

      final output = lon.decode(stdout.toString())! as Map<Object?, Object?>;
      expect(output, <String, Object?>{
        'available': true,
        'scenarios': <Object?>[
          // A file that cannot be applied is never the next step.
          <String, Object?>{
            'file': 'app/cockpit/mocks/broken.yaml',
            'error': contains('must be an object'),
          },
          <String, Object?>{
            'file': 'app/cockpit/mocks/relay.yaml',
            'name': 'relay-degraded',
          },
        ],
        'session': 1,
        'next':
            'cockpit dev mock --file '
            "${cockpitShellArgument('app/cockpit/mocks/relay.yaml')} "
            '--session ${session.handleId}',
      });
    },
  );

  test(
    'dev mock reports mocks/ when the project is itself the Cockpit shell',
    () async {
      final shell = await runtime.bindDevelopmentSession(
        checkout: await runtime.checkoutIdentity(),
        projectPath: projectDirectory.path,
        workspaceId: 'workspace-1',
        sessionId: 'session-shell',
        targetId: 'target-1',
        appId: 'app-shell',
        entrypoint: 'main.dart',
        platform: 'macos',
        deviceId: 'macos',
      );
      final mocks = await Directory(
        p.join(projectDirectory.path, 'mocks'),
      ).create();
      await File(
        p.join(mocks.path, 'relay.yaml'),
      ).writeAsString('scenario: relay-degraded\n');
      final dev = CockpitDevRuntime(
        runtime,
        operationInvoker: (_, kind, _) async => _result(
          kind,
          output: const <String, Object?>{
            'available': true,
            'mock': <String, Object?>{'http': <Object?>[]},
          },
        ),
      );

      expect(
        await CockpitDevMockService(
          runtime,
          dev,
        ).status(sessionReference: shell.handleId),
        cockpitSuccessExitCode,
      );

      final output = lon.decode(stdout.toString())! as Map<Object?, Object?>;
      expect(output['scenarios'], <Object?>[
        <String, Object?>{
          'file': 'app/mocks/relay.yaml',
          'name': 'relay-degraded',
        },
      ]);
    },
  );

  test('dev mock has no next step while a scenario is in effect', () async {
    final dev = CockpitDevRuntime(
      runtime,
      operationInvoker: (_, kind, _) async => _result(
        kind,
        output: const <String, Object?>{
          'available': true,
          'mock': <String, Object?>{
            'scenario': 'relay-degraded',
            'http': <Object?>[
              <String, Object?>{'id': 'health', 'hits': 3},
            ],
          },
        },
      ),
    );

    expect(
      await CockpitDevMockService(
        runtime,
        dev,
      ).status(sessionReference: session.handleId),
      cockpitSuccessExitCode,
    );

    final output = lon.decode(stdout.toString())! as Map<Object?, Object?>;
    expect(output, <String, Object?>{
      'available': true,
      'scenario': 'relay-degraded',
      'http': <Object?>[
        <String, Object?>{'id': 'health', 'hits': 3},
      ],
      'scenarios': <Object?>[],
      'session': 1,
    });
  });

  test('dev mock reports an app that cannot mock', () async {
    final dev = CockpitDevRuntime(
      runtime,
      operationInvoker: (_, kind, _) async =>
          _result(kind, output: const <String, Object?>{'available': true}),
    );

    expect(
      await CockpitDevMockService(
        runtime,
        dev,
      ).status(sessionReference: session.handleId),
      cockpitSuccessExitCode,
    );

    final output = lon.decode(stdout.toString())! as Map<Object?, Object?>;
    expect(output, <String, Object?>{
      'available': false,
      'scenarios': <Object?>[],
      'session': 1,
    });
  });

  test('dev mock keeps the operation failure and its exit code', () async {
    final now = DateTime.utc(2026, 12, 8);
    final dev = CockpitDevRuntime(
      runtime,
      operationInvoker: (_, kind, _) async => kind == 'session.development.get'
          ? _ready(kind)
          : CockpitOperationResult(
              operationId: 'operation-mock-clear',
              kind: kind,
              workspaceId: 'workspace-1',
              lifecycle: CockpitOperationLifecycle.completed,
              outcome: CockpitOperationOutcome.failed,
              submittedAt: now,
              startedAt: now,
              finishedAt: now,
              failure: CockpitFailure(
                primary: CockpitApiError(
                  code: 'mockUnavailable',
                  category: CockpitErrorCategory.application,
                  message: 'This session cannot mock network traffic.',
                  retryable: false,
                  responsibleLayer: CockpitResponsibleLayer.application,
                ),
              ),
            ),
    );

    expect(
      await CockpitDevMockService(
        runtime,
        dev,
      ).clear(sessionReference: session.handleId),
      cockpitDataExitCode,
    );

    final output = lon.decode(stdout.toString())! as Map<Object?, Object?>;
    final error = output['error']! as Map<Object?, Object?>;
    expect(error['primary'], containsPair('code', 'mockUnavailable'));
    expect(output['next'], 'cockpit dev mock --session ${session.handleId}');
    expect(output, isNot(contains('changed')));
  });
}

CockpitOperationResult _ready(String kind) => _result(
  kind,
  output: const <String, Object?>{
    'sessionId': 'session-old',
    'targetId': 'target-1',
    'appId': 'app-old',
    'status': <String, Object?>{
      'state': 'ready',
      'appReachable': true,
      'remoteSessionReachable': true,
    },
  },
);

CockpitOperationResult _result(
  String kind, {
  required Map<String, Object?> output,
}) {
  final now = DateTime.utc(2026, 12, 8);
  return CockpitOperationResult(
    operationId: 'operation-${kind.replaceAll('.', '-')}',
    kind: kind,
    workspaceId: 'workspace-1',
    lifecycle: CockpitOperationLifecycle.completed,
    outcome: CockpitOperationOutcome.succeeded,
    submittedAt: now,
    startedAt: now,
    finishedAt: now,
    output: output,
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
