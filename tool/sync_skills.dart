import 'dart:io';

/// Single canonical source directory for the deployable Cockpit skill.
const String cockpitCanonicalSkillRoot = 'skills/cockpit';

/// All repository mirror targets kept byte-identical to
/// [cockpitCanonicalSkillRoot].
const List<String> cockpitSkillMirrorRoots = <String>[
  '.agents/skills/cockpit',
  '.claude/skills/cockpit',
  '.cline/skills/cockpit',
  '.cursor/skills/cockpit',
  '.kiro/skills/cockpit',
  '.omp/skills/cockpit',
  '.opencode/skills/cockpit',
  '.pi/skills/cockpit',
  'plugins/claude-code/cockpit/skills/cockpit',
  'plugins/codex/cockpit/skills/cockpit',
  'plugins/kiro/cockpit/skills/cockpit',
];

void main(List<String> arguments) {
  final checkOnly = switch (arguments) {
    [] => false,
    ['--check'] => true,
    _ => null,
  };
  if (checkOnly == null) {
    stderr.writeln('Usage: dart run tool/sync_skills.dart [--check]');
    exitCode = 64;
    return;
  }

  final repositoryRoot = File.fromUri(Platform.script).parent.parent.path;
  try {
    final issues = checkOnly
        ? checkCockpitSkillMirrors(repositoryRoot)
        : syncCockpitSkillMirrors(repositoryRoot);
    if (issues.isNotEmpty) {
      for (final issue in issues) {
        stderr.writeln(issue);
      }
      exitCode = 1;
    }
  } on Object catch (error) {
    stderr.writeln('Skill sync failed: $error');
    exitCode = 1;
  }
}

/// Verifies every mirror directory exists, contains no symlinks, and is
/// byte-identical to [cockpitCanonicalSkillRoot] with no missing or extra
/// files. Returns an empty list when all mirrors match.
List<String> checkCockpitSkillMirrors(String repositoryRoot) {
  final canonicalFiles = _collectCanonicalFiles(repositoryRoot);
  final issues = <String>[];

  for (final mirror in cockpitSkillMirrorRoots) {
    final mirrorDir = Directory(_join(repositoryRoot, mirror));
    if (!mirrorDir.existsSync()) {
      issues.add('MISSING_DIR $mirror');
      continue;
    }
    final mirrorFiles = _collectDirectoryFiles(mirrorDir, mirror, issues);
    for (final relative in canonicalFiles.keys) {
      if (!mirrorFiles.containsKey(relative)) {
        issues.add('MISSING $mirror/$relative');
        continue;
      }
      if (!_bytesEqual(canonicalFiles[relative]!, mirrorFiles[relative]!)) {
        issues.add('DIFF $mirror/$relative');
      }
    }
    for (final relative in mirrorFiles.keys) {
      if (!canonicalFiles.containsKey(relative)) {
        issues.add('EXTRA $mirror/$relative');
      }
    }
  }

  return issues;
}

/// Mirrors [cockpitCanonicalSkillRoot] exactly onto every target in
/// [cockpitSkillMirrorRoots], deleting stale extra files and empty directories.
/// Returns any symlink or structural issues encountered.
List<String> syncCockpitSkillMirrors(String repositoryRoot) {
  final canonicalFiles = _collectCanonicalFiles(repositoryRoot);
  final issues = <String>[];

  for (final mirror in cockpitSkillMirrorRoots) {
    final mirrorDir = Directory(_join(repositoryRoot, mirror));
    if (mirrorDir.existsSync() &&
        FileSystemEntity.typeSync(mirrorDir.path, followLinks: false) ==
            FileSystemEntityType.link) {
      issues.add('SYMLINK_DIR $mirror');
      continue;
    }
    mirrorDir.createSync(recursive: true);

    final existing = _collectDirectoryFiles(mirrorDir, mirror, issues);
    if (issues.any((entry) => entry.startsWith('SYMLINK $mirror/'))) {
      continue;
    }

    for (final entry in canonicalFiles.entries) {
      final relative = entry.key;
      final expectedBytes = entry.value;
      final currentBytes = existing[relative];
      if (currentBytes != null && _bytesEqual(currentBytes, expectedBytes)) {
        continue;
      }
      final targetFile = File(_join(mirrorDir.path, relative));
      targetFile.parent.createSync(recursive: true);
      targetFile.writeAsBytesSync(expectedBytes, flush: true);
    }

    for (final relative in existing.keys) {
      if (canonicalFiles.containsKey(relative)) {
        continue;
      }
      final staleFile = File(_join(mirrorDir.path, relative));
      if (staleFile.existsSync()) {
        staleFile.deleteSync();
      }
    }

    _pruneEmptyDirectories(mirrorDir);
  }

  return issues;
}

Map<String, List<int>> _collectCanonicalFiles(String repositoryRoot) {
  final canonicalDir = Directory(
    _join(repositoryRoot, cockpitCanonicalSkillRoot),
  );
  if (!canonicalDir.existsSync()) {
    throw StateError(
      'Canonical skill directory is missing: $cockpitCanonicalSkillRoot',
    );
  }
  final issues = <String>[];
  final files = _collectDirectoryFiles(
    canonicalDir,
    cockpitCanonicalSkillRoot,
    issues,
  );
  if (issues.isNotEmpty) {
    throw StateError(issues.join('\n'));
  }
  if (files.isEmpty) {
    throw StateError(
      'Canonical skill directory is empty: $cockpitCanonicalSkillRoot',
    );
  }
  return files;
}

Map<String, List<int>> _collectDirectoryFiles(
  Directory root,
  String displayRoot,
  List<String> issues,
) {
  final files = <String, List<int>>{};
  final rootPath = root.absolute.path;
  final entities = root.listSync(recursive: true, followLinks: false);
  for (final entity in entities) {
    final relative = entity.absolute.path
        .substring(rootPath.length + 1)
        .replaceAll('\\', '/');
    if (entity is Link) {
      issues.add('SYMLINK $displayRoot/$relative');
      continue;
    }
    if (entity is File) {
      files[relative] = entity.readAsBytesSync();
    }
  }
  final sortedKeys = files.keys.toList()..sort();
  return <String, List<int>>{for (final key in sortedKeys) key: files[key]!};
}

void _pruneEmptyDirectories(Directory root) {
  final dirs =
      root
          .listSync(recursive: true, followLinks: false)
          .whereType<Directory>()
          .toList()
        ..sort((a, b) => b.path.length.compareTo(a.path.length));
  for (final dir in dirs) {
    if (dir.existsSync() && dir.listSync(followLinks: false).isEmpty) {
      dir.deleteSync();
    }
  }
}

bool _bytesEqual(List<int> left, List<int> right) {
  if (left.length != right.length) {
    return false;
  }
  for (var index = 0; index < left.length; index += 1) {
    if (left[index] != right[index]) {
      return false;
    }
  }
  return true;
}

String _join(String parent, String child) {
  final normalizedChild = child.replaceAll('/', Platform.pathSeparator);
  return parent.endsWith(Platform.pathSeparator)
      ? '$parent$normalizedChild'
      : '$parent${Platform.pathSeparator}$normalizedChild';
}
