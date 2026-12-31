import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../adapters/cockpit_performance_adapter.dart';
import '../../application/cockpit_app_handle.dart';
import '../../application/cockpit_application_service_exception.dart';
import '../../application/cockpit_launch_remote_session_service.dart';
import '../../application/cockpit_platform_app_stopper.dart';
import '../../application/cockpit_world_service.dart';
import '../../bridge/cockpit_browser_recording_adapter_resolver.dart';
import '../../bridge/cockpit_web_remote_session_bridge_server.dart';
import '../../config/cockpit_project_config.dart';
import '../../development/cockpit_development_session_machine_launcher.dart';
import '../../development/cockpit_flutter_run_machine_client.dart';
import '../../foundation/cockpit_crash_evidence_collector.dart';
import '../../foundation/cockpit_home.dart';
import '../../foundation/cockpit_host_coordinator.dart';
import '../../foundation/cockpit_ids.dart';
import '../../foundation/cockpit_storage_key.dart';
import '../../foundation/cockpit_version.dart';
import '../../foundation/cockpit_workspace_file_sandbox.dart';
import '../../foundation/cockpit_world_document.dart';
import '../../infrastructure/cockpit_file_system.dart';
import '../../performance/cockpit_performance_gate.dart';
import '../../remote/cockpit_local_session_port_resolver.dart';
import '../../remote/cockpit_remote_automation_adapter.dart';
import '../../remote/cockpit_remote_capture_adapter.dart';
import '../../remote/cockpit_remote_performance_adapter.dart';
import '../../remote/cockpit_remote_recording_adapter.dart';
import '../../remote/cockpit_remote_session_client.dart';
import '../../remote/cockpit_remote_world_adapter.dart';
import '../../runner/cockpit_case_execution_control.dart';
import '../../runner/cockpit_case_runner.dart';
import '../../session/cockpit_remote_auth_dart_define_file.dart';
import '../../session/cockpit_remote_session_handle.dart';
import '../../session/cockpit_remote_session_launcher.dart';
import '../../suite/cockpit_handoff_builder.dart';
import '../../suite/cockpit_suite_compiler.dart';
import '../../suite/cockpit_suite_execution_plan.dart';
import '../../suite/cockpit_suite_report_assembler.dart';
import '../../suite/cockpit_suite_report_renderer.dart';
import '../../suite/cockpit_suite_report_writer.dart';
import '../../suite/cockpit_suite_row_attempt_executor.dart';
import '../../suite/cockpit_suite_scheduler.dart';
import '../../system_control/cockpit_system_control_action_service.dart';
import '../../system_control/cockpit_system_control_service.dart';
import '../../system_control/cockpit_system_test_automation_adapter.dart';
import '../../system_control/cockpit_system_test_evidence_adapters.dart';
import '../../system_control/cockpit_system_test_target.dart';
import '../../test/cockpit_test_document_compiler.dart';
import '../../test/cockpit_test_execution_plan.dart';
import '../../test/cockpit_test_safety_policy.dart';
import '../../test/cockpit_test_secret_resolver.dart';
import '../../test/cockpit_test_variable_binder.dart';
import '../../test/cockpit_test_world_file.dart';
import '../../worker/cockpit_case_run_adapter.dart';
import '../../worker/cockpit_case_world_files.dart';
import '../../worker/cockpit_worker_logger.dart';
import '../cockpit_cli_output.dart';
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
    this.githubAnnotations = false,
    this.preflight = false,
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
  final bool githubAnnotations;
  final bool preflight;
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

final class CockpitVerifyLaunchedSession {
  const CockpitVerifyLaunchedSession({
    required this.session,
    required this.close,
    this.appExitCode,
    this.stderrOutput,
    this.processName,
    this.appId,
    this.performanceReports = const <Map<String, Object?>>[],
  });

  final CockpitWorkerHealthySession session;
  final Future<void> Function() close;
  final int? Function()? appExitCode;
  final String? Function()? stderrOutput;
  final String? processName;
  final String? appId;
  final List<Map<String, Object?>> performanceReports;
}

typedef CockpitVerifySessionLauncher =
    Future<CockpitVerifyLaunchedSession> Function({
      required CockpitVerifyRequest request,
      required String platform,
      required String deviceId,
      required CockpitDecodedWorldDocument? world,
      required Duration timeout,
    });

typedef CockpitVerifyExecutor =
    Future<CockpitVerifyResult> Function(CockpitVerifyRequest request);

CockpitLeafCommand cockpitVerifyCommand(
  CockpitCliRuntime runtime, {
  CockpitVerifyExecutor? executor,
  CockpitHostCoordinator? coordinator,
  CockpitVerifySessionLauncher? sessionLauncher,
  CockpitCrashEvidenceCollector? crashEvidenceCollector,
  CockpitSuiteReportWriter? reportWriter,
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
    ..addOption(
      'world',
      help:
          'Path to a cockpit.world/v1 file or world name overriding '
          'profile.world.',
    )
    ..addMultiOption('tag', help: 'Include only matching tags (repeatable).')
    ..addMultiOption('exclude-tag', help: 'Exclude matching tags (repeatable).')
    ..addOption('shard', help: 'CI shard slice formatted as k/N (1 <= k <= N).')
    ..addFlag(
      'preflight',
      negatable: false,
      help:
          'Compile, filter, shard, and write preflight reports without '
          'launching a Flutter app.',
    )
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
      help:
          'Directory to write report.json, index.html, junit.xml, and '
          'summary.md.',
    )
    ..addFlag(
      'github-summary',
      negatable: false,
      help: 'Append the Markdown summary to GITHUB_STEP_SUMMARY.',
    )
    ..addFlag(
      'github-annotations',
      negatable: false,
      help: 'Emit GitHub Actions ::error / ::warning workflow annotations.',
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
      if (arguments.rest.isNotEmpty) {
        runtime.error(
          code: 'usage',
          message: redactor.redactText(
            'Unexpected positional argument(s): ${arguments.rest.join(', ')}. '
            'Pass --case or --suite instead.',
          ),
        );
        return cockpitUsageExitCode;
      }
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
      final excludeTags = <String>{
        ...?profile?.excludeTags,
        ...rawExcludeTags,
      }.toList(growable: false);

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

      final preflight = arguments.flag('preflight');
      final rawWorldArg = arguments.option('world');
      if (rawWorldArg != null && rawWorldArg.trim().isEmpty) {
        throw const FormatException('--world must not be empty.');
      }
      final effectiveWorld = rawWorldArg?.trim() ?? profile?.world;
      final rawPlatform = arguments.option('platform') ?? profile?.platform;
      final rawDevice = arguments.option('device') ?? profile?.device;
      final resolvedPlatform = preflight
          ? rawPlatform
          : _resolveVerifyPlatform(rawPlatform);
      final resolvedDevice = preflight
          ? rawDevice
          : _resolveVerifyDevice(
              platform: resolvedPlatform!,
              explicit: rawDevice,
            );

      final request = CockpitVerifyRequest(
        layout: resolved.layout,
        config: resolved.config,
        profileName: profileName,
        profile: profile,
        suitePaths: suitePaths,
        casePaths: casePaths,
        platform: resolvedPlatform,
        device: resolvedDevice,
        world: effectiveWorld,
        tags: tags,
        excludeTags: excludeTags,
        shard: shard,
        waitDevice: arguments.flag('wait-device'),
        isolated: arguments.flag('isolated'),
        outputDirectory: outputDirectory,
        githubSummary: arguments.flag('github-summary'),
        githubAnnotations: arguments.flag('github-annotations'),
        preflight: preflight,
        redactor: redactor,
        timeout: effectiveTimeout,
        registeredSecretEnvNames: registeredSecretNames,
        environment: env,
      );

      final runExecutor =
          executor ??
          (req) => defaultCockpitVerifyExecutor(
            req,
            fileSystem: fileSystem,
            sessionLauncher: sessionLauncher,
            crashEvidenceCollector: crashEvidenceCollector,
            reportWriter: reportWriter,
          );
      final leaseKey =
          !preflight && resolvedPlatform != null && resolvedDevice != null
          ? _verifyDeviceLeaseKey(resolvedPlatform, resolvedDevice)
          : null;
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
          leaseKey != null && (coordinator != null || !request.isolated)
          ? await (coordinator ?? _defaultHostCoordinator(env)).withLease(
              resourceKey: leaseKey,
              workspacePath: resolved.layout.workspaceRoot,
              sessionLabel: profileName ?? 'verify',
              wait: request.waitDevice,
              waitTimeout: effectiveTimeout,
              isolated: request.isolated,
              action: (_) => executeWithTimeout(),
            )
          : await executeWithTimeout();

      if (result.exitCode == cockpitVerifyFailedExitCode &&
          request.outputDirectory != null &&
          !result.reportPaths.containsKey('handoffLon')) {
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
      if (request.githubAnnotations && result.report != null) {
        final annotations = redactor.redactText(
          const CockpitSuiteReportRenderer().renderGitHubAnnotations(
            result.report!,
          ),
        );
        if (annotations.isNotEmpty) {
          final isStructuredStdout =
              runtime.outputSelection.format == CockpitCliFormat.json ||
              runtime.outputSelection.format == CockpitCliFormat.jsonl;
          if (isStructuredStdout) {
            runtime.stderrSink.write(annotations);
          } else {
            runtime.stdoutSink.write(annotations);
          }
        }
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
/// When [CockpitVerifyRequest.preflight] is true, compiles, filters, shards,
/// redacts, and writes preflight reports without launching a Flutter app.
/// Otherwise launches the target app in-process, executes every sharded case
/// through [CockpitSuiteScheduler] and [CockpitCaseRunner], collects crash
/// evidence on abnormal exit, evaluates `profile.performanceBudget`, and writes
/// canonical `cockpit.report.bundle/v2` reports.
Future<CockpitVerifyResult> defaultCockpitVerifyExecutor(
  CockpitVerifyRequest request, {
  CockpitFileSystem fileSystem = const LocalCockpitFileSystem(),
  CockpitVerifySessionLauncher? sessionLauncher,
  CockpitCrashEvidenceCollector? crashEvidenceCollector,
  CockpitSuiteReportWriter? reportWriter,
}) async {
  if (request.preflight) {
    return _executePreflight(request, fileSystem: fileSystem);
  }
  return _executeStatelessRun(
    request,
    fileSystem: fileSystem,
    sessionLauncher: sessionLauncher,
    crashEvidenceCollector: crashEvidenceCollector,
    reportWriter: reportWriter,
  );
}

final class _CompiledVerifySelection {
  const _CompiledVerifySelection({
    required this.diagnostics,
    required this.compiledSuites,
    required this.plans,
    required this.caseFilePathsByPlan,
    required this.standaloneCases,
    required this.selectedSuitePaths,
    required this.selectedCaseLabels,
    required this.defaultSuiteId,
    required this.preShardCaseCount,
  });

  final List<Map<String, Object?>> diagnostics;
  final List<CockpitCompiledTestSuite> compiledSuites;
  final List<CockpitSuiteExecutionPlan> plans;
  final Map<CockpitSuiteExecutionPlan, Map<String, String>> caseFilePathsByPlan;
  final List<CockpitCompiledTestCase> standaloneCases;
  final List<String> selectedSuitePaths;
  final List<String> selectedCaseLabels;
  final String defaultSuiteId;
  final int preShardCaseCount;

  int get selectedRowCount => plans.fold<int>(
    0,
    (sum, plan) => sum + plan.caseNodes.where((node) => node.selected).length,
  );
}

Future<_CompiledVerifySelection> _compileVerifySelection(
  CockpitVerifyRequest request, {
  required CockpitFileSystem fileSystem,
}) async {
  final redactor = request.redactor;
  const compiler = CockpitTestDocumentCompiler();
  const suiteCompiler = CockpitSuiteCompiler();
  final suiteResolver = _CachingSuiteCaseResolver(
    _FileSystemSuiteCaseResolver(
      workspaceRoot: request.layout.workspaceRoot,
      compiler: compiler,
      fileSystem: fileSystem,
    ),
  );
  final includeTags = request.tags.toSet();
  final excludedTags = request.excludeTags.toSet();
  final diagnostics = <Map<String, Object?>>[];
  final compiledSuites = <CockpitCompiledTestSuite>[];
  final plans = <CockpitSuiteExecutionPlan>[];
  final caseFilePathsByPlan =
      <CockpitSuiteExecutionPlan, Map<String, String>>{};
  final selectedSuitePaths = <String>[];
  final selectedCaseLabels = <String>[];
  final standaloneCompiled = <CockpitCompiledTestCase>[];
  var preShardCaseCount = 0;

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
      final filtered = await _applySuiteTagFilters(
        compiled.suite,
        includeTags: includeTags,
        excludeTags: excludedTags,
        resolver: suiteResolver,
      );
      if (filtered == null) continue;
      preShardCaseCount += filtered.preShardSelected;
      final filteredSuite = filtered.suite;
      final effectiveCompiled = CockpitCompiledTestSuite(
        suite: filteredSuite,
        sourceSha256: compiled.sourceSha256,
        sourceMap: compiled.sourceMap,
      );
      final plan = await suiteCompiler.compile(
        compiledSuite: effectiveCompiled,
        resolver: suiteResolver,
        shardIndex: request.shard?.index,
        shardCount: request.shard?.total,
      );
      compiledSuites.add(effectiveCompiled);
      final caseNodes = plan.caseNodes.where((node) => node.selected).toList()
        ..sort(
          (left, right) =>
              _planNodeSortKey(left).compareTo(_planNodeSortKey(right)),
        );
      if (caseNodes.isEmpty) continue;
      plans.add(plan);
      caseFilePathsByPlan[plan] = <String, String>{
        for (final entry in filteredSuite.cases)
          entry.id: switch (entry.source) {
            CockpitTestSuiteFileCaseSource(:final relativePath) =>
              fileSystem.pathContext.normalize(
                fileSystem.pathContext.joinAll(<String>[
                  request.layout.workspaceRoot,
                  ...relativePath.split(RegExp(r'[\\/]')),
                ]),
              ),
            CockpitTestSuiteInlineCaseSource() => suitePath,
          },
      };
      selectedSuitePaths.add(suitePath);
      final seenEntryLabels = <String>{};
      for (final node in caseNodes) {
        final label = '${filteredSuite.id}:${node.entryId}';
        if (seenEntryLabels.add(label)) {
          selectedCaseLabels.add(label);
        }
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

  final standaloneWithPaths =
      <({String path, CockpitCompiledTestCase compiled})>[];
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
      standaloneWithPaths.add((path: casePath, compiled: compiled));
    }
  }

  final filteredCases =
      standaloneWithPaths.where((entry) {
        final tags = entry.compiled.testCase.tags;
        if (includeTags.isNotEmpty && tags.intersection(includeTags).isEmpty) {
          return false;
        }
        if (excludedTags.isNotEmpty &&
            tags.intersection(excludedTags).isNotEmpty) {
          return false;
        }
        return true;
      }).toList()..sort(
        (left, right) =>
            left.compiled.testCase.id.compareTo(right.compiled.testCase.id),
      );

  final selectedStandalone = request.shard == null
      ? filteredCases
      : <({String path, CockpitCompiledTestCase compiled})>[
          for (var index = 0; index < filteredCases.length; index += 1)
            if (index % request.shard!.total == request.shard!.index - 1)
              filteredCases[index],
        ];
  for (final item in selectedStandalone) {
    standaloneCompiled.add(item.compiled);
    selectedCaseLabels.add(item.path);
  }

  final defaultSuiteId = _sanitizeProtocolId(
    request.profileName ??
        request.config?.project?.name ??
        p.basename(request.layout.projectRoot),
    fallback: 'verify',
  );
  preShardCaseCount += filteredCases.length;
  if (filteredCases.isNotEmpty) {
    final inlineSuite = CockpitTestSuite(
      id: defaultSuiteId,
      cases: <CockpitTestSuiteEntry>[
        for (final item in filteredCases)
          CockpitTestSuiteEntry(
            id: item.compiled.testCase.id,
            source: CockpitTestSuiteInlineCaseSource(
              testCase: item.compiled.testCase,
            ),
          ),
      ],
      report: CockpitTestSuiteReportPolicy(formats: _reportFormatsFor(request)),
    );
    final syntheticSha = sha256
        .convert(utf8.encode(jsonEncode(inlineSuite.toJson())))
        .toString();
    final syntheticCompiled = CockpitCompiledTestSuite(
      suite: inlineSuite,
      sourceSha256: syntheticSha,
      sourceMap: const <String, CockpitTestSourceLocation>{},
    );
    compiledSuites.add(syntheticCompiled);
    if (selectedStandalone.isNotEmpty) {
      final plan = await suiteCompiler.compile(
        compiledSuite: syntheticCompiled,
        resolver: suiteResolver,
        shardIndex: request.shard?.index,
        shardCount: request.shard?.total,
      );
      if (plan.caseNodes.isNotEmpty) {
        plans.add(plan);
        caseFilePathsByPlan[plan] = <String, String>{
          for (final item in selectedStandalone)
            item.compiled.testCase.id: item.path,
        };
      }
    }
  }

  return _CompiledVerifySelection(
    diagnostics: diagnostics,
    compiledSuites: compiledSuites,
    plans: plans,
    caseFilePathsByPlan: caseFilePathsByPlan,
    standaloneCases: standaloneCompiled,
    selectedSuitePaths: selectedSuitePaths,
    selectedCaseLabels: selectedCaseLabels,
    defaultSuiteId: defaultSuiteId,
    preShardCaseCount: preShardCaseCount,
  );
}

Future<CockpitVerifyResult> _executePreflight(
  CockpitVerifyRequest request, {
  required CockpitFileSystem fileSystem,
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

  final selection = await _compileVerifySelection(
    request,
    fileSystem: fileSystem,
  );
  final diagnostics = <Map<String, Object?>>[...selection.diagnostics];
  if (diagnostics.isEmpty) {
    diagnostics.addAll(
      await _validatePreflightWorlds(
        request,
        selection: selection,
        fileSystem: fileSystem,
      ),
    );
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

  final selectedRowCount = selection.selectedRowCount;
  if (selectedRowCount == 0 &&
      (request.shard == null || selection.preShardCaseCount == 0)) {
    final message = _emptySelectionMessage(request);
    return CockpitVerifyResult(
      exitCode: cockpitVerifyBlockedExitCode,
      outcome: 'blocked',
      summary: message,
      layout: request.layout,
      profileName: request.profileName,
      shard: request.shard,
      diagnostics: <Map<String, Object?>>[
        <String, Object?>{'code': 'emptySelection', 'message': message},
      ],
      registeredSecretEnvCount: request.registeredSecretEnvNames.length,
    );
  }

  final reportCases = <Map<String, Object?>>[];
  final junitEntries = <({String label, String suiteId})>[];
  for (final plan in selection.plans) {
    final caseNodes = plan.caseNodes.where((node) => node.selected).toList()
      ..sort(
        (left, right) =>
            _planNodeSortKey(left).compareTo(_planNodeSortKey(right)),
      );
    for (final node in caseNodes) {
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
      junitEntries.add((label: _junitCaseLabel(node), suiteId: plan.suite.id));
    }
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
      'suiteId': selection.defaultSuiteId,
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
      _renderVerifyJunit(
        suiteId: selection.defaultSuiteId,
        entries: junitEntries,
      ),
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
    selectedSuites: selection.selectedSuitePaths,
    selectedCases: selection.selectedCaseLabels,
    counts: counts,
    outputDirectory: request.outputDirectory,
    reportPaths: reportPaths,
    githubSummaryPath: githubSummaryPath,
    registeredSecretEnvCount: request.registeredSecretEnvNames.length,
  );
}

Future<CockpitVerifyResult> _executeStatelessRun(
  CockpitVerifyRequest request, {
  required CockpitFileSystem fileSystem,
  CockpitVerifySessionLauncher? sessionLauncher,
  CockpitCrashEvidenceCollector? crashEvidenceCollector,
  CockpitSuiteReportWriter? reportWriter,
}) async {
  final redactor = request.redactor;
  if (request.suitePaths.isEmpty && request.casePaths.isEmpty) {
    return CockpitVerifyResult(
      exitCode: cockpitVerifyBlockedExitCode,
      outcome: 'blocked',
      executionMode: 'statelessExecution',
      summary:
          'No suites or cases found. Run `cockpit init` or pass '
          '--case / --suite.',
      layout: request.layout,
      profileName: request.profileName,
      shard: request.shard,
      registeredSecretEnvCount: request.registeredSecretEnvNames.length,
    );
  }

  final selection = await _compileVerifySelection(
    request,
    fileSystem: fileSystem,
  );
  if (selection.diagnostics.isNotEmpty) {
    return CockpitVerifyResult(
      exitCode: cockpitVerifyBlockedExitCode,
      outcome: 'blocked',
      executionMode: 'statelessExecution',
      summary:
          'Verification blocked by ${selection.diagnostics.length} document error(s).',
      layout: request.layout,
      profileName: request.profileName,
      shard: request.shard,
      diagnostics: selection.diagnostics,
      registeredSecretEnvCount: request.registeredSecretEnvNames.length,
    );
  }

  final world = await _loadProfileWorld(request, fileSystem: fileSystem);
  final startedAt = DateTime.now().toUtc();
  final projectId = _sanitizeProtocolId(
    request.config?.project?.name ?? p.basename(request.layout.projectRoot),
    fallback: 'project',
  );
  const workspaceId = 'local';
  final writer =
      reportWriter ??
      CockpitSuiteReportWriter(crashEvidenceCollector: crashEvidenceCollector);
  final crashCollector =
      crashEvidenceCollector ?? const CockpitCrashEvidenceCollector();
  final shardModel = request.shard == null
      ? null
      : CockpitTestReportShard(
          index: request.shard!.index,
          total: request.shard!.total,
        );

  if (selection.selectedRowCount == 0) {
    if (request.shard == null || selection.preShardCaseCount == 0) {
      final message = _emptySelectionMessage(request);
      return CockpitVerifyResult(
        exitCode: cockpitVerifyBlockedExitCode,
        outcome: 'blocked',
        executionMode: 'statelessExecution',
        summary: message,
        layout: request.layout,
        profileName: request.profileName,
        shard: request.shard,
        diagnostics: <Map<String, Object?>>[
          <String, Object?>{'code': 'emptySelection', 'message': message},
        ],
        registeredSecretEnvCount: request.registeredSecretEnvNames.length,
      );
    }
    if (selection.compiledSuites.isEmpty) {
      final shardNote = request.shard == null
          ? ''
          : ' (shard ${request.shard})';
      return CockpitVerifyResult(
        exitCode: cockpitVerifyPassedExitCode,
        outcome: 'passed',
        executionMode: 'statelessExecution',
        summary: 'Empty selection passed$shardNote.',
        layout: request.layout,
        profileName: request.profileName,
        shard: request.shard,
        selectedSuites: selection.selectedSuitePaths,
        selectedCases: selection.selectedCaseLabels,
        counts: const <String, int>{
          'total': 0,
          'passed': 0,
          'failed': 0,
          'blocked': 0,
          'skipped': 0,
          'cancelled': 0,
          'interrupted': 0,
          'internalError': 0,
          'flaky': 0,
        },
        outputDirectory: request.outputDirectory,
        registeredSecretEnvCount: request.registeredSecretEnvNames.length,
      );
    }
    final emptySuite = selection.compiledSuites.first;
    final finishedAt = DateTime.now().toUtc();
    final emptyReport = CockpitTestSuiteReport(
      projectId: projectId,
      workspaceId: workspaceId,
      runId: 'verify_${startedAt.microsecondsSinceEpoch}',
      suiteId: emptySuite.suite.id,
      definition: emptySuite.suite,
      sourceSha256: emptySuite.sourceSha256,
      outcome: CockpitRunOutcome.passed,
      stability: CockpitRunStability.stable,
      startedAt: startedAt,
      finishedAt: finishedAt,
      durationMs: 0,
      execution: emptySuite.suite.execution,
      reportPolicy: CockpitTestSuiteReportPolicy(
        formats: _reportFormatsFor(request),
      ),
      shard: shardModel,
      environment: _verifyEnvironment(
        request,
        platform: request.platform,
        deviceId: request.device,
      ),
      cases: const <CockpitTestCaseReport>[],
    );
    final reportPaths = <String, String>{};
    if (request.outputDirectory != null) {
      final tempSource = await Directory.systemTemp.createTemp(
        'cockpit_verify_empty_',
      );
      try {
        final written = await writer.write(
          report: emptyReport,
          runRoot: request.outputDirectory!,
          sourceRunRoot: tempSource.path,
          artifactResources: const <CockpitArtifactResource>[],
          redactor: redactor,
          activeWorld: request.world,
          reproduceCommand: _reproduceCommand(request),
        );
        _recordWrittenReportPaths(reportPaths, written);
      } finally {
        if (await tempSource.exists()) {
          await tempSource.delete(recursive: true);
        }
      }
    }
    final githubSummaryPath = request.githubSummary
        ? await cockpitAppendGithubSummary(
            redactor.redactText(
              const CockpitSuiteReportRenderer().renderGitHubStepSummary(
                emptyReport,
              ),
            ),
            environment: request.environment,
          )
        : null;
    final shardNote = request.shard == null ? '' : ' (shard ${request.shard})';
    return CockpitVerifyResult(
      exitCode: cockpitVerifyPassedExitCode,
      outcome: 'passed',
      executionMode: 'statelessExecution',
      summary: 'Empty selection passed$shardNote.',
      layout: request.layout,
      profileName: request.profileName,
      shard: request.shard,
      selectedSuites: selection.selectedSuitePaths,
      selectedCases: selection.selectedCaseLabels,
      counts: _countsFromReport(emptyReport),
      outputDirectory: request.outputDirectory,
      reportPaths: reportPaths,
      githubSummaryPath: githubSummaryPath,
      registeredSecretEnvCount: request.registeredSecretEnvNames.length,
      report: emptyReport,
    );
  }

  final platform = _resolveVerifyPlatform(request.platform);
  final deviceId = _resolveVerifyDevice(
    platform: platform,
    explicit: request.device,
  );
  if (deviceId == null) {
    throw FormatException('--device is required for platform "$platform".');
  }

  final launcher = sessionLauncher ?? _defaultVerifySessionLauncher;
  final sourceRunRoot = await Directory.systemTemp.createTemp(
    'cockpit_verify_run_',
  );
  CockpitVerifyLaunchedSession? activeSession;
  final capturedPerformanceReports = <Map<String, Object?>>[];
  final crashSummaries = <CockpitCrashEvidenceSummary>[];
  final diagnostics = <Map<String, Object?>>[];
  var sawProcessCrash = false;

  Future<CockpitVerifyLaunchedSession> launchSession() async {
    final launched = await launcher(
      request: request,
      platform: platform,
      deviceId: deviceId,
      world: world,
      timeout: request.timeout,
    );
    capturedPerformanceReports.addAll(launched.performanceReports);
    return launched;
  }

  Future<void> closeActiveSession() async {
    final session = activeSession;
    activeSession = null;
    if (session == null) return;
    final exitCode = session.appExitCode?.call();
    if (exitCode != null && exitCode != 0) {
      sawProcessCrash = true;
      final crash = crashCollector.collectProcessCrash(
        exitCode: exitCode,
        processName: session.processName ?? platform,
        stderrOutput: session.stderrOutput == null
            ? null
            : redactor.redactText(session.stderrOutput!() ?? ''),
      );
      if (crash != null) crashSummaries.add(crash);
    }
    try {
      await session.close();
    } on Object catch (error) {
      diagnostics.add(<String, Object?>{
        'code': 'sessionCleanupFailed',
        'message': redactor.redactText('Failed to stop app session: $error'),
      });
    }
  }

  final suiteReports = <CockpitTestSuiteReport>[];
  final allArtifacts = <CockpitArtifactResource>[];
  final reportPaths = <String, String>{};
  try {
    try {
      activeSession = await launchSession();
    } on Object catch (error) {
      final blocked = _isBlockedLaunchError(error);
      final exitCode = _extractLaunchExitCode(error);
      if (exitCode != null && exitCode != 0) {
        sawProcessCrash = true;
        final crash = crashCollector.collectProcessCrash(
          exitCode: exitCode,
          processName: platform,
          stderrOutput: redactor.redactText('$error'),
        );
        if (crash != null) crashSummaries.add(crash);
      }
      await _appendPlatformCrashes(
        collector: crashCollector,
        target: crashSummaries,
        platform: platform,
        deviceId: deviceId,
        since: startedAt,
        forceProbe: crashEvidenceCollector != null,
      );
      final message = redactor.redactText(
        'Failed to launch $platform session on "$deviceId": $error',
      );
      final failedReport = _buildLaunchFailureReport(
        request: request,
        projectId: projectId,
        workspaceId: workspaceId,
        suiteId: selection.defaultSuiteId,
        startedAt: startedAt,
        platform: platform,
        deviceId: deviceId,
        compiledSuites: selection.compiledSuites,
        error: CockpitApiError(
          code: blocked ? 'launchBlocked' : 'launchFailed',
          category: blocked
              ? CockpitErrorCategory.environment
              : CockpitErrorCategory.driver,
          message: message,
          retryable: !blocked,
          responsibleLayer: CockpitResponsibleLayer.worker,
        ),
      );
      if (request.outputDirectory != null) {
        final written = await writer.write(
          report: failedReport,
          runRoot: request.outputDirectory!,
          sourceRunRoot: sourceRunRoot.path,
          artifactResources: const <CockpitArtifactResource>[],
          redactor: redactor,
          activeWorld: request.world,
          recentErrors: <String>[message],
          crashSummaries: crashSummaries,
          reproduceCommand: _reproduceCommand(request),
        );
        _recordWrittenReportPaths(reportPaths, written);
      }
      return CockpitVerifyResult(
        exitCode: blocked
            ? cockpitVerifyBlockedExitCode
            : cockpitVerifyInfrastructureExitCode,
        outcome: blocked ? 'blocked' : 'internalError',
        executionMode: 'statelessExecution',
        summary: message,
        layout: request.layout,
        profileName: request.profileName,
        shard: request.shard,
        selectedSuites: selection.selectedSuitePaths,
        selectedCases: selection.selectedCaseLabels,
        counts: _countsFromReport(failedReport),
        outputDirectory: request.outputDirectory,
        reportPaths: reportPaths,
        diagnostics: <Map<String, Object?>>[
          <String, Object?>{
            'code': blocked ? 'launchBlocked' : 'launchFailed',
            'message': message,
          },
          for (final crash in crashSummaries)
            <String, Object?>{'code': 'crashEvidence', ...crash.toJson()},
        ],
        registeredSecretEnvCount: request.registeredSecretEnvNames.length,
        report: failedReport,
      );
    }

    final cancellation = _VerifySuiteCancellation();
    for (final plan in selection.plans) {
      final runId =
          'verify_${DateTime.now().toUtc().microsecondsSinceEpoch}_${suiteReports.length}';
      final suiteStartedAt = DateTime.now().toUtc();
      final executor = _VerifySuiteAttemptExecutor(
        projectId: projectId,
        workspaceId: workspaceId,
        workspaceRoot: request.layout.workspaceRoot,
        caseFilePathsByEntryId:
            selection.caseFilePathsByPlan[plan] ?? const <String, String>{},
        sourceRunRoot: sourceRunRoot.path,
        redactor: redactor,
        currentSession: () => activeSession!,
        relaunchSession: () async {
          await closeActiveSession();
          activeSession = await launchSession();
          return activeSession!;
        },
        capturedPerformanceReports: capturedPerformanceReports,
        crashCollector: crashCollector,
        crashSummaries: crashSummaries,
        onProcessCrash: () => sawProcessCrash = true,
      );
      final schedule = await CockpitSuiteScheduler(
        executor: CockpitSuiteRowAttemptExecutor(
          plan: plan,
          delegate: executor,
        ),
      ).run(runId: runId, plan: plan, cancellation: cancellation);
      final finishedAt = DateTime.now().toUtc();
      final exitCode = activeSession?.appExitCode?.call();
      if (exitCode != null && exitCode != 0) {
        sawProcessCrash = true;
        final crash = crashCollector.collectProcessCrash(
          exitCode: exitCode,
          processName: activeSession?.processName ?? platform,
          stderrOutput: activeSession?.stderrOutput == null
              ? null
              : redactor.redactText(activeSession!.stderrOutput!() ?? ''),
        );
        if (crash != null) crashSummaries.add(crash);
      }
      final rawReport = const CockpitSuiteReportAssembler().assemble(
        projectId: projectId,
        workspaceId: workspaceId,
        runId: runId,
        plan: plan,
        schedule: schedule,
        startedAt: suiteStartedAt,
        finishedAt: finishedAt,
        environment: _verifyEnvironment(
          request,
          platform: platform,
          deviceId: deviceId,
          appId: activeSession?.appId,
        ),
        artifacts: executor.artifacts.map((item) => item.reference),
      );
      final withReportPolicy = CockpitTestSuiteReport(
        projectId: rawReport.projectId,
        workspaceId: rawReport.workspaceId,
        runId: rawReport.runId,
        suiteId: rawReport.suiteId,
        definition: rawReport.definition,
        sourceSha256: rawReport.sourceSha256,
        outcome: rawReport.outcome,
        stability: rawReport.stability,
        startedAt: rawReport.startedAt,
        finishedAt: rawReport.finishedAt,
        durationMs: rawReport.durationMs,
        execution: rawReport.execution,
        reportPolicy: CockpitTestSuiteReportPolicy(
          formats: _reportFormatsFor(request),
          includePassedAttempts: rawReport.reportPolicy.includePassedAttempts,
        ),
        shard: rawReport.shard,
        failure: rawReport.failure,
        environment: rawReport.environment,
        matrixAxes: rawReport.matrixAxes,
        cases: rawReport.cases,
        artifacts: rawReport.artifacts,
      );
      final redactedReport = CockpitTestSuiteReport.fromJson(
        redactor.redact(withReportPolicy.toJson()) as Map<String, Object?>,
      );
      suiteReports.add(redactedReport);
      allArtifacts.addAll(executor.artifacts);
    }
  } finally {
    await closeActiveSession();
  }

  CockpitFailure? budgetFailure;
  final rawBudget = request.profile?.performanceBudget;
  if (rawBudget != null) {
    final budget = CockpitPerformanceBudget.fromJson(rawBudget);
    final budgetViolations = <({String metric, String rule, String message})>[];
    if (capturedPerformanceReports.isEmpty) {
      budgetViolations.add((
        metric: 'performance',
        rule: 'missing',
        message:
            'Performance budget is configured, but no performance report was captured.',
      ));
    } else {
      final currentReport = capturedPerformanceReports.length == 1
          ? capturedPerformanceReports.single
          : mergeCockpitPerformanceReports(capturedPerformanceReports);
      final absoluteOnlyBudget = CockpitPerformanceBudget(
        maxP95FrameMs: budget.maxP95FrameMs,
        maxP99FrameMs: budget.maxP99FrameMs,
        maxJankRatio: budget.maxJankRatio,
        maxColdStartFirstFrameMs: budget.maxColdStartFirstFrameMs,
        maxPeakHeapMb: budget.maxPeakHeapMb,
      );
      final comparison = compareCockpitPerformanceReports(
        baseline: currentReport,
        current: currentReport,
        budget: absoluteOnlyBudget,
      );
      for (final violation in comparison.violations) {
        budgetViolations.add((
          metric: violation.metric,
          rule: violation.rule,
          message: violation.message,
        ));
      }
      final regressionRules = <(String, double?)>[
        ('maxP95RegressionRatio', budget.maxP95RegressionRatio),
        ('maxP99RegressionRatio', budget.maxP99RegressionRatio),
        ('maxJankRegressionDelta', budget.maxJankRegressionDelta),
        ('maxColdStartRegressionRatio', budget.maxColdStartRegressionRatio),
        ('maxPeakHeapRegressionRatio', budget.maxPeakHeapRegressionRatio),
      ];
      for (final (ruleName, limit) in regressionRules) {
        if (limit == null) continue;
        budgetViolations.add((
          metric: ruleName,
          rule: 'regression',
          message:
              '$ruleName ($limit) requires an external baseline report; '
              'use `cockpit perf compare` to evaluate relative regressions.',
        ));
      }
    }
    if (budgetViolations.isNotEmpty) {
      for (final violation in budgetViolations) {
        diagnostics.add(<String, Object?>{
          'code': 'performanceBudgetExceeded',
          'metric': violation.metric,
          'rule': violation.rule,
          'message': redactor.redactText(violation.message),
        });
      }
      budgetFailure = CockpitFailure(
        primary: CockpitApiError(
          code: 'performanceBudgetExceeded',
          category: CockpitErrorCategory.assertion,
          message: redactor.redactText(
            budgetViolations.map((v) => v.message).join('; '),
          ),
          retryable: false,
          responsibleLayer: CockpitResponsibleLayer.worker,
        ),
      );
    }
  }

  var finalReport = suiteReports.length == 1
      ? suiteReports.single
      : _combineSuiteReports(
          projectId: projectId,
          workspaceId: workspaceId,
          suiteId: selection.defaultSuiteId,
          reports: suiteReports,
          shard: shardModel,
          formats: _reportFormatsFor(request),
          environment: _verifyEnvironment(
            request,
            platform: platform,
            deviceId: deviceId,
          ),
        );
  if (budgetFailure != null) {
    finalReport = CockpitTestSuiteReport(
      projectId: finalReport.projectId,
      workspaceId: finalReport.workspaceId,
      runId: finalReport.runId,
      suiteId: finalReport.suiteId,
      definition: finalReport.definition,
      sourceSha256: finalReport.sourceSha256,
      outcome: finalReport.outcome == CockpitRunOutcome.passed
          ? CockpitRunOutcome.failed
          : finalReport.outcome,
      stability: finalReport.stability,
      startedAt: finalReport.startedAt,
      finishedAt: finalReport.finishedAt,
      durationMs: finalReport.durationMs,
      execution: finalReport.execution,
      reportPolicy: finalReport.reportPolicy,
      shard: finalReport.shard,
      failure: finalReport.failure ?? budgetFailure,
      environment: finalReport.environment,
      matrixAxes: finalReport.matrixAxes,
      cases: finalReport.cases,
      artifacts: finalReport.artifacts,
    );
  }
  if (finalReport.outcome != CockpitRunOutcome.passed || sawProcessCrash) {
    await _appendPlatformCrashes(
      collector: crashCollector,
      target: crashSummaries,
      platform: platform,
      deviceId: deviceId,
      appIdentifier: finalReport.environment['appId'] as String?,
      since: startedAt,
      forceProbe: crashEvidenceCollector != null || sawProcessCrash,
    );
  }

  try {
    if (request.outputDirectory != null) {
      if (suiteReports.length > 1) {
        for (final report in suiteReports) {
          final suiteOut = p.join(
            request.outputDirectory!,
            'suites',
            report.suiteId,
          );
          final suiteArtifacts = allArtifacts
              .where((item) => item.runId == report.runId)
              .toList(growable: false);
          await writer.write(
            report: report,
            runRoot: suiteOut,
            sourceRunRoot: sourceRunRoot.path,
            artifactResources: suiteArtifacts,
            redactor: redactor,
            activeWorld: request.world,
            crashSummaries: crashSummaries,
            reproduceCommand: _reproduceCommand(request),
          );
        }
      }
      final written = await writer.write(
        report: finalReport,
        runRoot: request.outputDirectory!,
        sourceRunRoot: sourceRunRoot.path,
        artifactResources: suiteReports.length == 1
            ? allArtifacts
            : const <CockpitArtifactResource>[],
        redactor: redactor,
        activeWorld: request.world,
        recentErrors: <String>[
          for (final diagnostic in diagnostics)
            if (diagnostic['message'] != null) '${diagnostic['message']}',
        ],
        crashSummaries: crashSummaries,
        reproduceCommand: _reproduceCommand(request),
      );
      _recordWrittenReportPaths(reportPaths, written);
    }
  } finally {
    if (await sourceRunRoot.exists()) {
      await sourceRunRoot.delete(recursive: true);
    }
  }

  final githubSummaryPath = request.githubSummary
      ? await cockpitAppendGithubSummary(
          redactor.redactText(
            const CockpitSuiteReportRenderer().renderGitHubStepSummary(
              finalReport,
            ),
          ),
          environment: request.environment,
        )
      : null;

  final exitCode = _verifyExitCode(
    finalReport.outcome,
    sawProcessCrash: sawProcessCrash,
    hasBudgetFailure: budgetFailure != null,
  );
  final outcomeLabel = finalReport.outcome.name;
  final counts = _countsFromReport(finalReport);
  final summary = switch (exitCode) {
    cockpitVerifyPassedExitCode =>
      'Passed ${counts['passed']} case row(s) on $platform:$deviceId.',
    cockpitVerifyFailedExitCode =>
      budgetFailure != null && counts['failed'] == 0
          ? 'Performance budget exceeded: ${budgetFailure.primary.message}'
          : 'Failed ${counts['failed']} of ${counts['total']} case row(s) '
                'on $platform:$deviceId.',
    cockpitVerifyBlockedExitCode =>
      'Blocked ${counts['blocked']} case row(s) on $platform:$deviceId.',
    _ =>
      'Verification exited with infrastructure/runtime failure ($outcomeLabel) '
          'on $platform:$deviceId.',
  };

  return CockpitVerifyResult(
    exitCode: exitCode,
    outcome: outcomeLabel,
    executionMode: 'statelessExecution',
    summary: redactor.redactText(summary),
    layout: request.layout,
    profileName: request.profileName,
    shard: request.shard,
    selectedSuites: selection.selectedSuitePaths,
    selectedCases: selection.selectedCaseLabels,
    counts: counts,
    outputDirectory: request.outputDirectory,
    reportPaths: reportPaths,
    diagnostics: diagnostics,
    githubSummaryPath: githubSummaryPath,
    registeredSecretEnvCount: request.registeredSecretEnvNames.length,
    report: finalReport,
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
  if (fileSystem.link(path).existsSync() || FileSystemEntity.isLinkSync(path)) {
    diagnostics.add(<String, Object?>{
      'path': redactor.redactText(path),
      'code': 'symlinkRejected',
      'message': 'Refusing to read document through a symbolic link.',
    });
    return null;
  }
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
  final homeKey = Platform.isWindows ? 'USERPROFILE' : 'HOME';
  final userHome = environment[homeKey] ?? Platform.environment[homeKey] ?? '';
  final home = CockpitHomeResolver(
    platform: platform,
    environment: environment,
    userHome: userHome,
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
  if (request.world != null &&
      request.world != request.profile?.world) ...<String>[
    '--world',
    request.world!,
  ],
  if (request.shard != null) ...<String>['--shard', request.shard.toString()],
  if (request.device != null) ...<String>['--device', request.device!],
  if (request.platform != null) ...<String>['--platform', request.platform!],
].join(' ');

String _emptySelectionMessage(CockpitVerifyRequest request) =>
    request.shard == null
    ? 'No cases matched the requested filters.'
    : 'No cases matched the requested filters before sharding '
          '(shard ${request.shard}).';

Future<List<Map<String, Object?>>> _validatePreflightWorlds(
  CockpitVerifyRequest request, {
  required _CompiledVerifySelection selection,
  required CockpitFileSystem fileSystem,
}) async {
  final redactor = request.redactor;
  final diagnostics = <Map<String, Object?>>[];
  if (request.world != null && request.world!.trim().isNotEmpty) {
    try {
      await _loadProfileWorld(request, fileSystem: fileSystem);
    } on FormatException catch (error) {
      diagnostics.add(<String, Object?>{
        'path': redactor.redactText(request.world!),
        'code': 'invalidWorld',
        'message': redactor.redactText(error.message),
      });
    } on FileSystemException catch (error) {
      diagnostics.add(<String, Object?>{
        'path': redactor.redactText(error.path ?? request.world!),
        'code': 'invalidWorld',
        'message': redactor.redactText(error.message),
      });
    }
  }

  final checkedFiles = <String>{};

  Future<void> validateSteps(
    List<CockpitTestStepTemplate> steps, {
    required Map<String, Object?> inputs,
    required String caseId,
    required String? caseFilePath,
    required CockpitTestWorldFileReader worldReader,
  }) async {
    for (final step in steps) {
      final operation = step.operation;
      switch (operation) {
        case CockpitTestWorldOperationTemplate(:final file?):
          final resolvedFile = switch (file.kind) {
            CockpitTestTemplateValueKind.literal when file.value is String =>
              file.value! as String,
            CockpitTestTemplateValueKind.variable
                when inputs[file.variable] is String =>
              inputs[file.variable]! as String,
            _ => null,
          };
          if (resolvedFile == null) {
            continue;
          }
          final checkKey = '${caseFilePath ?? ''}\u0000$resolvedFile';
          if (!checkedFiles.add(checkKey)) {
            continue;
          }
          try {
            final source = worldReader(resolvedFile);
            final world = cockpitDecodeWorld(source, path: resolvedFile);
            final workspaceSandbox = CockpitWorkspaceFileSandbox(
              request.layout.workspaceRoot,
            );
            final assetFallbackDir = _resolveWorldAssetFallbackDirectory(
              resolvedFile,
              workspaceRoot: request.layout.workspaceRoot,
              caseFilePath: caseFilePath,
            );
            await cockpitResolveWorldAssets(
              world,
              sandbox: workspaceSandbox,
              fallbackSandbox: assetFallbackDir == null
                  ? null
                  : CockpitWorkspaceFileSandbox(assetFallbackDir),
              path: resolvedFile,
            );
          } on Object catch (error) {
            final message = switch (error) {
              FormatException(:final message) => message,
              FileSystemException(:final message) => message,
              _ => '$error',
            };
            diagnostics.add(<String, Object?>{
              'path': redactor.redactText(resolvedFile),
              'code': 'invalidWorld',
              'message': redactor.redactText(
                'Case "$caseId" world file "$resolvedFile" is invalid: $message',
              ),
            });
          }
        case CockpitTestIfOperationTemplate(:final thenSteps, :final elseSteps):
          await validateSteps(
            thenSteps,
            inputs: inputs,
            caseId: caseId,
            caseFilePath: caseFilePath,
            worldReader: worldReader,
          );
          await validateSteps(
            elseSteps,
            inputs: inputs,
            caseId: caseId,
            caseFilePath: caseFilePath,
            worldReader: worldReader,
          );
        case CockpitTestRetryOperationTemplate(:final steps):
          await validateSteps(
            steps,
            inputs: inputs,
            caseId: caseId,
            caseFilePath: caseFilePath,
            worldReader: worldReader,
          );
        case CockpitTestLoopOperationTemplate(:final steps):
          await validateSteps(
            steps,
            inputs: inputs,
            caseId: caseId,
            caseFilePath: caseFilePath,
            worldReader: worldReader,
          );
        default:
          break;
      }
    }
  }

  for (final plan in selection.plans) {
    final caseFilePaths =
        selection.caseFilePathsByPlan[plan] ?? const <String, String>{};
    for (final node in plan.caseNodes.where((item) => item.selected)) {
      final testCase = node.compiledCase.testCase;
      final caseFilePath = caseFilePaths[node.entryId];
      final worldReader = cockpitCaseWorldFileReader(
        request.layout.workspaceRoot,
        caseFilePath: caseFilePath,
      );
      await validateSteps(
        testCase.setup,
        inputs: node.inputs,
        caseId: testCase.id,
        caseFilePath: caseFilePath,
        worldReader: worldReader,
      );
      await validateSteps(
        testCase.steps,
        inputs: node.inputs,
        caseId: testCase.id,
        caseFilePath: caseFilePath,
        worldReader: worldReader,
      );
      await validateSteps(
        testCase.finallySteps,
        inputs: node.inputs,
        caseId: testCase.id,
        caseFilePath: caseFilePath,
        worldReader: worldReader,
      );
    }
  }
  return diagnostics;
}

Future<({CockpitTestSuite suite, int preShardSelected})?> _applySuiteTagFilters(
  CockpitTestSuite suite, {
  required Set<String> includeTags,
  required Set<String> excludeTags,
  required CockpitSuiteCaseResolver resolver,
}) async {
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

  var preShardSelected = 0;
  for (final entry in suite.cases) {
    final caseTags = switch (entry.source) {
      CockpitTestSuiteInlineCaseSource(:final testCase) => testCase.tags,
      final CockpitTestSuiteFileCaseSource source =>
        (await resolver.resolveFile(source)).testCase.tags,
    };
    final tags = <String>{...entry.tags, ...caseTags};
    final included =
        mergedInclude.isEmpty || tags.intersection(mergedInclude).isNotEmpty;
    if (included && tags.intersection(mergedExclude).isEmpty) {
      preShardSelected += 1;
    }
  }
  if (preShardSelected == 0) {
    return null;
  }
  if (excludeTags.isEmpty && suiteMatchesInclude) {
    return (suite: suite, preShardSelected: preShardSelected);
  }
  return (
    suite: CockpitTestSuite(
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
    ),
    preShardSelected: preShardSelected,
  );
}

final class _CachingSuiteCaseResolver implements CockpitSuiteCaseResolver {
  _CachingSuiteCaseResolver(this._delegate);

  final CockpitSuiteCaseResolver _delegate;
  final Map<String, CockpitCompiledTestCase> _cache =
      <String, CockpitCompiledTestCase>{};

  @override
  Future<CockpitCompiledTestCase> resolveFile(
    CockpitTestSuiteFileCaseSource source,
  ) async {
    final key = '${source.relativePath}\u0000${source.caseId}';
    final cached = _cache[key];
    if (cached != null) return cached;
    final resolved = await _delegate.resolveFile(source);
    _cache[key] = resolved;
    return resolved;
  }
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
    if (fileSystem.link(resolvedPath).existsSync() ||
        FileSystemEntity.isLinkSync(resolvedPath)) {
      throw FormatException(
        'Suite case reference must not be a symbolic link: '
        '${source.relativePath}.',
      );
    }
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
    if (!context.isWithin(realRoot, realPath) ||
        context.relative(resolvedPath, from: workspaceRoot) !=
            context.relative(realPath, from: realRoot)) {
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

String _resolveVerifyPlatform(String? explicit) {
  final normalized = explicit?.trim().toLowerCase();
  if (normalized != null && normalized.isNotEmpty) return normalized;
  if (Platform.isMacOS) return 'macos';
  if (Platform.isLinux) return 'linux';
  if (Platform.isWindows) return 'windows';
  throw FormatException(
    'Unable to infer a default desktop platform on ${Platform.operatingSystem}. '
    'Pass --platform explicitly.',
  );
}

String? _resolveVerifyDevice({
  required String platform,
  required String? explicit,
}) {
  final trimmed = explicit?.trim();
  if (trimmed != null && trimmed.isNotEmpty) return trimmed;
  if (platform == 'macos' || platform == 'linux' || platform == 'windows') {
    return platform;
  }
  return null;
}

String _verifyDeviceLeaseKey(String platform, String deviceId) =>
    'device:${platform.trim().toLowerCase()}:${deviceId.trim()}';

List<CockpitTestReportFormat> _reportFormatsFor(CockpitVerifyRequest request) {
  final configured = request.profile?.reports ?? const <String>[];
  if (configured.isEmpty) {
    return const <CockpitTestReportFormat>[
      CockpitTestReportFormat.json,
      CockpitTestReportFormat.junit,
      CockpitTestReportFormat.html,
      CockpitTestReportFormat.summary,
    ];
  }
  final formats = <CockpitTestReportFormat>{
    for (final name in configured) CockpitTestReportFormat.values.byName(name),
    CockpitTestReportFormat.json,
  };
  return formats.toList(growable: false);
}

String? _resolveWorldAssetFallbackDirectory(
  String worldFile, {
  required String workspaceRoot,
  required String? caseFilePath,
}) {
  final primarySandbox = CockpitWorkspaceFileSandbox(workspaceRoot);
  try {
    final resolved = primarySandbox.resolveFile(worldFile);
    final dir = p.dirname(resolved.path);
    final canonicalWorkspace = p.normalize(
      Directory(workspaceRoot).resolveSymbolicLinksSync(),
    );
    return p.equals(dir, canonicalWorkspace) ? null : dir;
  } on FileSystemException {
    if (caseFilePath == null) return null;
    final caseDir = p.dirname(caseFilePath);
    try {
      final resolved = CockpitWorkspaceFileSandbox(
        caseDir,
      ).resolveFile(worldFile);
      return p.dirname(resolved.path);
    } on FileSystemException {
      return caseDir;
    }
  }
}

Future<CockpitDecodedWorldDocument?> _loadProfileWorld(
  CockpitVerifyRequest request, {
  required CockpitFileSystem fileSystem,
}) async {
  final rawWorld = request.world?.trim();
  if (rawWorld == null || rawWorld.isEmpty) return null;
  final context = fileSystem.pathContext;
  final roots = <String>[
    request.layout.workspaceRoot,
    if (request.layout.projectRoot != request.layout.workspaceRoot)
      request.layout.projectRoot,
  ];
  if (context.isAbsolute(rawWorld)) {
    final normalized = context.normalize(rawWorld);
    for (final root in roots) {
      if (context.isWithin(root, normalized)) {
        final relativePath = p.posix.joinAll(
          context.split(context.relative(normalized, from: root)),
        );
        final sandbox = CockpitWorkspaceFileSandbox(root);
        final resolved = sandbox.resolveFile(relativePath);
        final worldDir = context.dirname(resolved.path);
        final source = sandbox.readString(relativePath);
        return cockpitDecodeWorldWithAssets(
          source,
          path: rawWorld,
          sandbox: sandbox,
          fallbackSandbox: context.equals(worldDir, root)
              ? null
              : CockpitWorkspaceFileSandbox(worldDir),
        );
      }
    }
    final file = fileSystem.file(normalized);
    if (!file.existsSync()) {
      throw FormatException(
        'World "$rawWorld" referenced by profile could not be found.',
      );
    }
    final canonicalPath = context.normalize(
      File(normalized).resolveSymbolicLinksSync(),
    );
    final worldDir = context.dirname(canonicalPath);
    final source = await File(canonicalPath).readAsString();
    return cockpitDecodeWorldWithAssets(
      source,
      path: rawWorld,
      sandbox: CockpitWorkspaceFileSandbox(worldDir),
    );
  }
  final hasExtension = const <String>[
    '.yaml',
    '.yml',
    '.json',
    '.lon',
  ].any((suffix) => rawWorld.toLowerCase().endsWith(suffix));
  final candidates = <String>[
    if (hasExtension || rawWorld.contains('/') || rawWorld.contains(r'\'))
      rawWorld
    else ...<String>[
      for (final ext in const <String>[
        'yaml',
        'yml',
        'json',
        'lon',
      ]) ...<String>[
        'e2e/worlds/$rawWorld.world.$ext',
        'worlds/$rawWorld.world.$ext',
        '${request.layout.shellDirectory}/e2e/worlds/$rawWorld.world.$ext',
        '${request.layout.shellDirectory}/worlds/$rawWorld.world.$ext',
        'e2e/worlds/$rawWorld.$ext',
        'worlds/$rawWorld.$ext',
      ],
    ],
  ];
  for (final root in roots) {
    final sandbox = CockpitWorkspaceFileSandbox(root);
    for (final relativePath in candidates) {
      final fullPath = context.normalize(
        context.joinAll(<String>[root, ...relativePath.split('/')]),
      );
      if (!fileSystem.file(fullPath).existsSync() &&
          !FileSystemEntity.isLinkSync(fullPath)) {
        continue;
      }
      final source = sandbox.readString(relativePath);
      final worldDir = context.dirname(fullPath);
      return cockpitDecodeWorldWithAssets(
        source,
        path: relativePath,
        sandbox: sandbox,
        fallbackSandbox: context.equals(worldDir, root)
            ? null
            : CockpitWorkspaceFileSandbox(worldDir),
      );
    }
  }
  throw FormatException(
    'World "$rawWorld" referenced by profile could not be found.',
  );
}

Future<CockpitVerifyLaunchedSession> _defaultVerifySessionLauncher({
  required CockpitVerifyRequest request,
  required String platform,
  required String deviceId,
  required CockpitDecodedWorldDocument? world,
  required Duration timeout,
}) async {
  if (platform == 'web') {
    return launchCockpitWebVerifySession(
      request: request,
      deviceId: deviceId,
      world: world,
      timeout: timeout,
    );
  }
  final sessionPort = await cockpitAllocateHostPort();
  final launched = await CockpitLaunchRemoteSessionService().launch(
    CockpitLaunchRemoteSessionRequest(
      projectDir: request.layout.workspaceRoot,
      target: request.layout.entrypoint,
      platform: platform,
      deviceId: deviceId,
      sessionPort: sessionPort,
      launchTimeout: timeout,
      world: world?.world,
      worldAssets: world?.assets ?? const <CockpitWorldAssetUpload>[],
    ),
  );
  final handle = launched.sessionHandle;
  final appHandle = CockpitAppHandle.fromRemoteSession(handle);
  final client = CockpitRemoteSessionClient(
    baseUri: handle.baseUri,
    authToken: handle.authToken,
  );
  final status = launched.health;
  final appId = handle.effectivePlatformAppId ?? handle.appId;
  final stopper = CockpitPlatformAppStopper();
  return _buildVerifyLaunchedSession(
    request: request,
    platform: platform,
    deviceId: deviceId,
    handle: handle,
    client: client,
    status: status,
    appId: appId,
    world: world,
    close: () => stopper.stop(appHandle),
    forceAbort: () => stopper.stop(appHandle),
    includeSystemControl: true,
  );
}

/// Launches a Flutter Web verify session backed by a local
/// [CockpitWebRemoteSessionBridgeServer] and tears down both the Flutter
/// process and bridge server on close or startup failure.
Future<CockpitVerifyLaunchedSession> launchCockpitWebVerifySession({
  required CockpitVerifyRequest request,
  required String deviceId,
  required CockpitDecodedWorldDocument? world,
  required Duration timeout,
  CockpitDevelopmentSessionMachineLauncher? machineLauncher,
  CockpitWebRemoteSessionBridgeServer Function({
    required String deviceId,
    required String authToken,
  })?
  bridgeFactory,
  Future<String> Function(List<String> command, {String? workingDirectory})?
  flutterVersionReader,
}) async {
  final deadline = DateTime.now().toUtc().add(timeout);
  final authToken = CockpitSecureTokenGenerator().nextToken();
  final launchId = CockpitSecureTokenGenerator().nextResourceId('v');
  final bridge = bridgeFactory != null
      ? bridgeFactory(deviceId: deviceId, authToken: authToken)
      : CockpitWebRemoteSessionBridgeServer(
          bindHost: '127.0.0.1',
          bindPort: 0,
          authToken: authToken,
          recordingAdapter: cockpitResolveBrowserRecordingAdapter(
            deviceId: deviceId,
          ),
        );
  CockpitRemoteAuthDartDefineFile? authFile;
  CockpitFlutterRunMachineClient? machineClient;
  var bridgeStarted = false;
  var closed = false;

  Future<void> teardown() async {
    if (closed) return;
    closed = true;
    try {
      final activeClient = machineClient;
      if (activeClient != null) {
        final appId = activeClient.currentAppId;
        if (appId != null && appId.isNotEmpty) {
          try {
            await activeClient
                .stop(appId: appId)
                .timeout(const Duration(seconds: 5));
          } on Object {
            // Best-effort graceful stop before terminating the process.
          }
        }
        await activeClient.dispose(terminateProcess: true);
      }
    } finally {
      if (bridgeStarted) {
        await bridge.close();
      }
      await authFile?.delete();
    }
  }

  try {
    await bridge.start();
    bridgeStarted = true;
    authFile = await CockpitRemoteAuthDartDefineFile.create(authToken);
    final flutterCommand = <String>[cockpitFlutterExecutable()];
    final flutterVersion = flutterVersionReader != null
        ? await flutterVersionReader(
            flutterCommand,
            workingDirectory: request.layout.workspaceRoot,
          )
        : await cockpitReadFlutterVersionForCommand(
            flutterCommand,
            workingDirectory: request.layout.workspaceRoot,
          );
    final remaining = deadline.difference(DateTime.now().toUtc());
    if (remaining <= Duration.zero) {
      throw TimeoutException('Web verify session launch timed out.');
    }
    final launcher =
        machineLauncher ?? CockpitDevelopmentSessionMachineLauncher();
    final launched = await launcher.launchWithLifecycle(
      CockpitLaunchDevelopmentMachineSessionRequest(
        projectDir: request.layout.workspaceRoot,
        target: request.layout.entrypoint,
        platform: 'web',
        deviceId: deviceId,
        sessionPort: bridge.baseUri.port,
        hostPort: bridge.baseUri.port,
        launchTimeout: remaining,
        flutterVersion: flutterVersion,
        flutterCommand: flutterCommand,
        launchId: launchId,
        authToken: authToken,
        authTokenDartDefineFile: authFile.path,
        awaitBootstrap: world != null,
      ),
      onMachineClientStarted: (started) => machineClient = started,
    );
    await authFile.delete();
    authFile = null;
    machineClient = launched.machineClient;
    final handle = launched.remoteSessionHandle;
    final client = CockpitRemoteSessionClient(
      baseUri: bridge.baseUri,
      authToken: authToken,
    );
    if (world != null) {
      final bootstrapTimeout = deadline.difference(DateTime.now().toUtc());
      if (bootstrapTimeout <= Duration.zero) {
        throw TimeoutException(
          'Web verify session timed out before world bootstrap.',
        );
      }
      await cockpitBootstrapWorld(
        baseUri: bridge.baseUri,
        authToken: authToken,
        world: world.world,
        assets: world.assets,
        timeout: bootstrapTimeout,
        releaseBootstrap: true,
      );
    }
    while (true) {
      if (await client.ready()) break;
      final exitCode = machineClient?.lastExitCode;
      if (exitCode != null) {
        throw StateError(
          'Flutter Web session exited before /ready (exitCode=$exitCode): '
          '${machineClient?.recentDiagnosticSummary ?? ''}',
        );
      }
      final left = deadline.difference(DateTime.now().toUtc());
      if (left <= Duration.zero) {
        throw TimeoutException(
          'Web verify session did not become ready at ${bridge.baseUri}/ready.',
        );
      }
      const poll = Duration(milliseconds: 200);
      await Future<void>.delayed(left < poll ? left : poll);
    }
    final status = await client.readStatus();
    final appId = handle.effectivePlatformAppId ?? handle.appId;
    return await _buildVerifyLaunchedSession(
      request: request,
      platform: 'web',
      deviceId: deviceId,
      handle: handle,
      client: client,
      status: status,
      appId: appId,
      world: world,
      close: teardown,
      forceAbort: teardown,
      includeSystemControl: false,
      appExitCode: () => machineClient?.lastExitCode,
      stderrOutput: () => machineClient?.recentDiagnosticSummary ?? '',
    );
  } on Object {
    await teardown();
    rethrow;
  }
}

Future<CockpitVerifyLaunchedSession> _buildVerifyLaunchedSession({
  required CockpitVerifyRequest request,
  required String platform,
  required String deviceId,
  required CockpitRemoteSessionHandle handle,
  required CockpitRemoteSessionClient client,
  required CockpitRemoteSessionStatus status,
  required String appId,
  required CockpitDecodedWorldDocument? world,
  required Future<void> Function() close,
  required Future<void> Function() forceAbort,
  required bool includeSystemControl,
  int? Function()? appExitCode,
  String Function()? stderrOutput,
}) async {
  CockpitSystemTestAutomationAdapter? systemAutomation;
  CockpitSystemTestCaptureAdapter? systemCapture;
  CockpitSystemTestRecordingAdapter? systemRecording;
  if (includeSystemControl && appId.trim().isNotEmpty) {
    final systemControl = CockpitSystemControlService();
    final systemActions = CockpitSystemControlActionService(
      systemControlService: systemControl,
    );
    final systemTarget = CockpitSystemTestTarget(
      platform: platform,
      deviceId: deviceId,
      appId: appId,
      targetKind: CockpitTargetKind.flutterApp,
      processId: handle.processId,
    );
    try {
      final profile = (await systemControl.describe(
        CockpitSystemControlDescribeRequest(
          platform: platform,
          deviceId: deviceId,
          appId: appId,
          processId: handle.processId,
        ),
      )).profile;
      final actions = profile.availableActions.toSet();
      systemAutomation = CockpitSystemTestAutomationAdapter(
        target: systemTarget,
        controlService: systemControl,
        actionService: systemActions,
        workspaceRoot: request.layout.workspaceRoot,
      );
      if (actions.contains(CockpitSystemControlAction.captureScreenshot)) {
        systemCapture = CockpitSystemTestCaptureAdapter(
          target: systemTarget,
          actionService: systemActions,
        );
      }
      if (actions.contains(CockpitSystemControlAction.startRecording) &&
          actions.contains(CockpitSystemControlAction.stopRecording)) {
        systemRecording = CockpitSystemTestRecordingAdapter(
          target: systemTarget,
          actionService: systemActions,
        );
      }
    } on Object {
      // Secondary native driver is optional when unavailable on the host.
    }
  }
  return CockpitVerifyLaunchedSession(
    appId: appId,
    processName: appId.isEmpty ? platform : appId,
    appExitCode: appExitCode,
    stderrOutput: stderrOutput,
    session: CockpitWorkerHealthySession(
      sessionId: 'verify_${handle.deviceId}_${handle.hostPort}',
      targetId: _sanitizeProtocolId(
        '${platform}_$deviceId',
        fallback: 'target',
      ),
      deviceResourceId: _verifyDeviceLeaseKey(platform, deviceId),
      resourceId: 'session:${handle.deviceId}:${handle.hostPort}',
      environment: CockpitTestTargetEnvironment.test,
      buildMode: status.buildMode,
      automationAdapter: CockpitRemoteAutomationAdapter(
        client: client,
        workspaceRoot: request.layout.workspaceRoot,
      ),
      captureAdapter: CockpitRemoteCaptureAdapter(client: client),
      recordingAdapter: CockpitRemoteRecordingAdapter(client: client),
      performanceAdapter: status.performanceCapture
          ? CockpitRemotePerformanceAdapter(client: client)
          : null,
      worldAdapter: status.worldTransports.isNotEmpty
          ? CockpitRemoteWorldAdapter(
              client: client,
              sandbox: CockpitWorkspaceFileSandbox(
                world?.sourceRoot ?? request.layout.workspaceRoot,
              ),
              fallbackSandbox: _verifyWorldFallbackSandbox(
                world: world,
                primaryRoot: world?.sourceRoot ?? request.layout.workspaceRoot,
                projectRoot: request.layout.projectRoot,
              ),
              declaredWorld: () async => world?.world,
            )
          : null,
      systemAutomationAdapter: systemAutomation,
      systemCaptureAdapter: systemCapture,
      systemRecordingAdapter: systemRecording,
      healthCheck: () async => await client.ping() && await client.ready(),
      forceAbort: forceAbort,
    ),
    close: close,
  );
}

CockpitWorkspaceFileSandbox? _verifyWorldFallbackSandbox({
  required CockpitDecodedWorldDocument? world,
  required String primaryRoot,
  required String projectRoot,
}) {
  final fallbackRoot =
      world?.fallbackRoot ??
      (!p.equals(projectRoot, primaryRoot) ? projectRoot : null);
  if (fallbackRoot == null || p.equals(fallbackRoot, primaryRoot)) {
    return null;
  }
  return CockpitWorkspaceFileSandbox(fallbackRoot);
}

final class _RecordingPerformanceAdapter implements CockpitPerformanceAdapter {
  _RecordingPerformanceAdapter(this._delegate, this._captured);

  final CockpitPerformanceAdapter _delegate;
  final List<Map<String, Object?>> _captured;

  @override
  Future<CockpitPerformanceCaptureSession> startPerformance(
    CockpitPerformanceCaptureRequest request,
  ) => _delegate.startPerformance(request);

  @override
  Future<CockpitPerformanceReport> stopPerformance() async {
    final report = await _delegate.stopPerformance();
    _captured.add(report.toJson());
    return report;
  }
}

final class _VerifySuiteCancellation implements CockpitSuiteCancellation {
  final Completer<void> _cancelled = Completer<void>();

  @override
  bool get isCancelled => _cancelled.isCompleted;

  @override
  Future<void> get whenCancelled => _cancelled.future;
}

final class _VerifySuiteAttemptExecutor implements CockpitSuiteAttemptExecutor {
  _VerifySuiteAttemptExecutor({
    required this.projectId,
    required this.workspaceId,
    required this.workspaceRoot,
    this.caseFilePathsByEntryId = const <String, String>{},
    required this.sourceRunRoot,
    required this.redactor,
    required this.currentSession,
    required this.relaunchSession,
    required this.capturedPerformanceReports,
    required this.crashCollector,
    required this.crashSummaries,
    required this.onProcessCrash,
  });

  final String projectId;
  final String workspaceId;
  final String workspaceRoot;
  final Map<String, String> caseFilePathsByEntryId;
  final String sourceRunRoot;
  final CockpitWorkerLogRedactor redactor;
  final CockpitVerifyLaunchedSession Function() currentSession;
  final Future<CockpitVerifyLaunchedSession> Function() relaunchSession;
  final List<Map<String, Object?>> capturedPerformanceReports;
  final CockpitCrashEvidenceCollector crashCollector;
  final List<CockpitCrashEvidenceSummary> crashSummaries;
  final void Function() onProcessCrash;
  final List<CockpitArtifactResource> artifacts = <CockpitArtifactResource>[];
  bool _dirtyWorld = false;

  @override
  Future<CockpitTestAttemptReport> execute({
    required CockpitSuitePlanNode node,
    required String runId,
    required String attemptId,
    required int attemptNumber,
    required CockpitSuiteCancellation cancellation,
  }) async {
    final startedAt = DateTime.now().toUtc();
    if (node.kind == CockpitSuitePlanNodeKind.isolation) {
      final isolation =
          node.isolation ?? CockpitTestSuiteIsolation.sharedSession;
      if (isolation == CockpitTestSuiteIsolation.resetAppData) {
        return _attemptErrorReport(
          attemptId: attemptId,
          attemptNumber: attemptNumber,
          startedAt: startedAt,
          targetId: node.targetId ?? currentSession().session.targetId,
          outcome: CockpitRunOutcome.blocked,
          code: 'suiteIsolationUnsupported',
          category: CockpitErrorCategory.unsupported,
          message:
              'resetAppData isolation is not supported in stateless verify.',
          retryable: false,
        );
      }
      if (isolation == CockpitTestSuiteIsolation.restartApp || _dirtyWorld) {
        await relaunchSession();
        _dirtyWorld = false;
      }
      final finishedAt = DateTime.now().toUtc();
      return CockpitTestAttemptReport(
        attemptId: attemptId,
        number: attemptNumber,
        outcome: CockpitRunOutcome.passed,
        startedAt: startedAt,
        finishedAt: finishedAt,
        durationMs: finishedAt.difference(startedAt).inMilliseconds,
        targetId: currentSession().session.targetId,
      );
    }

    final compiled = node.compiledCase;
    final caseFilePath = caseFilePathsByEntryId[node.entryId];
    late final CockpitTestExecutionPlan plan;
    try {
      final bound = CockpitTestVariableBinder(
        worldFileReader: cockpitCaseWorldFileReader(
          workspaceRoot,
          caseFilePath: caseFilePath,
        ),
      ).bind(compiled, inputs: node.inputs);
      plan = await cockpitResolvePlanWorldAssets(
        bound,
        sandbox: CockpitWorkspaceFileSandbox(workspaceRoot),
        fallbackSandbox: caseFilePath == null
            ? null
            : CockpitWorkspaceFileSandbox(p.dirname(caseFilePath)),
      );
    } on Object catch (error) {
      return _attemptErrorReport(
        attemptId: attemptId,
        attemptNumber: attemptNumber,
        startedAt: startedAt,
        targetId: node.targetId ?? currentSession().session.targetId,
        outcome: CockpitRunOutcome.blocked,
        code: CockpitTestErrorCode.validationFailed.name,
        category: CockpitErrorCategory.invalidInput,
        message: redactor.redactText('$error'),
        retryable: false,
      );
    }

    final launched = currentSession();
    final session = launched.session;
    if (!await session.healthCheck()) {
      final exitCode = launched.appExitCode?.call();
      if (exitCode != null && exitCode != 0) {
        onProcessCrash();
        final crash = crashCollector.collectProcessCrash(
          exitCode: exitCode,
          processName: launched.processName ?? session.targetId,
          stderrOutput: launched.stderrOutput == null
              ? null
              : redactor.redactText(launched.stderrOutput!() ?? ''),
        );
        if (crash != null) crashSummaries.add(crash);
      }
      return _attemptErrorReport(
        attemptId: attemptId,
        attemptNumber: attemptNumber,
        startedAt: startedAt,
        targetId: session.targetId,
        outcome: exitCode != null && exitCode != 0
            ? CockpitRunOutcome.internalError
            : CockpitRunOutcome.interrupted,
        code: exitCode != null && exitCode != 0
            ? 'appCrashed'
            : CockpitErrorCode.interrupted,
        category: CockpitErrorCategory.driver,
        message: exitCode != null && exitCode != 0
            ? 'App exited abnormally with code $exitCode.'
            : 'Automation session became unhealthy before executing case.',
        retryable: true,
      );
    }

    final attemptRoot = p.join(
      sourceRunRoot,
      'runs',
      runId,
      'cases',
      cockpitStorageKey(attemptId),
    );
    await Directory(attemptRoot).create(recursive: true);
    final perfAdapter = session.performanceAdapter == null
        ? null
        : _RecordingPerformanceAdapter(
            session.performanceAdapter!,
            capturedPerformanceReports,
          );
    final runner = CockpitCaseRunner(
      automationAdapter: session.automationAdapter,
      captureAdapter: session.captureAdapter,
      recordingAdapter: session.recordingAdapter,
      performanceAdapter: perfAdapter,
      worldAdapter: session.worldAdapter,
      systemAutomationAdapter: session.systemAutomationAdapter,
      systemCaptureAdapter: session.systemCaptureAdapter,
      systemRecordingAdapter: session.systemRecordingAdapter,
      lowerer: session.lowerer,
      secretResolver: const _DenyVerifySecretResolver(),
      safetyPolicy: const CockpitDenySensitiveSafetyPolicy(),
    );
    final result = await runner.run(
      compiled: compiled,
      preparedPlan: plan,
      context: CockpitTestRunContext(
        projectId: projectId,
        workspaceId: workspaceId,
        runId: runId,
        caseId: compiled.testCase.id,
        attemptId: attemptId,
        engineVersion: cockpitVersion,
        authorizationMode: CockpitAuthorizationMode.restricted,
      ),
      targetId: session.targetId,
      targetEnvironment: session.environment,
      targetBuildMode: session.buildMode,
      reportRoot: attemptRoot,
      control: CockpitCaseExecutionControl(forceAbort: session.forceAbort),
    );
    if (result.steps.any(
          (step) =>
              step.stepId == 'residualWorld' &&
              step.status != CockpitTestStepStatus.passed,
        ) ||
        result.primaryError?.code == CockpitTestErrorCode.hardShutdown) {
      _dirtyWorld = true;
    }
    if (result.primaryError != null) {
      final exitCode =
          launched.appExitCode?.call() ??
          (result.primaryError!.details['exitCode'] as int?);
      if (exitCode != null && exitCode != 0) {
        onProcessCrash();
        final crash = crashCollector.collectProcessCrash(
          exitCode: exitCode,
          processName: launched.processName ?? session.targetId,
          stderrOutput: launched.stderrOutput == null
              ? redactor.redactText(result.primaryError!.message)
              : redactor.redactText(launched.stderrOutput!() ?? ''),
          timestamp: result.finishedAt,
        );
        if (crash != null) crashSummaries.add(crash);
      }
    }
    final localArtifacts = result.bundlePath == null
        ? const <CockpitArtifactResource>[]
        : await _collectLocalAttemptArtifacts(
            workspaceId: workspaceId,
            runId: runId,
            attemptId: attemptId,
            bundleRoot: result.bundlePath!,
            sourceRunRoot: sourceRunRoot,
          );
    artifacts.addAll(localArtifacts);
    final finishedAt = result.finishedAt.isBefore(result.startedAt)
        ? result.startedAt
        : result.finishedAt;
    return CockpitTestAttemptReport(
      attemptId: attemptId,
      number: attemptNumber,
      outcome: _mapTestOutcome(result.outcome),
      stability: result.stability,
      startedAt: result.startedAt,
      finishedAt: finishedAt,
      durationMs: result.durationMs < 0 ? 0 : result.durationMs,
      targetId: result.targetId,
      failure: result.primaryError == null
          ? null
          : CockpitFailure(
              primary: cockpitMapTestErrorToApiError(
                result.primaryError!,
                redactor,
              ),
              warnings: <CockpitApiWarning>[
                for (final warning in result.cleanupErrors)
                  CockpitApiWarning(
                    stage: CockpitWarningStage.cleanup,
                    error: cockpitMapTestErrorToApiError(warning, redactor),
                  ),
              ],
            ),
      artifacts: localArtifacts.map((item) => item.reference),
    );
  }
}

final class _DenyVerifySecretResolver implements CockpitTestSecretResolver {
  const _DenyVerifySecretResolver();

  @override
  Future<String> resolve(String reference) async {
    throw const FormatException(
      'Secret references require cockpitd runtime authorization.',
    );
  }
}

Future<List<CockpitArtifactResource>> _collectLocalAttemptArtifacts({
  required String workspaceId,
  required String runId,
  required String attemptId,
  required String bundleRoot,
  required String sourceRunRoot,
}) async {
  final dir = Directory(bundleRoot);
  if (!await dir.exists()) return const <CockpitArtifactResource>[];
  final now = DateTime.now().toUtc();
  final resources = <CockpitArtifactResource>[];
  var index = 0;
  await for (final entity in dir.list(recursive: true, followLinks: false)) {
    final type = await FileSystemEntity.type(entity.path, followLinks: false);
    if (type != FileSystemEntityType.file) continue;
    final file = File(entity.path);
    final relativePath = p
        .relative(file.path, from: sourceRunRoot)
        .replaceAll('\\', '/');
    final fileName = p.basename(file.path);
    final ext = p.extension(fileName).toLowerCase();
    final digest = (await sha256.bind(file.openRead()).first).toString();
    final sizeBytes = await file.length();
    final artifactId = 'art_${cockpitStorageKey(attemptId)}_${index++}';
    resources.add(
      CockpitArtifactResource(
        artifactId: artifactId,
        workspaceId: workspaceId,
        runId: runId,
        attemptId: attemptId,
        kind: fileName == 'manifest.json'
            ? 'attempt.manifest'
            : 'attempt.evidence',
        relativePath: relativePath,
        mediaType: switch (ext) {
          '.json' => 'application/json',
          '.png' => 'image/png',
          '.jpg' || '.jpeg' => 'image/jpeg',
          '.webp' => 'image/webp',
          '.mp4' => 'video/mp4',
          '.txt' || '.log' => 'text/plain',
          _ => 'application/octet-stream',
        },
        sizeBytes: sizeBytes,
        sha256: digest,
        createdAt: now,
        downloadUrl: '/api/v2/runs/$runId/artifacts/$artifactId',
      ),
    );
  }
  return resources;
}

CockpitRunOutcome _mapTestOutcome(CockpitTestOutcome outcome) =>
    switch (outcome) {
      CockpitTestOutcome.passed => CockpitRunOutcome.passed,
      CockpitTestOutcome.failed => CockpitRunOutcome.failed,
      CockpitTestOutcome.blocked => CockpitRunOutcome.blocked,
      CockpitTestOutcome.skipped => CockpitRunOutcome.skipped,
      CockpitTestOutcome.cancelled => CockpitRunOutcome.cancelled,
      CockpitTestOutcome.interrupted => CockpitRunOutcome.interrupted,
      CockpitTestOutcome.internalError => CockpitRunOutcome.internalError,
    };

CockpitTestAttemptReport _attemptErrorReport({
  required String attemptId,
  required int attemptNumber,
  required DateTime startedAt,
  required String targetId,
  required CockpitRunOutcome outcome,
  required String code,
  required CockpitErrorCategory category,
  required String message,
  required bool retryable,
}) {
  final finishedAt = DateTime.now().toUtc();
  return CockpitTestAttemptReport(
    attemptId: attemptId,
    number: attemptNumber,
    outcome: outcome,
    startedAt: startedAt,
    finishedAt: finishedAt.isBefore(startedAt) ? startedAt : finishedAt,
    durationMs: finishedAt
        .difference(startedAt)
        .inMilliseconds
        .clamp(0, 1 << 30),
    targetId: targetId,
    failure: CockpitFailure(
      primary: CockpitApiError(
        code: code,
        category: category,
        message: message,
        retryable: retryable,
        responsibleLayer: CockpitResponsibleLayer.worker,
      ),
    ),
  );
}

CockpitTestSuiteReport _combineSuiteReports({
  required String projectId,
  required String workspaceId,
  required String suiteId,
  required List<CockpitTestSuiteReport> reports,
  required CockpitTestReportShard? shard,
  required List<CockpitTestReportFormat> formats,
  required Map<String, Object?> environment,
}) {
  final cases = <CockpitTestCaseReport>[
    for (final report in reports) ...report.cases,
  ];
  final earliest = reports
      .map((item) => item.startedAt)
      .reduce((a, b) => a.isBefore(b) ? a : b);
  final latest = reports
      .map((item) => item.finishedAt)
      .reduce((a, b) => a.isAfter(b) ? a : b);
  final outcome =
      <CockpitRunOutcome>[
        CockpitRunOutcome.internalError,
        CockpitRunOutcome.interrupted,
        CockpitRunOutcome.cancelled,
        CockpitRunOutcome.failed,
        CockpitRunOutcome.blocked,
      ].firstWhere(
        (candidate) => reports.any((report) => report.outcome == candidate),
        orElse: () => CockpitRunOutcome.passed,
      );
  final combinedSuite = CockpitTestSuite(
    id: suiteId,
    cases: <CockpitTestSuiteEntry>[
      for (final report in reports)
        for (final entry in report.cases)
          CockpitTestSuiteEntry(
            id: entry.entryId,
            source: CockpitTestSuiteInlineCaseSource(
              testCase: entry.definition,
            ),
          ),
    ],
    report: CockpitTestSuiteReportPolicy(formats: formats),
  );
  final sourceSha = sha256
      .convert(
        utf8.encode(
          (reports.map((r) => r.sourceSha256).toList()..sort()).join(','),
        ),
      )
      .toString();
  final failure = reports
      .map((r) => r.failure)
      .whereType<CockpitFailure>()
      .firstOrNull;
  return CockpitTestSuiteReport(
    projectId: projectId,
    workspaceId: workspaceId,
    runId: 'verify_${earliest.microsecondsSinceEpoch}',
    suiteId: suiteId,
    definition: combinedSuite,
    sourceSha256: sourceSha,
    outcome: outcome,
    stability: reports.any((r) => r.stability == CockpitRunStability.flaky)
        ? CockpitRunStability.flaky
        : CockpitRunStability.stable,
    startedAt: earliest,
    finishedAt: latest,
    durationMs: latest.difference(earliest).inMilliseconds,
    execution: combinedSuite.execution,
    reportPolicy: combinedSuite.report,
    shard: shard,
    failure: failure,
    environment: environment,
    cases: cases,
  );
}

CockpitTestSuiteReport _buildLaunchFailureReport({
  required CockpitVerifyRequest request,
  required String projectId,
  required String workspaceId,
  required String suiteId,
  required DateTime startedAt,
  required String platform,
  required String deviceId,
  required CockpitApiError error,
  List<CockpitCompiledTestSuite> compiledSuites =
      const <CockpitCompiledTestSuite>[],
}) {
  final now = DateTime.now().toUtc();
  final reportPolicy = CockpitTestSuiteReportPolicy(
    formats: _reportFormatsFor(request),
  );
  final CockpitTestSuite suite;
  if (compiledSuites.length == 1) {
    final single = compiledSuites.single.suite;
    suite = CockpitTestSuite(
      id: single.id,
      name: single.name,
      description: single.description,
      tags: single.tags,
      cases: single.cases,
      fixtures: single.fixtures,
      matrix: single.matrix,
      execution: single.execution,
      report: reportPolicy,
      includeTags: single.includeTags,
      excludeTags: single.excludeTags,
      extensions: single.extensions,
    );
  } else {
    final entries = <CockpitTestSuiteEntry>[];
    final seenIds = <String>{};
    for (final compiled in compiledSuites) {
      for (final entry in compiled.suite.cases) {
        if (entries.length >= 10000) break;
        final id = seenIds.add(entry.id)
            ? entry.id
            : _sanitizeProtocolId(
                '${compiled.suite.id}_${entry.id}_${entries.length}',
                fallback: 'case_${entries.length}',
              );
        seenIds.add(id);
        entries.add(
          CockpitTestSuiteEntry(id: id, source: entry.source, tags: entry.tags),
        );
      }
    }
    if (entries.isEmpty) {
      entries.add(
        CockpitTestSuiteEntry(
          id: 'session_launch',
          source: CockpitTestSuiteInlineCaseSource(
            testCase: CockpitTestCase.fromJson(const <String, Object?>{
              'schemaVersion': 'cockpit.test/v2',
              'kind': 'case',
              'id': 'session_launch',
              'name': 'Session launch',
              'target': <String, Object?>{
                'platform': 'flutter',
                'targetKind': 'flutterApp',
                'plane': 'semantic',
              },
              'steps': <Object?>[
                <String, Object?>{
                  'stepId': 'launch',
                  'action': <String, Object?>{'type': 'waitForUiIdle'},
                },
              ],
            }),
          ),
        ),
      );
    }
    suite = CockpitTestSuite(id: suiteId, cases: entries, report: reportPolicy);
  }
  return CockpitTestSuiteReport(
    projectId: projectId,
    workspaceId: workspaceId,
    runId: 'verify_${startedAt.microsecondsSinceEpoch}',
    suiteId: suiteId,
    definition: suite,
    sourceSha256: sha256.convert(utf8.encode(suiteId)).toString(),
    outcome:
        error.category == CockpitErrorCategory.environment ||
            error.category == CockpitErrorCategory.unsupported
        ? CockpitRunOutcome.blocked
        : CockpitRunOutcome.internalError,
    stability: CockpitRunStability.stable,
    startedAt: startedAt,
    finishedAt: now,
    durationMs: now.difference(startedAt).inMilliseconds,
    execution: suite.execution,
    reportPolicy: suite.report,
    shard: request.shard == null
        ? null
        : CockpitTestReportShard(
            index: request.shard!.index,
            total: request.shard!.total,
          ),
    failure: CockpitFailure(primary: error),
    environment: _verifyEnvironment(
      request,
      platform: platform,
      deviceId: deviceId,
    ),
    cases: const <CockpitTestCaseReport>[],
  );
}

Map<String, Object?> _verifyEnvironment(
  CockpitVerifyRequest request, {
  String? platform,
  String? deviceId,
  String? appId,
}) => <String, Object?>{
  'executionMode': 'statelessExecution',
  'platform': ?platform,
  'device': ?deviceId,
  if (request.world != null) 'world': request.world,
  if (appId != null && appId.isNotEmpty) 'appId': appId,
};

Map<String, int> _countsFromReport(CockpitTestSuiteReport report) =>
    <String, int>{
      for (final entry in report.counts.toJson().entries)
        entry.key: entry.value! as int,
    };

void _recordWrittenReportPaths(
  Map<String, String> target,
  CockpitSuiteReportFiles written,
) {
  for (final entry in written.paths.entries) {
    target[entry.key.name] = entry.value;
  }
  target['manifest'] = written.manifestPath;
  if (written.handoffLonPath != null) {
    target['handoffLon'] = written.handoffLonPath!;
  }
  if (written.handoffJsonPath != null) {
    target['handoffJson'] = written.handoffJsonPath!;
  }
}

Future<void> _appendPlatformCrashes({
  required CockpitCrashEvidenceCollector collector,
  required List<CockpitCrashEvidenceSummary> target,
  required String platform,
  required String deviceId,
  String? appIdentifier,
  required DateTime since,
  required bool forceProbe,
}) async {
  if (!forceProbe && platform != 'macos' && platform != 'ios') return;
  try {
    target.addAll(
      await collector.collectPlatformCrashSummaries(
        platform: platform,
        appIdentifier: appIdentifier,
        deviceId: deviceId,
        since: since,
      ),
    );
  } on Object {
    // Platform crash collection is best-effort evidence.
  }
}

bool _isBlockedLaunchError(Object error) {
  if (error is FormatException || error is ArgumentError) return true;
  if (error is CockpitApplicationServiceException) {
    return const <String>{
      'unsupportedPlatform',
      'unsupportedAutomationPlatform',
      'androidDeviceUnresponsive',
      'androidDeviceOffline',
      'deviceBusy',
    }.contains(error.code);
  }
  return false;
}

int? _extractLaunchExitCode(Object error) {
  if (error is CockpitApplicationServiceException) {
    final raw = error.details['exitCode'] ?? error.details['processExitCode'];
    if (raw is int) return raw;
  }
  return null;
}

int _verifyExitCode(
  CockpitRunOutcome outcome, {
  required bool sawProcessCrash,
  required bool hasBudgetFailure,
}) {
  if (hasBudgetFailure) {
    return outcome == CockpitRunOutcome.interrupted ||
            outcome == CockpitRunOutcome.internalError ||
            outcome == CockpitRunOutcome.cancelled
        ? cockpitVerifyInfrastructureExitCode
        : cockpitVerifyFailedExitCode;
  }
  if (sawProcessCrash && outcome != CockpitRunOutcome.failed) {
    return cockpitVerifyInfrastructureExitCode;
  }
  return switch (outcome) {
    CockpitRunOutcome.passed => cockpitVerifyPassedExitCode,
    CockpitRunOutcome.failed => cockpitVerifyFailedExitCode,
    CockpitRunOutcome.blocked => cockpitVerifyBlockedExitCode,
    CockpitRunOutcome.skipped => cockpitVerifyPassedExitCode,
    CockpitRunOutcome.cancelled ||
    CockpitRunOutcome.interrupted ||
    CockpitRunOutcome.internalError => cockpitVerifyInfrastructureExitCode,
  };
}
