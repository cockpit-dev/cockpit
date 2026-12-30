import 'dart:io';

import 'package:path/path.dart' as p;

import '../application/cockpit_application_service_exception.dart';

const String _reservedDartDefinePrefix = 'FLUTTER_COCKPIT_';

const Set<String> _reservedFlutterArgs = <String>{
  '--dart-define',
  '--dart-define-from-file',
  '--target',
  '-t',
  '-d',
  '--device-id',
  '--flavor',
  '--machine',
  '--no-resident',
  '--app-id',
  '--debug',
  '--profile',
  '--release',
  '--simulator',
  '--no-codesign',
  '--dds',
  '--no-dds',
  '--disable-dds',
  '--no-disable-dds',
};

const Set<String> _reservedEnvironmentNames = <String>{'TMPDIR', 'TMP', 'TEMP'};

const Set<String> _blockedEnvironmentNames = <String>{
  ..._reservedEnvironmentNames,
  'BASH_ENV',
  'ENV',
  'CDPATH',
  'IFS',
  'PATH',
  'PATHEXT',
  'NODE_OPTIONS',
  'PYTHONSTARTUP',
  'PYTHONPATH',
  'RUBYOPT',
  'PERL5OPT',
  'JAVA_TOOL_OPTIONS',
  '_JAVA_OPTIONS',
  'GCONV_PATH',
  'HOSTALIASES',
  'LOCALDOMAIN',
  'RES_OPTIONS',
  'SSLKEYLOGFILE',
};

const List<String> _blockedEnvironmentPrefixes = <String>['LD_', 'DYLD_'];

const Set<String> _allowedFlutterExecutables = <String>{
  'flutter',
  'flutter.bat',
};

void cockpitValidateFlutterCommand(
  List<String> flutterCommand, {
  bool allowUnsafe = false,
}) {
  if (flutterCommand.isEmpty) return;
  for (final token in flutterCommand) {
    if (token.trim().isEmpty ||
        token.contains('\u0000') ||
        token.contains('\r') ||
        token.contains('\n')) {
      throw ArgumentError.value(
        token,
        'flutterCommand',
        'Flutter command entries must be non-empty single-line arguments.',
      );
    }
  }
  if (allowUnsafe) return;
  final executable = flutterCommand.first.replaceAll(r'\', '/');
  if (executable.split('/').contains('..')) {
    throw ArgumentError.value(
      flutterCommand.first,
      'flutterCommand',
      'Flutter command executable path must not contain parent traversals.',
    );
  }
  final basename = _commandBasename(executable).toLowerCase();
  if (_allowedFlutterExecutables.contains(basename)) {
    if (flutterCommand.length != 1) {
      throw ArgumentError.value(
        flutterCommand,
        'flutterCommand',
        'Direct Flutter commands must contain only the executable.',
      );
    }
    return;
  }
  if (basename == 'fvm') {
    if (flutterCommand.length != 2 ||
        !_allowedFlutterExecutables.contains(
          _commandBasename(flutterCommand[1]).toLowerCase(),
        )) {
      throw ArgumentError.value(
        flutterCommand,
        'flutterCommand',
        'FVM flutterCommand must be ["fvm", "flutter"].',
      );
    }
    return;
  }
  if (basename == 'dartq') {
    if (flutterCommand.length != 2 || flutterCommand[1] != 'flutter') {
      throw ArgumentError.value(
        flutterCommand,
        'flutterCommand',
        'dartq flutterCommand must be ["dartq", "flutter"].',
      );
    }
    return;
  }
  throw ArgumentError.value(
    flutterCommand.first,
    'flutterCommand',
    'Flutter command executable must be flutter, flutter.bat, fvm, or dartq.',
  );
}

String _commandBasename(String command) {
  final normalized = command.replaceAll(r'\', '/');
  final slash = normalized.lastIndexOf('/');
  return slash < 0 ? normalized : normalized.substring(slash + 1);
}

final class CockpitFlutterLaunchConfiguration {
  factory CockpitFlutterLaunchConfiguration({
    Iterable<String> dartDefines = const <String>[],
    Iterable<String> dartDefineFromFiles = const <String>[],
    Iterable<String> flutterArgs = const <String>[],
    Iterable<String> flutterCommand = const <String>[],
    Map<String, String> environment = const <String, String>{},
    bool enableInteractionRecorder = false,
    bool allowUnsafeFlutterCommand = false,
  }) {
    final normalizedDartDefines = _normalizeDartDefines(dartDefines);
    final normalizedDartDefineFromFiles = _normalizeNonEmptyList(
      dartDefineFromFiles,
      fieldName: 'dartDefineFromFiles',
    );
    final normalizedFlutterArgs = _normalizeFlutterArgs(flutterArgs);
    final normalizedFlutterCommand = _normalizeNonEmptyList(
      flutterCommand,
      fieldName: 'flutterCommand',
    );
    cockpitValidateFlutterCommand(
      normalizedFlutterCommand,
      allowUnsafe: allowUnsafeFlutterCommand,
    );
    final normalizedEnvironment = _normalizeEnvironment(environment);
    return CockpitFlutterLaunchConfiguration._(
      dartDefines: normalizedDartDefines,
      dartDefineFromFiles: normalizedDartDefineFromFiles,
      flutterArgs: normalizedFlutterArgs,
      flutterCommand: normalizedFlutterCommand,
      environment: normalizedEnvironment,
      enableInteractionRecorder: enableInteractionRecorder,
    );
  }

  const CockpitFlutterLaunchConfiguration._({
    required this.dartDefines,
    required this.dartDefineFromFiles,
    required this.flutterArgs,
    required this.flutterCommand,
    required this.environment,
    required this.enableInteractionRecorder,
  });

  static const CockpitFlutterLaunchConfiguration empty =
      CockpitFlutterLaunchConfiguration._(
        dartDefines: <String>[],
        dartDefineFromFiles: <String>[],
        flutterArgs: <String>[],
        flutterCommand: <String>[],
        environment: <String, String>{},
        enableInteractionRecorder: false,
      );

  factory CockpitFlutterLaunchConfiguration.fromJson(
    Map<String, Object?> json,
  ) {
    try {
      const allowed = <String>{
        'dartDefines',
        'dartDefineFromFiles',
        'flutterArgs',
        'flutterCommand',
        'environment',
        'enableInteractionRecorder',
      };
      final unknown = json.keys.toSet().difference(allowed);
      if (unknown.isNotEmpty) {
        throw CockpitApplicationServiceException(
          code: 'invalidLaunchConfiguration',
          message: 'Launch configuration contains unknown fields.',
          details: <String, Object?>{'fields': unknown.toList()..sort()},
        );
      }
      return CockpitFlutterLaunchConfiguration(
        dartDefines: _readStringList(json, 'dartDefines'),
        dartDefineFromFiles: _readStringList(json, 'dartDefineFromFiles'),
        flutterArgs: _readStringList(json, 'flutterArgs'),
        flutterCommand: _readStringList(json, 'flutterCommand'),
        environment: _readStringMap(json, 'environment'),
        enableInteractionRecorder: _readBoolean(
          json,
          'enableInteractionRecorder',
        ),
      );
    } on CockpitApplicationServiceException {
      rethrow;
    } on ArgumentError catch (error) {
      throw CockpitApplicationServiceException(
        code: 'invalidLaunchConfiguration',
        message: error.message,
        details: <String, Object?>{
          if (error.name != null) 'field': error.name,
          if (error.invalidValue != null) 'value': error.invalidValue,
        },
      );
    }
  }

  final List<String> dartDefines;
  final List<String> dartDefineFromFiles;
  final List<String> flutterArgs;
  final List<String> flutterCommand;
  final Map<String, String> environment;
  final bool enableInteractionRecorder;

  bool get isEmpty =>
      dartDefines.isEmpty &&
      dartDefineFromFiles.isEmpty &&
      flutterArgs.isEmpty &&
      flutterCommand.isEmpty &&
      environment.isEmpty &&
      !enableInteractionRecorder;

  Map<String, String>? get processEnvironment => environment.isEmpty
      ? null
      : Map<String, String>.unmodifiable(environment);

  CockpitFlutterLaunchConfiguration withManagedEnvironment(
    Map<String, String> managedEnvironment,
  ) {
    final invalidNames = managedEnvironment.keys
        .where(
          (name) => !_reservedEnvironmentNames.contains(name.toUpperCase()),
        )
        .toList(growable: false);
    if (invalidNames.isNotEmpty) {
      throw ArgumentError.value(
        invalidNames,
        'managedEnvironment',
        'Only cockpit-managed environment variables are allowed.',
      );
    }
    final conflicts = environment.keys
        .where((name) => _reservedEnvironmentNames.contains(name.toUpperCase()))
        .toList(growable: false);
    if (conflicts.isNotEmpty) {
      throw CockpitApplicationServiceException(
        code: 'invalidLaunchConfiguration',
        message: 'TMPDIR, TMP, and TEMP are managed by cockpit development.',
        details: <String, Object?>{'fields': conflicts},
      );
    }
    return CockpitFlutterLaunchConfiguration._(
      dartDefines: dartDefines,
      dartDefineFromFiles: dartDefineFromFiles,
      flutterArgs: flutterArgs,
      flutterCommand: flutterCommand,
      enableInteractionRecorder: enableInteractionRecorder,
      environment: Map<String, String>.unmodifiable(<String, String>{
        ...environment,
        ...managedEnvironment,
      }),
    );
  }

  Future<void> validateProjectFiles(String projectDir) async {
    if (dartDefineFromFiles.isEmpty) return;
    final requestedRoot = p.normalize(p.absolute(projectDir));
    late final String canonicalRoot;
    try {
      canonicalRoot = p.normalize(
        await Directory(requestedRoot).resolveSymbolicLinks(),
      );
    } on FileSystemException {
      throw const CockpitApplicationServiceException(
        code: 'invalidLaunchConfiguration',
        message: 'The Flutter project directory is unavailable.',
      );
    }
    for (final value in dartDefineFromFiles) {
      final relative = p.normalize(value);
      if (p.isAbsolute(value) ||
          relative == '.' ||
          relative == '..' ||
          relative.startsWith('../') ||
          relative.startsWith('..${p.separator}')) {
        throw CockpitApplicationServiceException(
          code: 'invalidLaunchConfiguration',
          message: 'Dart define files must be project-relative files.',
          details: <String, Object?>{'field': 'dartDefineFromFiles'},
        );
      }
      final requestedPath = p.normalize(p.join(requestedRoot, relative));
      final expectedCanonicalPath = p.normalize(
        p.join(canonicalRoot, relative),
      );
      if (!p.isWithin(requestedRoot, requestedPath) ||
          !p.isWithin(canonicalRoot, expectedCanonicalPath) ||
          await FileSystemEntity.type(requestedPath, followLinks: false) !=
              FileSystemEntityType.file) {
        throw CockpitApplicationServiceException(
          code: 'invalidLaunchConfiguration',
          message: 'A Dart define file is missing or outside the project.',
          details: <String, Object?>{'field': 'dartDefineFromFiles'},
        );
      }
      late final String canonicalPath;
      try {
        canonicalPath = p.normalize(
          await File(requestedPath).resolveSymbolicLinks(),
        );
      } on FileSystemException {
        throw CockpitApplicationServiceException(
          code: 'invalidLaunchConfiguration',
          message: 'A Dart define file is unavailable.',
          details: <String, Object?>{'field': 'dartDefineFromFiles'},
        );
      }
      if (!p.equals(canonicalPath, expectedCanonicalPath)) {
        throw CockpitApplicationServiceException(
          code: 'invalidLaunchConfiguration',
          message: 'Dart define files must not traverse symbolic links.',
          details: <String, Object?>{'field': 'dartDefineFromFiles'},
        );
      }
    }
  }

  List<String> toFlutterArguments() => <String>[
    for (final define in dartDefines) '--dart-define=$define',
    for (final path in dartDefineFromFiles) '--dart-define-from-file=$path',
    ...flutterArgs,
  ];

  /// Resolves the flutter invocation as an argv prefix. When [flutterCommand]
  /// is empty the single-element fallback executable is used; otherwise the
  /// validated prefix replaces the bare `flutter` call (for example
  /// `["fvm", "flutter"]` or `["dartq", "flutter"]`).
  List<String> resolveFlutterCommand(String fallbackExecutable) =>
      flutterCommand.isEmpty
      ? <String>[fallbackExecutable]
      : List<String>.unmodifiable(flutterCommand);

  Map<String, Object?> toJson({bool includeEnvironmentValues = false}) =>
      <String, Object?>{
        if (dartDefines.isNotEmpty) 'dartDefines': dartDefines,
        if (dartDefineFromFiles.isNotEmpty)
          'dartDefineFromFiles': dartDefineFromFiles,
        if (flutterArgs.isNotEmpty) 'flutterArgs': flutterArgs,
        if (flutterCommand.isNotEmpty) 'flutterCommand': flutterCommand,
        if (environment.isNotEmpty)
          if (includeEnvironmentValues)
            'environment': environment
          else
            'environmentKeys': environment.keys.toList(growable: false),
        if (enableInteractionRecorder) 'enableInteractionRecorder': true,
      };

  static List<String> _normalizeDartDefines(Iterable<String> values) {
    return _normalizeNonEmptyList(values, fieldName: 'dartDefines')
        .map((value) {
          final separatorIndex = value.indexOf('=');
          if (separatorIndex <= 0) {
            throw ArgumentError.value(
              value,
              'dartDefines',
              'Entries must use KEY=VALUE syntax.',
            );
          }
          final key = value.substring(0, separatorIndex);
          if (key.startsWith(_reservedDartDefinePrefix)) {
            throw ArgumentError.value(
              key,
              'dartDefines',
              'FLUTTER_COCKPIT_* remote-control defines are reserved.',
            );
          }
          return value;
        })
        .toList(growable: false);
  }

  static List<String> _normalizeFlutterArgs(Iterable<String> values) {
    return _normalizeNonEmptyList(values, fieldName: 'flutterArgs')
        .map((value) {
          final optionName = _flutterArgOptionName(value);
          if (_reservedFlutterArgs.contains(optionName)) {
            throw ArgumentError.value(
              value,
              'flutterArgs',
              'This Flutter argument is managed by cockpit. Use the structured launch options instead.',
            );
          }
          return value;
        })
        .toList(growable: false);
  }

  static String _flutterArgOptionName(String value) {
    final equalsIndex = value.indexOf('=');
    final whitespaceIndex = value.indexOf(RegExp(r'\s'));
    final separatorIndex = switch ((equalsIndex, whitespaceIndex)) {
      (final equals, final whitespace) when equals < 0 => whitespace,
      (final equals, final whitespace) when whitespace < 0 => equals,
      (final equals, final whitespace) =>
        equals < whitespace ? equals : whitespace,
    };
    return separatorIndex < 0 ? value : value.substring(0, separatorIndex);
  }

  static List<String> _normalizeNonEmptyList(
    Iterable<String> values, {
    required String fieldName,
  }) {
    return values
        .map((value) {
          final trimmed = value.trim();
          if (trimmed.isEmpty) {
            throw ArgumentError.value(
              value,
              fieldName,
              'Entries cannot be empty.',
            );
          }
          return trimmed;
        })
        .toList(growable: false);
  }

  static Map<String, String> _normalizeEnvironment(Map<String, String> values) {
    final normalized = <String, String>{};
    for (final entry in values.entries) {
      final key = entry.key.trim();
      if (key.isEmpty || key.contains('=') || key.contains('\u0000')) {
        throw ArgumentError.value(
          entry.key,
          'environment',
          'Environment variable names cannot be empty or contain "=" or NUL.',
        );
      }
      final upper = key.toUpperCase();
      if (_blockedEnvironmentNames.contains(upper) ||
          _blockedEnvironmentPrefixes.any(upper.startsWith)) {
        throw ArgumentError.value(
          entry.key,
          'environment',
          'Environment variable "$key" is blocked for security or cockpit management.',
        );
      }
      if (entry.value.contains('\u0000')) {
        throw ArgumentError.value(
          entry.key,
          'environment',
          'Environment variable values cannot contain NUL.',
        );
      }
      normalized[key] = entry.value;
    }
    return Map<String, String>.unmodifiable(normalized);
  }

  static List<String> _readStringList(Map<String, Object?> json, String key) {
    final value = json[key];
    if (value == null) {
      return const <String>[];
    }
    if (value is! List<Object?>) {
      throw const CockpitApplicationServiceException(
        code: 'invalidLaunchConfiguration',
        message: 'Launch configuration list fields must be arrays.',
      );
    }
    if (value.length > 1024) {
      throw const CockpitApplicationServiceException(
        code: 'invalidLaunchConfiguration',
        message: 'Launch configuration arrays are limited to 1024 entries.',
      );
    }
    return value
        .map((entry) {
          if (entry is! String) {
            throw const CockpitApplicationServiceException(
              code: 'invalidLaunchConfiguration',
              message: 'Launch configuration arrays must contain only strings.',
            );
          }
          return entry;
        })
        .toList(growable: false);
  }

  static Map<String, String> _readStringMap(
    Map<String, Object?> json,
    String key,
  ) {
    final value = json[key];
    if (value == null) {
      return const <String, String>{};
    }
    if (value is! Map<Object?, Object?>) {
      throw const CockpitApplicationServiceException(
        code: 'invalidLaunchConfiguration',
        message: 'Launch configuration environment must be an object.',
      );
    }
    if (value.length > 1024) {
      throw const CockpitApplicationServiceException(
        code: 'invalidLaunchConfiguration',
        message: 'Launch configuration environment is limited to 1024 entries.',
      );
    }
    final result = <String, String>{};
    for (final entry in value.entries) {
      final entryKey = entry.key;
      final entryValue = entry.value;
      if (entryKey is! String || entryValue is! String) {
        throw const CockpitApplicationServiceException(
          code: 'invalidLaunchConfiguration',
          message: 'Launch configuration environment values must be strings.',
        );
      }
      result[entryKey] = entryValue;
    }
    return result;
  }

  static bool _readBoolean(Map<String, Object?> json, String key) {
    final value = json[key];
    if (value == null) {
      return false;
    }
    if (value is! bool) {
      throw CockpitApplicationServiceException(
        code: 'invalidLaunchConfiguration',
        message: 'Launch configuration boolean fields must be booleans.',
        details: <String, Object?>{'field': key},
      );
    }
    return value;
  }
}

List<String> cockpitBuildFlutterLaunchArguments({
  required CockpitFlutterLaunchConfiguration userConfiguration,
  required Iterable<String> internalArguments,
}) {
  return <String>[
    ...userConfiguration.toFlutterArguments(),
    ...internalArguments,
  ];
}

List<String> cockpitBuildRemoteControlDartDefineArguments({
  required String host,
  required int port,
  required String flutterVersion,
  String? launchId,
  String? authTokenDartDefineFile,
  bool awaitBootstrap = false,
  bool disableHttpNetworkObserver = false,
  bool disableRuntimeObserver = false,
  bool enableInteractionRecorder = false,
}) {
  return <String>[
    '--dart-define=FLUTTER_COCKPIT_REMOTE_ENABLED=true',
    '--dart-define=FLUTTER_COCKPIT_REMOTE_HOST=$host',
    '--dart-define=FLUTTER_COCKPIT_REMOTE_PORT=$port',
    if (launchId case final value? when value.isNotEmpty)
      '--dart-define=FLUTTER_COCKPIT_REMOTE_LAUNCH_ID=$value',
    if (authTokenDartDefineFile case final value? when value.isNotEmpty)
      '--dart-define-from-file=$value',
    if (awaitBootstrap) '--dart-define=FLUTTER_COCKPIT_AWAIT_BOOTSTRAP=true',
    if (disableHttpNetworkObserver)
      '--dart-define=FLUTTER_COCKPIT_ENABLE_HTTP_NETWORK_OBSERVER=false',
    if (disableRuntimeObserver)
      '--dart-define=FLUTTER_COCKPIT_ENABLE_RUNTIME_OBSERVER=false',
    if (enableInteractionRecorder)
      '--dart-define=FLUTTER_COCKPIT_ENABLE_INTERACTION_RECORDER=true',
    '--dart-define=FLUTTER_COCKPIT_FLUTTER_VERSION=$flutterVersion',
  ];
}

List<String> cockpitParseFlutterArgumentString(String value) {
  final tokens = <String>[];
  final buffer = StringBuffer();
  String? quote;

  void flushToken() {
    if (buffer.isEmpty) {
      return;
    }
    tokens.add(buffer.toString());
    buffer.clear();
  }

  for (var index = 0; index < value.length; index += 1) {
    final char = value[index];
    if (quote != null) {
      if (char == quote) {
        quote = null;
        continue;
      }
      if (quote == '"' &&
          char == r'\' &&
          index + 1 < value.length &&
          (value[index + 1] == '"' || value[index + 1] == r'\')) {
        index += 1;
        buffer.write(value[index]);
        continue;
      }
      buffer.write(char);
      continue;
    }

    if (char.trim().isEmpty) {
      flushToken();
      continue;
    }
    if (char == '"' || char == "'") {
      quote = char;
      continue;
    }
    buffer.write(char);
  }

  if (quote != null) {
    throw ArgumentError.value(
      value,
      'flutterArgs',
      'Quoted Flutter arguments must be closed.',
    );
  }
  flushToken();
  if (tokens.isEmpty) {
    throw ArgumentError.value(value, 'flutterArgs', 'Entries cannot be empty.');
  }
  return tokens;
}
