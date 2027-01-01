import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;

import 'cockpit_host_recording_adapter.dart';

const int _screenrecordTimeLimitSeconds = 180;

bool cockpitHasActiveAdbRecordingSession(String deviceId) {
  return cockpitHasActiveHostRecordingSession(_adbSessionCacheKey(deviceId));
}

Future<bool> cockpitHasLiveAdbRecordingSession(
  String deviceId, {
  String executable = 'adb',
  CockpitRecordingProcessRunner? processRunner,
  CockpitPidLivenessChecker pidLivenessChecker =
      cockpitDefaultPidLivenessChecker,
}) async {
  final sessionKey = _adbSessionCacheKey(deviceId);
  if (cockpitReadActiveHostRecordingSession(sessionKey) != null) {
    return true;
  }
  final persisted = cockpitReadPersistedHostRecordingSession(sessionKey);
  if (persisted == null) {
    return cockpitHasActiveHostRecordingSession(sessionKey);
  }
  if (await _isRemoteScreenrecordRunningOnDevice(
        executable: executable,
        deviceId: deviceId,
        processRunner: processRunner,
        timeout: const Duration(seconds: 2),
      ) ==
      true) {
    return true;
  }
  if (await pidLivenessChecker(persisted.pid)) {
    return true;
  }
  cockpitClearPersistedHostRecordingSession(sessionKey);
  return false;
}

final class CockpitAdbRecordingAdapter implements CockpitHostRecordingAdapter {
  CockpitAdbRecordingAdapter({
    required String deviceId,
    String executable = 'adb',
    CockpitRecordingProcessStarter processStarter =
        cockpitStartDetachedRecordingProcess,
    CockpitRecordingProcessRunner? processRunner,
    CockpitRecordingTempFileFactory tempFileFactory =
        cockpitCreateRecordingTempFile,
    Duration startupTimeout = const Duration(seconds: 3),
    Duration stopTimeout = const Duration(seconds: 10),
    CockpitPidSignalSender pidSignalSender = Process.killPid,
    CockpitPidLivenessChecker pidLivenessChecker =
        cockpitDefaultPidLivenessChecker,
  }) : _deviceId = deviceId,
       _executable = executable,
       _processStarter = processStarter,
       _processRunner = processRunner,
       _tempFileFactory = tempFileFactory,
       _startupTimeout = startupTimeout,
       _stopTimeout = stopTimeout,
       _pidSignalSender = pidSignalSender,
       _pidLivenessChecker = pidLivenessChecker;

  final String _deviceId;
  final String _executable;
  final CockpitRecordingProcessStarter _processStarter;
  final CockpitRecordingProcessRunner? _processRunner;
  final CockpitRecordingTempFileFactory _tempFileFactory;
  final Duration _startupTimeout;
  final Duration _stopTimeout;
  final CockpitPidSignalSender _pidSignalSender;
  final CockpitPidLivenessChecker _pidLivenessChecker;

  Process? _process;
  CockpitRecordingRequest? _request;
  String? _remotePath;
  StreamSubscription<List<int>>? _stdoutSubscription;
  StreamSubscription<String>? _stderrSubscription;
  List<String>? _recentStderrLines;
  Stopwatch? _stopwatch;

  String get _sessionCacheKey => _adbSessionCacheKey(_deviceId);

  @override
  Future<CockpitRecordingSession> startRecording(
    CockpitRecordingRequest request,
  ) async {
    if (_process != null || await _restoreableSessionExists()) {
      throw StateError('An adb recording is already active.');
    }

    final remotePath =
        '/sdcard/Download/${cockpitRecordingFileName(request.name)}';
    final process = await _processStarter(_executable, <String>[
      '-s',
      _deviceId,
      'shell',
      'screenrecord',
      // screenrecord stops itself at its time limit; pin the default so the
      // behavior is deterministic across Android versions and detectable.
      '--time-limit',
      '$_screenrecordTimeLimitSeconds',
      remotePath,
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
      await _waitForRemoteStart(process, recentStderrLines);
      await cockpitPersistHostRecordingSession(
        _sessionCacheKey,
        CockpitHostRecordingPersistedSession(
          pid: process.pid,
          request: request,
          outputFilePath: remotePath,
          remotePath: remotePath,
          startedAt: startedAt,
        ),
      );
    } on Object {
      await cockpitReleaseRecordingProcessStreams(
        stdoutSubscription: stdoutSubscription,
        stderrSubscription: stderrSubscription,
      );
      await cockpitCloseRecordingProcessStdin(process);
      process.kill(ProcessSignal.sigkill);
      cockpitClearActiveHostRecordingSession(_sessionCacheKey);
      rethrow;
    }

    _process = process;
    _request = request;
    _remotePath = remotePath;
    _stdoutSubscription = stdoutSubscription;
    _stderrSubscription = stderrSubscription;
    _recentStderrLines = recentStderrLines;
    _stopwatch = Stopwatch()..start();
    cockpitStoreActiveHostRecordingSession(
      _sessionCacheKey,
      CockpitHostRecordingRuntimeSession(
        process: process,
        request: request,
        outputFile: File(remotePath),
        stdoutSubscription: stdoutSubscription,
        stderrSubscription: stderrSubscription,
        stopwatch: _stopwatch,
        startedAt: startedAt,
        remotePath: remotePath,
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
    final process = session?.process;
    final request = session?.request;
    final remotePath = session?.remotePath ?? session?.outputFile.path;
    final stopwatch = session?.stopwatch;
    if (request == null || remotePath == null) {
      final persistedSession = cockpitReadPersistedHostRecordingSession(
        _sessionCacheKey,
      );
      if (persistedSession == null) {
        throw StateError('No active adb recording session exists.');
      }
      return _stopPersistedRecording(persistedSession);
    }

    final outputFile = await _tempFileFactory(
      cockpitRecordingFileName(request.name),
    );
    outputFile.parent.createSync(recursive: true);
    if (outputFile.existsSync()) {
      outputFile.deleteSync();
    }

    var preserveRemoteFile = false;
    try {
      // Stop the clock before the stop handshake and pull so the duration
      // (and the time-limit attribution below) reflects recorded footage,
      // not stop/pull overhead.
      stopwatch?.stop();
      final durationMs = stopwatch?.elapsedMilliseconds ?? _durationMs(session);
      final stopRequested = await _requestRemoteStop();
      if (!stopRequested && process != null) {
        process.kill(ProcessSignal.sigint);
      }
      if (!await _waitForRemoteScreenrecordExit(process: process)) {
        await _forceStopRemoteScreenrecord();
        throw TimeoutException('adb screenrecord did not stop.');
      }

      final pull = await _pullRecordingArtifact(
        remotePath: remotePath,
        outputFile: outputFile,
      );
      if (pull != null) {
        preserveRemoteFile = pull.timedOut;
        return CockpitRecordingResult(
          state: CockpitRecordingState.failed,
          purpose: request.purpose,
          recordingKind: CockpitRecordingKind.nativeScreen,
          requestedMode: request.mode,
          requestedLayer: request.layer,
          effectiveLayer: CockpitRecordingLayer.system,
          failureReason: pull.message,
        );
      }

      final hasOutput = await cockpitWaitForNonEmptyFile(
        outputFile,
        timeout: _stopTimeout,
      );
      if (!hasOutput) {
        return CockpitRecordingResult(
          state: CockpitRecordingState.failed,
          purpose: request.purpose,
          recordingKind: CockpitRecordingKind.nativeScreen,
          requestedMode: request.mode,
          requestedLayer: request.layer,
          effectiveLayer: CockpitRecordingLayer.system,
          failureReason: _withRecentStderr(
            'adb recording output file was missing or empty.',
            session?.recentStderrLines ?? const <String>[],
          ),
        );
      }

      cockpitClearPersistedHostRecordingSession(_sessionCacheKey);
      return CockpitRecordingResult(
        state: CockpitRecordingState.completed,
        purpose: request.purpose,
        recordingKind: CockpitRecordingKind.nativeScreen,
        requestedMode: request.mode,
        requestedLayer: request.layer,
        effectiveLayer: CockpitRecordingLayer.system,
        fallbackReason:
            durationMs != null && _reachedScreenrecordLimit(durationMs)
            ? 'androidScreenrecordTimeLimitReached'
            : null,
        artifact: cockpitRecordingArtifactForName(request.name),
        durationMs: durationMs,
        sourceFilePath: outputFile.path,
      );
    } on TimeoutException {
      process?.kill(ProcessSignal.sigkill);
      return CockpitRecordingResult(
        state: CockpitRecordingState.failed,
        purpose: request.purpose,
        recordingKind: CockpitRecordingKind.nativeScreen,
        requestedMode: request.mode,
        requestedLayer: request.layer,
        effectiveLayer: CockpitRecordingLayer.system,
        failureReason: _withRecentStderr(
          'adb recording did not stop before timeout.',
          session?.recentStderrLines ?? const <String>[],
        ),
      );
    } finally {
      if (!preserveRemoteFile) {
        await _cleanupRemoteFile(remotePath);
      }
      await cockpitReleaseRecordingProcessStreams(
        stdoutSubscription: session?.stdoutSubscription,
        stderrSubscription: session?.stderrSubscription,
      );
      if (process != null) {
        await cockpitCloseRecordingProcessStdin(process);
      }
      cockpitClearActiveHostRecordingSession(_sessionCacheKey);
      cockpitClearPersistedHostRecordingSession(_sessionCacheKey);
      _process = null;
      _request = null;
      _remotePath = null;
      _stdoutSubscription = null;
      _stderrSubscription = null;
      _recentStderrLines = null;
      _stopwatch = null;
    }
  }

  CockpitHostRecordingRuntimeSession? get _currentSessionState {
    final process = _process;
    final request = _request;
    final remotePath = _remotePath;
    if (process != null && request != null && remotePath != null) {
      return CockpitHostRecordingRuntimeSession(
        process: process,
        request: request,
        outputFile: File(remotePath),
        stdoutSubscription: _stdoutSubscription,
        stderrSubscription: _stderrSubscription,
        stopwatch: _stopwatch,
        remotePath: remotePath,
        recentStderrLines: _recentStderrLines ?? const <String>[],
      );
    }
    return cockpitReadActiveHostRecordingSession(_sessionCacheKey);
  }

  Future<CockpitRecordingResult> _stopPersistedRecording(
    CockpitHostRecordingPersistedSession session,
  ) async {
    final remotePath = session.remotePath ?? session.outputFilePath;
    final outputFile = await _tempFileFactory(
      cockpitRecordingFileName(session.request.name),
    );
    outputFile.parent.createSync(recursive: true);
    if (outputFile.existsSync()) {
      outputFile.deleteSync();
    }

    var preserveRemoteFile = false;
    try {
      // Measure before the stop handshake and pull so the duration (and the
      // time-limit attribution below) reflects recorded footage only.
      final durationMs = DateTime.now()
          .toUtc()
          .difference(session.startedAt)
          .inMilliseconds;
      final stopRequested = await _requestRemoteStop();
      if (!stopRequested) {
        _pidSignalSender(session.pid, ProcessSignal.sigint);
      }
      final stopped = await _waitForRemoteScreenrecordExit();
      if (!stopped) {
        await _forceStopRemoteScreenrecord();
        _pidSignalSender(session.pid, ProcessSignal.sigkill);
        return CockpitRecordingResult(
          state: CockpitRecordingState.failed,
          purpose: session.request.purpose,
          recordingKind: CockpitRecordingKind.nativeScreen,
          requestedMode: session.request.mode,
          requestedLayer: session.request.layer,
          effectiveLayer: CockpitRecordingLayer.system,
          failureReason: 'adb recording did not stop before timeout.',
        );
      }

      final pull = await _pullRecordingArtifact(
        remotePath: remotePath,
        outputFile: outputFile,
      );
      if (pull != null) {
        preserveRemoteFile = pull.timedOut;
        return CockpitRecordingResult(
          state: CockpitRecordingState.failed,
          purpose: session.request.purpose,
          recordingKind: CockpitRecordingKind.nativeScreen,
          requestedMode: session.request.mode,
          requestedLayer: session.request.layer,
          effectiveLayer: CockpitRecordingLayer.system,
          failureReason: pull.message,
        );
      }

      final hasOutput = await cockpitWaitForNonEmptyFile(
        outputFile,
        timeout: _stopTimeout,
      );
      if (!hasOutput) {
        return CockpitRecordingResult(
          state: CockpitRecordingState.failed,
          purpose: session.request.purpose,
          recordingKind: CockpitRecordingKind.nativeScreen,
          requestedMode: session.request.mode,
          requestedLayer: session.request.layer,
          effectiveLayer: CockpitRecordingLayer.system,
          failureReason: 'adb recording output file was missing or empty.',
        );
      }

      return CockpitRecordingResult(
        state: CockpitRecordingState.completed,
        purpose: session.request.purpose,
        recordingKind: CockpitRecordingKind.nativeScreen,
        requestedMode: session.request.mode,
        requestedLayer: session.request.layer,
        effectiveLayer: CockpitRecordingLayer.system,
        fallbackReason: _reachedScreenrecordLimit(durationMs)
            ? 'androidScreenrecordTimeLimitReached'
            : null,
        artifact: cockpitRecordingArtifactForName(session.request.name),
        durationMs: durationMs,
        sourceFilePath: outputFile.path,
      );
    } finally {
      if (!preserveRemoteFile) {
        await _cleanupRemoteFile(remotePath);
      }
      cockpitClearActiveHostRecordingSession(_sessionCacheKey);
    }
  }

  Future<void> _cleanupRemoteFile(String remotePath) async {
    try {
      await _runProcess(_executable, <String>[
        '-s',
        _deviceId,
        'shell',
        'rm',
        remotePath,
      ], timeout: _stopStageTimeout(const Duration(seconds: 3)));
    } on Object {
      // Remote cleanup is best-effort after the host artifact has been pulled.
    }
  }

  Future<({String message, bool timedOut})?> _pullRecordingArtifact({
    required String remotePath,
    required File outputFile,
  }) async {
    final deadline = DateTime.now().add(_stopTimeout);
    ProcessResult? lastResult;
    while (true) {
      try {
        lastResult = await _runProcess(_executable, <String>[
          '-s',
          _deviceId,
          'pull',
          remotePath,
          outputFile.path,
        ], timeout: _stopStageTimeout(const Duration(seconds: 5)));
      } on TimeoutException catch (error) {
        return (
          message:
              'adb pull timed out ($error). Remote recording was preserved at '
              '$remotePath.',
          timedOut: true,
        );
      }
      if (lastResult.exitCode == 0 &&
          outputFile.existsSync() &&
          outputFile.lengthSync() > 0) {
        return null;
      }
      if (!DateTime.now().isBefore(deadline)) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    return (
      message: 'adb pull failed: ${lastResult.stderr ?? lastResult.stdout}',
      timedOut: false,
    );
  }

  Future<bool> _requestRemoteStop() async {
    final killallResult = await _runProcess(_executable, <String>[
      '-s',
      _deviceId,
      'shell',
      'killall',
      '-s',
      'INT',
      'screenrecord',
    ], timeout: _stopStageTimeout(const Duration(seconds: 3)));
    if (killallResult.exitCode == 0) {
      return true;
    }

    final pkillResult = await _runProcess(_executable, <String>[
      '-s',
      _deviceId,
      'shell',
      'pkill',
      '-l',
      'INT',
      'screenrecord',
    ], timeout: _stopStageTimeout(const Duration(seconds: 3)));
    return pkillResult.exitCode == 0;
  }

  Future<void> _forceStopRemoteScreenrecord() async {
    try {
      final killallResult = await _runProcess(_executable, <String>[
        '-s',
        _deviceId,
        'shell',
        'killall',
        '-9',
        'screenrecord',
      ], timeout: _stopStageTimeout(const Duration(seconds: 3)));
      if (killallResult.exitCode == 0) {
        return;
      }
      await _runProcess(_executable, <String>[
        '-s',
        _deviceId,
        'shell',
        'pkill',
        '-9',
        'screenrecord',
      ], timeout: _stopStageTimeout(const Duration(seconds: 3)));
    } on Object {
      // Force-kill is best-effort cleanup before returning failure.
    }
  }

  Future<bool> _waitForRemoteScreenrecordExit({Process? process}) async {
    final deadline = DateTime.now().add(_stopTimeout);
    while (DateTime.now().isBefore(deadline)) {
      // Only a definitive "not running" probe (or the owning adb shell
      // screenrecord process exiting when probes are unavailable) counts
      // as exited. A probe proving screenrecord still runs, or an
      // inconclusive probe with a live process, must fail closed.
      final running = await _probeRemoteScreenrecordRunning();
      if (running == false) {
        return true;
      }
      if (running == null &&
          process != null &&
          !await _pidLivenessChecker(process.pid)) {
        return true;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    final running = await _probeRemoteScreenrecordRunning();
    return running == false ||
        (running == null &&
            process != null &&
            !await _pidLivenessChecker(process.pid));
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
    if (await _isRemoteScreenrecordRunning() ||
        await _pidLivenessChecker(persisted.pid)) {
      return true;
    }
    cockpitClearPersistedHostRecordingSession(_sessionCacheKey);
    return false;
  }

  int? _durationMs(CockpitHostRecordingRuntimeSession? session) {
    final startedAt = session?.startedAt;
    if (startedAt == null) {
      return null;
    }
    return DateTime.now().toUtc().difference(startedAt).inMilliseconds;
  }

  Future<void> _waitForRemoteStart(
    Process process,
    List<String> recentStderrLines,
  ) async {
    final deadline = DateTime.now().add(_startupTimeout);
    bool? lastProbe;
    while (DateTime.now().isBefore(deadline)) {
      lastProbe = await _probeRemoteScreenrecordRunning();
      if (lastProbe == true) {
        return;
      }

      final exitCode = await _tryReadProcessExitCode(process);
      if (exitCode != -1) {
        throw StateError(
          _withRecentStderr(
            'adb screenrecord exited before startup (exitCode=$exitCode).',
            recentStderrLines,
          ),
        );
      }

      await Future<void>.delayed(const Duration(milliseconds: 100));
    }

    lastProbe ??= await _probeRemoteScreenrecordRunning();
    if (lastProbe == true) {
      return;
    }
    final exitCode = await _tryReadProcessExitCode(process);
    if (exitCode == -1 && lastProbe == null) {
      return;
    }

    throw TimeoutException(
      _withRecentStderr(
        'adb screenrecord did not appear on device.',
        recentStderrLines,
      ),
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

  String _withRecentStderr(String prefix, List<String> recentStderrLines) {
    if (recentStderrLines.isEmpty) {
      return prefix;
    }
    return '$prefix Recent adb output: ${recentStderrLines.join(' | ')}';
  }

  Future<int> _tryReadProcessExitCode(Process process) async {
    try {
      return await process.exitCode.timeout(
        const Duration(milliseconds: 100),
        onTimeout: () => -1,
      );
    } on StateError {
      return -1;
    }
  }

  Future<bool> _isRemoteScreenrecordRunning() async {
    return await _probeRemoteScreenrecordRunning() ?? false;
  }

  Future<bool?> _probeRemoteScreenrecordRunning() {
    return _isRemoteScreenrecordRunningOnDevice(
      executable: _executable,
      deviceId: _deviceId,
      processRunner: _processRunner,
      timeout: _startupTimeout,
    );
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

  Duration _stopStageTimeout(Duration maximum) {
    if (_stopTimeout <= Duration.zero) {
      return maximum;
    }
    return _stopTimeout < maximum ? _stopTimeout : maximum;
  }

  bool _reachedScreenrecordLimit(int durationMs) {
    const toleranceMs = 1500;
    return durationMs >= (_screenrecordTimeLimitSeconds * 1000) - toleranceMs;
  }
}

String _adbSessionCacheKey(String deviceId) => 'adb:$deviceId';

/// Probes whether screenrecord runs on the device. Returns `true` when proven
/// running, `false` when a successful probe proves it absent, and `null` when
/// the probe is inconclusive (adb timed out or `ps` itself failed) so callers
/// can decide whether "unknown" should count as running or stopped.
Future<bool?> _isRemoteScreenrecordRunningOnDevice({
  required String executable,
  required String deviceId,
  required CockpitRecordingProcessRunner? processRunner,
  required Duration timeout,
}) async {
  final ProcessResult pidofResult;
  try {
    pidofResult = await _runAdbProbeProcess(processRunner, executable, <String>[
      '-s',
      deviceId,
      'shell',
      'pidof',
      'screenrecord',
    ], timeout: timeout);
  } on TimeoutException {
    return null;
  }
  if (pidofResult.exitCode == 0) {
    return true;
  }

  // pidof may be missing on older images, so a non-zero exit is not proof of
  // absence; only a successful ps listing is definitive.
  final ProcessResult psResult;
  try {
    psResult = await _runAdbProbeProcess(processRunner, executable, <String>[
      '-s',
      deviceId,
      'shell',
      'ps',
      '-A',
    ], timeout: timeout);
  } on TimeoutException {
    return null;
  }
  if (psResult.exitCode != 0) {
    return null;
  }

  return _psOutputHasScreenrecordProcess('${psResult.stdout}');
}

bool _psOutputHasScreenrecordProcess(String output) {
  int? commandColumnIndex;
  int? headerColumnCount;
  var headerHasStateColumn = false;
  for (final rawLine in const LineSplitter().convert(output)) {
    final line = rawLine.trim();
    if (line.isEmpty) {
      continue;
    }
    final tokens = line.split(RegExp(r'\s+'));
    if (tokens.isEmpty) {
      continue;
    }
    final upper = tokens.map((token) => token.toUpperCase()).toList();
    if (commandColumnIndex == null &&
        (upper.contains('PID') || upper.contains('USER'))) {
      for (final header in const <String>['NAME', 'COMMAND', 'CMD']) {
        final index = upper.indexOf(header);
        if (index >= 0) {
          commandColumnIndex = index;
          headerColumnCount = upper.length;
          headerHasStateColumn = upper.contains('S') || upper.contains('STAT');
          break;
        }
      }
      continue;
    }
    final commandToken = _extractPsCommandToken(
      tokens,
      commandColumnIndex: commandColumnIndex,
      headerColumnCount: headerColumnCount,
      headerHasStateColumn: headerHasStateColumn,
    );
    if (commandToken == null) {
      continue;
    }
    if (p.posix.basename(commandToken) == 'screenrecord') {
      return true;
    }
  }
  return false;
}

final RegExp _psStateTokenPattern = RegExp(r'^[RSDZTWtI][+<sLlN]*$');

String? _extractPsCommandToken(
  List<String> tokens, {
  required int? commandColumnIndex,
  required int? headerColumnCount,
  required bool headerHasStateColumn,
}) {
  if (commandColumnIndex != null && commandColumnIndex < tokens.length) {
    // Older Android toolbox `ps` prints 8 headers (no S column) but inserts
    // a single-letter state token right before the command column.
    if (!headerHasStateColumn &&
        headerColumnCount != null &&
        commandColumnIndex == headerColumnCount - 1 &&
        tokens.length > headerColumnCount &&
        _psStateTokenPattern.hasMatch(tokens[commandColumnIndex])) {
      return tokens[commandColumnIndex + 1];
    }
    return tokens[commandColumnIndex];
  }
  if (tokens.length == 2) {
    return tokens[1];
  }
  for (var index = 1; index < tokens.length - 1; index += 1) {
    if (_psStateTokenPattern.hasMatch(tokens[index])) {
      return tokens[index + 1];
    }
  }
  return null;
}

Future<ProcessResult> _runAdbProbeProcess(
  CockpitRecordingProcessRunner? processRunner,
  String executable,
  List<String> arguments, {
  required Duration timeout,
}) {
  final injected = processRunner;
  if (injected != null) {
    return injected(executable, arguments).timeout(timeout);
  }
  return cockpitRunRecordingProcessWithTimeout(
    executable,
    arguments,
    timeout: timeout,
  );
}
