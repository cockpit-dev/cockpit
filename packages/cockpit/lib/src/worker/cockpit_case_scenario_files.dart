import 'dart:io';

import 'package:path/path.dart' as p;

import '../test/cockpit_test_scenario_file.dart';

/// Reads the scenario files of case `mock` steps in the workspace rooted at
/// [workspaceRoot].
///
/// A step names a file relative to that root and confined to it, which the
/// document model guarantees before binding.
CockpitTestScenarioFileReader cockpitWorkspaceScenarioFileReader(
  String workspaceRoot,
) => (file) {
  try {
    return File(p.join(workspaceRoot, file)).readAsStringSync();
  } on FileSystemException {
    throw CockpitTestScenarioFileException(
      'Mock scenario file $file is not readable.',
    );
  }
};
