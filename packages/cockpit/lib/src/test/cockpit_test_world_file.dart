import '../foundation/cockpit_world_document.dart';

/// Reads the `cockpit.world/v1` file a `world` step names, as a path relative
/// to the workspace root.
///
/// Throws [CockpitTestWorldFileException] when the file cannot be read.
typedef CockpitTestWorldFileReader = String Function(String file);

/// Decodes a `world` step document (either from a workspace-relative [file] or
/// an inline declaration) and resolves referenced `bodyFile` binary assets.
typedef CockpitTestWorldAssetResolver =
    Future<CockpitDecodedWorldDocument> Function(
      String? file,
      CockpitDecodedWorldDocument document,
    );

/// Reports why a `world` step file cannot be read or validated.
final class CockpitTestWorldFileException implements Exception {
  const CockpitTestWorldFileException(this.message);

  final String message;

  @override
  String toString() => 'CockpitTestWorldFileException: $message';
}
