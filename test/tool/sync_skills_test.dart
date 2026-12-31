import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sync_skills.dart';

void main() {
  late Directory repo;

  setUp(() async {
    repo = await Directory.systemTemp.createTemp('cockpit_sync_skills_test_');
    addTearDown(() async {
      if (await repo.exists()) {
        await repo.delete(recursive: true);
      }
    });
  });

  File writeRepoFile(String relativePath, String content) {
    final file = File(
      '${repo.path}${Platform.pathSeparator}'
      '${relativePath.replaceAll('/', Platform.pathSeparator)}',
    );
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(content);
    return file;
  }

  test('syncs canonical files to every mirror and removes stale extras', () {
    writeRepoFile('$cockpitCanonicalSkillRoot/SKILL.md', 'canonical skill');
    writeRepoFile(
      '$cockpitCanonicalSkillRoot/references/e2e.md',
      'canonical e2e',
    );

    final firstMirror = cockpitSkillMirrorRoots.first;
    final secondMirror = cockpitSkillMirrorRoots[1];
    writeRepoFile('$firstMirror/SKILL.md', 'drifted content');
    writeRepoFile('$firstMirror/stale/obsolete.md', 'should be removed');
    writeRepoFile('$secondMirror/extra.md', 'extra file');

    final checkBefore = checkCockpitSkillMirrors(repo.path);
    expect(checkBefore, contains('DIFF $firstMirror/SKILL.md'));
    expect(checkBefore, contains('EXTRA $firstMirror/stale/obsolete.md'));
    expect(checkBefore, contains('MISSING $firstMirror/references/e2e.md'));
    expect(checkBefore, contains('EXTRA $secondMirror/extra.md'));
    expect(
      checkBefore,
      contains('MISSING_DIR ${cockpitSkillMirrorRoots.last}'),
    );

    expect(syncCockpitSkillMirrors(repo.path), isEmpty);
    expect(checkCockpitSkillMirrors(repo.path), isEmpty);
    expect(
      File(
        '${repo.path}${Platform.pathSeparator}$firstMirror${Platform.pathSeparator}stale',
      ).existsSync(),
      isFalse,
    );
  });

  test('rejects missing or empty canonical skill directory', () {
    expect(() => checkCockpitSkillMirrors(repo.path), throwsStateError);
    Directory(
      '${repo.path}${Platform.pathSeparator}$cockpitCanonicalSkillRoot',
    ).createSync(recursive: true);
    expect(() => checkCockpitSkillMirrors(repo.path), throwsStateError);
  });

  test('reports symlinks inside mirrors instead of following them', () {
    writeRepoFile('$cockpitCanonicalSkillRoot/SKILL.md', 'canonical');
    final outside = writeRepoFile('outside.md', 'secret');
    expect(syncCockpitSkillMirrors(repo.path), isEmpty);

    final mirror = cockpitSkillMirrorRoots.first;
    final linkPath =
        '${repo.path}${Platform.pathSeparator}$mirror${Platform.pathSeparator}linked.md';
    try {
      Link(linkPath).createSync(outside.path);
    } on FileSystemException {
      return;
    }

    final issues = checkCockpitSkillMirrors(repo.path);
    expect(issues, contains('SYMLINK $mirror/linked.md'));
  });
}
