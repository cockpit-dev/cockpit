import 'cockpit_http_mock_transport.dart';
import 'cockpit_mock_http_rule.dart';
import 'cockpit_mock_restart_record.dart';
import 'cockpit_mock_rule_state.dart';
import 'cockpit_mock_scenario.dart';
import 'cockpit_mock_state.dart';
import 'cockpit_mock_transport.dart';

/// Installs mock scenarios in the running application.
///
/// The controller is the single entry point for the remote session and for
/// whatever else drives mocks. Applying a scenario replaces the whole active
/// state, so the transports never answer from two scenarios at once.
final class CockpitMockController {
  /// Creates a controller driving [transports].
  ///
  /// With a [restartRecord], changes are kept for the next isolate of the
  /// same launch. See [restore].
  CockpitMockController({
    required List<CockpitMockTransport> transports,
    CockpitMockRestartRecord? restartRecord,
  }) : _transports = List<CockpitMockTransport>.unmodifiable(transports),
       _http = transports.whereType<CockpitHttpMockTransport>().firstOrNull,
       _restartRecord = restartRecord;

  final List<CockpitMockTransport> _transports;
  final CockpitHttpMockTransport? _http;
  final CockpitMockRestartRecord? _restartRecord;
  CockpitMockScenario? _scenario;

  /// The active scenario, or null when every request reaches the network.
  CockpitMockScenario? get scenario => _scenario;

  /// The HTTP rule answering the request, or null to reach the network.
  CockpitMockHttpRule? matchHttp(String method, Uri uri) =>
      _http?.match(method, uri);

  /// Starts from the scenario this launch has in effect.
  ///
  /// What the session last changed outranks [launchScenario], the one
  /// compiled into the launch: a hot restart still carries that older define,
  /// and a clear is a change too. Without a record, as after a fresh launch,
  /// [launchScenario] stands. Call it before the application makes requests.
  void restore({CockpitMockScenario? launchScenario}) {
    final record = _restartRecord;
    final scenario = record?.exists == true ? record!.scenario : launchScenario;
    if (scenario != null) {
      _install(scenario);
    }
  }

  /// Makes [scenario] answer traffic.
  ///
  /// The change outlives a hot restart unless [persist] is false, which keeps
  /// it to this isolate.
  void apply(CockpitMockScenario scenario, {bool persist = true}) {
    if (persist) {
      // Recorded first: a failed write leaves the active scenario, and what
      // a restart would restore, as they were.
      _restartRecord?.write(scenario);
    }
    _install(scenario);
  }

  /// Returns every transport to the real thing.
  ///
  /// Reports whether a scenario was active before. Like [apply], the change
  /// outlives a hot restart unless [persist] is false.
  bool clear({bool persist = true}) {
    if (persist) {
      _restartRecord?.write(null);
    }
    final wasActive = _scenario != null;
    _install(null);
    return wasActive;
  }

  void _install(CockpitMockScenario? scenario) {
    for (final transport in _transports) {
      transport.install(scenario);
    }
    _scenario = scenario;
  }

  /// The active scenario with the hit count of every rule.
  CockpitMockState get state => CockpitMockState(
    scenario: _scenario?.name,
    http: _http?.ruleStates ?? const <CockpitMockRuleState>[],
  );
}
