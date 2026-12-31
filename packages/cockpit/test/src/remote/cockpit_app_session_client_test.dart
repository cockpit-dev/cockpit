import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/application/cockpit_app_handle.dart';
import 'package:cockpit/src/application/cockpit_application_service_exception.dart';
import 'package:cockpit/src/remote/cockpit_app_session_client.dart';
import 'package:cockpit/src/remote/cockpit_remote_session_client.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:test/test.dart';

void main() {
  test(
    'forwards auth token and JSON Content-Type for app bridge operations',
    () async {
      final seenRequests =
          <
            ({String method, String path, String? token, String? contentType})
          >[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        final token = request.headers.value('x-cockpit-token');
        final contentType = request.headers.contentType?.toString();
        seenRequests.add((
          method: request.method,
          path: request.uri.path,
          token: token,
          contentType: contentType,
        ));
        request.response.headers.contentType = ContentType.json;
        if (token != 'secret-token') {
          request.response.statusCode = HttpStatus.unauthorized;
          request.response.write('{"error":"unauthorized","message":"denied"}');
          await request.response.close();
          return;
        }
        if (request.method == 'POST' &&
            contentType != 'application/json; charset=utf-8') {
          request.response.statusCode = HttpStatus.unsupportedMediaType;
          request.response.write(
            '{"error":"unsupportedMediaType","message":"bad content type"}',
          );
          await request.response.close();
          return;
        }
        switch ((request.method, request.uri.path)) {
          case ('GET', '/ping'):
            request.response.write('{"ok":true}');
          case ('GET', '/ready'):
            request.response.write('{"ok":true,"ready":true}');
          case ('POST', '/world/apply'):
          case ('POST', '/world/clear'):
            await utf8.decoder.bind(request).join();
            request.response.write(
              jsonEncode(
                const CockpitWorldResult(
                  changed: true,
                  state: CockpitWorldState.inactive,
                ).toJson(),
              ),
            );
          case ('GET', '/snapshot'):
            request.response.write(
              jsonEncode(CockpitSnapshot(routeName: '/home').toJson()),
            );
          default:
            request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });

      final app = CockpitAppHandle(
        appId: 'app-1',
        mode: CockpitAppMode.development,
        platform: 'macos',
        deviceId: 'macos',
        projectDir: '/tmp/project',
        target: 'lib/main.dart',
        baseUrl: 'http://127.0.0.1:${server.port}',
        launchedAt: DateTime.utc(2026, 12, 30),
      );
      final client = CockpitAppSessionClient(
        baseUri: app.baseUri,
        authToken: 'secret-token',
      );

      expect(await client.ping(), isTrue);
      expect(await client.ready(), isTrue);
      expect((await client.readSnapshot()).routeName, '/home');
      expect(
        (await client.applyWorld(
          CockpitWorld.fromJson(const <String, Object?>{
            'schemaVersion': cockpitWorldSchemaVersion,
            'world': 'offline',
          }),
        )).changed,
        isTrue,
      );
      expect((await client.clearWorld()).changed, isTrue);

      for (final req in seenRequests) {
        expect(req.token, 'secret-token');
        if (req.method == 'POST') {
          expect(req.contentType, 'application/json; charset=utf-8');
        }
      }
    },
  );

  test(
    'rejects cockpit-system targets with unsupportedCapability without opening HTTP',
    () async {
      var factoryCalls = 0;
      final client = CockpitAppSessionClient(
        baseUri: Uri.parse('cockpit-system:///device-target'),
        authToken: '',
        httpClientFactory: () {
          factoryCalls += 1;
          return HttpClient();
        },
      );

      for (final invocation in <Future<Object?> Function()>[
        client.ping,
        client.ready,
        client.readStatus,
        client.clearWorld,
        client.waitForUiIdle,
      ]) {
        await expectLater(
          invocation(),
          throwsA(
            isA<CockpitApplicationServiceException>()
                .having((error) => error.code, 'code', 'unsupportedCapability')
                .having(
                  (error) => error.details['scheme'],
                  'scheme',
                  'cockpit-system',
                ),
          ),
        );
      }
      expect(factoryCalls, 0);
    },
  );

  test(
    'serializes concurrent operations and aborts both in-flight and queued calls',
    () async {
      final started = Completer<void>();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var requestCount = 0;
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        requestCount += 1;
        if (!started.isCompleted) {
          started.complete();
        }
        // Hold the socket open until the client aborts.
        await Future<void>.delayed(const Duration(seconds: 5));
        try {
          request.response.headers.contentType = ContentType.json;
          request.response.write('{"ok":true}');
          await request.response.close();
        } on Object {
          // Client closed socket as expected.
        }
      });

      final client = CockpitAppSessionClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
        authToken: 'tok',
      );

      final first = client.ping();
      final second = client.ready();
      await started.future;
      expect(requestCount, 1);

      await client.abortActiveOperation();

      await expectLater(
        first,
        throwsA(isA<CockpitRemoteCommandCancelledException>()),
      );
      await expectLater(
        second,
        throwsA(isA<CockpitRemoteCommandCancelledException>()),
      );
      // Queued call never opened a second HTTP request.
      expect(requestCount, 1);
    },
  );

  test('propagates external cancellation future cleanly', () async {
    final cancel = Completer<void>();
    final started = Completer<void>();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      if (!started.isCompleted) {
        started.complete();
      }
      await Future<void>.delayed(const Duration(seconds: 5));
    });

    final client = CockpitAppSessionClient(
      baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
      authToken: 'tok',
    );
    final pending = client.ping(cancellation: cancel.future);
    await started.future;
    cancel.complete();

    await expectLater(
      pending,
      throwsA(isA<CockpitRemoteCommandCancelledException>()),
    );
  });

  test('rejects conflicting query and explicit auth tokens', () {
    expect(
      () => CockpitAppSessionClient(
        baseUri: Uri.parse('http://127.0.0.1:43123?token=query-token'),
        authToken: 'explicit-token',
      ),
      throwsA(isA<FormatException>()),
    );
  });

  test(
    'attaches only one listener to a shared external cancellation future across calls',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        request.response.write('{"ok":true}');
        await request.response.close();
      });

      final cancelCompleter = Completer<void>();
      final countingCancel = _CountingFuture(cancelCompleter.future);
      final client = CockpitAppSessionClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
        authToken: 'tok',
      );

      for (var i = 0; i < 20; i += 1) {
        expect(await client.ping(cancellation: countingCancel), isTrue);
      }
      expect(countingCancel.thenCallCount, 1);

      // Verify cancelling via error on the shared future cancels in-flight calls cleanly.
      final holdServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => holdServer.close(force: true));
      final started = Completer<void>();
      holdServer.listen((_) async {
        if (!started.isCompleted) started.complete();
        await Future<void>.delayed(const Duration(seconds: 5));
      });
      final holdClient = CockpitAppSessionClient(
        baseUri: Uri.parse('http://127.0.0.1:${holdServer.port}'),
        authToken: 'tok',
      );
      final pending = holdClient.ping(cancellation: countingCancel);
      await started.future;
      cancelCompleter.completeError(StateError('external abort'));
      await expectLater(
        pending,
        throwsA(isA<CockpitRemoteCommandCancelledException>()),
      );
    },
  );
}

final class _CountingFuture<T> implements Future<T> {
  _CountingFuture(this._inner);

  final Future<T> _inner;
  int thenCallCount = 0;

  @override
  Future<R> then<R>(
    FutureOr<R> Function(T value) onValue, {
    Function? onError,
  }) {
    thenCallCount += 1;
    return _inner.then(onValue, onError: onError);
  }

  @override
  Stream<T> asStream() => _inner.asStream();

  @override
  Future<T> catchError(Function onError, {bool Function(Object error)? test}) =>
      _inner.catchError(onError, test: test);

  @override
  Future<T> timeout(Duration timeLimit, {FutureOr<T> Function()? onTimeout}) =>
      _inner.timeout(timeLimit, onTimeout: onTimeout);

  @override
  Future<T> whenComplete(FutureOr<void> Function() action) =>
      _inner.whenComplete(action);
}
