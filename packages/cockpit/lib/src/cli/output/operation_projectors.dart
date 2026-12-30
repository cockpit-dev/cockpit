part of '../cockpit_cli_output.dart';

Map<String, Object?> _compactOperationResult(
  Map<Object?, Object?> value, {
  required bool more,
}) {
  final output = value['output'];
  final kind = value['kind'];
  final rawFailure = value['failure'];
  final failure = rawFailure is Map<Object?, Object?> ? rawFailure : null;
  final startedAt = DateTime.tryParse('${value['startedAt'] ?? ''}');
  final finishedAt = DateTime.tryParse('${value['finishedAt'] ?? ''}');
  return <String, Object?>{
    ..._pick(value, const <String>['operationId', 'kind', 'sessionHandle']),
    if (more && value['idempotencyKey'] != null)
      'idempotencyKey': value['idempotencyKey'],
    if (value['replayed'] == true) 'replayed': true,
    if (value['lifecycle'] != null && value['lifecycle'] != 'completed')
      'lifecycle': value['lifecycle'],
    if ((more || failure == null) &&
        value['outcome'] != null &&
        value['outcome'] != 'succeeded')
      'outcome': value['outcome'],
    if (more) ..._pick(value, const <String>['rootId', 'workspaceId']),
    if (more && startedAt != null && finishedAt != null)
      'durationMs': finishedAt.difference(startedAt).inMilliseconds,
    if (output is Map<Object?, Object?>)
      'output': _compactOperationPayload(
        kind is String ? kind : '',
        output,
        operation: value,
        more: more,
      )
    else
      'output': ?output,
    if (failure != null)
      'failure': _compactFailure(failure, more: more, includeDetails: true),
  };
}

Map<String, Object?> _compactTaskOperationResult(
  Map<Object?, Object?> value, {
  required bool more,
}) {
  final result = _compactOperationResult(value, more: more)..remove('kind');
  final output = result.remove('output');
  if (output is! Map<Object?, Object?>) {
    if (output != null) result['output'] = output;
    return result;
  }
  for (final entry in output.entries) {
    if (entry.key is! String || entry.value == null) continue;
    final key = entry.key! as String;
    if (result.containsKey(key) && result[key] != entry.value) {
      result['output'] = output;
      return result;
    }
    result[key] = entry.value;
  }
  return result;
}

Map<String, Object?> _compactOperationPayload(
  String kind,
  Map<Object?, Object?> output, {
  required Map<Object?, Object?> operation,
  required bool more,
}) {
  final compacted = switch (kind) {
    'analyze.files' => _compactAnalysisOutput(output, more: more),
    'analyze.workspace' ||
    'fix.workspace' ||
    'format.workspace' ||
    'test.workspace' ||
    'package.pub' ||
    'shell.run' => _compactProcessOutput(output, more: more),
    'lsp.request' => _compactLspOutput(output, more: more),
    'ui.inspect' => _compactUiOutput(output, more: more),
    'surface.inspect' => _compactSurfaceOutput(output, more: more),
    'logs.read' ||
    'session.logs.read' => _compactLogsOutput(output, more: more),
    'network.read' => _compactNetworkOutput(output, more: more),
    'errors.read' => _compactErrorsOutput(output, more: more),
    'command.run' ||
    'command.remote.execute' => _compactInteractiveOutput(output, more: more),
    'command.batch' || 'command.remote.batch' => _compactInteractiveBatchOutput(
      output,
      more: more,
    ),
    'system.action' => _compactSystemActionOutput(output, more: more),
    'app.reload' ||
    'app.restart' ||
    'session.development.launch' ||
    'session.development.get' ||
    'session.development.reload' ||
    'session.development.stop' ||
    'app.launch' ||
    'target.launch' => _compactDevelopmentOutput(output, more: more),
    'development.probe.collect' => _compactProbeOutput(output, more: more),
    'development.probe.compare' => _compactProbeComparisonOutput(
      output,
      more: more,
    ),
    'lease.list' => _compactLeaseListOutput(output, more: more),
    _ => _compactGenericOperationOutput(output, more: more),
  };
  compacted.removeWhere(
    (key, child) => _repeatsOperationIdentity(key, child, operation),
  );
  return compacted;
}

Map<String, Object?> _compactSystemActionOutput(
  Map<Object?, Object?> output, {
  required bool more,
}) => <String, Object?>{
  ..._pick(output, const <String>['action', 'changed', 'path']),
  if (output['availability'] != null && output['availability'] != 'available')
    'availability': output['availability'],
  if (more)
    ..._pick(output, const <String>[
      'strategy',
      'requires',
      'limitations',
      'recommendedNextStep',
      'command',
      'exitCode',
      'stderr',
    ]),
  ..._pick(output, const <String>['errorCode', 'errorMessage', 'errorDetails']),
};

Map<String, Object?> _compactAnalysisOutput(
  Map<Object?, Object?> output, {
  required bool more,
}) {
  final rawDiagnostics = output['diagnostics'];
  final diagnostics = rawDiagnostics is List<Object?>
      ? rawDiagnostics.whereType<Map<Object?, Object?>>().toList(
          growable: false,
        )
      : const <Map<Object?, Object?>>[];
  diagnostics.sort((left, right) {
    final severity = _diagnosticRank(
      left['severity'],
    ).compareTo(_diagnosticRank(right['severity']));
    if (severity != 0) return severity;
    return '${left['path']}:${left['line']}:${left['column']}'.compareTo(
      '${right['path']}:${right['line']}:${right['column']}',
    );
  });
  return <String, Object?>{
    ..._pick(output, const <String>[
      'success',
      'summary',
      'totalDiagnostics',
      'severityCounts',
    ]),
    if (output['diagnosticsTruncated'] == true) 'diagnosticsTruncated': true,
    if (more) ..._pick(output, const <String>['toolchain', 'paths']),
    if (diagnostics.isNotEmpty)
      'diagnostics': <Map<String, Object?>>[
        for (final diagnostic in diagnostics)
          _pick(
            diagnostic,
            more
                ? const <String>[
                    'severity',
                    'code',
                    'message',
                    'path',
                    'line',
                    'column',
                    'endLine',
                    'endColumn',
                    'correction',
                  ]
                : const <String>[
                    'severity',
                    'code',
                    'message',
                    'path',
                    'line',
                    'column',
                  ],
          ),
      ],
    if (output['success'] != true)
      ..._pick(output, const <String>['stderrPreview', 'stdoutPreview']),
    if (more) ..._pick(output, const <String>['command', 'exitCode']),
  };
}

int _diagnosticRank(Object? severity) => switch ('$severity'.toLowerCase()) {
  'error' => 0,
  'warning' => 1,
  'info' => 2,
  _ => 3,
};

Map<String, Object?> _compactProcessOutput(
  Map<Object?, Object?> output, {
  required bool more,
}) => <String, Object?>{
  ..._pick(output, const <String>['success', 'exitCode']),
  if (more) ..._pick(output, const <String>['command']),
  if (_nonEmpty(output['stderr'])) 'stderr': output['stderr'],
  if (_nonEmpty(output['stdout'])) 'stdout': output['stdout'],
};

Map<String, Object?> _compactLspOutput(
  Map<Object?, Object?> output, {
  required bool more,
}) => <String, Object?>{
  ..._pick(output, const <String>[
    'command',
    'summary',
    'found',
    'path',
    'line',
    'column',
    'contents',
    'signature',
    'locations',
    'symbols',
    'items',
  ]),
  if (more)
    for (final entry in output.entries)
      if (entry.key is String &&
          entry.key != 'workspaceRoot' &&
          entry.value != null)
        entry.key! as String: entry.value,
};

Map<String, Object?> _compactUiOutput(
  Map<Object?, Object?> output, {
  required bool more,
}) => <String, Object?>{
  if (output['app'] is Map<Object?, Object?>)
    'app': _pick(output['app']! as Map<Object?, Object?>, const <String>[
      'appId',
      'targetId',
      'platform',
      'state',
    ]),
  ..._pick(output, const <String>[
    'routeName',
    'diagnosticLevel',
    'truncated',
    'uiSummary',
    'delta',
    'snapshotRef',
  ]),
  if (more) ..._pick(output, const <String>['diagnostics', 'snapshot']),
};

Map<String, Object?> _compactSurfaceOutput(
  Map<Object?, Object?> output, {
  required bool more,
}) => <String, Object?>{
  if (output['target'] is Map<Object?, Object?>)
    'target': _pick(
      output['target']! as Map<Object?, Object?>,
      more
          ? const <String>[
              'targetId',
              'platform',
              'deviceId',
              'targetKind',
              'environment',
              'state',
            ]
          : const <String>['targetId', 'platform', 'targetKind', 'state'],
    ),
  ..._pick(output, const <String>[
    'surfaceKind',
    'selectedPlane',
    'routeName',
    'recommendedNextStep',
    'diagnosticLevel',
    'truncated',
    'uiSummary',
    'delta',
    'snapshotRef',
  ]),
  if (output['capabilityProfile'] is Map<Object?, Object?>)
    'capabilities': _compactCapabilities(
      output['capabilityProfile']! as Map<Object?, Object?>,
      more: more,
    ),
  if (more) ..._pick(output, const <String>['diagnostics', 'snapshot']),
};

Map<String, Object?> _compactLogsOutput(
  Map<Object?, Object?> output, {
  required bool more,
}) {
  final rawLines = output['lines'];
  final lines = rawLines is List<Object?> ? rawLines : const <Object?>[];
  final maximum = more ? 32 : 8;
  final start = max(0, lines.length - maximum);
  return <String, Object?>{
    ..._pick(output, const <String>[
      'appId',
      'source',
      'available',
      'routeName',
      'missingReason',
      'truncated',
    ]),
    'lineCount': lines.length,
    if (start > 0) 'omittedLineCount': start,
    if (lines.isNotEmpty) 'order': 'newestFirst',
    if (lines.isNotEmpty)
      'lines': lines
          .skip(start)
          .toList(growable: false)
          .reversed
          .toList(growable: false),
  };
}

Map<String, Object?> _compactNetworkOutput(
  Map<Object?, Object?> output, {
  required bool more,
}) {
  final entries = output['entries'];
  final failures = output['recentFailures'];
  final endpoints = output['endpointSummaries'];
  final summary = output['summary'];
  return <String, Object?>{
    ..._pick(output, const <String>['available', 'routeName']),
    // A scenario in effect explains whatever the rows below show, and so
    // does the one the next launch would start from while it is another.
    if (_compactWorldState(output['world'])
        case final Map<Object?, Object?> world)
      'world': world,
    if (output['declaredWorld'] case final String declared)
      'declaredWorld': declared,
    if (summary is Map<Object?, Object?>)
      'summary': <String, Object?>{
        'total': summary['totalEntryCount'],
        'captured': summary['capturedEntryCount'],
        'failed': summary['failureCount'],
        'active': summary['inFlightCount'],
        if (summary['truncated'] == true) 'truncated': true,
        if (more && summary['query'] != null) 'query': summary['query'],
      },
    if (endpoints is List<Object?> && endpoints.isNotEmpty)
      'endpoints': <Object?>[
        for (final endpoint in endpoints)
          if (endpoint is Map<Object?, Object?>)
            <String, Object?>{
              'method': endpoint['method'],
              'uri': endpoint['uriPattern'],
              'count': endpoint['requestCount'],
              if ((endpoint['failureCount'] as num? ?? 0) > 0)
                'failed': endpoint['failureCount'],
              'avgMs': endpoint['averageDurationMs'],
              if (more) 'status': endpoint['lastStatusCode'],
            },
      ],
    if (entries is List<Object?> && entries.isNotEmpty)
      'entries': <Object?>[
        for (final entry in entries)
          if (entry is Map<Object?, Object?>)
            _compactNetworkEntry(entry, more: more),
      ]
    else if (failures is List<Object?> && failures.isNotEmpty)
      'failures': <Object?>[
        for (final entry in failures)
          if (entry is Map<Object?, Object?>)
            _compactNetworkEntry(entry, more: more),
      ],
    if (more)
      ..._pick(output, const <String>['source', 'endpointSummariesTruncated']),
  };
}

Map<String, Object?> _compactNetworkEntry(
  Map<Object?, Object?> entry, {
  required bool more,
}) {
  final webSocket = entry['webSocket'];
  return <String, Object?>{
    'id': entry['requestId'],
    'method': entry['method'],
    'uri': entry['uri'],
    if (entry['protocol'] != null && entry['protocol'] != 'http')
      'protocol': entry['protocol'],
    if (entry['statusCode'] != null) 'status': entry['statusCode'],
    if (entry['world'] case final Map<Object?, Object?> world)
      'world': Map<String, Object?>.from(world),
    if (entry['unmatchedHints'] case final List<Object?> hints
        when hints.isNotEmpty)
      'unmatchedHints': hints,
    'state': entry['state'],
    if (entry['durationMs'] != null) 'ms': entry['durationMs'],
    if (entry['error'] != null) 'error': entry['error'],
    if (webSocket is Map<Object?, Object?>)
      'socket': _compactSocket(webSocket, more: more),
    if (more)
      ..._pick(entry, const <String>[
        'startedAt',
        'updatedAt',
        'requestBodyBytes',
        'responseBodyBytes',
      ]),
    if (entry['requestBodyTruncated'] == true) 'requestBodyTruncated': true,
    if (entry['responseBodyTruncated'] == true) 'responseBodyTruncated': true,
  };
}

Map<String, Object?> _compactSocket(
  Map<Object?, Object?> socket, {
  required bool more,
}) {
  final recent = socket['recentFrames'];
  final frames = recent is List<Object?>
      ? recent.whereType<Map<Object?, Object?>>().toList(growable: false)
      : const <Map<Object?, Object?>>[];
  return <String, Object?>{
    if ((socket['sentFrames'] as num? ?? 0) > 0) 'sent': socket['sentFrames'],
    if ((socket['receivedFrames'] as num? ?? 0) > 0)
      'received': socket['receivedFrames'],
    if (more && (socket['sentBytes'] as num? ?? 0) > 0)
      'sentBytes': socket['sentBytes'],
    if (more && (socket['receivedBytes'] as num? ?? 0) > 0)
      'receivedBytes': socket['receivedBytes'],
    if (frames.isNotEmpty) 'last': _compactSocketFrame(frames.last, more: more),
    if (more && frames.isNotEmpty)
      'frames': <Map<String, Object?>>[
        for (final frame in frames) _compactSocketFrame(frame, more: true),
      ],
    if (socket['framesTruncated'] == true) 'partial': true,
  };
}

Map<String, Object?> _compactSocketFrame(
  Map<Object?, Object?> frame, {
  required bool more,
}) => <String, Object?>{
  ..._pick(frame, const <String>['sequence', 'direction', 'kind', 'preview']),
  if (more) ..._pick(frame, const <String>['at', 'payloadBytes']),
  if (more && frame['finalFragment'] == false) 'final': false,
  if (more && frame['compressed'] == true) 'compressed': true,
};

Map<String, Object?> _compactErrorsOutput(
  Map<Object?, Object?> output, {
  required bool more,
}) {
  final rawErrors = output['errors'];
  final errors = rawErrors is List<Object?> ? rawErrors : const <Object?>[];
  return <String, Object?>{
    ..._pick(output, const <String>['appId', 'source', 'routeName']),
    if (more || errors.isNotEmpty) 'errorCount': errors.length,
    if (errors.isNotEmpty)
      'errors': <Object?>[
        for (final error in errors.take(more ? 20 : 4))
          if (error is Map<Object?, Object?>)
            _pick(
              error,
              more
                  ? const <String>[
                      'kind',
                      'message',
                      'source',
                      'routeName',
                      'recordedAt',
                    ]
                  : const <String>['kind', 'message', 'routeName'],
            )
          else
            error,
      ],
  };
}

Map<String, Object?> _compactInteractiveOutput(
  Map<Object?, Object?> output, {
  required bool more,
}) {
  final command = output['command'];
  final commandMap = command is Map<Object?, Object?> ? command : null;
  final successful = commandMap?['success'] != false;
  final usedFallback = commandMap?['usedCaptureFallback'] == true;
  final changed = output['changed'];
  return <String, Object?>{
    if (commandMap != null)
      'command': _pick(
        commandMap,
        more
            ? const <String>[
                'commandId',
                'commandType',
                'success',
                'durationMs',
                'locatorResolution',
                'usedCaptureFallback',
                'degradationReason',
                'surface',
                'changed',
                'error',
              ]
            : <String>[
                'commandType',
                if (!successful) 'success',
                'durationMs',
                if (usedFallback) 'usedCaptureFallback',
                'degradationReason',
                if (_unexpectedCommandSurface(commandMap)) 'surface',
                'error',
              ],
      ),
    ..._pick(output, const <String>['selectedPlane']),
    if (more || usedFallback || !successful)
      ..._pick(output, const <String>['fallbackTrail']),
    if (changed is bool) 'changed': changed,
    ..._pick(output, const <String>['whatMatters']),
    if (more || !successful) ..._pick(output, const <String>['uiSummary']),
    if (_nonEmpty(output['delta'])) 'delta': output['delta'],
    ..._pick(output, const <String>['snapshotRef', 'recommendedNextStep']),
    if (_nonEmpty(output['artifacts'])) 'artifacts': output['artifacts'],
    if (more)
      ..._pick(output, const <String>[
        'diagnostics',
        'runtimeSteps',
        'snapshot',
      ]),
  };
}

bool _unexpectedCommandSurface(Map<Object?, Object?> command) {
  final surface = command['surface'];
  return surface is Map<Object?, Object?> && surface['relation'] != 'app';
}

Map<String, Object?> _compactInteractiveBatchOutput(
  Map<Object?, Object?> output, {
  required bool more,
}) => <String, Object?>{
  ..._pick(output, const <String>[
    'summary',
    'recordingResult',
    'finalSnapshot',
  ]),
  if (output['results'] is List<Object?>)
    'results': <Object?>[
      for (final result in output['results']! as List<Object?>)
        if (result is Map<Object?, Object?>)
          _compactInteractiveOutput(result, more: more)
        else
          result,
    ],
};
