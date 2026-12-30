import 'dart:convert';
import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;

import '../../config/cockpit_project_config.dart';
import '../../foundation/cockpit_home.dart';
import '../../foundation/cockpit_host_coordinator.dart';
import '../../infrastructure/cockpit_file_system.dart';
import '../../suite/cockpit_handoff_builder.dart';
import '../../suite/cockpit_suite_compiler.dart';
import '../../suite/cockpit_suite_execution_plan.dart';
import '../../test/cockpit_test_document_compiler.dart';
import '../../worker/cockpit_worker_logger.dart';
import '../cockpit_cli_runtime.dart';
import 'init_command.dart';
import 'report_command.dart';

const int cockpitVerifyPassedExitCode = 0;
const int cockpitVerifyFailedExitCode = 1;
const int cockpitVerifyBlockedExitCode = 2;
const int cockpitVerifyInfrastructureExitCode = 3;

const int _maximumDocumentBytes = 16 * 1024 * 1024;

final class CockpitShardSpec {
  const CockpitShardSpec({required this.index, required this.total});

  factory CockpitShardSpec.parse(String raw) {
    final parts = raw.trim().split('/');
    if (parts.length != 2) {
      throw FormatException(
        'Invalid --shard value "$raw". Expected "k/N" with 1 <= k <= N.',
      );
    }
    final index = int.tryParse(parts[0]);
    final total = int.tryParse(parts[1]);
    if (index == null ||
        total == null ||
        total < 1 ||
        index < 1 ||
        index > total) {
      throw FormatException(
        'Invalid --shard value "$raw". Expected "k/N" with 1 <= k <= N.',
      );
    }
    return CockpitShardSpec(index: index, total: total);
  }

  final int index;
  final int total;

  @override
  String toString() => '$index/$total';
}

final class CockpitVerifyRequest {
  CockpitVerifyRequest({
    required this.layout,
    required this.config,
    required this.profileName,
    required this.profile,
    required Iterable<String> suitePaths,
    required Iterable<String> casePaths,
    required this.platform,
    required this.device,
    required this.world,
    required Iterable<String> tags,
    required Iterable<String> excludeTags,
    required this.shard,
    required this.waitDevice,
    required this.isolated,
    required this.outputDirectory,
    required this.githubSummary,
    required this.redactor,
    required this.timeout,
    required Iterable<String> registeredSecretEnvNames,
    Map<String, String>? environment,
  }) : suitePaths = List<String>.unmodifiable(suitePaths),
       casePaths = List<String>.unmodifiable(casePaths),
       tags = List<String>.unmodifiable(tags),
       excludeTags = List<String>.unmodifiable(excludeTags),
       registeredSecretEnvNames = List<String>.unmodifiable(
         registeredSecretEnvNames,
       ),
       environment = Map<String, String>.unmodifiable(
         environment ?? Platform.environment,
       );

  final CockpitProjectLayout layout;
  final CockpitProjectConfig? config;
  final String? profileName;
  final CockpitVerifyProfile? profile;
  final List<String> suitePaths;
  final List<String> casePaths;
  final String? platform;
  final String? device;
  final String? world;
  final List<String> tags;
  final List<String> excludeTags;
  final CockpitShardSpec? shard;
  final bool waitDevice;
  final bool isolated;
  final String? outputDirectory;
  final bool githubSummary;
  final CockpitWorkerLogRedactor redactor;
  final Duration timeout;
  final List<String> registeredSecretEnvNames;
  final Map<String, String> environment;
}

final class CockpitVerifyResult {
  CockpitVerifyResult({
    required this.exitCode,
    required this.outcome,
    required this.summary,
    required this.layout,
    this.executionMode = 'statelessPreflight',
    this.profileName,
    this.shard,
    Iterable<String> selectedSuites = const <String>[],
    Iterable<String> selectedCases = const <String>[],
    Map<String, int> counts = const <String, int>{},
    this.outputDirectory,
    Map<String, String> reportPaths = const <String, String>{},
    Iterable<Map<String, Object?>> diagnostics = const <Map<String, Object?>>[],
    this.githubSummaryPath,
    this.registeredSecretEnvCount = 0,
    this.report,
  }) : selectedSuites = List<String>.unmodifiable(selectedSuites),
       selectedCases = List<String>.unmodifiable(selectedCases),
       counts = Map<String, int>.unmodifiable(counts),
       reportPaths = Map<String, String>.unmodifiable(reportPaths),
       diagnostics = List<Map<String, Object?>>.unmodifiable(diagnostics);

  final int exitCode;
  final String outcome;
  final String summary;
  final String executionMode;
  final CockpitProjectLayout layout;
  final String? profileName;
  final CockpitShardSpec? shard;
  final List<String> selectedSuites;
  final List<String> selectedCases;
  final Map<String, int> counts;
  final String? outputDirectory;
  final Map<String, String> reportPaths;
  final List<Map<String, Object?>> diagnostics;
  final String? githubSummaryPath;
  final int registeredSecretEnvCount;
  final CockpitTestSuiteReport? report;

  CockpitVerifyResult copyWithReportPaths(Map<String, String> paths) =>
      CockpitVerifyResult(
        exitCode: exitCode,
        outcome: outcome,
        summary: summary,
        layout: layout,
        executionMode: executionMode,
        profileName: profileName,
        shard: shard,
        selectedSuites: selectedSuites,
        selectedCases: selectedCases,
        counts: counts,
        outputDirectory: outputDirectory,
        reportPaths: paths,
        diagnostics: diagnostics,
        githubSummaryPath: githubSummaryPath,
        registeredSecretEnvCount: registeredSecretEnvCount,
        report: report,
      );

  Map<String, Object?> toJson() => <String, Object?>{
    'exitCode': exitCode,
    'outcome': outcome,
    'executionMode': executionMode,
    'summary': summary,
    'layout': layout.toJson(),
    'profile': ?profileName,
    if (shard != null) 'shard': shard.toString(),
    'selectedSuites': selectedSuites,
    'selectedCases': selectedCases,
    'counts': counts,
    'outputDirectory': ?outputDirectory,
    if (reportPaths.isNotEmpty) 'reportPaths': reportPaths,
    if (diagnostics.isNotEmpty) 'diagnostics': diagnostics,
    'githubSummaryPath': ?githubSummaryPath,
    'registeredSecretEnvCount': registeredSecretEnvCount,
  };
}

typedef CockpitVerifyExecutor =
    Future<CockpitVerifyResult> Function(CockpitVerifyRequest request);

CockpitLeafCommand cockpitVerifyCommand(
  CockpitCliRuntime runtime, {
  CockpitVerifyExecutor? executor,
  CockpitHostCoordinator? coordinator,
  CockpitFileSystem fileSystem = const LocalCockpitFileSystem(),
  Map<String, String>? environment,
}) => CockpitLeafCommand(
  runtime: runtime,
  name: 'verify',
  description: 'Run stateless Cockpit verification without requiring cockpitd.',
  defaultTimeout: const Duration(minutes: 30),
  maximumTimeout: const Duration(hours: 6),
  actionManagesTimeout: true,
  example: 'cockpit verify --profile smoke --shard 1/3 --output-dir reports',
  configure: (parser) => parser
    ..addOption('config', help: 'Path to cockpit.yaml (cockpit.config/v1).')
    ..addOption('profile', help: 'Named profile from cockpit.yaml.')
    ..addMultiOption('case', help: 'Case document path (repeatable).')
    ..addMultiOption('suite', help: 'Suite document path (repeatable).')
    ..addOption('platform', help: 'Target platform override.')
    ..addOption('device', help: 'Target device identifier override.')
    ..addMultiOption('tag', help: 'Include only matching tags (repeatable).')
    ..addMultiOption('exclude-tag', help: 'Exclude matching tags (repeatable).')
    ..addOption('shard', help: 'CI shard slice formatted as k/N (1 <= k <= N).')
    ..addFlag(
      'wait-device',
      negatable: false,
      help: 'Wait for a busy device instead of failing immediately.',
    )
    ..addFlag(
      'isolated',
      negatable: false,
      help: 'Skip global host-coordinator waiting for isolated CI containers.',
    )
    ..addOption(
      'output-dir',
      help: 'Directory to write report.json, junit.xml, and summary.md.',
    )
    ..addFlag(
      'github-summary',
      negatable: false,
      help: 'Append the Markdown summary to GITHUB_STEP_SUMMARY.',
    )
    ..addFlag(
      'init',
      negatable: false,
      help: 'Scaffold cockpit.yaml, cockpit/main.dart, and starter smoke test.',
    ),
  action: (arguments) async {
    final env = environment ?? Platform.environment;
    final redactor = CockpitWorkerLogRedactor();
    final registeredSecretNames = cockpitRegisterSensitiveCiEnvironment(
      redactor,
      env,
    );
    try {
      if (arguments.flag('init')) {
        final scaffold = cockpitScaffoldProject(
          projectDirectory: runtime.workingDirectory,
          fileSystem: fileSystem,
        );
        await runtime.success(redactor.redact(scaffold.toJson()));
        return cockpitVerifyPassedExitCode;
      }

      final resolver = CockpitProjectLayoutResolver(fileSystem: fileSystem);
      final resolved = resolver.resolve(
        startDirectory: runtime.workingDirectory,
        configPath: arguments.option('config'),
      );
      final profileName = arguments.option('profile');
      final profile = profileName == null
          ? null
          : (resolved.config == null
                ? throw FormatException(
                    'Cannot use --profile "$profileName" because no '
                    'cockpit.yaml was found.',
                  )
                : resolved.config!.requireProfile(profileName));

      final shardRaw = arguments.option('shard');
      final shard = shardRaw == null ? null : CockpitShardSpec.parse(shardRaw);

      final suiteInputs = arguments.multiOption('suite');
      final caseInputs = arguments.multiOption('case');
      final suitePaths = suiteInputs.isNotEmpty
          ? _resolvePaths(
              suiteInputs,
              baseDirectory: runtime.workingDirectory,
              fileSystem: fileSystem,
            )
          : caseInputs.isNotEmpty
          ? const <String>[]
          : profile != null &&
                (profile.suites.isNotEmpty || profile.cases.isNotEmpty)
          ? _resolvePaths(
              profile.suites,
              baseDirectory: resolved.layout.projectRoot,
              fileSystem: fileSystem,
            )
          : resolved.layout.discoverSuites();
      final casePaths = caseInputs.isNotEmpty
          ? _resolvePaths(
              caseInputs,
              baseDirectory: runtime.workingDirectory,
              fileSystem: fileSystem,
            )
          : suiteInputs.isNotEmpty
          ? const <String>[]
          : profile != null && profile.cases.isNotEmpty
          ? _resolvePaths(
              profile.cases,
              baseDirectory: resolved.layout.projectRoot,
              fileSystem: fileSystem,
            )
          : suitePaths.isEmpty
          ? resolved.layout.discoverCases()
          : const <String>[];

      final rawTags = arguments.multiOption('tag');
      final rawExcludeTags = arguments.multiOption('exclude-tag');
      final tags = rawTags.isNotEmpty ? rawTags : (profile?.tags ?? const []);
      final excludeTags = rawExcludeTags.isNotEmpty
          ? rawExcludeTags
          : (profile?.excludeTags ?? const []);

      final outDirArg = arguments.option('output-dir');
      final outputDirectory = outDirArg == null
          ? null
          : fileSystem.pathContext.normalize(
              fileSystem.pathContext.isAbsolute(outDirArg)
                  ? outDirArg
                  : fileSystem.pathContext.join(
                      runtime.workingDirectory,
                      outDirArg,
                    ),
            );

      final effectiveTimeout =
          !runtime.timeoutExplicit && profile?.timeoutMs != null
          ? Duration(milliseconds: profile!.timeoutMs!)
          : runtime.remainingTimeout;

      final request = CockpitVerifyRequest(
        layout: resolved.layout,
        config: resolved.config,
        profileName: profileName,
        profile: profile,
        suitePaths: suitePaths,
        casePaths: casePaths,
        platform: arguments.option('platform') ?? profile?.platform,
        device: arguments.option('device') ?? profile?.device,
        world: profile?.world,
        tags: tags,
        excludeTags: excludeTags,
        shard: shard,
        waitDevice: arguments.flag('wait-device'),
        isolated: arguments.flag('isolated'),
        outputDirectory: outputDirectory,
        githubSummary: arguments.flag('github-summary'),
        redactor: redactor,
        timeout: effectiveTimeout,
        registeredSecretEnvNames: registeredSecretNames,
        environment: env,
      );

      final runExecutor =
          executor ??
          (req) => defaultCockpitVerifyExecutor(req, fileSystem: fileSystem);
      final device = request.device?.trim();
      final deadline = DateTime.now().add(effectiveTimeout);
      Future<CockpitVerifyResult> executeWithTimeout() {
        final remaining = deadline.difference(DateTime.now());
        if (remaining <= Duration.zero) {
          throw CockpitCliTimeoutException('verify', effectiveTimeout);
        }
        return runExecutor(request).timeout(
          remaining,
          onTimeout: () =>
              throw CockpitCliTimeoutException('verify', effectiveTimeout),
        );
      }

      var result =
          device != null &&
              device.isNotEmpty &&
              (coordinator != null || !request.isolated)
          ? await (coordinator ?? _defaultHostCoordinator(env)).withLease(
              resourceKey: 'device:$device',
              workspacePath: resolved.layout.workspaceRoot,
              sessionLabel: profileName ?? 'verify',
              wait: request.waitDevice,
              waitTimeout: effectiveTimeout,
              isolated: request.isolated,
              action: (_) => executeWithTimeout(),
            )
          : await executeWithTimeout();

      if (result.exitCode == cockpitVerifyFailedExitCode &&
          request.outputDirectory != null) {
        final handoffFiles = await _writeFailureHandoff(
          request: request,
          result: result,
        );
        result = result.copyWithReportPaths(<String, String>{
          ...result.reportPaths,
          'handoffLon': handoffFiles.lonFile.path,
          'handoffJson': handoffFiles.jsonFile.path,
        });
      }
      await runtime.success(redactor.redact(result.toJson()));
      return result.exitCode;
    } on CockpitHostResourceBusyException catch (error) {
      runtime.error(
        code: 'deviceBusy',
        message: redactor.redactText(error.toString()),
        retryable: true,
        details: <String, Object?>{
          'resourceKey': redactor.redactText(error.resourceKey),
          'ownerWorkspacePath': redactor.redactText(error.ownerWorkspacePath),
          'ownerPid': error.ownerPid,
          'sessionLabel': redactor.redactText(error.sessionLabel),
          'expiresAtUtc': error.expiresAtUtc.toUtc().toIso8601String(),
          if (error.leaseId != null) 'leaseId': error.leaseId,
          if (error.waited != null) 'waitedMs': error.waited!.inMilliseconds,
        },
      );
      return cockpitVerifyBlockedExitCode;
    } on CockpitHostCoordinatorCancelledException catch (error) {
      runtime.error(
        code: 'cancelled',
        message: redactor.redactText(error.toString()),
        retryable: true,
      );
      return cockpitVerifyInfrastructureExitCode;
    } on FormatException catch (error) {
      runtime.error(
        code: 'configError',
        message: redactor.redactText(error.message),
      );
      return cockpitVerifyBlockedExitCode;
    } on ArgumentError catch (error) {
      runtime.error(
        code: 'invalidArgument',
        message: redactor.redactText(
          error.message?.toString() ?? error.toString(),
        ),
      );
      return cockpitVerifyBlockedExitCode;
    } on FileSystemException catch (error) {
      runtime.error(
        code: 'fileSystemError',
        message: redactor.redactText(error.message),
        details: <String, Object?>{
          if (error.path != null) 'path': redactor.redactText(error.path!),
        },
      );
      return cockpitVerifyBlockedExitCode;
    } on CockpitCliTimeoutException catch (error) {
      runtime.error(
        code: 'timeout',
        message: redactor.redactText(error.toString()),
        retryable: true,
      );
      return cockpitVerifyInfrastructureExitCode;
    } on Object catch (error) {
      runtime.error(
        code: 'internalError',
        message: redactor.redactText(
          'Verification failed unexpectedly: ${error.runtimeType}: $error',
        ),
      );
      return cockpitVerifyInfrastructureExitCode;
    }
  },
);

/// Default stateless in-process executor (no `cockpitd` dependency).
///
/// Validates and filters discovered suites/cases, applies DAG-component-safe
/// sharding via [CockpitSuiteCompiler] for suites (allowing valid 0-case
/// shards), and writes redacted CI report files.
Future<CockpitVerifyResult> defaultCockpitVerifyExecutor(
  CockpitVerifyRequest request, {
  CockpitFileSystem fileSystem = const LocalCockpitFileSystem(),
}) async {
  final redactor = request.redactor;
  if (request.suitePaths.isEmpty && request.casePaths.isEmpty) {
    return CockpitVerifyResult(
      exitCode: cockpitVerifyBlockedExitCode,
      outcome: 'blocked',
      summary:
          'No suites or cases found. Run `cockpit init` or pass '
          '--case / --suite.',
      layout: request.layout,
      profileName: request.profileName,
      shard: request.shard,
      registeredSecretEnvCount: request.registeredSecretEnvNames.length,
    );
  }

  const compiler = CockpitTestDocumentCompiler();
  const suiteCompiler = CockpitSuiteCompiler();
  final suiteResolver = _FileSystemSuiteCaseResolver(
    workspaceRoot: request.layout.workspaceRoot,
    compiler: compiler,
    fileSystem: fileSystem,
  );
  final includeTags = request.tags.toSet();
  final excludedTags = request.excludeTags.toSet();
  final diagnostics = <Map<String, Object?>>[];
  final selectedSuitePaths = <String>[];
  final selectedCaseLabels = <String>[];
  final reportCases = <Map<String, Object?>>[];
  final junitEntries = <({String label, String suiteId})>[];
  final standaloneCases = <({String id, String path, Set<String> tags})>[];

  for (final suitePath in request.suitePaths) {
    final compiled = _compileFile(
      suitePath,
      expectedKind: 'suite',
      compiler: compiler,
      fileSystem: fileSystem,
      redactor: redactor,
      diagnostics: diagnostics,
    );
    if (compiled is! CockpitCompiledTestSuite) continue;
    try {
      final filteredSuite = _applySuiteTagFilters(
        compiled.suite,
        includeTags: includeTags,
        excludeTags: excludedTags,
      );
      if (filteredSuite == null) continue;
      final plan = await suiteCompiler.compile(
        compiledSuite: CockpitCompiledTestSuite(
          suite: filteredSuite,
          sourceSha256: compiled.sourceSha256,
          sourceMap: compiled.sourceMap,
        ),
        resolver: suiteResolver,
        shardIndex: request.shard?.index,
        shardCount: request.shard?.total,
      );
      final caseNodes = plan.caseNodes.toList()
        ..sort(
          (left, right) =>
              _planNodeSortKey(left).compareTo(_planNodeSortKey(right)),
        );
      if (caseNodes.isEmpty) continue;
      selectedSuitePaths.add(suitePath);
      final seenEntryLabels = <String>{};
      for (final node in caseNodes) {
        final label = '${filteredSuite.id}:${node.entryId}';
        if (seenEntryLabels.add(label)) {
          selectedCaseLabels.add(label);
        }
        final targetId =
            node.targetId ?? request.device ?? request.platform ?? 'preflight';
        reportCases.add(<String, Object?>{
          'entryId': node.entryId,
          'targetId': targetId,
          if (node.matrix.isNotEmpty) 'matrix': node.matrix,
          'outcome': 'passed',
          'stability': 'stable',
          'durationMs': 0,
        });
        junitEntries.add((
          label: _junitCaseLabel(node),
          suiteId: filteredSuite.id,
        ));
      }
    } on FormatException catch (error) {
      diagnostics.add(<String, Object?>{
        'path': redactor.redactText(suitePath),
        'code': 'suiteCompilationFailed',
        'message': redactor.redactText(error.message),
      });
    } on FileSystemException catch (error) {
      diagnostics.add(<String, Object?>{
        'path': redactor.redactText(error.path ?? suitePath),
        'code': 'fileNotFound',
        'message': redactor.redactText(error.message),
      });
    }
  }

  for (final casePath in request.casePaths) {
    final compiled = _compileFile(
      casePath,
      expectedKind: 'case',
      compiler: compiler,
      fileSystem: fileSystem,
      redactor: redactor,
      diagnostics: diagnostics,
    );
    if (compiled is CockpitCompiledTestCase) {
      standaloneCases.add((
        id: compiled.testCase.id,
        path: casePath,
        tags: compiled.testCase.tags,
      ));
    }
  }

  if (diagnostics.isNotEmpty) {
    return CockpitVerifyResult(
      exitCode: cockpitVerifyBlockedExitCode,
      outcome: 'blocked',
      summary:
          'Verification blocked by ${diagnostics.length} document error(s).',
      layout: request.layout,
      profileName: request.profileName,
      shard: request.shard,
      diagnostics: diagnostics,
      registeredSecretEnvCount: request.registeredSecretEnvNames.length,
    );
  }

  final filteredCases = standaloneCases.where((entry) {
    if (includeTags.isNotEmpty &&
        entry.tags.intersection(includeTags).isEmpty) {
      return false;
    }
    if (excludedTags.isNotEmpty &&
        entry.tags.intersection(excludedTags).isNotEmpty) {
      return false;
    }
    return true;
  }).toList()..sort((left, right) => left.id.compareTo(right.id));

  final selectedStandalone = request.shard == null
      ? filteredCases
      : <({String id, String path, Set<String> tags})>[
          for (var index = 0; index < filteredCases.length; index += 1)
            if (index % request.shard!.total == request.shard!.index - 1)
              filteredCases[index],
        ];

  final defaultSuiteId =
      request.profileName ??
      request.config?.project?.name ??
      p.basename(request.layout.projectRoot);
  for (final item in selectedStandalone) {
    selectedCaseLabels.add(item.path);
    reportCases.add(<String, Object?>{
      'entryId': item.id,
      'targetId': request.device ?? request.platform ?? 'preflight',
      'outcome': 'passed',
      'stability': 'stable',
      'durationMs': 0,
    });
    junitEntries.add((label: item.id, suiteId: defaultSuiteId));
  }

  final counts = <String, int>{
    'total': reportCases.length,
    'passed': reportCases.length,
    'failed': 0,
    'blocked': 0,
    'skipped': 0,
    'cancelled': 0,
    'interrupted': 0,
    'internalError': 0,
    'flaky': 0,
  };
  final summaryText = _renderVerifySummary(
    request: request,
    selectedCount: reportCases.length,
  );
  final reportPaths = <String, String>{};
  String? githubSummaryPath;

  if (request.outputDirectory != null) {
    final outDir = request.outputDirectory!;
    await Directory(outDir).create(recursive: true);
    final reportPayload = redactor.redact(<String, Object?>{
      'schemaVersion': cockpitVerifyReportSchemaVersion,
      'generatedAt': DateTime.now().toUtc().toIso8601String(),
      'suiteId': defaultSuiteId,
      'mode': request.layout.mode.name,
      if (request.shard != null) 'shard': request.shard.toString(),
      'outcome': 'passed',
      'stability': 'stable',
      'durationMs': 0,
      'counts': counts,
      'cases': reportCases,
    })!;
    final jsonPath = p.join(outDir, 'report.json');
    final junitPath = p.join(outDir, 'junit.xml');
    final mdPath = p.join(outDir, 'summary.md');
    await cockpitWriteTextAtomically(
      jsonPath,
      const JsonEncoder.withIndent('  ').convert(reportPayload),
    );
    await cockpitWriteTextAtomically(
      junitPath,
      _renderVerifyJunit(suiteId: defaultSuiteId, entries: junitEntries),
    );
    await cockpitWriteTextAtomically(mdPath, redactor.redactText(summaryText));
    reportPaths['json'] = jsonPath;
    reportPaths['junit'] = junitPath;
    reportPaths['summary'] = mdPath;
  }

  if (request.githubSummary) {
    githubSummaryPath = await cockpitAppendGithubSummary(
      redactor.redactText(summaryText),
      environment: request.environment,
    );
  }

  final shardNote = request.shard == null ? '' : ' (shard ${request.shard})';
  return CockpitVerifyResult(
    exitCode: cockpitVerifyPassedExitCode,
    outcome: 'passed',
    summary: reportCases.isEmpty
        ? 'Empty selection passed$shardNote.'
        : 'Validated ${reportCases.length} case row(s)$shardNote.',
    layout: request.layout,
    profileName: request.profileName,
    shard: request.shard,
    selectedSuites: selectedSuitePaths,
    selectedCases: selectedCaseLabels,
    counts: counts,
    outputDirectory: request.outputDirectory,
    reportPaths: reportPaths,
    githubSummaryPath: githubSummaryPath,
    registeredSecretEnvCount: request.registeredSecretEnvNames.length,
  );
}

List<String> _resolvePaths(
  List<String> inputs, {
  required String baseDirectory,
  required CockpitFileSystem fileSystem,
}) {
  final context = fileSystem.pathContext;
  return inputs
      .map(
        (input) => context.normalize(
          context.isAbsolute(input)
              ? input
              : context.join(baseDirectory, input),
        ),
      )
      .toList(growable: false);
}

CockpitCompiledTestDocument? _compileFile(
  String path, {
  required String expectedKind,
  required CockpitTestDocumentCompiler compiler,
  required CockpitFileSystem fileSystem,
  required CockpitWorkerLogRedactor redactor,
  required List<Map<String, Object?>> diagnostics,
}) {
  final file = fileSystem.file(path);
  if (!file.existsSync()) {
    diagnostics.add(<String, Object?>{
      'path': redactor.redactText(path),
      'code': 'fileNotFound',
      'message': 'Document file does not exist.',
    });
    return null;
  }
  if (file.lengthSync() > _maximumDocumentBytes) {
    diagnostics.add(<String, Object?>{
      'path': redactor.redactText(path),
      'code': 'documentTooLarge',
      'message': 'Document exceeds 16 MiB limit.',
    });
    return null;
  }
  final format = switch (fileSystem.pathContext.extension(path).toLowerCase()) {
    '.json' => CockpitDocumentFormat.json,
    '.lon' => CockpitDocumentFormat.lon,
    _ => CockpitDocumentFormat.yaml,
  };
  final result = compiler.compile(file.readAsStringSync(), format: format);
  if (!result.isSuccess) {
    for (final diagnostic in result.diagnostics) {
      diagnostics.add(<String, Object?>{
        'path': redactor.redactText(path),
        'code': diagnostic.code,
        'message': redactor.redactText(diagnostic.message),
      });
    }
    return null;
  }
  final compiled = result.compiled!;
  final actualKind = switch (compiled) {
    CockpitCompiledTestCase() => 'case',
    CockpitCompiledTestSuite() => 'suite',
    CockpitCompiledTestProject() => 'project',
  };
  if (actualKind != expectedKind) {
    diagnostics.add(<String, Object?>{
      'path': redactor.redactText(path),
      'code': 'unexpectedDocumentKind',
      'message': 'Expected $expectedKind document, got $actualKind.',
    });
    return null;
  }
  return compiled;
}

CockpitHostCoordinator _defaultHostCoordinator(
  Map<String, String> environment,
) {
  final platform = Platform.isWindows
      ? CockpitHostPlatform.windows
      : Platform.isMacOS
      ? CockpitHostPlatform.macos
      : CockpitHostPlatform.linux;
  final home = CockpitHomeResolver(
    platform: platform,
    environment: environment,
    userHome: environment[Platform.isWindows ? 'USERPROFILE' : 'HOME'] ?? '',
  ).resolve();
  return CockpitHostCoordinator.forHome(CockpitHomePaths(home));
}

Future<({File lonFile, File jsonFile})> _writeFailureHandoff({
  required CockpitVerifyRequest request,
  required CockpitVerifyResult result,
}) async {
  final outDir = Directory(request.outputDirectory!);
  final report =
      result.report ??
      await _loadCanonicalReportIfPresent(result.reportPaths['json']) ??
      _synthesizeFailureReport(request: request, result: result);
  final recentErrors = <String>[
    result.summary,
    for (final diagnostic in result.diagnostics)
      if (diagnostic['message'] != null) '${diagnostic['message']}',
  ];
  final verifiedArtifacts = <String>[
    for (final path in result.reportPaths.values)
      p.relative(path, from: outDir.path),
  ];
  return const CockpitHandoffBuilder().writeToDirectory(
    outDir,
    report: report,
    redactor: request.redactor,
    activeWorld: request.world,
    recentErrors: recentErrors,
    reproduceCommand: _reproduceCommand(request),
    verifiedArtifacts: verifiedArtifacts,
  );
}

Future<CockpitTestSuiteReport?> _loadCanonicalReportIfPresent(
  String? reportPath,
) async {
  if (reportPath == null) return null;
  final file = File(reportPath);
  if (!await file.exists()) return null;
  final decoded = jsonDecode(await file.readAsString());
  if (decoded is! Map<Object?, Object?>) return null;
  return switch (decoded['schemaVersion']) {
    'cockpit.report.bundle/v2' => CockpitTestReportBundle.fromJson(
      decoded,
    ).report,
    'cockpit.report/v2' => CockpitTestSuiteReport.fromJson(decoded),
    _ => null,
  };
}

CockpitTestSuiteReport _synthesizeFailureReport({
  required CockpitVerifyRequest request,
  required CockpitVerifyResult result,
}) {
  final now = DateTime.now().toUtc();
  final suiteId = _sanitizeProtocolId(
    request.profileName ??
        request.config?.project?.name ??
        p.basename(request.layout.projectRoot),
    fallback: 'verify',
  );
  final projectId = _sanitizeProtocolId(
    request.config?.project?.name ?? p.basename(request.layout.projectRoot),
    fallback: 'project',
  );
  final placeholderCase = CockpitTestCase(
    id: 'verifyRun',
    target: CockpitTestTargetRequirements(
      platform: request.platform ?? 'flutter',
      targetKind: 'flutterApp',
      plane: CockpitTestPlane.semantic,
    ),
    steps: <CockpitTestStepTemplate>[
      CockpitTestStepTemplate(
        stepId: 'verify',
        operation: CockpitTestActionOperationTemplate(
          CockpitTestActionTemplate(kind: CockpitTestActionKind.waitForUiIdle),
        ),
      ),
    ],
  );
  final suite = CockpitTestSuite(
    id: suiteId,
    cases: <CockpitTestSuiteEntry>[
      CockpitTestSuiteEntry(
        id: 'verifyRun',
        source: CockpitTestSuiteInlineCaseSource(testCase: placeholderCase),
      ),
    ],
  );
  return CockpitTestSuiteReport(
    projectId: projectId,
    workspaceId: 'local',
    runId: 'verify_${now.microsecondsSinceEpoch}',
    suiteId: suiteId,
    definition: suite,
    sourceSha256: '0' * 64,
    outcome: CockpitRunOutcome.failed,
    stability: CockpitRunStability.stable,
    startedAt: now,
    finishedAt: now,
    durationMs: 0,
    execution: suite.execution,
    reportPolicy: suite.report,
    shard: request.shard == null
        ? null
        : CockpitTestReportShard(
            index: request.shard!.index,
            total: request.shard!.total,
          ),
    failure: CockpitFailure(
      primary: CockpitApiError(
        code: 'verificationFailed',
        category: CockpitErrorCategory.assertion,
        message: request.redactor.redactText(result.summary),
        retryable: false,
        responsibleLayer: CockpitResponsibleLayer.worker,
      ),
    ),
    environment: <String, Object?>{
      if (request.platform != null) 'platform': request.platform,
      if (request.device != null) 'device': request.device,
      if (request.world != null) 'world': request.world,
    },
    cases: const <CockpitTestCaseReport>[],
  );
}

String _sanitizeProtocolId(String raw, {required String fallback}) {
  var cleaned = raw.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  if (cleaned.isEmpty || !RegExp(r'^[A-Za-z]').hasMatch(cleaned)) {
    cleaned = '${fallback}_$cleaned';
  }
  return cleaned.length > 128 ? cleaned.substring(0, 128) : cleaned;
}

String _reproduceCommand(CockpitVerifyRequest request) => <String>[
  'cockpit',
  'verify',
  if (request.profileName != null) ...<String>[
    '--profile',
    request.profileName!,
  ],
  if (request.shard != null) ...<String>['--shard', request.shard.toString()],
  if (request.device != null) ...<String>['--device', request.device!],
  if (request.platform != null) ...<String>['--platform', request.platform!],
].join(' ');

CockpitTestSuite? _applySuiteTagFilters(
  CockpitTestSuite suite, {
  required Set<String> includeTags,
  required Set<String> excludeTags,
}) {
  if (excludeTags.isNotEmpty &&
      suite.tags.intersection(excludeTags).isNotEmpty) {
    return null;
  }
  final mergedExclude = <String>{...suite.excludeTags, ...excludeTags};
  final suiteMatchesInclude =
      includeTags.isEmpty || suite.tags.intersection(includeTags).isNotEmpty;
  final mergedInclude = suiteMatchesInclude
      ? suite.includeTags
      : <String>{...suite.includeTags, ...includeTags};
  if (excludeTags.isEmpty && suiteMatchesInclude) return suite;

  final hasSelectableEntry = suite.cases.any((entry) {
    final included =
        mergedInclude.isEmpty ||
        entry.tags.intersection(mergedInclude).isNotEmpty;
    return included && entry.tags.intersection(mergedExclude).isEmpty;
  });
  if (!hasSelectableEntry &&
      mergedInclude.intersection(mergedExclude).isEmpty) {
    return null;
  }
  return CockpitTestSuite(
    schemaVersion: suite.schemaVersion,
    kind: suite.kind,
    id: suite.id,
    name: suite.name,
    description: suite.description,
    tags: suite.tags,
    cases: suite.cases,
    fixtures: suite.fixtures,
    matrix: suite.matrix,
    execution: suite.execution,
    report: suite.report,
    includeTags: mergedInclude,
    excludeTags: mergedExclude,
    extensions: suite.extensions,
  );
}

final class _FileSystemSuiteCaseResolver implements CockpitSuiteCaseResolver {
  const _FileSystemSuiteCaseResolver({
    required this.workspaceRoot,
    required this.compiler,
    required this.fileSystem,
  });

  final String workspaceRoot;
  final CockpitTestDocumentCompiler compiler;
  final CockpitFileSystem fileSystem;

  @override
  Future<CockpitCompiledTestCase> resolveFile(
    CockpitTestSuiteFileCaseSource source,
  ) async {
    final context = fileSystem.pathContext;
    final resolvedPath = context.normalize(
      context.joinAll(<String>[
        workspaceRoot,
        ...source.relativePath.split(RegExp(r'[\\/]')),
      ]),
    );
    if (!context.isWithin(workspaceRoot, resolvedPath)) {
      throw FormatException(
        'Suite case reference escapes workspace root: ${source.relativePath}.',
      );
    }
    final file = fileSystem.file(resolvedPath);
    if (!file.existsSync()) {
      throw FileSystemException(
        'Referenced suite case file does not exist.',
        resolvedPath,
      );
    }
    final realRoot = fileSystem
        .directory(workspaceRoot)
        .resolveSymbolicLinksSync();
    final realPath = file.resolveSymbolicLinksSync();
    if (!context.isWithin(realRoot, realPath)) {
      throw FormatException(
        'Suite case reference resolves outside workspace root: '
        '${source.relativePath}.',
      );
    }
    if (file.lengthSync() > _maximumDocumentBytes) {
      throw FormatException(
        'Referenced suite case exceeds 16 MiB limit: ${source.relativePath}.',
      );
    }
    final format = switch (context.extension(resolvedPath).toLowerCase()) {
      '.json' => CockpitDocumentFormat.json,
      '.lon' => CockpitDocumentFormat.lon,
      _ => CockpitDocumentFormat.yaml,
    };
    final result = compiler.compile(file.readAsStringSync(), format: format);
    if (!result.isSuccess) {
      throw FormatException(
        result.diagnostics.map((item) => item.message).join('\n'),
      );
    }
    final compiled = result.compiled!;
    if (compiled is! CockpitCompiledTestCase) {
      throw FormatException(
        'Expected case document at ${source.relativePath}.',
      );
    }
    if (compiled.testCase.id != source.caseId) {
      throw FormatException(
        'Suite case reference expects id "${source.caseId}", '
        'got "${compiled.testCase.id}" in ${source.relativePath}.',
      );
    }
    return compiled;
  }
}

String _planNodeSortKey(CockpitSuitePlanNode node) =>
    '${node.entryId}\u0000${jsonEncode(node.matrix)}\u0000${node.targetId ?? ''}';

String _junitCaseLabel(CockpitSuitePlanNode node) {
  if (node.matrix.isEmpty) return node.entryId;
  final matrix = node.matrix.entries
      .map((entry) => '${entry.key}=${entry.value}')
      .join(', ');
  return '${node.entryId} [$matrix]';
}

String _renderVerifyJunit({
  required String suiteId,
  required List<({String label, String suiteId})> entries,
}) {
  final buffer = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
    ..writeln(
      '<testsuite name="${cockpitEscapeXml(suiteId)}" '
      'tests="${entries.length}" failures="0" errors="0" skipped="0" '
      'time="0.000">',
    );
  for (final item in entries) {
    buffer.writeln(
      '  <testcase classname="${cockpitEscapeXml(item.suiteId)}" '
      'name="${cockpitEscapeXml(item.label)}" time="0.000"></testcase>',
    );
  }
  buffer.writeln('</testsuite>');
  return buffer.toString();
}

String _renderVerifySummary({
  required CockpitVerifyRequest request,
  required int selectedCount,
}) {
  final buffer = StringBuffer()
    ..writeln('# Cockpit verify summary')
    ..writeln()
    ..writeln('- Layout: `${request.layout.mode.name}`')
    ..writeln('- Outcome: `passed`');
  if (request.profileName != null) {
    buffer.writeln('- Profile: `${request.profileName}`');
  }
  if (request.shard != null) {
    buffer.writeln('- Shard: `${request.shard}`');
  }
  buffer.writeln('- Selected documents: $selectedCount');
  return buffer.toString();
}
