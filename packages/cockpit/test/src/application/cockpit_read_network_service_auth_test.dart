import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/application/cockpit_application_service_exception.dart';
import 'package:cockpit/src/application/cockpit_read_network_service.dart';
import 'package:cockpit/src/application/cockpit_session_registry.dart';
import 'package:cockpit/src/remote/cockpit_remote_session_client.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:test/test.dart';

void main() {
  test(
    'default path forwards authToken to both snapshot and failure-lookup requests',
    () async {
      final requests = <({String? token, String? onlyFailures})>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        final token = request.headers.value('x-cockpit-token');
        final onlyFailures = request.uri.queryParameters['networkOnlyFailures'];
        requests.add((token: token, onlyFailures: onlyFailures));
        request.response.headers.contentType = ContentType.json;
        if (token != 'net-secret') {
          request.response.statusCode = HttpStatus.unauthorized;
          request.response.write('{"error":"unauthorized","message":"denied"}');
          await request.response.close();
          return;
        }
        final entry = CockpitNetworkEntry(
          requestId: 'net-fail',
          method: 'GET',
          uri: 'https://example.test/fail',
          startedAt: DateTime.utc(2026, 12, 30),
          durationMs: 25,
          statusCode: 503,
        );
        request.response.write(
          jsonEncode(
            CockpitSnapshot(
              routeName: '/home',
              network: CockpitNetworkSnapshot(
                totalEntryCount: 2,
                failureCount: 1,
                entries: onlyFailures == 'true'
                    ? <CockpitNetworkEntry>[entry]
                    : const <CockpitNetworkEntry>[],
              ),
            ).toJson(),
          ),
        );
        await request.response.close();
      });

      final service = CockpitReadNetworkService(
        registry: CockpitSessionRegistry(),
      );
      final result = await service.read(
        CockpitReadNetworkRequest(
          baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
          authToken: 'net-secret',
          includeEntries: true,
        ),
      );

      expect(result.recentFailures.single.requestId, 'net-fail');
      expect(requests, <({String? token, String? onlyFailures})>[
        (token: 'net-secret', onlyFailures: 'false'),
        (token: 'net-secret', onlyFailures: 'true'),
      ]);
    },
  );

  test('propagates cancellation and rejects cockpit-system targets', () async {
    final started = Completer<void>();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      if (!started.isCompleted) {
        started.complete();
      }
      await Future<void>.delayed(const Duration(seconds: 5));
    });

    final service = CockpitReadNetworkService(
      registry: CockpitSessionRegistry(),
    );
    final cancel = Completer<void>();
    final pending = service.read(
      CockpitReadNetworkRequest(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
        authToken: 'net-secret',
        cancellation: cancel.future,
      ),
    );
    await started.future;
    cancel.complete();
    await expectLater(
      pending,
      throwsA(isA<CockpitRemoteCommandCancelledException>()),
    );

    await expectLater(
      service.read(
        CockpitReadNetworkRequest(
          baseUri: Uri.parse('cockpit-system:///target-1'),
        ),
      ),
      throwsA(
        isA<CockpitApplicationServiceException>().having(
          (error) => error.code,
          'code',
          'unsupportedCapability',
        ),
      ),
    );
  });
}
