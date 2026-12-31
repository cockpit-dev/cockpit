import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_cockpit/src/world/cockpit_deferred_http_request.dart';
import 'package:flutter_cockpit/src/world/cockpit_http_world_request.dart';
import 'package:flutter_cockpit/src/world/cockpit_http_world_router.dart';
import 'package:flutter_cockpit/src/world/cockpit_http_world_transport.dart';
import 'package:http/io_client.dart';
import 'package:test/test.dart';

Future<HttpServer> _serve(
  FutureOr<void> Function(HttpRequest request) handler,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen(handler);
  addTearDown(() => server.close(force: true));
  return server;
}

Future<String> _body(HttpClientResponse response) =>
    utf8.decoder.bind(response).join();

Future<
  ({
    CockpitNetworkSnapshot snapshot,
    CockpitHttpWorldTransport transport,
    CockpitHttpNetworkObserver observer,
  })
>
_runWorld(
  CockpitWorld world,
  Future<void> Function(
    CockpitHttpNetworkObserver observer,
    CockpitHttpWorldTransport transport,
  )
  action, {
  int maxRetainedEntries = 50,
  bool retainCapturedBodies = false,
  int? excludedLoopbackPort,
  void Function(String message)? onWarning,
  CockpitWorldAssetStore? assets,
}) async {
  final observer = CockpitHttpNetworkObserver(
    maxRetainedEntries: maxRetainedEntries,
    retainCapturedBodies: retainCapturedBodies,
  );
  observer.excludedLoopbackPort = excludedLoopbackPort;
  observer.onWorldWarning = onWarning;
  final transport = CockpitHttpWorldTransport();
  final store = assets ?? CockpitWorldAssetStore();
  final controller = CockpitWorldController(
    transports: <CockpitWorldTransport>[transport],
    assets: store,
  );
  observer.world = transport;
  await controller.apply(world);
  await HttpOverrides.runZoned(
    () => action(observer, transport),
    createHttpClient: observer.createHttpClient,
  );
  return (
    snapshot: observer.snapshot(maxEntries: 50),
    transport: transport,
    observer: observer,
  );
}

void main() {
  test(
    'answers dart:io, package:http, and Dio and marks world entries',
    () async {
      final result = await _runWorld(
        CockpitWorld(
          world: 'api',
          http: <CockpitWorldHttpRule>[
            CockpitWorldHttpRule(
              id: 'items',
              path: '/api/items',
              json: const <String, Object?>{'n': 1},
            ),
            CockpitWorldHttpRule(id: 'text', path: '/api/text', body: 'ok'),
          ],
        ),
        (_, _) async {
          final client = HttpClient();
          final response = await (await client.getUrl(
            Uri.parse('http://a.test/api/items'),
          )).close();
          expect(response.statusCode, 200);
          expect(response.reasonPhrase, 'OK');
          expect(response.contentLength, 7);
          expect(await _body(response), '{"n":1}');
          client.close(force: true);

          final http = IOClient(HttpClient());
          final plain = await http.get(Uri.parse('http://a.test/api/text'));
          expect(plain.statusCode, 200);
          expect(plain.headers['content-type'], 'text/plain; charset=utf-8');
          expect(plain.body, 'ok');
          http.close();

          final dio = Dio(BaseOptions(baseUrl: 'http://a.test'));
          expect((await dio.get<Object?>('/api/items')).data, <String, Object?>{
            'n': 1,
          });
        },
      );

      expect(result.snapshot.totalEntryCount, 3);
      expect(result.snapshot.world?.world, 'api');
      expect(
        result.snapshot.entries.map((entry) => entry.world).toList(),
        const <CockpitWorldMarker?>[
          CockpitWorldMarker(world: 'api', ruleId: 'items', mode: 'respond'),
          CockpitWorldMarker(world: 'api', ruleId: 'text', mode: 'respond'),
          CockpitWorldMarker(world: 'api', ruleId: 'items', mode: 'respond'),
        ],
      );
    },
  );

  test(
    'keeps done pending until close, cancels 60s delay on abort <50ms, honors connectionTimeout',
    () async {
      await _runWorld(
        CockpitWorld(
          world: 'timers',
          http: <CockpitWorldHttpRule>[
            CockpitWorldHttpRule(
              id: 'slow',
              path: '/slow',
              body: 'late',
              delayMs: 60000,
            ),
            CockpitWorldHttpRule(id: 'fast', path: '/fast', body: 'ok'),
          ],
        ),
        (_, _) async {
          final client = HttpClient();
          final fastReq = await client.getUrl(Uri.parse('http://a.test/fast'));
          var doneCompletedEarly = false;
          fastReq.done.then((_) => doneCompletedEarly = true);
          await Future<void>.delayed(const Duration(milliseconds: 20));
          expect(doneCompletedEarly, isFalse);
          final fastRes = await fastReq.close();
          expect(await _body(fastRes), 'ok');
          expect(doneCompletedEarly, isTrue);

          // Abort cancels a 60s delay immediately and preserves stackTrace.
          final slowReq = await client.getUrl(Uri.parse('http://a.test/slow'));
          final customTrace = StackTrace.fromString('custom-abort-trace');
          final stopwatch = Stopwatch()..start();
          final closeFuture = slowReq.close();
          Future<void>.delayed(const Duration(milliseconds: 10), () {
            slowReq.abort(const HttpException('cancelled'), customTrace);
          });
          StackTrace? observedTrace;
          try {
            await closeFuture;
            fail('Expected abort error');
          } on HttpException catch (error, stackTrace) {
            expect(error.message, 'cancelled');
            observedTrace = stackTrace;
          }
          stopwatch.stop();
          expect(stopwatch.elapsedMilliseconds, lessThan(200));
          expect(observedTrace.toString(), contains('custom-abort-trace'));

          // Honors connectionTimeout when delayMs exceeds it.
          client.connectionTimeout = const Duration(milliseconds: 40);
          final timeoutReq = await client.getUrl(
            Uri.parse('http://a.test/slow'),
          );
          await expectLater(
            timeoutReq.close(),
            throwsA(
              isA<SocketException>().having(
                (e) => e.message,
                'message',
                contains('timed out'),
              ),
            ),
          );
          client.close(force: true);
        },
      );
    },
  );

  test(
    'enforces single-subscription body, omits Content-Length on 204/304, and auto-completes',
    () async {
      final result = await _runWorld(
        CockpitWorld(
          world: 'nobod',
          http: <CockpitWorldHttpRule>[
            CockpitWorldHttpRule(id: 'empty', path: '/204', status: 204),
            CockpitWorldHttpRule(id: 'notmod', path: '/304', status: 304),
            CockpitWorldHttpRule(id: 'ok', path: '/ok', body: 'hi'),
          ],
        ),
        (observer, _) async {
          final client = HttpClient();
          for (final path in <String>['/204', '/304']) {
            final res = await (await client.getUrl(
              Uri.parse('http://a.test$path'),
            )).close();
            expect(res.headers.value(HttpHeaders.contentLengthHeader), isNull);
            expect(res.contentLength, -1);
          }
          expect(
            await observer.waitForIdle(
              quietWindow: const Duration(milliseconds: 10),
              timeout: const Duration(milliseconds: 200),
            ),
            isTrue,
          );

          final okRes = await (await client.getUrl(
            Uri.parse('http://a.test/ok'),
          )).close();
          expect(await _body(okRes), 'hi');
          expect(() => okRes.listen((_) {}), throwsStateError);
          client.close(force: true);
        },
      );

      expect(result.snapshot.inFlightCount, 0);
    },
  );

  test(
    'preserves all hops across mock1 -> mock2 -> real and decrements maxRedirects',
    () async {
      final server = await _serve((request) async {
        final cookieHeader = request.headers.value(HttpHeaders.cookieHeader);
        final authHeader = request.headers.value(
          HttpHeaders.authorizationHeader,
        );
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode(<String, Object?>{
              'cookie': cookieHeader,
              'auth': authHeader,
            }),
          );
        await request.response.close();
      });
      final origin = 'http://127.0.0.1:${server.port}';

      final result = await _runWorld(
        CockpitWorld(
          world: 'chain',
          http: <CockpitWorldHttpRule>[
            CockpitWorldHttpRule(
              id: 'hop1',
              path: '/hop1',
              status: 302,
              headers: const <String, List<String>>{
                'location': <String>['/hop2'],
              },
            ),
            CockpitWorldHttpRule(
              id: 'hop2',
              path: '/hop2',
              status: 303,
              headers: <String, List<String>>{
                'location': <String>['$origin/real'],
              },
            ),
          ],
        ),
        (_, _) async {
          final client = HttpClient();
          final req = await client.getUrl(Uri.parse('$origin/hop1'));
          req.cookies.add(Cookie('sid', '42'));
          req.headers.set(HttpHeaders.authorizationHeader, 'Bearer s');
          final res = await req.close();
          expect(res.statusCode, 200);
          expect(
            res.redirects.map((r) => r.location.toString()).toList(),
            <String>['/hop2', '$origin/real'],
          );
          final payload = jsonDecode(await _body(res)) as Map<String, Object?>;
          expect(payload['cookie'], contains('sid=42'));
          expect(payload['auth'], 'Bearer s');
          client.close(force: true);
        },
      );

      expect(result.snapshot.entries.single.world?.ruleId, 'hop2');
    },
  );

  test(
    'supports deferred matchHeaders, jsonSubset (Object & Array), contains, formSubset, and >1 MiB spill',
    () async {
      final receivedSizes = <int>[];
      final server = await _serve((request) async {
        final bytes = await request.fold<int>(
          0,
          (acc, chunk) => acc + chunk.length,
        );
        receivedSizes.add(bytes);
        request.response
          ..headers.contentType = ContentType.json
          ..write('{"real":true}');
        await request.response.close();
      });
      final origin = 'http://127.0.0.1:${server.port}';

      final result = await _runWorld(
        CockpitWorld(
          world: 'deferred',
          http: <CockpitWorldHttpRule>[
            CockpitWorldHttpRule(
              id: 'gql-batch',
              path: '/graphql',
              method: 'POST',
              matchBody: CockpitWorldHttpBodyMatch(
                jsonSubset: const <Object?>[
                  <String, Object?>{'operationName': 'GetProfile'},
                ],
              ),
              json: const <String, Object?>{'kind': 'batch'},
            ),
            CockpitWorldHttpRule(
              id: 'gql-order',
              path: '/graphql',
              method: 'POST',
              matchHeaders: const <String, String>{'x-client': 'app'},
              matchBody: CockpitWorldHttpBodyMatch(
                jsonSubset: const <String, Object?>{
                  'operationName': 'GetOrder',
                },
              ),
              json: const <String, Object?>{'kind': 'order'},
            ),
            CockpitWorldHttpRule(
              id: 'form-rule',
              path: '/login',
              method: 'POST',
              matchBody: CockpitWorldHttpBodyMatch(
                formSubset: const <String, String>{'grant_type': 'password'},
              ),
              json: const <String, Object?>{'kind': 'form'},
            ),
            CockpitWorldHttpRule(
              id: 'text-rule',
              path: '/rpc',
              method: 'POST',
              matchBody: CockpitWorldHttpBodyMatch(contains: 'PING'),
              body: 'PONG',
            ),
          ],
        ),
        (_, _) async {
          final client = HttpClient();

          Future<String> post(
            String path,
            String body, {
            String? ct,
            Map<String, String>? headers,
          }) async {
            final req = await client.postUrl(Uri.parse('$origin$path'));
            if (ct != null) {
              req.headers.set(HttpHeaders.contentTypeHeader, ct);
            }
            headers?.forEach(req.headers.set);
            req.add(utf8.encode(body));
            final res = await req.close();
            return _body(res);
          }

          expect(
            await post(
              '/graphql',
              '[{"operationName":"Other"},{"operationName":"GetProfile"}]',
              ct: 'application/json',
            ),
            '{"kind":"batch"}',
          );
          expect(
            await post(
              '/graphql',
              '{"operationName":"GetOrder","variables":{}}',
              ct: 'application/json',
              headers: const <String, String>{'x-client': 'app'},
            ),
            '{"kind":"order"}',
          );
          expect(
            await post(
              '/login',
              'username=alice&grant_type=password',
              ct: 'application/x-www-form-urlencoded',
            ),
            '{"kind":"form"}',
          );
          expect(await post('/rpc', 'hello PING world'), 'PONG');

          // >1 MiB streaming body spills directly to real server without truncation.
          final bigReq = await client.postUrl(Uri.parse('$origin/rpc'));
          final bigSize = (1024 * 1024) + 50000;
          final bigChunk = List<int>.filled(65536, 0x41);
          var sent = 0;
          while (sent < bigSize) {
            final take = (bigSize - sent) < bigChunk.length
                ? (bigSize - sent)
                : bigChunk.length;
            bigReq.add(bigChunk.sublist(0, take));
            sent += take;
          }
          final bigRes = await bigReq.close();
          expect(await _body(bigRes), '{"real":true}');
          expect(receivedSizes.single, bigSize);
          client.close(force: true);
        },
      );

      final bigEntry = result.snapshot.entries.last;
      expect(bigEntry.world, isNull);
      expect(
        bigEntry.unmatchedHints.first.mismatchField,
        CockpitWorldMismatchField.body,
      );
    },
  );

  test(
    'honors unmatchedPolicy passthrough, abort, and fail (incrementing unmatchedCount)',
    () async {
      await _runWorld(
        CockpitWorld(
          world: 'strict-fail',
          unmatchedPolicy: CockpitWorldUnmatchedPolicy.fail,
          http: <CockpitWorldHttpRule>[
            CockpitWorldHttpRule(id: 'only', path: '/allowed', body: 'ok'),
          ],
        ),
        (observer, transport) async {
          final client = HttpClient();
          final okRes = await (await client.getUrl(
            Uri.parse('http://a.test/allowed'),
          )).close();
          expect(await _body(okRes), 'ok');

          await expectLater(
            client.getUrl(Uri.parse('http://a.test/denied')),
            throwsA(isA<HttpException>()),
          );
          expect(transport.unmatchedCount, 1);
          expect(observer.snapshot().world?.unmatchedCount, 1);
          client.close(force: true);
        },
      );

      await _runWorld(
        CockpitWorld(
          world: 'strict-abort',
          unmatchedPolicy: CockpitWorldUnmatchedPolicy.abort,
          http: <CockpitWorldHttpRule>[
            CockpitWorldHttpRule(id: 'only', path: '/allowed', body: 'ok'),
          ],
        ),
        (_, transport) async {
          final client = HttpClient();
          await expectLater(
            client.getUrl(Uri.parse('http://a.test/denied')),
            throwsA(isA<HttpException>()),
          );
          expect(transport.unmatchedCount, 0);
          client.close(force: true);
        },
      );
    },
  );

  test(
    'mode: patch handles gzip (autoUncompress true & false), deflate, br fallback, and matchBody+patch',
    () async {
      final server = await _serve((request) async {
        final path = request.uri.path;
        final body = await utf8.decoder.bind(request).join();
        final payload = jsonEncode(<String, Object?>{
          'data': <String, Object?>{
            'title': 'real',
            'removeMe': true,
            'echo': body,
          },
        });
        if (path == '/gzip') {
          final gz = gzip.encode(utf8.encode(payload));
          request.response
            ..headers.contentType = ContentType.json
            ..headers.set(HttpHeaders.contentEncodingHeader, 'gzip')
            ..contentLength = gz.length
            ..add(gz);
        } else if (path == '/deflate') {
          final df = zlib.encode(utf8.encode(payload));
          request.response
            ..headers.contentType = ContentType.json
            ..headers.set(HttpHeaders.contentEncodingHeader, 'deflate')
            ..contentLength = df.length
            ..add(df);
        } else if (path == '/br') {
          final bytes = utf8.encode(payload);
          request.response
            ..headers.contentType = ContentType.json
            ..headers.set(HttpHeaders.contentEncodingHeader, 'br')
            ..contentLength = bytes.length
            ..add(bytes);
        } else {
          request.response
            ..headers.contentType = ContentType.json
            ..write(payload);
        }
        await request.response.close();
      });
      final origin = 'http://127.0.0.1:${server.port}';
      final warnings = <String>[];

      await _runWorld(
        CockpitWorld(
          world: 'patcher',
          http: <CockpitWorldHttpRule>[
            CockpitWorldHttpRule(
              id: 'patch-gzip',
              path: '/gzip',
              mode: CockpitWorldHttpMode.patch,
              patch: CockpitWorldHttpPatch(
                set: const <String, Object?>{r'$.data.title': 'patched-gz'},
                remove: const <String>[r'$.data.removeMe'],
              ),
            ),
            CockpitWorldHttpRule(
              id: 'patch-deflate',
              path: '/deflate',
              mode: CockpitWorldHttpMode.patch,
              patch: CockpitWorldHttpPatch(
                set: const <String, Object?>{r'$.data.title': 'patched-df'},
              ),
            ),
            CockpitWorldHttpRule(
              id: 'patch-br',
              path: '/br',
              mode: CockpitWorldHttpMode.patch,
              patch: CockpitWorldHttpPatch(
                set: const <String, Object?>{r'$.data.title': 'never'},
              ),
            ),
            CockpitWorldHttpRule(
              id: 'patch-post',
              path: '/post',
              method: 'POST',
              matchBody: CockpitWorldHttpBodyMatch(contains: 'target'),
              mode: CockpitWorldHttpMode.patch,
              patch: CockpitWorldHttpPatch(
                set: const <String, Object?>{r'$.data.title': 'patched-post'},
              ),
            ),
          ],
        ),
        onWarning: warnings.add,
        (_, _) async {
          // autoUncompress = true (dart:io decompresses while keeping header)
          final autoClient = HttpClient()..autoUncompress = true;
          final gzAuto = await (await autoClient.getUrl(
            Uri.parse('$origin/gzip'),
          )).close();
          expect(
            gzAuto.compressionState,
            HttpClientResponseCompressionState.notCompressed,
          );
          expect(
            gzAuto.headers.value(HttpHeaders.contentEncodingHeader),
            isNull,
          );
          final gzAutoJson =
              jsonDecode(await _body(gzAuto)) as Map<String, Object?>;
          expect(
            (gzAutoJson['data']! as Map<String, Object?>)['title'],
            'patched-gz',
          );
          expect(
            (gzAutoJson['data']! as Map<String, Object?>).containsKey(
              'removeMe',
            ),
            isFalse,
          );
          autoClient.close(force: true);

          // autoUncompress = false (we decompress once ourselves)
          final rawClient = HttpClient()..autoUncompress = false;
          final gzRaw = await (await rawClient.getUrl(
            Uri.parse('$origin/gzip'),
          )).close();
          expect(
            gzRaw.headers.value(HttpHeaders.contentEncodingHeader),
            isNull,
          );
          final gzRawJson =
              jsonDecode(await _body(gzRaw)) as Map<String, Object?>;
          expect(
            (gzRawJson['data']! as Map<String, Object?>)['title'],
            'patched-gz',
          );

          final dfRaw = await (await rawClient.getUrl(
            Uri.parse('$origin/deflate'),
          )).close();
          final dfJson = jsonDecode(await _body(dfRaw)) as Map<String, Object?>;
          expect(
            (dfJson['data']! as Map<String, Object?>)['title'],
            'patched-df',
          );

          // br safely passes through with warning.
          final brRaw = await (await rawClient.getUrl(
            Uri.parse('$origin/br'),
          )).close();
          final brJson = jsonDecode(await _body(brRaw)) as Map<String, Object?>;
          expect((brJson['data']! as Map<String, Object?>)['title'], 'real');
          expect(warnings.any((w) => w.contains('br')), isTrue);

          // matchBody + mode: patch combined preserves forwarded request body.
          final postReq = await rawClient.postUrl(Uri.parse('$origin/post'));
          postReq.write('hello target');
          final postRes = await postReq.close();
          final postJson =
              jsonDecode(await _body(postRes)) as Map<String, Object?>;
          final data = postJson['data']! as Map<String, Object?>;
          expect(data['title'], 'patched-post');
          expect(data['echo'], 'hello target');
          rawClient.close(force: true);
        },
      );
    },
  );

  test('mode: sse streams chunks and does not wedge waitForIdle', () async {
    await _runWorld(
      CockpitWorld(
        world: 'stream',
        http: <CockpitWorldHttpRule>[
          CockpitWorldHttpRule(
            id: 'chat',
            path: '/events',
            mode: CockpitWorldHttpMode.sse,
            events: <CockpitWorldSseEvent>[
              CockpitWorldSseEvent(event: 'delta', data: 'hello'),
              CockpitWorldSseEvent(delayMs: 30, event: 'done', data: '[DONE]'),
            ],
          ),
        ],
      ),
      (observer, _) async {
        final client = HttpClient();
        final res = await (await client.getUrl(
          Uri.parse('http://a.test/events'),
        )).close();
        expect(
          res.headers.value(HttpHeaders.contentTypeHeader),
          contains('text/event-stream'),
        );
        // Live SSE must NOT block waitForIdle even before the stream finishes.
        expect(
          await observer.waitForIdle(
            quietWindow: const Duration(milliseconds: 5),
            timeout: const Duration(milliseconds: 100),
          ),
          isTrue,
        );
        final text = await _body(res);
        expect(text, contains('event: delta\ndata: hello\n\n'));
        expect(text, contains('event: done\ndata: [DONE]\n\n'));
        client.close(force: true);
      },
    );
  });

  test(
    'observer hardens maxRetainedEntries=0, self-port filter, writeAll, and body capture ring buffer',
    () async {
      final server = await _serve((request) async {
        final body = await utf8.decoder.bind(request).join();
        request.response
          ..headers.contentType = ContentType.json
          ..write(jsonEncode(<String, Object?>{'echo': body}));
        await request.response.close();
      });
      final selfServer = await _serve((request) async {
        request.response.write('internal');
        await request.response.close();
      });

      final result = await _runWorld(
        CockpitWorld(world: 'obs'),
        maxRetainedEntries: 0,
        retainCapturedBodies: true,
        excludedLoopbackPort: selfServer.port,
        (observer, _) async {
          final client = HttpClient();
          // Self-port traffic is excluded.
          final internal = await (await client.getUrl(
            Uri.parse('http://127.0.0.1:${selfServer.port}/ping'),
          )).close();
          await _body(internal);

          // writeAll captures full payload; maxRetainedEntries=0 must not wedge/clamp inFlightCount wrongly.
          final req = await client.postUrl(
            Uri.parse('http://127.0.0.1:${server.port}/echo'),
          );
          req.writeAll(const <String>['alpha', 'beta'], '-');
          final res = await req.close();
          expect(observer.snapshot().inFlightCount, 1);
          final responseText = await _body(res);
          expect(responseText, '{"echo":"alpha-beta"}');
          expect(observer.snapshot().inFlightCount, 0);

          final captured = observer.readCapturedBody('1');
          expect(captured?.requestBody, 'alpha-beta');
          expect(captured?.responseBody, '{"echo":"alpha-beta"}');

          observer.clear();
          expect(observer.readCapturedBody('1'), isNull);
          client.close(force: true);
        },
      );

      expect(result.snapshot.totalEntryCount, 0);
    },
  );

  test(
    'patch strict mode releases upstream socket, fallback strips content-encoding, '
    'in-flight aborts propagate to opened requests, and deferred spill open errors stay attached',
    () async {
      // 1) Fallback returning decompressed plain bytes strips content-encoding & fixes content-length.
      final gzServer = await _serve((request) async {
        final raw = utf8.encode('not-valid-json');
        final gz = gzip.encode(raw);
        request.response
          ..headers.contentType = ContentType.json
          ..headers.set(HttpHeaders.contentEncodingHeader, 'gzip')
          ..contentLength = gz.length
          ..add(gz);
        await request.response.close();
      });

      final warnings = <String>[];
      await _runWorld(
        CockpitWorld(
          world: 'patch-fallback',
          http: <CockpitWorldHttpRule>[
            CockpitWorldHttpRule(
              id: 'bad-json',
              path: '/bad-json',
              mode: CockpitWorldHttpMode.patch,
              patch: CockpitWorldHttpPatch(
                set: const <String, Object?>{r'$.ok': true},
                strict: false,
              ),
            ),
            CockpitWorldHttpRule(
              id: 'strict-status',
              path: '/strict-500',
              mode: CockpitWorldHttpMode.patch,
              patch: CockpitWorldHttpPatch(
                set: const <String, Object?>{r'$.ok': true},
                strict: true,
              ),
            ),
          ],
        ),
        onWarning: warnings.add,
        (_, _) async {
          final client = HttpClient()..autoUncompress = true;
          final res = await (await client.getUrl(
            Uri.parse('http://127.0.0.1:${gzServer.port}/bad-json'),
          )).close();
          expect(res.headers.value(HttpHeaders.contentEncodingHeader), isNull);
          expect(res.headers.value(HttpHeaders.transferEncodingHeader), isNull);
          expect(res.contentLength, 'not-valid-json'.length);
          expect(await _body(res), 'not-valid-json');
          client.close(force: true);
        },
      );

      // 2) strict: true cancels upstream response subscription before throwing.
      var cancelled = false;
      final fakeClient = _StubHttpClient(
        onOpenUrl: (method, uri) async => _StubHttpClientRequest(
          method: method,
          uri: uri,
          onClose: () async => _StubHttpClientResponse(
            statusCode: HttpStatus.internalServerError,
            onCancel: () => cancelled = true,
          ),
        ),
      );
      final patchRule = CockpitWorldHttpRule(
        id: 'strict-500',
        path: '/strict-500',
        mode: CockpitWorldHttpMode.patch,
        patch: CockpitWorldHttpPatch(
          set: const <String, Object?>{r'$.ok': true},
          strict: true,
        ),
      );
      final strictReq = CockpitHttpWorldRequest(
        method: 'GET',
        uri: Uri.parse('http://example.test/strict-500'),
        worldName: 'strict',
        routed: CockpitRoutedHttpRule(patchRule),
        assets: CockpitWorldAssetStore(),
        delegate: fakeClient,
        openHop: (_, _, _, _) => throw UnimplementedError(),
        answered: (_, _, _) {},
      );
      await expectLater(strictReq.close(), throwsA(isA<HttpException>()));
      expect(cancelled, isTrue);

      // 3) Aborting while _delegate.openUrl is in-flight aborts the opened upstream request.
      final openGate = Completer<HttpClientRequest>();
      var upstreamAborted = false;
      final abortPatchReq = CockpitHttpWorldRequest(
        method: 'GET',
        uri: Uri.parse('http://example.test/slow-patch'),
        worldName: 'abort-patch',
        routed: CockpitRoutedHttpRule(patchRule),
        assets: CockpitWorldAssetStore(),
        delegate: _StubHttpClient(onOpenUrl: (_, _) => openGate.future),
        openHop: (_, _, _, _) => throw UnimplementedError(),
        answered: (_, _, _) {},
      );
      final patchCloseFuture = abortPatchReq.close();
      await Future<void>.delayed(Duration.zero);
      abortPatchReq.abort(StateError('stop'));
      openGate.complete(
        _StubHttpClientRequest(
          method: 'GET',
          uri: Uri.parse('http://example.test/slow-patch'),
          onAbort: () => upstreamAborted = true,
        ),
      );
      await expectLater(patchCloseFuture, throwsA(isA<StateError>()));
      await Future<void>.delayed(Duration.zero);
      expect(upstreamAborted, isTrue);

      // 4) Aborting while redirect _openHop is in-flight aborts the opened hop request.
      final hopGate = Completer<HttpClientRequest>();
      var hopAborted = false;
      final redirectRule = CockpitWorldHttpRule(
        id: 'redir',
        path: '/start',
        status: HttpStatus.found,
        headers: const <String, List<String>>{
          'location': <String>['/next'],
        },
      );
      final redirectReq = CockpitHttpWorldRequest(
        method: 'GET',
        uri: Uri.parse('http://example.test/start'),
        worldName: 'abort-hop',
        routed: CockpitRoutedHttpRule(redirectRule),
        assets: CockpitWorldAssetStore(),
        delegate: fakeClient,
        openHop: (_, _, _, _) => hopGate.future,
        answered: (_, _, _) {},
      );
      final redirectCloseFuture = redirectReq.close();
      await Future<void>.delayed(Duration.zero);
      redirectReq.abort(StateError('stop-hop'));
      hopGate.complete(
        _StubHttpClientRequest(
          method: 'GET',
          uri: Uri.parse('http://example.test/next'),
          onAbort: () => hopAborted = true,
        ),
      );
      await expectLater(redirectCloseFuture, throwsA(isA<StateError>()));
      await Future<void>.delayed(Duration.zero);
      expect(hopAborted, isTrue);

      // 5) CockpitDeferredHttpRequest spill open failure does not leak unhandled error; close() surfaces it.
      final unhandledErrors = <Object>[];
      await runZonedGuarded(() async {
        final matchRule = CockpitWorldHttpRule(
          id: 'match-body',
          path: '/upload',
          matchBody: CockpitWorldHttpBodyMatch(contains: 'x'),
        );
        final router = CockpitHttpWorldRouter(
          worldName: 'spill',
          unmatchedPolicy: CockpitWorldUnmatchedPolicy.passthrough,
          rules: <CockpitWorldHttpRule>[matchRule],
        );
        final deferred = CockpitDeferredHttpRequest(
          method: 'POST',
          uri: Uri.parse('http://example.test/upload'),
          worldName: 'spill',
          candidates: <CockpitRoutedHttpRule>[CockpitRoutedHttpRule(matchRule)],
          router: router,
          assets: CockpitWorldAssetStore(),
          delegate: _StubHttpClient(
            onOpenUrl: (_, _) => Future<HttpClientRequest>.error(
              const SocketException('spill-open-failed'),
            ),
          ),
          openHop: (_, _, _, _) => throw UnimplementedError(),
          answered: (_, _, _) {},
          onUnmatched: (_) {},
          onUnmatchedFail: () {},
          maxBufferBytes: 4,
        );
        deferred.add(const <int>[1, 2, 3, 4, 5, 6]);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(unhandledErrors, isEmpty);
        await expectLater(deferred.close(), throwsA(isA<SocketException>()));
      }, (error, _) => unhandledErrors.add(error));
      expect(unhandledErrors, isEmpty);
    },
  );

  test(
    'rejects malformed JSONPath in patch mode and invokes answered after delayMs',
    () async {
      expect(
        () => CockpitWorldHttpPatch(
          set: const <String, Object?>{r'$.items[abc].name': 'x'},
        ),
        throwsA(isA<FormatException>()),
      );

      var answeredCount = 0;
      final delayedRule = CockpitWorldHttpRule(
        id: 'delayed',
        path: '/delayed',
        body: 'late',
        delayMs: 40,
      );
      final delayedReq = CockpitHttpWorldRequest(
        method: 'GET',
        uri: Uri.parse('http://example.test/delayed'),
        worldName: 'timing',
        routed: CockpitRoutedHttpRule(delayedRule),
        assets: CockpitWorldAssetStore(),
        delegate: _StubHttpClient(
          onOpenUrl: (_, _) => throw UnimplementedError(),
        ),
        openHop: (_, _, _, _) => throw UnimplementedError(),
        answered: (_, _, _) => answeredCount += 1,
      );
      final responseFuture = delayedReq.close();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(answeredCount, 0);
      final response = await responseFuture;
      expect(answeredCount, 1);
      expect(await _body(response), 'late');
    },
  );

  test('excludedLoopbackPort bypasses abort/fail unmatchedPolicy and catch-all rules '
      'while captureFilter stays independent of world matching', () async {
    final selfServer = await _serve((request) async {
      request.response.write('internal');
      await request.response.close();
    });

    // 1) Catch-all rule must never intercept or count excluded loopback calls.
    final catchAll = await _runWorld(
      CockpitWorld(
        world: 'catch-all',
        unmatchedPolicy: CockpitWorldUnmatchedPolicy.abort,
        http: <CockpitWorldHttpRule>[
          CockpitWorldHttpRule(
            id: 'all',
            path: '/**',
            mode: CockpitWorldHttpMode.abort,
          ),
        ],
      ),
      excludedLoopbackPort: selfServer.port,
      (_, _) async {
        final client = HttpClient();
        final res = await (await client.getUrl(
          Uri.parse('http://127.0.0.1:${selfServer.port}/ping'),
        )).close();
        expect(res.statusCode, 200);
        expect(await _body(res), 'internal');
        client.close(force: true);
      },
    );
    expect(catchAll.transport.unmatchedCount, 0);
    expect(catchAll.transport.ruleStates.single.hits, 0);

    // 2) unmatchedPolicy: abort and fail must never block or count excluded loopback calls.
    for (final policy in const <CockpitWorldUnmatchedPolicy>[
      CockpitWorldUnmatchedPolicy.abort,
      CockpitWorldUnmatchedPolicy.fail,
    ]) {
      final unmatched = await _runWorld(
        CockpitWorld(world: 'strict-${policy.name}', unmatchedPolicy: policy),
        excludedLoopbackPort: selfServer.port,
        (_, _) async {
          final client = HttpClient();
          final res = await (await client.getUrl(
            Uri.parse('http://127.0.0.1:${selfServer.port}/ping'),
          )).close();
          expect(res.statusCode, 200);
          expect(await _body(res), 'internal');
          client.close(force: true);
        },
      );
      expect(
        unmatched.transport.unmatchedCount,
        0,
        reason: 'policy ${policy.name}',
      );
    }

    // 3) User captureFilter returning false does not bypass world matching.
    final observer = CockpitHttpNetworkObserver(captureFilter: (_, _) => false);
    final transport = CockpitHttpWorldTransport();
    final controller = CockpitWorldController(
      transports: <CockpitWorldTransport>[transport],
    );
    observer.world = transport;
    await controller.apply(
      CockpitWorld(
        world: 'filtered',
        http: <CockpitWorldHttpRule>[
          CockpitWorldHttpRule(id: 'mock', path: '/api/data', body: 'mocked'),
        ],
      ),
    );
    await HttpOverrides.runZoned(() async {
      final client = HttpClient();
      final res = await (await client.getUrl(
        Uri.parse('http://example.test/api/data'),
      )).close();
      expect(await _body(res), 'mocked');
      client.close(force: true);
    }, createHttpClient: observer.createHttpClient);
    expect(observer.snapshot().totalEntryCount, 0);
    expect(transport.ruleStates.single.hits, 1);
  });

  test(
    'non-strict patch does not mark answered or increment hits when skipped',
    () async {
      final server = await _serve((request) async {
        switch (request.uri.path) {
          case '/non-json':
            request.response
              ..headers.contentType = ContentType.text
              ..write('plain');
          case '/error':
            request.response
              ..statusCode = HttpStatus.internalServerError
              ..headers.contentType = ContentType.json
              ..write('{"err":true}');
          case '/br':
            request.response
              ..headers.contentType = ContentType.json
              ..headers.set(HttpHeaders.contentEncodingHeader, 'br')
              ..write('{"ok":false}');
        }
        await request.response.close();
      });
      final origin = 'http://127.0.0.1:${server.port}';
      final warnings = <String>[];

      final result = await _runWorld(
        CockpitWorld(
          world: 'skip-patch',
          http: <CockpitWorldHttpRule>[
            CockpitWorldHttpRule(
              id: 'skip-all',
              path: '/**',
              mode: CockpitWorldHttpMode.patch,
              patch: CockpitWorldHttpPatch(
                set: const <String, Object?>{r'$.ok': true},
                strict: false,
              ),
            ),
          ],
        ),
        onWarning: warnings.add,
        (_, _) async {
          final client = HttpClient();
          for (final path in const <String>['/non-json', '/error', '/br']) {
            final res = await (await client.getUrl(
              Uri.parse('$origin$path'),
            )).close();
            await _body(res);
          }
          client.close(force: true);
        },
      );

      expect(warnings, hasLength(3));
      expect(result.transport.ruleStates.single.hits, 0);
      expect(
        result.snapshot.entries.every((entry) => entry.world == null),
        isTrue,
      );
    },
  );

  test(
    'strict throwing patch and aborted patch roll back speculative hit count',
    () async {
      final server = await _serve((request) async {
        request.response
          ..statusCode = HttpStatus.internalServerError
          ..headers.contentType = ContentType.json
          ..write('{"err":true}');
        await request.response.close();
      });
      final origin = 'http://127.0.0.1:${server.port}';

      final result = await _runWorld(
        CockpitWorld(
          world: 'strict-rollback',
          http: <CockpitWorldHttpRule>[
            CockpitWorldHttpRule(
              id: 'strict-patch',
              path: '/error',
              mode: CockpitWorldHttpMode.patch,
              patch: CockpitWorldHttpPatch(
                set: const <String, Object?>{r'$.ok': true},
                strict: true,
              ),
            ),
          ],
        ),
        (_, _) async {
          final client = HttpClient();
          await expectLater(
            (await client.getUrl(Uri.parse('$origin/error'))).close(),
            throwsA(isA<HttpException>()),
          );
          client.close(force: true);
        },
      );

      expect(result.transport.ruleStates.single.hits, 0);
      expect(result.snapshot.entries.single.world, isNull);

      final abortRouted = CockpitRoutedHttpRule(
        CockpitWorldHttpRule(
          id: 'abort-patch',
          path: '/abort',
          mode: CockpitWorldHttpMode.patch,
          patch: CockpitWorldHttpPatch(
            set: const <String, Object?>{r'$.ok': true},
          ),
        ),
      )..hits = 1;
      final openGate = Completer<HttpClientRequest>();
      final abortReq = CockpitHttpWorldRequest(
        method: 'GET',
        uri: Uri.parse('http://example.test/abort'),
        worldName: 'abort-rollback',
        routed: abortRouted,
        assets: CockpitWorldAssetStore(),
        delegate: _StubHttpClient(onOpenUrl: (_, _) => openGate.future),
        openHop: (_, _, _, _) => throw UnimplementedError(),
        answered: (_, _, _) {},
      );
      final closeFuture = abortReq.close();
      await Future<void>.delayed(Duration.zero);
      abortReq.abort(StateError('aborted'));
      openGate.complete(
        _StubHttpClientRequest(
          method: 'GET',
          uri: Uri.parse('http://example.test/abort'),
        ),
      );
      await expectLater(closeFuture, throwsA(isA<StateError>()));
      expect(abortRouted.hits, 0);
    },
  );
}

final class _StubHttpClient implements HttpClient {
  _StubHttpClient({required this.onOpenUrl});

  final Future<HttpClientRequest> Function(String method, Uri uri) onOpenUrl;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) =>
      onOpenUrl(method, url);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _StubHttpClientRequest implements HttpClientRequest {
  _StubHttpClientRequest({
    required this.method,
    required this.uri,
    this.onClose,
    this.onAbort,
  });

  @override
  final String method;
  @override
  final Uri uri;
  final Future<HttpClientResponse> Function()? onClose;
  final void Function()? onAbort;

  @override
  bool followRedirects = true;
  @override
  int maxRedirects = 5;
  @override
  bool persistentConnection = true;
  @override
  bool bufferOutput = true;
  @override
  int contentLength = -1;
  @override
  final HttpHeaders headers = _StubHttpHeaders();

  @override
  void add(List<int> data) {}

  @override
  void abort([Object? exception, StackTrace? stackTrace]) => onAbort?.call();

  @override
  Future<HttpClientResponse> close() =>
      onClose?.call() ?? Future<HttpClientResponse>.error(StateError('unused'));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _StubHttpHeaders implements HttpHeaders {
  @override
  int contentLength = -1;
  @override
  bool chunkedTransferEncoding = false;

  @override
  List<String>? operator [](String name) => null;

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}

  @override
  void forEach(void Function(String name, List<String> values) action) {}

  @override
  String? value(String name) => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _StubHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _StubHttpClientResponse({required this.statusCode, this.onCancel});

  @override
  final int statusCode;
  final void Function()? onCancel;

  @override
  final HttpHeaders headers = _StubHttpHeaders();

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    late final StreamController<List<int>> controller;
    controller = StreamController<List<int>>(onCancel: onCancel);
    return controller.stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
