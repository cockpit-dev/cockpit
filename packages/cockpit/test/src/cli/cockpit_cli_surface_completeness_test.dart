import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:cockpit/src/cli/cockpit_cli_runtime.dart';
import 'package:cockpit/src/cli/cockpit_command_runner.dart';
import 'package:cockpit/src/foundation/cockpit_home.dart';
import 'package:cockpit/src/foundation/cockpit_locked_json_store.dart';
import 'package:cockpit/src/foundation/cockpit_permissions.dart';
import 'package:cockpit/src/foundation/cockpit_version.dart';
import 'package:cockpit/src/mcp/core/cockpit_mcp_feature_configuration.dart';
import 'package:cockpit/src/supervisor/cockpit_daemon_client.dart';
import 'package:cockpit/src/supervisor/cockpit_daemon_discovery.dart';
import 'package:cockpit/src/supervisor/cockpit_supervisor_api_client.dart';
import 'package:cockpit/src/supervisor/cockpit_supervisor_authorization.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:crypto/crypto.dart';
import 'package:lon/lon.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const String _instanceId = 'surface-test-daemon';
const String _bearerToken = 'surface-test-wire-token-0123456789abcdef';
final DateTime _fixedTime = DateTime.utc(2027, 1, 1, 0, 0, 0);

const Set<String> _expectedTopLevelCommands = <String>{
  'update',
  'daemon',
  'dev',
  'perf',
  'record',
  'explain',
  'op',
  'session',
  'skill',
  'server',
  'root',
  'workspace',
  'target',
  'case',
  'suite',
  'run',
  'artifact',
  'init',
  'doctor',
  'verify',
  'report',
  'serve-mcp',
};

const Set<String> _expectedDevSubcommands = <String>{
  'start',
  'use',
  'status',
  'inspect',
  'tree',
  'tap',
  'hover',
  'wheel',
  'hold',
  'double',
  'drag',
  'fling',
  'swipe',
  'pinch',
  'rotate',
  'pan',
  'multi',
  'inc',
  'dec',
  'type',
  'focus',
  'clear',
  'copy',
  'paste',
  'select',
  'press',
  'back',
  'dismiss',
  'recover',
  'open',
  'scroll',
  'wait',
  'assert',
  'watch',
  'viewport',
  'screenshot',
  'network',
  'world',
  'reload',
  'restart',
  'stop',
  'describe-app',
  'inspect-style',
  'routes',
  'goto',
  'actions',
  'app-action',
  'diagnose',
};

const Map<String, Set<String>> _expectedGroupSubcommands =
    <String, Set<String>>{
      'daemon': <String>{
        'policy',
        'start',
        'status',
        'stop',
        'restart',
        'logs',
        'doctor',
      },
      'daemon policy': <String>{'show', 'validate', 'apply'},
      'session': <String>{'list', 'show', 'bind', 'remove'},
      'record': <String>{
        'start',
        'pause',
        'resume',
        'stop',
        'status',
        'steps',
        'export',
      },
      'report': <String>{'merge'},
      'perf': <String>{'compare', 'merge'},
      'op': <String>{'list', 'run'},
      'root': <String>{'list', 'add', 'remove'},
      'workspace': <String>{
        'list',
        'documents',
        'register',
        'rebind',
        'unregister',
      },
      'target': <String>{
        'discover',
        'list',
        'get',
        'register',
        'launch',
        'inspect',
      },
      'case': <String>{'list', 'validate', 'run'},
      'suite': <String>{'list', 'validate', 'run', 'report'},
      'run': <String>{'list', 'get', 'cancel', 'events'},
      'artifact': <String>{'list', 'read'},
    };

void main() {
  group('CLI command inventory and help contract', () {
    test(
      'registers the exact 22 top-level commands, 48 dev subcommands, and all group subcommands',
      () {
        final runner = CockpitCommandRunner(
          runtime: CockpitCliRuntime(
            stdoutSink: StringBuffer(),
            stderrSink: StringBuffer(),
          ),
        );

        final topLevel = runner.commands.keys
            .where((name) => name != 'help')
            .toSet();
        expect(runner.commands.containsKey('help'), isTrue);
        expect(topLevel, _expectedTopLevelCommands);
        expect(topLevel, hasLength(22));

        final devSubcommands = runner.commands['dev']!.subcommands.keys.toSet();
        expect(devSubcommands, _expectedDevSubcommands);
        expect(devSubcommands, hasLength(48));

        final expectedGroupsWithDev = <String>{
          ..._expectedGroupSubcommands.keys,
          'dev',
        };
        final visitedGroups = <String>{};

        void verifyTree(String path, Command<int> command) {
          if (command.subcommands.isEmpty) return;
          visitedGroups.add(path);
          final expected = path == 'dev'
              ? _expectedDevSubcommands
              : _expectedGroupSubcommands[path];
          expect(
            command.subcommands.keys.toSet(),
            expected,
            reason: 'Unexpected subcommands for "$path".',
          );
          for (final entry in command.subcommands.entries) {
            verifyTree('$path ${entry.key}', entry.value);
          }
        }

        for (final entry in runner.commands.entries) {
          if (entry.key == 'help') continue;
          verifyTree(entry.key, entry.value);
        }
        expect(visitedGroups, expectedGroupsWithDev);
      },
    );

    test(
      'every command and leaf subcommand exposes a non-empty description and formats --help cleanly',
      () async {
        final runner = CockpitCommandRunner(
          runtime: CockpitCliRuntime(
            stdoutSink: StringBuffer(),
            stderrSink: StringBuffer(),
            clientProvider: () async =>
                throw StateError('--help must not connect to the Supervisor.'),
          ),
        );

        final commandPaths = <List<String>>[];
        void collect(List<String> path, Command<int> command) {
          expect(
            command.description.trim(),
            isNotEmpty,
            reason: 'Missing description for "${path.join(' ')}".',
          );
          expect(
            command.usage.trim(),
            isNotEmpty,
            reason: 'Empty usage for "${path.join(' ')}".',
          );
          commandPaths.add(path);
          for (final entry in command.subcommands.entries) {
            collect(<String>[...path, entry.key], entry.value);
          }
        }

        for (final entry in runner.commands.entries) {
          if (entry.key == 'help') continue;
          collect(<String>[entry.key], entry.value);
        }

        for (final path in commandPaths) {
          final printed = StringBuffer();
          final exitCode = await runZoned(
            () => runner.run(<String>[...path, '--help']),
            zoneSpecification: ZoneSpecification(
              print: (_, _, _, line) => printed.writeln(line),
            ),
          );
          expect(
            exitCode,
            cockpitSuccessExitCode,
            reason: '"cockpit ${path.join(' ')} --help" failed.',
          );
          expect(
            printed.toString().trim(),
            isNotEmpty,
            reason: '"cockpit ${path.join(' ')} --help" printed empty usage.',
          );
        }
      },
    );
  });

  group('server command', () {
    late _SurfaceHarness harness;

    setUp(() async {
      harness = await _SurfaceHarness.create(writeLiveDiscovery: true);
    });

    tearDown(() => harness.dispose());

    test('projects discovery metadata identically in JSON and LON', () async {
      final jsonRun = await harness.run(const <String>[
        'server',
        '--format',
        'json',
      ]);
      expect(jsonRun.exitCode, cockpitSuccessExitCode);
      expect(jsonRun.stderr, isEmpty);
      final jsonValue = jsonDecode(jsonRun.stdout) as Map<String, Object?>;
      expect(jsonValue['instanceId'], _instanceId);
      expect(jsonValue['engine'], cockpitVersion);
      expect(jsonValue['api'], <String, Object?>{'major': 2, 'minor': 0});

      final lonRun = await harness.run(const <String>['server']);
      expect(lonRun.exitCode, cockpitSuccessExitCode);
      expect(lonRun.stderr, isEmpty);
      expect(lon.decode(lonRun.stdout), jsonValue);

      final fullRun = await harness.run(const <String>[
        'server',
        '--format',
        'json',
        '--view',
        'full',
      ]);
      expect(fullRun.exitCode, cockpitSuccessExitCode);
      final fullValue = jsonDecode(fullRun.stdout) as Map<String, Object?>;
      expect(fullValue['schema'], 'cockpit.foundation/v2');
      expect(fullValue['features'], isA<List<Object?>>());
    });
  });

  group('root commands', () {
    late _SurfaceHarness harness;

    setUp(() async {
      harness = await _SurfaceHarness.create(writeLiveDiscovery: true);
    });

    tearDown(() => harness.dispose());

    test('lists, adds (canonicalizing symlinks), and removes roots', () async {
      final listJson = await harness.run(const <String>[
        'root',
        'list',
        '--format',
        'json',
      ]);
      expect(listJson.exitCode, cockpitSuccessExitCode);
      final listed = jsonDecode(listJson.stdout) as Map<String, Object?>;
      expect(listed['total'], 1);
      final first =
          (listed['items']! as List<Object?>).single! as Map<String, Object?>;
      expect(first['root'], 'root-existing');
      expect(first['state'], 'active');

      final listLon = await harness.run(const <String>['root', 'list']);
      expect(listLon.exitCode, cockpitSuccessExitCode);
      expect(lon.decode(listLon.stdout), listed);

      final realRootDir = await Directory(
        p.join(harness.workDir.path, 'project-root'),
      ).create();
      final canonicalRoot = await realRootDir.resolveSymbolicLinks();
      final linkPath = p.join(harness.workDir.path, 'project-root-link');
      await Link(linkPath).create(realRootDir.path);

      final addRun = await harness.run(<String>[
        'root',
        'add',
        '--path',
        linkPath,
        '--label',
        'primary',
        '--format',
        'json',
      ]);
      expect(addRun.exitCode, cockpitSuccessExitCode, reason: addRun.stderr);
      final added = jsonDecode(addRun.stdout) as Map<String, Object?>;
      expect(added['root'], 'root-added');
      expect(added['state'], 'active');
      expect(added['path'], canonicalRoot);
      expect(harness.stub.lastRootRegistration, <String, Object?>{
        'path': canonicalRoot,
        'label': 'primary',
      });

      final removeRun = await harness.run(const <String>[
        'root',
        'remove',
        '--root-id',
        'root-added',
        '--force',
        '--format',
        'json',
      ]);
      expect(
        removeRun.exitCode,
        cockpitSuccessExitCode,
        reason: removeRun.stderr,
      );
      final removed = jsonDecode(removeRun.stdout) as Map<String, Object?>;
      expect(removed['id'], 'root-added');
      expect(removed['tombstoneRetained'], isTrue);
      expect(removed['refs'], <String, Object?>{'workspaces': 0});
      expect(harness.stub.lastRootRemoval?['force'], isTrue);
      expect(harness.stub.lastRootRemoval?['drainTimeoutMs'], greaterThan(0));
    });

    test('validates mandatory root arguments', () async {
      final missingPath = await harness.run(const <String>[
        'root',
        'add',
        '--format',
        'json',
      ]);
      expect(missingPath.exitCode, cockpitDataExitCode);
      expect(_errorCode(missingPath.stderr), 'invalidArgument');
      expect(missingPath.stderr, contains('path'));

      final missingRootId = await harness.run(const <String>[
        'root',
        'remove',
        '--format',
        'json',
      ]);
      expect(missingRootId.exitCode, cockpitDataExitCode);
      expect(_errorCode(missingRootId.stderr), 'invalidArgument');
      expect(missingRootId.stderr, contains('root-id'));
    });
  });

  group('artifact commands', () {
    late _SurfaceHarness harness;

    setUp(() async {
      harness = await _SurfaceHarness.create(writeLiveDiscovery: true);
    });

    tearDown(() => harness.dispose());

    test('lists artifact metadata in JSON and LON', () async {
      final jsonRun = await harness.run(const <String>[
        'artifact',
        'list',
        '--run-id',
        'run-1',
        '--format',
        'json',
      ]);
      expect(jsonRun.exitCode, cockpitSuccessExitCode, reason: jsonRun.stderr);
      final decoded = jsonDecode(jsonRun.stdout) as Map<String, Object?>;
      final item =
          (decoded['items']! as List<Object?>).single! as Map<String, Object?>;
      expect(item['artifact'], 'artifact-1');
      expect(item['kind'], 'app.log');
      expect(item['path'], 'logs/app.log');
      expect(item['media'], 'text/plain');

      final lonRun = await harness.run(const <String>[
        'artifact',
        'list',
        '--run-id',
        'run-1',
      ]);
      expect(lonRun.exitCode, cockpitSuccessExitCode, reason: lonRun.stderr);
      expect(lon.decode(lonRun.stdout), decoded);
    });

    test('downloads and verifies artifact content to --output', () async {
      final destination = p.join(harness.workDir.path, 'out', 'app.log');
      final readRun = await harness.run(<String>[
        'artifact',
        'read',
        '--run-id',
        'run-1',
        '--artifact-id',
        'artifact-1',
        '--output',
        destination,
        '--format',
        'json',
      ]);
      expect(readRun.exitCode, cockpitSuccessExitCode, reason: readRun.stderr);
      expect(readRun.stderr, isEmpty);
      expect(jsonDecode(readRun.stdout), <String, Object?>{
        'path': p.normalize(destination),
      });
      expect(
        await File(destination).readAsString(),
        _StubSupervisorServer.artifactText,
      );

      final pathDestination = p.join(harness.workDir.path, 'out', 'app2.log');
      final pathRun = await harness.run(<String>[
        'artifact',
        'read',
        '--run-id',
        'run-1',
        '--artifact-id',
        'artifact-1',
        '--output',
        pathDestination,
        '--format',
        'path',
      ]);
      expect(pathRun.exitCode, cockpitSuccessExitCode, reason: pathRun.stderr);
      expect(pathRun.stdout.trim(), p.normalize(pathDestination));
    });

    test(
      'reports artifact argument, missing, overwrite, and integrity errors',
      () async {
        final missingRunId = await harness.run(const <String>[
          'artifact',
          'list',
          '--format',
          'json',
        ]);
        expect(missingRunId.exitCode, cockpitDataExitCode);
        expect(_errorCode(missingRunId.stderr), 'invalidArgument');
        expect(missingRunId.stderr, contains('run-id'));

        final missingArtifactId = await harness.run(const <String>[
          'artifact',
          'read',
          '--run-id',
          'run-1',
          '--output',
          'ignored.log',
          '--format',
          'json',
        ]);
        expect(missingArtifactId.exitCode, cockpitDataExitCode);
        expect(_errorCode(missingArtifactId.stderr), 'invalidArgument');
        expect(missingArtifactId.stderr, contains('artifact-id'));

        final missingOutput = await harness.run(const <String>[
          'artifact',
          'read',
          '--run-id',
          'run-1',
          '--artifact-id',
          'artifact-1',
          '--format',
          'json',
        ]);
        expect(missingOutput.exitCode, cockpitDataExitCode);
        expect(_errorCode(missingOutput.stderr), 'invalidInput');

        final notFound = await harness.run(<String>[
          'artifact',
          'read',
          '--run-id',
          'run-1',
          '--artifact-id',
          'missing-id',
          '--output',
          p.join(harness.workDir.path, 'missing.log'),
          '--format',
          'json',
        ]);
        expect(notFound.exitCode, cockpitDataExitCode);
        expect(_errorCode(notFound.stderr), 'artifactNotFound');

        final existingPath = p.join(harness.workDir.path, 'existing.log');
        await File(existingPath).writeAsString('keep');
        final overwrite = await harness.run(<String>[
          'artifact',
          'read',
          '--run-id',
          'run-1',
          '--artifact-id',
          'artifact-1',
          '--output',
          existingPath,
          '--format',
          'json',
        ]);
        expect(overwrite.exitCode, cockpitNoInputExitCode);
        expect(_errorCode(overwrite.stderr), 'fileSystemError');
        expect(await File(existingPath).readAsString(), 'keep');

        harness.stub.corruptArtifactDigest = true;
        final badDigest = await harness.run(<String>[
          'artifact',
          'read',
          '--run-id',
          'run-1',
          '--artifact-id',
          'artifact-1',
          '--output',
          p.join(harness.workDir.path, 'corrupt.log'),
          '--format',
          'json',
        ]);
        expect(badDigest.exitCode, cockpitDataExitCode);
        expect(_errorCode(badDigest.stderr), 'artifactMetadataMismatch');
      },
    );
  });

  group('serve-mcp command', () {
    test(
      'registers allowed profiles, formats --help, and rejects invalid profiles',
      () async {
        final runner = CockpitCommandRunner(
          runtime: CockpitCliRuntime(
            stdoutSink: StringBuffer(),
            stderrSink: StringBuffer(),
          ),
        );
        final command = runner.commands['serve-mcp'];
        expect(command, isNotNull);

        final profileOption = command!.argParser.options['profile']!;
        expect(
          profileOption.allowed,
          CockpitMcpProfile.values.map((profile) => profile.name).toList(),
        );
        expect(profileOption.defaultsTo, CockpitMcpProfile.core.name);
        expect(
          command.argParser.options.keys,
          containsAll(<String>['enable', 'disable']),
        );
        expect(command.argParser.options['disable']!.abbr, 'x');

        for (final profile in CockpitMcpProfile.values) {
          final parsed = command.argParser.parse(<String>[
            '--profile',
            profile.name,
          ]);
          expect(parsed.option('profile'), profile.name);
        }

        final printed = StringBuffer();
        final helpExit = await runZoned(
          () => runner.run(const <String>['serve-mcp', '--help']),
          zoneSpecification: ZoneSpecification(
            print: (_, _, _, line) => printed.writeln(line),
          ),
        );
        expect(helpExit, cockpitSuccessExitCode);
        expect(printed.toString(), contains('--profile'));
        for (final profile in CockpitMcpProfile.values) {
          expect(printed.toString(), contains(profile.name));
        }

        for (final invalid in const <String>['minimal', 'developer', 'bogus']) {
          final stderr = StringBuffer();
          final invalidRunner = CockpitCommandRunner(
            runtime: CockpitCliRuntime(
              stdoutSink: StringBuffer(),
              stderrSink: stderr,
            ),
          );
          final exitCode = await invalidRunner.run(<String>[
            'serve-mcp',
            '--profile',
            invalid,
          ]);
          expect(exitCode, cockpitUsageExitCode, reason: '--profile $invalid');
          expect(stderr.toString(), contains('usage'));
        }
      },
    );
  });

  group('daemon status, doctor, restart, and policy commands', () {
    test(
      'reports running status and doctor diagnostics when daemon is healthy',
      () async {
        final harness = await _SurfaceHarness.create(writeLiveDiscovery: true);
        addTearDown(harness.dispose);

        final statusBrief = await harness.run(const <String>[
          'daemon',
          'status',
        ]);
        expect(statusBrief.exitCode, cockpitSuccessExitCode);
        expect(lon.decode(statusBrief.stdout), <Object?, Object?>{
          'state': 'ready',
          'auth': 'restricted',
        });

        final statusMore = await harness.run(const <String>[
          'daemon',
          'status',
          '--format',
          'json',
          '--view',
          'more',
        ]);
        expect(statusMore.exitCode, cockpitSuccessExitCode);
        final moreJson = jsonDecode(statusMore.stdout) as Map<String, Object?>;
        expect(moreJson['state'], 'ready');
        expect(moreJson['pid'], pid);
        expect(moreJson['engine'], cockpitVersion);
        expect(moreJson['endpoint'], harness.stub.endpoint.toString());

        final doctorRun = await harness.run(const <String>[
          'daemon',
          'doctor',
          '--format',
          'json',
        ]);
        expect(doctorRun.exitCode, cockpitSuccessExitCode);
        final doctorJson = jsonDecode(doctorRun.stdout) as Map<String, Object?>;
        expect(doctorJson['home'], harness.paths.home);
        expect(doctorJson['discoveryExists'], isTrue);
        expect(doctorJson['discoveryCanonical'], isTrue);
        expect(doctorJson['tokenPermissionPolicy'], isA<String>());
        expect(
          (doctorJson['status']! as Map<String, Object?>)['running'],
          isTrue,
        );
      },
    );

    test('reports stopped status when no discovery file exists', () async {
      final harness = await _SurfaceHarness.create(writeLiveDiscovery: false);
      addTearDown(harness.dispose);

      final statusRun = await harness.run(const <String>[
        'daemon',
        'status',
        '--format',
        'json',
      ]);
      expect(statusRun.exitCode, cockpitSuccessExitCode);
      expect(jsonDecode(statusRun.stdout), <String, Object?>{
        'state': 'stopped',
      });
    });

    test('propagates daemon restart launch failure through runner', () async {
      final harness = await _SurfaceHarness.create(
        writeLiveDiscovery: false,
        launchFailure: const CockpitDaemonException(
          'daemonExecutableMissing',
          'Daemon executable is not configured for test.',
        ),
      );
      addTearDown(harness.dispose);

      final restartRun = await harness.run(const <String>[
        'daemon',
        'restart',
        '--yolo',
        '--format',
        'json',
      ]);
      expect(restartRun.exitCode, cockpitUnavailableExitCode);
      expect(_errorCode(restartRun.stderr), 'daemonExecutableMissing');
    });

    test(
      'restarts daemon with default and --yolo authorization modes',
      () async {
        final harness = await _SurfaceHarness.create(
          writeLiveDiscovery: false,
          installLauncherScript: true,
        );
        addTearDown(harness.dispose);

        final defaultRestart = await harness.run(const <String>[
          'daemon',
          'restart',
          '--format',
          'json',
        ]);
        expect(
          defaultRestart.exitCode,
          cockpitSuccessExitCode,
          reason: defaultRestart.stderr,
        );
        expect(jsonDecode(defaultRestart.stdout), <String, Object?>{
          'state': 'ready',
          'auth': 'restricted',
        });
        expect(
          await harness.readRecordedLaunchArgs(),
          contains('--auth=restricted'),
        );

        final yoloRestart = await harness.run(const <String>[
          'daemon',
          'restart',
          '--yolo',
          '--format',
          'json',
        ]);
        expect(
          yoloRestart.exitCode,
          cockpitSuccessExitCode,
          reason: yoloRestart.stderr,
        );
        expect(jsonDecode(yoloRestart.stdout), <String, Object?>{
          'state': 'ready',
          'auth': 'yolo',
        });
        expect(harness.stub.lastShutdownMode, 'drain');
        expect(await harness.readRecordedLaunchArgs(), contains('--auth=yolo'));
      },
      skip: Platform.isWindows ? 'Uses POSIX shell launcher script.' : null,
    );

    test('shows, validates, and applies daemon authorization policy', () async {
      final harness = await _SurfaceHarness.create(writeLiveDiscovery: false);
      addTearDown(harness.dispose);

      final showInitial = await harness.run(const <String>[
        'daemon',
        'policy',
        'show',
        '--format',
        'json',
      ]);
      expect(showInitial.exitCode, cockpitSuccessExitCode);
      final initialPolicy =
          jsonDecode(showInitial.stdout) as Map<String, Object?>;
      expect(initialPolicy['schema'], 'cockpit.supervisor.authorization/v2');
      expect(initialPolicy['allowedEnvironmentSecretNames'], isEmpty);

      final validPolicy = CockpitSupervisorAuthorizationPolicy(
        allowedEnvironmentSecretNames: const <String>['API_TOKEN'],
      ).toJson();
      final policyFile = File(p.join(harness.workDir.path, 'policy.json'));
      await policyFile.writeAsString(jsonEncode(validPolicy));

      final validateOk = await harness.run(<String>[
        'daemon',
        'policy',
        'validate',
        '--file',
        policyFile.path,
        '--format',
        'json',
      ]);
      expect(validateOk.exitCode, cockpitSuccessExitCode);
      expect(
        (jsonDecode(validateOk.stdout)
            as Map<String, Object?>)['allowedEnvironmentSecretNames'],
        <Object?>['API_TOKEN'],
      );

      final missingFile = await harness.run(const <String>[
        'daemon',
        'policy',
        'validate',
        '--file',
        'does-not-exist.json',
        '--format',
        'json',
      ]);
      expect(missingFile.exitCode, cockpitNoInputExitCode);
      expect(_errorCode(missingFile.stderr), 'fileSystemError');

      final invalidFile = File(p.join(harness.workDir.path, 'bad-policy.json'));
      await invalidFile.writeAsString('{"schemaVersion":"wrong"}');
      final validateBad = await harness.run(<String>[
        'daemon',
        'policy',
        'validate',
        '--file',
        invalidFile.path,
        '--format',
        'json',
      ]);
      expect(validateBad.exitCode, cockpitDataExitCode);
      expect(_errorCode(validateBad.stderr), 'invalidInput');

      final applyStopped = await harness.run(<String>[
        'daemon',
        'policy',
        'apply',
        '--file',
        policyFile.path,
        '--format',
        'json',
      ]);
      expect(applyStopped.exitCode, cockpitSuccessExitCode);
      final applied = jsonDecode(applyStopped.stdout) as Map<String, Object?>;
      expect(
        (applied['policy']!
            as Map<String, Object?>)['allowedEnvironmentSecretNames'],
        <Object?>['API_TOKEN'],
      );
      expect((applied['daemon']! as Map<String, Object?>)['running'], isFalse);

      final showUpdated = await harness.run(const <String>[
        'daemon',
        'policy',
        'show',
        '--format',
        'json',
      ]);
      expect(showUpdated.exitCode, cockpitSuccessExitCode);
      expect(
        (jsonDecode(showUpdated.stdout)
            as Map<String, Object?>)['allowedEnvironmentSecretNames'],
        <Object?>['API_TOKEN'],
      );
    });

    test('rejects policy apply while running without --restart', () async {
      final harness = await _SurfaceHarness.create(writeLiveDiscovery: true);
      addTearDown(harness.dispose);

      final policyFile = File(p.join(harness.workDir.path, 'policy.json'));
      await policyFile.writeAsString(
        jsonEncode(
          CockpitSupervisorAuthorizationPolicy(
            allowedEnvironmentSecretNames: const <String>['NEXT_TOKEN'],
          ).toJson(),
        ),
      );

      final refused = await harness.run(<String>[
        'daemon',
        'policy',
        'apply',
        '--file',
        policyFile.path,
        '--format',
        'json',
      ]);
      expect(refused.exitCode, cockpitUnavailableExitCode);
      expect(_errorCode(refused.stderr), 'daemonRunning');

      final persisted = await harness.policyStore.read();
      expect(persisted.allowedEnvironmentSecretNames, isEmpty);
    });

    test('applies policy with --restart while daemon is running', () async {
      final harness = await _SurfaceHarness.create(
        writeLiveDiscovery: true,
        installLauncherScript: true,
      );
      addTearDown(harness.dispose);

      final policyFile = File(p.join(harness.workDir.path, 'policy.json'));
      await policyFile.writeAsString(
        jsonEncode(
          CockpitSupervisorAuthorizationPolicy(
            allowedEnvironmentSecretNames: const <String>['RESTART_TOKEN'],
          ).toJson(),
        ),
      );

      final appliedRun = await harness.run(<String>[
        'daemon',
        'policy',
        'apply',
        '--file',
        policyFile.path,
        '--restart',
        '--format',
        'json',
      ]);
      expect(
        appliedRun.exitCode,
        cockpitSuccessExitCode,
        reason: appliedRun.stderr,
      );
      final decoded = jsonDecode(appliedRun.stdout) as Map<String, Object?>;
      expect(
        (decoded['policy']!
            as Map<String, Object?>)['allowedEnvironmentSecretNames'],
        <Object?>['RESTART_TOKEN'],
      );
      expect((decoded['daemon']! as Map<String, Object?>)['healthy'], isTrue);
      expect(harness.stub.lastShutdownMode, 'drain');
      expect(
        (await harness.policyStore.read()).allowedEnvironmentSecretNames,
        <String>{'RESTART_TOKEN'},
      );
    }, skip: Platform.isWindows ? 'Uses POSIX shell launcher script.' : null);
  });
}

String _errorCode(String stderrJson) {
  final decoded = jsonDecode(stderrJson) as Map<String, Object?>;
  return (decoded['error']! as Map<String, Object?>)['code']! as String;
}

final class _SurfaceHarness {
  _SurfaceHarness._({
    required this.workDir,
    required this.homeDir,
    required this.paths,
    required this.stub,
    required this.lifecycle,
    required this.policyStore,
    required this.launchArgsFile,
    required this.spawnedPidsFile,
  });

  final Directory workDir;
  final Directory homeDir;
  final CockpitHomePaths paths;
  final _StubSupervisorServer stub;
  final CockpitDaemonLifecycleClient lifecycle;
  final CockpitSupervisorAuthorizationPolicyStore policyStore;
  final File launchArgsFile;
  final File spawnedPidsFile;

  static Future<_SurfaceHarness> create({
    required bool writeLiveDiscovery,
    bool installLauncherScript = false,
    CockpitDaemonException? launchFailure,
  }) async {
    final workDir = await _canonicalTempDir('cockpit_cli_surface_work');
    final homeDir = await _canonicalTempDir('cockpit_cli_surface_home');
    final paths = CockpitHomePaths(homeDir.path);
    final stub = await _StubSupervisorServer.start(paths);
    final launchArgsFile = File(p.join(homeDir.path, 'launch-args.txt'));
    final spawnedPidsFile = File(p.join(homeDir.path, 'spawned-pids.txt'));

    String executable = 'dart';
    List<String> daemonArguments = const <String>[];
    if (installLauncherScript && !Platform.isWindows) {
      final script = File(p.join(homeDir.path, 'fake-daemon.sh'));
      await script.writeAsString(
        '#!/bin/sh\n'
        'set -eu\n'
        'home=""\n'
        'auth="restricted"\n'
        'for arg in "\$@"; do\n'
        '  case "\$arg" in\n'
        '    --home=*) home="\${arg#--home=}" ;;\n'
        '    --auth=*) auth="\${arg#--auth=}" ;;\n'
        '  esac\n'
        'done\n'
        'printf "%s\\n" "\$*" > "${launchArgsFile.path}"\n'
        'printf "%s\\n" "\$\$" >> "${spawnedPidsFile.path}"\n'
        'identity="\$(LANG=C LC_ALL=C ps -o lstart= -p \$\$ | sed "s/^ *//;s/ *\$//")"\n'
        'tmp="\$home/daemon.json.tmp.\$\$"\n'
        'printf \'{"schemaVersion":"cockpit.daemon/v3","instanceId":"$_instanceId","processId":%s,"processStartIdentity":"%s","endpoint":"${stub.endpoint}","bearerToken":"$_bearerToken","apiVersion":{"major":2,"minor":0},"engineVersion":"$cockpitVersion","startedAt":"${_fixedTime.toIso8601String()}","auth":"%s"}\\n\' "\$\$" "\$identity" "\$auth" > "\$tmp"\n'
        'chmod 600 "\$tmp"\n'
        'mv "\$tmp" "\$home/daemon.json"\n'
        'exec sleep 30\n',
      );
      final chmod = await Process.run('chmod', <String>['700', script.path]);
      if (chmod.exitCode != 0) {
        await stub.close();
        throw StateError('chmod failed: ${chmod.stderr}');
      }
      executable = '/bin/sh';
      daemonArguments = <String>[script.path];
    }

    if (writeLiveDiscovery) {
      final identity = await const CockpitSystemProcessIdentityProbe()
          .readStartIdentity(pid);
      if (identity == null) {
        await stub.close();
        throw StateError('Unable to read current process start identity.');
      }
      await CockpitDaemonDiscoveryStore(
        paths: paths,
        permissionHardener: const CockpitPosixPermissionHardener(),
        directorySyncer: const _NoopDirectorySyncer(),
      ).write(
        CockpitDaemonDiscovery(
          instanceId: _instanceId,
          processId: pid,
          processStartIdentity: identity,
          endpoint: stub.endpoint,
          bearerToken: _bearerToken,
          apiMajor: 2,
          apiMinor: 0,
          engineVersion: cockpitVersion,
          startedAt: _fixedTime,
        ),
      );
    }

    final lifecycle = CockpitDaemonLifecycleClient(
      paths: paths,
      executable: executable,
      daemonArguments: daemonArguments,
      restartArguments: const <String>[],
      permissionHardener: const CockpitPosixPermissionHardener(),
      directorySyncer: const _NoopDirectorySyncer(),
      requiredEngineVersion: cockpitVersion,
      launchFailure: launchFailure,
    );
    final policyStore = CockpitSupervisorAuthorizationPolicyStore(
      path: p.join(homeDir.path, 'authorization-policy.json'),
      permissionHardener: const _NoopPermissionHardener(),
      directorySyncer: const _NoopDirectorySyncer(),
    );

    return _SurfaceHarness._(
      workDir: workDir,
      homeDir: homeDir,
      paths: paths,
      stub: stub,
      lifecycle: lifecycle,
      policyStore: policyStore,
      launchArgsFile: launchArgsFile,
      spawnedPidsFile: spawnedPidsFile,
    );
  }

  Future<({int exitCode, String stdout, String stderr})> run(
    List<String> arguments,
  ) async {
    final stdout = StringBuffer();
    final stderr = StringBuffer();
    final runner = CockpitCommandRunner(
      runtime: CockpitCliRuntime(
        workingDirectory: workDir.path,
        stdoutSink: stdout,
        stderrSink: stderr,
        clientProvider: () async =>
            CockpitSupervisorApiClient(lifecycle: lifecycle),
        authorizationPolicyStoreProvider: () async => policyStore,
      ),
    );
    final exitCode = await runner.run(arguments);
    return (
      exitCode: exitCode,
      stdout: stdout.toString(),
      stderr: stderr.toString(),
    );
  }

  Future<String> readRecordedLaunchArgs() => launchArgsFile.readAsString();

  Future<void> dispose() async {
    if (await spawnedPidsFile.exists()) {
      for (final line in await spawnedPidsFile.readAsLines()) {
        final spawnedPid = int.tryParse(line.trim());
        if (spawnedPid != null && spawnedPid != pid) {
          Process.killPid(spawnedPid, ProcessSignal.sigkill);
        }
      }
    }
    await stub.close();
    if (await workDir.exists()) await workDir.delete(recursive: true);
    if (await homeDir.exists()) await homeDir.delete(recursive: true);
  }
}

final class _StubSupervisorServer {
  _StubSupervisorServer._(this._server, this._paths);

  static const String artifactText = 'verified artifact body\n';
  static final List<int> _artifactBytes = utf8.encode(artifactText);
  static final String _artifactSha256 = sha256
      .convert(_artifactBytes)
      .toString();

  final HttpServer _server;
  final CockpitHomePaths _paths;

  Map<Object?, Object?>? lastRootRegistration;
  Map<Object?, Object?>? lastRootRemoval;
  String? lastShutdownMode;
  bool corruptArtifactDigest = false;

  Uri get endpoint => Uri.parse('http://127.0.0.1:${_server.port}');

  static Future<_StubSupervisorServer> start(CockpitHomePaths paths) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final stub = _StubSupervisorServer._(server, paths);
    server.listen(stub._handle);
    return stub;
  }

  Future<void> close() => _server.close(force: true);

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      final path = request.uri.path;
      final method = request.method;
      final rawBody = await utf8.decoder.bind(request).join();
      final body = rawBody.isEmpty
          ? null
          : jsonDecode(rawBody) as Map<Object?, Object?>;

      if (method == 'POST' && path == '/_cockpit/lifecycle') {
        lastShutdownMode = body?['mode'] as String?;
        final discovery = File(_paths.daemonDiscovery);
        if (await discovery.exists()) await discovery.delete();
        response.statusCode = HttpStatus.accepted;
        await response.close();
        return;
      }

      if (method == 'GET' &&
          path == '/api/v2/runs/run-1/artifacts/artifact-1') {
        response.statusCode = HttpStatus.ok;
        response.headers.contentType = ContentType.text;
        response.contentLength = _artifactBytes.length;
        response.headers.set(
          'Digest',
          'sha-256=${corruptArtifactDigest ? '0' * 64 : _artifactSha256}',
        );
        response.add(_artifactBytes);
        await response.close();
        return;
      }

      final payload = _jsonRoute(method, path, body);
      response.statusCode = HttpStatus.ok;
      response.headers.contentType = ContentType.json;
      response.write(jsonEncode(payload));
      await response.close();
    } on Object catch (error) {
      response.statusCode = HttpStatus.internalServerError;
      response.headers.contentType = ContentType.json;
      response.write(jsonEncode(<String, Object?>{'error': '$error'}));
      await response.close();
    }
  }

  Map<String, Object?> _jsonRoute(
    String method,
    String path,
    Map<Object?, Object?>? body,
  ) {
    if (method == 'GET' &&
        (path == '/_cockpit/health' || path == '/api/v2/server')) {
      return CockpitServerInfo(
        instanceId: _instanceId,
        apiVersion: CockpitApiVersion(major: 2, minor: 0),
        engineVersion: cockpitVersion,
        startedAt: _fixedTime,
      ).toJson();
    }
    if (method == 'GET' && path == '/api/v2/roots') {
      return _page(<Object?>[_root('root-existing', '/tmp/existing').toJson()]);
    }
    if (method == 'POST' && path == '/api/v2/roots') {
      lastRootRegistration = body;
      return _root('root-added', body!['path']! as String).toJson();
    }
    if (method == 'DELETE' && path == '/api/v2/roots/root-added') {
      lastRootRemoval = body;
      return <String, Object?>{
        'id': 'root-added',
        'tombstoneRetained': true,
        'referenceCounts': <String, int>{'workspaces': 0},
      };
    }
    if (method == 'GET' && path == '/api/v2/runs/run-1/artifacts') {
      return _page(<Object?>[
        CockpitArtifactResource(
          artifactId: 'artifact-1',
          workspaceId: 'workspace-1',
          runId: 'run-1',
          attemptId: 'attempt-1',
          stepExecutionId: 'step-1',
          kind: 'app.log',
          relativePath: 'logs/app.log',
          mediaType: 'text/plain',
          sizeBytes: _artifactBytes.length,
          sha256: _artifactSha256,
          createdAt: _fixedTime,
          downloadUrl: '/api/v2/runs/run-1/artifacts/artifact-1',
        ).toJson(),
      ]);
    }
    throw StateError('Unexpected supervisor request: $method $path');
  }

  Map<String, Object?> _page(List<Object?> items) => <String, Object?>{
    'items': items,
    'totalCount': items.length,
  };

  CockpitRootResource _root(String rootId, String canonicalPath) =>
      CockpitRootResource(
        rootId: rootId,
        canonicalPath: canonicalPath,
        filesystemIdentity: 'fs-$rootId',
        state: CockpitRootState.active,
        registeredAt: _fixedTime,
        updatedAt: _fixedTime,
      );
}

Future<Directory> _canonicalTempDir(String prefix) async {
  final dir = await Directory.systemTemp.createTemp(prefix);
  return Directory(await dir.resolveSymbolicLinks());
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
