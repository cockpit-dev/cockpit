import 'dart:convert';
import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;

import '../foundation/cockpit_locked_json_store.dart';
import '../foundation/cockpit_permissions.dart';
import '../foundation/cockpit_world_document.dart';
import '../foundation/cockpit_workspace_file_sandbox.dart';
import 'cockpit_worker_runtime_registry.dart';
import 'cockpit_worker_value_reader.dart';

/// Identifies the launch configuration a world declaration applies to,
/// omitting entrypoint digest and environment so edits and case runs share the
/// same baseline world as development launches.
String cockpitWorldDeclarationKey(
  CockpitWorkerTargetRegistration registration,
) {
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

/// Persists declared `cockpit.world/v1` baseline worlds per target key in
/// Cockpit's state directory (`world-declarations.json`).
final class CockpitWorldDeclarationStore {
  CockpitWorldDeclarationStore.memory() : _documents = _MemoryDocuments();

  CockpitWorldDeclarationStore.file({
    required String path,
    required CockpitPermissionHardener permissionHardener,
    required CockpitDirectorySyncer directorySyncer,
  }) : _documents = _FileDocuments(
         path: path,
         permissionHardener: permissionHardener,
         directorySyncer: directorySyncer,
       );

  final _Documents _documents;

  /// Returns the world declared for [key], or null when none is declared.
  Future<CockpitWorld?> worldOf(String key) => _documents.read(key);

  /// Declares [world] for [key], replacing any previous declaration.
  Future<void> declare(String key, CockpitWorld world) =>
      _documents.write(key, world);

  /// Removes the declaration for [key].
  Future<void> withdraw(String key) => _documents.write(key, null);

  /// Reads the world declared for [registration] and resolves any referenced
  /// `bodyFile` assets through a sandbox rooted at [workspaceRoot].
  Future<CockpitDecodedWorldDocument?> resolveForTarget({
    required String workspaceRoot,
    required CockpitWorkerTargetRegistration registration,
  }) async {
    final declared = await worldOf(cockpitWorldDeclarationKey(registration));
    if (declared == null) return null;
    if (!declared.http.any((rule) => rule.bodyFile != null)) {
      return CockpitDecodedWorldDocument(world: declared);
    }
    return cockpitResolveWorldAssets(
      declared,
      sandbox: CockpitWorkspaceFileSandbox(workspaceRoot),
    );
  }
}

abstract interface class _Documents {
  Future<CockpitWorld?> read(String key);

  Future<void> write(String key, CockpitWorld? world);
}

final class _MemoryDocuments implements _Documents {
  final Map<String, CockpitWorld> _worlds = <String, CockpitWorld>{};

  @override
  Future<CockpitWorld?> read(String key) async => _worlds[key];

  @override
  Future<void> write(String key, CockpitWorld? world) async {
    if (world == null) {
      _worlds.remove(key);
    } else {
      _worlds[key] = world;
    }
  }
}

final class _FileDocuments implements _Documents {
  _FileDocuments({
    required String path,
    required CockpitPermissionHardener permissionHardener,
    required CockpitDirectorySyncer directorySyncer,
  }) : path = p.normalize(p.absolute(path)),
       _store = CockpitLockedJsonStore<Map<String, CockpitWorld>>(
         path: path,
         codec: const _DeclarationsCodec(),
         createInitial: () => const <String, CockpitWorld>{},
         permissionHardener: permissionHardener,
         directorySyncer: directorySyncer,
       );

  final String path;
  final CockpitLockedJsonStore<Map<String, CockpitWorld>> _store;

  @override
  Future<CockpitWorld?> read(String key) async {
    // Reading what was never declared must not leave a file behind.
    if (!await File(path).exists()) return null;
    return (await _store.read())[key];
  }

  @override
  Future<void> write(String key, CockpitWorld? world) async {
    await _store.transact<void>((current) {
      final next = Map<String, CockpitWorld>.of(current);
      if (world == null) {
        next.remove(key);
      } else {
        next[key] = world;
      }
      return CockpitLockedJsonUpdate.write(next, null);
    });
  }
}

final class _DeclarationsCodec
    implements CockpitJsonCodec<Map<String, CockpitWorld>> {
  const _DeclarationsCodec();

  static const String schema = 'cockpit.world.declarations/v1';

  @override
  Map<String, CockpitWorld> decode(Object? json) {
    final document = workerObject(json, r'$');
    workerKeys(
      document,
      const <String>{'schema', 'declarations'},
      r'$',
      required: const <String>{'schema', 'declarations'},
    );
    if (document['schema'] != schema) {
      throw FormatException(
        'Unsupported world declaration schema "${document['schema']}".',
      );
    }
    final declarations = workerObject(
      document['declarations'],
      r'$.declarations',
    );
    return Map<String, CockpitWorld>.unmodifiable(<String, CockpitWorld>{
      for (final entry in declarations.entries)
        entry.key: CockpitWorld.fromJson(
          workerObject(entry.value, '\$.declarations.${entry.key}'),
          path: '\$.declarations.${entry.key}',
        ),
    });
  }

  @override
  Object? encode(Map<String, CockpitWorld> value) => <String, Object?>{
    'schema': schema,
    'declarations': <String, Object?>{
      for (final entry in value.entries) entry.key: entry.value.toJson(),
    },
  };
}
