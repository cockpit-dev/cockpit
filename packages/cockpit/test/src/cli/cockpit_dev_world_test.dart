import 'dart:io';

import 'package:cockpit/src/cli/cockpit_cli_runtime.dart';
import 'package:cockpit/src/cli/cockpit_command_runner.dart';
import 'package:cockpit/src/cli/cockpit_dev_world.dart';
import 'package:cockpit/src/cli/cockpit_dev_runtime.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test(
    'dev exposes world apply/clear/status and decodes cockpit.world/v1 files',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'cockpit-dev-world-',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      final runtime = CockpitCliRuntime(
        workingDirectory: tempDir.path,
        stdoutSink: StringBuffer(),
        stderrSink: StringBuffer(),
      );
      final runner = CockpitCommandRunner(runtime: runtime);
      final dev = runner.commands['dev']!;
      expect(dev.subcommands.containsKey('world'), isTrue);
      expect(dev.subcommands.containsKey('mock'), isFalse);

      final service = CockpitDevWorldService(
        runtime,
        CockpitDevRuntime(runtime),
      );
      final worldFile = File(p.join(tempDir.path, 'worlds', 'demo.yaml'));
      await worldFile.parent.create(recursive: true);
      await worldFile.writeAsString(
        'schemaVersion: cockpit.world/v1\nworld: demo\n',
      );
      expect(service.world('worlds/demo.yaml', null).world, 'demo');
      expect(
        () => service.world('worlds/demo.yaml', '{"world":"demo"}'),
        throwsA(isA<FormatException>()),
      );
      expect(() => service.world(null, null), throwsA(isA<FormatException>()));
    },
  );
}
