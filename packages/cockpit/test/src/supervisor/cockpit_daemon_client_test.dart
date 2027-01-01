import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/foundation/cockpit_home.dart';
import 'package:cockpit/src/foundation/cockpit_locked_json_store.dart';
import 'package:cockpit/src/foundation/cockpit_permissions.dart';
import 'package:cockpit/src/supervisor/cockpit_daemon_client.dart';
import 'package:cockpit/src/supervisor/cockpit_daemon_discovery.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test('daemon log tail reads requested lines from a large file', () async {
    final temp = await Directory.systemTemp.createTemp('cockpit-daemon-log-');
    addTearDown(() => temp.delete(recursive: true));
    final file = File('${temp.path}/daemon.log');
    final sink = file.openWrite();
    final padding = List<int>.filled(64 * 1024, 0x78, growable: false);
    for (var index = 0; index < 145; index += 1) {
      sink.add(padding);
    }
    sink.add(utf8.encode('\nold\nlatest-1\nlatest-2\nlatest-3\n'));
    await sink.close();

    expect(await file.length(), greaterThan(8 * 1024 * 1024));
    expect(await cockpitReadLogTail(file, maximumLines: 3), <String>[
      'latest-1',
      'latest-2',
      'latest-3',
    ]);
  });

  test('daemon log tail bounds a single oversized line', () async {
    final temp = await Directory.systemTemp.createTemp(
      'cockpit-daemon-long-line-',
    );
    addTearDown(() => temp.delete(recursive: true));
    final file = File('${temp.path}/daemon.log');
    final sink = file.openWrite();
    final chunk = List<int>.filled(64 * 1024, 0x78, growable: false);
    for (var index = 0; index < 40; index += 1) {
      sink.add(chunk);
    }
    sink.add(utf8.encode('tail-marker'));
    await sink.close();

    final lines = await cockpitReadLogTail(file, maximumLines: 1);

    expect(lines, hasLength(1));
    expect(lines.single, startsWith('…[truncated]'));
    expect(lines.single, endsWith('tail-marker'));
    expect(lines.single.length, lessThan(17 * 1024));
  });

  test('daemonStartTimeout terminates the hung spawned process', () async {
    final temp = await Directory.systemTemp.createTemp(
      'cockpit-daemon-start-timeout-',
    );
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final home = await Directory(
      p.join(temp.path, 'home'),
    ).create(recursive: true);
    final canonicalHome = await home.resolveSymbolicLinks();
    final pidFile = File(p.join(temp.path, 'hung.pid'));
    final hungScript = File(p.join(temp.path, 'hung_daemon.dart'));
    await hungScript.writeAsString('''
import 'dart:async';
import 'dart:io';

Future<void> main(List<String> args) async {
  await File('${pidFile.path}').writeAsString('\$pid', flush: true);
  await Future<void>.delayed(const Duration(seconds: 30));
}
''');
    final paths = CockpitHomePaths(canonicalHome);
    final policy = Platform.isWindows
        ? const CockpitWindowsAclPermissionHardener()
        : const CockpitPosixPermissionHardener();
    final syncer = CockpitSystemDirectorySyncer(
      Platform.isWindows
          ? CockpitHostPlatform.windows
          : Platform.isMacOS
          ? CockpitHostPlatform.macos
          : CockpitHostPlatform.linux,
    );
    final lifecycle = CockpitDaemonLifecycleClient(
      paths: paths,
      executable: Platform.resolvedExecutable,
      daemonArguments: <String>[hungScript.path],
      restartArguments: <String>[hungScript.path],
      permissionHardener: policy,
      directorySyncer: syncer,
      requiredEngineVersion: 'test',
    );

    await expectLater(
      lifecycle.start(timeout: const Duration(milliseconds: 600)),
      throwsA(
        isA<CockpitDaemonException>().having(
          (e) => e.code,
          'code',
          'daemonStartTimeout',
        ),
      ),
    );
    expect(pidFile.existsSync(), isTrue);
    final spawnedPid = int.parse(pidFile.readAsStringSync().trim());
    addTearDown(() {
      try {
        Process.killPid(spawnedPid, ProcessSignal.sigkill);
      } on Object {
        // Already exited.
      }
    });
    final identity = await const CockpitSystemProcessIdentityProbe()
        .readStartIdentity(spawnedPid);
    expect(identity, isNull);
  });
}
