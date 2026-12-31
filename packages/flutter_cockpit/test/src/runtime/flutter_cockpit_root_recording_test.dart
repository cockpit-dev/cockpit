import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'FlutterCockpitRoot starts and stops a recording through the runtime binding',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final channel = MethodChannel('dev.cockpit.flutter_cockpit/recording');
      var started = false;
      var appendedFrames = 0;

      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'queryRecordingCapabilities':
            return <String, Object?>{
              'supportsNativeRecording': true,
              'preferredAcceptanceRecordingKind': 'nativeScreen',
              'recordingLimitations': <String>[],
            };
          case 'startRecording':
            started = true;
            return <String, Object?>{'state': 'recording'};
          case 'appendRecordingFrame':
            appendedFrames += 1;
            return true;
          case 'stopRecording':
            expect(started, isTrue);
            return <String, Object?>{
              'state': 'completed',
              'recordingKind': 'nativeScreen',
              'durationMs': 2400,
              'bytes': Uint8List.fromList(const <int>[0, 1, 2, 3]),
            };
          default:
            return null;
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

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

      final capabilities = await rootKey.currentState!
          .queryRecordingCapabilities();
      expect(capabilities.supportsNativeRecording, isTrue);

      final session = await rootKey.currentState!.startRecording(
        const CockpitRecordingRequest(
          purpose: CockpitRecordingPurpose.acceptance,
          name: 'home_acceptance',
          attachToStep: true,
        ),
      );

      expect(session.state, CockpitRecordingState.recording);
      expect(FlutterCockpit.binding.activeRecordingSession, session);

      await tester.tap(find.text('Open details'));
      await tester.pumpAndSettle();

      expect(
        FlutterCockpit.binding.activeRecordingSession?.request.name,
        'home_acceptance',
      );

      final result = await rootKey.currentState!.stopRecording();
      expect(result.state, CockpitRecordingState.completed);
      expect(result.recordingKind, CockpitRecordingKind.nativeScreen);
      expect(result.artifact?.relativePath, 'recordings/home_acceptance.mp4');
      expect(result.durationMs, 2400);
      expect(appendedFrames, 0);
      expect(FlutterCockpit.binding.activeRecordingSession, isNull);
    },
  );

  testWidgets(
    'FlutterCockpitRoot pushes rendered RGBA frames when platform selects flutterPush',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('dev.cockpit.flutter_cockpit/recording');
      final events = <String>[];
      final pushedFrames = <Map<Object?, Object?>>[];
      Map<Object?, Object?>? startArgs;

      messenger.setMockMethodCallHandler(channel, (call) async {
        events.add(call.method);
        switch (call.method) {
          case 'startRecording':
            startArgs = call.arguments as Map<Object?, Object?>;
            return <String, Object?>{
              'state': 'recording',
              'frameMode': 'flutterPush',
            };
          case 'appendRecordingFrame':
            pushedFrames.add(call.arguments as Map<Object?, Object?>);
            return true;
          case 'stopRecording':
            return <String, Object?>{
              'state': 'completed',
              'recordingKind': 'nativeScreen',
              'effectiveLayer': 'app-window',
              'durationMs': 180,
              'sourceFilePath': '/tmp/flutter_push.mp4',
            };
          default:
            return null;
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      FlutterCockpit.initialize(
        const FlutterCockpitConfiguration(initialRouteName: '/'),
      );
      final rootKey = GlobalKey<FlutterCockpitRootState>();

      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: const MaterialApp(
            home: ColoredBox(
              color: Color(0xFF224466),
              child: Center(child: Text('Live Metal Frame')),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final result = await tester.runAsync(() async {
        final session = await rootKey.currentState!.startRecording(
          const CockpitRecordingRequest(
            purpose: CockpitRecordingPurpose.acceptance,
            name: 'flutter_push_test',
          ),
        );
        expect(session.state, CockpitRecordingState.recording);
        await Future<void>.delayed(const Duration(milliseconds: 120));
        final stopped = await rootKey.currentState!.stopRecording();
        final frameCountAtStop = pushedFrames.length;
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(pushedFrames.length, frameCountAtStop);
        return stopped;
      });

      expect(startArgs?['supportsFlutterFramePush'], isTrue);
      expect(pushedFrames, isNotEmpty);
      expect(events.first, 'startRecording');
      expect(events.last, 'stopRecording');
      final firstFrame = pushedFrames.first;
      final bytes = firstFrame['bytes'] as Uint8List;
      final width = firstFrame['width'] as int;
      final height = firstFrame['height'] as int;
      expect(width, greaterThan(0));
      expect(height, greaterThan(0));
      expect(bytes.length, width * height * 4);
      expect(bytes[3], greaterThan(0));
      expect(result?.state, CockpitRecordingState.completed);
      expect(result?.recordingKind, CockpitRecordingKind.nativeScreen);
      expect(result?.effectiveLayer, CockpitRecordingLayer.appWindow);
      expect(FlutterCockpit.binding.activeRecordingSession, isNull);
    },
  );

  testWidgets(
    'FlutterCockpitBinding dispose stops flutterPush frame pump immediately',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('dev.cockpit.flutter_cockpit/recording');
      var appendedFrames = 0;
      var stopCalls = 0;

      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'startRecording':
            return <String, Object?>{
              'state': 'recording',
              'frameMode': 'flutterPush',
            };
          case 'appendRecordingFrame':
            appendedFrames += 1;
            return true;
          case 'stopRecording':
            stopCalls += 1;
            return <String, Object?>{
              'state': 'completed',
              'recordingKind': 'nativeScreen',
              'durationMs': 50,
              'sourceFilePath': '/tmp/disposed.mp4',
            };
          default:
            return null;
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      FlutterCockpit.initialize(
        const FlutterCockpitConfiguration(initialRouteName: '/'),
      );
      final rootKey = GlobalKey<FlutterCockpitRootState>();

      await tester.pumpWidget(
        FlutterCockpitRoot(
          key: rootKey,
          child: const MaterialApp(home: ColoredBox(color: Color(0xFF335577))),
        ),
      );
      await tester.pumpAndSettle();

      final binding = FlutterCockpit.binding;
      await tester.runAsync(() async {
        await rootKey.currentState!.startRecording(
          const CockpitRecordingRequest(
            purpose: CockpitRecordingPurpose.acceptance,
            name: 'dispose_push_test',
          ),
        );
        FlutterCockpit.dispose();
        final framesAfterDispose = appendedFrames;
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(appendedFrames, framesAfterDispose);
      });

      expect(stopCalls, 1);
      expect(binding.activeRecordingSession, isNull);
    },
  );

  testWidgets(
    'FlutterCockpitRoot returns a structured failure when no recording is active',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final channel = MethodChannel('dev.cockpit.flutter_cockpit/recording');
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'queryRecordingCapabilities':
            return <String, Object?>{
              'supportsNativeRecording': true,
              'preferredAcceptanceRecordingKind': 'nativeScreen',
              'recordingLimitations': <String>[],
            };
          default:
            fail('No platform call expected for ${call.method}.');
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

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

      final result = await rootKey.currentState!.stopRecording();
      expect(result.state, CockpitRecordingState.failed);
      expect(result.failureReason, 'recordingNotActive');
      expect(result.artifact, isNull);
    },
  );
}
