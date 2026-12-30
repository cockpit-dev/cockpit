import 'dart:io';

import '../foundation/cockpit_workspace_file_sandbox.dart';
import '../test/cockpit_test_scenario_file.dart';

/// Reads the scenario files of case `mock` steps in the workspace rooted at
/// [workspaceRoot], confined by [CockpitWorkspaceFileSandbox].
CockpitTestScenarioFileReader cockpitWorkspaceScenarioFileReader(
  String workspaceRoot, {
  int maxBytes = defaultCockpitWorkspaceFileMaxBytes,
}) {
  final sandbox = CockpitWorkspaceFileSandbox(
    workspaceRoot,
    defaultMaxBytes: maxBytes,
  );
  return (file) {
    try {
      return sandbox.readString(file);
    } on FileSystemException {
      throw CockpitTestScenarioFileException(
        'Mock scenario file $file is not readable.',
      );
    } on FormatException catch (error) {
      throw CockpitTestScenarioFileException(
        'Mock scenario file $file is rejected: ${error.message}',
      );
    }
  };
}
