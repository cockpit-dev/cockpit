import 'dart:io';

import 'package:test/test.dart';

void main() {
  test(
    'Windows native recorder uses deadlock-free async mailbox and StopAndJoin',
    () {
      final source = _windowsPluginSource().readAsStringSync();
      final header = _windowsPluginHeader().readAsStringSync();
      final combined = '$source\n$header';

      expect(combined, contains('struct RecordingCallbackMailbox'));
      expect(source, contains('kRecordingCallbackMessage'));
      expect(source, contains('PostCallback('));
      expect(source, contains('StartAsync('));
      expect(source, contains('StopAndJoin()'));
      expect(source, contains('MsgWaitForMultipleObjectsEx('));
      expect(source, contains('QS_SENDMESSAGE'));
      expect(source, contains('allow_print_window'));
      expect(source, contains('std::thread('));
      expect(source, isNot(contains('std::async')));
      expect(source, isNot(contains('DetachRecordingThread')));
    },
  );

  test(
    'Windows native recorder keeps conversion, path, and lifecycle contracts',
    () {
      final source = _windowsPluginSource().readAsStringSync();
      final header = _windowsPluginHeader().readAsStringSync();
      final combined = '$source\n$header';

      expect(combined, contains('MB_ERR_INVALID_CHARS'));
      expect(combined, contains('WC_ERR_INVALID_CHARS'));
      expect(combined, contains('const int source_length'));
      expect(combined, contains('recordingInvalidPath'));
      expect(combined, contains('weakly_canonical'));
      expect(combined, contains('enum class RecordingState'));
      expect(combined, contains('Starting'));
      expect(combined, contains('Recording'));
      expect(combined, contains('Stopping'));
      expect(combined, contains('session_token_'));
    },
  );
}

File _windowsPluginSource() {
  final candidates = <File>[
    File('windows/flutter_cockpit_plugin.cpp'),
    File('packages/flutter_cockpit/windows/flutter_cockpit_plugin.cpp'),
  ];
  for (final candidate in candidates) {
    if (candidate.existsSync()) {
      return candidate;
    }
  }
  fail(
    'Unable to locate windows/flutter_cockpit_plugin.cpp from '
    '${Directory.current.path}',
  );
}

File _windowsPluginHeader() {
  final candidates = <File>[
    File('windows/flutter_cockpit_plugin.h'),
    File('packages/flutter_cockpit/windows/flutter_cockpit_plugin.h'),
  ];
  for (final candidate in candidates) {
    if (candidate.existsSync()) {
      return candidate;
    }
  }
  fail(
    'Unable to locate windows/flutter_cockpit_plugin.h from '
    '${Directory.current.path}',
  );
}
