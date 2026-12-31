import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:test/test.dart';

void main() {
  group('CockpitWorldHttpRule', () {
    test('normalizes method uppercase on construction and round-trips', () {
      final constructed = CockpitWorldHttpRule(
        id: 'cart-500',
        method: 'post',
        host: 'API.Example.com:8080',
        path: '/api/cart/**',
        query: const {'expand': 'items', 'empty': ''},
        matchHeaders: const {'X-Client': 'app'},
        matchBody: CockpitWorldHttpBodyMatch(
          jsonSubset: const [
            {'operationName': 'GetCart'},
          ],
        ),
        status: 500,
        headers: const {
          'X-Trace': ['abc'],
          'Set-Cookie': ['a=1', 'b=2'],
        },
        json: const {'message': 'upstream unavailable'},
        delayMs: 300,
        times: 2,
      );

      expect(constructed.method, 'POST');
      expect(constructed.host, 'api.example.com');
      expect(constructed.port, 8080);
      expect(constructed.matchHeaders, {'x-client': 'app'});
      expect(constructed.headers, {
        'x-trace': ['abc'],
        'set-cookie': ['a=1', 'b=2'],
      });
      expect(constructed.requiresDeferredMatch, isTrue);
      expect(
        constructed.implicitContentType,
        'application/json; charset=utf-8',
      );
      expect(constructed.encodedBody, '{"message":"upstream unavailable"}');
      expect(CockpitWorldHttpRule.fromJson(constructed.toJson()), constructed);
    });

    test('accepts String or List<String> headers in JSON', () {
      final rule = CockpitWorldHttpRule.fromJson(const {
        'id': 'h',
        'path': '/a',
        'headers': {
          'cache-control': 'no-store',
          'set-cookie': ['a=1', 'b=2'],
        },
        'body': 'plain',
      });
      expect(rule.headers, {
        'cache-control': ['no-store'],
        'set-cookie': ['a=1', 'b=2'],
      });
      expect(rule.implicitContentType, 'text/plain; charset=utf-8');
      expect(rule.encodedBody, 'plain');
    });

    test('supports IPv4, IPv6, domain, and optional ports', () {
      final ipv6 = CockpitWorldHttpRule.fromJson(const {
        'id': 'v6',
        'path': '/a',
        'host': '[::1]:8080',
      });
      expect((ipv6.host, ipv6.port), ('[::1]', 8080));
      expect(ipv6.toJson()['host'], '[::1]:8080');

      final ipv6Bare = CockpitWorldHttpRule.fromJson(const {
        'id': 'v6b',
        'path': '/a',
        'host': '[2001:DB8::1]',
      });
      expect((ipv6Bare.host, ipv6Bare.port), ('[2001:db8::1]', null));
      expect(ipv6Bare.toJson()['host'], '[2001:db8::1]');

      final ipv4 = CockpitWorldHttpRule.fromJson(const {
        'id': 'v4',
        'path': '/a',
        'host': '127.0.0.1:9000',
      });
      expect((ipv4.host, ipv4.port), ('127.0.0.1', 9000));
    });

    test('supports respond, patch, sse, and abort modes', () {
      final patch = CockpitWorldHttpRule.fromJson(const {
        'id': 'p',
        'path': '/api/orders/*',
        'mode': 'patch',
        'patch': {
          'set': {r'$.data.title': 'fixed'},
          'remove': [r'$.data.countdown'],
          'strict': true,
        },
      });
      expect(patch.status, isNull);
      expect(CockpitWorldHttpRule.fromJson(patch.toJson()), patch);

      final sse = CockpitWorldHttpRule.fromJson(const {
        'id': 's',
        'path': '/api/stream',
        'mode': 'sse',
        'events': [
          {'delayMs': 0, 'event': 'delta', 'id': '1', 'data': 'hi\nworld'},
          {'delayMs': 50, 'data': '[DONE]'},
        ],
      });
      expect(sse.status, 200);
      expect(CockpitWorldHttpRule.fromJson(sse.toJson()), sse);

      final abort = CockpitWorldHttpRule.fromJson(const {
        'id': 'a',
        'path': '/api/fail',
        'mode': 'abort',
        'times': null,
      });
      expect(abort.status, isNull);
      expect(abort.times, isNull);
      expect(CockpitWorldHttpRule.fromJson(abort.toJson()), abort);
    });

    test('supports formSubset and contains body matchers', () {
      final form = CockpitWorldHttpBodyMatch.fromJson(const {
        'formSubset': {'grant_type': 'password', 'scope': ''},
      });
      expect(CockpitWorldHttpBodyMatch.fromJson(form.toJson()), form);

      final contains = CockpitWorldHttpBodyMatch.fromJson(const {
        'contains': 'GetOrder',
      });
      expect(CockpitWorldHttpBodyMatch.fromJson(contains.toJson()), contains);
    });

    test(
      'rejects reserved framing headers, duplicate case-insensitive keys, and all control chars',
      () {
        for (final reserved in const [
          'content-length',
          'Content-Length',
          'transfer-encoding',
          'host',
          'connection',
          'upgrade',
        ]) {
          expect(
            () => CockpitWorldHttpRule.fromJson({
              'id': 'a',
              'path': '/a',
              'headers': {reserved: 'x'},
            }),
            throwsFormatException,
            reason: reserved,
          );
          expect(
            () => CockpitWorldHttpRule(
              id: 'a',
              path: '/a',
              headers: {
                reserved: const ['x'],
              },
            ),
            throwsFormatException,
            reason: 'ctor $reserved',
          );
        }

        expect(
          () => CockpitWorldHttpRule.fromJson(const {
            'id': 'a',
            'path': '/a',
            'headers': {'X-Foo': '1', 'x-foo': '2'},
          }),
          throwsFormatException,
        );
        expect(
          () => CockpitWorldHttpRule(
            id: 'a',
            path: '/a',
            headers: const {
              'X-Foo': ['1'],
              'x-foo': ['2'],
            },
          ),
          throwsFormatException,
        );
        expect(
          () => CockpitWorldHttpRule.fromJson(const {
            'id': 'a',
            'path': '/a',
            'matchHeaders': {'X-Foo': '1', 'x-foo': '2'},
          }),
          throwsFormatException,
        );

        for (final code in <int>[
          for (var c = 0; c <= 0x08; c += 1) c,
          0x0b,
          0x0c,
          for (var c = 0x0e; c <= 0x1f; c += 1) c,
          0x7f,
          0x0d,
          0x0a,
        ]) {
          final bad = 'a${String.fromCharCode(code)}b';
          expect(
            () => CockpitWorldHttpRule.fromJson({
              'id': 'a',
              'path': '/a',
              'headers': {'x-test': bad},
            }),
            throwsFormatException,
            reason: 'control char 0x${code.toRadixString(16)}',
          );
          expect(
            () => CockpitWorldHttpRule.fromJson({
              'id': 'a',
              'path': '/a',
              'matchHeaders': {'x-test': bad},
            }),
            throwsFormatException,
            reason: 'matchHeaders control char 0x${code.toRadixString(16)}',
          );
        }

        // HTAB is permitted in HTTP header field values per RFC 9110.
        expect(
          () => CockpitWorldHttpRule.fromJson(const {
            'id': 'a',
            'path': '/a',
            'headers': {'x-test': 'a\tb'},
          }),
          returnsNormally,
        );
      },
    );

    test('bounds inline body by UTF-8 byte length', () {
      expect(
        () => CockpitWorldHttpRule.fromJson({
          'id': 'a',
          'path': '/a',
          'body': 'a' * cockpitWorldInlineBodyMaximumBytes,
        }),
        returnsNormally,
      );
      expect(
        () => CockpitWorldHttpRule.fromJson({
          'id': 'a',
          'path': '/a',
          'body': '€' * (cockpitWorldInlineBodyMaximumBytes ~/ 3 + 1),
        }),
        throwsFormatException,
      );
    });

    test(
      'constructor rejects explicit status on abort/patch and host conflicts',
      () {
        expect(
          () => CockpitWorldHttpRule(
            id: 'a',
            path: '/a',
            mode: CockpitWorldHttpMode.abort,
            status: 200,
          ),
          throwsFormatException,
        );
        expect(
          () => CockpitWorldHttpRule(
            id: 'a',
            path: '/a',
            mode: CockpitWorldHttpMode.patch,
            patch: CockpitWorldHttpPatch(remove: const [r'$.a']),
            status: 200,
          ),
          throwsFormatException,
        );
        expect(
          () => CockpitWorldHttpRule(
            id: 'a',
            path: '/a',
            host: 'example.com:8080',
            port: 9090,
          ),
          throwsFormatException,
        );
        expect(
          () => CockpitWorldHttpRule(id: 'a', path: '/a', port: 8080),
          throwsFormatException,
        );
      },
    );

    test(
      'CockpitWorldSseEvent constructor rejects whitespace-only event and id',
      () {
        expect(
          () => CockpitWorldSseEvent(event: '   ', data: 'ok'),
          throwsFormatException,
        );
        expect(
          () => CockpitWorldSseEvent(id: '\t ', data: 'ok'),
          throwsFormatException,
        );
        expect(
          () => CockpitWorldSseEvent(event: 'delta', id: '1', data: 'ok'),
          returnsNormally,
        );
      },
    );
  });
}
