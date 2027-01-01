import 'dart:convert';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:cockpit_protocol/src/foundation/cockpit_foundation_constraints.dart';
import 'package:cockpit_protocol/src/test/cockpit_test_value_reader.dart';
import 'package:test/test.dart';

void main() {
  group('CockpitTestValueReader.jsonValue bounds', () {
    test('accepts nesting up to cockpitFoundationJsonMaximumDepth', () {
      Object? nested = 'leaf';
      for (var i = 0; i < cockpitFoundationJsonMaximumDepth; i += 1) {
        nested = <Object?>[nested];
      }
      expect(
        () => CockpitTestValueReader.jsonValue(nested, r'$'),
        returnsNormally,
      );
    });

    test('rejects nesting beyond cockpitFoundationJsonMaximumDepth', () {
      Object? nested = 'leaf';
      for (var i = 0; i <= cockpitFoundationJsonMaximumDepth; i += 1) {
        nested = <Object?>[nested];
      }
      expect(
        () => CockpitTestValueReader.jsonValue(nested, r'$.payload'),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains(r'$.payload'),
          ),
        ),
      );
    });

    test('rejects cyclic lists, cyclic maps, and non-finite numbers', () {
      final cyclicList = <Object?>[];
      cyclicList.add(cyclicList);
      expect(
        () => CockpitTestValueReader.jsonValue(cyclicList, r'$.cycle'),
        throwsA(isA<FormatException>()),
      );

      final cyclicMap = <String, Object?>{};
      cyclicMap['self'] = cyclicMap;
      expect(
        () => CockpitTestValueReader.jsonValue(cyclicMap, r'$.map'),
        throwsA(isA<FormatException>()),
      );

      expect(
        () => CockpitTestValueReader.jsonValue(double.nan, r'$.n'),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => CockpitTestValueReader.jsonValue(double.infinity, r'$.n'),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('Protocol enum and DTO decoders throw FormatException with path', () {
    test('all hardened enums reject unknown and non-string values', () {
      final decoders = <void Function()>[
        () => CockpitCaptureProfile.fromJson('bad', path: r'$.profile'),
        () => CockpitCaptureKind.fromJson(1, path: r'$.kind'),
        () => CockpitCommandStatus.fromJson('bad', path: r'$.status'),
        () => CockpitCaptureFailurePolicy.fromJson('bad', path: r'$.policy'),
        () => CockpitExecutionPolicy.fromJson(null, path: r'$.exec'),
        () => CockpitCapturePolicy.fromJson('bad', path: r'$.cap'),
        () => CockpitActionCapability.fromJson('bad', path: r'$.act'),
        () => CockpitSurfaceKind.fromJson('bad', path: r'$.surface'),
        () => CockpitPlaneKind.fromJson('bad', path: r'$.plane'),
        () => CockpitEvidenceCapability.fromJson('bad', path: r'$.ev'),
        () => CockpitQualityFlag.fromJson('bad', path: r'$.flag'),
        () => CockpitTargetKind.fromJson('bad', path: r'$.target'),
        () => CockpitTaskStatus.fromJson('bad', path: r'$.task'),
        () => CockpitObservationPhase.fromJson('bad', path: r'$.phase'),
        () => CockpitMultiTouchPhase.fromJson('bad', path: r'$.mt'),
        () => CockpitRuntimeEventKind.fromJson('bad', path: r'$.rtKind'),
        () => CockpitRuntimeEventSeverity.fromJson('bad', path: r'$.rtSev'),
        () => CockpitScreenshotReason.fromJson('bad', path: r'$.reason'),
      ];
      for (final decode in decoders) {
        expect(decode, throwsA(isA<FormatException>()));
      }
    });

    test('DTO decoders reject wrong primitive types instead of TypeError', () {
      expect(
        () => CockpitCommand.fromJson(<String, Object?>{
          'commandId': 42,
          'commandType': 'tap',
        }, path: r'$.cmd'),
        throwsA(_formatExceptionAt(r'$.cmd.commandId')),
      );
      expect(
        () => CockpitCommandResult.fromJson(<String, Object?>{
          'success': 'yes',
          'commandId': 'c1',
          'commandType': 'tap',
          'durationMs': 1,
        }, path: r'$.res'),
        throwsA(_formatExceptionAt(r'$.res.success')),
      );
      expect(
        () => CockpitCommandError.fromJson(<String, Object?>{
          'code': 'timeout',
          'message': 99,
        }, path: r'$.err'),
        throwsA(_formatExceptionAt(r'$.err.message')),
      );
      expect(
        () => CockpitLocator.fromJson(<String, Object?>{
          'text': 123,
        }, path: r'$.loc'),
        throwsA(_formatExceptionAt(r'$.loc.text')),
      );
      expect(
        () => CockpitLocatorResolution.fromJson(<String, Object?>{
          'matchedKind': 'text',
          'matchedValue': false,
        }, path: r'$.res'),
        throwsA(_formatExceptionAt(r'$.res.matchedValue')),
      );
      expect(
        () => CockpitRemoteArtifactPayload.fromJson(<String, Object?>{
          'artifact': <String, Object?>{'role': 'r', 'relativePath': 'a.png'},
          'bytesBase64': 'not!valid!b64',
        }),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => CockpitRemoteSessionConfiguration.fromJson(<String, Object?>{
          'port': '47331',
        }, path: r'$.cfg'),
        throwsA(_formatExceptionAt(r'$.cfg.port')),
      );
      expect(
        () => CockpitTargetGeometry.fromJson(<String, Object?>{
          'left': double.nan,
          'top': 0,
          'width': 1,
          'height': 1,
          'viewportLeft': 0,
          'viewportTop': 0,
          'viewportWidth': 10,
          'viewportHeight': 10,
          'viewId': 0,
        }, path: r'$.geo'),
        throwsA(_formatExceptionAt(r'$.geo.left')),
      );
      expect(
        () => CockpitNetworkEntry.fromJson(<String, Object?>{
          'requestId': 'r1',
          'method': 'GET',
          'uri': 'https://example.com',
          'startedAt': 'not-a-date',
        }, path: r'$.entry'),
        throwsA(_formatExceptionAt(r'$.entry.startedAt')),
      );
      expect(
        () => CockpitWebSocketFrame.fromJson(<String, Object?>{
          'sequence': 1,
          'direction': 'invalid',
          'kind': 'text',
          'at': '2026-01-01T00:00:00Z',
          'payloadBytes': 2,
        }, path: r'$.frame'),
        throwsA(_formatExceptionAt(r'$.frame.direction')),
      );
      expect(
        () => CockpitRunManifest.fromJson(<String, Object?>{
          'sessionId': 's1',
          'taskId': 't1',
          'platform': 'macos',
          'status': 'completed',
          'startedAt': '2026-01-01T00:00:00Z',
          'capabilitiesUsed': <Object?>[123],
        }, path: r'$.manifest'),
        throwsA(_formatExceptionAt(r'$.manifest.capabilitiesUsed[0]')),
      );
      expect(
        () => CockpitRemoteCommandResponse.fromJson(<String, Object?>{
          'result': 'bad',
        }, path: r'$.resp'),
        throwsA(_formatExceptionAt(r'$.resp.result')),
      );
    });

    test('constructor and fromJson produce equal DTOs with UTC timestamps', () {
      final offsetTime = '2026-07-20T12:30:00+05:30';
      final utcTime = DateTime.parse(offsetTime).toUtc();

      final entry = CockpitNetworkEntry(
        requestId: 'req-1',
        method: 'GET',
        uri: 'https://example.com/items',
        startedAt: utcTime,
        durationMs: 12,
        updatedAt: utcTime,
        statusCode: 200,
        requestHeaders: const <String, String>{'Accept': 'application/json'},
        responseHeaders: const <String, String>{
          'Content-Type': 'application/json',
        },
        webSocket: CockpitWebSocketActivity(
          sentFrames: 1,
          receivedFrames: 1,
          sentBytes: 4,
          receivedBytes: 4,
          recentFrames: <CockpitWebSocketFrame>[
            CockpitWebSocketFrame(
              sequence: 1,
              direction: CockpitWebSocketDirection.sent,
              kind: CockpitWebSocketFrameKind.text,
              at: utcTime,
              payloadBytes: 4,
              finalFragment: true,
              compressed: false,
              preview: 'ping',
            ),
          ],
        ),
      );
      final entryJson = entry.toJson()
        ..['startedAt'] = offsetTime
        ..['updatedAt'] = offsetTime;
      final decodedEntry = CockpitNetworkEntry.fromJson(entryJson);
      expect(decodedEntry, entry);
      expect(decodedEntry.startedAt.isUtc, isTrue);
      expect(decodedEntry.updatedAt!.isUtc, isTrue);

      final runtimeEvent = CockpitRuntimeEvent(
        eventId: 'ev-1',
        kind: CockpitRuntimeEventKind.debugLog,
        severity: CockpitRuntimeEventSeverity.info,
        message: 'hello',
        recordedAt: utcTime,
        details: const <String, String>{'k': 'v'},
      );
      final decodedEvent = CockpitRuntimeEvent.fromJson(
        runtimeEvent.toJson()..['recordedAt'] = offsetTime,
      );
      expect(decodedEvent, runtimeEvent);
      expect(decodedEvent.recordedAt.isUtc, isTrue);

      final manifest = CockpitRunManifest(
        sessionId: 's-1',
        taskId: 't-1',
        platform: 'macos',
        status: CockpitTaskStatus.completed,
        startedAt: utcTime,
        finishedAt: utcTime,
        artifactRefs: const <CockpitArtifactRef>[
          CockpitArtifactRef(role: 'screenshot', relativePath: 'a.png'),
        ],
        planesUsed: const <CockpitPlaneKind>[
          CockpitPlaneKind.flutterSemanticPlane,
        ],
        surfaceKindsUsed: const <CockpitSurfaceKind>[
          CockpitSurfaceKind.flutterSemantic,
        ],
      );
      expect(CockpitRunManifest.fromJson(manifest.toJson()), manifest);

      final step = CockpitStepRecord(
        index: 0,
        actionType: 'tap',
        actionArgs: const <String, Object?>{'x': 1},
        observedAt: utcTime,
        commandType: CockpitCommandType.tap,
        status: CockpitCommandStatus.succeeded,
        observation: CockpitObservation(
          routeName: '/',
          interactiveElements: const <String>['Save'],
          phase: CockpitObservationPhase.afterAction,
        ),
      );
      expect(CockpitStepRecord.fromJson(step.toJson()), step);

      final bundle = CockpitContextBundle(
        manifest: manifest,
        environment: const CockpitEnvironment(
          platform: 'macos',
          flutterVersion: '3.32.0',
          dartVersion: '3.8.0',
        ),
        steps: <CockpitStepRecord>[step],
        observations: <CockpitObservation>[step.observation!],
        acceptanceMarkdown: '# ok',
        handoff: const <String, Object?>{'ready': true},
      );
      expect(CockpitContextBundle.fromJson(bundle.toJson()), bundle);

      final command = CockpitCommand(
        commandId: 'c-1',
        commandType: CockpitCommandType.captureScreenshot,
        locator: const CockpitLocator(cockpitId: 'save'),
        parameters: const <String, Object?>{'a': 1},
        capturePolicy: CockpitCapturePolicy.afterAction,
        captureFailurePolicy: CockpitCaptureFailurePolicy.degradeCommand,
        screenshotRequest: const CockpitScreenshotRequest(
          reason: CockpitScreenshotReason.acceptance,
          name: 'home',
          profile: CockpitCaptureProfile.acceptance,
        ),
      );
      expect(CockpitCommand.fromJson(command.toJson()), command);

      final result = CockpitCommandResult(
        success: false,
        commandId: 'c-1',
        commandType: CockpitCommandType.tap,
        durationMs: 5,
        requestedCaptureProfile: CockpitCaptureProfile.acceptance,
        resolvedCaptureKind: CockpitCaptureKind.flutterView,
        error: CockpitCommandError.timeout(message: 'Timed out'),
      );
      expect(CockpitCommandResult.fromJson(result.toJson()), result);

      final payload = CockpitRemoteArtifactPayload(
        artifact: const CockpitArtifactRef(role: 'img', relativePath: 'a.png'),
        bytes: const <int>[1, 2, 3],
      );
      expect(CockpitRemoteArtifactPayload.fromJson(payload.toJson()), payload);

      const download = CockpitRemoteArtifactDownload(
        artifact: CockpitArtifactRef(role: 'img', relativePath: 'a.png'),
        downloadPath: '/artifacts/a.png',
      );
      expect(
        CockpitRemoteArtifactDownload.fromJson(download.toJson()),
        download,
      );

      final remoteResponse = CockpitRemoteCommandResponse(
        result: result,
        artifactPayloads: <CockpitRemoteArtifactPayload>[payload],
        runtimeSteps: <CockpitStepRecord>[step],
        artifactDownloads: const <CockpitRemoteArtifactDownload>[download],
      );
      expect(
        CockpitRemoteCommandResponse.fromJson(remoteResponse.toJson()),
        remoteResponse,
      );
    });
  });

  group('CockpitSelector symmetry and bounds', () {
    test('normalizes live target ref case on format and parse', () {
      const upper = CockpitLocator(ref: 'A7B9X2');
      final formatted = CockpitSelector.format(upper);
      expect(formatted, ':a7b9x2');
      expect(
        CockpitSelector.parse(formatted),
        const CockpitLocator(ref: 'a7b9x2'),
      );
    });

    test('rejects invalid refs and oversized formatted selectors', () {
      expect(
        () => CockpitSelector.format(const CockpitLocator(ref: 'a')),
        throwsFormatException,
      );
      expect(
        () => CockpitSelector.format(const CockpitLocator(ref: 'bad-ref!')),
        throwsFormatException,
      );
      expect(
        () => CockpitSelector.format(
          CockpitLocator(text: 'x' * (CockpitSelector.maxLength + 1)),
        ),
        throwsFormatException,
      );
    });
  });

  group('CockpitNetworkRedactor structure safety', () {
    const redactor = CockpitNetworkRedactor();

    test('masks JSON keys in place without re-encoding untouched tokens', () {
      const input =
          '{\n  "id": 9007199254740993,\n  "pass\\u0077ord": "s3cr3t",\n  '
          '"nested": {"token": {"a": 1}, "label": "ok"}\n}';
      final output = redactor.body(input, contentType: 'application/json');
      expect(output, contains('9007199254740993'));
      expect(output, contains('\n  "pass\\u0077ord": "********"'));
      expect(output, contains('"token": "********"'));
      expect(output, contains('"label": "ok"'));
      expect(output, isNot(contains('s3cr3t')));
      expect(jsonDecode(output), isA<Map<String, Object?>>());
    });

    test(
      'masks deeply nested JSON past depth 32 without overflowing stack',
      () {
        var payload = '"leaf"';
        for (var i = 0; i < 64; i += 1) {
          payload = '{"k":$payload}';
        }
        final output = redactor.body(payload, contentType: 'application/json');
        expect(jsonDecode(output), isA<Map<String, Object?>>());
        expect(output, contains('"********"'));
      },
    );

    test('malformed JSON with quoted cookie preserves trailing structure', () {
      const broken = '{"cookie": "sid=secret; theme=dark", "ok": true,}';
      final output = redactor.body(broken, contentType: 'application/json');
      expect(output, '{"cookie": "********", "ok": true,}');
      expect(output, isNot(contains('secret')));
    });

    test(
      'truncated JSON redacts quoted secret values containing spaces completely',
      () {
        const closed = '{"password": "alpha beta", "user": "alice",';
        final closedOut = redactor.body(
          closed,
          contentType: 'application/json',
        );
        expect(closedOut, '{"password": "********", "user": "alice",');
        expect(closedOut, isNot(contains('alpha')));
        expect(closedOut, isNot(contains('beta')));

        const unclosed = '{"password": "alpha beta';
        final unclosedOut = redactor.body(
          unclosed,
          contentType: 'application/json',
        );
        expect(unclosedOut, '{"password": "********');
        expect(unclosedOut, isNot(contains('alpha')));
        expect(unclosedOut, isNot(contains('beta')));

        const escaped = '{"secret": "one \\"two\\" three", "ok": ';
        final escapedOut = redactor.body(
          escaped,
          contentType: 'application/json',
        );
        expect(escapedOut, '{"secret": "********", "ok": ');
        expect(escapedOut, isNot(contains('two')));
        expect(escapedOut, isNot(contains('three')));
      },
    );
  });
}

Matcher _formatExceptionAt(String path) => isA<FormatException>().having(
  (error) => error.message.toString(),
  'message',
  contains(path),
);
