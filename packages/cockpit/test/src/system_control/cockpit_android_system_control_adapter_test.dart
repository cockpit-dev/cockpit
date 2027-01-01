import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/infrastructure/cockpit_process_manager.dart';
import 'package:cockpit/src/system_control/adapters/cockpit_android_system_control_adapter.dart';
import 'package:cockpit/src/system_control/cockpit_android_ui_automation_client.dart';
import 'package:cockpit/src/system_control/cockpit_system_control_action.dart';
import 'package:cockpit/src/system_control/cockpit_system_control_profile.dart';
import 'package:test/test.dart';

void main() {
  const adapter = CockpitAndroidSystemControlAdapter(hostIsWindows: false);

  test(
    'cockpitShellSingleQuote and cockpitEscapeAdbInputText escape safely',
    () {
      expect(cockpitShellSingleQuote("a'b&c\$(id)"), r"'a'\''b&c$(id)'");
      expect(
        cockpitEscapeAdbInputText("hi there; rm -rf / & 'x'"),
        r"'hi%sthere;%srm%s-rf%s/%s&%s'\''x'\'''",
      );
    },
  );

  test('openUrl quotes URLs with query separators', () {
    final resolved = adapter.resolveCommand(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.openUrl,
        parameters: <String, Object?>{
          'url': "https://example.com/search?a=1&b=2&c='x'",
        },
      ),
    );

    expect(resolved.executable, 'adb');
    expect(
      resolved.arguments.last,
      r"'https://example.com/search?a=1&b=2&c='\''x'\'''",
    );
  });

  test('typeText quotes ASCII and routes non-ASCII cleanly', () {
    final ascii = adapter.resolveCommand(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.typeText,
        parameters: <String, Object?>{'text': r'a&b; $(id)'},
      ),
    );
    expect(ascii.executable, 'adb');
    expect(ascii.arguments.last, r"'a&b;%s$(id)'");

    final unicodeBlocked = adapter.resolveCommand(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.typeText,
        parameters: <String, Object?>{'text': '你好🚀'},
      ),
    );
    expect(unicodeBlocked.hasError, isTrue);
    expect(unicodeBlocked.errorCode, 'unsupportedSystemActionParameter');

    final unicodeRouted = adapter.resolveCommand(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.typeText,
        metadata: <String, Object?>{'androidDriverSetTextAvailable': true},
        parameters: <String, Object?>{'text': '你好🚀'},
      ),
    );
    expect(
      unicodeRouted.executable,
      cockpitAndroidUiAutomationCommandExecutable,
    );
    expect(unicodeRouted.arguments, <String>[
      'emulator-5554',
      'setText',
      base64Encode(utf8.encode('你好🚀')),
    ]);
  });

  test('postNotification quotes title, tag, and body', () {
    final resolved = adapter.resolveCommand(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.postNotification,
        parameters: <String, Object?>{
          'title': 'Order & Pay',
          'tag': 'tag;1',
          'body': "it's ready",
        },
      ),
    );

    expect(resolved.arguments, <String>[
      '-s',
      'emulator-5554',
      'shell',
      'cmd',
      'notification',
      'post',
      '--title',
      "'Order & Pay'",
      "'tag;1'",
      r"'it'\''s ready'",
    ]);
  });

  test('addMedia quotes remote path on POSIX and avoids sh on Windows', () {
    final posix = adapter.resolveCommand(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.addMedia,
        parameters: <String, Object?>{'sourcePath': '/tmp/my photo & 1.png'},
      ),
    );
    expect(posix.executable, 'sh');
    expect(posix.arguments.last, "'file:///sdcard/Download/my photo & 1.png'");

    const windowsAdapter = CockpitAndroidSystemControlAdapter(
      hostIsWindows: true,
    );
    final windows = windowsAdapter.resolveCommand(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.addMedia,
        parameters: <String, Object?>{'sourcePath': r'C:\tmp\photo.png'},
      ),
    );
    expect(windows.executable, 'powershell');
    expect(windows.arguments, contains('-EncodedCommand'));
  });

  test(
    'resetPermission without permission revokes only package runtime perms',
    () async {
      final resolved = adapter.resolveCommand(
        const CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          appId: 'dev.cockpit.example',
          action: CockpitSystemControlAction.resetPermission,
        ),
      );

      expect(resolved.hasError, isFalse);
      final script = resolved.arguments.last;
      expect(script, isNot(contains('reset-permissions')));
      expect(script, contains('dumpsys package'));
      expect(script, contains('pm revoke'));

      final tempDir = await Directory.systemTemp.createTemp(
        'cockpit_android_perm',
      );
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final logFile = File('${tempDir.path}/revoked.log');
      final fakeBin = Directory('${tempDir.path}/bin')..createSync();
      await _writeExecutable('${fakeBin.path}/dumpsys', r'''#!/bin/sh
cat <<'EOF'
Package [dev.cockpit.example] (123):
    install permissions:
      android.permission.INTERNET: granted=true
    User 0:
      runtime permissions:
        android.permission.CAMERA: granted=true, flags=[USER_SET]
        android.permission.RECORD_AUDIO: granted=false
        android.permission.POST_NOTIFICATIONS: granted=true
      disabledComponents:
        other.perm: granted=true
    User 10:
      runtime permissions:
        android.permission.CAMERA: granted=true
EOF
''');
      await _writeExecutable(
        '${fakeBin.path}/pm',
        '#!/bin/sh\nprintf "%s\\n" "\$*" >> "${logFile.path}"\n',
      );
      final runResult = await Process.run(
        'sh',
        <String>['-c', 'sh -c $script'],
        environment: <String, String>{
          'PATH': '${fakeBin.path}:${Platform.environment['PATH'] ?? ''}',
        },
      );
      expect(runResult.exitCode, 0, reason: '${runResult.stderr}');
      expect(logFile.readAsLinesSync(), <String>[
        'revoke dev.cockpit.example android.permission.CAMERA',
        'revoke dev.cockpit.example android.permission.POST_NOTIFICATIONS',
      ]);
    },
  );

  test(
    'ui automation client caches driver probe, quotes instrumentation args, and supports setText',
    () async {
      var now = DateTime.utc(2026, 1, 1, 0, 0, 0);
      final commands = <List<String>>[];
      var failNextInstrument = false;
      final client = CockpitAndroidUiAutomationClient(
        clock: () => now,
        installCheckCacheTtl: const Duration(seconds: 30),
        processManager: _RecordingProcessManager((executable, arguments) async {
          commands.add(<String>[executable, ...arguments]);
          if (arguments.contains('dumpsys')) {
            final pkg = arguments.last;
            final version = pkg == 'dev.cockpit.driver' ? 11 : 0;
            return ProcessResult(
              0,
              0,
              '    versionCode=$version minSdk=21\n',
              '',
            );
          }
          if (arguments.contains('instrument')) {
            if (failNextInstrument) {
              failNextInstrument = false;
              return ProcessResult(1, 1, 'INSTRUMENTATION_FAILED', '');
            }
            return ProcessResult(0, 0, 'OK (1 test)\n', '');
          }
          if (arguments.contains('cat')) {
            return ProcessResult(0, 0, '<?xml version="1.0"?><hierarchy/>', '');
          }
          return ProcessResult(0, 0, '', '');
        }),
      );

      await client.readUiTree(
        deviceId: 'emulator-5554',
        maxDepth: 10,
        maxNodes: 100,
        timeout: const Duration(seconds: 5),
      );
      await client.setText(
        deviceId: 'emulator-5554',
        text: '你好🚀',
        timeout: const Duration(seconds: 5),
      );

      final dumpsysCalls = commands
          .where((cmd) => cmd.contains('dumpsys'))
          .length;
      expect(dumpsysCalls, 2);

      final setTextCmd = commands.last;
      expect(
        setTextCmd,
        containsAllInOrder(<String>[
          '-e',
          "'textBase64'",
          cockpitShellSingleQuote(base64Encode(utf8.encode('你好🚀'))),
        ]),
      );

      failNextInstrument = true;
      await expectLater(
        client.tapNotification(
          deviceId: 'emulator-5554',
          text: "it's & ready",
          timeout: const Duration(seconds: 5),
        ),
        throwsStateError,
      );
      expect(
        commands.last,
        containsAllInOrder(<String>['-e', "'text'", r"'it'\''s & ready'"]),
      );

      await client.readUiTree(
        deviceId: 'emulator-5554',
        maxDepth: 10,
        maxNodes: 100,
        timeout: const Duration(seconds: 5),
      );
      expect(commands.where((cmd) => cmd.contains('dumpsys')).length, 4);

      now = now.add(const Duration(seconds: 31));
      await client.readUiTree(
        deviceId: 'emulator-5554',
        maxDepth: 10,
        maxNodes: 100,
        timeout: const Duration(seconds: 5),
      );
      expect(commands.where((cmd) => cmd.contains('dumpsys')).length, 6);

      client.clearDriverCache('emulator-5554');
      await client.readUiTree(
        deviceId: 'emulator-5554',
        maxDepth: 10,
        maxNodes: 100,
        timeout: const Duration(seconds: 5),
      );
      expect(commands.where((cmd) => cmd.contains('dumpsys')).length, 8);
    },
  );
}

final class _RecordingProcessManager implements CockpitProcessManager {
  _RecordingProcessManager(this._handler);

  final Future<ProcessResult> Function(String, List<String>) _handler;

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
  }) => _handler(executable, arguments);

  @override
  Future<Process> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool runInShell = false,
    ProcessStartMode mode = ProcessStartMode.normal,
  }) async {
    final result = await _handler(executable, arguments);
    return _FakeProcess(result);
  }
}

final class _FakeProcess implements Process {
  _FakeProcess(this._result);

  final ProcessResult _result;

  @override
  Future<int> get exitCode async => _result.exitCode;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => true;

  @override
  int get pid => 12345;

  @override
  Stream<List<int>> get stderr =>
      Stream<List<int>>.value(utf8.encode('${_result.stderr}'));

  @override
  IOSink get stdin => throw UnimplementedError();

  @override
  Stream<List<int>> get stdout =>
      Stream<List<int>>.value(utf8.encode('${_result.stdout}'));
}

Future<void> _writeExecutable(String path, String content) async {
  File(path).writeAsStringSync(content);
  await Process.run('chmod', <String>['+x', path]);
}
