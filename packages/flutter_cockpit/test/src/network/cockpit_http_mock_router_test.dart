import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:flutter_cockpit/src/mock/cockpit_http_mock_transport.dart';
import 'package:flutter_cockpit/src/mock/cockpit_mock_controller.dart';
import 'package:flutter_cockpit/src/mock/cockpit_mock_restart_record.dart';
import 'package:flutter_cockpit/src/mock/cockpit_mock_transport.dart';
import 'package:flutter_cockpit/src/network/cockpit_http_mock_router.dart';
import 'package:test/test.dart';

CockpitMockHttpRule _rule(
  String id,
  String path, {
  Map<String, Object?> extra = const {},
}) => CockpitMockHttpRule.fromJson(<String, Object?>{
  'id': id,
  'path': path,
  ...extra,
});

void main() {
  group('CockpitHttpMockRouter', () {
    test('answers from the first matching rule in document order', () {
      final router = CockpitHttpMockRouter(<CockpitMockHttpRule>[
        _rule('exact', '/api/items'),
        _rule('segment', '/api/*'),
      ]);
      String? answer(String url) => router.match('GET', Uri.parse(url))?.id;

      expect(answer('http://a.test/api/items'), 'exact');
      expect(answer('http://a.test/api/other'), 'segment');
      expect(answer('http://a.test/api/other/1'), isNull);
      expect(answer('http://a.test/other'), isNull);
    });

    test('keeps a wildcard within a segment unless it doubles', () {
      final router = CockpitHttpMockRouter(<CockpitMockHttpRule>[
        _rule('file', '/assets/*.json'),
        _rule('deep', '/api/**'),
        _rule('root', '/'),
      ]);
      String? answer(String url) => router.match('GET', Uri.parse(url))?.id;

      expect(answer('http://a.test/assets/config.json'), 'file');
      expect(answer('http://a.test/assets/a/config.json'), isNull);
      expect(answer('http://a.test/api/a/b'), 'deep');
      expect(answer('http://a.test/api'), isNull);
      expect(answer('http://a.test/'), 'root');
      expect(answer('http://a.test'), 'root');
    });

    test('narrows a rule by method, host, port, and query', () {
      final router = CockpitHttpMockRouter(<CockpitMockHttpRule>[
        _rule(
          'pinned',
          '/x',
          extra: {
            'method': 'POST',
            'host': 'API.test:8080',
            'query': {'page': '2'},
          },
        ),
      ]);
      CockpitMockHttpRule? rule(String method, String url) =>
          router.match(method, Uri.parse(url));

      expect(rule('post', 'http://api.test:8080/x?page=2')?.id, 'pinned');
      expect(rule('GET', 'http://api.test:8080/x?page=2'), isNull);
      expect(rule('POST', 'http://other.test:8080/x?page=2'), isNull);
      expect(rule('POST', 'http://api.test/x?page=2'), isNull);
      expect(rule('POST', 'http://api.test:8080/x'), isNull);
      expect(rule('POST', 'http://api.test:8080/x?page=1'), isNull);
    });

    test('stops answering after `times` and reports the hits', () {
      final router = CockpitHttpMockRouter(<CockpitMockHttpRule>[
        _rule('once', '/x', extra: {'times': 2}),
      ]);
      final uri = Uri.parse('http://a.test/x');

      expect(router.match('GET', uri)?.id, 'once');
      expect(router.match('GET', uri)?.id, 'once');
      expect(router.match('GET', uri), isNull);
      expect(router.ruleStates.map((rule) => rule.toJson()).toList(), [
        {'id': 'once', 'hits': 2},
      ]);
    });
  });

  group('CockpitMockController', () {
    final controller = CockpitMockController(
      transports: <CockpitMockTransport>[CockpitHttpMockTransport()],
    );
    final launched = _scenario('launched');
    final recorded = _scenario('recorded');

    test('applies a scenario over the previous one and clears', () {
      expect(controller.state.toJson(), {'http': []});

      controller.apply(_scenario('first', rule: 'x'));
      expect(controller.matchHttp('GET', Uri.parse('http://h/x'))?.id, 'x');

      controller.apply(_scenario('second', rule: 'y'));
      expect(controller.matchHttp('GET', Uri.parse('http://h/x')), isNull);
      expect(controller.state.scenario, 'second');

      expect(controller.clear(), isTrue);
      expect(controller.scenario, isNull);
      expect(controller.state, CockpitMockState.inactive);
      expect(controller.matchHttp('GET', Uri.parse('http://h/y')), isNull);
      expect(controller.clear(), isFalse);
    });

    test('a hot restart finds the scenario the session left', () {
      final directory = Directory.systemTemp.createTempSync('cockpit-mock-');
      addTearDown(() => directory.deleteSync(recursive: true));
      CockpitMockController restarted({String? launchScenario}) =>
          CockpitMockController(
            transports: <CockpitMockTransport>[CockpitHttpMockTransport()],
            restartRecord: CockpitMockRestartRecord.open(
              launchId: 'launch-1',
              directory: directory.path,
            ),
          )..restore(
            launchScenario: launchScenario == null
                ? null
                : _scenario(launchScenario),
          );

      // A fresh launch: nothing is recorded, so the compiled-in scenario stands.
      expect(restarted(launchScenario: launched.name).scenario, launched);
      expect(restarted().scenario, isNull);

      // What the session changed outranks the compiled-in scenario.
      restarted(launchScenario: launched.name).apply(recorded);
      final afterRestart = restarted(launchScenario: launched.name);
      expect(afterRestart.scenario, recorded);
      expect(
        afterRestart.matchHttp('GET', Uri.parse('http://h/x')),
        recorded.http.single,
      );

      // A clear is a change too: the old scenario must not come back.
      expect(afterRestart.clear(), isTrue);
      expect(restarted(launchScenario: launched.name).scenario, isNull);

      // Nor when the launch is named only after the compiled-in scenario
      // was already put in effect.
      final late = CockpitMockController(
        transports: <CockpitMockTransport>[CockpitHttpMockTransport()],
      )..restore(launchScenario: launched);
      late.attachRestartRecord(
        CockpitMockRestartRecord.open(
          launchId: 'launch-1',
          directory: directory.path,
        ),
        launchScenario: launched,
      );
      expect(late.scenario, isNull);
    });

    test('a transient change leaves the record to the next restart', () {
      final directory = Directory.systemTemp.createTempSync('cockpit-mock-');
      addTearDown(() => directory.deleteSync(recursive: true));
      CockpitMockController restarted() => CockpitMockController(
        transports: <CockpitMockTransport>[CockpitHttpMockTransport()],
        restartRecord: CockpitMockRestartRecord.open(
          launchId: 'launch-1',
          directory: directory.path,
        ),
      )..restore(launchScenario: launched);

      final session = restarted();
      session.apply(recorded);
      session.apply(_scenario('transient', rule: 't'), persist: false);
      expect(session.state.scenario, 'transient');
      expect(restarted().scenario, recorded);

      expect(session.clear(persist: false), isTrue);
      expect(session.scenario, isNull);
      expect(restarted().scenario, recorded);
    });

    test('a change that cannot be recorded is not made', () {
      final blocker = File(
        '${Directory.systemTemp.createTempSync().path}/blocker',
      )..writeAsStringSync('');
      final controller = CockpitMockController(
        transports: <CockpitMockTransport>[CockpitHttpMockTransport()],
        restartRecord: CockpitMockRestartRecord.open(
          launchId: 'launch-1',
          directory: blocker.path,
        ),
      )..apply(recorded, persist: false);

      expect(
        () => controller.apply(launched),
        throwsA(isA<FileSystemException>()),
      );
      expect(() => controller.clear(), throwsA(isA<FileSystemException>()));
      expect(controller.state.scenario, 'recorded');
    });
  });
}

CockpitMockScenario _scenario(String name, {String rule = 'x'}) {
  return CockpitMockScenario.fromJson(<String, Object?>{
    'scenario': name,
    'http': [
      {'id': rule, 'path': '/$rule'},
    ],
  });
}
