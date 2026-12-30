import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/system_control/cockpit_ios_webdriver_agent_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

void main() {
  final baseUri = Uri.parse('http://127.0.0.1:8100');

  test('full source flag survives the internal command round trip', () {
    final command = CockpitIosWdaCommand(
      baseUri: baseUri,
      action: CockpitIosWdaAction.readUiTree,
      fullSource: true,
    );
    final encoded = CockpitIosWebDriverAgentClient.commandToArguments(command);
    final decoded = CockpitIosWebDriverAgentClient.commandFromArguments(
      encoded,
    );

    expect(decoded.fullSource, isTrue);
    expect(decoded.stabilitySnapshot, isFalse);
    expect(decoded.action, CockpitIosWdaAction.readUiTree);
  });

  MockClient clientWithSession(
    Future<http.Response> Function(http.Request request) onSessionRequest,
  ) {
    return MockClient((request) async {
      if (request.method == 'GET' && request.url.path == '/status') {
        return http.Response(
          jsonEncode(<String, Object?>{
            'sessionId': 'session-1',
            'value': <String, Object?>{'ready': true},
          }),
          200,
        );
      }
      return onSessionRequest(request);
    });
  }

  test('pressHome posts to the root homescreen endpoint', () async {
    final requests = <http.Request>[];
    final client = clientWithSession((request) async {
      requests.add(request);
      return http.Response(jsonEncode(<String, Object?>{'value': null}), 200);
    });

    final result = await CockpitIosWebDriverAgentClient(httpClient: client).run(
      CockpitIosWdaCommand(
        baseUri: baseUri,
        action: CockpitIosWdaAction.pressHome,
      ),
      timeout: const Duration(seconds: 2),
    );

    expect(result, 'pressHome');
    expect(requests.single.method, 'POST');
    expect(requests.single.url.path, '/wda/homescreen');
  });

  test('tap uses the native WDA coordinate endpoint', () async {
    final requests = <http.Request>[];
    final client = clientWithSession((request) async {
      requests.add(request);
      return http.Response(jsonEncode(<String, Object?>{'value': null}), 200);
    });

    await CockpitIosWebDriverAgentClient(httpClient: client).run(
      CockpitIosWdaCommand(
        baseUri: baseUri,
        action: CockpitIosWdaAction.tap,
        parameters: const <String, Object?>{'x': 120, 'y': 240},
      ),
      timeout: const Duration(seconds: 2),
    );

    expect(requests.single.url.path, '/session/session-1/wda/tap');
    final payload = jsonDecode(requests.single.body) as Map<String, Object?>;
    expect(payload, <String, Object?>{'x': 120, 'y': 240});
  });

  test('readUiTree uses foreground JSON source by default', () async {
    final requests = <http.Request>[];
    final client = clientWithSession((request) async {
      requests.add(request);
      return http.Response(
        jsonEncode(<String, Object?>{
          'value': <String, Object?>{
            'type': 'Application',
            'rect': <String, Object?>{
              'x': 0,
              'y': 0,
              'width': 402,
              'height': 874,
            },
          },
        }),
        200,
      );
    });

    final result = await CockpitIosWebDriverAgentClient(httpClient: client).run(
      CockpitIosWdaCommand(
        baseUri: baseUri,
        action: CockpitIosWdaAction.readUiTree,
      ),
      timeout: const Duration(seconds: 2),
    );

    expect(jsonDecode(result), <String, Object?>{
      'type': 'Application',
      'rect': <String, Object?>{'x': 0, 'y': 0, 'width': 402, 'height': 874},
    });
    expect(requests.single.url.path, '/source');
    expect(requests.single.url.queryParameters, <String, String>{
      'format': 'json',
    });
  });

  test('readUiTree can use the session source as a locator fallback', () async {
    final requests = <http.Request>[];
    final client = clientWithSession((request) async {
      requests.add(request);
      return http.Response(
        jsonEncode(<String, Object?>{
          'value': <String, Object?>{
            'type': 'Application',
            'rect': <String, Object?>{
              'x': 0,
              'y': 0,
              'width': 402,
              'height': 874,
            },
          },
        }),
        200,
      );
    });

    await CockpitIosWebDriverAgentClient(httpClient: client).run(
      CockpitIosWdaCommand(
        baseUri: baseUri,
        action: CockpitIosWdaAction.readUiTree,
        parameters: const <String, Object?>{'source': 'session'},
      ),
      timeout: const Duration(seconds: 2),
    );

    expect(requests.single.url.path, '/session/session-1/source');
    expect(requests.single.url.queryParameters, <String, String>{
      'format': 'json',
    });
  });

  test(
    'resolveElement uses WDA accessibility id and returns its rect',
    () async {
      final requests = <http.Request>[];
      final client = clientWithSession((request) async {
        requests.add(request);
        if (request.url.path.endsWith('/element')) {
          return http.Response(
            jsonEncode(<String, Object?>{
              'value': <String, Object?>{
                'element-6066-11e4-a52e-4f735466cecf': 'element-1',
              },
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode(<String, Object?>{
            'value': <String, Object?>{
              'x': 10,
              'y': 20,
              'width': 100,
              'height': 40,
            },
          }),
          200,
        );
      });

      final result = await CockpitIosWebDriverAgentClient(httpClient: client)
          .run(
            CockpitIosWdaCommand(
              baseUri: baseUri,
              action: CockpitIosWdaAction.resolveElement,
              parameters: const <String, Object?>{
                'using': 'accessibility id',
                'value': 'New task',
              },
            ),
            timeout: const Duration(seconds: 2),
          );

      expect(jsonDecode(result), <String, Object?>{
        'x': 10,
        'y': 20,
        'width': 100,
        'height': 40,
      });
      expect(requests, hasLength(2));
      expect(requests.first.url.path, '/session/session-1/element');
      expect(jsonDecode(requests.first.body), <String, Object?>{
        'using': 'accessibility id',
        'value': 'New task',
      });
      expect(
        requests.last.url.path,
        '/session/session-1/element/element-1/rect',
      );
    },
  );

  test('stability snapshots exclude expensive WDA attributes', () async {
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      if (request.url.path == '/wda/status') {
        return http.Response(
          jsonEncode(<String, Object?>{
            'sessionId': 'session-1',
            'value': <String, Object?>{'ready': true},
          }),
          200,
        );
      }
      return http.Response(
        jsonEncode(<String, Object?>{'value': '<App />'}),
        200,
      );
    });

    final result = await CockpitIosWebDriverAgentClient(httpClient: client).run(
      CockpitIosWdaCommand(
        baseUri: Uri.parse('http://127.0.0.1:8100/wda?stale=true'),
        action: CockpitIosWdaAction.readUiTree,
        stabilitySnapshot: true,
      ),
      timeout: const Duration(seconds: 2),
    );

    expect(result, '<App />');
    expect(requests, hasLength(2));
    expect(requests.last.url.path, '/wda/source');
    expect(requests.last.url.queryParameters, <String, String>{
      'format': 'xml',
      'excluded_attributes': 'visible,accessible',
    });
    expect(requests.last.url.queryParameters, isNot(contains('stale')));
  });

  test('full source keeps XML attributes for bounded recovery', () async {
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      if (request.url.path == '/wda/status') {
        return http.Response(
          jsonEncode(<String, Object?>{
            'sessionId': 'session-1',
            'value': <String, Object?>{'ready': true},
          }),
          200,
        );
      }
      return http.Response(
        jsonEncode(<String, Object?>{'value': '<App />'}),
        200,
      );
    });

    final result = await CockpitIosWebDriverAgentClient(httpClient: client).run(
      CockpitIosWdaCommand(
        baseUri: Uri.parse('http://127.0.0.1:8100/wda?stale=true'),
        action: CockpitIosWdaAction.readUiTree,
        fullSource: true,
      ),
      timeout: const Duration(seconds: 2),
    );

    expect(result, '<App />');
    expect(requests, hasLength(2));
    expect(requests.last.url.path, '/wda/source');
    expect(requests.last.url.queryParameters, <String, String>{
      'format': 'xml',
    });
    expect(requests.last.url.queryParameters, isNot(contains('stale')));
  });

  test('creates a session when status has no session id', () async {
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      if (request.method == 'GET' && request.url.path == '/status') {
        return http.Response(
          jsonEncode(<String, Object?>{
            'value': <String, Object?>{'ready': true},
          }),
          200,
        );
      }
      if (request.method == 'POST' && request.url.path == '/session') {
        return http.Response(
          jsonEncode(<String, Object?>{
            'value': <String, Object?>{'sessionId': 'created-session'},
          }),
          200,
        );
      }
      return http.Response(jsonEncode(<String, Object?>{'value': null}), 200);
    });

    await CockpitIosWebDriverAgentClient(httpClient: client).run(
      CockpitIosWdaCommand(
        baseUri: baseUri,
        action: CockpitIosWdaAction.dismissKeyboard,
      ),
      timeout: const Duration(seconds: 2),
    );

    expect(
      requests.map((request) => request.url.path),
      containsAll(<String>[
        '/status',
        '/session',
        '/session/created-session/wda/keyboard/dismiss',
      ]),
    );
  });

  test('dismissSystemDialog dismiss posts alert dismiss', () async {
    final requests = <http.Request>[];
    final client = clientWithSession((request) async {
      requests.add(request);
      return http.Response(jsonEncode(<String, Object?>{'value': null}), 200);
    });

    await CockpitIosWebDriverAgentClient(httpClient: client).run(
      CockpitIosWdaCommand(
        baseUri: baseUri,
        action: CockpitIosWdaAction.dismissSystemDialog,
        parameters: const <String, Object?>{'decision': 'dismiss'},
      ),
      timeout: const Duration(seconds: 2),
    );

    expect(requests.single.url.path, '/session/session-1/alert/dismiss');
  });

  test('failures surface the W3C error and message fields', () async {
    final client = clientWithSession((request) async {
      return http.Response(
        jsonEncode(<String, Object?>{
          'value': <String, Object?>{
            'error': 'no such alert',
            'message':
                'An attempt was made to operate on a modal dialog '
                'when one was not open',
          },
        }),
        404,
      );
    });

    await expectLater(
      CockpitIosWebDriverAgentClient(httpClient: client).run(
        CockpitIosWdaCommand(
          baseUri: baseUri,
          action: CockpitIosWdaAction.dismissSystemDialog,
        ),
        timeout: const Duration(seconds: 2),
      ),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          allOf(contains('no such alert'), contains('modal dialog')),
        ),
      ),
    );
  });

  test(
    'resolveBlockers relaunches the app through the injected runner',
    () async {
      final commands = <List<String>>[];
      final client = clientWithSession((request) async {
        return http.Response(jsonEncode(<String, Object?>{'value': null}), 200);
      });

      final result =
          await CockpitIosWebDriverAgentClient(
            httpClient: client,
            processRunner: (executable, arguments) async {
              commands.add(<String>[executable, ...arguments]);
              return ProcessResult(0, 0, '', '');
            },
          ).run(
            CockpitIosWdaCommand(
              baseUri: baseUri,
              action: CockpitIosWdaAction.resolveBlockers,
              parameters: const <String, Object?>{
                'appId': 'dev.cockpit.example',
                'deviceId': '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
              },
            ),
            timeout: const Duration(seconds: 2),
          );

      expect(result, contains('resolveBlockers'));
      expect(commands.single, <String>[
        'xcrun',
        'simctl',
        'launch',
        '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
        'dev.cockpit.example',
      ]);
    },
  );

  test(
    'resolveBlockers treats a CoreDevice UUID with isPhysical=true as physical',
    () async {
      final requests = <http.Request>[];
      final commands = <List<String>>[];
      final client = clientWithSession((request) async {
        requests.add(request);
        return http.Response(jsonEncode(<String, Object?>{'value': null}), 200);
      });

      await CockpitIosWebDriverAgentClient(
        httpClient: client,
        processRunner: (executable, arguments) async {
          commands.add(<String>[executable, ...arguments]);
          return ProcessResult(0, 0, '', '');
        },
      ).run(
        CockpitIosWdaCommand(
          baseUri: baseUri,
          action: CockpitIosWdaAction.resolveBlockers,
          parameters: const <String, Object?>{
            'appId': 'dev.cockpit.example',
            'deviceId': '6FD25DED-11E9-4AE9-B4B5-EDF4601981DC',
            'isPhysical': true,
          },
        ),
        timeout: const Duration(seconds: 2),
      );

      expect(commands, isEmpty);
      expect(
        requests.map((request) => request.url.path),
        contains('/session/session-1/wda/apps/activate'),
      );
    },
  );

  test(
    'reuses one http client per run and caches session across calls',
    () async {
      var createdClients = 0;
      var statusCalls = 0;
      final wdaClient = CockpitIosWebDriverAgentClient(
        httpClientFactory: () {
          createdClients += 1;
          return MockClient((request) async {
            if (request.url.path == '/status') {
              statusCalls += 1;
              return http.Response(
                jsonEncode(<String, Object?>{
                  'sessionId': 'cached-session',
                  'value': <String, Object?>{'ready': true},
                }),
                200,
              );
            }
            return http.Response(
              jsonEncode(<String, Object?>{'value': null}),
              200,
            );
          });
        },
      );

      await wdaClient.run(
        CockpitIosWdaCommand(
          baseUri: baseUri,
          action: CockpitIosWdaAction.tap,
          parameters: const <String, Object?>{'x': 10, 'y': 20},
        ),
        timeout: const Duration(seconds: 2),
      );
      expect(createdClients, 1);
      expect(statusCalls, 1);

      await wdaClient.run(
        CockpitIosWdaCommand(
          baseUri: baseUri,
          action: CockpitIosWdaAction.dismissKeyboard,
        ),
        timeout: const Duration(seconds: 2),
      );
      expect(createdClients, 2);
      expect(statusCalls, 1);
    },
  );

  test(
    'clears cached session when WDA responds with invalid session id',
    () async {
      var statusCalls = 0;
      var failFirstAction = true;
      final client = MockClient((request) async {
        if (request.url.path == '/status') {
          statusCalls += 1;
          return http.Response(
            jsonEncode(<String, Object?>{
              'sessionId': 'session-$statusCalls',
              'value': <String, Object?>{'ready': true},
            }),
            200,
          );
        }
        if (failFirstAction) {
          failFirstAction = false;
          return http.Response(
            jsonEncode(<String, Object?>{
              'value': <String, Object?>{'error': 'invalid session id'},
            }),
            404,
          );
        }
        return http.Response(jsonEncode(<String, Object?>{'value': null}), 200);
      });

      final wdaClient = CockpitIosWebDriverAgentClient(httpClient: client);
      await expectLater(
        wdaClient.run(
          CockpitIosWdaCommand(
            baseUri: baseUri,
            action: CockpitIosWdaAction.dismissKeyboard,
          ),
          timeout: const Duration(seconds: 2),
        ),
        throwsStateError,
      );
      await wdaClient.run(
        CockpitIosWdaCommand(
          baseUri: baseUri,
          action: CockpitIosWdaAction.dismissKeyboard,
        ),
        timeout: const Duration(seconds: 2),
      );
      expect(statusCalls, 2);
    },
  );

  test(
    'tapNotification shares a single deadline across multi-step requests',
    () async {
      var step = 0;
      final client = MockClient((request) async {
        step += 1;
        if (request.url.path == '/status') {
          return http.Response(
            jsonEncode(<String, Object?>{
              'sessionId': 'session-1',
              'value': <String, Object?>{'ready': true},
            }),
            200,
          );
        }
        await Future<void>.delayed(const Duration(milliseconds: 90));
        if (request.url.path.endsWith('/window/size')) {
          return http.Response(
            jsonEncode(<String, Object?>{
              'value': <String, Object?>{'width': 400, 'height': 800},
            }),
            200,
          );
        }
        return http.Response(jsonEncode(<String, Object?>{'value': null}), 200);
      });

      await expectLater(
        CockpitIosWebDriverAgentClient(httpClient: client).run(
          CockpitIosWdaCommand(
            baseUri: baseUri,
            action: CockpitIosWdaAction.tapNotification,
            parameters: const <String, Object?>{'text': 'Order ready'},
          ),
          timeout: const Duration(milliseconds: 140),
        ),
        throwsA(isA<TimeoutException>()),
      );
      expect(step, lessThanOrEqualTo(3));
    },
  );

  test('decodes XML entities and prefers smallest-area leaf matching node', () {
    expect(
      cockpitDecodeXmlEntities(
        'A &amp; B &lt;tag&gt; &quot;q&quot; &apos;s&apos; &#x26; &#38; &amp;lt;',
      ),
      'A & B <tag> "q" \'s\' & & &lt;',
    );

    const xml = '''
<XCUIElementTypeApplication name="App &amp; More" x="0" y="0" width="400" height="800">
  <XCUIElementTypeCell label="Order &amp; Pay" x="0" y="100" width="400" height="120">
    <XCUIElementTypeStaticText label="Order &amp; Pay" x="20" y="120" width="120" height="40"/>
  </XCUIElementTypeCell>
</XCUIElementTypeApplication>
''';
    final center = CockpitIosWebDriverAgentClient.findXmlNodeCenterForText(
      xml,
      'Order & Pay',
    );
    expect(center, (x: 80, y: 140));
  });

  test('maps arrow keys, space, backspace, delete, and forwarddelete', () {
    expect(CockpitIosWebDriverAgentClient.mapKey('up'), '\uE013');
    expect(CockpitIosWebDriverAgentClient.mapKey('down'), '\uE015');
    expect(CockpitIosWebDriverAgentClient.mapKey('left'), '\uE012');
    expect(CockpitIosWebDriverAgentClient.mapKey('right'), '\uE014');
    expect(CockpitIosWebDriverAgentClient.mapKey('space'), ' ');
    expect(CockpitIosWebDriverAgentClient.mapKey('backspace'), '\uE003');
    expect(CockpitIosWebDriverAgentClient.mapKey('delete'), '\uE003');
    expect(CockpitIosWebDriverAgentClient.mapKey('forwarddelete'), '\uE017');
  });
}
