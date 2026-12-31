import 'package:collection/collection.dart';

import '../foundation/cockpit_json_read.dart';

enum CockpitRuntimeEventKind {
  flutterError('flutterError'),
  uncaughtError('uncaughtError'),
  debugLog('debugLog');

  /// Creates a CockpitRuntimeEventKind.
  const CockpitRuntimeEventKind(this.jsonValue);

  final String jsonValue;

  static CockpitRuntimeEventKind fromJson(
    Object? json, {
    String path = r'$.kind',
  }) =>
      cockpitReadJsonValueEnum(json, values, (value) => value.jsonValue, path);
}

enum CockpitRuntimeEventSeverity {
  info('info'),
  warning('warning'),
  error('error');

  /// Creates a CockpitRuntimeEventSeverity.
  const CockpitRuntimeEventSeverity(this.jsonValue);

  final String jsonValue;

  static CockpitRuntimeEventSeverity fromJson(
    Object? json, {
    String path = r'$.severity',
  }) =>
      cockpitReadJsonValueEnum(json, values, (value) => value.jsonValue, path);
}

final class CockpitRuntimeEvent {
  /// Creates a CockpitRuntimeEvent.
  const CockpitRuntimeEvent({
    required this.eventId,
    required this.kind,
    required this.severity,
    required this.message,
    required this.recordedAt,
    this.routeName,
    this.source,
    this.details = const <String, String>{},
    this.stackTracePreview,
    this.stackTraceTruncated = false,
  });

  final String eventId;
  final CockpitRuntimeEventKind kind;
  final CockpitRuntimeEventSeverity severity;
  final String message;
  final DateTime recordedAt;
  final String? routeName;
  final String? source;
  final Map<String, String> details;
  final String? stackTracePreview;
  final bool stackTraceTruncated;

  static const MapEquality<String, String> _mapEquality =
      MapEquality<String, String>();

  bool get isError => severity == CockpitRuntimeEventSeverity.error;
  bool get isWarning => severity == CockpitRuntimeEventSeverity.warning;

  /// Encodes this CockpitRuntimeEvent as a JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'eventId': eventId,
    'kind': kind.jsonValue,
    'severity': severity.jsonValue,
    'message': message,
    'recordedAt': recordedAt.toUtc().toIso8601String(),
    if (routeName != null) 'routeName': routeName,
    if (source != null) 'source': source,
    'details': details,
    if (stackTracePreview != null) 'stackTracePreview': stackTracePreview,
    'stackTraceTruncated': stackTraceTruncated,
  };

  /// Decodes a CockpitRuntimeEvent from a JSON object.
  factory CockpitRuntimeEvent.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    return CockpitRuntimeEvent(
      eventId: cockpitReadString(json['eventId'], '$path.eventId'),
      kind: CockpitRuntimeEventKind.fromJson(json['kind'], path: '$path.kind'),
      severity: CockpitRuntimeEventSeverity.fromJson(
        json['severity'],
        path: '$path.severity',
      ),
      message: cockpitReadString(json['message'], '$path.message'),
      recordedAt: cockpitReadUtcDateTime(
        json['recordedAt'],
        '$path.recordedAt',
      ),
      routeName: cockpitReadOptionalString(
        json['routeName'],
        '$path.routeName',
      ),
      source: cockpitReadOptionalString(json['source'], '$path.source'),
      details: json['details'] == null
          ? const <String, String>{}
          : cockpitReadStringMap(json['details'], '$path.details'),
      stackTracePreview: cockpitReadOptionalString(
        json['stackTracePreview'],
        '$path.stackTracePreview',
      ),
      stackTraceTruncated:
          cockpitReadOptionalBool(
            json['stackTraceTruncated'],
            '$path.stackTraceTruncated',
          ) ??
          false,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitRuntimeEvent &&
            other.eventId == eventId &&
            other.kind == kind &&
            other.severity == severity &&
            other.message == message &&
            other.recordedAt == recordedAt &&
            other.routeName == routeName &&
            other.source == source &&
            _mapEquality.equals(other.details, details) &&
            other.stackTracePreview == stackTracePreview &&
            other.stackTraceTruncated == stackTraceTruncated;
  }

  @override
  int get hashCode => Object.hash(
    eventId,
    kind,
    severity,
    message,
    recordedAt,
    routeName,
    source,
    _mapEquality.hash(details),
    stackTracePreview,
    stackTraceTruncated,
  );
}
