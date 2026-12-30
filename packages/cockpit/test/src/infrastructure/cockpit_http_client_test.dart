import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/infrastructure/cockpit_http_client.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

void main() {
  test('reads UTF-8 text and raw bytes from an HTTP endpoint', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      if (request.uri.path == '/text') {
        request.response.write('hello 世界');
      } else if (request.uri.path == '/bytes') {
        request.response.add(<int>[0x00, 0x7f, 0xff]);
      } else {
        request.response.statusCode = HttpStatus.notFound;
      }
      await request.response.close();
    });

    final client = DefaultCockpitHttpClient();
    addTearDown(client.close);
    final base = Uri.parse('http://127.0.0.1:${server.port}');

    expect(await client.read(base.resolve('/text')), 'hello 世界');
    expect(await client.readBytes(base.resolve('/bytes')), <int>[
      0x00,
      0x7f,
      0xff,
    ]);
    await expectLater(
      client.read(base.resolve('/missing')),
      throwsA(isA<StateError>()),
    );
  });

  test(
    'timeout force-closes only the timed-out request client and keeps service usable',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        if (request.uri.path == '/slow') {
          await Future<void>.delayed(const Duration(seconds: 5));
        }
        try {
          request.response.write(jsonEncode(<String, Object?>{'ok': true}));
          await request.response.close();
        } on Object {
          // Timed-out client closed the socket.
        }
      });

      final client = DefaultCockpitHttpClient();
      addTearDown(client.close);
      final base = Uri.parse('http://127.0.0.1:${server.port}');

      await expectLater(
        client.read(
          base.resolve('/slow'),
          timeout: const Duration(milliseconds: 50),
        ),
        throwsA(isA<TimeoutException>()),
      );

      expect(await client.read(base.resolve('/fast')), '{"ok":true}');
    },
  );

  test(
    'close(force: true) aborts in-flight requests and rejects subsequent calls',
    () async {
      final started = Completer<void>();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        if (!started.isCompleted) {
          started.complete();
        }
        await Future<void>.delayed(const Duration(seconds: 5));
        try {
          request.response.write('late');
          await request.response.close();
        } on Object {
          // Client force-closed socket.
        }
      });

      final client = DefaultCockpitHttpClient();
      final pending = client.read(
        Uri.parse('http://127.0.0.1:${server.port}/hang'),
      );
      await started.future;
      await client.close(force: true);

      await expectLater(pending, throwsA(isA<Object>()));
      await expectLater(
        client.read(Uri.parse('http://127.0.0.1:${server.port}/after-close')),
        throwsA(isA<StateError>()),
      );
    },
  );

  test('rejects passing both client and ioClientFactory', () {
    final fakeClient = http.Client();
    addTearDown(fakeClient.close);
    expect(
      () => DefaultCockpitHttpClient(
        client: fakeClient,
        ioClientFactory: HttpClient.new,
      ),
      throwsA(isA<ArgumentError>()),
    );
  });
}
