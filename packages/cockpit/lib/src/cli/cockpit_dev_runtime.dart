import 'dart:io';
import 'dart:async';
import 'dart:convert';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;

import '../application/cockpit_interactive_result_profile.dart';
import '../foundation/cockpit_home.dart';
import '../foundation/cockpit_ids.dart';
import '../supervisor/cockpit_supervisor_api_client.dart';
import '../supervisor/cockpit_supervisor_operation_catalog.dart';
import 'cockpit_cli_runtime.dart';
import 'cockpit_cli_output.dart';
import 'cockpit_cli_session_handles.dart';

typedef CockpitDevOperationInvoker =
    Future<CockpitOperationResult> Function(
      CockpitCliSessionHandle session,
      String kind,
      Map<String, Object?> input,
    );

typedef CockpitDevArtifactDownloader =
    Future<String> Function(
      CockpitCliSessionHandle session, {
      required String artifactId,
      required String name,
      required String mediaType,
    });

final class CockpitDevSessionResolution {
  const CockpitDevSessionResolution({
    required this.session,
    required this.ready,
    required this.changed,
    this.state,
    this.errors = const <Object?>[],
  });

  final CockpitCliSessionHandle session;
  final bool ready;
  final String changed;
  final Object? state;
  final List<Object?> errors;
}

final class CockpitDevReadResolution {
  const CockpitDevReadResolution({
    required this.session,
    required this.changed,
    this.result,
    this.unavailable,
  }) : assert((result == null) != (unavailable == null));

  final CockpitCliSessionHandle session;
  final String changed;
  final CockpitOperationResult? result;
  final CockpitDevSessionResolution? unavailable;
}

final class CockpitDevRuntime {
  CockpitDevRuntime(
    this.runtime, {
    CockpitDevOperationInvoker? operationInvoker,
    CockpitDevArtifactDownloader? artifactDownloader,
  }) : _operationInvoker = operationInvoker,
       _artifactDownloader = artifactDownloader;

  final CockpitCliRuntime runtime;
  final CockpitDevOperationInvoker? _operationInvoker;
  final CockpitDevArtifactDownloader? _artifactDownloader;
  final Map<String, Future<List<CockpitOperationDescriptor>>>
  _workspaceDescriptors = <String, Future<List<CockpitOperationDescriptor>>>{};

  bool operationSucceeded(CockpitOperationResult result) =>
      _operationSucceeded(result);

  bool diagnosticReadSucceeded(CockpitOperationResult result) =>
      _diagnosticReadSucceeded(result);

  List<Object?> operationErrors(Iterable<CockpitOperationResult> results) =>
      _operationErrors(results);

  Future<CockpitDevSessionResolution> reconcile(
    CockpitCliSessionHandle session, {
    required bool allowRelaunch,
  }) async {
    if (session.lifecycle == 'stopped') {
      return CockpitDevSessionResolution(
        session: session,
        ready: false,
        changed: 'none',
        state: const <String, Object?>{'lifecycle': 'stopped'},
      );
    }

    final queried = await invoke(
      session,
      'session.development.get',
      <String, Object?>{'sessionId': session.sessionId},
    );
    if (_operationSucceeded(queried)) {
      final resolved = await _bindQueriedSession(session, queried.output);
      if (resolved.lifecycle == 'ready') {
        return CockpitDevSessionResolution(
          session: resolved,
          ready: true,
          changed: _identitiesChanged(session, resolved)
              ? 'reconnected'
              : 'none',
          state: queried.output,
        );
      }
      if (resolved.lifecycle == 'connecting') {
        final reachability = _appReachability(queried.output);
        return CockpitDevSessionResolution(
          session: resolved,
          ready: false,
          changed: _identitiesChanged(session, resolved)
              ? 'reconnected'
              : 'none',
          state: queried.output,
          errors: <Object?>[
            <String, Object?>{
              'code': reachability == null
                  ? 'developmentTargetUnavailable'
                  : 'developmentSessionReconnecting',
              'message': reachability == null
                  ? 'The selected device or platform target is unavailable; '
                        'Cockpit cannot determine whether the Flutter '
                        'application is still running.'
                  : 'The Flutter application is running while Cockpit '
                        'reconnects its control bridge.',
              'retryable': true,
            },
          ],
        );
      }
      if (!allowRelaunch) {
        return CockpitDevSessionResolution(
          session: resolved,
          ready: false,
          changed: 'none',
          state: queried.output,
          errors: <Object?>[
            <String, Object?>{
              'code': resolved.lifecycle == 'stopped'
                  ? 'developmentSessionStopped'
                  : 'developmentSessionCrashed',
            },
          ],
        );
      }
      return _relaunch(resolved, priorState: queried.output);
    }

    final rebound = await _rebindLatestTargetSession(session);
    if (rebound != null) return rebound;
    final connecting = session.lifecycle == 'connecting'
        ? session
        : await _setLifecycle(session, 'connecting');
    return CockpitDevSessionResolution(
      session: connecting,
      ready: false,
      changed: 'none',
      state: queried.output,
      errors: <Object?>[
        ..._operationErrors(<CockpitOperationResult>[queried]),
        const <String, Object?>{
          'code': 'developmentSessionReconnecting',
          'message':
              'The workspace worker or Flutter bridge is temporarily '
              'unavailable; the application has not been proven stopped.',
          'retryable': true,
        },
      ],
    );
  }

  Future<CockpitCliSessionHandle> _bindQueriedSession(
    CockpitCliSessionHandle previous,
    Map<String, Object?>? output,
  ) async {
    final status = output?['status'];
    final statusMap = status is Map<Object?, Object?> ? status : null;
    final state = statusMap?['state'];
    final ready =
        state == 'ready' &&
        statusMap?['appReachable'] == true &&
        statusMap?['remoteSessionReachable'] == true;
    final appReachable = statusMap?['appReachable'];
    final lifecycle = ready
        ? 'ready'
        : state == 'stopped'
        ? 'stopped'
        : appReachable == false
        ? 'crashed'
        : 'connecting';
    final sessionId = output?['sessionId'] as String? ?? previous.sessionId;
    final targetId = output?['targetId'] as String? ?? previous.targetId!;
    final appId = output?['appId'] as String? ?? previous.appId!;
    if (previous.sessionId == sessionId &&
        previous.targetId == targetId &&
        previous.appId == appId &&
        previous.lifecycle == lifecycle) {
      return previous;
    }
    return runtime.updateDevelopmentSession(
      activate: false,
      previous: previous,
      workspaceId: previous.workspaceId,
      sessionId: sessionId,
      targetId: targetId,
      appId: appId,
      lifecycle: lifecycle,
      authToken: previous.authenticationEnabled ? previous.authToken : null,
    );
  }

  Future<CockpitDevSessionResolution?> _rebindLatestTargetSession(
    CockpitCliSessionHandle previous,
  ) async {
    final results = await Future.wait(<Future<CockpitOperationResult>>[
      invoke(previous, 'target.list', const <String, Object?>{}),
      invoke(previous, 'app.list', const <String, Object?>{}),
    ]);
    if (!results.every(_operationSucceeded)) return null;
    final target = _objectRows(
      results[0].output?['targets'],
    ).where((row) => row['targetId'] == previous.targetId).firstOrNull;
    final apps = _objectRows(results[1].output?['apps'])
        .where((row) => row['targetId'] == previous.targetId)
        .toList(growable: false);
    final sessionId = target?['sessionId'];
    final appId = apps.firstOrNull?['appId'];
    if (sessionId is! String || appId is! String) return null;
    if (sessionId == previous.sessionId && appId == previous.appId) return null;

    final rebound = await runtime.updateDevelopmentSession(
      activate: false,
      previous: previous,
      workspaceId: previous.workspaceId,
      sessionId: sessionId,
      targetId: previous.targetId!,
      appId: appId,
      lifecycle: 'connecting',
    );
    final queried = await invoke(
      rebound,
      'session.development.get',
      <String, Object?>{'sessionId': rebound.sessionId},
    );
    if (!_operationSucceeded(queried)) return null;
    final resolved = await _bindQueriedSession(rebound, queried.output);
    if (resolved.lifecycle != 'ready') {
      return CockpitDevSessionResolution(
        session: resolved,
        ready: false,
        changed: 'reconnected',
        state: queried.output,
        errors: const <Object?>[
          <String, Object?>{
            'code': 'developmentSessionReconnecting',
            'message': 'Cockpit found the latest bridge and is reconnecting.',
            'retryable': true,
          },
        ],
      );
    }
    return CockpitDevSessionResolution(
      session: resolved,
      ready: true,
      changed: 'reconnected',
      state: queried.output,
    );
  }

  Future<CockpitDevSessionResolution> _relaunch(
    CockpitCliSessionHandle previous, {
    required Object? priorState,
  }) async {
    if (!previous.recoverable) {
      final unavailable = previous.lifecycle == 'stopped'
          ? previous
          : await _setLifecycle(previous, 'crashed');
      return CockpitDevSessionResolution(
        session: unavailable,
        ready: false,
        changed: 'none',
        state: priorState,
        errors: <Object?>[
          <String, Object?>{
            'code': 'explicitRestartRequired',
            'message':
                'This session used custom Flutter launch values, which are '
                'not stored. Re-run `cockpit dev start --session '
                '${previous.handleId}` with the original launch options; '
                'Cockpit will reuse the same handle.',
          },
        ],
      );
    }
    if (previous.authenticationEnabled && previous.authToken.isEmpty) {
      return CockpitDevSessionResolution(
        session: previous,
        ready: false,
        changed: 'none',
        state: priorState,
        errors: <Object?>[
          <String, Object?>{
            'code': 'authTokenMissing',
            'message':
                'This session requires an authentication token that is not '
                'stored. Re-run `cockpit dev start --session '
                '${previous.handleId} --auth <token>`.',
          },
        ],
      );
    }
    final launched = await invoke(previous, 'target.launch', <String, Object?>{
      'targetId': previous.targetId,
      'mode': 'development',
      'launchTimeoutMs': previous.launchTimeoutMilliseconds,
      if (previous.authenticationEnabled) 'authenticationEnabled': true,
      if (previous.authenticationEnabled) 'authToken': previous.authToken,
    });
    if (!_operationSucceeded(launched)) {
      final crashed = await _setLifecycle(previous, 'crashed');
      return CockpitDevSessionResolution(
        session: crashed,
        ready: false,
        changed: 'none',
        state: <String, Object?>{
          'previous': priorState,
          'relaunch': launched.output,
        },
        errors: _operationErrors(<CockpitOperationResult>[launched]),
      );
    }
    final output = launched.output ?? const <String, Object?>{};
    final resolved = await runtime.updateDevelopmentSession(
      activate: false,
      previous: previous,
      workspaceId: previous.workspaceId,
      sessionId: output['sessionId'] as String,
      targetId: output['targetId'] as String? ?? previous.targetId!,
      appId: output['appId'] as String,
      lifecycle: 'ready',
      recoverable: previous.recoverable,
      authenticationEnabled: previous.authenticationEnabled,
      authToken: previous.authenticationEnabled ? previous.authToken : '',
      launchTimeoutMilliseconds: previous.launchTimeoutMilliseconds,
    );
    return CockpitDevSessionResolution(
      session: resolved,
      ready: true,
      changed: 'relaunched',
      state: output,
    );
  }

  Future<CockpitDevSessionResolution> relaunch(
    CockpitCliSessionHandle session,
  ) => _relaunch(
    session,
    priorState: <String, Object?>{'lifecycle': session.lifecycle},
  );

  Future<CockpitCliSessionHandle> _setLifecycle(
    CockpitCliSessionHandle previous,
    String lifecycle,
  ) async {
    return runtime.updateDevelopmentSession(
      activate: false,
      previous: previous,
      workspaceId: previous.workspaceId,
      sessionId: previous.sessionId,
      targetId: previous.targetId!,
      appId: previous.appId!,
      lifecycle: lifecycle,
    );
  }

  Future<CockpitOperationResult> invoke(
    CockpitCliSessionHandle session,
    String kind,
    Map<String, Object?> input,
  ) async {
    final injected = _operationInvoker;
    if (injected != null) return injected(session, kind, input);
    final metadata = CockpitSupervisorOperationCatalog.require(kind);
    final descriptor = metadata.descriptor;
    if (descriptor.scope != CockpitOperationScope.workspace) {
      throw CockpitSupervisorClientException(
        code: CockpitErrorCode.unsupportedOperation,
        message: 'Required development capability $kind is not advertised.',
      );
    }
    var client = await runtime.client();
    if (descriptor.mutationClass == CockpitMutationClass.mutating) {
      client = await runtime.developmentClient();
    }
    final descriptors = await _workspaceDescriptors.putIfAbsent(
      session.workspaceId,
      () => client.operations(workspaceId: session.workspaceId),
    );
    if (!descriptors.any((item) => item.kind == kind)) {
      throw CockpitSupervisorClientException(
        code: CockpitErrorCode.unsupportedOperation,
        message: 'Required development capability $kind is not advertised.',
      );
    }
    return client.executeAdvertisedOperation(
      CockpitOperationInvocation(
        kind: kind,
        workspaceId: session.workspaceId,
        input: input,
        idempotencyKey: runtime.operationIdempotencyKey(descriptor, null),
        deadline: runtime.operationDeadline(descriptor),
      ),
      descriptor: descriptor,
    );
  }

  Future<CockpitDevReadResolution> invokeRead(
    CockpitCliSessionHandle session,
    String kind,
    Map<String, Object?> input, {
    bool Function(CockpitOperationResult result)? accepts,
  }) async {
    Map<String, Object?> scopedInput(CockpitCliSessionHandle value) =>
        <String, Object?>{...input, 'sessionId': value.sessionId};
    final accepted = accepts ?? _operationSucceeded;

    if (session.lifecycle == 'ready') {
      final result = await invoke(session, kind, scopedInput(session));
      if (accepted(result)) {
        return CockpitDevReadResolution(
          session: session,
          changed: 'none',
          result: result,
        );
      }
    }

    final resolution = await reconcile(session, allowRelaunch: false);
    if (!resolution.ready) {
      return CockpitDevReadResolution(
        session: resolution.session,
        changed: resolution.changed,
        unavailable: resolution,
      );
    }
    session = resolution.session;
    return CockpitDevReadResolution(
      session: session,
      changed: resolution.changed,
      result: await invoke(session, kind, scopedInput(session)),
    );
  }

  Future<int> status(
    CockpitCliSessionHandle session, {
    bool diagnose = false,
  }) async {
    if (session.lifecycle == 'stopped') {
      return writeEnvelope(
        action: diagnose ? 'diagnose' : 'status',
        session: session,
        ok: true,
        state: <String, Object?>{
          'lifecycle': 'stopped',
          ..._sessionIdentity(session),
        },
        changed: 'none',
        next: 'cockpit dev start --session ${session.handleId}',
      );
    }
    if (diagnose) return _diagnose(session);
    final resolution = await reconcile(session, allowRelaunch: false);
    session = resolution.session;
    if (!resolution.ready) {
      return writeUnavailable(
        action: diagnose ? 'diagnose' : 'status',
        resolution: resolution,
      );
    }
    if (!diagnose) {
      final queried = resolution.state;
      final queriedMap = queried is Map<Object?, Object?> ? queried : null;
      final status = queriedMap?['status'];
      // A status the caller can act on needs the route the app is sitting on,
      // not only bridge liveness. One minimal ui.inspect read is cheap and
      // keeps `dev status` consistent with what `dev diagnose` already shows.
      final ui = await invoke(session, 'ui.inspect', <String, Object?>{
        'sessionId': session.sessionId,
        'profile': 'minimal',
        'snapshotOptions': const CockpitSnapshotOptions(
          profile: CockpitSnapshotProfile.live,
          maxTargets: 1,
          maxAncestorsPerTarget: 0,
        ).toJson(),
      });
      final uiOutput = _operationSucceeded(ui) ? ui.output : null;
      final route = uiOutput?['routeName'];
      return writeEnvelope(
        action: 'status',
        session: session,
        ok: true,
        state: <String, Object?>{
          'lifecycle': session.lifecycle,
          ..._sessionIdentity(session),
          if (route is String && route.isNotEmpty)
            'ui': <String, Object?>{'routeName': route},
          if (status is Map<Object?, Object?>)
            'connection': <String, Object?>{
              if (status['appReachable'] is bool) 'app': status['appReachable'],
              if (status['remoteSessionReachable'] is bool)
                'bridge': status['remoteSessionReachable'],
              if (status['generation'] is num)
                'generation': status['generation'],
              if (status['reloadOk'] is bool) 'reloadOk': status['reloadOk'],
            },
        },
        changed: resolution.changed,
        failureExitCode: cockpitTemporaryExitCode,
      );
    }
    return _diagnose(session);
  }

  Future<int> _diagnose(CockpitCliSessionHandle session) async {
    var results = await _diagnosticReads(session);
    if (!results.every(_diagnosticReadSucceeded)) {
      final resolution = await reconcile(session, allowRelaunch: false);
      if (!resolution.ready) {
        return writeUnavailable(action: 'diagnose', resolution: resolution);
      }
      session = resolution.session;
      results = await _diagnosticReads(session);
      if (!results.every(_diagnosticReadSucceeded)) {
        return writeEnvelope(
          action: 'diagnose',
          session: session,
          ok: false,
          state: <String, Object?>{
            ..._sessionIdentity(session),
            'target': results[0].output,
            'ui': results[1].output,
          },
          changed: resolution.changed,
          errors: _diagnosticReadErrors(results),
          next: 'cockpit dev diagnose --session ${session.handleId}',
          failureExitCode: cockpitTemporaryExitCode,
        );
      }
    }

    final state = _diagnosticState(session, results);
    final runtimeErrors = state['runtimeErrors'];
    final network = state['network'];
    final runtimeErrorCount = _diagnosticErrorCount(runtimeErrors);
    final networkFailureCount = _diagnosticFailureCount(network);
    final ok = runtimeErrorCount == 0 && networkFailureCount == 0;
    return writeEnvelope(
      action: 'diagnose',
      session: session,
      ok: ok,
      state: state,
      changed: 'none',
      errors: <Object?>[
        if (runtimeErrorCount > 0)
          <String, Object?>{
            'code': 'runtimeErrors',
            'count': runtimeErrorCount,
          },
        if (networkFailureCount > 0)
          <String, Object?>{
            'code': 'networkFailures',
            'count': networkFailureCount,
          },
      ],
      next: ok ? null : 'cockpit dev inspect --session ${session.handleId}',
      failureExitCode: cockpitTemporaryExitCode,
    );
  }

  Future<List<CockpitOperationResult>> _diagnosticReads(
    CockpitCliSessionHandle session,
  ) => Future.wait(<Future<CockpitOperationResult>>[
    invoke(session, 'target.inspect', <String, Object?>{
      'targetId': session.targetId,
      'profile': 'minimal',
    }),
    invoke(session, 'ui.inspect', <String, Object?>{
      'sessionId': session.sessionId,
      'profile': 'standard',
      'snapshotOptions': const CockpitSnapshotOptions(
        profile: CockpitSnapshotProfile.investigate,
        maxTargets: 32,
        maxAncestorsPerTarget: 1,
        maxPropertiesPerTarget: 6,
        includeRebuildActivity: true,
        maxRebuildEntries: 32,
        includeAccessibilitySummary: true,
        maxAccessibilityEntries: 32,
      ).toJson(),
    }),
    invoke(session, 'errors.read', <String, Object?>{
      'sessionId': session.sessionId,
      'maxErrors': 32,
    }),
    invoke(session, 'network.read', <String, Object?>{
      'sessionId': session.sessionId,
      'onlyFailures': false,
      'maxEntries': 64,
    }),
    invoke(session, 'logs.read', <String, Object?>{
      'sessionId': session.sessionId,
      'maxLines': 120,
    }),
  ]);

  Map<String, Object?> _diagnosticState(
    CockpitCliSessionHandle session,
    List<CockpitOperationResult> results,
  ) {
    final uiOutput = results[1].output ?? const <String, Object?>{};
    final route = uiOutput['routeName'];
    return <String, Object?>{
      'lifecycle': session.lifecycle,
      ..._sessionIdentity(session),
      'target': results[0].output,
      'ui': <String, Object?>{
        ...uiOutput,
        ..._optionalMapEntry('routeName', route),
      },
      'runtimeErrors': results[2].output,
      'network': results[3].output,
      'logs': results[4].output,
    };
  }

  Future<int> inspect(CockpitCliSessionHandle session, {String? query}) async {
    final normalizedQuery = query?.trim();
    final hasQuery = normalizedQuery != null && normalizedQuery.isNotEmpty;
    final read = await invokeRead(session, 'ui.inspect', <String, Object?>{
      'profile': 'locate',
      'snapshotOptions': CockpitSnapshotOptions(
        profile: CockpitSnapshotProfile.baseline,
        maxTargets: hasQuery ? 10000 : 240,
        maxAncestorsPerTarget: 8,
        artifact: CockpitSnapshotArtifactMode.large,
      ).copyWith(query: normalizedQuery).toJson(),
    });
    final unavailable = read.unavailable;
    if (unavailable != null) {
      return writeUnavailable(action: 'inspect', resolution: unavailable);
    }
    session = read.session;
    final result = read.result!;
    final output = result.output ?? const <String, Object?>{};
    final state = _operationSucceeded(result) ? _locatorResult(output) : output;
    return writeOperation(
      action: 'inspect',
      session: session,
      result: result,
      state: state,
      changed: read.changed,
    );
  }

  /// Samples the mounted Flutter surface and returns only compact deltas.
  ///
  /// This intentionally lives beside [inspect] instead of becoming another
  /// snapshot profile: a watch is a bounded diagnostic operation, not a second
  /// full-tree transport. Large evidence remains available through a normal
  /// inspect/tree command when a delta points at the relevant state.
  Future<int> watch(
    CockpitCliSessionHandle session, {
    String? query,
    required Duration duration,
    required Duration interval,
    required int maxEvents,
    Duration? quiet,
  }) async {
    if (duration <= Duration.zero || interval <= Duration.zero) {
      throw const FormatException(
        'watch duration and interval must be positive.',
      );
    }
    if (maxEvents < 1 || maxEvents > 1000) {
      throw const FormatException(
        'watch max-events must be between 1 and 1000.',
      );
    }
    if (quiet != null && quiet <= Duration.zero) {
      throw const FormatException('watch quiet window must be positive.');
    }
    final resolution = await reconcile(session, allowRelaunch: false);
    if (!resolution.ready) {
      return writeUnavailable(action: 'watch', resolution: resolution);
    }
    session = resolution.session;
    final operationBudget = runtime.operationTimeout;
    const responseReserve = Duration(milliseconds: 250);
    final maximumObservation = operationBudget > responseReserve
        ? operationBudget - responseReserve
        : operationBudget;
    final effectiveDuration = duration > maximumObservation
        ? maximumObservation
        : duration;
    final stopwatch = Stopwatch()..start();
    final changes = <Map<String, Object?>>[];
    String? previousFingerprint;
    Map<String, Object?>? previousProjection;
    var sampleCount = 0;
    DateTime? lastChangeAt;
    var endedBy = duration > effectiveDuration ? 'timeout' : 'duration';
    CockpitOperationResult? failedRead;

    while (stopwatch.elapsed < effectiveDuration) {
      final snapshotResult = await invoke(
        session,
        'ui.inspect',
        <String, Object?>{
          'sessionId': session.sessionId,
          // locate intentionally strips the snapshot after building its
          // selector index. A watch needs the bounded snapshot itself, so
          // use the tree profile and keep the target budget small.
          'profile': 'tree',
          'snapshotOptions': CockpitSnapshotOptions(
            profile: CockpitSnapshotProfile.baseline,
            query: query?.trim().isEmpty == true ? null : query?.trim(),
            maxTargets: 96,
            maxAncestorsPerTarget: 0,
            // Watch is the bounded path for animation and live-state
            // verification. Include only compact paint state; the delta
            // projection below prevents full style payloads from reaching
            // routine output.
            includeStyleDetails: true,
          ).toJson(),
        },
      );
      if (!_operationSucceeded(snapshotResult)) {
        failedRead = snapshotResult;
        endedBy = 'error';
        break;
      }
      sampleCount += 1;
      final projection = _watchProjection(snapshotResult.output);
      final fingerprint = jsonEncode(projection);
      if (previousFingerprint != null && fingerprint != previousFingerprint) {
        final now = DateTime.now().toUtc();
        lastChangeAt = now;
        changes.add(
          _watchChange(
            previousProjection!,
            projection,
            atMs: stopwatch.elapsedMilliseconds,
          ),
        );
        if (changes.length >= maxEvents) {
          endedBy = 'eventLimit';
          break;
        }
      }
      previousFingerprint = fingerprint;
      previousProjection = projection;
      if (quiet != null &&
          lastChangeAt != null &&
          DateTime.now().toUtc().difference(lastChangeAt) >= quiet) {
        endedBy = 'quiet';
        break;
      }
      final remaining = effectiveDuration - stopwatch.elapsed;
      if (remaining <= Duration.zero) break;
      await Future<void>.delayed(interval < remaining ? interval : remaining);
    }
    stopwatch.stop();

    if (failedRead != null) {
      return writeOperation(
        action: 'watch',
        session: session,
        result: failedRead,
        state: <String, Object?>{
          'samples': sampleCount,
          'changes': changes,
          'endedBy': endedBy,
        },
        changed: resolution.changed,
        failureExitCode: cockpitTemporaryExitCode,
      );
    }
    return writeEnvelope(
      action: 'watch',
      session: session,
      ok: true,
      state: <String, Object?>{
        if (query != null && query.trim().isNotEmpty) 'query': query.trim(),
        'samples': sampleCount,
        'changes': changes,
        'changed': changes.isNotEmpty,
        'endedBy': endedBy,
        'durationMs': stopwatch.elapsedMilliseconds,
      },
      changed: resolution.changed == 'none' ? 'observed' : resolution.changed,
    );
  }

  Future<int> tree(
    CockpitCliSessionHandle session, {
    int? maxNodes,
    CockpitLocator? under,
    int? depth,
  }) async {
    final view = runtime.outputSelection.view;
    if (view == CockpitCliOutputView.brief) {
      final read = await invokeRead(session, 'ui.inspect', <String, Object?>{
        'profile': 'locate',
        'snapshotOptions': const CockpitSnapshotOptions(
          profile: CockpitSnapshotProfile.baseline,
          maxTargets: 160,
          maxAncestorsPerTarget: 8,
          artifact: CockpitSnapshotArtifactMode.large,
        ).toJson(),
      });
      final unavailable = read.unavailable;
      if (unavailable != null) {
        return writeUnavailable(action: 'tree', resolution: unavailable);
      }
      session = read.session;
      final result = read.result!;
      final output = result.output ?? const <String, Object?>{};
      final ok = _operationSucceeded(result);
      return writeOperation(
        action: 'tree',
        session: session,
        result: result,
        state: ok
            ? <String, Object?>{'profile': 'brief', ..._locatorResult(output)}
            : output,
        changed: read.changed,
      );
    }
    var treeOptions = switch (view) {
      CockpitCliOutputView.brief => throw StateError('Unreachable tree view.'),
      CockpitCliOutputView.more => const CockpitWidgetTreeOptions.standard(),
      CockpitCliOutputView.full => const CockpitWidgetTreeOptions.full(),
    };
    if (maxNodes != null) {
      treeOptions = treeOptions.copyWith(maxNodes: maxNodes);
    }
    if (under != null) {
      treeOptions = treeOptions.copyWith(under: under);
    }
    if (depth != null) {
      treeOptions = treeOptions.copyWith(depth: depth);
    }
    final read = await invokeRead(session, 'ui.inspect', <String, Object?>{
      'profile': 'tree',
      'snapshotOptions': CockpitSnapshotOptions(
        profile: CockpitSnapshotProfile.baseline,
        maxTargets: 1,
        maxAncestorsPerTarget: 0,
        artifact: CockpitSnapshotArtifactMode.always,
        tree: treeOptions,
      ).toJson(),
    });
    final unavailable = read.unavailable;
    if (unavailable != null) {
      return writeUnavailable(action: 'tree', resolution: unavailable);
    }
    session = read.session;
    final result = read.result!;
    if (!_operationSucceeded(result)) {
      return writeOperation(
        action: 'tree',
        session: session,
        result: result,
        state: result.output,
        changed: read.changed,
      );
    }

    final output = result.output ?? const <String, Object?>{};
    final snapshot = _objectMap(output['snapshot']);
    final tree = _objectMap(snapshot?['tree']);
    final artifact = _treeArtifact(output);
    if (artifact == null) {
      return writeEnvelope(
        action: 'tree',
        session: session,
        ok: false,
        state: const <String, Object?>{'reason': 'treeArtifactUnavailable'},
        changed: read.changed,
        errors: const <Object?>[
          <String, Object?>{
            'code': 'treeArtifactUnavailable',
            'message': 'Flutter did not return the requested tree artifact.',
          },
        ],
        next: 'cockpit dev diagnose --session ${session.handleId}',
      );
    }
    final path = await (_artifactDownloader ?? _downloadTreeArtifact)(
      session,
      artifactId: artifact.artifactId,
      name: artifact.name,
      mediaType: artifact.mediaType,
    );
    final state = <String, Object?>{
      'profile': tree?['profile'] ?? treeOptions.profile.jsonValue,
      if (tree?['total'] != null) 'total': tree!['total'],
      if (tree?['visible'] != null) 'visible': tree!['visible'],
      if (tree?['emitted'] != null) 'emitted': tree!['emitted'],
      if (tree?['truncated'] != null) 'truncated': tree!['truncated'],
      if (under case final scope?) 'under': CockpitSelector.format(scope),
      'depth': ?depth,
      'path': path,
    };
    return writeEnvelope(
      action: 'tree',
      session: session,
      ok: true,
      state: state,
      changed: read.changed,
      evidence: <String, Object?>{'tree': path},
    );
  }

  Future<String> _downloadTreeArtifact(
    CockpitCliSessionHandle session, {
    required String artifactId,
    required String name,
    required String mediaType,
  }) async {
    final home = CockpitHome.system();
    final homePaths = await home.initialize();
    final directory = Directory(
      p.join(
        homePaths.artifactsDirectory,
        'development',
        session.checkoutIdentity!.substring(0, 16),
        session.handleId,
        'trees',
        CockpitSecureTokenGenerator().nextResourceIdToken(),
      ),
    );
    await directory.create(recursive: true);
    await home.permissionHardener.hardenDirectory(directory);
    final destination = File(p.join(directory.path, p.basename(name)));
    final receipt = await (await runtime.client())
        .downloadDevelopmentArtifactToFile(
          workspaceId: session.workspaceId,
          sessionId: session.sessionId,
          artifactId: artifactId,
          mediaType: mediaType,
          destination: destination,
        );
    return p.normalize(await receipt.file.resolveSymbolicLinks());
  }

  Future<int> runCommand(
    CockpitCliSessionHandle session, {
    required String action,
    required CockpitCommand command,
    bool? autoScroll,
  }) async {
    final resolution = await reconcile(session, allowRelaunch: true);
    if (!resolution.ready) {
      return writeUnavailable(action: action, resolution: resolution);
    }
    session = resolution.session;
    final profile = switch (runtime.outputSelection.view) {
      CockpitCliOutputView.brief =>
        CockpitInteractiveResultProfileName.minimal.jsonValue,
      CockpitCliOutputView.more =>
        CockpitInteractiveResultProfileName.standard.jsonValue,
      CockpitCliOutputView.full =>
        CockpitInteractiveResultProfileName.evidence.jsonValue,
    };
    final dispatchedCommand =
        autoScroll == false &&
            command.commandType != CockpitCommandType.scrollUntilVisible
        ? command.copyWith(
            parameters: <String, Object?>{
              ...command.parameters,
              'autoReveal': false,
            },
          )
        : command;
    var result = await invoke(session, 'command.run', <String, Object?>{
      'sessionId': session.sessionId,
      'command': dispatchedCommand.toJson(),
      'profile': profile,
    });
    if (!_operationSucceeded(result) &&
        autoScroll == true &&
        command.locator != null &&
        command.locator!.ref == null &&
        command.commandType != CockpitCommandType.scrollUntilVisible &&
        _isRevealableMiss(result)) {
      final scrollResult = await invoke(
        session,
        'command.run',
        <String, Object?>{
          'sessionId': session.sessionId,
          'command': this
              .command(
                type: CockpitCommandType.scrollUntilVisible,
                timeout: runtime.operationTimeout,
                locator: command.locator,
                parameters: const <String, Object?>{
                  'maxScrolls': 12,
                  'revealAlignment': 'center',
                  'revealOffsetPx': 0,
                },
              )
              .toJson(),
          'profile': profile,
        },
      );
      if (!_operationSucceeded(scrollResult)) {
        if (_hasCandidateDiagnostics(scrollResult) ||
            !_hasCandidateDiagnostics(result)) {
          result = scrollResult;
        }
      } else {
        final retryResult =
            await invoke(session, 'command.run', <String, Object?>{
              'sessionId': session.sessionId,
              'command': command.toJson(),
              'profile': profile,
            });
        if (_operationSucceeded(retryResult)) {
          return writeEnvelope(
            action: action,
            session: session,
            ok: true,
            state: <String, Object?>{
              ...?retryResult.output,
              'autoScrolled': true,
            },
            changed: resolution.changed == 'none'
                ? _changed(retryResult.output)
                : true,
            failureExitCode: cockpitDataExitCode,
          );
        }
        result = retryResult;
      }
    }
    if (!_operationSucceeded(result)) {
      return writeOperation(
        action: action,
        session: session,
        result: result,
        state: result.output,
        changed: null,
        nextOnFailure: _commandFailureNext(
          result: result,
          command: command,
          session: session,
        ),
      );
    }
    return writeEnvelope(
      action: action,
      session: session,
      ok: true,
      state: result.output,
      changed: resolution.changed == 'none' ? _changed(result.output) : true,
      failureExitCode: cockpitDataExitCode,
    );
  }

  Future<int> waitFor(
    CockpitCliSessionHandle session, {
    String? route,
    CockpitLocator? visible,
    CockpitLocator? gone,
    String? text,
    required bool includeNetwork,
    required bool waitIdleAfter,
    required int quietMilliseconds,
    required int timeoutMilliseconds,
  }) async {
    final resolution = await reconcile(session, allowRelaunch: false);
    if (!resolution.ready) {
      return writeUnavailable(action: 'wait', resolution: resolution);
    }
    session = resolution.session;
    final stopwatch = Stopwatch()..start();
    final steps = <({CockpitLocator? locator, Map<String, Object?> params})>[
      if (route != null)
        (locator: null, params: <String, Object?>{'routeName': route}),
      if (gone != null)
        (locator: gone, params: const <String, Object?>{'absent': true}),
      if (visible != null)
        (locator: visible, params: const <String, Object?>{}),
      if (text != null)
        (
          locator: null,
          params: <String, Object?>{'text': text, 'matchMode': 'contains'},
        ),
    ];

    for (final step in steps) {
      final remainingMs = timeoutMilliseconds - stopwatch.elapsedMilliseconds;
      if (remainingMs <= 0) {
        return writeEnvelope(
          action: 'wait',
          session: session,
          ok: false,
          state: <String, Object?>{'durationMs': stopwatch.elapsedMilliseconds},
          changed: resolution.changed,
          errors: const <Object?>[
            <String, Object?>{
              'code': 'timeout',
              'message': 'Timed out waiting for requested condition.',
            },
          ],
          failureExitCode: cockpitTemporaryExitCode,
        );
      }
      final result = await invoke(session, 'command.run', <String, Object?>{
        'sessionId': session.sessionId,
        'command': command(
          type: CockpitCommandType.waitFor,
          timeout: Duration(milliseconds: remainingMs),
          locator: step.locator,
          parameters: step.params,
        ).toJson(),
        'profile': CockpitInteractiveResultProfileName.minimal.jsonValue,
      });
      if (!_operationSucceeded(result)) {
        return writeOperation(
          action: 'wait',
          session: session,
          result: result,
          state: result.output,
          changed: resolution.changed,
          failureExitCode: cockpitTemporaryExitCode,
        );
      }
    }

    if (steps.length > 1) {
      while (true) {
        final drifted = await _probeAllWaitSteps(
          session,
          steps: steps,
          stopwatch: stopwatch,
          timeoutMilliseconds: timeoutMilliseconds,
        );
        if (drifted == null) {
          break;
        }
        final remainingMs = timeoutMilliseconds - stopwatch.elapsedMilliseconds;
        if (remainingMs <= 0) {
          return writeEnvelope(
            action: 'wait',
            session: session,
            ok: false,
            state: <String, Object?>{
              'durationMs': stopwatch.elapsedMilliseconds,
            },
            changed: resolution.changed,
            errors: const <Object?>[
              <String, Object?>{
                'code': 'timeout',
                'message':
                    'Timed out waiting for all requested conditions to hold together.',
              },
            ],
            failureExitCode: cockpitTemporaryExitCode,
          );
        }
        final retryResult =
            await invoke(session, 'command.run', <String, Object?>{
              'sessionId': session.sessionId,
              'command': command(
                type: CockpitCommandType.waitFor,
                timeout: Duration(milliseconds: remainingMs),
                locator: drifted.locator,
                parameters: drifted.params,
              ).toJson(),
              'profile': CockpitInteractiveResultProfileName.minimal.jsonValue,
            });
        if (!_operationSucceeded(retryResult)) {
          return writeOperation(
            action: 'wait',
            session: session,
            result: retryResult,
            state: retryResult.output,
            changed: resolution.changed,
            failureExitCode: cockpitTemporaryExitCode,
          );
        }
      }
    }

    if (waitIdleAfter) {
      final remainingMs = timeoutMilliseconds - stopwatch.elapsedMilliseconds;
      if (remainingMs < quietMilliseconds) {
        return writeEnvelope(
          action: 'wait',
          session: session,
          ok: false,
          state: <String, Object?>{'durationMs': stopwatch.elapsedMilliseconds},
          changed: resolution.changed,
          errors: const <Object?>[
            <String, Object?>{
              'code': 'timeout',
              'message': 'Timed out before completing idle quiet window.',
            },
          ],
          failureExitCode: cockpitTemporaryExitCode,
        );
      }
      final idleResult = await invoke(session, 'ui.waitIdle', <String, Object?>{
        'sessionId': session.sessionId,
        'includeNetworkIdle': includeNetwork,
        'quietWindowMs': quietMilliseconds,
        'timeoutMs': remainingMs,
      });
      if (!_operationSucceeded(idleResult)) {
        return writeOperation(
          action: 'wait',
          session: session,
          result: idleResult,
          state: idleResult.output,
          changed: resolution.changed,
          failureExitCode: cockpitTemporaryExitCode,
        );
      }
    }

    return writeEnvelope(
      action: 'wait',
      session: session,
      ok: true,
      state: <String, Object?>{
        'matched': true,
        'route': ?route,
        if (gone != null) 'gone': CockpitSelector.format(gone),
        if (visible != null) 'visible': CockpitSelector.format(visible),
        'text': ?text,
        if (waitIdleAfter && includeNetwork) 'includeNetworkIdle': true,
        if (waitIdleAfter && !includeNetwork) 'idle': true,
        'durationMs': stopwatch.elapsedMilliseconds,
      },
      changed: resolution.changed,
      failureExitCode: cockpitTemporaryExitCode,
    );
  }

  Future<int> assertState(
    CockpitCliSessionHandle session, {
    String? route,
    List<CockpitLocator> visible = const <CockpitLocator>[],
    List<CockpitLocator> gone = const <CockpitLocator>[],
    List<String> text = const <String>[],
    List<({String ruleId, int minHits})> worldHits =
        const <({String ruleId, int minHits})>[],
    bool noErrors = false,
    bool noNetworkFailures = false,
  }) async {
    final resolution = await reconcile(session, allowRelaunch: false);
    if (!resolution.ready) {
      return writeUnavailable(action: 'assert', resolution: resolution);
    }
    session = resolution.session;

    final needsUi =
        route != null ||
        visible.isNotEmpty ||
        gone.isNotEmpty ||
        text.isNotEmpty;
    final needsWorld = worldHits.isNotEmpty;

    final futures = <String, Future<CockpitOperationResult>>{
      if (needsUi)
        'ui': invoke(session, 'ui.inspect', <String, Object?>{
          'sessionId': session.sessionId,
          'profile': 'standard',
          'snapshotOptions': const CockpitSnapshotOptions(
            profile: CockpitSnapshotProfile.baseline,
            maxTargets: 10000,
            maxAncestorsPerTarget: 8,
          ).toJson(),
        }),
      if (needsWorld)
        'world': invoke(session, 'world.status', <String, Object?>{
          'sessionId': session.sessionId,
        }),
      if (noErrors)
        'errors': invoke(session, 'errors.read', <String, Object?>{
          'sessionId': session.sessionId,
          'maxErrors': 20,
        }),
      if (noNetworkFailures)
        'network': invoke(session, 'network.read', <String, Object?>{
          'sessionId': session.sessionId,
          'onlyFailures': true,
          'maxEntries': 20,
        }),
    };
    final keys = futures.keys.toList(growable: false);
    final responses = await Future.wait(keys.map((key) => futures[key]!));
    final byKey = <String, CockpitOperationResult>{
      for (var index = 0; index < keys.length; index += 1)
        keys[index]: responses[index],
    };

    final results = <Map<String, Object?>>[];
    final failed = <Map<String, Object?>>[];
    void record({
      required String check,
      required bool ok,
      String? target,
      String? message,
      List<Map<String, Object?>> candidates = const <Map<String, Object?>>[],
      List<String> hints = const <String>[],
    }) {
      final entry = <String, Object?>{
        'check': check,
        'ok': ok,
        'target': ?target,
        if (!ok && message != null) 'message': message,
        if (!ok && candidates.isNotEmpty) 'candidates': candidates,
        if (!ok && hints.isNotEmpty) 'hints': hints,
      };
      results.add(entry);
      if (!ok) {
        failed.add(<String, Object?>{
          'check': check,
          'target': ?target,
          'message': ?message,
          if (candidates.isNotEmpty) 'candidates': candidates,
          if (hints.isNotEmpty) 'hints': hints,
        });
      }
    }

    String? currentRoute;
    if (needsUi) {
      final uiResult = byKey['ui']!;
      if (!_diagnosticReadSucceeded(uiResult)) {
        final message = _extractReadFailureMessage(
          uiResult,
          fallback: 'Failed to inspect UI state.',
        );
        if (route != null) {
          record(check: 'route', ok: false, target: route, message: message);
        }
        for (final selector in visible) {
          record(
            check: 'visible',
            ok: false,
            target: CockpitSelector.format(selector),
            message: message,
          );
        }
        for (final selector in gone) {
          record(
            check: 'gone',
            ok: false,
            target: CockpitSelector.format(selector),
            message: message,
          );
        }
        for (final substring in text) {
          record(check: 'text', ok: false, target: substring, message: message);
        }
      } else {
        final uiOutput = uiResult.output ?? const <String, Object?>{};
        final snapshotMap = _objectMap(uiOutput['snapshot']);
        final snapshot = snapshotMap == null
            ? null
            : CockpitSnapshot.fromJson(Map<String, Object?>.from(snapshotMap));
        currentRoute =
            _nonEmptyValue(snapshot?.routeName) ??
            _nonEmptyValue(snapshotMap?['route']) ??
            _nonEmptyValue(uiOutput['routeName']) ??
            _nonEmptyValue(uiOutput['route']);

        if (route != null) {
          record(
            check: 'route',
            ok: currentRoute == route,
            target: route,
            message: 'Expected route "$route", got "${currentRoute ?? ''}".',
          );
        }

        final canUseSnapshot = snapshot != null && !snapshot.truncated;
        final registry = canUseSnapshot
            ? _registryFromSnapshot(snapshot, routeName: currentRoute)
            : null;
        final visibleTargets = registry?.visibleTargets;

        for (final selector in visible) {
          final formatted = CockpitSelector.format(selector);
          if (registry != null && !_hasTextAncestor(selector.ancestor)) {
            final resolved = registry.resolve(selector);
            if (resolved.isSuccess) {
              record(check: 'visible', ok: true, target: formatted);
            } else {
              final error = resolved.error!;
              final healing = cockpitCompactLocatorErrorHints(error.details);
              record(
                check: 'visible',
                ok: false,
                target: formatted,
                message: error.message,
                candidates: healing.candidates,
                hints: healing.hints,
              );
            }
          } else {
            final probe = await invoke(
              session,
              'command.run',
              <String, Object?>{
                'sessionId': session.sessionId,
                'command': command(
                  type: CockpitCommandType.waitFor,
                  timeout: runtime.operationTimeout,
                  locator: selector,
                  parameters: const <String, Object?>{'probe': true},
                ).toJson(),
                'profile':
                    CockpitInteractiveResultProfileName.minimal.jsonValue,
              },
            );
            if (_operationSucceeded(probe)) {
              record(check: 'visible', ok: true, target: formatted);
            } else {
              final err = _extractCommandError(probe);
              final healing = err == null
                  ? (
                      candidates: const <Map<String, Object?>>[],
                      hints: const <String>[],
                    )
                  : cockpitCompactLocatorErrorHints(err.details);
              record(
                check: 'visible',
                ok: false,
                target: formatted,
                message: err?.message ?? 'Selector is not visible.',
                candidates: healing.candidates,
                hints: healing.hints,
              );
            }
          }
        }

        for (final selector in gone) {
          final formatted = CockpitSelector.format(selector);
          if (registry != null && selector.ancestor == null) {
            final matches = registry.matchingVisibleTargets(selector);
            record(
              check: 'gone',
              ok: matches.isEmpty,
              target: formatted,
              message: 'Selector is still visible (${matches.length} match).',
            );
          } else {
            final probe = await invoke(
              session,
              'command.run',
              <String, Object?>{
                'sessionId': session.sessionId,
                'command': command(
                  type: CockpitCommandType.waitFor,
                  timeout: runtime.operationTimeout,
                  locator: selector,
                  parameters: const <String, Object?>{
                    'absent': true,
                    'probe': true,
                  },
                ).toJson(),
                'profile':
                    CockpitInteractiveResultProfileName.minimal.jsonValue,
              },
            );
            record(
              check: 'gone',
              ok: _operationSucceeded(probe),
              target: formatted,
              message: 'Selector is still visible.',
            );
          }
        }

        for (final substring in text) {
          if (visibleTargets != null) {
            final found = visibleTargets.any(
              (target) =>
                  <String?>[
                    target.text,
                    ...target.textParts,
                    target.tooltip,
                  ].any(
                    (value) =>
                        value != null &&
                        cockpitTextMatches(
                          value,
                          substring,
                          CockpitTextMatchMode.contains,
                        ),
                  ),
            );
            record(
              check: 'text',
              ok: found,
              target: substring,
              message: 'Visible text containing "$substring" was not found.',
            );
          } else {
            final probe = await invoke(
              session,
              'command.run',
              <String, Object?>{
                'sessionId': session.sessionId,
                'command': command(
                  type: CockpitCommandType.waitFor,
                  timeout: runtime.operationTimeout,
                  parameters: <String, Object?>{
                    'text': substring,
                    'matchMode': 'contains',
                    'probe': true,
                  },
                ).toJson(),
                'profile':
                    CockpitInteractiveResultProfileName.minimal.jsonValue,
              },
            );
            record(
              check: 'text',
              ok: _operationSucceeded(probe),
              target: substring,
              message: 'Visible text containing "$substring" was not found.',
            );
          }
        }
      }
    }

    if (needsWorld) {
      final worldResult = byKey['world']!;
      if (!_diagnosticReadSucceeded(worldResult)) {
        final message = _extractReadFailureMessage(
          worldResult,
          fallback: 'Failed to read world status.',
        );
        for (final expectation in worldHits) {
          record(
            check: 'world-hit',
            ok: false,
            target: expectation.ruleId,
            message: message,
          );
        }
      } else {
        final rules = _objectRows(worldResult.output?['rules']);
        final hitsById = <String, int>{
          for (final rule in rules)
            if (rule['id'] is String)
              rule['id']! as String: (rule['hits'] as num?)?.toInt() ?? 0,
        };
        for (final expectation in worldHits) {
          final actual = hitsById[expectation.ruleId] ?? 0;
          record(
            check: 'world-hit',
            ok: actual >= expectation.minHits,
            target: expectation.ruleId,
            message:
                'Rule "${expectation.ruleId}" has $actual hit(s); expected >= ${expectation.minHits}.',
          );
        }
      }
    }

    if (noErrors) {
      final errorsResult = byKey['errors']!;
      if (!_diagnosticReadSucceeded(errorsResult)) {
        record(
          check: 'no-errors',
          ok: false,
          message: _extractReadFailureMessage(
            errorsResult,
            fallback: 'Failed to read runtime errors.',
          ),
        );
      } else {
        final count = _assertErrorCount(errorsResult.output);
        record(
          check: 'no-errors',
          ok: count == 0,
          message: '$count runtime error(s) recorded.',
        );
      }
    }

    if (noNetworkFailures) {
      final networkResult = byKey['network']!;
      if (!_diagnosticReadSucceeded(networkResult)) {
        record(
          check: 'no-network-failures',
          ok: false,
          message: _extractReadFailureMessage(
            networkResult,
            fallback: 'Failed to read network failures.',
          ),
        );
      } else if (networkResult.output?['available'] == false) {
        record(
          check: 'no-network-failures',
          ok: false,
          message: 'Network telemetry is unavailable.',
        );
      } else {
        final count = _assertNetworkFailureCount(networkResult.output);
        record(
          check: 'no-network-failures',
          ok: count == 0,
          message: '$count network failure(s) recorded.',
        );
      }
    }

    final passed = failed.isEmpty;
    return writeEnvelope(
      action: 'assert',
      session: session,
      ok: passed,
      state: <String, Object?>{
        'passed': passed,
        'route': ?currentRoute,
        'checks': results.length,
        if (failed.isNotEmpty) 'failed': failed,
        'results': results,
      },
      changed: resolution.changed,
      failureExitCode: cockpitDataExitCode,
    );
  }

  Future<({CockpitLocator? locator, Map<String, Object?> params})?>
  _probeAllWaitSteps(
    CockpitCliSessionHandle session, {
    required List<({CockpitLocator? locator, Map<String, Object?> params})>
    steps,
    required Stopwatch stopwatch,
    required int timeoutMilliseconds,
  }) async {
    for (final step in steps) {
      final remainingMs = timeoutMilliseconds - stopwatch.elapsedMilliseconds;
      if (remainingMs <= 0) {
        return step;
      }
      final probe = await invoke(session, 'command.run', <String, Object?>{
        'sessionId': session.sessionId,
        'command': command(
          type: CockpitCommandType.waitFor,
          timeout: Duration(milliseconds: remainingMs),
          locator: step.locator,
          parameters: <String, Object?>{...step.params, 'probe': true},
        ).toJson(),
        'profile': CockpitInteractiveResultProfileName.minimal.jsonValue,
      });
      if (!_operationSucceeded(probe)) {
        return step;
      }
    }
    return null;
  }

  Future<int> waitIdle(
    CockpitCliSessionHandle session, {
    required bool includeNetwork,
    required int quietMilliseconds,
    required int timeoutMilliseconds,
  }) async {
    final resolution = await reconcile(session, allowRelaunch: false);
    if (!resolution.ready) {
      return writeUnavailable(action: 'wait', resolution: resolution);
    }
    session = resolution.session;
    final result = await invoke(session, 'ui.waitIdle', <String, Object?>{
      'sessionId': session.sessionId,
      'includeNetworkIdle': includeNetwork,
      'quietWindowMs': quietMilliseconds,
      'timeoutMs': timeoutMilliseconds,
    });
    return writeOperation(
      action: 'wait',
      session: session,
      result: result,
      state: result.output,
      changed: resolution.changed,
      failureExitCode: cockpitTemporaryExitCode,
    );
  }

  Future<int> openUri(
    CockpitCliSessionHandle session, {
    required String uri,
    required String scheme,
    required int timeoutMilliseconds,
  }) async {
    final resolution = await reconcile(session, allowRelaunch: true);
    if (!resolution.ready) {
      return writeUnavailable(action: 'open', resolution: resolution);
    }
    session = resolution.session;
    final result = await invoke(session, 'system.action', <String, Object?>{
      'sessionId': session.sessionId,
      'action': 'openUrl',
      'parameters': <String, Object?>{'url': uri},
      'timeoutMs': timeoutMilliseconds,
    });
    return writeOperation(
      action: 'open',
      session: session,
      result: result,
      state: <String, Object?>{
        'scheme': scheme,
        'system': _devSystemActionState(result.output),
      },
      changed: resolution.changed,
      failureExitCode: cockpitUnavailableExitCode,
    );
  }

  Future<int> recoverSystemBlockers(
    Future<CockpitCliSessionHandle> sessionFuture, {
    required String? dialog,
    required bool dismissKeyboard,
    required int timeoutMilliseconds,
  }) async {
    final session = await sessionFuture;
    final result = await invoke(session, 'system.action', <String, Object?>{
      'sessionId': session.sessionId,
      'action': 'resolveBlockers',
      'parameters': <String, Object?>{
        'decision': ?dialog,
        if (dismissKeyboard) 'dismissKeyboard': true,
      },
      'timeoutMs': timeoutMilliseconds,
    });
    return writeOperation(
      action: 'recover',
      session: session,
      result: result,
      state: <String, Object?>{
        'dialog': ?dialog,
        'system': _devSystemActionState(result.output),
      },
      changed: result.output?['changed'],
      nextOnFailure: _operationRecommendedNextStep(result),
      failureExitCode: cockpitUnavailableExitCode,
    );
  }

  Future<int> resizeViewport(
    CockpitCliSessionHandle session, {
    required int width,
    required int height,
  }) async {
    final resolution = await reconcile(session, allowRelaunch: true);
    if (!resolution.ready) {
      return writeUnavailable(action: 'viewport', resolution: resolution);
    }
    session = resolution.session;
    final result = await invoke(session, 'viewport.set', <String, Object?>{
      'sessionId': session.sessionId,
      'width': width,
      'height': height,
    });
    final output = result.output ?? const <String, Object?>{};
    final operationOk = _operationSucceeded(result);
    final available = output['available'] == true;
    final ok = operationOk && available;
    return writeEnvelope(
      action: 'viewport',
      session: session,
      ok: ok,
      state: output,
      changed: resolution.changed == 'none'
          ? (ok && output['changed'] == true ? 'resized' : 'none')
          : resolution.changed,
      errors: <Object?>[
        if (!operationOk) ..._operationErrors(<CockpitOperationResult>[result]),
        if (operationOk && !available)
          <String, Object?>{
            'code': output['reason'] ?? 'viewportUnavailable',
            if (output['alternatives'] != null)
              'alternatives': output['alternatives'],
          },
      ],
      next: ok ? null : 'cockpit dev diagnose --session ${session.handleId}',
      failureExitCode: available
          ? cockpitDataExitCode
          : cockpitUnavailableExitCode,
    );
  }

  Future<int> lifecycle(CockpitCliSessionHandle session, String action) async {
    CockpitDevSessionResolution? resolution;
    if (action != 'stop') {
      resolution = await reconcile(session, allowRelaunch: true);
      if (!resolution.ready) {
        return writeUnavailable(action: action, resolution: resolution);
      }
      session = resolution.session;
      if (resolution.changed == 'relaunched') {
        return writeEnvelope(
          action: action,
          session: session,
          ok: true,
          state: resolution.state,
          changed: 'relaunched',
        );
      }
    }
    final kind = switch (action) {
      'reload' => 'app.reload',
      'restart' => 'app.restart',
      'stop' => 'session.development.stop',
      _ => throw ArgumentError.value(action, 'action'),
    };
    final result = await invoke(session, kind, <String, Object?>{
      'sessionId': session.sessionId,
    });
    final output = result.output ?? const <String, Object?>{};
    var resolved = session;
    if (_operationSucceeded(result)) {
      resolved = await runtime.updateDevelopmentSession(
        activate: false,
        previous: session,
        workspaceId: session.workspaceId,
        sessionId: output['sessionId'] as String? ?? session.sessionId,
        targetId: session.targetId!,
        appId: output['appId'] as String? ?? session.appId!,
        lifecycle: action == 'stop' ? 'stopped' : 'ready',
      );
    }
    final changed = resolution != null && resolution.changed != 'none'
        ? resolution.changed
        : action;
    if (action == 'stop' || !_operationSucceeded(result)) {
      return writeOperation(
        action: action,
        session: resolved,
        result: result,
        state: output,
        changed: changed,
      );
    }

    // Reading the postcondition crosses the Flutter bridge's warm-up frame
    // barrier. A successful lifecycle command therefore guarantees that the
    // next UI action observes the restarted/reloaded tree.
    final postcondition = await invoke(
      resolved,
      'ui.inspect',
      <String, Object?>{'sessionId': resolved.sessionId, 'profile': 'minimal'},
    );
    final ok = _operationSucceeded(postcondition);
    return writeEnvelope(
      action: action,
      session: resolved,
      ok: ok,
      state: <String, Object?>{'lifecycle': output, 'ui': postcondition.output},
      changed: changed,
      errors: _operationErrors(<CockpitOperationResult>[result, postcondition]),
      next: ok ? null : 'cockpit dev diagnose --session ${resolved.handleId}',
      failureExitCode: cockpitTemporaryExitCode,
    );
  }

  Future<int> writeUnavailable({
    required String action,
    required CockpitDevSessionResolution resolution,
  }) {
    final errors = resolution.errors.isEmpty
        ? const <Object?>[
            <String, Object?>{'code': 'developmentSessionUnavailable'},
          ]
        : resolution.errors;
    final reconnecting = resolution.session.lifecycle == 'connecting';
    return writeEnvelope(
      action: action,
      session: resolution.session,
      ok: false,
      state: resolution.state,
      changed: resolution.changed,
      errors: errors,
      next: reconnecting
          ? _reconnectingNext(resolution)
          : 'cockpit dev start --session ${resolution.session.handleId}',
      failureExitCode: cockpitTemporaryExitCode,
    );
  }

  String _reconnectingNext(CockpitDevSessionResolution resolution) {
    final state = resolution.state;
    final stateMap = state is Map<Object?, Object?> ? state : null;
    final status = stateMap?['status'];
    final statusMap = status is Map<Object?, Object?> ? status : null;
    final handle = resolution.session.handleId;
    if (statusMap?['appReachable'] == true &&
        statusMap?['remoteSessionReachable'] == false) {
      return 'cockpit dev recover --session $handle';
    }
    if (statusMap?.containsKey('appReachable') == true &&
        statusMap?['appReachable'] == null) {
      return 'cockpit target discover';
    }
    return 'cockpit dev status --session $handle';
  }

  bool? _appReachability(Map<String, Object?>? output) {
    final status = output?['status'];
    if (status is! Map<Object?, Object?> ||
        !status.containsKey('appReachable')) {
      return null;
    }
    return status['appReachable'] as bool?;
  }

  String? _commandFailureNext({
    required CockpitOperationResult result,
    required CockpitCommand command,
    required CockpitCliSessionHandle session,
  }) {
    final errors = _operationErrors(<CockpitOperationResult>[result]);
    final code = errors.isEmpty
        ? null
        : _firstCliFailureMap(errors.first)?['code'] as String?;
    if (!_locatorFailureCodes.contains(code) || command.locator == null) {
      return null;
    }
    if (command.locator!.ref != null) {
      return 'cockpit dev inspect --session ${session.handleId}';
    }
    final selector = CockpitSelector.format(command.locator!);
    return 'cockpit dev inspect ${cockpitShellArgument(selector)} '
        '--session ${session.handleId}';
  }

  Future<int> writeOperation({
    required String action,
    required CockpitCliSessionHandle session,
    required CockpitOperationResult result,
    required Object? state,
    required Object? changed,
    String? nextOnFailure,
    int failureExitCode = cockpitDataExitCode,
  }) {
    final ok = _operationSucceeded(result);
    return writeEnvelope(
      action: action,
      session: session,
      ok: ok,
      state: state,
      changed: changed,
      errors: _operationErrors(<CockpitOperationResult>[result]),
      next: ok
          ? null
          : nextOnFailure ??
                'cockpit dev diagnose --session ${session.handleId}',
      failureExitCode: failureExitCode,
    );
  }

  Future<int> writeEnvelope({
    required String action,
    required CockpitCliSessionHandle session,
    required bool ok,
    required Object? state,
    required Object? changed,
    List<Object?> errors = const <Object?>[],
    Object? evidence,
    String? next,
    int failureExitCode = cockpitDataExitCode,
  }) async {
    if (!ok &&
        (runtime.usesPathOutput ||
            runtime.outputSelection.format == CockpitCliFormat.none)) {
      final failure = _pathOutputFailure(errors, action: action);
      runtime.error(
        code: failure.code,
        message: failure.message,
        retryable: failure.retryable,
        category: failure.category,
        responsibleLayer: failure.responsibleLayer,
      );
      return failureExitCode;
    }
    await runtime.success(<String, Object?>{
      'ok': ok,
      'action': action,
      'session': session.handleId,
      'state': state,
      'changed': ?changed,
      'evidence': ?evidence,
      if (errors.isNotEmpty) 'errors': errors,
      'next': ?next,
    });
    return ok ? cockpitSuccessExitCode : failureExitCode;
  }

  CockpitCommand command({
    required CockpitCommandType type,
    Duration? timeout,
    CockpitLocator? locator,
    Map<String, Object?> parameters = const <String, Object?>{},
  }) => CockpitCommand(
    commandId: CockpitSecureTokenGenerator().nextResourceId('d'),
    commandType: type,
    locator: locator,
    parameters: parameters,
    snapshotOptions: const CockpitSnapshotOptions(maxTargets: 0),
    capturePolicy: CockpitCapturePolicy.onFailure,
    timeoutMs: (timeout ?? runtime.commandTimeout).inMilliseconds,
  );
}

const Set<String?> _locatorFailureCodes = <String?>{
  CockpitCommandError.targetNotFoundCode,
  CockpitCommandError.ambiguousTargetCode,
  CockpitCommandError.unsupportedCapabilityCode,
  CockpitCommandError.targetNotHittableCode,
  CockpitErrorCode.locatorNotFound,
};

/// Quotes [value] so a shell passes it on as one word.
String cockpitShellArgument(String value) {
  if (Platform.isWindows) {
    return "'${value.replaceAll("'", "''")}'";
  }
  return "'${value.replaceAll("'", "'\"'\"'")}'";
}

Map<String, Object?> _devSystemActionState(Map<String, Object?>? output) =>
    <String, Object?>{
      for (final key in const <String>[
        'availability',
        'strategy',
        'requires',
        'limitations',
        'recommendedNextStep',
        'changed',
        'errorCode',
        'errorMessage',
      ])
        if (output?[key] != null) key: output![key],
    };

String? _operationRecommendedNextStep(CockpitOperationResult result) {
  final output = result.output;
  final outputNext = output?['recommendedNextStep'];
  if (outputNext is String && outputNext.trim().isNotEmpty) {
    return outputNext;
  }
  final details = result.failure?.primary.redactedDetails;
  for (final key in const <String>['next', 'recommendedNextStep']) {
    final value = details?[key];
    if (value is String && value.trim().isNotEmpty) return value;
  }
  return null;
}

({
  String code,
  String message,
  bool retryable,
  String? category,
  String? responsibleLayer,
})
_pathOutputFailure(List<Object?> errors, {required String action}) {
  for (final error in errors) {
    final candidate = _firstCliFailureMap(error);
    if (candidate == null) continue;
    final code = candidate['code'];
    final message = candidate['message'];
    if (code is String &&
        code.isNotEmpty &&
        message is String &&
        message.isNotEmpty) {
      return (
        code: code,
        message: message,
        retryable: candidate['retryable'] == true,
        category: candidate['category'] as String?,
        responsibleLayer:
            candidate['responsibleLayer'] as String? ??
            candidate['layer'] as String?,
      );
    }
  }
  return (
    code: 'developmentOperationFailed',
    message: 'The $action operation did not complete.',
    retryable: false,
    category: null,
    responsibleLayer: null,
  );
}

Map<Object?, Object?>? _firstCliFailureMap(Object? value) {
  if (value is Map<Object?, Object?>) {
    if (value['code'] is String && value['message'] is String) return value;
    for (final child in value.values) {
      final nested = _firstCliFailureMap(child);
      if (nested != null) return nested;
    }
  } else if (value is Iterable<Object?>) {
    for (final child in value) {
      final nested = _firstCliFailureMap(child);
      if (nested != null) return nested;
    }
  }
  return null;
}

bool _operationSucceeded(CockpitOperationResult result) =>
    result.lifecycle == CockpitOperationLifecycle.completed &&
    result.outcome == CockpitOperationOutcome.succeeded &&
    !_containsFalseOutcome(result) &&
    !_containsDisqualifyingState(result);

bool _diagnosticReadSucceeded(CockpitOperationResult result) =>
    result.lifecycle == CockpitOperationLifecycle.completed &&
    result.outcome == CockpitOperationOutcome.succeeded &&
    !_containsFalseOutcome(result);

List<Object?> _diagnosticReadErrors(Iterable<CockpitOperationResult> results) =>
    <Object?>[
      for (final result in results)
        if (!_diagnosticReadSucceeded(result))
          result.failure?.toJson() ?? _productFailure(result),
    ];

bool _containsDisqualifyingState(CockpitOperationResult result) {
  final output = result.output;
  if (output == null) return false;
  if (result.kind == 'errors.read') return output['hasErrors'] == true;
  if (result.kind == 'network.read') {
    final summary = output['summary'];
    return summary is Map<Object?, Object?> &&
        (summary['failureCount'] as num? ?? 0) > 0;
  }
  return false;
}

bool _containsFalseOutcome(CockpitOperationResult result) {
  final output = result.output;
  if (output == null) return false;
  if (output['ok'] == false || output['success'] == false) return true;
  final command = output['command'];
  if (command is Map<Object?, Object?> && command['success'] == false) {
    return true;
  }
  if (result.kind == 'ui.waitIdle' && output['idle'] == false) {
    return true;
  }
  return false;
}

bool _hasTextAncestor(CockpitLocator? ancestor) {
  for (var current = ancestor; current != null; current = current.ancestor) {
    if (current.signals.any(
      (signal) => signal.kind == CockpitLocatorKind.text,
    )) {
      return true;
    }
  }
  return false;
}

List<Object?> _operationErrors(Iterable<CockpitOperationResult> results) =>
    <Object?>[
      for (final result in results)
        if (!_operationSucceeded(result))
          result.failure?.toJson() ?? _productFailure(result),
    ];

({String? code, String? message, Map<Object?, Object?> details})?
_extractCommandError(CockpitOperationResult result) {
  final output = result.output;
  final command = output?['command'];
  final commandError = command is Map<Object?, Object?>
      ? command['error']
      : null;
  if (commandError is Map<Object?, Object?>) {
    final details = commandError['details'];
    return (
      code: commandError['code'] as String?,
      message: commandError['message'] as String?,
      details: details is Map<Object?, Object?>
          ? details
          : const <Object?, Object?>{},
    );
  }
  final errorCode = output?['errorCode'];
  if (errorCode is String && errorCode.isNotEmpty) {
    return (
      code: errorCode,
      message: output?['errorMessage'] as String?,
      details: const <Object?, Object?>{},
    );
  }
  final primary = result.failure?.primary;
  if (primary != null) {
    return (
      code: primary.code,
      message: primary.message,
      details: primary.redactedDetails,
    );
  }
  return null;
}

bool _isRevealableMiss(CockpitOperationResult result) {
  final error = _extractCommandError(result);
  if (error == null) return false;
  final details = error.details;
  if (details['coveredByOverlay'] == true) return false;
  if (details['autoReveal'] == true) return false;
  if (error.code == CockpitCommandError.targetNotHittableCode) return true;
  if (error.code == CockpitCommandError.targetNotFoundCode) {
    if (details['matchedOffscreen'] == true) return true;
    final offscreen = details['offscreenCandidates'];
    return offscreen is List<Object?> && offscreen.isNotEmpty;
  }
  return false;
}

bool _hasCandidateDiagnostics(CockpitOperationResult result) {
  final details = _extractCommandError(result)?.details;
  if (details == null) return false;
  for (final key in const <String>[
    'nearestCandidates',
    'candidateHints',
    'offscreenCandidates',
  ]) {
    final value = details[key];
    if (value is List<Object?> && value.isNotEmpty) return true;
  }
  return false;
}

String _extractReadFailureMessage(
  CockpitOperationResult result, {
  required String fallback,
}) => _extractCommandError(result)?.message ?? fallback;

String? _nonEmptyValue(Object? value) {
  if (value is! String) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

CockpitTargetRegistry _registryFromSnapshot(
  CockpitSnapshot snapshot, {
  String? routeName,
}) {
  final registry = CockpitTargetRegistry(routeName: routeName);
  for (final target in snapshot.visibleTargets) {
    final layout = target.layout;
    registry.register(
      CockpitTarget(
        registrationId: target.registrationId,
        cockpitId: target.cockpitId,
        semanticId: target.semanticId,
        keyValue: target.keyValue,
        text: target.text,
        textParts: target.textParts.toSet(),
        tooltip: target.tooltip,
        typeName: target.typeName,
        role: target.role,
        path: target.path,
        scrollablePath: target.scrollablePath,
        scrollableKeyValue: target.scrollableKeyValue,
        scrollableTypeName: target.scrollableTypeName,
        routeName: target.routeName,
        isVisible: target.visible && !target.coveredByOverlay,
        coveredByOverlay: target.coveredByOverlay,
        supportedCommands: target.supportedCommands.toSet(),
        control: target.control,
        locatorAncestors: target.ancestors,
        geometryProvider: layout == null
            ? null
            : () => CockpitTargetGeometry(
                left: layout.dx,
                top: layout.dy,
                width: layout.width,
                height: layout.height,
                viewportLeft: 0,
                viewportTop: 0,
                viewportWidth: 0,
                viewportHeight: 0,
                viewId: 0,
              ),
      ),
    );
  }
  return registry;
}

int _assertErrorCount(Map<String, Object?>? output) {
  if (output == null) return 0;
  final summary = _objectMap(output['summary']);
  final summaryCount = summary?['errorCount'] ?? summary?['totalCount'];
  if (summaryCount is int) return summaryCount;
  final count = output['errorCount'];
  if (count is int) return count;
  final errors = output['errors'];
  if (errors is List<Object?>) return errors.length;
  return output['hasErrors'] == true ? 1 : 0;
}

int _assertNetworkFailureCount(Map<String, Object?>? output) {
  if (output == null) return 0;
  final summary = _objectMap(output['summary']);
  final failureCount = summary?['failureCount'];
  if (failureCount is num) return failureCount.toInt();
  final count = output['failureCount'];
  if (count is num) return count.toInt();
  final recent = output['recentFailures'];
  if (recent is List<Object?>) return recent.length;
  final entries = output['entries'];
  if (entries is List<Object?>) return entries.length;
  return 0;
}

Map<String, Object?> _productFailure(CockpitOperationResult result) {
  final output = result.output;
  final error = _extractCommandError(result);
  if (error != null && error.code != null && error.code!.isNotEmpty) {
    return <String, Object?>{
      'code': error.code,
      if (error.message != null && error.message!.isNotEmpty)
        'message': error.message,
      if (error.details.isNotEmpty) 'details': error.details,
      'operation': result.kind,
    };
  }
  if (result.kind == 'errors.read' && output?['hasErrors'] == true) {
    final errors = output?['errors'];
    return <String, Object?>{
      'code': 'runtimeErrors',
      'count': errors is List<Object?> ? errors.length : 1,
    };
  }
  if (result.kind == 'network.read') {
    final summary = output?['summary'];
    if (summary is Map<Object?, Object?>) {
      return <String, Object?>{
        'code': 'networkFailures',
        'count': summary['failureCount'],
      };
    }
  }
  return <String, Object?>{
    'code': 'productOutcomeFailed',
    'operation': result.kind,
  };
}

Map<Object?, Object?>? _objectMap(Object? value) {
  if (value is Map<Object?, Object?>) return value;
  if (value is Map) return Map<Object?, Object?>.from(value);
  return null;
}

Map<String, Object?> _locatorResult(Map<String, Object?> output) {
  final locator = output['locator'];
  if (locator is! Map<Object?, Object?>) {
    throw StateError('ui.inspect did not return bounded locator results.');
  }
  return Map<String, Object?>.from(locator);
}

Map<String, Object?> _watchProjection(Map<String, Object?>? output) {
  final snapshot = _objectMap(output?['snapshot']);
  final route =
      output?['routeName'] ?? snapshot?['routeName'] ?? snapshot?['route'];
  final rawTargets = snapshot?['visibleTargets'];
  final targets = rawTargets is List<Object?>
      ? rawTargets
            .whereType<Map<Object?, Object?>>()
            .map((target) {
              final map = Map<Object?, Object?>.from(target);
              return <String, Object?>{
                for (final key in const <String>[
                  'cockpitId',
                  'semanticId',
                  'keyValue',
                  'text',
                  'tooltip',
                  'typeName',
                  'visible',
                  'control',
                  'layout',
                  'style',
                ])
                  if (map[key] != null) key: map[key],
              };
            })
            .toList(growable: false)
      : const <Map<String, Object?>>[];
  return <String, Object?>{
    if (route is String && route.isNotEmpty) 'route': route,
    'count': targets.length,
    'targets': targets,
  };
}

Map<String, Object?> _watchChange(
  Map<String, Object?> previous,
  Map<String, Object?> current, {
  required int atMs,
}) {
  final previousRoute = previous['route'];
  final currentRoute = current['route'];
  final previousTargets = _watchTargetMap(previous['targets']);
  final currentTargets = _watchTargetMap(current['targets']);
  final added = currentTargets.keys
      .where((key) => !previousTargets.containsKey(key))
      .take(8)
      .map((key) => currentTargets[key]!)
      .toList(growable: false);
  final removed = previousTargets.keys
      .where((key) => !currentTargets.containsKey(key))
      .take(8)
      .toList(growable: false);
  final updated = currentTargets.keys
      .where(
        (key) =>
            previousTargets.containsKey(key) &&
            jsonEncode(previousTargets[key]) != jsonEncode(currentTargets[key]),
      )
      .take(8)
      .map(
        (key) => <String, Object?>{
          'id': key,
          'from': previousTargets[key],
          'to': currentTargets[key],
        },
      )
      .toList(growable: false);
  return <String, Object?>{
    'atMs': atMs,
    if (previousRoute != currentRoute) ...<String, Object?>{
      'from': previousRoute,
      'route': currentRoute,
    },
    if (added.isNotEmpty) 'added': added,
    if (removed.isNotEmpty) 'removed': removed,
    if (updated.isNotEmpty) 'updated': updated,
    'count': current['count'],
  };
}

Map<String, Map<String, Object?>> _watchTargetMap(Object? value) {
  if (value is! List<Object?>) return <String, Map<String, Object?>>{};
  final result = <String, Map<String, Object?>>{};
  for (final item in value.whereType<Map<Object?, Object?>>()) {
    final target = Map<String, Object?>.from(item);
    final base = _watchTargetIdentity(target);
    var key = base;
    var duplicate = 1;
    while (result.containsKey(key)) {
      key = '$base#$duplicate';
      duplicate += 1;
    }
    result[key] = target;
  }
  return result;
}

String _watchTargetIdentity(Map<String, Object?> target) {
  for (final field in const <String>[
    'cockpitId',
    'semanticId',
    'keyValue',
    'tooltip',
    'text',
    'typeName',
  ]) {
    final value = target[field];
    if (value is String && value.isNotEmpty) return '$field=$value';
  }
  return 'target=${jsonEncode(target)}';
}

({String artifactId, String name, String mediaType})? _treeArtifact(
  Object? value,
) {
  final output = _objectMap(value);
  final snapshot = _objectMap(output?['snapshot']);
  final treeArtifact = _objectMap(snapshot?['treeArtifactRef']);
  final reference = _objectMap(treeArtifact?['artifactRef']);
  final artifactId = reference?['artifactId'];
  final name = reference?['name'];
  final mediaType = reference?['mediaType'];
  if (artifactId is! String ||
      artifactId.isEmpty ||
      name is! String ||
      name.isEmpty ||
      mediaType is! String ||
      mediaType.isEmpty) {
    return null;
  }
  return (artifactId: artifactId, name: name, mediaType: mediaType);
}

Map<String, Object?> _optionalMapEntry(String key, Object? value) =>
    value == null ? const <String, Object?>{} : <String, Object?>{key: value};

int _diagnosticErrorCount(Object? value) {
  final map = _objectMap(value);
  final errors = map?['errors'];
  return errors is List<Object?> ? errors.length : 0;
}

int _diagnosticFailureCount(Object? value) {
  final map = _objectMap(value);
  final summary = _objectMap(map?['summary']);
  final count = summary?['failureCount'];
  return count is num ? count.toInt() : 0;
}

List<Map<String, Object?>> _objectRows(Object? value) => value is List<Object?>
    ? value
          .whereType<Map<Object?, Object?>>()
          .map(Map<String, Object?>.from)
          .toList(growable: false)
    : const <Map<String, Object?>>[];

Map<String, Object?> _sessionIdentity(CockpitCliSessionHandle session) =>
    <String, Object?>{
      if (session.projectPath != null) 'projectPath': session.projectPath,
      if (session.checkoutPath != null) 'checkoutPath': session.checkoutPath,
      if (session.entrypoint != null) 'entrypoint': session.entrypoint,
      if (session.platform != null) 'platform': session.platform,
      if (session.deviceId != null) 'deviceId': session.deviceId,
      if (session.flavor != null) 'flavor': session.flavor,
    };

bool _identitiesChanged(
  CockpitCliSessionHandle before,
  CockpitCliSessionHandle after,
) =>
    before.sessionId != after.sessionId ||
    before.appId != after.appId ||
    before.targetId != after.targetId;

Object? _changed(Map<String, Object?>? output) {
  if (output == null) return null;
  final command = output['command'];
  if (command is Map<Object?, Object?> && command['success'] == true) {
    return command['changed'];
  }
  return null;
}
