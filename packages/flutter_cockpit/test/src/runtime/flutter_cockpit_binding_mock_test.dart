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

  FlutterCockpitConfiguration configuration({
    String launchScenario = '',
    String launchId = 'launch-1',
  }) => FlutterCockpitConfiguration(
    httpNetworkObserver: const CockpitHttpNetworkObserverConfiguration(),
    remoteSession: CockpitRemoteSessionConfiguration(
      enabled: true,
      launchId: launchId,
    ),
    mockRestart: FlutterCockpitMockRestartConfiguration(
      launchScenario: launchScenario,
      directory: directory.path,
    ),
  );

  FlutterCockpitBinding bind({
    String launchScenario = '',
    String launchId = 'launch-1',
  }) {
    final binding = FlutterCockpitBinding(
      configuration(launchScenario: launchScenario, launchId: launchId),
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

  test('a binding configured after it was started keeps the launch', () {
    // Reading the binding, as creating a navigator observer does, starts it
    // from the default configuration, which knows of no launch.
    final binding = FlutterCockpitBinding(const FlutterCockpitConfiguration());
    addTearDown(binding.dispose);
    final launchScenario = jsonEncode(_launched.toJson());

    binding.updateConfiguration(configuration(launchScenario: launchScenario));
    expect(scenarioOf(binding), _launched);
    expect(record().scenario, _launched);

    binding.mockController!.apply(_recorded);
    expect(record().scenario, _recorded);
    expect(scenarioOf(bind(launchScenario: launchScenario)), _recorded);
  });

  test('a binding configured after it was started yields to the record', () {
    final launchScenario = jsonEncode(_launched.toJson());
    record().write(null);

    final binding = FlutterCockpitBinding(const FlutterCockpitConfiguration());
    addTearDown(binding.dispose);
    binding.updateConfiguration(configuration(launchScenario: launchScenario));

    // The session cleared the compiled-in scenario before the restart.
    expect(scenarioOf(binding), isNull);
  });

  test('configuring the same launch again keeps what the session changed', () {
    final launchScenario = jsonEncode(_launched.toJson());
    final binding = bind(launchScenario: launchScenario, launchId: '');
    binding.mockController!.apply(_recorded);

    binding.updateConfiguration(
      configuration(launchScenario: launchScenario, launchId: ''),
    );

    expect(scenarioOf(binding), _recorded);
  });

  test('the application configuration reaches a binding read before it', () {
    addTearDown(FlutterCockpit.dispose);
    FlutterCockpit.initialize();

    FlutterCockpit.initialize(
      configuration(launchScenario: jsonEncode(_launched.toJson())),
    );
    FlutterCockpit.binding.mockController!.apply(_recorded);

    expect(record().scenario, _recorded);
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
