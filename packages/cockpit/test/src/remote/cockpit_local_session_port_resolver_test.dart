import 'dart:io';

import 'package:cockpit/src/remote/cockpit_local_session_port_resolver.dart';
import 'package:test/test.dart';

void main() {
  test('Supervisor-granted port cannot silently fall back', () async {
    var allocations = 0;
    await expectLater(
      cockpitResolveLocalSessionPort(
        platform: 'macos',
        deviceId: 'macos',
        preferredPort: 41000,
        allowFallbackAllocation: false,
        portAvailabilityChecker: (_) async => false,
        portAllocator: () async {
          allocations += 1;
          return 41001;
        },
      ),
      throwsA(isA<SocketException>()),
    );
    expect(allocations, 0);
  });

  test('legacy callers retain fallback allocation by default', () async {
    expect(
      await cockpitResolveLocalSessionPort(
        platform: 'macos',
        deviceId: 'macos',
        preferredPort: 41000,
        portAvailabilityChecker: (_) async => false,
        portAllocator: () async => 41001,
      ),
      41001,
    );
  });

  test(
    'retries fallback allocation after SocketException or invalid port',
    () async {
      var attempt = 0;
      final port = await cockpitResolveLocalSessionPort(
        platform: 'macos',
        deviceId: 'macos',
        preferredPort: 41000,
        portAvailabilityChecker: (_) async => false,
        portAllocator: () async {
          attempt += 1;
          if (attempt == 1) {
            throw const SocketException('port stolen');
          }
          if (attempt == 2) {
            return 41000;
          }
          return 41002;
        },
      );

      expect(port, 41002);
      expect(attempt, 3);
    },
  );

  test(
    'throws bounded SocketException when fallback retries are exhausted',
    () async {
      var attempts = 0;
      await expectLater(
        cockpitResolveLocalSessionPort(
          platform: 'macos',
          deviceId: 'macos',
          preferredPort: 0,
          maxAllocationAttempts: 2,
          portAvailabilityChecker: (_) async => true,
          portAllocator: () async {
            attempts += 1;
            throw const SocketException('bind failed');
          },
        ),
        throwsA(
          isA<SocketException>().having(
            (error) => error.message,
            'message',
            contains('after 2 attempts'),
          ),
        ),
      );
      expect(attempts, 2);

      await expectLater(
        cockpitResolveLocalSessionPort(
          platform: 'macos',
          deviceId: 'macos',
          preferredPort: 41000,
          maxAllocationAttempts: 0,
        ),
        throwsA(isA<ArgumentError>()),
      );
    },
  );
}
