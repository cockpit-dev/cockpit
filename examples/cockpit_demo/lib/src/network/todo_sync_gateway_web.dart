import 'todo_sync_contract.dart';
import 'todo_sync_gateway.dart';

/// Web/Wasm-compatible in-process sync gateway that avoids `dart:io`.
final class TodoLoopbackSyncGateway implements TodoSyncGatewayClient {
  TodoLoopbackSyncGateway({
    required TodoSyncPayloadBuilder payloadBuilder,
    TodoSyncFailurePredicate? shouldSimulateFailure,
    TodoSyncBatchHandler? batchHandler,
    String host = '127.0.0.1',
  }) : _payloadBuilder = payloadBuilder,
       _shouldSimulateFailure = shouldSimulateFailure,
       _batchHandler = batchHandler,
       _host = host;

  final TodoSyncPayloadBuilder _payloadBuilder;
  final TodoSyncFailurePredicate? _shouldSimulateFailure;
  final TodoSyncBatchHandler? _batchHandler;
  final String _host;

  @override
  Future<TodoSyncProbeResult> probeHealth() async {
    final endpoint = Uri(scheme: 'http', host: _host, path: '/sync/health');
    final failed = _shouldSimulateFailure?.call() ?? false;
    final payload = failed
        ? const <String, Object?>{
            'status': 'degraded',
            'summary':
                'Simulated relay outage · retry after disabling diagnostics failure mode.',
          }
        : await _payloadBuilder();
    final statusCode = failed ? 503 : 200;
    return TodoSyncProbeResult(
      endpoint: endpoint,
      checkedAt: DateTime.now().toUtc(),
      statusCode: statusCode,
      responseBody: payload,
      summary:
          (payload['summary'] as String?) ??
          'Relay responded with HTTP $statusCode.',
    );
  }

  @override
  Future<TodoSyncBatchResult> syncTasks(TodoSyncBatchRequest request) async {
    final batchHandler = _batchHandler;
    if (batchHandler != null) {
      return batchHandler(request);
    }
    return classifyTodoSyncBatch(
      request,
      simulateFailure: _shouldSimulateFailure?.call() ?? false,
    );
  }

  @override
  Future<void> close() async {}
}
