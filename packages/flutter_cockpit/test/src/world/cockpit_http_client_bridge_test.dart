import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:flutter_cockpit/src/world/cockpit_http_client_bridge.dart';
import 'package:flutter_cockpit/src/world/cockpit_http_world_transport.dart';
import 'package:flutter_cockpit/src/world/cockpit_world_asset_store.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

void main() {
  test('returns null when inactive or unmatched under passthrough', () async {
    final transport = CockpitHttpWorldTransport();
    final assets = CockpitWorldAssetStore();
    final bridge = CockpitWorldHttpClientBridge(transport: transport);

    expect(
      await bridge.send(
        CockpitWorldHttpRequestData(
          method: 'GET',
          uri: Uri.parse('https://api.example.com/orders'),
        ),
      ),
      isNull,
    );

    await transport.apply(
      CockpitWorld(
        world: 'pass',
        http: <CockpitWorldHttpRule>[
          CockpitWorldHttpRule(id: 'only', path: '/only', body: 'ok'),
        ],
      ),
      assets,
    );
    expect(
      await bridge.send(
        CockpitWorldHttpRequestData(
          method: 'GET',
          uri: Uri.parse('https://api.example.com/other'),
        ),
      ),
      isNull,
    );
  });

  test(
    'evaluates deferred matchHeaders/matchBody, assets, 204, delayMs, and package:http BaseClient',
    () async {
      final assetBytes = Uint8List.fromList(<int>[137, 80, 78, 71, 13, 10]);
      const digest =
          '823ceb99fcef5252333ede1b2202341c3b287b6d47571963e6b0ddf393a24f82';
      final assets = CockpitWorldAssetStore();
      await assets.putBytes(digest, assetBytes);

      final transport = CockpitHttpWorldTransport();
      await transport.apply(
        CockpitWorld(
          world: 'bridge-demo',
          http: <CockpitWorldHttpRule>[
            CockpitWorldHttpRule(
              id: 'gql-batch',
              method: 'POST',
              path: '/graphql',
              matchHeaders: const <String, String>{'x-client': 'web'},
              matchBody: CockpitWorldHttpBodyMatch(
                jsonSubset: const <Object?>[
                  <String, Object?>{'operationName': 'GetProfile'},
                ],
              ),
              delayMs: 15,
              json: const <String, Object?>{'user': 'ada'},
            ),
            CockpitWorldHttpRule(
              id: 'asset',
              path: '/cover.png',
              assetSha256: digest,
              headers: const <String, List<String>>{
                'content-type': <String>['image/png'],
              },
            ),
            CockpitWorldHttpRule(
              id: 'no-content',
              method: 'DELETE',
              path: '/items/1',
              status: 204,
            ),
          ],
        ),
        assets,
      );

      final client = _WorldBaseClient(
        CockpitWorldHttpClientBridge(transport: transport),
      );
      addTearDown(client.close);

      final stopwatch = Stopwatch()..start();
      final gqlResponse = await client.post(
        Uri.parse('https://api.example.com/graphql'),
        headers: const <String, String>{
          'content-type': 'application/json',
          'X-Client': 'web',
        },
        body: jsonEncode(const <Object?>[
          <String, Object?>{'operationName': 'GetProfile', 'variables': {}},
        ]),
      );
      stopwatch.stop();
      expect(gqlResponse.statusCode, 200);
      expect(stopwatch.elapsedMilliseconds, greaterThanOrEqualTo(10));
      expect(jsonDecode(gqlResponse.body), <String, Object?>{'user': 'ada'});

      final assetResponse = await client.get(
        Uri.parse('https://api.example.com/cover.png'),
      );
      expect(assetResponse.statusCode, 200);
      expect(assetResponse.headers['content-type'], 'image/png');
      expect(assetResponse.bodyBytes, assetBytes);

      final deleteResponse = await client.delete(
        Uri.parse('https://api.example.com/items/1'),
      );
      expect(deleteResponse.statusCode, 204);
      expect(deleteResponse.bodyBytes, isEmpty);
      expect(deleteResponse.headers.containsKey('content-length'), isFalse);
    },
  );

  test(
    'enforces abort rules, unmatchedPolicy abort/fail, and rejects patch/sse',
    () async {
      final transport = CockpitHttpWorldTransport();
      final assets = CockpitWorldAssetStore();
      final bridge = CockpitWorldHttpClientBridge(transport: transport);

      await transport.apply(
        CockpitWorld(
          world: 'strict-fail',
          unmatchedPolicy: CockpitWorldUnmatchedPolicy.fail,
          http: <CockpitWorldHttpRule>[
            CockpitWorldHttpRule(
              id: 'boom',
              path: '/boom',
              mode: CockpitWorldHttpMode.abort,
            ),
            CockpitWorldHttpRule(
              id: 'patch-rule',
              path: '/patch',
              mode: CockpitWorldHttpMode.patch,
              patch: CockpitWorldHttpPatch(
                set: const <String, Object?>{r'$.ok': true},
              ),
            ),
            CockpitWorldHttpRule(
              id: 'sse-rule',
              path: '/sse',
              mode: CockpitWorldHttpMode.sse,
              events: <CockpitWorldSseEvent>[CockpitWorldSseEvent(data: 'hi')],
            ),
          ],
        ),
        assets,
      );

      await expectLater(
        bridge.send(
          CockpitWorldHttpRequestData(
            method: 'GET',
            uri: Uri.parse('https://api.example.com/boom'),
          ),
        ),
        throwsA(
          isA<CockpitWorldHttpClientException>().having(
            (error) => error.code,
            'code',
            'ruleAborted',
          ),
        ),
      );
      await expectLater(
        bridge.send(
          CockpitWorldHttpRequestData(
            method: 'GET',
            uri: Uri.parse('https://api.example.com/missing'),
          ),
        ),
        throwsA(
          isA<CockpitWorldHttpClientException>().having(
            (error) => error.code,
            'code',
            'unmatchedFail',
          ),
        ),
      );
      expect(transport.unmatchedCount, 1);

      await expectLater(
        bridge.send(
          CockpitWorldHttpRequestData(
            method: 'GET',
            uri: Uri.parse('https://api.example.com/patch'),
          ),
        ),
        throwsA(isA<UnsupportedError>()),
      );
      await expectLater(
        bridge.send(
          CockpitWorldHttpRequestData(
            method: 'GET',
            uri: Uri.parse('https://api.example.com/sse'),
          ),
        ),
        throwsA(isA<UnsupportedError>()),
      );

      await transport.apply(
        CockpitWorld(
          world: 'strict-abort',
          unmatchedPolicy: CockpitWorldUnmatchedPolicy.abort,
        ),
        assets,
      );
      await expectLater(
        bridge.send(
          CockpitWorldHttpRequestData(
            method: 'GET',
            uri: Uri.parse('https://api.example.com/missing'),
          ),
        ),
        throwsA(
          isA<CockpitWorldHttpClientException>().having(
            (error) => error.code,
            'code',
            'unmatchedAbort',
          ),
        ),
      );
      expect(transport.unmatchedCount, 0);
    },
  );

  test(
    'rejects bodyFile without assetSha256 and handles concurrent swap during delayed send',
    () async {
      final transport = CockpitHttpWorldTransport();
      final assets = CockpitWorldAssetStore();
      final bridge = CockpitWorldHttpClientBridge(transport: transport);

      await transport.apply(
        CockpitWorld(
          world: 'unresolved',
          http: <CockpitWorldHttpRule>[
            CockpitWorldHttpRule(
              id: 'file',
              path: '/file.bin',
              bodyFile: 'assets/file.bin',
            ),
          ],
        ),
        assets,
      );
      await expectLater(
        bridge.send(
          CockpitWorldHttpRequestData(
            method: 'GET',
            uri: Uri.parse('https://api.example.com/file.bin'),
          ),
        ),
        throwsA(
          isA<CockpitWorldAssetException>().having(
            (error) => error.code,
            'code',
            'assetMissing',
          ),
        ),
      );

      await transport.apply(
        CockpitWorld(
          world: 'w1',
          http: <CockpitWorldHttpRule>[
            CockpitWorldHttpRule(
              id: 'slow',
              path: '/item',
              body: 'v1',
              delayMs: 30,
            ),
          ],
        ),
        assets,
      );
      final firstSend = bridge.send(
        CockpitWorldHttpRequestData(
          method: 'GET',
          uri: Uri.parse('https://api.example.com/item'),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await transport.apply(
        CockpitWorld(
          world: 'w2',
          http: <CockpitWorldHttpRule>[
            CockpitWorldHttpRule(id: 'fast', path: '/item', body: 'v2'),
          ],
        ),
        assets,
      );
      final secondSend = await bridge.send(
        CockpitWorldHttpRequestData(
          method: 'GET',
          uri: Uri.parse('https://api.example.com/item'),
        ),
      );
      final firstResponse = await firstSend;
      expect(utf8.decode(secondSend!.bodyBytes), 'v2');
      expect(utf8.decode(firstResponse!.bodyBytes), 'v1');
    },
  );

  test(
    'captures assets before delayMs and returns empty body with content-length for HEAD',
    () async {
      final assetBytes = Uint8List.fromList(utf8.encode('hello-asset'));
      const digest =
          '8dcf6aa3a017be4f0617c7873dcd229e10c95815b82e10aac60057a62419b941';
      final assets = CockpitWorldAssetStore();
      await assets.putBytes(digest, assetBytes);

      final transport = CockpitHttpWorldTransport();
      final bridge = CockpitWorldHttpClientBridge(transport: transport);
      await transport.apply(
        CockpitWorld(
          world: 'asset-delay',
          http: <CockpitWorldHttpRule>[
            CockpitWorldHttpRule(
              id: 'delayed-asset',
              path: '/blob.bin',
              assetSha256: digest,
              delayMs: 30,
            ),
            CockpitWorldHttpRule(
              id: 'head-inline',
              method: 'HEAD',
              path: '/item',
              body: 'hello',
            ),
          ],
        ),
        assets,
      );

      final pendingAsset = bridge.send(
        CockpitWorldHttpRequestData(
          method: 'GET',
          uri: Uri.parse('https://api.example.com/blob.bin'),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await transport.dispose();
      await assets.clear();

      final assetResponse = await pendingAsset;
      expect(assetResponse!.bodyBytes, assetBytes);
      expect(assetResponse.headers['content-length'], <String>[
        '${assetBytes.length}',
      ]);

      final headTransport = CockpitHttpWorldTransport();
      final headBridge = CockpitWorldHttpClientBridge(transport: headTransport);
      final headAssets = CockpitWorldAssetStore();
      await headAssets.putBytes(digest, assetBytes);
      await headTransport.apply(
        CockpitWorld(
          world: 'head-world',
          http: <CockpitWorldHttpRule>[
            CockpitWorldHttpRule(
              id: 'head-inline',
              method: 'HEAD',
              path: '/item',
              body: 'hello',
            ),
            CockpitWorldHttpRule(
              id: 'head-asset',
              method: 'HEAD',
              path: '/blob.bin',
              assetSha256: digest,
            ),
          ],
        ),
        headAssets,
      );

      final inlineHead = await headBridge.send(
        CockpitWorldHttpRequestData(
          method: 'HEAD',
          uri: Uri.parse('https://api.example.com/item'),
        ),
      );
      expect(inlineHead!.bodyBytes, isEmpty);
      expect(inlineHead.headers['content-length'], const <String>['5']);

      final assetHead = await headBridge.send(
        CockpitWorldHttpRequestData(
          method: 'HEAD',
          uri: Uri.parse('https://api.example.com/blob.bin'),
        ),
      );
      expect(assetHead!.bodyBytes, isEmpty);
      expect(assetHead.headers['content-length'], <String>[
        '${assetBytes.length}',
      ]);
    },
  );
}

final class _WorldBaseClient extends http.BaseClient {
  _WorldBaseClient(this._bridge);

  final CockpitWorldHttpClientBridge _bridge;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final bodyBytes = await request.finalize().toBytes();
    final response = await _bridge.send(
      CockpitWorldHttpRequestData.singleHeaders(
        method: request.method,
        uri: request.url,
        headers: request.headers,
        bodyBytes: bodyBytes,
      ),
    );
    if (response == null) {
      throw StateError('Unexpected passthrough in test adapter.');
    }
    return http.StreamedResponse(
      Stream<List<int>>.value(response.bodyBytes),
      response.statusCode,
      headers: response.singleHeaders,
      request: request,
    );
  }
}
