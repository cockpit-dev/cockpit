import 'package:collection/collection.dart';

import '../foundation/cockpit_foundation_value_reader.dart';
import 'cockpit_world.dart';
import 'cockpit_world_validation.dart';

/// Tiny compile-time dart-define carrying the isolated launch id.
const String cockpitWorldLaunchIdDartDefineName =
    'FLUTTER_COCKPIT_REMOTE_LAUNCH_ID';

/// Tiny compile-time dart-define enabling the cold-start bootstrap gate.
const String cockpitWorldAwaitBootstrapDartDefineName =
    'FLUTTER_COCKPIT_AWAIT_BOOTSTRAP';

/// Runtime hit counter state for one active rule in a transport layer.
final class CockpitWorldRuleState {
  const CockpitWorldRuleState({
    required this.id,
    required this.transport,
    required this.hits,
    this.times,
    this.remaining,
  });

  final String id;
  final String transport;
  final int hits;
  final int? times;
  final int? remaining;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'transport': transport,
    'hits': hits,
    if (times != null) 'times': times,
    if (remaining != null) 'remaining': remaining,
  };

  factory CockpitWorldRuleState.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    CockpitFoundationValueReader.keys(
      json,
      const <String>{'id', 'transport', 'hits', 'times', 'remaining'},
      path,
      required: const <String>{'id', 'transport', 'hits'},
    );
    return CockpitWorldRuleState(
      id: CockpitFoundationValueReader.string(json['id'], '$path.id'),
      transport: CockpitFoundationValueReader.string(
        json['transport'],
        '$path.transport',
        maximum: 64,
      ),
      hits: CockpitFoundationValueReader.integer(
        json['hits'],
        '$path.hits',
        min: 0,
      ),
      times: json['times'] == null
          ? null
          : CockpitFoundationValueReader.integer(
              json['times'],
              '$path.times',
              min: 1,
            ),
      remaining: json['remaining'] == null
          ? null
          : CockpitFoundationValueReader.integer(
              json['remaining'],
              '$path.remaining',
              min: 0,
            ),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitWorldRuleState &&
            other.id == id &&
            other.transport == transport &&
            other.hits == hits &&
            other.times == times &&
            other.remaining == remaining;
  }

  @override
  int get hashCode => Object.hash(id, transport, hits, times, remaining);
}

/// Active world state reported by the running application.
final class CockpitWorldState {
  const CockpitWorldState({
    required this.active,
    this.world,
    this.unmatchedPolicy = CockpitWorldUnmatchedPolicy.passthrough,
    this.appliedAt,
    this.transports = const <String>{},
    this.rules = const <CockpitWorldRuleState>[],
    this.unmatchedCount = 0,
    this.unappliedEnvironmentFields = const <String>[],
  });

  static const CockpitWorldState inactive = CockpitWorldState(active: false);

  final bool active;
  final String? world;
  final CockpitWorldUnmatchedPolicy unmatchedPolicy;
  final DateTime? appliedAt;
  final Set<String> transports;
  final List<CockpitWorldRuleState> rules;
  final int unmatchedCount;
  final List<String> unappliedEnvironmentFields;

  Map<String, Object?> toJson() => <String, Object?>{
    'active': active,
    if (world != null) 'world': world,
    if (unmatchedPolicy != CockpitWorldUnmatchedPolicy.passthrough)
      'unmatchedPolicy': unmatchedPolicy.name,
    if (appliedAt != null) 'appliedAt': appliedAt!.toUtc().toIso8601String(),
    if (transports.isNotEmpty)
      'transports': (transports.toList(growable: false)..sort()),
    if (rules.isNotEmpty)
      'rules': rules.map((r) => r.toJson()).toList(growable: false),
    if (unmatchedCount != 0) 'unmatchedCount': unmatchedCount,
    if (unappliedEnvironmentFields.isNotEmpty)
      'unappliedEnvironmentFields': unappliedEnvironmentFields,
  };

  factory CockpitWorldState.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    CockpitFoundationValueReader.keys(
      json,
      const <String>{
        'active',
        'world',
        'unmatchedPolicy',
        'appliedAt',
        'transports',
        'rules',
        'unmatchedCount',
        'unappliedEnvironmentFields',
      },
      path,
      required: const <String>{'active'},
    );
    final active = CockpitFoundationValueReader.boolean(
      json['active'],
      '$path.active',
    );
    final transports = json['transports'] == null
        ? const <String>{}
        : CockpitFoundationValueReader.list(
                json['transports'],
                '$path.transports',
              )
              .map(
                (item) => CockpitFoundationValueReader.string(
                  item,
                  '$path.transports',
                  maximum: 64,
                ),
              )
              .toSet();
    final rawRules = json['rules'] == null
        ? null
        : CockpitFoundationValueReader.list(json['rules'], '$path.rules');
    final rules = rawRules == null
        ? const <CockpitWorldRuleState>[]
        : <CockpitWorldRuleState>[
            for (var i = 0; i < rawRules.length; i += 1)
              CockpitWorldRuleState.fromJson(
                CockpitFoundationValueReader.object(
                  rawRules[i],
                  '$path.rules[$i]',
                ),
                path: '$path.rules[$i]',
              ),
          ];
    final unapplied = json['unappliedEnvironmentFields'] == null
        ? const <String>[]
        : CockpitFoundationValueReader.list(
                json['unappliedEnvironmentFields'],
                '$path.unappliedEnvironmentFields',
              )
              .map(
                (item) => CockpitFoundationValueReader.string(
                  item,
                  '$path.unappliedEnvironmentFields',
                  maximum: 64,
                ),
              )
              .toList(growable: false);

    return CockpitWorldState(
      active: active,
      world: json['world'] == null
          ? null
          : CockpitFoundationValueReader.string(json['world'], '$path.world'),
      unmatchedPolicy: json.containsKey('unmatchedPolicy')
          ? parseWorldEnum(
              json['unmatchedPolicy'],
              CockpitWorldUnmatchedPolicy.values,
              '$path.unmatchedPolicy',
            )
          : CockpitWorldUnmatchedPolicy.passthrough,
      appliedAt: json['appliedAt'] == null
          ? null
          : parseStrictWorldUtcDateTime(json['appliedAt'], '$path.appliedAt'),
      transports: Set<String>.unmodifiable(transports),
      rules: List<CockpitWorldRuleState>.unmodifiable(rules),
      unmatchedCount: json.containsKey('unmatchedCount')
          ? CockpitFoundationValueReader.integer(
              json['unmatchedCount'],
              '$path.unmatchedCount',
              min: 0,
            )
          : 0,
      unappliedEnvironmentFields: List<String>.unmodifiable(unapplied),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitWorldState &&
            other.active == active &&
            other.world == world &&
            other.unmatchedPolicy == unmatchedPolicy &&
            other.appliedAt == appliedAt &&
            const SetEquality<String>().equals(other.transports, transports) &&
            const ListEquality<CockpitWorldRuleState>().equals(
              other.rules,
              rules,
            ) &&
            other.unmatchedCount == unmatchedCount &&
            const ListEquality<String>().equals(
              other.unappliedEnvironmentFields,
              unappliedEnvironmentFields,
            );
  }

  @override
  int get hashCode => Object.hash(
    active,
    world,
    unmatchedPolicy,
    appliedAt,
    const SetEquality<String>().hash(transports),
    const ListEquality<CockpitWorldRuleState>().hash(rules),
    unmatchedCount,
    const ListEquality<String>().hash(unappliedEnvironmentFields),
  );
}

/// Result returned when applying or clearing a world inside the app.
final class CockpitWorldResult {
  const CockpitWorldResult({required this.changed, required this.state});

  final bool changed;
  final CockpitWorldState state;

  Map<String, Object?> toJson() => <String, Object?>{
    'changed': changed,
    ...state.toJson(),
  };

  factory CockpitWorldResult.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    final changed = CockpitFoundationValueReader.boolean(
      json['changed'],
      '$path.changed',
    );
    final stateJson = Map<String, Object?>.of(json)..remove('changed');
    return CockpitWorldResult(
      changed: changed,
      state: CockpitWorldState.fromJson(stateJson, path: path),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitWorldResult &&
            other.changed == changed &&
            other.state == state;
  }

  @override
  int get hashCode => Object.hash(changed, state);
}

/// Marks a network entry as handled by a `CockpitWorld` rule.
final class CockpitWorldMarker {
  const CockpitWorldMarker({
    required this.world,
    required this.ruleId,
    required this.mode,
  });

  final String world;
  final String ruleId;
  final String mode;

  Map<String, Object?> toJson() => <String, Object?>{
    'world': world,
    'ruleId': ruleId,
    'mode': mode,
  };

  factory CockpitWorldMarker.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    CockpitFoundationValueReader.keys(
      json,
      const <String>{'world', 'ruleId', 'mode'},
      path,
      required: const <String>{'world', 'ruleId', 'mode'},
    );
    return CockpitWorldMarker(
      world: CockpitFoundationValueReader.string(json['world'], '$path.world'),
      ruleId: CockpitFoundationValueReader.string(
        json['ruleId'],
        '$path.ruleId',
      ),
      mode: CockpitFoundationValueReader.string(json['mode'], '$path.mode'),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitWorldMarker &&
            other.world == world &&
            other.ruleId == ruleId &&
            other.mode == mode;
  }

  @override
  int get hashCode => Object.hash(world, ruleId, mode);
}

/// Request dimension explaining why a near-miss world rule did not match.
enum CockpitWorldMismatchField {
  method,
  host,
  path,
  query,
  headers,
  body,
  exhausted,
}

/// Near-miss diagnostic attached to unmatched network entries.
final class CockpitWorldUnmatchedHint {
  const CockpitWorldUnmatchedHint({
    required this.ruleId,
    required this.mismatchField,
    this.detail,
  });

  final String ruleId;
  final CockpitWorldMismatchField mismatchField;
  final String? detail;

  Map<String, Object?> toJson() => <String, Object?>{
    'ruleId': ruleId,
    'mismatchField': mismatchField.name,
    if (detail != null) 'detail': detail,
  };

  factory CockpitWorldUnmatchedHint.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    CockpitFoundationValueReader.keys(
      json,
      const <String>{'ruleId', 'mismatchField', 'detail'},
      path,
      required: const <String>{'ruleId', 'mismatchField'},
    );
    return CockpitWorldUnmatchedHint(
      ruleId: CockpitFoundationValueReader.string(
        json['ruleId'],
        '$path.ruleId',
      ),
      mismatchField: parseWorldEnum(
        json['mismatchField'],
        CockpitWorldMismatchField.values,
        '$path.mismatchField',
      ),
      detail: json['detail'] == null
          ? null
          : CockpitFoundationValueReader.string(
              json['detail'],
              '$path.detail',
              maximum: 1024,
            ),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitWorldUnmatchedHint &&
            other.ruleId == ruleId &&
            other.mismatchField == mismatchField &&
            other.detail == detail;
  }

  @override
  int get hashCode => Object.hash(ruleId, mismatchField, detail);
}

/// Launch configuration metadata for world bootstrap and restart isolation.
final class CockpitWorldLaunch {
  const CockpitWorldLaunch({
    this.launchId,
    this.awaitBootstrap = false,
    this.worldName,
  });

  final String? launchId;
  final bool awaitBootstrap;
  final String? worldName;

  Map<String, Object?> toJson() => <String, Object?>{
    if (launchId != null) 'launchId': launchId,
    if (awaitBootstrap) 'awaitBootstrap': true,
    if (worldName != null) 'worldName': worldName,
  };

  factory CockpitWorldLaunch.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    CockpitFoundationValueReader.keys(json, const <String>{
      'launchId',
      'awaitBootstrap',
      'worldName',
    }, path);
    return CockpitWorldLaunch(
      launchId: json['launchId'] == null
          ? null
          : CockpitFoundationValueReader.string(
              json['launchId'],
              '$path.launchId',
              maximum: 128,
            ),
      awaitBootstrap: json.containsKey('awaitBootstrap')
          ? CockpitFoundationValueReader.boolean(
              json['awaitBootstrap'],
              '$path.awaitBootstrap',
            )
          : false,
      worldName: json['worldName'] == null
          ? null
          : CockpitFoundationValueReader.string(
              json['worldName'],
              '$path.worldName',
              maximum: 64,
            ),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitWorldLaunch &&
            other.launchId == launchId &&
            other.awaitBootstrap == awaitBootstrap &&
            other.worldName == worldName;
  }

  @override
  int get hashCode => Object.hash(launchId, awaitBootstrap, worldName);
}
