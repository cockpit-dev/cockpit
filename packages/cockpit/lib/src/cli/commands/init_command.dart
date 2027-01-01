import 'dart:io';

import 'package:file/file.dart' as fs;
import 'package:yaml/yaml.dart';

import '../../config/cockpit_project_config.dart';
import '../../infrastructure/cockpit_file_system.dart';
import '../cockpit_cli_runtime.dart';

const int _maximumPubspecBytes = 1024 * 1024;

final class CockpitScaffoldResult {
  CockpitScaffoldResult({
    required this.projectRoot,
    required this.mode,
    required this.dryRun,
    required Iterable<String> createdFiles,
    required Iterable<String> overwrittenFiles,
  }) : createdFiles = List<String>.unmodifiable(createdFiles),
       overwrittenFiles = List<String>.unmodifiable(overwrittenFiles);

  final String projectRoot;
  final CockpitProjectLayoutMode mode;
  final bool dryRun;
  final List<String> createdFiles;
  final List<String> overwrittenFiles;

  Map<String, Object?> toJson() => <String, Object?>{
    'projectRoot': projectRoot,
    'mode': mode.name,
    'dryRun': dryRun,
    'createdFiles': createdFiles,
    if (overwrittenFiles.isNotEmpty) 'overwrittenFiles': overwrittenFiles,
  };
}

/// Scaffolds an isolated Cockpit setup without modifying `lib/`.
CockpitScaffoldResult cockpitScaffoldProject({
  required String projectDirectory,
  bool force = false,
  bool dryRun = false,
  CockpitFileSystem fileSystem = const LocalCockpitFileSystem(),
}) {
  final context = fileSystem.pathContext;
  final projectRoot = context.normalize(context.absolute(projectDirectory));
  final directory = fileSystem.directory(projectRoot);
  if (!directory.existsSync()) {
    throw FileSystemException(
      'Target project directory does not exist.',
      projectRoot,
    );
  }

  final shellDirectory = cockpitDefaultShellDirectory;
  final mode =
      fileSystem
          .file(context.join(projectRoot, shellDirectory, 'pubspec.yaml'))
          .existsSync()
      ? CockpitProjectLayoutMode.module
      : CockpitProjectLayoutMode.direct;
  final projectName = _readPackageName(projectRoot, fileSystem: fileSystem);
  final caseRelativeToWorkspace = mode == CockpitProjectLayoutMode.module
      ? 'e2e/cases/smoke.case.yaml'
      : '$shellDirectory/e2e/cases/smoke.case.yaml';

  final files = <String, String>{
    cockpitDefaultConfigFileName: renderStarterConfig(
      projectName: projectName,
      mode: mode,
      shellDirectory: shellDirectory,
    ),
    '$shellDirectory/main.dart': _renderStarterEntrypoint(projectName),
    '$shellDirectory/e2e/cases/smoke.case.yaml': _renderStarterCase(),
    '$shellDirectory/e2e/suites/smoke.suite.yaml': _renderStarterSuite(
      caseRelativePath: caseRelativeToWorkspace,
    ),
  };

  final conflicts = <String>[];
  final created = <String>[];
  final overwritten = <String>[];
  for (final relativePath in files.keys) {
    final targetPath = context.normalize(
      context.joinAll(<String>[projectRoot, ...relativePath.split('/')]),
    );
    final link = fileSystem.link(targetPath);
    if (link.existsSync()) {
      throw FormatException(
        'Refusing to write through symlink "$relativePath".',
      );
    }
    final targetFile = fileSystem.file(targetPath);
    final targetDir = fileSystem.directory(targetPath);
    if (targetDir.existsSync()) {
      throw FormatException(
        'Target path "$relativePath" is an existing directory.',
      );
    }
    if (targetFile.existsSync()) {
      if (!force) {
        conflicts.add(relativePath);
      } else {
        overwritten.add(relativePath);
      }
    } else {
      created.add(relativePath);
    }
  }

  if (conflicts.isNotEmpty) {
    conflicts.sort();
    throw FormatException(
      'Refusing to overwrite existing files without --force: '
      '${conflicts.join(', ')}.',
    );
  }

  if (!dryRun) {
    for (final entry in files.entries) {
      final targetPath = context.normalize(
        context.joinAll(<String>[projectRoot, ...entry.key.split('/')]),
      );
      final targetFile = fileSystem.file(targetPath);
      targetFile.parent.createSync(recursive: true);
      targetFile.writeAsStringSync(entry.value, flush: true);
    }
  }

  return CockpitScaffoldResult(
    projectRoot: projectRoot,
    mode: mode,
    dryRun: dryRun,
    createdFiles: created,
    overwrittenFiles: overwritten,
  );
}

CockpitLeafCommand cockpitInitCommand(
  CockpitCliRuntime runtime, {
  CockpitFileSystem fileSystem = const LocalCockpitFileSystem(),
}) => CockpitLeafCommand(
  runtime: runtime,
  name: 'init',
  description: 'Scaffold an isolated Cockpit setup without touching lib/.',
  example: 'cockpit init --dry-run',
  configure: (parser) => parser
    ..addOption(
      'dir',
      help: 'Target Flutter project directory; defaults to current directory.',
    )
    ..addFlag(
      'force',
      negatable: false,
      help: 'Overwrite existing scaffold files.',
    )
    ..addFlag(
      'dry-run',
      negatable: false,
      help: 'Show files that would be created without writing them.',
    ),
  action: (arguments) async {
    final context = fileSystem.pathContext;
    final rawDir = arguments.option('dir');
    final targetDir = rawDir == null
        ? runtime.workingDirectory
        : context.isAbsolute(rawDir)
        ? rawDir
        : context.join(runtime.workingDirectory, rawDir);
    final result = cockpitScaffoldProject(
      projectDirectory: targetDir,
      force: arguments.flag('force'),
      dryRun: arguments.flag('dry-run'),
      fileSystem: fileSystem,
    );
    await runtime.success(result.toJson());
    return cockpitSuccessExitCode;
  },
);

String? _readPackageName(
  String projectRoot, {
  required CockpitFileSystem fileSystem,
}) {
  final context = fileSystem.pathContext;
  final pubspec = fileSystem.file(context.join(projectRoot, 'pubspec.yaml'));
  if (pubspec.statSync().type != fs.FileSystemEntityType.file) {
    return null;
  }
  if (pubspec.lengthSync() > _maximumPubspecBytes) {
    return null;
  }
  try {
    final decoded = loadYaml(pubspec.readAsStringSync());
    if (decoded is YamlMap) {
      final name = decoded['name'];
      if (name is String && name.trim().isNotEmpty) {
        return name.trim();
      }
    }
  } on YamlException {
    return null;
  }
  return null;
}

String _renderStarterEntrypoint(String? projectName) {
  final title = projectName ?? 'Cockpit App';
  return '''
import 'package:flutter/widgets.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';

/// Isolated Cockpit development and verification entrypoint.
///
/// Replace [_CockpitEntryPlaceholder] with your production app root widget so
/// production `lib/` remains untouched.
Future<void> main() async {
  CockpitWidgetsFlutterBinding.ensureInitialized();
  final configuration = FlutterCockpitConfiguration(
    remoteSession: CockpitRemoteSessionConfiguration.resolveFromEnvironment(
      fallback: const CockpitRemoteSessionConfiguration(
        enabled: true,
        host: '127.0.0.1',
        port: 47331,
      ),
    ),
  );
  final config = FlutterCockpitConfig.fromRuntimeConfiguration(configuration);
  await FlutterCockpit.ensureInitialized(config);
  runApp(
    FlutterCockpitApp(
      config: config,
      child: const _CockpitEntryPlaceholder(),
    ),
  );
}

class _CockpitEntryPlaceholder extends StatelessWidget {
  const _CockpitEntryPlaceholder();

  @override
  Widget build(BuildContext context) {
    return const Directionality(
      textDirection: TextDirection.ltr,
      child: Center(child: Text('$title')),
    );
  }
}
''';
}

String _renderStarterCase() => '''
schemaVersion: cockpit.test/v2
kind: case
id: smoke
name: Cockpit smoke check
description: Verifies the isolated Cockpit shell settles and captures an initial screenshot.
tags: [smoke, flutter]
target:
  platform: flutter
  targetKind: flutterApp
  plane: semantic
  requiredCapabilities: [captureScreenshot]
defaults:
  commandTimeoutMs: 20000
  cleanupTimeoutMs: 15000
  failFast: true
  evidence:
    screenshot: onFailure
    snapshot: onFailure
    failurePolicy: recordWarning
steps:
  - stepId: waitForInitialIdle
    action:
      type: waitForUiIdle
      quietMs: 300
  - stepId: captureInitialView
    action:
      type: captureScreenshot
      artifactName: smoke-initial
''';

String _renderStarterSuite({required String caseRelativePath}) =>
    '''
schemaVersion: cockpit.test/v2
kind: suite
id: smoke
name: Cockpit smoke suite
description: Minimal smoke suite scaffolded by cockpit init.
tags: [smoke]
execution:
  maxConcurrency: 1
  failFast: false
  isolation: sharedSession
report:
  formats: [json, junit, html, summary]
  includePassedAttempts: true
cases:
  - id: smoke
    source:
      kind: file
      relativePath: $caseRelativePath
      caseId: smoke
''';
