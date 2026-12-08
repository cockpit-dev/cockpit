import 'package:cockpit_protocol/cockpit_protocol.dart';

import '../remote/cockpit_remote_session_client.dart';
import 'cockpit_app_handle.dart';
import 'cockpit_interactive_session_lock.dart';

typedef CockpitRemoteMockApply =
    Future<CockpitMockResult> Function(
      Uri baseUri,
      CockpitMockScenario scenario,
      Duration requestTimeout, {
      bool persist,
    });

typedef CockpitRemoteMockClear =
    Future<CockpitMockResult> Function(
      Uri baseUri,
      Duration requestTimeout, {
      bool persist,
    });

/// Asks for [scenario] in an application.
///
/// The application records the change for a hot restart unless [persist] is
/// false, which keeps it to the isolate that is running.
final class CockpitMockApplyRequest {
  const CockpitMockApplyRequest({
    required this.app,
    required this.scenario,
    required this.timeout,
    this.persist = true,
  });

  final CockpitAppHandle app;
  final CockpitMockScenario scenario;
  final Duration timeout;
  final bool persist;
}

/// Asks an application to reach the real network again, recorded for a hot
/// restart unless [persist] is false.
final class CockpitMockClearRequest {
  const CockpitMockClearRequest({
    required this.app,
    required this.timeout,
    this.persist = true,
  });

  final CockpitAppHandle app;
  final Duration timeout;
  final bool persist;
}

final class CockpitMockService {
  CockpitMockService({
    CockpitRemoteMockApply? apply,
    CockpitRemoteMockClear? clear,
    CockpitInteractiveSessionLock? sessionLock,
  }) : _apply =
           apply ??
           ((baseUri, scenario, requestTimeout, {bool persist = true}) =>
               CockpitRemoteSessionClient(baseUri: baseUri).applyMock(
                 scenario,
                 requestTimeout: requestTimeout,
                 persist: persist,
               )),
       _clear =
           clear ??
           ((baseUri, requestTimeout, {bool persist = true}) =>
               CockpitRemoteSessionClient(
                 baseUri: baseUri,
               ).clearMock(requestTimeout: requestTimeout, persist: persist)),
       _sessionLock = sessionLock ?? CockpitInteractiveSessionLock();

  final CockpitRemoteMockApply _apply;
  final CockpitRemoteMockClear _clear;
  final CockpitInteractiveSessionLock _sessionLock;

  /// Makes [request]'s scenario answer the application's traffic instead of
  /// whatever answered it before.
  Future<CockpitMockResult> apply(CockpitMockApplyRequest request) =>
      _sessionLock.run(
        request.app.baseUrl,
        () => _apply(
          request.app.baseUri,
          request.scenario,
          request.timeout,
          persist: request.persist,
        ),
      );

  /// Lets the application reach the real network again.
  Future<CockpitMockResult> clear(CockpitMockClearRequest request) =>
      _sessionLock.run(
        request.app.baseUrl,
        () => _clear(
          request.app.baseUri,
          request.timeout,
          persist: request.persist,
        ),
      );
}
