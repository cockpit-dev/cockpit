import 'package:cockpit_demo/src/app/todo_app_service.dart';
import 'package:cockpit_demo/src/cockpit_demo_app.dart';
import 'package:cockpit_demo/src/data/cockpit_demo_database.dart';
import 'package:cockpit_demo/src/model/todo_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';

import 'cockpit_launch_environment.dart';
import 'package:cockpit_demo_dev/cockpit_demo_extension.dart';

const bool _acceptance = bool.fromEnvironment('COCKPIT_DEMO_ACCEPTANCE');
const String _acceptancePlatform = String.fromEnvironment(
  'COCKPIT_DEMO_ACCEPTANCE_PLATFORM',
);
const String _defineFileValue = String.fromEnvironment(
  'COCKPIT_DEMO_DEFINE_FILE',
);
const bool _enableDebugDiagnostics = bool.fromEnvironment(
  'FLUTTER_COCKPIT_ENABLE_DEBUG_DIAGNOSTICS',
);
const bool _enableTapFeedback = bool.fromEnvironment(
  'FLUTTER_COCKPIT_ENABLE_TAP_FEEDBACK',
);
const bool _enableInteractionRecorder = bool.fromEnvironment(
  'FLUTTER_COCKPIT_ENABLE_INTERACTION_RECORDER',
);
const bool _enableHttpNetworkObserver = bool.fromEnvironment(
  'FLUTTER_COCKPIT_ENABLE_HTTP_NETWORK_OBSERVER',
  defaultValue: true,
);
const bool _enableRuntimeObserver = bool.fromEnvironment(
  'FLUTTER_COCKPIT_ENABLE_RUNTIME_OBSERVER',
  defaultValue: true,
);
const String _liveFeedUriValue = String.fromEnvironment(
  'COCKPIT_DEMO_LIVE_FEED_URI',
);

/// Builds the base 5.0 [FlutterCockpitConfig] shared by cold-start bootstrap
/// and widget-tree mounting.
FlutterCockpitConfig buildCockpitDemoConfig({
  List<CockpitAppExtension> extensions = const <CockpitAppExtension>[],
}) {
  return FlutterCockpitConfig(
    initialRouteName: '/inbox',
    recorder: const FlutterCockpitRecorderConfig(
      enabled: _enableInteractionRecorder,
    ),
    httpNetworkObserver: !_enableHttpNetworkObserver
        ? null
        : CockpitHttpNetworkObserverConfiguration(maxRetainedEntries: 80),
    runtimeObserverConfiguration: const CockpitRuntimeObserverConfiguration(
      enabled: _enableRuntimeObserver,
    ),
    diagnostics: const CockpitDiagnosticsConfig(
      enableRebuildTracking: _enableDebugDiagnostics,
      enableTapFeedback: _enableTapFeedback,
    ),
    extensions: extensions,
    remoteSession: CockpitRemoteSessionConfiguration.resolveFromEnvironment(
      fallback: const CockpitRemoteSessionConfiguration(
        enabled: true,
        host: '127.0.0.1',
        port: 47331,
      ),
    ),
  );
}

/// Resolves the optional live WebSocket feed URI from `--dart-define`.
Uri? resolveCockpitDemoLiveFeedUri() {
  return _liveFeedUriValue.trim().isEmpty
      ? null
      : Uri.tryParse(_liveFeedUriValue.trim());
}

/// Initializes the cold-start bootstrap gate, L2 environment transport, and
/// pre-registered [extensions] (including `demoDb`) before `runApp`.
Future<FlutterCockpitBinding> ensureCockpitDemoInitialized({
  CockpitDemoDatabase? database,
  GlobalKey<NavigatorState>? navigatorKey,
  CockpitDemoExtension? extension,
}) {
  final resolvedExtension =
      extension ??
      CockpitDemoExtension(
        database: database,
        navigatorKey: navigatorKey,
        nowProvider: _currentDemoNow,
        liveFeedUri: resolveCockpitDemoLiveFeedUri(),
      );
  return FlutterCockpit.ensureInitialized(
    buildCockpitDemoConfig(
      extensions: <CockpitAppExtension>[resolvedExtension],
    ),
  );
}

DateTime _currentDemoNow() => FlutterCockpit.isInitialized
    ? FlutterCockpit.binding.environmentWorldTransport.now()
    : DateTime.now();

Widget buildCockpitDemoDevelopmentApp({
  CockpitDemoDatabase? database,
  GlobalKey<NavigatorState>? navigatorKey,
  CockpitDemoExtension? extension,
  Uri? liveFeedUri,
}) {
  final resolvedNavigatorKey = navigatorKey ?? GlobalKey<NavigatorState>();
  final resolvedDatabase = database ?? CockpitDemoDatabase.local();
  final resolvedLiveFeedUri = liveFeedUri ?? resolveCockpitDemoLiveFeedUri();

  TodoAppService? service;
  AppLifecycleState? lastLifecycleState;
  FlutterCockpit.markEnvironmentBound(locale: true, themeMode: true);

  final resolvedExtension =
      extension ??
      CockpitDemoExtension(
        database: resolvedDatabase,
        navigatorKey: resolvedNavigatorKey,
        nowProvider: _currentDemoNow,
        liveFeedUri: resolvedLiveFeedUri,
      );
  resolvedExtension.bindRuntime(
    database: resolvedDatabase,
    navigatorKey: resolvedNavigatorKey,
  );

  final config = buildCockpitDemoConfig(
    extensions: <CockpitAppExtension>[resolvedExtension],
  );
  final navigatorObservers = <NavigatorObserver>[
    FlutterCockpit.createNavigatorObserver(),
  ];

  Widget child = ValueListenableBuilder<CockpitEnvironmentOverride>(
    valueListenable: FlutterCockpit.environment,
    builder: (context, environment, _) {
      final themeModeOverride = switch (environment.brightness) {
        Brightness.dark => ThemeMode.dark,
        Brightness.light => ThemeMode.light,
        null => null,
      };
      return CockpitDemoApp(
        initialRouteName: config.initialRouteName,
        navigatorKey: resolvedNavigatorKey,
        database: resolvedDatabase,
        locale: environment.locale ?? const Locale('en'),
        themeModeOverride: themeModeOverride,
        nowProvider: _currentDemoNow,
        liveFeedUri: resolvedLiveFeedUri,
        navigatorObservers: navigatorObservers,
        onServiceReady: (ready) {
          service = ready;
          resolvedExtension.bindRuntime(
            service: ready,
            database: resolvedDatabase,
            navigatorKey: resolvedNavigatorKey,
          );
        },
        onLifecycleStateChanged: (state) {
          lastLifecycleState = state;
        },
      );
    },
  );

  if (_acceptance) {
    final exposesRuntimeEnvironment = const <String>{
      'linux',
      'macos',
      'windows',
    }.contains(_acceptancePlatform);
    final environmentPlatform = exposesRuntimeEnvironment
        ? cockpitLaunchEnvironment('COCKPIT_ACCEPTANCE_PLATFORM')
        : null;
    final environmentInvocation = exposesRuntimeEnvironment
        ? cockpitLaunchEnvironment('COCKPIT_ACCEPTANCE_INVOCATION')
        : null;
    final launchConfigurationLabel = <String>[
      'Cockpit launch configuration',
      'platform=$_acceptancePlatform',
      'defineFile=$_defineFileValue',
      if (environmentPlatform != null)
        'environmentPlatform=$environmentPlatform',
      if (environmentInvocation != null)
        'environmentInvocation=$environmentInvocation',
    ].join(' ');
    child = CockpitTargetNode(
      registrationId: 'cockpit-launch-configuration',
      keyValue: 'cockpit-launch-configuration',
      tooltip: launchConfigurationLabel,
      typeName: 'LaunchConfiguration',
      child: child,
    );
  }

  return FlutterCockpitApp(
    config: config,
    appStateProvider: (context) => cockpitDemoAppState(
      service: service,
      acceptance: _acceptance,
      acceptancePlatform: _acceptancePlatform,
      defineFile: _defineFileValue,
      httpNetworkObserverEnabled: _enableHttpNetworkObserver,
      runtimeObserverEnabled: _enableRuntimeObserver,
      interactionRecorderEnabled: _enableInteractionRecorder,
      bindingRecorderEnabled:
          FlutterCockpit.binding.configuration.recorder.enabled,
      lastLifecycleState: lastLifecycleState?.name,
    ),
    appActions: cockpitDemoAppActions(() => service),
    child: child,
  );
}

/// Legacy 4.x app-registered quick operations retained so existing tests and
/// callers continue working unchanged alongside [CockpitDemoExtension].
Map<String, CockpitAppAction> cockpitDemoAppActions(
  TodoAppService? Function() serviceResolver,
) {
  return <String, CockpitAppAction>{
    'setThemeMode': (context, arguments) async {
      final settings = _requireSettings(serviceResolver, 'setThemeMode');
      final preference = _enumArgument<TodoThemePreference>(
        arguments,
        'mode',
        TodoThemePreference.values,
      );
      await _updateSettings(
        serviceResolver,
        TodoSettings(
          themePreference: preference,
          sortMode: settings.sortMode,
          showCompletedInInbox: settings.showCompletedInInbox,
          compactMode: settings.compactMode,
        ),
      );
      return <String, Object?>{'themeMode': preference.name};
    },
    'setSortMode': (context, arguments) async {
      final settings = _requireSettings(serviceResolver, 'setSortMode');
      final sortMode = _enumArgument<TodoSortMode>(
        arguments,
        'mode',
        TodoSortMode.values,
      );
      await _updateSettings(
        serviceResolver,
        TodoSettings(
          themePreference: settings.themePreference,
          sortMode: sortMode,
          showCompletedInInbox: settings.showCompletedInInbox,
          compactMode: settings.compactMode,
        ),
      );
      return <String, Object?>{'sortMode': sortMode.name};
    },
    'setCompactMode': (context, arguments) async {
      final settings = _requireSettings(serviceResolver, 'setCompactMode');
      final enabled = arguments['enabled'];
      if (enabled is! bool) {
        throw ArgumentError.value(
          enabled,
          'enabled',
          'setCompactMode requires a boolean "enabled" argument.',
        );
      }
      await _updateSettings(
        serviceResolver,
        TodoSettings(
          themePreference: settings.themePreference,
          sortMode: settings.sortMode,
          showCompletedInInbox: settings.showCompletedInInbox,
          compactMode: enabled,
        ),
      );
      return <String, Object?>{'compactMode': enabled};
    },
  };
}

TodoSettings _requireSettings(
  TodoAppService? Function() serviceResolver,
  String action,
) {
  final service = serviceResolver();
  if (service == null) {
    throw StateError('The todo service is not ready yet; retry "$action".');
  }
  return service.settingsState.settings;
}

Future<void> _updateSettings(
  TodoAppService? Function() serviceResolver,
  TodoSettings settings,
) {
  final service = serviceResolver();
  if (service == null) {
    throw StateError('The todo service is not ready yet; retry the action.');
  }
  return service.updateSettings(settings);
}

T _enumArgument<T extends Enum>(
  Map<String, Object?> arguments,
  String name,
  List<T> values,
) {
  final value = arguments[name];
  if (value is! String) {
    throw ArgumentError.value(
      value,
      name,
      'Expected a "$name" string argument; got ${value.runtimeType}.',
    );
  }
  for (final candidate in values) {
    if (candidate.name == value) return candidate;
  }
  throw ArgumentError.value(
    value,
    name,
    '"$name" must be one of ${values.map((value) => value.name).join(', ')}; '
    'got "$value".',
  );
}

/// Legacy 4.x app state snapshot surfaced through `describeApp`.
Map<String, Object?> cockpitDemoAppState({
  required TodoAppService? service,
  required bool acceptance,
  required String acceptancePlatform,
  required String defineFile,
  required bool httpNetworkObserverEnabled,
  required bool runtimeObserverEnabled,
  required bool interactionRecorderEnabled,
  required bool bindingRecorderEnabled,
  String? lastLifecycleState,
}) {
  final sync = service?.syncState;
  final settings = service?.settingsState.settings;
  return <String, Object?>{
    'acceptance': acceptance,
    'acceptancePlatform': acceptancePlatform,
    'httpNetworkObserverEnabled': httpNetworkObserverEnabled,
    'runtimeObserverEnabled': runtimeObserverEnabled,
    'interactionRecorderEnabled': interactionRecorderEnabled,
    'bindingRecorderEnabled': bindingRecorderEnabled,
    'defineFile': defineFile,
    'lastLifecycleState': ?lastLifecycleState,
    if (service != null) ...<String, Object?>{
      'syncStatus': sync?.status.name,
      'pendingTaskCount': sync?.pendingTaskCount,
      'failedTaskCount': sync?.failedTaskCount,
      'conflictTaskCount': sync?.conflictTaskCount,
      'taskCount': service.listState.tasks.length,
      'activeTaskCount': service.listState.tasks
          .where((task) => !task.isCompleted)
          .length,
      'themeMode': settings?.themePreference.name,
      'sortMode': settings?.sortMode.name,
      'compactMode': settings?.compactMode,
    },
  };
}
