import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/application/cockpit_app_temp_store.dart';
import 'package:cockpit/src/foundation/cockpit_permissions.dart';
import 'package:cockpit/src/session/cockpit_remote_auth_dart_define_file.dart';
import 'package:cockpit/src/worker/cockpit_remote_control_define_file.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const _scenario = CockpitMockScenario(
  name: 'relay-degraded',
  http: [CockpitMockHttpRule(id: 'health', path: '/sync/health', status: 503)],
);

void main() {
  late Directory root;
  late CockpitRemoteControlDefineFile file;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('cockpit-define-file-');
    file = CockpitRemoteControlDefineFile(
      CockpitAppTempStore(
        root: p.join(root.path, 'app-temp'),
        permissionHardener: const _NoopPermissionHardener(),
      ),
    );
  });

  tearDown(() => root.delete(recursive: true));

  Future<Map<String, Object?>> definesIn(String path) async =>
      (jsonDecode(await File(path).readAsString()) as Map<Object?, Object?>)
          .cast<String, Object?>();

  /// The defines in the file a call ends up with, null when there is none.
  Future<Map<String, Object?>?> definesOf(Future<String?> written) async {
    final path = await written;
    return path == null ? null : definesIn(path);
  }

  test(
    'a launch carries its token and its declared scenario in one file',
    () async {
      final path = await file.write('sdevelop001', <String, String>{
        cockpitRemoteAuthDartDefineName: 'worker-dev-auth-token',
        cockpitMockScenarioDartDefineName: _scenario.toJsonText(),
      });

      expect(
        path,
        endsWith(
          p.join('sdevelop001', CockpitRemoteControlDefineFile.fileName),
        ),
      );
      expect(await definesIn(path!), <String, Object?>{
        cockpitRemoteAuthDartDefineName: 'worker-dev-auth-token',
        cockpitMockScenarioDartDefineName: _scenario.toJsonText(),
      });
    },
  );

  test('nothing to carry leaves no file behind', () async {
    expect(await file.write('sdevelop001', const <String, String>{}), isNull);

    expect(await root.list().toList(), isEmpty);
  });

  test('a recovered launch is given the file it was launched with', () async {
    await file.write('sdevelop001', <String, String>{
      cockpitMockScenarioDartDefineName: _scenario.toJsonText(),
    });

    expect(
      await definesOf(file.ofLaunch('sdevelop001', authToken: 'a-newer-token')),
      <String, Object?>{
        cockpitMockScenarioDartDefineName: _scenario.toJsonText(),
      },
    );
  });

  test('a file that is gone is replaced with the token alone', () async {
    // The application keeps the scenario it started with by itself, so a
    // recompile only has to be able to authenticate again.
    expect(
      await definesOf(
        file.ofLaunch('sdevelop001', authToken: 'worker-dev-auth-token'),
      ),
      <String, Object?>{
        cockpitRemoteAuthDartDefineName: 'worker-dev-auth-token',
      },
    );
  });

  test('without a token a lost file stays lost', () async {
    expect(await file.ofLaunch('sdevelop001', authToken: ''), isNull);

    expect(await root.list().toList(), isEmpty);
  });
}

final class _NoopPermissionHardener implements CockpitPermissionHardener {
  const _NoopPermissionHardener();

  @override
  CockpitPermissionPolicy get policy => CockpitPermissionPolicy.posixOwnerOnly;

  @override
  Future<void> hardenDirectory(Directory directory) async {}

  @override
  Future<void> hardenFile(File file) async {}
}
