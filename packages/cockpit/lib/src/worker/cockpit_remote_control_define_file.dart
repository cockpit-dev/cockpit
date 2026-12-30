import 'dart:io';

import 'package:path/path.dart' as p;

import '../application/cockpit_app_temp_store.dart';
import '../session/cockpit_remote_auth_dart_define_file.dart';

/// Holds the launch dart-defines that must not appear on process argv (the
/// remote session auth token). World declarations are pushed over HTTP during
/// bootstrap rather than embedded in `--dart-define-from-file`.
final class CockpitRemoteControlDefineFile {
  const CockpitRemoteControlDefineFile(this._appTempStore);

  static const String fileName = 'remote-control-defines.json';

  final CockpitAppTempStore _appTempStore;

  /// Writes the defines of the launch [developmentSessionId].
  ///
  /// Null when there is nothing to carry.
  Future<String?> write(
    String developmentSessionId,
    Map<String, String> defines,
  ) => defines.isEmpty
      ? Future<String?>.value()
      : _appTempStore.writePrivateJson(
          developmentSessionId,
          fileName: fileName,
          value: defines,
        );

  /// Returns the define file for [developmentSessionId], recreating it with
  /// [authToken] alone when it is missing.
  Future<String?> ofLaunch(
    String developmentSessionId, {
    required String authToken,
  }) async {
    final path = p.join(_appTempStore.root, developmentSessionId, fileName);
    if (await File(path).exists()) return path;
    if (authToken.isEmpty) return null;
    return write(developmentSessionId, <String, String>{
      cockpitRemoteAuthDartDefineName: authToken,
    });
  }
}
