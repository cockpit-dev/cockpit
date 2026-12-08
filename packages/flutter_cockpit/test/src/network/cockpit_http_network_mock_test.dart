import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_cockpit/src/mock/cockpit_http_mock_transport.dart';
import 'package:flutter_cockpit/src/mock/cockpit_mock_controller.dart';
import 'package:flutter_cockpit/src/mock/cockpit_mock_transport.dart';
import 'package:http/io_client.dart';
import 'package:test/test.dart';

CockpitMockScenario _scenario(String name, List<Map<String, Object?>> http) =>
    CockpitMockScenario.fromJson(<String, Object?>{
      'scenario': name,
      'http': http,
    });

Future<HttpServer> _serve(void Function(HttpRequest request) handler) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen(handler);
  addTearDown(() => server.close(force: true));
  return server;
}

void _answerJson(HttpRequest request, Object? body, {int status = 200}) {
  request.response
    ..statusCode = status
    ..headers.contentType = ContentType.json
    ..write(jsonEncode(body));
  request.response.close();
}

Future<CockpitNetworkSnapshot> _runMocked(
  CockpitMockScenario scenario,
  Future<void> Function() action, {
  CockpitNetworkCaptureFilter? captureFilter,
}) async {
  final observer = CockpitHttpNetworkObserver(
    maxRetainedEntries: 50,
    captureFilter: captureFilter,
  );
  final controller = CockpitMockController(
    transports: <CockpitMockTransport>[CockpitHttpMockTransport()],
  );
  observer.mock = controller;
  controller.apply(scenario);
  await HttpOverrides.runZoned(
    action,
    createHttpClient: observer.createHttpClient,
  );
  return observer.snapshot(maxEntries: 50);
}

Future<String> _body(HttpClientResponse response) =>
    utf8.decoder.bind(response).join();

const _items = <String, Object?>{
  'id': 'items',
  'path': '/api/items',
  'body': {'n': 1},
};
const _text = <String, Object?>{
  'id': 'text',
  'path': '/api/text',
  'body': 'ok',
};

void main() {
  test('answers dart:io, package:http, and Dio from mock rules', () async {
    final snapshot = await _runMocked(
      _scenario('api', <Map<String, Object?>>[_items, _text]),
      () async {
        final client = HttpClient();
        final response = await (await client.getUrl(
          Uri.parse('http://a.test/api/items'),
        )).close();
        expect(response.statusCode, 200);
        expect(response.reasonPhrase, 'OK');
        expect(response.contentLength, 7);
        expect(await _body(response), '{"n":1}');
        client.close(force: true);

        final http = IOClient(HttpClient());
        final plain = await http.get(Uri.parse('http://a.test/api/text'));
        expect(plain.statusCode, 200);
        expect(plain.headers['content-type'], 'text/plain; charset=utf-8');
        expect(plain.body, 'ok');
        http.close();

        final dio = Dio(BaseOptions(baseUrl: 'http://a.test'));
        expect((await dio.get('/api/items')).data, {'n': 1});
      },
    );

    expect(snapshot.totalEntryCount, 3);
    expect(snapshot.failureCount, 0);
    expect(snapshot.mock!.toJson(), {
      'scenario': 'api',
      'http': [
        {'id': 'items', 'hits': 2},
        {'id': 'text', 'hits': 1},
      ],
    });
    for (final entry in snapshot.entries) {
      expect(entry.state, CockpitNetworkState.complete);
      expect(entry.statusCode, 200);
    }
    expect(
      snapshot.entries.map((entry) => entry.mock).toList(),
      const <CockpitMockMarker?>[
        CockpitMockMarker(scenario: 'api', rule: 'items'),
        CockpitMockMarker(scenario: 'api', rule: 'text'),
        CockpitMockMarker(scenario: 'api', rule: 'items'),
      ],
    );
    expect(snapshot.entries.first.responseBodyPreview, '{"n":1}');
  });

  test('sends HEAD requests the headers alone', () async {
    await _runMocked(
      _scenario('head', <Map<String, Object?>>[_items]),
      () async {
        final client = HttpClient();
        final response = await (await client.headUrl(
          Uri.parse('http://a.test/api/items'),
        )).close();
        expect(response.contentLength, 7);
        expect(await _body(response), '');
        client.close(force: true);
      },
    );
  });

  test(
    'lets unmatched requests through and marks only the mocked ones',
    () async {
      final server = await _serve((request) => _answerJson(request, 'real'));
      final snapshot = await _runMocked(
        _scenario('mixed', <Map<String, Object?>>[
          _items,
          const <String, Object?>{
            'id': 'gone',
            'path': '/api/gone',
            'status': 404,
          },
        ]),
        () async {
          final client = HttpClient();
          for (final path in <String>['/api/items', '/api/real', '/api/gone']) {
            final response = await (await client.getUrl(
              Uri.parse('http://127.0.0.1:${server.port}$path'),
            )).close();
            await _body(response);
          }
          client.close(force: true);
        },
      );

      final entries = {for (final entry in snapshot.entries) entry.uri: entry};
      expect(entries['http://127.0.0.1:${server.port}/api/real']!.mock, isNull);
      expect(
        entries['http://127.0.0.1:${server.port}/api/real']!
            .responseBodyPreview,
        '"real"',
      );
      expect(
        entries['http://127.0.0.1:${server.port}/api/gone']!.mock,
        const CockpitMockMarker(scenario: 'mixed', rule: 'gone'),
      );
      expect(
        entries['http://127.0.0.1:${server.port}/api/gone']!.isFailure,
        isTrue,
      );
      expect(snapshot.failureCount, 1);
    },
  );

  test('fails the connection for an aborting rule after its delay', () async {
    final snapshot = await _runMocked(
      _scenario('down', <Map<String, Object?>>[
        const <String, Object?>{
          'id': 'unreachable',
          'path': '/api/down',
          'abort': true,
          'delayMs': 150,
        },
      ]),
      () async {
        final client = HttpClient();
        final stopwatch = Stopwatch()..start();
        await expectLater(
          client.getUrl(Uri.parse('http://a.test/api/down')),
          throwsA(
            isA<SocketException>().having(
              (error) => error.message,
              'message',
              contains('mock rule "unreachable"'),
            ),
          ),
        );
        expect(stopwatch.elapsedMilliseconds, greaterThanOrEqualTo(150));
        client.close(force: true);
      },
    );

    final entry = snapshot.entries.single;
    expect(entry.state, CockpitNetworkState.failed);
    expect(entry.error, contains('mock rule "unreachable"'));
    expect(entry.mock?.rule, 'unreachable');
    expect(entry.durationMs, greaterThanOrEqualTo(150));
  });

  test(
    'answers a `times` rule that often, then lets requests through',
    () async {
      final server = await _serve((request) => _answerJson(request, 'real'));
      final snapshot = await _runMocked(
        _scenario('flaky', <Map<String, Object?>>[
          const <String, Object?>{
            'id': 'first-fails',
            'path': '/api/flaky',
            'status': 500,
            'times': 1,
          },
        ]),
        () async {
          final client = HttpClient();
          for (var attempt = 0; attempt < 2; attempt += 1) {
            final response = await (await client.getUrl(
              Uri.parse('http://127.0.0.1:${server.port}/api/flaky'),
            )).close();
            await _body(response);
          }
          client.close(force: true);
        },
      );

      expect(snapshot.entries.map((entry) => entry.statusCode), <int?>[
        500,
        200,
      ]);
      expect(snapshot.entries.map((entry) => entry.mock?.rule), <String?>[
        'first-fails',
        null,
      ]);
    },
  );

  test('mocks a request the capture filter keeps out of the index', () async {
    final snapshot = await _runMocked(
      _scenario('filtered', <Map<String, Object?>>[_text]),
      () async {
        final client = HttpClient();
        final response = await (await client.getUrl(
          Uri.parse('http://a.test/api/text'),
        )).close();
        expect(await _body(response), 'ok');
        client.close(force: true);
      },
      captureFilter: (method, uri) => false,
    );

    expect(snapshot.totalEntryCount, 0);
  });

  test(
    'binding routes its own HTTP observer through the mock controller',
    () async {
      FlutterCockpit.initialize(
        const FlutterCockpitConfiguration(
          httpNetworkObserver: CockpitHttpNetworkObserverConfiguration(),
        ),
      );
      addTearDown(FlutterCockpit.dispose);

      final controller = FlutterCockpit.binding.mockController!;
      controller.apply(
        _scenario('bound', <Map<String, Object?>>[
          const <String, Object?>{
            'id': 'h',
            'path': '/h',
            'body': {'bound': true},
          },
        ]),
      );
      final client = HttpClient();
      final response = await (await client.getUrl(
        Uri.parse('http://a.test/h'),
      )).close();
      expect(await _body(response), '{"bound":true}');
      client.close(force: true);

      final network = FlutterCockpit.binding.networkObserver!.snapshot();
      expect(network.entries.single.mock?.scenario, 'bound');
      expect(network.mock!.scenario, 'bound');
    },
  );

  test('binding exposes no mock controller for a custom network observer', () {
    FlutterCockpit.initialize(
      FlutterCockpitConfiguration(networkObserver: _SilentObserver()),
    );
    addTearDown(FlutterCockpit.dispose);

    expect(FlutterCockpit.binding.mockController, isNull);
  });
}

final class _SilentObserver implements CockpitNetworkObserver {
  @override
  CockpitNetworkSnapshot snapshot({
    int maxEntries = 10,
    CockpitNetworkQuery query = const CockpitNetworkQuery(),
  }) => const CockpitNetworkSnapshot(
    totalEntryCount: 0,
    failureCount: 0,
    entries: <CockpitNetworkEntry>[],
  );

  @override
  Future<bool> waitForIdle({
    Duration quietWindow = const Duration(milliseconds: 150),
    Duration timeout = const Duration(seconds: 2),
  }) async => true;

  @override
  void clear() {}
}
