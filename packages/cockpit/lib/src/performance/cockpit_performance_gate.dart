import 'dart:math' as math;

import 'package:lon/lon.dart';

import '../foundation/cockpit_structured_input.dart';

const String cockpitMergedPerformanceSchemaVersion =
    'cockpit.performance.merged/v1';

const double _floatEpsilon = 1e-9;

/// Absolute limits and relative regression tolerances for CI performance gates.
///
/// Accepts JSON, LON, or YAML through [CockpitPerformanceBudget.parse].
final class CockpitPerformanceBudget {
  const CockpitPerformanceBudget({
    this.maxP95FrameMs,
    this.maxP99FrameMs,
    this.maxJankRatio,
    this.maxColdStartFirstFrameMs,
    this.maxPeakHeapMb,
    this.maxP95RegressionRatio,
    this.maxP99RegressionRatio,
    this.maxJankRegressionDelta,
    this.maxColdStartRegressionRatio,
    this.maxPeakHeapRegressionRatio,
  });

  final double? maxP95FrameMs;
  final double? maxP99FrameMs;
  final double? maxJankRatio;
  final double? maxColdStartFirstFrameMs;
  final double? maxPeakHeapMb;

  final double? maxP95RegressionRatio;
  final double? maxP99RegressionRatio;
  final double? maxJankRegressionDelta;
  final double? maxColdStartRegressionRatio;
  final double? maxPeakHeapRegressionRatio;

  /// Parses a budget document encoded as JSON, LON, or YAML.
  factory CockpitPerformanceBudget.parse(String source) =>
      CockpitPerformanceBudget.fromJson(decodeCockpitStructuredInput(source));

  /// Decodes a budget from a JSON-compatible map.
  factory CockpitPerformanceBudget.fromJson(Object? value) {
    final json = _asObject(value, r'$');
    const allowedKeys = <String>{
      'maxP95FrameMs',
      'maxP99FrameMs',
      'maxJankRatio',
      'maxColdStartFirstFrameMs',
      'maxPeakHeapMb',
      'maxP95RegressionRatio',
      'maxP99RegressionRatio',
      'maxJankRegressionDelta',
      'maxColdStartRegressionRatio',
      'maxPeakHeapRegressionRatio',
    };
    for (final key in json.keys) {
      if (!allowedKeys.contains(key)) {
        throw FormatException('Unknown performance budget field "$key".');
      }
    }
    return CockpitPerformanceBudget(
      maxP95FrameMs: _optionalNonNegative(json, 'maxP95FrameMs'),
      maxP99FrameMs: _optionalNonNegative(json, 'maxP99FrameMs'),
      maxJankRatio: _optionalRatio(json, 'maxJankRatio'),
      maxColdStartFirstFrameMs: _optionalNonNegative(
        json,
        'maxColdStartFirstFrameMs',
      ),
      maxPeakHeapMb: _optionalNonNegative(json, 'maxPeakHeapMb'),
      maxP95RegressionRatio: _optionalNonNegative(
        json,
        'maxP95RegressionRatio',
      ),
      maxP99RegressionRatio: _optionalNonNegative(
        json,
        'maxP99RegressionRatio',
      ),
      maxJankRegressionDelta: _optionalRatio(json, 'maxJankRegressionDelta'),
      maxColdStartRegressionRatio: _optionalNonNegative(
        json,
        'maxColdStartRegressionRatio',
      ),
      maxPeakHeapRegressionRatio: _optionalNonNegative(
        json,
        'maxPeakHeapRegressionRatio',
      ),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'maxP95FrameMs': ?maxP95FrameMs,
    'maxP99FrameMs': ?maxP99FrameMs,
    'maxJankRatio': ?maxJankRatio,
    'maxColdStartFirstFrameMs': ?maxColdStartFirstFrameMs,
    'maxPeakHeapMb': ?maxPeakHeapMb,
    'maxP95RegressionRatio': ?maxP95RegressionRatio,
    'maxP99RegressionRatio': ?maxP99RegressionRatio,
    'maxJankRegressionDelta': ?maxJankRegressionDelta,
    'maxColdStartRegressionRatio': ?maxColdStartRegressionRatio,
    'maxPeakHeapRegressionRatio': ?maxPeakHeapRegressionRatio,
  };
}

/// Comparison row for one tracked performance metric.
final class CockpitPerformanceMetricComparison {
  const CockpitPerformanceMetricComparison({
    required this.name,
    required this.unit,
    this.baseline,
    this.current,
    this.delta,
    this.regressionRatio,
    this.absoluteLimit,
    this.regressionLimit,
    required this.passed,
  });

  final String name;
  final String unit;
  final double? baseline;
  final double? current;
  final double? delta;
  final double? regressionRatio;
  final double? absoluteLimit;
  final double? regressionLimit;
  final bool passed;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'unit': unit,
    if (baseline != null) 'baseline': _round3(baseline!),
    if (current != null) 'current': _round3(current!),
    if (delta != null) 'delta': _round3(delta!),
    if (regressionRatio != null) 'regressionRatio': _round4(regressionRatio!),
    if (absoluteLimit != null) 'absoluteLimit': _round3(absoluteLimit!),
    if (regressionLimit != null) 'regressionLimit': _round4(regressionLimit!),
    'passed': passed,
  };
}

/// One budget or regression violation produced by
/// [compareCockpitPerformanceReports].
final class CockpitPerformanceViolation {
  const CockpitPerformanceViolation({
    required this.metric,
    required this.rule,
    required this.actual,
    this.baseline,
    required this.limit,
    required this.message,
  });

  final String metric;

  /// Either `'absolute'` or `'regression'`.
  final String rule;
  final double? actual;
  final double? baseline;
  final double limit;
  final String message;

  Map<String, Object?> toJson() => <String, Object?>{
    'metric': metric,
    'rule': rule,
    if (actual != null) 'actual': _round4(actual!),
    if (baseline != null) 'baseline': _round4(baseline!),
    'limit': _round4(limit),
    'message': message,
  };
}

/// Deterministic diff between a baseline and current performance report.
final class CockpitPerformanceComparisonResult {
  CockpitPerformanceComparisonResult({
    required Iterable<CockpitPerformanceMetricComparison> metrics,
    required Iterable<CockpitPerformanceViolation> violations,
    this.baselineRefreshRateHz,
    this.currentRefreshRateHz,
    this.baselineFrameBudgetMs,
    this.currentFrameBudgetMs,
  }) : metrics = List<CockpitPerformanceMetricComparison>.unmodifiable(metrics),
       violations = List<CockpitPerformanceViolation>.unmodifiable(violations);

  final List<CockpitPerformanceMetricComparison> metrics;
  final List<CockpitPerformanceViolation> violations;
  final double? baselineRefreshRateHz;
  final double? currentRefreshRateHz;
  final double? baselineFrameBudgetMs;
  final double? currentFrameBudgetMs;

  bool get passed => violations.isEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
    'passed': passed,
    if (baselineRefreshRateHz != null || currentRefreshRateHz != null)
      'display': <String, Object?>{
        if (baselineRefreshRateHz != null)
          'baselineRefreshRateHz': _round2(baselineRefreshRateHz!),
        if (currentRefreshRateHz != null)
          'currentRefreshRateHz': _round2(currentRefreshRateHz!),
        if (baselineFrameBudgetMs != null)
          'baselineFrameBudgetMs': _round2(baselineFrameBudgetMs!),
        if (currentFrameBudgetMs != null)
          'currentFrameBudgetMs': _round2(currentFrameBudgetMs!),
      },
    'metrics': <Object?>[for (final metric in metrics) metric.toJson()],
    'violations': <Object?>[
      for (final violation in violations) violation.toJson(),
    ],
  };

  /// Compact, token-efficient LON summary suitable for terminal and AI output.
  String toLonSummary() => '${lon.encode(toJson())}\n';

  /// Self-contained HTML trend comparison table (zero external assets or CDNs).
  String renderHtmlTrendTable({String title = 'Cockpit Performance Diff'}) {
    final buffer = StringBuffer()
      ..writeln('<!doctype html>')
      ..writeln('<html lang="en">')
      ..writeln('<head>')
      ..writeln('<meta charset="utf-8">')
      ..writeln('<title>${_escapeHtml(title)}</title>')
      ..writeln('<style>')
      ..writeln(
        'body{font-family:system-ui,-apple-system,sans-serif;margin:24px;color:#111827;background:#fff}',
      )
      ..writeln(
        '.badge{display:inline-block;padding:2px 8px;border-radius:999px;font-weight:600;font-size:12px}',
      )
      ..writeln('.pass{background:#dcfce7;color:#166534}')
      ..writeln('.fail{background:#fee2e2;color:#991b1b}')
      ..writeln('table{border-collapse:collapse;width:100%;margin-top:16px}')
      ..writeln(
        'th,td{border:1px solid #e5e7eb;padding:8px 12px;text-align:right;font-variant-numeric:tabular-nums}',
      )
      ..writeln('th:first-child,td:first-child{text-align:left}')
      ..writeln('th{background:#f9fafb;font-weight:600}')
      ..writeln('.meta{color:#4b5563;font-size:13px;margin-top:6px}')
      ..writeln('.violations{margin-top:16px;padding-left:20px;color:#991b1b}')
      ..writeln('</style>')
      ..writeln('</head>')
      ..writeln('<body>')
      ..writeln(
        '<h1>${_escapeHtml(title)} '
        '<span class="badge ${passed ? 'pass' : 'fail'}">'
        '${passed ? 'PASS' : 'FAIL'}</span></h1>',
      );
    if (baselineRefreshRateHz != null || currentRefreshRateHz != null) {
      buffer.writeln(
        '<p class="meta">Display: '
        'baseline ${_fmtOptional(baselineRefreshRateHz, 'Hz')} '
        '(${_fmtOptional(baselineFrameBudgetMs, 'ms')}) &rarr; '
        'current ${_fmtOptional(currentRefreshRateHz, 'Hz')} '
        '(${_fmtOptional(currentFrameBudgetMs, 'ms')})</p>',
      );
    }
    buffer
      ..writeln('<table>')
      ..writeln(
        '<thead><tr><th>Metric</th><th>Baseline</th><th>Current</th>'
        '<th>Delta</th><th>Regression</th><th>Limit</th><th>Status</th></tr></thead>',
      )
      ..writeln('<tbody>');
    for (final metric in metrics) {
      final limitParts = <String>[
        if (metric.absoluteLimit != null)
          '&le; ${_fmtMetric(metric.absoluteLimit!, metric.unit)}',
        if (metric.regressionLimit != null)
          metric.name == 'jankRatio'
              ? '+${_fmtPercent(metric.regressionLimit!)}'
              : '+${(metric.regressionLimit! * 100).toStringAsFixed(1)}%',
      ];
      buffer.writeln(
        '<tr>'
        '<td>${_escapeHtml(metric.name)}</td>'
        '<td>${metric.baseline == null ? '&mdash;' : _escapeHtml(_fmtMetric(metric.baseline!, metric.unit))}</td>'
        '<td>${metric.current == null ? '&mdash;' : _escapeHtml(_fmtMetric(metric.current!, metric.unit))}</td>'
        '<td>${metric.delta == null ? '&mdash;' : _escapeHtml(_fmtSignedMetric(metric.delta!, metric.unit))}</td>'
        '<td>${metric.regressionRatio == null ? '&mdash;' : _escapeHtml(_fmtSignedPercent(metric.regressionRatio!))}</td>'
        '<td>${limitParts.isEmpty ? '&mdash;' : limitParts.join(' / ')}</td>'
        '<td><span class="badge ${metric.passed ? 'pass' : 'fail'}">'
        '${metric.passed ? 'PASS' : 'FAIL'}</span></td>'
        '</tr>',
      );
    }
    buffer
      ..writeln('</tbody>')
      ..writeln('</table>');
    if (violations.isNotEmpty) {
      buffer.writeln('<ul class="violations">');
      for (final violation in violations) {
        buffer.writeln('<li>${_escapeHtml(violation.message)}</li>');
      }
      buffer.writeln('</ul>');
    }
    buffer
      ..writeln('</body>')
      ..writeln('</html>');
    return buffer.toString();
  }
}

/// Compares [baseline] and [current] performance reports deterministically
/// against optional [budget] limits and regression tolerances.
CockpitPerformanceComparisonResult compareCockpitPerformanceReports({
  required Map<String, Object?> baseline,
  required Map<String, Object?> current,
  CockpitPerformanceBudget? budget,
}) {
  final base = _extractMetrics(baseline, label: 'baseline');
  final cur = _extractMetrics(current, label: 'current');
  final rules = budget ?? const CockpitPerformanceBudget();

  final metrics = <CockpitPerformanceMetricComparison>[];
  final violations = <CockpitPerformanceViolation>[];

  void evaluate({
    required String name,
    required String unit,
    required double? baselineValue,
    required double? currentValue,
    double? absoluteLimit,
    double? maxRegressionRatio,
    double? maxAbsoluteDelta,
  }) {
    final delta = baselineValue != null && currentValue != null
        ? currentValue - baselineValue
        : null;
    final regressionRatio =
        baselineValue != null && currentValue != null && baselineValue > 0
        ? (currentValue - baselineValue) / baselineValue
        : null;
    var passed = true;
    if (absoluteLimit != null) {
      if (currentValue == null) {
        passed = false;
        violations.add(
          CockpitPerformanceViolation(
            metric: name,
            rule: 'absolute',
            actual: null,
            baseline: baselineValue,
            limit: absoluteLimit,
            message:
                '$name is missing from current report; cannot enforce limit '
                '${_fmtMetric(absoluteLimit, unit)}.',
          ),
        );
      } else if (currentValue > absoluteLimit + _floatEpsilon) {
        passed = false;
        violations.add(
          CockpitPerformanceViolation(
            metric: name,
            rule: 'absolute',
            actual: currentValue,
            baseline: baselineValue,
            limit: absoluteLimit,
            message:
                '$name ${_fmtMetric(currentValue, unit)} exceeds limit '
                '${_fmtMetric(absoluteLimit, unit)}.',
          ),
        );
      }
    }
    if (maxRegressionRatio != null) {
      if (baselineValue == null || currentValue == null) {
        passed = false;
        final missing = baselineValue == null && currentValue == null
            ? 'baseline and current reports'
            : baselineValue == null
            ? 'baseline report'
            : 'current report';
        violations.add(
          CockpitPerformanceViolation(
            metric: name,
            rule: 'regression',
            actual: null,
            baseline: baselineValue,
            limit: maxRegressionRatio,
            message:
                '$name is missing from $missing; cannot enforce regression '
                'limit +${(maxRegressionRatio * 100).toStringAsFixed(1)}%.',
          ),
        );
      } else if (regressionRatio != null &&
          regressionRatio > maxRegressionRatio + _floatEpsilon) {
        passed = false;
        violations.add(
          CockpitPerformanceViolation(
            metric: name,
            rule: 'regression',
            actual: regressionRatio,
            baseline: baselineValue,
            limit: maxRegressionRatio,
            message:
                '$name regressed by ${_fmtSignedPercent(regressionRatio)} '
                '(${_fmtMetric(baselineValue, unit)} -> '
                '${_fmtMetric(currentValue, unit)}), exceeding '
                '+${(maxRegressionRatio * 100).toStringAsFixed(1)}%.',
          ),
        );
      }
    }
    if (maxAbsoluteDelta != null) {
      if (baselineValue == null || currentValue == null) {
        passed = false;
        final missing = baselineValue == null && currentValue == null
            ? 'baseline and current reports'
            : baselineValue == null
            ? 'baseline report'
            : 'current report';
        violations.add(
          CockpitPerformanceViolation(
            metric: name,
            rule: 'regression',
            actual: null,
            baseline: baselineValue,
            limit: maxAbsoluteDelta,
            message:
                '$name is missing from $missing; cannot enforce regression '
                'limit +${_fmtMetric(maxAbsoluteDelta, unit)}.',
          ),
        );
      } else if (delta! > maxAbsoluteDelta + _floatEpsilon) {
        passed = false;
        violations.add(
          CockpitPerformanceViolation(
            metric: name,
            rule: 'regression',
            actual: delta,
            baseline: baselineValue,
            limit: maxAbsoluteDelta,
            message:
                '$name regressed by ${_fmtSignedMetric(delta, unit)} '
                '(${_fmtMetric(baselineValue, unit)} -> '
                '${_fmtMetric(currentValue, unit)}), exceeding '
                '+${_fmtMetric(maxAbsoluteDelta, unit)}.',
          ),
        );
      }
    }
    metrics.add(
      CockpitPerformanceMetricComparison(
        name: name,
        unit: unit,
        baseline: baselineValue,
        current: currentValue,
        delta: delta,
        regressionRatio: regressionRatio,
        absoluteLimit: absoluteLimit,
        regressionLimit: maxRegressionRatio ?? maxAbsoluteDelta,
        passed: passed,
      ),
    );
  }

  evaluate(
    name: 'p95FrameMs',
    unit: 'ms',
    baselineValue: base.p95FrameMs,
    currentValue: cur.p95FrameMs,
    absoluteLimit: rules.maxP95FrameMs,
    maxRegressionRatio: rules.maxP95RegressionRatio,
  );
  evaluate(
    name: 'p99FrameMs',
    unit: 'ms',
    baselineValue: base.p99FrameMs,
    currentValue: cur.p99FrameMs,
    absoluteLimit: rules.maxP99FrameMs,
    maxRegressionRatio: rules.maxP99RegressionRatio,
  );
  evaluate(
    name: 'jankRatio',
    unit: 'ratio',
    baselineValue: base.jankRatio,
    currentValue: cur.jankRatio,
    absoluteLimit: rules.maxJankRatio,
    maxAbsoluteDelta: rules.maxJankRegressionDelta,
  );
  evaluate(
    name: 'coldStartFirstFrameMs',
    unit: 'ms',
    baselineValue: base.coldStartFirstFrameMs,
    currentValue: cur.coldStartFirstFrameMs,
    absoluteLimit: rules.maxColdStartFirstFrameMs,
    maxRegressionRatio: rules.maxColdStartRegressionRatio,
  );
  evaluate(
    name: 'peakHeapMb',
    unit: 'mb',
    baselineValue: base.peakHeapMb,
    currentValue: cur.peakHeapMb,
    absoluteLimit: rules.maxPeakHeapMb,
    maxRegressionRatio: rules.maxPeakHeapRegressionRatio,
  );

  return CockpitPerformanceComparisonResult(
    metrics: metrics,
    violations: violations,
    baselineRefreshRateHz: base.refreshRateHz,
    currentRefreshRateHz: cur.refreshRateHz,
    baselineFrameBudgetMs: base.frameBudgetMs,
    currentFrameBudgetMs: cur.frameBudgetMs,
  );
}

/// Merges multi-platform or multi-shard performance reports without losing any
/// per-profile series. Re-merging already-merged outputs is idempotent.
Map<String, Object?> mergeCockpitPerformanceReports(
  List<Map<String, Object?>> reports,
) {
  if (reports.isEmpty) {
    throw const FormatException(
      'At least one performance report is required to merge.',
    );
  }
  final profiles = <Map<String, Object?>>[];
  for (var i = 0; i < reports.length; i += 1) {
    final doc = reports[i];
    if (doc['schema'] == cockpitMergedPerformanceSchemaVersion &&
        doc['profiles'] is List<Object?>) {
      for (final raw in doc['profiles']! as List<Object?>) {
        profiles.add(_asObject(raw, 'reports[$i].profiles[]'));
      }
      continue;
    }
    if (doc['reports'] is List<Object?>) {
      final startup = doc['startup'];
      final rawEntries = doc['reports']! as List<Object?>;
      for (var j = 0; j < rawEntries.length; j += 1) {
        final entry = _asObject(rawEntries[j], 'reports[$i].reports[$j]');
        final inner = entry['report'] is Map<Object?, Object?>
            ? _asObject(entry['report'], 'reports[$i].reports[$j].report')
            : entry;
        final label = entry['label'] is String
            ? entry['label']! as String
            : null;
        profiles.add(
          _profileEntry(
            inner,
            startup: startup is Map<Object?, Object?> ? startup : null,
            label: label,
          ),
        );
      }
      continue;
    }
    profiles.add(_profileEntry(doc));
  }
  if (profiles.isEmpty) {
    throw const FormatException('No performance profiles found to merge.');
  }
  profiles.sort((a, b) {
    final byPlatform = '${a['platform'] ?? ''}'.compareTo(
      '${b['platform'] ?? ''}',
    );
    if (byPlatform != 0) return byPlatform;
    final byBuild = '${a['build'] ?? ''}'.compareTo('${b['build'] ?? ''}');
    if (byBuild != 0) return byBuild;
    final byId = '${a['profileId'] ?? ''}'.compareTo('${b['profileId'] ?? ''}');
    if (byId != 0) return byId;
    return '${a['started'] ?? ''}'.compareTo('${b['started'] ?? ''}');
  });

  var totalFrames = 0;
  var totalJank = 0;
  double? maxP95;
  double? maxP99;
  double? maxColdStart;
  double? maxPeakHeap;
  final platforms = <String>{};
  for (final profile in profiles) {
    final platform = profile['platform'];
    if (platform is String && platform.isNotEmpty) {
      platforms.add(platform);
    }
    final report = profile['report'] is Map<Object?, Object?>
        ? _asObject(profile['report'], 'profile.report')
        : profile;
    final summary = report['summary'];
    if (summary is Map<Object?, Object?>) {
      totalFrames += _intOrZero(summary['frames']);
      totalJank += _intOrZero(summary['jank']);
    }
    final metrics = profile['metrics'];
    if (metrics is Map<Object?, Object?>) {
      maxP95 = _maxNullable(maxP95, _doubleOrNull(metrics['p95FrameMs']));
      maxP99 = _maxNullable(maxP99, _doubleOrNull(metrics['p99FrameMs']));
      maxColdStart = _maxNullable(
        maxColdStart,
        _doubleOrNull(metrics['coldStartFirstFrameMs']),
      );
      maxPeakHeap = _maxNullable(
        maxPeakHeap,
        _doubleOrNull(metrics['peakHeapMb']),
      );
    }
  }
  final sortedPlatforms = platforms.toList()..sort();

  return <String, Object?>{
    'schema': cockpitMergedPerformanceSchemaVersion,
    'profileCount': profiles.length,
    'platforms': sortedPlatforms,
    'summary': <String, Object?>{
      'frames': totalFrames,
      'jank': totalJank,
      if (totalFrames > 0) 'jankRatio': _round4(totalJank / totalFrames),
      if (maxP95 != null) 'p95FrameMs': _round3(maxP95),
      if (maxP99 != null) 'p99FrameMs': _round3(maxP99),
      if (maxColdStart != null) 'coldStartFirstFrameMs': _round3(maxColdStart),
      if (maxPeakHeap != null) 'peakHeapMb': _round3(maxPeakHeap),
    },
    'profiles': profiles,
  };
}

Map<String, Object?> _profileEntry(
  Map<String, Object?> report, {
  Map<Object?, Object?>? startup,
  String? label,
}) {
  final extracted = _extractMetricsFromSingle(report, startup: startup);
  final platform = report['platform'] is String
      ? report['platform']! as String
      : 'unknown';
  final build = report['build'] is String
      ? report['build']! as String
      : 'unknown';
  final mode = report['mode'] is String ? report['mode']! as String : 'unknown';
  final step = report['step'] is String ? report['step']! as String : label;
  final profileId = [
    platform,
    build,
    if (step != null && step.isNotEmpty) step,
  ].join(':');
  return <String, Object?>{
    'profileId': profileId,
    'platform': platform,
    'build': build,
    'mode': mode,
    if (step != null && step.isNotEmpty) 'step': step,
    if (report['started'] is String) 'started': report['started'],
    if (extracted.refreshRateHz != null)
      'refreshRateHz': _round2(extracted.refreshRateHz!),
    if (extracted.frameBudgetMs != null)
      'frameBudgetMs': _round2(extracted.frameBudgetMs!),
    'metrics': <String, Object?>{
      if (extracted.p95FrameMs != null)
        'p95FrameMs': _round3(extracted.p95FrameMs!),
      if (extracted.p99FrameMs != null)
        'p99FrameMs': _round3(extracted.p99FrameMs!),
      if (extracted.jankRatio != null)
        'jankRatio': _round4(extracted.jankRatio!),
      if (extracted.coldStartFirstFrameMs != null)
        'coldStartFirstFrameMs': _round3(extracted.coldStartFirstFrameMs!),
      if (extracted.peakHeapMb != null)
        'peakHeapMb': _round3(extracted.peakHeapMb!),
    },
    'report': report,
  };
}

final class _ExtractedMetrics {
  const _ExtractedMetrics({
    this.p95FrameMs,
    this.p99FrameMs,
    this.jankRatio,
    this.coldStartFirstFrameMs,
    this.peakHeapMb,
    this.refreshRateHz,
    this.frameBudgetMs,
  });

  final double? p95FrameMs;
  final double? p99FrameMs;
  final double? jankRatio;
  final double? coldStartFirstFrameMs;
  final double? peakHeapMb;
  final double? refreshRateHz;
  final double? frameBudgetMs;
}

_ExtractedMetrics _extractMetrics(
  Map<String, Object?> doc, {
  required String label,
}) {
  if (doc['schema'] == cockpitMergedPerformanceSchemaVersion &&
      doc['profiles'] is List<Object?>) {
    final profiles = doc['profiles']! as List<Object?>;
    if (profiles.isEmpty) {
      throw FormatException(
        'Merged $label performance report has no profiles.',
      );
    }
    final summary = doc['summary'] is Map<Object?, Object?>
        ? _asObject(doc['summary'], '$label.summary')
        : const <String, Object?>{};
    final firstProfile = _asObject(profiles.first, '$label.profiles[0]');
    return _ExtractedMetrics(
      p95FrameMs: _doubleOrNull(summary['p95FrameMs']),
      p99FrameMs: _doubleOrNull(summary['p99FrameMs']),
      jankRatio: _doubleOrNull(summary['jankRatio']),
      coldStartFirstFrameMs: _doubleOrNull(summary['coldStartFirstFrameMs']),
      peakHeapMb: _doubleOrNull(summary['peakHeapMb']),
      refreshRateHz: _doubleOrNull(firstProfile['refreshRateHz']),
      frameBudgetMs: _doubleOrNull(firstProfile['frameBudgetMs']),
    );
  }
  if (doc['reports'] is List<Object?>) {
    final rawReports = doc['reports']! as List<Object?>;
    if (rawReports.isEmpty) {
      throw FormatException('$label performance bundle contains no reports.');
    }
    final startup = doc['startup'] is Map<Object?, Object?>
        ? doc['startup']! as Map<Object?, Object?>
        : null;
    double? maxP95;
    double? maxP99;
    double? maxPeakHeap;
    double? refreshRateHz;
    double? frameBudgetMs;
    var totalFrames = 0;
    var totalJank = 0;
    for (final raw in rawReports) {
      final entry = _asObject(raw, '$label.reports[]');
      final inner = entry['report'] is Map<Object?, Object?>
          ? _asObject(entry['report'], '$label.reports[].report')
          : entry;
      final m = _extractMetricsFromSingle(inner, startup: startup);
      maxP95 = _maxNullable(maxP95, m.p95FrameMs);
      maxP99 = _maxNullable(maxP99, m.p99FrameMs);
      maxPeakHeap = _maxNullable(maxPeakHeap, m.peakHeapMb);
      refreshRateHz ??= m.refreshRateHz;
      frameBudgetMs ??= m.frameBudgetMs;
      final summary = inner['summary'];
      if (summary is Map<Object?, Object?>) {
        totalFrames += _intOrZero(summary['frames']);
        totalJank += _intOrZero(summary['jank']);
      }
    }
    return _ExtractedMetrics(
      p95FrameMs: maxP95,
      p99FrameMs: maxP99,
      jankRatio: totalFrames > 0 ? totalJank / totalFrames : null,
      coldStartFirstFrameMs: _coldStartFirstFrameMs(startup),
      peakHeapMb: maxPeakHeap,
      refreshRateHz: refreshRateHz,
      frameBudgetMs: frameBudgetMs,
    );
  }
  return _extractMetricsFromSingle(doc);
}

_ExtractedMetrics _extractMetricsFromSingle(
  Map<String, Object?> report, {
  Map<Object?, Object?>? startup,
}) {
  final summary = report['summary'] is Map<Object?, Object?>
      ? _asObject(report['summary'], 'report.summary')
      : null;
  if (summary == null) {
    throw const FormatException(
      'Performance report is missing required "summary" object.',
    );
  }
  final total = summary['total'] is Map<Object?, Object?>
      ? _asObject(summary['total'], 'report.summary.total')
      : const <String, Object?>{};
  final frameCount = _intOrZero(summary['frames']);
  final jankCount = _intOrZero(summary['jank']);
  final totalSampleCount = _intOrZero(total['n']);

  double? p95FrameMs;
  final explicitP95Us = _doubleOrNull(total['p95']);
  if (explicitP95Us != null) {
    p95FrameMs = explicitP95Us / 1000.0;
  } else if (report['frames'] is List<Object?> &&
      (report['frames']! as List<Object?>).isNotEmpty) {
    final totals = <int>[];
    for (final raw in report['frames']! as List<Object?>) {
      if (raw is Map<Object?, Object?>) {
        final s = raw['s'];
        if (s is num && s.isFinite && s >= 0) totals.add(s.round());
      }
    }
    if (totals.isNotEmpty) {
      totals.sort();
      final idx = ((totals.length * 0.95).ceil() - 1).clamp(
        0,
        totals.length - 1,
      );
      p95FrameMs = totals[idx] / 1000.0;
    }
  } else if (totalSampleCount > 0) {
    final p90Us = _doubleOrNull(total['p90']);
    final p99Us = _doubleOrNull(total['p99']);
    if (p90Us != null && p99Us != null) {
      p95FrameMs = (p90Us + (p99Us - p90Us) * (5.0 / 9.0)) / 1000.0;
    }
  }

  final p99FrameMs = totalSampleCount > 0
      ? (_doubleOrNull(total['p99']) == null
            ? null
            : _doubleOrNull(total['p99'])! / 1000.0)
      : null;
  final jankRatio = frameCount > 0 ? jankCount / frameCount : null;

  final startupMap =
      startup ??
      (report['startup'] is Map<Object?, Object?>
          ? report['startup']! as Map<Object?, Object?>
          : null);
  final coldStartFirstFrameMs = _coldStartFirstFrameMs(startupMap);

  double? peakBytes;
  final memory = report['memory'];
  if (memory is Map<Object?, Object?>) {
    final memSummary = memory['summary'];
    if (memSummary is Map<Object?, Object?>) {
      peakBytes = _maxNullable(peakBytes, _doubleOrNull(memSummary['peak']));
    }
    peakBytes = _maxNullable(peakBytes, _doubleOrNull(memory['peak']));
  }
  final devTools = report['devtools'] is Map<Object?, Object?>
      ? report['devtools']! as Map<Object?, Object?>
      : null;
  final vmem = devTools?['vmem'];
  if (vmem is Map<Object?, Object?>) {
    for (final key in const <String>['before', 'after']) {
      final snap = vmem[key];
      if (snap is Map<Object?, Object?>) {
        final root = snap['root'];
        if (root is Map<Object?, Object?>) {
          peakBytes = _maxNullable(peakBytes, _doubleOrNull(root['s']));
        }
      }
    }
  }
  final peakHeapMb = peakBytes == null ? null : peakBytes / (1024.0 * 1024.0);

  final display = devTools?['display'] is Map<Object?, Object?>
      ? devTools!['display']! as Map<Object?, Object?>
      : null;
  final refreshRateHz =
      _doubleOrNull(display?['hz']) ?? _doubleOrNull(report['refreshRateHz']);
  final budgetUs =
      _doubleOrNull(display?['bud']) ?? _doubleOrNull(total['bud']);
  final frameBudgetMs = refreshRateHz != null && refreshRateHz > 0
      ? 1000.0 / refreshRateHz
      : (budgetUs != null && budgetUs > 0 ? budgetUs / 1000.0 : null);

  return _ExtractedMetrics(
    p95FrameMs: p95FrameMs,
    p99FrameMs: p99FrameMs,
    jankRatio: jankRatio,
    coldStartFirstFrameMs: coldStartFirstFrameMs,
    peakHeapMb: peakHeapMb,
    refreshRateHz: refreshRateHz,
    frameBudgetMs: frameBudgetMs,
  );
}

Map<String, Object?> _asObject(Object? value, String path) {
  if (value is Map<Object?, Object?>) {
    return Map<String, Object?>.from(value);
  }
  throw FormatException('Expected an object at $path.');
}

double? _optionalNonNegative(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value == null) return null;
  if (value is num && value.isFinite && value >= 0) {
    return value.toDouble();
  }
  throw FormatException('$key must be a non-negative finite number.');
}

double? _optionalRatio(Map<String, Object?> json, String key) {
  final value = _optionalNonNegative(json, key);
  if (value != null && value > 1.0) {
    throw FormatException('$key must be between 0 and 1.');
  }
  return value;
}

double? _coldStartFirstFrameMs(Map<Object?, Object?>? startup) =>
    _doubleOrNull(startup?['firstMs']) ??
    _doubleOrNull(startup?['firstFrameMs']);

double? _doubleOrNull(Object? value) {
  if (value is num && value.isFinite) return value.toDouble();
  return null;
}

int _intOrZero(Object? value) {
  if (value is int) return value;
  if (value is num && value.isFinite) return value.round();
  return 0;
}

double? _maxNullable(double? a, double? b) {
  if (a == null) return b;
  if (b == null) return a;
  return math.max(a, b);
}

double _round2(double value) => (value * 100).roundToDouble() / 100;
double _round3(double value) => (value * 1000).roundToDouble() / 1000;
double _round4(double value) => (value * 10000).roundToDouble() / 10000;

String _fmtOptional(double? value, String unit) =>
    value == null ? 'n/a' : '${value.toStringAsFixed(2)} $unit';

String _fmtMetric(double value, String unit) => switch (unit) {
  'ratio' => _fmtPercent(value),
  'mb' => '${value.toStringAsFixed(2)} MB',
  _ => '${value.toStringAsFixed(2)} ms',
};

String _fmtSignedMetric(double value, String unit) {
  final sign = value > 0 ? '+' : '';
  return '$sign${_fmtMetric(value, unit)}';
}

String _fmtPercent(double ratio) => '${(ratio * 100).toStringAsFixed(2)}%';

String _fmtSignedPercent(double ratio) {
  final sign = ratio > 0 ? '+' : '';
  return '$sign${(ratio * 100).toStringAsFixed(1)}%';
}

String _escapeHtml(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;');
