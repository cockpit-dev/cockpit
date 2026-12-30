import 'dart:async';
import 'dart:ui' as ui;

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Outbound platform channel interceptor callback.
///
/// Returning null synchronously signals "not handled" so intercepting
/// messengers can fall through to the real platform channel delegate.
typedef CockpitPlatformChannelHandler =
    Future<ByteData?>? Function(ByteData? message);

/// Dispatches an inbound binary message from the platform side to Dart
/// listeners registered on [channel].
typedef CockpitInboundMessageDispatcher =
    Future<void> Function(String channel, ByteData? data);

/// Minimal host abstraction allowing `CockpitChannelWorldTransport` to work
/// identically with [CockpitInterceptingBinaryMessenger] in live apps and
/// `TestDefaultBinaryMessenger` adapters in tests without depending on
/// `flutter_test`.
abstract interface class CockpitPlatformChannelMockHost {
  /// Installs or clears the outbound interceptor for [channel].
  void setOutboundHandler(
    String channel,
    CockpitPlatformChannelHandler? handler,
  );

  /// Injects an inbound platform message onto [channel] (for `EventChannel`).
  Future<void> sendInboundMessage(String channel, ByteData? data);
}

/// Returns true when [channel] is protected by the system/Cockpit blocklist.
bool isCockpitBlockedPlatformChannel(String channel) =>
    cockpitWorldBlockedChannels.contains(channel) ||
    cockpitWorldBlockedChannelPrefixes.any(channel.startsWith);

/// Throws [ArgumentError] if [channel] cannot be intercepted or spoofed.
void assertCockpitPlatformChannelAllowed(String channel) {
  if (isCockpitBlockedPlatformChannel(channel)) {
    throw ArgumentError.value(
      channel,
      'channel',
      'Channel "$channel" is a blocked system channel and cannot be mocked.',
    );
  }
}

/// [BinaryMessenger] wrapper that intercepts registered outbound channels
/// before falling through to the delegate and injects inbound `EventChannel`
/// messages via `ui.channelBuffers.push`.
final class CockpitInterceptingBinaryMessenger extends BinaryMessenger
    implements CockpitPlatformChannelMockHost {
  CockpitInterceptingBinaryMessenger(
    this._delegate, {
    CockpitInboundMessageDispatcher? inboundDispatcher,
  }) : _inboundDispatcher = inboundDispatcher ?? _pushToChannelBuffers;

  final BinaryMessenger _delegate;
  final CockpitInboundMessageDispatcher _inboundDispatcher;
  final Map<String, CockpitPlatformChannelHandler> _outboundHandlers =
      <String, CockpitPlatformChannelHandler>{};

  static Future<void> _pushToChannelBuffers(String channel, ByteData? data) {
    ui.channelBuffers.push(channel, data, (ByteData? _) {});
    return Future<void>.value();
  }

  /// Registers or clears an outbound interceptor on [channel].
  ///
  /// Throws [ArgumentError] when registering a non-null handler for a blocked
  /// system channel.
  @override
  void setOutboundHandler(
    String channel,
    CockpitPlatformChannelHandler? handler,
  ) {
    if (handler == null) {
      _outboundHandlers.remove(channel);
      return;
    }
    assertCockpitPlatformChannelAllowed(channel);
    _outboundHandlers[channel] = handler;
  }

  /// Dispatches an inbound binary message onto [channel].
  ///
  /// Throws [ArgumentError] for blocked system channels.
  Future<void> dispatchInbound(String channel, ByteData? message) {
    assertCockpitPlatformChannelAllowed(channel);
    return _inboundDispatcher(channel, message);
  }

  @override
  Future<void> sendInboundMessage(String channel, ByteData? data) =>
      dispatchInbound(channel, data);

  @override
  Future<ByteData?>? send(String channel, ByteData? message) {
    final handler = _outboundHandlers[channel];
    if (handler != null) {
      final handled = handler(message);
      if (handled != null) {
        return handled;
      }
    }
    return _delegate.send(channel, message);
  }

  @override
  void setMessageHandler(String channel, MessageHandler? handler) {
    _delegate.setMessageHandler(channel, handler);
  }

  @override
  @Deprecated(
    'Forwarded only to satisfy BinaryMessenger; prefer dispatchInbound.',
  )
  Future<void> handlePlatformMessage(
    String channel,
    ByteData? data,
    ui.PlatformMessageResponseCallback? callback,
  ) {
    return _delegate.handlePlatformMessage(channel, data, callback);
  }
}

/// Drop-in [WidgetsFlutterBinding] replacement for live/profile/acceptance
/// entrypoints (`cockpit/main.dart`) enabling L3 platform channel mocking and
/// inbound `EventChannel` injection.
class CockpitWidgetsFlutterBinding extends WidgetsFlutterBinding {
  CockpitWidgetsFlutterBinding._();

  static CockpitWidgetsFlutterBinding? _instance;

  /// Active [CockpitWidgetsFlutterBinding], or null if not initialized.
  static CockpitWidgetsFlutterBinding? get maybeInstance => _instance;

  late final CockpitInterceptingBinaryMessenger _interceptingMessenger;

  /// The intercepting messenger installed as [defaultBinaryMessenger].
  CockpitInterceptingBinaryMessenger get interceptingBinaryMessenger =>
      _interceptingMessenger;

  @override
  void initInstances() {
    super.initInstances();
    _instance = this;
  }

  @override
  BinaryMessenger createBinaryMessenger() {
    _interceptingMessenger = CockpitInterceptingBinaryMessenger(
      super.createBinaryMessenger(),
    );
    return _interceptingMessenger;
  }

  /// Ensures a [CockpitWidgetsFlutterBinding] is the active [WidgetsBinding].
  ///
  /// Returns the existing instance if already initialized as
  /// [CockpitWidgetsFlutterBinding], or throws [StateError] if another
  /// [WidgetsBinding] was initialized first.
  static CockpitWidgetsFlutterBinding ensureInitialized() {
    final existing = _instance;
    if (existing != null) {
      return existing;
    }
    WidgetsBinding? other;
    try {
      other = WidgetsBinding.instance;
    } on FlutterError {
      // Expected in debug/profile when no binding has been initialized yet.
    } on TypeError {
      // Expected in release mode when WidgetsBinding._instance is still null.
    }
    if (other != null) {
      throw StateError(
        'Cannot initialize CockpitWidgetsFlutterBinding: '
        '${other.runtimeType} is already initialized. '
        'Call CockpitWidgetsFlutterBinding.ensureInitialized() before runApp() '
        'or WidgetsFlutterBinding.ensureInitialized(), or inject a '
        'CockpitPlatformChannelMockHost when using TestWidgetsFlutterBinding.',
      );
    }
    return CockpitWidgetsFlutterBinding._();
  }
}
