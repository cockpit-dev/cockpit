import 'dart:convert';
import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:flutter_cockpit/src/mock/cockpit_mock_restart_record.dart';
import 'package:test/test.dart';

const _scenario = CockpitMockScenario(
  name: 'relay-degraded',
  http: [CockpitMockHttpRule(id: 'health', path: '/sync/health', status: 503)],
);

void main() {
  late Directory directory;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('cockpit-record-');
  });

  tearDown(() {
    directory.deleteSync(recursive: true);
  });

  CockpitMockRestartRecord open([String launchId = 'launch-1']) =>
      CockpitMockRestartRecord.open(
        launchId: launchId,
        directory: directory.path,
      )!;

  File file(String launchId) =>
      File('${directory.path}/cockpit-mock-restart-$launchId.json');

  test('a record needs a launch id that can name a file', () {
    for (final launchId in <String?>[
      null,
      '',
      '  ',
      '../escape',
      'a/b',
      'a\\b',
    ]) {
      expect(CockpitMockRestartRecord.open(launchId: launchId), isNull);
    }
    expect(open('d-1.2_3').exists, isFalse);
  });

  test('keeps a scenario, and a clear, for the next isolate', () {
    expect(open().exists, isFalse);

    open().write(_scenario);
    final recorded = open();
    expect(recorded.exists, isTrue);
    expect(recorded.scenario, _scenario);

    recorded.write(null);
    final cleared = open();
    expect(cleared.exists, isTrue);
    expect(cleared.scenario, isNull);
    expect(jsonDecode(file('launch-1').readAsStringSync()), {'scenario': null});
    expect(File('${file('launch-1').path}.tmp').existsSync(), isFalse);
  });

  test('creates the directory it is asked to keep the record in', () {
    CockpitMockRestartRecord.open(
      launchId: 'launch-1',
      directory: '${directory.path}/nested/records',
    )!.write(_scenario);

    expect(
      File(
        '${directory.path}/nested/records/cockpit-mock-restart-launch-1.json',
      ).existsSync(),
      isTrue,
    );
  });

  test('a damaged record reads as absent', () {
    for (final content in <String>[
      '{not json',
      '[]',
      '{"scenario": "not-an-object"}',
      '{"scenario": {"scenario": "broken", "http": [{"id": "x", "status": 700}]}}',
    ]) {
      file('launch-1').writeAsStringSync(content);
      final record = open();
      expect(record.exists, isFalse, reason: content);
      expect(record.scenario, isNull, reason: content);
    }
  });

  test('records of other launches are removed on the way', () {
    File(
      '${directory.path}/cockpit-mock-restart-old.json',
    ).writeAsStringSync('{');
    File(
      '${directory.path}/cockpit-mock-restart-old.json.tmp',
    ).writeAsStringSync('{');
    final unrelated = File('${directory.path}/notes.txt')
      ..writeAsStringSync('keep');

    List<String> entries() =>
        directory.listSync().map((entity) => entity.path).toList()..sort();

    final record = open();
    expect(entries(), unorderedEquals([unrelated.path]));

    record.write(_scenario);
    expect(entries(), unorderedEquals([unrelated.path, file('launch-1').path]));
  });

  test('a write that cannot happen fails instead of pretending', () {
    final blocker = File('${directory.path}/blocker')..writeAsStringSync('');
    final record = CockpitMockRestartRecord.open(
      launchId: 'launch-1',
      directory: blocker.path,
    )!;

    expect(record.exists, isFalse);
    expect(() => record.write(_scenario), throwsA(isA<FileSystemException>()));
  });
}
