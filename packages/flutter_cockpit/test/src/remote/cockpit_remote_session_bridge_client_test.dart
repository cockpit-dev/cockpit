import 'dart:async';
import 'dart:convert';

import 'package:flutter_cockpit/src/remote/cockpit_remote_bridge_protocol.dart';
import 'package:flutter_cockpit/src/remote/cockpit_remote_session_bridge_client.dart';
import 'package:flutter_cockpit/src/remote/cockpit_remote_session_configuration.dart';
import 'package:flutter_cockpit/src/remote/cockpit_remote_session_endpoint_handler.dart';
import 'package:test/test.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

void main() {
  test(
    'bridge client retries when the browser channel ready future fails',
    () async {
      final firstChannel = _FakeWebSocketChannel(
        ready: Future<void>.error(StateError('connect failed')),
      );
      final secondChannel = _FakeWebSocketChannel(ready: Future<void>.value());
      final createdChannels = <_FakeWebSocketChannel>[];

      final client = CockpitRemoteSessionBridgeClient(
        configuration: const CockpitRemoteSessionConfiguration(
          enabled: true,
          autoStart: false,
          host: '127.0.0.1',
          port: 59331,
          routePrefix: '/cockpit',
        ),
        protocol: CockpitRemoteSessionBridgeProtocol(
          requestHandler: (_) async {
            throw UnimplementedError();
          },
        ),
        reconnectDelay: Duration.zero,
        delay: (_) async {},
        channelConnector: (_) {
          final channel = createdChannels.isEmpty
              ? firstChannel
              : secondChannel;
          createdChannels.add(channel);
          return channel;
        },
      );
      addTearDown(client.close);

      await client.start();
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(createdChannels, hasLength(2));
      expect(client.publicBaseUri.toString(), 'http://127.0.0.1:59331/cockpit');
      expect(secondChannel.closeCount, 0);
    },
  );

  test(
    'bridge client authenticates the handshake query only when a token exists',
    () async {
      final connectedUris = <Uri>[];
      final buildClient = _buildRecordingClient(connectedUris);

      final unauthenticated = buildClient(authToken: '');
      await unauthenticated.start();
      expect(connectedUris.single.queryParameters, isEmpty);

      connectedUris.clear();
      final authenticated = buildClient(authToken: 'bridge-secret');
      await authenticated.start();
      expect(connectedUris.single.queryParameters['token'], 'bridge-secret');
      expect(authenticated.publicBaseUri.hasQuery, isFalse);
    },
  );

  test(
    'bridge client reconnects when sending a response throws synchronously',
    () async {
      final firstChannel = _FakeWebSocketChannel(
        ready: Future<void>.value(),
        throwOnAdd: StateError('socket closed'),
        throwOnSinkClose: StateError('sink already closed'),
      );
      final secondChannel = _FakeWebSocketChannel(ready: Future<void>.value());
      final createdChannels = <_FakeWebSocketChannel>[];

      final client = CockpitRemoteSessionBridgeClient(
        configuration: const CockpitRemoteSessionConfiguration(
          enabled: true,
          autoStart: false,
          host: '127.0.0.1',
          port: 59331,
          routePrefix: '/cockpit',
        ),
        protocol: CockpitRemoteSessionBridgeProtocol(
          requestHandler: (_) async =>
              const CockpitRemoteSessionEndpointResponse.json(<String, Object?>{
                'ok': true,
              }),
        ),
        reconnectDelay: Duration.zero,
        delay: (_) async {},
        channelConnector: (_) {
          final channel = createdChannels.isEmpty
              ? firstChannel
              : secondChannel;
          createdChannels.add(channel);
          return channel;
        },
      );
      addTearDown(client.close);

      await client.start();
      firstChannel.emit(
        jsonEncode(
          const CockpitRemoteBridgeRequest(
            requestId: 'req-1',
            method: 'GET',
            path: '/cockpit/ping',
          ).toJson(),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(createdChannels, hasLength(2));
      expect(firstChannel.sink.closeCount, 1);
      expect(secondChannel.sink.closeCount, 0);
    },
  );

  test(
    'bridge client recovers after consecutive synchronous connect throws',
    () async {
      var attempts = 0;
      final healthyChannel = _FakeWebSocketChannel(ready: Future<void>.value());

      final client = CockpitRemoteSessionBridgeClient(
        configuration: const CockpitRemoteSessionConfiguration(
          enabled: true,
          autoStart: false,
          host: '127.0.0.1',
          port: 59331,
          routePrefix: '/cockpit',
        ),
        protocol: CockpitRemoteSessionBridgeProtocol(
          requestHandler: (_) async =>
              const CockpitRemoteSessionEndpointResponse.json(<String, Object?>{
                'ok': true,
              }),
        ),
        reconnectDelay: Duration.zero,
        delay: (_) async {},
        channelConnector: (_) {
          attempts += 1;
          if (attempts < 3) {
            throw StateError('sync connect failure #$attempts');
          }
          return healthyChannel;
        },
      );
      addTearDown(client.close);

      await client.start();
      for (var i = 0; i < 6; i += 1) {
        await Future<void>.delayed(Duration.zero);
      }

      expect(attempts, 3);
      expect(healthyChannel.sink.closeCount, 0);
    },
  );

  test(
    'bridge client drops stale responses for concurrent in-flight commands after disconnect',
    () async {
      final firstChannel = _FakeWebSocketChannel(ready: Future<void>.value());
      final secondChannel = _FakeWebSocketChannel(ready: Future<void>.value());
      var connectCount = 0;
      final firstGate = Completer<void>();
      final secondGate = Completer<void>();

      final client = CockpitRemoteSessionBridgeClient(
        configuration: const CockpitRemoteSessionConfiguration(
          enabled: true,
          autoStart: false,
          host: '127.0.0.1',
          port: 59331,
          routePrefix: '/cockpit',
        ),
        protocol: CockpitRemoteSessionBridgeProtocol(
          requestHandler: (request) async {
            if (request.uri.path.endsWith('/slow-1')) {
              await firstGate.future;
            } else if (request.uri.path.endsWith('/slow-2')) {
              await secondGate.future;
            }
            return CockpitRemoteSessionEndpointResponse.json(<String, Object?>{
              'path': request.uri.path,
            });
          },
        ),
        reconnectDelay: Duration.zero,
        delay: (_) async {},
        channelConnector: (_) {
          connectCount += 1;
          return connectCount == 1 ? firstChannel : secondChannel;
        },
      );
      addTearDown(client.close);

      await client.start();
      for (final id in const <String>['1', '2']) {
        firstChannel.emit(
          jsonEncode(
            CockpitRemoteBridgeRequest(
              requestId: 'req-$id',
              method: 'GET',
              path: '/cockpit/slow-$id',
            ).toJson(),
          ),
        );
      }
      await Future<void>.delayed(Duration.zero);

      // Disconnect first channel while both commands are still running.
      await firstChannel.close();
      for (var i = 0; i < 4; i += 1) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(connectCount, 2);

      // Complete both stale commands and verify neither writes to either channel.
      firstGate.complete();
      secondGate.complete();
      for (var i = 0; i < 4; i += 1) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(firstChannel.sink.sentMessages, isEmpty);
      expect(secondChannel.sink.sentMessages, isEmpty);

      // New requests on the reconnected channel still succeed normally.
      secondChannel.emit(
        jsonEncode(
          const CockpitRemoteBridgeRequest(
            requestId: 'req-3',
            method: 'GET',
            path: '/cockpit/fast',
          ).toJson(),
        ),
      );
      for (var i = 0; i < 4; i += 1) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(secondChannel.sink.sentMessages, hasLength(1));
      expect('${secondChannel.sink.sentMessages.single}', contains('req-3'));
    },
  );

  test('close cancels pending default reconnect timer immediately', () async {
    final createdTimers = <Timer>[];
    var connectCount = 0;

    await runZoned(
      () async {
        final client = CockpitRemoteSessionBridgeClient(
          configuration: const CockpitRemoteSessionConfiguration(
            enabled: true,
            autoStart: false,
            host: '127.0.0.1',
            port: 59331,
            routePrefix: '/cockpit',
          ),
          protocol: CockpitRemoteSessionBridgeProtocol(
            requestHandler: (_) async =>
                const CockpitRemoteSessionEndpointResponse.json(
                  <String, Object?>{'ok': true},
                ),
          ),
          reconnectDelay: const Duration(seconds: 60),
          channelConnector: (_) {
            connectCount += 1;
            throw StateError('connect refused');
          },
        );

        await client.start();
        await Future<void>.delayed(Duration.zero);
        expect(connectCount, 1);
        expect(createdTimers, hasLength(1));
        expect(createdTimers.single.isActive, isTrue);

        await client.close();
        expect(createdTimers.single.isActive, isFalse);
        expect(connectCount, 1);
      },
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, callback) {
          final timer = parent.createTimer(zone, duration, callback);
          if (duration == const Duration(seconds: 60)) {
            createdTimers.add(timer);
          }
          return timer;
        },
      ),
    );
  });
}

_CockpitRemoteSessionBridgeClientFactory _buildRecordingClient(
  List<Uri> connectedUris,
) {
  return ({required String authToken}) {
    final client = CockpitRemoteSessionBridgeClient(
      configuration: CockpitRemoteSessionConfiguration(
        enabled: true,
        autoStart: false,
        host: '127.0.0.1',
        port: 59331,
        routePrefix: '/cockpit',
        authToken: authToken,
      ),
      protocol: CockpitRemoteSessionBridgeProtocol(
        requestHandler: (_) async {
          throw UnimplementedError();
        },
      ),
      channelConnector: (uri) {
        connectedUris.add(uri);
        return _FakeWebSocketChannel(ready: Future<void>.value());
      },
    );
    return client;
  };
}

typedef _CockpitRemoteSessionBridgeClientFactory =
    CockpitRemoteSessionBridgeClient Function({required String authToken});

final class _FakeWebSocketChannel implements WebSocketChannel {
  _FakeWebSocketChannel({
    required this.ready,
    Object? throwOnAdd,
    Object? throwOnSinkClose,
  }) : _sink = _FakeWebSocketSink(
         throwOnAdd: throwOnAdd,
         throwOnClose: throwOnSinkClose,
       );

  final StreamController<Object?> _controller = StreamController<Object?>();
  final _FakeWebSocketSink _sink;

  @override
  final Future<void> ready;

  int closeCount = 0;

  void emit(Object? message) {
    _controller.add(message);
  }

  @override
  String? get protocol => null;

  @override
  int? get closeCode => null;

  @override
  String? get closeReason => null;

  @override
  Stream<Object?> get stream => _controller.stream;

  @override
  _FakeWebSocketSink get sink => _sink;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  Future<void> close() async {
    closeCount += 1;
    await _controller.close();
    await _sink.close();
  }
}

final class _FakeWebSocketSink implements WebSocketSink {
  _FakeWebSocketSink({this.throwOnAdd, this.throwOnClose});

  final Object? throwOnAdd;
  final Object? throwOnClose;
  final List<Object?> sentMessages = <Object?>[];
  final Completer<void> _doneCompleter = Completer<void>();
  int closeCount = 0;

  @override
  Future<void> addStream(Stream stream) async {
    await for (final value in stream) {
      add(value);
    }
  }

  @override
  void add(Object? data) {
    final error = throwOnAdd;
    if (error != null) {
      throw error;
    }
    sentMessages.add(data);
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future<void> close([int? closeCode, String? closeReason]) async {
    closeCount += 1;
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }
    final error = throwOnClose;
    if (error != null) {
      throw error;
    }
  }

  @override
  Future<void> get done => _doneCompleter.future;
}
