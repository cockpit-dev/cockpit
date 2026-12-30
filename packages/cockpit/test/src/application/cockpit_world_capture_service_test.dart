import 'dart:convert';

import 'package:cockpit/src/application/cockpit_world_capture_service.dart';
import 'package:cockpit/src/foundation/cockpit_world_document.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:test/test.dart';

void main() {
  test(
    'strips sensitive headers, redacts JSON secrets deterministically, filters noise, and round-trips YAML',
    () {
      final result = cockpitBuildCapturedWorld(
        worldName: 'captured-demo',
        excludedHosts: const <String>{'telemetry.example.com'},
        excludedPorts: const <int>{55555},
        exchanges: <CockpitCapturedHttpExchange>[
          // Cockpit bridge noise on loopback -> skipped
          CockpitCapturedHttpExchange(
            method: 'GET',
            uri: Uri.parse('http://127.0.0.1:54321/world/status'),
            statusCode: 200,
            responseBody: '{"active":false}',
          ),
          // VM service noise -> skipped
          CockpitCapturedHttpExchange(
            method: 'GET',
            uri: Uri.parse('http://127.0.0.1:8181/abc123=/devtools/index.html'),
            statusCode: 200,
            responseBody: '<html/>',
          ),
          // Explicitly excluded port -> skipped
          CockpitCapturedHttpExchange(
            method: 'GET',
            uri: Uri.parse('http://127.0.0.1:55555/api/internal'),
            statusCode: 200,
            responseBody: '{"ok":true}',
          ),
          // Excluded host -> skipped
          CockpitCapturedHttpExchange(
            method: 'POST',
            uri: Uri.parse('https://telemetry.example.com/events'),
            statusCode: 200,
            responseBody: '{}',
          ),
          // Already answered by a world rule -> skipped
          CockpitCapturedHttpExchange(
            method: 'GET',
            uri: Uri.parse('https://api.example.com/mocked'),
            statusCode: 200,
            responseBody: '{}',
            worldAnswered: true,
          ),
          // Binary response -> skipped unless opted in
          CockpitCapturedHttpExchange(
            method: 'GET',
            uri: Uri.parse('https://api.example.com/avatar.png'),
            statusCode: 200,
            responseHeaders: const <String, String>{
              'content-type': 'image/png',
            },
            responseBody: 'png',
          ),
          // Oversized inline body (> 128 KiB) -> skipped
          CockpitCapturedHttpExchange(
            method: 'GET',
            uri: Uri.parse('https://api.example.com/huge'),
            statusCode: 200,
            responseHeaders: const <String, String>{
              'content-type': 'text/plain; charset=utf-8',
            },
            responseBody: 'x' * (cockpitWorldInlineBodyMaximumBytes + 1),
          ),
          // Local business server on non-excluded loopback port -> KEPT
          CockpitCapturedHttpExchange(
            method: 'GET',
            uri: Uri.parse('http://127.0.0.1:8080/api/health-check'),
            statusCode: 204,
          ),
          // Auth login with sensitive headers & JSON fields -> redacted
          CockpitCapturedHttpExchange(
            method: 'POST',
            uri: Uri.parse('https://api.example.com/auth/login'),
            statusCode: 200,
            responseHeaders: const <String, String>{
              'content-type': 'application/json; charset=utf-8',
              'authorization': 'Bearer real-secret',
              'cookie': 'sid=real-cookie',
              'set-cookie': 'sid=real-set-cookie',
              'x-api-key': 'real-api-key',
              'x-trace-id': 'trace-42',
            },
            responseBody: jsonEncode(<String, Object?>{
              'access_token': 'real-jwt-123',
              'password': 'real-password',
              'clientSecret': 'real-client-secret',
              'apiKey': 'real-key',
              'user': 'ada',
            }),
          ),
          // Profile repeats the exact same token -> reuses mock-token-1
          CockpitCapturedHttpExchange(
            method: 'GET',
            uri: Uri.parse('https://api.example.com/auth/me'),
            statusCode: 200,
            responseHeaders: const <String, String>{
              'content-type': 'application/json; charset=utf-8',
            },
            responseBody: jsonEncode(<String, Object?>{
              'access_token': 'real-jwt-123',
              'refresh_token': CockpitNetworkRedactor.masked,
            }),
          ),
        ],
      );

      expect(result.includedExchangeCount, 3);
      expect(result.world.http, hasLength(3));
      expect(
        result.skipped.map((item) => item.reason),
        containsAll(<String>[
          'noise',
          'excludedHost',
          'worldAnswered',
          'binary',
          'bodyTooLarge',
        ]),
      );

      final noContentRule = result.world.http[0];
      expect(noContentRule.host, '127.0.0.1');
      expect(noContentRule.port, 8080);
      expect(noContentRule.status, 204);
      expect(noContentRule.body, isNull);
      expect(noContentRule.json, isNull);

      final loginRule = result.world.http[1];
      expect(loginRule.headers, <String, List<String>>{
        'x-trace-id': <String>['trace-42'],
      });
      expect(loginRule.json, <String, Object?>{
        'access_token': 'mock-token-1',
        'password': 'mock-password-1',
        'clientSecret': 'mock-secret-1',
        'apiKey': 'mock-key-1',
        'user': 'ada',
      });

      final profileRule = result.world.http[2];
      expect(profileRule.json, <String, Object?>{
        'access_token': 'mock-token-1',
        'refresh_token': 'mock-token-2',
      });

      final decoded = cockpitDecodeWorld(result.yaml, path: 'captured.yaml');
      expect(decoded, equals(result.world));
    },
  );

  test(
    'deduplicates identical polling responses and emits times: 1 sequence rules on change',
    () {
      final result = cockpitBuildCapturedWorld(
        worldName: 'polling',
        exchanges: <CockpitCapturedHttpExchange>[
          // Identical repeated polling -> 1 rule with times: null
          CockpitCapturedHttpExchange(
            method: 'GET',
            uri: Uri.parse('https://api.example.com/status?v=1'),
            statusCode: 200,
            responseBody: '{"state":"ready"}',
          ),
          CockpitCapturedHttpExchange(
            method: 'GET',
            uri: Uri.parse('https://api.example.com/status?v=1'),
            statusCode: 200,
            responseBody: '{"state":"ready"}',
          ),
          // Changing sequence (pending, pending, done) -> 2 rules with times: 1
          CockpitCapturedHttpExchange(
            method: 'GET',
            uri: Uri.parse('https://api.example.com/jobs/42'),
            statusCode: 200,
            responseBody: '{"state":"pending"}',
          ),
          CockpitCapturedHttpExchange(
            method: 'GET',
            uri: Uri.parse('https://api.example.com/jobs/42'),
            statusCode: 200,
            responseBody: '{"state":"pending"}',
          ),
          CockpitCapturedHttpExchange(
            method: 'GET',
            uri: Uri.parse('https://api.example.com/jobs/42'),
            statusCode: 200,
            responseBody: '{"state":"done"}',
          ),
        ],
      );

      expect(result.world.http, hasLength(3));
      expect(result.world.http[0].path, '/status');
      expect(result.world.http[0].times, isNull);
      expect(result.world.http[1].path, '/jobs/42');
      expect(result.world.http[1].json, <String, Object?>{'state': 'pending'});
      expect(result.world.http[1].times, 1);
      expect(result.world.http[2].path, '/jobs/42');
      expect(result.world.http[2].json, <String, Object?>{'state': 'done'});
      expect(result.world.http[2].times, 1);

      expect(
        cockpitDecodeWorld(result.yaml, path: 'polling.yaml'),
        equals(result.world),
      );
    },
  );
}
