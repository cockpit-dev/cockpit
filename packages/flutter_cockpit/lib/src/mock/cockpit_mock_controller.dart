import 'cockpit_http_mock_transport.dart';
import 'cockpit_mock_http_rule.dart';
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
  CockpitMockController({required List<CockpitMockTransport> transports})
    : _transports = List<CockpitMockTransport>.unmodifiable(transports),
      _http = transports.whereType<CockpitHttpMockTransport>().firstOrNull;

  final List<CockpitMockTransport> _transports;
  final CockpitHttpMockTransport? _http;
  CockpitMockScenario? _scenario;

  /// The active scenario, or null when every request reaches the network.
  CockpitMockScenario? get scenario => _scenario;

  /// The HTTP rule answering the request, or null to reach the network.
  CockpitMockHttpRule? matchHttp(String method, Uri uri) =>
      _http?.match(method, uri);

  /// Makes [scenario] answer traffic.
  void apply(CockpitMockScenario scenario) {
    for (final transport in _transports) {
      transport.install(scenario);
    }
    _scenario = scenario;
  }

  /// Returns every transport to the real thing.
  ///
  /// Reports whether a scenario was active before.
  bool clear() {
    final wasActive = _scenario != null;
    for (final transport in _transports) {
      transport.install(null);
    }
    _scenario = null;
    return wasActive;
  }

  /// The active scenario with the hit count of every rule.
  CockpitMockState get state => CockpitMockState(
    scenario: _scenario?.name,
    http: _http?.ruleStates ?? const <CockpitMockRuleState>[],
  );
}
