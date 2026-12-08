import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;

import '../foundation/cockpit_mock_scenario_document.dart';
import 'cockpit_cli_runtime.dart';
import 'cockpit_cli_session_handles.dart';
import 'cockpit_dev_runtime.dart';

/// Applies, clears, and reports the mock scenario of one development session.
final class CockpitDevMockService {
  CockpitDevMockService(this.runtime, this.dev);

  final CockpitCliRuntime runtime;
  final CockpitDevRuntime dev;

  /// Reads the scenario from [file] or [input], which are mutually exclusive,
  /// and validates it before any session is touched.
  CockpitMockScenario scenario(String? file, String? input) {
    if (file != null && input != null) {
      throw const FormatException('Pass only one of --file and --input.');
    }
    final String source;
    final String path;
    if (file == null) {
      source = input!;
      path = r'$';
    } else {
      path = file;
      final absolute = p.normalize(
        p.isAbsolute(file) ? file : p.join(runtime.workingDirectory, file),
      );
      try {
        source = File(absolute).readAsStringSync();
      } on FileSystemException catch (error) {
        throw FileSystemException(
          'Mock scenario file is not readable',
          file,
          error.osError,
        );
      }
    }
    return cockpitDecodeMockScenario(source, path: path);
  }

  /// Makes [scenario] answer the session's HTTP traffic.
  ///
  /// The change is what the next launch of the target starts with, unless
  /// [persist] is false, which keeps it to this run of the application.
  Future<int> apply(
    CockpitMockScenario scenario, {
    required String? sessionReference,
    bool persist = true,
  }) => _change(
    sessionReference,
    kind: 'mock.apply',
    input: <String, Object?>{
      ...scenario.toJson(),
      if (!persist) 'persist': false,
    },
    changed: 'applied',
  );

  /// Lets the session reach the real network again.
  ///
  /// Like [apply], the change is kept for the next launch unless [persist] is
  /// false.
  Future<int> clear({required String? sessionReference, bool persist = true}) =>
      _change(
        sessionReference,
        kind: 'mock.clear',
        input: <String, Object?>{if (!persist) 'persist': false},
        changed: 'cleared',
      );

  /// Reports whether the session can mock, what it is mocking, and which
  /// scenario files the project's `mocks/` directory offers.
  Future<int> status({required String? sessionReference}) async {
    final read = await dev.invokeRead(
      await runtime.resolveDevelopmentSession(sessionReference),
      'network.read',
      const <String, Object?>{'includeEntries': false},
      accepts: dev.diagnosticReadSucceeded,
    );
    final unavailable = read.unavailable;
    if (unavailable != null) {
      return dev.writeUnavailable(action: 'mock', resolution: unavailable);
    }
    final network = read.result!;
    if (!dev.diagnosticReadSucceeded(network)) {
      return dev.writeOperation(
        action: 'mock',
        session: read.session,
        result: network,
        state: network.output,
        changed: 'none',
      );
    }
    final mock = network.output?['mock'];
    final state = mock is Map<Object?, Object?> ? mock : null;
    final declared = network.output?['declaredMock'];
    final scenarios = await _scenarios(read.session);
    final applicable = scenarios
        .where((scenario) => scenario['name'] != null)
        .toList();
    return dev.writeEnvelope(
      action: 'mock',
      session: read.session,
      ok: true,
      state: <String, Object?>{
        'available': state != null,
        if (state != null) ...Map<String, Object?>.from(state),
        // Only reported while the next launch would start from another
        // scenario than the one in effect.
        if (declared is String) 'declaredMock': declared,
        'scenarios': scenarios,
      },
      changed: read.changed,
      next: state != null && state['scenario'] == null && applicable.isNotEmpty
          ? 'cockpit dev mock --file '
                '${cockpitShellArgument(applicable.first['file']! as String)} '
                '--session ${read.session.handleId}'
          : null,
    );
  }

  Future<int> _change(
    String? sessionReference, {
    required String kind,
    required Map<String, Object?> input,
    required String changed,
  }) async {
    var session = await runtime.resolveDevelopmentSession(sessionReference);
    final resolution = await dev.reconcile(session, allowRelaunch: true);
    if (!resolution.ready) {
      return dev.writeUnavailable(action: 'mock', resolution: resolution);
    }
    session = resolution.session;
    final result = await dev.invoke(session, kind, <String, Object?>{
      'sessionId': session.sessionId,
      ...input,
    });
    final ok = dev.operationSucceeded(result);
    final failure = result.failure?.primary;
    return dev.writeEnvelope(
      action: 'mock',
      session: session,
      ok: ok,
      state: result.output,
      changed: resolution.changed != 'none'
          ? resolution.changed
          : ok && result.output?['changed'] == true
          ? changed
          : 'none',
      errors: ok
          ? const <Object?>[]
          : dev.operationErrors(<CockpitOperationResult>[result]),
      next: ok ? null : 'cockpit dev mock --session ${session.handleId}',
      failureExitCode: failure == null
          ? cockpitDataExitCode
          : cockpitExitCodeFor(failure),
    );
  }

  /// The scenario files in the project's `mocks/` directory, in path order,
  /// each with the path `--file` accepts and either the name it declares or
  /// why it cannot be applied.
  Future<List<Map<String, Object?>>> _scenarios(
    CockpitCliSessionHandle session,
  ) async {
    final directory = Directory(_scenarioDirectory(session));
    if (!await directory.exists()) return const <Map<String, Object?>>[];
    final files =
        directory
            .listSync()
            .whereType<File>()
            .where(
              (file) => _scenarioExtensions.contains(p.extension(file.path)),
            )
            .toList()
          ..sort((left, right) => left.path.compareTo(right.path));
    return <Map<String, Object?>>[
      for (final file in files)
        <String, Object?>{
          'file': _displayPath(file.path),
          ...await _describe(file),
        },
    ];
  }

  /// Where a project keeps its scenario files: next to its Cockpit shell,
  /// which is the `cockpit/` directory of a Flutter project, or the project
  /// itself when its entrypoint is `main.dart` at the root.
  String _scenarioDirectory(CockpitCliSessionHandle session) {
    final project = session.projectPath ?? runtime.workingDirectory;
    final entrypoint = session.entrypoint;
    final shell = entrypoint != null && p.posix.dirname(entrypoint) == '.'
        ? project
        : p.join(project, 'cockpit');
    return p.join(shell, 'mocks');
  }

  /// The scenario name a file declares, or why it cannot be applied.
  Future<Map<String, Object?>> _describe(File file) async {
    try {
      return <String, Object?>{
        'name': cockpitDecodeMockScenario(
          await file.readAsString(),
          path: _displayPath(file.path),
        ).name,
      };
    } on FormatException catch (error) {
      return <String, Object?>{'error': error.message};
    } on FileSystemException {
      return const <String, Object?>{
        'error': 'The scenario file is not readable.',
      };
    }
  }

  /// A path as the user passes it on the command line: relative to the
  /// working directory, unless it lives outside it.
  String _displayPath(String path) {
    final relative = p.relative(path, from: runtime.workingDirectory);
    return relative.startsWith('..') ? path : p.normalize(relative);
  }
}

const Set<String> _scenarioExtensions = <String>{'.yaml', '.yml', '.json'};
