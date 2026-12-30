import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/remote/cockpit_ios_port_forwarder.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory fakeFlutterRoot;
  late String fakeFlutterExecutable;

  setUp(() async {
    fakeFlutterRoot = await Directory.systemTemp.createTemp('cockpit-ios-sdk-');
    fakeFlutterExecutable = p.join(fakeFlutterRoot.path, 'bin', 'flutter');
    File(fakeFlutterExecutable)
      ..createSync(recursive: true)
      ..writeAsStringSync('#!/bin/sh\n');
    File(
        p.join(
          fakeFlutterRoot.path,
          'bin',
          'cache',
          'artifacts',
          'libusbmuxd',
          'iproxy',
        ),
      )
      ..createSync(recursive: true)
      ..writeAsStringSync('#!/bin/sh\n');
  });

  tearDown(() async {
    if (fakeFlutterRoot.existsSync()) {
      await fakeFlutterRoot.delete(recursive: true);
    }
  });

  test('reuses a live forward and restarts after unexpected exit', () async {
    final started = <_FakeProcess>[];
    final forwarder = CockpitIosPortForwarder(
      flutterExecutableResolver: () => fakeFlutterExecutable,
      hostPortAvailabilityChecker: (_) async => true,
      listenProbe: (_) async {},
      processStarter: (executable, arguments, {environment}) async {
        final process = _FakeProcess();
        started.add(process);
        return process;
      },
    );
    addTearDown(forwarder.close);

    final first = await forwarder.ensureForwarded(
      deviceId: 'ios-device-1',
      preferredHostPort: 45001,
      devicePort: 45001,
    );
    final second = await forwarder.ensureForwarded(
      deviceId: 'ios-device-1',
      preferredHostPort: 45002,
      devicePort: 45001,
    );
    expect(first, 45001);
    expect(second, 45001);
    expect(started, hasLength(1));

    started.single.finish(1);
    await Future<void>.delayed(Duration.zero);

    final restarted = await forwarder.ensureForwarded(
      deviceId: 'ios-device-1',
      preferredHostPort: 45003,
      devicePort: 45001,
    );
    expect(restarted, 45003);
    expect(started, hasLength(2));
  });

  test('retries with a fresh ephemeral port on iproxy bind conflict', () async {
    final allocatedPorts = <int>[46002, 46003];
    final attemptedArgs = <List<String>>[];
    var attempt = 0;
    final forwarder = CockpitIosPortForwarder(
      flutterExecutableResolver: () => fakeFlutterExecutable,
      hostPortAvailabilityChecker: (_) async => true,
      hostPortAllocator: () async => allocatedPorts.removeAt(0),
      listenProbe: (_) async {},
      processStarter: (executable, arguments, {environment}) async {
        attemptedArgs.add(arguments);
        attempt += 1;
        final process = _FakeProcess();
        if (attempt == 1) {
          process.emitStderr('bind: Address already in use\n');
          process.finish(1);
        }
        return process;
      },
    );
    addTearDown(forwarder.close);

    final hostPort = await forwarder.ensureForwarded(
      deviceId: 'ios-device-1',
      preferredHostPort: 46001,
      devicePort: 46001,
    );

    expect(hostPort, 46002);
    expect(attemptedArgs, <List<String>>[
      <String>['46001:46001', '--udid', 'ios-device-1'],
      <String>['46002:46001', '--udid', 'ios-device-1'],
    ]);
  });

  test(
    'throws a bounded error when port conflicts exhaust retries and skips retry on unrelated failures',
    () async {
      var nextPort = 47002;
      var attempts = 0;
      final exhaustedForwarder = CockpitIosPortForwarder(
        flutterExecutableResolver: () => fakeFlutterExecutable,
        hostPortAvailabilityChecker: (_) async => true,
        hostPortAllocator: () async => nextPort++,
        listenProbe: (_) async {},
        maxPortAllocationAttempts: 3,
        processStarter: (executable, arguments, {environment}) async {
          attempts += 1;
          final process = _FakeProcess()
            ..emitStderr('Unable to bind socket: Address already in use\n')
            ..finish(1);
          return process;
        },
      );
      await expectLater(
        exhaustedForwarder.ensureForwarded(
          deviceId: 'ios-device-1',
          preferredHostPort: 47001,
          devicePort: 47001,
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('after 3 attempts'),
          ),
        ),
      );
      expect(attempts, 3);

      var unrelatedAttempts = 0;
      final unrelatedForwarder = CockpitIosPortForwarder(
        flutterExecutableResolver: () => fakeFlutterExecutable,
        hostPortAvailabilityChecker: (_) async => true,
        listenProbe: (_) async {},
        processStarter: (executable, arguments, {environment}) async {
          unrelatedAttempts += 1;
          return _FakeProcess()
            ..emitStderr('No device found with udid ios-device-1\n')
            ..finish(1);
        },
      );
      await expectLater(
        unrelatedForwarder.ensureForwarded(
          deviceId: 'ios-device-1',
          preferredHostPort: 47010,
          devicePort: 47010,
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('No device found'),
          ),
        ),
      );
      expect(unrelatedAttempts, 1);
    },
  );

  test(
    'deduplicates concurrent ensureForwarded calls for the same device and port',
    () async {
      final startGate = Completer<void>();
      var spawnCount = 0;
      final forwarder = CockpitIosPortForwarder(
        flutterExecutableResolver: () => fakeFlutterExecutable,
        hostPortAvailabilityChecker: (_) async => true,
        listenProbe: (_) async => startGate.future,
        processStarter: (executable, arguments, {environment}) async {
          spawnCount += 1;
          return _FakeProcess();
        },
      );
      addTearDown(forwarder.close);

      final first = forwarder.ensureForwarded(
        deviceId: 'ios-device-1',
        preferredHostPort: 48001,
        devicePort: 48001,
      );
      final second = forwarder.ensureForwarded(
        deviceId: 'ios-device-1',
        preferredHostPort: 48009,
        devicePort: 48001,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(spawnCount, 1);

      startGate.complete();
      final ports = await Future.wait<int>(<Future<int>>[first, second]);
      expect(ports, <int>[48001, 48001]);
      expect(spawnCount, 1);
    },
  );

  test(
    'close during in-flight setup terminates the process without registering it',
    () async {
      final probeGate = Completer<void>();
      final spawned = _FakeProcess();
      final forwarder = CockpitIosPortForwarder(
        flutterExecutableResolver: () => fakeFlutterExecutable,
        hostPortAvailabilityChecker: (_) async => true,
        listenProbe: (_) => probeGate.future,
        processStarter: (executable, arguments, {environment}) async => spawned,
      );

      final pending = forwarder.ensureForwarded(
        deviceId: 'ios-device-1',
        preferredHostPort: 49001,
        devicePort: 49001,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await forwarder.close();
      probeGate.complete();

      await expectLater(
        pending,
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('closed'),
          ),
        ),
      );
      expect(spawned.killSignals, contains(ProcessSignal.sigterm));
    },
  );
}

final class _FakeProcess implements Process {
  final StreamController<List<int>> _stdout = StreamController<List<int>>();
  final StreamController<List<int>> _stderr = StreamController<List<int>>();
  final Completer<int> _exitCode = Completer<int>();
  final List<ProcessSignal> killSignals = <ProcessSignal>[];

  void emitStderr(String text) {
    _stderr.add(utf8.encode(text));
  }

  void finish(int code) {
    if (!_exitCode.isCompleted) {
      _exitCode.complete(code);
    }
    if (!_stdout.isClosed) {
      unawaited(_stdout.close());
    }
    if (!_stderr.isClosed) {
      unawaited(_stderr.close());
    }
  }

  @override
  Future<int> get exitCode => _exitCode.future;

  @override
  int get pid => 1234;

  @override
  IOSink get stdin => throw UnsupportedError('stdin is not used');

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killSignals.add(signal);
    finish(0);
    return true;
  }
}
