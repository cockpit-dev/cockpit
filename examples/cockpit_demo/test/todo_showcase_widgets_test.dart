import 'dart:async';
import 'dart:io';

import 'package:cockpit_demo/src/app/todo_app_service.dart';
import 'package:cockpit_demo/src/app/todo_sync_machine.dart';
import 'package:cockpit_demo/src/app/todo_sync_state.dart';
import 'package:cockpit_demo/src/cockpit_demo_app.dart';
import 'package:cockpit_demo/src/data/cockpit_demo_database.dart';
import 'package:cockpit_demo/src/data/todo_repository.dart';
import 'package:cockpit_demo/src/model/todo_date_helpers.dart';
import 'package:cockpit_demo/src/model/todo_filter.dart';
import 'package:cockpit_demo/src/model/todo_priority.dart';
import 'package:cockpit_demo/src/model/todo_settings.dart';
import 'package:cockpit_demo/src/model/todo_sync_conflict.dart';
import 'package:cockpit_demo/src/model/todo_tag.dart';
import 'package:cockpit_demo/src/model/todo_task.dart';
import 'package:cockpit_demo/src/model/todo_task_sync_status.dart';
import 'package:cockpit_demo/src/network/todo_sync_contract.dart';
import 'package:cockpit_demo/src/network/todo_sync_gateway.dart';
import 'package:cockpit_demo/src/ui/screens/sync_conflict_screen.dart';
import 'package:cockpit_demo/src/ui/screens/task_detail_screen.dart';
import 'package:cockpit_demo/src/ui/widgets/todo_live_sync_feed.dart';
import 'package:cockpit_demo/src/ui/widgets/todo_progress_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/cockpit_demo_test_support.dart';

void main() {
  group('date and timezone helpers', () {
    test('calendar day offset stays accurate after 17:00', () {
      final evening = DateTime(2026, 6, 15, 22, 30);
      final todayDue = todoDuePreset(0, now: evening);
      final tomorrowDue = todoDuePreset(1, now: evening);
      final nextWeekDue = todoDuePreset(7, now: evening);

      expect(todoCalendarDayOffset(todayDue, now: evening), 0);
      expect(todoCalendarDayOffset(tomorrowDue, now: evening), 1);
      expect(todoCalendarDayOffset(nextWeekDue, now: evening), 7);
      expect(isTodoDueToday(todayDue, now: evening), isTrue);
      expect(isTodoDueToday(tomorrowDue, now: evening), isFalse);
    });

    test('formatTodoMonthDay converts UTC timestamps to local date', () {
      final localSample = DateTime(2026, 6, 15, 23, 59);
      final asUtc = localSample.toUtc();
      expect(formatTodoMonthDay(asUtc), '06/15');
      expect(formatTodoMonthDay(asUtc, padded: false), '6/15');
    });

    test(
      'repository onlyDueToday matches local calendar day boundaries',
      () async {
        final db = CockpitDemoDatabase.inMemory();
        addTearDown(db.close);
        final fixedNow = DateTime(2026, 6, 15, 22, 0);
        final repository = TodoRepository(db, clock: () => fixedNow);

        await repository.createTask(
          title: 'Due today evening',
          dueAt: todoDuePreset(0, now: fixedNow),
        );
        await repository.createTask(
          title: 'Due tomorrow evening',
          dueAt: todoDuePreset(1, now: fixedNow),
        );

        final todayTasks = await repository.fetchTasks(
          const TodoFilter(onlyDueToday: true),
        );
        expect(todayTasks.map((task) => task.title), <String>[
          'Due today evening',
        ]);
      },
    );
  });

  group('sync concurrency and error recovery', () {
    test('TodoSyncMachine serializes overlapping sync calls', () async {
      final firstCompleter = Completer<TodoSyncBatchResult>();
      var inFlight = 0;
      var maxInFlight = 0;
      final callOrder = <String>[];

      final gateway = _ControlledSyncGateway(
        onSync: (request) async {
          inFlight += 1;
          if (inFlight > maxInFlight) {
            maxInFlight = inFlight;
          }
          final label = request.tasks.single.id;
          callOrder.add('start:$label');
          if (label == 't1') {
            final res = await firstCompleter.future;
            inFlight -= 1;
            callOrder.add('end:$label');
            return res;
          }
          await Future<void>.delayed(Duration.zero);
          inFlight -= 1;
          callOrder.add('end:$label');
          return TodoSyncBatchResult(succeededTaskIds: <String>[label]);
        },
      );

      final machine = TodoSyncMachine(
        gateway: gateway,
        clock: () => DateTime.utc(2026, 6, 15, 9),
      );
      final task1 = _sampleTask(id: 't1', title: 'First');
      final task2 = _sampleTask(id: 't2', title: 'Second');

      final f1 = machine.sync(tasks: <TodoTask>[task1]);
      final f2 = machine.sync(tasks: <TodoTask>[task2]);
      expect(machine.isSyncing, isTrue);

      firstCompleter.complete(
        const TodoSyncBatchResult(succeededTaskIds: <String>['t1']),
      );
      final outcomes = await Future.wait(<Future<TodoSyncRunOutcome>>[f1, f2]);

      expect(maxInFlight, 1);
      expect(callOrder, <String>['start:t1', 'end:t1', 'start:t2', 'end:t2']);
      expect(outcomes[0].succeededTaskIds, <String>['t1']);
      expect(outcomes[1].succeededTaskIds, <String>['t2']);
      expect(machine.isSyncing, isFalse);
    });

    test(
      'TodoAppService.runSyncNow coalesces concurrent calls and recovers from errors',
      () async {
        final db = CockpitDemoDatabase.inMemory();
        addTearDown(db.close);
        final repository = TodoRepository(db);
        final created = await repository.createTask(title: 'Queued edit');
        await repository.applySyncResolution(
          taskId: created.id,
          syncStatus: TodoTaskSyncStatus.pending,
          localRevision: 1,
          remoteRevision: 0,
          pendingChanges: const <String>['title'],
        );

        final gate = Completer<TodoSyncBatchResult>();
        final gatewayEntered = Completer<void>();
        var gatewayCalls = 0;
        final service = TodoAppService(
          repository: repository,
          syncGateway: _ControlledSyncGateway(
            onSync: (request) {
              gatewayCalls += 1;
              if (!gatewayEntered.isCompleted) {
                gatewayEntered.complete();
              }
              return gate.future;
            },
          ),
        );
        addTearDown(service.dispose);

        final syncEvents = <TodoSyncState>[];
        service.onSyncCompleted = syncEvents.add;

        final run1 = service.runSyncNow();
        final run2 = service.runSyncNow();
        expect(service.isSyncing, isTrue);

        await gatewayEntered.future;
        gate.completeError(StateError('Relay socket dropped'));
        await Future.wait(<Future<void>>[run1, run2]);

        expect(gatewayCalls, 1);
        expect(service.isSyncing, isFalse);
        expect(service.syncState.status, TodoSyncStatus.failed);
        expect(service.syncState.detail, contains('Relay socket dropped'));
        expect(syncEvents, hasLength(1));
      },
    );

    testWidgets(
      'SyncConflictScreen recovers buttons after conflict resolution failure',
      (tester) async {
        final db = CockpitDemoDatabase.inMemory();
        addCockpitDemoDatabaseTearDown(tester, db);
        final realRepo = TodoRepository(db);
        final task = _sampleTask(
          id: 'conflict-1',
          title: 'Conflicting doc',
          syncStatus: TodoTaskSyncStatus.conflicted,
          conflict: const TodoSyncConflict(
            type: TodoSyncConflictType.concurrentEdit,
            summary: 'Local title and remote notes diverged.',
            localFields: <String>['title'],
            remoteFields: <String>['notes'],
          ),
        );
        final failingRepo = _FailResolveRepository(realRepo, task);
        final service = TodoAppService(repository: failingRepo);
        addTearDown(service.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: SyncConflictScreen(
              service: service,
              repository: failingRepo,
              task: task,
            ),
          ),
        );

        await tester.tap(find.text('Keep local'));
        await tester.pump();
        await tester.pump();

        expect(find.textContaining('Simulated DB lock'), findsWidgets);
        final keepLocalButton = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Keep local'),
        );
        expect(keepLocalButton.onPressed, isNotNull);
      },
    );
  });

  group('showcase widgets and localization', () {
    testWidgets(
      'TaskDetailScreen.fromArgs renders cover banner, read-only badge, and history tab',
      (tester) async {
        final db = CockpitDemoDatabase.inMemory();
        addCockpitDemoDatabaseTearDown(tester, db);
        final repository = TodoRepository(db);
        final service = TodoAppService(repository: repository);
        addTearDown(service.dispose);
        final task = _sampleTask(
          id: 'detail-1',
          title: 'Showcase task',
          localRevision: 4,
          remoteRevision: 2,
          pendingChanges: const <String>['notes'],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: TaskDetailScreen.fromArgs(
              service: service,
              repository: repository,
              args: TodoTaskDetailArgs(
                task: task,
                initialTab: 1,
                readOnly: true,
                coverImageUrl: 'https://example.invalid/cover.png',
              ),
              onEdit: (_) async => null,
            ),
          ),
        );
        await tester.pump();

        expect(
          find.byKey(const ValueKey<String>('task-detail-cover-image')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('task-detail-readonly-badge')),
          findsOneWidget,
        );
        expect(find.byTooltip('Edit task'), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('task-detail-history-panel')),
          findsOneWidget,
        );
        expect(
          find.text('Local revision 4 · Remote revision 2'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'TodoProgressChart exposes deterministic bar geometry and hit-tests taps',
      (tester) async {
        TodoPriority? tapped;
        final tasks = <TodoTask>[
          _sampleTask(id: '1', title: 'Low', priority: TodoPriority.low),
          _sampleTask(id: '2', title: 'High 1', priority: TodoPriority.high),
          _sampleTask(id: '3', title: 'High 2', priority: TodoPriority.high),
          _sampleTask(id: '4', title: 'Urgent', priority: TodoPriority.urgent),
        ];

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 400,
                child: TodoProgressChart(
                  key: const ValueKey<String>('todo-progress-chart'),
                  tasks: tasks,
                  onPrioritySelected: (priority) => tapped = priority,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final paintFinder = find.descendant(
          of: find.byKey(const ValueKey<String>('todo-progress-chart')),
          matching: find.byType(CustomPaint),
        );
        final box = tester.renderObject<RenderBox>(paintFinder);
        final highSlot = TodoProgressChart.barRects(
          box.size,
        )[TodoPriority.high]!;
        await tester.tapAt(box.localToGlobal(highSlot.center));
        await tester.pump();

        expect(tapped, TodoPriority.high);
      },
    );

    testWidgets(
      'TodoLiveSyncFeed displays streamed WebSocket notices and closes cleanly',
      (tester) async {
        final previousOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = previousOverrides);

        late final HttpServer server;
        final socketClosed = Completer<void>();
        await tester.runAsync(() async {
          server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          server.transform(WebSocketTransformer()).listen((socket) {
            socket.add('{"summary":"3 tasks synced from WS"}');
            socket.listen(
              null,
              onDone: () {
                if (!socketClosed.isCompleted) {
                  socketClosed.complete();
                }
              },
            );
          });
        });
        addTearDown(() async {
          await tester.runAsync(() => server.close(force: true));
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: TodoLiveSyncFeed(
                feedUri: Uri.parse('ws://127.0.0.1:${server.port}/ws/sync'),
              ),
            ),
          ),
        );
        await tester.runAsync(() async {
          final deadline = DateTime.now().add(const Duration(seconds: 3));
          while (DateTime.now().isBefore(deadline)) {
            await Future<void>.delayed(const Duration(milliseconds: 25));
            await tester.pump();
            if (find.text('3 tasks synced from WS').evaluate().isNotEmpty) {
              break;
            }
          }
        });
        await tester.pump();

        expect(find.text('Live'), findsOneWidget);
        expect(find.text('3 tasks synced from WS'), findsOneWidget);

        await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
        await tester.runAsync(() async {
          final deadline = DateTime.now().add(const Duration(seconds: 3));
          while (!socketClosed.isCompleted &&
              DateTime.now().isBefore(deadline)) {
            await Future<void>.delayed(const Duration(milliseconds: 25));
            await tester.pump();
          }
          expect(socketClosed.isCompleted, isTrue);
        });
        await tester.pump();
      },
    );

    testWidgets('CockpitDemoApp renders Simplified Chinese locale', (
      tester,
    ) async {
      final db = CockpitDemoDatabase.inMemory();
      addCockpitDemoDatabaseTearDown(tester, db);

      await tester.pumpWidget(
        CockpitDemoApp(database: db, locale: const Locale('zh')),
      );
      await tester.pumpAndSettle();

      expect(find.text('工作队列'), findsOneWidget);
      expect(find.text('新建任务'), findsOneWidget);
      expect(find.text('收件箱'), findsWidgets);
    });
  });
}

final class _ControlledSyncGateway implements TodoSyncGatewayClient {
  _ControlledSyncGateway({required this.onSync});

  final Future<TodoSyncBatchResult> Function(TodoSyncBatchRequest request)
  onSync;

  @override
  Future<void> close() async {}

  @override
  Future<TodoSyncProbeResult> probeHealth() {
    throw UnimplementedError();
  }

  @override
  Future<TodoSyncBatchResult> syncTasks(TodoSyncBatchRequest request) =>
      onSync(request);
}

final class _FailResolveRepository implements TodoRepositoryClient {
  _FailResolveRepository(this._delegate, this._task);

  final TodoRepositoryClient _delegate;
  final TodoTask _task;

  @override
  Future<TodoTask?> getTask(String taskId) async => _task;

  @override
  Future<TodoTask> applySyncResolution({
    required String taskId,
    required TodoTaskSyncStatus syncStatus,
    required int localRevision,
    required int remoteRevision,
    TodoSyncConflict? conflict,
    List<String> pendingChanges = const <String>[],
    String? lastSyncFailure,
    DateTime? lastSyncedAt,
  }) async {
    throw StateError('Simulated DB lock');
  }

  @override
  Future<TodoTask> createFollowUpTask({
    required String sourceTaskId,
    required String title,
    required bool carryNotes,
    required bool carryTags,
    DateTime? dueAt,
  }) => _delegate.createFollowUpTask(
    sourceTaskId: sourceTaskId,
    title: title,
    carryNotes: carryNotes,
    carryTags: carryTags,
    dueAt: dueAt,
  );

  @override
  Future<TodoTag> createTag({required String name, String? colorHex}) =>
      _delegate.createTag(name: name, colorHex: colorHex);

  @override
  Future<TodoTask> createTask({
    required String title,
    String notes = '',
    TodoPriority priority = TodoPriority.medium,
    DateTime? dueAt,
    List<String> tagIds = const <String>[],
  }) => _delegate.createTask(
    title: title,
    notes: notes,
    priority: priority,
    dueAt: dueAt,
    tagIds: tagIds,
  );

  @override
  Future<TodoTask> deleteTask(String taskId) => _delegate.deleteTask(taskId);

  @override
  Future<List<TodoTask>> deleteTasks(List<String> taskIds) =>
      _delegate.deleteTasks(taskIds);

  @override
  Future<List<TodoTask>> duplicateTasks({
    required List<String> taskIds,
    required String titlePrefix,
    required bool carryNotes,
    required bool carryDueDate,
    required bool carryTags,
  }) => _delegate.duplicateTasks(
    taskIds: taskIds,
    titlePrefix: titlePrefix,
    carryNotes: carryNotes,
    carryDueDate: carryDueDate,
    carryTags: carryTags,
  );

  @override
  Future<List<TodoTag>> fetchTags() => _delegate.fetchTags();

  @override
  Future<List<TodoTask>> fetchTasks(TodoFilter filter) =>
      _delegate.fetchTasks(filter);

  @override
  Future<TodoSettings> readSettings() => _delegate.readSettings();

  @override
  Future<void> reorderTasks(List<String> orderedTaskIds) =>
      _delegate.reorderTasks(orderedTaskIds);

  @override
  Future<TodoTask> restoreTask(String taskId) => _delegate.restoreTask(taskId);

  @override
  Future<void> restoreTasks(List<String> taskIds) =>
      _delegate.restoreTasks(taskIds);

  @override
  Future<void> saveSettings(TodoSettings settings) =>
      _delegate.saveSettings(settings);

  @override
  Future<TodoTask> setTaskCompleted({
    required String taskId,
    required bool isCompleted,
  }) => _delegate.setTaskCompleted(taskId: taskId, isCompleted: isCompleted);

  @override
  Future<void> setTasksCompleted({
    required List<String> taskIds,
    required bool isCompleted,
  }) => _delegate.setTasksCompleted(taskIds: taskIds, isCompleted: isCompleted);

  @override
  Future<TodoTask> updateTask({
    required String taskId,
    required String title,
    String notes = '',
    TodoPriority priority = TodoPriority.medium,
    DateTime? dueAt,
    List<String> tagIds = const <String>[],
  }) => _delegate.updateTask(
    taskId: taskId,
    title: title,
    notes: notes,
    priority: priority,
    dueAt: dueAt,
    tagIds: tagIds,
  );

  @override
  Future<List<TodoTask>> updateTasksDueDate({
    required List<String> taskIds,
    required DateTime? dueAt,
  }) => _delegate.updateTasksDueDate(taskIds: taskIds, dueAt: dueAt);

  @override
  Future<List<TodoTask>> updateTasksPriority({
    required List<String> taskIds,
    required TodoPriority priority,
  }) => _delegate.updateTasksPriority(taskIds: taskIds, priority: priority);

  @override
  Future<List<TodoTask>> updateTasksTags({
    required List<String> taskIds,
    required List<String> tagIds,
  }) => _delegate.updateTasksTags(taskIds: taskIds, tagIds: tagIds);
}

TodoTask _sampleTask({
  required String id,
  required String title,
  TodoPriority priority = TodoPriority.medium,
  TodoTaskSyncStatus syncStatus = TodoTaskSyncStatus.idle,
  int localRevision = 0,
  int remoteRevision = 0,
  List<String> pendingChanges = const <String>[],
  TodoSyncConflict? conflict,
}) {
  final now = DateTime.utc(2026, 6, 15, 9);
  return TodoTask(
    id: id,
    title: title,
    notes: '',
    priority: priority,
    isCompleted: false,
    displayOrder: 0,
    createdAt: now,
    updatedAt: now,
    syncStatus: syncStatus,
    localRevision: localRevision,
    remoteRevision: remoteRevision,
    pendingChanges: pendingChanges,
    syncConflict: conflict,
  );
}
