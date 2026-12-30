import 'dart:async';
import 'dart:convert';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:flutter/services.dart';

import 'cockpit_widgets_flutter_binding.dart';
import 'cockpit_world_asset_store.dart';
import 'cockpit_world_transport.dart';

/// Transport driving L3 platform channel interception (`method` calls and
/// inbound `eventStream` delivery) across both live
/// [CockpitWidgetsFlutterBinding] and injected [CockpitPlatformChannelMockHost]
/// adapters (such as `TestDefaultBinaryMessenger` in tests).
final class CockpitChannelWorldTransport implements CockpitWorldTransport {
  CockpitChannelWorldTransport({
    CockpitPlatformChannelMockHost? host,
    BinaryMessenger? messenger,
  }) : _injectedHost = host,
       _injectedMessenger = messenger;

  final CockpitPlatformChannelMockHost? _injectedHost;
  final BinaryMessenger? _injectedMessenger;

  CockpitPlatformChannelMockHost? _activeHost;
  List<_ActiveChannelRule> _rules = const <_ActiveChannelRule>[];
  final Set<String> _installedChannels = <String>{};
  final Map<String, _ActiveEventStream> _activeStreams =
      <String, _ActiveEventStream>{};

  @override
  String get id => 'channel';

  /// Whether a compatible mock host is currently available.
  bool get isSupported => _resolveHost() != null;

  @override
  Future<void> apply(CockpitWorld? world, CockpitWorldAssetStore assets) async {
    final rules = world?.channel;
    if (rules == null || rules.isEmpty) {
      _clearInstalled();
      return;
    }

    final host = _resolveHost();
    if (host == null) {
      throw StateError(
        'CockpitChannelWorldTransport requires '
        'CockpitWidgetsFlutterBinding.ensureInitialized() or an injected '
        'CockpitPlatformChannelMockHost.',
      );
    }

    final nextRules = <_ActiveChannelRule>[];
    final nextByChannel = <String, List<_ActiveChannelRule>>{};
    for (final rule in rules) {
      assertCockpitPlatformChannelAllowed(rule.name);
      final entry = _ActiveChannelRule(rule);
      final bucket = nextByChannel.putIfAbsent(
        rule.name,
        () => <_ActiveChannelRule>[],
      );
      if (bucket.isNotEmpty) {
        final first = bucket.first.rule;
        if (first.codec != rule.codec) {
          throw FormatException(
            'Channel "${rule.name}" declares conflicting codecs '
            '(${first.codec.name} vs ${rule.codec.name}).',
          );
        }
        if (first.kind != rule.kind) {
          throw FormatException(
            'Channel "${rule.name}" cannot mix method and eventStream rules.',
          );
        }
        if (rule.kind == CockpitWorldChannelKind.eventStream) {
          throw FormatException(
            'Channel "${rule.name}" declares multiple eventStream rules.',
          );
        }
      }
      bucket.add(entry);
      nextRules.add(entry);
    }

    _clearInstalled();
    _activeHost = host;
    _rules = nextRules;
    for (final mapEntry in nextByChannel.entries) {
      final channel = mapEntry.key;
      final channelRules = mapEntry.value;
      final first = channelRules.first.rule;
      final handler = first.kind == CockpitWorldChannelKind.eventStream
          ? _buildEventStreamHandler(host, channel, channelRules.first)
          : _buildMethodHandler(first.codec, channelRules);
      host.setOutboundHandler(channel, handler);
      _installedChannels.add(channel);
    }
  }

  @override
  List<CockpitWorldRuleState> get ruleStates => List<CockpitWorldRuleState>.of(
    _rules.map(
      (entry) => CockpitWorldRuleState(
        id: entry.rule.id,
        transport: id,
        hits: entry.hits,
      ),
    ),
    growable: false,
  );

  @override
  int get unmatchedCount => 0;

  @override
  Future<void> dispose() async {
    _clearInstalled();
  }

  CockpitPlatformChannelMockHost? _resolveHost() {
    if (_injectedHost != null) {
      return _injectedHost;
    }
    final messenger = _injectedMessenger;
    if (messenger is CockpitPlatformChannelMockHost) {
      return messenger as CockpitPlatformChannelMockHost;
    }
    if (messenger != null) {
      return null;
    }
    return CockpitWidgetsFlutterBinding
        .maybeInstance
        ?.interceptingBinaryMessenger;
  }

  void _clearInstalled() {
    for (final stream in _activeStreams.values) {
      stream.cancel();
    }
    _activeStreams.clear();
    final host = _activeHost;
    if (host != null) {
      for (final channel in _installedChannels) {
        host.setOutboundHandler(channel, null);
      }
    }
    _installedChannels.clear();
    _activeHost = null;
    _rules = const <_ActiveChannelRule>[];
  }

  CockpitPlatformChannelHandler _buildMethodHandler(
    CockpitWorldChannelCodec codec,
    List<_ActiveChannelRule> entries,
  ) {
    final methodCodec = _methodCodecFor(codec);
    return (ByteData? message) {
      if (message == null) {
        return null;
      }
      final String method;
      final Object? arguments;
      if (methodCodec != null) {
        final MethodCall call;
        try {
          call = methodCodec.decodeMethodCall(message);
        } on FormatException {
          return null;
        }
        method = call.method;
        arguments = call.arguments;
      } else {
        final decoded = const StringCodec().decodeMessage(message);
        if (decoded == null) {
          return null;
        }
        method = decoded;
        arguments = decoded;
      }

      for (final entry in entries) {
        final rule = entry.rule;
        if (rule.method != method) {
          continue;
        }
        if (rule.argsMatch != null &&
            !_jsonSubsetMatches(rule.argsMatch, arguments)) {
          continue;
        }
        entry.hits += 1;
        return _encodeMethodResponse(methodCodec, rule);
      }
      return null;
    };
  }

  CockpitPlatformChannelHandler _buildEventStreamHandler(
    CockpitPlatformChannelMockHost host,
    String channel,
    _ActiveChannelRule entry,
  ) {
    final codec = entry.rule.codec;
    final methodCodec = _methodCodecFor(codec);
    return (ByteData? message) {
      final String? command;
      if (methodCodec != null) {
        if (message == null) {
          return null;
        }
        try {
          command = methodCodec.decodeMethodCall(message).method;
        } on FormatException {
          return null;
        }
      } else {
        command = message == null
            ? null
            : const StringCodec().decodeMessage(message);
      }

      if (command == 'listen') {
        entry.hits += 1;
        _startEventStream(host, channel, entry.rule);
        final ack = methodCodec != null
            ? methodCodec.encodeSuccessEnvelope(null)
            : const StringCodec().encodeMessage('ok');
        return Future<ByteData?>.value(ack);
      }
      if (command == 'cancel') {
        _activeStreams.remove(channel)?.cancel();
        final ack = methodCodec != null
            ? methodCodec.encodeSuccessEnvelope(null)
            : const StringCodec().encodeMessage(null);
        return Future<ByteData?>.value(ack);
      }
      return null;
    };
  }

  void _startEventStream(
    CockpitPlatformChannelMockHost host,
    String channel,
    CockpitWorldChannelRule rule,
  ) {
    _activeStreams.remove(channel)?.cancel();
    final stream = _ActiveEventStream();
    _activeStreams[channel] = stream;
    final methodCodec = _methodCodecFor(rule.codec);
    final events = rule.events;

    void schedule(int index) {
      if (stream.cancelled || !identical(_activeStreams[channel], stream)) {
        return;
      }
      final delayMs = events[index].delayMs;
      stream.timer = Timer(Duration(milliseconds: delayMs), () {
        stream.timer = null;
        if (stream.cancelled || !identical(_activeStreams[channel], stream)) {
          return;
        }
        final payload = _encodeStreamEvent(methodCodec, events[index]);
        unawaited(host.sendInboundMessage(channel, payload));
        // Re-check in case the listener cancelled synchronously during delivery.
        if (stream.cancelled || !identical(_activeStreams[channel], stream)) {
          return;
        }
        if (index + 1 < events.length) {
          schedule(index + 1);
        } else {
          _activeStreams.remove(channel);
        }
      });
    }

    schedule(0);
  }
}

final class _ActiveChannelRule {
  _ActiveChannelRule(this.rule);

  final CockpitWorldChannelRule rule;
  int hits = 0;
}

final class _ActiveEventStream {
  Timer? timer;
  bool cancelled = false;

  void cancel() {
    cancelled = true;
    timer?.cancel();
    timer = null;
  }
}

MethodCodec? _methodCodecFor(CockpitWorldChannelCodec codec) => switch (codec) {
  CockpitWorldChannelCodec.standard => const StandardMethodCodec(),
  CockpitWorldChannelCodec.json => const JSONMethodCodec(),
  CockpitWorldChannelCodec.string => null,
};

Future<ByteData?> _encodeMethodResponse(
  MethodCodec? methodCodec,
  CockpitWorldChannelRule rule,
) {
  final error = rule.error;
  if (methodCodec != null) {
    final encoded = error != null
        ? methodCodec.encodeErrorEnvelope(
            code: error.code,
            message: error.message,
            details: error.details,
          )
        : methodCodec.encodeSuccessEnvelope(rule.result);
    return Future<ByteData?>.value(encoded);
  }
  if (error != null) {
    return Future<ByteData?>.error(
      PlatformException(
        code: error.code,
        message: error.message,
        details: error.details,
      ),
    );
  }
  return Future<ByteData?>.value(_encodeStringValue(rule.result));
}

ByteData? _encodeStreamEvent(
  MethodCodec? methodCodec,
  CockpitWorldChannelEvent event,
) {
  if (methodCodec != null) {
    if (event.isError) {
      final error = event.error!;
      return methodCodec.encodeErrorEnvelope(
        code: error.code,
        message: error.message,
        details: error.details,
      );
    }
    return methodCodec.encodeSuccessEnvelope(event.value);
  }
  if (event.isError) {
    return const StringCodec().encodeMessage(
      jsonEncode(<String, Object?>{'error': event.error!.toJson()}),
    );
  }
  return _encodeStringValue(event.value);
}

ByteData? _encodeStringValue(Object? value) {
  if (value == null) {
    return null;
  }
  return const StringCodec().encodeMessage(
    value is String ? value : jsonEncode(value),
  );
}

bool _jsonSubsetMatches(Object? expected, Object? actual) {
  if (expected is Map<Object?, Object?>) {
    if (actual is! Map<Object?, Object?>) {
      return false;
    }
    for (final entry in expected.entries) {
      if (!actual.containsKey(entry.key) ||
          !_jsonSubsetMatches(entry.value, actual[entry.key])) {
        return false;
      }
    }
    return true;
  }
  if (expected is List<Object?>) {
    if (actual is! List<Object?> || actual.length < expected.length) {
      return false;
    }
    final used = List<bool>.filled(actual.length, false);
    for (final expectedItem in expected) {
      var found = false;
      for (var i = 0; i < actual.length; i += 1) {
        if (!used[i] && _jsonSubsetMatches(expectedItem, actual[i])) {
          used[i] = true;
          found = true;
          break;
        }
      }
      if (!found) {
        return false;
      }
    }
    return true;
  }
  return expected == actual;
}
