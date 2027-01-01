import 'dart:async';
import 'dart:io';

import 'package:cockpit/cockpit.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:test/test.dart';

void main() {
  test(
    'Unix liveness treats ps timeout after kill success as still alive',
    () async {
      final calls = <String>[];

      final isLive = await cockpitDefaultPidLivenessChecker(
        1234,
        runProcess: (executable, arguments, {required timeout}) async {
          calls.add('$executable ${arguments.join(' ')}');
          if (executable == '/bin/kill') {
            return ProcessResult(0, 0, '', '');
          }
          if (executable == '/bin/ps') {
            throw TimeoutException('/bin/ps timed out');
          }
          throw ProcessException(executable, arguments, 'unexpected command');
        },
      );

      expect(isLive, isTrue);
      expect(calls, <String>['/bin/kill -0 1234', '/bin/ps -o stat= -p 1234']);
    },
    skip: Platform.isWindows ? 'Unix process probing only.' : false,
  );

  test(
    'cockpitDeleteOwnedRecordingTempDir deletes owned temp dir and refuses user dirs',
    () async {
      final ownedFile = await cockpitCreateRecordingTempFile('flow.mp4');
      addTearDown(() => cockpitDeleteOwnedRecordingTempDir(ownedFile));
      expect(ownedFile.parent.existsSync(), isTrue);

      expect(await cockpitDeleteOwnedRecordingTempDir(ownedFile), isTrue);
      expect(ownedFile.parent.existsSync(), isFalse);

      final sandbox = await Directory.systemTemp.createTemp(
        'cockpit_user_recording_sandbox_',
      );
      addTearDown(() async {
        if (sandbox.existsSync()) {
          await sandbox.delete(recursive: true);
        }
      });
      final userDir = await Directory(
        '${sandbox.path}/${cockpitRecordingTempDirPrefix}keep',
      ).create();
      final userFile = File('${userDir.path}/keep.mp4')
        ..writeAsBytesSync(const <int>[1, 2, 3]);

      expect(await cockpitDeleteOwnedRecordingTempDir(userFile), isFalse);
      expect(userDir.existsSync(), isTrue);
      expect(userFile.existsSync(), isTrue);
    },
  );

  test(
    'cockpitHostRecordingSessionPaths avoids collisions across sanitized keys',
    () {
      final slash = cockpitHostRecordingSessionPaths('adb:a/b');
      final colon = cockpitHostRecordingSessionPaths('adb:a:b');
      expect(slash.sessionFile.path, isNot(colon.sessionFile.path));
      expect(slash.stderrLogFile.path, isNot(colon.stderrLogFile.path));
    },
  );

  test(
    'cockpitPersistHostRecordingSession rejects symlinked session files',
    () async {
      final key = 'symlink-test:${DateTime.now().microsecondsSinceEpoch}';
      final paths = cockpitHostRecordingSessionPaths(key);
      final outsideDir = await Directory.systemTemp.createTemp(
        'cockpit_recording_symlink_target_',
      );
      addTearDown(() async {
        if (FileSystemEntity.typeSync(
              paths.sessionFile.path,
              followLinks: false,
            ) ==
            FileSystemEntityType.link) {
          await Link(paths.sessionFile.path).delete();
        }
        if (outsideDir.existsSync()) {
          await outsideDir.delete(recursive: true);
        }
      });
      await paths.sessionFile.parent.create(recursive: true);
      final target = File('${outsideDir.path}/target.json')
        ..writeAsStringSync('{}');
      await Link(paths.sessionFile.path).create(target.path);

      await expectLater(
        cockpitPersistHostRecordingSession(
          key,
          CockpitHostRecordingPersistedSession(
            pid: 1234,
            request: const CockpitRecordingRequest(
              purpose: CockpitRecordingPurpose.acceptance,
              name: 'symlink-test',
            ),
            outputFilePath: '${outsideDir.path}/out.mp4',
            startedAt: DateTime.now().toUtc(),
          ),
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(target.readAsStringSync(), '{}');
    },
  );
}
