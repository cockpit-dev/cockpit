import 'cockpit_mock_rule_state.dart';
import 'cockpit_mock_scenario.dart';

/// One kind of traffic a mock scenario can answer inside the application.
///
/// A scenario groups its rules by transport and a transport owns the group it
/// is registered for. HTTP is the only transport today. A platform channel or
/// FFI transport implements this interface and joins a
/// `CockpitMockController` the same way.
abstract interface class CockpitMockTransport {
  /// Makes the transport answer from [scenario], or from nothing when null.
  void install(CockpitMockScenario? scenario);

  /// Every installed rule with the number of requests it answered.
  List<CockpitMockRuleState> get ruleStates;
}
