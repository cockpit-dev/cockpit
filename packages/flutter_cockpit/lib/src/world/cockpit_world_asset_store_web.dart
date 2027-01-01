import 'dart:async';
import 'dart:typed_data';

import 'package:cockpit_protocol/cockpit_protocol.dart';

import 'cockpit_world_asset_store_shared.dart';

export 'cockpit_world_asset_store_shared.dart' show CockpitWorldAssetException;

/// Pure in-memory Web/Wasm [CockpitWorldAssetStore].
///
/// Disk-backed directories require `dart:io`; passing a non-null [directory]
/// throws [UnsupportedError].
final class CockpitWorldAssetStore {
  CockpitWorldAssetStore({
    Object? directory,
    this.maxAssetBytes = cockpitWorldAssetMaximumBytes,
    this.maxTotalBytes = cockpitWorldAssetsTotalMaximumBytes,
    this.maxMemoryCacheBytes = _defaultMemoryCacheBytes,
  }) {
    if (directory != null) {
      throw UnsupportedError(
        'Disk-backed CockpitWorldAssetStore directories require dart:io.',
      );
    }
  }

  static const int _defaultMemoryCacheBytes = 8 * 1024 * 1024;

  final int maxAssetBytes;
  final int maxTotalBytes;
  final int maxMemoryCacheBytes;
  final Map<String, Uint8List> _assets = <String, Uint8List>{};
  int _totalBytes = 0;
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
    for (final bytes in _assets.values) {
      total += bytes.length;
    }
    _totalBytes = total;
  }

  int get totalBytes => _totalBytes;

  int get memoryCacheBytes => 0;

  Object? get directory => null;

  static String validateSha256(String sha256) {
    if (!cockpitWorldAssetSha256Pattern.hasMatch(sha256)) {
      throw CockpitWorldAssetException(
        code: 'invalidAssetDigest',
        message: 'Asset digest "$sha256" must be 64 lowercase hex characters.',
      );
    }
    return sha256;
  }

  Future<void> attachDirectory(Object? directory) async {
    if (directory != null) {
      throw UnsupportedError(
        'Disk-backed CockpitWorldAssetStore directories require dart:io.',
      );
    }
  }

  bool contains(String sha256) {
    if (!cockpitWorldAssetSha256Pattern.hasMatch(sha256)) {
      return false;
    }
    return _assets.containsKey(sha256);
  }

  Future<int> putBytes(String expectedSha256, List<int> bytes) {
    return putStream(
      expectedSha256,
      Stream<List<int>>.value(bytes),
      contentLength: bytes.length,
    );
  }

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
    final existingSize = _assets[digest]?.length ?? 0;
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
    final builder = BytesBuilder(copy: false);
    var written = 0;
    await for (final chunk in stream) {
      written += chunk.length;
      if (written > maxAssetBytes) {
        throw CockpitWorldAssetException(
          code: 'assetTooLarge',
          message: 'Asset exceeds the $maxAssetBytes byte single-asset limit.',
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
      builder.add(chunk);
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

    final bytes = builder.takeBytes();
    _assets[digest] = bytes;
    _recomputeTotalBytes();
    return bytes.length;
  }

  Future<Uint8List> readBytes(String sha256) async {
    final digest = validateSha256(sha256);
    final bytes = _assets[digest];
    if (bytes == null) {
      throw CockpitWorldAssetException(
        code: 'assetMissing',
        message: 'World asset "$digest" has not been uploaded.',
      );
    }
    return bytes;
  }

  Future<void> retainOnly(Set<String> activeSha256s) => _serialized(() async {
    final removed = <String>[
      for (final key in _assets.keys)
        if (!activeSha256s.contains(key)) key,
    ];
    for (final digest in removed) {
      _assets.remove(digest);
    }
    _recomputeTotalBytes();
  });

  Future<void> clear() => retainOnly(const <String>{});
}
