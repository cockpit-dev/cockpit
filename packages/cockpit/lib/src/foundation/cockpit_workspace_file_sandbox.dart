import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// Default maximum size (1 MiB) allowed when reading a workspace-relative file.
const int defaultCockpitWorkspaceFileMaxBytes = 1024 * 1024;

final RegExp _windowsDrivePrefix = RegExp(r'^[A-Za-z]:');
final RegExp _controlCharPattern = RegExp(r'[\x00-\x1f\x7f]');

/// Confines relative file reads to a canonical workspace root directory.
///
/// Rejects path traversal, control characters, symlinks, non-regular files
/// (directories, FIFOs, sockets, devices), symlinked parent directories that
/// escape [workspaceRoot], and files exceeding the configured byte limit.
final class CockpitWorkspaceFileSandbox {
  const CockpitWorkspaceFileSandbox(
    this.workspaceRoot, {
    this.defaultMaxBytes = defaultCockpitWorkspaceFileMaxBytes,
  }) : assert(defaultMaxBytes > 0, 'defaultMaxBytes must be positive.');

  final String workspaceRoot;
  final int defaultMaxBytes;

  /// Validates and resolves [relativePath] to a canonical regular [File] inside
  /// [workspaceRoot] whose size does not exceed [maxBytes].
  ///
  /// Throws [FormatException] for policy violations (invalid path, non-regular
  /// file, symlink escape, or oversized file) and [FileSystemException] when
  /// the workspace root or target file does not exist or cannot be inspected.
  File resolveFile(String relativePath, {int? maxBytes}) {
    final limit = _effectiveMaxBytes(maxBytes);
    final validated = _validateRelativePath(relativePath);
    final canonicalRoot = _canonicalWorkspaceRoot();
    final candidatePath = p.joinAll(<String>[
      canonicalRoot,
      ...validated.split('/'),
    ]);

    final entityType = FileSystemEntity.typeSync(
      candidatePath,
      followLinks: false,
    );
    if (entityType == FileSystemEntityType.notFound) {
      throw FileSystemException('File does not exist.', candidatePath);
    }
    if (entityType != FileSystemEntityType.file) {
      throw FormatException(
        'Workspace path "$validated" must be a regular file, got $entityType.',
      );
    }

    final canonicalFile = p.normalize(
      File(candidatePath).resolveSymbolicLinksSync(),
    );
    if (!p.isWithin(canonicalRoot, canonicalFile)) {
      throw FormatException(
        'Workspace path "$validated" escapes workspace root.',
      );
    }

    final file = File(canonicalFile);
    final length = file.lengthSync();
    if (length > limit) {
      throw FormatException(
        'Workspace file "$validated" is $length bytes, exceeding the limit of $limit bytes.',
      );
    }
    return file;
  }

  /// Reads [relativePath] as bounded raw bytes without exceeding [maxBytes].
  Uint8List readBytes(String relativePath, {int? maxBytes}) {
    final limit = _effectiveMaxBytes(maxBytes);
    final file = resolveFile(relativePath, maxBytes: limit);
    final raf = file.openSync();
    try {
      final builder = BytesBuilder(copy: false);
      final chunkSize = limit < 65536 ? limit + 1 : 65536;
      while (true) {
        final remaining = limit - builder.length + 1;
        final chunk = raf.readSync(
          remaining < chunkSize ? remaining : chunkSize,
        );
        if (chunk.isEmpty) {
          break;
        }
        builder.add(chunk);
        if (builder.length > limit) {
          throw FormatException(
            'Workspace file "$relativePath" exceeds the limit of $limit bytes.',
          );
        }
      }
      return builder.takeBytes();
    } finally {
      raf.closeSync();
    }
  }

  /// Reads [relativePath] as a bounded UTF-8 string without exceeding [maxBytes].
  String readString(String relativePath, {int? maxBytes}) =>
      utf8.decode(readBytes(relativePath, maxBytes: maxBytes));

  int _effectiveMaxBytes(int? maxBytes) {
    final limit = maxBytes ?? defaultMaxBytes;
    if (limit <= 0) {
      throw ArgumentError.value(maxBytes, 'maxBytes', 'Must be positive.');
    }
    return limit;
  }

  String _validateRelativePath(String relativePath) {
    if (relativePath.trim().isEmpty || relativePath.length > 4096) {
      throw const FormatException(
        'Expected a bounded non-empty relative path.',
      );
    }
    if (_controlCharPattern.hasMatch(relativePath)) {
      throw FormatException(
        'Relative path contains control characters: "$relativePath".',
      );
    }
    final segments = relativePath.split('/');
    if (relativePath.startsWith('/') ||
        _windowsDrivePrefix.hasMatch(relativePath) ||
        relativePath.contains(r'\') ||
        segments.any(
          (segment) => segment.isEmpty || segment == '.' || segment == '..',
        )) {
      throw FormatException(
        'Expected a confined relative path, got "$relativePath".',
      );
    }
    return relativePath;
  }

  String _canonicalWorkspaceRoot() {
    if (FileSystemEntity.typeSync(workspaceRoot, followLinks: true) !=
        FileSystemEntityType.directory) {
      throw FileSystemException(
        'Workspace root is not an existing directory.',
        workspaceRoot,
      );
    }
    return p.normalize(Directory(workspaceRoot).resolveSymbolicLinksSync());
  }
}
