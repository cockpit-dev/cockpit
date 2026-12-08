import 'dart:convert';
import 'dart:io';

import 'cockpit_mock_scenario.dart';

/// The mock scenario one launch of the application last had in effect.
///
/// A hot restart keeps the dart defines the application was launched with, so
/// the scenario Cockpit compiled in goes stale as soon as the session applies
/// or clears another. Every change is written here, in the application's
/// temp directory, and read back before `runApp`, so the first request of
/// the new isolate is already answered.
///
/// Reading and writing are synchronous: the application starts from the
/// record before there is an event loop to await on, and a change has to be
/// recorded by the time its caller hears that it succeeded.
final class CockpitMockRestartRecord {
  CockpitMockRestartRecord._(this._file, {required this.exists, this.scenario});

  static const String _filePrefix = 'cockpit-mock-restart-';
  static final RegExp _launchIdPattern = RegExp(r'^[A-Za-z0-9._-]{1,128}$');

  final File _file;

  /// Whether the launch left a record.
  ///
  /// False when it never changed its scenario, and when the record cannot be
  /// read: the scenario the launch was compiled with stands then.
  final bool exists;

  /// The scenario in effect when the isolate last stopped, or null when
  /// nothing was mocked.
  final CockpitMockScenario? scenario;

  /// The record the launch [launchId] keeps in [directory], the application's
  /// temp directory by default.
  ///
  /// Null when there is no launch id, or one that cannot name a file: nothing
  /// outlives the isolate then. Records of other launches are removed on the
  /// way, since nothing reads them again.
  static CockpitMockRestartRecord? open({String? launchId, String? directory}) {
    final id = launchId?.trim() ?? '';
    if (!_launchIdPattern.hasMatch(id)) {
      return null;
    }
    final folder = Directory(directory ?? Directory.systemTemp.path);
    final file = File(_join(folder.path, '$_filePrefix$id.json'));
    CockpitMockScenario? scenario;
    var exists = false;
    _removeStaleRecords(folder, keep: '$_filePrefix$id.json');
    try {
      if (file.existsSync()) {
        scenario = _readScenario(file);
        exists = true;
      }
    } on FileSystemException {
      // Unreadable is as good as absent.
    } on FormatException {
      // A damaged record is not trusted to describe anything.
    }
    return CockpitMockRestartRecord._(file, exists: exists, scenario: scenario);
  }

  /// Keeps [scenario], or null once nothing is mocked, for the next isolate.
  void write(CockpitMockScenario? scenario) {
    final temporary = File('${_file.path}.tmp');
    _file.parent.createSync(recursive: true);
    // Not flushed to disk: the record only has to outlive isolates of the
    // process that wrote it.
    temporary.writeAsStringSync(
      jsonEncode(<String, Object?>{'scenario': scenario?.toJson()}),
    );
    // Renaming over the record keeps it whole: an isolate that stops midway
    // finds the previous record, never half of the new one.
    temporary.renameSync(_file.path);
  }

  static CockpitMockScenario? _readScenario(File file) {
    final json = jsonDecode(file.readAsStringSync());
    if (json is! Map<String, Object?>) {
      throw const FormatException('A mock restart record must be an object.');
    }
    final scenario = json['scenario'];
    if (scenario == null) {
      return null;
    }
    if (scenario is! Map<String, Object?>) {
      throw const FormatException(
        'The scenario of a mock restart record must be an object.',
      );
    }
    return CockpitMockScenario.fromJson(scenario);
  }

  static void _removeStaleRecords(Directory folder, {required String keep}) {
    try {
      for (final entity in folder.listSync()) {
        final name = entity.uri.pathSegments.last;
        if (entity is! File ||
            !name.startsWith(_filePrefix) ||
            name.startsWith(keep)) {
          continue;
        }
        entity.deleteSync();
      }
    } on FileSystemException {
      // Leftovers cost a few bytes; startup must not depend on removing them.
    }
  }

  static String _join(String directory, String name) {
    return directory.endsWith(Platform.pathSeparator)
        ? '$directory$name'
        : '$directory${Platform.pathSeparator}$name';
  }
}
