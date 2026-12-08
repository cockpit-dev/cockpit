import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:test/test.dart';

void main() {
  group('CockpitMockHttpRule', () {
    test('round-trips a fully declared rule', () {
      final rule = CockpitMockHttpRule.fromJson(const {
        'id': 'cart-500',
        'method': 'get',
        'host': 'API.Example.com:8080',
        'path': '/api/cart/**',
        'query': {'expand': 'items'},
        'status': 500,
        'headers': {
          'X-Trace': 'abc',
          'content-type': 'application/problem+json',
        },
        'body': {'message': 'upstream unavailable'},
        'delayMs': 300,
        'times': 2,
      });

      expect(rule.method, 'GET');
      expect(rule.host, 'api.example.com');
      expect(rule.port, 8080);
      expect(rule.headers.keys, ['x-trace', 'content-type']);
      expect(rule.toJson(), {
        'id': 'cart-500',
        'path': '/api/cart/**',
        'method': 'GET',
        'host': 'api.example.com:8080',
        'query': {'expand': 'items'},
        'status': 500,
        'headers': {
          'x-trace': 'abc',
          'content-type': 'application/problem+json',
        },
        'body': {'message': 'upstream unavailable'},
        'delayMs': 300,
        'times': 2,
      });
      expect(CockpitMockHttpRule.fromJson(rule.toJson()), rule);
    });

    test('applies defaults to a minimal rule', () {
      final rule = CockpitMockHttpRule.fromJson(const {
        'id': 'health',
        'path': '/sync/health',
      });

      expect(rule.toJson(), {'id': 'health', 'path': '/sync/health'});
      expect(rule.method, isNull);
      expect(rule.host, isNull);
      expect(rule.port, isNull);
      expect(rule.query, isEmpty);
      expect(rule.status, 200);
      expect(rule.headers, isEmpty);
      expect(rule.body, isNull);
      expect(rule.encodedBody, '');
      expect(rule.implicitContentType, isNull);
      expect(rule.delayMs, 0);
      expect(rule.times, isNull);
      expect(rule.abort, isFalse);
    });

    test('encodes JSON bodies and raw text bodies', () {
      CockpitMockHttpRule decode(Object? body) =>
          CockpitMockHttpRule.fromJson({'id': 'a', 'path': '/a', 'body': body});

      expect(
        decode({
          'b': [1],
        }).encodedBody,
        '{"b":[1]}',
      );
      expect(
        decode({
          'b': [1],
        }).implicitContentType,
        'application/json; charset=utf-8',
      );
      expect(decode([1]).encodedBody, '[1]');
      expect(decode(3.5).encodedBody, '3.5');
      expect(decode('plain').encodedBody, 'plain');
      expect(decode('plain').implicitContentType, 'text/plain; charset=utf-8');
      expect(decode('').encodedBody, '');
    });

    test('separates the host from an optional port', () {
      final any = CockpitMockHttpRule.fromJson(const {
        'id': 'a',
        'path': '/a',
        'host': 'example.com',
      });
      final pinned = CockpitMockHttpRule.fromJson(const {
        'id': 'a',
        'path': '/a',
        'host': 'LOCALHOST:3000',
      });

      expect((any.host, any.port), ('example.com', null));
      expect(any.toJson()['host'], 'example.com');
      expect((pinned.host, pinned.port), ('localhost', 3000));
      expect(pinned.toJson()['host'], 'localhost:3000');
    });

    test('keeps an aborting rule free of response fields', () {
      final rule = CockpitMockHttpRule.fromJson(const {
        'id': 'a',
        'path': '/a',
        'abort': true,
        'delayMs': 2000,
      });

      expect(rule.toJson(), {
        'id': 'a',
        'path': '/a',
        'delayMs': 2000,
        'abort': true,
      });
      for (final response in <Map<String, Object?>>[
        {'status': 500},
        {'body': 'x'},
        {
          'headers': {'x': 'y'},
        },
      ]) {
        expect(
          () => CockpitMockHttpRule.fromJson({
            'id': 'a',
            'path': '/a',
            'abort': true,
            ...response,
          }),
          throwsFormatException,
        );
      }
    });

    test('rejects malformed rules', () {
      final cases = <String, Map<String, Object?>>{
        'missing id': {'path': '/a'},
        'missing path': {'id': 'a'},
        'unknown field': {'id': 'a', 'path': '/a', 'retry': true},
        'relative path': {'id': 'a', 'path': 'api/a'},
        'empty path': {'id': 'a', 'path': ''},
        'query in path': {'id': 'a', 'path': '/a?b=1'},
        'fragment in path': {'id': 'a', 'path': '/a#b'},
        'backslash in path': {'id': 'a', 'path': r'/a\b'},
        'whitespace in path': {'id': 'a', 'path': '/a b'},
        'triple wildcard': {'id': 'a', 'path': '/a***'},
        'invalid method': {'id': 'a', 'path': '/a', 'method': 'G E T'},
        'invalid host': {'id': 'a', 'path': '/a', 'host': 'http://a.com'},
        'zero port': {'id': 'a', 'path': '/a', 'host': 'a.com:0'},
        'large port': {'id': 'a', 'path': '/a', 'host': 'a.com:70000'},
        'bracketed host': {'id': 'a', 'path': '/a', 'host': '[::1]:8080'},
        'status below 200': {'id': 'a', 'path': '/a', 'status': 199},
        'status above 599': {'id': 'a', 'path': '/a', 'status': 600},
        'string status': {'id': 'a', 'path': '/a', 'status': '500'},
        'body on 204': {'id': 'a', 'path': '/a', 'status': 204, 'body': 'x'},
        'body on 304': {'id': 'a', 'path': '/a', 'status': 304, 'body': {}},
        'invalid header name': {
          'id': 'a',
          'path': '/a',
          'headers': {'x y': 'z'},
        },
        'header line break': {
          'id': 'a',
          'path': '/a',
          'headers': {'x': 'a\r\nb'},
        },
        'reserved header': {
          'id': 'a',
          'path': '/a',
          'headers': {'Content-Length': '3'},
        },
        'numeric query value': {
          'id': 'a',
          'path': '/a',
          'query': {'a': 1},
        },
        'list query': {
          'id': 'a',
          'path': '/a',
          'query': ['a'],
        },
        'negative delay': {'id': 'a', 'path': '/a', 'delayMs': -1},
        'excessive delay': {'id': 'a', 'path': '/a', 'delayMs': 60001},
        'zero times': {'id': 'a', 'path': '/a', 'times': 0},
      };

      for (final entry in cases.entries) {
        expect(
          () => CockpitMockHttpRule.fromJson(entry.value),
          throwsFormatException,
          reason: entry.key,
        );
      }
    });

    test('accepts boundary values', () {
      CockpitMockHttpRule rule(Map<String, Object?> fields) =>
          CockpitMockHttpRule.fromJson({'id': 'a', ...fields});

      for (final pattern in ['/', '/a/*', '/**', '/*.json', '/a/**/b']) {
        expect(rule({'path': pattern}).path, pattern);
      }
      expect(rule({'path': '/a', 'status': 204}).status, 204);
      expect(
        rule({'path': '/a', 'delayMs': cockpitMockDelayMaximumMs}).delayMs,
        cockpitMockDelayMaximumMs,
      );
      expect(rule({'path': '/a', 'times': 1}).times, 1);
      expect(rule({'path': '/a', 'host': 'a.io:65535'}).port, 65535);
    });

    test('bounds a body by UTF-8 bytes', () {
      CockpitMockHttpRule decode(String body) =>
          CockpitMockHttpRule.fromJson({'id': 'a', 'path': '/a', 'body': body});

      expect(() => decode('a' * cockpitMockBodyMaximumBytes), returnsNormally);
      expect(
        () => decode('a' * (cockpitMockBodyMaximumBytes + 1)),
        throwsFormatException,
      );
      expect(
        () => decode('€' * (cockpitMockBodyMaximumBytes ~/ 3 + 1)),
        throwsFormatException,
      );
    });
  });
}
