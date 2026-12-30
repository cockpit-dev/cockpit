import 'dart:convert';
import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:lon/lon.dart';
import 'package:path/path.dart' as p;

import '../foundation/cockpit_crash_evidence_collector.dart';
import '../worker/cockpit_worker_logger.dart';

final class CockpitHandoffBundle {
  const CockpitHandoffBundle({
    required this.data,
    required this.lonText,
    required this.jsonText,
  });

  final Map<String, Object?> data;
  final String lonText;
  final String jsonText;
}

final class CockpitHandoffBuilder {
  const CockpitHandoffBuilder({
    this.maxFailedCases = 20,
    this.maxRecentErrors = 10,
    this.maxMessageLength = 320,
  });

  final int maxFailedCases;
  final int maxRecentErrors;
  final int maxMessageLength;

  CockpitHandoffBundle build({
    required CockpitTestSuiteReport report,
    CockpitWorkerLogRedactor? redactor,
    String? activeWorld,
    String? activeMock,
    List<String> recentErrors = const <String>[],
    List<CockpitCrashEvidenceSummary> crashSummaries =
        const <CockpitCrashEvidenceSummary>[],
    String? reproduceCommand,
    List<String> verifiedArtifacts = const <String>[],
  }) {
    final effectiveRedactor = redactor ?? CockpitWorkerLogRedactor();
    final counts = report.counts;
    final failedCases = <Map<String, Object?>>[];
    for (final testCase in report.cases) {
      if (testCase.outcome == CockpitRunOutcome.passed ||
          testCase.outcome == CockpitRunOutcome.skipped) {
        continue;
      }
      if (failedCases.length >= maxFailedCases) break;
      final failure = _latestFailure(testCase);
      final details = failure?.primary.redactedDetails;
      final stepId = details?['stepId'];
      final selectorHint = _selectorHint(details);
      failedCases.add(<String, Object?>{
        'entryId': testCase.entryId,
        'caseId': testCase.caseId,
        'targetId': testCase.targetId,
        'outcome': testCase.outcome.name,
        if (failure != null) 'errorCode': failure.primary.code,
        if (stepId is String && stepId.isNotEmpty) 'stepId': stepId,
        if (selectorHint != null && selectorHint.isNotEmpty)
          'selectorHint': selectorHint,
        'message': _truncate(
          failure?.primary.message ?? 'Case did not produce a passing attempt.',
        ),
        if (testCase.matrix.isNotEmpty) 'matrix': testCase.matrix,
      });
    }

    final artifacts = verifiedArtifacts.toSet().toList()..sort();
    final raw = <String, Object?>{
      'schemaVersion': 'cockpit.handoff/v1',
      'runId': report.runId,
      'suiteId': report.suiteId,
      'outcome': report.outcome.name,
      'stability': report.stability.name,
      'durationMs': report.durationMs,
      if (report.shard != null)
        'shard': '${report.shard!.index}/${report.shard!.total}',
      'counts': <String, Object?>{
        'total': counts.total,
        'passed': counts.passed,
        'failed': counts.failed,
        'blocked': counts.blocked,
        'skipped': counts.skipped,
        'flaky': counts.flaky,
      },
      if (failedCases.isNotEmpty) 'failedCases': failedCases,
      if (report.failure case final failure?)
        'suiteFailure': <String, Object?>{
          'errorCode': failure.primary.code,
          'message': _truncate(failure.primary.message),
        },
      if (activeWorld != null && activeWorld.isNotEmpty)
        'activeWorld': activeWorld,
      if (activeMock != null && activeMock.isNotEmpty) 'mock': activeMock,
      if (recentErrors.isNotEmpty)
        'recentErrors': recentErrors
            .take(maxRecentErrors)
            .map(_truncate)
            .toList(growable: false),
      if (crashSummaries.isNotEmpty)
        'crashSummary': crashSummaries
            .map((summary) => summary.toJson())
            .toList(growable: false),
      if (reproduceCommand != null && reproduceCommand.isNotEmpty)
        'reproduceCommand': reproduceCommand,
      if (artifacts.isNotEmpty) 'artifacts': artifacts,
    };

    final redacted = Map<String, Object?>.from(
      effectiveRedactor.redact(raw) as Map<Object?, Object?>,
    );
    return CockpitHandoffBundle(
      data: redacted,
      lonText: '${lon.encode(redacted)}\n',
      jsonText: '${const JsonEncoder.withIndent('  ').convert(redacted)}\n',
    );
  }

  Future<({File lonFile, File jsonFile})> writeToDirectory(
    Directory outputDir, {
    required CockpitTestSuiteReport report,
    CockpitWorkerLogRedactor? redactor,
    String? activeWorld,
    String? activeMock,
    List<String> recentErrors = const <String>[],
    List<CockpitCrashEvidenceSummary> crashSummaries =
        const <CockpitCrashEvidenceSummary>[],
    String? reproduceCommand,
    List<String> verifiedArtifacts = const <String>[],
  }) async {
    final bundle = build(
      report: report,
      redactor: redactor,
      activeWorld: activeWorld,
      activeMock: activeMock,
      recentErrors: recentErrors,
      crashSummaries: crashSummaries,
      reproduceCommand: reproduceCommand,
      verifiedArtifacts: verifiedArtifacts,
    );
    await outputDir.create(recursive: true);
    final lonFile = File(p.join(outputDir.path, 'handoff.lon'));
    final jsonFile = File(p.join(outputDir.path, 'handoff.json'));
    await _writeAtomically(lonFile, bundle.lonText);
    await _writeAtomically(jsonFile, bundle.jsonText);
    return (lonFile: lonFile, jsonFile: jsonFile);
  }

  String _truncate(String value) {
    final singleLine = value.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
    if (singleLine.length <= maxMessageLength) return singleLine;
    return '${singleLine.substring(0, maxMessageLength)}...';
  }
}

CockpitFailure? _latestFailure(CockpitTestCaseReport report) {
  for (final attempt in report.attempts.reversed) {
    final failure = attempt.failure;
    if (failure != null) return failure;
  }
  return null;
}

String? _selectorHint(Map<String, Object?>? details) {
  if (details == null) return null;
  for (final key in const <String>['selector', 'locator', 'selectorHint']) {
    final value = details[key];
    if (value != null) {
      return value is String ? value : jsonEncode(value);
    }
  }
  final resolution = details['locatorResolution'];
  if (resolution is Map<Object?, Object?>) {
    final kind = resolution['matchedKind'];
    final value = resolution['matchedValue'];
    if (kind != null && value != null) return '$kind:$value';
  }
  return null;
}

Future<void> _writeAtomically(File target, String content) async {
  final temporary = File(
    '${target.path}.$pid.${DateTime.now().microsecondsSinceEpoch}.tmp',
  );
  try {
    await temporary.writeAsString(content, flush: true);
    await temporary.rename(target.path);
  } on Object {
    if (await temporary.exists()) await temporary.delete();
    rethrow;
  }
}
