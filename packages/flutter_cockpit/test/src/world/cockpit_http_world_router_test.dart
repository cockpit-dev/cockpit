import 'dart:io';

import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_cockpit/src/world/cockpit_http_world_headers.dart';
import 'package:flutter_cockpit/src/world/cockpit_http_world_router.dart';
import 'package:test/test.dart';

CockpitWorldHttpRule _rule(
  String id,
  String path, {
  String? method,
  String? host,
  Map<String, String> query = const <String, String>{},
  int? times,
}) => CockpitWorldHttpRule(
  id: id,
  path: path,
  method: method,
  host: host,
  query: query,
  times: times,
);

void main() {
  group('CockpitHttpWorldRouter', () {
    test('matches document order, single-segment *, and cross-segment **', () {
      final router = CockpitHttpWorldRouter(
        worldName: 'glob',
        unmatchedPolicy: CockpitWorldUnmatchedPolicy.passthrough,
        rules: <CockpitWorldHttpRule>[
          _rule('exact', '/api/items'),
          _rule('segment', '/api/*'),
          _rule('file', '/assets/*.json'),
          _rule('deep', '/deep/**'),
          _rule('root', '/'),
        ],
      );

      String? hit(String url) =>
          switch (router.evaluateHead('GET', Uri.parse(url))) {
            CockpitHttpRouteMatched(:final routed) => routed.rule.id,
            _ => null,
          };

      expect(hit('http://a.test/api/items'), 'exact');
      expect(hit('http://a.test/api/other'), 'segment');
      expect(hit('http://a.test/api/other/1'), isNull);
      expect(hit('http://a.test/assets/config.json'), 'file');
      expect(hit('http://a.test/assets/sub/config.json'), isNull);
      expect(hit('http://a.test/deep/a/b/c'), 'deep');
      expect(hit('http://a.test/deep'), isNull);
      expect(hit('http://a.test/'), 'root');
      expect(hit('http://a.test'), 'root');
    });

    test(
      'normalizes lowercase method, IPv6 host/port, and malformed query',
      () {
        final router = CockpitHttpWorldRouter(
          worldName: 'net',
          unmatchedPolicy: CockpitWorldUnmatchedPolicy.passthrough,
          rules: <CockpitWorldHttpRule>[
            _rule('ipv6', '/rpc', method: 'post', host: '[::1]:8080'),
            _rule('q', '/search', query: const <String, String>{'q': 'ok'}),
          ],
        );

        final hitIpv6 = router.evaluateHead(
          'post',
          Uri.parse('http://[::1]:8080/rpc?bad=%ZZ'),
        );
        expect(hitIpv6, isA<CockpitHttpRouteMatched>());
        expect((hitIpv6 as CockpitHttpRouteMatched).routed.rule.id, 'ipv6');

        final missPort = router.evaluateHead(
          'POST',
          Uri.parse('http://[::1]:9090/rpc'),
        );
        expect(missPort, isA<CockpitHttpRouteUnmatched>());

        // Malformed query on a rule that inspects query does not throw.
        final malformedQuery = router.evaluateHead(
          'GET',
          Uri.parse('http://a.test/search?bad=%ZZ'),
        );
        expect(malformedQuery, isA<CockpitHttpRouteUnmatched>());
        expect(
          (malformedQuery as CockpitHttpRouteUnmatched)
              .hints
              .single
              .mismatchField,
          CockpitWorldMismatchField.query,
        );
      },
    );

    test('evaluates 2048-char adversarial glob without ReDoS in <5ms', () {
      // 2048-char alternating wildcard pattern that explodes backtracking NFAs.
      final buffer = StringBuffer('/');
      while (buffer.length < 2047) {
        buffer.write('a*');
      }
      buffer.write('b');
      final pattern = buffer.toString();
      expect(pattern.length, 2048);
      final targetPath = '/${'a' * 2047}';

      final router = CockpitHttpWorldRouter(
        worldName: 'redos',
        unmatchedPolicy: CockpitWorldUnmatchedPolicy.passthrough,
        rules: <CockpitWorldHttpRule>[_rule('evil', pattern)],
      );
      final uri = Uri.parse('http://a.test$targetPath');

      final stopwatch = Stopwatch()..start();
      final decision = router.evaluateHead('GET', uri);
      stopwatch.stop();

      expect(decision, isA<CockpitHttpRouteUnmatched>());
      expect(stopwatch.elapsedMilliseconds, lessThan(5));
    });

    test('reports exhausted and head near-miss unmatchedHints', () {
      final router = CockpitHttpWorldRouter(
        worldName: 'hints',
        unmatchedPolicy: CockpitWorldUnmatchedPolicy.passthrough,
        rules: <CockpitWorldHttpRule>[
          _rule('once', '/api/orders', method: 'POST', times: 1),
        ],
      );
      final uri = Uri.parse('http://a.test/api/orders');
      expect(router.evaluateHead('POST', uri), isA<CockpitHttpRouteMatched>());

      final exhausted =
          router.evaluateHead('POST', uri) as CockpitHttpRouteUnmatched;
      expect(
        exhausted.hints.single.mismatchField,
        CockpitWorldMismatchField.exhausted,
      );

      final wrongMethod =
          router.evaluateHead('GET', uri) as CockpitHttpRouteUnmatched;
      expect(
        wrongMethod.hints.single.mismatchField,
        CockpitWorldMismatchField.method,
      );
    });
  });

  group('CockpitHttpWorldHeaders', () {
    test('handles contentLength=0, framing exclusivity, and remove sync', () {
      final headers = CockpitHttpWorldHeaders();
      headers.contentLength = 0;
      expect(headers.contentLength, 0);
      expect(headers.value(HttpHeaders.contentLengthHeader), '0');

      headers.chunkedTransferEncoding = true;
      expect(headers.chunkedTransferEncoding, isTrue);
      expect(headers.contentLength, -1);
      expect(headers.value(HttpHeaders.contentLengthHeader), isNull);

      headers.contentLength = 12;
      expect(headers.chunkedTransferEncoding, isFalse);
      expect(headers.value(HttpHeaders.transferEncodingHeader), isNull);

      headers.remove(HttpHeaders.contentLengthHeader, '12');
      expect(headers.contentLength, -1);
    });

    test(
      'parses host:port and IPv6 host without persistentConnection clobbering host',
      () {
        final headers = CockpitHttpWorldHeaders();
        headers.set('host', 'api.example.com:8443');
        expect(headers.host, 'api.example.com');
        expect(headers.port, 8443);

        headers.persistentConnection = false;
        expect(headers.value(HttpHeaders.connectionHeader), 'close');
        expect(headers.value(HttpHeaders.hostHeader), 'api.example.com:8443');

        headers.set('host', '[::1]:9000');
        expect(headers.host, '[::1]');
        expect(headers.port, 9000);
        expect(headers.value(HttpHeaders.hostHeader), '[::1]:9000');
      },
    );

    test('rejects all RFC-02 control characters and enforces immutability', () {
      final headers = CockpitHttpWorldHeaders();
      for (final bad in <String>[
        'a\rb',
        'a\nb',
        'a\x00b',
        'a\x08b',
        'a\x7fb',
      ]) {
        expect(
          () => headers.set('x-test', bad),
          throwsA(isA<FormatException>()),
        );
      }

      headers.set('x-ok', 'value');
      headers.freeze();
      expect(() => headers.set('x-ok', 'other'), throwsA(isA<HttpException>()));
      expect(headers.value('x-ok'), 'value');
    });
  });
}
