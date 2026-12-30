// ignore_for_file: deprecated_member_use

import 'dart:io';

import '../session/cockpit_session_process_runner.dart';

typedef CockpitProcessRunner =
    Future<ProcessResult> Function(String executable, List<String> arguments);
typedef CockpitHostPortAllocator = Future<int> Function();
typedef CockpitHostPortAvailabilityChecker = Future<bool> Function(int port);

final RegExp _adbPortConflictPattern = RegExp(
  r'address already in use|port already in use|cannot bind|unable to bind|failed to bind|eaddrinuse',
  caseSensitive: false,
);

class CockpitAndroidPortForwarder {
  const CockpitAndroidPortForwarder({
    CockpitProcessRunner processRunner = _runAdbProcess,
    CockpitHostPortAllocator hostPortAllocator = _allocateHostPort,
    CockpitHostPortAvailabilityChecker hostPortAvailabilityChecker =
        _isHostPortAvailable,
    int maxPortAllocationAttempts = 5,
  }) : assert(maxPortAllocationAttempts >= 1),
       _processRunner = processRunner,
       _hostPortAllocator = hostPortAllocator,
       _hostPortAvailabilityChecker = hostPortAvailabilityChecker,
       _maxPortAllocationAttempts = maxPortAllocationAttempts;

  final CockpitProcessRunner _processRunner;
  final CockpitHostPortAllocator _hostPortAllocator;
  final CockpitHostPortAvailabilityChecker _hostPortAvailabilityChecker;
  final int _maxPortAllocationAttempts;

  static final Map<(CockpitProcessRunner, String, int), Future<int>> _inFlight =
      <(CockpitProcessRunner, String, int), Future<int>>{};

  Future<int> ensureForwarded({
    required String deviceId,
    required int preferredHostPort,
    required int devicePort,
  }) async {
    final key = (_processRunner, deviceId, devicePort);
    final inFlight = _inFlight[key];
    if (inFlight != null) {
      return inFlight;
    }

    final setup = _ensureForwardedOnce(
      deviceId: deviceId,
      preferredHostPort: preferredHostPort,
      devicePort: devicePort,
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

  Future<int> _ensureForwardedOnce({
    required String deviceId,
    required int preferredHostPort,
    required int devicePort,
  }) async {
    final existingHostPort = await _existingHostPort(
      deviceId: deviceId,
      devicePort: devicePort,
    );
    if (existingHostPort != null) {
      return existingHostPort;
    }

    var hostPort = await _resolvedHostPort(preferredHostPort);
    for (var attempt = 1; attempt <= _maxPortAllocationAttempts; attempt += 1) {
      final result = await _processRunner('adb', <String>[
        '-s',
        deviceId,
        'forward',
        'tcp:$hostPort',
        'tcp:$devicePort',
      ]);

      if (result.exitCode == 0) {
        return hostPort;
      }

      final forwardedAfterFailure = await _existingHostPort(
        deviceId: deviceId,
        devicePort: devicePort,
      );
      if (forwardedAfterFailure != null) {
        return forwardedAfterFailure;
      }

      final diagnostic = '${result.stderr ?? result.stdout}'.trim();
      if (_adbPortConflictPattern.hasMatch(diagnostic)) {
        if (attempt < _maxPortAllocationAttempts) {
          hostPort = await _hostPortAllocator();
          continue;
        }
        throw StateError(
          'Unable to allocate an available host port for adb forward on '
          '$deviceId (devicePort=$devicePort) after '
          '$_maxPortAllocationAttempts attempts: $diagnostic',
        );
      }
      throw StateError(
        'adb forward failed for $deviceId: ${result.stderr ?? result.stdout}',
      );
    }
    throw StateError('Unreachable adb port allocation retry state.');
  }

  Future<void> removeForwarded({
    required String deviceId,
    required int hostPort,
  }) async {
    final result = await _processRunner('adb', <String>[
      '-s',
      deviceId,
      'forward',
      '--remove',
      'tcp:$hostPort',
    ]);
    if (result.exitCode != 0) {
      throw StateError(
        'adb forward --remove failed for $deviceId: '
        '${result.stderr ?? result.stdout}',
      );
    }
  }

  Future<int> _resolvedHostPort(int preferredHostPort) async {
    if (preferredHostPort > 0 &&
        await _hostPortAvailabilityChecker(preferredHostPort)) {
      return preferredHostPort;
    }
    return _hostPortAllocator();
  }

  Future<int?> _existingHostPort({
    required String deviceId,
    required int devicePort,
  }) async {
    final result = await _processRunner('adb', <String>[
      '-s',
      deviceId,
      'forward',
      '--list',
    ]);
    if (result.exitCode != 0) {
      throw StateError(
        'adb forward --list failed for $deviceId: ${result.stderr ?? result.stdout}',
      );
    }

    final deviceSpec = 'tcp:$devicePort';
    final lines = '${result.stdout}'.trim().split('\n');
    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        continue;
      }

      final parts = trimmed.split(RegExp(r'\s+'));
      if (parts.length < 3 ||
          parts[0] != deviceId ||
          parts[2] != deviceSpec ||
          !parts[1].startsWith('tcp:')) {
        continue;
      }

      return int.parse(parts[1].substring(4));
    }

    return null;
  }

  static Future<int> _allocateHostPort() async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    try {
      return socket.port;
    } finally {
      await socket.close();
    }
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
}

Future<ProcessResult> _runAdbProcess(
  String executable,
  List<String> arguments,
) => cockpitRunProcessWithTimeout(
  executable,
  arguments,
  timeout: const Duration(seconds: 8),
);
