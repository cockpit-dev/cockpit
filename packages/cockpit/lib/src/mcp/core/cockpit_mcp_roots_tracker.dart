import 'dart:async';

import 'package:dart_mcp/server.dart';

typedef CockpitMcpRootsReader = Future<List<Root>> Function();

final class CockpitMcpRootsTracker {
  CockpitMcpRootsTracker({this.forceFallback = false});

  final bool forceFallback;

  bool _clientSupportsRoots = false;
  bool _disposed = false;
  int _refreshGeneration = 0;
  final List<Root> _nativeRoots = <Root>[];
  final List<Root> _fallbackRoots = <Root>[];
  StreamSubscription<void>? _rootsChangedSubscription;
  final StreamController<void> _changes = StreamController<void>.broadcast();

  Stream<void> get onChanged => _changes.stream;

  bool get fallbackActive => forceFallback || !_clientSupportsRoots;

  bool get clientSupportsRoots => _clientSupportsRoots;

  List<Root> get effectiveRoots {
    final roots = fallbackActive
        ? _fallbackRoots
        : _nativeRoots.followedBy(_fallbackRoots);
    final seenUris = <String>{};
    return List<Root>.unmodifiable(
      roots.where((root) => seenUris.add(root.uri)),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'clientSupportsRoots': clientSupportsRoots,
    'fallbackActive': fallbackActive,
    'roots': effectiveRoots
        .map(
          (root) => <String, Object?>{
            'uri': root.uri,
            if (root.name != null) 'name': root.name!,
          },
        )
        .toList(growable: false),
  };

  Future<void> bind({
    required bool clientSupportsRoots,
    required CockpitMcpRootsReader readRoots,
    Stream<void>? rootsChanged,
  }) async {
    if (_disposed) return;
    final bindGeneration = ++_refreshGeneration;
    final previousSubscription = _rootsChangedSubscription;
    _rootsChangedSubscription = null;
    await previousSubscription?.cancel();
    if (_disposed || bindGeneration != _refreshGeneration) return;
    _clientSupportsRoots = clientSupportsRoots;

    if (!fallbackActive) {
      final applied = await _refresh(readRoots);
      if (!applied || _disposed) return;
      _rootsChangedSubscription = rootsChanged?.listen((_) {
        unawaited(_refresh(readRoots).catchError((Object _) => false));
      });
      return;
    }

    _nativeRoots.clear();
    _notifyChanged();
  }

  void addFallbackRoots(Iterable<Root> roots) {
    var changed = false;
    for (final root in roots) {
      final exists = _fallbackRoots.any(
        (candidate) => candidate.uri == root.uri,
      );
      if (!exists) {
        _fallbackRoots.add(root);
        changed = true;
      }
    }
    if (changed) {
      _notifyChanged();
    }
  }

  void removeFallbackRoots(Iterable<String> uris) {
    final before = _fallbackRoots.length;
    _fallbackRoots.removeWhere((root) => uris.contains(root.uri));
    if (_fallbackRoots.length != before) {
      _notifyChanged();
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _refreshGeneration += 1;
    final subscription = _rootsChangedSubscription;
    _rootsChangedSubscription = null;
    await subscription?.cancel();
    await _changes.close();
  }

  Future<bool> _refresh(CockpitMcpRootsReader readRoots) async {
    final generation = ++_refreshGeneration;
    final roots = await readRoots();
    if (_disposed || generation != _refreshGeneration) {
      return false;
    }
    _nativeRoots
      ..clear()
      ..addAll(roots);
    _notifyChanged();
    return true;
  }

  void _notifyChanged() {
    if (!_disposed && !_changes.isClosed) {
      _changes.add(null);
    }
  }
}
