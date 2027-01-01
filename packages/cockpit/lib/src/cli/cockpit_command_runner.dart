import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;

import '../application/cockpit_application_service_exception.dart';
import '../config/cockpit_project_config.dart';
import '../foundation/cockpit_locked_json_store.dart';
import '../foundation/cockpit_version.dart';
import '../supervisor/cockpit_daemon_client.dart';
import '../supervisor/cockpit_supervisor_api_client.dart';
import '../worker/cockpit_worker_logger.dart';
import 'cockpit_cli_output.dart';
import 'cockpit_cli_runtime.dart';
import 'cockpit_update_service.dart';
import 'commands/daemon_commands.dart';
import 'commands/dev_commands.dart';
import 'commands/doctor_command.dart';
import 'commands/explain_command.dart';
import 'commands/init_command.dart';
import 'commands/perf_command.dart';
import 'commands/record_commands.dart';
import 'commands/report_command.dart';
import 'commands/resource_commands.dart';
import 'commands/session_commands.dart';
import 'commands/skill_command.dart';
import 'commands/run_commands.dart';
import 'commands/serve_mcp_command.dart';
import 'commands/update_command.dart';
import 'commands/verify_command.dart';

export 'cockpit_cli_runtime.dart'
    show
        cockpitDataExitCode,
        cockpitNoInputExitCode,
        cockpitPermissionExitCode,
        cockpitSuccessExitCode,
        cockpitTemporaryExitCode,
        cockpitUnavailableExitCode,
        cockpitUsageExitCode;

final class CockpitCommandRunner {
  CockpitCommandRunner({
    CockpitCliRuntime? runtime,
    CockpitUpdateService? updateService,
    CockpitVerifyExecutor? verifyExecutor,
    CockpitRecordExportVerifier? recordExportVerifier,
    CockpitReportMergeHandler? reportMergeHandler,
    List<CockpitDoctorProbe>? doctorProbes,
  }) : runtime = runtime ?? CockpitCliRuntime(),
       _runner = CommandRunner<int>(
         'cockpit',
         'Authenticated Cockpit development and E2E client.',
       ) {
    final effectiveVerifyExecutor =
        verifyExecutor ?? defaultCockpitVerifyExecutor;
    final effectiveRecordVerifier =
        recordExportVerifier ??
        (CockpitRecordVerificationInput input) => _runRecordReplayVerification(
          this.runtime,
          input,
          verifyExecutor: effectiveVerifyExecutor,
        );
    _runner.argParser.addFlag(
      'version',
      negatable: false,
      help: 'Print the Cockpit package version.',
    );
    _runner
      ..addCommand(cockpitUpdateCommand(this.runtime, service: updateService))
      ..addCommand(CockpitDaemonCommand(this.runtime))
      ..addCommand(CockpitDevCommand(this.runtime))
      ..addCommand(CockpitPerfCommand(this.runtime))
      ..addCommand(
        CockpitRecordCommand(
          this.runtime,
          exportVerifier: effectiveRecordVerifier,
        ),
      )
      ..addCommand(cockpitExplainCommand(this.runtime))
      ..addCommand(CockpitOpCommand(this.runtime))
      ..addCommand(CockpitSessionCommand(this.runtime))
      ..addCommand(cockpitSkillCommand(this.runtime))
      ..addCommand(CockpitServerCommand(this.runtime))
      ..addCommand(CockpitRootCommand(this.runtime))
      ..addCommand(CockpitWorkspaceCommand(this.runtime))
      ..addCommand(CockpitTargetCommand(this.runtime))
      ..addCommand(CockpitCaseCommand(this.runtime))
      ..addCommand(CockpitSuiteCommand(this.runtime))
      ..addCommand(CockpitRunCommand(this.runtime))
      ..addCommand(CockpitArtifactCommand(this.runtime))
      ..addCommand(cockpitInitCommand(this.runtime))
      ..addCommand(cockpitDoctorCommand(this.runtime, probes: doctorProbes))
      ..addCommand(cockpitVerifyCommand(this.runtime, executor: verifyExecutor))
      ..addCommand(
        CockpitReportCommand(this.runtime, mergeHandler: reportMergeHandler),
      );
    _runner.addCommand(CockpitServeMcpCommand());
  }

  final CockpitCliRuntime runtime;
  final CommandRunner<int> _runner;

  String get usage => _runner.usage;

  Map<String, Command<int>> get commands => _runner.commands;

  Future<int> run(List<String> arguments) async {
    if (arguments.isNotEmpty && arguments.first == '--version') {
      if (arguments.length != 1) {
        runtime.error(
          code: 'usage',
          message: '--version cannot be combined with commands or options.',
        );
        return cockpitUsageExitCode;
      }
      runtime.stdoutSink.writeln('cockpit $cockpitVersion');
      return cockpitSuccessExitCode;
    }
    runtime.configureOutput(
      command: _commandPath(arguments),
      selection: CockpitCliOutputSelection.fromRawArguments(arguments),
    );
    try {
      return await _runner.run(arguments) ?? cockpitSuccessExitCode;
    } on Object catch (error) {
      return reportFailure(error);
    }
  }

  /// Reports [error] through the CLI error channel and returns its exit code.
  ///
  /// Every failure surface keeps the underlying cause: operating-system error
  /// text, format offsets, and unexpected error types all reach the envelope
  /// instead of a generic placeholder.
  int reportFailure(Object error) {
    switch (error) {
      case UsageException _:
        runtime.error(code: 'usage', message: error.message);
        return cockpitUsageExitCode;
      case CockpitSupervisorClientException _:
        final api = error.apiError;
        runtime.error(
          code: error.code,
          message: error.message,
          retryable: api?.retryable ?? false,
          category: api?.category.name,
          responsibleLayer: api?.responsibleLayer.name,
          details: api?.redactedDetails ?? const <String, Object?>{},
        );
        return api == null
            ? _clientExitCode(error.code)
            : cockpitExitCodeFor(api);
      case CockpitDaemonException _:
        runtime.error(code: error.code, message: error.message);
        return cockpitUnavailableExitCode;
      case CockpitApplicationServiceException _:
        final temporary = error.code == 'remoteUnavailable';
        runtime.error(
          code: error.code,
          message: error.message,
          retryable: temporary,
          details: error.details,
        );
        return temporary ? cockpitTemporaryExitCode : cockpitDataExitCode;
      case CockpitCliTimeoutException _:
        runtime.error(
          code: 'timeout',
          message: error.toString(),
          retryable: true,
        );
        return cockpitTemporaryExitCode;
      case FileSystemException _:
        runtime.error(
          code: 'fileSystemError',
          message:
              '${error.message}'
              '${error.osError == null ? '' : ': ${error.osError!.message} (errno ${error.osError!.errorCode})'}',
          details: <String, Object?>{
            'path': ?error.path,
            if (error.osError case final osError?)
              'osError': '${osError.message} (errno ${osError.errorCode})',
          },
        );
        return cockpitNoInputExitCode;
      case CockpitStorageException _:
        runtime.error(
          code: error.code,
          message: 'Cockpit state is unreadable: ${error.diagnostic}',
          details: <String, Object?>{'path': error.path},
        );
        return cockpitNoInputExitCode;
      case FormatException _:
        runtime.error(
          code: 'invalidInput',
          message: error.offset == null
              ? error.message
              : '${error.message} (at offset ${error.offset})',
        );
        return cockpitDataExitCode;
      case ArgumentError _:
        runtime.error(
          code: 'invalidArgument',
          message: error.message?.toString() ?? error.toString(),
        );
        return cockpitDataExitCode;
      default:
        runtime.error(
          code: 'internalError',
          message:
              'Cockpit client failed unexpectedly: '
              '${error.runtimeType}: $error',
        );
        return cockpitUnavailableExitCode;
    }
  }
}

String _commandPath(List<String> arguments) {
  final commands = arguments
      .takeWhile((argument) => !argument.startsWith('-'))
      .take(2)
      .toList(growable: false);
  return commands.isEmpty ? 'cockpit' : commands.join('.');
}

int _clientExitCode(String code) => switch (code) {
  'workspaceNotFound' || 'caseNotFound' => cockpitNoInputExitCode,
  'transportFailed' || 'serverIdentityMismatch' => cockpitUnavailableExitCode,
  _ => cockpitDataExitCode,
};

Future<CockpitRecordVerificationOutcome> _runRecordReplayVerification(
  CockpitCliRuntime runtime,
  CockpitRecordVerificationInput input, {
  required CockpitVerifyExecutor verifyExecutor,
}) async {
  Directory? tempDir;
  try {
    String? casePath = input.casePath;
    String? worldPath = input.worldPath;
    if (casePath == null) {
      tempDir = await Directory.systemTemp.createTemp('cockpit-record-verify-');
      casePath = p.join(tempDir.path, 'recorded.case.yaml');
      await File(casePath).writeAsString(input.caseYaml, flush: true);
      if (input.worldYaml != null) {
        final relWorld = input.expectedRelativeWorldPath ?? 'world.yaml';
        worldPath = p.normalize(p.join(tempDir.path, relWorld));
        if (!p.isWithin(tempDir.path, worldPath)) {
          throw FormatException(
            'Expected relative world path inside temporary directory, got '
            '"$relWorld".',
          );
        }
        final worldFile = File(worldPath);
        await worldFile.parent.create(recursive: true);
        await worldFile.writeAsString(input.worldYaml!, flush: true);
      }
    }

    final resolved = const CockpitProjectLayoutResolver().resolve(
      startDirectory: runtime.workingDirectory,
    );
    String? platform;
    String? device;
    try {
      final store = await runtime.sessionHandleStore();
      final active = await store.activeForPath(
        checkoutIdentity: (await runtime.checkoutIdentity()).value,
        path: await runtime.canonicalWorkingDirectory(),
      );
      platform = active?.platform;
      device = active?.deviceId;
    } on Object {
      // Fall back to the host default platform/device when no session is bound.
    }
    platform ??= Platform.isMacOS
        ? 'macos'
        : Platform.isWindows
        ? 'windows'
        : 'linux';
    device ??= platform;

    final result = await verifyExecutor(
      CockpitVerifyRequest(
        layout: resolved.layout,
        config: resolved.config,
        profileName: null,
        profile: null,
        suitePaths: const <String>[],
        casePaths: <String>[casePath],
        platform: platform,
        device: device,
        world: worldPath,
        worldFromCli: worldPath != null,
        tags: const <String>[],
        excludeTags: const <String>[],
        shard: null,
        waitDevice: false,
        isolated: false,
        outputDirectory: null,
        githubSummary: false,
        preflight: false,
        redactor: CockpitWorkerLogRedactor(),
        timeout: runtime.remainingTimeout,
        registeredSecretEnvNames: const <String>[],
      ),
    );
    return CockpitRecordVerificationOutcome(
      passed: result.exitCode == cockpitVerifyPassedExitCode,
      message: result.summary,
    );
  } finally {
    if (tempDir != null && await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  }
}
