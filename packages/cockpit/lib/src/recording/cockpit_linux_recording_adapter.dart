import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';

import '../platform/linux/cockpit_linux_window_target.dart';
import 'cockpit_host_recording_adapter.dart';

final class CockpitLinuxDisplayConfig {
  const CockpitLinuxDisplayConfig({
    required this.display,
    required this.captureSize,
  });

  final String display;
  final String captureSize;
}

typedef CockpitLinuxDisplayConfigResolver =
    Future<CockpitLinuxDisplayConfig> Function();

final class CockpitLinuxRecordingAdapter
    implements CockpitHostRecordingAdapter {
  CockpitLinuxRecordingAdapter({
    required String appId,
    int? processId,
    String ffmpegExecutable = 'ffmpeg',
    String? windowActivatorExecutable = 'wmctrl',
    CockpitRecordingProcessStarter processStarter =
        cockpitStartDetachedRecordingProcess,
    CockpitRecordingProcessRunner? processRunner,
    CockpitRecordingProcessRunner? ffprobeProcessRunner,
    CockpitRecordingTempFileFactory tempFileFactory =
        cockpitCreateRecordingTempFile,
    CockpitLinuxDisplayConfigResolver? displayConfigResolver,
    CockpitLinuxWindowTargetResolver windowTargetResolver =
        cockpitResolveLinuxWindowTarget,
    Duration startupTimeout = const Duration(seconds: 12),
    Duration commandTimeout = cockpitDefaultRecordingCommandTimeout,
    Duration startupEvidenceTimeout = const Duration(seconds: 2),
    Duration stopTimeout = const Duration(seconds: 10),
    Duration finalizationPollInterval = const Duration(milliseconds: 100),
    Duration activationSettleDelay = const Duration(milliseconds: 250),
    CockpitPidSignalSender pidSignalSender = Process.killPid,
    CockpitPidLivenessChecker pidLivenessChecker =
        cockpitDefaultPidLivenessChecker,
  }) : _appId = appId,
       _processId = processId,
       _ffmpegExecutable = ffmpegExecutable,
       _windowActivatorExecutable = windowActivatorExecutable,
       _processStarter = processStarter,
       _processRunner = processRunner,
       _ffprobeProcessRunner = ffprobeProcessRunner ?? processRunner,
       _tempFileFactory = tempFileFactory,
       _displayConfigResolver =
           displayConfigResolver ?? (() => resolveDisplayConfig(processRunner)),
       _windowTargetResolver = windowTargetResolver,
       _startupTimeout = startupTimeout,
       _commandTimeout = commandTimeout,
       _startupEvidenceTimeout = startupEvidenceTimeout,
       _stopTimeout = stopTimeout,
       _finalizationPollInterval = finalizationPollInterval,
       _activationSettleDelay = activationSettleDelay,
       _pidSignalSender = pidSignalSender,
       _pidLivenessChecker = pidLivenessChecker;

  final String _appId;
  final int? _processId;
  final String _ffmpegExecutable;
  final String? _windowActivatorExecutable;
  final CockpitRecordingProcessStarter _processStarter;
  final CockpitRecordingProcessRunner? _processRunner;
  final CockpitRecordingProcessRunner? _ffprobeProcessRunner;
  final CockpitRecordingTempFileFactory _tempFileFactory;
  final CockpitLinuxDisplayConfigResolver _displayConfigResolver;
  final CockpitLinuxWindowTargetResolver _windowTargetResolver;
  final Duration _startupTimeout;
  final Duration _commandTimeout;
  final Duration _startupEvidenceTimeout;
  final Duration _stopTimeout;
  final Duration _finalizationPollInterval;
  final Duration _activationSettleDelay;
  final CockpitPidSignalSender _pidSignalSender;
  final CockpitPidLivenessChecker _pidLivenessChecker;

  Process? _process;
  CockpitRecordingRequest? _request;
  File? _outputFile;
  StreamSubscription<List<int>>? _stdoutSubscription;
  StreamSubscription<String>? _stderrSubscription;
  List<String>? _recentStderrLines;
  Stopwatch? _stopwatch;
  DateTime? _startedAt;

  String get _sessionCacheKey => 'linux:${_processId ?? _appId}';

  @override
  Future<CockpitRecordingSession> startRecording(
    CockpitRecordingRequest request,
  ) async {
    if (_process != null || await _restoreableSessionExists()) {
      throw StateError('A Linux recording is already active.');
    }

    final windowTarget = await _tryResolveWindowTarget();
    await _bestEffortActivateApp(windowTarget);
    final displayConfig = await _displayConfigResolver();

    final outputFile = await _tempFileFactory(
      cockpitRecordingFileName(request.name),
    );
    outputFile.parent.createSync(recursive: true);
    if (outputFile.existsSync()) {
      outputFile.deleteSync();
    }

    final process = await _processStarter(_ffmpegExecutable, <String>[
      '-y',
      '-nostats',
      '-loglevel',
      'info',
      '-f',
      'x11grab',
      '-framerate',
      '30',
      '-draw_mouse',
      '1',
      if (windowTarget != null) ...<String>[
        '-window_id',
        windowTarget.windowId,
        '-video_size',
        '${windowTarget.width}x${windowTarget.height}',
      ] else ...<String>['-video_size', displayConfig.captureSize],
      '-i',
      windowTarget == null
          ? '${displayConfig.display}+0,0'
          : displayConfig.display,
      '-vf',
      'scale=trunc(iw/2)*2:trunc(ih/2)*2,format=yuv420p',
      '-c:v',
      'libx264',
      '-movflags',
      '+faststart',
      outputFile.path,
    ]);

    final stdoutSubscription = process.stdout.listen((_) {});

    final recentStderrLines = <String>[];
    final stderrSubscription = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen((line) {
          _appendRecentStderrLine(recentStderrLines, line);
        });

    final startedAt = DateTime.now().toUtc();
    try {
      final started = await _waitForDetachedStartup(
        pid: process.pid,
        outputFile: outputFile,
        recentStderrLines: recentStderrLines,
      );
      if (!started) {
        throw StateError(_buildStartupFailureMessage(recentStderrLines));
      }

      final stderrLogFile = cockpitHostRecordingSessionPaths(
        _sessionCacheKey,
      ).stderrLogFile;
      cockpitValidateHostRecordingSessionFile(stderrLogFile, forWrite: true);
      await stderrLogFile.parent.create(recursive: true);
      await stderrLogFile.writeAsString(
        recentStderrLines.isEmpty ? '' : '${recentStderrLines.join('\n')}\n',
        flush: true,
      );
      await cockpitPersistHostRecordingSession(
        _sessionCacheKey,
        CockpitHostRecordingPersistedSession(
          pid: process.pid,
          request: request,
          outputFilePath: outputFile.path,
          startedAt: startedAt,
          stderrLogPath: stderrLogFile.path,
        ),
      );
    } on Object {
      await cockpitReleaseRecordingProcessStreams(
        stdoutSubscription: stdoutSubscription,
        stderrSubscription: stderrSubscription,
      );
      await cockpitKillRecordingProcess(process);
      cockpitClearActiveHostRecordingSession(_sessionCacheKey);
      rethrow;
    }

    _process = process;
    _request = request;
    _outputFile = outputFile;
    _stdoutSubscription = stdoutSubscription;
    _stderrSubscription = stderrSubscription;
    _recentStderrLines = recentStderrLines;
    _stopwatch = Stopwatch()..start();
    _startedAt = startedAt;
    cockpitStoreActiveHostRecordingSession(
      _sessionCacheKey,
      CockpitHostRecordingRuntimeSession(
        process: process,
        request: request,
        outputFile: outputFile,
        stdoutSubscription: stdoutSubscription,
        stderrSubscription: stderrSubscription,
        stopwatch: _stopwatch,
        startedAt: startedAt,
        recentStderrLines: recentStderrLines,
      ),
    );

    return CockpitRecordingSession(
      request: request,
      state: CockpitRecordingState.recording,
    );
  }

  @override
  Future<CockpitRecordingResult> stopRecording() async {
    final session = _currentSessionState;
    if (session == null) {
      final persistedSession = cockpitReadPersistedHostRecordingSession(
        _sessionCacheKey,
      );
      if (persistedSession == null) {
        throw StateError('No active Linux recording session exists.');
      }
      return _stopPersistedRecording(persistedSession);
    }
    final process = session.process;
    final request = session.request;
    final outputFile = session.outputFile;
    final stopwatch = session.stopwatch;

    try {
      final didStopGracefully = await _requestGracefulStop(process);
      final didStopAfterSignal =
          didStopGracefully || await _requestPidSignalStop(process.pid);
      if (!didStopAfterSignal) {
        return CockpitRecordingResult(
          state: CockpitRecordingState.failed,
          purpose: request.purpose,
          recordingKind: CockpitRecordingKind.nativeScreen,
          failureReason: _withRecentStderr(
            'Linux recording did not stop after SIGINT, SIGTERM, and SIGKILL.',
            session.recentStderrLines,
          ),
        );
      }

      final hasOutput = await cockpitWaitForNonEmptyFile(
        outputFile,
        timeout: _stopTimeout,
        pollInterval: _finalizationPollInterval,
      );
      if (!hasOutput) {
        return CockpitRecordingResult(
          state: CockpitRecordingState.failed,
          purpose: request.purpose,
          recordingKind: CockpitRecordingKind.nativeScreen,
          failureReason: _withRecentStderr(
            'Linux recording output file was missing or empty.',
            session.recentStderrLines,
          ),
        );
      }
      final finalized = await _waitForFinalizedOutput(outputFile);
      if (!finalized) {
        return CockpitRecordingResult(
          state: CockpitRecordingState.failed,
          purpose: request.purpose,
          recordingKind: CockpitRecordingKind.nativeScreen,
          failureReason: _withRecentStderr(
            'Linux recording output did not finalize to a stable duration.',
            session.recentStderrLines,
          ),
        );
      }

      stopwatch?.stop();
      cockpitClearPersistedHostRecordingSession(_sessionCacheKey);
      return CockpitRecordingResult(
        state: CockpitRecordingState.completed,
        purpose: request.purpose,
        recordingKind: CockpitRecordingKind.nativeScreen,
        artifact: cockpitRecordingArtifactForName(request.name),
        durationMs: stopwatch?.elapsedMilliseconds ?? _durationMs(session),
        sourceFilePath: outputFile.path,
      );
    } on TimeoutException {
      await cockpitKillRecordingProcess(process, waitTimeout: _stopTimeout);
      return CockpitRecordingResult(
        state: CockpitRecordingState.failed,
        purpose: request.purpose,
        recordingKind: CockpitRecordingKind.nativeScreen,
        failureReason: _withRecentStderr(
          'Linux recording did not stop before timeout.',
          session.recentStderrLines,
        ),
      );
    } finally {
      await cockpitReleaseRecordingProcessStreams(
        stdoutSubscription: session.stdoutSubscription,
        stderrSubscription: session.stderrSubscription,
      );
      cockpitClearActiveHostRecordingSession(_sessionCacheKey);
      cockpitClearPersistedHostRecordingSession(_sessionCacheKey);
      _process = null;
      _request = null;
      _outputFile = null;
      _stdoutSubscription = null;
      _stderrSubscription = null;
      _recentStderrLines = null;
      _stopwatch = null;
      _startedAt = null;
    }
  }

  CockpitHostRecordingRuntimeSession? get _currentSessionState {
    final process = _process;
    final request = _request;
    final outputFile = _outputFile;
    if (process != null && request != null && outputFile != null) {
      return CockpitHostRecordingRuntimeSession(
        process: process,
        request: request,
        outputFile: outputFile,
        stdoutSubscription: _stdoutSubscription,
        stderrSubscription: _stderrSubscription,
        stopwatch: _stopwatch,
        startedAt: _startedAt,
        recentStderrLines: _recentStderrLines ?? const <String>[],
      );
    }
    return cockpitReadActiveHostRecordingSession(_sessionCacheKey);
  }

  Future<CockpitRecordingResult> _stopPersistedRecording(
    CockpitHostRecordingPersistedSession session,
  ) async {
    final outputFile = File(session.outputFilePath);
    final recentStderrLines = cockpitRecentHostRecordingStderrLines(session);
    try {
      final didStopAfterSignal = await _requestPidSignalStop(session.pid);
      if (!didStopAfterSignal) {
        return CockpitRecordingResult(
          state: CockpitRecordingState.failed,
          purpose: session.request.purpose,
          recordingKind: CockpitRecordingKind.nativeScreen,
          failureReason: _withRecentStderr(
            'Linux recording did not stop after SIGINT, SIGTERM, and SIGKILL.',
            recentStderrLines,
          ),
        );
      }
      return await _finalizeStoppedRecording(
        request: session.request,
        outputFile: outputFile,
        durationMs: DateTime.now()
            .toUtc()
            .difference(session.startedAt)
            .inMilliseconds,
        recentStderrLines: recentStderrLines,
      );
    } on TimeoutException {
      await cockpitSignalRecordingPid(
        session.pid,
        ProcessSignal.sigkill,
        signalSender: _pidSignalSender,
        livenessChecker: _pidLivenessChecker,
        waitTimeout: _stopTimeout,
        pollInterval: _finalizationPollInterval,
      );
      return CockpitRecordingResult(
        state: CockpitRecordingState.failed,
        purpose: session.request.purpose,
        recordingKind: CockpitRecordingKind.nativeScreen,
        failureReason: _withRecentStderr(
          'Linux recording did not stop before timeout.',
          recentStderrLines,
        ),
      );
    } finally {
      cockpitClearActiveHostRecordingSession(_sessionCacheKey);
    }
  }

  Future<CockpitRecordingResult> _finalizeStoppedRecording({
    required CockpitRecordingRequest request,
    required File outputFile,
    required int durationMs,
    required List<String> recentStderrLines,
  }) async {
    final hasOutput = await cockpitWaitForNonEmptyFile(
      outputFile,
      timeout: _stopTimeout,
      pollInterval: _finalizationPollInterval,
    );
    if (!hasOutput) {
      return CockpitRecordingResult(
        state: CockpitRecordingState.failed,
        purpose: request.purpose,
        recordingKind: CockpitRecordingKind.nativeScreen,
        failureReason: _withRecentStderr(
          'Linux recording output file was missing or empty.',
          recentStderrLines,
        ),
      );
    }
    final finalized = await _waitForFinalizedOutput(outputFile);
    if (!finalized) {
      return CockpitRecordingResult(
        state: CockpitRecordingState.failed,
        purpose: request.purpose,
        recordingKind: CockpitRecordingKind.nativeScreen,
        failureReason: _withRecentStderr(
          'Linux recording output did not finalize to a stable duration.',
          recentStderrLines,
        ),
      );
    }
    return CockpitRecordingResult(
      state: CockpitRecordingState.completed,
      purpose: request.purpose,
      recordingKind: CockpitRecordingKind.nativeScreen,
      artifact: cockpitRecordingArtifactForName(request.name),
      durationMs: durationMs,
      sourceFilePath: outputFile.path,
    );
  }

  Future<bool> _requestPidSignalStop(int pid) async {
    if (!await _pidLivenessChecker(pid)) {
      return true;
    }
    if (await cockpitSignalRecordingPid(
      pid,
      ProcessSignal.sigint,
      signalSender: _pidSignalSender,
      livenessChecker: _pidLivenessChecker,
      waitTimeout: cockpitRecordingStopStageTimeout(
        _stopTimeout,
        fraction: 0.35,
        maximum: const Duration(seconds: 4),
      ),
      pollInterval: _finalizationPollInterval,
    )) {
      return true;
    }
    if (await cockpitSignalRecordingPid(
      pid,
      ProcessSignal.sigterm,
      signalSender: _pidSignalSender,
      livenessChecker: _pidLivenessChecker,
      waitTimeout: cockpitRecordingStopStageTimeout(
        _stopTimeout,
        fraction: 0.25,
        maximum: const Duration(seconds: 4),
      ),
      pollInterval: _finalizationPollInterval,
    )) {
      return true;
    }
    return cockpitSignalRecordingPid(
      pid,
      ProcessSignal.sigkill,
      signalSender: _pidSignalSender,
      livenessChecker: _pidLivenessChecker,
      waitTimeout: cockpitRecordingStopStageTimeout(
        _stopTimeout,
        fraction: 0.15,
        maximum: const Duration(seconds: 2),
      ),
      pollInterval: _finalizationPollInterval,
    );
  }

  Future<bool> _restoreableSessionExists() async {
    final runtime = cockpitReadActiveHostRecordingSession(_sessionCacheKey);
    if (runtime != null) {
      return true;
    }
    final persisted = cockpitReadPersistedHostRecordingSession(
      _sessionCacheKey,
    );
    if (persisted == null) {
      return false;
    }
    if (await _pidLivenessChecker(persisted.pid)) {
      return true;
    }
    cockpitClearPersistedHostRecordingSession(_sessionCacheKey);
    return false;
  }

  int? _durationMs(CockpitHostRecordingRuntimeSession session) {
    final startedAt = session.startedAt;
    if (startedAt == null) {
      return null;
    }
    return DateTime.now().toUtc().difference(startedAt).inMilliseconds;
  }

  Future<CockpitLinuxWindowTarget?> _tryResolveWindowTarget() async {
    try {
      return await _windowTargetResolver(
        appId: _appId,
        processId: _processId,
        processRunner: (executable, arguments) =>
            _runProcess(executable, arguments, timeout: _commandTimeout),
        timeout: _commandTimeout,
      );
    } on Object {
      return null;
    }
  }

  Future<void> _bestEffortActivateApp(
    CockpitLinuxWindowTarget? windowTarget,
  ) async {
    final executable = _windowActivatorExecutable;
    if (executable == null || executable.isEmpty) {
      return;
    }
    try {
      final arguments = windowTarget == null
          ? <String>['-xa', _appId]
          : <String>['-ia', windowTarget.windowId];
      final result = await _runProcess(
        executable,
        arguments,
        timeout: _commandTimeout,
      );
      if (result.exitCode == 0 && _activationSettleDelay > Duration.zero) {
        await Future<void>.delayed(_activationSettleDelay);
      }
    } on Object {
      // Activation is best-effort only on Linux hosts.
    }
  }

  Future<bool> _waitForFinalizedOutput(File outputFile) async {
    final stableFile = await cockpitWaitForStableFile(
      outputFile,
      timeout: _stopTimeout,
      pollInterval: _finalizationPollInterval,
    );
    if (!stableFile) {
      return false;
    }

    final deadline = DateTime.now().add(_stopTimeout);
    while (DateTime.now().isBefore(deadline)) {
      final probe = await _probeRecordingTimeline(outputFile.path);
      switch (probe) {
        case CockpitTimelineProbeUnavailable():
          return true;
        case CockpitTimelineProbeUsable(:final durationMs) when durationMs > 0:
          return true;
        case CockpitTimelineProbeUsable() || CockpitTimelineProbeUnusable():
          break;
      }
      await Future<void>.delayed(_finalizationPollInterval);
    }

    return switch (await _probeRecordingTimeline(outputFile.path)) {
      CockpitTimelineProbeUnavailable() => true,
      CockpitTimelineProbeUsable(:final durationMs) => durationMs > 0,
      CockpitTimelineProbeUnusable() => false,
    };
  }

  Future<CockpitRecordingTimelineProbeResult> _probeRecordingTimeline(
    String path,
  ) async {
    try {
      final result = await _runFfprobeProcess('ffprobe', <String>[
        '-v',
        'error',
        '-print_format',
        'json',
        '-show_streams',
        '-show_format',
        path,
      ], timeout: _stopStageTimeout(const Duration(seconds: 3)));
      if (result.exitCode != 0) {
        return const CockpitTimelineProbeUnusable();
      }
      final decoded = jsonDecode('${result.stdout}');
      if (decoded is! Map<Object?, Object?>) {
        return const CockpitTimelineProbeUnusable();
      }
      final format = decoded['format'];
      if (format is! Map<Object?, Object?>) {
        return const CockpitTimelineProbeUnusable();
      }
      final durationValue = format['duration'];
      if (durationValue is! String) {
        return const CockpitTimelineProbeUnusable();
      }
      final durationSeconds = double.tryParse(durationValue);
      if (durationSeconds == null || durationSeconds <= 0) {
        return const CockpitTimelineProbeUnusable();
      }
      return CockpitTimelineProbeUsable((durationSeconds * 1000).round());
    } on ProcessException {
      return const CockpitTimelineProbeUnavailable();
    } on TimeoutException {
      return const CockpitTimelineProbeUnusable();
    } on FormatException {
      return const CockpitTimelineProbeUnusable();
    }
  }

  static Future<CockpitLinuxDisplayConfig> resolveDisplayConfig(
    CockpitRecordingProcessRunner? processRunner,
  ) async {
    final display = Platform.environment['DISPLAY'];
    if (display == null || display.isEmpty) {
      throw StateError(
        'Linux recording requires DISPLAY to be set for x11grab.',
      );
    }

    final xdpyinfoResult = await _runDisplayProbeProcess(
      processRunner,
      'xdpyinfo',
      const <String>[],
    );
    if (xdpyinfoResult.exitCode == 0) {
      final match = RegExp(
        r'dimensions:\s+([0-9]+x[0-9]+)\s+pixels',
      ).firstMatch('${xdpyinfoResult.stdout}');
      if (match != null) {
        return CockpitLinuxDisplayConfig(
          display: display,
          captureSize: match.group(1)!,
        );
      }
    }

    final xrandrResult = await _runDisplayProbeProcess(
      processRunner,
      'xrandr',
      const <String>[],
    );
    if (xrandrResult.exitCode == 0) {
      final match = RegExp(
        r'([0-9]+x[0-9]+)\s+[0-9.]+\*',
      ).firstMatch('${xrandrResult.stdout}');
      if (match != null) {
        return CockpitLinuxDisplayConfig(
          display: display,
          captureSize: match.group(1)!,
        );
      }
    }

    throw StateError(
      'Unable to resolve Linux display dimensions for $display.',
    );
  }

  void _appendRecentStderrLine(List<String> buffer, String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) {
      return;
    }
    buffer.add(trimmed);
    if (buffer.length > 8) {
      buffer.removeAt(0);
    }
  }

  String _buildStartupFailureMessage(List<String> recentStderrLines) {
    const prefix =
        'Linux recording did not confirm startup or produce output. '
        'Ensure DISPLAY points at a live X11 desktop and ffmpeg can capture the screen on this host.';
    if (recentStderrLines.isEmpty) {
      return prefix;
    }
    return '$prefix Recent ffmpeg output: ${recentStderrLines.join(' | ')}';
  }

  String _withRecentStderr(String prefix, List<String> recentStderrLines) {
    if (recentStderrLines.isEmpty) {
      return prefix;
    }
    return '$prefix Recent ffmpeg output: ${recentStderrLines.join(' | ')}';
  }

  Future<bool> _waitForDetachedStartup({
    required int pid,
    required File outputFile,
    required List<String> recentStderrLines,
  }) async {
    final deadline = DateTime.now().add(_startupTimeout);
    while (DateTime.now().isBefore(deadline)) {
      if (_hasStartupConfirmation(recentStderrLines)) {
        return true;
      }
      if (outputFile.existsSync() && outputFile.lengthSync() > 0) {
        return true;
      }
      if (!await _pidLivenessChecker(pid)) {
        return _hasStartupConfirmation(recentStderrLines) ||
            (outputFile.existsSync() && outputFile.lengthSync() > 0);
      }
      await Future<void>.delayed(_finalizationPollInterval);
    }
    if (_hasStartupConfirmation(recentStderrLines)) {
      return true;
    }
    if (outputFile.existsSync() && outputFile.lengthSync() > 0) {
      return true;
    }
    if (!await _pidLivenessChecker(pid)) {
      return false;
    }
    return cockpitWaitForNonEmptyFile(
      outputFile,
      timeout: _startupEvidenceTimeout,
      pollInterval: _finalizationPollInterval,
    );
  }

  bool _hasStartupConfirmation(List<String> recentStderrLines) {
    return recentStderrLines.any(
      (line) =>
          line.contains('Press [q] to stop') || line.contains('Output #0'),
    );
  }

  Future<bool> _requestGracefulStop(Process process) async {
    try {
      process.stdin.writeln('q');
      await process.stdin.flush();
    } on Object {
      return false;
    }
    return cockpitWaitForRecordingProcessOrPidExit(
      process,
      timeout: cockpitRecordingStopStageTimeout(
        _stopTimeout,
        fraction: 0.25,
        maximum: const Duration(seconds: 2),
      ),
      livenessChecker: _pidLivenessChecker,
      pollInterval: _finalizationPollInterval,
    );
  }

  Duration _stopStageTimeout(Duration maximum) {
    if (_stopTimeout <= Duration.zero) {
      return Duration.zero;
    }
    return _stopTimeout < maximum ? _stopTimeout : maximum;
  }

  Future<ProcessResult> _runProcess(
    String executable,
    List<String> arguments, {
    required Duration timeout,
  }) {
    final injected = _processRunner;
    if (injected != null) {
      return injected(executable, arguments).timeout(timeout);
    }
    return cockpitRunRecordingProcessWithTimeout(
      executable,
      arguments,
      timeout: timeout,
    );
  }

  Future<ProcessResult> _runFfprobeProcess(
    String executable,
    List<String> arguments, {
    required Duration timeout,
  }) {
    final injected = _ffprobeProcessRunner;
    if (injected != null) {
      return injected(executable, arguments).timeout(timeout);
    }
    return cockpitRunRecordingProcessWithTimeout(
      executable,
      arguments,
      timeout: timeout,
    );
  }
}

Future<ProcessResult> _runDisplayProbeProcess(
  CockpitRecordingProcessRunner? processRunner,
  String executable,
  List<String> arguments,
) {
  final injected = processRunner;
  if (injected != null) {
    return injected(executable, arguments).timeout(const Duration(seconds: 3));
  }
  return cockpitRunRecordingProcessWithTimeout(
    executable,
    arguments,
    timeout: const Duration(seconds: 3),
  );
}
