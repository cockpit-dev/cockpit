import '../network/cockpit_http_mock_router.dart';
import 'cockpit_mock_http_rule.dart';
import 'cockpit_mock_rule_state.dart';
import 'cockpit_mock_scenario.dart';
import 'cockpit_mock_transport.dart';

/// The transport that answers HTTP requests from the `http` rules.
final class CockpitHttpMockTransport implements CockpitMockTransport {
  CockpitHttpMockRouter? _router;

  /// The rule answering the request, or null to reach the network.
  CockpitMockHttpRule? match(String method, Uri uri) =>
      _router?.match(method, uri);

  @override
  void install(CockpitMockScenario? scenario) {
    _router = scenario == null ? null : CockpitHttpMockRouter(scenario.http);
  }

  @override
  List<CockpitMockRuleState> get ruleStates =>
      _router?.ruleStates ?? const <CockpitMockRuleState>[];
}
