import 'package:flutter/foundation.dart';

import '../model/todo_sync_conflict.dart';
import 'todo_sync_contract.dart';

export 'todo_sync_gateway_web.dart'
    if (dart.library.io) 'todo_sync_gateway_io.dart';

abstract interface class TodoSyncGatewayClient {
  Future<TodoSyncProbeResult> probeHealth();

  Future<TodoSyncBatchResult> syncTasks(TodoSyncBatchRequest request);

  Future<void> close();
}

@immutable
final class TodoSyncProbeResult {
  const TodoSyncProbeResult({
    required this.endpoint,
    required this.checkedAt,
    required this.statusCode,
    required this.responseBody,
    required this.summary,
  });

  final Uri endpoint;
  final DateTime checkedAt;
  final int statusCode;
  final Map<String, Object?> responseBody;
  final String summary;
}

typedef TodoSyncPayloadBuilder = Future<Map<String, Object?>> Function();
typedef TodoSyncFailurePredicate = bool Function();
typedef TodoSyncBatchHandler =
    Future<TodoSyncBatchResult> Function(TodoSyncBatchRequest request);

/// Shared deterministic sync batch classifier used by both the IO loopback
/// gateway and the Web/Wasm gateway implementation.
TodoSyncBatchResult classifyTodoSyncBatch(
  TodoSyncBatchRequest request, {
  required bool simulateFailure,
}) {
  if (simulateFailure) {
    return TodoSyncBatchResult(
      retryableFailures: request.tasks
          .map(
            (task) => TodoSyncRetryableFailure(
              taskId: task.id,
              summary:
                  'Simulated relay outage · retry after disabling diagnostics failure mode.',
            ),
          )
          .toList(growable: false),
    );
  }

  final succeededTaskIds = <String>[];
  final retryableFailures = <TodoSyncRetryableFailure>[];
  final conflicts = <TodoSyncConflictEntry>[];

  for (final task in request.tasks) {
    final normalizedTitle = task.title.toLowerCase();
    if (task.pendingChanges.contains('resolved_keep_local')) {
      succeededTaskIds.add(task.id);
      continue;
    }
    if (task.pendingChanges.contains('simulate_conflict') ||
        normalizedTitle.contains('conflict')) {
      conflicts.add(
        TodoSyncConflictEntry(
          taskId: task.id,
          conflict: const TodoSyncConflict(
            type: TodoSyncConflictType.concurrentEdit,
            summary: 'Remote notes changed while local title changed.',
            localFields: <String>['title'],
            remoteFields: <String>['notes'],
          ),
        ),
      );
      continue;
    }
    if (task.pendingChanges.contains('simulate_retry') ||
        normalizedTitle.contains('retry')) {
      retryableFailures.add(
        TodoSyncRetryableFailure(
          taskId: task.id,
          summary: 'Relay timed out while syncing ${task.title}.',
        ),
      );
      continue;
    }
    succeededTaskIds.add(task.id);
  }

  return TodoSyncBatchResult(
    succeededTaskIds: succeededTaskIds,
    retryableFailures: retryableFailures,
    conflicts: conflicts,
  );
}
