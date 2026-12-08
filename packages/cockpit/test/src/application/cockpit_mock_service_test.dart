import 'dart:async';

import 'package:cockpit/src/application/cockpit_app_handle.dart';
import 'package:cockpit/src/application/cockpit_mock_service.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:test/test.dart';

final _app = CockpitAppHandle(
  appId: 'app-1',
  mode: CockpitAppMode.development,
  platform: 'macos',
  deviceId: 'macos',
  projectDir: '/tmp/project',
  target: 'lib/main.dart',
  baseUrl: 'http://127.0.0.1:43123',
  launchedAt: DateTime.utc(2026, 8, 4),
);

final _scenario = CockpitMockScenario.fromJson(const <String, Object?>{
  'scenario': 'relay-degraded',
  'http': <Object?>[
    <String, Object?>{'id': 'health', 'path': '/sync/health', 'status': 503},
  ],
});

CockpitMockResult _result(bool changed, {String? scenario}) =>
    CockpitMockResult(
      changed: changed,
      state: CockpitMockState(scenario: scenario),
    );

void main() {
  test('applies a scenario to the owned app endpoint', () async {
    Uri? baseUri;
    CockpitMockScenario? captured;
    Duration? timeout;
    bool? persisted;
    final service = CockpitMockService(
      apply: (uri, scenario, requestTimeout, {bool persist = true}) async {
        baseUri = uri;
        captured = scenario;
        timeout = requestTimeout;
        persisted = persist;
        return _result(true, scenario: scenario.name);
      },
    );

    final result = await service.apply(
      CockpitMockApplyRequest(
        app: _app,
        scenario: _scenario,
        timeout: const Duration(seconds: 45),
      ),
    );

    expect(baseUri, Uri.parse('http://127.0.0.1:43123'));
    expect(captured, _scenario);
    expect(timeout, const Duration(seconds: 45));
    // Recorded unless asked otherwise, so a restart finds the scenario again.
    expect(persisted, isTrue);
    expect(result.toJson(), {
      'changed': true,
      'scenario': 'relay-degraded',
      'http': [],
    });
  });

  test('a transient change asks the application not to record it', () async {
    final persisted = <bool>[];
    final service = CockpitMockService(
      apply: (_, scenario, _, {bool persist = true}) async {
        persisted.add(persist);
        return _result(true, scenario: scenario.name);
      },
      clear: (_, _, {bool persist = true}) async {
        persisted.add(persist);
        return _result(true);
      },
    );

    await service.apply(
      CockpitMockApplyRequest(
        app: _app,
        scenario: _scenario,
        timeout: const Duration(seconds: 45),
        persist: false,
      ),
    );
    await service.clear(
      CockpitMockClearRequest(
        app: _app,
        timeout: const Duration(seconds: 45),
        persist: false,
      ),
    );

    expect(persisted, <bool>[false, false]);
  });

  test('clears through the owned app endpoint', () async {
    Uri? baseUri;
    Duration? timeout;
    final service = CockpitMockService(
      clear: (uri, requestTimeout, {bool persist = true}) async {
        baseUri = uri;
        timeout = requestTimeout;
        return _result(false);
      },
    );

    final result = await service.clear(
      CockpitMockClearRequest(app: _app, timeout: const Duration(seconds: 30)),
    );

    expect(baseUri, Uri.parse('http://127.0.0.1:43123'));
    expect(timeout, const Duration(seconds: 30));
    expect(result.changed, isFalse);
    expect(result.state, CockpitMockState.inactive);
  });

  test('runs the changes of one session one after another', () async {
    final order = <String>[];
    final release = Completer<void>();
    final service = CockpitMockService(
      apply: (_, scenario, _, {bool persist = true}) async {
        order.add('apply ${scenario.name}');
        await release.future;
        return _result(true, scenario: scenario.name);
      },
      clear: (_, _, {bool persist = true}) async {
        order.add('clear');
        return _result(true, scenario: 'relay-degraded');
      },
    );
    final applyRequest = CockpitMockApplyRequest(
      app: _app,
      scenario: _scenario,
      timeout: const Duration(seconds: 30),
    );

    final applying = service.apply(applyRequest);
    final clearing = service.clear(
      CockpitMockClearRequest(app: _app, timeout: const Duration(seconds: 30)),
    );
    await Future<void>.delayed(Duration.zero);
    expect(order, <String>['apply relay-degraded']);

    release.complete();
    await applying;
    await clearing;
    expect(order, <String>['apply relay-degraded', 'clear']);
  });
}
