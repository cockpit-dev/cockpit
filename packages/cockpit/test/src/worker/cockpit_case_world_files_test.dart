import 'dart:io';

import 'package:cockpit/src/foundation/cockpit_workspace_file_sandbox.dart';
import 'package:cockpit/src/test/cockpit_test_document_compiler.dart';
import 'package:cockpit/src/test/cockpit_test_variable_binder.dart';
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
}
