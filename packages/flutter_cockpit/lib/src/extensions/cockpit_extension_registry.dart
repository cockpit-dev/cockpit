import 'dart:async';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart';

import '../executor/cockpit_execution_cancellation_token.dart';
import '../world/cockpit_world_transport.dart';
import 'cockpit_app_extension.dart';

/// Legacy 4.x callback signature matching `CockpitAppAction`.
typedef CockpitLegacyAppAction =
    FutureOr<Map<String, Object?>?> Function(
      BuildContext context,
      Map<String, Object?> arguments,
    );

/// Structured error isolated from a failing extension callback.
final class CockpitExtensionError {
  const CockpitExtensionError({
    required this.extensionId,
    required this.code,
    required this.message,
    this.component,
    this.details = const <String, Object?>{},
  });

  final String extensionId;
  final String code;
  final String message;
  final String? component;
  final Map<String, Object?> details;

  Map<String, Object?> toJson() => <String, Object?>{
    'extensionId': extensionId,
    'code': code,
    'message': message,
    if (component != null) 'component': component,
    if (details.isNotEmpty) 'details': details,
  };
}

/// Aggregated result of reading one or more state contributor namespaces.
final class CockpitStateReadResult {
  CockpitStateReadResult({
    required Map<String, Map<String, Object?>> values,
    List<CockpitExtensionError> errors = const <CockpitExtensionError>[],
  }) : values = Map<String, Map<String, Object?>>.unmodifiable(values),
       errors = List<CockpitExtensionError>.unmodifiable(errors);

  final Map<String, Map<String, Object?>> values;
  final List<CockpitExtensionError> errors;
}

/// Outcome of invoking a [CockpitControlAction] through [CockpitExtensionRegistry].
final class CockpitActionInvocationResult {
  const CockpitActionInvocationResult.success({
    required this.extensionId,
    required this.actionName,
    this.result,
    this.safetyEffects = const <CockpitTestSafetyEffect>{},
  }) : ok = true,
       error = null;

  const CockpitActionInvocationResult.failure({
    required this.actionName,
    required this.error,
    this.extensionId,
    this.safetyEffects = const <CockpitTestSafetyEffect>{},
  }) : ok = false,
       result = null;

  final bool ok;
  final String? extensionId;
  final String actionName;
  final Map<String, Object?>? result;
  final Set<CockpitTestSafetyEffect> safetyEffects;
  final CockpitExtensionError? error;
}

/// One active busy signal collected from registered [CockpitIdleContributor]s.
final class CockpitBusyReason {
  const CockpitBusyReason({
    required this.extensionId,
    required this.id,
    required this.reason,
  });

  final String extensionId;
  final String id;
  final String reason;

  Map<String, Object?> toJson() => <String, Object?>{
    'extensionId': extensionId,
    'id': id,
    'reason': reason,
  };
}

/// Dynamic, hot-reload-safe registry for [CockpitAppExtension] instances.
final class CockpitExtensionRegistry {
  CockpitExtensionRegistry({
    CockpitEventSink? eventSink,
    this.defaultTimeout = const Duration(seconds: 5),
    this.interceptorTimeout = const Duration(milliseconds: 500),
    this.maxPayloadChars = 64 * 1024,
    this.maxPayloadDepth = 8,
  }) : _eventSink = eventSink ?? const _NoopCockpitEventSink();

  final CockpitEventSink _eventSink;
  final Duration defaultTimeout;
  final Duration interceptorTimeout;
  final int maxPayloadChars;
  final int maxPayloadDepth;

  final Map<String, _RegisteredExtension> _entries =
      <String, _RegisteredExtension>{};
  final Map<String, Future<void>> _lifecycleChains = <String, Future<void>>{};
  final Set<VoidCallback> _listeners = <VoidCallback>{};
  int _generation = 0;

  CockpitEventSink get events => _eventSink;

  void addListener(VoidCallback listener) => _listeners.add(listener);

  void removeListener(VoidCallback listener) => _listeners.remove(listener);

  List<CockpitAppExtension> get extensions =>
      List<CockpitAppExtension>.unmodifiable(
        _entries.values.map((entry) => entry.extension),
      );

  List<CockpitStateContributor> get stateContributors =>
      List<CockpitStateContributor>.unmodifiable(<CockpitStateContributor>[
        for (final entry in _entries.values)
          ...entry.extension.stateContributors,
      ]);

  List<CockpitControlAction> get controlActions =>
      List<CockpitControlAction>.unmodifiable(<CockpitControlAction>[
        for (final entry in _entries.values) ...entry.extension.controlActions,
      ]);

  List<CockpitWorldTransport> get worldTransports =>
      List<CockpitWorldTransport>.unmodifiable(<CockpitWorldTransport>[
        for (final entry in _entries.values) ...entry.extension.worldTransports,
      ]);

  /// Registered widget adapters ordered from highest priority to lowest.
  List<CockpitWidgetAdapter> get widgetAdapters {
    final indexed = <({int order, CockpitWidgetAdapter adapter})>[];
    var order = 0;
    for (final entry in _entries.values) {
      for (final adapter in entry.extension.widgetAdapters) {
        indexed.add((order: order++, adapter: adapter));
      }
    }
    indexed.sort((a, b) {
      final byPriority = b.adapter.priority.compareTo(a.adapter.priority);
      return byPriority != 0 ? byPriority : a.order.compareTo(b.order);
    });
    return List<CockpitWidgetAdapter>.unmodifiable(
      indexed.map((item) => item.adapter),
    );
  }

  /// Most recently registered [CockpitNavigationAdapter], if any.
  CockpitNavigationAdapter? get navigationAdapter {
    CockpitNavigationAdapter? selected;
    for (final entry in _entries.values) {
      final adapter = entry.extension.navigationAdapter;
      if (adapter != null) {
        selected = adapter;
      }
    }
    return selected;
  }

  List<CockpitIdleContributor> get idleContributors =>
      List<CockpitIdleContributor>.unmodifiable(<CockpitIdleContributor>[
        for (final entry in _entries.values)
          ...entry.extension.idleContributors,
      ]);

  List<CockpitCommandInterceptor> get commandInterceptors =>
      List<CockpitCommandInterceptor>.unmodifiable(<CockpitCommandInterceptor>[
        for (final entry in _entries.values)
          ...entry.extension.commandInterceptors,
      ]);

  CockpitControlAction? findAction(String name) => _findActionEntry(name)?.item;

  CockpitStateContributor? findStateContributor(String namespace) =>
      _findStateEntry(namespace)?.item;

  /// Registers [extension] and returns an idempotent async `dispose` callback.
  ///
  /// Throws [StateError] when an extension with the same [CockpitAppExtension.id]
  /// is already registered unless [replaceExisting] is `true`. When replacing,
  /// the previous instance's `onDetach()` completes before the new instance's
  /// `onAttach()` runs.
  Future<void> Function() register(
    CockpitAppExtension extension, {
    bool replaceExisting = false,
  }) {
    final id = extension.id.trim();
    if (id.isEmpty) {
      throw ArgumentError.value(
        extension.id,
        'extension.id',
        'Extension id must not be empty.',
      );
    }
    final previous = _entries[id];
    if (previous != null && !replaceExisting) {
      throw StateError('Cockpit extension "$id" is already registered.');
    }
    _validateWorldTransportIds(extension, replacingId: id);

    final entry = _RegisteredExtension(
      extension: extension,
      generation: ++_generation,
    );
    _entries[id] = entry;
    _notifyListeners();

    _chainLifecycle(id, () async {
      if (previous != null && !previous.detached) {
        previous.detached = true;
        if (previous.attached) {
          await _runLifecycle(id, 'onDetach', previous.extension.onDetach);
        }
      }
      if (entry.detached) {
        return;
      }
      entry.attached = true;
      await _runLifecycle(
        id,
        'onAttach',
        () => entry.extension.onAttach(
          CockpitExtensionContext(events: _eventSink),
        ),
      );
    });

    return () async {
      if (entry.detached) {
        await (_lifecycleChains[id] ?? Future<void>.value());
        return;
      }
      entry.detached = true;
      final removed = identical(_entries[id], entry);
      if (removed) {
        _entries.remove(id);
        _notifyListeners();
      }
      final future = _chainLifecycle(id, () async {
        if (entry.attached) {
          await _runLifecycle(id, 'onDetach', entry.extension.onDetach);
        }
      });
      await future;
    };
  }

  /// Wraps legacy 4.x `appStateProvider` and `appActions` hooks as one
  /// replaceable internal extension.
  Future<void> Function() registerLegacyHooks({
    Map<String, Object?> Function(BuildContext context)? appStateProvider,
    Map<String, CockpitLegacyAppAction>? appActions,
    String extensionId = '_cockpit.legacy',
  }) {
    final hasState = appStateProvider != null;
    final hasActions = appActions != null && appActions.isNotEmpty;
    if (!hasState && !hasActions) {
      final existing = _entries.remove(extensionId);
      if (existing != null) {
        existing.detached = true;
        _notifyListeners();
        return () => _chainLifecycle(extensionId, () async {
          if (existing.attached) {
            await _runLifecycle(
              extensionId,
              'onDetach',
              existing.extension.onDetach,
            );
          }
        });
      }
      return () async {};
    }
    return register(
      _LegacyHooksExtension(
        id: extensionId,
        appStateProvider: appStateProvider,
        appActions: appActions,
      ),
      replaceExisting: true,
    );
  }

  /// Reads either the requested [namespaces] or all registered contributors,
  /// isolating failures and enforcing timeout, redaction, and payload bounds.
  Future<CockpitStateReadResult> readStateNamespaces({
    List<String>? namespaces,
    BuildContext? context,
    CockpitExecutionCancellationToken? cancellationToken,
    Duration? timeout,
  }) async {
    final targets = <({String extensionId, CockpitStateContributor item})>[];
    final errors = <CockpitExtensionError>[];
    if (namespaces == null) {
      for (final entry in _entries.values) {
        for (final contributor in entry.extension.stateContributors) {
          targets.add((extensionId: entry.extension.id, item: contributor));
        }
      }
    } else {
      for (final namespace in namespaces) {
        final found = _findStateEntry(namespace);
        if (found == null) {
          errors.add(
            CockpitExtensionError(
              extensionId: 'registry',
              component: namespace,
              code: 'stateNamespaceNotFound',
              message: 'State namespace "$namespace" is not registered.',
            ),
          );
          continue;
        }
        targets.add(found);
      }
    }

    final values = <String, Map<String, Object?>>{};
    final controlContext = CockpitControlContext(
      context: context,
      cancellationToken: cancellationToken,
      events: _eventSink,
    );
    final budget = timeout ?? defaultTimeout;
    for (final target in targets) {
      final namespace = target.item.namespace;
      try {
        final raw = await _runWithTimeoutAndCancel<Map<String, Object?>>(
          () => Future<Map<String, Object?>>.value(
            target.item.read(controlContext),
          ),
          timeout: budget,
          cancellationToken: cancellationToken,
        );
        values[namespace] = sanitizeCockpitExtensionPayload(
          raw,
          maxChars: maxPayloadChars,
          maxDepth: maxPayloadDepth,
        );
      } on TimeoutException {
        errors.add(
          CockpitExtensionError(
            extensionId: target.extensionId,
            component: namespace,
            code: 'stateReadTimeout',
            message:
                'State namespace "$namespace" timed out after ${budget.inMilliseconds}ms.',
          ),
        );
      } on CockpitExecutionCancelledException catch (error) {
        errors.add(
          CockpitExtensionError(
            extensionId: target.extensionId,
            component: namespace,
            code: 'stateReadCancelled',
            message: error.toString(),
          ),
        );
      } on FormatException catch (error) {
        errors.add(
          CockpitExtensionError(
            extensionId: target.extensionId,
            component: namespace,
            code: 'statePayloadInvalid',
            message: error.message,
          ),
        );
      } on Object catch (error) {
        errors.add(
          CockpitExtensionError(
            extensionId: target.extensionId,
            component: namespace,
            code: 'stateReadFailed',
            message: '$error',
          ),
        );
      }
    }
    return CockpitStateReadResult(values: values, errors: errors);
  }

  /// Validates [arguments] against the target action's `inputSchema`, executes
  /// it with timeout and cancellation support, and sanitizes its return map.
  Future<CockpitActionInvocationResult> invokeControlAction(
    String name, {
    Map<String, Object?> arguments = const <String, Object?>{},
    BuildContext? context,
    CockpitExecutionCancellationToken? cancellationToken,
    Duration? timeout,
  }) async {
    final found = _findActionEntry(name);
    if (found == null) {
      return CockpitActionInvocationResult.failure(
        actionName: name,
        error: CockpitExtensionError(
          extensionId: 'registry',
          component: name,
          code: 'appActionNotFound',
          message: 'Control action "$name" is not registered.',
        ),
      );
    }

    final action = found.item;
    final extensionId = found.extensionId;
    final violations = validateCockpitJsonSchema(arguments, action.inputSchema);
    if (violations.isNotEmpty) {
      return CockpitActionInvocationResult.failure(
        extensionId: extensionId,
        actionName: name,
        safetyEffects: action.safetyEffects,
        error: CockpitExtensionError(
          extensionId: extensionId,
          component: name,
          code: 'appActionInvalidArguments',
          message: 'Arguments for action "$name" failed schema validation.',
          details: <String, Object?>{'errors': violations},
        ),
      );
    }

    final controlContext = CockpitControlContext(
      context: context,
      cancellationToken: cancellationToken,
      events: _eventSink,
    );
    final budget = timeout ?? defaultTimeout;
    try {
      final raw = await _runWithTimeoutAndCancel<Map<String, Object?>?>(
        () => Future<Map<String, Object?>?>.value(
          action.invoke(controlContext, arguments),
        ),
        timeout: budget,
        cancellationToken: cancellationToken,
      );
      final Map<String, Object?>? sanitized;
      try {
        sanitized = raw == null
            ? null
            : sanitizeCockpitExtensionPayload(
                raw,
                maxChars: maxPayloadChars,
                maxDepth: maxPayloadDepth,
              );
      } on FormatException catch (error) {
        return CockpitActionInvocationResult.failure(
          extensionId: extensionId,
          actionName: name,
          safetyEffects: action.safetyEffects,
          error: CockpitExtensionError(
            extensionId: extensionId,
            component: name,
            code: 'appActionInvalidResult',
            message: error.message,
          ),
        );
      }
      return CockpitActionInvocationResult.success(
        extensionId: extensionId,
        actionName: name,
        result: sanitized,
        safetyEffects: action.safetyEffects,
      );
    } on TimeoutException {
      return CockpitActionInvocationResult.failure(
        extensionId: extensionId,
        actionName: name,
        safetyEffects: action.safetyEffects,
        error: CockpitExtensionError(
          extensionId: extensionId,
          component: name,
          code: 'appActionTimeout',
          message:
              'Control action "$name" timed out after ${budget.inMilliseconds}ms.',
        ),
      );
    } on CockpitExecutionCancelledException catch (error) {
      return CockpitActionInvocationResult.failure(
        extensionId: extensionId,
        actionName: name,
        safetyEffects: action.safetyEffects,
        error: CockpitExtensionError(
          extensionId: extensionId,
          component: name,
          code: 'appActionCancelled',
          message: error.toString(),
        ),
      );
    } on Object catch (error) {
      return CockpitActionInvocationResult.failure(
        extensionId: extensionId,
        actionName: name,
        safetyEffects: action.safetyEffects,
        error: CockpitExtensionError(
          extensionId: extensionId,
          component: name,
          code: 'appActionFailed',
          message: '$error',
        ),
      );
    }
  }

  /// Validates [request.params] against the matching route descriptor schema
  /// (when present) before forwarding to [navigationAdapter].
  Future<CockpitNavigationResult> navigate(
    CockpitNavigationRequest request, {
    BuildContext? context,
    CockpitExecutionCancellationToken? cancellationToken,
  }) async {
    final found = _findNavigationAdapterEntry();
    if (found == null) {
      return CockpitNavigationResult.error(
        code: 'navigationUnavailable',
        message: 'No CockpitNavigationAdapter is registered.',
        path: request.path,
        mode: request.mode,
      );
    }
    try {
      final matchedRoute = _matchRouteDescriptor(
        found.item.describeRoutes(),
        request.path,
      );
      if (matchedRoute != null && matchedRoute.inputSchema.isNotEmpty) {
        final violations = validateCockpitJsonSchema(
          request.params,
          matchedRoute.inputSchema,
        );
        if (violations.isNotEmpty) {
          return CockpitNavigationResult.error(
            code: 'navigationInvalidParams',
            message:
                'Navigation params for "${request.path}" failed schema validation.',
            path: request.path,
            mode: request.mode,
            details: <String, Object?>{
              'extensionId': found.extensionId,
              'errors': violations,
            },
          );
        }
      }
      return await _runWithTimeoutAndCancel<CockpitNavigationResult>(
        () => found.item.navigate(
          request,
          CockpitControlContext(
            context: context,
            cancellationToken: cancellationToken,
            events: _eventSink,
          ),
        ),
        timeout: defaultTimeout,
        cancellationToken: cancellationToken,
      );
    } on TimeoutException {
      return CockpitNavigationResult.error(
        code: 'navigationTimeout',
        message:
            'Navigation to "${request.path}" timed out after '
            '${defaultTimeout.inMilliseconds}ms.',
        path: request.path,
        mode: request.mode,
        details: <String, Object?>{'extensionId': found.extensionId},
      );
    } on CockpitExecutionCancelledException catch (error) {
      return CockpitNavigationResult.error(
        code: 'navigationCancelled',
        message: error.toString(),
        path: request.path,
        mode: request.mode,
        details: <String, Object?>{'extensionId': found.extensionId},
      );
    } on FormatException catch (error) {
      return CockpitNavigationResult.error(
        code: 'navigationInvalidParams',
        message:
            'Navigation params for "${request.path}" are invalid: ${error.message}',
        path: request.path,
        mode: request.mode,
        details: <String, Object?>{'extensionId': found.extensionId},
      );
    } on ArgumentError catch (error) {
      return CockpitNavigationResult.error(
        code: 'navigationInvalidParams',
        message: 'Navigation params for "${request.path}" are invalid: $error',
        path: request.path,
        mode: request.mode,
        details: <String, Object?>{'extensionId': found.extensionId},
      );
    } on TypeError catch (error) {
      return CockpitNavigationResult.error(
        code: 'navigationInvalidParams',
        message:
            'Navigation params for "${request.path}" failed type decoding: $error',
        path: request.path,
        mode: request.mode,
        details: <String, Object?>{'extensionId': found.extensionId},
      );
    } on Object catch (error) {
      return CockpitNavigationResult.error(
        code: 'navigationFailed',
        message: '$error',
        path: request.path,
        mode: request.mode,
        details: <String, Object?>{'extensionId': found.extensionId},
      );
    }
  }

  /// Collects busy reasons from all registered [CockpitIdleContributor]s.
  ///
  /// Errors from a faulty contributor are emitted via [events] and skipped so
  /// they never wedge `waitForUiIdle`.
  List<CockpitBusyReason> collectBusyReasons() {
    final reasons = <CockpitBusyReason>[];
    for (final entry in _entries.values) {
      final extensionId = entry.extension.id;
      for (final contributor in entry.extension.idleContributors) {
        try {
          if (!contributor.isBusy) {
            continue;
          }
          final reason = contributor.busyReason?.trim();
          reasons.add(
            CockpitBusyReason(
              extensionId: extensionId,
              id: contributor.id,
              reason: (reason == null || reason.isEmpty)
                  ? '${contributor.id}.busy'
                  : reason,
            ),
          );
        } on Object catch (error) {
          _emitExtensionError(
            extensionId: extensionId,
            component: contributor.id,
            code: 'idleContributorFailed',
            message: '$error',
          );
        }
      }
    }
    return reasons;
  }

  /// Runs every registered interceptor's `beforeCommand` hook in isolation.
  Future<void> runBeforeCommandInterceptors(CockpitCommand command) =>
      _runInterceptors(
        'beforeCommand',
        (interceptor) => interceptor.beforeCommand(command),
      );

  /// Runs every registered interceptor's `afterCommand` hook in isolation.
  Future<void> runAfterCommandInterceptors(
    CockpitCommand command,
    CockpitCommandResult result,
  ) => _runInterceptors(
    'afterCommand',
    (interceptor) => interceptor.afterCommand(command, result),
  );

  /// Returns a bounded JSON self-description of all registered extensions.
  Map<String, Object?> describeExtensions() {
    final extensionSummaries = <Map<String, Object?>>[];
    final stateNamespaces = <Map<String, Object?>>[];
    final actions = <Map<String, Object?>>[];
    final transportIds = <String>[];
    final adapters = <Map<String, Object?>>[];
    final idle = <Map<String, Object?>>[];
    final interceptors = <Map<String, Object?>>[];

    for (final entry in _entries.values) {
      final ext = entry.extension;
      extensionSummaries.add(<String, Object?>{
        'id': ext.id,
        'stateNamespaces': <String>[
          for (final c in ext.stateContributors) c.namespace,
        ],
        'actions': <String>[for (final a in ext.controlActions) a.name],
        'worldTransports': <String>[for (final t in ext.worldTransports) t.id],
        'widgetAdapters': <String>[for (final w in ext.widgetAdapters) w.id],
        'hasNavigationAdapter': ext.navigationAdapter != null,
        'idleContributors': <String>[
          for (final i in ext.idleContributors) i.id,
        ],
        'commandInterceptors': <String>[
          for (final i in ext.commandInterceptors) i.id,
        ],
      });
      for (final contributor in ext.stateContributors) {
        stateNamespaces.add(<String, Object?>{
          'namespace': contributor.namespace,
          if (contributor.description.isNotEmpty)
            'description': contributor.description,
          'extensionId': ext.id,
        });
      }
      for (final action in ext.controlActions) {
        actions.add(<String, Object?>{
          'name': action.name,
          if (action.description.isNotEmpty) 'description': action.description,
          'extensionId': ext.id,
          if (action.inputSchema.isNotEmpty) 'inputSchema': action.inputSchema,
          if (action.safetyEffects.isNotEmpty)
            'safetyEffects': action.safetyEffects
                .map((effect) => effect.name)
                .toList(growable: false),
        });
      }
      for (final transport in ext.worldTransports) {
        transportIds.add(transport.id);
      }
      for (final adapter in ext.widgetAdapters) {
        adapters.add(<String, Object?>{
          'id': adapter.id,
          'priority': adapter.priority,
          'extensionId': ext.id,
        });
      }
      for (final contributor in ext.idleContributors) {
        idle.add(<String, Object?>{
          'id': contributor.id,
          'extensionId': ext.id,
        });
      }
      for (final interceptor in ext.commandInterceptors) {
        interceptors.add(<String, Object?>{
          'id': interceptor.id,
          'extensionId': ext.id,
        });
      }
    }

    transportIds.sort();
    adapters.sort(
      (a, b) => (b['priority']! as int).compareTo(a['priority']! as int),
    );

    final routes = <Map<String, Object?>>[];
    final navEntry = _findNavigationAdapterEntry();
    if (navEntry != null) {
      try {
        for (final route in navEntry.item.describeRoutes()) {
          routes.add(route.toJson());
        }
      } on Object catch (error) {
        _emitExtensionError(
          extensionId: navEntry.extensionId,
          component: 'navigationAdapter.describeRoutes',
          code: 'describeRoutesFailed',
          message: '$error',
        );
      }
    }

    return <String, Object?>{
      'extensions': extensionSummaries,
      'stateNamespaces': stateNamespaces,
      'actions': actions,
      'worldTransports': transportIds,
      'widgetAdapters': adapters,
      'routes': routes,
      'idleContributors': idle,
      'commandInterceptors': interceptors,
    };
  }

  /// Detaches and removes every registered extension.
  Future<void> dispose() async {
    final snapshot = _entries.values.toList(growable: false);
    _entries.clear();
    _notifyListeners();
    for (final entry in snapshot.reversed) {
      if (entry.detached) {
        continue;
      }
      entry.detached = true;
      await _chainLifecycle(entry.extension.id, () async {
        if (entry.attached) {
          await _runLifecycle(
            entry.extension.id,
            'onDetach',
            entry.extension.onDetach,
          );
        }
      });
    }
  }

  static const Set<String> _reservedWorldTransportIds = <String>{
    'http',
    'ws',
    'channel',
    'environment',
    'fixtures',
  };

  void _validateWorldTransportIds(
    CockpitAppExtension extension, {
    required String replacingId,
  }) {
    final seenInNew = <String>{};
    for (final transport in extension.worldTransports) {
      if (_reservedWorldTransportIds.contains(transport.id)) {
        throw StateError(
          'World transport "${transport.id}" from extension "${extension.id}" '
          'conflicts with a built-in Cockpit world transport.',
        );
      }
      if (!seenInNew.add(transport.id)) {
        throw StateError(
          'Extension "${extension.id}" declares duplicate world transport '
          '"${transport.id}".',
        );
      }
      for (final entry in _entries.values) {
        if (entry.extension.id == replacingId) {
          continue;
        }
        if (entry.extension.worldTransports.any((t) => t.id == transport.id)) {
          throw StateError(
            'World transport "${transport.id}" from extension "${extension.id}" '
            'conflicts with extension "${entry.extension.id}".',
          );
        }
      }
    }
  }

  CockpitRouteDescriptor? _matchRouteDescriptor(
    List<CockpitRouteDescriptor> routes,
    String requestPath,
  ) {
    CockpitRouteDescriptor? patternMatch;
    for (final route in routes) {
      if (route.path == requestPath) {
        return route;
      }
      if (patternMatch == null &&
          route.path.contains(':') &&
          _matchesParameterizedPath(route.path, requestPath)) {
        patternMatch = route;
      }
    }
    return patternMatch;
  }

  bool _matchesParameterizedPath(String pattern, String path) {
    final patternSegments = pattern.split('/');
    final pathSegments = path.split('/');
    if (patternSegments.length != pathSegments.length) {
      return false;
    }
    for (var i = 0; i < patternSegments.length; i += 1) {
      final expected = patternSegments[i];
      final actual = pathSegments[i];
      if (expected.startsWith(':') && expected.length > 1) {
        if (actual.isEmpty) {
          return false;
        }
        continue;
      }
      if (expected != actual) {
        return false;
      }
    }
    return true;
  }

  ({String extensionId, CockpitStateContributor item})? _findStateEntry(
    String namespace,
  ) {
    ({String extensionId, CockpitStateContributor item})? found;
    for (final entry in _entries.values) {
      for (final contributor in entry.extension.stateContributors) {
        if (contributor.namespace == namespace) {
          found = (extensionId: entry.extension.id, item: contributor);
        }
      }
    }
    return found;
  }

  ({String extensionId, CockpitControlAction item})? _findActionEntry(
    String name,
  ) {
    ({String extensionId, CockpitControlAction item})? found;
    for (final entry in _entries.values) {
      for (final action in entry.extension.controlActions) {
        if (action.name == name) {
          found = (extensionId: entry.extension.id, item: action);
        }
      }
    }
    return found;
  }

  ({String extensionId, CockpitNavigationAdapter item})?
  _findNavigationAdapterEntry() {
    ({String extensionId, CockpitNavigationAdapter item})? found;
    for (final entry in _entries.values) {
      final adapter = entry.extension.navigationAdapter;
      if (adapter != null) {
        found = (extensionId: entry.extension.id, item: adapter);
      }
    }
    return found;
  }

  Future<void> _runInterceptors(
    String hook,
    FutureOr<void> Function(CockpitCommandInterceptor interceptor) invoke,
  ) async {
    final snapshot = <({String extensionId, CockpitCommandInterceptor item})>[
      for (final entry in _entries.values)
        for (final interceptor in entry.extension.commandInterceptors)
          (extensionId: entry.extension.id, item: interceptor),
    ];
    for (final target in snapshot) {
      try {
        await Future<void>.value(
          invoke(target.item),
        ).timeout(interceptorTimeout);
      } on Object catch (error) {
        _emitExtensionError(
          extensionId: target.extensionId,
          component: '${target.item.id}.$hook',
          code: error is TimeoutException
              ? 'interceptorTimeout'
              : 'interceptorFailed',
          message: '$error',
        );
      }
    }
  }

  Future<void> _runLifecycle(
    String extensionId,
    String hook,
    FutureOr<void> Function() action,
  ) async {
    try {
      await Future<void>.value(action()).timeout(defaultTimeout);
    } on Object catch (error) {
      _emitExtensionError(
        extensionId: extensionId,
        component: hook,
        code: error is TimeoutException
            ? 'extensionLifecycleTimeout'
            : 'extensionLifecycleFailed',
        message: '$error',
      );
    }
  }

  Future<void> _chainLifecycle(String id, Future<void> Function() step) {
    final previous = _lifecycleChains[id] ?? Future<void>.value();
    final next = previous
        .catchError((Object _, StackTrace _) {})
        .then((_) => step());
    _lifecycleChains[id] = next;
    unawaited(
      next.whenComplete(() {
        if (identical(_lifecycleChains[id], next)) {
          _lifecycleChains.remove(id);
        }
      }),
    );
    return next;
  }

  void _notifyListeners() {
    for (final listener in _listeners.toList(growable: false)) {
      listener();
    }
  }

  void _emitExtensionError({
    required String extensionId,
    required String component,
    required String code,
    required String message,
  }) {
    try {
      _eventSink.emit('extension.error', <String, Object?>{
        'extensionId': extensionId,
        'component': component,
        'code': code,
        'message': message,
      });
    } on Object {
      // Event sink failures must never escape error isolation.
    }
  }
}

Future<T> _runWithTimeoutAndCancel<T>(
  Future<T> Function() run, {
  required Duration timeout,
  CockpitExecutionCancellationToken? cancellationToken,
}) async {
  cancellationToken?.throwIfCancelled();
  final operation = run();
  if (cancellationToken == null) {
    return operation.timeout(timeout);
  }
  final completer = Completer<T>();
  final removeCancel = cancellationToken.addListener(() {
    if (!completer.isCompleted) {
      completer.completeError(
        CockpitExecutionCancelledException(cancellationToken.reason),
      );
    }
  });
  final timer = Timer(timeout, () {
    if (!completer.isCompleted) {
      completer.completeError(
        TimeoutException('Extension call timed out.', timeout),
      );
    }
  });
  operation.then(
    (value) {
      if (!completer.isCompleted) {
        completer.complete(value);
      }
    },
    onError: (Object error, StackTrace stackTrace) {
      if (!completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
    },
  );
  try {
    return await completer.future;
  } finally {
    timer.cancel();
    removeCancel();
  }
}

/// Validates [value] against the lightweight JSON Schema subset used by
/// [CockpitControlAction.inputSchema] and [CockpitRouteDescriptor.inputSchema].
List<String> validateCockpitJsonSchema(
  Object? value,
  Map<String, Object?> schema, {
  String path = r'$',
}) {
  if (schema.isEmpty) {
    return const <String>[];
  }
  final errors = <String>[];
  _validateSchemaNode(value, schema, path, errors);
  return errors;
}

void _validateSchemaNode(
  Object? value,
  Map<String, Object?> schema,
  String path,
  List<String> errors,
) {
  final rawType = schema['type'];
  if (rawType != null) {
    final allowedTypes = rawType is List
        ? rawType.whereType<String>().toList(growable: false)
        : rawType is String
        ? <String>[rawType]
        : const <String>[];
    if (allowedTypes.isNotEmpty &&
        !allowedTypes.any((type) => _matchesJsonType(value, type))) {
      errors.add('$path expected type ${allowedTypes.join('|')}.');
      return;
    }
  }

  final rawEnum = schema['enum'];
  if (rawEnum is List) {
    const equality = DeepCollectionEquality();
    if (!rawEnum.any((candidate) => equality.equals(candidate, value))) {
      errors.add('$path must be one of the allowed enum values.');
      return;
    }
  }

  if (value is Map) {
    final required = schema['required'];
    if (required is List) {
      for (final field in required) {
        if (field is String && !value.containsKey(field)) {
          errors.add('$path.$field is required.');
        }
      }
    }
    final properties = schema['properties'];
    final propertyMap = properties is Map
        ? properties
        : const <Object?, Object?>{};
    final additionalProperties = schema['additionalProperties'];
    for (final entry in value.entries) {
      final key = '${entry.key}';
      final childSchema = propertyMap[key];
      if (childSchema is Map<String, Object?>) {
        _validateSchemaNode(entry.value, childSchema, '$path.$key', errors);
      } else if (childSchema is Map) {
        _validateSchemaNode(
          entry.value,
          Map<String, Object?>.from(childSchema),
          '$path.$key',
          errors,
        );
      } else if (!propertyMap.containsKey(key)) {
        if (additionalProperties == false) {
          errors.add('$path.$key is not allowed.');
        } else if (additionalProperties is Map) {
          _validateSchemaNode(
            entry.value,
            Map<String, Object?>.from(additionalProperties),
            '$path.$key',
            errors,
          );
        }
      }
    }
  } else if (value is List) {
    final minItems = schema['minItems'];
    if (minItems is int && value.length < minItems) {
      errors.add('$path must contain at least $minItems items.');
    }
    final maxItems = schema['maxItems'];
    if (maxItems is int && value.length > maxItems) {
      errors.add('$path must contain at most $maxItems items.');
    }
    final items = schema['items'];
    if (items is Map) {
      final itemSchema = Map<String, Object?>.from(items);
      for (var i = 0; i < value.length; i += 1) {
        _validateSchemaNode(value[i], itemSchema, '$path[$i]', errors);
      }
    }
  } else if (value is String) {
    final minLength = schema['minLength'];
    if (minLength is int && value.length < minLength) {
      errors.add('$path must be at least $minLength characters.');
    }
    final maxLength = schema['maxLength'];
    if (maxLength is int && value.length > maxLength) {
      errors.add('$path must be at most $maxLength characters.');
    }
  } else if (value is num) {
    final minimum = schema['minimum'];
    if (minimum is num && value < minimum) {
      errors.add('$path must be >= $minimum.');
    }
    final maximum = schema['maximum'];
    if (maximum is num && value > maximum) {
      errors.add('$path must be <= $maximum.');
    }
  }
}

bool _matchesJsonType(Object? value, String type) => switch (type) {
  'object' => value is Map,
  'array' => value is List,
  'string' => value is String,
  'integer' => value is int,
  'number' => value is num && value.isFinite,
  'boolean' => value is bool,
  'null' => value == null,
  _ => false,
};

/// Normalizes an extension payload into bounded, redacted JSON.
Map<String, Object?> sanitizeCockpitExtensionPayload(
  Map<String, Object?> value, {
  int maxChars = 64 * 1024,
  int maxDepth = 8,
}) {
  final budget = _PayloadBudget(maxChars);
  return Map<String, Object?>.from(
    _sanitizeValue(value, const CockpitNetworkRedactor(), budget, 0, maxDepth)
        as Map<Object?, Object?>,
  );
}

final class _PayloadBudget {
  _PayloadBudget(this.limit) : remaining = limit;

  final int limit;
  int remaining;

  void spend(String text) => spendLength(text.length);

  void spendLength(int length) {
    remaining -= length;
    if (remaining < 0) {
      throw FormatException(
        'Extension payload exceeds the $limit-character budget.',
      );
    }
  }
}

Object? _sanitizeValue(
  Object? value,
  CockpitNetworkRedactor redactor,
  _PayloadBudget budget,
  int depth,
  int maxDepth,
) {
  if (depth > maxDepth) {
    throw FormatException(
      'Extension payload nests deeper than $maxDepth levels.',
    );
  }
  if (value == null) {
    budget.spendLength(4);
    return null;
  }
  if (value is bool) {
    budget.spendLength(value ? 4 : 5);
    return value;
  }
  if (value is num) {
    final text = '$value';
    budget.spend(text);
    return value is double && !value.isFinite ? text : value;
  }
  if (value is DateTime) {
    final text = value.toUtc().toIso8601String();
    budget.spend(text);
    return text;
  }
  if (value is String) {
    final redacted = redactor.text(value);
    budget.spend(redacted);
    return redacted;
  }
  if (value is Map) {
    budget.spendLength(2);
    final result = <String, Object?>{};
    for (final entry in value.entries) {
      final key = redactor.text('${entry.key}');
      budget.spend(key);
      budget.spendLength(2);
      if (redactor.isSensitiveName('${entry.key}')) {
        budget.spend(CockpitNetworkRedactor.masked);
        result[key] = CockpitNetworkRedactor.masked;
        continue;
      }
      result[key] = _sanitizeValue(
        entry.value,
        redactor,
        budget,
        depth + 1,
        maxDepth,
      );
    }
    return result;
  }
  if (value is Iterable) {
    budget.spendLength(2);
    final result = <Object?>[];
    for (final item in value) {
      budget.spendLength(1);
      result.add(_sanitizeValue(item, redactor, budget, depth + 1, maxDepth));
    }
    return result;
  }
  final text = redactor.text('$value');
  budget.spend(text);
  return text;
}

final class _RegisteredExtension {
  _RegisteredExtension({required this.extension, required this.generation});

  final CockpitAppExtension extension;
  final int generation;
  bool attached = false;
  bool detached = false;
}

final class _NoopCockpitEventSink implements CockpitEventSink {
  const _NoopCockpitEventSink();

  @override
  void emit(
    String name, [
    Map<String, Object?> payload = const <String, Object?>{},
  ]) {}
}

final class _LegacyHooksExtension extends CockpitAppExtension {
  _LegacyHooksExtension({
    required this.id,
    Map<String, Object?> Function(BuildContext context)? appStateProvider,
    Map<String, CockpitLegacyAppAction>? appActions,
  }) : stateContributors = appStateProvider == null
           ? const <CockpitStateContributor>[]
           : <CockpitStateContributor>[
               _LegacyAppStateContributor(appStateProvider),
             ],
       controlActions = appActions == null || appActions.isEmpty
           ? const <CockpitControlAction>[]
           : <CockpitControlAction>[
               for (final entry in appActions.entries)
                 _LegacyControlAction(entry.key, entry.value),
             ];

  @override
  final String id;

  @override
  final List<CockpitStateContributor> stateContributors;

  @override
  final List<CockpitControlAction> controlActions;
}

final class _LegacyAppStateContributor extends CockpitStateContributor {
  const _LegacyAppStateContributor(this._provider);

  final Map<String, Object?> Function(BuildContext context) _provider;

  @override
  String get namespace => 'app';

  @override
  String get description => 'Legacy appStateProvider state.';

  @override
  Map<String, Object?> read(CockpitControlContext context) {
    final buildContext = context.context;
    if (buildContext == null) {
      throw StateError('Legacy appStateProvider requires a BuildContext.');
    }
    return _provider(buildContext);
  }
}

final class _LegacyControlAction extends CockpitControlAction {
  const _LegacyControlAction(this.name, this._handler);

  @override
  final String name;

  final CockpitLegacyAppAction _handler;

  @override
  FutureOr<Map<String, Object?>?> invoke(
    CockpitControlContext context,
    Map<String, Object?> arguments,
  ) {
    final buildContext = context.context;
    if (buildContext == null) {
      throw StateError('Legacy appAction "$name" requires a BuildContext.');
    }
    return _handler(buildContext, arguments);
  }
}
