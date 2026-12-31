import 'package:cockpit/src/suite/cockpit_suite_report_renderer.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:test/test.dart';

void main() {
  test(
    'renders zero-CDN interactive 4-mode HTML visual diff viewer with diffRegions overlays',
    () {
      final now = DateTime.utc(2026, 12, 30, 12, 0);
      final testCase = CockpitTestCase(
        id: 'homeVisual',
        target: CockpitTestTargetRequirements(
          platform: 'android',
          targetKind: 'flutterApp',
          plane: CockpitTestPlane.semantic,
        ),
        steps: <CockpitTestStepTemplate>[
          CockpitTestStepTemplate(
            stepId: 'checkHome',
            operation: CockpitTestActionOperationTemplate(
              CockpitTestActionTemplate(
                kind: CockpitTestActionKind.waitForUiIdle,
              ),
            ),
          ),
        ],
      );
      final suite = CockpitTestSuite(
        id: 'visualSuite',
        cases: <CockpitTestSuiteEntry>[
          CockpitTestSuiteEntry(
            id: 'home',
            source: CockpitTestSuiteInlineCaseSource(testCase: testCase),
          ),
        ],
      );
      final report = CockpitTestSuiteReport(
        projectId: 'proj_1',
        workspaceId: 'ws_1',
        runId: 'run_visual',
        suiteId: suite.id,
        definition: suite,
        sourceSha256: 'a' * 64,
        outcome: CockpitRunOutcome.failed,
        stability: CockpitRunStability.stable,
        startedAt: now,
        finishedAt: now,
        durationMs: 120,
        execution: suite.execution,
        reportPolicy: suite.report,
        cases: <CockpitTestCaseReport>[
          CockpitTestCaseReport(
            entryId: 'home',
            caseId: 'homeVisual',
            definition: testCase,
            sourceSha256: 'b' * 64,
            outcome: CockpitRunOutcome.failed,
            stability: CockpitRunStability.stable,
            targetId: 'android_1',
            attempts: <CockpitTestAttemptReport>[
              CockpitTestAttemptReport(
                attemptId: 'at_1',
                number: 1,
                outcome: CockpitRunOutcome.failed,
                startedAt: now,
                finishedAt: now,
                durationMs: 120,
                targetId: 'android_1',
                failure: CockpitFailure(
                  primary: CockpitApiError(
                    code: CockpitErrorCode.assertionFailed,
                    category: CockpitErrorCategory.assertion,
                    message: 'Visual mismatch',
                    retryable: false,
                    responsibleLayer: CockpitResponsibleLayer.worker,
                  ),
                ),
              ),
            ],
          ),
        ],
      );
      final bundle = CockpitTestReportBundle(
        generatedAt: now,
        report: report,
        executions: <CockpitTestReportExecution>[
          CockpitTestReportExecution(
            role: CockpitTestReportExecutionRole.testCase,
            entryId: 'home',
            attemptNumber: 1,
            result: CockpitTestAttemptResult(
              context: CockpitTestRunContext(
                projectId: 'proj_1',
                workspaceId: 'ws_1',
                runId: 'run_visual',
                caseId: 'homeVisual',
                attemptId: 'at_1',
                engineVersion: '5.0.0',
              ),
              lifecycle: CockpitTestLifecycle.completed,
              outcome: CockpitTestOutcome.failed,
              stability: CockpitTestStability.stable,
              startedAt: now,
              finishedAt: now,
              durationMs: 120,
              targetId: 'android_1',
              platform: 'android',
              requestedPlane: CockpitTestPlane.semantic,
              primaryError: CockpitTestError(
                code: CockpitTestErrorCode.assertionFailed,
                message: 'Visual mismatch',
              ),
              steps: <CockpitTestStepResult>[
                CockpitTestStepResult(
                  stepId: 'checkHome',
                  executionId: 'exec_1',
                  section: 'main',
                  status: CockpitTestStepStatus.failed,
                  startedAt: now,
                  durationMs: 120,
                  evidence: const <String>['ev_base', 'ev_actual', 'ev_diff'],
                  error: CockpitTestError(
                    code: CockpitTestErrorCode.assertionFailed,
                    message: 'Visual mismatch',
                    details: const <String, Object?>{
                      'comparisonMode': 'perceptual',
                      'differingPixelRatio': 0.0425,
                      'actualSize': <String, Object?>{
                        'width': 390,
                        'height': 844,
                      },
                      'diffRegions': <Object?>[
                        <String, Object?>{
                          'x': 24,
                          'y': 120,
                          'width': 180,
                          'height': 48,
                          'ratio': 0.0262,
                        },
                      ],
                    },
                  ),
                ),
              ],
            ),
            artifacts: <CockpitTestReportArtifact>[
              CockpitTestReportArtifact(
                evidenceId: 'ev_base',
                resourceId: 'res_base',
                attemptId: 'at_1',
                stepExecutionId: 'exec_1',
                kind: 'screenshotBaseline',
                relativePath: 'cases/001/visual/home-baseline.png',
                mediaType: 'image/png',
                sizeBytes: 1200,
                sha256: '1' * 64,
                createdAt: now,
              ),
              CockpitTestReportArtifact(
                evidenceId: 'ev_actual',
                resourceId: 'res_actual',
                attemptId: 'at_1',
                stepExecutionId: 'exec_1',
                kind: 'screenshotActual',
                relativePath: 'cases/001/visual/home-actual.png',
                mediaType: 'image/png',
                sizeBytes: 1250,
                sha256: '2' * 64,
                createdAt: now,
              ),
              CockpitTestReportArtifact(
                evidenceId: 'ev_diff',
                resourceId: 'res_diff',
                attemptId: 'at_1',
                stepExecutionId: 'exec_1',
                kind: 'screenshotDiff',
                relativePath: 'cases/001/visual/home-diff.png',
                mediaType: 'image/png',
                sizeBytes: 980,
                sha256: '3' * 64,
                createdAt: now,
              ),
            ],
          ),
        ],
      );

      final html = const CockpitSuiteReportRenderer().html(bundle);
      expect(html, contains('data-vdiff'));
      expect(html, contains('data-vdiff-mode="side-by-side"'));
      expect(html, contains('data-vdiff-mode="curtain"'));
      expect(html, contains('data-vdiff-mode="onion"'));
      expect(html, contains('data-vdiff-mode="heatmap"'));
      expect(html, contains('Side-by-Side'));
      expect(html, contains('Slider'));
      expect(html, contains('Onion Skin'));
      expect(html, contains('Diff Heatmap'));
      expect(html, isNot(contains('并排对比')));
      expect(html, isNot(contains('卷帘滑块')));
      expect(html, contains('data-vdiff-split'));
      expect(html, contains('data-vdiff-opacity'));
      expect(html, contains('viewBox="0 0 390 844"'));
      expect(html, contains('x=24, y=120, w=180, h=48, ratio=2.62%'));
      expect(html, contains('cases/001/visual/home-baseline.png'));
      expect(html, contains('cases/001/visual/home-actual.png'));
      expect(html, contains('cases/001/visual/home-diff.png'));
      expect(html, isNot(contains('<link ')));
      expect(html, isNot(contains('src="http')));
      expect(html, isNot(contains('href="http')));
    },
  );

  test(
    'renders visual diff metadata from passed step locatorResolution signals',
    () {
      final now = DateTime.utc(2026, 12, 30, 12, 0);
      final testCase = CockpitTestCase(
        id: 'passedVisual',
        target: CockpitTestTargetRequirements(
          platform: 'android',
          targetKind: 'flutterApp',
          plane: CockpitTestPlane.semantic,
        ),
        steps: <CockpitTestStepTemplate>[
          CockpitTestStepTemplate(
            stepId: 'checkHome',
            operation: CockpitTestActionOperationTemplate(
              CockpitTestActionTemplate(
                kind: CockpitTestActionKind.waitForUiIdle,
              ),
            ),
          ),
        ],
      );
      final suite = CockpitTestSuite(
        id: 'passedVisualSuite',
        cases: <CockpitTestSuiteEntry>[
          CockpitTestSuiteEntry(
            id: 'home',
            source: CockpitTestSuiteInlineCaseSource(testCase: testCase),
          ),
        ],
      );
      final report = CockpitTestSuiteReport(
        projectId: 'proj_1',
        workspaceId: 'ws_1',
        runId: 'run_passed_visual',
        suiteId: suite.id,
        definition: suite,
        sourceSha256: 'a' * 64,
        outcome: CockpitRunOutcome.passed,
        stability: CockpitRunStability.stable,
        startedAt: now,
        finishedAt: now,
        durationMs: 80,
        execution: suite.execution,
        reportPolicy: suite.report,
        cases: <CockpitTestCaseReport>[
          CockpitTestCaseReport(
            entryId: 'home',
            caseId: 'passedVisual',
            definition: testCase,
            sourceSha256: 'b' * 64,
            outcome: CockpitRunOutcome.passed,
            stability: CockpitRunStability.stable,
            targetId: 'android_1',
            attempts: <CockpitTestAttemptReport>[
              CockpitTestAttemptReport(
                attemptId: 'at_1',
                number: 1,
                outcome: CockpitRunOutcome.passed,
                startedAt: now,
                finishedAt: now,
                durationMs: 80,
                targetId: 'android_1',
              ),
            ],
          ),
        ],
      );
      final bundle = CockpitTestReportBundle(
        generatedAt: now,
        report: report,
        executions: <CockpitTestReportExecution>[
          CockpitTestReportExecution(
            role: CockpitTestReportExecutionRole.testCase,
            entryId: 'home',
            attemptNumber: 1,
            result: CockpitTestAttemptResult(
              context: CockpitTestRunContext(
                projectId: 'proj_1',
                workspaceId: 'ws_1',
                runId: 'run_passed_visual',
                caseId: 'passedVisual',
                attemptId: 'at_1',
                engineVersion: '5.0.0',
              ),
              lifecycle: CockpitTestLifecycle.completed,
              outcome: CockpitTestOutcome.passed,
              stability: CockpitTestStability.stable,
              startedAt: now,
              finishedAt: now,
              durationMs: 80,
              targetId: 'android_1',
              platform: 'android',
              requestedPlane: CockpitTestPlane.semantic,
              steps: <CockpitTestStepResult>[
                CockpitTestStepResult(
                  stepId: 'checkHome',
                  executionId: 'exec_1',
                  section: 'main',
                  status: CockpitTestStepStatus.passed,
                  startedAt: now,
                  durationMs: 80,
                  evidence: const <String>['ev_base', 'ev_actual', 'ev_diff'],
                  locatorResolution: const CockpitLocatorResolution(
                    matchedKind: CockpitLocatorKind.visual,
                    matchedValue: 'baselines/home.png',
                    matchedSignals: <String, String>{
                      'comparisonMode': 'perceptual',
                      'differingPixelRatio': '0.0025',
                      'actualSize': '{"width":320,"height":640}',
                      'diffRegions':
                          '[{"x":10,"y":20,"width":30,"height":40,"ratio":0.0025}]',
                    },
                  ),
                ),
              ],
            ),
            artifacts: <CockpitTestReportArtifact>[
              CockpitTestReportArtifact(
                evidenceId: 'ev_base',
                resourceId: 'res_base',
                attemptId: 'at_1',
                stepExecutionId: 'exec_1',
                kind: 'screenshotBaseline',
                relativePath: 'cases/001/visual/home-baseline.png',
                mediaType: 'image/png',
                sizeBytes: 1000,
                sha256: '1' * 64,
                createdAt: now,
              ),
              CockpitTestReportArtifact(
                evidenceId: 'ev_actual',
                resourceId: 'res_actual',
                attemptId: 'at_1',
                stepExecutionId: 'exec_1',
                kind: 'screenshotActual',
                relativePath: 'cases/001/visual/home-actual.png',
                mediaType: 'image/png',
                sizeBytes: 1000,
                sha256: '2' * 64,
                createdAt: now,
              ),
              CockpitTestReportArtifact(
                evidenceId: 'ev_diff',
                resourceId: 'res_diff',
                attemptId: 'at_1',
                stepExecutionId: 'exec_1',
                kind: 'screenshotDiff',
                relativePath: 'cases/001/visual/home-diff.png',
                mediaType: 'image/png',
                sizeBytes: 900,
                sha256: '3' * 64,
                createdAt: now,
              ),
            ],
          ),
        ],
      );

      final html = const CockpitSuiteReportRenderer().html(bundle);
      expect(html, contains('mode=perceptual'));
      expect(html, contains('diff=0.25%'));
      expect(html, contains('320×640'));
      expect(html, contains('x=10, y=20, w=30, h=40, ratio=0.25%'));
      expect(html, contains('Side-by-Side'));
    },
  );
}
