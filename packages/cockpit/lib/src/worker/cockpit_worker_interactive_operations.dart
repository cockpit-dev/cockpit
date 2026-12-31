import 'dart:async';
import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;

import '../application/cockpit_app_handle.dart';
import '../application/cockpit_capture_screenshot_service.dart';
import '../application/cockpit_execute_remote_command_batch_service.dart';
import '../application/cockpit_execute_remote_command_service.dart';
import '../application/cockpit_inspect_surface_service.dart';
import '../application/cockpit_inspect_ui_service.dart';
import '../application/cockpit_interactive_result_profile.dart';
import '../application/cockpit_interactive_snapshot_store.dart';
import '../application/cockpit_interaction_recorder_app_service.dart';
import '../application/cockpit_interaction_recording_service.dart';
import '../application/cockpit_world_service.dart';
import '../foundation/cockpit_world_document.dart';
import '../foundation/cockpit_workspace_file_sandbox.dart';
import '../application/cockpit_read_errors_service.dart';
import '../application/cockpit_read_logs_service.dart';
import '../application/cockpit_read_network_service.dart';
import '../application/cockpit_read_network_body_service.dart';
import '../application/cockpit_read_remote_snapshot_service.dart';
import '../application/cockpit_read_session_logs_service.dart';
import '../application/cockpit_resize_viewport_service.dart';
import '../application/cockpit_run_batch_service.dart';
import '../application/cockpit_run_command_service.dart';
import '../application/cockpit_run_shell_service.dart';
import '../application/cockpit_session_registry.dart';
import '../application/cockpit_start_recording_service.dart';
import '../application/cockpit_stop_recording_service.dart';
import '../application/cockpit_wait_idle_service.dart';
import '../development/cockpit_app_pause_guard.dart';
import '../development/cockpit_development_session_status.dart';
import '../development/cockpit_vm_network_profiler.dart';
import '../remote/cockpit_app_session_client.dart';
import '../platform/ios/cockpit_ios_device_connection.dart';
import '../system_control/cockpit_system_control_action_service.dart';
import '../system_control/cockpit_system_control_service.dart';
import 'cockpit_worker_application_support.dart';
import 'cockpit_world_declaration_store.dart';
import 'cockpit_worker_document_index.dart';
import 'cockpit_worker_development_session_runtime.dart';
import 'cockpit_worker_process_manager.dart';
import 'cockpit_worker_resource_grant.dart';
import 'cockpit_worker_resource_identity.dart';
import 'cockpit_worker_runtime_registry.dart';
import 'cockpit_worker_system_action_parameters.dart';
import 'cockpit_worker_value_reader.dart';
import 'cockpit_workspace_operation_registry.dart';

typedef CockpitWorkerSessionLogsServiceFactory =
    CockpitReadSessionLogsService Function(CockpitSessionRegistry registry);

final class CockpitWorkerInteractiveOperations {
  factory CockpitWorkerInteractiveOperations({
    required String workspaceId,
    required String workspaceRoot,
    required CockpitWorkerRuntimeRegistry registry,
    required CockpitWorkerDevelopmentSessionRuntime developmentRuntime,
    required CockpitWorkerDocumentIndex documents,
    required String producerRoot,
    required CockpitWorkerTargetResolver targets,
    required CockpitWorkerProcessManager processManager,
    CockpitInteractiveSnapshotStore? snapshotStore,
    CockpitAppPauseGuard? appPauseGuard,
    CockpitInspectUiService? inspectUiService,
    CockpitInspectSurfaceService? inspectSurfaceService,
    CockpitReadLogsService? readLogsService,
    CockpitReadNetworkService? readNetworkService,
    CockpitReadNetworkBodyService? readNetworkBodyService,
    CockpitNetworkProfiler? networkProfiler,
    CockpitReadErrorsService? readErrorsService,
    CockpitWorkerSessionLogsServiceFactory? sessionLogsServiceFactory,
    CockpitCaptureScreenshotService? captureScreenshotService,
    CockpitRunCommandService? runCommandService,
    CockpitRunBatchService? runBatchService,
    CockpitRunShellService? runShellService,
    CockpitSystemControlService? systemControlService,
    CockpitSystemControlActionService? systemActionService,
    CockpitWaitIdleService? waitIdleService,
    CockpitStartRecordingService? startRecordingService,
    CockpitStopRecordingService? stopRecordingService,
    CockpitResizeViewportService? resizeViewportService,
    CockpitWorldService? worldService,
    CockpitWorldDeclarationStore? worldDeclarations,
    CockpitInteractionRecorderAppService? interactionRecorderService,
  }) {
    final snapshots = snapshotStore ?? CockpitInteractiveSnapshotStore();
    final retainedRegistry = CockpitSessionRegistry();
    final effectiveSystemControlService =
        systemControlService ?? CockpitSystemControlService();
    final effectiveSystemActionService =
        systemActionService ??
        CockpitSystemControlActionService(
          systemControlService: effectiveSystemControlService,
        );
    final artifactTempFileFactory = cockpitWorkerArtifactTempFileFactory(
      producerRoot,
    );
    final executeCommand = CockpitExecuteRemoteCommandService(
      snapshotStore: snapshots,
      artifactTempFileFactory: artifactTempFileFactory,
    );
    final executeBatch = CockpitExecuteRemoteCommandBatchService(
      snapshotStore: snapshots,
      artifactTempFileFactory: artifactTempFileFactory,
    );
    final runCommand =
        runCommandService ??
        CockpitRunCommandService(executeService: executeCommand);
    final runBatch =
        runBatchService ?? CockpitRunBatchService(executeService: executeBatch);
    final inspectUi =
        inspectUiService ??
        CockpitInspectUiService(
          snapshotService: CockpitReadRemoteSnapshotService(
            snapshotStore: snapshots,
            artifactTempFileFactory: artifactTempFileFactory,
          ),
        );
    final effectiveNetworkProfiler =
        networkProfiler ?? CockpitVmNetworkProfiler();
    final pauseGuard = appPauseGuard ?? CockpitVmAppPauseGuard();
    return CockpitWorkerInteractiveOperations._(
      workspaceId: workspaceId,
      workspaceRoot: workspaceRoot,
      registry: registry,
      developmentRuntime: developmentRuntime,
      appPauseGuard: pauseGuard,
      systemActionParameters: CockpitWorkerSystemActionParameters(
        producerRoot: producerRoot,
        documents: documents,
        artifacts: registry,
      ),
      targets: targets,
      inspectUiService: inspectUi,
      inspectSurfaceService:
          inspectSurfaceService ??
          CockpitInspectSurfaceService(
            inspectUiService: inspectUi,
            artifactTempFileFactory: artifactTempFileFactory,
          ),
      readLogsService:
          readLogsService ?? CockpitReadLogsService(registry: retainedRegistry),
      readNetworkService:
          readNetworkService ??
          CockpitReadNetworkService(registry: retainedRegistry),
      readNetworkBodyService:
          readNetworkBodyService ??
          CockpitReadNetworkBodyService(
            readBodies: effectiveNetworkProfiler.readBodies,
            fileFactory: artifactTempFileFactory,
          ),
      readErrorsService:
          readErrorsService ??
          CockpitReadErrorsService(registry: retainedRegistry),
      sessionLogsServiceFactory:
          sessionLogsServiceFactory ??
          (sessionRegistry) =>
              CockpitReadSessionLogsService(registry: sessionRegistry),
      captureScreenshotService:
          captureScreenshotService ??
          CockpitCaptureScreenshotService(
            runCommandService: runCommand,
            artifactTempFileFactory: artifactTempFileFactory,
          ),
      runCommandService: runCommand,
      runBatchService: runBatch,
      runShellService:
          runShellService ??
          CockpitRunShellService(processManager: processManager),
      systemControlService: effectiveSystemControlService,
      systemActionService: effectiveSystemActionService,
      waitIdleService: waitIdleService ?? CockpitWaitIdleService(),
      startRecordingService:
          startRecordingService ?? CockpitStartRecordingService(),
      stopRecordingService:
          stopRecordingService ??
          CockpitStopRecordingService(
            artifactTempFileFactory: artifactTempFileFactory,
          ),
      resizeViewportService:
          resizeViewportService ?? CockpitResizeViewportService(),
      worldService: worldService ?? CockpitWorldService(),
      worldDeclarations:
          worldDeclarations ?? CockpitWorldDeclarationStore.memory(),
      interactionRecorderService:
          interactionRecorderService ?? CockpitInteractionRecorderAppService(),
    );
  }

  CockpitWorkerInteractiveOperations._({
    required this.workspaceId,
    required this.workspaceRoot,
    required CockpitWorkerRuntimeRegistry registry,
    required CockpitWorkerDevelopmentSessionRuntime developmentRuntime,
    required CockpitAppPauseGuard appPauseGuard,
    required CockpitWorkerSystemActionParameters systemActionParameters,
    required CockpitWorkerTargetResolver targets,
    required CockpitInspectUiService inspectUiService,
    required CockpitInspectSurfaceService inspectSurfaceService,
    required CockpitReadLogsService readLogsService,
    required CockpitReadNetworkService readNetworkService,
    required CockpitReadNetworkBodyService readNetworkBodyService,
    required CockpitReadErrorsService readErrorsService,
    required CockpitWorkerSessionLogsServiceFactory sessionLogsServiceFactory,
    required CockpitCaptureScreenshotService captureScreenshotService,
    required CockpitRunCommandService runCommandService,
    required CockpitRunBatchService runBatchService,
    required CockpitRunShellService runShellService,
    required CockpitSystemControlService systemControlService,
    required CockpitSystemControlActionService systemActionService,
    required CockpitWaitIdleService waitIdleService,
    required CockpitStartRecordingService startRecordingService,
    required CockpitStopRecordingService stopRecordingService,
    required CockpitResizeViewportService resizeViewportService,
    required CockpitWorldService worldService,
    required CockpitWorldDeclarationStore worldDeclarations,
    required CockpitInteractionRecorderAppService interactionRecorderService,
  }) : _registry = registry,
       _developmentRuntime = developmentRuntime,
       _appPauseGuard = appPauseGuard,
       _systemActionParameters = systemActionParameters,
       _targets = targets,
       _inspectUi = inspectUiService,
       _inspectSurface = inspectSurfaceService,
       _readLogs = readLogsService,
       _readNetwork = readNetworkService,
       _readNetworkBody = readNetworkBodyService,
       _readErrors = readErrorsService,
       _sessionLogsServiceFactory = sessionLogsServiceFactory,
       _captureScreenshot = captureScreenshotService,
       _runCommand = runCommandService,
       _runBatch = runBatchService,
       _runShell = runShellService,
       _systemControl = systemControlService,
       _systemAction = systemActionService,
       _waitIdle = waitIdleService,
       _startRecording = startRecordingService,
       _stopRecording = stopRecordingService,
       _resizeViewport = resizeViewportService,
       _world = worldService,
       _worldDeclarations = worldDeclarations,
       _interactionRecorder = interactionRecorderService;

  static const Set<String> kinds = <String>{
    'ui.inspect',
    'ui.inspectStyle',
    'surface.inspect',
    'logs.read',
    'network.read',
    'network.body',
    'errors.read',
    'session.logs.read',
    'evidence.screenshot.capture',
    'command.run',
    'command.batch',
    'shell.run',
    'system.action',
    'app.reload',
    'app.restart',
    'ui.waitIdle',
    'recording.start',
    'recording.stop',
    'viewport.set',
    'world.apply',
    'world.clear',
    'world.status',
    'recorder.start',
    'recorder.pause',
    'recorder.resume',
    'recorder.stop',
    'recorder.get',
    'recorder.steps',
    'recorder.export',
  };

  final String workspaceId;
  final String workspaceRoot;
  final CockpitWorkerRuntimeRegistry _registry;
  final CockpitWorkerDevelopmentSessionRuntime _developmentRuntime;
  final CockpitAppPauseGuard _appPauseGuard;
  final CockpitWorkerSystemActionParameters _systemActionParameters;
  final CockpitWorkerTargetResolver _targets;
  final CockpitInspectUiService _inspectUi;
  final CockpitInspectSurfaceService _inspectSurface;
  final CockpitReadLogsService _readLogs;
  final CockpitReadNetworkService _readNetwork;
  final CockpitReadNetworkBodyService _readNetworkBody;
  final CockpitReadErrorsService _readErrors;
  final CockpitWorkerSessionLogsServiceFactory _sessionLogsServiceFactory;
  final CockpitCaptureScreenshotService _captureScreenshot;
  final CockpitRunCommandService _runCommand;
  final CockpitRunBatchService _runBatch;
  final CockpitRunShellService _runShell;
  final CockpitSystemControlService _systemControl;
  final CockpitSystemControlActionService _systemAction;
  final CockpitWaitIdleService _waitIdle;
  final CockpitStartRecordingService _startRecording;
  final CockpitStopRecordingService _stopRecording;
  final CockpitResizeViewportService _resizeViewport;
  final CockpitWorldService _world;
  final CockpitWorldDeclarationStore _worldDeclarations;
  final CockpitInteractionRecorderAppService _interactionRecorder;
  final Map<String, _RecorderWorldState> _recorderWorldStates =
      <String, _RecorderWorldState>{};

  Future<Map<String, Object?>> execute({
    required String kind,
    required Map<String, Object?> input,
    required CockpitWorkspaceOperationContext context,
    required List<CockpitWorkerResourceGrant> grants,
    required CockpitWorkerResultSanitizer sanitizer,
  }) => switch (kind) {
    'ui.inspect' => _inspectUiOperation(input, context, grants, sanitizer),
    'ui.inspectStyle' => _inspectStyleOperation(
      input,
      context,
      grants,
      sanitizer,
    ),
    'surface.inspect' => _inspectSurfaceOperation(
      input,
      context,
      grants,
      sanitizer,
    ),
    'logs.read' => _readLogsOperation(input, context, grants, sanitizer),
    'network.read' => _readNetworkOperation(input, context, grants, sanitizer),
    'network.body' => _readNetworkBodyOperation(
      input,
      context,
      grants,
      sanitizer,
    ),
    'errors.read' => _readErrorsOperation(input, context, grants, sanitizer),
    'session.logs.read' => _readSessionLogs(input, context, grants, sanitizer),
    'evidence.screenshot.capture' => _captureScreenshotOperation(
      input,
      context,
      grants,
      sanitizer,
    ),
    'command.run' => _runCommandOperation(input, context, grants, sanitizer),
    'command.batch' => _runBatchOperation(input, context, grants, sanitizer),
    'shell.run' => _runShellOperation(input, context, grants, sanitizer),
    'system.action' => _runSystemAction(input, context, grants, sanitizer),
    'app.reload' => _reloadApp(input, context, grants, sanitizer),
    'app.restart' => _restartApp(input, context, grants, sanitizer),
    'ui.waitIdle' => _waitIdleOperation(input, context, grants, sanitizer),
    'recording.start' => _startRecordingOperation(
      input,
      context,
      grants,
      sanitizer,
    ),
    'recording.stop' => _stopRecordingOperation(
      input,
      context,
      grants,
      sanitizer,
    ),
    'viewport.set' => _resizeViewportOperation(
      input,
      context,
      grants,
      sanitizer,
    ),
    'world.apply' => _applyWorldOperation(input, context, grants, sanitizer),
    'world.clear' => _clearWorldOperation(input, context, grants, sanitizer),
    'world.status' => _worldStatusOperation(input, context, grants, sanitizer),
    'recorder.start' ||
    'recorder.pause' ||
    'recorder.resume' ||
    'recorder.stop' ||
    'recorder.get' ||
    'recorder.steps' ||
    'recorder.export' => _recorderOperation(
      kind,
      input,
      context,
      grants,
      sanitizer,
    ),
    _ => throw StateError('Interactive operation routing is inconsistent.'),
  };

  Future<Map<String, Object?>> _inspectUiOperation(
    Map<String, Object?> input,
    CockpitWorkspaceOperationContext context,
    List<CockpitWorkerResourceGrant> grants,
    CockpitWorkerResultSanitizer sanitizer,
  ) async {
    final pair = await _session(
      input,
      extra: const <String>{
        'profile',
        'snapshotOptions',
        'compareAgainstSnapshotRef',
      },
    );
    _requireSessionGrant(pair.binding, context, grants, allowUnleased: true);
    await _requireRunningApp(pair.binding);
    final app = await _registry.requireApp(pair.binding.appId);
    final compareAgainstSnapshotRef = await _registry.resolveSnapshotRef(
      sessionId: pair.binding.sessionId,
      snapshotRef: pair.input.optionalId('compareAgainstSnapshotRef'),
    );
    final profile = pair.input.profile(
      defaultName: CockpitInteractiveResultProfileName.inspect,
    );
    final requestedSnapshotOptions = pair.input.optionalSnapshotOptions();
    final snapshotOptions =
        profile.name == CockpitInteractiveResultProfileName.locate ||
            profile.name == CockpitInteractiveResultProfileName.evidence
        ? (requestedSnapshotOptions ??
                  CockpitSnapshotOptions(profile: profile.snapshotProfile))
              .copyWith(artifact: CockpitSnapshotArtifactMode.large)
        : requestedSnapshotOptions;
    final result = await runWorkerApplicationOperation(
      context: context,
      operation: () => _inspectUi.inspect(
        CockpitInspectUiRequest(
          app: app.handle,
          resultProfile: profile,
          snapshotOptions: snapshotOptions,
          compareAgainstSnapshotRef: compareAgainstSnapshotRef,
        ),
      ),
    );
    final output = cockpitWorkerInspectUiOutput(
      result,
      externalizeSnapshot:
          profile.name == CockpitInteractiveResultProfileName.evidence,
    );
    return _sanitize(output, pair.binding, sanitizer);
  }

  Future<Map<String, Object?>> _inspectStyleOperation(
    Map<String, Object?> input,
    CockpitWorkspaceOperationContext context,
    List<CockpitWorkerResourceGrant> grants,
    CockpitWorkerResultSanitizer sanitizer,
  ) async {
    final pair = await _session(
      input,
      extra: const <String>{'maxNodes', 'selector'},
    );
    _requireSessionGrant(pair.binding, context, grants, allowUnleased: true);
    await _requireRunningApp(pair.binding);
    final app = await _registry.requireApp(pair.binding.appId);
    final maxNodes = pair.input.optionalInteger(
      'maxNodes',
      minimum: 1,
      maximum: 500,
    );
    final rawSelector = pair.input.optionalString('selector');
    final selector = rawSelector == null
        ? null
        : CockpitSelector.parse(rawSelector);
    final snapshot = await runWorkerApplicationOperation(
      context: context,
      operation: () => CockpitAppSessionClient.forApp(app.handle).readStyle(
        maxNodes: maxNodes,
        selector: selector,
        requestTimeout: _commandTimeout(pair.input, context),
      ),
    );
    return _sanitize(snapshot.toJson(), pair.binding, sanitizer);
  }

  Future<Map<String, Object?>> _inspectSurfaceOperation(
    Map<String, Object?> input,
    CockpitWorkspaceOperationContext context,
    List<CockpitWorkerResourceGrant> grants,
    CockpitWorkerResultSanitizer sanitizer,
  ) async {
    final pair = await _session(
      input,
      extra: const <String>{
        'profile',
        'snapshotOptions',
        'compareAgainstSnapshotRef',
      },
    );
    _requireSessionGrant(pair.binding, context, grants, allowUnleased: true);
    await _requireRunningApp(pair.binding);
    final target = await _targets.requireTarget(
      workspaceId: workspaceId,
      targetId: pair.binding.targetId,
    );
    final handle = target.handle;
    if (handle == null) {
      throw const FormatException('Worker target has no launched handle.');
    }
    final compareAgainstSnapshotRef = await _registry.resolveSnapshotRef(
      sessionId: pair.binding.sessionId,
      snapshotRef: pair.input.optionalId('compareAgainstSnapshotRef'),
    );
    final profile = pair.input.profile(
      defaultName: CockpitInteractiveResultProfileName.inspect,
    );
    final requestedSnapshotOptions = pair.input.optionalSnapshotOptions();
    final snapshotOptions =
        (requestedSnapshotOptions ??
                CockpitSnapshotOptions(profile: profile.snapshotProfile))
            .copyWith(artifact: CockpitSnapshotArtifactMode.large);
    final result = await runWorkerApplicationOperation(
      context: context,
      operation: () => _inspectSurface.inspect(
        CockpitInspectSurfaceRequest(
          target: handle,
          resultProfile: profile,
          snapshotOptions: snapshotOptions,
          compareAgainstSnapshotRef: compareAgainstSnapshotRef,
        ),
      ),
    );
    final output = cockpitWorkerInspectSurfaceOutput(
      result,
      externalizeSnapshot:
          profile.name == CockpitInteractiveResultProfileName.evidence,
    );
    return _sanitize(output, pair.binding, sanitizer);
  }

  Future<Map<String, Object?>> _readLogsOperation(
    Map<String, Object?> input,
    CockpitWorkspaceOperationContext context,
    List<CockpitWorkerResourceGrant> grants,
    CockpitWorkerResultSanitizer sanitizer,
  ) async {
    final pair = await _session(input, extra: const <String>{'maxLines'});
    _requireSessionGrant(pair.binding, context, grants, allowUnleased: true);
    await _requireRunningApp(pair.binding);
    final result = await runWorkerApplicationOperation(
      context: context,
      operation: () => _readLogs.read(
        CockpitReadLogsRequest(
          baseUri: pair.binding.remoteHandle.baseUri,
          authToken: pair.binding.remoteHandle.authToken,
          maxLines:
              pair.input.optionalInteger(
                'maxLines',
                minimum: 1,
                maximum: 5000,
              ) ??
              200,
        ),
      ),
    );
    return _sanitize(result.toJson(), pair.binding, sanitizer);
  }

  Future<Map<String, Object?>> _readNetworkOperation(
    Map<String, Object?> input,
    CockpitWorkspaceOperationContext context,
    List<CockpitWorkerResourceGrant> grants,
    CockpitWorkerResultSanitizer sanitizer,
  ) async {
    final pair = await _session(
      input,
      extra: const <String>{
        'maxEntries',
        'maxEndpointSummaries',
        'includeEntries',
        'id',
        'before',
        'method',
        'uriContains',
        'onlyFailures',
        'statusCodeAtLeast',
      },
    );
    _requireSessionGrant(pair.binding, context, grants, allowUnleased: true);
    await _requireRunningApp(pair.binding);
    final id = _networkRequestId(
      pair.input.optionalString('id', maximum: 19),
      r'$.input.id',
    );
    final before = _networkRequestId(
      pair.input.optionalString('before', maximum: 19),
      r'$.input.before',
    );
    final result = await runWorkerApplicationOperation(
      context: context,
      operation: () => _readNetwork.read(
        CockpitReadNetworkRequest(
          baseUri: pair.binding.remoteHandle.baseUri,
          authToken: pair.binding.remoteHandle.authToken,
          maxEntries:
              pair.input.optionalInteger(
                'maxEntries',
                minimum: 1,
                maximum: 1000,
              ) ??
              8,
          maxEndpointSummaries:
              pair.input.optionalInteger(
                'maxEndpointSummaries',
                minimum: 1,
                maximum: 1000,
              ) ??
              8,
          includeEntries: pair.input.boolean('includeEntries'),
          id: id,
          before: before,
          method: pair.input.optionalString('method', maximum: 32),
          uriContains: pair.input.optionalString('uriContains', maximum: 512),
          onlyFailures: pair.input.boolean('onlyFailures'),
          statusCodeAtLeast: pair.input.optionalInteger(
            'statusCodeAtLeast',
            minimum: 100,
            maximum: 599,
          ),
        ),
      ),
    );
    final output = result.toJson();
    final declared = await _declaredWorldName(pair, result.world);
    if (declared != null) output['declaredWorld'] = declared;
    return _sanitize(output, pair.binding, sanitizer);
  }

  Future<Map<String, Object?>> _readNetworkBodyOperation(
    Map<String, Object?> input,
    CockpitWorkspaceOperationContext context,
    List<CockpitWorkerResourceGrant> grants,
    CockpitWorkerResultSanitizer sanitizer,
  ) async {
    final pair = await _session(
      input,
      extra: const <String>{'requestId', 'body', 'raw'},
      required: const <String>{'requestId', 'body'},
    );
    requireWorkerResourceGrant(
      context: context,
      grants: grants,
      kind: CockpitLeaseResourceKind.capture,
      resourceId: pair.binding.resourceId,
    );
    final development = pair.binding.developmentHandle;
    final vmServiceUri = development?.vmServiceUri;
    if (development == null || vmServiceUri == null) {
      throw const CockpitApplicationServiceException(
        code: 'networkBodyUnavailable',
        message:
            'Complete network bodies require an active Flutter development VM service.',
      );
    }
    await _requireRunningApp(pair.binding);
    final requestedBody = pair.input.string('body', maximum: 16);
    final requestId = _networkRequestId(
      pair.input.string('requestId', maximum: 19),
      r'$.input.requestId',
    )!;
    final parts = switch (requestedBody) {
      'request' => const <CockpitNetworkBodyPart>{
        CockpitNetworkBodyPart.request,
      },
      'response' => const <CockpitNetworkBodyPart>{
        CockpitNetworkBodyPart.response,
      },
      'both' => const <CockpitNetworkBodyPart>{
        CockpitNetworkBodyPart.request,
        CockpitNetworkBodyPart.response,
      },
      _ => throw const FormatException(
        'Network body must be request, response, or both.',
      ),
    };
    final result = await runWorkerApplicationOperation(
      context: context,
      operation: () => _readNetworkBody.read(
        CockpitReadNetworkBodyRequest(
          sessionId: pair.binding.sessionId,
          baseUri: pair.binding.remoteHandle.baseUri,
          authToken: pair.binding.remoteHandle.authToken,
          vmServiceUri: vmServiceUri,
          requestId: requestId,
          parts: parts,
          raw: pair.input.boolean('raw'),
        ),
      ),
    );
    return _sanitize(result.toJson(), pair.binding, sanitizer);
  }

  Future<Map<String, Object?>> _readErrorsOperation(
    Map<String, Object?> input,
    CockpitWorkspaceOperationContext context,
    List<CockpitWorkerResourceGrant> grants,
    CockpitWorkerResultSanitizer sanitizer,
  ) async {
    final pair = await _session(input, extra: const <String>{'maxErrors'});
    _requireSessionGrant(pair.binding, context, grants, allowUnleased: true);
    await _requireRunningApp(pair.binding);
    final result = await runWorkerApplicationOperation(
      context: context,
      operation: () => _readErrors.read(
        CockpitReadErrorsRequest(
          baseUri: pair.binding.remoteHandle.baseUri,
          authToken: pair.binding.remoteHandle.authToken,
          maxErrors:
              pair.input.optionalInteger(
                'maxErrors',
                minimum: 1,
                maximum: 1000,
              ) ??
              20,
          includeSessions: false,
        ),
      ),
    );
    return _sanitize(result.toJson(), pair.binding, sanitizer);
  }

  Future<Map<String, Object?>> _readSessionLogs(
    Map<String, Object?> input,
    CockpitWorkspaceOperationContext context,
    List<CockpitWorkerResourceGrant> grants,
    CockpitWorkerResultSanitizer sanitizer,
  ) async {
    final pair = await _session(input, extra: const <String>{'maxLines'});
    _requireSessionGrant(pair.binding, context, grants, allowUnleased: true);
    final handle = pair.binding.developmentHandle;
    if (handle == null) {
      throw const FormatException(
        'Session logs require a development session.',
      );
    }
    final app = await _registry.requireApp(pair.binding.appId);
    final query = await runWorkerApplicationOperation(
      context: context,
      operation: () => _developmentRuntime.query(handle),
    );
    final retainedRegistry = CockpitSessionRegistry()
      ..recordDevelopmentSession(
        handle: query.handle,
        status: query.status,
        supervisorLogPath:
            app.handle.supervisorLogPath ?? query.supervisorLogPath,
      );
    final result = await runWorkerApplicationOperation(
      context: context,
      operation: () => _sessionLogsServiceFactory(retainedRegistry).read(
        CockpitReadSessionLogsRequest(
          developmentSessionId: handle.developmentSessionId,
          maxLines:
              pair.input.optionalInteger(
                'maxLines',
                minimum: 1,
                maximum: 5000,
              ) ??
              200,
        ),
      ),
    );
    return _sanitize(result.toJson(), pair.binding, sanitizer);
  }

  Future<Map<String, Object?>> _captureScreenshotOperation(
    Map<String, Object?> input,
    CockpitWorkspaceOperationContext context,
    List<CockpitWorkerResourceGrant> grants,
    CockpitWorkerResultSanitizer sanitizer,
  ) async {
    final pair = await _session(
      input,
      extra: const <String>{
        'name',
        'reason',
        'includeSnapshot',
        'attachToStep',
        'captureProfile',
        'allowFallback',
        'profile',
        'timeoutMs',
      },
    );
    requireWorkerResourceGrant(
      context: context,
      grants: grants,
      kind: CockpitLeaseResourceKind.capture,
      resourceId: pair.binding.resourceId,
    );
    final target = await _targets.requireTarget(
      workspaceId: workspaceId,
      targetId: pair.binding.targetId,
    );
    requireWorkerResourceGrant(
      context: context,
      grants: grants,
      kind: CockpitLeaseResourceKind.device,
      resourceId: target.deviceResourceId,
    );
    await _requireRunningApp(pair.binding);
    final app = await _registry.requireApp(pair.binding.appId);
    final iosWdaBaseUri = await _resolveIosWdaBaseUri(
      app.handle,
      targetId: pair.binding.targetId,
    );
    final captureProfile = pair.input.optionalString(
      'captureProfile',
      maximum: 32,
    );
    final resultProfile = pair.input.profile().copyWith(
      artifacts: CockpitInteractiveArtifactLevel.metadata,
    );
    final result = await runWorkerApplicationOperation(
      context: context,
      operation: () => _captureScreenshot.capture(
        CockpitCaptureScreenshotRequest(
          app: app.handle,
          iosWdaBaseUri: iosWdaBaseUri,
          name: pair.input.optionalString('name', maximum: 128) ?? 'screenshot',
          reason: CockpitScreenshotReason.fromJson(
            pair.input.optionalString('reason', maximum: 32) ?? 'acceptance',
          ),
          includeSnapshot: pair.input.boolean('includeSnapshot'),
          attachToStep: pair.input.boolean('attachToStep', defaultValue: true),
          captureProfile: captureProfile == null
              ? null
              : CockpitCaptureProfile.fromJson(captureProfile),
          allowFallback: input['allowFallback'] == null
              ? null
              : pair.input.boolean('allowFallback'),
          resultProfile: resultProfile,
          defaultCommandTimeout: _commandTimeout(pair.input, context),
        ),
      ),
    );
    return _sanitize(result.toJson(), pair.binding, sanitizer);
  }

  Future<Uri?> _resolveIosWdaBaseUri(
    CockpitAppHandle app, {
    required String targetId,
  }) async {
    if (app.platform.trim().toLowerCase() != 'ios' ||
        cockpitLooksLikeIosSimulatorDeviceId(app.deviceId)) {
      return null;
    }
    final target = await _targets.requireTarget(
      workspaceId: workspaceId,
      targetId: targetId,
    );
    final described = await _systemControl.describe(
      CockpitSystemControlDescribeRequest(
        platform: app.platform,
        deviceId: app.deviceId,
        appId: app.platformAppId,
        processId: app.processId,
        metadata: <String, Object?>{
          if (target.registration.wdaUrl != null)
            'wdaUrl': target.registration.wdaUrl,
          if (target.registration.cdpUrl != null)
            'cdpUrl': target.registration.cdpUrl,
        },
      ),
    );
    if (described.metadata['wdaReachable'] != true) return null;
    final value = described.metadata['wdaUrl'];
    if (value is! String) return null;
    final uri = Uri.tryParse(value.trim());
    return uri != null && uri.hasScheme && uri.host.isNotEmpty ? uri : null;
  }

  Future<Map<String, Object?>> _runCommandOperation(
    Map<String, Object?> input,
    CockpitWorkspaceOperationContext context,
    List<CockpitWorkerResourceGrant> grants,
    CockpitWorkerResultSanitizer sanitizer,
  ) async {
    final pair = await _session(
      input,
      extra: const <String>{
        'command',
        'timeoutMs',
        'profile',
        'snapshotOptions',
        'compareAgainstSnapshotRef',
      },
      required: const <String>{'command'},
    );
    _requireSessionGrant(pair.binding, context, grants);
    await _requireRunningApp(pair.binding);
    final app = await _registry.requireApp(pair.binding.appId);
    final compareAgainstSnapshotRef = await _registry.resolveSnapshotRef(
      sessionId: pair.binding.sessionId,
      snapshotRef: pair.input.optionalId('compareAgainstSnapshotRef'),
    );
    final result = await runWorkerApplicationOperation(
      context: context,
      operation: () => _runCommand.run(
        CockpitRunCommandRequest(
          app: app.handle,
          command: CockpitCommand.fromJson(pair.input.object('command')),
          resultProfile: pair.input.profile(),
          snapshotOptions: pair.input.optionalSnapshotOptions(),
          compareAgainstSnapshotRef: compareAgainstSnapshotRef,
          defaultCommandTimeout: _commandTimeout(pair.input, context),
          cancellation: context.cancellation.whenCancelled,
        ),
      ),
    );
    return _sanitize(result.toJson(), pair.binding, sanitizer);
  }

  Future<Map<String, Object?>> _runBatchOperation(
    Map<String, Object?> input,
    CockpitWorkspaceOperationContext context,
    List<CockpitWorkerResourceGrant> grants,
    CockpitWorkerResultSanitizer sanitizer,
  ) async {
    final pair = await _session(
      input,
      extra: const <String>{
        'commands',
        'timeoutMs',
        'profile',
        'failFast',
        'recording',
        'finalSnapshotProfile',
        'finalSnapshotOptions',
      },
      required: const <String>{'commands'},
    );
    _requireSessionGrant(pair.binding, context, grants);
    await _requireRunningApp(pair.binding);
    final commands = await _batchCommands(pair.input, pair.binding.sessionId);
    final app = await _registry.requireApp(pair.binding.appId);
    final recordingJson = pair.input.optionalObject('recording');
    final finalProfile = pair.input.optionalString(
      'finalSnapshotProfile',
      maximum: 32,
    );
    final finalOptions = pair.input.optionalObject('finalSnapshotOptions');
    final result = await runWorkerApplicationOperation(
      context: context,
      operation: () => _runBatch.run(
        CockpitRunBatchRequest(
          app: app.handle,
          commands: commands,
          defaultResultProfile: pair.input.profile(),
          failFast: pair.input.boolean('failFast', defaultValue: true),
          recording: recordingJson == null
              ? null
              : CockpitRecordingRequest.fromJson(recordingJson),
          finalSnapshotProfile: finalProfile == null
              ? null
              : CockpitInteractiveResultProfile.preset(
                  CockpitInteractiveResultProfileName.fromJson(finalProfile),
                ),
          finalSnapshotOptions: finalOptions == null
              ? null
              : CockpitSnapshotOptions.fromJson(finalOptions),
          defaultCommandTimeout: _commandTimeout(pair.input, context),
          cancellation: context.cancellation.whenCancelled,
        ),
      ),
    );
    return _sanitize(result.toJson(), pair.binding, sanitizer);
  }

  Future<Map<String, Object?>> _runShellOperation(
    Map<String, Object?> input,
    CockpitWorkspaceOperationContext context,
    List<CockpitWorkerResourceGrant> grants,
    CockpitWorkerResultSanitizer sanitizer,
  ) async {
    final values = CockpitWorkerApplicationInput(
      input,
      allowed: const <String>{'command', 'timeoutMs'},
      required: const <String>{'command'},
    );
    requireWorkerResourceGrant(
      context: context,
      grants: grants,
      kind: CockpitLeaseResourceKind.workspaceMutation,
      resourceId: cockpitCanonicalWorkspaceResourceId(workspaceId),
    );
    final raw = values.list('command', maximum: 128);
    if (raw.isEmpty) throw const FormatException('Shell command is empty.');
    final command = <String>[];
    for (var index = 0; index < raw.length; index += 1) {
      final value = workerString(
        raw[index],
        '\$.input.command[$index]',
        maximum: 4096,
      );
      if (p.isAbsolute(value) || value == '..' || value.startsWith('../')) {
        throw const FormatException(
          'Shell command cannot contain direct filesystem paths.',
        );
      }
      command.add(value);
    }
    final result = await runWorkerApplicationOperation(
      context: context,
      operation: () => _runShell.run(
        CockpitRunShellRequest(
          command: command,
          workingDirectory: workspaceRoot,
          timeout: boundedWorkerDuration(
            context: context,
            requestedMilliseconds: values.optionalInteger(
              'timeoutMs',
              minimum: 1,
              maximum: 300000,
            ),
            defaultValue: const Duration(seconds: 30),
            maximum: const Duration(minutes: 5),
          ),
        ),
      ),
    );
    return sanitizer.sanitize(result.toJson());
  }

  Future<Map<String, Object?>> _runSystemAction(
    Map<String, Object?> input,
    CockpitWorkspaceOperationContext context,
    List<CockpitWorkerResourceGrant> grants,
    CockpitWorkerResultSanitizer sanitizer,
  ) async {
    final values = CockpitWorkerApplicationInput(
      input,
      allowed: const <String>{
        'sessionId',
        'targetId',
        'action',
        'parameters',
        'timeoutMs',
      },
      required: const <String>{'action'},
    );
    final targetValue = values.optionalId('targetId');
    final sessionValue = values.optionalId('sessionId');
    if ((targetValue == null) == (sessionValue == null)) {
      throw const FormatException(
        'system.action requires exactly one of targetId or sessionId.',
      );
    }
    final session = sessionValue == null
        ? null
        : await _registry.requireSession(sessionValue);
    final targetId = session?.targetId ?? targetValue!;
    final target = await _targets.requireTarget(
      workspaceId: workspaceId,
      targetId: targetId,
    );
    requireWorkerResourceGrant(
      context: context,
      grants: grants,
      kind: CockpitLeaseResourceKind.device,
      resourceId: target.deviceResourceId,
    );
    final app = session == null
        ? await _registry.latestAppForTarget(targetId)
        : await _registry.requireApp(session.appId);
    final action = CockpitSystemControlAction.fromJson(
      values.string('action', maximum: 64),
    );
    final preparedParameters = await _systemActionParameters.prepare(
      action: action,
      platform: target.registration.platform,
      idempotencyKey: context.idempotencyKey,
      parameters:
          values.optionalObject('parameters') ?? const <String, Object?>{},
    );
    final capturesStdout = preparedParameters.capturedStdoutRole != null;
    // Diagnostic stdout actions (for example readUiTree) can target a native
    // app without a Flutter session. Keep their stdout inline so black-box
    // probes can inspect it. Binary/file artifacts still need an owning app
    // session because the worker must retain and publish their host path.
    final sessionId =
        preparedParameters.producedPath == null ||
            (capturesStdout && app == null)
        ? null
        : await _requireArtifactOwnerSession(app);
    final result = await runWorkerApplicationOperation(
      context: context,
      operation: () => _systemAction.run(
        CockpitSystemControlActionRequest(
          platform: target.registration.platform,
          deviceId: target.registration.deviceId,
          appId: app?.handle.platformAppId ?? target.registration.appId,
          processId: app?.handle.processId,
          metadata: <String, Object?>{
            if (target.registration.wdaUrl != null)
              'wdaUrl': target.registration.wdaUrl,
            if (target.registration.cdpUrl != null)
              'cdpUrl': target.registration.cdpUrl,
          },
          action: action,
          parameters: preparedParameters.parameters,
          timeout: boundedWorkerDuration(
            context: context,
            requestedMilliseconds: values.optionalInteger(
              'timeoutMs',
              minimum: 1,
              maximum: 120000,
            ),
            defaultValue: _systemActionDefaultTimeout(action),
            maximum: const Duration(minutes: 2),
          ),
        ),
      ),
    );
    if (!result.success) {
      throw CockpitApplicationServiceException(
        code: result.errorCode ?? 'systemActionFailed',
        message: result.errorMessage ?? '${action.name} failed.',
        details: <String, Object?>{
          'action': action.name,
          'availability': result.availability.name,
          if (result.strategy != null) 'strategy': result.strategy,
          'recommendedNextStep': result.recommendedNextStep,
        },
      );
    }
    final json = result.toJson();
    var producedPath = preparedParameters.producedPath;
    if (result.success && capturesStdout) {
      if (sessionId == null) {
        producedPath = null;
      } else {
        producedPath = await _systemActionParameters.writeCapturedStdout(
          preparedParameters,
          result.stdout ?? '',
        );
        json
          ..remove('stdout')
          ..['artifact'] = <String, Object?>{
            'role': preparedParameters.capturedStdoutRole,
            'relativePath': p.basename(producedPath),
          };
      }
    }
    if (result.success && producedPath != null) {
      json.putIfAbsent('sourceFilePath', () => producedPath);
    }
    // Keep the owning session on artifact-producing target actions so the CLI
    // can bind a short handle and materialize the verified artifact path. This
    // is especially important for black-box system targets, which are selected
    // by targetId rather than an existing development handle.
    if (sessionId != null) {
      json['sessionId'] = sessionId;
    }
    return sanitizer.sanitize(
      json,
      targetId: targetId,
      appId: app?.appId,
      sessionId: sessionId,
    );
  }

  Future<String> _requireArtifactOwnerSession(
    CockpitWorkerAppBinding? app,
  ) async {
    if (app == null) {
      throw const CockpitApplicationServiceException(
        code: 'workerSessionNotFound',
        message: 'Artifact-producing system actions require an active app.',
      );
    }
    return _registry.sessionIdForApp(app.appId);
  }

  Future<Map<String, Object?>> _reloadApp(
    Map<String, Object?> input,
    CockpitWorkspaceOperationContext context,
    List<CockpitWorkerResourceGrant> grants,
    CockpitWorkerResultSanitizer sanitizer,
  ) => _reloadOrRestart(input, context, grants, sanitizer, restart: false);

  Future<Map<String, Object?>> _restartApp(
    Map<String, Object?> input,
    CockpitWorkspaceOperationContext context,
    List<CockpitWorkerResourceGrant> grants,
    CockpitWorkerResultSanitizer sanitizer,
  ) => _reloadOrRestart(input, context, grants, sanitizer, restart: true);

  Future<Map<String, Object?>> _reloadOrRestart(
    Map<String, Object?> input,
    CockpitWorkspaceOperationContext context,
    List<CockpitWorkerResourceGrant> grants,
    CockpitWorkerResultSanitizer sanitizer, {
    required bool restart,
  }) async {
    final pair = await _session(input);
    _requireSessionGrant(pair.binding, context, grants);
    final app = await _registry.requireApp(pair.binding.appId);
    final handle = pair.binding.developmentHandle;
    if (handle == null) {
      throw CockpitApplicationServiceException(
        code: restart ? 'hotRestartUnavailable' : 'hotReloadUnavailable',
        message: restart
            ? 'Hot restart is only available for development apps.'
            : 'Hot reload is only available for development apps.',
      );
    }
    final snapshot = await runWorkerApplicationOperation(
      context: context,
      operation: () => _developmentRuntime.reload(
        handle,
        restart
            ? CockpitDevelopmentReloadMode.hotRestart
            : CockpitDevelopmentReloadMode.hotReload,
      ),
    );
    await _registry.updateDevelopmentSession(
      pair.binding.sessionId,
      snapshot.handle,
    );
    return _sanitize(
      <String, Object?>{
        'app': CockpitAppHandle.fromDevelopmentSession(
          snapshot.handle,
          supervisorLogPath: app.handle.supervisorLogPath,
        ).toJson(),
        'status': snapshot.status.toJson(),
      },
      pair.binding,
      sanitizer,
    );
  }

  Future<Map<String, Object?>> _waitIdleOperation(
    Map<String, Object?> input,
    CockpitWorkspaceOperationContext context,
    List<CockpitWorkerResourceGrant> grants,
    CockpitWorkerResultSanitizer sanitizer,
  ) async {
    final pair = await _session(
      input,
      extra: const <String>{'quietWindowMs', 'timeoutMs', 'includeNetworkIdle'},
    );
    _requireSessionGrant(pair.binding, context, grants);
    await _requireRunningApp(pair.binding);
    final app = await _registry.requireApp(pair.binding.appId);
    final timeout = boundedWorkerDuration(
      context: context,
      requestedMilliseconds: pair.input.optionalInteger(
        'timeoutMs',
        minimum: 1,
        maximum: 300000,
      ),
      defaultValue: const Duration(seconds: 30),
      maximum: const Duration(minutes: 5),
    );
    final quietWindow = Duration(
      milliseconds:
          pair.input.optionalInteger(
            'quietWindowMs',
            minimum: 50,
            maximum: 60000,
          ) ??
          500,
    );
    if (quietWindow > timeout) {
      throw const FormatException('UI quiet window exceeds wait timeout.');
    }
    final result = await runWorkerApplicationOperation(
      context: context,
      operation: () => _waitIdle.wait(
        CockpitWaitIdleRequest(
          app: app.handle,
          quietWindow: quietWindow,
          timeout: timeout,
          includeNetworkIdle: pair.input.boolean(
            'includeNetworkIdle',
            defaultValue: false,
          ),
        ),
      ),
    );
    return _sanitize(result.toJson(), pair.binding, sanitizer);
  }

  Future<Map<String, Object?>> _startRecordingOperation(
    Map<String, Object?> input,
    CockpitWorkspaceOperationContext context,
    List<CockpitWorkerResourceGrant> grants,
    CockpitWorkerResultSanitizer sanitizer,
  ) async {
    final pair = await _session(input, extra: const <String>{'recording'});
    requireWorkerResourceGrant(
      context: context,
      grants: grants,
      kind: CockpitLeaseResourceKind.recording,
      resourceId: pair.binding.resourceId,
    );
    await _requireRunningApp(pair.binding);
    final app = await _registry.requireApp(pair.binding.appId);
    final recordingJson = pair.input.optionalObject('recording');
    final result = await runWorkerApplicationOperation(
      context: context,
      operation: () => _startRecording.start(
        CockpitStartRecordingRequest(
          app: app.handle,
          recording: recordingJson == null
              ? const CockpitRecordingRequest(
                  purpose: CockpitRecordingPurpose.repro,
                  name: 'worker-recording',
                )
              : CockpitRecordingRequest.fromJson(recordingJson),
        ),
      ),
    );
    final recording = await _registry.recordRecording(
      sessionId: pair.binding.sessionId,
    );
    final sanitized = await _sanitize(
      result.toJson(),
      pair.binding,
      sanitizer,
      recordingId: recording.recordingId,
    );
    return sanitized..['recordingId'] = recording.recordingId;
  }

  Future<Map<String, Object?>> _resizeViewportOperation(
    Map<String, Object?> input,
    CockpitWorkspaceOperationContext context,
    List<CockpitWorkerResourceGrant> grants,
    CockpitWorkerResultSanitizer sanitizer,
  ) async {
    final pair = await _session(
      input,
      extra: const <String>{'width', 'height'},
      required: const <String>{'width', 'height'},
    );
    _requireSessionGrant(pair.binding, context, grants);
    await _requireRunningApp(pair.binding);
    final app = await _registry.requireApp(pair.binding.appId);
    final requestTimeout = context.deadline.difference(DateTime.now().toUtc());
    if (requestTimeout <= Duration.zero) {
      throw TimeoutException('Workspace operation deadline expired.');
    }
    final result = await runWorkerApplicationOperation(
      context: context,
      operation: () => _resizeViewport.resize(
        CockpitResizeViewportRequest(
          app: app.handle,
          width: pair.input.integer('width', minimum: 200, maximum: 8192),
          height: pair.input.integer('height', minimum: 200, maximum: 8192),
          timeout: requestTimeout,
        ),
      ),
    );
    return _sanitize(result.toJson(), pair.binding, sanitizer);
  }

  Future<Map<String, Object?>> _applyWorldOperation(
    Map<String, Object?> input,
    CockpitWorkspaceOperationContext context,
    List<CockpitWorkerResourceGrant> grants,
    CockpitWorkerResultSanitizer sanitizer,
  ) async {
    final pair = await _session(
      input,
      extra: const <String>{
        'schemaVersion',
        'world',
        'unmatchedPolicy',
        'environment',
        'http',
        'ws',
        'channel',
        'fixtures',
        'extensions',
        'persist',
        'sourceFile',
      },
      required: const <String>{'world'},
    );
    final sourceFile = pair.input.optionalString('sourceFile', maximum: 4096);
    final workspaceSandbox = CockpitWorkspaceFileSandbox(workspaceRoot);
    CockpitWorkspaceFileSandbox? fallbackSandbox;
    if (sourceFile != null) {
      final resolvedSource = workspaceSandbox.resolveFile(sourceFile);
      final sourceDir = p.dirname(resolvedSource.path);
      final canonicalWorkspace = p.normalize(
        Directory(workspaceRoot).resolveSymbolicLinksSync(),
      );
      if (!p.equals(sourceDir, canonicalWorkspace)) {
        fallbackSandbox = CockpitWorkspaceFileSandbox(sourceDir);
      }
    }
    final worldJson = Map<String, Object?>.of(input)
      ..remove('sessionId')
      ..remove('persist')
      ..remove('sourceFile');
    final parsed = CockpitWorld.fromJson(
      worldJson,
      path: r'$.input',
      requireSchemaVersion: false,
    );
    final resolved = await cockpitResolveWorldAssets(
      parsed,
      sandbox: workspaceSandbox,
      fallbackSandbox: fallbackSandbox,
      path: r'$.input',
    );
    final persist = pair.input.boolean('persist', defaultValue: true);
    return _changeWorld(
      pair,
      context,
      grants,
      sanitizer,
      change: (app, requestTimeout) => _world.apply(
        CockpitWorldApplyRequest(
          app: app,
          world: resolved.world,
          assets: resolved.assets,
          timeout: requestTimeout,
          persist: persist,
          cancellation: context.cancellation.whenCancelled,
        ),
      ),
      declare: persist
          ? () async => _worldDeclarations.declare(
              await _declarationKey(pair),
              resolved.world,
            )
          : null,
    );
  }

  Future<Map<String, Object?>> _clearWorldOperation(
    Map<String, Object?> input,
    CockpitWorkspaceOperationContext context,
    List<CockpitWorkerResourceGrant> grants,
    CockpitWorkerResultSanitizer sanitizer,
  ) async {
    final values = CockpitWorkerApplicationInput(
      input,
      allowed: const <String>{'sessionId', 'targetId', 'persist'},
    );
    final sessionId = values.optionalId('sessionId');
    final targetId = values.optionalId('targetId');
    if ((sessionId == null) == (targetId == null)) {
      throw const FormatException(
        'world.clear requires exactly one of sessionId or targetId.',
      );
    }
    final persist = values.boolean('persist', defaultValue: true);
    if (targetId != null) {
      final target = await _targets.requireTarget(
        workspaceId: workspaceId,
        targetId: targetId,
      );
      requireWorkerResourceGrant(
        context: context,
        grants: grants,
        kind: CockpitLeaseResourceKind.device,
        resourceId: target.deviceResourceId,
      );
      final key = cockpitWorldDeclarationKey(target.registration);
      final previous = await _worldDeclarations.worldOf(key);
      if (persist) {
        await _worldDeclarations.withdraw(key);
      }
      return sanitizer.sanitize(<String, Object?>{
        'changed': previous != null,
        'active': false,
        'offline': true,
      }, targetId: targetId);
    }
    final pair = await _session(input, extra: const <String>{'persist'});
    _requireSessionGrant(pair.binding, context, grants);
    final key = await _declarationKey(pair);
    final app = await _registry.requireApp(pair.binding.appId);
    final requestTimeout = context.deadline.difference(DateTime.now().toUtc());
    if (requestTimeout <= Duration.zero) {
      throw TimeoutException('Workspace operation deadline expired.');
    }
    try {
      await _requireRunningApp(pair.binding);
      final result = await runWorkerApplicationOperation(
        context: context,
        operation: () => _world.clear(
          CockpitWorldClearRequest(
            app: app.handle,
            timeout: requestTimeout,
            persist: persist,
            cancellation: context.cancellation.whenCancelled,
          ),
        ),
      );
      if (persist) {
        await _worldDeclarations.withdraw(key);
      }
      return await _sanitize(result.toJson(), pair.binding, sanitizer);
    } on CockpitApplicationServiceException catch (error) {
      if (!persist ||
          (error.code != 'remoteUnavailable' && error.code != 'appStopped')) {
        rethrow;
      }
      final previous = await _worldDeclarations.worldOf(key);
      await _worldDeclarations.withdraw(key);
      return _sanitize(
        <String, Object?>{
          'changed': previous != null,
          'active': false,
          'offline': true,
        },
        pair.binding,
        sanitizer,
      );
    }
  }

  Future<Map<String, Object?>> _worldStatusOperation(
    Map<String, Object?> input,
    CockpitWorkspaceOperationContext context,
    List<CockpitWorkerResourceGrant> grants,
    CockpitWorkerResultSanitizer sanitizer,
  ) async {
    final pair = await _session(input);
    _requireSessionGrant(pair.binding, context, grants, allowUnleased: true);
    await _requireRunningApp(pair.binding);
    final app = await _registry.requireApp(pair.binding.appId);
    final requestTimeout = context.deadline.difference(DateTime.now().toUtc());
    if (requestTimeout <= Duration.zero) {
      throw TimeoutException('Workspace operation deadline expired.');
    }
    final state = await runWorkerApplicationOperation(
      context: context,
      operation: () => _world.status(
        CockpitWorldStatusRequest(
          app: app.handle,
          timeout: requestTimeout,
          cancellation: context.cancellation.whenCancelled,
        ),
      ),
    );
    final output = state.toJson();
    final declared = await _declaredWorldName(pair, state);
    if (declared != null) {
      output['declaredWorld'] = declared;
    }
    return _sanitize(output, pair.binding, sanitizer);
  }

  Future<Map<String, Object?>> _changeWorld(
    _SessionInput pair,
    CockpitWorkspaceOperationContext context,
    List<CockpitWorkerResourceGrant> grants,
    CockpitWorkerResultSanitizer sanitizer, {
    required Future<CockpitWorldResult> Function(
      CockpitAppHandle app,
      Duration requestTimeout,
    )
    change,
    Future<void> Function()? declare,
  }) async {
    _requireSessionGrant(pair.binding, context, grants);
    await _requireRunningApp(pair.binding);
    final app = await _registry.requireApp(pair.binding.appId);
    final requestTimeout = context.deadline.difference(DateTime.now().toUtc());
    if (requestTimeout <= Duration.zero) {
      throw TimeoutException('Workspace operation deadline expired.');
    }
    final result = await runWorkerApplicationOperation(
      context: context,
      operation: () => change(app.handle, requestTimeout),
    );
    await declare?.call();
    return _sanitize(result.toJson(), pair.binding, sanitizer);
  }

  Future<String> _declarationKey(_SessionInput pair) async {
    final target = await _targets.requireTarget(
      workspaceId: workspaceId,
      targetId: pair.binding.targetId,
    );
    return cockpitWorldDeclarationKey(target.registration);
  }

  Future<String?> _declaredWorldName(
    _SessionInput pair,
    CockpitWorldState? state,
  ) async {
    final declared = await _worldDeclarations.worldOf(
      await _declarationKey(pair),
    );
    return declared == null || declared.world == state?.world
        ? null
        : declared.world;
  }

  Future<Map<String, Object?>> _recorderOperation(
    String kind,
    Map<String, Object?> input,
    CockpitWorkspaceOperationContext context,
    List<CockpitWorkerResourceGrant> grants,
    CockpitWorkerResultSanitizer sanitizer,
  ) async {
    final pair = await _session(
      input,
      extra: switch (kind) {
        'recorder.start' => const <String>{
          'name',
          'captureWorld',
          'worldCaptureConfig',
        },
        'recorder.steps' => const <String>{'after'},
        _ => const <String>{},
      },
    );
    // Reads arrive grant-less (no lease is acquired for read-only
    // operations), so they follow the inspect/logs allowUnleased convention;
    // the mutating kinds keep the strict session-grant requirement.
    _requireSessionGrant(
      pair.binding,
      context,
      grants,
      allowUnleased: kind == 'recorder.get' || kind == 'recorder.steps',
    );
    await _requireRunningApp(pair.binding);
    final app = await _registry.requireApp(pair.binding.appId);
    final requestTimeout = context.deadline.difference(DateTime.now().toUtc());
    if (requestTimeout <= Duration.zero) {
      throw TimeoutException('Workspace operation deadline expired.');
    }
    final sessionId = pair.binding.sessionId;
    final captureWorld = kind == 'recorder.start'
        ? pair.input.boolean('captureWorld', defaultValue: false)
        : false;
    final rawWorldConfig = kind == 'recorder.start'
        ? pair.input.optionalObject('worldCaptureConfig')
        : null;
    final parsedWorldConfig = rawWorldConfig == null
        ? null
        : CockpitWorldCaptureConfig.fromJson(rawWorldConfig);
    final result = await runWorkerApplicationOperation(
      context: context,
      operation: () async {
        if (kind == 'recorder.start') {
          _recorderWorldStates.remove(sessionId);
          Set<String> baselineIds = const <String>{};
          CockpitWorldCaptureConfig? effectiveConfig;
          if (captureWorld) {
            baselineIds = await _snapshotBaselineRequestIds(app.handle);
            final autoPorts = _loopbackPortsForApp(app.handle);
            effectiveConfig = CockpitWorldCaptureConfig(
              excludedHosts:
                  parsedWorldConfig?.excludedHosts ?? const <String>{},
              excludedPorts: <int>{
                ...?parsedWorldConfig?.excludedPorts,
                ...autoPorts,
              },
              includeBinary: parsedWorldConfig?.includeBinary ?? false,
              includeAssets: parsedWorldConfig?.includeAssets ?? false,
              maxInlineBodyBytes:
                  parsedWorldConfig?.maxInlineBodyBytes ??
                  cockpitWorldInlineBodyMaximumBytes,
              unmatchedPolicy:
                  parsedWorldConfig?.unmatchedPolicy ??
                  CockpitWorldUnmatchedPolicy.passthrough,
            );
          }
          final started = await _interactionRecorder.start(
            app.handle,
            name: pair.input.optionalString('name', maximum: 256),
            requestTimeout: requestTimeout,
          );
          if (captureWorld) {
            _recorderWorldStates[sessionId] = _RecorderWorldState(
              captureWorld: true,
              worldCaptureConfig: effectiveConfig!.toJson(),
              baselineRequestIds: baselineIds,
            );
            return <String, Object?>{
              ...started,
              'captureWorld': true,
              if (effectiveConfig.toJson().isNotEmpty)
                'worldCaptureConfig': effectiveConfig.toJson(),
              if (baselineIds.isNotEmpty)
                'baselineRequestIds': baselineIds.toList()..sort(),
            };
          }
          return started;
        }
        return switch (kind) {
          'recorder.pause' => _interactionRecorder.pause(
            app.handle,
            requestTimeout: requestTimeout,
          ),
          'recorder.resume' => _interactionRecorder.resume(
            app.handle,
            requestTimeout: requestTimeout,
          ),
          'recorder.stop' => _interactionRecorder.stop(
            app.handle,
            requestTimeout: requestTimeout,
          ),
          'recorder.get' => () async {
            final current = await _interactionRecorder.session(
              app.handle,
              requestTimeout: requestTimeout,
            );
            final state = _recorderWorldStates[sessionId];
            if (state == null || current['phase'] == 'idle') {
              return current;
            }
            return state.applyTo(current);
          }(),
          'recorder.steps' => _interactionRecorder.steps(
            app.handle,
            after:
                pair.input.optionalInteger(
                  'after',
                  minimum: 0,
                  maximum: 1000000,
                ) ??
                0,
            requestTimeout: requestTimeout,
          ),
          _ => () async {
            final exported = await _interactionRecorder.export(
              app.handle,
              requestTimeout: requestTimeout,
            );
            final state = _recorderWorldStates[sessionId];
            if (state == null) {
              return exported;
            }
            return state.applyTo(exported);
          }(),
        };
      },
    );
    return _sanitize(result, pair.binding, sanitizer);
  }

  Future<Set<String>> _snapshotBaselineRequestIds(CockpitAppHandle app) async {
    try {
      final read = await _readNetwork.read(
        CockpitReadNetworkRequest(
          baseUri: app.baseUri,
          authToken: app.authToken,
          includeEntries: true,
          maxEntries: 100,
        ),
      );
      return <String>{
        for (final entry in read.entries ?? const <CockpitNetworkEntry>[])
          entry.requestId,
      };
    } on CockpitApplicationServiceException {
      return const <String>{};
    }
  }

  Set<int> _loopbackPortsForApp(CockpitAppHandle app) {
    final ports = <int>{};
    void addPort(Uri? uri) {
      if (uri != null && uri.hasPort && uri.port > 0 && uri.port <= 65535) {
        ports.add(uri.port);
      }
    }

    addPort(app.baseUri);
    addPort(app.developmentSession?.supervisorBaseUri);
    addPort(app.developmentSession?.vmServiceUri);
    return ports;
  }

  Future<Map<String, Object?>> _stopRecordingOperation(
    Map<String, Object?> input,
    CockpitWorkspaceOperationContext context,
    List<CockpitWorkerResourceGrant> grants,
    CockpitWorkerResultSanitizer sanitizer,
  ) async {
    final values = CockpitWorkerApplicationInput(
      input,
      allowed: const <String>{'recordingId'},
      required: const <String>{'recordingId'},
    );
    final recording = await _registry.requireRecording(
      values.id('recordingId'),
    );
    requireWorkerResourceGrant(
      context: context,
      grants: grants,
      kind: CockpitLeaseResourceKind.recording,
      resourceId: recording.resourceId,
    );
    final session = await _registry.requireSession(recording.sessionId);
    final app = await _registry.requireApp(recording.appId);
    await _requireRunningApp(session);
    final result = await runWorkerApplicationOperation(
      context: context,
      operation: () =>
          _stopRecording.stop(CockpitStopRecordingRequest(app: app.handle)),
    );
    await _registry.removeRecording(recording.recordingId);
    final sanitized = await _sanitize(result.toJson(), session, sanitizer);
    return sanitized..['recordingId'] = recording.recordingId;
  }

  Future<_SessionInput> _session(
    Map<String, Object?> input, {
    Set<String> extra = const <String>{},
    Set<String> required = const <String>{},
  }) async {
    final values = CockpitWorkerApplicationInput(
      input,
      allowed: <String>{'sessionId', ...extra},
      required: <String>{'sessionId', ...required},
    );
    return _SessionInput(
      values,
      await _registry.requireSession(values.id('sessionId')),
    );
  }

  Future<List<CockpitRunBatchCommand>> _batchCommands(
    CockpitWorkerApplicationInput input,
    String sessionId,
  ) async {
    final raw = input.list('commands', maximum: 1000);
    if (raw.isEmpty) throw const FormatException('Command batch is empty.');
    final commands = <CockpitRunBatchCommand>[];
    for (var index = 0; index < raw.length; index += 1) {
      commands.add(await _batchCommand(raw[index], index, sessionId));
    }
    return commands;
  }

  Future<CockpitRunBatchCommand> _batchCommand(
    Object? value,
    int index,
    String sessionId,
  ) async {
    final path = '\$.input.commands[$index]';
    final json = workerObject(value, path);
    workerKeys(
      json,
      const <String>{
        'command',
        'profile',
        'snapshotOptions',
        'compareAgainstSnapshotRef',
      },
      path,
      required: const <String>{'command'},
    );
    final values = CockpitWorkerApplicationInput(
      json,
      allowed: const <String>{
        'command',
        'profile',
        'snapshotOptions',
        'compareAgainstSnapshotRef',
      },
      required: const <String>{'command'},
    );
    return CockpitRunBatchCommand(
      command: CockpitCommand.fromJson(values.object('command')),
      resultProfile: json['profile'] == null ? null : values.profile(),
      snapshotOptions: values.optionalSnapshotOptions(),
      compareAgainstSnapshotRef: await _registry.resolveSnapshotRef(
        sessionId: sessionId,
        snapshotRef: values.optionalId('compareAgainstSnapshotRef'),
      ),
    );
  }

  Duration _commandTimeout(
    CockpitWorkerApplicationInput input,
    CockpitWorkspaceOperationContext context,
  ) => boundedWorkerDuration(
    context: context,
    requestedMilliseconds: input.optionalInteger(
      'timeoutMs',
      minimum: 1,
      maximum: 300000,
    ),
    defaultValue: const Duration(seconds: 30),
    maximum: const Duration(minutes: 5),
  );

  void _requireSessionGrant(
    CockpitWorkerSessionBinding session,
    CockpitWorkspaceOperationContext context,
    List<CockpitWorkerResourceGrant> grants, {
    bool allowUnleased = false,
  }) {
    if (allowUnleased && grants.isEmpty) return;
    requireWorkerResourceGrant(
      context: context,
      grants: grants,
      kind: CockpitLeaseResourceKind.session,
      resourceId: session.resourceId,
    );
  }

  /// Pre-flights the app's control plane: operations in this family are
  /// served by an HTTP server on the app's main isolate, which never answers
  /// while the isolate is paused at a debugger.
  Future<void> _requireRunningApp(CockpitWorkerSessionBinding binding) {
    return requireWorkerRunningApp(
      binding: binding,
      pauseGuard: _appPauseGuard,
    );
  }

  Future<Map<String, Object?>> _sanitize(
    Map<String, Object?> result,
    CockpitWorkerSessionBinding session,
    CockpitWorkerResultSanitizer sanitizer, {
    String? recordingId,
  }) => sanitizer.sanitize(
    result,
    sessionId: session.sessionId,
    appId: session.appId,
    targetId: session.targetId,
    recordingId: recordingId,
  );
}

Duration _systemActionDefaultTimeout(CockpitSystemControlAction action) =>
    switch (action) {
      // Device introspection can be slow on a busy emulator or simulator;
      // allow a generous default while preserving the advertised 2-minute cap.
      CockpitSystemControlAction.readUiTree ||
      CockpitSystemControlAction.readProcessList ||
      CockpitSystemControlAction.readWindows ||
      CockpitSystemControlAction.readSystemState ||
      CockpitSystemControlAction.readDeviceInfo ||
      CockpitSystemControlAction.readFocusState ||
      CockpitSystemControlAction.readNotificationState ||
      CockpitSystemControlAction.readSystemLogs => const Duration(minutes: 1),
      _ => const Duration(seconds: 30),
    };

Map<String, Object?> cockpitWorkerInspectUiOutput(
  CockpitInspectUiResult result, {
  bool externalizeSnapshot = false,
}) => _boundedInspectOutput(
  result.toJson(),
  locator: result.locator,
  externalizeSnapshot: externalizeSnapshot,
);

Map<String, Object?> cockpitWorkerInspectSurfaceOutput(
  CockpitInspectSurfaceResult result, {
  bool externalizeSnapshot = false,
}) => _boundedInspectOutput(
  result.toJson(),
  locator: result.locator,
  externalizeSnapshot: externalizeSnapshot,
);

Map<String, Object?> _boundedInspectOutput(
  Map<String, Object?> output, {
  required Map<String, Object?>? locator,
  required bool externalizeSnapshot,
}) {
  if (locator != null || externalizeSnapshot) output.remove('snapshot');
  return output;
}

final class _SessionInput {
  const _SessionInput(this.input, this.binding);

  final CockpitWorkerApplicationInput input;
  final CockpitWorkerSessionBinding binding;
}

final class _RecorderWorldState {
  const _RecorderWorldState({
    required this.captureWorld,
    required this.worldCaptureConfig,
    required this.baselineRequestIds,
  });

  final bool captureWorld;
  final Map<String, Object?> worldCaptureConfig;
  final Set<String> baselineRequestIds;

  Map<String, Object?> applyTo(
    Map<String, Object?> payload,
  ) => <String, Object?>{
    ...payload,
    'captureWorld': captureWorld,
    if (worldCaptureConfig.isNotEmpty) 'worldCaptureConfig': worldCaptureConfig,
    if (baselineRequestIds.isNotEmpty)
      'baselineRequestIds': baselineRequestIds.toList()..sort(),
  };
}

String? _networkRequestId(String? value, String path) {
  if (value != null && !RegExp(r'^[1-9][0-9]{0,18}$').hasMatch(value)) {
    throw FormatException('$path must be a positive numeric request ID.');
  }
  return value;
}
