import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;

import '../foundation/cockpit_world_document.dart';
import 'cockpit_cli_runtime.dart';
import 'cockpit_cli_session_handles.dart';
import 'cockpit_dev_runtime.dart';

/// Applies, clears, and reports the deterministic world of a dev session.
final class CockpitDevWorldService {
  CockpitDevWorldService(this.runtime, this.dev);

  final CockpitCliRuntime runtime;
  final CockpitDevRuntime dev;

  /// Reads and decodes a `cockpit.world/v1` document from [file] or [input].
  CockpitWorld world(String? file, String? input) {
    if (file != null && input != null) {
      throw const FormatException('Pass only one of --file and --input.');
    }
    if (file == null && input == null) {
      throw const FormatException('Pass either --file or --input.');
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
          'World file is not readable',
          file,
          error.osError,
        );
      }
    }
    return cockpitDecodeWorld(source, path: path);
  }

  /// Applies [world] to the target session (persisted for future launches
  /// unless [persist] is false).
  Future<int> apply(
    CockpitWorld world, {
    required String? sessionReference,
    bool persist = true,
  }) => _change(
    sessionReference,
    kind: 'world.apply',
    input: <String, Object?>{...world.toJson(), if (!persist) 'persist': false},
    changed: 'applied',
  );

  /// Clears the active world, withdrawing the persisted declaration offline
  /// when no live session is currently running.
  Future<int> clear({
    required String? sessionReference,
    bool persist = true,
  }) async {
    var session = await runtime.resolveDevelopmentSession(sessionReference);
    final resolution = await dev.reconcile(session, allowRelaunch: false);
    if (!resolution.ready) {
      final targetId = session.targetId;
      if (!persist || targetId == null || targetId.isEmpty) {
        return dev.writeUnavailable(action: 'world', resolution: resolution);
      }
      final result = await dev.invoke(session, 'world.clear', <String, Object?>{
        'targetId': targetId,
        'persist': true,
      });
      final ok = dev.operationSucceeded(result);
      final failure = result.failure?.primary;
      return dev.writeEnvelope(
        action: 'world',
        session: session,
        ok: ok,
        state: result.output,
        changed: ok && result.output?['changed'] == true ? 'cleared' : 'none',
        errors: ok
            ? const <Object?>[]
            : dev.operationErrors(<CockpitOperationResult>[result]),
        failureExitCode: failure == null
            ? cockpitDataExitCode
            : cockpitExitCodeFor(failure),
      );
    }
    session = resolution.session;
    final result = await dev.invoke(session, 'world.clear', <String, Object?>{
      'sessionId': session.sessionId,
      if (!persist) 'persist': false,
    });
    final ok = dev.operationSucceeded(result);
    final failure = result.failure?.primary;
    return dev.writeEnvelope(
      action: 'world',
      session: session,
      ok: ok,
      state: result.output,
      changed: resolution.changed != 'none'
          ? resolution.changed
          : ok && result.output?['changed'] == true
          ? 'cleared'
          : 'none',
      errors: ok
          ? const <Object?>[]
          : dev.operationErrors(<CockpitOperationResult>[result]),
      next: ok
          ? null
          : 'cockpit dev world status --session ${session.handleId}',
      failureExitCode: failure == null
          ? cockpitDataExitCode
          : cockpitExitCodeFor(failure),
    );
  }

  /// Reports active world state, transports, rule hits, and available files.
  Future<int> status({required String? sessionReference}) async {
    final read = await dev.invokeRead(
      await runtime.resolveDevelopmentSession(sessionReference),
      'world.status',
      const <String, Object?>{},
      accepts: dev.diagnosticReadSucceeded,
    );
    final unavailable = read.unavailable;
    if (unavailable != null) {
      return dev.writeUnavailable(action: 'world', resolution: unavailable);
    }
    final worldResult = read.result!;
    if (!dev.diagnosticReadSucceeded(worldResult)) {
      return dev.writeOperation(
        action: 'world',
        session: read.session,
        result: worldResult,
        state: worldResult.output,
        changed: 'none',
      );
    }
    final state = worldResult.output ?? const <String, Object?>{};
    final worlds = await _worlds(read.session);
    final applicable = worlds.where((item) => item['name'] != null).toList();
    return dev.writeEnvelope(
      action: 'world',
      session: read.session,
      ok: true,
      state: <String, Object?>{'available': true, ...state, 'worlds': worlds},
      changed: read.changed,
      next: state['active'] != true && applicable.isNotEmpty
          ? 'cockpit dev world apply --file '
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
      return dev.writeUnavailable(action: 'world', resolution: resolution);
    }
    session = resolution.session;
    final result = await dev.invoke(session, kind, <String, Object?>{
      'sessionId': session.sessionId,
      ...input,
    });
    final ok = dev.operationSucceeded(result);
    final failure = result.failure?.primary;
    return dev.writeEnvelope(
      action: 'world',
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
      next: ok
          ? null
          : 'cockpit dev world status --session ${session.handleId}',
      failureExitCode: failure == null
          ? cockpitDataExitCode
          : cockpitExitCodeFor(failure),
    );
  }

  Future<List<Map<String, Object?>>> _worlds(
    CockpitCliSessionHandle session,
  ) async {
    final directory = Directory(_worldDirectory(session));
    if (!await directory.exists()) return const <Map<String, Object?>>[];
    final files =
        directory
            .listSync()
            .whereType<File>()
            .where((file) => _worldExtensions.contains(p.extension(file.path)))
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

  String _worldDirectory(CockpitCliSessionHandle session) {
    final project = session.projectPath ?? runtime.workingDirectory;
    final entrypoint = session.entrypoint;
    final shell = entrypoint != null && p.posix.dirname(entrypoint) == '.'
        ? project
        : p.join(project, 'cockpit');
    return p.join(shell, 'worlds');
  }

  Future<Map<String, Object?>> _describe(File file) async {
    try {
      return <String, Object?>{
        'name': cockpitDecodeWorld(
          await file.readAsString(),
          path: _displayPath(file.path),
        ).world,
      };
    } on FormatException catch (error) {
      return <String, Object?>{'error': error.message};
    } on FileSystemException {
      return const <String, Object?>{
        'error': 'The world file is not readable.',
      };
    }
  }

  String _displayPath(String path) {
    final relative = p.relative(path, from: runtime.workingDirectory);
    return relative.startsWith('..') ? path : p.normalize(relative);
  }
}

const Set<String> _worldExtensions = <String>{'.yaml', '.yml', '.json'};
