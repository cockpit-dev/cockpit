import '../capture/cockpit_capture_profile.dart';
import '../foundation/cockpit_json_read.dart';
import '../runtime/cockpit_snapshot_options.dart';
import 'cockpit_locator.dart';

enum CockpitScreenshotReason {
  baseline('baseline'),
  beforeAction('before_action'),
  afterAction('after_action'),
  assertionFailure('assertion_failure'),
  acceptance('acceptance');

  /// Creates a CockpitScreenshotReason.
  const CockpitScreenshotReason(this.jsonValue);

  final String jsonValue;

  static CockpitScreenshotReason fromJson(
    Object? json, {
    String path = r'$.reason',
  }) =>
      cockpitReadJsonValueEnum(json, values, (value) => value.jsonValue, path);
}

final class CockpitScreenshotRequest {
  /// Creates a CockpitScreenshotRequest.
  const CockpitScreenshotRequest({
    required this.reason,
    required this.name,
    this.includeSnapshot = false,
    this.attachToStep = false,
    this.snapshotOptions,
    this.profile,
    this.allowFallback,
    this.cropLocator,
  });

  final CockpitScreenshotReason reason;
  final String name;
  final bool includeSnapshot;
  final bool attachToStep;
  final CockpitSnapshotOptions? snapshotOptions;
  final CockpitCaptureProfile? profile;
  final bool? allowFallback;
  final CockpitLocator? cropLocator;

  bool get allowsFallback => allowFallback ?? true;

  /// Encodes this CockpitScreenshotRequest as a JSON object.
  Map<String, Object?> toJson() => {
    'reason': reason.jsonValue,
    'name': name,
    'includeSnapshot': includeSnapshot,
    'attachToStep': attachToStep,
    if (snapshotOptions != null) 'snapshotOptions': snapshotOptions!.toJson(),
    if (profile != null) 'profile': profile!.name,
    if (allowFallback != null) 'allowFallback': allowFallback,
    if (cropLocator != null) 'cropLocator': cropLocator!.toJson(),
  };

  /// Decodes a CockpitScreenshotRequest from a JSON object.
  factory CockpitScreenshotRequest.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    final snapshotOptionsJson = cockpitReadOptionalObject(
      json['snapshotOptions'],
      '$path.snapshotOptions',
    );
    final cropLocatorJson = cockpitReadOptionalObject(
      json['cropLocator'],
      '$path.cropLocator',
    );
    return CockpitScreenshotRequest(
      reason: CockpitScreenshotReason.fromJson(
        json['reason'],
        path: '$path.reason',
      ),
      name: cockpitReadString(json['name'], '$path.name'),
      includeSnapshot:
          cockpitReadOptionalBool(
            json['includeSnapshot'],
            '$path.includeSnapshot',
          ) ??
          false,
      attachToStep:
          cockpitReadOptionalBool(json['attachToStep'], '$path.attachToStep') ??
          false,
      snapshotOptions: snapshotOptionsJson == null
          ? null
          : CockpitSnapshotOptions.fromJson(snapshotOptionsJson),
      profile: json['profile'] == null
          ? null
          : CockpitCaptureProfile.fromJson(
              json['profile'],
              path: '$path.profile',
            ),
      allowFallback: cockpitReadOptionalBool(
        json['allowFallback'],
        '$path.allowFallback',
      ),
      cropLocator: cropLocatorJson == null
          ? null
          : CockpitLocator.fromJson(cropLocatorJson, path: '$path.cropLocator'),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitScreenshotRequest &&
            other.reason == reason &&
            other.name == name &&
            other.includeSnapshot == includeSnapshot &&
            other.attachToStep == attachToStep &&
            other.snapshotOptions == snapshotOptions &&
            other.profile == profile &&
            other.allowFallback == allowFallback &&
            other.cropLocator == cropLocator;
  }

  @override
  int get hashCode => Object.hash(
    reason,
    name,
    includeSnapshot,
    attachToStep,
    snapshotOptions,
    profile,
    allowFallback,
    cropLocator,
  );

  /// Returns a copy of this CockpitScreenshotRequest with supplied fields replaced.
  CockpitScreenshotRequest copyWith({
    CockpitScreenshotReason? reason,
    String? name,
    bool? includeSnapshot,
    bool? attachToStep,
    CockpitSnapshotOptions? snapshotOptions,
    Object? profile = _unsetField,
    Object? allowFallback = _unsetField,
    Object? cropLocator = _unsetField,
  }) {
    return CockpitScreenshotRequest(
      reason: reason ?? this.reason,
      name: name ?? this.name,
      includeSnapshot: includeSnapshot ?? this.includeSnapshot,
      attachToStep: attachToStep ?? this.attachToStep,
      snapshotOptions: snapshotOptions ?? this.snapshotOptions,
      profile: identical(profile, _unsetField)
          ? this.profile
          : profile as CockpitCaptureProfile?,
      allowFallback: identical(allowFallback, _unsetField)
          ? this.allowFallback
          : allowFallback as bool?,
      cropLocator: identical(cropLocator, _unsetField)
          ? this.cropLocator
          : cropLocator as CockpitLocator?,
    );
  }
}

const Object _unsetField = Object();
