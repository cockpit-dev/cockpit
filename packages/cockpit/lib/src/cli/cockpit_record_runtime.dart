import 'dart:io';

import 'package:path/path.dart' as p;

import '../application/cockpit_interaction_recording_service.dart';
import 'cockpit_cli_runtime.dart';
import 'cockpit_cli_session_handles.dart';
import 'cockpit_dev_runtime.dart';

typedef CockpitRecordArtifactReader =
    Future<List<int>> Function(
      CockpitCliSessionHandle session, {
      required String artifactId,
      required String name,
      required String mediaType,
    });

/// Resolves the interaction recorder service behind the `record` command
/// group.
///
/// Session resolution mirrors `cockpit dev` exactly: the bound CLI session
/// handle is reconciled through the supervisor `session.development.get`
/// operation, then every recorder call executes the matching `recorder.*`
/// workspace operation, which the worker proxies to the app — the app's
/// bridge address never leaves the worker. `--endpoint` bypasses the
/// supervisor for apps launched outside a development session.
final class CockpitRecordRuntime {
  CockpitRecordRuntime(
    this.runtime,
    this.dev, {
    CockpitRecordArtifactReader? artifactReader,
  }) : _artifactReader = artifactReader;

  final CockpitCliRuntime runtime;
  final CockpitDevRuntime dev;
  final CockpitRecordArtifactReader? _artifactReader;

  /// Resolves the recording service for one recorder operation.
  ///
  /// Returns the service, or the exit code of the failure envelope that was
  /// already written.
  Future<(CockpitInteractionRecordingService?, int)> resolve({
    required String action,
    String? session,
    String? endpoint,
    String? token,
  }) async {
    if (token != null && endpoint == null) {
      throw const FormatException('--token can only be used with --endpoint.');
    }
    if (endpoint != null) {
      return (
        CockpitInteractionRecordingService.forBaseUri(
          _endpointUri(endpoint),
          authToken: token ?? '',
          requestTimeout: runtime.operationTimeout,
        ),
        cockpitSuccessExitCode,
      );
    }
    final handle = await runtime.resolveDevelopmentSession(session);
    final read = await dev.invokeRead(
      handle,
      'session.development.get',
      const <String, Object?>{},
    );
    final unavailable = read.unavailable;
    if (unavailable != null) {
      return (
        null,
        await dev.writeUnavailable(action: action, resolution: unavailable),
      );
    }
    final result = read.result!;
    if (!dev.operationSucceeded(result)) {
      return (
        null,
        await dev.writeOperation(
          action: action,
          session: read.session,
          result: result,
          state: result.output,
          changed: read.changed,
        ),
      );
    }
    final resolved = read.session;
    return (
      CockpitInteractionRecordingService.forOperations(
        execute: (kind, input) => dev.invoke(resolved, kind, input),
        sessionId: resolved.sessionId,
        artifactReader:
            ({
              required String artifactId,
              required String name,
              required String mediaType,
            }) => (_artifactReader ?? _readArtifactBytes)(
              resolved,
              artifactId: artifactId,
              name: name,
              mediaType: mediaType,
            ),
      ),
      cockpitSuccessExitCode,
    );
  }

  Future<List<int>> _readArtifactBytes(
    CockpitCliSessionHandle session, {
    required String artifactId,
    required String name,
    required String mediaType,
  }) async {
    final tempDir = await Directory.systemTemp.createTemp(
      'cockpit-record-artifact-',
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
}

Uri _endpointUri(String raw) {
  final uri = Uri.tryParse(raw.trim());
  final scheme = uri?.scheme.toLowerCase();
  if (uri == null ||
      (scheme != 'http' && scheme != 'https') ||
      uri.host.isEmpty) {
    throw const FormatException('--endpoint must be an absolute http(s) URL.');
  }
  return uri;
}
