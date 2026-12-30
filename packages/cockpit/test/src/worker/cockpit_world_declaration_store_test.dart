import 'dart:io';

import 'package:cockpit/src/foundation/cockpit_locked_json_store.dart';
import 'package:cockpit/src/foundation/cockpit_permissions.dart';
import 'package:cockpit/src/worker/cockpit_worker_runtime_registry.dart';
import 'package:cockpit/src/worker/cockpit_world_declaration_store.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory root;
  late String filePath;
  late CockpitWorldDeclarationStore store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('cockpit-world-decl-');
    filePath = p.join(root.path, 'world-declarations.json');
    store = CockpitWorldDeclarationStore.file(
      path: filePath,
      permissionHardener: const _NoopPermissionHardener(),
      directorySyncer: const _NoopDirectorySyncer(),
    );
  });

  tearDown(() => root.delete(recursive: true));

  test('persists, reads, and withdraws world declarations', () async {
    const registration = CockpitWorkerTargetRegistration(
      workspaceId: 'ws-1',
      platform: 'macos',
      deviceId: 'macos',
      entrypoint: 'cockpit/main.dart',
    );
    final key = cockpitWorldDeclarationKey(registration);
    expect(await store.worldOf(key), isNull);
    expect(await File(filePath).exists(), isFalse);

    final world = CockpitWorld(
      world: 'relay-degraded',
      http: <CockpitWorldHttpRule>[
        CockpitWorldHttpRule(id: 'health', path: '/sync/health', status: 503),
      ],
    );
    await store.declare(key, world);
    expect(await store.worldOf(key), world);

    await store.withdraw(key);
    expect(await store.worldOf(key), isNull);
  });

  test('reports interpolated declaration key in decode errors', () async {
    await File(filePath).writeAsString(
      '{"schema":"cockpit.world.declarations/v1","declarations":{"target-alpha":"invalid"}}',
    );

    await expectLater(
      store.worldOf('target-alpha'),
      throwsA(
        isA<CockpitStorageException>().having(
          (error) => error.toString(),
          'message',
          allOf(
            contains(r'$.declarations.target-alpha'),
            isNot(contains(r'${entry.key}')),
          ),
        ),
      ),
    );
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

final class _NoopDirectorySyncer implements CockpitDirectorySyncer {
  const _NoopDirectorySyncer();

  @override
  Future<void> sync(String path) async {}
}
