import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;

import '../adapters/cockpit_capture_adapter.dart';
import '../adapters/cockpit_recording_adapter.dart';
import '../capture/cockpit_adb_capture_adapter.dart';
import '../capture/cockpit_host_capture_adapter.dart';
import '../capture/cockpit_linux_capture_adapter.dart';
import '../capture/cockpit_macos_capture_adapter.dart';
import '../capture/cockpit_simctl_capture_adapter.dart';
import '../capture/cockpit_windows_capture_adapter.dart';
import '../capture/cockpit_wda_capture_adapter.dart';
import '../infrastructure/cockpit_process_manager.dart';
import '../platform/windows/cockpit_windows_native_input.dart';
import '../platform/windows/cockpit_windows_window_target.dart';
import '../platform/macos/cockpit_macos_application_activation.dart';
import '../recording/cockpit_adb_recording_adapter.dart';
import '../recording/cockpit_host_recording_adapter.dart';
import '../recording/cockpit_linux_recording_adapter.dart';
import '../recording/cockpit_macos_recording_adapter.dart';
import '../recording/cockpit_simctl_recording_adapter.dart';
import '../recording/cockpit_windows_recording_adapter.dart';
import 'cockpit_android_ui_automation_client.dart';
import 'cockpit_macos_accessibility_tree.dart';
import 'cockpit_system_control_adapter.dart';
import 'cockpit_ios_webdriver_agent_client.dart';
import 'cockpit_linux_at_spi_tree.dart';
import 'cockpit_web_cdp_client.dart';
import 'cockpit_system_control_parameters.dart';
import 'cockpit_system_control_service.dart';

export 'cockpit_system_control_action.dart';
export 'cockpit_system_control_profile.dart';

const String _cockpitAndroidInstrumentationTarget =
    'dev.cockpit.driver.test/androidx.test.runner.AndroidJUnitRunner';

typedef CockpitSystemControlRunActionFunction =
    Future<CockpitSystemControlActionResult> Function(
      CockpitSystemControlActionRequest request,
    );
typedef CockpitSystemControlCaptureAdapterFactory =
    CockpitCaptureAdapter? Function(CockpitSystemControlActionRequest request);
typedef CockpitSystemControlRecordingAdapterFactory =
    CockpitRecordingAdapter? Function(
      CockpitSystemControlActionRequest request,
    );
typedef CockpitIosWdaRunner =
    Future<String> Function(
      CockpitIosWdaCommand command, {
      required Duration timeout,
    });

final class CockpitSystemControlActionService {
  CockpitSystemControlActionService({
    CockpitProcessManager? processManager,
    CockpitSystemControlRegistry registry =
        const CockpitSystemControlRegistry(),
    CockpitSystemControlService? systemControlService,
    CockpitSystemControlCaptureAdapterFactory? captureAdapterFactory,
    CockpitSystemControlRecordingAdapterFactory? recordingAdapterFactory,
    CockpitAndroidUiAutomation? androidUiAutomation,
    CockpitIosWdaRunner? iosWdaRunner,
    CockpitMacosAccessibilityTreeReader? macosAccessibilityTreeReader,
    CockpitLinuxAtSpiTreeReader? linuxAtSpiTreeReader,
    CockpitWebCdpActionRunner? webCdpActionRunner,
    CockpitMacosSystemDialogHandler? macosSystemDialogHandler,
    CockpitMacosApplicationProcessIdResolver? macosApplicationProcessIdResolver,
    CockpitMacosApplicationFocusReader? macosApplicationFocusReader,
    CockpitMacosApplicationActivator? macosApplicationActivator,
    CockpitWindowsNativeInputExecutor? windowsNativeInputExecutor,
    CockpitWindowsFocusStateReader? windowsFocusStateReader,
  }) : _processManager = processManager ?? const LocalCockpitProcessManager(),
       _registry = registry,
       _systemControlService =
           systemControlService ??
           CockpitSystemControlService(
             processManager:
                 processManager ?? const LocalCockpitProcessManager(),
             registry: registry,
           ),
       _captureAdapterFactory =
           captureAdapterFactory ?? _defaultCaptureAdapterFor,
       _recordingAdapterFactory =
           recordingAdapterFactory ?? _defaultRecordingAdapterFor,
       _androidUiAutomation =
           androidUiAutomation ??
           CockpitAndroidUiAutomationClient(
             processManager:
                 processManager ?? const LocalCockpitProcessManager(),
           ),
       _iosWdaRunner = iosWdaRunner ?? CockpitIosWebDriverAgentClient().run,
       _macosAccessibilityTreeReader =
           macosAccessibilityTreeReader ?? cockpitReadMacosAccessibilityTree,
       _linuxAtSpiTreeReader =
           linuxAtSpiTreeReader ?? cockpitReadLinuxAtSpiTree,
       _webCdpActionRunner = webCdpActionRunner ?? cockpitRunWebCdpAction,
       _macosSystemDialogHandler =
           macosSystemDialogHandler ?? cockpitDismissMacosSystemDialog,
       _macosApplicationProcessIdResolver =
           macosApplicationProcessIdResolver ??
           (({required appId, required timeout}) =>
               cockpitResolveMacosApplicationProcessId(
                 appId: appId,
                 timeout: timeout,
                 processManager:
                     processManager ?? const LocalCockpitProcessManager(),
               )),
       _macosApplicationFocusReader =
           macosApplicationFocusReader ??
           (({required processId, required timeout}) =>
               cockpitReadMacosApplicationFocus(
                 processId: processId,
                 timeout: timeout,
                 processManager:
                     processManager ?? const LocalCockpitProcessManager(),
               )),
       _macosApplicationActivator =
           macosApplicationActivator ??
           (({required appId, required processId, required timeout}) =>
               cockpitActivateMacosApplication(
                 appId: appId,
                 processId: processId,
                 timeout: timeout,
                 processManager:
                     processManager ?? const LocalCockpitProcessManager(),
               )),
       _windowsNativeInputExecutor =
           windowsNativeInputExecutor ?? cockpitExecuteWindowsNativeInput,
       _windowsFocusStateReader =
           windowsFocusStateReader ?? cockpitReadWindowsFocusState;

  final CockpitProcessManager _processManager;
  final CockpitSystemControlRegistry _registry;
  final CockpitSystemControlService _systemControlService;
  final CockpitSystemControlCaptureAdapterFactory _captureAdapterFactory;
  final CockpitSystemControlRecordingAdapterFactory _recordingAdapterFactory;
  final CockpitAndroidUiAutomation _androidUiAutomation;
  final CockpitIosWdaRunner _iosWdaRunner;
  final CockpitMacosAccessibilityTreeReader _macosAccessibilityTreeReader;
  final CockpitLinuxAtSpiTreeReader _linuxAtSpiTreeReader;
  final CockpitWebCdpActionRunner _webCdpActionRunner;
  final CockpitMacosSystemDialogHandler _macosSystemDialogHandler;
  final CockpitMacosApplicationProcessIdResolver
  _macosApplicationProcessIdResolver;
  final CockpitMacosApplicationFocusReader _macosApplicationFocusReader;
  final CockpitMacosApplicationActivator _macosApplicationActivator;
  final CockpitWindowsNativeInputExecutor _windowsNativeInputExecutor;
  final CockpitWindowsFocusStateReader _windowsFocusStateReader;

  Future<CockpitSystemControlActionResult> run(
    CockpitSystemControlActionRequest request,
  ) async {
    final isEvidenceAction = const <CockpitSystemControlAction>{
      CockpitSystemControlAction.captureScreenshot,
      CockpitSystemControlAction.startRecording,
      CockpitSystemControlAction.stopRecording,
    }.contains(request.action);
    final resolvedRequest = isEvidenceAction
        ? await _resolveMacosEvidenceRequest(request)
        : request;
    final describe = await _systemControlService.describe(
      CockpitSystemControlDescribeRequest(
        platform: resolvedRequest.platform,
        deviceId: resolvedRequest.deviceId,
        appId: resolvedRequest.appId,
        processId: resolvedRequest.processId,
        metadata: resolvedRequest.metadata,
      ),
    );
    final profile = describe.profile;
    final capability = profile.capabilityFor(resolvedRequest.action);
    if (capability == null) {
      return _notExecutable(
        resolvedRequest,
        availability: CockpitSystemControlAvailability.unsupported,
        recommendedNextStep: 'readSystemCapabilities',
        errorCode: 'unsupportedSystemAction',
        errorMessage:
            '${resolvedRequest.action.name} is not declared for ${profile.platform}.',
      );
    }
    if (_isPhysicalIosRecording(resolvedRequest)) {
      return _unavailableRecordingResult(resolvedRequest, profile, capability);
    }
    // Capability discovery is intentionally read-only and uses a short WDA
    // probe. XCTest/WDA can report a transiently unavailable /status while it
    // is handing the foreground app to XCTest or rebuilding a snapshot. If a
    // caller supplied a valid WDA endpoint for a WDA-backed action, let the
    // action use its own full deadline; the driver response is authoritative.
    // This avoids turning a TOCTOU probe miss into a false hard block while
    // preserving blocked status in inspect/capability output.
    final attemptConfiguredWda = _canAttemptConfiguredWda(
      resolvedRequest,
      describe,
      capability,
    );
    if (capability.availability != CockpitSystemControlAvailability.available &&
        !attemptConfiguredWda) {
      final issue = _unavailableCapabilityIssue(
        resolvedRequest,
        describe,
        capability,
      );
      return _notExecutable(
        resolvedRequest,
        availability: capability.availability,
        recommendedNextStep: issue.next,
        errorCode: issue.code,
        errorMessage: issue.message,
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    }
    final payloadError = _validateDeclaredPayload(resolvedRequest, capability);
    if (payloadError != null) {
      return payloadError;
    }

    // Probe-discovered metadata (for example an auto-discovered WDA endpoint)
    // must reach command resolution and macro sub-steps.
    final effectiveMetadata =
        resolvedRequest.platform.trim().toLowerCase() == 'android' &&
            _androidUiAutomation is CockpitAndroidUiAutomationClient &&
            !describe.metadata.containsKey('androidDriverSetTextAvailable')
        ? <String, Object?>{
            ...describe.metadata,
            'androidDriverSetTextAvailable': true,
          }
        : describe.metadata;
    final effectiveRequest = CockpitSystemControlActionRequest(
      platform: resolvedRequest.platform,
      deviceId: resolvedRequest.deviceId,
      appId: resolvedRequest.appId,
      processId: resolvedRequest.processId,
      metadata: effectiveMetadata,
      action: resolvedRequest.action,
      parameters: resolvedRequest.parameters,
      timeout: resolvedRequest.timeout,
    );

    if (request.action == CockpitSystemControlAction.captureScreenshot) {
      return _captureScreenshot(effectiveRequest, profile, capability);
    }
    if (request.action == CockpitSystemControlAction.startRecording) {
      return _startRecording(effectiveRequest, profile, capability);
    }
    if (request.action == CockpitSystemControlAction.stopRecording) {
      return _stopRecording(effectiveRequest, profile, capability);
    }
    if (request.action == CockpitSystemControlAction.preparePermissions) {
      return _preparePermissions(effectiveRequest, profile, capability);
    }
    if (request.platform.trim().toLowerCase() == 'android' &&
        request.action == CockpitSystemControlAction.resolveBlockers) {
      return _resolveAndroidBlockers(effectiveRequest, profile, capability);
    }
    if (request.platform.trim().toLowerCase() == 'macos' &&
        request.action == CockpitSystemControlAction.resolveBlockers) {
      return _resolveMacosBlockers(effectiveRequest, profile, capability);
    }
    if (request.action == CockpitSystemControlAction.stabilizeForScreenshot) {
      return _stabilizeForScreenshot(effectiveRequest, profile, capability);
    }

    final command = _registry
        .resolve(request.platform)
        .resolveCommand(effectiveRequest);
    if (command.hasError) {
      return _notExecutable(
        request,
        availability: capability.availability,
        recommendedNextStep: _recommendedNextStepForCommandError(command),
        errorCode: command.errorCode,
        errorMessage: command.errorMessage,
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    }

    final executionCapability = attemptConfiguredWda
        ? _availableExecutionCapability(capability)
        : capability;
    return _runResolvedCommand(effectiveRequest, executionCapability, command);
  }

  bool _canAttemptConfiguredWda(
    CockpitSystemControlActionRequest request,
    CockpitSystemControlDescribeResult describe,
    CockpitSystemControlCapability capability,
  ) {
    if (request.platform.trim().toLowerCase() != 'ios' ||
        capability.availability ==
            CockpitSystemControlAvailability.unsupported ||
        !capability.strategy.startsWith('webdriveragent.')) {
      return false;
    }
    final rawUrl = describe.metadata['wdaUrl'];
    if (rawUrl is! String || rawUrl.trim().isEmpty) {
      return false;
    }
    final uri = Uri.tryParse(rawUrl.trim());
    return uri != null && uri.hasScheme && uri.host.isNotEmpty;
  }

  CockpitSystemControlCapability _availableExecutionCapability(
    CockpitSystemControlCapability capability,
  ) {
    if (capability.availability == CockpitSystemControlAvailability.available) {
      return capability;
    }
    return CockpitSystemControlCapability(
      action: capability.action,
      plane: capability.plane,
      availability: CockpitSystemControlAvailability.available,
      strategy: capability.strategy,
      groups: capability.groups,
      requires: capability.requires,
      limitations: capability.limitations,
      parameters: capability.parameters,
      fallbackActions: capability.fallbackActions,
    );
  }

  Future<CockpitSystemControlActionResult> _runWindowsFocusStateCommand(
    CockpitSystemControlActionRequest request,
    CockpitSystemControlCapability capability,
    CockpitResolvedSystemControlCommand command,
  ) async {
    try {
      final stdout = await _windowsFocusStateReader(
        timeout: request.timeout,
      ).timeout(request.timeout);
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: true,
        command: <String>[command.executable!, ...command.arguments],
        stdout: stdout,
        recommendedNextStep: _recommendedNextStepAfterSuccess(request.action),
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    } on TimeoutException {
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: false,
        command: <String>[command.executable!, ...command.arguments],
        recommendedNextStep: 'inspectWindowsFocus',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
        errorCode: 'systemActionTimedOut',
        errorMessage:
            'Windows focus inspection timed out after '
            '${request.timeout.inMilliseconds}ms.',
      );
    } on CockpitWindowsWindowException catch (error) {
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: false,
        command: <String>[command.executable!, ...command.arguments],
        recommendedNextStep: 'inspectWindowsFocus',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
        errorCode: error.code,
        errorMessage: error.message,
      );
    } on Object catch (error) {
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: false,
        command: <String>[command.executable!, ...command.arguments],
        recommendedNextStep: 'inspectWindowsFocus',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
        errorCode: 'windowsFocusInspectionFailed',
        errorMessage: 'Windows focus inspection failed: $error',
      );
    }
  }

  Future<CockpitSystemControlActionResult> _runWindowsNativeInputCommand(
    CockpitSystemControlActionRequest request,
    CockpitSystemControlCapability capability,
    CockpitResolvedSystemControlCommand command,
  ) async {
    try {
      await _windowsNativeInputExecutor(
        command.arguments,
        timeout: request.timeout,
      );
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: true,
        command: <String>[command.executable!, ...command.arguments],
        recommendedNextStep: 'continueSystemAutomation',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    } on TimeoutException {
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: false,
        command: <String>[command.executable!, ...command.arguments],
        recommendedNextStep: 'inspectWindowsInput',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
        errorCode: 'systemActionTimedOut',
        errorMessage:
            'Windows input timed out after ${request.timeout.inMilliseconds}ms.',
      );
    } on CockpitWindowsWindowException catch (error) {
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: false,
        command: <String>[command.executable!, ...command.arguments],
        recommendedNextStep: 'inspectWindowsInput',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
        errorCode: error.code,
        errorMessage: error.message,
      );
    } on FormatException catch (error) {
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: false,
        command: <String>[command.executable!, ...command.arguments],
        recommendedNextStep: 'inspectWindowsInput',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
        errorCode: 'invalidWindowsInput',
        errorMessage: error.message,
      );
    } on Object catch (error) {
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: false,
        command: <String>[command.executable!, ...command.arguments],
        recommendedNextStep: 'inspectWindowsInput',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
        errorCode: 'windowsInputFailed',
        errorMessage: 'Windows input failed: $error',
      );
    }
  }

  Future<CockpitSystemControlActionResult> _runMacosAccessibilityTreeCommand(
    CockpitSystemControlActionRequest request,
    CockpitSystemControlCapability capability,
    CockpitResolvedSystemControlCommand command,
  ) async {
    final stopwatch = Stopwatch()..start();
    Duration remaining() {
      final value = request.timeout - stopwatch.elapsed;
      if (value <= Duration.zero) {
        throw TimeoutException('macOS accessibility deadline elapsed.');
      }
      return value;
    }

    try {
      if (command.arguments.length != 4) {
        throw const CockpitMacosAccessibilityException(
          code: 'invalidMacosAccessibilityRequest',
          message: 'macOS accessibility command arguments are invalid.',
        );
      }
      final maxDepth = int.parse(command.arguments[2]);
      final maxNodes = int.parse(command.arguments[3]);
      final processId =
          request.processId ??
          await _macosApplicationProcessIdResolver(
            appId: request.appId!,
            timeout: remaining(),
          );
      final stdout = await _macosAccessibilityTreeReader(
        processId: processId,
        maxDepth: maxDepth,
        maxNodes: maxNodes,
        timeout: remaining(),
      ).timeout(remaining());
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: processId,
        action: request.action,
        availability: capability.availability,
        success: true,
        stdout: stdout,
        recommendedNextStep: 'resolveNativeLocator',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    } on TimeoutException {
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: false,
        errorCode: 'systemActionTimedOut',
        errorMessage:
            'macOS accessibility timed out after '
            '${request.timeout.inMilliseconds}ms.',
        recommendedNextStep: 'inspectMacosAccessibility',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    } on CockpitMacosAccessibilityException catch (error) {
      final permissionDenied = const <String>{
        'macosAccessibilityPermissionDenied',
        'macosAccessibilityPermissionStale',
      }.contains(error.code);
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: permissionDenied
            ? CockpitSystemControlAvailability.blocked
            : capability.availability,
        success: false,
        errorCode: error.code,
        errorMessage: error.message,
        recommendedNextStep: permissionDenied
            ? 'grantAccessibilityPermission'
            : 'inspectMacosAccessibility',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    } on Object catch (error) {
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: false,
        errorCode: 'macosAccessibilityFailed',
        errorMessage: 'macOS accessibility failed: $error',
        recommendedNextStep: 'inspectMacosAccessibility',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    }
  }

  Future<CockpitSystemControlActionResult> _runLinuxAtSpiTreeCommand(
    CockpitSystemControlActionRequest request,
    CockpitSystemControlCapability capability,
    CockpitResolvedSystemControlCommand command,
  ) async {
    try {
      if (command.arguments.length != 2) {
        throw const CockpitLinuxAtSpiException(
          'invalidLinuxAtSpiRequest',
          'Linux AT-SPI command arguments are invalid.',
        );
      }
      final stdout = await _linuxAtSpiTreeReader(
        appId: request.appId,
        processId: request.processId,
        maxDepth: int.parse(command.arguments[0]),
        maxNodes: int.parse(command.arguments[1]),
        timeout: request.timeout,
      ).timeout(request.timeout);
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: true,
        stdout: stdout,
        recommendedNextStep: 'resolveNativeLocator',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    } on TimeoutException {
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: false,
        errorCode: 'systemActionTimedOut',
        errorMessage:
            'Linux AT-SPI timed out after ${request.timeout.inMilliseconds}ms.',
        recommendedNextStep: 'inspectLinuxAtSpi',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    } on CockpitLinuxAtSpiException catch (error) {
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: false,
        errorCode: error.code,
        errorMessage: error.message,
        recommendedNextStep: 'inspectLinuxAtSpi',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    } on Object catch (error) {
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: false,
        errorCode: 'linuxAtSpiReadFailed',
        errorMessage: 'Linux AT-SPI failed: $error',
        recommendedNextStep: 'inspectLinuxAtSpi',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    }
  }

  Future<CockpitSystemControlActionResult> _runWebCdpCommand(
    CockpitSystemControlActionRequest request,
    CockpitSystemControlCapability capability,
  ) async {
    final webSocketUrl = request.metadata['cdpWebSocketUrl'];
    if (webSocketUrl is! String || webSocketUrl.trim().isEmpty) {
      return _notExecutable(
        request,
        availability: CockpitSystemControlAvailability.blocked,
        recommendedNextStep: 'configureCdpEndpoint',
        errorCode: 'cdpEndpointUnavailable',
        errorMessage:
            'The selected browser page has no reachable CDP endpoint.',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    }
    try {
      final result = await _webCdpActionRunner(
        webSocketUrl: webSocketUrl,
        action: request.action,
        parameters: request.parameters,
        timeout: request.timeout,
      ).timeout(request.timeout);
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: true,
        stdout: result.stdout,
        changed: result.changed,
        recommendedNextStep:
            request.action == CockpitSystemControlAction.readUiTree
            ? 'resolveNativeLocator'
            : 'readSystemState',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    } on TimeoutException {
      return _notExecutable(
        request,
        availability: capability.availability,
        recommendedNextStep: 'inspectCdpEndpoint',
        errorCode: 'systemActionTimedOut',
        errorMessage:
            'Chromium CDP action timed out after ${request.timeout.inMilliseconds}ms.',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    } on CockpitWebCdpException catch (error) {
      return _notExecutable(
        request,
        availability: capability.availability,
        recommendedNextStep: 'inspectCdpEndpoint',
        errorCode: error.code,
        errorMessage: error.message,
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    } on Object catch (error) {
      return _notExecutable(
        request,
        availability: capability.availability,
        recommendedNextStep: 'inspectCdpEndpoint',
        errorCode: 'webCdpActionFailed',
        errorMessage: 'Chromium CDP action failed: $error',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    }
  }

  Future<CockpitSystemControlActionResult> _runMacosSystemDialogCommand(
    CockpitSystemControlActionRequest request,
    CockpitSystemControlCapability capability,
    CockpitResolvedSystemControlCommand command,
  ) async {
    final stopwatch = Stopwatch()..start();
    Duration remaining() {
      final value = request.timeout - stopwatch.elapsed;
      if (value <= Duration.zero) {
        throw TimeoutException('macOS system dialog deadline elapsed.');
      }
      return value;
    }

    try {
      if (command.arguments.length != 1) {
        throw const CockpitMacosAccessibilityException(
          code: 'invalidMacosSystemDialogRequest',
          message: 'macOS system dialog command arguments are invalid.',
        );
      }
      final processId =
          request.processId ??
          await _macosApplicationProcessIdResolver(
            appId: request.appId!,
            timeout: remaining(),
          );
      final stdout = await _macosSystemDialogHandler(
        processId: processId,
        decision: command.arguments.single,
        timeout: remaining(),
      ).timeout(remaining());
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: processId,
        action: request.action,
        availability: capability.availability,
        success: true,
        stdout: stdout,
        recommendedNextStep: 'readPostActionState',
        changed: _macosDialogWasHandled(stdout),
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    } on TimeoutException {
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: false,
        errorCode: 'systemActionTimedOut',
        errorMessage:
            'macOS system dialog action timed out after '
            '${request.timeout.inMilliseconds}ms.',
        recommendedNextStep: 'inspectMacosSystemDialog',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    } on CockpitMacosAccessibilityException catch (error) {
      final permissionDenied = const <String>{
        'macosAccessibilityPermissionDenied',
        'macosAccessibilityPermissionStale',
      }.contains(error.code);
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: permissionDenied
            ? CockpitSystemControlAvailability.blocked
            : capability.availability,
        success: false,
        errorCode: error.code,
        errorMessage: error.message,
        recommendedNextStep: permissionDenied
            ? 'grantAccessibilityPermission'
            : 'inspectMacosSystemDialog',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    } on Object catch (error) {
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: false,
        errorCode: 'macosAccessibilityFailed',
        errorMessage: 'macOS system dialog action failed: $error',
        recommendedNextStep: 'inspectMacosSystemDialog',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    }
  }

  Future<CockpitSystemControlActionResult> _preparePermissions(
    CockpitSystemControlActionRequest request,
    CockpitSystemControlProfile profile,
    CockpitSystemControlCapability capability,
  ) async {
    final permissions = cockpitReadSystemControlStringListParameter(
      request.parameters,
      'permissions',
    );
    final mode = cockpitReadSystemControlStringParameter(
      request.parameters,
      'mode',
      allowedValues: const <String>['grant', 'revoke', 'reset'],
    );
    final recover = cockpitReadSystemControlBoolParameter(
      request.parameters,
      'recover',
    );
    final appId = cockpitReadSystemControlStringParameter(
      request.parameters,
      'appId',
    );
    final packageId = cockpitReadSystemControlStringParameter(
      request.parameters,
      'packageId',
    );
    if (permissions.isInvalid ||
        mode.isInvalid ||
        recover.isInvalid ||
        appId.isInvalid ||
        packageId.isInvalid) {
      return _invalidEvidencePayload(
        request,
        capability,
        'preparePermissions accepts permissions, mode, recover, appId, and packageId parameters declared by system capabilities.',
      );
    }
    if (!permissions.isValid || permissions.value!.isEmpty) {
      return _notExecutable(
        request,
        availability: capability.availability,
        recommendedNextStep: 'fixActionPayload',
        errorCode: 'missingSystemActionParameter',
        errorMessage: 'preparePermissions requires at least one permission.',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    }

    final normalizedMode = mode.value ?? 'grant';
    final permissionAction = switch (normalizedMode) {
      'grant' => CockpitSystemControlAction.grantPermission,
      'revoke' => CockpitSystemControlAction.revokePermission,
      'reset' => CockpitSystemControlAction.resetPermission,
      _ => CockpitSystemControlAction.grantPermission,
    };
    final steps = <_SystemMacroStep>[];
    for (final permission in permissions.value!) {
      final trimmed = permission.trim();
      if (trimmed.isEmpty) {
        continue;
      }
      steps.add(
        _SystemMacroStep(
          action: permissionAction,
          parameters: <String, Object?>{
            ..._macroTargetParameters(request),
            'permission': trimmed,
          },
          label: '${permissionAction.name}:$trimmed',
        ),
      );
    }
    if (steps.isEmpty) {
      return _notExecutable(
        request,
        availability: capability.availability,
        recommendedNextStep: 'fixActionPayload',
        errorCode: 'missingSystemActionParameter',
        errorMessage: 'preparePermissions requires non-empty permissions.',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    }
    if (recover.value ?? true) {
      steps.add(
        _SystemMacroStep(
          action: CockpitSystemControlAction.recoverToApp,
          parameters: _macroTargetParameters(request),
        ),
      );
    }
    return _runMacroSteps(
      request,
      profile,
      capability,
      steps: steps,
      recommendedNextStepOnSuccess: 'readPostActionState',
    );
  }

  Future<CockpitSystemControlActionResult> _resolveAndroidBlockers(
    CockpitSystemControlActionRequest request,
    CockpitSystemControlProfile profile,
    CockpitSystemControlCapability capability,
  ) async {
    final decision = cockpitReadSystemControlStringParameter(
      request.parameters,
      'decision',
      allowedValues: const <String>['accept', 'dismiss'],
    );
    final dismissKeyboard = cockpitReadSystemControlBoolParameter(
      request.parameters,
      'dismissKeyboard',
    );
    if (decision.isInvalid || dismissKeyboard.isInvalid) {
      return _notExecutable(
        request,
        availability: capability.availability,
        recommendedNextStep: 'fixActionPayload',
        errorCode: 'invalidSystemActionParameter',
        errorMessage:
            'Android recovery accepts decision as accept or dismiss and dismissKeyboard as a boolean.',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    }
    final requestAppId = request.appId?.trim();
    final target = requestAppId != null && requestAppId.isNotEmpty
        ? CockpitSystemControlStringParameter.valid(requestAppId)
        : cockpitReadFirstSystemControlStringParameter(
            request.parameters,
            const <String>['packageId', 'appId'],
          );
    if (!target.isValid) {
      return _notExecutable(
        request,
        availability: capability.availability,
        recommendedNextStep: 'fixActionPayload',
        errorCode: target.isInvalid
            ? 'invalidSystemActionParameter'
            : 'missingSystemActionParameter',
        errorMessage: target.isInvalid
            ? 'resolveBlockers requires a string packageId or appId.'
            : 'resolveBlockers requires --app-id, packageId, or appId.',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    }
    final probe = await _probeAndroidBlockers(request);
    final keyboardRequested = dismissKeyboard.value ?? false;
    final shouldDismissKeyboard =
        keyboardRequested &&
        (!probe.reliable || probe.keyboardVisible != false);
    final appFocused = probe.focusPackage == target.value;
    if (probe.reliable && appFocused && !shouldDismissKeyboard) {
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: true,
        stdout: const JsonEncoder.withIndent(
          '  ',
        ).convert(<String, Object?>{'focus': 'app', 'steps': <Object?>[]}),
        recommendedNextStep: 'readPostActionState',
        changed: false,
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    }
    final shouldProbeDialog =
        !probe.reliable || _isAndroidSystemDialogPackage(probe.focusPackage);
    final shouldCollapse =
        !probe.reliable ||
        !appFocused ||
        _isAndroidSystemUiPackage(probe.focusPackage);
    final shouldRecover = !probe.reliable || !appFocused;
    return _runMacroSteps(
      request,
      profile,
      capability,
      steps: <_SystemMacroStep>[
        if (shouldProbeDialog)
          _SystemMacroStep(
            action: CockpitSystemControlAction.dismissSystemDialog,
            parameters: <String, Object?>{
              'decision': decision.value ?? 'dismiss',
            },
            optional: true,
          ),
        if (shouldDismissKeyboard)
          const _SystemMacroStep(
            action: CockpitSystemControlAction.dismissKeyboard,
            optional: true,
          ),
        if (shouldCollapse)
          const _SystemMacroStep(
            action: CockpitSystemControlAction.collapseSystemUi,
            optional: true,
          ),
        if (shouldRecover)
          _SystemMacroStep(
            action: CockpitSystemControlAction.recoverToApp,
            parameters: <String, Object?>{'packageId': target.value!},
          ),
      ],
      recommendedNextStepOnSuccess: 'readPostActionState',
      changed: true,
    );
  }

  Future<CockpitSystemControlActionResult> _resolveMacosBlockers(
    CockpitSystemControlActionRequest request,
    CockpitSystemControlProfile profile,
    CockpitSystemControlCapability capability,
  ) async {
    final stopwatch = Stopwatch()..start();
    Duration remaining() {
      final value = request.timeout - stopwatch.elapsed;
      if (value <= Duration.zero) {
        throw TimeoutException('macOS recovery deadline elapsed.');
      }
      return value;
    }

    final dismissKeyboard = cockpitReadSystemControlBoolParameter(
      request.parameters,
      'dismissKeyboard',
    );
    final decision = cockpitReadSystemControlStringParameter(
      request.parameters,
      'decision',
      allowedValues: const <String>['accept', 'dismiss'],
    );
    if (decision.isInvalid || dismissKeyboard.isInvalid) {
      return _notExecutable(
        request,
        availability: capability.availability,
        recommendedNextStep: 'fixActionPayload',
        errorCode: 'invalidSystemActionParameter',
        errorMessage:
            'macOS recovery accepts decision as accept or dismiss and dismissKeyboard as a boolean.',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    }
    if (dismissKeyboard.value == true) {
      return _notExecutable(
        request,
        availability: capability.availability,
        recommendedNextStep: 'useFlutterFocusControl',
        errorCode: 'unsupportedSystemActionParameter',
        errorMessage:
            'macOS recovery does not use a global keyboard dismissal action.',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    }
    try {
      final processId =
          request.processId ??
          await _macosApplicationProcessIdResolver(
            appId: request.appId!,
            timeout: remaining(),
          );
      final focus = await _macosApplicationFocusReader(
        processId: processId,
        timeout: remaining(),
      );
      if (focus.targetFrontmost && !decision.isPresent) {
        return _macosRecoveryResult(
          request,
          capability,
          processId: processId,
          success: true,
          changed: false,
          steps: const <CockpitSystemControlActionResult>[],
        );
      }
      if (focus.targetFrontmost) {
        final dialogRequest = CockpitSystemControlActionRequest(
          platform: request.platform,
          deviceId: request.deviceId,
          appId: request.appId,
          processId: processId,
          metadata: request.metadata,
          action: CockpitSystemControlAction.dismissSystemDialog,
          parameters: <String, Object?>{'decision': decision.value!},
          timeout: remaining(),
        );
        final dialogCapability = profile.capabilityFor(
          CockpitSystemControlAction.dismissSystemDialog,
        )!;
        final dialogCommand = _registry
            .resolve(request.platform)
            .resolveCommand(dialogRequest);
        final dialogResult = await _runResolvedCommand(
          dialogRequest,
          dialogCapability,
          dialogCommand,
        );
        return _macosRecoveryResult(
          request,
          capability,
          processId: processId,
          success: dialogResult.success,
          changed: dialogResult.success ? dialogResult.changed : null,
          steps: <CockpitSystemControlActionResult>[dialogResult],
          availability: dialogResult.availability,
          recommendedNextStep: dialogResult.success
              ? null
              : dialogResult.recommendedNextStep,
          errorCode: dialogResult.errorCode,
          errorMessage: dialogResult.errorMessage,
        );
      }
      if (focus.sessionLocked) {
        return _notExecutable(
          request,
          availability: CockpitSystemControlAvailability.blocked,
          recommendedNextStep: 'unlockMacosSession',
          errorCode: 'macosSessionLocked',
          errorMessage:
              'The macOS login window or screen saver owns the foreground; unlock the session before native recovery.',
          strategy: capability.strategy,
          requires: capability.requires,
          limitations: capability.limitations,
        );
      }
      final activationRequest = CockpitSystemControlActionRequest(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: processId,
        metadata: request.metadata,
        action: CockpitSystemControlAction.recoverToApp,
        parameters: _macroTargetParameters(request),
        timeout: remaining(),
      );
      final activationCapability = profile.capabilityFor(
        CockpitSystemControlAction.recoverToApp,
      )!;
      final activationCommand = _registry
          .resolve(request.platform)
          .resolveCommand(activationRequest);
      final activationResult = await _runResolvedCommand(
        activationRequest,
        activationCapability,
        activationCommand,
      );
      return _macosRecoveryResult(
        request,
        capability,
        processId: processId,
        success: activationResult.success,
        changed: activationResult.success ? true : null,
        steps: <CockpitSystemControlActionResult>[activationResult],
        availability: activationResult.availability,
        recommendedNextStep: activationResult.success
            ? null
            : activationResult.recommendedNextStep,
        errorCode: activationResult.errorCode,
        errorMessage: activationResult.errorMessage,
      );
    } on TimeoutException {
      return _notExecutable(
        request,
        availability: capability.availability,
        recommendedNextStep: 'inspectMacosRecovery',
        errorCode: 'systemActionTimedOut',
        errorMessage:
            'macOS recovery timed out after ${request.timeout.inMilliseconds}ms.',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    } on CockpitMacosAccessibilityException catch (error) {
      return _notExecutable(
        request,
        availability: capability.availability,
        recommendedNextStep: 'inspectMacosRecovery',
        errorCode: error.code,
        errorMessage: error.message,
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    } on Object catch (error) {
      return _notExecutable(
        request,
        availability: capability.availability,
        recommendedNextStep: 'inspectMacosRecovery',
        errorCode: 'macosRecoveryFailed',
        errorMessage: 'macOS recovery failed: $error',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    }
  }

  CockpitSystemControlActionResult _macosRecoveryResult(
    CockpitSystemControlActionRequest request,
    CockpitSystemControlCapability capability, {
    required int processId,
    required bool success,
    required bool? changed,
    required List<CockpitSystemControlActionResult> steps,
    CockpitSystemControlAvailability? availability,
    String? recommendedNextStep,
    String? errorCode,
    String? errorMessage,
  }) => CockpitSystemControlActionResult(
    platform: request.platform,
    deviceId: request.deviceId,
    appId: request.appId,
    processId: processId,
    action: request.action,
    availability: availability ?? capability.availability,
    success: success,
    stdout: jsonEncode(<String, Object?>{
      'steps': steps
          .map(
            (step) => <String, Object?>{
              'action': step.action.name,
              'success': step.success,
              if (step.stdout != null && step.stdout!.isNotEmpty)
                'stdout': step.stdout,
              if (step.errorCode != null) 'errorCode': step.errorCode,
              if (step.errorMessage != null) 'errorMessage': step.errorMessage,
            },
          )
          .toList(growable: false),
    }),
    recommendedNextStep:
        recommendedNextStep ??
        (success ? 'readPostActionState' : 'inspectSystemMacroFailure'),
    changed: changed,
    strategy: capability.strategy,
    requires: capability.requires,
    limitations: capability.limitations,
    errorCode: errorCode,
    errorMessage: errorMessage,
  );

  Future<_AndroidBlockerProbe> _probeAndroidBlockers(
    CockpitSystemControlActionRequest request,
  ) async {
    final deviceId = request.deviceId;
    if (deviceId == null || deviceId.trim().isEmpty) {
      return const _AndroidBlockerProbe.unavailable();
    }
    final timeout = request.timeout < const Duration(seconds: 3)
        ? request.timeout
        : const Duration(seconds: 3);
    try {
      // `dumpsys input_method` is intentionally omitted because Android 16
      // emulator builds can block indefinitely inside that service dump.
      final windowResult = await _processManager
          .run('adb', <String>['-s', deviceId, 'shell', 'dumpsys', 'window'])
          .timeout(timeout);
      if (windowResult.exitCode != 0) {
        return const _AndroidBlockerProbe.unavailable();
      }
      final windowOutput = _systemProcessOutputText(windowResult.stdout);
      final focusPackage = _androidFocusedPackage(windowOutput);
      return _AndroidBlockerProbe(
        reliable: focusPackage != null,
        focusPackage: focusPackage,
        keyboardVisible: null,
      );
    } on Object {
      return const _AndroidBlockerProbe.unavailable();
    }
  }

  Future<CockpitSystemControlActionResult> _stabilizeForScreenshot(
    CockpitSystemControlActionRequest request,
    CockpitSystemControlProfile profile,
    CockpitSystemControlCapability capability,
  ) async {
    final dismissKeyboard = cockpitReadSystemControlBoolParameter(
      request.parameters,
      'dismissKeyboard',
    );
    final collapseSystemUi = cockpitReadSystemControlBoolParameter(
      request.parameters,
      'collapseSystemUi',
    );
    final recover = cockpitReadSystemControlBoolParameter(
      request.parameters,
      'recover',
    );
    final orientation = cockpitReadSystemControlStringParameter(
      request.parameters,
      'orientation',
      allowedValues: const <String>[
        'portrait',
        'landscape',
        'reversePortrait',
        'reverseLandscape',
        'auto',
      ],
    );
    final statusBar = cockpitReadSystemControlStringParameter(
      request.parameters,
      'statusBar',
      allowedValues: const <String>['default', 'clear', 'stable'],
    );
    final time = cockpitReadSystemControlStringParameter(
      request.parameters,
      'time',
    );
    final appearance = cockpitReadSystemControlStringParameter(
      request.parameters,
      'appearance',
      allowedValues: const <String>['light', 'dark', 'auto'],
    );
    final appId = cockpitReadSystemControlStringParameter(
      request.parameters,
      'appId',
    );
    final packageId = cockpitReadSystemControlStringParameter(
      request.parameters,
      'packageId',
    );
    if (dismissKeyboard.isInvalid ||
        collapseSystemUi.isInvalid ||
        recover.isInvalid ||
        orientation.isInvalid ||
        statusBar.isInvalid ||
        time.isInvalid ||
        appearance.isInvalid ||
        appId.isInvalid ||
        packageId.isInvalid) {
      return _invalidEvidencePayload(
        request,
        capability,
        'stabilizeForScreenshot accepts dismissKeyboard, collapseSystemUi, recover, orientation, statusBar, time, appearance, appId, and packageId parameters declared by system capabilities.',
      );
    }

    final steps = <_SystemMacroStep>[];
    if (dismissKeyboard.value ?? true) {
      steps.add(
        const _SystemMacroStep(
          action: CockpitSystemControlAction.dismissKeyboard,
          optional: true,
        ),
      );
    }
    if (collapseSystemUi.value ?? true) {
      steps.add(
        const _SystemMacroStep(
          action: CockpitSystemControlAction.collapseSystemUi,
          optional: true,
        ),
      );
    }
    if (orientation.value != null && orientation.value != 'auto') {
      steps.add(
        _SystemMacroStep(
          action: CockpitSystemControlAction.setOrientation,
          parameters: <String, Object?>{'orientation': orientation.value},
          optional: true,
        ),
      );
    }
    if (appearance.value != null && appearance.value != 'auto') {
      steps.add(
        _SystemMacroStep(
          action: CockpitSystemControlAction.setAppearance,
          parameters: <String, Object?>{'appearance': appearance.value},
          optional: true,
        ),
      );
    }
    switch (statusBar.value) {
      case 'clear':
        steps.add(
          const _SystemMacroStep(
            action: CockpitSystemControlAction.clearStatusBar,
            optional: true,
          ),
        );
      case 'stable':
        steps.add(
          _SystemMacroStep(
            action: CockpitSystemControlAction.setStatusBar,
            parameters: <String, Object?>{
              'time': time.value ?? '9:41',
              'dataNetwork': 'wifi',
              'wifiMode': 'active',
              'wifiBars': 3,
              'cellularMode': 'active',
              'cellularBars': 4,
              'batteryState': 'charged',
              'batteryLevel': 100,
            },
            optional: true,
          ),
        );
      case 'default':
      case null:
        break;
    }
    if (recover.value ?? true) {
      steps.add(
        _SystemMacroStep(
          action: CockpitSystemControlAction.recoverToApp,
          parameters: _macroTargetParameters(request),
          optional: true,
        ),
      );
    }
    return _runMacroSteps(
      request,
      profile,
      capability,
      steps: steps,
      recommendedNextStepOnSuccess: 'captureScreenshot',
    );
  }

  Future<CockpitSystemControlActionResult> _runAndroidUiAutomationCommand(
    CockpitSystemControlActionRequest request,
    CockpitSystemControlCapability capability,
    CockpitResolvedSystemControlCommand command,
  ) async {
    final arguments = command.arguments;
    final deviceId = arguments.first;
    final action = arguments[1];
    final appId = action == 'dismissSystemDialog' && arguments.length > 2
        ? (arguments.length > 3 ? arguments[3] : null)
        : null;
    final testMethod = switch (action) {
      'readUiTree' => 'dumpUiTree',
      'dismissSystemDialog' => 'tapSystemDialog',
      'tapNotification' => 'tapNotification',
      _ => action,
    };
    final visibleCommand = <String>[
      'adb',
      '-s',
      deviceId,
      'shell',
      'am',
      'instrument',
      '-e',
      'class',
      'dev.cockpit.driver.CockpitDriverTest#$testMethod',
      if (appId != null && appId.isNotEmpty) ...<String>['-e', 'appId', appId],
      _cockpitAndroidInstrumentationTarget,
    ];
    try {
      final stdout = switch (action) {
        'readUiTree' => await _androidUiAutomation.readUiTree(
          deviceId: deviceId,
          maxDepth: int.parse(arguments[2]),
          maxNodes: int.parse(arguments[3]),
          timeout: request.timeout,
        ),
        'dismissSystemDialog' => await _androidUiAutomation.dismissSystemDialog(
          deviceId: deviceId,
          decision: arguments[2],
          appId: appId,
          timeout: request.timeout,
        ),
        'tapNotification' => await _androidUiAutomation.tapNotification(
          deviceId: deviceId,
          text: arguments[2],
          timeout: request.timeout,
        ),
        'setText' => switch (_androidUiAutomation) {
          final CockpitAndroidUiAutomationClient client => await client.setText(
            deviceId: deviceId,
            text: utf8.decode(base64Decode(arguments[2])),
            timeout: request.timeout,
          ),
          _ => throw StateError(
            'Android UI Automation setText is unavailable for the active client.',
          ),
        },
        _ => throw StateError(
          'Unsupported Android UI Automation action $action.',
        ),
      };
      final succeeded =
          action == 'readUiTree' ||
          action == 'setText' ||
          _androidAutomationHandled(stdout);
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: succeeded,
        command: visibleCommand,
        stdout: stdout,
        recommendedNextStep: action == 'readUiTree'
            ? 'resolveNativeLocator'
            : succeeded
            ? 'readPostActionState'
            : 'inspectAndroidUiTree',
        strategy: action == 'setText'
            ? 'cockpit.androidx.uiautomator.set-text'
            : capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
        errorCode: succeeded
            ? null
            : action == 'dismissSystemDialog'
            ? 'systemDialogNotFound'
            : 'notificationNotFound',
        errorMessage: succeeded
            ? null
            : action == 'dismissSystemDialog'
            ? 'No actionable Android system dialog was found.'
            : 'No matching Android notification was found.',
      );
    } on TimeoutException {
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: false,
        command: visibleCommand,
        recommendedNextStep: 'inspectAndroidDriverFailure',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
        errorCode: 'systemActionTimedOut',
        errorMessage:
            'Android UI Automation timed out after ${request.timeout.inMilliseconds}ms.',
      );
    } on Object catch (error) {
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: false,
        command: visibleCommand,
        recommendedNextStep: 'inspectAndroidDriverFailure',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
        errorCode: 'systemActionProcessFailed',
        errorMessage: _describeSystemControlError(error),
      );
    }
  }

  Future<CockpitSystemControlActionResult> _runIosWebDriverAgentCommand(
    CockpitSystemControlActionRequest request,
    CockpitSystemControlCapability capability,
    CockpitResolvedSystemControlCommand command,
  ) async {
    try {
      final stdout = await _iosWdaRunner(
        CockpitIosWebDriverAgentClient.commandFromArguments(command.arguments),
        timeout: request.timeout,
      );
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: true,
        command: <String>[command.executable!, ...command.arguments],
        stdout: stdout,
        recommendedNextStep: 'readPostActionState',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    } on Object catch (error) {
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: false,
        command: <String>[command.executable!, ...command.arguments],
        recommendedNextStep: 'inspectWebDriverAgentFailure',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
        errorCode: 'webDriverAgentActionFailed',
        errorMessage: _describeSystemControlError(error),
      );
    }
  }

  CockpitSystemControlActionResult? _validateDeclaredPayload(
    CockpitSystemControlActionRequest request,
    CockpitSystemControlCapability capability,
  ) {
    final parametersByName = <String, CockpitSystemControlParameter>{
      for (final parameter in capability.parameters) parameter.name: parameter,
    };
    for (final entry in request.parameters.entries) {
      final parameter = parametersByName[entry.key];
      if (parameter == null) {
        return _notExecutable(
          request,
          availability: capability.availability,
          recommendedNextStep: 'fixActionPayload',
          errorCode: 'invalidSystemActionParameter',
          errorMessage:
              '${request.action.name} does not accept parameter ${entry.key}. Use read-system-capabilities parameters.',
          strategy: capability.strategy,
          requires: capability.requires,
          limitations: capability.limitations,
        );
      }
      final typeErrorMessage = _validateSystemControlValueType(
        request.action,
        parameter,
        entry.value,
      );
      if (typeErrorMessage != null) {
        return _notExecutable(
          request,
          availability: capability.availability,
          recommendedNextStep: 'fixActionPayload',
          errorCode: 'invalidSystemActionParameter',
          errorMessage: typeErrorMessage,
          strategy: capability.strategy,
          requires: capability.requires,
          limitations: capability.limitations,
        );
      }
      final errorMessage = _validateSystemControlAllowedValue(
        request.action,
        parameter,
        entry.value,
      );
      if (errorMessage != null) {
        return _notExecutable(
          request,
          availability: capability.availability,
          recommendedNextStep: 'fixActionPayload',
          errorCode: 'invalidSystemActionParameter',
          errorMessage: errorMessage,
          strategy: capability.strategy,
          requires: capability.requires,
          limitations: capability.limitations,
        );
      }
    }
    for (final parameter in capability.parameters) {
      if (!parameter.required) {
        continue;
      }
      if (_isSystemControlParameterAbsent(
        request.parameters[parameter.name],
        parameter,
      )) {
        return _notExecutable(
          request,
          availability: capability.availability,
          recommendedNextStep: 'fixActionPayload',
          errorCode: 'missingSystemActionParameter',
          errorMessage:
              '${request.action.name} requires ${parameter.name}. Use read-system-capabilities parameters.',
          strategy: capability.strategy,
          requires: capability.requires,
          limitations: capability.limitations,
        );
      }
    }
    return null;
  }

  Future<CockpitSystemControlActionResult> _captureScreenshot(
    CockpitSystemControlActionRequest request,
    CockpitSystemControlProfile profile,
    CockpitSystemControlCapability capability,
  ) async {
    final name = cockpitReadSystemControlStringParameter(
      request.parameters,
      'name',
    );
    final outputPath = cockpitReadSystemControlStringParameter(
      request.parameters,
      'outputPath',
    );
    if (name.isInvalid || outputPath.isInvalid) {
      return _invalidEvidencePayload(
        request,
        capability,
        'captureScreenshot accepts string name and outputPath parameters.',
      );
    }
    if (request.platform.trim().toLowerCase() == 'web' &&
        request.metadata['webCdpAvailable'] == true) {
      final webSocketUrl = request.metadata['cdpWebSocketUrl'];
      if (webSocketUrl is String && webSocketUrl.trim().isNotEmpty) {
        return _captureWebCdpScreenshot(
          request,
          capability,
          webSocketUrl: webSocketUrl.trim(),
          name: name.value ?? 'system-screenshot',
          outputPath: outputPath.value,
        );
      }
    }
    final adapter = _captureAdapterFactory(request);
    if (adapter == null) {
      return _notExecutable(
        request,
        availability: CockpitSystemControlAvailability.blocked,
        recommendedNextStep: profile.recommendedNextStep,
        errorCode: 'systemCaptureUnavailable',
        errorMessage:
            'No capture adapter is available for ${request.platform}.',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    }

    try {
      final execution = await adapter.capture(
        CockpitCommand(
          commandId: 'system-capture-screenshot',
          commandType: CockpitCommandType.captureScreenshot,
          timeoutMs: request.timeout.inMilliseconds,
          screenshotRequest: CockpitScreenshotRequest(
            reason: CockpitScreenshotReason.acceptance,
            name: name.value ?? 'system-screenshot',
          ),
        ),
      );
      final result = execution.result;
      final artifact = result.artifacts.isEmpty ? null : result.artifacts.first;
      final sourcePath = artifact == null
          ? null
          : execution.artifactSourcePaths[artifact.relativePath];
      if (result.success && (sourcePath == null || sourcePath.isEmpty)) {
        return CockpitSystemControlActionResult(
          platform: request.platform,
          deviceId: request.deviceId,
          appId: request.appId,
          processId: request.processId,
          action: request.action,
          availability: capability.availability,
          success: false,
          recommendedNextStep: 'inspectCaptureFailure',
          errorCode: 'systemCaptureMissingArtifact',
          errorMessage:
              'Capture adapter reported success without a source artifact path.',
          strategy: capability.strategy,
          requires: capability.requires,
          limitations: capability.limitations,
          artifact: artifact?.toJson(),
        );
      }
      String? finalSourcePath = sourcePath;
      if (result.success && sourcePath != null && outputPath.value != null) {
        finalSourcePath = await _copyArtifactToOutputPath(
          sourcePath: sourcePath,
          outputPath: outputPath.value!,
        );
      }
      final screenRecordingDenied =
          !result.success &&
          request.platform == 'macos' &&
          result.error?.details['permission'] == 'screenRecording';

      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: screenRecordingDenied
            ? CockpitSystemControlAvailability.blocked
            : capability.availability,
        success: result.success,
        recommendedNextStep: result.success
            ? 'readPostActionState'
            : screenRecordingDenied
            ? 'grantScreenRecordingPermission'
            : 'inspectCaptureFailure',
        errorCode: result.success
            ? null
            : screenRecordingDenied
            ? 'systemScreenRecordingPermissionDenied'
            : 'systemCaptureFailed',
        errorMessage: result.error?.message,
        errorDetails: <String, Object?>{
          if (result.error case final error?) 'driverError': error.toJson(),
        },
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
        artifact: artifact?.toJson(),
        sourceFilePath: finalSourcePath,
      );
    } on Object catch (error) {
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: false,
        recommendedNextStep: 'inspectCaptureFailure',
        errorCode: 'systemCaptureFailed',
        errorMessage: _describeSystemControlError(error),
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    }
  }

  Future<CockpitSystemControlActionResult> _startRecording(
    CockpitSystemControlActionRequest request,
    CockpitSystemControlProfile profile,
    CockpitSystemControlCapability capability,
  ) async {
    final recordingRequest = _recordingRequestFromParameters(
      request.parameters,
    );
    if (recordingRequest == null) {
      return _invalidEvidencePayload(
        request,
        capability,
        'startRecording accepts string name, purpose, mode, and layer parameters declared by system capabilities.',
      );
    }
    final adapter = _recordingAdapterFactory(request);
    if (adapter == null) {
      return _unavailableRecordingResult(request, profile, capability);
    }

    try {
      final recordingSession = await adapter.startRecording(recordingRequest);
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: true,
        recommendedNextStep: 'runFlowThenStopRecording',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
        recordingSession: recordingSession.toJson(),
      );
    } on Object catch (error) {
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: false,
        recommendedNextStep: 'inspectRecordingFailure',
        errorCode: 'systemRecordingFailed',
        errorMessage: _describeSystemControlError(error),
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    }
  }

  Future<CockpitSystemControlActionResult> _stopRecording(
    CockpitSystemControlActionRequest request,
    CockpitSystemControlProfile profile,
    CockpitSystemControlCapability capability,
  ) async {
    final outputPath = cockpitReadSystemControlStringParameter(
      request.parameters,
      'outputPath',
    );
    if (outputPath.isInvalid) {
      return _invalidEvidencePayload(
        request,
        capability,
        'stopRecording accepts a string outputPath parameter.',
      );
    }
    final adapter = _recordingAdapterFactory(request);
    if (adapter == null) {
      return _unavailableRecordingResult(request, profile, capability);
    }

    try {
      final recordingResult = await adapter.stopRecording();
      final success = recordingResult.state == CockpitRecordingState.completed;
      var finalSourcePath = recordingResult.sourceFilePath;
      if (success && (finalSourcePath == null || finalSourcePath.isEmpty)) {
        return CockpitSystemControlActionResult(
          platform: request.platform,
          deviceId: request.deviceId,
          appId: request.appId,
          processId: request.processId,
          action: request.action,
          availability: capability.availability,
          success: false,
          recommendedNextStep: 'inspectRecordingFailure',
          errorCode: 'systemRecordingMissingArtifact',
          errorMessage:
              'Recording adapter reported completion without a source file path.',
          strategy: capability.strategy,
          requires: capability.requires,
          limitations: capability.limitations,
          artifact: recordingResult.artifact?.toJson(),
          recordingResult: recordingResult.toJson(),
        );
      }
      if (success && finalSourcePath != null && outputPath.value != null) {
        finalSourcePath = await _copyArtifactToOutputPath(
          sourcePath: finalSourcePath,
          outputPath: outputPath.value!,
        );
      }
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: success,
        recommendedNextStep: success
            ? 'readPostActionState'
            : 'inspectRecordingFailure',
        errorCode: success ? null : 'systemRecordingFailed',
        errorMessage: recordingResult.failureReason,
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
        artifact: recordingResult.artifact?.toJson(),
        sourceFilePath: finalSourcePath,
        recordingResult: finalSourcePath == recordingResult.sourceFilePath
            ? recordingResult.toJson()
            : recordingResult
                  .copyWith(sourceFilePath: finalSourcePath)
                  .toJson(),
      );
    } on Object catch (error) {
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: false,
        recommendedNextStep: 'inspectRecordingFailure',
        errorCode: 'systemRecordingFailed',
        errorMessage: _describeSystemControlError(error),
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    }
  }

  Future<CockpitSystemControlActionResult> _captureWebCdpScreenshot(
    CockpitSystemControlActionRequest request,
    CockpitSystemControlCapability capability, {
    required String webSocketUrl,
    required String name,
    String? outputPath,
  }) async {
    final stopwatch = Stopwatch()..start();
    final command = CockpitCommand(
      commandId: 'system-capture-screenshot',
      commandType: CockpitCommandType.captureScreenshot,
      timeoutMs: request.timeout.inMilliseconds,
      screenshotRequest: CockpitScreenshotRequest(
        reason: CockpitScreenshotReason.acceptance,
        name: name,
      ),
    );
    final artifact = cockpitCaptureArtifactForRequest(
      command.screenshotRequest!,
    );
    File? outputFile;
    try {
      final result = await _webCdpActionRunner(
        webSocketUrl: webSocketUrl,
        action: CockpitSystemControlAction.captureScreenshot,
        parameters: const <String, Object?>{},
        timeout: request.timeout,
      ).timeout(request.timeout);
      final encoded = result.stdout;
      if (encoded == null || encoded.trim().isEmpty) {
        return CockpitSystemControlActionResult(
          platform: request.platform,
          deviceId: request.deviceId,
          appId: request.appId,
          processId: request.processId,
          action: request.action,
          availability: capability.availability,
          success: false,
          recommendedNextStep: 'inspectCaptureFailure',
          errorCode: 'systemCaptureFailed',
          errorMessage: 'Chromium CDP returned an empty screenshot payload.',
          strategy: 'browser.cdp.captureScreenshot',
          requires: capability.requires,
          limitations: capability.limitations,
        );
      }
      final bytes = base64Decode(encoded.trim());
      outputFile = await cockpitCreateCaptureTempFile(
        cockpitCaptureFileName(name),
      );
      await outputFile.parent.create(recursive: true);
      await outputFile.writeAsBytes(bytes, flush: true);
      final execution = await cockpitValidateHostCaptureOutput(
        command: command,
        artifact: artifact,
        durationMs: stopwatch.elapsedMilliseconds,
        outputFile: outputFile,
        captureDescription: 'Chromium CDP screenshot',
      );
      if (!execution.result.success) {
        return CockpitSystemControlActionResult(
          platform: request.platform,
          deviceId: request.deviceId,
          appId: request.appId,
          processId: request.processId,
          action: request.action,
          availability: capability.availability,
          success: false,
          recommendedNextStep: 'inspectCaptureFailure',
          errorCode: 'systemCaptureFailed',
          errorMessage: execution.result.error?.message,
          errorDetails: <String, Object?>{
            if (execution.result.error case final error?)
              'driverError': error.toJson(),
          },
          strategy: 'browser.cdp.captureScreenshot',
          requires: capability.requires,
          limitations: capability.limitations,
        );
      }
      final finalSourcePath = outputPath == null
          ? outputFile.path
          : await _copyArtifactToOutputPath(
              sourcePath: outputFile.path,
              outputPath: outputPath,
            );
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: true,
        recommendedNextStep: 'readPostActionState',
        strategy: 'browser.cdp.captureScreenshot',
        requires: capability.requires,
        limitations: capability.limitations,
        artifact: artifact.toJson(),
        sourceFilePath: finalSourcePath,
      );
    } on TimeoutException {
      if (outputFile != null) await cockpitDeleteCaptureTempFile(outputFile);
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: false,
        recommendedNextStep: 'inspectCdpEndpoint',
        errorCode: 'systemActionTimedOut',
        errorMessage:
            'Chromium CDP screenshot timed out after '
            '${request.timeout.inMilliseconds}ms.',
        strategy: 'browser.cdp.captureScreenshot',
        requires: capability.requires,
        limitations: capability.limitations,
      );
    } on Object catch (error) {
      if (outputFile != null) await cockpitDeleteCaptureTempFile(outputFile);
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: false,
        recommendedNextStep: 'inspectCaptureFailure',
        errorCode: 'systemCaptureFailed',
        errorMessage: _describeSystemControlError(error),
        strategy: 'browser.cdp.captureScreenshot',
        requires: capability.requires,
        limitations: capability.limitations,
      );
    }
  }

  Future<CockpitSystemControlActionRequest> _resolveMacosEvidenceRequest(
    CockpitSystemControlActionRequest request,
  ) async {
    final platform = request.platform.trim().toLowerCase();
    final isMacosHostEvidence =
        platform == 'macos' || (platform == 'web' && Platform.isMacOS);
    if (!isMacosHostEvidence) return request;
    final appId = request.appId?.trim();
    if (appId != null && appId.isNotEmpty) return request;
    final processId = request.processId;
    if (processId == null || processId <= 0) return request;
    String? resolved;
    for (final key in const <String>['appId', 'bundleId']) {
      final candidate = request.metadata[key];
      if (candidate is String && candidate.trim().isNotEmpty) {
        resolved = candidate.trim();
        break;
      }
    }
    if (resolved == null && Platform.isMacOS) {
      final probeTimeout = request.timeout < const Duration(seconds: 2)
          ? request.timeout
          : const Duration(seconds: 2);
      try {
        final result = await _processManager
            .run('osascript', <String>[
              '-l',
              'JavaScript',
              '-e',
              _resolveMacosBundleIdScript,
              '$processId',
            ])
            .timeout(probeTimeout);
        if (result.exitCode == 0) {
          final bundleId = _systemProcessOutputText(result.stdout).trim();
          if (bundleId.isNotEmpty) resolved = bundleId;
        }
      } on Object {
        // Fall through to _windowAppIdFor when the PID has no bundle id.
      }
    }
    if (resolved == null) return request;
    return CockpitSystemControlActionRequest(
      platform: request.platform,
      deviceId: request.deviceId,
      appId: resolved,
      processId: request.processId,
      metadata: request.metadata,
      action: request.action,
      parameters: request.parameters,
      timeout: request.timeout,
    );
  }

  bool _isPhysicalIosRecording(CockpitSystemControlActionRequest request) {
    if (request.action != CockpitSystemControlAction.startRecording &&
        request.action != CockpitSystemControlAction.stopRecording) {
      return false;
    }
    final deviceId = request.deviceId?.trim();
    return request.platform.trim().toLowerCase() == 'ios' &&
        deviceId != null &&
        deviceId.isNotEmpty &&
        !_looksLikeIosSimulatorDeviceId(deviceId);
  }

  CockpitSystemControlActionResult _unavailableRecordingResult(
    CockpitSystemControlActionRequest request,
    CockpitSystemControlProfile profile,
    CockpitSystemControlCapability capability,
  ) {
    if (_isPhysicalIosRecording(request)) {
      return _notExecutable(
        request,
        availability: CockpitSystemControlAvailability.unsupported,
        recommendedNextStep: 'useIosSimulatorOrCaptureScreenshot',
        errorCode: 'iosPhysicalRecordingUnsupported',
        errorMessage:
            'Physical iOS device recording is not supported (simctl is Simulator-only).',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    }
    return _notExecutable(
      request,
      availability: CockpitSystemControlAvailability.blocked,
      recommendedNextStep: profile.recommendedNextStep,
      errorCode: 'systemRecordingUnavailable',
      errorMessage:
          'No recording adapter is available for ${request.platform}.',
      strategy: capability.strategy,
      requires: capability.requires,
      limitations: capability.limitations,
    );
  }

  CockpitSystemControlActionResult _notExecutable(
    CockpitSystemControlActionRequest request, {
    required CockpitSystemControlAvailability availability,
    required String recommendedNextStep,
    required String? errorCode,
    required String? errorMessage,
    String? strategy,
    List<String> requires = const <String>[],
    List<String> limitations = const <String>[],
  }) {
    return CockpitSystemControlActionResult(
      platform: request.platform,
      deviceId: request.deviceId,
      appId: request.appId,
      processId: request.processId,
      action: request.action,
      availability: availability,
      success: false,
      recommendedNextStep: recommendedNextStep,
      errorCode: errorCode,
      errorMessage: errorMessage,
      strategy: strategy,
      requires: requires,
      limitations: limitations,
    );
  }

  ({String code, String message, String next}) _unavailableCapabilityIssue(
    CockpitSystemControlActionRequest request,
    CockpitSystemControlDescribeResult describe,
    CockpitSystemControlCapability capability,
  ) {
    if (request.platform.trim().toLowerCase() == 'android' &&
        describe.metadata['androidDeviceReachable'] == false) {
      final deviceId = request.deviceId?.trim();
      final reason = _boundedFailureReason(
        describe.metadata['androidDeviceFailureReason'],
      );
      final state = _boundedFailureReason(
        describe.metadata['androidDeviceState'],
      );
      final detail =
          reason ??
          (state == null ? 'adb device not ready' : 'adb state $state');
      return (
        code: 'androidDeviceUnavailable',
        message:
            'Android device ${deviceId == null || deviceId.isEmpty ? '<unknown>' : deviceId} is unavailable: $detail.',
        next: 'connectAndroidDevice',
      );
    }
    return (
      code: 'systemActionNotAvailable',
      message:
          '${request.action.name} is ${capability.availability.name} on ${describe.profile.platform}.',
      next: describe.profile.recommendedNextStep,
    );
  }

  String? _boundedFailureReason(Object? value) {
    if (value is! String) {
      return null;
    }
    final normalized = value.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (normalized.isEmpty) {
      return null;
    }
    return normalized.length <= 160
        ? normalized
        : '${normalized.substring(0, 157)}...';
  }

  Future<CockpitSystemControlActionResult> _runMacroSteps(
    CockpitSystemControlActionRequest request,
    CockpitSystemControlProfile profile,
    CockpitSystemControlCapability capability, {
    required List<_SystemMacroStep> steps,
    required String recommendedNextStepOnSuccess,
    bool? changed,
  }) async {
    final stepResults = <Map<String, Object?>>[];
    var success = true;
    String? errorCode;
    String? errorMessage;
    for (final step in steps) {
      final stepCapability = profile.capabilityFor(step.action);
      if (stepCapability == null ||
          stepCapability.availability !=
              CockpitSystemControlAvailability.available) {
        final availability =
            stepCapability?.availability ??
            CockpitSystemControlAvailability.unsupported;
        final skipped = <String, Object?>{
          'label': step.label ?? step.action.name,
          'action': step.action.name,
          'availability': availability.name,
          'success': step.optional,
          'skipped': true,
          if (stepCapability != null) 'strategy': stepCapability.strategy,
          if (stepCapability?.requires.isNotEmpty ?? false)
            'requires': stepCapability!.requires,
          if (stepCapability?.limitations.isNotEmpty ?? false)
            'limitations': stepCapability!.limitations,
        };
        stepResults.add(skipped);
        if (!step.optional) {
          success = false;
          errorCode = 'systemMacroStepNotAvailable';
          errorMessage =
              '${step.action.name} is ${availability.name} on ${profile.platform}.';
          break;
        }
        continue;
      }
      final subRequest = CockpitSystemControlActionRequest(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        metadata: request.metadata,
        action: step.action,
        parameters: <String, Object?>{...step.parameters},
        timeout: request.timeout,
      );
      final payloadError = _validateDeclaredPayload(subRequest, stepCapability);
      if (payloadError != null) {
        stepResults.add(<String, Object?>{
          'label': step.label ?? step.action.name,
          'action': step.action.name,
          'availability': stepCapability.availability.name,
          'success': false,
          if (step.optional) 'optional': true,
          'errorCode': payloadError.errorCode,
          'errorMessage': payloadError.errorMessage,
        });
        if (step.optional) {
          continue;
        }
        success = false;
        errorCode = payloadError.errorCode;
        errorMessage = payloadError.errorMessage;
        break;
      }
      final command = _registry
          .resolve(request.platform)
          .resolveCommand(subRequest);
      if (command.hasError) {
        stepResults.add(<String, Object?>{
          'label': step.label ?? step.action.name,
          'action': step.action.name,
          'availability': stepCapability.availability.name,
          'success': false,
          if (step.optional) 'optional': true,
          'errorCode': command.errorCode,
          'errorMessage': command.errorMessage,
        });
        if (step.optional) {
          continue;
        }
        success = false;
        errorCode = command.errorCode;
        errorMessage = command.errorMessage;
        break;
      }
      final stepResult = await _runResolvedCommand(
        subRequest,
        stepCapability,
        command,
      );
      stepResults.add(<String, Object?>{
        'label': step.label ?? step.action.name,
        'action': step.action.name,
        'availability': stepResult.availability.name,
        'success': stepResult.success,
        if (step.optional) 'optional': true,
        if (stepResult.strategy != null) 'strategy': stepResult.strategy,
        if (stepResult.command.isNotEmpty) 'command': stepResult.command,
        if (stepResult.exitCode != null) 'exitCode': stepResult.exitCode,
        if (stepResult.stdout != null && stepResult.stdout!.isNotEmpty)
          'stdout': stepResult.stdout,
        if (stepResult.stderr != null && stepResult.stderr!.isNotEmpty)
          'stderr': stepResult.stderr,
        if (stepResult.errorCode != null) 'errorCode': stepResult.errorCode,
        if (stepResult.errorMessage != null)
          'errorMessage': stepResult.errorMessage,
      });
      if (!stepResult.success) {
        if (step.optional) {
          continue;
        }
        success = false;
        errorCode = stepResult.errorCode ?? 'systemMacroStepFailed';
        errorMessage =
            stepResult.errorMessage ??
            '${step.action.name} failed during ${request.action.name}.';
        break;
      }
    }
    return CockpitSystemControlActionResult(
      platform: request.platform,
      deviceId: request.deviceId,
      appId: request.appId,
      processId: request.processId,
      action: request.action,
      availability: capability.availability,
      success: success,
      stdout: const JsonEncoder.withIndent(
        '  ',
      ).convert(<String, Object?>{'steps': stepResults}),
      recommendedNextStep: success
          ? recommendedNextStepOnSuccess
          : 'inspectSystemMacroFailure',
      changed: success ? changed : null,
      strategy: capability.strategy,
      requires: capability.requires,
      limitations: _macroLimitations(capability.limitations, stepResults),
      errorCode: success ? null : errorCode,
      errorMessage: success ? null : errorMessage,
    );
  }

  Future<CockpitSystemControlActionResult> _runResolvedCommand(
    CockpitSystemControlActionRequest request,
    CockpitSystemControlCapability capability,
    CockpitResolvedSystemControlCommand command,
  ) async {
    if (command.executable ==
        cockpitMacosApplicationActivationCommandExecutable) {
      return _runMacosApplicationActivation(request, capability);
    }
    if (command.executable == cockpitIosWdaCommandExecutable) {
      return _runIosWebDriverAgentCommand(request, capability, command);
    }
    if (command.executable == cockpitAndroidUiAutomationCommandExecutable) {
      return _runAndroidUiAutomationCommand(request, capability, command);
    }
    if (command.executable == cockpitMacosAccessibilityCommandExecutable) {
      return _runMacosAccessibilityTreeCommand(request, capability, command);
    }
    if (command.executable == cockpitLinuxAtSpiCommandExecutable) {
      return _runLinuxAtSpiTreeCommand(request, capability, command);
    }
    if (command.executable == cockpitWebCdpCommandExecutable) {
      return _runWebCdpCommand(request, capability);
    }
    if (command.executable == cockpitMacosSystemDialogCommandExecutable) {
      return _runMacosSystemDialogCommand(request, capability, command);
    }
    if (command.executable == cockpitWindowsNativeInputCommandExecutable) {
      return _runWindowsNativeInputCommand(request, capability, command);
    }
    if (command.executable == cockpitWindowsFocusStateCommandExecutable) {
      return _runWindowsFocusStateCommand(request, capability, command);
    }
    return _runProcessCommand(request, capability, command);
  }

  Future<CockpitSystemControlActionResult> _runMacosApplicationActivation(
    CockpitSystemControlActionRequest request,
    CockpitSystemControlCapability capability,
  ) async {
    try {
      final activation = await _macosApplicationActivator(
        appId: request.appId,
        processId: request.processId,
        timeout: request.timeout,
      ).timeout(request.timeout);
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: activation.appId,
        processId: activation.processId,
        action: request.action,
        availability: capability.availability,
        success: true,
        command: activation.changed
            ? <String>['open', activation.bundlePath]
            : const <String>[],
        recommendedNextStep: _recommendedNextStepAfterSuccess(request.action),
        changed: activation.changed,
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
      );
    } on TimeoutException {
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: false,
        recommendedNextStep: 'inspectMacosFocus',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
        errorCode: 'systemActionTimedOut',
        errorMessage:
            'macOS application activation timed out after '
            '${request.timeout.inMilliseconds}ms.',
      );
    } on CockpitMacosApplicationActivationException catch (error) {
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: false,
        recommendedNextStep: 'inspectMacosFocus',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
        errorCode: error.code,
        errorMessage: error.message,
      );
    } on Object catch (error) {
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: false,
        recommendedNextStep: 'inspectMacosFocus',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
        errorCode: 'macosApplicationActivationFailed',
        errorMessage: 'macOS application activation failed: $error',
      );
    }
  }

  Future<CockpitSystemControlActionResult> _runProcessCommand(
    CockpitSystemControlActionRequest request,
    CockpitSystemControlCapability capability,
    CockpitResolvedSystemControlCommand command,
  ) async {
    final attemptLimit = _processAttemptLimit(request);
    late ProcessResult processResult;
    try {
      for (var attempt = 1; ; attempt += 1) {
        try {
          processResult = await cockpitRunManagedProcessWithTimeout(
            _processManager,
            command.executable!,
            command.arguments,
            timeout: request.timeout,
          );
          if (processResult.exitCode == 0 || attempt >= attemptLimit) {
            break;
          }
        } on CockpitManagedProcessTimeoutException {
          if (attempt >= attemptLimit) {
            rethrow;
          }
        }
      }
    } on CockpitManagedProcessTimeoutException catch (error) {
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: false,
        command: <String>[command.executable!, ...command.arguments],
        stdout: error.stdout.trimRight(),
        stderr: error.stderr.trimRight(),
        recommendedNextStep: 'inspectShellFailure',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
        errorCode: 'systemActionTimedOut',
        errorMessage:
            'System action command timed out after ${error.duration.inMilliseconds}ms.',
      );
    } on Object catch (error) {
      return CockpitSystemControlActionResult(
        platform: request.platform,
        deviceId: request.deviceId,
        appId: request.appId,
        processId: request.processId,
        action: request.action,
        availability: capability.availability,
        success: false,
        command: <String>[command.executable!, ...command.arguments],
        recommendedNextStep: 'inspectShellFailure',
        strategy: capability.strategy,
        requires: capability.requires,
        limitations: capability.limitations,
        errorCode: 'systemActionProcessFailed',
        errorMessage: _describeSystemControlError(error),
      );
    }
    final exitCode = processResult.exitCode;
    final success = exitCode == 0;
    final stdout = '${processResult.stdout}'.trimRight();
    final stderr = '${processResult.stderr}'.trimRight();
    final automationDenied =
        !success &&
        request.platform == 'macos' &&
        command.executable == 'osascript' &&
        stderr.contains('-1743');
    return CockpitSystemControlActionResult(
      platform: request.platform,
      deviceId: request.deviceId,
      appId: request.appId,
      processId: request.processId,
      action: request.action,
      availability: automationDenied
          ? CockpitSystemControlAvailability.blocked
          : capability.availability,
      success: success,
      command: <String>[command.executable!, ...command.arguments],
      exitCode: exitCode,
      stdout: stdout,
      stderr: stderr,
      recommendedNextStep: success
          ? _recommendedNextStepAfterSuccess(request.action)
          : automationDenied
          ? 'grantSystemAutomationPermission'
          : 'inspectShellFailure',
      strategy: capability.strategy,
      requires: capability.requires,
      limitations: _limitationsAfterSuccess(
        platform: request.platform,
        action: request.action,
        success: success,
        limitations: capability.limitations,
      ),
      errorCode: success
          ? null
          : automationDenied
          ? 'systemAutomationPermissionDenied'
          : 'systemActionFailed',
      errorMessage: success
          ? null
          : automationDenied
          ? 'macOS denied Automation access for the requested system action.'
          : 'System action command exited with $exitCode.',
    );
  }
}

final class _AndroidBlockerProbe {
  const _AndroidBlockerProbe({
    required this.reliable,
    required this.focusPackage,
    required this.keyboardVisible,
  });

  const _AndroidBlockerProbe.unavailable()
    : reliable = false,
      focusPackage = null,
      keyboardVisible = null;

  final bool reliable;
  final String? focusPackage;
  final bool? keyboardVisible;
}

String _systemProcessOutputText(Object? output) {
  if (output == null) return '';
  if (output is String) return output;
  if (output is List<int>) {
    return utf8.decode(output, allowMalformed: true);
  }
  return '$output';
}

String? _androidFocusedPackage(String output) {
  for (final line in const LineSplitter().convert(output)) {
    if (!line.contains('mCurrentFocus') &&
        !line.contains('mFocusedWindow') &&
        !line.contains('mFocusedApp')) {
      continue;
    }
    final component = RegExp(
      r'\b([A-Za-z0-9_]+(?:\.[A-Za-z0-9_]+)+)/(?:[^\s}\]]+)',
    ).firstMatch(line);
    if (component != null) return component.group(1);
    final app = RegExp(
      r'\b([A-Za-z0-9_]+(?:\.[A-Za-z0-9_]+)+)\b',
    ).allMatches(line).map((match) => match.group(1)).whereType<String>();
    for (final candidate in app) {
      if (candidate != 'android.app') return candidate;
    }
  }
  return null;
}

bool _isAndroidSystemDialogPackage(String? packageName) {
  if (packageName == null) return false;
  return packageName == 'android' ||
      packageName == 'com.android.systemui' ||
      packageName == 'com.android.permissioncontroller' ||
      packageName == 'com.google.android.permissioncontroller' ||
      packageName == 'com.android.packageinstaller' ||
      packageName == 'com.google.android.packageinstaller';
}

bool _androidAutomationHandled(String? output) {
  if (output == null) return false;
  return RegExp(r'\bhandled=true\b').hasMatch(output);
}

bool _isAndroidSystemUiPackage(String? packageName) =>
    packageName == 'com.android.systemui';

bool _macosDialogWasHandled(String? output) =>
    output != null && RegExp(r'\bhandled=true\b').hasMatch(output);

int _processAttemptLimit(CockpitSystemControlActionRequest request) {
  if (request.platform != 'ios') {
    return 1;
  }
  return switch (request.action) {
    CockpitSystemControlAction.setStatusBar ||
    CockpitSystemControlAction.clearStatusBar ||
    CockpitSystemControlAction.setClipboard ||
    CockpitSystemControlAction.getClipboard ||
    CockpitSystemControlAction.readSystemState ||
    CockpitSystemControlAction.readDeviceInfo ||
    CockpitSystemControlAction.readProcessList ||
    CockpitSystemControlAction.readSystemLogs => 2,
    _ => 1,
  };
}

final class _SystemMacroStep {
  const _SystemMacroStep({
    required this.action,
    this.parameters = const <String, Object?>{},
    this.optional = false,
    this.label,
  });

  final CockpitSystemControlAction action;
  final Map<String, Object?> parameters;
  final bool optional;
  final String? label;
}

CockpitSystemControlActionResult _invalidEvidencePayload(
  CockpitSystemControlActionRequest request,
  CockpitSystemControlCapability capability,
  String message,
) {
  return CockpitSystemControlActionResult(
    platform: request.platform,
    deviceId: request.deviceId,
    appId: request.appId,
    processId: request.processId,
    action: request.action,
    availability: capability.availability,
    success: false,
    recommendedNextStep: 'fixActionPayload',
    errorCode: 'invalidSystemActionParameter',
    errorMessage: message,
    strategy: capability.strategy,
    requires: capability.requires,
    limitations: capability.limitations,
  );
}

String? _validateSystemControlAllowedValue(
  CockpitSystemControlAction action,
  CockpitSystemControlParameter parameter,
  Object? value,
) {
  if (parameter.allowedValues.isEmpty) {
    return null;
  }
  if (value is! String) {
    return '${action.name} requires ${parameter.name} to be one of ${parameter.allowedValues.join(", ")}.';
  }
  final normalized = value.trim();
  if (normalized.isEmpty) {
    return null;
  }
  if (!parameter.allowedValues.contains(normalized)) {
    return '${action.name} requires ${parameter.name} to be one of ${parameter.allowedValues.join(", ")}.';
  }
  return null;
}

String? _validateSystemControlValueType(
  CockpitSystemControlAction action,
  CockpitSystemControlParameter parameter,
  Object? value,
) {
  if (value == null) {
    return null;
  }
  final valid = switch (parameter.valueType) {
    CockpitSystemControlParameterType.string => value is String,
    CockpitSystemControlParameterType.integer =>
      _readDeclaredInteger(value, parameter) != null,
    CockpitSystemControlParameterType.number =>
      _readDeclaredNumber(value, parameter) != null,
    CockpitSystemControlParameterType.boolean =>
      value is bool ||
          (value is String && _parseSystemControlBoolLiteral(value) != null),
    CockpitSystemControlParameterType.stringList =>
      value is List && value.every((item) => item is String),
  };
  if (valid) {
    return null;
  }
  return '${action.name} requires ${parameter.name} to be ${_describeSystemControlType(parameter)}.';
}

bool? _parseSystemControlBoolLiteral(String value) {
  final normalized = value.trim().toLowerCase();
  return switch (normalized) {
    'true' || 'yes' || '1' => true,
    'false' || 'no' || '0' => false,
    _ => null,
  };
}

bool _isSystemControlParameterAbsent(
  Object? value,
  CockpitSystemControlParameter parameter,
) {
  if (value == null) {
    return true;
  }
  return switch (parameter.valueType) {
    CockpitSystemControlParameterType.string =>
      value is String && value.trim().isEmpty,
    CockpitSystemControlParameterType.integer =>
      _readDeclaredInteger(value, parameter) == null,
    CockpitSystemControlParameterType.number =>
      _readDeclaredNumber(value, parameter) == null,
    CockpitSystemControlParameterType.boolean =>
      value is String && value.trim().isEmpty,
    CockpitSystemControlParameterType.stringList =>
      value is List && value.isEmpty,
  };
}

int? _readDeclaredInteger(
  Object? value,
  CockpitSystemControlParameter parameter,
) {
  final intValue = switch (value) {
    int() => value,
    num() when value.isFinite && value == value.truncateToDouble() =>
      value.toInt(),
    String() => int.tryParse(value.trim()),
    _ => null,
  };
  if (intValue == null) {
    return null;
  }
  if (parameter.minimum != null && intValue < parameter.minimum!) {
    return null;
  }
  if (parameter.maximum != null && intValue > parameter.maximum!) {
    return null;
  }
  return intValue;
}

double? _readDeclaredNumber(
  Object? value,
  CockpitSystemControlParameter parameter,
) {
  final doubleValue = switch (value) {
    num() => value.toDouble(),
    String() => double.tryParse(value.trim()),
    _ => null,
  };
  if (doubleValue == null || !doubleValue.isFinite) {
    return null;
  }
  if (parameter.minimum != null && doubleValue < parameter.minimum!) {
    return null;
  }
  if (parameter.maximum != null && doubleValue > parameter.maximum!) {
    return null;
  }
  return doubleValue;
}

String _describeSystemControlType(CockpitSystemControlParameter parameter) {
  final range = <String>[
    if (parameter.minimum != null) '>= ${parameter.minimum}',
    if (parameter.maximum != null) '<= ${parameter.maximum}',
  ].join(' and ');
  final type = switch (parameter.valueType) {
    CockpitSystemControlParameterType.string => 'a string',
    CockpitSystemControlParameterType.integer => 'an integer',
    CockpitSystemControlParameterType.number => 'a finite number',
    CockpitSystemControlParameterType.boolean => 'a boolean',
    CockpitSystemControlParameterType.stringList => 'an array of strings',
  };
  return range.isEmpty ? type : '$type ($range)';
}

String _recommendedNextStepForCommandError(
  CockpitResolvedSystemControlCommand command,
) {
  return switch (command.errorCode) {
    'missingSystemActionParameter' ||
    'invalidSystemActionParameter' ||
    'missingSystemActionTarget' => 'fixActionPayload',
    _ => 'unsupportedSystemAction',
  };
}

String _recommendedNextStepAfterSuccess(CockpitSystemControlAction action) {
  return switch (action) {
    CockpitSystemControlAction.grantPermission ||
    CockpitSystemControlAction.revokePermission ||
    CockpitSystemControlAction.resetPermission ||
    CockpitSystemControlAction.clearAppData ||
    CockpitSystemControlAction.installApp ||
    CockpitSystemControlAction.uninstallApp => 'relaunchAppThenReadState',
    _ => 'readPostActionState',
  };
}

List<String> _limitationsAfterSuccess({
  required String platform,
  required CockpitSystemControlAction action,
  required bool success,
  required List<String> limitations,
}) {
  if (!success ||
      platform.trim().toLowerCase() != 'ios' ||
      (action != CockpitSystemControlAction.grantPermission &&
          action != CockpitSystemControlAction.revokePermission &&
          action != CockpitSystemControlAction.resetPermission)) {
    return limitations;
  }
  return <String>{
    ...limitations,
    'simctl privacy may terminate the app',
  }.toList(growable: false);
}

Map<String, Object?> _macroTargetParameters(
  CockpitSystemControlActionRequest request,
) {
  final appId = request.appId?.trim();
  if (appId == null || appId.isEmpty) {
    return const <String, Object?>{};
  }
  final platform = request.platform.trim().toLowerCase();
  if (platform == 'android') {
    return <String, Object?>{'packageId': appId};
  }
  if (platform == 'ios') {
    return <String, Object?>{'appId': appId};
  }
  return <String, Object?>{'appId': appId};
}

List<String> _macroLimitations(
  List<String> limitations,
  List<Map<String, Object?>> stepResults,
) {
  final skipped = stepResults
      .where((step) => step['skipped'] == true)
      .map((step) => step['action'])
      .whereType<String>()
      .toList(growable: false);
  final failedOptional = stepResults
      .where(
        (step) =>
            step['optional'] == true &&
            step['skipped'] != true &&
            step['success'] != true,
      )
      .map((step) => step['action'])
      .whereType<String>()
      .toList(growable: false);
  if (skipped.isEmpty && failedOptional.isEmpty) {
    return limitations;
  }
  return <String>{
    ...limitations,
    if (skipped.isNotEmpty)
      'Skipped unavailable optional system actions: ${skipped.join(", ")}',
    if (failedOptional.isNotEmpty)
      'Optional system actions failed and were skipped: ${failedOptional.join(", ")}',
  }.toList(growable: false);
}

CockpitCaptureAdapter? _defaultCaptureAdapterFor(
  CockpitSystemControlActionRequest request,
) {
  final deviceId = request.deviceId;
  final windowAppId = _windowAppIdFor(request);
  final wdaBaseUri = _wdaBaseUri(request.metadata);
  return switch (request.platform.trim().toLowerCase()) {
    'android' when deviceId != null && deviceId.isNotEmpty =>
      CockpitAdbCaptureAdapter(deviceId: deviceId),
    'ios'
        when deviceId != null &&
            deviceId.isNotEmpty &&
            !_looksLikeIosSimulatorDeviceId(deviceId) &&
            wdaBaseUri != null =>
      CockpitWdaCaptureAdapter(baseUri: wdaBaseUri),
    'ios' when deviceId != null && deviceId.isNotEmpty =>
      CockpitSimctlCaptureAdapter(deviceId: deviceId),
    'macos' when windowAppId != null => CockpitMacosCaptureAdapter(
      appId: windowAppId,
      processId: request.processId,
    ),
    'windows' when windowAppId != null => CockpitWindowsCaptureAdapter(
      appId: windowAppId,
      processId: request.processId,
    ),
    'linux' when windowAppId != null => CockpitLinuxCaptureAdapter(
      appId: windowAppId,
      processId: request.processId,
    ),
    // Web evidence captures the browser window through the host adapters.
    'web' => _hostWindowCaptureAdapterFor(request),
    _ => null,
  };
}

Uri? _wdaBaseUri(Map<String, Object?> metadata) {
  if (metadata['wdaReachable'] != true) return null;
  final value = metadata['wdaUrl'];
  if (value is! String) return null;
  final uri = Uri.tryParse(value.trim());
  return uri != null && uri.hasScheme && uri.host.isNotEmpty ? uri : null;
}

bool _looksLikeIosSimulatorDeviceId(String deviceId) =>
    deviceId.toLowerCase() == 'booted' ||
    RegExp(
      r'^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$',
    ).hasMatch(deviceId);

CockpitCaptureAdapter? _hostWindowCaptureAdapterFor(
  CockpitSystemControlActionRequest request,
) {
  final windowAppId = _windowAppIdFor(request);
  return switch (Platform.operatingSystem) {
    'macos' when windowAppId != null => CockpitMacosCaptureAdapter(
      appId: windowAppId,
      processId: request.processId,
    ),
    'windows' when windowAppId != null => CockpitWindowsCaptureAdapter(
      appId: windowAppId,
      processId: request.processId,
    ),
    'linux' when windowAppId != null => CockpitLinuxCaptureAdapter(
      appId: windowAppId,
      processId: request.processId,
    ),
    _ => null,
  };
}

CockpitRecordingAdapter? _defaultRecordingAdapterFor(
  CockpitSystemControlActionRequest request,
) {
  final deviceId = request.deviceId;
  final windowAppId = _windowAppIdFor(request);
  return switch (request.platform.trim().toLowerCase()) {
    'android' when deviceId != null && deviceId.isNotEmpty =>
      CockpitAdbRecordingAdapter(deviceId: deviceId),
    'ios'
        when deviceId != null &&
            deviceId.isNotEmpty &&
            _looksLikeIosSimulatorDeviceId(deviceId) =>
      CockpitSimctlRecordingAdapter(deviceId: deviceId),
    'macos' when windowAppId != null => CockpitMacosRecordingAdapter(
      appId: windowAppId,
      processId: request.processId,
    ),
    'windows' when windowAppId != null => CockpitWindowsRecordingAdapter(
      appId: windowAppId,
      processId: request.processId,
    ),
    'linux' when windowAppId != null => CockpitLinuxRecordingAdapter(
      appId: windowAppId,
      processId: request.processId,
    ),
    // Web evidence records the browser window through the host adapters.
    'web' => _hostWindowRecordingAdapterFor(request),
    _ => null,
  };
}

CockpitRecordingAdapter? _hostWindowRecordingAdapterFor(
  CockpitSystemControlActionRequest request,
) {
  final windowAppId = _windowAppIdFor(request);
  return switch (Platform.operatingSystem) {
    'macos' when windowAppId != null => CockpitMacosRecordingAdapter(
      appId: windowAppId,
      processId: request.processId,
    ),
    'windows' when windowAppId != null => CockpitWindowsRecordingAdapter(
      appId: windowAppId,
      processId: request.processId,
    ),
    'linux' when windowAppId != null => CockpitLinuxRecordingAdapter(
      appId: windowAppId,
      processId: request.processId,
    ),
    _ => null,
  };
}

const String _resolveMacosBundleIdScript = r'''
ObjC.import('AppKit')
function run(argv) {
  const app = $.NSRunningApplication.runningApplicationWithProcessIdentifier(Number(argv[0]))
  if (!app || app.isNil()) return ''
  return app.bundleIdentifier ? ObjC.unwrap(app.bundleIdentifier) : ''
}
''';

String? _windowAppIdFor(CockpitSystemControlActionRequest request) {
  final appId = request.appId;
  if (appId != null && appId.trim().isNotEmpty) {
    return appId;
  }
  final processId = request.processId;
  return processId == null ? null : 'pid-$processId';
}

CockpitRecordingRequest? _recordingRequestFromParameters(
  Map<String, Object?> parameters,
) {
  final purpose = cockpitReadSystemControlStringParameter(
    parameters,
    'purpose',
    allowedValues: _allowedRecordingValues('purpose'),
  );
  final name = cockpitReadSystemControlStringParameter(parameters, 'name');
  final mode = cockpitReadSystemControlStringParameter(
    parameters,
    'mode',
    allowedValues: _allowedRecordingValues('mode'),
  );
  final layer = cockpitReadSystemControlStringParameter(
    parameters,
    'layer',
    allowedValues: _allowedRecordingValues('layer'),
  );
  if (purpose.isInvalid ||
      name.isInvalid ||
      mode.isInvalid ||
      layer.isInvalid) {
    return null;
  }
  return CockpitRecordingRequest(
    purpose: CockpitRecordingPurpose.fromJson(purpose.value ?? 'acceptance'),
    name: name.value ?? 'system-recording',
    mode: CockpitRecordingMode.fromJson(mode.value ?? 'native'),
    layer: CockpitRecordingLayer.fromJson(layer.value ?? 'system'),
    allowFallback: false,
  );
}

List<String> _allowedRecordingValues(String name) {
  for (final parameter in CockpitSystemControlParameterSets.startRecording) {
    if (parameter.name == name) {
      return parameter.allowedValues;
    }
  }
  return const <String>[];
}

Future<String> _copyArtifactToOutputPath({
  required String sourcePath,
  required String outputPath,
}) async {
  final outputFile = File(outputPath);
  await outputFile.parent.create(recursive: true);
  final sourceFile = File(sourcePath);
  final normalizedSource = p.normalize(sourceFile.absolute.path);
  final normalizedOutput = p.normalize(outputFile.absolute.path);
  if (normalizedSource == normalizedOutput) {
    return outputFile.path;
  }
  await sourceFile.copy(outputFile.path);
  await _deleteOwnedSystemTempArtifact(
    sourceFile: sourceFile,
    outputFile: outputFile,
  );
  return outputFile.path;
}

Future<void> _deleteOwnedSystemTempArtifact({
  required File sourceFile,
  required File outputFile,
}) async {
  final sourceParent = sourceFile.parent;
  final parentName = p.basename(sourceParent.path);
  final isCaptureTemp = parentName.startsWith(cockpitCaptureTempDirPrefix);
  final isRecordingTemp = parentName.startsWith(cockpitRecordingTempDirPrefix);
  if (!isCaptureTemp && !isRecordingTemp) {
    return;
  }
  try {
    final canonicalParent = p.normalize(
      await sourceParent.resolveSymbolicLinks(),
    );
    final canonicalOutput = p.normalize(
      await outputFile.resolveSymbolicLinks(),
    );
    if (p.equals(canonicalParent, canonicalOutput) ||
        p.isWithin(canonicalParent, canonicalOutput)) {
      return;
    }
  } on Object {
    return;
  }
  if (isCaptureTemp) {
    await cockpitDeleteOwnedCaptureTempDir(sourceFile);
  } else {
    await cockpitDeleteOwnedRecordingTempDir(sourceFile);
  }
}

String _describeSystemControlError(Object error) {
  if (error is StateError) {
    return error.message;
  }
  if (error is FileSystemException) {
    return <String>[
      error.message,
      if (error.path != null && error.path!.isNotEmpty) error.path!,
      if (error.osError != null) '${error.osError}',
    ].join(' ');
  }
  return '$error';
}
