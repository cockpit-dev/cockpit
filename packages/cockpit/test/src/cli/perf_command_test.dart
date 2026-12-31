import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:cockpit/src/cli/cockpit_cli_runtime.dart';
import 'package:cockpit/src/cli/cockpit_command_runner.dart';
import 'package:cockpit/src/cli/commands/perf_command.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tempDir;
  late StringBuffer stdout;
  late StringBuffer stderr;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('cockpit-perf-cli-');
    stdout = StringBuffer();
    stderr = StringBuffer();
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });
  });

  CommandRunner<int> runner() =>
      CommandRunner<int>('cockpit', 'Test')..addCommand(
        CockpitPerfCommand(
          CockpitCliRuntime(
            workingDirectory: tempDir.path,
            stdoutSink: stdout,
            stderrSink: stderr,
          ),
        ),
      );

  Future<File> writeJson(String name, Map<String, Object?> payload) async {
    final file = File(p.join(tempDir.path, name));
    await file.writeAsString(jsonEncode(payload));
    return file;
  }

  test(
    'perf compare exits 0 on pass and writes json/lon/html artifacts',
    () async {
      await writeJson(
        'base.json',
        _sampleReport('macos', p90Us: 6000, p99Us: 8000, jank: 0),
      );
      await writeJson(
        'cur.json',
        _sampleReport('macos', p90Us: 6200, p99Us: 8200, jank: 1),
      );
      await File(p.join(tempDir.path, 'budget.yaml')).writeAsString('''
maxP95FrameMs: 12
maxP99FrameMs: 15
maxJankRatio: 0.05
maxP95RegressionRatio: 0.1
''');

      final exitCode = await runner().run(<String>[
        'perf',
        'compare',
        '--baseline',
        'base.json',
        '--current',
        'cur.json',
        '--budget',
        'budget.yaml',
        '--out',
        'out',
        '--format',
        'json',
      ]);

      expect(exitCode, cockpitSuccessExitCode);
      final diffJson = File(p.join(tempDir.path, 'out', 'perf-diff.json'));
      final diffLon = File(p.join(tempDir.path, 'out', 'perf-diff.lon'));
      final trendHtml = File(p.join(tempDir.path, 'out', 'perf-trend.html'));
      expect(diffJson.existsSync(), isTrue);
      expect(diffLon.existsSync(), isTrue);
      expect(trendHtml.existsSync(), isTrue);
      expect(jsonDecode(diffJson.readAsStringSync())['passed'], isTrue);
      expect(trendHtml.readAsStringSync(), contains('PASS'));
    },
  );

  test('perf compare exits 1 on budget or regression violation', () async {
    await writeJson(
      'base.json',
      _sampleReport('linux', p90Us: 6000, p99Us: 8000, jank: 0),
    );
    await writeJson(
      'cur.json',
      _sampleReport('linux', p90Us: 18000, p99Us: 24000, jank: 15),
    );
    await File(p.join(tempDir.path, 'budget.yaml')).writeAsString('''
maxP95FrameMs: 16.67
maxJankRatio: 0.05
''');

    final exitCode = await runner().run(<String>[
      'perf',
      'compare',
      '--baseline',
      'base.json',
      '--current',
      'cur.json',
      '--budget',
      'budget.yaml',
      '--out',
      'out',
      '--format',
      'json',
    ]);

    expect(exitCode, 1);
    final decoded = jsonDecode(stdout.toString()) as Map<String, Object?>;
    expect(decoded['passed'], isFalse);
    expect(decoded['violations'], isNotEmpty);
    expect(
      File(p.join(tempDir.path, 'out', 'perf-diff.json')).existsSync(),
      isTrue,
    );
  });

  test(
    'perf compare returns 66 for missing files and 65 for invalid input',
    () async {
      final missingExit = await runner().run(<String>[
        'perf',
        'compare',
        '--baseline',
        'nope.json',
        '--current',
        'cur.json',
        '--format',
        'json',
      ]);
      expect(missingExit, cockpitNoInputExitCode);

      await File(p.join(tempDir.path, 'bad.json')).writeAsString('not-valid');
      await writeJson(
        'cur.json',
        _sampleReport('macos', p90Us: 6000, p99Us: 8000, jank: 0),
      );
      final invalidExit = await runner().run(<String>[
        'perf',
        'compare',
        '--baseline',
        'bad.json',
        '--current',
        'cur.json',
        '--format',
        'json',
      ]);
      expect(invalidExit, cockpitDataExitCode);
    },
  );

  test(
    'perf merge supports comma-separated --inputs and repeatable --input',
    () async {
      await writeJson(
        'a.json',
        _sampleReport('macos', p90Us: 6000, p99Us: 8000, jank: 1),
      );
      await writeJson(
        'b.json',
        _sampleReport('linux', p90Us: 9000, p99Us: 12000, jank: 2),
      );
      await writeJson(
        'c.json',
        _sampleReport('android', p90Us: 11000, p99Us: 14000, jank: 3),
      );

      final exitCode = await runner().run(<String>[
        'perf',
        'merge',
        '--inputs',
        'a.json,b.json',
        '--input',
        'c.json',
        '--out',
        'merged.json',
        '--format',
        'json',
      ]);

      expect(exitCode, cockpitSuccessExitCode);
      final merged =
          jsonDecode(
                File(p.join(tempDir.path, 'merged.json')).readAsStringSync(),
              )
              as Map<String, Object?>;
      expect(merged['profileCount'], 3);
      expect(merged['platforms'], const <String>['android', 'linux', 'macos']);
    },
  );

  test(
    'CockpitCommandRunner exposes perf and stage 3 dev inspection commands',
    () {
      final cli = CockpitCommandRunner();
      expect(cli.commands, contains('perf'));
      expect(
        cli.commands['perf']!.subcommands.keys,
        containsAll(const <String>['compare', 'merge']),
      );
      expect(
        cli.commands['dev']!.subcommands.keys,
        containsAll(const <String>[
          'inspect-style',
          'routes',
          'goto',
          'actions',
        ]),
      );
    },
  );

  test(
    'perf compare exits 1 when canonical startup.firstMs exceeds budget',
    () async {
      await writeJson(
        'base.json',
        _sampleReport('macos', p90Us: 6000, p99Us: 8000, jank: 0)
          ..['startup'] = const <String, Object?>{
            'appMs': 10,
            'firstMs': 180,
            'readyMs': 240,
          },
      );
      await writeJson(
        'cur.json',
        _sampleReport('macos', p90Us: 6000, p99Us: 8000, jank: 0)
          ..['startup'] = const <String, Object?>{
            'appMs': 12,
            'firstMs': 420,
            'readyMs': 510,
          },
      );
      await File(p.join(tempDir.path, 'budget.yaml')).writeAsString('''
maxColdStartFirstFrameMs: 400
maxColdStartRegressionRatio: 0.2
''');

      final exitCode = await runner().run(<String>[
        'perf',
        'compare',
        '--baseline',
        'base.json',
        '--current',
        'cur.json',
        '--budget',
        'budget.yaml',
        '--format',
        'json',
      ]);

      expect(exitCode, 1);
      final decoded = jsonDecode(stdout.toString()) as Map<String, Object?>;
      expect(decoded['passed'], isFalse);
      final violations = (decoded['violations']! as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(
        violations.map((v) => '${v['metric']}:${v['rule']}'),
        containsAll(const <String>[
          'coldStartFirstFrameMs:absolute',
          'coldStartFirstFrameMs:regression',
        ]),
      );
    },
  );
}

Map<String, Object?> _sampleReport(
  String platform, {
  required int p90Us,
  required int p99Us,
  required int jank,
}) => <String, Object?>{
  'schema': 'cockpit.performance/v2',
  'started': '2026-12-30T00:00:00.000Z',
  'finished': '2026-12-30T00:00:01.000Z',
  'durationUs': 1000000,
  'durationMs': 1000,
  'platform': platform,
  'build': 'profile',
  'mode': 'profile',
  'summary': <String, Object?>{
    'frames': 100,
    'jank': jank,
    'build': <String, Object?>{
      'n': 100,
      'bud': 8333,
      'avg': 4000,
      'p50': 4000,
      'p90': p90Us,
      'p99': p99Us,
      'max': p99Us,
      'miss': jank,
    },
    'raster': <String, Object?>{
      'n': 100,
      'bud': 8333,
      'avg': 4000,
      'p50': 4000,
      'p90': p90Us,
      'p99': p99Us,
      'max': p99Us,
      'miss': jank,
    },
    'vsync': <String, Object?>{
      'n': 100,
      'bud': 8333,
      'avg': 0,
      'p50': 0,
      'p90': 0,
      'p99': 0,
      'max': 0,
      'miss': 0,
    },
    'total': <String, Object?>{
      'n': 100,
      'bud': 8333,
      'avg': 4000,
      'p50': 4000,
      'p90': p90Us,
      'p99': p99Us,
      'max': p99Us,
      'miss': jank,
    },
    'layerCache': const <String, Object?>{'count': 0, 'bytes': 0},
    'pictureCache': const <String, Object?>{'count': 0, 'bytes': 0},
  },
  'devtools': <String, Object?>{
    'source': 'display',
    'state': 'available',
    'display': const <String, Object?>{'hz': 120.0, 'bud': 8333},
  },
};
