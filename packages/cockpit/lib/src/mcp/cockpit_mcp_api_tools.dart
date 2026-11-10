import 'dart:async';
import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;

import '../supervisor/cockpit_supervisor_api_client.dart';
import 'cockpit_mcp_api_resources.dart';
import 'cockpit_mcp_api_tool.dart';
import 'cockpit_mcp_error.dart';
import 'cockpit_mcp_tool.dart';

const _mcpReadOnly = CockpitMcpToolAnnotations(
  readOnly: true,
  destructive: false,
  idempotent: true,
  longRunning: false,
  requiresSession: false,
  producesBundleEvidence: false,
);

const _mcpWrite = CockpitMcpToolAnnotations(
  readOnly: false,
  destructive: false,
  idempotent: false,
  longRunning: false,
  requiresSession: false,
  producesBundleEvidence: false,
);

const _mcpDestructive = CockpitMcpToolAnnotations(
  readOnly: false,
  destructive: true,
  idempotent: false,
  longRunning: true,
  requiresSession: false,
  producesBundleEvidence: false,
);

const _mcpIdempotentWrite = CockpitMcpToolAnnotations(
  readOnly: false,
  destructive: false,
  idempotent: true,
  longRunning: true,
  requiresSession: false,
  producesBundleEvidence: false,
);

const _mcpFileWrite = CockpitMcpToolAnnotations(
  readOnly: false,
  destructive: false,
  idempotent: false,
  longRunning: false,
  requiresSession: false,
  producesBundleEvidence: false,
);

List<CockpitMcpTool> cockpitMcpApiTools(
  CockpitMcpClientProvider client,
) => <CockpitMcpTool>[
  CockpitMcpApiTool(
    client: client,
    name: 'root_register',
    description: 'Register an absolute project root with Supervisor.',
    toolAnnotations: _mcpWrite,
    inputSchema: _schema(
      properties: <String, Object?>{'path': _string(), 'label': _string()},
      required: const <String>['path'],
    ),
    action: (api, arguments) async {
      _only(arguments, const <String>{'path', 'label'});
      return (await api.registerRoot(
        CockpitRootRegistration(
          path: _requiredString(arguments, 'path'),
          label: _optionalString(arguments, 'label'),
        ),
      )).toJson();
    },
  ),
  CockpitMcpApiTool(
    client: client,
    name: 'root_remove',
    description: 'Unregister an explicit project root.',
    toolAnnotations: _mcpDestructive,
    inputSchema: _schema(
      properties: <String, Object?>{
        'rootId': _string(),
        'force': _boolean(),
        'drainTimeoutMs': _integer(minimum: 0, maximum: 300000),
      },
      required: const <String>['rootId'],
    ),
    action: (api, arguments) async {
      _only(arguments, const <String>{'rootId', 'force', 'drainTimeoutMs'});
      return (await api.removeRoot(
        _requiredString(arguments, 'rootId'),
        CockpitRootRemoval(
          force: _optionalBool(arguments, 'force') ?? false,
          drainTimeoutMs: _optionalInt(arguments, 'drainTimeoutMs') ?? 30000,
        ),
      )).toJson();
    },
  ),
  CockpitMcpApiTool(
    client: client,
    name: 'workspace_register',
    description: 'Register an explicit workspace checkout.',
    toolAnnotations: _mcpWrite,
    inputSchema: _schema(
      properties: <String, Object?>{'rootId': _string(), 'path': _string()},
      required: const <String>['rootId', 'path'],
    ),
    action: (api, arguments) async {
      _only(arguments, const <String>{'rootId', 'path'});
      return (await api.registerWorkspace(
        CockpitWorkspaceRegistration(
          rootId: _requiredString(arguments, 'rootId'),
          path: _requiredString(arguments, 'path'),
        ),
      )).toJson();
    },
  ),
  CockpitMcpApiTool(
    client: client,
    name: 'workspace_rebind',
    description: 'Rebind an explicit workspace to a checkout identity.',
    toolAnnotations: _mcpWrite,
    inputSchema: _schema(
      properties: <String, Object?>{
        'workspaceId': _string(),
        'path': _string(),
        'expectedCheckoutId': _string(),
      },
      required: const <String>['workspaceId', 'path', 'expectedCheckoutId'],
    ),
    action: (api, arguments) async {
      _only(arguments, const <String>{
        'workspaceId',
        'path',
        'expectedCheckoutId',
      });
      return (await api.rebindWorkspace(
        _requiredString(arguments, 'workspaceId'),
        CockpitWorkspaceRebind(
          path: _requiredString(arguments, 'path'),
          expectedCheckoutId: _requiredString(arguments, 'expectedCheckoutId'),
        ),
      )).toJson();
    },
  ),
  CockpitMcpApiTool(
    client: client,
    name: 'workspace_unregister',
    description: 'Unregister an explicit workspace.',
    toolAnnotations: _mcpDestructive,
    inputSchema: _schema(
      properties: <String, Object?>{
        'workspaceId': _string(),
        'force': _boolean(),
        'drainTimeoutMs': _integer(minimum: 0, maximum: 300000),
      },
      required: const <String>['workspaceId'],
    ),
    action: (api, arguments) async {
      _only(arguments, const <String>{
        'workspaceId',
        'force',
        'drainTimeoutMs',
      });
      return (await api.removeWorkspace(
        _requiredString(arguments, 'workspaceId'),
        CockpitWorkspaceRemoval(
          force: _optionalBool(arguments, 'force') ?? false,
          drainTimeoutMs: _optionalInt(arguments, 'drainTimeoutMs') ?? 30000,
        ),
      )).toJson();
    },
  ),
  ..._executionTools(client),
  ..._suiteTools(client),
  ..._runTools(client),
];

List<CockpitMcpTool> _executionTools(
  CockpitMcpClientProvider client,
) => <CockpitMcpTool>[
  CockpitMcpApiTool(
    client: client,
    name: 'target_discover',
    description: 'Discover locally available launch targets.',
    toolAnnotations: _mcpReadOnly,
    inputSchema: _schema(
      properties: <String, Object?>{
        'timeoutMs': _integer(minimum: 1, maximum: 300000),
      },
    ),
    action: (api, arguments) async {
      _only(arguments, const <String>{'timeoutMs'});
      final timeoutMs = _optionalInt(arguments, 'timeoutMs') ?? 120000;
      return (await api.executeOperation(
        CockpitOperationInvocation(
          kind: 'target.discover',
          input: <String, Object?>{'timeoutMs': timeoutMs},
          deadline: DateTime.now().toUtc().add(
            Duration(milliseconds: timeoutMs) + const Duration(seconds: 30),
          ),
        ),
      )).toJson();
    },
  ),
  CockpitMcpApiTool(
    client: client,
    name: 'target_list',
    description: 'List registered targets for an explicit workspace.',
    toolAnnotations: _mcpReadOnly,
    inputSchema: _schema(
      properties: <String, Object?>{'workspaceId': _string()},
      required: const <String>['workspaceId'],
    ),
    action: (api, arguments) async {
      _only(arguments, const <String>{'workspaceId'});
      return <String, Object?>{
        'items': (await api.targets(
          _requiredString(arguments, 'workspaceId'),
        )).map((target) => target.toJson()).toList(),
      };
    },
  ),
  CockpitMcpApiTool(
    client: client,
    name: 'target_get',
    description: 'Read one registered workspace automation target.',
    toolAnnotations: _mcpReadOnly,
    inputSchema: _schema(
      properties: <String, Object?>{
        'workspaceId': _string(),
        'targetId': _string(),
      },
      required: const <String>['workspaceId', 'targetId'],
    ),
    action: (api, arguments) async {
      _only(arguments, const <String>{'workspaceId', 'targetId'});
      return (await api.target(
        _requiredString(arguments, 'workspaceId'),
        _requiredString(arguments, 'targetId'),
      )).toJson();
    },
  ),
  CockpitMcpApiTool(
    client: client,
    name: 'target_inspect',
    description: 'Inspect live capabilities and state for a target.',
    toolAnnotations: _mcpReadOnly,
    inputSchema: _schema(
      properties: <String, Object?>{
        'workspaceId': _string(),
        'targetId': _string(),
        'profile': const <String, Object?>{
          'type': 'string',
          'enum': <String>[
            'minimal',
            'locate',
            'standard',
            'inspect',
            'evidence',
          ],
        },
      },
      required: const <String>['workspaceId', 'targetId'],
    ),
    action: (api, arguments) async {
      _only(arguments, const <String>{'workspaceId', 'targetId', 'profile'});
      return (await api.executeOperation(
        CockpitOperationInvocation(
          kind: 'target.inspect',
          workspaceId: _requiredString(arguments, 'workspaceId'),
          input: <String, Object?>{
            'targetId': _requiredString(arguments, 'targetId'),
            if (_optionalString(arguments, 'profile') != null)
              'profile': _requiredString(arguments, 'profile'),
          },
        ),
      )).toJson();
    },
  ),
  CockpitMcpApiTool(
    client: client,
    name: 'target_register',
    description: 'Register a workspace-owned native or host automation target.',
    toolAnnotations: _mcpIdempotentWrite,
    inputSchema: _schema(
      properties: <String, Object?>{
        'workspaceId': _string(),
        'platform': _boundedString(32),
        'deviceId': _boundedString(256),
        'targetKind': _enumString(const <String>[
          'flutterApp',
          'nativeApp',
          'desktopApp',
          'browserPage',
          'systemSurface',
          'device',
          'hostWorkspace',
        ]),
        'environment': _string(),
        'mode': _string(),
        'entrypointDocumentId': _boundedString(128),
        'flavor': _boundedString(128),
        'appId': _nonBlankString(maximum: 512),
        'wdaUrl': _absoluteHttpUrlSchema(),
        'cdpUrl': _absoluteWebSocketOrHttpUrlSchema(),
        'timeoutMs': _integer(minimum: 1000, maximum: 900000),
        'idempotencyKey': _string(),
      },
      required: const <String>[
        'workspaceId',
        'platform',
        'deviceId',
        'targetKind',
        'idempotencyKey',
      ],
      extra: <String, Object?>{
        'oneOf': <Object?>[
          <String, Object?>{
            'properties': <String, Object?>{
              'targetKind': <String, Object?>{
                'enum': <String>['nativeApp', 'desktopApp', 'browserPage'],
              },
            },
            'required': <String>['appId'],
          },
          <String, Object?>{
            'properties': <String, Object?>{
              'targetKind': <String, Object?>{
                'enum': <String>[
                  'flutterApp',
                  'systemSurface',
                  'device',
                  'hostWorkspace',
                ],
              },
            },
          },
        ],
      },
    ),
    action: (api, arguments) async {
      _only(arguments, const <String>{
        'workspaceId',
        'platform',
        'deviceId',
        'targetKind',
        'environment',
        'mode',
        'entrypointDocumentId',
        'flavor',
        'appId',
        'wdaUrl',
        'cdpUrl',
        'timeoutMs',
        'idempotencyKey',
      });
      final targetKind = _requiredString(arguments, 'targetKind');
      final appId = _optionalString(arguments, 'appId');
      final timeoutMs = _optionalInt(arguments, 'timeoutMs') ?? 300000;
      if (const <String>{
            'nativeApp',
            'desktopApp',
            'browserPage',
          }.contains(targetKind) &&
          appId == null) {
        throw CockpitMcpError.invalidArguments('$targetKind requires appId.');
      }
      return (await api.executeOperation(
        CockpitOperationInvocation(
          kind: 'target.register',
          workspaceId: _requiredString(arguments, 'workspaceId'),
          idempotencyKey: CockpitIdempotencyKey(
            _requiredString(arguments, 'idempotencyKey'),
          ),
          input: <String, Object?>{
            'platform': _requiredString(arguments, 'platform'),
            'deviceId': _requiredString(arguments, 'deviceId'),
            'targetKind': targetKind,
            'environment':
                _optionalString(arguments, 'environment') ?? 'unknown',
            'mode': _optionalString(arguments, 'mode') ?? 'automation',
            if (_optionalString(arguments, 'entrypointDocumentId') != null)
              'entrypointDocumentId': _requiredString(
                arguments,
                'entrypointDocumentId',
              ),
            if (_optionalString(arguments, 'flavor') != null)
              'flavor': _requiredString(arguments, 'flavor'),
            'appId': ?appId,
            if (_optionalString(arguments, 'wdaUrl') != null)
              'wdaUrl': _requiredString(arguments, 'wdaUrl'),
            if (_optionalString(arguments, 'cdpUrl') != null)
              'cdpUrl': _requiredString(arguments, 'cdpUrl'),
          },
          deadline: DateTime.now().toUtc().add(
            Duration(milliseconds: timeoutMs),
          ),
        ),
      )).toJson();
    },
  ),
  CockpitMcpApiTool(
    client: client,
    name: 'target_launch',
    description: 'Launch or activate one registered automation target.',
    toolAnnotations: _mcpIdempotentWrite,
    inputSchema: _schema(
      properties: <String, Object?>{
        'workspaceId': _string(),
        'targetId': _string(),
        'mode': const <String, Object?>{
          'type': 'string',
          'enum': <String>['development', 'automation'],
        },
        'launchTimeoutMs': _integer(minimum: 1000, maximum: 1800000),
        'launchConfiguration': _flutterLaunchConfigurationSchema(),
        'idempotencyKey': _string(),
      },
      required: const <String>['workspaceId', 'targetId', 'idempotencyKey'],
    ),
    action: (api, arguments) async {
      _only(arguments, const <String>{
        'workspaceId',
        'targetId',
        'mode',
        'launchTimeoutMs',
        'launchConfiguration',
        'idempotencyKey',
      });
      final timeoutMs = _optionalInt(arguments, 'launchTimeoutMs') ?? 600000;
      final launchConfiguration = _optionalObject(
        arguments,
        'launchConfiguration',
      );
      return (await api.executeOperation(
        CockpitOperationInvocation(
          kind: 'target.launch',
          workspaceId: _requiredString(arguments, 'workspaceId'),
          idempotencyKey: CockpitIdempotencyKey(
            _requiredString(arguments, 'idempotencyKey'),
          ),
          input: <String, Object?>{
            'targetId': _requiredString(arguments, 'targetId'),
            if (_optionalString(arguments, 'mode') != null)
              'mode': _requiredString(arguments, 'mode'),
            'launchTimeoutMs': timeoutMs,
            'launchConfiguration': ?launchConfiguration,
          },
          deadline: DateTime.now().toUtc().add(
            Duration(milliseconds: timeoutMs) + const Duration(seconds: 30),
          ),
        ),
      )).toJson();
    },
  ),
  CockpitMcpApiTool(
    client: client,
    name: 'operation_execute',
    description: 'Execute an advertised typed Supervisor operation.',
    toolAnnotations: _mcpDestructive,
    inputSchema: _schema(
      properties: <String, Object?>{
        'kind': _string(),
        'input': _object(),
        'rootId': _string(),
        'workspaceId': _string(),
        'idempotencyKey': _string(),
        'timeoutMs': _integer(minimum: 1, maximum: 86400000),
        'deadline': _string(),
      },
      required: const <String>['kind', 'input'],
    ),
    action: (api, arguments) async {
      _only(arguments, const <String>{
        'kind',
        'input',
        'rootId',
        'workspaceId',
        'idempotencyKey',
        'timeoutMs',
        'deadline',
      });
      final timeoutMs = _optionalInt(arguments, 'timeoutMs');
      final deadlineValue = _optionalString(arguments, 'deadline');
      if (timeoutMs != null && deadlineValue != null) {
        throw CockpitMcpError.invalidArguments(
          'deadline and timeoutMs cannot be combined.',
        );
      }
      return (await api.executeOperation(
        CockpitOperationInvocation(
          kind: _requiredString(arguments, 'kind'),
          input: _requiredObject(arguments, 'input'),
          rootId: _optionalString(arguments, 'rootId'),
          workspaceId: _optionalString(arguments, 'workspaceId'),
          idempotencyKey: _optionalString(arguments, 'idempotencyKey') == null
              ? null
              : CockpitIdempotencyKey(
                  _requiredString(arguments, 'idempotencyKey'),
                ),
          deadline: timeoutMs == null
              ? deadlineValue == null
                    ? null
                    : DateTime.parse(deadlineValue).toUtc()
              : DateTime.now().toUtc().add(Duration(milliseconds: timeoutMs)),
        ),
      )).toJson();
    },
  ),
  CockpitMcpApiTool(
    client: client,
    name: 'case_validate',
    description: 'Validate a bounded case document in a workspace.',
    toolAnnotations: _mcpReadOnly,
    inputSchema: _schema(
      properties: <String, Object?>{
        'workspaceId': _string(),
        'format': <String, Object?>{
          'type': 'string',
          'enum': CockpitDocumentFormat.values
              .map((value) => value.name)
              .toList(growable: false),
        },
        'sourceText': _string(),
        'relativePath': _string(),
      },
      required: const <String>['workspaceId', 'format', 'sourceText'],
    ),
    action: (api, arguments) async {
      _only(arguments, const <String>{
        'workspaceId',
        'format',
        'sourceText',
        'relativePath',
      });
      return (await api.validateCaseDocument(
        _requiredString(arguments, 'workspaceId'),
        CockpitDocumentValidationRequest(
          format: CockpitDocumentFormat.values.byName(
            _requiredString(arguments, 'format'),
          ),
          sourceText: _requiredString(arguments, 'sourceText'),
          relativePath: _optionalString(arguments, 'relativePath'),
        ),
      )).toJson();
    },
  ),
  CockpitMcpApiTool(
    client: client,
    name: 'case_run',
    description: 'Run an explicitly identified canonical indexed case.',
    toolAnnotations: _mcpIdempotentWrite,
    inputSchema: _schema(
      properties: <String, Object?>{
        'workspaceId': _string(),
        'documentId': _string(),
        'documentSha256': _sha256Schema(),
        'caseId': _string(),
        'idempotencyKey': _string(),
        'inputs': _object(),
        'targetId': _string(),
        'timeoutMs': _integer(minimum: 1, maximum: 21600000),
      },
      required: const <String>[
        'workspaceId',
        'documentId',
        'documentSha256',
        'caseId',
        'idempotencyKey',
      ],
    ),
    action: (api, arguments) async {
      _only(arguments, const <String>{
        'workspaceId',
        'documentId',
        'documentSha256',
        'caseId',
        'idempotencyKey',
        'inputs',
        'targetId',
        'timeoutMs',
      });
      return (await api.submitRun(
        CockpitRunSubmission(
          workspaceId: _requiredString(arguments, 'workspaceId'),
          source: CockpitIndexedCaseSource(
            reference: CockpitIndexedCaseReference(
              documentId: _requiredString(arguments, 'documentId'),
              caseId: _requiredString(arguments, 'caseId'),
              documentSha256: _requiredString(arguments, 'documentSha256'),
            ),
          ),
          idempotencyKey: CockpitIdempotencyKey(
            _requiredString(arguments, 'idempotencyKey'),
          ),
          inputs:
              _optionalObject(arguments, 'inputs') ?? const <String, Object?>{},
          targetId: _optionalString(arguments, 'targetId'),
          timeoutMs: _optionalInt(arguments, 'timeoutMs'),
        ),
      )).toJson();
    },
  ),
];

List<CockpitMcpTool> _runTools(
  CockpitMcpClientProvider client,
) => <CockpitMcpTool>[
  CockpitMcpApiTool(
    client: client,
    name: 'run_list',
    description: 'List recent runs for an explicit workspace.',
    toolAnnotations: _mcpReadOnly,
    inputSchema: _schema(
      properties: <String, Object?>{
        'workspaceId': _string(),
        'limit': _integer(minimum: 1, maximum: 100),
        'cursor': _string(),
      },
      required: const <String>['workspaceId'],
    ),
    action: (api, arguments) async {
      _only(arguments, const <String>{'workspaceId', 'limit', 'cursor'});
      final page = await api.runs(
        _requiredString(arguments, 'workspaceId'),
        limit: _optionalInt(arguments, 'limit') ?? 12,
        cursor: _optionalString(arguments, 'cursor'),
      );
      return page.toJson((run) => run.toJson());
    },
  ),
  CockpitMcpApiTool(
    client: client,
    name: 'run_get',
    description: 'Read an explicitly identified run.',
    toolAnnotations: _mcpReadOnly,
    inputSchema: _schema(
      properties: <String, Object?>{'runId': _string()},
      required: const <String>['runId'],
    ),
    action: (api, arguments) async {
      _only(arguments, const <String>{'runId'});
      return (await api.run(_requiredString(arguments, 'runId'))).toJson();
    },
  ),
  CockpitMcpApiTool(
    client: client,
    name: 'run_cancel',
    description: 'Cancel an explicitly identified run.',
    toolAnnotations: _mcpIdempotentWrite,
    inputSchema: _schema(
      properties: <String, Object?>{
        'runId': _string(),
        'idempotencyKey': _string(),
        'reason': _string(),
      },
      required: const <String>['runId', 'idempotencyKey'],
    ),
    action: (api, arguments) async {
      _only(arguments, const <String>{'runId', 'idempotencyKey', 'reason'});
      return (await api.cancelRun(
        _requiredString(arguments, 'runId'),
        CockpitRunCancellationRequest(
          idempotencyKey: CockpitIdempotencyKey(
            _requiredString(arguments, 'idempotencyKey'),
          ),
          reason: _optionalString(arguments, 'reason'),
        ),
      )).toJson();
    },
  ),
  CockpitMcpApiTool(
    client: client,
    name: 'run_events',
    description: 'Read bounded run events through the Supervisor SSE API.',
    toolAnnotations: _mcpReadOnly,
    inputSchema: _schema(
      properties: <String, Object?>{
        'runId': _string(),
        'afterSequence': _integer(minimum: 0),
        'lastEventId': _string(),
        'maxEvents': _integer(minimum: 1, maximum: 1000),
        'timeoutMs': _integer(minimum: 1000, maximum: 300000),
      },
      required: const <String>['runId'],
    ),
    action: (api, arguments) async {
      _only(arguments, const <String>{
        'runId',
        'afterSequence',
        'lastEventId',
        'maxEvents',
        'timeoutMs',
      });
      final items = <Map<String, Object?>>[];
      final maximum = _optionalInt(arguments, 'maxEvents') ?? 100;
      if (maximum < 1 || maximum > 1000) {
        throw CockpitMcpError.invalidArguments(
          'maxEvents must be between 1 and 1000.',
        );
      }
      final afterSequence = _optionalInt(arguments, 'afterSequence') ?? 0;
      if (afterSequence < 0) {
        throw CockpitMcpError.invalidArguments(
          'afterSequence cannot be negative.',
        );
      }
      final timeoutMs = _optionalInt(arguments, 'timeoutMs') ?? 30000;
      var nextSequence = afterSequence;
      var complete = false;
      var disconnected = false;
      var timedOut = false;
      try {
        await for (final item
            in api
                .events(
                  _requiredString(arguments, 'runId'),
                  afterSequence: afterSequence,
                  lastEventId: _optionalString(arguments, 'lastEventId'),
                )
                .timeout(Duration(milliseconds: timeoutMs))) {
          items.add(_streamItem(item));
          switch (item) {
            case CockpitRunStreamEvent(:final event):
              nextSequence = event.sequence;
            case CockpitRunStreamGap(:final boundary):
              nextSequence = boundary.requestedAfterSequence;
            case CockpitRunStreamTerminal(:final afterSequence):
              nextSequence = afterSequence;
              complete = true;
            case CockpitRunStreamDisconnected(:final afterSequence):
              nextSequence = afterSequence;
              disconnected = true;
          }
          if (items.length >= maximum) break;
        }
      } on TimeoutException {
        timedOut = true;
      }
      final receiving =
          timedOut || (items.length >= maximum && !complete && !disconnected);
      return <String, Object?>{
        'items': items,
        'afterSequence': nextSequence,
        if (complete) 'complete': true,
        if (receiving) 'receiving': true,
      };
    },
  ),
  CockpitMcpApiTool(
    client: client,
    name: 'artifact_list',
    description: 'List immutable artifact metadata for an explicit run.',
    toolAnnotations: _mcpReadOnly,
    inputSchema: _schema(
      properties: <String, Object?>{'runId': _string()},
      required: const <String>['runId'],
    ),
    action: (api, arguments) async {
      _only(arguments, const <String>{'runId'});
      return <String, Object?>{
        'items': (await api.artifacts(
          _requiredString(arguments, 'runId'),
        )).map((artifact) => artifact.toJson()).toList(),
      };
    },
  ),
  CockpitMcpApiTool(
    client: client,
    name: 'artifact_read',
    description: 'Download a verified artifact to an explicit local file.',
    toolAnnotations: _mcpFileWrite,
    inputSchema: _schema(
      properties: <String, Object?>{
        'runId': _string(),
        'artifactId': _string(),
        'outputPath': _string(),
      },
      required: const <String>['runId', 'artifactId', 'outputPath'],
    ),
    action: (api, arguments) async {
      _only(arguments, const <String>{'runId', 'artifactId', 'outputPath'});
      final runId = _requiredString(arguments, 'runId');
      final artifactId = _requiredString(arguments, 'artifactId');
      final outputPath = _requiredString(arguments, 'outputPath');
      if (!p.isAbsolute(outputPath)) {
        throw const FormatException('outputPath must be absolute.');
      }
      final matches = (await api.artifacts(runId))
          .where((artifact) => artifact.artifactId == artifactId)
          .toList(growable: false);
      if (matches.length != 1) {
        throw CockpitSupervisorClientException(
          code: 'artifactNotFound',
          message: 'Artifact $artifactId was not found for run $runId.',
        );
      }
      final receipt = await api.downloadArtifactToFile(
        artifact: matches.single,
        destination: File(p.normalize(outputPath)),
      );
      return <String, Object?>{
        'path': receipt.file.path,
        'mediaType': receipt.mediaType,
        'sizeBytes': receipt.sizeBytes,
        'sha256': receipt.sha256,
      };
    },
  ),
];

List<CockpitMcpTool> _suiteTools(
  CockpitMcpClientProvider client,
) => <CockpitMcpTool>[
  CockpitMcpApiTool(
    client: client,
    name: 'suite_validate',
    description: 'Validate a bounded suite document in a workspace.',
    toolAnnotations: _mcpReadOnly,
    inputSchema: _schema(
      properties: <String, Object?>{
        'workspaceId': _string(),
        'format': <String, Object?>{
          'type': 'string',
          'enum': CockpitDocumentFormat.values
              .map((value) => value.name)
              .toList(growable: false),
        },
        'sourceText': _string(),
        'relativePath': _string(),
      },
      required: const <String>['workspaceId', 'format', 'sourceText'],
    ),
    action: (api, arguments) async {
      _only(arguments, const <String>{
        'workspaceId',
        'format',
        'sourceText',
        'relativePath',
      });
      return (await api.validateCaseDocument(
        _requiredString(arguments, 'workspaceId'),
        CockpitDocumentValidationRequest(
          format: CockpitDocumentFormat.values.byName(
            _requiredString(arguments, 'format'),
          ),
          sourceText: _requiredString(arguments, 'sourceText'),
          relativePath: _optionalString(arguments, 'relativePath'),
        ),
      )).toJson();
    },
  ),
  CockpitMcpApiTool(
    client: client,
    name: 'suite_run',
    description: 'Run an explicitly identified canonical indexed suite.',
    toolAnnotations: _mcpIdempotentWrite,
    inputSchema: _schema(
      properties: <String, Object?>{
        'workspaceId': _string(),
        'documentId': _string(),
        'documentSha256': _sha256Schema(),
        'suiteId': _string(),
        'idempotencyKey': _string(),
        'inputs': _object(),
        'targetId': _string(),
        'timeoutMs': _integer(minimum: 1, maximum: 86400000),
      },
      required: const <String>[
        'workspaceId',
        'documentId',
        'documentSha256',
        'suiteId',
        'idempotencyKey',
      ],
    ),
    action: (api, arguments) async {
      _only(arguments, const <String>{
        'workspaceId',
        'documentId',
        'documentSha256',
        'suiteId',
        'idempotencyKey',
        'inputs',
        'targetId',
        'timeoutMs',
      });
      return (await api.submitRun(
        CockpitRunSubmission(
          workspaceId: _requiredString(arguments, 'workspaceId'),
          source: CockpitIndexedSuiteSource(
            reference: CockpitIndexedSuiteReference(
              documentId: _requiredString(arguments, 'documentId'),
              suiteId: _requiredString(arguments, 'suiteId'),
              documentSha256: _requiredString(arguments, 'documentSha256'),
            ),
          ),
          idempotencyKey: CockpitIdempotencyKey(
            _requiredString(arguments, 'idempotencyKey'),
          ),
          inputs:
              _optionalObject(arguments, 'inputs') ?? const <String, Object?>{},
          targetId: _optionalString(arguments, 'targetId'),
          timeoutMs: _optionalInt(arguments, 'timeoutMs'),
        ),
      )).toJson();
    },
  ),
  CockpitMcpApiTool(
    client: client,
    name: 'suite_report',
    description: 'Read the finalized canonical suite report for a run.',
    toolAnnotations: _mcpReadOnly,
    inputSchema: _schema(
      properties: <String, Object?>{'runId': _string()},
      required: const <String>['runId'],
    ),
    action: (api, arguments) async {
      _only(arguments, const <String>{'runId'});
      return (await api.report(_requiredString(arguments, 'runId'))).toJson();
    },
  ),
];

Map<String, Object?> _schema({
  required Map<String, Object?> properties,
  List<String> required = const <String>[],
  Map<String, Object?> extra = const <String, Object?>{},
}) => <String, Object?>{
  r'$schema': 'https://json-schema.org/draft/2020-12/schema',
  'type': 'object',
  'properties': properties,
  'required': required,
  'additionalProperties': false,
  ...extra,
};

Map<String, Object?> _string() => const <String, Object?>{
  'type': 'string',
  'minLength': 1,
  'maxLength': 1048576,
};

Map<String, Object?> _boundedString(int maximum) => <String, Object?>{
  'type': 'string',
  'minLength': 1,
  'maxLength': maximum,
};

Map<String, Object?> _nonBlankString({int maximum = 1048576}) =>
    <String, Object?>{..._boundedString(maximum), 'pattern': r'\S'};

Map<String, Object?> _absoluteHttpUrlSchema() => <String, Object?>{
  ..._boundedString(2048),
  'format': 'uri',
  'pattern': r'^[Hh][Tt][Tt][Pp][Ss]?://[^/?#\s]+(?:[/?#].*)?$',
};

Map<String, Object?> _absoluteWebSocketOrHttpUrlSchema() => <String, Object?>{
  ..._boundedString(2048),
  'format': 'uri',
  'pattern':
      r'^(?:[Hh][Tt][Tt][Pp][Ss]?|[Ww][Ss][Ss]?)://[^/?#\s]+(?:[/?#].*)?$',
};

Map<String, Object?> _enumString(List<String> values) => <String, Object?>{
  ..._string(),
  'enum': values,
};

Map<String, Object?> _sha256Schema() => const <String, Object?>{
  'type': 'string',
  'pattern': r'^[0-9a-f]{64}$',
};

Map<String, Object?> _boolean() => const <String, Object?>{'type': 'boolean'};

Map<String, Object?> _integer({int? minimum, int? maximum}) =>
    <String, Object?>{
      'type': 'integer',
      'minimum': ?minimum,
      'maximum': ?maximum,
    };

Map<String, Object?> _object() => const <String, Object?>{
  'type': 'object',
  'additionalProperties': true,
};

Map<String, Object?> _flutterLaunchConfigurationSchema() => const {
  'type': 'object',
  'properties': <String, Object?>{
    'dartDefines': <String, Object?>{
      'type': 'array',
      'items': <String, Object?>{'type': 'string', 'minLength': 1},
      'maxItems': 1024,
    },
    'dartDefineFromFiles': <String, Object?>{
      'type': 'array',
      'items': <String, Object?>{'type': 'string', 'minLength': 1},
      'maxItems': 1024,
    },
    'flutterArgs': <String, Object?>{
      'type': 'array',
      'items': <String, Object?>{'type': 'string', 'minLength': 1},
      'maxItems': 1024,
    },
    'flutterCommand': <String, Object?>{
      'type': 'array',
      'items': <String, Object?>{'type': 'string', 'minLength': 1},
      'maxItems': 64,
    },
    'environment': <String, Object?>{
      'type': 'object',
      'additionalProperties': <String, Object?>{'type': 'string'},
      'maxProperties': 1024,
    },
    'enableInteractionRecorder': <String, Object?>{
      'type': 'boolean',
      'default': false,
    },
  },
  'additionalProperties': false,
};

void _only(Map<String, Object?> arguments, Set<String> allowed) {
  final unknown = arguments.keys.toSet().difference(allowed);
  if (unknown.isNotEmpty) {
    throw CockpitMcpError.invalidArguments(
      'Unknown tool arguments.',
      details: <String, Object?>{'arguments': unknown.toList()..sort()},
    );
  }
}

String _requiredString(Map<String, Object?> arguments, String name) {
  final value = arguments[name];
  if (value is! String || value.isEmpty) {
    throw CockpitMcpError.invalidArguments('$name must be a non-empty string.');
  }
  return value;
}

String? _optionalString(Map<String, Object?> arguments, String name) {
  if (!arguments.containsKey(name)) return null;
  return _requiredString(arguments, name);
}

int _requiredInt(Map<String, Object?> arguments, String name) {
  final value = arguments[name];
  if (value is! int) {
    throw CockpitMcpError.invalidArguments('$name must be an integer.');
  }
  return value;
}

int? _optionalInt(Map<String, Object?> arguments, String name) {
  if (!arguments.containsKey(name)) return null;
  return _requiredInt(arguments, name);
}

bool? _optionalBool(Map<String, Object?> arguments, String name) {
  if (!arguments.containsKey(name)) return null;
  final value = arguments[name];
  if (value is! bool) {
    throw CockpitMcpError.invalidArguments('$name must be a boolean.');
  }
  return value;
}

Map<String, Object?> _requiredObject(
  Map<String, Object?> arguments,
  String name,
) {
  final value = arguments[name];
  if (value is! Map<Object?, Object?> ||
      value.keys.any((key) => key is! String)) {
    throw CockpitMcpError.invalidArguments('$name must be an object.');
  }
  return Map<String, Object?>.from(value);
}

Map<String, Object?>? _optionalObject(
  Map<String, Object?> arguments,
  String name,
) {
  if (!arguments.containsKey(name)) return null;
  return _requiredObject(arguments, name);
}

Map<String, Object?> _streamItem(CockpitRunStreamItem item) => switch (item) {
  CockpitRunStreamEvent() => <String, Object?>{
    'type': 'event',
    'event': item.event.toJson(),
  },
  CockpitRunStreamGap() => <String, Object?>{
    'type': 'gap',
    'boundary': item.boundary.toJson(),
  },
  CockpitRunStreamTerminal() => <String, Object?>{
    'type': 'terminal',
    'afterSequence': item.afterSequence,
  },
  CockpitRunStreamDisconnected() => <String, Object?>{
    'type': 'disconnected',
    'afterSequence': item.afterSequence,
  },
};
