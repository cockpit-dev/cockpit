import 'dart:async';

import 'package:cockpit_demo/src/app/todo_app_service.dart';
import 'package:cockpit_demo/src/cockpit_demo_app.dart';
import 'package:cockpit_demo/src/data/cockpit_demo_database.dart';
import 'package:cockpit_demo/src/data/todo_repository.dart';
import 'package:cockpit_demo/src/l10n/todo_strings.dart';
import 'package:cockpit_demo/src/model/todo_priority.dart';
import 'package:cockpit_demo/src/model/todo_task.dart';
import 'package:cockpit_demo/src/model/todo_task_sync_status.dart';
import 'package:cockpit_demo/src/ui/screens/inbox_screen.dart';
import 'package:cockpit_demo/src/ui/screens/settings_screen.dart';
import 'package:cockpit_demo/src/ui/screens/task_detail_screen.dart';
import 'package:cockpit_demo/src/ui/screens/today_screen.dart';
import 'package:cockpit_demo/src/ui/theme/orbit_todo_theme.dart';
import 'package:cockpit_demo_dev/cockpit_demo_extension.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
// ignore: depend_on_referenced_packages
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

import '../cockpit_bootstrap.dart'
    show
        buildCockpitDemoDevelopmentApp,
        cockpitDemoAppState,
        ensureCockpitDemoInitialized;
import 'support/cockpit_demo_test_support.dart'
    show addCockpitDemoDatabaseTearDown;

void main() {
  testWidgets('describeApp reports launch configuration and live todo state', (
    tester,
  ) async {
    final database = CockpitDemoDatabase.inMemory();
    addCockpitDemoDatabaseTearDown(tester, database);
    addTearDown(FlutterCockpit.dispose);

    TodoAppService? service;
    await tester.pumpWidget(
      FlutterCockpitApp(
        appStateProvider: (context) => cockpitDemoAppState(
          service: service,
          acceptance: false,
          acceptancePlatform: 'macos',
          defineFile: '',
          httpNetworkObserverEnabled: true,
          runtimeObserverEnabled: true,
          interactionRecorderEnabled: false,
          bindingRecorderEnabled: false,
        ),
        child: CockpitDemoApp(
          database: database,
          navigatorObservers: <NavigatorObserver>[
            FlutterCockpit.createNavigatorObserver(),
          ],
          onServiceReady: (ready) => service = ready,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));

    final root = tester.state<FlutterCockpitRootState>(
      find.byType(FlutterCockpitRoot),
    );
    final executor = root.createCommandExecutor();
    final result = await executor.execute(
      CockpitCommand(
        commandId: 'describe-demo',
        commandType: CockpitCommandType.describeApp,
      ),
    );

    expect(result.success, isTrue, reason: result.error?.message);
    final appState = result.appState!;
    expect(appState['acceptance'], isFalse);
    expect(appState['acceptancePlatform'], 'macos');
    expect(appState['httpNetworkObserverEnabled'], isTrue);
    expect(appState['runtimeObserverEnabled'], isTrue);
    expect(appState['syncStatus'], 'idle');
    expect(appState['taskCount'], 0);
    expect(appState['activeTaskCount'], 0);
  });

  testWidgets(
    'ensureCockpitDemoInitialized registers demoDb before mount and L2 updates do not leak observers',
    (tester) async {
      final database = CockpitDemoDatabase.inMemory();
      final navigatorKey = GlobalKey<NavigatorState>();
      final extension = CockpitDemoExtension(
        database: database,
        navigatorKey: navigatorKey,
      );
      addCockpitDemoDatabaseTearDown(tester, database);
      addTearDown(FlutterCockpit.dispose);

      final binding = await ensureCockpitDemoInitialized(
        database: database,
        navigatorKey: navigatorKey,
        extension: extension,
      );
      expect(binding.worldController.supportedTransports, contains('demoDb'));

      await tester.pumpWidget(
        buildCockpitDemoDevelopmentApp(
          database: database,
          navigatorKey: navigatorKey,
          extension: extension,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      final initialObserverCount = binding.trackedNavigatorObserverCount;

      await binding.worldController.apply(
        CockpitWorld(
          world: 'l2-check',
          environment: CockpitWorldEnvironment(
            brightness: 'dark',
            locale: 'zh',
          ),
        ),
        persist: false,
      );
      await tester.pump();
      await binding.worldController.clear(persist: false);
      await tester.pump();

      expect(binding.trackedNavigatorObserverCount, initialObserverCount);
      await tester.pump(const Duration(milliseconds: 50));
    },
  );

  test(
    'demoDb rejects invalid field types with FormatException without saving backup',
    () async {
      final database = CockpitDemoDatabase.inMemory();
      addTearDown(database.close);
      final extension = CockpitDemoExtension(database: database);
      final transport = extension.worldTransports.single;
      final assets = CockpitWorldAssetStore();

      await expectLater(
        transport.apply(
          CockpitWorld(
            world: 'bad-seed',
            extensions: const <String, Object?>{
              'demoDb': <String, Object?>{
                'tasks': <Object?>[
                  <String, Object?>{'title': 'Valid', 'id': 123},
                ],
              },
            },
          ),
          assets,
        ),
        throwsA(isA<FormatException>()),
      );
      expect(transport.ruleStates, isEmpty);
    },
  );

  testWidgets(
    'CockpitDemoApp normalizes custom-scheme deep links preserving query',
    (tester) async {
      final database = CockpitDemoDatabase.inMemory();
      final navigatorKey = GlobalKey<NavigatorState>();
      addCockpitDemoDatabaseTearDown(tester, database);

      await tester.pumpWidget(
        CockpitDemoApp(database: database, navigatorKey: navigatorKey),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));

      unawaited(
        navigatorKey.currentState!.pushNamed(
          'cockpitdemo://today?filter=urgent',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(TodayScreen), findsOneWidget);
      final todayRoute = ModalRoute.of(
        tester.element(find.byType(TodayScreen)),
      );
      expect(todayRoute?.settings.name, '/today?filter=urgent');

      unawaited(
        navigatorKey.currentState!.pushNamed(
          'cockpitdemo://tasks/42?tab=history',
        ),
      );
      await tester.pumpAndSettle();
      final topRoute = ModalRoute.of(
        tester.element(find.byType(Scaffold).last),
      );
      expect(topRoute?.settings.name, '/tasks/42?tab=history');
    },
  );

  testWidgets(
    'CockpitDemoApp strips app host for deep links and returns false for unknown routes',
    (tester) async {
      expect(
        CockpitDemoApp.normalizeRouteName('cockpitdemo://app/settings'),
        '/settings',
      );
      expect(
        CockpitDemoApp.normalizeRouteName('cockpitdemo://app/inbox'),
        '/inbox',
      );
      expect(
        CockpitDemoApp.normalizeRouteName('cockpitdemo://app/today'),
        '/today',
      );
      expect(
        CockpitDemoApp.normalizeRouteName('cockpitdemo://app/completed'),
        '/completed',
      );
      expect(
        CockpitDemoApp.normalizeRouteName('cockpitdemo://app/command-lab'),
        '/command-lab',
      );

      final database = CockpitDemoDatabase.inMemory();
      final navigatorKey = GlobalKey<NavigatorState>();
      addCockpitDemoDatabaseTearDown(tester, database);

      await tester.pumpWidget(
        CockpitDemoApp(database: database, navigatorKey: navigatorKey),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));

      Future<bool> dispatchDeepLink(String url) async {
        const codec = JSONMethodCodec();
        final message = codec.encodeMethodCall(
          MethodCall('pushRouteInformation', <String, Object?>{
            'location': url,
          }),
        );
        final completer = Completer<bool>();
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          SystemChannels.navigation.name,
          message,
          (ByteData? reply) {
            completer.complete(
              reply != null && codec.decodeEnvelope(reply) == true,
            );
          },
        );
        return completer.future;
      }

      expect(await dispatchDeepLink('cockpitdemo://app/settings'), isTrue);
      await tester.pumpAndSettle();
      expect(find.byType(SettingsScreen), findsOneWidget);
      expect(
        ModalRoute.of(
          tester.element(find.byType(SettingsScreen)),
        )?.settings.name,
        '/settings',
      );

      expect(await dispatchDeepLink('cockpitdemo://app/unknown'), isFalse);
      await tester.pumpAndSettle();
      expect(find.byType(SettingsScreen), findsOneWidget);

      expect(await dispatchDeepLink('cockpitdemo://app/inbox'), isTrue);
      await tester.pumpAndSettle();
      expect(find.byType(InboxScreen), findsOneWidget);
      expect(
        ModalRoute.of(tester.element(find.byType(InboxScreen)))?.settings.name,
        '/inbox',
      );
    },
  );

  testWidgets(
    'CockpitDemoApp observes app lifecycle transitions and surfaces lastLifecycleState',
    (tester) async {
      final database = CockpitDemoDatabase.inMemory();
      addCockpitDemoDatabaseTearDown(tester, database);
      final observed = <AppLifecycleState>[];

      await tester.pumpWidget(
        CockpitDemoApp(
          database: database,
          onLifecycleStateChanged: observed.add,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      expect(observed, <AppLifecycleState>[
        AppLifecycleState.paused,
        AppLifecycleState.resumed,
      ]);

      final snapshot = cockpitDemoAppState(
        service: null,
        acceptance: false,
        acceptancePlatform: 'macos',
        defineFile: '',
        httpNetworkObserverEnabled: false,
        runtimeObserverEnabled: false,
        interactionRecorderEnabled: false,
        bindingRecorderEnabled: false,
        lastLifecycleState: observed.last.name,
      );
      expect(snapshot['lastLifecycleState'], 'resumed');
    },
  );

  testWidgets(
    'task-detail-readonly-badge matches showcase_v5_coverage style assertion under dark theme',
    (tester) async {
      final database = CockpitDemoDatabase.inMemory();
      addCockpitDemoDatabaseTearDown(tester, database);
      addTearDown(FlutterCockpit.dispose);
      final repository = TodoRepository(database);
      final service = TodoAppService(repository: repository);
      addTearDown(service.dispose);
      final now = DateTime.utc(2026, 6, 15, 9);
      final task = TodoTask(
        id: 'preview-42',
        title: 'Review 5.0 release checklist',
        notes: '',
        priority: TodoPriority.high,
        isCompleted: false,
        displayOrder: 0,
        createdAt: now,
        updatedAt: now,
        syncStatus: TodoTaskSyncStatus.idle,
      );

      final rootKey = GlobalKey<FlutterCockpitRootState>();
      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: MaterialApp(
            supportedLocales: TodoStrings.supportedLocales,
            localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
              TodoStrings.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            theme: OrbitTodoTheme.build(Brightness.dark),
            home: TaskDetailScreen(
              service: service,
              repository: repository,
              task: task,
              readOnly: true,
              onEdit: (_) async => task,
              nowProvider: () => now,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final executor = rootKey.currentState!.createCommandExecutor();
      final assertion = await executor.execute(
        CockpitCommand(
          commandId: 'assert-badge-style',
          commandType: CockpitCommandType.assertStyle,
          locator: const CockpitLocator(key: 'task-detail-readonly-badge'),
          parameters: const <String, Object?>{
            'style': <String, Object?>{
              'backgroundColor': '#FF2A221A',
              'localPadding': <String, Object?>{
                'top': 3,
                'right': 8,
                'bottom': 3,
                'left': 8,
              },
            },
          },
        ),
      );
      expect(assertion.success, isTrue, reason: assertion.error?.message);
    },
  );
}
