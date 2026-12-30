import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_cockpit/src/executor/cockpit_execution_cancellation_token.dart';
import 'package:flutter_cockpit/src/remote/cockpit_remote_session_endpoint_handler.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(() {
    FlutterCockpit.dispose();
  });

  testWidgets('back command pops deepest nested Navigator before root', (
    tester,
  ) async {
    final rootNavKey = GlobalKey<NavigatorState>();
    final nestedNavKey = GlobalKey<NavigatorState>();
    final rootKey = GlobalKey<FlutterCockpitRootState>();
    FlutterCockpit.initialize(const FlutterCockpitConfiguration());

    await tester.pumpWidget(
      FlutterCockpitRoot(
        key: rootKey,
        child: MaterialApp(
          navigatorKey: rootNavKey,
          navigatorObservers: <NavigatorObserver>[
            FlutterCockpit.navigatorObserver,
          ],
          home: Scaffold(
            body: Navigator(
              onGenerateRoute: (_) => MaterialPageRoute<void>(
                settings: const RouteSettings(name: '/nested-home'),
                builder: (_) => const Text('nested-home'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    unawaited(
      rootNavKey.currentState!.push(
        MaterialPageRoute<void>(
          settings: const RouteSettings(name: '/root-overlay'),
          builder: (_) => Navigator(
            key: nestedNavKey,
            onGenerateRoute: (_) => MaterialPageRoute<void>(
              settings: const RouteSettings(name: '/nested-root'),
              builder: (_) => const Text('nested-root'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    unawaited(
      nestedNavKey.currentState!.push(
        MaterialPageRoute<void>(
          settings: const RouteSettings(name: '/nested-detail'),
          builder: (_) => const Text('nested-detail'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('nested-detail'), findsOneWidget);

    final executor = rootKey.currentState!.createCommandExecutor();
    final firstBack = await executor.execute(
      CockpitCommand(commandId: 'back-1', commandType: CockpitCommandType.back),
    );
    await tester.pumpAndSettle();
    expect(firstBack.success, isTrue);
    expect(find.text('nested-root'), findsOneWidget);
    expect(find.text('nested-detail'), findsNothing);

    final secondBack = await executor.execute(
      CockpitCommand(commandId: 'back-2', commandType: CockpitCommandType.back),
    );
    await tester.pumpAndSettle();
    expect(secondBack.success, isTrue);
    expect(find.text('nested-home'), findsOneWidget);
  });

  testWidgets('waitForRemoteSession surfaces startup errors from initState', (
    tester,
  ) async {
    final blocker = (await tester.runAsync(
      () => HttpServer.bind('127.0.0.1', 0),
    ))!;
    try {
      final rootKey = GlobalKey<FlutterCockpitRootState>();
      FlutterCockpit.initialize(
        FlutterCockpitConfiguration(
          remoteSession: CockpitRemoteSessionConfiguration(
            enabled: true,
            autoStart: true,
            host: '127.0.0.1',
            port: blocker.port,
          ),
        ),
      );

      final capturedErrors = <FlutterErrorDetails>[];
      final previousOnError = FlutterError.onError;
      FlutterError.onError = capturedErrors.add;
      addTearDown(() => FlutterError.onError = previousOnError);

      await tester.runAsync(() async {
        await tester.pumpWidget(
          FlutterCockpitRoot(
            key: rootKey,
            child: const MaterialApp(home: SizedBox.shrink()),
          ),
        );
        await expectLater(
          rootKey.currentState!.waitForRemoteSession().timeout(
            const Duration(seconds: 5),
          ),
          throwsA(isA<SocketException>()),
        );
      });
    } finally {
      await tester.runAsync(() => blocker.close(force: true));
    }
  });

  testWidgets(
    'remote health reuses cached executor and rebuilds after updateConfiguration',
    (tester) async {
      final rootKey = GlobalKey<FlutterCockpitRootState>();
      FlutterCockpit.initialize(
        const FlutterCockpitConfiguration(
          remoteSession: CockpitRemoteSessionConfiguration(
            enabled: true,
            autoStart: false,
            host: '127.0.0.1',
            port: 0,
          ),
        ),
      );

      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: const MaterialApp(home: SizedBox.shrink()),
        ),
      );

      final uri = await tester.runAsync(
        () => rootKey.currentState!.waitForRemoteSession().timeout(
          const Duration(seconds: 5),
        ),
      );
      expect(uri, isNotNull);

      Future<int> getHealthStatus() async {
        final socket = await Socket.connect(uri!.host, uri.port);
        try {
          socket.write(
            'GET ${uri.path}/health HTTP/1.1\r\n'
            'Host: ${uri.host}:${uri.port}\r\n'
            'Connection: close\r\n\r\n',
          );
          await socket.flush();
          final bytes = <int>[];
          await for (final chunk in socket) {
            bytes.addAll(chunk);
          }
          final firstLine = String.fromCharCodes(bytes).split('\r\n').first;
          return int.parse(firstLine.split(' ')[1]);
        } finally {
          socket.destroy();
        }
      }

      expect(await tester.runAsync(getHealthStatus), HttpStatus.ok);
      final allocationsAfterFirst =
          rootKey.currentState!.remoteExecutorAllocationCount;
      expect(allocationsAfterFirst, 1);

      expect(await tester.runAsync(getHealthStatus), HttpStatus.ok);
      expect(
        rootKey.currentState!.remoteExecutorAllocationCount,
        allocationsAfterFirst,
      );

      final initialVersion = FlutterCockpit.binding.configurationVersion;
      FlutterCockpit.binding.updateConfiguration(
        FlutterCockpit.binding.configuration.copyWith(
          gestureDelay: ([_]) async {},
        ),
      );
      expect(FlutterCockpit.binding.configurationVersion, initialVersion + 1);

      expect(await tester.runAsync(getHealthStatus), HttpStatus.ok);
      expect(
        rootKey.currentState!.remoteExecutorAllocationCount,
        allocationsAfterFirst + 1,
      );
    },
  );

  testWidgets(
    'endpoint timeout cancels an in-flight surface gesture cooperatively',
    (tester) async {
      final downEvents = <PointerDownEvent>[];
      final cancelEvents = <PointerCancelEvent>[];
      void record(PointerEvent event) {
        if (event is PointerDownEvent) downEvents.add(event);
        if (event is PointerCancelEvent) cancelEvents.add(event);
      }

      final surfaceKey = GlobalKey<CockpitSurfaceState>();
      await tester.pumpWidget(
        MaterialApp(
          home: CockpitSurface(
            key: surfaceKey,
            routeName: '/timeout',
            child: Scaffold(
              body: Center(
                child: GestureDetector(
                  key: const ValueKey<String>('drag-surface'),
                  behavior: HitTestBehavior.opaque,
                  onPanStart: (_) {},
                  onPanUpdate: (_) {},
                  child: const SizedBox(width: 240, height: 240),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      GestureBinding.instance.pointerRouter.addGlobalRoute(record);
      addTearDown(
        () => GestureBinding.instance.pointerRouter.removeGlobalRoute(record),
      );

      final surfaceState = surfaceKey.currentState!;
      final gestureStarted = Completer<void>();
      CockpitExecutionCancellationToken? activeToken;
      late final InAppCockpitCommandExecutor executor;
      executor = InAppCockpitCommandExecutor(
        registry: surfaceState.registry,
        snapshotProvider: ({options = const CockpitSnapshotOptions.live()}) =>
            surfaceState.snapshot(options: options),
        waitTickHandler: (_) async {},
        gestureHandler: (action) {
          if (!gestureStarted.isCompleted) {
            gestureStarted.complete();
          }
          final token = executor.activeCancellationToken;
          return surfaceState.performGesture(
            action,
            delay: ([duration]) =>
                (token ?? CockpitExecutionCancellationToken()).delay(
                  duration ?? Duration.zero,
                ),
            cancellationToken: token,
          );
        },
      );

      Future<CockpitCommandExecution>? executorFuture;
      final handler = CockpitRemoteSessionEndpointHandler(
        configuration: const CockpitRemoteSessionConfiguration(
          enabled: true,
          autoStart: false,
          host: '127.0.0.1',
          port: 0,
          routePrefix: '/cockpit',
        ),
        statusProvider: () async => CockpitRemoteSessionStatus(
          sessionId: 'timeout-session',
          platform: 'macos',
          transportType: 'remoteHttp',
          currentRouteName: '/timeout',
          capabilities: CockpitCapabilities(
            platform: 'macos',
            transportType: 'remoteHttp',
            supportsInAppControl: true,
            supportsFlutterViewCapture: true,
            supportsNativeScreenCapture: false,
            supportsHostAutomation: false,
          ),
          recordingCapabilities: CockpitRecordingCapabilities(
            supportsNativeRecording: false,
            preferredAcceptanceRecordingKind: CockpitRecordingKind.nativeScreen,
          ),
          snapshot: CockpitSnapshot(routeName: '/timeout'),
        ),
        snapshotProvider: ({required options}) =>
            surfaceState.snapshot(options: options),
        commandExecutor: (command) {
          final token = CockpitExecutionCancellationToken();
          activeToken = token;
          // Omit timeoutMs on the inner executor so the endpoint budget is
          // the timer that triggers cooperative cancellation.
          final unbounded = CockpitCommand(
            commandId: command.commandId,
            commandType: command.commandType,
            locator: command.locator,
            parameters: command.parameters,
          );
          executorFuture = executor.executeWithArtifacts(
            unbounded,
            cancellationToken: token,
          );
          return executorFuture!;
        },
        startRecording: (_) async =>
            throw UnsupportedError('Recording is unused in this test.'),
        stopRecording: () async =>
            throw UnsupportedError('Recording is unused in this test.'),
        onCommandTimeout: (reason) => activeToken?.cancel(reason),
      );
      addTearDown(handler.close);

      await tester.runAsync(() async {
        final response = await handler.handle(
          CockpitRemoteSessionEndpointRequest(
            method: 'POST',
            uri: Uri.parse('http://127.0.0.1/cockpit/commands/execute'),
            jsonBody: CockpitCommand(
              commandId: 'drag-timeout',
              commandType: CockpitCommandType.drag,
              locator: const CockpitLocator(key: 'drag-surface'),
              timeoutMs: 40,
              parameters: const <String, Object?>{
                'dx': 120,
                'dy': 0,
                'durationMs': 60000,
              },
            ).toJson(),
          ),
        );

        expect(response.statusCode, HttpStatus.ok);
        final result = response.jsonBody!['result'] as Map<String, Object?>;
        expect(result['success'], isFalse, reason: '$result');
        expect(gestureStarted.isCompleted, isTrue);
        final error = result['error'] as Map<String, Object?>;
        expect(error['code'], 'timeout');
        expect(
          (error['details'] as Map<String, Object?>)['remoteEndpoint'],
          isTrue,
        );

        final drained = await executorFuture!.timeout(
          const Duration(seconds: 1),
        );
        expect(drained.result.success, isFalse);
        expect(drained.result.error?.code, 'cancelled');
      });

      expect(downEvents, hasLength(1));
      expect(cancelEvents, hasLength(1));
      expect(cancelEvents.single.pointer, downEvents.single.pointer);
      expect(cancelEvents.single.device, downEvents.single.device);
    },
  );
}
