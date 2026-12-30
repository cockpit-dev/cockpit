import 'dart:io';

import 'package:args/command_runner.dart';

import '../application/cockpit_application_service_exception.dart';
import '../foundation/cockpit_locked_json_store.dart';
import '../foundation/cockpit_version.dart';
import '../supervisor/cockpit_daemon_client.dart';
import '../supervisor/cockpit_supervisor_api_client.dart';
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
    CockpitReportMergeHandler? reportMergeHandler,
    List<CockpitDoctorProbe>? doctorProbes,
  }) : runtime = runtime ?? CockpitCliRuntime(),
       _runner = CommandRunner<int>(
         'cockpit',
         'Authenticated Cockpit development and E2E client.',
       ) {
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
      ..addCommand(CockpitRecordCommand(this.runtime))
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
    if (arguments.contains('--version')) {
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
