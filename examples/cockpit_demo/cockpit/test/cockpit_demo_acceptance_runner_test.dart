import 'dart:io';

import 'package:cockpit/cockpit.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../tool/src/cockpit_demo_acceptance_runner.dart';

void main() {
  test('Web acceptance uses the supported development launch mode', () {
    expect(cockpitDemoLaunchModeForPlatform('web'), 'development');
    expect(cockpitDemoLaunchModeForPlatform('linux'), 'automation');
    expect(cockpitDemoLaunchModeForPlatform('android'), 'automation');
  });

  test('iOS semantic coverage depends only on enabled native cases', () {
    expect(
      cockpitDemoIosSemanticDependencies(
        platform: 'ios',
        mixedPlaneSupported: true,
        nativeBlackBoxSupported: true,
      ),
      <String>['mixedPlaneBlackBox', 'nativeBlackBox'],
    );
    expect(
      cockpitDemoIosSemanticDependencies(
        platform: 'ios',
        mixedPlaneSupported: true,
        nativeBlackBoxSupported: false,
      ),
      <String>['mixedPlaneBlackBox'],
    );
    expect(
      cockpitDemoIosSemanticDependencies(
        platform: 'ios',
        mixedPlaneSupported: false,
        nativeBlackBoxSupported: false,
      ),
      isEmpty,
    );
    expect(
      cockpitDemoIosSemanticDependencies(
        platform: 'web',
        mixedPlaneSupported: true,
        nativeBlackBoxSupported: true,
      ),
      isEmpty,
    );
  });

  test('Acceptance CLI allows three minutes for target discovery', () async {
    final root = _cockpitRoot();
    final result = await Process.run('dart', const <String>[
      'run',
      'tool/verify.dart',
      '--help',
    ], workingDirectory: root);

    expect(result.exitCode, 0);
    expect(
      result.stdout,
      contains('--discovery-timeout-seconds    (defaults to "180")'),
    );
    expect(result.stdout, contains('--require-recording'));
    expect(result.stdout, contains('--require-native-locator'));
    expect(result.stdout, contains('--wda-url'));
  });

  test(
    'release acceptance compiles the complete Flutter command surface',
    () async {
      final root = _cockpitRoot();
      final suiteFile = File(
        p.join(root, 'e2e', 'suites', 'regression.suite.yaml'),
      );
      final compiler = const CockpitTestDocumentCompiler();
      final compiledSuite = compiler
          .compile(await suiteFile.readAsString())
          .requireSuite();
      final suite = compiledSuite.suite;

      expect(suite.fixtures, hasLength(2));
      expect(suite.matrix.axes['variant'], <Object?>['primary', 'alternate']);
      expect(
        suite.cases.map((entry) => entry.id),
        containsAll(const <String>{
          'taskEditorValidation',
          'settingsNavigation',
          'visualRegression',
          'commandGestureCoverage',
          'commandSemanticCoverage',
          'mixedPlaneBlackBox',
          'locationTravel',
          'matrixEvidence',
          'worldSyncHealth',
          'nativeBlackBox',
          'recordingLifecycle',
        }),
      );

      final referencedSources = <CockpitTestSuiteFileCaseSource>[
        for (final entry in suite.cases)
          if (entry.source case final CockpitTestSuiteFileCaseSource source)
            source,
        for (final fixture
            in suite.fixtures) ...<CockpitTestSuiteFileCaseSource>[
          if (fixture.setup case final CockpitTestSuiteFileCaseSource source)
            source,
          if (fixture.teardown case final CockpitTestSuiteFileCaseSource source)
            source,
        ],
      ];
      for (final source in referencedSources) {
        final file = File(p.normalize(p.join(root, source.relativePath)));
        expect(p.isWithin(root, file.path), isTrue);
        final compiled = compiler
            .compile(await file.readAsString())
            .requireCase();
        expect(compiled.testCase.id, source.caseId);
      }

      final actionTypes = <String>{};
      await for (final entity in Directory(
        p.join(root, 'e2e'),
      ).list(recursive: true, followLinks: false)) {
        if (entity is! File ||
            !const <String>{
              '.yaml',
              '.yml',
            }.contains(p.extension(entity.path))) {
          continue;
        }
        final compiled = compiler.compile(await entity.readAsString());
        expect(
          compiled.isSuccess,
          isTrue,
          reason:
              '${p.relative(entity.path, from: root)}: '
              '${compiled.diagnostics.map((item) => item.message).join('; ')}',
        );
        _collectActionTypes(
          compiled.requireCompiled().document.toJson(),
          actionTypes,
        );
      }
      expect(
        actionTypes,
        containsAll(CockpitTestActionKind.values.map((action) => action.name)),
      );
    },
  );

  test(
    'world HTTP transport check fails loudly on native platforms when missing or incomplete',
    () {
      expect(
        cockpitDemoWorldHttpSupported(const <String, Object?>{
          'worldTransports': <Object?>['http', 'ws'],
        }, platform: 'macos'),
        isTrue,
      );
      expect(
        cockpitDemoWorldHttpSupported(
          const <String, Object?>{},
          platform: 'web',
        ),
        isFalse,
      );
      for (final platform in const <String>[
        'android',
        'ios',
        'linux',
        'macos',
        'windows',
      ]) {
        expect(
          () => cockpitDemoWorldHttpSupported(
            const <String, Object?>{},
            platform: platform,
          ),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              contains('worldTransports=null'),
            ),
          ),
          reason: platform,
        );
        expect(
          () => cockpitDemoWorldHttpSupported(const <String, Object?>{
            'worldTransports': <Object?>['ws'],
          }, platform: platform),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              contains('worldTransports=[ws]'),
            ),
          ),
          reason: platform,
        );
      }
    },
  );

  test(
    'acceptance report verification requires showcaseV5Coverage, showcaseV5Web, and customControlsSelector2',
    () async {
      final root = _cockpitRoot();
      final suiteFile = File(
        p.join(root, 'e2e', 'suites', 'regression.suite.yaml'),
      );
      final suite = const CockpitTestDocumentCompiler()
          .compile(await suiteFile.readAsString())
          .requireSuite()
          .suite;
      final now = DateTime.utc(2027, 1, 1);
      final baseEntries = <String, (int, CockpitRunOutcome)>{
        'taskEditorValidation': (1, CockpitRunOutcome.passed),
        'settingsNavigation': (1, CockpitRunOutcome.passed),
        'visualRegression': (1, CockpitRunOutcome.passed),
        'commandGestureCoverage': (1, CockpitRunOutcome.passed),
        'commandSemanticCoverage': (1, CockpitRunOutcome.passed),
        'mixedPlaneBlackBox': (1, CockpitRunOutcome.passed),
        'locationTravel': (1, CockpitRunOutcome.skipped),
        'matrixEvidence': (2, CockpitRunOutcome.passed),
        'worldSyncHealth': (1, CockpitRunOutcome.passed),
        'nativeBlackBox': (1, CockpitRunOutcome.skipped),
        'recordingLifecycle': (1, CockpitRunOutcome.skipped),
        'showcaseV5Coverage': (1, CockpitRunOutcome.passed),
        'showcaseV5Web': (1, CockpitRunOutcome.passed),
        'customControlsSelector2': (1, CockpitRunOutcome.passed),
      };
      CockpitTestSuiteReport buildReport(
        Map<String, (int, CockpitRunOutcome)> entries,
      ) {
        final caseDefs = <String, CockpitTestCase>{
          for (final entry in suite.cases)
            if (entry.source case final CockpitTestSuiteFileCaseSource source)
              entry.id: const CockpitTestDocumentCompiler()
                  .compile(
                    File(
                      p.normalize(p.join(root, source.relativePath)),
                    ).readAsStringSync(),
                  )
                  .requireCase()
                  .testCase,
        };
        final cases = <CockpitTestCaseReport>[];
        for (final entry in entries.entries) {
          final caseDef = caseDefs[entry.key]!;
          for (var i = 0; i < entry.value.$1; i += 1) {
            cases.add(
              CockpitTestCaseReport(
                entryId: entry.key,
                caseId: caseDef.id,
                definition: caseDef,
                sourceSha256: 'a' * 64,
                targetId: 'target-1',
                matrix: entry.key == 'matrixEvidence'
                    ? <String, Object?>{
                        'variant': i == 0 ? 'primary' : 'alternate',
                      }
                    : const <String, Object?>{},
                outcome: entry.value.$2,
                stability: CockpitRunStability.stable,
                attempts: entry.value.$2 == CockpitRunOutcome.passed
                    ? <CockpitTestAttemptReport>[
                        CockpitTestAttemptReport(
                          attemptId: 'att-${entry.key}-$i',
                          number: 1,
                          outcome: CockpitRunOutcome.passed,
                          startedAt: now,
                          finishedAt: now,
                          durationMs: 10,
                          targetId: 'target-1',
                        ),
                      ]
                    : const <CockpitTestAttemptReport>[],
              ),
            );
          }
        }
        return CockpitTestSuiteReport(
          projectId: 'proj-1',
          workspaceId: 'ws-1',
          runId: 'run-1',
          suiteId: suite.id,
          definition: suite,
          sourceSha256: 'b' * 64,
          execution: suite.execution,
          reportPolicy: suite.report,
          matrixAxes: suite.matrix.axes,
          outcome: CockpitRunOutcome.passed,
          stability: CockpitRunStability.stable,
          complete: true,
          startedAt: now,
          finishedAt: now,
          durationMs: 100,
          cases: cases,
        );
      }

      cockpitDemoVerifyAcceptanceReport(
        buildReport(baseEntries),
        suite,
        recordingSupported: false,
        visualRegressionSupported: true,
        locationTravelSupported: false,
        nativeBlackBoxSupported: false,
        worldHttpSupported: true,
        platform: 'macos',
      );

      for (final key in const <String>[
        'showcaseV5Coverage',
        'showcaseV5Web',
        'customControlsSelector2',
      ]) {
        final skipped = Map<String, (int, CockpitRunOutcome)>.of(baseEntries)
          ..[key] = (1, CockpitRunOutcome.skipped);
        expect(
          () => cockpitDemoVerifyAcceptanceReport(
            buildReport(skipped),
            suite,
            recordingSupported: false,
            visualRegressionSupported: true,
            locationTravelSupported: false,
            nativeBlackBoxSupported: false,
            worldHttpSupported: true,
            platform: 'macos',
          ),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              contains(key),
            ),
          ),
          reason: key,
        );
      }
    },
  );
}

String _cockpitRoot() {
  final current = Directory.current.absolute.path;
  final nested = p.join(current, 'cockpit');
  return File(p.join(nested, 'tool', 'verify.dart')).existsSync()
      ? nested
      : current;
}

void _collectActionTypes(Object? value, Set<String> actionTypes) {
  if (value is Map<Object?, Object?>) {
    final action = value['action'];
    if (action is Map<Object?, Object?> && action['type'] is String) {
      actionTypes.add(action['type']! as String);
    }
    for (final child in value.values) {
      _collectActionTypes(child, actionTypes);
    }
  } else if (value is List<Object?>) {
    for (final child in value) {
      _collectActionTypes(child, actionTypes);
    }
  }
}
