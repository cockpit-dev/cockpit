part of '../cockpit_cli_output.dart';

Map<String, Object?> _compactDevEnvelope(
  Map<Object?, Object?> value, {
  required bool more,
}) {
  final action = value['action'];
  final state = value['state'];
  final compactState = state is Map<Object?, Object?>
      ? _compactDevState('$action', state, more: more)
      : state;
  final changed = value['changed'];
  final evidence = value['evidence'];
  final stateOwnsEvidence =
      action == 'network' &&
      compactState is Map<Object?, Object?> &&
      compactState['body'] is Map<Object?, Object?>;
  final result = <String, Object?>{};
  if (compactState is Map<Object?, Object?>) {
    for (final entry in compactState.entries) {
      if (entry.key is String && entry.value != null) {
        result[entry.key! as String] = entry.value;
      }
    }
  } else if (compactState != null) {
    result['value'] = compactState;
  }

  if (!stateOwnsEvidence && evidence is Map<Object?, Object?>) {
    final compactEvidence = _compactDevEvidence(evidence, more: more);
    for (final entry in compactEvidence.entries) {
      if (entry.value == null || result.values.contains(entry.value)) continue;
      result.putIfAbsent(entry.key, () => entry.value);
    }
  }
  if (changed != null && changed != 'none') result['changed'] = changed;
  if (action == 'scroll' && value['ok'] == true) result['visible'] = true;

  final errors = value['errors'];
  if (value['ok'] == false) {
    result['error'] = _compactDevError(
      action: '$action',
      state: compactState,
      errors: errors is List<Object?> ? errors : const <Object?>[],
    );
  }
  if (value['session'] case final session?) {
    result['session'] = session is String
        ? int.tryParse(session) ?? session
        : session;
  }
  if (value['next'] != null) result['next'] = value['next'];
  return result;
}

Map<String, Object?> _compactDevError({
  required String action,
  required Object? state,
  required List<Object?> errors,
}) {
  final compact = _compactDevErrors(errors);
  final primary = compact.firstOrNull;
  if (primary is Map<Object?, Object?>) {
    return <String, Object?>{
      for (final entry in primary.entries)
        if (entry.key is String) entry.key! as String: entry.value,
      if (errors.length > 1) 'more': errors.length - 1,
    };
  }
  if (primary != null) {
    return <String, Object?>{
      'message': '$primary',
      if (errors.length > 1) 'more': errors.length - 1,
    };
  }
  if (state is Map<Object?, Object?>) {
    final stateError = state['error'];
    if (stateError is Map<Object?, Object?>) {
      return <String, Object?>{
        for (final entry in stateError.entries)
          if (entry.key is String) entry.key! as String: entry.value,
      };
    }
    if (stateError != null) return <String, Object?>{'message': '$stateError'};
    if (state['reason'] case final String reason
        when reason.trim().isNotEmpty) {
      return <String, Object?>{'code': reason};
    }
  }
  return <String, Object?>{
    'code': 'operationFailed',
    'message': '$action failed.',
  };
}

Object? _compactDevState(
  String action,
  Map<Object?, Object?> state, {
  required bool more,
}) {
  return switch (action) {
    'status' || 'diagnose' => _compactDevStatus(state, more: more),
    'inspect' => _compactDevInspect(state, more: more),
    'tree' => _compactDevTree(state, more: more),
    'tap' ||
    'type' ||
    'press' ||
    'scroll' ||
    'hold' ||
    'double' ||
    'drag' ||
    'fling' ||
    'swipe' ||
    'pinch' ||
    'rotate' ||
    'pan' ||
    'multi' => _compactDevCommand(state, more: more),
    'watch' => _compactDevWatch(state, more: more),
    'wait' => <String, Object?>{
      ..._pick(state, const <String>['idle']),
      if (state['includeNetworkIdle'] == true) 'network': true,
      if (more) ..._pick(state, const <String>['durationMs']),
    },
    'open' => _compactDevOpen(state, more: more),
    'recover' => <String, Object?>{
      ..._pick(state, const <String>['dialog']),
      if (more && state['system'] is Map<Object?, Object?>)
        ..._pick(state['system']! as Map<Object?, Object?>, const <String>[
          'availability',
          'strategy',
          'requires',
          'limitations',
          'recommendedNextStep',
        ]),
    },
    'viewport' => <String, Object?>{
      ..._pick(state, const <String>['available', 'reason', 'alternatives']),
      if (more)
        ..._pick(state, const <String>[
          'width',
          'height',
          'logicalWidth',
          'logicalHeight',
        ]),
    },
    'reload' || 'restart' || 'stop' => _compactDevLifecycle(state),
    'screenshot' => _compactDevScreenshot(state, more: more),
    'network' => _compactDevNetwork(state, more: more),
    'world' => _compactDevWorld(state, more: more),
    'describe-app' => <String, Object?>{
      'appState': ?state['appState'],
      if (more)
        ..._pick(state, const <String>[
          'snapshotRef',
          'effectiveSnapshotOptions',
        ]),
    },
    'app-action' => <String, Object?>{'actionResult': ?state['actionResult']},
    'inspect-style' => _compactDevInspectStyle(state, more: more),
    'routes' => _compactDevRoutes(state, more: more),
    'goto' => _compactDevGoto(state, more: more),
    'actions' => _compactDevActions(state, more: more),
    _ =>
      more
          ? Map<String, Object?>.from(state)
          : _pick(state, const [
              'lifecycle',
              'ready',
              'selected',
              'reused',
              'platform',
              'vmServiceUri',
            ]),
  };
}

Map<String, Object?> _compactDevOpen(
  Map<Object?, Object?> state, {
  required bool more,
}) {
  final system = state['system'];
  return <String, Object?>{
    ..._pick(state, const <String>['scheme']),
    if (more && system is Map<Object?, Object?>)
      ..._pick(system, const <String>[
        'availability',
        'strategy',
        'requires',
        'limitations',
        'recommendedNextStep',
      ]),
  };
}

Map<String, Object?> _compactDevTree(
  Map<Object?, Object?> state, {
  required bool more,
}) {
  final nodes = state['nodes'];
  final orderedNodes = nodes is List<Object?>
      ? _orderedDevTreeNodes(nodes, more: more)
      : const <Map<Object?, Object?>>[];
  return <String, Object?>{
    ..._pick(state, const <String>[
      'profile',
      'route',
      'count',
      'targets',
      'more',
      'partial',
      'total',
      'visible',
      'emitted',
      'truncated',
      'path',
    ]),
    if (orderedNodes.isNotEmpty)
      'nodes': orderedNodes
          .take(more ? 40 : 12)
          .map((node) => _compactDevTreeNode(node, more: more))
          .toList(growable: false),
  };
}

Map<String, Object?> _compactDevTreeNode(
  Map<Object?, Object?> node, {
  required bool more,
}) {
  if (more) {
    return _pick(node, const <String>[
      'node',
      'loc',
      'parent',
      'depth',
      'type',
      'element',
      'state',
      'render',
      'cockpitId',
      'semanticId',
      'key',
      'text',
      'tip',
      'route',
      'visible',
      'offstage',
      'bounds',
      'scroll',
      'actions',
    ]);
  }
  final actions = node['actions'];
  final hasStableIdentity =
      node['cockpitId'] is String || node['key'] is String;
  return <String, Object?>{
    if (!hasStableIdentity && node['loc'] is String) 'loc': node['loc'],
    ..._pick(node, const <String>['type', 'cockpitId', 'key', 'text', 'tip']),
    if (actions is List<Object?> && actions.isNotEmpty)
      'can': actions.whereType<String>().join('|'),
  };
}

List<Map<Object?, Object?>> _orderedDevTreeNodes(
  List<Object?> nodes, {
  required bool more,
}) {
  final indexed = nodes
      .whereType<Map<Object?, Object?>>()
      .toList(growable: false)
      .indexed
      .toList(growable: false);
  if (more) {
    return indexed.map((entry) => entry.$2).toList(growable: false);
  }
  indexed.sort((left, right) {
    final rank = _devTreeNodeRank(
      right.$2,
    ).compareTo(_devTreeNodeRank(left.$2));
    return rank != 0 ? rank : left.$1.compareTo(right.$1);
  });
  return indexed.map((entry) => entry.$2).toList(growable: false);
}

int _devTreeNodeRank(Map<Object?, Object?> node) {
  var rank = 0;
  final actions = node['actions'];
  if (actions is List<Object?> && actions.isNotEmpty) rank += 1000;
  if (node['loc'] is String) rank += 400;
  if (node['cockpitId'] is String) rank += 240;
  if (node['key'] is String) rank += 200;
  if (node['text'] is String) rank += 160;
  if (node['tip'] is String) rank += 120;
  if (node['visible'] == true) rank += 80;
  if (node['offstage'] == true) rank -= 200;
  return rank;
}

Map<String, Object?> _compactDevStatus(
  Map<Object?, Object?> state, {
  required bool more,
}) {
  final ui = state['ui'];
  final target = state['target'];
  final network = state['network'];
  final errors = state['runtimeErrors'] ?? state['errors'];
  final sessionStatus = state['status'];
  final sessionStatusMap = sessionStatus is Map<Object?, Object?>
      ? sessionStatus
      : null;
  final errorCount = errors == null ? 0 : _devErrorCount(errors);
  final networkFailureCount = network == null
      ? 0
      : _devNetworkFailureCount(network);
  final networkWorld = network is Map<Object?, Object?>
      ? network['world']
      : null;
  final declaredWorld = network is Map<Object?, Object?>
      ? network['declaredWorld']
      : null;
  final result = <String, Object?>{
    ..._pick(state, const <String>[
      'lifecycle',
      'projectPath',
      'entrypoint',
      'platform',
      'deviceId',
      'flavor',
    ]),
    if (more) ..._pick(state, const <String>['checkoutPath']),
    if (ui is Map<Object?, Object?>) ..._pick(ui, const <String>['routeName']),
    if (target is Map<Object?, Object?>)
      ..._pick(target, const <String>['platform', 'targetKind']),
    if (sessionStatusMap != null) ...<String, Object?>{
      if (sessionStatusMap['state'] != null) 'state': sessionStatusMap['state'],
      if (sessionStatusMap['appReachable'] is bool)
        'appReachable': sessionStatusMap['appReachable'],
      if (sessionStatusMap['remoteSessionReachable'] is bool)
        'remoteSessionReachable': sessionStatusMap['remoteSessionReachable'],
    },
    if (more || errorCount > 0) 'errorCount': errorCount,
    if (more || networkFailureCount > 0)
      'networkFailureCount': networkFailureCount,
    // An active world explains whatever else this status reports, and so
    // does the declared world when the next launch would start from another.
    if (networkWorld case final Map<Object?, Object?> world)
      'world': ?world['world'],
    if (declaredWorld case final String declared) 'declaredWorld': declared,
  };
  if (more) {
    if (ui is Map<Object?, Object?>) {
      result['ui'] = _compactDevUiSummary(ui);
    }
    if (target is Map<Object?, Object?>) {
      final compactTarget = _compactDevTargetHealth(target);
      if (compactTarget.isNotEmpty) result['target'] = compactTarget;
    }
    if (errors is Map<Object?, Object?>) {
      final compactErrors = _compactErrorsOutput(errors, more: true);
      if (compactErrors['errors'] is List<Object?>) {
        result['issues'] = compactErrors['errors'];
      }
    } else if (errors is List<Object?> && errors.isNotEmpty) {
      result['issues'] = errors;
    }
    if (network is Map<Object?, Object?>) {
      final compactNetwork = _compactDevNetworkHealth(network);
      if (compactNetwork != null) result['network'] = compactNetwork;
    }
    final logs = state['logs'];
    if (logs is Map<Object?, Object?>) {
      final compactLogs = _compactDevLogsHealth(logs);
      if (compactLogs != null) result['logs'] = compactLogs;
    }
  }
  return result;
}

Map<String, Object?> _compactDevUiSummary(Map<Object?, Object?> ui) {
  final rawSummary = ui['uiSummary'];
  final summary = rawSummary is Map<Object?, Object?> ? rawSummary : ui;
  final focus = summary['focus'];
  final compactFocus = focus is Map<Object?, Object?>
      ? _compactDevFocus(focus)
      : const <String, Object?>{};
  final accessibilityCount = summary['accessibilityTargetCount'];
  final traversalCount = summary['accessibilityTraversalCount'];
  final rebuilds = summary['totalRebuildCount'];
  final textPreviews = summary['textPreviews'];
  return <String, Object?>{
    ..._pick(summary, const <String>['visibleTargetCount']),
    if (summary['targetsWithCockpitIdCount'] != null)
      'cockpitIds': summary['targetsWithCockpitIdCount'],
    if (summary['targetsWithTextCount'] != null)
      'textTargets': summary['targetsWithTextCount'],
    'a11y': ?accessibilityCount,
    if (traversalCount != null && traversalCount != accessibilityCount)
      'a11yOrder': traversalCount,
    if (rebuilds is num && rebuilds > 0) 'rebuilds': rebuilds,
    if (textPreviews is List<Object?> && textPreviews.isNotEmpty)
      'text': textPreviews.take(4).toList(growable: false),
    if (compactFocus.isNotEmpty) 'focus': compactFocus,
  };
}

Map<String, Object?> _compactDevTargetHealth(Map<Object?, Object?> target) {
  final capability = target['capabilityProfile'];
  final system = target['systemControl'];
  final route = target['currentRouteName'];
  final note = target['whatMatters'];
  final next = target['recommendedNextStep'];
  return <String, Object?>{
    ..._pick(target, const <String>['foregroundSurface', 'selectedPlane']),
    if (capability is Map<Object?, Object?>)
      'capabilities': _compactCapabilities(capability, more: false),
    if (system is Map<Object?, Object?>)
      'systemControl': <String, Object?>{
        ..._pick(system, const <String>['adapter', 'preferredPlane']),
        if (_listLength(system['availableActions']) > 0)
          'availableActionCount': _listLength(system['availableActions']),
        if (_listLength(system['blockedActions']) > 0)
          'blockedActionCount': _listLength(system['blockedActions']),
      },
    if (_nonEmpty(note) && !_isRoutineTargetNote(note, route))
      'whatMatters': note,
    if (_nonEmpty(next) && next != 'runNextCommand')
      'recommendedNextStep': next,
  };
}

bool _isRoutineTargetNote(Object? note, Object? route) =>
    note is String &&
    route is String &&
    note.trim() == 'Current route is $route.';

Map<String, Object?>? _compactDevNetworkHealth(Map<Object?, Object?> network) {
  final summary = network['summary'];
  final failureCount = summary is Map<Object?, Object?>
      ? summary['failureCount'] as num? ?? 0
      : 0;
  final inFlightCount = summary is Map<Object?, Object?>
      ? summary['inFlightCount'] as num? ?? 0
      : 0;
  final unavailable = network['available'] == false;
  final missingReason = network['missingReason'];
  if (!unavailable &&
      !_nonEmpty(missingReason) &&
      failureCount <= 0 &&
      inFlightCount <= 0) {
    return null;
  }

  final failures = network['recentFailures'];
  final endpoints = network['endpointSummaries'];
  final failedEndpoints = endpoints is List<Object?>
      ? endpoints
            .whereType<Map<Object?, Object?>>()
            .where((entry) => (entry['failureCount'] as num? ?? 0) > 0)
            .take(4)
            .toList(growable: false)
      : const <Map<Object?, Object?>>[];
  return <String, Object?>{
    if (network['available'] != null) 'available': network['available'],
    if (_nonEmpty(missingReason)) 'missingReason': missingReason,
    if (failureCount > 0) 'failureCount': failureCount,
    if (inFlightCount > 0) 'inFlightCount': inFlightCount,
    if (failures is List<Object?> && failures.isNotEmpty)
      'recent': <Object?>[
        for (final entry in failures.take(4))
          if (entry is Map<Object?, Object?>)
            _compactNetworkEntry(entry, more: false),
      ],
    if (failedEndpoints.isNotEmpty)
      'endpoints': <Object?>[
        for (final endpoint in failedEndpoints)
          <String, Object?>{
            'method': endpoint['method'],
            'uri': endpoint['uriPattern'],
            'failureCount': endpoint['failureCount'],
            if (endpoint['lastStatusCode'] != null)
              'statusCode': endpoint['lastStatusCode'],
          },
      ],
  };
}

Map<String, Object?>? _compactDevLogsHealth(Map<Object?, Object?> logs) {
  final rawLines = logs['lines'];
  final lines = rawLines is List<Object?> ? rawLines : const <Object?>[];
  final unavailable = logs['available'] == false;
  final missingReason = logs['missingReason'];
  if (lines.isEmpty && !unavailable && !_nonEmpty(missingReason)) return null;

  const maximum = 32;
  final start = max(0, lines.length - maximum);
  return <String, Object?>{
    if (logs['available'] != null) 'available': logs['available'],
    if (_nonEmpty(missingReason)) 'missingReason': missingReason,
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

Map<String, Object?> _compactDevFocus(Map<Object?, Object?> focus) {
  if (focus['isTextInputFocus'] != true) return const <String, Object?>{};
  return <String, Object?>{
    'input': true,
    if (_nonEmpty(focus['primaryFocusWidgetType']))
      'widget': focus['primaryFocusWidgetType'],
    if (_nonEmpty(focus['primaryFocusLabel']))
      'label': focus['primaryFocusLabel'],
  };
}

Map<String, Object?> _compactDevInspect(
  Map<Object?, Object?> state, {
  required bool more,
}) {
  final summary = state['uiSummary'];
  if (summary is! Map<Object?, Object?>) {
    final count = state['count'];
    return more
        ? Map<String, Object?>.from(state)
        : <String, Object?>{
            ..._pick(state, const <String>[
              'route',
              'query',
              'count',
              'targets',
              'matches',
              'more',
              'covered',
              'offscreen',
              'partial',
              'selectorHint',
            ]),
            if (count == 0 && state['mounted'] is List<Object?>)
              'mounted': (state['mounted']! as List<Object?>)
                  .take(4)
                  .toList(growable: false),
          };
  }
  final runtimeErrorCount = summary['runtimeErrorCount'];
  final networkFailureCount = summary['networkFailureCount'];
  final diagnostics = state['diagnostics'];
  return <String, Object?>{
    ..._pick(state, const <String>['routeName', 'truncated', 'selectorHint']),
    ..._pick(summary, const <String>['visibleTargetCount']),
    if (runtimeErrorCount is int && (more || runtimeErrorCount > 0))
      'runtimeErrorCount': runtimeErrorCount,
    if (networkFailureCount is int && (more || networkFailureCount > 0))
      'networkFailureCount': networkFailureCount,
    if (summary['textPreviews'] is List<Object?>)
      'textPreviews': (summary['textPreviews']! as List<Object?>)
          .take(4)
          .toList(growable: false),
    if (more && diagnostics is Map<Object?, Object?> && diagnostics.length > 1)
      'diagnostics': diagnostics,
  };
}

Map<String, Object?> _compactDevCommand(
  Map<Object?, Object?> state, {
  required bool more,
}) {
  final operation = state['command'];
  final nested = operation is Map<Object?, Object?>
      ? operation['command']
      : null;
  final result = nested is Map<Object?, Object?> ? nested : operation;
  if (result is! Map<Object?, Object?>) {
    return more ? Map<String, Object?>.from(state) : const {};
  }
  final locator = result['locatorResolution'] ?? result['locator'];
  return <String, Object?>{
    if (result['error'] != null) 'error': result['error'],
    if (more) ...<String, Object?>{
      ..._pick(result, const <String>[
        'commandType',
        'commandId',
        'durationMs',
        'captureProfile',
        'captureKind',
        'usedFallback',
      ]),
      'locator': ?locator,
    },
  };
}

Map<String, Object?> _compactDevWatch(
  Map<Object?, Object?> state, {
  required bool more,
}) {
  final rawChanges = state['changes'];
  final changes = rawChanges is List<Object?>
      ? rawChanges.whereType<Map<Object?, Object?>>().toList(growable: false)
      : const <Map<Object?, Object?>>[];
  final visibleChanges = changes.take(more ? 32 : 8).toList(growable: false);
  return <String, Object?>{
    ..._pick(state, const <String>['samples', 'endedBy', 'changed']),
    if (more) ..._pick(state, const <String>['durationMs']),
    if (visibleChanges.isNotEmpty) 'changes': visibleChanges,
    if (changes.length > visibleChanges.length)
      'more': changes.length - visibleChanges.length,
  };
}

Map<String, Object?> _compactDevLifecycle(Map<Object?, Object?> state) {
  final lifecycle = state['lifecycle'];
  final source = lifecycle is Map<Object?, Object?> ? lifecycle : state;
  final status = source['status'];
  final statusMap = status is Map<Object?, Object?> ? status : null;
  return <String, Object?>{
    if (statusMap != null)
      ..._pick(statusMap, const <String>[
        'state',
        'reloadGeneration',
        'lastReloadMode',
      ])
    else
      ..._pick(source, const <String>['state', 'lifecycle']),
    if (statusMap?['lastReloadSucceeded'] == false) 'reload': false,
  };
}

Map<String, Object?> _compactDevScreenshot(
  Map<Object?, Object?> state, {
  required bool more,
}) {
  final surface = state['surface'];
  final unexpectedSurface =
      surface is Map<Object?, Object?> && surface['relation'] != 'app';
  return <String, Object?>{
    if (state['comparison'] is Map<Object?, Object?>)
      'comparison': _pick(
        state['comparison']! as Map<Object?, Object?>,
        const <String>['matched', 'dimensionMismatch', 'changedPixelCount'],
      ),
    if (more)
      ..._pick(state, const <String>[
        'capture',
        'fallback',
        'degraded',
        'surface',
        'plane',
        'width',
        'height',
      ])
    else if (state['fallback'] == true ||
        state['degraded'] != null ||
        unexpectedSurface)
      ..._pick(state, <String>[
        'capture',
        'fallback',
        'degraded',
        if (unexpectedSurface) 'surface',
      ]),
  };
}

Map<String, Object?> _compactDevEvidence(
  Map<Object?, Object?> evidence, {
  required bool more,
}) {
  final networkPaths = <String, Object?>{
    for (final key in const <String>['request', 'response'])
      if (evidence[key] is String) key: evidence[key],
  };
  if (networkPaths.isNotEmpty) return networkPaths;
  if (evidence['tree'] is String) {
    return <String, Object?>{'tree': evidence['tree']};
  }
  final actual = evidence['actual'];
  final baseline = evidence['baseline'];
  final diff = evidence['diff'];
  return <String, Object?>{
    if (actual is Map<Object?, Object?>) 'path': actual['path'],
    if (more && baseline is Map<Object?, Object?>) 'baseline': baseline['path'],
    if (more && diff is Map<Object?, Object?>) 'diff': diff['path'],
  };
}

Map<String, Object?> _compactDevNetwork(
  Map<Object?, Object?> state, {
  required bool more,
}) => <String, Object?>{
  ..._compactNetworkOutput(state, more: more),
  if (state['body'] is Map<Object?, Object?>)
    'body': Map<String, Object?>.from(state['body']! as Map<Object?, Object?>),
  if (state['absent'] is List<Object?>) 'absent': state['absent'],
  if (state['continuing'] == true) 'continuing': true,
};

Map<String, Object?> _compactDevInspectStyle(
  Map<Object?, Object?> state, {
  required bool more,
}) {
  final rawStyle = state['style'] ?? state['snapshot'];
  final style = rawStyle is Map<Object?, Object?> ? rawStyle : state;
  final rawNodes = style['nodes'];
  final nodes = rawNodes is List<Object?>
      ? rawNodes.whereType<Map<Object?, Object?>>().toList(growable: false)
      : const <Map<Object?, Object?>>[];
  final limit = more ? 50 : 12;
  return <String, Object?>{
    ..._pick(style, const <String>[
      'route',
      'viewportWidth',
      'viewportHeight',
      'devicePixelRatio',
      'totalVisited',
      'truncated',
    ]),
    if (style.containsKey('nodes') || style.containsKey('nodeCount'))
      'nodeCount': style['nodeCount'] ?? nodes.length,
    if (nodes.isNotEmpty)
      'nodes': nodes
          .take(limit)
          .map(
            (node) => more
                ? Map<String, Object?>.from(node)
                : _pick(node, const <String>[
                    'widgetType',
                    'key',
                    'keyValue',
                    'testId',
                    'role',
                    'text',
                    'rect',
                    'localPadding',
                    'flexSpacing',
                    'decoration',
                    'textStyle',
                    'image',
                    'style',
                    'backgroundColor',
                    'color',
                    'fontSize',
                    'fontWeight',
                  ]),
          )
          .toList(growable: false),
    if (nodes.length > limit) 'more': nodes.length - limit,
  };
}

Map<String, Object?> _compactDevRoutes(
  Map<Object?, Object?> state, {
  required bool more,
}) {
  final rawResult = state['actionResult'];
  final payload = rawResult is Map<Object?, Object?> ? rawResult : state;
  final rawRoutes = payload['routes'];
  final routes = rawRoutes is List<Object?> ? rawRoutes : const <Object?>[];
  final limit = more ? 100 : 20;
  return <String, Object?>{
    ..._pick(payload, const <String>['adapter', 'currentRoute']),
    'count': routes.length,
    if (routes.isNotEmpty) 'routes': routes.take(limit).toList(growable: false),
    if (routes.length > limit) 'more': routes.length - limit,
  };
}

Map<String, Object?> _compactDevGoto(
  Map<Object?, Object?> state, {
  required bool more,
}) {
  final rawResult = state['actionResult'];
  final payload = rawResult is Map<Object?, Object?> ? rawResult : state;
  return <String, Object?>{
    ..._pick(payload, <String>[
      'navigated',
      'path',
      'resolvedRoute',
      'currentRoute',
      'previousRoute',
      'mode',
      if (more) ...const <String>[
        'matched',
        'query',
        'params',
        'errorCode',
        'errorMessage',
      ],
    ]),
  };
}

Map<String, Object?> _compactDevActions(
  Map<Object?, Object?> state, {
  required bool more,
}) {
  final rawResult = state['actionResult'];
  final payload = rawResult is Map<Object?, Object?> ? rawResult : state;
  final rawActions = payload['actions'];
  final actions = rawActions is List<Object?>
      ? rawActions.whereType<Map<Object?, Object?>>().toList(growable: false)
      : const <Map<Object?, Object?>>[];
  final limit = more ? 100 : 20;
  return <String, Object?>{
    'count': actions.length,
    if (actions.isNotEmpty)
      'actions': actions
          .take(limit)
          .map(
            (action) => more
                ? Map<String, Object?>.from(action)
                : _pick(action, const <String>['name', 'description']),
          )
          .toList(growable: false),
    if (actions.length > limit) 'more': actions.length - limit,
  };
}

/// Concise projection of `dev world` state.
Map<String, Object?> _compactDevWorld(
  Map<Object?, Object?> state, {
  required bool more,
}) {
  final worlds = state['worlds'];
  final activeWorld = _compactWorldState(state);
  final transports = state['transports'];
  final rules = state['rules'];
  return <String, Object?>{
    ..._pick(state, const <String>['available', 'offline']),
    if (more && activeWorld == null) ...<String, Object?>{
      if (state['changed'] is bool) 'changed': state['changed'],
      if (state['active'] is bool) 'active': state['active'],
      if (transports is List<Object?>) 'transports': transports,
      if (rules is List<Object?>) 'rules': rules,
    },
    ...?activeWorld,
    if (state['declaredWorld'] case final String declared)
      'declaredWorld': declared,
    if (worlds is List<Object?>)
      'worlds': <Object?>[
        for (final world in worlds)
          if (world is Map<Object?, Object?>) world,
      ],
  };
}

/// Active world state projection, or null while inactive.
Map<String, Object?>? _compactWorldState(Object? value) {
  if (value is! Map<Object?, Object?> || value['world'] == null) return null;
  final rules = value['rules'];
  final transports = value['transports'];
  final unapplied = value['unappliedEnvironmentFields'];
  return <String, Object?>{
    'world': value['world'],
    if (value['unmatchedPolicy'] != null &&
        value['unmatchedPolicy'] != 'passthrough')
      'unmatchedPolicy': value['unmatchedPolicy'],
    if (transports is List<Object?> && transports.isNotEmpty)
      'transports': transports,
    if (rules is List<Object?> && rules.isNotEmpty) 'rules': rules,
    if ((value['unmatchedCount'] as num? ?? 0) > 0)
      'unmatchedCount': value['unmatchedCount'],
    if (unapplied is List<Object?> && unapplied.isNotEmpty)
      'unappliedEnvironmentFields': unapplied,
  };
}

List<Object?> _compactDevErrors(List<Object?> errors) => <Object?>[
  for (final error in errors.take(2))
    if (error is Map<Object?, Object?>)
      _pick(error, const <String>['code', 'message', 'primary'])
    else
      error,
];

int _devErrorCount(Object? value) {
  if (value is! Map<Object?, Object?>) return 0;
  final summary = value['summary'];
  if (summary is Map<Object?, Object?>) {
    final count = summary['errorCount'] ?? summary['totalCount'];
    if (count is int) return count;
  }
  final count = value['errorCount'];
  if (count is int) return count;
  final errors = value['errors'];
  return errors is List<Object?> ? errors.length : 0;
}

int _devNetworkFailureCount(Object? value) {
  if (value is! Map<Object?, Object?>) return 0;
  final summary = value['summary'];
  if (summary is Map<Object?, Object?> && summary['failureCount'] is int) {
    return summary['failureCount']! as int;
  }
  final count = value['failureCount'];
  return count is int ? count : 0;
}
