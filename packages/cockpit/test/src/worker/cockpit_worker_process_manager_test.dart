import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/infrastructure/cockpit_process_manager.dart';
import 'package:cockpit/src/worker/cockpit_worker_process_manager.dart';
import 'package:test/test.dart';

void main() {
  test('preserves small stdout and stderr output unchanged', () async {
    final manager = CockpitWorkerProcessManager(
      maxOutputBytes: 1024,
      delegate: _FakeProcessManager(
        starter: () {
          final process = _FakeProcess();
          scheduleMicrotask(() {
            process.stdoutController.add(utf8.encode('hello stdout'));
            process.stderrController.add(utf8.encode('hello stderr'));
            process.close(0);
          });
          return process;
        },
      ),
    );

    final result = await manager.run(
      'echo',
      const <String>[],
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );

    expect(result.exitCode, 0);
    expect(result.stdout, 'hello stdout');
    expect(result.stderr, 'hello stderr');
  });

  test(
    'bounds huge stdout and stderr streams and preserves the tail with notice',
    () async {
      const cap = 128;
      const chunkCount = 40;
      const chunkSize = 64; // 2560 bytes per stream (20x cap).
      final manager = CockpitWorkerProcessManager(
        maxOutputBytes: cap,
        delegate: _FakeProcessManager(
          starter: () {
            final process = _FakeProcess();
            scheduleMicrotask(() async {
              for (var i = 0; i < chunkCount; i += 1) {
                final label = i.toString().padLeft(2, '0');
                final payload = List<int>.filled(
                  chunkSize,
                  i == chunkCount - 1 ? 0x5A : label.codeUnitAt(1),
                );
                process.stdoutController.add(payload);
                process.stderrController.add(payload);
                await Future<void>.delayed(Duration.zero);
              }
              process.close(0);
            });
            return process;
          },
        ),
      );

      final result = await manager.run(
        'chatty',
        const <String>[],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );

      final expectedDiscarded = chunkCount * chunkSize - cap;
      final expectedHeader =
          '[flutter_cockpit output truncated: kept last $cap bytes, '
          'discarded $expectedDiscarded bytes]\n';
      expect(result.exitCode, 0);
      expect(result.stdout, startsWith(expectedHeader));
      expect(result.stderr, startsWith(expectedHeader));
      final stdoutTail = (result.stdout as String).substring(
        expectedHeader.length,
      );
      expect(stdoutTail.length, cap);
      expect(stdoutTail, endsWith(String.fromCharCodes(List.filled(64, 0x5A))));

      final rawResult = await CockpitWorkerProcessManager(
        maxOutputBytes: cap,
        delegate: _FakeProcessManager(
          starter: () {
            final process = _FakeProcess();
            scheduleMicrotask(() {
              process.stdoutController.add(List<int>.filled(1024, 0x41));
              process.stderrController.add(List<int>.filled(1024, 0x42));
              process.close(0);
            });
            return process;
          },
        ),
      ).run('chatty-raw', const <String>[]);
      final rawStdout = rawResult.stdout as List<int>;
      final rawStderr = rawResult.stderr as List<int>;
      expect(
        rawStdout.length,
        lessThanOrEqualTo(cap + expectedHeader.length + 16),
      );
      expect(
        rawStderr.length,
        lessThanOrEqualTo(cap + expectedHeader.length + 16),
      );
    },
  );

  test(
    'decodes UTF-8 safely when truncation splits a multibyte sequence',
    () async {
      final manager = CockpitWorkerProcessManager(
        maxOutputBytes: 5,
        delegate: _FakeProcessManager(
          starter: () {
            final process = _FakeProcess();
            scheduleMicrotask(() {
              // '你好' is 6 bytes in UTF-8; keeping last 5 bytes splits '你'.
              process.stdoutController.add(utf8.encode('你好'));
              process.close(0);
            });
            return process;
          },
        ),
      );

      final result = await manager.run(
        'utf8-split',
        const <String>[],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );

      expect(result.exitCode, 0);
      expect(result.stdout, contains('discarded 1 bytes'));
      expect(result.stdout, endsWith('好'));
    },
  );

  test('cancels stream collectors if process exitCode fails', () async {
    final process = _FakeProcess();
    final manager = CockpitWorkerProcessManager(
      maxOutputBytes: 128,
      delegate: _FakeProcessManager(starter: () => process),
    );

    final runFuture = manager.run('failing', const <String>[]);
    await Future<void>.delayed(Duration.zero);
    process.exitCompleter.completeError(StateError('wait failed'));

    await expectLater(runFuture, throwsA(isA<StateError>()));
    expect(process.stdoutController.hasListener, isFalse);
    expect(process.stderrController.hasListener, isFalse);
    await process.stdoutController.close();
    await process.stderrController.close();
  });
}

final class _FakeProcessManager implements CockpitProcessManager {
  const _FakeProcessManager({required this.starter});

  final Process Function() starter;

  @override
  Future<ProcessResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool runInShell = false,
    Encoding? stdoutEncoding,
    Encoding? stderrEncoding,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<Process> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool runInShell = false,
    ProcessStartMode mode = ProcessStartMode.normal,
  }) async => starter();
}

final class _FakeProcess implements Process {
  final StreamController<List<int>> stdoutController =
      StreamController<List<int>>();
  final StreamController<List<int>> stderrController =
      StreamController<List<int>>();
  final Completer<int> exitCompleter = Completer<int>();

  void close(int code) {
    unawaited(stdoutController.close());
    unawaited(stderrController.close());
    if (!exitCompleter.isCompleted) {
      exitCompleter.complete(code);
    }
  }

  @override
  Future<int> get exitCode => exitCompleter.future;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => true;

  @override
  int get pid => 4242;

  @override
  Stream<List<int>> get stderr => stderrController.stream;

  @override
  IOSink get stdin => throw UnimplementedError();

  @override
  Stream<List<int>> get stdout => stdoutController.stream;
}
