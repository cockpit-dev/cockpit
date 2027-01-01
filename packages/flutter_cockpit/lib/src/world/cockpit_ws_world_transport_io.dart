import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cockpit_protocol/cockpit_protocol.dart';

import 'cockpit_http_world_router.dart';
import 'cockpit_world_asset_store.dart';
import 'cockpit_world_transport.dart';

/// Redirect target and metadata for a matched WebSocket upgrade.
final class CockpitWsRouteMatch {
  const CockpitWsRouteMatch({
    required this.uri,
    required this.worldName,
    required this.ruleId,
    required this.mode,
  });

  /// Loopback stub URI (`ws://127.0.0.1:<port>/...`) carrying the internal
  /// correlation token consumed once on upgrade.
  final Uri uri;
  final String worldName;
  final String ruleId;
  final CockpitWorldWsMode mode;
}

/// L1 WebSocket transport backed by a lazily bound loopback [HttpServer] using
/// Dart's native [WebSocketTransformer.upgrade] for RFC 6455 framing.
final class CockpitWsWorldTransport implements CockpitWorldTransport {
  static const String _tokenQueryParam = '__cockpit_ws';
  static const Duration _pendingUpgradeTtl = Duration(seconds: 30);
  static const int _maxPendingUpgrades = 256;

  CockpitWorld? _world;
  List<_RoutedWsRule> _rules = const <_RoutedWsRule>[];
  HttpServer? _server;
  StreamSubscription<HttpRequest>? _serverSubscription;
  final Map<String, _PendingWsUpgrade> _pendingUpgrades =
      <String, _PendingWsUpgrade>{};
  final Set<WebSocket> _openSockets = <WebSocket>{};
  final Set<Timer> _activeTimers = <Timer>{};
  int _generation = 0;
  int _tokenCounter = 0;

  @override
  String get id => 'ws';

  /// Active world installed on this transport, or null when cleared.
  CockpitWorld? get activeWorld => _world;

  /// Bound loopback stub port, or null when no WebSocket server is running.
  int? get loopbackPort => _server?.port;

  /// Whether [originalUri] matches an active WebSocket rule without consuming
  /// a correlation token.
  bool hasMatchingRule(Uri originalUri) {
    if (_server == null || _rules.isEmpty) {
      return false;
    }
    return _findRule(originalUri) != null;
  }

  /// Matches [originalUri] and returns a one-shot loopback stub URI carrying a
  /// correlation token, or null when no active rule matches.
  Uri? matchUpgradeUri(Uri originalUri) => matchUpgrade(originalUri)?.uri;

  /// Matches [originalUri] and returns both the loopback stub URI and rule
  /// metadata for network observation markers.
  CockpitWsRouteMatch? matchUpgrade(Uri originalUri) {
    final server = _server;
    final world = _world;
    if (server == null || world == null || _rules.isEmpty) {
      return null;
    }
    final routed = _findRule(originalUri);
    if (routed == null) {
      return null;
    }
    final now = DateTime.now().toUtc();
    _prunePendingUpgrades(now);
    final token = '${++_tokenCounter}';
    _pendingUpgrades[token] = _PendingWsUpgrade(
      generation: _generation,
      routed: routed,
      createdAt: now,
    );
    final tokenPair = '$_tokenQueryParam=$token';
    final query = originalUri.hasQuery
        ? '${originalUri.query}&$tokenPair'
        : tokenPair;
    final stubUri = Uri(
      scheme: 'ws',
      host: InternetAddress.loopbackIPv4.address,
      port: server.port,
      path: originalUri.path.isEmpty ? '/' : originalUri.path,
      query: query,
    );
    return CockpitWsRouteMatch(
      uri: stubUri,
      worldName: world.world,
      ruleId: routed.rule.id,
      mode: routed.rule.mode,
    );
  }

  @override
  Future<void> apply(CockpitWorld? world, CockpitWorldAssetStore assets) async {
    final generation = ++_generation;
    _pendingUpgrades.clear();
    _cancelTimers();
    final closingSockets = _drainOpenSockets();

    if (world == null || world.ws.isEmpty) {
      _world = null;
      _rules = const <_RoutedWsRule>[];
      final serverClosing = _closeServer();
      await Future.wait(<Future<void>>[...closingSockets, serverClosing]);
      return;
    }

    _world = world;
    _rules = <_RoutedWsRule>[for (final rule in world.ws) _RoutedWsRule(rule)];
    if (_server == null) {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      if (generation != _generation) {
        await server.close(force: true);
        await Future.wait(closingSockets);
        return;
      }
      _server = server;
      _serverSubscription = server.listen(_handleRequest);
    }
    await Future.wait(closingSockets);
  }

  @override
  List<CockpitWorldRuleState> get ruleStates =>
      List<CockpitWorldRuleState>.unmodifiable(<CockpitWorldRuleState>[
        for (final routed in _rules) routed.toState(),
      ]);

  @override
  int get unmatchedCount => 0;

  @override
  Future<void> dispose() async {
    _generation += 1;
    _world = null;
    _rules = const <_RoutedWsRule>[];
    _pendingUpgrades.clear();
    _cancelTimers();
    final closingSockets = _drainOpenSockets();
    final serverClosing = _closeServer();
    await Future.wait(<Future<void>>[...closingSockets, serverClosing]);
  }

  _RoutedWsRule? _findRule(Uri originalUri) {
    final uriHost = normalizeWorldUriHost(originalUri.host);
    final path = originalUri.path.isEmpty ? '/' : originalUri.path;
    final effectivePort = originalUri.port != 0
        ? originalUri.port
        : (originalUri.isScheme('wss') || originalUri.isScheme('https')
              ? 443
              : 80);
    for (final routed in _rules) {
      if (matchesWorldHost(
            routed.rule.host,
            routed.rule.port,
            uriHost,
            effectivePort,
          ) &&
          routed.matcher.matches(path)) {
        return routed;
      }
    }
    return null;
  }

  Future<void> _handleRequest(HttpRequest request) async {
    final token = _extractToken(request.uri.query);
    final pending = token == null ? null : _pendingUpgrades.remove(token);
    if (pending == null ||
        pending.generation != _generation ||
        DateTime.now().toUtc().difference(pending.createdAt) >
            _pendingUpgradeTtl ||
        !WebSocketTransformer.isUpgradeRequest(request)) {
      request.response.statusCode = HttpStatus.badGateway;
      await request.response.close();
      return;
    }

    final routed = pending.routed;
    routed.hits += 1;
    if (routed.rule.mode == CockpitWorldWsMode.abort) {
      request.response.statusCode = HttpStatus.badGateway;
      await request.response.close();
      return;
    }

    final WebSocket socket;
    try {
      socket = await WebSocketTransformer.upgrade(request);
    } on Object {
      return;
    }

    if (pending.generation != _generation) {
      await _closeSocketSafely(socket);
      return;
    }

    _openSockets.add(socket);
    final socketTimers = <Timer>{};
    var closed = false;

    void cleanup() {
      if (closed) {
        return;
      }
      closed = true;
      for (final timer in socketTimers) {
        timer.cancel();
        _activeTimers.remove(timer);
      }
      socketTimers.clear();
      _openSockets.remove(socket);
    }

    socket.listen(
      (_) {},
      onDone: cleanup,
      onError: (_, _) => cleanup(),
      cancelOnError: true,
    );

    if (routed.rule.mode == CockpitWorldWsMode.script) {
      _scheduleFrame(
        socket: socket,
        generation: pending.generation,
        frames: routed.frames,
        index: 0,
        isClosed: () => closed,
        socketTimers: socketTimers,
      );
    }
  }

  void _scheduleFrame({
    required WebSocket socket,
    required int generation,
    required List<_PreparedWsFrame> frames,
    required int index,
    required bool Function() isClosed,
    required Set<Timer> socketTimers,
  }) {
    if (index >= frames.length || isClosed() || generation != _generation) {
      return;
    }
    final frame = frames[index];

    void emit() {
      if (isClosed() || generation != _generation || socket.closeCode != null) {
        return;
      }
      try {
        socket.add(frame.payload);
      } on Object {
        return;
      }
      _scheduleFrame(
        socket: socket,
        generation: generation,
        frames: frames,
        index: index + 1,
        isClosed: isClosed,
        socketTimers: socketTimers,
      );
    }

    if (frame.delayMs <= 0) {
      scheduleMicrotask(emit);
      return;
    }
    late final Timer timer;
    timer = Timer(Duration(milliseconds: frame.delayMs), () {
      socketTimers.remove(timer);
      _activeTimers.remove(timer);
      emit();
    });
    socketTimers.add(timer);
    _activeTimers.add(timer);
  }

  void _prunePendingUpgrades(DateTime now) {
    final cutoff = now.subtract(_pendingUpgradeTtl);
    _pendingUpgrades.removeWhere(
      (_, entry) =>
          entry.generation != _generation || entry.createdAt.isBefore(cutoff),
    );
    while (_pendingUpgrades.length >= _maxPendingUpgrades) {
      _pendingUpgrades.remove(_pendingUpgrades.keys.first);
    }
  }

  void _cancelTimers() {
    for (final timer in _activeTimers) {
      timer.cancel();
    }
    _activeTimers.clear();
  }

  List<Future<void>> _drainOpenSockets() {
    if (_openSockets.isEmpty) {
      return const <Future<void>>[];
    }
    final sockets = _openSockets.toList(growable: false);
    _openSockets.clear();
    return <Future<void>>[
      for (final socket in sockets) _closeSocketSafely(socket),
    ];
  }

  Future<void> _closeServer() async {
    final subscription = _serverSubscription;
    final server = _server;
    _serverSubscription = null;
    _server = null;
    if (subscription != null) {
      await subscription.cancel();
    }
    if (server != null) {
      await server.close(force: true);
    }
  }

  static String? _extractToken(String rawQuery) {
    if (rawQuery.isEmpty) {
      return null;
    }
    const prefix = '$_tokenQueryParam=';
    final parts = rawQuery.split('&');
    for (var i = parts.length - 1; i >= 0; i -= 1) {
      final part = parts[i];
      if (part.startsWith(prefix)) {
        return part.substring(prefix.length);
      }
    }
    return null;
  }

  static Future<void> _closeSocketSafely(WebSocket socket) async {
    try {
      await socket.close(WebSocketStatus.goingAway);
    } on Object {
      // Peer may have already dropped the connection.
    }
  }
}

final class _RoutedWsRule {
  _RoutedWsRule(this.rule)
    : matcher = CockpitWorldGlobMatcher(rule.path),
      frames = List<_PreparedWsFrame>.unmodifiable(<_PreparedWsFrame>[
        for (final frame in rule.frames)
          _PreparedWsFrame(
            delayMs: frame.delayMs,
            payload:
                frame.text ??
                Uint8List.fromList(base64Decode(frame.bytesBase64!)),
          ),
      ]);

  final CockpitWorldWsRule rule;
  final CockpitWorldGlobMatcher matcher;
  final List<_PreparedWsFrame> frames;
  int hits = 0;

  CockpitWorldRuleState toState() =>
      CockpitWorldRuleState(id: rule.id, transport: 'ws', hits: hits);
}

final class _PreparedWsFrame {
  const _PreparedWsFrame({required this.delayMs, required this.payload});

  final int delayMs;
  final Object payload;
}

final class _PendingWsUpgrade {
  const _PendingWsUpgrade({
    required this.generation,
    required this.routed,
    required this.createdAt,
  });

  final int generation;
  final _RoutedWsRule routed;
  final DateTime createdAt;
}
