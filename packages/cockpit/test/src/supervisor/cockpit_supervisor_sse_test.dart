import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/supervisor/cockpit_supervisor_run_event_source.dart';
import 'package:cockpit/src/supervisor/cockpit_supervisor_run_projection.dart';
import 'package:cockpit/src/supervisor/cockpit_supervisor_sse.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:test/test.dart';

void main() {
  test(
    'SSE refreshes replay when a run completes after the first read',
    () async {
      final source = _CompletingRunEventSource();
      final sse = CockpitSupervisorSse(
        source,
        pollInterval: const Duration(milliseconds: 1),
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final served = Completer<void>();
      final subscription = server.listen((request) {
        unawaited(
          sse
              .stream(request, 'runA')
              .then((_) => served.complete(), onError: served.completeError),
        );
      });
      addTearDown(() async {
        await subscription.cancel();
        await server.close(force: true);
      });

      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final request = await client.getUrl(
        Uri.parse('http://127.0.0.1:${server.port}/events?afterSequence=0'),
      );
      final response = await request.close();
      final body = await utf8.decoder.bind(response).join();
      await served.future;

      expect(response.statusCode, HttpStatus.ok);
      expect(response.headers.contentType?.mimeType, 'text/event-stream');
      expect(body, contains('event: run.completed'));
      expect(body, contains('"sequence":1'));
      expect(source.eventReads, 2);
    },
  );

  test(
    'SSE wakes immediately on write notification without polling delay',
    () async {
      final changes = StreamController<void>.broadcast();
      addTearDown(changes.close);
      final source = _CompletingRunEventSource(
        lifecycle: CockpitRunLifecycle.running,
      );
      final sse = CockpitSupervisorSse(
        source,
        heartbeatInterval: const Duration(seconds: 30),
        pollInterval: const Duration(seconds: 30),
        changes: (_) => changes.stream,
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final served = Completer<void>();
      final subscription = server.listen((request) {
        unawaited(
          sse
              .stream(request, 'runA')
              .then((_) => served.complete(), onError: served.completeError),
        );
      });
      addTearDown(() async {
        await subscription.cancel();
        await server.close(force: true);
      });

      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final request = await client.getUrl(
        Uri.parse('http://127.0.0.1:${server.port}/events?afterSequence=0'),
      );
      final response = await request.close();
      final bodyFuture = utf8.decoder.bind(response).join();

      await Future<void>.delayed(const Duration(milliseconds: 20));
      changes.add(null);
      final body = await bodyFuture.timeout(const Duration(seconds: 2));
      await served.future.timeout(const Duration(seconds: 2));

      expect(response.statusCode, HttpStatus.ok);
      expect(body, contains('event: run.completed'));
      expect(source.eventReads, 2);
    },
  );

  test('SSE does not close response when initial replay has a gap', () async {
    final sse = CockpitSupervisorSse(_GapRunEventSource());
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final served = Completer<void>();
    final subscription = server.listen((request) {
      unawaited(() async {
        try {
          await sse.stream(request, 'runA');
          served.completeError(StateError('expected gap exception'));
        } on CockpitApiException {
          request.response.statusCode = HttpStatus.conflict;
          request.response.write('gap');
          await request.response.close();
          served.complete();
        }
      }());
    });
    addTearDown(() async {
      await subscription.cancel();
      await server.close(force: true);
    });

    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final request = await client.getUrl(
      Uri.parse('http://127.0.0.1:${server.port}/events?afterSequence=0'),
    );
    final response = await request.close();
    final body = await utf8.decoder.bind(response).join();
    await served.future;

    expect(response.statusCode, HttpStatus.conflict);
    expect(body, 'gap');
  });
}

final class _CompletingRunEventSource
    implements CockpitSupervisorRunEventSource {
  _CompletingRunEventSource({this.lifecycle = CockpitRunLifecycle.completed});

  final CockpitRunLifecycle lifecycle;
  final terminalEvent = CockpitRunEvent(
    eventId: 'eventA',
    sequence: 1,
    timestamp: DateTime.utc(2026, 8, 7),
    kind: 'run.completed',
    entityKind: CockpitRunEventEntityKind.run,
    projectId: 'projectA',
    workspaceId: 'workspaceA',
    runId: 'runA',
    lifecycle: CockpitRunLifecycle.completed,
    outcome: CockpitRunOutcome.passed,
    stability: CockpitRunStability.stable,
  );

  int eventReads = 0;

  @override
  Future<CockpitSupervisorEventReplay> events(
    String runId,
    int afterSequence,
  ) async {
    eventReads += 1;
    return CockpitSupervisorEventReplay(
      boundary: null,
      events: eventReads == 1
          ? const <CockpitRunEvent>[]
          : <CockpitRunEvent>[terminalEvent],
    );
  }

  @override
  Future<CockpitRunResource> run(String runId) async => CockpitRunResource(
    projectId: 'projectA',
    workspaceId: 'workspaceA',
    runId: 'runA',
    documentKind: CockpitRunDocumentKind.testCase,
    documentId: 'caseA',
    sourceSha256:
        '0000000000000000000000000000000000000000000000000000000000000000',
    lifecycle: lifecycle,
    outcome: lifecycle == CockpitRunLifecycle.completed
        ? CockpitRunOutcome.passed
        : null,
    stability: lifecycle == CockpitRunLifecycle.completed
        ? CockpitRunStability.stable
        : null,
    submittedAt: DateTime.utc(2026, 8, 7),
    startedAt: DateTime.utc(2026, 8, 7, 0, 0, 1),
    finishedAt: lifecycle == CockpitRunLifecycle.completed
        ? DateTime.utc(2026, 8, 7, 0, 0, 2)
        : null,
    caseIds: const <String>['caseA'],
  );

  @override
  Future<int> sequenceForEventId(String runId, String eventId) async => 1;
}

final class _GapRunEventSource implements CockpitSupervisorRunEventSource {
  @override
  Future<CockpitSupervisorEventReplay> events(
    String runId,
    int afterSequence,
  ) async => CockpitSupervisorEventReplay(
    boundary: CockpitEventReplayBoundary(
      requestedAfterSequence: afterSequence,
      earliestAvailableSequence: 10,
      latestAvailableSequence: 20,
    ),
    events: const <CockpitRunEvent>[],
  );

  @override
  Future<CockpitRunResource> run(String runId) => throw UnimplementedError();

  @override
  Future<int> sequenceForEventId(String runId, String eventId) =>
      throw UnimplementedError();
}
