import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('captures framework errors, uncaught errors, and debug logs', () {
    final seenLogs = <String?>[];
    final previousDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) {
      seenLogs.add(message);
    };

    final criticalEvents = <CockpitRuntimeEvent>[];
    final observer = CockpitFlutterRuntimeObserver(
      routeNameProvider: () => '/debug',
      onCriticalEvent: criticalEvents.add,
      maxStackTraceLines: 1,
    );
    addTearDown(() {
      observer.dispose();
      debugPrint = previousDebugPrint;
    });

    observer.recordDebugLog('sync started');
    observer.recordUnhandledError(
      StateError('boom'),
      StackTrace.fromString('#0 a\n#1 b'),
    );
    observer.recordFlutterFrameworkError(
      FlutterErrorDetails(
        exception: ArgumentError('bad'),
        stack: StackTrace.fromString('#0 c\n#1 d'),
        library: 'widgets',
      ),
    );

    final all = observer.snapshot(maxEntries: 10);
    final errorsOnly = observer.snapshot(
      maxEntries: 10,
      query: const CockpitRuntimeQuery(onlyErrors: true),
    );

    expect(all.totalEntryCount, 3);
    expect(all.errorCount, 2);
    expect(all.warningCount, 0);
    expect(all.entries.last.routeName, '/debug');
    expect(errorsOnly.totalEntryCount, 2);
    expect(criticalEvents, hasLength(2));
    expect(criticalEvents.every((event) => event.stackTraceTruncated), isTrue);

    debugPrint('forwarded log');
    expect(seenLogs, contains('forwarded log'));
  });

  test('captures plain print output through the diagnostics zone', () async {
    final forwardedPrints = <String>[];
    final observer = CockpitFlutterRuntimeObserver(
      routeNameProvider: () => '/zone',
      captureDebugPrint: false,
    );
    addTearDown(observer.dispose);

    await runZoned(
      () async {
        observer.runWithDiagnosticsZone(() {
          print('plain zone log');
        });
      },
      zoneSpecification: ZoneSpecification(
        print: (self, parent, zone, line) {
          forwardedPrints.add(line);
        },
      ),
    );

    final snapshot = observer.snapshot(maxEntries: 10);

    expect(
      snapshot.entries.any((entry) => entry.message.contains('plain zone log')),
      isTrue,
    );
    expect(forwardedPrints, contains('plain zone log'));
  });

  test(
    'runWithDiagnosticsZone rethrows sync errors without TypeError masking',
    () {
      final observer = CockpitFlutterRuntimeObserver(
        routeNameProvider: () => '/sync',
        captureDebugPrint: false,
      );
      addTearDown(observer.dispose);

      expect(
        () => observer.runWithDiagnosticsZone<int>(() {
          throw const FormatException('bad input');
        }),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'bad input',
          ),
        ),
      );
      expect(observer.snapshot(maxEntries: 10).errorCount, 0);
      expect(observer.runWithDiagnosticsZone<int?>(() => null), isNull);
    },
  );

  test(
    'runWithDiagnosticsZone records async uncaught errors only once',
    () async {
      final previousOnError = FlutterError.onError;
      final forwarded = <FlutterErrorDetails>[];
      FlutterError.onError = forwarded.add;
      final observer = CockpitFlutterRuntimeObserver(
        routeNameProvider: () => '/async',
        captureDebugPrint: false,
      );
      addTearDown(() {
        observer.dispose();
        FlutterError.onError = previousOnError;
      });

      observer.runWithDiagnosticsZone(() {
        scheduleMicrotask(() {
          throw StateError('async boom');
        });
      });
      await Future<void>.delayed(Duration.zero);

      final summary = observer.summarizeRuntimeErrors();
      expect(summary.errorCount, 1);
      expect(summary.hasFatalErrors, isTrue);
      expect(forwarded, hasLength(1));
    },
  );

  test('silent framework errors are warnings and non-fatal', () {
    final criticalEvents = <CockpitRuntimeEvent>[];
    final observer = CockpitFlutterRuntimeObserver(
      routeNameProvider: () => '/silent',
      onCriticalEvent: criticalEvents.add,
      captureDebugPrint: false,
    );
    addTearDown(observer.dispose);

    observer.recordFlutterFrameworkError(
      FlutterErrorDetails(
        exception: StateError('silent diagnostic'),
        silent: true,
        library: 'widgets',
      ),
    );
    observer.recordWarning('native semantics warning', source: 'semantics');

    final summary = observer.summarizeRuntimeErrors();
    expect(criticalEvents, isEmpty);
    expect(summary.errorCount, 0);
    expect(summary.warningCount, 2);
    expect(summary.silentErrorCount, 1);
    expect(summary.hasFatalErrors, isFalse);
  });

  test('classifies RenderFlex overflow diagnostics', () {
    final observer = CockpitFlutterRuntimeObserver(
      routeNameProvider: () => '/overflow',
      captureDebugPrint: false,
    );
    addTearDown(observer.dispose);

    observer.recordFlutterFrameworkError(
      FlutterErrorDetails(
        exception: FlutterError(
          'A RenderFlex overflowed by 42 pixels on the right.',
        ),
        library: 'rendering library',
      ),
    );

    final summary = observer.summarizeRuntimeErrors();
    final event = observer.snapshot(maxEntries: 10).entries.single;
    expect(event.details['isLayoutOverflow'], 'true');
    expect(event.details['category'], 'layoutOverflow');
    expect(summary.layoutOverflowCount, 1);
    expect(summary.hasLayoutOverflow, isTrue);
    expect(summary.hasFatalErrors, isTrue);
  });

  testWidgets(
    'inspectMountedErrorWidgets detects mounted ErrorWidget instances',
    (tester) async {
      expect(inspectMountedErrorWidgets(null), isEmpty);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 120,
              height: 80,
              child: ErrorWidget('exploded widget'),
            ),
          ),
        ),
      );
      final rootElement = tester.binding.rootElement!;
      final mounted = inspectMountedErrorWidgets(rootElement);
      expect(mounted, hasLength(1));
      expect(mounted.single.message, 'exploded widget');
      expect(mounted.single.bounds, isNotNull);
      expect(mounted.single.widgetPath, contains('ErrorWidget'));

      final summary = summarizeRuntimeErrors(rootElement: rootElement);
      expect(summary.errorCount, 0);
      expect(summary.hasFatalErrors, isTrue);
      expect(summary.mountedErrorWidgets, hasLength(1));
    },
  );

  test('retains fatal errors in summarizeRuntimeErrors after log flooding', () {
    final observer = CockpitFlutterRuntimeObserver(
      routeNameProvider: () => '/flood',
      captureDebugPrint: false,
      maxRetainedEvents: 120,
    );
    addTearDown(observer.dispose);

    observer.recordFlutterFrameworkError(
      FlutterErrorDetails(
        exception: FlutterError(
          'A RenderFlex overflowed by 24 pixels on the bottom.',
        ),
        library: 'rendering library',
      ),
    );
    observer.recordUnhandledError(
      StateError('fatal crash'),
      StackTrace.fromString('#0 crash'),
    );

    // Emit well over maxRetainedEvents noisy logs so _events evicts the errors.
    for (var i = 0; i < 200; i += 1) {
      observer.recordDebugLog('noise line $i');
    }

    expect(observer.snapshot(maxEntries: 200).errorCount, 0);

    final summary = observer.summarizeRuntimeErrors();
    expect(summary.errorCount, 2);
    expect(summary.layoutOverflowCount, 1);
    expect(summary.hasFatalErrors, isTrue);
    expect(summary.hasLayoutOverflow, isTrue);
    final messages = summary.errors.map((e) => e.message).toList();
    expect(messages, contains(contains('RenderFlex overflowed')));
    expect(messages, contains(contains('fatal crash')));

    observer.clear();
    final cleared = observer.summarizeRuntimeErrors();
    expect(cleared.errorCount, 0);
    expect(cleared.hasFatalErrors, isFalse);
  });
}
