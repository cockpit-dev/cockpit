import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:cockpit_test/cockpit_test.dart';
import 'package:test/test.dart';

void main() {
  test('CockpitTestFeature preserves existing values and adds v5 values', () {
    expect(
      CockpitTestFeature.values,
      containsAll(<CockpitTestFeature>[
        CockpitTestFeature.inAppControl,
        CockpitTestFeature.flutterViewCapture,
        CockpitTestFeature.nativeScreenCapture,
        CockpitTestFeature.hostAutomation,
        CockpitTestFeature.viewportResize,
        CockpitTestFeature.performanceCapture,
        CockpitTestFeature.world,
        CockpitTestFeature.inspectStyle,
        CockpitTestFeature.visualComparison,
        CockpitTestFeature.runtimeErrors,
      ]),
    );
  });

  group('CockpitProgrammaticTestRunner stack traces and suite hooks', () {
    test(
      'preserves stack traces on unexpected and assertion failures',
      () async {
        final unexpected = await const CockpitProgrammaticTestRunner().run(
          CockpitTestScenario(
            id: 'unexpected',
            body: (_) async => throw StateError('boom'),
          ),
          createTester: (_) async => _RecordingParityTester(),
        );
        expect(unexpected.status, CockpitTestRunStatus.failed);
        expect(unexpected.error?.details['stackTrace'], isA<String>());
        expect(
          unexpected.error?.details['stackTrace']! as String,
          contains('cockpit_test_v5_parity_test.dart'),
        );

        final assertion = await const CockpitProgrammaticTestRunner().run(
          CockpitTestScenario(
            id: 'assertion',
            body: (_) async => cockpitExpectEquals(1, 2),
          ),
          createTester: (_) async => _RecordingParityTester(),
        );
        expect(assertion.error?.details['expected'], 2);
        expect(assertion.error?.details['stackTrace'], isA<String>());

        final capability = await const CockpitProgrammaticTestRunner().run(
          CockpitTestScenario(
            id: 'capability',
            body: (tester) => tester.clearWorld(),
          ),
          createTester: (_) async => _NoWorldTester(),
        );
        expect(capability.status, CockpitTestRunStatus.blocked);
        expect(capability.error?.details['capability'], 'world');
        expect(capability.error?.details['stackTrace'], isA<String>());
      },
    );

    test('runs suite setUp, tearDown, tags, and retries', () async {
      final events = <String>[];
      var flakyRuns = 0;
      var blockedRuns = 0;
      final suite = CockpitTestSuiteProgram(
        id: 'suite-v5',
        tags: const <String>['smoke', 'v5'],
        retries: 2,
        setUp: () async => events.add('setUp'),
        tearDown: () async => events.add('tearDown'),
        scenarios: <CockpitTestScenario>[
          CockpitTestScenario(
            id: 'flaky',
            body: (_) async {
              flakyRuns += 1;
              events.add('flaky-$flakyRuns');
              if (flakyRuns < 2) {
                throw StateError('transient');
              }
            },
          ),
          CockpitTestScenario(
            id: 'blocked',
            body: (tester) async {
              blockedRuns += 1;
              await tester.clearWorld();
            },
          ),
        ],
      );

      expect(suite.tags, const <String>{'smoke', 'v5'});
      expect(suite.retries, 2);
      expect(suite.toManifestJson()['tags'], const <String>['smoke', 'v5']);
      expect(suite.toManifestJson()['retries'], 2);
      expect(
        () => CockpitTestSuiteProgram(
          id: 'bad-retries',
          retries: -1,
          scenarios: <CockpitTestScenario>[
            CockpitTestScenario(id: 'a', body: (_) async {}),
          ],
        ),
        throwsArgumentError,
      );
      expect(
        () => CockpitTestSuiteProgram(
          id: 'bad-tag',
          tags: const <String>['  '],
          scenarios: <CockpitTestScenario>[
            CockpitTestScenario(id: 'a', body: (_) async {}),
          ],
        ),
        throwsArgumentError,
      );

      final result = await const CockpitProgrammaticTestRunner().runSuite(
        suite,
        createTester: (_) async => _NoWorldTester(),
      );

      expect(events, const <String>['setUp', 'flaky-1', 'flaky-2', 'tearDown']);
      expect(flakyRuns, 2);
      expect(blockedRuns, 1);
      expect(result.attempts.first.status, CockpitTestRunStatus.passed);
      expect(result.attempts.first.metadata['attempts'], 2);
      expect(result.attempts.last.status, CockpitTestRunStatus.blocked);
      expect(result.attempts.last.metadata.containsKey('attempts'), isFalse);
    });

    test('runs tearDown even when setUp throws', () async {
      var toreDown = false;
      final suite = CockpitTestSuiteProgram(
        id: 'setup-fail',
        setUp: () async => throw StateError('setup boom'),
        tearDown: () async {
          toreDown = true;
        },
        scenarios: <CockpitTestScenario>[
          CockpitTestScenario(id: 'a', body: (_) async {}),
        ],
      );

      await expectLater(
        const CockpitProgrammaticTestRunner().runSuite(
          suite,
          createTester: (_) async => _RecordingParityTester(),
        ),
        throwsStateError,
      );
      expect(toreDown, isTrue);
    });
  });

  group('CockpitTesterV5Parity', () {
    test('delegates world operations to CockpitWorldTestSurface', () async {
      final tester = _RecordingParityTester();
      final world = CockpitWorld(world: 'demo-world');
      await tester.applyWorld(world);
      final value = await tester.withWorld(world, () async => 42);
      expect(value, 42);
      await tester.assertWorldHits('rule-1', minHits: 2, maxHits: 4);
      await tester.assertWorldHits(
        'rule-2',
        minHits: 1,
        maxHits: 3,
        transport: 'http',
      );
      await tester.clearWorld();

      expect(tester.worldEvents, const <String>[
        'apply:demo-world',
        'with:demo-world',
        'hits:rule-1:2:4:null',
        'hits:rule-2:1:3:http',
        'clear',
      ]);
    });

    test('dispatches v5 command, gesture, and read helpers', () async {
      final tester = _RecordingParityTester();
      await tester.assertNoRuntimeErrors(
        includeWarnings: true,
        ignoreErrorPatterns: const <String>['benign'],
      );
      final style = await tester.inspectStyle(target: '#card', maxNodes: 20);
      expect(style.nodes, isEmpty);
      await tester.assertStyle('#card', const <String, Object?>{
        'fontSize': 16,
      }, tolerance: 0.5);
      await tester.expectScreenshot(
        baseline: 'home.png',
        ignoreRegions: const <Map<String, Object?>>[
          <String, Object?>{'x': 0, 'y': 0, 'width': 10, 'height': 10},
          <String, Object?>{'selector': '#banner'},
        ],
        comparisonMode: 'perceptual',
        captureLayer: 'flutter',
      );
      await expectLater(
        () => tester.expectScreenshot(
          baseline: 'home.png',
          captureLayer: 'flutterView',
        ),
        throwsArgumentError,
      );
      await expectLater(
        () => tester.expectScreenshot(
          baseline: 'home.png',
          comparisonMode: 'fuzzy',
        ),
        throwsArgumentError,
      );
      await tester.navigate(
        '/items',
        query: const <String, String>{'tab': 'all'},
        params: const <String, Object?>{'id': 1},
        mode: 'replace',
      );
      await tester.openDeepLink('cockpit://items/1');
      await tester.simulateLifecycle('paused');
      await tester.setClipboard('copied');
      await tester.waitForEvent(
        'sync.done',
        where: const <String, Object?>{'ok': true},
      );
      final app = await tester.describeAppNamespaces(const <String>['auth']);
      expect(app, const <String, Object?>{'auth': <String, Object?>{}});
      await tester.doubleTap('#btn');
      await tester.longPress('#btn');
      await tester.drag('#card', dx: 10, dy: 20);
      await tester.fling('#list', dx: 0, dy: -200, velocity: 800);
      await tester.hover('#menu');
      await tester.wheel(target: '#list', dx: 0, dy: 40, steps: 2);
      await tester.expectAbsent('#spinner');
      await tester.waitForIdle(includeNetwork: true);
      expect(await tester.readNetwork(), isNotNull);
      expect(await tester.readErrors(), hasLength(1));
      expect(await tester.readLogs(), hasLength(2));
      await tester.setViewport(width: 1280, height: 720, devicePixelRatio: 2);

      expect(
        tester.commands.map((command) => command.commandType),
        containsAll(<CockpitCommandType>[
          CockpitCommandType.assertNoRuntimeErrors,
          CockpitCommandType.inspectStyle,
          CockpitCommandType.assertStyle,
          CockpitCommandType.assertScreenshot,
          CockpitCommandType.navigate,
          CockpitCommandType.openDeepLink,
          CockpitCommandType.simulateLifecycle,
          CockpitCommandType.setClipboard,
          CockpitCommandType.waitFor,
          CockpitCommandType.describeApp,
          CockpitCommandType.doubleTap,
          CockpitCommandType.longPress,
          CockpitCommandType.drag,
          CockpitCommandType.fling,
          CockpitCommandType.hover,
          CockpitCommandType.wheel,
          CockpitCommandType.waitForNetworkIdle,
          CockpitCommandType.system,
        ]),
      );
      final nav = tester.commands.firstWhere(
        (command) => command.commandType == CockpitCommandType.navigate,
      );
      expect(nav.parameters['mode'], 'replace');
      final event = tester.commands.firstWhere(
        (command) => command.commandType == CockpitCommandType.waitFor,
      );
      expect(event.parameters['name'], 'sync.done');
      final viewport = tester.commands.firstWhere(
        (command) => command.commandType == CockpitCommandType.system,
      );
      expect(viewport.parameters['action'], 'resizeViewport');
      final screenshot = tester.commands.firstWhere(
        (command) => command.commandType == CockpitCommandType.assertScreenshot,
      );
      expect(screenshot.parameters['captureLayer'], 'flutter');
      expect(
        screenshot.parameters['ignoreRegions'],
        const <Map<String, Object?>>[
          <String, Object?>{'x': 0, 'y': 0, 'width': 10, 'height': 10},
          <String, Object?>{'selector': '#banner'},
        ],
      );
    });

    test('expectPerformanceBudget enforces frame and memory limits', () {
      final tester = _RecordingParityTester();
      final report = _sampleReport(
        frameTotalsUs: const <int>[8000, 10000, 12000, 20000],
        jankCount: 1,
        peakBytes: 128 * 1024 * 1024,
      );

      tester.expectPerformanceBudget(
        report,
        p95FrameMs: 25,
        p99FrameMs: 25,
        jankRatio: 0.25,
        peakHeapMb: 200,
      );

      expect(
        () => tester.expectPerformanceBudget(
          report,
          p95FrameMs: 15,
          p99FrameMs: 15,
          jankRatio: 0.1,
          peakHeapMb: 64,
        ),
        throwsA(
          isA<CockpitTestAssertionException>().having(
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

      expect(
        () => tester.expectPerformanceBudget(report, jankRatio: 1.5),
        throwsArgumentError,
      );
      expect(
        () => tester.expectPerformanceBudget(report, p95FrameMs: -1),
        throwsArgumentError,
      );
      expect(
        () => tester.expectPerformanceBudget(report, p99FrameMs: double.nan),
        throwsArgumentError,
      );
      expect(
        () => tester.expectPerformanceBudget(report, peakHeapMb: -10),
        throwsArgumentError,
      );
    });
  });
}

CockpitPerformanceReport _sampleReport({
  required List<int> frameTotalsUs,
  required int jankCount,
  required int peakBytes,
}) {
  final startedAt = DateTime.utc(2026, 7, 20);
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

final class _NoWorldTester implements CockpitTester {
  @override
  CockpitLocaleProfile get locale => CockpitLocaleProfile('en-US');

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

final class _RecordingParityTester
    implements CockpitTester, CockpitWorldTestSurface {
  final commands = <CockpitCommand>[];
  final worldEvents = <String>[];
  bool waitedAbsent = false;

  @override
  CockpitLocaleProfile get locale => CockpitLocaleProfile('en-US');

  @override
  Future<CockpitCommandExecution> execute(CockpitCommand command) async {
    commands.add(command);
    return CockpitCommandExecution(
      result: CockpitCommandResult(
        success: true,
        commandId: command.commandId,
        commandType: command.commandType,
        durationMs: 0,
        snapshot: command.commandType == CockpitCommandType.inspectStyle
            ? CockpitStyleSnapshot(
                viewportWidth: 400,
                viewportHeight: 800,
                devicePixelRatio: 2,
                totalVisited: 1,
                truncated: false,
              ).toJson()
            : null,
        appState: command.commandType == CockpitCommandType.describeApp
            ? const <String, Object?>{'auth': <String, Object?>{}}
            : null,
      ),
    );
  }

  @override
  Future<CockpitCommandExecution> waitFor(
    Object target, {
    bool absent = false,
  }) async {
    waitedAbsent = absent;
    return CockpitCommandExecution(
      result: CockpitCommandResult(
        success: true,
        commandId: 'waitFor',
        commandType: CockpitCommandType.waitFor,
        durationMs: 0,
      ),
    );
  }

  @override
  Future<CockpitSnapshot> collectSnapshot({
    CockpitSnapshotOptions options = const CockpitSnapshotOptions.baseline(),
  }) async {
    final now = DateTime.utc(2026, 7, 20);
    return CockpitSnapshot(
      routeName: '/',
      network: const CockpitNetworkSnapshot(
        totalEntryCount: 1,
        failureCount: 0,
        entries: <CockpitNetworkEntry>[],
      ),
      runtime: CockpitRuntimeSnapshot(
        totalEntryCount: 2,
        errorCount: 1,
        warningCount: 0,
        entries: <CockpitRuntimeEvent>[
          CockpitRuntimeEvent(
            eventId: 'e1',
            kind: CockpitRuntimeEventKind.flutterError,
            severity: CockpitRuntimeEventSeverity.error,
            message: 'err',
            recordedAt: now,
          ),
          CockpitRuntimeEvent(
            eventId: 'e2',
            kind: CockpitRuntimeEventKind.debugLog,
            severity: CockpitRuntimeEventSeverity.info,
            message: 'log',
            recordedAt: now,
          ),
        ],
      ),
    );
  }

  @override
  Future<CockpitWorldResult> applyWorld(
    CockpitWorld world, {
    bool persist = false,
  }) async {
    worldEvents.add('apply:${world.world}');
    return const CockpitWorldResult(
      changed: true,
      state: CockpitWorldState(active: true),
    );
  }

  @override
  Future<CockpitWorldResult> clearWorld({bool persist = false}) async {
    worldEvents.add('clear');
    return const CockpitWorldResult(
      changed: true,
      state: CockpitWorldState(active: false),
    );
  }

  @override
  Future<T> withWorld<T>(
    CockpitWorld world,
    Future<T> Function() action, {
    bool persist = false,
  }) async {
    worldEvents.add('with:${world.world}');
    return action();
  }

  @override
  Future<void> assertWorldHits(
    String ruleId, {
    int minHits = 1,
    int? maxHits,
    String? transport,
  }) async {
    worldEvents.add('hits:$ruleId:$minHits:$maxHits:$transport');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}
