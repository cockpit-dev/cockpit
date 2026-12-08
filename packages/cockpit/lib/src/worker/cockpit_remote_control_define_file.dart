import 'dart:io';

import 'package:path/path.dart' as p;

import '../application/cockpit_app_temp_store.dart';
import '../session/cockpit_remote_auth_dart_define_file.dart';

/// The file a launch hands the application the dart defines that must not
/// travel on a command line: the auth token, and the mock scenario declared
/// for the target the application starts for.
///
/// The file lives in the launch's private temp directory, so it is gone with
/// the launch. Reading it back is what lets a recompile of the same launch
/// keep its defines.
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

  /// The file the launch of [developmentSessionId] was given.
  ///
  /// A recovered session reads it again. When the file is gone it is written
  /// with [authToken] alone: the application keeps the scenario it started
  /// with for its next isolates itself, so a recovered launch does not need
  /// it here.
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
