import 'dart:async';
import 'dart:io';

import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_cockpit/src/world/cockpit_world_restart_record.dart';
import 'package:test/test.dart';

final _worldA = CockpitWorld(
  world: 'alpha',
  http: <CockpitWorldHttpRule>[
    CockpitWorldHttpRule(id: 'health', path: '/health', status: 503),
  ],
);

final _worldB = CockpitWorld(
  world: 'beta',
  http: <CockpitWorldHttpRule>[
    CockpitWorldHttpRule(id: 'items', path: '/items', status: 200),
  ],
);

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('cockpit-world-record-');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('isolates state.json and assets under cockpit-world/<launchId>/', () {
    final record = CockpitWorldRestartRecord.open(
      launchId: 'session-a',
      directory: tempDir.path,
    )!;
    record.write(_worldA);

    final stateFile = File(
      '${tempDir.path}/cockpit-world/session-a/state.json',
    );
    expect(stateFile.existsSync(), isTrue);
    expect(
      record.assetsDirectory.path,
      '${tempDir.path}/cockpit-world/session-a/assets',
    );

    final reopened = CockpitWorldRestartRecord.open(
      launchId: 'session-a',
      directory: tempDir.path,
    )!;
    expect(reopened.exists, isTrue);
    expect(reopened.world, _worldA);
  });

  test(
    'preserves active sibling sessions and only prunes >24h directories',
    () {
      final staleDir = Directory('${tempDir.path}/cockpit-world/stale-session')
        ..createSync(recursive: true);
      File('${staleDir.path}/state.json').writeAsStringSync('{"world":null}');
      final staleTime = staleDir.statSync().modified;

      final activeDir = Directory(
        '${tempDir.path}/cockpit-world/active-session',
      )..createSync(recursive: true);
      final activeState = File('${activeDir.path}/state.json')
        ..writeAsStringSync('{"world":null}');
      activeState.setLastModifiedSync(staleTime.add(const Duration(hours: 10)));

      // Within 24h: neither sibling session is pruned.
      CockpitWorldRestartRecord.open(
        launchId: 'current-session',
        directory: tempDir.path,
        now: () => staleTime.add(const Duration(hours: 2)),
      );
      expect(activeDir.existsSync(), isTrue);
      expect(staleDir.existsSync(), isTrue);

      // Past 24h for staleDir, still within 24h for activeState.
      CockpitWorldRestartRecord.open(
        launchId: 'current-session',
        directory: tempDir.path,
        now: () => staleTime.add(const Duration(hours: 25)),
      );
      expect(staleDir.existsSync(), isFalse);
      expect(activeDir.existsSync(), isTrue);
    },
  );

  test(
    'empty directory falls back to systemTemp and never resolves to root',
    () {
      final record = CockpitWorldRestartRecord.open(
        launchId: 'empty-dir-check',
        directory: '',
      )!;
      expect(
        record.assetsDirectory.path,
        startsWith(Directory.systemTemp.path),
      );
      expect(record.assetsDirectory.path, isNot(startsWith('/cockpit-world')));
    },
  );

  test('rejects invalid and traversal launchIds', () {
    for (final invalid in <String>['', ' ', '.', '..', 'a/b', r'a\b', 'a b']) {
      expect(
        CockpitWorldRestartRecord.open(
          launchId: invalid,
          directory: tempDir.path,
        ),
        isNull,
        reason: 'launchId="$invalid"',
      );
    }
  });

  test('treats explicit null world as cleared and ignores corrupt JSON', () {
    final record = CockpitWorldRestartRecord.open(
      launchId: 'clear-test',
      directory: tempDir.path,
    )!;
    record.write(null);
    final cleared = CockpitWorldRestartRecord.open(
      launchId: 'clear-test',
      directory: tempDir.path,
    )!;
    expect(cleared.exists, isTrue);
    expect(cleared.world, isNull);

    File(
      '${tempDir.path}/cockpit-world/clear-test/state.json',
    ).writeAsStringSync('{corrupt');
    final corrupt = CockpitWorldRestartRecord.open(
      launchId: 'clear-test',
      directory: tempDir.path,
    )!;
    expect(corrupt.exists, isFalse);
    expect(corrupt.world, isNull);
  });

  test('restore(launchWorld: null) clears an active world', () async {
    final controller = CockpitWorldController(
      transports: <CockpitWorldTransport>[CockpitHttpWorldTransport()],
    );
    await controller.apply(_worldA);
    expect(controller.activeWorld, _worldA);

    await controller.restore(launchWorld: null);
    expect(controller.activeWorld, isNull);
    expect(controller.state.active, isFalse);
  });

  test('apply rejects unsupported transport layers loudly', () async {
    final controller = CockpitWorldController(
      transports: <CockpitWorldTransport>[CockpitHttpWorldTransport()],
    );
    final worldWithChannel = CockpitWorld(
      world: 'with-channel',
      channel: <CockpitWorldChannelRule>[
        CockpitWorldChannelRule(
          id: 'prefs',
          name: 'plugins.flutter.io/shared_preferences',
          method: 'getAll',
          result: const <String, Object?>{'ok': true},
        ),
      ],
    );

    await expectLater(
      controller.apply(worldWithChannel),
      throwsA(
        isA<CockpitUnsupportedWorldTransportException>().having(
          (e) => e.unsupportedTransports,
          'unsupportedTransports',
          const <String>{'channel'},
        ),
      ),
    );
    expect(controller.activeWorld, isNull);
  });

  test(
    'apply rejects missing assetSha256 and leaves active world intact',
    () async {
      final controller = CockpitWorldController(
        transports: <CockpitWorldTransport>[CockpitHttpWorldTransport()],
      );
      await controller.apply(_worldA);

      final missingAsset = 'a' * 64;
      final worldWithMissingAsset = CockpitWorld(
        world: 'missing-asset',
        http: <CockpitWorldHttpRule>[
          CockpitWorldHttpRule(
            id: 'img',
            path: '/cover.png',
            assetSha256: missingAsset,
          ),
        ],
      );

      await expectLater(
        controller.apply(worldWithMissingAsset),
        throwsA(
          isA<CockpitWorldAssetException>().having(
            (e) => e.code,
            'code',
            'assetMissing',
          ),
        ),
      );
      expect(controller.activeWorld, _worldA);

      final worldWithUnresolvedBodyFile = CockpitWorld(
        world: 'unresolved-body-file',
        http: <CockpitWorldHttpRule>[
          CockpitWorldHttpRule(
            id: 'img',
            path: '/cover.png',
            bodyFile: 'assets/cover.png',
          ),
        ],
      );
      await expectLater(
        controller.apply(worldWithUnresolvedBodyFile),
        throwsA(
          isA<CockpitWorldAssetException>().having(
            (e) => e.code,
            'code',
            'assetMissing',
          ),
        ),
      );
      expect(controller.activeWorld, _worldA);
    },
  );

  test(
    'restore rejects missing assetSha256 and bodyFile without assetSha256 loudly',
    () async {
      final controller = CockpitWorldController(
        transports: <CockpitWorldTransport>[CockpitHttpWorldTransport()],
      );
      final missingAsset = 'b' * 64;
      await expectLater(
        controller.restore(
          launchWorld: CockpitWorld(
            world: 'restore-missing-asset',
            http: <CockpitWorldHttpRule>[
              CockpitWorldHttpRule(
                id: 'img',
                path: '/cover.png',
                assetSha256: missingAsset,
              ),
            ],
          ),
        ),
        throwsA(
          isA<CockpitWorldAssetException>().having(
            (e) => e.code,
            'code',
            'assetMissing',
          ),
        ),
      );
      expect(controller.activeWorld, isNull);

      await expectLater(
        controller.restore(
          launchWorld: CockpitWorld(
            world: 'restore-unresolved-file',
            http: <CockpitWorldHttpRule>[
              CockpitWorldHttpRule(
                id: 'img',
                path: '/cover.png',
                bodyFile: 'assets/cover.png',
              ),
            ],
          ),
        ),
        throwsA(
          isA<CockpitWorldAssetException>().having(
            (e) => e.code,
            'code',
            'assetMissing',
          ),
        ),
      );
      expect(controller.activeWorld, isNull);
    },
  );

  test('failed restart record write leaves active world unchanged', () async {
    final blocker = File('${tempDir.path}/blocker')..writeAsStringSync('');
    final record = CockpitWorldRestartRecord.open(
      launchId: 'launch-1',
      directory: blocker.path,
    )!;
    final controller = CockpitWorldController(
      transports: <CockpitWorldTransport>[CockpitHttpWorldTransport()],
      restartRecord: record,
    );
    await controller.apply(_worldA, persist: false);

    await expectLater(
      controller.apply(_worldB),
      throwsA(isA<FileSystemException>()),
    );
    await expectLater(controller.clear(), throwsA(isA<FileSystemException>()));
    expect(controller.activeWorld, _worldA);
  });

  test(
    'writes and checks isolated bootstrapped sentinel per launchId',
    () async {
      final recordA = CockpitWorldRestartRecord.open(
        launchId: 'launch-a',
        directory: tempDir.path,
      )!;
      final recordB = CockpitWorldRestartRecord.open(
        launchId: 'launch-b',
        directory: tempDir.path,
      )!;

      expect(await recordA.hasBootstrappedSentinel(), isFalse);
      expect(await recordB.hasBootstrappedSentinel(), isFalse);

      await recordA.writeBootstrappedSentinel();

      expect(await recordA.hasBootstrappedSentinel(), isTrue);
      expect(await recordB.hasBootstrappedSentinel(), isFalse);
      expect(
        File(
          '${tempDir.path}/cockpit-world/launch-a/bootstrapped',
        ).existsSync(),
        isTrue,
      );
    },
  );

  test(
    'dispose isolates per-transport errors and rethrows first error after all dispose',
    () async {
      final events = <String>[];
      final firstError = StateError('transport-1 boom');
      final controller = CockpitWorldController(
        transports: <CockpitWorldTransport>[
          _StubWorldTransport(
            id: 't1',
            onDispose: () async {
              events.add('t1:dispose');
              throw firstError;
            },
          ),
          _StubWorldTransport(
            id: 't2',
            onDispose: () async {
              events.add('t2:dispose');
              throw ArgumentError('transport-2 boom');
            },
          ),
          _StubWorldTransport(
            id: 't3',
            onDispose: () async {
              events.add('t3:dispose');
            },
          ),
        ],
      );

      await expectLater(controller.dispose(), throwsA(same(firstError)));
      expect(events, const <String>['t1:dispose', 't2:dispose', 't3:dispose']);
      expect(controller.activeWorld, isNull);
    },
  );

  test(
    'dispose waits for in-flight operations and rejects subsequent calls',
    () async {
      final events = <String>[];
      final applyGate = Completer<void>();
      final t1 = _StubWorldTransport(
        id: 'http',
        onApply: (world) async {
          events.add('t1:apply:${world?.world}');
          await applyGate.future;
          events.add('t1:apply:done:${world?.world}');
        },
        onDispose: () async => events.add('t1:dispose'),
      );
      final t2 = _StubWorldTransport(
        id: 'http',
        onApply: (world) async => events.add('t2:apply:${world?.world}'),
        onDispose: () async => events.add('t2:dispose'),
      );
      final controller = CockpitWorldController(
        transports: <CockpitWorldTransport>[t1],
      );

      final applyFuture = controller.apply(_worldA, persist: false);
      final replaceFuture = controller.replaceTransport(t2);
      final disposeFuture = controller.dispose();

      // Subsequent operations reject immediately once dispose has started.
      await expectLater(
        controller.apply(_worldB, persist: false),
        throwsStateError,
      );
      await expectLater(controller.clear(persist: false), throwsStateError);
      await expectLater(controller.restore(), throwsStateError);
      await expectLater(
        controller.replaceTransport(_StubWorldTransport(id: 'other')),
        throwsStateError,
      );
      await expectLater(
        controller.unregisterTransport('http'),
        throwsStateError,
      );
      expect(
        () => controller.registerTransport(_StubWorldTransport(id: 'other')),
        throwsStateError,
      );

      expect(events, const <String>['t1:apply:alpha']);
      applyGate.complete();
      await Future.wait<void>(<Future<void>>[
        applyFuture,
        replaceFuture,
        disposeFuture,
      ]);

      expect(events, const <String>[
        't1:apply:alpha',
        't1:apply:done:alpha',
        't1:apply:null',
        't1:apply:done:null',
        't2:apply:alpha',
        't2:dispose',
      ]);
      expect(controller.activeWorld, isNull);
    },
  );

  test(
    'attachRestartRecord keeps previous record if attachDirectory throws',
    () async {
      CockpitWorldRestartRecord.open(
        launchId: 'launch-a',
        directory: tempDir.path,
      )!.write(_worldA);
      final recordA = CockpitWorldRestartRecord.open(
        launchId: 'launch-a',
        directory: tempDir.path,
      )!;
      final recordB = CockpitWorldRestartRecord.open(
        launchId: 'launch-b',
        directory: tempDir.path,
      )!;
      final diskBytes = List<int>.filled(12, 1);
      final memBytes = List<int>.filled(12, 2);
      final diskSha = await _sha256Hex(diskBytes);
      final memSha = await _sha256Hex(memBytes);
      recordB.assetsDirectory.createSync(recursive: true);
      File(
        '${recordB.assetsDirectory.path}/$diskSha',
      ).writeAsBytesSync(diskBytes);

      final assets = CockpitWorldAssetStore(
        maxAssetBytes: 16,
        maxTotalBytes: 20,
      );

      final controller = CockpitWorldController(
        transports: <CockpitWorldTransport>[CockpitHttpWorldTransport()],
        assets: assets,
        restartRecord: recordA,
      );
      await controller.restore();
      expect(controller.activeWorld, _worldA);

      // Upload pending in-memory asset after restore() so GC does not evict it.
      await assets.putBytes(memSha, memBytes);

      await expectLater(
        controller.attachRestartRecord(recordB),
        throwsA(
          isA<CockpitWorldAssetException>().having(
            (e) => e.code,
            'code',
            'assetTotalLimitExceeded',
          ),
        ),
      );

      // Subsequent persisted apply must still write to recordA, never recordB.
      await controller.apply(_worldB);
      final reopenedA = CockpitWorldRestartRecord.open(
        launchId: 'launch-a',
        directory: tempDir.path,
      )!;
      final reopenedB = CockpitWorldRestartRecord.open(
        launchId: 'launch-b',
        directory: tempDir.path,
      )!;
      expect(reopenedA.world, _worldB);
      expect(reopenedB.exists, isFalse);
    },
  );

  test(
    'attachRestartRecord serializes with concurrent apply in FIFO order',
    () async {
      CockpitWorldRestartRecord.open(
        launchId: 'launch-fifo',
        directory: tempDir.path,
      )!.write(_worldA);
      final record = CockpitWorldRestartRecord.open(
        launchId: 'launch-fifo',
        directory: tempDir.path,
      )!;

      final payload = 'abc'.codeUnits;
      const abcSha =
          'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
      final assets = CockpitWorldAssetStore();
      final pendingUpload = StreamController<List<int>>();
      final uploadFuture = assets.putStream(
        abcSha,
        pendingUpload.stream,
        contentLength: payload.length,
      );

      final events = <String>[];
      final controller = CockpitWorldController(
        transports: <CockpitWorldTransport>[
          _StubWorldTransport(
            id: 'http',
            onApply: (world) async => events.add('apply:${world?.world}'),
          ),
        ],
        assets: assets,
      );

      final attachFuture = controller.attachRestartRecord(record);
      final applyFuture = controller.apply(_worldB);
      expect(events, isEmpty);

      pendingUpload.add(payload);
      unawaited(pendingUpload.close());
      await Future.wait<Object?>(<Future<Object?>>[
        uploadFuture,
        attachFuture,
        applyFuture,
      ]);

      expect(events, const <String>['apply:alpha', 'apply:beta']);
      expect(controller.activeWorld, _worldB);
      final reopened = CockpitWorldRestartRecord.open(
        launchId: 'launch-fifo',
        directory: tempDir.path,
      )!;
      expect(reopened.world, _worldB);
    },
  );
}

Future<String> _sha256Hex(List<int> bytes) async {
  final process = await Process.start('openssl', const <String>[
    'dgst',
    '-sha256',
    '-hex',
  ]);
  final stdoutFuture = process.stdout
      .transform(const SystemEncoding().decoder)
      .join();
  process.stdin.add(bytes);
  await process.stdin.close();
  final exitCode = await process.exitCode;
  final out = (await stdoutFuture).trim();
  if (exitCode != 0) {
    throw StateError('openssl failed ($exitCode): $out');
  }
  return out.split(' ').last.trim().toLowerCase();
}

final class _StubWorldTransport implements CockpitWorldTransport {
  _StubWorldTransport({required this.id, this.onApply, this.onDispose});

  @override
  final String id;
  final Future<void> Function(CockpitWorld? world)? onApply;
  final Future<void> Function()? onDispose;

  @override
  List<CockpitWorldRuleState> get ruleStates => const <CockpitWorldRuleState>[];

  @override
  int get unmatchedCount => 0;

  @override
  Future<void> apply(CockpitWorld? world, CockpitWorldAssetStore assets) =>
      onApply?.call(world) ?? Future<void>.value();

  @override
  Future<void> dispose() => onDispose?.call() ?? Future<void>.value();
}
