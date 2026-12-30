import 'dart:io';

import 'package:cockpit/src/foundation/cockpit_world_document.dart';
import 'package:cockpit/src/foundation/cockpit_workspace_file_sandbox.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory root;
  late CockpitWorkspaceFileSandbox sandbox;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('cockpit-world-doc-');
    sandbox = CockpitWorkspaceFileSandbox(root.path);
  });

  tearDown(() => root.delete(recursive: true));

  test(
    'resolves bodyFile via sandbox, deduplicates uploads, and never inlines bytes',
    () async {
      final bytes = List<int>.generate(128, (i) => i);
      final digest = sha256.convert(bytes).toString();
      final asset = File(p.join(root.path, 'worlds', 'assets', 'cover.png'));
      await asset.parent.create(recursive: true);
      await asset.writeAsBytes(bytes);

      final decoded = await cockpitDecodeWorldWithAssets(
        '''
schemaVersion: cockpit.world/v1
world: media-check
http:
  - id: cover-1
    path: /assets/cover.png
    bodyFile: worlds/assets/cover.png
  - id: cover-2
    path: /assets/cover-dup.png
    bodyFile: worlds/assets/cover.png
''',
        path: 'worlds/media.yaml',
        sandbox: sandbox,
      );

      expect(decoded.assets, hasLength(1));
      expect(decoded.assets.single.sha256, digest);
      expect(decoded.assets.single.contentType, 'image/png');
      expect(decoded.assets.single.byteLength, bytes.length);
      expect(decoded.world.http[0].assetSha256, digest);
      expect(decoded.world.http[1].assetSha256, digest);
      expect(decoded.world.toJsonText(), isNot(contains('bytesBase64')));
    },
  );

  test('rejects digest mismatch and path traversal for bodyFile', () async {
    final asset = File(p.join(root.path, 'worlds', 'a.bin'));
    await asset.parent.create(recursive: true);
    await asset.writeAsBytes(<int>[1, 2, 3]);
    final wrongDigest = '0' * 64;

    await expectLater(
      cockpitDecodeWorldWithAssets(
        '''
schemaVersion: cockpit.world/v1
world: bad-digest
http:
  - id: a
    path: /a
    bodyFile: worlds/a.bin
    assetSha256: $wrongDigest
''',
        path: 'worlds/bad.yaml',
        sandbox: sandbox,
      ),
      throwsA(isA<FormatException>()),
    );

    await expectLater(
      cockpitDecodeWorldWithAssets(
        '''
schemaVersion: cockpit.world/v1
world: escape
http:
  - id: a
    path: /a
    bodyFile: ../outside.bin
''',
        path: 'worlds/escape.yaml',
        sandbox: sandbox,
      ),
      throwsA(isA<FormatException>()),
    );
  });

  test('rejects oversized assets above 8 MiB', () async {
    final asset = File(p.join(root.path, 'worlds', 'huge.bin'));
    await asset.parent.create(recursive: true);
    final raf = await asset.open(mode: FileMode.write);
    await raf.truncate(cockpitWorldAssetMaximumBytes + 1);
    await raf.close();

    await expectLater(
      cockpitDecodeWorldWithAssets(
        '''
schemaVersion: cockpit.world/v1
world: huge
http:
  - id: huge
    path: /huge
    bodyFile: worlds/huge.bin
''',
        path: 'worlds/huge.yaml',
        sandbox: sandbox,
      ),
      throwsA(isA<FormatException>()),
    );
  });
}
