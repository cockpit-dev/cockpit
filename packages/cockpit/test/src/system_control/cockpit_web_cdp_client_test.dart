import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/system_control/cockpit_system_control_profile.dart';
import 'package:cockpit/src/system_control/cockpit_web_cdp_client.dart';
import 'package:test/test.dart';

void main() {
  test(
    'cockpitProbeWebCdp uses non-JS-blocking Browser.getVersion instead of Runtime.evaluate',
    () async {
      final server = await _FakeCdpServer.start((method, params) {
        if (method == 'Runtime.evaluate') {
          fail('CDP probe must not evaluate JS while a dialog may be open.');
        }
        if (method == 'Browser.getVersion') {
          return <String, Object?>{'product': 'Chrome/130.0.0.0'};
        }
        throw StateError('Unexpected CDP method: $method');
      });
      addTearDown(server.close);

      final result = await cockpitProbeWebCdp(
        cdpUrl: server.httpUrl,
        timeout: const Duration(seconds: 2),
      );

      expect(result.available, isTrue);
      expect(result.webSocketUrl, server.webSocketUrl);
      expect(result.pageId, 'page-1');
      expect(server.commands.map((command) => command.method), <String>[
        'Browser.getVersion',
      ]);
    },
  );

  test('dismissSystemDialog honors accept and dismiss decisions', () async {
    final server = await _FakeCdpServer.start((method, params) {
      if (method == 'Page.handleJavaScriptDialog') {
        return const <String, Object?>{};
      }
      throw StateError('Unexpected CDP method: $method');
    });
    addTearDown(server.close);

    final accepted = await cockpitRunWebCdpAction(
      webSocketUrl: server.webSocketUrl,
      action: CockpitSystemControlAction.dismissSystemDialog,
      parameters: const <String, Object?>{'decision': 'accept'},
      timeout: const Duration(seconds: 2),
    );
    final dismissed = await cockpitRunWebCdpAction(
      webSocketUrl: server.webSocketUrl,
      action: CockpitSystemControlAction.dismissSystemDialog,
      parameters: const <String, Object?>{'decision': 'dismiss'},
      timeout: const Duration(seconds: 2),
    );
    final defaulted = await cockpitRunWebCdpAction(
      webSocketUrl: server.webSocketUrl,
      action: CockpitSystemControlAction.dismissSystemDialog,
      parameters: const <String, Object?>{},
      timeout: const Duration(seconds: 2),
    );

    expect(accepted.changed, isTrue);
    expect(dismissed.changed, isTrue);
    expect(defaulted.changed, isTrue);
    expect(
      server.commands.map((command) => command.params['accept']).toList(),
      <Object?>[true, false, false],
    );
    await expectLater(
      cockpitRunWebCdpAction(
        webSocketUrl: server.webSocketUrl,
        action: CockpitSystemControlAction.dismissSystemDialog,
        parameters: const <String, Object?>{'decision': 'maybe'},
        timeout: const Duration(seconds: 2),
      ),
      throwsA(
        isA<CockpitWebCdpException>().having(
          (error) => error.code,
          'code',
          'invalidWebCdpParameter',
        ),
      ),
    );
  });

  test(
    'dismissSystemDialog returns changed false when no dialog exists',
    () async {
      final server = await _FakeCdpServer.start(
        (_, _) => throw const _FakeCdpError(-32000, 'No dialog is showing'),
      );
      addTearDown(server.close);

      final result = await cockpitRunWebCdpAction(
        webSocketUrl: server.webSocketUrl,
        action: CockpitSystemControlAction.dismissSystemDialog,
        parameters: const <String, Object?>{'decision': 'accept'},
        timeout: const Duration(seconds: 2),
      );

      expect(result.changed, isFalse);
    },
  );

  test(
    'captureScreenshot, setAppearance, setLocation, and grantPermission wire live CDP commands',
    () async {
      final server = await _FakeCdpServer.start((method, params) {
        return switch (method) {
          'Page.captureScreenshot' => <String, Object?>{'data': 'iVBORw0KGgo='},
          'Emulation.setEmulatedMedia' ||
          'Emulation.setGeolocationOverride' ||
          'Browser.grantPermissions' => const <String, Object?>{},
          _ => throw StateError('Unexpected CDP method: $method'),
        };
      });
      addTearDown(server.close);

      final shot = await cockpitRunWebCdpAction(
        webSocketUrl: server.webSocketUrl,
        action: CockpitSystemControlAction.captureScreenshot,
        parameters: const <String, Object?>{},
        timeout: const Duration(seconds: 2),
      );
      expect(shot.stdout, 'iVBORw0KGgo=');

      final appearance = await cockpitRunWebCdpAction(
        webSocketUrl: server.webSocketUrl,
        action: CockpitSystemControlAction.setAppearance,
        parameters: const <String, Object?>{'appearance': 'dark'},
        timeout: const Duration(seconds: 2),
      );
      expect(appearance.changed, isTrue);

      final location = await cockpitRunWebCdpAction(
        webSocketUrl: server.webSocketUrl,
        action: CockpitSystemControlAction.setLocation,
        parameters: const <String, Object?>{
          'latitude': 37.7749,
          'longitude': -122.4194,
        },
        timeout: const Duration(seconds: 2),
      );
      expect(location.changed, isTrue);

      final permission = await cockpitRunWebCdpAction(
        webSocketUrl: server.webSocketUrl,
        action: CockpitSystemControlAction.grantPermission,
        parameters: const <String, Object?>{
          'permission': 'geolocation',
          'origin': 'https://example.test',
        },
        timeout: const Duration(seconds: 2),
      );
      expect(permission.changed, isTrue);

      expect(server.commands[0].method, 'Page.captureScreenshot');
      expect(server.commands[0].params, <String, Object?>{'format': 'png'});
      expect(server.commands[1].method, 'Emulation.setEmulatedMedia');
      expect(server.commands[1].params, <String, Object?>{
        'features': <Map<String, String>>[
          <String, String>{'name': 'prefers-color-scheme', 'value': 'dark'},
        ],
      });
      expect(server.commands[2].method, 'Emulation.setGeolocationOverride');
      expect(server.commands[2].params, <String, Object?>{
        'latitude': 37.7749,
        'longitude': -122.4194,
        'accuracy': 1,
      });
      expect(server.commands[3].method, 'Browser.grantPermissions');
      expect(server.commands[3].params, <String, Object?>{
        'permissions': <String>['geolocation'],
        'origin': 'https://example.test',
      });
    },
  );

  test(
    'CDP capability validation rejects invalid screenshot, appearance, location, and permission',
    () async {
      final server = await _FakeCdpServer.start(
        (method, params) => method == 'Page.captureScreenshot'
            ? const <String, Object?>{'data': ''}
            : const <String, Object?>{},
      );
      addTearDown(server.close);

      await expectLater(
        cockpitRunWebCdpAction(
          webSocketUrl: server.webSocketUrl,
          action: CockpitSystemControlAction.captureScreenshot,
          parameters: const <String, Object?>{},
          timeout: const Duration(seconds: 2),
        ),
        throwsA(
          isA<CockpitWebCdpException>().having(
            (e) => e.code,
            'code',
            'webScreenshotInvalid',
          ),
        ),
      );
      await expectLater(
        cockpitRunWebCdpAction(
          webSocketUrl: server.webSocketUrl,
          action: CockpitSystemControlAction.setAppearance,
          parameters: const <String, Object?>{'appearance': 'sepia'},
          timeout: const Duration(seconds: 2),
        ),
        throwsA(isA<CockpitWebCdpException>()),
      );
      await expectLater(
        cockpitRunWebCdpAction(
          webSocketUrl: server.webSocketUrl,
          action: CockpitSystemControlAction.setLocation,
          parameters: const <String, Object?>{'latitude': 91, 'longitude': 0},
          timeout: const Duration(seconds: 2),
        ),
        throwsA(isA<CockpitWebCdpException>()),
      );
      await expectLater(
        cockpitRunWebCdpAction(
          webSocketUrl: server.webSocketUrl,
          action: CockpitSystemControlAction.grantPermission,
          parameters: const <String, Object?>{'permission': '   '},
          timeout: const Duration(seconds: 2),
        ),
        throwsA(isA<CockpitWebCdpException>()),
      );
    },
  );

  test(
    'pressKey emits accurate KeyboardEvent codes for digits, punctuation, letters, and unicode',
    () async {
      final server = await _FakeCdpServer.start(
        (_, _) => const <String, Object?>{},
      );
      addTearDown(server.close);

      for (final key in const <String>['1', '.', '-', '!', 'a', '你']) {
        await cockpitRunWebCdpAction(
          webSocketUrl: server.webSocketUrl,
          action: CockpitSystemControlAction.pressKey,
          parameters: <String, Object?>{'key': key},
          timeout: const Duration(seconds: 2),
        );
      }

      final keyDowns = server.commands
          .where((command) => command.params['type'] == 'rawKeyDown')
          .toList(growable: false);
      expect(keyDowns[0].params['code'], 'Digit1');
      expect(keyDowns[0].params['windowsVirtualKeyCode'], 49);
      expect(keyDowns[1].params['code'], 'Period');
      expect(keyDowns[1].params['windowsVirtualKeyCode'], 190);
      expect(keyDowns[2].params['code'], 'Minus');
      expect(keyDowns[2].params['windowsVirtualKeyCode'], 189);
      expect(keyDowns[3].params['code'], 'Digit1');
      expect(keyDowns[3].params['windowsVirtualKeyCode'], 49);
      expect(keyDowns[4].params['code'], 'KeyA');
      expect(keyDowns[4].params['windowsVirtualKeyCode'], 65);
      expect(keyDowns[5].params.containsKey('code'), isFalse);
      expect(keyDowns[5].params['key'], '你');
    },
  );

  test(
    'readUiTree script walks descendants of visibility:hidden ancestors and guards checked',
    () async {
      String? capturedExpression;
      final server = await _FakeCdpServer.start((method, params) {
        if (method == 'Runtime.evaluate') {
          capturedExpression = params['expression'] as String?;
          return <String, Object?>{
            'result': <String, Object?>{
              'type': 'object',
              'value': <String, Object?>{
                'tree': <String, Object?>{
                  'role': 'html',
                  'frame': <String, Object?>{
                    'x': 0,
                    'y': 0,
                    'width': 800,
                    'height': 600,
                  },
                  'children': <Object?>[],
                },
                'nodeCount': 1,
                'truncated': false,
                'url': 'https://example.test/',
              },
            },
          };
        }
        throw StateError('Unexpected CDP method: $method');
      });
      addTearDown(server.close);

      await cockpitRunWebCdpAction(
        webSocketUrl: server.webSocketUrl,
        action: CockpitSystemControlAction.readUiTree,
        parameters: const <String, Object?>{},
        timeout: const Duration(seconds: 2),
      );

      expect(capturedExpression, isNotNull);
      expect(
        capturedExpression,
        contains("const isHidden = style.visibility === 'hidden';"),
      );
      expect(capturedExpression, contains('if (isHidden && !forceRoot)'));
      expect(
        capturedExpression,
        contains("(element.type === 'checkbox' || element.type === 'radio')"),
      );
      expect(capturedExpression, isNot(contains("if ('checked' in element)")));
    },
  );
}

final class _FakeCdpError {
  const _FakeCdpError(this.code, this.message);

  final int code;
  final String message;
}

final class _FakeCdpServer {
  _FakeCdpServer._(this._server, this._handler);

  final HttpServer _server;
  final Object? Function(String method, Map<String, Object?> params) _handler;
  final List<({String method, Map<String, Object?> params})> commands =
      <({String method, Map<String, Object?> params})>[];
  final List<WebSocket> _sockets = <WebSocket>[];

  String get httpUrl => 'http://127.0.0.1:${_server.port}';
  String get webSocketUrl => 'ws://127.0.0.1:${_server.port}/devtools/page/1';

  static Future<_FakeCdpServer> start(
    Object? Function(String method, Map<String, Object?> params) handler,
  ) async {
    final httpServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fake = _FakeCdpServer._(httpServer, handler);
    httpServer.listen(fake._handleRequest);
    return fake;
  }

  Future<void> _handleRequest(HttpRequest request) async {
    if (request.uri.path == '/json/list') {
      request.response
        ..headers.contentType = ContentType.json
        ..write(
          jsonEncode(<Map<String, Object?>>[
            <String, Object?>{
              'id': 'page-1',
              'type': 'page',
              'url': 'https://example.test/',
              'webSocketDebuggerUrl': webSocketUrl,
            },
          ]),
        );
      await request.response.close();
      return;
    }
    if (WebSocketTransformer.isUpgradeRequest(request)) {
      final socket = await WebSocketTransformer.upgrade(request);
      _sockets.add(socket);
      socket.listen((raw) {
        final decoded = jsonDecode(raw as String) as Map<String, Object?>;
        final id = decoded['id'];
        final method = decoded['method'] as String;
        final params = decoded['params'] is Map<Object?, Object?>
            ? Map<String, Object?>.from(
                decoded['params'] as Map<Object?, Object?>,
              )
            : const <String, Object?>{};
        commands.add((method: method, params: params));
        try {
          final result = _handler(method, params);
          socket.add(jsonEncode(<String, Object?>{'id': id, 'result': result}));
        } on _FakeCdpError catch (error) {
          socket.add(
            jsonEncode(<String, Object?>{
              'id': id,
              'error': <String, Object?>{
                'code': error.code,
                'message': error.message,
              },
            }),
          );
        }
      });
      return;
    }
    request.response.statusCode = HttpStatus.notFound;
    await request.response.close();
  }

  Future<void> close() async {
    for (final socket in _sockets) {
      await socket.close();
    }
    await _server.close(force: true);
  }
}
