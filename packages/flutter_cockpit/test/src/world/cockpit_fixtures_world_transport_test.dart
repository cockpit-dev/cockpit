import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:test/test.dart';

void main() {
  test(
    'applies fixtures in order, tracks hits, and tears down in LIFO order',
    () async {
      final log = <String>[];
      final transport = CockpitFixturesWorldTransport(
        fixtures: <CockpitWorldFixtureHandler>[
          CockpitWorldFixtureHandler(
            name: 'db.seed',
            apply: (args) => log.add('apply:db.seed:${args['count']}'),
            teardown: () => log.add('teardown:db.seed'),
          ),
          CockpitWorldFixtureHandler(
            name: 'cart.fill',
            apply: (args) => log.add('apply:cart.fill:${args['sku']}'),
            teardown: () => log.add('teardown:cart.fill'),
          ),
        ],
        fallbackInvoker: (name, args) => log.add('fallback:$name:${args['v']}'),
      );
      final controller = CockpitWorldController(
        transports: <CockpitWorldTransport>[transport],
      );

      final world = CockpitWorld(
        world: 'fixtures-demo',
        fixtures: <CockpitWorldFixture>[
          CockpitWorldFixture(
            name: 'db.seed',
            arguments: const <String, Object?>{'count': 3},
          ),
          CockpitWorldFixture(
            name: 'cart.fill',
            arguments: const <String, Object?>{'sku': 'A1'},
          ),
          CockpitWorldFixture(
            name: 'flags.enable',
            arguments: const <String, Object?>{'v': true},
          ),
        ],
      );

      await controller.apply(world);
      expect(log, <String>[
        'apply:db.seed:3',
        'apply:cart.fill:A1',
        'fallback:flags.enable:true',
      ]);
      expect(
        controller.state.rules
            .map((r) => '${r.transport}:${r.id}:${r.hits}')
            .toList(),
        <String>[
          'fixtures:db.seed:1',
          'fixtures:cart.fill:1',
          'fixtures:flags.enable:1',
        ],
      );

      log.clear();
      await controller.clear();
      expect(log, <String>['teardown:cart.fill', 'teardown:db.seed']);
      expect(controller.state.rules, isEmpty);
    },
  );

  test(
    'rolls back executed fixtures in reverse order when a later fixture fails',
    () async {
      final log = <String>[];
      final transport = CockpitFixturesWorldTransport(
        fixtures: <CockpitWorldFixtureHandler>[
          CockpitWorldFixtureHandler(
            name: 'first',
            apply: (_) => log.add('apply:first'),
            teardown: () => log.add('teardown:first'),
          ),
          CockpitWorldFixtureHandler(
            name: 'second',
            apply: (_) => log.add('apply:second'),
            teardown: () {
              log.add('teardown:second');
              throw StateError('teardown error should not stop rollback');
            },
          ),
          CockpitWorldFixtureHandler(
            name: 'boom',
            apply: (_) => throw StateError('fixture failed'),
          ),
        ],
      );

      final world = CockpitWorld(
        world: 'failing-fixtures',
        fixtures: <CockpitWorldFixture>[
          CockpitWorldFixture(name: 'first'),
          CockpitWorldFixture(name: 'second'),
          CockpitWorldFixture(name: 'boom'),
        ],
      );

      await expectLater(
        transport.apply(world, CockpitWorldAssetStore()),
        throwsA(isA<StateError>()),
      );
      expect(log, <String>[
        'apply:first',
        'apply:second',
        'teardown:second',
        'teardown:first',
      ]);
      expect(transport.ruleStates, isEmpty);
    },
  );

  test(
    'fails before disrupting active fixtures when name is unknown',
    () async {
      final log = <String>[];
      final transport = CockpitFixturesWorldTransport(
        fixtures: <CockpitWorldFixtureHandler>[
          CockpitWorldFixtureHandler(
            name: 'seed',
            apply: (_) => log.add('apply:seed'),
            teardown: () => log.add('teardown:seed'),
          ),
        ],
      );
      await transport.apply(
        CockpitWorld(
          world: 'ok',
          fixtures: <CockpitWorldFixture>[CockpitWorldFixture(name: 'seed')],
        ),
        CockpitWorldAssetStore(),
      );
      log.clear();

      await expectLater(
        transport.apply(
          CockpitWorld(
            world: 'bad',
            fixtures: <CockpitWorldFixture>[
              CockpitWorldFixture(name: 'unknown'),
            ],
          ),
          CockpitWorldAssetStore(),
        ),
        throwsStateError,
      );
      expect(log, isEmpty);
      expect(transport.ruleStates.single.id, 'seed');
    },
  );

  test(
    'supports dynamic extension transports, rollback, and unappliedEnvironmentFields',
    () async {
      final unapplied = <String>['locale'];
      final controller = CockpitWorldController(
        transports: <CockpitWorldTransport>[CockpitFixturesWorldTransport()],
        unappliedEnvironmentFieldsProvider: () => unapplied,
      );

      final world = CockpitWorld(
        world: 'with-ext',
        extensions: const <String, Object?>{
          'demoDb': <String, Object?>{'seed': 'pro'},
        },
      );

      await expectLater(
        controller.apply(world),
        throwsA(
          isA<CockpitUnsupportedWorldTransportException>().having(
            (e) => e.unsupportedTransports,
            'unsupportedTransports',
            const <String>{'demoDb'},
          ),
        ),
      );

      final custom = _RecordingExtensionTransport('demoDb');
      controller.registerTransport(custom);
      expect(controller.supportedTransports, contains('demoDb'));

      await controller.apply(world);
      expect(custom.lastExtensionPayload, const <String, Object?>{
        'seed': 'pro',
      });
      expect(controller.state.unappliedEnvironmentFields, <String>['locale']);
      expect(controller.state.rules.single.transport, 'demoDb');

      // Rollback restores previous world across all transports.
      custom.failNext = true;
      final nextWorld = CockpitWorld(
        world: 'with-ext-2',
        extensions: const <String, Object?>{
          'demoDb': <String, Object?>{'seed': 'broken'},
        },
      );
      await expectLater(controller.apply(nextWorld), throwsStateError);
      expect(controller.activeWorld?.world, 'with-ext');
      expect(custom.lastExtensionPayload, const <String, Object?>{
        'seed': 'pro',
      });

      await controller.unregisterTransport('demoDb');
      expect(controller.supportedTransports, isNot(contains('demoDb')));
      expect(custom.cleared, isTrue);

      await controller.clear();
      expect(controller.state.unappliedEnvironmentFields, isEmpty);
    },
  );
}

final class _RecordingExtensionTransport implements CockpitWorldTransport {
  _RecordingExtensionTransport(this.id);

  @override
  final String id;

  Object? lastExtensionPayload;
  bool failNext = false;
  bool cleared = false;

  @override
  Future<void> apply(CockpitWorld? world, CockpitWorldAssetStore assets) async {
    if (failNext) {
      failNext = false;
      throw StateError('extension transport failed');
    }
    if (world == null) {
      lastExtensionPayload = null;
      cleared = true;
      return;
    }
    cleared = false;
    lastExtensionPayload = world.extensions[id];
  }

  @override
  List<CockpitWorldRuleState> get ruleStates => lastExtensionPayload == null
      ? const <CockpitWorldRuleState>[]
      : <CockpitWorldRuleState>[
          CockpitWorldRuleState(id: 'ext-rule', transport: id, hits: 1),
        ];

  @override
  int get unmatchedCount => 0;

  @override
  Future<void> dispose() async {}
}
