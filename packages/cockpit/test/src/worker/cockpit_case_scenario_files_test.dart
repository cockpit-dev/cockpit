import 'dart:io';

import 'package:cockpit/src/test/cockpit_test_scenario_file.dart';
import 'package:cockpit/src/worker/cockpit_case_scenario_files.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory workspace;
  late CockpitTestScenarioFileReader read;

  setUp(() async {
    workspace = await Directory.systemTemp.createTemp('cockpit-mock-files-');
    read = cockpitWorkspaceScenarioFileReader(workspace.path);
  });
  tearDown(() => workspace.delete(recursive: true));

  test('a scenario file is read from the workspace root', () {
    File(p.join(workspace.path, 'cockpit', 'mocks', 'relay.yaml'))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        'scenario: relay-degraded\nhttp:\n  - {id: health, path: /sync/health}\n',
      );

    expect(
      read('cockpit/mocks/relay.yaml'),
      'scenario: relay-degraded\nhttp:\n  - {id: health, path: /sync/health}\n',
    );
  });

  test('a file that is not there names its path in the failure', () {
    expect(
      () => read('cockpit/mocks/missing.yaml'),
      throwsA(
        isA<CockpitTestScenarioFileException>().having(
          (error) => error.message,
          'message',
          'Mock scenario file cockpit/mocks/missing.yaml is not readable.',
        ),
      ),
    );
  });
}
