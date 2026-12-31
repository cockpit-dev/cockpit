import 'dart:async';
import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;

import '../adapters/cockpit_automation_adapter.dart';
import '../adapters/cockpit_active_operation_aborter.dart';
import '../system_control/cockpit_visual_matcher.dart';
import 'cockpit_remote_session_client.dart';

final class CockpitRemoteAutomationAdapter
    implements CockpitAutomationAdapter, CockpitActiveOperationAborter {
  CockpitRemoteAutomationAdapter({
    required CockpitRemoteSessionClient client,
    required String workspaceRoot,
    CockpitVisualMatcher? visualMatcher,
  }) : _client = client,
       _visualMatcher =
           visualMatcher ?? CockpitVisualMatcher(workspaceRoot: workspaceRoot);

  final CockpitRemoteSessionClient _client;
  final CockpitVisualMatcher _visualMatcher;
  final Set<Completer<void>> _activeCancellations = <Completer<void>>{};

  @override
  Future<CockpitCapabilities> describeCapabilities() async {
    final capabilities = (await _client.readStatus()).capabilities;
    if (!capabilities.supportsFlutterViewCapture ||
        !capabilities.supportedCommands.contains(
          CockpitCommandType.captureScreenshot,
        )) {
      return capabilities;
    }
    return CockpitCapabilities(
      platform: capabilities.platform,
      transportType: capabilities.transportType,
      supportsInAppControl: capabilities.supportsInAppControl,
      supportsFlutterViewCapture: capabilities.supportsFlutterViewCapture,
      supportsNativeScreenCapture: capabilities.supportsNativeScreenCapture,
      supportsHostAutomation: capabilities.supportsHostAutomation,
      supportedCommands: <CockpitCommandType>{
        ...capabilities.supportedCommands,
        CockpitCommandType.assertScreenshot,
      }.toList(growable: false),
      supportedLocatorStrategies: capabilities.supportedLocatorStrategies,
      capabilityProfile: capabilities.capabilityProfile,
    );
  }

  @override
  Future<CockpitCommandExecution> execute(CockpitCommand command) async {
    final cancellation = Completer<void>();
    _activeCancellations.add(cancellation);
    try {
      if (command.commandType == CockpitCommandType.assertScreenshot) {
        return await _assertScreenshot(
          command,
          cancellation: cancellation.future,
        );
      }
      return await _client.executeDetailed(
        command,
        cancellation: cancellation.future,
      );
    } finally {
      _activeCancellations.remove(cancellation);
    }
  }

  @override
  Future<void> abortActiveOperation() async {
    for (final cancellation in _activeCancellations.toList(growable: false)) {
      if (!cancellation.isCompleted) {
        cancellation.complete();
      }
    }
  }

  Future<CockpitCommandExecution> _assertScreenshot(
    CockpitCommand command, {
    required Future<void> cancellation,
  }) async {
    final stopwatch = Stopwatch()..start();
    final baseline = command.parameters['baseline'];
    if (baseline is! String || baseline.trim().isEmpty) {
      return _failure(
        command,
        stopwatch,
        CockpitCommandError(
          code: 'invalidScreenshotBaseline',
          message: 'assertScreenshot requires a non-empty baseline path.',
        ),
      );
    }
    final pixelTolerance =
        (command.parameters['pixelTolerance'] as num?)?.toDouble() ?? 0.1;
    final maxDifferingPixelRatio =
        (command.parameters['maxDifferingPixelRatio'] as num?)?.toDouble() ??
        0.01;
    final CockpitVisualComparisonMode comparisonMode;
    final String captureLayer;
    try {
      comparisonMode = parseCockpitVisualComparisonMode(
        command.parameters['comparisonMode'],
      );
      captureLayer = parseCockpitVisualCaptureLayer(
        command.parameters['captureLayer'],
      );
    } on FormatException catch (error) {
      return _failure(
        command,
        stopwatch,
        CockpitCommandError(
          code: 'invalidVisualAssertion',
          message: error.message,
        ),
      );
    }
    final stem = _artifactStem(
      command.parameters['name'] as String? ??
          command.parameters['artifactName'] as String? ??
          command.commandId,
    );
    final configuredCapture = command.screenshotRequest;
    final captureProfile = switch (captureLayer) {
      'flutter' => CockpitCaptureProfile.flutterPreferred,
      'native' => CockpitCaptureProfile.nativePreferred,
      _ => configuredCapture?.profile ?? CockpitCaptureProfile.flutterPreferred,
    };
    final allowFallback = captureLayer == 'flutter'
        ? false
        : configuredCapture?.allowFallback ?? false;
    final capture = await _client.executeDetailed(
      command.copyWith(
        commandType: CockpitCommandType.captureScreenshot,
        parameters: <String, Object?>{'name': '$stem-actual'},
        screenshotRequest: CockpitScreenshotRequest(
          reason: CockpitScreenshotReason.baseline,
          name: '$stem-actual',
          includeSnapshot:
              configuredCapture?.includeSnapshot ?? command.locator != null,
          attachToStep: configuredCapture?.attachToStep ?? true,
          snapshotOptions: configuredCapture?.snapshotOptions,
          profile: captureProfile,
          allowFallback: allowFallback,
          cropLocator: configuredCapture?.cropLocator ?? command.locator,
        ),
      ),
      cancellation: cancellation,
    );
    if (!capture.result.success) {
      return CockpitCommandExecution(
        result: CockpitCommandResult(
          success: false,
          commandId: command.commandId,
          commandType: command.commandType,
          durationMs: stopwatch.elapsedMilliseconds,
          artifacts: capture.result.artifacts,
          snapshot: capture.result.snapshot,
          requestedCaptureProfile: capture.result.requestedCaptureProfile,
          resolvedCaptureKind: capture.result.resolvedCaptureKind,
          usedCaptureFallback: capture.result.usedCaptureFallback,
          degradationReason: capture.result.degradationReason,
          surface: capture.result.surface,
          changed: capture.result.changed,
          error: capture.result.error,
        ),
        artifactPayloads: capture.artifactPayloads,
        artifactSourcePaths: capture.artifactSourcePaths,
        runtimeSteps: capture.runtimeSteps,
      );
    }
    CockpitArtifactRef? actualArtifact;
    for (final artifact in capture.result.artifacts) {
      if (artifact.role == 'screenshot') {
        actualArtifact = artifact;
        break;
      }
    }
    if (actualArtifact == null) {
      return _failure(
        command,
        stopwatch,
        CockpitCommandError(
          code: 'screenshotArtifactMissing',
          message: 'Flutter screenshot capture returned no image artifact.',
        ),
      );
    }

    Directory? temporaryDirectory;
    var actualSourcePath =
        capture.artifactSourcePaths[actualArtifact.relativePath];
    if (actualSourcePath == null) {
      final payload = capture.artifactPayloads[actualArtifact.relativePath];
      if (payload == null) {
        return _failure(
          command,
          stopwatch,
          CockpitCommandError(
            code: 'screenshotArtifactUnreadable',
            message: 'Flutter screenshot artifact bytes are unavailable.',
          ),
        );
      }
      temporaryDirectory = await Directory.systemTemp.createTemp(
        'cockpit-visual-',
      );
      final file = File(p.join(temporaryDirectory.path, 'actual.png'));
      await file.writeAsBytes(payload, flush: true);
      actualSourcePath = file.path;
    }

    try {
      final ignoreRegions = await resolveCockpitVisualIgnoreRegions(
        command.parameters['ignoreRegions'],
        resolveSelector: (selectorJson) => _resolveIgnoreRegion(
          selectorJson,
          cropLocator: configuredCapture?.cropLocator ?? command.locator,
          cancellation: cancellation,
        ),
      );
      final comparison = await _visualMatcher.compareScreenshotAsync(
        screenshotPath: actualSourcePath,
        baselineReference: baseline,
        pixelTolerance: pixelTolerance,
        maxDifferingPixelRatio: maxDifferingPixelRatio,
        comparisonMode: comparisonMode,
        ignoreRegions: ignoreRegions,
      );
      final baselinePath =
          'visual/$stem-baseline${p.extension(comparison.baselineSourcePath)}';
      final actualPath = 'visual/$stem-actual.png';
      final diffPath = 'visual/$stem-diff.png';
      final snapshot = <String, Object?>{
        'adapter': 'flutterViewVisual',
        'comparisonMode': comparison.comparisonMode.name,
        'captureLayer': captureLayer,
        'ignoredPixelCount': comparison.ignoredPixelCount,
        if (comparison.diffRegions.isNotEmpty)
          'diffRegions': comparison.diffRegions
              .map((region) => region.toJson())
              .toList(growable: false),
        'matchingPixelRatio': comparison.matchingPixelRatio,
        'differingPixelRatio': comparison.differingPixelRatio,
        'differingPixelCount': comparison.differingPixelCount,
        'totalPixelCount': comparison.totalPixelCount,
        'pixelTolerance': comparison.pixelTolerance,
        'maxDifferingPixelRatio': comparison.maxDifferingPixelRatio,
        'captureScope': command.locator == null
            ? capture.result.resolvedCaptureKind?.name ?? 'unknown'
            : 'element',
        'actualSize': <String, Object?>{
          'width': comparison.width,
          'height': comparison.height,
        },
        'baselineSize': <String, Object?>{
          'width': comparison.baselineWidth,
          'height': comparison.baselineHeight,
        },
        'dimensionMismatch': comparison.dimensionMismatch,
      };
      final visualSignals = cockpitVisualComparisonSignals(comparison);
      final baseResolution = capture.result.locatorResolution;
      final locatorResolution = baseResolution == null
          ? CockpitLocatorResolution(
              matchedKind: CockpitLocatorKind.visual,
              matchedValue: baseline,
              matchedSignals: visualSignals,
            )
          : CockpitLocatorResolution(
              matchedKind: baseResolution.matchedKind,
              matchedValue: baseResolution.matchedValue,
              matchedSignals: <String, String>{
                ...baseResolution.matchedSignals,
                ...visualSignals,
              },
            );
      return CockpitCommandExecution(
        result: CockpitCommandResult(
          success: comparison.matched,
          commandId: command.commandId,
          commandType: command.commandType,
          durationMs: stopwatch.elapsedMilliseconds,
          locatorResolution: locatorResolution,
          artifacts: <CockpitArtifactRef>[
            ...capture.result.artifacts.where(
              (artifact) =>
                  artifact.relativePath != actualArtifact!.relativePath,
            ),
            CockpitArtifactRef(
              role: 'screenshotActual',
              relativePath: actualPath,
            ),
            CockpitArtifactRef(
              role: 'screenshotBaseline',
              relativePath: baselinePath,
            ),
            CockpitArtifactRef(role: 'screenshotDiff', relativePath: diffPath),
          ],
          snapshot: snapshot,
          requestedCaptureProfile: capture.result.requestedCaptureProfile,
          resolvedCaptureKind: capture.result.resolvedCaptureKind,
          usedCaptureFallback: capture.result.usedCaptureFallback,
          degradationReason: capture.result.degradationReason,
          surface: capture.result.surface,
          changed: capture.result.changed,
          error: comparison.matched
              ? null
              : CockpitCommandError.assertionFailed(
                  message: comparison.dimensionMismatch
                      ? 'Screenshot dimensions do not match the baseline profile.'
                      : 'Too many screenshot pixels differ from the baseline.',
                  details: snapshot,
                ),
        ),
        artifactPayloads: <String, List<int>>{
          for (final entry in capture.artifactPayloads.entries)
            if (entry.key != actualArtifact.relativePath)
              entry.key: entry.value,
          actualPath: comparison.actualPng,
          diffPath: comparison.diffPng,
        },
        artifactSourcePaths: <String, String>{
          for (final entry in capture.artifactSourcePaths.entries)
            if (entry.key != actualArtifact.relativePath)
              entry.key: entry.value,
          baselinePath: comparison.baselineSourcePath,
        },
        runtimeSteps: capture.runtimeSteps,
      );
    } on Object catch (error) {
      return _failure(
        command,
        stopwatch,
        CockpitCommandError(
          code: 'visualComparisonFailed',
          message: 'Flutter screenshot comparison failed: $error',
        ),
      );
    } finally {
      await temporaryDirectory?.delete(recursive: true);
    }
  }

  Future<CockpitVisualIgnoreRegion> _resolveIgnoreRegion(
    Map<String, Object?> selectorJson, {
    required CockpitLocator? cropLocator,
    required Future<void> cancellation,
  }) async {
    final selectorText = cockpitExtractIgnoreRegionSelector(selectorJson);
    final CockpitLocator locator;
    if (selectorText != null) {
      locator = CockpitSelector.parse(selectorText);
    } else {
      final testLocator = CockpitTestLocator.fromJson(
        selectorJson,
        path: r'$.ignoreRegions',
      );
      locator = _lowerIgnoreTestLocator(testLocator);
    }
    final style = await _client.readStyle(
      maxNodes: 1,
      selector: locator,
      cancellation: cancellation,
    );
    if (style.nodes.isEmpty ||
        style.viewportWidth <= 0 ||
        style.viewportHeight <= 0) {
      throw const FormatException(
        'ignoreRegions selector did not match a visible element.',
      );
    }
    final rect = style.nodes.first.rect;
    var left = rect.x / style.viewportWidth;
    var top = rect.y / style.viewportHeight;
    var width = rect.width / style.viewportWidth;
    var height = rect.height / style.viewportHeight;
    if (cropLocator != null) {
      final cropStyle = await _client.readStyle(
        maxNodes: 1,
        selector: cropLocator,
        cancellation: cancellation,
      );
      if (cropStyle.nodes.isEmpty ||
          cropStyle.nodes.first.rect.width <= 0 ||
          cropStyle.nodes.first.rect.height <= 0) {
        throw const FormatException(
          'ignoreRegions crop locator did not match a visible element with '
          'usable bounds.',
        );
      }
      final crop = cropStyle.nodes.first.rect;
      left = (rect.x - crop.x) / crop.width;
      top = (rect.y - crop.y) / crop.height;
      width = rect.width / crop.width;
      height = rect.height / crop.height;
    }
    return CockpitVisualIgnoreRegion.normalized(
      x: left,
      y: top,
      width: width,
      height: height,
    );
  }

  CockpitLocator _lowerIgnoreTestLocator(CockpitTestLocator locator) {
    if (locator.degraded || locator.hasNativeOnlyConstraints) {
      throw const FormatException(
        'ignoreRegions Flutter locator cannot use coordinate, visual, state, '
        'child, descendant, or spatial constraints.',
      );
    }
    if (locator.nativeId != null || locator.role != null) {
      throw const FormatException(
        'ignoreRegions Flutter locator cannot use nativeId or role constraints.',
      );
    }
    return CockpitLocator(
      key: locator.testId,
      text: locator.text,
      tooltip: locator.label,
      matchMode: locator.matchMode,
      type: locator.type,
      path: locator.path,
      index: locator.index,
      ancestor: locator.ancestor == null
          ? null
          : _lowerIgnoreTestLocator(locator.ancestor!),
      fallbacks: <CockpitLocator>[
        for (final fallback in locator.fallbacks)
          _lowerIgnoreTestLocator(fallback),
      ],
    );
  }

  CockpitCommandExecution _failure(
    CockpitCommand command,
    Stopwatch stopwatch,
    CockpitCommandError error,
  ) => CockpitCommandExecution(
    result: CockpitCommandResult(
      success: false,
      commandId: command.commandId,
      commandType: command.commandType,
      durationMs: stopwatch.elapsedMilliseconds,
      error: error,
    ),
  );
}

String _artifactStem(String value) {
  final normalized = value.trim().toLowerCase().replaceAll(
    RegExp('[^a-z0-9._-]+'),
    '-',
  );
  return normalized.isEmpty ? 'screenshot' : normalized;
}
