/// How an application locates its deterministic world across hot restarts.
final class FlutterCockpitWorldRestartConfiguration {
  /// Creates a world restart configuration.
  const FlutterCockpitWorldRestartConfiguration({
    this.launchWorld = '',
    this.directory,
  });

  /// Optional JSON representation of a world applied on a fresh launch when
  /// no isolated restart record exists yet.
  final String launchWorld;

  /// Base directory under which `cockpit-world/<launchId>/state.json` and
  /// `assets/` are stored. Uses the platform temp directory when null or empty.
  final String? directory;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is FlutterCockpitWorldRestartConfiguration &&
            other.launchWorld == launchWorld &&
            other.directory == directory;
  }

  @override
  int get hashCode => Object.hash(launchWorld, directory);
}
