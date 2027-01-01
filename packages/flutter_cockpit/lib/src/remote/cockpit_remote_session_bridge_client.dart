import 'dart:async';

import 'package:web_socket_channel/web_socket_channel.dart';

import 'cockpit_remote_bridge_protocol.dart';
import 'cockpit_remote_session_configuration.dart';

typedef CockpitRemoteBridgeChannelConnector =
    WebSocketChannel Function(Uri uri);

final class CockpitRemoteSessionBridgeClient {
  CockpitRemoteSessionBridgeClient({
    required CockpitRemoteSessionConfiguration configuration,
    required CockpitRemoteSessionBridgeProtocol protocol,
    Duration reconnectDelay = const Duration(seconds: 1),
    Future<void> Function(Duration duration)? delay,
    CockpitRemoteBridgeChannelConnector? channelConnector,
  }) : _configuration = configuration,
       _protocol = protocol,
       _reconnectDelay = reconnectDelay,
       _delay = delay,
       _channelConnector = channelConnector ?? WebSocketChannel.connect;

  final CockpitRemoteSessionConfiguration _configuration;
  final CockpitRemoteSessionBridgeProtocol _protocol;
  final Duration _reconnectDelay;
  final Future<void> Function(Duration duration)? _delay;
  final CockpitRemoteBridgeChannelConnector _channelConnector;

  WebSocketChannel? _channel;
  StreamSubscription<Object?>? _subscription;
  Timer? _reconnectTimer;
  Completer<void>? _reconnectDelayCompleter;
  bool _started = false;
  bool _closing = false;
  bool _reconnectPending = false;

  Uri get publicBaseUri => _configuration.baseUri;

  Future<void> start() async {
    if (_started || _closing) {
      return;
    }
    _started = true;
    _openChannel();
  }

  Future<void> close() async {
    _closing = true;
    _reconnectPending = false;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    final delayCompleter = _reconnectDelayCompleter;
    _reconnectDelayCompleter = null;
    if (delayCompleter != null && !delayCompleter.isCompleted) {
      delayCompleter.complete();
    }
    await _subscription?.cancel();
    await _channel?.sink.close();
    _subscription = null;
    _channel = null;
  }

  void _openChannel() {
    if (_closing) {
      return;
    }
    final WebSocketChannel channel;
    try {
      channel = _channelConnector(_connectUri());
    } on Object {
      unawaited(_scheduleReconnect());
      return;
    }
    _channel = channel;
    unawaited(
      channel.ready.catchError((Object error, StackTrace stackTrace) async {
        await _handleChannelFailure(channel);
      }),
    );
    _subscription = channel.stream.listen(
      (message) {
        unawaited(_handleMessage(channel, message));
      },
      onError: (_) {
        unawaited(_handleChannelFailure(channel));
      },
      onDone: () {
        unawaited(_handleChannelFailure(channel));
      },
      cancelOnError: true,
    );
  }

  Future<void> _handleMessage(
    WebSocketChannel originChannel,
    Object? message,
  ) async {
    if (!identical(_channel, originChannel) || message == null) {
      return;
    }
    final response = await _protocol.handleRawMessage('$message');
    if (!identical(_channel, originChannel) || _closing) {
      return;
    }
    try {
      originChannel.sink.add(response);
    } on Object {
      await _handleChannelFailure(originChannel);
    }
  }

  Future<void> _handleChannelFailure(WebSocketChannel channel) async {
    if (!identical(_channel, channel)) {
      return;
    }
    await _scheduleReconnect();
  }

  Future<void> _scheduleReconnect() async {
    if (_closing || _reconnectPending) {
      return;
    }
    _reconnectPending = true;
    var shouldOpen = false;
    try {
      await _subscription?.cancel();
      _subscription = null;
      try {
        await _channel?.sink.close();
      } on Object {
        // Closing a failed sink is best-effort before reconnecting.
      }
      _channel = null;
      if (_closing) {
        return;
      }
      await _waitReconnectDelay();
      shouldOpen = !_closing;
    } finally {
      _reconnectPending = false;
    }
    if (shouldOpen) {
      _openChannel();
    }
  }

  Future<void> _waitReconnectDelay() {
    final customDelay = _delay;
    if (customDelay != null) {
      return customDelay(_reconnectDelay);
    }
    final completer = Completer<void>();
    _reconnectDelayCompleter = completer;
    _reconnectTimer = Timer(_reconnectDelay, () {
      _reconnectTimer = null;
      _reconnectDelayCompleter = null;
      if (!completer.isCompleted) {
        completer.complete();
      }
    });
    return completer.future;
  }

  Uri _connectUri() {
    final baseUri = _configuration.baseUri;
    final normalizedRoutePrefix = _configuration.normalizedRoutePrefix;
    final path = normalizedRoutePrefix.isEmpty
        ? '/connect'
        : '$normalizedRoutePrefix/connect';
    // Browsers cannot attach headers to a WebSocket upgrade, so the token is
    // confined to this handshake query; the configuration's URI stays clean.
    return baseUri.replace(
      scheme: baseUri.scheme == 'https' ? 'wss' : 'ws',
      path: path,
      queryParameters: _configuration.authToken.isEmpty
          ? null
          : <String, String>{'token': _configuration.authToken},
    );
  }
}
