import 'package:cockpit_protocol/cockpit_protocol.dart';

import '../foundation/cockpit_world_document.dart';

/// Controls the deterministic `cockpit.world/v1` world active in an app.
///
/// A case run owns the changes it makes: they stay transient for the run, never
/// mutate the target's persisted declaration, and [restore] settles the app
/// back to its declared baseline (or clears it when none is declared).
abstract interface class CockpitWorldAdapter {
  /// Uploads any required [assets] and applies [world].
  Future<CockpitWorldResult> apply(
    CockpitWorld world, {
    List<CockpitWorldAssetUpload> assets = const <CockpitWorldAssetUpload>[],
    required Duration timeout,
  });

  /// Clears the active world.
  Future<CockpitWorldResult> clear({required Duration timeout});

  /// Restores the target's declared baseline world, or clears when none exists.
  Future<CockpitWorldResult> restore({required Duration timeout});

  /// Reads the active world state and rule hit counters.
  Future<CockpitWorldState> readStatus({required Duration timeout});
}
