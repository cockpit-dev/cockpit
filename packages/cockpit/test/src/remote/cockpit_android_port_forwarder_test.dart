import 'dart:async';
import 'dart:io';

import 'package:cockpit/cockpit.dart';
import 'package:test/test.dart';

void main() {
  test(
    'reuses an existing forward when the device port is already mapped',
    () async {
      final invocations = <List<String>>[];
      final forwarder = CockpitAndroidPortForwarder(
        processRunner: (executable, arguments) async {
          invocations.add(arguments);
          if (arguments.last == '--list') {
            return ProcessResult(
              0,
              0,
              'emulator-5554 tcp:48000 tcp:47331\n',
              '',
            );
          }
          throw StateError('forward should not be called when mapping exists');
        },
      );

      final hostPort = await forwarder.ensureForwarded(
        deviceId: 'emulator-5554',
        preferredHostPort: 47331,
        devicePort: 47331,
      );

      expect(hostPort, 48000);
      expect(invocations, <List<String>>[
        <String>['-s', 'emulator-5554', 'forward', '--list'],
      ]);
    },
  );

  test(
    'allocates a fallback host port when the preferred port is unavailable',
    () async {
      final invocations = <List<String>>[];
      final forwarder = CockpitAndroidPortForwarder(
        processRunner: (executable, arguments) async {
          invocations.add(arguments);
          if (arguments.last == '--list') {
            return ProcessResult(0, 0, '', '');
          }
          return ProcessResult(0, 0, '', '');
        },
        hostPortAllocator: () async => 48001,
        hostPortAvailabilityChecker: (port) async => port != 47331,
      );

      final hostPort = await forwarder.ensureForwarded(
        deviceId: 'emulator-5554',
        preferredHostPort: 47331,
        devicePort: 47331,
      );

      expect(hostPort, 48001);
      expect(invocations, <List<String>>[
        <String>['-s', 'emulator-5554', 'forward', '--list'],
        <String>['-s', 'emulator-5554', 'forward', 'tcp:48001', 'tcp:47331'],
      ]);
    },
  );

  test(
    'retries with a fresh ephemeral port on adb bind conflict and skips preferredPort 0',
    () async {
      final invocations = <List<String>>[];
      final allocated = <int>[48010, 48011];
      var forwardAttempts = 0;
      final forwarder = CockpitAndroidPortForwarder(
        processRunner: (executable, arguments) async {
          invocations.add(arguments);
          if (arguments.last == '--list') {
            return ProcessResult(0, 0, '', '');
          }
          forwardAttempts += 1;
          if (forwardAttempts == 1) {
            return ProcessResult(
              0,
              1,
              '',
              'error: cannot bind listener: Address already in use',
            );
          }
          return ProcessResult(0, 0, '', '');
        },
        hostPortAllocator: () async => allocated.removeAt(0),
        hostPortAvailabilityChecker: (_) async =>
            throw StateError('must not probe port 0'),
      );

      final hostPort = await forwarder.ensureForwarded(
        deviceId: 'emulator-5554',
        preferredHostPort: 0,
        devicePort: 47331,
      );

      expect(hostPort, 48011);
      expect(invocations, <List<String>>[
        <String>['-s', 'emulator-5554', 'forward', '--list'],
        <String>['-s', 'emulator-5554', 'forward', 'tcp:48010', 'tcp:47331'],
        <String>['-s', 'emulator-5554', 'forward', '--list'],
        <String>['-s', 'emulator-5554', 'forward', 'tcp:48011', 'tcp:47331'],
      ]);
    },
  );

  test(
    'throws bounded error when adb bind conflicts exhaust retries and fails fast on unrelated errors',
    () async {
      var nextPort = 49001;
      var attempts = 0;
      final exhausted = CockpitAndroidPortForwarder(
        processRunner: (executable, arguments) async {
          if (arguments.last == '--list') {
            return ProcessResult(0, 0, '', '');
          }
          attempts += 1;
          return ProcessResult(0, 1, '', 'cannot bind: Address already in use');
        },
        hostPortAllocator: () async => nextPort++,
        hostPortAvailabilityChecker: (_) async => true,
        maxPortAllocationAttempts: 2,
      );

      await expectLater(
        exhausted.ensureForwarded(
          deviceId: 'emulator-5554',
          preferredHostPort: 49000,
          devicePort: 47331,
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('after 2 attempts'),
          ),
        ),
      );
      expect(attempts, 2);

      var unrelatedAttempts = 0;
      final unrelated = CockpitAndroidPortForwarder(
        processRunner: (executable, arguments) async {
          if (arguments.last == '--list') {
            return ProcessResult(0, 0, '', '');
          }
          unrelatedAttempts += 1;
          return ProcessResult(0, 1, '', "device 'emulator-5554' not found");
        },
        hostPortAvailabilityChecker: (_) async => true,
      );

      await expectLater(
        unrelated.ensureForwarded(
          deviceId: 'emulator-5554',
          preferredHostPort: 49010,
          devicePort: 47331,
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('not found'),
          ),
        ),
      );
      expect(unrelatedAttempts, 1);
    },
  );

  test(
    'deduplicates concurrent ensureForwarded calls for the same device and port',
    () async {
      final gate = Completer<void>();
      var listCalls = 0;
      var forwardCalls = 0;
      final forwarder = CockpitAndroidPortForwarder(
        processRunner: (executable, arguments) async {
          if (arguments.last == '--list') {
            listCalls += 1;
            await gate.future;
            return ProcessResult(0, 0, '', '');
          }
          forwardCalls += 1;
          return ProcessResult(0, 0, '', '');
        },
        hostPortAvailabilityChecker: (_) async => true,
      );

      final first = forwarder.ensureForwarded(
        deviceId: 'emulator-5554',
        preferredHostPort: 49100,
        devicePort: 47331,
      );
      final second = forwarder.ensureForwarded(
        deviceId: 'emulator-5554',
        preferredHostPort: 49109,
        devicePort: 47331,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      gate.complete();

      expect(await Future.wait<int>(<Future<int>>[first, second]), <int>[
        49100,
        49100,
      ]);
      expect(listCalls, 1);
      expect(forwardCalls, 1);
    },
  );
}
