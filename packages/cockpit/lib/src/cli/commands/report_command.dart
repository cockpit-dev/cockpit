import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;

import '../../suite/cockpit_suite_report_merger.dart';
import '../../suite/cockpit_suite_report_renderer.dart';
import '../../worker/cockpit_worker_logger.dart';
import '../cockpit_cli_runtime.dart';

const int _maximumReportBytes = 64 * 1024 * 1024;
const String cockpitVerifyReportSchemaVersion = 'cockpit.verify.report/v1';

final RegExp _xmlIllegalControlChars = RegExp(
  r'[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]',
);
final RegExp _sensitiveCiEnvKey = RegExp(
  r'(?:^|_)(?:TOKEN|SECRET|KEY|PASSWORD|CREDENTIAL)$',
  caseSensitive: false,
);

/// Strips characters forbidden by XML 1.0 (including ANSI ESC `\x1b`).
String cockpitSanitizeXmlText(String value) =>
    value.replaceAll(_xmlIllegalControlChars, '');

/// Sanitizes XML 1.0 control characters and escapes attribute/text entities.
String cockpitEscapeXml(String value) => cockpitSanitizeXmlText(value)
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');

/// Registers sensitive CI environment variable values (length >= 6) into
/// [redactor] and returns the sorted list of registered variable names.
List<String> cockpitRegisterSensitiveCiEnvironment(
  CockpitWorkerLogRedactor redactor,
  Map<String, String> environment,
) {
  final registered = <String>[];
  for (final entry in environment.entries) {
    if (!_sensitiveCiEnvKey.hasMatch(entry.key)) continue;
    if (entry.value.length <
        CockpitWorkerLogRedactor.minimumSensitiveValueLength) {
      continue;
    }
    redactor.registerSensitiveValue(entry.value);
    registered.add(entry.key);
  }
  registered.sort();
  return List<String>.unmodifiable(registered);
}

/// Appends [markdown] to `GITHUB_STEP_SUMMARY` when set in [environment].
/// Returns the target path if written, otherwise `null`.
Future<String?> cockpitAppendGithubSummary(
  String markdown, {
  required Map<String, String> environment,
}) async {
  final summaryPath = environment['GITHUB_STEP_SUMMARY']?.trim();
  if (summaryPath == null || summaryPath.isEmpty) return null;
  final file = File(summaryPath);
  await file.parent.create(recursive: true);
  final suffix = markdown.endsWith('\n') ? '' : '\n';
  await file.writeAsString(
    '$markdown$suffix',
    mode: FileMode.append,
    flush: true,
  );
  return summaryPath;
}

/// Writes [content] atomically via a sibling temp file, removing it on failure.
Future<void> cockpitWriteTextAtomically(String path, String content) async {
  final file = File(path);
  await file.parent.create(recursive: true);
  final temp = File(
    '${file.path}.tmp-$pid-${DateTime.now().microsecondsSinceEpoch}',
  );
  try {
    await temp.writeAsString(content, flush: true);
    await temp.rename(file.path);
  } on Object {
    if (await temp.exists()) {
      await temp.delete();
    }
    rethrow;
  }
}

final class CockpitReportMergeRequest {
  CockpitReportMergeRequest({
    required Iterable<String> inputs,
    required this.outputDirectory,
    required this.githubSummary,
    required this.redactor,
    Map<String, String>? environment,
  }) : inputs = List<String>.unmodifiable(inputs),
       environment = Map<String, String>.unmodifiable(
         environment ?? Platform.environment,
       );

  final List<String> inputs;
  final String outputDirectory;
  final bool githubSummary;
  final CockpitWorkerLogRedactor redactor;
  final Map<String, String> environment;
}

final class CockpitReportMergeResult {
  CockpitReportMergeResult({
    required this.outputDirectory,
    required this.inputCount,
    required this.outcome,
    required this.stability,
    required Map<String, int> counts,
    required Map<String, String> reportPaths,
    this.githubSummaryPath,
  }) : counts = Map<String, int>.unmodifiable(counts),
       reportPaths = Map<String, String>.unmodifiable(reportPaths);

  final String outputDirectory;
  final int inputCount;
  final String outcome;
  final String stability;
  final Map<String, int> counts;
  final Map<String, String> reportPaths;
  final String? githubSummaryPath;

  Map<String, Object?> toJson() => <String, Object?>{
    'outputDirectory': outputDirectory,
    'inputCount': inputCount,
    'outcome': outcome,
    'stability': stability,
    'counts': counts,
    'reportPaths': reportPaths,
    'githubSummaryPath': ?githubSummaryPath,
  };
}

typedef CockpitReportMergeHandler =
    Future<CockpitReportMergeResult> Function(
      CockpitReportMergeRequest request,
    );

final class CockpitReportCommand extends Command<int> {
  CockpitReportCommand(
    this.runtime, {
    CockpitReportMergeHandler? mergeHandler,
    Map<String, String>? environment,
  }) {
    final handler = mergeHandler ?? defaultCockpitReportMerge;
    final env = environment ?? Platform.environment;
    addSubcommand(
      CockpitLeafCommand(
        runtime: runtime,
        name: 'merge',
        description:
            'Merge multiple sharded Cockpit report.json files into one bundle.',
        example:
            'cockpit report merge --inputs shard-1,shard-2 --out merged-report',
        configure: (parser) => parser
          ..addOption(
            'inputs',
            help: 'Comma-separated report directories or report.json files.',
          )
          ..addMultiOption(
            'input',
            help: 'Report directory or report.json file (repeatable).',
          )
          ..addOption(
            'out',
            mandatory: true,
            help: 'Output directory for merged JSON, JUnit, HTML, and summary.',
          )
          ..addFlag(
            'github-summary',
            negatable: false,
            help: 'Append the merged Markdown summary to GITHUB_STEP_SUMMARY.',
          ),
        action: (arguments) async {
          final rawInputs = <String>[
            if (arguments.option('inputs') case final csv?)
              for (final part in csv.split(','))
                if (part.trim().isNotEmpty) part.trim(),
            for (final item in arguments.multiOption('input'))
              if (item.trim().isNotEmpty) item.trim(),
          ];
          if (rawInputs.isEmpty) {
            throw const FormatException(
              'Provide at least one input via --inputs or --input.',
            );
          }
          final resolvedInputs = <String>[
            for (final item in rawInputs)
              p.normalize(
                p.isAbsolute(item)
                    ? item
                    : p.join(runtime.workingDirectory, item),
              ),
          ];
          final outArg = arguments.option('out')!;
          final outputDirectory = p.normalize(
            p.isAbsolute(outArg)
                ? outArg
                : p.join(runtime.workingDirectory, outArg),
          );
          final redactor = CockpitWorkerLogRedactor();
          cockpitRegisterSensitiveCiEnvironment(redactor, env);
          final result = await handler(
            CockpitReportMergeRequest(
              inputs: resolvedInputs,
              outputDirectory: outputDirectory,
              githubSummary: arguments.flag('github-summary'),
              redactor: redactor,
              environment: env,
            ),
          );
          await runtime.success(redactor.redact(result.toJson()));
          return cockpitSuccessExitCode;
        },
      ),
    );
  }

  final CockpitCliRuntime runtime;

  @override
  String get name => 'report';

  @override
  String get description => 'Inspect and merge Cockpit verification reports.';
}

Future<CockpitReportMergeResult> defaultCockpitReportMerge(
  CockpitReportMergeRequest request,
) async {
  final loaded = <({String path, Map<String, Object?> root})>[];
  var sawCanonicalV2 = false;
  var sawLegacyV1 = false;

  for (final input in request.inputs) {
    final reportFile = await _resolveReportFile(input);
    final length = await reportFile.length();
    if (length > _maximumReportBytes) {
      throw FormatException(
        'Report file exceeds ${_maximumReportBytes ~/ (1024 * 1024)} MiB: '
        '${reportFile.path}.',
      );
    }
    final decoded = jsonDecode(await reportFile.readAsString());
    if (decoded is! Map<Object?, Object?>) {
      throw FormatException(
        'Report must be a JSON object: ${reportFile.path}.',
      );
    }
    final root = <String, Object?>{
      for (final entry in decoded.entries) '${entry.key}': entry.value,
    };
    final schema = root['schemaVersion'];
    if (schema == 'cockpit.report/v2' || schema == 'cockpit.report.bundle/v2') {
      sawCanonicalV2 = true;
    } else if (schema == cockpitVerifyReportSchemaVersion ||
        schema == 'cockpit.report.merged/v1') {
      sawLegacyV1 = true;
    } else {
      throw FormatException(
        'Unsupported report schemaVersion "$schema" in ${reportFile.path}.',
      );
    }
    loaded.add((path: reportFile.path, root: root));
  }

  if (sawCanonicalV2 && sawLegacyV1) {
    throw const FormatException(
      'Cannot mix canonical cockpit.report/v2 reports with legacy '
      'cockpit.verify.report/v1 reports.',
    );
  }
  if (sawCanonicalV2) {
    return _mergeCanonicalReports(request, loaded);
  }

  final redactor = request.redactor;
  final mergedCases = <Map<String, Object?>>[];
  final seenKeys = <String>{};
  final suiteIds = <String>{};
  final failures = <Map<String, Object?>>[];
  var durationMs = 0;
  var anyFlaky = false;

  for (final item in loaded) {
    final parsed = _normalizeLegacyReportPayload(item.root, item.path);
    suiteIds.add(parsed.suiteId);
    final shardDuration = parsed.durationMs < 0 ? 0 : parsed.durationMs;
    durationMs += shardDuration;
    if (parsed.stability == 'flaky') {
      anyFlaky = true;
    }
    if (parsed.failure != null) {
      failures.add(redactor.redact(parsed.failure) as Map<String, Object?>);
    }
    for (final testCase in parsed.cases) {
      final entryId =
          testCase['entryId'] ?? testCase['caseId'] ?? testCase['id'];
      final targetId = testCase['targetId'] ?? 'default';
      final matrix = jsonEncode(
        testCase['matrix'] ?? const <String, Object?>{},
      );
      final key = '${parsed.suiteId}\u0000$entryId\u0000$targetId\u0000$matrix';
      if (!seenKeys.add(key)) {
        throw FormatException(
          'Duplicate case entry "$entryId" on "$targetId" across merged inputs.',
        );
      }
      if (testCase['stability'] == 'flaky') {
        anyFlaky = true;
      }
      mergedCases.add(redactor.redact(testCase) as Map<String, Object?>);
    }
  }

  final counts = _computeCounts(mergedCases);
  final outcome = _deriveOutcome(counts, hasSuiteFailure: failures.isNotEmpty);
  final stability = anyFlaky ? 'flaky' : 'stable';
  final suiteLabel = suiteIds.length == 1
      ? suiteIds.single
      : 'merged (${suiteIds.length} suites)';

  final mergedDocument =
      redactor.redact(<String, Object?>{
            'schemaVersion': 'cockpit.report.merged/v1',
            'generatedAt': DateTime.now().toUtc().toIso8601String(),
            'suiteId': suiteLabel,
            'suiteIds': suiteIds.toList()..sort(),
            'inputCount': request.inputs.length,
            'outcome': outcome,
            'stability': stability,
            'durationMs': durationMs,
            'counts': counts,
            if (failures.isNotEmpty) 'failures': failures,
            'cases': mergedCases,
          })!
          as Map<String, Object?>;

  final jsonText = const JsonEncoder.withIndent('  ').convert(mergedDocument);
  final junitText = _renderMergedJunit(
    suiteName: suiteLabel,
    durationMs: durationMs,
    counts: counts,
    cases: mergedCases,
    failures: failures,
  );
  final summaryText = _renderMergedSummary(
    suiteName: suiteLabel,
    inputCount: request.inputs.length,
    outcome: outcome,
    stability: stability,
    durationMs: durationMs,
    counts: counts,
    cases: mergedCases,
    failures: failures,
  );
  final htmlText = _renderMergedHtml(
    suiteName: suiteLabel,
    inputCount: request.inputs.length,
    outcome: outcome,
    stability: stability,
    durationMs: durationMs,
    counts: counts,
    cases: mergedCases,
    failures: failures,
  );

  await Directory(request.outputDirectory).create(recursive: true);
  final jsonPath = p.join(request.outputDirectory, 'report.json');
  final junitPath = p.join(request.outputDirectory, 'junit.xml');
  final htmlPath = p.join(request.outputDirectory, 'index.html');
  final summaryPath = p.join(request.outputDirectory, 'summary.md');

  await cockpitWriteTextAtomically(jsonPath, jsonText);
  await cockpitWriteTextAtomically(junitPath, junitText);
  await cockpitWriteTextAtomically(htmlPath, htmlText);
  await cockpitWriteTextAtomically(summaryPath, summaryText);

  String? githubSummaryPath;
  if (request.githubSummary) {
    githubSummaryPath = await cockpitAppendGithubSummary(
      summaryText,
      environment: request.environment,
    );
  }

  return CockpitReportMergeResult(
    outputDirectory: request.outputDirectory,
    inputCount: request.inputs.length,
    outcome: outcome,
    stability: stability,
    counts: counts,
    reportPaths: <String, String>{
      'json': jsonPath,
      'junit': junitPath,
      'html': htmlPath,
      'summary': summaryPath,
    },
    githubSummaryPath: githubSummaryPath,
  );
}

Future<File> _resolveReportFile(String inputPath) async {
  final type = await FileSystemEntity.type(inputPath, followLinks: false);
  if (type == FileSystemEntityType.notFound) {
    throw FileSystemException('Report input does not exist.', inputPath);
  }
  final candidate = type == FileSystemEntityType.directory
      ? p.join(inputPath, 'report.json')
      : inputPath;
  final candidateType = await FileSystemEntity.type(
    candidate,
    followLinks: false,
  );
  if (candidateType != FileSystemEntityType.file) {
    throw FormatException(
      'Report input must resolve to a regular file: $candidate.',
    );
  }
  return File(candidate);
}

Future<CockpitReportMergeResult> _mergeCanonicalReports(
  CockpitReportMergeRequest request,
  List<({String path, Map<String, Object?> root})> loaded,
) async {
  const renderer = CockpitSuiteReportRenderer();
  const merger = CockpitSuiteReportMerger(renderer: renderer);
  final reports = <CockpitTestSuiteReport>[];
  final executions = <CockpitTestReportExecution>[];
  final executionSources =
      <({Directory sourceDir, CockpitTestReportExecution execution})>[];

  for (final item in loaded) {
    final sourceDir = Directory(p.dirname(item.path));
    if (item.root['schemaVersion'] == 'cockpit.report.bundle/v2') {
      final bundle = CockpitTestReportBundle.fromJson(item.root);
      reports.add(bundle.report);
      executions.addAll(bundle.executions);
      for (final execution in bundle.executions) {
        executionSources.add((sourceDir: sourceDir, execution: execution));
      }
    } else {
      reports.add(CockpitTestSuiteReport.fromJson(item.root));
    }
  }

  final merged = merger.merge(reports);
  final matchingExecutions = merger.mergeExecutions(
    reports,
    executions,
    mergedRunId: merged.runId,
  );
  final mergedBundle = CockpitTestReportBundle(
    generatedAt: merged.finishedAt.toUtc(),
    report: merged,
    executions: matchingExecutions,
  );
  // Redact before rendering so XML/HTML escaping cannot obscure secret matches.
  final redactedBundle = CockpitTestReportBundle.fromJson(
    request.redactor.redact(mergedBundle.toJson()),
  );
  final redactedReport = redactedBundle.report;

  final outputDirectory = Directory(request.outputDirectory);
  await outputDirectory.create(recursive: true);
  await merger.copyArtifactsForMergedExecutions(
    shardReports: reports,
    executions: executionSources,
    outputDir: outputDirectory,
  );
  final jsonPath = p.join(request.outputDirectory, 'report.json');
  final junitPath = p.join(request.outputDirectory, 'junit.xml');
  final htmlPath = p.join(request.outputDirectory, 'index.html');
  final summaryPath = p.join(request.outputDirectory, 'summary.md');

  await cockpitWriteTextAtomically(
    jsonPath,
    '${const JsonEncoder.withIndent('  ').convert(redactedBundle.toJson())}\n',
  );
  await cockpitWriteTextAtomically(junitPath, renderer.junit(redactedReport));
  await cockpitWriteTextAtomically(htmlPath, renderer.html(redactedBundle));
  await cockpitWriteTextAtomically(
    summaryPath,
    renderer.summary(redactedBundle),
  );

  String? githubSummaryPath;
  if (request.githubSummary) {
    final ghSummary = renderer.renderGitHubStepSummary(redactedReport);
    await cockpitWriteTextAtomically(
      p.join(request.outputDirectory, 'github-step-summary.md'),
      ghSummary,
    );
    githubSummaryPath = await cockpitAppendGithubSummary(
      ghSummary,
      environment: request.environment,
    );
  }

  return CockpitReportMergeResult(
    outputDirectory: request.outputDirectory,
    inputCount: request.inputs.length,
    outcome: redactedReport.outcome.name,
    stability: redactedReport.stability.name,
    counts: <String, int>{
      for (final entry in redactedReport.counts.toJson().entries)
        entry.key: entry.value! as int,
    },
    reportPaths: <String, String>{
      'json': jsonPath,
      'junit': junitPath,
      'html': htmlPath,
      'summary': summaryPath,
    },
    githubSummaryPath: githubSummaryPath,
  );
}

({
  String suiteId,
  int durationMs,
  String stability,
  Map<String, Object?>? failure,
  List<Map<String, Object?>> cases,
})
_normalizeLegacyReportPayload(Map<String, Object?> report, String sourcePath) {
  final rawCases = report['cases'];
  if (rawCases is! List<Object?>) {
    throw FormatException('Report is missing a "cases" array: $sourcePath.');
  }
  final cases = <Map<String, Object?>>[];
  for (final item in rawCases) {
    if (item is! Map<Object?, Object?>) {
      throw FormatException(
        'Report case entry must be an object: $sourcePath.',
      );
    }
    cases.add(<String, Object?>{
      for (final entry in item.entries) '${entry.key}': entry.value,
    });
  }
  final failureRaw = report['failure'];
  final failure = failureRaw is Map<Object?, Object?>
      ? <String, Object?>{
          for (final entry in failureRaw.entries) '${entry.key}': entry.value,
        }
      : null;
  final durationRaw = report['durationMs'];
  return (
    suiteId: '${report['suiteId'] ?? 'suite'}',
    durationMs: durationRaw is int ? durationRaw : 0,
    stability: '${report['stability'] ?? 'stable'}',
    failure: failure,
    cases: cases,
  );
}

Map<String, int> _computeCounts(List<Map<String, Object?>> cases) {
  final counts = <String, int>{
    'total': cases.length,
    'passed': 0,
    'failed': 0,
    'blocked': 0,
    'skipped': 0,
    'cancelled': 0,
    'interrupted': 0,
    'internalError': 0,
    'flaky': 0,
  };
  for (final testCase in cases) {
    final outcome = '${testCase['outcome'] ?? 'passed'}';
    if (counts.containsKey(outcome)) {
      counts[outcome] = counts[outcome]! + 1;
    } else {
      counts['internalError'] = counts['internalError']! + 1;
    }
    if (testCase['stability'] == 'flaky') {
      counts['flaky'] = counts['flaky']! + 1;
    }
  }
  return counts;
}

String _deriveOutcome(
  Map<String, int> counts, {
  required bool hasSuiteFailure,
}) {
  if (counts['internalError']! > 0 || hasSuiteFailure) return 'internalError';
  if (counts['interrupted']! > 0) return 'interrupted';
  if (counts['cancelled']! > 0) return 'cancelled';
  if (counts['failed']! > 0) return 'failed';
  if (counts['blocked']! > 0) return 'blocked';
  return 'passed';
}

String _renderMergedJunit({
  required String suiteName,
  required int durationMs,
  required Map<String, int> counts,
  required List<Map<String, Object?>> cases,
  required List<Map<String, Object?>> failures,
}) {
  final failureCount = counts['failed']! + counts['blocked']!;
  final errorCount =
      counts['cancelled']! +
      counts['interrupted']! +
      counts['internalError']! +
      failures.length;
  final totalTests = counts['total']! + failures.length;
  final buffer = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
    ..writeln(
      '<testsuite name="${cockpitEscapeXml(suiteName)}" '
      'tests="$totalTests" failures="$failureCount" errors="$errorCount" '
      'skipped="${counts['skipped']}" time="${_seconds(durationMs)}">',
    );
  for (final testCase in cases) {
    final name =
        '${testCase['entryId'] ?? testCase['caseId'] ?? testCase['id'] ?? 'case'}';
    final outcome = '${testCase['outcome'] ?? 'passed'}';
    final caseMs = _caseDurationMs(testCase);
    buffer.write(
      '  <testcase classname="${cockpitEscapeXml(suiteName)}" '
      'name="${cockpitEscapeXml(name)}" time="${_seconds(caseMs)}">',
    );
    switch (outcome) {
      case 'passed':
        break;
      case 'skipped':
        buffer.write('<skipped/>');
      case 'failed' || 'blocked':
        buffer.write(
          '<failure type="${cockpitEscapeXml(outcome)}" '
          'message="${cockpitEscapeXml(_caseFailureMessage(testCase))}"/>',
        );
      default:
        buffer.write(
          '<error type="${cockpitEscapeXml(outcome)}" '
          'message="${cockpitEscapeXml(_caseFailureMessage(testCase))}"/>',
        );
    }
    buffer.writeln('</testcase>');
  }
  for (var index = 0; index < failures.length; index += 1) {
    final failure = failures[index];
    final message = _extractFailureMessage(failure);
    buffer.writeln(
      '  <testcase classname="${cockpitEscapeXml(suiteName)}" '
      'name="[suite failure ${index + 1}]" time="0.000">'
      '<error type="suiteFailure" message="${cockpitEscapeXml(message)}"/>'
      '</testcase>',
    );
  }
  buffer.writeln('</testsuite>');
  return buffer.toString();
}

String _renderMergedSummary({
  required String suiteName,
  required int inputCount,
  required String outcome,
  required String stability,
  required int durationMs,
  required Map<String, int> counts,
  required List<Map<String, Object?>> cases,
  required List<Map<String, Object?>> failures,
}) {
  final buffer = StringBuffer()
    ..writeln('# Cockpit merged verification summary')
    ..writeln()
    ..writeln('- Suite: `$suiteName`')
    ..writeln('- Inputs: $inputCount')
    ..writeln('- Outcome: `$outcome`')
    ..writeln('- Stability: `$stability`')
    ..writeln('- Duration: `$durationMs ms`')
    ..writeln(
      '- Counts: ${counts['passed']} passed, ${counts['failed']} failed, '
      '${counts['blocked']} blocked, ${counts['skipped']} skipped, '
      '${counts['flaky']} flaky',
    );
  final failedCases = cases
      .where(
        (item) => item['outcome'] != 'passed' && item['outcome'] != 'skipped',
      )
      .toList(growable: false);
  if (failures.isNotEmpty || failedCases.isNotEmpty) {
    buffer
      ..writeln()
      ..writeln('## Failures')
      ..writeln();
    for (final failure in failures) {
      buffer.writeln('- Suite failure: ${_extractFailureMessage(failure)}');
    }
    for (final item in failedCases) {
      final name = item['entryId'] ?? item['caseId'] ?? item['id'] ?? 'case';
      buffer.writeln(
        '- `$name`: `${item['outcome']}` — ${_caseFailureMessage(item)}',
      );
    }
  }
  return buffer.toString();
}

String _renderMergedHtml({
  required String suiteName,
  required int inputCount,
  required String outcome,
  required String stability,
  required int durationMs,
  required Map<String, int> counts,
  required List<Map<String, Object?>> cases,
  required List<Map<String, Object?>> failures,
}) {
  final rows = StringBuffer();
  for (final item in cases) {
    final name = '${item['entryId'] ?? item['caseId'] ?? item['id'] ?? 'case'}';
    final status = '${item['outcome'] ?? 'passed'}';
    final caseMs = _caseDurationMs(item);
    rows.writeln(
      '<tr><td>${cockpitEscapeXml(name)}</td>'
      '<td>${cockpitEscapeXml(status)}</td>'
      '<td>${cockpitEscapeXml('${item['stability'] ?? 'stable'}')}</td>'
      '<td>$caseMs ms</td>'
      '<td>${cockpitEscapeXml(_caseFailureMessage(item))}</td></tr>',
    );
  }
  final failureSection = failures.isEmpty
      ? ''
      : '<h2>Suite Failures</h2><ul>${failures.map((f) => '<li>${cockpitEscapeXml(_extractFailureMessage(f))}</li>').join()}</ul>';
  return '''
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>Cockpit Merged Report — ${cockpitEscapeXml(suiteName)}</title>
<style>body{font-family:system-ui,sans-serif;margin:2rem;color:#111}table{border-collapse:collapse;width:100%}th,td{border:1px solid #ddd;padding:.5rem;text-align:left}</style>
</head>
<body>
<h1>${cockpitEscapeXml(suiteName)}</h1>
<p>Inputs: $inputCount | Outcome: <strong>${cockpitEscapeXml(outcome)}</strong> | Stability: ${cockpitEscapeXml(stability)} | Duration: $durationMs ms</p>
<p>${counts['passed']} passed, ${counts['failed']} failed, ${counts['blocked']} blocked, ${counts['skipped']} skipped, ${counts['flaky']} flaky</p>
$failureSection
<table>
<thead><tr><th>Case</th><th>Outcome</th><th>Stability</th><th>Duration</th><th>Detail</th></tr></thead>
<tbody>
$rows</tbody>
</table>
</body>
</html>
''';
}

int _caseDurationMs(Map<String, Object?> testCase) {
  final direct = testCase['durationMs'];
  if (direct is int) return direct < 0 ? 0 : direct;
  final attempts = testCase['attempts'];
  if (attempts is List<Object?>) {
    var total = 0;
    for (final attempt in attempts) {
      if (attempt is Map<Object?, Object?> && attempt['durationMs'] is int) {
        final value = attempt['durationMs']! as int;
        if (value > 0) total += value;
      }
    }
    return total;
  }
  return 0;
}

String _caseFailureMessage(Map<String, Object?> testCase) {
  final failure = testCase['failure'];
  if (failure is Map<Object?, Object?>) {
    return _extractFailureMessage(failure);
  }
  final outcome = '${testCase['outcome'] ?? 'passed'}';
  return outcome == 'passed' || outcome == 'skipped' ? '' : outcome;
}

String _extractFailureMessage(Map<Object?, Object?> failure) {
  final primary = failure['primary'];
  if (primary is Map<Object?, Object?> && primary['message'] != null) {
    return '${primary['message']}';
  }
  if (failure['message'] != null) return '${failure['message']}';
  return '${failure['code'] ?? 'failure'}';
}

String _seconds(int durationMs) =>
    ((durationMs < 0 ? 0 : durationMs) / 1000).toStringAsFixed(3);
