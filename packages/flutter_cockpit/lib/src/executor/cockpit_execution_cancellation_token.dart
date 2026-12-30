import 'dart:async';

final class CockpitExecutionCancelledException implements Exception {
  const CockpitExecutionCancelledException([this.reason]);

  final String? reason;

  @override
  String toString() {
    final detail = reason;
    if (detail == null || detail.isEmpty) {
      return 'CockpitExecutionCancelledException: execution was cancelled.';
    }
    return 'CockpitExecutionCancelledException: $detail';
  }
}

final class CockpitExecutionCancellationToken {
  bool _isCancelled = false;
  String? _reason;
  Completer<void>? _cancelledCompleter;
  final Set<void Function()> _listeners = <void Function()>{};

  bool get isCancelled => _isCancelled;

  String? get reason => _reason;

  Future<void> get onCancelled {
    if (_isCancelled) {
      return Future<void>.value();
    }
    return (_cancelledCompleter ??= Completer<void>()).future;
  }

  void cancel([String? reason]) {
    if (_isCancelled) {
      return;
    }
    _isCancelled = true;
    _reason = reason;
    final completer = _cancelledCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
    if (_listeners.isEmpty) {
      return;
    }
    final listeners = _listeners.toList(growable: false);
    _listeners.clear();
    for (final listener in listeners) {
      listener();
    }
  }

  void throwIfCancelled() {
    if (_isCancelled) {
      throw CockpitExecutionCancelledException(_reason);
    }
  }

  void Function() addListener(void Function() listener) {
    if (_isCancelled) {
      listener();
      return _noop;
    }
    _listeners.add(listener);
    return () => _listeners.remove(listener);
  }

  Future<void> delay(Duration duration) {
    if (_isCancelled) {
      return Future<void>.error(CockpitExecutionCancelledException(_reason));
    }
    final completer = Completer<void>();
    Timer? timer;
    late final void Function() removeListener;
    removeListener = addListener(() {
      timer?.cancel();
      timer = null;
      if (!completer.isCompleted) {
        completer.completeError(CockpitExecutionCancelledException(_reason));
      }
    });
    timer = Timer(duration, () {
      removeListener();
      if (!completer.isCompleted) {
        completer.complete();
      }
    });
    return completer.future;
  }

  static void _noop() {}
}
