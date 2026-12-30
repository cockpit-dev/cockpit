part of '../cockpit_cli_output.dart';

Map<String, Object?> _compactExplain(
  Map<Object?, Object?> value, {
  required bool more,
}) {
  final operation = value['operation'];
  final recommendedCommand = value['recommendedCommand'];
  final safetyEffects = operation is Map<Object?, Object?>
      ? operation['safetyEffects']
      : null;
  return <String, Object?>{
    if (operation is Map<Object?, Object?>)
      ..._pick(operation, const <String>[
        'kind',
        'scope',
        'mutationClass',
        'idempotency',
        'executionMode',
        'defaultTimeoutMs',
        'maximumTimeoutMs',
      ]),
    if (safetyEffects is List<Object?> && safetyEffects.isNotEmpty)
      'safetyEffects': safetyEffects,
    if (more)
      ..._pick(value, const <String>[
        'resolvedScope',
        'workspaceId',
        'session',
      ]),
    if (value['inputContract'] is Map<Object?, Object?>)
      'inputContract': _compactExplainContract(
        value['inputContract']! as Map<Object?, Object?>,
        more: more,
      ),
    if (more && value['outputContract'] is Map<Object?, Object?>)
      'outputContract': _compactExplainContract(
        value['outputContract']! as Map<Object?, Object?>,
        more: more,
        includeFields: more,
      ),
    'recommendedCommand': ?recommendedCommand,
    if (more || recommendedCommand == null)
      ..._pick(value, const <String>['op']),
    ..._pick(value, const <String>['opUnavailable']),
  };
}

Map<String, Object?> _compactExplainContract(
  Map<Object?, Object?> value, {
  required bool more,
  bool includeFields = true,
}) {
  final schema = value['schema'];
  final schemaMap = schema is Map<Object?, Object?> ? schema : null;
  final properties = schemaMap?['properties'];
  final propertyMap = properties is Map<Object?, Object?> ? properties : null;
  final injectedFields = <String>{
    if (propertyMap != null)
      for (final entry in propertyMap.entries)
        if (entry.key is String &&
            entry.value is Map<Object?, Object?> &&
            (entry.value! as Map<Object?, Object?>).containsKey(
              'x-cockpit-injected-by',
            ))
          entry.key! as String,
  };
  final required = schemaMap?['required'];
  final visibleRequired = required is List<Object?>
      ? required.where((field) => !injectedFields.contains(field)).toList()
      : const <Object?>[];
  return <String, Object?>{
    if (more) ..._pick(value, const <String>['schemaRef', 'precision']),
    if (more && schemaMap != null) ..._pick(schemaMap, const <String>['type']),
    if (visibleRequired.isNotEmpty) 'required': visibleRequired,
    if (more && schemaMap != null)
      ..._pick(schemaMap, const <String>['additionalProperties']),
    if (includeFields && propertyMap != null)
      'fields': <String, Object?>{
        for (final entry in propertyMap.entries)
          if (entry.key is String &&
              entry.value is Map<Object?, Object?> &&
              (more || !injectedFields.contains(entry.key)))
            entry.key! as String: _compactExplainField(
              entry.value! as Map<Object?, Object?>,
              more: more,
            ),
      },
  };
}

Map<String, Object?> _compactExplainField(
  Map<Object?, Object?> value, {
  required bool more,
}) {
  final enumValues = value['enum'];
  return <String, Object?>{
    ..._pick(value, const <String>[
      'type',
      'format',
      'default',
      'const',
      'pattern',
      'minimum',
      'maximum',
      'x-cockpit-injected-by',
    ]),
    if (enumValues is List<Object?>)
      'values': enumValues.map((item) => '$item').join('|'),
    if (more) ..._pick(value, const <String>['description']),
  };
}

Object? _conciseCliValue(Object? value, {bool schema = false}) {
  if (schema) return value;
  if (value is List<Object?>) {
    return value.map(_conciseCliValue).toList(growable: false);
  }
  if (value is! Map<Object?, Object?>) return value;
  final result = <String, Object?>{};
  final hasError = value['error'] != null || value['errors'] != null;
  for (final entry in value.entries) {
    if (entry.key is! String || entry.value == null) continue;
    final original = entry.key! as String;
    final normalized = original.toLowerCase();
    if (const <String>{
          'sha256',
          'checksum',
          'digest',
          'contentDigest',
          'checkoutIdentity',
          'filesystemIdentity',
          'clean',
          'hasErrors',
          'sizeBytes',
        }.contains(original) ||
        normalized.endsWith('sha256') ||
        normalized.endsWith('checksum') ||
        normalized.endsWith('digest')) {
      continue;
    }
    if (entry.value == false &&
        const <String>{
          'truncated',
          'diagnosticsTruncated',
          'requestBodyTruncated',
          'responseBodyTruncated',
          'usedFallback',
          'usedCaptureFallback',
          'framesTruncated',
          'endpointSummariesTruncated',
          'dimensionMismatch',
          'compressed',
        }.contains(original)) {
      continue;
    }
    if ((original == 'ok' && (entry.value == true || hasError)) ||
        (original == 'success' && entry.value == true)) {
      continue;
    }
    final key = original.startsWith(r'$')
        ? _conciseCliPath(original)
        : _conciseCliFieldNames[original] ?? original;
    final numericHandle =
        const <String>{
              'session',
              'sessionHandle',
              'handleId',
            }.contains(original) &&
            entry.value is String
        ? int.tryParse(entry.value! as String)
        : null;
    final concise = _conciseCliValue(
      numericHandle ?? entry.value,
      schema: original == 'schema' || original == 'fields',
    );
    if (!result.containsKey(key) || result[key] == concise) {
      result[key] = concise;
    } else {
      result[original] = concise;
    }
  }
  if (result['device'] == result['platform']) result.remove('device');
  if (result['state'] == result['lifecycle']) result.remove('state');
  return result;
}

String _conciseCliPath(String path) {
  var result = path;
  for (final entry in _conciseCliFieldNames.entries) {
    result = result.replaceAll('.${entry.key}', '.${entry.value}');
  }
  return result;
}

const Map<String, String> _conciseCliFieldNames = <String, String>{
  'schemaVersion': 'schema',
  'authorizationMode': 'auth',
  'allowedDangerousOperations': 'ops',
  'allowedOperationSafetyEffects': 'opEffects',
  'allowedTargetEnvironments': 'targetEnvs',
  'allowedSafetyEffects': 'effects',
  'apiVersion': 'api',
  'engineVersion': 'engine',
  'operationId': 'op',
  'idempotencyKey': 'idem',
  'idempotency': 'idem',
  'projectId': 'project',
  'workspaceId': 'workspace',
  'rootId': 'root',
  'runId': 'run',
  'suiteId': 'suite',
  'entryId': 'entry',
  'authoredId': 'id',
  'caseId': 'case',
  'artifactId': 'artifact',
  'documentId': 'doc',
  'stepExecutionId': 'step',
  'attemptId': 'attempt',
  'targetId': 'target',
  'appId': 'app',
  'sessionId': 'runtime',
  'leaseId': 'lease',
  'probeId': 'probe',
  'fromProbeId': 'from',
  'toProbeId': 'to',
  'eventId': 'event',
  'resourceId': 'resource',
  'ownerId': 'owner',
  'registrationId': 'reg',
  'startedAt': 'started',
  'createdAt': 'created',
  'updatedAt': 'updated',
  'registeredAt': 'registered',
  'modifiedAt': 'modified',
  'observedAt': 'observed',
  'generatedAt': 'generated',
  'completedAt': 'ended',
  'finishedAt': 'ended',
  'recordedAt': 'recorded',
  'capturedAt': 'captured',
  'processId': 'pid',
  'routeName': 'route',
  'currentRouteName': 'route',
  'truncated': 'partial',
  'diagnostics': 'diag',
  'diagnosticLevel': 'profile',
  'snapshotRef': 'snapshot',
  'targetKind': 'targetType',
  'documentKind': 'docType',
  'resourceKind': 'resourceType',
  'entityKind': 'entityType',
  'errorCount': 'errors',
  'runtimeErrorCount': 'errors',
  'networkFailureCount': 'netFailures',
  'visibleTargetCount': 'visible',
  'textPreviews': 'text',
  'reloadGeneration': 'gen',
  'lastReloadMode': 'mode',
  'lastReloadSucceeded': 'reloadOk',
  'lastStatusAt': 'checked',
  'includeNetworkIdle': 'network',
  'durationMs': 'ms',
  'elapsedMs': 'ms',
  'commandType': 'type',
  'commandId': 'id',
  'matchedKind': 'kind',
  'matchedValue': 'value',
  'detail': 'view',
  'maximumBytes': 'maxBytes',
  'responsibleLayer': 'layer',
  'retryable': 'retry',
  'details': 'info',
  'failure': 'error',
  'selectedPlane': 'plane',
  'actualPlane': 'plane',
  'requestedPlane': 'wanted',
  'fallbackTrail': 'fallbacks',
  'recommendedNextStep': 'next',
  'whatMatters': 'note',
  'defaultTimeoutMs': 'timeoutMs',
  'maximumTimeoutMs': 'maxTimeoutMs',
  'requestSchemaRef': 'inputRef',
  'responseSchemaRef': 'outputRef',
  'requiredFeatures': 'requires',
  'capabilities': 'caps',
  'capabilityProfile': 'caps',
  'actionCapabilities': 'actions',
  'systemControl': 'system',
  'foregroundSurface': 'surface',
  'surfaceKind': 'surfaceType',
  'preferredPlane': 'plane',
  'surfaceKinds': 'surfaces',
  'supportedCommands': 'commands',
  'evidenceCapabilities': 'evidence',
  'availableActions': 'available',
  'blockedActions': 'blocked',
  'actionGroups': 'groups',
  'fallbackOrder': 'order',
  'qualityFlags': 'quality',
  'safetyEffects': 'effects',
  'resolvedScope': 'scope',
  'mutationClass': 'mutation',
  'executionMode': 'mode',
  'inputContract': 'input',
  'outputContract': 'output',
  'schemaRef': 'ref',
  'recommendedCommand': 'use',
  'opUnavailable': 'unavailable',
  'sessionHandle': 'session',
  'handleId': 'session',
  'projectPath': 'path',
  'relativePath': 'path',
  'packageName': 'package',
  'workspaceRoot': 'path',
  'checkoutPath': 'checkout',
  'entrypoint': 'entry',
  'deviceId': 'device',
  'developmentSessionId': 'runtime',
  'runtimeErrors': 'errors',
  'requestedCaptureProfile': 'wantCapture',
  'captureProfile': 'capture',
  'resolvedCaptureKind': 'source',
  'usedCaptureFallback': 'fallback',
  'usedFallback': 'fallback',
  'degradationReason': 'degraded',
  'locatorResolution': 'loc',
  'launchTimeoutMilliseconds': 'launchMs',
  'checkoutId': 'checkout',
  'omittedLineCount': 'omitted',
  'operationCount': 'count',
  'availableActionCount': 'available',
  'blockedActionCount': 'blocked',
  'actionableCount': 'actionable',
  'surfaceCount': 'surfaces',
  'commandCount': 'commands',
  'actionCount': 'actions',
  'evidenceCount': 'evidence',
  'activeAttemptCount': 'active',
  'activeAttemptIds': 'active',
  'afterSequence': 'after',
  'eventCount': 'events',
  'artifactCount': 'artifacts',
  'sourceMapEntries': 'sources',
  'referenceCounts': 'refs',
  'finallySteps': 'finally',
  'totalCount': 'total',
  'failureCount': 'failures',
  'attemptCount': 'attempts',
  'totalDiagnostics': 'issues',
  'severityCounts': 'counts',
  'documentationUrl': 'docs',
  'totalEntryCount': 'total',
  'capturedEntryCount': 'captured',
  'inFlightCount': 'active',
  'requestCount': 'requests',
  'averageDurationMs': 'avgMs',
  'lastStatusCode': 'status',
  'requestId': 'id',
  'statusCode': 'status',
  'uriPattern': 'uri',
  'requestBodyBytes': 'reqBytes',
  'responseBodyBytes': 'resBytes',
  'requestBodyTruncated': 'reqPartial',
  'responseBodyTruncated': 'resPartial',
  'sentFrameCount': 'sent',
  'receivedFrameCount': 'received',
  'sentFrames': 'sent',
  'receivedFrames': 'received',
  'sentBytes': 'sentBytes',
  'receivedBytes': 'recvBytes',
  'framesTruncated': 'partial',
  'recentFrames': 'frames',
  'finalFragment': 'final',
  'lastDirection': 'direction',
  'lastTextPreview': 'text',
  'payloadBytes': 'bytes',
  'dimensionMismatch': 'sizeMismatch',
  'changedPixelCount': 'changed',
  'totalPixelCount': 'pixels',
  'pixelTolerance': 'tolerance',
  'maximumChangedPixels': 'maxChanged',
  'mediaType': 'media',
  'sizeBytes': 'bytes',
  'logicalWidth': 'logicalW',
  'logicalHeight': 'logicalH',
  'alternatives': 'options',
  'diagnosticsTruncated': 'diagPartial',
  'stderrPreview': 'stderr',
  'stdoutPreview': 'stdout',
  'missingReason': 'reason',
  'recentFailures': 'failures',
  'endpointSummaries': 'endpoints',
  'endpointSummariesTruncated': 'endpointsMore',
  'runtimeSteps': 'steps',
  'recordingResult': 'recording',
  'finalSnapshot': 'snapshot',
  'appReachable': 'appLive',
  'remoteSessionReachable': 'bridgeLive',
  'workspaceWorker': 'worker',
  'operationKind': 'opKind',
  'canonicalPath': 'path',
  'requestedRelativePath': 'filter',
  'uiSummary': 'ui',
  'lineCount': 'lines',
  'exitCode': 'exit',
};

int _priority(String key) {
  const ordered = <String>[
    'schemaVersion',
    'operationId',
    'sessionHandle',
    'idempotencyKey',
    'projectId',
    'workspaceId',
    'rootId',
    'runId',
    'suiteId',
    'entryId',
    'caseId',
    'targetId',
    'artifactId',
    'kind',
    'lifecycle',
    'outcome',
    'status',
    'state',
    'stability',
    'healthy',
    'running',
    'valid',
    'success',
    'counts',
    'failure',
    'error',
    'code',
    'message',
    'output',
    'items',
    'cases',
    'artifacts',
    'sha256',
    'sizeBytes',
  ];
  final index = ordered.indexOf(key);
  return index < 0 ? ordered.length : index;
}
