import 'dart:async';

import 'package:cockpit/src/config/cockpit_project_config.dart';
import 'package:cockpit/src/foundation/cockpit_structured_input.dart';
import 'package:cockpit_demo/src/app/todo_app_service.dart';
import 'package:cockpit_demo/src/cockpit_demo_app.dart';
import 'package:cockpit_demo/src/data/cockpit_demo_database.dart';
import 'package:cockpit_demo/src/data/todo_repository.dart';
import 'package:cockpit_demo/src/model/todo_filter.dart';
import 'package:cockpit_demo/src/model/todo_priority.dart';
import 'package:cockpit_demo/src/model/todo_task_sync_status.dart';
import 'package:cockpit_demo/src/network/todo_sync_contract.dart';
import 'package:cockpit_demo/src/network/todo_sync_gateway.dart';
import 'package:cockpit_demo/src/ui/widgets/todo_progress_chart.dart';
import 'package:cockpit_demo_dev/cockpit_demo_extension.dart';
import 'package:flutter/material.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/cockpit_demo_test_support.dart'
    show addCockpitDemoDatabaseTearDown, resolveCockpitDemoFile;

void main() {
  test('cockpit.yaml and showcase-full.world.yaml parse cleanly', () {
    final configText = resolveCockpitDemoFile(
      'cockpit.yaml',
    ).readAsStringSync();
    final config = CockpitProjectConfig.parse(configText);
    expect(config.schemaVersion, cockpitProjectConfigSchemaVersion);
    expect(config.project?.name, 'cockpit_demo');
    expect(config.requireProfile('showcase').world, 'showcase-full');

    final worldText = resolveCockpitDemoFile(
      'worlds/showcase-full.world.yaml',
    ).readAsStringSync();
    final worldJson =
        decodeCockpitStructuredInput(worldText) as Map<String, Object?>;
    final world = CockpitWorld.fromJson(worldJson);
    expect(world.world, 'showcase-full');
    expect(world.environment?.locale, 'zh');
    expect(world.environment?.brightness, 'dark');
    expect(world.http, hasLength(2));
    expect(world.ws, hasLength(1));
    expect(world.extensions['demoDb'], isA<Map<String, Object?>>());
  });

  testWidgets(
    'CockpitDemoExtension exercises all 6 Cockpit 5.0 app extension points and L2 environment binding',
    (tester) async {
      final db = CockpitDemoDatabase.inMemory();
      addCockpitDemoDatabaseTearDown(tester, db);
      addTearDown(FlutterCockpit.dispose);

      final repository = TodoRepository(db);
      await repository.createTask(
        title: 'Baseline task',
        priority: TodoPriority.low,
      );

      final syncGate = Completer<TodoSyncBatchResult>();
      final gateway = _GatedSyncGateway(syncGate);
      final navigatorKey = GlobalKey<NavigatorState>();
      TodoAppService? service;

      final binding = FlutterCockpit.bootstrap();
      addTearDown(() async {
        await binding.worldController.clear(persist: false);
      });
      final envTransport = binding.environmentWorldTransport
        ..markLocaleBound()
        ..markThemeModeBound();

      final extension = CockpitDemoExtension(
        serviceResolver: () => service,
        database: db,
        navigatorKey: navigatorKey,
        nowProvider: envTransport.now,
      );
      FlutterCockpit.registerExtension(extension, replaceExisting: true);

      await tester.pumpWidget(
        FlutterCockpitApp(
          child: ValueListenableBuilder<CockpitEnvironmentOverride>(
            valueListenable: FlutterCockpit.environment,
            builder: (context, environment, _) {
              final themeMode = switch (environment.brightness) {
                Brightness.dark => ThemeMode.dark,
                Brightness.light => ThemeMode.light,
                null => null,
              };
              return CockpitDemoApp(
                database: db,
                syncGateway: gateway,
                navigatorKey: navigatorKey,
                locale: environment.locale,
                themeModeOverride: themeMode,
                nowProvider: envTransport.now,
                navigatorObservers: <NavigatorObserver>[
                  FlutterCockpit.createNavigatorObserver(),
                ],
                onServiceReady: (ready) {
                  service = ready;
                  extension.bindRuntime(
                    service: ready,
                    database: db,
                    navigatorKey: navigatorKey,
                  );
                },
              );
            },
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));

      final registry = binding.extensionRegistry;

      // 1. Namespaced State Contributors
      final stateResult = await registry.readStateNamespaces(
        namespaces: const <String>['tasks', 'sync', 'settings'],
      );
      expect(stateResult.errors, isEmpty);
      expect(stateResult.values['tasks']!['total'], 1);
      expect(stateResult.values['sync']!['status'], 'idle');
      expect(stateResult.values['settings']!['themeMode'], isNotNull);

      // 2. Self-describing Control Actions (schema validation + safetyEffects)
      final invalidAction = await registry.invokeControlAction(
        'settings.setThemeMode',
        arguments: const <String, Object?>{'mode': 'solarized'},
      );
      expect(invalidAction.ok, isFalse);
      expect(invalidAction.error?.code, 'appActionInvalidArguments');

      final validTheme = await registry.invokeControlAction(
        'settings.setThemeMode',
        arguments: const <String, Object?>{'mode': 'dark'},
      );
      expect(validTheme.ok, isTrue);
      expect(validTheme.result, <String, Object?>{'themeMode': 'dark'});

      final clearAction = registry.findAction('tasks.clearAll')!;
      expect(
        clearAction.safetyEffects,
        contains(CockpitTestSafetyEffect.destructive),
      );

      final seeded = await registry.invokeControlAction(
        'tasks.seed',
        arguments: const <String, Object?>{
          'tasks': <Object?>[
            <String, Object?>{'title': 'Seeded via action', 'priority': 'high'},
          ],
        },
      );
      expect(seeded.ok, isTrue);
      await tester.pump(const Duration(milliseconds: 80));

      // 6a. EventSink emitted task.saved when editing/submitting a draft
      service!.editDraft(title: 'Event-tracked task');
      await service!.submitDraft();
      await tester.pump(const Duration(milliseconds: 80));
      final runtimeObserver =
          binding.runtimeObserver! as CockpitFlutterRuntimeObserver;
      expect(
        runtimeObserver.emittedEventsMatching(name: 'task.saved'),
        isNotEmpty,
      );

      // 3. Custom World Transport (`demoDb`) seed & rollback + L2 environment
      final worldController = binding.worldController;
      final beforeWorldTasks = await repository.fetchTasks(
        const TodoFilter(completionFilter: TodoCompletionFilter.all),
      );
      expect(beforeWorldTasks.length, 3);

      await worldController.apply(
        CockpitWorld(
          world: 'demo-db-test',
          environment: CockpitWorldEnvironment(
            locale: 'zh',
            brightness: 'dark',
            clock: DateTime.utc(2026, 6, 15, 9),
          ),
          extensions: const <String, Object?>{
            'demoDb': <String, Object?>{
              'tasks': <Object?>[
                <String, Object?>{
                  'id': 'w1',
                  'title': 'World task 1',
                  'priority': 'urgent',
                },
                <String, Object?>{
                  'id': 'w2',
                  'title': 'World task 2',
                  'priority': 'high',
                },
              ],
            },
          },
        ),
        persist: false,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));

      await tester.scrollUntilVisible(
        find.text('工作队列'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();
      expect(worldController.state.unappliedEnvironmentFields, isEmpty);
      expect(find.text('新建任务'), findsOneWidget);
      expect(find.text('工作队列'), findsOneWidget);
      final materialApp = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(materialApp.themeMode, ThemeMode.dark);
      expect(materialApp.locale, const Locale('zh'));

      final worldTasks = await repository.fetchTasks(
        const TodoFilter(completionFilter: TodoCompletionFilter.all),
      );
      expect(worldTasks.map((t) => t.id), <String>['w1', 'w2']);
      expect(
        worldController.state.rules.any(
          (rule) => rule.id == 'demoDb.seed' && rule.hits == 1,
        ),
        isTrue,
      );

      // 4. Custom Widget Adapter (`TodoProgressChart`)
      final root = tester.state<FlutterCockpitRootState>(
        find.byType(FlutterCockpitRoot),
      );
      final executor = root.createCommandExecutor();
      final chartFinder = find.byKey(
        const ValueKey<String>('todo-progress-chart'),
      );
      await tester.ensureVisible(chartFinder);
      await tester.pump();

      final chartAdapter = const TodoProgressChartWidgetAdapter();
      final chartElement = tester.element(chartFinder);
      expect(chartAdapter.matches(chartElement), isTrue);
      final inspection = chartAdapter.inspect(
        chartElement,
        CockpitWidgetAdapterContext(events: registry.events),
      )!;
      expect(inspection.role, 'TodoProgressChart');
      expect(inspection.properties['urgent'], 1);
      expect(inspection.properties['high'], 1);
      expect(inspection.virtualTargets, hasLength(4));
      expect(
        inspection.virtualTargets
            .firstWhere(
              (target) => target.id == 'todo-progress-chart-bar-urgent',
            )
            .selected,
        isFalse,
      );

      final barTap = await executor.execute(
        CockpitCommand(
          commandId: 'tap-chart-urgent',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(
            role: 'chartbar',
            text: 'urgent priority bar',
          ),
        ),
      );
      expect(barTap.success, isTrue, reason: barTap.error?.message);
      expect(barTap.actionResult?['priority'], 'urgent');
      await tester.pump();

      final selectedInspection = chartAdapter.inspect(
        tester.element(chartFinder),
        CockpitWidgetAdapterContext(events: registry.events),
      )!;
      expect(
        selectedInspection.virtualTargets
            .firstWhere(
              (target) => target.id == 'todo-progress-chart-bar-urgent',
            )
            .selected,
        isTrue,
      );

      final unknownBar = await chartAdapter.perform(
        tester.element(chartFinder),
        CockpitCommand(
          commandId: 'tap-chart-unknown',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(
            cockpitId: 'todo-progress-chart-bar-unknown',
          ),
        ),
        CockpitWidgetAdapterContext(events: registry.events),
      );
      expect(unknownBar?.handled, isTrue);
      expect(unknownBar?.success, isFalse);
      expect(unknownBar?.errorCode, 'targetNotFound');

      await tester.scrollUntilVisible(
        find.text('Priority focus: urgent'),
        -250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();
      expect(find.text('Priority focus: urgent'), findsOneWidget);
      expect(find.text('World task 1'), findsOneWidget);
      expect(find.text('World task 2'), findsNothing);

      // Clear focus by tapping the same bar again.
      await tester.scrollUntilVisible(
        chartFinder,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();
      final clearBarTap = await executor.execute(
        CockpitCommand(
          commandId: 'clear-chart-urgent',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(
            role: 'chartbar',
            text: 'urgent priority bar',
          ),
        ),
      );
      expect(clearBarTap.success, isTrue, reason: clearBarTap.error?.message);
      await tester.pump();
      await tester.scrollUntilVisible(
        find.text('World task 2').first,
        -250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();
      expect(find.text('Priority focus: urgent'), findsNothing);
      expect(find.text('World task 2'), findsWidgets);

      // 5. Navigation Adapter (typed args preview + invalid params rejection)
      final routes = registry.describeExtensions()['routes'] as List<Object?>;
      expect(
        routes.cast<Map<String, Object?>>().any(
          (r) => r['path'] == '/tasks/detail-preview',
        ),
        isTrue,
      );

      final badNav = await registry.navigate(
        CockpitNavigationRequest(
          path: '/tasks/detail-preview',
          params: const <String, Object?>{'readOnly': true},
        ),
      );
      expect(badNav.navigated, isFalse);
      expect(badNav.errorCode, 'navigationInvalidParams');

      final previewNav = await registry.navigate(
        CockpitNavigationRequest(
          path: '/tasks/detail-preview',
          params: const <String, Object?>{
            'task': <String, Object?>{
              'id': 'preview-99',
              'title': 'Direct preview task',
              'priority': 'urgent',
              'localRevision': 5,
              'remoteRevision': 3,
            },
            'initialTab': 1,
            'readOnly': true,
          },
        ),
      );
      expect(previewNav.navigated, isTrue, reason: previewNav.errorMessage);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));

      expect(find.text('Direct preview task'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('task-detail-readonly-badge')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('task-detail-history-panel')),
        findsOneWidget,
      );

      // 6b. IdleContributor tracks active sync + EventSink emits sync.completed
      final pendingTask = await repository.createTask(title: 'Syncing item');
      await repository.applySyncResolution(
        taskId: pendingTask.id,
        syncStatus: TodoTaskSyncStatus.pending,
        localRevision: 1,
        remoteRevision: 0,
        pendingChanges: const <String>['title'],
      );
      final syncFuture = service!.runSyncNow();
      expect(
        registry.collectBusyReasons().any((r) => r.id == 'todoSync'),
        isTrue,
      );
      syncGate.complete(
        TodoSyncBatchResult(succeededTaskIds: <String>[pendingTask.id]),
      );
      await syncFuture;
      expect(
        registry.collectBusyReasons().any((r) => r.id == 'todoSync'),
        isFalse,
      );
      expect(
        runtimeObserver.emittedEventsMatching(name: 'sync.completed'),
        isNotEmpty,
      );

      // Roll back world (`demoDb` restores original 3 tasks)
      await worldController.clear(persist: false);
      await tester.pump(const Duration(milliseconds: 120));
      final restoredTasks = await repository.fetchTasks(
        const TodoFilter(completionFilter: TodoCompletionFilter.all),
      );
      expect(restoredTasks.length, 3);
      expect(
        restoredTasks.any((task) => task.title == 'Baseline task'),
        isTrue,
      );
      expect(restoredTasks.any((task) => task.id == 'w1'), isFalse);
      await tester.pump(const Duration(milliseconds: 50));
    },
  );

  testWidgets(
    'TodoProgressChartWidgetAdapter returns targetDisabled when callback is absent',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: TodoProgressChart(tasks: [])),
        ),
      );
      const adapter = TodoProgressChartWidgetAdapter();
      final result = await adapter.perform(
        tester.element(find.byType(TodoProgressChart)),
        CockpitCommand(
          commandId: 'tap-disabled-chart',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(
            cockpitId: 'todo-progress-chart-bar-urgent',
          ),
        ),
        CockpitWidgetAdapterContext(events: const _NoopEventSink()),
      );
      expect(result?.handled, isTrue);
      expect(result?.success, isFalse);
      expect(result?.errorCode, 'targetDisabled');
    },
  );
}

final class _NoopEventSink implements CockpitEventSink {
  const _NoopEventSink();

  @override
  void emit(
    String name, [
    Map<String, Object?> payload = const <String, Object?>{},
  ]) {}
}

final class _GatedSyncGateway implements TodoSyncGatewayClient {
  _GatedSyncGateway(this._completer);

  final Completer<TodoSyncBatchResult> _completer;

  @override
  Future<void> close() async {}

  @override
  Future<TodoSyncProbeResult> probeHealth() {
    throw UnimplementedError();
  }

  @override
  Future<TodoSyncBatchResult> syncTasks(TodoSyncBatchRequest request) =>
      _completer.future;
}
