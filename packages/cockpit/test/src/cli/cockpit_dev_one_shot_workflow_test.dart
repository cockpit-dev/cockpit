import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:cockpit/src/cli/cockpit_cli_output.dart';
import 'package:cockpit/src/cli/cockpit_cli_runtime.dart';
import 'package:cockpit/src/cli/cockpit_cli_session_handles.dart';
import 'package:cockpit/src/cli/cockpit_command_runner.dart';
import 'package:cockpit/src/cli/cockpit_dev_runtime.dart';
import 'package:cockpit/src/cli/commands/dev_app_commands.dart';
import 'package:cockpit/src/cli/commands/dev_interaction_commands.dart';
import 'package:cockpit/src/foundation/cockpit_locked_json_store.dart';
import 'package:cockpit/src/foundation/cockpit_permissions.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:lon/lon.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tempDir;
  late CockpitCliSessionHandleStore store;
  late StringBuffer stdout;
  late StringBuffer stderr;
  late CockpitCliRuntime runtime;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('cockpit-one-shot-');
    store = CockpitCliSessionHandleStore.file(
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
      entrypoint: 'lib/main.dart',
      platform: 'macos',
      deviceId: 'macos',
    );
    stdout = StringBuffer();
    stderr = StringBuffer();
    runtime = CockpitCliRuntime(
      workingDirectory: tempDir.path,
      stdoutSink: stdout,
      stderrSink: stderr,
      sessionHandleStoreProvider: () async => store,
    );
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  CockpitOperationResult ok(
    String kind, {
    Map<String, Object?> output = const <String, Object?>{'ok': true},
  }) {
    final now = DateTime.utc(2026);
    return CockpitOperationResult(
      operationId: 'op-1',
      workspaceId: 'ws-1',
      kind: kind,
      lifecycle: CockpitOperationLifecycle.completed,
      outcome: CockpitOperationOutcome.succeeded,
      submittedAt: now,
      startedAt: now,
      finishedAt: now,
      output: output,
    );
  }

  CockpitOperationResult readySession() => ok(
    'session.development.get',
    output: const <String, Object?>{
      'sessionId': 'sess-1',
      'targetId': 'target-1',
      'appId': 'app-1',
      'status': <String, Object?>{
        'state': 'ready',
        'appReachable': true,
        'remoteSessionReachable': true,
      },
    },
  );

  CommandRunner<int> devRunner(Command<int> subcommand) =>
      CommandRunner<int>('cockpit', 'test')..addCommand(_DevGroup(subcommand));

  Map<Object?, Object?> decodeLon() =>
      lon.decode(stdout.toString())! as Map<Object?, Object?>;

  group('auto-scroll flag surface', () {
    test(
      'exposes --[no-]scroll default true only on target interaction commands',
      () {
        final runner = CockpitCommandRunner(runtime: runtime);
        final dev = runner.commands['dev']!;
        const enabled = <String>[
          'tap',
          'hold',
          'double',
          'hover',
          'type',
          'focus',
          'clear',
          'copy',
          'paste',
          'select',
          'inc',
          'dec',
        ];
        for (final name in enabled) {
          final option = dev.subcommands[name]!.argParser.options['scroll'];
          expect(option, isNotNull, reason: name);
          expect(option!.defaultsTo, isTrue, reason: name);
          expect(option.negatable, isTrue, reason: name);
        }
        const excluded = <String>[
          'scroll',
          'press',
          'back',
          'dismiss',
          'recover',
          'open',
          'wait',
          'assert',
        ];
        for (final name in excluded) {
          expect(
            dev.subcommands[name]!.argParser.options.containsKey('scroll'),
            isFalse,
            reason: name,
          );
        }
      },
    );
  });

  group('auto-reveal on interactive dev commands', () {
    test('tap auto-scrolls on matchedOffscreen and retries once', () async {
      final commands = <CockpitCommand>[];
      var tapAttempts = 0;
      final dev = CockpitDevRuntime(
        runtime,
        operationInvoker: (_, kind, input) async {
          if (kind == 'session.development.get') return readySession();
          final cmd = CockpitCommand.fromJson(
            Map<String, Object?>.from(
              input['command']! as Map<Object?, Object?>,
            ),
          );
          commands.add(cmd);
          if (cmd.commandType == CockpitCommandType.tap) {
            tapAttempts += 1;
            if (tapAttempts == 1) {
              return ok(
                kind,
                output: const <String, Object?>{
                  'command': <String, Object?>{
                    'success': false,
                    'error': <String, Object?>{
                      'code': CockpitCommandError.targetNotFoundCode,
                      'message': 'Target is offscreen.',
                      'details': <String, Object?>{
                        'matchedOffscreen': true,
                        'offscreenHint': 'Use scrollUntilVisible.',
                      },
                    },
                  },
                },
              );
            }
            return ok(
              kind,
              output: const <String, Object?>{
                'command': <String, Object?>{'success': true, 'changed': true},
              },
            );
          }
          expect(cmd.commandType, CockpitCommandType.scrollUntilVisible);
          expect(cmd.parameters['maxScrolls'], 12);
          expect(cmd.parameters['revealAlignment'], 'center');
          expect(cmd.parameters['revealOffsetPx'], 0);
          return ok(
            kind,
            output: const <String, Object?>{
              'command': <String, Object?>{'success': true, 'changed': true},
            },
          );
        },
      );
      runtime.configureOutput(
        command: 'dev.tap',
        selection: const CockpitCliOutputSelection(),
      );
      final runner = devRunner(cockpitDevTapCommand(runtime, dev));

      final exitCode = await runner.run(const <String>[
        'dev',
        'tap',
        'Run check',
        '--session',
        '1',
      ]);

      expect(exitCode, cockpitSuccessExitCode);
      expect(
        commands.map((cmd) => cmd.commandType),
        orderedEquals(<CockpitCommandType>[
          CockpitCommandType.tap,
          CockpitCommandType.scrollUntilVisible,
          CockpitCommandType.tap,
        ]),
      );
      final output = decodeLon();
      expect(output['autoScrolled'], isTrue);
    });

    test('type respects --no-scroll opt-out', () async {
      final commands = <CockpitCommand>[];
      final dev = CockpitDevRuntime(
        runtime,
        operationInvoker: (_, kind, input) async {
          if (kind == 'session.development.get') return readySession();
          final cmd = CockpitCommand.fromJson(
            Map<String, Object?>.from(
              input['command']! as Map<Object?, Object?>,
            ),
          );
          commands.add(cmd);
          return ok(
            kind,
            output: const <String, Object?>{
              'command': <String, Object?>{
                'success': false,
                'error': <String, Object?>{
                  'code': CockpitCommandError.targetNotFoundCode,
                  'message': 'Target is offscreen.',
                  'details': <String, Object?>{'matchedOffscreen': true},
                },
              },
            },
          );
        },
      );
      runtime.configureOutput(
        command: 'dev.type',
        selection: const CockpitCliOutputSelection(),
      );
      final runner = devRunner(cockpitDevTypeCommand(runtime, dev));

      final exitCode = await runner.run(const <String>[
        'dev',
        'type',
        'hello',
        '--into',
        'Email',
        '--no-scroll',
        '--session',
        '1',
      ]);

      expect(exitCode, cockpitDataExitCode);
      expect(commands, hasLength(1));
      expect(commands.single.commandType, CockpitCommandType.enterText);
      expect(commands.single.parameters['autoReveal'], isFalse);
    });

    test(
      'keeps richer initial candidate diagnostics when fallback scrollUntilVisible fails',
      () async {
        final commands = <CockpitCommand>[];
        final dev = CockpitDevRuntime(
          runtime,
          operationInvoker: (_, kind, input) async {
            if (kind == 'session.development.get') return readySession();
            final cmd = CockpitCommand.fromJson(
              Map<String, Object?>.from(
                input['command']! as Map<Object?, Object?>,
              ),
            );
            commands.add(cmd);
            if (cmd.commandType == CockpitCommandType.tap) {
              return ok(
                kind,
                output: const <String, Object?>{
                  'command': <String, Object?>{
                    'success': false,
                    'error': <String, Object?>{
                      'code': CockpitCommandError.targetNotFoundCode,
                      'message': 'No visible target matched.',
                      'details': <String, Object?>{
                        'matchedOffscreen': true,
                        'nearestCandidates': <Object?>[
                          <String, Object?>{
                            'text': 'Run check',
                            'type': 'FilledButton',
                            'role': 'FilledButton',
                            'supportedCommands': <Object?>['tap'],
                          },
                        ],
                      },
                    },
                  },
                },
              );
            }
            return ok(
              kind,
              output: const <String, Object?>{
                'command': <String, Object?>{
                  'success': false,
                  'error': <String, Object?>{
                    'code': CockpitCommandError.targetNotFoundCode,
                    'message': 'No visible target matched after scrolling.',
                    'details': <String, Object?>{'scrollSteps': 12},
                  },
                },
              },
            );
          },
        );
        runtime.configureOutput(
          command: 'dev.tap',
          selection: const CockpitCliOutputSelection(),
        );
        final runner = devRunner(cockpitDevTapCommand(runtime, dev));

        final exitCode = await runner.run(const <String>[
          'dev',
          'tap',
          'btn["Run chek"]',
          '--session',
          '1',
        ]);

        expect(exitCode, cockpitDataExitCode);
        expect(
          commands.map((cmd) => cmd.commandType),
          orderedEquals(<CockpitCommandType>[
            CockpitCommandType.tap,
            CockpitCommandType.scrollUntilVisible,
          ]),
        );
        final output = decodeLon();
        final error = output['error']! as Map<Object?, Object?>;
        final candidates = (error['candidates']! as List<Object?>)
            .cast<Map<Object?, Object?>>();
        expect(candidates, hasLength(1));
        expect(candidates.single['sel'], 'btn["Run check"]');
      },
    );

    test(
      'does not auto-scroll on coveredByOverlay, autoReveal failure, plain miss, or live ref',
      () async {
        for (final scenario
            in <({String name, String selector, Map<String, Object?> details})>[
              (
                name: 'coveredByOverlay',
                selector: 'Run check',
                details: const <String, Object?>{
                  'coveredByOverlay': true,
                  'matchedOffscreen': true,
                },
              ),
              (
                name: 'autoReveal already failed',
                selector: 'Run check',
                details: const <String, Object?>{
                  'autoReveal': true,
                  'matchedOffscreen': true,
                },
              ),
              (
                name: 'plain miss',
                selector: 'Nonexistent',
                details: const <String, Object?>{},
              ),
              (
                name: 'live ref',
                selector: ':abc123',
                details: const <String, Object?>{'matchedOffscreen': true},
              ),
            ]) {
          final commands = <CockpitCommand>[];
          final dev = CockpitDevRuntime(
            runtime,
            operationInvoker: (_, kind, input) async {
              if (kind == 'session.development.get') return readySession();
              commands.add(
                CockpitCommand.fromJson(
                  Map<String, Object?>.from(
                    input['command']! as Map<Object?, Object?>,
                  ),
                ),
              );
              return ok(
                kind,
                output: <String, Object?>{
                  'command': <String, Object?>{
                    'success': false,
                    'error': <String, Object?>{
                      'code': CockpitCommandError.targetNotFoundCode,
                      'message': 'Miss.',
                      'details': scenario.details,
                    },
                  },
                },
              );
            },
          );
          stdout.clear();
          runtime.configureOutput(
            command: 'dev.tap',
            selection: const CockpitCliOutputSelection(),
          );
          final runner = devRunner(cockpitDevTapCommand(runtime, dev));

          final exitCode = await runner.run(<String>[
            'dev',
            'tap',
            scenario.selector,
            '--session',
            '1',
          ]);

          expect(exitCode, cockpitDataExitCode, reason: scenario.name);
          expect(commands, hasLength(1), reason: scenario.name);
        }
      },
    );

    test(
      'runCommand with omitted autoScroll does not inject autoReveal false',
      () async {
        final commands = <CockpitCommand>[];
        final dev = CockpitDevRuntime(
          runtime,
          operationInvoker: (_, kind, input) async {
            if (kind == 'session.development.get') return readySession();
            commands.add(
              CockpitCommand.fromJson(
                Map<String, Object?>.from(
                  input['command']! as Map<Object?, Object?>,
                ),
              ),
            );
            return ok(
              kind,
              output: const <String, Object?>{
                'command': <String, Object?>{'success': true, 'changed': true},
              },
            );
          },
        );
        runtime.configureOutput(
          command: 'dev.dismiss',
          selection: const CockpitCliOutputSelection(),
        );
        final runner = devRunner(cockpitDevDismissCommand(runtime, dev));

        final exitCode = await runner.run(const <String>[
          'dev',
          'dismiss',
          'Close',
          '--session',
          '1',
        ]);

        expect(exitCode, cockpitSuccessExitCode);
        expect(commands, hasLength(1));
        expect(commands.single.parameters.containsKey('autoReveal'), isFalse);
      },
    );

    test(
      'auto-scrolls on targetNotHittable without coveredByOverlay',
      () async {
        final commands = <CockpitCommand>[];
        var tapAttempts = 0;
        final dev = CockpitDevRuntime(
          runtime,
          operationInvoker: (_, kind, input) async {
            if (kind == 'session.development.get') return readySession();
            final cmd = CockpitCommand.fromJson(
              Map<String, Object?>.from(
                input['command']! as Map<Object?, Object?>,
              ),
            );
            commands.add(cmd);
            if (cmd.commandType == CockpitCommandType.tap) {
              tapAttempts += 1;
              if (tapAttempts == 1) {
                return ok(
                  kind,
                  output: const <String, Object?>{
                    'command': <String, Object?>{
                      'success': false,
                      'error': <String, Object?>{
                        'code': CockpitCommandError.targetNotHittableCode,
                        'message': 'Target not hittable.',
                        'details': <String, Object?>{},
                      },
                    },
                  },
                );
              }
            }
            return ok(
              kind,
              output: const <String, Object?>{
                'command': <String, Object?>{'success': true, 'changed': true},
              },
            );
          },
        );
        runtime.configureOutput(
          command: 'dev.tap',
          selection: const CockpitCliOutputSelection(),
        );
        final runner = devRunner(cockpitDevTapCommand(runtime, dev));

        expect(
          await runner.run(const <String>[
            'dev',
            'tap',
            'Save',
            '--session',
            '1',
          ]),
          cockpitSuccessExitCode,
        );
        expect(
          commands.map((cmd) => cmd.commandType),
          orderedEquals(<CockpitCommandType>[
            CockpitCommandType.tap,
            CockpitCommandType.scrollUntilVisible,
            CockpitCommandType.tap,
          ]),
        );
      },
    );
  });

  group('self-healing compact error projections', () {
    test(
      'targetNotFound and ambiguousTarget emit compact candidates and hints without leaking internals',
      () {
        const renderer = CockpitCliOutputRenderer();
        final missing =
            lon.decode(
                  renderer.renderAi(
                    command: 'dev.tap',
                    view: CockpitCliOutputView.brief,
                    data: const <String, Object?>{
                      'ok': false,
                      'action': 'tap',
                      'session': '1',
                      'errors': <Object?>[
                        <String, Object?>{
                          'code': CockpitCommandError.targetNotFoundCode,
                          'message': 'No visible target matched.',
                          'details': <String, Object?>{
                            'offscreenCandidates': <Object?>[
                              <String, Object?>{
                                'registrationId': 'internal.reg.1',
                                'path': '/Users/secret/app/lib/main.dart',
                                'text': 'Run check',
                                'type': 'FilledButton',
                                'supportedCommands': <Object?>['tap'],
                              },
                            ],
                            'nearestCandidates': <Object?>[
                              <String, Object?>{
                                'registrationId': 'internal.reg.2',
                                'cockpitId': 'save_btn',
                                'text': 'Save',
                                'type': 'FilledButton',
                                'coveredByOverlay': true,
                              },
                            ],
                            'selectorHints': <Object?>[
                              <String, Object?>{
                                'selector': 'FilledButton >> Text["Run"]',
                                'reason': 'descendant text',
                              },
                            ],
                            'offscreenHint': 'Scroll into view first.',
                            'overlayHint': 'Dismiss overlay first.',
                          },
                        },
                      ],
                    },
                  ),
                )!
                as Map<Object?, Object?>;

        final error = missing['error']! as Map<Object?, Object?>;
        expect(error['code'], CockpitCommandError.targetNotFoundCode);
        final encoded = error.toString();
        expect(encoded, isNot(contains('internal.reg')));
        expect(encoded, isNot(contains('/Users/secret')));
        final candidates = (error['candidates']! as List<Object?>)
            .cast<Map<Object?, Object?>>();
        expect(candidates, hasLength(2));
        expect(candidates[0]['sel'], 'btn["Run check"]');
        expect(candidates[0]['offscreen'], isTrue);
        expect(candidates[1]['sel'], '#save_btn');
        expect(candidates[1]['covered'], isTrue);
        expect(error['hints'], <Object?>[
          'Try FilledButton >> Text["Run"]',
          'Scroll into view first.',
          'Dismiss overlay first.',
        ]);

        final ambiguous =
            lon.decode(
                  renderer.renderAi(
                    command: 'dev.tap',
                    view: CockpitCliOutputView.brief,
                    data: <String, Object?>{
                      'ok': false,
                      'action': 'tap',
                      'session': '1',
                      'errors': <Object?>[
                        <String, Object?>{
                          'code': CockpitCommandError.ambiguousTargetCode,
                          'message': 'Multiple targets matched.',
                          'details': <String, Object?>{
                            'candidateHints': <Object?>[
                              for (var index = 0; index < 6; index += 1)
                                <String, Object?>{
                                  'registrationId': 'reg-$index',
                                  'key': 'item_$index',
                                  'text': 'Open $index',
                                  'type': 'TextButton',
                                },
                            ],
                          },
                        },
                      ],
                    },
                  ),
                )!
                as Map<Object?, Object?>;
        final ambError = ambiguous['error']! as Map<Object?, Object?>;
        final ambCandidates = ambError['candidates']! as List<Object?>;
        expect(ambCandidates, hasLength(4));
        expect(ambError.toString(), isNot(contains('reg-')));
      },
    );

    test(
      'drops noise wrapper candidates, ignores bogus widget roles, and formats internal framework keys via readable tooltip',
      () {
        final healing = cockpitCompactLocatorErrorHints(
          const <Object?, Object?>{
            'nearestCandidates': <Object?>[
              <String, Object?>{
                'type': 'MouseRegion',
                'role': 'MouseRegion',
                'text': 'Run check',
              },
              <String, Object?>{
                'type': 'ColoredBox',
                'role': 'ColoredBox',
                'text': 'Run check',
              },
              <String, Object?>{
                'key': 'StandardComponentType.backButton',
                'tooltip': 'Back',
                'type': 'IconButton',
                'role': 'IconButton',
                'supportedCommands': <Object?>['tap'],
              },
              <String, Object?>{'role': 'MouseRegion', 'tooltip': 'Info'},
              <String, Object?>{
                'text': 'Run check',
                'type': 'FilledButton',
                'role': 'FilledButton',
                'supportedCommands': <Object?>['tap'],
              },
              <String, Object?>{
                'text': 'Retry',
                'type': 'TextButton',
                'role': 'TextButton',
                'supportedCommands': <Object?>['tap'],
              },
              <String, Object?>{
                'text': 'Cancel',
                'type': 'OutlinedButton',
                'role': 'OutlinedButton',
                'supportedCommands': <Object?>['tap'],
              },
            ],
          },
        );

        expect(healing.candidates, hasLength(4));
        final encoded = healing.candidates.toString().toLowerCase();
        expect(encoded, isNot(contains('mouseregion')));
        expect(encoded, isNot(contains('coloredbox')));
        expect(encoded, isNot(contains('standardcomponenttype')));
        expect(
          healing.candidates.map((candidate) => candidate['sel']),
          orderedEquals(<String>[
            'btn["Back"]',
            '[tip="Info"]',
            'btn["Run check"]',
            'btn["Retry"]',
          ]),
        );
      },
    );
  });

  group('condition-aware dev wait', () {
    test('plain dev wait keeps ui.waitIdle output unchanged', () async {
      final calls = <String>[];
      final dev = CockpitDevRuntime(
        runtime,
        operationInvoker: (_, kind, input) async {
          calls.add(kind);
          if (kind == 'session.development.get') return readySession();
          return ok(
            kind,
            output: const <String, Object?>{
              'idle': true,
              'includeNetworkIdle': true,
            },
          );
        },
      );
      runtime.configureOutput(
        command: 'dev.wait',
        selection: const CockpitCliOutputSelection(),
      );
      final runner = devRunner(cockpitDevWaitCommand(runtime, dev));

      expect(
        await runner.run(const <String>[
          'dev',
          'wait',
          '--network',
          '--session',
          '1',
        ]),
        cockpitSuccessExitCode,
      );
      expect(calls, contains('ui.waitIdle'));
      expect(decodeLon(), <Object?, Object?>{
        'idle': true,
        'network': true,
        'session': 1,
      });
    });

    test(
      'runs route -> gone -> visible -> text -> waitIdle in order',
      () async {
        final calls = <String>[];
        final commands = <CockpitCommand>[];
        final dev = CockpitDevRuntime(
          runtime,
          operationInvoker: (_, kind, input) async {
            calls.add(kind);
            if (kind == 'session.development.get') return readySession();
            if (kind == 'command.run') {
              commands.add(
                CockpitCommand.fromJson(
                  Map<String, Object?>.from(
                    input['command']! as Map<Object?, Object?>,
                  ),
                ),
              );
            }
            return ok(kind, output: const <String, Object?>{'ok': true});
          },
        );
        runtime.configureOutput(
          command: 'dev.wait',
          selection: const CockpitCliOutputSelection(),
        );
        final runner = devRunner(cockpitDevWaitCommand(runtime, dev));

        final exitCode = await runner.run(const <String>[
          'dev',
          'wait',
          '--route',
          '/settings',
          '--gone',
          'Loading',
          '--visible',
          'btn["Run check"]',
          '--text',
          'Ready',
          '--network',
          '--session',
          '1',
        ]);

        expect(exitCode, cockpitSuccessExitCode);
        expect(commands, hasLength(8));
        expect(commands[0].parameters['routeName'], '/settings');
        expect(commands[1].locator?.text, 'Loading');
        expect(commands[1].parameters['absent'], isTrue);
        expect(
          commands[2].locator,
          const CockpitLocator(role: 'button', text: 'Run check'),
        );
        expect(commands[3].parameters['text'], 'Ready');
        expect(commands[3].parameters['matchMode'], 'contains');
        for (final probe in commands.skip(4)) {
          expect(probe.parameters['probe'], isTrue);
        }
        expect(calls.last, 'ui.waitIdle');
        final output = decodeLon();
        expect(output['matched'], isTrue);
        expect(output['route'], '/settings');
        expect(output['gone'], 'Loading');
        expect(output['visible'], 'btn["Run check"]');
        expect(output['text'], 'Ready');
        expect(output['network'], isTrue);
      },
    );

    test(
      're-verifies multi-condition wait together and retries drifted step',
      () async {
        final events = <String>[];
        var routeProbeAttempts = 0;
        final dev = CockpitDevRuntime(
          runtime,
          operationInvoker: (_, kind, input) async {
            if (kind == 'session.development.get') return readySession();
            final cmd = CockpitCommand.fromJson(
              Map<String, Object?>.from(
                input['command']! as Map<Object?, Object?>,
              ),
            );
            final isProbe = cmd.parameters['probe'] == true;
            final label = cmd.parameters.containsKey('routeName')
                ? 'route'
                : 'visible';
            events.add('${isProbe ? 'probe' : 'wait'}:$label');
            if (isProbe && label == 'route') {
              routeProbeAttempts += 1;
              if (routeProbeAttempts == 1) {
                return ok(
                  kind,
                  output: const <String, Object?>{
                    'command': <String, Object?>{
                      'success': false,
                      'error': <String, Object?>{
                        'code': 'timeout',
                        'message': 'Route drifted.',
                      },
                    },
                  },
                );
              }
            }
            return ok(kind, output: const <String, Object?>{'ok': true});
          },
        );
        runtime.configureOutput(
          command: 'dev.wait',
          selection: const CockpitCliOutputSelection(),
        );
        final runner = devRunner(cockpitDevWaitCommand(runtime, dev));

        final exitCode = await runner.run(const <String>[
          'dev',
          'wait',
          '--route',
          '/home',
          '--visible',
          'Save',
          '--session',
          '1',
        ]);

        expect(exitCode, cockpitSuccessExitCode);
        expect(events, const <String>[
          'wait:route',
          'wait:visible',
          'probe:route',
          'wait:route',
          'probe:route',
          'probe:visible',
        ]);
      },
    );

    test(
      'positional selector acts as --visible and rejects combining with --visible',
      () async {
        final commands = <CockpitCommand>[];
        final dev = CockpitDevRuntime(
          runtime,
          operationInvoker: (_, kind, input) async {
            if (kind == 'session.development.get') return readySession();
            commands.add(
              CockpitCommand.fromJson(
                Map<String, Object?>.from(
                  input['command']! as Map<Object?, Object?>,
                ),
              ),
            );
            return ok(kind, output: const <String, Object?>{'ok': true});
          },
        );
        runtime.configureOutput(
          command: 'dev.wait',
          selection: const CockpitCliOutputSelection(),
        );
        final runner = devRunner(cockpitDevWaitCommand(runtime, dev));

        expect(
          await runner.run(const <String>[
            'dev',
            'wait',
            'Save',
            '--session',
            '1',
          ]),
          cockpitSuccessExitCode,
        );
        expect(commands.single.locator?.text, 'Save');

        expect(
          () => runner.run(const <String>[
            'dev',
            'wait',
            'Save',
            '--visible',
            'Other',
          ]),
          throwsFormatException,
        );
      },
    );
  });

  group('one-shot dev assert', () {
    Map<String, Object?> snapshotJson() => <String, Object?>{
      'routeName': '/settings',
      'visibleTargets': <Object?>[
        <String, Object?>{
          'registrationId': 'reg-run',
          'keyValue': 'run-check',
          'text': 'Run check',
          'typeName': 'FilledButton',
          'routeName': '/settings',
          'visible': true,
          'supportedCommands': <Object?>['tap'],
        },
        <String, Object?>{
          'registrationId': 'reg-hint',
          'text': 'World seed ready',
          'typeName': 'Text',
          'routeName': '/settings',
          'visible': true,
          'supportedCommands': const <Object?>[],
        },
      ],
    };

    test('passes all checks in one parallel batch', () async {
      final kinds = <String>{};
      final dev = CockpitDevRuntime(
        runtime,
        operationInvoker: (_, kind, input) async {
          kinds.add(kind);
          return switch (kind) {
            'session.development.get' => readySession(),
            'ui.inspect' => ok(
              kind,
              output: <String, Object?>{'snapshot': snapshotJson()},
            ),
            'world.status' => ok(
              kind,
              output: const <String, Object?>{
                'active': true,
                'rules': <Object?>[
                  <String, Object?>{
                    'id': 'seed-tasks',
                    'transport': 'http',
                    'hits': 2,
                  },
                ],
              },
            ),
            'errors.read' => ok(
              kind,
              output: const <String, Object?>{
                'hasErrors': false,
                'errors': <Object?>[],
              },
            ),
            'network.read' => ok(
              kind,
              output: const <String, Object?>{
                'summary': <String, Object?>{'failureCount': 0},
              },
            ),
            _ => throw StateError('Unexpected op: $kind'),
          };
        },
      );
      runtime.configureOutput(
        command: 'dev.assert',
        selection: const CockpitCliOutputSelection(),
      );
      final runner = devRunner(cockpitDevAssertCommand(runtime, dev));

      final exitCode = await runner.run(const <String>[
        'dev',
        'assert',
        '--route',
        '/settings',
        '--visible',
        'btn["Run check"]',
        '--gone',
        'Spinner',
        '--text',
        'seed ready',
        '--world-hit',
        'seed-tasks:2',
        '--no-errors',
        '--no-network-failures',
        '--session',
        '1',
      ]);

      expect(exitCode, cockpitSuccessExitCode);
      expect(
        kinds,
        containsAll(<String>{
          'ui.inspect',
          'world.status',
          'errors.read',
          'network.read',
        }),
      );
      expect(decodeLon(), <Object?, Object?>{
        'passed': true,
        'route': '/settings',
        'checks': 7,
        'session': 1,
      });
    });

    test(
      'fails with exit code 65 and compact failed list when invariants fail',
      () async {
        final dev = CockpitDevRuntime(
          runtime,
          operationInvoker: (_, kind, input) async => switch (kind) {
            'session.development.get' => readySession(),
            'ui.inspect' => ok(
              kind,
              output: <String, Object?>{'snapshot': snapshotJson()},
            ),
            'world.status' => ok(
              kind,
              output: const <String, Object?>{
                'active': true,
                'rules': <Object?>[
                  <String, Object?>{
                    'id': 'seed-tasks',
                    'transport': 'http',
                    'hits': 0,
                  },
                ],
              },
            ),
            'errors.read' => ok(
              kind,
              output: const <String, Object?>{
                'hasErrors': true,
                'errors': <Object?>[
                  <String, Object?>{'message': 'boom'},
                ],
              },
            ),
            'network.read' => ok(
              kind,
              output: const <String, Object?>{
                'summary': <String, Object?>{'failureCount': 1},
              },
            ),
            _ => throw StateError('Unexpected op: $kind'),
          },
        );
        runtime.configureOutput(
          command: 'dev.assert',
          selection: const CockpitCliOutputSelection(),
        );
        final runner = devRunner(cockpitDevAssertCommand(runtime, dev));

        final exitCode = await runner.run(const <String>[
          'dev',
          'assert',
          '--route',
          '/home',
          '--visible',
          'Run chek',
          '--gone',
          'btn["Run check"]',
          '--text',
          'missing phrase',
          '--world-hit',
          'seed-tasks',
          '--no-errors',
          '--no-network-failures',
          '--session',
          '1',
        ]);

        expect(exitCode, cockpitDataExitCode);
        final output = decodeLon();
        expect(output['passed'], isFalse);
        expect(output['route'], '/settings');
        expect(output['checks'], 7);
        expect(output.containsKey('error'), isFalse);
        final failed = (output['failed']! as List<Object?>)
            .cast<Map<Object?, Object?>>();
        expect(failed, hasLength(7));
        expect(
          failed.map((entry) => entry['check']),
          orderedEquals(<String>[
            'route',
            'visible',
            'gone',
            'text',
            'world-hit',
            'no-errors',
            'no-network-failures',
          ]),
        );
        final visibleFailure = failed[1];
        expect(visibleFailure['candidates'], isNotEmpty);
        expect(visibleFailure.toString(), isNot(contains('reg-run')));
      },
    );

    test(
      'routes --gone with ancestor selector through live waitFor probe instead of snapshot fast-path',
      () async {
        final commands = <CockpitCommand>[];
        final dev = CockpitDevRuntime(
          runtime,
          operationInvoker: (_, kind, input) async {
            switch (kind) {
              case 'session.development.get':
                return readySession();
              case 'ui.inspect':
                return ok(
                  kind,
                  output: <String, Object?>{'snapshot': snapshotJson()},
                );
              case 'command.run':
                final cmd = CockpitCommand.fromJson(
                  Map<String, Object?>.from(input['command']! as Map),
                );
                commands.add(cmd);
                final now = DateTime.utc(2026);
                return CockpitOperationResult(
                  operationId: 'op-fail',
                  workspaceId: 'ws-1',
                  kind: kind,
                  lifecycle: CockpitOperationLifecycle.completed,
                  outcome: CockpitOperationOutcome.failed,
                  submittedAt: now,
                  startedAt: now,
                  finishedAt: now,
                  failure: CockpitFailure(
                    primary: CockpitApiError(
                      code: 'targetStillVisible',
                      category: CockpitErrorCategory.assertion,
                      message: 'Target is still visible.',
                      retryable: false,
                      responsibleLayer: CockpitResponsibleLayer.worker,
                    ),
                  ),
                );
              default:
                throw StateError('Unexpected op: $kind');
            }
          },
        );
        runtime.configureOutput(
          command: 'dev.assert',
          selection: const CockpitCliOutputSelection(),
        );
        final runner = devRunner(cockpitDevAssertCommand(runtime, dev));

        final exitCode = await runner.run(const <String>[
          'dev',
          'assert',
          '--gone',
          'Settings >> Spinner',
          '--session',
          '1',
        ]);

        expect(exitCode, cockpitDataExitCode);
        expect(commands, hasLength(1));
        expect(commands.single.commandType, CockpitCommandType.waitFor);
        expect(commands.single.parameters['absent'], isTrue);
        expect(commands.single.parameters['probe'], isTrue);
        expect(commands.single.locator?.ancestor, isNotNull);
        final output = decodeLon();
        expect(output['passed'], isFalse);
      },
    );

    test(
      'requires at least one check option and validates --world-hit',
      () async {
        final dev = CockpitDevRuntime(runtime);
        final runner = devRunner(cockpitDevAssertCommand(runtime, dev));

        await expectLater(
          runner.run(const <String>['dev', 'assert']),
          throwsFormatException,
        );
        await expectLater(
          runner.run(const <String>['dev', 'assert', '--world-hit', 'seed:0']),
          throwsFormatException,
        );
      },
    );

    test(
      'dev assert matches explicit canonical and custom role targets from snapshot',
      () async {
        final snapshotWithRoles = <String, Object?>{
          'routeName': '/custom',
          'visibleTargets': <Object?>[
            <String, Object?>{
              'registrationId': 'reg-switch',
              'text': 'Dark mode',
              'typeName': 'GestureDetector',
              'role': 'switch',
              'routeName': '/custom',
              'supportedCommands': <String>['tap'],
            },
            <String, Object?>{
              'registrationId': 'reg-radio',
              'text': 'Express',
              'typeName': 'GestureDetector',
              'role': 'radio',
              'routeName': '/custom',
              'supportedCommands': <String>['tap'],
            },
            <String, Object?>{
              'registrationId': 'reg-slider',
              'text': 'Volume',
              'typeName': 'GestureDetector',
              'role': 'slider',
              'routeName': '/custom',
              'supportedCommands': <String>['drag'],
            },
            <String, Object?>{
              'registrationId': 'reg-bar',
              'text': 'urgent priority bar',
              'typeName': 'CustomPaint',
              'role': 'chartBar',
              'routeName': '/custom',
              'supportedCommands': <String>['tap'],
            },
          ],
          'diagnosticLevel': 'live',
          'truncated': false,
        };
        final dev = CockpitDevRuntime(
          runtime,
          operationInvoker: (_, kind, input) async => switch (kind) {
            'session.development.get' => readySession(),
            'ui.inspect' => ok(
              kind,
              output: <String, Object?>{'snapshot': snapshotWithRoles},
            ),
            _ => throw StateError('Unexpected op: $kind'),
          },
        );
        runtime.configureOutput(
          command: 'dev.assert',
          selection: const CockpitCliOutputSelection(),
        );
        final runner = devRunner(cockpitDevAssertCommand(runtime, dev));

        final exitCode = await runner.run(const <String>[
          'dev',
          'assert',
          '--visible',
          'switch["Dark mode"]',
          '--visible',
          'radio["Express"]',
          '--visible',
          'slider["Volume"]',
          '--visible',
          '[role="chartBar"]["urgent priority bar"]',
          '--session',
          '1',
        ]);

        expect(exitCode, cockpitSuccessExitCode);
        expect(decodeLon()['passed'], isTrue);
      },
    );

    test(
      'asserts text-ancestor selectors via live waitFor probes for both visible and gone',
      () async {
        final commands = <CockpitCommand>[];
        final dev = CockpitDevRuntime(
          runtime,
          operationInvoker: (_, kind, input) async {
            if (kind == 'session.development.get') return readySession();
            if (kind == 'ui.inspect') {
              return ok(
                kind,
                output: <String, Object?>{
                  'snapshot': <String, Object?>{
                    'routeName': '/cards',
                    'visibleTargets': <Object?>[
                      <String, Object?>{
                        'registrationId': 'reg-open',
                        'text': 'Open',
                        'role': 'button',
                        'typeName': 'FilledButton',
                        'routeName': '/cards',
                        'visible': true,
                        'supportedCommands': const <String>['tap'],
                      },
                    ],
                    'diagnosticLevel': 'live',
                    'truncated': false,
                  },
                },
              );
            }
            final cmd = CockpitCommand.fromJson(
              Map<String, Object?>.from(
                input['command']! as Map<Object?, Object?>,
              ),
            );
            commands.add(cmd);
            final isAbsent = cmd.parameters['absent'] == true;
            return ok(
              kind,
              output: <String, Object?>{
                'command': <String, Object?>{
                  'success': !isAbsent,
                  if (isAbsent)
                    'error': const <String, Object?>{
                      'code': 'timeout',
                      'message': 'Still visible.',
                    },
                },
              },
            );
          },
        );
        runtime.configureOutput(
          command: 'dev.assert',
          selection: const CockpitCliOutputSelection(),
        );
        final runner = devRunner(cockpitDevAssertCommand(runtime, dev));

        final exitCode = await runner.run(const <String>[
          'dev',
          'assert',
          '--visible',
          '"Card" >> btn["Open"]',
          '--gone',
          '"Card" >> btn["Open"]',
          '--session',
          '1',
        ]);

        expect(exitCode, cockpitDataExitCode);
        expect(commands, hasLength(2));
        expect(commands[0].parameters['probe'], isTrue);
        expect(commands[0].parameters['absent'], isNull);
        expect(commands[0].locator?.ancestor?.text, 'Card');
        expect(commands[1].parameters['probe'], isTrue);
        expect(commands[1].parameters['absent'], isTrue);
        expect(commands[1].locator?.ancestor?.text, 'Card');
        final failed = (decodeLon()['failed']! as List<Object?>)
            .cast<Map<Object?, Object?>>();
        expect(failed.map((entry) => entry['check']), <String>['gone']);
      },
    );

    test(
      'fails --no-network-failures when network telemetry is unavailable',
      () async {
        final dev = CockpitDevRuntime(
          runtime,
          operationInvoker: (_, kind, input) async => switch (kind) {
            'session.development.get' => readySession(),
            'network.read' => ok(
              kind,
              output: const <String, Object?>{
                'available': false,
                'summary': <String, Object?>{'failureCount': 0},
              },
            ),
            _ => throw StateError('Unexpected op: $kind'),
          },
        );
        runtime.configureOutput(
          command: 'dev.assert',
          selection: const CockpitCliOutputSelection(),
        );
        final runner = devRunner(cockpitDevAssertCommand(runtime, dev));

        final exitCode = await runner.run(const <String>[
          'dev',
          'assert',
          '--no-network-failures',
          '--session',
          '1',
        ]);

        expect(exitCode, cockpitDataExitCode);
        final failed = (decodeLon()['failed']! as List<Object?>)
            .cast<Map<Object?, Object?>>();
        expect(failed.single['check'], 'no-network-failures');
        expect(failed.single['message'], 'Network telemetry is unavailable.');
      },
    );

    test('operationSucceeded ignores nested false flags in payloads', () {
      final dev = CockpitDevRuntime(runtime);

      expect(
        dev.operationSucceeded(
          ok(
            'network.body.read',
            output: const <String, Object?>{
              'ok': true,
              'body': <String, Object?>{'ok': false, 'success': false},
              'control': <String, Object?>{
                'value': <String, Object?>{'idle': false},
              },
            },
          ),
        ),
        isTrue,
      );
      expect(
        dev.operationSucceeded(
          ok('ui.waitIdle', output: const <String, Object?>{'idle': false}),
        ),
        isFalse,
      );
      expect(
        dev.operationSucceeded(
          ok(
            'command.run',
            output: const <String, Object?>{
              'command': <String, Object?>{'success': false},
            },
          ),
        ),
        isFalse,
      );
      expect(
        dev.operationSucceeded(
          ok(
            'network.body.read',
            output: const <String, Object?>{'success': false},
          ),
        ),
        isFalse,
      );
    });
  });
}

final class _DevGroup extends Command<int> {
  _DevGroup(Command<int> subcommand) {
    addSubcommand(subcommand);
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
