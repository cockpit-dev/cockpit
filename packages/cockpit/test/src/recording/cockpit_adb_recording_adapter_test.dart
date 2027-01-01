import 'dart:async';
import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:cockpit/cockpit.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test(
    'adb adapter starts, pulls, and cleans up a host recording artifact',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'cockpit_adb_recording_adapter',
      );
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      final executable = await _writeExecutable(
        directory: tempDir,
        name: 'adb',
        body: r'''
#!/bin/sh
script_dir="$(CDPATH= cd -- "$(dirname "$0")" && pwd)"
log_file="$script_dir/adb.log"
storage_dir="$script_dir/device-storage"
mkdir -p "$storage_dir"
printf '%s\n' "$*" >> "$log_file"

command="$3"
subcommand="$4"
for last_arg in "$@"; do remote_path="$last_arg"; done
mapped_remote_path="$storage_dir$(printf '%s' "$remote_path" | sed 's#/#_#g')"
stop_signal_file="$storage_dir/stop-screenrecord.signal"
running_signal_file="$storage_dir/screenrecord-running.signal"

if [ "$command" = "shell" ] && [ "$subcommand" = "screenrecord" ]; then
  rm -f "$stop_signal_file"
  touch "$running_signal_file"
  while true; do
    if [ -f "$stop_signal_file" ]; then
      printf "adb-video" > "$mapped_remote_path"
      rm -f "$stop_signal_file"
      rm -f "$running_signal_file"
      exit 0
    fi
    sleep 1
  done
fi

if [ "$command" = "shell" ] && [ "$subcommand" = "pidof" ]; then
  if [ -f "$running_signal_file" ]; then
    printf '12345\n'
    exit 0
  fi
  exit 1
fi

if [ "$command" = "shell" ] && [ "$subcommand" = "killall" ]; then
  touch "$stop_signal_file"
  exit 0
fi

if [ "$command" = "pull" ]; then
  remote_path="$4"
  mapped_remote_path="$storage_dir$(printf '%s' "$remote_path" | sed 's#/#_#g')"
  cp "$mapped_remote_path" "$5"
  exit 0
fi

if [ "$command" = "shell" ] && [ "$subcommand" = "rm" ]; then
  rm -f "$mapped_remote_path"
  exit 0
fi

exit 1
''',
      );

      final adapter = CockpitAdbRecordingAdapter(
        deviceId: 'emulator-5554',
        executable: executable.path,
      );

      final session = await adapter.startRecording(
        const CockpitRecordingRequest(
          purpose: CockpitRecordingPurpose.acceptance,
          name: 'host-adb-demo',
          attachToStep: true,
        ),
      );
      final result = await adapter.stopRecording();
      final log = File(p.join(tempDir.path, 'adb.log')).readAsStringSync();

      expect(session.state, CockpitRecordingState.recording);
      expect(
        result.state,
        CockpitRecordingState.completed,
        reason: '${result.failureReason}\n$log',
      );
      expect(
        result.artifact,
        const CockpitArtifactRef(
          role: 'recording',
          relativePath: 'recordings/host-adb-demo.mp4',
        ),
      );
      expect(result.sourceFilePath, isNotNull);
      expect(File(result.sourceFilePath!).readAsStringSync(), 'adb-video');

      expect(log, contains('-s emulator-5554 shell screenrecord'));
      expect(log, contains('-s emulator-5554 shell pidof screenrecord'));
      expect(
        log,
        contains('-s emulator-5554 shell killall -s INT screenrecord'),
      );
      expect(log, contains('-s emulator-5554 pull'));
      expect(log, contains('-s emulator-5554 shell rm'));
    },
  );

  test(
    'adb adapter treats a live screenrecord process as started when pid probes are unavailable',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'cockpit_adb_recording_adapter_no_pidof',
      );
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      final executable = await _writeExecutable(
        directory: tempDir,
        name: 'adb',
        body: r'''
#!/bin/sh
script_dir="$(CDPATH= cd -- "$(dirname "$0")" && pwd)"
log_file="$script_dir/adb.log"
storage_dir="$script_dir/device-storage"
mkdir -p "$storage_dir"
printf '%s\n' "$*" >> "$log_file"

command="$3"
subcommand="$4"
for last_arg in "$@"; do remote_path="$last_arg"; done
mapped_remote_path="$storage_dir$(printf '%s' "$remote_path" | sed 's#/#_#g')"
stop_signal_file="$storage_dir/stop-screenrecord.signal"

if [ "$command" = "shell" ] && [ "$subcommand" = "screenrecord" ]; then
  rm -f "$stop_signal_file"
  while true; do
    if [ -f "$stop_signal_file" ]; then
      printf "adb-video" > "$mapped_remote_path"
      rm -f "$stop_signal_file"
      exit 0
    fi
    sleep 1
  done
fi

if [ "$command" = "shell" ] && [ "$subcommand" = "pidof" ]; then
  exit 1
fi

if [ "$command" = "shell" ] && [ "$subcommand" = "ps" ]; then
  exit 1
fi

if [ "$command" = "shell" ] && [ "$subcommand" = "killall" ]; then
  touch "$stop_signal_file"
  exit 0
fi

if [ "$command" = "pull" ]; then
  remote_path="$4"
  mapped_remote_path="$storage_dir$(printf '%s' "$remote_path" | sed 's#/#_#g')"
  cp "$mapped_remote_path" "$5"
  exit 0
fi

if [ "$command" = "shell" ] && [ "$subcommand" = "rm" ]; then
  rm -f "$mapped_remote_path"
  exit 0
fi

exit 1
''',
      );

      final adapter = CockpitAdbRecordingAdapter(
        deviceId: 'emulator-5554',
        executable: executable.path,
      );

      final session = await adapter.startRecording(
        const CockpitRecordingRequest(
          purpose: CockpitRecordingPurpose.acceptance,
          name: 'host-adb-no-pidof',
          attachToStep: true,
        ),
      );
      final result = await adapter.stopRecording();
      final log = File(p.join(tempDir.path, 'adb.log')).readAsStringSync();

      expect(session.state, CockpitRecordingState.recording);
      expect(
        result.state,
        CockpitRecordingState.completed,
        reason: result.failureReason,
      );
      expect(File(result.sourceFilePath!).readAsStringSync(), 'adb-video');
      expect(log, contains('-s emulator-5554 shell pidof screenrecord'));
      expect(log, contains('-s emulator-5554 shell ps -A'));
    },
  );

  test(
    'adb adapter fails and sends SIGKILL when screenrecord ignores SIGINT after stopRequested',
    () async {
      const deviceId = 'emulator-timeout-sigint';
      final tempDir = await Directory.systemTemp.createTemp(
        'cockpit_adb_recording_timeout_',
      );
      addTearDown(() async {
        cockpitClearActiveHostRecordingSession('adb:$deviceId');
        cockpitClearPersistedHostRecordingSession('adb:$deviceId');
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      final commands = <String>[];
      final executable = await _writeExecutable(
        directory: tempDir,
        name: 'adb',
        body: '#!/bin/sh\nsleep 30\n',
      );
      final adapter = CockpitAdbRecordingAdapter(
        deviceId: deviceId,
        executable: executable.path,
        stopTimeout: const Duration(milliseconds: 150),
        processRunner: (exe, args) async {
          final joined = args.join(' ');
          commands.add(joined);
          if (joined.contains('shell pidof screenrecord')) {
            return ProcessResult(0, 0, '12345\n', '');
          }
          if (joined.contains('shell killall -s INT screenrecord')) {
            return ProcessResult(0, 0, '', '');
          }
          if (joined.contains('shell killall -9 screenrecord')) {
            return ProcessResult(0, 0, '', '');
          }
          if (joined.contains('shell rm ')) {
            return ProcessResult(0, 0, '', '');
          }
          return ProcessResult(0, 1, '', '');
        },
        pidSignalSender: (_, _) => true,
        pidLivenessChecker: (_) async => false,
      );

      // Test live session stopRecording() timeout path.
      await adapter.startRecording(
        const CockpitRecordingRequest(
          purpose: CockpitRecordingPurpose.acceptance,
          name: 'timeout-live',
        ),
      );
      final liveResult = await adapter.stopRecording();
      expect(liveResult.state, CockpitRecordingState.failed);
      expect(liveResult.failureReason, contains('timeout'));
      expect(
        commands.any((cmd) => cmd.contains('killall -9 screenrecord')),
        isTrue,
      );
      expect(commands.any((cmd) => cmd.contains(' pull ')), isFalse);

      // Test persisted session _stopPersistedRecording() timeout path.
      commands.clear();
      final sentSignals = <ProcessSignal>[];
      await cockpitPersistHostRecordingSession(
        'adb:$deviceId',
        CockpitHostRecordingPersistedSession(
          pid: 99999,
          request: const CockpitRecordingRequest(
            purpose: CockpitRecordingPurpose.acceptance,
            name: 'timeout-persisted',
          ),
          outputFilePath: '/sdcard/Download/timeout-persisted.mp4',
          remotePath: '/sdcard/Download/timeout-persisted.mp4',
          startedAt: DateTime.now().toUtc(),
        ),
      );
      final persistedAdapter = CockpitAdbRecordingAdapter(
        deviceId: deviceId,
        executable: executable.path,
        stopTimeout: const Duration(milliseconds: 150),
        processRunner: (exe, args) async {
          final joined = args.join(' ');
          commands.add(joined);
          if (joined.contains('shell pidof screenrecord')) {
            return ProcessResult(0, 0, '12345\n', '');
          }
          if (joined.contains('shell killall -s INT screenrecord')) {
            return ProcessResult(0, 0, '', '');
          }
          if (joined.contains('shell killall -9 screenrecord')) {
            return ProcessResult(0, 0, '', '');
          }
          if (joined.contains('shell rm ')) {
            return ProcessResult(0, 0, '', '');
          }
          return ProcessResult(0, 1, '', '');
        },
        pidSignalSender: (_, signal) {
          sentSignals.add(signal);
          return true;
        },
        pidLivenessChecker: (_) async => false,
      );
      final persistedResult = await persistedAdapter.stopRecording();
      expect(persistedResult.state, CockpitRecordingState.failed);
      expect(persistedResult.failureReason, contains('timeout'));
      expect(
        commands.any((cmd) => cmd.contains('killall -9 screenrecord')),
        isTrue,
      );
      expect(sentSignals, contains(ProcessSignal.sigkill));
      expect(commands.any((cmd) => cmd.contains(' pull ')), isFalse);
    },
  );

  test(
    'adb adapter uses exact ps token match, fails startup when ps proves absent, and preserves remote file on pull timeout',
    () async {
      const deviceId = 'emulator-ps-token';
      final tempDir = await Directory.systemTemp.createTemp(
        'cockpit_adb_ps_token_',
      );
      addTearDown(() async {
        cockpitClearActiveHostRecordingSession('adb:$deviceId');
        cockpitClearPersistedHostRecordingSession('adb:$deviceId');
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      final executable = await _writeExecutable(
        directory: tempDir,
        name: 'adb',
        body: '#!/bin/sh\nprintf "permission denied\\n" >&2\nsleep 30\n',
      );
      final falseMatchAdapter = CockpitAdbRecordingAdapter(
        deviceId: deviceId,
        executable: executable.path,
        startupTimeout: const Duration(milliseconds: 500),
        processRunner: (_, args) async {
          final joined = args.join(' ');
          if (joined.contains('shell pidof screenrecord')) {
            return ProcessResult(0, 1, '', '');
          }
          if (joined.contains('shell ps -A')) {
            return ProcessResult(
              0,
              0,
              'USER PID PPID VSZ RSS WCHAN ADDR S NAME\n'
                  'shell 111 1 0 0 0 0 S grep screenrecord\n'
                  'shell 222 1 0 0 0 0 S screenrecord_helper\n'
                  'shell 333 1 0 0 0 0 S com.example.screenrecord\n',
              '',
            );
          }
          return ProcessResult(0, 1, '', '');
        },
      );
      await expectLater(
        falseMatchAdapter.startRecording(
          const CockpitRecordingRequest(
            purpose: CockpitRecordingPurpose.acceptance,
            name: 'ps-false-positive',
          ),
        ),
        throwsA(
          isA<TimeoutException>().having(
            (e) => e.message,
            'message',
            contains('permission denied'),
          ),
        ),
      );

      // Exact /system/bin/screenrecord match succeeds, and pull timeout
      // preserves the remote MP4 (no shell rm).
      final commands = <String>[];
      var screenrecordRunning = true;
      final pullTimeoutAdapter = CockpitAdbRecordingAdapter(
        deviceId: deviceId,
        executable: executable.path,
        startupTimeout: const Duration(seconds: 2),
        stopTimeout: const Duration(milliseconds: 300),
        processRunner: (_, args) async {
          final joined = args.join(' ');
          commands.add(joined);
          if (joined.contains('shell pidof screenrecord')) {
            return ProcessResult(0, 1, '', '');
          }
          if (joined.contains('shell ps -A')) {
            return ProcessResult(
              0,
              0,
              'USER PID PPID VSZ RSS WCHAN ADDR S NAME\n'
                  '${screenrecordRunning ? 'shell 444 1 0 0 0 0 S /system/bin/screenrecord\n' : ''}',
              '',
            );
          }
          if (joined.contains('shell killall -s INT screenrecord')) {
            screenrecordRunning = false;
            return ProcessResult(0, 0, '', '');
          }
          if (joined.contains(' pull ')) {
            throw TimeoutException('pull hung');
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      await pullTimeoutAdapter.startRecording(
        const CockpitRecordingRequest(
          purpose: CockpitRecordingPurpose.acceptance,
          name: 'pull-timeout-preserve',
        ),
      );
      final result = await pullTimeoutAdapter.stopRecording();
      expect(result.state, CockpitRecordingState.failed);
      expect(result.failureReason, contains('preserved'));
      expect(commands.any((cmd) => cmd.contains('shell rm ')), isFalse);
    },
  );

  test(
    'adb adapter matches toolbox ps 8-header/9-token rows and tolerates malformed UTF-8 stderr',
    () async {
      const deviceId = 'emulator-toolbox-ps';
      final tempDir = await Directory.systemTemp.createTemp(
        'cockpit_adb_toolbox_ps_',
      );
      addTearDown(() async {
        cockpitClearActiveHostRecordingSession('adb:$deviceId');
        cockpitClearPersistedHostRecordingSession('adb:$deviceId');
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      final executable = await _writeExecutable(
        directory: tempDir,
        name: 'adb',
        body: '#!/bin/sh\nprintf "\\377\\376\\200bad-utf8\\n" >&2\nsleep 30\n',
      );
      final grepOnlyAdapter = CockpitAdbRecordingAdapter(
        deviceId: deviceId,
        executable: executable.path,
        startupTimeout: const Duration(milliseconds: 400),
        processRunner: (_, args) async {
          final joined = args.join(' ');
          if (joined.contains('shell pidof screenrecord')) {
            return ProcessResult(0, 1, '', '');
          }
          if (joined.contains('shell ps -A')) {
            return ProcessResult(
              0,
              0,
              'USER PID PPID VSIZE RSS WCHAN PC NAME\n'
                  'shell 111 1 0 0 0 0 S grep screenrecord\n',
              '',
            );
          }
          return ProcessResult(0, 1, '', '');
        },
      );
      await expectLater(
        grepOnlyAdapter.startRecording(
          const CockpitRecordingRequest(
            purpose: CockpitRecordingPurpose.acceptance,
            name: 'toolbox-grep-only',
          ),
        ),
        throwsA(isA<TimeoutException>()),
      );

      var screenrecordRunning = true;
      final adapter = CockpitAdbRecordingAdapter(
        deviceId: deviceId,
        executable: executable.path,
        startupTimeout: const Duration(seconds: 2),
        stopTimeout: const Duration(milliseconds: 500),
        processRunner: (_, args) async {
          final joined = args.join(' ');
          if (joined.contains('shell pidof screenrecord')) {
            return ProcessResult(0, 1, '', '');
          }
          if (joined.contains('shell ps -A')) {
            return ProcessResult(
              0,
              0,
              'USER PID PPID VSIZE RSS WCHAN PC NAME\n'
                  '${screenrecordRunning ? 'shell 444 1 12345 6789 00000000 00000000 S screenrecord\n' : ''}',
              '',
            );
          }
          if (joined.contains('shell killall -s INT screenrecord')) {
            screenrecordRunning = false;
            return ProcessResult(0, 0, '', '');
          }
          if (joined.contains(' pull ')) {
            File(args.last).writeAsStringSync('toolbox-video');
            return ProcessResult(0, 0, '', '');
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final session = await adapter.startRecording(
        const CockpitRecordingRequest(
          purpose: CockpitRecordingPurpose.acceptance,
          name: 'toolbox-match',
        ),
      );
      final result = await adapter.stopRecording();
      expect(session.state, CockpitRecordingState.recording);
      expect(result.state, CockpitRecordingState.completed);
      expect(File(result.sourceFilePath!).readAsStringSync(), 'toolbox-video');
    },
  );
}

Future<File> _writeExecutable({
  required Directory directory,
  required String name,
  required String body,
}) async {
  final file = File(p.join(directory.path, name));
  await file.writeAsString(body);
  await Process.run('chmod', <String>['+x', file.path]);
  return file;
}
