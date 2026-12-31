import 'package:cockpit_protocol/cockpit_protocol.dart';

/// Web/Wasm stub for [CockpitWorldRestartRecord]; disk persistence requires
/// `dart:io`.
final class CockpitWorldRestartRecord {
  CockpitWorldRestartRecord._();

  static const String rootFolderName = 'cockpit-world';
  static const String stateFileName = 'state.json';
  static const String bootstrappedSentinelFileName = 'bootstrapped';
  static const String assetsFolderName = 'assets';
  static const Duration defaultStaleAge = Duration(hours: 24);

  Object? get assetsDirectory => null;

  bool get exists => false;

  CockpitWorld? get world => null;

  static CockpitWorldRestartRecord? open({
    String? launchId,
    String? directory,
    Duration staleAge = defaultStaleAge,
    DateTime Function()? now,
  }) => null;

  void write(CockpitWorld? world) {}

  Future<bool> hasBootstrappedSentinel() => Future<bool>.value(false);

  Future<void> writeBootstrappedSentinel() => Future<void>.value();
}
