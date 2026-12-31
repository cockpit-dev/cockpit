import 'dart:io';

import 'package:cockpit/src/foundation/cockpit_workspace_file_sandbox.dart';
import 'package:cockpit/src/test/cockpit_test_document_compiler.dart';
import 'package:cockpit/src/test/cockpit_test_execution_plan.dart';
import 'package:cockpit/src/test/cockpit_test_variable_binder.dart';
import 'package:cockpit/src/test/cockpit_test_world_file.dart';
import 'package:cockpit/src/worker/cockpit_case_world_files.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test(
    'resolves plan world assets and produces stable fingerprint summary',
    () async {
      final root = await Directory.systemTemp.createTemp('cockpit-plan-world-');
      addTearDown(() => root.delete(recursive: true));
      final worldFile = File(p.join(root.path, 'worlds', 'media.yaml'));
      await worldFile.parent.create(recursive: true);
      await worldFile.writeAsString('''
schemaVersion: cockpit.world/v1
world: media-world
http:
  - id: cover
    path: /cover.png
    bodyFile: worlds/assets/cover.png
''');
      final assetBytes = <int>[1, 2, 3, 4, 5];
      final assetDigest = sha256.convert(assetBytes).toString();
      final assetFile = File(
        p.join(root.path, 'worlds', 'assets', 'cover.png'),
      );
      await assetFile.parent.create(recursive: true);
      await assetFile.writeAsBytes(assetBytes);

      final compiled = const CockpitTestDocumentCompiler().compile('''
schemaVersion: cockpit.test/v2
kind: case
id: mediaCase
variables:
  worldPath: {source: constant, type: string, value: worlds/media.yaml}
target: {platform: android, targetKind: flutterApp, plane: semantic}
steps:
  - stepId: loadWorld
    world: {file: {\$var: worldPath}}
''').requireCase();

      final bound = CockpitTestVariableBinder(
        worldFileReader: cockpitWorkspaceWorldFileReader(root.path),
      ).bind(compiled);
      final resolved = await cockpitResolvePlanWorldAssets(
        bound,
        sandbox: CockpitWorkspaceFileSandbox(root.path),
      );
      final summary = cockpitWorldSummaryOfPlan(resolved);
      expect(summary, isNotNull);
      expect(summary!['assets'], <String, String>{
        'worlds/assets/cover.png': assetDigest,
      });
      expect(
        (summary['worlds']! as List<Map<String, Object?>>).single['file'],
        'worlds/media.yaml',
      );
    },
  );

  test(
    'reads sibling world file and bodyFile asset outside workspaceRoot while still rejecting traversal and symlink escapes',
    () async {
      final workspaceRoot = await Directory.systemTemp.createTemp(
        'cockpit-world-ws-',
      );
      final exportDir = await Directory.systemTemp.createTemp(
        'cockpit-world-export-',
      );
      addTearDown(() => workspaceRoot.delete(recursive: true));
      addTearDown(() => exportDir.delete(recursive: true));

      final casePath = p.join(exportDir.path, 'exported_replay.case.yaml');
      final worldFile = File(
        p.join(exportDir.path, 'exported_replay.world.yaml'),
      );
      await worldFile.writeAsString('''
schemaVersion: cockpit.world/v1
world: exported-world
http:
  - id: payload
    path: /payload.bin
    bodyFile: assets/payload.bin
''');
      final assetBytes = <int>[9, 8, 7, 6];
      final assetDigest = sha256.convert(assetBytes).toString();
      final assetFile = File(p.join(exportDir.path, 'assets', 'payload.bin'));
      await assetFile.parent.create(recursive: true);
      await assetFile.writeAsBytes(assetBytes);

      final compiled = const CockpitTestDocumentCompiler().compile('''
schemaVersion: cockpit.test/v2
kind: case
id: exportedCase
target: {platform: android, targetKind: flutterApp, plane: semantic}
steps:
  - stepId: loadWorld
    world: {file: exported_replay.world.yaml}
''').requireCase();

      final reader = cockpitCaseWorldFileReader(
        workspaceRoot.path,
        caseFilePath: casePath,
      );
      final bound = CockpitTestVariableBinder(
        worldFileReader: reader,
      ).bind(compiled);
      final resolved = await cockpitResolvePlanWorldAssets(
        bound,
        sandbox: CockpitWorkspaceFileSandbox(workspaceRoot.path),
        fallbackSandbox: CockpitWorkspaceFileSandbox(exportDir.path),
      );
      final summary = cockpitWorldSummaryOfPlan(resolved);
      expect(summary!['assets'], <String, String>{
        'assets/payload.bin': assetDigest,
      });

      // Traversal paths must fail immediately without falling back.
      final parentEscapeWorld = File(
        p.join(p.dirname(exportDir.path), 'escape.world.yaml'),
      );
      await parentEscapeWorld.writeAsString(
        'schemaVersion: cockpit.world/v1\nworld: escaped\n',
      );
      addTearDown(() async {
        if (await parentEscapeWorld.exists()) await parentEscapeWorld.delete();
      });
      expect(
        () => reader('../escape.world.yaml'),
        throwsA(
          isA<CockpitTestWorldFileException>().having(
            (e) => e.message,
            'message',
            contains('rejected'),
          ),
        ),
      );

      // Symlink escaping exportDir must also be rejected.
      final symlinkWorld = Link(p.join(exportDir.path, 'linked.world.yaml'));
      await symlinkWorld.create(parentEscapeWorld.path);
      expect(
        () => reader('linked.world.yaml'),
        throwsA(
          isA<CockpitTestWorldFileException>().having(
            (e) => e.message,
            'message',
            contains('rejected'),
          ),
        ),
      );

      // Traversal in bodyFile is rejected during world validation before
      // asset resolution.
      final badAssetWorld = File(
        p.join(exportDir.path, 'bad_asset.world.yaml'),
      );
      await badAssetWorld.writeAsString('''
schemaVersion: cockpit.world/v1
world: bad-asset
http:
  - id: escape
    path: /escape
    bodyFile: ../escape.world.yaml
''');
      final traversalAssetCase = const CockpitTestDocumentCompiler().compile('''
schemaVersion: cockpit.test/v2
kind: case
id: badAssetCase
target: {platform: android, targetKind: flutterApp, plane: semantic}
steps:
  - stepId: loadWorld
    world: {file: bad_asset.world.yaml}
''').requireCase();
      expect(
        () => CockpitTestVariableBinder(
          worldFileReader: reader,
        ).bind(traversalAssetCase),
        throwsA(
          isA<CockpitTestBindingException>().having(
            (e) => e.error.message,
            'message',
            contains('Expected a confined relative path'),
          ),
        ),
      );

      // Symlinked bodyFile escaping exportDir must be rejected during asset
      // resolution without falling back.
      final symlinkAsset = Link(p.join(exportDir.path, 'linked_asset.bin'));
      await symlinkAsset.create(parentEscapeWorld.path);
      final symlinkAssetWorld = File(
        p.join(exportDir.path, 'symlink_asset.world.yaml'),
      );
      await symlinkAssetWorld.writeAsString('''
schemaVersion: cockpit.world/v1
world: symlink-asset
http:
  - id: escape
    path: /escape
    bodyFile: linked_asset.bin
''');
      final symlinkAssetCase = const CockpitTestDocumentCompiler().compile('''
schemaVersion: cockpit.test/v2
kind: case
id: symlinkAssetCase
target: {platform: android, targetKind: flutterApp, plane: semantic}
steps:
  - stepId: loadWorld
    world: {file: symlink_asset.world.yaml}
''').requireCase();
      final symlinkBound = CockpitTestVariableBinder(
        worldFileReader: reader,
      ).bind(symlinkAssetCase);
      await expectLater(
        cockpitResolvePlanWorldAssets(
          symlinkBound,
          sandbox: CockpitWorkspaceFileSandbox(workspaceRoot.path),
          fallbackSandbox: CockpitWorkspaceFileSandbox(exportDir.path),
        ),
        throwsA(isA<FormatException>()),
      );
    },
  );

  test(
    'resolves sibling bodyFile asset next to e2e/worlds/login.world.yaml when invoked from e2e/cases/login.case.yaml',
    () async {
      final workspaceRoot = await Directory.systemTemp.createTemp(
        'cockpit-world-sibling-dir-',
      );
      addTearDown(() => workspaceRoot.delete(recursive: true));

      final casePath = p.join(
        workspaceRoot.path,
        'e2e',
        'cases',
        'login.case.yaml',
      );
      await File(casePath).parent.create(recursive: true);
      final worldFile = File(
        p.join(workspaceRoot.path, 'e2e', 'worlds', 'login.world.yaml'),
      );
      await worldFile.parent.create(recursive: true);
      await worldFile.writeAsString('''
schemaVersion: cockpit.world/v1
world: login-world
http:
  - id: avatar
    path: /avatar.png
    bodyFile: assets/avatar.png
''');
      final avatarBytes = <int>[137, 80, 78, 71, 13, 10, 26, 10];
      final avatarDigest = sha256.convert(avatarBytes).toString();
      final avatarFile = File(
        p.join(workspaceRoot.path, 'e2e', 'worlds', 'assets', 'avatar.png'),
      );
      await avatarFile.parent.create(recursive: true);
      await avatarFile.writeAsBytes(avatarBytes);

      final compiled = const CockpitTestDocumentCompiler().compile('''
schemaVersion: cockpit.test/v2
kind: case
id: loginCase
target: {platform: macos, targetKind: flutterApp, plane: semantic}
steps:
  - stepId: loadWorld
    world: {file: e2e/worlds/login.world.yaml}
''').requireCase();

      final bound = CockpitTestVariableBinder(
        worldFileReader: cockpitCaseWorldFileReader(
          workspaceRoot.path,
          caseFilePath: casePath,
        ),
      ).bind(compiled);
      final resolved = await cockpitResolvePlanWorldAssets(
        bound,
        sandbox: CockpitWorkspaceFileSandbox(workspaceRoot.path),
        fallbackSandbox: CockpitWorkspaceFileSandbox(p.dirname(casePath)),
      );
      final summary = cockpitWorldSummaryOfPlan(resolved);
      expect(summary!['assets'], <String, String>{
        'assets/avatar.png': avatarDigest,
      });
    },
  );
}
