import 'dart:convert';
import 'dart:io';

import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_cockpit/src/mock/cockpit_mock_restart_record.dart';
import 'package:flutter_test/flutter_test.dart';

const _launched = CockpitMockScenario(
  name: 'launched',
  http: [CockpitMockHttpRule(id: 'a', path: '/a')],
);
const _recorded = CockpitMockScenario(
  name: 'recorded',
  http: [CockpitMockHttpRule(id: 'b', path: '/b')],
);

void main() {
  late Directory directory;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('cockpit-binding-mock-');
  });

  tearDown(() {
    directory.deleteSync(recursive: true);
  });

  FlutterCockpitBinding bind({
    String launchScenario = '',
    String launchId = 'launch-1',
  }) {
    final binding = FlutterCockpitBinding(
      FlutterCockpitConfiguration(
        httpNetworkObserver: const CockpitHttpNetworkObserverConfiguration(),
        remoteSession: CockpitRemoteSessionConfiguration(
          enabled: true,
          launchId: launchId,
        ),
        mockRestart: FlutterCockpitMockRestartConfiguration(
          launchScenario: launchScenario,
          directory: directory.path,
        ),
      ),
    );
    addTearDown(binding.dispose);
    return binding;
  }

  CockpitMockScenario? scenarioOf(FlutterCockpitBinding binding) =>
      binding.mockController!.scenario;

  CockpitMockRestartRecord record([String launchId = 'launch-1']) =>
      CockpitMockRestartRecord.open(
        launchId: launchId,
        directory: directory.path,
      )!;

  test('starts with the scenario the launch was compiled with', () {
    final binding = bind(launchScenario: jsonEncode(_launched.toJson()));

    expect(scenarioOf(binding), _launched);
    expect(scenarioOf(bind(launchId: 'launch-2')), isNull);
  });

  test('a fresh launch keeps its scenario for the isolates after it', () {
    bind(launchScenario: jsonEncode(_launched.toJson()));

    expect(record().exists, isTrue);
    expect(record().scenario, _launched);
    // Nothing to keep for a launch that starts without a scenario.
    bind(launchId: 'launch-2');
    expect(record('launch-2').exists, isFalse);
  });

  test('starts from what the session changed before a hot restart', () {
    final launchScenario = jsonEncode(_launched.toJson());

    record().write(_recorded);
    expect(scenarioOf(bind(launchScenario: launchScenario)), _recorded);

    record().write(null);
    expect(scenarioOf(bind(launchScenario: launchScenario)), isNull);
  });

  test('a broken define does not keep the application from starting', () {
    for (final launchScenario in <String>[
      '{',
      '[]',
      '{"scenario": "broken", "http": [{"id": "x", "status": 700}]}',
    ]) {
      expect(
        scenarioOf(bind(launchScenario: launchScenario)),
        isNull,
        reason: launchScenario,
      );
    }
  });

  test('without a launch id a change stays with the isolate', () {
    final binding = bind(launchId: '');

    binding.mockController!.apply(_launched);

    expect(scenarioOf(binding), _launched);
    expect(directory.listSync(), isEmpty);
  });

  test('the mock restart settings survive the public configuration', () {
    const configuration = FlutterCockpitConfiguration(
      mockRestart: FlutterCockpitMockRestartConfiguration(
        launchScenario: '{"scenario":"relay-degraded"}',
        directory: 'records',
      ),
    );
    final public = FlutterCockpitConfig.fromRuntimeConfiguration(configuration);

    expect(public.mockRestart, configuration.mockRestart);
    expect(public.toRuntimeConfiguration(), configuration);
    expect(public.copyWith(), public);
    expect(configuration.copyWith(), configuration);
    expect(
      configuration.copyWith(
        mockRestart: const FlutterCockpitMockRestartConfiguration(),
      ),
      isNot(configuration),
    );
  });
}
