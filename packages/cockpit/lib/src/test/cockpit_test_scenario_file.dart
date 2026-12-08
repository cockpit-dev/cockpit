/// Reads the scenario file a `mock` step names, as a path relative to the
/// workspace root.
///
/// It throws [CockpitTestScenarioFileException] when the file cannot be read.
typedef CockpitTestScenarioFileReader = String Function(String file);

/// Reports why the scenario file a `mock` step names cannot be read.
final class CockpitTestScenarioFileException implements Exception {
  const CockpitTestScenarioFileException(this.message);

  final String message;

  @override
  String toString() => 'CockpitTestScenarioFileException: $message';
}
