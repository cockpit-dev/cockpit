import 'dart:async';
import 'dart:io';

import 'package:cockpit/cockpit.dart';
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
}
