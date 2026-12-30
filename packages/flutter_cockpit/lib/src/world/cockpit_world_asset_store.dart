import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:cockpit_protocol/cockpit_protocol.dart';

/// Structured failure thrown when storing or resolving a world binary asset.
final class CockpitWorldAssetException implements Exception {
  const CockpitWorldAssetException({required this.code, required this.message});

  final String code;
  final String message;

  @override
  String toString() => 'CockpitWorldAssetException($code): $message';
}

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
  static final RegExp _sha256Pattern = RegExp(r'^[a-f0-9]{64}$');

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

  /// Total bytes currently stored across all retained assets.
  int get totalBytes => _totalBytes;

  /// Bytes currently held inside the disk-mode memory LRU cache.
  int get memoryCacheBytes => _lruBytes;

  /// Backing directory when disk-backed, or null in pure memory mode.
  Directory? get directory => _directory;

  /// Validates that [sha256] is a 64-character lowercase hexadecimal digest.
  static String validateSha256(String sha256) {
    if (!_sha256Pattern.hasMatch(sha256)) {
      throw CockpitWorldAssetException(
        code: 'invalidAssetDigest',
        message: 'Asset digest "$sha256" must be 64 lowercase hex characters.',
      );
    }
    return sha256;
  }

  /// Moves this store to disk [directory] (used when a launch id arrives after
  /// binding construction), flushing any existing in-memory assets atomically.
  void attachDirectory(Directory? directory) {
    if (_directory?.path == directory?.path) {
      return;
    }
    if (directory == null) {
      _directory = null;
      return;
    }
    final pending = Map<String, Uint8List>.of(_memoryOnly);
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
  }

  /// Whether an asset with digest [sha256] is currently stored.
  bool contains(String sha256) {
    if (!_sha256Pattern.hasMatch(sha256)) {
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
  }) async {
    final digest = validateSha256(expectedSha256);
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

    final hasher = _Sha256Hasher();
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
        _totalBytes = baseTotal + written;
        if (!cacheOverflow && memoryBuilder != null) {
          _putLru(digest, memoryBuilder.takeBytes());
        } else {
          _evictLruEntry(digest);
        }
      } else {
        final bytes = memoryBuilder!.takeBytes();
        _memoryOnly[digest] = bytes;
        _sizes[digest] = bytes.length;
        _totalBytes = baseTotal + bytes.length;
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
  Future<Uint8List> readBytes(String sha256) async {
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
  }

  /// Removes every asset not referenced in [activeSha256s] from memory and disk
  /// (including stray temporary upload files).
  void retainOnly(Set<String> activeSha256s) {
    final toRemove = <String>[
      for (final key in _sizes.keys)
        if (!activeSha256s.contains(key)) key,
    ];
    for (final digest in toRemove) {
      _memoryOnly.remove(digest);
      _evictLruEntry(digest);
      _removeTrackedSize(digest);
    }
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
  }

  /// Removes all stored assets from memory and disk.
  void clear() => retainOnly(const <String>{});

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
        if (!_sha256Pattern.hasMatch(name)) {
          try {
            entity.deleteSync();
          } on FileSystemException {
            // Ignore leftover temp files that cannot be removed right now.
          }
          continue;
        }
        final length = entity.lengthSync();
        _sizes[name] = length;
        _totalBytes += length;
      }
    } on FileSystemException {
      // Unreadable directory leaves the index empty until an upload succeeds.
    }
  }

  void _writeDiskSync(String digest, Uint8List bytes) {
    final diskDir = _directory!;
    final existingSize = _sizes[digest] ?? 0;
    final nextTotal = _totalBytes - existingSize + bytes.length;
    if (bytes.length > maxAssetBytes || nextTotal > maxTotalBytes) {
      return;
    }
    diskDir.createSync(recursive: true);
    final tempFile = File(_join(diskDir.path, '$digest.tmp.${++_tempCounter}'));
    final target = File(_join(diskDir.path, digest));
    tempFile.writeAsBytesSync(bytes);
    tempFile.renameSync(target.path);
    _sizes[digest] = bytes.length;
    _totalBytes = nextTotal;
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
    final removed = _sizes.remove(digest);
    if (removed != null) {
      _totalBytes -= removed;
      if (_totalBytes < 0) {
        _totalBytes = 0;
      }
    }
  }

  static String _join(String directory, String name) {
    return directory.endsWith(Platform.pathSeparator)
        ? '$directory$name'
        : '$directory${Platform.pathSeparator}$name';
  }
}

/// Pure-Dart FIPS 180-4 streaming SHA-256 hasher (zero external dependencies).
final class _Sha256Hasher {
  static const int _mask32 = 0xffffffff;
  static const List<int> _k = <int>[
    0x428a2f98,
    0x71374491,
    0xb5c0fbcf,
    0xe9b5dba5,
    0x3956c25b,
    0x59f111f1,
    0x923f82a4,
    0xab1c5ed5,
    0xd807aa98,
    0x12835b01,
    0x243185be,
    0x550c7dc3,
    0x72be5d74,
    0x80deb1fe,
    0x9bdc06a7,
    0xc19bf174,
    0xe49b69c1,
    0xefbe4786,
    0x0fc19dc6,
    0x240ca1cc,
    0x2de92c6f,
    0x4a7484aa,
    0x5cb0a9dc,
    0x76f988da,
    0x983e5152,
    0xa831c66d,
    0xb00327c8,
    0xbf597fc7,
    0xc6e00bf3,
    0xd5a79147,
    0x06ca6351,
    0x14292967,
    0x27b70a85,
    0x2e1b2138,
    0x4d2c6dfc,
    0x53380d13,
    0x650a7354,
    0x766a0abb,
    0x81c2c92e,
    0x92722c85,
    0xa2bfe8a1,
    0xa81a664b,
    0xc24b8b70,
    0xc76c51a3,
    0xd192e819,
    0xd6990624,
    0xf40e3585,
    0x106aa070,
    0x19a4c116,
    0x1e376c08,
    0x2748774c,
    0x34b0bcb5,
    0x391c0cb3,
    0x4ed8aa4a,
    0x5b9cca4f,
    0x682e6ff3,
    0x748f82ee,
    0x78a5636f,
    0x84c87814,
    0x8cc70208,
    0x90befffa,
    0xa4506ceb,
    0xbef9a3f7,
    0xc67178f2,
  ];

  final Uint8List _buffer = Uint8List(64);
  final Uint32List _w = Uint32List(64);
  int _bufferLength = 0;
  int _totalBytes = 0;
  int _h0 = 0x6a09e667;
  int _h1 = 0xbb67ae85;
  int _h2 = 0x3c6ef372;
  int _h3 = 0xa54ff53a;
  int _h4 = 0x510e527f;
  int _h5 = 0x9b05688c;
  int _h6 = 0x1f83d9ab;
  int _h7 = 0x5be0cd19;

  void add(List<int> chunk) {
    var offset = 0;
    _totalBytes += chunk.length;
    while (offset < chunk.length) {
      final remaining = 64 - _bufferLength;
      final available = chunk.length - offset;
      final copy = available < remaining ? available : remaining;
      _buffer.setRange(_bufferLength, _bufferLength + copy, chunk, offset);
      _bufferLength += copy;
      offset += copy;
      if (_bufferLength == 64) {
        _processBlock();
        _bufferLength = 0;
      }
    }
  }

  String digestHex() {
    final bitLength = _totalBytes * 8;
    _buffer[_bufferLength++] = 0x80;
    if (_bufferLength > 56) {
      _buffer.fillRange(_bufferLength, 64, 0);
      _processBlock();
      _bufferLength = 0;
    }
    _buffer.fillRange(_bufferLength, 56, 0);
    // Write 64-bit big-endian bit length safely without JS 32-bit shift truncation.
    final highBits = bitLength ~/ 0x100000000;
    final lowBits = bitLength & _mask32;
    _writeUint32(_buffer, 56, highBits);
    _writeUint32(_buffer, 60, lowBits);
    _processBlock();

    final words = <int>[_h0, _h1, _h2, _h3, _h4, _h5, _h6, _h7];
    final out = StringBuffer();
    for (final word in words) {
      out.write((word & _mask32).toRadixString(16).padLeft(8, '0'));
    }
    return out.toString();
  }

  void _processBlock() {
    for (var i = 0; i < 16; i += 1) {
      final j = i * 4;
      _w[i] =
          ((_buffer[j] << 24) |
              (_buffer[j + 1] << 16) |
              (_buffer[j + 2] << 8) |
              _buffer[j + 3]) &
          _mask32;
    }
    for (var i = 16; i < 64; i += 1) {
      final w15 = _w[i - 15];
      final w2 = _w[i - 2];
      final s0 = _rotr(w15, 7) ^ _rotr(w15, 18) ^ (w15 >>> 3);
      final s1 = _rotr(w2, 17) ^ _rotr(w2, 19) ^ (w2 >>> 10);
      _w[i] = (_w[i - 16] + s0 + _w[i - 7] + s1) & _mask32;
    }

    var a = _h0;
    var b = _h1;
    var c = _h2;
    var d = _h3;
    var e = _h4;
    var f = _h5;
    var g = _h6;
    var h = _h7;

    for (var i = 0; i < 64; i += 1) {
      final s1 = _rotr(e, 6) ^ _rotr(e, 11) ^ _rotr(e, 25);
      final ch = (e & f) ^ ((~e & _mask32) & g);
      final temp1 = (h + s1 + ch + _k[i] + _w[i]) & _mask32;
      final s0 = _rotr(a, 2) ^ _rotr(a, 13) ^ _rotr(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final temp2 = (s0 + maj) & _mask32;

      h = g;
      g = f;
      f = e;
      e = (d + temp1) & _mask32;
      d = c;
      c = b;
      b = a;
      a = (temp1 + temp2) & _mask32;
    }

    _h0 = (_h0 + a) & _mask32;
    _h1 = (_h1 + b) & _mask32;
    _h2 = (_h2 + c) & _mask32;
    _h3 = (_h3 + d) & _mask32;
    _h4 = (_h4 + e) & _mask32;
    _h5 = (_h5 + f) & _mask32;
    _h6 = (_h6 + g) & _mask32;
    _h7 = (_h7 + h) & _mask32;
  }

  static int _rotr(int value, int bits) {
    final v = value & _mask32;
    return ((v >>> bits) | (v << (32 - bits))) & _mask32;
  }

  static void _writeUint32(Uint8List target, int offset, int value) {
    target[offset] = (value >>> 24) & 0xff;
    target[offset + 1] = (value >>> 16) & 0xff;
    target[offset + 2] = (value >>> 8) & 0xff;
    target[offset + 3] = value & 0xff;
  }
}
