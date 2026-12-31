import 'package:cockpit_protocol/cockpit_protocol.dart';

import 'cockpit_world_asset_store.dart';
import 'cockpit_world_transport.dart';

/// Redirect target and metadata for a matched WebSocket upgrade.
final class CockpitWsRouteMatch {
  const CockpitWsRouteMatch({
    required this.uri,
    required this.worldName,
    required this.ruleId,
    required this.mode,
  });

  final Uri uri;
  final String worldName;
  final String ruleId;
  final CockpitWorldWsMode mode;
}

/// Web/Wasm stub for [CockpitWsWorldTransport]; loopback WebSocket servers
/// require `dart:io`.
final class CockpitWsWorldTransport implements CockpitWorldTransport {
  @override
  String get id => 'ws';

  CockpitWorld? get activeWorld => null;

  int? get loopbackPort => null;

  bool hasMatchingRule(Uri originalUri) => false;

  Uri? matchUpgradeUri(Uri originalUri) => null;

  CockpitWsRouteMatch? matchUpgrade(Uri originalUri) => null;

  @override
  Future<void> apply(CockpitWorld? world, CockpitWorldAssetStore assets) {
    return Future<void>.value();
  }

  @override
  List<CockpitWorldRuleState> get ruleStates => const <CockpitWorldRuleState>[];

  @override
  int get unmatchedCount => 0;

  @override
  Future<void> dispose() => Future<void>.value();
}
