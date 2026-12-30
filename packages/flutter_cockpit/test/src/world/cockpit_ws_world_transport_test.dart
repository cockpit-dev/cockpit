import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:flutter_cockpit/src/world/cockpit_world_asset_store.dart';
import 'package:flutter_cockpit/src/world/cockpit_ws_world_transport.dart';
import 'package:test/test.dart';

void main() {
  test('never binds a loopback server when world has no ws rules', () async {
    final transport = CockpitWsWorldTransport();
    final assets = CockpitWorldAssetStore();
    addTearDown(transport.dispose);

    expect(transport.loopbackPort, isNull);
    await transport.apply(null, assets);
    expect(transport.loopbackPort, isNull);

    await transport.apply(
      CockpitWorld(
        world: 'http-only',
        http: <CockpitWorldHttpRule>[
          CockpitWorldHttpRule(id: 'ok', path: '/api/ok', body: 'ok'),
        ],
      ),
      assets,
    );
    expect(transport.loopbackPort, isNull);
    expect(
      transport.matchUpgradeUri(Uri.parse('ws://api.example.com/ws/market')),
      isNull,
    );
  });

  test(
    'script mode emits text and binary frames honoring delayMs and tracks hits',
    () async {
      final transport = CockpitWsWorldTransport();
      final assets = CockpitWorldAssetStore();
      addTearDown(transport.dispose);

      final binaryPayload = <int>[0, 1, 2, 255];
      await transport.apply(
        CockpitWorld(
          world: 'ws-script',
          ws: <CockpitWorldWsRule>[
            CockpitWorldWsRule(
              id: 'ticker',
              host: 'api.example.com',
              path: '/ws/**',
              mode: CockpitWorldWsMode.script,
              frames: <CockpitWorldWsFrame>[
                CockpitWorldWsFrame(text: '{"price":"100"}'),
                CockpitWorldWsFrame(
                  delayMs: 30,
                  bytesBase64: base64Encode(binaryPayload),
                ),
              ],
            ),
          ],
        ),
        assets,
      );

      expect(transport.loopbackPort, isNotNull);
      final stubUri = transport.matchUpgradeUri(
        Uri.parse('ws://api.example.com/ws/v1/market?symbol=BTC'),
      );
      expect(stubUri, isNotNull);
      expect(stubUri!.host, InternetAddress.loopbackIPv4.address);
      expect(stubUri.port, transport.loopbackPort);

      final stopwatch = Stopwatch()..start();
      final socket = await WebSocket.connect(
        stubUri.toString(),
        compression: CompressionOptions.compressionOff,
      );
      final received = <Object?>[];
      final twoFrames = Completer<void>();
      socket.listen((event) {
        received.add(event);
        if (received.length == 2 && !twoFrames.isCompleted) {
          twoFrames.complete();
        }
      });

      await twoFrames.future.timeout(const Duration(seconds: 2));
      stopwatch.stop();
      expect(received[0], '{"price":"100"}');
      expect(received[1], binaryPayload);
      expect(stopwatch.elapsedMilliseconds, greaterThanOrEqualTo(20));
      expect(transport.ruleStates.single.id, 'ticker');
      expect(transport.ruleStates.single.transport, 'ws');
      expect(transport.ruleStates.single.hits, 1);

      // Token is single-use: replaying the same stub URI fails with 502.
      await expectLater(
        WebSocket.connect(
          stubUri.toString(),
          compression: CompressionOptions.compressionOff,
        ),
        throwsA(isA<WebSocketException>()),
      );

      await socket.close();
      await transport.apply(CockpitWorld(world: 'empty'), assets);
      expect(transport.loopbackPort, isNull);
    },
  );

  test(
    'silent mode holds connection open until cleared and cancels pending timers',
    () async {
      final transport = CockpitWsWorldTransport();
      final assets = CockpitWorldAssetStore();
      addTearDown(transport.dispose);

      await transport.apply(
        CockpitWorld(
          world: 'ws-mixed',
          ws: <CockpitWorldWsRule>[
            CockpitWorldWsRule(
              id: 'silent-feed',
              path: '/ws/silent',
              mode: CockpitWorldWsMode.silent,
            ),
            CockpitWorldWsRule(
              id: 'slow-script',
              path: '/ws/slow',
              mode: CockpitWorldWsMode.script,
              frames: <CockpitWorldWsFrame>[
                CockpitWorldWsFrame(delayMs: 60000, text: 'never'),
              ],
            ),
          ],
        ),
        assets,
      );

      final silentUri = transport.matchUpgradeUri(
        Uri.parse('ws://any.host/ws/silent'),
      )!;
      final slowUri = transport.matchUpgradeUri(
        Uri.parse('ws://any.host/ws/slow'),
      )!;

      final silentSocket = await WebSocket.connect(
        silentUri.toString(),
        compression: CompressionOptions.compressionOff,
      );
      final slowSocket = await WebSocket.connect(
        slowUri.toString(),
        compression: CompressionOptions.compressionOff,
      );
      final silentClosed = Completer<void>();
      final slowClosed = Completer<void>();
      final messages = <Object?>[];
      silentSocket.listen(messages.add, onDone: silentClosed.complete);
      slowSocket.listen(messages.add, onDone: slowClosed.complete);

      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(messages, isEmpty);

      await transport.apply(null, assets).timeout(const Duration(seconds: 2));
      await Future.wait(<Future<void>>[
        silentClosed.future,
        slowClosed.future,
      ]).timeout(const Duration(seconds: 2));
      expect(messages, isEmpty);
      expect(transport.loopbackPort, isNull);
    },
  );

  test(
    'abort mode rejects upgrade and handles IPv6 and malformed queries',
    () async {
      final transport = CockpitWsWorldTransport();
      final assets = CockpitWorldAssetStore();
      addTearDown(transport.dispose);

      await transport.apply(
        CockpitWorld(
          world: 'ws-abort',
          ws: <CockpitWorldWsRule>[
            CockpitWorldWsRule(
              id: 'deny',
              host: '[::1]:9443',
              path: '/ws/*',
              mode: CockpitWorldWsMode.abort,
            ),
          ],
        ),
        assets,
      );

      expect(
        transport.matchUpgradeUri(Uri.parse('ws://[::1]:9999/ws/chat')),
        isNull,
      );
      final stubUri = transport.matchUpgradeUri(
        Uri.parse('ws://[::1]:9443/ws/chat?bad=%ZZ'),
      )!;

      await expectLater(
        WebSocket.connect(
          stubUri.toString(),
          compression: CompressionOptions.compressionOff,
        ),
        throwsA(
          isA<WebSocketException>().having(
            (error) => error.httpStatusCode,
            'httpStatusCode',
            HttpStatus.badGateway,
          ),
        ),
      );
      expect(transport.ruleStates.single.hits, 1);
    },
  );
}
