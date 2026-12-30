import 'package:cockpit_protocol/cockpit_protocol.dart';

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
        commandType: CockpitCommandType.describeApp,
        snapshotOptions: const CockpitSnapshotOptions(maxTargets: 0),
        capturePolicy: CockpitCapturePolicy.onFailure,
        timeoutMs: timeoutMs,
      ).toJson(),
      'timeoutMs': timeoutMs,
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
