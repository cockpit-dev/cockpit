import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/application/cockpit_application_service_exception.dart';
import 'package:cockpit/src/application/cockpit_interaction_recording_service.dart';
import 'package:cockpit/src/application/cockpit_world_capture_service.dart';
import 'package:cockpit/src/foundation/cockpit_world_document.dart';
import 'package:cockpit/src/test/cockpit_test_document_compiler.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:test/test.dart';

void main() {
  test(
    'interaction recording service executes recorder operations for supervised sessions',
    () async {
      final session = CockpitInteractionRecordingSession(
        sessionId: 'r1',
        phase: CockpitRecorderPhase.recording,
        startedAt: DateTime.utc(2026, 10, 7, 9),
        stepCount: 2,
      ).toJson();
      final calls = <(String, Map<String, Object?>)>[];
      final service = CockpitInteractionRecordingService.forOperations(
        sessionId: 'session-1',
        execute: (kind, input) async {
          calls.add((kind, input));
          return _succeeded(kind, switch (kind) {
            'recorder.steps' => const <String, Object?>{
              'steps': <Object?>[],
              'total': 2,
            },
            'recorder.export' => <String, Object?>{
              'session': session,
              'steps': const <Object?>[],
              'caseDocument': const <String, Object?>{
                'id': 'recorded-r1',
                'schemaVersion': 'cockpit.test/v2',
              },
              'caseYaml': 'schemaVersion: cockpit.test/v2\nid: recorded-r1\n',
            },
            _ => session,
          });
        },
      );

      expect((await service.start(name: 'checkout flow'))['sessionId'], 'r1');
      await service.pause();
      await service.resume();
      expect((await service.status())['phase'], 'recording');
      expect((await service.steps(after: 2))['total'], 2);
      expect((await service.export()).caseYaml, contains('id: recorded-r1'));
      await service.stop();

      expect(calls.map((call) => call.$1), const <String>[
        'recorder.start',
        'recorder.pause',
        'recorder.resume',
        'recorder.get',
        'recorder.steps',
        'recorder.export',
        'recorder.stop',
      ]);
      // Every operation is session-scoped; optional inputs only travel when
      // they carry a value.
      for (final call in calls) {
        expect(call.$2['sessionId'], 'session-1', reason: call.$1);
      }
      expect(calls.first.$2, <String, Object?>{
        'sessionId': 'session-1',
        'name': 'checkout flow',
      });
      expect(calls[4].$2, <String, Object?>{
        'sessionId': 'session-1',
        'after': 2,
      });
      await service.start();
      expect(calls.last.$2, const <String, Object?>{
        'sessionId': 'session-1',
      }, reason: 'an unnamed start sends no name key');
    },
  );

  test(
    'interaction recording service surfaces recorder operation failures',
    () async {
      var result = _failed(
        'recorder.pause',
        'serverError',
        'Cannot pause while idle.',
      );
      final service = CockpitInteractionRecordingService.forOperations(
        sessionId: 'session-1',
        execute: (kind, input) async => result,
      );

      await expectLater(
        service.pause(),
        throwsA(
          isA<CockpitApplicationServiceException>()
              .having((error) => error.code, 'code', 'serverError')
              .having(
                (error) => error.message,
                'message',
                allOf(
                  contains('session-1'),
                  contains('Cannot pause while idle.'),
                ),
              )
              .having(
                (error) => error.details,
                'details',
                containsPair('kind', 'recorder.pause'),
              ),
        ),
      );

      // A result that never completed (still running, no outcome, no failure)
      // fails with the bare did-not-complete message.
      result = CockpitOperationResult(
        operationId: 'operation-recorder-get',
        kind: 'recorder.get',
        lifecycle: CockpitOperationLifecycle.running,
        submittedAt: DateTime.now().toUtc(),
        startedAt: DateTime.now().toUtc(),
        workspaceId: 'workspace-1',
      );
      await expectLater(
        service.status(),
        throwsA(
          isA<CockpitApplicationServiceException>()
              .having((error) => error.code, 'code', 'recorderOperationFailed')
              .having(
                (error) => error.message,
                'message',
                contains('did not complete'),
              ),
        ),
      );
    },
  );

  test(
    'interaction recording service validates the steps cursor before invoking',
    () async {
      var invoked = false;
      final service = CockpitInteractionRecordingService.forOperations(
        sessionId: 'session-1',
        execute: (kind, input) async {
          invoked = true;
          return _succeeded(kind, const <String, Object?>{});
        },
      );

      expect(() => service.steps(after: -1), throwsFormatException);
      expect(() => service.steps(after: 1000001), throwsFormatException);
      expect(invoked, isFalse);
      await service.steps();
      expect(invoked, isTrue);
    },
  );

  test(
    'interaction recording service drives a live recorder endpoint',
    () async {
      Object? startBody;
      final steps = <CockpitInteractionStep>[
        CockpitInteractionStep(
          stepId: 's1',
          kind: CockpitInteractionStepKind.tap,
          locatorCandidates: <CockpitLocatorCandidate>[
            CockpitLocatorCandidate(
              kind: 'key',
              selector: CockpitSelector.format(
                const CockpitLocator(key: 'save'),
              ),
              score: 4,
            ),
          ],
          phase: CockpitRecorderPhase.recording,
          recordedAt: DateTime.utc(2026, 10, 7, 9),
        ),
        CockpitInteractionStep(
          stepId: 's2',
          kind: CockpitInteractionStepKind.tap,
          locatorCandidates: <CockpitLocatorCandidate>[
            CockpitLocatorCandidate(
              kind: 'key',
              selector: CockpitSelector.format(
                const CockpitLocator(key: 'submit'),
              ),
              score: 4,
            ),
          ],
          phase: CockpitRecorderPhase.recording,
          recordedAt: DateTime.utc(2026, 10, 7, 9, 0, 30),
        ),
      ];
      CockpitInteractionRecordingSession session(
        CockpitRecorderPhase phase, {
        String? pausedAt,
      }) => CockpitInteractionRecordingSession(
        sessionId: 'r1',
        phase: phase,
        startedAt: DateTime.utc(2026, 10, 7, 9),
        pausedAt: pausedAt == null ? null : DateTime.utc(2026, 10, 7, 9, 1),
        stepCount: steps.length,
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => server.close(force: true));

      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        switch ((request.method, request.uri.path)) {
          case ('POST', '/recorder/start'):
            startBody = jsonDecode(await utf8.decoder.bind(request).join());
            request.response.write(
              jsonEncode(session(CockpitRecorderPhase.recording).toJson()),
            );
          case ('POST', '/recorder/pause'):
            request.response.write(
              jsonEncode(
                session(CockpitRecorderPhase.paused, pausedAt: 'x').toJson(),
              ),
            );
          case ('POST', '/recorder/resume'):
            request.response.write(
              jsonEncode(session(CockpitRecorderPhase.recording).toJson()),
            );
          case ('POST', '/recorder/stop'):
            request.response.write(
              jsonEncode(
                CockpitInteractionRecordingResult(
                  session: session(CockpitRecorderPhase.stopped),
                  steps: steps,
                ).toJson(),
              ),
            );
          case ('GET', '/recorder/session'):
            request.response.write(
              jsonEncode(session(CockpitRecorderPhase.recording).toJson()),
            );
          case ('GET', '/recorder/steps'):
            final after = int.parse(
              request.uri.queryParameters['after'] ?? '0',
            );
            request.response.write(
              jsonEncode(<String, Object?>{
                'steps': steps
                    .skip(after)
                    .map((step) => step.toJson())
                    .toList(),
                'total': steps.length,
              }),
            );
          case ('GET', '/recorder/export'):
            request.response.write(
              jsonEncode(
                CockpitRecordedFlowBundle(
                  session: session(CockpitRecorderPhase.recording),
                  steps: steps,
                  caseDocument: const <String, Object?>{
                    'id': 'recorded-r1',
                    'schemaVersion': 'cockpit.test/v2',
                  },
                  caseYaml: 'schemaVersion: cockpit.test/v2\nid: recorded-r1\n',
                ).toJson(),
              ),
            );
          default:
            request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });

      final service = CockpitInteractionRecordingService.forBaseUri(
        Uri.parse('http://127.0.0.1:${server.port}'),
      );

      final started = await service.start(name: 'checkout flow');
      expect(started['sessionId'], 'r1');
      expect(started['phase'], 'recording');
      expect(startBody, <String, Object?>{'name': 'checkout flow'});

      final paused = await service.pause();
      expect(paused['phase'], 'paused');
      final resumed = await service.resume();
      expect(resumed['phase'], 'recording');

      final status = await service.status();
      expect(status['sessionId'], 'r1');
      expect(status['stepCount'], steps.length);

      final page = await service.steps(after: 1);
      expect(page['total'], steps.length);
      expect(
        (page['steps']! as List<Object?>).map(
          (step) => (step as Map<String, Object?>)['stepId'],
        ),
        <String>['s2'],
      );

      final bundle = await service.export();
      final yaml = service.exportDocument(bundle);
      expect(yaml['format'], 'yaml');
      expect(yaml['document'], bundle.caseYaml);
      expect(yaml['document'], contains('id: recorded-r1'));
      final json = service.exportDocument(bundle, format: 'json');
      expect(json['format'], 'json');
      expect(json['document'], bundle.toJson());

      final stopped = await service.stop();
      expect((stopped['session']! as Map<String, Object?>)['phase'], 'stopped');
      expect(stopped['steps'], hasLength(steps.length));
    },
  );

  test('interaction recording service reports the idle session', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() async => server.close(force: true));
    server.listen((request) async {
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode(const <String, Object?>{'phase': 'idle'}),
      );
      await request.response.close();
    });

    final service = CockpitInteractionRecordingService.forBaseUri(
      Uri.parse('http://127.0.0.1:${server.port}'),
    );

    expect(await service.status(), <String, Object?>{'phase': 'idle'});
  });

  test(
    'interaction recording service shapes every payload it returns',
    () async {
      final requestBodies = <String, Map<String, Object?>>{};
      final tokens = <String>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => server.close(force: true));

      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        final token = request.headers.value('x-cockpit-token');
        if (token != null) {
          tokens.add(token);
        }
        switch ((request.method, request.uri.path)) {
          case ('POST', '/recorder/start'):
            requestBodies['start'] = Map<String, Object?>.from(
              jsonDecode(await utf8.decoder.bind(request).join())
                  as Map<Object?, Object?>,
            );
            request.response.write(
              jsonEncode(
                CockpitInteractionRecordingSession(
                  sessionId: 'r1',
                  phase: CockpitRecorderPhase.recording,
                  startedAt: DateTime.utc(2026, 10, 7, 9),
                  pausedAt: DateTime.utc(2026, 10, 7, 9, 1),
                  stepCount: 2,
                  unresolvedCount: 1,
                ).toJson(),
              ),
            );
          case ('GET', '/recorder/session'):
            request.response.write(
              jsonEncode(
                CockpitInteractionRecordingSession(
                  sessionId: 'r1',
                  phase: CockpitRecorderPhase.recording,
                  startedAt: DateTime.utc(2026, 10, 7, 9),
                  pausedAt: DateTime.utc(2026, 10, 7, 9, 1),
                  stepCount: 2,
                  unresolvedCount: 1,
                ).toJson(),
              ),
            );
          case ('GET', '/recorder/steps'):
            // A cursor at (or beyond) the total drains to an empty page that
            // still reports the full count as the next cursor.
            request.response.write(
              jsonEncode(const <String, Object?>{
                'steps': <Object?>[],
                'total': 2,
              }),
            );
          case ('GET', '/recorder/export'):
            request.response.write(
              jsonEncode(
                CockpitRecordedFlowBundle(
                  session: CockpitInteractionRecordingSession(
                    sessionId: 'r1',
                    phase: CockpitRecorderPhase.recording,
                    startedAt: DateTime.utc(2026, 10, 7, 9),
                    stepCount: 2,
                  ),
                  steps: const <CockpitInteractionStep>[],
                  caseDocument: const <String, Object?>{
                    'id': 'recorded-r1',
                    'schemaVersion': 'cockpit.test/v2',
                  },
                  caseYaml: 'schemaVersion: cockpit.test/v2\nid: recorded-r1\n',
                ).toJson(),
              ),
            );
          default:
            request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });

      final service = CockpitInteractionRecordingService.forBaseUri(
        Uri.parse('http://127.0.0.1:${server.port}'),
        authToken: 'bridge-token-1',
      );

      // An unnamed start sends an empty request body; the wired bridge token
      // travels as the x-cockpit-token header.
      final started = await service.start();
      expect(requestBodies['start'], <String, Object?>{});
      expect(tokens, const <String>['bridge-token-1']);
      expect(started.keys, const <String>{
        'sessionId',
        'phase',
        'startedAt',
        'pausedAt',
        'stepCount',
        'unresolvedCount',
      });

      // The active status mirrors the session payload; the idle status is the
      // minimal phase-only payload.
      expect((await service.status()).keys, started.keys);

      // A drained cursor page reports an empty step list with the total.
      expect(await service.steps(after: 2), const <String, Object?>{
        'steps': <Object?>[],
        'total': 2,
      });

      // The JSON export document is the complete flow bundle, not just the
      // case document.
      final bundle = await service.export();
      final json = service.exportDocument(bundle, format: 'json');
      expect(json['format'], 'json');
      final document = json['document']! as Map<String, Object?>;
      expect(document.keys, const <String>{
        'session',
        'steps',
        'caseDocument',
        'caseYaml',
      });
      expect(document, bundle.toJson());
      expect(
        (document['caseDocument']! as Map<String, Object?>)['id'],
        'recorded-r1',
      );
    },
  );

  test(
    'exportFlow captures redacted world, deduplicates polling, generates assertions, and excludes baseline traffic',
    () async {
      final recordedSteps = <CockpitInteractionStep>[
        CockpitInteractionStep(
          stepId: 's1',
          kind: CockpitInteractionStepKind.tap,
          locatorCandidates: <CockpitLocatorCandidate>[
            CockpitLocatorCandidate(
              kind: 'key',
              selector: CockpitSelector.format(
                const CockpitLocator(key: 'login'),
              ),
              score: 4,
            ),
          ],
          phase: CockpitRecorderPhase.recording,
          settledAfterMs: 300,
          recordedAt: DateTime.utc(2026, 12, 30, 10),
        ),
        CockpitInteractionStep(
          stepId: 's2',
          kind: CockpitInteractionStepKind.routeChange,
          fromRouteName: '/login',
          routeName: '/dashboard',
          phase: CockpitRecorderPhase.recording,
          recordedAt: DateTime.utc(2026, 12, 30, 10, 0, 1),
        ),
        CockpitInteractionStep(
          stepId: 's3',
          kind: CockpitInteractionStepKind.marker,
          annotation: 'visible: Welcome back',
          phase: CockpitRecorderPhase.recording,
          recordedAt: DateTime.utc(2026, 12, 30, 10, 0, 2),
        ),
      ];
      final testCase = CockpitTestCase(
        id: 'recorded-r1',
        name: 'login flow',
        target: CockpitTestTargetRequirements(
          platform: 'flutter',
          targetKind: 'flutterApp',
          plane: CockpitTestPlane.semantic,
        ),
        steps: <CockpitTestStepTemplate>[
          CockpitTestStepTemplate(
            stepId: 'st1',
            operation: CockpitTestActionOperationTemplate(
              CockpitTestActionTemplate(
                kind: CockpitTestActionKind.tap,
                locator: CockpitTestLocatorTemplate(
                  testId: CockpitTestTemplateValue.literal(
                    'login',
                    expectedType: CockpitTestValueType.string,
                  ),
                ),
              ),
            ),
          ),
        ],
      );
      final caseDoc = testCase.toJson();
      final caseYaml = const CockpitTestDocumentYamlWriter().write(caseDoc);
      final session = CockpitInteractionRecordingSession(
        sessionId: 'r1',
        phase: CockpitRecorderPhase.stopped,
        startedAt: DateTime.utc(2026, 12, 30, 10),
        stepCount: recordedSteps.length,
      );

      var exchanges = <CockpitCapturedHttpExchange>[
        CockpitCapturedHttpExchange(
          requestId: 'baseline-1',
          method: 'GET',
          uri: Uri.parse('https://api.example.com/stale'),
          statusCode: 200,
          responseBody: '{"stale":true}',
        ),
      ];
      final service = CockpitInteractionRecordingService.forOperations(
        sessionId: 'session-1',
        httpExchangeProvider: () async => exchanges,
        execute: (kind, input) async => _succeeded(
          kind,
          kind == 'recorder.export'
              ? CockpitRecordedFlowBundle(
                  session: session,
                  steps: recordedSteps,
                  caseDocument: caseDoc,
                  caseYaml: caseYaml,
                ).toJson()
              : session.toJson(),
        ),
      );

      final started = await service.start(
        name: 'login flow',
        captureWorld: true,
      );
      expect(started['captureWorld'], isTrue);

      exchanges = <CockpitCapturedHttpExchange>[
        ...exchanges,
        // Auth header & token must be stripped/redacted.
        CockpitCapturedHttpExchange(
          requestId: 'req-auth',
          method: 'POST',
          uri: Uri.parse('https://api.example.com/auth/login'),
          statusCode: 200,
          responseHeaders: const <String, String>{
            'content-type': 'application/json',
            'set-cookie': 'sid=super-secret-cookie',
          },
          responseBody: '{"token":"raw-secret-jwt-value","user":"alice"}',
        ),
        // Duplicate polling responses collapse into a single rule.
        CockpitCapturedHttpExchange(
          requestId: 'req-poll-1',
          method: 'GET',
          uri: Uri.parse('https://api.example.com/status'),
          statusCode: 200,
          responseBody: '{"ok":true}',
        ),
        CockpitCapturedHttpExchange(
          requestId: 'req-poll-2',
          method: 'GET',
          uri: Uri.parse('https://api.example.com/status'),
          statusCode: 200,
          responseBody: '{"ok":true}',
        ),
        // Loopback bridge noise is filtered out automatically.
        CockpitCapturedHttpExchange(
          requestId: 'req-noise',
          method: 'GET',
          uri: Uri.parse('http://127.0.0.1:43210/health'),
          statusCode: 200,
          responseBody: '{"ok":true}',
        ),
      ];

      final exported = await service.exportFlow(
        generateAssertions: true,
        worldPath: 'flows/login.world.yaml',
        visibleTextsAfterStep: const <String, List<String>>{
          's1': <String>['Sign in'],
          's2': <String>['Sign in', 'Dashboard'],
        },
      );

      expect(exported.worldPath, 'flows/login.world.yaml');
      expect(exported.worldYaml, isNotNull);
      expect(exported.worldYaml, isNot(contains('raw-secret-jwt-value')));
      expect(exported.worldYaml, isNot(contains('super-secret-cookie')));
      expect(exported.worldYaml, isNot(contains('set-cookie')));
      expect(exported.worldYaml, contains('mock-token-1'));
      expect(exported.worldYaml, isNot(contains('/stale')));
      expect(exported.worldYaml, isNot(contains('/health')));
      expect(exported.generatedAssertionCount, 4);
      expect(exported.bundle.caseYaml, contains('Welcome back'));

      // Polling deduplicated to 1 rule for /status.
      final world = cockpitDecodeWorld(
        exported.worldYaml!,
        path: 'flows/login.world.yaml',
      );
      expect(world.http.where((rule) => rule.path == '/status'), hasLength(1));
      expect(world.http.any((rule) => rule.path == '/auth/login'), isTrue);

      // Case compiles cleanly and begins with world: { file: ... }.
      final compiled = const CockpitTestDocumentCompiler().compile(
        exported.bundle.caseYaml,
        format: CockpitDocumentFormat.yaml,
      );
      expect(compiled.isSuccess, isTrue, reason: '${compiled.diagnostics}');
      final compiledCase = compiled.requireCase().testCase;
      final firstOp = compiledCase.steps.first.operation;
      expect(firstOp, isA<CockpitTestWorldOperationTemplate>());
      expect(
        (firstOp as CockpitTestWorldOperationTemplate).file?.value,
        'flows/login.world.yaml',
      );
      expect(exported.bundle.caseYaml, contains('/dashboard'));
      expect(exported.bundle.caseYaml, contains('assertVisible'));
      expect(exported.bundle.caseYaml, contains('Dashboard'));
      expect(exported.bundle.caseYaml, contains('Sign in'));
    },
  );

  test('CockpitWorldCaptureConfig validates bounds and fields', () {
    final config = CockpitWorldCaptureConfig.fromJson(const <String, Object?>{
      'excludedHosts': <Object?>['telemetry.example.com'],
      'excludedPorts': <Object?>[9999],
      'includeBinary': true,
      'maxInlineBodyBytes': 1024,
      'unmatchedPolicy': 'fail',
    });
    expect(config.excludedHosts, <String>{'telemetry.example.com'});
    expect(config.excludedPorts, <int>{9999});
    expect(config.includeBinary, isTrue);
    expect(config.maxInlineBodyBytes, 1024);
    expect(config.unmatchedPolicy, CockpitWorldUnmatchedPolicy.fail);
    expect(
      () => CockpitWorldCaptureConfig.fromJson(const <String, Object?>{
        'unknown': true,
      }),
      throwsFormatException,
    );
  });

  test(
    'generateAssertions interleaves assertions after triggering steps and omits button labels',
    () async {
      final recordedSteps = <CockpitInteractionStep>[
        CockpitInteractionStep(
          stepId: 's1',
          kind: CockpitInteractionStepKind.tap,
          settledAfterMs: 120,
          locatorCandidates: <CockpitLocatorCandidate>[
            CockpitLocatorCandidate(
              kind: 'text',
              selector: CockpitSelector.format(
                const CockpitLocator(text: 'Delete'),
              ),
              score: 5,
            ),
          ],
          phase: CockpitRecorderPhase.recording,
          recordedAt: DateTime.utc(2026, 12, 30, 10, 0, 0),
        ),
        CockpitInteractionStep(
          stepId: 's2',
          kind: CockpitInteractionStepKind.tap,
          settledAfterMs: 120,
          locatorCandidates: <CockpitLocatorCandidate>[
            CockpitLocatorCandidate(
              kind: 'text',
              selector: CockpitSelector.format(
                const CockpitLocator(text: 'Submit'),
              ),
              score: 5,
            ),
          ],
          phase: CockpitRecorderPhase.recording,
          recordedAt: DateTime.utc(2026, 12, 30, 10, 0, 1),
        ),
      ];
      final testCase = CockpitTestCase(
        id: 'interleaved',
        target: CockpitTestTargetRequirements(
          platform: 'flutter',
          targetKind: 'flutterApp',
          plane: CockpitTestPlane.semantic,
        ),
        steps: <CockpitTestStepTemplate>[
          CockpitTestStepTemplate(
            stepId: 'st1',
            operation: CockpitTestActionOperationTemplate(
              CockpitTestActionTemplate(
                kind: CockpitTestActionKind.tap,
                locator: CockpitTestLocatorTemplate(
                  text: CockpitTestTemplateValue.literal(
                    'Delete',
                    expectedType: CockpitTestValueType.string,
                  ),
                ),
              ),
            ),
          ),
          CockpitTestStepTemplate(
            stepId: 'st2',
            operation: CockpitTestActionOperationTemplate(
              CockpitTestActionTemplate(
                kind: CockpitTestActionKind.tap,
                locator: CockpitTestLocatorTemplate(
                  text: CockpitTestTemplateValue.literal(
                    'Submit',
                    expectedType: CockpitTestValueType.string,
                  ),
                ),
              ),
            ),
          ),
        ],
      );
      final caseDoc = testCase.toJson();
      final session = CockpitInteractionRecordingSession(
        sessionId: 'r1',
        phase: CockpitRecorderPhase.stopped,
        startedAt: DateTime.utc(2026, 12, 30, 10),
        stepCount: 2,
      );
      final service = CockpitInteractionRecordingService.forOperations(
        sessionId: 'session-1',
        execute: (kind, input) async => _succeeded(
          kind,
          CockpitRecordedFlowBundle(
            session: session,
            steps: recordedSteps,
            caseDocument: caseDoc,
            caseYaml: const CockpitTestDocumentYamlWriter().write(caseDoc),
          ).toJson(),
        ),
      );

      final exported = await service.exportFlow(
        generateAssertions: true,
        visibleTextsAfterStep: const <String, List<String>>{
          's1': <String>['Confirm deletion'],
        },
      );
      final exportedCase = CockpitTestCase.fromJson(
        exported.bundle.caseDocument,
        path: r'$',
      );
      expect(exportedCase.steps, hasLength(3));
      expect(exportedCase.steps[0].stepId, 'st1');
      final inserted =
          (exportedCase.steps[1].operation
                  as CockpitTestActionOperationTemplate)
              .action;
      expect(inserted.kind, CockpitTestActionKind.assertVisible);
      expect(inserted.locator?.text?.value, 'Confirm deletion');
      expect(exportedCase.steps[2].stepId, 'st2');
      // Only one assertVisible (Confirm deletion) was emitted; button labels
      // (Delete / Submit) must not become bogus assertions.
      expect(
        exportedCase.steps
            .map((step) => step.operation)
            .whereType<CockpitTestActionOperationTemplate>()
            .where(
              (op) => op.action.kind == CockpitTestActionKind.assertVisible,
            )
            .map((op) => op.action.locator?.text?.value),
        const <String>['Confirm deletion'],
      );
    },
  );

  test(
    'exportFlow honors persisted captureWorld, worldCaptureConfig, and baselineRequestIds across fresh instances',
    () async {
      final session = CockpitInteractionRecordingSession(
        sessionId: 'r1',
        phase: CockpitRecorderPhase.stopped,
        startedAt: DateTime.utc(2026, 12, 30, 10),
        stepCount: 1,
      );
      final testCase = CockpitTestCase(
        id: 'persisted-flow',
        target: CockpitTestTargetRequirements(
          platform: 'flutter',
          targetKind: 'flutterApp',
          plane: CockpitTestPlane.semantic,
        ),
        steps: <CockpitTestStepTemplate>[
          CockpitTestStepTemplate(
            stepId: 'st1',
            operation: CockpitTestActionOperationTemplate(
              CockpitTestActionTemplate(
                kind: CockpitTestActionKind.tap,
                locator: CockpitTestLocatorTemplate(
                  testId: CockpitTestTemplateValue.literal(
                    'go',
                    expectedType: CockpitTestValueType.string,
                  ),
                ),
              ),
            ),
          ),
        ],
      );
      final caseDoc = testCase.toJson();
      final service = CockpitInteractionRecordingService.forOperations(
        sessionId: 'session-1',
        httpExchangeProvider: () async => <CockpitCapturedHttpExchange>[
          CockpitCapturedHttpExchange(
            requestId: 'pre-existing',
            method: 'GET',
            uri: Uri.parse('https://api.example.com/old'),
            statusCode: 200,
            responseBody: '{"old":true}',
          ),
          CockpitCapturedHttpExchange(
            requestId: 'during-recording',
            method: 'GET',
            uri: Uri.parse('https://api.example.com/fresh'),
            statusCode: 200,
            responseBody: '{"fresh":true}',
          ),
          CockpitCapturedHttpExchange(
            requestId: 'excluded-host',
            method: 'GET',
            uri: Uri.parse('https://telemetry.example.com/ping'),
            statusCode: 200,
            responseBody: '{"ok":true}',
          ),
        ],
        execute: (kind, input) async => _succeeded(kind, <String, Object?>{
          ...CockpitRecordedFlowBundle(
            session: session,
            steps: const <CockpitInteractionStep>[],
            caseDocument: caseDoc,
            caseYaml: const CockpitTestDocumentYamlWriter().write(caseDoc),
          ).toJson(),
          'captureWorld': true,
          'worldCaptureConfig': const <String, Object?>{
            'excludedHosts': <Object?>['telemetry.example.com'],
          },
          'baselineRequestIds': const <Object?>['pre-existing'],
        }),
      );

      // No start() called on this instance — exportFlow must honor persisted metadata.
      final exported = await service.exportFlow();
      expect(exported.worldYaml, isNotNull);
      expect(exported.worldYaml, contains('/fresh'));
      expect(exported.worldYaml, isNot(contains('/old')));
      expect(exported.worldYaml, isNot(contains('telemetry.example.com')));
    },
  );

  test(
    'direct --endpoint surfaces body fetch errors instead of swallowing them',
    () async {
      final testCase = CockpitTestCase(
        id: 'err-flow',
        target: CockpitTestTargetRequirements(
          platform: 'flutter',
          targetKind: 'flutterApp',
          plane: CockpitTestPlane.semantic,
        ),
        steps: <CockpitTestStepTemplate>[
          CockpitTestStepTemplate(
            stepId: 'st1',
            operation: CockpitTestActionOperationTemplate(
              CockpitTestActionTemplate(
                kind: CockpitTestActionKind.tap,
                locator: CockpitTestLocatorTemplate(
                  testId: CockpitTestTemplateValue.literal(
                    'go',
                    expectedType: CockpitTestValueType.string,
                  ),
                ),
              ),
            ),
          ),
        ],
      );
      final caseDoc = testCase.toJson();
      final session = CockpitInteractionRecordingSession(
        sessionId: 'r1',
        phase: CockpitRecorderPhase.stopped,
        startedAt: DateTime.utc(2026, 12, 30, 10),
        stepCount: 0,
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => server.close(force: true));
      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        switch ((request.method, request.uri.path)) {
          case ('GET', '/recorder/export'):
            request.response.write(
              jsonEncode(
                CockpitRecordedFlowBundle(
                  session: session,
                  steps: const <CockpitInteractionStep>[],
                  caseDocument: caseDoc,
                  caseYaml: const CockpitTestDocumentYamlWriter().write(
                    caseDoc,
                  ),
                ).toJson(),
              ),
            );
          case ('GET', '/snapshot'):
            request.response.write(
              jsonEncode(
                CockpitSnapshot(
                  routeName: '/home',
                  network: CockpitNetworkSnapshot(
                    totalEntryCount: 1,
                    failureCount: 0,
                    entries: <CockpitNetworkEntry>[
                      CockpitNetworkEntry(
                        requestId: '1',
                        method: 'GET',
                        uri: 'https://api.example.com/boom',
                        startedAt: DateTime.utc(2026, 12, 30, 10),
                        durationMs: 10,
                        statusCode: 200,
                        responseBodyTruncated: true,
                      ),
                    ],
                  ),
                ).toJson(),
              ),
            );
          case ('GET', '/network/captured-body'):
            request.response.statusCode = HttpStatus.internalServerError;
            request.response.write('{"error":"boom"}');
          default:
            request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });

      final service = CockpitInteractionRecordingService.forBaseUri(
        Uri.parse('http://127.0.0.1:${server.port}'),
      );
      final exported = await service.exportFlow(captureWorld: true);
      expect(exported.bodyFetchErrors, hasLength(1));
      expect(exported.bodyFetchErrors.single['requestId'], '1');
      expect(exported.bodyFetchErrors.single['statusCode'], 500);
      expect(exported.toDocument()['bodyFetchErrors'], hasLength(1));
    },
  );

  test(
    'supervised network.body continuing=true marks exchange truncated and skips it',
    () async {
      final service = CockpitInteractionRecordingService.forOperations(
        sessionId: 'sess-1',
        artifactReader:
            ({
              required String artifactId,
              required String name,
              required String mediaType,
            }) async => throw StateError('must not download partial artifact'),
        execute: (kind, _) async {
          if (kind == 'recorder.export') {
            return _succeeded(kind, <String, Object?>{
              'session': CockpitInteractionRecordingSession(
                sessionId: 'rec-1',
                phase: CockpitRecorderPhase.stopped,
                startedAt: DateTime.utc(2026),
                stepCount: 0,
              ).toJson(),
              'steps': const <Object?>[],
              'caseDocument': CockpitTestCase(
                id: 'rec-case',
                target: CockpitTestTargetRequirements(
                  platform: 'flutter',
                  targetKind: 'flutterApp',
                  plane: CockpitTestPlane.semantic,
                ),
                steps: <CockpitTestStepTemplate>[
                  CockpitTestStepTemplate(
                    stepId: 'st1',
                    operation: CockpitTestActionOperationTemplate(
                      CockpitTestActionTemplate(
                        kind: CockpitTestActionKind.tap,
                        locator: CockpitTestLocatorTemplate(
                          testId: CockpitTestTemplateValue.literal(
                            'go',
                            expectedType: CockpitTestValueType.string,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ).toJson(),
              'caseYaml': 'schemaVersion: cockpit.test/v2\n',
            });
          }
          if (kind == 'network.read') {
            return _succeeded(kind, <String, Object?>{
              'entries': <Object?>[
                CockpitNetworkEntry(
                  requestId: 'req-1',
                  method: 'GET',
                  uri: 'https://api.example.com/stream',
                  startedAt: DateTime.utc(2026),
                  durationMs: 10,
                  statusCode: 200,
                ).toJson(),
              ],
            });
          }
          if (kind == 'network.body') {
            return _succeeded(kind, const <String, Object?>{
              'continuing': true,
            });
          }
          throw StateError('Unexpected op $kind');
        },
      );

      final exported = await service.exportFlow(captureWorld: true);
      expect(exported.worldCapture!.world.http, isEmpty);
      expect(exported.worldCapture!.skipped.single.reason, 'truncated');
    },
  );

  test(
    'direct captured-body preserves base64 binary bytes and marks continuing responses truncated',
    () async {
      final pngBytes = <int>[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        final uri = request.uri;
        switch ((request.method, uri.path)) {
          case ('GET', '/recorder/export'):
            request.response.write(
              jsonEncode(<String, Object?>{
                'session': CockpitInteractionRecordingSession(
                  sessionId: 'rec-bin',
                  phase: CockpitRecorderPhase.stopped,
                  startedAt: DateTime.utc(2026),
                  stepCount: 0,
                ).toJson(),
                'steps': const <Object?>[],
                'caseDocument': CockpitTestCase(
                  id: 'rec-bin',
                  target: CockpitTestTargetRequirements(
                    platform: 'flutter',
                    targetKind: 'flutterApp',
                    plane: CockpitTestPlane.semantic,
                  ),
                  steps: <CockpitTestStepTemplate>[
                    CockpitTestStepTemplate(
                      stepId: 'st1',
                      operation: CockpitTestActionOperationTemplate(
                        CockpitTestActionTemplate(
                          kind: CockpitTestActionKind.tap,
                          locator: CockpitTestLocatorTemplate(
                            testId: CockpitTestTemplateValue.literal(
                              'go',
                              expectedType: CockpitTestValueType.string,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ).toJson(),
                'caseYaml': 'schemaVersion: cockpit.test/v2\n',
              }),
            );
          case ('GET', '/snapshot'):
            request.response.write(
              jsonEncode(
                CockpitSnapshot(
                  routeName: '/home',
                  network: CockpitNetworkSnapshot(
                    totalEntryCount: 2,
                    capturedEntryCount: 2,
                    failureCount: 0,
                    entries: <CockpitNetworkEntry>[
                      CockpitNetworkEntry(
                        requestId: 'bin-1',
                        method: 'GET',
                        uri: 'https://api.example.com/icon.png',
                        startedAt: DateTime.utc(2026),
                        durationMs: 10,
                        statusCode: 200,
                        responseHeaders: const <String, String>{
                          'content-type': 'image/png',
                        },
                      ),
                      CockpitNetworkEntry(
                        requestId: 'part-1',
                        method: 'GET',
                        uri: 'https://api.example.com/partial',
                        startedAt: DateTime.utc(2026),
                        durationMs: 10,
                        statusCode: 200,
                      ),
                    ],
                  ),
                ).toJson(),
              ),
            );
          case ('GET', '/network/captured-body'):
            if (uri.queryParameters['requestId'] == 'bin-1') {
              request.response.write(
                jsonEncode(<String, Object?>{
                  'body': base64Encode(pngBytes),
                  'isBinary': true,
                  'encoding': 'base64',
                }),
              );
            } else {
              request.response.write(
                jsonEncode(const <String, Object?>{'continuing': true}),
              );
            }
          default:
            request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });

      final service = CockpitInteractionRecordingService.forBaseUri(
        Uri.parse('http://127.0.0.1:${server.port}'),
      );
      final exported = await service.exportFlow(
        captureWorld: true,
        worldCaptureConfig: const CockpitWorldCaptureConfig(
          includeBinary: true,
          includeAssets: true,
        ),
      );
      expect(exported.worldCapture!.assets, hasLength(1));
      expect(exported.worldCapture!.assets.single.bytes, pngBytes);
      expect(exported.worldCapture!.skipped.single.reason, 'truncated');
    },
  );

  test(
    'direct captured-body decodes base64 even when isBinary is not set',
    () async {
      final utf8JsonBytes = utf8.encode('{"decoded":true}');
      final invalidUtf8Bytes = <int>[0x89, 0x50, 0x4e, 0x47, 0xff, 0xfe];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        final uri = request.uri;
        switch ((request.method, uri.path)) {
          case ('GET', '/recorder/export'):
            request.response.write(
              jsonEncode(<String, Object?>{
                'session': CockpitInteractionRecordingSession(
                  sessionId: 'rec-b64',
                  phase: CockpitRecorderPhase.stopped,
                  startedAt: DateTime.utc(2026),
                  stepCount: 0,
                ).toJson(),
                'steps': const <Object?>[],
                'caseDocument': CockpitTestCase(
                  id: 'rec-b64',
                  target: CockpitTestTargetRequirements(
                    platform: 'flutter',
                    targetKind: 'flutterApp',
                    plane: CockpitTestPlane.semantic,
                  ),
                  steps: <CockpitTestStepTemplate>[
                    CockpitTestStepTemplate(
                      stepId: 'st1',
                      operation: CockpitTestActionOperationTemplate(
                        CockpitTestActionTemplate(
                          kind: CockpitTestActionKind.tap,
                          locator: CockpitTestLocatorTemplate(
                            testId: CockpitTestTemplateValue.literal(
                              'go',
                              expectedType: CockpitTestValueType.string,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ).toJson(),
                'caseYaml': 'schemaVersion: cockpit.test/v2\n',
              }),
            );
          case ('GET', '/snapshot'):
            request.response.write(
              jsonEncode(
                CockpitSnapshot(
                  routeName: '/home',
                  network: CockpitNetworkSnapshot(
                    totalEntryCount: 2,
                    capturedEntryCount: 2,
                    failureCount: 0,
                    entries: <CockpitNetworkEntry>[
                      CockpitNetworkEntry(
                        requestId: 'json-b64',
                        method: 'GET',
                        uri: 'https://api.example.com/item.json',
                        startedAt: DateTime.utc(2026),
                        durationMs: 10,
                        statusCode: 200,
                        responseHeaders: const <String, String>{
                          'content-type': 'application/json',
                        },
                      ),
                      CockpitNetworkEntry(
                        requestId: 'raw-b64',
                        method: 'GET',
                        uri: 'https://api.example.com/blob.bin',
                        startedAt: DateTime.utc(2026),
                        durationMs: 10,
                        statusCode: 200,
                        responseHeaders: const <String, String>{
                          'content-type': 'application/octet-stream',
                        },
                      ),
                    ],
                  ),
                ).toJson(),
              ),
            );
          case ('GET', '/network/captured-body'):
            if (uri.queryParameters['requestId'] == 'json-b64') {
              request.response.write(
                jsonEncode(<String, Object?>{
                  'body': base64Encode(utf8JsonBytes),
                  'encoding': 'base64',
                }),
              );
            } else {
              request.response.write(
                jsonEncode(<String, Object?>{
                  'body': base64Encode(invalidUtf8Bytes),
                  'encoding': 'base64',
                }),
              );
            }
          default:
            request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });

      final service = CockpitInteractionRecordingService.forBaseUri(
        Uri.parse('http://127.0.0.1:${server.port}'),
      );
      final exported = await service.exportFlow(
        captureWorld: true,
        worldCaptureConfig: const CockpitWorldCaptureConfig(
          includeBinary: true,
          includeAssets: true,
        ),
      );
      expect(exported.worldCapture!.world.http, hasLength(2));
      expect(
        exported.worldCapture!.world.http.any((r) => r.path == '/item.json'),
        isTrue,
      );
      expect(
        exported.worldCapture!.world.http.any((r) => r.path == '/blob.bin'),
        isTrue,
      );
      expect(exported.worldYaml, contains('decoded: true'));
      expect(exported.worldCapture!.assets, hasLength(1));
      expect(exported.worldCapture!.assets.single.bytes, invalidUtf8Bytes);
    },
  );
}

CockpitOperationResult _succeeded(String kind, Map<String, Object?> output) {
  final now = DateTime.now().toUtc();
  return CockpitOperationResult(
    operationId: 'operation-$kind',
    kind: kind,
    lifecycle: CockpitOperationLifecycle.completed,
    outcome: CockpitOperationOutcome.succeeded,
    submittedAt: now,
    startedAt: now,
    finishedAt: now,
    workspaceId: 'workspace-1',
    output: output,
  );
}

CockpitOperationResult _failed(String kind, String code, String message) {
  final now = DateTime.now().toUtc();
  return CockpitOperationResult(
    operationId: 'operation-$kind',
    kind: kind,
    lifecycle: CockpitOperationLifecycle.completed,
    outcome: CockpitOperationOutcome.failed,
    submittedAt: now,
    startedAt: now,
    finishedAt: now,
    workspaceId: 'workspace-1',
    failure: CockpitFailure(
      primary: CockpitApiError(
        code: code,
        category: CockpitErrorCategory.application,
        message: message,
        retryable: false,
        responsibleLayer: CockpitResponsibleLayer.application,
      ),
    ),
  );
}
