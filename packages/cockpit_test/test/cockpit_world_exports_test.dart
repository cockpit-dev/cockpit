import 'package:cockpit_test/cockpit_test.dart';
import 'package:test/test.dart';

void main() {
  test('re-exports CockpitWorld value types from cockpit_test facade', () {
    final world = CockpitWorld(
      schemaVersion: cockpitWorldSchemaVersion,
      world: 'facade-world',
      unmatchedPolicy: CockpitWorldUnmatchedPolicy.fail,
      environment: CockpitWorldEnvironment(
        viewport: CockpitWorldViewport(
          width: 390,
          height: 844,
          devicePixelRatio: 3,
        ),
        safeArea: CockpitWorldSafeArea(top: 44, bottom: 34),
        brightness: 'dark',
        platform: 'iOS',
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
            strict: true,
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
          codec: CockpitWorldChannelCodec.json,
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
            CockpitWorldChannelEvent.error(
              CockpitWorldChannelError(code: 'E_STREAM'),
            ),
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
        CockpitWorldRuleState(id: 'patch-rule', transport: 'http', hits: 1),
      ],
    );
    final result = CockpitWorldResult(changed: true, state: state);
    final marker = const CockpitWorldMarker(
      world: 'facade-world',
      ruleId: 'patch-rule',
      mode: 'patch',
    );
    final hint = const CockpitWorldUnmatchedHint(
      ruleId: 'patch-rule',
      mismatchField: CockpitWorldMismatchField.body,
    );
    final launch = const CockpitWorldLaunch(worldName: 'facade-world');

    expect(world.schemaVersion, cockpitWorldSchemaVersion);
    expect(CockpitWorld.fromJson(world.toJson()), world);
    expect(result.state.rules.single.hits, 1);
    expect(marker.ruleId, 'patch-rule');
    expect(hint.mismatchField, CockpitWorldMismatchField.body);
    expect(launch.worldName, 'facade-world');
  });
}
