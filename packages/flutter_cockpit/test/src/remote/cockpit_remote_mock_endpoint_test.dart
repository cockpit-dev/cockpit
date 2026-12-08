import 'dart:io';

import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_cockpit/src/mock/cockpit_http_mock_transport.dart';
import 'package:flutter_cockpit/src/mock/cockpit_mock_controller.dart';
import 'package:flutter_cockpit/src/mock/cockpit_mock_transport.dart';
import 'package:flutter_cockpit/src/remote/cockpit_remote_session_endpoint_handler.dart';
import 'package:flutter_test/flutter_test.dart';

const _degraded = <String, Object?>{
  'scenario': 'relay-degraded',
  'http': [
    {'id': 'health', 'path': '/sync/health', 'status': 503},
  ],
};

void main() {
  test('mock endpoints install a scenario and clear it again', () async {
    final controller = CockpitMockController(
      transports: <CockpitMockTransport>[CockpitHttpMockTransport()],
    );
    final handler = _handler(() => controller);

    final applied = await handler.handle(
      CockpitRemoteSessionEndpointRequest(
        method: 'POST',
        uri: Uri.parse('/mock/apply'),
        jsonBody: _degraded,
      ),
    );

    expect(applied.statusCode, HttpStatus.ok);
    expect(applied.jsonBody, {
      'changed': true,
      'scenario': 'relay-degraded',
      'http': [
        {'id': 'health', 'hits': 0},
      ],
    });
    expect(
      controller
          .matchHttp('GET', Uri.parse('http://relay/sync/health'))
          ?.status,
      503,
    );

    final cleared = await handler.handle(
      CockpitRemoteSessionEndpointRequest(
        method: 'POST',
        uri: Uri.parse('/mock/clear'),
      ),
    );

    expect(cleared.statusCode, HttpStatus.ok);
    expect(cleared.jsonBody, {'changed': true, 'http': []});
    expect(controller.scenario, isNull);
  });

  test('clearing without an active scenario reports no change', () async {
    final controller = CockpitMockController(
      transports: <CockpitMockTransport>[CockpitHttpMockTransport()],
    );

    final response = await _handler(() => controller).handle(
      CockpitRemoteSessionEndpointRequest(
        method: 'POST',
        uri: Uri.parse('/mock/clear'),
      ),
    );

    expect(response.jsonBody, {'changed': false, 'http': []});
  });

  test('mock endpoints report typed unavailability', () async {
    for (final path in <String>['/mock/apply', '/mock/clear']) {
      final response = await _handler().handle(
        CockpitRemoteSessionEndpointRequest(
          method: 'POST',
          uri: Uri.parse(path),
          jsonBody: _degraded,
        ),
      );

      expect(response.statusCode, HttpStatus.notImplemented, reason: path);
      expect(response.jsonBody?['error'], 'mockUnavailable', reason: path);
    }
  });

  test(
    'mock apply rejects an invalid scenario and keeps the active one',
    () async {
      final controller = CockpitMockController(
        transports: <CockpitMockTransport>[CockpitHttpMockTransport()],
      );
      final handler = _handler(() => controller);

      final response = await handler.handle(
        CockpitRemoteSessionEndpointRequest(
          method: 'POST',
          uri: Uri.parse('/mock/apply'),
          jsonBody: <String, Object?>{
            'scenario': 'broken',
            'http': [
              {'id': 'health', 'status': 700},
            ],
          },
        ),
      );

      expect(response.statusCode, HttpStatus.badRequest);
      expect(response.jsonBody?['error'], 'invalidPayload');
      expect(controller.scenario, isNull);
    },
  );
}

CockpitRemoteSessionEndpointHandler _handler([
  CockpitMockController? Function()? mockController,
]) => CockpitRemoteSessionEndpointHandler(
  configuration: const CockpitRemoteSessionConfiguration(
    enabled: true,
    autoStart: false,
    port: 0,
  ),
  statusProvider: () async => throw StateError('unused'),
  snapshotProvider: ({required options}) async => throw StateError('unused'),
  commandExecutor: (_) async => throw StateError('unused'),
  startRecording: (_) async => throw StateError('unused'),
  stopRecording: () async => throw StateError('unused'),
  mockControllerProvider: mockController,
);
