import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'app/todo_app_service.dart';
import 'data/cockpit_demo_database.dart';
import 'data/todo_repository.dart';
import 'l10n/todo_strings.dart';
import 'model/todo_date_helpers.dart';
import 'model/todo_filter.dart';
import 'model/todo_settings.dart';
import 'model/todo_task.dart';
import 'model/todo_task_sync_status.dart';
import 'network/todo_sync_gateway.dart';
import 'ui/screens/command_lab_screen.dart';
import 'ui/screens/completed_screen.dart';
import 'ui/screens/inbox_screen.dart';
import 'ui/screens/settings_screen.dart';
import 'ui/screens/sync_conflict_screen.dart';
import 'ui/screens/task_detail_screen.dart';
import 'ui/screens/task_editor_screen.dart';
import 'ui/screens/today_screen.dart';
import 'ui/theme/orbit_todo_theme.dart';

final class CockpitDemoApp extends StatefulWidget {
  const CockpitDemoApp({
    this.initialRouteName = '/inbox',
    this.navigatorKey,
    this.navigatorObservers = const <NavigatorObserver>[],
    this.database,
    this.syncGateway,
    this.locale,
    this.themeModeOverride,
    this.nowProvider,
    this.liveFeedUri,
    this.onServiceReady,
    super.key,
  });

  final String initialRouteName;
  final GlobalKey<NavigatorState>? navigatorKey;
  final List<NavigatorObserver> navigatorObservers;
  final CockpitDemoDatabase? database;
  final TodoSyncGatewayClient? syncGateway;
  final Locale? locale;
  final ThemeMode? themeModeOverride;
  final DateTime Function()? nowProvider;
  final Uri? liveFeedUri;

  /// Reports the live [TodoAppService] once it is constructed, so hosts such
  /// as the development shell can surface app state and wire extensions.
  final void Function(TodoAppService service)? onServiceReady;

  @override
  State<CockpitDemoApp> createState() => _CockpitDemoAppState();
}

final class _CockpitDemoAppState extends State<CockpitDemoApp> {
  final GlobalKey<NavigatorState> _internalNavigatorKey =
      GlobalKey<NavigatorState>();
  late final CockpitDemoDatabase _database =
      widget.database ?? CockpitDemoDatabase.local();
  late final TodoRepository _repository = TodoRepository(
    _database,
    clock: widget.nowProvider,
  );
  late final TodoSyncGatewayClient _syncGateway =
      widget.syncGateway ??
      TodoLoopbackSyncGateway(
        payloadBuilder: _buildSyncProbePayload,
        shouldSimulateFailure: () => _service.syncState.simulateFailure,
      );
  late final TodoAppService _service = TodoAppService(
    repository: _repository,
    syncGateway: _syncGateway,
    clock: widget.nowProvider,
  );

  GlobalKey<NavigatorState> get _navigatorKey =>
      widget.navigatorKey ?? _internalNavigatorKey;

  DateTime _now() => widget.nowProvider?.call() ?? DateTime.now();

  @override
  void initState() {
    super.initState();
    widget.onServiceReady?.call(_service);
    unawaited(_service.loadSettings());
    unawaited(_service.loadTags());
  }

  @override
  void didUpdateWidget(CockpitDemoApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.nowProvider != widget.nowProvider) {
      _service.clock = widget.nowProvider ?? DateTime.now;
    }
  }

  @override
  void dispose() {
    _service.dispose();
    unawaited(_syncGateway.close());
    if (widget.database == null) {
      unawaited(_database.close());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _service,
      builder: (context, _) {
        return MaterialApp(
          title: 'Super Cockpit',
          navigatorKey: _navigatorKey,
          locale: widget.locale,
          supportedLocales: TodoStrings.supportedLocales,
          localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
            TodoStrings.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: _buildTheme(Brightness.light),
          darkTheme: _buildTheme(Brightness.dark),
          themeMode:
              widget.themeModeOverride ??
              _themeModeFor(_service.settingsState.settings),
          navigatorObservers: widget.navigatorObservers,
          onGenerateInitialRoutes: (initialRoute) {
            return <Route<dynamic>>[
              _buildRoute(RouteSettings(name: widget.initialRouteName)),
            ];
          },
          onGenerateRoute: _buildRoute,
        );
      },
    );
  }

  Route<dynamic> _buildRoute(RouteSettings settings) {
    final normalizedName = _normalizeRouteName(settings.name);
    final normalizedSettings = normalizedName == settings.name
        ? settings
        : RouteSettings(name: normalizedName, arguments: settings.arguments);
    final routePath = Uri.tryParse(normalizedName)?.path ?? normalizedName;
    return MaterialPageRoute<void>(
      settings: normalizedSettings,
      builder: (context) {
        switch (routePath) {
          case '/today':
            return TodayScreen(
              service: _service,
              onOpenEditor: _openEditor,
              onOpenTask: _openTask,
              onOpenSettings: _openSettings,
              onNavigateToIndex: _navigateFromIndex,
              liveFeedUri: widget.liveFeedUri,
            );
          case '/completed':
            return CompletedScreen(
              service: _service,
              onOpenEditor: _openEditor,
              onOpenTask: _openTask,
              onOpenSettings: _openSettings,
              onNavigateToIndex: _navigateFromIndex,
              liveFeedUri: widget.liveFeedUri,
            );
          case '/editor':
            final task = settings.arguments as TodoTask?;
            return TaskEditorScreen(service: _service, task: task);
          case '/detail':
            final arguments = settings.arguments;
            if (arguments is TodoTaskDetailArgs) {
              return TaskDetailScreen.fromArgs(
                service: _service,
                repository: _repository,
                args: arguments,
                onEdit: _editTask,
                nowProvider: _now,
              );
            }
            if (arguments is! TodoTask) {
              return _fallbackScreen();
            }
            return TaskDetailScreen(
              service: _service,
              repository: _repository,
              task: arguments,
              onEdit: _editTask,
              nowProvider: _now,
            );
          case '/settings':
            return SettingsScreen(service: _service);
          case '/command-lab':
            return const CommandLabScreen();
          case '/sync-conflict':
            final task = settings.arguments;
            if (task is! TodoTask) {
              return _fallbackScreen();
            }
            return SyncConflictScreen(
              service: _service,
              repository: _repository,
              task: task,
            );
          case '/inbox':
          default:
            return InboxScreen(
              service: _service,
              onOpenEditor: _openEditor,
              onOpenTask: _openTask,
              onOpenSettings: _openSettings,
              onNavigateToIndex: _navigateFromIndex,
              liveFeedUri: widget.liveFeedUri,
            );
        }
      },
    );
  }

  Future<String?> _openEditor() async {
    final result = await _navigatorState.pushNamed('/editor');
    if (result is String && result.isNotEmpty) {
      return result;
    }
    return null;
  }

  Future<TodoTask?> _editTask(TodoTask task) async {
    await _navigatorState.pushNamed('/editor', arguments: task);
    return _repository.getTask(task.id);
  }

  Future<void> _openTask(TodoTask task) {
    return _navigatorState.pushNamed('/detail', arguments: task);
  }

  Future<void> _openSettings() {
    return _navigatorState.pushNamed('/settings');
  }

  void _navigateFromIndex(int index) {
    final routeName = switch (index) {
      1 => '/today',
      2 => '/completed',
      _ => '/inbox',
    };
    _navigatorState.pushReplacementNamed(routeName);
  }

  NavigatorState get _navigatorState {
    final state = _navigatorKey.currentState;
    if (state == null) {
      throw StateError('CockpitDemoApp navigator is not mounted.');
    }
    return state;
  }

  Future<Map<String, Object?>> _buildSyncProbePayload() async {
    final tasks = await _repository.fetchTasks(
      const TodoFilter(completionFilter: TodoCompletionFilter.all),
    );
    final settings = await _repository.readSettings();
    final now = _now();
    final activeCount = tasks.where((task) => !task.isCompleted).length;
    final completedCount = tasks.where((task) => task.isCompleted).length;
    final pendingCount = tasks
        .where((task) => task.syncStatus == TodoTaskSyncStatus.pending)
        .length;
    final failedCount = tasks
        .where((task) => task.syncStatus == TodoTaskSyncStatus.failed)
        .length;
    final conflictCount = tasks
        .where((task) => task.syncStatus == TodoTaskSyncStatus.conflicted)
        .length;
    final dueTodayCount = tasks
        .where((task) => isTodoDueToday(task.dueAt, now: now))
        .length;

    return <String, Object?>{
      'status': 'ready',
      'mode': 'local-first',
      'summary':
          'Local relay healthy · pending $pendingCount · conflicts $conflictCount · active $activeCount',
      'activeTaskCount': activeCount,
      'completedTaskCount': completedCount,
      'pendingTaskCount': pendingCount,
      'failedTaskCount': failedCount,
      'conflictTaskCount': conflictCount,
      'syncStatus': _service.syncState.status.name,
      'dueTodayCount': dueTodayCount,
      'sortMode': settings.sortMode.name,
      'compactMode': settings.compactMode,
      'checkedAt': now.toUtc().toIso8601String(),
    };
  }

  String _normalizeRouteName(String? raw) {
    if (raw == null || raw.isEmpty) {
      return '/inbox';
    }
    final uri = Uri.tryParse(raw);
    if (uri == null || !uri.hasScheme) {
      return raw.startsWith('/') ? raw : '/$raw';
    }
    final rawPath = uri.host.isEmpty ? uri.path : '/${uri.host}${uri.path}';
    final normalizedPath = rawPath.isEmpty
        ? '/inbox'
        : (rawPath.startsWith('/') ? rawPath : '/$rawPath');
    return uri.hasQuery ? '$normalizedPath?${uri.query}' : normalizedPath;
  }

  Widget _fallbackScreen() {
    return const Scaffold(
      body: Center(child: Text('Unable to load the requested task.')),
    );
  }

  ThemeData _buildTheme(Brightness brightness) {
    return OrbitTodoTheme.build(brightness);
  }

  ThemeMode _themeModeFor(TodoSettings settings) {
    return switch (settings.themePreference) {
      TodoThemePreference.system => ThemeMode.system,
      TodoThemePreference.light => ThemeMode.light,
      TodoThemePreference.dark => ThemeMode.dark,
    };
  }
}
