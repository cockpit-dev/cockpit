import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cockpit/flutter_cockpit.dart';
import 'package:flutter_cockpit/src/recording/cockpit_native_recording.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channelName = 'dev.cockpit.flutter_cockpit/recording';

  Future<CockpitRecordingResult> stopRecordingWithPayload(
    Map<String, Object?> payload,
  ) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel(channelName);
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'stopRecording');
      return payload;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    const request = CockpitRecordingRequest(
      purpose: CockpitRecordingPurpose.acceptance,
      name: 'payload-contract',
    );
    return const CockpitNativeRecording(channel: channel).stopRecording(
      session: const CockpitRecordingSession(
        request: request,
        state: CockpitRecordingState.recording,
      ),
    );
  }

  test('queryCapabilities parses the native capability payload', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel(channelName);
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'queryRecordingCapabilities');
      return <String, Object?>{
        'supportsNativeRecording': true,
        'preferredAcceptanceRecordingKind': 'nativeScreen',
        'supportedLayers': <String>['app-window', 'system'],
        'preferredLayer': 'system',
        'recordingLimitations': <String>['duration limited'],
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final capabilities = await const CockpitNativeRecording(
      channel: channel,
    ).queryCapabilities();

    expect(capabilities.supportsNativeRecording, isTrue);
    expect(
      capabilities.preferredAcceptanceRecordingKind,
      CockpitRecordingKind.nativeScreen,
    );
    expect(capabilities.supportedLayers, <CockpitRecordingLayer>[
      CockpitRecordingLayer.appWindow,
      CockpitRecordingLayer.system,
    ]);
    expect(capabilities.preferredLayer, CockpitRecordingLayer.system);
    expect(capabilities.recordingLimitations, <String>['duration limited']);
  });

  test('queryCapabilities rejects non-map payloads', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel(channelName);
    messenger.setMockMethodCallHandler(channel, (call) async => 'invalid');
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await expectLater(
      const CockpitNativeRecording(channel: channel).queryCapabilities(),
      throwsStateError,
    );
  });

  test('startRecording sends the request payload and reads state', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel(channelName);
    Map<Object?, Object?>? sentArguments;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'startRecording');
      sentArguments = call.arguments as Map<Object?, Object?>;
      return <String, Object?>{'state': 'recording'};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    const request = CockpitRecordingRequest(
      purpose: CockpitRecordingPurpose.acceptance,
      name: 'checkout-flow',
      mode: CockpitRecordingMode.native,
      layer: CockpitRecordingLayer.system,
    );
    final session = await const CockpitNativeRecording(
      channel: channel,
    ).startRecording(request: request);

    expect(session.state, CockpitRecordingState.recording);
    expect(session.request, request);
    expect(sentArguments?['purpose'], 'acceptance');
    expect(sentArguments?['name'], 'checkout-flow');
    expect(sentArguments?['mode'], 'native');
    expect(sentArguments?['layer'], 'system');
    expect(sentArguments?['relativePath'], isA<String>());
  });

  test('cancelStart forwards the native cancellation request', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel(channelName);
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'cancelRecordingStart');
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final cancelled = await const CockpitNativeRecording(
      channel: channel,
    ).cancelStart();

    expect(cancelled, isTrue);
  });

  test(
    'cancelStart returns false when platform reports unimplemented',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel(channelName);
      messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'unimplemented');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      expect(
        await const CockpitNativeRecording(channel: channel).cancelStart(),
        isFalse,
      );
    },
  );

  test('cancelStart returns false when plugin is missing', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel(channelName);
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw MissingPluginException();
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    expect(
      await const CockpitNativeRecording(channel: channel).cancelStart(),
      isFalse,
    );
  });

  test('cancelStart rethrows unexpected PlatformException codes', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel(channelName);
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'permissionDenied', message: 'denied');
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await expectLater(
      const CockpitNativeRecording(channel: channel).cancelStart(),
      throwsA(
        isA<PlatformException>().having(
          (error) => error.code,
          'code',
          'permissionDenied',
        ),
      ),
    );
  });

  test('stopRecording parses a completed recording payload', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel(channelName);
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'stopRecording');
      return <String, Object?>{
        'state': 'completed',
        'recordingKind': 'nativeScreen',
        'effectiveLayer': 'system',
        'durationMs': 5200,
        'sourceFilePath': '/tmp/recording.mp4',
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    const request = CockpitRecordingRequest(
      purpose: CockpitRecordingPurpose.acceptance,
      name: 'checkout-flow',
    );
    final result = await const CockpitNativeRecording(channel: channel)
        .stopRecording(
          session: const CockpitRecordingSession(
            request: request,
            state: CockpitRecordingState.recording,
          ),
        );

    expect(result.state, CockpitRecordingState.completed);
    expect(result.recordingKind, CockpitRecordingKind.nativeScreen);
    expect(result.effectiveLayer, CockpitRecordingLayer.system);
    expect(result.durationMs, 5200);
    expect(result.sourceFilePath, '/tmp/recording.mp4');
    expect(result.artifact, isNotNull);
    expect(result.artifact!.role, 'recording');
  });

  test('stopRecording surfaces native failure payloads', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel(channelName);
    messenger.setMockMethodCallHandler(channel, (call) async {
      return <String, Object?>{
        'state': 'failed',
        'recordingKind': 'nativeScreen',
        'failureReason': 'recordingNotActive',
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    const request = CockpitRecordingRequest(
      purpose: CockpitRecordingPurpose.acceptance,
      name: 'checkout-flow',
    );
    final result = await const CockpitNativeRecording(channel: channel)
        .stopRecording(
          session: const CockpitRecordingSession(
            request: request,
            state: CockpitRecordingState.recording,
          ),
        );

    expect(result.state, CockpitRecordingState.failed);
    expect(result.failureReason, 'recordingNotActive');
    expect(result.artifact, isNull);
  });

  test('stopRecording rejects non-Uint8List recording bytes', () async {
    await expectLater(
      stopRecordingWithPayload(<String, Object?>{
        'state': 'completed',
        'bytes': <int>[1, 2, 3],
      }),
      throwsStateError,
    );
  });

  test('stopRecording does not expose empty recording bytes', () async {
    final result = await stopRecordingWithPayload(<String, Object?>{
      'state': 'completed',
      'bytes': Uint8List(0),
    });

    expect(result.state, CockpitRecordingState.completed);
    expect(result.bytes, isNull);
    expect(result.artifact, isNull);
  });

  test('completed stop without a usable source has no artifact', () async {
    final result = await stopRecordingWithPayload(<String, Object?>{
      'state': 'completed',
    });

    expect(result.state, CockpitRecordingState.completed);
    expect(result.artifact, isNull);
    expect(result.bytes, isNull);
    expect(result.sourceFilePath, isNull);
  });

  test('completed stop rejects a whitespace-only source path', () async {
    final result = await stopRecordingWithPayload(<String, Object?>{
      'state': 'completed',
      'sourceFilePath': '   \n',
    });

    expect(result.state, CockpitRecordingState.completed);
    expect(result.artifact, isNull);
    expect(result.sourceFilePath, isNull);
  });

  test('failed stop discards stale artifact sources', () async {
    final result = await stopRecordingWithPayload(<String, Object?>{
      'state': 'failed',
      'recordingKind': 'nativeScreen',
      'effectiveLayer': 'system',
      'fallbackUsed': true,
      'fallbackReason': 'native recorder stopped unexpectedly',
      'durationMs': 640,
      'failureReason': 'writeFailed',
      'bytes': Uint8List.fromList(<int>[1, 2, 3]),
      'sourceFilePath': '/tmp/stale-recording.mp4',
    });

    expect(result.state, CockpitRecordingState.failed);
    expect(result.failureReason, 'writeFailed');
    expect(result.durationMs, 640);
    expect(result.fallbackUsed, isTrue);
    expect(result.fallbackReason, 'native recorder stopped unexpectedly');
    expect(result.artifact, isNull);
    expect(result.bytes, isNull);
    expect(result.sourceFilePath, isNull);
  });

  test(
    'startRecordingWithFrameMode negotiates flutterPush only when requested',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel(channelName);
      final calls = <Map<Object?, Object?>>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'startRecording');
        calls.add(call.arguments as Map<Object?, Object?>);
        return <String, Object?>{
          'state': 'recording',
          'frameMode': 'flutterPush',
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      const request = CockpitRecordingRequest(
        purpose: CockpitRecordingPurpose.acceptance,
        name: 'macos-push',
      );
      const recording = CockpitNativeRecording(channel: channel);

      final withoutPush = await recording.startRecordingWithFrameMode(
        request: request,
      );
      final withPush = await recording.startRecordingWithFrameMode(
        request: request,
        supportsFlutterFramePush: true,
      );

      expect(calls[0].containsKey('supportsFlutterFramePush'), isFalse);
      expect(calls[1]['supportsFlutterFramePush'], isTrue);
      expect(withoutPush.usesFlutterFramePush, isTrue);
      expect(withPush.usesFlutterFramePush, isTrue);
      expect(withPush.session.state, CockpitRecordingState.recording);
    },
  );

  test('appendFrame sends RGBA frame payload and returns acceptance', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel(channelName);
    Map<Object?, Object?>? sent;
    var response = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'appendRecordingFrame');
      sent = call.arguments as Map<Object?, Object?>;
      return response;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    const recording = CockpitNativeRecording(channel: channel);
    final frameBytes = Uint8List.fromList(<int>[255, 0, 0, 255]);

    expect(
      await recording.appendFrame(
        bytes: frameBytes,
        width: 1,
        height: 1,
        timestampMs: 42,
      ),
      isTrue,
    );
    expect(sent?['bytes'], frameBytes);
    expect(sent?['width'], 1);
    expect(sent?['height'], 1);
    expect(sent?['timestampMs'], 42);

    response = false;
    expect(
      await recording.appendFrame(
        bytes: frameBytes,
        width: 1,
        height: 1,
        timestampMs: 84,
      ),
      isFalse,
    );
  });

  testWidgets(
    'CockpitRecordingFramePump captures initial, periodic, and final frames',
    (tester) async {
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: RepaintBoundary(
              key: boundaryKey,
              child: const ColoredBox(
                color: Color(0xFF112233),
                child: SizedBox(width: 24, height: 16),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final frames = <({Uint8List bytes, int width, int height, int ts})>[];
      final pump = CockpitRecordingFramePump(
        repaintBoundaryKey: boundaryKey,
        frameInterval: const Duration(milliseconds: 25),
        onFrame:
            ({
              required Uint8List bytes,
              required int width,
              required int height,
              required int timestampMs,
            }) async {
              frames.add((
                bytes: bytes,
                width: width,
                height: height,
                ts: timestampMs,
              ));
              return true;
            },
      );
      addTearDown(pump.cancel);

      await tester.runAsync(() async {
        pump.start();
        await Future<void>.delayed(const Duration(milliseconds: 90));
        await pump.stop();
        final countAfterStop = frames.length;
        await Future<void>.delayed(const Duration(milliseconds: 60));
        expect(frames.length, countAfterStop);
      });

      expect(pump.isActive, isFalse);
      expect(frames.length, greaterThanOrEqualTo(3));
      for (var index = 0; index < frames.length; index += 1) {
        final frame = frames[index];
        expect(frame.width, 24);
        expect(frame.height, 16);
        expect(frame.bytes.length, 24 * 16 * 4);
        // Verify real non-zero painted RGBA pixels were captured (alpha > 0).
        expect(frame.bytes[3], 255);
        if (index > 0) {
          expect(frame.ts, greaterThan(frames[index - 1].ts));
        }
      }
    },
  );

  testWidgets(
    'CockpitRecordingFramePump skips overlapping captures and flushes on stop',
    (tester) async {
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: RepaintBoundary(
              key: boundaryKey,
              child: const ColoredBox(
                color: Color(0xFF44AA55),
                child: SizedBox(width: 12, height: 12),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final firstFrameGate = Completer<bool>.sync();
      final firstFrameStarted = Completer<void>.sync();
      var calls = 0;
      final pump = CockpitRecordingFramePump(
        repaintBoundaryKey: boundaryKey,
        frameInterval: const Duration(milliseconds: 15),
        onFrame:
            ({
              required Uint8List bytes,
              required int width,
              required int height,
              required int timestampMs,
            }) {
              calls += 1;
              if (calls == 1) {
                firstFrameStarted.complete();
                return firstFrameGate.future;
              }
              return Future<bool>.value(true);
            },
      );
      addTearDown(pump.cancel);

      await tester.runAsync(() async {
        pump.start();
        await firstFrameStarted.future.timeout(const Duration(seconds: 2));
        // Several intervals elapse while frame 1 is still in flight.
        await Future<void>.delayed(const Duration(milliseconds: 70));
        expect(calls, 1);

        final stopFuture = pump.stop();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(calls, 1);

        firstFrameGate.complete(true);
        await stopFuture.timeout(const Duration(seconds: 2));
        // Exactly one final frame is flushed after the in-flight frame settles.
        expect(calls, 2);

        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(calls, 2);
      });
    },
  );

  testWidgets(
    'CockpitRecordingFramePump cancels cleanly without sending a final frame',
    (tester) async {
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: RepaintBoundary(
              key: boundaryKey,
              child: const ColoredBox(
                color: Color(0xFF883322),
                child: SizedBox(width: 10, height: 10),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final gate = Completer<bool>.sync();
      final started = Completer<void>.sync();
      var calls = 0;
      final pump = CockpitRecordingFramePump(
        repaintBoundaryKey: boundaryKey,
        frameInterval: const Duration(milliseconds: 15),
        onFrame:
            ({
              required Uint8List bytes,
              required int width,
              required int height,
              required int timestampMs,
            }) {
              calls += 1;
              if (!started.isCompleted) started.complete();
              return gate.future;
            },
      );

      await tester.runAsync(() async {
        pump.start();
        await started.future;
        pump.cancel();
        gate.complete(true);
        await pump.stop();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });

      expect(pump.isActive, isFalse);
      expect(calls, 1);
    },
  );

  testWidgets(
    'CockpitRecordingFramePump stops ticking when native session is inactive',
    (tester) async {
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: RepaintBoundary(
              key: boundaryKey,
              child: const ColoredBox(
                color: Color(0xFF0055FF),
                child: SizedBox(width: 8, height: 8),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      var calls = 0;
      final pump = CockpitRecordingFramePump(
        repaintBoundaryKey: boundaryKey,
        frameInterval: const Duration(milliseconds: 15),
        onFrame:
            ({
              required Uint8List bytes,
              required int width,
              required int height,
              required int timestampMs,
            }) async {
              calls += 1;
              throw PlatformException(code: 'recordingNotActive');
            },
      );
      addTearDown(pump.cancel);

      await tester.runAsync(() async {
        pump.start();
        await Future<void>.delayed(const Duration(milliseconds: 70));
      });

      expect(pump.isActive, isFalse);
      expect(calls, 1);
    },
  );

  testWidgets(
    'CockpitRecordingFramePump tracks accepted and dropped frame counts',
    (tester) async {
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: RepaintBoundary(
              key: boundaryKey,
              child: const ColoredBox(
                color: Color(0xFF00AA88),
                child: SizedBox(width: 8, height: 8),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      var calls = 0;
      final pump = CockpitRecordingFramePump(
        repaintBoundaryKey: boundaryKey,
        frameInterval: const Duration(milliseconds: 100),
        onFrame:
            ({
              required Uint8List bytes,
              required int width,
              required int height,
              required int timestampMs,
            }) async {
              calls += 1;
              return calls.isOdd;
            },
      );
      addTearDown(pump.cancel);

      await tester.runAsync(() async {
        pump.start();
        await Future<void>.delayed(const Duration(milliseconds: 140));
        await pump.stop();
      });

      expect(calls, greaterThanOrEqualTo(2));
      expect(pump.acceptedFrameCount + pump.droppedFrameCount, calls);
      expect(pump.acceptedFrameCount, greaterThanOrEqualTo(1));
      expect(pump.droppedFrameCount, greaterThanOrEqualTo(1));
    },
  );
}
