import 'dart:async';

import '../model/todo_task.dart';
import '../network/todo_sync_contract.dart';
import '../network/todo_sync_gateway.dart';

final class TodoSyncMachine {
  TodoSyncMachine({
    required TodoSyncGatewayClient gateway,
    DateTime Function()? clock,
  }) : _gateway = gateway,
       _clock = clock ?? DateTime.now;

  final TodoSyncGatewayClient _gateway;
  final DateTime Function() _clock;
  int _activeCount = 0;
  Future<void>? _tail;

  /// True while a sync batch is executing or queued behind an active batch.
  bool get isSyncing => _activeCount > 0;

  /// Serializes overlapping sync requests so concurrent callers never race
  /// against the gateway with stale revision snapshots.
  Future<TodoSyncRunOutcome> sync({required List<TodoTask> tasks}) {
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    _activeCount += 1;

    Future<TodoSyncRunOutcome> run() async {
      try {
        if (previous != null) {
          await previous.catchError((Object _, StackTrace _) {});
        }
        final result = await _gateway.syncTasks(
          TodoSyncBatchRequest.fromTasks(
            tasks: tasks,
            triggeredAt: _clock().toUtc(),
          ),
        );
        return TodoSyncRunOutcome.fromGatewayResult(result);
      } finally {
        _activeCount -= 1;
        if (identical(_tail, done.future)) {
          _tail = null;
        }
        done.complete();
      }
    }

    return run();
  }
}

final class TodoSyncRunOutcome {
  const TodoSyncRunOutcome({
    required this.succeededTaskIds,
    required this.retryableFailures,
    required this.conflicts,
  });

  final List<String> succeededTaskIds;
  final List<TodoSyncRetryableFailure> retryableFailures;
  final List<TodoSyncConflictEntry> conflicts;

  List<String> get retryableFailureTaskIds => retryableFailures
      .map((failure) => failure.taskId)
      .toList(growable: false);

  bool get hasFailures => retryableFailures.isNotEmpty;
  bool get hasConflicts => conflicts.isNotEmpty;
  int get pendingTaskCount => retryableFailures.length + conflicts.length;

  factory TodoSyncRunOutcome.fromGatewayResult(TodoSyncBatchResult result) {
    return TodoSyncRunOutcome(
      succeededTaskIds: List<String>.unmodifiable(result.succeededTaskIds),
      retryableFailures: List<TodoSyncRetryableFailure>.unmodifiable(
        result.retryableFailures,
      ),
      conflicts: List<TodoSyncConflictEntry>.unmodifiable(result.conflicts),
    );
  }
}
