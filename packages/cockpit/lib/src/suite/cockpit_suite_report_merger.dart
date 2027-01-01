import 'dart:convert';
import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;

import 'cockpit_suite_report_renderer.dart';

final class CockpitSuiteReportMerger {
  const CockpitSuiteReportMerger({
    CockpitSuiteReportRenderer renderer = const CockpitSuiteReportRenderer(),
  }) : _renderer = renderer;

  final CockpitSuiteReportRenderer _renderer;

  CockpitTestSuiteReport merge(
    List<CockpitTestSuiteReport> shardReports, {
    String? runId,
  }) {
    if (shardReports.isEmpty) {
      throw const FormatException(
        'At least one shard report is required to merge.',
      );
    }
    final ordered = shardReports.toList(growable: false)
      ..sort((left, right) {
        final leftShard = left.shard?.index ?? 0;
        final rightShard = right.shard?.index ?? 0;
        final shardOrder = leftShard.compareTo(rightShard);
        return shardOrder != 0 ? shardOrder : left.runId.compareTo(right.runId);
      });
    final primary = ordered.first;
    final hasShardMetadata = ordered.any((report) => report.shard != null);
    final expectedTotal = primary.shard?.total;
    final seenShardIndices = <int>{};

    final casesByKey = <String, CockpitTestCaseReport>{};
    final caseCanonicalByKey = <String, String>{};
    final failures = <CockpitFailure>[];
    var earliestStart = primary.startedAt;
    var latestFinish = primary.finishedAt;

    for (final report in ordered) {
      if (report.projectId != primary.projectId ||
          report.workspaceId != primary.workspaceId ||
          report.suiteId != primary.suiteId ||
          report.sourceSha256 != primary.sourceSha256) {
        throw const FormatException(
          'Shard reports must share project, workspace, suite, and source SHA-256.',
        );
      }
      if (hasShardMetadata) {
        final shard = report.shard;
        if (shard == null || shard.total != expectedTotal) {
          throw const FormatException(
            'Shard reports have inconsistent shard metadata.',
          );
        }
        if (!seenShardIndices.add(shard.index)) {
          throw FormatException(
            'Duplicate shard report for shard ${shard.index}/${shard.total}.',
          );
        }
      }
      if (report.startedAt.isBefore(earliestStart)) {
        earliestStart = report.startedAt;
      }
      if (report.finishedAt.isAfter(latestFinish)) {
        latestFinish = report.finishedAt;
      }
      if (report.failure case final failure?) {
        failures.add(failure);
      }
      for (final testCase in report.cases) {
        final key =
            '${testCase.entryId}\u0000${testCase.targetId}\u0000'
            '${_canonical(testCase.matrix)}';
        final encoded = _canonical(testCase.toJson());
        final previous = caseCanonicalByKey[key];
        if (previous != null && previous != encoded) {
          throw FormatException(
            'Conflicting duplicate case row across shards for ${testCase.entryId}.',
          );
        }
        casesByKey[key] = testCase;
        caseCanonicalByKey[key] = encoded;
      }
    }

    if (hasShardMetadata && seenShardIndices.length != expectedTotal) {
      final missing = <int>[
        for (var index = 1; index <= expectedTotal!; index += 1)
          if (!seenShardIndices.contains(index)) index,
      ];
      throw FormatException(
        'Missing shard report(s): ${missing.map((index) => '$index/$expectedTotal').join(', ')}.',
      );
    }

    final sortedKeys = casesByKey.keys.toList()..sort();
    final mergedCases = <CockpitTestCaseReport>[
      for (final key in sortedKeys) casesByKey[key]!,
    ];
    final mergedFailure = _mergeFailures(failures);
    final rawOutcome = _aggregateOutcome(
      mergedCases.map((item) => item.outcome),
    );
    final outcome =
        mergedFailure != null &&
            (rawOutcome == CockpitRunOutcome.passed ||
                rawOutcome == CockpitRunOutcome.skipped)
        ? _failureOutcome(mergedFailure)
        : rawOutcome;
    final stability =
        mergedCases.any((item) => item.stability == CockpitRunStability.flaky)
        ? CockpitRunStability.flaky
        : CockpitRunStability.stable;
    final safeFinish = latestFinish.isBefore(earliestStart)
        ? earliestStart
        : latestFinish;
    final mergedRunId = runId ?? primary.runId;
    final allowedRuns = <(String, String)>{
      for (final report in ordered) (report.workspaceId, report.runId),
    };
    final mergedArtifacts = <String, CockpitArtifactReference>{};
    for (final report in ordered) {
      for (final artifact in report.artifacts) {
        if (!allowedRuns.contains((report.workspaceId, artifact.runId))) {
          continue;
        }
        var targetId = artifact.artifactId;
        final existing = mergedArtifacts[targetId];
        if (existing != null) {
          if (existing.sha256 == artifact.sha256) {
            continue;
          }
          targetId = '${report.runId}_$targetId';
          if (targetId.length > 128) {
            targetId = targetId.substring(targetId.length - 128);
          }
        }
        mergedArtifacts[targetId] = CockpitArtifactReference(
          artifactId: targetId,
          runId: mergedRunId,
          sha256: artifact.sha256,
        );
      }
    }

    return CockpitTestSuiteReport(
      projectId: primary.projectId,
      workspaceId: primary.workspaceId,
      runId: mergedRunId,
      suiteId: primary.suiteId,
      definition: primary.definition,
      sourceSha256: primary.sourceSha256,
      outcome: outcome,
      stability: stability,
      startedAt: earliestStart,
      finishedAt: safeFinish,
      durationMs: safeFinish.difference(earliestStart).inMilliseconds,
      execution: primary.execution,
      reportPolicy: primary.reportPolicy,
      failure: mergedFailure,
      environment: <String, Object?>{
        ...primary.environment,
        if (hasShardMetadata) 'mergedShardCount': expectedTotal,
      },
      matrixAxes: primary.matrixAxes,
      cases: mergedCases,
      artifacts: mergedArtifacts.values,
    );
  }

  Future<CockpitTestSuiteReport> mergeDirectories(
    List<Directory> shardDirs,
    Directory outputDir, {
    String? runId,
    bool writeGitHubStepSummary = false,
  }) async {
    if (shardDirs.isEmpty) {
      throw const FormatException(
        'At least one shard directory is required to merge.',
      );
    }
    final reports = <CockpitTestSuiteReport>[];
    final executions = <CockpitTestReportExecution>[];
    final executionSources =
        <({Directory sourceDir, CockpitTestReportExecution execution})>[];
    for (final dir in shardDirs) {
      final reportFile = File(p.join(dir.path, 'report.json'));
      if (!await reportFile.exists()) {
        throw FileSystemException(
          'Shard directory is missing report.json.',
          reportFile.path,
        );
      }
      final decoded = jsonDecode(await reportFile.readAsString());
      if (decoded is Map<Object?, Object?> && decoded.containsKey('report')) {
        final bundle = CockpitTestReportBundle.fromJson(decoded);
        reports.add(bundle.report);
        executions.addAll(bundle.executions);
        for (final execution in bundle.executions) {
          executionSources.add((sourceDir: dir, execution: execution));
        }
      } else {
        reports.add(CockpitTestSuiteReport.fromJson(decoded));
      }
    }
    final merged = merge(reports, runId: runId);
    final matchingExecutions = mergeExecutions(
      reports,
      executions,
      mergedRunId: merged.runId,
    );
    final mergedBundle = CockpitTestReportBundle(
      generatedAt: merged.finishedAt.toUtc(),
      report: merged,
      executions: matchingExecutions,
    );
    await outputDir.create(recursive: true);
    await copyArtifactsForMergedExecutions(
      shardReports: reports,
      executions: executionSources,
      outputDir: outputDir,
    );
    await _writeFile(
      p.join(outputDir.path, 'report.json'),
      '${const JsonEncoder.withIndent('  ').convert(mergedBundle.toJson())}\n',
    );
    await _writeFile(
      p.join(outputDir.path, 'junit.xml'),
      _renderer.junit(merged),
    );
    await _writeFile(
      p.join(outputDir.path, 'index.html'),
      _renderer.html(mergedBundle),
    );
    await _writeFile(
      p.join(outputDir.path, 'summary.md'),
      _renderer.summary(mergedBundle),
    );
    if (writeGitHubStepSummary) {
      await _writeFile(
        p.join(outputDir.path, 'github-step-summary.md'),
        _renderer.renderGitHubStepSummary(merged),
      );
    }
    return merged;
  }

  /// Copies physical artifact files referenced by merged [executions] from each
  /// execution's originating shard directory into [outputDir].
  ///
  /// Matches [mergeExecutions] selection semantics before `runId` re-homing,
  /// rejects unsafe paths and symlinks on both source and destination, and
  /// skips missing source files so metadata-only reports remain mergeable.
  Future<void> copyArtifactsForMergedExecutions({
    required List<CockpitTestSuiteReport> shardReports,
    required List<({Directory sourceDir, CockpitTestReportExecution execution})>
    executions,
    required Directory outputDir,
  }) async {
    await outputDir.create(recursive: true);
    final canonicalOutputRoot = p.normalize(
      outputDir.resolveSymbolicLinksSync(),
    );
    final allowedRuns = <(String, String)>{
      for (final report in shardReports) (report.workspaceId, report.runId),
    };
    final seenAttempts = <String>{};
    for (final entry in executions) {
      final context = entry.execution.result.context;
      if (!allowedRuns.contains((context.workspaceId, context.runId))) {
        continue;
      }
      if (!seenAttempts.add(context.attemptId)) {
        continue;
      }
      if (entry.execution.artifacts.isEmpty) {
        continue;
      }
      if (FileSystemEntity.typeSync(entry.sourceDir.path, followLinks: true) !=
          FileSystemEntityType.directory) {
        throw FileSystemException(
          'Shard directory does not exist.',
          entry.sourceDir.path,
        );
      }
      final canonicalSourceRoot = p.normalize(
        entry.sourceDir.resolveSymbolicLinksSync(),
      );
      for (final artifact in entry.execution.artifacts) {
        final segments = _validateArtifactRelativePath(artifact.relativePath);
        final sourcePath = _resolveConfinedSourceFile(
          canonicalSourceRoot,
          segments,
          artifact.relativePath,
        );
        if (sourcePath == null) {
          continue;
        }
        final targetPath = await _prepareConfinedTargetFile(
          canonicalOutputRoot,
          segments,
          artifact.relativePath,
        );
        final canonicalSource = p.normalize(
          File(sourcePath).resolveSymbolicLinksSync(),
        );
        if (p.equals(canonicalSource, targetPath)) {
          continue;
        }
        await _copyFileAtomically(canonicalSource, targetPath);
      }
    }
  }

  /// Selects executions belonging to any input `(workspaceId, runId)` pair
  /// and re-homes `result.context.runId` onto [mergedRunId] so the merged
  /// [CockpitTestReportBundle] preserves shards 2..N while satisfying bundle
  /// authority invariants.
  List<CockpitTestReportExecution> mergeExecutions(
    List<CockpitTestSuiteReport> shardReports,
    List<CockpitTestReportExecution> executions, {
    required String mergedRunId,
  }) {
    final allowedRuns = <(String, String)>{
      for (final report in shardReports) (report.workspaceId, report.runId),
    };
    final seenAttempts = <String>{};
    final result = <CockpitTestReportExecution>[];
    for (final execution in executions) {
      final context = execution.result.context;
      if (!allowedRuns.contains((context.workspaceId, context.runId))) {
        continue;
      }
      if (!seenAttempts.add(context.attemptId)) {
        continue;
      }
      if (context.runId == mergedRunId) {
        result.add(execution);
        continue;
      }
      final json = Map<String, Object?>.from(execution.toJson());
      final resultMap = Map<String, Object?>.from(
        json['result']! as Map<Object?, Object?>,
      );
      final contextMap = Map<String, Object?>.from(
        resultMap['context']! as Map<Object?, Object?>,
      )..['runId'] = mergedRunId;
      resultMap['context'] = contextMap;
      json['result'] = resultMap;
      result.add(
        CockpitTestReportExecution.fromJson(json, path: r'$.executions[]'),
      );
    }
    return result;
  }
}

CockpitFailure? _mergeFailures(List<CockpitFailure> failures) {
  if (failures.isEmpty) return null;
  final first = failures.first;
  return CockpitFailure(
    primary: first.primary,
    warnings: <CockpitApiWarning>[
      ...first.warnings,
      for (final failure in failures.skip(1)) ...<CockpitApiWarning>[
        CockpitApiWarning(
          stage: CockpitWarningStage.evidence,
          error: failure.primary,
        ),
        ...failure.warnings,
      ],
    ],
  );
}

CockpitRunOutcome _aggregateOutcome(Iterable<CockpitRunOutcome> outcomes) {
  final values = outcomes.toSet();
  for (final candidate in const <CockpitRunOutcome>[
    CockpitRunOutcome.internalError,
    CockpitRunOutcome.interrupted,
    CockpitRunOutcome.cancelled,
    CockpitRunOutcome.failed,
    CockpitRunOutcome.blocked,
  ]) {
    if (values.contains(candidate)) return candidate;
  }
  return CockpitRunOutcome.passed;
}

CockpitRunOutcome _failureOutcome(CockpitFailure failure) =>
    switch (failure.primary.category) {
      CockpitErrorCategory.cancelled => CockpitRunOutcome.cancelled,
      CockpitErrorCategory.interrupted => CockpitRunOutcome.interrupted,
      CockpitErrorCategory.internal => CockpitRunOutcome.internalError,
      CockpitErrorCategory.environment ||
      CockpitErrorCategory.unsupported => CockpitRunOutcome.blocked,
      _ => CockpitRunOutcome.failed,
    };

final RegExp _windowsDrivePrefix = RegExp(r'^[A-Za-z]:');
final RegExp _controlCharPattern = RegExp(r'[\x00-\x1f\x7f]');

List<String> _validateArtifactRelativePath(String relativePath) {
  if (relativePath.trim().isEmpty || relativePath.length > 4096) {
    throw const FormatException(
      'Expected a bounded non-empty artifact relative path.',
    );
  }
  if (_controlCharPattern.hasMatch(relativePath)) {
    throw FormatException(
      'Artifact path contains control characters: "$relativePath".',
    );
  }
  final segments = relativePath.split('/');
  if (relativePath.startsWith('/') ||
      _windowsDrivePrefix.hasMatch(relativePath) ||
      relativePath.contains(r'\') ||
      segments.any(
        (segment) => segment.isEmpty || segment == '.' || segment == '..',
      )) {
    throw FormatException(
      'Artifact path must be a confined POSIX relative path: "$relativePath".',
    );
  }
  return segments;
}

String? _resolveConfinedSourceFile(
  String canonicalSourceRoot,
  List<String> segments,
  String relativePath,
) {
  var current = canonicalSourceRoot;
  for (var i = 0; i < segments.length - 1; i += 1) {
    current = p.join(current, segments[i]);
    final type = FileSystemEntity.typeSync(current, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      return null;
    }
    if (type != FileSystemEntityType.directory) {
      throw FormatException(
        'Artifact source path "$relativePath" traverses a non-directory or symlink.',
      );
    }
  }
  final candidate = p.join(current, segments.last);
  final type = FileSystemEntity.typeSync(candidate, followLinks: false);
  if (type == FileSystemEntityType.notFound) {
    return null;
  }
  if (type != FileSystemEntityType.file) {
    throw FormatException(
      'Artifact source path "$relativePath" must be a regular file, got $type.',
    );
  }
  final canonicalFile = p.normalize(File(candidate).resolveSymbolicLinksSync());
  if (!p.isWithin(canonicalSourceRoot, canonicalFile)) {
    throw FormatException(
      'Artifact source path "$relativePath" escapes shard directory.',
    );
  }
  return canonicalFile;
}

Future<String> _prepareConfinedTargetFile(
  String canonicalOutputRoot,
  List<String> segments,
  String relativePath,
) async {
  var current = canonicalOutputRoot;
  for (var i = 0; i < segments.length - 1; i += 1) {
    current = p.join(current, segments[i]);
    final type = FileSystemEntity.typeSync(current, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      await Directory(current).create();
      continue;
    }
    if (type != FileSystemEntityType.directory) {
      throw FormatException(
        'Artifact destination path "$relativePath" traverses a non-directory or symlink.',
      );
    }
  }
  final target = p.normalize(p.join(current, segments.last));
  if (!p.isWithin(canonicalOutputRoot, target)) {
    throw FormatException(
      'Artifact destination path "$relativePath" escapes output directory.',
    );
  }
  final type = FileSystemEntity.typeSync(target, followLinks: false);
  if (type != FileSystemEntityType.notFound &&
      type != FileSystemEntityType.file) {
    throw FormatException(
      'Artifact destination path "$relativePath" must be a regular file, got $type.',
    );
  }
  if (type == FileSystemEntityType.file) {
    final canonicalTarget = p.normalize(
      File(target).resolveSymbolicLinksSync(),
    );
    if (!p.isWithin(canonicalOutputRoot, canonicalTarget)) {
      throw FormatException(
        'Artifact destination path "$relativePath" escapes output directory.',
      );
    }
    return canonicalTarget;
  }
  return target;
}

Future<void> _copyFileAtomically(String sourcePath, String targetPath) async {
  final temporary = File(
    '$targetPath.$pid.${DateTime.now().microsecondsSinceEpoch}.tmp',
  );
  try {
    await File(sourcePath).copy(temporary.path);
    await temporary.rename(targetPath);
  } on Object {
    if (await temporary.exists()) {
      await temporary.delete();
    }
    rethrow;
  }
}

Future<void> _writeFile(String path, String content) async {
  final target = File(path);
  final temporary = File(
    '$path.$pid.${DateTime.now().microsecondsSinceEpoch}.tmp',
  );
  try {
    await temporary.writeAsString(content, flush: true);
    await temporary.rename(target.path);
  } on Object {
    if (await temporary.exists()) await temporary.delete();
    rethrow;
  }
}

String _canonical(Object? value) => jsonEncode(_sorted(value));

Object? _sorted(Object? value) => switch (value) {
  Map<Object?, Object?> map => <String, Object?>{
    for (final key in map.keys.cast<String>().toList()..sort())
      key: _sorted(map[key]),
  },
  List<Object?> list => list.map(_sorted).toList(growable: false),
  _ => value,
};
