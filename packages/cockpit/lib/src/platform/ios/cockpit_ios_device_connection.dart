import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../session/cockpit_session_process_runner.dart';

typedef CockpitIosDeviceConnectionProcessRunner =
    Future<ProcessResult> Function(
      String executable,
      List<String> arguments, {
      String? workingDirectory,
    });

final RegExp _iosUuidPattern = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);

bool cockpitLooksLikeIosSimulatorDeviceId(
  String deviceId, {
  bool? isSimulator,
  bool? isPhysical,
}) {
  if (isSimulator != null) {
    return isSimulator;
  }
  if (isPhysical != null) {
    return !isPhysical;
  }
  final normalized = deviceId.trim().toLowerCase();
  if (normalized == 'booted' ||
      normalized == 'simulator' ||
      normalized == 'ios-simulator') {
    return true;
  }
  return _iosUuidPattern.hasMatch(normalized);
}

bool cockpitIsIosSimulatorTarget(
  String deviceId, {
  Map<String, Object?> metadata = const <String, Object?>{},
}) {
  final isSimulator = metadata['isSimulator'];
  final isPhysical = metadata['isPhysical'];
  return cockpitLooksLikeIosSimulatorDeviceId(
    deviceId,
    isSimulator: isSimulator is bool ? isSimulator : null,
    isPhysical: isPhysical is bool ? isPhysical : null,
  );
}

final class CockpitIosDeviceConnection {
  const CockpitIosDeviceConnection({
    required this.isPhysical,
    this.tunnelIpAddress,
    this.transportType,
  });

  final bool isPhysical;
  final String? tunnelIpAddress;
  final String? transportType;

  bool get hasReachableTunnel =>
      isPhysical &&
      tunnelIpAddress != null &&
      tunnelIpAddress!.trim().isNotEmpty;

  bool get isWired => transportType?.trim().toLowerCase() == 'wired';

  factory CockpitIosDeviceConnection.fromDevicectlJson(
    Map<String, Object?> json,
  ) {
    final connectionProperties =
        json['connectionProperties'] as Map<Object?, Object?>?;
    final hardwareProperties =
        json['hardwareProperties'] as Map<Object?, Object?>?;
    final reality = '${hardwareProperties?['reality'] ?? ''}'.trim();
    final tunnelIpAddress = '${connectionProperties?['tunnelIPAddress'] ?? ''}'
        .trim();
    final transportType = '${connectionProperties?['transportType'] ?? ''}'
        .trim();
    return CockpitIosDeviceConnection(
      isPhysical: reality == 'physical',
      tunnelIpAddress: tunnelIpAddress.isEmpty ? null : tunnelIpAddress,
      transportType: transportType.isEmpty ? null : transportType,
    );
  }
}

final class CockpitIosDeviceConnectionProbe {
  CockpitIosDeviceConnectionProbe({
    CockpitIosDeviceConnectionProcessRunner processRunner = _runProcess,
    String Function()? tempDirectoryPathProvider,
  }) : _processRunner = processRunner,
       _tempDirectoryPathProvider =
           tempDirectoryPathProvider ?? (() => Directory.systemTemp.path);

  final CockpitIosDeviceConnectionProcessRunner _processRunner;
  final String Function() _tempDirectoryPathProvider;

  Future<CockpitIosDeviceConnection?> probe(String deviceId) async {
    final baseDirectory = Directory(_tempDirectoryPathProvider());
    await baseDirectory.create(recursive: true);
    final outputDirectory = await baseDirectory.createTemp(
      'flutter_cockpit_ios_device_${_safeFileComponent(deviceId)}_',
    );
    final outputFile = File(p.join(outputDirectory.path, 'device.json'));
    try {
      final ProcessResult result;
      try {
        result = await _processRunner('xcrun', <String>[
          'devicectl',
          'device',
          'info',
          'details',
          '--device',
          deviceId,
          '--json-output',
          outputFile.path,
        ]);
      } on ProcessException catch (_) {
        return null;
      } on TimeoutException catch (_) {
        return null;
      }
      if (result.exitCode != 0 || !outputFile.existsSync()) {
        return null;
      }

      final decoded = jsonDecode(await outputFile.readAsString());
      if (decoded is! Map<Object?, Object?>) {
        return null;
      }
      final resultJson = decoded['result'];
      if (resultJson is! Map<Object?, Object?>) {
        return null;
      }
      return CockpitIosDeviceConnection.fromDevicectlJson(
        Map<String, Object?>.from(resultJson),
      );
    } finally {
      if (outputDirectory.existsSync()) {
        try {
          await outputDirectory.delete(recursive: true);
        } on Object {
          // Best-effort cleanup for temp device detail probes.
        }
      }
    }
  }

  static Future<ProcessResult> _runProcess(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
  }) {
    return cockpitRunProcessWithTimeout(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      timeout: const Duration(seconds: 15),
    );
  }
}

String _safeFileComponent(String value) {
  return value.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
}
