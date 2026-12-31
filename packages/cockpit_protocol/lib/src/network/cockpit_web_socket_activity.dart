import 'package:collection/collection.dart';

import '../foundation/cockpit_enum.dart';
import '../foundation/cockpit_json_read.dart';

enum CockpitWebSocketDirection { sent, received }

enum CockpitWebSocketFrameKind { continuation, text, binary, close, ping, pong }

final class CockpitWebSocketFrame {
  /// Creates a CockpitWebSocketFrame.
  const CockpitWebSocketFrame({
    required this.sequence,
    required this.direction,
    required this.kind,
    required this.at,
    required this.payloadBytes,
    required this.finalFragment,
    required this.compressed,
    this.preview,
  });

  final int sequence;
  final CockpitWebSocketDirection direction;
  final CockpitWebSocketFrameKind kind;
  final DateTime at;
  final int payloadBytes;
  final bool finalFragment;
  final bool compressed;
  final String? preview;

  /// Encodes this CockpitWebSocketFrame as a JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'sequence': sequence,
    'direction': direction.name,
    'kind': kind.name,
    'at': at.toUtc().toIso8601String(),
    'payloadBytes': payloadBytes,
    'finalFragment': finalFragment,
    'compressed': compressed,
    if (preview != null) 'preview': preview,
  };

  /// Decodes a CockpitWebSocketFrame from a JSON object.
  factory CockpitWebSocketFrame.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    return CockpitWebSocketFrame(
      sequence: cockpitReadInt(json['sequence'], '$path.sequence'),
      direction: cockpitEnumFromJson(
        json['direction'],
        CockpitWebSocketDirection.values,
        '$path.direction',
      ),
      kind: cockpitEnumFromJson(
        json['kind'],
        CockpitWebSocketFrameKind.values,
        '$path.kind',
      ),
      at: cockpitReadUtcDateTime(json['at'], '$path.at'),
      payloadBytes: cockpitReadInt(json['payloadBytes'], '$path.payloadBytes'),
      finalFragment:
          cockpitReadOptionalBool(
            json['finalFragment'],
            '$path.finalFragment',
          ) ??
          true,
      compressed:
          cockpitReadOptionalBool(json['compressed'], '$path.compressed') ??
          false,
      preview: cockpitReadOptionalString(json['preview'], '$path.preview'),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CockpitWebSocketFrame &&
          other.sequence == sequence &&
          other.direction == direction &&
          other.kind == kind &&
          other.at == at &&
          other.payloadBytes == payloadBytes &&
          other.finalFragment == finalFragment &&
          other.compressed == compressed &&
          other.preview == preview;

  @override
  int get hashCode => Object.hash(
    sequence,
    direction,
    kind,
    at,
    payloadBytes,
    finalFragment,
    compressed,
    preview,
  );
}

final class CockpitWebSocketActivity {
  /// Creates a CockpitWebSocketActivity.
  const CockpitWebSocketActivity({
    required this.sentFrames,
    required this.receivedFrames,
    required this.sentBytes,
    required this.receivedBytes,
    required this.recentFrames,
    this.framesTruncated = false,
  });

  final int sentFrames;
  final int receivedFrames;
  final int sentBytes;
  final int receivedBytes;
  final List<CockpitWebSocketFrame> recentFrames;
  final bool framesTruncated;

  static const ListEquality<CockpitWebSocketFrame> _framesEquality =
      ListEquality<CockpitWebSocketFrame>();

  /// Encodes this CockpitWebSocketActivity as a JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'sentFrames': sentFrames,
    'receivedFrames': receivedFrames,
    'sentBytes': sentBytes,
    'receivedBytes': receivedBytes,
    'recentFrames': recentFrames.map((frame) => frame.toJson()).toList(),
    'framesTruncated': framesTruncated,
  };

  /// Decodes a CockpitWebSocketActivity from a JSON object.
  factory CockpitWebSocketActivity.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    final rawFrames = json['recentFrames'] == null
        ? const <Object?>[]
        : cockpitReadList(json['recentFrames'], '$path.recentFrames');
    return CockpitWebSocketActivity(
      sentFrames:
          cockpitReadOptionalInt(json['sentFrames'], '$path.sentFrames') ?? 0,
      receivedFrames:
          cockpitReadOptionalInt(
            json['receivedFrames'],
            '$path.receivedFrames',
          ) ??
          0,
      sentBytes:
          cockpitReadOptionalInt(json['sentBytes'], '$path.sentBytes') ?? 0,
      receivedBytes:
          cockpitReadOptionalInt(
            json['receivedBytes'],
            '$path.receivedBytes',
          ) ??
          0,
      recentFrames: <CockpitWebSocketFrame>[
        for (var index = 0; index < rawFrames.length; index += 1)
          CockpitWebSocketFrame.fromJson(
            cockpitReadObject(rawFrames[index], '$path.recentFrames[$index]'),
            path: '$path.recentFrames[$index]',
          ),
      ],
      framesTruncated:
          cockpitReadOptionalBool(
            json['framesTruncated'],
            '$path.framesTruncated',
          ) ??
          false,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CockpitWebSocketActivity &&
          other.sentFrames == sentFrames &&
          other.receivedFrames == receivedFrames &&
          other.sentBytes == sentBytes &&
          other.receivedBytes == receivedBytes &&
          _framesEquality.equals(other.recentFrames, recentFrames) &&
          other.framesTruncated == framesTruncated;

  @override
  int get hashCode => Object.hash(
    sentFrames,
    receivedFrames,
    sentBytes,
    receivedBytes,
    _framesEquality.hash(recentFrames),
    framesTruncated,
  );
}
