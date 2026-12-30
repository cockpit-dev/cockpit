// ignore_for_file: deprecated_member_use

import 'dart:io';
import 'dart:typed_data';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;

import '../adapters/cockpit_capture_adapter.dart';
import 'cockpit_screenshot_inspector.dart';

typedef CockpitCaptureProcessStarter =
    Future<Process> Function(String executable, List<String> arguments);
typedef CockpitCaptureProcessRunner =
    Future<ProcessResult> Function(String executable, List<String> arguments);
typedef CockpitCaptureTempFileFactory = Future<File> Function(String basename);

/// Minimum width and height a host-produced screenshot must reach to count
/// as a real screen artifact. This only rejects degenerate 1x1/2x1-class
/// outputs (empty desktops, broken pipe stubs); it stays far below real
/// device dimensions so round watch faces and other unusual form factors
/// keep passing.
const int cockpitMinimumHostScreenshotDimension = 16;

const String cockpitCaptureTempDirPrefix = 'flutter_cockpit_capture_';

abstract interface class CockpitHostCaptureAdapter
    implements CockpitCaptureAdapter {}

Future<File> cockpitCreateCaptureTempFile(String basename) async {
  final directory = await Directory.systemTemp.createTemp(
    cockpitCaptureTempDirPrefix,
  );
  return File(p.join(directory.path, basename));
}

Future<bool> cockpitDeleteOwnedCaptureTempDir(File file) async {
  try {
    final parent = file.parent;
    if (!p.basename(parent.path).startsWith(cockpitCaptureTempDirPrefix)) {
      return false;
    }
    if (!await parent.exists()) {
      return true;
    }
    final systemTemp = p.normalize(
      await Directory.systemTemp.resolveSymbolicLinks(),
    );
    final parentContainer = p.normalize(
      await parent.parent.resolveSymbolicLinks(),
    );
    if (!p.equals(parentContainer, systemTemp)) {
      return false;
    }
    await parent.delete(recursive: true);
    return true;
  } on Object {
    return false;
  }
}

Future<void> cockpitDeleteCaptureTempFile(File file) async {
  if (await cockpitDeleteOwnedCaptureTempDir(file)) {
    return;
  }
  try {
    if (await file.exists()) {
      await file.delete();
    }
  } on Object {
    // Capture failure remains authoritative if cleanup also fails.
  }
}

CockpitArtifactRef cockpitCaptureArtifactForRequest(
  CockpitScreenshotRequest request, {
  DateTime? now,
}) {
  return CockpitArtifactRef(
    role: 'screenshot',
    relativePath: cockpitScreenshotRelativePathFor(request, now: now),
  );
}

String cockpitCaptureFileName(String captureName) {
  final basename = cockpitSanitizeArtifactNameToken(
    captureName,
    fallback: 'capture',
  );
  return '$basename.png';
}

CockpitCommandExecution cockpitFailedCaptureExecution({
  required CockpitCommand command,
  required int durationMs,
  required String message,
  Map<String, Object?> details = const <String, Object?>{},
}) {
  return CockpitCommandExecution(
    result: CockpitCommandResult(
      success: false,
      commandId: command.commandId,
      commandType: command.commandType,
      durationMs: durationMs,
      requestedCaptureProfile: _captureProfileFor(command.screenshotRequest),
      error: CockpitCommandError.captureFailed(
        message: message,
        details: details,
      ),
    ),
  );
}

CockpitCommandExecution cockpitSuccessfulHostCaptureExecution({
  required CockpitCommand command,
  required CockpitArtifactRef artifact,
  required int durationMs,
  Map<String, Object?>? snapshot,
  required String sourceFilePath,
}) {
  return CockpitCommandExecution(
    result: CockpitCommandResult(
      success: true,
      commandId: command.commandId,
      commandType: command.commandType,
      durationMs: durationMs,
      artifacts: <CockpitArtifactRef>[artifact],
      snapshot: snapshot,
      requestedCaptureProfile: _captureProfileFor(command.screenshotRequest),
      resolvedCaptureKind: CockpitCaptureKind.hostSystem,
    ),
    artifactSourcePaths: <String, String>{
      artifact.relativePath: sourceFilePath,
    },
  );
}

Future<CockpitCommandExecution> cockpitValidateHostCaptureOutput({
  required CockpitCommand command,
  required CockpitArtifactRef artifact,
  required int durationMs,
  required File outputFile,
  required String captureDescription,
  Map<String, Object?> details = const <String, Object?>{},
}) async {
  late final Uint8List bytes;
  try {
    if (!await outputFile.exists()) {
      await cockpitDeleteCaptureTempFile(outputFile);
      return cockpitFailedCaptureExecution(
        command: command,
        durationMs: durationMs,
        message: '$captureDescription did not produce a PNG artifact.',
        details: <String, Object?>{...details, 'artifactStatus': 'missing'},
      );
    }
    bytes = await outputFile.readAsBytes();
  } on Object catch (error) {
    await cockpitDeleteCaptureTempFile(outputFile);
    return cockpitFailedCaptureExecution(
      command: command,
      durationMs: durationMs,
      message: '$captureDescription produced an unreadable PNG artifact.',
      details: <String, Object?>{
        ...details,
        'artifactStatus': 'unreadable',
        'error': error.toString(),
      },
    );
  }

  try {
    await const CockpitImageScreenshotInspector().inspect(
      bytes,
      requireVisiblePixels:
          command.screenshotRequest?.reason ==
          CockpitScreenshotReason.acceptance,
      minimumWidth: cockpitMinimumHostScreenshotDimension,
      minimumHeight: cockpitMinimumHostScreenshotDimension,
      requireNonBlackout: true,
    );
  } on CockpitScreenshotValidationException catch (error) {
    await cockpitDeleteCaptureTempFile(outputFile);
    return cockpitFailedCaptureExecution(
      command: command,
      durationMs: durationMs,
      message: switch (error.code) {
        'screenshotEmpty' =>
          '$captureDescription produced an empty PNG artifact.',
        'screenshotBlackout' =>
          '$captureDescription produced a blacked-out PNG artifact.',
        _ => '$captureDescription produced an invalid PNG artifact.',
      },
      details: <String, Object?>{
        ...details,
        'validationCode': error.code,
        'validationMessage': error.message,
      },
    );
  }

  return cockpitSuccessfulHostCaptureExecution(
    command: command,
    artifact: artifact,
    durationMs: durationMs,
    sourceFilePath: outputFile.path,
  );
}

CockpitCaptureProfile? _captureProfileFor(CockpitScreenshotRequest? request) {
  if (request == null) {
    return null;
  }
  if (request.profile case final profile?) {
    return profile;
  }
  return request.reason == CockpitScreenshotReason.acceptance
      ? CockpitCaptureProfile.acceptance
      : CockpitCaptureProfile.diagnostic;
}
