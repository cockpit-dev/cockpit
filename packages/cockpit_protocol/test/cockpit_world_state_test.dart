import 'dart:convert';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:cockpit_protocol/cockpit_remote_bridge_protocol.dart';
import 'package:test/test.dart';

CockpitRemoteSessionStatus _status({
  CockpitWorldState? world,
  Set<String> worldTransports = const <String>{},
  String phase = 'ready',
}) => CockpitRemoteSessionStatus(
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
  world: world,
  worldTransports: worldTransports,
  phase: phase,
);

void main() {
  test('CockpitWorldState and CockpitWorldResult round-trip', () {
    final state = CockpitWorldState(
      active: true,
      world: 'checkout-degraded',
      unmatchedPolicy: CockpitWorldUnmatchedPolicy.fail,
      appliedAt: DateTime.utc(2026, 6, 1, 9, 41),
      transports: const {'http', 'ws', 'channel'},
      rules: const [
        CockpitWorldRuleState(
          id: 'cart-500',
          transport: 'http',
          hits: 2,
          times: 3,
          remaining: 1,
        ),
      ],
      unmatchedCount: 1,
      unappliedEnvironmentFields: const ['locale'],
    );
    final json = state.toJson();
    expect(json['transports'], ['channel', 'http', 'ws']);
    expect(CockpitWorldState.fromJson(json), state);
    expect(CockpitWorldState.inactive.active, isFalse);

    final result = CockpitWorldResult(changed: true, state: state);
    expect(CockpitWorldResult.fromJson(result.toJson()), result);
    expect(
      () => CockpitWorldState.fromJson(const {'active': true, 'rules': 'bad'}),
      throwsFormatException,
    );
  });

  test('CockpitWorldLaunch round-trips and exposes dart-define constants', () {
    expect(
      cockpitWorldLaunchIdDartDefineName,
      'FLUTTER_COCKPIT_REMOTE_LAUNCH_ID',
    );
    expect(
      cockpitWorldAwaitBootstrapDartDefineName,
      'FLUTTER_COCKPIT_AWAIT_BOOTSTRAP',
    );
    const launch = CockpitWorldLaunch(
      launchId: 'launch-1',
      awaitBootstrap: true,
      worldName: 'checkout-degraded',
    );
    expect(CockpitWorldLaunch.fromJson(launch.toJson()), launch);
  });

  test('network entry carries world marker and unmatchedHints', () {
    final entry = CockpitNetworkEntry(
      requestId: 'r1',
      method: 'GET',
      uri: 'http://api.local/cart',
      startedAt: DateTime.utc(2026, 1, 1),
      durationMs: 5,
      statusCode: 500,
      world: const CockpitWorldMarker(
        world: 'checkout-error',
        ruleId: 'cart-500',
        mode: 'respond',
      ),
      unmatchedHints: const [
        CockpitWorldUnmatchedHint(
          ruleId: 'cart-post',
          mismatchField: CockpitWorldMismatchField.method,
          detail: 'expected POST, got GET',
        ),
      ],
    );
    final decoded = CockpitNetworkEntry.fromJson(entry.toJson());
    expect(decoded, entry);
    expect(decoded.world!.toJson(), {
      'world': 'checkout-error',
      'ruleId': 'cart-500',
      'mode': 'respond',
    });
    expect(
      decoded.unmatchedHints.single.mismatchField,
      CockpitWorldMismatchField.method,
    );
  });

  test('network snapshot carries world state', () {
    const snapshot = CockpitNetworkSnapshot(
      totalEntryCount: 1,
      failureCount: 0,
      entries: [],
      world: CockpitWorldState.inactive,
    );
    expect(CockpitNetworkSnapshot.fromJson(snapshot.toJson()), snapshot);
    expect(
      const CockpitNetworkSnapshot(
        totalEntryCount: 0,
        failureCount: 0,
        entries: [],
      ).toJson(),
      isNot(contains('world')),
    );
  });

  test('remote session status exposes world, worldTransports, and phase', () {
    final active = _status(
      world: const CockpitWorldState(active: true, world: 'degraded'),
      worldTransports: const {'http', 'ws', 'environment'},
      phase: 'bootstrapping',
    );
    final json = active.toJson();
    expect(json['worldTransports'], ['environment', 'http', 'ws']);
    expect(json['phase'], 'bootstrapping');
    expect(CockpitRemoteSessionStatus.fromJson(json), active);

    final defaultStatus = _status();
    expect(defaultStatus.toJson(), isNot(contains('world')));
    expect(defaultStatus.toJson(), isNot(contains('worldTransports')));
    expect(defaultStatus.toJson(), isNot(contains('phase')));
    expect(
      CockpitRemoteSessionStatus.fromJson(defaultStatus.toJson()).phase,
      'ready',
    );
    expect(() => _status(phase: 'unknown'), throwsFormatException);
  });

  test(
    'CockpitRemoteBridgeRequest supports binary bytesBase64 and rejects conflicts',
    () {
      final encoded = base64Encode([1, 2, 3, 4]);
      final req = CockpitRemoteBridgeRequest(
        requestId: 'req-1',
        method: 'PUT',
        path: '/world/assets/abc',
        contentType: 'application/octet-stream',
        bytesBase64: encoded,
      );
      final decoded = CockpitRemoteBridgeRequest.fromJson(req.toJson());
      expect(decoded.contentType, 'application/octet-stream');
      expect(decoded.binaryBody, [1, 2, 3, 4]);
      expect(decoded.jsonBody, isNull);

      expect(
        () => CockpitRemoteBridgeRequest.fromJson({
          'requestId': 'req-1',
          'method': 'PUT',
          'path': '/world/assets/abc',
          'jsonBody': {'a': 1},
          'bytesBase64': encoded,
        }),
        throwsFormatException,
      );
      expect(
        () => CockpitRemoteBridgeRequest.fromJson({
          'requestId': 'req-1',
          'method': 'PUT',
          'path': '/world/assets/abc',
          'bytesBase64': 'not-base64!!!',
        }),
        throwsFormatException,
      );
    },
  );

  test(
    'world step validates file type safely with caller JSON path and supports templates',
    () {
      const stepPath = r'$.steps[2].world';
      expect(
        () => CockpitTestWorldOperationTemplate.fromJson(const {
          'file': 123,
        }, path: stepPath),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('$stepPath.file'),
          ),
        ),
      );
      expect(
        () => CockpitTestWorldOperationTemplate.fromJson(const {
          'file': '../escape.yaml',
        }, path: stepPath),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('$stepPath.file'),
          ),
        ),
      );
      final varFile = CockpitTestWorldOperationTemplate.fromJson(const {
        'file': {r'$var': 'worldFile'},
      }, path: stepPath);
      expect(varFile.toJson(), {
        'file': {r'$var': 'worldFile'},
      });
      final templatedFile = CockpitTestWorldOperationTemplate.fromJson(const {
        'file': {r'$template': r'cockpit/worlds/${env}.yaml'},
      }, path: stepPath);
      expect(templatedFile.toJson(), {
        'file': {r'$template': r'cockpit/worlds/${env}.yaml'},
      });
    },
  );
}
