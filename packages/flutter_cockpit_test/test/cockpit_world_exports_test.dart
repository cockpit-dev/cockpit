import 'package:flutter_cockpit_test/flutter_cockpit_test.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    're-exports CockpitWorld value types from flutter_cockpit_test facade',
    () {
      final world = CockpitWorld(
        schemaVersion: cockpitWorldSchemaVersion,
        world: 'flutter-facade-world',
        unmatchedPolicy: CockpitWorldUnmatchedPolicy.abort,
        environment: CockpitWorldEnvironment(
          viewport: CockpitWorldViewport(width: 412, height: 915),
          safeArea: CockpitWorldSafeArea(top: 24, bottom: 16),
          brightness: 'light',
          platform: 'android',
          locale: 'en-US',
        ),
        http: <CockpitWorldHttpRule>[
          CockpitWorldHttpRule(
            id: 'patch-rule',
            path: '/api/item',
            method: 'POST',
            mode: CockpitWorldHttpMode.patch,
            matchBody: CockpitWorldHttpBodyMatch(contains: 'id'),
            patch: CockpitWorldHttpPatch(
              set: const <String, Object?>{r'$.ok': true},
            ),
          ),
          CockpitWorldHttpRule(
            id: 'sse-rule',
            path: '/api/events',
            mode: CockpitWorldHttpMode.sse,
            events: <CockpitWorldSseEvent>[
              CockpitWorldSseEvent(event: 'ready', data: 'ok'),
            ],
          ),
        ],
        ws: <CockpitWorldWsRule>[
          CockpitWorldWsRule(
            id: 'ws-rule',
            path: '/ws',
            mode: CockpitWorldWsMode.script,
            frames: <CockpitWorldWsFrame>[CockpitWorldWsFrame(text: 'hi')],
          ),
        ],
        channel: <CockpitWorldChannelRule>[
          CockpitWorldChannelRule(
            id: 'ch-method',
            name: 'cockpit.test/method',
            codec: CockpitWorldChannelCodec.standard,
            kind: CockpitWorldChannelKind.method,
            method: 'fail',
            error: CockpitWorldChannelError(code: 'E_FAIL', message: 'boom'),
          ),
          CockpitWorldChannelRule(
            id: 'ch-stream',
            name: 'cockpit.test/stream',
            kind: CockpitWorldChannelKind.eventStream,
            events: <CockpitWorldChannelEvent>[
              CockpitWorldChannelEvent.value(1),
            ],
          ),
        ],
        fixtures: <CockpitWorldFixture>[CockpitWorldFixture(name: 'signedIn')],
      );

      final state = CockpitWorldState(
        active: true,
        world: world.world,
        unmatchedPolicy: world.unmatchedPolicy,
        rules: const <CockpitWorldRuleState>[
          CockpitWorldRuleState(id: 'patch-rule', transport: 'http', hits: 2),
        ],
      );
      final result = CockpitWorldResult(changed: true, state: state);
      final marker = const CockpitWorldMarker(
        world: 'flutter-facade-world',
        ruleId: 'patch-rule',
        mode: 'patch',
      );
      final hint = const CockpitWorldUnmatchedHint(
        ruleId: 'patch-rule',
        mismatchField: CockpitWorldMismatchField.headers,
      );
      final launch = const CockpitWorldLaunch(
        worldName: 'flutter-facade-world',
      );

      expect(world.schemaVersion, cockpitWorldSchemaVersion);
      expect(CockpitWorld.fromJson(world.toJson()), world);
      expect(result.state.rules.single.hits, 2);
      expect(marker.ruleId, 'patch-rule');
      expect(hint.mismatchField, CockpitWorldMismatchField.headers);
      expect(launch.worldName, 'flutter-facade-world');
    },
  );
}
