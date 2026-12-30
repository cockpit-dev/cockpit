import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:cockpit/src/cli/cockpit_cli_runtime.dart';
import 'package:cockpit/src/cli/cockpit_flutter_bridge_shell_inspector.dart';
import 'package:cockpit/src/cli/commands/init_command.dart';
import 'package:cockpit/src/config/cockpit_project_config.dart';
import 'package:cockpit/src/test/cockpit_test_document_compiler.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('cockpit_init_test_');
    File(
      p.join(tempDir.path, 'pubspec.yaml'),
    ).writeAsStringSync('name: sample_app\n');
    File(p.join(tempDir.path, 'lib', 'main.dart'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('void main() {} // untouched\n');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Future<int> runInit(List<String> args, StringBuffer stdout) async {
    final runtime = CockpitCliRuntime(
      workingDirectory: tempDir.path,
      stdoutSink: stdout,
      stderrSink: StringBuffer(),
    );
    final runner = CommandRunner<int>('cockpit', 'test')
      ..addCommand(cockpitInitCommand(runtime));
    return await runner.run(args) ?? 0;
  }

  test('scaffolds valid direct-mode files without modifying lib/', () async {
    final stdout = StringBuffer();
    final exitCode = await runInit(<String>[
      'init',
      '--dir',
      tempDir.path,
      '--format',
      'json',
      '--view',
      'full',
    ], stdout);
    expect(exitCode, cockpitSuccessExitCode);
    final payload = jsonDecode(stdout.toString()) as Map<String, Object?>;
    expect(payload['mode'], 'direct');
    expect(payload['createdFiles'], hasLength(4));

    expect(
      File(p.join(tempDir.path, 'lib', 'main.dart')).readAsStringSync(),
      'void main() {} // untouched\n',
    );

    final config = CockpitProjectConfig.loadFile(
      p.join(tempDir.path, 'cockpit.yaml'),
    );
    expect(config.project?.name, 'sample_app');

    const compiler = CockpitTestDocumentCompiler();
    final compiledCase = compiler.compile(
      File(
        p.join(tempDir.path, 'cockpit', 'e2e', 'cases', 'smoke.case.yaml'),
      ).readAsStringSync(),
    );
    expect(
      compiledCase.isSuccess,
      isTrue,
      reason: '${compiledCase.diagnostics}',
    );

    final suiteText = File(
      p.join(tempDir.path, 'cockpit', 'e2e', 'suites', 'smoke.suite.yaml'),
    ).readAsStringSync();
    expect(suiteText, contains('cockpit/e2e/cases/smoke.case.yaml'));
    final compiledSuite = compiler.compile(suiteText);
    expect(
      compiledSuite.isSuccess,
      isTrue,
      reason: '${compiledSuite.diagnostics}',
    );

    // Verify generated cockpit/main.dart passes bridge-shell preflight when package_config resolves flutter_cockpit.
    File(p.join(tempDir.path, '.dart_tool', 'package_config.json'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode(<String, Object?>{
          'configVersion': 2,
          'packages': <Map<String, Object?>>[
            <String, Object?>{
              'name': 'flutter_cockpit',
              'rootUri': 'file:///tmp/flutter_cockpit',
              'packageUri': 'lib/',
            },
          ],
        }),
      );
    const CockpitFlutterBridgeShellInspector().validate(
      checkoutRoot: tempDir.path,
      projectPath: tempDir.path,
      entrypoint: 'cockpit/main.dart',
    );
    final generatedMain = File(
      p.join(tempDir.path, 'cockpit', 'main.dart'),
    ).readAsStringSync();
    expect(generatedMain, contains('Future<void> main() async'));
    expect(
      generatedMain,
      contains('CockpitWidgetsFlutterBinding.ensureInitialized();'),
    );
    expect(
      generatedMain,
      contains('await FlutterCockpit.ensureInitialized(config);'),
    );
  });

  test('module-mode uses e2e/cases relative path inside suite', () {
    File(p.join(tempDir.path, 'cockpit', 'pubspec.yaml'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('name: sample_cockpit\n');
    final result = cockpitScaffoldProject(projectDirectory: tempDir.path);
    expect(result.mode, CockpitProjectLayoutMode.module);
    final suiteText = File(
      p.join(tempDir.path, 'cockpit', 'e2e', 'suites', 'smoke.suite.yaml'),
    ).readAsStringSync();
    expect(suiteText, contains('relativePath: e2e/cases/smoke.case.yaml'));
    expect(
      const CockpitTestDocumentCompiler().compile(suiteText).isSuccess,
      isTrue,
    );
  });

  test(
    'dry-run writes nothing, refuses overwrite without --force, allows --force',
    () async {
      final dry = StringBuffer();
      await runInit(<String>[
        'init',
        '--dry-run',
        '--format',
        'json',
        '--view',
        'full',
      ], dry);
      expect(File(p.join(tempDir.path, 'cockpit.yaml')).existsSync(), isFalse);

      cockpitScaffoldProject(projectDirectory: tempDir.path);
      expect(
        () => cockpitScaffoldProject(projectDirectory: tempDir.path),
        throwsFormatException,
      );
      final forced = cockpitScaffoldProject(
        projectDirectory: tempDir.path,
        force: true,
      );
      expect(forced.overwrittenFiles, hasLength(4));
    },
  );

  test('refuses to write through symlink target', () {
    final outside = File(p.join(tempDir.path, 'outside.yaml'))
      ..writeAsStringSync('keep\n');
    Link(p.join(tempDir.path, 'cockpit.yaml')).createSync(outside.path);
    expect(
      () => cockpitScaffoldProject(projectDirectory: tempDir.path, force: true),
      throwsFormatException,
    );
    expect(outside.readAsStringSync(), 'keep\n');
  });
}
