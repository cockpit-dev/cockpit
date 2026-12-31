// ignore_for_file: deprecated_member_use

import '../model/cockpit_environment.dart';
import 'cockpit_runtime_environment_version_web.dart'
    if (dart.library.io) 'cockpit_runtime_environment_version_io.dart';

const String _flutterCockpitFlutterVersionFromEnvironment =
    String.fromEnvironment('FLUTTER_COCKPIT_FLUTTER_VERSION');

CockpitEnvironment? resolveCockpitRuntimeEnvironment({
  required String platform,
  String? configuredFlutterVersion,
  String? runtimeVersion,
  String? Function()? runtimeVersionReader,
}) {
  final flutterVersion =
      _normalizeVersion(configuredFlutterVersion) ??
      _normalizeVersion(_flutterCockpitFlutterVersionFromEnvironment);
  final resolvedRuntimeVersion =
      runtimeVersion ?? _readRuntimeVersionFrom(runtimeVersionReader);
  final dartVersion = _parseDartVersion(resolvedRuntimeVersion ?? '');
  if (flutterVersion == null || dartVersion == null) {
    return null;
  }

  return CockpitEnvironment(
    platform: platform,
    flutterVersion: flutterVersion,
    dartVersion: dartVersion,
  );
}

String? _readRuntimeVersion() => readCockpitRuntimeVersion();

String? _readRuntimeVersionFrom(String? Function()? reader) {
  final effectiveReader = reader ?? _readRuntimeVersion;
  try {
    return effectiveReader();
  } on UnsupportedError {
    return null;
  }
}

String? _normalizeVersion(String? value) {
  if (value == null) {
    return null;
  }

  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

String? _parseDartVersion(String runtimeVersion) {
  final match = RegExp(r'^(\d+\.\d+\.\d+)').firstMatch(runtimeVersion.trim());
  return match?.group(1);
}
