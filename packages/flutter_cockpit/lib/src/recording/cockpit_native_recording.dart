import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../model/cockpit_artifact_ref.dart';
import 'cockpit_recording_capabilities.dart';
import 'cockpit_recording_kind.dart';
import 'cockpit_recording_layer.dart';
import 'cockpit_recording_paths.dart';
import 'cockpit_recording_request.dart';
import 'cockpit_recording_result.dart';
import 'cockpit_recording_session.dart';
import 'cockpit_recording_state.dart';

class CockpitNativeRecording {
  const CockpitNativeRecording({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(_channelName);

  static const String _channelName = 'dev.cockpit.flutter_cockpit/recording';

  final MethodChannel _channel;

  Future<CockpitRecordingCapabilities> queryCapabilities() async {
    final payload = await _channel.invokeMethod<Object?>(
      'queryRecordingCapabilities',
    );
    if (payload is! Map<Object?, Object?>) {
      throw StateError('Recording capabilities returned an invalid payload.');
    }

    return CockpitRecordingCapabilities.fromJson(
      Map<String, Object?>.from(payload),
    );
  }

  Future<CockpitRecordingSession> startRecording({
    required CockpitRecordingRequest request,
  }) async {
    final started = await startRecordingWithFrameMode(request: request);
    return started.session;
  }

  /// Starts a recording session and reports whether the platform selected
  /// `flutterPush` frame streaming (used on macOS Metal/Impeller where native
  /// `NSView.cacheDisplay` returns blank frames).
  Future<({CockpitRecordingSession session, bool usesFlutterFramePush})>
  startRecordingWithFrameMode({
    required CockpitRecordingRequest request,
    bool supportsFlutterFramePush = false,
  }) async {
    final payload = await _channel
        .invokeMethod<Object?>('startRecording', <String, Object?>{
          'purpose': request.purpose.name,
          'name': request.name,
          'mode': request.mode.jsonValue,
          'layer': request.layer?.jsonValue,
          'allowFallback': request.allowFallback,
          'attachToStep': request.attachToStep,
          'relativePath': cockpitRecordingRelativePathFor(request),
          if (supportsFlutterFramePush) 'supportsFlutterFramePush': true,
        });
    if (payload is! Map<Object?, Object?>) {
      throw StateError('Start recording returned an invalid payload.');
    }

    final state = payload['state'] == null
        ? CockpitRecordingState.recording
        : CockpitRecordingState.fromJson(payload['state']);
    return (
      session: CockpitRecordingSession(request: request, state: state),
      usesFlutterFramePush: payload['frameMode'] == 'flutterPush',
    );
  }

  /// Sends one premultiplied RGBA8888 frame to a `flutterPush` native session.
  Future<bool> appendFrame({
    required Uint8List bytes,
    required int width,
    required int height,
    required int timestampMs,
  }) async {
    final payload = await _channel.invokeMethod<Object?>(
      'appendRecordingFrame',
      <String, Object?>{
        'bytes': bytes,
        'width': width,
        'height': height,
        'timestampMs': timestampMs,
      },
    );
    return payload == true;
  }

  /// Cancels a pending native recording consent/start request.
  ///
  /// Platforms without an interruptible pending request return `false`.
  /// The method is intentionally separate from [stopRecording], because a
  /// recording session does not exist until startup has completed.
  Future<bool> cancelStart() async {
    final Object? payload;
    try {
      payload = await _channel.invokeMethod<Object?>('cancelRecordingStart');
    } on MissingPluginException {
      return false;
    } on PlatformException catch (error) {
      if (error.code == 'unimplemented') {
        return false;
      }
      rethrow;
    }
    if (payload is bool) return payload;
    if (payload is Map<Object?, Object?>) {
      return payload['cancelled'] == true;
    }
    throw StateError('Cancel recording start returned an invalid payload.');
  }

  Future<CockpitRecordingResult> stopRecording({
    required CockpitRecordingSession session,
  }) async {
    final payload = await _channel
        .invokeMethod<Object?>('stopRecording', <String, Object?>{
          'purpose': session.request.purpose.name,
          'name': session.request.name,
          'relativePath': cockpitRecordingRelativePathFor(session.request),
        });
    if (payload is! Map<Object?, Object?>) {
      throw StateError('Stop recording returned an invalid payload.');
    }

    final state = CockpitRecordingState.fromJson(
      _requiredField<String>(payload, 'state'),
    );
    final rawBytes = _optionalField<Uint8List>(payload, 'bytes');
    final rawSourceFilePath = _optionalField<String>(payload, 'sourceFilePath');
    final completed = state == CockpitRecordingState.completed;
    final bytes = completed && rawBytes != null && rawBytes.isNotEmpty
        ? rawBytes
        : null;
    final sourceFilePath =
        completed &&
            rawSourceFilePath != null &&
            rawSourceFilePath.trim().isNotEmpty
        ? rawSourceFilePath
        : null;
    final hasUsableSource = bytes != null || sourceFilePath != null;
    final relativePath = cockpitRecordingRelativePathFor(session.request);

    return CockpitRecordingResult(
      state: state,
      purpose: session.request.purpose,
      recordingKind: _optionalField<String>(payload, 'recordingKind') == null
          ? CockpitRecordingKind.nativeScreen
          : CockpitRecordingKind.fromJson(payload['recordingKind']),
      requestedMode: session.request.mode,
      requestedLayer: session.request.layer,
      effectiveLayer: _optionalField<String>(payload, 'effectiveLayer') == null
          ? session.request.layer
          : CockpitRecordingLayer.fromJson(payload['effectiveLayer']),
      fallbackUsed: _optionalField<bool>(payload, 'fallbackUsed') ?? false,
      fallbackReason: _optionalField<String>(payload, 'fallbackReason'),
      artifact: completed && hasUsableSource
          ? CockpitArtifactRef(role: 'recording', relativePath: relativePath)
          : null,
      durationMs: _optionalField<int>(payload, 'durationMs'),
      bytes: bytes,
      sourceFilePath: sourceFilePath,
      failureReason: _optionalField<String>(payload, 'failureReason'),
    );
  }

  T _requiredField<T>(Map<Object?, Object?> payload, String name) {
    final value = payload[name];
    if (value is! T) {
      throw StateError('Stop recording returned an invalid $name field.');
    }
    return value;
  }

  T? _optionalField<T>(Map<Object?, Object?> payload, String name) {
    final value = payload[name];
    if (value == null) {
      return null;
    }
    if (value is! T) {
      throw StateError('Stop recording returned an invalid $name field.');
    }
    return value as T;
  }
}

typedef CockpitRecordingFrameSink =
    Future<bool> Function({
      required Uint8List bytes,
      required int width,
      required int height,
      required int timestampMs,
    });

/// Periodically rasterizes a [RenderRepaintBoundary] as RGBA8888 frames and
/// pushes them to a native recorder operating in `flutterPush` mode.
final class CockpitRecordingFramePump {
  CockpitRecordingFramePump({
    required GlobalKey repaintBoundaryKey,
    required CockpitRecordingFrameSink onFrame,
    Duration frameInterval = defaultFrameInterval,
    Duration stopTimeout = defaultStopTimeout,
    double pixelRatio = 1.0,
  }) : _repaintBoundaryKey = repaintBoundaryKey,
       _onFrame = onFrame,
       _frameInterval = frameInterval,
       _stopTimeout = stopTimeout,
       _pixelRatio = pixelRatio;

  static const Duration defaultFrameInterval = Duration(milliseconds: 80);
  static const Duration defaultStopTimeout = Duration(seconds: 3);

  final GlobalKey _repaintBoundaryKey;
  final CockpitRecordingFrameSink _onFrame;
  final Duration _frameInterval;
  final Duration _stopTimeout;
  final double _pixelRatio;

  final Stopwatch _stopwatch = Stopwatch();
  Timer? _timer;
  Future<void>? _inFlight;
  Future<void>? _stopFuture;
  bool _started = false;
  bool _stopped = false;
  bool _disposed = false;
  bool _capturing = false;
  int _lastTimestampMs = -1;
  int _acceptedFrameCount = 0;
  int _droppedFrameCount = 0;

  bool get isActive => _started && !_stopped && !_disposed;
  int get acceptedFrameCount => _acceptedFrameCount;
  int get droppedFrameCount => _droppedFrameCount;

  void start() {
    if (_started || _stopped || _disposed) {
      return;
    }
    _started = true;
    _stopwatch.start();
    if (_resolveReadyBoundary() != null) {
      unawaited(_captureFrame());
    } else {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!_stopped && !_disposed) {
          unawaited(_captureFrame());
        }
      });
    }
    _timer = Timer.periodic(_frameInterval, (_) {
      unawaited(_captureFrame());
    });
  }

  /// Stops periodic capture, waits for any in-flight frame, and attempts one
  /// final frame push before returning.
  Future<void> stop() {
    final existing = _stopFuture;
    if (existing != null) {
      return existing;
    }
    _stopped = true;
    _timer?.cancel();
    _timer = null;
    final future = _finishStop();
    _stopFuture = future;
    return future;
  }

  /// Immediately aborts capture and cancels the timer without pushing a final frame.
  void cancel() {
    _disposed = true;
    _stopped = true;
    _timer?.cancel();
    _timer = null;
    _stopwatch.stop();
  }

  Future<void> _finishStop() async {
    final inFlight = _inFlight;
    if (!_disposed && inFlight != null) {
      await inFlight.timeout(_stopTimeout, onTimeout: () {});
    }
    if (!_disposed && !_capturing) {
      await _captureFrame(
        allowWhileStopped: true,
      ).timeout(_stopTimeout, onTimeout: () {});
    }
    _stopwatch.stop();
  }

  RenderRepaintBoundary? _resolveReadyBoundary() {
    final renderObject = _repaintBoundaryKey.currentContext?.findRenderObject();
    if (renderObject is! RenderRepaintBoundary ||
        !renderObject.attached ||
        renderObject.debugNeedsPaint ||
        !renderObject.hasSize ||
        renderObject.size.isEmpty) {
      return null;
    }
    return renderObject;
  }

  Future<void> _captureFrame({bool allowWhileStopped = false}) {
    if (_disposed || (_stopped && !allowWhileStopped) || _capturing) {
      return Future<void>.value();
    }
    final boundary = _resolveReadyBoundary();
    if (boundary == null) {
      return Future<void>.value();
    }
    _capturing = true;
    late final Future<void> work;
    work = _encodeAndSendFrame(boundary).whenComplete(() {
      _capturing = false;
      if (identical(_inFlight, work)) {
        _inFlight = null;
      }
    });
    _inFlight = work;
    return work;
  }

  Future<void> _encodeAndSendFrame(RenderRepaintBoundary boundary) async {
    ui.Image? image;
    try {
      image = await boundary.toImage(pixelRatio: _pixelRatio);
      if (_disposed) {
        return;
      }
      final width = image.width;
      final height = image.height;
      if (width <= 0 || height <= 0) {
        return;
      }
      final byteData = await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      if (byteData == null || _disposed) {
        return;
      }
      final bytes = byteData.buffer.asUint8List(
        byteData.offsetInBytes,
        byteData.lengthInBytes,
      );
      if (bytes.isEmpty) {
        return;
      }
      var timestampMs = _stopwatch.elapsedMilliseconds;
      if (timestampMs <= _lastTimestampMs) {
        timestampMs = _lastTimestampMs + 1;
      }
      _lastTimestampMs = timestampMs;
      final accepted = await _onFrame(
        bytes: bytes,
        width: width,
        height: height,
        timestampMs: timestampMs,
      );
      if (accepted) {
        _acceptedFrameCount += 1;
      } else {
        _droppedFrameCount += 1;
      }
    } on MissingPluginException {
      cancel();
    } on PlatformException catch (error) {
      if (error.code == 'recordingNotActive') {
        cancel();
      } else if (!_disposed) {
        debugPrint(
          'flutter_cockpit recording frame push failed: '
          '${error.message ?? error.code}',
        );
      }
    } on Object catch (error) {
      if (!_disposed) {
        debugPrint('flutter_cockpit recording frame capture failed: $error');
      }
    } finally {
      image?.dispose();
    }
  }
}
