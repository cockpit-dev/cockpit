import 'dart:async';
import 'dart:convert';
import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('serializes guarded test pumps across concurrent commands', (
    tester,
  ) async {
    await tester.pumpWidget(
      CockpitSurface(
        routeName: '/concurrent',
        child: MaterialApp(
          home: Scaffold(
            body: Column(
              children: <Widget>[
                TextButton(onPressed: () {}, child: const Text('First')),
                TextButton(onPressed: () {}, child: const Text('Second')),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final surface = tester.state<CockpitSurfaceState>(
      find.byType(CockpitSurface),
    );
    final executor = InAppCockpitCommandExecutor(
      registry: surface.registry,
      postActionSettler: tester.pump,
      waitTickHandler: tester.pump,
      gestureHandler: surface.performGesture,
    );
    final results =
        await Future.wait<CockpitCommandResult>(<Future<CockpitCommandResult>>[
          executor.execute(
            CockpitCommand(
              commandId: 'first',
              commandType: CockpitCommandType.tap,
              locator: const CockpitLocator(text: 'First'),
            ),
          ),
          executor.execute(
            CockpitCommand(
              commandId: 'second',
              commandType: CockpitCommandType.tap,
              locator: const CockpitLocator(text: 'Second'),
            ),
          ),
        ]);

    expect(results, hasLength(2));
    expect(results.every((result) => result.success), isTrue);
  });

  test('describeCapabilities exposes assertion and wait commands', () async {
    final registry = CockpitTargetRegistry(routeName: '/checkout');
    registry.register(
      CockpitTarget(
        registrationId: 'submit',
        cockpitId: 'submit_button',
        routeName: '/checkout',
        supportedCommands: const {CockpitCommandType.tap},
        onTap: () {},
      ),
    );

    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      captureHandler: (_) async {
        return CockpitCaptureResult(
          screenshot: CockpitCapturedScreenshot(
            artifact: const CockpitArtifactRef(
              role: 'screenshot',
              relativePath: 'screenshots/capabilities.png',
            ),
            bytes: _opaquePng,
          ),
          requestedProfile: CockpitCaptureProfile.acceptance,
          resolvedCaptureKind: CockpitCaptureKind.flutterView,
        );
      },
      scrollStepHandler:
          ({
            required reverse,
            required viewportFraction,
            scrollableKey,
            targetLocator,
            scrollableLocator,
            required duration,
            required gestureProfile,
            required continuous,
            required postScrollEnsureVisible,
          }) async {
            return const CockpitScrollStepResult(didScroll: true);
          },
      gestureHandler: (_) async {},
      waitForNetworkIdleHandler:
          ({required quietWindow, required timeout}) async => true,
      backNavigationHandler: () async => true,
    );

    final capabilities = await executor.describeCapabilities();

    expect(
      capabilities.supportedCommands,
      containsAll(<CockpitCommandType>[
        CockpitCommandType.tap,
        CockpitCommandType.scrollUntilVisible,
        CockpitCommandType.waitForNetworkIdle,
        CockpitCommandType.waitForUiIdle,
        CockpitCommandType.sendKeyEvent,
        CockpitCommandType.sendKeyDownEvent,
        CockpitCommandType.sendKeyUpEvent,
        CockpitCommandType.showOnScreen,
        CockpitCommandType.increase,
        CockpitCommandType.decrease,
        CockpitCommandType.dismiss,
        CockpitCommandType.dismissKeyboard,
        CockpitCommandType.focusTextInput,
        CockpitCommandType.setTextEditingValue,
        CockpitCommandType.sendTextInputAction,
        CockpitCommandType.longPress,
        CockpitCommandType.doubleTap,
        CockpitCommandType.drag,
        CockpitCommandType.fling,
        CockpitCommandType.swipe,
        CockpitCommandType.pinchZoom,
        CockpitCommandType.rotate,
        CockpitCommandType.panZoom,
        CockpitCommandType.multiTouch,
        CockpitCommandType.back,
        CockpitCommandType.assertVisible,
        CockpitCommandType.assertText,
        CockpitCommandType.waitFor,
        CockpitCommandType.collectSnapshot,
        CockpitCommandType.captureScreenshot,
      ]),
    );
  });

  testWidgets('dismissKeyboard clears the primary focus globally', (
    tester,
  ) async {
    final focusNode = FocusNode(debugLabel: 'search-field');
    addTearDown(focusNode.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TextField(
            focusNode: focusNode,
            decoration: const InputDecoration(labelText: 'Search'),
          ),
        ),
      ),
    );

    focusNode.requestFocus();
    await tester.pump();
    expect(focusNode.hasFocus, isTrue);

    final executor = InAppCockpitCommandExecutor(
      registry: CockpitTargetRegistry(routeName: '/search'),
    );
    final result = await executor.execute(
      CockpitCommand(
        commandId: 'dismiss-keyboard',
        commandType: CockpitCommandType.dismissKeyboard,
      ),
    );
    await tester.pump();

    expect(result.success, isTrue);
    expect(result.snapshot?['focus'], isA<Map<String, Object?>>());
    expect(focusNode.hasFocus, isFalse);
    final focus = result.snapshot!['focus']! as Map<String, Object?>;
    expect(focus['isTextInputFocus'], isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  test(
    'describeCapabilities exposes clearNetworkActivity when available',
    () async {
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/checkout'),
        clearNetworkActivityHandler: () {},
        waitForNetworkIdleHandler:
            ({required quietWindow, required timeout}) async => true,
        backNavigationHandler: () async => true,
      );

      final capabilities = await executor.describeCapabilities();

      expect(
        capabilities.supportedCommands,
        containsAll(<CockpitCommandType>[
          CockpitCommandType.clearNetworkActivity,
          CockpitCommandType.waitForNetworkIdle,
          CockpitCommandType.waitForUiIdle,
        ]),
      );
    },
  );

  test(
    'describeCapabilities reports executor-level commands even without visible targets',
    () async {
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/empty'),
      );

      final capabilities = await executor.describeCapabilities();

      expect(
        capabilities.supportedCommands,
        containsAll(<CockpitCommandType>[
          CockpitCommandType.tap,
          CockpitCommandType.enterText,
          CockpitCommandType.longPress,
          CockpitCommandType.doubleTap,
          CockpitCommandType.assertVisible,
          CockpitCommandType.assertText,
          CockpitCommandType.waitFor,
          CockpitCommandType.collectSnapshot,
        ]),
      );
    },
  );

  group('describeApp', () {
    test('returns provider state as normalized JSON-safe data', () async {
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/home'),
        appStateProvider: () => <String, Object?>{
          'route': '/home',
          'loggedIn': true,
          'cartItems': 3,
          'pendingSync': null,
          'filters': <String>['alpha', 'beta'],
          'profile': <Object, Object?>{'name': 'Ada', 42: 'answer'},
        },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'describe-home',
          commandType: CockpitCommandType.describeApp,
        ),
      );

      expect(result.success, isTrue, reason: result.error?.message);
      expect(result.appState, <String, Object?>{
        'route': '/home',
        'loggedIn': true,
        'cartItems': 3,
        'pendingSync': null,
        'filters': <Object?>['alpha', 'beta'],
        'profile': <String, Object?>{'name': 'Ada', '42': 'answer'},
      });
    });

    test('redacts sensitive keys and credential-looking strings', () async {
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/home'),
        appStateProvider: () => <String, Object?>{
          'password': 'hunter2',
          'authHeader': 'Bearer abc123def456',
          'note': 'token: ghp_supersecret',
          'account': <String, Object?>{'apiKey': 'k-123'},
        },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'describe-redacted',
          commandType: CockpitCommandType.describeApp,
        ),
      );

      expect(result.success, isTrue, reason: result.error?.message);
      final encoded = jsonEncode(result.appState);
      expect(encoded, isNot(contains('hunter2')));
      expect(encoded, isNot(contains('abc123def456')));
      expect(encoded, isNot(contains('ghp_supersecret')));
      expect(encoded, isNot(contains('k-123')));
      expect(result.appState!['password'], '********');
      final account = result.appState!['account']! as Map<String, Object?>;
      expect(account['apiKey'], '********');
      expect(result.appState!['authHeader'], 'Bearer ********');
      expect(result.appState!['note'], 'token: ********');
    });

    test('rejects state that nests deeper than eight levels', () async {
      Object? nested = <String, Object?>{'leaf': 'deep'};
      for (var i = 0; i < 8; i++) {
        nested = <String, Object?>{'level$i': nested};
      }
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/home'),
        appStateProvider: () => <String, Object?>{'payload': nested},
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'describe-too-deep',
          commandType: CockpitCommandType.describeApp,
        ),
      );

      expect(result.success, isFalse);
      expect(result.error?.code, 'appStateInvalid');
      expect(result.error?.message, contains('nests deeper than 8 levels'));
    });

    test('rejects state beyond the character budget', () async {
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/home'),
        appStateProvider: () => <String, Object?>{
          'blob': 'x' * (64 * 1024 + 1),
        },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'describe-too-large',
          commandType: CockpitCommandType.describeApp,
        ),
      );

      expect(result.success, isFalse);
      expect(result.error?.code, 'appStateInvalid');
      expect(result.error?.message, contains('report budget'));
    });

    test('reports provider failures as command errors', () async {
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/home'),
        appStateProvider: () => throw StateError('store unavailable'),
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'describe-crashed',
          commandType: CockpitCommandType.describeApp,
        ),
      );

      expect(result.success, isFalse);
      expect(result.error?.code, 'appStateProviderFailed');
      expect(result.error?.message, contains('store unavailable'));
    });

    test('fails with unsupportedCapability without a provider', () async {
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/home'),
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'describe-missing-provider',
          commandType: CockpitCommandType.describeApp,
        ),
      );

      expect(result.success, isFalse);
      expect(result.error?.code, CockpitCommandError.unsupportedCapabilityCode);
      expect(result.error?.message, contains('describeApp'));

      final capabilities = await executor.describeCapabilities();
      expect(
        capabilities.supportedCommands,
        isNot(contains(CockpitCommandType.describeApp)),
      );
    });

    test('advertises describeApp when a provider is registered', () async {
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/home'),
        appStateProvider: () => const <String, Object?>{},
      );

      final capabilities = await executor.describeCapabilities();

      expect(
        capabilities.supportedCommands,
        contains(CockpitCommandType.describeApp),
      );
    });

    test('reports registered actions as a sorted list in app state', () async {
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/home'),
        appStateProvider: () => const <String, Object?>{
          'actions': 'app-authored value that must be overwritten',
        },
        appActions: <String, CockpitAppActionHandler>{
          'setThemeColor': (_) => null,
          'setLocale': (_) => null,
        },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'describe-with-actions',
          commandType: CockpitCommandType.describeApp,
        ),
      );

      expect(result.success, isTrue, reason: result.error?.message);
      expect(result.appState!['actions'], <String>[
        'setLocale',
        'setThemeColor',
      ]);
    });
  });

  group('appAction', () {
    test('invokes the handler with arguments and returns its result', () async {
      String? receivedLocale;
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/home'),
        appActions: <String, CockpitAppActionHandler>{
          'setLocale': (arguments) {
            receivedLocale = arguments['locale'] as String?;
            return <String, Object?>{'locale': arguments['locale']};
          },
        },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'action-set-locale',
          commandType: CockpitCommandType.appAction,
          parameters: <String, Object?>{
            'action': 'setLocale',
            'arguments': <String, Object?>{'locale': 'zh_Hant_TW'},
          },
        ),
      );

      expect(result.success, isTrue, reason: result.error?.message);
      expect(receivedLocale, 'zh_Hant_TW');
      expect(result.actionResult, <String, Object?>{'locale': 'zh_Hant_TW'});
    });

    test('supports sync and async handlers with empty arguments', () async {
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/home'),
        appActions: <String, CockpitAppActionHandler>{
          'sync': (_) => <String, Object?>{'mode': 'sync'},
          'async': (_) async => <String, Object?>{'mode': 'async'},
          'void': (_) => null,
        },
      );

      Future<CockpitCommandResult> run(String action) {
        return executor.execute(
          CockpitCommand(
            commandId: 'action-$action',
            commandType: CockpitCommandType.appAction,
            parameters: <String, Object?>{'action': action},
          ),
        );
      }

      expect((await run('sync')).actionResult, <String, Object?>{
        'mode': 'sync',
      });
      expect((await run('async')).actionResult, <String, Object?>{
        'mode': 'async',
      });
      final voidResult = await run('void');
      expect(voidResult.success, isTrue, reason: voidResult.error?.message);
      expect(voidResult.actionResult, isNull);
    });

    test('normalizes nested results like app state', () async {
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/home'),
        appActions: <String, CockpitAppActionHandler>{
          'inspect': (_) => <String, Object?>{
            'profile': <Object, Object?>{'name': 'Ada', 7: true},
          },
        },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'action-inspect',
          commandType: CockpitCommandType.appAction,
          parameters: const <String, Object?>{'action': 'inspect'},
        ),
      );

      expect(result.success, isTrue, reason: result.error?.message);
      expect(result.actionResult, <String, Object?>{
        'profile': <String, Object?>{'name': 'Ada', '7': true},
      });
    });

    test('redacts sensitive keys in returned results', () async {
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/home'),
        appActions: <String, CockpitAppActionHandler>{
          'login': (_) => <String, Object?>{
            'apiKey': 'k-123',
            'note': 'token: ghp_supersecret',
          },
        },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'action-login',
          commandType: CockpitCommandType.appAction,
          parameters: const <String, Object?>{'action': 'login'},
        ),
      );

      expect(result.success, isTrue, reason: result.error?.message);
      final encoded = jsonEncode(result.actionResult);
      expect(encoded, isNot(contains('k-123')));
      expect(encoded, isNot(contains('ghp_supersecret')));
      expect(result.actionResult!['apiKey'], '********');
      expect(result.actionResult!['note'], 'token: ********');
    });

    test('fails when the name is missing or not a string', () async {
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/home'),
        appActions: <String, CockpitAppActionHandler>{'noop': (_) => null},
      );

      Future<CockpitCommandResult> run(
        String commandId,
        Map<String, Object?> parameters,
      ) {
        return executor.execute(
          CockpitCommand(
            commandId: commandId,
            commandType: CockpitCommandType.appAction,
            parameters: parameters,
          ),
        );
      }

      final missing = await run('action-missing', const <String, Object?>{});
      expect(missing.success, isFalse);
      expect(missing.error?.code, 'appActionMissingName');

      final empty = await run('action-empty', const <String, Object?>{
        'action': '',
      });
      expect(empty.error?.code, 'appActionMissingName');

      final wrongType = await run('action-wrong-type', const <String, Object?>{
        'action': 42,
      });
      expect(wrongType.error?.code, 'appActionMissingName');
    });

    test('unknown actions list the registered names', () async {
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/home'),
        appActions: <String, CockpitAppActionHandler>{
          'setBrightness': (_) => null,
          'setLocale': (_) => null,
        },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'action-unknown',
          commandType: CockpitCommandType.appAction,
          parameters: const <String, Object?>{'action': 'setThemeColor'},
        ),
      );

      expect(result.success, isFalse);
      expect(result.error?.code, 'appActionNotFound');
      expect(result.error?.message, contains('"setThemeColor"'));
      expect(result.error?.message, contains('setBrightness, setLocale'));
    });

    test('rejects non-object arguments', () async {
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/home'),
        appActions: <String, CockpitAppActionHandler>{'noop': (_) => null},
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'action-bad-args',
          commandType: CockpitCommandType.appAction,
          parameters: const <String, Object?>{
            'action': 'noop',
            'arguments': <Object?>['locale', 'zh'],
          },
        ),
      );

      expect(result.success, isFalse);
      expect(result.error?.code, 'appActionInvalidArguments');
      expect(result.error?.message, contains('JSON object'));
    });

    test('reports handler failures with the thrown error', () async {
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/home'),
        appActions: <String, CockpitAppActionHandler>{
          'boom': (_) => throw StateError('locale store unavailable'),
        },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'action-boom',
          commandType: CockpitCommandType.appAction,
          parameters: const <String, Object?>{'action': 'boom'},
        ),
      );

      expect(result.success, isFalse);
      expect(result.error?.code, 'appActionFailed');
      expect(result.error?.message, contains('"boom"'));
      expect(result.error?.message, contains('locale store unavailable'));
    });

    test('rejects results that are not reportable', () async {
      Object? nested = <String, Object?>{'leaf': 'deep'};
      for (var i = 0; i < 8; i++) {
        nested = <String, Object?>{'level$i': nested};
      }
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/home'),
        appActions: <String, CockpitAppActionHandler>{
          'deep': (_) => <String, Object?>{'payload': nested},
        },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'action-too-deep',
          commandType: CockpitCommandType.appAction,
          parameters: const <String, Object?>{'action': 'deep'},
        ),
      );

      expect(result.success, isFalse);
      expect(result.error?.code, 'appActionInvalidResult');
      expect(result.error?.message, contains('nests deeper than 8 levels'));
    });

    test(
      'fails with unsupportedCapability without registered actions',
      () async {
        final executor = InAppCockpitCommandExecutor(
          registry: CockpitTargetRegistry(routeName: '/home'),
        );

        final result = await executor.execute(
          CockpitCommand(
            commandId: 'action-missing-registry',
            commandType: CockpitCommandType.appAction,
            parameters: const <String, Object?>{'action': 'setLocale'},
          ),
        );

        expect(result.success, isFalse);
        expect(
          result.error?.code,
          CockpitCommandError.unsupportedCapabilityCode,
        );
        expect(result.error?.message, contains('appAction'));

        final capabilities = await executor.describeCapabilities();
        expect(
          capabilities.supportedCommands,
          isNot(contains(CockpitCommandType.appAction)),
        );
      },
    );

    test('advertises appAction when actions are registered', () async {
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/home'),
        appActions: <String, CockpitAppActionHandler>{'noop': (_) => null},
      );

      final capabilities = await executor.describeCapabilities();

      expect(
        capabilities.supportedCommands,
        contains(CockpitCommandType.appAction),
      );
    });
  });

  testWidgets('tap selects a Radio through its direct onChanged handler', (
    tester,
  ) async {
    String? selected = 'inbox';

    await tester.pumpWidget(
      CockpitSurface(
        routeName: '/settings',
        child: MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => Column(
                children: <Widget>[
                  // ignore: deprecated_member_use
                  Radio<String>(
                    key: const ValueKey<String>('radio-inbox'),
                    value: 'inbox',
                    // ignore: deprecated_member_use
                    groupValue: selected,
                    // ignore: deprecated_member_use
                    onChanged: (next) => setState(() => selected = next),
                  ),
                  // ignore: deprecated_member_use
                  Radio<String>(
                    key: const ValueKey<String>('radio-editor'),
                    value: 'editor',
                    // ignore: deprecated_member_use
                    groupValue: selected,
                    // ignore: deprecated_member_use
                    onChanged: (next) => setState(() => selected = next),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final surfaceState = tester.state<CockpitSurfaceState>(
      find.byType(CockpitSurface),
    );
    final executor = InAppCockpitCommandExecutor(
      registry: surfaceState.registry,
      waitTickHandler: tester.pump,
    );
    final result = await executor.execute(
      CockpitCommand(
        commandId: 'select-editor-radio',
        commandType: CockpitCommandType.tap,
        locator: const CockpitLocator(key: 'radio-editor'),
      ),
    );
    await tester.pump();

    expect(result.success, isTrue, reason: result.error?.message);
    expect(result.changed, isTrue);
    expect(selected, 'editor');
  });

  testWidgets('tap selects a RadioListTile without a direct handler', (
    tester,
  ) async {
    String? selected = 'inbox';

    await tester.pumpWidget(
      CockpitSurface(
        routeName: '/settings',
        child: MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => Column(
                children: <Widget>[
                  _legacyRadioListTile(
                    key: const ValueKey<String>('radio-tile-inbox'),
                    value: 'inbox',
                    title: const Text('Inbox'),
                    groupValue: selected,
                    onChanged: (next) => setState(() => selected = next),
                  ),
                  _legacyRadioListTile(
                    key: const ValueKey<String>('radio-tile-editor'),
                    value: 'editor',
                    title: const Text('Editor'),
                    groupValue: selected,
                    onChanged: (next) => setState(() => selected = next),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final surfaceState = tester.state<CockpitSurfaceState>(
      find.byType(CockpitSurface),
    );
    final executor = InAppCockpitCommandExecutor(
      registry: surfaceState.registry,
      waitTickHandler: tester.pump,
    );
    final result = await executor.execute(
      CockpitCommand(
        commandId: 'select-editor-radio-tile',
        commandType: CockpitCommandType.tap,
        locator: const CockpitLocator(key: 'radio-tile-editor'),
      ),
    );
    await tester.pump();

    expect(result.success, isTrue, reason: result.error?.message);
    expect(result.changed, isTrue);
    expect(selected, 'editor');
  });

  testWidgets('tap reports a ChoiceChip selection as changed', (tester) async {
    var selected = false;

    await tester.pumpWidget(
      CockpitSurface(
        routeName: '/editor',
        child: MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => ChoiceChip(
                key: const ValueKey<String>('priority-high'),
                label: const Text('HIGH'),
                selected: selected,
                onSelected: (next) => setState(() => selected = next),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final surfaceState = tester.state<CockpitSurfaceState>(
      find.byType(CockpitSurface),
    );
    final executor = InAppCockpitCommandExecutor(
      registry: surfaceState.registry,
      waitTickHandler: tester.pump,
    );
    final result = await executor.execute(
      CockpitCommand(
        commandId: 'select-high-priority',
        commandType: CockpitCommandType.tap,
        locator: const CockpitLocator(key: 'priority-high'),
      ),
    );
    await tester.pump();

    expect(result.success, isTrue, reason: result.error?.message);
    expect(result.changed, isTrue);
    expect(selected, isTrue);
  });

  testWidgets('tap reports a CupertinoSwitch mutation as changed', (
    tester,
  ) async {
    var enabled = false;

    await tester.pumpWidget(
      CockpitSurface(
        routeName: '/settings',
        child: CupertinoApp(
          home: CupertinoPageScaffold(
            child: StatefulBuilder(
              builder: (context, setState) => CupertinoSwitch(
                key: const ValueKey<String>('notifications'),
                value: enabled,
                onChanged: (value) => setState(() => enabled = value),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final surfaceState = tester.state<CockpitSurfaceState>(
      find.byType(CockpitSurface),
    );
    final executor = InAppCockpitCommandExecutor(
      registry: surfaceState.registry,
      waitTickHandler: tester.pump,
    );
    final result = await executor.execute(
      CockpitCommand(
        commandId: 'enable-notifications',
        commandType: CockpitCommandType.tap,
        locator: const CockpitLocator(key: 'notifications'),
      ),
    );
    await tester.pump();

    expect(result.success, isTrue, reason: result.error?.message);
    expect(result.changed, isTrue);
    expect(enabled, isTrue);
  });

  testWidgets('tap reports only real Cupertino segmented selection changes', (
    tester,
  ) async {
    var selected = 0;

    await tester.pumpWidget(
      CockpitSurface(
        routeName: '/settings',
        child: CupertinoApp(
          home: CupertinoPageScaffold(
            child: StatefulBuilder(
              builder: (context, setState) =>
                  CupertinoSlidingSegmentedControl<int>(
                    key: const ValueKey<String>('layout-mode'),
                    children: const <int, Widget>{
                      0: Text('Grid'),
                      1: Text('List'),
                    },
                    groupValue: selected,
                    onValueChanged: (value) =>
                        setState(() => selected = value ?? selected),
                  ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final surfaceState = tester.state<CockpitSurfaceState>(
      find.byType(CockpitSurface),
    );
    final executor = InAppCockpitCommandExecutor(
      registry: surfaceState.registry,
      waitTickHandler: tester.pump,
    );
    Future<CockpitCommandResult> selectList(String commandId) async {
      return executor.execute(
        CockpitCommand(
          commandId: commandId,
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(text: 'List'),
        ),
      );
    }

    final first = await selectList('select-list');
    expect(first.success, isTrue, reason: first.error?.message);
    expect(first.changed, isTrue);
    expect(selected, 1);

    final repeated = await selectList('select-list-again');
    expect(repeated.success, isTrue, reason: repeated.error?.message);
    // Selecting the already-active segment commits without an observable
    // mutation, so changed reports false rather than staying ambiguous.
    expect(repeated.changed, isFalse);
    expect(selected, 1);
  });

  test('executes tap against a target located by cockpitId', () async {
    final registry = CockpitTargetRegistry(routeName: '/checkout');
    var wasTapped = false;

    registry.register(
      CockpitTarget(
        registrationId: 'submit',
        cockpitId: 'submit_button',
        routeName: '/checkout',
        supportedCommands: const {CockpitCommandType.tap},
        onTap: () {
          wasTapped = true;
        },
      ),
    );

    final executor = InAppCockpitCommandExecutor(registry: registry);
    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-tap',
        commandType: CockpitCommandType.tap,
        locator: const CockpitLocator(cockpitId: 'submit_button'),
      ),
    );

    expect(wasTapped, isTrue);
    expect(result.success, isTrue);
    expect(result.error, isNull);
    expect(
      result.locatorResolution,
      const CockpitLocatorResolution(
        matchedKind: CockpitLocatorKind.cockpitId,
        matchedValue: 'submit_button',
      ),
    );
  });

  test(
    'focusTextInput and sendTextInputAction route through onTextInput',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/editor');
      final requests = <CockpitTextInputRequest>[];

      registry.register(
        CockpitTarget(
          registrationId: 'task-input',
          cockpitId: 'task_input',
          routeName: '/editor',
          supportedCommands: const {
            CockpitCommandType.enterText,
            CockpitCommandType.focusTextInput,
            CockpitCommandType.setTextEditingValue,
            CockpitCommandType.sendTextInputAction,
          },
          onTextInput: requests.add,
        ),
      );

      final executor = InAppCockpitCommandExecutor(registry: registry);

      final focusResult = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-focus',
          commandType: CockpitCommandType.focusTextInput,
          locator: const CockpitLocator(cockpitId: 'task_input'),
        ),
      );
      final actionResult = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-action',
          commandType: CockpitCommandType.sendTextInputAction,
          locator: const CockpitLocator(cockpitId: 'task_input'),
          parameters: const {'inputAction': 'search'},
        ),
      );

      expect(focusResult.success, isTrue);
      expect(actionResult.success, isTrue);
      expect(requests, hasLength(2));
      expect(requests.first.requestFocus, isTrue);
      expect(requests.first.text, isNull);
      expect(requests.last.inputAction, CockpitTextInputAction.search);
    },
  );

  test('setTextEditingValue sends selection and replacement text', () async {
    final registry = CockpitTargetRegistry(routeName: '/editor');
    CockpitTextInputRequest? lastRequest;

    registry.register(
      CockpitTarget(
        registrationId: 'task-input',
        cockpitId: 'task_input',
        routeName: '/editor',
        supportedCommands: const {
          CockpitCommandType.enterText,
          CockpitCommandType.focusTextInput,
          CockpitCommandType.setTextEditingValue,
          CockpitCommandType.sendTextInputAction,
        },
        onTextInput: (request) {
          lastRequest = request;
        },
      ),
    );

    final executor = InAppCockpitCommandExecutor(registry: registry);
    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-editing-value',
        commandType: CockpitCommandType.setTextEditingValue,
        locator: const CockpitLocator(cockpitId: 'task_input'),
        parameters: const {
          'text': 'Search inbox',
          'selectionBase': 0,
          'selectionExtent': 6,
        },
      ),
    );

    expect(result.success, isTrue);
    expect(lastRequest, isNotNull);
    expect(lastRequest!.text, 'Search inbox');
    expect(lastRequest!.selectionBase, 0);
    expect(lastRequest!.selectionExtent, 6);
  });

  test('dispatches keyboard commands through the key event handler', () async {
    final requests = <CockpitKeyEventRequest>[];

    final executor = InAppCockpitCommandExecutor(
      registry: CockpitTargetRegistry(routeName: '/editor'),
      keyEventHandler: (request, type) async {
        requests.add(request);
        return true;
      },
    );

    final downResult = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-key-down',
        commandType: CockpitCommandType.sendKeyDownEvent,
        parameters: const <String, Object?>{
          'logicalKey': 'tab',
          'physicalKey': 'tab',
        },
      ),
    );
    final upResult = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-key-up',
        commandType: CockpitCommandType.sendKeyUpEvent,
        parameters: const <String, Object?>{
          'logicalKey': 'tab',
          'physicalKey': 'tab',
        },
      ),
    );

    expect(downResult.success, isTrue);
    expect(upResult.success, isTrue);
    expect(requests, hasLength(2));
    expect(requests.first.logicalKey, LogicalKeyboardKey.tab);
    expect(requests.first.physicalKey, PhysicalKeyboardKey.tab);
  });

  test('fails when the current focus tree does not handle a key', () async {
    final executor = InAppCockpitCommandExecutor(
      registry: CockpitTargetRegistry(routeName: '/editor'),
      keyEventHandler: (_, _) async => false,
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-unhandled-key',
        commandType: CockpitCommandType.sendKeyEvent,
        parameters: const <String, Object?>{'logicalKey': 'escape'},
      ),
    );

    expect(result.success, isFalse);
    expect(result.error?.code, CockpitCommandError.assertionFailedCode);
    expect(result.error?.message, contains('was not handled'));
  });

  test(
    'key events settle refreshed UI state before reporting changed',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/keyboard');
      var status = 'before';
      registry.discoveredTargetsProvider = () => <CockpitTarget>[
        CockpitTarget(
          registrationId: 'key-status',
          routeName: '/keyboard',
          text: status,
        ),
      ];
      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        keyEventHandler: (_, _) async {
          status = 'after';
          return true;
        },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-key-changed',
          commandType: CockpitCommandType.sendKeyEvent,
          parameters: const <String, Object?>{'logicalKey': 'Arrow Right'},
        ),
      );

      expect(result.success, isTrue);
      expect(result.changed, isTrue);
    },
  );

  testWidgets('default key dispatch reaches the focused widget immediately', (
    tester,
  ) async {
    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);
    final events = <KeyEvent>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Focus(
          focusNode: focusNode,
          onKeyEvent: (_, event) {
            events.add(event);
            return KeyEventResult.handled;
          },
          child: const SizedBox(),
        ),
      ),
    );
    focusNode.requestFocus();
    await tester.pump();
    final executor = InAppCockpitCommandExecutor(
      registry: CockpitTargetRegistry(routeName: '/keyboard'),
    );

    final down = await executor.execute(
      CockpitCommand(
        commandId: 'key-down',
        commandType: CockpitCommandType.sendKeyDownEvent,
        parameters: const <String, Object?>{
          'logicalKey': 'Arrow Right',
          'physicalKey': 'Arrow Right',
        },
      ),
    );
    final up = await executor.execute(
      CockpitCommand(
        commandId: 'key-up',
        commandType: CockpitCommandType.sendKeyUpEvent,
        parameters: const <String, Object?>{
          'logicalKey': 'Arrow Right',
          'physicalKey': 'Arrow Right',
        },
      ),
    );

    expect(down.success, isTrue);
    expect(up.success, isTrue);
    expect(events, hasLength(2));
    expect(events.first, isA<KeyDownEvent>());
    expect(events.last, isA<KeyUpEvent>());
    expect(events.first.logicalKey, LogicalKeyboardKey.arrowRight);
  });

  test('runs semantics-only actions when the target supports them', () async {
    final registry = CockpitTargetRegistry(routeName: '/slider');
    var increased = 0;
    var dismissed = 0;

    registry.register(
      CockpitTarget(
        registrationId: 'stepper',
        keyValue: 'stepper-control',
        routeName: '/slider',
        supportedCommands: const <CockpitCommandType>{
          CockpitCommandType.increase,
          CockpitCommandType.dismiss,
        },
        onSemanticIncrease: () {
          increased += 1;
        },
        onSemanticDismiss: () {
          dismissed += 1;
        },
      ),
    );

    final executor = InAppCockpitCommandExecutor(registry: registry);

    final increaseResult = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-increase',
        commandType: CockpitCommandType.increase,
        locator: const CockpitLocator(key: 'stepper-control'),
      ),
    );
    final dismissResult = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-dismiss',
        commandType: CockpitCommandType.dismiss,
        locator: const CockpitLocator(key: 'stepper-control'),
      ),
    );

    expect(increaseResult.success, isTrue);
    expect(dismissResult.success, isTrue);
    expect(increased, 1);
    expect(dismissed, 1);
  });

  test('dismiss resolves the only visible dismissible target', () async {
    final registry = CockpitTargetRegistry(routeName: '/dialog');
    var dismissed = 0;
    registry.register(
      CockpitTarget(
        registrationId: 'dialog-barrier',
        routeName: '/dialog',
        supportedCommands: const <CockpitCommandType>{
          CockpitCommandType.dismiss,
        },
        onSemanticDismiss: () {
          dismissed += 1;
        },
      ),
    );
    final executor = InAppCockpitCommandExecutor(registry: registry);

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-dismiss-current',
        commandType: CockpitCommandType.dismiss,
      ),
    );

    expect(result.success, isTrue);
    expect(dismissed, 1);
  });

  test('dismiss prefers the current Flutter dismiss intent', () async {
    var dismissed = 0;
    final executor = InAppCockpitCommandExecutor(
      registry: CockpitTargetRegistry(routeName: '/menu'),
      dismissActionResolver: () => () {
        dismissed += 1;
      },
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-dismiss-menu',
        commandType: CockpitCommandType.dismiss,
      ),
    );

    expect(result.success, isTrue);
    expect(dismissed, 1);
  });

  test('falls back from cockpitId to text when resolving targets', () async {
    final registry = CockpitTargetRegistry(routeName: '/checkout');
    var tapCount = 0;

    registry.register(
      CockpitTarget(
        registrationId: 'submit',
        text: 'Submit order',
        routeName: '/checkout',
        supportedCommands: const {CockpitCommandType.tap},
        onTap: () {
          tapCount += 1;
        },
      ),
    );

    final executor = InAppCockpitCommandExecutor(registry: registry);
    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-fallback',
        commandType: CockpitCommandType.tap,
        locator: const CockpitLocator(
          cockpitId: 'missing_button',
          fallbacks: [CockpitLocator(text: 'Submit order')],
        ),
      ),
    );

    expect(tapCount, 1);
    expect(result.success, isTrue);
    expect(
      result.locatorResolution,
      const CockpitLocatorResolution(
        matchedKind: CockpitLocatorKind.text,
        matchedValue: 'Submit order',
      ),
    );
  });

  test(
    'waits for post-action settling before the next command resolves new route targets',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/home');
      var submittedName = '';

      registry.register(
        CockpitTarget(
          registrationId: 'home.open_form_button',
          cockpitId: 'open_form_button',
          routeName: '/home',
          supportedCommands: const {CockpitCommandType.tap},
          onTap: () {
            registry.routeName = '/form';
          },
        ),
      );

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        postActionSettler: () async {
          registry.register(
            CockpitTarget(
              registrationId: 'form.name_input',
              cockpitId: 'name_input',
              routeName: '/form',
              supportedCommands: const {CockpitCommandType.enterText},
              onEnterText: (text) {
                submittedName = text;
              },
            ),
          );
        },
      );

      final tapResult = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-open-form',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(cockpitId: 'open_form_button'),
        ),
      );
      final enterTextResult = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-enter-name',
          commandType: CockpitCommandType.enterText,
          locator: const CockpitLocator(cockpitId: 'name_input'),
          parameters: const {'text': 'Alice'},
        ),
      );

      expect(tapResult.success, isTrue);
      expect(enterTextResult.success, isTrue);
      expect(submittedName, 'Alice');
    },
  );

  test(
    'waits for a target to appear before failing a control command',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/checkout');
      var tapCount = 0;
      var tickCount = 0;

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        postActionSettler: () async {},
        waitTickHandler: (duration) async {
          tickCount += 1;
          if (tickCount == 2) {
            registry.register(
              CockpitTarget(
                registrationId: 'create',
                keyValue: 'create-task-button',
                routeName: '/checkout',
                supportedCommands: const {CockpitCommandType.tap},
                onTap: () {
                  tapCount += 1;
                },
              ),
            );
          }
        },
        interactionPolicy: const CockpitInteractionPolicy(
          targetResolveTimeout: Duration(milliseconds: 120),
          targetResolvePollInterval: Duration(milliseconds: 10),
          actionVisualDelay: Duration.zero,
          routeTransitionVisualDelay: Duration.zero,
          recordingActionVisualDelay: Duration.zero,
        ),
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-eventual-target',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(key: 'create-task-button'),
        ),
      );

      expect(result.success, isTrue);
      expect(tapCount, 1);
      expect(tickCount, greaterThanOrEqualTo(2));
    },
  );

  test(
    'missing selectors exhaust bounded resolution attempts instead of timeout',
    () async {
      var tickCount = 0;
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/checkout'),
        postActionSettler: () async {},
        waitTickHandler: (_) async {
          tickCount += 1;
        },
        interactionPolicy: const CockpitInteractionPolicy(
          targetResolveTimeout: Duration(minutes: 3),
          targetResolvePollInterval: Duration(milliseconds: 1),
        ),
      );

      final stopwatch = Stopwatch()..start();
      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-missing-selector',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(key: 'never-mounted'),
          timeoutMs: 30000,
        ),
      );

      expect(result.success, isFalse);
      expect(result.error?.code, CockpitCommandError.targetNotFoundCode);
      expect(tickCount, 3);
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 1)));
    },
  );

  test(
    'waits through an empty route transition before resolving the next target',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/editor');
      var submittedTitle = '';
      var tickCount = 0;

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        postActionSettler: () async {},
        waitTickHandler: (duration) async {
          tickCount += 1;
          if (tickCount == 3) {
            registry.register(
              CockpitTarget(
                registrationId: 'editor.title',
                text: 'Task title',
                routeName: '/editor',
                supportedCommands: const {CockpitCommandType.enterText},
                onEnterText: (text) {
                  submittedTitle = text;
                },
              ),
            );
          }
        },
        interactionPolicy: const CockpitInteractionPolicy(
          targetResolveTimeout: Duration(milliseconds: 160),
          targetResolvePollInterval: Duration(milliseconds: 10),
          actionVisualDelay: Duration.zero,
          routeTransitionVisualDelay: Duration.zero,
          recordingActionVisualDelay: Duration.zero,
        ),
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-enter-after-route',
          commandType: CockpitCommandType.enterText,
          locator: const CockpitLocator(
            text: 'Task title',
            ancestor: CockpitLocator(route: '/editor'),
          ),
          parameters: const <String, Object?>{'text': 'Release checklist'},
        ),
      );

      expect(result.success, isTrue);
      expect(submittedTitle, 'Release checklist');
      expect(tickCount, greaterThanOrEqualTo(3));
    },
  );

  test(
    'adds a longer post-action pacing delay while recording is active',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/checkout');
      final waitedDurations = <Duration>[];

      registry.register(
        CockpitTarget(
          registrationId: 'submit',
          keyValue: 'submit-button',
          routeName: '/checkout',
          supportedCommands: const {CockpitCommandType.tap},
          onTap: () {},
        ),
      );

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        postActionSettler: () async {},
        waitTickHandler: (duration) async {
          waitedDurations.add(duration);
        },
        interactionPolicy: const CockpitInteractionPolicy(
          actionVisualDelay: Duration(milliseconds: 24),
          routeTransitionVisualDelay: Duration(milliseconds: 80),
          recordingActionVisualDelay: Duration(milliseconds: 140),
        ),
        isRecordingActive: () => true,
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-paced-tap',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(key: 'submit-button'),
        ),
      );

      expect(result.success, isTrue);
      expect(waitedDurations, contains(const Duration(milliseconds: 140)));
    },
  );

  test('command timeout is a hard boundary around action settling', () async {
    final registry = CockpitTargetRegistry(routeName: '/inbox');
    registry.register(
      CockpitTarget(
        registrationId: 'search',
        text: 'Search title or notes',
        routeName: '/inbox',
        supportedCommands: const <CockpitCommandType>{
          CockpitCommandType.enterText,
        },
        onEnterText: (_) {},
      ),
    );
    final blockedSettler = Completer<void>();
    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      postActionSettler: () => blockedSettler.future,
      waitTickHandler: (_) async {},
    );

    final result = await executor
        .execute(
          CockpitCommand(
            commandId: 'enter-text-blocked-settler',
            commandType: CockpitCommandType.enterText,
            locator: const CockpitLocator(text: 'Search title or notes'),
            parameters: const <String, Object?>{'text': 'query'},
            timeoutMs: 30,
          ),
        )
        .timeout(const Duration(milliseconds: 500));

    expect(result.success, isFalse);
    expect(result.error?.code, CockpitCommandError.timeoutCode);
    expect(result.error?.details['commandId'], 'enter-text-blocked-settler');
    expect(result.error?.details['commandType'], 'enterText');
    expect(result.error?.details['routeName'], '/inbox');
  });

  test('waits briefly for assertText targets after async UI updates', () async {
    final registry = CockpitTargetRegistry(routeName: '/inbox');
    var tickCount = 0;

    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      postActionSettler: () async {},
      waitTickHandler: (duration) async {
        tickCount += 1;
        if (tickCount == 2) {
          registry.register(
            const CockpitTarget(
              registrationId: 'task-row',
              text: 'Async saved task',
              routeName: '/inbox',
            ),
          );
        }
      },
      interactionPolicy: const CockpitInteractionPolicy(
        uiIdleQuietWindow: Duration.zero,
        uiIdleTimeout: Duration.zero,
        targetResolveTimeout: Duration(milliseconds: 120),
        targetResolvePollInterval: Duration(milliseconds: 10),
        actionVisualDelay: Duration.zero,
        routeTransitionVisualDelay: Duration.zero,
        recordingActionVisualDelay: Duration.zero,
      ),
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-assert-created-task',
        commandType: CockpitCommandType.assertText,
        parameters: const <String, Object?>{'text': 'Async saved task'},
      ),
    );

    expect(result.success, isTrue);
    expect(tickCount, greaterThanOrEqualTo(2));
  });

  test(
    'waits briefly for assertVisible locators after async UI updates',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/inbox');
      var tickCount = 0;

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        postActionSettler: () async {},
        waitTickHandler: (duration) async {
          tickCount += 1;
          if (tickCount == 2) {
            registry.register(
              const CockpitTarget(
                registrationId: 'new-row',
                cockpitId: 'created_task_row',
                routeName: '/inbox',
              ),
            );
          }
        },
        interactionPolicy: const CockpitInteractionPolicy(
          uiIdleQuietWindow: Duration.zero,
          uiIdleTimeout: Duration.zero,
          targetResolveTimeout: Duration(milliseconds: 120),
          targetResolvePollInterval: Duration(milliseconds: 10),
          actionVisualDelay: Duration.zero,
          routeTransitionVisualDelay: Duration.zero,
          recordingActionVisualDelay: Duration.zero,
        ),
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-assert-created-row',
          commandType: CockpitCommandType.assertVisible,
          locator: const CockpitLocator(cockpitId: 'created_task_row'),
        ),
      );

      expect(result.success, isTrue);
      expect(tickCount, greaterThanOrEqualTo(2));
    },
  );

  test('assertVisible resolves every signal in a compound locator', () async {
    final registry = CockpitTargetRegistry(routeName: '/editor');
    registry.register(
      const CockpitTarget(
        registrationId: 'save-task',
        text: 'Save task',
        typeName: 'FilledButton',
        routeName: '/editor',
      ),
    );
    final executor = InAppCockpitCommandExecutor(registry: registry);

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'assert-compound-save',
        commandType: CockpitCommandType.assertVisible,
        locator: const CockpitLocator(text: 'Save task', type: 'FilledButton'),
      ),
    );

    expect(result.success, isTrue);
    expect(result.locatorResolution?.matchedSignals, <String, String>{
      'text': 'Save task',
      'type': 'FilledButton',
    });
  });

  test(
    'waits for pre-action pacing before invoking a resolved tap handler',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/checkout');
      final events = <String>[];

      registry.register(
        CockpitTarget(
          registrationId: 'submit',
          keyValue: 'submit-button',
          routeName: '/checkout',
          supportedCommands: const {CockpitCommandType.tap},
          onTap: () {
            events.add('tap');
          },
        ),
      );

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        postActionSettler: () async {},
        waitTickHandler: (duration) async {
          events.add('wait:${duration.inMilliseconds}');
        },
        interactionPolicy: const CockpitInteractionPolicy(
          preActionVisualDelay: Duration(milliseconds: 28),
          actionVisualDelay: Duration.zero,
          routeTransitionVisualDelay: Duration.zero,
          recordingActionVisualDelay: Duration.zero,
        ),
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-pre-action-tap',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(key: 'submit-button'),
        ),
      );

      expect(result.success, isTrue);
      expect(events, <String>['wait:28', 'tap']);
    },
  );

  test(
    'uses a longer pre-action pacing delay while recording is active',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/checkout');
      final events = <String>[];

      registry.register(
        CockpitTarget(
          registrationId: 'submit',
          keyValue: 'submit-button',
          routeName: '/checkout',
          supportedCommands: const {CockpitCommandType.tap},
          onTap: () {
            events.add('tap');
          },
        ),
      );

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        postActionSettler: () async {},
        waitTickHandler: (duration) async {
          events.add('wait:${duration.inMilliseconds}');
        },
        interactionPolicy: const CockpitInteractionPolicy(
          preActionVisualDelay: Duration(milliseconds: 24),
          recordingPreActionVisualDelay: Duration(milliseconds: 120),
          actionVisualDelay: Duration.zero,
          routeTransitionVisualDelay: Duration.zero,
          recordingActionVisualDelay: Duration.zero,
        ),
        isRecordingActive: () => true,
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-recording-pre-action',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(key: 'submit-button'),
        ),
      );

      expect(result.success, isTrue);
      expect(events, <String>['wait:120', 'tap']);
    },
  );

  test(
    'tap reveals one mounted offscreen target before resolving the action',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/checkout');
      var visible = false;
      var revealed = false;
      var tapped = false;
      registry.discoveredTargetsProvider = () => <CockpitTarget>[
        CockpitTarget(
          registrationId: 'submit',
          keyValue: 'submit-button',
          routeName: '/checkout',
          isVisible: visible,
          supportedCommands: const <CockpitCommandType>{CockpitCommandType.tap},
          onTap: () {
            tapped = true;
          },
        ),
      ];

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        postActionSettler: () async {},
        ensureVisibleHandler:
            ({
              required locator,
              required duration,
              required alignment,
              required padding,
              required offset,
            }) async {
              revealed = true;
              visible = true;
              return true;
            },
        interactionPolicy: const CockpitInteractionPolicy(
          targetResolveTimeout: Duration.zero,
          targetResolvePollInterval: Duration.zero,
          uiIdleQuietWindow: Duration.zero,
          uiIdleTimeout: Duration.zero,
          preActionVisualDelay: Duration.zero,
          actionCommitTimeout: Duration.zero,
          actionVisualDelay: Duration.zero,
          routeTransitionVisualDelay: Duration.zero,
          recordingPreActionVisualDelay: Duration.zero,
          recordingActionVisualDelay: Duration.zero,
        ),
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-offscreen-tap',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(key: 'submit-button'),
        ),
      );

      expect(result.success, isTrue);
      expect(revealed, isTrue);
      expect(tapped, isTrue);
    },
  );

  test(
    'returns targetNotFound when no visible target matches the locator',
    () async {
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/checkout'),
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-missing',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(cockpitId: 'missing_button'),
        ),
      );

      expect(result.success, isFalse);
      expect(result.error?.code, CockpitCommandError.targetNotFoundCode);
      expect(result.error?.details['visibleTargetSignals'], isNull);
      final visibleTargetHints =
          (result.error?.details['visibleTargetHints'] as List<Object?>?)
              ?.cast<Map<Object?, Object?>>()
              .map((entry) => Map<String, Object?>.from(entry))
              .toList(growable: false) ??
          const <Map<String, Object?>>[];
      expect(visibleTargetHints, isEmpty);
      expect(result.error?.details['visibleTextCandidates'], const <Object?>[]);
      expect(result.error?.details['emptyRouteHint'], contains('run-batch'));
      final diagnostics =
          result.error?.details['failureDiagnostics'] as Map<Object?, Object?>?;
      expect(diagnostics, isNotNull);
      expect(diagnostics, containsPair('schemaVersion', 1));
      expect(diagnostics, containsPair('commandId', 'cmd-missing'));
      expect(diagnostics, containsPair('commandType', 'tap'));
      expect(diagnostics, containsPair('errorCode', 'targetNotFound'));
      expect(diagnostics, containsPair('routeName', '/checkout'));
      expect(diagnostics, containsPair('visibleTargetCount', 0));
      final diagnosticLocator =
          diagnostics!['locator'] as Map<Object?, Object?>;
      expect(diagnosticLocator, containsPair('cockpitId', 'missing_button'));
    },
  );

  test(
    'adds a recovery hint when the current route is known but target discovery is still empty',
    () async {
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/editor'),
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-editor-transition',
          commandType: CockpitCommandType.enterText,
          locator: const CockpitLocator(
            text: 'Task title',
            ancestor: CockpitLocator(route: '/editor'),
          ),
          parameters: const <String, Object?>{'text': 'Hello'},
        ),
      );

      expect(result.success, isFalse);
      expect(result.error?.code, CockpitCommandError.targetNotFoundCode);
      expect(result.error?.details['routeName'], '/editor');
      expect(result.error?.details['emptyRouteHint'], contains('run-batch'));
    },
  );

  test('returns ambiguousTarget when multiple visible targets match', () async {
    final registry = CockpitTargetRegistry(routeName: '/checkout');

    registry.register(
      CockpitTarget(
        registrationId: 'primary',
        text: 'Continue',
        routeName: '/checkout',
        supportedCommands: const {CockpitCommandType.tap},
        onTap: () {},
      ),
    );
    registry.register(
      CockpitTarget(
        registrationId: 'secondary',
        text: 'Continue',
        routeName: '/checkout',
        supportedCommands: const {CockpitCommandType.tap},
        onTap: () {},
      ),
    );

    final executor = InAppCockpitCommandExecutor(registry: registry);
    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-ambiguous',
        commandType: CockpitCommandType.tap,
        locator: const CockpitLocator(text: 'Continue'),
      ),
    );

    expect(result.success, isFalse);
    expect(result.error?.code, CockpitCommandError.ambiguousTargetCode);
    final candidateHints =
        (result.error?.details['candidateHints'] as List<Object?>?)
            ?.cast<Map<Object?, Object?>>()
            .map((entry) => Map<String, Object?>.from(entry))
            .toList(growable: false) ??
        const <Map<String, Object?>>[];
    expect(candidateHints, hasLength(1));
    expect(candidateHints.first['text'], 'Continue');
  });

  test(
    'returns unsupportedCapability when enterText targets a non-input target',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/checkout');

      registry.register(
        CockpitTarget(
          registrationId: 'submit',
          cockpitId: 'submit_button',
          routeName: '/checkout',
          supportedCommands: const {CockpitCommandType.tap},
          onTap: () {},
        ),
      );

      final executor = InAppCockpitCommandExecutor(registry: registry);
      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-input',
          commandType: CockpitCommandType.enterText,
          locator: const CockpitLocator(cockpitId: 'submit_button'),
          parameters: const {'text': 'Alice'},
        ),
      );

      expect(result.success, isFalse);
      expect(result.error?.code, CockpitCommandError.unsupportedCapabilityCode);
    },
  );

  test(
    'enterText prefers an input-capable match when a label shares the same text',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/editor');
      String? capturedText;

      registry.register(
        CockpitTarget(
          registrationId: 'notes-label',
          text: 'Notes',
          routeName: '/editor',
          supportedCommands: const {CockpitCommandType.tap},
          onTap: () {},
          geometryProvider: () => const CockpitTargetGeometry(
            left: 0,
            top: 0,
            width: 100,
            height: 20,
            viewportLeft: 0,
            viewportTop: 0,
            viewportWidth: 400,
            viewportHeight: 800,
            viewId: 1,
          ),
        ),
      );
      registry.register(
        CockpitTarget(
          registrationId: 'notes-input',
          text: 'Notes',
          routeName: '/editor',
          supportedCommands: const {CockpitCommandType.enterText},
          onEnterText: (value) {
            capturedText = value;
          },
          geometryProvider: () => const CockpitTargetGeometry(
            left: 0,
            top: 32,
            width: 280,
            height: 120,
            viewportLeft: 0,
            viewportTop: 0,
            viewportWidth: 400,
            viewportHeight: 800,
            viewId: 1,
          ),
        ),
      );

      final executor = InAppCockpitCommandExecutor(registry: registry);
      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-notes',
          commandType: CockpitCommandType.enterText,
          locator: const CockpitLocator(text: 'Notes'),
          parameters: const {'text': 'Investigate Android notes input'},
        ),
      );

      expect(result.success, isTrue);
      expect(capturedText, 'Investigate Android notes input');
    },
  );

  test(
    'enterText rejects tied input-capable matches without an index',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/editor');
      for (final registrationId in const <String>[
        'first-notes',
        'second-notes',
      ]) {
        registry.register(
          CockpitTarget(
            registrationId: registrationId,
            text: 'Notes',
            routeName: '/editor',
            supportedCommands: const <CockpitCommandType>{
              CockpitCommandType.enterText,
            },
            onEnterText: (_) {},
          ),
        );
      }

      final executor = InAppCockpitCommandExecutor(registry: registry);
      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-ambiguous-notes',
          commandType: CockpitCommandType.enterText,
          locator: const CockpitLocator(text: 'Notes'),
          parameters: const <String, Object?>{'text': 'Do not guess'},
        ),
      );

      expect(result.success, isFalse);
      expect(result.error?.code, CockpitCommandError.ambiguousTargetCode);
    },
  );

  test(
    'enterText prefers direct text input before semantics setText by default',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/editor');
      String? directText;
      String? semanticText;

      registry.register(
        CockpitTarget(
          registrationId: 'title-input',
          text: 'Task title',
          routeName: '/editor',
          supportedCommands: const {CockpitCommandType.enterText},
          onTextInput: (request) {
            directText = request.text;
          },
          onSemanticTextInput: (request) {
            semanticText = request.text;
          },
        ),
      );

      final executor = InAppCockpitCommandExecutor(registry: registry);
      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-title',
          commandType: CockpitCommandType.enterText,
          locator: const CockpitLocator(text: 'Task title'),
          parameters: const {'text': 'Release checklist'},
        ),
      );

      expect(result.success, isTrue);
      expect(directText, 'Release checklist');
      expect(semanticText, isNull);
    },
  );

  test(
    'tap uses direct activation by default for reliable AI control',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/editor');
      var tapCount = 0;
      var gestureCount = 0;

      registry.register(
        CockpitTarget(
          registrationId: 'save-task',
          text: 'Save task',
          routeName: '/editor',
          supportedCommands: const {CockpitCommandType.tap},
          onTap: () {
            tapCount += 1;
          },
          geometryProvider: () => const CockpitTargetGeometry(
            left: 20,
            top: 720,
            width: 220,
            height: 48,
            viewportLeft: 0,
            viewportTop: 0,
            viewportWidth: 430,
            viewportHeight: 800,
            viewId: 1,
          ),
        ),
      );

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        gestureHandler: (_) async {
          gestureCount += 1;
        },
      );
      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-save',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(text: 'Save task'),
        ),
      );

      expect(result.success, isTrue);
      expect(tapCount, 1);
      expect(gestureCount, 0);
    },
  );

  test('tap auto activation rejects passive targets', () async {
    final registry = CockpitTargetRegistry(routeName: '/dashboard');
    var gestureCount = 0;

    registry.register(
      CockpitTarget(
        registrationId: 'operations-metric',
        text: 'Operations',
        routeName: '/dashboard',
        geometryProvider: () => const CockpitTargetGeometry(
          left: 20,
          top: 120,
          width: 220,
          height: 48,
          viewportLeft: 0,
          viewportTop: 0,
          viewportWidth: 430,
          viewportHeight: 800,
          viewId: 1,
        ),
      ),
    );

    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      gestureHandler: (_) async {
        gestureCount += 1;
      },
    );
    final result = await executor.execute(
      CockpitCommand(
        commandId: 'tap-operations-metric',
        commandType: CockpitCommandType.tap,
        locator: const CockpitLocator(text: 'Operations'),
      ),
    );

    expect(result.success, isFalse);
    expect(result.error?.code, CockpitCommandError.unsupportedCapabilityCode);
    expect(gestureCount, 0);
  });

  test(
    'tap resolves through the gesture path while the interaction recorder is active',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/editor');
      var tapCount = 0;
      var gestureCount = 0;

      registry.register(
        CockpitTarget(
          registrationId: 'save-task',
          text: 'Save task',
          routeName: '/editor',
          supportedCommands: const {CockpitCommandType.tap},
          onTap: () {
            tapCount += 1;
          },
          geometryProvider: () => const CockpitTargetGeometry(
            left: 20,
            top: 720,
            width: 220,
            height: 48,
            viewportLeft: 0,
            viewportTop: 0,
            viewportWidth: 430,
            viewportHeight: 800,
            viewId: 1,
          ),
        ),
      );

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        gestureHandler: (_) async {
          gestureCount += 1;
        },
        interactionRecorderActive: () => true,
      );
      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-save',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(text: 'Save task'),
        ),
      );

      expect(result.success, isTrue);
      // While recording, auto activation must emit real pointer events so the
      // capture layer records the tap — the direct callback path is skipped.
      expect(gestureCount, 1);
      expect(tapCount, 0);
    },
  );

  test('tap explicit gesture remains available for passive targets', () async {
    final registry = CockpitTargetRegistry(routeName: '/dashboard');
    var gestureCount = 0;

    registry.register(
      CockpitTarget(
        registrationId: 'operations-metric',
        text: 'Operations',
        routeName: '/dashboard',
        geometryProvider: () => const CockpitTargetGeometry(
          left: 20,
          top: 120,
          width: 220,
          height: 48,
          viewportLeft: 0,
          viewportTop: 0,
          viewportWidth: 430,
          viewportHeight: 800,
          viewId: 1,
        ),
      ),
    );

    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      gestureHandler: (_) async {
        gestureCount += 1;
      },
    );
    final result = await executor.execute(
      CockpitCommand(
        commandId: 'gesture-operations-metric',
        commandType: CockpitCommandType.tap,
        locator: const CockpitLocator(text: 'Operations'),
        parameters: const <String, Object?>{'activation': 'gesture'},
      ),
    );

    expect(result.success, isTrue, reason: result.error?.message);
    expect(gestureCount, 1);
  });

  test(
    'tap auto activation prefers route-committing direct callback over gesture',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/inbox');
      var tapCount = 0;
      var gestureCount = 0;

      registry.register(
        CockpitTarget(
          registrationId: 'open-editor',
          text: 'New task',
          routeName: '/inbox',
          supportedCommands: const {CockpitCommandType.tap},
          onTap: () {
            tapCount += 1;
            registry.routeName = '/editor';
          },
          geometryProvider: () => const CockpitTargetGeometry(
            left: 20,
            top: 720,
            width: 220,
            height: 48,
            viewportLeft: 0,
            viewportTop: 0,
            viewportWidth: 430,
            viewportHeight: 800,
            viewId: 1,
          ),
        ),
      );
      registry.register(
        const CockpitTarget(
          registrationId: 'editor-ready',
          text: 'Editor ready',
          routeName: '/editor',
        ),
      );

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        gestureHandler: (_) async {
          gestureCount += 1;
        },
        interactionPolicy: const CockpitInteractionPolicy(
          actionCommitTimeout: Duration(milliseconds: 40),
          routeTransitionVisualDelay: Duration.zero,
        ),
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'open-editor',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(text: 'New task', route: '/inbox'),
          parameters: const <String, Object?>{'expectedRouteName': '/editor'},
        ),
      );

      expect(result.success, isTrue);
      expect(tapCount, 1);
      expect(gestureCount, 0);
      expect(registry.routeName, '/editor');
    },
  );

  test(
    'tap gesture activation skips direct callbacks for registered targets',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/editor');
      var tapCount = 0;
      var gestureCount = 0;

      registry.register(
        CockpitTarget(
          registrationId: 'save-task',
          text: 'Save task',
          routeName: '/editor',
          supportedCommands: const {CockpitCommandType.tap},
          onTap: () {
            tapCount += 1;
          },
          geometryProvider: () => const CockpitTargetGeometry(
            left: 20,
            top: 720,
            width: 220,
            height: 48,
            viewportLeft: 0,
            viewportTop: 0,
            viewportWidth: 430,
            viewportHeight: 800,
            viewId: 1,
          ),
        ),
      );

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        gestureHandler: (_) async {
          gestureCount += 1;
        },
      );
      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-save',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(text: 'Save task'),
          parameters: const <String, Object?>{'activation': 'gesture'},
        ),
      );

      expect(result.success, isTrue);
      expect(tapCount, 0);
      expect(gestureCount, 1);
    },
  );

  test(
    'tap can opt into direct activation when callback semantics are desired',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/editor');
      var tapCount = 0;
      var gestureCount = 0;

      registry.register(
        CockpitTarget(
          registrationId: 'save-task',
          text: 'Save task',
          routeName: '/editor',
          supportedCommands: const {CockpitCommandType.tap},
          onTap: () {
            tapCount += 1;
          },
          geometryProvider: () => const CockpitTargetGeometry(
            left: 20,
            top: 720,
            width: 220,
            height: 48,
            viewportLeft: 0,
            viewportTop: 0,
            viewportWidth: 430,
            viewportHeight: 800,
            viewId: 1,
          ),
        ),
      );

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        gestureHandler: (_) async {
          gestureCount += 1;
        },
      );
      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-save',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(text: 'Save task'),
          parameters: const <String, Object?>{'activation': 'direct'},
        ),
      );

      expect(result.success, isTrue);
      expect(tapCount, 1);
      expect(gestureCount, 0);
    },
  );

  test('tap fails when an expected route is not reached', () async {
    final registry = CockpitTargetRegistry(routeName: '/inbox');
    var tapCount = 0;

    registry.register(
      CockpitTarget(
        registrationId: 'open-editor',
        text: 'New task',
        routeName: '/inbox',
        supportedCommands: const {CockpitCommandType.tap},
        onTap: () {
          tapCount += 1;
        },
      ),
    );

    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      interactionPolicy: const CockpitInteractionPolicy(
        actionCommitTimeout: Duration(milliseconds: 40),
        routeTransitionVisualDelay: Duration.zero,
      ),
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'open-editor',
        commandType: CockpitCommandType.tap,
        locator: const CockpitLocator(text: 'New task', route: '/inbox'),
        parameters: const <String, Object?>{'expectedRouteName': '/editor'},
      ),
    );

    expect(tapCount, 1);
    expect(result.success, isFalse);
    expect(result.error?.code, CockpitCommandError.timeoutCode);
    expect(
      result.error?.message,
      'Timed out waiting for route "/editor" after tap.',
    );
    expect(result.error?.details, containsPair('expectedRouteName', '/editor'));
    expect(result.error?.details, containsPair('routeName', '/inbox'));
  });

  test(
    'tap route failures include action diagnostics for root cause analysis',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/inbox');
      var tapCount = 0;

      registry.register(
        CockpitTarget(
          registrationId: 'open-editor',
          keyValue: 'open-task-editor-action',
          text: 'New task',
          typeName: 'TextButton',
          routeName: '/inbox',
          supportedCommands: const {CockpitCommandType.tap},
          onTap: () {
            tapCount += 1;
          },
          geometryProvider: () => const CockpitTargetGeometry(
            left: 24,
            top: 48,
            width: 128,
            height: 44,
            viewportLeft: 0,
            viewportTop: 0,
            viewportWidth: 800,
            viewportHeight: 600,
            viewId: 1,
          ),
        ),
      );

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        platform: 'macos',
        transportType: 'remoteSession',
        interactionPolicy: const CockpitInteractionPolicy(
          actionCommitTimeout: Duration(milliseconds: 40),
          routeTransitionVisualDelay: Duration.zero,
        ),
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'verify-open-editor',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(
            key: 'open-task-editor-action',
            text: 'New task',
            type: 'TextButton',
            route: '/inbox',
          ),
          parameters: const <String, Object?>{'expectedRouteName': '/editor'},
        ),
      );

      expect(tapCount, 1);
      expect(result.success, isFalse);
      final details = result.error!.details;
      final diagnostics =
          details['failureDiagnostics'] as Map<Object?, Object?>?;
      expect(diagnostics, isNotNull);
      expect(diagnostics, containsPair('schemaVersion', 1));
      expect(diagnostics, containsPair('platform', 'macos'));
      expect(diagnostics, containsPair('transportType', 'remoteSession'));
      expect(diagnostics, containsPair('commandId', 'verify-open-editor'));
      expect(diagnostics, containsPair('commandType', 'tap'));
      expect(diagnostics, containsPair('expectedRouteName', '/editor'));
      expect(diagnostics, containsPair('previousRouteName', '/inbox'));
      expect(diagnostics, containsPair('routeName', '/inbox'));
      expect(diagnostics, containsPair('routeChanged', false));
      expect(diagnostics, containsPair('uiFingerprintChanged', false));
      expect(diagnostics, containsPair('attemptedActivation', 'direct'));
      expect(diagnostics, containsPair('resolvedTarget', isA<Map>()));
      final resolvedTarget =
          diagnostics!['resolvedTarget'] as Map<Object?, Object?>;
      expect(resolvedTarget, containsPair('registrationId', 'open-editor'));
      expect(resolvedTarget, containsPair('key', 'open-task-editor-action'));
      expect(resolvedTarget, containsPair('text', 'New task'));
      expect(resolvedTarget, containsPair('type', 'TextButton'));
      expect(resolvedTarget, containsPair('route', '/inbox'));
      expect(
        resolvedTarget['supportedCommands'] as List<Object?>,
        contains('tap'),
      );
      expect(resolvedTarget, containsPair('hasDirectTap', true));
      expect(resolvedTarget, containsPair('hasSemanticTap', false));
      expect(resolvedTarget, containsPair('geometry', isA<Map>()));
      expect(diagnostics['visibleTextCandidates'] as List<Object?>, [
        'New task',
      ]);
      expect(diagnostics['recommendedNextStep'], contains('activation'));
    },
  );

  test(
    'tap route expectation timeout stays separate from hard timeout',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/inbox');

      registry.register(
        CockpitTarget(
          registrationId: 'open-editor',
          text: 'New task',
          routeName: '/inbox',
          supportedCommands: const {CockpitCommandType.tap},
          onTap: () {},
        ),
      );

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        interactionPolicy: const CockpitInteractionPolicy(
          actionCommitTimeout: Duration(milliseconds: 40),
          routeTransitionVisualDelay: Duration.zero,
        ),
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'open-editor',
          commandType: CockpitCommandType.tap,
          timeoutMs: 30000,
          locator: const CockpitLocator(text: 'New task', route: '/inbox'),
          parameters: const <String, Object?>{'expectedRouteName': '/editor'},
        ),
      );

      expect(result.success, isFalse);
      expect(
        result.error?.message,
        'Timed out waiting for route "/editor" after tap.',
      );
      expect(result.error?.details, containsPair('timeoutMs', 40));
      expect(
        result.error?.details,
        containsPair('expectedRouteName', '/editor'),
      );
    },
  );

  test('tap route expectation accepts explicit routeTimeoutMs', () async {
    final registry = CockpitTargetRegistry(routeName: '/inbox');

    registry.register(
      CockpitTarget(
        registrationId: 'open-editor',
        text: 'New task',
        routeName: '/inbox',
        supportedCommands: const {CockpitCommandType.tap},
        onTap: () {},
      ),
    );

    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      interactionPolicy: const CockpitInteractionPolicy(
        actionCommitTimeout: Duration(milliseconds: 40),
        routeTransitionVisualDelay: Duration.zero,
      ),
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'open-editor',
        commandType: CockpitCommandType.tap,
        timeoutMs: 30000,
        locator: const CockpitLocator(text: 'New task', route: '/inbox'),
        parameters: const <String, Object?>{
          'expectedRouteName': '/editor',
          'routeTimeoutMs': 80,
        },
      ),
    );

    expect(result.success, isFalse);
    expect(result.error?.details, containsPair('timeoutMs', 80));
  });

  test(
    'expected route waits can promote a discovered route before observer delivery',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/inbox');
      var routeVisible = false;
      registry.discoveredTargetsProvider = () => routeVisible
          ? const <CockpitTarget>[
              CockpitTarget(registrationId: 'editor', routeName: '/editor'),
            ]
          : const <CockpitTarget>[];
      registry.register(
        CockpitTarget(
          registrationId: 'open-editor',
          text: 'New task',
          routeName: '/inbox',
          supportedCommands: const {CockpitCommandType.tap},
          onTap: () {
            routeVisible = true;
          },
        ),
      );

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        routeNameSynchronizer: (routeName) {
          registry.routeName = routeName;
        },
        interactionPolicy: const CockpitInteractionPolicy(
          actionCommitTimeout: Duration(milliseconds: 40),
          routeTransitionVisualDelay: Duration.zero,
        ),
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'open-editor',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(text: 'New task', route: '/inbox'),
          parameters: const <String, Object?>{'expectedRouteName': '/editor'},
        ),
      );

      expect(result.success, isTrue);
      expect(registry.routeName, '/editor');
    },
  );

  test(
    'tap can opt into gesture activation when pointer semantics matter',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/editor');
      var tapCount = 0;
      var gestureCount = 0;

      registry.register(
        CockpitTarget(
          registrationId: 'save-task',
          text: 'Save task',
          routeName: '/editor',
          supportedCommands: const {CockpitCommandType.tap},
          onTap: () {
            tapCount += 1;
          },
          geometryProvider: () => const CockpitTargetGeometry(
            left: 20,
            top: 720,
            width: 220,
            height: 48,
            viewportLeft: 0,
            viewportTop: 0,
            viewportWidth: 430,
            viewportHeight: 800,
            viewId: 1,
          ),
        ),
      );

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        gestureHandler: (_) async {
          gestureCount += 1;
        },
      );
      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-save',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(text: 'Save task'),
          parameters: const {'activation': 'gesture'},
        ),
      );

      expect(result.success, isTrue);
      expect(tapCount, 0);
      expect(gestureCount, 1);
    },
  );

  test(
    'tap gesture activation defaults to mouse on desktop platforms',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/editor');
      final actions = <CockpitGestureAction>[];

      registry.register(
        CockpitTarget(
          registrationId: 'save-task',
          text: 'Save task',
          routeName: '/editor',
          supportedCommands: const {CockpitCommandType.tap},
          geometryProvider: () => const CockpitTargetGeometry(
            left: 20,
            top: 720,
            width: 220,
            height: 48,
            viewportLeft: 0,
            viewportTop: 0,
            viewportWidth: 430,
            viewportHeight: 800,
            viewId: 1,
          ),
        ),
      );

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        platform: 'macos',
        gestureHandler: (action) async {
          actions.add(action);
        },
      );
      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-save',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(text: 'Save task'),
          parameters: const <String, Object?>{'activation': 'gesture'},
        ),
      );

      expect(result.success, isTrue);
      expect(actions.single.pointerDeviceKind, PointerDeviceKind.mouse);
    },
  );

  test('tap gesture activation keeps touch as the mobile default', () async {
    final registry = CockpitTargetRegistry(routeName: '/editor');
    final actions = <CockpitGestureAction>[];

    registry.register(
      CockpitTarget(
        registrationId: 'save-task',
        text: 'Save task',
        routeName: '/editor',
        supportedCommands: const {CockpitCommandType.tap},
        geometryProvider: () => const CockpitTargetGeometry(
          left: 20,
          top: 720,
          width: 220,
          height: 48,
          viewportLeft: 0,
          viewportTop: 0,
          viewportWidth: 430,
          viewportHeight: 800,
          viewId: 1,
        ),
      ),
    );

    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      platform: 'android',
      gestureHandler: (action) async {
        actions.add(action);
      },
    );
    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-save',
        commandType: CockpitCommandType.tap,
        locator: const CockpitLocator(text: 'Save task'),
        parameters: const <String, Object?>{'activation': 'gesture'},
      ),
    );

    expect(result.success, isTrue);
    expect(actions.single.pointerDeviceKind, PointerDeviceKind.touch);
  });

  test('tap gesture activation honors explicit deviceKind', () async {
    final registry = CockpitTargetRegistry(routeName: '/editor');
    final actions = <CockpitGestureAction>[];

    registry.register(
      CockpitTarget(
        registrationId: 'save-task',
        text: 'Save task',
        routeName: '/editor',
        supportedCommands: const {CockpitCommandType.tap},
        geometryProvider: () => const CockpitTargetGeometry(
          left: 20,
          top: 720,
          width: 220,
          height: 48,
          viewportLeft: 0,
          viewportTop: 0,
          viewportWidth: 430,
          viewportHeight: 800,
          viewId: 1,
        ),
      ),
    );

    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      platform: 'macos',
      gestureHandler: (action) async {
        actions.add(action);
      },
    );
    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-save',
        commandType: CockpitCommandType.tap,
        locator: const CockpitLocator(text: 'Save task'),
        parameters: const <String, Object?>{
          'activation': 'gesture',
          'deviceKind': 'touch',
        },
      ),
    );

    expect(result.success, isTrue);
    expect(actions.single.pointerDeviceKind, PointerDeviceKind.touch);
  });

  test('longPress requires a locator', () async {
    final executor = InAppCockpitCommandExecutor(
      registry: CockpitTargetRegistry(routeName: '/checkout'),
      gestureHandler: (_) async {},
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-long-press',
        commandType: CockpitCommandType.longPress,
      ),
    );

    expect(result.success, isFalse);
    expect(
      result.error?.code,
      CockpitCommandError.invalidGestureParametersCode,
    );
  });

  test('tap can execute using explicit x and y coordinates', () async {
    CockpitGestureAction? capturedAction;
    final executor = InAppCockpitCommandExecutor(
      registry: CockpitTargetRegistry(routeName: '/canvas'),
      gestureHandler: (action) async {
        capturedAction = action;
      },
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-tap-at-point',
        commandType: CockpitCommandType.tap,
        parameters: const <String, Object?>{'x': 184.0, 'y': 296.0},
      ),
    );

    expect(result.success, isTrue);
    expect(capturedAction?.type, CockpitGestureActionType.tap);
    expect(capturedAction?.origin, const Offset(184, 296));
  });

  test(
    'drag can start from explicit start coordinates without a locator',
    () async {
      CockpitGestureAction? capturedAction;
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/canvas'),
        gestureHandler: (action) async {
          capturedAction = action;
        },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-drag-from-point',
          commandType: CockpitCommandType.drag,
          parameters: const <String, Object?>{
            'startX': 210.0,
            'startY': 420.0,
            'dx': -96.0,
            'dy': 48.0,
          },
        ),
      );

      expect(result.success, isTrue);
      expect(capturedAction?.type, CockpitGestureActionType.drag);
      expect(capturedAction?.origin, const Offset(210, 420));
      expect(capturedAction?.delta, const Offset(-96, 48));
    },
  );

  test('wheel forwards bounded pointer scroll parameters', () async {
    CockpitGestureAction? capturedAction;
    final executor = InAppCockpitCommandExecutor(
      registry: CockpitTargetRegistry(routeName: '/list'),
      gestureHandler: (action) async {
        capturedAction = action;
      },
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-wheel',
        commandType: CockpitCommandType.wheel,
        parameters: const <String, Object?>{
          'dx': 12.0,
          'dy': 80.0,
          'steps': 3,
          'intervalMs': 20,
          'deviceKind': 'trackpad',
        },
      ),
    );

    expect(result.success, isTrue);
    expect(capturedAction?.type, CockpitGestureActionType.wheel);
    expect(capturedAction?.delta, const Offset(12, 80));
    expect(capturedAction?.steps, 3);
    expect(capturedAction?.interval, const Duration(milliseconds: 20));
    expect(capturedAction?.pointerDeviceKind, PointerDeviceKind.trackpad);
  });

  test('clearNetworkActivity invokes the injected handler', () async {
    var clearCount = 0;
    final executor = InAppCockpitCommandExecutor(
      registry: CockpitTargetRegistry(routeName: '/checkout'),
      clearNetworkActivityHandler: () {
        clearCount += 1;
      },
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-clear-network',
        commandType: CockpitCommandType.clearNetworkActivity,
      ),
    );

    expect(result.success, isTrue);
    expect(clearCount, 1);
    expect(result.error, isNull);
  });

  test(
    'waitForNetworkIdle invokes the injected network idle handler',
    () async {
      Duration? capturedQuietWindow;
      Duration? capturedTimeout;
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/checkout'),
        waitForNetworkIdleHandler:
            ({required quietWindow, required timeout}) async {
              capturedQuietWindow = quietWindow;
              capturedTimeout = timeout;
              return true;
            },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-wait-network-idle',
          commandType: CockpitCommandType.waitForNetworkIdle,
          parameters: const <String, Object?>{'quietWindowMs': 180},
          timeoutMs: 1600,
        ),
      );

      expect(result.success, isTrue);
      expect(capturedQuietWindow, const Duration(milliseconds: 180));
      expect(capturedTimeout, const Duration(milliseconds: 1600));
    },
  );

  test('waitForUiIdle invokes the injected network idle handler', () async {
    Duration? capturedQuietWindow;
    Duration? capturedTimeout;
    final executor = InAppCockpitCommandExecutor(
      registry: CockpitTargetRegistry(routeName: '/checkout'),
      waitForNetworkIdleHandler:
          ({required quietWindow, required timeout}) async {
            capturedQuietWindow = quietWindow;
            capturedTimeout = timeout;
            return true;
          },
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-wait-ui-idle',
        commandType: CockpitCommandType.waitForUiIdle,
        parameters: const <String, Object?>{'quietWindowMs': 240},
        timeoutMs: 900,
      ),
    );

    expect(result.success, isTrue);
    expect(capturedQuietWindow, const Duration(milliseconds: 240));
    expect(capturedTimeout, isNotNull);
    expect(capturedTimeout!.inMilliseconds, inInclusiveRange(880, 900));
  });

  test('waitForUiIdle times out when the app never goes quiet', () async {
    final executor = InAppCockpitCommandExecutor(
      registry: CockpitTargetRegistry(routeName: '/checkout'),
      waitForNetworkIdleHandler:
          ({required quietWindow, required timeout}) async => false,
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-wait-ui-idle-timeout',
        commandType: CockpitCommandType.waitForUiIdle,
        parameters: const <String, Object?>{'quietWindowMs': 240},
        timeoutMs: 900,
      ),
    );

    expect(result.success, isFalse);
    expect(result.error?.code, CockpitCommandError.timeoutCode);
  });

  test('back invokes the injected navigator handler', () async {
    var backCount = 0;
    final executor = InAppCockpitCommandExecutor(
      registry: CockpitTargetRegistry(routeName: '/detail'),
      backNavigationHandler: () async {
        backCount += 1;
        return true;
      },
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-back',
        commandType: CockpitCommandType.back,
      ),
    );

    expect(result.success, isTrue);
    expect(backCount, 1);
  });

  test(
    'drag forwards optional holdDurationMs to the gesture handler',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/board');
      registry.register(
        CockpitTarget(
          registrationId: 'queue-card',
          keyValue: 'manual-queue-card-a',
          routeName: '/board',
        ),
      );

      CockpitGestureAction? capturedAction;
      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        gestureHandler: (action) async {
          capturedAction = action;
        },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-held-drag',
          commandType: CockpitCommandType.drag,
          locator: const CockpitLocator(key: 'manual-queue-card-a'),
          parameters: const <String, Object?>{
            'dx': -180.0,
            'dy': 0.0,
            'holdDurationMs': 650,
          },
        ),
      );

      expect(result.success, isTrue);
      expect(capturedAction?.type, CockpitGestureActionType.drag);
      expect(capturedAction?.holdDuration, const Duration(milliseconds: 650));
      expect(capturedAction?.delta, const Offset(-180, 0));
    },
  );

  test('rotate forwards rotationRadians to the gesture handler', () async {
    final registry = CockpitTargetRegistry(routeName: '/board');
    registry.register(
      CockpitTarget(
        registrationId: 'planning-surface',
        keyValue: 'planning-surface-canvas',
        routeName: '/board',
      ),
    );

    CockpitGestureAction? capturedAction;
    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      gestureHandler: (action) async {
        capturedAction = action;
      },
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-rotate',
        commandType: CockpitCommandType.rotate,
        locator: const CockpitLocator(key: 'planning-surface-canvas'),
        parameters: const <String, Object?>{
          'rotationRadians': 0.35,
          'startSpan': 88.0,
        },
      ),
    );

    expect(result.success, isTrue);
    expect(capturedAction?.type, CockpitGestureActionType.rotate);
    expect(capturedAction?.rotation, 0.35);
    expect(capturedAction?.startSpan, 88.0);
  });

  test(
    'panZoom validates that at least one gesture dimension changes',
    () async {
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/board'),
        gestureHandler: (_) async {},
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-panzoom-idle',
          commandType: CockpitCommandType.panZoom,
          parameters: const <String, Object?>{
            'scale': 1.0,
            'rotationRadians': 0.0,
            'panDx': 0.0,
            'panDy': 0.0,
          },
        ),
      );

      expect(result.success, isFalse);
      expect(
        result.error?.code,
        CockpitCommandError.invalidGestureParametersCode,
      );
    },
  );

  test(
    'fling can execute without an explicit target using viewport geometry',
    () async {
      CockpitGestureAction? capturedAction;
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/board'),
        gestureHandler: (action) async {
          capturedAction = action;
        },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-fling',
          commandType: CockpitCommandType.fling,
          parameters: const <String, Object?>{
            'dx': 0.0,
            'dy': -420.0,
            'durationMs': 88,
          },
        ),
      );

      expect(result.success, isTrue);
      expect(capturedAction?.type, CockpitGestureActionType.fling);
      expect(capturedAction?.delta, const Offset(0, -420));
      expect(capturedAction?.duration, const Duration(milliseconds: 88));
    },
  );

  test('assertText succeeds when the expected text is visible', () async {
    final registry = CockpitTargetRegistry(routeName: '/success');
    registry.register(
      CockpitTarget(
        registrationId: 'success',
        text: 'Hello, Alice',
        routeName: '/success',
      ),
    );

    final executor = InAppCockpitCommandExecutor(registry: registry);
    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-assert-text',
        commandType: CockpitCommandType.assertText,
        parameters: const {'text': 'Hello, Alice'},
      ),
    );

    expect(result.success, isTrue);
    expect(result.snapshot?['routeName'], '/success');
  });

  test('assertText probe skips settling and snapshot construction', () async {
    final registry = CockpitTargetRegistry(routeName: '/success')
      ..register(
        const CockpitTarget(
          registrationId: 'success',
          text: 'Hello, Alice',
          routeName: '/success',
        ),
      );
    var settleCount = 0;
    var snapshotCount = 0;
    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      postActionSettler: () async => settleCount += 1,
      snapshotProvider: ({options = const CockpitSnapshotOptions()}) {
        snapshotCount += 1;
        return CockpitSnapshot(routeName: registry.routeName);
      },
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-probe-text',
        commandType: CockpitCommandType.assertText,
        parameters: const <String, Object?>{
          'text': 'Hello, Alice',
          'probe': true,
        },
        timeoutMs: 500,
      ),
    );

    expect(result.success, isTrue);
    expect(result.snapshot, isNull);
    expect(settleCount, 0);
    expect(snapshotCount, 0);
  });

  test('assertText observes once after settling consumes its budget', () async {
    final registry = CockpitTargetRegistry(routeName: '/command-lab');
    registry.register(
      const CockpitTarget(
        registrationId: 'gesture-status',
        keyValue: 'lab-gesture-status',
        text: 'gesture:idle',
        routeName: '/command-lab',
      ),
    );
    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      postActionSettler: () =>
          Future<void>.delayed(const Duration(milliseconds: 40)),
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-short-condition-observation',
        commandType: CockpitCommandType.assertText,
        locator: const CockpitLocator(key: 'lab-gesture-status'),
        parameters: const <String, Object?>{'text': 'gesture:idle'},
        timeoutMs: 10,
      ),
    );

    expect(result.success, isTrue);
    expect(result.locatorResolution?.matchedValue, 'lab-gesture-status');
  });

  test(
    'assertVisible succeeds for the active route without target lookup',
    () async {
      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/today'),
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-assert-route',
          commandType: CockpitCommandType.assertVisible,
          locator: const CockpitLocator(route: '/today'),
        ),
      );

      expect(result.success, isTrue);
      expect(
        result.locatorResolution,
        const CockpitLocatorResolution(
          matchedKind: CockpitLocatorKind.route,
          matchedValue: '/today',
        ),
      );
      expect(result.snapshot?['routeName'], '/today');
    },
  );

  test(
    'assertText succeeds even when the live snapshot would truncate the expected text',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/success');
      for (
        var index = 0;
        index < CockpitTargetRegistry.liveSnapshotTargetLimit + 24;
        index += 1
      ) {
        registry.register(
          CockpitTarget(
            registrationId: 'target-$index',
            text: index == CockpitTargetRegistry.liveSnapshotTargetLimit + 8
                ? 'Work queue'
                : 'Noise target $index',
            routeName: '/success',
          ),
        );
      }

      final executor = InAppCockpitCommandExecutor(registry: registry);
      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-assert-truncated-text',
          commandType: CockpitCommandType.assertText,
          parameters: const {'text': 'Work queue'},
        ),
      );

      expect(result.success, isTrue);
      expect(result.snapshot?['routeName'], '/success');
    },
  );

  test('collectSnapshot defaults to baseline diagnostics', () async {
    CockpitSnapshotOptions? usedOptions;
    final executor = InAppCockpitCommandExecutor(
      registry: CockpitTargetRegistry(routeName: '/diagnostics'),
      snapshotProvider: ({options = const CockpitSnapshotOptions()}) {
        usedOptions = options;
        return CockpitSnapshot(
          routeName: '/diagnostics',
          diagnosticLevel: options.profile,
        );
      },
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-collect',
        commandType: CockpitCommandType.collectSnapshot,
      ),
    );

    expect(result.success, isTrue);
    expect(usedOptions?.profile, CockpitSnapshotProfile.baseline);
    expect(result.snapshot?['diagnosticLevel'], 'baseline');
  });

  test('successful actions honor command snapshot options', () async {
    final registry = CockpitTargetRegistry(routeName: '/inbox')
      ..register(
        CockpitTarget(
          registrationId: 'open-settings',
          keyValue: 'open-settings',
          routeName: '/inbox',
          supportedCommands: const <CockpitCommandType>{CockpitCommandType.tap},
          onTap: () {},
        ),
      );
    CockpitSnapshotOptions? usedOptions;
    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      snapshotProvider: ({options = const CockpitSnapshotOptions()}) {
        usedOptions = options;
        return CockpitSnapshot(routeName: registry.routeName);
      },
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-open-settings',
        commandType: CockpitCommandType.tap,
        locator: const CockpitLocator(key: 'open-settings'),
        snapshotOptions: const CockpitSnapshotOptions(maxTargets: 0),
      ),
    );

    expect(result.success, isTrue);
    expect(usedOptions?.maxTargets, 0);
  });

  test('waitFor succeeds when a target appears before timeout', () async {
    final registry = CockpitTargetRegistry(routeName: '/form');
    unawaited(
      Future<void>.delayed(const Duration(milliseconds: 10), () {
        registry.routeName = '/success';
        registry.register(
          CockpitTarget(
            registrationId: 'success',
            cockpitId: 'success_label',
            text: 'Hello, Alice',
            routeName: '/success',
          ),
        );
      }),
    );

    final executor = InAppCockpitCommandExecutor(registry: registry);
    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-wait-for',
        commandType: CockpitCommandType.waitFor,
        locator: const CockpitLocator(cockpitId: 'success_label'),
        timeoutMs: 500,
      ),
    );

    expect(result.success, isTrue);
    expect(result.locatorResolution?.matchedValue, 'success_label');
    expect(result.snapshot?['routeName'], '/success');
  });

  test('waitFor route probe uses readiness without a full snapshot', () async {
    final registry = CockpitTargetRegistry(routeName: '/editor')
      ..discoveredTargetsProvider = () {
        throw StateError(
          'A route probe must not enumerate the full discovered target set.',
        );
      }
      ..discoveredTargetsReadinessProbe =
          ({allowRouteFallback = true, routeName}) =>
              !allowRouteFallback && routeName == '/editor';
    var snapshotCount = 0;
    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      snapshotProvider: ({options = const CockpitSnapshotOptions()}) {
        snapshotCount += 1;
        return CockpitSnapshot(routeName: registry.routeName);
      },
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-probe-editor-route',
        commandType: CockpitCommandType.waitFor,
        parameters: const <String, Object?>{
          'routeName': '/editor',
          'probe': true,
        },
        timeoutMs: 500,
      ),
    );

    expect(result.success, isTrue);
    expect(result.snapshot, isNull);
    expect(snapshotCount, 0);
  });

  test('unmatched route probe skips full failure diagnostics', () async {
    final registry = CockpitTargetRegistry(routeName: '/inbox')
      ..discoveredTargetsProvider = () {
        throw StateError(
          'A condition probe failure must not enumerate discovered targets.',
        );
      };
    var snapshotCount = 0;
    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      snapshotProvider: ({options = const CockpitSnapshotOptions()}) {
        snapshotCount += 1;
        return CockpitSnapshot(routeName: registry.routeName);
      },
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-probe-missing-route',
        commandType: CockpitCommandType.waitFor,
        parameters: const <String, Object?>{
          'routeName': '/editor',
          'probe': true,
        },
        timeoutMs: 500,
      ),
    );

    expect(result.success, isFalse);
    expect(result.snapshot, isNull);
    expect(result.error?.details['failureDiagnostics'], isNull);
    expect(snapshotCount, 0);
  });

  test(
    'waitFor can require visible targets after the route is reached',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/inbox');
      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 10), () {
          registry.routeName = '/editor';
        }),
      );
      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 40), () {
          registry.register(
            CockpitTarget(
              registrationId: 'task-title',
              text: 'Task title',
              routeName: '/editor',
            ),
          );
        }),
      );

      final executor = InAppCockpitCommandExecutor(registry: registry);
      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-wait-for-editor-ready',
          commandType: CockpitCommandType.waitFor,
          timeoutMs: 500,
          parameters: const {
            'routeName': '/editor',
            'requireVisibleTargets': true,
          },
        ),
      );

      expect(result.success, isTrue);
      expect(result.locatorResolution?.matchedKind, CockpitLocatorKind.route);
      expect(result.snapshot?['routeName'], '/editor');
      expect(
        (result.snapshot?['visibleTargets'] as List<Object?>?) ?? const [],
        isNotEmpty,
      );
    },
  );

  test('waitFor route waits for route-ready targets by default', () async {
    final registry = CockpitTargetRegistry(routeName: '/editor');
    unawaited(
      Future<void>.delayed(const Duration(milliseconds: 40), () {
        registry.register(
          CockpitTarget(
            registrationId: 'task-title',
            text: 'Task title',
            routeName: '/editor',
          ),
        );
      }),
    );

    final executor = InAppCockpitCommandExecutor(registry: registry);
    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-wait-for-editor-default-ready',
        commandType: CockpitCommandType.waitFor,
        timeoutMs: 500,
        parameters: const {'routeName': '/editor'},
      ),
    );

    expect(result.success, isTrue);
    expect(result.locatorResolution?.matchedKind, CockpitLocatorKind.route);
    expect(
      (result.snapshot?['visibleTargets'] as List<Object?>?) ?? const [],
      isNotEmpty,
    );
  });

  test(
    'waitFor command timeout bounds a blocked post-action settler',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/inbox');
      final blockedSettler = Completer<void>();
      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        postActionSettler: () => blockedSettler.future,
        waitTickHandler: (_) async {},
      );

      final result = await executor
          .execute(
            CockpitCommand(
              commandId: 'wait-for-blocked-settler',
              commandType: CockpitCommandType.waitFor,
              parameters: const <String, Object?>{'routeName': '/detail'},
              timeoutMs: 30,
            ),
          )
          .timeout(const Duration(milliseconds: 500));

      expect(result.success, isFalse);
      expect(result.error?.code, CockpitCommandError.timeoutCode);
      expect(result.error?.details['routeName'], '/inbox');
    },
  );

  test('waitFor route can explicitly skip target readiness', () async {
    final registry = CockpitTargetRegistry(routeName: '/editor');

    final executor = InAppCockpitCommandExecutor(registry: registry);
    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-wait-for-editor-route-state-only',
        commandType: CockpitCommandType.waitFor,
        timeoutMs: 30,
        parameters: const {
          'routeName': '/editor',
          'requireVisibleTargets': false,
        },
      ),
    );

    expect(result.success, isTrue);
    expect(result.locatorResolution?.matchedKind, CockpitLocatorKind.route);
    expect((result.snapshot?['visibleTargets'] as List<Object?>?) ?? [], []);
  });

  test(
    'waitFor reports empty route target diagnostics when readiness times out',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/editor');

      final executor = InAppCockpitCommandExecutor(registry: registry);
      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-wait-for-editor-targets',
          commandType: CockpitCommandType.waitFor,
          timeoutMs: 30,
          parameters: const {
            'routeName': '/editor',
            'requireVisibleTargets': true,
          },
        ),
      );

      expect(result.success, isFalse);
      expect(result.error?.code, CockpitCommandError.timeoutCode);
      expect(result.error?.details['routeName'], '/editor');
      expect(result.error?.details['visibleTargetCount'], 0);
      expect(result.error?.details['emptyRouteHint'], contains('target'));
      expect(
        result.error?.details['targetDiscoveryDiagnostics'],
        containsPair('currentRouteName', '/editor'),
      );
    },
  );

  test(
    'waitFor route readiness ignores targets discovered only on another route',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/editor')
        ..discoveredTargetsProvider = () => const <CockpitTarget>[
          CockpitTarget(
            registrationId: 'inbox-new-task',
            text: 'New task',
            routeName: '/inbox',
            supportedCommands: {CockpitCommandType.tap},
          ),
        ];

      final executor = InAppCockpitCommandExecutor(registry: registry);
      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-wait-for-editor-strict-targets',
          commandType: CockpitCommandType.waitFor,
          timeoutMs: 30,
          parameters: const {
            'routeName': '/editor',
            'requireVisibleTargets': true,
          },
        ),
      );

      expect(result.success, isFalse);
      expect(result.error?.code, CockpitCommandError.timeoutCode);
      expect(result.error?.details['visibleTargetCount'], 1);
      expect(result.error?.details['routeReadyVisibleTargetCount'], 0);
    },
  );

  test('waitFor absent succeeds once the target disappears', () async {
    final registry = CockpitTargetRegistry(routeName: '/form');
    registry.register(
      const CockpitTarget(
        registrationId: 'spinner',
        keyValue: 'loading-spinner',
        routeName: '/form',
      ),
    );
    unawaited(
      Future<void>.delayed(const Duration(milliseconds: 10), () {
        registry.unregister('spinner');
      }),
    );

    final executor = InAppCockpitCommandExecutor(registry: registry);
    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-wait-for-spinner-gone',
        commandType: CockpitCommandType.waitFor,
        locator: const CockpitLocator(key: 'loading-spinner'),
        parameters: const <String, Object?>{'absent': true},
        timeoutMs: 500,
      ),
    );

    expect(result.success, isTrue);
    expect(result.snapshot?['routeName'], '/form');
  });

  test(
    'waitFor absent times out truthfully while text stays visible',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/form');
      registry.register(
        const CockpitTarget(
          registrationId: 'banner',
          text: 'Saving draft',
          routeName: '/form',
        ),
      );

      final executor = InAppCockpitCommandExecutor(registry: registry);
      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-wait-for-banner-gone',
          commandType: CockpitCommandType.waitFor,
          parameters: const <String, Object?>{
            'text': 'Saving draft',
            'absent': true,
          },
          timeoutMs: 40,
        ),
      );

      expect(result.success, isFalse);
      expect(result.error?.code, CockpitCommandError.timeoutCode);
      expect(result.error?.message, contains('to disappear'));
      expect(result.error?.message, contains('still present'));
      expect(result.error?.details['absent'], isTrue);
      expect(result.error?.details['waitCondition'], 'text "Saving draft"');
      expect(
        result.error?.details['visibleTextCandidates'],
        contains('Saving draft'),
      );
    },
  );

  test(
    'assert diagnostics win over the hard command timeout grace window',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/inbox');
      registry.register(
        const CockpitTarget(
          registrationId: 'headline',
          text: 'Inbox zero',
          routeName: '/inbox',
        ),
      );
      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        postActionSettler: () async {},
        waitTickHandler: (_) =>
            Future<void>.delayed(const Duration(milliseconds: 30)),
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'assert-text-detailed-failure',
          commandType: CockpitCommandType.assertText,
          parameters: const <String, Object?>{'text': 'Archive everything'},
          timeoutMs: 50,
        ),
      );

      expect(result.success, isFalse);
      expect(result.error?.code, CockpitCommandError.assertionFailedCode);
      expect(
        result.error?.details['visibleTextCandidates'],
        contains('Inbox zero'),
      );
    },
  );

  testWidgets(
    'tap stabilization waits for route-ready targets instead of inactive fallback targets',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/inbox');
      var tickCount = 0;
      registry.discoveredTargetsProvider = () => <CockpitTarget>[
        const CockpitTarget(
          registrationId: 'inbox-new-task',
          text: 'New task',
          routeName: '/inbox',
          supportedCommands: {CockpitCommandType.tap},
        ),
        if (tickCount >= 3)
          const CockpitTarget(
            registrationId: 'editor-title',
            text: 'Task title',
            routeName: '/editor',
          ),
      ];
      registry.register(
        CockpitTarget(
          registrationId: 'open-editor',
          text: 'New task',
          routeName: '/inbox',
          supportedCommands: const {CockpitCommandType.tap},
          onTap: () {
            registry.routeName = '/editor';
          },
        ),
      );

      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox.shrink(),
        ),
      );

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        waitTickHandler: (duration) async {
          tickCount += 1;
        },
      );
      final result = await executor.execute(
        CockpitCommand(
          commandId: 'open-editor',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(text: 'New task'),
        ),
      );

      expect(result.success, isTrue);
      expect(tickCount, greaterThanOrEqualTo(3));
      expect(result.snapshot?['routeName'], '/editor');
      expect(
        ((result.snapshot?['visibleTargets'] as List<Object?>?) ?? const [])
            .cast<Map<Object?, Object?>>()
            .any((target) => target['routeName'] == '/editor'),
        isTrue,
      );
    },
  );

  testWidgets(
    'waitFor can progress under fake async when waitTickHandler pumps frames',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/form');

      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox.shrink(),
        ),
      );
      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 10), () {
          registry.routeName = '/success';
          registry.register(
            CockpitTarget(
              registrationId: 'success',
              keyValue: 'success-key',
              routeName: '/success',
            ),
          );
        }),
      );

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        waitTickHandler: tester.pump,
      );
      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-wait-for-widget',
          commandType: CockpitCommandType.waitFor,
          locator: const CockpitLocator(key: 'success-key'),
          timeoutMs: 500,
        ),
      );

      expect(result.success, isTrue);
      expect(result.locatorResolution?.matchedValue, 'success-key');
      expect(result.snapshot?['routeName'], '/success');
    },
  );

  testWidgets(
    'tap drives scheduled route frames under flutter_test before waiting for route targets',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/inbox');

      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox.shrink(),
        ),
      );

      registry.register(
        CockpitTarget(
          registrationId: 'open-editor',
          text: 'Open editor',
          routeName: '/inbox',
          supportedCommands: const {CockpitCommandType.tap},
          onTap: () {
            registry.routeName = '/editor';
            registry.register(
              const CockpitTarget(
                registrationId: 'editor-ready',
                keyValue: 'editor-ready',
                routeName: '/editor',
              ),
            );
            WidgetsBinding.instance.scheduleFrame();
          },
        ),
      );

      var tickCount = 0;
      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        waitTickHandler: (duration) async {
          tickCount += 1;
          await tester.pump(duration);
        },
        interactionPolicy: const CockpitInteractionPolicy(
          preActionVisualDelay: Duration.zero,
          actionVisualDelay: Duration.zero,
          routeTransitionVisualDelay: Duration.zero,
          recordingActionVisualDelay: Duration.zero,
        ),
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'open-editor',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(text: 'Open editor'),
        ),
      );

      expect(result.success, isTrue);
      expect(tickCount, greaterThanOrEqualTo(1));
      expect(result.snapshot?['routeName'], '/editor');
    },
  );

  testWidgets('tap waits for async direct handlers before reporting success', (
    tester,
  ) async {
    final registry = CockpitTargetRegistry(routeName: '/inbox');

    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox.shrink(),
      ),
    );

    registry.register(
      CockpitTarget(
        registrationId: 'open-editor',
        text: 'Open editor',
        routeName: '/inbox',
        supportedCommands: const {CockpitCommandType.tap},
        onTap: () async {
          await Future<void>.delayed(const Duration(milliseconds: 32));
          registry.routeName = '/editor';
          registry.register(
            const CockpitTarget(
              registrationId: 'editor-ready',
              text: 'Editor ready',
              routeName: '/editor',
            ),
          );
        },
      ),
    );

    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      waitTickHandler: tester.pump,
      interactionPolicy: const CockpitInteractionPolicy(
        preActionVisualDelay: Duration.zero,
        actionVisualDelay: Duration.zero,
        routeTransitionVisualDelay: Duration.zero,
        recordingActionVisualDelay: Duration.zero,
      ),
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'open-editor',
        commandType: CockpitCommandType.tap,
        locator: const CockpitLocator(text: 'Open editor'),
      ),
    );

    expect(result.success, isTrue);
    expect(result.snapshot?['routeName'], '/editor');
    expect(
      ((result.snapshot?['visibleTargets'] as List<Object?>?) ?? const [])
          .cast<Map<Object?, Object?>>()
          .any(
            (target) =>
                target['routeName'] == '/editor' &&
                target['text'] == 'Editor ready',
          ),
      isTrue,
    );
  });

  testWidgets(
    'tap continues after a visible commit when an async handler represents a route lifetime',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/inbox');
      final routeLifetime = Completer<void>();

      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox.shrink(),
        ),
      );

      registry.register(
        CockpitTarget(
          registrationId: 'open-editor',
          text: 'Open editor',
          routeName: '/inbox',
          supportedCommands: const {CockpitCommandType.tap},
          onTap: () async {
            registry.routeName = '/editor';
            registry.register(
              const CockpitTarget(
                registrationId: 'editor-ready',
                text: 'Editor ready',
                routeName: '/editor',
              ),
            );
            await routeLifetime.future;
          },
        ),
      );

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        waitTickHandler: tester.pump,
        interactionPolicy: const CockpitInteractionPolicy(
          preActionVisualDelay: Duration.zero,
          actionCommitTimeout: Duration(milliseconds: 400),
          actionVisualDelay: Duration.zero,
          routeTransitionVisualDelay: Duration.zero,
          recordingActionVisualDelay: Duration.zero,
        ),
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'open-editor',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(text: 'Open editor'),
        ),
      );
      addTearDown(routeLifetime.complete);

      expect(result.success, isTrue);
      expect(routeLifetime.isCompleted, isFalse);
      expect(result.snapshot?['routeName'], '/editor');
      expect(
        (result.snapshot?['warnings'] as List<Object?>?) ?? const <Object?>[],
        isEmpty,
      );
    },
  );

  testWidgets(
    'tap returns committed route before the outer command timeout when the route callback stays pending',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/inbox');
      final routeLifetime = Completer<void>();

      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox.shrink(),
        ),
      );

      registry.register(
        CockpitTarget(
          registrationId: 'open-settings',
          tooltip: 'Settings',
          routeName: '/inbox',
          supportedCommands: const {CockpitCommandType.tap},
          onTap: () async {
            registry.routeName = '/settings';
            registry.register(
              const CockpitTarget(
                registrationId: 'sync-settings',
                text: 'Sync settings',
                routeName: '/settings',
              ),
            );
            await routeLifetime.future;
          },
        ),
      );

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        waitTickHandler: tester.pump,
        interactionPolicy: const CockpitInteractionPolicy(
          preActionVisualDelay: Duration.zero,
          actionCommitTimeout: Duration(milliseconds: 40),
          actionVisualDelay: Duration.zero,
          routeTransitionVisualDelay: Duration.zero,
          recordingActionVisualDelay: Duration.zero,
        ),
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'open-settings',
          commandType: CockpitCommandType.tap,
          timeoutMs: 80,
          locator: const CockpitLocator(tooltip: 'Settings', route: '/inbox'),
          parameters: const <String, Object?>{'expectedRouteName': '/settings'},
        ),
      );
      addTearDown(routeLifetime.complete);

      expect(result.success, isTrue);
      expect(routeLifetime.isCompleted, isFalse);
      expect(result.snapshot?['routeName'], '/settings');
      expect(
        ((result.snapshot?['visibleTargets'] as List<Object?>?) ?? const [])
            .cast<Map<Object?, Object?>>()
            .any(
              (target) =>
                  target['routeName'] == '/settings' &&
                  target['text'] == 'Sync settings',
            ),
        isTrue,
      );
    },
  );

  testWidgets(
    'tap on discovered async IconButton opens the expected route without completing the route lifetime future',
    (tester) async {
      FlutterCockpit.initialize(
        const FlutterCockpitConfiguration(initialRouteName: '/inbox'),
      );
      addTearDown(FlutterCockpit.dispose);

      final rootKey = GlobalKey<FlutterCockpitRootState>();
      final navigatorKey = GlobalKey<NavigatorState>();
      var settingsReturned = false;

      Future<void> openSettings() async {
        await navigatorKey.currentState!.pushNamed('/settings');
        settingsReturned = true;
      }

      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: MaterialApp(
            navigatorKey: navigatorKey,
            navigatorObservers: <NavigatorObserver>[
              FlutterCockpit.navigatorObserver,
            ],
            initialRoute: '/inbox',
            routes: <String, WidgetBuilder>{
              '/inbox': (context) => Scaffold(
                appBar: AppBar(
                  actions: <Widget>[
                    IconButton(
                      tooltip: 'Settings',
                      onPressed: openSettings,
                      icon: const Icon(Icons.tune),
                    ),
                  ],
                ),
                body: const Text('Inbox ready'),
              ),
              '/settings': (context) =>
                  const Scaffold(body: Text('Sync settings')),
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final executor = InAppCockpitCommandExecutor(
        registry: FlutterCockpit.binding.registry,
        snapshotProvider: rootKey.currentState!.snapshot,
        gestureHandler: rootKey.currentState!.performGesture,
        waitTickHandler: tester.pump,
        interactionPolicy: const CockpitInteractionPolicy(
          preActionVisualDelay: Duration.zero,
          actionVisualDelay: Duration.zero,
          routeTransitionVisualDelay: Duration.zero,
          recordingActionVisualDelay: Duration.zero,
        ),
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'open-settings',
          commandType: CockpitCommandType.tap,
          timeoutMs: 30000,
          locator: const CockpitLocator(tooltip: 'Settings', route: '/inbox'),
          parameters: const <String, Object?>{'expectedRouteName': '/settings'},
        ),
      );

      expect(result.success, isTrue);
      expect(settingsReturned, isFalse);
      expect(result.snapshot?['routeName'], '/settings');
      expect(
        ((result.snapshot?['visibleTargets'] as List<Object?>?) ?? const [])
            .cast<Map<Object?, Object?>>()
            .any(
              (target) =>
                  target['routeName'] == '/settings' &&
                  target['text'] == 'Sync settings',
            ),
        isTrue,
      );
    },
  );

  testWidgets(
    'tap auto falls back to gesture when direct activation does not reach the expected route',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/inbox');
      var directTapCount = 0;
      var gestureTapCount = 0;

      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox.shrink(),
        ),
      );

      registry.register(
        CockpitTarget(
          registrationId: 'open-settings',
          tooltip: 'Settings',
          routeName: '/inbox',
          supportedCommands: const {CockpitCommandType.tap},
          onTap: () {
            directTapCount += 1;
          },
        ),
      );

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        waitTickHandler: tester.pump,
        gestureHandler: (_) async {
          gestureTapCount += 1;
          registry.routeName = '/settings';
          registry.register(
            const CockpitTarget(
              registrationId: 'sync-settings',
              text: 'Sync settings',
              routeName: '/settings',
            ),
          );
        },
        interactionPolicy: const CockpitInteractionPolicy(
          preActionVisualDelay: Duration.zero,
          actionCommitTimeout: Duration(milliseconds: 40),
          actionVisualDelay: Duration.zero,
          routeTransitionVisualDelay: Duration.zero,
          recordingActionVisualDelay: Duration.zero,
        ),
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'open-settings',
          commandType: CockpitCommandType.tap,
          timeoutMs: 30000,
          locator: const CockpitLocator(tooltip: 'Settings', route: '/inbox'),
          parameters: const <String, Object?>{'expectedRouteName': '/settings'},
        ),
      );

      expect(result.success, isTrue);
      expect(directTapCount, 1);
      expect(gestureTapCount, 1);
      expect(result.snapshot?['routeName'], '/settings');
      expect(
        ((result.snapshot?['warnings'] as List<Object?>?) ?? const [])
            .cast<Map<Object?, Object?>>()
            .map((warning) => warning['code']),
        contains('autoActivationGestureFallback'),
      );
      expect(
        ((result.snapshot?['visibleTargets'] as List<Object?>?) ?? const [])
            .cast<Map<Object?, Object?>>()
            .any(
              (target) =>
                  target['routeName'] == '/settings' &&
                  target['text'] == 'Sync settings',
            ),
        isTrue,
      );
    },
  );

  testWidgets(
    'tap direct activation does not fall back to gesture when route expectation fails',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/inbox');
      var directTapCount = 0;
      var gestureTapCount = 0;

      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox.shrink(),
        ),
      );

      registry.register(
        CockpitTarget(
          registrationId: 'open-settings',
          tooltip: 'Settings',
          routeName: '/inbox',
          supportedCommands: const {CockpitCommandType.tap},
          onTap: () {
            directTapCount += 1;
          },
        ),
      );

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        waitTickHandler: tester.pump,
        gestureHandler: (_) async {
          gestureTapCount += 1;
          registry.routeName = '/settings';
        },
        interactionPolicy: const CockpitInteractionPolicy(
          preActionVisualDelay: Duration.zero,
          actionCommitTimeout: Duration(milliseconds: 40),
          actionVisualDelay: Duration.zero,
          routeTransitionVisualDelay: Duration.zero,
          recordingActionVisualDelay: Duration.zero,
        ),
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'open-settings-direct',
          commandType: CockpitCommandType.tap,
          timeoutMs: 30000,
          locator: const CockpitLocator(tooltip: 'Settings', route: '/inbox'),
          parameters: const <String, Object?>{
            'activation': 'direct',
            'expectedRouteName': '/settings',
          },
        ),
      );

      expect(result.success, isFalse);
      expect(result.error?.code, CockpitCommandError.timeoutCode);
      expect(directTapCount, 1);
      expect(gestureTapCount, 0);
      expect(registry.routeName, '/inbox');
      final diagnostics =
          result.error?.details['failureDiagnostics'] as Map<Object?, Object?>?;
      expect(diagnostics, containsPair('attemptedActivation', 'direct'));
      expect(
        ((result.snapshot?['warnings'] as List<Object?>?) ?? const [])
            .cast<Map<Object?, Object?>>()
            .map((warning) => warning['code']),
        isNot(contains('autoActivationGestureFallback')),
      );
    },
  );

  testWidgets(
    'tap action commit waits use lightweight route state before the final snapshot',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/inbox');
      final routeLifetime = Completer<void>();
      var snapshotCalls = 0;

      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox.shrink(),
        ),
      );

      registry.register(
        CockpitTarget(
          registrationId: 'open-editor',
          text: 'Open editor',
          routeName: '/inbox',
          supportedCommands: const {CockpitCommandType.tap},
          onTap: () async {
            registry.routeName = '/editor';
            registry.register(
              const CockpitTarget(
                registrationId: 'editor-ready',
                text: 'Editor ready',
                routeName: '/editor',
              ),
            );
            await routeLifetime.future;
          },
        ),
      );

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        snapshotProvider: ({options = const CockpitSnapshotOptions()}) {
          snapshotCalls += 1;
          return registry.snapshot();
        },
        waitTickHandler: tester.pump,
        interactionPolicy: const CockpitInteractionPolicy(
          preActionVisualDelay: Duration.zero,
          actionCommitTimeout: Duration(milliseconds: 400),
          actionVisualDelay: Duration.zero,
          routeTransitionVisualDelay: Duration.zero,
          recordingActionVisualDelay: Duration.zero,
        ),
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'open-editor',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(text: 'Open editor'),
        ),
      );
      addTearDown(routeLifetime.complete);

      expect(result.success, isTrue);
      expect(result.snapshot?['routeName'], '/editor');
      expect(snapshotCalls, 1);
    },
  );

  testWidgets('tap route stabilization bounds discovered target probes', (
    tester,
  ) async {
    final registry = CockpitTargetRegistry(routeName: '/inbox');
    final routeLifetime = Completer<void>();
    var discoveryCalls = 0;

    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox.shrink(),
      ),
    );

    registry.discoveredTargetsProvider = () {
      discoveryCalls += 1;
      if (registry.routeName != '/editor') {
        return const <CockpitTarget>[];
      }
      return const <CockpitTarget>[
        CockpitTarget(
          registrationId: 'editor-ready',
          text: 'Editor ready',
          routeName: '/editor',
        ),
      ];
    };
    registry.register(
      CockpitTarget(
        registrationId: 'open-editor',
        text: 'Open editor',
        routeName: '/inbox',
        supportedCommands: const {CockpitCommandType.tap},
        onTap: () async {
          registry.routeName = '/editor';
          await routeLifetime.future;
        },
      ),
    );

    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      waitTickHandler: tester.pump,
      interactionPolicy: const CockpitInteractionPolicy(
        preActionVisualDelay: Duration.zero,
        actionCommitTimeout: Duration(milliseconds: 400),
        actionVisualDelay: Duration.zero,
        routeTransitionVisualDelay: Duration.zero,
        recordingActionVisualDelay: Duration.zero,
      ),
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'open-editor',
        commandType: CockpitCommandType.tap,
        locator: const CockpitLocator(text: 'Open editor'),
      ),
    );
    addTearDown(routeLifetime.complete);

    expect(result.success, isTrue);
    expect(result.snapshot?['routeName'], '/editor');
    // 1 resolve + 1 pre-action fingerprint baseline + 1 route-ready probe +
    // 1 final live snapshot.
    expect(discoveryCalls, lessThanOrEqualTo(4));
  });

  testWidgets(
    'tap forwards async handler failures that happen before a visible commit',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/inbox');

      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox.shrink(),
        ),
      );

      registry.register(
        CockpitTarget(
          registrationId: 'open-editor',
          text: 'Open editor',
          routeName: '/inbox',
          supportedCommands: const {CockpitCommandType.tap},
          onTap: () async {
            await Future<void>.delayed(const Duration(milliseconds: 16));
            throw StateError('save failed');
          },
        ),
      );

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        waitTickHandler: tester.pump,
        interactionPolicy: const CockpitInteractionPolicy(
          preActionVisualDelay: Duration.zero,
          actionCommitTimeout: Duration(milliseconds: 400),
          actionVisualDelay: Duration.zero,
          routeTransitionVisualDelay: Duration.zero,
          recordingActionVisualDelay: Duration.zero,
        ),
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'open-editor',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(text: 'Open editor'),
        ),
      );

      expect(result.success, isFalse);
      expect(
        result.error?.code,
        CockpitCommandError.gestureExecutionFailedCode,
      );
      expect(result.error?.message, contains('save failed'));
    },
  );

  testWidgets(
    'tap on discovered Material controls commits route pushes before reporting success',
    (tester) async {
      FlutterCockpit.initialize(
        const FlutterCockpitConfiguration(initialRouteName: '/inbox'),
      );
      addTearDown(FlutterCockpit.dispose);

      final rootKey = GlobalKey<FlutterCockpitRootState>();

      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: MaterialApp(
            navigatorObservers: <NavigatorObserver>[
              FlutterCockpit.navigatorObserver,
            ],
            initialRoute: '/inbox',
            routes: <String, WidgetBuilder>{
              '/inbox': (context) => Scaffold(
                appBar: AppBar(
                  actions: <Widget>[
                    IconButton(
                      tooltip: 'Settings',
                      onPressed: () async {
                        await Navigator.of(context).pushNamed('/settings');
                      },
                      icon: const Icon(Icons.settings),
                    ),
                  ],
                ),
                body: Center(
                  child: TextButton.icon(
                    onPressed: () async {
                      await Navigator.of(context).pushNamed('/editor');
                    },
                    icon: const Icon(Icons.add),
                    label: const Text('New task'),
                  ),
                ),
              ),
              '/editor': (context) => Scaffold(
                appBar: AppBar(),
                body: const TextField(
                  decoration: InputDecoration(labelText: 'Task title'),
                ),
              ),
              '/settings': (context) =>
                  const Scaffold(body: Text('Sync settings')),
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final executor = InAppCockpitCommandExecutor(
        registry: FlutterCockpit.binding.registry,
        snapshotProvider: rootKey.currentState!.snapshot,
        gestureHandler: rootKey.currentState!.performGesture,
        waitTickHandler: tester.pump,
        interactionPolicy: const CockpitInteractionPolicy(
          preActionVisualDelay: Duration.zero,
          actionVisualDelay: Duration.zero,
          routeTransitionVisualDelay: Duration.zero,
          recordingActionVisualDelay: Duration.zero,
        ),
      );

      final openEditor = await executor.execute(
        CockpitCommand(
          commandId: 'open-editor',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(text: 'New task', route: '/inbox'),
        ),
      );

      expect(openEditor.success, isTrue);
      expect(openEditor.snapshot?['routeName'], '/editor');
      expect(
        ((openEditor.snapshot?['visibleTargets'] as List<Object?>?) ?? const [])
            .cast<Map<Object?, Object?>>()
            .any(
              (target) =>
                  target['routeName'] == '/editor' &&
                  target['text'] == 'Task title',
            ),
        isTrue,
      );

      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();

      final openSettings = await executor.execute(
        CockpitCommand(
          commandId: 'open-settings',
          commandType: CockpitCommandType.tap,
          timeoutMs: 30000,
          locator: const CockpitLocator(tooltip: 'Settings', route: '/inbox'),
          parameters: const <String, Object?>{'expectedRouteName': '/settings'},
        ),
      );

      expect(openSettings.success, isTrue);
      expect(openSettings.snapshot?['routeName'], '/settings');
      expect(
        ((openSettings.snapshot?['visibleTargets'] as List<Object?>?) ??
                const [])
            .cast<Map<Object?, Object?>>()
            .any(
              (target) =>
                  target['routeName'] == '/settings' &&
                  target['text'] == 'Sync settings',
            ),
        isTrue,
      );
    },
  );

  testWidgets(
    'tap on a route-lifetime Material button reports the pushed route before success',
    (tester) async {
      FlutterCockpit.initialize(
        const FlutterCockpitConfiguration(initialRouteName: '/inbox'),
      );
      addTearDown(FlutterCockpit.dispose);

      final rootKey = GlobalKey<FlutterCockpitRootState>();
      final navigatorKey = GlobalKey<NavigatorState>();
      var refreshAfterEditor = 0;

      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: MaterialApp(
            navigatorKey: navigatorKey,
            navigatorObservers: <NavigatorObserver>[
              FlutterCockpit.navigatorObserver,
            ],
            initialRoute: '/inbox',
            routes: <String, WidgetBuilder>{
              '/inbox': (context) => Scaffold(
                appBar: AppBar(
                  actions: <Widget>[
                    TextButton.icon(
                      onPressed: () async {
                        await navigatorKey.currentState!.pushNamed('/editor');
                        refreshAfterEditor += 1;
                      },
                      icon: const Icon(Icons.add),
                      label: const Text('New task'),
                    ),
                  ],
                ),
                body: const Text('Inbox ready'),
              ),
              '/editor': (context) => const Scaffold(
                body: TextField(
                  decoration: InputDecoration(labelText: 'Task title'),
                ),
              ),
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final executor = InAppCockpitCommandExecutor(
        registry: FlutterCockpit.binding.registry,
        snapshotProvider: rootKey.currentState!.snapshot,
        gestureHandler: rootKey.currentState!.performGesture,
        waitTickHandler: tester.pump,
        interactionPolicy: const CockpitInteractionPolicy(
          preActionVisualDelay: Duration.zero,
          actionVisualDelay: Duration.zero,
          routeTransitionVisualDelay: Duration.zero,
          recordingActionVisualDelay: Duration.zero,
        ),
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'open-editor',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(text: 'New task'),
        ),
      );

      expect(result.success, isTrue);
      expect(result.snapshot?['routeName'], '/editor');
      expect(refreshAfterEditor, 0);
    },
  );

  testWidgets(
    'tap uses the real gesture pipeline for discovered Material controls',
    (tester) async {
      FlutterCockpit.initialize(
        const FlutterCockpitConfiguration(initialRouteName: '/inbox'),
      );
      addTearDown(FlutterCockpit.dispose);

      final rootKey = GlobalKey<FlutterCockpitRootState>();
      var sawPointerDown = false;

      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: MaterialApp(
            navigatorObservers: <NavigatorObserver>[
              FlutterCockpit.navigatorObserver,
            ],
            initialRoute: '/inbox',
            routes: <String, WidgetBuilder>{
              '/inbox': (context) => Scaffold(
                body: Center(
                  child: Listener(
                    onPointerDown: (_) {
                      sawPointerDown = true;
                    },
                    child: TextButton(
                      onPressed: () {
                        if (sawPointerDown) {
                          Navigator.of(context).pushNamed('/editor');
                        }
                      },
                      child: const Text('New task'),
                    ),
                  ),
                ),
              ),
              '/editor': (context) =>
                  const Scaffold(body: Text('Editor ready')),
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final executor = InAppCockpitCommandExecutor(
        registry: FlutterCockpit.binding.registry,
        snapshotProvider: rootKey.currentState!.snapshot,
        gestureHandler: rootKey.currentState!.performGesture,
        waitTickHandler: tester.pump,
        interactionPolicy: const CockpitInteractionPolicy(
          preActionVisualDelay: Duration.zero,
          actionVisualDelay: Duration.zero,
          routeTransitionVisualDelay: Duration.zero,
          recordingActionVisualDelay: Duration.zero,
        ),
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'open-editor',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(text: 'New task'),
          parameters: const <String, Object?>{'activation': 'gesture'},
        ),
      );

      expect(result.success, isTrue);
      expect(sawPointerDown, isTrue);
    },
  );

  testWidgets(
    'scrollUntilVisible discovers a lazily built target after scrolling',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/list');

      await tester.pumpWidget(
        WidgetsApp(
          color: const Color(0xFFFFFFFF),
          builder: (context, child) {
            return CockpitSurface(
              routeName: '/list',
              registry: registry,
              child: Material(
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: ListView.builder(
                    itemCount: 40,
                    itemBuilder: (context, index) {
                      return SizedBox(
                        height: 96,
                        child: ListTile(
                          key: ValueKey<String>('task-$index'),
                          onTap: () {},
                          title: Text(
                            'Task $index',
                            key: ValueKey<String>('task-label-$index'),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            );
          },
        ),
      );
      await tester.pumpAndSettle();

      expect(
        registry.resolve(const CockpitLocator(key: 'task-39')).isSuccess,
        isFalse,
      );

      final surfaceState = tester.state<CockpitSurfaceState>(
        find.byType(CockpitSurface),
      );
      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        locatorProbe: surfaceState.probeVisibleLocator,
        snapshotProvider: surfaceState.snapshot,
        postActionSettler: () async {
          await tester.pump();
          await tester.pump();
        },
        scrollStepHandler:
            ({
              required reverse,
              required viewportFraction,
              scrollableKey,
              targetLocator,
              scrollableLocator,
              required duration,
              required gestureProfile,
              required continuous,
              required postScrollEnsureVisible,
            }) {
              return surfaceState.scrollByViewport(
                reverse: reverse,
                viewportFraction: viewportFraction,
                scrollableKey: scrollableKey,
                duration: duration,
                gestureProfile: gestureProfile,
                continuous: continuous,
                postScrollEnsureVisible: postScrollEnsureVisible,
              );
            },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'scroll-to-task-39',
          commandType: CockpitCommandType.scrollUntilVisible,
          locator: const CockpitLocator(key: 'task-39'),
          parameters: const <String, Object?>{
            'maxScrolls': 20,
            'viewportFraction': 0.9,
          },
        ),
      );

      expect(result.success, isTrue);
      expect(result.locatorResolution?.matchedKind, CockpitLocatorKind.key);
      expect(result.locatorResolution?.matchedValue, 'task-39');
      expect(
        registry.resolve(const CockpitLocator(key: 'task-39')).isSuccess,
        isTrue,
      );
    },
  );

  test('target resolution refreshes live discovery before resolving', () async {
    final registry = CockpitTargetRegistry(routeName: '/actions');
    var tapped = false;
    var refreshed = false;
    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      snapshotProvider: ({options = const CockpitSnapshotOptions()}) {
        if (!refreshed) {
          refreshed = true;
          registry.register(
            CockpitTarget(
              registrationId: 'project-create',
              cockpitId: 'project.create',
              routeName: '/actions',
              supportedCommands: const <CockpitCommandType>{
                CockpitCommandType.tap,
              },
              onTap: () {
                tapped = true;
              },
            ),
          );
        }
        return registry.snapshot();
      },
      postActionSettler: () async {},
      interactionPolicy: const CockpitInteractionPolicy(
        targetResolveTimeout: Duration.zero,
        targetResolvePollInterval: Duration.zero,
        uiIdleQuietWindow: Duration.zero,
        uiIdleTimeout: Duration.zero,
        preActionVisualDelay: Duration.zero,
        actionCommitTimeout: Duration.zero,
        actionVisualDelay: Duration.zero,
        routeTransitionVisualDelay: Duration.zero,
        recordingPreActionVisualDelay: Duration.zero,
        recordingActionVisualDelay: Duration.zero,
      ),
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'tap-refreshed-target',
        commandType: CockpitCommandType.tap,
        locator: const CockpitLocator(cockpitId: 'project.create'),
      ),
    );

    expect(result.success, isTrue);
    expect(refreshed, isTrue);
    expect(tapped, isTrue);
  });

  test(
    'scrollUntilVisible refreshes visible text before starting a search',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/actions');
      var refreshed = false;
      var scrollCount = 0;
      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        snapshotProvider: ({options = const CockpitSnapshotOptions()}) {
          if (!refreshed) {
            refreshed = true;
            registry.register(
              const CockpitTarget(
                registrationId: 'idempotency-description',
                text:
                    'The Idempotency key rides the invocation envelope, '
                    'never this object.',
                routeName: '/actions',
              ),
            );
          }
          return registry.snapshot();
        },
        postActionSettler: () async {},
        scrollStepHandler:
            ({
              required reverse,
              required viewportFraction,
              scrollableKey,
              targetLocator,
              scrollableLocator,
              required duration,
              required gestureProfile,
              required continuous,
              required postScrollEnsureVisible,
            }) async {
              scrollCount += 1;
              return const CockpitScrollStepResult(didScroll: true);
            },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'scroll-visible-description',
          commandType: CockpitCommandType.scrollUntilVisible,
          locator: const CockpitLocator(
            text: 'Idempotency key',
            matchMode: CockpitTextMatchMode.contains,
          ),
        ),
      );

      expect(result.success, isTrue);
      expect(refreshed, isTrue);
      expect(scrollCount, 0);
    },
  );

  test(
    'scrollUntilVisible rechecks a lazy target after post-scroll settle',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/settings');
      var scrolled = false;
      var registered = false;
      var scrollCount = 0;
      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        snapshotProvider: ({options = const CockpitSnapshotOptions()}) =>
            registry.snapshot(),
        postActionSettler: () async {
          if (!scrolled || registered) return;
          registered = true;
          registry.register(
            const CockpitTarget(
              registrationId: 'open-command-lab',
              text: 'Open command lab',
              routeName: '/settings',
            ),
          );
        },
        scrollStepHandler:
            ({
              required reverse,
              required viewportFraction,
              scrollableKey,
              targetLocator,
              scrollableLocator,
              required duration,
              required gestureProfile,
              required continuous,
              required postScrollEnsureVisible,
            }) async {
              scrollCount += 1;
              scrolled = true;
              return const CockpitScrollStepResult(
                didScroll: true,
                strategy: 'jumpTo',
                targetVisibilityObserved: true,
              );
            },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'scroll-open-command-lab',
          commandType: CockpitCommandType.scrollUntilVisible,
          locator: const CockpitLocator(text: 'Open command lab'),
        ),
      );

      expect(result.success, isTrue);
      expect(result.locatorResolution?.matchedKind, CockpitLocatorKind.text);
      expect(result.locatorResolution?.matchedValue, 'Open command lab');
      expect(scrollCount, 1);
    },
  );

  test(
    'scrollUntilVisible trusts target-probing steps without redundant settles',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/settings');
      var scrollCount = 0;
      var settleCount = 0;
      int? settleBaseline;
      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        snapshotProvider: ({options = const CockpitSnapshotOptions()}) =>
            registry.snapshot(),
        postActionSettler: () async {
          settleCount += 1;
        },
        scrollStepProbesTarget: true,
        scrollStepHandler:
            ({
              required reverse,
              required viewportFraction,
              scrollableKey,
              targetLocator,
              scrollableLocator,
              required duration,
              required gestureProfile,
              required continuous,
              required postScrollEnsureVisible,
            }) async {
              scrollCount += 1;
              settleBaseline ??= settleCount;
              if (scrollCount < 3) {
                expect(settleCount, settleBaseline);
                return const CockpitScrollStepResult(
                  didScroll: true,
                  strategy: 'jumpTo',
                  targetVisibilityObserved: true,
                );
              }
              registry.register(
                const CockpitTarget(
                  registrationId: 'open-command-lab',
                  text: 'Open command lab',
                  routeName: '/settings',
                ),
              );
              return const CockpitScrollStepResult(
                didScroll: true,
                strategy: 'jumpTo',
                targetVisibilityObserved: true,
                targetMounted: true,
                targetVisible: true,
              );
            },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'scroll-settled-probe',
          commandType: CockpitCommandType.scrollUntilVisible,
          locator: const CockpitLocator(text: 'Open command lab'),
        ),
      );

      expect(result.success, isTrue, reason: '${result.error?.details}');
      expect(scrollCount, 3);
      expect(settleCount, settleBaseline);
    },
  );

  testWidgets('scrollUntilVisible includes after-action screenshot evidence', (
    tester,
  ) async {
    final registry = CockpitTargetRegistry(routeName: '/list');
    var capturedRequestName = '';

    await tester.pumpWidget(
      WidgetsApp(
        color: const Color(0xFFFFFFFF),
        builder: (context, child) {
          return CockpitSurface(
            routeName: '/list',
            registry: registry,
            child: Material(
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: ListView.builder(
                  itemCount: 30,
                  itemBuilder: (context, index) {
                    return SizedBox(
                      height: 96,
                      child: ListTile(
                        key: ValueKey<String>('evidence-task-$index'),
                        onTap: () {},
                        title: Text('Evidence Task $index'),
                      ),
                    );
                  },
                ),
              ),
            ),
          );
        },
      ),
    );
    await tester.pumpAndSettle();

    final surfaceState = tester.state<CockpitSurfaceState>(
      find.byType(CockpitSurface),
    );
    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      snapshotProvider: surfaceState.snapshot,
      screenshotInspector: const _PassThroughScreenshotInspector(),
      captureHandler: (request) async {
        capturedRequestName = request.name;
        return CockpitCaptureResult(
          screenshot: CockpitCapturedScreenshot(
            artifact: CockpitArtifactRef(
              role: 'screenshot',
              relativePath: 'screenshots/${request.name}.png',
            ),
            bytes: _opaquePng,
            snapshot: surfaceState.snapshot(),
          ),
          requestedProfile: CockpitCaptureProfile.acceptance,
          resolvedCaptureKind: CockpitCaptureKind.flutterView,
        );
      },
      postActionSettler: () async {
        await tester.pump();
        await tester.pump();
      },
      scrollStepHandler:
          ({
            required reverse,
            required viewportFraction,
            scrollableKey,
            targetLocator,
            scrollableLocator,
            required duration,
            required gestureProfile,
            required continuous,
            required postScrollEnsureVisible,
          }) {
            return surfaceState.scrollByViewport(
              reverse: reverse,
              viewportFraction: viewportFraction,
              scrollableKey: scrollableKey,
              duration: duration,
              gestureProfile: gestureProfile,
              continuous: continuous,
              postScrollEnsureVisible: postScrollEnsureVisible,
            );
          },
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'scroll-evidence-task-29',
        commandType: CockpitCommandType.scrollUntilVisible,
        locator: const CockpitLocator(key: 'evidence-task-29'),
        capturePolicy: CockpitCapturePolicy.afterAction,
        captureFailurePolicy: CockpitCaptureFailurePolicy.degradeCommand,
        screenshotRequest: const CockpitScreenshotRequest(
          reason: CockpitScreenshotReason.afterAction,
          name: 'scroll-evidence-task-29',
          includeSnapshot: true,
          attachToStep: true,
          snapshotOptions: CockpitSnapshotOptions.live(),
        ),
        parameters: const <String, Object?>{
          'maxScrolls': 20,
          'viewportFraction': 0.9,
        },
      ),
    );

    expect(result.success, isTrue);
    expect(capturedRequestName, 'scroll-evidence-task-29');
    expect(result.artifacts.map((artifact) => artifact.relativePath), [
      'screenshots/scroll-evidence-task-29.png',
    ]);
    expect(result.resolvedCaptureKind, CockpitCaptureKind.flutterView);
  });

  testWidgets(
    'scrollUntilVisible succeeds when a keyed target becomes visible on the final scrollable viewport',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/settings');

      await tester.pumpWidget(
        WidgetsApp(
          color: const Color(0xFFFFFFFF),
          builder: (context, child) {
            return CockpitSurface(
              routeName: '/settings',
              registry: registry,
              child: Material(
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: ListView(
                    children: <Widget>[
                      const SizedBox(height: 900),
                      FilledButton(
                        key: const ValueKey<String>(
                          'settings-debug-log-button',
                        ),
                        onPressed: () {},
                        child: const Text('Emit debug log'),
                      ),
                      const SizedBox(height: 40),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      );
      await tester.pumpAndSettle();

      final surfaceState = tester.state<CockpitSurfaceState>(
        find.byType(CockpitSurface),
      );
      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        snapshotProvider: surfaceState.snapshot,
        postActionSettler: () async {
          await tester.pump();
          await tester.pump();
        },
        scrollStepHandler:
            ({
              required reverse,
              required viewportFraction,
              scrollableKey,
              targetLocator,
              scrollableLocator,
              required duration,
              required gestureProfile,
              required continuous,
              required postScrollEnsureVisible,
            }) {
              return surfaceState.scrollByViewport(
                reverse: reverse,
                viewportFraction: viewportFraction,
                scrollableKey: scrollableKey,
                targetLocator: targetLocator,
                scrollableLocator: scrollableLocator,
                duration: duration,
                gestureProfile: gestureProfile,
                continuous: continuous,
                postScrollEnsureVisible: postScrollEnsureVisible,
              );
            },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'scroll-to-debug-log-button',
          commandType: CockpitCommandType.scrollUntilVisible,
          locator: const CockpitLocator(
            key: 'settings-debug-log-button',
            ancestor: CockpitLocator(route: '/settings'),
          ),
          parameters: const <String, Object?>{
            'maxScrolls': 3,
            'viewportFraction': 0.65,
            'scrollableLocator': <String, Object?>{
              'type': 'ListView',
              'route': '/settings',
            },
          },
        ),
      );

      expect(result.success, isTrue);
      expect(result.locatorResolution?.matchedKind, CockpitLocatorKind.key);
      expect(
        result.locatorResolution?.matchedValue,
        'settings-debug-log-button',
      );
    },
  );

  testWidgets(
    'scrollUntilVisible stops probing before a newly visible target is pushed under a sticky overlay',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/settings');

      await tester.pumpWidget(
        WidgetsApp(
          color: const Color(0xFFFFFFFF),
          builder: (context, child) {
            return Center(
              child: SizedBox(
                width: 320,
                height: 320,
                child: CockpitSurface(
                  routeName: '/settings',
                  registry: registry,
                  child: Material(
                    child: Directionality(
                      textDirection: TextDirection.ltr,
                      child: Stack(
                        children: <Widget>[
                          ListView(
                            key: const ValueKey<String>('settings-list'),
                            padding: EdgeInsets.zero,
                            children: <Widget>[
                              SizedBox(height: 330),
                              SizedBox(
                                height: 24,
                                child: FilledButton(
                                  key: const ValueKey<String>(
                                    'settings-danger-zone',
                                  ),
                                  onPressed: () {},
                                  child: const Text('Danger zone'),
                                ),
                              ),
                              const SizedBox(height: 600),
                            ],
                          ),
                          Align(
                            alignment: Alignment.topCenter,
                            child: GestureDetector(
                              onTap: () {},
                              behavior: HitTestBehavior.opaque,
                              child: Container(
                                height: 96,
                                color: const Color(0xFF101214),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      );
      await tester.pumpAndSettle();

      final surfaceState = tester.state<CockpitSurfaceState>(
        find.byType(CockpitSurface),
      );
      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        snapshotProvider: surfaceState.snapshot,
        postActionSettler: () async {
          await tester.pump();
          await tester.pump();
        },
        scrollStepHandler:
            ({
              required reverse,
              required viewportFraction,
              scrollableKey,
              targetLocator,
              scrollableLocator,
              required duration,
              required gestureProfile,
              required continuous,
              required postScrollEnsureVisible,
            }) {
              return surfaceState.scrollByViewport(
                reverse: reverse,
                viewportFraction: viewportFraction,
                scrollableKey: scrollableKey,
                targetLocator: targetLocator,
                scrollableLocator: scrollableLocator,
                duration: duration,
                gestureProfile: gestureProfile,
                continuous: continuous,
                postScrollEnsureVisible: postScrollEnsureVisible,
              );
            },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'scroll-to-danger-zone-before-overlay',
          commandType: CockpitCommandType.scrollUntilVisible,
          locator: const CockpitLocator(
            key: 'settings-danger-zone',
            ancestor: CockpitLocator(route: '/settings'),
          ),
          parameters: const <String, Object?>{
            'maxScrolls': 1,
            'viewportFraction': 0.8,
            'scrollableLocator': <String, Object?>{
              'key': 'settings-list',
              'type': 'ListView',
              'route': '/settings',
            },
          },
        ),
      );

      expect(result.success, isTrue);
      expect(result.locatorResolution?.matchedKind, CockpitLocatorKind.key);
      expect(result.locatorResolution?.matchedValue, 'settings-danger-zone');
    },
  );

  testWidgets(
    'scrollUntilVisible falls back to the opposite direction after hitting the wrong scroll boundary',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/settings');
      final controller = ScrollController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        WidgetsApp(
          color: const Color(0xFFFFFFFF),
          builder: (context, child) {
            return SizedBox(
              width: 320,
              height: 320,
              child: CockpitSurface(
                routeName: '/settings',
                registry: registry,
                child: Material(
                  child: Directionality(
                    textDirection: TextDirection.ltr,
                    child: ListView.builder(
                      key: const ValueKey<String>('settings-list'),
                      controller: controller,
                      itemCount: 24,
                      itemBuilder: (context, index) {
                        return SizedBox(
                          height: 96,
                          child: ListTile(
                            key: ValueKey<String>('settings-item-$index'),
                            title: Text('Settings item $index'),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      );
      await tester.pumpAndSettle();

      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();

      final surfaceState = tester.state<CockpitSurfaceState>(
        find.byType(CockpitSurface),
      );
      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        snapshotProvider: surfaceState.snapshot,
        postActionSettler: () async {
          await tester.pump();
          await tester.pump();
        },
        scrollStepHandler:
            ({
              required reverse,
              required viewportFraction,
              scrollableKey,
              targetLocator,
              scrollableLocator,
              required duration,
              required gestureProfile,
              required continuous,
              required postScrollEnsureVisible,
            }) {
              return surfaceState.scrollByViewport(
                reverse: reverse,
                viewportFraction: viewportFraction,
                scrollableKey: scrollableKey,
                targetLocator: targetLocator,
                scrollableLocator: scrollableLocator,
                duration: duration,
                gestureProfile: gestureProfile,
                continuous: continuous,
                postScrollEnsureVisible: postScrollEnsureVisible,
              );
            },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'scroll-recover-wrong-direction',
          commandType: CockpitCommandType.scrollUntilVisible,
          locator: const CockpitLocator(
            key: 'settings-item-18',
            ancestor: CockpitLocator(route: '/settings'),
          ),
          parameters: const <String, Object?>{
            'maxScrolls': 3,
            'viewportFraction': 0.65,
            'scrollableLocator': <String, Object?>{
              'key': 'settings-list',
              'type': 'ListView',
              'route': '/settings',
            },
          },
        ),
      );

      expect(result.success, isTrue);
      expect(result.locatorResolution?.matchedKind, CockpitLocatorKind.key);
      expect(result.locatorResolution?.matchedValue, 'settings-item-18');
    },
  );

  test(
    'scrollUntilVisible gives the opposite direction a complete search budget',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/list');
      var forwardAttempts = 0;
      var reverseAttempts = 0;

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        postActionSettler: () async {},
        scrollStepHandler:
            ({
              required reverse,
              required viewportFraction,
              scrollableKey,
              targetLocator,
              scrollableLocator,
              required duration,
              required gestureProfile,
              required continuous,
              required postScrollEnsureVisible,
            }) async {
              if (!reverse) {
                forwardAttempts += 1;
                if (forwardAttempts < 3) {
                  return CockpitScrollStepResult(
                    didScroll: true,
                    pixelsBefore: (forwardAttempts - 1) * 100,
                    pixelsAfter: forwardAttempts * 100,
                    minScrollExtent: 0,
                    maxScrollExtent: 200,
                  );
                }
                return const CockpitScrollStepResult(
                  didScroll: false,
                  pixelsBefore: 200,
                  pixelsAfter: 200,
                  nextPixels: 200,
                  minScrollExtent: 0,
                  maxScrollExtent: 200,
                );
              }

              reverseAttempts += 1;
              if (reverseAttempts == 2) {
                registry.register(
                  const CockpitTarget(
                    registrationId: 'target-above',
                    keyValue: 'target-above',
                    routeName: '/list',
                  ),
                );
              }
              return CockpitScrollStepResult(
                didScroll: true,
                pixelsBefore: 200 - ((reverseAttempts - 1) * 100),
                pixelsAfter: 200 - (reverseAttempts * 100),
                minScrollExtent: 0,
                maxScrollExtent: 200,
              );
            },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'search-both-directions',
          commandType: CockpitCommandType.scrollUntilVisible,
          locator: const CockpitLocator(key: 'target-above'),
          parameters: const <String, Object?>{'maxScrolls': 3},
        ),
      );

      expect(result.success, isTrue);
      expect(forwardAttempts, 3);
      expect(reverseAttempts, 2);
    },
  );

  test(
    'scrollUntilVisible searches the next scrollable candidate independently',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/split');
      final attemptedCandidates = <int>[];

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        postActionSettler: () async {},
        scrollStepHandler:
            ({
              required reverse,
              required viewportFraction,
              scrollableKey,
              targetLocator,
              scrollableLocator,
              required duration,
              required gestureProfile,
              required continuous,
              required postScrollEnsureVisible,
            }) async {
              final candidateIndex = scrollableLocator?.index ?? 0;
              attemptedCandidates.add(candidateIndex);
              if (candidateIndex == 0) {
                return const CockpitScrollStepResult(
                  didScroll: false,
                  scrollableCandidateIndex: 0,
                  scrollableCandidateCount: 2,
                  pixelsBefore: 0,
                  pixelsAfter: 0,
                  nextPixels: 0,
                  minScrollExtent: 0,
                  maxScrollExtent: 0,
                );
              }

              registry.register(
                const CockpitTarget(
                  registrationId: 'detail-target',
                  keyValue: 'detail-target',
                  routeName: '/split',
                ),
              );
              return const CockpitScrollStepResult(
                didScroll: true,
                scrollableCandidateIndex: 1,
                scrollableCandidateCount: 2,
              );
            },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'search-split-pane',
          commandType: CockpitCommandType.scrollUntilVisible,
          locator: const CockpitLocator(key: 'detail-target'),
          parameters: const <String, Object?>{'maxScrolls': 2},
        ),
      );

      expect(result.success, isTrue);
      expect(attemptedCandidates, <int>[0, 0, 1]);
      expect(result.locatorResolution?.matchedValue, 'detail-target');
    },
  );

  testWidgets(
    'scrollUntilVisible reveals a lazy nested target through every ancestor viewport',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/nested-search');
      final outerController = ScrollController();
      final innerController = ScrollController();
      addTearDown(outerController.dispose);
      addTearDown(innerController.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 320,
            height: 320,
            child: CockpitSurface(
              routeName: '/nested-search',
              registry: registry,
              child: SingleChildScrollView(
                key: const ValueKey<String>('outer-nested'),
                controller: outerController,
                child: Column(
                  children: <Widget>[
                    const SizedBox(height: 560),
                    SizedBox(
                      height: 200,
                      child: ListView.builder(
                        key: const ValueKey<String>('inner-nested'),
                        controller: innerController,
                        itemCount: 20,
                        itemBuilder: (context, index) {
                          return SizedBox(
                            key: ValueKey<String>('nested-item-$index'),
                            height: 72,
                            child: Text('Nested item $index'),
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 360),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final surfaceState = tester.state<CockpitSurfaceState>(
        find.byType(CockpitSurface),
      );
      final attemptedScrollables = <String>[];
      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        snapshotProvider: surfaceState.snapshot,
        postActionSettler: () async {
          await tester.pump();
          await tester.pump();
        },
        interactionPolicy: const CockpitInteractionPolicy(
          preActionVisualDelay: Duration.zero,
          actionVisualDelay: Duration.zero,
          routeTransitionVisualDelay: Duration.zero,
          recordingActionVisualDelay: Duration.zero,
          uiIdleQuietWindow: Duration.zero,
          uiIdleTimeout: Duration.zero,
        ),
        ensureVisibleHandler:
            ({
              required locator,
              required duration,
              required alignment,
              required padding,
              required offset,
            }) {
              return surfaceState.ensureLocatorVisible(
                locator,
                duration: duration,
                alignment: alignment,
                padding: padding,
                offset: offset,
              );
            },
        scrollStepHandler:
            ({
              required reverse,
              required viewportFraction,
              scrollableKey,
              targetLocator,
              scrollableLocator,
              required duration,
              required gestureProfile,
              required continuous,
              required postScrollEnsureVisible,
            }) async {
              final step = await surfaceState.scrollByViewport(
                reverse: reverse,
                viewportFraction: viewportFraction,
                scrollableKey: scrollableKey,
                targetLocator: targetLocator,
                scrollableLocator: scrollableLocator,
                duration: duration,
                gestureProfile: gestureProfile,
                continuous: continuous,
                postScrollEnsureVisible: postScrollEnsureVisible,
              );
              if (step.scrollableKey case final key?) {
                attemptedScrollables.add(key);
              }
              return step;
            },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'search-nested-scrollables',
          commandType: CockpitCommandType.scrollUntilVisible,
          locator: const CockpitLocator(key: 'nested-item-14'),
          parameters: const <String, Object?>{
            'maxScrolls': 10,
            'viewportFraction': 0.8,
          },
        ),
      );

      expect(
        result.success,
        isTrue,
        reason: '${result.error?.message}\n${result.error?.details}',
      );
      expect(outerController.offset, greaterThan(0));
      expect(innerController.offset, greaterThan(0));
      expect(attemptedScrollables, isNotEmpty);
      expect(attemptedScrollables.first, 'inner-nested');

      final outerRect = tester.getRect(
        find.byKey(const ValueKey<String>('outer-nested')),
      );
      final innerRect = tester.getRect(
        find.byKey(const ValueKey<String>('inner-nested')),
      );
      final targetRect = tester.getRect(
        find.byKey(const ValueKey<String>('nested-item-14')),
      );
      expect(targetRect.top, greaterThanOrEqualTo(outerRect.top - 0.5));
      expect(targetRect.bottom, lessThanOrEqualTo(outerRect.bottom + 0.5));
      expect(targetRect.top, greaterThanOrEqualTo(innerRect.top - 0.5));
      expect(targetRect.bottom, lessThanOrEqualTo(innerRect.bottom + 0.5));
    },
  );

  testWidgets(
    'scrollUntilVisible treats visible passive text as visible when its ancestor owns the hit',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/stack');

      await tester.pumpWidget(
        WidgetsApp(
          color: const Color(0xFFFFFFFF),
          builder: (context, child) {
            return CockpitSurface(
              routeName: '/stack',
              registry: registry,
              child: Material(
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: ListView(
                    children: <Widget>[
                      GestureDetector(
                        onTap: () {},
                        behavior: HitTestBehavior.opaque,
                        child: const Padding(
                          padding: EdgeInsets.fromLTRB(24, 420, 24, 24),
                          child: Text('Acceptance bundles'),
                        ),
                      ),
                      const SizedBox(height: 320),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      );
      await tester.pumpAndSettle();

      final surfaceState = tester.state<CockpitSurfaceState>(
        find.byType(CockpitSurface),
      );
      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        snapshotProvider: surfaceState.snapshot,
        postActionSettler: () async {
          await tester.pump();
          await tester.pump();
        },
        scrollStepHandler:
            ({
              required reverse,
              required viewportFraction,
              scrollableKey,
              targetLocator,
              scrollableLocator,
              required duration,
              required gestureProfile,
              required continuous,
              required postScrollEnsureVisible,
            }) async {
              return const CockpitScrollStepResult(didScroll: false);
            },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'scroll-passive-text-hit-owned-by-ancestor',
          commandType: CockpitCommandType.scrollUntilVisible,
          locator: const CockpitLocator(text: 'Acceptance bundles'),
          parameters: const <String, Object?>{'maxScrolls': 1},
        ),
      );

      expect(result.success, isTrue);
    },
  );

  testWidgets(
    'scrollUntilVisible treats visible passive row text as visible without a hit-testable ancestor',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/stack');

      await tester.pumpWidget(
        WidgetsApp(
          color: const Color(0xFFFFFFFF),
          builder: (context, child) {
            return CockpitSurface(
              routeName: '/stack',
              registry: registry,
              child: Material(
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: ListView(
                    children: const <Widget>[
                      SizedBox(height: 420),
                      Padding(
                        padding: EdgeInsets.symmetric(horizontal: 24),
                        child: Row(
                          children: <Widget>[
                            Expanded(child: Text('Acceptance bundles')),
                            SizedBox(width: 16),
                            Expanded(
                              child: Text('Review screenshots and recordings.'),
                            ),
                          ],
                        ),
                      ),
                      SizedBox(height: 320),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      );
      await tester.pumpAndSettle();

      final surfaceState = tester.state<CockpitSurfaceState>(
        find.byType(CockpitSurface),
      );
      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        snapshotProvider: surfaceState.snapshot,
        postActionSettler: () async {
          await tester.pump();
          await tester.pump();
        },
        scrollStepHandler:
            ({
              required reverse,
              required viewportFraction,
              scrollableKey,
              targetLocator,
              scrollableLocator,
              required duration,
              required gestureProfile,
              required continuous,
              required postScrollEnsureVisible,
            }) async {
              return const CockpitScrollStepResult(didScroll: false);
            },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'scroll-passive-row-text',
          commandType: CockpitCommandType.scrollUntilVisible,
          locator: const CockpitLocator(text: 'Acceptance bundles'),
          parameters: const <String, Object?>{'maxScrolls': 1},
        ),
      );

      expect(result.success, isTrue);
    },
  );

  testWidgets(
    'scrollUntilVisible accepts visible text when the element probe is ambiguous',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/duplicate-labels');

      await tester.pumpWidget(
        WidgetsApp(
          color: const Color(0xFFFFFFFF),
          builder: (context, child) => CockpitSurface(
            routeName: '/duplicate-labels',
            registry: registry,
            child: const Material(
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: Column(
                  children: <Widget>[Text('Executable'), Text('Executable')],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final surfaceState = tester.state<CockpitSurfaceState>(
        find.byType(CockpitSurface),
      );
      final probe = surfaceState.probeVisibleLocator(
        const CockpitLocator(text: 'Executable'),
      );
      expect(probe.error?.code, CockpitCommandError.ambiguousTargetCode);

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        snapshotProvider: surfaceState.snapshot,
        locatorProbe: surfaceState.probeVisibleLocator,
        postActionSettler: tester.pump,
        scrollStepHandler:
            ({
              required reverse,
              required viewportFraction,
              scrollableKey,
              targetLocator,
              scrollableLocator,
              required duration,
              required gestureProfile,
              required continuous,
              required postScrollEnsureVisible,
            }) async => const CockpitScrollStepResult(didScroll: false),
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'scroll-ambiguous-visible-text',
          commandType: CockpitCommandType.scrollUntilVisible,
          locator: const CockpitLocator(text: 'Executable'),
          parameters: const <String, Object?>{'maxScrolls': 1},
        ),
      );

      expect(result.success, isTrue, reason: '${result.error?.details}');
    },
  );

  testWidgets(
    'scrollUntilVisible does not treat text as visible when an overlay covers it',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/stack');

      await tester.pumpWidget(
        WidgetsApp(
          color: const Color(0xFFFFFFFF),
          builder: (context, child) {
            return CockpitSurface(
              routeName: '/stack',
              registry: registry,
              child: Material(
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: Stack(
                    children: <Widget>[
                      ListView(
                        children: const <Widget>[
                          SizedBox(height: 420),
                          Padding(
                            padding: EdgeInsets.symmetric(horizontal: 24),
                            child: Text('Acceptance bundles'),
                          ),
                          SizedBox(height: 400),
                        ],
                      ),
                      Align(
                        alignment: Alignment.bottomCenter,
                        child: GestureDetector(
                          onTap: () {},
                          behavior: HitTestBehavior.opaque,
                          child: Container(
                            height: 180,
                            color: const Color(0xFF101214),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      );
      await tester.pumpAndSettle();

      final surfaceState = tester.state<CockpitSurfaceState>(
        find.byType(CockpitSurface),
      );
      expect(
        surfaceState.registry.visibleTargets.any(
          (target) => target.text == 'Acceptance bundles',
        ),
        isTrue,
      );

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        snapshotProvider: surfaceState.snapshot,
        postActionSettler: () async {
          await tester.pump();
          await tester.pump();
        },
        scrollStepHandler:
            ({
              required reverse,
              required viewportFraction,
              scrollableKey,
              targetLocator,
              scrollableLocator,
              required duration,
              required gestureProfile,
              required continuous,
              required postScrollEnsureVisible,
            }) async {
              return const CockpitScrollStepResult(didScroll: false);
            },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'scroll-covered-target',
          commandType: CockpitCommandType.scrollUntilVisible,
          locator: const CockpitLocator(text: 'Acceptance bundles'),
          parameters: const <String, Object?>{'maxScrolls': 1},
        ),
      );

      expect(result.success, isFalse);
    },
  );

  testWidgets(
    'scrollUntilVisible failure includes scroll context and visible scrollables',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/list');

      await tester.pumpWidget(
        WidgetsApp(
          color: const Color(0xFFFFFFFF),
          builder: (context, child) {
            return CockpitSurface(
              routeName: '/list',
              registry: registry,
              child: Material(
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: ListView(
                    key: const ValueKey<String>('task-list'),
                    children: List<Widget>.generate(
                      12,
                      (index) => SizedBox(
                        height: 96,
                        child: ListTile(title: Text('Task $index')),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      );
      await tester.pumpAndSettle();

      final surfaceState = tester.state<CockpitSurfaceState>(
        find.byType(CockpitSurface),
      );
      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        snapshotProvider: surfaceState.snapshot,
        postActionSettler: () async {
          await tester.pump();
          await tester.pump();
        },
        scrollStepHandler:
            ({
              required reverse,
              required viewportFraction,
              scrollableKey,
              targetLocator,
              scrollableLocator,
              required duration,
              required gestureProfile,
              required continuous,
              required postScrollEnsureVisible,
            }) async {
              return const CockpitScrollStepResult(didScroll: false);
            },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'scroll-failure-with-context',
          commandType: CockpitCommandType.scrollUntilVisible,
          locator: const CockpitLocator(key: 'task-99'),
          parameters: const <String, Object?>{
            'maxScrolls': 2,
            'scrollableLocator': <String, Object?>{
              'key': 'task-list',
              'type': 'ListView',
            },
          },
        ),
      );

      expect(result.success, isFalse);
      expect(result.error?.code, CockpitCommandError.targetNotFoundCode);
      expect(result.error?.details['scrollAttempts'], 1);
      expect(result.error?.details['scrollsPerformed'], 0);
      expect(result.error?.details['scrollableLocator'], <String, Object?>{
        'key': 'task-list',
        'type': 'ListView',
        'fallbacks': <Object?>[],
      });
      final visibleScrollables =
          (result.error?.details['visibleScrollables'] as List<Object?>?)
              ?.cast<Map<Object?, Object?>>()
              .map((entry) => Map<String, Object?>.from(entry))
              .toList(growable: false) ??
          const <Map<String, Object?>>[];
      expect(visibleScrollables, contains(containsPair('key', 'task-list')));
    },
  );

  testWidgets(
    'scrollUntilVisible reaches a bottom text target using stable scrollable signals',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/audit');

      await tester.pumpWidget(
        WidgetsApp(
          color: const Color(0xFFFFFFFF),
          builder: (context, child) {
            return SizedBox(
              width: 390,
              height: 520,
              child: CockpitSurface(
                routeName: '/audit',
                registry: registry,
                child: Material(
                  child: Directionality(
                    textDirection: TextDirection.ltr,
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(20, 18, 20, 120),
                      children: <Widget>[
                        const SizedBox(
                          height: 760,
                          child: Text(
                            'Top content with enough height to keep the '
                            'primary action off screen before scrolling.',
                          ),
                        ),
                        const Text('ACTIONS'),
                        const SizedBox(height: 10),
                        const Text('Review actions'),
                        const SizedBox(height: 18),
                        Row(
                          children: <Widget>[
                            Expanded(
                              child: FilledButton.tonal(
                                onPressed: () {},
                                child: const Text('Submit audit'),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: FilledButton.tonal(
                                onPressed: () {},
                                child: const Text('Archive audit'),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      );
      await tester.pumpAndSettle();

      final surfaceState = tester.state<CockpitSurfaceState>(
        find.byType(CockpitSurface),
      );
      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        snapshotProvider: surfaceState.snapshot,
        postActionSettler: () async {
          await tester.pump();
          await tester.pump();
        },
        scrollStepHandler:
            ({
              required reverse,
              required viewportFraction,
              scrollableKey,
              targetLocator,
              scrollableLocator,
              required duration,
              required gestureProfile,
              required continuous,
              required postScrollEnsureVisible,
            }) {
              return surfaceState.scrollByViewport(
                reverse: reverse,
                viewportFraction: viewportFraction,
                scrollableKey: scrollableKey,
                targetLocator: targetLocator,
                scrollableLocator: scrollableLocator,
                duration: duration,
                gestureProfile: gestureProfile,
                continuous: continuous,
                postScrollEnsureVisible: postScrollEnsureVisible,
              );
            },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'scroll-submit-audit',
          commandType: CockpitCommandType.scrollUntilVisible,
          locator: const CockpitLocator(
            text: 'Submit audit',
            route: '/audit',
            ancestor: CockpitLocator(route: '/audit'),
          ),
          parameters: const <String, Object?>{
            'maxScrolls': 10,
            'viewportFraction': 0.82,
            'continuous': true,
            'durationPerStepMs': 220,
            'revealAlignment': 'center',
            'scrollableLocator': <String, Object?>{
              'type': 'ListView',
              'route': '/audit',
            },
          },
        ),
      );

      expect(result.success, isTrue, reason: result.error?.toJson().toString());
      expect(result.locatorResolution?.matchedKind, CockpitLocatorKind.text);
      expect(result.locatorResolution?.matchedValue, 'Submit audit');
    },
  );

  testWidgets('scrollUntilVisible applies visual pacing between scroll steps', (
    tester,
  ) async {
    final registry = CockpitTargetRegistry(routeName: '/list');
    final waitedDurations = <Duration>[];
    var scrollCount = 0;

    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox.shrink(),
      ),
    );

    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      postActionSettler: () async {},
      waitTickHandler: (duration) async {
        waitedDurations.add(duration);
      },
      interactionPolicy: const CockpitInteractionPolicy(
        preActionVisualDelay: Duration.zero,
        actionVisualDelay: Duration.zero,
        routeTransitionVisualDelay: Duration.zero,
        recordingActionVisualDelay: Duration(milliseconds: 90),
      ),
      isRecordingActive: () => true,
      scrollStepHandler:
          ({
            required reverse,
            required viewportFraction,
            scrollableKey,
            targetLocator,
            scrollableLocator,
            required duration,
            required gestureProfile,
            required continuous,
            required postScrollEnsureVisible,
          }) async {
            scrollCount += 1;
            if (scrollCount == 1) {
              registry.register(
                CockpitTarget(
                  registrationId: 'task-39',
                  keyValue: 'task-39',
                  routeName: '/list',
                ),
              );
            }
            return const CockpitScrollStepResult(didScroll: true);
          },
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'scroll-paced',
        commandType: CockpitCommandType.scrollUntilVisible,
        locator: const CockpitLocator(key: 'task-39'),
        parameters: const <String, Object?>{'maxScrolls': 3},
      ),
    );

    expect(result.success, isTrue);
    expect(scrollCount, 1);
    expect(waitedDurations, contains(const Duration(milliseconds: 90)));
  });

  test('scrollUntilVisible forwards continuous scroll parameters', () async {
    final registry = CockpitTargetRegistry(routeName: '/list');
    var capturedDuration = Duration.zero;
    var capturedProfile = CockpitGestureProfile.fast;
    var capturedContinuous = false;
    var capturedEnsureVisible = false;

    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      scrollStepHandler:
          ({
            required reverse,
            required viewportFraction,
            scrollableKey,
            targetLocator,
            scrollableLocator,
            required duration,
            required gestureProfile,
            required continuous,
            required postScrollEnsureVisible,
          }) async {
            capturedDuration = duration;
            capturedProfile = gestureProfile;
            capturedContinuous = continuous;
            capturedEnsureVisible = postScrollEnsureVisible;
            registry.register(
              CockpitTarget(
                registrationId: 'task-39',
                keyValue: 'task-39',
                routeName: '/list',
              ),
            );
            return const CockpitScrollStepResult(didScroll: true);
          },
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'scroll-forwarding',
        commandType: CockpitCommandType.scrollUntilVisible,
        locator: const CockpitLocator(key: 'task-39'),
        parameters: const <String, Object?>{
          'durationPerStepMs': 360,
          'gestureProfile': 'precise',
          'continuous': true,
          'postScrollEnsureVisible': false,
        },
      ),
    );

    expect(result.success, isTrue);
    expect(capturedDuration, const Duration(milliseconds: 360));
    expect(capturedProfile, CockpitGestureProfile.precise);
    expect(capturedContinuous, isTrue);
    expect(capturedEnsureVisible, isFalse);
  });

  test(
    'showOnScreen reveals an offscreen target before semantic resolution',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/lab');
      var revealCount = 0;
      var semanticActionCount = 0;
      CockpitRevealAlignment? capturedAlignment;

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        postActionSettler: () async {},
        waitTickHandler: (_) async {},
        ensureVisibleHandler:
            ({
              required locator,
              required duration,
              required alignment,
              required padding,
              required offset,
            }) async {
              revealCount += 1;
              capturedAlignment = alignment;
              registry.register(
                CockpitTarget(
                  registrationId: 'pan-pad',
                  keyValue: 'pan-pad',
                  routeName: '/lab',
                  supportedCommands: const <CockpitCommandType>{
                    CockpitCommandType.showOnScreen,
                  },
                  onSemanticShowOnScreen: () {
                    semanticActionCount += 1;
                  },
                ),
              );
              return true;
            },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'reveal-pan-pad',
          commandType: CockpitCommandType.showOnScreen,
          locator: const CockpitLocator(key: 'pan-pad'),
          parameters: const <String, Object?>{'revealAlignment': 'center'},
          timeoutMs: 2000,
        ),
      );

      expect(result.success, isTrue);
      expect(revealCount, 1);
      expect(semanticActionCount, 1);
      expect(capturedAlignment, CockpitRevealAlignment.center);
    },
  );

  test('showOnScreen can reveal a target without a semantic action', () async {
    final registry = CockpitTargetRegistry(routeName: '/lab')
      ..register(
        const CockpitTarget(
          registrationId: 'generic-pan-pad',
          keyValue: 'generic-pan-pad',
          routeName: '/lab',
        ),
      );
    var revealCount = 0;
    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      postActionSettler: () async {},
      ensureVisibleHandler:
          ({
            required locator,
            required duration,
            required alignment,
            required padding,
            required offset,
          }) async {
            revealCount += 1;
            return true;
          },
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'reveal-generic-pan-pad',
        commandType: CockpitCommandType.showOnScreen,
        locator: const CockpitLocator(key: 'generic-pan-pad'),
        timeoutMs: 2000,
      ),
    );

    expect(result.success, isTrue);
    expect(revealCount, 1);
    expect(result.locatorResolution?.matchedValue, 'generic-pan-pad');
  });

  test(
    'scrollUntilVisible forwards reveal placement to ensureVisible',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/list');
      CockpitRevealAlignment? capturedAlignment;
      double? capturedPadding;
      double? capturedOffset;

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        scrollStepHandler:
            ({
              required reverse,
              required viewportFraction,
              scrollableKey,
              targetLocator,
              scrollableLocator,
              required duration,
              required gestureProfile,
              required continuous,
              required postScrollEnsureVisible,
            }) async {
              return const CockpitScrollStepResult(didScroll: false);
            },
        ensureVisibleHandler:
            ({
              required locator,
              required duration,
              required alignment,
              required padding,
              required offset,
            }) async {
              capturedAlignment = alignment;
              capturedPadding = padding;
              capturedOffset = offset;
              registry.register(
                CockpitTarget(
                  registrationId: 'task-39',
                  keyValue: 'task-39',
                  routeName: '/list',
                ),
              );
              return true;
            },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'scroll-forward-reveal-alignment',
          commandType: CockpitCommandType.scrollUntilVisible,
          locator: const CockpitLocator(key: 'task-39'),
          parameters: const <String, Object?>{
            'revealAlignment': 'center',
            'revealPaddingPx': 36,
            'revealOffsetPx': 18,
          },
        ),
      );

      expect(result.success, isTrue);
      expect(capturedAlignment, CockpitRevealAlignment.center);
      expect(capturedPadding, 36);
      expect(capturedOffset, 18);
    },
  );

  test(
    'scrollUntilVisible repositions an already visible target when reveal alignment is requested',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/list');
      CockpitRevealAlignment? capturedAlignment;

      registry.register(
        CockpitTarget(
          registrationId: 'task-0',
          keyValue: 'task-0',
          routeName: '/list',
        ),
      );

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        scrollStepHandler:
            ({
              required reverse,
              required viewportFraction,
              scrollableKey,
              targetLocator,
              scrollableLocator,
              required duration,
              required gestureProfile,
              required continuous,
              required postScrollEnsureVisible,
            }) async {
              return const CockpitScrollStepResult(didScroll: false);
            },
        ensureVisibleHandler:
            ({
              required locator,
              required duration,
              required alignment,
              required padding,
              required offset,
            }) async {
              capturedAlignment = alignment;
              return true;
            },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'scroll-visible-realign',
          commandType: CockpitCommandType.scrollUntilVisible,
          locator: const CockpitLocator(key: 'task-0'),
          parameters: const <String, Object?>{'revealAlignment': 'center'},
        ),
      );

      expect(result.success, isTrue);
      expect(capturedAlignment, CockpitRevealAlignment.center);
    },
  );

  test(
    'scrollUntilVisible applies reveal alignment after a scroll makes the target resolvable',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/list');
      var scrollCount = 0;
      CockpitRevealAlignment? capturedAlignment;

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        scrollStepHandler:
            ({
              required reverse,
              required viewportFraction,
              scrollableKey,
              targetLocator,
              scrollableLocator,
              required duration,
              required gestureProfile,
              required continuous,
              required postScrollEnsureVisible,
            }) async {
              scrollCount += 1;
              registry.register(
                CockpitTarget(
                  registrationId: 'task-$scrollCount',
                  semanticId: 'task-$scrollCount',
                  text: 'Task $scrollCount',
                  routeName: '/list',
                ),
              );
              return const CockpitScrollStepResult(didScroll: true);
            },
        ensureVisibleHandler:
            ({
              required locator,
              required duration,
              required alignment,
              required padding,
              required offset,
            }) async {
              if (scrollCount == 0) {
                return false;
              }
              capturedAlignment = alignment;
              return true;
            },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'scroll-forward-reveal-after-scroll',
          commandType: CockpitCommandType.scrollUntilVisible,
          locator: const CockpitLocator(
            semanticId: 'task-1',
            text: 'Task 1',
            ancestor: CockpitLocator(route: '/list'),
          ),
          parameters: const <String, Object?>{'revealAlignment': 'center'},
        ),
      );

      expect(result.success, isTrue);
      expect(capturedAlignment, CockpitRevealAlignment.center);
    },
  );

  test(
    'scrollUntilVisible revalidates locator visibility after final reveal',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/editor');
      registry.register(
        CockpitTarget(
          registrationId: 'due-today',
          semanticId: 'task-editor-due-today',
          text: 'Today',
          routeName: '/editor',
          supportedCommands: const {CockpitCommandType.tap},
          onTap: () {},
        ),
      );
      var ensureVisibleCount = 0;

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        postActionSettler: () async {},
        scrollStepHandler:
            ({
              required reverse,
              required viewportFraction,
              scrollableKey,
              targetLocator,
              scrollableLocator,
              required duration,
              required gestureProfile,
              required continuous,
              required postScrollEnsureVisible,
            }) async {
              return const CockpitScrollStepResult(didScroll: false);
            },
        ensureVisibleHandler:
            ({
              required locator,
              required duration,
              required alignment,
              required padding,
              required offset,
            }) async {
              ensureVisibleCount += 1;
              registry.unregister('due-today');
              return true;
            },
        interactionPolicy: const CockpitInteractionPolicy(
          targetResolveTimeout: Duration.zero,
          targetResolvePollInterval: Duration.zero,
          uiIdleQuietWindow: Duration.zero,
          uiIdleTimeout: Duration.zero,
          preActionVisualDelay: Duration.zero,
          actionCommitTimeout: Duration.zero,
          actionVisualDelay: Duration.zero,
          routeTransitionVisualDelay: Duration.zero,
          recordingPreActionVisualDelay: Duration.zero,
          recordingActionVisualDelay: Duration.zero,
        ),
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'scroll-to-today',
          commandType: CockpitCommandType.scrollUntilVisible,
          locator: const CockpitLocator(
            semanticId: 'task-editor-due-today',
            text: 'Today',
            route: '/editor',
            ancestor: CockpitLocator(route: '/editor'),
          ),
          parameters: const <String, Object?>{
            'maxScrolls': 0,
            'revealAlignment': 'center',
          },
        ),
      );

      expect(ensureVisibleCount, greaterThanOrEqualTo(1));
      expect(result.success, isFalse);
      expect(result.error?.code, CockpitCommandError.targetNotFoundCode);
      expect(
        registry
            .resolve(
              const CockpitLocator(
                semanticId: 'task-editor-due-today',
                text: 'Today',
                route: '/editor',
              ),
            )
            .isSuccess,
        isFalse,
      );
    },
  );

  test(
    'scrollUntilVisible does not satisfy a compound text locator with text alone',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/editor');

      registry.register(
        const CockpitTarget(
          registrationId: 'due-section-label',
          text: 'Today',
          routeName: '/editor',
        ),
      );

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        scrollStepHandler:
            ({
              required reverse,
              required viewportFraction,
              scrollableKey,
              targetLocator,
              scrollableLocator,
              required duration,
              required gestureProfile,
              required continuous,
              required postScrollEnsureVisible,
            }) async {
              return const CockpitScrollStepResult(didScroll: false);
            },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'scroll-to-today-chip',
          commandType: CockpitCommandType.scrollUntilVisible,
          locator: const CockpitLocator(
            semanticId: 'task-editor-due-today',
            text: 'Today',
            ancestor: CockpitLocator(route: '/editor'),
          ),
          parameters: const <String, Object?>{'maxScrolls': 1},
        ),
      );

      expect(result.success, isFalse);
      expect(result.error?.code, CockpitCommandError.targetNotFoundCode);
      expect(result.error?.details['requestedLocator'], <String, Object?>{
        'semanticId': 'task-editor-due-today',
        'text': 'Today',
        'ancestor': <String, Object?>{
          'route': '/editor',
          'fallbacks': <Object?>[],
        },
        'fallbacks': <Object?>[],
      });
    },
  );

  testWidgets(
    'tap does not reject a visible text field when the probe stays inside its bounds',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/search');
      final focusNode = FocusNode();
      addTearDown(focusNode.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: CockpitSurface(
            routeName: '/search',
            registry: registry,
            child: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 320,
                  child: TextField(
                    key: const ValueKey<String>('task-search-input'),
                    focusNode: focusNode,
                    decoration: const InputDecoration(
                      labelText: 'Search title or notes',
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final surfaceState = tester.state<CockpitSurfaceState>(
        find.byType(CockpitSurface),
      );
      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        snapshotProvider: surfaceState.snapshot,
        postActionSettler: () async {
          await tester.pump();
          await tester.pump();
        },
        gestureHandler: surfaceState.performGesture,
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-tap-search-input',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(key: 'task-search-input'),
        ),
      );
      await tester.pump();

      expect(result.success, isTrue);
      expect(focusNode.hasFocus, isTrue);
    },
  );

  testWidgets(
    'tap resolves an ExcludeSemantics button from the mounted Element plane',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/terms');
      var accepted = false;

      await tester.pumpWidget(
        MaterialApp(
          home: CockpitSurface(
            routeName: '/terms',
            registry: registry,
            child: Scaffold(
              body: Center(
                child: ExcludeSemantics(
                  child: FilledButton(
                    key: const ValueKey<String>('terms-accept'),
                    onPressed: () => accepted = true,
                    child: const Text('Accept terms'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final surface = tester.state<CockpitSurfaceState>(
        find.byType(CockpitSurface),
      );
      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        locatorProbe: surface.probeVisibleLocator,
        snapshotProvider: surface.snapshot,
        postActionSettler: tester.pump,
      );
      final result = await executor.execute(
        CockpitCommand(
          commandId: 'tap-terms-accept',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(
            key: 'terms-accept',
            text: 'Accept terms',
            type: 'FilledButton',
            route: '/terms',
            ancestor: CockpitLocator(type: 'Scaffold'),
          ),
        ),
      );

      expect(result.success, isTrue, reason: '${result.error?.details}');
      expect(accepted, isTrue);
      expect(
        result.locatorResolution?.matchedSignals,
        containsPair('key', 'terms-accept'),
      );
      expect(
        result.locatorResolution?.matchedSignals,
        containsPair('type', 'FilledButton'),
      );
    },
  );

  testWidgets('tap uses the closest actionable descendant of a keyed wrapper', (
    tester,
  ) async {
    final registry = CockpitTargetRegistry(routeName: '/account');
    var reset = false;

    await tester.pumpWidget(
      MaterialApp(
        home: CockpitSurface(
          routeName: '/account',
          registry: registry,
          child: Scaffold(
            body: Center(
              child: Container(
                key: const ValueKey<String>('password-reset-row'),
                child: InkWell(
                  onTap: () => reset = true,
                  child: const Padding(
                    padding: EdgeInsets.all(24),
                    child: Text('Reset password'),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final surface = tester.state<CockpitSurfaceState>(
      find.byType(CockpitSurface),
    );
    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      locatorProbe: surface.probeVisibleLocator,
      snapshotProvider: surface.snapshot,
      postActionSettler: tester.pump,
    );
    final result = await executor.execute(
      CockpitCommand(
        commandId: 'tap-reset-wrapper',
        commandType: CockpitCommandType.tap,
        locator: const CockpitLocator(key: 'password-reset-row'),
      ),
    );

    expect(result.success, isTrue, reason: '${result.error?.details}');
    expect(reset, isTrue);
  });

  testWidgets(
    'assertVisible preserves a matched container with multiple action descendants',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/launch');

      await tester.pumpWidget(
        MaterialApp(
          home: CockpitSurface(
            routeName: '/launch',
            registry: registry,
            child: Scaffold(
              body: Center(
                child: Container(
                  key: const ValueKey<String>('launch-configuration'),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      TextButton(onPressed: () {}, child: const Text('Edit')),
                      TextButton(onPressed: () {}, child: const Text('Reset')),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final surface = tester.state<CockpitSurfaceState>(
        find.byType(CockpitSurface),
      );
      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        locatorProbe: surface.probeVisibleLocator,
        snapshotProvider: surface.snapshot,
        postActionSettler: tester.pump,
      );

      final assertion = await executor.execute(
        CockpitCommand(
          commandId: 'assert-launch-configuration',
          commandType: CockpitCommandType.assertVisible,
          locator: const CockpitLocator(key: 'launch-configuration'),
        ),
      );
      final tap = await executor.execute(
        CockpitCommand(
          commandId: 'tap-launch-configuration',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(key: 'launch-configuration'),
        ),
      );

      expect(assertion.success, isTrue, reason: '${assertion.error?.details}');
      expect(tap.success, isFalse);
      expect(tap.error?.code, CockpitCommandError.ambiguousTargetCode);
    },
  );

  testWidgets('tap does not treat a passive keyed widget as actionable', (
    tester,
  ) async {
    final registry = CockpitTargetRegistry(routeName: '/account');

    await tester.pumpWidget(
      MaterialApp(
        home: CockpitSurface(
          routeName: '/account',
          registry: registry,
          child: const Scaffold(
            body: Center(
              child: Text(
                'Account summary',
                key: ValueKey<String>('account-summary'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final surface = tester.state<CockpitSurfaceState>(
      find.byType(CockpitSurface),
    );
    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      locatorProbe: surface.probeVisibleLocator,
      snapshotProvider: surface.snapshot,
    );
    final result = await executor.execute(
      CockpitCommand(
        commandId: 'tap-passive-summary',
        commandType: CockpitCommandType.tap,
        locator: const CockpitLocator(key: 'account-summary'),
      ),
    );

    expect(result.success, isFalse);
    expect(result.error?.code, CockpitCommandError.unsupportedCapabilityCode);
  });

  testWidgets('tap warns but continues when hitTestMissPolicy is warn', (
    tester,
  ) async {
    final registry = CockpitTargetRegistry(routeName: '/overlay');
    var gestureCount = 0;

    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Material(
          child: SizedBox(
            width: 320,
            height: 240,
            child: Stack(
              children: <Widget>[
                Center(
                  child: SizedBox(
                    key: ValueKey<String>('occluded-target'),
                    width: 140,
                    height: 72,
                  ),
                ),
                Positioned.fill(child: ColoredBox(color: Color(0xFF202020))),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final element = tester.element(
      find.byKey(const ValueKey<String>('occluded-target')),
    );
    registry.register(
      CockpitTarget(
        registrationId: 'occluded-target',
        keyValue: 'occluded-target',
        routeName: '/overlay',
        supportedCommands: const {CockpitCommandType.tap},
        diagnosticNodeProvider: () => element,
      ),
    );

    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      gestureHandler: (_) async {
        gestureCount += 1;
      },
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-hit-test-warn',
        commandType: CockpitCommandType.tap,
        locator: const CockpitLocator(key: 'occluded-target'),
        parameters: const <String, Object?>{'hitTestMissPolicy': 'warn'},
      ),
    );

    expect(result.success, isTrue);
    expect(result.error, isNull);
    expect(gestureCount, 1);
    expect(result.degradationReason, 'hitTestMissWarning');
    expect(
      (result.snapshot?['warnings'] as List<Object?>?)?.isNotEmpty,
      isTrue,
    );
  });

  testWidgets(
    'tap fails when hitTestMissPolicy is fail and the target is occluded',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/overlay');
      var gestureCount = 0;

      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Material(
            child: SizedBox(
              width: 320,
              height: 240,
              child: Stack(
                children: <Widget>[
                  Center(
                    child: SizedBox(
                      key: ValueKey<String>('blocked-target'),
                      width: 140,
                      height: 72,
                    ),
                  ),
                  Positioned.fill(child: ColoredBox(color: Color(0xFF202020))),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final element = tester.element(
        find.byKey(const ValueKey<String>('blocked-target')),
      );
      registry.register(
        CockpitTarget(
          registrationId: 'blocked-target',
          keyValue: 'blocked-target',
          routeName: '/overlay',
          supportedCommands: const {CockpitCommandType.tap},
          diagnosticNodeProvider: () => element,
        ),
      );

      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        gestureHandler: (_) async {
          gestureCount += 1;
        },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-hit-test-fail',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(key: 'blocked-target'),
          parameters: const <String, Object?>{'hitTestMissPolicy': 'fail'},
        ),
      );

      expect(result.success, isFalse);
      expect(result.error?.code, CockpitCommandError.targetNotHittableCode);
      expect(gestureCount, 0);
    },
  );

  test(
    'enterText forwards rich text-input requests to target handlers',
    () async {
      final registry = CockpitTargetRegistry(routeName: '/editor');
      CockpitTextInputRequest? request;

      registry.register(
        CockpitTarget(
          registrationId: 'search-input',
          keyValue: 'search-input',
          routeName: '/editor',
          supportedCommands: const {CockpitCommandType.enterText},
          onTextInput: (value) {
            request = value;
          },
        ),
      );

      final executor = InAppCockpitCommandExecutor(registry: registry);
      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-rich-enter-text',
          commandType: CockpitCommandType.enterText,
          locator: const CockpitLocator(key: 'search-input'),
          parameters: const <String, Object?>{
            'text': 'Alice',
            'selectionBase': 1,
            'selectionExtent': 3,
            'inputAction': 'search',
            'requestFocus': false,
          },
        ),
      );

      expect(result.success, isTrue);
      expect(
        request,
        const CockpitTextInputRequest(
          text: 'Alice',
          selectionBase: 1,
          selectionExtent: 3,
          inputAction: CockpitTextInputAction.search,
          requestFocus: false,
          clearExisting: true,
        ),
      );
    },
  );

  testWidgets(
    'enterText can submit a next action and move focus to the next field',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/editor');
      final firstFocus = FocusNode();
      final secondFocus = FocusNode();
      addTearDown(firstFocus.dispose);
      addTearDown(secondFocus.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: CockpitSurface(
            routeName: '/editor',
            registry: registry,
            child: Scaffold(
              body: Column(
                children: <Widget>[
                  TextField(
                    key: const ValueKey<String>('first-input'),
                    focusNode: firstFocus,
                    textInputAction: TextInputAction.next,
                  ),
                  TextField(
                    key: const ValueKey<String>('second-input'),
                    focusNode: secondFocus,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final surfaceState = tester.state<CockpitSurfaceState>(
        find.byType(CockpitSurface),
      );
      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        snapshotProvider: surfaceState.snapshot,
        postActionSettler: () async {
          await tester.pump();
          await tester.pump();
        },
        gestureHandler: surfaceState.performGesture,
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-input-next',
          commandType: CockpitCommandType.enterText,
          locator: const CockpitLocator(key: 'first-input'),
          parameters: const <String, Object?>{
            'text': 'Alpha',
            'inputAction': 'next',
          },
        ),
      );
      await tester.pumpAndSettle();

      expect(result.success, isTrue);
      expect(result.changed, isTrue);
      expect(firstFocus.hasFocus, isFalse);
      expect(secondFocus.hasFocus, isTrue);
      expect(find.text('Alpha'), findsOneWidget);
    },
  );

  testWidgets('enter key uses the focused Flutter text input action', (
    tester,
  ) async {
    final registry = CockpitTargetRegistry(routeName: '/editor');
    final focusNode = FocusNode();
    final nextFocusNode = FocusNode();
    final controller = TextEditingController();
    addTearDown(focusNode.dispose);
    addTearDown(nextFocusNode.dispose);
    addTearDown(controller.dispose);
    String? submitted;

    await tester.pumpWidget(
      MaterialApp(
        home: CockpitSurface(
          routeName: '/editor',
          registry: registry,
          child: Scaffold(
            body: Column(
              children: <Widget>[
                TextField(
                  key: const ValueKey<String>('submit-input'),
                  controller: controller,
                  focusNode: focusNode,
                  textInputAction: TextInputAction.next,
                  onSubmitted: (value) => submitted = value,
                ),
                TextField(focusNode: nextFocusNode),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final surfaceState = tester.state<CockpitSurfaceState>(
      find.byType(CockpitSurface),
    );
    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      snapshotProvider: surfaceState.snapshot,
      postActionSettler: () async {
        await tester.pump();
        await tester.pump();
      },
      gestureHandler: surfaceState.performGesture,
    );

    final enterText = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-enter-submit-value',
        commandType: CockpitCommandType.enterText,
        locator: const CockpitLocator(key: 'submit-input'),
        parameters: const <String, Object?>{'text': 'Cockpit submit'},
      ),
    );
    final submit = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-press-enter',
        commandType: CockpitCommandType.sendKeyEvent,
        parameters: const <String, Object?>{'logicalKey': 'Enter'},
      ),
    );
    await tester.pumpAndSettle();

    expect(enterText.success, isTrue);
    expect(submit.success, isTrue);
    expect(submit.commandType, CockpitCommandType.sendTextInputAction);
    expect(submitted, 'Cockpit submit');
    expect(nextFocusNode.hasFocus, isTrue);
  });

  testWidgets('enter key reaches shortcuts around a multiline text input', (
    tester,
  ) async {
    final registry = CockpitTargetRegistry(routeName: '/editor');
    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);
    var submitted = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: CockpitSurface(
          routeName: '/editor',
          registry: registry,
          child: Scaffold(
            body: CallbackShortcuts(
              bindings: <ShortcutActivator, VoidCallback>{
                const SingleActivator(LogicalKeyboardKey.enter): () {
                  submitted += 1;
                },
              },
              child: TextField(
                focusNode: focusNode,
                keyboardType: TextInputType.multiline,
                textInputAction: TextInputAction.newline,
                minLines: 1,
                maxLines: 5,
              ),
            ),
          ),
        ),
      ),
    );
    focusNode.requestFocus();
    await tester.pumpAndSettle();

    final surfaceState = tester.state<CockpitSurfaceState>(
      find.byType(CockpitSurface),
    );
    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      snapshotProvider: surfaceState.snapshot,
      postActionSettler: () async {
        await tester.pump();
        await tester.pump();
      },
      gestureHandler: surfaceState.performGesture,
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-press-enter-shortcut',
        commandType: CockpitCommandType.sendKeyEvent,
        parameters: const <String, Object?>{'logicalKey': 'Enter'},
      ),
    );
    await tester.pumpAndSettle();

    expect(result.success, isTrue);
    expect(result.commandType, CockpitCommandType.sendKeyEvent);
    expect(submitted, 1);
  });

  testWidgets(
    'enterText and setTextEditingValue preserve replace defaults and honor clearExisting: false',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/editor');
      final controller = TextEditingController(text: 'Initial');
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: CockpitSurface(
            routeName: '/editor',
            registry: registry,
            child: Scaffold(
              body: TextField(
                key: const ValueKey<String>('editor'),
                controller: controller,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        snapshotProvider: tester
            .state<CockpitSurfaceState>(find.byType(CockpitSurface))
            .snapshot,
        postActionSettler: () async => tester.pump(),
      );
      const locator = CockpitLocator(key: 'editor');

      final replacedByEnter = await executor.execute(
        CockpitCommand(
          commandId: 'enter-replace',
          commandType: CockpitCommandType.enterText,
          locator: locator,
          parameters: const <String, Object?>{'text': 'Hello'},
        ),
      );
      expect(replacedByEnter.success, isTrue);
      expect(controller.text, 'Hello');

      controller.selection = const TextSelection.collapsed(offset: 5);
      final inserted = await executor.execute(
        CockpitCommand(
          commandId: 'enter-insert',
          commandType: CockpitCommandType.enterText,
          locator: locator,
          parameters: const <String, Object?>{
            'text': ' World',
            'clearExisting': false,
          },
        ),
      );
      expect(inserted.success, isTrue);
      expect(controller.text, 'Hello World');

      final replacedBySet = await executor.execute(
        CockpitCommand(
          commandId: 'set-replace',
          commandType: CockpitCommandType.setTextEditingValue,
          locator: locator,
          parameters: const <String, Object?>{
            'text': 'Cockpit edited',
            'selectionBase': 0,
            'selectionExtent': 7,
          },
        ),
      );
      expect(replacedBySet.success, isTrue);
      expect(controller.text, 'Cockpit edited');
      expect(
        controller.selection,
        const TextSelection(baseOffset: 0, extentOffset: 7),
      );
    },
  );

  testWidgets('copy, erase, and paste operate on a live Flutter text field', (
    tester,
  ) async {
    final registry = CockpitTargetRegistry(routeName: '/editor');
    final controller = TextEditingController(text: 'Cockpit edited');
    addTearDown(controller.dispose);
    var clipboard = '';
    var clipboardReads = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard =
              (call.arguments as Map<Object?, Object?>)['text']! as String;
          return null;
        }
        if (call.method == 'Clipboard.getData') {
          clipboardReads += 1;
          return <String, Object?>{'text': clipboard};
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: CockpitSurface(
          routeName: '/editor',
          registry: registry,
          child: Scaffold(
            body: TextField(
              key: const ValueKey<String>('editor'),
              controller: controller,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      snapshotProvider: tester
          .state<CockpitSurfaceState>(find.byType(CockpitSurface))
          .snapshot,
      postActionSettler: () async => tester.pump(),
    );
    const locator = CockpitLocator(key: 'editor');

    final copied = await executor.execute(
      CockpitCommand(
        commandId: 'copy-editor',
        commandType: CockpitCommandType.copyText,
        locator: locator,
      ),
    );
    final erased = await executor.execute(
      CockpitCommand(
        commandId: 'erase-editor',
        commandType: CockpitCommandType.eraseText,
        locator: locator,
      ),
    );
    final erasedText = controller.text;
    final pasted = await executor.execute(
      CockpitCommand(
        commandId: 'paste-editor',
        commandType: CockpitCommandType.pasteText,
        locator: locator,
      ),
    );

    expect(copied.success, isTrue);
    expect(erased.success, isTrue);
    expect(pasted.success, isTrue);
    expect(clipboard, 'Cockpit edited');
    expect(clipboardReads, 1);
    expect(erasedText, isEmpty);
    expect(controller.text, 'Cockpit edited');
  });

  testWidgets('copy resolves the editable field when a label shares its text', (
    tester,
  ) async {
    final registry = CockpitTargetRegistry(routeName: '/editor');
    final controller = TextEditingController(text: 'from the field');
    addTearDown(controller.dispose);
    var clipboard = '';
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard =
              (call.arguments as Map<Object?, Object?>)['text']! as String;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: CockpitSurface(
          routeName: '/editor',
          registry: registry,
          child: Scaffold(
            body: Column(
              children: <Widget>[
                const Text('Task title'),
                TextField(
                  key: const ValueKey<String>('title-field'),
                  controller: controller,
                  decoration: const InputDecoration(labelText: 'Task title'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      snapshotProvider: tester
          .state<CockpitSurfaceState>(find.byType(CockpitSurface))
          .snapshot,
      postActionSettler: () async => tester.pump(),
    );

    final copied = await executor.execute(
      CockpitCommand(
        commandId: 'copy-title',
        commandType: CockpitCommandType.copyText,
        locator: const CockpitLocator(text: 'Task title'),
      ),
    );

    expect(copied.success, isTrue, reason: '${copied.error}');
    // The editable field's buffer wins over the passive label that carries
    // the same text, so the clipboard gets the field's content rather than
    // the label's own "Task title" string.
    expect(clipboard, 'from the field');
  });

  testWidgets(
    'paste bounds a platform clipboard read by the command deadline',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/editor');
      final controller = TextEditingController();
      final stalledClipboardRead = Completer<Object?>();
      addTearDown(controller.dispose);
      addTearDown(() {
        if (!stalledClipboardRead.isCompleted) {
          stalledClipboardRead.complete(null);
        }
      });
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) => call.method == 'Clipboard.getData'
            ? stalledClipboardRead.future
            : Future<Object?>.value(),
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: CockpitSurface(
            routeName: '/editor',
            registry: registry,
            child: Scaffold(
              body: TextField(
                key: const ValueKey<String>('editor'),
                controller: controller,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        snapshotProvider: tester
            .state<CockpitSurfaceState>(find.byType(CockpitSurface))
            .snapshot,
        postActionSettler: () async => tester.pump(),
      );

      final result = await tester.runAsync(
        () => executor.execute(
          CockpitCommand(
            commandId: 'paste-editor-stalled-clipboard',
            commandType: CockpitCommandType.pasteText,
            locator: const CockpitLocator(key: 'editor'),
            timeoutMs: 300,
          ),
        ),
      );

      expect(result?.success, isFalse);
      expect(result?.error?.code, CockpitCommandError.timeoutCode);
      expect(result?.error?.details['phase'], 'clipboardRead');
      expect(controller.text, isEmpty);
    },
  );

  testWidgets(
    'paste returns a warning when committed text outlives the settle budget',
    (tester) async {
      final registry = CockpitTargetRegistry(routeName: '/editor');
      final controller = TextEditingController();
      final stalledSettle = Completer<void>();
      addTearDown(controller.dispose);
      addTearDown(() {
        if (!stalledSettle.isCompleted) {
          stalledSettle.complete();
        }
      });
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => call.method == 'Clipboard.getData'
            ? <String, Object?>{'text': 'Cockpit edited'}
            : null,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: CockpitSurface(
            routeName: '/editor',
            registry: registry,
            child: Scaffold(
              body: TextField(
                key: const ValueKey<String>('editor'),
                controller: controller,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      var settleCalls = 0;
      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        snapshotProvider: tester
            .state<CockpitSurfaceState>(find.byType(CockpitSurface))
            .snapshot,
        postActionSettler: () {
          settleCalls += 1;
          return settleCalls == 1 ? Future<void>.value() : stalledSettle.future;
        },
      );

      final result = await tester.runAsync(
        () => executor.execute(
          CockpitCommand(
            commandId: 'paste-editor-near-deadline',
            commandType: CockpitCommandType.pasteText,
            locator: const CockpitLocator(key: 'editor'),
            timeoutMs: 700,
          ),
        ),
      );
      stalledSettle.complete();
      await tester.pump();

      final warnings =
          (result?.snapshot?['warnings'] as List<Object?>?) ??
          const <Object?>[];
      expect(result?.success, isTrue, reason: '${result?.error?.details}');
      expect(controller.text, 'Cockpit edited');
      expect(settleCalls, 2);
      expect(
        warnings.whereType<Map<Object?, Object?>>().map((warning) {
          return warning['code'];
        }),
        contains('postActionSettleIncomplete'),
      );
    },
  );

  test(
    'captureScreenshot waits for post-action settling before capturing',
    () async {
      var settled = false;
      Duration? capturedQuietWindow;
      Duration? capturedTimeout;

      final executor = InAppCockpitCommandExecutor(
        registry: CockpitTargetRegistry(routeName: '/success'),
        screenshotInspector: const _PassThroughScreenshotInspector(),
        postActionSettler: () async {
          settled = true;
        },
        waitForNetworkIdleHandler:
            ({required quietWindow, required timeout}) async {
              capturedQuietWindow = quietWindow;
              capturedTimeout = timeout;
              return true;
            },
        captureHandler: (request) async {
          expect(settled, isTrue);
          expect(
            request.snapshotOptions?.profile,
            CockpitSnapshotProfile.investigate,
          );
          return CockpitCaptureResult(
            screenshot: CockpitCapturedScreenshot(
              artifact: const CockpitArtifactRef(
                role: 'screenshot',
                relativePath: 'screenshots/acceptance.png',
              ),
              bytes: _opaquePng,
              snapshot: CockpitSnapshot(routeName: '/success'),
            ),
            requestedProfile: CockpitCaptureProfile.acceptance,
            resolvedCaptureKind: CockpitCaptureKind.nativeAcceptance,
          );
        },
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-capture',
          commandType: CockpitCommandType.captureScreenshot,
          screenshotRequest: const CockpitScreenshotRequest(
            reason: CockpitScreenshotReason.acceptance,
            name: 'acceptance',
            includeSnapshot: true,
            attachToStep: true,
          ),
        ),
      );

      expect(result.success, isTrue);
      expect(
        result.artifacts.single.relativePath,
        'screenshots/acceptance.png',
      );
      expect(capturedQuietWindow, const Duration(milliseconds: 96));
      expect(capturedTimeout, isNotNull);
      expect(capturedTimeout!.inMilliseconds, inInclusiveRange(1560, 1600));
    },
  );

  test('auto after-action capture failure does not fail the command', () async {
    final registry = CockpitTargetRegistry(routeName: '/editor');
    var tapCount = 0;
    registry.register(
      CockpitTarget(
        registrationId: 'save-button',
        keyValue: 'save-button',
        routeName: '/editor',
        supportedCommands: const {CockpitCommandType.tap},
        onTap: () {
          tapCount += 1;
        },
      ),
    );
    final executor = InAppCockpitCommandExecutor(
      registry: registry,
      captureHandler: (_) async {
        throw StateError('screenshot surface unavailable');
      },
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-save',
        commandType: CockpitCommandType.tap,
        locator: const CockpitLocator(key: 'save-button'),
        capturePolicy: CockpitCapturePolicy.afterAction,
        captureFailurePolicy: CockpitCaptureFailurePolicy.degradeCommand,
        screenshotRequest: const CockpitScreenshotRequest(
          reason: CockpitScreenshotReason.afterAction,
          name: 'cmd-save',
          includeSnapshot: true,
          attachToStep: true,
          snapshotOptions: CockpitSnapshotOptions.live(),
        ),
      ),
    );

    expect(tapCount, 1);
    expect(result.success, isTrue);
    expect(result.artifacts, isEmpty);
    expect(result.usedCaptureFallback, isTrue);
    expect(result.degradationReason, contains('afterActionCaptureFailed'));
    expect(result.error, isNull);
  });

  test('captureScreenshot forwards explicit snapshot options', () async {
    final executor = InAppCockpitCommandExecutor(
      registry: CockpitTargetRegistry(routeName: '/success'),
      screenshotInspector: const _PassThroughScreenshotInspector(),
      captureHandler: (request) async {
        expect(
          request.snapshotOptions?.profile,
          CockpitSnapshotProfile.investigate,
        );
        return CockpitCaptureResult(
          screenshot: CockpitCapturedScreenshot(
            artifact: const CockpitArtifactRef(
              role: 'screenshot',
              relativePath: 'screenshots/investigate.png',
            ),
            bytes: _opaquePng,
            snapshot: CockpitSnapshot(
              routeName: '/success',
              diagnosticLevel:
                  request.snapshotOptions?.profile ??
                  CockpitSnapshotProfile.live,
            ),
          ),
          requestedProfile: CockpitCaptureProfile.diagnostic,
          resolvedCaptureKind: CockpitCaptureKind.flutterView,
        );
      },
    );

    final result = await executor.execute(
      CockpitCommand(
        commandId: 'cmd-capture-investigate',
        commandType: CockpitCommandType.captureScreenshot,
        screenshotRequest: const CockpitScreenshotRequest(
          reason: CockpitScreenshotReason.assertionFailure,
          name: 'investigate',
          includeSnapshot: true,
          attachToStep: true,
          snapshotOptions: CockpitSnapshotOptions.investigate(),
        ),
      ),
    );

    expect(result.success, isTrue);
    expect(result.snapshot?['diagnosticLevel'], 'investigate');
  });

  group('autoReveal and overlay guards', () {
    const fastPolicy = CockpitInteractionPolicy(
      targetResolveTimeout: Duration(milliseconds: 50),
      targetResolvePollInterval: Duration(milliseconds: 10),
      uiIdleQuietWindow: Duration.zero,
      uiIdleTimeout: Duration.zero,
      preActionVisualDelay: Duration.zero,
      actionCommitTimeout: Duration.zero,
      actionVisualDelay: Duration.zero,
      routeTransitionVisualDelay: Duration.zero,
      recordingPreActionVisualDelay: Duration.zero,
      recordingActionVisualDelay: Duration.zero,
    );

    test(
      'autoReveal false skips ensureVisible and scrollUntilVisible',
      () async {
        final registry = CockpitTargetRegistry(routeName: '/list')
          ..register(
            const CockpitTarget(
              registrationId: 'offscreen-save',
              text: 'Save',
              typeName: 'FilledButton',
              routeName: '/list',
              isVisible: false,
              supportedCommands: <CockpitCommandType>{CockpitCommandType.tap},
            ),
          );
        var ensureVisibleCalls = 0;
        var scrollCalls = 0;
        final executor = InAppCockpitCommandExecutor(
          registry: registry,
          postActionSettler: () async {},
          interactionPolicy: fastPolicy,
          ensureVisibleHandler:
              ({
                required locator,
                required duration,
                required alignment,
                required padding,
                required offset,
              }) async {
                ensureVisibleCalls += 1;
                return false;
              },
          scrollStepHandler:
              ({
                required reverse,
                required viewportFraction,
                scrollableKey,
                targetLocator,
                scrollableLocator,
                required duration,
                required gestureProfile,
                required continuous,
                required postScrollEnsureVisible,
              }) async {
                scrollCalls += 1;
                return const CockpitScrollStepResult(didScroll: false);
              },
        );

        final result = await executor.execute(
          CockpitCommand(
            commandId: 'tap-no-reveal',
            commandType: CockpitCommandType.tap,
            locator: const CockpitLocator(text: 'Save'),
            parameters: const <String, Object?>{'autoReveal': false},
          ),
        );

        expect(result.success, isFalse);
        expect(result.error?.code, CockpitCommandError.targetNotFoundCode);
        expect(ensureVisibleCalls, 0);
        expect(scrollCalls, 0);
      },
    );

    test(
      'coveredByOverlay skips reveal handlers and retries immediately',
      () async {
        final registry = CockpitTargetRegistry(routeName: '/dialog')
          ..discoveredTargetsProvider = () => const <CockpitTarget>[
            CockpitTarget(
              registrationId: 'behind-modal',
              cockpitId: 'checkout_cta',
              text: 'Checkout',
              typeName: 'FilledButton',
              routeName: '/home',
              isVisible: false,
              coveredByOverlay: true,
              supportedCommands: <CockpitCommandType>{CockpitCommandType.tap},
            ),
          ];
        var ensureVisibleCalls = 0;
        var scrollCalls = 0;
        var settleCalls = 0;
        final executor = InAppCockpitCommandExecutor(
          registry: registry,
          postActionSettler: () async {
            settleCalls += 1;
          },
          interactionPolicy: fastPolicy,
          ensureVisibleHandler:
              ({
                required locator,
                required duration,
                required alignment,
                required padding,
                required offset,
              }) async {
                ensureVisibleCalls += 1;
                return true;
              },
          scrollStepHandler:
              ({
                required reverse,
                required viewportFraction,
                scrollableKey,
                targetLocator,
                scrollableLocator,
                required duration,
                required gestureProfile,
                required continuous,
                required postScrollEnsureVisible,
              }) async {
                scrollCalls += 1;
                return const CockpitScrollStepResult(didScroll: true);
              },
        );

        final result = await executor.execute(
          CockpitCommand(
            commandId: 'tap-covered',
            commandType: CockpitCommandType.tap,
            locator: const CockpitLocator(text: 'Checkout'),
          ),
        );

        expect(result.success, isFalse);
        expect(result.error?.code, CockpitCommandError.targetNotFoundCode);
        expect(result.error?.details['coveredByOverlay'], isTrue);
        expect(ensureVisibleCalls, 0);
        expect(scrollCalls, 0);
        expect(settleCalls, 0);
      },
    );

    test(
      'preserves initial nearestCandidates when auto-reveal scroll exhausts',
      () async {
        final registry = CockpitTargetRegistry(routeName: '/home')
          ..register(
            const CockpitTarget(
              registrationId: 'run-check-btn',
              keyValue: 'run-check',
              text: 'Run check',
              typeName: 'FilledButton',
              routeName: '/home',
              supportedCommands: <CockpitCommandType>{CockpitCommandType.tap},
            ),
          );
        var scrollCalls = 0;
        final executor = InAppCockpitCommandExecutor(
          registry: registry,
          postActionSettler: () async {},
          interactionPolicy: fastPolicy,
          scrollStepHandler:
              ({
                required reverse,
                required viewportFraction,
                scrollableKey,
                targetLocator,
                scrollableLocator,
                required duration,
                required gestureProfile,
                required continuous,
                required postScrollEnsureVisible,
              }) async {
                scrollCalls += 1;
                return const CockpitScrollStepResult(didScroll: false);
              },
        );

        final result = await executor.execute(
          CockpitCommand(
            commandId: 'tap-typo-reveal',
            commandType: CockpitCommandType.tap,
            locator: const CockpitLocator(role: 'button', text: 'Run chek'),
          ),
        );

        expect(result.success, isFalse);
        expect(scrollCalls, greaterThan(0));
        expect(result.error?.code, CockpitCommandError.targetNotFoundCode);
        expect(result.error?.details['autoReveal'], isTrue);
        final nearest = (result.error?.details['nearestCandidates']! as List)
            .cast<Map<String, Object?>>();
        expect(nearest, isNotEmpty);
        expect(nearest.first['text'], 'Run check');
        expect(result.error?.details['signalMatches'], isNotEmpty);
      },
    );
  });
}

final Uint8List _opaquePng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVQI12O8rmb7n4GBgQEADj0CO1/m6EIAAAAASUVORK5CYII=',
);

final class _PassThroughScreenshotInspector
    implements CockpitScreenshotInspector {
  const _PassThroughScreenshotInspector();

  @override
  Future<CockpitScreenshotInspection> inspect(
    Uint8List bytes, {
    required bool requireVisiblePixels,
  }) async {
    return const CockpitScreenshotInspection(width: 1, height: 1);
  }
}

Widget _legacyRadioListTile({
  required Key key,
  required String value,
  required Widget title,
  required String? groupValue,
  required ValueChanged<String?> onChanged,
}) {
  return RadioListTile<String>(
    key: key,
    value: value,
    title: title,
    // Flutter 3.32 is the supported SDK floor and predates RadioGroup.
    // ignore: deprecated_member_use
    groupValue: groupValue,
    // ignore: deprecated_member_use
    onChanged: onChanged,
  );
}
