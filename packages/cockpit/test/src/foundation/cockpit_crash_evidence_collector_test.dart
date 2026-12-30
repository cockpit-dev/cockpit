import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/foundation/cockpit_crash_evidence_collector.dart';
import 'package:cockpit/src/infrastructure/cockpit_file_system.dart';
import 'package:file/memory.dart';
import 'package:test/test.dart';

void main() {
  test(
    'collectProcessCrash ignores exitCode 0 and summarizes fatal signals',
    () {
      const collector = CockpitCrashEvidenceCollector(maxExcerptBytes: 32);
      expect(
        collector.collectProcessCrash(exitCode: 0, processName: 'app'),
        isNull,
      );
      final crash = collector.collectProcessCrash(
        exitCode: 139,
        processName: 'flutter_tester',
        stderrOutput: 'prefix line\n${'x' * 64}\nfinal crash line',
      )!;
      expect(crash.source, 'process');
      expect(crash.kind, 'processCrash');
      expect(crash.exitCode, 139);
      expect(crash.summary, contains('SIGSEGV'));
      expect(crash.summary, contains('[truncated]'));
      expect(crash.summary, contains('final crash line'));
    },
  );

  test(
    'collectPlatformCrashSummaries reads macOS/iOS .ips and .crash files',
    () async {
      final memory = MemoryFileSystem();
      final fs = LocalCockpitFileSystem(fileSystem: memory);
      final dir = memory.directory('/reports')..createSync(recursive: true);
      final ipsContent =
          '${jsonEncode(<String, Object?>{'app_name': 'Demo'})}\n'
          '${jsonEncode(<String, Object?>{
            'procName': 'DemoApp',
            'exception': <String, Object?>{'type': 'EXC_BAD_ACCESS', 'signal': 'SIGSEGV'},
            'termination': <String, Object?>{'indicator': 'Segmentation fault'},
            'faultingThread': 0,
          })}';
      memory
          .file('${dir.path}/DemoApp-2026-12-30.ips')
          .writeAsStringSync(ipsContent);
      memory
          .file('${dir.path}/OtherApp-2026-12-30.crash')
          .writeAsStringSync('Process: OtherApp\nException Type: EXC_CRASH');
      final collector = CockpitCrashEvidenceCollector(fileSystem: fs);
      final summaries = await collector.collectPlatformCrashSummaries(
        platform: 'macos',
        appIdentifier: 'DemoApp',
        searchDirectories: <String>[dir.path, '/missing'],
      );
      expect(summaries, hasLength(1));
      expect(summaries.single.source, 'macos.diagnosticReports');
      expect(summaries.single.summary, contains('process: DemoApp'));
      expect(summaries.single.summary, contains('SIGSEGV'));
      expect(summaries.single.summary, contains('faultingThread: 0'));
    },
  );

  test(
    'collectPlatformCrashSummaries queries Android dropbox via command runner',
    () async {
      final calls = <List<String>>[];
      final collector = CockpitCrashEvidenceCollector(
        runCommand: (executable, arguments) async {
          expect(executable, 'adb');
          calls.add(arguments);
          final tag = arguments.last;
          if (tag == 'data_app_crash') {
            return ProcessResult(
              1,
              0,
              'Process: com.example.demo\njava.lang.NullPointerException: boom',
              '',
            );
          }
          if (tag == 'data_app_anr') {
            return ProcessResult(2, 0, '(No entries found)', '');
          }
          return ProcessResult(3, 1, '', 'permission denied');
        },
      );
      final summaries = await collector.collectPlatformCrashSummaries(
        platform: 'android',
        deviceId: 'emulator-5554',
        appIdentifier: 'com.example.demo',
      );
      expect(calls, hasLength(3));
      expect(calls.first.take(2), const <String>['-s', 'emulator-5554']);
      expect(summaries, hasLength(1));
      expect(summaries.single.source, 'android.dropbox');
      expect(summaries.single.kind, 'nativeCrash');
      expect(summaries.single.summary, contains('NullPointerException'));
    },
  );
}
