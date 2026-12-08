import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:test/test.dart';

CockpitRemoteSessionStatus _status({bool httpMock = false}) =>
    CockpitRemoteSessionStatus(
      sessionId: 'session',
      platform: 'macos',
      transportType: 'remoteHttp',
      currentRouteName: '/home',
      capabilities: CockpitCapabilities(
        platform: 'macos',
        transportType: 'remoteHttp',
        supportsInAppControl: true,
        supportsFlutterViewCapture: true,
        supportsNativeScreenCapture: true,
        supportsHostAutomation: true,
      ),
      recordingCapabilities: CockpitRecordingCapabilities(
        supportsNativeRecording: true,
      ),
      snapshot: CockpitSnapshot(routeName: '/home'),
      httpMock: httpMock,
    );

void main() {
  test('mock state round-trips and reports activity', () {
    const state = CockpitMockState(
      scenario: 'checkout-error',
      http: [CockpitMockRuleState(id: 'cart-500', hits: 3)],
    );

    expect(state.toJson(), {
      'scenario': 'checkout-error',
      'http': [
        {'id': 'cart-500', 'hits': 3},
      ],
    });
    expect(CockpitMockState.fromJson(state.toJson()), state);
    expect(state.isActive, isTrue);

    expect(
      CockpitMockState.fromJson(const {'http': []}),
      CockpitMockState.inactive,
    );
    expect(CockpitMockState.inactive.isActive, isFalse);
  });

  test('mock result round-trips beside the state it left', () {
    const applied = CockpitMockResult(
      changed: true,
      state: CockpitMockState(
        scenario: 'checkout-error',
        http: [CockpitMockRuleState(id: 'cart-500', hits: 0)],
      ),
    );
    expect(applied.toJson(), {
      'changed': true,
      'scenario': 'checkout-error',
      'http': [
        {'id': 'cart-500', 'hits': 0},
      ],
    });
    expect(CockpitMockResult.fromJson(applied.toJson()), applied);

    final cleared = CockpitMockResult.fromJson(const {
      'changed': false,
      'http': [],
    });
    expect(cleared.changed, isFalse);
    expect(cleared.state, CockpitMockState.inactive);

    // The verdict and the rule states are what an operation must answer with.
    expect(
      () => CockpitMockResult.fromJson(const {'scenario': 'checkout-error'}),
      throwsFormatException,
    );
  });

  test('network entry carries its mock marker', () {
    final entry = CockpitNetworkEntry(
      requestId: 'r1',
      method: 'GET',
      uri: 'http://api.local/cart',
      startedAt: DateTime.utc(2026, 1, 1),
      durationMs: 5,
      statusCode: 500,
      mock: const CockpitMockMarker(
        scenario: 'checkout-error',
        rule: 'cart-500',
      ),
    );
    final decoded = CockpitNetworkEntry.fromJson(entry.toJson());

    expect(decoded, entry);
    expect(decoded.mock!.toJson(), {
      'scenario': 'checkout-error',
      'rule': 'cart-500',
    });
    expect(decoded.isFailure, isTrue);
    expect(
      CockpitNetworkEntry.fromJson(entry.toJson()..remove('mock')).mock,
      isNull,
    );
  });

  test('network snapshot carries the mock state', () {
    final snapshot = CockpitNetworkSnapshot(
      totalEntryCount: 1,
      failureCount: 0,
      entries: const [],
      mock: CockpitMockState.inactive,
    );

    expect(CockpitNetworkSnapshot.fromJson(snapshot.toJson()), snapshot);
    expect(
      CockpitNetworkSnapshot.fromJson(snapshot.toJson()).mock!.isActive,
      isFalse,
    );
    expect(
      const CockpitNetworkSnapshot(
        totalEntryCount: 0,
        failureCount: 0,
        entries: [],
      ).toJson(),
      isNot(contains('mock')),
    );
  });

  test('remote session status exposes the http mock capability', () {
    expect(_status(httpMock: true).toJson()['httpMock'], isTrue);
    expect(
      CockpitRemoteSessionStatus.fromJson(_status(httpMock: true).toJson()),
      _status(httpMock: true),
    );
    expect(_status().toJson(), isNot(contains('httpMock')));
    expect(
      CockpitRemoteSessionStatus.fromJson(_status().toJson()).httpMock,
      isFalse,
    );
  });
}
