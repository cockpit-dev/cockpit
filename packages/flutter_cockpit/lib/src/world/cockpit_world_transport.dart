import 'package:cockpit_protocol/cockpit_protocol.dart';

import 'cockpit_world_asset_store.dart';

/// One traffic, environment, channel, or application layer driven by a
/// [CockpitWorld].
abstract interface class CockpitWorldTransport {
  /// Stable transport identifier (`http`, `ws`, `channel`, `environment`,
  /// `fixtures`, or a custom extension key).
  String get id;

  /// Installs [world] on this transport, or clears it when [world] is null.
  Future<void> apply(CockpitWorld? world, CockpitWorldAssetStore assets);

  /// Every active rule owned by this transport with its current hit count.
  List<CockpitWorldRuleState> get ruleStates;

  /// Number of unmatched requests blocked under `unmatchedPolicy: fail`.
  int get unmatchedCount => 0;

  /// Releases any resources held by this transport.
  Future<void> dispose() async {}
}
