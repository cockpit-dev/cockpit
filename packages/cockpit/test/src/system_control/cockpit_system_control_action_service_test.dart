import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/infrastructure/cockpit_process_manager.dart';
import 'package:cockpit/src/platform/macos/cockpit_macos_application_activation.dart';
import 'package:cockpit/src/platform/windows/cockpit_windows_native_input.dart';
import 'package:cockpit/src/platform/windows/cockpit_windows_window_target.dart';
import 'package:cockpit/src/system_control/cockpit_android_ui_automation_client.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:cockpit/src/adapters/cockpit_capture_adapter.dart';
import 'package:cockpit/src/adapters/cockpit_recording_adapter.dart';
import 'package:cockpit/src/capture/cockpit_host_capture_adapter.dart';
import 'package:cockpit/src/recording/cockpit_host_recording_adapter.dart';
import 'package:cockpit/src/system_control/cockpit_ios_webdriver_agent_client.dart';
import 'package:cockpit/src/system_control/cockpit_linux_at_spi_tree.dart';
import 'package:cockpit/src/system_control/cockpit_macos_accessibility_tree.dart';
import 'package:cockpit/src/system_control/cockpit_system_control_action_service.dart';
import 'package:cockpit/src/system_control/cockpit_system_control_service.dart';
import 'package:cockpit/src/system_control/cockpit_web_cdp_client.dart';
import 'package:image/image.dart' as img;
import 'package:test/test.dart';

void main() {
  test('web DOM action executes only after the exact CDP probe', () async {
    CockpitSystemControlAction? capturedAction;
    Map<String, Object?>? capturedParameters;
    final control = CockpitSystemControlService(
      webCdpProbe: ({required cdpUrl, required timeout}) async =>
          const CockpitWebCdpProbeResult(
            available: true,
            webSocketUrl: 'ws://127.0.0.1:9222/devtools/page/1',
          ),
    );
    final service = CockpitSystemControlActionService(
      systemControlService: control,
      webCdpActionRunner:
          ({
            required webSocketUrl,
            required action,
            required parameters,
            required timeout,
          }) async {
            expect(webSocketUrl, 'ws://127.0.0.1:9222/devtools/page/1');
            capturedAction = action;
            capturedParameters = parameters;
            return const CockpitWebCdpActionResult(changed: true);
          },
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'web',
        deviceId: 'chrome',
        appId: 'Google Chrome',
        metadata: <String, Object?>{'cdpUrl': 'http://127.0.0.1:9222'},
        action: CockpitSystemControlAction.tap,
        parameters: <String, Object?>{'x': 10, 'y': 20},
      ),
    );

    expect(result.success, isTrue);
    expect(capturedAction, CockpitSystemControlAction.tap);
    expect(capturedParameters, <String, Object?>{'x': 10, 'y': 20});
  });

  test('android tap executes through adb shell input tap', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.tap,
        parameters: <String, Object?>{'x': 42, 'y': 88},
      ),
    );

    expect(result.success, isTrue);
    expect(result.availability, CockpitSystemControlAvailability.available);
    expect(result.command, <String>[
      'adb',
      '-s',
      'emulator-5554',
      'shell',
      'input',
      'tap',
      '42',
      '88',
    ]);
    expect(processManager.starts.single.executable, 'adb');
    expect(processManager.starts.single.arguments, <String>[
      '-s',
      'emulator-5554',
      'shell',
      'input',
      'tap',
      '42',
      '88',
    ]);
  });

  test('macos tap activates the exact target before posting input', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'macos',
        appId: 'dev.cockpit.example',
        action: CockpitSystemControlAction.tap,
        parameters: <String, Object?>{'x': 42, 'y': 88},
      ),
    );

    expect(result.success, isTrue);
    expect(result.command.take(4), <String>[
      'osascript',
      '-l',
      'JavaScript',
      '-e',
    ]);
    expect(result.command[4], contains('activateWithOptions'));
    expect(result.command[4], contains('while (!app.active'));
    expect(result.command[4], contains('delay(0.1)'));
    expect(result.command.skip(5), <String>[
      'appId',
      'dev.cockpit.example',
      'tap',
      '42',
      '88',
      '42',
      '88',
      '0',
    ]);
  });

  test(
    'macos activateWindow uses exact application bundle activation',
    () async {
      final processManager = _FakeProcessManager();
      String? capturedAppId;
      int? capturedProcessId;
      Duration? capturedTimeout;
      final service = CockpitSystemControlActionService(
        processManager: processManager,
        macosApplicationActivator:
            ({required appId, required processId, required timeout}) async {
              capturedAppId = appId;
              capturedProcessId = processId;
              capturedTimeout = timeout;
              return const CockpitMacosApplicationActivation(
                processId: 4101,
                appId: 'dev.cockpit.example',
                bundlePath: '/workspace/build/Cockpit Example.app',
                changed: true,
              );
            },
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'macos',
          appId: 'dev.cockpit.example',
          processId: 4101,
          action: CockpitSystemControlAction.activateWindow,
          timeout: Duration(seconds: 7),
        ),
      );

      expect(result.success, isTrue);
      expect(result.changed, isTrue);
      expect(result.processId, 4101);
      expect(result.command, <String>[
        'open',
        '/workspace/build/Cockpit Example.app',
      ]);
      expect(capturedAppId, 'dev.cockpit.example');
      expect(capturedProcessId, 4101);
      expect(capturedTimeout, const Duration(seconds: 7));
      expect(processManager.starts, isEmpty);
    },
  );

  test('macos activateWindow is idempotent when already frontmost', () async {
    final service = CockpitSystemControlActionService(
      processManager: _FakeProcessManager(),
      macosApplicationActivator:
          ({required appId, required processId, required timeout}) async {
            return const CockpitMacosApplicationActivation(
              processId: 4101,
              appId: 'dev.cockpit.example',
              bundlePath: '/workspace/build/Cockpit Example.app',
              changed: false,
            );
          },
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'macos',
        appId: 'dev.cockpit.example',
        processId: 4101,
        action: CockpitSystemControlAction.activateWindow,
      ),
    );

    expect(result.success, isTrue);
    expect(result.changed, isFalse);
    expect(result.command, isEmpty);
  });

  test('macos activateWindow preserves precise activation failure', () async {
    final service = CockpitSystemControlActionService(
      processManager: _FakeProcessManager(),
      macosApplicationActivator:
          ({required appId, required processId, required timeout}) async {
            throw const CockpitMacosApplicationActivationException(
              code: 'macosApplicationActivationFailed',
              message:
                  'macOS application did not become frontmost; current foreground is dev.other.app (99).',
            );
          },
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'macos',
        appId: 'dev.cockpit.example',
        processId: 4101,
        action: CockpitSystemControlAction.activateWindow,
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'macosApplicationActivationFailed');
    expect(result.errorMessage, contains('dev.other.app (99)'));
    expect(result.recommendedNextStep, 'inspectMacosFocus');
  });

  test('android pressKey batches repeated keys in one process', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.pressKey,
        parameters: <String, Object?>{'key': 'backspace', 'repeat': 3},
      ),
    );

    expect(result.success, isTrue);
    expect(processManager.starts.single.arguments, <String>[
      '-s',
      'emulator-5554',
      'shell',
      'input',
      'keyevent',
      "'KEYCODE_DEL'",
      "'KEYCODE_DEL'",
      "'KEYCODE_DEL'",
    ]);
  });

  test(
    'blocked ios physical action returns guidance without spawning process',
    () async {
      final processManager = _FakeProcessManager();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
        systemControlService: CockpitSystemControlService(
          iosWdaEndpointProbe: (_, {required timeout}) async => false,
          environment: const <String, String>{},
        ),
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'ios',
          deviceId: '00008110-001234',
          action: CockpitSystemControlAction.tap,
          parameters: <String, Object?>{'x': 42, 'y': 88},
        ),
      );

      expect(result.success, isFalse);
      expect(result.availability, CockpitSystemControlAvailability.blocked);
      expect(result.recommendedNextStep, 'startWebDriverAgent');
      expect(
        result.requires,
        contains(contains('reachable WebDriverAgent endpoint')),
      );
      expect(processManager.starts, isEmpty);
    },
  );

  test('ios simulator native tap executes through WebDriverAgent', () async {
    final processManager = _FakeProcessManager();
    CockpitIosWdaCommand? capturedCommand;
    final service = CockpitSystemControlActionService(
      processManager: processManager,
      systemControlService: CockpitSystemControlService(
        iosWdaEndpointProbe: (_, {required timeout}) async => true,
      ),
      iosWdaRunner: (command, {required timeout}) async {
        capturedCommand = command;
        return 'tap x=42 y=88';
      },
    );

    final result = await service.run(
      CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        metadata: <String, Object?>{'wdaUrl': 'http://127.0.0.1:8100'},
        action: CockpitSystemControlAction.tap,
        parameters: <String, Object?>{'x': 42, 'y': 88},
      ),
    );

    expect(result.success, isTrue);
    expect(result.availability, CockpitSystemControlAvailability.available);
    expect(result.stdout, 'tap x=42 y=88');
    expect(capturedCommand?.baseUri, Uri.parse('http://127.0.0.1:8100'));
    expect(capturedCommand?.action, CockpitIosWdaAction.tap);
    expect(capturedCommand?.parameters['x'], 42);
    expect(processManager.starts, isEmpty);
  });

  test(
    'ios WDA action attempts a configured endpoint after a transient probe miss',
    () async {
      final processManager = _FakeProcessManager();
      var probes = 0;
      CockpitIosWdaCommand? capturedCommand;
      final systemControl = CockpitSystemControlService(
        iosWdaEndpointProbe: (_, {required timeout}) async {
          probes += 1;
          return false;
        },
      );
      final service = CockpitSystemControlActionService(
        processManager: processManager,
        systemControlService: systemControl,
        iosWdaRunner: (command, {required timeout}) async {
          capturedCommand = command;
          return 'tap x=42 y=88';
        },
      );
      const request = CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        metadata: <String, Object?>{'wdaUrl': 'http://127.0.0.1:8100'},
        action: CockpitSystemControlAction.tap,
        parameters: <String, Object?>{'x': 42, 'y': 88},
      );

      final result = await service.run(request);

      expect(result.success, isTrue);
      expect(result.availability, CockpitSystemControlAvailability.available);
      expect(capturedCommand?.action, CockpitIosWdaAction.tap);
      expect(probes, 1);
    },
  );

  test(
    'ios simulator native action uses auto-discovered WebDriverAgent endpoint',
    () async {
      final processManager = _FakeProcessManager();
      CockpitIosWdaCommand? capturedCommand;
      final service = CockpitSystemControlActionService(
        processManager: processManager,
        systemControlService: CockpitSystemControlService(
          iosWdaEndpointProbe: (uri, {required timeout}) async =>
              uri == Uri.parse('http://127.0.0.1:8100'),
        ),
        iosWdaRunner: (command, {required timeout}) async {
          capturedCommand = command;
          return 'dismissSystemDialog mode=accept';
        },
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'ios',
          deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
          action: CockpitSystemControlAction.dismissSystemDialog,
          parameters: <String, Object?>{'decision': 'dismiss'},
        ),
      );

      expect(result.success, isTrue);
      expect(result.availability, CockpitSystemControlAvailability.available);
      expect(capturedCommand?.baseUri, Uri.parse('http://127.0.0.1:8100'));
      expect(capturedCommand?.action, CockpitIosWdaAction.dismissSystemDialog);
      expect(capturedCommand?.parameters['decision'], 'dismiss');
      expect(processManager.starts, isEmpty);
    },
  );

  test(
    'ios simulator dismissKeyboard executes through WebDriverAgent',
    () async {
      CockpitIosWdaCommand? capturedCommand;
      final service = CockpitSystemControlActionService(
        systemControlService: CockpitSystemControlService(
          iosWdaEndpointProbe: (_, {required timeout}) async => true,
        ),
        iosWdaRunner: (command, {required timeout}) async {
          capturedCommand = command;
          return 'dismissKeyboard';
        },
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'ios',
          deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
          metadata: <String, Object?>{'wdaUrl': 'http://127.0.0.1:8100'},
          action: CockpitSystemControlAction.dismissKeyboard,
        ),
      );

      expect(result.success, isTrue);
      expect(capturedCommand?.action, CockpitIosWdaAction.dismissKeyboard);
    },
  );

  test(
    'ios simulator preparePermissions grants services and recovers app',
    () async {
      final processManager = _FakeProcessManager();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'ios',
          deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
          appId: 'dev.cockpit.example',
          action: CockpitSystemControlAction.preparePermissions,
          parameters: <String, Object?>{
            'permissions': <String>['microphone', 'photos'],
          },
        ),
      );

      expect(result.success, isTrue);
      expect(result.recommendedNextStep, 'readPostActionState');
      expect(
        processManager.starts.map((start) => start.arguments),
        containsAll(<List<String>>[
          <String>[
            'simctl',
            'privacy',
            '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
            'grant',
            'microphone',
            'dev.cockpit.example',
          ],
          <String>[
            'simctl',
            'privacy',
            '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
            'grant',
            'photos',
            'dev.cockpit.example',
          ],
          <String>[
            'simctl',
            'launch',
            '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
            'dev.cockpit.example',
          ],
        ]),
      );
    },
  );

  test(
    'ios simulator stabilizeForScreenshot skips WDA-only blockers when WDA is unavailable',
    () async {
      final processManager = _FakeProcessManager();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
        systemControlService: CockpitSystemControlService(
          iosWdaEndpointProbe: (_, {required timeout}) async => false,
        ),
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'ios',
          deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
          appId: 'dev.cockpit.example',
          action: CockpitSystemControlAction.stabilizeForScreenshot,
          parameters: <String, Object?>{
            'statusBar': 'stable',
            'appearance': 'dark',
          },
        ),
      );

      expect(result.success, isTrue);
      expect(result.limitations.join('\n'), contains('dismissKeyboard'));
      final commands = processManager.starts
          .map((start) => '${start.executable} ${start.arguments.join(' ')}')
          .join('\n');
      expect(
        commands,
        contains(
          'simctl ui 6FD25DED-11E9-4AE9-B4B5-EDF4601981DC appearance dark',
        ),
      );
      expect(
        commands,
        contains(
          'simctl status_bar 6FD25DED-11E9-4AE9-B4B5-EDF4601981DC override',
        ),
      );
      expect(
        commands,
        contains(
          'simctl launch 6FD25DED-11E9-4AE9-B4B5-EDF4601981DC dev.cockpit.example',
        ),
      );
    },
  );

  test(
    'ios simulator stabilizeForScreenshot treats auto appearance and orientation as unchanged',
    () async {
      final processManager = _FakeProcessManager();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
        systemControlService: CockpitSystemControlService(
          iosWdaEndpointProbe: (_, {required timeout}) async => false,
        ),
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'ios',
          deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
          appId: 'dev.cockpit.example',
          action: CockpitSystemControlAction.stabilizeForScreenshot,
          parameters: <String, Object?>{
            'orientation': 'auto',
            'appearance': 'auto',
            'statusBar': 'stable',
          },
        ),
      );

      expect(result.success, isTrue);
      final commands = processManager.starts
          .map((start) => '${start.executable} ${start.arguments.join(' ')}')
          .join('\n');
      expect(commands, isNot(contains('simctl ui')));
      expect(commands, isNot(contains('orientation')));
      expect(commands, contains('simctl status_bar'));
      expect(commands, contains('simctl launch'));
    },
  );

  test('ios simulator pressHome executes through WebDriverAgent', () async {
    CockpitIosWdaCommand? capturedCommand;
    final service = CockpitSystemControlActionService(
      systemControlService: CockpitSystemControlService(
        iosWdaEndpointProbe: (_, {required timeout}) async => true,
      ),
      iosWdaRunner: (command, {required timeout}) async {
        capturedCommand = command;
        return 'pressHome';
      },
    );

    final result = await service.run(
      CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        metadata: <String, Object?>{'wdaUrl': 'http://127.0.0.1:8100'},
        action: CockpitSystemControlAction.pressHome,
      ),
    );

    expect(result.success, isTrue);
    expect(capturedCommand?.action, CockpitIosWdaAction.pressHome);
  });

  test(
    'ios simulator system shade actions execute through WebDriverAgent gestures',
    () async {
      final capturedActions = <CockpitIosWdaAction>[];
      final service = CockpitSystemControlActionService(
        systemControlService: CockpitSystemControlService(
          iosWdaEndpointProbe: (_, {required timeout}) async => true,
        ),
        iosWdaRunner: (command, {required timeout}) async {
          capturedActions.add(command.action);
          return command.action.name;
        },
      );

      for (final action in <CockpitSystemControlAction>[
        CockpitSystemControlAction.expandNotifications,
        CockpitSystemControlAction.expandQuickSettings,
        CockpitSystemControlAction.collapseSystemUi,
      ]) {
        final result = await service.run(
          CockpitSystemControlActionRequest(
            platform: 'ios',
            deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
            metadata: const <String, Object?>{
              'wdaUrl': 'http://127.0.0.1:8100',
            },
            action: action,
          ),
        );

        expect(result.success, isTrue);
      }

      expect(capturedActions, <CockpitIosWdaAction>[
        CockpitIosWdaAction.expandNotifications,
        CockpitIosWdaAction.expandQuickSettings,
        CockpitIosWdaAction.collapseSystemUi,
      ]);
    },
  );

  test('missing required parameters fail before spawning process', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.tap,
      ),
    );

    expect(result.success, isFalse);
    expect(result.availability, CockpitSystemControlAvailability.available);
    expect(result.errorCode, 'missingSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test(
    'empty required string parameters fail before spawning process',
    () async {
      final processManager = _FakeProcessManager();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'ios',
          deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
          appId: 'dev.cockpit.example',
          action: CockpitSystemControlAction.grantPermission,
          parameters: <String, Object?>{'permission': '   '},
        ),
      );

      expect(result.success, isFalse);
      expect(result.errorCode, 'missingSystemActionParameter');
      expect(result.recommendedNextStep, 'fixActionPayload');
      expect(processManager.starts, isEmpty);
    },
  );

  test('fractional integer parameters fail before spawning process', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.tap,
        parameters: <String, Object?>{'x': 42.7, 'y': 88},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test('bounded integer parameters reject out-of-range values early', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        action: CockpitSystemControlAction.setStatusBar,
        parameters: <String, Object?>{'batteryLevel': 101},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test('non-string text parameters fail before spawning process', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.pressKey,
        parameters: <String, Object?>{'key': 13},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test('runShell rejects non-list command parameters', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.runShell,
        parameters: <String, Object?>{'command': 'echo ok'},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test(
    'runShell rejects empty command arrays before spawning process',
    () async {
      final processManager = _FakeProcessManager();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          action: CockpitSystemControlAction.runShell,
          parameters: <String, Object?>{'command': <String>[]},
        ),
      );

      expect(result.success, isFalse);
      expect(result.errorCode, 'missingSystemActionParameter');
      expect(result.recommendedNextStep, 'fixActionPayload');
      expect(processManager.starts, isEmpty);
    },
  );

  test('runShell rejects non-string command entries', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.runShell,
        parameters: <String, Object?>{
          'command': <Object?>['echo', 1],
        },
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test('android grantPermission rejects non-string permission', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        appId: 'dev.cockpit.example',
        action: CockpitSystemControlAction.grantPermission,
        parameters: <String, Object?>{'permission': 42},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test('android setOrientation rejects non-string orientation', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.setOrientation,
        parameters: <String, Object?>{'orientation': 1},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test('android package aliases reject non-string values', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.activateWindow,
        parameters: <String, Object?>{'packageId': 123},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test('ios app aliases reject non-string values', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        action: CockpitSystemControlAction.activateWindow,
        parameters: <String, Object?>{'appId': 123},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test('ios app payload rejects undeclared packageId aliases', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        action: CockpitSystemControlAction.activateWindow,
        parameters: <String, Object?>{'packageId': 'dev.cockpit.example'},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test('fractional longPress duration fails before spawning process', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.longPress,
        parameters: <String, Object?>{'x': 42, 'y': 88, 'durationMs': 1.5},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test('non-positive drag duration fails before spawning process', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.drag,
        parameters: <String, Object?>{
          'startX': 10,
          'startY': 20,
          'endX': 30,
          'endY': 40,
          'durationMs': 0,
        },
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test(
    'invalid optional integer parameters do not fall back to defaults',
    () async {
      final processManager = _FakeProcessManager();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'macos',
          appId: 'dev.cockpit.example',
          action: CockpitSystemControlAction.readUiTree,
          parameters: <String, Object?>{'maxDepth': 'deep', 'maxNodes': 20},
        ),
      );

      expect(result.success, isFalse);
      expect(result.errorCode, 'invalidSystemActionParameter');
      expect(result.recommendedNextStep, 'fixActionPayload');
      expect(processManager.starts, isEmpty);
    },
  );

  test('readUiTree enforces positive integer limits', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'windows',
        processId: 4242,
        action: CockpitSystemControlAction.readUiTree,
        parameters: <String, Object?>{'maxDepth': 0, 'maxNodes': 20},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test('ios status bar rejects invalid integer overrides', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        action: CockpitSystemControlAction.setStatusBar,
        parameters: <String, Object?>{'time': '09:41', 'wifiBars': 1.5},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test('ios grantPermission rejects unsupported privacy services', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        appId: 'dev.cockpit.example',
        action: CockpitSystemControlAction.grantPermission,
        parameters: <String, Object?>{'permission': 'camera'},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test('ios grantPermission rejects undeclared service aliases', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        appId: 'dev.cockpit.example',
        action: CockpitSystemControlAction.grantPermission,
        parameters: <String, Object?>{'service': 'photos'},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test('ios setContentSize rejects unsupported categories', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        action: CockpitSystemControlAction.setContentSize,
        parameters: <String, Object?>{'contentSize': 'huge'},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test('ios status bar rejects unsupported string overrides', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        action: CockpitSystemControlAction.setStatusBar,
        parameters: <String, Object?>{
          'time': '09:41',
          'dataNetwork': 'bluetooth',
        },
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test('setLocation rejects non-numeric coordinates', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.setLocation,
        parameters: <String, Object?>{
          'latitude': 'north',
          'longitude': -122.009,
        },
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test('setLocation rejects undeclared coordinate aliases', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.setLocation,
        parameters: <String, Object?>{'lat': 37.3349, 'lng': -122.009},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test('android setContentSize rejects numeric contentSize payloads', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.setContentSize,
        parameters: <String, Object?>{'contentSize': 1.3},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test(
    'android readUiTree executes the bundled UI Automation driver',
    () async {
      final processManager = _FakeProcessManager();
      final androidUiAutomation = _FakeAndroidUiAutomation();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
        androidUiAutomation: androidUiAutomation,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          action: CockpitSystemControlAction.readUiTree,
        ),
      );

      expect(result.success, isTrue);
      expect(result.stdout, '<?xml version="1.0"?><hierarchy />');
      expect(result.command, <String>[
        'adb',
        '-s',
        'emulator-5554',
        'shell',
        'am',
        'instrument',
        '-e',
        'class',
        'dev.cockpit.driver.CockpitDriverTest#dumpUiTree',
        'dev.cockpit.driver.test/androidx.test.runner.AndroidJUnitRunner',
      ]);
      expect(androidUiAutomation.lastAction, 'readUiTree');
      expect(androidUiAutomation.deviceId, 'emulator-5554');
      expect(androidUiAutomation.maxDepth, 16);
      expect(androidUiAutomation.maxNodes, 2000);
      expect(processManager.starts, isEmpty);
    },
  );

  test('android activateWindow launches package through adb monkey', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        appId: 'dev.cockpit.example',
        action: CockpitSystemControlAction.activateWindow,
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'adb',
      '-s',
      'emulator-5554',
      'shell',
      'monkey',
      '-p',
      "'dev.cockpit.example'",
      '-c',
      'android.intent.category.LAUNCHER',
      '1',
    ]);
  });

  test('android action reports an unreachable adb device precisely', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
      systemControlService: CockpitSystemControlService(
        androidDeviceStateProbe: (_, {required timeout}) async {
          return const CockpitAndroidDeviceProbeResult.blocked(
            state: 'offline',
            failureReason: 'device offline',
          );
        },
      ),
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        appId: 'dev.cockpit.example',
        action: CockpitSystemControlAction.activateWindow,
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'androidDeviceUnavailable');
    expect(
      result.errorMessage,
      'Android device emulator-5554 is unavailable: device offline.',
    );
    expect(result.recommendedNextStep, 'connectAndroidDevice');
    expect(processManager.starts, isEmpty);
  });

  test('android grantPermission accepts appId as the package id', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        appId: 'dev.cockpit.example',
        action: CockpitSystemControlAction.grantPermission,
        parameters: <String, Object?>{
          'permission': 'android.permission.CAMERA',
        },
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'adb',
      '-s',
      'emulator-5554',
      'shell',
      'pm',
      'grant',
      "'dev.cockpit.example'",
      "'android.permission.CAMERA'",
    ]);
  });

  test('android revokePermission uses adb pm revoke', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        appId: 'dev.cockpit.example',
        action: CockpitSystemControlAction.revokePermission,
        parameters: <String, Object?>{
          'permission': 'android.permission.CAMERA',
        },
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'adb',
      '-s',
      'emulator-5554',
      'shell',
      'pm',
      'revoke',
      "'dev.cockpit.example'",
      "'android.permission.CAMERA'",
    ]);
  });

  test('android pushFile uses adb push', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.pushFile,
        parameters: <String, Object?>{
          'sourcePath': '/tmp/input.wav',
          'destinationPath': '/sdcard/Download/input.wav',
        },
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'adb',
      '-s',
      'emulator-5554',
      'push',
      '/tmp/input.wav',
      '/sdcard/Download/input.wav',
    ]);
  });

  test('android pressKey sends adb keyevent', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.pressKey,
        parameters: <String, Object?>{'key': 'KEYCODE_ENTER'},
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'adb',
      '-s',
      'emulator-5554',
      'shell',
      'input',
      'keyevent',
      "'KEYCODE_ENTER'",
    ]);
  });

  test('android terminateApp force-stops the package', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        appId: 'dev.cockpit.example',
        action: CockpitSystemControlAction.terminateApp,
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'adb',
      '-s',
      'emulator-5554',
      'shell',
      'am',
      'force-stop',
      "'dev.cockpit.example'",
    ]);
  });

  test(
    'android setAppearance maps dark mode to UiModeManager night yes',
    () async {
      final processManager = _FakeProcessManager();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          action: CockpitSystemControlAction.setAppearance,
          parameters: <String, Object?>{'appearance': 'dark'},
        ),
      );

      expect(result.success, isTrue);
      expect(result.command, <String>[
        'adb',
        '-s',
        'emulator-5554',
        'shell',
        'cmd',
        'uimode',
        'night',
        'yes',
      ]);
    },
  );

  test('android setAppearance rejects undeclared night aliases', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.setAppearance,
        parameters: <String, Object?>{'appearance': 'night'},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test('android setAppearance rejects undeclared system aliases', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.setAppearance,
        parameters: <String, Object?>{'appearance': 'system'},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test('android setContentSize maps content token to font scale', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.setContentSize,
        parameters: <String, Object?>{'contentSize': 'accessibility-large'},
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'adb',
      '-s',
      'emulator-5554',
      'shell',
      'settings',
      'put',
      'system',
      'font_scale',
      '1.8',
    ]);
  });

  test('android pressVolumeUp sends the hardware volume key', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.pressVolumeUp,
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'adb',
      '-s',
      'emulator-5554',
      'shell',
      'input',
      'keyevent',
      'KEYCODE_VOLUME_UP',
    ]);
  });

  test(
    'android dismissSystemDialog accepts common system permission buttons',
    () async {
      final processManager = _FakeProcessManager();
      final androidUiAutomation = _FakeAndroidUiAutomation();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
        androidUiAutomation: androidUiAutomation,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          action: CockpitSystemControlAction.dismissSystemDialog,
          parameters: <String, Object?>{'decision': 'accept'},
        ),
      );

      expect(result.success, isTrue);
      expect(result.command, <String>[
        'adb',
        '-s',
        'emulator-5554',
        'shell',
        'am',
        'instrument',
        '-e',
        'class',
        'dev.cockpit.driver.CockpitDriverTest#tapSystemDialog',
        'dev.cockpit.driver.test/androidx.test.runner.AndroidJUnitRunner',
      ]);
      expect(androidUiAutomation.lastAction, 'dismissSystemDialog');
      expect(androidUiAutomation.decision, 'accept');
      expect(processManager.starts, isEmpty);
    },
  );

  test(
    'android dismissSystemDialog dismisses or backs out of dialogs',
    () async {
      final processManager = _FakeProcessManager();
      final androidUiAutomation = _FakeAndroidUiAutomation();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
        androidUiAutomation: androidUiAutomation,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          action: CockpitSystemControlAction.dismissSystemDialog,
          parameters: <String, Object?>{'decision': 'dismiss'},
        ),
      );

      expect(result.success, isTrue);
      expect(androidUiAutomation.lastAction, 'dismissSystemDialog');
      expect(androidUiAutomation.decision, 'dismiss');
      expect(processManager.starts, isEmpty);
    },
  );

  test('android dismissSystemDialog rejects invalid decisions', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.dismissSystemDialog,
        parameters: <String, Object?>{'decision': 'maybe'},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(processManager.starts, isEmpty);
  });

  test('android expandNotifications opens the notification shade', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.expandNotifications,
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'adb',
      '-s',
      'emulator-5554',
      'shell',
      'cmd',
      'statusbar',
      'expand-notifications',
    ]);
  });

  test('android postNotification uses cmd notification post', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.postNotification,
        parameters: <String, Object?>{
          'title': 'Download complete',
          'body': 'Model is ready',
          'tag': 'model-download',
        },
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'adb',
      '-s',
      'emulator-5554',
      'shell',
      'cmd',
      'notification',
      'post',
      '--title',
      "'Download complete'",
      "'model-download'",
      "'Model is ready'",
    ]);
  });

  test('android postNotification rejects empty payloads', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.postNotification,
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'missingSystemActionParameter');
    expect(processManager.starts, isEmpty);
  });

  test(
    'android tapNotification expands notifications and taps matching text',
    () async {
      final processManager = _FakeProcessManager();
      final androidUiAutomation = _FakeAndroidUiAutomation();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
        androidUiAutomation: androidUiAutomation,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          action: CockpitSystemControlAction.tapNotification,
          parameters: <String, Object?>{'title': 'Download complete'},
        ),
      );

      expect(result.success, isTrue);
      expect(androidUiAutomation.lastAction, 'tapNotification');
      expect(androidUiAutomation.text, 'Download complete');
      expect(processManager.starts, isEmpty);
    },
  );

  test(
    'android recoverToApp collapses system UI and relaunches package',
    () async {
      final processManager = _FakeProcessManager();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          appId: 'dev.cockpit.example',
          action: CockpitSystemControlAction.recoverToApp,
        ),
      );

      expect(result.success, isTrue);
      expect(result.command.take(5), <String>[
        'adb',
        '-s',
        'emulator-5554',
        'shell',
        'sh',
      ]);
      expect(result.command[5], '-c');
      expect(result.command[6], contains('cmd statusbar collapse'));
    },
  );

  test(
    'android resolveBlockers safely dismisses dialogs and restores app focus',
    () async {
      final processManager = _FakeProcessManager(
        androidFocusOutput:
            'mCurrentFocus=Window{1 u0 com.android.permissioncontroller/com.android.permissioncontroller.permission.ui.GrantPermissionsActivity}',
      );
      final androidUiAutomation = _FakeAndroidUiAutomation();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
        androidUiAutomation: androidUiAutomation,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          appId: 'dev.cockpit.example',
          action: CockpitSystemControlAction.resolveBlockers,
        ),
      );

      expect(result.success, isTrue);
      expect(androidUiAutomation.lastAction, 'dismissSystemDialog');
      expect(androidUiAutomation.decision, 'dismiss');
      expect(processManager.starts, hasLength(2));
      expect(
        processManager.starts.last.arguments.last,
        contains('dev.cockpit.example'),
      );
      expect(result.stdout, contains('dismissSystemDialog'));
      expect(result.stdout, isNot(contains('dismissKeyboard')));
      expect(result.stdout, contains('recoverToApp'));
      expect(result.changed, isTrue);
    },
  );

  test(
    'android resolveBlockers is a fast no-op when the app has focus',
    () async {
      final processManager = _FakeProcessManager(
        androidFocusOutput:
            'mCurrentFocus=Window{1 u0 dev.cockpit.example/.MainActivity}',
      );
      final androidUiAutomation = _FakeAndroidUiAutomation();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
        androidUiAutomation: androidUiAutomation,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          appId: 'dev.cockpit.example',
          action: CockpitSystemControlAction.resolveBlockers,
        ),
      );

      expect(result.success, isTrue);
      expect(result.changed, isFalse);
      expect(result.stdout, contains('"focus": "app"'));
      expect(androidUiAutomation.lastAction, isNull);
      expect(processManager.starts, isEmpty);
    },
  );

  test('android resolveBlockers rejects invalid recovery parameters', () async {
    final processManager = _FakeProcessManager(
      androidFocusOutput:
          'mCurrentFocus=Window{1 u0 dev.cockpit.example/.MainActivity}',
    );
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        appId: 'dev.cockpit.example',
        action: CockpitSystemControlAction.resolveBlockers,
        parameters: <String, Object?>{'dismissKeyboard': 'sometimes'},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(processManager.starts, isEmpty);
  });

  test(
    'android resolveBlockers dismisses a proven keyboard only on opt-in',
    () async {
      final processManager = _FakeProcessManager(
        androidFocusOutput:
            'mCurrentFocus=Window{1 u0 dev.cockpit.example/.MainActivity}\n'
            'inputMethod=\nmInputShown=true',
      );
      final androidUiAutomation = _FakeAndroidUiAutomation();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
        androidUiAutomation: androidUiAutomation,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          appId: 'dev.cockpit.example',
          action: CockpitSystemControlAction.resolveBlockers,
          parameters: <String, Object?>{'dismissKeyboard': true},
        ),
      );

      expect(result.success, isTrue);
      expect(result.changed, isTrue);
      expect(androidUiAutomation.lastAction, isNull);
      expect(processManager.starts, hasLength(1));
      expect(
        processManager.starts.single.arguments,
        containsAllInOrder(<String>['input', 'keyevent', 'KEYCODE_BACK']),
      );
      expect(result.stdout, contains('dismissKeyboard'));
      expect(result.stdout, isNot(contains('recoverToApp')));
    },
  );

  test(
    'android preparePermissions grants each permission and recovers app',
    () async {
      final processManager = _FakeProcessManager();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          appId: 'dev.cockpit.example',
          action: CockpitSystemControlAction.preparePermissions,
          parameters: <String, Object?>{
            'permissions': <String>[
              'android.permission.CAMERA',
              'android.permission.RECORD_AUDIO',
            ],
          },
        ),
      );

      expect(result.success, isTrue);
      expect(result.recommendedNextStep, 'readPostActionState');
      final payload = jsonDecode(result.stdout!) as Map<String, Object?>;
      final steps = payload['steps']! as List<Object?>;
      expect(steps, hasLength(3));
      expect(
        processManager.starts.map((start) => start.arguments.join(' ')),
        containsAll(<String>[
          "-s emulator-5554 shell pm grant 'dev.cockpit.example' 'android.permission.CAMERA'",
          "-s emulator-5554 shell pm grant 'dev.cockpit.example' 'android.permission.RECORD_AUDIO'",
        ]),
      );
      expect(
        processManager.starts.last.arguments.join(' '),
        contains('monkey -p'),
      );
    },
  );

  test(
    'android stabilizeForScreenshot runs available stabilization steps',
    () async {
      final processManager = _FakeProcessManager();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          appId: 'dev.cockpit.example',
          action: CockpitSystemControlAction.stabilizeForScreenshot,
          parameters: <String, Object?>{
            'orientation': 'portrait',
            'appearance': 'dark',
          },
        ),
      );

      expect(result.success, isTrue);
      expect(result.recommendedNextStep, 'captureScreenshot');
      final commands = processManager.starts
          .map((start) => start.arguments.join(' '))
          .join('\n');
      expect(commands, contains('input keyevent KEYCODE_BACK'));
      expect(commands, contains('cmd statusbar collapse'));
      expect(commands, contains('user_rotation 0'));
      expect(commands, contains('cmd uimode night yes'));
      expect(commands, contains('monkey -p'));
    },
  );

  test(
    'ios simulator stabilizeForScreenshot uses auto-discovered WebDriverAgent for native steps',
    () async {
      final processManager = _FakeProcessManager();
      final capturedActions = <CockpitIosWdaAction>[];
      final service = CockpitSystemControlActionService(
        processManager: processManager,
        systemControlService: CockpitSystemControlService(
          iosWdaEndpointProbe: (uri, {required timeout}) async =>
              uri == Uri.parse('http://127.0.0.1:8100'),
        ),
        iosWdaRunner: (command, {required timeout}) async {
          capturedActions.add(command.action);
          return '${command.action.name} ok';
        },
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'ios',
          deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
          appId: 'dev.cockpit.example',
          action: CockpitSystemControlAction.stabilizeForScreenshot,
        ),
      );

      expect(result.success, isTrue);
      expect(
        capturedActions,
        containsAll(<CockpitIosWdaAction>[
          CockpitIosWdaAction.dismissKeyboard,
          CockpitIosWdaAction.collapseSystemUi,
        ]),
      );
      expect(result.limitations.join('\n'), isNot(contains('dismissKeyboard')));
      expect(
        processManager.starts
            .map((start) => start.arguments.join(' '))
            .join('\n'),
        contains(
          'simctl launch 6FD25DED-11E9-4AE9-B4B5-EDF4601981DC dev.cockpit.example',
        ),
      );
    },
  );

  test(
    'android stabilizeForScreenshot without app target skips optional recovery',
    () async {
      final processManager = _FakeProcessManager();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          action: CockpitSystemControlAction.stabilizeForScreenshot,
        ),
      );

      expect(result.success, isTrue);
      expect(
        result.limitations.join('\n'),
        contains(
          'Optional system actions failed and were skipped: recoverToApp',
        ),
      );
      final payload = jsonDecode(result.stdout!) as Map<String, Object?>;
      final steps = (payload['steps']! as List<Object?>)
          .cast<Map<String, Object?>>();
      final recoverStep = steps.singleWhere(
        (step) => step['action'] == 'recoverToApp',
      );
      expect(recoverStep['success'], isFalse);
      expect(recoverStep['optional'], isTrue);
    },
  );

  test(
    'android stabilizeForScreenshot statusBar stable applies SystemUI demo mode',
    () async {
      final processManager = _FakeProcessManager();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          appId: 'dev.cockpit.example',
          action: CockpitSystemControlAction.stabilizeForScreenshot,
          parameters: <String, Object?>{'statusBar': 'stable'},
        ),
      );

      expect(result.success, isTrue);
      final commands = processManager.starts
          .map((start) => start.arguments.join(' '))
          .join('\n');
      expect(commands, contains('settings put global sysui_demo_allowed 1'));
      expect(commands, contains('-e command clock -e hhmm 0941'));
    },
  );

  test(
    'android grantPermission success omits iOS simctl limitations',
    () async {
      final processManager = _FakeProcessManager();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          appId: 'dev.cockpit.example',
          action: CockpitSystemControlAction.grantPermission,
          parameters: <String, Object?>{
            'permission': 'android.permission.CAMERA',
          },
        ),
      );

      expect(result.success, isTrue);
      expect(
        result.limitations,
        isNot(contains('simctl privacy may terminate the app')),
      );
    },
  );

  test('ios physical device installs apps through devicectl', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '00008110-001234',
        appId: 'dev.cockpit.example',
        action: CockpitSystemControlAction.installApp,
        parameters: <String, Object?>{'appPath': '/tmp/example.app'},
      ),
    );

    expect(result.success, isTrue);
    expect(result.availability, CockpitSystemControlAvailability.available);
    expect(result.command, <String>[
      'xcrun',
      'devicectl',
      'device',
      'install',
      'app',
      '--device',
      '00008110-001234',
      '/tmp/example.app',
    ]);
    expect(processManager.starts.single.executable, 'xcrun');
    expect(processManager.starts.single.arguments, result.command.skip(1));
  });

  test('android setStatusBar drives SystemUI demo mode', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.setStatusBar,
        parameters: <String, Object?>{
          'time': '9:41',
          'wifiMode': 'active',
          'wifiBars': 3,
          'cellularMode': 'active',
          'cellularBars': 4,
          'batteryState': 'charged',
          'batteryLevel': 100,
        },
      ),
    );

    expect(result.success, isTrue);
    expect(result.command.take(6), <String>[
      'adb',
      '-s',
      'emulator-5554',
      'shell',
      'sh',
      '-c',
    ]);
    final script = result.command.last;
    expect(script, contains('settings put global sysui_demo_allowed 1'));
    expect(script, contains('-e command enter'));
    expect(script, contains('-e command clock -e hhmm 0941'));
    expect(
      script,
      contains('-e command network -e wifi show -e fully true -e level 3'),
    );
    expect(
      script,
      contains('-e command network -e mobile show -e fully true -e level 4'),
    );
    expect(
      script,
      contains('-e command battery -e level 100 -e plugged true'),
      reason: '"charged" means full while still on power, matching iOS.',
    );
  });

  test('android clearStatusBar exits SystemUI demo mode', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.clearStatusBar,
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'adb',
      '-s',
      'emulator-5554',
      'shell',
      'am',
      'broadcast',
      '-a',
      'com.android.systemui.demo',
      '-e',
      'command',
      'exit',
    ]);
  });

  test('macos openSystemSettings opens System Settings by default', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'macos',
        action: CockpitSystemControlAction.openSystemSettings,
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>['open', 'x-apple.systempreferences:']);
  });

  test('windows openSystemSettings starts the ms-settings target', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'windows',
        action: CockpitSystemControlAction.openSystemSettings,
        parameters: <String, Object?>{'settingsAction': 'ms-settings:display'},
      ),
    );

    expect(result.success, isTrue);
    expect(result.command.first, 'powershell');
    final script = _decodeWindowsPowershellScript(result.command);
    expect(script, contains(r'Start-Process -FilePath $args[0]'));
    expect(script, contains("} 'ms-settings:display'"));
  });

  test('macos resetPermission resets a TCC service through tccutil', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'macos',
        appId: 'dev.cockpit.example',
        action: CockpitSystemControlAction.resetPermission,
        parameters: <String, Object?>{'permission': 'camera'},
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'tccutil',
      'reset',
      'Camera',
      'dev.cockpit.example',
    ]);
  });

  test('macos setAppearance toggles dark mode through System Events', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'macos',
        action: CockpitSystemControlAction.setAppearance,
        parameters: <String, Object?>{'appearance': 'dark'},
      ),
    );

    expect(result.success, isTrue);
    expect(result.command.first, 'osascript');
    expect(result.command.last, contains('set dark mode to true'));
  });

  test('macos Automation denial is reported as blocked', () async {
    final processManager = _TransientFailingProcessManager(
      failures: const <_FakeProcessExit>[
        _FakeProcessExit(
          exitCode: 1,
          stderr: 'execution error: Error: Error: denied (-1743)',
        ),
      ],
    );
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'macos',
        action: CockpitSystemControlAction.setAppearance,
        parameters: <String, Object?>{'appearance': 'dark'},
      ),
    );

    expect(result.success, isFalse);
    expect(result.availability, CockpitSystemControlAvailability.blocked);
    expect(result.errorCode, 'systemAutomationPermissionDenied');
    expect(result.recommendedNextStep, 'grantSystemAutomationPermission');
  });

  test('windows setAppearance writes the personalize registry keys', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'windows',
        action: CockpitSystemControlAction.setAppearance,
        parameters: <String, Object?>{'appearance': 'dark'},
      ),
    );

    expect(result.success, isTrue);
    expect(result.command.first, 'powershell');
    final script = _decodeWindowsPowershellScript(result.command);
    expect(script, contains('AppsUseLightTheme'));
    expect(script, contains("} 'dark'"));
  });

  test('linux postNotification posts through notify-send', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'linux',
        action: CockpitSystemControlAction.postNotification,
        parameters: <String, Object?>{
          'title': 'Build done',
          'body': 'All tests passed',
        },
      ),
    );

    expect(result.success, isTrue);
    expect(result.command.join(' '), contains('notify-send'));
    expect(result.command, contains('Build done'));
    expect(result.command, contains('All tests passed'));
  });

  test('macos pushFile copies between host paths', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'macos',
        action: CockpitSystemControlAction.pushFile,
        parameters: <String, Object?>{
          'sourcePath': '/tmp/in.json',
          'destinationPath': '/tmp/out/in.json',
        },
      ),
    );

    expect(result.success, isTrue);
    expect(result.command.join(' '), contains('cp -R'));
    expect(result.command, contains('/tmp/in.json'));
    expect(result.command, contains('/tmp/out/in.json'));
  });

  test('macos addMedia defaults to the host Downloads folder', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'macos',
        action: CockpitSystemControlAction.addMedia,
        parameters: <String, Object?>{'sourcePath': '/tmp/photo.png'},
      ),
    );

    expect(result.success, isTrue);
    expect(result.command.join(' '), contains('Downloads'));
  });

  test('macos readDeviceInfo reports host hardware details', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'macos',
        action: CockpitSystemControlAction.readDeviceInfo,
      ),
    );

    expect(result.success, isTrue);
    expect(result.command.join(' '), contains('sw_vers'));
    expect(result.command.join(' '), contains('hw.model'));
  });

  test('linux readFocusState reads the active window via xdotool', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'linux',
        action: CockpitSystemControlAction.readFocusState,
      ),
    );

    expect(result.success, isTrue);
    expect(result.command.join(' '), contains('getactivewindow'));
  });

  test('linux readFocusState reports empty focus instead of failing', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'linux',
        action: CockpitSystemControlAction.readFocusState,
      ),
    );

    expect(result.success, isTrue);
    expect(result.command.join(' '), contains('state=no-active-window'));
    expect(result.command.join(' '), contains('exit 0'));
    expect(result.errorCode, isNull);
  });

  test('macos recoverToApp activates the target application', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
      macosApplicationActivator:
          ({required appId, required processId, required timeout}) async {
            return const CockpitMacosApplicationActivation(
              processId: 4242,
              appId: 'dev.cockpit.example',
              bundlePath: '/workspace/build/Cockpit Example.app',
              changed: true,
            );
          },
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'macos',
        appId: 'dev.cockpit.example',
        processId: 4242,
        action: CockpitSystemControlAction.recoverToApp,
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'open',
      '/workspace/build/Cockpit Example.app',
    ]);
    expect(processManager.starts, isEmpty);
  });

  test('macos focus probe uses AppKit without System Events', () async {
    final processManager = _ResultProcessManager(
      ProcessResult(
        0,
        0,
        '{"targetFrontmost":true,"frontmostProcessId":4242,"frontmostAppId":"dev.cockpit.example"}\n',
        '',
      ),
    );

    final focus = await cockpitReadMacosApplicationFocus(
      processId: 4242,
      timeout: const Duration(seconds: 1),
      processManager: processManager,
    );

    expect(focus.targetFrontmost, isTrue);
    expect(focus.frontmostProcessId, 4242);
    expect(focus.frontmostAppId, 'dev.cockpit.example');
    expect(focus.sessionLocked, isFalse);
    expect(processManager.executable, 'osascript');
    expect(
      processManager.arguments,
      containsAllInOrder(<String>['-l', 'JavaScript', '-e']),
    );
    expect(processManager.arguments.join('\n'), contains('NSWorkspace'));
    expect(
      processManager.arguments.join('\n'),
      contains("typeof rawFrontmostAppId === 'string'"),
    );
    expect(
      processManager.arguments.join('\n'),
      isNot(contains('System Events')),
    );
    expect(processManager.arguments.last, '4242');
  }, skip: !Platform.isMacOS);

  test('macos resolveBlockers only activates the exact target app', () async {
    final processManager = _FakeProcessManager();
    var dialogChecks = 0;
    int? activatedProcessId;
    final service = CockpitSystemControlActionService(
      processManager: processManager,
      macosSystemDialogHandler:
          ({required processId, required decision, required timeout}) async {
            dialogChecks += 1;
            return 'dismissSystemDialog decision=$decision handled=false reason=noDialog';
          },
      macosApplicationFocusReader:
          ({required processId, required timeout}) async =>
              const CockpitMacosApplicationFocus(
                targetFrontmost: false,
                frontmostProcessId: 42,
                frontmostAppId: 'com.apple.Finder',
              ),
      macosApplicationActivator:
          ({required appId, required processId, required timeout}) async {
            activatedProcessId = processId;
            return const CockpitMacosApplicationActivation(
              processId: 4242,
              appId: 'dev.cockpit.example',
              bundlePath: '/workspace/build/Cockpit Example.app',
              changed: true,
            );
          },
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'macos',
        appId: 'dev.cockpit.example',
        processId: 4242,
        action: CockpitSystemControlAction.resolveBlockers,
      ),
    );

    expect(result.success, isTrue);
    expect(result.changed, isTrue);
    expect(dialogChecks, 0);
    expect(activatedProcessId, 4242);
    expect(processManager.starts, isEmpty);
  });

  test(
    'macos resolveBlockers avoids native recovery when the target is frontmost',
    () async {
      final processManager = _FakeProcessManager();
      var dialogChecks = 0;
      final service = CockpitSystemControlActionService(
        processManager: processManager,
        macosSystemDialogHandler:
            ({required processId, required decision, required timeout}) async {
              dialogChecks += 1;
              return 'dismissSystemDialog decision=$decision handled=false reason=noDialog';
            },
        macosApplicationFocusReader:
            ({required processId, required timeout}) async {
              expect(processId, 4242);
              return const CockpitMacosApplicationFocus(
                targetFrontmost: true,
                frontmostProcessId: 4242,
                frontmostAppId: 'dev.cockpit.example',
              );
            },
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'macos',
          appId: 'dev.cockpit.example',
          processId: 4242,
          action: CockpitSystemControlAction.resolveBlockers,
        ),
      );

      expect(result.success, isTrue);
      expect(result.changed, isFalse);
      expect(dialogChecks, 0);
      expect(processManager.starts, isEmpty);
    },
  );

  test('macos resolveBlockers reports a locked desktop without AX', () async {
    final processManager = _FakeProcessManager();
    var dialogChecks = 0;
    final service = CockpitSystemControlActionService(
      processManager: processManager,
      macosSystemDialogHandler:
          ({required processId, required decision, required timeout}) async {
            dialogChecks += 1;
            return 'dismissSystemDialog decision=$decision handled=false';
          },
      macosApplicationFocusReader:
          ({required processId, required timeout}) async =>
              const CockpitMacosApplicationFocus(
                targetFrontmost: false,
                frontmostProcessId: 478,
                frontmostAppId: 'com.apple.loginwindow',
              ),
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'macos',
        appId: 'dev.cockpit.example',
        processId: 4242,
        action: CockpitSystemControlAction.resolveBlockers,
      ),
    );

    expect(result.success, isFalse);
    expect(result.availability, CockpitSystemControlAvailability.blocked);
    expect(result.errorCode, 'macosSessionLocked');
    expect(result.recommendedNextStep, 'unlockMacosSession');
    expect(result.changed, isNull);
    expect(dialogChecks, 0);
    expect(processManager.starts, isEmpty);
  });

  test('macos resolveBlockers never invokes AX dialog handling', () async {
    final processManager = _FakeProcessManager();
    var dialogChecks = 0;
    int? activatedProcessId;
    final service = CockpitSystemControlActionService(
      processManager: processManager,
      macosSystemDialogHandler:
          ({required processId, required decision, required timeout}) async {
            dialogChecks += 1;
            return 'dismissSystemDialog decision=$decision handled=true';
          },
      macosApplicationFocusReader:
          ({required processId, required timeout}) async =>
              const CockpitMacosApplicationFocus(
                targetFrontmost: false,
                frontmostProcessId: 42,
                frontmostAppId: 'com.apple.Finder',
              ),
      macosApplicationActivator:
          ({required appId, required processId, required timeout}) async {
            activatedProcessId = processId;
            return const CockpitMacosApplicationActivation(
              processId: 4242,
              appId: 'dev.cockpit.example',
              bundlePath: '/workspace/build/Cockpit Example.app',
              changed: true,
            );
          },
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'macos',
        appId: 'dev.cockpit.example',
        processId: 4242,
        action: CockpitSystemControlAction.resolveBlockers,
        parameters: <String, Object?>{'decision': 'dismiss'},
      ),
    );

    expect(result.success, isTrue);
    expect(result.changed, isTrue);
    expect(dialogChecks, 0);
    expect(activatedProcessId, 4242);
    expect(processManager.starts, isEmpty);
  });

  test('macos resolveBlockers rejects global keyboard dismissal', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'macos',
        appId: 'dev.cockpit.example',
        processId: 4242,
        action: CockpitSystemControlAction.resolveBlockers,
        parameters: <String, Object?>{'dismissKeyboard': true},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'unsupportedSystemActionParameter');
    expect(processManager.starts, isEmpty);
  });

  test('macos resolveBlockers rejects invalid recovery parameters', () async {
    final processManager = _FakeProcessManager();
    var focusChecks = 0;
    final service = CockpitSystemControlActionService(
      processManager: processManager,
      macosApplicationFocusReader:
          ({required processId, required timeout}) async {
            focusChecks += 1;
            return const CockpitMacosApplicationFocus(
              targetFrontmost: false,
              frontmostProcessId: 42,
              frontmostAppId: 'com.apple.Finder',
            );
          },
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'macos',
        appId: 'dev.cockpit.example',
        processId: 4242,
        action: CockpitSystemControlAction.resolveBlockers,
        parameters: <String, Object?>{'decision': 'maybe'},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(focusChecks, 0);
    expect(processManager.starts, isEmpty);
  });

  test('desktop dismissKeyboard reports unsupported truthfully', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'macos',
        action: CockpitSystemControlAction.dismissKeyboard,
      ),
    );

    expect(result.success, isFalse);
    expect(result.availability, CockpitSystemControlAvailability.unsupported);
    expect(processManager.starts, isEmpty);
  });

  test('android readSystemLogs tails logcat scoped to the app', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        appId: 'dev.cockpit.example',
        action: CockpitSystemControlAction.readSystemLogs,
        parameters: <String, Object?>{'lines': 80},
      ),
    );

    expect(result.success, isTrue);
    final script = result.command.last;
    expect(script, contains('logcat -d -v time -t 80'));
    expect(script, contains('pidof -s'));
    expect(script, contains('dev.cockpit.example'));
  });

  test('android setBattery simulates an unplugged low battery', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.setBattery,
        parameters: <String, Object?>{'level': 7, 'plugged': false},
      ),
    );

    expect(result.success, isTrue);
    final script = result.command.last;
    expect(script, contains('dumpsys battery unplug'));
    expect(script, contains('dumpsys battery set level 7'));
  });

  test('android setBattery requires at least one parameter', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.setBattery,
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'missingSystemActionParameter');
    expect(processManager.starts, isEmpty);
  });

  test('android setBattery reset restores real battery reporting', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.setBattery,
        parameters: <String, Object?>{'reset': true},
      ),
    );

    expect(result.success, isTrue);
    expect(result.command.last, "'exec dumpsys battery reset'");
  });

  test('android readSystemLogs tails logcat without app scoping', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.readSystemLogs,
      ),
    );

    expect(result.success, isTrue);
    expect(result.command.last, "'exec logcat -d -v time -t 200'");
  });

  test('linux readSystemLogs reads a bounded journalctl tail', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'linux',
        action: CockpitSystemControlAction.readSystemLogs,
        parameters: <String, Object?>{'lines': 120},
      ),
    );

    expect(result.success, isTrue);
    expect(result.command.first, 'sh');
    expect(result.command, contains('120'));
    expect(result.command.join('\n'), contains('journalctl'));
  });

  test('windows readSystemLogs reads bounded application events', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'windows',
        action: CockpitSystemControlAction.readSystemLogs,
        parameters: <String, Object?>{'lines': 25},
      ),
    );

    expect(result.success, isTrue);
    expect(result.command.first, 'powershell');
    expect(
      _decodeWindowsPowershellScript(result.command),
      contains('Get-WinEvent -LogName Application -MaxEvents 25'),
    );
  });

  test('ios setStatusBar overrides simulator status bar values', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        action: CockpitSystemControlAction.setStatusBar,
        parameters: <String, Object?>{
          'time': '9:41',
          'batteryState': 'charged',
          'batteryLevel': 100,
        },
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'xcrun',
      'simctl',
      'status_bar',
      '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
      'override',
      '--time',
      '9:41',
      '--batteryState',
      'charged',
      '--batteryLevel',
      '100',
    ]);
  });

  test('android setConnectivity toggles wifi and airplane mode', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.setConnectivity,
        parameters: <String, Object?>{'wifi': false, 'airplaneMode': true},
      ),
    );

    expect(result.success, isTrue);
    final script = result.command.last;
    expect(script, contains('cmd connectivity airplane-mode enable'));
    expect(script, contains('svc wifi disable'));
  });

  test('ios simulator readSystemLogs reads the unified log', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        action: CockpitSystemControlAction.readSystemLogs,
        parameters: <String, Object?>{
          'lastMinutes': 5,
          'processName': 'Runner',
        },
      ),
    );

    expect(result.success, isTrue);
    expect(result.command.join(' '), contains('log show'));
    expect(result.command.join(' '), contains('tail -n'));
    expect(result.command, contains('5m'));
    expect(result.command, contains('Runner'));
  });

  test('ios simulator setLocale writes locale and language', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        action: CockpitSystemControlAction.setLocale,
        parameters: <String, Object?>{'locale': 'zh_CN'},
      ),
    );

    expect(result.success, isTrue);
    expect(result.command.join(' '), contains('AppleLocale'));
    expect(result.command, contains('zh_CN'));
    expect(result.command, contains('zh-CN'));
    expect(result.limitations.join('\n'), contains('Relaunch the app'));
  });

  test('macos readSystemLogs reads the recent unified log', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'macos',
        action: CockpitSystemControlAction.readSystemLogs,
      ),
    );

    expect(result.success, isTrue);
    expect(result.command.join(' '), contains('log show'));
    expect(result.command.join(' '), contains('tail -n'));
    expect(result.command, contains('2m'));
    expect(result.command, contains('200'));
  });

  test(
    'android readFocusState reports window focus without IME hangs',
    () async {
      final processManager = _FakeProcessManager();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          action: CockpitSystemControlAction.readFocusState,
        ),
      );

      expect(result.success, isTrue);
      expect(result.command.take(5), <String>[
        'adb',
        '-s',
        'emulator-5554',
        'shell',
        'sh',
      ]);
      expect(result.command[5], '-c');
      expect(result.command[6], contains('dumpsys window'));
      expect(result.command[6], isNot(contains('dumpsys input_method')));
    },
  );

  test('android setLocation sends emulator geo fix in lon lat order', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.setLocation,
        parameters: <String, Object?>{
          'latitude': 37.3349,
          'longitude': -122.009,
        },
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'adb',
      '-s',
      'emulator-5554',
      'emu',
      'geo',
      'fix',
      '-122.009',
      '37.3349',
    ]);
  });

  test('android setOrientation locks device rotation', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.setOrientation,
        parameters: <String, Object?>{'orientation': 'landscape'},
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'adb',
      '-s',
      'emulator-5554',
      'shell',
      'sh',
      '-c',
      "'settings put system accelerometer_rotation 0 && settings put system user_rotation 1'",
    ]);
  });

  test('android setOrientation rejects undeclared sensor aliases', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.setOrientation,
        parameters: <String, Object?>{'orientation': 'sensor'},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test('android setOrientation rejects undeclared hyphen aliases', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.setOrientation,
        parameters: <String, Object?>{'orientation': 'reverse-portrait'},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test('android setNetworkSpeed uses the emulator console', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.setNetworkSpeed,
        parameters: <String, Object?>{'networkSpeed': 'full'},
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'adb',
      '-s',
      'emulator-5554',
      'emu',
      'network',
      'speed',
      'full',
    ]);
  });

  test('android setNetworkSpeed rejects undeclared speed aliases', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.setNetworkSpeed,
        parameters: <String, Object?>{'speed': 'full'},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test('android setNetworkDelay uses the emulator console', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.setNetworkDelay,
        parameters: <String, Object?>{'networkDelay': 'none'},
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'adb',
      '-s',
      'emulator-5554',
      'emu',
      'network',
      'delay',
      'none',
    ]);
  });

  test('android setNetworkDelay rejects undeclared value aliases', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.setNetworkDelay,
        parameters: <String, Object?>{'value': 'none'},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(processManager.starts, isEmpty);
  });

  test('android readProcessList uses adb ps', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.readProcessList,
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'adb',
      '-s',
      'emulator-5554',
      'shell',
      'ps',
      '-A',
    ]);
  });

  test(
    'ios simulator activateWindow brings app forward without killing debug session',
    () async {
      final processManager = _FakeProcessManager();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'ios',
          deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
          appId: 'dev.cockpit.example',
          action: CockpitSystemControlAction.activateWindow,
        ),
      );

      expect(result.success, isTrue);
      expect(result.command, <String>[
        'xcrun',
        'simctl',
        'launch',
        '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        'dev.cockpit.example',
      ]);
    },
  );

  test('ios simulator grantPermission uses simctl privacy grant', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        appId: 'dev.cockpit.example',
        action: CockpitSystemControlAction.grantPermission,
        parameters: <String, Object?>{'permission': 'photos'},
      ),
    );

    expect(result.success, isTrue);
    expect(result.recommendedNextStep, 'relaunchAppThenReadState');
    expect(
      result.limitations,
      contains('simctl privacy may terminate the app'),
    );
    expect(result.command, <String>[
      'xcrun',
      'simctl',
      'privacy',
      '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
      'grant',
      'photos',
      'dev.cockpit.example',
    ]);
  });

  test('ios simulator resetPermission resets app privacy', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        appId: 'dev.cockpit.example',
        action: CockpitSystemControlAction.resetPermission,
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'xcrun',
      'simctl',
      'privacy',
      '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
      'reset',
      'all',
      'dev.cockpit.example',
    ]);
  });

  test('ios simulator installApp uses simctl install', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        action: CockpitSystemControlAction.installApp,
        parameters: <String, Object?>{'appPath': '/tmp/Runner.app'},
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'xcrun',
      'simctl',
      'install',
      '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
      '/tmp/Runner.app',
    ]);
  });

  test('ios simulator readSystemState lists device JSON', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        action: CockpitSystemControlAction.readSystemState,
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'xcrun',
      'simctl',
      'list',
      '-j',
      'devices',
      '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
    ]);
  });

  test(
    'ios simulator readSystemState retries transient CoreSimulator timeouts',
    () async {
      final processManager = _TransientHangingProcessManager();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'ios',
          deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
          action: CockpitSystemControlAction.readSystemState,
          timeout: Duration(milliseconds: 1),
        ),
      );

      expect(result.success, isTrue);
      expect(result.errorCode, isNull);
      expect(processManager.starts, hasLength(2));
      expect(
        processManager.starts.map((start) => start.arguments).toList(),
        everyElement(<String>[
          'simctl',
          'list',
          '-j',
          'devices',
          '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        ]),
      );
    },
  );

  test('ios simulator setClipboard writes through simctl pbcopy', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        action: CockpitSystemControlAction.setClipboard,
        parameters: <String, Object?>{'text': 'hello clipboard'},
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'sh',
      '-c',
      r'printf "%s" "$2" | xcrun simctl pbcopy "$1"',
      'flutter_cockpit_ios_clipboard',
      '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
      'hello clipboard',
    ]);
  });

  test('ios simulator setClipboard retries transient simctl exit', () async {
    final processManager = _TransientFailingProcessManager(
      failures: const <_FakeProcessExit>[
        _FakeProcessExit(
          exitCode: 60,
          stderr: 'Pasteboard service is not ready yet.',
        ),
      ],
    );
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        action: CockpitSystemControlAction.setClipboard,
        parameters: <String, Object?>{'text': 'hello clipboard'},
      ),
    );

    expect(result.success, isTrue);
    expect(result.errorCode, isNull);
    expect(processManager.starts, hasLength(2));
    expect(
      processManager.starts.map((start) => start.arguments).toList(),
      everyElement(<String>[
        '-c',
        r'printf "%s" "$2" | xcrun simctl pbcopy "$1"',
        'flutter_cockpit_ios_clipboard',
        '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        'hello clipboard',
      ]),
    );
  });

  test('ios simulator getClipboard reads through simctl pbpaste', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        action: CockpitSystemControlAction.getClipboard,
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'xcrun',
      'simctl',
      'pbpaste',
      '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
    ]);
  });

  test('ios simulator terminateApp uses simctl terminate', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        appId: 'dev.cockpit.example',
        action: CockpitSystemControlAction.terminateApp,
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'xcrun',
      'simctl',
      'terminate',
      '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
      'dev.cockpit.example',
    ]);
  });

  test('ios simulator setAppearance uses simctl ui appearance', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        action: CockpitSystemControlAction.setAppearance,
        parameters: <String, Object?>{'appearance': 'dark'},
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'xcrun',
      'simctl',
      'ui',
      '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
      'appearance',
      'dark',
    ]);
  });

  test(
    'ios simulator setAppearance rejects undeclared night aliases',
    () async {
      final processManager = _FakeProcessManager();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'ios',
          deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
          action: CockpitSystemControlAction.setAppearance,
          parameters: <String, Object?>{'appearance': 'night'},
        ),
      );

      expect(result.success, isFalse);
      expect(result.errorCode, 'invalidSystemActionParameter');
      expect(result.recommendedNextStep, 'fixActionPayload');
      expect(processManager.starts, isEmpty);
    },
  );

  test('ios simulator setContentSize uses simctl ui content_size', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        action: CockpitSystemControlAction.setContentSize,
        parameters: <String, Object?>{'contentSize': 'accessibility-large'},
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'xcrun',
      'simctl',
      'ui',
      '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
      'content_size',
      'accessibility-large',
    ]);
  });

  test('ios simulator setLocation uses simctl location set', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        action: CockpitSystemControlAction.setLocation,
        parameters: <String, Object?>{
          'latitude': 37.3349,
          'longitude': -122.009,
        },
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'xcrun',
      'simctl',
      'location',
      '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
      'set',
      '37.3349,-122.009',
    ]);
  });

  test('ios simulator openSystemSettings uses App-Prefs by default', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        action: CockpitSystemControlAction.openSystemSettings,
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'xcrun',
      'simctl',
      'openurl',
      '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
      'App-Prefs:',
    ]);
  });

  test(
    'ios simulator postNotification pipes APNS payload to simctl push',
    () async {
      final processManager = _FakeProcessManager();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'ios',
          deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
          appId: 'dev.cockpit.example',
          action: CockpitSystemControlAction.postNotification,
          parameters: <String, Object?>{
            'title': 'Download complete',
            'body': 'Model is ready',
          },
        ),
      );

      expect(result.success, isTrue);
      expect(result.command, <String>[
        'sh',
        '-c',
        r'printf "%s" "$3" | xcrun simctl push "$1" "$2" -',
        'flutter_cockpit_ios_push',
        '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        'dev.cockpit.example',
        '{"aps":{"alert":{"title":"Download complete","body":"Model is ready"}}}',
      ]);
    },
  );

  test(
    'ios simulator setStatusBar overrides deterministic status data',
    () async {
      final processManager = _FakeProcessManager();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'ios',
          deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
          action: CockpitSystemControlAction.setStatusBar,
          parameters: <String, Object?>{
            'time': '09:41',
            'dataNetwork': 'wifi',
            'wifiMode': 'active',
            'wifiBars': 3,
            'batteryState': 'charged',
            'batteryLevel': 100,
          },
        ),
      );

      expect(result.success, isTrue);
      expect(result.command, <String>[
        'xcrun',
        'simctl',
        'status_bar',
        '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        'override',
        '--time',
        '09:41',
        '--dataNetwork',
        'wifi',
        '--wifiMode',
        'active',
        '--wifiBars',
        '3',
        '--batteryState',
        'charged',
        '--batteryLevel',
        '100',
      ]);
    },
  );

  test('ios simulator clearStatusBar clears status overrides', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        action: CockpitSystemControlAction.clearStatusBar,
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'xcrun',
      'simctl',
      'status_bar',
      '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
      'clear',
    ]);
  });

  test('ios simulator readProcessList uses simctl spawn /bin/ps', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        action: CockpitSystemControlAction.readProcessList,
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'xcrun',
      'simctl',
      'spawn',
      '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
      '/bin/ps',
      '-A',
    ]);
  });

  test(
    'ios simulator runShell uses a login-free shell for PATH commands',
    () async {
      final processManager = _FakeProcessManager();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'ios',
          deviceId: '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
          action: CockpitSystemControlAction.runShell,
          parameters: <String, Object?>{
            'command': <String>['echo', 'hello world'],
          },
        ),
      );

      expect(result.success, isTrue);
      expect(result.command, <String>[
        'xcrun',
        'simctl',
        'spawn',
        '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        '/bin/sh',
        '-lc',
        "'echo' 'hello world'",
      ]);
    },
  );

  test('macos setClipboard writes through pbcopy without app target', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'macos',
        action: CockpitSystemControlAction.setClipboard,
        parameters: <String, Object?>{'text': 'hello clipboard'},
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[
      'sh',
      '-c',
      r'printf "%s" "$1" | pbcopy',
      'flutter_cockpit_macos_clipboard',
      'hello clipboard',
    ]);
  });

  test('macos dismissSystemDialog uses targeted Accessibility action', () async {
    final processManager = _FakeProcessManager();
    int? capturedProcessId;
    String? capturedDecision;
    final service = CockpitSystemControlActionService(
      processManager: processManager,
      macosApplicationProcessIdResolver:
          ({required appId, required timeout}) async {
            expect(appId, 'dev.cockpit.example');
            return 4242;
          },
      macosSystemDialogHandler:
          ({required processId, required decision, required timeout}) async {
            capturedProcessId = processId;
            capturedDecision = decision;
            expect(timeout, greaterThan(Duration.zero));
            return 'dismissSystemDialog decision=$decision handled=false reason=noDialog';
          },
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'macos',
        appId: 'dev.cockpit.example',
        action: CockpitSystemControlAction.dismissSystemDialog,
        parameters: <String, Object?>{'decision': 'dismiss'},
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, isEmpty);
    expect(result.stdout, contains('handled=false reason=noDialog'));
    expect(result.changed, isFalse);
    expect(result.recommendedNextStep, 'readPostActionState');
    expect(result.strategy, 'AXUIElement dialog action');
    expect(result.requires, <String>['Accessibility permission']);
    expect(capturedProcessId, 4242);
    expect(capturedDecision, 'dismiss');
    expect(processManager.starts, isEmpty);
  });

  test(
    'macos dismissSystemDialog defaults to accepting a real dialog',
    () async {
      String? capturedDecision;
      final service = CockpitSystemControlActionService(
        processManager: _FakeProcessManager(),
        macosSystemDialogHandler:
            ({required processId, required decision, required timeout}) async {
              capturedDecision = decision;
              return 'dismissSystemDialog decision=$decision handled=true';
            },
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'macos',
          processId: 4242,
          action: CockpitSystemControlAction.dismissSystemDialog,
        ),
      );

      expect(result.success, isTrue);
      expect(result.changed, isTrue);
      expect(capturedDecision, 'accept');
    },
  );

  test('macos readUiTree uses bounded AXUIElement tree read', () async {
    final processManager = _FakeProcessManager();
    int? resolvedProcessId;
    int? resolvedMaxDepth;
    int? resolvedMaxNodes;
    final service = CockpitSystemControlActionService(
      processManager: processManager,
      macosApplicationProcessIdResolver:
          ({required appId, required timeout}) async {
            expect(appId, 'dev.cockpit.example');
            expect(timeout, greaterThan(Duration.zero));
            return 4242;
          },
      macosAccessibilityTreeReader:
          ({
            required processId,
            required maxDepth,
            required maxNodes,
            required timeout,
          }) async {
            resolvedProcessId = processId;
            resolvedMaxDepth = maxDepth;
            resolvedMaxNodes = maxNodes;
            expect(timeout, greaterThan(Duration.zero));
            return _macosUiTree;
          },
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'macos',
        appId: 'dev.cockpit.example',
        action: CockpitSystemControlAction.readUiTree,
        parameters: <String, Object?>{'maxDepth': 2, 'maxNodes': 20},
      ),
    );

    expect(result.success, isTrue);
    expect(result.stdout, _macosUiTree);
    expect(result.command, isEmpty);
    expect(result.strategy, 'AXUIElement tree reader');
    expect(result.requires, <String>['Accessibility permission']);
    expect(resolvedProcessId, 4242);
    expect(resolvedMaxDepth, 2);
    expect(resolvedMaxNodes, 20);
    expect(processManager.starts, isEmpty);
  });

  test('macos readUiTree defaults cover full application trees', () async {
    int? resolvedMaxDepth;
    int? resolvedMaxNodes;
    final service = CockpitSystemControlActionService(
      processManager: _FakeProcessManager(),
      macosApplicationProcessIdResolver:
          ({required appId, required timeout}) async => 4242,
      macosAccessibilityTreeReader:
          ({
            required processId,
            required maxDepth,
            required maxNodes,
            required timeout,
          }) async {
            resolvedMaxDepth = maxDepth;
            resolvedMaxNodes = maxNodes;
            return _macosUiTree;
          },
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'macos',
        appId: 'dev.cockpit.example',
        action: CockpitSystemControlAction.readUiTree,
      ),
    );

    expect(result.success, isTrue);
    expect(resolvedMaxDepth, 16);
    expect(resolvedMaxNodes, 2000);
  });

  test('linux readUiTree uses the bounded AT-SPI reader', () async {
    String? capturedAppId;
    int? capturedProcessId;
    int? capturedDepth;
    int? capturedNodes;
    final service = CockpitSystemControlActionService(
      processManager: _FakeProcessManager(),
      systemControlService: CockpitSystemControlService(
        linuxHost: true,
        linuxAtSpiProbe: ({required timeout}) async =>
            const CockpitLinuxAtSpiProbeResult.available(),
      ),
      linuxAtSpiTreeReader:
          ({
            appId,
            processId,
            required maxDepth,
            required maxNodes,
            required timeout,
          }) async {
            capturedAppId = appId;
            capturedProcessId = processId;
            capturedDepth = maxDepth;
            capturedNodes = maxNodes;
            expect(timeout, greaterThan(Duration.zero));
            return _linuxUiTree;
          },
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'linux',
        appId: 'cockpit_demo',
        processId: 4242,
        metadata: <String, Object?>{'linuxAtSpiAvailable': true},
        action: CockpitSystemControlAction.readUiTree,
        parameters: <String, Object?>{'maxDepth': 3, 'maxNodes': 40},
      ),
    );

    expect(result.success, isTrue);
    expect(result.stdout, _linuxUiTree);
    expect(result.command, isEmpty);
    expect(result.strategy, 'AT-SPI tree walker');
    expect(capturedAppId, 'cockpit_demo');
    expect(capturedProcessId, 4242);
    expect(capturedDepth, 3);
    expect(capturedNodes, 40);
  });

  test('macos stale accessibility permission is blocked explicitly', () async {
    final service = CockpitSystemControlActionService(
      processManager: _FakeProcessManager(),
      macosAccessibilityTreeReader:
          ({
            required processId,
            required maxDepth,
            required maxNodes,
            required timeout,
          }) async => throw const CockpitMacosAccessibilityException(
            code: 'macosAccessibilityPermissionStale',
            message: 'Accessibility permission must be granted again.',
          ),
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'macos',
        processId: 4242,
        action: CockpitSystemControlAction.readUiTree,
      ),
    );

    expect(result.success, isFalse);
    expect(result.availability, CockpitSystemControlAvailability.blocked);
    expect(result.errorCode, 'macosAccessibilityPermissionStale');
    expect(result.recommendedNextStep, 'grantAccessibilityPermission');
  });

  test('macos readProcessList uses ps', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'macos',
        action: CockpitSystemControlAction.readProcessList,
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>['ps', '-axo', 'pid=,ppid=,comm=']);
  });

  test('macos readWindows uses a bounded System Events window list', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'macos',
        action: CockpitSystemControlAction.readWindows,
      ),
    );

    expect(result.success, isTrue);
    expect(result.command[0], 'osascript');
    expect(
      result.command,
      containsAllInOrder(<String>['-l', 'JavaScript', '-e']),
    );
  });

  for (final testCase
      in <
        ({
          String name,
          CockpitSystemControlAction action,
          Map<String, Object?> parameters,
          List<String> arguments,
        })
      >[
        (
          name: 'activateWindow',
          action: CockpitSystemControlAction.activateWindow,
          parameters: const <String, Object?>{},
          arguments: const <String>['activateWindow', 'cockpit_demo', '4101'],
        ),
        (
          name: 'tap',
          action: CockpitSystemControlAction.tap,
          parameters: const <String, Object?>{'x': 42, 'y': 88},
          arguments: const <String>['tap', '', '', '42', '88'],
        ),
        (
          name: 'typeText',
          action: CockpitSystemControlAction.typeText,
          parameters: const <String, Object?>{'text': 'hello'},
          arguments: const <String>[
            'typeText',
            'cockpit_demo',
            '4101',
            'hello',
          ],
        ),
        (
          name: 'pressKey',
          action: CockpitSystemControlAction.pressKey,
          parameters: const <String, Object?>{'key': 'enter', 'repeat': 2},
          arguments: const <String>[
            'pressKey',
            'cockpit_demo',
            '4101',
            'enter',
            '2',
          ],
        ),
      ]) {
    test('windows ${testCase.name} executes through native input', () async {
      final processManager = _FakeProcessManager();
      late List<String> arguments;
      late Duration capturedTimeout;
      final service = CockpitSystemControlActionService(
        processManager: processManager,
        windowsNativeInputExecutor:
            (values, {required Duration timeout}) async {
              arguments = List<String>.from(values);
              capturedTimeout = timeout;
            },
      );

      final result = await service.run(
        CockpitSystemControlActionRequest(
          platform: 'windows',
          appId: testCase.action == CockpitSystemControlAction.tap
              ? null
              : 'cockpit_demo',
          processId: testCase.action == CockpitSystemControlAction.tap
              ? null
              : 4101,
          action: testCase.action,
          parameters: testCase.parameters,
          timeout: const Duration(seconds: 7),
        ),
      );

      expect(result.success, isTrue);
      expect(result.command.first, cockpitWindowsNativeInputCommandExecutable);
      expect(arguments, testCase.arguments);
      expect(capturedTimeout, const Duration(seconds: 7));
      expect(processManager.starts, isEmpty);
    });
  }

  test('windows native input timeout returns structured failure', () async {
    final service = CockpitSystemControlActionService(
      processManager: _FakeProcessManager(),
      windowsNativeInputExecutor: (_, {required timeout}) async {
        throw TimeoutException('input timeout');
      },
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'windows',
        appId: 'cockpit_demo',
        action: CockpitSystemControlAction.activateWindow,
        timeout: Duration(milliseconds: 250),
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'systemActionTimedOut');
    expect(result.errorMessage, contains('250ms'));
  });

  test('windows readFocusState executes through native inspection', () async {
    final processManager = _FakeProcessManager();
    late Duration capturedTimeout;
    final service = CockpitSystemControlActionService(
      processManager: processManager,
      windowsFocusStateReader: ({required timeout}) async {
        capturedTimeout = timeout;
        return '{"processId":4101,"processName":"cockpit_demo","windowTitle":"Cockpit Demo"}';
      },
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'windows',
        action: CockpitSystemControlAction.readFocusState,
        timeout: Duration(seconds: 7),
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, <String>[cockpitWindowsFocusStateCommandExecutable]);
    expect(result.stdout, contains('cockpit_demo'));
    expect(result.recommendedNextStep, 'readPostActionState');
    expect(capturedTimeout, const Duration(seconds: 7));
    expect(processManager.starts, isEmpty);
  });

  test('windows focus inspection timeout returns structured failure', () async {
    final service = CockpitSystemControlActionService(
      processManager: _FakeProcessManager(),
      windowsFocusStateReader: ({required timeout}) async {
        throw TimeoutException('focus timeout');
      },
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'windows',
        action: CockpitSystemControlAction.readFocusState,
        timeout: Duration(milliseconds: 250),
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'systemActionTimedOut');
    expect(result.errorMessage, contains('250ms'));
  });

  test('windows focus inspection preserves native failure codes', () async {
    final service = CockpitSystemControlActionService(
      processManager: _FakeProcessManager(),
      windowsFocusStateReader: ({required timeout}) async {
        throw const CockpitWindowsWindowException(
          'windowsFocusUnavailable',
          'The foreground window is unavailable.',
        );
      },
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'windows',
        action: CockpitSystemControlAction.readFocusState,
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'windowsFocusUnavailable');
    expect(result.errorMessage, 'The foreground window is unavailable.');
  });

  test('windows readUiTree uses bounded UI Automation tree dump', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'windows',
        processId: 4242,
        action: CockpitSystemControlAction.readUiTree,
        parameters: <String, Object?>{'maxDepth': 3, 'maxNodes': 30},
      ),
    );

    expect(result.success, isTrue);
    expect(result.command[0], 'powershell');
    expect(result.command, contains('-NoProfile'));
    expect(result.command, contains('-NonInteractive'));
    final script = _decodeWindowsPowershellScript(result.command);
    expect(script, contains("} 'processId' '4242' '3' '30'"));
  });

  test('windows readWindows uses visible process windows', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'windows',
        action: CockpitSystemControlAction.readWindows,
      ),
    );

    expect(result.success, isTrue);
    expect(result.command[0], 'powershell');
    expect(result.command, contains('-NoProfile'));
    expect(result.command, contains('-NonInteractive'));
    expect(
      _decodeWindowsPowershellScript(result.command),
      contains('MainWindowTitle'),
    );
  });

  test('linux pressKey targets a window with xdotool key', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'linux',
        appId: 'dev.cockpit.example',
        action: CockpitSystemControlAction.pressKey,
        parameters: <String, Object?>{'key': 'Escape'},
      ),
    );

    expect(result.success, isTrue);
    expect(result.command, hasLength(12));
    expect(result.command[0], 'sh');
    expect(result.command[1], '-c');
    expect(
      result.command[2],
      contains(r'xdotool windowactivate --sync "$window_id"'),
    );
    expect(
      result.command[2],
      contains(r'xdotool windowfocus --sync "$window_id"'),
    );
    expect(result.command[2], contains(r'exec xdotool "$@"'));
    expect(result.command.sublist(3), <String>[
      'flutter_cockpit_linux_input',
      'appId',
      'dev.cockpit.example',
      'key',
      '--repeat',
      '1',
      '--delay',
      '0',
      'Escape',
    ]);
  });

  test('linux readWindows uses wmctrl or xdotool fallback', () async {
    final processManager = _FakeProcessManager();
    final service = CockpitSystemControlActionService(
      processManager: processManager,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'linux',
        action: CockpitSystemControlAction.readWindows,
      ),
    );

    expect(result.success, isTrue);
    expect(result.command[0], 'sh');
    expect(result.command[1], '-c');
    expect(result.command[2], contains('wmctrl -lp'));
    expect(result.command[2], contains('xdotool search --onlyvisible'));
  });

  test('timed out command returns structured action failure', () async {
    final service = _actionServiceWithReachableAndroid(
      processManager: _HangingProcessManager(),
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.tap,
        parameters: <String, Object?>{'x': 42, 'y': 88},
        timeout: Duration(milliseconds: 1),
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'systemActionTimedOut');
    expect(result.recommendedNextStep, 'inspectShellFailure');
    expect(result.command, <String>[
      'adb',
      '-s',
      'emulator-5554',
      'shell',
      'input',
      'tap',
      '42',
      '88',
    ]);
  });

  test('process startup failure returns structured action failure', () async {
    final service = _actionServiceWithReachableAndroid(
      processManager: _ThrowingProcessManager(),
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.pressBack,
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'systemActionProcessFailed');
    expect(result.recommendedNextStep, 'inspectShellFailure');
    expect(result.errorMessage, contains('Unable to start process'));
    expect(result.command, <String>[
      'adb',
      '-s',
      'emulator-5554',
      'shell',
      'input',
      'keyevent',
      'KEYCODE_BACK',
    ]);
  });

  test(
    'captureScreenshot copies adapter artifact to requested output path',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'cockpit_system_capture_test_',
      );
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });
      final sourceFile = File('${tempDir.path}/source.png');
      await sourceFile.writeAsBytes(<int>[137, 80, 78, 71]);
      final outputFile = File('${tempDir.path}/copied.png');
      final processManager = _FakeProcessManager();
      final captureAdapter = _FakeCaptureAdapter(sourceFile);
      final service = _actionServiceWithReachableAndroid(
        processManager: processManager,
        captureAdapterFactory: (_) => captureAdapter,
      );

      final result = await service.run(
        CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          action: CockpitSystemControlAction.captureScreenshot,
          parameters: <String, Object?>{
            'name': 'acceptance',
            'outputPath': outputFile.path,
          },
          timeout: const Duration(seconds: 37),
        ),
      );

      expect(result.success, isTrue);
      expect(result.sourceFilePath, outputFile.path);
      expect(result.artifact?['relativePath'], 'screenshots/acceptance.png');
      expect(await outputFile.readAsBytes(), <int>[137, 80, 78, 71]);
      expect(captureAdapter.command?.timeoutMs, 37000);
      expect(processManager.starts, isEmpty);
    },
  );

  test(
    'captureScreenshot deletes owned systemTemp capture dir after copy and keeps user dirs',
    () async {
      final ownedSource = await cockpitCreateCaptureTempFile('capture.png');
      await ownedSource.writeAsBytes(<int>[137, 80, 78, 71]);
      addTearDown(() => cockpitDeleteOwnedCaptureTempDir(ownedSource));

      final sandbox = await Directory.systemTemp.createTemp(
        'cockpit_system_capture_sandbox_',
      );
      addTearDown(() async {
        if (sandbox.existsSync()) {
          await sandbox.delete(recursive: true);
        }
      });
      final copiedOutput = File('${sandbox.path}/copied.png');
      final service = _actionServiceWithReachableAndroid(
        captureAdapterFactory: (_) => _FakeCaptureAdapter(ownedSource),
      );

      final ownedResult = await service.run(
        CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          action: CockpitSystemControlAction.captureScreenshot,
          parameters: <String, Object?>{'outputPath': copiedOutput.path},
        ),
      );

      expect(ownedResult.success, isTrue);
      expect(await copiedOutput.readAsBytes(), <int>[137, 80, 78, 71]);
      expect(ownedSource.parent.existsSync(), isFalse);

      // A user-owned directory with the same prefix outside systemTemp must stay intact.
      final userDir = await Directory(
        '${sandbox.path}/${cockpitCaptureTempDirPrefix}user',
      ).create();
      final userSource = File('${userDir.path}/user.png')
        ..writeAsBytesSync(<int>[1, 2, 3]);
      final userCopy = File('${sandbox.path}/user-copied.png');
      final userService = _actionServiceWithReachableAndroid(
        captureAdapterFactory: (_) => _FakeCaptureAdapter(userSource),
      );

      final userResult = await userService.run(
        CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          action: CockpitSystemControlAction.captureScreenshot,
          parameters: <String, Object?>{'outputPath': userCopy.path},
        ),
      );

      expect(userResult.success, isTrue);
      expect(await userCopy.readAsBytes(), <int>[1, 2, 3]);
      expect(userDir.existsSync(), isTrue);
      expect(userSource.existsSync(), isTrue);

      // Destination inside the owned capture temp dir must not be deleted.
      final insideSource = await cockpitCreateCaptureTempFile('src.png');
      await insideSource.writeAsBytes(<int>[4, 5, 6]);
      addTearDown(() => cockpitDeleteOwnedCaptureTempDir(insideSource));
      final insideOutput = File('${insideSource.parent.path}/dest.png');
      final insideService = _actionServiceWithReachableAndroid(
        captureAdapterFactory: (_) => _FakeCaptureAdapter(insideSource),
      );

      final insideResult = await insideService.run(
        CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          action: CockpitSystemControlAction.captureScreenshot,
          parameters: <String, Object?>{'outputPath': insideOutput.path},
        ),
      );

      expect(insideResult.success, isTrue);
      expect(insideOutput.existsSync(), isTrue);
      expect(await insideOutput.readAsBytes(), <int>[4, 5, 6]);
    },
  );

  test(
    'captureScreenshot rejects non-string name before adapter capture',
    () async {
      final captureAdapter = _CountingCaptureAdapter();
      final service = _actionServiceWithReachableAndroid(
        captureAdapterFactory: (_) => captureAdapter,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          action: CockpitSystemControlAction.captureScreenshot,
          parameters: <String, Object?>{'name': 123},
        ),
      );

      expect(result.success, isFalse);
      expect(result.errorCode, 'invalidSystemActionParameter');
      expect(result.recommendedNextStep, 'fixActionPayload');
      expect(captureAdapter.captureCalls, 0);
    },
  );

  test(
    'captureScreenshot rejects non-string outputPath before adapter capture',
    () async {
      final captureAdapter = _CountingCaptureAdapter();
      final service = _actionServiceWithReachableAndroid(
        captureAdapterFactory: (_) => captureAdapter,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          action: CockpitSystemControlAction.captureScreenshot,
          parameters: <String, Object?>{
            'outputPath': <String>['out.png'],
          },
        ),
      );

      expect(result.success, isFalse);
      expect(result.errorCode, 'invalidSystemActionParameter');
      expect(result.recommendedNextStep, 'fixActionPayload');
      expect(captureAdapter.captureCalls, 0);
    },
  );

  test('captureScreenshot adapter failure returns structured result', () async {
    final service = _actionServiceWithReachableAndroid(
      captureAdapterFactory: (_) => const _FailingCaptureAdapter(),
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.captureScreenshot,
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'systemCaptureFailed');
    expect(result.recommendedNextStep, 'inspectCaptureFailure');
    expect(result.errorMessage, contains('capture permission denied'));
    expect(result.errorDetails, isEmpty);
  });

  test('captureScreenshot preserves adapter failure diagnostics', () async {
    final service = _actionServiceWithReachableAndroid(
      captureAdapterFactory: (_) => const _DetailedFailingCaptureAdapter(),
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.captureScreenshot,
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorDetails['driverError'], <String, Object?>{
      'code': 'captureFailed',
      'message': 'capture permission denied',
      'details': <String, Object?>{
        'permission': 'screenRecording',
        'stderr': 'could not create image from display',
      },
    });
    expect(result.toJson()['errorDetails'], result.errorDetails);
  });

  test('macos screen recording denial is reported as blocked', () async {
    final service = CockpitSystemControlActionService(
      processManager: _FakeProcessManager(),
      captureAdapterFactory: (_) => const _DetailedFailingCaptureAdapter(),
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'macos',
        appId: 'dev.cockpit.console',
        action: CockpitSystemControlAction.captureScreenshot,
      ),
    );

    expect(result.success, isFalse);
    expect(result.availability, CockpitSystemControlAvailability.blocked);
    expect(result.errorCode, 'systemScreenRecordingPermissionDenied');
    expect(result.recommendedNextStep, 'grantScreenRecordingPermission');
  });

  test(
    'captureScreenshot fails when an adapter reports success without a source file',
    () async {
      final service = _actionServiceWithReachableAndroid(
        captureAdapterFactory: (_) => const _MissingArtifactCaptureAdapter(),
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          action: CockpitSystemControlAction.captureScreenshot,
        ),
      );

      expect(result.success, isFalse);
      expect(result.errorCode, 'systemCaptureMissingArtifact');
      expect(result.recommendedNextStep, 'inspectCaptureFailure');
    },
  );

  test(
    'startRecording starts adapter session without spawning process',
    () async {
      final processManager = _FakeProcessManager();
      final recordingAdapter = _FakeRecordingAdapter();
      final service = _actionServiceWithReachableAndroid(
        processManager: processManager,
        recordingAdapterFactory: (_) => recordingAdapter,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          action: CockpitSystemControlAction.startRecording,
          parameters: <String, Object?>{'name': 'flow', 'purpose': 'repro'},
        ),
      );

      expect(result.success, isTrue);
      expect(result.recommendedNextStep, 'runFlowThenStopRecording');
      expect(result.recordingSession?['state'], 'recording');
      expect(recordingAdapter.startedRequest?.name, 'flow');
      expect(
        recordingAdapter.startedRequest?.purpose,
        CockpitRecordingPurpose.repro,
      );
      expect(processManager.starts, isEmpty);
    },
  );

  test('startRecording rejects non-string name before adapter start', () async {
    final recordingAdapter = _FakeRecordingAdapter();
    final service = _actionServiceWithReachableAndroid(
      recordingAdapterFactory: (_) => recordingAdapter,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.startRecording,
        parameters: <String, Object?>{'name': 123},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(recordingAdapter.startedRequest, isNull);
  });

  test('startRecording rejects unsupported recording mode', () async {
    final recordingAdapter = _FakeRecordingAdapter();
    final service = _actionServiceWithReachableAndroid(
      recordingAdapterFactory: (_) => recordingAdapter,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.startRecording,
        parameters: <String, Object?>{'mode': 'cinematic'},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(recordingAdapter.startedRequest, isNull);
  });

  test('startRecording rejects purpose aliases outside metadata', () async {
    final recordingAdapter = _FakeRecordingAdapter();
    final service = _actionServiceWithReachableAndroid(
      recordingAdapterFactory: (_) => recordingAdapter,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.startRecording,
        parameters: <String, Object?>{'purpose': 'debug'},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(recordingAdapter.startedRequest, isNull);
  });

  test('startRecording rejects layer aliases outside metadata', () async {
    final recordingAdapter = _FakeRecordingAdapter();
    final service = _actionServiceWithReachableAndroid(
      recordingAdapterFactory: (_) => recordingAdapter,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.startRecording,
        parameters: <String, Object?>{'layer': 'appWindow'},
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'invalidSystemActionParameter');
    expect(result.recommendedNextStep, 'fixActionPayload');
    expect(recordingAdapter.startedRequest, isNull);
  });

  test('stopRecording returns completed adapter artifact', () async {
    final processManager = _FakeProcessManager();
    final recordingAdapter = _FakeRecordingAdapter();
    final service = _actionServiceWithReachableAndroid(
      processManager: processManager,
      recordingAdapterFactory: (_) => recordingAdapter,
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.stopRecording,
      ),
    );

    expect(result.success, isTrue);
    expect(result.sourceFilePath, '/tmp/system-recording.mp4');
    expect(result.artifact?['relativePath'], 'recordings/system-recording.mp4');
    expect(result.recordingResult?['state'], 'completed');
    expect(processManager.starts, isEmpty);
  });

  test(
    'stopRecording rejects non-string outputPath before adapter stop',
    () async {
      final recordingAdapter = _FakeRecordingAdapter();
      final service = _actionServiceWithReachableAndroid(
        recordingAdapterFactory: (_) => recordingAdapter,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          action: CockpitSystemControlAction.stopRecording,
          parameters: <String, Object?>{'outputPath': 42},
        ),
      );

      expect(result.success, isFalse);
      expect(result.errorCode, 'invalidSystemActionParameter');
      expect(result.recommendedNextStep, 'fixActionPayload');
      expect(recordingAdapter.stopCalls, 0);
    },
  );

  test(
    'stopRecording copies completed video to requested output path',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'cockpit_system_recording_output_test_',
      );
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });
      final sourceFile = File('${tempDir.path}/source.mp4');
      await sourceFile.writeAsBytes(<int>[0, 0, 0, 24, 102, 116, 121, 112]);
      final outputFile = File('${tempDir.path}/copied.mp4');
      final service = _actionServiceWithReachableAndroid(
        recordingAdapterFactory: (_) =>
            _FakeRecordingAdapter(sourceFilePath: sourceFile.path),
      );

      final result = await service.run(
        CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          action: CockpitSystemControlAction.stopRecording,
          parameters: <String, Object?>{'outputPath': outputFile.path},
        ),
      );

      expect(result.success, isTrue);
      expect(result.sourceFilePath, outputFile.path);
      expect(result.recordingResult?['sourceFilePath'], outputFile.path);
      expect(await outputFile.readAsBytes(), <int>[
        0,
        0,
        0,
        24,
        102,
        116,
        121,
        112,
      ]);
    },
  );

  test(
    'stopRecording deletes owned systemTemp recording dir after copy',
    () async {
      final ownedSource = await cockpitCreateRecordingTempFile('flow.mp4');
      await ownedSource.writeAsBytes(<int>[0, 0, 0, 24, 102, 116, 121, 112]);
      addTearDown(() => cockpitDeleteOwnedRecordingTempDir(ownedSource));
      final sandbox = await Directory.systemTemp.createTemp(
        'cockpit_system_recording_cleanup_',
      );
      addTearDown(() async {
        if (sandbox.existsSync()) {
          await sandbox.delete(recursive: true);
        }
      });
      final outputFile = File('${sandbox.path}/flow.mp4');
      final service = _actionServiceWithReachableAndroid(
        recordingAdapterFactory: (_) =>
            _FakeRecordingAdapter(sourceFilePath: ownedSource.path),
      );

      final result = await service.run(
        CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          action: CockpitSystemControlAction.stopRecording,
          parameters: <String, Object?>{'outputPath': outputFile.path},
        ),
      );

      expect(result.success, isTrue);
      expect(outputFile.existsSync(), isTrue);
      expect(ownedSource.parent.existsSync(), isFalse);
    },
  );

  test(
    'stopRecording accepts an output path that already is the source path',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'cockpit_system_recording_same_output_test_',
      );
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });
      final sourceFile = File('${tempDir.path}/source.mp4');
      await sourceFile.writeAsBytes(<int>[0, 0, 0, 24, 102, 116, 116, 121]);
      final service = _actionServiceWithReachableAndroid(
        recordingAdapterFactory: (_) =>
            _FakeRecordingAdapter(sourceFilePath: sourceFile.path),
      );

      final result = await service.run(
        CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          action: CockpitSystemControlAction.stopRecording,
          parameters: <String, Object?>{'outputPath': sourceFile.path},
        ),
      );

      expect(result.success, isTrue);
      expect(result.sourceFilePath, sourceFile.path);
      expect(await sourceFile.readAsBytes(), <int>[
        0,
        0,
        0,
        24,
        102,
        116,
        116,
        121,
      ]);
    },
  );

  test(
    'stopRecording fails when an adapter reports completion without a source file',
    () async {
      final service = _actionServiceWithReachableAndroid(
        recordingAdapterFactory: (_) =>
            _FakeRecordingAdapter(sourceFilePath: null),
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          action: CockpitSystemControlAction.stopRecording,
        ),
      );

      expect(result.success, isFalse);
      expect(result.errorCode, 'systemRecordingMissingArtifact');
      expect(result.recommendedNextStep, 'inspectRecordingFailure');
      expect(result.recordingResult?['state'], 'completed');
    },
  );

  test('stopRecording adapter failure returns structured result', () async {
    final service = _actionServiceWithReachableAndroid(
      recordingAdapterFactory: (_) => const _FailingRecordingAdapter(),
    );

    final result = await service.run(
      const CockpitSystemControlActionRequest(
        platform: 'android',
        deviceId: 'emulator-5554',
        action: CockpitSystemControlAction.stopRecording,
      ),
    );

    expect(result.success, isFalse);
    expect(result.errorCode, 'systemRecordingFailed');
    expect(result.recommendedNextStep, 'inspectRecordingFailure');
    expect(result.errorMessage, contains('No active recording session'));
  });

  test(
    'android resolveBlockers never invokes dumpsys input_method even when dismissKeyboard is true',
    () async {
      final processManager = _RecordingAndroidProcessManager(
        'mCurrentFocus=Window{1 u0 dev.cockpit.example/.MainActivity}',
      );
      final service = CockpitSystemControlActionService(
        processManager: processManager,
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          appId: 'dev.cockpit.example',
          action: CockpitSystemControlAction.resolveBlockers,
          parameters: <String, Object?>{'dismissKeyboard': true},
        ),
      );

      expect(result.success, isTrue);
      expect(
        processManager.runs.any((args) => args.contains('input_method')),
        isFalse,
      );
      expect(
        processManager.starts.single.arguments,
        containsAllInOrder(<String>['input', 'keyevent', 'KEYCODE_BACK']),
      );
    },
  );

  test(
    'physical iOS recording returns structured unsupported error without invoking simctl',
    () async {
      final processManager = _FakeProcessManager();
      final service = CockpitSystemControlActionService(
        processManager: processManager,
      );

      for (final action in const <CockpitSystemControlAction>[
        CockpitSystemControlAction.startRecording,
        CockpitSystemControlAction.stopRecording,
      ]) {
        final result = await service.run(
          CockpitSystemControlActionRequest(
            platform: 'ios',
            deviceId: '00008130-001234567890001E',
            action: action,
          ),
        );
        expect(result.success, isFalse);
        expect(
          result.availability,
          CockpitSystemControlAvailability.unsupported,
        );
        expect(result.errorCode, 'iosPhysicalRecordingUnsupported');
        expect(
          result.recommendedNextStep,
          'useIosSimulatorOrCaptureScreenshot',
        );
      }
      expect(processManager.starts, isEmpty);
    },
  );

  test(
    'web captureScreenshot uses CDP Page.captureScreenshot without appId or OS capture adapter',
    () async {
      final image = img.Image(width: 24, height: 24, numChannels: 4);
      img.fill(image, color: img.ColorRgba8(40, 120, 200, 255));
      for (var x = 0; x < 12; x += 1) {
        image.setPixelRgba(x, 12, 240, 80, 40, 255);
      }
      final pngBase64 = base64Encode(img.encodePng(image));
      final tempDir = await Directory.systemTemp.createTemp(
        'cockpit-web-shot-',
      );
      addTearDown(() => tempDir.delete(recursive: true));
      final outputPath = '${tempDir.path}/web.png';
      var hostAdapterCalled = false;
      final control = CockpitSystemControlService(
        webCdpProbe: ({required cdpUrl, required timeout}) async =>
            const CockpitWebCdpProbeResult(
              available: true,
              webSocketUrl: 'ws://127.0.0.1:9222/devtools/page/1',
            ),
      );
      final service = CockpitSystemControlActionService(
        systemControlService: control,
        captureAdapterFactory: (_) {
          hostAdapterCalled = true;
          return null;
        },
        webCdpActionRunner:
            ({
              required webSocketUrl,
              required action,
              required parameters,
              required timeout,
            }) async {
              expect(action, CockpitSystemControlAction.captureScreenshot);
              return CockpitWebCdpActionResult(stdout: pngBase64);
            },
      );

      final result = await service.run(
        CockpitSystemControlActionRequest(
          platform: 'web',
          deviceId: 'chrome',
          metadata: const <String, Object?>{'cdpUrl': 'http://127.0.0.1:9222'},
          action: CockpitSystemControlAction.captureScreenshot,
          parameters: <String, Object?>{'outputPath': outputPath},
        ),
      );

      expect(result.success, isTrue);
      expect(hostAdapterCalled, isFalse);
      expect(result.strategy, 'browser.cdp.captureScreenshot');
      expect(result.sourceFilePath, outputPath);
      expect(File(outputPath).existsSync(), isTrue);
    },
  );

  test(
    'web setAppearance, setLocation, and grantPermission route through CDP',
    () async {
      final calls =
          <
            ({CockpitSystemControlAction action, Map<String, Object?> params})
          >[];
      final control = CockpitSystemControlService(
        webCdpProbe: ({required cdpUrl, required timeout}) async =>
            const CockpitWebCdpProbeResult(
              available: true,
              webSocketUrl: 'ws://127.0.0.1:9222/devtools/page/1',
            ),
      );
      final service = CockpitSystemControlActionService(
        systemControlService: control,
        webCdpActionRunner:
            ({
              required webSocketUrl,
              required action,
              required parameters,
              required timeout,
            }) async {
              calls.add((action: action, params: parameters));
              return const CockpitWebCdpActionResult(changed: true);
            },
      );

      final appearance = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'web',
          deviceId: 'chrome',
          metadata: <String, Object?>{'cdpUrl': 'http://127.0.0.1:9222'},
          action: CockpitSystemControlAction.setAppearance,
          parameters: <String, Object?>{'appearance': 'dark'},
        ),
      );
      final location = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'web',
          deviceId: 'chrome',
          metadata: <String, Object?>{'cdpUrl': 'http://127.0.0.1:9222'},
          action: CockpitSystemControlAction.setLocation,
          parameters: <String, Object?>{
            'latitude': 37.7749,
            'longitude': -122.4194,
          },
        ),
      );
      final permission = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'web',
          deviceId: 'chrome',
          metadata: <String, Object?>{'cdpUrl': 'http://127.0.0.1:9222'},
          action: CockpitSystemControlAction.grantPermission,
          parameters: <String, Object?>{
            'permission': 'geolocation',
            'origin': 'https://example.test',
          },
        ),
      );

      expect(appearance.success, isTrue);
      expect(appearance.strategy, 'browser.cdp.setEmulatedMedia');
      expect(location.success, isTrue);
      expect(location.strategy, 'browser.cdp.setGeolocationOverride');
      expect(permission.success, isTrue);
      expect(permission.strategy, 'browser.cdp.grantPermissions');
      expect(calls.map((call) => call.action), <CockpitSystemControlAction>[
        CockpitSystemControlAction.setAppearance,
        CockpitSystemControlAction.setLocation,
        CockpitSystemControlAction.grantPermission,
      ]);
      expect(calls[2].params['origin'], 'https://example.test');
    },
  );

  test(
    'android non-ASCII typeText routes end-to-end through driver setText',
    () async {
      final processManager = _AndroidDriverProcessManager();
      final service = _actionServiceWithReachableAndroid(
        processManager: processManager,
      );
      const unicodeText = '你好 Cockpit 🚀';
      final expectedBase64 = base64Encode(utf8.encode(unicodeText));

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          action: CockpitSystemControlAction.typeText,
          parameters: <String, Object?>{'text': unicodeText},
        ),
      );

      expect(result.success, isTrue);
      expect(result.strategy, 'cockpit.androidx.uiautomator.set-text');
      expect(result.recommendedNextStep, 'readPostActionState');
      expect(result.command, isNot(contains(unicodeText)));
      expect(result.command, isNot(contains(expectedBase64)));
      final instrumentStart = processManager.starts.singleWhere(
        (start) => start.arguments.contains('instrument'),
      );
      expect(
        instrumentStart.arguments,
        containsAllInOrder(<String>[
          '-e',
          'class',
          cockpitShellSingleQuote(
            'dev.cockpit.driver.CockpitDriverTest#setText',
          ),
          '-e',
          "'textBase64'",
          cockpitShellSingleQuote(expectedBase64),
        ]),
      );

      final blockedResult = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'android',
          deviceId: 'emulator-5554',
          metadata: <String, Object?>{'androidDriverSetTextAvailable': false},
          action: CockpitSystemControlAction.typeText,
          parameters: <String, Object?>{'text': unicodeText},
        ),
      );
      expect(blockedResult.success, isFalse);
      expect(blockedResult.errorCode, 'unsupportedSystemActionParameter');
    },
  );

  test(
    'macOS processId-only capture and recording resolve appId from metadata',
    () async {
      CockpitSystemControlActionRequest? capturedRequest;
      CockpitSystemControlActionRequest? recordedRequest;
      final service = CockpitSystemControlActionService(
        captureAdapterFactory: (request) {
          capturedRequest = request;
          return null;
        },
        recordingAdapterFactory: (request) {
          recordedRequest = request;
          return null;
        },
      );

      await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'macos',
          deviceId: 'host',
          processId: 4242,
          metadata: <String, Object?>{'bundleId': 'com.example.demo'},
          action: CockpitSystemControlAction.captureScreenshot,
        ),
      );
      await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'macos',
          deviceId: 'host',
          processId: 4242,
          metadata: <String, Object?>{'bundleId': 'com.example.demo'},
          action: CockpitSystemControlAction.startRecording,
        ),
      );

      expect(capturedRequest?.appId, 'com.example.demo');
      expect(recordedRequest?.appId, 'com.example.demo');
    },
  );

  test(
    'macosAccessibilityPermissionStale marks dismissSystemDialog as blocked',
    () async {
      final service = CockpitSystemControlActionService(
        macosSystemDialogHandler:
            ({required processId, required decision, required timeout}) async {
              throw const CockpitMacosAccessibilityException(
                code: 'macosAccessibilityPermissionStale',
                message: 'Permission entry is stale.',
              );
            },
      );

      final result = await service.run(
        const CockpitSystemControlActionRequest(
          platform: 'macos',
          deviceId: 'host',
          appId: 'com.example.demo',
          processId: 4242,
          action: CockpitSystemControlAction.dismissSystemDialog,
        ),
      );

      expect(result.success, isFalse);
      expect(result.availability, CockpitSystemControlAvailability.blocked);
      expect(result.errorCode, 'macosAccessibilityPermissionStale');
      expect(result.recommendedNextStep, 'grantAccessibilityPermission');
    },
  );
}

final class _AndroidDriverProcessManager implements CockpitProcessManager {
  final starts = <_StartedProcess>[];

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
    throw UnimplementedError('Unexpected run: $executable $arguments');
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
  }) async {
    starts.add(
      _StartedProcess(
        executable: executable,
        arguments: List<String>.unmodifiable(arguments),
      ),
    );
    if (arguments.contains('dumpsys')) {
      final version = arguments.last == 'dev.cockpit.driver' ? 11 : 0;
      return _StdoutFakeProcess('    versionCode=$version minSdk=21\n');
    }
    if (arguments.contains('instrument')) {
      return _StdoutFakeProcess('OK (1 test)\n');
    }
    return _StdoutFakeProcess('');
  }
}

final class _StdoutFakeProcess implements Process {
  _StdoutFakeProcess(this._stdout);

  final String _stdout;
  final StreamController<List<int>> _stdinController =
      StreamController<List<int>>();

  @override
  Stream<List<int>> get stdout => _streamText(_stdout);

  @override
  Stream<List<int>> get stderr => const Stream<List<int>>.empty();

  @override
  Future<int> get exitCode async => 0;

  @override
  int get pid => 1235;

  @override
  IOSink get stdin => IOSink(_stdinController.sink);

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    _stdinController.close();
    return true;
  }
}

final class _RecordingAndroidProcessManager implements CockpitProcessManager {
  _RecordingAndroidProcessManager(this.windowOutput);

  final String windowOutput;
  final runs = <List<String>>[];
  final starts = <_StartedProcess>[];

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
  }) async {
    runs.add(<String>[executable, ...arguments]);
    if (arguments.length == 3 && arguments.last == 'get-state') {
      return ProcessResult(0, 0, 'device\n', '');
    }
    if (arguments.contains('window')) {
      return ProcessResult(0, 0, windowOutput, '');
    }
    throw UnimplementedError('Unexpected run: $executable $arguments');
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
  }) async {
    starts.add(
      _StartedProcess(
        executable: executable,
        arguments: List<String>.unmodifiable(arguments),
      ),
    );
    return _FakeManagedProcess();
  }
}

CockpitSystemControlActionService _actionServiceWithReachableAndroid({
  CockpitProcessManager? processManager,
  CockpitSystemControlCaptureAdapterFactory? captureAdapterFactory,
  CockpitSystemControlRecordingAdapterFactory? recordingAdapterFactory,
}) {
  return CockpitSystemControlActionService(
    processManager: processManager,
    systemControlService: CockpitSystemControlService(
      processManager: processManager,
      androidDeviceStateProbe: (_, {required timeout}) async {
        return const CockpitAndroidDeviceProbeResult.reachable('device');
      },
    ),
    captureAdapterFactory: captureAdapterFactory,
    recordingAdapterFactory: recordingAdapterFactory,
  );
}

final class _CountingCaptureAdapter implements CockpitCaptureAdapter {
  int captureCalls = 0;

  @override
  Future<CockpitCommandExecution> capture(CockpitCommand command) {
    captureCalls += 1;
    throw StateError('Capture should not be called for invalid payload.');
  }
}

final class _FakeCaptureAdapter implements CockpitCaptureAdapter {
  _FakeCaptureAdapter(this.sourceFile);

  final File sourceFile;
  CockpitCommand? command;

  @override
  Future<CockpitCommandExecution> capture(CockpitCommand command) async {
    this.command = command;
    final request = command.screenshotRequest!;
    final artifact = CockpitArtifactRef(
      role: 'screenshot',
      relativePath: 'screenshots/${request.name}.png',
    );
    return CockpitCommandExecution(
      result: CockpitCommandResult(
        success: true,
        commandId: command.commandId,
        commandType: command.commandType,
        durationMs: 12,
        artifacts: <CockpitArtifactRef>[artifact],
      ),
      artifactSourcePaths: <String, String>{
        artifact.relativePath: sourceFile.path,
      },
    );
  }
}

final class _FailingCaptureAdapter implements CockpitCaptureAdapter {
  const _FailingCaptureAdapter();

  @override
  Future<CockpitCommandExecution> capture(CockpitCommand command) {
    throw StateError('capture permission denied');
  }
}

final class _DetailedFailingCaptureAdapter implements CockpitCaptureAdapter {
  const _DetailedFailingCaptureAdapter();

  @override
  Future<CockpitCommandExecution> capture(CockpitCommand command) async {
    return CockpitCommandExecution(
      result: CockpitCommandResult(
        success: false,
        commandId: command.commandId,
        commandType: command.commandType,
        durationMs: 1,
        error: CockpitCommandError.captureFailed(
          message: 'capture permission denied',
          details: const <String, Object?>{
            'permission': 'screenRecording',
            'stderr': 'could not create image from display',
          },
        ),
      ),
    );
  }
}

final class _MissingArtifactCaptureAdapter implements CockpitCaptureAdapter {
  const _MissingArtifactCaptureAdapter();

  @override
  Future<CockpitCommandExecution> capture(CockpitCommand command) async {
    return CockpitCommandExecution(
      result: CockpitCommandResult(
        success: true,
        commandId: command.commandId,
        commandType: command.commandType,
        durationMs: 12,
      ),
    );
  }
}

final class _FakeRecordingAdapter implements CockpitRecordingAdapter {
  _FakeRecordingAdapter({this.sourceFilePath = '/tmp/system-recording.mp4'});

  final String? sourceFilePath;
  CockpitRecordingRequest? startedRequest;
  int stopCalls = 0;

  @override
  Future<CockpitRecordingSession> startRecording(
    CockpitRecordingRequest request,
  ) async {
    startedRequest = request;
    return CockpitRecordingSession(
      request: request,
      state: CockpitRecordingState.recording,
    );
  }

  @override
  Future<CockpitRecordingResult> stopRecording() async {
    stopCalls += 1;
    return CockpitRecordingResult(
      state: CockpitRecordingState.completed,
      purpose: CockpitRecordingPurpose.acceptance,
      recordingKind: CockpitRecordingKind.nativeScreen,
      effectiveLayer: CockpitRecordingLayer.system,
      artifact: const CockpitArtifactRef(
        role: 'recording',
        relativePath: 'recordings/system-recording.mp4',
      ),
      durationMs: 1200,
      sourceFilePath: sourceFilePath,
    );
  }
}

final class _FailingRecordingAdapter implements CockpitRecordingAdapter {
  const _FailingRecordingAdapter();

  @override
  Future<CockpitRecordingSession> startRecording(
    CockpitRecordingRequest request,
  ) {
    throw StateError('Recording could not start.');
  }

  @override
  Future<CockpitRecordingResult> stopRecording() {
    throw StateError('No active recording session exists.');
  }
}

final class _FakeAndroidUiAutomation implements CockpitAndroidUiAutomation {
  String? lastAction;
  String? deviceId;
  String? decision;
  String? text;
  int? maxDepth;
  int? maxNodes;

  @override
  Future<String> dismissSystemDialog({
    required String deviceId,
    required String decision,
    String? appId,
    required Duration timeout,
  }) async {
    lastAction = 'dismissSystemDialog';
    this.deviceId = deviceId;
    this.decision = decision;
    return 'dismissSystemDialog decision=$decision handled=true';
  }

  @override
  Future<String> readUiTree({
    required String deviceId,
    required int maxDepth,
    required int maxNodes,
    required Duration timeout,
  }) async {
    lastAction = 'readUiTree';
    this.deviceId = deviceId;
    this.maxDepth = maxDepth;
    this.maxNodes = maxNodes;
    return '<?xml version="1.0"?><hierarchy />';
  }

  @override
  Future<String> tapNotification({
    required String deviceId,
    required String text,
    required Duration timeout,
  }) async {
    lastAction = 'tapNotification';
    this.deviceId = deviceId;
    this.text = text;
    return 'tapNotification text=$text handled=true';
  }
}

const String _macosUiTree = '{"platform":"macos","nodeCount":1,"windows":[]}';
const String _linuxUiTree =
    '{"platform":"linux","nodeCount":1,"tree":{"role":"application","frame":{"x":0,"y":0,"width":800,"height":600}}}';

final class _FakeProcessManager implements CockpitProcessManager {
  _FakeProcessManager({this.androidFocusOutput});

  final String? androidFocusOutput;
  final starts = <_StartedProcess>[];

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
    if (executable == 'adb' &&
        arguments.length == 3 &&
        arguments[0] == '-s' &&
        arguments[2] == 'get-state') {
      return Future<ProcessResult>.value(ProcessResult(0, 0, 'device\n', ''));
    }
    if (executable == 'adb' &&
        arguments.length == 5 &&
        arguments[0] == '-s' &&
        arguments[2] == 'shell' &&
        arguments[3] == 'dumpsys' &&
        arguments[4] == 'window' &&
        androidFocusOutput != null) {
      return Future<ProcessResult>.value(
        ProcessResult(0, 0, androidFocusOutput!, ''),
      );
    }
    if (executable == 'adb' &&
        arguments.length == 5 &&
        arguments[0] == '-s' &&
        arguments[2] == 'shell' &&
        arguments[3] == 'dumpsys' &&
        arguments[4] == 'input_method' &&
        androidFocusOutput != null) {
      return Future<ProcessResult>.value(
        ProcessResult(0, 0, androidFocusOutput!, ''),
      );
    }
    throw UnimplementedError(
      'Unexpected run: $executable ${arguments.join(' ')}',
    );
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
  }) async {
    starts.add(
      _StartedProcess(
        executable: executable,
        arguments: List<String>.unmodifiable(arguments),
      ),
    );
    return _FakeManagedProcess();
  }
}

final class _ResultProcessManager implements CockpitProcessManager {
  _ResultProcessManager(this.result);

  final ProcessResult result;
  String? executable;
  List<String> arguments = const <String>[];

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
  }) async {
    this.executable = executable;
    this.arguments = List<String>.unmodifiable(arguments);
    return result;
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
  }) => throw UnimplementedError();
}

final class _StartedProcess {
  const _StartedProcess({required this.executable, required this.arguments});

  final String executable;
  final List<String> arguments;
}

final class _HangingProcessManager implements CockpitProcessManager {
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
  }) async {
    return _HangingManagedProcess();
  }
}

final class _TransientHangingProcessManager implements CockpitProcessManager {
  final starts = <_StartedProcess>[];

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
  }) async {
    starts.add(
      _StartedProcess(
        executable: executable,
        arguments: List<String>.unmodifiable(arguments),
      ),
    );
    return starts.length == 1
        ? _HangingManagedProcess()
        : _FakeManagedProcess();
  }
}

final class _TransientFailingProcessManager implements CockpitProcessManager {
  _TransientFailingProcessManager({required List<_FakeProcessExit> failures})
    : _failures = List<_FakeProcessExit>.of(failures);

  final List<_FakeProcessExit> _failures;
  final starts = <_StartedProcess>[];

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
  }) async {
    starts.add(
      _StartedProcess(
        executable: executable,
        arguments: List<String>.unmodifiable(arguments),
      ),
    );
    if (_failures.isEmpty) {
      return _FakeManagedProcess();
    }
    return _FakeManagedProcess(exit: _failures.removeAt(0));
  }
}

final class _FakeProcessExit {
  const _FakeProcessExit({required this.exitCode, this.stderr = ''});

  final int exitCode;
  final String stderr;
}

final class _ThrowingProcessManager implements CockpitProcessManager {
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
  }) {
    throw ProcessException(executable, arguments, 'Unable to start process');
  }
}

final class _FakeManagedProcess implements Process {
  _FakeManagedProcess({
    _FakeProcessExit exit = const _FakeProcessExit(exitCode: 0),
  }) : _exit = exit;

  final _FakeProcessExit _exit;
  final StreamController<List<int>> _stdinController =
      StreamController<List<int>>();

  @override
  Stream<List<int>> get stdout => const Stream<List<int>>.empty();

  @override
  Stream<List<int>> get stderr => _streamText(_exit.stderr);

  @override
  Future<int> get exitCode async => _exit.exitCode;

  @override
  int get pid => 1234;

  @override
  IOSink get stdin => IOSink(_stdinController.sink);

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    _stdinController.close();
    return true;
  }
}

Stream<List<int>> _streamText(String text) {
  if (text.isEmpty) {
    return const Stream<List<int>>.empty();
  }
  return Stream<List<int>>.value(utf8.encode(text));
}

/// Windows scripts travel as -EncodedCommand (base64 UTF-16LE) so positional
/// values stay inert; tests assert against the decoded body.
String _decodeWindowsPowershellScript(List<String> command) {
  final encodedIndex = command.indexOf('-EncodedCommand');
  expect(encodedIndex, isNot(-1), reason: 'expected -EncodedCommand');
  final bytes = base64.decode(command[encodedIndex + 1]);
  return String.fromCharCodes(<int>[
    for (var index = 0; index < bytes.length; index += 2)
      bytes[index] | (bytes[index + 1] << 8),
  ]);
}

final class _HangingManagedProcess implements Process {
  final StreamController<List<int>> _stdinController =
      StreamController<List<int>>();
  final Completer<int> _exitCode = Completer<int>();

  @override
  Stream<List<int>> get stdout => const Stream<List<int>>.empty();

  @override
  Stream<List<int>> get stderr => const Stream<List<int>>.empty();

  @override
  Future<int> get exitCode => _exitCode.future;

  @override
  int get pid => 5678;

  @override
  IOSink get stdin => IOSink(_stdinController.sink);

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    if (!_exitCode.isCompleted) {
      _exitCode.complete(-9);
    }
    _stdinController.close();
    return true;
  }
}
