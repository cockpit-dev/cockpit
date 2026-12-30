import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;

import '../../foundation/cockpit_structured_input.dart';
import '../../performance/cockpit_performance_gate.dart';
import '../cockpit_cli_runtime.dart';
import 'report_command.dart';

const int cockpitPerfViolationExitCode = 1;

/// Performance regression gate and archive merge commands.
final class CockpitPerfCommand extends Command<int> {
  CockpitPerfCommand(this.runtime) {
    addSubcommand(_compareCommand(runtime));
    addSubcommand(_mergeCommand(runtime));
  }

  final CockpitCliRuntime runtime;

  @override
  String get name => 'perf';

  @override
  String get description =>
      'Compare performance reports against regression budgets and merge '
      'multi-platform performance archives.';
}

CockpitLeafCommand _compareCommand(
  CockpitCliRuntime runtime,
) => CockpitLeafCommand(
  runtime: runtime,
  name: 'compare',
  description:
      'Compare a current performance report against a baseline and '
      'optional budget file.',
  example:
      'cockpit perf compare --baseline base.json --current cur.json '
      '--budget budget.yaml --out reports/perf',
  configure: (parser) => parser
    ..addOption('baseline', help: 'Baseline performance report JSON/YAML/LON.')
    ..addOption('current', help: 'Current performance report JSON/YAML/LON.')
    ..addOption(
      'budget',
      help: 'Optional budget document (YAML, JSON, or LON).',
    )
    ..addOption(
      'out',
      help:
          'Output directory for perf-diff.json, perf-diff.lon, and '
          'perf-trend.html.',
    ),
  action: (arguments) async {
    final baselineArg = arguments.option('baseline')?.trim();
    final currentArg = arguments.option('current')?.trim();
    if (baselineArg == null ||
        baselineArg.isEmpty ||
        currentArg == null ||
        currentArg.isEmpty) {
      runtime.error(
        code: 'invalidInput',
        message: 'Both --baseline and --current are required.',
      );
      return cockpitDataExitCode;
    }
    final budgetArg = arguments.option('budget')?.trim();

    final (baseline, baseError) = await _readObjectFile(
      runtime,
      baselineArg,
      label: 'baseline',
    );
    if (baseline == null) return baseError;
    final (current, curError) = await _readObjectFile(
      runtime,
      currentArg,
      label: 'current',
    );
    if (current == null) return curError;

    CockpitPerformanceBudget? budget;
    if (budgetArg != null && budgetArg.isNotEmpty) {
      final budgetPath = _resolvePath(runtime, budgetArg);
      final budgetFile = File(budgetPath);
      if (!budgetFile.existsSync()) {
        runtime.error(
          code: 'missingInput',
          message: 'Budget file not found: $budgetPath',
        );
        return cockpitNoInputExitCode;
      }
      try {
        budget = CockpitPerformanceBudget.parse(
          await budgetFile.readAsString(),
        );
      } on FormatException catch (error) {
        runtime.error(code: 'invalidBudget', message: error.message);
        return cockpitDataExitCode;
      } on FileSystemException catch (error) {
        runtime.error(code: 'missingInput', message: error.message);
        return cockpitNoInputExitCode;
      }
    }

    final CockpitPerformanceComparisonResult result;
    try {
      result = compareCockpitPerformanceReports(
        baseline: baseline,
        current: current,
        budget: budget,
      );
    } on FormatException catch (error) {
      runtime.error(code: 'invalidReport', message: error.message);
      return cockpitDataExitCode;
    }

    final payload = result.toJson();
    final outArg = arguments.option('out')?.trim();
    if (outArg != null && outArg.isNotEmpty) {
      final outDir = _resolvePath(runtime, outArg);
      final diffJsonPath = p.join(outDir, 'perf-diff.json');
      final diffLonPath = p.join(outDir, 'perf-diff.lon');
      final trendHtmlPath = p.join(outDir, 'perf-trend.html');
      await cockpitWriteTextAtomically(
        diffJsonPath,
        '${const JsonEncoder.withIndent('  ').convert(payload)}\n',
      );
      await cockpitWriteTextAtomically(diffLonPath, result.toLonSummary());
      await cockpitWriteTextAtomically(
        trendHtmlPath,
        result.renderHtmlTrendTable(),
      );
      payload['artifacts'] = <String, Object?>{
        'json': diffJsonPath,
        'lon': diffLonPath,
        'html': trendHtmlPath,
      };
    }

    await runtime.success(payload);
    return result.passed
        ? cockpitSuccessExitCode
        : cockpitPerfViolationExitCode;
  },
);

CockpitLeafCommand _mergeCommand(CockpitCliRuntime runtime) =>
    CockpitLeafCommand(
      runtime: runtime,
      name: 'merge',
      description:
          'Merge multiple platform or shard performance reports into one '
          'profile-preserving archive.',
      example: 'cockpit perf merge --inputs a.json,b.json --out merged.json',
      configure: (parser) => parser
        ..addMultiOption(
          'inputs',
          help: 'Comma-separated list of performance report files.',
        )
        ..addMultiOption('input', help: 'Performance report file (repeatable).')
        ..addOption('out', help: 'Write the merged JSON archive to this file.'),
      action: (arguments) async {
        final paths = <String>[
          for (final entry in arguments.multiOption('inputs'))
            for (final part in entry.split(','))
              if (part.trim().isNotEmpty) part.trim(),
          for (final entry in arguments.multiOption('input'))
            if (entry.trim().isNotEmpty) entry.trim(),
        ];
        if (paths.isEmpty) {
          runtime.error(
            code: 'invalidInput',
            message: 'Pass at least one input via --inputs or --input.',
          );
          return cockpitDataExitCode;
        }
        final reports = <Map<String, Object?>>[];
        for (final rawPath in paths) {
          final (report, errorExit) = await _readObjectFile(
            runtime,
            rawPath,
            label: 'input',
          );
          if (report == null) return errorExit;
          reports.add(report);
        }

        final Map<String, Object?> merged;
        try {
          merged = mergeCockpitPerformanceReports(reports);
        } on FormatException catch (error) {
          runtime.error(code: 'invalidReport', message: error.message);
          return cockpitDataExitCode;
        }

        final outArg = arguments.option('out')?.trim();
        if (outArg != null && outArg.isNotEmpty) {
          final outPath = _resolvePath(runtime, outArg);
          await cockpitWriteTextAtomically(
            outPath,
            '${const JsonEncoder.withIndent('  ').convert(merged)}\n',
          );
          await runtime.success(<String, Object?>{
            'path': outPath,
            'profileCount': merged['profileCount'],
            'platforms': merged['platforms'],
          });
          return cockpitSuccessExitCode;
        }
        await runtime.success(merged);
        return cockpitSuccessExitCode;
      },
    );

Future<(Map<String, Object?>?, int)> _readObjectFile(
  CockpitCliRuntime runtime,
  String rawPath, {
  required String label,
}) async {
  final resolved = _resolvePath(runtime, rawPath);
  final file = File(resolved);
  if (!file.existsSync()) {
    runtime.error(
      code: 'missingInput',
      message: 'Performance $label file not found: $resolved',
    );
    return (null, cockpitNoInputExitCode);
  }
  try {
    final decoded = decodeCockpitStructuredInput(await file.readAsString());
    if (decoded is! Map<Object?, Object?>) {
      runtime.error(
        code: 'invalidReport',
        message: 'Performance $label file must decode to an object: $resolved',
      );
      return (null, cockpitDataExitCode);
    }
    return (Map<String, Object?>.from(decoded), cockpitSuccessExitCode);
  } on FormatException catch (error) {
    runtime.error(code: 'invalidReport', message: error.message);
    return (null, cockpitDataExitCode);
  } on FileSystemException catch (error) {
    runtime.error(code: 'missingInput', message: error.message);
    return (null, cockpitNoInputExitCode);
  }
}

String _resolvePath(CockpitCliRuntime runtime, String rawPath) => p.normalize(
  p.isAbsolute(rawPath) ? rawPath : p.join(runtime.workingDirectory, rawPath),
);
