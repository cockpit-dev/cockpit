import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show PlatformViewLayer;
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(FlutterCockpit.dispose);

  testWidgets(
    'FlutterCockpitRoot starts a fresh diagnostic generation on reload',
    (tester) async {
      final runtimeObserver = CockpitFlutterRuntimeObserver(
        routeNameProvider: () => '/',
        captureDebugPrint: false,
        capturePrint: false,
      );
      FlutterCockpit.initialize(
        FlutterCockpitConfiguration(runtimeObserver: runtimeObserver),
      );
      final rootKey = GlobalKey<FlutterCockpitRootState>();

      await tester.pumpWidget(
        FlutterCockpitRoot(key: rootKey, child: const SizedBox()),
      );
      runtimeObserver.recordUnhandledError(
        StateError('previous generation'),
        StackTrace.empty,
      );
      FlutterCockpit.recordStep(
        actionType: 'previous-generation-step',
        actionArgs: const <String, Object?>{},
      );

      expect(runtimeObserver.snapshot(maxEntries: 8).errorCount, 1);
      expect(FlutterCockpit.drainRecordedSteps(clear: false), isNotEmpty);

      rootKey.currentState!.reassemble();

      expect(runtimeObserver.snapshot(maxEntries: 8).errorCount, 0);
      expect(FlutterCockpit.drainRecordedSteps(clear: false), isEmpty);

      runtimeObserver.recordUnhandledError(
        StateError('current generation'),
        StackTrace.empty,
      );
      expect(runtimeObserver.snapshot(maxEntries: 8).errorCount, 1);
    },
  );

  testWidgets(
    'FlutterCockpitRoot tracks route changes from the navigator observer',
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
            routes: <String, WidgetBuilder>{
              '/': (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () =>
                        Navigator.of(context).pushNamed('/details'),
                    child: const Text('Open details'),
                  ),
                ),
              ),
              '/details': (_) =>
                  const Scaffold(body: Center(child: Text('Details'))),
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(rootKey.currentState!.snapshot().routeName, '/');

      await tester.tap(find.text('Open details'));
      await tester.pumpAndSettle();

      expect(rootKey.currentState!.snapshot().routeName, '/details');
    },
  );

  testWidgets(
    'FlutterCockpitRoot re-exposes previous route targets after a pushed route pops',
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
            routes: <String, WidgetBuilder>{
              '/': (context) => Scaffold(
                body: Column(
                  children: <Widget>[
                    ElevatedButton(
                      key: const ValueKey<String>('home-compose-button'),
                      onPressed: () {},
                      child: const Text('Compose'),
                    ),
                    ElevatedButton(
                      onPressed: () =>
                          Navigator.of(context).pushNamed('/details'),
                      child: const Text('Open details'),
                    ),
                  ],
                ),
              ),
              '/details': (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    key: const ValueKey<String>('details-save-button'),
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Save'),
                  ),
                ),
              ),
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        rootKey.currentState!.snapshot().visibleTargets.any(
          (target) => target.keyValue == 'home-compose-button',
        ),
        isTrue,
      );

      await tester.tap(find.text('Open details'));
      await tester.pumpAndSettle();

      final detailsSnapshot = rootKey.currentState!.snapshot();
      expect(detailsSnapshot.routeName, '/details');
      expect(
        detailsSnapshot.visibleTargets.any(
          (target) => target.keyValue == 'details-save-button',
        ),
        isTrue,
      );
      expect(
        detailsSnapshot.visibleTargets.any(
          (target) => target.keyValue == 'home-compose-button',
        ),
        isFalse,
      );

      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      final homeSnapshot = rootKey.currentState!.snapshot();
      expect(homeSnapshot.routeName, '/');
      expect(
        homeSnapshot.visibleTargets.any(
          (target) => target.keyValue == 'home-compose-button',
        ),
        isTrue,
      );
      expect(
        homeSnapshot.visibleTargets.any(
          (target) => target.keyValue == 'details-save-button',
        ),
        isFalse,
      );
    },
  );

  testWidgets(
    'FlutterCockpitRoot refreshes target route ownership after pushed routes mount',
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
            initialRoute: '/inbox',
            routes: <String, WidgetBuilder>{
              '/inbox': (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () => Navigator.of(context).pushNamed('/details'),
                  child: const Text('Open details'),
                ),
              ),
              '/details': (context) => const Scaffold(
                body: CockpitTargetNode(
                  registrationId: 'details-title',
                  text: 'Details title',
                  child: Text('Details title'),
                ),
              ),
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Open details'));
      await tester.pumpAndSettle();

      final routeSnapshot = rootKey.currentState!.snapshot();
      expect(routeSnapshot.routeName, '/details');
      expect(
        routeSnapshot.visibleTargets.any(
          (target) => target.text == 'Details title',
        ),
        isTrue,
      );
    },
  );

  testWidgets(
    'FlutterCockpitRoot keeps the covered page route when an unnamed overlay mounts',
    (tester) async {
      FlutterCockpit.initialize(
        const FlutterCockpitConfiguration(initialRouteName: '/inbox'),
      );

      final rootKey = GlobalKey<FlutterCockpitRootState>();

      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: MaterialApp(
            navigatorObservers: [FlutterCockpit.navigatorObserver],
            initialRoute: '/inbox',
            routes: <String, WidgetBuilder>{
              '/inbox': (context) => Scaffold(
                body: Center(
                  child: FilledButton(
                    onPressed: () =>
                        Navigator.of(context).pushNamed('/details'),
                    child: const Text('Open details'),
                  ),
                ),
              ),
              '/details': (context) => Scaffold(
                body: Center(
                  child: FilledButton(
                    onPressed: () => showDialog<void>(
                      context: context,
                      builder: (context) => AlertDialog(
                        title: const Text('Confirm'),
                        actions: <Widget>[
                          TextButton(
                            onPressed: () => Navigator.of(context).pop(),
                            child: const Text('Cancel'),
                          ),
                        ],
                      ),
                    ),
                    child: const Text('Show dialog'),
                  ),
                ),
              ),
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Open details'));
      await tester.pumpAndSettle();

      expect(rootKey.currentState!.snapshot().routeName, '/details');

      await tester.tap(find.text('Show dialog'));
      await tester.pumpAndSettle();

      final dialogSnapshot = rootKey.currentState!.snapshot();
      expect(
        dialogSnapshot.routeName,
        '/details',
        reason:
            'An unnamed dialog route must not reset the reported route to the '
            'launch route; the covered page stays the addressable route.',
      );

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(rootKey.currentState!.snapshot().routeName, '/details');
    },
  );

  testWidgets(
    'FlutterCockpitRoot does not publish a pushed route before its visible targets are ready',
    (tester) async {
      FlutterCockpit.initialize(
        const FlutterCockpitConfiguration(initialRouteName: '/inbox'),
      );

      final rootKey = GlobalKey<FlutterCockpitRootState>();

      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: MaterialApp(
            navigatorObservers: [FlutterCockpit.navigatorObserver],
            initialRoute: '/inbox',
            routes: <String, WidgetBuilder>{
              '/inbox': (context) => Scaffold(
                body: Center(
                  child: FilledButton(
                    key: const ValueKey<String>('inbox-new-task-button'),
                    onPressed: () => Navigator.of(context).pushNamed('/editor'),
                    child: const Text('New task'),
                  ),
                ),
              ),
              '/editor': (context) => const Scaffold(
                body: Center(
                  child: TextField(
                    decoration: InputDecoration(labelText: 'Task title'),
                  ),
                ),
              ),
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('New task'));

      final transitionSnapshot = rootKey.currentState!.snapshot();
      final transitionRoute = transitionSnapshot.routeName;
      final transitionRouteReadyCount =
          FlutterCockpit.binding.registry.routeReadyVisibleTargets.length;
      expect(
        transitionRoute == '/editor' && transitionRouteReadyCount == 0,
        isFalse,
        reason:
            'Route names must not advance before the discoverable tree exposes current-route targets.',
      );

      await tester.pumpAndSettle();

      final snapshot = rootKey.currentState!.snapshot();
      expect(snapshot.routeName, '/editor');
      expect(
        FlutterCockpit.binding.registry.routeReadyVisibleTargets.any(
          (target) => target.routeName == '/editor',
        ),
        isTrue,
      );
    },
  );

  testWidgets(
    'FlutterCockpitRoot discovers Material text fields on the current pushed route',
    (tester) async {
      FlutterCockpit.initialize(
        const FlutterCockpitConfiguration(initialRouteName: '/inbox'),
      );

      final rootKey = GlobalKey<FlutterCockpitRootState>();

      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: MaterialApp(
            navigatorObservers: [FlutterCockpit.navigatorObserver],
            initialRoute: '/inbox',
            routes: <String, WidgetBuilder>{
              '/inbox': (context) => Scaffold(
                body: Center(
                  child: FilledButton(
                    onPressed: () => Navigator.of(context).pushNamed('/editor'),
                    child: const Text('New task'),
                  ),
                ),
              ),
              '/editor': (context) => const Scaffold(
                body: Padding(
                  padding: EdgeInsets.all(24),
                  child: TextField(
                    decoration: InputDecoration(labelText: 'Task title'),
                  ),
                ),
              ),
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('New task'));
      await tester.pumpAndSettle();

      final snapshot = rootKey.currentState!.snapshot();
      expect(snapshot.routeName, '/editor');
      expect(
        snapshot.visibleTargets.any(
          (target) =>
              target.routeName == '/editor' &&
              target.text == 'Task title' &&
              target.supportedCommands.contains(CockpitCommandType.enterText),
        ),
        isTrue,
      );
    },
  );

  testWidgets(
    'CockpitSurface refreshes stable child target ownership after routeName changes',
    (tester) async {
      final surfaceKey = GlobalKey<CockpitSurfaceState>();
      final routeName = ValueNotifier<String>('/inbox');
      addTearDown(routeName.dispose);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ValueListenableBuilder<String>(
            valueListenable: routeName,
            child: CockpitTargetNode(
              registrationId: 'stable-title-target',
              keyValue: 'stable-title',
              text: 'Task title',
              child: ElevatedButton(
                key: const ValueKey<String>('stable-child-action'),
                onPressed: () {},
                child: const Text('Task title'),
              ),
            ),
            builder: (context, route, child) {
              return CockpitSurface(
                key: surfaceKey,
                routeName: route,
                child: child!,
              );
            },
          ),
        ),
      );
      await tester.pump();

      expect(surfaceKey.currentState!.snapshot().routeName, '/inbox');
      final initialTarget = surfaceKey.currentState!
          .snapshot()
          .visibleTargets
          .firstWhere(
            (target) => target.registrationId == 'stable-title-target',
          );
      expect(initialTarget.routeName, '/inbox');

      routeName.value = '/editor';
      await tester.pump();

      final snapshot = surfaceKey.currentState!.snapshot();
      expect(snapshot.routeName, '/editor');
      final explicitTarget = snapshot.visibleTargets.firstWhere(
        (target) => target.registrationId == 'stable-title-target',
      );
      expect(explicitTarget.keyValue, 'stable-title');
      expect(explicitTarget.text, 'Task title');
      expect(explicitTarget.routeName, '/editor');
      expect(
        snapshot.visibleTargets.any(
          (target) =>
              target.keyValue == 'stable-child-action' &&
              target.supportedCommands.contains(CockpitCommandType.tap),
        ),
        isTrue,
      );
    },
  );

  testWidgets(
    'FlutterCockpitRoot captures a full-app Flutter screenshot without per-page CockpitSurface',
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
            home: const Scaffold(body: Center(child: Text('Cockpit Root'))),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final capture = await tester.runAsync(() {
        return rootKey.currentState!.captureScreenshot(
          const CockpitScreenshotRequest(
            reason: CockpitScreenshotReason.acceptance,
            name: 'root-home',
            includeSnapshot: true,
            attachToStep: true,
          ),
        );
      });

      expect(capture, isNotNull);
      expect(capture!.screenshot.bytes.length, greaterThan(8));
      expect(capture.resolvedCaptureKind, CockpitCaptureKind.flutterView);
      expect(capture.screenshot.degradationReason, isNull);
      expect(capture.screenshot.snapshot?.degradationReason, isNull);
      expect(capture.screenshot.snapshot?.routeName, '/');
      expect(
        capture.screenshot.snapshot?.diagnosticLevel,
        CockpitSnapshotProfile.investigate,
      );
      expect(
        capture.screenshot.snapshot?.summary?.accessibilitySummaryIncluded,
        isTrue,
      );
    },
  );

  testWidgets(
    'FlutterCockpitRoot waits for network idle before acceptance capture',
    (tester) async {
      final observer = _TrackingNetworkObserver();
      FlutterCockpit.initialize(
        FlutterCockpitConfiguration(
          initialRouteName: '/',
          networkObserver: observer,
        ),
      );

      final rootKey = GlobalKey<FlutterCockpitRootState>();

      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: MaterialApp(
            navigatorObservers: [FlutterCockpit.navigatorObserver],
            home: const Scaffold(body: Center(child: Text('Cockpit Root'))),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final capture = await tester.runAsync(() {
        return rootKey.currentState!.captureScreenshot(
          const CockpitScreenshotRequest(
            reason: CockpitScreenshotReason.acceptance,
            name: 'root-home-idle',
            includeSnapshot: true,
            attachToStep: true,
          ),
        );
      });

      expect(capture, isNotNull);
      expect(observer.waitCount, 1);
      expect(observer.lastQuietWindow, const Duration(milliseconds: 96));
      expect(observer.lastTimeout, isNotNull);
      expect(
        observer.lastTimeout!.inMilliseconds,
        inInclusiveRange(1560, 1600),
      );
    },
  );

  testWidgets(
    'FlutterCockpitRoot keeps acceptance capture usable when idle waiting throws',
    (tester) async {
      final observer = _TrackingNetworkObserver(throwOnWait: true);
      FlutterCockpit.initialize(
        FlutterCockpitConfiguration(
          initialRouteName: '/',
          networkObserver: observer,
        ),
      );

      final rootKey = GlobalKey<FlutterCockpitRootState>();
      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: MaterialApp(
            navigatorObservers: [FlutterCockpit.navigatorObserver],
            home: const Scaffold(body: Center(child: Text('Cockpit Root'))),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final capture = await tester.runAsync(() {
        return rootKey.currentState!.captureScreenshot(
          const CockpitScreenshotRequest(
            reason: CockpitScreenshotReason.acceptance,
            name: 'root-home-idle-failure',
            profile: CockpitCaptureProfile.flutterPreferred,
          ),
        );
      });

      expect(observer.waitCount, 1);
      expect(capture?.resolvedCaptureKind, CockpitCaptureKind.flutterView);
      expect(capture?.screenshot.bytes.length, greaterThan(8));
    },
  );

  testWidgets(
    'FlutterCockpitRoot skips native capture when the platform reports it as unavailable',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final channel = const MethodChannel(
        'dev.cockpit.flutter_cockpit/capture',
      );

      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'queryNativeCaptureAvailability') {
          return false;
        }
        fail('native capture should not be invoked when unavailable');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      FlutterCockpit.initialize(
        FlutterCockpitConfiguration(
          initialRouteName: '/',
          nativeCapture: CockpitNativeCapture(channel: channel),
        ),
      );

      final rootKey = GlobalKey<FlutterCockpitRootState>();

      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: MaterialApp(
            navigatorObservers: [FlutterCockpit.navigatorObserver],
            home: const Scaffold(body: Center(child: Text('Cockpit Root'))),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final capture = await tester.runAsync(() {
        return rootKey.currentState!.captureScreenshot(
          const CockpitScreenshotRequest(
            reason: CockpitScreenshotReason.acceptance,
            name: 'root-home-no-native',
            includeSnapshot: true,
            attachToStep: true,
          ),
        );
      });

      expect(capture, isNotNull);
      expect(capture!.resolvedCaptureKind, CockpitCaptureKind.flutterView);
      expect(capture.usedFallback, isTrue);
      expect(capture.degradationReason, 'nativeCaptureUnavailable');
      expect(capture.screenshot.bytes.length, greaterThan(8));
    },
  );

  testWidgets(
    'FlutterCockpitRoot preserves native fallback and frame timeout degradation',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('dev.cockpit.flutter_cockpit/capture');
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'queryNativeCaptureAvailability');
        return false;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      FlutterCockpit.initialize(
        const FlutterCockpitConfiguration(
          initialRouteName: '/',
          nativeCapture: CockpitNativeCapture(channel: channel),
        ),
      );
      final rootKey = GlobalKey<FlutterCockpitRootState>();
      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: const MaterialApp(
            home: Scaffold(body: Center(child: Text('Cockpit Root'))),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final capture = await tester.runAsync(() async {
        final binding = tester.binding;
        binding.handleBeginFrame(binding.currentSystemFrameTimeStamp);
        final result = await rootKey.currentState!.captureScreenshot(
          const CockpitScreenshotRequest(
            reason: CockpitScreenshotReason.acceptance,
            name: 'root-home-wedged-frame',
            includeSnapshot: true,
          ),
          waitForIdle: false,
        );
        binding.handleDrawFrame();
        return result;
      });

      expect(capture, isNotNull);
      expect(
        capture!.degradationReason,
        'nativeCaptureUnavailable; frameTimeout',
      );
      expect(capture.screenshot.degradationReason, 'frameTimeout');
      expect(capture.screenshot.snapshot?.degradationReason, 'frameTimeout');
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  testWidgets(
    'FlutterCockpitRoot falls back when native availability lookup throws',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('dev.cockpit.flutter_cockpit/capture');

      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'queryNativeCaptureAvailability');
        throw StateError('Native capture channel is unavailable.');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      FlutterCockpit.initialize(
        FlutterCockpitConfiguration(
          initialRouteName: '/',
          nativeCapture: const CockpitNativeCapture(channel: channel),
        ),
      );

      final rootKey = GlobalKey<FlutterCockpitRootState>();
      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: MaterialApp(
            navigatorObservers: [FlutterCockpit.navigatorObserver],
            home: const Scaffold(body: Center(child: Text('Cockpit Root'))),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final capture = await tester.runAsync(() {
        return rootKey.currentState!.captureScreenshot(
          const CockpitScreenshotRequest(
            reason: CockpitScreenshotReason.acceptance,
            name: 'root-home-query-fallback',
          ),
        );
      });

      expect(capture?.resolvedCaptureKind, CockpitCaptureKind.flutterView);
      expect(capture?.usedFallback, isTrue);
      expect(capture?.degradationReason, 'nativeCaptureUnavailable');
    },
  );

  testWidgets(
    'FlutterCockpitRoot reports successful plugin capture as app native',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('dev.cockpit.flutter_cockpit/capture');

      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'queryNativeCaptureAvailability') {
          return true;
        }
        if (call.method == 'captureAcceptanceScreenshot') {
          return <String, Object?>{
            'bytes': Uint8List.fromList(<int>[137, 80, 78, 71]),
          };
        }
        fail('unexpected native capture call: ${call.method}');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      FlutterCockpit.initialize(
        FlutterCockpitConfiguration(
          initialRouteName: '/',
          nativeCapture: const CockpitNativeCapture(channel: channel),
        ),
      );
      final rootKey = GlobalKey<FlutterCockpitRootState>();
      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: MaterialApp(
            navigatorObservers: [FlutterCockpit.navigatorObserver],
            home: const Scaffold(body: Center(child: Text('Cockpit Root'))),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final capture = await tester.runAsync(() {
        return rootKey.currentState!.captureScreenshot(
          const CockpitScreenshotRequest(
            reason: CockpitScreenshotReason.acceptance,
            name: 'root-home-native',
          ),
        );
      });

      expect(capture?.resolvedCaptureKind, CockpitCaptureKind.appNative);
      expect(capture?.usedFallback, isFalse);
    },
  );

  testWidgets(
    'FlutterCockpitRoot keeps an unavailable native request strict when fallback is disabled',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('dev.cockpit.flutter_cockpit/capture');

      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'queryNativeCaptureAvailability');
        return false;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      FlutterCockpit.initialize(
        FlutterCockpitConfiguration(
          initialRouteName: '/',
          nativeCapture: const CockpitNativeCapture(channel: channel),
        ),
      );

      final rootKey = GlobalKey<FlutterCockpitRootState>();
      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: MaterialApp(
            navigatorObservers: [FlutterCockpit.navigatorObserver],
            home: const Scaffold(body: Center(child: Text('Cockpit Root'))),
          ),
        ),
      );
      await tester.pumpAndSettle();

      Object? captureError;
      await tester.runAsync(() async {
        try {
          await rootKey.currentState!.captureScreenshot(
            const CockpitScreenshotRequest(
              reason: CockpitScreenshotReason.acceptance,
              name: 'root-home-strict-native',
              profile: CockpitCaptureProfile.nativePreferred,
              allowFallback: false,
            ),
          );
        } on Object catch (error) {
          captureError = error;
        }
      });

      expect(
        captureError,
        isA<PlatformException>().having(
          (error) => error.code,
          'code',
          'nativeCaptureUnavailable',
        ),
      );
    },
  );

  testWidgets(
    'FlutterCockpitRoot falls back to Flutter capture when native capture fails',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final channel = const MethodChannel(
        'dev.cockpit.flutter_cockpit/capture',
      );

      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'queryNativeCaptureAvailability') {
          return true;
        }
        if (call.method == 'captureAcceptanceScreenshot') {
          throw StateError('Native screenshot capture produced invalid bytes.');
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      FlutterCockpit.initialize(
        FlutterCockpitConfiguration(
          initialRouteName: '/',
          nativeCapture: CockpitNativeCapture(channel: channel),
        ),
      );

      final rootKey = GlobalKey<FlutterCockpitRootState>();

      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: MaterialApp(
            navigatorObservers: [FlutterCockpit.navigatorObserver],
            home: const Scaffold(body: Center(child: Text('Cockpit Root'))),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final capture = await tester.runAsync(() {
        return rootKey.currentState!.captureScreenshot(
          const CockpitScreenshotRequest(
            reason: CockpitScreenshotReason.acceptance,
            name: 'root-home-fallback',
            includeSnapshot: true,
            attachToStep: true,
          ),
        );
      });

      expect(capture, isNotNull);
      expect(capture!.resolvedCaptureKind, CockpitCaptureKind.flutterView);
      expect(capture.usedFallback, isTrue);
      expect(capture.degradationReason, contains('invalid bytes'));
      expect(capture.screenshot.snapshot?.routeName, '/');
      expect(capture.screenshot.bytes.length, greaterThan(8));
    },
  );

  testWidgets(
    'FlutterCockpitRoot preserves native failure when Flutter fallback also fails',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('dev.cockpit.flutter_cockpit/capture');

      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'queryNativeCaptureAvailability') {
          return true;
        }
        if (call.method == 'captureAcceptanceScreenshot') {
          throw StateError('Native screenshot primary failed.');
        }
        fail('unexpected native capture call: ${call.method}');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      FlutterCockpit.initialize(
        FlutterCockpitConfiguration(
          initialRouteName: '/',
          nativeCapture: const CockpitNativeCapture(channel: channel),
        ),
      );
      final rootKey = GlobalKey<FlutterCockpitRootState>();
      await tester.pumpWidget(
        Offstage(
          child: FlutterCockpitRoot(
            key: rootKey,
            child: MaterialApp(
              navigatorObservers: [FlutterCockpit.navigatorObserver],
              home: const Scaffold(body: Center(child: Text('Cockpit Root'))),
            ),
          ),
        ),
      );
      await tester.pump();

      Object? captureError;
      await tester.runAsync(() async {
        try {
          await rootKey.currentState!.captureScreenshot(
            const CockpitScreenshotRequest(
              reason: CockpitScreenshotReason.acceptance,
              name: 'root-home-double-failure',
            ),
          );
        } on Object catch (error) {
          captureError = error;
        }
      });

      expect(captureError, isA<CockpitCaptureFallbackException>());
      final fallbackError = captureError! as CockpitCaptureFallbackException;
      expect(fallbackError.primaryError, isA<PlatformException>());
      expect(
        fallbackError.primaryError.toString(),
        contains('Native screenshot primary failed'),
      );
      expect(fallbackError.primaryStackTrace.toString(), isNotEmpty);
      expect(fallbackError.fallbackError, isNotNull);
      expect(fallbackError.fallbackStackTrace.toString(), isNotEmpty);
    },
  );

  testWidgets(
    'FlutterCockpitRoot serves describeApp from its app state provider',
    (tester) async {
      FlutterCockpit.initialize(
        const FlutterCockpitConfiguration(initialRouteName: '/'),
      );

      final rootKey = GlobalKey<FlutterCockpitRootState>();
      var environment = 'staging';

      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          appStateProvider: (context) => <String, Object?>{
            'environment': environment,
            'routeName': rootKey.currentState!.snapshot().routeName,
          },
          child: MaterialApp(
            navigatorObservers: [FlutterCockpit.navigatorObserver],
            home: const Scaffold(body: Center(child: Text('Cockpit Root'))),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final executor = rootKey.currentState!.createCommandExecutor();
      final first = await executor.execute(
        CockpitCommand(
          commandId: 'describe-staging',
          commandType: CockpitCommandType.describeApp,
        ),
      );
      expect(first.success, isTrue, reason: first.error?.message);
      expect(first.appState?['environment'], 'staging');
      expect(first.appState?['routeName'], '/');

      environment = 'production';
      final second = await executor.execute(
        CockpitCommand(
          commandId: 'describe-production',
          commandType: CockpitCommandType.describeApp,
        ),
      );
      expect(second.appState?['environment'], 'production');
    },
  );

  testWidgets(
    'FlutterCockpitRoot executes registered app actions and lists them',
    (tester) async {
      FlutterCockpit.initialize(
        const FlutterCockpitConfiguration(initialRouteName: '/'),
      );

      final rootKey = GlobalKey<FlutterCockpitRootState>();
      var themeMode = 'light';
      BuildContext? handlerContext;

      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          appStateProvider: (context) => <String, Object?>{
            'themeMode': themeMode,
          },
          appActions: <String, CockpitAppAction>{
            'setThemeMode': (context, arguments) {
              handlerContext = context;
              themeMode = arguments['mode'] as String;
              return <String, Object?>{'themeMode': themeMode};
            },
          },
          child: MaterialApp(
            navigatorObservers: [FlutterCockpit.navigatorObserver],
            home: const Scaffold(body: Center(child: Text('Cockpit Root'))),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final executor = rootKey.currentState!.createCommandExecutor();
      final action = await executor.execute(
        CockpitCommand(
          commandId: 'action-set-theme-mode',
          commandType: CockpitCommandType.appAction,
          parameters: const <String, Object?>{
            'action': 'setThemeMode',
            'arguments': <String, Object?>{'mode': 'dark'},
          },
        ),
      );
      expect(action.success, isTrue, reason: action.error?.message);
      expect(themeMode, 'dark');
      expect(action.actionResult, <String, Object?>{'themeMode': 'dark'});
      expect(handlerContext, isNotNull);

      final describe = await executor.execute(
        CockpitCommand(
          commandId: 'describe-with-actions',
          commandType: CockpitCommandType.describeApp,
        ),
      );
      expect(describe.success, isTrue, reason: describe.error?.message);
      expect(describe.appState?['actions'], <String>['setThemeMode']);
      expect(describe.appState?['themeMode'], 'dark');
    },
  );

  testWidgets(
    'FlutterCockpitRoot remote health publishes environment when flutter metadata is configured',
    (tester) async {
      FlutterCockpit.initialize(
        const FlutterCockpitConfiguration(
          initialRouteName: '/',
          flutterVersion: '3.38.9',
          remoteSession: CockpitRemoteSessionConfiguration(
            enabled: true,
            autoStart: false,
            host: '127.0.0.1',
            port: 0,
            launchId: 'launch-root-1',
          ),
        ),
      );

      final rootKey = GlobalKey<FlutterCockpitRootState>();

      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: MaterialApp(
            navigatorObservers: [FlutterCockpit.navigatorObserver],
            routes: <String, WidgetBuilder>{
              '/': (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () =>
                        Navigator.of(context).pushNamed('/details'),
                    child: const Text('Open details'),
                  ),
                ),
              ),
              '/details': (_) =>
                  const Scaffold(body: Center(child: Text('Details'))),
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open details'));
      await tester.pumpAndSettle();

      final status = (await tester.runAsync(() {
        return rootKey.currentState!.remoteSessionStatus();
      }))!;
      final environmentJson =
          status.toJson()['environment'] as Map<String, Object?>?;

      expect(environmentJson, isNotNull);
      expect(status.sessionId, 'launch-root-1');
      expect(environmentJson?['platform'], 'android');
      expect(environmentJson?['flutterVersion'], '3.38.9');
      expect(environmentJson?['dartVersion'], isA<String>());
      expect((environmentJson?['dartVersion'] as String?)?.isNotEmpty, isTrue);
      expect(environmentJson?.keys, <String>[
        'platform',
        'flutterVersion',
        'dartVersion',
      ]);
      expect(status.currentRouteName, '/details');
      expect(status.snapshot.routeName, '/details');
    },
  );

  testWidgets(
    'FlutterCockpitRoot remote health omits environment when flutter metadata is unavailable',
    (tester) async {
      FlutterCockpit.initialize(
        const FlutterCockpitConfiguration(
          initialRouteName: '/',
          remoteSession: CockpitRemoteSessionConfiguration(
            enabled: true,
            autoStart: false,
            host: '127.0.0.1',
            port: 0,
          ),
        ),
      );

      final rootKey = GlobalKey<FlutterCockpitRootState>();

      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: MaterialApp(
            navigatorObservers: [FlutterCockpit.navigatorObserver],
            home: const Scaffold(body: Center(child: Text('Cockpit Root'))),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final status = (await tester.runAsync(() {
        return rootKey.currentState!.remoteSessionStatus();
      }))!;

      expect(status.toJson()['environment'], isNull);
    },
  );

  testWidgets(
    'FlutterCockpitRoot remote health exposes bounded runtime and network failures',
    (tester) async {
      final networkObserver = _TrackingNetworkObserver(
        snapshotResult: const CockpitNetworkSnapshot(
          totalEntryCount: 3,
          failureCount: 2,
          entries: <CockpitNetworkEntry>[],
          capturedEntryCount: 2,
          inFlightCount: 1,
          truncated: true,
        ),
      );
      FlutterCockpit.initialize(
        FlutterCockpitConfiguration(
          initialRouteName: '/',
          networkObserver: networkObserver,
          remoteSession: const CockpitRemoteSessionConfiguration(
            enabled: true,
            autoStart: false,
            host: '127.0.0.1',
            port: 0,
          ),
        ),
      );

      final rootKey = GlobalKey<FlutterCockpitRootState>();

      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: MaterialApp(
            navigatorObservers: [FlutterCockpit.navigatorObserver],
            home: const Scaffold(body: Center(child: Text('Cockpit Root'))),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final observer =
          FlutterCockpit.binding.runtimeObserver
              as CockpitFlutterRuntimeObserver?;
      observer?.recordFlutterFrameworkError(
        FlutterErrorDetails(
          exception: StateError('runtime exploded'),
          stack: StackTrace.current,
          library: 'widgets',
        ),
      );

      final status = (await tester.runAsync(() {
        return rootKey.currentState!.remoteSessionStatus();
      }))!;

      expect(status.snapshot.runtime, isNotNull);
      expect(status.snapshot.runtime!.errorCount, 1);
      expect(
        status.snapshot.runtime!.entries.first.message,
        contains('runtime exploded'),
      );
      expect(status.snapshot.network?.failureCount, 2);
      expect(status.snapshot.network?.inFlightCount, 1);
      expect(networkObserver.lastMaxEntries, 4);
      expect(networkObserver.lastQuery?.onlyFailures, isTrue);
    },
  );

  testWidgets(
    'FlutterCockpitRoot reroutes the default chain to native when platform views are present',
    (tester) async {
      // The override is restored before the binding verifies foundation
      // debug variables, so it resets in a finally block rather than a
      // tear-down.
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const channel = MethodChannel('dev.cockpit.flutter_cockpit/capture');

        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'queryNativeCaptureAvailability') {
            return true;
          }
          if (call.method == 'captureAcceptanceScreenshot') {
            return <String, Object?>{
              'bytes': Uint8List.fromList(<int>[137, 80, 78, 71]),
            };
          }
          fail('unexpected native capture call: ${call.method}');
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

        FlutterCockpit.initialize(
          FlutterCockpitConfiguration(
            initialRouteName: '/',
            nativeCapture: const CockpitNativeCapture(channel: channel),
          ),
        );
        final rootKey = GlobalKey<FlutterCockpitRootState>();
        await tester.pumpWidget(
          FlutterCockpitRoot(
            key: rootKey,
            child: const MaterialApp(
              home: Scaffold(body: Center(child: _PlatformViewLeaf())),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final capture = await tester.runAsync(() {
          return rootKey.currentState!.captureScreenshot(
            const CockpitScreenshotRequest(
              reason: CockpitScreenshotReason.baseline,
              name: 'root-platform-view-native',
            ),
          );
        });

        expect(capture?.resolvedCaptureKind, CockpitCaptureKind.appNative);
        expect(capture?.usedFallback, isFalse);
        expect(capture?.requestedProfile, CockpitCaptureProfile.diagnostic);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'FlutterCockpitRoot honors an explicit flutterPreferred profile over platform view detection',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const channel = MethodChannel('dev.cockpit.flutter_cockpit/capture');

        messenger.setMockMethodCallHandler(channel, (call) async {
          fail('native capture must not run for an explicit profile');
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

        FlutterCockpit.initialize(
          FlutterCockpitConfiguration(
            initialRouteName: '/',
            nativeCapture: const CockpitNativeCapture(channel: channel),
          ),
        );
        final rootKey = GlobalKey<FlutterCockpitRootState>();
        await tester.pumpWidget(
          FlutterCockpitRoot(
            key: rootKey,
            child: const MaterialApp(
              home: Scaffold(body: Center(child: _PlatformViewLeaf())),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final capture = await tester.runAsync(() {
          return rootKey.currentState!.captureScreenshot(
            const CockpitScreenshotRequest(
              reason: CockpitScreenshotReason.baseline,
              name: 'root-platform-view-explicit-flutter',
              profile: CockpitCaptureProfile.flutterPreferred,
            ),
          );
        });

        expect(capture?.resolvedCaptureKind, CockpitCaptureKind.flutterView);
        expect(capture?.usedFallback, isFalse);
        expect(capture?.degradationReason, 'platformViewExcluded');
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'FlutterCockpitRoot keeps a locked default chain on the Flutter view despite platform views',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const channel = MethodChannel('dev.cockpit.flutter_cockpit/capture');

        messenger.setMockMethodCallHandler(channel, (call) async {
          fail('native capture must not run when fallback is disallowed');
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

        FlutterCockpit.initialize(
          FlutterCockpitConfiguration(
            initialRouteName: '/',
            nativeCapture: const CockpitNativeCapture(channel: channel),
          ),
        );
        final rootKey = GlobalKey<FlutterCockpitRootState>();
        await tester.pumpWidget(
          FlutterCockpitRoot(
            key: rootKey,
            child: const MaterialApp(
              home: Scaffold(body: Center(child: _PlatformViewLeaf())),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final capture = await tester.runAsync(() {
          return rootKey.currentState!.captureScreenshot(
            const CockpitScreenshotRequest(
              reason: CockpitScreenshotReason.baseline,
              name: 'root-platform-view-locked',
              allowFallback: false,
            ),
          );
        });

        expect(capture?.resolvedCaptureKind, CockpitCaptureKind.flutterView);
        expect(capture?.usedFallback, isFalse);
        expect(capture?.degradationReason, 'platformViewExcluded');
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );
}

/// Paints a real [PlatformViewLayer] inside the surface repaint boundary, the
/// deterministic signal that hybrid composition is active.
class _PlatformViewLeaf extends LeafRenderObjectWidget {
  const _PlatformViewLeaf();

  @override
  RenderObject createRenderObject(BuildContext context) {
    return _RenderPlatformViewLeaf();
  }
}

class _RenderPlatformViewLeaf extends RenderBox {
  @override
  bool get alwaysNeedsCompositing => true;

  @override
  void performLayout() {
    size = constraints.constrain(const Size(20, 20));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    context.addLayer(PlatformViewLayer(rect: offset & size, viewId: 7));
  }
}

final class _TrackingNetworkObserver implements CockpitNetworkObserver {
  _TrackingNetworkObserver({this.throwOnWait = false, this.snapshotResult});

  final bool throwOnWait;
  final CockpitNetworkSnapshot? snapshotResult;
  int waitCount = 0;
  Duration? lastQuietWindow;
  Duration? lastTimeout;
  int? lastMaxEntries;
  CockpitNetworkQuery? lastQuery;

  @override
  void clear() {}

  @override
  Future<bool> waitForIdle({
    Duration quietWindow = const Duration(milliseconds: 150),
    Duration timeout = const Duration(seconds: 2),
  }) async {
    waitCount += 1;
    lastQuietWindow = quietWindow;
    lastTimeout = timeout;
    if (throwOnWait) {
      throw StateError('Network idle observation failed.');
    }
    return true;
  }

  @override
  CockpitNetworkSnapshot snapshot({
    int maxEntries = 10,
    CockpitNetworkQuery query = const CockpitNetworkQuery(),
  }) {
    lastMaxEntries = maxEntries;
    lastQuery = query;
    final result = snapshotResult;
    if (result != null) {
      return CockpitNetworkSnapshot(
        totalEntryCount: result.totalEntryCount,
        failureCount: result.failureCount,
        entries: result.entries,
        endpointSummaries: result.endpointSummaries,
        capturedEntryCount: result.capturedEntryCount,
        inFlightCount: result.inFlightCount,
        query: query,
        truncated: result.truncated,
      );
    }
    return CockpitNetworkSnapshot(
      totalEntryCount: 0,
      failureCount: 0,
      entries: const <CockpitNetworkEntry>[],
      capturedEntryCount: 0,
      query: query,
    );
  }
}
