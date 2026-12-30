import 'package:flutter/material.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'view capture finishes when the in-flight frame never completes',
    (tester) async {
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: RepaintBoundary(
            key: boundaryKey,
            child: const SizedBox(width: 32, height: 32),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Reproduces the wedged engine measured live: a frame begins but its
      // draw phase never runs, so `endOfFrame` completes on no future frame.
      // runAsync gives the bounded wait real time to elapse; the unbounded
      // await of the old capture parked here forever.
      final shot = await tester.runAsync(() async {
        final binding = tester.binding;
        binding.handleBeginFrame(binding.currentSystemFrameTimeStamp);
        final captured = await const FlutterViewCapture().capture(
          repaintBoundaryKey: boundaryKey,
          request: const CockpitScreenshotRequest(
            reason: CockpitScreenshotReason.afterAction,
            name: 'wedged-frame',
          ),
          snapshot: CockpitSnapshot(
            routeName: '/wedged',
            degradationReason: 'sourceDegraded',
          ),
        );
        binding.handleDrawFrame();
        return captured;
      });

      expect(shot, isNotNull);
      expect(shot!.bytes, isNotEmpty);
      expect(shot.degradationReason, 'frameTimeout');
      expect(shot.snapshot?.degradationReason, 'sourceDegraded; frameTimeout');
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  testWidgets('view capture records platform view exclusion as degradation', (
    tester,
  ) async {
    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: RepaintBoundary(
          key: boundaryKey,
          child: const SizedBox(width: 32, height: 32),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final shot = await tester.runAsync(() {
      return const FlutterViewCapture().capture(
        repaintBoundaryKey: boundaryKey,
        request: const CockpitScreenshotRequest(
          reason: CockpitScreenshotReason.afterAction,
          name: 'platform-view-excluded',
        ),
        platformViewExcluded: true,
      );
    });

    expect(shot, isNotNull);
    expect(shot!.bytes, isNotEmpty);
    expect(shot.degradationReason, 'platformViewExcluded');
  });

  testWidgets(
    'view capture merges frame timeout with platform view exclusion',
    (tester) async {
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: RepaintBoundary(
            key: boundaryKey,
            child: const SizedBox(width: 32, height: 32),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final shot = await tester.runAsync(() async {
        final binding = tester.binding;
        binding.handleBeginFrame(binding.currentSystemFrameTimeStamp);
        final captured = await const FlutterViewCapture().capture(
          repaintBoundaryKey: boundaryKey,
          request: const CockpitScreenshotRequest(
            reason: CockpitScreenshotReason.afterAction,
            name: 'wedged-frame-platform-view',
          ),
          platformViewExcluded: true,
        );
        binding.handleDrawFrame();
        return captured;
      });

      expect(shot, isNotNull);
      expect(shot!.degradationReason, 'frameTimeout; platformViewExcluded');
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  testWidgets(
    'view capture throws fallback exception when boundary still needs paint after timeout',
    (tester) async {
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: RepaintBoundary(
            key: boundaryKey,
            child: const SizedBox(width: 32, height: 32),
          ),
        ),
      );
      await tester.pumpAndSettle();

      Object? caught;
      await tester.runAsync(() async {
        final binding = tester.binding;
        final boundary = boundaryKey.currentContext!.findRenderObject()!;
        boundary.markNeedsPaint();
        binding.handleBeginFrame(binding.currentSystemFrameTimeStamp);
        try {
          await const FlutterViewCapture().capture(
            repaintBoundaryKey: boundaryKey,
            request: const CockpitScreenshotRequest(
              reason: CockpitScreenshotReason.afterAction,
              name: 'needs-paint-timeout',
            ),
            frameWaitTimeout: const Duration(milliseconds: 20),
          );
        } on Object catch (error) {
          caught = error;
        } finally {
          binding.handleDrawFrame();
        }
      });

      expect(caught, isA<CockpitCaptureFallbackException>());
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );
}
