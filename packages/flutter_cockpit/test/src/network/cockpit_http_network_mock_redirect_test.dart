import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_cockpit/src/mock/cockpit_http_mock_transport.dart';
import 'package:flutter_cockpit/src/mock/cockpit_mock_controller.dart';
import 'package:flutter_cockpit/src/mock/cockpit_mock_transport.dart';
import 'package:test/test.dart';

/// A rule answering [status] with a `location` header.
Map<String, Object?> _redirect(
  String id,
  String path,
  String location, {
  int status = 302,
}) => <String, Object?>{
  'id': id,
  'path': path,
  'status': status,
  'headers': <String, Object?>{'location': location},
};

/// A rule answering 200 with `{"at": [id]}`.
Map<String, Object?> _landing(String id, String path) => <String, Object?>{
  'id': id,
  'path': path,
  'body': <String, Object?>{'at': id},
};

Future<HttpServer> _serve(
  FutureOr<void> Function(HttpRequest request) handler,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen(handler);
  addTearDown(() => server.close(force: true));
  return server;
}

void _answerJson(HttpRequest request, Object? body) {
  request.response
    ..headers.contentType = ContentType.json
    ..write(jsonEncode(body));
  request.response.close();
}

Future<CockpitNetworkSnapshot> _run(
  List<Map<String, Object?>> http,
  Future<void> Function() action,
) async {
  final observer = CockpitHttpNetworkObserver(maxRetainedEntries: 50);
  final controller = CockpitMockController(
    transports: <CockpitMockTransport>[CockpitHttpMockTransport()],
  );
  observer.mock = controller;
  controller.apply(
    CockpitMockScenario.fromJson(<String, Object?>{
      'scenario': 'redirects',
      'http': http,
    }),
  );
  await HttpOverrides.runZoned(
    action,
    createHttpClient: observer.createHttpClient,
  );
  return observer.snapshot(maxEntries: 50);
}

Future<String> _body(HttpClientResponse response) =>
    utf8.decoder.bind(response).join();

void main() {
  test('follows mocked redirects and lands on the last rule', () async {
    final snapshot = await _run(
      <Map<String, Object?>>[
        _redirect('start', '/start', '/middle'),
        _redirect('middle', '/middle', 'https://a.test/end', status: 303),
        _landing('end', '/end'),
      ],
      () async {
        final client = HttpClient();
        final response = await (await client.getUrl(
          Uri.parse('http://a.test/start?keep=1'),
        )).close();
        expect(response.statusCode, 200);
        expect(await _body(response), '{"at":"end"}');
        expect(response.redirects.map((hop) => hop.statusCode).toList(), <int>[
          302,
          303,
        ]);
        expect(response.redirects.map((hop) => hop.method).toList(), <String>[
          'GET',
          'GET',
        ]);
        expect(
          response.redirects.map((hop) => hop.location.toString()).toList(),
          <String>['/middle', 'https://a.test/end'],
        );
        client.close(force: true);
      },
    );

    // Hops of a followed redirect never reach the index on their own.
    final entry = snapshot.entries.single;
    expect(entry.uri, 'http://a.test/start?keep=1');
    expect(entry.statusCode, 200);
    expect(
      entry.mock,
      const CockpitMockMarker(scenario: 'redirects', rule: 'end'),
    );
    expect(entry.responseBodyPreview, '{"at":"end"}');
    expect(
      snapshot.mock!.http.map((rule) => rule.toJson()).toList(),
      <Map<String, Object?>>[
        {'id': 'start', 'hits': 1},
        {'id': 'middle', 'hits': 1},
        {'id': 'end', 'hits': 1},
      ],
    );
  });

  test(
    'turns a POST into a bodiless GET on 303 and leaves the body behind',
    () async {
      final snapshot = await _run(
        <Map<String, Object?>>[
          _redirect('submit', '/submit', '/after', status: 303),
          _landing('after', '/after'),
        ],
        () async {
          final client = HttpClient();
          final request = await client.postUrl(
            Uri.parse('http://a.test/submit'),
          );
          request.headers.contentType = ContentType.json;
          request.add(utf8.encode('{"a":1}'));
          final response = await request.close();
          expect(response.statusCode, 200);
          expect(response.redirects.single.method, 'GET');
          expect(await _body(response), '{"at":"after"}');
          client.close(force: true);
        },
      );

      expect(snapshot.entries.single.requestBodyPreview, '{"a":1}');
      expect(snapshot.entries.single.mock?.rule, 'after');
    },
  );

  test(
    'mirrors dart:io on methods and statuses it does not redirect',
    () async {
      await _run(
        <Map<String, Object?>>[
          _redirect('post-found', '/post-found', '/after'),
          _redirect('put-temporary', '/put-temporary', '/after', status: 307),
          _redirect('delete-moved', '/delete-moved', '/after', status: 301),
          _landing('after', '/after'),
        ],
        () async {
          final client = HttpClient();
          for (final (method, path, status) in <(String, String, int)>[
            ('POST', '/post-found', 302),
            ('PUT', '/put-temporary', 307),
            ('DELETE', '/delete-moved', 301),
          ]) {
            final request = await client.openUrl(
              method,
              Uri.parse('http://a.test$path'),
            );
            final response = await request.close();
            expect(response.statusCode, status, reason: method);
            expect(response.redirects, isEmpty, reason: method);
            expect(response.isRedirect, isFalse, reason: method);
          }
          client.close(force: true);
        },
      );
    },
  );

  test('returns a redirect untouched when redirects are off', () async {
    await _run(
      <Map<String, Object?>>[
        _redirect('start', '/start', '/end'),
        _landing('end', '/end'),
      ],
      () async {
        final client = HttpClient();
        final request = await client.getUrl(Uri.parse('http://a.test/start'));
        request.followRedirects = false;
        final response = await request.close();
        expect(response.statusCode, 302);
        expect(response.isRedirect, isTrue);
        expect(response.headers.value(HttpHeaders.locationHeader), '/end');

        // A caller-driven redirect picks the chain back up.
        final followed = await response.redirect();
        expect(followed.statusCode, 200);
        expect(await _body(followed), '{"at":"end"}');
        client.close(force: true);
      },
    );
  });

  test('stops a redirect loop and a chain past maxRedirects', () async {
    await _run(
      <Map<String, Object?>>[
        _redirect('loop-a', '/loop-a', '/loop-b'),
        _redirect('loop-b', '/loop-b', '/loop-a'),
        for (var hop = 0; hop < 6; hop += 1)
          _redirect('chain-$hop', '/chain/$hop', '/chain/${hop + 1}'),
        _landing('chain-end', '/chain/6'),
      ],
      () async {
        final client = HttpClient();
        Future<Object> failure(String path) async {
          final request = await client.getUrl(Uri.parse('http://a.test$path'));
          return request.close().then<Object>((response) => response);
        }

        await expectLater(
          failure('/loop-a'),
          throwsA(
            isA<RedirectException>().having(
              (error) => error.message,
              'message',
              'Redirect loop detected',
            ),
          ),
        );
        // Five redirects are followed; the sixth is refused.
        final fifth = await (await client.getUrl(
          Uri.parse('http://a.test/chain/1'),
        )).close();
        expect(fifth.statusCode, 200);
        await expectLater(
          failure('/chain/0'),
          throwsA(
            isA<RedirectException>().having(
              (error) => error.message,
              'message',
              'Redirect limit exceeded',
            ),
          ),
        );
        client.close(force: true);
      },
    );
  });

  test('reports a redirect response with no location header', () async {
    await _run(
      <Map<String, Object?>>[
        <String, Object?>{'id': 'lost', 'path': '/lost', 'status': 302},
      ],
      () async {
        final client = HttpClient();
        final request = await client.getUrl(Uri.parse('http://a.test/lost'));
        await expectLater(
          request.close(),
          throwsA(
            isA<RedirectException>().having(
              (error) => error.message,
              'message',
              'Server response has no Location header for redirect',
            ),
          ),
        );
        client.close(force: true);
      },
    );
  });

  test(
    'hands an unmocked redirect target to the network with its headers',
    () async {
      final seen = <Map<String, String?>>[];
      final server = await _serve((request) {
        seen.add(<String, String?>{
          'authorization': request.headers.value('authorization'),
          'x-trace': request.headers.value('x-trace'),
        });
        _answerJson(request, <String, Object?>{'path': request.uri.path});
      });
      final origin = 'http://127.0.0.1:${server.port}';
      final snapshot = await _run(
        <Map<String, Object?>>[
          _redirect('same-origin', '/same-origin', '$origin/echo'),
          _redirect(
            'cross-origin',
            '/cross-origin',
            'http://localhost:${server.port}/echo',
          ),
        ],
        () async {
          final client = HttpClient();
          for (final path in <String>['/same-origin', '/cross-origin']) {
            final request = await client.getUrl(Uri.parse('$origin$path'));
            request.headers.set('authorization', 'Bearer token');
            request.headers.set('x-trace', 'abc');
            final response = await request.close();
            expect(response.statusCode, 200, reason: path);
            expect(await _body(response), '{"path":"/echo"}', reason: path);
            // The real response lists its own hops; the mocked one is prepended.
            expect(response.redirects, hasLength(1), reason: path);
          }
          client.close(force: true);
        },
      );

      // Sensitive headers only survive a redirect that keeps the origin.
      expect(seen, <Map<String, String?>>[
        {'authorization': 'Bearer token', 'x-trace': 'abc'},
        {'authorization': null, 'x-trace': 'abc'},
      ]);
      expect(
        snapshot.entries.map((entry) => entry.mock?.rule).toList(),
        <String?>['same-origin', 'cross-origin'],
      );
      expect(snapshot.entries.map((entry) => entry.statusCode).toList(), <int?>[
        200,
        200,
      ]);
    },
  );
}
