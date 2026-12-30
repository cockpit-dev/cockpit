import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:cockpit/src/cli/cockpit_cli_runtime.dart';
import 'package:cockpit/src/cli/commands/doctor_command.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('cockpit_doctor_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Future<int> runDoctor(
    List<String> args, {
    required StringBuffer stdout,
    List<CockpitDoctorProbe>? probes,
    CockpitDoctorProcessRunner? processRunner,
    Map<String, String>? environment,
    bool isMacOS = false,
  }) async {
    final runtime = CockpitCliRuntime(
      workingDirectory: tempDir.path,
      stdoutSink: stdout,
      stderrSink: StringBuffer(),
    );
    final runner = CommandRunner<int>('cockpit', 'test')
      ..addCommand(
        cockpitDoctorCommand(
          runtime,
          probes: probes,
          processRunner: processRunner,
          environment: environment,
          isMacOS: isMacOS,
          isWindows: false,
        ),
      );
    return await runner.run(args) ?? 0;
  }

  test(
    'returns 0 when required checks pass even with optional warnings',
    () async {
      final stdout = StringBuffer();
      final exitCode = await runDoctor(
        const <String>['doctor', '--format', 'json', '--view', 'full'],
        stdout: stdout,
        probes: <CockpitDoctorProbe>[
          (_) async => CockpitDoctorCheck(
            id: 'dart_sdk',
            name: 'Dart SDK',
            status: CockpitDoctorStatus.ok,
            required: true,
            message: 'Dart 3.8.0',
          ),
          (_) async => CockpitDoctorCheck(
            id: 'cli_mcp_readiness',
            name: 'CLI & MCP',
            status: CockpitDoctorStatus.warning,
            required: false,
            message: 'cockpit_mcp missing',
            remediation: 'dart pub global activate cockpit',
          ),
        ],
      );

      expect(exitCode, cockpitSuccessExitCode);
      final payload = jsonDecode(stdout.toString()) as Map<String, Object?>;
      expect(payload['healthy'], isTrue);
      expect(payload['summary'], <String, int>{
        'total': 2,
        'passed': 1,
        'warnings': 1,
        'errors': 0,
        'skipped': 0,
      });
    },
  );

  test('returns non-zero when a required check fails', () async {
    final stdout = StringBuffer();
    final exitCode = await runDoctor(
      const <String>['doctor', '--format', 'json', '--view', 'full'],
      stdout: stdout,
      probes: <CockpitDoctorProbe>[
        (_) async => CockpitDoctorCheck(
          id: 'flutter_sdk',
          name: 'Flutter SDK',
          status: CockpitDoctorStatus.error,
          required: true,
          message: 'flutter not found',
          remediation: 'Install Flutter >=3.32.0',
        ),
      ],
    );

    expect(exitCode, isNot(cockpitSuccessExitCode));
    final payload = jsonDecode(stdout.toString()) as Map<String, Object?>;
    expect(payload['healthy'], isFalse);
  });

  test(
    'default probes detect lib/ flutter_cockpit leak and invalid cockpit.yaml',
    () async {
      File(
        p.join(tempDir.path, 'cockpit.yaml'),
      ).writeAsStringSync('schemaVersion: bad\n');
      File(p.join(tempDir.path, 'lib', 'leaked.dart'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          "import 'package:flutter_cockpit/flutter_cockpit.dart';\n",
        );

      final stdout = StringBuffer();
      final exitCode = await runDoctor(
        const <String>['doctor', '--format', 'json', '--view', 'full'],
        stdout: stdout,
        environment: <String, String>{
          'HOME': tempDir.path,
          'XDG_STATE_HOME': p.join(tempDir.path, 'state'),
          'ANDROID_HOME': p.join(tempDir.path, 'android'),
        },
        isMacOS: true,
        processRunner: (executable, arguments, {environment}) async {
          final base = p.basename(executable);
          if (base == 'dart' || base == 'flutter') {
            return ProcessResult(0, 0, '$base 3.9.0\n', '');
          }
          return ProcessResult(0, 1, '', 'missing');
        },
      );

      expect(exitCode, isNot(cockpitSuccessExitCode));
      final payload = jsonDecode(stdout.toString()) as Map<String, Object?>;
      final checks = (payload['checks']! as List<Object?>)
          .cast<Map<String, Object?>>();
      final byId = <String, Map<String, Object?>>{
        for (final check in checks) check['id']! as String: check,
      };
      expect(byId['dart_sdk']!['status'], 'ok');
      expect(byId['flutter_sdk']!['status'], 'ok');
      expect(byId['platform_tools']!['status'], 'warning');
      expect(byId['isolated_shell']!['status'], 'error');
      expect(byId['isolated_shell']!['remediation'], isNotNull);
      expect(byId['project_config']!['status'], 'error');
      expect(byId['daemon']!['status'], 'ok');
      expect(byId['cli_mcp_readiness']!['status'], 'warning');
    },
  );
}
