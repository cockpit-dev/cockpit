/// How an application locates its deterministic world across hot restarts.
final class FlutterCockpitWorldRestartConfiguration {
  /// Creates a world restart configuration.
  const FlutterCockpitWorldRestartConfiguration({
    this.launchWorld = '',
    this.directory,
    this.awaitBootstrap,
    this.bootstrapTimeout = const Duration(seconds: 5),
  });

  /// Optional JSON representation of a world applied on a fresh launch when
  /// no isolated restart record exists yet.
  final String launchWorld;

  /// Base directory under which `cockpit-world/<launchId>/state.json` and
  /// `assets/` are stored. Uses the platform temp directory when null or empty.
  final String? directory;

  /// Overrides the `FLUTTER_COCKPIT_AWAIT_BOOTSTRAP` dart-define when non-null.
  final bool? awaitBootstrap;

  /// Maximum duration `FlutterCockpit.ensureInitialized` waits for
  /// `POST /bootstrap/release` on a cold start.
  final Duration bootstrapTimeout;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is FlutterCockpitWorldRestartConfiguration &&
            other.launchWorld == launchWorld &&
            other.directory == directory &&
            other.awaitBootstrap == awaitBootstrap &&
            other.bootstrapTimeout == bootstrapTimeout;
  }

  @override
  int get hashCode =>
      Object.hash(launchWorld, directory, awaitBootstrap, bootstrapTimeout);
}
