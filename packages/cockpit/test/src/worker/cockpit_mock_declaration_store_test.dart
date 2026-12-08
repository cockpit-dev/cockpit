import 'dart:io';

import 'package:cockpit/src/application/cockpit_app_handle.dart';
import 'package:cockpit/src/foundation/cockpit_locked_json_store.dart';
import 'package:cockpit/src/foundation/cockpit_permissions.dart';
import 'package:cockpit/src/test/cockpit_test_safety_policy.dart';
import 'package:cockpit/src/worker/cockpit_mock_declaration_store.dart';
import 'package:cockpit/src/worker/cockpit_worker_runtime_registry.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const _scenario = CockpitMockScenario(
  name: 'relay-degraded',
  http: [CockpitMockHttpRule(id: 'health', path: '/sync/health', status: 503)],
);
const _other = CockpitMockScenario(
  name: 'checkout-error',
  http: [CockpitMockHttpRule(id: 'cart', path: '/api/cart*')],
);

const _registration = CockpitWorkerTargetRegistration(
  workspaceId: 'workspaceA',
  platform: 'android',
  deviceId: 'emulator-5554',
  entrypoint: 'lib/main.dart',
  entrypointSha256: 'digest-1',
  flavor: 'dev',
  appId: 'dev.example.app',
  wdaUrl: 'http://127.0.0.1:8100',
  cdpUrl: 'http://127.0.0.1:9222',
  environment: CockpitTestTargetEnvironment.development,
);

void main() {
  group('the key of a declaration', () {
    test('outlives an edit of the entrypoint and a change of environment', () {
      // The next launch of the target starts from the declaration whatever it
      // is started for, and an edit of the entrypoint does not make it another.
      const nextLaunch = CockpitWorkerTargetRegistration(
        workspaceId: 'workspaceA',
        platform: 'android',
        deviceId: 'emulator-5554',
        entrypoint: 'lib/main.dart',
        entrypointSha256: 'digest-2',
        flavor: 'dev',
        appId: 'dev.example.app',
        wdaUrl: 'http://127.0.0.1:8100',
        cdpUrl: 'http://127.0.0.1:9222',
        environment: CockpitTestTargetEnvironment.test,
      );

      expect(
        cockpitMockDeclarationKey(nextLaunch),
        cockpitMockDeclarationKey(_registration),
      );
    });

    test('changes with anything else the launch is told apart by', () {
      CockpitWorkerTargetRegistration changed({
        String? workspaceId,
        String? platform,
        String? deviceId,
        String? entrypoint,
        String? flavor,
        String? appId,
        String? wdaUrl,
        String? cdpUrl,
        CockpitAppMode? mode,
      }) => CockpitWorkerTargetRegistration(
        workspaceId: workspaceId ?? _registration.workspaceId,
        platform: platform ?? _registration.platform,
        deviceId: deviceId ?? _registration.deviceId,
        entrypoint: entrypoint ?? _registration.entrypoint,
        flavor: flavor ?? _registration.flavor,
        appId: appId ?? _registration.appId,
        wdaUrl: wdaUrl ?? _registration.wdaUrl,
        cdpUrl: cdpUrl ?? _registration.cdpUrl,
        mode: mode ?? _registration.mode,
      );

      final key = cockpitMockDeclarationKey(_registration);
      final anotherLaunch = <(String, CockpitWorkerTargetRegistration)>[
        ('workspace', changed(workspaceId: 'workspaceB')),
        ('platform', changed(platform: 'ios')),
        ('device', changed(deviceId: 'emulator-5556')),
        ('entrypoint', changed(entrypoint: 'lib/other_main.dart')),
        ('flavor', changed(flavor: 'staging')),
        ('app id', changed(appId: 'staging.example.app')),
        ('WDA URL', changed(wdaUrl: 'http://127.0.0.1:8101')),
        ('CDP URL', changed(cdpUrl: 'http://127.0.0.1:9223')),
        ('mode', changed(mode: CockpitAppMode.automation)),
        (
          'target kind',
          const CockpitWorkerTargetRegistration(
            workspaceId: 'workspaceA',
            platform: 'android',
            deviceId: 'emulator-5554',
            entrypoint: 'lib/main.dart',
            targetKind: CockpitTargetKind.nativeApp,
          ),
        ),
      ];

      for (final (field, registration) in anotherLaunch) {
        expect(
          cockpitMockDeclarationKey(registration),
          isNot(key),
          reason: field,
        );
      }
    });
  });

  final kinds = <(String, CockpitMockDeclarationStore Function(Directory))>[
    ('in memory', (_) => CockpitMockDeclarationStore.memory()),
    (
      'in a file',
      (root) => CockpitMockDeclarationStore.file(
        path: p.join(root.path, 'state', 'mock-declarations.json'),
        permissionHardener: const _NoopPermissionHardener(),
        directorySyncer: const _NoopDirectorySyncer(),
      ),
    ),
  ];
  for (final (kind, createStore) in kinds) {
    group('a declaration kept $kind', () {
      late Directory root;
      late CockpitMockDeclarationStore store;

      setUp(() async {
        root = await Directory.systemTemp.createTemp(
          'cockpit-mock-declarations-',
        );
        store = createStore(root);
      });

      tearDown(() => root.delete(recursive: true));

      test('is read back whole, and replaced by the next one', () async {
        const key = '["workspaceA","android"]';

        expect(await store.scenarioOf(key), isNull);
        await store.declare(key, _scenario);
        expect(await store.scenarioOf(key), _scenario);
        await store.declare(key, _other);
        expect(await store.scenarioOf(key), _other);
      });

      test('stands on its own', () async {
        await store.declare('one', _scenario);
        await store.declare('two', _other);

        expect(await store.scenarioOf('one'), _scenario);
        expect(await store.scenarioOf('two'), _other);
        await store.withdraw('one');
        expect(await store.scenarioOf('one'), isNull);
        expect(await store.scenarioOf('two'), _other);
      });
    });
  }

  group('a declaration kept in a file', () {
    late Directory root;
    late File file;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('cockpit-mock-file-');
      file = File(p.join(root.path, 'state', 'mock-declarations.json'));
    });

    tearDown(() => root.delete(recursive: true));

    CockpitMockDeclarationStore store() => CockpitMockDeclarationStore.file(
      path: file.path,
      permissionHardener: const _NoopPermissionHardener(),
      directorySyncer: const _NoopDirectorySyncer(),
    );

    test('outlives the worker that made it', () async {
      await store().declare('key', _scenario);

      expect(await store().scenarioOf('key'), _scenario);
      await store().withdraw('key');
      expect(await store().scenarioOf('key'), isNull);
    });

    test('reading what was never declared leaves nothing behind', () async {
      expect(await store().scenarioOf('key'), isNull);

      expect(await root.list().toList(), isEmpty);
    });

    test('a damaged document is reported rather than answered from', () async {
      await file.create(recursive: true);
      await file.writeAsString('{not json');

      await expectLater(
        store().scenarioOf('key'),
        throwsA(
          isA<CockpitStorageException>().having(
            (error) => error.code,
            'code',
            'storageCorrupt',
          ),
        ),
      );
    });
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
  Future<void> sync(String directoryPath) async {}
}
