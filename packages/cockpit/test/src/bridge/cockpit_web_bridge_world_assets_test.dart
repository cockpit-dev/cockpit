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

      // Valid PUT succeeds
      final putReq = await client.openUrl('PUT', assetUri);
      putReq.headers.set('x-cockpit-token', 'bridge-secret');
      putReq.headers.contentType = ContentType('image', 'png');
      putReq.contentLength = bytes.length;
      putReq.add(bytes);
      final putRes = await putReq.close();
      expect(putRes.statusCode, HttpStatus.ok);
      expect(putRes.headers.value('access-control-allow-origin'), '*');
      await putRes.drain<void>();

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
}
