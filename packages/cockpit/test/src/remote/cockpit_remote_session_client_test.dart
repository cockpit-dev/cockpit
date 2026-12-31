import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:cockpit/cockpit.dart';
import 'package:test/test.dart';

void main() {
  test(
    'remote session client reads health, snapshot, command, and recording flows',
    () async {
      Uri? snapshotRequestUri;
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
                  sessionId: 'remote-demo',
                  platform: 'android',
                  transportType: 'remoteHttp',
                  currentRouteName: '/home',
                  capabilities: CockpitCapabilities(
                    platform: 'android',
                    transportType: 'remoteHttp',
                    supportsInAppControl: true,
                    supportsFlutterViewCapture: true,
                    supportsNativeScreenCapture: true,
                    supportsHostAutomation: false,
                    supportedCommands: <CockpitCommandType>[
                      CockpitCommandType.tap,
                      CockpitCommandType.captureScreenshot,
                    ],
                    supportedLocatorStrategies: CockpitLocatorKind.values,
                  ),
                  recordingCapabilities: CockpitRecordingCapabilities(
                    supportsNativeRecording: true,
                    preferredAcceptanceRecordingKind:
                        CockpitRecordingKind.nativeScreen,
                  ),
                  snapshot: CockpitSnapshot(
                    routeName: '/home',
                    runtime: CockpitRuntimeSnapshot(
                      totalEntryCount: 1,
                      errorCount: 1,
                      warningCount: 0,
                      entries: <CockpitRuntimeEvent>[
                        CockpitRuntimeEvent(
                          eventId: 'runtime-1',
                          kind: CockpitRuntimeEventKind.flutterError,
                          severity: CockpitRuntimeEventSeverity.error,
                          message: 'RenderFlex overflowed',
                          recordedAt: DateTime.utc(2026, 3, 22, 1, 0),
                        ),
                      ],
                    ),
                  ),
                ).toJson(),
              ),
            );
          case ('GET', '/snapshot'):
            snapshotRequestUri = request.uri;
            request.response.write(
              jsonEncode(
                CockpitSnapshot(
                  routeName: '/home',
                  diagnosticLevel: CockpitSnapshotProfile.investigate,
                  runtime: CockpitRuntimeSnapshot(
                    totalEntryCount: 1,
                    errorCount: 1,
                    warningCount: 0,
                    entries: <CockpitRuntimeEvent>[
                      CockpitRuntimeEvent(
                        eventId: 'runtime-1',
                        kind: CockpitRuntimeEventKind.flutterError,
                        severity: CockpitRuntimeEventSeverity.error,
                        message: 'RenderFlex overflowed',
                        recordedAt: DateTime.utc(2026, 3, 22, 1, 0),
                      ),
                    ],
                  ),
                  visibleTargets: <CockpitSnapshotTarget>[
                    CockpitSnapshotTarget(
                      registrationId: 'home.open_form_button',
                      cockpitId: 'open_form_button',
                      text: 'Open form',
                      typeName: 'ElevatedButton',
                      routeName: '/home',
                      supportedCommands: <CockpitCommandType>[
                        CockpitCommandType.tap,
                      ],
                    ),
                  ],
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
                    durationMs: 42,
                    locatorResolution: const CockpitLocatorResolution(
                      matchedKind: CockpitLocatorKind.cockpitId,
                      matchedValue: 'open_form_button',
                    ),
                    snapshot: CockpitSnapshot(routeName: '/form').toJson(),
                  ),
                  artifactDownloads: const <CockpitRemoteArtifactDownload>[
                    CockpitRemoteArtifactDownload(
                      artifact: CockpitArtifactRef(
                        role: 'screenshot',
                        relativePath: 'screenshots/form_after_action.png',
                      ),
                      downloadPath:
                          '/artifacts/download?path=screenshots%2Fform_after_action.png',
                    ),
                  ],
                ).toJson(),
              ),
            );
          case ('POST', '/recording/start'):
            request.response.write(
              jsonEncode(
                const CockpitRecordingSession(
                  request: CockpitRecordingRequest(
                    purpose: CockpitRecordingPurpose.acceptance,
                    name: 'demo_acceptance',
                    attachToStep: true,
                  ),
                  state: CockpitRecordingState.recording,
                ).toJson(),
              ),
            );
          case ('POST', '/recording/stop'):
            request.response.write(
              jsonEncode(
                CockpitRemoteRecordingResponse(
                  result: CockpitRecordingResult(
                    state: CockpitRecordingState.completed,
                    purpose: CockpitRecordingPurpose.acceptance,
                    recordingKind: CockpitRecordingKind.nativeScreen,
                    artifact: const CockpitArtifactRef(
                      role: 'recording',
                      relativePath: 'recordings/demo_acceptance.mp4',
                    ),
                    durationMs: 2600,
                  ),
                  artifactDownloads: const <CockpitRemoteArtifactDownload>[
                    CockpitRemoteArtifactDownload(
                      artifact: CockpitArtifactRef(
                        role: 'recording',
                        relativePath: 'recordings/demo_acceptance.mp4',
                      ),
                      downloadPath:
                          '/artifacts/download?path=recordings%2Fdemo_acceptance.mp4',
                    ),
                  ],
                ).toJson(),
              ),
            );
          case ('GET', '/artifacts/download'):
            request.response.headers.contentType = ContentType.binary;
            request.response.add(const <int>[8, 6, 7, 5, 3, 0, 9]);
          default:
            request.response.statusCode = HttpStatus.notFound;
            request.response.write(
              jsonEncode(const <String, Object?>{'error': 'notFound'}),
            );
        }
        await request.response.close();
      });

      final downloadDir = await Directory.systemTemp.createTemp(
        'flutter_cockpit_remote_client_test_',
      );
      addTearDown(() async {
        if (await downloadDir.exists()) {
          await downloadDir.delete(recursive: true);
        }
      });

      final client = CockpitRemoteSessionClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
        artifactTempFileFactory: (basename) async =>
            File('${downloadDir.path}${Platform.pathSeparator}$basename'),
      );

      final status = await client.readStatus();
      final snapshot = await client.readSnapshot(
        options: const CockpitSnapshotOptions.investigate().copyWith(
          query: 'Documents',
        ),
      );
      final execution = await client.executeDetailed(
        CockpitCommand(
          commandId: 'tap-open',
          commandType: CockpitCommandType.tap,
          locator: const CockpitLocator(cockpitId: 'open_form_button'),
        ),
      );
      final recordingSession = await client.startRecording(
        const CockpitRecordingRequest(
          purpose: CockpitRecordingPurpose.acceptance,
          name: 'demo_acceptance',
          attachToStep: true,
        ),
      );
      final recordingResult = await client.stopRecording();

      expect(status.currentRouteName, '/home');
      expect(status.snapshot.diagnosticLevel, CockpitSnapshotProfile.live);
      expect(status.snapshot.runtime?.errorCount, 1);
      expect(
        snapshotRequestUri?.queryParameters['profile'],
        CockpitSnapshotProfile.investigate.jsonValue,
      );
      expect(snapshotRequestUri?.queryParameters['query'], 'Documents');
      expect(
        snapshotRequestUri?.queryParameters['includeNetworkActivity'],
        'true',
      );
      expect(snapshotRequestUri?.queryParameters['maxNetworkEntries'], '8');
      expect(
        snapshotRequestUri?.queryParameters['networkOnlyFailures'],
        'true',
      );
      expect(
        snapshotRequestUri?.queryParameters['includeRuntimeActivity'],
        'true',
      );
      expect(snapshotRequestUri?.queryParameters['runtimeOnlyErrors'], 'true');
      expect(
        snapshotRequestUri?.queryParameters['includeRebuildActivity'],
        'true',
      );
      expect(snapshotRequestUri?.queryParameters['maxRebuildEntries'], '8');
      expect(
        snapshotRequestUri?.queryParameters['includeAccessibilitySummary'],
        'true',
      );
      expect(
        snapshotRequestUri?.queryParameters['maxAccessibilityEntries'],
        '8',
      );
      expect(snapshot.visibleTargets.single.cockpitId, 'open_form_button');
      expect(snapshot.diagnosticLevel, CockpitSnapshotProfile.investigate);
      expect(snapshot.runtime?.errorCount, 1);
      expect(execution.result.success, isTrue);
      expect(execution.artifactPayloads, isEmpty);
      expect(
        execution.artifactSourcePaths.keys,
        contains('screenshots/form_after_action.png'),
      );
      expect(
        await File(
          execution.artifactSourcePaths['screenshots/form_after_action.png']!,
        ).readAsBytes(),
        <int>[8, 6, 7, 5, 3, 0, 9],
      );
      expect(recordingSession.state, CockpitRecordingState.recording);
      expect(
        recordingResult.artifact?.relativePath,
        'recordings/demo_acceptance.mp4',
      );
      expect(recordingResult.bytes, isNull);
      expect(recordingResult.sourceFilePath, isNotNull);
      expect(await File(recordingResult.sourceFilePath!).readAsBytes(), <int>[
        8,
        6,
        7,
        5,
        3,
        0,
        9,
      ]);
    },
  );

  test('remote session client pings the lightweight endpoint', () async {
    final requestedPaths = <String>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() async {
      await server.close(force: true);
    });

    server.listen((request) async {
      requestedPaths.add(request.uri.toString());
      request.response.headers.contentType = ContentType.json;
      switch ((request.method, request.uri.path)) {
        case ('GET', '/cockpit/ping'):
          request.response.write(
            jsonEncode(const <String, Object?>{
              'ok': true,
              'transportType': 'remoteHttp',
              'routePrefix': '/cockpit',
            }),
          );
        case ('GET', '/cockpit/health'):
          request.response.statusCode = HttpStatus.internalServerError;
          request.response.write(
            jsonEncode(const <String, Object?>{
              'error': 'heavyHealthShouldNotBeUsed',
            }),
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
      baseUri: Uri.parse('http://127.0.0.1:${server.port}/cockpit'),
    );

    expect(await client.ping(), isTrue);
    expect(requestedPaths, <String>['/cockpit/ping']);
  });

  test(
    'remote session client preserves downloaded command artifact refs',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
      });

      server.listen((request) async {
        switch ((request.method, request.uri.path)) {
          case ('POST', '/commands/execute'):
            request.response.headers.contentType = ContentType.json;
            request.response.write(
              jsonEncode(
                CockpitRemoteCommandResponse(
                  result: CockpitCommandResult(
                    success: true,
                    commandId: 'capture-screenshot',
                    commandType: CockpitCommandType.captureScreenshot,
                    durationMs: 24,
                  ),
                  artifactDownloads: const <CockpitRemoteArtifactDownload>[
                    CockpitRemoteArtifactDownload(
                      artifact: CockpitArtifactRef(
                        role: 'screenshot',
                        relativePath: 'screenshots/acceptance.png',
                      ),
                      downloadPath:
                          '/artifacts/download?path=screenshots%2Facceptance.png',
                    ),
                  ],
                ).toJson(),
              ),
            );
          case ('GET', '/artifacts/download'):
            request.response.headers.contentType = ContentType.binary;
            request.response.add(const <int>[137, 80, 78, 71]);
          default:
            request.response.statusCode = HttpStatus.notFound;
            request.response.write(
              jsonEncode(const <String, Object?>{'error': 'notFound'}),
            );
        }
        await request.response.close();
      });

      final downloadDir = await Directory.systemTemp.createTemp(
        'flutter_cockpit_remote_client_artifact_refs_test_',
      );
      addTearDown(() async {
        if (await downloadDir.exists()) {
          await downloadDir.delete(recursive: true);
        }
      });

      final client = CockpitRemoteSessionClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
        artifactTempFileFactory: (basename) async =>
            File('${downloadDir.path}${Platform.pathSeparator}$basename'),
      );

      final execution = await client.executeDetailed(
        CockpitCommand(
          commandId: 'capture-screenshot',
          commandType: CockpitCommandType.captureScreenshot,
          screenshotRequest: const CockpitScreenshotRequest(
            reason: CockpitScreenshotReason.acceptance,
            name: 'acceptance',
          ),
        ),
      );

      expect(execution.result.artifacts, <CockpitArtifactRef>[
        const CockpitArtifactRef(
          role: 'screenshot',
          relativePath: 'screenshots/acceptance.png',
        ),
      ]);
      expect(
        execution.artifactSourcePaths.keys,
        contains('screenshots/acceptance.png'),
      );
    },
  );

  test('remote session client checks lightweight control readiness', () async {
    final requestedPaths = <String>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() async {
      await server.close(force: true);
    });

    server.listen((request) async {
      requestedPaths.add(request.uri.toString());
      request.response.headers.contentType = ContentType.json;
      switch ((request.method, request.uri.path)) {
        case ('GET', '/cockpit/ready'):
          request.response.write(
            jsonEncode(const <String, Object?>{
              'ok': true,
              'ready': true,
              'supportsInAppControl': true,
              'currentRouteName': '/inbox',
            }),
          );
        case ('GET', '/cockpit/health'):
          request.response.statusCode = HttpStatus.internalServerError;
          request.response.write(
            jsonEncode(const <String, Object?>{
              'error': 'heavyHealthShouldNotBeUsed',
            }),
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
      baseUri: Uri.parse('http://127.0.0.1:${server.port}/cockpit'),
    );

    expect(await client.ready(), isTrue);
    expect(requestedPaths, <String>['/cockpit/ready']);
  });

  test(
    'remote session client keeps externalized forensic snapshots summarized by default',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
      });

      var artifactDownloadCount = 0;

      server.listen((request) async {
        switch ((request.method, request.uri.path)) {
          case ('GET', '/snapshot'):
            request.response.headers.contentType = ContentType.json;
            request.response.write(
              jsonEncode(<String, Object?>{
                'snapshot': CockpitSnapshot(
                  routeName: '/debug',
                  diagnosticLevel: CockpitSnapshotProfile.forensic,
                  diagnosticsArtifactRef: const CockpitArtifactRef(
                    role: 'diagnostics',
                    relativePath: 'diagnostics/remote_snapshot_debug.json',
                  ),
                  summary: const CockpitSnapshotSummary(
                    visibleTargetCount: 1,
                    targetsWithCockpitIdCount: 0,
                    targetsWithTextCount: 1,
                    styleDetailsIncluded: true,
                    diagnosticPropertiesIncluded: true,
                    ancestorSummariesIncluded: true,
                    rebuildSummaryIncluded: false,
                    accessibilitySummaryIncluded: false,
                  ),
                  visibleTargets: <CockpitSnapshotTarget>[
                    CockpitSnapshotTarget(
                      registrationId: 'debug.sync_check',
                      keyValue: 'settings-sync-check-button',
                      text: 'Run check',
                      typeName: 'FilledButton',
                      routeName: '/debug',
                      supportedCommands: <CockpitCommandType>[
                        CockpitCommandType.tap,
                      ],
                    ),
                  ],
                ).toJson(),
                'artifactDownloads': const <Map<String, Object?>>[
                  <String, Object?>{
                    'artifact': <String, Object?>{
                      'role': 'diagnostics',
                      'relativePath': 'diagnostics/remote_snapshot_debug.json',
                    },
                    'downloadPath':
                        '/artifacts/download?path=diagnostics%2Fremote_snapshot_debug.json',
                  },
                ],
              }),
            );
          case ('GET', '/artifacts/download'):
            artifactDownloadCount += 1;
            request.response.headers.contentType = ContentType.json;
            request.response.write(
              jsonEncode(
                CockpitSnapshot(
                  routeName: '/debug',
                  diagnosticLevel: CockpitSnapshotProfile.forensic,
                  visibleTargets: <CockpitSnapshotTarget>[
                    CockpitSnapshotTarget(
                      registrationId: 'debug.sync_check',
                      keyValue: 'settings-sync-check-button',
                      text: 'Run check',
                      typeName: 'FilledButton',
                      routeName: '/debug',
                      supportedCommands: <CockpitCommandType>[
                        CockpitCommandType.tap,
                      ],
                      diagnosticProperties: <CockpitDiagnosticProperty>[
                        CockpitDiagnosticProperty(
                          name: 'payload',
                          value: 'x' * 24000,
                          category: CockpitDiagnosticCategory.other,
                        ),
                      ],
                    ),
                  ],
                ).toJson(),
              ),
            );
          default:
            request.response.statusCode = HttpStatus.notFound;
            request.response.headers.contentType = ContentType.json;
            request.response.write(
              jsonEncode(const <String, Object?>{'error': 'notFound'}),
            );
        }
        await request.response.close();
      });

      final client = CockpitRemoteSessionClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
      );

      final snapshot = await client.readSnapshot(
        options: const CockpitSnapshotOptions.forensic(),
      );

      expect(snapshot.routeName, '/debug');
      expect(
        snapshot.diagnosticsArtifactRef?.relativePath,
        'diagnostics/remote_snapshot_debug.json',
      );
      expect(snapshot.visibleTargets.single.diagnosticProperties, isEmpty);
      expect(artifactDownloadCount, 0);
    },
  );

  test(
    'remote session client can explicitly download externalized forensic snapshot artifacts',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
      });

      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        switch ((request.method, request.uri.path)) {
          case ('GET', '/snapshot'):
            request.response.write(
              jsonEncode(<String, Object?>{
                'snapshot': CockpitSnapshot(
                  routeName: '/debug',
                  diagnosticLevel: CockpitSnapshotProfile.forensic,
                  diagnosticsArtifactRef: const CockpitArtifactRef(
                    role: 'diagnostics',
                    relativePath: 'diagnostics/remote_snapshot_debug.json',
                  ),
                  visibleTargets: <CockpitSnapshotTarget>[
                    CockpitSnapshotTarget(
                      registrationId: 'debug.sync_check',
                      keyValue: 'settings-sync-check-button',
                      text: 'Run check',
                      typeName: 'FilledButton',
                      routeName: '/debug',
                      supportedCommands: <CockpitCommandType>[
                        CockpitCommandType.tap,
                      ],
                    ),
                  ],
                ).toJson(),
                'artifactDownloads': const <Map<String, Object?>>[
                  <String, Object?>{
                    'artifact': <String, Object?>{
                      'role': 'diagnostics',
                      'relativePath': 'diagnostics/remote_snapshot_debug.json',
                    },
                    'downloadPath':
                        '/artifacts/download?path=diagnostics%2Fremote_snapshot_debug.json',
                  },
                ],
              }),
            );
          case ('GET', '/artifacts/download'):
            request.response.write(
              jsonEncode(
                CockpitSnapshot(
                  routeName: '/debug',
                  diagnosticLevel: CockpitSnapshotProfile.forensic,
                  visibleTargets: <CockpitSnapshotTarget>[
                    CockpitSnapshotTarget(
                      registrationId: 'debug.sync_check',
                      keyValue: 'settings-sync-check-button',
                      text: 'Run check',
                      typeName: 'FilledButton',
                      routeName: '/debug',
                      supportedCommands: <CockpitCommandType>[
                        CockpitCommandType.tap,
                      ],
                      diagnosticProperties: <CockpitDiagnosticProperty>[
                        CockpitDiagnosticProperty(
                          name: 'payload',
                          value: 'x' * 24000,
                          category: CockpitDiagnosticCategory.other,
                        ),
                      ],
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

      final snapshot = await client.readSnapshot(
        options: const CockpitSnapshotOptions.forensic(),
        downloadDiagnosticsArtifacts: true,
      );

      expect(snapshot.routeName, '/debug');
      expect(
        snapshot.diagnosticsArtifactRef?.relativePath,
        'diagnostics/remote_snapshot_debug.json',
      );
      expect(
        snapshot.visibleTargets.single.diagnosticProperties.single.value.length,
        greaterThan(20000),
      );
    },
  );

  test(
    'remote session client can download externalized widget tree artifacts',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
      });

      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        switch ((request.method, request.uri.path)) {
          case ('GET', '/snapshot'):
            request.response.write(
              jsonEncode(<String, Object?>{
                'snapshot': CockpitSnapshot(
                  routeName: '/tree',
                  treeArtifactRef: const CockpitArtifactRef(
                    role: 'widget-tree',
                    relativePath: 'trees/current.json',
                  ),
                  tree: CockpitWidgetTree(
                    profile: CockpitWidgetTreeProfile.full,
                    total: 1,
                    visible: 1,
                    truncated: false,
                    emitted: 1,
                  ),
                ).toJson(),
                'artifactDownloads': const <Map<String, Object?>>[
                  <String, Object?>{
                    'artifact': <String, Object?>{
                      'role': 'widget-tree',
                      'relativePath': 'trees/current.json',
                    },
                    'downloadPath':
                        '/artifacts/download?path=trees%2Fcurrent.json',
                  },
                ],
              }),
            );
          case ('GET', '/artifacts/download'):
            request.response.write(
              jsonEncode(
                CockpitWidgetTree(
                  profile: CockpitWidgetTreeProfile.full,
                  total: 1,
                  visible: 1,
                  truncated: false,
                  nodes: <CockpitWidgetNode>[
                    CockpitWidgetNode(
                      node: 0,
                      depth: 0,
                      type: 'TextButton',
                      text: 'Continue',
                      visible: true,
                      offstage: false,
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
      final snapshot = await client.readSnapshot(
        options: const CockpitSnapshotOptions(
          tree: CockpitWidgetTreeOptions.full(),
        ),
        downloadDiagnosticsArtifacts: true,
      );

      expect(snapshot.treeArtifactRef?.relativePath, 'trees/current.json');
      expect(snapshot.tree?.nodes.single.text, 'Continue');
    },
  );

  test(
    'remote session client preserves base route prefix for requests and downloads',
    () async {
      final requestedPaths = <String>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
      });
      final downloadDir = await Directory.systemTemp.createTemp(
        'flutter_cockpit_remote_prefix_client_test_',
      );
      addTearDown(() async {
        if (await downloadDir.exists()) {
          await downloadDir.delete(recursive: true);
        }
      });

      server.listen((request) async {
        requestedPaths.add(
          request.uri.hasQuery
              ? '${request.uri.path}?${request.uri.query}'
              : request.uri.path,
        );
        request.response.headers.contentType = ContentType.json;
        switch ((request.method, request.uri.path)) {
          case ('GET', '/cockpit/health'):
            request.response.write(
              jsonEncode(
                CockpitRemoteSessionStatus(
                  sessionId: 'prefixed-session',
                  platform: 'web',
                  transportType: 'remoteHttp',
                  currentRouteName: '/home',
                  capabilities: CockpitCapabilities(
                    platform: 'web',
                    transportType: 'remoteHttp',
                    supportsInAppControl: true,
                    supportsFlutterViewCapture: true,
                    supportsNativeScreenCapture: false,
                    supportsHostAutomation: false,
                  ),
                  recordingCapabilities: CockpitRecordingCapabilities(
                    supportsNativeRecording: true,
                  ),
                  snapshot: CockpitSnapshot(routeName: '/home'),
                ).toJson(),
              ),
            );
          case ('POST', '/cockpit/recording/stop'):
            request.response.write(
              jsonEncode(
                CockpitRemoteRecordingResponse(
                  result: CockpitRecordingResult(
                    state: CockpitRecordingState.completed,
                    artifact: const CockpitArtifactRef(
                      role: 'recording',
                      relativePath: 'recordings/prefixed.mp4',
                    ),
                  ),
                  artifactDownloads: const <CockpitRemoteArtifactDownload>[
                    CockpitRemoteArtifactDownload(
                      artifact: CockpitArtifactRef(
                        role: 'recording',
                        relativePath: 'recordings/prefixed.mp4',
                      ),
                      downloadPath:
                          '/cockpit/artifacts/download?path=recordings%2Fprefixed.mp4',
                    ),
                  ],
                ).toJson(),
              ),
            );
          case ('GET', '/cockpit/artifacts/download'):
            request.response.headers.contentType = ContentType.binary;
            request.response.add(const <int>[9, 4, 2]);
          default:
            request.response.statusCode = HttpStatus.notFound;
            request.response.write(
              jsonEncode(const <String, Object?>{'error': 'notFound'}),
            );
        }
        await request.response.close();
      });

      final client = CockpitRemoteSessionClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}/cockpit'),
        artifactTempFileFactory: (basename) async =>
            File('${downloadDir.path}${Platform.pathSeparator}$basename'),
      );

      final status = await client.readStatus();
      final recording = await client.stopRecording();

      expect(status.sessionId, 'prefixed-session');
      expect(recording.sourceFilePath, isNotNull);
      expect(await File(recording.sourceFilePath!).readAsBytes(), <int>[
        9,
        4,
        2,
      ]);
      expect(
        requestedPaths,
        containsAllInOrder(<String>[
          '/cockpit/health',
          '/cockpit/recording/stop',
          '/cockpit/artifacts/download?path=recordings%2Fprefixed.mp4',
        ]),
      );
    },
  );

  test(
    'remote session client wraps transport interruptions as remoteUnavailable',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final baseUri = Uri.parse('http://127.0.0.1:${server.port}');
      await server.close(force: true);

      final client = CockpitRemoteSessionClient(baseUri: baseUri);

      expect(
        client.readStatus,
        throwsA(
          isA<CockpitApplicationServiceException>()
              .having((error) => error.code, 'code', 'remoteUnavailable')
              .having(
                (error) => error.message,
                'message',
                contains('temporarily unavailable'),
              ),
        ),
      );
    },
  );

  test(
    'waitForUiIdle uses the supplied idle timeout as the transport bound',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
      });
      server.listen((request) {
        // Keep the request open. waitForUiIdle must not wait for the default
        // client request timeout before allowing host-side fallbacks.
      });

      final client = CockpitRemoteSessionClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
        requestTimeout: const Duration(seconds: 30),
      );
      final stopwatch = Stopwatch()..start();

      final idle = await client.waitForUiIdle(
        timeout: const Duration(milliseconds: 40),
      );
      stopwatch.stop();

      expect(idle, isFalse);
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 2)));
    },
  );

  test(
    'command execution derives its transport timeout from the command budget',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
      });
      server.listen((request) async {
        await Future<void>.delayed(const Duration(milliseconds: 60));
        request.response
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode(
              CockpitRemoteCommandResponse(
                result: CockpitCommandResult(
                  success: true,
                  commandId: 'long-command',
                  commandType: CockpitCommandType.scrollUntilVisible,
                  durationMs: 60,
                ),
              ).toJson(),
            ),
          );
        await request.response.close();
      });

      final client = CockpitRemoteSessionClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
        requestTimeout: const Duration(milliseconds: 20),
      );
      final execution = await client.executeDetailed(
        CockpitCommand(
          commandId: 'long-command',
          commandType: CockpitCommandType.scrollUntilVisible,
          timeoutMs: 200,
        ),
      );

      expect(execution.result.success, isTrue);
    },
  );

  test(
    'remote session client preserves structured HTTP error payloads',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
      });

      server.listen((request) async {
        request.response
          ..statusCode = HttpStatus.serviceUnavailable
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode(const <String, Object?>{
              'error': 'bridgeUnavailable',
              'message': 'The browser bridge is not connected.',
              'details': <String, Object?>{'connectPath': '/cockpit/connect'},
            }),
          );
        await request.response.close();
      });

      final client = CockpitRemoteSessionClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}/cockpit'),
      );

      await expectLater(
        client.readStatus,
        throwsA(
          isA<CockpitApplicationServiceException>()
              .having((error) => error.code, 'code', 'remoteUnavailable')
              .having(
                (error) => error.details['remoteCode'],
                'remoteCode',
                'bridgeUnavailable',
              )
              .having(
                (error) => error.details['remoteMessage'],
                'remoteMessage',
                'The browser bridge is not connected.',
              )
              .having(
                (error) => error.details['statusCode'],
                'statusCode',
                HttpStatus.serviceUnavailable,
              )
              .having(
                (error) =>
                    (error.details['remoteDetails']
                        as Map<Object?, Object?>)['connectPath'],
                'remoteDetails.connectPath',
                '/cockpit/connect',
              ),
        ),
      );
    },
  );

  test(
    'remote session client treats bridge timeouts as retryable unavailability',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
      });

      server.listen((request) async {
        request.response
          ..statusCode = HttpStatus.gatewayTimeout
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode(const <String, Object?>{
              'error': 'bridgeTimeout',
              'message': 'The browser bridge did not respond before timeout.',
            }),
          );
        await request.response.close();
      });

      final client = CockpitRemoteSessionClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}/cockpit'),
      );

      await expectLater(
        client.readStatus,
        throwsA(
          isA<CockpitApplicationServiceException>()
              .having((error) => error.code, 'code', 'remoteUnavailable')
              .having(
                (error) => error.details['remoteCode'],
                'remoteCode',
                'bridgeTimeout',
              )
              .having(
                (error) => error.details['statusCode'],
                'statusCode',
                HttpStatus.gatewayTimeout,
              ),
        ),
      );
    },
  );

  test(
    'remote session client preserves structured artifact download failures',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
      });

      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        switch ((request.method, request.uri.path)) {
          case ('POST', '/recording/stop'):
            request.response.write(
              jsonEncode(
                CockpitRemoteRecordingResponse(
                  result: CockpitRecordingResult(
                    state: CockpitRecordingState.completed,
                    artifact: const CockpitArtifactRef(
                      role: 'recording',
                      relativePath: 'recordings/missing.mp4',
                    ),
                  ),
                  artifactDownloads: const <CockpitRemoteArtifactDownload>[
                    CockpitRemoteArtifactDownload(
                      artifact: CockpitArtifactRef(
                        role: 'recording',
                        relativePath: 'recordings/missing.mp4',
                      ),
                      downloadPath:
                          '/artifacts/download?path=recordings%2Fmissing.mp4',
                    ),
                  ],
                ).toJson(),
              ),
            );
          case ('GET', '/artifacts/download'):
            request.response
              ..statusCode = HttpStatus.notFound
              ..write(
                jsonEncode(const <String, Object?>{
                  'error': 'artifactNotFound',
                  'message': 'Artifact file is no longer available.',
                }),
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

      await expectLater(
        client.stopRecording,
        throwsA(
          isA<CockpitApplicationServiceException>()
              .having((error) => error.code, 'code', 'artifactNotFound')
              .having(
                (error) => error.message,
                'message',
                'Artifact file is no longer available.',
              )
              .having(
                (error) => error.details['path'],
                'path',
                '/artifacts/download?path=recordings%2Fmissing.mp4',
              ),
        ),
      );
    },
  );

  test(
    'remote session client rejects empty downloaded command artifacts',
    () async {
      final downloadDir = await Directory.systemTemp.createTemp(
        'flutter_cockpit_empty_command_artifact_',
      );
      addTearDown(() async {
        if (await downloadDir.exists()) {
          await downloadDir.delete(recursive: true);
        }
      });
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
      });

      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        switch ((request.method, request.uri.path)) {
          case ('POST', '/commands/execute'):
            request.response.write(
              jsonEncode(
                CockpitRemoteCommandResponse(
                  result: CockpitCommandResult(
                    success: true,
                    commandId: 'tap-empty-screenshot',
                    commandType: CockpitCommandType.tap,
                    durationMs: 12,
                    artifacts: const <CockpitArtifactRef>[
                      CockpitArtifactRef(
                        role: 'screenshot',
                        relativePath: 'screenshots/empty.png',
                      ),
                    ],
                  ),
                  artifactDownloads: const <CockpitRemoteArtifactDownload>[
                    CockpitRemoteArtifactDownload(
                      artifact: CockpitArtifactRef(
                        role: 'screenshot',
                        relativePath: 'screenshots/empty.png',
                      ),
                      downloadPath:
                          '/artifacts/download?path=screenshots%2Fempty.png',
                    ),
                  ],
                ).toJson(),
              ),
            );
          case ('GET', '/artifacts/download'):
            request.response.headers.contentType = ContentType.binary;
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
        artifactTempFileFactory: (basename) async =>
            File('${downloadDir.path}${Platform.pathSeparator}$basename'),
      );

      await expectLater(
        () => client.executeDetailed(
          CockpitCommand(
            commandId: 'tap-empty-screenshot',
            commandType: CockpitCommandType.tap,
          ),
        ),
        throwsA(
          isA<CockpitApplicationServiceException>()
              .having((error) => error.code, 'code', 'artifactDownloadEmpty')
              .having(
                (error) => error.details['artifactPath'],
                'artifactPath',
                'screenshots/empty.png',
              ),
        ),
      );
      expect(downloadDir.listSync(), isEmpty);
    },
  );

  test(
    'remote session client retries transient command artifact download timeouts',
    () async {
      final downloadDir = await Directory.systemTemp.createTemp(
        'flutter_cockpit_retry_command_artifact_',
      );
      addTearDown(() async {
        if (await downloadDir.exists()) {
          await downloadDir.delete(recursive: true);
        }
      });
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
      });
      var downloadAttempts = 0;

      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        switch ((request.method, request.uri.path)) {
          case ('POST', '/commands/execute'):
            request.response.write(
              jsonEncode(
                CockpitRemoteCommandResponse(
                  result: CockpitCommandResult(
                    success: true,
                    commandId: 'tap-retry-screenshot',
                    commandType: CockpitCommandType.tap,
                    durationMs: 12,
                    artifacts: const <CockpitArtifactRef>[
                      CockpitArtifactRef(
                        role: 'screenshot',
                        relativePath: 'screenshots/retry.png',
                      ),
                    ],
                  ),
                  artifactDownloads: const <CockpitRemoteArtifactDownload>[
                    CockpitRemoteArtifactDownload(
                      artifact: CockpitArtifactRef(
                        role: 'screenshot',
                        relativePath: 'screenshots/retry.png',
                      ),
                      downloadPath:
                          '/artifacts/download?path=screenshots%2Fretry.png',
                    ),
                  ],
                ).toJson(),
              ),
            );
            await request.response.close();
          case ('GET', '/artifacts/download'):
            downloadAttempts += 1;
            request.response.headers.contentType = ContentType.binary;
            if (downloadAttempts == 1) {
              await Future<void>.delayed(const Duration(milliseconds: 120));
            } else {
              request.response.add(const <int>[1, 2, 3]);
            }
            await request.response.close();
          default:
            request.response.statusCode = HttpStatus.notFound;
            request.response.write(
              jsonEncode(const <String, Object?>{'error': 'notFound'}),
            );
            await request.response.close();
        }
      });

      final client = CockpitRemoteSessionClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
        artifactDownloadTimeout: const Duration(milliseconds: 40),
        artifactTempFileFactory: (basename) async =>
            File('${downloadDir.path}${Platform.pathSeparator}$basename'),
      );

      final execution = await client.executeDetailed(
        CockpitCommand(
          commandId: 'tap-retry-screenshot',
          commandType: CockpitCommandType.tap,
        ),
      );

      expect(downloadAttempts, 2);
      expect(execution.artifactSourcePaths['screenshots/retry.png'], isNotNull);
      expect(
        await File(
          execution.artifactSourcePaths['screenshots/retry.png']!,
        ).readAsBytes(),
        <int>[1, 2, 3],
      );
    },
  );

  test(
    'remote session client rejects cross-origin artifact download paths',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
      });

      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        switch ((request.method, request.uri.path)) {
          case ('POST', '/recording/stop'):
            request.response.write(
              jsonEncode(
                CockpitRemoteRecordingResponse(
                  result: CockpitRecordingResult(
                    state: CockpitRecordingState.completed,
                    artifact: const CockpitArtifactRef(
                      role: 'recording',
                      relativePath: 'recordings/cross_origin.mp4',
                    ),
                  ),
                  artifactDownloads: const <CockpitRemoteArtifactDownload>[
                    CockpitRemoteArtifactDownload(
                      artifact: CockpitArtifactRef(
                        role: 'recording',
                        relativePath: 'recordings/cross_origin.mp4',
                      ),
                      downloadPath:
                          'http://127.0.0.1:1/artifacts/download?path=recordings%2Fcross_origin.mp4',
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

      await expectLater(
        client.stopRecording,
        throwsA(
          isA<CockpitApplicationServiceException>()
              .having((error) => error.code, 'code', 'invalidArtifactUrl')
              .having(
                (error) => error.message,
                'message',
                contains('same remote session origin'),
              ),
        ),
      );
    },
  );

  test(
    'remote session client sends configured token and origin headers',
    () async {
      String? token;
      String? origin;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => server.close(force: true));
      server.listen((request) async {
        token = request.headers.value('x-cockpit-token');
        origin = request.headers.value('origin');
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode(const <String, Object?>{'ok': true}));
        await request.response.close();
      });

      final client = CockpitRemoteSessionClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
        authToken: 'secret-token',
        origin: 'https://runner.example',
      );
      expect(await client.ping(), isTrue);
      expect(token, 'secret-token');
      expect(origin, 'https://runner.example');
    },
  );

  test(
    'remote session client migrates a legacy query token to a header',
    () async {
      String? token;
      Uri? requestUri;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => server.close(force: true));
      server.listen((request) async {
        token = request.headers.value('x-cockpit-token');
        requestUri = request.uri;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode(const <String, Object?>{'ok': true}));
        await request.response.close();
      });

      final client = CockpitRemoteSessionClient(
        baseUri: Uri.parse(
          'http://127.0.0.1:${server.port}?channel=stable&token=legacy-token',
        ),
      );
      expect(await client.ping(), isTrue);
      expect(client.baseUri.queryParameters, <String, String>{
        'channel': 'stable',
      });
      expect(token, 'legacy-token');
      expect(requestUri?.queryParameters, <String, String>{
        'channel': 'stable',
      });
    },
  );

  test(
    'remote session client rejects conflicting query and explicit tokens',
    () {
      expect(
        () => CockpitRemoteSessionClient(
          baseUri: Uri.parse('http://127.0.0.1:47331?token=query-token'),
          authToken: 'explicit-token',
        ),
        throwsA(isA<FormatException>()),
      );
    },
  );

  test('remote session client drives an interaction recording flow', () async {
    Object? startBody;
    final recordedSteps = <CockpitInteractionStep>[
      CockpitInteractionStep(
        stepId: 's1',
        kind: CockpitInteractionStepKind.tap,
        locatorCandidates: <CockpitLocatorCandidate>[
          CockpitLocatorCandidate(
            kind: 'key',
            selector: CockpitSelector.format(const CockpitLocator(key: 'save')),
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
      stepCount: recordedSteps.length,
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
              session(CockpitRecorderPhase.paused, pausedAt: 'paused').toJson(),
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
                steps: recordedSteps,
              ).toJson(),
            ),
          );
        case ('GET', '/recorder/session'):
          request.response.write(
            jsonEncode(session(CockpitRecorderPhase.recording).toJson()),
          );
        case ('GET', '/recorder/steps'):
          final after = int.parse(request.uri.queryParameters['after'] ?? '0');
          request.response.write(
            jsonEncode(<String, Object?>{
              'steps': recordedSteps
                  .skip(after)
                  .map((step) => step.toJson())
                  .toList(),
              'total': recordedSteps.length,
            }),
          );
        case ('GET', '/recorder/export'):
          request.response.write(
            jsonEncode(
              CockpitRecordedFlowBundle(
                session: session(CockpitRecorderPhase.recording),
                steps: recordedSteps,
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
          request.response.write(
            jsonEncode(const <String, Object?>{'error': 'notFound'}),
          );
      }
      await request.response.close();
    });

    final client = CockpitRemoteSessionClient(
      baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
    );

    final started = await client.startInteractionRecording(name: 'demo flow');
    expect(started.phase, CockpitRecorderPhase.recording);
    expect(started.sessionId, 'r1');
    expect(startBody, <String, Object?>{'name': 'demo flow'});

    final current = await client.interactionRecordingSession();
    expect(current?.stepCount, recordedSteps.length);

    final firstPage = await client.interactionRecordingSteps();
    expect(firstPage.total, 2);
    expect(firstPage.steps.map((step) => step.stepId), <String>['s1', 's2']);
    final nextPage = await client.interactionRecordingSteps(after: 1);
    expect(nextPage.total, 2);
    expect(nextPage.steps.map((step) => step.stepId), <String>['s2']);

    final paused = await client.pauseInteractionRecording();
    expect(paused.phase, CockpitRecorderPhase.paused);
    final resumed = await client.resumeInteractionRecording();
    expect(resumed.phase, CockpitRecorderPhase.recording);

    final bundle = await client.exportInteractionRecording();
    expect(bundle.caseDocument['id'], 'recorded-r1');
    expect(bundle.caseYaml, contains('id: recorded-r1'));
    expect(bundle.steps, hasLength(recordedSteps.length));

    final result = await client.stopInteractionRecording();
    expect(result.session.phase, CockpitRecorderPhase.stopped);
    expect(result.steps, hasLength(recordedSteps.length));
  });

  test('remote session client maps the idle session to null', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() async => server.close(force: true));
    server.listen((request) async {
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode(const <String, Object?>{'phase': 'idle'}),
      );
      await request.response.close();
    });

    final client = CockpitRemoteSessionClient(
      baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
    );

    expect(await client.interactionRecordingSession(), isNull);
  });

  test('remote session client propagates interaction recorder errors', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() async => server.close(force: true));
    server.listen((request) async {
      request.response.headers.contentType = ContentType.json;
      if (request.uri.path == '/recorder/start') {
        request.response.statusCode = HttpStatus.notFound;
        request.response.write(
          jsonEncode(const <String, Object?>{
            'error': 'notFound',
            'message': 'Interaction recording is unavailable in this session.',
          }),
        );
      } else {
        request.response.statusCode = HttpStatus.internalServerError;
        request.response.write(
          jsonEncode(const <String, Object?>{
            'error': 'serverError',
            'message':
                'Bad state: Cannot pause while the interaction recording is idle.',
          }),
        );
      }
      await request.response.close();
    });

    final client = CockpitRemoteSessionClient(
      baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
    );

    await expectLater(
      client.startInteractionRecording,
      throwsA(
        isA<CockpitApplicationServiceException>()
            .having((error) => error.code, 'code', 'notFound')
            .having(
              (error) => error.message,
              'message',
              'Interaction recording is unavailable in this session.',
            ),
      ),
    );
    await expectLater(
      client.pauseInteractionRecording,
      throwsA(
        isA<CockpitApplicationServiceException>().having(
          (error) => error.code,
          'code',
          'serverError',
        ),
      ),
    );
  });

  test('remote session client rejects malformed recorder responses', () async {
    Object? bodyFor(String path) => switch (path) {
      '/recorder/session' => '', // 200 with an empty body.
      '/recorder/steps' => jsonEncode(<Object?>[1, 2]), // 200, not an object.
      _ => null,
    };
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() async => server.close(force: true));
    server.listen((request) async {
      request.response.headers.contentType = ContentType.json;
      final body = bodyFor(request.uri.path);
      if (body != null) {
        request.response.write(body);
      }
      await request.response.close();
    });

    final client = CockpitRemoteSessionClient(
      baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
    );

    await expectLater(
      client.interactionRecordingSession,
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'Remote session returned an empty response.',
        ),
      ),
    );
    await expectLater(
      client.interactionRecordingSteps,
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'Remote session response must be a JSON object.',
        ),
      ),
    );
  });

  test('remote session client applies and clears worlds', () async {
    final seen = <(String, Object?)>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() async => server.close(force: true));
    server.listen((request) async {
      final text = await utf8.decoder.bind(request).join();
      seen.add((
        '${request.method} ${request.uri.path}',
        text.isEmpty ? null : jsonDecode(text),
      ));
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode(switch (request.uri.path) {
          '/world/apply' => const <String, Object?>{
            'changed': true,
            'active': true,
            'world': 'relay-degraded',
            'rules': <Object?>[
              <String, Object?>{'id': 'health', 'transport': 'http', 'hits': 0},
            ],
          },
          _ => const <String, Object?>{'changed': true, 'active': false},
        }),
      );
      await request.response.close();
    });

    final client = CockpitRemoteSessionClient(
      baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
    );

    final applied = await client.applyWorld(
      CockpitWorld.fromJson(const <String, Object?>{
        'schemaVersion': cockpitWorldSchemaVersion,
        'world': 'relay-degraded',
        'http': <Object?>[
          <String, Object?>{
            'id': 'health',
            'path': '/sync/health',
            'status': 503,
          },
        ],
      }),
    );
    expect(
      applied,
      const CockpitWorldResult(
        changed: true,
        state: CockpitWorldState(
          active: true,
          world: 'relay-degraded',
          rules: <CockpitWorldRuleState>[
            CockpitWorldRuleState(id: 'health', transport: 'http', hits: 0),
          ],
        ),
      ),
    );
    expect((await client.clearWorld()).changed, isTrue);
    expect(seen.map((entry) => entry.$1), <String>[
      'POST /world/apply',
      'POST /world/clear',
    ]);
    expect(seen.map((entry) => entry.$2), <Object?>[
      const <String, Object?>{
        'schemaVersion': cockpitWorldSchemaVersion,
        'world': 'relay-degraded',
        'http': <Object?>[
          <String, Object?>{
            'id': 'health',
            'path': '/sync/health',
            'status': 503,
          },
        ],
      },
      null,
    ]);
  });

  test('a transient change asks the application not to record it', () async {
    final seen = <String>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      await request.drain<void>();
      seen.add('${request.method} ${request.uri}');
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode(const <String, Object?>{'changed': true, 'active': false}),
      );
      await request.response.close();
    });

    final client = CockpitRemoteSessionClient(
      baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
    );
    final world = CockpitWorld(world: 'relay-degraded');

    await client.applyWorld(world, persist: false);
    await client.clearWorld(persist: false);

    expect(seen, <String>[
      'POST /world/apply?persist=false',
      'POST /world/clear?persist=false',
    ]);
  });

  test(
    'remote session client reports a session that cannot apply worlds',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => server.close(force: true));
      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        request.response.statusCode = HttpStatus.notImplemented;
        request.response.write(
          jsonEncode(const <String, Object?>{
            'error': 'worldUnavailable',
            'message': 'This session cannot apply worlds.',
          }),
        );
        await request.response.close();
      });

      final client = CockpitRemoteSessionClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
      );

      await expectLater(
        client.clearWorld(),
        throwsA(
          isA<CockpitApplicationServiceException>()
              .having((error) => error.code, 'code', 'worldUnavailable')
              .having(
                (error) => error.message,
                'message',
                'This session cannot apply worlds.',
              )
              .having(
                (error) => error.details['statusCode'],
                'statusCode',
                HttpStatus.notImplemented,
              ),
        ),
      );
    },
  );

  test(
    'remote session client keeps remote error details and raw bodies',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => server.close(force: true));
      server.listen((request) async {
        request.response.statusCode = HttpStatus.internalServerError;
        request.response.headers.contentType = ContentType.json;
        if (request.uri.path == '/recorder/pause') {
          request.response.write(
            jsonEncode(const <String, Object?>{
              'error': 'serverError',
              'message': 'Cannot pause while idle.',
              'details': <String, Object?>{'phase': 'idle'},
            }),
          );
        } else {
          // A non-envelope JSON body must not crash error decoding.
          request.response.write(jsonEncode(<Object?>[1, 2]));
        }
        await request.response.close();
      });

      final client = CockpitRemoteSessionClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
      );

      await expectLater(
        client.pauseInteractionRecording,
        throwsA(
          isA<CockpitApplicationServiceException>()
              .having((error) => error.code, 'code', 'serverError')
              .having(
                (error) => error.details,
                'details',
                containsPair('remoteDetails', <String, Object?>{
                  'phase': 'idle',
                }),
              ),
        ),
      );
      await expectLater(
        client.resumeInteractionRecording,
        throwsA(
          isA<CockpitApplicationServiceException>()
              .having((error) => error.code, 'code', 'remoteHttpError')
              .having(
                (error) => error.details,
                'details',
                containsPair('statusCode', 500),
              )
              .having(
                (error) => error.details,
                'details',
                containsPair('body', '[1,2]'),
              ),
        ),
      );
    },
  );

  test(
    'remote session client rejects steps pages without their cursor contract',
    () async {
      String? servePath;
      Object? body;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => server.close(force: true));
      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        servePath = request.uri.path;
        request.response.write(jsonEncode(body));
        await request.response.close();
      });

      final client = CockpitRemoteSessionClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
      );

      body = const <String, Object?>{'total': 2}; // steps list missing.
      await expectLater(
        client.interactionRecordingSteps,
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('missing its steps'),
          ),
        ),
      );
      body = const <String, Object?>{
        'steps': <Object?>[],
        'total': '2',
      }; // total is not an integer.
      await expectLater(
        client.interactionRecordingSteps,
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('missing its total'),
          ),
        ),
      );
      expect(servePath, '/recorder/steps');
    },
  );

  test(
    'remote session client round-trips a large recorded case export',
    () async {
      // Regression for the recorder export bound: a real recording's case
      // YAML is far beyond the default 4096-character text limit; the client
      // must decode bundles up to the 1 MiB protocol ceiling.
      final largeYaml = StringBuffer('schemaVersion: cockpit.test/v2\n')
        ..write('id: recorded-large\n')
        ..writeAll(
          List<String>.generate(
            3500,
            (index) => 'note$index: a recorded step note value $index\n',
          ),
        );
      expect(largeYaml.length, greaterThan(64 * 1024));
      final session = CockpitInteractionRecordingSession(
        sessionId: 'r-large',
        phase: CockpitRecorderPhase.recording,
        startedAt: DateTime.utc(2026, 10, 7, 9),
        stepCount: 0,
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => server.close(force: true));
      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode(
            CockpitRecordedFlowBundle(
              session: session,
              steps: const <CockpitInteractionStep>[],
              caseDocument: const <String, Object?>{
                'id': 'recorded-large',
                'schemaVersion': 'cockpit.test/v2',
              },
              caseYaml: largeYaml.toString(),
            ).toJson(),
          ),
        );
        await request.response.close();
      });

      final client = CockpitRemoteSessionClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
      );

      final bundle = await client.exportInteractionRecording();
      expect(bundle.caseYaml, largeYaml.toString());
      expect(bundle.caseYaml.length, greaterThan(64 * 1024));
      expect(bundle.session, session);
      expect(bundle.caseDocument['id'], 'recorded-large');
    },
  );

  test(
    'sends application/json; charset=utf-8 and exact UTF-8 Content-Length on POST requests',
    () async {
      final captured =
          <
            ({String path, String? contentType, int contentLength, String body})
          >[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => server.close(force: true));
      server.listen((request) async {
        final body = await utf8.decoder.bind(request).join();
        captured.add((
          path: request.uri.path,
          contentType: request.headers.contentType?.toString(),
          contentLength: request.contentLength,
          body: body,
        ));
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode(
            const CockpitWorldResult(
              changed: true,
              state: CockpitWorldState.inactive,
            ).toJson(),
          ),
        );
        await request.response.close();
      });

      final client = CockpitRemoteSessionClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
      );
      await client.applyWorld(
        CockpitWorld.fromJson(const <String, Object?>{
          'schemaVersion': cockpitWorldSchemaVersion,
          'world': '日本語-world',
        }),
      );
      await client.clearWorld();

      expect(captured, hasLength(2));
      expect(captured[0].path, '/world/apply');
      expect(captured[0].contentType, 'application/json; charset=utf-8');
      expect(captured[0].contentLength, utf8.encode(captured[0].body).length);
      expect(captured[1].path, '/world/clear');
      expect(captured[1].contentType, 'application/json; charset=utf-8');
    },
  );

  test(
    'rejects cockpit-system scheme with unsupportedCapability before creating HttpClient',
    () async {
      var calls = 0;
      final client = CockpitRemoteSessionClient(
        baseUri: Uri.parse('cockpit-system:///target-1'),
        httpClientFactory: () {
          calls += 1;
          return HttpClient();
        },
      );

      await expectLater(
        client.ping(),
        throwsA(
          isA<CockpitApplicationServiceException>().having(
            (error) => error.code,
            'code',
            'unsupportedCapability',
          ),
        ),
      );
      expect(calls, 0);
    },
  );

  test(
    'timeout and cancellation force-close sockets without leaving late cancellation side effects',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => server.close(force: true));
      final cancelStarted = Completer<void>();
      server.listen((request) async {
        if (request.uri.path == '/ping') {
          request.response.headers.contentType = ContentType.json;
          request.response.write('{"ok":true}');
          await request.response.close();
          return;
        }
        if (request.uri.path == '/cancel' && !cancelStarted.isCompleted) {
          cancelStarted.complete();
        }
        await Future<void>.delayed(const Duration(seconds: 5));
      });

      final client = CockpitRemoteSessionClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
        requestTimeout: const Duration(milliseconds: 50),
      );

      // Timeout produces remoteUnavailable and tears down socket cleanly.
      await expectLater(
        client.readStatus(),
        throwsA(
          isA<CockpitApplicationServiceException>().having(
            (error) => error.code,
            'code',
            'remoteUnavailable',
          ),
        ),
      );

      // Cancellation after completion is a safe no-op.
      final lateCancel = Completer<void>();
      expect(await client.ping(cancellation: lateCancel.future), isTrue);
      lateCancel.complete();
      await Future<void>.delayed(Duration.zero);

      // In-flight cancellation aborts immediately.
      final activeCancel = Completer<void>();
      final longClient = CockpitRemoteSessionClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
        requestTimeout: const Duration(seconds: 5),
      );
      final pending = longClient.execute(
        CockpitCommand(
          commandId: 'cmd-cancel',
          commandType: CockpitCommandType.tap,
        ),
        cancellation: activeCancel.future,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      activeCancel.complete();
      await expectLater(
        pending,
        throwsA(isA<CockpitRemoteCommandCancelledException>()),
      );
    },
  );

  test(
    'prepareRestart sends authenticated POST with Connection: close and treats 404/failures as false',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var responseStatus = HttpStatus.ok;
      String? seenMethod;
      String? seenPath;
      String? seenToken;
      String? seenConnection;

      server.listen((request) async {
        seenMethod = request.method;
        seenPath = request.uri.path;
        seenToken = request.headers.value('x-cockpit-token');
        seenConnection = request.headers.value(HttpHeaders.connectionHeader);
        request.response.statusCode = responseStatus;
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          responseStatus == HttpStatus.ok
              ? '{"ok":true,"closing":true}'
              : '{"error":"notFound"}',
        );
        await request.response.close();
      });

      final client = CockpitRemoteSessionClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}/cockpit'),
        authToken: 'token-123',
      );

      expect(await client.prepareRestart(), isTrue);
      expect(seenMethod, 'POST');
      expect(seenPath, '/cockpit/prepare-restart');
      expect(seenToken, 'token-123');
      expect(seenConnection?.toLowerCase(), 'close');

      responseStatus = HttpStatus.notFound;
      expect(await client.prepareRestart(), isFalse);

      await server.close(force: true);
      expect(
        await client.prepareRestart(
          requestTimeout: const Duration(milliseconds: 200),
        ),
        isFalse,
      );
    },
  );
}
