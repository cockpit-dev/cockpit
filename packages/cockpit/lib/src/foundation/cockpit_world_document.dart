import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'cockpit_structured_input.dart';
import 'cockpit_workspace_file_sandbox.dart';

/// A resolved local binary asset to be uploaded before applying a world.
final class CockpitWorldAssetUpload {
  const CockpitWorldAssetUpload({
    required this.sha256,
    required this.file,
    required this.contentType,
    required this.byteLength,
    required this.relativePath,
  });

  final String sha256;
  final File file;
  final String contentType;
  final int byteLength;
  final String relativePath;
}

/// A decoded `cockpit.world/v1` document paired with deduplicated asset uploads.
final class CockpitDecodedWorldDocument {
  CockpitDecodedWorldDocument({
    required this.world,
    List<CockpitWorldAssetUpload> assets = const <CockpitWorldAssetUpload>[],
    this.sourceRoot,
    this.fallbackRoot,
  }) : assets = List<CockpitWorldAssetUpload>.unmodifiable(assets);

  final CockpitWorld world;
  final List<CockpitWorldAssetUpload> assets;
  final String? sourceRoot;
  final String? fallbackRoot;
}

/// Decodes a `cockpit.world/v1` document without resolving `bodyFile` assets.
CockpitWorld cockpitDecodeWorld(
  String source, {
  required String path,
  bool requireSchemaVersion = true,
}) {
  final document = decodeCockpitStructuredInput(source);
  if (document is! Map<Object?, Object?>) {
    throw FormatException('A world document must be an object at $path.');
  }
  return CockpitWorld.fromJson(
    Map<String, Object?>.from(document),
    path: path,
    requireSchemaVersion: requireSchemaVersion,
  );
}

/// Decodes a `cockpit.world/v1` document and resolves any `http[*].bodyFile`
/// entries through [sandbox], computing SHA-256 digests without inlining bytes.
Future<CockpitDecodedWorldDocument> cockpitDecodeWorldWithAssets(
  String source, {
  required String path,
  required CockpitWorkspaceFileSandbox sandbox,
  CockpitWorkspaceFileSandbox? fallbackSandbox,
  bool requireSchemaVersion = true,
}) async {
  final document = decodeCockpitStructuredInput(source);
  if (document is! Map<Object?, Object?>) {
    throw FormatException('A world document must be an object at $path.');
  }
  final world = CockpitWorld.fromJson(
    Map<String, Object?>.from(document),
    path: path,
    requireSchemaVersion: requireSchemaVersion,
  );
  return cockpitResolveWorldAssets(
    world,
    sandbox: sandbox,
    fallbackSandbox: fallbackSandbox,
    path: path,
  );
}

/// Resolves `http[*].bodyFile` assets on an already-decoded [world] through
/// [sandbox] (falling back to [fallbackSandbox] only when an asset is missing
/// from [sandbox]), verifies per-asset and total byte limits, computes SHA-256
/// digests, and returns the normalized world alongside deduplicated uploads.
Future<CockpitDecodedWorldDocument> cockpitResolveWorldAssets(
  CockpitWorld world, {
  required CockpitWorkspaceFileSandbox sandbox,
  CockpitWorkspaceFileSandbox? fallbackSandbox,
  String path = r'$',
}) async {
  final hasBodyFile = world.http.any((rule) => rule.bodyFile != null);
  if (!hasBodyFile) {
    return CockpitDecodedWorldDocument(
      world: world,
      sourceRoot: sandbox.workspaceRoot,
      fallbackRoot: fallbackSandbox?.workspaceRoot,
    );
  }

  final uploadsByDigest = <String, CockpitWorldAssetUpload>{};
  var totalUniqueBytes = 0;
  final resolvedHttp = <CockpitWorldHttpRule>[];

  for (var i = 0; i < world.http.length; i += 1) {
    final rule = world.http[i];
    final bodyFile = rule.bodyFile;
    if (bodyFile == null) {
      resolvedHttp.add(rule);
      continue;
    }

    final file = _resolveAssetFile(
      bodyFile,
      sandbox: sandbox,
      fallbackSandbox: fallbackSandbox,
    );
    final measured = await _hashBoundedFile(
      file,
      relativePath: bodyFile,
      maxBytes: cockpitWorldAssetMaximumBytes,
    );
    if (rule.assetSha256 != null && rule.assetSha256 != measured.sha256) {
      throw FormatException(
        'HTTP rule "${rule.id}" assetSha256 does not match "$bodyFile" '
        'at $path.http[$i].',
      );
    }

    if (!uploadsByDigest.containsKey(measured.sha256)) {
      totalUniqueBytes += measured.byteLength;
      if (totalUniqueBytes > cockpitWorldAssetsTotalMaximumBytes) {
        throw FormatException(
          'Combined world assets exceed $cockpitWorldAssetsTotalMaximumBytes '
          'bytes at $path.http[$i].bodyFile.',
        );
      }
      uploadsByDigest[measured.sha256] = CockpitWorldAssetUpload(
        sha256: measured.sha256,
        file: file,
        contentType: _inferAssetContentType(rule, bodyFile),
        byteLength: measured.byteLength,
        relativePath: bodyFile,
      );
    }

    final json = rule.toJson()..['assetSha256'] = measured.sha256;
    resolvedHttp.add(
      CockpitWorldHttpRule.fromJson(json, path: '$path.http[$i]'),
    );
  }

  final normalized = CockpitWorld(
    schemaVersion: world.schemaVersion,
    world: world.world,
    unmatchedPolicy: world.unmatchedPolicy,
    environment: world.environment,
    http: resolvedHttp,
    ws: world.ws,
    channel: world.channel,
    fixtures: world.fixtures,
    extensions: world.extensions,
  );
  return CockpitDecodedWorldDocument(
    world: normalized,
    assets: uploadsByDigest.values.toList(growable: false),
    sourceRoot: sandbox.workspaceRoot,
    fallbackRoot: fallbackSandbox?.workspaceRoot,
  );
}

File _resolveAssetFile(
  String bodyFile, {
  required CockpitWorkspaceFileSandbox sandbox,
  required CockpitWorkspaceFileSandbox? fallbackSandbox,
}) {
  try {
    return sandbox.resolveFile(
      bodyFile,
      maxBytes: cockpitWorldAssetMaximumBytes,
    );
  } on FileSystemException {
    if (fallbackSandbox == null) rethrow;
    return fallbackSandbox.resolveFile(
      bodyFile,
      maxBytes: cockpitWorldAssetMaximumBytes,
    );
  }
}

Future<({String sha256, int byteLength})> _hashBoundedFile(
  File file, {
  required String relativePath,
  required int maxBytes,
}) async {
  var total = 0;
  final digest = await sha256
      .bind(
        file.openRead().map((chunk) {
          total += chunk.length;
          if (total > maxBytes) {
            throw FormatException(
              'Workspace file "$relativePath" exceeds the limit of $maxBytes bytes.',
            );
          }
          return chunk;
        }),
      )
      .first;
  return (sha256: digest.toString(), byteLength: total);
}

String _inferAssetContentType(CockpitWorldHttpRule rule, String bodyFile) {
  final explicit = rule.headers['content-type'];
  if (explicit != null && explicit.isNotEmpty) {
    return explicit.first;
  }
  return switch (p.extension(bodyFile).toLowerCase()) {
    '.png' => 'image/png',
    '.jpg' || '.jpeg' => 'image/jpeg',
    '.gif' => 'image/gif',
    '.webp' => 'image/webp',
    '.svg' => 'image/svg+xml',
    '.ico' => 'image/x-icon',
    '.json' => 'application/json; charset=utf-8',
    '.txt' || '.log' => 'text/plain; charset=utf-8',
    '.html' || '.htm' => 'text/html; charset=utf-8',
    '.css' => 'text/css; charset=utf-8',
    '.js' || '.mjs' => 'application/javascript; charset=utf-8',
    '.pdf' => 'application/pdf',
    '.woff2' => 'font/woff2',
    '.mp4' => 'video/mp4',
    '.mp3' => 'audio/mpeg',
    '.wasm' => 'application/wasm',
    '.xml' => 'application/xml; charset=utf-8',
    _ => 'application/octet-stream',
  };
}
