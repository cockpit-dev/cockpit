import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(() {
    if (FlutterCockpit.isInitialized) {
      FlutterCockpit.dispose();
    }
  });

  testWidgets(
    'state contributors, self-describing actions, dynamic registration, and EventSink waitFor',
    (tester) async {
      FlutterCockpit.initialize(
        const FlutterCockpitConfiguration(initialRouteName: '/'),
      );
      final rootKey = GlobalKey<FlutterCockpitRootState>();
      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: MaterialApp(
            navigatorObservers: [FlutterCockpit.navigatorObserver],
            home: const Scaffold(body: Text('Home')),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final executor = rootKey.currentState!.createCommandExecutor(
        waitTickHandler: (_) async {},
      );
      BuildContext? seenContext;
      final dispose = FlutterCockpit.registerExtension(
        _TestExtension(
          id: 'app.commerce',
          stateContributors: <CockpitStateContributor>[
            _ClosureStateContributor(
              'cart',
              description: 'Active shopping cart',
              onRead: (_) => <String, Object?>{'count': 3, 'currency': 'USD'},
            ),
            _ClosureStateContributor(
              'flags',
              onRead: (_) => <String, Object?>{'beta': true},
            ),
          ],
          controlActions: <CockpitControlAction>[
            _ClosureControlAction(
              name: 'cart.checkout',
              description: 'Submits checkout.',
              inputSchema: const <String, Object?>{
                'type': 'object',
                'required': <String>['amount'],
                'properties': <String, Object?>{
                  'amount': <String, Object?>{'type': 'integer', 'minimum': 1},
                },
              },
              safetyEffects: const <CockpitTestSafetyEffect>{
                CockpitTestSafetyEffect.destructive,
              },
              onInvoke: (ctx, args) {
                seenContext = ctx.context;
                ctx.events.emit('analytics.track', <String, Object?>{
                  'event': 'checkout_submit',
                  'amount': args['amount'],
                  'meta': <String, Object?>{'source': 'extension'},
                });
                return <String, Object?>{'ok': true, 'amount': args['amount']};
              },
            ),
          ],
        ),
      );
      await tester.pump();

      final describeAll = await executor.execute(
        CockpitCommand(
          commandId: 'describe-all',
          commandType: CockpitCommandType.describeApp,
        ),
      );
      expect(describeAll.success, isTrue, reason: describeAll.error?.message);
      expect(describeAll.appState!['brightness'], isA<String>());
      expect(describeAll.appState!['actions'], contains('cart.checkout'));
      expect(
        (describeAll.appState!['stateNamespaces']! as List<Object?>).any(
          (item) => (item! as Map<Object?, Object?>)['namespace'] == 'cart',
        ),
        isTrue,
      );
      expect(describeAll.appState!['extensions'], isA<List<Object?>>());
      expect(describeAll.appState!['routes'], isA<List<Object?>>());
      expect(describeAll.appState!['worldTransports'], isA<List<Object?>>());
      expect(describeAll.appState!['widgetAdapters'], isA<List<Object?>>());
      expect(describeAll.appState!['idleContributors'], isA<List<Object?>>());
      expect(
        describeAll.appState!['commandInterceptors'],
        isA<List<Object?>>(),
      );

      final describeCart = await executor.execute(
        CockpitCommand(
          commandId: 'describe-cart',
          commandType: CockpitCommandType.describeApp,
          parameters: const <String, Object?>{
            'namespaces': <String>['cart'],
          },
        ),
      );
      expect(describeCart.success, isTrue, reason: describeCart.error?.message);
      expect(describeCart.appState, const <String, Object?>{
        'namespaces': <String, Object?>{
          'cart': <String, Object?>{'count': 3, 'currency': 'USD'},
        },
      });

      final describeActions = await executor.execute(
        CockpitCommand(
          commandId: 'describe-actions',
          commandType: CockpitCommandType.describeActions,
        ),
      );
      expect(describeActions.success, isTrue);
      final catalog =
          describeActions.actionResult!['actions']! as List<Object?>;
      expect(catalog.single, containsPair('name', 'cart.checkout'));
      expect(
        catalog.single,
        containsPair('safetyEffects', <String>['destructive']),
      );

      final badArgs = await executor.execute(
        CockpitCommand(
          commandId: 'checkout-bad',
          commandType: CockpitCommandType.appAction,
          parameters: const <String, Object?>{
            'action': 'cart.checkout',
            'arguments': <String, Object?>{'amount': 'not-an-int'},
          },
        ),
      );
      expect(badArgs.success, isFalse);
      expect(badArgs.error?.code, 'appActionInvalidArguments');

      final goodAction = await executor.execute(
        CockpitCommand(
          commandId: 'checkout-ok',
          commandType: CockpitCommandType.appAction,
          parameters: const <String, Object?>{
            'action': 'cart.checkout',
            'arguments': <String, Object?>{'amount': 99},
          },
        ),
      );
      expect(goodAction.success, isTrue, reason: goodAction.error?.message);
      expect(goodAction.actionResult, const <String, Object?>{
        'ok': true,
        'amount': 99,
      });
      expect(seenContext, isNotNull);

      final waitEvent = await executor.execute(
        CockpitCommand(
          commandId: 'wait-event',
          commandType: CockpitCommandType.waitFor,
          timeoutMs: 200,
          parameters: const <String, Object?>{
            'name': 'analytics.track',
            'where': <String, Object?>{
              'event': 'checkout_submit',
              'amount': 99,
              'meta': <String, Object?>{'source': 'extension'},
            },
          },
        ),
      );
      expect(waitEvent.success, isTrue, reason: waitEvent.error?.message);
      expect(
        (waitEvent.actionResult!['event']! as Map<Object?, Object?>)['name'],
        'analytics.track',
      );

      final missEvent = await executor.execute(
        CockpitCommand(
          commandId: 'wait-event-miss',
          commandType: CockpitCommandType.waitFor,
          timeoutMs: 30,
          parameters: const <String, Object?>{
            'name': 'analytics.track',
            'where': <String, Object?>{'amount': 1},
          },
        ),
      );
      expect(missEvent.success, isFalse);
      expect(missEvent.error?.code, CockpitCommandError.timeoutCode);

      await dispose();
    },
  );

  testWidgets(
    'navigate supports Navigator 1.0 default and custom typed adapter with invalid-param guard',
    (tester) async {
      FlutterCockpit.initialize(
        const FlutterCockpitConfiguration(initialRouteName: '/'),
      );
      final rootKey = GlobalKey<FlutterCockpitRootState>();
      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: MaterialApp(
            navigatorObservers: [FlutterCockpit.navigatorObserver],
            onGenerateRoute: (settings) {
              return MaterialPageRoute<void>(
                settings: settings,
                builder: (_) => Scaffold(
                  body: Text(
                    'route=${settings.name};args=${settings.arguments}',
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final executor = rootKey.currentState!.createCommandExecutor();

      final defaultRoutes = await executor.execute(
        CockpitCommand(
          commandId: 'routes-default',
          commandType: CockpitCommandType.describeRoutes,
        ),
      );
      expect(defaultRoutes.success, isTrue);
      expect(defaultRoutes.actionResult, const <String, Object?>{
        'adapter': 'navigator1',
        'routes': <Object?>[],
      });

      final pushNav = await executor.execute(
        CockpitCommand(
          commandId: 'nav-push',
          commandType: CockpitCommandType.navigate,
          parameters: const <String, Object?>{
            'path': '/items',
            'query': <String, Object?>{'tab': 'all'},
            'params': <String, Object?>{'count': 2},
            'mode': 'push',
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(pushNav.success, isTrue, reason: pushNav.error?.message);
      expect(pushNav.actionResult!['details'], const <String, Object?>{
        'adapter': 'navigator1',
      });
      expect(find.text('route=/items?tab=all;args={count: 2}'), findsOneWidget);

      final replaceNav = await executor.execute(
        CockpitCommand(
          commandId: 'nav-replace',
          commandType: CockpitCommandType.navigate,
          parameters: const <String, Object?>{
            'path': '/summary',
            'mode': 'replace',
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(replaceNav.success, isTrue);
      expect(find.text('route=/summary;args=null'), findsOneWidget);

      final resetNav = await executor.execute(
        CockpitCommand(
          commandId: 'nav-reset',
          commandType: CockpitCommandType.navigate,
          parameters: const <String, Object?>{
            'path': '/login',
            'mode': 'reset',
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(resetNav.success, isTrue);
      expect(find.text('route=/login;args=null'), findsOneWidget);

      final navigated = <String>[];
      final dispose = FlutterCockpit.registerExtension(
        _TestExtension(
          id: 'app.router',
          navigationAdapter: _TypedNavigationAdapter(
            onNavigate: (request) {
              // Simulate a strong-typed decoder throwing on invalid param type.
              final taskId = request.params['taskId'] as int;
              navigated.add('${request.path}:$taskId:${request.mode?.name}');
              return CockpitNavigationResult.ok(
                path: request.path,
                mode: request.mode,
                details: <String, Object?>{'taskId': taskId},
              );
            },
          ),
        ),
      );
      await tester.pump();

      final customRoutes = await executor.execute(
        CockpitCommand(
          commandId: 'routes-custom',
          commandType: CockpitCommandType.describeRoutes,
        ),
      );
      expect(customRoutes.success, isTrue);
      expect(customRoutes.actionResult!['adapter'], 'custom');
      expect(
        (customRoutes.actionResult!['routes']! as List<Object?>).single,
        containsPair('path', '/tasks'),
      );

      final badDecoder = await executor.execute(
        CockpitCommand(
          commandId: 'nav-bad-decoder',
          commandType: CockpitCommandType.navigate,
          parameters: const <String, Object?>{
            'path': '/tasks',
            'params': <String, Object?>{'taskId': 'oops'},
          },
        ),
      );
      expect(badDecoder.success, isFalse);
      expect(badDecoder.error?.code, 'navigationInvalidParams');

      final okCustom = await executor.execute(
        CockpitCommand(
          commandId: 'nav-custom-ok',
          commandType: CockpitCommandType.navigate,
          parameters: const <String, Object?>{
            'path': '/tasks',
            'params': <String, Object?>{'taskId': 42},
            'mode': 'reset',
          },
        ),
      );
      expect(okCustom.success, isTrue, reason: okCustom.error?.message);
      expect(navigated, <String>['/tasks:42:reset']);

      await dispose();
    },
  );

  testWidgets(
    'CockpitWidgetAdapter supports inspect, virtual target tap, handleTextInput, and scrollBy',
    (tester) async {
      FlutterCockpit.initialize(
        const FlutterCockpitConfiguration(initialRouteName: '/'),
      );
      final rootKey = GlobalKey<FlutterCockpitRootState>();
      final events = <String>[];

      final dispose = FlutterCockpit.registerExtension(
        _TestExtension(
          id: 'app.chart',
          widgetAdapters: <CockpitWidgetAdapter>[
            _ChartWidgetAdapter(onEvent: events.add),
          ],
        ),
      );

      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: MaterialApp(
            navigatorObservers: [FlutterCockpit.navigatorObserver],
            home: const Scaffold(
              body: Column(
                children: <Widget>[
                  SizedBox(
                    width: 200,
                    height: 120,
                    child: CustomPaint(
                      key: ValueKey<String>('sales-chart'),
                      painter: _ChartPainter(),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final snapshot = rootKey.currentState!.snapshot();
      final barTarget = snapshot.visibleTargets.firstWhere(
        (target) => target.cockpitId == 'bar.q1',
      );
      expect(barTarget.typeName, 'chartBar');
      expect(barTarget.text, '42');

      final executor = rootKey.currentState!.createCommandExecutor();
      final tapResult = await executor.execute(
        CockpitCommand(
          commandId: 'tap-bar',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(cockpitId: 'bar.q1'),
        ),
      );
      expect(tapResult.success, isTrue, reason: tapResult.error?.message);
      expect(tapResult.actionResult, const <String, Object?>{'bar': 'bar.q1'});

      final textResult = await executor.execute(
        CockpitCommand(
          commandId: 'type-chart',
          commandType: CockpitCommandType.enterText,
          locator: const CockpitLocator(key: 'sales-chart'),
          parameters: const <String, Object?>{'text': 'Q1 Note'},
        ),
      );
      expect(textResult.success, isTrue, reason: textResult.error?.message);

      final scrollResult = await executor.execute(
        CockpitCommand(
          commandId: 'scroll-chart',
          commandType: CockpitCommandType.scrollUntilVisible,
          locator: const CockpitLocator(text: 'NeverMounted'),
          parameters: const <String, Object?>{
            'direction': 'down',
            'maxScrolls': 1,
          },
        ),
      );
      expect(scrollResult.success, isFalse);
      expect(events, contains('tap:bar.q1'));
      expect(events, contains('text:Q1 Note'));
      expect(events.any((entry) => entry.startsWith('scroll:')), isTrue);

      await dispose();
    },
  );

  testWidgets(
    'CockpitIdleContributor blocks waitForUiIdle and reports busyReasons on timeout',
    (tester) async {
      FlutterCockpit.initialize(
        const FlutterCockpitConfiguration(initialRouteName: '/'),
      );
      final rootKey = GlobalKey<FlutterCockpitRootState>();
      var busy = true;

      final dispose = FlutterCockpit.registerExtension(
        _TestExtension(
          id: 'app.sync',
          idleContributors: <CockpitIdleContributor>[
            _ClosureIdleContributor(
              'orderSync',
              isBusy: () => busy,
              reason: () => 'orderRepo.syncing',
            ),
          ],
        ),
      );

      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: const MaterialApp(home: Scaffold(body: Text('Sync'))),
        ),
      );
      await tester.pumpAndSettle();

      final executor = rootKey.currentState!.createCommandExecutor(
        waitTickHandler: (_) async {},
      );
      final timeoutResult = await executor.execute(
        CockpitCommand(
          commandId: 'idle-timeout',
          commandType: CockpitCommandType.waitForUiIdle,
          timeoutMs: 60,
          parameters: const <String, Object?>{'includeNetworkIdle': false},
        ),
      );
      expect(timeoutResult.success, isFalse);
      expect(timeoutResult.error?.code, CockpitCommandError.timeoutCode);
      expect(timeoutResult.error?.details['busyReasons'], <Object?>[
        <String, Object?>{
          'extensionId': 'app.sync',
          'id': 'orderSync',
          'reason': 'orderRepo.syncing',
        },
      ]);

      busy = false;
      final okResult = await executor.execute(
        CockpitCommand(
          commandId: 'idle-ok',
          commandType: CockpitCommandType.waitForUiIdle,
          timeoutMs: 100,
          parameters: const <String, Object?>{'includeNetworkIdle': false},
        ),
      );
      expect(okResult.success, isTrue, reason: okResult.error?.message);

      await dispose();
    },
  );

  testWidgets(
    'CockpitCommandInterceptor wraps execution with 500ms timeout and fault isolation',
    (tester) async {
      FlutterCockpit.initialize(
        const FlutterCockpitConfiguration(initialRouteName: '/'),
      );
      final rootKey = GlobalKey<FlutterCockpitRootState>();
      final calls = <String>[];

      final dispose = FlutterCockpit.registerExtension(
        _TestExtension(
          id: 'app.intercept',
          commandInterceptors: <CockpitCommandInterceptor>[
            _ClosureInterceptor(
              'recorder',
              onBefore: (cmd) => calls.add('before:${cmd.commandType.name}'),
              onAfter: (cmd, res) =>
                  calls.add('after:${cmd.commandType.name}:${res.success}'),
            ),
            _ClosureInterceptor(
              'boom',
              onBefore: (_) => throw StateError('interceptor boom'),
            ),
            _ClosureInterceptor(
              'slow',
              onBefore: (_) => Future<void>.delayed(const Duration(seconds: 2)),
            ),
          ],
        ),
      );

      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: const MaterialApp(home: Scaffold(body: Text('Intercept'))),
        ),
      );
      await tester.pumpAndSettle();

      final executor = rootKey.currentState!.createCommandExecutor();
      final stopwatch = Stopwatch()..start();
      final result = await tester.runAsync(
        () => executor.execute(
          CockpitCommand(
            commandId: 'routes-intercept',
            commandType: CockpitCommandType.describeRoutes,
          ),
        ),
      );
      stopwatch.stop();

      expect(result!.success, isTrue, reason: result.error?.message);
      expect(calls, <String>[
        'before:describeRoutes',
        'after:describeRoutes:true',
      ]);
      expect(stopwatch.elapsedMilliseconds, lessThan(1500));

      final observer =
          FlutterCockpit.binding.runtimeObserver!
              as CockpitFlutterRuntimeObserver;
      final errors = observer.emittedEventsMatching(name: 'extension.error');
      expect(
        errors.map((e) => e.payload['code']),
        containsAll(<String>['interceptorFailed', 'interceptorTimeout']),
      );

      await dispose();
    },
  );

  testWidgets(
    'openDeepLink, simulateLifecycle, and clipboard commands work end-to-end',
    (tester) async {
      FlutterCockpit.initialize(
        const FlutterCockpitConfiguration(initialRouteName: '/'),
      );
      final rootKey = GlobalKey<FlutterCockpitRootState>();
      final observer = _RecordingBindingObserver();
      WidgetsBinding.instance.addObserver(observer);
      addTearDown(() => WidgetsBinding.instance.removeObserver(observer));

      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: const MaterialApp(home: Scaffold(body: Text('Sim'))),
        ),
      );
      await tester.pumpAndSettle();

      final executor = rootKey.currentState!.createCommandExecutor();
      final deepLink = await executor.execute(
        CockpitCommand(
          commandId: 'deep-link',
          commandType: CockpitCommandType.openDeepLink,
          parameters: const <String, Object?>{
            'url': 'myapp://tasks/99?tab=notes',
          },
        ),
      );
      expect(deepLink.success, isTrue, reason: deepLink.error?.message);
      expect(observer.routes, <String>['myapp://tasks/99?tab=notes']);

      final paused = await executor.execute(
        CockpitCommand(
          commandId: 'lc-paused',
          commandType: CockpitCommandType.simulateLifecycle,
          parameters: const <String, Object?>{'state': 'paused'},
        ),
      );
      expect(paused.success, isTrue);
      expect(observer.lifecycleStates, contains(AppLifecycleState.paused));

      final memory = await executor.execute(
        CockpitCommand(
          commandId: 'lc-memory',
          commandType: CockpitCommandType.simulateLifecycle,
          parameters: const <String, Object?>{'state': 'memoryPressure'},
        ),
      );
      expect(memory.success, isTrue);
      expect(observer.memoryPressureCount, 1);

      String? mockClipboard;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            mockClipboard = (call.arguments as Map<Object?, Object?>)['text']
                ?.toString();
            return null;
          }
          if (call.method == 'Clipboard.getData') {
            return mockClipboard == null
                ? null
                : <String, Object?>{'text': mockClipboard};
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

      final setResult = await executor.execute(
        CockpitCommand(
          commandId: 'clip-set',
          commandType: CockpitCommandType.setClipboard,
          parameters: const <String, Object?>{'text': 'hello-world'},
        ),
      );
      expect(setResult.success, isTrue);
      expect(setResult.actionResult!['platformSynced'], isTrue);
      expect(mockClipboard, 'hello-world');

      final getResult = await executor.execute(
        CockpitCommand(
          commandId: 'clip-get',
          commandType: CockpitCommandType.getClipboard,
        ),
      );
      expect(getResult.success, isTrue);
      expect(getResult.actionResult!['text'], 'hello-world');
      expect(getResult.actionResult!['source'], 'platform');

      // Clearing clipboard must not fall back to stale cached text.
      await executor.execute(
        CockpitCommand(
          commandId: 'clip-clear',
          commandType: CockpitCommandType.setClipboard,
          parameters: const <String, Object?>{'text': ''},
        ),
      );
      final getCleared = await executor.execute(
        CockpitCommand(
          commandId: 'clip-get-empty',
          commandType: CockpitCommandType.getClipboard,
        ),
      );
      expect(getCleared.actionResult!['text'], '');
      expect(getCleared.actionResult!['source'], 'platform');

      // Platform returning null (cleared externally) must not be shadowed by stale cache.
      await executor.execute(
        CockpitCommand(
          commandId: 'clip-stale',
          commandType: CockpitCommandType.setClipboard,
          parameters: const <String, Object?>{'text': 'stale-value'},
        ),
      );
      mockClipboard = null;
      final getAfterExternalClear = await executor.execute(
        CockpitCommand(
          commandId: 'clip-get-external-clear',
          commandType: CockpitCommandType.getClipboard,
        ),
      );
      expect(getAfterExternalClear.actionResult!['text'], '');
      expect(getAfterExternalClear.actionResult!['source'], 'platform');

      // When the platform channel stops backing writes (e.g., headless test
      // no-op sink returning null), setClipboard detects the missing readback
      // and getClipboard returns the in-app clipboard value instead of ''.
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => null,
      );
      final headlessSet = await executor.execute(
        CockpitCommand(
          commandId: 'clip-set-headless',
          commandType: CockpitCommandType.setClipboard,
          parameters: const <String, Object?>{'text': 'hello-clipboard'},
        ),
      );
      expect(headlessSet.success, isTrue);
      expect(headlessSet.actionResult!['platformSynced'], isFalse);

      final headlessGet = await executor.execute(
        CockpitCommand(
          commandId: 'clip-get-headless',
          commandType: CockpitCommandType.getClipboard,
        ),
      );
      expect(headlessGet.success, isTrue);
      expect(headlessGet.actionResult!['text'], 'hello-clipboard');
      expect(headlessGet.actionResult!['source'], 'inAppFallback');

      await executor.execute(
        CockpitCommand(
          commandId: 'clip-clear-headless',
          commandType: CockpitCommandType.setClipboard,
          parameters: const <String, Object?>{'text': ''},
        ),
      );
      final headlessCleared = await executor.execute(
        CockpitCommand(
          commandId: 'clip-get-cleared-headless',
          commandType: CockpitCommandType.getClipboard,
        ),
      );
      expect(headlessCleared.actionResult!['text'], '');
      expect(headlessCleared.actionResult!['source'], 'inAppFallback');
      expect(headlessCleared.actionResult!['text'], '');
      expect(headlessCleared.actionResult!['source'], 'inAppFallback');
    },
  );

  testWidgets(
    'assertNoRuntimeErrors detects RenderFlex overflow, ErrorWidget, warnings, and ignoreErrorPatterns',
    (tester) async {
      FlutterCockpit.initialize(
        const FlutterCockpitConfiguration(initialRouteName: '/'),
      );
      final rootKey = GlobalKey<FlutterCockpitRootState>();
      var showErrorWidget = false;

      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: MaterialApp(
            home: Scaffold(
              body: StatefulBuilder(
                builder: (_, _) => showErrorWidget
                    ? ErrorWidget('boom red screen')
                    : const Text('Clean'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final executor = rootKey.currentState!.createCommandExecutor();
      final clean = await executor.execute(
        CockpitCommand(
          commandId: 'errors-clean',
          commandType: CockpitCommandType.assertNoRuntimeErrors,
        ),
      );
      expect(clean.success, isTrue, reason: clean.error?.message);

      final observer =
          FlutterCockpit.binding.runtimeObserver!
              as CockpitFlutterRuntimeObserver;
      observer.recordFlutterFrameworkError(
        FlutterErrorDetails(
          exception: FlutterError(
            'A RenderFlex overflowed by 24 pixels on the right.',
          ),
          library: 'rendering library',
        ),
      );
      observer.recordWarning('deprecated widget used');

      final overflowFail = await executor.execute(
        CockpitCommand(
          commandId: 'errors-overflow',
          commandType: CockpitCommandType.assertNoRuntimeErrors,
        ),
      );
      expect(overflowFail.success, isFalse);
      expect(overflowFail.error?.details['layoutOverflowCount'], 1);

      final ignoreOverflow = await executor.execute(
        CockpitCommand(
          commandId: 'errors-ignore-overflow',
          commandType: CockpitCommandType.assertNoRuntimeErrors,
          parameters: const <String, Object?>{
            'ignoreErrorPatterns': <String>['RenderFlex overflowed'],
          },
        ),
      );
      expect(ignoreOverflow.success, isTrue);
      expect(ignoreOverflow.actionResult!['ignoredCount'], 1);

      final warningsFail = await executor.execute(
        CockpitCommand(
          commandId: 'errors-warnings',
          commandType: CockpitCommandType.assertNoRuntimeErrors,
          parameters: const <String, Object?>{
            'includeWarnings': true,
            'ignoreErrorPatterns': <String>['RenderFlex overflowed'],
          },
        ),
      );
      expect(warningsFail.success, isFalse);
      expect(warningsFail.error?.details['warningCount'], 1);

      observer.clear();
      showErrorWidget = true;
      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: MaterialApp(
            home: Scaffold(body: ErrorWidget('boom red screen')),
          ),
        ),
      );
      await tester.pump();

      final errorWidgetFail = await executor.execute(
        CockpitCommand(
          commandId: 'errors-widget',
          commandType: CockpitCommandType.assertNoRuntimeErrors,
        ),
      );
      expect(errorWidgetFail.success, isFalse);
      expect(errorWidgetFail.error?.details['mountedErrorWidgetCount'], 1);
    },
  );

  testWidgets('assertNoRuntimeErrors matches ignoreErrorPatterns across lines', (
    tester,
  ) async {
    FlutterCockpit.initialize(
      const FlutterCockpitConfiguration(initialRouteName: '/'),
    );
    final rootKey = GlobalKey<FlutterCockpitRootState>();
    await tester.pumpWidget(
      FlutterCockpitRoot(
        key: rootKey,
        child: const MaterialApp(home: Scaffold(body: Text('Multiline'))),
      ),
    );
    await tester.pumpAndSettle();

    final observer =
        FlutterCockpit.binding.runtimeObserver!
            as CockpitFlutterRuntimeObserver;
    observer.recordFlutterFrameworkError(
      FlutterErrorDetails(
        exception: FlutterError(
          'Assertion failed: file:///packages/flutter/lib/src/painting/text_painter.dart:1351:14\n'
          'debugSize == size\n'
          'is not true',
        ),
        library: 'rendering library',
      ),
    );

    final executor = rootKey.currentState!.createCommandExecutor();
    final result = await executor.execute(
      CockpitCommand(
        commandId: 'errors-ignore-multiline',
        commandType: CockpitCommandType.assertNoRuntimeErrors,
        parameters: const <String, Object?>{
          'ignoreErrorPatterns': <String>[
            r'text_painter\.dart.*debugSize == size',
          ],
        },
      ),
    );
    expect(result.success, isTrue, reason: result.error?.message);
    expect(result.actionResult!['ignoredCount'], 1);
    expect(result.actionResult!['errorCount'], 0);
  });

  testWidgets(
    'openDeepLink returns deepLinkFailed cleanly on error envelope reply',
    (tester) async {
      FlutterCockpit.initialize(
        const FlutterCockpitConfiguration(initialRouteName: '/'),
      );
      final rootKey = GlobalKey<FlutterCockpitRootState>();
      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: const MaterialApp(home: Scaffold(body: Text('DL'))),
        ),
      );
      await tester.pumpAndSettle();

      SystemChannels.navigation.setMethodCallHandler((call) async {
        throw PlatformException(code: 'bad_route', message: 'rejected');
      });
      addTearDown(() => SystemChannels.navigation.setMethodCallHandler(null));

      final executor = rootKey.currentState!.createCommandExecutor();
      final result = await executor.execute(
        CockpitCommand(
          commandId: 'deep-link-error-envelope',
          commandType: CockpitCommandType.openDeepLink,
          parameters: const <String, Object?>{'url': 'myapp://broken'},
        ),
      );
      expect(result.success, isFalse);
      expect(result.error?.code, 'deepLinkFailed');
    },
  );
}

final class _TestExtension extends CockpitAppExtension {
  const _TestExtension({
    required this.id,
    this.stateContributors = const <CockpitStateContributor>[],
    this.controlActions = const <CockpitControlAction>[],
    this.widgetAdapters = const <CockpitWidgetAdapter>[],
    this.navigationAdapter,
    this.idleContributors = const <CockpitIdleContributor>[],
    this.commandInterceptors = const <CockpitCommandInterceptor>[],
  });

  @override
  final String id;

  @override
  final List<CockpitStateContributor> stateContributors;

  @override
  final List<CockpitControlAction> controlActions;

  @override
  final List<CockpitWidgetAdapter> widgetAdapters;

  @override
  final CockpitNavigationAdapter? navigationAdapter;

  @override
  final List<CockpitIdleContributor> idleContributors;

  @override
  final List<CockpitCommandInterceptor> commandInterceptors;
}

final class _ClosureStateContributor extends CockpitStateContributor {
  const _ClosureStateContributor(
    this.namespace, {
    this.description = '',
    required this.onRead,
  });

  @override
  final String namespace;

  @override
  final String description;

  final FutureOr<Map<String, Object?>> Function(CockpitControlContext context)
  onRead;

  @override
  FutureOr<Map<String, Object?>> read(CockpitControlContext context) =>
      onRead(context);
}

final class _ClosureControlAction extends CockpitControlAction {
  const _ClosureControlAction({
    required this.name,
    this.description = '',
    this.inputSchema = const <String, Object?>{},
    this.safetyEffects = const <CockpitTestSafetyEffect>{},
    required this.onInvoke,
  });

  @override
  final String name;

  @override
  final String description;

  @override
  final Map<String, Object?> inputSchema;

  @override
  final Set<CockpitTestSafetyEffect> safetyEffects;

  final FutureOr<Map<String, Object?>?> Function(
    CockpitControlContext context,
    Map<String, Object?> arguments,
  )
  onInvoke;

  @override
  FutureOr<Map<String, Object?>?> invoke(
    CockpitControlContext context,
    Map<String, Object?> arguments,
  ) => onInvoke(context, arguments);
}

final class _TypedNavigationAdapter extends CockpitNavigationAdapter {
  const _TypedNavigationAdapter({required this.onNavigate});

  final CockpitNavigationResult Function(CockpitNavigationRequest request)
  onNavigate;

  @override
  List<CockpitRouteDescriptor> describeRoutes() => <CockpitRouteDescriptor>[
    CockpitRouteDescriptor(
      path: '/tasks',
      description: 'Task detail page',
      inputSchema: const <String, Object?>{
        'type': 'object',
        'required': <String>['taskId'],
      },
    ),
  ];

  @override
  Future<CockpitNavigationResult> navigate(
    CockpitNavigationRequest request,
    CockpitControlContext context,
  ) async => onNavigate(request);
}

final class _ChartPainter extends CustomPainter {
  const _ChartPainter();

  @override
  void paint(Canvas canvas, Size size) {}

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

final class _ChartWidgetAdapter extends CockpitWidgetAdapter {
  const _ChartWidgetAdapter({required this.onEvent});

  final void Function(String event) onEvent;

  @override
  String get id => 'chartAdapter';

  @override
  bool matches(Element element) =>
      element.widget is CustomPaint &&
      element.widget.key == const ValueKey<String>('sales-chart');

  @override
  CockpitWidgetInspection? inspect(
    Element element,
    CockpitWidgetAdapterContext context,
  ) {
    return CockpitWidgetInspection(
      role: 'chart',
      label: 'Sales Chart',
      value: 'total=42',
      supportedCommands: const <CockpitCommandType>{
        CockpitCommandType.tap,
        CockpitCommandType.enterText,
      },
      virtualTargets: <CockpitWidgetVirtualTarget>[
        CockpitWidgetVirtualTarget(
          id: 'bar.q1',
          bounds: const Rect.fromLTWH(10, 20, 40, 80),
          label: 'Q1',
          role: 'chartBar',
          value: '42',
          supportedCommands: const <CockpitCommandType>{CockpitCommandType.tap},
        ),
      ],
    );
  }

  @override
  Future<CockpitWidgetActionResult?> perform(
    Element element,
    CockpitCommand command,
    CockpitWidgetAdapterContext context,
  ) async {
    if (command.commandType == CockpitCommandType.tap &&
        command.locator?.cockpitId == 'bar.q1') {
      onEvent('tap:bar.q1');
      return const CockpitWidgetActionResult(
        handled: true,
        changed: true,
        data: <String, Object?>{'bar': 'bar.q1'},
      );
    }
    return null;
  }

  @override
  Future<CockpitWidgetActionResult?> handleTextInput(
    Element element,
    CockpitTextInputRequest request,
    CockpitWidgetAdapterContext context,
  ) async {
    onEvent('text:${request.text}');
    return const CockpitWidgetActionResult(handled: true, changed: true);
  }

  @override
  Future<CockpitWidgetScrollResult?> scrollBy(
    Element element,
    Offset delta,
    CockpitWidgetAdapterContext context,
  ) async {
    onEvent('scroll:${delta.dy}');
    return const CockpitWidgetScrollResult(
      didScroll: true,
      pixelsBefore: 0,
      pixelsAfter: 100,
      minScrollExtent: 0,
      maxScrollExtent: 300,
      viewportDimension: 120,
    );
  }
}

final class _ClosureIdleContributor extends CockpitIdleContributor {
  const _ClosureIdleContributor(
    this.id, {
    required bool Function() isBusy,
    required String Function() reason,
  }) : _isBusy = isBusy,
       _reason = reason;

  @override
  final String id;

  final bool Function() _isBusy;
  final String Function() _reason;

  @override
  bool get isBusy => _isBusy();

  @override
  String? get busyReason => _reason();
}

final class _ClosureInterceptor extends CockpitCommandInterceptor {
  const _ClosureInterceptor(this.id, {this.onBefore, this.onAfter});

  @override
  final String id;

  final FutureOr<void> Function(CockpitCommand command)? onBefore;
  final FutureOr<void> Function(
    CockpitCommand command,
    CockpitCommandResult result,
  )?
  onAfter;

  @override
  FutureOr<void> beforeCommand(CockpitCommand command) =>
      onBefore?.call(command);

  @override
  FutureOr<void> afterCommand(
    CockpitCommand command,
    CockpitCommandResult result,
  ) => onAfter?.call(command, result);
}

final class _RecordingBindingObserver with WidgetsBindingObserver {
  final List<String> routes = <String>[];
  final List<AppLifecycleState> lifecycleStates = <AppLifecycleState>[];
  int memoryPressureCount = 0;

  @override
  Future<bool> didPushRouteInformation(
    RouteInformation routeInformation,
  ) async {
    routes.add(routeInformation.uri.toString());
    return true;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    lifecycleStates.add(state);
  }

  @override
  void didHaveMemoryPressure() {
    memoryPressureCount += 1;
  }
}
