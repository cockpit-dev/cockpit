import 'dart:io';

import 'package:cockpit/src/system_control/adapters/cockpit_ios_system_control_adapter.dart';
import 'package:cockpit/src/system_control/cockpit_system_control_action.dart';
import 'package:cockpit/src/system_control/cockpit_system_control_adapter.dart';
import 'package:cockpit/src/system_control/cockpit_system_control_profile.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  const adapter = CockpitIosSystemControlAdapter();
  const simulatorId = '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC';

  test('validates iOS simulator container relative paths', () {
    expect(cockpitValidateIosContainerRelativePath('Documents/a.txt'), isNull);
    expect(
      cockpitValidateIosContainerRelativePath('Documents/report..final.txt'),
      isNull,
    );
    expect(cockpitValidateIosContainerRelativePath(''), isNotNull);
    expect(cockpitValidateIosContainerRelativePath('/etc/passwd'), isNotNull);
    expect(
      cockpitValidateIosContainerRelativePath('../outside.txt'),
      isNotNull,
    );
    expect(
      cockpitValidateIosContainerRelativePath('Documents/../../outside.txt'),
      isNotNull,
    );
    expect(
      cockpitValidateIosContainerRelativePath('Documents/a\x00b.txt'),
      isNotNull,
    );
    expect(
      cockpitValidateIosContainerRelativePath('Documents/a\nb.txt'),
      isNotNull,
    );
    expect(cockpitValidateIosContainerRelativePath('.'), isNotNull);
  });

  test('rejects absolute and traversal remote paths before running shell', () {
    final pullTraversal = adapter.resolveCommand(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: simulatorId,
        appId: 'dev.cockpit.example',
        action: CockpitSystemControlAction.pullFile,
        parameters: <String, Object?>{
          'sourcePath': '../secret',
          'destinationPath': '/tmp/out',
        },
      ),
    );
    expect(pullTraversal.hasError, isTrue);
    expect(pullTraversal.errorCode, 'invalidSystemActionParameter');

    final pushAbsolute = adapter.resolveCommand(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: simulatorId,
        appId: 'dev.cockpit.example',
        action: CockpitSystemControlAction.pushFile,
        parameters: <String, Object?>{
          'sourcePath': '/tmp/in',
          'destinationPath': '/etc/passwd',
        },
      ),
    );
    expect(pushAbsolute.hasError, isTrue);
    expect(pushAbsolute.errorCode, 'invalidSystemActionParameter');
  });

  test(
    'pullFile and pushFile abort cleanly when get_app_container fails',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'cockpit_ios_file_fail',
      );
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final fakeBin = Directory(p.join(tempDir.path, 'bin'))..createSync();
      await _writeExecutable(
        p.join(fakeBin.path, 'xcrun'),
        '#!/bin/sh\necho "container missing" >&2\nexit 1\n',
      );
      final env = <String, String>{
        'PATH': '${fakeBin.path}:${Platform.environment['PATH'] ?? ''}',
      };
      final hostFile = File(p.join(tempDir.path, 'host.txt'))
        ..writeAsStringSync('data');
      final pulledTarget = p.join(tempDir.path, 'pulled.txt');

      for (final request in <CockpitSystemControlActionRequest>[
        CockpitSystemControlActionRequest(
          platform: 'ios',
          deviceId: simulatorId,
          appId: 'dev.cockpit.example',
          action: CockpitSystemControlAction.pushFile,
          parameters: <String, Object?>{
            'sourcePath': hostFile.path,
            'destinationPath': 'Documents/host.txt',
          },
        ),
        CockpitSystemControlActionRequest(
          platform: 'ios',
          deviceId: simulatorId,
          appId: 'dev.cockpit.example',
          action: CockpitSystemControlAction.pullFile,
          parameters: <String, Object?>{
            'sourcePath': 'Documents/host.txt',
            'destinationPath': pulledTarget,
          },
        ),
      ]) {
        final command = adapter.resolveCommand(request);
        final result = await Process.run(
          command.executable!,
          command.arguments,
          environment: env,
        );
        expect(result.exitCode, isNonZero);
      }
      expect(File(pulledTarget).existsSync(), isFalse);
    },
  );

  test(
    'pullFile and pushFile handle valid files and block symlink escapes',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'cockpit_ios_file_ok',
      );
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final container = Directory(p.join(tempDir.path, 'container'))
        ..createSync();
      final outside = Directory(p.join(tempDir.path, 'outside'))..createSync();
      final secretFile = File(p.join(outside.path, 'secret.txt'))
        ..writeAsStringSync('top-secret');
      final docsDir = Directory(p.join(container.path, 'Documents'))
        ..createSync();
      Link(p.join(docsDir.path, 'escape_dir')).createSync(outside.path);
      Link(p.join(docsDir.path, 'escape_file')).createSync(secretFile.path);

      final fakeBin = Directory(p.join(tempDir.path, 'bin'))..createSync();
      await _writeExecutable(
        p.join(fakeBin.path, 'xcrun'),
        '#!/bin/sh\nprintf "%s\\n" "${container.path}"\n',
      );
      final env = <String, String>{
        'PATH': '${fakeBin.path}:${Platform.environment['PATH'] ?? ''}',
      };

      final sourceFile = File(p.join(tempDir.path, 'my input.txt'))
        ..writeAsStringSync('hello ios');
      final pushValid = adapter.resolveCommand(
        CockpitSystemControlActionRequest(
          platform: 'ios',
          deviceId: simulatorId,
          appId: 'dev.cockpit.example',
          action: CockpitSystemControlAction.pushFile,
          parameters: <String, Object?>{
            'sourcePath': sourceFile.path,
            'destinationPath': 'Documents/sub dir/my..file.txt',
          },
        ),
      );
      final pushValidResult = await Process.run(
        pushValid.executable!,
        pushValid.arguments,
        environment: env,
      );
      expect(pushValidResult.exitCode, 0, reason: '${pushValidResult.stderr}');
      expect(
        File(
          p.join(docsDir.path, 'sub dir', 'my..file.txt'),
        ).readAsStringSync(),
        'hello ios',
      );

      final pullDest = p.join(tempDir.path, 'out', 'pulled.txt');
      final pullValid = adapter.resolveCommand(
        CockpitSystemControlActionRequest(
          platform: 'ios',
          deviceId: simulatorId,
          appId: 'dev.cockpit.example',
          action: CockpitSystemControlAction.pullFile,
          parameters: <String, Object?>{
            'sourcePath': 'Documents/sub dir/my..file.txt',
            'destinationPath': pullDest,
          },
        ),
      );
      final pullValidResult = await Process.run(
        pullValid.executable!,
        pullValid.arguments,
        environment: env,
      );
      expect(pullValidResult.exitCode, 0, reason: '${pullValidResult.stderr}');
      expect(File(pullDest).readAsStringSync(), 'hello ios');

      final pushEscape = adapter.resolveCommand(
        CockpitSystemControlActionRequest(
          platform: 'ios',
          deviceId: simulatorId,
          appId: 'dev.cockpit.example',
          action: CockpitSystemControlAction.pushFile,
          parameters: <String, Object?>{
            'sourcePath': sourceFile.path,
            'destinationPath': 'Documents/escape_dir/pwned.txt',
          },
        ),
      );
      final pushEscapeResult = await Process.run(
        pushEscape.executable!,
        pushEscape.arguments,
        environment: env,
      );
      expect(pushEscapeResult.exitCode, isNonZero);
      expect(File(p.join(outside.path, 'pwned.txt')).existsSync(), isFalse);

      final pullEscape = adapter.resolveCommand(
        const CockpitSystemControlActionRequest(
          platform: 'ios',
          deviceId: simulatorId,
          appId: 'dev.cockpit.example',
          action: CockpitSystemControlAction.pullFile,
          parameters: <String, Object?>{
            'sourcePath': 'Documents/escape_file',
            'destinationPath': '/tmp/should-not-exist',
          },
        ),
      );
      final pullEscapeResult = await Process.run(
        pullEscape.executable!,
        pullEscape.arguments,
        environment: env,
      );
      expect(pullEscapeResult.exitCode, isNonZero);
    },
  );

  test(
    'clearAppData terminates app first and preserves metadata and dirs',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'cockpit_ios_clear',
      );
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final container = Directory(p.join(tempDir.path, 'container'))
        ..createSync();
      final metadataFile = File(
        p.join(
          container.path,
          '.com.apple.mobile_container_manager.metadata.plist',
        ),
      )..writeAsStringSync('keep');
      final dirs = <String>[
        'Documents',
        'Library/Caches',
        'Library/Preferences',
        'tmp',
      ];
      for (final relative in dirs) {
        final dir = Directory(p.join(container.path, relative))
          ..createSync(recursive: true);
        File(p.join(dir.path, 'stale.dat')).writeAsStringSync('remove');
      }
      final logFile = File(p.join(tempDir.path, 'xcrun.log'));
      final fakeBin = Directory(p.join(tempDir.path, 'bin'))..createSync();
      await _writeExecutable(p.join(fakeBin.path, 'xcrun'), '''#!/bin/sh
printf '%s\\n' "\$*" >> "${logFile.path}"
if [ "\$2" = "get_app_container" ]; then
  printf '%s\\n' "${container.path}"
fi
''');

      final command = adapter.resolveCommand(
        const CockpitSystemControlActionRequest(
          platform: 'ios',
          deviceId: simulatorId,
          appId: 'dev.cockpit.example',
          action: CockpitSystemControlAction.clearAppData,
        ),
      );
      final result = await Process.run(
        command.executable!,
        command.arguments,
        environment: <String, String>{
          'PATH': '${fakeBin.path}:${Platform.environment['PATH'] ?? ''}',
        },
      );
      expect(result.exitCode, 0, reason: '${result.stderr}');

      final calls = logFile.readAsLinesSync();
      expect(calls.first, contains('simctl terminate'));
      expect(calls.last, contains('simctl privacy'));
      expect(metadataFile.existsSync(), isTrue);
      for (final relative in dirs) {
        final dir = Directory(p.join(container.path, relative));
        expect(dir.existsSync(), isTrue);
        expect(dir.listSync(), isEmpty);
      }
    },
  );

  test(
    'describe keeps readDeviceInfo consistent for simulator and physical',
    () {
      final simProfile = adapter.describe(
        const CockpitSystemControlTargetContext(
          deviceId: simulatorId,
          metadata: <String, Object?>{'wdaReachable': false},
        ),
      );
      final simDeviceInfo = simProfile.capabilities
          .where(
            (cap) => cap.action == CockpitSystemControlAction.readDeviceInfo,
          )
          .toList();
      expect(simDeviceInfo, hasLength(1));
      expect(
        simDeviceInfo.single.availability,
        CockpitSystemControlAvailability.available,
      );

      final physicalBlocked = adapter.describe(
        const CockpitSystemControlTargetContext(
          deviceId: simulatorId,
          metadata: <String, Object?>{
            'isPhysical': true,
            'wdaUrl': 'http://127.0.0.1:8100',
            'wdaReachable': false,
          },
        ),
      );
      expect(physicalBlocked.adapter, 'ios.physical+wda+devicectl');
      expect(
        physicalBlocked
            .capabilityFor(CockpitSystemControlAction.readDeviceInfo)
            ?.availability,
        CockpitSystemControlAvailability.blocked,
      );

      final physicalReady = adapter.describe(
        const CockpitSystemControlTargetContext(
          deviceId: '00008110-0009341C2EF3801E',
          metadata: <String, Object?>{
            'wdaUrl': 'http://127.0.0.1:8100',
            'wdaReachable': true,
          },
        ),
      );
      expect(
        physicalReady
            .capabilityFor(CockpitSystemControlAction.readDeviceInfo)
            ?.availability,
        CockpitSystemControlAvailability.available,
      );
    },
  );

  test('resolveBlockers propagates explicit isPhysical flag to WDA client', () {
    final resolved = adapter.resolveCommand(
      const CockpitSystemControlActionRequest(
        platform: 'ios',
        deviceId: simulatorId,
        appId: 'dev.cockpit.example',
        action: CockpitSystemControlAction.resolveBlockers,
        metadata: <String, Object?>{
          'isPhysical': true,
          'wdaUrl': 'http://127.0.0.1:8100',
          'wdaReachable': true,
        },
      ),
    );
    expect(resolved.hasError, isFalse);
    expect(resolved.arguments.single, contains('"isPhysical":true'));
  });
}

Future<void> _writeExecutable(String path, String content) async {
  File(path).writeAsStringSync(content);
  await Process.run('chmod', <String>['+x', path]);
}
