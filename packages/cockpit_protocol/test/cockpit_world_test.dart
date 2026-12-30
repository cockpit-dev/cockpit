import 'dart:convert';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:json_schema/json_schema.dart';
import 'package:test/test.dart';

void main() {
  final schema = JsonSchema.create(jsonDecode(cockpitWorldV1SchemaJson));

  group('CockpitWorld', () {
    test(
      'round-trips a full four-layer world and validates against schema',
      () {
        final raw = <String, Object?>{
          'schemaVersion': 'cockpit.world/v1',
          'world': 'checkout-degraded',
          'unmatchedPolicy': 'fail',
          'environment': {
            'viewport': {'width': 390, 'height': 844, 'devicePixelRatio': 3.0},
            'platform': 'iOS',
            'brightness': 'dark',
            'locale': 'zh_Hant_TW',
            'textScale': 1.25,
            'safeArea': {'top': 47, 'bottom': 34, 'left': 0, 'right': 0},
            'disableAnimations': true,
            'boldText': true,
            'highContrast': false,
            'accessibleNavigation': true,
            'alwaysUse24HourFormat': true,
            'deterministicCursor': true,
            'freezeAnimationsOnCapture': true,
            'clock': '2026-06-01T09:41:00Z',
          },
          'http': [
            {
              'id': 'cover-image',
              'path': '/assets/cover.png',
              'bodyFile': 'worlds/assets/cover.png',
              'assetSha256': 'a' * 64,
              'headers': {
                'cache-control': ['no-store'],
                'set-cookie': ['a=1', 'b=2'],
              },
            },
            {
              'id': 'graphql',
              'method': 'POST',
              'path': '/graphql',
              'matchBody': {
                'jsonSubset': {'operationName': 'GetOrder'},
              },
              'json': {
                'data': {'id': 1},
              },
            },
          ],
          'ws': [
            {
              'id': 'ticker',
              'host': '[::1]:8080',
              'path': '/ws/market',
              'mode': 'script',
              'frames': [
                {'delayMs': 0, 'text': '{"price":"98000"}'},
                {
                  'delayMs': 10,
                  'bytesBase64': base64Encode([1, 2, 3]),
                },
              ],
            },
          ],
          'channel': [
            {
              'id': 'prefs',
              'name': 'plugins.flutter.io/shared_preferences',
              'codec': 'standard',
              'method': 'getAll',
              'argsMatch': null,
              'result': {'flutter.ab_v2': true},
            },
            {
              'id': 'conn',
              'name': 'dev.fluttercommunity.plus/connectivity_status',
              'codec': 'json',
              'kind': 'eventStream',
              'events': [
                {'delayMs': 0, 'value': null},
                {
                  'delayMs': 200,
                  'error': {
                    'code': 'DENIED',
                    'message': 'blocked',
                    'details': {'retry': false},
                  },
                },
              ],
            },
          ],
          'fixtures': [
            {
              'name': 'checkout.seed_cart',
              'arguments': {'itemCount': 2},
            },
          ],
          'extensions': {
            'grpc': {'stubs': 1},
          },
        };

        expect(
          schema.validate(raw).isValid,
          isTrue,
          reason: '${schema.validate(raw).errors}',
        );
        final world = CockpitWorld.fromJson(raw);
        expect(world.schemaVersion, cockpitWorldSchemaVersion);
        expect(world.world, 'checkout-degraded');
        expect(world.unmatchedPolicy, CockpitWorldUnmatchedPolicy.fail);
        expect(world.channel.last.events.first.value, isNull);
        expect(world.channel.last.events.first.isError, isFalse);

        final roundTripped = world.toJson();
        expect(schema.validate(roundTripped).isValid, isTrue);
        expect(CockpitWorld.fromJson(roundTripped), world);
      },
    );

    test('enforces Schema and Dart equivalence on invalid world payloads', () {
      Map<String, Object?> withHttp(Map<String, Object?> rule) => {
        'schemaVersion': 'cockpit.world/v1',
        'world': 'eq',
        'http': [rule],
      };

      final invalidCases = <String, Map<String, Object?>>{
        'missing schemaVersion': {'world': 'w'},
        'wrong schemaVersion': {
          'schemaVersion': 'cockpit.world/v2',
          'world': 'w',
        },
        'world name too long': {
          'schemaVersion': 'cockpit.world/v1',
          'world': 'a' * 65,
        },
        'world name whitespace': {
          'schemaVersion': 'cockpit.world/v1',
          'world': 'a b',
        },
        'world name control': {
          'schemaVersion': 'cockpit.world/v1',
          'world': 'a\u0007b',
        },
        'unknown unmatchedPolicy': {
          'schemaVersion': 'cockpit.world/v1',
          'world': 'w',
          'unmatchedPolicy': 'ignore',
        },
        'explicit null body + json': withHttp({
          'id': 'a',
          'path': '/a',
          'body': null,
          'json': {'ok': true},
        }),
        'explicit body + null bodyFile': withHttp({
          'id': 'a',
          'path': '/a',
          'body': 'ok',
          'bodyFile': null,
        }),
        'body + json': withHttp({
          'id': 'a',
          'path': '/a',
          'body': 'ok',
          'json': {'ok': true},
        }),
        'body + assetSha256': withHttp({
          'id': 'a',
          'path': '/a',
          'body': 'ok',
          'assetSha256': 'a' * 64,
        }),
        '204 with body': withHttp({
          'id': 'a',
          'path': '/a',
          'status': 204,
          'body': 'x',
        }),
        '204 with null body': withHttp({
          'id': 'a',
          'path': '/a',
          'status': 204,
          'body': null,
        }),
        '304 with json': withHttp({
          'id': 'a',
          'path': '/a',
          'status': 304,
          'json': {},
        }),
        '304 with bodyFile': withHttp({
          'id': 'a',
          'path': '/a',
          'status': 304,
          'bodyFile': 'a.png',
        }),
        '304 with null bodyFile': withHttp({
          'id': 'a',
          'path': '/a',
          'status': 304,
          'bodyFile': null,
        }),
        'bodyFile traversal': withHttp({
          'id': 'a',
          'path': '/a',
          'bodyFile': '../a.png',
        }),
        'bodyFile absolute': withHttp({
          'id': 'a',
          'path': '/a',
          'bodyFile': '/a.png',
        }),
        'reserved content-length': withHttp({
          'id': 'a',
          'path': '/a',
          'headers': {'Content-Length': '0'},
        }),
        'reserved transfer-encoding': withHttp({
          'id': 'a',
          'path': '/a',
          'headers': {'transfer-encoding': 'chunked'},
        }),
        'reserved host': withHttp({
          'id': 'a',
          'path': '/a',
          'headers': {'Host': 'x.com'},
        }),
        'reserved connection': withHttp({
          'id': 'a',
          'path': '/a',
          'headers': {'Connection': 'close'},
        }),
        'reserved upgrade': withHttp({
          'id': 'a',
          'path': '/a',
          'headers': {'Upgrade': 'websocket'},
        }),
        'header control char NUL': withHttp({
          'id': 'a',
          'path': '/a',
          'headers': {'x-a': 'v\u0000x'},
        }),
        'header control char VT': withHttp({
          'id': 'a',
          'path': '/a',
          'headers': {'x-a': 'v\u000bx'},
        }),
        'header control char DEL': withHttp({
          'id': 'a',
          'path': '/a',
          'headers': {'x-a': 'v\u007fx'},
        }),
        'header empty list': withHttp({
          'id': 'a',
          'path': '/a',
          'headers': {'x-a': []},
        }),
        'abort with status': withHttp({
          'id': 'a',
          'path': '/a',
          'mode': 'abort',
          'status': 500,
        }),
        'abort with null patch': withHttp({
          'id': 'a',
          'path': '/a',
          'mode': 'abort',
          'patch': null,
        }),
        'patch without patch': withHttp({
          'id': 'a',
          'path': '/a',
          'mode': 'patch',
        }),
        'patch empty object': withHttp({
          'id': 'a',
          'path': '/a',
          'mode': 'patch',
          'patch': {},
        }),
        'patch bad jsonPath': withHttp({
          'id': 'a',
          'path': '/a',
          'mode': 'patch',
          'patch': {
            'remove': ['data.a'],
          },
        }),
        'patch with status': withHttp({
          'id': 'a',
          'path': '/a',
          'mode': 'patch',
          'status': 200,
          'patch': {
            'remove': [r'$.a'],
          },
        }),
        'sse without events': withHttp({
          'id': 'a',
          'path': '/a',
          'mode': 'sse',
        }),
        'sse empty events': withHttp({
          'id': 'a',
          'path': '/a',
          'mode': 'sse',
          'events': [],
        }),
        'sse with 204': withHttp({
          'id': 'a',
          'path': '/a',
          'mode': 'sse',
          'status': 204,
          'events': [
            {'data': 'hi'},
          ],
        }),
        'respond with patch': withHttp({
          'id': 'a',
          'path': '/a',
          'patch': {
            'remove': [r'$.a'],
          },
        }),
        'invalid ipv6 triple colon': withHttp({
          'id': 'a',
          'path': '/a',
          'host': '[:::1]',
        }),
        'unbracketed ipv6': withHttp({'id': 'a', 'path': '/a', 'host': '::1'}),
        'ipv4 overflow': withHttp({
          'id': 'a',
          'path': '/a',
          'host': '999.0.0.1',
        }),
        'ipv4 leading zero': withHttp({
          'id': 'a',
          'path': '/a',
          'host': '01.02.03.04',
        }),
        'invalid port zero': withHttp({
          'id': 'a',
          'path': '/a',
          'host': '[::1]:0',
        }),
        'invalid port high': withHttp({
          'id': 'a',
          'path': '/a',
          'host': '[::1]:65536',
        }),
        'triple wildcard path': withHttp({'id': 'a', 'path': '/a/***'}),
        'matchBody empty': withHttp({'id': 'a', 'path': '/a', 'matchBody': {}}),
        'matchBody scalar jsonSubset': withHttp({
          'id': 'a',
          'path': '/a',
          'matchBody': {'jsonSubset': 'hello'},
        }),
        'matchBody both': withHttp({
          'id': 'a',
          'path': '/a',
          'matchBody': {'contains': 'a', 'jsonSubset': {}},
        }),
        'ws script without frames': {
          'schemaVersion': 'cockpit.world/v1',
          'world': 'w',
          'ws': [
            {'id': 'w1', 'path': '/ws', 'mode': 'script'},
          ],
        },
        'ws silent with frames': {
          'schemaVersion': 'cockpit.world/v1',
          'world': 'w',
          'ws': [
            {
              'id': 'w1',
              'path': '/ws',
              'mode': 'silent',
              'frames': [
                {'text': 'hi'},
              ],
            },
          ],
        },
        'ws frame both text and bytes': {
          'schemaVersion': 'cockpit.world/v1',
          'world': 'w',
          'ws': [
            {
              'id': 'w1',
              'path': '/ws',
              'mode': 'script',
              'frames': [
                {'text': 'hi', 'bytesBase64': 'AQID'},
              ],
            },
          ],
        },
        'ws frame invalid base64': {
          'schemaVersion': 'cockpit.world/v1',
          'world': 'w',
          'ws': [
            {
              'id': 'w1',
              'path': '/ws',
              'mode': 'script',
              'frames': [
                {'bytesBase64': 'not-base64!'},
              ],
            },
          ],
        },
        'channel blocked prefix': {
          'schemaVersion': 'cockpit.world/v1',
          'world': 'w',
          'channel': [
            {'id': 'c1', 'name': 'dev.cockpit.bridge', 'method': 'ping'},
          ],
        },
        'channel blocked textinput': {
          'schemaVersion': 'cockpit.world/v1',
          'world': 'w',
          'channel': [
            {'id': 'c1', 'name': 'flutter/textinput', 'method': 'show'},
          ],
        },
        'channel blocked keyevent': {
          'schemaVersion': 'cockpit.world/v1',
          'world': 'w',
          'channel': [
            {'id': 'c1', 'name': 'flutter/keyevent', 'method': 'k'},
          ],
        },
        'channel blocked accessibility': {
          'schemaVersion': 'cockpit.world/v1',
          'world': 'w',
          'channel': [
            {'id': 'c1', 'name': 'flutter/accessibility', 'method': 'a'},
          ],
        },
        'channel blocked lifecycle': {
          'schemaVersion': 'cockpit.world/v1',
          'world': 'w',
          'channel': [
            {'id': 'c1', 'name': 'flutter/lifecycle', 'method': 'l'},
          ],
        },
        'channel blocked navigation': {
          'schemaVersion': 'cockpit.world/v1',
          'world': 'w',
          'channel': [
            {'id': 'c1', 'name': 'flutter/navigation', 'method': 'n'},
          ],
        },
        'channel blocked platform_views': {
          'schemaVersion': 'cockpit.world/v1',
          'world': 'w',
          'channel': [
            {'id': 'c1', 'name': 'flutter/platform_views', 'method': 'p'},
          ],
        },
        'channel result + error': {
          'schemaVersion': 'cockpit.world/v1',
          'world': 'w',
          'channel': [
            {
              'id': 'c1',
              'name': 'app/ch',
              'method': 'm',
              'result': null,
              'error': {'code': 'E'},
            },
          ],
        },
        'channel eventStream with method': {
          'schemaVersion': 'cockpit.world/v1',
          'world': 'w',
          'channel': [
            {
              'id': 'c1',
              'name': 'app/ch',
              'kind': 'eventStream',
              'method': 'm',
              'events': [
                {'value': 1},
              ],
            },
          ],
        },
        'channel event neither value nor error': {
          'schemaVersion': 'cockpit.world/v1',
          'world': 'w',
          'channel': [
            {
              'id': 'c1',
              'name': 'app/ch',
              'kind': 'eventStream',
              'events': [
                {'delayMs': 0},
              ],
            },
          ],
        },
        'env textScale too low': {
          'schemaVersion': 'cockpit.world/v1',
          'world': 'w',
          'environment': {'textScale': 0.4},
        },
        'env textScale too high': {
          'schemaVersion': 'cockpit.world/v1',
          'world': 'w',
          'environment': {'textScale': 4.1},
        },
        'env invalid platform': {
          'schemaVersion': 'cockpit.world/v1',
          'world': 'w',
          'environment': {'platform': 'web'},
        },
        'env non-UTC clock': {
          'schemaVersion': 'cockpit.world/v1',
          'world': 'w',
          'environment': {'clock': '2026-06-01T09:41:00+08:00'},
        },
        'env space-separated clock': {
          'schemaVersion': 'cockpit.world/v1',
          'world': 'w',
          'environment': {'clock': '2026-06-01 09:41:00Z'},
        },
      };

      for (final entry in invalidCases.entries) {
        final schemaResult = schema.validate(entry.value);
        expect(schemaResult.isValid, isFalse, reason: 'schema: ${entry.key}');
        expect(
          () => CockpitWorld.fromJson(entry.value),
          throwsFormatException,
          reason: 'dart: ${entry.key}',
        );
      }
    });

    test(
      'rejects duplicate rule ids per layer and calendar rollover clock dates',
      () {
        expect(
          () => CockpitWorld.fromJson(const {
            'schemaVersion': 'cockpit.world/v1',
            'world': 'dup',
            'http': [
              {'id': 'r', 'path': '/a'},
              {'id': 'r', 'path': '/b'},
            ],
          }),
          throwsFormatException,
        );
        expect(
          () => CockpitWorld(
            world: 'dup',
            ws: [
              CockpitWorldWsRule(id: 'w', path: '/ws1'),
              CockpitWorldWsRule(id: 'w', path: '/ws2'),
            ],
          ),
          throwsFormatException,
        );
        expect(
          () => CockpitWorld(
            world: 'dup',
            channel: [
              CockpitWorldChannelRule(id: 'c', name: 'app/a', method: 'm'),
              CockpitWorldChannelRule(id: 'c', name: 'app/b', method: 'm'),
            ],
          ),
          throwsFormatException,
        );
        // Same id across different layers is allowed.
        expect(
          () => CockpitWorld(
            world: 'ok',
            http: [CockpitWorldHttpRule(id: 'shared', path: '/a')],
            ws: [CockpitWorldWsRule(id: 'shared', path: '/ws')],
            channel: [
              CockpitWorldChannelRule(id: 'shared', name: 'app/a', method: 'm'),
            ],
          ),
          returnsNormally,
        );
        expect(
          () => CockpitWorldEnvironment.fromJson(const {
            'clock': '2026-02-30T00:00:00Z',
          }),
          throwsFormatException,
        );
        expect(
          () => CockpitWorldEnvironment(clock: DateTime(2026, 6, 1)),
          throwsFormatException,
        );
      },
    );
  });
}
