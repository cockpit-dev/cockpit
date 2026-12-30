import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/platform/windows/cockpit_windows_native_input.dart';
import 'package:cockpit/src/system_control/adapters/cockpit_desktop_system_control_adapter.dart';
import 'package:cockpit/src/system_control/cockpit_system_control_action.dart';
import 'package:cockpit/src/system_control/cockpit_system_control_adapter.dart';
import 'package:cockpit/src/system_control/cockpit_system_control_profile.dart';
import 'package:test/test.dart';

void main() {
  const macos = CockpitDesktopSystemControlAdapter(
    platform: 'macos',
    adapter: 'macos.desktop',
    inputStrategy: 'jxa',
    screenshotStrategy: 'screencapture',
    recordingStrategy: 'ffmpeg',
    requires: <String>[],
  );
  const windows = CockpitDesktopSystemControlAdapter(
    platform: 'windows',
    adapter: 'windows.desktop',
    inputStrategy: 'win32',
    screenshotStrategy: 'powershell',
    recordingStrategy: 'ffmpeg',
    requires: <String>[],
  );
  const linux = CockpitDesktopSystemControlAdapter(
    platform: 'linux',
    adapter: 'linux.desktop',
    inputStrategy: 'xdotool',
    screenshotStrategy: 'ffmpeg',
    recordingStrategy: 'ffmpeg',
    requires: <String>[],
  );

  test('macOS describe requires target for tap, longPress, and drag', () {
    final withoutTarget = macos.describe(
      const CockpitSystemControlTargetContext(),
    );
    for (final action in <CockpitSystemControlAction>[
      CockpitSystemControlAction.tap,
      CockpitSystemControlAction.longPress,
      CockpitSystemControlAction.drag,
    ]) {
      expect(
        withoutTarget.capabilityFor(action)?.availability,
        CockpitSystemControlAvailability.blocked,
      );
      expect(
        withoutTarget.capabilityFor(action)?.requires,
        contains('app id or process id'),
      );
    }

    final withTarget = macos.describe(
      const CockpitSystemControlTargetContext(appId: 'dev.cockpit.demo'),
    );
    expect(
      withTarget.capabilityFor(CockpitSystemControlAction.tap)?.availability,
      CockpitSystemControlAvailability.available,
    );
  });

  test(
    'macOS typeText, pressKey, drag, and scroll use JXA Quartz bindings',
    () {
      final typeText = macos.resolveCommand(
        const CockpitSystemControlActionRequest(
          platform: 'macos',
          appId: 'dev.cockpit.demo',
          action: CockpitSystemControlAction.typeText,
          parameters: <String, Object?>{'text': '你好🚀'},
        ),
      );
      expect(typeText.executable, 'osascript');
      expect(typeText.arguments.take(3), <String>['-l', 'JavaScript', '-e']);
      expect(
        typeText.arguments[3],
        contains('CGEventKeyboardSetUnicodeString'),
      );

      final pressKey = macos.resolveCommand(
        const CockpitSystemControlActionRequest(
          platform: 'macos',
          appId: 'dev.cockpit.demo',
          action: CockpitSystemControlAction.pressKey,
          parameters: <String, Object?>{'key': 'cmd+shift+left'},
        ),
      );
      expect(pressKey.arguments.take(3), <String>['-l', 'JavaScript', '-e']);
      expect(pressKey.arguments[3], contains('CGEventSetFlags'));
      expect(pressKey.arguments[3], contains('left: 123'));

      final drag = macos.resolveCommand(
        const CockpitSystemControlActionRequest(
          platform: 'macos',
          appId: 'dev.cockpit.demo',
          action: CockpitSystemControlAction.drag,
          parameters: <String, Object?>{
            'startX': 10,
            'startY': 20,
            'endX': 200,
            'endY': 300,
            'durationMs': 300,
          },
        ),
      );
      expect(drag.arguments[3], contains('CGEventCreateScrollWheelEvent2'));
      expect(drag.arguments, contains('drag'));

      final scroll = macos.resolveCommand(
        const CockpitSystemControlActionRequest(
          platform: 'macos',
          appId: 'dev.cockpit.demo',
          action: CockpitSystemControlAction.drag,
          parameters: <String, Object?>{
            'startX': 10,
            'startY': 20,
            'endX': 10,
            'endY': 220,
            'gesture': 'scroll',
          },
        ),
      );
      expect(scroll.arguments, contains('scroll'));
    },
  );

  test(
    'Linux terminateApp uses exact match without pkill -f and excludes ancestors',
    () async {
      final resolved = linux.resolveCommand(
        const CockpitSystemControlActionRequest(
          platform: 'linux',
          appId: 'foo.*bar',
          action: CockpitSystemControlAction.terminateApp,
        ),
      );
      expect(resolved.executable, 'sh');
      final script = resolved.arguments[1];
      expect(script, isNot(contains('pkill')));
      expect(script, contains('ancestor'));

      final tempDir = await Directory.systemTemp.createTemp(
        'cockpit_linux_term',
      );
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final logFile = File('${tempDir.path}/killed.log');
      final fakeBin = Directory('${tempDir.path}/bin')..createSync();
      await _writeExecutable('${fakeBin.path}/ps', '''#!/bin/sh
printf "100 1 init /sbin/init\\n"
printf "200 100 dart /usr/bin/dart cockpit.dart\\n"
printf "%s 200 sh /bin/sh -c terminate\\n" "\$PPID"
printf "300 1 fooXbar /opt/fooXbar\\n"
printf "400 1 foo.*bar /opt/foo.*bar --flag\\n"
''');
      await _writeExecutable(
        '${fakeBin.path}/kill',
        '#!/bin/sh\nprintf "%s\\n" "\$*" >> "${logFile.path}"\n',
      );
      final result = await Process.run(
        'sh',
        <String>['-c', script, 'test_term', 'appId', 'foo.*bar'],
        environment: <String, String>{
          'PATH': '${fakeBin.path}:${Platform.environment['PATH'] ?? ''}',
        },
      );
      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(logFile.readAsStringSync().trim(), '-TERM 400');
    },
  );

  test(
    'Linux drag interpolates steps and scroll emits wheel button clicks',
    () {
      final dragArgs = cockpitLinuxDragXdotoolArgs(
        startX: 10,
        startY: 20,
        endX: 110,
        endY: 220,
        durationMs: 200,
      );
      expect(
        dragArgs.where((arg) => arg == 'mousemove').length,
        greaterThan(3),
      );
      expect(dragArgs.contains('mousedown'), isTrue);
      expect(dragArgs.last, '1');

      final scrollDown = cockpitLinuxScrollXdotoolArgs(
        startX: 100,
        startY: 500,
        endX: 100,
        endY: 200,
      );
      expect(scrollDown, <String>[
        'mousemove',
        '100',
        '500',
        'click',
        '--repeat',
        '3',
        '5',
      ]);

      final scrollUpRight = cockpitLinuxScrollXdotoolArgs(
        startX: 300,
        startY: 100,
        endX: 100,
        endY: 300,
      );
      expect(scrollUpRight, <String>[
        'mousemove',
        '300',
        '100',
        'click',
        '--repeat',
        '2',
        '4',
        'click',
        '--repeat',
        '2',
        '7',
      ]);

      expect(cockpitNormalizeXdotoolKey('up'), 'Up');
      expect(cockpitNormalizeXdotoolKey('cmd+shift+left'), 'Super+shift+Left');
    },
  );

  test('Linux and Windows dismissSystemDialog honor accept vs dismiss', () {
    final linuxAccept = linux.resolveCommand(
      const CockpitSystemControlActionRequest(
        platform: 'linux',
        appId: 'cockpit_demo',
        action: CockpitSystemControlAction.dismissSystemDialog,
        parameters: <String, Object?>{'decision': 'accept'},
      ),
    );
    expect(linuxAccept.arguments.last, 'Return');

    final linuxDismiss = linux.resolveCommand(
      const CockpitSystemControlActionRequest(
        platform: 'linux',
        appId: 'cockpit_demo',
        action: CockpitSystemControlAction.dismissSystemDialog,
        parameters: <String, Object?>{'decision': 'dismiss'},
      ),
    );
    expect(linuxDismiss.arguments.last, 'Escape');

    final winAccept = windows.resolveCommand(
      const CockpitSystemControlActionRequest(
        platform: 'windows',
        appId: 'cockpit_demo',
        action: CockpitSystemControlAction.dismissSystemDialog,
        parameters: <String, Object?>{'decision': 'accept'},
      ),
    );
    expect(winAccept.executable, cockpitWindowsNativeInputCommandExecutable);
    expect(winAccept.arguments, <String>[
      'pressKey',
      'cockpit_demo',
      '',
      'enter',
      '1',
    ]);

    final winDismiss = windows.resolveCommand(
      const CockpitSystemControlActionRequest(
        platform: 'windows',
        appId: 'cockpit_demo',
        action: CockpitSystemControlAction.dismissSystemDialog,
        parameters: <String, Object?>{'decision': 'dismiss'},
      ),
    );
    expect(winDismiss.arguments, <String>[
      'pressKey',
      'cockpit_demo',
      '',
      'escape',
      '1',
    ]);

    final winInvalid = windows.resolveCommand(
      const CockpitSystemControlActionRequest(
        platform: 'windows',
        appId: 'cockpit_demo',
        action: CockpitSystemControlAction.dismissSystemDialog,
        parameters: <String, Object?>{'decision': 'maybe'},
      ),
    );
    expect(winInvalid.hasError, isTrue);
  });

  test(
    'Windows scroll routes to scroll and setAppearance broadcasts WM_SETTINGCHANGE',
    () {
      final scroll = windows.resolveCommand(
        const CockpitSystemControlActionRequest(
          platform: 'windows',
          action: CockpitSystemControlAction.drag,
          parameters: <String, Object?>{
            'startX': 10,
            'startY': 300,
            'endX': 10,
            'endY': 100,
            'gesture': 'scroll',
          },
        ),
      );
      expect(scroll.executable, cockpitWindowsNativeInputCommandExecutable);
      expect(scroll.arguments.first, 'scroll');

      final appearance = windows.resolveCommand(
        const CockpitSystemControlActionRequest(
          platform: 'windows',
          action: CockpitSystemControlAction.setAppearance,
          parameters: <String, Object?>{'appearance': 'dark'},
        ),
      );
      final encoded = appearance.arguments.last;
      final bytes = base64Decode(encoded);
      final script = String.fromCharCodes(<int>[
        for (var i = 0; i + 1 < bytes.length; i += 2)
          bytes[i] | (bytes[i + 1] << 8),
      ]);
      expect(script, contains('AppsUseLightTheme'));
      expect(script, contains('ImmersiveColorSet'));
      expect(script, contains('SendMessageTimeout'));
      expect(script, contains('0x001a'));
    },
  );
}

Future<void> _writeExecutable(String path, String content) async {
  File(path).writeAsStringSync(content);
  await Process.run('chmod', <String>['+x', path]);
}
