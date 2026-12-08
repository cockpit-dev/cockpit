import 'package:cockpit_protocol/cockpit_protocol.dart';

/// How an application finds its mock scenario again after a restart.
///
/// The binding reads this once, when it is created and before the application
/// makes a request: the scenario Cockpit launched the application with, or
/// whatever the session changed it to since, which the application keeps
/// itself.
final class FlutterCockpitMockRestartConfiguration {
  /// Creates a mock restart configuration.
  const FlutterCockpitMockRestartConfiguration({
    this.launchScenario = const String.fromEnvironment(
      cockpitMockScenarioDartDefineName,
    ),
    this.directory,
  });

  /// The scenario Cockpit launched the application with, as scenario JSON.
  ///
  /// Empty when the launch declares none. The
  /// [cockpitMockScenarioDartDefineName] dart define supplies it.
  final String launchScenario;

  /// The directory the application keeps the session's changes in, so a hot
  /// restart finds them. The application's temp directory when null.
  final String? directory;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is FlutterCockpitMockRestartConfiguration &&
            other.launchScenario == launchScenario &&
            other.directory == directory;
  }

  @override
  int get hashCode => Object.hash(launchScenario, directory);
}
