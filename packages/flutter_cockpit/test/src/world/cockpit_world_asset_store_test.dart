import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:test/test.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('cockpit-asset-store-');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test(
    'verifies SHA-256 against FIPS 180-4 vectors and rejects mismatches',
    () async {
      final store = CockpitWorldAssetStore(directory: tempDir);
      const emptySha =
          'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';
      const abcSha =
          'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
      // Two-block (>64 byte) standard NIST vector:
      // "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"
      const multiBlockSha =
          '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1';

      expect(await store.putBytes(emptySha, const <int>[]), 0);
      expect(await store.putBytes(abcSha, utf8.encode('abc')), 3);
      expect(
        await store.putBytes(
          multiBlockSha,
          utf8.encode(
            'abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq',
          ),
        ),
        56,
      );
      expect(await store.readBytes(abcSha), utf8.encode('abc'));
      expect(store.contains(multiBlockSha), isTrue);

      await expectLater(
        store.putBytes(abcSha, utf8.encode('abd')),
        throwsA(
          isA<CockpitWorldAssetException>().having(
            (e) => e.code,
            'code',
            'assetDigestMismatch',
          ),
        ),
      );
      // No temp files remain after a rejected upload.
      final names = tempDir
          .listSync()
          .map((e) => e.uri.pathSegments.last)
          .toList();
      expect(names.any((name) => name.contains('.tmp')), isFalse);
    },
  );

  test(
    'enforces single-asset and total-world caps without double counting',
    () async {
      final store = CockpitWorldAssetStore(
        directory: tempDir,
        maxAssetBytes: 16,
        maxTotalBytes: 24,
        maxMemoryCacheBytes: 16,
      );
      final payload12 = Uint8List.fromList(List<int>.filled(12, 1));
      final payload12Alt = Uint8List.fromList(List<int>.filled(12, 2));
      final payload17 = Uint8List.fromList(List<int>.filled(17, 3));
      final sha12 = await _sha256WithOpensslOrFallback(payload12);
      final sha12Alt = await _sha256WithOpensslOrFallback(payload12Alt);
      final sha17 = await _sha256WithOpensslOrFallback(payload17);

      await store.putBytes(sha12, payload12);
      // Replacing the same digest must not double-count.
      await store.putBytes(sha12, payload12);
      expect(store.totalBytes, 12);

      await store.putBytes(sha12Alt, payload12Alt);
      expect(store.totalBytes, 24);

      // Exceeds single-asset cap.
      await expectLater(
        store.putBytes(sha17, payload17),
        throwsA(
          isA<CockpitWorldAssetException>().having(
            (e) => e.code,
            'code',
            'assetTooLarge',
          ),
        ),
      );

      // Exceeds total-world cap.
      final payload4 = Uint8List.fromList(List<int>.filled(4, 9));
      final sha4 = await _sha256WithOpensslOrFallback(payload4);
      await expectLater(
        store.putBytes(sha4, payload4),
        throwsA(
          isA<CockpitWorldAssetException>().having(
            (e) => e.code,
            'code',
            'assetTotalLimitExceeded',
          ),
        ),
      );
    },
  );

  test(
    'bounds disk-mode memory cache to 8 MiB LRU and retains on disk',
    () async {
      const fourMib = 4 * 1024 * 1024;
      final store = CockpitWorldAssetStore(directory: tempDir);
      final a = Uint8List(fourMib)..fillRange(0, fourMib, 1);
      final b = Uint8List(fourMib)..fillRange(0, fourMib, 2);
      final c = Uint8List(fourMib)..fillRange(0, fourMib, 3);
      final shaA = await _sha256WithOpensslOrFallback(a);
      final shaB = await _sha256WithOpensslOrFallback(b);
      final shaC = await _sha256WithOpensslOrFallback(c);

      await store.putBytes(shaA, a);
      await store.putBytes(shaB, b);
      expect(store.memoryCacheBytes, 8 * 1024 * 1024);

      // Adding C evicts A from memory LRU while keeping all 12 MiB on disk.
      await store.putBytes(shaC, c);
      expect(store.totalBytes, 12 * 1024 * 1024);
      expect(store.memoryCacheBytes, lessThanOrEqualTo(8 * 1024 * 1024));

      // A is still readable from disk.
      expect((await store.readBytes(shaA)).first, 1);
      expect(store.memoryCacheBytes, lessThanOrEqualTo(8 * 1024 * 1024));
    },
  );

  test('supports pure in-memory storage and retainOnly GC', () async {
    final store = CockpitWorldAssetStore();
    final a = utf8.encode('alpha');
    final b = utf8.encode('beta');
    final shaA = await _sha256WithOpensslOrFallback(a);
    final shaB = await _sha256WithOpensslOrFallback(b);

    await store.putBytes(shaA, a);
    await store.putBytes(shaB, b);
    expect(store.totalBytes, 9);

    await store.retainOnly(<String>{shaB});
    expect(store.contains(shaA), isFalse);
    expect(store.contains(shaB), isTrue);
    expect(store.totalBytes, 4);
    expect(await store.readBytes(shaB), b);

    await expectLater(
      store.readBytes(shaA),
      throwsA(
        isA<CockpitWorldAssetException>().having(
          (e) => e.code,
          'code',
          'assetMissing',
        ),
      ),
    );
  });

  test(
    'retainOnly removes unreferenced disk assets and stray temp files',
    () async {
      final store = CockpitWorldAssetStore(directory: tempDir);
      final a = utf8.encode('keep');
      final b = utf8.encode('drop');
      final shaA = await _sha256WithOpensslOrFallback(a);
      final shaB = await _sha256WithOpensslOrFallback(b);

      await store.putBytes(shaA, a);
      await store.putBytes(shaB, b);
      File('${tempDir.path}/stray.tmp.99').writeAsStringSync('garbage');

      await store.retainOnly(<String>{shaA});
      expect(File('${tempDir.path}/$shaA').existsSync(), isTrue);
      expect(File('${tempDir.path}/$shaB').existsSync(), isFalse);
      expect(File('${tempDir.path}/stray.tmp.99').existsSync(), isFalse);
      expect(store.totalBytes, 4);
    },
  );

  test(
    'serializes concurrent putStream and retainOnly to preserve total cap',
    () async {
      final store = CockpitWorldAssetStore(
        directory: tempDir,
        maxAssetBytes: 16,
        maxTotalBytes: 20,
      );
      final a = Uint8List.fromList(List<int>.filled(12, 1));
      final b = Uint8List.fromList(List<int>.filled(12, 2));
      final shaA = await _sha256WithOpensslOrFallback(a);
      final shaB = await _sha256WithOpensslOrFallback(b);

      final ctrlA = StreamController<List<int>>();
      final ctrlB = StreamController<List<int>>();

      final uploadA = store.putStream(shaA, ctrlA.stream, contentLength: 12);
      final uploadB = store.putStream(shaB, ctrlB.stream, contentLength: 12);
      final gc = store.retainOnly(<String>{shaA});

      ctrlA.add(a);
      unawaited(ctrlA.close());
      ctrlB.add(b);
      unawaited(ctrlB.close());

      expect(await uploadA, 12);
      await expectLater(
        uploadB,
        throwsA(
          isA<CockpitWorldAssetException>().having(
            (e) => e.code,
            'code',
            'assetTotalLimitExceeded',
          ),
        ),
      );
      await gc;
      expect(store.contains(shaA), isTrue);
      expect(store.contains(shaB), isFalse);
      expect(store.totalBytes, 12);
    },
  );

  test(
    'attachDirectory serializes with concurrent putStream without losing assets',
    () async {
      final store = CockpitWorldAssetStore(
        maxAssetBytes: 16,
        maxTotalBytes: 32,
      );
      final payload = Uint8List.fromList(utf8.encode('queued-asset'));
      final digest = await _sha256WithOpensslOrFallback(payload);
      final ctrl = StreamController<List<int>>();

      final upload = store.putStream(
        digest,
        ctrl.stream,
        contentLength: payload.length,
      );
      final attach = store.attachDirectory(tempDir);

      ctrl.add(payload);
      unawaited(ctrl.close());

      expect(await upload, payload.length);
      await attach;
      expect(File('${tempDir.path}/$digest').existsSync(), isTrue);
      expect(await store.readBytes(digest), payload);
      expect(store.totalBytes, payload.length);
    },
  );

  test(
    'attachDirectory rejects oversized pending assets without mutating state',
    () async {
      final diskPayload = Uint8List.fromList(List<int>.filled(12, 1));
      final memPayload = Uint8List.fromList(List<int>.filled(12, 2));
      final diskSha = await _sha256WithOpensslOrFallback(diskPayload);
      final memSha = await _sha256WithOpensslOrFallback(memPayload);
      File('${tempDir.path}/$diskSha').writeAsBytesSync(diskPayload);

      final store = CockpitWorldAssetStore(
        maxAssetBytes: 16,
        maxTotalBytes: 20,
      );
      await store.putBytes(memSha, memPayload);

      await expectLater(
        store.attachDirectory(tempDir),
        throwsA(
          isA<CockpitWorldAssetException>().having(
            (e) => e.code,
            'code',
            'assetTotalLimitExceeded',
          ),
        ),
      );
      expect(store.directory, isNull);
      expect(store.contains(memSha), isTrue);
      expect(await store.readBytes(memSha), memPayload);
      expect(store.totalBytes, 12);
      expect(File('${tempDir.path}/$memSha').existsSync(), isFalse);
    },
  );

  test(
    'readBytes serializes with clear without resurrecting bytes or throwing PathNotFoundException',
    () async {
      final payload = Uint8List.fromList(utf8.encode('cached-asset'));
      final digest = await _sha256WithOpensslOrFallback(payload);

      // Seed disk then reopen with a cold LRU cache.
      final seed = CockpitWorldAssetStore(directory: tempDir);
      await seed.putBytes(digest, payload);
      final store1 = CockpitWorldAssetStore(directory: tempDir);
      expect(store1.memoryCacheBytes, 0);

      final readFirst = store1.readBytes(digest);
      final clearAfter = store1.clear();
      expect(await readFirst, payload);
      await clearAfter;
      expect(store1.memoryCacheBytes, 0);
      expect(store1.totalBytes, 0);
      expect(store1.contains(digest), isFalse);
      await expectLater(
        store1.readBytes(digest),
        throwsA(
          isA<CockpitWorldAssetException>().having(
            (e) => e.code,
            'code',
            'assetMissing',
          ),
        ),
      );

      // Reverse order: clear queued before cold readBytes yields assetMissing.
      await seed.putBytes(digest, payload);
      final store2 = CockpitWorldAssetStore(directory: tempDir);
      expect(store2.memoryCacheBytes, 0);

      final clearFirst = store2.clear();
      final readAfter = store2.readBytes(digest);
      await clearFirst;
      await expectLater(
        readAfter,
        throwsA(
          isA<CockpitWorldAssetException>().having(
            (e) => e.code,
            'code',
            'assetMissing',
          ),
        ),
      );
      expect(store2.memoryCacheBytes, 0);
      expect(store2.totalBytes, 0);
      expect(store2.contains(digest), isFalse);
    },
  );
}

Future<String> _sha256WithOpensslOrFallback(List<int> bytes) async {
  final process = await Process.start('openssl', const <String>[
    'dgst',
    '-sha256',
    '-hex',
  ]);
  final stdoutFuture = utf8.decoder.bind(process.stdout).join();
  process.stdin.add(bytes);
  await process.stdin.close();
  final exitCode = await process.exitCode;
  final out = (await stdoutFuture).trim();
  if (exitCode != 0) {
    throw StateError('openssl failed ($exitCode): $out');
  }
  return out.split(' ').last.trim().toLowerCase();
}
