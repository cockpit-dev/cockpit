import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_cockpit/flutter_cockpit.dart';
import 'package:flutter_cockpit/src/remote/cockpit_remote_session_endpoint_handler.dart';
import 'package:flutter_cockpit/src/remote/cockpit_remote_session_server.dart';
import 'package:test/test.dart';

void main() {
  group('CockpitRemoteSessionServer security and HTTP hardening', () {
    test('rejects Origin: null when allowedOrigin is unset or set', () async {
      for (final allowedOrigin in <String?>[
        null,
        'https://trusted.example',
        'null',
      ]) {
        final server = _createServer(allowedOrigin: allowedOrigin);
        await server.start();
        addTearDown(server.close);

        final response = await _sendRawHttpRequest(
          port: server.baseUri!.port,
          rawRequest:
              'GET /cockpit/ping HTTP/1.1\r\n'
              'Host: 127.0.0.1:${server.baseUri!.port}\r\n'
              'Origin: null\r\n'
              'Connection: close\r\n\r\n',
        );
        expect(response.statusCode, HttpStatus.forbidden);
        expect(response.jsonBody['error'], 'originNotAllowed');
      }
    });

    test(
      'sets CORS headers and handles OPTIONS preflight when allowedOrigin matches',
      () async {
        final server = _createServer(
          allowedOrigin: 'https://trusted.example',
          authToken: 'secret-token',
        );
        await server.start();
        addTearDown(server.close);

        final preflight = await _sendRawHttpRequest(
          port: server.baseUri!.port,
          rawRequest:
              'OPTIONS /cockpit/ping HTTP/1.1\r\n'
              'Host: 127.0.0.1:${server.baseUri!.port}\r\n'
              'Origin: https://trusted.example\r\n'
              'Connection: close\r\n\r\n',
        );
        expect(preflight.statusCode, HttpStatus.noContent);
        expect(
          preflight.headers['access-control-allow-origin'],
          'https://trusted.example',
        );
        expect(preflight.headers['vary'], 'Origin');
        expect(
          preflight.headers['access-control-allow-methods'],
          'GET, POST, PUT, OPTIONS',
        );
        expect(
          preflight.headers['access-control-allow-headers'],
          'Authorization, Content-Type, X-Cockpit-Token',
        );

        final authorized = await _sendRawHttpRequest(
          port: server.baseUri!.port,
          rawRequest:
              'GET /cockpit/ping HTTP/1.1\r\n'
              'Host: 127.0.0.1:${server.baseUri!.port}\r\n'
              'Origin: https://trusted.example\r\n'
              'Authorization: Bearer secret-token\r\n'
              'Connection: close\r\n\r\n',
        );
        expect(authorized.statusCode, HttpStatus.ok);
        expect(
          authorized.headers['access-control-allow-origin'],
          'https://trusted.example',
        );
        expect(authorized.headers['vary'], 'Origin');
      },
    );

    test('validates Host header against loopback and valid ports', () async {
      final server = _createServer();
      await server.start();
      addTearDown(server.close);
      final port = server.baseUri!.port;

      for (final allowedHost in <String>[
        '127.0.0.1',
        '127.0.0.1:$port',
        'localhost:$port',
        '[::1]:$port',
      ]) {
        final response = await _sendRawHttpRequest(
          port: port,
          rawRequest:
              'GET /cockpit/ping HTTP/1.1\r\n'
              'Host: $allowedHost\r\n'
              'Connection: close\r\n\r\n',
        );
        expect(response.statusCode, HttpStatus.ok, reason: allowedHost);
      }

      for (final invalidHost in <String>[
        'evil.example',
        '127.0.0.1:99999',
        '127.0.0.1:abc',
        '127.0.0.1:80:90',
        '[::1]extra',
      ]) {
        final response = await _sendRawHttpRequest(
          port: port,
          rawRequest:
              'GET /cockpit/ping HTTP/1.1\r\n'
              'Host: $invalidHost\r\n'
              'Connection: close\r\n\r\n',
        );
        expect(response.statusCode, HttpStatus.forbidden, reason: invalidHost);
        expect(response.jsonBody['error'], 'invalidHost', reason: invalidHost);
      }
    });

    test(
      'enforces application/json Content-Type on POST with non-empty body',
      () async {
        final server = _createServer();
        await server.start();
        addTearDown(server.close);
        final port = server.baseUri!.port;

        final plainText = await _sendRawHttpRequest(
          port: port,
          rawRequest:
              'POST /cockpit/commands/execute HTTP/1.1\r\n'
              'Host: 127.0.0.1:$port\r\n'
              'Content-Type: text/plain\r\n'
              'Content-Length: 2\r\n'
              'Connection: close\r\n\r\n'
              '{}',
        );
        expect(plainText.statusCode, HttpStatus.unsupportedMediaType);
        expect(plainText.jsonBody['error'], 'unsupportedMediaType');

        final missingContentTypeFixed = await _sendRawHttpRequest(
          port: port,
          rawRequest:
              'POST /cockpit/commands/execute HTTP/1.1\r\n'
              'Host: 127.0.0.1:$port\r\n'
              'Content-Length: 2\r\n'
              'Connection: close\r\n\r\n'
              '{}',
        );
        expect(
          missingContentTypeFixed.statusCode,
          HttpStatus.unsupportedMediaType,
        );

        final missingContentTypeChunked = await _sendRawHttpRequest(
          port: port,
          rawRequest:
              'POST /cockpit/commands/execute HTTP/1.1\r\n'
              'Host: 127.0.0.1:$port\r\n'
              'Transfer-Encoding: chunked\r\n'
              'Connection: close\r\n\r\n'
              '2\r\n{}\r\n0\r\n\r\n',
        );
        expect(
          missingContentTypeChunked.statusCode,
          HttpStatus.unsupportedMediaType,
        );

        final emptyPost = await _sendRawHttpRequest(
          port: port,
          rawRequest:
              'POST /cockpit/recording/stop HTTP/1.1\r\n'
              'Host: 127.0.0.1:$port\r\n'
              'Content-Length: 0\r\n'
              'Connection: close\r\n\r\n',
        );
        expect(emptyPost.statusCode, isNot(HttpStatus.unsupportedMediaType));
      },
    );

    test(
      'responds 413 with Connection: close without draining oversized body',
      () async {
        final server = _createServer();
        await server.start();
        addTearDown(server.close);
        final port = server.baseUri!.port;

        final socket = await Socket.connect('127.0.0.1', port);
        addTearDown(socket.destroy);
        socket.write(
          'POST /cockpit/commands/execute HTTP/1.1\r\n'
          'Host: 127.0.0.1:$port\r\n'
          'Content-Type: application/json\r\n'
          'Content-Length: 5000000\r\n'
          '\r\n',
        );
        await socket.flush();

        final response = await _readRawHttpResponse(
          socket,
        ).timeout(const Duration(seconds: 2));
        expect(response.statusCode, HttpStatus.requestEntityTooLarge);
        expect(response.jsonBody['error'], 'requestTooLarge');
        expect(response.headers['connection']?.toLowerCase(), 'close');
      },
    );

    test(
      'responds 413 with Connection: close for oversized chunked body',
      () async {
        final server = _createServer();
        await server.start();
        addTearDown(server.close);
        final port = server.baseUri!.port;

        final socket = await Socket.connect('127.0.0.1', port);
        addTearDown(socket.destroy);
        final chunk = List<int>.filled(64 * 1024, 0x61);
        final chunkHeader = '${chunk.length.toRadixString(16)}\r\n';
        socket.write(
          'POST /cockpit/commands/execute HTTP/1.1\r\n'
          'Host: 127.0.0.1:$port\r\n'
          'Content-Type: application/json\r\n'
          'Transfer-Encoding: chunked\r\n'
          '\r\n',
        );
        for (var i = 0; i < 17; i += 1) {
          socket.write(chunkHeader);
          socket.add(chunk);
          socket.write('\r\n');
        }
        await socket.flush();

        final response = await _readRawHttpResponse(
          socket,
        ).timeout(const Duration(seconds: 2));
        expect(response.statusCode, HttpStatus.requestEntityTooLarge);
        expect(response.jsonBody['error'], 'requestTooLarge');
        expect(response.headers['connection']?.toLowerCase(), 'close');
      },
    );

    test(
      'enforces strict Bearer prefix and rejects duplicate headers cleanly',
      () async {
        final server = _createServer(authToken: 'secret-token');
        await server.start();
        addTearDown(server.close);
        final port = server.baseUri!.port;

        final rawTokenAuth = await _sendRawHttpRequest(
          port: port,
          rawRequest:
              'GET /cockpit/ping HTTP/1.1\r\n'
              'Host: 127.0.0.1:$port\r\n'
              'Authorization: secret-token\r\n'
              'Connection: close\r\n\r\n',
        );
        expect(rawTokenAuth.statusCode, HttpStatus.unauthorized);

        final basicAuth = await _sendRawHttpRequest(
          port: port,
          rawRequest:
              'GET /cockpit/ping HTTP/1.1\r\n'
              'Host: 127.0.0.1:$port\r\n'
              'Authorization: Basic secret-token\r\n'
              'Connection: close\r\n\r\n',
        );
        expect(basicAuth.statusCode, HttpStatus.unauthorized);

        final duplicateOrigin = await _sendRawHttpRequest(
          port: port,
          rawRequest:
              'GET /cockpit/ping HTTP/1.1\r\n'
              'Host: 127.0.0.1:$port\r\n'
              'Origin: https://a.example\r\n'
              'Origin: https://b.example\r\n'
              'Connection: close\r\n\r\n',
        );
        expect(duplicateOrigin.statusCode, HttpStatus.badRequest);
        expect(duplicateOrigin.jsonBody['error'], 'invalidHeaders');

        // dart:io collapses duplicate Host headers before invoking user code,
        // so this validates the request never triggers a 500 HttpException.
        final duplicateHost = await _sendRawHttpRequest(
          port: port,
          rawRequest:
              'GET /cockpit/ping HTTP/1.1\r\n'
              'Host: 127.0.0.1:$port\r\n'
              'Host: localhost:$port\r\n'
              'Connection: close\r\n\r\n',
        );
        expect(duplicateHost.statusCode, HttpStatus.unauthorized);
        expect(duplicateHost.jsonBody['error'], 'unauthorized');

        // dart:io may join duplicate Content-Type lines into one invalid value,
        // so either 400 invalidHeaders or 415 unsupportedMediaType is returned
        // (never a 500 HttpException).
        final duplicateContentType = await _sendRawHttpRequest(
          port: port,
          rawRequest:
              'POST /cockpit/commands/execute HTTP/1.1\r\n'
              'Host: 127.0.0.1:$port\r\n'
              'Authorization: Bearer secret-token\r\n'
              'Content-Type: application/json\r\n'
              'Content-Type: text/plain\r\n'
              'Content-Length: 0\r\n'
              'Connection: close\r\n\r\n',
        );
        expect(
          duplicateContentType.statusCode,
          anyOf(HttpStatus.badRequest, HttpStatus.unsupportedMediaType),
        );
        expect(
          duplicateContentType.jsonBody['error'],
          anyOf('invalidHeaders', 'unsupportedMediaType'),
        );

        final duplicateToken = await _sendRawHttpRequest(
          port: port,
          rawRequest:
              'GET /cockpit/ping HTTP/1.1\r\n'
              'Host: 127.0.0.1:$port\r\n'
              'X-Cockpit-Token: secret-token\r\n'
              'X-Cockpit-Token: other-token\r\n'
              'Connection: close\r\n\r\n',
        );
        expect(duplicateToken.statusCode, HttpStatus.unauthorized);
        expect(duplicateToken.jsonBody['error'], 'unauthorized');

        final duplicateAuth = await _sendRawHttpRequest(
          port: port,
          rawRequest:
              'GET /cockpit/ping HTTP/1.1\r\n'
              'Host: 127.0.0.1:$port\r\n'
              'Authorization: Bearer secret-token\r\n'
              'Authorization: Bearer other-token\r\n'
              'Connection: close\r\n\r\n',
        );
        expect(duplicateAuth.statusCode, HttpStatus.unauthorized);
        expect(duplicateAuth.jsonBody['error'], 'unauthorized');
      },
    );

    test(
      'times out stalled request body with 408 and rejects invalid timeout',
      () async {
        expect(
          () => _createServer(bodyReadTimeout: Duration.zero),
          throwsArgumentError,
        );

        final server = _createServer(
          bodyReadTimeout: const Duration(milliseconds: 50),
        );
        await server.start();
        addTearDown(server.close);
        final port = server.baseUri!.port;

        final socket = await Socket.connect('127.0.0.1', port);
        addTearDown(socket.destroy);
        socket.write(
          'POST /cockpit/commands/execute HTTP/1.1\r\n'
          'Host: 127.0.0.1:$port\r\n'
          'Content-Type: application/json\r\n'
          'Transfer-Encoding: chunked\r\n'
          '\r\n',
        );
        await socket.flush();

        final response = await _readRawHttpResponse(
          socket,
        ).timeout(const Duration(seconds: 2));
        expect(response.statusCode, HttpStatus.requestTimeout);
        expect(response.jsonBody['error'], 'requestTimeout');
        expect(response.headers['connection']?.toLowerCase(), 'close');
      },
    );

    test(
      'compacts framework nulls while preserving explicit nulls in user payloads',
      () {
        final compacted =
            cockpitCompactRemoteJsonValue(<String, Object?>{
                  'currentRouteName': null,
                  'result': <String, Object?>{
                    'success': true,
                    'snapshot': <String, Object?>{'degradationReason': null},
                    'appState': <String, Object?>{
                      'selectedId': null,
                      'nested': <String, Object?>{'error': null},
                      'items': <Object?>[
                        <String, Object?>{'label': null},
                        null,
                      ],
                    },
                    'actionResult': <String, Object?>{'value': null},
                  },
                  'world': <String, Object?>{'flag': null},
                })
                as Map<String, Object?>;

        expect(compacted.containsKey('currentRouteName'), isFalse);
        final result = compacted['result'] as Map<String, Object?>;
        final snapshot = result['snapshot'] as Map<String, Object?>;
        expect(snapshot.containsKey('degradationReason'), isFalse);
        final appState = result['appState'] as Map<String, Object?>;
        expect(appState.containsKey('selectedId'), isTrue);
        expect(appState['selectedId'], isNull);
        expect(
          (appState['nested'] as Map<String, Object?>).containsKey('error'),
          isTrue,
        );
        expect(
          ((appState['items'] as List<Object?>).first as Map<String, Object?>)
              .containsKey('label'),
          isTrue,
        );
        expect(
          (result['actionResult'] as Map<String, Object?>).containsKey('value'),
          isTrue,
        );
        expect(
          (compacted['world'] as Map<String, Object?>).containsKey('flag'),
          isTrue,
        );
      },
    );
  });

  group('CockpitRemoteSessionEndpointHandler hardening', () {
    test(
      'serializes concurrent command execution so steps are not wiped',
      () async {
        final pendingSteps = <CockpitStepRecord>[];
        final events = <String>[];
        final firstStarted = Completer<void>();
        final releaseFirst = Completer<void>();

        final handler = CockpitRemoteSessionEndpointHandler(
          configuration: const CockpitRemoteSessionConfiguration(
            enabled: true,
            autoStart: false,
            host: '127.0.0.1',
            port: 0,
            routePrefix: '/cockpit',
          ),
          statusProvider: () async => _dummyStatus(),
          snapshotProvider: ({required options}) =>
              CockpitSnapshot(routeName: '/'),
          commandExecutor: (command) async {
            events.add('start:${command.commandId}');
            if (command.commandId == 'cmd-1') {
              firstStarted.complete();
              await releaseFirst.future;
            }
            pendingSteps.add(
              CockpitStepRecord(
                index: 0,
                actionType: 'tap',
                actionArgs: <String, Object?>{'commandId': command.commandId},
                observedAt: DateTime.utc(2026),
              ),
            );
            events.add('end:${command.commandId}');
            return CockpitCommandExecution(
              result: CockpitCommandResult(
                success: true,
                commandId: command.commandId,
                commandType: command.commandType,
                durationMs: 1,
              ),
            );
          },
          runtimeStepDrainer: ({required clear}) {
            final copy = List<CockpitStepRecord>.of(pendingSteps);
            if (clear) {
              pendingSteps.clear();
            }
            return copy;
          },
          startRecording: _unusedStartRecording,
          stopRecording: _unusedStopRecording,
        );
        addTearDown(handler.close);

        final first = handler.handle(
          CockpitRemoteSessionEndpointRequest(
            method: 'POST',
            uri: Uri.parse('http://127.0.0.1/cockpit/commands/execute'),
            jsonBody: CockpitCommand(
              commandId: 'cmd-1',
              commandType: CockpitCommandType.describeApp,
            ).toJson(),
          ),
        );
        await firstStarted.future;

        final second = handler.handle(
          CockpitRemoteSessionEndpointRequest(
            method: 'POST',
            uri: Uri.parse('http://127.0.0.1/cockpit/commands/execute'),
            jsonBody: CockpitCommand(
              commandId: 'cmd-2',
              commandType: CockpitCommandType.describeApp,
            ).toJson(),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(events, <String>['start:cmd-1']);

        releaseFirst.complete();
        final responses = await Future.wait([first, second]);

        expect(events, <String>[
          'start:cmd-1',
          'end:cmd-1',
          'start:cmd-2',
          'end:cmd-2',
        ]);
        final firstSteps =
            responses[0].jsonBody!['runtimeSteps'] as List<Object?>;
        final secondSteps =
            responses[1].jsonBody!['runtimeSteps'] as List<Object?>;
        expect(
          ((firstSteps.single as Map<String, Object?>)['actionArgs']
              as Map<String, Object?>)['commandId'],
          'cmd-1',
        );
        expect(
          ((secondSteps.single as Map<String, Object?>)['actionArgs']
              as Map<String, Object?>)['commandId'],
          'cmd-2',
        );
      },
    );

    test(
      'guards recording stop and close awaits in-flight start operations',
      () async {
        final startRecordingCompleter = Completer<CockpitRecordingSession>();
        final stopRecordingCompleter = Completer<CockpitRecordingResult>();
        final startPerformanceCompleter =
            Completer<CockpitPerformanceCaptureSession>();
        var stopRecordingCalls = 0;
        var stopPerformanceCalls = 0;
        final recordingStarted = Completer<void>();

        final handler = CockpitRemoteSessionEndpointHandler(
          configuration: const CockpitRemoteSessionConfiguration(
            enabled: true,
            autoStart: false,
            host: '127.0.0.1',
            port: 0,
            routePrefix: '/cockpit',
          ),
          statusProvider: () async => _dummyStatus(),
          snapshotProvider: ({required options}) =>
              CockpitSnapshot(routeName: '/'),
          commandExecutor: (command) async => throw UnimplementedError(),
          startRecording: (request) {
            recordingStarted.complete();
            return startRecordingCompleter.future;
          },
          stopRecording: () {
            stopRecordingCalls += 1;
            return stopRecordingCompleter.future;
          },
          startPerformance: (request) {
            return startPerformanceCompleter.future;
          },
          stopPerformance: () async {
            stopPerformanceCalls += 1;
            return _dummyPerformanceReport();
          },
        );

        final startRecFuture = handler.handle(
          CockpitRemoteSessionEndpointRequest(
            method: 'POST',
            uri: Uri.parse('http://127.0.0.1/cockpit/recording/start'),
            jsonBody: const CockpitRecordingRequest(
              purpose: CockpitRecordingPurpose.acceptance,
              name: 'rec-race',
            ).toJson(),
          ),
        );
        await recordingStarted.future;

        final stopDuringStart = await handler.handle(
          CockpitRemoteSessionEndpointRequest(
            method: 'POST',
            uri: Uri.parse('http://127.0.0.1/cockpit/recording/stop'),
          ),
        );
        expect(stopDuringStart.statusCode, HttpStatus.internalServerError);
        expect(stopRecordingCalls, 0);

        final closeFuture = handler.close();
        startRecordingCompleter.complete(
          const CockpitRecordingSession(
            request: CockpitRecordingRequest(
              purpose: CockpitRecordingPurpose.acceptance,
              name: 'rec-race',
            ),
            state: CockpitRecordingState.recording,
          ),
        );
        await startRecFuture;
        await Future<void>.delayed(Duration.zero);

        expect(stopRecordingCalls, 1);

        final concurrentStop = await handler.handle(
          CockpitRemoteSessionEndpointRequest(
            method: 'POST',
            uri: Uri.parse('http://127.0.0.1/cockpit/recording/stop'),
          ),
        );
        expect(concurrentStop.statusCode, HttpStatus.internalServerError);
        expect(stopRecordingCalls, 1);

        stopRecordingCompleter.complete(
          CockpitRecordingResult(
            state: CockpitRecordingState.completed,
            purpose: CockpitRecordingPurpose.acceptance,
            recordingKind: CockpitRecordingKind.nativeScreen,
          ),
        );
        await closeFuture;
        expect(stopPerformanceCalls, 0);

        // Verify close also awaits an in-flight performance start and stops it.
        final localPerfCompleter = Completer<void>();
        final perfHandler = CockpitRemoteSessionEndpointHandler(
          configuration: const CockpitRemoteSessionConfiguration(
            enabled: true,
            autoStart: false,
            host: '127.0.0.1',
            port: 0,
            routePrefix: '/cockpit',
          ),
          statusProvider: () async => _dummyStatus(),
          snapshotProvider: ({required options}) =>
              CockpitSnapshot(routeName: '/'),
          commandExecutor: (command) async => throw UnimplementedError(),
          startRecording: _unusedStartRecording,
          stopRecording: _unusedStopRecording,
          startPerformance: (request) {
            localPerfCompleter.complete();
            return startPerformanceCompleter.future;
          },
          stopPerformance: () async {
            stopPerformanceCalls += 1;
            return _dummyPerformanceReport();
          },
        );

        final startPerfFuture = perfHandler.handle(
          CockpitRemoteSessionEndpointRequest(
            method: 'POST',
            uri: Uri.parse('http://127.0.0.1/cockpit/performance/start'),
            jsonBody: CockpitPerformanceCaptureRequest(name: 'perf').toJson(),
          ),
        );
        await localPerfCompleter.future;

        final closePerfFuture = perfHandler.close();
        startPerformanceCompleter.complete(
          CockpitPerformanceCaptureSession(
            request: CockpitPerformanceCaptureRequest(name: 'perf'),
            startedAt: DateTime.utc(2026),
            buildMode: 'debug',
          ),
        );
        await startPerfFuture;
        await closePerfFuture;
        expect(stopPerformanceCalls, 1);
      },
    );

    test(
      'creates per-launchId temp dir with monotonic filenames and cleans it on close',
      () async {
        final handler = CockpitRemoteSessionEndpointHandler(
          configuration: const CockpitRemoteSessionConfiguration(
            enabled: true,
            autoStart: false,
            host: '127.0.0.1',
            port: 0,
            routePrefix: '/cockpit',
            launchId: 'launch/42',
          ),
          statusProvider: () async => _dummyStatus(),
          snapshotProvider: ({required options}) =>
              CockpitSnapshot(routeName: '/'),
          commandExecutor: (command) async => CockpitCommandExecution(
            result: CockpitCommandResult(
              success: true,
              commandId: command.commandId,
              commandType: command.commandType,
              durationMs: 1,
              artifacts: <CockpitArtifactRef>[
                CockpitArtifactRef(
                  role: 'screenshot',
                  relativePath: 'shots/${command.commandId}.png',
                ),
              ],
            ),
            artifactPayloads: <String, List<int>>{
              'shots/${command.commandId}.png': <int>[1, 2, 3],
            },
          ),
          startRecording: _unusedStartRecording,
          stopRecording: _unusedStopRecording,
        );

        final first = await handler.handle(
          CockpitRemoteSessionEndpointRequest(
            method: 'POST',
            uri: Uri.parse('http://127.0.0.1/cockpit/commands/execute'),
            jsonBody: CockpitCommand(
              commandId: 'one',
              commandType: CockpitCommandType.captureScreenshot,
            ).toJson(),
          ),
        );
        final second = await handler.handle(
          CockpitRemoteSessionEndpointRequest(
            method: 'POST',
            uri: Uri.parse('http://127.0.0.1/cockpit/commands/execute'),
            jsonBody: CockpitCommand(
              commandId: 'two',
              commandType: CockpitCommandType.captureScreenshot,
            ).toJson(),
          ),
        );

        expect(first.statusCode, HttpStatus.ok);
        expect(second.statusCode, HttpStatus.ok);

        final matchingDirs = Directory.systemTemp
            .listSync()
            .whereType<Directory>()
            .where((dir) => dir.path.contains('flutter_cockpit_remote_42_'))
            .toList(growable: false);
        expect(matchingDirs, hasLength(1));
        final files =
            matchingDirs.single
                .listSync()
                .whereType<File>()
                .map((file) => file.uri.pathSegments.last)
                .toList(growable: false)
              ..sort();
        expect(files, hasLength(2));
        expect(files[0], startsWith('000001_'));
        expect(files[1], startsWith('000002_'));

        await handler.close();
        expect(matchingDirs.single.existsSync(), isFalse);
      },
    );

    test('invokes onCommandTimeout without masking timeout response', () async {
      final reasons = <String>[];
      final handler = CockpitRemoteSessionEndpointHandler(
        configuration: const CockpitRemoteSessionConfiguration(
          enabled: true,
          autoStart: false,
          host: '127.0.0.1',
          port: 0,
          routePrefix: '/cockpit',
        ),
        statusProvider: () async => _dummyStatus(),
        snapshotProvider: ({required options}) =>
            CockpitSnapshot(routeName: '/'),
        commandExecutor: (_) => Completer<CockpitCommandExecution>().future,
        startRecording: _unusedStartRecording,
        stopRecording: _unusedStopRecording,
        onCommandTimeout: (reason) {
          reasons.add(reason);
          throw StateError('listener failure');
        },
      );
      addTearDown(handler.close);

      final response = await handler.handle(
        CockpitRemoteSessionEndpointRequest(
          method: 'POST',
          uri: Uri.parse('http://127.0.0.1/cockpit/commands/execute'),
          jsonBody: CockpitCommand(
            commandId: 'slow-cmd',
            commandType: CockpitCommandType.describeApp,
            timeoutMs: 20,
          ).toJson(),
        ),
      );

      expect(response.statusCode, HttpStatus.ok);
      final result = response.jsonBody!['result'] as Map<String, Object?>;
      expect(result['success'], isFalse);
      expect((result['error'] as Map<String, Object?>)['code'], 'timeout');
      expect(reasons, hasLength(1));
      expect(reasons.single, contains('slow-cmd'));
    });
  });
}

CockpitRemoteSessionServer _createServer({
  String? allowedOrigin,
  String authToken = '',
  Duration bodyReadTimeout = const Duration(seconds: 10),
}) {
  return CockpitRemoteSessionServer(
    configuration: CockpitRemoteSessionConfiguration(
      enabled: true,
      autoStart: false,
      host: '127.0.0.1',
      port: 0,
      routePrefix: '/cockpit',
      allowedOrigin: allowedOrigin,
      authToken: authToken,
    ),
    bodyReadTimeout: bodyReadTimeout,
    statusProvider: () async => _dummyStatus(),
    snapshotProvider: ({required options}) => CockpitSnapshot(routeName: '/'),
    commandExecutor: (_) async => throw UnimplementedError(),
    startRecording: _unusedStartRecording,
    stopRecording: _unusedStopRecording,
  );
}

Future<CockpitRecordingSession> _unusedStartRecording(
  CockpitRecordingRequest request,
) async => throw UnimplementedError();

Future<CockpitRecordingResult> _unusedStopRecording() async =>
    throw UnimplementedError();

CockpitPerformanceReport _dummyPerformanceReport() {
  final startedAt = DateTime.utc(2026);
  return CockpitPerformanceReport(
    startedAt: startedAt,
    finishedAt: startedAt,
    durationUs: 0,
    durationMs: 0,
    platform: 'macOS',
    buildMode: 'debug',
    mode: CockpitPerformanceMode.light,
    stepId: 'perf',
    summary: CockpitPerformanceSummary.fromFrames(
      const <CockpitPerformanceFrame>[],
      frameBudgetUs: 16667,
    ),
  );
}

CockpitRemoteSessionStatus _dummyStatus() {
  return CockpitRemoteSessionStatus(
    sessionId: 'hardening-session',
    platform: 'macOS',
    transportType: 'remoteHttp',
    currentRouteName: '/',
    capabilities: CockpitCapabilities(
      platform: 'macOS',
      transportType: 'remoteHttp',
      supportsInAppControl: true,
      supportsFlutterViewCapture: true,
      supportsNativeScreenCapture: false,
      supportsHostAutomation: false,
    ),
    recordingCapabilities: CockpitRecordingCapabilities(
      supportsNativeRecording: false,
      preferredAcceptanceRecordingKind: CockpitRecordingKind.nativeScreen,
    ),
    snapshot: CockpitSnapshot(routeName: '/'),
  );
}

final class _RawHttpResponse {
  const _RawHttpResponse({
    required this.statusCode,
    required this.headers,
    required this.body,
  });

  final int statusCode;
  final Map<String, String> headers;
  final String body;

  Map<String, Object?> get jsonBody =>
      Map<String, Object?>.from(jsonDecode(body) as Map<Object?, Object?>);
}

Future<_RawHttpResponse> _sendRawHttpRequest({
  required int port,
  required String rawRequest,
}) async {
  final socket = await Socket.connect('127.0.0.1', port);
  try {
    socket.write(rawRequest);
    await socket.flush();
    return await _readRawHttpResponse(socket);
  } finally {
    socket.destroy();
  }
}

Future<_RawHttpResponse> _readRawHttpResponse(Socket socket) async {
  final bytes = <int>[];
  await for (final chunk in socket) {
    bytes.addAll(chunk);
  }
  final text = utf8.decode(bytes);
  final separator = text.indexOf('\r\n\r\n');
  final headerBlock = separator == -1 ? text : text.substring(0, separator);
  final rawBody = separator == -1 ? '' : text.substring(separator + 4);
  final lines = headerBlock.split('\r\n');
  final statusParts = lines.first.split(' ');
  final headers = <String, String>{};
  for (final line in lines.skip(1)) {
    final colon = line.indexOf(':');
    if (colon == -1) continue;
    headers[line.substring(0, colon).trim().toLowerCase()] = line
        .substring(colon + 1)
        .trim();
  }
  final body =
      headers['transfer-encoding']?.toLowerCase().contains('chunked') == true
      ? _decodeChunkedBody(rawBody)
      : rawBody;
  return _RawHttpResponse(
    statusCode: int.parse(statusParts[1]),
    headers: headers,
    body: body,
  );
}

String _decodeChunkedBody(String rawBody) {
  final buffer = StringBuffer();
  var offset = 0;
  while (offset < rawBody.length) {
    final lineEnd = rawBody.indexOf('\r\n', offset);
    if (lineEnd == -1) break;
    final length = int.parse(
      rawBody.substring(offset, lineEnd).trim(),
      radix: 16,
    );
    if (length == 0) break;
    final start = lineEnd + 2;
    buffer.write(rawBody.substring(start, start + length));
    offset = start + length + 2;
  }
  return buffer.toString();
}
