import 'dart:convert';
import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;

import '../foundation/cockpit_locked_json_store.dart';
import '../foundation/cockpit_permissions.dart';
import 'cockpit_worker_runtime_registry.dart';
import 'cockpit_worker_value_reader.dart';

/// What a declaration is made for: the launch a development target stands
/// for, from the workspace and the device down to the entrypoint and flavor.
///
/// It leaves out the registry's entrypoint digest, so an edit of the
/// entrypoint keeps the declaration, and the environment, so a case run of
/// the same launch starts from it the way a development launch does.
String cockpitMockDeclarationKey(CockpitWorkerTargetRegistration registration) {
  return jsonEncode(<Object?>[
    registration.workspaceId,
    registration.platform,
    registration.deviceId,
    registration.entrypoint,
    registration.flavor,
    registration.appId,
    registration.wdaUrl,
    registration.cdpUrl,
    registration.targetKind.name,
    registration.mode.name,
  ]);
}

/// The mock scenarios declared for development targets, by declaration key.
///
/// A declaration is the scenario a launch of its target starts with, before
/// the session changes anything. It outlives the session that made it and
/// lives in Cockpit's state directory rather than the repository, so nobody
/// else runs the application mocked by mistake.
final class CockpitMockDeclarationStore {
  CockpitMockDeclarationStore.memory() : _documents = _MemoryDocuments();

  CockpitMockDeclarationStore.file({
    required String path,
    required CockpitPermissionHardener permissionHardener,
    required CockpitDirectorySyncer directorySyncer,
  }) : _documents = _FileDocuments(
         path: path,
         permissionHardener: permissionHardener,
         directorySyncer: directorySyncer,
       );

  final _Documents _documents;

  /// The scenario declared for [key], or null when none is.
  Future<CockpitMockScenario?> scenarioOf(String key) => _documents.read(key);

  /// Declares [scenario] for [key], replacing what was declared before.
  Future<void> declare(String key, CockpitMockScenario scenario) =>
      _documents.write(key, scenario);

  /// Removes the declaration of [key].
  Future<void> withdraw(String key) => _documents.write(key, null);
}

abstract interface class _Documents {
  Future<CockpitMockScenario?> read(String key);

  Future<void> write(String key, CockpitMockScenario? scenario);
}

final class _MemoryDocuments implements _Documents {
  final Map<String, CockpitMockScenario> _scenarios =
      <String, CockpitMockScenario>{};

  @override
  Future<CockpitMockScenario?> read(String key) async => _scenarios[key];

  @override
  Future<void> write(String key, CockpitMockScenario? scenario) async {
    if (scenario == null) {
      _scenarios.remove(key);
    } else {
      _scenarios[key] = scenario;
    }
  }
}

final class _FileDocuments implements _Documents {
  _FileDocuments({
    required String path,
    required CockpitPermissionHardener permissionHardener,
    required CockpitDirectorySyncer directorySyncer,
  }) : path = p.normalize(p.absolute(path)),
       _store = CockpitLockedJsonStore<Map<String, CockpitMockScenario>>(
         path: path,
         codec: const _DeclarationsCodec(),
         createInitial: () => const <String, CockpitMockScenario>{},
         permissionHardener: permissionHardener,
         directorySyncer: directorySyncer,
       );

  final String path;
  final CockpitLockedJsonStore<Map<String, CockpitMockScenario>> _store;

  @override
  Future<CockpitMockScenario?> read(String key) async {
    // Reading what was never declared must not leave a file behind.
    if (!await File(path).exists()) return null;
    return (await _store.read())[key];
  }

  @override
  Future<void> write(String key, CockpitMockScenario? scenario) async {
    await _store.transact<void>((current) {
      final next = Map<String, CockpitMockScenario>.of(current);
      if (scenario == null) {
        next.remove(key);
      } else {
        next[key] = scenario;
      }
      return CockpitLockedJsonUpdate.write(next, null);
    });
  }
}

final class _DeclarationsCodec
    implements CockpitJsonCodec<Map<String, CockpitMockScenario>> {
  const _DeclarationsCodec();

  static const String schema = 'cockpit.mock.declarations/v1';

  @override
  Map<String, CockpitMockScenario> decode(Object? json) {
    final document = workerObject(json, r'$');
    workerKeys(
      document,
      const <String>{'schema', 'declarations'},
      r'$',
      required: const <String>{'schema', 'declarations'},
    );
    if (document['schema'] != schema) {
      throw FormatException(
        'Unsupported mock declaration schema "${document['schema']}".',
      );
    }
    final declarations = workerObject(
      document['declarations'],
      r'$.declarations',
    );
    return Map<String, CockpitMockScenario>.unmodifiable(
      <String, CockpitMockScenario>{
        for (final entry in declarations.entries)
          entry.key: CockpitMockScenario.fromJson(
            workerObject(entry.value, r'$.declarations.${entry.key}'),
            path: r'$.declarations.${entry.key}',
          ),
      },
    );
  }

  @override
  Object? encode(Map<String, CockpitMockScenario> value) => <String, Object?>{
    'schema': schema,
    'declarations': <String, Object?>{
      for (final entry in value.entries) entry.key: entry.value.toJson(),
    },
  };
}
