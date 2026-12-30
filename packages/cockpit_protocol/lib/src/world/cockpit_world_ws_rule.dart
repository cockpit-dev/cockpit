import 'dart:convert';

import 'package:collection/collection.dart';

import '../foundation/cockpit_foundation_value_reader.dart';
import 'cockpit_world_limits.dart';
import 'cockpit_world_validation.dart';

/// How a matched WebSocket rule handles the connection.
enum CockpitWorldWsMode { silent, script, abort }

/// One inbound frame delivered by a scripted WebSocket rule.
///
/// Exactly one of [text] or [bytesBase64] must be provided.
final class CockpitWorldWsFrame {
  CockpitWorldWsFrame({this.delayMs = 0, this.text, this.bytesBase64}) {
    validateDelayMs(delayMs, cockpitWorldDelayMaximumMs, r'$.delayMs');
    if ((text != null) == (bytesBase64 != null)) {
      throw const FormatException(
        'WS frame requires exactly one of text or bytesBase64.',
      );
    }
    if (text != null) {
      validateUtf8Length(text!, cockpitWorldInlineBodyMaximumBytes, r'$.text');
    } else {
      final decoded = base64Decode(bytesBase64!);
      if (decoded.length > cockpitWorldInlineBodyMaximumBytes) {
        throw const FormatException(
          'WS binary frame exceeds $cockpitWorldInlineBodyMaximumBytes bytes.',
        );
      }
    }
  }

  final int delayMs;
  final String? text;
  final String? bytesBase64;

  Map<String, Object?> toJson() => <String, Object?>{
    if (delayMs != 0) 'delayMs': delayMs,
    if (text != null) 'text': text,
    if (bytesBase64 != null) 'bytesBase64': bytesBase64,
  };

  factory CockpitWorldWsFrame.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    CockpitFoundationValueReader.keys(json, const <String>{
      'delayMs',
      'text',
      'bytesBase64',
    }, path);
    final hasText = json.containsKey('text');
    final hasBytes = json.containsKey('bytesBase64');
    if (hasText == hasBytes) {
      throw FormatException(
        'WS frame requires exactly one of text or bytesBase64 at $path.',
      );
    }
    final delayMs = json.containsKey('delayMs')
        ? CockpitFoundationValueReader.integer(
            json['delayMs'],
            '$path.delayMs',
            min: 0,
            max: cockpitWorldDelayMaximumMs,
          )
        : 0;
    if (hasText) {
      return CockpitWorldWsFrame(
        delayMs: delayMs,
        text: CockpitFoundationValueReader.boundedString(
          json['text'],
          '$path.text',
          maximum: cockpitWorldInlineBodyMaximumBytes,
        ),
      );
    }
    final encoded = json['bytesBase64'];
    if (encoded is! String) {
      throw FormatException(
        'WS frame bytesBase64 must be a string at $path.bytesBase64.',
      );
    }
    return CockpitWorldWsFrame(delayMs: delayMs, bytesBase64: encoded);
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitWorldWsFrame &&
            other.delayMs == delayMs &&
            other.text == text &&
            other.bytesBase64 == bytesBase64;
  }

  @override
  int get hashCode => Object.hash(delayMs, text, bytesBase64);
}

/// One WebSocket rule in a `cockpit.world/v1` declaration.
final class CockpitWorldWsRule {
  CockpitWorldWsRule._({
    required this.id,
    required this.host,
    required this.port,
    required this.path,
    required this.mode,
    required this.frames,
  });

  factory CockpitWorldWsRule({
    required String id,
    String? host,
    int? port,
    required String path,
    CockpitWorldWsMode mode = CockpitWorldWsMode.silent,
    List<CockpitWorldWsFrame> frames = const <CockpitWorldWsFrame>[],
  }) {
    final normalizedId = CockpitFoundationValueReader.id(id, r'$.id');
    final target = validateWorldHostAndPort(host, port, r'$.host');
    final normalizedPath = validateWorldPath(path, r'$.path');
    final frozenFrames = List<CockpitWorldWsFrame>.unmodifiable(frames);
    if (frozenFrames.length > cockpitWorldEventMaximumCount) {
      throw const FormatException(
        'WS rule declares at most $cockpitWorldEventMaximumCount frames.',
      );
    }
    if (mode == CockpitWorldWsMode.script) {
      if (frozenFrames.isEmpty) {
        throw const FormatException(
          'A scripted WS rule requires non-empty frames.',
        );
      }
    } else if (frozenFrames.isNotEmpty) {
      throw FormatException('A ${mode.name} WS rule cannot declare frames.');
    }

    return CockpitWorldWsRule._(
      id: normalizedId,
      host: host == null ? null : target.host,
      port: target.port,
      path: normalizedPath,
      mode: mode,
      frames: frozenFrames,
    );
  }

  final String id;
  final String? host;
  final int? port;
  final String path;
  final CockpitWorldWsMode mode;
  final List<CockpitWorldWsFrame> frames;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    if (host != null) 'host': port == null ? host : '$host:$port',
    'path': path,
    if (mode != CockpitWorldWsMode.silent) 'mode': mode.name,
    if (frames.isNotEmpty)
      'frames': frames.map((f) => f.toJson()).toList(growable: false),
  };

  factory CockpitWorldWsRule.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    CockpitFoundationValueReader.keys(
      json,
      const <String>{'id', 'host', 'path', 'mode', 'frames'},
      path,
      required: const <String>{'id', 'path'},
    );
    final mode = json.containsKey('mode')
        ? parseWorldEnum(json['mode'], CockpitWorldWsMode.values, '$path.mode')
        : CockpitWorldWsMode.silent;
    final hasFrames = json.containsKey('frames');
    if (mode == CockpitWorldWsMode.script) {
      if (!hasFrames || json['frames'] == null) {
        throw FormatException(
          'A scripted WS rule requires non-empty "frames" at $path.',
        );
      }
    } else if (hasFrames) {
      throw FormatException(
        'A ${mode.name} WS rule cannot declare "frames" at $path.',
      );
    }

    final rawHost = json['host'];
    ({String host, int? port})? target;
    if (rawHost != null) {
      target = validateWorldHostAndPort(
        CockpitFoundationValueReader.string(
          rawHost,
          '$path.host',
          maximum: 255,
        ),
        null,
        '$path.host',
      );
    }
    final frames = <CockpitWorldWsFrame>[];
    if (hasFrames) {
      final rawFrames = CockpitFoundationValueReader.list(
        json['frames'],
        '$path.frames',
      );
      if (rawFrames.length > cockpitWorldEventMaximumCount) {
        throw FormatException(
          'WS rule declares at most $cockpitWorldEventMaximumCount frames at $path.frames.',
        );
      }
      for (var i = 0; i < rawFrames.length; i += 1) {
        final framePath = '$path.frames[$i]';
        frames.add(
          CockpitWorldWsFrame.fromJson(
            CockpitFoundationValueReader.object(rawFrames[i], framePath),
            path: framePath,
          ),
        );
      }
    }

    return CockpitWorldWsRule(
      id: CockpitFoundationValueReader.id(json['id'], '$path.id'),
      host: rawHost == null ? null : target!.host,
      port: target?.port,
      path: validateWorldPath(json['path'], '$path.path'),
      mode: mode,
      frames: frames,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitWorldWsRule &&
            other.id == id &&
            other.host == host &&
            other.port == port &&
            other.path == path &&
            other.mode == mode &&
            const ListEquality<CockpitWorldWsFrame>().equals(
              other.frames,
              frames,
            );
  }

  @override
  int get hashCode => Object.hash(
    id,
    host,
    port,
    path,
    mode,
    const ListEquality<CockpitWorldWsFrame>().hash(frames),
  );
}
