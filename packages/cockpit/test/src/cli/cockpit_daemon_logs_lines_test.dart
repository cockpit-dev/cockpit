import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:cockpit/src/cli/cockpit_cli_runtime.dart';
import 'package:cockpit/src/cli/cockpit_command_runner.dart';
import 'package:cockpit/src/cli/commands/daemon_commands.dart';
import 'package:cockpit/src/foundation/cockpit_home.dart';
import 'package:cockpit/src/foundation/cockpit_locked_json_store.dart';
import 'package:cockpit/src/foundation/cockpit_permissions.dart';
import 'package:cockpit/src/supervisor/cockpit_daemon_client.dart';
import 'package:cockpit/src/supervisor/cockpit_supervisor_api_client.dart';
import 'package:test/test.dart';

void main() {
  late Directory home;
  late CockpitSupervisorApiClient client;

  setUp(() async {
    home = await Directory.systemTemp.createTemp('cockpit_daemon_logs');
    await File('${home.path}${Platform.pathSeparator}daemon.log').writeAsString(
      List<String>.generate(
        2500,
        (index) => 'line-${index + 1}',
        growable: false,
      ).join('\n'),
    );
    client = CockpitSupervisorApiClient(
      lifecycle: CockpitDaemonLifecycleClient(
        paths: CockpitHomePaths(home.path),
        executable: 'dart',
        daemonArguments: const <String>['run', 'cockpit_daemon'],
        restartArguments: const <String>[],
        permissionHardener: const CockpitPosixPermissionHardener(),
        directorySyncer: _NoopDirectorySyncer(),
        requiredEngineVersion: '4.10.0',
      ),
    );
    addTearDown(() async {
      if (await home.exists()) {
        await home.delete(recursive: true);
      }
    });
  });

  Future<(int, String, String)> runLogs(List<String> arguments) async {
    final stdout = StringBuffer();
    final stderr = StringBuffer();
    final runner = CockpitCommandRunner(
      runtime: CockpitCliRuntime(
        stdoutSink: stdout,
        stderrSink: stderr,
        clientProvider: () async => client,
      ),
    );
    final exitCode = await runner.run(<String>[
      'daemon',
      'logs',
      '--format=json',
      '--view',
      'full',
      ...arguments,
    ]);
    return (exitCode, stdout.toString(), stderr.toString());
  }

  test('daemon logs tails the requested number of lines', () async {
    final (exitCode, stdout, stderr) = await runLogs(const <String>[
      '--lines',
      '1',
    ]);
    expect(exitCode, cockpitSuccessExitCode);
    expect(stderr, isEmpty);
    expect((jsonDecode(stdout) as Map<Object?, Object?>)['lines'], <Object?>[
      'line-2500',
    ]);
  });

  test('daemon logs defaults to fifty trailing lines', () async {
    final (exitCode, stdout, _) = await runLogs(const <String>[]);
    expect(exitCode, cockpitSuccessExitCode);
    final lines =
        (jsonDecode(stdout) as Map<Object?, Object?>)['lines']!
            as List<Object?>;
    expect(lines, hasLength(50));
    expect(lines.first, 'line-2451');
    expect(lines.last, 'line-2500');
  });

  test(
    'daemon logs accepts the documented maximum of two thousand lines',
    () async {
      final (exitCode, stdout, _) = await runLogs(const <String>[
        '--lines',
        '2000',
      ]);
      expect(exitCode, cockpitSuccessExitCode);
      final lines =
          (jsonDecode(stdout) as Map<Object?, Object?>)['lines']!
              as List<Object?>;
      expect(lines, hasLength(2000));
      expect(lines.first, 'line-501');
      expect(lines.last, 'line-2500');
    },
  );

  test(
    'daemon logs rejects out-of-range and non-numeric line counts',
    () async {
      for (final raw in <String>['0', '-5', '2001', 'abc']) {
        final (exitCode, _, stderr) = await runLogs(<String>['--lines', raw]);
        expect(exitCode, cockpitDataExitCode, reason: '--lines $raw');
        expect(stderr, contains('--lines must be an integer from 1 to 2000.'));
      }
    },
  );

  test(
    'daemon logs --follow streams appended lines, handles rotation, and stops cleanly',
    () async {
      final logFile = File('${home.path}${Platform.pathSeparator}daemon.log');
      await logFile.writeAsString('boot-1\nboot-2\n');
      final stdout = StringBuffer();
      final stderr = StringBuffer();
      final stop = Completer<void>();
      final runner = CommandRunner<int>('cockpit', 'test')
        ..addCommand(
          CockpitDaemonCommand(
            CockpitCliRuntime(
              stdoutSink: stdout,
              stderrSink: stderr,
              clientProvider: () async => client,
            ),
            followStopSignal: () => stop.future,
            followPollInterval: const Duration(milliseconds: 10),
          ),
        );

      final future = runner.run(const <String>[
        'daemon',
        'logs',
        '--lines',
        '1',
        '--follow',
      ]);

      await Future<void>.delayed(const Duration(milliseconds: 40));
      await logFile.writeAsString('part-', mode: FileMode.append, flush: true);
      await Future<void>.delayed(const Duration(milliseconds: 40));
      await logFile.writeAsString(
        'done\nnext\n',
        mode: FileMode.append,
        flush: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 40));
      // Simulate truncation/rotation.
      await logFile.writeAsString('rotated\n', flush: true);
      await Future<void>.delayed(const Duration(milliseconds: 40));
      stop.complete();

      expect(await future, cockpitSuccessExitCode);
      expect(stderr.toString(), isEmpty);
      expect(const LineSplitter().convert(stdout.toString()), <String>[
        'boot-2',
        'part-done',
        'next',
        'rotated',
      ]);
    },
  );

  test(
    'daemon logs -f emits jsonl records and rejects --format json',
    () async {
      final logFile = File('${home.path}${Platform.pathSeparator}daemon.log');
      await logFile.writeAsString('hello\n');
      final jsonlStdout = StringBuffer();
      final stop = Completer<void>();
      final jsonlRunner = CommandRunner<int>('cockpit', 'test')
        ..addCommand(
          CockpitDaemonCommand(
            CockpitCliRuntime(
              stdoutSink: jsonlStdout,
              stderrSink: StringBuffer(),
              clientProvider: () async => client,
            ),
            followStopSignal: () => stop.future,
            followPollInterval: const Duration(milliseconds: 10),
          ),
        );
      final future = jsonlRunner.run(const <String>[
        'daemon',
        'logs',
        '-f',
        '--lines',
        '1',
        '--format=jsonl',
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await logFile.writeAsString(
        'world\n',
        mode: FileMode.append,
        flush: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 40));
      stop.complete();
      expect(await future, cockpitSuccessExitCode);
      final lines = const LineSplitter()
          .convert(jsonlStdout.toString())
          .map((line) => jsonDecode(line) as Map<Object?, Object?>)
          .toList();
      expect(lines.map((entry) => entry['line']).toList(), <String>[
        'hello',
        'world',
      ]);

      final (exitCode, _, stderr) = await runLogs(const <String>['--follow']);
      expect(exitCode, cockpitDataExitCode);
      expect(stderr, contains('--follow requires --format jsonl'));
    },
  );

  test(
    'daemon logs --follow rejects --format none and explicit --format lon and preserves split UTF-8 bytes',
    () async {
      for (final format in const <String>['none', 'lon']) {
        final stdout = StringBuffer();
        final stderr = StringBuffer();
        final runner = CockpitCommandRunner(
          runtime: CockpitCliRuntime(
            stdoutSink: stdout,
            stderrSink: stderr,
            clientProvider: () async => client,
          ),
        );
        final exitCode = await runner.run(<String>[
          'daemon',
          'logs',
          '--follow',
          '--format',
          format,
        ]);
        expect(exitCode, cockpitDataExitCode, reason: '--format $format');
        expect(stderr.toString(), contains('--follow requires --format jsonl'));
      }

      final logFile = File('${home.path}${Platform.pathSeparator}daemon.log');
      await logFile.writeAsBytes(utf8.encode('boot\n'));
      final stdout = StringBuffer();
      final stop = Completer<void>();
      final runner = CommandRunner<int>('cockpit', 'test')
        ..addCommand(
          CockpitDaemonCommand(
            CockpitCliRuntime(
              stdoutSink: stdout,
              stderrSink: StringBuffer(),
              clientProvider: () async => client,
            ),
            followStopSignal: () => stop.future,
            followPollInterval: const Duration(milliseconds: 10),
          ),
        );

      final future = runner.run(const <String>[
        'daemon',
        'logs',
        '--lines',
        '1',
        '--follow',
      ]);
      final fullBytes = utf8.encode('你好🚀世界\n');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      // Split right inside both 3-byte CJK and 4-byte emoji UTF-8 sequences.
      await logFile.writeAsBytes(
        fullBytes.sublist(0, 2),
        mode: FileMode.append,
        flush: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await logFile.writeAsBytes(
        fullBytes.sublist(2, 8),
        mode: FileMode.append,
        flush: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await logFile.writeAsBytes(
        fullBytes.sublist(8),
        mode: FileMode.append,
        flush: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      stop.complete();

      expect(await future, cockpitSuccessExitCode);
      final lines = const LineSplitter().convert(stdout.toString());
      expect(lines, <String>['boot', '你好🚀世界']);
      expect(stdout.toString(), isNot(contains('\uFFFD')));
    },
  );
}

final class _NoopDirectorySyncer implements CockpitDirectorySyncer {
  @override
  Future<void> sync(String directoryPath) async {}
}
