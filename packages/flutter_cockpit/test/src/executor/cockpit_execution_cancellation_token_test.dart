import 'dart:async';

import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_cockpit/src/executor/cockpit_execution_cancellation_token.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('CockpitExecutionCancellationToken', () {
    test('delay completes normally when token is not cancelled', () async {
      final token = CockpitExecutionCancellationToken();
      await token.delay(const Duration(milliseconds: 5));
      expect(token.isCancelled, isFalse);
      expect(token.reason, isNull);
    });

    test(
      'cancel is idempotent, records first reason, and notifies once',
      () async {
        final token = CockpitExecutionCancellationToken();
        var calls = 0;
        token.addListener(() => calls += 1);
        final onCancelled = token.onCancelled;

        token.cancel('first reason');
        token.cancel('second reason');
        await onCancelled;

        expect(token.isCancelled, isTrue);
        expect(token.reason, 'first reason');
        expect(calls, 1);
        expect(
          () => token.throwIfCancelled(),
          throwsA(
            isA<CockpitExecutionCancelledException>().having(
              (error) => error.reason,
              'reason',
              'first reason',
            ),
          ),
        );
      },
    );

    test(
      'addListener invokes immediately when already cancelled and unregister prevents calls',
      () {
        final token = CockpitExecutionCancellationToken();
        var removedCalls = 0;
        final remove = token.addListener(() => removedCalls += 1);
        remove();
        token.cancel('done');
        expect(removedCalls, 0);

        var lateCalls = 0;
        token.addListener(() => lateCalls += 1);
        expect(lateCalls, 1);
      },
    );

    test('cancelling delay cancels underlying timer immediately', () async {
      final token = CockpitExecutionCancellationToken();
      final stopwatch = Stopwatch()..start();
      final future = token.delay(const Duration(hours: 1));
      token.cancel('abort');

      await expectLater(
        future,
        throwsA(
          isA<CockpitExecutionCancelledException>().having(
            (error) => error.reason,
            'reason',
            'abort',
          ),
        ),
      );
      expect(stopwatch.elapsedMilliseconds, lessThan(200));
    });
  });

  group('InAppCockpitCommandExecutor cooperative cancellation', () {
    test('pre-cancelled token skips executing command handler', () async {
      final registry = CockpitTargetRegistry(routeName: '/home');
      var called = false;
      final executor = InAppCockpitCommandExecutor(
        registry: registry,
        gestureHandler: (_) async {
          called = true;
        },
      );
      final token = CockpitExecutionCancellationToken()
        ..cancel('already stopped');

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'cmd-precancelled',
          commandType: CockpitCommandType.drag,
          parameters: const <String, Object?>{'dx': 10, 'dy': 10},
        ),
        cancellationToken: token,
      );

      expect(called, isFalse);
      expect(result.success, isFalse);
      expect(result.error?.code, 'cancelled');
    });

    test(
      'drains active command cleanup before starting next queued command on cancel',
      () async {
        final registry = CockpitTargetRegistry(routeName: '/home');
        final events = <String>[];
        final cleanupStarted = Completer<void>();
        final firstStarted = Completer<void>();
        final executor = InAppCockpitCommandExecutor(
          registry: registry,
          snapshotProvider: ({options = const CockpitSnapshotOptions()}) =>
              CockpitSnapshot(routeName: '/home'),
          waitTickHandler: (duration) async {
            events.add('waitTick');
          },
          gestureHandler: (action) async {
            if (action.type == CockpitGestureActionType.drag) {
              firstStarted.complete();
              events.add('drag:start');
              await Future<void>.delayed(const Duration(milliseconds: 60));
              cleanupStarted.complete();
              events.add('drag:cleanup-done');
              return;
            }
            events.add('tap:start');
          },
        );
        final firstToken = CockpitExecutionCancellationToken();
        final firstFuture = executor.execute(
          CockpitCommand(
            commandId: 'cmd-drag',
            commandType: CockpitCommandType.drag,
            parameters: const <String, Object?>{'dx': 40, 'dy': 0},
          ),
          cancellationToken: firstToken,
        );
        await firstStarted.future;
        final secondFuture = executor.execute(
          CockpitCommand(
            commandId: 'cmd-second-drag',
            commandType: CockpitCommandType.hover,
            parameters: const <String, Object?>{'x': 10, 'y': 10},
          ),
        );
        firstToken.cancel('user aborted');

        final results = await Future.wait<CockpitCommandResult>(
          <Future<CockpitCommandResult>>[firstFuture, secondFuture],
        );

        expect(results.first.success, isFalse);
        expect(results.first.error?.code, 'cancelled');
        expect(cleanupStarted.isCompleted, isTrue);
        expect(
          events.indexOf('drag:cleanup-done'),
          lessThan(events.indexOf('tap:start')),
          reason: 'Next command must wait for cooperative cleanup drain.',
        );
      },
    );

    test(
      'unblocks queue after bounded drain window when stuck command ignores cancel',
      () async {
        final registry = CockpitTargetRegistry(routeName: '/home');
        final stuck = Completer<void>();
        final secondRan = Completer<void>();
        var callCount = 0;
        final executor = InAppCockpitCommandExecutor(
          registry: registry,
          snapshotProvider: ({options = const CockpitSnapshotOptions()}) =>
              CockpitSnapshot(routeName: '/home'),
          gestureHandler: (_) async {
            callCount += 1;
            if (callCount == 1) {
              await stuck.future;
              return;
            }
            secondRan.complete();
          },
        );
        final stopwatch = Stopwatch()..start();
        final firstFuture = executor.execute(
          CockpitCommand(
            commandId: 'cmd-stuck',
            commandType: CockpitCommandType.drag,
            parameters: const <String, Object?>{'dx': 20, 'dy': 0},
            timeoutMs: 40,
          ),
        );
        final secondFuture = executor.execute(
          CockpitCommand(
            commandId: 'cmd-after-timeout',
            commandType: CockpitCommandType.hover,
            parameters: const <String, Object?>{'x': 10, 'y': 10},
          ),
        );

        final firstResult = await firstFuture;
        expect(firstResult.success, isFalse);
        expect(firstResult.error?.code, 'timeout');
        await secondRan.future;
        await secondFuture;
        // Bounded drain prevents waiting forever while still allowing ~200ms drain.
        expect(stopwatch.elapsedMilliseconds, lessThan(2000));
        stuck.complete();
      },
    );
  });
}
