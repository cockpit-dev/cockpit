import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/foundation/cockpit_workspace_file_sandbox.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory workspace;
  late Directory outside;
  late CockpitWorkspaceFileSandbox sandbox;

  setUp(() async {
    workspace = await Directory.systemTemp.createTemp('cockpit-sandbox-ws-');
    outside = await Directory.systemTemp.createTemp('cockpit-sandbox-out-');
    sandbox = CockpitWorkspaceFileSandbox(workspace.path);
  });

  tearDown(() async {
    if (workspace.existsSync()) {
      await workspace.delete(recursive: true);
    }
    if (outside.existsSync()) {
      await outside.delete(recursive: true);
    }
  });

  test('reads regular UTF-8 and binary files within the workspace', () {
    final textFile = File(p.join(workspace.path, 'mocks', 'relay.yaml'))
      ..createSync(recursive: true)
      ..writeAsStringSync('scenario: ok\n');
    final binaryBytes = <int>[0x00, 0x01, 0x89, 0x50, 0xff];
    File(p.join(workspace.path, 'assets', 'blob.bin'))
      ..createSync(recursive: true)
      ..writeAsBytesSync(binaryBytes);

    expect(
      sandbox.resolveFile('mocks/relay.yaml').path,
      p.normalize(textFile.resolveSymbolicLinksSync()),
    );
    expect(sandbox.readString('mocks/relay.yaml'), 'scenario: ok\n');
    expect(sandbox.readBytes('assets/blob.bin'), binaryBytes);
  });

  test('supports a workspace root reached through a symlink', () {
    final aliasPath = p.join(outside.path, 'ws-link');
    Link(aliasPath).createSync(workspace.path);
    File(p.join(workspace.path, 'data.txt')).writeAsStringSync('confined');

    final aliasedSandbox = CockpitWorkspaceFileSandbox(aliasPath);
    expect(aliasedSandbox.readString('data.txt'), 'confined');
  });

  test('accepts file at exact maxBytes and rejects maxBytes + 1', () {
    File(p.join(workspace.path, 'exact.bin')).writeAsBytesSync(<int>[1, 2, 3]);
    expect(sandbox.readBytes('exact.bin', maxBytes: 3), <int>[1, 2, 3]);
    expect(
      () => sandbox.readBytes('exact.bin', maxBytes: 2),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          allOf(contains('3 bytes'), contains('limit of 2 bytes')),
        ),
      ),
    );
    expect(
      () => sandbox.resolveFile('exact.bin', maxBytes: 0),
      throwsA(isA<ArgumentError>()),
    );
  });

  test('rejects invalid relative paths and control characters', () {
    const badPaths = <String>[
      '',
      '   ',
      '/etc/passwd',
      '../escape.yaml',
      'a/../b.yaml',
      './a.yaml',
      'a//b.yaml',
      'a/b/',
      r'a\b.yaml',
      'C:/windows/win.ini',
      'bad\x00name.yaml',
      'bad\nname.yaml',
      'bad\x7fname.yaml',
    ];
    for (final path in badPaths) {
      expect(
        () => sandbox.resolveFile(path),
        throwsA(isA<FormatException>()),
        reason: 'Expected rejection for "$path"',
      );
    }
  });

  test('rejects missing files and missing workspace roots', () {
    expect(
      () => sandbox.readString('missing.yaml'),
      throwsA(isA<FileSystemException>()),
    );
    final missingRootSandbox = CockpitWorkspaceFileSandbox(
      p.join(outside.path, 'does-not-exist'),
    );
    expect(
      () => missingRootSandbox.readString('a.yaml'),
      throwsA(isA<FileSystemException>()),
    );
  });

  test('rejects leaf symlinks, dangling symlinks, and directories', () {
    final internalTarget = File(p.join(workspace.path, 'target.yaml'))
      ..writeAsStringSync('ok');
    final externalTarget = File(p.join(outside.path, 'secret.yaml'))
      ..writeAsStringSync('secret');
    Link(
      p.join(workspace.path, 'link-in.yaml'),
    ).createSync(internalTarget.path);
    Link(
      p.join(workspace.path, 'link-out.yaml'),
    ).createSync(externalTarget.path);
    Link(
      p.join(workspace.path, 'link-dangling.yaml'),
    ).createSync(p.join(workspace.path, 'nonexistent.yaml'));
    Directory(p.join(workspace.path, 'dir')).createSync();

    for (final entry in <String>[
      'link-in.yaml',
      'link-out.yaml',
      'link-dangling.yaml',
      'dir',
    ]) {
      expect(
        () => sandbox.resolveFile(entry),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('must be a regular file'),
          ),
        ),
        reason: 'Expected rejection for "$entry"',
      );
    }
  });

  test('rejects files reached through a symlinked parent escaping root', () {
    File(p.join(outside.path, 'secret.yaml')).writeAsStringSync('secret');
    Link(p.join(workspace.path, 'linked-dir')).createSync(outside.path);

    expect(
      () => sandbox.resolveFile('linked-dir/secret.yaml'),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('escapes workspace root'),
        ),
      ),
    );
  });

  test('rejects non-UTF-8 bytes in readString', () {
    File(p.join(workspace.path, 'bad.txt')).writeAsBytesSync(<int>[0xff, 0xfe]);
    expect(
      () => sandbox.readString('bad.txt'),
      throwsA(isA<FormatException>()),
    );
  });

  test('rejects FIFO named pipes without blocking', () async {
    final fifoPath = p.join(workspace.path, 'pipe.yaml');
    final mkfifo = await Process.run('mkfifo', <String>[fifoPath]);
    expect(mkfifo.exitCode, 0);

    expect(
      () => sandbox.resolveFile('pipe.yaml'),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('must be a regular file'),
        ),
      ),
    );
  }, skip: Platform.isWindows ? 'mkfifo is POSIX-only.' : false);

  test('rejects oversized files before reading contents', () {
    final huge = File(p.join(workspace.path, 'huge.txt'))
      ..writeAsStringSync(utf8.decode(List<int>.filled(64, 0x61)));
    expect(huge.lengthSync(), 64);

    expect(
      () => sandbox.readString('huge.txt', maxBytes: 16),
      throwsA(isA<FormatException>()),
    );
  });
}
