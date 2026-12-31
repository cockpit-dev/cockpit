import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('concurrent recording stops share one native operation', () async {
    final recorder = _FakeNativeRecording()..completeStartsImmediately = true;
    final binding = FlutterCockpitBinding(
      FlutterCockpitConfiguration(nativeRecording: recorder),
    );
    addTearDown(binding.dispose);
    await binding.startRecording(_request);

    final first = binding.stopRecording();
    final second = binding.stopRecording();

    expect(identical(first, second), isTrue);
    expect(recorder.stopCalls, 1);
    recorder.completeStop(_completedResult);

    expect(await first, same(_completedResult));
    expect(await second, same(_completedResult));
    expect(binding.activeRecordingSession, isNull);
    expect(recorder.stopCalls, 1);
  });

  test('failed native stop ends the session without a second stop', () async {
    final recorder = _FakeNativeRecording()..completeStartsImmediately = true;
    final binding = FlutterCockpitBinding(
      FlutterCockpitConfiguration(nativeRecording: recorder),
    );
    addTearDown(binding.dispose);
    await binding.startRecording(_request);

    final failure = StateError('native stop failed');
    final first = binding.stopRecording();
    final second = binding.stopRecording();
    recorder.failStop(failure);

    expect(identical(first, second), isTrue);
    await expectLater(first, throwsA(same(failure)));
    await expectLater(second, throwsA(same(failure)));
    expect(binding.activeRecordingSession, isNull);
    expect(recorder.stopCalls, 1);

    final inactive = await binding.stopRecording();
    expect(inactive.state, CockpitRecordingState.failed);
    expect(inactive.failureReason, 'recordingNotActive');
    expect(recorder.stopCalls, 1);
  });

  test(
    'synchronous native stop failure is shared and dispatched once',
    () async {
      final failure = StateError('synchronous native stop failed');
      final recorder = _FakeNativeRecording()
        ..completeStartsImmediately = true
        ..synchronousStopFailure = failure;
      final binding = FlutterCockpitBinding(
        FlutterCockpitConfiguration(nativeRecording: recorder),
      );
      addTearDown(binding.dispose);
      await binding.startRecording(_request);

      final first = binding.stopRecording();
      final second = binding.stopRecording();

      expect(identical(first, second), isTrue);
      await expectLater(first, throwsA(same(failure)));
      await expectLater(second, throwsA(same(failure)));
      expect(binding.activeRecordingSession, isNull);
      expect(recorder.stopCalls, 1);
    },
  );

  test('recording conflict messages describe the active lifecycle', () async {
    final recorder = _FakeNativeRecording();
    final binding = FlutterCockpitBinding(
      FlutterCockpitConfiguration(nativeRecording: recorder),
    );
    addTearDown(binding.dispose);

    final starting = binding.startRecording(_request);
    await expectLater(
      binding.startRecording(_request),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'A screen recording is already starting.',
        ),
      ),
    );
    recorder.completeStart();
    await starting;

    await expectLater(
      binding.startRecording(_request),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'A screen recording is already active.',
        ),
      ),
    );
  });

  test('active recording prevents native recorder replacement', () async {
    final recorder = _FakeNativeRecording()..completeStartsImmediately = true;
    final replacement = _FakeNativeRecording();
    final binding = FlutterCockpitBinding(
      FlutterCockpitConfiguration(nativeRecording: recorder),
    );
    addTearDown(binding.dispose);
    await binding.startRecording(_request);

    expect(
      () => binding.updateConfiguration(
        FlutterCockpitConfiguration(nativeRecording: replacement),
      ),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'Native recording cannot be reconfigured while recording is active.',
        ),
      ),
    );
    expect(binding.nativeRecording, same(recorder));
    expect(recorder.stopCalls, 0);
  });

  test('dispose stops an active recording session', () async {
    final recorder = _FakeNativeRecording()..completeStartsImmediately = true;
    final binding = FlutterCockpitBinding(
      FlutterCockpitConfiguration(nativeRecording: recorder),
    );
    await binding.startRecording(_request);

    binding.dispose();
    await Future<void>.delayed(Duration.zero);

    expect(recorder.stopCalls, 1);
    expect(binding.activeRecordingSession, isNull);
  });

  test('startRecording stops leaked session if disposed mid-start', () async {
    final recorder = _FakeNativeRecording();
    final binding = FlutterCockpitBinding(
      FlutterCockpitConfiguration(nativeRecording: recorder),
    );

    final startFuture = binding.startRecording(_request);
    binding.dispose();
    recorder.completeStart();

    await expectLater(startFuture, throwsStateError);
    await Future<void>.delayed(Duration.zero);
    expect(recorder.stopCalls, 1);
    expect(binding.activeRecordingSession, isNull);
  });

  test(
    'startPerformance and stopPerformance wire performance plugins',
    () async {
      var setupCalls = 0;
      var cleanupCalls = 0;
      late CockpitPerformancePluginContext pluginContext;
      final plugin = CockpitPerformancePlugin.callbacks(
        id: 'test-plugin',
        setup: (context) {
          setupCalls += 1;
          pluginContext = context;
        },
        cleanup: (stats) {
          cleanupCalls += 1;
        },
      );
      final binding = FlutterCockpitBinding(
        FlutterCockpitConfiguration(
          performancePlugins: <CockpitPerformancePlugin>[plugin],
        ),
      );
      addTearDown(binding.dispose);

      await binding.startPerformance(
        CockpitPerformanceCaptureRequest(name: 'plugin-capture'),
      );
      pluginContext.sink.instant('frame.custom', category: 'custom');
      final report = await binding.stopPerformance();

      expect(setupCalls, 1);
      expect(cleanupCalls, 1);
      expect(report.plugins.map((entry) => entry.id), contains('test-plugin'));
      expect(
        report.events.map((event) => event.name),
        contains('frame.custom'),
      );
    },
  );

  test(
    'startPerformance cleans up plugin capture when disposed mid-start',
    () async {
      final started = Completer<void>();
      final release = Completer<void>();
      var cleanupCalls = 0;
      final plugin = CockpitPerformancePlugin.callbacks(
        id: 'async-plugin',
        setup: (_) async {
          started.complete();
          await release.future;
        },
        cleanup: (_) {
          cleanupCalls += 1;
        },
      );
      final binding = FlutterCockpitBinding(
        FlutterCockpitConfiguration(
          performancePlugins: <CockpitPerformancePlugin>[plugin],
        ),
      );

      final startFuture = binding.startPerformance(
        CockpitPerformanceCaptureRequest(name: 'disposed-mid-start'),
      );
      await started.future;
      binding.dispose();
      release.complete();

      await expectLater(startFuture, throwsStateError);
      expect(cleanupCalls, 1);
    },
  );

  testWidgets(
    'nested NavigatorObserver unregisters cleanly and prunes disposed navigators',
    (tester) async {
      final binding = FlutterCockpitBinding(
        const FlutterCockpitConfiguration(),
      );
      addTearDown(binding.dispose);

      expect(
        binding.unregisterNavigatorObserver(binding.navigatorObserver),
        isFalse,
      );

      final nestedObserver = binding.createNavigatorObserver();
      expect(binding.trackedNavigatorObserverCount, 2);

      var showNested = true;
      final nestedKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: <NavigatorObserver>[binding.navigatorObserver],
          home: StatefulBuilder(
            builder: (context, _) {
              return showNested
                  ? Navigator(
                      key: nestedKey,
                      observers: <NavigatorObserver>[nestedObserver],
                      onGenerateRoute: (_) => MaterialPageRoute<void>(
                        settings: const RouteSettings(name: '/nested-a'),
                        builder: (_) => const SizedBox.shrink(),
                      ),
                    )
                  : const SizedBox.shrink();
            },
          ),
        ),
      );

      unawaited(
        nestedKey.currentState!.push(
          MaterialPageRoute<void>(
            settings: const RouteSettings(name: '/nested-b'),
            builder: (_) => const SizedBox.shrink(),
          ),
        ),
      );
      await tester.pump();
      expect(binding.trackedRouteTransitionListenerCount, greaterThan(0));

      expect(binding.unregisterNavigatorObserver(nestedObserver), isTrue);
      expect(binding.unregisterNavigatorObserver(nestedObserver), isFalse);
      expect(binding.trackedNavigatorObserverCount, 1);
      expect(binding.trackedRouteTransitionListenerCount, 0);

      // Re-attach another nested observer and unmount its Navigator to verify pruning.
      final autoPruned = binding.createNavigatorObserver();
      expect(binding.trackedNavigatorObserverCount, 2);
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: <NavigatorObserver>[binding.navigatorObserver],
          home: Navigator(
            observers: <NavigatorObserver>[autoPruned],
            onGenerateRoute: (_) => MaterialPageRoute<void>(
              settings: const RouteSettings(name: '/nested-prune'),
              builder: (_) => const SizedBox.shrink(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      showNested = false;
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: <NavigatorObserver>[binding.navigatorObserver],
          home: const SizedBox.shrink(),
        ),
      );

      // Creating a new observer prunes the disposed nested observer.
      final replacement = binding.createNavigatorObserver();
      expect(binding.trackedNavigatorObserverCount, 2);
      expect(binding.unregisterNavigatorObserver(autoPruned), isFalse);
      expect(binding.unregisterNavigatorObserver(replacement), isTrue);
      expect(binding.trackedNavigatorObserverCount, 1);
    },
  );

  testWidgets(
    'pending navigator route probe stops spinning after frame budget',
    (tester) async {
      final binding = FlutterCockpitBinding(
        const FlutterCockpitConfiguration(),
      );
      addTearDown(binding.dispose);
      var probeCalls = 0;
      binding.registry.discoveredTargetsReadinessProbe =
          ({bool allowRouteFallback = false, String? routeName}) {
            probeCalls += 1;
            return false;
          };
      final navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          navigatorObservers: <NavigatorObserver>[binding.navigatorObserver],
          home: const SizedBox.shrink(),
        ),
      );

      await tester.pumpAndSettle();
      final pushedRoute = MaterialPageRoute<void>(
        settings: const RouteSettings(name: '/never-ready'),
        builder: (_) => const SizedBox.shrink(),
      );
      unawaited(navKey.currentState!.push(pushedRoute));
      await tester.pump();
      expect(binding.isRouteTransitioning, isTrue);
      for (var frame = 0; frame < 20; frame += 1) {
        await tester.pump(const Duration(milliseconds: 5));
      }
      // After the bounded probe budget (12 frames), discovery probing stops.
      expect(probeCalls, lessThanOrEqualTo(12));
      expect(probeCalls, greaterThan(0));
      expect(binding.isRouteTransitioning, isTrue);

      await tester.pumpAndSettle();
      expect(binding.isRouteTransitioning, isFalse);
      expect(binding.currentRouteName.value, '/never-ready');
    },
  );

  test(
    'startRecording fails fast and stops session when flutterPush lacks a boundary key',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('dev.cockpit.flutter_cockpit/recording');
      var stopCalls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'startRecording') {
          return <String, Object?>{
            'state': 'recording',
            'frameMode': 'flutterPush',
          };
        }
        if (call.method == 'stopRecording') {
          stopCalls += 1;
          return <String, Object?>{'state': 'failed'};
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final binding = FlutterCockpitBinding(
        const FlutterCockpitConfiguration(),
      );
      addTearDown(binding.dispose);

      await expectLater(
        binding.startRecording(_request),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('flutterPush'),
          ),
        ),
      );
      expect(stopCalls, 1);
      expect(binding.activeRecordingSession, isNull);
    },
  );
}

const _request = CockpitRecordingRequest(
  purpose: CockpitRecordingPurpose.acceptance,
  name: 'recording-test',
);

final _completedResult = CockpitRecordingResult(
  state: CockpitRecordingState.completed,
  purpose: CockpitRecordingPurpose.acceptance,
  recordingKind: CockpitRecordingKind.nativeScreen,
  durationMs: 10,
  bytes: const <int>[1],
);

final class _FakeNativeRecording extends CockpitNativeRecording {
  bool completeStartsImmediately = false;
  Object? synchronousStopFailure;
  Completer<CockpitRecordingSession>? _start;
  Completer<CockpitRecordingResult>? _stop;
  int stopCalls = 0;

  @override
  Future<CockpitRecordingSession> startRecording({
    required CockpitRecordingRequest request,
  }) {
    final session = CockpitRecordingSession(
      request: request,
      state: CockpitRecordingState.recording,
    );
    if (completeStartsImmediately) return Future.value(session);
    _start = Completer<CockpitRecordingSession>();
    return _start!.future;
  }

  void completeStart() {
    final start = _start!;
    start.complete(
      const CockpitRecordingSession(
        request: _request,
        state: CockpitRecordingState.recording,
      ),
    );
    _start = null;
  }

  @override
  Future<CockpitRecordingResult> stopRecording({
    required CockpitRecordingSession session,
  }) {
    stopCalls += 1;
    final failure = synchronousStopFailure;
    if (failure != null) throw failure;
    _stop = Completer<CockpitRecordingResult>();
    return _stop!.future;
  }

  void completeStop(CockpitRecordingResult result) {
    final stop = _stop!;
    stop.complete(result);
    _stop = null;
  }

  void failStop(Object error) {
    final stop = _stop!;
    stop.completeError(error);
    _stop = null;
  }
}
