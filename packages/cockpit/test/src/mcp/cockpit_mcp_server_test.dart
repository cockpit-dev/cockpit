import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cockpit/cockpit.dart';
import 'package:cockpit/src/mcp/cockpit_mcp_api_tool.dart';
import 'package:cockpit/src/mcp/cockpit_mcp_api_tools.dart';
import 'package:cockpit/src/mcp/core/cockpit_mcp_roots_tracker.dart';
import 'package:cockpit/src/mcp/core/cockpit_mcp_tool_adapter.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:crypto/crypto.dart';
import 'package:dart_mcp/server.dart';
import 'package:path/path.dart' as p;
import 'package:stream_channel/stream_channel.dart';
import 'package:test/test.dart';

void main() {
  test('MCP server reports the running Cockpit release', () {
    final server = CockpitMcpServer.standard();

    expect(server.serverVersion, cockpitVersion);
    expect(
      CockpitMcpServer.standard(serverVersion: 'custom').serverVersion,
      'custom',
    );
  });

  test('standard tools advertise accurate safety and resume metadata', () {
    final server = CockpitMcpServer.standard();
    final tools = <String, CockpitMcpTool>{
      for (final tool in server.tools) tool.name: tool,
    };

    expect(tools, hasLength(server.tools.length));
    expect(tools['target_discover']!.annotations.readOnly, isTrue);
    expect(tools['target_discover']!.annotations.destructive, isFalse);
    expect(tools['target_register']!.annotations.readOnly, isFalse);
    expect(tools['target_register']!.annotations.idempotent, isTrue);
    expect(tools['root_remove']!.annotations.destructive, isTrue);
    expect(tools['operation_execute']!.annotations.destructive, isTrue);
    expect(tools['artifact_read']!.annotations.readOnly, isFalse);

    final eventSchema =
        tools['run_events']!.inputSchema['properties']! as Map<String, Object?>;
    expect(eventSchema, containsPair('timeoutMs', isA<Map<String, Object?>>()));
    expect(tools, contains('run_list'));

    final resources = <String>{
      for (final resource in server.resources) resource.definition.name,
    };
    expect(resources, contains('workspace_runs'));
  });

  test('MCP protocol validation enforces conditional target arguments', () {
    final target = CockpitMcpServer.standard().tools.singleWhere(
      (tool) => tool.name == 'target_register',
    );
    final schema = CockpitMcpToolAdapter.protocolToolFor(target).inputSchema;
    final errors = schema.validate(<String, Object?>{
      'workspaceId': 'workspace',
      'platform': 'android',
      'deviceId': 'device',
      'targetKind': 'nativeApp',
      'idempotencyKey': 'request',
    });
    expect(errors, isNotEmpty);
  });

  test('MCP instructions describe only registered capabilities', () {
    final server = CockpitMcpServer.standard();
    final channel = StreamChannelController<String>();
    final protocol = server.createProtocolServer(channel.local);
    addTearDown(() async {
      await channel.foreign.sink.close();
      await protocol.done;
    });
    expect(protocol.instructions, isNot(contains('prompts')));
  });

  test(
    'standard client cache recovers after initial provider failure',
    () async {
      final stub = await _McpSupervisorStub.create();
      addTearDown(stub.dispose);
      var attempts = 0;
      final server = CockpitMcpServer.standard(
        clientProvider: () async {
          attempts += 1;
          if (attempts == 1) {
            throw StateError('daemon temporarily unavailable');
          }
          return stub.client;
        },
      );
      final tool = server.tools.singleWhere(
        (item) => item.name == 'target_list',
      );

      await expectLater(
        tool.call(const <String, Object?>{'workspaceId': 'ws-1'}),
        throwsA(
          isA<CockpitMcpError>()
              .having((error) => error.code, 'code', -32000)
              .having(
                (error) => error.message,
                'message',
                contains('daemon temporarily unavailable'),
              )
              .having(
                (error) => error.data['code'],
                'data.code',
                'invalidState',
              ),
        ),
      );
      final recovered = await tool.call(const <String, Object?>{
        'workspaceId': 'ws-1',
      });
      expect(attempts, 2);
      expect(recovered['structuredContent'], <String, Object?>{
        'items': <Object?>[],
      });

      await tool.call(const <String, Object?>{'workspaceId': 'ws-1'});
      expect(attempts, 2);
    },
  );

  test(
    'case_validate and suite_validate map invalid formats to invalidArguments',
    () async {
      final stub = await _McpSupervisorStub.create();
      addTearDown(stub.dispose);
      final server = CockpitMcpServer.standard(
        clientProvider: () async => stub.client,
      );
      for (final name in const <String>['case_validate', 'suite_validate']) {
        final tool = server.tools.singleWhere((item) => item.name == name);
        await expectLater(
          tool.call(const <String, Object?>{
            'workspaceId': 'ws-1',
            'format': 'toml',
            'sourceText': 'id: x',
          }),
          throwsA(
            isA<CockpitMcpError>().having(
              (error) => error.code,
              'code',
              -32602,
            ),
          ),
          reason: name,
        );
      }
    },
  );

  test(
    'root_register, workspace_register, and artifact_read enforce path confinement',
    () async {
      final temp = await Directory.systemTemp.createTemp('cockpit-mcp-roots-');
      addTearDown(() => temp.delete(recursive: true));
      final rootDir = await Directory(p.join(temp.path, 'allowed')).create();
      final outsideDir = await Directory(p.join(temp.path, 'outside')).create();
      final canonicalRoot = await rootDir.resolveSymbolicLinks();
      final canonicalOutside = await outsideDir.resolveSymbolicLinks();
      if (!Platform.isWindows) {
        await Link(
          p.join(canonicalRoot, 'escape-link'),
        ).create(canonicalOutside);
      }

      final tracker = CockpitMcpRootsTracker()
        ..addFallbackRoots(<Root>[
          Root(uri: Uri.directory(canonicalRoot).toString()),
        ]);
      final stub = await _McpSupervisorStub.create(
        workspacePaths: <String>[canonicalRoot],
      );
      addTearDown(stub.dispose);
      final server = CockpitMcpServer.standard(
        clientProvider: () async => stub.client,
        rootsTracker: tracker,
      );
      final tools = <String, CockpitMcpTool>{
        for (final tool in server.tools) tool.name: tool,
      };

      await expectLater(
        tools['root_register']!.call(<String, Object?>{
          'path': canonicalOutside,
        }),
        throwsA(
          isA<CockpitMcpError>().having((error) => error.code, 'code', -32602),
        ),
      );
      await expectLater(
        tools['workspace_register']!.call(<String, Object?>{
          'rootId': 'root-1',
          'path': canonicalOutside,
        }),
        throwsA(
          isA<CockpitMcpError>().having((error) => error.code, 'code', -32602),
        ),
      );
      await expectLater(
        tools['workspace_rebind']!.call(<String, Object?>{
          'workspaceId': 'ws-1',
          'path': canonicalOutside,
          'expectedCheckoutId': 'checkout-1',
        }),
        throwsA(
          isA<CockpitMcpError>().having((error) => error.code, 'code', -32602),
        ),
      );
      await expectLater(
        tools['artifact_read']!.call(<String, Object?>{
          'runId': 'run-1',
          'artifactId': 'art-1',
          'outputPath': p.join(canonicalOutside, 'stolen.bin'),
        }),
        throwsA(
          isA<CockpitMcpError>().having((error) => error.code, 'code', -32602),
        ),
      );
      if (!Platform.isWindows) {
        await expectLater(
          tools['artifact_read']!.call(<String, Object?>{
            'runId': 'run-1',
            'artifactId': 'art-1',
            'outputPath': p.join(canonicalRoot, 'escape-link', 'stolen.bin'),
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

      final registered = await tools['root_register']!.call(<String, Object?>{
        'path': canonicalRoot,
      });
      expect(
        (registered['content']! as List<Object?>).single,
        containsPair('text', contains('rootId=root-1')),
      );

      final download = await tools['artifact_read']!.call(<String, Object?>{
        'runId': 'run-1',
        'artifactId': 'art-1',
        'outputPath': p.join(canonicalRoot, 'downloads', 'art.bin'),
      });
      expect(
        (download['structuredContent']! as Map<String, Object?>)['path'],
        p.join(canonicalRoot, 'downloads', 'art.bin'),
      );
    },
  );

  test(
    'artifact_read fails closed when no roots or workspaces are active',
    () async {
      final stub = await _McpSupervisorStub.create();
      addTearDown(stub.dispose);
      final server = CockpitMcpServer.standard(
        clientProvider: () async => stub.client,
      );
      final tool = server.tools.singleWhere(
        (item) => item.name == 'artifact_read',
      );
      await expectLater(
        tool.call(const <String, Object?>{
          'runId': 'run-1',
          'artifactId': 'art-1',
          'outputPath': '/etc/passwd',
        }),
        throwsA(
          isA<CockpitMcpError>().having((error) => error.code, 'code', -32602),
        ),
      );
    },
  );

  test(
    'root_register, workspace_register, and workspace_rebind fail closed when a roots-capable client advertises []',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'cockpit-mcp-empty-roots-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final targetDir = await Directory(p.join(temp.path, 'project')).create();
      final canonicalTarget = await targetDir.resolveSymbolicLinks();

      final tracker = CockpitMcpRootsTracker();
      await tracker.bind(
        clientSupportsRoots: true,
        readRoots: () async => const <Root>[],
      );
      expect(tracker.clientSupportsRoots, isTrue);
      expect(tracker.fallbackActive, isFalse);
      expect(tracker.effectiveRoots, isEmpty);

      final stub = await _McpSupervisorStub.create();
      addTearDown(stub.dispose);
      final server = CockpitMcpServer.standard(
        clientProvider: () async => stub.client,
        rootsTracker: tracker,
      );
      final tools = <String, CockpitMcpTool>{
        for (final tool in server.tools) tool.name: tool,
      };

      await expectLater(
        tools['root_register']!.call(<String, Object?>{
          'path': canonicalTarget,
        }),
        throwsA(
          isA<CockpitMcpError>().having((error) => error.code, 'code', -32602),
        ),
      );
      await expectLater(
        tools['workspace_register']!.call(<String, Object?>{
          'rootId': 'root-1',
          'path': canonicalTarget,
        }),
        throwsA(
          isA<CockpitMcpError>().having((error) => error.code, 'code', -32602),
        ),
      );
      await expectLater(
        tools['workspace_rebind']!.call(<String, Object?>{
          'workspaceId': 'ws-1',
          'path': canonicalTarget,
          'expectedCheckoutId': 'checkout-1',
        }),
        throwsA(
          isA<CockpitMcpError>().having((error) => error.code, 'code', -32602),
        ),
      );
    },
  );

  test(
    'compact tool summary emits useful bounded text instead of placeholder',
    () {
      expect(
        cockpitMcpCompactToolSummary('target_list', const <String, Object?>{
          'items': <Object?>[
            <String, Object?>{'targetId': 't1'},
          ],
        }),
        'target_list: items=1',
      );
      expect(
        cockpitMcpCompactToolSummary('custom_tool', <String, Object?>{
          'payload': 'a' * 1000,
        }),
        allOf(contains('custom_tool:'), hasLength(512), endsWith('...')),
      );
      expect(
        cockpitMcpCompactToolSummary('empty_tool', const <String, Object?>{}),
        'empty_tool completed.',
      );
      // Emoji right across the 80-code-unit value clip boundary must never
      // leave an unpaired UTF-16 lead surrogate.
      final summary = cockpitMcpCompactToolSummary(
        'unicode_tool',
        <String, Object?>{'status': '${'a' * 76}🚀end'},
      );
      for (var i = 0; i < summary.length; i += 1) {
        final unit = summary.codeUnitAt(i);
        if (unit >= 0xD800 && unit <= 0xDBFF) {
          expect(i + 1 < summary.length, isTrue);
          final next = summary.codeUnitAt(i + 1);
          expect(next >= 0xDC00 && next <= 0xDFFF, isTrue);
          i += 1;
        }
      }
      expect(utf8.encode(summary), isNotEmpty);
    },
  );

  test(
    'readonly profile exposes only readOnly tools even when mutating tools are explicitly enabled',
    () {
      final server = CockpitMcpServer.standard();
      final readonlyConfig = CockpitMcpFeatureConfiguration.forProfile(
        CockpitMcpProfile.readonly,
        enabledNames: const <String>{
          'root_remove',
          'dev_command',
          'dev_world',
          'case_run',
        },
      );
      final enabled = server.tools
          .where((tool) => readonlyConfig.isEnabled(tool.definition))
          .toList(growable: false);
      final enabledNames = enabled.map((tool) => tool.name).toSet();

      expect(enabled, isNotEmpty);
      expect(
        enabled.every((tool) => tool.annotations.readOnly),
        isTrue,
        reason: 'readonly profile leaked a non-readOnly tool.',
      );
      for (final forbidden in const <String>[
        'root_register',
        'root_remove',
        'workspace_register',
        'workspace_rebind',
        'workspace_unregister',
        'target_register',
        'target_launch',
        'operation_execute',
        'case_run',
        'suite_run',
        'run_cancel',
        'artifact_read',
        'dev_goto',
        'dev_world',
        'dev_command',
        'dart_fix',
        'dart_format',
        'run_tests',
        'pub',
        'create_project',
        'recorder_start',
        'recorder_pause',
        'recorder_resume',
        'recorder_stop',
        'recorder_export',
      ]) {
        expect(enabledNames, isNot(contains(forbidden)), reason: forbidden);
      }
      expect(
        enabledNames,
        containsAll(const <String>[
          'target_list',
          'dev_inspect',
          'dev_diagnose',
          'run_events',
          'analyze_files',
          'recorder_status',
        ]),
      );

      final coreConfig = CockpitMcpFeatureConfiguration.forProfile(
        CockpitMcpProfile.core,
      );
      final allConfig = CockpitMcpFeatureConfiguration.forProfile(
        CockpitMcpProfile.all,
      );
      expect(
        server.tools.where((t) => coreConfig.isEnabled(t.definition)).length,
        lessThan(
          server.tools.where((t) => allConfig.isEnabled(t.definition)).length,
        ),
      );
      final devWorld = server.tools.singleWhere((t) => t.name == 'dev_world');
      expect(
        devWorld.categories,
        contains(CockpitMcpFeatureCategory.execution),
      );
      expect(
        devWorld.categories,
        isNot(contains(CockpitMcpFeatureCategory.inspection)),
      );
      expect(CockpitMcpProfile.parse('readonly'), CockpitMcpProfile.readonly);
    },
  );

  test(
    'CockpitMcpApiTool maps outputTooLarge, ArgumentError, StateError, and FileSystemException to structured errors',
    () async {
      final stub = await _McpSupervisorStub.create();
      addTearDown(stub.dispose);

      CockpitMcpApiTool makeTool(
        Future<Map<String, Object?>> Function(
          CockpitSupervisorApiClient api,
          Map<String, Object?> arguments,
        )
        action,
      ) => CockpitMcpApiTool(
        client: () async => stub.client,
        name: 'probe',
        description: 'Test probe.',
        inputSchema: const <String, Object?>{'type': 'object'},
        action: action,
      );

      final oversized = await CockpitMcpToolAdapter.invoke(
        makeTool(
          (_, _) async => <String, Object?>{
            'blob': 'x' * (cockpitSupervisorMaximumResponseBytes + 128),
          },
        ),
        const <String, Object?>{},
      );
      expect(oversized.isError, isTrue);
      final oversizedError =
          oversized.structuredContent!['error']! as Map<String, Object?>;
      final oversizedData = oversizedError['data']! as Map<String, Object?>;
      expect(oversizedData['code'], 'outputTooLarge');
      expect(oversizedData['hint'], contains('artifact_read'));
      expect(
        oversizedData['actualBytes'],
        greaterThan(cockpitSupervisorMaximumResponseBytes),
      );

      final argError = await CockpitMcpToolAdapter.invoke(
        makeTool((_, _) async => throw ArgumentError('bad param')),
        const <String, Object?>{},
      );
      final argPayload =
          argError.structuredContent!['error']! as Map<String, Object?>;
      expect(argPayload['code'], -32602);
      expect(
        (argPayload['data']! as Map<String, Object?>)['code'],
        'invalidArgument',
      );
      expect((argPayload['data']! as Map<String, Object?>)['hint'], isNotEmpty);

      final stateError = await CockpitMcpToolAdapter.invoke(
        makeTool((_, _) async => throw StateError('session gone')),
        const <String, Object?>{},
      );
      final statePayload =
          stateError.structuredContent!['error']! as Map<String, Object?>;
      expect(statePayload['code'], -32000);
      expect(
        (statePayload['data']! as Map<String, Object?>)['code'],
        'invalidState',
      );
      expect(
        (statePayload['data']! as Map<String, Object?>)['hint'],
        isNotEmpty,
      );

      final fsError = await CockpitMcpToolAdapter.invoke(
        makeTool(
          (_, _) async =>
              throw const FileSystemException('missing file', '/tmp/missing'),
        ),
        const <String, Object?>{},
      );
      final fsPayload =
          fsError.structuredContent!['error']! as Map<String, Object?>;
      expect(fsPayload['code'], -32000);
      expect(
        (fsPayload['data']! as Map<String, Object?>)['code'],
        'fileSystemError',
      );
      expect(
        (fsPayload['data']! as Map<String, Object?>)['path'],
        '/tmp/missing',
      );
      expect((fsPayload['data']! as Map<String, Object?>)['hint'], isNotEmpty);
    },
  );

  test(
    'api tools reject whitespace-only strings, advance run_events past gaps, and handle concurrency and disconnects',
    () async {
      final stub = await _McpSupervisorStub.create();
      addTearDown(stub.dispose);
      final tools = <String, CockpitMcpTool>{
        for (final tool in cockpitMcpApiTools(() async => stub.client))
          tool.name: tool,
      };

      await expectLater(
        tools['target_list']!.call(const <String, Object?>{
          'workspaceId': '   ',
        }),
        throwsA(
          isA<CockpitMcpError>().having((error) => error.code, 'code', -32602),
        ),
      );

      final gapResult =
          (await tools['run_events']!.call(const <String, Object?>{
                'runId': 'run-gap',
                'afterSequence': 0,
              }))['structuredContent']!
              as Map<String, Object?>;
      expect(gapResult['afterSequence'], 9);

      final concurrent = await Future.wait<Map<String, Object?>>(
        List<Future<Map<String, Object?>>>.generate(
          5,
          (_) => tools['target_list']!.call(const <String, Object?>{
            'workspaceId': 'ws-1',
          }),
        ),
      );
      expect(concurrent, hasLength(5));

      await stub.dispose();
      await expectLater(
        tools['target_list']!.call(const <String, Object?>{
          'workspaceId': 'ws-1',
        }),
        throwsA(
          isA<CockpitMcpError>().having((error) => error.code, 'code', -32000),
        ),
      );
    },
  );

  test(
    'CockpitMcpRootsTracker ignores out-of-order refreshes, swallows listener errors, and is post-dispose safe',
    () async {
      final tracker = CockpitMcpRootsTracker();
      final events = <int>[];
      final sub = tracker.onChanged.listen((_) => events.add(events.length));
      addTearDown(sub.cancel);

      final firstRefresh = Completer<List<Root>>();
      final secondRefresh = Completer<List<Root>>();
      final changed = StreamController<void>.broadcast();
      addTearDown(changed.close);

      var callCount = 0;
      await tracker.bind(
        clientSupportsRoots: true,
        readRoots: () async {
          callCount += 1;
          if (callCount == 1) return <Root>[Root(uri: 'file:///initial')];
          if (callCount == 2) return firstRefresh.future;
          if (callCount == 3) return secondRefresh.future;
          throw StateError('client disconnected');
        },
        rootsChanged: changed.stream,
      );
      expect(tracker.effectiveRoots.single.uri, 'file:///initial');

      // Trigger two overlapping refreshes where #2 finishes before #1.
      changed.add(null);
      changed.add(null);
      secondRefresh.complete(<Root>[Root(uri: 'file:///newer')]);
      await Future<void>.delayed(Duration.zero);
      expect(tracker.effectiveRoots.single.uri, 'file:///newer');

      firstRefresh.complete(<Root>[Root(uri: 'file:///stale')]);
      await Future<void>.delayed(Duration.zero);
      expect(tracker.effectiveRoots.single.uri, 'file:///newer');

      // Listener error must not become an unhandled async exception.
      changed.add(null);
      await Future<void>.delayed(Duration.zero);
      expect(tracker.effectiveRoots.single.uri, 'file:///newer');

      await tracker.dispose();
      tracker.addFallbackRoots(<Root>[Root(uri: 'file:///after')]);
      tracker.removeFallbackRoots(const <String>['file:///after']);
      await tracker.bind(
        clientSupportsRoots: false,
        readRoots: () async => const <Root>[],
      );
    },
  );
}

final class _McpSupervisorStub {
  _McpSupervisorStub._(this.home, this._server, this.client);

  static const String engineVersion = cockpitVersion;
  static const List<int> _artifactBytes = <int>[104, 101, 108, 108, 111];
  static final String _artifactSha = sha256.convert(_artifactBytes).toString();

  final Directory home;
  final HttpServer _server;
  final CockpitSupervisorApiClient client;

  static Future<_McpSupervisorStub> create({
    List<String> workspacePaths = const <String>[],
  }) async {
    final created = await Directory.systemTemp.createTemp('cockpit-mcp-stub-');
    final home = Directory(p.normalize(await created.resolveSymbolicLinks()));
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final now = DateTime.now().toUtc();
    server.listen((request) async {
      final response = request.response;
      final path = request.uri.path;
      if (path == '/_cockpit/health' || path == '/api/v2/server') {
        _writeJson(
          response,
          HttpStatus.ok,
          CockpitServerInfo(
            instanceId: 'mcp-stub',
            apiVersion: CockpitApiVersion(major: 2, minor: 0),
            engineVersion: engineVersion,
            startedAt: now,
          ).toJson(),
        );
        return;
      }
      if (path == '/api/v2/workspaces') {
        _writeJson(response, HttpStatus.ok, <String, Object?>{
          'items': <Object?>[
            for (final wsPath in workspacePaths)
              CockpitWorkspaceResource(
                workspaceId: 'ws-1',
                projectId: 'proj-1',
                checkoutId: 'checkout-1',
                rootId: 'root-1',
                canonicalPath: wsPath,
                filesystemIdentity: 'fs-1',
                state: CockpitWorkspaceState.active,
                registeredAt: now,
                updatedAt: now,
              ).toJson(),
          ],
          'totalCount': workspacePaths.length,
        });
        return;
      }
      if (path == '/api/v2/workspaces/ws-1/targets') {
        _writeJson(response, HttpStatus.ok, <String, Object?>{
          'items': const <Object?>[],
          'totalCount': 0,
        });
        return;
      }
      if (path == '/api/v2/roots' && request.method == 'POST') {
        final body =
            jsonDecode(await utf8.decoder.bind(request).join())
                as Map<Object?, Object?>;
        _writeJson(
          response,
          HttpStatus.created,
          CockpitRootResource(
            rootId: 'root-1',
            canonicalPath: body['path']! as String,
            filesystemIdentity: 'fs-1',
            state: CockpitRootState.active,
            registeredAt: now,
            updatedAt: now,
          ).toJson(),
        );
        return;
      }
      if (path == '/api/v2/runs/run-1/artifacts') {
        _writeJson(response, HttpStatus.ok, <String, Object?>{
          'items': <Object?>[
            CockpitArtifactResource(
              artifactId: 'art-1',
              runId: 'run-1',
              workspaceId: 'ws-1',
              kind: 'attempt.log',
              mediaType: 'text/plain',
              sizeBytes: _artifactBytes.length,
              sha256: _artifactSha,
              relativePath: 'art.bin',
              downloadUrl: '/api/v2/runs/run-1/artifacts/art-1',
              createdAt: now,
            ).toJson(),
          ],
          'totalCount': 1,
        });
        return;
      }
      if (path == '/api/v2/runs/run-gap/events') {
        response.statusCode = HttpStatus.ok;
        response.headers.contentType = ContentType('text', 'event-stream');
        response.write(
          'event: gap\n'
          'data: ${jsonEncode(CockpitEventReplayBoundary(requestedAfterSequence: 0, earliestAvailableSequence: 10, latestAvailableSequence: 15).toJson())}\n\n',
        );
        await response.close();
        return;
      }
      if (path == '/api/v2/runs/run-1/artifacts/art-1') {
        response.statusCode = HttpStatus.ok;
        response.headers
          ..contentType = ContentType.text
          ..contentLength = _artifactBytes.length
          ..set('Digest', 'sha-256=$_artifactSha');
        response.add(_artifactBytes);
        await response.close();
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
        instanceId: 'mcp-stub',
        processId: pid,
        processStartIdentity: identity!,
        endpoint: Uri.parse('http://127.0.0.1:${server.port}'),
        bearerToken: 'mcp-stub-wire-token-0123456789abcdef',
        apiMajor: 2,
        apiMinor: 0,
        engineVersion: engineVersion,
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
        requiredEngineVersion: engineVersion,
      ),
    );
    return _McpSupervisorStub._(home, server, client);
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
