import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:cockpit/cockpit.dart';
import 'package:image/image.dart' as img;
import 'package:test/test.dart';

void main() {
  test(
    'remote automation adapter exposes capabilities and executes commands',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
      });

      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        switch ((request.method, request.uri.path)) {
          case ('GET', '/health'):
            request.response.write(
              jsonEncode(
                CockpitRemoteSessionStatus(
                  sessionId: 'adapter-demo',
                  platform: 'ios',
                  transportType: 'remoteHttp',
                  currentRouteName: '/home',
                  capabilities: CockpitCapabilities(
                    platform: 'ios',
                    transportType: 'remoteHttp',
                    supportsInAppControl: true,
                    supportsFlutterViewCapture: true,
                    supportsNativeScreenCapture: true,
                    supportsHostAutomation: false,
                    supportedCommands: <CockpitCommandType>[
                      CockpitCommandType.tap,
                    ],
                    supportedLocatorStrategies: CockpitLocatorKind.values,
                  ),
                  recordingCapabilities: CockpitRecordingCapabilities(
                    supportsNativeRecording: true,
                    preferredAcceptanceRecordingKind:
                        CockpitRecordingKind.nativeScreen,
                  ),
                  snapshot: CockpitSnapshot(routeName: '/home'),
                ).toJson(),
              ),
            );
          case ('POST', '/commands/execute'):
            request.response.write(
              jsonEncode(
                CockpitRemoteCommandResponse(
                  result: CockpitCommandResult(
                    success: true,
                    commandId: 'tap-open',
                    commandType: CockpitCommandType.tap,
                    durationMs: 21,
                    snapshot: CockpitSnapshot(routeName: '/form').toJson(),
                  ),
                  artifactPayloads: const <CockpitRemoteArtifactPayload>[
                    CockpitRemoteArtifactPayload(
                      artifact: CockpitArtifactRef(
                        role: 'screenshot',
                        relativePath: 'screenshots/form_after_action.png',
                      ),
                      bytes: <int>[2, 4, 6],
                    ),
                  ],
                ).toJson(),
              ),
            );
          default:
            request.response.statusCode = HttpStatus.notFound;
            request.response.write(
              jsonEncode(const <String, Object?>{'error': 'notFound'}),
            );
        }
        await request.response.close();
      });

      final client = CockpitRemoteSessionClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
      );
      final adapter = CockpitRemoteAutomationAdapter(
        client: client,
        workspaceRoot: Directory.current.path,
      );

      final capabilities = await adapter.describeCapabilities();
      final execution = await adapter.execute(
        CockpitCommand(
          commandId: 'tap-open',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(cockpitId: 'open_form_button'),
        ),
      );

      expect(capabilities.transportType, 'remoteHttp');
      expect(execution.result.success, isTrue);
      expect(execution.result.snapshot?['routeName'], '/form');
      expect(
        execution.artifactPayloads['screenshots/form_after_action.png'],
        <int>[2, 4, 6],
      );
    },
  );

  test('remote automation adapter aborts its active HTTP command', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final requestStarted = Completer<void>();
    final releaseResponse = Completer<void>();
    addTearDown(() async {
      if (!releaseResponse.isCompleted) {
        releaseResponse.complete();
      }
      await server.close(force: true);
    });

    server.listen((request) async {
      requestStarted.complete();
      await releaseResponse.future;
      try {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode(
            CockpitCommandResult(
              success: true,
              commandId: 'stalled-command',
              commandType: CockpitCommandType.waitFor,
              durationMs: 1,
            ).toJson(),
          ),
        );
        await request.response.close();
      } on Object {
        // The client intentionally closes the request during cancellation.
      }
    });

    final adapter = CockpitRemoteAutomationAdapter(
      client: CockpitRemoteSessionClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
      ),
      workspaceRoot: Directory.current.path,
    );
    final execution = adapter.execute(
      CockpitCommand(
        commandId: 'stalled-command',
        commandType: CockpitCommandType.waitFor,
        locator: const CockpitLocator(route: '/never'),
        timeoutMs: 500,
      ),
    );
    await requestStarted.future;

    final cancellationExpectation = expectLater(
      execution,
      throwsA(isA<CockpitRemoteCommandCancelledException>()),
    );
    await adapter.abortActiveOperation();
    await cancellationExpectation;
  });

  test('remote adapter compares Flutter-view screenshots locally', () async {
    final workspace = await Directory.systemTemp.createTemp(
      'cockpit-remote-visual-',
    );
    final baseline = File('${workspace.path}/baselines/settings.png');
    await baseline.parent.create(recursive: true);
    final image = img.Image(width: 2, height: 2);
    img.fill(image, color: img.ColorRgb8(20, 80, 120));
    final png = img.encodePng(image);
    await baseline.writeAsBytes(png);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() async {
      await server.close(force: true);
      await workspace.delete(recursive: true);
    });

    server.listen((request) async {
      request.response.headers.contentType = ContentType.json;
      if (request.method == 'GET' && request.uri.path == '/health') {
        request.response.write(
          jsonEncode(
            CockpitRemoteSessionStatus(
              sessionId: 'visual-demo',
              platform: 'macos',
              transportType: 'remoteHttp',
              currentRouteName: '/settings',
              capabilities: CockpitCapabilities(
                platform: 'macos',
                transportType: 'remoteHttp',
                supportsInAppControl: true,
                supportsFlutterViewCapture: true,
                supportsNativeScreenCapture: false,
                supportsHostAutomation: false,
                supportedCommands: <CockpitCommandType>[
                  CockpitCommandType.captureScreenshot,
                ],
              ),
              recordingCapabilities: CockpitRecordingCapabilities(
                supportsNativeRecording: false,
              ),
              snapshot: CockpitSnapshot(routeName: '/settings'),
            ).toJson(),
          ),
        );
      } else if (request.method == 'POST' &&
          request.uri.path == '/commands/execute') {
        final body = jsonDecode(await utf8.decoder.bind(request).join());
        final command = CockpitCommand.fromJson(
          Map<String, Object?>.from(body as Map<Object?, Object?>),
        );
        expect(command.commandType, CockpitCommandType.captureScreenshot);
        expect(
          command.screenshotRequest?.profile,
          CockpitCaptureProfile.flutterPreferred,
        );
        request.response.write(
          jsonEncode(
            CockpitRemoteCommandResponse(
              result: CockpitCommandResult(
                success: true,
                commandId: command.commandId,
                commandType: command.commandType,
                durationMs: 3,
                artifacts: const <CockpitArtifactRef>[
                  CockpitArtifactRef(
                    role: 'screenshot',
                    relativePath: 'screenshots/settings.png',
                  ),
                ],
                requestedCaptureProfile: CockpitCaptureProfile.flutterPreferred,
                resolvedCaptureKind: CockpitCaptureKind.flutterView,
              ),
              artifactPayloads: <CockpitRemoteArtifactPayload>[
                CockpitRemoteArtifactPayload(
                  artifact: const CockpitArtifactRef(
                    role: 'screenshot',
                    relativePath: 'screenshots/settings.png',
                  ),
                  bytes: png,
                ),
              ],
            ).toJson(),
          ),
        );
      } else {
        request.response.statusCode = HttpStatus.notFound;
      }
      await request.response.close();
    });

    final adapter = CockpitRemoteAutomationAdapter(
      client: CockpitRemoteSessionClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
      ),
      workspaceRoot: workspace.path,
    );
    final capabilities = await adapter.describeCapabilities();
    final execution = await adapter.execute(
      CockpitCommand(
        commandId: 'settings-visual',
        commandType: CockpitCommandType.assertScreenshot,
        parameters: const <String, Object?>{
          'baseline': 'baselines/settings.png',
          'pixelTolerance': 0.1,
          'maxDifferingPixelRatio': 0.01,
          'artifactName': 'settings',
        },
      ),
    );

    expect(
      capabilities.supportedCommands,
      contains(CockpitCommandType.assertScreenshot),
    );
    expect(execution.result.success, isTrue);
    expect(execution.result.snapshot?['adapter'], 'flutterViewVisual');
    expect(
      execution.result.artifacts.map((artifact) => artifact.role),
      containsAll(<String>[
        'screenshotActual',
        'screenshotBaseline',
        'screenshotDiff',
      ]),
    );
    expect(
      execution.result.locatorResolution?.matchedSignals['comparisonMode'],
      'exact',
    );
    expect(
      execution.result.locatorResolution?.matchedSignals['actualSize'],
      '{"width":2,"height":2}',
    );
  });

  test(
    'assertScreenshot supports {selector} ignoreRegions and rejects extra fields, unsupported constraints, and empty crop nodes',
    () async {
      final workspace = await Directory.systemTemp.createTemp(
        'cockpit-remote-ignore-',
      );
      addTearDown(() async => workspace.delete(recursive: true));
      await Directory('${workspace.path}/baselines').create(recursive: true);

      final baseline = img.Image(width: 20, height: 20, numChannels: 4);
      img.fill(baseline, color: img.ColorRgba8(240, 240, 240, 255));
      await File(
        '${workspace.path}/baselines/clock.png',
      ).writeAsBytes(img.encodePng(baseline));

      // Actual differs inside the top-left 10x10 clock region only.
      final actual = img.Image(width: 20, height: 20, numChannels: 4);
      img.fill(actual, color: img.ColorRgba8(240, 240, 240, 255));
      for (var y = 0; y < 10; y += 1) {
        for (var x = 0; x < 10; x += 1) {
          actual.setPixelRgba(x, y, 10, 10, 10, 255);
        }
      }
      final actualPng = img.encodePng(actual);
      var emptyCrop = false;
      CockpitLocator? lastSelector;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => server.close(force: true));
      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        if (request.method == 'GET' && request.uri.path == '/style') {
          final selectorParam = request.uri.queryParameters['selector'];
          lastSelector = selectorParam == null
              ? null
              : CockpitSelector.parse(selectorParam);
          final isCrop = lastSelector?.key == 'missing_crop';
          request.response.write(
            jsonEncode(
              CockpitStyleSnapshot(
                viewportWidth: 20,
                viewportHeight: 20,
                devicePixelRatio: 1,
                totalVisited: 1,
                truncated: false,
                nodes: isCrop && emptyCrop
                    ? const <CockpitStyleNode>[]
                    : <CockpitStyleNode>[
                        CockpitStyleNode(
                          id: 'clock-1',
                          widgetType: 'Text',
                          rect: CockpitStyleRect(
                            x: 0,
                            y: 0,
                            width: 10,
                            height: 10,
                          ),
                        ),
                      ],
              ).toJson(),
            ),
          );
        } else if (request.method == 'POST' &&
            request.uri.path == '/commands/execute') {
          final body = jsonDecode(await utf8.decoder.bind(request).join());
          final command = CockpitCommand.fromJson(
            Map<String, Object?>.from(body as Map<Object?, Object?>),
          );
          request.response.write(
            jsonEncode(
              CockpitRemoteCommandResponse(
                result: CockpitCommandResult(
                  success: true,
                  commandId: command.commandId,
                  commandType: command.commandType,
                  durationMs: 3,
                  artifacts: const <CockpitArtifactRef>[
                    CockpitArtifactRef(
                      role: 'screenshot',
                      relativePath: 'screenshots/clock.png',
                    ),
                  ],
                ),
                artifactPayloads: <CockpitRemoteArtifactPayload>[
                  CockpitRemoteArtifactPayload(
                    artifact: const CockpitArtifactRef(
                      role: 'screenshot',
                      relativePath: 'screenshots/clock.png',
                    ),
                    bytes: actualPng,
                  ),
                ],
              ).toJson(),
            ),
          );
        } else {
          request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });

      final adapter = CockpitRemoteAutomationAdapter(
        client: CockpitRemoteSessionClient(
          baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
        ),
        workspaceRoot: workspace.path,
      );

      final ok = await adapter.execute(
        CockpitCommand(
          commandId: 'ignore-selector-ok',
          commandType: CockpitCommandType.assertScreenshot,
          parameters: const <String, Object?>{
            'baseline': 'baselines/clock.png',
            'pixelTolerance': 0,
            'maxDifferingPixelRatio': 0,
            'ignoreRegions': <Object?>[
              <String, Object?>{'selector': '@clock'},
            ],
          },
        ),
      );
      expect(ok.result.success, isTrue, reason: '${ok.result.error?.message}');
      expect(lastSelector?.key, 'clock');

      final extraField = await adapter.execute(
        CockpitCommand(
          commandId: 'ignore-extra-field',
          commandType: CockpitCommandType.assertScreenshot,
          parameters: const <String, Object?>{
            'baseline': 'baselines/clock.png',
            'ignoreRegions': <Object?>[
              <String, Object?>{'selector': '@clock', 'extra': true},
            ],
          },
        ),
      );
      expect(extraField.result.success, isFalse);
      expect(extraField.result.error?.message, contains('unknown field'));

      final roleIgnore = await adapter.execute(
        CockpitCommand(
          commandId: 'ignore-role-ok',
          commandType: CockpitCommandType.assertScreenshot,
          parameters: const <String, Object?>{
            'baseline': 'baselines/clock.png',
            'pixelTolerance': 0,
            'maxDifferingPixelRatio': 0,
            'ignoreRegions': <Object?>[
              <String, Object?>{'role': 'button', 'text': 'Clock'},
            ],
          },
        ),
      );
      expect(
        roleIgnore.result.success,
        isTrue,
        reason: '${roleIgnore.result.error?.message}',
      );
      expect(lastSelector?.role, 'button');
      expect(lastSelector?.text, 'Clock');

      final unsupportedNative = await adapter.execute(
        CockpitCommand(
          commandId: 'ignore-native-id',
          commandType: CockpitCommandType.assertScreenshot,
          parameters: const <String, Object?>{
            'baseline': 'baselines/clock.png',
            'ignoreRegions': <Object?>[
              <String, Object?>{'nativeId': 'com.example:id/clock'},
            ],
          },
        ),
      );
      expect(unsupportedNative.result.success, isFalse);
      expect(unsupportedNative.result.error?.message, contains('nativeId'));

      emptyCrop = true;
      final missingCrop = await adapter.execute(
        CockpitCommand(
          commandId: 'ignore-empty-crop',
          commandType: CockpitCommandType.assertScreenshot,
          locator: const CockpitLocator(key: 'missing_crop'),
          parameters: const <String, Object?>{
            'baseline': 'baselines/clock.png',
            'ignoreRegions': <Object?>[
              <String, Object?>{'selector': '@clock'},
            ],
          },
        ),
      );
      expect(missingCrop.result.success, isFalse);
      expect(missingCrop.result.error?.message, contains('crop locator'));
    },
  );
}
