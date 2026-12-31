import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_cockpit_test/flutter_cockpit_test.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('FlutterCockpitTester aliases CockpitTester', () {
    expect(FlutterCockpitTester, CockpitTester);
  });

  test('CockpitDebugTools captures baseline lazily before first apply', () {
    final original = debugPaintSizeEnabled;
    addTearDown(() => debugPaintSizeEnabled = original);

    final tools = CockpitDebugTools();
    // External mutation after construction must NOT be overwritten if apply
    // was never invoked.
    debugPaintSizeEnabled = !original;
    tools.restore();
    expect(debugPaintSizeEnabled, !original);

    // First apply captures the current value as baseline.
    tools.apply(paintSize: original);
    expect(debugPaintSizeEnabled, original);
    tools.restore();
    expect(debugPaintSizeEnabled, !original);
  });

  cockpitTestWidgets(
    'watch rejects timeout equal to duration',
    app: () => const _ParityApp(),
    body: (cockpit) async {
      await expectLater(
        cockpit.watch(
          duration: const Duration(milliseconds: 200),
          interval: const Duration(milliseconds: 50),
          timeout: const Duration(milliseconds: 200),
        ),
        throwsArgumentError,
      );
    },
  );

  cockpitTestWidgets(
    'teardown automatically clears active world after test completes',
    app: () => const _ParityApp(),
    body: (cockpit) async {
      final features = await cockpit.describeFeatures();
      expect(
        features,
        containsAll(<CockpitTestFeature>[
          CockpitTestFeature.world,
          CockpitTestFeature.inspectStyle,
          CockpitTestFeature.runtimeErrors,
        ]),
      );
      await cockpit.applyWorld(
        CockpitWorld(
          world: 'leaked-check',
          channel: <CockpitWorldChannelRule>[
            CockpitWorldChannelRule(
              id: 'ping',
              name: 'cockpit.test/ping',
              method: 'ping',
              result: 'pong',
            ),
          ],
        ),
      );
      expect(FlutterCockpit.worldController.activeWorld, isNotNull);
    },
  );

  cockpitTestWidgets(
    'previous test world does not leak and withWorld restores cleanly',
    app: () => const _ParityApp(),
    body: (cockpit) async {
      expect(FlutterCockpit.worldController.activeWorld, isNull);

      final world = CockpitWorld(
        world: 'scoped-world',
        channel: <CockpitWorldChannelRule>[
          CockpitWorldChannelRule(
            id: 'battery',
            name: 'cockpit.test/battery',
            method: 'level',
            result: 77,
          ),
        ],
      );
      await expectLater(
        cockpit.withWorld(world, () async {
          expect(
            FlutterCockpit.worldController.activeWorld?.world,
            'scoped-world',
          );
          await cockpit.assertWorldHits('battery', minHits: 0, maxHits: 0);
          throw StateError('boom inside withWorld');
        }),
        throwsStateError,
      );
      expect(FlutterCockpit.worldController.activeWorld, isNull);

      await cockpit.applyWorld(world);
      await expectLater(
        cockpit.assertWorldHits('battery', minHits: 1),
        throwsA(isA<TestFailure>()),
      );
      await expectLater(
        cockpit.assertWorldHits('missing', minHits: 0),
        throwsA(isA<TestFailure>()),
      );
    },
  );

  cockpitTestWidgets(
    'assertWorldHits filters by optional transport when rule IDs collide',
    app: () => const _ParityApp(),
    body: (cockpit) async {
      final stubTransport = _StaticRuleTransport(
        id: 'ws-collision-stub',
        rules: const <CockpitWorldRuleState>[
          CockpitWorldRuleState(id: 'shared', transport: 'ws', hits: 3),
        ],
      );
      FlutterCockpit.worldController.registerTransport(stubTransport);
      addTearDown(
        () => FlutterCockpit.worldController.unregisterTransport(
          stubTransport.id,
        ),
      );

      await cockpit.applyWorld(
        CockpitWorld(
          world: 'collision',
          channel: <CockpitWorldChannelRule>[
            CockpitWorldChannelRule(
              id: 'shared',
              name: 'cockpit.test/shared',
              method: 'ping',
              result: 'pong',
            ),
          ],
        ),
      );

      await cockpit.assertWorldHits(
        'shared',
        transport: 'channel',
        minHits: 0,
        maxHits: 0,
      );
      await cockpit.assertWorldHits(
        'shared',
        transport: 'ws',
        minHits: 3,
        maxHits: 3,
      );
      await expectLater(
        cockpit.assertWorldHits('shared', transport: 'http', minHits: 0),
        throwsA(isA<TestFailure>()),
      );
      await expectLater(
        cockpit.assertWorldHits('shared', transport: '  '),
        throwsArgumentError,
      );
    },
  );

  cockpitTestWidgets(
    'supports assertNoRuntimeErrors, inspectStyle, assertStyle, navigate, openDeepLink, simulateLifecycle, setClipboard, waitForEvent, and describeApp namespaces',
    app: () => const _ParityApp(),
    body: (cockpit) async {
      final unregister = FlutterCockpit.registerExtension(
        _SessionExtension(),
        replaceExisting: true,
      );
      addTearDown(unregister);

      await cockpit.assertNoRuntimeErrors();

      final style = await cockpit.inspectStyle(target: 'Headline');
      expect(style.nodes, isNotEmpty);

      final styleCheck = await cockpit.assertStyle(
        'Headline',
        const <String, Object?>{'fontSize': 20},
        tolerance: 0.5,
      );
      expect(styleCheck.result.success, isTrue);

      final state = await cockpit.describeApp(
        namespaces: const <String>['session'],
      );
      final namespaces = state['namespaces']! as Map<String, Object?>;
      expect(namespaces['session'], const <String, Object?>{'signedIn': true});
      expect(namespaces.containsKey('other'), isFalse);

      final clipboard = await cockpit.setClipboard('hello-clipboard');
      expect(clipboard.result.success, isTrue);
      final readClipboard = await cockpit.execute(
        CockpitCommand(
          commandId: 'read-clipboard',
          commandType: CockpitCommandType.getClipboard,
        ),
        check: true,
      );
      expect(readClipboard.result.actionResult?['text'], 'hello-clipboard');

      await cockpit.tap('Emit Event');
      final event = await cockpit.waitForEvent(
        'demo.ready',
        where: const <String, Object?>{'ok': true},
      );
      expect(event.result.success, isTrue);

      final paused = await cockpit.simulateLifecycle('paused');
      expect(paused.result.success, isTrue);
      expect(paused.result.actionResult?['state'], 'paused');
      expect(WidgetsBinding.instance.lifecycleState, AppLifecycleState.paused);
      expect(WidgetsBinding.instance.framesEnabled, isFalse);

      // Commands that settle via _pumpQueue must still complete while paused.
      final pausedState = await cockpit.describeApp(
        namespaces: const <String>['session'],
      );
      expect(
        (pausedState['namespaces']! as Map<String, Object?>)['session'],
        const <String, Object?>{'signedIn': true},
      );

      final resumed = await cockpit.simulateLifecycle('resumed');
      expect(resumed.result.success, isTrue);
      expect(resumed.result.actionResult?['state'], 'resumed');
      expect(WidgetsBinding.instance.lifecycleState, AppLifecycleState.resumed);
      expect(WidgetsBinding.instance.framesEnabled, isTrue);

      final deepLink = await cockpit.openDeepLink('cockpit://app/details?id=9');
      expect(deepLink.result.success, isTrue);
      expect(deepLink.result.actionResult?['handled'], isTrue);
      await cockpit.expectVisible('Details Screen');
      await cockpit.expectVisible(
        const CockpitLocator(text: 'route=/details?id=9'),
      );

      await cockpit.back();
      await cockpit.expectVisible('Headline');

      final nav = await cockpit.navigate(
        '/details',
        query: const <String, String>{'from': 'home'},
        params: const <String, Object?>{'id': 9},
        mode: CockpitNavigationMode.push,
      );
      expect(nav.result.success, isTrue);
      await cockpit.expectVisible('Details Screen');
      await cockpit.expectVisible(
        const CockpitLocator(text: 'route=/details?from=home'),
      );
      await cockpit.expectVisible(const CockpitLocator(text: 'args={id: 9}'));
    },
  );

  cockpitTestWidgets(
    'teardown recovers cleanly when test ends while lifecycle is paused',
    app: () => const _ParityApp(),
    body: (cockpit) async {
      final paused = await cockpit.simulateLifecycle('paused');
      expect(paused.result.success, isTrue);
      expect(WidgetsBinding.instance.framesEnabled, isFalse);
    },
  );

  cockpitTestWidgets(
    'previous paused test does not leak framesEnabled=false',
    app: () => const _ParityApp(),
    body: (cockpit) async {
      expect(WidgetsBinding.instance.framesEnabled, isTrue);
      await cockpit.expectVisible('Headline');
    },
  );

  cockpitTestWidgets(
    'expectPerformanceBudget enforces frame and memory limits',
    app: () => const _ParityApp(),
    body: (cockpit) async {
      final startedAt = DateTime.utc(2026, 7, 20);
      final report = _sampleReport(
        startedAt: startedAt,
        frameTotalsUs: const <int>[8000, 10000, 12000, 20000],
        jankCount: 1,
        peakBytes: 128 * 1024 * 1024,
      );

      cockpit.expectPerformanceBudget(
        report,
        p95FrameMs: 25,
        p99FrameMs: 25,
        jankRatio: 0.25,
        peakHeapMb: 200,
      );

      expect(
        () => cockpit.expectPerformanceBudget(
          report,
          p95FrameMs: 15,
          p99FrameMs: 15,
          jankRatio: 0.1,
          peakHeapMb: 64,
        ),
        throwsA(
          isA<TestFailure>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('p95FrameMs'),
              contains('p99FrameMs'),
              contains('jankRatio'),
              contains('peakHeapMb'),
            ),
          ),
        ),
      );
    },
  );

  testWidgets(
    'app builder failure cleans up FlutterCockpit and leaves no singleton leak',
    (flutterTester) async {
      final tearDowns = <Future<void> Function()>[];
      await expectLater(
        runCockpitWidgetTest(
          flutterTester,
          registerTearDown: tearDowns.add,
          app: () {
            FlutterCockpit.bootstrap();
            throw StateError('app build failure');
          },
          body: (_) async {},
        ),
        throwsStateError,
      );
      expect(tearDowns, hasLength(1));
      await tearDowns.single();
      expect(FlutterCockpit.isInitialized, isFalse);
    },
  );

  testWidgets(
    'expectScreenshot forwards ignoreRegions, comparisonMode, and captureLayer',
    (flutterTester) async {
      final captured = <CockpitCommand>[];
      await runCockpitWidgetTest(
        flutterTester,
        app: () => const _ParityApp(),
        options: CockpitTestOptions(
          hostCommand: (command) async {
            captured.add(command);
            return CockpitCommandExecution(
              result: CockpitCommandResult(
                success: true,
                commandId: command.commandId,
                commandType: command.commandType,
                durationMs: 0,
              ),
            );
          },
        ),
        body: (cockpit) async {
          await cockpit.expectScreenshot(
            baseline: 'home.png',
            ignoreRegions: const <Map<String, Object?>>[
              <String, Object?>{'x': 0, 'y': 0, 'width': 10, 'height': 10},
              <String, Object?>{'selector': '#banner'},
            ],
            comparisonMode: 'perceptual',
            captureLayer: 'flutter',
          );
          expect(
            () => cockpit.expectScreenshot(
              baseline: 'home.png',
              comparisonMode: 'fuzzy',
            ),
            throwsArgumentError,
          );
          expect(
            () => cockpit.expectScreenshot(
              baseline: 'home.png',
              captureLayer: 'flutterView',
            ),
            throwsArgumentError,
          );
        },
      );

      expect(captured, hasLength(1));
      final params = captured.single.parameters;
      expect(params['baseline'], 'home.png');
      expect(params['comparisonMode'], 'perceptual');
      expect(params['captureLayer'], 'flutter');
      expect(params['ignoreRegions'], const <Map<String, Object?>>[
        <String, Object?>{'x': 0, 'y': 0, 'width': 10, 'height': 10},
        <String, Object?>{'selector': '#banner'},
      ]);
    },
  );
}

CockpitPerformanceReport _sampleReport({
  required DateTime startedAt,
  required List<int> frameTotalsUs,
  required int jankCount,
  required int peakBytes,
}) {
  final sorted = List<int>.of(frameTotalsUs)..sort();
  final frames = <CockpitPerformanceFrame>[
    for (var i = 0; i < sorted.length; i += 1)
      CockpitPerformanceFrame(
        index: i,
        timestampUs: i * 16667,
        wallTimeUs: i * 16667,
        buildUs: sorted[i] ~/ 2,
        rasterUs: sorted[i] ~/ 2,
        vsyncUs: 0,
        totalUs: sorted[i],
        layerCount: 1,
        layerBytes: 64,
        pictureCount: 1,
        pictureBytes: 64,
      ),
  ];
  final totalPhase = CockpitPerformancePhaseSummary(
    sampleCount: sorted.length,
    averageUs: sorted.reduce((a, b) => a + b) ~/ sorted.length,
    p50Us: sorted[sorted.length ~/ 2],
    p90Us:
        sorted[((sorted.length * 0.9).ceil() - 1).clamp(0, sorted.length - 1)],
    p99Us:
        sorted[((sorted.length * 0.99).ceil() - 1).clamp(0, sorted.length - 1)],
    worstUs: sorted.last,
    budgetUs: 16667,
    missedBudget: jankCount,
  );
  final halfPhase = CockpitPerformancePhaseSummary(
    sampleCount: sorted.length,
    averageUs: totalPhase.averageUs ~/ 2,
    p50Us: totalPhase.p50Us ~/ 2,
    p90Us: totalPhase.p90Us ~/ 2,
    p99Us: totalPhase.p99Us ~/ 2,
    worstUs: totalPhase.worstUs ~/ 2,
    budgetUs: 16667,
    missedBudget: 0,
  );
  return CockpitPerformanceReport(
    mode: CockpitPerformanceMode.profile,
    buildMode: 'debug',
    platform: 'macos',
    startedAt: startedAt,
    finishedAt: startedAt.add(const Duration(seconds: 1)),
    durationMs: 1000,
    durationUs: 1000000,
    summary: CockpitPerformanceSummary(
      frameCount: sorted.length,
      jankCount: jankCount,
      build: halfPhase,
      raster: halfPhase,
      vsync: CockpitPerformancePhaseSummary(
        sampleCount: sorted.length,
        averageUs: 0,
        p50Us: 0,
        p90Us: 0,
        p99Us: 0,
        worstUs: 0,
        budgetUs: 16667,
        missedBudget: 0,
      ),
      total: totalPhase,
      layerCacheMax: const <String, int>{'count': 1, 'bytes': 64},
      pictureCacheMax: const <String, int>{'count': 1, 'bytes': 64},
    ),
    frames: frames,
    memory: CockpitPerformanceMemoryReport(
      source: 'test',
      intervalMs: 100,
      samples: <CockpitPerformanceMemorySample>[
        CockpitPerformanceMemorySample(
          timestampUs: 0,
          rssBytes: peakBytes,
          processPeakBytes: peakBytes,
        ),
      ],
    ),
  );
}

final class _ParityApp extends StatelessWidget {
  const _ParityApp();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      initialRoute: '/',
      onGenerateRoute: (settings) {
        final uri = Uri.parse(settings.name ?? '/');
        if (uri.path == '/details') {
          return MaterialPageRoute<void>(
            settings: settings,
            builder: (_) => Scaffold(
              body: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    const Text('Details Screen'),
                    Text('route=${settings.name}'),
                    if (settings.arguments != null)
                      Text('args=${settings.arguments}'),
                  ],
                ),
              ),
            ),
          );
        }
        return MaterialPageRoute<void>(
          settings: settings,
          builder: (_) => Scaffold(
            body: Column(
              children: <Widget>[
                const Text('Headline', style: TextStyle(fontSize: 20)),
                TextButton(
                  onPressed: () {
                    FlutterCockpit.binding.extensionRegistry.events.emit(
                      'demo.ready',
                      const <String, Object?>{'ok': true},
                    );
                  },
                  child: const Text('Emit Event'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

final class _StaticRuleTransport implements CockpitWorldTransport {
  const _StaticRuleTransport({required this.id, required this.rules});

  @override
  final String id;
  final List<CockpitWorldRuleState> rules;

  @override
  List<CockpitWorldRuleState> get ruleStates => rules;

  @override
  int get unmatchedCount => 0;

  @override
  Future<void> apply(
    CockpitWorld? world,
    CockpitWorldAssetStore assets,
  ) async {}

  @override
  Future<void> dispose() async {}
}

class _SessionExtension extends CockpitAppExtension {
  @override
  String get id => 'session-ext';

  @override
  List<CockpitStateContributor> get stateContributors =>
      <CockpitStateContributor>[_SessionState(), _OtherState()];
}

final class _SessionState extends CockpitStateContributor {
  @override
  String get namespace => 'session';

  @override
  Future<Map<String, Object?>> read(CockpitControlContext context) async =>
      const <String, Object?>{'signedIn': true};
}

final class _OtherState extends CockpitStateContributor {
  @override
  String get namespace => 'other';

  @override
  Future<Map<String, Object?>> read(CockpitControlContext context) async =>
      const <String, Object?>{'flag': false};
}
