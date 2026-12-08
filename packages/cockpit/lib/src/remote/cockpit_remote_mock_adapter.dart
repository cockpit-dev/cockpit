import 'package:cockpit_protocol/cockpit_protocol.dart';

import '../adapters/cockpit_mock_adapter.dart';
import 'cockpit_remote_session_client.dart';

/// Mocks an application that runs the flutter_cockpit bridge.
///
/// Every change is transient: the application does not keep it for a hot
/// restart, so a run cannot outlive its own mock steps.
final class CockpitRemoteMockAdapter implements CockpitMockAdapter {
  CockpitRemoteMockAdapter({
    required CockpitRemoteSessionClient client,
    required Future<CockpitMockScenario?> Function() declaredScenario,
  }) : _client = client,
       _declaredScenario = declaredScenario;

  final CockpitRemoteSessionClient _client;
  final Future<CockpitMockScenario?> Function() _declaredScenario;

  @override
  Future<CockpitMockResult> apply(
    CockpitMockScenario scenario, {
    required Duration timeout,
  }) => _client.applyMock(scenario, requestTimeout: timeout, persist: false);

  @override
  Future<CockpitMockResult> clear({required Duration timeout}) =>
      _client.clearMock(requestTimeout: timeout, persist: false);

  @override
  Future<CockpitMockResult> restore({required Duration timeout}) async {
    final declared = await _declaredScenario();
    return declared == null
        ? clear(timeout: timeout)
        : apply(declared, timeout: timeout);
  }
}
