import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/config/cockpit_project_config.dart';
import 'package:lon/lon.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group('CockpitProjectConfig', () {
    test('parses YAML, JSON, and LON equivalently', () {
      const yaml = '''
schemaVersion: cockpit.config/v1
project:
  name: demo_app
  shellDirectory: cockpit
  entrypoint: main.dart
profiles:
  smoke:
    platform: macos
    device: macos
    world: baseline
    suites: [cockpit/e2e/suites/smoke.suite.yaml]
    cases: [cockpit/e2e/cases/smoke.case.yaml]
    tags: [smoke]
    excludeTags: [flaky]
    performanceBudget:
      maxP95FrameMs: 16
    reports: [json, junit, html, summary]
    timeoutMs: 120000
''';
      final fromYaml = CockpitProjectConfig.parse(yaml);
      final fromJson = CockpitProjectConfig.parse(
        jsonEncode(fromYaml.toJson()),
      );
      final fromLon = CockpitProjectConfig.parse(lon.encode(fromYaml.toJson()));

      expect(fromYaml.toJson(), fromJson.toJson());
      expect(fromYaml.toJson(), fromLon.toJson());
      expect(fromYaml.project?.name, 'demo_app');
      expect(fromYaml.requireProfile('smoke').timeoutMs, 120000);
    });

    test('renderStarterConfig produces valid parseable config', () {
      for (final mode in CockpitProjectLayoutMode.values) {
        final rendered = renderStarterConfig(projectName: 'my_app', mode: mode);
        final parsed = CockpitProjectConfig.parse(rendered);
        expect(parsed.schemaVersion, cockpitProjectConfigSchemaVersion);
        expect(parsed.project?.name, 'my_app');
        expect(
          parsed.project?.entrypoint,
          mode == CockpitProjectLayoutMode.module
              ? 'main.dart'
              : 'cockpit/main.dart',
        );
        expect(parsed.requireProfile('smoke').suites, <String>[
          'cockpit/e2e/suites/smoke.suite.yaml',
        ]);
      }
    });

    test(
      'rejects bad schemaVersion, unknown keys, traversal, and bad reports',
      () {
        expect(
          () => CockpitProjectConfig.parse('schemaVersion: cockpit.config/v2'),
          throwsFormatException,
        );
        expect(
          () => CockpitProjectConfig.parse('''
schemaVersion: cockpit.config/v1
extraKey: true
'''),
          throwsFormatException,
        );
        expect(
          () => CockpitProjectConfig.parse('''
schemaVersion: cockpit.config/v1
project:
  shellDirectory: ../escape
'''),
          throwsFormatException,
        );
        expect(
          () => CockpitProjectConfig.parse('''
schemaVersion: cockpit.config/v1
project:
  entrypoint: /abs/main.dart
'''),
          throwsFormatException,
        );
        expect(
          () => CockpitProjectConfig.parse('''
schemaVersion: cockpit.config/v1
profiles:
  ci:
    reports: [xml]
'''),
          throwsFormatException,
        );
        expect(
          () => CockpitProjectConfig.parse('''
schemaVersion: cockpit.config/v1
profiles:
  ci:
    timeoutMs: 0
'''),
          throwsFormatException,
        );
        expect(
          () => CockpitProjectConfig.parse('''
schemaVersion: cockpit.config/v1
profiles:
  ci:
    performanceBudget:
      maxFrameBuildMs: 16
'''),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              allOf(contains('performanceBudget'), contains('maxFrameBuildMs')),
            ),
          ),
        );
      },
    );

    test('requireProfile throws clear message for unknown profile', () {
      final config = CockpitProjectConfig.parse('''
schemaVersion: cockpit.config/v1
profiles:
  smoke:
    tags: [smoke]
''');
      expect(
        () => config.requireProfile('missing'),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            allOf(contains('missing'), contains('smoke')),
          ),
        ),
      );
    });
  });

  group('CockpitProjectLayoutResolver', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('cockpit_layout_test_');
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test('auto-detects module-mode and direct-mode layouts', () {
      final moduleRoot = Directory(p.join(tempDir.path, 'module_app'))
        ..createSync();
      File(p.join(moduleRoot.path, 'cockpit', 'pubspec.yaml'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('name: module_cockpit\n');
      File(p.join(moduleRoot.path, 'cockpit', 'e2e', 'suites', 'a.suite.yaml'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('schemaVersion: cockpit.test/v2\n');

      final moduleResolved = const CockpitProjectLayoutResolver().resolve(
        startDirectory: moduleRoot.path,
      );
      expect(moduleResolved.config, isNull);
      expect(moduleResolved.layout.mode, CockpitProjectLayoutMode.module);
      expect(
        moduleResolved.layout.workspaceRoot,
        p.join(moduleRoot.path, 'cockpit'),
      );
      expect(moduleResolved.layout.entrypoint, 'main.dart');
      expect(moduleResolved.layout.caseReferencePrefix, 'e2e/cases');
      expect(moduleResolved.layout.discoverSuites(), <String>[
        p.join(moduleRoot.path, 'cockpit', 'e2e', 'suites', 'a.suite.yaml'),
      ]);

      final directRoot = Directory(p.join(tempDir.path, 'direct_app'))
        ..createSync();
      File(p.join(directRoot.path, 'cockpit', 'main.dart'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('void main() {}\n');
      final directResolved = const CockpitProjectLayoutResolver().resolve(
        startDirectory: directRoot.path,
      );
      expect(directResolved.layout.mode, CockpitProjectLayoutMode.direct);
      expect(directResolved.layout.workspaceRoot, directRoot.path);
      expect(directResolved.layout.entrypoint, 'cockpit/main.dart');
      expect(directResolved.layout.caseReferencePrefix, 'cockpit/e2e/cases');
    });

    test('discoverSuites skips symlinks', () {
      final suitesDir = Directory(
        p.join(tempDir.path, 'cockpit', 'e2e', 'suites'),
      )..createSync(recursive: true);
      final target = File(p.join(tempDir.path, 'outside.suite.yaml'))
        ..writeAsStringSync('schemaVersion: cockpit.test/v2\n');
      final realSuite = File(p.join(suitesDir.path, 'real.suite.yaml'))
        ..writeAsStringSync('schemaVersion: cockpit.test/v2\n');
      Link(p.join(suitesDir.path, 'linked.suite.yaml')).createSync(target.path);

      final resolved = const CockpitProjectLayoutResolver().resolve(
        startDirectory: tempDir.path,
      );
      expect(resolved.layout.discoverSuites(), <String>[realSuite.path]);
    });

    test('detects real repository demo (module) and console (direct)', () {
      var dir = Directory.current;
      String? repoRoot;
      for (var i = 0; i < 4; i += 1) {
        if (Directory(
              p.join(dir.path, 'examples', 'cockpit_demo'),
            ).existsSync() &&
            Directory(
              p.join(dir.path, 'packages', 'cockpit_console'),
            ).existsSync()) {
          repoRoot = dir.path;
          break;
        }
        if (dir.parent.path == dir.path) break;
        dir = dir.parent;
      }
      expect(repoRoot, isNotNull);
      final demoDir = p.join(repoRoot!, 'examples', 'cockpit_demo');
      final consoleDir = p.join(repoRoot, 'packages', 'cockpit_console');
      final demo = const CockpitProjectLayoutResolver().resolve(
        startDirectory: demoDir,
      );
      final console = const CockpitProjectLayoutResolver().resolve(
        startDirectory: consoleDir,
      );
      expect(demo.layout.mode, CockpitProjectLayoutMode.module);
      expect(demo.config, isNotNull);
      expect(
        demo.layout.configPath,
        p.join(demoDir, 'cockpit', 'cockpit.yaml'),
      );
      expect(demo.layout.discoverSuites(), isNotEmpty);
      expect(console.layout.mode, CockpitProjectLayoutMode.direct);
      expect(console.layout.discoverSuites(), isNotEmpty);
    });

    test(
      'auto-discovers cockpit/cockpit.yaml when root cockpit.yaml is absent',
      () {
        final projectRoot = Directory(p.join(tempDir.path, 'shell_config'))
          ..createSync();
        File(p.join(projectRoot.path, 'cockpit', 'pubspec.yaml'))
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('name: shell_cockpit\n');
        final shellConfig =
            File(p.join(projectRoot.path, 'cockpit', 'cockpit.yaml'))
              ..writeAsStringSync('''
schemaVersion: cockpit.config/v1
project:
  name: shell_config
profiles:
  smoke:
    tags: [smoke]
''');

        final resolved = const CockpitProjectLayoutResolver().resolve(
          startDirectory: projectRoot.path,
        );
        expect(resolved.layout.configPath, shellConfig.path);
        expect(resolved.config?.project?.name, 'shell_config');

        final rootConfig = File(p.join(projectRoot.path, 'cockpit.yaml'))
          ..writeAsStringSync('''
schemaVersion: cockpit.config/v1
project:
  name: root_override
''');
        final overridden = const CockpitProjectLayoutResolver().resolve(
          startDirectory: projectRoot.path,
        );
        expect(overridden.layout.configPath, rootConfig.path);
        expect(overridden.config?.project?.name, 'root_override');
      },
    );
  });
}
