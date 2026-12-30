import 'dart:convert';

import 'package:collection/collection.dart';

import '../foundation/cockpit_foundation_value_reader.dart';
import 'cockpit_world_channel_rule.dart';
import 'cockpit_world_environment.dart';
import 'cockpit_world_fixture.dart';
import 'cockpit_world_http_rule.dart';
import 'cockpit_world_limits.dart';
import 'cockpit_world_validation.dart';
import 'cockpit_world_ws_rule.dart';

/// Canonical schema version for deterministic world declarations.
const String cockpitWorldSchemaVersion = 'cockpit.world/v1';

/// Policy applied when an outbound HTTP request matches no rule in the world.
enum CockpitWorldUnmatchedPolicy { passthrough, abort, fail }

/// Canonical `cockpit.world/v1` deterministic world declaration.
final class CockpitWorld {
  CockpitWorld({
    this.schemaVersion = cockpitWorldSchemaVersion,
    required String world,
    this.unmatchedPolicy = CockpitWorldUnmatchedPolicy.passthrough,
    this.environment,
    List<CockpitWorldHttpRule> http = const <CockpitWorldHttpRule>[],
    List<CockpitWorldWsRule> ws = const <CockpitWorldWsRule>[],
    List<CockpitWorldChannelRule> channel = const <CockpitWorldChannelRule>[],
    List<CockpitWorldFixture> fixtures = const <CockpitWorldFixture>[],
    Map<String, Object?> extensions = const <String, Object?>{},
  }) : world = _validateWorldName(world, r'$.world'),
       http = List<CockpitWorldHttpRule>.unmodifiable(http),
       ws = List<CockpitWorldWsRule>.unmodifiable(ws),
       channel = List<CockpitWorldChannelRule>.unmodifiable(channel),
       fixtures = List<CockpitWorldFixture>.unmodifiable(fixtures),
       extensions = CockpitFoundationValueReader.jsonObject(
         extensions,
         r'$.extensions',
       ) {
    if (schemaVersion != cockpitWorldSchemaVersion) {
      throw FormatException(
        'Unsupported world schemaVersion "$schemaVersion". Expected "$cockpitWorldSchemaVersion".',
      );
    }
    _checkRuleLayer(this.http, (rule) => rule.id, r'$.http');
    _checkRuleLayer(this.ws, (rule) => rule.id, r'$.ws');
    _checkRuleLayer(this.channel, (rule) => rule.id, r'$.channel');
    if (this.fixtures.length > cockpitWorldFixtureMaximumCount) {
      throw const FormatException(
        'A world declares at most $cockpitWorldFixtureMaximumCount fixtures.',
      );
    }
    if (encodedByteLength > cockpitWorldMaximumBytes) {
      throw const FormatException(
        'Encoded world exceeds $cockpitWorldMaximumBytes UTF-8 bytes.',
      );
    }
  }

  final String schemaVersion;
  final String world;
  final CockpitWorldUnmatchedPolicy unmatchedPolicy;
  final CockpitWorldEnvironment? environment;
  final List<CockpitWorldHttpRule> http;
  final List<CockpitWorldWsRule> ws;
  final List<CockpitWorldChannelRule> channel;
  final List<CockpitWorldFixture> fixtures;
  final Map<String, Object?> extensions;

  static const DeepCollectionEquality _deep = DeepCollectionEquality();

  static String _validateWorldName(Object? value, String path) {
    final name = CockpitFoundationValueReader.string(
      value,
      path,
      maximum: cockpitWorldNameMaximumLength,
    );
    if (!cockpitWorldNamePattern.hasMatch(name)) {
      throw FormatException(
        'Invalid world name "$name" at $path: use 1-$cockpitWorldNameMaximumLength '
        'characters without whitespace or control characters.',
      );
    }
    return name;
  }

  static void _checkRuleLayer<T>(
    List<T> rules,
    String Function(T rule) idOf,
    String path,
  ) {
    if (rules.length > cockpitWorldRuleMaximumCount) {
      throw FormatException(
        'A world declares at most $cockpitWorldRuleMaximumCount rules at $path.',
      );
    }
    final seen = <String>{};
    for (var i = 0; i < rules.length; i += 1) {
      final id = idOf(rules[i]);
      if (!seen.add(id)) {
        throw FormatException('Duplicate world rule id "$id" at $path[$i].');
      }
    }
  }

  /// Encodes this world as a compact JSON document.
  String toJsonText() => jsonEncode(toJson());

  /// Size of [toJsonText] in UTF-8 bytes.
  int get encodedByteLength => utf8.encode(toJsonText()).length;

  Map<String, Object?> toJson() => <String, Object?>{
    'schemaVersion': schemaVersion,
    'world': world,
    if (unmatchedPolicy != CockpitWorldUnmatchedPolicy.passthrough)
      'unmatchedPolicy': unmatchedPolicy.name,
    if (environment != null) 'environment': environment!.toJson(),
    if (http.isNotEmpty)
      'http': http.map((rule) => rule.toJson()).toList(growable: false),
    if (ws.isNotEmpty)
      'ws': ws.map((rule) => rule.toJson()).toList(growable: false),
    if (channel.isNotEmpty)
      'channel': channel.map((rule) => rule.toJson()).toList(growable: false),
    if (fixtures.isNotEmpty)
      'fixtures': fixtures.map((f) => f.toJson()).toList(growable: false),
    if (extensions.isNotEmpty) 'extensions': extensions,
  };

  /// Decodes a `cockpit.world/v1` JSON object.
  ///
  /// Set [requireSchemaVersion] to `false` only for inline `world:` steps in
  /// `cockpit.test/v2`, where `schemaVersion` may be omitted and defaults to
  /// [cockpitWorldSchemaVersion].
  factory CockpitWorld.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
    bool requireSchemaVersion = true,
  }) {
    CockpitFoundationValueReader.keys(
      json,
      const <String>{
        'schemaVersion',
        'world',
        'unmatchedPolicy',
        'environment',
        'http',
        'ws',
        'channel',
        'fixtures',
        'extensions',
      },
      path,
      required: <String>{if (requireSchemaVersion) 'schemaVersion', 'world'},
    );

    final schemaVersion = json.containsKey('schemaVersion')
        ? CockpitFoundationValueReader.string(
            json['schemaVersion'],
            '$path.schemaVersion',
            maximum: 64,
          )
        : cockpitWorldSchemaVersion;
    if (schemaVersion != cockpitWorldSchemaVersion) {
      throw FormatException(
        'Unsupported world schemaVersion "$schemaVersion" at $path.schemaVersion.',
      );
    }

    final unmatchedPolicy = json.containsKey('unmatchedPolicy')
        ? parseWorldEnum(
            json['unmatchedPolicy'],
            CockpitWorldUnmatchedPolicy.values,
            '$path.unmatchedPolicy',
          )
        : CockpitWorldUnmatchedPolicy.passthrough;

    final environment = json.containsKey('environment')
        ? CockpitWorldEnvironment.fromJson(
            CockpitFoundationValueReader.object(
              json['environment'],
              '$path.environment',
            ),
            path: '$path.environment',
          )
        : null;

    List<T> readList<T>(
      String key,
      int maxCount,
      T Function(Map<String, Object?> item, String itemPath) decode,
    ) {
      if (!json.containsKey(key)) {
        return <T>[];
      }
      final listPath = '$path.$key';
      final raw = CockpitFoundationValueReader.list(json[key], listPath);
      if (raw.length > maxCount) {
        throw FormatException(
          'A world declares at most $maxCount entries at $listPath.',
        );
      }
      return <T>[
        for (var i = 0; i < raw.length; i += 1)
          decode(
            CockpitFoundationValueReader.object(raw[i], '$listPath[$i]'),
            '$listPath[$i]',
          ),
      ];
    }

    return CockpitWorld(
      schemaVersion: schemaVersion,
      world: _validateWorldName(json['world'], '$path.world'),
      unmatchedPolicy: unmatchedPolicy,
      environment: environment,
      http: readList(
        'http',
        cockpitWorldRuleMaximumCount,
        (item, itemPath) => CockpitWorldHttpRule.fromJson(item, path: itemPath),
      ),
      ws: readList(
        'ws',
        cockpitWorldRuleMaximumCount,
        (item, itemPath) => CockpitWorldWsRule.fromJson(item, path: itemPath),
      ),
      channel: readList(
        'channel',
        cockpitWorldRuleMaximumCount,
        (item, itemPath) =>
            CockpitWorldChannelRule.fromJson(item, path: itemPath),
      ),
      fixtures: readList(
        'fixtures',
        cockpitWorldFixtureMaximumCount,
        (item, itemPath) => CockpitWorldFixture.fromJson(item, path: itemPath),
      ),
      extensions: json.containsKey('extensions')
          ? CockpitFoundationValueReader.jsonObject(
              json['extensions'],
              '$path.extensions',
            )
          : const <String, Object?>{},
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitWorld &&
            other.schemaVersion == schemaVersion &&
            other.world == world &&
            other.unmatchedPolicy == unmatchedPolicy &&
            other.environment == environment &&
            const ListEquality<CockpitWorldHttpRule>().equals(
              other.http,
              http,
            ) &&
            const ListEquality<CockpitWorldWsRule>().equals(other.ws, ws) &&
            const ListEquality<CockpitWorldChannelRule>().equals(
              other.channel,
              channel,
            ) &&
            const ListEquality<CockpitWorldFixture>().equals(
              other.fixtures,
              fixtures,
            ) &&
            _deep.equals(other.extensions, extensions);
  }

  @override
  int get hashCode => Object.hash(
    schemaVersion,
    world,
    unmatchedPolicy,
    environment,
    const ListEquality<CockpitWorldHttpRule>().hash(http),
    const ListEquality<CockpitWorldWsRule>().hash(ws),
    const ListEquality<CockpitWorldChannelRule>().hash(channel),
    const ListEquality<CockpitWorldFixture>().hash(fixtures),
    _deep.hash(extensions),
  );
}
