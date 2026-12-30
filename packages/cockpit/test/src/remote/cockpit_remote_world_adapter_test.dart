import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/foundation/cockpit_world_document.dart';
import 'package:cockpit/src/remote/cockpit_remote_session_client.dart';
import 'package:cockpit/src/remote/cockpit_remote_world_adapter.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test('uploads assets before apply and uses persist=false', () async {
    final root = await Directory.systemTemp.createTemp('cockpit-remote-world-');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() async {
      await server.close(force: true);
      await root.delete(recursive: true);
    });

    final sequence = <String>[];
    final assetBytes = <int>[10, 20, 30, 40];
    final assetDigest = sha256.convert(assetBytes).toString();
    final assetFile = File(p.join(root.path, 'cover.bin'))
      ..writeAsBytesSync(assetBytes);

    server.listen((request) async {
      final token = request.headers.value('x-cockpit-token');
      expect(token, 'secret-token');
      sequence.add('${request.method} ${request.uri}');
      if (request.method == 'PUT') {
        final received = await request.expand((chunk) => chunk).toList();
        expect(received, assetBytes);
        request.response.statusCode = 204;
      } else if (request.uri.path == '/world/status') {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode(
            const CockpitWorldState(
              active: true,
              world: 'asset-world',
              rules: <CockpitWorldRuleState>[
                CockpitWorldRuleState(id: 'cover', transport: 'http', hits: 2),
              ],
            ).toJson(),
          ),
        );
      } else {
        await utf8.decoder.bind(request).join();
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode(
            const CockpitWorldResult(
              changed: true,
              state: CockpitWorldState(active: true, world: 'asset-world'),
            ).toJson(),
          ),
        );
      }
      await request.response.close();
    });

    final adapter = CockpitRemoteWorldAdapter(
      client: CockpitRemoteSessionClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
        authToken: 'secret-token',
      ),
      declaredWorld: () async => null,
    );
    final world = CockpitWorld(
      world: 'asset-world',
      http: <CockpitWorldHttpRule>[
        CockpitWorldHttpRule(
          id: 'cover',
          path: '/cover.bin',
          bodyFile: 'cover.bin',
          assetSha256: assetDigest,
        ),
      ],
    );

    final applied = await adapter.apply(
      world,
      assets: <CockpitWorldAssetUpload>[
        CockpitWorldAssetUpload(
          sha256: assetDigest,
          file: assetFile,
          contentType: 'application/octet-stream',
          byteLength: assetBytes.length,
          relativePath: 'cover.bin',
        ),
      ],
      timeout: const Duration(seconds: 5),
    );
    expect(applied.changed, isTrue);
    final state = await adapter.readStatus(timeout: const Duration(seconds: 5));
    expect(state.rules.single.hits, 2);
    await adapter.restore(timeout: const Duration(seconds: 5));

    expect(sequence, <String>[
      'PUT /world/assets/$assetDigest',
      'POST /world/apply?persist=false',
      'GET /world/status',
      'POST /world/clear?persist=false',
    ]);
  });
}
