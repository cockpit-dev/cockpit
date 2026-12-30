import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../infrastructure/cockpit_process_manager.dart';
import '../session/cockpit_remote_session_launcher.dart';
import 'cockpit_android_port_forwarder.dart';

typedef CockpitIosPortForwardProcessStarter =
    Future<Process> Function(
      String executable,
      List<String> arguments, {
      Map<String, String>? environment,
    });
typedef CockpitIosPortListenProbe = Future<void> Function(int hostPort);

/// Owns USB port-forward processes used to reach an iOS physical app.
///
/// Flutter's iOS tool uses the same bundled `iproxy` transport for its VM
/// service. Cockpit must use it for the app-owned HTTP bridge as well; a
/// device tunnel address is not a host loopback endpoint for every transport.
final class CockpitIosPortForwarder {
  CockpitIosPortForwarder({
    CockpitIosPortForwardProcessStarter? processStarter,
    String Function()? flutterExecutableResolver,
    CockpitHostPortAllocator? hostPortAllocator,
    CockpitHostPortAvailabilityChecker? hostPortAvailabilityChecker,
    CockpitIosPortListenProbe? listenProbe,
    int maxPortAllocationAttempts = 5,
  }) : _processStarter = processStarter ?? _startProcess,
       _flutterExecutableResolver =
           flutterExecutableResolver ?? (() => cockpitFlutterExecutable()),
       _hostPortAllocator = hostPortAllocator ?? _allocateHostPort,
       _hostPortAvailabilityChecker =
           hostPortAvailabilityChecker ?? _isHostPortAvailable,
       _listenProbe = listenProbe ?? _probeListeningPort,
       _maxPortAllocationAttempts = maxPortAllocationAttempts {
    if (maxPortAllocationAttempts < 1) {
      throw ArgumentError.value(
        maxPortAllocationAttempts,
        'maxPortAllocationAttempts',
        'Must be at least 1.',
      );
    }
  }

  final CockpitIosPortForwardProcessStarter _processStarter;
  final String Function() _flutterExecutableResolver;
  final CockpitHostPortAllocator _hostPortAllocator;
  final CockpitHostPortAvailabilityChecker _hostPortAvailabilityChecker;
  final CockpitIosPortListenProbe _listenProbe;
  final int _maxPortAllocationAttempts;
  final Map<String, _IosForwardedPort> _forwards =
      <String, _IosForwardedPort>{};
  final Map<String, Future<int>> _inFlight = <String, Future<int>>{};
  int _epoch = 0;

  Future<int> ensureForwarded({
    required String deviceId,
    required int preferredHostPort,
    required int devicePort,
    String? flutterExecutable,
  }) async {
    final key = _forwardKey(deviceId, devicePort);
    final existing = _forwards[key];
    if (existing != null && existing.exitCode == null) {
      return existing.hostPort;
    }
    if (existing != null) {
      _forwards.remove(key);
      await _closeForward(existing);
    }

    final inFlight = _inFlight[key];
    if (inFlight != null) {
      return inFlight;
    }

    final setup = _startForwardedWithRetry(
      key: key,
      deviceId: deviceId,
      preferredHostPort: preferredHostPort,
      devicePort: devicePort,
      flutterExecutable: flutterExecutable,
      startEpoch: _epoch,
    );
    _inFlight[key] = setup;
    try {
      return await setup;
    } finally {
      if (identical(_inFlight[key], setup)) {
        _inFlight.remove(key);
      }
    }
  }

  Future<int> _startForwardedWithRetry({
    required String key,
    required String deviceId,
    required int preferredHostPort,
    required int devicePort,
    required String? flutterExecutable,
    required int startEpoch,
  }) async {
    final executable = flutterExecutable ?? _flutterExecutableResolver();
    final flutterRoot = _resolveFlutterRoot(executable);
    if (flutterRoot == null) {
      throw StateError(
        'Unable to resolve the Flutter SDK for iOS port forwarding. '
        'Use an absolute Flutter executable or set FLUTTER_ROOT.',
      );
    }
    final artifacts = p.join(flutterRoot, 'bin', 'cache', 'artifacts');
    final iproxy = File(p.join(artifacts, 'libusbmuxd', 'iproxy'));
    if (!iproxy.existsSync()) {
      throw StateError(
        'Flutter iOS port forwarder is unavailable at ${iproxy.path}. '
        'Run `flutter precache --ios` and retry.',
      );
    }

    final environment = <String, String>{
      'DYLD_LIBRARY_PATH': <String>[
        'libimobiledevice',
        'libusbmuxd',
        'libplist',
        'openssl',
        'libimobiledeviceglue',
      ].map((name) => p.join(artifacts, name)).join(':'),
    };

    var hostPort = await _resolveHostPort(preferredHostPort);
    for (var attempt = 1; attempt <= _maxPortAllocationAttempts; attempt += 1) {
      if (_epoch != startEpoch) {
        throw StateError(
          'iOS port forwarder was closed while forwarding port $devicePort '
          'for $deviceId.',
        );
      }

      final process = await _processStarter(iproxy.path, <String>[
        '$hostPort:$devicePort',
        '--udid',
        deviceId,
      ], environment: environment);
      final forwarded = _IosForwardedPort(
        key: key,
        deviceId: deviceId,
        devicePort: devicePort,
        hostPort: hostPort,
        process: process,
      );
      try {
        await _waitUntilListening(forwarded);
        if (_epoch != startEpoch) {
          await _closeForward(forwarded);
          throw StateError(
            'iOS port forwarder was closed while forwarding port $devicePort '
            'for $deviceId.',
          );
        }
        _forwards[key] = forwarded;
        return hostPort;
      } on Object catch (error) {
        await _closeForward(forwarded);
        if (_epoch != startEpoch) {
          rethrow;
        }
        if (!_isPortConflictFailure(error, forwarded.diagnostics)) {
          rethrow;
        }
        if (attempt >= _maxPortAllocationAttempts) {
          throw StateError(
            'Unable to bind an available host port for iOS device $deviceId '
            '(devicePort=$devicePort) after $_maxPortAllocationAttempts '
            'attempts'
            '${forwarded.diagnostics.isEmpty ? '.' : ': ${forwarded.diagnostics}.'}',
          );
        }
        hostPort = await _hostPortAllocator();
      }
    }
    throw StateError('Unreachable iOS port allocation retry state.');
  }

  Future<void> removeForwarded({
    required String deviceId,
    required int hostPort,
  }) async {
    final entries = _forwards.values
        .where(
          (forward) =>
              forward.deviceId == deviceId && forward.hostPort == hostPort,
        )
        .toList(growable: false);
    for (final forward in entries) {
      _forwards.remove(forward.key);
      await _closeForward(forward);
    }
  }

  Future<void> close() async {
    _epoch += 1;
    final entries = _forwards.values.toList(growable: false);
    _forwards.clear();
    await Future.wait<void>(entries.map(_closeForward));
  }

  Future<int> _resolveHostPort(int preferredHostPort) async {
    if (preferredHostPort > 0 &&
        await _hostPortAvailabilityChecker(preferredHostPort)) {
      return preferredHostPort;
    }
    return _hostPortAllocator();
  }

  Future<void> _waitUntilListening(_IosForwardedPort forward) async {
    forward.attachOutputListeners();
    final deadline = DateTime.now().add(const Duration(seconds: 2));
    unawaited(
      forward.process.exitCode.then((code) {
        forward.exitCode = code;
      }),
    );
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(Duration.zero);
      final exitCode = forward.exitCode;
      if (exitCode != null) {
        await _throwExitedBeforeListening(forward, exitCode);
      }
      try {
        await _listenProbe(forward.hostPort);
        await Future<void>.delayed(Duration.zero);
        final postProbeExitCode = forward.exitCode;
        if (postProbeExitCode != null) {
          await _throwExitedBeforeListening(forward, postProbeExitCode);
        }
        return;
      } on SocketException {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }
    throw TimeoutException(
      'iproxy did not open host port ${forward.hostPort} for iOS device '
      '${forward.deviceId}.',
    );
  }

  Future<Never> _throwExitedBeforeListening(
    _IosForwardedPort forward,
    int exitCode,
  ) async {
    await forward.diagnosticsDone.timeout(
      const Duration(milliseconds: 50),
      onTimeout: () {},
    );
    throw StateError(
      'iproxy exited before forwarding iOS port ${forward.devicePort} '
      '(exitCode=$exitCode${forward.diagnostics.isEmpty ? '' : ': ${forward.diagnostics}'}).',
    );
  }

  Future<void> _closeForward(_IosForwardedPort forward) async {
    await forward.stdoutSubscription?.cancel();
    await forward.stderrSubscription?.cancel();
    if (!forward.process.kill(ProcessSignal.sigterm)) return;
    await Future.any<Object?>(<Future<Object?>>[
      forward.process.exitCode,
      Future<Object?>.delayed(const Duration(milliseconds: 500)),
    ]);
    if (forward.exitCode == null) {
      forward.process.kill(ProcessSignal.sigkill);
    }
  }

  static bool _isPortConflictFailure(Object error, String diagnostics) {
    if (error is SocketException &&
        (error.osError?.errorCode == 48 || error.osError?.errorCode == 98)) {
      return true;
    }
    return _iosPortConflictPattern.hasMatch(diagnostics) ||
        _iosPortConflictPattern.hasMatch(error.toString());
  }

  static String _forwardKey(String deviceId, int devicePort) =>
      '$deviceId:$devicePort';

  static Future<Process> _startProcess(
    String executable,
    List<String> arguments, {
    Map<String, String>? environment,
  }) {
    return cockpitStartIsolatedProcess(
      executable,
      arguments,
      environment: environment,
    );
  }

  static Future<void> _probeListeningPort(int hostPort) async {
    final socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      hostPort,
      timeout: const Duration(milliseconds: 100),
    );
    await socket.close();
  }

  static Future<bool> _isHostPortAvailable(int port) async {
    try {
      final socket = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        port,
      );
      await socket.close();
      return true;
    } on SocketException {
      return false;
    }
  }

  static Future<int> _allocateHostPort() async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    try {
      return socket.port;
    } finally {
      await socket.close();
    }
  }

  static String? _resolveFlutterRoot(String executable) {
    final value = executable.trim();
    final candidates = <String>[];
    if (value.isNotEmpty && (p.isAbsolute(value) || p.dirname(value) != '.')) {
      candidates.add(value);
    } else {
      final path = Platform.environment['PATH'];
      if (path != null) {
        for (final directory in path.split(':')) {
          if (directory.isNotEmpty) candidates.add(p.join(directory, value));
        }
      }
    }
    final flutterRoot = Platform.environment['FLUTTER_ROOT'];
    if (flutterRoot != null && flutterRoot.trim().isNotEmpty) {
      candidates.add(p.join(flutterRoot.trim(), 'bin', 'flutter'));
    }
    for (final candidate in candidates) {
      try {
        final resolved = File(candidate).resolveSymbolicLinksSync();
        final bin = p.dirname(resolved);
        if (p.basename(bin) == 'bin') return p.dirname(bin);
      } on FileSystemException {
        continue;
      }
    }
    return null;
  }
}

final RegExp _iosPortConflictPattern = RegExp(
  r'address already in use|port already in use|failed to bind|cannot bind|unable to bind|bind error|eaddrinuse',
  caseSensitive: false,
);

final class _IosForwardedPort {
  _IosForwardedPort({
    required this.key,
    required this.deviceId,
    required this.devicePort,
    required this.hostPort,
    required this.process,
  });

  final String key;
  final String deviceId;
  final int devicePort;
  final int hostPort;
  final Process process;
  final Completer<void> _stdoutDone = Completer<void>();
  final Completer<void> _stderrDone = Completer<void>();
  StreamSubscription<List<int>>? stdoutSubscription;
  StreamSubscription<List<int>>? stderrSubscription;
  int? exitCode;
  final StringBuffer _diagnosticBuffer = StringBuffer();

  String get diagnostics => _diagnosticBuffer.toString().trim();

  Future<void> get diagnosticsDone async {
    await Future.wait<void>(<Future<void>>[
      _stdoutDone.future,
      _stderrDone.future,
    ]);
  }

  void attachOutputListeners() {
    stdoutSubscription = process.stdout.listen(
      appendDiagnostic,
      onDone: () {
        if (!_stdoutDone.isCompleted) _stdoutDone.complete();
      },
      onError: (_) {
        if (!_stdoutDone.isCompleted) _stdoutDone.complete();
      },
    );
    stderrSubscription = process.stderr.listen(
      appendDiagnostic,
      onDone: () {
        if (!_stderrDone.isCompleted) _stderrDone.complete();
      },
      onError: (_) {
        if (!_stderrDone.isCompleted) _stderrDone.complete();
      },
    );
  }

  void appendDiagnostic(List<int> bytes) {
    if (_diagnosticBuffer.length >= 400) return;
    final text = utf8.decode(bytes, allowMalformed: true).trim();
    if (text.isEmpty) return;
    _diagnosticBuffer.write(
      text.substring(
        0,
        text.length > 400 - _diagnosticBuffer.length
            ? 400 - _diagnosticBuffer.length
            : text.length,
      ),
    );
  }
}
