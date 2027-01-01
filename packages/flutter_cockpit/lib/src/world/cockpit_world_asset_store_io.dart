import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:cockpit_protocol/cockpit_protocol.dart';

import 'cockpit_world_asset_store_shared.dart';

export 'cockpit_world_asset_store_shared.dart' show CockpitWorldAssetException;

/// Stores binary assets uploaded for a `cockpit.world/v1` world.
///
/// When [directory] is provided, assets live atomically on disk under
/// `<directory>/<sha256>` with a bounded [maxMemoryCacheBytes] (8 MiB default)
/// LRU read cache so long multi-case runs stay flat in memory. When [directory]
/// is null (tests or Web), assets live strictly in memory up to
/// [maxTotalBytes] (32 MiB default).
final class CockpitWorldAssetStore {
  CockpitWorldAssetStore({
    Directory? directory,
    this.maxAssetBytes = cockpitWorldAssetMaximumBytes,
    this.maxTotalBytes = cockpitWorldAssetsTotalMaximumBytes,
    this.maxMemoryCacheBytes = _defaultMemoryCacheBytes,
  }) : _directory = directory {
    _indexExistingDiskAssets();
  }

  static const int _defaultMemoryCacheBytes = 8 * 1024 * 1024;
  Directory? _directory;
  final int maxAssetBytes;
  final int maxTotalBytes;
  final int maxMemoryCacheBytes;

  final Map<String, int> _sizes = <String, int>{};
  final Map<String, Uint8List> _memoryOnly = <String, Uint8List>{};
  final LinkedHashMap<String, Uint8List> _lru =
      LinkedHashMap<String, Uint8List>();
  int _lruBytes = 0;
  int _totalBytes = 0;
  int _tempCounter = 0;
  Future<void>? _opChain;

  Future<T> _serialized<T>(Future<T> Function() action) {
    final previous = _opChain;
    final completer = Completer<void>();
    final nextChain = completer.future;
    _opChain = nextChain;

    Future<T> run() {
      late final Future<T> result;
      try {
        result = action();
      } on Object {
        if (identical(_opChain, nextChain)) {
          _opChain = null;
        }
        completer.complete();
        rethrow;
      }
      return result.whenComplete(() {
        if (identical(_opChain, nextChain)) {
          _opChain = null;
        }
        completer.complete();
      });
    }

    if (previous == null) {
      return run();
    }
    return previous.then((_) => run());
  }

  void _recomputeTotalBytes() {
    var total = 0;
    for (final size in _sizes.values) {
      total += size;
    }
    _totalBytes = total;
  }

  /// Total bytes currently stored across all retained assets.
  int get totalBytes => _totalBytes;

  /// Bytes currently held inside the disk-mode memory LRU cache.
  int get memoryCacheBytes => _lruBytes;

  /// Backing directory when disk-backed, or null in pure memory mode.
  Directory? get directory => _directory;

  /// Validates that [sha256] is a 64-character lowercase hexadecimal digest.
  static String validateSha256(String sha256) {
    if (!cockpitWorldAssetSha256Pattern.hasMatch(sha256)) {
      throw CockpitWorldAssetException(
        code: 'invalidAssetDigest',
        message: 'Asset digest "$sha256" must be 64 lowercase hex characters.',
      );
    }
    return sha256;
  }

  /// Moves this store to disk [directory] (used when a launch id arrives after
  /// binding construction), flushing any existing in-memory assets atomically.
  ///
  /// Serialized with concurrent uploads and garbage collection. Throws
  /// [CockpitWorldAssetException] without mutating store state if pending
  /// in-memory assets exceed [maxAssetBytes] or [maxTotalBytes].
  Future<void> attachDirectory(Directory? directory) => _serialized(() async {
    if (_directory?.path == directory?.path) {
      return;
    }
    if (directory == null) {
      _directory = null;
      return;
    }
    final pending = Map<String, Uint8List>.of(_memoryOnly);
    _validatePendingForDirectory(directory, pending);
    _directory = directory;
    _memoryOnly.clear();
    _sizes.clear();
    _lru.clear();
    _lruBytes = 0;
    _totalBytes = 0;
    _indexExistingDiskAssets();
    for (final entry in pending.entries) {
      _writeDiskSync(entry.key, entry.value);
    }
  });

  /// Whether an asset with digest [sha256] is currently stored.
  bool contains(String sha256) {
    if (!cockpitWorldAssetSha256Pattern.hasMatch(sha256)) {
      return false;
    }
    return _sizes.containsKey(sha256);
  }

  /// Stores [bytes] after verifying its length and SHA-256 digest match
  /// [expectedSha256].
  Future<int> putBytes(String expectedSha256, List<int> bytes) {
    return putStream(
      expectedSha256,
      Stream<List<int>>.value(bytes),
      contentLength: bytes.length,
    );
  }

  /// Streams [stream] into the store, verifying single-asset cap, total-world
  /// cap, and SHA-256 digest before atomically committing the asset.
  Future<int> putStream(
    String expectedSha256,
    Stream<List<int>> stream, {
    int? contentLength,
  }) => _serialized(
    () => _putStreamUnlocked(
      expectedSha256,
      stream,
      contentLength: contentLength,
    ),
  );

  Future<int> _putStreamUnlocked(
    String expectedSha256,
    Stream<List<int>> stream, {
    int? contentLength,
  }) async {
    final digest = validateSha256(expectedSha256);
    _recomputeTotalBytes();
    final existingSize = _sizes[digest] ?? 0;
    final baseTotal = _totalBytes - existingSize;

    if (contentLength != null) {
      if (contentLength < 0) {
        throw const CockpitWorldAssetException(
          code: 'invalidAssetLength',
          message: 'Asset Content-Length must be non-negative.',
        );
      }
      if (contentLength > maxAssetBytes) {
        throw CockpitWorldAssetException(
          code: 'assetTooLarge',
          message: 'Asset exceeds the $maxAssetBytes byte single-asset limit.',
        );
      }
      if (baseTotal + contentLength > maxTotalBytes) {
        throw CockpitWorldAssetException(
          code: 'assetTotalLimitExceeded',
          message:
              'World assets exceed the $maxTotalBytes byte total-world limit.',
        );
      }
    }

    final hasher = CockpitWorldSha256Hasher();
    final diskDir = _directory;
    File? tempFile;
    IOSink? sink;
    BytesBuilder? memoryBuilder;
    if (diskDir != null) {
      await diskDir.create(recursive: true);
      final nonce = ++_tempCounter;
      tempFile = File(_join(diskDir.path, '$digest.tmp.$nonce'));
      sink = tempFile.openWrite();
      memoryBuilder = maxMemoryCacheBytes > 0
          ? BytesBuilder(copy: false)
          : null;
    } else {
      memoryBuilder = BytesBuilder(copy: false);
    }

    var written = 0;
    var cacheOverflow = false;
    try {
      await for (final chunk in stream) {
        written += chunk.length;
        if (written > maxAssetBytes) {
          throw CockpitWorldAssetException(
            code: 'assetTooLarge',
            message:
                'Asset exceeds the $maxAssetBytes byte single-asset limit.',
          );
        }
        if (baseTotal + written > maxTotalBytes) {
          throw CockpitWorldAssetException(
            code: 'assetTotalLimitExceeded',
            message:
                'World assets exceed the $maxTotalBytes byte total-world limit.',
          );
        }
        hasher.add(chunk);
        sink?.add(chunk);
        if (diskDir == null) {
          memoryBuilder!.add(chunk);
        } else if (!cacheOverflow && memoryBuilder != null) {
          if (written <= maxMemoryCacheBytes) {
            memoryBuilder.add(chunk);
          } else {
            cacheOverflow = true;
            memoryBuilder.clear();
          }
        }
      }

      if (contentLength != null && written != contentLength) {
        throw CockpitWorldAssetException(
          code: 'assetLengthMismatch',
          message:
              'Asset stream ended after $written bytes; expected $contentLength.',
        );
      }

      final actualDigest = hasher.digestHex();
      if (actualDigest != digest) {
        throw CockpitWorldAssetException(
          code: 'assetDigestMismatch',
          message:
              'Asset SHA-256 mismatch: expected "$digest", got "$actualDigest".',
        );
      }

      if (sink != null && tempFile != null) {
        await sink.flush();
        await sink.close();
        sink = null;
        final target = File(_join(diskDir!.path, digest));
        await tempFile.rename(target.path);
        tempFile = null;
        _sizes[digest] = written;
        _recomputeTotalBytes();
        if (!cacheOverflow && memoryBuilder != null) {
          _putLru(digest, memoryBuilder.takeBytes());
        } else {
          _evictLruEntry(digest);
        }
      } else {
        final bytes = memoryBuilder!.takeBytes();
        _memoryOnly[digest] = bytes;
        _sizes[digest] = bytes.length;
        _recomputeTotalBytes();
      }
      return written;
    } on Object {
      if (sink != null) {
        try {
          await sink.close();
        } on Object {
          // Best-effort cleanup of failed temp write.
        }
      }
      if (tempFile != null) {
        try {
          if (await tempFile.exists()) {
            await tempFile.delete();
          }
        } on Object {
          // Best-effort cleanup of failed temp file.
        }
      }
      rethrow;
    }
  }

  /// Reads the bytes for [sha256] from the memory LRU cache or disk, or throws
  /// [CockpitWorldAssetException] if absent.
  Future<Uint8List> readBytes(String sha256) => _serialized(() async {
    final digest = validateSha256(sha256);
    final memoryBytes = _memoryOnly[digest];
    if (memoryBytes != null) {
      return memoryBytes;
    }
    final cached = _lru.remove(digest);
    if (cached != null) {
      _lru[digest] = cached;
      return cached;
    }
    final diskDir = _directory;
    if (diskDir == null) {
      throw CockpitWorldAssetException(
        code: 'assetMissing',
        message: 'World asset "$digest" has not been uploaded.',
      );
    }
    final file = File(_join(diskDir.path, digest));
    if (!await file.exists()) {
      _removeTrackedSize(digest);
      throw CockpitWorldAssetException(
        code: 'assetMissing',
        message: 'World asset "$digest" has not been uploaded.',
      );
    }
    final bytes = await file.readAsBytes();
    _putLru(digest, bytes);
    return bytes;
  });

  /// Removes every asset not referenced in [activeSha256s] from memory and disk
  /// (including stray temporary upload files).
  Future<void> retainOnly(Set<String> activeSha256s) => _serialized(() async {
    final toRemove = <String>[
      for (final key in _sizes.keys)
        if (!activeSha256s.contains(key)) key,
    ];
    for (final digest in toRemove) {
      _memoryOnly.remove(digest);
      _evictLruEntry(digest);
      _sizes.remove(digest);
    }
    _recomputeTotalBytes();
    final diskDir = _directory;
    if (diskDir == null || !diskDir.existsSync()) {
      return;
    }
    try {
      for (final entity in diskDir.listSync()) {
        if (entity is! File) {
          continue;
        }
        final name = entity.uri.pathSegments.last;
        if (!activeSha256s.contains(name)) {
          try {
            entity.deleteSync();
          } on FileSystemException {
            // Concurrent cleanup or platform lock.
          }
        }
      }
    } on FileSystemException {
      // Best-effort asset garbage collection.
    }
  });

  /// Removes all stored assets from memory and disk.
  Future<void> clear() => retainOnly(const <String>{});

  void _indexExistingDiskAssets() {
    final diskDir = _directory;
    if (diskDir == null || !diskDir.existsSync()) {
      return;
    }
    try {
      for (final entity in diskDir.listSync()) {
        if (entity is! File) {
          continue;
        }
        final name = entity.uri.pathSegments.last;
        if (!cockpitWorldAssetSha256Pattern.hasMatch(name)) {
          try {
            entity.deleteSync();
          } on FileSystemException {
            // Ignore leftover temp files that cannot be removed right now.
          }
          continue;
        }
        final length = entity.lengthSync();
        _sizes[name] = length;
      }
      _recomputeTotalBytes();
    } on FileSystemException {
      // Unreadable directory leaves the index empty until an upload succeeds.
    }
  }

  void _validatePendingForDirectory(
    Directory directory,
    Map<String, Uint8List> pending,
  ) {
    if (pending.isEmpty) {
      return;
    }
    final projectedSizes = <String, int>{};
    if (directory.existsSync()) {
      try {
        for (final entity in directory.listSync()) {
          if (entity is! File) {
            continue;
          }
          final name = entity.uri.pathSegments.last;
          if (cockpitWorldAssetSha256Pattern.hasMatch(name)) {
            projectedSizes[name] = entity.lengthSync();
          }
        }
      } on FileSystemException {
        // Mirror _indexExistingDiskAssets() when directory cannot be listed.
      }
    }
    var projectedTotal = 0;
    for (final size in projectedSizes.values) {
      projectedTotal += size;
    }
    for (final entry in pending.entries) {
      final length = entry.value.length;
      if (length > maxAssetBytes) {
        throw CockpitWorldAssetException(
          code: 'assetTooLarge',
          message: 'Asset exceeds the $maxAssetBytes byte single-asset limit.',
        );
      }
      final existingSize = projectedSizes[entry.key] ?? 0;
      final nextTotal = projectedTotal - existingSize + length;
      if (nextTotal > maxTotalBytes) {
        throw CockpitWorldAssetException(
          code: 'assetTotalLimitExceeded',
          message:
              'World assets exceed the $maxTotalBytes byte total-world limit.',
        );
      }
      projectedSizes[entry.key] = length;
      projectedTotal = nextTotal;
    }
  }

  void _writeDiskSync(String digest, Uint8List bytes) {
    final diskDir = _directory!;
    final existingSize = _sizes[digest] ?? 0;
    final nextTotal = _totalBytes - existingSize + bytes.length;
    if (bytes.length > maxAssetBytes) {
      throw CockpitWorldAssetException(
        code: 'assetTooLarge',
        message: 'Asset exceeds the $maxAssetBytes byte single-asset limit.',
      );
    }
    if (nextTotal > maxTotalBytes) {
      throw CockpitWorldAssetException(
        code: 'assetTotalLimitExceeded',
        message:
            'World assets exceed the $maxTotalBytes byte total-world limit.',
      );
    }
    diskDir.createSync(recursive: true);
    final tempFile = File(_join(diskDir.path, '$digest.tmp.${++_tempCounter}'));
    final target = File(_join(diskDir.path, digest));
    tempFile.writeAsBytesSync(bytes);
    tempFile.renameSync(target.path);
    _sizes[digest] = bytes.length;
    _recomputeTotalBytes();
    _putLru(digest, bytes);
  }

  void _putLru(String digest, Uint8List bytes) {
    _evictLruEntry(digest);
    if (maxMemoryCacheBytes <= 0 || bytes.length > maxMemoryCacheBytes) {
      return;
    }
    while (_lruBytes + bytes.length > maxMemoryCacheBytes && _lru.isNotEmpty) {
      final oldestKey = _lru.keys.first;
      final oldest = _lru.remove(oldestKey)!;
      _lruBytes -= oldest.length;
    }
    _lru[digest] = bytes;
    _lruBytes += bytes.length;
  }

  void _evictLruEntry(String digest) {
    final existing = _lru.remove(digest);
    if (existing != null) {
      _lruBytes -= existing.length;
    }
  }

  void _removeTrackedSize(String digest) {
    if (_sizes.remove(digest) != null) {
      _recomputeTotalBytes();
    }
  }

  static String _join(String directory, String name) {
    return directory.endsWith(Platform.pathSeparator)
        ? '$directory$name'
        : '$directory${Platform.pathSeparator}$name';
  }
}
