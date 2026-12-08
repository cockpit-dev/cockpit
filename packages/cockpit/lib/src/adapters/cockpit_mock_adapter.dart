import 'package:cockpit_protocol/cockpit_protocol.dart';

/// Changes which HTTP requests an application answers from a mock scenario.
///
/// A case run owns the changes it makes: they last for the run, never reach
/// the declaration the next launch starts from, and [restore] settles the
/// application when the run ends.
abstract interface class CockpitMockAdapter {
  /// Makes [scenario] answer requests in place of the real network.
  Future<CockpitMockResult> apply(
    CockpitMockScenario scenario, {
    required Duration timeout,
  });

  /// Makes the application reach the real network again.
  Future<CockpitMockResult> clear({required Duration timeout});

  /// Leaves the application with the scenario declared for its target, or
  /// reaching the real network when it declares none.
  Future<CockpitMockResult> restore({required Duration timeout});
}
