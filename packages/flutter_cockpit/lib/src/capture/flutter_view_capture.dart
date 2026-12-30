import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../control/cockpit_screenshot_request.dart';
import '../model/cockpit_artifact_ref.dart';
import '../runtime/cockpit_pending_frame_waiter.dart';
import '../runtime/cockpit_snapshot.dart';
import 'cockpit_capture_fallback_exception.dart';
import 'cockpit_captured_screenshot.dart';
import 'cockpit_capture_paths.dart';

/// Degradation reason recorded when the caller confirmed the layer tree
/// contains a platform view: `RenderRepaintBoundary.toImage` cannot rasterize
/// native content, so the captured image silently excludes it.
const String cockpitPlatformViewExcludedDegradationReason =
    'platformViewExcluded';

final class FlutterViewCapture {
  const FlutterViewCapture();

  Future<CockpitCapturedScreenshot> capture({
    required GlobalKey repaintBoundaryKey,
    required CockpitScreenshotRequest request,
    CockpitSnapshot? snapshot,
    double pixelRatio = 1.0,
    ui.Rect? cropRect,
    bool platformViewExcluded = false,
    Duration frameWaitTimeout = const Duration(milliseconds: 250),
  }) async {
    final binding = WidgetsBinding.instance;
    final frameWait = await waitForPendingCockpitFrame(
      phase: binding.schedulerPhase,
      hasScheduledFrame: binding.hasScheduledFrame,
      waitForEndOfFrame: () => binding.endOfFrame,
      timeout: frameWaitTimeout,
    );
    var degradationReason = frameWait == CockpitPendingFrameWaitResult.timedOut
        ? cockpitFrameTimeoutDegradationReason
        : null;
    if (platformViewExcluded) {
      degradationReason = _mergeDegradationReasons(
        degradationReason,
        cockpitPlatformViewExcludedDegradationReason,
      );
    }

    var boundary = _resolveRepaintBoundary(repaintBoundaryKey);
    if (boundary.debugNeedsPaint &&
        frameWait != CockpitPendingFrameWaitResult.timedOut) {
      if (binding.schedulerPhase == SchedulerPhase.idle &&
          !binding.hasScheduledFrame) {
        binding.scheduleFrame();
      }
      final retryWait = await waitForPendingCockpitFrame(
        phase: binding.schedulerPhase,
        hasScheduledFrame: true,
        waitForEndOfFrame: () => binding.endOfFrame,
        timeout: frameWaitTimeout,
      );
      if (retryWait == CockpitPendingFrameWaitResult.timedOut) {
        degradationReason = _mergeDegradationReasons(
          degradationReason,
          cockpitFrameTimeoutDegradationReason,
        );
      }
      boundary = _resolveRepaintBoundary(repaintBoundaryKey);
    }

    if (boundary.debugNeedsPaint) {
      final error = StateError(
        'CockpitSurface capture boundary still needs paint after waiting for a frame.',
      );
      final stackTrace = StackTrace.current;
      throw CockpitCaptureFallbackException(
        primaryError: error,
        primaryStackTrace: stackTrace,
        fallbackError: error,
        fallbackStackTrace: stackTrace,
      );
    }

    var image = await boundary.toImage(pixelRatio: pixelRatio);
    ByteData byteData;
    try {
      if (cropRect != null) {
        final left = (cropRect.left * pixelRatio).floor().clamp(0, image.width);
        final top = (cropRect.top * pixelRatio).floor().clamp(0, image.height);
        final right = (cropRect.right * pixelRatio).ceil().clamp(
          left,
          image.width,
        );
        final bottom = (cropRect.bottom * pixelRatio).ceil().clamp(
          top,
          image.height,
        );
        final width = right - left;
        final height = bottom - top;
        if (width == 0 || height == 0) {
          throw StateError('Screenshot crop region is empty.');
        }
        final recorder = ui.PictureRecorder();
        final canvas = ui.Canvas(recorder);
        canvas.drawImageRect(
          image,
          ui.Rect.fromLTWH(
            left.toDouble(),
            top.toDouble(),
            width.toDouble(),
            height.toDouble(),
          ),
          ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
          ui.Paint(),
        );
        final picture = recorder.endRecording();
        final ui.Image cropped;
        try {
          cropped = await picture.toImage(width, height);
        } finally {
          picture.dispose();
        }
        image.dispose();
        image = cropped;
      }
      final encoded = await image.toByteData(format: ui.ImageByteFormat.png);
      if (encoded == null) {
        throw StateError('Failed to encode CockpitSurface capture as PNG.');
      }
      byteData = encoded;
    } finally {
      image.dispose();
    }

    final bytes = byteData.buffer.asUint8List(
      byteData.offsetInBytes,
      byteData.lengthInBytes,
    );
    if (bytes.isEmpty) {
      throw StateError('CockpitSurface capture encoded an empty PNG.');
    }

    return CockpitCapturedScreenshot(
      artifact: CockpitArtifactRef(
        role: 'screenshot',
        relativePath: cockpitScreenshotRelativePathFor(request),
      ),
      bytes: bytes,
      snapshot: degradationReason == null
          ? snapshot
          : snapshot?.copyWith(
              degradationReason: _mergeDegradationReasons(
                snapshot.degradationReason,
                degradationReason,
              ),
            ),
      degradationReason: degradationReason,
    );
  }

  RenderRepaintBoundary _resolveRepaintBoundary(GlobalKey repaintBoundaryKey) {
    final context = repaintBoundaryKey.currentContext;
    if (context == null) {
      throw StateError('CockpitSurface capture boundary is not mounted.');
    }

    final boundary = context.findRenderObject();
    if (boundary is! RenderRepaintBoundary || !boundary.attached) {
      throw StateError(
        'CockpitSurface capture boundary is not a RepaintBoundary.',
      );
    }
    return boundary;
  }

  String _mergeDegradationReasons(String? primary, String secondary) {
    if (primary == null || primary.isEmpty || primary == secondary) {
      return secondary;
    }
    return '$primary; $secondary';
  }
}
