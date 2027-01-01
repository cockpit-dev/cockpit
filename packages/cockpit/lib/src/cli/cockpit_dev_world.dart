import 'dart:convert';
import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;

import '../application/cockpit_world_capture_service.dart';
import '../foundation/cockpit_world_document.dart';
import 'cockpit_cli_runtime.dart';
import 'cockpit_cli_session_handles.dart';
import 'cockpit_dev_runtime.dart';

typedef CockpitDevWorldArtifactReader =
    Future<List<int>> Function(
      CockpitCliSessionHandle session, {
      required String artifactId,
      required String name,
      required String mediaType,
    });

/// Applies, clears, captures, and reports the deterministic world of a dev
/// session.
final class CockpitDevWorldService {
  CockpitDevWorldService(
    this.runtime,
    this.dev, {
    CockpitDevWorldArtifactReader? artifactReader,
  }) : _artifactReader = artifactReader;

  final CockpitCliRuntime runtime;
  final CockpitDevRuntime dev;
  final CockpitDevWorldArtifactReader? _artifactReader;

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
    String? sourceFile,
  }) => _change(
    sessionReference,
    kind: 'world.apply',
    input: <String, Object?>{...world.toJson(), if (!persist) 'persist': false},
    changed: 'applied',
    sourceFile: sourceFile,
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

  /// Captures live HTTP exchanges from `network.read` + `network.body` into a
  /// redacted, deduplicated `cockpit.world/v1` YAML document.
  Future<int> capture({
    required String? sessionReference,
    String? name,
    String? out,
    Set<String> excludedHosts = const <String>{},
    bool includeBinary = false,
    bool includeAssets = false,
  }) async {
    if (includeAssets && out == null) {
      throw const FormatException(
        '--include-assets requires --out so asset files can be written next '
        'to the world YAML.',
      );
    }
    final read = await dev.invokeRead(
      await runtime.resolveDevelopmentSession(sessionReference),
      'network.read',
      const <String, Object?>{'includeEntries': true, 'maxEntries': 100},
      accepts: dev.diagnosticReadSucceeded,
    );
    final unavailable = read.unavailable;
    if (unavailable != null) {
      return dev.writeUnavailable(action: 'world', resolution: unavailable);
    }
    final session = read.session;
    final networkResult = read.result!;
    if (!dev.diagnosticReadSucceeded(networkResult)) {
      return dev.writeOperation(
        action: 'world',
        session: session,
        result: networkResult,
        state: networkResult.output,
        changed: 'none',
      );
    }

    final rawEntries = networkResult.output?['entries'];
    final exchanges = <CockpitCapturedHttpExchange>[];
    if (rawEntries is List<Object?>) {
      for (final raw in rawEntries) {
        if (raw is! Map<Object?, Object?>) {
          continue;
        }
        final entry = CockpitNetworkEntry.fromJson(
          Map<String, Object?>.from(raw),
        );
        if (entry.protocol != CockpitNetworkProtocol.http) {
          continue;
        }
        final uri = Uri.tryParse(entry.uri);
        if (uri == null) {
          continue;
        }
        var responseBody = entry.responseBodyPreview;
        List<int>? responseBodyBytes;
        var truncated = entry.responseBodyTruncated;
        var isBinary = false;
        final status = entry.statusCode;
        final needsBody =
            entry.world == null &&
            status != null &&
            status >= 200 &&
            status <= 599 &&
            status != 204 &&
            status != 304 &&
            (uri.isScheme('http') || uri.isScheme('https'));
        if (needsBody) {
          final fetched = await _fetchResponseBody(session, entry.requestId);
          if (fetched != null) {
            responseBody = fetched.text;
            responseBodyBytes = fetched.bytes;
            isBinary = fetched.isBinary;
            truncated = fetched.truncated;
          }
        }
        exchanges.add(
          CockpitCapturedHttpExchange(
            requestId: entry.requestId,
            method: entry.method,
            uri: uri,
            statusCode: entry.statusCode,
            responseHeaders: entry.responseHeaders,
            responseBody: responseBody,
            responseBodyBytes: responseBodyBytes,
            responseBodyTruncated: truncated,
            isBinary: isBinary,
            worldAnswered: entry.world != null,
          ),
        );
      }
    }

    final worldName = name ?? 'captured-${session.handleId}';
    final result = cockpitBuildCapturedWorld(
      worldName: worldName,
      exchanges: exchanges,
      excludedHosts: excludedHosts,
      includeBinary: includeBinary,
      includeAssets: includeAssets,
    );

    String? writtenPath;
    if (out != null) {
      final targetPath = p.normalize(
        p.isAbsolute(out) ? out : p.join(runtime.workingDirectory, out),
      );
      final file = File(targetPath);
      await file.parent.create(recursive: true);
      await file.writeAsString(result.yaml, flush: true);
      for (final asset in result.assets) {
        final assetFile = File(
          p.join(p.dirname(targetPath), asset.relativePath),
        );
        await assetFile.parent.create(recursive: true);
        await assetFile.writeAsBytes(asset.bytes, flush: true);
      }
      writtenPath = _displayPath(targetPath);
    }

    return dev.writeEnvelope(
      action: 'world',
      session: session,
      ok: true,
      state: <String, Object?>{
        'world': result.world.world,
        'ruleCount': result.world.http.length,
        'includedExchangeCount': result.includedExchangeCount,
        'skippedCount': result.skipped.length,
        if (result.assets.isNotEmpty) 'assetCount': result.assets.length,
        if (result.skipped.isNotEmpty)
          'skipped': result.skipped
              .map((item) => item.toJson())
              .toList(growable: false),
        'out': ?writtenPath,
        'yaml': result.yaml,
      },
      changed: writtenPath != null ? 'captured' : read.changed,
      evidence: writtenPath == null
          ? const <String, Object?>{}
          : <String, Object?>{'world': writtenPath},
    );
  }

  Future<({String? text, List<int>? bytes, bool isBinary, bool truncated})?>
  _fetchResponseBody(CockpitCliSessionHandle session, String requestId) async {
    final captured = await dev.invoke(
      session,
      'network.body',
      <String, Object?>{
        'sessionId': session.sessionId,
        'requestId': requestId,
        'body': 'response',
      },
    );
    if (!dev.operationSucceeded(captured)) {
      return null;
    }
    final output = captured.output;
    if (output?['continuing'] == true) {
      return (text: null, bytes: null, isBinary: false, truncated: true);
    }
    final responsePart = output?['response'];
    final responseMap = responsePart is Map<Object?, Object?>
        ? responsePart
        : null;
    final artifactValue = responseMap?['artifact'];
    final artifactMap = artifactValue is Map<Object?, Object?>
        ? artifactValue
        : null;
    final referenceValue = artifactMap?['artifactRef'];
    final reference = referenceValue is Map<Object?, Object?>
        ? referenceValue
        : null;
    final artifactId = reference?['artifactId'];
    final name = reference?['name'];
    final mediaType = reference?['mediaType'];
    if (artifactId is! String || name is! String || mediaType is! String) {
      return null;
    }
    final bytes = await (_artifactReader ?? _readArtifactBytes)(
      session,
      artifactId: artifactId,
      name: name,
      mediaType: mediaType,
    );
    try {
      final decoded = utf8.decode(bytes, allowMalformed: false);
      final isBinary = decoded.contains('\u0000');
      return (
        text: decoded,
        bytes: isBinary ? bytes : null,
        isBinary: isBinary,
        truncated: false,
      );
    } on FormatException {
      return (text: null, bytes: bytes, isBinary: true, truncated: false);
    }
  }

  Future<List<int>> _readArtifactBytes(
    CockpitCliSessionHandle session, {
    required String artifactId,
    required String name,
    required String mediaType,
  }) async {
    final tempDir = await Directory.systemTemp.createTemp(
      'cockpit-world-capture-',
    );
    try {
      final destination = File(p.join(tempDir.path, p.basename(name)));
      final receipt = await (await runtime.client())
          .downloadDevelopmentArtifactToFile(
            workspaceId: session.workspaceId,
            sessionId: session.sessionId,
            artifactId: artifactId,
            mediaType: mediaType,
            destination: destination,
          );
      return await receipt.file.readAsBytes();
    } finally {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    }
  }

  Future<int> _change(
    String? sessionReference, {
    required String kind,
    required Map<String, Object?> input,
    required String changed,
    String? sourceFile,
  }) async {
    var session = await runtime.resolveDevelopmentSession(sessionReference);
    final resolution = await dev.reconcile(session, allowRelaunch: true);
    if (!resolution.ready) {
      return dev.writeUnavailable(action: 'world', resolution: resolution);
    }
    session = resolution.session;
    final relativeSourceFile = sourceFile == null
        ? null
        : _workspaceRelativeSourceFile(sourceFile, session);
    final result = await dev.invoke(session, kind, <String, Object?>{
      'sessionId': session.sessionId,
      ...input,
      'sourceFile': ?relativeSourceFile,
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

  String? _workspaceRelativeSourceFile(
    String rawPath,
    CockpitCliSessionHandle session,
  ) {
    final absolute = p.normalize(
      p.isAbsolute(rawPath)
          ? rawPath
          : p.join(runtime.workingDirectory, rawPath),
    );
    final root = session.projectPath ?? runtime.workingDirectory;
    try {
      final canonicalFile = p.normalize(
        File(absolute).resolveSymbolicLinksSync(),
      );
      final canonicalRoot = p.normalize(
        Directory(root).resolveSymbolicLinksSync(),
      );
      if (!p.isWithin(canonicalRoot, canonicalFile)) {
        return null;
      }
      return p.posix.joinAll(
        p.split(p.relative(canonicalFile, from: canonicalRoot)),
      );
    } on FileSystemException {
      return null;
    }
  }
}

const Set<String> _worldExtensions = <String>{'.yaml', '.yml', '.json'};
