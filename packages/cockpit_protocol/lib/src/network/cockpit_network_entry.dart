import 'package:collection/collection.dart';

import '../foundation/cockpit_enum.dart';
import '../foundation/cockpit_json_read.dart';
import '../world/cockpit_world_state.dart';
import 'cockpit_web_socket_activity.dart';

enum CockpitNetworkProtocol { http, webSocket }

enum CockpitNetworkState {
  sending,
  waiting,
  receiving,
  complete,
  cancelled,
  failed,
  open,
  closing,
  closed,
}

final class CockpitNetworkEntry {
  /// Creates a CockpitNetworkEntry.
  const CockpitNetworkEntry({
    required this.requestId,
    required this.method,
    required this.uri,
    required this.startedAt,
    required this.durationMs,
    this.protocol = CockpitNetworkProtocol.http,
    this.state = CockpitNetworkState.complete,
    this.updatedAt,
    this.statusCode,
    this.requestHeaders = const <String, String>{},
    this.responseHeaders = const <String, String>{},
    this.requestBodyPreview,
    this.responseBodyPreview,
    this.requestBodyBytes = 0,
    this.responseBodyBytes = 0,
    this.requestBodyTruncated = false,
    this.responseBodyTruncated = false,
    this.webSocket,
    this.error,
    this.world,
    this.unmatchedHints = const <CockpitWorldUnmatchedHint>[],
  });

  final String requestId;
  final String method;
  final String uri;
  final DateTime startedAt;
  final int durationMs;
  final CockpitNetworkProtocol protocol;
  final CockpitNetworkState state;
  final DateTime? updatedAt;
  final int? statusCode;
  final Map<String, String> requestHeaders;
  final Map<String, String> responseHeaders;
  final String? requestBodyPreview;
  final String? responseBodyPreview;
  final int requestBodyBytes;
  final int responseBodyBytes;
  final bool requestBodyTruncated;
  final bool responseBodyTruncated;
  final CockpitWebSocketActivity? webSocket;
  final String? error;

  /// Set when a `CockpitWorld` rule answered the request instead of the network.
  final CockpitWorldMarker? world;

  /// Near-miss diagnostics explaining why active world rules did not match.
  final List<CockpitWorldUnmatchedHint> unmatchedHints;

  bool get isFailure =>
      state == CockpitNetworkState.failed ||
      error != null ||
      (statusCode != null && statusCode! >= 400);

  bool get isActive => switch (state) {
    CockpitNetworkState.sending ||
    CockpitNetworkState.waiting ||
    CockpitNetworkState.receiving ||
    CockpitNetworkState.open ||
    CockpitNetworkState.closing => true,
    CockpitNetworkState.complete ||
    CockpitNetworkState.cancelled ||
    CockpitNetworkState.failed ||
    CockpitNetworkState.closed => false,
  };

  static const MapEquality<String, String> _mapEquality =
      MapEquality<String, String>();
  static const ListEquality<CockpitWorldUnmatchedHint> _hintEquality =
      ListEquality<CockpitWorldUnmatchedHint>();

  /// Encodes this CockpitNetworkEntry as a JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'requestId': requestId,
    'method': method,
    'uri': uri,
    'startedAt': startedAt.toUtc().toIso8601String(),
    'durationMs': durationMs,
    'protocol': protocol.name,
    'state': state.name,
    if (updatedAt != null) 'updatedAt': updatedAt!.toUtc().toIso8601String(),
    if (statusCode != null) 'statusCode': statusCode,
    'requestHeaders': requestHeaders,
    'responseHeaders': responseHeaders,
    if (requestBodyPreview != null) 'requestBodyPreview': requestBodyPreview,
    if (responseBodyPreview != null) 'responseBodyPreview': responseBodyPreview,
    'requestBodyBytes': requestBodyBytes,
    'responseBodyBytes': responseBodyBytes,
    'requestBodyTruncated': requestBodyTruncated,
    'responseBodyTruncated': responseBodyTruncated,
    if (webSocket != null) 'webSocket': webSocket!.toJson(),
    if (error != null) 'error': error,
    if (world != null) 'world': world!.toJson(),
    if (unmatchedHints.isNotEmpty)
      'unmatchedHints': unmatchedHints
          .map((hint) => hint.toJson())
          .toList(growable: false),
  };

  /// Decodes a CockpitNetworkEntry from a JSON object.
  factory CockpitNetworkEntry.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    final webSocketJson = cockpitReadOptionalObject(
      json['webSocket'],
      '$path.webSocket',
    );
    final worldJson = cockpitReadOptionalObject(json['world'], '$path.world');
    final rawHints = json['unmatchedHints'] == null
        ? const <Object?>[]
        : cockpitReadList(json['unmatchedHints'], '$path.unmatchedHints');
    return CockpitNetworkEntry(
      requestId: cockpitReadString(json['requestId'], '$path.requestId'),
      method: cockpitReadString(json['method'], '$path.method'),
      uri: cockpitReadString(json['uri'], '$path.uri'),
      startedAt: cockpitReadUtcDateTime(json['startedAt'], '$path.startedAt'),
      durationMs:
          cockpitReadOptionalInt(json['durationMs'], '$path.durationMs') ?? 0,
      protocol: json['protocol'] == null
          ? CockpitNetworkProtocol.http
          : cockpitEnumFromJson(
              json['protocol'],
              CockpitNetworkProtocol.values,
              '$path.protocol',
            ),
      state: json['state'] == null
          ? CockpitNetworkState.complete
          : cockpitEnumFromJson(
              json['state'],
              CockpitNetworkState.values,
              '$path.state',
            ),
      updatedAt: cockpitReadOptionalUtcDateTime(
        json['updatedAt'],
        '$path.updatedAt',
      ),
      statusCode: cockpitReadOptionalInt(
        json['statusCode'],
        '$path.statusCode',
      ),
      requestHeaders: json['requestHeaders'] == null
          ? const <String, String>{}
          : cockpitReadStringMap(
              json['requestHeaders'],
              '$path.requestHeaders',
            ),
      responseHeaders: json['responseHeaders'] == null
          ? const <String, String>{}
          : cockpitReadStringMap(
              json['responseHeaders'],
              '$path.responseHeaders',
            ),
      requestBodyPreview: cockpitReadOptionalString(
        json['requestBodyPreview'],
        '$path.requestBodyPreview',
      ),
      responseBodyPreview: cockpitReadOptionalString(
        json['responseBodyPreview'],
        '$path.responseBodyPreview',
      ),
      requestBodyBytes:
          cockpitReadOptionalInt(
            json['requestBodyBytes'],
            '$path.requestBodyBytes',
          ) ??
          0,
      responseBodyBytes:
          cockpitReadOptionalInt(
            json['responseBodyBytes'],
            '$path.responseBodyBytes',
          ) ??
          0,
      requestBodyTruncated:
          cockpitReadOptionalBool(
            json['requestBodyTruncated'],
            '$path.requestBodyTruncated',
          ) ??
          false,
      responseBodyTruncated:
          cockpitReadOptionalBool(
            json['responseBodyTruncated'],
            '$path.responseBodyTruncated',
          ) ??
          false,
      webSocket: webSocketJson == null
          ? null
          : CockpitWebSocketActivity.fromJson(
              webSocketJson,
              path: '$path.webSocket',
            ),
      error: cockpitReadOptionalString(json['error'], '$path.error'),
      world: worldJson == null
          ? null
          : CockpitWorldMarker.fromJson(worldJson, path: '$path.world'),
      unmatchedHints: <CockpitWorldUnmatchedHint>[
        for (var index = 0; index < rawHints.length; index += 1)
          CockpitWorldUnmatchedHint.fromJson(
            cockpitReadObject(rawHints[index], '$path.unmatchedHints[$index]'),
            path: '$path.unmatchedHints[$index]',
          ),
      ],
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitNetworkEntry &&
            other.requestId == requestId &&
            other.method == method &&
            other.uri == uri &&
            other.startedAt == startedAt &&
            other.durationMs == durationMs &&
            other.protocol == protocol &&
            other.state == state &&
            other.updatedAt == updatedAt &&
            other.statusCode == statusCode &&
            _mapEquality.equals(other.requestHeaders, requestHeaders) &&
            _mapEquality.equals(other.responseHeaders, responseHeaders) &&
            other.requestBodyPreview == requestBodyPreview &&
            other.responseBodyPreview == responseBodyPreview &&
            other.requestBodyBytes == requestBodyBytes &&
            other.responseBodyBytes == responseBodyBytes &&
            other.requestBodyTruncated == requestBodyTruncated &&
            other.responseBodyTruncated == responseBodyTruncated &&
            other.webSocket == webSocket &&
            other.error == error &&
            other.world == world &&
            _hintEquality.equals(other.unmatchedHints, unmatchedHints);
  }

  @override
  int get hashCode => Object.hashAll(<Object?>[
    requestId,
    method,
    uri,
    startedAt,
    durationMs,
    protocol,
    state,
    updatedAt,
    statusCode,
    _mapEquality.hash(requestHeaders),
    _mapEquality.hash(responseHeaders),
    requestBodyPreview,
    responseBodyPreview,
    requestBodyBytes,
    responseBodyBytes,
    requestBodyTruncated,
    responseBodyTruncated,
    webSocket,
    error,
    world,
    _hintEquality.hash(unmatchedHints),
  ]);
}
