import 'dart:io';

import '../platform/ios/cockpit_ios_device_connection.dart';
import 'cockpit_android_port_forwarder.dart';

Future<int> cockpitResolveLocalSessionPort({
  required String platform,
  required String deviceId,
  required int preferredPort,
  bool allowFallbackAllocation = true,
  int maxAllocationAttempts = 5,
  CockpitHostPortAllocator portAllocator = cockpitAllocateHostPort,
  CockpitHostPortAvailabilityChecker portAvailabilityChecker =
      cockpitIsHostPortAvailable,
}) async {
  if (maxAllocationAttempts < 1) {
    throw ArgumentError.value(
      maxAllocationAttempts,
      'maxAllocationAttempts',
      'Must be at least 1.',
    );
  }
  if (!_usesHostVisibleSessionPort(platform: platform, deviceId: deviceId)) {
    return preferredPort;
  }

  if (preferredPort > 0 && await portAvailabilityChecker(preferredPort)) {
    return preferredPort;
  }

  if (!allowFallbackAllocation) {
    throw const SocketException(
      'Supervisor-granted session port is unavailable after handoff.',
    );
  }

  SocketException? lastSocketError;
  for (var attempt = 1; attempt <= maxAllocationAttempts; attempt += 1) {
    try {
      final candidate = await portAllocator();
      if (candidate > 0 && candidate <= 65535 && candidate != preferredPort) {
        return candidate;
      }
      lastSocketError = SocketException(
        'Allocated invalid or conflicting host port $candidate.',
      );
    } on SocketException catch (error) {
      lastSocketError = error;
    }
  }

  throw SocketException(
    'Unable to allocate an available local session port after '
    '$maxAllocationAttempts attempts'
    '${lastSocketError == null ? '.' : ': ${lastSocketError.message}'}',
  );
}

bool _usesHostVisibleSessionPort({
  required String platform,
  required String deviceId,
}) {
  if (platform == 'android') {
    return false;
  }
  if (platform == 'ios' && !cockpitLooksLikeIosSimulatorDeviceId(deviceId)) {
    return false;
  }
  return true;
}

Future<int> cockpitAllocateHostPort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  try {
    return socket.port;
  } finally {
    await socket.close();
  }
}

Future<bool> cockpitIsHostPortAvailable(int port) async {
  try {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
    await socket.close();
    return true;
  } on SocketException {
    return false;
  }
}
