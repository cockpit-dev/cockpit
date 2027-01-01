import 'dart:convert';
import 'dart:io';

import 'package:file/file.dart' as fs;
import 'package:path/path.dart' as p;

import '../../config/cockpit_project_config.dart';
import '../../foundation/cockpit_home.dart';
import '../../infrastructure/cockpit_file_system.dart';
import '../../infrastructure/cockpit_sdk_environment.dart';
import '../../supervisor/cockpit_daemon_discovery.dart';
import '../cockpit_cli_runtime.dart';
import '../cockpit_flutter_bridge_shell_inspector.dart';

const int _maximumScannedLibFiles = 4096;
const int _maximumLibFileBytes = 2 * 1024 * 1024;
final RegExp _flutterCockpitImport = RegExp(
  r'''^\s*(?:import|export)\s+['"]package:flutter_cockpit/''',
  multiLine: true,
);

enum CockpitDoctorStatus { ok, warning, error, skipped }

final class CockpitDoctorCheck {
  CockpitDoctorCheck({
    required this.id,
    required this.name,
    required this.status,
    required this.required,
    required this.message,
    Map<String, Object?> details = const <String, Object?>{},
    this.remediation,
  }) : details = Map<String, Object?>.unmodifiable(details);

  final String id;
  final String name;
  final CockpitDoctorStatus status;
  final bool required;
  final String message;
  final Map<String, Object?> details;
  final String? remediation;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'status': status.name,
    'required': required,
    'message': message,
    if (details.isNotEmpty) 'details': details,
    'remediation': ?remediation,
  };
}

final class CockpitDoctorContext {
  const CockpitDoctorContext({
    required this.projectRoot,
    required this.environment,
    required this.isMacOS,
    required this.isWindows,
    required this.fileSystem,
    this.layout,
    this.config,
    this.configError,
  });

  final String projectRoot;
  final Map<String, String> environment;
  final bool isMacOS;
  final bool isWindows;
  final CockpitFileSystem fileSystem;
  final CockpitProjectLayout? layout;
  final CockpitProjectConfig? config;
  final String? configError;
}

typedef CockpitDoctorProbe =
    Future<CockpitDoctorCheck> Function(CockpitDoctorContext context);

typedef CockpitDoctorProcessRunner =
    Future<ProcessResult> Function(
      String executable,
      List<String> arguments, {
      Map<String, String>? environment,
    });

CockpitLeafCommand cockpitDoctorCommand(
  CockpitCliRuntime runtime, {
  List<CockpitDoctorProbe>? probes,
  CockpitFileSystem fileSystem = const LocalCockpitFileSystem(),
  CockpitDoctorProcessRunner? processRunner,
  Map<String, String>? environment,
  bool? isMacOS,
  bool? isWindows,
}) => CockpitLeafCommand(
  runtime: runtime,
  name: 'doctor',
  description:
      'Diagnose SDKs, platform tools, isolated shell, config, daemon, and CLI/MCP readiness.',
  example: 'cockpit doctor --view full',
  configure: (parser) => parser.addOption(
    'dir',
    help:
        'Flutter project directory to inspect; defaults to current directory.',
  ),
  action: (arguments) async {
    final env = environment ?? Platform.environment;
    final macOS = isMacOS ?? Platform.isMacOS;
    final windows = isWindows ?? Platform.isWindows;
    final runner = processRunner ?? _defaultProcessRunner;
    final pathContext = fileSystem.pathContext;
    final rawDir = arguments.option('dir');
    final resolvedDir = rawDir == null
        ? runtime.workingDirectory
        : pathContext.isAbsolute(rawDir)
        ? rawDir
        : pathContext.join(runtime.workingDirectory, rawDir);
    final projectRoot = pathContext.normalize(
      pathContext.absolute(resolvedDir),
    );

    CockpitProjectLayout? layout;
    CockpitProjectConfig? config;
    String? configError;
    try {
      final resolved = CockpitProjectLayoutResolver(
        fileSystem: fileSystem,
      ).resolve(startDirectory: projectRoot);
      layout = resolved.layout;
      config = resolved.config;
    } on Object catch (error) {
      configError = '$error';
    }

    final context = CockpitDoctorContext(
      projectRoot: projectRoot,
      environment: env,
      isMacOS: macOS,
      isWindows: windows,
      fileSystem: fileSystem,
      layout: layout,
      config: config,
      configError: configError,
    );

    final activeProbes =
        probes ?? defaultCockpitDoctorProbes(processRunner: runner);
    final checks = <CockpitDoctorCheck>[];
    for (final probe in activeProbes) {
      checks.add(await probe(context));
    }

    final hasRequiredFailure = checks.any(
      (check) => check.required && check.status == CockpitDoctorStatus.error,
    );
    final warningCount = checks
        .where((check) => check.status == CockpitDoctorStatus.warning)
        .length;
    final errorCount = checks
        .where((check) => check.status == CockpitDoctorStatus.error)
        .length;

    await runtime.success(<String, Object?>{
      'healthy': !hasRequiredFailure,
      'projectRoot': projectRoot,
      if (layout != null) 'layoutMode': layout.mode.name,
      'summary': <String, int>{
        'total': checks.length,
        'passed': checks
            .where((c) => c.status == CockpitDoctorStatus.ok)
            .length,
        'warnings': warningCount,
        'errors': errorCount,
        'skipped': checks
            .where((c) => c.status == CockpitDoctorStatus.skipped)
            .length,
      },
      'checks': checks.map((check) => check.toJson()).toList(growable: false),
    });
    return hasRequiredFailure
        ? cockpitUnavailableExitCode
        : cockpitSuccessExitCode;
  },
);

List<CockpitDoctorProbe> defaultCockpitDoctorProbes({
  CockpitDoctorProcessRunner processRunner = _defaultProcessRunner,
}) => <CockpitDoctorProbe>[
  (context) => _probeSdk(
    context,
    id: 'dart_sdk',
    name: 'Dart SDK',
    executable: CockpitSdkEnvironment.current(
      environment: context.environment,
      isWindows: context.isWindows,
    ).dartExecutable,
    remediation: 'Install Dart >=3.8.0 or set DART_ROOT / FLUTTER_ROOT.',
    processRunner: processRunner,
  ),
  (context) => _probeSdk(
    context,
    id: 'flutter_sdk',
    name: 'Flutter SDK',
    executable: CockpitSdkEnvironment.current(
      environment: context.environment,
      isWindows: context.isWindows,
    ).flutterExecutable,
    remediation: 'Install Flutter >=3.32.0 or set FLUTTER_ROOT.',
    processRunner: processRunner,
  ),
  (context) => _probePlatformTools(context, processRunner: processRunner),
  _probeIsolatedShell,
  _probeProjectConfig,
  _probeDaemon,
  (context) => _probeCliMcpReadiness(context, processRunner: processRunner),
];

Future<ProcessResult> _defaultProcessRunner(
  String executable,
  List<String> arguments, {
  Map<String, String>? environment,
}) => Process.run(executable, arguments, environment: environment);

Future<CockpitDoctorCheck> _probeSdk(
  CockpitDoctorContext context, {
  required String id,
  required String name,
  required String executable,
  required String remediation,
  required CockpitDoctorProcessRunner processRunner,
}) async {
  try {
    final result = await processRunner(executable, const <String>[
      '--version',
    ], environment: context.environment);
    if (result.exitCode != 0) {
      return CockpitDoctorCheck(
        id: id,
        name: name,
        status: CockpitDoctorStatus.error,
        required: true,
        message: '$executable exited with code ${result.exitCode}.',
        remediation: remediation,
      );
    }
    final line = _firstNonEmptyLine('${result.stdout}\n${result.stderr}');
    return CockpitDoctorCheck(
      id: id,
      name: name,
      status: CockpitDoctorStatus.ok,
      required: true,
      message: line ?? '$executable is available.',
      details: <String, Object?>{'executable': executable},
    );
  } on ProcessException catch (error) {
    return CockpitDoctorCheck(
      id: id,
      name: name,
      status: CockpitDoctorStatus.error,
      required: true,
      message: 'Failed to execute $executable: ${error.message}',
      remediation: remediation,
    );
  }
}

Future<CockpitDoctorCheck> _probePlatformTools(
  CockpitDoctorContext context, {
  required CockpitDoctorProcessRunner processRunner,
}) async {
  final details = <String, Object?>{};
  final issues = <String>[];
  final remediations = <String>[];

  if (context.isMacOS) {
    final xcode = await _tryTool(processRunner, 'xcodebuild', const <String>[
      '-version',
    ], context.environment);
    details['xcodebuild'] = xcode.summary;
    if (!xcode.available) {
      issues.add('xcodebuild not available');
      remediations.add('xcode-select --install');
    }
    final simctl = await _tryTool(processRunner, 'xcrun', const <String>[
      'simctl',
      'help',
    ], context.environment);
    details['simctl'] = simctl.available ? 'available' : simctl.summary;
    if (!simctl.available) {
      issues.add('xcrun simctl not available');
      remediations.add('sudo xcode-select -s /Applications/Xcode.app');
    }
  }

  final androidRoot =
      context.environment['ANDROID_HOME'] ??
      context.environment['ANDROID_SDK_ROOT'];
  final adb = await _tryTool(processRunner, 'adb', const <String>[
    'version',
  ], context.environment);
  if (adb.available) {
    details['adb'] = adb.summary;
  } else if (androidRoot != null && androidRoot.trim().isNotEmpty) {
    issues.add('ANDROID SDK is configured but adb was not found on PATH');
    remediations.add('export PATH="\$ANDROID_HOME/platform-tools:\$PATH"');
  } else {
    details['adb'] = 'not configured';
  }

  if (issues.isEmpty) {
    return CockpitDoctorCheck(
      id: 'platform_tools',
      name: 'Platform tools',
      status: CockpitDoctorStatus.ok,
      required: false,
      message: details.isEmpty
          ? 'No additional platform tools required.'
          : 'Available platform tools verified.',
      details: details,
    );
  }
  return CockpitDoctorCheck(
    id: 'platform_tools',
    name: 'Platform tools',
    status: CockpitDoctorStatus.warning,
    required: false,
    message: issues.join('; '),
    details: details,
    remediation: remediations.join(' && '),
  );
}

Future<CockpitDoctorCheck> _probeIsolatedShell(
  CockpitDoctorContext context,
) async {
  final fileSystem = context.fileSystem;
  final pathContext = fileSystem.pathContext;
  final libLeaks = _findFlutterCockpitImportsInLib(context);
  if (libLeaks.isNotEmpty) {
    return CockpitDoctorCheck(
      id: 'isolated_shell',
      name: 'Isolated Flutter shell',
      status: CockpitDoctorStatus.error,
      required: true,
      message:
          'Production lib/ imports package:flutter_cockpit in '
          '${libLeaks.length} file(s).',
      details: <String, Object?>{'files': libLeaks},
      remediation:
          'Move flutter_cockpit usage into cockpit/main.dart and keep lib/ free of test dependencies.',
    );
  }

  final layout = context.layout;
  if (layout == null) {
    return CockpitDoctorCheck(
      id: 'isolated_shell',
      name: 'Isolated Flutter shell',
      status: CockpitDoctorStatus.warning,
      required: false,
      message: 'Project layout could not be resolved.',
      remediation: 'Fix cockpit.yaml or run `cockpit init`.',
    );
  }

  final entrypointPath = pathContext.normalize(
    pathContext.joinAll(<String>[
      layout.workspaceRoot,
      ...layout.entrypoint.split('/'),
    ]),
  );
  if (!fileSystem.file(entrypointPath).existsSync()) {
    return CockpitDoctorCheck(
      id: 'isolated_shell',
      name: 'Isolated Flutter shell',
      status: CockpitDoctorStatus.warning,
      required: false,
      message: 'Isolated entrypoint ${layout.entrypoint} does not exist yet.',
      remediation: 'cockpit init',
    );
  }

  try {
    CockpitFlutterBridgeShellInspector(fileSystem: fileSystem).validate(
      checkoutRoot: layout.projectRoot,
      projectPath: layout.workspaceRoot,
      entrypoint: layout.entrypoint,
    );
    return CockpitDoctorCheck(
      id: 'isolated_shell',
      name: 'Isolated Flutter shell',
      status: CockpitDoctorStatus.ok,
      required: false,
      message: 'Isolated shell ${layout.entrypoint} passed preflight checks.',
      details: <String, Object?>{
        'mode': layout.mode.name,
        'entrypoint': layout.entrypoint,
      },
    );
  } on Object catch (error) {
    return CockpitDoctorCheck(
      id: 'isolated_shell',
      name: 'Isolated Flutter shell',
      status: CockpitDoctorStatus.warning,
      required: false,
      message: '$error',
      remediation:
          'Run `flutter pub get` in ${layout.workspaceRoot} or `cockpit init`.',
    );
  }
}

Future<CockpitDoctorCheck> _probeProjectConfig(
  CockpitDoctorContext context,
) async {
  if (context.configError != null) {
    return CockpitDoctorCheck(
      id: 'project_config',
      name: 'Project config (cockpit.yaml)',
      status: CockpitDoctorStatus.error,
      required: true,
      message: 'Invalid cockpit.yaml: ${context.configError}',
      remediation:
          'Fix schema errors in cockpit.yaml (schemaVersion: $cockpitProjectConfigSchemaVersion).',
    );
  }
  final config = context.config;
  final configPath = context.layout?.configPath;
  if (config == null || configPath == null) {
    return CockpitDoctorCheck(
      id: 'project_config',
      name: 'Project config (cockpit.yaml)',
      status: CockpitDoctorStatus.ok,
      required: false,
      message: 'No cockpit.yaml found (zero-config mode enabled).',
      remediation: 'cockpit init',
    );
  }
  return CockpitDoctorCheck(
    id: 'project_config',
    name: 'Project config (cockpit.yaml)',
    status: CockpitDoctorStatus.ok,
    required: true,
    message:
        'Valid $cockpitProjectConfigSchemaVersion config '
        '(${config.profiles.length} profile(s)).',
    details: <String, Object?>{
      'path': configPath,
      'profiles': config.profiles.keys.toList()..sort(),
    },
  );
}

Future<CockpitDoctorCheck> _probeDaemon(CockpitDoctorContext context) async {
  try {
    final home = CockpitHomeResolver(
      platform: context.isWindows
          ? CockpitHostPlatform.windows
          : context.isMacOS
          ? CockpitHostPlatform.macos
          : CockpitHostPlatform.linux,
      environment: context.environment,
      userHome:
          context.environment[context.isWindows ? 'USERPROFILE' : 'HOME'] ?? '',
    ).resolve();
    final discoveryPath = CockpitHomePaths(home).daemonDiscovery;
    final file = context.fileSystem.file(discoveryPath);
    if (!file.existsSync()) {
      return CockpitDoctorCheck(
        id: 'daemon',
        name: 'Supervisor daemon (cockpitd)',
        status: CockpitDoctorStatus.ok,
        required: false,
        message: 'Daemon is not running (not required for `cockpit verify`).',
      );
    }
    final decoded = jsonDecode(file.readAsStringSync());
    final discovery = CockpitDaemonDiscovery.fromJson(decoded);
    final identity = await const CockpitSystemProcessIdentityProbe()
        .readStartIdentity(discovery.processId);
    final alive =
        identity != null && identity == discovery.processStartIdentity;
    return CockpitDoctorCheck(
      id: 'daemon',
      name: 'Supervisor daemon (cockpitd)',
      status: alive ? CockpitDoctorStatus.ok : CockpitDoctorStatus.warning,
      required: false,
      message: alive
          ? 'Daemon is running (pid ${discovery.processId}, ${discovery.endpoint}).'
          : 'Stale daemon discovery file detected (pid ${discovery.processId}).',
      remediation: alive ? null : 'cockpit daemon status',
    );
  } on Object catch (error) {
    return CockpitDoctorCheck(
      id: 'daemon',
      name: 'Supervisor daemon (cockpitd)',
      status: CockpitDoctorStatus.warning,
      required: false,
      message: 'Daemon status could not be inspected: $error',
      remediation: 'cockpit daemon status',
    );
  }
}

Future<CockpitDoctorCheck> _probeCliMcpReadiness(
  CockpitDoctorContext context, {
  required CockpitDoctorProcessRunner processRunner,
}) async {
  final lookupCommand = context.isWindows ? 'where' : 'which';
  final cockpitBin = await _tryTool(
    processRunner,
    lookupCommand,
    const <String>['cockpit'],
    context.environment,
  );
  final mcpBin = await _tryTool(processRunner, lookupCommand, const <String>[
    'cockpit_mcp',
  ], context.environment);
  final details = <String, Object?>{
    'cockpitOnPath': cockpitBin.available,
    'cockpitMcpOnPath': mcpBin.available,
  };
  if (cockpitBin.available && mcpBin.available) {
    return CockpitDoctorCheck(
      id: 'cli_mcp_readiness',
      name: 'CLI & MCP readiness',
      status: CockpitDoctorStatus.ok,
      required: false,
      message: 'cockpit and cockpit_mcp executables are available on PATH.',
      details: details,
    );
  }
  final missing = <String>[
    if (!cockpitBin.available) 'cockpit',
    if (!mcpBin.available) 'cockpit_mcp',
  ];
  return CockpitDoctorCheck(
    id: 'cli_mcp_readiness',
    name: 'CLI & MCP readiness',
    status: CockpitDoctorStatus.warning,
    required: false,
    message: 'Not found on PATH: ${missing.join(', ')}.',
    details: details,
    remediation: 'dart pub global activate cockpit',
  );
}

List<String> _findFlutterCockpitImportsInLib(CockpitDoctorContext context) {
  final fileSystem = context.fileSystem;
  final pathContext = fileSystem.pathContext;
  final libDir = fileSystem.directory(
    pathContext.join(context.projectRoot, 'lib'),
  );
  if (!libDir.existsSync()) return const <String>[];

  final leaks = <String>[];
  var scanned = 0;
  final queue = <fs.Directory>[libDir];
  while (queue.isNotEmpty && scanned < _maximumScannedLibFiles) {
    final current = queue.removeLast();
    for (final entity in current.listSync(followLinks: false)) {
      if (entity is fs.Directory) {
        queue.add(entity);
        continue;
      }
      if (entity is! fs.File || !entity.path.endsWith('.dart')) {
        continue;
      }
      scanned += 1;
      if (scanned > _maximumScannedLibFiles) break;
      if (entity.lengthSync() > _maximumLibFileBytes) continue;
      if (_flutterCockpitImport.hasMatch(entity.readAsStringSync())) {
        leaks.add(
          p.posix.joinAll(
            pathContext.split(
              pathContext.relative(entity.path, from: context.projectRoot),
            ),
          ),
        );
      }
    }
  }
  leaks.sort();
  return leaks;
}

Future<({bool available, String summary})> _tryTool(
  CockpitDoctorProcessRunner processRunner,
  String executable,
  List<String> arguments,
  Map<String, String> environment,
) async {
  try {
    final result = await processRunner(
      executable,
      arguments,
      environment: environment,
    );
    if (result.exitCode != 0) {
      return (available: false, summary: 'exit ${result.exitCode}');
    }
    return (
      available: true,
      summary: _firstNonEmptyLine('${result.stdout}\n${result.stderr}') ?? 'ok',
    );
  } on ProcessException catch (error) {
    return (available: false, summary: error.message);
  }
}

String? _firstNonEmptyLine(String text) {
  for (final line in text.split('\n')) {
    final trimmed = line.trim();
    if (trimmed.isNotEmpty) return trimmed;
  }
  return null;
}
