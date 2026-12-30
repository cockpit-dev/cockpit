import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/bridge/cockpit_web_remote_session_bridge_server.dart';
import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

void main() {
  test(
    'bridge hosts PUT/GET/OPTIONS /world/assets/<sha256> with CORS and cleans up on close',
    () async {
      final tempDir = await Directory.systemTemp.createTemp('cockpit-bridge-');
      File? createdAssetFile;
      final server = CockpitWebRemoteSessionBridgeServer(
        bindHost: '127.0.0.1',
        bindPort: 0,
        authToken: 'bridge-secret',
        artifactTempFileFactory: (basename) async {
          final file = File('${tempDir.path}/$basename');
          createdAssetFile = file;
          return file;
        },
      );
      await server.start();
      addTearDown(() async {
        await server.close();
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final bytes = List<int>.generate(256, (i) => i);
      final digest = sha256.convert(bytes).toString();
      final assetUri = server.baseUri.replace(path: '/world/assets/$digest');
      final client = HttpClient();
      addTearDown(() => client.close(force: true));

      // OPTIONS preflight
      final optReq = await client.openUrl('OPTIONS', assetUri);
      final optRes = await optReq.close();
      expect(optRes.statusCode, HttpStatus.noContent);
      expect(optRes.headers.value('access-control-allow-origin'), '*');
      await optRes.drain<void>();

      // PUT requires auth
      final unauthReq = await client.openUrl('PUT', assetUri);
      unauthReq.add(bytes);
      final unauthRes = await unauthReq.close();
      expect(unauthRes.statusCode, HttpStatus.unauthorized);
      await unauthRes.drain<void>();

      // PUT rejects digest mismatch
      final badDigestReq = await client.openUrl('PUT', assetUri);
      badDigestReq.headers.set('x-cockpit-token', 'bridge-secret');
      badDigestReq.add(<int>[1, 2, 3]);
      final badDigestRes = await badDigestReq.close();
      expect(badDigestRes.statusCode, HttpStatus.badRequest);
      final badBody = jsonDecode(await utf8.decoder.bind(badDigestRes).join());
      expect((badBody as Map)['error'], 'assetDigestMismatch');

      // Valid PUT succeeds with {sha256, bytes, totalBytes}
      final putReq = await client.openUrl('PUT', assetUri);
      putReq.headers.set('x-cockpit-token', 'bridge-secret');
      putReq.headers.contentType = ContentType('image', 'png');
      putReq.contentLength = bytes.length;
      putReq.add(bytes);
      final putRes = await putReq.close();
      expect(putRes.statusCode, HttpStatus.ok);
      expect(putRes.headers.value('access-control-allow-origin'), '*');
      final putBody =
          jsonDecode(await utf8.decoder.bind(putRes).join())
              as Map<Object?, Object?>;
      expect(putBody, <String, Object?>{
        'sha256': digest,
        'bytes': bytes.length,
        'totalBytes': bytes.length,
      });

      // GET serves content-addressed bytes without auth header (for Image.network)
      final getReq = await client.getUrl(assetUri);
      final getRes = await getReq.close();
      expect(getRes.statusCode, HttpStatus.ok);
      expect(getRes.headers.value('access-control-allow-origin'), '*');
      expect(getRes.headers.contentType?.mimeType, 'image/png');
      final fetched = await getRes.expand((chunk) => chunk).toList();
      expect(fetched, bytes);

      expect(createdAssetFile?.existsSync(), isTrue);
      await server.close();
      expect(createdAssetFile?.existsSync(), isFalse);
    },
  );

  test(
    'bridge returns 413 assetTotalLimitExceeded when combined assets exceed 32 MiB',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'cockpit-bridge-limit-',
      );
      final server = CockpitWebRemoteSessionBridgeServer(
        bindHost: '127.0.0.1',
        bindPort: 0,
        authToken: 'bridge-secret',
        artifactTempFileFactory: (basename) async =>
            File('${tempDir.path}/$basename'),
      );
      await server.start();
      addTearDown(() async {
        await server.close();
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final client = HttpClient();
      addTearDown(() => client.close(force: true));

      // Upload four distinct 8 MiB assets (total = 32 MiB).
      final eightMiB = 8 * 1024 * 1024;
      for (var i = 0; i < 4; i += 1) {
        final payload = List<int>.filled(eightMiB, i + 1);
        final digest = sha256.convert(payload).toString();
        final req = await client.openUrl(
          'PUT',
          server.baseUri.replace(path: '/world/assets/$digest'),
        );
        req.headers.set('x-cockpit-token', 'bridge-secret');
        req.contentLength = payload.length;
        req.add(payload);
        final res = await req.close();
        expect(res.statusCode, HttpStatus.ok);
        await res.drain<void>();
      }

      // The fifth asset pushes total over 32 MiB and must return assetTotalLimitExceeded.
      final extra = <int>[42];
      final extraDigest = sha256.convert(extra).toString();
      final overReq = await client.openUrl(
        'PUT',
        server.baseUri.replace(path: '/world/assets/$extraDigest'),
      );
      overReq.headers.set('x-cockpit-token', 'bridge-secret');
      overReq.contentLength = extra.length;
      overReq.add(extra);
      final overRes = await overReq.close();
      expect(overRes.statusCode, HttpStatus.requestEntityTooLarge);
      final overBody =
          jsonDecode(await utf8.decoder.bind(overRes).join())
              as Map<Object?, Object?>;
      expect(overBody['error'], 'assetTotalLimitExceeded');
    },
  );
}
