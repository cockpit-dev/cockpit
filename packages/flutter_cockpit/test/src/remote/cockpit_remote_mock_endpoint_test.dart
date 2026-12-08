import 'dart:io';

import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_cockpit/src/mock/cockpit_http_mock_transport.dart';
import 'package:flutter_cockpit/src/mock/cockpit_mock_controller.dart';
import 'package:flutter_cockpit/src/mock/cockpit_mock_restart_record.dart';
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

  test('a transient change is not recorded for a restart', () async {
    final directory = Directory.systemTemp.createTempSync('cockpit-mock-');
    addTearDown(() => directory.deleteSync(recursive: true));
    CockpitMockScenario? recorded() => _record(directory).scenario;
    final controller = _recordedController(directory);
    final handler = _handler(() => controller);

    final transient = await handler.handle(
      CockpitRemoteSessionEndpointRequest(
        method: 'POST',
        uri: Uri.parse('/mock/apply?persist=false'),
        jsonBody: _degraded,
      ),
    );

    expect(transient.statusCode, HttpStatus.ok);
    expect(controller.scenario?.name, 'relay-degraded');
    expect(recorded(), isNull);

    await handler.handle(
      CockpitRemoteSessionEndpointRequest(
        method: 'POST',
        uri: Uri.parse('/mock/apply'),
        jsonBody: _degraded,
      ),
    );
    expect(recorded(), controller.scenario);

    final transientClear = await handler.handle(
      CockpitRemoteSessionEndpointRequest(
        method: 'POST',
        uri: Uri.parse('/mock/clear?persist=false'),
      ),
    );

    expect(transientClear.jsonBody, {'changed': true, 'http': []});
    expect(recorded(), isNotNull);
  });

  test('the persist query must be a boolean', () async {
    final controller = CockpitMockController(
      transports: <CockpitMockTransport>[CockpitHttpMockTransport()],
    );

    final response = await _handler(() => controller).handle(
      CockpitRemoteSessionEndpointRequest(
        method: 'POST',
        uri: Uri.parse('/mock/clear?persist=maybe'),
      ),
    );

    expect(response.statusCode, HttpStatus.badRequest);
    expect(response.jsonBody?['error'], 'invalidPayload');
    expect(
      response.jsonBody?['message'],
      'Query parameter "persist" must be either "true" or "false".',
    );
  });

  test(
    'a change that cannot be recorded leaves the active scenario as it was',
    () async {
      final directory = Directory.systemTemp.createTempSync('cockpit-mock-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final blocker = File('${directory.path}/blocker')..writeAsStringSync('');
      final controller = CockpitMockController(
        transports: <CockpitMockTransport>[CockpitHttpMockTransport()],
        restartRecord: CockpitMockRestartRecord.open(
          launchId: 'launch-1',
          directory: blocker.path,
        ),
      );
      controller.apply(CockpitMockScenario.fromJson(_degraded), persist: false);
      final handler = _handler(() => controller);

      final response = await handler.handle(
        CockpitRemoteSessionEndpointRequest(
          method: 'POST',
          uri: Uri.parse('/mock/apply'),
          jsonBody: <String, Object?>{..._degraded, 'scenario': 'other'},
        ),
      );
      final clear = await handler.handle(
        CockpitRemoteSessionEndpointRequest(
          method: 'POST',
          uri: Uri.parse('/mock/clear'),
        ),
      );

      expect(response.statusCode, HttpStatus.internalServerError);
      expect(clear.statusCode, HttpStatus.internalServerError);
      expect(controller.state.scenario, 'relay-degraded');
    },
  );
}

CockpitMockRestartRecord _record(Directory directory) =>
    CockpitMockRestartRecord.open(
      launchId: 'launch-1',
      directory: directory.path,
    )!;

CockpitMockController _recordedController(Directory directory) =>
    CockpitMockController(
      transports: <CockpitMockTransport>[CockpitHttpMockTransport()],
      restartRecord: _record(directory),
    );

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
