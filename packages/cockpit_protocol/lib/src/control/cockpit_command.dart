import 'package:collection/collection.dart';

import '../foundation/cockpit_json_read.dart';
import '../runtime/cockpit_snapshot_options.dart';
import 'cockpit_capture_failure_policy.dart';
import 'cockpit_capture_policy.dart';
import 'cockpit_command_type.dart';
import 'cockpit_locator.dart';
import 'cockpit_screenshot_request.dart';

final class CockpitCommand {
  /// Creates a CockpitCommand.
  CockpitCommand({
    required this.commandId,
    required this.commandType,
    this.locator,
    Map<String, Object?> parameters = const <String, Object?>{},
    this.capturePolicy = CockpitCapturePolicy.none,
    this.captureFailurePolicy = CockpitCaptureFailurePolicy.failCommand,
    this.timeoutMs,
    this.snapshotOptions,
    this.screenshotRequest,
  }) : parameters = Map.unmodifiable(parameters);

  final String commandId;
  final CockpitCommandType commandType;
  final CockpitLocator? locator;
  final Map<String, Object?> parameters;
  final CockpitCapturePolicy capturePolicy;
  final CockpitCaptureFailurePolicy captureFailurePolicy;
  final int? timeoutMs;
  final CockpitSnapshotOptions? snapshotOptions;
  final CockpitScreenshotRequest? screenshotRequest;

  static const MapEquality<String, Object?> _mapEquality =
      MapEquality<String, Object?>();

  /// Encodes this CockpitCommand as a JSON object.
  Map<String, Object?> toJson() => {
    'commandId': commandId,
    'commandType': commandType.name,
    if (locator != null) 'locator': locator!.toJson(),
    'parameters': parameters,
    'capturePolicy': capturePolicy.name,
    if (captureFailurePolicy != CockpitCaptureFailurePolicy.failCommand)
      'captureFailurePolicy': captureFailurePolicy.name,
    if (timeoutMs != null) 'timeoutMs': timeoutMs,
    if (snapshotOptions != null) 'snapshotOptions': snapshotOptions!.toJson(),
    if (screenshotRequest != null)
      'screenshotRequest': screenshotRequest!.toJson(),
  };

  /// Decodes a CockpitCommand from a JSON object.
  factory CockpitCommand.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    final locatorJson = cockpitReadOptionalObject(
      json['locator'],
      '$path.locator',
    );
    final snapshotOptionsJson = cockpitReadOptionalObject(
      json['snapshotOptions'],
      '$path.snapshotOptions',
    );
    final screenshotRequestJson = cockpitReadOptionalObject(
      json['screenshotRequest'],
      '$path.screenshotRequest',
    );
    final parametersJson = cockpitReadOptionalObject(
      json['parameters'],
      '$path.parameters',
    );

    return CockpitCommand(
      commandId: cockpitReadString(json['commandId'], '$path.commandId'),
      commandType: CockpitCommandType.fromJson(
        json['commandType'],
        path: '$path.commandType',
      ),
      locator: locatorJson == null
          ? null
          : CockpitLocator.fromJson(locatorJson, path: '$path.locator'),
      parameters: parametersJson ?? const <String, Object?>{},
      capturePolicy: json['capturePolicy'] == null
          ? CockpitCapturePolicy.none
          : CockpitCapturePolicy.fromJson(
              json['capturePolicy'],
              path: '$path.capturePolicy',
            ),
      captureFailurePolicy: json['captureFailurePolicy'] == null
          ? CockpitCaptureFailurePolicy.failCommand
          : CockpitCaptureFailurePolicy.fromJson(
              json['captureFailurePolicy'],
              path: '$path.captureFailurePolicy',
            ),
      timeoutMs: cockpitReadOptionalInt(json['timeoutMs'], '$path.timeoutMs'),
      snapshotOptions: snapshotOptionsJson == null
          ? null
          : CockpitSnapshotOptions.fromJson(snapshotOptionsJson),
      screenshotRequest: screenshotRequestJson == null
          ? null
          : CockpitScreenshotRequest.fromJson(
              screenshotRequestJson,
              path: '$path.screenshotRequest',
            ),
    );
  }

  /// Returns a copy of this CockpitCommand with supplied fields replaced.
  CockpitCommand copyWith({
    String? commandId,
    CockpitCommandType? commandType,
    CockpitLocator? locator,
    Map<String, Object?>? parameters,
    CockpitCapturePolicy? capturePolicy,
    CockpitCaptureFailurePolicy? captureFailurePolicy,
    int? timeoutMs,
    CockpitSnapshotOptions? snapshotOptions,
    CockpitScreenshotRequest? screenshotRequest,
  }) {
    return CockpitCommand(
      commandId: commandId ?? this.commandId,
      commandType: commandType ?? this.commandType,
      locator: locator ?? this.locator,
      parameters: parameters ?? this.parameters,
      capturePolicy: capturePolicy ?? this.capturePolicy,
      captureFailurePolicy: captureFailurePolicy ?? this.captureFailurePolicy,
      timeoutMs: timeoutMs ?? this.timeoutMs,
      snapshotOptions: snapshotOptions ?? this.snapshotOptions,
      screenshotRequest: screenshotRequest ?? this.screenshotRequest,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitCommand &&
            other.commandId == commandId &&
            other.commandType == commandType &&
            other.locator == locator &&
            _mapEquality.equals(other.parameters, parameters) &&
            other.capturePolicy == capturePolicy &&
            other.captureFailurePolicy == captureFailurePolicy &&
            other.timeoutMs == timeoutMs &&
            other.snapshotOptions == snapshotOptions &&
            other.screenshotRequest == screenshotRequest;
  }

  @override
  int get hashCode => Object.hash(
    commandId,
    commandType,
    locator,
    _mapEquality.hash(parameters),
    capturePolicy,
    captureFailurePolicy,
    timeoutMs,
    snapshotOptions,
    screenshotRequest,
  );
}
