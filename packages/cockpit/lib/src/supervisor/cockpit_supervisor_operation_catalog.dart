import 'package:cockpit_protocol/cockpit_protocol.dart'
    hide CockpitOperationContract;

import '../operations/cockpit_operation_contract.dart';
import '../system_control/cockpit_system_control_profile.dart';

part 'cockpit_supervisor_operation_request_schemas.dart';
part 'cockpit_supervisor_operation_response_schemas.dart';

final class CockpitSupervisorOperationMetadata {
  const CockpitSupervisorOperationMetadata({required this.contract});

  final CockpitOperationContract contract;

  CockpitOperationDescriptor get descriptor => contract.toDescriptor();

  bool get requiresExplicitAuthorization =>
      contract.requiresExplicitAuthorization;
}

final class CockpitSupervisorOperationCatalog {
  CockpitSupervisorOperationCatalog._();

  static final CockpitOperationRegistry registry = _buildRegistry();

  static final Map<String, CockpitSupervisorOperationMetadata> _metadata =
      Map<String, CockpitSupervisorOperationMetadata>.unmodifiable({
        for (final contract in registry.allContracts)
          contract.kind: CockpitSupervisorOperationMetadata(contract: contract),
      });

  static List<CockpitOperationDescriptor> get supervisorOperations =>
      registry.supervisorDescriptors;

  static List<CockpitOperationDescriptor> get workspaceOperations =>
      registry.workspaceDescriptors;

  static List<CockpitOperationDescriptor> get allOperations =>
      registry.allDescriptors;

  static CockpitOperationInputPolicy inputPolicyFor(String kind) =>
      registry.inputPolicyFor(kind);

  static CockpitSupervisorOperationMetadata require(String kind) {
    final metadata = _metadata[kind];
    if (metadata == null) {
      throw CockpitApiException(
        CockpitApiError(
          code: CockpitErrorCode.unsupportedOperation,
          category: CockpitErrorCategory.unsupported,
          message: 'Operation $kind is not supported.',
          retryable: false,
          responsibleLayer: CockpitResponsibleLayer.supervisor,
        ),
      );
    }
    return metadata;
  }

  static List<CockpitOperationDescriptor> workspaceDescriptors(
    Iterable<String> kinds,
  ) => kinds
      .map((kind) {
        final descriptor = require(kind).descriptor;
        if (descriptor.scope != CockpitOperationScope.workspace) {
          throw StateError('Worker advertised non-workspace operation $kind.');
        }
        return descriptor;
      })
      .toList(growable: false);

  static CockpitOperationRegistry _buildRegistry() {
    final contracts = _contracts();
    final built = CockpitOperationRegistry(contracts: contracts);
    _assertSchemaMapBijection(built, _requestSchemas, 'request');
    _assertSchemaMapBijection(built, _responseSchemas, 'response');
    return built;
  }

  static void _assertSchemaMapBijection(
    CockpitOperationRegistry built,
    Map<String, Map<String, Object?>> schemas,
    String role,
  ) {
    final expected = built.allContracts.map((c) => c.kind).toSet();
    final actual = schemas.keys.toSet();
    final orphans = actual.difference(expected).toList()..sort();
    final missing = expected.difference(actual).toList()..sort();
    if (orphans.isNotEmpty || missing.isNotEmpty) {
      throw StateError(
        'Operation $role schema mismatch: '
        'missing=[${missing.join(', ')}] orphans=[${orphans.join(', ')}].',
      );
    }
  }
}

const Set<String> _remoteSystemActionPathKeys = <String>{
  'deviceSourcePath',
  'deviceDestinationPath',
  'containerSourcePath',
  'containerDestinationPath',
};

const Set<String> _flutterLaunchPathKeys = <String>{'dartDefineFromFiles'};
const Set<String> _logicalUiPathKeys = <String>{'path'};

const CockpitOperationInputPolicy _launchInputPolicy =
    CockpitOperationInputPolicy(allowedHostPathKeys: _flutterLaunchPathKeys);
const CockpitOperationInputPolicy _logicalUiInputPolicy =
    CockpitOperationInputPolicy(allowedHostPathKeys: _logicalUiPathKeys);
const CockpitOperationInputPolicy _systemActionInputPolicy =
    CockpitOperationInputPolicy(
      allowedHostPathKeys: _remoteSystemActionPathKeys,
    );

List<CockpitOperationContract> _contracts() => <CockpitOperationContract>[
  _read(
    'target.discover',
    CockpitOperationScope.supervisor,
    title: 'Discover targets',
    description: 'Discover host, simulator, emulator, and device targets.',
    defaultTimeout: const Duration(minutes: 2),
    maximumTimeout: const Duration(minutes: 10),
  ),
  _read(
    'lease.list',
    CockpitOperationScope.supervisor,
    title: 'List leases',
    description: 'List the newest resource leases with bounded pagination.',
  ),
  _destructive(
    'lease.recover',
    CockpitOperationScope.supervisor,
    title: 'Recover lease',
    description: 'Verify and recover one stale or quarantined lease.',
    effects: const <CockpitSafetyEffect>{CockpitSafetyEffect.reset},
  ),
  _read(
    'system.capabilities',
    CockpitOperationScope.supervisor,
    title: 'Inspect system capabilities',
    description: 'Describe native control available for one platform target.',
  ),
  _read(
    'system.diagnostics',
    CockpitOperationScope.supervisor,
    title: 'Read system diagnostics',
    description: 'Read bounded Supervisor health and resource diagnostics.',
  ),
  _mutation(
    'project.create',
    CockpitOperationScope.root,
    title: 'Create project',
    description: 'Create a production Dart CLI or Flutter application.',
    defaultTimeout: const Duration(minutes: 10),
    maximumTimeout: const Duration(minutes: 30),
    effects: const <CockpitSafetyEffect>{
      CockpitSafetyEffect.shell,
      CockpitSafetyEffect.externalSideEffect,
    },
  ),
  _read(
    'package.search',
    CockpitOperationScope.root,
    title: 'Search packages',
    description: 'Search pub.dev packages with bounded result metadata.',
  ),
  _mutation(
    'document.index',
    CockpitOperationScope.workspace,
    title: 'Index documents',
    description: 'Refresh the workspace document index with optional filters.',
    resourcePlan: CockpitOperationResourcePlan.workspaceMutation,
    defaultTimeout: const Duration(minutes: 5),
    maximumTimeout: const Duration(minutes: 15),
  ),
  _read(
    'document.list',
    CockpitOperationScope.workspace,
    title: 'List documents',
    description: 'List indexed workspace documents with bounded pagination.',
  ),
  _read(
    'case.validate',
    CockpitOperationScope.workspace,
    title: 'Validate case',
    description: 'Validate one inline Cockpit case without running it.',
  ),
  _job(
    'case.run',
    CockpitOperationScope.workspace,
    title: 'Run case',
    description: 'Submit one indexed or inline case as a durable run.',
    defaultTimeout: const Duration(minutes: 30),
    maximumTimeout: const Duration(hours: 6),
  ),
  _job(
    'suite.run',
    CockpitOperationScope.workspace,
    title: 'Run suite',
    description: 'Submit one indexed or inline suite as a durable run.',
    defaultTimeout: const Duration(hours: 2),
    maximumTimeout: const Duration(hours: 24),
  ),
  _read(
    'analyze.files',
    CockpitOperationScope.workspace,
    title: 'Analyze files',
    description:
        'Analyze selected indexed Dart files with bounded diagnostics.',
    defaultTimeout: const Duration(minutes: 5),
    maximumTimeout: const Duration(minutes: 30),
  ),
  _read(
    'analyze.workspace',
    CockpitOperationScope.workspace,
    title: 'Analyze workspace',
    description: 'Run static analysis for the registered workspace.',
    defaultTimeout: const Duration(minutes: 10),
    maximumTimeout: const Duration(hours: 1),
  ),
  _mutation(
    'fix.workspace',
    CockpitOperationScope.workspace,
    title: 'Apply Dart fixes',
    description: 'Apply safe Dart fixes across the registered workspace.',
    resourcePlan: CockpitOperationResourcePlan.workspaceMutation,
    defaultTimeout: const Duration(minutes: 10),
    maximumTimeout: const Duration(minutes: 30),
  ),
  _mutation(
    'format.workspace',
    CockpitOperationScope.workspace,
    title: 'Format workspace',
    description: 'Format the workspace or selected indexed documents.',
    resourcePlan: CockpitOperationResourcePlan.workspaceMutation,
    defaultTimeout: const Duration(minutes: 10),
    maximumTimeout: const Duration(minutes: 30),
  ),
  _mutation(
    'test.workspace',
    CockpitOperationScope.workspace,
    title: 'Test workspace',
    description: 'Run bounded Dart or Flutter tests for selected paths.',
    resourcePlan: CockpitOperationResourcePlan.workspaceMutation,
    defaultTimeout: const Duration(minutes: 30),
    maximumTimeout: const Duration(hours: 4),
  ),
  _mutation(
    'package.pub',
    CockpitOperationScope.workspace,
    title: 'Run Pub command',
    description: 'Run an allowed dependency-management command through Pub.',
    resourcePlan: CockpitOperationResourcePlan.workspaceMutation,
    defaultTimeout: const Duration(minutes: 30),
    maximumTimeout: const Duration(hours: 2),
    effects: const <CockpitSafetyEffect>{
      CockpitSafetyEffect.externalSideEffect,
    },
  ),
  _read(
    'lsp.request',
    CockpitOperationScope.workspace,
    title: 'Query language server',
    description: 'Run one bounded Dart language-server query.',
  ),
  _read(
    'package.uris.read',
    CockpitOperationScope.workspace,
    title: 'Read package URI',
    description: 'Read bounded text or archive metadata for a package URI.',
  ),
  _read(
    'package.uris.grep',
    CockpitOperationScope.workspace,
    title: 'Search package URIs',
    description: 'Search dependency sources without unrelated file scans.',
  ),
  _read(
    'app.list',
    CockpitOperationScope.workspace,
    title: 'List applications',
    description: 'List applications owned by the current workspace.',
  ),
  _read(
    'app.get',
    CockpitOperationScope.workspace,
    title: 'Inspect application',
    description: 'Read one application and its current live Flutter state.',
  ),
  _read(
    'target.list',
    CockpitOperationScope.workspace,
    title: 'List workspace targets',
    description: 'List registered targets isolated to the current workspace.',
  ),
  _read(
    'target.get',
    CockpitOperationScope.workspace,
    title: 'Get target',
    description: 'Read one registered target without launching it.',
  ),
  _read(
    'target.inspect',
    CockpitOperationScope.workspace,
    title: 'Inspect target',
    description: 'Read live target capabilities, surface, and selected state.',
  ),
  _mutation(
    'target.register',
    CockpitOperationScope.workspace,
    title: 'Register target',
    description:
        'Register a Flutter, native, browser, device, or system target.',
    resourcePlan: CockpitOperationResourcePlan.workspaceMutation,
    defaultTimeout: const Duration(minutes: 5),
    maximumTimeout: const Duration(minutes: 15),
    effects: const <CockpitSafetyEffect>{
      CockpitSafetyEffect.externalSideEffect,
    },
  ),
  _mutation(
    'app.launch',
    CockpitOperationScope.workspace,
    title: 'Launch application',
    description: 'Launch one registered target as a managed application.',
    resourcePlan: CockpitOperationResourcePlan.device,
    inputPolicy: _launchInputPolicy,
    defaultTimeout: const Duration(minutes: 10),
    maximumTimeout: const Duration(minutes: 31),
    effects: const <CockpitSafetyEffect>{
      CockpitSafetyEffect.externalSideEffect,
    },
  ),
  _mutation(
    'target.launch',
    CockpitOperationScope.workspace,
    title: 'Launch target',
    description: 'Launch one target in the requested execution mode.',
    resourcePlan: CockpitOperationResourcePlan.device,
    inputPolicy: _launchInputPolicy,
    defaultTimeout: const Duration(minutes: 10),
    maximumTimeout: const Duration(minutes: 31),
    effects: const <CockpitSafetyEffect>{
      CockpitSafetyEffect.externalSideEffect,
    },
  ),
  _destructive(
    'app.stop',
    CockpitOperationScope.workspace,
    title: 'Stop application',
    description: 'Stop exactly one managed application by application ID.',
    resourcePlan: CockpitOperationResourcePlan.session,
    effects: const <CockpitSafetyEffect>{
      CockpitSafetyEffect.externalSideEffect,
    },
  ),
  _mutation(
    'session.remote.launch',
    CockpitOperationScope.workspace,
    title: 'Launch remote session',
    description: 'Launch a Flutter bridge session for one registered target.',
    resourcePlan: CockpitOperationResourcePlan.device,
    inputPolicy: _launchInputPolicy,
    defaultTimeout: const Duration(minutes: 10),
    maximumTimeout: const Duration(minutes: 31),
    effects: const <CockpitSafetyEffect>{
      CockpitSafetyEffect.externalSideEffect,
    },
  ),
  _read(
    'session.remote.get',
    CockpitOperationScope.workspace,
    title: 'Get remote session',
    description: 'Read one remote session identity and connection state.',
  ),
  _read(
    'session.remote.status',
    CockpitOperationScope.workspace,
    title: 'Read remote status',
    description: 'Read live bridge status with an optional bounded snapshot.',
  ),
  _read(
    'snapshot.remote.read',
    CockpitOperationScope.workspace,
    title: 'Read remote snapshot',
    description: 'Read and optionally compare one bounded Flutter snapshot.',
  ),
  _mutation(
    'snapshot.remote.collect',
    CockpitOperationScope.workspace,
    title: 'Collect remote snapshot',
    description: 'Collect a protocol snapshot and artifact references.',
    resourcePlan: CockpitOperationResourcePlan.capture,
    effects: const <CockpitSafetyEffect>{CockpitSafetyEffect.capture},
  ),
  _mutation(
    'command.remote.execute',
    CockpitOperationScope.workspace,
    title: 'Execute remote command',
    description: 'Execute one typed Flutter command through a remote session.',
    resourcePlan: CockpitOperationResourcePlan.session,
    effects: const <CockpitSafetyEffect>{
      CockpitSafetyEffect.externalSideEffect,
    },
  ),
  _mutation(
    'command.remote.batch',
    CockpitOperationScope.workspace,
    title: 'Execute remote batch',
    description: 'Execute an ordered batch of typed Flutter commands.',
    resourcePlan: CockpitOperationResourcePlan.session,
    effects: const <CockpitSafetyEffect>{
      CockpitSafetyEffect.externalSideEffect,
    },
  ),
  _mutation(
    'ui.remote.waitIdle',
    CockpitOperationScope.workspace,
    title: 'Wait for remote UI',
    description:
        'Wait for Flutter UI quiet, optionally including network idle.',
    resourcePlan: CockpitOperationResourcePlan.session,
    defaultTimeout: const Duration(seconds: 30),
    maximumTimeout: const Duration(minutes: 5),
  ),
  _mutation(
    'session.development.launch',
    CockpitOperationScope.workspace,
    title: 'Launch development session',
    description:
        'Launch a resident Flutter development session for one target.',
    resourcePlan: CockpitOperationResourcePlan.device,
    inputPolicy: _launchInputPolicy,
    defaultTimeout: const Duration(minutes: 10),
    maximumTimeout: const Duration(minutes: 31),
    effects: const <CockpitSafetyEffect>{
      CockpitSafetyEffect.externalSideEffect,
    },
  ),
  _read(
    'session.development.get',
    CockpitOperationScope.workspace,
    title: 'Get development session',
    description: 'Read one development session and its launch identity.',
  ),
  _mutation(
    'session.development.reload',
    CockpitOperationScope.workspace,
    title: 'Reload development session',
    description: 'Hot reload or hot restart exactly one development session.',
    resourcePlan: CockpitOperationResourcePlan.session,
    effects: const <CockpitSafetyEffect>{
      CockpitSafetyEffect.externalSideEffect,
    },
  ),
  _destructive(
    'session.development.stop',
    CockpitOperationScope.workspace,
    title: 'Stop development session',
    description: 'Stop exactly one managed Flutter development session.',
    resourcePlan: CockpitOperationResourcePlan.session,
    effects: const <CockpitSafetyEffect>{
      CockpitSafetyEffect.externalSideEffect,
    },
  ),
  _mutation(
    'development.probe.collect',
    CockpitOperationScope.workspace,
    title: 'Collect development probe',
    description: 'Capture bounded UI, runtime, log, and network state.',
    resourcePlan: CockpitOperationResourcePlan.session,
    effects: const <CockpitSafetyEffect>{CockpitSafetyEffect.capture},
  ),
  _read(
    'development.probe.compare',
    CockpitOperationScope.workspace,
    title: 'Compare development probes',
    description: 'Compare two retained probes from the same session.',
  ),
  _read(
    'ui.inspect',
    CockpitOperationScope.workspace,
    title: 'Inspect UI',
    description: 'Inspect Flutter UI with optional snapshot comparison.',
  ),
  _read(
    'ui.inspectStyle',
    CockpitOperationScope.workspace,
    title: 'Inspect UI style',
    description:
        'Collect a bounded live Flutter style snapshot with optional selector scoping.',
  ),
  _read(
    'surface.inspect',
    CockpitOperationScope.workspace,
    title: 'Inspect surface',
    description:
        'Inspect the current route, viewport, overlays, and visible UI.',
  ),
  _read(
    'logs.read',
    CockpitOperationScope.workspace,
    title: 'Read application logs',
    description: 'Read a bounded tail of application runtime logs.',
  ),
  _read(
    'network.read',
    CockpitOperationScope.workspace,
    title: 'Read network index',
    description: 'Read a bounded, filterable network activity index.',
  ),
  _mutation(
    'network.body',
    CockpitOperationScope.workspace,
    title: 'Export network body',
    description:
        'Export selected request or response bodies to artifact files.',
    resourcePlan: CockpitOperationResourcePlan.capture,
    effects: const <CockpitSafetyEffect>{CockpitSafetyEffect.capture},
  ),
  _read(
    'errors.read',
    CockpitOperationScope.workspace,
    title: 'Read runtime errors',
    description: 'Read a bounded list of captured application errors.',
  ),
  _read(
    'session.logs.read',
    CockpitOperationScope.workspace,
    title: 'Read session logs',
    description: 'Read a bounded log tail for one exact session.',
  ),
  _mutation(
    'evidence.screenshot.capture',
    CockpitOperationScope.workspace,
    title: 'Capture screenshot evidence',
    description:
        'Capture current UI using the requested source policy; an unspecified profile uses the platform default chain with signal-aware fallback, while explicit profiles force the requested chain.',
    resourcePlan: CockpitOperationResourcePlan.capture,
    effects: const <CockpitSafetyEffect>{CockpitSafetyEffect.capture},
  ),
  _mutation(
    'command.run',
    CockpitOperationScope.workspace,
    title: 'Run interactive command',
    description: 'Execute one command with compact AI-oriented output.',
    resourcePlan: CockpitOperationResourcePlan.session,
    inputPolicy: _logicalUiInputPolicy,
    defaultTimeout: const Duration(minutes: 5),
    maximumTimeout: const Duration(minutes: 30),
    effects: const <CockpitSafetyEffect>{
      CockpitSafetyEffect.externalSideEffect,
    },
  ),
  _mutation(
    'command.batch',
    CockpitOperationScope.workspace,
    title: 'Run interactive batch',
    description: 'Execute a command batch with recording and final snapshot.',
    resourcePlan: CockpitOperationResourcePlan.session,
    inputPolicy: _logicalUiInputPolicy,
    defaultTimeout: const Duration(minutes: 5),
    maximumTimeout: const Duration(minutes: 30),
    effects: const <CockpitSafetyEffect>{
      CockpitSafetyEffect.externalSideEffect,
    },
  ),
  _destructive(
    'shell.run',
    CockpitOperationScope.workspace,
    title: 'Run shell command',
    description: 'Run one argv-safe process inside the workspace boundary.',
    resourcePlan: CockpitOperationResourcePlan.workspaceMutation,
    defaultTimeout: const Duration(minutes: 5),
    maximumTimeout: const Duration(minutes: 30),
    effects: const <CockpitSafetyEffect>{CockpitSafetyEffect.shell},
  ),
  _destructive(
    'system.action',
    CockpitOperationScope.workspace,
    title: 'Run system action',
    description: 'Run one native action for an exact session or target.',
    resourcePlan: CockpitOperationResourcePlan.device,
    inputPolicy: _systemActionInputPolicy,
    effects: const <CockpitSafetyEffect>{
      CockpitSafetyEffect.system,
      CockpitSafetyEffect.reset,
      CockpitSafetyEffect.permission,
      CockpitSafetyEffect.capture,
      CockpitSafetyEffect.recording,
    },
  ),
  _mutation(
    'app.reload',
    CockpitOperationScope.workspace,
    title: 'Reload application',
    description: 'Hot reload the application bound to one exact session.',
    resourcePlan: CockpitOperationResourcePlan.session,
    effects: const <CockpitSafetyEffect>{
      CockpitSafetyEffect.externalSideEffect,
    },
  ),
  _mutation(
    'app.restart',
    CockpitOperationScope.workspace,
    title: 'Restart application',
    description: 'Hot restart the application bound to one exact session.',
    resourcePlan: CockpitOperationResourcePlan.session,
    effects: const <CockpitSafetyEffect>{
      CockpitSafetyEffect.externalSideEffect,
    },
  ),
  _mutation(
    'ui.waitIdle',
    CockpitOperationScope.workspace,
    title: 'Wait for UI',
    description: 'Wait for UI quiet through the interactive session path.',
    resourcePlan: CockpitOperationResourcePlan.session,
    defaultTimeout: const Duration(seconds: 30),
    maximumTimeout: const Duration(minutes: 5),
  ),
  _mutation(
    'viewport.set',
    CockpitOperationScope.workspace,
    title: 'Set viewport',
    description: 'Resize one Flutter session to an exact logical viewport.',
    resourcePlan: CockpitOperationResourcePlan.session,
    effects: const <CockpitSafetyEffect>{
      CockpitSafetyEffect.externalSideEffect,
    },
  ),
  _read(
    'world.status',
    CockpitOperationScope.workspace,
    title: 'Read world status',
    description:
        'Read the active deterministic world state, transports, and rule hit '
        'counts for one session.',
  ),
  _mutation(
    'world.apply',
    CockpitOperationScope.workspace,
    title: 'Apply deterministic world',
    description:
        'Replace the active deterministic cockpit.world/v1 world for one '
        'session. The declaration persists for future launches unless persist '
        'is false.',
    resourcePlan: CockpitOperationResourcePlan.session,
    inputPolicy: CockpitOperationInputPolicy.syntheticPayload,
    effects: const <CockpitSafetyEffect>{
      CockpitSafetyEffect.externalSideEffect,
    },
  ),
  _destructive(
    'world.clear',
    CockpitOperationScope.workspace,
    title: 'Clear deterministic world',
    description:
        'Clear the active world for one session, or revoke the persisted '
        'declaration offline by targetId when no session is running.',
    resourcePlan: CockpitOperationResourcePlan.session,
    effects: const <CockpitSafetyEffect>{
      CockpitSafetyEffect.reset,
      CockpitSafetyEffect.externalSideEffect,
    },
  ),
  _mutation(
    'recording.start',
    CockpitOperationScope.workspace,
    title: 'Start recording',
    description: 'Start one bounded recording for an exact session.',
    resourcePlan: CockpitOperationResourcePlan.recording,
    effects: const <CockpitSafetyEffect>{CockpitSafetyEffect.recording},
  ),
  _mutation(
    'recording.stop',
    CockpitOperationScope.workspace,
    title: 'Stop recording',
    description: 'Stop one recording and finalize its artifact metadata.',
    resourcePlan: CockpitOperationResourcePlan.recording,
    effects: const <CockpitSafetyEffect>{CockpitSafetyEffect.recording},
  ),
  _mutation(
    'recorder.start',
    CockpitOperationScope.workspace,
    title: 'Start interaction recording',
    description: 'Start the in-app interaction recorder for one exact session.',
    resourcePlan: CockpitOperationResourcePlan.session,
    effects: const <CockpitSafetyEffect>{CockpitSafetyEffect.recording},
  ),
  _mutation(
    'recorder.pause',
    CockpitOperationScope.workspace,
    title: 'Pause interaction recording',
    description: 'Pause the active interaction recording of one session.',
    resourcePlan: CockpitOperationResourcePlan.session,
    effects: const <CockpitSafetyEffect>{CockpitSafetyEffect.recording},
  ),
  _mutation(
    'recorder.resume',
    CockpitOperationScope.workspace,
    title: 'Resume interaction recording',
    description: 'Resume the paused interaction recording of one session.',
    resourcePlan: CockpitOperationResourcePlan.session,
    effects: const <CockpitSafetyEffect>{CockpitSafetyEffect.recording},
  ),
  _mutation(
    'recorder.stop',
    CockpitOperationScope.workspace,
    title: 'Stop interaction recording',
    description: 'Stop the interaction recording and return its final result.',
    resourcePlan: CockpitOperationResourcePlan.session,
    effects: const <CockpitSafetyEffect>{CockpitSafetyEffect.recording},
  ),
  _mutation(
    'recorder.export',
    CockpitOperationScope.workspace,
    title: 'Export interaction recording',
    description: 'Export the recorded interaction flow as a replayable bundle.',
    resourcePlan: CockpitOperationResourcePlan.session,
    effects: const <CockpitSafetyEffect>{CockpitSafetyEffect.recording},
  ),
  _read(
    'recorder.get',
    CockpitOperationScope.workspace,
    title: 'Get interaction recording',
    description: 'Read the interaction recording session, or idle.',
  ),
  _read(
    'recorder.steps',
    CockpitOperationScope.workspace,
    title: 'Read interaction steps',
    description: 'Read the recorded interaction steps after a cursor.',
  ),
];

CockpitOperationContract _read(
  String kind,
  CockpitOperationScope scope, {
  required String title,
  required String description,
  Duration defaultTimeout = const Duration(seconds: 30),
  Duration maximumTimeout = const Duration(minutes: 5),
}) => _contract(
  kind,
  scope,
  title: title,
  description: description,
  mutationClass: CockpitOperationMutationClass.read,
  resourcePlan: CockpitOperationResourcePlan.none,
  executionMode: CockpitOperationExecutionMode.synchronous,
  effects: const <CockpitSafetyEffect>{},
  inputPolicy: CockpitOperationInputPolicy.strict,
  defaultTimeout: defaultTimeout,
  maximumTimeout: maximumTimeout,
);

CockpitOperationContract _mutation(
  String kind,
  CockpitOperationScope scope, {
  required String title,
  required String description,
  CockpitOperationResourcePlan resourcePlan = CockpitOperationResourcePlan.none,
  Set<CockpitSafetyEffect> effects = const <CockpitSafetyEffect>{},
  CockpitOperationInputPolicy inputPolicy = CockpitOperationInputPolicy.strict,
  Duration defaultTimeout = const Duration(minutes: 2),
  Duration maximumTimeout = const Duration(minutes: 10),
}) => _contract(
  kind,
  scope,
  title: title,
  description: description,
  mutationClass: CockpitOperationMutationClass.mutate,
  resourcePlan: resourcePlan,
  executionMode: CockpitOperationExecutionMode.synchronous,
  effects: effects,
  inputPolicy: inputPolicy,
  defaultTimeout: defaultTimeout,
  maximumTimeout: maximumTimeout,
);

CockpitOperationContract _destructive(
  String kind,
  CockpitOperationScope scope, {
  required String title,
  required String description,
  CockpitOperationResourcePlan resourcePlan = CockpitOperationResourcePlan.none,
  Set<CockpitSafetyEffect> effects = const <CockpitSafetyEffect>{},
  CockpitOperationInputPolicy inputPolicy = CockpitOperationInputPolicy.strict,
  Duration defaultTimeout = const Duration(minutes: 2),
  Duration maximumTimeout = const Duration(minutes: 10),
}) => _contract(
  kind,
  scope,
  title: title,
  description: description,
  mutationClass: CockpitOperationMutationClass.destructive,
  resourcePlan: resourcePlan,
  executionMode: CockpitOperationExecutionMode.synchronous,
  effects: effects,
  inputPolicy: inputPolicy,
  defaultTimeout: defaultTimeout,
  maximumTimeout: maximumTimeout,
);

CockpitOperationContract _job(
  String kind,
  CockpitOperationScope scope, {
  required String title,
  required String description,
  required Duration defaultTimeout,
  required Duration maximumTimeout,
}) => _contract(
  kind,
  scope,
  title: title,
  description: description,
  mutationClass: CockpitOperationMutationClass.mutate,
  resourcePlan: CockpitOperationResourcePlan.none,
  executionMode: CockpitOperationExecutionMode.job,
  effects: const <CockpitSafetyEffect>{},
  inputPolicy: CockpitOperationInputPolicy.strict,
  defaultTimeout: defaultTimeout,
  maximumTimeout: maximumTimeout,
);

CockpitOperationContract _contract(
  String kind,
  CockpitOperationScope scope, {
  required String title,
  required String description,
  required CockpitOperationMutationClass mutationClass,
  required CockpitOperationResourcePlan resourcePlan,
  required CockpitOperationExecutionMode executionMode,
  required Set<CockpitSafetyEffect> effects,
  required CockpitOperationInputPolicy inputPolicy,
  required Duration defaultTimeout,
  required Duration maximumTimeout,
}) {
  final requestSchema = _requestSchemas[kind];
  final responseSchema = _responseSchemas[kind];
  if (requestSchema == null || responseSchema == null) {
    throw StateError('Missing public operation contract: $kind.');
  }
  return CockpitOperationContract(
    kind: kind,
    title: title,
    description: description,
    scope: scope,
    mutationClass: mutationClass,
    resourcePlan: resourcePlan,
    executionMode: executionMode,
    safetyEffects: effects,
    inputPolicy: inputPolicy,
    requestSchema: requestSchema,
    responseSchema: responseSchema,
    defaultTimeout: defaultTimeout,
    maximumTimeout: maximumTimeout,
  );
}

Map<String, Object?> _object({
  Map<String, Object?> properties = const <String, Object?>{},
  List<String> required = const <String>[],
  String precision = 'exact',
  String? description,
  List<Map<String, Object?>> examples = const <Map<String, Object?>>[],
  List<Map<String, Object?>> oneOf = const <Map<String, Object?>>[],
  List<Map<String, Object?>> allOf = const <Map<String, Object?>>[],
  bool additionalProperties = false,
}) => <String, Object?>{
  'type': 'object',
  'properties': properties,
  if (required.isNotEmpty) 'required': required,
  'additionalProperties': additionalProperties,
  if (oneOf.isNotEmpty) 'oneOf': oneOf,
  if (allOf.isNotEmpty) 'allOf': allOf,
  if (examples.isNotEmpty) 'examples': examples,
  'x-cockpit-precision': precision,
  'description': ?description,
};

const Map<String, Object?> _id = <String, Object?>{
  'type': 'string',
  'pattern': r'^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$',
};
const Map<String, Object?> _networkRequestId = <String, Object?>{
  'type': 'string',
  'pattern': r'^[1-9][0-9]{0,18}$',
};
const Map<String, Object?> _positiveTimeout = <String, Object?>{
  'type': 'integer',
  'minimum': 1,
  'maximum': 1800000,
};
const Map<String, Object?> _boolean = <String, Object?>{'type': 'boolean'};
const Map<String, Object?> _integer = <String, Object?>{'type': 'integer'};
const Map<String, Object?> _string = <String, Object?>{
  'type': 'string',
  'minLength': 1,
};
const Map<String, Object?> _absoluteHttpUrl = <String, Object?>{
  'type': 'string',
  'minLength': 8,
  'maxLength': 2048,
  'format': 'uri',
  'pattern': r'^[Hh][Tt][Tt][Pp][Ss]?://[^/?#\s]+(?:[/?#].*)?$',
};
const Map<String, Object?> _absoluteWebSocketOrHttpUrl = <String, Object?>{
  'type': 'string',
  'minLength': 8,
  'maxLength': 2048,
  'format': 'uri',
  'pattern':
      r'^(?:[Hh][Tt][Tt][Pp][Ss]?|[Ww][Ss][Ss]?)://[^/?#\s]+(?:[/?#].*)?$',
};
const Map<String, Object?> _sha256 = <String, Object?>{
  'type': 'string',
  'pattern': r'^[a-f0-9]{64}$',
};
const Map<String, Object?> _utcTimestamp = <String, Object?>{
  'type': 'string',
  'format': 'date-time',
};
const Map<String, Object?> _jsonObject = <String, Object?>{'type': 'object'};
const Map<String, Object?> _stringList = <String, Object?>{
  'type': 'array',
  'items': _string,
};
const Map<String, Object?> _profile = <String, Object?>{
  'type': 'string',
  'enum': <String>[
    'minimal',
    'locate',
    'tree',
    'standard',
    'inspect',
    'evidence',
  ],
};
const Map<String, Object?> _sessionId = <String, Object?>{
  ..._id,
  'description': 'Injected automatically by --session for Cockpit CLI calls.',
  'x-cockpit-injected-by': '--session',
};
const Map<String, Object?> _launchConfiguration = <String, Object?>{
  'type': 'object',
  'properties': <String, Object?>{
    'dartDefines': <String, Object?>{
      'type': 'array',
      'items': <String, Object?>{'type': 'string', 'minLength': 3},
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
      ..._boolean,
      'default': false,
    },
  },
  'additionalProperties': false,
};

Map<String, Object?> _boundedInteger(int minimum, int maximum, {int? value}) =>
    <String, Object?>{
      'type': 'integer',
      'minimum': minimum,
      'maximum': maximum,
      'default': ?value,
    };

Map<String, Object?> _boundedString(int maximum) => <String, Object?>{
  'type': 'string',
  'minLength': 1,
  'maxLength': maximum,
};

Map<String, Object?> _nonBlankBoundedString(int maximum) => <String, Object?>{
  ..._boundedString(maximum),
  'pattern': r'\S',
};

Map<String, Object?> _enum(List<String> values, {String? defaultValue}) =>
    <String, Object?>{
      'type': 'string',
      'enum': values,
      'default': ?defaultValue,
    };

Map<String, Object?> _array(
  Map<String, Object?> items, {
  int? minimum,
  int? maximum,
  bool unique = false,
}) => <String, Object?>{
  'type': 'array',
  'items': items,
  'minItems': ?minimum,
  'maxItems': ?maximum,
  if (unique) 'uniqueItems': true,
};

Map<String, Object?> _sessionRequest({
  Map<String, Object?> properties = const <String, Object?>{},
  List<String> required = const <String>[],
  String precision = 'exact',
  List<Map<String, Object?>> examples = const <Map<String, Object?>>[],
}) => _object(
  properties: <String, Object?>{'sessionId': _sessionId, ...properties},
  required: <String>['sessionId', ...required],
  precision: precision,
  examples: examples,
);

Map<String, Object?> _structuralResponse(
  String description, {
  Map<String, Object?> properties = const <String, Object?>{},
  List<String> required = const <String>[],
}) => _object(
  properties: properties,
  required: required,
  precision: 'structural',
  description: description,
  additionalProperties: true,
);
