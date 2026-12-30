import 'dart:convert';
import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:json_schema/json_schema.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test('embedded schemas are byte-identical to published schemas', () {
    expect(
      File(
        p.join(_packageRoot().path, 'schema', 'cockpit.test.v2.schema.json'),
      ).readAsStringSync(),
      cockpitTestV2SchemaJson,
    );
    expect(
      File(
        p.join(_packageRoot().path, 'schema', 'cockpit.world.v1.schema.json'),
      ).readAsStringSync(),
      cockpitWorldV1SchemaJson,
    );
  });

  test('repository skill schema mirrors stay byte-identical', () {
    final workspaceRoot = Directory(p.dirname(_packageRoot().path)).parent;
    final mirrorRoots = <String>[
      'skills/cockpit',
      '.agents/skills/cockpit',
      '.claude/skills/cockpit',
      '.cline/skills/cockpit',
      '.cursor/skills/cockpit',
      '.kiro/skills/cockpit',
      '.omp/skills/cockpit',
      '.opencode/skills/cockpit',
      '.pi/skills/cockpit',
      'plugins/codex/cockpit/skills/cockpit',
      'plugins/claude-code/cockpit/skills/cockpit',
      'plugins/kiro/cockpit/skills/cockpit',
    ];
    for (final fileName in const <String>[
      'cockpit.test.v2.schema.json',
      'cockpit.world.v1.schema.json',
    ]) {
      final canonical = File(
        p.join(_packageRoot().path, 'schema', fileName),
      ).readAsStringSync();
      for (final root in mirrorRoots) {
        final mirror = File(
          p.join(workspaceRoot.path, root, 'references', fileName),
        );
        if (mirror.existsSync()) {
          expect(mirror.readAsStringSync(), canonical, reason: mirror.path);
        }
      }
    }
  });

  final packageRoot = _packageRoot();
  final schemaPath = p.join(
    packageRoot.path,
    'schema',
    'cockpit.test.v2.schema.json',
  );
  final schemaJson =
      jsonDecode(File(schemaPath).readAsStringSync()) as Map<String, Object?>;
  final schema = JsonSchema.create(schemaJson);

  test('string interpolation is explicit in both schema and Dart model', () {
    for (final source in <Object?>[
      r'Hello ${name}',
      const <String, Object?>{r'$var': 'name'},
      const <String, Object?>{r'$template': r'Hello ${name}'},
    ]) {
      final result = schema.validate(_caseWithActionText(source));
      expect(result.isValid, isTrue, reason: '${result.errors}');
      final canonical = CockpitTestCase.fromJson(
        _caseWithActionText(source),
      ).toJson();
      final action =
          ((canonical['steps']! as List<Object?>).single
                  as Map<String, Object?>)['action']!
              as Map<String, Object?>;
      expect(action['text'], source);
      expect(CockpitTestCase.fromJson(canonical).toJson(), canonical);
    }

    final malformed = _caseWithActionText(const <String, Object?>{
      r'$template': 1,
    });
    expect(schema.validate(malformed).isValid, isFalse);
    expect(() => CockpitTestCase.fromJson(malformed), throwsFormatException);
  });

  test('published schema is valid JSON Schema 2020-12 with a stable id', () {
    expect(
      schemaJson[r'$schema'],
      'https://json-schema.org/draft/2020-12/schema',
    );
    expect(
      schemaJson[r'$id'],
      'https://github.com/cockpit-dev/cockpit/packages/cockpit_protocol/schema/cockpit.test.v2.schema.json',
    );
    expect(schema.schemaVersion, SchemaVersion.draft2020_12);
    expect(
      p.relative(schemaPath, from: packageRoot.path),
      p.join('schema', 'cockpit.test.v2.schema.json'),
    );
  });

  test('Dart model and JSON Schema agree on the shared fixture corpus', () {
    final fixtureRoot = Directory(
      p.join(packageRoot.path, 'test', 'fixtures', 'cockpit_test_v2'),
    );
    final validFiles = _jsonFiles(Directory(p.join(fixtureRoot.path, 'valid')));
    final invalidFiles = _jsonFiles(
      Directory(p.join(fixtureRoot.path, 'invalid')),
    );
    expect(validFiles, isNotEmpty);
    expect(invalidFiles, isNotEmpty);

    for (final entry in <(File, bool)>[
      ...validFiles.map((file) => (file, true)),
      ...invalidFiles.map((file) => (file, false)),
    ]) {
      final file = entry.$1;
      final expected = entry.$2;
      final document = jsonDecode(file.readAsStringSync());
      final schemaResult = schema.validate(document);
      CockpitTestCase? model;
      Object? modelError;
      try {
        model = CockpitTestCase.fromJson(document);
      } on Object catch (error) {
        modelError = error;
      }
      final modelAccepted = model != null;
      expect(
        schemaResult.isValid,
        expected,
        reason: '${file.path}: ${schemaResult.errors}',
      );
      expect(modelAccepted, expected, reason: '${file.path}: $modelError');
      expect(modelAccepted, schemaResult.isValid, reason: file.path);
      if (model != null) {
        final canonical = model.toJson();
        expect(schema.validate(canonical).isValid, isTrue, reason: file.path);
        expect(
          CockpitTestCase.fromJson(canonical).toJson(),
          canonical,
          reason: file.path,
        );
      }
    }
  });
}

Map<String, Object?> _caseWithActionText(Object? text) => <String, Object?>{
  'schemaVersion': 'cockpit.test/v2',
  'kind': 'case',
  'id': 'templateCase',
  'target': <String, Object?>{
    'platform': 'android',
    'targetKind': 'flutterApp',
    'plane': 'semantic',
  },
  'variables': <String, Object?>{
    'name': <String, Object?>{
      'source': 'input',
      'type': 'string',
      'required': false,
      'default': 'Cockpit',
    },
  },
  'steps': <Object?>[
    <String, Object?>{
      'stepId': 'greet',
      'action': <String, Object?>{'type': 'enterText', 'text': text},
    },
  ],
};

Directory _packageRoot() {
  final current = Directory.current;
  final directSchema = File(
    p.join(current.path, 'schema', 'cockpit.test.v2.schema.json'),
  );
  if (directSchema.existsSync()) {
    return current;
  }
  final workspacePackage = Directory(
    p.join(current.path, 'packages', 'cockpit_protocol'),
  );
  if (File(
    p.join(workspacePackage.path, 'schema', 'cockpit.test.v2.schema.json'),
  ).existsSync()) {
    return workspacePackage;
  }
  throw StateError('Cannot locate the cockpit_protocol package root.');
}

List<File> _jsonFiles(Directory directory) {
  final files =
      directory
          .listSync()
          .whereType<File>()
          .where((file) => file.path.endsWith('.json'))
          .toList()
        ..sort((left, right) => left.path.compareTo(right.path));
  return files;
}
