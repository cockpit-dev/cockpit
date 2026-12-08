import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/remote/cockpit_remote_mock_adapter.dart';
import 'package:cockpit/src/remote/cockpit_remote_session_client.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:test/test.dart';

const _timeout = Duration(seconds: 5);
const _relayDegraded = CockpitMockScenario(
  name: 'relay-degraded',
  http: <CockpitMockHttpRule>[
    CockpitMockHttpRule(id: 'health', path: '/sync/health', status: 503),
  ],
);

void main() {
  late HttpServer server;
  late List<String> requests;
  late List<Map<String, Object?>> bodies;

  setUp(() async {
    requests = <String>[];
    bodies = <Map<String, Object?>>[];
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final text = await utf8.decoder.bind(request).join();
      requests.add('${request.method} ${request.uri}');
      if (text.isNotEmpty) {
        bodies.add(
          Map<String, Object?>.from(jsonDecode(text) as Map<Object?, Object?>),
        );
      }
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode(const <String, Object?>{
          'changed': true,
          'http': <Object?>[],
        }),
      );
      await request.response.close();
    });
  });
  tearDown(() => server.close(force: true));

  CockpitRemoteMockAdapter adapter(
    Future<CockpitMockScenario?> Function() declared,
  ) => CockpitRemoteMockAdapter(
    client: CockpitRemoteSessionClient(
      baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
    ),
    declaredScenario: declared,
  );

  test('a run owns its changes: none is kept for a restart', () async {
    final mock = adapter(() async => null);

    final applied = await mock.apply(_relayDegraded, timeout: _timeout);
    final cleared = await mock.clear(timeout: _timeout);

    expect(applied.changed, isTrue);
    expect(cleared.changed, isTrue);
    expect(requests, <String>[
      'POST /mock/apply?persist=false',
      'POST /mock/clear?persist=false',
    ]);
    expect(bodies.single, _relayDegraded.toJson());
  });

  test('restore puts the scenario declared for the target back', () async {
    final mock = adapter(() async => _relayDegraded);

    final restored = await mock.restore(timeout: _timeout);

    expect(restored.changed, isTrue);
    expect(requests, <String>['POST /mock/apply?persist=false']);
    expect(bodies.single, _relayDegraded.toJson());
  });

  test(
    'restore lets the target reach the real network when nothing is declared',
    () async {
      final mock = adapter(() async => null);

      await mock.restore(timeout: _timeout);

      expect(requests, <String>['POST /mock/clear?persist=false']);
      expect(bodies, isEmpty);
    },
  );
}
