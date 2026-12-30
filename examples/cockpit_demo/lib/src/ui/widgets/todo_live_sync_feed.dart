import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../l10n/todo_strings.dart';
import '../theme/orbit_todo_theme.dart';
import 'editorial_section.dart';

enum _FeedStatus { connecting, live, offline }

/// Connects to an optional WebSocket endpoint and renders the latest real-time
/// sync notice. Uses `web_socket_channel` so IO, Web, and Wasm builds share a
/// single implementation.
final class TodoLiveSyncFeed extends StatefulWidget {
  const TodoLiveSyncFeed({
    required this.feedUri,
    this.channelFactory,
    super.key,
  });

  final Uri feedUri;
  final WebSocketChannel Function(Uri uri)? channelFactory;

  @override
  State<TodoLiveSyncFeed> createState() => _TodoLiveSyncFeedState();
}

final class _TodoLiveSyncFeedState extends State<TodoLiveSyncFeed> {
  WebSocketChannel? _channel;
  StreamSubscription<Object?>? _subscription;
  _FeedStatus _status = _FeedStatus.connecting;
  String? _latestNotice;

  @override
  void initState() {
    super.initState();
    _connect();
  }

  @override
  void didUpdateWidget(TodoLiveSyncFeed oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.feedUri != widget.feedUri ||
        oldWidget.channelFactory != widget.channelFactory) {
      unawaited(_disconnect());
      _connect();
    }
  }

  @override
  void dispose() {
    unawaited(_disconnect());
    super.dispose();
  }

  void _connect() {
    setState(() {
      _status = _FeedStatus.connecting;
      _latestNotice = null;
    });
    final factory = widget.channelFactory ?? WebSocketChannel.connect;
    late final WebSocketChannel channel;
    try {
      channel = factory(widget.feedUri);
    } on Object catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _status = _FeedStatus.offline;
        _latestNotice = '$error';
      });
      return;
    }

    _channel = channel;
    unawaited(
      channel.ready.then(
        (_) {
          if (!mounted || !identical(_channel, channel)) {
            return;
          }
          setState(() {
            _status = _FeedStatus.live;
          });
        },
        onError: (Object error) {
          if (!mounted || !identical(_channel, channel)) {
            return;
          }
          setState(() {
            _status = _FeedStatus.offline;
            _latestNotice = '$error';
          });
        },
      ),
    );

    _subscription = channel.stream.listen(
      (Object? message) {
        if (!mounted || !identical(_channel, channel)) {
          return;
        }
        setState(() {
          _status = _FeedStatus.live;
          _latestNotice = _formatNotice(message);
        });
      },
      onError: (Object error) {
        if (!mounted || !identical(_channel, channel)) {
          return;
        }
        setState(() {
          _status = _FeedStatus.offline;
          _latestNotice = '$error';
        });
      },
      onDone: () {
        if (!mounted || !identical(_channel, channel)) {
          return;
        }
        setState(() {
          _status = _FeedStatus.offline;
        });
      },
    );
  }

  Future<void> _disconnect() async {
    final subscription = _subscription;
    final channel = _channel;
    _subscription = null;
    _channel = null;
    await Future.wait(<Future<Object?>>[
      if (channel != null) channel.sink.close(),
      if (subscription != null) subscription.cancel(),
    ]);
  }

  String _formatNotice(Object? raw) {
    if (raw is! String) {
      return '$raw';
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<Object?, Object?>) {
        final summary = decoded['summary'] ?? decoded['message'];
        if (summary is String && summary.trim().isNotEmpty) {
          return summary.trim();
        }
      }
    } on FormatException {
      // Plain-text notice.
    }
    return raw;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final strings = TodoStrings.of(context);
    final (statusLabel, accentColor) = switch (_status) {
      _FeedStatus.live => (strings.liveFeedLive, colorScheme.primary),
      _FeedStatus.connecting => (
        strings.liveFeedConnecting,
        colorScheme.tertiary,
      ),
      _FeedStatus.offline => (strings.liveFeedOffline, colorScheme.error),
    };

    return EditorialSection(
      key: const ValueKey<String>('todo-live-sync-feed'),
      leadingAccentColor: accentColor,
      backgroundColor: theme.editorialSurfaceColor,
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(
                strings.liveFeedTitle,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const Spacer(),
              Text(
                statusLabel,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: accentColor,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.6,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            _latestNotice ?? strings.liveFeedWaiting,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colorScheme.onSurfaceVariant,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }
}
