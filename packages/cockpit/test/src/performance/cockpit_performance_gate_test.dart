import 'package:cockpit/src/performance/cockpit_performance_gate.dart';
import 'package:test/test.dart';

void main() {
  group('CockpitPerformanceBudget', () {
    test('parses YAML, JSON, and LON budgets identically', () {
      const yamlBudget = '''
maxP95FrameMs: 16.67
maxP99FrameMs: 25.0
maxJankRatio: 0.05
maxColdStartFirstFrameMs: 800
maxPeakHeapMb: 256
maxP95RegressionRatio: 0.1
maxP99RegressionRatio: 0.15
maxJankRegressionDelta: 0.02
maxColdStartRegressionRatio: 0.2
maxPeakHeapRegressionRatio: 0.1
''';
      final parsedYaml = CockpitPerformanceBudget.parse(yamlBudget);
      final parsedJson = CockpitPerformanceBudget.parse(
        '{"maxP95FrameMs": 16.67, "maxJankRatio": 0.05}',
      );
      final parsedLon = CockpitPerformanceBudget.parse(
        '{maxP95FrameMs: 16.67, maxJankRatio: 0.05}',
      );
      final parsedNativeLon = CockpitPerformanceBudget.parse(
        '{maxP95FrameMs:16.67 maxJankRatio:0.05}',
      );

      expect(parsedYaml.maxP95FrameMs, 16.67);
      expect(parsedYaml.maxJankRatio, 0.05);
      expect(parsedYaml.maxP99RegressionRatio, 0.15);
      expect(parsedYaml.maxJankRegressionDelta, 0.02);
      expect(parsedJson.toJson(), parsedLon.toJson());
      expect(parsedJson.toJson(), parsedNativeLon.toJson());
    });

    test('rejects unknown fields and invalid bounds', () {
      expect(
        () => CockpitPerformanceBudget.parse('{"unknownMetric": 1}'),
        throwsFormatException,
      );
      expect(
        () => CockpitPerformanceBudget.parse('{"maxP95FrameMs": -1}'),
        throwsFormatException,
      );
      expect(
        () => CockpitPerformanceBudget.parse('{"maxJankRatio": 1.5}'),
        throwsFormatException,
      );
    });
  });

  group('compareCockpitPerformanceReports', () {
    test('passes when metrics stay within absolute and regression budgets', () {
      final baseline = _report(
        platform: 'macos',
        p90Us: 8000,
        p99Us: 12000,
        jank: 1,
        frames: 100,
        refreshRateHz: 120,
        peakBytes: 100 * 1024 * 1024,
        firstFrameMs: 200,
      );
      final current = _report(
        platform: 'macos',
        p90Us: 8200,
        p99Us: 12400,
        jank: 2,
        frames: 100,
        refreshRateHz: 120,
        peakBytes: 105 * 1024 * 1024,
        firstFrameMs: 210,
      );
      const budget = CockpitPerformanceBudget(
        maxP95FrameMs: 16.67,
        maxP99FrameMs: 20.0,
        maxJankRatio: 0.05,
        maxColdStartFirstFrameMs: 500,
        maxPeakHeapMb: 200,
        maxP95RegressionRatio: 0.10,
        maxP99RegressionRatio: 0.10,
        maxJankRegressionDelta: 0.02,
        maxColdStartRegressionRatio: 0.15,
        maxPeakHeapRegressionRatio: 0.10,
      );

      final result = compareCockpitPerformanceReports(
        baseline: baseline,
        current: current,
        budget: budget,
      );

      expect(result.passed, isTrue);
      expect(result.violations, isEmpty);
      expect(result.baselineRefreshRateHz, 120);
      expect(result.currentFrameBudgetMs, closeTo(8.3333, 0.001));
      final lonSummary = result.toLonSummary();
      expect(lonSummary, contains('passed'));
      expect(lonSummary, contains('metrics:[{'));

      final html = result.renderHtmlTrendTable(title: 'Smoke <Diff>');
      expect(html, contains('PASS'));
      expect(html, contains('Smoke &lt;Diff&gt;'));
      expect(html, contains('120.00 Hz'));
      expect(html, contains('8.33 ms'));
      expect(html, isNot(contains('http://')));
      expect(html, isNot(contains('https://')));
    });

    test('reports absolute and regression violations deterministically', () {
      final baseline = _report(
        platform: 'linux',
        p90Us: 6000,
        p99Us: 10000,
        jank: 1,
        frames: 100,
        refreshRateHz: 60,
        peakBytes: 100 * 1024 * 1024,
        firstFrameMs: 180,
      );
      final current = _report(
        platform: 'linux',
        p90Us: 14000,
        p99Us: 24000,
        jank: 12,
        frames: 100,
        refreshRateHz: 60,
        peakBytes: 160 * 1024 * 1024,
        firstFrameMs: 420,
      );
      const budget = CockpitPerformanceBudget(
        maxP95FrameMs: 16.0,
        maxP99FrameMs: 20.0,
        maxJankRatio: 0.05,
        maxColdStartFirstFrameMs: 400,
        maxPeakHeapMb: 150,
        maxP95RegressionRatio: 0.2,
        maxP99RegressionRatio: 0.2,
        maxJankRegressionDelta: 0.03,
        maxColdStartRegressionRatio: 0.2,
        maxPeakHeapRegressionRatio: 0.2,
      );

      final result = compareCockpitPerformanceReports(
        baseline: baseline,
        current: current,
        budget: budget,
      );

      expect(result.passed, isFalse);
      expect(
        result.violations.map((v) => '${v.metric}:${v.rule}'),
        containsAll(const <String>[
          'p95FrameMs:absolute',
          'p95FrameMs:regression',
          'p99FrameMs:absolute',
          'p99FrameMs:regression',
          'jankRatio:absolute',
          'jankRatio:regression',
          'coldStartFirstFrameMs:absolute',
          'coldStartFirstFrameMs:regression',
          'peakHeapMb:absolute',
          'peakHeapMb:regression',
        ]),
      );
      expect(result.renderHtmlTrendTable(), contains('FAIL'));
    });

    test('enforces cold-start budgets using canonical startup.firstMs key', () {
      final baseline =
          _report(
              platform: 'macos',
              p90Us: 6000,
              p99Us: 8000,
              jank: 0,
              frames: 100,
            )
            ..['startup'] = const <String, Object?>{
              'appMs': 10,
              'firstMs': 200,
              'readyMs': 260,
            };
      final current =
          _report(
              platform: 'macos',
              p90Us: 6000,
              p99Us: 8000,
              jank: 0,
              frames: 100,
            )
            ..['startup'] = const <String, Object?>{
              'appMs': 12,
              'firstMs': 420,
              'readyMs': 510,
            };
      const budget = CockpitPerformanceBudget(
        maxColdStartFirstFrameMs: 400,
        maxColdStartRegressionRatio: 0.25,
      );

      final result = compareCockpitPerformanceReports(
        baseline: baseline,
        current: current,
        budget: budget,
      );

      expect(result.passed, isFalse);
      expect(
        result.violations.map((v) => '${v.metric}:${v.rule}'),
        containsAll(const <String>[
          'coldStartFirstFrameMs:absolute',
          'coldStartFirstFrameMs:regression',
        ]),
      );

      final bundleBaseline = <String, Object?>{
        'startup': const <String, Object?>{
          'appMs': 10,
          'firstMs': 200,
          'readyMs': 260,
        },
        'reports': <Object?>[
          _report(
            platform: 'macos',
            p90Us: 6000,
            p99Us: 8000,
            jank: 0,
            frames: 100,
          ),
        ],
      };
      final bundleCurrent = <String, Object?>{
        'startup': const <String, Object?>{
          'appMs': 12,
          'firstMs': 420,
          'readyMs': 510,
        },
        'reports': <Object?>[
          _report(
            platform: 'macos',
            p90Us: 6000,
            p99Us: 8000,
            jank: 0,
            frames: 100,
          ),
        ],
      };
      final bundleResult = compareCockpitPerformanceReports(
        baseline: bundleBaseline,
        current: bundleCurrent,
        budget: budget,
      );
      expect(bundleResult.passed, isFalse);
      expect(
        bundleResult.violations.map((v) => '${v.metric}:${v.rule}'),
        containsAll(const <String>[
          'coldStartFirstFrameMs:absolute',
          'coldStartFirstFrameMs:regression',
        ]),
      );
    });

    test('computes exact p95 from retained frame timings when present', () {
      final frames = <Object?>[
        for (var i = 0; i < 100; i += 1)
          <String, Object?>{'i': i, 's': (i + 1) * 100},
      ];
      final base = _report(
        platform: 'macos',
        p90Us: 9000,
        p99Us: 9900,
        jank: 0,
        frames: 100,
        rawFrames: frames,
      );
      final cur = _report(
        platform: 'macos',
        p90Us: 9000,
        p99Us: 9900,
        jank: 0,
        frames: 100,
        rawFrames: frames,
      );

      final result = compareCockpitPerformanceReports(
        baseline: base,
        current: cur,
      );
      final p95 = result.metrics.firstWhere((m) => m.name == 'p95FrameMs');
      expect(p95.current, 9.5);
    });

    test('fails when budgeted absolute or regression metrics are missing', () {
      final emptyFrames = _report(
        platform: 'macos',
        p90Us: 8000,
        p99Us: 12000,
        jank: 0,
        frames: 0,
      );
      const budget = CockpitPerformanceBudget(
        maxP95FrameMs: 16.0,
        maxColdStartFirstFrameMs: 400,
        maxP95RegressionRatio: 0.1,
        maxJankRegressionDelta: 0.02,
      );

      final result = compareCockpitPerformanceReports(
        baseline: emptyFrames,
        current: emptyFrames,
        budget: budget,
      );

      expect(result.passed, isFalse);
      expect(
        result.violations.map((v) => '${v.metric}:${v.rule}'),
        containsAll(const <String>[
          'p95FrameMs:absolute',
          'p95FrameMs:regression',
          'jankRatio:regression',
          'coldStartFirstFrameMs:absolute',
        ]),
      );
      for (final violation in result.violations) {
        expect(violation.actual, isNull);
        expect(violation.toJson().containsKey('actual'), isFalse);
      }
      expect(result.toLonSummary(), contains('missing'));
    });
  });

  group('mergeCockpitPerformanceReports', () {
    test(
      'merges multi-platform profiles idempotently without losing series',
      () {
        final linux = _report(
          platform: 'linux',
          step: 'scroll',
          p90Us: 10000,
          p99Us: 15000,
          jank: 2,
          frames: 100,
          refreshRateHz: 60,
          peakBytes: 90 * 1024 * 1024,
        );
        final macos = _report(
          platform: 'macos',
          step: 'scroll',
          p90Us: 6000,
          p99Us: 8000,
          jank: 1,
          frames: 100,
          refreshRateHz: 120,
          peakBytes: 120 * 1024 * 1024,
        );

        final merged = mergeCockpitPerformanceReports([macos, linux]);
        expect(merged['schema'], cockpitMergedPerformanceSchemaVersion);
        expect(merged['profileCount'], 2);
        expect(merged['platforms'], const <String>['linux', 'macos']);

        final summary = merged['summary']! as Map<String, Object?>;
        expect(summary['frames'], 200);
        expect(summary['jank'], 3);
        expect(summary['jankRatio'], 0.015);
        expect(summary['peakHeapMb'], 120.0);

        final profiles = merged['profiles']! as List<Object?>;
        expect(
          profiles.map((p) => (p as Map<String, Object?>)['platform']),
          const <String>['linux', 'macos'],
        );

        // Re-merging preserves identical profile series.
        final remerged = mergeCockpitPerformanceReports([merged]);
        expect(remerged['profileCount'], 2);
        expect(remerged['platforms'], const <String>['linux', 'macos']);
      },
    );

    test('rejects empty report list', () {
      expect(
        () => mergeCockpitPerformanceReports(const []),
        throwsFormatException,
      );
    });
  });
}

Map<String, Object?> _report({
  required String platform,
  String step = 'home',
  required int p90Us,
  required int p99Us,
  required int jank,
  required int frames,
  double refreshRateHz = 60,
  int? peakBytes,
  int? firstFrameMs,
  List<Object?>? rawFrames,
}) {
  final budgetUs = (1000000 / refreshRateHz).round();
  return <String, Object?>{
    'schema': 'cockpit.performance/v2',
    'started': '2026-12-30T00:00:00.000Z',
    'finished': '2026-12-30T00:00:01.000Z',
    'durationUs': 1000000,
    'durationMs': 1000,
    'platform': platform,
    'build': 'profile',
    'mode': 'profile',
    'step': step,
    if (firstFrameMs != null)
      'startup': <String, Object?>{'firstFrameMs': firstFrameMs},
    'summary': <String, Object?>{
      'frames': frames,
      'jank': jank,
      'build': <String, Object?>{
        'n': frames,
        'bud': budgetUs,
        'avg': p90Us ~/ 2,
        'p50': p90Us ~/ 2,
        'p90': p90Us,
        'p99': p99Us,
        'max': p99Us,
        'miss': jank,
      },
      'raster': <String, Object?>{
        'n': frames,
        'bud': budgetUs,
        'avg': p90Us ~/ 2,
        'p50': p90Us ~/ 2,
        'p90': p90Us,
        'p99': p99Us,
        'max': p99Us,
        'miss': jank,
      },
      'vsync': <String, Object?>{
        'n': frames,
        'bud': budgetUs,
        'avg': 0,
        'p50': 0,
        'p90': 0,
        'p99': 0,
        'max': 0,
        'miss': 0,
      },
      'total': <String, Object?>{
        'n': frames,
        'bud': budgetUs,
        'avg': p90Us ~/ 2,
        'p50': p90Us ~/ 2,
        'p90': p90Us,
        'p99': p99Us,
        'max': p99Us,
        'miss': jank,
      },
      'layerCache': const <String, Object?>{'count': 0, 'bytes': 0},
      'pictureCache': const <String, Object?>{'count': 0, 'bytes': 0},
    },
    'frames': ?rawFrames,
    if (peakBytes != null)
      'memory': <String, Object?>{
        'summary': <String, Object?>{'peak': peakBytes},
      },
    'devtools': <String, Object?>{
      'source': 'display',
      'state': 'available',
      'display': <String, Object?>{'hz': refreshRateHz, 'bud': budgetUs},
    },
  };
}
