import 'dart:convert';
import 'dart:io';

import 'package:file/file.dart' as fs;
import 'package:path/path.dart' as p;

import '../foundation/cockpit_structured_input.dart';
import '../infrastructure/cockpit_file_system.dart';
import '../performance/cockpit_performance_gate.dart';

const String cockpitProjectConfigSchemaVersion = 'cockpit.config/v1';
const String cockpitDefaultConfigFileName = 'cockpit.yaml';
const String cockpitDefaultShellDirectory = 'cockpit';
const int _maximumConfigBytes = 1024 * 1024;
const Set<String> _supportedReportFormats = <String>{
  'json',
  'junit',
  'html',
  'summary',
};
const List<String> _documentSuffixes = <String>[
  '.yaml',
  '.yml',
  '.json',
  '.lon',
];
final RegExp _controlChars = RegExp(r'[\x00-\x1f\x7f]');
final RegExp _windowsDrivePrefix = RegExp(r'^[A-Za-z]:');

enum CockpitProjectLayoutMode { module, direct }

final class CockpitProjectSettings {
  CockpitProjectSettings({this.name, this.shellDirectory, this.entrypoint}) {
    if (name != null && name!.trim().isEmpty) {
      throw const FormatException(r'$.project.name must be non-empty.');
    }
    if (shellDirectory != null) {
      _validateRelativePath(shellDirectory!, r'$.project.shellDirectory');
    }
    if (entrypoint != null) {
      _validateRelativePath(entrypoint!, r'$.project.entrypoint');
    }
  }

  factory CockpitProjectSettings.fromJson(
    Object? raw, {
    String path = r'$.project',
  }) {
    final map = _requireObject(raw, path);
    _checkKeys(map, const <String>{
      'name',
      'shellDirectory',
      'entrypoint',
    }, path);
    return CockpitProjectSettings(
      name: _optionalString(map, 'name', path),
      shellDirectory: _optionalString(map, 'shellDirectory', path),
      entrypoint: _optionalString(map, 'entrypoint', path),
    );
  }

  final String? name;
  final String? shellDirectory;
  final String? entrypoint;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': ?name,
    'shellDirectory': ?shellDirectory,
    'entrypoint': ?entrypoint,
  };
}

final class CockpitVerifyProfile {
  CockpitVerifyProfile({
    this.platform,
    this.device,
    this.world,
    Iterable<String> suites = const <String>[],
    Iterable<String> cases = const <String>[],
    Iterable<String> tags = const <String>[],
    Iterable<String> excludeTags = const <String>[],
    Map<String, Object?>? performanceBudget,
    Iterable<String> reports = const <String>[],
    this.timeoutMs,
  }) : suites = List<String>.unmodifiable(suites),
       cases = List<String>.unmodifiable(cases),
       tags = List<String>.unmodifiable(tags),
       excludeTags = List<String>.unmodifiable(excludeTags),
       performanceBudget = performanceBudget == null
           ? null
           : Map<String, Object?>.unmodifiable(
               CockpitPerformanceBudget.fromJson(
                 _cloneJsonObject(performanceBudget),
               ).toJson(),
             ),
       reports = List<String>.unmodifiable(reports) {
    if (timeoutMs != null && timeoutMs! <= 0) {
      throw const FormatException('Profile timeoutMs must be positive.');
    }
    for (final format in this.reports) {
      if (!_supportedReportFormats.contains(format)) {
        throw FormatException(
          'Unsupported report format "$format". Expected one of '
          '${_supportedReportFormats.join(', ')}.',
        );
      }
    }
  }

  factory CockpitVerifyProfile.fromJson(Object? raw, {required String path}) {
    final map = _requireObject(raw, path);
    _checkKeys(map, const <String>{
      'platform',
      'device',
      'world',
      'suites',
      'cases',
      'tags',
      'excludeTags',
      'performanceBudget',
      'reports',
      'timeoutMs',
    }, path);
    final budgetRaw = map['performanceBudget'];
    final Map<String, Object?>? validatedBudget;
    if (budgetRaw == null) {
      validatedBudget = null;
    } else {
      final budgetObject = _requireObject(budgetRaw, '$path.performanceBudget');
      try {
        validatedBudget = CockpitPerformanceBudget.fromJson(
          budgetObject,
        ).toJson();
      } on FormatException catch (error) {
        throw FormatException('$path.performanceBudget: ${error.message}');
      }
    }
    final timeoutRaw = map['timeoutMs'];
    if (timeoutRaw != null && (timeoutRaw is! int || timeoutRaw <= 0)) {
      throw FormatException('$path.timeoutMs must be a positive integer.');
    }
    return CockpitVerifyProfile(
      platform: _optionalString(map, 'platform', path),
      device: _optionalString(map, 'device', path),
      world: _optionalString(map, 'world', path),
      suites: _stringList(map, 'suites', path),
      cases: _stringList(map, 'cases', path),
      tags: _stringList(map, 'tags', path),
      excludeTags: _stringList(map, 'excludeTags', path),
      performanceBudget: validatedBudget,
      reports: _stringList(map, 'reports', path),
      timeoutMs: timeoutRaw as int?,
    );
  }

  final String? platform;
  final String? device;
  final String? world;
  final List<String> suites;
  final List<String> cases;
  final List<String> tags;
  final List<String> excludeTags;
  final Map<String, Object?>? performanceBudget;
  final List<String> reports;
  final int? timeoutMs;

  Map<String, Object?> toJson() => <String, Object?>{
    'platform': ?platform,
    'device': ?device,
    'world': ?world,
    if (suites.isNotEmpty) 'suites': suites,
    if (cases.isNotEmpty) 'cases': cases,
    if (tags.isNotEmpty) 'tags': tags,
    if (excludeTags.isNotEmpty) 'excludeTags': excludeTags,
    'performanceBudget': ?performanceBudget,
    if (reports.isNotEmpty) 'reports': reports,
    'timeoutMs': ?timeoutMs,
  };
}

final class CockpitProjectConfig {
  CockpitProjectConfig({
    this.schemaVersion = cockpitProjectConfigSchemaVersion,
    this.project,
    Map<String, CockpitVerifyProfile> profiles =
        const <String, CockpitVerifyProfile>{},
  }) : profiles = Map<String, CockpitVerifyProfile>.unmodifiable(profiles) {
    if (schemaVersion != cockpitProjectConfigSchemaVersion) {
      throw FormatException(
        'Unsupported cockpit config schemaVersion "$schemaVersion". '
        'Expected "$cockpitProjectConfigSchemaVersion".',
      );
    }
    for (final name in this.profiles.keys) {
      if (name.trim().isEmpty) {
        throw const FormatException(r'$.profiles keys must be non-empty.');
      }
    }
  }

  factory CockpitProjectConfig.fromJson(Object? raw) {
    final map = _requireObject(raw, r'$');
    _checkKeys(map, const <String>{
      'schemaVersion',
      'project',
      'profiles',
    }, r'$');
    final schemaVersion = _optionalString(map, 'schemaVersion', r'$');
    if (schemaVersion != cockpitProjectConfigSchemaVersion) {
      throw FormatException(
        r'$.schemaVersion must be '
        '"$cockpitProjectConfigSchemaVersion", got "$schemaVersion".',
      );
    }
    final projectRaw = map['project'];
    final profilesRaw = map['profiles'];
    final profiles = <String, CockpitVerifyProfile>{};
    if (profilesRaw != null) {
      final profileMap = _requireObject(profilesRaw, r'$.profiles');
      for (final entry in profileMap.entries) {
        if (entry.key.trim().isEmpty) {
          throw const FormatException(r'$.profiles keys must be non-empty.');
        }
        profiles[entry.key] = CockpitVerifyProfile.fromJson(
          entry.value,
          path: '\$.profiles.${entry.key}',
        );
      }
    }
    return CockpitProjectConfig(
      schemaVersion: schemaVersion!,
      project: projectRaw == null
          ? null
          : CockpitProjectSettings.fromJson(projectRaw),
      profiles: profiles,
    );
  }

  static CockpitProjectConfig parse(String source) {
    if (utf8.encode(source).length > _maximumConfigBytes) {
      throw const FormatException('Cockpit config exceeds 1 MiB.');
    }
    return CockpitProjectConfig.fromJson(decodeCockpitStructuredInput(source));
  }

  static CockpitProjectConfig loadFile(
    String path, {
    CockpitFileSystem fileSystem = const LocalCockpitFileSystem(),
  }) {
    final file = fileSystem.file(path);
    if (!file.existsSync()) {
      throw FileSystemException('Cockpit config file does not exist.', path);
    }
    final stat = file.statSync();
    if (stat.type != FileSystemEntityType.file) {
      throw FormatException(
        'Cockpit config path must be a regular file: $path',
      );
    }
    if (stat.size > _maximumConfigBytes) {
      throw FormatException('Cockpit config exceeds 1 MiB: $path');
    }
    return CockpitProjectConfig.parse(file.readAsStringSync());
  }

  final String schemaVersion;
  final CockpitProjectSettings? project;
  final Map<String, CockpitVerifyProfile> profiles;

  CockpitVerifyProfile requireProfile(String name) {
    final profile = profiles[name];
    if (profile == null) {
      final known = profiles.keys.toList()..sort();
      final hint = known.isEmpty
          ? 'No profiles are defined.'
          : 'Available profiles: ${known.join(', ')}.';
      throw FormatException('Unknown profile "$name". $hint');
    }
    return profile;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'schemaVersion': schemaVersion,
    if (project != null) 'project': project!.toJson(),
    if (profiles.isNotEmpty)
      'profiles': <String, Object?>{
        for (final entry in profiles.entries) entry.key: entry.value.toJson(),
      },
  };
}

final class CockpitProjectLayout {
  const CockpitProjectLayout({
    required this.projectRoot,
    required this.workspaceRoot,
    required this.mode,
    required this.shellDirectory,
    required this.suitesDirectory,
    required this.casesDirectory,
    required this.entrypoint,
    this.configPath,
    this.fileSystem = const LocalCockpitFileSystem(),
  });

  final String projectRoot;
  final String workspaceRoot;
  final CockpitProjectLayoutMode mode;
  final String shellDirectory;
  final String suitesDirectory;
  final String casesDirectory;
  final String entrypoint;
  final String? configPath;
  final CockpitFileSystem fileSystem;

  /// Relative path from [workspaceRoot] to `cockpit/e2e/cases` for authoring
  /// suite references that match how the project root is anchored.
  String get caseReferencePrefix => mode == CockpitProjectLayoutMode.module
      ? 'e2e/cases'
      : '$shellDirectory/e2e/cases';

  List<String> discoverSuites() =>
      _discoverDocuments(suitesDirectory, '.suite');

  List<String> discoverCases() => _discoverDocuments(casesDirectory, '.case');

  List<String> _discoverDocuments(String directoryPath, String kindSuffix) {
    final directory = fileSystem.directory(directoryPath);
    if (!directory.existsSync()) {
      return const <String>[];
    }
    final context = fileSystem.pathContext;
    final matches = <String>[];
    for (final entity in directory.listSync(followLinks: false)) {
      if (entity is! fs.File) {
        continue;
      }
      final name = context.basename(entity.path);
      final matched = _documentSuffixes.any(
        (extension) => name.endsWith('$kindSuffix$extension'),
      );
      if (matched) {
        matches.add(context.normalize(entity.path));
      }
    }
    matches.sort();
    return List<String>.unmodifiable(matches);
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'projectRoot': projectRoot,
    'workspaceRoot': workspaceRoot,
    'mode': mode.name,
    'shellDirectory': shellDirectory,
    'suitesDirectory': suitesDirectory,
    'casesDirectory': casesDirectory,
    'entrypoint': entrypoint,
    'configPath': ?configPath,
  };
}

final class CockpitProjectLayoutResolver {
  const CockpitProjectLayoutResolver({
    this.fileSystem = const LocalCockpitFileSystem(),
  });

  final CockpitFileSystem fileSystem;

  ({CockpitProjectLayout layout, CockpitProjectConfig? config}) resolve({
    required String startDirectory,
    String? configPath,
    CockpitProjectConfig? config,
  }) {
    final context = fileSystem.pathContext;
    final projectRoot = context.normalize(context.absolute(startDirectory));

    String? resolvedConfigPath;
    var loadedConfig = config;
    if (configPath != null) {
      resolvedConfigPath = context.normalize(
        context.isAbsolute(configPath)
            ? configPath
            : context.join(projectRoot, configPath),
      );
      loadedConfig ??= CockpitProjectConfig.loadFile(
        resolvedConfigPath,
        fileSystem: fileSystem,
      );
    } else {
      final candidate = context.join(projectRoot, cockpitDefaultConfigFileName);
      final shellCandidate = context.join(
        projectRoot,
        cockpitDefaultShellDirectory,
        cockpitDefaultConfigFileName,
      );
      if (fileSystem.file(candidate).existsSync()) {
        resolvedConfigPath = candidate;
        loadedConfig ??= CockpitProjectConfig.loadFile(
          candidate,
          fileSystem: fileSystem,
        );
      } else if (fileSystem.file(shellCandidate).existsSync()) {
        resolvedConfigPath = shellCandidate;
        loadedConfig ??= CockpitProjectConfig.loadFile(
          shellCandidate,
          fileSystem: fileSystem,
        );
      }
    }

    final shellRelative =
        loadedConfig?.project?.shellDirectory ?? cockpitDefaultShellDirectory;
    final shellPath = context.normalize(
      context.joinAll(<String>[projectRoot, ...shellRelative.split('/')]),
    );
    final modulePubspec = context.join(shellPath, 'pubspec.yaml');
    final mode = fileSystem.file(modulePubspec).existsSync()
        ? CockpitProjectLayoutMode.module
        : CockpitProjectLayoutMode.direct;
    final workspaceRoot = mode == CockpitProjectLayoutMode.module
        ? shellPath
        : projectRoot;
    final suitesDirectory = context.join(shellPath, 'e2e', 'suites');
    final casesDirectory = context.join(shellPath, 'e2e', 'cases');

    final explicitEntrypoint = loadedConfig?.project?.entrypoint;
    final entrypoint =
        explicitEntrypoint ??
        switch (mode) {
          CockpitProjectLayoutMode.module => 'main.dart',
          CockpitProjectLayoutMode.direct =>
            fileSystem.file(context.join(shellPath, 'main.dart')).existsSync()
                ? '$shellRelative/main.dart'
                : 'lib/main.dart',
        };

    return (
      layout: CockpitProjectLayout(
        projectRoot: projectRoot,
        workspaceRoot: workspaceRoot,
        mode: mode,
        shellDirectory: shellRelative,
        suitesDirectory: suitesDirectory,
        casesDirectory: casesDirectory,
        entrypoint: entrypoint,
        configPath: resolvedConfigPath,
        fileSystem: fileSystem,
      ),
      config: loadedConfig,
    );
  }
}

/// Renders a starter `cockpit.yaml` (`cockpit.config/v1`) template.
String renderStarterConfig({
  String? projectName,
  CockpitProjectLayoutMode mode = CockpitProjectLayoutMode.direct,
  String shellDirectory = cockpitDefaultShellDirectory,
}) {
  _validateRelativePath(shellDirectory, 'shellDirectory');
  final normalizedName = projectName?.trim();
  final entrypoint = mode == CockpitProjectLayoutMode.module
      ? 'main.dart'
      : '$shellDirectory/main.dart';
  final suitePath = '$shellDirectory/e2e/suites/smoke.suite.yaml';
  final buffer = StringBuffer()
    ..writeln('schemaVersion: $cockpitProjectConfigSchemaVersion')
    ..writeln('project:');
  if (normalizedName != null && normalizedName.isNotEmpty) {
    buffer.writeln('  name: ${_yamlScalar(normalizedName)}');
  }
  buffer
    ..writeln('  shellDirectory: ${_yamlScalar(shellDirectory)}')
    ..writeln('  entrypoint: ${_yamlScalar(entrypoint)}')
    ..writeln('profiles:')
    ..writeln('  smoke:')
    ..writeln('    suites:')
    ..writeln('      - ${_yamlScalar(suitePath)}')
    ..writeln('    reports: [json, junit, html, summary]');
  return buffer.toString();
}

String _yamlScalar(String value) {
  final safe = RegExp(r'^[A-Za-z0-9_./-]+$').hasMatch(value);
  return safe ? value : jsonEncode(value);
}

Map<String, Object?> _requireObject(Object? raw, String path) {
  if (raw is! Map<Object?, Object?> || raw.keys.any((key) => key is! String)) {
    throw FormatException('$path must be an object with string keys.');
  }
  return <String, Object?>{
    for (final entry in raw.entries) entry.key! as String: entry.value,
  };
}

void _checkKeys(Map<String, Object?> map, Set<String> allowed, String path) {
  for (final key in map.keys) {
    if (!allowed.contains(key)) {
      throw FormatException('Unknown property "$key" at $path.');
    }
  }
}

String? _optionalString(Map<String, Object?> map, String key, String path) {
  final value = map[key];
  if (value == null) return null;
  if (value is! String || value.trim().isEmpty) {
    throw FormatException('$path.$key must be a non-empty string.');
  }
  return value;
}

List<String> _stringList(Map<String, Object?> map, String key, String path) {
  final value = map[key];
  if (value == null) return const <String>[];
  if (value is! List<Object?>) {
    throw FormatException('$path.$key must be a list of strings.');
  }
  final result = <String>[];
  for (var index = 0; index < value.length; index += 1) {
    final item = value[index];
    if (item is! String || item.trim().isEmpty) {
      throw FormatException('$path.$key[$index] must be a non-empty string.');
    }
    result.add(item);
  }
  return result;
}

void _validateRelativePath(String value, String path) {
  if (value.trim().isEmpty || _controlChars.hasMatch(value)) {
    throw FormatException('$path must be a clean relative path.');
  }
  final segments = value.split('/');
  if (p.posix.isAbsolute(value) ||
      _windowsDrivePrefix.hasMatch(value) ||
      value.contains(r'\') ||
      segments.any(
        (segment) => segment.isEmpty || segment == '.' || segment == '..',
      )) {
    throw FormatException(
      '$path must be a confined relative path, got "$value".',
    );
  }
}

Map<String, Object?> _cloneJsonObject(Map<String, Object?> input) {
  final encoded = jsonEncode(input);
  return Map<String, Object?>.from(
    jsonDecode(encoded) as Map<Object?, Object?>,
  );
}
