import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:cockpit/src/cli/cockpit_cli_output.dart';
import 'package:cockpit/src/cli/cockpit_cli_runtime.dart';
import 'package:cockpit/src/cli/cockpit_cli_session_handles.dart';
import 'package:cockpit/src/cli/cockpit_command_runner.dart';
import 'package:cockpit/src/cli/cockpit_dev_runtime.dart';
import 'package:cockpit/src/cli/cockpit_update_service.dart';
import 'package:cockpit/src/application/cockpit_ui_locator_advisor.dart';
import 'package:cockpit/src/cli/commands/dev_app_commands.dart';
import 'package:cockpit/src/cli/commands/dev_interaction_commands.dart';
import 'package:cockpit/src/cli/commands/skill_command.dart';
import 'package:cockpit/src/foundation/cockpit_locked_json_store.dart';
import 'package:cockpit/src/foundation/cockpit_permissions.dart';
import 'package:cockpit/src/foundation/cockpit_version.dart';
import 'package:cockpit/src/worker/cockpit_worker_application_support.dart';
import 'package:cockpit/src/worker/cockpit_worker_artifact_retainer.dart';
import 'package:cockpit/src/worker/cockpit_worker_runtime_registry.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

void main() {
  test('top-level version is instant and matches pubspec', () async {
    final stdout = StringBuffer();
    final runner = CockpitCommandRunner(
      runtime: CockpitCliRuntime(
        stdoutSink: stdout,
        stderrSink: StringBuffer(),
        clientProvider: () async =>
            throw StateError('--version must not connect to the Supervisor.'),
      ),
    );

    final exitCode = await runner.run(const <String>['--version']);
    final pubspec =
        loadYaml(_cockpitPubspecFile().readAsStringSync()) as YamlMap;

    expect(exitCode, cockpitSuccessExitCode);
    expect(stdout.toString(), 'cockpit $cockpitVersion\n');
    expect(pubspec['version'], cockpitVersion);
  });

  test('dev exposes the task-oriented Flutter command surface', () {
    final runner = CockpitCommandRunner(
      runtime: CockpitCliRuntime(
        stdoutSink: StringBuffer(),
        stderrSink: StringBuffer(),
      ),
    );

    final dev = runner.commands['dev'];
    expect(dev, isNotNull);
    expect(
      dev!.subcommands.keys,
      containsAll(<String>{
        'start',
        'use',
        'status',
        'inspect',
        'tree',
        'tap',
        'hover',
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
        'press',
        'back',
        'dismiss',
        'recover',
        'open',
        'scroll',
        'wheel',
        'wait',
        'watch',
        'screenshot',
        'network',
        'world',
        'viewport',
        'reload',
        'restart',
        'describe-app',
        'app-action',
        'diagnose',
        'stop',
      }),
    );
    expect(dev.subcommands['tap']!.usage, contains('cockpit dev tap'));
    expect(
      dev.subcommands['app-action']!.invocation,
      'cockpit dev app-action ACTION [KEY=VALUE...] | ACTION [JSON]',
    );
    expect(
      dev.subcommands['describe-app']!.invocation,
      'cockpit dev describe-app [arguments]',
    );
    expect(
      dev.subcommands['tap']!.invocation,
      'cockpit dev tap [SELECTOR] [arguments]',
    );
    expect(
      dev.subcommands['start']!.invocation,
      'cockpit dev start [ENTRYPOINT] [arguments]',
    );
    final startParser = dev.subcommands['start']!.argParser;
    final implicitAuthentication = startParser.parse(const <String>[]);
    final enabledAuthentication = startParser.parse(const <String>[
      '--auth',
      'unit-dev-auth-token',
    ]);
    final disabledAuthentication = startParser.parse(const <String>[
      '--no-auth',
    ]);
    expect(implicitAuthentication.option('auth'), isNull);
    expect(implicitAuthentication.wasParsed('auth'), isFalse);
    expect(enabledAuthentication.option('auth'), 'unit-dev-auth-token');
    expect(enabledAuthentication.wasParsed('auth'), isTrue);
    expect(disabledAuthentication.option('auth'), isNull);
    expect(disabledAuthentication.wasParsed('no-auth'), isTrue);
    expect(
      dev.subcommands['viewport']!.invocation,
      'cockpit dev viewport WIDTHxHEIGHT [arguments]',
    );
    expect(
      dev.subcommands['open']!.invocation,
      'cockpit dev open URI [arguments]',
    );
    expect(
      dev.subcommands['status']!.description,
      'Read the current Flutter development session state.',
    );
    // `dev multi` drives an explicit pointer sequence whose schema used to be
    // undiscoverable; the usage text must document the step fields so an AI
    // caller can author a valid sequence file without reading source.
    expect(dev.subcommands['multi']!.usage, contains('phase'));
    expect(dev.subcommands['multi']!.usage, contains('atMs'));
    expect(
      dev.subcommands['start']!.argParser.options.keys,
      contains('session'),
    );
    expect(
      dev.subcommands['tap']!.argParser.options.keys,
      isNot(
        containsAll(<String>[
          'id',
          'key',
          'type',
          'tip',
          'route',
          'path',
          'index',
          'within',
          'fuzzy',
          'contains',
        ]),
      ),
    );
    expect(
      dev.subcommands['wait']!.argParser.options['quiet']!.defaultsTo,
      '500ms',
    );
    expect(
      dev.subcommands['hold']!.argParser.options['duration']!.defaultsTo,
      '600ms',
    );
    expect(
      dev.subcommands['double']!.argParser.options['interval']!.defaultsTo,
      '90ms',
    );
    expect(
      dev.subcommands['watch']!.argParser.options['for']!.defaultsTo,
      '5s',
    );
    expect(
      dev.subcommands['watch']!.argParser.options['every']!.defaultsTo,
      '200ms',
    );
    expect(
      dev.subcommands['scroll']!.argParser.options.keys,
      containsAll(<String>['direction', 'align', 'offset', 'max-scrolls']),
    );
    expect(
      dev.subcommands['scroll']!.argParser.options['align']!.defaultsTo,
      'nearest',
    );
    expect(
      dev.subcommands['scroll']!.argParser.options['offset']!.defaultsTo,
      '0',
    );
    expect(
      dev.subcommands['tap']!.argParser.options.keys,
      containsAll(<String>['at', 'device', 'buttons']),
    );
    expect(
      dev.subcommands['hover']!.argParser.options.keys,
      containsAll(<String>['at', 'device']),
    );
    expect(dev.subcommands['hold']!.argParser.options.keys, contains('at'));
    expect(dev.subcommands['double']!.argParser.options.keys, contains('at'));
    expect(
      dev.subcommands['tree']!.argParser.options.keys,
      containsAll(<String>['under', 'depth', 'max-nodes']),
    );
    expect(
      dev.subcommands['wait']!.argParser.options['network']!.defaultsTo,
      false,
    );
    expect(
      dev.subcommands['wait']!.argParser.options['timeout']!.defaultsTo,
      '30s',
    );
    expect(
      dev.subcommands['open']!.argParser.options['timeout']!.defaultsTo,
      '1m',
    );
    expect(
      dev.subcommands['recover']!.argParser.options['dialog']!.defaultsTo,
      isNull,
    );
    expect(
      dev.subcommands['recover']!.argParser.options.keys,
      isNot(contains('decision')),
    );
    expect(
      dev.subcommands['recover']!.argParser.options['timeout']!.defaultsTo,
      '2m',
    );
    expect(
      dev.subcommands['screenshot']!.argParser.options.keys,
      containsAll(<String>{
        'save',
        'compare',
        'diff',
        'pixel-tolerance',
        'max-changed-pixels',
      }),
    );
    expect(
      dev.subcommands['network']!.argParser.options.keys,
      containsAll(<String>{
        'before',
        'limit',
        'failures',
        'method',
        'uri',
        'body',
        'raw',
      }),
    );
    expect(
      dev.subcommands['network']!.argParser.options['limit']!.defaultsTo,
      '12',
    );
    expect(
      dev.subcommands['world']!.invocation,
      'cockpit dev world [apply|clear|status|capture] [arguments]',
    );
    expect(
      dev.subcommands['world']!.argParser.options.keys,
      containsAll(<String>[
        'file',
        'input',
        'name',
        'out',
        'session',
        'transient',
      ]),
    );
  });

  test(
    'dev start validates the auth selection before resolving a session',
    () async {
      Future<String> runAuth(List<String> arguments) async {
        final stderr = StringBuffer();
        final runner = CockpitCommandRunner(
          runtime: CockpitCliRuntime(
            stdoutSink: StringBuffer(),
            stderrSink: stderr,
          ),
        );
        final exitCode = await runner.run(<String>[
          'dev',
          'start',
          ...arguments,
          '--format',
          'json',
        ]);
        expect(exitCode, cockpitDataExitCode);
        expect(
          (jsonDecode(stderr.toString()) as Map<String, Object?>)['error']!
              as Map<String, Object?>,
          containsPair('code', 'invalidInput'),
        );
        return stderr.toString();
      }

      expect(
        await runAuth(<String>['--auth', 'unit-dev-auth-token', '--no-auth']),
        contains('not both'),
      );
      expect(
        await runAuth(<String>['--auth', '']),
        contains('needs the authentication token'),
      );
      expect(
        await runAuth(<String>['--auth', '   ']),
        contains('needs the authentication token'),
      );
      expect(await runAuth(<String>['--auth', 'x' * 257]), contains('256'));
    },
  );

  test('session-bound next commands keep the exact handle', () {
    for (final path in const <String>[
      'lib/src/cli/cockpit_dev_runtime.dart',
      'lib/src/cli/cockpit_dev_screenshot.dart',
      'lib/src/cli/cockpit_dev_network.dart',
      'lib/src/cli/cockpit_dev_world.dart',
    ]) {
      final source = _cockpitSourceFile(path).readAsStringSync();
      final nextCommands =
          RegExp(r"(?:next:|'next':)(?:(?!,\s*\n).)*", dotAll: true)
              .allMatches(source)
              .where((match) => match.group(0)!.contains('cockpit dev '));
      expect(nextCommands, isNotEmpty, reason: path);
      for (final match in nextCommands) {
        expect(match.group(0), contains('--session'), reason: path);
      }
    }
  });

  test('skill exposes one bounded AI installation prompt', () async {
    final stdout = StringBuffer();
    final runner = CockpitCommandRunner(
      runtime: CockpitCliRuntime(
        stdoutSink: stdout,
        stderrSink: StringBuffer(),
        clientProvider: () async =>
            throw StateError('skill must not connect to the Supervisor.'),
      ),
    );

    final exitCode = await runner.run(const <String>['skill']);

    expect(exitCode, cockpitSuccessExitCode);
    expect(runner.commands, contains('skill'));
    expect(stdout.toString(), '{prompt:"$cockpitSkillPrompt"}\n');
    expect(cockpitSkillPrompt, contains(cockpitSkillInstallUrl));
    expect(cockpitSkillPrompt, contains('curl -fsSL'));
    expect(cockpitSkillInstallUrl, contains('raw.githubusercontent.com'));
  });

  test(
    'update checks for a release and returns the executable next step',
    () async {
      final stdout = StringBuffer();
      final runner = CockpitCommandRunner(
        runtime: CockpitCliRuntime(
          stdoutSink: stdout,
          stderrSink: StringBuffer(),
        ),
        updateService: CockpitUpdateService(
          latestVersionLookup: (_) async => '99.0.0',
        ),
      );

      final exitCode = await runner.run(const <String>['update', '--check']);

      expect(exitCode, cockpitSuccessExitCode);
      expect(runner.commands['update']!.argParser.options, contains('check'));
      expect(
        stdout.toString(),
        '{version:$cockpitVersion latest:99.0.0 next:"cockpit update"}\n',
      );
    },
  );

  test('update exposes one bounded runtime upgrade command', () {
    final runner = CockpitCommandRunner(
      runtime: CockpitCliRuntime(
        stdoutSink: StringBuffer(),
        stderrSink: StringBuffer(),
      ),
    );
    final update = runner.commands['update'];

    expect(update, isNotNull);
    expect(update!.description, 'Update Cockpit and reconnect its Supervisor.');
    expect(update.argParser.options['timeout']!.defaultsTo, '10m');
    expect(update.argParser.options['format']!.defaultsTo, 'lon');
  });

  test('operation discovery accepts an exact development session', () {
    final runner = CockpitCommandRunner(
      runtime: CockpitCliRuntime(
        stdoutSink: StringBuffer(),
        stderrSink: StringBuffer(),
      ),
    );
    final list = runner.commands['op']!.subcommands['list']!;

    expect(
      list.argParser.parse(const <String>['-s', '9']).option('session'),
      '9',
    );
  });

  test('dev compiles a multi-condition selector into one exact locator', () {
    final runner = CockpitCommandRunner(
      runtime: CockpitCliRuntime(
        stdoutSink: StringBuffer(),
        stderrSink: StringBuffer(),
      ),
    );
    final tap = runner.commands['dev']!.subcommands['tap']!;
    final arguments = tap.argParser.parse(const <String>[
      'Confirm >> TextButton#save-button@save-key["Save"]'
          '[tip="Save changes"][route="/editor"]'
          '[path="/editor/dialog/textbutton"]:nth(2)',
    ]);

    final locator = cockpitReadDevLocator(
      arguments,
      selector: arguments.rest.single,
    );

    expect(
      locator,
      const CockpitLocator(
        cockpitId: 'save-button',
        key: 'save-key',
        text: 'Save',
        tooltip: 'Save changes',
        type: 'TextButton',
        route: '/editor',
        path: '/editor/dialog/textbutton',
        index: 1,
        ancestor: CockpitLocator(type: 'Confirm'),
      ),
    );
  });

  test('dev requires one target selector', () {
    final runner = CockpitCommandRunner(
      runtime: CockpitCliRuntime(
        stdoutSink: StringBuffer(),
        stderrSink: StringBuffer(),
      ),
    );
    final tap = runner.commands['dev']!.subcommands['tap']!;
    final arguments = tap.argParser.parse(const <String>[]);

    expect(
      () => cockpitReadDevLocator(arguments, selector: null),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          'Target is required.',
        ),
      ),
    );
  });

  test('dev gesture commands expose compact production timing controls', () {
    final runner = CockpitCommandRunner(
      runtime: CockpitCliRuntime(
        stdoutSink: StringBuffer(),
        stderrSink: StringBuffer(),
      ),
    );
    final dev = runner.commands['dev']!;

    final drag = dev.subcommands['drag']!.argParser.parse(const <String>[
      'Canvas',
      '--dx',
      '120',
      '--dy',
      '-20',
      '--duration',
      '300ms',
      '--hold',
      '600ms',
      '--moves',
      '12',
      '--at',
      '40,80',
    ]);
    expect(drag.rest, <String>['Canvas']);
    expect(drag.option('duration'), '300ms');
    expect(drag.option('hold'), '600ms');
    expect(drag.option('moves'), '12');
    expect(drag.option('at'), '40,80');

    final reorder = dev.subcommands['drag']!.argParser.parse(const <String>[
      'Drag Third',
      '--to',
      'Drop First',
      '--place',
      'before',
      '--axis',
      'vertical',
    ]);
    expect(reorder.rest, <String>['Drag Third']);
    expect(reorder.option('to'), 'Drop First');
    expect(reorder.option('place'), 'before');
    expect(reorder.option('axis'), 'vertical');

    final multi = dev.subcommands['multi']!.argParser.parse(const <String>[
      'Canvas',
      '--sequence',
      '{steps:[{pointer:1 phase:down atMs:0 dx:-20 dy:0} '
          '{pointer:2 phase:down atMs:0 dx:20 dy:0} '
          '{pointer:1 phase:up atMs:100 dx:-40 dy:0} '
          '{pointer:2 phase:up atMs:100 dx:40 dy:0}]}',
    ]);
    expect(multi.rest, <String>['Canvas']);
    expect(multi.option('sequence'), contains('pointer:2'));

    final wheel = dev.subcommands['wheel']!.argParser.parse(const <String>[
      'List',
      '--dx',
      '12',
      '--dy',
      '120',
      '--steps',
      '3',
      '--interval',
      '40ms',
      '--device',
      'trackpad',
      '--at',
      '40,80',
    ]);
    expect(wheel.rest, <String>['List']);
    expect(wheel.option('dx'), '12');
    expect(wheel.option('dy'), '120');
    expect(wheel.option('steps'), '3');
    expect(wheel.option('interval'), '40ms');
    expect(wheel.option('device'), 'trackpad');
    expect(wheel.option('at'), '40,80');

    final coordinateTap = dev.subcommands['tap']!.argParser.parse(
      const <String>['--at', '40,80', '--device', 'mouse'],
    );
    expect(coordinateTap.rest, isEmpty);
    expect(coordinateTap.option('at'), '40,80');
    expect(coordinateTap.option('device'), 'mouse');
  });

  test('dev rejects invalid task flags before resolving a session', () async {
    final stderr = StringBuffer();
    final runner = CockpitCommandRunner(
      runtime: CockpitCliRuntime(
        stdoutSink: StringBuffer(),
        stderrSink: stderr,
      ),
    );

    final exitCode = await runner.run(const <String>[
      'dev',
      'wait',
      '--quiet',
      '49ms',
      '--format',
      'json',
    ]);

    expect(exitCode, cockpitDataExitCode);
    final error = jsonDecode(stderr.toString()) as Map<String, Object?>;
    expect((error['error']! as Map<String, Object?>)['code'], 'invalidInput');
  });

  test('dev open rejects a relative URI before resolving a session', () async {
    final stderr = StringBuffer();
    final runner = CockpitCommandRunner(
      runtime: CockpitCliRuntime(
        stdoutSink: StringBuffer(),
        stderrSink: stderr,
      ),
    );

    final exitCode = await runner.run(const <String>[
      'dev',
      'open',
      '/tasks/42',
      '--format',
      'json',
    ]);

    expect(exitCode, cockpitDataExitCode);
    final error = jsonDecode(stderr.toString()) as Map<String, Object?>;
    expect((error['error']! as Map<String, Object?>)['code'], 'invalidInput');
    expect(stderr.toString(), contains('include a scheme'));
  });

  test('dev network rejects body retrieval without a request ID', () async {
    final stderr = StringBuffer();
    final runner = CockpitCommandRunner(
      runtime: CockpitCliRuntime(
        stdoutSink: StringBuffer(),
        stderrSink: stderr,
      ),
    );

    final exitCode = await runner.run(const <String>[
      'dev',
      'network',
      '--body',
      'response',
      '--format',
      'json',
    ]);

    expect(exitCode, cockpitDataExitCode);
    final error = jsonDecode(stderr.toString()) as Map<String, Object?>;
    expect((error['error']! as Map<String, Object?>)['code'], 'invalidInput');
    expect(stderr.toString(), contains('--body requires a request ID'));
  });

  test(
    'dev app-action rejects invalid arguments before resolving a session',
    () async {
      Future<String> runAction(List<String> arguments) async {
        final stderr = StringBuffer();
        final runner = CockpitCommandRunner(
          runtime: CockpitCliRuntime(
            stdoutSink: StringBuffer(),
            stderrSink: stderr,
          ),
        );
        final exitCode = await runner.run(<String>[
          'dev',
          'app-action',
          ...arguments,
          '--format',
          'json',
        ]);
        expect(exitCode, cockpitDataExitCode);
        expect(
          (jsonDecode(stderr.toString()) as Map<String, Object?>)['error']!
              as Map<String, Object?>,
          containsPair('code', 'invalidInput'),
        );
        return stderr.toString();
      }

      expect(await runAction(const <String>[]), contains('requires an action'));
      expect(
        await runAction(const <String>['setLocale', 'locale']),
        contains('KEY=VALUE'),
      );
      expect(
        await runAction(const <String>['setLocale', '{"locale":"zh"}', 'x=1']),
        contains('only app-action argument'),
      );
      expect(
        await runAction(const <String>['setLocale', '["zh"]']),
        contains('KEY=VALUE'),
      );
    },
  );

  test('dev app-action parses key=value and JSON argument forms', () {
    expect(cockpitParseAppActionArguments(const <String>[]), isNull);
    expect(
      cockpitParseAppActionArguments(const <String>[
        'locale=zh_Hant_TW',
        'dark=true',
        'scale=1.5',
        'count=3',
        'nothing=null',
      ]),
      <String, Object?>{
        'locale': 'zh_Hant_TW',
        'dark': true,
        'scale': 1.5,
        'count': 3,
        'nothing': null,
      },
    );
    expect(
      cockpitParseAppActionArguments(const <String>[
        '{"locale":"zh_Hant_TW","nested":{"k":[1,2]},"dark":false}',
      ]),
      <String, Object?>{
        'locale': 'zh_Hant_TW',
        'nested': <String, Object?>{
          'k': <Object?>[1, 2],
        },
        'dark': false,
      },
    );
    expect(
      cockpitParseAppActionArguments(const <String>[
        'palette={"primary":"#2196F3"}',
      ]),
      <String, Object?>{
        'palette': <String, Object?>{'primary': '#2196F3'},
      },
    );
    expect(
      cockpitParseAppActionArguments(const <String>['label=0042']),
      <String, Object?>{'label': '0042'},
      reason: 'leading zeros stay strings, not JSON numbers',
    );
    expect(
      () => cockpitParseAppActionArguments(const <String>[
        '{"locale":"zh"}',
        'x=1',
      ]),
      throwsFormatException,
    );
    expect(
      () => cockpitParseAppActionArguments(const <String>[
        '{"locale":"zh"',
        'x=1',
      ]),
      throwsFormatException,
    );
    expect(
      () => cockpitParseAppActionArguments(const <String>['a=1', 'a=2']),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('"a" was passed twice'),
        ),
      ),
    );
    expect(
      () => cockpitParseAppActionArguments(const <String>['=1']),
      throwsFormatException,
    );
  });

  test('dev describe-app rejects positional arguments', () async {
    final stderr = StringBuffer();
    final runner = CockpitCommandRunner(
      runtime: CockpitCliRuntime(
        stdoutSink: StringBuffer(),
        stderrSink: stderr,
      ),
    );

    final exitCode = await runner.run(const <String>[
      'dev',
      'describe-app',
      'extra',
      '--format',
      'json',
    ]);

    expect(exitCode, cockpitDataExitCode);
    final error = jsonDecode(stderr.toString()) as Map<String, Object?>;
    expect((error['error']! as Map<String, Object?>)['code'], 'invalidInput');
    expect(stderr.toString(), contains('takes no arguments'));
  });

  test('session state errors remain actionable without a daemon', () async {
    final stderr = StringBuffer();
    final runner = CockpitCommandRunner(
      runtime: CockpitCliRuntime(
        sessionHandleStoreProvider: () async =>
            throw const CockpitStorageException(
              code: 'storageCorrupt',
              path: '/tmp/cli-sessions.json',
              diagnostic: 'Unsupported CLI session schemaVersion.',
            ),
        stdoutSink: StringBuffer(),
        stderrSink: stderr,
      ),
    );

    final exitCode = await runner.run(const <String>[
      'session',
      'list',
      '--format',
      'json',
    ]);

    expect(exitCode, cockpitNoInputExitCode);
    final error = jsonDecode(stderr.toString()) as Map<String, Object?>;
    expect((error['error']! as Map<String, Object?>)['code'], 'storageCorrupt');
    expect(
      stderr.toString(),
      contains('Unsupported CLI session schemaVersion'),
    );
    expect(stderr.toString(), isNot(contains('internalError')));
  });

  test(
    'dev locator search is UI-only and returns shortest stable locators',
    () {
      final result = cockpitBuildUiLocatorMatchesFromOutput(<String, Object?>{
        'snapshot': <String, Object?>{
          'visibleTargets': <Object?>[
            <String, Object?>{
              'registrationId': 'internal-tooltip',
              'text': 'Documents',
              'tooltip': 'Documents',
              'typeName': 'Tooltip',
              'routeName': '/',
              'supportedCommands': <Object?>['tap'],
              'ancestors': const <Object?>[],
            },
            <String, Object?>{
              'registrationId': 'internal-text',
              'text': 'Documents',
              'typeName': 'RichText',
              'routeName': '/',
              'supportedCommands': const <Object?>[],
              'ancestors': const <Object?>[],
            },
            <String, Object?>{
              'registrationId': 'internal-id',
              'cockpitId': 'documents.nav',
              'text': 'Open documents',
              'typeName': 'IconButton',
              'routeName': '/',
              'supportedCommands': <Object?>['tap'],
              'ancestors': const <Object?>[],
            },
          ],
          'network': <String, Object?>{
            'entries': <Object?>[
              <String, Object?>{
                'uri': '/documents',
                'sha256': 'must-not-escape',
                'responseBodyPreview': 'Documents secret body',
              },
            ],
          },
        },
      }, 'Documents');

      expect(result['count'], 3);
      final matches = (result['matches']! as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(matches[0]['sel'], 'btn["Documents"]');
      expect(matches[0]['can'], 'tap');
      expect(matches[1]['sel'], 'text["Documents"]');
      expect(matches[2]['sel'], '#documents.nav');
      expect(matches[2]['label'], 'Open documents');
      final encoded = jsonEncode(result);
      expect(encoded, isNot(contains('network')));
      expect(encoded, isNot(contains('sha256')));
      expect(encoded, isNot(contains('registrationId')));
      expect(encoded, isNot(contains('internal-')));
      expect(encoded, isNot(contains('path')));
    },
  );

  test(
    'dev locator miss returns bounded mounted context from one snapshot',
    () {
      final result = cockpitBuildUiLocatorMatchesFromOutput(<String, Object?>{
        'snapshot': <String, Object?>{
          'route': '/upgrade',
          'visibleTargets': <Object?>[
            for (var index = 0; index < 6; index += 1)
              <String, Object?>{
                'registrationId': 'action-$index',
                'cockpitId': 'action-$index',
                'text': 'Action $index',
                'typeName': 'FilledButton',
                'routeName': '/upgrade',
                'supportedCommands': <Object?>['tap'],
                'ancestors': const <Object?>[],
              },
          ],
        },
      }, 'Missing target');

      expect(result['count'], 0);
      expect(result['matches'], isEmpty);
      expect(result['route'], '/upgrade');
      final mounted = (result['mounted']! as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(mounted, hasLength(4));
      expect(mounted, everyElement(containsPair('can', 'tap')));
      expect(jsonEncode(result), isNot(contains('registrationId')));
    },
  );

  test('dev locator hit omits mounted fallback context', () {
    final result = cockpitBuildUiLocatorMatchesFromOutput(<String, Object?>{
      'snapshot': <String, Object?>{
        'route': '/edit',
        'visibleTargets': <Object?>[
          <String, Object?>{
            'registrationId': 'save',
            'cockpitId': 'save',
            'text': 'Save',
            'typeName': 'FilledButton',
            'routeName': '/edit',
            'supportedCommands': <Object?>['tap'],
            'ancestors': const <Object?>[],
          },
        ],
      },
    }, 'Save');

    expect(result['count'], 1);
    expect(result, isNot(contains('route')));
    expect(result, isNot(contains('mounted')));
  });

  test('dev target index returns only compact actionable selectors', () {
    final result = cockpitBuildUiTargetIndexFromOutput(<String, Object?>{
      'snapshot': <String, Object?>{
        'route': '/edit',
        'visibleTargets': <Object?>[
          <String, Object?>{
            'registrationId': 'internal-save',
            'cockpitId': 'save',
            'text': 'Save',
            'typeName': 'FilledButton',
            'routeName': '/edit',
            'supportedCommands': <Object?>['tap'],
            'ancestors': const <Object?>[],
          },
          <String, Object?>{
            'registrationId': 'internal-title',
            'keyValue': 'title',
            'text': 'Title',
            'typeName': 'TextField',
            'routeName': '/edit',
            'supportedCommands': <Object?>['enterText', 'sendKeyEvent'],
            'ancestors': const <Object?>[],
          },
        ],
        'network': <String, Object?>{
          'entries': <Object?>[
            <String, Object?>{'sha256': 'must-not-escape'},
          ],
        },
      },
    });

    expect(result['route'], '/edit');
    expect(result['count'], 2);
    final targets = (result['targets']! as List<Object?>)
        .cast<Map<String, Object?>>();
    expect(targets.map((target) => target['label']), <Object?>[
      'Save',
      'Title',
    ]);
    expect(targets.map((target) => target['can']), <Object?>['tap', 'type']);
    expect(
      targets.map((target) => target['sel']),
      everyElement(matches(RegExp(r'^:[a-z0-9]{6,}$'))),
    );
    final encoded = jsonEncode(result);
    expect(encoded, isNot(contains('registrationId')));
    expect(encoded, isNot(contains('sha256')));
    expect(encoded, isNot(contains('network')));
  });

  test('dev target index returns controls in visual order with state', () {
    Map<String, Object?> target({
      required String id,
      required String text,
      required double dy,
      List<Object?> commands = const <Object?>[],
      Map<String, Object?>? control,
      String type = 'FilledButton',
    }) => <String, Object?>{
      'registrationId': id,
      'cockpitId': id,
      'text': text,
      'typeName': type,
      'routeName': '/dashboard',
      'supportedCommands': commands,
      'control': ?control,
      'ancestors': const <Object?>[],
      'layout': <String, Object?>{
        'dx': 20,
        'dy': dy,
        'width': 120,
        'height': 40,
      },
    };

    final result = cockpitBuildUiTargetIndexFromOutput(<String, Object?>{
      'snapshot': <String, Object?>{
        'route': '/dashboard',
        'visibleTargets': <Object?>[
          target(
            id: 'sidebar',
            text: 'Sidebar',
            dy: 100,
            commands: <Object?>['tap'],
          ),
          target(
            id: 'refresh',
            text: 'Refresh',
            dy: 10,
            commands: <Object?>['tap'],
          ),
          target(
            id: 'submit',
            text: 'Submit',
            dy: 60,
            control: <String, Object?>{'enabled': false},
          ),
          target(id: 'heading', text: 'Overview', dy: 0, type: 'Text'),
          target(
            id: 'status-only',
            text: 'Ready',
            dy: 120,
            control: <String, Object?>{},
            type: 'Semantics',
          ),
          target(
            id: 'readout',
            text: '46',
            dy: 140,
            control: <String, Object?>{'readOnly': true, 'value': '46'},
            type: 'EditableText',
          ),
        ],
      },
    });

    expect(result['count'], 6);
    final targets = (result['targets']! as List<Object?>)
        .cast<Map<String, Object?>>();
    expect(targets.map((target) => target['label'] ?? target['sel']), <Object?>[
      'Overview',
      'Refresh',
      'Submit',
      'Sidebar',
      'Ready',
      '46',
    ]);
    expect(targets[1]['can'], 'tap');
    expect(targets[2]['state'], 'disabled');
    expect(targets[1]['sel'].toString().startsWith(':'), isTrue);
    // Passive text rows use durable selectors, not transient refs.
    expect(targets[0]['sel'], '#heading');
  });

  test('dev target index includes a complete ordinary screen by default', () {
    final result = cockpitBuildUiTargetIndexFromOutput(<String, Object?>{
      'snapshot': <String, Object?>{
        'route': '/many',
        'visibleTargets': <Object?>[
          for (var index = 0; index < 40; index += 1)
            <String, Object?>{
              'registrationId': 'action-$index',
              'cockpitId': 'action-$index',
              'text': 'Action $index',
              'typeName': 'TextButton',
              'routeName': '/many',
              'supportedCommands': <Object?>['tap'],
              'ancestors': const <Object?>[],
              'layout': <String, Object?>{
                'dx': 20,
                'dy': index * 44,
                'width': 120,
                'height': 40,
              },
            },
        ],
      },
    });

    expect(result['count'], 40);
    expect(result['targets'], hasLength(40));
    expect(result, isNot(contains('more')));
  });

  test('dev target index ignores unrelated truncated diagnostic detail', () {
    final result = cockpitBuildUiTargetIndexFromOutput(<String, Object?>{
      'snapshot': <String, Object?>{
        'truncated': true,
        'summary': <String, Object?>{'visibleTargetCount': 1},
        'visibleTargets': <Object?>[
          <String, Object?>{
            'registrationId': 'save',
            'text': 'Save',
            'typeName': 'TextButton',
            'routeName': '/',
            'supportedCommands': <Object?>['tap'],
            'ancestors': const <Object?>[],
          },
        ],
      },
    });

    expect(result, isNot(contains('partial')));
  });

  test('dev target index reports partial when the snapshot itself was cut', () {
    final result = cockpitBuildUiTargetIndexFromOutput(<String, Object?>{
      'snapshot': <String, Object?>{
        'summary': <String, Object?>{'visibleTargetCount': 200},
        'visibleTargets': <Object?>[
          <String, Object?>{
            'registrationId': 'refresh',
            'text': 'Refresh',
            'typeName': 'IconButton',
            'routeName': '/',
            'supportedCommands': <Object?>['tap'],
            'ancestors': const <Object?>[],
          },
          <String, Object?>{
            'registrationId': 'heading',
            'text': 'Overview',
            'typeName': 'Text',
            'routeName': '/',
            'supportedCommands': const <Object?>[],
            'ancestors': const <Object?>[],
          },
        ],
      },
    });

    // The index now includes the passive heading, and the summary count
    // proves the transport truncated the snapshot, so the projection says
    // partial instead of silently claiming completeness.
    expect(result['count'], 2);
    expect(result['partial'], isTrue);
  });

  test('dev target index exposes every direct task action', () {
    final result = cockpitBuildUiTargetIndexFromOutput(<String, Object?>{
      'snapshot': <String, Object?>{
        'visibleTargets': <Object?>[
          <String, Object?>{
            'registrationId': 'advanced-control',
            'text': 'Volume',
            'typeName': 'Slider',
            'routeName': '/',
            'supportedCommands': <Object?>[
              'tap',
              'longPress',
              'doubleTap',
              'increase',
              'decrease',
              'dismiss',
              'showOnScreen',
            ],
            'ancestors': const <Object?>[],
          },
        ],
      },
    });

    final target =
        (result['targets']! as List<Object?>).single as Map<String, Object?>;
    expect(target['can'], 'tap|hold|double|inc|dec|dismiss|scroll');
  });

  test('dev locator search can return a semantic ID selector', () {
    final result = cockpitBuildUiLocatorMatchesFromOutput(<String, Object?>{
      'snapshot': <String, Object?>{
        'visibleTargets': <Object?>[
          <String, Object?>{
            'registrationId': 'internal',
            'semanticId': 'checkout.submit',
            'typeName': 'GestureDetector',
            'routeName': '/checkout',
            'supportedCommands': <Object?>['tap', 'longPress'],
            'ancestors': const <Object?>[],
          },
        ],
      },
    }, 'checkout.submit');

    expect(result['matches'], <Object?>[
      <String, Object?>{
        'sel': '[sem="checkout.submit"]',
        'can': 'tap|hold',
        'tap': 'control',
      },
    ]);
  });

  test('dev locator search marks a mounted clipped target as offscreen', () {
    final result = cockpitBuildUiLocatorMatchesFromOutput(<String, Object?>{
      'snapshot': <String, Object?>{
        'visibleTargets': <Object?>[
          <String, Object?>{
            'registrationId': 'open-command-lab',
            'keyValue': 'settings-open-command-lab',
            'text': 'Open command lab',
            'typeName': 'FilledButton',
            'routeName': '/settings',
            'visible': false,
            'supportedCommands': <Object?>['tap'],
            'ancestors': const <Object?>[],
          },
        ],
      },
    }, '@settings-open-command-lab');

    expect(result['matches'], <Object?>[
      <String, Object?>{
        'sel': '@settings-open-command-lab',
        'label': 'Open command lab',
        'can': 'tap',
        'state': 'offscreen',
        'tap': 'control',
      },
    ]);
  });

  test('dev locator search prefers native keys over copied identities', () {
    final result = cockpitBuildUiLocatorMatchesFromOutput(<String, Object?>{
      'snapshot': <String, Object?>{
        'summary': <String, Object?>{'visibleTargetCount': 1},
        'visibleTargets': <Object?>[
          <String, Object?>{
            'registrationId': 'native.editor.textfield.task-title.1',
            'cockpitId': 'task-title-field',
            'keyValue': 'task-title-field',
            'text': 'Task title',
            'typeName': 'TextField',
            'routeName': '/editor',
            'supportedCommands': <Object?>['tap', 'enterText'],
            'ancestors': <Object?>[],
          },
        ],
      },
    }, 'Task title');

    expect(result['matches'], <Object?>[
      <String, Object?>{
        'sel': '@task-title-field',
        'label': 'Task title',
        'can': 'tap|type',
        'tap': 'control',
      },
    ]);
  });

  test('dev inspect preserves a verified explicit selector', () {
    final result = cockpitBuildUiLocatorMatchesFromOutput(<String, Object?>{
      'snapshot': <String, Object?>{
        'summary': <String, Object?>{'visibleTargetCount': 3},
        'visibleTargets': <Object?>[
          <String, Object?>{
            'registrationId': 'native.editor.textfield.task-title.1',
            'keyValue': 'task-title-field',
            'text': 'Task title',
            'typeName': 'TextField',
            'routeName': '/editor',
            'supportedCommands': <Object?>['tap', 'enterText'],
            'ancestors': <Object?>[],
          },
          <String, Object?>{
            'registrationId': 'native.editor.textfield.task-body.1',
            'keyValue': 'task-body-field',
            'text': 'Task body',
            'typeName': 'TextField',
            'routeName': '/editor',
            'supportedCommands': <Object?>['tap', 'enterText'],
            'ancestors': <Object?>[],
          },
          <String, Object?>{
            'registrationId': 'native.settings.textfield.task-title.1',
            'keyValue': 'task-title-field',
            'text': 'Task title',
            'typeName': 'TextField',
            'routeName': '/settings',
            'supportedCommands': <Object?>['tap', 'enterText'],
            'ancestors': <Object?>[],
          },
        ],
      },
    }, 'TextField@task-title-field[route="/editor"]');

    expect(result['count'], 1);
    expect(result['matches'], <Object?>[
      <String, Object?>{
        'sel': 'TextField@task-title-field[route="/editor"]',
        'label': 'Task title',
        'can': 'tap|type',
        'tap': 'control',
      },
    ]);
  });

  test('dev locator search reports partial only when matches are omitted', () {
    Map<String, Object?> snapshot({
      required int count,
      bool truncated = false,
    }) => <String, Object?>{
      'snapshot': <String, Object?>{
        'truncated': truncated,
        'summary': <String, Object?>{'visibleTargetCount': count},
        'visibleTargets': <Object?>[
          <String, Object?>{
            'registrationId': 'save',
            'text': 'Save',
            'typeName': 'TextButton',
            'routeName': '/',
            'supportedCommands': <Object?>['tap'],
            'ancestors': <Object?>[],
          },
        ],
      },
    };

    final complete = cockpitBuildUiLocatorMatchesFromOutput(
      snapshot(count: 1, truncated: true),
      'Save',
    );
    final incomplete = cockpitBuildUiLocatorMatchesFromOutput(
      snapshot(count: 2),
      'Save',
    );

    expect(complete, isNot(contains('partial')));
    expect(incomplete['partial'], isTrue);
  });

  test('dev locator search uses ancestor and deterministic index last', () {
    Map<String, Object?> target(String registrationId, double dy) =>
        <String, Object?>{
          'registrationId': registrationId,
          'text': 'Continue',
          'typeName': 'TextButton',
          'routeName': '/',
          'supportedCommands': <Object?>['tap'],
          'ancestors': <Object?>[
            <String, Object?>{'typeName': 'Dialog'},
          ],
          'layout': <String, Object?>{
            'dx': 10,
            'dy': dy,
            'width': 100,
            'height': 40,
          },
        };

    final indexed = cockpitBuildUiLocatorMatchesFromOutput(<String, Object?>{
      'snapshot': <String, Object?>{
        'visibleTargets': <Object?>[target('second', 80), target('first', 20)],
      },
    }, 'Continue');
    final indexedSelectors = (indexed['matches']! as List<Object?>)
        .cast<Map<String, Object?>>()
        .map((match) => match['sel']! as String)
        .toList();
    expect(
      indexedSelectors,
      containsAll(<String>['["Continue"]:nth(1)', '["Continue"]:nth(2)']),
    );

    final scoped = cockpitBuildUiLocatorMatchesFromOutput(<String, Object?>{
      'snapshot': <String, Object?>{
        'visibleTargets': <Object?>[
          target('dialog', 20),
          <String, Object?>{
            ...target('sidebar', 80),
            'ancestors': <Object?>[
              <String, Object?>{'typeName': 'Sidebar'},
            ],
          },
        ],
      },
    }, 'Continue');
    final scopedSelectors = (scoped['matches']! as List<Object?>)
        .cast<Map<String, Object?>>()
        .map((match) => match['sel']! as String)
        .toList();
    expect(scopedSelectors, contains('Dialog >> Continue'));
    expect(scopedSelectors, contains('Sidebar >> Continue'));
  });

  test(
    'dev locator advice uses nested structural scopes for layered targets',
    () {
      Map<String, Object?> target({
        required String registrationId,
        required List<String> scopes,
      }) => <String, Object?>{
        'registrationId': registrationId,
        'text': 'Buy',
        'typeName': 'TextButton',
        'routeName': '/market',
        'supportedCommands': <Object?>['tap'],
        'ancestors': scopes
            .map(
              (typeName) => <String, Object?>{
                'typeName': typeName,
                'routeName': '/market',
              },
            )
            .toList(growable: false),
      };

      final result = cockpitBuildUiLocatorMatchesFromOutput(<String, Object?>{
        'snapshot': <String, Object?>{
          'visibleTargets': <Object?>[
            target(
              registrationId: 'nested',
              scopes: <String>['Stack', 'Stack'],
            ),
            target(registrationId: 'flat', scopes: <String>['Stack']),
          ],
        },
      }, 'Buy');
      final matches = (result['matches']! as List<Object?>)
          .cast<Map<String, Object?>>();

      expect(matches, hasLength(2));
      expect(
        matches.firstWhere(
          (match) => match['sel']!.toString().contains('Stack >> Stack'),
        )['sel'],
        'Stack >> Stack >> Buy',
      );
    },
  );

  test('dev locator search prefers a stable ancestor over a widget path', () {
    Map<String, Object?> target({
      required String registrationId,
      required String key,
      required String path,
      required String ancestorKey,
    }) => <String, Object?>{
      'registrationId': registrationId,
      'keyValue': key,
      'text': 'Open',
      'typeName': 'TextButton',
      'path': path,
      'routeName': '/tasks',
      'supportedCommands': <Object?>['tap'],
      'ancestors': <Object?>[
        <String, Object?>{
          'typeName': 'Card',
          'cockpitId': ancestorKey,
          'keyValue': ancestorKey,
          'routeName': '/tasks',
          'path': '/scaffold/listview/card',
        },
      ],
    };

    final result = cockpitBuildUiLocatorMatchesFromOutput(<String, Object?>{
      'snapshot': <String, Object?>{
        'visibleTargets': <Object?>[
          target(
            registrationId: 'first',
            key: 'open',
            path: '/scaffold/listview/card/textbutton',
            ancestorKey: 'task-a',
          ),
          target(
            registrationId: 'second',
            key: 'open',
            path: '/scaffold/listview/card/textbutton',
            ancestorKey: 'task-b',
          ),
        ],
      },
    }, 'Open');

    expect(result['matches'], <Object?>[
      <String, Object?>{
        'sel': '@task-a >> @open',
        'label': 'Open',
        'can': 'tap',
        'tap': 'control',
      },
      <String, Object?>{
        'sel': '@task-b >> @open',
        'label': 'Open',
        'can': 'tap',
        'tap': 'control',
      },
    ]);
  });

  test('dev locator search combines ancestor conditions before path', () {
    Map<String, Object?> target({
      required String registrationId,
      required String section,
      required String route,
      required String path,
    }) => <String, Object?>{
      'registrationId': registrationId,
      'text': 'Continue',
      'typeName': 'TextButton',
      'path': path,
      'routeName': route,
      'supportedCommands': <Object?>['tap'],
      'ancestors': <Object?>[
        <String, Object?>{
          'typeName': 'Card',
          'textPreview': section,
          'routeName': route,
          'path': '/scaffold/listview/card',
        },
      ],
    };

    final result = cockpitBuildUiLocatorMatchesFromOutput(<String, Object?>{
      'snapshot': <String, Object?>{
        'visibleTargets': <Object?>[
          target(
            registrationId: 'first',
            section: 'Billing',
            route: '/settings',
            path: '/scaffold/listview/card/textbutton',
          ),
          target(
            registrationId: 'second',
            section: 'Profile',
            route: '/settings',
            path: '/scaffold/listview/card/textbutton',
          ),
        ],
      },
    }, 'Continue');

    final selectors = (result['matches']! as List<Object?>)
        .cast<Map<String, Object?>>()
        .map((match) => match['sel'])
        .toList(growable: false);
    expect(selectors, <Object?>[
      '["Billing"] >> Continue',
      '["Profile"] >> Continue',
    ]);
    expect(selectors, everyElement(isNot(contains('[path='))));
  });

  test('dev locator search uses exact text parts from composite controls', () {
    final result = cockpitBuildUiLocatorMatchesFromOutput(<String, Object?>{
      'snapshot': <String, Object?>{
        'visibleTargets': <Object?>[
          <String, Object?>{
            'registrationId': 'command-item',
            'text': '/inspect Inspect the current project',
            'textParts': <Object?>['/inspect', 'Inspect the current project'],
            'typeName': 'InkWell',
            'routeName': '/',
            'supportedCommands': <Object?>['tap'],
            'ancestors': const <Object?>[],
          },
        ],
      },
    }, '/inspect');

    expect(result['count'], 1);
    expect(result['matches'], <Object?>[
      <String, Object?>{'sel': '/inspect', 'can': 'tap', 'tap': 'control'},
    ]);
  });

  test('dev target index omits aggregated descendant text labels', () {
    final result = cockpitBuildUiTargetIndexFromOutput(<String, Object?>{
      'snapshot': <String, Object?>{
        'route': '/inbox',
        'visibleTargets': <Object?>[
          <String, Object?>{
            'registrationId': 'task-row',
            'semanticId': 'Open task Selector proof',
            'text':
                'Complete task Selector proof Open task Selector proof '
                'MEDIUM Pending sync Selector proof Open for notes, due date, '
                'and next actions. Open',
            'textParts': <Object?>['MEDIUM', 'Pending sync'],
            'typeName': 'Wrap',
            'routeName': '/inbox',
            'supportedCommands': <Object?>['tap'],
            'ancestors': const <Object?>[],
          },
        ],
      },
    });

    final target =
        (result['targets']! as List<Object?>).single as Map<String, Object?>;
    expect(target['sel'], matches(RegExp(r'^:[a-z0-9]+$')));
    expect(target['label'], 'Open task Selector proof');
    expect(target['can'], 'tap');
    expect(jsonEncode(target), isNot(contains('Complete task')));
  });

  test('dev inspect collapses an identityless text duplicate in one row', () {
    Map<String, Object?> target({
      required String registrationId,
      required String type,
      required double dx,
      required double dy,
      required double width,
      required double height,
      String? semanticId,
    }) => <String, Object?>{
      'registrationId': registrationId,
      'semanticId': ?semanticId,
      'text':
          'Complete task Selector proof Open task Selector proof MEDIUM '
          'Pending sync Selector proof Open for notes, due date, and next '
          'actions. Open',
      'textParts': type == 'Text'
          ? <Object?>['Open']
          : <Object?>['MEDIUM', 'Pending sync'],
      'typeName': type,
      'routeName': '/inbox',
      'scrollablePath': '/list',
      'supportedCommands': <Object?>['tap', 'longPress'],
      'ancestors': const <Object?>[],
      'layout': <String, Object?>{
        'dx': dx,
        'dy': dy,
        'width': width,
        'height': height,
      },
    };

    final result = cockpitBuildUiLocatorMatchesFromOutput(<String, Object?>{
      'snapshot': <String, Object?>{
        'visibleTargets': <Object?>[
          target(
            registrationId: 'task-row',
            type: 'Wrap',
            semanticId: 'Open task Selector proof',
            dx: 93,
            dy: 822,
            width: 161,
            height: 28,
          ),
          target(
            registrationId: 'open-label',
            type: 'Text',
            dx: 368,
            dy: 827,
            width: 34,
            height: 16,
          ),
        ],
      },
    }, 'Selector proof');

    expect(result['count'], 1);
    expect(result['matches'], <Object?>[
      <String, Object?>{
        'sel': '[sem="Open task Selector proof"]',
        'can': 'tap|hold',
        'tap': 'control',
      },
    ]);
  });

  test('dev inspect folds a text proxy into a stable action superset', () {
    Map<String, Object?> target({
      required String registrationId,
      required String type,
      required double dx,
      required double dy,
      required double width,
      required double height,
      required List<Object?> commands,
      String? semanticId,
    }) => <String, Object?>{
      'registrationId': registrationId,
      'semanticId': ?semanticId,
      'text':
          'Complete task Android CLI verification '
          'Open task Android CLI verification MEDIUM Pending sync '
          'Android CLI verification Open',
      'textParts': <Object?>[
        'MEDIUM',
        'Pending sync',
        'Android CLI verification',
      ],
      'typeName': type,
      'routeName': '/inbox',
      'scrollablePath': '/inbox/listview',
      'supportedCommands': commands,
      'ancestors': const <Object?>[],
      'layout': <String, Object?>{
        'dx': dx,
        'dy': dy,
        'width': width,
        'height': height,
      },
    };

    final result = cockpitBuildUiLocatorMatchesFromOutput(<String, Object?>{
      'snapshot': <String, Object?>{
        'visibleTargets': <Object?>[
          target(
            registrationId: 'row',
            type: 'InkWell',
            semanticId: 'Open task Android CLI verification',
            dx: 93,
            dy: 672,
            width: 264,
            height: 134,
            commands: <Object?>['tap', 'longPress', 'doubleTap'],
          ),
          target(
            registrationId: 'label',
            type: 'Text',
            dx: 369,
            dy: 692,
            width: 34,
            height: 16,
            commands: <Object?>['tap', 'longPress'],
          ),
        ],
      },
    }, 'Open');

    expect(result['count'], 1);
    expect(result['matches'], <Object?>[
      <String, Object?>{
        'sel': '[sem="Open task Android CLI verification"]',
        'can': 'tap|hold|double',
        'tap': 'control',
      },
    ]);
  });

  test('dev locator advice preserves exact text case', () {
    Map<String, Object?> target(String registrationId, String text) =>
        <String, Object?>{
          'registrationId': registrationId,
          'text': text,
          'typeName': 'TextButton',
          'routeName': '/',
          'supportedCommands': <Object?>['tap'],
          'ancestors': const <Object?>[],
        };

    final result = cockpitBuildUiLocatorMatchesFromOutput(<String, Object?>{
      'snapshot': <String, Object?>{
        'visibleTargets': <Object?>[
          target('upper', 'Save'),
          target('lower', 'save'),
        ],
      },
    }, 'save');
    final selectors = (result['matches']! as List<Object?>)
        .cast<Map<String, Object?>>()
        .map((match) => match['sel'])
        .toList(growable: false);

    expect(selectors, containsAll(<String>['Save', 'save']));
  });

  test('dev locator search does not recall every target from its route', () {
    final result = cockpitBuildUiLocatorMatchesFromOutput(<String, Object?>{
      'snapshot': <String, Object?>{
        'visibleTargets': <Object?>[
          <String, Object?>{
            'registrationId': 'inbox-title',
            'text': 'Inbox',
            'typeName': 'RichText',
            'routeName': '/inbox',
            'supportedCommands': const <Object?>[],
            'ancestors': const <Object?>[],
          },
          <String, Object?>{
            'registrationId': 'reset-button',
            'text': 'Reset',
            'typeName': 'TextButton',
            'routeName': '/inbox',
            'supportedCommands': <Object?>['tap'],
            'ancestors': const <Object?>[],
          },
        ],
      },
    }, 'Inbox');

    expect(result['count'], 1);
    expect(result['matches'], <Object?>[
      <String, Object?>{'sel': 'Inbox', 'tap': 'label'},
    ]);
  });

  test('dev locator advice rejects index ordered by internal identity', () {
    Map<String, Object?> target(String registrationId) => <String, Object?>{
      'registrationId': registrationId,
      'text': 'Continue',
      'typeName': 'TextButton',
      'routeName': '/',
      'supportedCommands': <Object?>['tap'],
      'ancestors': const <Object?>[],
      'layout': const <String, Object?>{
        'dx': 10,
        'dy': 20,
        'width': 100,
        'height': 40,
      },
    };

    final result = cockpitBuildUiLocatorMatchesFromOutput(<String, Object?>{
      'snapshot': <String, Object?>{
        'visibleTargets': <Object?>[target('first'), target('second')],
      },
    }, 'Continue');
    final matches = (result['matches']! as List<Object?>)
        .cast<Map<String, Object?>>();

    expect(matches, everyElement(containsPair('ambiguous', true)));
    expect(
      matches.map((match) => match['sel']! as String),
      everyElement(isNot(contains(':nth('))),
    );
  });

  test(
    'dev locator advice uses path only after simpler signals stay equal',
    () {
      Map<String, Object?> target(String registrationId, String path) =>
          <String, Object?>{
            'registrationId': registrationId,
            'text': 'Continue',
            'typeName': 'TextButton',
            'path': path,
            'routeName': '/',
            'supportedCommands': <Object?>['tap'],
            'ancestors': const <Object?>[],
          };

      final result = cockpitBuildUiLocatorMatchesFromOutput(<String, Object?>{
        'snapshot': <String, Object?>{
          'visibleTargets': <Object?>[
            target('first', '/scaffold/sidebar/textbutton'),
            target('second', '/scaffold/dialog/textbutton'),
          ],
        },
      }, 'Continue');
      final selectors = (result['matches']! as List<Object?>)
          .cast<Map<String, Object?>>()
          .map((match) => match['sel']! as String)
          .toList(growable: false);

      expect(
        selectors,
        containsAll(<String>[
          '["Continue"][path="/scaffold/sidebar/textbutton"]',
          '["Continue"][path="/scaffold/dialog/textbutton"]',
        ]),
      );
    },
  );

  test(
    'dev start, describe-app, world capture, and goto expose Wave 2 flags and preserve string query values',
    () async {
      final stdout = StringBuffer();
      final runner = CockpitCommandRunner(
        runtime: CockpitCliRuntime(
          stdoutSink: stdout,
          stderrSink: StringBuffer(),
        ),
      );
      final dev = runner.commands['dev']!;
      expect(
        dev.subcommands['start']!.argParser.options.keys,
        containsAll(const <String>['world', 'wait-device', 'isolated']),
      );
      expect(
        dev.subcommands['describe-app']!.argParser.options.keys,
        contains('namespace'),
      );
      expect(
        dev.subcommands['world']!.argParser.options.keys,
        containsAll(const <String>[
          'exclude-host',
          'include-binary',
          'include-assets',
        ]),
      );

      // Verify dev goto --query preserves string "42" and describe-app forwards --namespace.
      final tempDir = await Directory.systemTemp.createTemp(
        'cockpit-dev-wave2-',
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
      final runtime = CockpitCliRuntime(
        workingDirectory: tempDir.path,
        stdoutSink: stdout,
        stderrSink: StringBuffer(),
        sessionHandleStoreProvider: () async => store,
      );
      final recordedCommands = <CockpitCommand>[];
      final now = DateTime.utc(2026);
      final devRuntime = CockpitDevRuntime(
        runtime,
        operationInvoker: (handle, kind, input) async {
          if (kind == 'command.run') {
            recordedCommands.add(
              CockpitCommand.fromJson(
                Map<String, Object?>.from(
                  input['command']! as Map<Object?, Object?>,
                ),
              ),
            );
          }
          return CockpitOperationResult(
            operationId: 'op-1',
            workspaceId: handle.workspaceId,
            kind: kind,
            lifecycle: CockpitOperationLifecycle.completed,
            outcome: CockpitOperationOutcome.succeeded,
            submittedAt: now,
            startedAt: now,
            finishedAt: now,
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
                : const <String, Object?>{'ok': true},
          );
        },
      );
      final cmdRunner = CommandRunner<int>('cockpit', 'test')
        ..addCommand(cockpitDevGotoCommand(runtime, devRuntime))
        ..addCommand(cockpitDevDescribeAppCommand(runtime, devRuntime));
      expect(
        await cmdRunner.run(const <String>[
          'goto',
          '/orders',
          '--session',
          '1',
          '--query',
          'id=42',
          '--query',
          'flag=true',
          '--mode',
          'push',
        ]),
        cockpitSuccessExitCode,
      );
      expect(recordedCommands.last.commandType, CockpitCommandType.navigate);
      expect(recordedCommands.last.parameters['query'], <String, Object?>{
        'id': '42',
        'flag': 'true',
      });

      expect(
        await cmdRunner.run(const <String>[
          'describe-app',
          '--session',
          '1',
          '--namespace',
          'auth',
          '--namespace',
          'cart',
        ]),
        cockpitSuccessExitCode,
      );
      expect(recordedCommands.last.commandType, CockpitCommandType.describeApp);
      expect(recordedCommands.last.parameters['namespaces'], const <String>[
        'auth',
        'cart',
      ]);

      // Verify compact projectors for inspect-style, routes, goto, and actions.
      const renderer = CockpitCliOutputRenderer();
      Map<String, Object?> compact(String action, Map<String, Object?> state) =>
          jsonDecode(
                renderer.renderJson(
                  command: 'dev.$action',
                  data: <String, Object?>{
                    'ok': true,
                    'action': action,
                    'state': state,
                    'session': '1',
                  },
                  view: CockpitCliOutputView.brief,
                ),
              )
              as Map<String, Object?>;

      expect(
        compact('inspect-style', const <String, Object?>{
          'snapshot': <String, Object?>{
            'viewportWidth': 390,
            'viewportHeight': 844,
            'devicePixelRatio': 3,
            'nodes': <Object?>[
              <String, Object?>{
                'widgetType': 'Text',
                'text': 'Title',
                'extra': 'drop-me',
              },
            ],
          },
        }),
        allOf(
          containsPair('viewportWidth', 390),
          containsPair('nodes', <Object?>[
            <String, Object?>{'widgetType': 'Text', 'text': 'Title'},
          ]),
        ),
      );
      expect(
        compact('routes', const <String, Object?>{
          'actionResult': <String, Object?>{
            'adapter': 'custom',
            'routes': <Object?>['/home', '/orders'],
          },
        }),
        allOf(containsPair('adapter', 'custom'), containsPair('count', 2)),
      );
      expect(
        compact('goto', const <String, Object?>{
          'actionResult': <String, Object?>{
            'navigated': true,
            'path': '/orders',
            'currentRoute': '/orders',
            'query': <String, String>{'id': '42'},
          },
        }),
        allOf(
          containsPair('navigated', true),
          containsPair('currentRoute', '/orders'),
          isNot(contains('query')),
        ),
      );
      expect(
        compact('actions', const <String, Object?>{
          'actionResult': <String, Object?>{
            'actions': <Object?>[
              <String, Object?>{
                'name': 'setLocale',
                'description': 'Switch locale',
                'schema': <String, Object?>{'type': 'object'},
              },
            ],
          },
        }),
        allOf(
          containsPair('count', 1),
          containsPair('actions', <Object?>[
            <String, Object?>{
              'name': 'setLocale',
              'description': 'Switch locale',
            },
          ]),
        ),
      );
    },
  );

  test(
    'dev routes, describe-app, goto preserve paths and inspect-style invokes ui.inspectStyle across brief/more/full',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'cockpit-dev-style-routes-',
      );
      addTearDown(() => tempDir.delete(recursive: true));
      final workspace = await Directory(
        p.join(tempDir.path, 'workspace'),
      ).create();
      final stateRoot = await Directory(p.join(tempDir.path, 'state')).create();
      await Directory(p.join(stateRoot.path, 'producer_artifacts')).create();
      final sanitizer = CockpitWorkerResultSanitizer(
        workspaceRoot: workspace.path,
        registry: CockpitWorkerRuntimeRegistry(
          workspaceId: 'ws-1',
          workspaceRoot: workspace.path,
          stateRoot: stateRoot.path,
          stateStore: CockpitInMemoryWorkerRuntimeStateStore(),
        ),
        artifactRetainer: CockpitWorkerArtifactRetainer(
          stateRoot: stateRoot.path,
          producerRoot: p.join(stateRoot.path, 'producer_artifacts'),
          permissionHardener: const _NoopPermissionHardener(),
          directorySyncer: const _NoopDirectorySyncer(),
        ),
      );
      final store = CockpitCliSessionHandleStore.file(
        path: p.join(tempDir.path, 'sessions.json'),
        permissionHardener: const _NoopPermissionHardener(),
        directorySyncer: const _NoopDirectorySyncer(),
      );
      await store.bindDevelopment(
        checkoutIdentity: 'b' * 64,
        checkoutPath: workspace.path,
        projectPath: workspace.path,
        workspaceId: 'ws-1',
        sessionId: 'sess-1',
        targetId: 'target-1',
        appId: 'app-1',
        entrypoint: 'cockpit/main.dart',
        platform: 'ios',
        deviceId: 'sim-1',
      );
      final invocations = <(String, Map<String, Object?>)>[];
      final now = DateTime.utc(2026);
      final stylePayload = CockpitStyleSnapshot(
        viewportWidth: 390,
        viewportHeight: 844,
        devicePixelRatio: 3,
        totalVisited: 18,
        truncated: false,
        nodes: <CockpitStyleNode>[
          CockpitStyleNode(
            id: 'badge-1',
            widgetType: 'Container',
            key: 'task-detail-readonly-badge',
            rect: CockpitStyleRect(x: 16, y: 120, width: 96, height: 28),
            localPadding: CockpitStyleEdgeInsets(
              left: 8,
              top: 4,
              right: 8,
              bottom: 4,
            ),
            decoration: CockpitStyleDecorationInfo(
              backgroundColor: '#FFE0E7FF',
            ),
            textStyle: CockpitStyleTextInfo(
              textPreview: 'Read only',
              fontSize: 12,
              fontWeight: 600,
              color: '#FF3730A3',
            ),
          ),
        ],
      ).toJson();

      Future<Map<String, Object?>> runCli(List<String> args) async {
        final stdout = StringBuffer();
        final runtime =
            CockpitCliRuntime(
              workingDirectory: workspace.path,
              stdoutSink: stdout,
              stderrSink: StringBuffer(),
              sessionHandleStoreProvider: () async => store,
            )..configureOutput(
              command: 'dev.${args.first}',
              selection: CockpitCliOutputSelection.fromRawArguments(args),
            );
        final dev = CockpitDevRuntime(
          runtime,
          operationInvoker: (handle, kind, input) async {
            invocations.add((kind, input));
            final rawOutput = switch (kind) {
              'session.development.get' => <String, Object?>{
                'sessionId': handle.sessionId,
                'targetId': handle.targetId,
                'appId': handle.appId,
                'status': const <String, Object?>{
                  'state': 'ready',
                  'appReachable': true,
                  'remoteSessionReachable': true,
                },
              },
              'ui.inspectStyle' => stylePayload,
              'command.run' => switch (CockpitCommand.fromJson(
                Map<String, Object?>.from(
                  input['command']! as Map<Object?, Object?>,
                ),
              ).commandType) {
                CockpitCommandType.describeRoutes => const <String, Object?>{
                  'actionResult': <String, Object?>{
                    'adapter': 'goRouter',
                    'currentRoute': '/inbox',
                    'routes': <Object?>[
                      <String, Object?>{
                        'path': '/inbox',
                        'description': 'Main inbox task queue.',
                      },
                      <String, Object?>{
                        'path': '/tasks/:id',
                        'description': 'Task detail route.',
                      },
                    ],
                  },
                },
                CockpitCommandType.describeApp => const <String, Object?>{
                  'appState': <String, Object?>{
                    'routes': <Object?>[
                      <String, Object?>{'path': '/inbox'},
                      <String, Object?>{'path': '/tasks/:id'},
                    ],
                  },
                },
                CockpitCommandType.navigate => const <String, Object?>{
                  'actionResult': <String, Object?>{
                    'navigated': true,
                    'path': '/tasks/detail-preview',
                    'currentRoute': '/tasks/detail-preview',
                  },
                },
                _ => const <String, Object?>{},
              },
              _ => const <String, Object?>{},
            };
            final sanitized = await sanitizer.sanitize(
              rawOutput,
              sessionId: handle.sessionId,
              appId: handle.appId,
              targetId: handle.targetId,
            );
            return CockpitOperationResult(
              operationId: 'op-${invocations.length}',
              workspaceId: handle.workspaceId,
              kind: kind,
              lifecycle: CockpitOperationLifecycle.completed,
              outcome: CockpitOperationOutcome.succeeded,
              submittedAt: now,
              startedAt: now,
              finishedAt: now,
              output: sanitized,
            );
          },
        );
        final runner = CommandRunner<int>('cockpit', 'test')
          ..addCommand(_DevCommandGroup(runtime, dev));
        expect(
          await runner.run(<String>['dev', ...args]),
          cockpitSuccessExitCode,
        );
        return jsonDecode(stdout.toString()) as Map<String, Object?>;
      }

      final routesOutput = await runCli(const <String>[
        'routes',
        '--session',
        '1',
        '--format',
        'json',
        '--view',
        'brief',
      ]);
      expect(routesOutput['routes'], const <Object?>[
        <String, Object?>{
          'path': '/inbox',
          'description': 'Main inbox task queue.',
        },
        <String, Object?>{
          'path': '/tasks/:id',
          'description': 'Task detail route.',
        },
      ]);

      final describeOutput = await runCli(const <String>[
        'describe-app',
        '--session',
        '1',
        '--format',
        'json',
        '--view',
        'brief',
      ]);
      expect(
        (describeOutput['appState']! as Map<String, Object?>)['routes'],
        const <Object?>[
          <String, Object?>{'path': '/inbox'},
          <String, Object?>{'path': '/tasks/:id'},
        ],
      );

      final gotoOutput = await runCli(const <String>[
        'goto',
        '/tasks/detail-preview',
        '--session',
        '1',
        '--format',
        'json',
        '--view',
        'brief',
      ]);
      expect(gotoOutput['path'], '/tasks/detail-preview');

      for (final view in const <String>['brief', 'more', 'full']) {
        invocations.clear();
        final output = await runCli(<String>[
          'inspect-style',
          '[key="task-detail-readonly-badge"]',
          '--max-nodes',
          '10',
          '--session',
          '1',
          '--format',
          'json',
          '--view',
          view,
        ]);
        expect(
          invocations.any((entry) => entry.$1 == 'ui.inspectStyle'),
          isTrue,
          reason: 'view=$view',
        );
        expect(
          invocations.any((entry) => entry.$1 == 'command.run'),
          isFalse,
          reason: 'view=$view',
        );
        final styleCall = invocations.singleWhere(
          (entry) => entry.$1 == 'ui.inspectStyle',
        );
        expect(styleCall.$2['maxNodes'], 10);
        expect(styleCall.$2['selector'], '@task-detail-readonly-badge');

        final styleRoot = view == 'full'
            ? output['state']! as Map<String, Object?>
            : output;
        expect(styleRoot['viewportWidth'], 390);
        expect(styleRoot['viewportHeight'], 844);
        expect(styleRoot.containsKey('partial'), isFalse);
        if (view != 'full') {
          expect(styleRoot['nodeCount'], 1);
        }
        final node =
            (styleRoot['nodes']! as List<Object?>).single!
                as Map<String, Object?>;
        expect(node['widgetType'], 'Container');
        expect(node['key'], 'task-detail-readonly-badge');
        expect(node['rect'], isA<Map<String, Object?>>());
        expect(node['localPadding'], isA<Map<String, Object?>>());
        expect(
          (node['decoration']! as Map<String, Object?>)['backgroundColor'],
          '#FFE0E7FF',
        );
        final textStyle = node['textStyle']! as Map<String, Object?>;
        expect(textStyle['fontSize'], 12);
        expect(textStyle['fontWeight'], 600);
        expect(textStyle['color'], '#FF3730A3');
      }
    },
  );

  test(
    'dev wheel and dev multi return exit 65 on extra positional args, and --version does not hijack subcommands',
    () async {
      final stderr = StringBuffer();
      final stdout = StringBuffer();
      final runner = CockpitCommandRunner(
        runtime: CockpitCliRuntime(
          stdoutSink: stdout,
          stderrSink: stderr,
          clientProvider: () async =>
              throw StateError('Should fail parsing before connecting.'),
        ),
      );

      final wheelExit = await runner.run(const <String>[
        'dev',
        'wheel',
        'List',
        'Extra',
        '--dy',
        '120',
      ]);
      expect(wheelExit, cockpitDataExitCode);
      expect(stderr.toString(), contains('at most one target'));

      stderr.clear();
      final multiExit = await runner.run(const <String>[
        'dev',
        'multi',
        'Canvas',
        'Extra',
        '--sequence',
        '{"steps":[]}',
      ]);
      expect(multiExit, cockpitDataExitCode);
      expect(stderr.toString(), contains('at most one selector'));

      // `cockpit dev type --version` must NOT be intercepted as top-level --version.
      stdout.clear();
      stderr.clear();
      final typeVersionExit = await runner.run(const <String>[
        'dev',
        'type',
        '--version',
      ]);
      expect(typeVersionExit, isNot(cockpitSuccessExitCode));
      expect(stdout.toString(), isEmpty);
      expect(stderr.toString(), isNot(contains('cannot be combined')));
      expect(stderr.toString(), contains('dev type requires'));

      // `cockpit dev type -- --version` passes `--version` through as text
      // without triggering the top-level version interceptor.
      stdout.clear();
      stderr.clear();
      final escapedTypeVersionExit = await runner.run(const <String>[
        'dev',
        'type',
        '--',
        '--version',
      ]);
      expect(escapedTypeVersionExit, isNot(cockpitUsageExitCode));
      expect(stdout.toString(), isEmpty);
      expect(stderr.toString(), isNot(contains('cannot be combined')));

      // Top-level `--version` still prints the version cleanly.
      stdout.clear();
      stderr.clear();
      expect(
        await runner.run(const <String>['--version']),
        cockpitSuccessExitCode,
      );
      expect(stdout.toString().trim(), startsWith('cockpit '));
    },
  );

  test(
    'dev tree brief failure skips locator parsing and --format none writes failure to stderr',
    () async {
      final workDir = await Directory.systemTemp.createTemp(
        'cockpit-dev-tree-fail-',
      );
      addTearDown(() => workDir.delete(recursive: true));
      final stdout = StringBuffer();
      final stderr = StringBuffer();
      final runtime = CockpitCliRuntime(
        workingDirectory: workDir.path,
        stdoutSink: stdout,
        stderrSink: stderr,
        clientProvider: () async =>
            throw StateError('No live client needed for unit test.'),
        sessionHandleStoreProvider: () async =>
            CockpitCliSessionHandleStore.file(
              path: p.join(workDir.path, 'sessions.json'),
              permissionHardener: const _NoopPermissionHardener(),
              directorySyncer: const _NoopDirectorySyncer(),
            ),
      );
      runtime.configureOutput(
        command: 'dev.tree',
        selection: const CockpitCliOutputSelection(
          format: CockpitCliFormat.none,
          view: CockpitCliOutputView.brief,
        ),
      );
      final dev = CockpitDevRuntime(runtime);
      final now = DateTime.utc(2026);
      final exitCode = await dev.writeOperation(
        action: 'tree',
        session: CockpitCliSessionHandle(
          handleId: '1',
          workspaceId: 'ws-1',
          sessionId: 'sess-1',
          updatedAt: now,
        ),
        result: CockpitOperationResult(
          operationId: 'op-fail',
          kind: 'ui.inspect',
          workspaceId: 'ws-1',
          lifecycle: CockpitOperationLifecycle.completed,
          outcome: CockpitOperationOutcome.failed,
          submittedAt: now,
          startedAt: now,
          finishedAt: now,
          failure: CockpitFailure(
            primary: CockpitApiError(
              code: 'sessionUnavailable',
              category: CockpitErrorCategory.application,
              message: 'Session closed mid-call.',
              retryable: false,
              responsibleLayer: CockpitResponsibleLayer.application,
            ),
          ),
        ),
        state: const <String, Object?>{'invalid': true},
        changed: 'none',
      );
      expect(exitCode, cockpitDataExitCode);
      expect(stdout.toString(), isEmpty);
      expect(stderr.toString(), contains('sessionUnavailable'));
      expect(stderr.toString(), contains('Session closed mid-call.'));
    },
  );
}

final class _DevCommandGroup extends Command<int> {
  _DevCommandGroup(CockpitCliRuntime runtime, CockpitDevRuntime dev) {
    addSubcommand(cockpitDevRoutesCommand(runtime, dev));
    addSubcommand(cockpitDevDescribeAppCommand(runtime, dev));
    addSubcommand(cockpitDevGotoCommand(runtime, dev));
    addSubcommand(cockpitDevInspectStyleCommand(runtime, dev));
  }

  @override
  String get name => 'dev';

  @override
  String get description => 'Test dev command group.';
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

File _cockpitPubspecFile() {
  var directory = Directory.current.absolute;
  while (true) {
    for (final candidate in <File>[
      File(p.join(directory.path, 'pubspec.yaml')),
      File(p.join(directory.path, 'packages', 'cockpit', 'pubspec.yaml')),
    ]) {
      if (!candidate.existsSync()) continue;
      final pubspec = loadYaml(candidate.readAsStringSync());
      if (pubspec is YamlMap && pubspec['name'] == 'cockpit') return candidate;
    }
    final parent = directory.parent;
    if (parent.path == directory.path) {
      throw StateError('Unable to locate packages/cockpit/pubspec.yaml.');
    }
    directory = parent;
  }
}

File _cockpitSourceFile(String relativePath) {
  final file = File(p.join(_cockpitPubspecFile().parent.path, relativePath));
  if (!file.existsSync()) {
    throw StateError('Unable to locate cockpit source file: $relativePath');
  }
  return file;
}
