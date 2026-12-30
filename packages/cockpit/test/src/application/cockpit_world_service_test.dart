import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/application/cockpit_app_handle.dart';
import 'package:cockpit/src/application/cockpit_world_service.dart';
import 'package:cockpit/src/foundation/cockpit_world_document.dart';
import 'package:cockpit/src/session/cockpit_remote_session_handle.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test(
    'CockpitWorldService forwards authToken and uploads assets before apply',
    () async {
      final root = await Directory.systemTemp.createTemp('cockpit-world-svc-');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
        await root.delete(recursive: true);
      });

      final requests = <String>[];
      final assetBytes = utf8.encode('binary-png');
      final digest = sha256.convert(assetBytes).toString();
      final file = File(p.join(root.path, 'img.png'))
        ..writeAsBytesSync(assetBytes);

      server.listen((request) async {
        expect(request.headers.value('x-cockpit-token'), 'tok-123');
        requests.add('${request.method} ${request.uri}');
        await request.drain<void>();
        request.response.headers.contentType = ContentType.json;
        if (request.method == 'PUT') {
          request.response.statusCode = 200;
          request.response.write('{"sha256":"$digest"}');
        } else if (request.uri.path == '/world/status') {
          request.response.write(
            jsonEncode(CockpitWorldState.inactive.toJson()),
          );
        } else {
          request.response.write(
            jsonEncode(
              const CockpitWorldResult(
                changed: true,
                state: CockpitWorldState(active: true, world: 'demo'),
              ).toJson(),
            ),
          );
        }
        await request.response.close();
      });

      final service = CockpitWorldService();
      final app = CockpitAppHandle(
        appId: 'app-1',
        projectDir: root.path,
        target: 'cockpit/main.dart',
        platform: 'macos',
        deviceId: 'macos',
        baseUrl: 'http://127.0.0.1:${server.port}',
        mode: CockpitAppMode.automation,
        launchedAt: DateTime.utc(2026),
        remoteSession: CockpitRemoteSessionHandle(
          platform: 'macos',
          projectDir: root.path,
          target: 'cockpit/main.dart',
          deviceId: 'macos',
          appId: 'app-1',
          host: '127.0.0.1',
          baseUrl: 'http://127.0.0.1:${server.port}',
          hostPort: server.port,
          devicePort: server.port,
          launchedAt: DateTime.utc(2026),
          authToken: 'tok-123',
        ),
      );
      final world = CockpitWorld(
        world: 'demo',
        http: <CockpitWorldHttpRule>[
          CockpitWorldHttpRule(
            id: 'img',
            path: '/img.png',
            bodyFile: 'img.png',
            assetSha256: digest,
          ),
        ],
      );

      await service.apply(
        CockpitWorldApplyRequest(
          app: app,
          world: world,
          assets: <CockpitWorldAssetUpload>[
            CockpitWorldAssetUpload(
              sha256: digest,
              file: file,
              contentType: 'image/png',
              byteLength: assetBytes.length,
              relativePath: 'img.png',
            ),
          ],
          timeout: const Duration(seconds: 5),
        ),
      );
      await service.status(
        CockpitWorldStatusRequest(
          app: app,
          timeout: const Duration(seconds: 5),
        ),
      );
      await service.clear(
        CockpitWorldClearRequest(app: app, timeout: const Duration(seconds: 5)),
      );

      expect(requests, <String>[
        'PUT /world/assets/$digest',
        'POST /world/apply',
        'GET /world/status',
        'POST /world/clear',
      ]);
    },
  );
}
