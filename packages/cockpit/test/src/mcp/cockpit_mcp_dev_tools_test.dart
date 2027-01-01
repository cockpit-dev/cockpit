import 'dart:convert';
import 'dart:io';

import 'package:cockpit/cockpit.dart';
import 'package:cockpit/src/mcp/cockpit_mcp_dev_tools.dart';
import 'package:cockpit/src/mcp/core/cockpit_mcp_tool_adapter.dart';
import 'package:cockpit/src/supervisor/cockpit_supervisor_operation_catalog.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test(
    'standard MCP server registers first-class dev_* tools with accurate safety annotations',
    () {
      final server = CockpitMcpServer.standard();
      final tools = <String, CockpitMcpTool>{
        for (final tool in server.tools) tool.name: tool,
      };
      const readOnlyTools = <String>[
        'dev_inspect',
        'dev_inspect_style',
        'dev_describe_app',
        'dev_network_read',
        'dev_errors_read',
        'dev_logs_read',
        'dev_routes',
        'dev_actions',
        'dev_diagnose',
      ];
      for (final name in readOnlyTools) {
        final tool = tools[name];
        expect(tool, isNotNull, reason: name);
        expect(tool!.enabledByDefault, isTrue, reason: name);
        expect(tool.annotations.readOnly, isTrue, reason: name);
        expect(tool.annotations.destructive, isFalse, reason: name);
        expect(tool.annotations.idempotent, isTrue, reason: name);
        expect(tool.annotations.requiresSession, isTrue, reason: name);
        expect(tool.inputSchema['required'], const <String>[
          'workspaceId',
          'sessionId',
        ], reason: name);
        expect(tool.inputSchema['additionalProperties'], isFalse, reason: name);
        expect(
          () => CockpitMcpToolAdapter.protocolToolFor(tool).inputSchema,
          returnsNormally,
          reason: name,
        );
      }

      final commandTool = tools['dev_command'];
      expect(commandTool, isNotNull);
      expect(commandTool!.enabledByDefault, isTrue);
      expect(commandTool.annotations.readOnly, isFalse);
      expect(commandTool.annotations.destructive, isFalse);
      expect(commandTool.annotations.idempotent, isFalse);
      expect(commandTool.annotations.requiresSession, isTrue);
      expect(commandTool.inputSchema['required'], const <String>[
        'workspaceId',
        'sessionId',
        'command',
        'idempotencyKey',
      ]);
      expect(commandTool.inputSchema['additionalProperties'], isFalse);

      final gotoTool = tools['dev_goto'];
      expect(gotoTool, isNotNull);
      expect(gotoTool!.enabledByDefault, isTrue);
      expect(gotoTool.annotations.readOnly, isFalse);
      expect(gotoTool.annotations.requiresSession, isTrue);
      expect(gotoTool.inputSchema['required'], const <String>[
        'workspaceId',
        'sessionId',
        'path',
      ]);

      final worldTool = tools['dev_world'];
      expect(worldTool, isNotNull);
      expect(worldTool!.enabledByDefault, isTrue);
      expect(worldTool.annotations.readOnly, isFalse);
      expect(worldTool.annotations.requiresSession, isTrue);
      expect(worldTool.inputSchema['required'], const <String>[
        'workspaceId',
        'sessionId',
        'action',
      ]);
    },
  );

  test(
    'dev_* tools dispatch exact workspace operations and reject invalid arguments',
    () async {
      final stub = await _DevSupervisorStub.create();
      addTearDown(stub.dispose);
      final tools = <String, CockpitMcpTool>{
        for (final tool in cockpitMcpDevTools(() async => stub.client))
          tool.name: tool,
      };

      final inspected = await tools['dev_inspect']!.call(
        const <String, Object?>{
          'workspaceId': 'ws-1',
          'sessionId': 'sess-1',
          'profile': 'standard',
        },
      );
      expect(
        stub.calls.last,
        allOf(
          containsPair('kind', 'ui.inspect'),
          containsPair('input', <String, Object?>{
            'sessionId': 'sess-1',
            'profile': 'standard',
          }),
        ),
      );
      expect(inspected['structuredContent'], isA<Map<String, Object?>>());

      await tools['dev_inspect_style']!.call(const <String, Object?>{
        'workspaceId': 'ws-1',
        'sessionId': 'sess-1',
        'maxNodes': 40,
        'selector': '[key="title"]',
      });
      expect(
        stub.calls.last,
        allOf(
          containsPair('kind', 'ui.inspectStyle'),
          containsPair('input', <String, Object?>{
            'sessionId': 'sess-1',
            'maxNodes': 40,
            'selector': '[key="title"]',
          }),
        ),
      );

      await tools['dev_describe_app']!.call(const <String, Object?>{
        'workspaceId': 'ws-1',
        'sessionId': 'sess-1',
        'namespaces': <String>['auth', 'cart'],
        'timeoutMs': 15000,
      });
      final describeCall = stub.calls.last;
      expect(describeCall['kind'], 'command.run');
      expect(describeCall['idempotencyKey'], isA<String>());
      final describeInput = describeCall['input']! as Map<Object?, Object?>;
      expect(describeInput['sessionId'], 'sess-1');
      expect(describeInput['timeoutMs'], 15000);
      final describeCommand = CockpitCommand.fromJson(
        Map<String, Object?>.from(
          describeInput['command']! as Map<Object?, Object?>,
        ),
      );
      expect(describeCommand.commandType, CockpitCommandType.describeApp);
      expect(describeCommand.parameters['namespaces'], <String>[
        'auth',
        'cart',
      ]);

      await tools['dev_routes']!.call(const <String, Object?>{
        'workspaceId': 'ws-1',
        'sessionId': 'sess-1',
      });
      expect(
        CockpitCommand.fromJson(
          Map<String, Object?>.from(
            (stub.calls.last['input']! as Map<Object?, Object?>)['command']!
                as Map<Object?, Object?>,
          ),
        ).commandType,
        CockpitCommandType.describeRoutes,
      );

      await tools['dev_goto']!.call(const <String, Object?>{
        'workspaceId': 'ws-1',
        'sessionId': 'sess-1',
        'path': '/orders/42',
        'query': <String, Object?>{'id': '42', 'tab': 'items'},
        'mode': 'replace',
      });
      final gotoCmd = CockpitCommand.fromJson(
        Map<String, Object?>.from(
          (stub.calls.last['input']! as Map<Object?, Object?>)['command']!
              as Map<Object?, Object?>,
        ),
      );
      expect(gotoCmd.commandType, CockpitCommandType.navigate);
      expect(gotoCmd.parameters['path'], '/orders/42');
      expect(gotoCmd.parameters['query'], <String, Object?>{
        'id': '42',
        'tab': 'items',
      });
      expect(gotoCmd.parameters['mode'], 'replace');

      await tools['dev_actions']!.call(const <String, Object?>{
        'workspaceId': 'ws-1',
        'sessionId': 'sess-1',
      });
      expect(
        CockpitCommand.fromJson(
          Map<String, Object?>.from(
            (stub.calls.last['input']! as Map<Object?, Object?>)['command']!
                as Map<Object?, Object?>,
          ),
        ).commandType,
        CockpitCommandType.describeActions,
      );

      await tools['dev_world']!.call(const <String, Object?>{
        'workspaceId': 'ws-1',
        'sessionId': 'sess-1',
        'action': 'status',
      });
      expect(stub.calls.last['kind'], 'world.status');

      await tools['dev_world']!.call(const <String, Object?>{
        'workspaceId': 'ws-1',
        'sessionId': 'sess-1',
        'action': 'apply',
        'world': <String, Object?>{'world': 'offline'},
        'persist': false,
      });
      expect(stub.calls.last['kind'], 'world.apply');
      expect(stub.calls.last['input'], const <String, Object?>{
        'sessionId': 'sess-1',
        'world': 'offline',
        'persist': false,
      });

      await tools['dev_world']!.call(const <String, Object?>{
        'workspaceId': 'ws-1',
        'sessionId': 'sess-1',
        'action': 'clear',
      });
      expect(stub.calls.last['kind'], 'world.clear');

      final diagnose =
          (await tools['dev_diagnose']!.call(const <String, Object?>{
                'workspaceId': 'ws-1',
                'sessionId': 'sess-1',
                'maxErrors': 5,
                'maxLines': 10,
                'maxNetworkEntries': 7,
              }))['structuredContent']!
              as Map<String, Object?>;
      expect(
        diagnose.keys,
        containsAll(const <String>[
          'status',
          'ui',
          'errors',
          'logs',
          'network',
        ]),
      );

      await tools['dev_network_read']!.call(const <String, Object?>{
        'workspaceId': 'ws-1',
        'sessionId': 'sess-1',
        'onlyFailures': true,
        'statusCodeAtLeast': 400,
        'maxEntries': 20,
      });
      expect(stub.calls.last['kind'], 'network.read');
      expect(stub.calls.last['input'], const <String, Object?>{
        'sessionId': 'sess-1',
        'onlyFailures': true,
        'statusCodeAtLeast': 400,
        'maxEntries': 20,
      });

      await tools['dev_errors_read']!.call(const <String, Object?>{
        'workspaceId': 'ws-1',
        'sessionId': 'sess-1',
        'maxErrors': 10,
      });
      expect(stub.calls.last['kind'], 'errors.read');
      expect(stub.calls.last['input'], const <String, Object?>{
        'sessionId': 'sess-1',
        'maxErrors': 10,
      });

      await tools['dev_logs_read']!.call(const <String, Object?>{
        'workspaceId': 'ws-1',
        'sessionId': 'sess-1',
        'maxLines': 50,
      });
      expect(stub.calls.last['kind'], 'logs.read');
      expect(stub.calls.last['input'], const <String, Object?>{
        'sessionId': 'sess-1',
        'maxLines': 50,
      });

      await tools['dev_command']!.call(const <String, Object?>{
        'workspaceId': 'ws-1',
        'sessionId': 'sess-1',
        'idempotencyKey': 'idem-tap-1',
        'command': <String, Object?>{
          'commandId': 'cmd-1',
          'commandType': 'tap',
        },
        'profile': 'minimal',
      });
      expect(stub.calls.last['kind'], 'command.run');
      expect(stub.calls.last['idempotencyKey'], 'idem-tap-1');
      expect(stub.calls.last['input'], const <String, Object?>{
        'sessionId': 'sess-1',
        'command': <String, Object?>{
          'commandId': 'cmd-1',
          'commandType': 'tap',
        },
        'profile': 'minimal',
      });

      await expectLater(
        tools['dev_inspect']!.call(const <String, Object?>{
          'workspaceId': 'ws-1',
          'sessionId': 'sess-1',
          'unexpected': true,
        }),
        throwsA(
          isA<CockpitMcpError>().having((error) => error.code, 'code', -32602),
        ),
      );
      await expectLater(
        tools['dev_command']!.call(const <String, Object?>{
          'workspaceId': 'ws-1',
          'sessionId': 'sess-1',
          'command': <String, Object?>{'commandId': 'c1', 'commandType': 'tap'},
        }),
        throwsA(
          isA<CockpitMcpError>().having((error) => error.code, 'code', -32602),
        ),
      );
      await expectLater(
        tools['dev_logs_read']!.call(const <String, Object?>{
          'workspaceId': 'ws-1',
          'sessionId': 'sess-1',
          'timeoutMs': 0,
        }),
        throwsA(
          isA<CockpitMcpError>().having((error) => error.code, 'code', -32602),
        ),
      );
    },
  );

  test(
    'dev_world rejects reserved keys in apply and requires confined out for includeAssets capture',
    () async {
      final stub = await _DevSupervisorStub.create();
      addTearDown(stub.dispose);
      final workspaceDir = Directory(
        p.normalize(
          (await Directory.systemTemp.createTemp(
            'cockpit-mcp-ws-',
          )).resolveSymbolicLinksSync(),
        ),
      );
      addTearDown(() => workspaceDir.delete(recursive: true));
      stub.workspacePath = workspaceDir.path;
      final pngBytes = <int>[137, 80, 78, 71, 13, 10, 26, 10];
      stub.operationOutputs['network.read'] = <String, Object?>{
        'entries': <Object?>[
          CockpitNetworkEntry(
            requestId: '1',
            method: 'GET',
            uri: 'https://api.example.com/logo.png',
            startedAt: DateTime.utc(2026),
            durationMs: 12,
            statusCode: 200,
            responseHeaders: const <String, String>{
              'content-type': 'image/png',
            },
            responseBodyTruncated: true,
          ).toJson(),
        ],
      };
      stub.operationOutputs['network.body'] = const <String, Object?>{
        'response': <String, Object?>{
          'artifact': <String, Object?>{
            'artifactRef': <String, Object?>{
              'artifactId': 'art-1',
              'name': 'logo.png',
              'mediaType': 'image/png',
            },
          },
        },
      };
      stub.artifactBytes = pngBytes;

      final tools = <String, CockpitMcpTool>{
        for (final tool in cockpitMcpDevTools(() async => stub.client))
          tool.name: tool,
      };
      final worldTool = tools['dev_world']!;

      for (final reserved in const <String>[
        'sessionId',
        'persist',
        'sourceFile',
      ]) {
        await expectLater(
          worldTool.call(<String, Object?>{
            'workspaceId': 'ws-1',
            'sessionId': 'sess-1',
            'action': 'apply',
            'world': <String, Object?>{'world': 'offline', reserved: 'spoofed'},
          }),
          throwsA(
            isA<CockpitMcpError>().having(
              (error) => error.code,
              'code',
              -32602,
            ),
          ),
        );
      }

      await expectLater(
        worldTool.call(const <String, Object?>{
          'workspaceId': 'ws-1',
          'sessionId': 'sess-1',
          'action': 'capture',
          'includeAssets': true,
        }),
        throwsA(
          isA<CockpitMcpError>().having((error) => error.code, 'code', -32602),
        ),
      );

      await expectLater(
        worldTool.call(const <String, Object?>{
          'workspaceId': 'ws-1',
          'sessionId': 'sess-1',
          'action': 'capture',
          'includeAssets': true,
          'out': '../escape.yaml',
        }),
        throwsA(
          isA<CockpitMcpError>().having((error) => error.code, 'code', -32602),
        ),
      );

      // A failing asset output path must not leave a partial YAML file on disk.
      final blockedDir = Directory(
        p.join(workspaceDir.path, 'cockpit', 'blocked'),
      )..createSync(recursive: true);
      final outsideDir = Directory(
        p.normalize(
          (await Directory.systemTemp.createTemp(
            'cockpit-mcp-outside-',
          )).resolveSymbolicLinksSync(),
        ),
      );
      addTearDown(() => outsideDir.delete(recursive: true));
      Link(p.join(blockedDir.path, 'assets')).createSync(outsideDir.path);
      await expectLater(
        worldTool.call(const <String, Object?>{
          'workspaceId': 'ws-1',
          'sessionId': 'sess-1',
          'action': 'capture',
          'name': 'blocked',
          'includeAssets': true,
          'out': 'cockpit/blocked/captured.yaml',
        }),
        throwsA(
          isA<CockpitMcpError>().having((error) => error.code, 'code', -32602),
        ),
      );
      expect(
        File(p.join(blockedDir.path, 'captured.yaml')).existsSync(),
        isFalse,
      );

      final captured =
          (await worldTool.call(const <String, Object?>{
                'workspaceId': 'ws-1',
                'sessionId': 'sess-1',
                'action': 'capture',
                'name': 'media',
                'includeAssets': true,
                'out': 'cockpit/worlds/captured.yaml',
              }))['structuredContent']!
              as Map<String, Object?>;
      expect(captured['out'], 'cockpit/worlds/captured.yaml');
      final yamlFile = File(
        p.join(workspaceDir.path, 'cockpit', 'worlds', 'captured.yaml'),
      );
      expect(yamlFile.existsSync(), isTrue);
      expect(captured['bodyFetchErrors'], isNull, reason: '$captured');
      final assets = captured['assets']! as List<Object?>;
      expect(assets, hasLength(1));
      final relPath =
          (assets.single! as Map<Object?, Object?>)['relativePath']! as String;
      final assetFile = File(p.join(yamlFile.parent.path, relPath));
      expect(assetFile.readAsBytesSync(), pngBytes);
    },
  );

  test(
    'dev_world capture records failed network.body ops and skips continuing responses as truncated',
    () async {
      final stub = await _DevSupervisorStub.create();
      addTearDown(stub.dispose);
      stub.operationOutputs['network.read'] = <String, Object?>{
        'entries': <Object?>[
          CockpitNetworkEntry(
            requestId: 'req-fail',
            method: 'GET',
            uri: 'https://api.example.com/failing',
            startedAt: DateTime.utc(2026),
            durationMs: 12,
            statusCode: 200,
            responseBodyTruncated: true,
          ).toJson(),
          CockpitNetworkEntry(
            requestId: 'req-partial',
            method: 'GET',
            uri: 'https://api.example.com/streaming',
            startedAt: DateTime.utc(2026),
            durationMs: 12,
            statusCode: 200,
            responseBodyPreview: '{"partial":',
            responseBodyTruncated: true,
          ).toJson(),
        ],
      };
      stub.failOperationKinds.add('network.body');
      final tools = <String, CockpitMcpTool>{
        for (final tool in cockpitMcpDevTools(() async => stub.client))
          tool.name: tool,
      };
      final failedCapture =
          (await tools['dev_world']!.call(const <String, Object?>{
                'workspaceId': 'ws-1',
                'sessionId': 'sess-1',
                'action': 'capture',
              }))['structuredContent']!
              as Map<String, Object?>;
      expect(failedCapture['bodyFetchErrors'], hasLength(2));

      stub.failOperationKinds.clear();
      stub.operationOutputs['network.read'] = <String, Object?>{
        'entries': <Object?>[
          CockpitNetworkEntry(
            requestId: 'req-partial',
            method: 'GET',
            uri: 'https://api.example.com/streaming',
            startedAt: DateTime.utc(2026),
            durationMs: 12,
            statusCode: 200,
            responseBodyPreview: '{"partial":',
            responseBodyTruncated: false,
          ).toJson(),
        ],
      };
      stub.operationOutputs['network.body'] = const <String, Object?>{
        'continuing': true,
      };
      final partialCapture =
          (await tools['dev_world']!.call(const <String, Object?>{
                'workspaceId': 'ws-1',
                'sessionId': 'sess-1',
                'action': 'capture',
              }))['structuredContent']!
              as Map<String, Object?>;
      expect(partialCapture['ruleCount'], 0);
      expect(partialCapture['skipped'], <Object?>[
        <String, Object?>{
          'uri': 'https://api.example.com/streaming',
          'reason': 'truncated',
        },
      ]);
    },
  );
}

final class _DevSupervisorStub {
  _DevSupervisorStub._(this.home, this._server, this.client);

  final Directory home;
  final HttpServer _server;
  final CockpitSupervisorApiClient client;
  final List<Map<String, Object?>> calls = <Map<String, Object?>>[];
  final Map<String, Map<String, Object?>> operationOutputs =
      <String, Map<String, Object?>>{};
  final Set<String> failOperationKinds = <String>{};
  String? workspacePath;
  List<int>? artifactBytes;

  static Future<_DevSupervisorStub> create() async {
    final created = await Directory.systemTemp.createTemp('cockpit-mcp-dev-');
    final home = Directory(p.normalize(await created.resolveSymbolicLinks()));
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final now = DateTime.now().toUtc();
    late final _DevSupervisorStub stub;
    server.listen((request) async {
      final path = request.uri.path;
      final response = request.response;
      if (path == '/_cockpit/health' || path == '/api/v2/server') {
        _writeJson(
          response,
          HttpStatus.ok,
          CockpitServerInfo(
            instanceId: 'mcp-dev-stub',
            apiVersion: CockpitApiVersion(major: 2, minor: 0),
            engineVersion: cockpitVersion,
            startedAt: now,
          ).toJson(),
        );
        return;
      }
      if (path == '/api/v2/workspaces' && request.method == 'GET') {
        final items = stub.workspacePath == null
            ? const <Object?>[]
            : <Object?>[
                CockpitWorkspaceResource(
                  workspaceId: 'ws-1',
                  projectId: 'proj-1',
                  checkoutId: 'checkout-1',
                  rootId: 'root-1',
                  canonicalPath: stub.workspacePath!,
                  filesystemIdentity: 'fs-1',
                  state: CockpitWorkspaceState.active,
                  registeredAt: now,
                  updatedAt: now,
                ).toJson(),
              ];
        _writeJson(response, HttpStatus.ok, <String, Object?>{
          'items': items,
          'totalCount': items.length,
        });
        return;
      }
      if (path == '/api/v2/workspaces/ws-1/sessions/sess-1/artifacts/art-1' &&
          request.method == 'GET') {
        final bytes = stub.artifactBytes ?? const <int>[];
        response.statusCode = HttpStatus.ok;
        response.headers.contentType = ContentType('image', 'png');
        response.contentLength = bytes.length;
        response.headers.set(
          'Digest',
          'sha-256=${sha256.convert(bytes).toString()}',
        );
        response.add(bytes);
        await response.close();
        return;
      }
      if (path == '/api/v2/workspaces/ws-1/operations' &&
          request.method == 'GET') {
        final descriptors = CockpitSupervisorOperationCatalog.allOperations
            .map((descriptor) => descriptor.toJson())
            .toList(growable: false);
        _writeJson(response, HttpStatus.ok, <String, Object?>{
          'items': descriptors,
          'totalCount': descriptors.length,
        });
        return;
      }
      if (path == '/api/v2/workspaces/ws-1/operations' &&
          request.method == 'POST') {
        final payload = Map<String, Object?>.from(
          jsonDecode(await utf8.decoder.bind(request).join())
              as Map<Object?, Object?>,
        );
        stub.calls.add(payload);
        final kind = payload['kind']! as String;
        final failed = stub.failOperationKinds.contains(kind);
        _writeJson(
          response,
          HttpStatus.ok,
          CockpitOperationResult(
            operationId: 'op-${stub.calls.length}',
            kind: kind,
            workspaceId: 'ws-1',
            lifecycle: CockpitOperationLifecycle.completed,
            outcome: failed
                ? CockpitOperationOutcome.failed
                : CockpitOperationOutcome.succeeded,
            submittedAt: now,
            startedAt: now,
            finishedAt: now,
            output: failed
                ? null
                : stub.operationOutputs[kind] ??
                      const <String, Object?>{'ok': true},
            failure: failed
                ? CockpitFailure(
                    primary: CockpitApiError(
                      code: 'bodyUnavailable',
                      category: CockpitErrorCategory.application,
                      message: 'Captured body missing.',
                      retryable: false,
                      responsibleLayer: CockpitResponsibleLayer.application,
                    ),
                  )
                : null,
          ).toJson(),
        );
        return;
      }
      _writeJson(response, HttpStatus.notFound, const <String, Object?>{});
    });

    final paths = CockpitHomePaths(home.path);
    final identity = await const CockpitSystemProcessIdentityProbe()
        .readStartIdentity(pid);
    await CockpitDaemonDiscoveryStore(
      paths: paths,
      permissionHardener: const CockpitPosixPermissionHardener(),
      directorySyncer: const _NoopDirectorySyncer(),
    ).write(
      CockpitDaemonDiscovery(
        instanceId: 'mcp-dev-stub',
        processId: pid,
        processStartIdentity: identity!,
        endpoint: Uri.parse('http://127.0.0.1:${server.port}'),
        bearerToken: 'mcp-dev-stub-wire-token-0123456789abcdef',
        apiMajor: 2,
        apiMinor: 0,
        engineVersion: cockpitVersion,
        startedAt: now,
        authorizationMode: CockpitAuthorizationMode.yolo,
      ),
    );
    final client = CockpitSupervisorApiClient(
      lifecycle: CockpitDaemonLifecycleClient(
        paths: paths,
        executable: 'dart',
        daemonArguments: const <String>[],
        restartArguments: const <String>[],
        permissionHardener: const CockpitPosixPermissionHardener(),
        directorySyncer: const _NoopDirectorySyncer(),
        requiredEngineVersion: cockpitVersion,
      ),
    );
    stub = _DevSupervisorStub._(home, server, client);
    return stub;
  }

  Future<void> dispose() async {
    await _server.close(force: true);
    if (await home.exists()) await home.delete(recursive: true);
  }

  static void _writeJson(HttpResponse response, int status, Object body) {
    response.statusCode = status;
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(body));
    response.close();
  }
}

final class _NoopDirectorySyncer implements CockpitDirectorySyncer {
  const _NoopDirectorySyncer();

  @override
  Future<void> sync(String directoryPath) async {}
}
