import 'dart:convert';
import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;

import '../application/cockpit_world_capture_service.dart';
import '../foundation/cockpit_ids.dart';
import 'cockpit_mcp_api_resources.dart';
import 'cockpit_mcp_api_tool.dart';
import 'cockpit_mcp_tool.dart';

const _devReadOnly = CockpitMcpToolAnnotations(
  readOnly: true,
  destructive: false,
  idempotent: true,
  longRunning: false,
  requiresSession: true,
  producesBundleEvidence: false,
);

const _devCommandWrite = CockpitMcpToolAnnotations(
  readOnly: false,
  destructive: false,
  idempotent: false,
  longRunning: false,
  requiresSession: true,
  producesBundleEvidence: false,
);

const _devReadCategories = <CockpitMcpFeatureCategory>[
  CockpitMcpFeatureCategory.application,
  CockpitMcpFeatureCategory.inspection,
];

const _devCommandCategories = <CockpitMcpFeatureCategory>[
  CockpitMcpFeatureCategory.application,
  CockpitMcpFeatureCategory.execution,
];

const _snapshotProfiles = <String>[
  'minimal',
  'locate',
  'tree',
  'standard',
  'inspect',
  'evidence',
];

const int _defaultDevTimeoutMs = 30000;
const int _defaultDevCommandTimeoutMs = 300000;
const int _maximumDevTimeoutMs = 300000;

/// First-class interactive development-session MCP tools backed directly by
/// live workspace operations in `CockpitSupervisorOperationCatalog`.
List<CockpitMcpTool> cockpitMcpDevTools(
  CockpitMcpClientProvider client,
) => <CockpitMcpTool>[
  _devSessionTool(
    client: client,
    name: 'dev_inspect',
    description:
        'Inspect live Flutter UI state for one session with optional '
        'snapshot comparison.',
    annotations: _devReadOnly,
    categories: _devReadCategories,
    properties: <String, Object?>{
      'profile': _enum(_snapshotProfiles),
      'snapshotOptions': _object(),
      'compareAgainstSnapshotRef': _string(),
    },
    inputKeys: const <String>{
      'profile',
      'snapshotOptions',
      'compareAgainstSnapshotRef',
    },
    defaultTimeoutMs: _defaultDevTimeoutMs,
    kind: 'ui.inspect',
    buildInput: (sessionId, arguments, _) => <String, Object?>{
      'sessionId': sessionId,
      'profile': ?_optionalString(arguments, 'profile'),
      'snapshotOptions': ?_optionalObject(arguments, 'snapshotOptions'),
      'compareAgainstSnapshotRef': ?_optionalString(
        arguments,
        'compareAgainstSnapshotRef',
      ),
    },
  ),
  _devSessionTool(
    client: client,
    name: 'dev_inspect_style',
    description:
        'Collect a bounded live Flutter style snapshot for one session with '
        'optional selector scoping.',
    annotations: _devReadOnly,
    categories: _devReadCategories,
    properties: <String, Object?>{
      'maxNodes': _integer(minimum: 1, maximum: 500),
      'selector': _string(),
    },
    inputKeys: const <String>{'maxNodes', 'selector'},
    defaultTimeoutMs: _defaultDevTimeoutMs,
    kind: 'ui.inspectStyle',
    buildInput: (sessionId, arguments, _) => <String, Object?>{
      'sessionId': sessionId,
      'maxNodes': ?_optionalInt(arguments, 'maxNodes'),
      'selector': ?_optionalString(arguments, 'selector'),
    },
  ),
  _devSessionTool(
    client: client,
    name: 'dev_describe_app',
    description:
        'Read app-authored state, derived settings, and registered '
        'actions from one session.',
    annotations: _devReadOnly,
    categories: _devReadCategories,
    properties: <String, Object?>{'namespaces': _stringList()},
    inputKeys: const <String>{'namespaces'},
    defaultTimeoutMs: _defaultDevTimeoutMs,
    kind: 'command.run',
    idempotencyKey: (_) => CockpitIdempotencyKey(
      CockpitSecureTokenGenerator().nextResourceId('d'),
    ),
    buildInput: (sessionId, arguments, timeoutMs) {
      final namespaces = _optionalStrings(arguments, 'namespaces');
      return <String, Object?>{
        'sessionId': sessionId,
        'command': CockpitCommand(
          commandId: CockpitSecureTokenGenerator().nextResourceId('d'),
          commandType: CockpitCommandType.describeApp,
          parameters: <String, Object?>{
            if (namespaces != null && namespaces.isNotEmpty)
              'namespaces': namespaces,
          },
          snapshotOptions: const CockpitSnapshotOptions(maxTargets: 0),
          capturePolicy: CockpitCapturePolicy.onFailure,
          timeoutMs: timeoutMs,
        ).toJson(),
        'timeoutMs': timeoutMs,
      };
    },
  ),
  _devSessionTool(
    client: client,
    name: 'dev_network_read',
    description: 'Read a bounded, filterable network activity index.',
    annotations: _devReadOnly,
    categories: _devReadCategories,
    properties: <String, Object?>{
      'id': _string(),
      'before': _string(),
      'includeEntries': _boolean(),
      'onlyFailures': _boolean(),
      'method': _string(),
      'uriContains': _string(),
      'statusCodeAtLeast': _integer(minimum: 100, maximum: 599),
      'maxEntries': _integer(minimum: 1, maximum: 1000),
      'maxEndpointSummaries': _integer(minimum: 1, maximum: 1000),
    },
    inputKeys: const <String>{
      'id',
      'before',
      'includeEntries',
      'onlyFailures',
      'method',
      'uriContains',
      'statusCodeAtLeast',
      'maxEntries',
      'maxEndpointSummaries',
    },
    defaultTimeoutMs: _defaultDevTimeoutMs,
    kind: 'network.read',
    buildInput: (sessionId, arguments, _) => <String, Object?>{
      'sessionId': sessionId,
      'id': ?_optionalString(arguments, 'id'),
      'before': ?_optionalString(arguments, 'before'),
      'includeEntries': ?_optionalBool(arguments, 'includeEntries'),
      'onlyFailures': ?_optionalBool(arguments, 'onlyFailures'),
      'method': ?_optionalString(arguments, 'method'),
      'uriContains': ?_optionalString(arguments, 'uriContains'),
      'statusCodeAtLeast': ?_optionalInt(arguments, 'statusCodeAtLeast'),
      'maxEntries': ?_optionalInt(arguments, 'maxEntries'),
      'maxEndpointSummaries': ?_optionalInt(arguments, 'maxEndpointSummaries'),
    },
  ),
  _devSessionTool(
    client: client,
    name: 'dev_errors_read',
    description: 'Read a bounded list of captured application errors.',
    annotations: _devReadOnly,
    categories: _devReadCategories,
    properties: <String, Object?>{
      'maxErrors': _integer(minimum: 1, maximum: 1000),
    },
    inputKeys: const <String>{'maxErrors'},
    defaultTimeoutMs: _defaultDevTimeoutMs,
    kind: 'errors.read',
    buildInput: (sessionId, arguments, _) => <String, Object?>{
      'sessionId': sessionId,
      'maxErrors': ?_optionalInt(arguments, 'maxErrors'),
    },
  ),
  _devSessionTool(
    client: client,
    name: 'dev_logs_read',
    description: 'Read a bounded tail of application runtime logs.',
    annotations: _devReadOnly,
    categories: _devReadCategories,
    properties: <String, Object?>{
      'maxLines': _integer(minimum: 1, maximum: 5000),
    },
    inputKeys: const <String>{'maxLines'},
    defaultTimeoutMs: _defaultDevTimeoutMs,
    kind: 'logs.read',
    buildInput: (sessionId, arguments, _) => <String, Object?>{
      'sessionId': sessionId,
      'maxLines': ?_optionalInt(arguments, 'maxLines'),
    },
  ),
  _devSessionTool(
    client: client,
    name: 'dev_routes',
    description: 'List app-registered routes and current route state.',
    annotations: _devReadOnly,
    categories: _devReadCategories,
    properties: const <String, Object?>{},
    inputKeys: const <String>{},
    defaultTimeoutMs: _defaultDevTimeoutMs,
    kind: 'command.run',
    idempotencyKey: (_) => CockpitIdempotencyKey(
      CockpitSecureTokenGenerator().nextResourceId('d'),
    ),
    buildInput: (sessionId, _, timeoutMs) => <String, Object?>{
      'sessionId': sessionId,
      'command': CockpitCommand(
        commandId: CockpitSecureTokenGenerator().nextResourceId('d'),
        commandType: CockpitCommandType.describeRoutes,
        snapshotOptions: const CockpitSnapshotOptions(maxTargets: 0),
        capturePolicy: CockpitCapturePolicy.onFailure,
        timeoutMs: timeoutMs,
      ).toJson(),
      'timeoutMs': timeoutMs,
    },
  ),
  _devSessionTool(
    client: client,
    name: 'dev_goto',
    description: 'Navigate a live session to an app-registered route path.',
    annotations: _devCommandWrite,
    categories: _devCommandCategories,
    properties: <String, Object?>{
      'path': _string(),
      'query': <String, Object?>{
        'type': 'object',
        'additionalProperties': const <String, Object?>{'type': 'string'},
      },
      'params': _object(),
      'mode': _enum(const <String>['push', 'replace', 'reset']),
      'idempotencyKey': _string(),
    },
    required: const <String>['path'],
    inputKeys: const <String>{
      'path',
      'query',
      'params',
      'mode',
      'idempotencyKey',
    },
    defaultTimeoutMs: _defaultDevTimeoutMs,
    kind: 'command.run',
    idempotencyKey: (arguments) => CockpitIdempotencyKey(
      _optionalString(arguments, 'idempotencyKey') ??
          CockpitSecureTokenGenerator().nextResourceId('d'),
    ),
    buildInput: (sessionId, arguments, timeoutMs) {
      final path = _requiredString(arguments, 'path');
      final query = _optionalStringMap(arguments, 'query');
      final params = _optionalObject(arguments, 'params');
      final mode = _optionalString(arguments, 'mode');
      return <String, Object?>{
        'sessionId': sessionId,
        'command': CockpitCommand(
          commandId: CockpitSecureTokenGenerator().nextResourceId('d'),
          commandType: CockpitCommandType.navigate,
          parameters: <String, Object?>{
            'path': path,
            'query': ?query,
            'params': ?params,
            'mode': ?mode,
          },
          snapshotOptions: const CockpitSnapshotOptions(maxTargets: 0),
          capturePolicy: CockpitCapturePolicy.onFailure,
          timeoutMs: timeoutMs,
        ).toJson(),
        'timeoutMs': timeoutMs,
      };
    },
  ),
  _devSessionTool(
    client: client,
    name: 'dev_actions',
    description: 'List app-registered control actions and their schemas.',
    annotations: _devReadOnly,
    categories: _devReadCategories,
    properties: const <String, Object?>{},
    inputKeys: const <String>{},
    defaultTimeoutMs: _defaultDevTimeoutMs,
    kind: 'command.run',
    idempotencyKey: (_) => CockpitIdempotencyKey(
      CockpitSecureTokenGenerator().nextResourceId('d'),
    ),
    buildInput: (sessionId, _, timeoutMs) => <String, Object?>{
      'sessionId': sessionId,
      'command': CockpitCommand(
        commandId: CockpitSecureTokenGenerator().nextResourceId('d'),
        commandType: CockpitCommandType.describeActions,
        snapshotOptions: const CockpitSnapshotOptions(maxTargets: 0),
        capturePolicy: CockpitCapturePolicy.onFailure,
        timeoutMs: timeoutMs,
      ).toJson(),
      'timeoutMs': timeoutMs,
    },
  ),
  _devWorldTool(client),
  _devDiagnoseTool(client),
  _devSessionTool(
    client: client,
    name: 'dev_command',
    description:
        'Execute one interactive Cockpit command against a live session.',
    annotations: _devCommandWrite,
    categories: _devCommandCategories,
    properties: <String, Object?>{
      'command': _object(),
      'idempotencyKey': _string(),
      'profile': _enum(_snapshotProfiles),
      'snapshotOptions': _object(),
      'compareAgainstSnapshotRef': _string(),
    },
    required: const <String>['command', 'idempotencyKey'],
    inputKeys: const <String>{
      'command',
      'idempotencyKey',
      'profile',
      'snapshotOptions',
      'compareAgainstSnapshotRef',
    },
    defaultTimeoutMs: _defaultDevCommandTimeoutMs,
    kind: 'command.run',
    idempotencyKey: (arguments) =>
        CockpitIdempotencyKey(_requiredString(arguments, 'idempotencyKey')),
    buildInput: (sessionId, arguments, _) => <String, Object?>{
      'sessionId': sessionId,
      'command': _requiredObject(arguments, 'command'),
      'timeoutMs': ?_optionalInt(arguments, 'timeoutMs'),
      'profile': ?_optionalString(arguments, 'profile'),
      'snapshotOptions': ?_optionalObject(arguments, 'snapshotOptions'),
      'compareAgainstSnapshotRef': ?_optionalString(
        arguments,
        'compareAgainstSnapshotRef',
      ),
    },
  ),
];

CockpitMcpApiTool _devWorldTool(
  CockpitMcpClientProvider client,
) => CockpitMcpApiTool(
  client: client,
  name: 'dev_world',
  description:
      'Inspect, apply, clear, or capture a deterministic cockpit.world/v1 '
      'world for one live development session.',
  toolAnnotations: _devCommandWrite,
  featureCategories: _devCommandCategories,
  inputSchema: _schema(
    properties: <String, Object?>{
      'workspaceId': _string(),
      'sessionId': _string(),
      'action': _enum(const <String>['status', 'apply', 'clear', 'capture']),
      'world': _object(),
      'persist': _boolean(),
      'name': _string(),
      'excludedHosts': _stringList(),
      'excludedPorts': <String, Object?>{
        'type': 'array',
        'maxItems': 64,
        'items': _integer(minimum: 1, maximum: 65535),
      },
      'out': _string(),
      'includeBinary': _boolean(),
      'includeAssets': _boolean(),
      'idempotencyKey': _string(),
      'timeoutMs': _integer(minimum: 1, maximum: _maximumDevTimeoutMs),
    },
    required: const <String>['workspaceId', 'sessionId', 'action'],
  ),
  action: (api, arguments) async {
    _only(arguments, const <String>{
      'workspaceId',
      'sessionId',
      'action',
      'world',
      'persist',
      'name',
      'excludedHosts',
      'excludedPorts',
      'out',
      'includeBinary',
      'includeAssets',
      'idempotencyKey',
      'timeoutMs',
    });
    final workspaceId = _requiredString(arguments, 'workspaceId');
    final sessionId = _requiredString(arguments, 'sessionId');
    final action = _requiredString(arguments, 'action');
    final timeoutMs =
        _optionalInt(arguments, 'timeoutMs') ?? _defaultDevTimeoutMs;
    if (timeoutMs < 1 || timeoutMs > _maximumDevTimeoutMs) {
      throw const FormatException('timeoutMs must be between 1 and 300000.');
    }
    final deadline = DateTime.now().toUtc().add(
      Duration(milliseconds: timeoutMs),
    );
    final world = _optionalObject(arguments, 'world');
    final persist = _optionalBool(arguments, 'persist');
    final name = _optionalString(arguments, 'name');
    final excludedHosts = _optionalStrings(arguments, 'excludedHosts');
    final excludedPorts = _optionalPorts(arguments, 'excludedPorts');
    final out = _optionalString(arguments, 'out');
    final includeBinary = _optionalBool(arguments, 'includeBinary');
    final includeAssets = _optionalBool(arguments, 'includeAssets');
    final hasCaptureOptions =
        name != null ||
        excludedHosts != null ||
        excludedPorts != null ||
        out != null ||
        includeBinary != null ||
        includeAssets != null;

    if (action != 'apply' && world != null) {
      throw const FormatException('world is only allowed for action apply.');
    }
    if (action != 'apply' && action != 'clear' && persist != null) {
      throw const FormatException(
        'persist is only allowed for action apply or clear.',
      );
    }
    if (action != 'capture' && hasCaptureOptions) {
      throw const FormatException(
        'Capture options are only allowed for action capture.',
      );
    }

    CockpitIdempotencyKey key() => CockpitIdempotencyKey(
      _optionalString(arguments, 'idempotencyKey') ??
          CockpitSecureTokenGenerator().nextResourceId('w'),
    );

    switch (action) {
      case 'status':
        return (await api.executeOperation(
          CockpitOperationInvocation(
            kind: 'world.status',
            workspaceId: workspaceId,
            input: <String, Object?>{'sessionId': sessionId},
            deadline: deadline,
          ),
        )).toJson();
      case 'apply':
        if (world == null) {
          throw const FormatException('world is required for action apply.');
        }
        final sanitizedWorld = Map<String, Object?>.of(world);
        for (final reserved in const <String>[
          'sessionId',
          'persist',
          'sourceFile',
        ]) {
          if (sanitizedWorld.containsKey(reserved)) {
            throw FormatException(
              'world must not contain reserved key "$reserved".',
            );
          }
        }
        return (await api.executeOperation(
          CockpitOperationInvocation(
            kind: 'world.apply',
            workspaceId: workspaceId,
            idempotencyKey: key(),
            input: <String, Object?>{
              ...sanitizedWorld,
              'persist': ?persist,
              'sessionId': sessionId,
            },
            deadline: deadline,
          ),
        )).toJson();
      case 'clear':
        return (await api.executeOperation(
          CockpitOperationInvocation(
            kind: 'world.clear',
            workspaceId: workspaceId,
            idempotencyKey: key(),
            input: <String, Object?>{
              'sessionId': sessionId,
              'persist': ?persist,
            },
            deadline: deadline,
          ),
        )).toJson();
      case 'capture':
        if (includeAssets == true && out == null) {
          throw const FormatException(
            'includeAssets: true requires out so asset files are written '
            'alongside the world YAML.',
          );
        }
        String? workspaceRoot;
        if (out != null) {
          final workspaces = await api.workspaces();
          final workspace = workspaces
              .where((item) => item.workspaceId == workspaceId)
              .firstOrNull;
          if (workspace == null) {
            throw FormatException('Workspace "$workspaceId" was not found.');
          }
          workspaceRoot = p.normalize(
            Directory(workspace.canonicalPath).resolveSymbolicLinksSync(),
          );
          _validateConfinedOutputFile(workspaceRoot, out);
        }
        final network = await api.executeOperation(
          CockpitOperationInvocation(
            kind: 'network.read',
            workspaceId: workspaceId,
            input: <String, Object?>{
              'sessionId': sessionId,
              'includeEntries': true,
              'maxEntries': 100,
            },
            deadline: deadline,
          ),
        );
        if (network.lifecycle != CockpitOperationLifecycle.completed ||
            network.outcome != CockpitOperationOutcome.succeeded) {
          return network.toJson();
        }
        final rawEntries = network.output?['entries'];
        final exchanges = <CockpitCapturedHttpExchange>[];
        final bodyFetchErrors = <Map<String, Object?>>[];
        if (rawEntries is List<Object?>) {
          for (final raw in rawEntries) {
            if (raw is! Map<Object?, Object?>) continue;
            final entry = CockpitNetworkEntry.fromJson(
              Map<String, Object?>.from(raw),
            );
            if (entry.protocol != CockpitNetworkProtocol.http) continue;
            final uri = Uri.tryParse(entry.uri);
            if (uri == null) continue;
            var responseBody = entry.responseBodyPreview;
            List<int>? responseBodyBytes;
            var truncated = entry.responseBodyTruncated;
            var isBinary = false;
            final status = entry.statusCode;
            if (entry.world == null &&
                status != null &&
                status >= 200 &&
                status <= 599 &&
                status != 204 &&
                status != 304 &&
                (uri.isScheme('http') || uri.isScheme('https'))) {
              try {
                final bodyOp = await api.executeOperation(
                  CockpitOperationInvocation(
                    kind: 'network.body',
                    workspaceId: workspaceId,
                    idempotencyKey: CockpitIdempotencyKey(
                      CockpitSecureTokenGenerator().nextResourceId('b'),
                    ),
                    input: <String, Object?>{
                      'sessionId': sessionId,
                      'requestId': entry.requestId,
                      'body': 'response',
                    },
                    deadline: deadline,
                  ),
                );
                if (bodyOp.lifecycle == CockpitOperationLifecycle.completed &&
                    bodyOp.outcome == CockpitOperationOutcome.succeeded) {
                  final continuing = bodyOp.output?['continuing'] == true;
                  final ref =
                      ((bodyOp.output?['response']
                                  as Map<Object?, Object?>?)?['artifact']
                              as Map<Object?, Object?>?)?['artifactRef']
                          as Map<Object?, Object?>?;
                  final artifactId = ref?['artifactId'];
                  final artifactName = ref?['name'];
                  final mediaType = ref?['mediaType'];
                  if (continuing) {
                    truncated = true;
                  } else if (artifactId is String &&
                      artifactName is String &&
                      mediaType is String) {
                    final tempDir = await Directory.systemTemp.createTemp(
                      'cockpit-mcp-world-capture-',
                    );
                    try {
                      final destination = File(
                        p.join(tempDir.path, p.basename(artifactName)),
                      );
                      final receipt = await api
                          .downloadDevelopmentArtifactToFile(
                            workspaceId: workspaceId,
                            sessionId: sessionId,
                            artifactId: artifactId,
                            mediaType: mediaType,
                            destination: destination,
                          );
                      final bytes = await receipt.file.readAsBytes();
                      try {
                        final decoded = utf8.decode(
                          bytes,
                          allowMalformed: false,
                        );
                        isBinary = decoded.contains('\u0000');
                        responseBody = decoded;
                        responseBodyBytes = isBinary ? bytes : null;
                      } on FormatException {
                        responseBody = null;
                        responseBodyBytes = bytes;
                        isBinary = true;
                      }
                      truncated = false;
                    } finally {
                      if (await tempDir.exists()) {
                        await tempDir.delete(recursive: true);
                      }
                    }
                  }
                } else {
                  final failure = bodyOp.failure?.primary;
                  bodyFetchErrors.add(<String, Object?>{
                    'requestId': entry.requestId,
                    'uri': entry.uri,
                    'error': failure == null
                        ? 'network.body did not complete '
                              '(${bodyOp.outcome?.name ?? bodyOp.lifecycle.name}).'
                        : '${failure.code}: ${failure.message}',
                  });
                }
              } on Object catch (error) {
                bodyFetchErrors.add(<String, Object?>{
                  'requestId': entry.requestId,
                  'uri': entry.uri,
                  'error': '$error',
                });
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
        final captured = cockpitBuildCapturedWorld(
          worldName: name ?? 'captured-$sessionId',
          exchanges: exchanges,
          excludedHosts: excludedHosts?.toSet() ?? const <String>{},
          excludedPorts: excludedPorts?.toSet() ?? const <int>{},
          includeBinary: includeBinary ?? false,
          includeAssets: includeAssets ?? false,
        );
        if (out != null && workspaceRoot != null) {
          final outFile = _validateConfinedOutputFile(workspaceRoot, out);
          final outDir = p.dirname(outFile.path);
          final assetTargets = <(File, List<int>)>[
            for (final asset in captured.assets)
              (
                _validateConfinedOutputFile(outDir, asset.relativePath),
                asset.bytes,
              ),
          ];
          await outFile.parent.create(recursive: true);
          _verifyParentWithinRoot(workspaceRoot, outFile.parent);
          await outFile.writeAsString(captured.yaml, flush: true);
          for (final (assetFile, bytes) in assetTargets) {
            await assetFile.parent.create(recursive: true);
            _verifyParentWithinRoot(outDir, assetFile.parent);
            await assetFile.writeAsBytes(bytes, flush: true);
          }
        }
        return <String, Object?>{
          'world': captured.world.world,
          'ruleCount': captured.world.http.length,
          'includedExchangeCount': captured.includedExchangeCount,
          'skippedCount': captured.skipped.length,
          'out': ?out,
          if (captured.skipped.isNotEmpty)
            'skipped': captured.skipped
                .map((item) => item.toJson())
                .toList(growable: false),
          if (captured.assets.isNotEmpty)
            'assets': <Object?>[
              for (final asset in captured.assets)
                <String, Object?>{
                  'relativePath': asset.relativePath,
                  'contentType': asset.contentType,
                  'sizeBytes': asset.bytes.length,
                },
            ],
          if (bodyFetchErrors.isNotEmpty) 'bodyFetchErrors': bodyFetchErrors,
          'yaml': captured.yaml,
        };
      default:
        throw FormatException('Unsupported dev_world action "$action".');
    }
  },
);

CockpitMcpApiTool _devDiagnoseTool(CockpitMcpClientProvider client) =>
    CockpitMcpApiTool(
      client: client,
      name: 'dev_diagnose',
      description:
          'Collect bounded Flutter session status, UI, error, log, and '
          'network diagnostics in one call.',
      toolAnnotations: _devReadOnly,
      featureCategories: _devReadCategories,
      inputSchema: _schema(
        properties: <String, Object?>{
          'workspaceId': _string(),
          'sessionId': _string(),
          'maxErrors': _integer(minimum: 1, maximum: 1000),
          'maxLines': _integer(minimum: 1, maximum: 5000),
          'maxNetworkEntries': _integer(minimum: 1, maximum: 1000),
          'timeoutMs': _integer(minimum: 1, maximum: _maximumDevTimeoutMs),
        },
        required: const <String>['workspaceId', 'sessionId'],
      ),
      action: (api, arguments) async {
        _only(arguments, const <String>{
          'workspaceId',
          'sessionId',
          'maxErrors',
          'maxLines',
          'maxNetworkEntries',
          'timeoutMs',
        });
        final workspaceId = _requiredString(arguments, 'workspaceId');
        final sessionId = _requiredString(arguments, 'sessionId');
        final maxErrors = _optionalInt(arguments, 'maxErrors') ?? 20;
        final maxLines = _optionalInt(arguments, 'maxLines') ?? 50;
        final maxNetworkEntries =
            _optionalInt(arguments, 'maxNetworkEntries') ?? 20;
        final timeoutMs =
            _optionalInt(arguments, 'timeoutMs') ?? _defaultDevTimeoutMs;
        if (timeoutMs < 1 || timeoutMs > _maximumDevTimeoutMs) {
          throw const FormatException(
            'timeoutMs must be between 1 and 300000.',
          );
        }
        final deadline = DateTime.now().toUtc().add(
          Duration(milliseconds: timeoutMs),
        );

        Future<Map<String, Object?>> probe(
          String kind,
          Map<String, Object?> extra,
        ) async {
          try {
            final result = await api.executeOperation(
              CockpitOperationInvocation(
                kind: kind,
                workspaceId: workspaceId,
                input: <String, Object?>{'sessionId': sessionId, ...extra},
                deadline: deadline,
              ),
            );
            if (result.lifecycle == CockpitOperationLifecycle.completed &&
                result.outcome == CockpitOperationOutcome.succeeded) {
              return result.output ?? const <String, Object?>{};
            }
            return <String, Object?>{
              'available': false,
              'outcome': result.outcome?.name ?? result.lifecycle.name,
              if (result.failure != null) 'error': result.failure!.toJson(),
            };
          } on Object catch (error) {
            return <String, Object?>{'available': false, 'error': '$error'};
          }
        }

        final results = await Future.wait<Map<String, Object?>>(
          <Future<Map<String, Object?>>>[
            probe('session.development.get', const <String, Object?>{}),
            probe('ui.inspect', const <String, Object?>{'profile': 'standard'}),
            probe('errors.read', <String, Object?>{'maxErrors': maxErrors}),
            probe('logs.read', <String, Object?>{'maxLines': maxLines}),
            probe('network.read', <String, Object?>{
              'includeEntries': false,
              'maxEntries': maxNetworkEntries,
            }),
          ],
        );
        return <String, Object?>{
          'status': results[0],
          'ui': results[1],
          'errors': results[2],
          'logs': results[3],
          'network': results[4],
        };
      },
    );

CockpitMcpApiTool _devSessionTool({
  required CockpitMcpClientProvider client,
  required String name,
  required String description,
  required CockpitMcpToolAnnotations annotations,
  required List<CockpitMcpFeatureCategory> categories,
  required Map<String, Object?> properties,
  required Set<String> inputKeys,
  required int defaultTimeoutMs,
  required String kind,
  required Map<String, Object?> Function(
    String sessionId,
    Map<String, Object?> arguments,
    int timeoutMs,
  )
  buildInput,
  List<String> required = const <String>[],
  CockpitIdempotencyKey Function(Map<String, Object?> arguments)?
  idempotencyKey,
}) => CockpitMcpApiTool(
  client: client,
  name: name,
  description: description,
  toolAnnotations: annotations,
  featureCategories: categories,
  inputSchema: _schema(
    properties: <String, Object?>{
      'workspaceId': _string(),
      'sessionId': _string(),
      ...properties,
      'timeoutMs': _integer(minimum: 1, maximum: _maximumDevTimeoutMs),
    },
    required: <String>['workspaceId', 'sessionId', ...required],
  ),
  action: (api, arguments) async {
    _only(arguments, <String>{
      'workspaceId',
      'sessionId',
      'timeoutMs',
      ...inputKeys,
    });
    final workspaceId = _requiredString(arguments, 'workspaceId');
    final sessionId = _requiredString(arguments, 'sessionId');
    final timeoutMs = _optionalInt(arguments, 'timeoutMs') ?? defaultTimeoutMs;
    if (timeoutMs < 1 || timeoutMs > _maximumDevTimeoutMs) {
      throw const FormatException('timeoutMs must be between 1 and 300000.');
    }
    return (await api.executeOperation(
      CockpitOperationInvocation(
        kind: kind,
        workspaceId: workspaceId,
        idempotencyKey: idempotencyKey?.call(arguments),
        input: buildInput(sessionId, arguments, timeoutMs),
        deadline: DateTime.now().toUtc().add(Duration(milliseconds: timeoutMs)),
      ),
    )).toJson();
  },
);

Map<String, Object?> _schema({
  required Map<String, Object?> properties,
  required List<String> required,
}) => <String, Object?>{
  r'$schema': 'https://json-schema.org/draft/2020-12/schema',
  'type': 'object',
  'properties': properties,
  'required': required,
  'additionalProperties': false,
};

Map<String, Object?> _string() => const <String, Object?>{
  'type': 'string',
  'minLength': 1,
};

Map<String, Object?> _boolean() => const <String, Object?>{'type': 'boolean'};

Map<String, Object?> _object() => const <String, Object?>{'type': 'object'};

Map<String, Object?> _stringList({int maximum = 128}) => <String, Object?>{
  'type': 'array',
  'maxItems': maximum,
  'items': _string(),
};

Map<String, Object?> _enum(List<String> values) => <String, Object?>{
  'type': 'string',
  'enum': values,
};

Map<String, Object?> _integer({required int minimum, required int maximum}) =>
    <String, Object?>{
      'type': 'integer',
      'minimum': minimum,
      'maximum': maximum,
    };

void _only(Map<String, Object?> arguments, Set<String> allowed) {
  final unknown = arguments.keys.where((key) => !allowed.contains(key));
  if (unknown.isNotEmpty) {
    throw FormatException('Unknown tool argument ${unknown.first}.');
  }
}

String _requiredString(Map<String, Object?> arguments, String key) {
  final value = arguments[key];
  if (value is String && value.trim().isNotEmpty) return value;
  throw FormatException('$key is required.');
}

String? _optionalString(Map<String, Object?> arguments, String key) {
  final value = arguments[key];
  if (value == null) return null;
  if (value is String && value.trim().isNotEmpty) return value;
  throw FormatException('$key must be a non-empty string.');
}

int? _optionalInt(Map<String, Object?> arguments, String key) {
  final value = arguments[key];
  if (value == null) return null;
  if (value is int) return value;
  throw FormatException('$key must be an integer.');
}

bool? _optionalBool(Map<String, Object?> arguments, String key) {
  final value = arguments[key];
  if (value == null) return null;
  if (value is bool) return value;
  throw FormatException('$key must be a boolean.');
}

Map<String, Object?> _requiredObject(
  Map<String, Object?> arguments,
  String key,
) {
  final value = arguments[key];
  if (value is Map<Object?, Object?>) return Map<String, Object?>.from(value);
  throw FormatException('$key must be an object.');
}

Map<String, Object?>? _optionalObject(
  Map<String, Object?> arguments,
  String key,
) {
  if (arguments[key] == null) return null;
  return _requiredObject(arguments, key);
}

List<String>? _optionalStrings(Map<String, Object?> arguments, String key) {
  final value = arguments[key];
  if (value == null) return null;
  if (value is! List<Object?> ||
      value.any((item) => item is! String || item.trim().isEmpty)) {
    throw FormatException('$key must be a list of non-empty strings.');
  }
  return value.cast<String>().toList(growable: false);
}

List<int>? _optionalPorts(Map<String, Object?> arguments, String key) {
  final value = arguments[key];
  if (value == null) return null;
  if (value is! List<Object?> ||
      value.any((item) => item is! int || item < 1 || item > 65535)) {
    throw FormatException('$key must be a list of valid TCP port integers.');
  }
  return value.cast<int>().toList(growable: false);
}

Map<String, String>? _optionalStringMap(
  Map<String, Object?> arguments,
  String key,
) {
  final raw = _optionalObject(arguments, key);
  if (raw == null) return null;
  final map = <String, String>{};
  for (final entry in raw.entries) {
    final value = entry.value;
    if (value is! String) {
      throw FormatException('$key.${entry.key} must be a string.');
    }
    map[entry.key] = value;
  }
  return map;
}

final RegExp _windowsDrivePrefix = RegExp(r'^[A-Za-z]:');
final RegExp _outputControlCharPattern = RegExp(r'[\x00-\x1f\x7f]');

File _validateConfinedOutputFile(String canonicalRoot, String relativePath) {
  if (relativePath.trim().isEmpty || relativePath.length > 4096) {
    throw const FormatException(
      'Expected a bounded non-empty workspace-relative output path.',
    );
  }
  if (_outputControlCharPattern.hasMatch(relativePath)) {
    throw FormatException(
      'Output path contains control characters: "$relativePath".',
    );
  }
  final segments = relativePath.split('/');
  if (relativePath.startsWith('/') ||
      _windowsDrivePrefix.hasMatch(relativePath) ||
      relativePath.contains(r'\') ||
      segments.any(
        (segment) => segment.isEmpty || segment == '.' || segment == '..',
      )) {
    throw FormatException(
      'Output path must be confined inside the workspace: "$relativePath".',
    );
  }
  var current = canonicalRoot;
  for (var i = 0; i < segments.length - 1; i += 1) {
    current = p.join(current, segments[i]);
    final type = FileSystemEntity.typeSync(current, followLinks: false);
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.directory) {
      throw FormatException(
        'Output path "$relativePath" traverses a non-directory or symlink.',
      );
    }
  }
  final target = p.join(current, segments.last);
  final targetType = FileSystemEntity.typeSync(target, followLinks: false);
  if (targetType != FileSystemEntityType.notFound &&
      targetType != FileSystemEntityType.file) {
    throw FormatException(
      'Output path "$relativePath" must target a regular file.',
    );
  }
  return File(target);
}

void _verifyParentWithinRoot(String canonicalRoot, Directory parent) {
  final resolved = p.normalize(parent.resolveSymbolicLinksSync());
  if (!p.equals(canonicalRoot, resolved) &&
      !p.isWithin(canonicalRoot, resolved)) {
    throw FormatException(
      'Output directory escapes workspace root: "$resolved".',
    );
  }
}
