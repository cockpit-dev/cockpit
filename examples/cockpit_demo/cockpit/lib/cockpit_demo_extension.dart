// Dev-shell extension lives under cockpit/lib/ while keeping flutter_cockpit
// and drift strictly in dev_dependencies (enforced by package_metadata_test).
// ignore_for_file: depend_on_referenced_packages, implementation_imports

import 'dart:async';

import 'package:cockpit_demo/src/app/todo_app_service.dart';
import 'package:cockpit_demo/src/app/todo_sync_state.dart';
import 'package:cockpit_demo/src/data/cockpit_demo_database.dart';
import 'package:cockpit_demo/src/data/todo_repository.dart';
import 'package:cockpit_demo/src/model/todo_date_helpers.dart';
import 'package:cockpit_demo/src/model/todo_priority.dart';
import 'package:cockpit_demo/src/model/todo_settings.dart';
import 'package:cockpit_demo/src/model/todo_task.dart';
import 'package:cockpit_demo/src/model/todo_task_sync_status.dart';
import 'package:cockpit_demo/src/ui/screens/command_lab_screen.dart';
import 'package:cockpit_demo/src/ui/screens/completed_screen.dart';
import 'package:cockpit_demo/src/ui/screens/inbox_screen.dart';
import 'package:cockpit_demo/src/ui/screens/settings_screen.dart';
import 'package:cockpit_demo/src/ui/screens/task_detail_screen.dart';
import 'package:cockpit_demo/src/ui/screens/today_screen.dart';
import 'package:cockpit_demo/src/ui/widgets/todo_progress_chart.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';

/// Official 5.0 reference extension showcasing all six orthogonal Cockpit 5.0
/// app extension points while keeping `examples/cockpit_demo/lib/` completely
/// free of `flutter_cockpit` imports.
final class CockpitDemoExtension extends CockpitAppExtension {
  CockpitDemoExtension({
    TodoAppService? Function()? serviceResolver,
    CockpitDemoDatabase? database,
    GlobalKey<NavigatorState>? navigatorKey,
    DateTime Function()? nowProvider,
    Uri? liveFeedUri,
  }) : _serviceResolver = serviceResolver,
       _database = database,
       _navigatorKey = navigatorKey,
       _nowProvider = nowProvider ?? DateTime.now,
       _liveFeedUri = liveFeedUri {
    _dbTransport = DemoDbWorldTransport(
      databaseResolver: () => _database,
      serviceResolver: _resolveService,
      nowProvider: _nowProvider,
    );
    _idleContributor = _TodoSyncIdleContributor(
      serviceResolver: _resolveService,
    );
    _navigationAdapter = _CockpitDemoNavigationAdapter(
      serviceResolver: _resolveService,
      databaseResolver: () => _database,
      navigatorKeyResolver: () => _navigatorKey,
      nowProvider: _nowProvider,
      liveFeedUri: _liveFeedUri,
    );
  }

  static const String extensionId = 'cockpit_demo.showcase';

  final TodoAppService? Function()? _serviceResolver;
  CockpitDemoDatabase? _database;
  GlobalKey<NavigatorState>? _navigatorKey;
  final DateTime Function() _nowProvider;
  final Uri? _liveFeedUri;

  late final DemoDbWorldTransport _dbTransport;
  late final _TodoSyncIdleContributor _idleContributor;
  late final _CockpitDemoNavigationAdapter _navigationAdapter;
  CockpitEventSink? _events;
  TodoAppService? _boundService;

  TodoAppService? _resolveService() =>
      _serviceResolver?.call() ?? _boundService;

  @override
  String get id => extensionId;

  /// Binds live app collaborators after [CockpitDemoApp] constructs them.
  void bindRuntime({
    TodoAppService? service,
    CockpitDemoDatabase? database,
    GlobalKey<NavigatorState>? navigatorKey,
  }) {
    if (database != null) {
      _database = database;
    }
    if (navigatorKey != null) {
      _navigatorKey = navigatorKey;
    }
    if (service != null) {
      _bindServiceHooks(service);
    }
  }

  @override
  void onAttach(CockpitExtensionContext context) {
    _events = context.events;
    final current = _resolveService();
    if (current != null) {
      _bindServiceHooks(current);
    }
  }

  @override
  void onDetach() {
    _unbindServiceHooks();
    _events = null;
  }

  void _bindServiceHooks(TodoAppService service) {
    if (identical(_boundService, service)) {
      return;
    }
    _unbindServiceHooks();
    _boundService = service;
    service.onTaskSaved = (TodoTask task) {
      _events?.emit('task.saved', <String, Object?>{
        'taskId': task.id,
        'title': task.title,
        'priority': task.priority.name,
        'syncStatus': task.syncStatus.name,
      });
    };
    service.onSyncCompleted = (TodoSyncState state) {
      _events?.emit('sync.completed', <String, Object?>{
        'status': state.status.name,
        'pendingTaskCount': state.pendingTaskCount,
        'failedTaskCount': state.failedTaskCount,
        'conflictTaskCount': state.conflictTaskCount,
      });
    };
  }

  void _unbindServiceHooks() {
    final bound = _boundService;
    if (bound == null) {
      return;
    }
    bound.onTaskSaved = null;
    bound.onSyncCompleted = null;
    _boundService = null;
  }

  @override
  List<CockpitStateContributor> get stateContributors =>
      <CockpitStateContributor>[
        _TasksStateContributor(_resolveService),
        _SyncStateContributor(_resolveService),
        _SettingsStateContributor(_resolveService),
      ];

  @override
  List<CockpitControlAction> get controlActions => <CockpitControlAction>[
    _SetThemeModeAction(_resolveService),
    _SetSortModeAction(_resolveService),
    _SetCompactModeAction(_resolveService),
    _SeedTasksAction(
      serviceResolver: _resolveService,
      databaseResolver: () => _database,
      nowProvider: _nowProvider,
    ),
    _ClearTasksAction(
      serviceResolver: _resolveService,
      databaseResolver: () => _database,
    ),
  ];

  @override
  List<CockpitWorldTransport> get worldTransports => <CockpitWorldTransport>[
    _dbTransport,
  ];

  @override
  List<CockpitWidgetAdapter> get widgetAdapters => const <CockpitWidgetAdapter>[
    TodoProgressChartWidgetAdapter(),
  ];

  @override
  CockpitNavigationAdapter get navigationAdapter => _navigationAdapter;

  @override
  List<CockpitIdleContributor> get idleContributors => <CockpitIdleContributor>[
    _idleContributor,
  ];
}

// ---------------------------------------------------------------------------
// 1. Namespaced State Contributors
// ---------------------------------------------------------------------------

final class _TasksStateContributor extends CockpitStateContributor {
  const _TasksStateContributor(this._serviceResolver);

  final TodoAppService? Function() _serviceResolver;

  @override
  String get namespace => 'tasks';

  @override
  String get description => 'Current visible task list summary and counts.';

  @override
  Map<String, Object?> read(CockpitControlContext context) {
    final service = _serviceResolver();
    if (service == null) {
      return const <String, Object?>{'ready': false};
    }
    final tasks = service.listState.tasks;
    final byPriority = <String, int>{
      for (final p in TodoPriority.values) p.name: 0,
    };
    for (final task in tasks) {
      byPriority[task.priority.name] =
          (byPriority[task.priority.name] ?? 0) + 1;
    }
    return <String, Object?>{
      'ready': true,
      'total': tasks.length,
      'active': tasks.where((task) => !task.isCompleted).length,
      'completed': tasks.where((task) => task.isCompleted).length,
      'byPriority': byPriority,
      'focusedTaskId': service.listState.focusedTaskId,
    };
  }
}

final class _SyncStateContributor extends CockpitStateContributor {
  const _SyncStateContributor(this._serviceResolver);

  final TodoAppService? Function() _serviceResolver;

  @override
  String get namespace => 'sync';

  @override
  String get description => 'Live sync machine status and queue counters.';

  @override
  Map<String, Object?> read(CockpitControlContext context) {
    final service = _serviceResolver();
    if (service == null) {
      return const <String, Object?>{'ready': false};
    }
    final sync = service.syncState;
    return <String, Object?>{
      'ready': true,
      'status': sync.status.name,
      'isSyncing': service.isSyncing,
      'pendingTaskCount': sync.pendingTaskCount,
      'failedTaskCount': sync.failedTaskCount,
      'conflictTaskCount': sync.conflictTaskCount,
      'simulateFailure': sync.simulateFailure,
      'statusCode': sync.statusCode,
      'endpoint': sync.endpoint,
    };
  }
}

final class _SettingsStateContributor extends CockpitStateContributor {
  const _SettingsStateContributor(this._serviceResolver);

  final TodoAppService? Function() _serviceResolver;

  @override
  String get namespace => 'settings';

  @override
  String get description => 'Persisted theme, sorting, and density settings.';

  @override
  Map<String, Object?> read(CockpitControlContext context) {
    final service = _serviceResolver();
    if (service == null) {
      return const <String, Object?>{'ready': false};
    }
    final settings = service.settingsState.settings;
    return <String, Object?>{
      'ready': true,
      'themeMode': settings.themePreference.name,
      'sortMode': settings.sortMode.name,
      'showCompletedInInbox': settings.showCompletedInInbox,
      'compactMode': settings.compactMode,
    };
  }
}

// ---------------------------------------------------------------------------
// 2. Self-Describing Control Actions
// ---------------------------------------------------------------------------

final class _SetThemeModeAction extends CockpitControlAction {
  const _SetThemeModeAction(this._serviceResolver);

  final TodoAppService? Function() _serviceResolver;

  @override
  String get name => 'settings.setThemeMode';

  @override
  String get description => 'Updates the persisted theme preference.';

  @override
  Map<String, Object?> get inputSchema => const <String, Object?>{
    'type': 'object',
    'required': <String>['mode'],
    'additionalProperties': false,
    'properties': <String, Object?>{
      'mode': <String, Object?>{
        'type': 'string',
        'enum': <String>['system', 'light', 'dark'],
      },
    },
  };

  @override
  Future<Map<String, Object?>> invoke(
    CockpitControlContext context,
    Map<String, Object?> arguments,
  ) async {
    final service = _requireService(_serviceResolver, name);
    final mode = TodoThemePreference.values.byName(
      arguments['mode']! as String,
    );
    final current = service.settingsState.settings;
    await service.updateSettings(
      TodoSettings(
        themePreference: mode,
        sortMode: current.sortMode,
        showCompletedInInbox: current.showCompletedInInbox,
        compactMode: current.compactMode,
      ),
    );
    return <String, Object?>{'themeMode': mode.name};
  }
}

final class _SetSortModeAction extends CockpitControlAction {
  const _SetSortModeAction(this._serviceResolver);

  final TodoAppService? Function() _serviceResolver;

  @override
  String get name => 'settings.setSortMode';

  @override
  String get description => 'Updates the persisted task list sort order.';

  @override
  Map<String, Object?> get inputSchema => const <String, Object?>{
    'type': 'object',
    'required': <String>['mode'],
    'additionalProperties': false,
    'properties': <String, Object?>{
      'mode': <String, Object?>{
        'type': 'string',
        'enum': <String>['manual', 'dueDate', 'priority', 'updatedAt'],
      },
    },
  };

  @override
  Future<Map<String, Object?>> invoke(
    CockpitControlContext context,
    Map<String, Object?> arguments,
  ) async {
    final service = _requireService(_serviceResolver, name);
    final mode = TodoSortMode.values.byName(arguments['mode']! as String);
    final current = service.settingsState.settings;
    await service.updateSettings(
      TodoSettings(
        themePreference: current.themePreference,
        sortMode: mode,
        showCompletedInInbox: current.showCompletedInInbox,
        compactMode: current.compactMode,
      ),
    );
    return <String, Object?>{'sortMode': mode.name};
  }
}

final class _SetCompactModeAction extends CockpitControlAction {
  const _SetCompactModeAction(this._serviceResolver);

  final TodoAppService? Function() _serviceResolver;

  @override
  String get name => 'settings.setCompactMode';

  @override
  String get description => 'Toggles compact task row density.';

  @override
  Map<String, Object?> get inputSchema => const <String, Object?>{
    'type': 'object',
    'required': <String>['enabled'],
    'additionalProperties': false,
    'properties': <String, Object?>{
      'enabled': <String, Object?>{'type': 'boolean'},
    },
  };

  @override
  Future<Map<String, Object?>> invoke(
    CockpitControlContext context,
    Map<String, Object?> arguments,
  ) async {
    final service = _requireService(_serviceResolver, name);
    final enabled = arguments['enabled']! as bool;
    final current = service.settingsState.settings;
    await service.updateSettings(
      TodoSettings(
        themePreference: current.themePreference,
        sortMode: current.sortMode,
        showCompletedInInbox: current.showCompletedInInbox,
        compactMode: enabled,
      ),
    );
    return <String, Object?>{'compactMode': enabled};
  }
}

final class _SeedTasksAction extends CockpitControlAction {
  const _SeedTasksAction({
    required this.serviceResolver,
    required this.databaseResolver,
    required this.nowProvider,
  });

  final TodoAppService? Function() serviceResolver;
  final CockpitDemoDatabase? Function() databaseResolver;
  final DateTime Function() nowProvider;

  @override
  String get name => 'tasks.seed';

  @override
  String get description =>
      'Inserts deterministic tasks into the local Drift database.';

  @override
  Map<String, Object?> get inputSchema => const <String, Object?>{
    'type': 'object',
    'required': <String>['tasks'],
    'additionalProperties': false,
    'properties': <String, Object?>{
      'tasks': <String, Object?>{
        'type': 'array',
        'items': <String, Object?>{
          'type': 'object',
          'required': <String>['title'],
          'properties': <String, Object?>{
            'id': <String, Object?>{'type': 'string'},
            'title': <String, Object?>{'type': 'string'},
            'notes': <String, Object?>{'type': 'string'},
            'priority': <String, Object?>{
              'type': 'string',
              'enum': <String>['low', 'medium', 'high', 'urgent'],
            },
            'isCompleted': <String, Object?>{'type': 'boolean'},
            'dueOffsetDays': <String, Object?>{'type': 'integer'},
          },
        },
      },
    },
  };

  @override
  Future<Map<String, Object?>> invoke(
    CockpitControlContext context,
    Map<String, Object?> arguments,
  ) async {
    final db = databaseResolver();
    if (db == null) {
      throw StateError('No CockpitDemoDatabase is attached for "$name".');
    }
    final rawTasks = arguments['tasks']! as List<Object?>;
    final ids = await _insertSeedTasks(
      db,
      rawTasks,
      nowProvider: nowProvider,
      replaceExisting: false,
    );
    await serviceResolver()?.loadTasks();
    context.events.emit('tasks.seeded', <String, Object?>{'count': ids.length});
    return <String, Object?>{'insertedIds': ids};
  }
}

final class _ClearTasksAction extends CockpitControlAction {
  const _ClearTasksAction({
    required this.serviceResolver,
    required this.databaseResolver,
  });

  final TodoAppService? Function() serviceResolver;
  final CockpitDemoDatabase? Function() databaseResolver;

  @override
  String get name => 'tasks.clearAll';

  @override
  String get description => 'Deletes all tasks and sync state rows.';

  @override
  Set<CockpitTestSafetyEffect> get safetyEffects =>
      const <CockpitTestSafetyEffect>{CockpitTestSafetyEffect.destructive};

  @override
  Map<String, Object?> get inputSchema => const <String, Object?>{
    'type': 'object',
    'additionalProperties': false,
    'properties': <String, Object?>{},
  };

  @override
  Future<Map<String, Object?>> invoke(
    CockpitControlContext context,
    Map<String, Object?> arguments,
  ) async {
    final db = databaseResolver();
    if (db == null) {
      throw StateError('No CockpitDemoDatabase is attached for "$name".');
    }
    await db.transaction(() async {
      await db.customStatement('DELETE FROM task_sync_state');
      await db.delete(db.tasks).go();
    });
    await serviceResolver()?.loadTasks();
    return const <String, Object?>{'cleared': true};
  }
}

// ---------------------------------------------------------------------------
// 3. Custom World Transport (`world.extensions.demoDb`)
// ---------------------------------------------------------------------------

final class DemoDbWorldTransport implements CockpitWorldTransport {
  DemoDbWorldTransport({
    required CockpitDemoDatabase? Function() databaseResolver,
    required TodoAppService? Function() serviceResolver,
    DateTime Function()? nowProvider,
  }) : _databaseResolver = databaseResolver,
       _serviceResolver = serviceResolver,
       _nowProvider = nowProvider ?? DateTime.now;

  final CockpitDemoDatabase? Function() _databaseResolver;
  final TodoAppService? Function() _serviceResolver;
  final DateTime Function() _nowProvider;

  _DemoDbBackup? _backup;
  int _seedHits = 0;

  @override
  String get id => 'demoDb';

  @override
  List<CockpitWorldRuleState> get ruleStates =>
      _seedHits == 0 && _backup == null
      ? const <CockpitWorldRuleState>[]
      : <CockpitWorldRuleState>[
          CockpitWorldRuleState(
            id: 'demoDb.seed',
            transport: id,
            hits: _seedHits,
          ),
        ];

  @override
  int get unmatchedCount => 0;

  @override
  Future<void> apply(CockpitWorld? world, CockpitWorldAssetStore assets) async {
    final rawSpec = world?.extensions[id];
    final db = _databaseResolver();
    if (rawSpec == null) {
      final backup = _backup;
      if (backup != null && db != null) {
        await _restoreBackup(db, backup);
        _backup = null;
        _seedHits = 0;
        await _serviceResolver()?.loadTasks();
      }
      return;
    }

    if (db == null) {
      throw StateError(
        'World extension "$id" requires an attached CockpitDemoDatabase.',
      );
    }
    if (rawSpec is! Map) {
      throw const FormatException(
        'World extension "demoDb" must be a JSON object.',
      );
    }
    final rawTasks = rawSpec['tasks'];
    if (rawTasks is! List<Object?>) {
      throw const FormatException(
        'World extension "demoDb.tasks" must be a list of task objects.',
      );
    }

    final capturedNewBackup = _backup == null;
    final backup = _backup ?? await _captureBackup(db);
    try {
      await _insertSeedTasks(
        db,
        rawTasks,
        nowProvider: _nowProvider,
        replaceExisting: true,
      );
      _backup = backup;
    } on Object {
      if (capturedNewBackup) {
        _backup = null;
      }
      rethrow;
    }
    _seedHits += 1;
    await _serviceResolver()?.loadTasks();
  }

  @override
  Future<void> dispose() async {
    final backup = _backup;
    final db = _databaseResolver();
    if (backup != null && db != null) {
      await _restoreBackup(db, backup);
    }
    _backup = null;
    _seedHits = 0;
  }

  Future<_DemoDbBackup> _captureBackup(CockpitDemoDatabase db) async {
    final tasks = await db.select(db.tasks).get();
    final syncRows = await db
        .customSelect(
          'SELECT task_id, sync_status, local_revision, remote_revision, '
          'pending_change_json, sync_conflict_json, last_sync_failure, '
          'last_synced_at_epoch_ms FROM task_sync_state',
        )
        .get();
    return _DemoDbBackup(
      tasks: tasks,
      syncRows: syncRows.map((row) => row.data).toList(growable: false),
    );
  }

  Future<void> _restoreBackup(
    CockpitDemoDatabase db,
    _DemoDbBackup backup,
  ) async {
    await db.transaction(() async {
      await db.customStatement('DELETE FROM task_sync_state');
      await db.delete(db.tasks).go();
      for (final task in backup.tasks) {
        await db.into(db.tasks).insert(task.toCompanion(false));
      }
      for (final row in backup.syncRows) {
        await db.customStatement(
          'INSERT INTO task_sync_state ('
          'task_id, sync_status, local_revision, remote_revision, '
          'pending_change_json, sync_conflict_json, last_sync_failure, '
          'last_synced_at_epoch_ms'
          ') VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
          <Object?>[
            row['task_id'],
            row['sync_status'],
            row['local_revision'],
            row['remote_revision'],
            row['pending_change_json'],
            row['sync_conflict_json'],
            row['last_sync_failure'],
            row['last_synced_at_epoch_ms'],
          ],
        );
      }
    });
  }
}

final class _DemoDbBackup {
  const _DemoDbBackup({required this.tasks, required this.syncRows});

  final List<Task> tasks;
  final List<Map<String, dynamic>> syncRows;
}

// ---------------------------------------------------------------------------
// 4. Custom Widget Adapter (`TodoProgressChart`)
// ---------------------------------------------------------------------------

final class TodoProgressChartWidgetAdapter extends CockpitWidgetAdapter {
  const TodoProgressChartWidgetAdapter();

  static const String virtualTargetPrefix = 'todo-progress-chart-bar-';

  @override
  String get id => 'cockpit_demo.todo_progress_chart';

  @override
  bool matches(Element element) => element.widget is TodoProgressChart;

  @override
  CockpitWidgetInspection? inspect(
    Element element,
    CockpitWidgetAdapterContext context,
  ) {
    final chart = element.widget as TodoProgressChart;
    final counts = chart.countsByPriority;
    final summary = TodoPriority.values
        .map((priority) => '${priority.name}=${counts[priority] ?? 0}')
        .join(',');
    final customPaintBox = _findCustomPaintBox(element);
    final virtualTargets = <CockpitWidgetVirtualTarget>[];
    if (customPaintBox != null &&
        customPaintBox.attached &&
        customPaintBox.hasSize) {
      final slots = TodoProgressChart.barRects(customPaintBox.size);
      for (final priority in TodoPriority.values) {
        final localRect = slots[priority]!;
        final globalTopLeft = customPaintBox.localToGlobal(localRect.topLeft);
        final count = counts[priority] ?? 0;
        virtualTargets.add(
          CockpitWidgetVirtualTarget(
            id: '$virtualTargetPrefix${priority.name}',
            bounds: globalTopLeft & localRect.size,
            label: '${priority.name} priority bar',
            role: 'chartBar',
            value: '$count',
            selected: chart.selectedPriority == priority,
            supportedCommands: const <CockpitCommandType>{
              CockpitCommandType.tap,
            },
            properties: <String, Object?>{
              'priority': priority.name,
              'count': count,
              'selected': chart.selectedPriority == priority,
            },
          ),
        );
      }
    }
    return CockpitWidgetInspection(
      role: 'TodoProgressChart',
      label: 'Priority distribution chart',
      value: 'total=${chart.tasks.length},$summary',
      supportedCommands: const <CockpitCommandType>{CockpitCommandType.tap},
      properties: <String, Object?>{
        'total': chart.tasks.length,
        for (final entry in counts.entries) entry.key.name: entry.value,
      },
      virtualTargets: virtualTargets,
    );
  }

  @override
  Future<CockpitWidgetActionResult?> perform(
    Element element,
    CockpitCommand command,
    CockpitWidgetAdapterContext context,
  ) async {
    if (command.commandType != CockpitCommandType.tap) {
      return null;
    }
    final chart = element.widget as TodoProgressChart;
    final onPrioritySelected = chart.onPrioritySelected;
    if (onPrioritySelected == null) {
      return const CockpitWidgetActionResult(
        handled: true,
        success: false,
        errorCode: 'targetDisabled',
        errorMessage: 'Chart selection callback is not attached.',
      );
    }
    final counts = chart.countsByPriority;
    final locatorId = command.locator?.cockpitId;
    TodoPriority? selected;
    if (locatorId != null && locatorId.startsWith(virtualTargetPrefix)) {
      final name = locatorId.substring(virtualTargetPrefix.length);
      for (final candidate in TodoPriority.values) {
        if (candidate.name == name) {
          selected = candidate;
          break;
        }
      }
      if (selected == null) {
        return CockpitWidgetActionResult(
          handled: true,
          success: false,
          errorCode: 'targetNotFound',
          errorMessage: 'Unknown chart bar target "$locatorId".',
        );
      }
    }
    selected ??= TodoPriority.values.firstWhere(
      (priority) => (counts[priority] ?? 0) > 0,
      orElse: () => TodoPriority.medium,
    );
    onPrioritySelected(selected);
    return CockpitWidgetActionResult(
      handled: true,
      changed: true,
      data: <String, Object?>{
        'priority': selected.name,
        'count': counts[selected] ?? 0,
      },
    );
  }

  RenderBox? _findCustomPaintBox(Element root) {
    RenderBox? found;
    void visit(Element element) {
      if (found != null) {
        return;
      }
      if (element.widget is CustomPaint && element.renderObject is RenderBox) {
        found = element.renderObject! as RenderBox;
        return;
      }
      element.visitChildElements(visit);
    }

    root.visitChildElements(visit);
    return found;
  }
}

// ---------------------------------------------------------------------------
// 5. Navigation Adapter & Business Idle Contributor
// ---------------------------------------------------------------------------

/// Direct navigation adapter supporting `/tasks/:id`, typed
/// [TodoTaskDetailArgs] decoding, and `/tasks/detail-preview` mounting without
/// requiring prior UI navigation.
///
/// Framework equivalents follow the same shape inside `cockpit/`:
/// - **GoRouter**: build `Uri(path: request.path, queryParameters: request.query)`,
///   decode `request.params` into typed `extra`, and call `router.go/push(...)`.
/// - **AutoRoute**: switch on `request.path`, construct the typed `PageRouteInfo`,
///   and call `stackRouter.push/replace/replaceAll(...)`.
final class _CockpitDemoNavigationAdapter extends CockpitNavigationAdapter {
  const _CockpitDemoNavigationAdapter({
    required this.serviceResolver,
    required this.databaseResolver,
    required this.navigatorKeyResolver,
    required this.nowProvider,
    required this.liveFeedUri,
  });

  final TodoAppService? Function() serviceResolver;
  final CockpitDemoDatabase? Function() databaseResolver;
  final GlobalKey<NavigatorState>? Function() navigatorKeyResolver;
  final DateTime Function() nowProvider;
  final Uri? liveFeedUri;

  static const Map<String, Object?> _taskSchema = <String, Object?>{
    'type': 'object',
    'required': <String>['id', 'title'],
    'properties': <String, Object?>{
      'id': <String, Object?>{'type': 'string'},
      'title': <String, Object?>{'type': 'string'},
      'notes': <String, Object?>{'type': 'string'},
      'priority': <String, Object?>{
        'type': 'string',
        'enum': <String>['low', 'medium', 'high', 'urgent'],
      },
      'isCompleted': <String, Object?>{'type': 'boolean'},
      'localRevision': <String, Object?>{'type': 'integer'},
      'remoteRevision': <String, Object?>{'type': 'integer'},
    },
  };

  @override
  List<CockpitRouteDescriptor> describeRoutes() => <CockpitRouteDescriptor>[
    CockpitRouteDescriptor(
      path: '/inbox',
      description: 'Main inbox task queue.',
    ),
    CockpitRouteDescriptor(
      path: '/today',
      description: 'Active tasks due today.',
    ),
    CockpitRouteDescriptor(
      path: '/completed',
      description: 'Completed task archive.',
    ),
    CockpitRouteDescriptor(
      path: '/settings',
      description: 'Appearance, sort order, and sync relay settings.',
    ),
    CockpitRouteDescriptor(
      path: '/command-lab',
      description: 'Gesture and semantics verification playground.',
    ),
    CockpitRouteDescriptor(
      path: '/tasks/:id',
      description: 'Opens a task detail page by id or inline typed task args.',
      inputSchema: const <String, Object?>{
        'type': 'object',
        'additionalProperties': false,
        'properties': <String, Object?>{
          'task': _taskSchema,
          'initialTab': <String, Object?>{'type': 'integer'},
          'readOnly': <String, Object?>{'type': 'boolean'},
          'coverImageUrl': <String, Object?>{'type': 'string'},
        },
      },
      example: const <String, Object?>{
        'initialTab': 1,
        'readOnly': true,
        'coverImageUrl': 'https://example.invalid/cover.png',
      },
    ),
    CockpitRouteDescriptor(
      path: '/tasks/detail-preview',
      description:
          'Directly mounts TaskDetailScreen with typed TodoTaskDetailArgs.',
      inputSchema: const <String, Object?>{
        'type': 'object',
        'required': <String>['task'],
        'additionalProperties': false,
        'properties': <String, Object?>{
          'task': _taskSchema,
          'initialTab': <String, Object?>{'type': 'integer'},
          'readOnly': <String, Object?>{'type': 'boolean'},
          'coverImageUrl': <String, Object?>{'type': 'string'},
        },
      },
      example: const <String, Object?>{
        'task': <String, Object?>{
          'id': 'preview-42',
          'title': 'Review 5.0 release checklist',
          'priority': 'high',
        },
        'initialTab': 0,
        'readOnly': true,
      },
    ),
  ];

  @override
  Future<CockpitNavigationResult> navigate(
    CockpitNavigationRequest request,
    CockpitControlContext context,
  ) async {
    final navigator =
        navigatorKeyResolver()?.currentState ??
        (context.context != null ? Navigator.maybeOf(context.context!) : null);
    if (navigator == null) {
      return CockpitNavigationResult.error(
        code: 'navigationUnavailable',
        message: 'No Navigator is mounted for "${request.path}".',
        path: request.path,
        mode: request.mode,
      );
    }

    final mode = request.mode ?? CockpitNavigationMode.push;
    final path = request.path;

    if (path == '/tasks/detail-preview' || path.startsWith('/tasks/')) {
      return _navigateTaskDetail(navigator, request, mode);
    }

    final service = serviceResolver();
    if (service == null && path != '/command-lab') {
      return CockpitNavigationResult.error(
        code: 'navigationUnavailable',
        message: 'TodoAppService is not ready yet.',
        path: path,
        mode: mode,
      );
    }

    Widget page;
    switch (path) {
      case '/inbox':
        page = InboxScreen(
          service: service!,
          onOpenEditor: () async =>
              await navigator.pushNamed('/editor') as String?,
          onOpenTask: (task) => navigator.pushNamed('/detail', arguments: task),
          onOpenSettings: () => navigator.pushNamed('/settings'),
          onNavigateToIndex: (index) => _replaceTab(navigator, index),
          liveFeedUri: liveFeedUri,
        );
      case '/today':
        page = TodayScreen(
          service: service!,
          onOpenEditor: () async =>
              await navigator.pushNamed('/editor') as String?,
          onOpenTask: (task) => navigator.pushNamed('/detail', arguments: task),
          onOpenSettings: () => navigator.pushNamed('/settings'),
          onNavigateToIndex: (index) => _replaceTab(navigator, index),
          liveFeedUri: liveFeedUri,
        );
      case '/completed':
        page = CompletedScreen(
          service: service!,
          onOpenEditor: () async =>
              await navigator.pushNamed('/editor') as String?,
          onOpenTask: (task) => navigator.pushNamed('/detail', arguments: task),
          onOpenSettings: () => navigator.pushNamed('/settings'),
          onNavigateToIndex: (index) => _replaceTab(navigator, index),
          liveFeedUri: liveFeedUri,
        );
      case '/settings':
        page = SettingsScreen(service: service!);
      case '/command-lab':
        page = const CommandLabScreen();
      default:
        return CockpitNavigationResult.error(
          code: 'routeNotFound',
          message: 'Route "$path" is not registered.',
          path: path,
          mode: mode,
        );
    }

    _applyRoute(navigator, mode, path, page);
    return CockpitNavigationResult.ok(path: path, mode: mode);
  }

  Future<CockpitNavigationResult> _navigateTaskDetail(
    NavigatorState navigator,
    CockpitNavigationRequest request,
    CockpitNavigationMode mode,
  ) async {
    final service = _requireService(serviceResolver, request.path);
    final db = databaseResolver();
    if (db == null) {
      return CockpitNavigationResult.error(
        code: 'navigationUnavailable',
        message: 'No CockpitDemoDatabase is attached.',
        path: request.path,
        mode: mode,
      );
    }
    final repository = TodoRepository(db, clock: nowProvider);
    final args = await _decodeTaskDetailArgs(request, repository);

    final entry = CockpitRouteEntry(
      path: request.path,
      builder: (context, _) => TaskDetailScreen.fromArgs(
        service: service,
        repository: repository,
        args: args,
        nowProvider: nowProvider,
        onEdit: (task) async {
          await navigator.pushNamed('/editor', arguments: task);
          return repository.getTask(task.id);
        },
      ),
    );
    if (!navigator.mounted) {
      return CockpitNavigationResult.error(
        code: 'navigationUnavailable',
        message: 'Navigator unmounted before route "${request.path}" opened.',
        path: request.path,
        mode: mode,
      );
    }
    return entry.mount(
      navigator.context,
      CockpitNavigationRequest(
        path: request.path,
        query: request.query,
        params: request.params,
        mode: mode,
      ),
    );
  }

  Future<TodoTaskDetailArgs> _decodeTaskDetailArgs(
    CockpitNavigationRequest request,
    TodoRepository repository,
  ) async {
    final isPreview = request.path == '/tasks/detail-preview';
    final rawTask = request.params['task'];
    TodoTask? task;
    if (rawTask != null) {
      if (rawTask is! Map) {
        throw const FormatException('"task" must be a JSON object.');
      }
      task = _decodeTaskMap(rawTask, nowProvider());
    } else if (!isPreview) {
      final taskId = request.path.substring('/tasks/'.length).trim();
      if (taskId.isEmpty) {
        throw const FormatException('Task id in /tasks/:id must not be empty.');
      }
      task = await repository.getTask(taskId);
      if (task == null) {
        throw FormatException('Task "$taskId" was not found.');
      }
    } else {
      throw const FormatException(
        '/tasks/detail-preview requires a "task" object in params.',
      );
    }

    final tabParam = request.params['initialTab'] ?? request.query['tab'];
    final initialTab = switch (tabParam) {
      null => 0,
      int value => value,
      'overview' || '0' => 0,
      'history' || '1' => 1,
      _ => throw FormatException('Invalid tab "$tabParam".'),
    };
    if (initialTab < 0 || initialTab > 1) {
      throw FormatException('initialTab must be 0 or 1; got $initialTab.');
    }

    final readOnlyParam =
        request.params['readOnly'] ?? request.query['readOnly'];
    final readOnly = switch (readOnlyParam) {
      null => false,
      bool value => value,
      'true' => true,
      'false' => false,
      _ => throw FormatException('Invalid readOnly flag "$readOnlyParam".'),
    };

    final coverImageUrl = request.params['coverImageUrl'];
    if (coverImageUrl != null && coverImageUrl is! String) {
      throw const FormatException('"coverImageUrl" must be a string.');
    }

    return TodoTaskDetailArgs(
      task: task,
      initialTab: initialTab,
      readOnly: readOnly,
      coverImageUrl: coverImageUrl as String?,
    );
  }

  void _replaceTab(NavigatorState navigator, int index) {
    final routeName = switch (index) {
      1 => '/today',
      2 => '/completed',
      _ => '/inbox',
    };
    navigator.pushReplacementNamed(routeName);
  }

  void _applyRoute(
    NavigatorState navigator,
    CockpitNavigationMode mode,
    String path,
    Widget page,
  ) {
    final route = PageRouteBuilder<void>(
      settings: RouteSettings(name: path),
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, _, _) => page,
    );
    switch (mode) {
      case CockpitNavigationMode.push:
        unawaited(navigator.push(route));
      case CockpitNavigationMode.replace:
        unawaited(navigator.pushReplacement(route));
      case CockpitNavigationMode.reset:
        unawaited(navigator.pushAndRemoveUntil(route, (_) => false));
    }
  }
}

final class _TodoSyncIdleContributor extends CockpitIdleContributor {
  const _TodoSyncIdleContributor({required this.serviceResolver});

  final TodoAppService? Function() serviceResolver;

  @override
  String get id => 'todoSync';

  @override
  bool get isBusy => serviceResolver()?.isSyncing ?? false;

  @override
  String? get busyReason {
    final service = serviceResolver();
    if (service == null || !service.isSyncing) {
      return null;
    }
    return 'todoSync.${service.syncState.status.name}';
  }
}

// ---------------------------------------------------------------------------
// Shared helpers
// ---------------------------------------------------------------------------

TodoAppService _requireService(
  TodoAppService? Function() resolver,
  String operation,
) {
  final service = resolver();
  if (service == null) {
    throw StateError('The todo service is not ready yet; retry "$operation".');
  }
  return service;
}

TodoTask _decodeTaskMap(Map<Object?, Object?> raw, DateTime now) {
  final id = raw['id'];
  final title = raw['title'];
  if (id is! String || id.trim().isEmpty) {
    throw const FormatException('task.id must be a non-empty string.');
  }
  if (title is! String || title.trim().isEmpty) {
    throw const FormatException('task.title must be a non-empty string.');
  }
  final priorityRaw = raw['priority'] ?? 'medium';
  if (priorityRaw is! String) {
    throw const FormatException('task.priority must be a string.');
  }
  final priority = TodoPriority.values.firstWhere(
    (value) => value.name == priorityRaw,
    orElse: () => throw FormatException('Invalid priority "$priorityRaw".'),
  );
  final nowUtc = now.toUtc();
  return TodoTask(
    id: id.trim(),
    title: title.trim(),
    notes: raw['notes'] as String? ?? '',
    priority: priority,
    isCompleted: raw['isCompleted'] as bool? ?? false,
    displayOrder: 0,
    createdAt: nowUtc,
    updatedAt: nowUtc,
    syncStatus: TodoTaskSyncStatus.idle,
    localRevision: raw['localRevision'] as int? ?? 0,
    remoteRevision: raw['remoteRevision'] as int? ?? 0,
  );
}

Future<List<String>> _insertSeedTasks(
  CockpitDemoDatabase db,
  List<Object?> rawTasks, {
  required DateTime Function() nowProvider,
  required bool replaceExisting,
}) async {
  final now = nowProvider();
  final nowUtcMs = now.toUtc().millisecondsSinceEpoch;
  final insertedIds = <String>[];
  await db.transaction(() async {
    if (replaceExisting) {
      await db.customStatement('DELETE FROM task_sync_state');
      await db.delete(db.tasks).go();
    }
    for (var index = 0; index < rawTasks.length; index += 1) {
      final item = rawTasks[index];
      if (item is! Map) {
        throw FormatException('tasks[$index] must be a JSON object.');
      }
      final title = item['title'];
      if (title is! String || title.trim().isEmpty) {
        throw FormatException('tasks[$index].title must be non-empty.');
      }
      final rawId = item['id'];
      if (rawId != null && rawId is! String) {
        throw FormatException('tasks[$index].id must be a string.');
      }
      final trimmedId = (rawId as String?)?.trim();
      final id = trimmedId != null && trimmedId.isNotEmpty
          ? trimmedId
          : 'seed-$nowUtcMs-$index';
      final rawNotes = item['notes'];
      if (rawNotes != null && rawNotes is! String) {
        throw FormatException('tasks[$index].notes must be a string.');
      }
      final notes = rawNotes as String? ?? '';
      final rawPriority = item['priority'];
      if (rawPriority != null && rawPriority is! String) {
        throw FormatException('tasks[$index].priority must be a string.');
      }
      final priorityRaw = rawPriority as String? ?? 'medium';
      final priority = TodoPriority.values.firstWhere(
        (value) => value.name == priorityRaw,
        orElse: () => throw FormatException('Invalid priority "$priorityRaw".'),
      );
      final rawCompleted = item['isCompleted'];
      if (rawCompleted != null && rawCompleted is! bool) {
        throw FormatException('tasks[$index].isCompleted must be a boolean.');
      }
      final isCompleted = rawCompleted as bool? ?? false;
      final dueOffsetDays = item['dueOffsetDays'];
      if (dueOffsetDays != null && dueOffsetDays is! int) {
        throw FormatException(
          'tasks[$index].dueOffsetDays must be an integer.',
        );
      }
      final dueAtMs = dueOffsetDays is int
          ? todoDuePreset(
              dueOffsetDays,
              now: now,
            ).toUtc().millisecondsSinceEpoch
          : null;

      await db
          .into(db.tasks)
          .insertOnConflictUpdate(
            TasksCompanion.insert(
              id: id,
              title: title.trim(),
              notes: Value(notes.trim()),
              priority: Value(priority.storageValue),
              dueAtEpochMs: Value(dueAtMs),
              isCompleted: Value(isCompleted),
              completedAtEpochMs: Value(isCompleted ? nowUtcMs : null),
              displayOrder: index,
              createdAtEpochMs: nowUtcMs,
              updatedAtEpochMs: nowUtcMs,
            ),
          );
      insertedIds.add(id);
    }
  });
  return insertedIds;
}
