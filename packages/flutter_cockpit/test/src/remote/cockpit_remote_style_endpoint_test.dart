import 'dart:io';

import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_cockpit/src/remote/cockpit_remote_session_endpoint_handler.dart';
import 'package:test/test.dart';

void main() {
  test(
    'GET /style forwards maxNodes and selector and returns style snapshot JSON',
    () async {
      CockpitCommand? captured;
      final expectedSnapshot = CockpitStyleSnapshot(
        viewportWidth: 390,
        viewportHeight: 844,
        devicePixelRatio: 3,
        totalVisited: 12,
        truncated: false,
        nodes: <CockpitStyleNode>[
          CockpitStyleNode(
            id: 's0',
            widgetType: 'Text',
            key: 'title',
            rect: CockpitStyleRect(x: 16, y: 20, width: 120, height: 24),
            textStyle: CockpitStyleTextInfo(fontSize: 18, color: '#FF112233'),
          ),
        ],
      );
      final handler = _handler((command) async {
        captured = command;
        return CockpitCommandExecution(
          result: CockpitCommandResult(
            success: true,
            commandId: command.commandId,
            commandType: command.commandType,
            durationMs: 3,
            snapshot: expectedSnapshot.toJson(),
          ),
        );
      });

      final response = await handler.handle(
        CockpitRemoteSessionEndpointRequest(
          method: 'GET',
          uri: Uri.parse('/style?maxNodes=25&selector=%5Bkey%3D%22title%22%5D'),
        ),
      );
      expect(response.statusCode, HttpStatus.ok);
      expect(captured?.commandType, CockpitCommandType.inspectStyle);
      expect(captured?.parameters['maxNodes'], 25);
      expect(captured?.locator?.key, 'title');
      final decoded = CockpitStyleSnapshot.fromJson(response.jsonBody);
      expect(decoded.nodes.single.key, 'title');
      expect(decoded.nodes.single.textStyle?.fontSize, 18);
    },
  );

  test('GET /style rejects invalid maxNodes and selector cleanly', () async {
    final handler = _handler((_) async => throw StateError('unused'));

    final badMaxNodes = await handler.handle(
      CockpitRemoteSessionEndpointRequest(
        method: 'GET',
        uri: Uri.parse('/style?maxNodes=0'),
      ),
    );
    expect(badMaxNodes.statusCode, HttpStatus.badRequest);
    expect(badMaxNodes.jsonBody?['error'], 'invalidMaxNodes');

    final badSelector = await handler.handle(
      CockpitRemoteSessionEndpointRequest(
        method: 'GET',
        uri: Uri.parse('/style?selector=%5Bunclosed'),
      ),
    );
    expect(badSelector.statusCode, HttpStatus.badRequest);
  });

  test('GET /style maps targetNotFound to 404', () async {
    final handler = _handler((command) async {
      return CockpitCommandExecution(
        result: CockpitCommandResult(
          success: false,
          commandId: command.commandId,
          commandType: command.commandType,
          durationMs: 1,
          error: CockpitCommandError.targetNotFound(message: 'Missing target.'),
        ),
      );
    });

    final response = await handler.handle(
      CockpitRemoteSessionEndpointRequest(
        method: 'GET',
        uri: Uri.parse('/style?selector=%5Bkey%3D%22missing%22%5D'),
      ),
    );
    expect(response.statusCode, HttpStatus.notFound);
    expect(response.jsonBody?['error'], CockpitCommandError.targetNotFoundCode);
  });
}

CockpitRemoteSessionEndpointHandler _handler(
  CockpitRemoteSessionCommandExecutor commandExecutor,
) => CockpitRemoteSessionEndpointHandler(
  configuration: const CockpitRemoteSessionConfiguration(
    enabled: true,
    autoStart: false,
    port: 0,
  ),
  statusProvider: () async => throw StateError('unused'),
  snapshotProvider: ({required options}) async => throw StateError('unused'),
  commandExecutor: commandExecutor,
  startRecording: (_) async => throw StateError('unused'),
  stopRecording: () async => throw StateError('unused'),
);
