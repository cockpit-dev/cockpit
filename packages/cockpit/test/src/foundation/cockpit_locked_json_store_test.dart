import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/foundation/cockpit_locked_json_store.dart';
import 'package:cockpit/src/foundation/cockpit_permissions.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory temporary;
  late String root;

  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('cockpit-readonly-');
    root = await temporary.resolveSymbolicLinks();
  });

  tearDown(() async {
    if (await temporary.exists()) await temporary.delete(recursive: true);
  });

  test(
    'readOnly performs zero filesystem creation when parent and files are missing',
    () async {
      final targetPath = p.join(root, 'nested', 'state.json');
      final hardener = _CountingPermissionHardener();
      final syncer = _CountingDirectorySyncer();
      final store = _store(targetPath, hardener: hardener, syncer: syncer);

      final value = await store.readOnly((current) => current + 1);

      expect(value, 1);
      expect(await Directory(p.dirname(targetPath)).exists(), isFalse);
      expect(await File(targetPath).exists(), isFalse);
      expect(await File('$targetPath.lock').exists(), isFalse);
      expect(hardener.calls, 0);
      expect(syncer.calls, 0);
    },
  );

  test(
    'readOnly performs zero writes, mtime changes, hardening, syncs, or temp cleanup',
    () async {
      final targetPath = p.join(root, 'state.json');
      final hardener = _CountingPermissionHardener();
      final syncer = _CountingDirectorySyncer();
      final store = _store(targetPath, hardener: hardener, syncer: syncer);
      await store.transact(
        (value) => CockpitLockedJsonUpdate.write(value + 7, null),
      );
      final staleTemp = await File(
        p.join(
          root,
          '.state.json.123.${List<String>.filled(24, 'c').join()}.tmp',
        ),
      ).writeAsString('partial');
      final targetStatBefore = await File(targetPath).stat();
      final lockStatBefore = await File('$targetPath.lock').stat();
      final hardenerBefore = hardener.calls;
      final syncerBefore = syncer.calls;

      await Future<void>.delayed(const Duration(milliseconds: 20));
      final value = await store.readOnly((current) => current);

      expect(value, 7);
      expect(await staleTemp.exists(), isTrue);
      expect(
        (await File(targetPath).stat()).modified,
        targetStatBefore.modified,
      );
      expect(
        (await File('$targetPath.lock').stat()).modified,
        lockStatBefore.modified,
      );
      expect(hardener.calls, hardenerBefore);
      expect(syncer.calls, syncerBefore);
    },
  );

  test(
    'readOnly blocks behind an exclusive writer lock and succeeds after release',
    () async {
      final targetPath = p.join(root, 'state.json');
      final store = _store(targetPath);
      await store.transact(
        (value) => CockpitLockedJsonUpdate.write(value + 1, null),
      );
      final script = await File(
        p.join(root, 'hold_exclusive.dart'),
      ).writeAsString(_exclusiveHolderSource);
      final holder = await Process.start(Platform.resolvedExecutable, <String>[
        script.path,
        '$targetPath.lock',
      ]);
      addTearDown(() => holder.kill());
      final lines = holder.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter());
      expect(await lines.first.timeout(const Duration(seconds: 5)), 'ready');

      var completed = false;
      final readFuture = store
          .readOnly((current) => current)
          .whenComplete(() => completed = true);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(completed, isFalse);

      holder.stdin.writeln('release');
      await holder.stdin.close();
      expect(await readFuture, 1);
      expect(await holder.exitCode, 0);
    },
  );

  test('readOnly shares the lock concurrently across OS processes', () async {
    final targetPath = p.join(root, 'state.json');
    final store = _store(targetPath);
    await store.transact(
      (value) => CockpitLockedJsonUpdate.write(value + 42, null),
    );
    final script = await File(
      p.join(root, 'hold_shared.dart'),
    ).writeAsString(_sharedHolderSource);
    final holder = await Process.start(Platform.resolvedExecutable, <String>[
      script.path,
      '$targetPath.lock',
    ]);
    addTearDown(() => holder.kill());
    final lines = holder.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter());
    expect(await lines.first.timeout(const Duration(seconds: 5)), 'ready');

    // While another process holds FileLock.blockingShared, our readOnly
    // must complete immediately without blocking.
    final value = await store
        .readOnly((current) => current)
        .timeout(const Duration(seconds: 2));
    expect(value, 42);

    holder.stdin.writeln('release');
    await holder.stdin.close();
    expect(await holder.exitCode, 0);
  });

  test(
    'serializes concurrent in-process readOnly and transact calls',
    () async {
      final targetPath = p.join(root, 'state.json');
      final store = _store(targetPath);
      final reads = <int>[];
      await Future.wait(<Future<void>>[
        for (var index = 0; index < 20; index += 1)
          store.transact(
            (value) async => CockpitLockedJsonUpdate.write(value + 1, null),
          ),
        for (var index = 0; index < 20; index += 1)
          store.readOnly((value) => reads.add(value)),
      ]);

      expect(await store.readOnly((current) => current), 20);
      expect(reads, hasLength(20));
      expect(reads.every((value) => value >= 0 && value <= 20), isTrue);
    },
  );

  test('readOnly reports corrupt and oversized JSON documents', () async {
    final targetPath = p.join(root, 'state.json');
    final store = _store(targetPath, maximumBytes: 32);
    await File(targetPath).writeAsString('{corrupt');

    await expectLater(
      store.readOnly((current) => current),
      throwsA(
        isA<CockpitStorageException>().having(
          (error) => error.code,
          'code',
          'storageCorrupt',
        ),
      ),
    );

    await File(targetPath).writeAsString(List<String>.filled(40, 'x').join());
    await expectLater(
      store.readOnly((current) => current),
      throwsA(
        isA<CockpitStorageException>().having(
          (error) => error.code,
          'code',
          'storageTooLarge',
        ),
      ),
    );
  });
}

CockpitLockedJsonStore<int> _store(
  String path, {
  CockpitPermissionHardener? hardener,
  CockpitDirectorySyncer? syncer,
  int maximumBytes = 1024 * 1024,
}) => CockpitLockedJsonStore<int>(
  path: path,
  codec: const _CounterCodec(),
  createInitial: () => 0,
  permissionHardener: hardener ?? _CountingPermissionHardener(),
  directorySyncer: syncer ?? _CountingDirectorySyncer(),
  maximumBytes: maximumBytes,
);

final class _CounterCodec implements CockpitJsonCodec<int> {
  const _CounterCodec();

  @override
  int decode(Object? json) {
    if (json is! Map<Object?, Object?> || json['value'] is! int) {
      throw const FormatException('Invalid counter document.');
    }
    return json['value']! as int;
  }

  @override
  Object? encode(int value) => <String, Object?>{'value': value};
}

final class _CountingPermissionHardener implements CockpitPermissionHardener {
  int calls = 0;

  @override
  CockpitPermissionPolicy get policy => CockpitPermissionPolicy.posixOwnerOnly;

  @override
  Future<void> hardenDirectory(Directory directory) async {
    calls += 1;
  }

  @override
  Future<void> hardenFile(File file) async {
    calls += 1;
  }
}

final class _CountingDirectorySyncer implements CockpitDirectorySyncer {
  int calls = 0;

  @override
  Future<void> sync(String directoryPath) async {
    calls += 1;
  }
}

const String _exclusiveHolderSource = r'''
import 'dart:io';

Future<void> main(List<String> arguments) async {
  final lock = await File(arguments[0]).open(mode: FileMode.append);
  await lock.lock(FileLock.blockingExclusive);
  stdout.writeln('ready');
  await stdin.first;
  await lock.unlock();
  await lock.close();
}
''';

const String _sharedHolderSource = r'''
import 'dart:io';

Future<void> main(List<String> arguments) async {
  final lock = await File(arguments[0]).open(mode: FileMode.read);
  await lock.lock(FileLock.blockingShared);
  stdout.writeln('ready');
  await stdin.first;
  await lock.unlock();
  await lock.close();
}
''';
