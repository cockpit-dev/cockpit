import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_cockpit/src/executor/cockpit_execution_cancellation_token.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'register/dispose updates registry views and listeners dynamically',
    () async {
      final events = _RecordingEventSink();
      final registry = CockpitExtensionRegistry(eventSink: events);
      var notifications = 0;
      registry.addListener(() => notifications += 1);

      final ext = _FakeExtension(
        id: 'app.demo',
        stateContributors: <CockpitStateContributor>[
          _FakeStateContributor('cart', () => <String, Object?>{'count': 2}),
        ],
        controlActions: <CockpitControlAction>[
          _FakeAction(
            name: 'cart.clear',
            description: 'Clears the cart.',
            safetyEffects: const <CockpitTestSafetyEffect>{
              CockpitTestSafetyEffect.destructive,
            },
            onInvoke: (_, _) => const <String, Object?>{'cleared': true},
          ),
        ],
        worldTransports: <CockpitWorldTransport>[_FakeTransport('demoDb')],
        widgetAdapters: <CockpitWidgetAdapter>[
          _FakeWidgetAdapter('low', priority: 1),
          _FakeWidgetAdapter('high', priority: 10),
        ],
        idleContributors: <CockpitIdleContributor>[
          _FakeIdleContributor('sync', () => true, () => 'sync.running'),
        ],
        commandInterceptors: <CockpitCommandInterceptor>[
          _FakeInterceptor('trace'),
        ],
      );

      final dispose = registry.register(ext);
      await Future<void>.delayed(Duration.zero);

      expect(notifications, 1);
      expect(ext.attachedCount, 1);
      expect(registry.findStateContributor('cart'), isNotNull);
      expect(registry.findAction('cart.clear'), isNotNull);
      expect(registry.worldTransports.map((t) => t.id), <String>['demoDb']);
      expect(registry.widgetAdapters.map((a) => a.id), <String>['high', 'low']);

      final description = registry.describeExtensions();
      expect(description['worldTransports'], <String>['demoDb']);
      expect(
        (description['actions']! as List<Object?>).single,
        <String, Object?>{
          'name': 'cart.clear',
          'description': 'Clears the cart.',
          'extensionId': 'app.demo',
          'safetyEffects': <String>['destructive'],
        },
      );

      await dispose();
      await dispose(); // Idempotent.

      expect(notifications, 2);
      expect(ext.detachedCount, 1);
      expect(registry.extensions, isEmpty);
      expect(registry.worldTransports, isEmpty);
    },
  );

  test(
    'rejects duplicate ids and supports hot-reload replacement without races',
    () async {
      final registry = CockpitExtensionRegistry();
      final order = <String>[];
      final detachGate = Completer<void>();

      final first = _FakeExtension(
        id: 'app.router',
        worldTransports: <CockpitWorldTransport>[_FakeTransport('custom')],
        onAttachHook: (_) => order.add('attach:1'),
        onDetachHook: () async {
          order.add('detach:1:start');
          await detachGate.future;
          order.add('detach:1:end');
        },
      );
      final oldDispose = registry.register(first);
      await Future<void>.delayed(Duration.zero);

      expect(
        () => registry.register(_FakeExtension(id: 'app.router')),
        throwsStateError,
      );
      expect(
        () => registry.register(
          _FakeExtension(
            id: 'app.conflict',
            worldTransports: <CockpitWorldTransport>[_FakeTransport('custom')],
          ),
        ),
        throwsStateError,
      );

      final second = _FakeExtension(
        id: 'app.router',
        worldTransports: <CockpitWorldTransport>[_FakeTransport('custom')],
        onAttachHook: (_) => order.add('attach:2'),
        onDetachHook: () => order.add('detach:2'),
      );
      final newDispose = registry.register(second, replaceExisting: true);
      await Future<void>.delayed(Duration.zero);
      expect(order, <String>['attach:1', 'detach:1:start']);

      detachGate.complete();
      await Future<void>.delayed(Duration.zero);
      expect(order, <String>[
        'attach:1',
        'detach:1:start',
        'detach:1:end',
        'attach:2',
      ]);

      // Old dispose must not remove the replacement instance.
      await oldDispose();
      expect(registry.extensions.single, same(second));

      await newDispose();
      expect(registry.extensions, isEmpty);
      expect(order.last, 'detach:2');
    },
  );

  test(
    'registerLegacyHooks wraps appStateProvider and appActions cleanly',
    () async {
      final registry = CockpitExtensionRegistry();
      final dispose = registry.registerLegacyHooks(
        appStateProvider: (_) => const <String, Object?>{'env': 'dev'},
        appActions: <String, CockpitLegacyAppAction>{
          'ping': (_, args) => <String, Object?>{'echo': args['msg']},
        },
      );

      expect(registry.findStateContributor('app'), isNotNull);
      expect(registry.findAction('ping'), isNotNull);

      final missingContext = await registry.invokeControlAction(
        'ping',
        arguments: const <String, Object?>{'msg': 'hi'},
      );
      expect(missingContext.ok, isFalse);
      expect(missingContext.error?.code, 'appActionFailed');

      await dispose();
      registry.registerLegacyHooks();
      expect(registry.extensions, isEmpty);
    },
  );

  test(
    'isolates state read faults, enforces timeouts, and redacts payloads',
    () async {
      final registry = CockpitExtensionRegistry(
        defaultTimeout: const Duration(milliseconds: 50),
        maxPayloadChars: 200,
        maxPayloadDepth: 3,
      );
      registry.register(
        _FakeExtension(
          id: 'app.state',
          stateContributors: <CockpitStateContributor>[
            _FakeStateContributor(
              'ok',
              () => <String, Object?>{
                'user': 'alice',
                'token': 'super-secret-value',
              },
            ),
            _FakeStateContributor('boom', () => throw StateError('db offline')),
            _FakeStateContributor('slow', () async {
              await Future<void>.delayed(const Duration(milliseconds: 250));
              return const <String, Object?>{};
            }),
            _FakeStateContributor(
              'deep',
              () => const <String, Object?>{
                'a': <String, Object?>{
                  'b': <String, Object?>{
                    'c': <String, Object?>{'d': 1},
                  },
                },
              },
            ),
          ],
        ),
      );

      final result = await registry.readStateNamespaces(
        namespaces: const <String>['ok', 'boom', 'slow', 'deep', 'missing'],
      );
      expect(result.values.keys, <String>['ok']);
      expect(result.values['ok']?['user'], 'alice');
      expect(result.values['ok']?['token'], CockpitNetworkRedactor.masked);

      final codesByComponent = <String?, String>{
        for (final error in result.errors) error.component: error.code,
      };
      expect(codesByComponent, <String?, String>{
        'boom': 'stateReadFailed',
        'slow': 'stateReadTimeout',
        'deep': 'statePayloadInvalid',
        'missing': 'stateNamespaceNotFound',
      });
      expect(
        result.errors.firstWhere((e) => e.component == 'boom').extensionId,
        'app.state',
      );
    },
  );

  test(
    'validates action inputSchema, cancels cooperatively, and isolates errors',
    () async {
      final registry = CockpitExtensionRegistry(
        defaultTimeout: const Duration(milliseconds: 200),
      );
      registry.register(
        _FakeExtension(
          id: 'app.actions',
          controlActions: <CockpitControlAction>[
            _FakeAction(
              name: 'auth.loginAs',
              inputSchema: const <String, Object?>{
                'type': 'object',
                'required': <String>['role'],
                'additionalProperties': false,
                'properties': <String, Object?>{
                  'role': <String, Object?>{
                    'type': 'string',
                    'enum': <String>['admin', 'member'],
                  },
                  'level': <String, Object?>{
                    'type': 'integer',
                    'minimum': 1,
                    'maximum': 5,
                  },
                },
              },
              safetyEffects: const <CockpitTestSafetyEffect>{
                CockpitTestSafetyEffect.credentialSensitive,
              },
              onInvoke: (_, args) => <String, Object?>{
                'role': args['role'],
                'apiKey': 'secret-123',
              },
            ),
            _FakeAction(
              name: 'job.wait',
              onInvoke: (_, _) async {
                await Future<void>.delayed(const Duration(seconds: 2));
                return null;
              },
            ),
          ],
        ),
      );

      final invalid = await registry.invokeControlAction(
        'auth.loginAs',
        arguments: const <String, Object?>{'role': 'guest', 'extra': true},
      );
      expect(invalid.ok, isFalse);
      expect(invalid.error?.code, 'appActionInvalidArguments');
      expect(invalid.error?.extensionId, 'app.actions');
      expect(invalid.safetyEffects, const <CockpitTestSafetyEffect>{
        CockpitTestSafetyEffect.credentialSensitive,
      });

      final ok = await registry.invokeControlAction(
        'auth.loginAs',
        arguments: const <String, Object?>{'role': 'admin', 'level': 3},
      );
      expect(ok.ok, isTrue);
      expect(ok.result?['role'], 'admin');
      expect(ok.result?['apiKey'], CockpitNetworkRedactor.masked);

      final token = CockpitExecutionCancellationToken();
      final pending = registry.invokeControlAction(
        'job.wait',
        cancellationToken: token,
      );
      token.cancel('user aborted');
      final cancelled = await pending;
      expect(cancelled.ok, isFalse);
      expect(cancelled.error?.code, 'appActionCancelled');

      final notFound = await registry.invokeControlAction('nope');
      expect(notFound.ok, isFalse);
      expect(notFound.error?.code, 'appActionNotFound');
    },
  );

  test(
    'maps FormatException from action.invoke to appActionFailed and invalid payloads to appActionInvalidResult',
    () async {
      final registry = CockpitExtensionRegistry(maxPayloadDepth: 2);
      registry.register(
        _FakeExtension(
          id: 'app.actions',
          controlActions: <CockpitControlAction>[
            _FakeAction(
              name: 'action.badFormat',
              onInvoke: (_, _) => throw const FormatException('bad input'),
            ),
            _FakeAction(
              name: 'action.tooDeep',
              onInvoke: (_, _) => const <String, Object?>{
                'a': <String, Object?>{
                  'b': <String, Object?>{'c': 1},
                },
              },
            ),
          ],
        ),
      );

      final invokeFailure = await registry.invokeControlAction(
        'action.badFormat',
      );
      expect(invokeFailure.ok, isFalse);
      expect(invokeFailure.error?.code, 'appActionFailed');
      expect(invokeFailure.error?.message, contains('bad input'));

      final sanitizeFailure = await registry.invokeControlAction(
        'action.tooDeep',
      );
      expect(sanitizeFailure.ok, isFalse);
      expect(sanitizeFailure.error?.code, 'appActionInvalidResult');
      expect(sanitizeFailure.error?.message, contains('deeper than 2'));
    },
  );

  test(
    'collects busy reasons and isolates interceptor/idle exceptions',
    () async {
      final events = _RecordingEventSink();
      final registry = CockpitExtensionRegistry(
        eventSink: events,
        interceptorTimeout: const Duration(milliseconds: 40),
      );
      final calls = <String>[];
      registry.register(
        _FakeExtension(
          id: 'app.obs',
          idleContributors: <CockpitIdleContributor>[
            _FakeIdleContributor('repo', () => true, () => 'repo.migrating'),
            _FakeIdleContributor('broken', () => throw StateError('boom')),
          ],
          commandInterceptors: <CockpitCommandInterceptor>[
            _FakeInterceptor(
              'throwing',
              onBefore: (_) => throw StateError('before failed'),
            ),
            _FakeInterceptor(
              'slow',
              onAfter: (_, _) async {
                await Future<void>.delayed(const Duration(milliseconds: 200));
              },
            ),
            _FakeInterceptor(
              'healthy',
              onBefore: (_) => calls.add('before'),
              onAfter: (_, _) => calls.add('after'),
            ),
          ],
        ),
      );

      final busy = registry.collectBusyReasons();
      expect(busy.map((b) => b.reason), <String>['repo.migrating']);

      final command = CockpitCommand(
        commandId: 'cmd-1',
        commandType: CockpitCommandType.collectSnapshot,
      );
      await registry.runBeforeCommandInterceptors(command);
      await registry.runAfterCommandInterceptors(
        command,
        CockpitCommandResult(
          success: true,
          commandId: 'cmd-1',
          commandType: CockpitCommandType.collectSnapshot,
          durationMs: 1,
        ),
      );

      expect(calls, <String>['before', 'after']);
      expect(
        events.entries.map((e) => e.payload['code']),
        containsAll(<String>[
          'idleContributorFailed',
          'interceptorFailed',
          'interceptorTimeout',
        ]),
      );
    },
  );

  testWidgets(
    'validates navigation params and mounts CockpitRouteEntry page/dialog/sheet',
    (tester) async {
      final entries = <String, CockpitRouteEntry>{
        '/detail': CockpitRouteEntry(
          path: '/detail',
          description: 'Task detail page',
          inputSchema: const <String, Object?>{
            'type': 'object',
            'required': <String>['id'],
            'properties': <String, Object?>{
              'id': <String, Object?>{'type': 'string'},
            },
          },
          builder: (_, params) => Text('Detail:${params['id']}'),
        ),
        '/dialog': CockpitRouteEntry(
          path: '/dialog',
          presentation: CockpitRoutePresentation.dialog,
          builder: (_, params) => Text('Dialog:${params['title']}'),
        ),
        '/sheet': CockpitRouteEntry(
          path: '/sheet',
          presentation: CockpitRoutePresentation.bottomSheet,
          builder: (_, params) => Text('Sheet:${params['label']}'),
        ),
      };
      final registry = CockpitExtensionRegistry();
      registry.register(
        _FakeExtension(
          id: 'app.nav',
          navigationAdapter: _EntriesNavAdapter(entries),
        ),
      );

      late BuildContext rootContext;
      await tester.pumpWidget(
        WidgetsApp(
          color: const Color(0xFFFFFFFF),
          pageRouteBuilder:
              <T>(RouteSettings settings, WidgetBuilder builder) =>
                  PageRouteBuilder<T>(
                    settings: settings,
                    pageBuilder: (context, _, _) => builder(context),
                  ),
          home: Builder(
            builder: (context) {
              rootContext = context;
              return const Text('Home');
            },
          ),
        ),
      );

      final invalid = await registry.navigate(
        CockpitNavigationRequest(path: '/detail'),
        context: rootContext,
      );
      expect(invalid.navigated, isFalse);
      expect(invalid.errorCode, 'navigationInvalidParams');

      final pushed = await registry.navigate(
        CockpitNavigationRequest(
          path: '/detail',
          params: const <String, Object?>{'id': '42'},
          mode: CockpitNavigationMode.push,
        ),
        context: rootContext,
      );
      expect(pushed.navigated, isTrue);
      await tester.pumpAndSettle();
      expect(find.text('Detail:42'), findsOneWidget);

      final dialog = await registry.navigate(
        CockpitNavigationRequest(
          path: '/dialog',
          params: const <String, Object?>{'title': 'Confirm'},
        ),
        context: rootContext,
      );
      expect(dialog.navigated, isTrue);
      await tester.pumpAndSettle();
      expect(find.text('Dialog:Confirm'), findsOneWidget);

      final sheet = await registry.navigate(
        CockpitNavigationRequest(
          path: '/sheet',
          params: const <String, Object?>{'label': 'Filters'},
        ),
        context: rootContext,
      );
      expect(sheet.navigated, isTrue);
      await tester.pumpAndSettle();
      expect(find.text('Sheet:Filters'), findsOneWidget);

      final routes = registry.describeExtensions()['routes']! as List<Object?>;
      expect(routes.length, 3);
    },
  );

  test('rejects reserved built-in world transport IDs atomically', () {
    for (final reserved in const <String>[
      'http',
      'ws',
      'channel',
      'environment',
      'fixtures',
    ]) {
      final registry = CockpitExtensionRegistry();
      expect(
        () => registry.register(
          _FakeExtension(
            id: 'app.bad-$reserved',
            worldTransports: <CockpitWorldTransport>[
              _NoopWorldTransport(reserved),
            ],
          ),
        ),
        throwsA(isA<StateError>()),
      );
      expect(registry.extensions, isEmpty);
      expect(registry.worldTransports, isEmpty);
    }
  });

  test(
    'validates parameterized route schemas and prefers exact matches',
    () async {
      final registry = CockpitExtensionRegistry();
      registry.register(
        _FakeExtension(
          id: 'app.param-nav',
          navigationAdapter: _DescriptorNavAdapter(<CockpitRouteDescriptor>[
            CockpitRouteDescriptor(
              path: '/tasks/:id',
              inputSchema: const <String, Object?>{
                'type': 'object',
                'required': <String>['tab'],
                'properties': <String, Object?>{
                  'tab': <String, Object?>{'type': 'string'},
                },
              },
            ),
            CockpitRouteDescriptor(
              path: '/tasks/special',
              inputSchema: const <String, Object?>{
                'type': 'object',
                'required': <String>['specialFlag'],
                'properties': <String, Object?>{
                  'specialFlag': <String, Object?>{'type': 'boolean'},
                },
              },
            ),
          ]),
        ),
      );

      final invalidParam = await registry.navigate(
        CockpitNavigationRequest(path: '/tasks/42'),
      );
      expect(invalidParam.navigated, isFalse);
      expect(invalidParam.errorCode, 'navigationInvalidParams');

      final validParam = await registry.navigate(
        CockpitNavigationRequest(
          path: '/tasks/42',
          params: const <String, Object?>{'tab': 'history'},
        ),
      );
      expect(validParam.navigated, isTrue);

      final exactRejected = await registry.navigate(
        CockpitNavigationRequest(
          path: '/tasks/special',
          params: const <String, Object?>{'tab': 'history'},
        ),
      );
      expect(exactRejected.navigated, isFalse);
      expect(exactRejected.errorCode, 'navigationInvalidParams');

      final exactAllowed = await registry.navigate(
        CockpitNavigationRequest(
          path: '/tasks/special',
          params: const <String, Object?>{'specialFlag': true},
        ),
      );
      expect(exactAllowed.navigated, isTrue);
    },
  );
}

final class _NoopWorldTransport implements CockpitWorldTransport {
  const _NoopWorldTransport(this.id);

  @override
  final String id;

  @override
  Future<void> apply(
    CockpitWorld? world,
    CockpitWorldAssetStore assets,
  ) async {}

  @override
  Future<void> dispose() async {}

  @override
  List<CockpitWorldRuleState> get ruleStates => const <CockpitWorldRuleState>[];

  @override
  int get unmatchedCount => 0;
}

final class _DescriptorNavAdapter extends CockpitNavigationAdapter {
  const _DescriptorNavAdapter(this._routes);

  final List<CockpitRouteDescriptor> _routes;

  @override
  List<CockpitRouteDescriptor> describeRoutes() => _routes;

  @override
  Future<CockpitNavigationResult> navigate(
    CockpitNavigationRequest request,
    CockpitControlContext context,
  ) async => CockpitNavigationResult.ok(path: request.path, mode: request.mode);
}

final class _RecordingEventSink implements CockpitEventSink {
  final List<({String name, Map<String, Object?> payload})> entries =
      <({String name, Map<String, Object?> payload})>[];

  @override
  void emit(
    String name, [
    Map<String, Object?> payload = const <String, Object?>{},
  ]) {
    entries.add((name: name, payload: payload));
  }
}

final class _FakeExtension extends CockpitAppExtension {
  _FakeExtension({
    required this.id,
    this.stateContributors = const <CockpitStateContributor>[],
    this.controlActions = const <CockpitControlAction>[],
    this.worldTransports = const <CockpitWorldTransport>[],
    this.widgetAdapters = const <CockpitWidgetAdapter>[],
    this.navigationAdapter,
    this.idleContributors = const <CockpitIdleContributor>[],
    this.commandInterceptors = const <CockpitCommandInterceptor>[],
    this.onAttachHook,
    this.onDetachHook,
  });

  @override
  final String id;
  @override
  final List<CockpitStateContributor> stateContributors;
  @override
  final List<CockpitControlAction> controlActions;
  @override
  final List<CockpitWorldTransport> worldTransports;
  @override
  final List<CockpitWidgetAdapter> widgetAdapters;
  @override
  final CockpitNavigationAdapter? navigationAdapter;
  @override
  final List<CockpitIdleContributor> idleContributors;
  @override
  final List<CockpitCommandInterceptor> commandInterceptors;
  final FutureOr<void> Function(CockpitExtensionContext context)? onAttachHook;
  final FutureOr<void> Function()? onDetachHook;
  int attachedCount = 0;
  int detachedCount = 0;

  @override
  FutureOr<void> onAttach(CockpitExtensionContext context) {
    attachedCount += 1;
    return onAttachHook?.call(context);
  }

  @override
  FutureOr<void> onDetach() {
    detachedCount += 1;
    return onDetachHook?.call();
  }
}

final class _FakeStateContributor extends CockpitStateContributor {
  const _FakeStateContributor(this.namespace, this._reader);

  @override
  final String namespace;
  final FutureOr<Map<String, Object?>> Function() _reader;

  @override
  FutureOr<Map<String, Object?>> read(CockpitControlContext context) =>
      _reader();
}

final class _FakeAction extends CockpitControlAction {
  const _FakeAction({
    required this.name,
    required this.onInvoke,
    this.description = '',
    this.inputSchema = const <String, Object?>{},
    this.safetyEffects = const <CockpitTestSafetyEffect>{},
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

final class _FakeTransport implements CockpitWorldTransport {
  _FakeTransport(this.id);

  @override
  final String id;

  @override
  Future<void> apply(
    CockpitWorld? world,
    CockpitWorldAssetStore assets,
  ) async {}

  @override
  List<CockpitWorldRuleState> get ruleStates => const <CockpitWorldRuleState>[];

  @override
  int get unmatchedCount => 0;

  @override
  Future<void> dispose() async {}
}

final class _FakeWidgetAdapter extends CockpitWidgetAdapter {
  const _FakeWidgetAdapter(this.id, {this.priority = 0});

  @override
  final String id;
  @override
  final int priority;

  @override
  bool matches(Element element) => false;

  @override
  CockpitWidgetInspection? inspect(
    Element element,
    CockpitWidgetAdapterContext context,
  ) => null;
}

final class _FakeIdleContributor extends CockpitIdleContributor {
  const _FakeIdleContributor(this.id, this._busy, [this._reason]);

  @override
  final String id;
  final bool Function() _busy;
  final String? Function()? _reason;

  @override
  bool get isBusy => _busy();

  @override
  String? get busyReason => _reason?.call();
}

final class _FakeInterceptor extends CockpitCommandInterceptor {
  const _FakeInterceptor(this.id, {this.onBefore, this.onAfter});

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

final class _EntriesNavAdapter extends CockpitNavigationAdapter {
  const _EntriesNavAdapter(this._entries);

  final Map<String, CockpitRouteEntry> _entries;

  @override
  List<CockpitRouteDescriptor> describeRoutes() =>
      _entries.values.map((entry) => entry.toDescriptor()).toList();

  @override
  Future<CockpitNavigationResult> navigate(
    CockpitNavigationRequest request,
    CockpitControlContext context,
  ) async {
    final entry = _entries[request.path];
    if (entry == null) {
      return CockpitNavigationResult.error(
        code: 'routeNotFound',
        message: 'Unknown route "${request.path}".',
        path: request.path,
      );
    }
    return entry.mount(context.context!, request);
  }
}
