part of '../cockpit_cli_output.dart';

Map<String, Object?> _compactDevelopmentOutput(
  Map<Object?, Object?> output, {
  required bool more,
}) {
  final result = <String, Object?>{
    ..._pick(output, const <String>[
      'appId',
      'sessionId',
      'targetId',
      'state',
      'success',
      'ready',
      'processId',
      'platform',
      'routeName',
      'reloadGeneration',
      'vmServiceUri',
      'message',
    ]),
  };
  final status = output['status'];
  if (status is Map<Object?, Object?>) {
    final compactStatus = _pick(
      status,
      more
          ? const <String>[
              'state',
              'developmentSessionId',
              'appReachable',
              'remoteSessionReachable',
              'reloadGeneration',
              'lastReloadSucceeded',
              'lastStatusAt',
              'error',
            ]
          : const <String>[
              'state',
              'developmentSessionId',
              'appReachable',
              'remoteSessionReachable',
              'reloadGeneration',
              'lastReloadSucceeded',
              'error',
            ],
    );
    _removeRepeatedDevelopmentIdentity(compactStatus, result);
    for (final entry in compactStatus.entries) {
      result.putIfAbsent(entry.key, () => entry.value);
    }
  }
  for (final key in const <String>['app', 'target', 'sessionHandle']) {
    final child = output[key];
    if (child is! Map<Object?, Object?>) continue;
    final compactChild = _pick(
      child,
      more
          ? const <String>[
              'appId',
              'sessionId',
              'targetId',
              'platform',
              'deviceId',
              'targetKind',
              'state',
              'status',
              'processId',
              'mode',
              'reloadGeneration',
            ]
          : const <String>[
              'appId',
              'sessionId',
              'targetId',
              'platform',
              'state',
              'status',
              'processId',
            ],
    );
    _removeRepeatedDevelopmentIdentity(compactChild, result);
    if (compactChild.isNotEmpty) result[key] = compactChild;
  }
  if (output['capabilities'] is Map<Object?, Object?>) {
    result['capabilities'] = _compactCapabilities(
      output['capabilities']! as Map<Object?, Object?>,
      more: more,
    );
  }
  return result;
}

void _removeRepeatedDevelopmentIdentity(
  Map<String, Object?> child,
  Map<String, Object?> parent,
) {
  for (final key in const <String>[
    'appId',
    'sessionId',
    'targetId',
    'processId',
    'reloadGeneration',
  ]) {
    if (child[key] != null && child[key] == parent[key]) child.remove(key);
  }
  if (child['developmentSessionId'] != null &&
      child['developmentSessionId'] == parent['sessionId']) {
    child.remove('developmentSessionId');
  }
}

Map<String, Object?> _compactProbeOutput(
  Map<Object?, Object?> output, {
  required bool more,
}) {
  final probe = output['probe'];
  return <String, Object?>{
    if (probe is Map<Object?, Object?>)
      'probe': more
          ? Map<String, Object?>.from(probe)
          : _pick(probe, const <String>[
              'probeId',
              'capturedAt',
              'reason',
              'checkpoint',
              'routeName',
              'reloadGeneration',
              'ui',
              'network',
              'runtime',
              'screenshot',
            ]),
    ..._pick(output, const <String>['warnings']),
  };
}

Map<String, Object?> _compactProbeComparisonOutput(
  Map<Object?, Object?> output, {
  required bool more,
}) => <String, Object?>{
  if (output['fromProbe'] is Map<Object?, Object?>)
    'fromProbeId': (output['fromProbe']! as Map<Object?, Object?>)['probeId'],
  if (output['toProbe'] is Map<Object?, Object?>)
    'toProbeId': (output['toProbe']! as Map<Object?, Object?>)['probeId'],
  ..._pick(output, const <String>['delta']),
  if (more) ..._pick(output, const <String>['fromProbe', 'toProbe']),
};

Map<String, Object?> _compactCapabilities(
  Map<Object?, Object?> capabilities, {
  required bool more,
}) {
  if (more) {
    return _pick(capabilities, const <String>[
      'surfaceKinds',
      'supportedCommands',
      'actionCapabilities',
      'evidenceCapabilities',
      'qualityFlags',
    ]);
  }
  final surfaceCount = _listLength(capabilities['surfaceKinds']);
  final commandCount = _listLength(capabilities['supportedCommands']);
  final actionCount = _listLength(capabilities['actionCapabilities']);
  final evidenceCount = _listLength(capabilities['evidenceCapabilities']);
  final qualityFlags = capabilities['qualityFlags'];
  return <String, Object?>{
    if (surfaceCount > 0) 'surfaceCount': surfaceCount,
    if (commandCount > 0) 'commandCount': commandCount,
    if (actionCount > 0) 'actionCount': actionCount,
    if (evidenceCount > 0) 'evidenceCount': evidenceCount,
    if (qualityFlags is List<Object?> && qualityFlags.isNotEmpty)
      'qualityFlags': qualityFlags,
  };
}

Map<String, Object?> _compactLeaseListOutput(
  Map<Object?, Object?> output, {
  required bool more,
}) {
  final rawItems = output['items'];
  final items = rawItems is List<Object?>
      ? rawItems.whereType<Map<Object?, Object?>>().toList(growable: false)
      : const <Map<Object?, Object?>>[];
  final counts = <String, int>{};
  for (final item in items) {
    final state = item['state'];
    if (state is String) counts[state] = (counts[state] ?? 0) + 1;
  }
  final actionable = items.where((item) => item['state'] != 'released').toList()
    ..sort((left, right) {
      final rank = _leaseStateRank(
        left['state'],
      ).compareTo(_leaseStateRank(right['state']));
      if (rank != 0) return rank;
      return '${right['requestedAt']}'.compareTo('${left['requestedAt']}');
    });
  return <String, Object?>{
    ..._pick(output, const <String>['total', 'next']),
    'counts': counts,
    'actionableCount': actionable.length,
    if (actionable.isNotEmpty)
      'items': <Map<String, Object?>>[
        for (final item in actionable)
          _pick(
            item,
            more
                ? item.keys.whereType<String>()
                : const <String>[
                    'leaseId',
                    'resourceKind',
                    'resourceId',
                    'state',
                    'ownerId',
                    'requestedAt',
                    'expiresAt',
                  ],
          ),
      ],
  };
}

Map<String, Object?> _compactGenericOperationOutput(
  Map<Object?, Object?> output, {
  required bool more,
}) {
  if (more) {
    return <String, Object?>{
      for (final entry in output.entries)
        if (entry.key is String && entry.value != null)
          entry.key! as String: entry.value,
    };
  }
  const preferred = <String>[
    'success',
    'valid',
    'available',
    'found',
    'state',
    'status',
    'summary',
    'message',
    'count',
    'totalCount',
    'items',
    'failure',
    'error',
    'recommendedNextStep',
  ];
  final result = _pick(output, preferred);
  if (result.isNotEmpty) return result;
  return <String, Object?>{
    for (final entry in output.entries.take(8))
      if (entry.key is String && entry.value != null)
        entry.key! as String: entry.value,
  };
}

bool _nonEmpty(Object? value) => value is String
    ? value.trim().isNotEmpty
    : value is Iterable<Object?>
    ? value.isNotEmpty
    : value != null;

bool _repeatsOperationIdentity(
  String key,
  Object? child,
  Map<Object?, Object?> operation,
) =>
    const <String>{'operationId', 'rootId', 'workspaceId'}.contains(key) &&
    child == operation[key];

Map<String, Object?> _compactTargetInspection(
  Map<Object?, Object?> value, {
  required bool more,
}) {
  final capability = value['capabilityProfile'];
  final system = value['systemControl'];
  return <String, Object?>{
    ..._pick(value, <String>[
      if (more) 'targetId',
      'platform',
      'targetKind',
      'foregroundSurface',
      'selectedPlane',
      'currentRouteName',
    ]),
    if (more && value['fallbackTrail'] != null)
      'fallbackTrail': value['fallbackTrail'],
    if (capability is Map<Object?, Object?>)
      'capabilities': _compactCapabilities(capability, more: more),
    if (more && value['uiSummary'] != null) 'uiSummary': value['uiSummary'],
    if (value['whatMatters'] != null) 'whatMatters': value['whatMatters'],
    if (system is Map<Object?, Object?>)
      'systemControl': more
          ? _pick(system, const <String>[
              'adapter',
              'preferredPlane',
              'fallbackOrder',
              'availableActions',
              'blockedActions',
              'actionGroups',
              'recommendedNextStep',
            ])
          : <String, Object?>{
              ..._pick(system, const <String>['adapter', 'preferredPlane']),
              'availableActionCount': _listLength(system['availableActions']),
              'blockedActionCount': _listLength(system['blockedActions']),
            },
    if (more && value['snapshotRef'] != null)
      'snapshotRef': value['snapshotRef'],
    if (more && value['snapshot'] != null) 'snapshot': value['snapshot'],
    if (value['recommendedNextStep'] != null)
      'recommendedNextStep': value['recommendedNextStep'],
  };
}

Map<String, Object?> _compactRun(
  Map<Object?, Object?> value, {
  required bool more,
}) => <String, Object?>{
  ..._pick(value, const <String>[
    'runId',
    'documentKind',
    'documentId',
    'lifecycle',
    'outcome',
    'stability',
  ]),
  if (more)
    ..._pick(value, const <String>[
      'workspaceId',
      'submittedAt',
      'startedAt',
      'finishedAt',
      'caseIds',
      'activeAttemptIds',
    ]),
  if (!more) 'caseCount': _listLength(value['caseIds']),
  if (!more && _listLength(value['activeAttemptIds']) > 0)
    'activeAttemptCount': _listLength(value['activeAttemptIds']),
  if (value['failure'] is Map<Object?, Object?>)
    'failure': _compactFailure(
      value['failure']! as Map<Object?, Object?>,
      more: more,
    ),
};

int _listLength(Object? value) => value is List<Object?> ? value.length : 0;

Object? _compactDaemonLogLine(Object? value) {
  if (value is! String) return value;
  try {
    final decoded = jsonDecode(value);
    if (decoded is! Map<Object?, Object?>) return value;
    final fields = decoded['fields'];
    final fieldMap = fields is Map<Object?, Object?> ? fields : null;
    Map<Object?, Object?>? nested;
    final nestedLine = fieldMap?['line'];
    if (nestedLine is String) {
      try {
        final nestedDecoded = jsonDecode(nestedLine);
        if (nestedDecoded is Map<Object?, Object?>) nested = nestedDecoded;
      } on FormatException {
        // Keep the bounded outer log record when a worker line is plain text.
      }
    }
    final nestedFields = nested?['fields'];
    final nestedFieldMap = nestedFields is Map<Object?, Object?>
        ? nestedFields
        : null;
    return <String, Object?>{
      if (decoded['timestamp'] != null) 'timestamp': decoded['timestamp'],
      if ((nested?['level'] ?? decoded['level']) != null)
        'level': nested?['level'] ?? decoded['level'],
      if ((nested?['message'] ?? decoded['message']) != null)
        'message': nested?['message'] ?? decoded['message'],
      if (nested != null) 'source': 'workspaceWorker',
      for (final key in const <String>['workspaceId', 'processId'])
        if (fieldMap?[key] != null) key: fieldMap![key],
      for (final key in const <String>['operationKind', 'errorType', 'error'])
        if ((nestedFieldMap?[key] ?? fieldMap?[key]) != null)
          key: nestedFieldMap?[key] ?? fieldMap?[key],
    };
  } on FormatException {
    return value;
  }
}

int _leaseStateRank(Object? state) => switch (state) {
  'quarantined' => 0,
  'active' || 'acquired' => 1,
  'queued' || 'requested' => 2,
  'expired' => 3,
  _ => 4,
};

Map<String, Object?>? _compactCollection(
  String command,
  Map<Object?, Object?> value,
  CockpitCliOutputView view,
) {
  final more = view == CockpitCliOutputView.more;
  final keys = switch (command) {
    'root.list' => <String>[
      'rootId',
      'state',
      'label',
      'canonicalPath',
      if (more) 'createdAt',
    ],
    'workspace.list' => <String>[
      'workspaceId',
      'projectId',
      'rootId',
      'state',
      'canonicalPath',
      if (more) ...<String>['engineVersion', 'createdAt', 'updatedAt'],
    ],
    'workspace.documents' || 'case.list' || 'suite.list' => <String>[
      'documentId',
      'kind',
      'relativePath',
      'authoredId',
      'caseId',
      'title',
      if (more) ...<String>['modifiedAt', 'cases'],
    ],
    'session.list' => <String>[
      'handleId',
      'projectPath',
      'entrypoint',
      'platform',
      'deviceId',
      'flavor',
      'last',
      if (more) ...<String>[
        'sessionId',
        'workspaceId',
        'targetId',
        'appId',
        'checkoutPath',
        'updatedAt',
      ],
    ],
    'target.discover' || 'target.list' => <String>[
      'targetId',
      'platform',
      'deviceId',
      'targetKind',
      'environment',
      'mode',
      'appId',
      'state',
      'entrypoint',
      if (more) ...<String>['flavor', 'wdaUrl', 'cdpUrl'],
    ],
    'artifact.list' => <String>[
      'artifactId',
      'attemptId',
      'stepExecutionId',
      'kind',
      'relativePath',
      'mediaType',
      if (more) ...<String>['createdAt', 'role'],
    ],
    'run.events' => <String>[
      'sequence',
      'kind',
      'caseId',
      'stepExecutionId',
      'status',
      'lifecycle',
      'outcome',
      'stability',
      'requestedPlane',
      'actualPlane',
      if (more) ...<String>[
        'timestamp',
        'message',
        'durationMs',
        'failure',
        'artifacts',
      ],
    ],
    _ => null,
  };
  if (keys == null) return null;
  final rawItems = value['items']! as List<Object?>;
  return <String, Object?>{
    ..._pick(value, const <String>[
      'totalCount',
      'requestedRelativePath',
      'workspaceRoot',
      'hint',
    ]),
    'items': <Object?>[
      for (final item in rawItems)
        if (item is Map<Object?, Object?>)
          <String, Object?>{
            for (final key in keys)
              if (item[key] != null) key: item[key],
            if (item['cases'] is List<Object?> &&
                (item['cases']! as List<Object?>).isNotEmpty)
              'caseCount': (item['cases']! as List<Object?>).length,
            if (item['failure'] is Map<Object?, Object?>)
              'failure': _compactFailure(
                item['failure']! as Map<Object?, Object?>,
                more: more,
              ),
          }
        else
          item,
    ],
  };
}

Map<String, Object?> _compactRunList(
  Map<Object?, Object?> value, {
  required bool more,
}) {
  final rawItems = value['items']! as List<Object?>;
  return <String, Object?>{
    ..._pick(value, const <String>['totalCount', 'nextCursor']),
    'items': <Map<String, Object?>>[
      for (final item in rawItems.whereType<Map<Object?, Object?>>())
        <String, Object?>{
          ..._pick(item, const <String>['runId', 'documentId']),
          if (item['outcome'] != null)
            'state': item['outcome']
          else if (item['lifecycle'] != null)
            'state': item['lifecycle'],
          if (item['submittedAt'] != null) 'submitted': item['submittedAt'],
          if (more)
            ..._pick(item, const <String>[
              'documentKind',
              'stability',
              'startedAt',
              'finishedAt',
              'caseIds',
              'activeAttemptIds',
            ]),
          if (more && item['failure'] is Map<Object?, Object?>)
            'failure': _compactFailure(
              item['failure']! as Map<Object?, Object?>,
              more: true,
            ),
        },
    ],
  };
}

Map<String, Object?> _compactRunEvents(
  Map<Object?, Object?> value, {
  required bool more,
}) {
  final rawItems = value['items']! as List<Object?>;
  final events = <Map<String, Object?>>[];
  final controls = <Map<String, Object?>>[];
  for (final item in rawItems) {
    if (item is! Map<Object?, Object?>) continue;
    if (item['type'] == 'event' && item['event'] is Map<Object?, Object?>) {
      events.add(
        _compactRunEvent(item['event']! as Map<Object?, Object?>, more: more),
      );
      continue;
    }
    controls.add(
      _pick(item, const <String>['type', 'afterSequence', 'boundary']),
    );
  }
  final failures = events
      .where((event) => event['failure'] != null)
      .toList(growable: false);
  final finalEvents = events
      .where(
        (event) =>
            event['kind'] == 'run.completed' ||
            event['kind'] == 'run.cancelled' ||
            event['kind'] == 'run.interrupted',
      )
      .toList(growable: false);
  final control = controls.isEmpty ? null : controls.last;
  return <String, Object?>{
    'eventCount': events.length,
    if (control != null) 'stream': control['type'],
    if (control?['afterSequence'] != null)
      'afterSequence': control!['afterSequence'],
    if (control?['boundary'] != null) 'boundary': control!['boundary'],
    if (failures.isNotEmpty) 'failures': failures,
    if (finalEvents.isNotEmpty) 'final': finalEvents.last,
    if (finalEvents.isEmpty && events.isNotEmpty) 'latest': events.last,
    if (more) 'items': <Object?>[...events, ...controls],
  };
}

Map<String, Object?> _compactRunStreamItem(
  Map<Object?, Object?> item, {
  required bool more,
}) {
  if (item['type'] == 'event' && item['event'] is Map<Object?, Object?>) {
    return <String, Object?>{
      'type': 'event',
      'event': _compactRunEvent(
        item['event']! as Map<Object?, Object?>,
        more: more,
      ),
    };
  }
  return _pick(item, const <String>['type', 'afterSequence', 'boundary']);
}

Map<String, Object?> _compactRunEvent(
  Map<Object?, Object?> event, {
  required bool more,
}) {
  final artifacts = event['artifacts'];
  return <String, Object?>{
    ..._pick(event, <String>[
      'sequence',
      'kind',
      'entityKind',
      'caseId',
      'attemptId',
      'stepExecutionId',
      'status',
      'lifecycle',
      'outcome',
      'stability',
      'requestedPlane',
      'actualPlane',
      if (more) ...<String>['timestamp', 'targetId', 'durationMs'],
    ]),
    if (event['failure'] is Map<Object?, Object?>)
      'failure': _compactFailure(
        event['failure']! as Map<Object?, Object?>,
        more: more,
      ),
    if (artifacts is List<Object?> && artifacts.isNotEmpty)
      'artifactCount': artifacts.length,
  };
}

Map<String, Object?> _compactSession(
  Map<Object?, Object?> value, {
  required bool more,
}) {
  final live = value['live'];
  final liveMap = live is Map<Object?, Object?> ? live : null;
  final status = liveMap?['status'];
  final statusMap = status is Map<Object?, Object?> ? status : null;
  final runtime = liveMap?['runtime'];
  final runtimeMap = runtime is Map<Object?, Object?> ? runtime : null;
  final result = <String, Object?>{
    ..._pick(value, const <String>[
      'handleId',
      'projectPath',
      'entrypoint',
      'platform',
      'deviceId',
      'flavor',
      'lifecycle',
      'ready',
    ]),
    if (more) ...<String, Object?>{
      ..._pick(value, const <String>[
        'sessionId',
        'workspaceId',
        'targetId',
        'appId',
        'checkoutPath',
        'updatedAt',
      ]),
      'runtime': ?runtimeMap,
      if (value['errors'] != null) 'errors': value['errors'],
    },
  };
  if (statusMap != null) {
    final state = statusMap['state'];
    if (state != null && state != result['lifecycle']) result['state'] = state;
    if (statusMap['appReachable'] != null && (more || value['ready'] != true)) {
      result['appReachable'] = statusMap['appReachable'];
    }
    if (statusMap['remoteSessionReachable'] != null &&
        (more || value['ready'] != true)) {
      result['remoteSessionReachable'] = statusMap['remoteSessionReachable'];
    }
    if (more && statusMap['reloadGeneration'] != null) {
      result['reloadGeneration'] = statusMap['reloadGeneration'];
    }
    if (statusMap['lastReloadSucceeded'] != null &&
        (more || statusMap['lastReloadSucceeded'] == false)) {
      result['lastReloadSucceeded'] = statusMap['lastReloadSucceeded'];
    }
    if (statusMap['lastError'] != null) {
      result['error'] = statusMap['lastError'];
    }
  }
  return result;
}

Map<String, Object?> _compactErrorEnvelope(
  Map<Object?, Object?> value, {
  required bool more,
}) {
  final error = value['error'];
  if (error is! Map<Object?, Object?>) return Map<String, Object?>.from(value);
  return <String, Object?>{
    'error': _compactFailure(error, more: more, includeDetails: true),
  };
}

Map<String, Object?> _compactFailure(
  Map<Object?, Object?> failure, {
  required bool more,
  bool includeDetails = false,
}) {
  final primary = failure['primary'];
  final source = primary is Map<Object?, Object?> ? primary : failure;
  final details = source['redactedDetails'] is Map<Object?, Object?>
      ? source['redactedDetails']
      : source['details'];
  return <String, Object?>{
    ..._pick(source, const <String>['code', 'message']),
    if (source['retryable'] == true) 'retryable': true,
    if (more) ..._pick(source, const <String>['category', 'responsibleLayer']),
    if (includeDetails && details != null) 'details': details,
  };
}

Map<String, Object?> _compactRoot(Map<Object?, Object?> value) =>
    _pick(value, const <String>['rootId', 'state', 'label', 'canonicalPath']);

Map<String, Object?> _compactWorkspace(Map<Object?, Object?> value) => _pick(
  value,
  const <String>['workspaceId', 'projectId', 'state', 'canonicalPath'],
);

Map<String, Object?> _compactValidationResult(
  Map<Object?, Object?> value, {
  required bool more,
}) {
  final document = value['document'];
  final sourceMap = value['sourceMap'];
  return <String, Object?>{
    if (value['valid'] == false) 'valid': false,
    if (document is Map<Object?, Object?>)
      'document': _compactValidatedDocument(document, more: more),
    if (value['diagnostics'] != null) 'diagnostics': value['diagnostics'],
    if (sourceMap is List<Object?>) 'sourceMapEntries': sourceMap.length,
  };
}

Map<String, Object?> _compactValidatedDocument(
  Map<Object?, Object?> value, {
  required bool more,
}) {
  int lengthOf(String key) => switch (value[key]) {
    List<Object?> items => items.length,
    Map<Object?, Object?> items => items.length,
    _ => 0,
  };

  final kind = value['kind'];
  return <String, Object?>{
    for (final key in <String>[
      'schemaVersion',
      'kind',
      'id',
      'name',
      if (more) ...<String>[
        'description',
        'tags',
        'target',
        'defaults',
        'execution',
        'report',
        'matrix',
      ],
    ])
      if (value[key] != null) key: value[key],
    'counts': kind == 'suite'
        ? <String, Object?>{
            'cases': lengthOf('cases'),
            'fixtures': lengthOf('fixtures'),
            'matrixAxes': switch (value['matrix']) {
              Map<Object?, Object?> matrix => switch (matrix['axes']) {
                Map<Object?, Object?> axes => axes.length,
                _ => 0,
              },
              _ => 0,
            },
          }
        : <String, Object?>{
            'setupSteps': lengthOf('setup'),
            'mainSteps': lengthOf('steps'),
            'finallySteps': lengthOf('finally'),
            'fragments': lengthOf('fragments'),
            'variables': lengthOf('variables'),
          },
  };
}

Object? _compactReportCase(Object? value) {
  if (value is! Map<Object?, Object?>) return value;
  final outcome = value['outcome'];
  final stability = value['stability'];
  final attempts = value['attempts'];
  return <String, Object?>{
    for (final key in const <String>[
      'entryId',
      'caseId',
      'outcome',
      'stability',
      'targetId',
      'matrix',
    ])
      if (value[key] != null) key: value[key],
    if ((outcome != 'passed' || stability == 'flaky') &&
        attempts is List<Object?> &&
        attempts.isNotEmpty)
      'attempt': attempts.last,
  };
}

int _caseRank(Object? value) {
  if (value is! Map<Object?, Object?>) return 4;
  return switch (value['outcome']) {
    'failed' || 'blocked' || 'internalError' => 0,
    'cancelled' || 'interrupted' => 1,
    _ when value['stability'] == 'flaky' => 2,
    'passed' => 3,
    _ => 4,
  };
}
