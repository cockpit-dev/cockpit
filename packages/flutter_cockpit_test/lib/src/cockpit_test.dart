import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:cockpit_test/cockpit_test.dart' as shared_test;

import 'cockpit_native_tester.dart';
import 'cockpit_debug_tools.dart';
import 'cockpit_devtools_profiler.dart';
import 'cockpit_performance_html.dart';
import 'cockpit_performance_archive.dart';
import 'cockpit_performance_html_io.dart'
    if (dart.library.html) 'cockpit_performance_html_web.dart';
import 'cockpit_performance_memory_sampler.dart';
import 'cockpit_performance_memory_sampler_contract.dart';
import 'cockpit_startup_report.dart';
import 'cockpit_timeline_analysis.dart';
import 'cockpit_test_options.dart';
import 'cockpit_watch.dart';
import 'cockpit_vm_debugger.dart';

const Duration _cockpitPerformanceTimeoutGrace = Duration(seconds: 2);

/// Futures cannot be cancelled in Dart. Give an action a short grace period
/// after its public timeout so normal cleanup can finish, then return the
/// timeout instead of hanging the test forever on an uncooperative action.
Future<T> _awaitPerformanceAction<T>(Future<T> action, Duration timeout) async {
  try {
    return await action.timeout(timeout);
  } on TimeoutException catch (timeoutError, timeoutStack) {
    try {
      await action.timeout(_cockpitPerformanceTimeoutGrace);
    } on Object {
      // The action is still running. Attach a terminal listener so a late
      // failure does not become an unhandled asynchronous error after the
      // performance window has already been closed.
      unawaited(
        action.then<void>((_) {}, onError: (Object error, StackTrace stack) {}),
      );
      Error.throwWithStackTrace(timeoutError, timeoutStack);
    }
    Error.throwWithStackTrace(timeoutError, timeoutStack);
  }
}

/// Registers an integration test that runs the real Cockpit in-app executor.
///
/// The application is mounted inside [FlutterCockpitApp], so production code
/// does not need to import Cockpit. The official integration_test binding is
/// initialized automatically and remains the owner of device lifecycle and
/// test result transport.
void cockpitTestWidgets(
  String description, {
  required CockpitTestAppBuilder app,
  required Future<void> Function(CockpitTester tester) body,
  CockpitTestOptions options = const CockpitTestOptions(),
}) {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    description,
    (flutterTester) => runCockpitWidgetTest(
      flutterTester,
      app: app,
      body: body,
      options: options,
    ),
  );
}

@visibleForTesting
Future<void> runCockpitWidgetTest(
  WidgetTester flutterTester, {
  required CockpitTestAppBuilder app,
  required Future<void> Function(CockpitTester tester) body,
  CockpitTestOptions options = const CockpitTestOptions(),
  void Function(Future<void> Function())? registerTearDown,
}) async {
  CockpitTester? cockpit;
  final hadRuntimeBefore = FlutterCockpit.isInitialized;
  var bootstrapped = false;
  var channelHostAttached = false;
  var widgetMounted = false;
  final initialLifecycleState = flutterTester.binding.lifecycleState;
  Future<void> cleanup() async {
    Object? teardownError;
    StackTrace? teardownStack;
    void recordTeardownError(Object error, StackTrace stack) {
      teardownError ??= error;
      teardownStack ??= stack;
    }

    Future<void> runStep(FutureOr<void> Function() step) async {
      try {
        await step();
      } on Object catch (error, stack) {
        recordTeardownError(error, stack);
      }
    }

    final activeCockpit = cockpit;
    if (activeCockpit != null) {
      await runStep(activeCockpit._closeManualPerformanceCaptures);
      await runStep(() => _publishIntegrationReport(activeCockpit.report));
      await runStep(activeCockpit._closePerformanceArchives);
      await runStep(activeCockpit.debugger.close);
      await runStep(activeCockpit.debug.restore);
      await runStep(activeCockpit.native.close);
      await runStep(activeCockpit._pumpQueue.drain);
    }
    if (FlutterCockpit.isInitialized &&
        (activeCockpit?._worldTouched == true ||
            FlutterCockpit.worldController.activeWorld != null)) {
      await runStep(() => FlutterCockpit.worldController.clear(persist: false));
    }
    if (channelHostAttached) {
      await runStep(() => FlutterCockpit.attachPlatformChannelMockHost(null));
    }
    if (widgetMounted) {
      await runStep(() async {
        final binding = flutterTester.binding;
        if (!binding.framesEnabled) {
          binding.handleAppLifecycleStateChanged(
            initialLifecycleState ?? AppLifecycleState.resumed,
          );
        }
        await flutterTester.pumpWidget(const SizedBox.shrink());
        await flutterTester.pump();
      });
    }
    if ((bootstrapped || !hadRuntimeBefore) && FlutterCockpit.isInitialized) {
      await runStep(FlutterCockpit.dispose);
    }
    if (teardownError != null) {
      Error.throwWithStackTrace(teardownError!, teardownStack!);
    }
  }

  (registerTearDown ?? addTearDown)(cleanup);

  final rootKey = GlobalKey<FlutterCockpitRootState>();
  final startupClock = Stopwatch()..start();
  final application = app();
  final appBuildMs = startupClock.elapsed.inMilliseconds;
  FlutterCockpit.bootstrap(options.config);
  bootstrapped = true;
  final channelMockHost = _TestBinaryMessengerMockHost(
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger,
  );
  FlutterCockpit.attachPlatformChannelMockHost(channelMockHost);
  channelHostAttached = true;
  final ownsRuntime =
      application is! FlutterCockpitApp && application is! FlutterCockpitRoot;
  widgetMounted = true;
  await flutterTester.pumpWidget(
    ownsRuntime
        ? FlutterCockpitApp(
            config: options.config,
            ownsRuntime: true,
            rootKey: rootKey,
            child: application,
          )
        : application,
  );
  await flutterTester.pump();
  final firstFrameMs = startupClock.elapsed.inMilliseconds;
  if (options.initialPump > Duration.zero) {
    await flutterTester.runAsync(
      () => Future<void>.delayed(options.initialPump),
    );
    await flutterTester.pump();
  }
  final startup = CockpitStartupReport(
    appMs: appBuildMs,
    firstFrameMs: firstFrameMs,
    readyMs: startupClock.elapsed.inMilliseconds,
  );

  final root = rootKey.currentState ?? _findRoot(flutterTester);
  if (root == null) {
    fail(
      'Cockpit test app did not mount FlutterCockpitRoot. '
      'Return a FlutterCockpitApp or a Flutter widget that the helper can '
      'wrap.',
    );
  }

  final activeCockpit = CockpitTester._(
    flutter: flutterTester,
    root: root,
    options: options,
    startup: startup,
  );
  cockpit = activeCockpit;
  final requiredBuildMode = options.requiredBuildMode;
  if (requiredBuildMode != null &&
      activeCockpit.buildMode != requiredBuildMode.name) {
    fail(
      'This test requires ${requiredBuildMode.name} mode, but the runner '
      'is using ${activeCockpit.buildMode}.',
    );
  }

  await body(activeCockpit);
}

final class _TestBinaryMessengerMockHost
    implements CockpitPlatformChannelMockHost {
  _TestBinaryMessengerMockHost(this._messenger);

  final TestDefaultBinaryMessenger _messenger;

  @override
  void setOutboundHandler(
    String channel,
    CockpitPlatformChannelHandler? handler,
  ) => _messenger.setMockMessageHandler(channel, handler);

  @override
  Future<void> sendInboundMessage(String channel, ByteData? data) {
    final completer = Completer<void>();
    _messenger.handlePlatformMessage(
      channel,
      data,
      (_) => completer.complete(),
    );
    return completer.future;
  }
}

/// Registers a shared platform-neutral scenario on Flutter's official test runner.
void cockpitScenarioWidgets(
  String description, {
  required CockpitTestAppBuilder app,
  required shared_test.CockpitTestScenario scenario,
  CockpitTestOptions options = const CockpitTestOptions(),
}) {
  cockpitTestWidgets(
    description,
    app: app,
    options: options,
    body: (tester) async {
      final result = await const shared_test.CockpitProgrammaticTestRunner()
          .run(
            scenario,
            locale: tester.locale,
            createTester: (_) async => tester,
          );
      if (result.status != shared_test.CockpitTestRunStatus.passed) {
        final error = result.error!;
        fail(
          'Scenario "${scenario.id}" ${result.status.name} (${error.code}): '
          '${error.message}',
        );
      }
    },
  );
}

FlutterCockpitRootState? _findRoot(WidgetTester tester) {
  final finder = find.byType(FlutterCockpitRoot);
  if (finder.evaluate().length != 1) return null;
  return tester.state<FlutterCockpitRootState>(finder);
}

int? _depthBelow(Element element, Element ancestor) {
  if (identical(element, ancestor)) return 0;
  var depth = 0;
  var found = false;
  element.visitAncestorElements((candidate) {
    depth++;
    if (identical(candidate, ancestor)) {
      found = true;
      return false;
    }
    return true;
  });
  return found ? depth : null;
}

void _publishIntegrationReport(Map<String, Object?> report) {
  final binding = WidgetsBinding.instance;
  if (binding is! IntegrationTestWidgetsFlutterBinding) return;
  final existing = binding.reportData ?? <String, dynamic>{};
  binding.reportData = <String, dynamic>{...existing, 'cockpit': report};
}

/// Serializes test-binding frame pumps shared by concurrent Cockpit commands.
///
/// [WidgetTester.pump] is guarded by [TestAsyncUtils]. Remote-style callers
/// may issue more than one command before the first one finishes, so invoking
/// the guarded callback directly would create a cross-zone guard conflict.
/// Keeping the queue here preserves the official test binding while ensuring
/// every pump starts only after the previous one has fully closed its guard.
final class _CockpitTestPumpQueue {
  _CockpitTestPumpQueue(this._testerPump);

  final Future<void> Function(Duration?) _testerPump;
  final Queue<_CockpitQueuedPump> _pending = Queue<_CockpitQueuedPump>();
  bool _active = false;

  Future<void> call([Duration? duration]) {
    final completion = Completer<void>();
    _pending.add(
      _CockpitQueuedPump(
        duration: duration,
        completion: completion,
        zone: Zone.current,
      ),
    );
    _startNext();
    return completion.future;
  }

  void _startNext() {
    if (_active || _pending.isEmpty) return;
    _active = true;
    final task = _pending.removeFirst();
    task.zone
        .run<Future<void>>(
          () => Future<void>.sync(() => _testerPump(task.duration)),
        )
        .then<void>(
          (_) => task.completion.complete(),
          onError: (Object error, StackTrace stackTrace) {
            task.completion.completeError(error, stackTrace);
          },
        )
        .whenComplete(() {
          _active = false;
          scheduleMicrotask(_startNext);
          _drainWaiters();
        });
  }

  final List<Completer<void>> _drainWaitersPending = <Completer<void>>[];

  /// Waits until every queued pump has finished executing. Used by teardown so
  /// a timed-out `watch` cannot leave an in-flight pump racing `pumpWidget`.
  Future<void> drain() {
    if (!_active && _pending.isEmpty) {
      return Future<void>.value();
    }
    final completer = Completer<void>();
    _drainWaitersPending.add(completer);
    return completer.future;
  }

  void _drainWaiters() {
    if (_active || _pending.isNotEmpty) return;
    final waiters = List<Completer<void>>.of(_drainWaitersPending);
    _drainWaitersPending.clear();
    for (final waiter in waiters) {
      waiter.complete();
    }
  }
}

final class _CockpitQueuedPump {
  const _CockpitQueuedPump({
    required this.duration,
    required this.completion,
    required this.zone,
  });

  final Duration? duration;
  final Completer<void> completion;
  final Zone zone;
}

/// A manually delimited performance capture window.
final class CockpitPerformanceCapture {
  CockpitPerformanceCapture._({
    required Future<CockpitPerformanceReport> Function() endAction,
  }) : _endAction = endAction;

  final Future<CockpitPerformanceReport> Function() _endAction;
  Future<CockpitPerformanceReport>? _result;
  bool _endCalled = false;

  /// Ends this window and returns its report. Repeated calls share one result.
  Future<CockpitPerformanceReport> end() {
    _endCalled = true;
    return _result ??= Future<CockpitPerformanceReport>.sync(_endAction);
  }
}

/// One geographic point used by the explicit host/device travel action.
final class CockpitTravelPoint {
  const CockpitTravelPoint({
    required this.latitude,
    required this.longitude,
    this.delay = Duration.zero,
  });

  final double latitude;
  final double longitude;
  final Duration delay;

  Map<String, Object?> toJson() => <String, Object?>{
    'latitude': latitude,
    'longitude': longitude,
    if (delay > Duration.zero) 'delayMs': delay.inMilliseconds,
  };
}

/// A compact, selector-first facade over Cockpit's in-app command executor.
final class CockpitTester
    implements
        shared_test.CockpitTester,
        shared_test.CockpitTestFeatureProvider,
        shared_test.CockpitWorldTestSurface {
  CockpitTester._({
    required this.flutter,
    required this.root,
    required this.options,
    required this.startup,
  }) : native = CockpitNativeTester(
         root,
         defaultTimeout: options.nativeTimeout,
       ) {
    _validateTimeout(options.commandTimeout, name: 'commandTimeout');
    _validateTimeout(options.nativeTimeout, name: 'nativeTimeout');
    _validateTimeout(options.performanceTimeout, name: 'performanceTimeout');
  }

  /// The underlying official Flutter tester for advanced widget assertions.
  final WidgetTester flutter;

  /// A freshly resolved visible application context below [Localizations].
  ///
  /// This avoids test-only keys when an application-owned localization getter
  /// needs a [BuildContext], for example `cockpit.context.t` with slang or
  /// `AppLocalizations.of(cockpit.context)!` with intl. The lookup runs on
  /// every access, so callers must not cache the returned context across
  /// navigation, overlays, or locale changes.
  BuildContext get context {
    final rootElement = root.context as Element;
    Element? resolved;
    var resolvedDepth = 1 << 30;
    for (final element in find.byWidgetPredicate((_) => true).evaluate()) {
      if (!element.mounted) continue;
      final depth = _depthBelow(element, rootElement);
      if (depth == null || element.widget is InheritedWidget) continue;

      var belowLocalizationsScope = false;
      var inheritedBelowLocalizations = false;
      element.visitAncestorElements((ancestor) {
        if (ancestor.widget is Localizations) {
          belowLocalizationsScope = inheritedBelowLocalizations;
          return false;
        }
        // Localizations inserts a Semantics wrapper before its private
        // _LocalizationsScope. Requiring an inherited element between the
        // candidate and Localizations skips that wrapper and guarantees that
        // Localizations.of/localeOf can see the actual resource scope.
        if (ancestor.widget is InheritedWidget) {
          inheritedBelowLocalizations = true;
        }
        return true;
      });
      if (belowLocalizationsScope && depth < resolvedDepth) {
        resolved = element;
        resolvedDepth = depth;
      }
    }
    if (resolved == null) {
      throw StateError(
        'No visible application Localizations boundary was found. '
        'Mount a WidgetsApp, MaterialApp, CupertinoApp, or Localizations '
        'before reading CockpitTester.context.',
      );
    }
    return resolved;
  }

  /// Locale currently applied by the mounted application. This is resolved on
  /// every access so an in-app language switch is visible to the next command.
  @override
  shared_test.CockpitLocaleProfile get locale {
    final current = Localizations.localeOf(context);
    final script = current.scriptCode;
    final region = current.countryCode;
    final tag = <String>[
      current.languageCode,
      if (script != null && script.isNotEmpty) script,
      if (region != null && region.isNotEmpty) region,
    ].join('-');
    return shared_test.CockpitLocaleProfile(tag);
  }

  /// The mounted Cockpit root used by this test.
  final FlutterCockpitRootState root;

  /// The options used to bootstrap this test.
  final CockpitTestOptions options;

  /// App build, first-frame, and initial-ready milestones captured by the
  /// harness before the test body starts.
  final CockpitStartupReport startup;

  /// Supported app-native capture, recording, and viewport controls.
  final CockpitNativeTester native;

  /// The actual Flutter build mode selected by the test runner.
  String get buildMode => kDebugMode
      ? 'debug'
      : kProfileMode
      ? 'profile'
      : 'release';

  /// Flutter visual, timeline, overlay, and animation switches mirrored from
  /// the DevTools controls.
  final CockpitDebugTools debug = CockpitDebugTools();

  /// Lazy Dart VM debugger session for source-aware pause, stack, evaluate,
  /// breakpoint, and Flutter service-extension operations. It is inert unless
  /// a test explicitly calls it and is closed automatically at tear-down.
  late final CockpitVmDebugger debugger = CockpitVmDebugger(
    timeout: options.commandTimeout,
  );

  /// Explicit host/system-plane action facade.
  late final CockpitHostTester host = CockpitHostTester._(this);

  final List<CockpitCommandResult> _results = <CockpitCommandResult>[];
  final List<CockpitWatchResult> _watches = <CockpitWatchResult>[];
  final List<CockpitPerformanceReport> _performances =
      <CockpitPerformanceReport>[];
  final Set<CockpitPerformanceArchive> _performanceArchives =
      <CockpitPerformanceArchive>{};
  final List<CockpitPerformanceCapture> _manualCaptures =
      <CockpitPerformanceCapture>[];
  Future<void>? _unfinishedProfileAction;
  var _worldTouched = false;
  late final _CockpitTestPumpQueue _pumpQueue = _CockpitTestPumpQueue(
    _pumpFrame,
  );

  /// Avoids [LiveTestWidgetsFlutterBinding.pump] deadlocking when a paused,
  /// hidden, or detached lifecycle state disables frame scheduling.
  Future<void> _pumpFrame(Duration? duration) async {
    final binding = flutter.binding;
    if (!binding.framesEnabled && binding is LiveTestWidgetsFlutterBinding) {
      if (duration != null && duration > Duration.zero) {
        await binding.delayed(duration);
      } else {
        await Future<void>.microtask(() {});
      }
      return;
    }
    await flutter.pump(duration);
  }

  /// All captures completed by this tester, in capture order.
  List<CockpitPerformanceReport> get performanceReports =>
      List<CockpitPerformanceReport>.unmodifiable(_currentPerformanceReports());

  /// Opens a JSONL archive for captures that may run longer than an in-memory
  /// report can safely retain. The archive is closed automatically with this
  /// tester; call [CockpitPerformanceArchive.close] early when desired.
  Future<CockpitPerformanceArchive> openPerformanceArchive({
    String? directory,
    String name = 'performance',
    CockpitPerformanceArchiveOptions options =
        const CockpitPerformanceArchiveOptions(),
  }) async {
    final archive = await CockpitPerformanceArchive.open(
      directory: directory,
      name: name,
      options: options,
    );
    _performanceArchives.add(archive);
    return archive;
  }

  @visibleForTesting
  Future<void> closePerformanceResourcesForTesting() async {
    Object? firstError;
    StackTrace? firstStack;
    try {
      await _closeManualPerformanceCaptures();
    } on Object catch (error, stack) {
      firstError ??= error;
      firstStack ??= stack;
    }
    try {
      await _closePerformanceArchives();
    } on Object catch (error, stack) {
      firstError ??= error;
      firstStack ??= stack;
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStack!);
    }
  }

  Future<void> _closePerformanceArchives() async {
    Object? firstError;
    StackTrace? firstStack;
    for (final archive in List<CockpitPerformanceArchive>.of(
      _performanceArchives,
    )) {
      try {
        final info = await archive.close();
        if (info.state == 'failed' || info.errors > 0) {
          throw StateError(
            'Performance archive "${info.manifest}" failed during teardown'
            '${info.reason == null ? '' : ': ${info.reason}'} '
            '(errors: ${info.errors}).',
          );
        }
      } on Object catch (error, stack) {
        firstError ??= error;
        firstStack ??= stack;
      }
    }
    _performanceArchives.clear();
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStack!);
    }
  }

  /// Renders the captures completed by this tester as one offline HTML file.
  ///
  /// The returned string is self-contained and can be written by a custom
  /// host. Use [exportPerformanceHtml] when the test runs on a native target
  /// and a path is more convenient.
  String performanceHtml({String title = 'Cockpit performance'}) {
    final reports = _currentPerformanceReports();
    if (reports.isEmpty) {
      throw StateError('No performance capture has completed.');
    }
    return CockpitPerformanceHtml.renderMany(
      reports,
      title: title,
      startup: startup,
    );
  }

  /// Writes the captures completed by this tester to one standalone HTML
  /// report and returns its absolute path.
  ///
  /// With no [path], a unique file is created under
  /// `build/cockpit/performance/`. The file contains the complete retained
  /// frame and VM timeline data, while the normal integration-test output
  /// remains compact.
  Future<String> exportPerformanceHtml({
    String? path,
    String title = 'Cockpit performance',
  }) async {
    final html = performanceHtml(title: title);
    return writeCockpitPerformanceHtml(html, path: path, title: title);
  }

  /// Returns the complete canonical JSON export for all captures completed by
  /// this tester. This is intentionally separate from [report], whose compact
  /// shape is used for normal integration-test output.
  String performanceJson({String title = 'Cockpit performance'}) {
    final reports = _currentPerformanceReports();
    if (reports.isEmpty) {
      throw StateError('No performance capture has completed.');
    }
    return CockpitPerformanceHtml.fullJson(
      reports,
      title: title,
      startup: startup,
    );
  }

  /// Writes the complete canonical JSON export and returns its absolute path.
  ///
  /// The file keeps every retained frame, event, argument, memory sample,
  /// startup milestone, and explicit retention count. It never writes the
  /// compact normal test result shape.
  Future<String> exportPerformanceJson({
    String? path,
    String title = 'Cockpit performance',
  }) async {
    final json = performanceJson(title: title);
    return writeCockpitPerformanceJson(json, path: path, title: title);
  }

  /// Exports completed captures as a chunked JSONL archive and returns the
  /// manifest path. Use this for multi-hour suites or any report set that is
  /// too large to keep as one JSON document.
  Future<String> exportPerformanceJsonl({
    String? directory,
    String title = 'Cockpit performance',
    CockpitPerformanceArchiveOptions options =
        const CockpitPerformanceArchiveOptions(),
  }) => CockpitPerformanceArchive.exportReports(
    _performances,
    directory: directory,
    name: title,
    options: options,
  );

  /// Writes all retained Perfetto CPU/timeline traces as standalone files and
  /// returns only their absolute paths. A capture must opt into [perfetto].
  Future<List<String>> exportPerformancePerfetto({
    String? directory,
    String title = 'Cockpit performance',
  }) async {
    if (_performances.isEmpty) {
      throw StateError('No performance capture has completed.');
    }
    return writeCockpitPerformancePerfetto(
      _performances,
      directory: directory,
      title: title,
    );
  }

  var _sequence = 0;

  /// Opens a performance capture window that can be closed later with
  /// [CockpitPerformanceCapture.end]. Multiple windows may be opened in one
  /// test, but they are intentionally sequential: a new window cannot start
  /// until the previous one has ended.
  Future<CockpitPerformanceCapture> beginPerformance({
    String name = 'performance',
    CockpitPerformanceMode mode = CockpitPerformanceMode.profile,
    List<String> streams = const <String>['all'],
    bool timeline = true,
    bool memory = true,
    bool vmMemory = true,
    bool cpu = true,
    bool heap = true,
    List<String> allocationClassIds = const <String>[],
    bool perfetto = false,
    Duration sampleEvery = const Duration(milliseconds: 100),
    int maxEvents = 20000,
    int maxCpuSamples = 20000,
    int maxHeapClasses = 200,
    int maxHeapSamples = 2000,
    bool trackBuilds = false,
    bool trackUserBuilds = false,
    bool trackLayouts = false,
    bool trackPaints = false,
    bool trackRebuilds = false,
    bool logs = true,
    bool debug = true,
    int maxRebuildFrames = 2000,
    int maxRebuildEntries = 20000,
    int maxLogs = 2000,
    int maxDebug = 2000,
    List<CockpitPerformancePlugin> plugins = const <CockpitPerformancePlugin>[],
    CockpitPerformanceArchive? archive,
    Duration? timeout,
  }) async {
    final finished = Completer<void>();
    final started = Completer<CockpitPerformanceCapture>();
    late Future<CockpitPerformanceReport> reportFuture;
    final capture = CockpitPerformanceCapture._(
      endAction: () {
        if (!finished.isCompleted) finished.complete();
        return reportFuture;
      },
    );
    _manualCaptures.add(capture);
    reportFuture = profile(
      () => finished.future,
      name: name,
      mode: mode,
      streams: streams,
      timeline: timeline,
      memory: memory,
      vmMemory: vmMemory,
      cpu: cpu,
      heap: heap,
      allocationClassIds: allocationClassIds,
      perfetto: perfetto,
      sampleEvery: sampleEvery,
      maxEvents: maxEvents,
      maxCpuSamples: maxCpuSamples,
      maxHeapClasses: maxHeapClasses,
      maxHeapSamples: maxHeapSamples,
      trackBuilds: trackBuilds,
      trackUserBuilds: trackUserBuilds,
      trackLayouts: trackLayouts,
      trackPaints: trackPaints,
      trackRebuilds: trackRebuilds,
      logs: logs,
      debug: debug,
      maxRebuildFrames: maxRebuildFrames,
      maxRebuildEntries: maxRebuildEntries,
      maxLogs: maxLogs,
      maxDebug: maxDebug,
      plugins: plugins,
      archive: archive,
      timeout: timeout,
      onStarted: () {
        if (!started.isCompleted) started.complete(capture);
      },
    );
    reportFuture.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        if (!started.isCompleted) started.completeError(error, stackTrace);
      },
    );
    return started.future;
  }

  Future<void> _closeManualPerformanceCaptures() async {
    Object? firstError;
    StackTrace? firstStack;
    for (final capture in List<CockpitPerformanceCapture>.of(_manualCaptures)) {
      if (capture._endCalled) continue;
      try {
        await capture.end();
      } on Object catch (error, stack) {
        firstError ??= error;
        firstStack ??= stack;
      }
    }
    _manualCaptures.clear();
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStack!);
    }
  }

  Future<void> _trackProfileAction(Future<void> Function() action) {
    if (_unfinishedProfileAction != null) {
      throw StateError(
        'A previous timed-out performance action is still running. '
        'Wait for it to finish before starting another capture.',
      );
    }
    final completed = Completer<void>();
    final done = completed.future;
    _unfinishedProfileAction = done;
    final future = Future<void>.sync(action);
    unawaited(
      future.then<void>(
        (_) {
          if (!completed.isCompleted) completed.complete();
          if (identical(_unfinishedProfileAction, done)) {
            _unfinishedProfileAction = null;
          }
        },
        onError: (Object error, StackTrace stack) {
          if (!completed.isCompleted) completed.complete();
          if (identical(_unfinishedProfileAction, done)) {
            _unfinishedProfileAction = null;
          }
        },
      ),
    );
    return future;
  }

  late final InAppCockpitCommandExecutor _executor = root.createCommandExecutor(
    platform: options.platform,
    transportType: 'inAppTest',
    // Flutter's test binding needs an explicit frame pump for route pushes,
    // animations, lazy lists, and async state changes. Supplying these hooks
    // keeps the executor's commit/reveal logic identical to the live bridge
    // while making Dart integration tests advance the test clock correctly.
    postActionSettler: _pumpQueue.call,
    waitTickHandler: _pumpQueue.call,
    gestureDelay: _pumpQueue.call,
  );

  /// Describes the live in-app commands and locator strategies available to
  /// this test. The result is generated from the same executor used by the
  /// Cockpit bridge, so platform-specific capabilities stay truthful.
  @override
  Future<CockpitCapabilities> describeCapabilities() {
    return _executor.describeCapabilities();
  }

  @override
  Future<Set<shared_test.CockpitTestFeature>> describeFeatures() async {
    final capabilities = await describeCapabilities();
    return Set<shared_test.CockpitTestFeature>.unmodifiable(
      <shared_test.CockpitTestFeature>{
        if (capabilities.supportsInAppControl)
          shared_test.CockpitTestFeature.inAppControl,
        if (capabilities.supportsFlutterViewCapture)
          shared_test.CockpitTestFeature.flutterViewCapture,
        if (capabilities.supportsNativeScreenCapture)
          shared_test.CockpitTestFeature.nativeScreenCapture,
        if (capabilities.supportsHostAutomation)
          shared_test.CockpitTestFeature.hostAutomation,
        if (capabilities.supportsViewportResize)
          shared_test.CockpitTestFeature.viewportResize,
        shared_test.CockpitTestFeature.performanceCapture,
        shared_test.CockpitTestFeature.world,
        if (capabilities.supportedCommands.contains(
          CockpitCommandType.inspectStyle,
        ))
          shared_test.CockpitTestFeature.inspectStyle,
        if (options.hostCommand != null)
          shared_test.CockpitTestFeature.visualComparison,
        if (capabilities.supportedCommands.contains(
          CockpitCommandType.assertNoRuntimeErrors,
        ))
          shared_test.CockpitTestFeature.runtimeErrors,
      },
    );
  }

  /// A compact report suitable for integration_test's JSON result payload.
  Map<String, Object?> get report {
    final failures = _results.where((result) => !result.success).toList();
    final performances = _currentPerformanceReports();
    return <String, Object?>{
      'commands': _results.length,
      'startup': startup.toJson(),
      if (failures.isNotEmpty) 'failures': failures.length,
      if (_results.isNotEmpty)
        'steps': _results
            .map(
              (result) => <String, Object?>{
                'id': result.commandId,
                'type': result.commandType.name,
                'ms': result.durationMs,
                if (!result.success && result.error != null)
                  'error': result.error!.code,
                if (result.artifacts.isNotEmpty)
                  'artifacts': result.artifacts
                      .map((artifact) => artifact.relativePath)
                      .toList(growable: false),
              },
            )
            .toList(growable: false),
      if (_watches.isNotEmpty)
        'watches': _watches
            .map(
              (watch) => <String, Object?>{
                'samples': watch.samples,
                'changes': watch.changes.length,
                'endedBy': watch.endedBy,
                'ms': watch.elapsed.inMilliseconds,
              },
            )
            .toList(growable: false),
      if (performances.isNotEmpty)
        'performance': performances
            .map(
              (performance) => <String, Object?>{
                if (performance.stepId != null) 'step': performance.stepId,
                'mode': performance.mode.jsonValue,
                'build': performance.buildMode,
                'summary': performance.summary.toJson(),
                'frames': performance.frames.length,
                'events': performance.events.length,
                if (performance.archive != null)
                  'stream': performance.archive!.toJson(),
                if (performance.memory != null)
                  'memory': <String, Object?>{
                    'source': performance.memory!.source,
                    'samples': performance.memory!.samples.length,
                    'peak': performance.memory!.summary.processPeakBytes,
                    'delta': performance.memory!.summary.deltaRssBytes,
                    if (performance.memory!.droppedSamples > 0)
                      'dropped': performance.memory!.droppedSamples,
                  },
                if (performance.droppedFrames > 0 ||
                    performance.droppedEvents > 0 ||
                    performance.invalidFrames > 0 ||
                    performance.invalidEvents > 0)
                  'dropped': <String, Object?>{
                    if (performance.droppedFrames > 0)
                      'frames': performance.droppedFrames,
                    if (performance.droppedEvents > 0)
                      'events': performance.droppedEvents,
                    if (performance.invalidFrames > 0)
                      'badFrames': performance.invalidFrames,
                    if (performance.invalidEvents > 0)
                      'badEvents': performance.invalidEvents,
                  },
                if (performance.timelineSource != null)
                  'source': performance.timelineSource,
                if (performance.devTools != null)
                  'devtools': <String, Object?>{
                    'state': performance.devTools!.state,
                    if (performance.devTools!.cpu != null)
                      'cpu': performance.devTools!.cpu!.sampleCount,
                    if (performance.devTools!.heap != null)
                      'heap': performance.devTools!.heap!.classes.length,
                    if (performance.devTools!.gc != null)
                      'gc': <String, Object?>{
                        'n': performance.devTools!.gc!.eventCount,
                        if (performance.devTools!.gc!.timedCount > 0)
                          'timed': performance.devTools!.gc!.timedCount,
                        if (performance.devTools!.gc!.p90PauseUs > 0)
                          'p90': performance.devTools!.gc!.p90PauseUs,
                      },
                    if (performance.devTools!.gpu != null)
                      'gpu': performance.devTools!.gpu!.events,
                    if (performance.devTools!.isolate != null)
                      'isolate': <String, Object?>{
                        if (performance.devTools!.isolate!.beforeAll.isNotEmpty)
                          'before':
                              performance.devTools!.isolate!.beforeAll.length,
                        if (performance.devTools!.isolate!.afterAll.isNotEmpty)
                          'after':
                              performance.devTools!.isolate!.afterAll.length,
                        if (performance.devTools!.isolate!.events.isNotEmpty)
                          'events':
                              performance.devTools!.isolate!.events.length,
                        if (performance.devTools!.isolate!.droppedBefore > 0 ||
                            performance.devTools!.isolate!.droppedAfter > 0 ||
                            performance.devTools!.isolate!.droppedEvents > 0)
                          'dropped': <String, Object?>{
                            if (performance.devTools!.isolate!.droppedBefore >
                                0)
                              'before':
                                  performance.devTools!.isolate!.droppedBefore,
                            if (performance.devTools!.isolate!.droppedAfter > 0)
                              'after':
                                  performance.devTools!.isolate!.droppedAfter,
                            if (performance.devTools!.isolate!.droppedEvents >
                                0)
                              'events':
                                  performance.devTools!.isolate!.droppedEvents,
                          },
                      },
                    if (performance.devTools!.timeline != null)
                      'timeline': <String, Object?>{
                        'recorder': performance.devTools!.timeline!.recorder,
                        if (performance
                            .devTools!
                            .timeline!
                            .availableStreams
                            .isNotEmpty)
                          'available': performance
                              .devTools!
                              .timeline!
                              .availableStreams
                              .length,
                        if (performance
                            .devTools!
                            .timeline!
                            .recordedStreams
                            .isNotEmpty)
                          'recorded': performance
                              .devTools!
                              .timeline!
                              .recordedStreams
                              .length,
                      },
                    if (performance.devTools!.display != null)
                      'display': <String, Object?>{
                        if (performance.devTools!.display!.refreshRateHz !=
                            null)
                          'hz': performance.devTools!.display!.refreshRateHz,
                        if (performance.devTools!.display!.frameBudgetUs !=
                            null) ...<String, Object?>{
                          'bud': performance.devTools!.display!.frameBudgetUs,
                          'budgetMs':
                              performance.devTools!.display!.frameBudgetUs! /
                              1000.0,
                        },
                      },
                    if (performance.devTools!.rebuild != null)
                      'rebuild': <String, Object?>{
                        'frames': performance.devTools!.rebuild!.frames.length,
                        'widgets': performance.devTools!.rebuild!.totals.length,
                        if (performance.devTools!.rebuild!.unresolvedLocations >
                            0)
                          'unknown': performance
                              .devTools!
                              .rebuild!
                              .unresolvedLocations,
                        if (performance.devTools!.rebuild!.droppedFrames > 0 ||
                            performance.devTools!.rebuild!.droppedEntries > 0)
                          'dropped': <String, Object?>{
                            if (performance.devTools!.rebuild!.droppedFrames >
                                0)
                              'frames':
                                  performance.devTools!.rebuild!.droppedFrames,
                            if (performance.devTools!.rebuild!.droppedEntries >
                                0)
                              'entries':
                                  performance.devTools!.rebuild!.droppedEntries,
                          },
                      },
                    if (performance.devTools!.vm != null)
                      'vm': <String, Object?>{
                        if (performance.devTools!.vm!.operatingSystem != null)
                          'os': performance.devTools!.vm!.operatingSystem,
                        if (performance.devTools!.vm!.targetCpu != null)
                          'cpu': performance.devTools!.vm!.targetCpu,
                        if (performance.devTools!.vm!.isolateCount != null)
                          'isolates': performance.devTools!.vm!.isolateCount,
                      },
                    if (performance.devTools!.vmMemory != null)
                      'vmem': <String, Object?>{
                        if (performance.devTools!.vmMemory!.before != null)
                          'before': performance
                              .devTools!
                              .vmMemory!
                              .before!
                              .root
                              .sizeBytes,
                        if (performance.devTools!.vmMemory!.after != null)
                          'after': performance
                              .devTools!
                              .vmMemory!
                              .after!
                              .root
                              .sizeBytes,
                      },
                    if (performance.devTools!.allocationTraces.isNotEmpty)
                      'alloc': performance.devTools!.allocationTraces.length,
                    if (performance.devTools!.logs.isNotEmpty ||
                        performance.devTools!.droppedLogs > 0)
                      'logs': <String, Object?>{
                        if (performance.devTools!.logs.isNotEmpty)
                          'n': performance.devTools!.logs.length,
                        if (performance.devTools!.droppedLogs > 0)
                          'dropped': performance.devTools!.droppedLogs,
                      },
                    if (performance.devTools!.debug.isNotEmpty ||
                        performance.devTools!.droppedDebug > 0)
                      'debug': <String, Object?>{
                        if (performance.devTools!.debug.isNotEmpty)
                          'n': performance.devTools!.debug.length,
                        if (performance.devTools!.droppedDebug > 0)
                          'dropped': performance.devTools!.droppedDebug,
                      },
                    if (performance.devTools!.perfetto != null)
                      'perfetto': <String, Object?>{
                        if (performance.devTools!.perfetto!.cpu != null)
                          'cpu': true,
                        if (performance.devTools!.perfetto!.timeline != null)
                          'timeline': true,
                      },
                  },
                if (performance.plugins.isNotEmpty)
                  'plugins': performance.plugins
                      .map(
                        (plugin) => <String, Object?>{
                          'id': plugin.id,
                          'state': plugin.state,
                          if (plugin.reason != null) 'why': plugin.reason,
                          if (plugin.eventCount > 0) 'n': plugin.eventCount,
                          if (plugin.spanCount > 0) 'span': plugin.spanCount,
                          if (plugin.durationUs > 0) 'dur': plugin.durationUs,
                          if (plugin.dropped > 0) 'drop': plugin.dropped,
                          if (plugin.invalid > 0) 'bad': plugin.invalid,
                          if (plugin.truncated > 0) 'trunc': plugin.truncated,
                        },
                      )
                      .toList(growable: false),
              },
            )
            .toList(growable: false),
    };
  }

  /// Refreshes archive metadata without copying any retained event arrays.
  ///
  /// A profile attaches the archive snapshot that was available when that
  /// capture ended. The writer may still be flushing at that point, so report
  /// exports resolve the current state by manifest path before rendering or
  /// serializing. This keeps an HTML/JSON export truthful after a caller
  /// explicitly closes an archive.
  List<CockpitPerformanceReport> _currentPerformanceReports() {
    if (_performances.isEmpty || _performanceArchives.isEmpty) {
      return List<CockpitPerformanceReport>.of(_performances, growable: false);
    }
    final current = <String, CockpitPerformanceArchiveInfo>{};
    for (final archive in _performanceArchives) {
      final info = archive.info;
      current[info.manifest] = info;
    }
    return <CockpitPerformanceReport>[
      for (final report in _performances)
        if (report.archive case final archived?)
          report.copyWithArchive(current[archived.manifest] ?? archived)
        else
          report,
    ];
  }

  /// Profiles one action using Flutter's engine frame timings and, when
  /// supported by the platform, the official integration-test VM timeline.
  /// Native targets also collect low-overhead process RSS samples by default;
  /// web keeps the metric unavailable instead of substituting a fake value.
  /// [sampleEvery] controls native RSS sampling frequency. [streams] and
  /// [timeline] control VM timeline collection, while [maxEvents] bounds
  /// retained VM events so long captures stay predictable in memory.
  /// [vmMemory] collects the VM Service process-memory tree before and after
  /// the action. It is independent from [memory], which samples platform RSS.
  /// [allocationClassIds] enables real VM allocation call-stack tracing for
  /// selected class ids from a previous heap profile. It is intentionally
  /// opt-in because tracing allocations changes VM profiling overhead.
  /// [perfetto] retains the VM's original Perfetto CPU/timeline payload for a
  /// complete offline export. The compact test result contains metadata only.
  /// Set [trackBuilds], [trackUserBuilds], [trackLayouts], or [trackPaints]
  /// only for diagnostic captures that need per-widget or per-render-object
  /// timeline spans. These flags add measurable tracing overhead and are
  /// restored to their previous values when the capture ends.
  /// [trackRebuilds] enables Flutter's real `Flutter.RebuiltWidgets` VM
  /// extension event stream. It retains frame-level counts and source
  /// locations, and restores the extension state after the capture. Use it
  /// when rebuild attribution is needed; it is intentionally opt-in because
  /// the framework instrumentation has measurable overhead.
  /// [maxRebuildFrames] and [maxRebuildEntries] bound rebuild retention while
  /// keeping the newest frame evidence available.
  /// [logs] and [debug] retain bounded VM Logging and Debug stream events. They
  /// are enabled by default because the VM already emits these notifications;
  /// set them to false for a capture that must exclude runtime event evidence.
  ///
  /// The bounded report is placed in
  /// [IntegrationTestWidgetsFlutterBinding.reportData] under
  /// `cockpit.performance.<name>`. Without an archive it includes the
  /// retained frame/event window; with an archive the result is a compact
  /// projection and the manifest/chunks are the lossless source of truth.
  /// The value returned to normal test output is the compact summary exposed
  /// by [report].
  @override
  Future<CockpitPerformanceReport> profile(
    Future<void> Function() action, {
    String name = 'performance',
    CockpitPerformanceMode mode = CockpitPerformanceMode.profile,
    List<String> streams = const <String>['all'],
    bool timeline = true,
    bool memory = true,
    bool vmMemory = true,
    bool cpu = true,
    bool heap = true,
    List<String> allocationClassIds = const <String>[],
    bool perfetto = false,
    Duration sampleEvery = const Duration(milliseconds: 100),
    int maxEvents = 20000,
    int maxCpuSamples = 20000,
    int maxHeapClasses = 200,
    int maxHeapSamples = 2000,
    bool trackBuilds = false,
    bool trackUserBuilds = false,
    bool trackLayouts = false,
    bool trackPaints = false,
    bool trackRebuilds = false,
    bool logs = true,
    bool debug = true,
    int maxRebuildFrames = 2000,
    int maxRebuildEntries = 20000,
    int maxLogs = 2000,
    int maxDebug = 2000,
    List<CockpitPerformancePlugin> plugins = const <CockpitPerformancePlugin>[],
    CockpitPerformanceArchive? archive,
    Duration? timeout,
    void Function()? onStarted,
  }) async {
    final normalizedName = name.trim();
    if (normalizedName.isEmpty) {
      throw ArgumentError.value(name, 'name', 'Must not be empty.');
    }
    if (streams.isEmpty) {
      throw ArgumentError.value(streams, 'streams', 'Must not be empty.');
    }
    if (sampleEvery <= Duration.zero || sampleEvery.inMilliseconds < 1) {
      throw ArgumentError.value(
        sampleEvery,
        'sampleEvery',
        'Must be positive.',
      );
    }
    if (maxEvents < 1 || maxEvents > 200000) {
      throw ArgumentError.value(
        maxEvents,
        'maxEvents',
        'Must be between 1 and 200000.',
      );
    }
    if (maxCpuSamples < 1 || maxCpuSamples > 50000) {
      throw ArgumentError.value(
        maxCpuSamples,
        'maxCpuSamples',
        'Must be between 1 and 50000.',
      );
    }
    if (maxHeapClasses < 1 || maxHeapClasses > 1000) {
      throw ArgumentError.value(
        maxHeapClasses,
        'maxHeapClasses',
        'Must be between 1 and 1000.',
      );
    }
    if (maxHeapSamples < 1 || maxHeapSamples > 10000) {
      throw ArgumentError.value(
        maxHeapSamples,
        'maxHeapSamples',
        'Must be between 1 and 10000.',
      );
    }
    if (maxRebuildFrames < 1 || maxRebuildFrames > 10000) {
      throw ArgumentError.value(
        maxRebuildFrames,
        'maxRebuildFrames',
        'Must be between 1 and 10000.',
      );
    }
    if (maxRebuildEntries < 1 || maxRebuildEntries > 1000000) {
      throw ArgumentError.value(
        maxRebuildEntries,
        'maxRebuildEntries',
        'Must be between 1 and 1000000.',
      );
    }
    if (maxLogs < 1 || maxLogs > 100000) {
      throw ArgumentError.value(
        maxLogs,
        'maxLogs',
        'Must be between 1 and 100000.',
      );
    }
    if (maxDebug < 1 || maxDebug > 100000) {
      throw ArgumentError.value(
        maxDebug,
        'maxDebug',
        'Must be between 1 and 100000.',
      );
    }
    final normalizedAllocationClassIds = allocationClassIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList(growable: false);
    if (normalizedAllocationClassIds.length > 20) {
      throw ArgumentError.value(
        allocationClassIds,
        'allocationClassIds',
        'Must contain no more than 20 class ids.',
      );
    }
    final effectiveTimeout = timeout ?? options.performanceTimeout;
    _validateTimeout(effectiveTimeout, name: 'timeout');
    if (_unfinishedProfileAction != null) {
      throw StateError(
        'A previous timed-out performance action is still running. '
        'Wait for it to finish before starting another capture.',
      );
    }
    final collector = FlutterCockpit.binding.performanceCollector;
    if (collector.isRunning) {
      throw StateError('Another performance capture is already running.');
    }
    final collectTimeline = timeline || perfetto;
    var canTraceTimeline = collectTimeline && !kIsWeb;
    if (canTraceTimeline) {
      canTraceTimeline = await _hasVmService();
    }
    final retainedTimelineEvents = <CockpitPerformanceEvent>[];
    var timelineDroppedEvents = 0;
    var timelineInvalidEvents = 0;
    var timelineNewGcCount = 0;
    var timelineOldGcCount = 0;
    dynamic timelineData;
    Timer? timelineTimer;
    Future<void>? timelinePoll;
    String? archiveCaptureId;
    CockpitPerformanceFrameListener? frameListener;
    CockpitPerformanceMemorySampler? memorySampler;
    CockpitPerformanceMemoryReport? memoryReport;
    var profilerStarted = false;
    var profilerWindowStarted = false;
    var profilerWindowEnded = false;
    var collectorStarted = false;
    var pluginWindowStarted = false;
    var memorySamplerStopped = false;
    var profilerFinished = false;
    var reportFinalized = false;
    final instrumentation = _PerformanceInstrumentation();
    final pluginCapture = FlutterCockpit.binding.performancePlugins.capture(
      additional: plugins,
      // In streaming mode the archive sink receives every accepted event,
      // while this in-memory list remains bounded by the same compact report
      // budget. This prevents plugin events from recreating the OOM path that
      // the archive is meant to avoid.
      maxEvents: maxEvents,
      onEvent: archive?.addEvent,
    );
    late final CockpitDevToolsProfiler devToolsProfiler;
    Future<void> drainTimeline() async {
      if (archive == null || !canTraceTimeline) return;
      final raw = await devToolsProfiler.drainTimeline();
      if (raw.isEmpty) return;
      final parsed = _parsePerformanceTimeline(
        // The drain returns bare event maps, while the parser accepts the
        // timeline document shape used by both VM and binding captures.
        <String, Object?>{'traceEvents': raw},
        maxEvents: raw.length,
      );
      timelineInvalidEvents += parsed.invalidEvents;
      timelineNewGcCount += parsed.newGenGcCount ?? 0;
      timelineOldGcCount += parsed.oldGenGcCount ?? 0;
      for (final event in parsed.events) {
        archive.addEvent(event);
        if (retainedTimelineEvents.length < maxEvents) {
          retainedTimelineEvents.add(event);
        } else {
          timelineDroppedEvents += 1;
        }
      }
    }

    Future<void> pollTimeline() async {
      final current = timelinePoll;
      if (current != null) return current;
      final operation = drainTimeline();
      timelinePoll = operation;
      try {
        await operation;
      } finally {
        if (identical(timelinePoll, operation)) timelinePoll = null;
      }
    }

    devToolsProfiler = CockpitDevToolsProfiler(
      timeout: effectiveTimeout < const Duration(seconds: 3)
          ? effectiveTimeout
          : const Duration(seconds: 3),
      maxCpuSamples: maxCpuSamples,
      maxHeapClasses: maxHeapClasses,
      maxHeapSamples: maxHeapSamples,
      maxRebuildFrames: maxRebuildFrames,
      maxRebuildEntries: maxRebuildEntries,
      maxLogEvents: maxLogs,
      maxDebugEvents: maxDebug,
      onIsolateEvent: archive?.addIsolate,
      onLogEvent: archive?.addLog,
      onDebugEvent: archive?.addDebug,
      onHeapSample: archive?.addHeap,
    );
    try {
      await pluginCapture.start();
      instrumentation.enable(
        trackBuilds: trackBuilds,
        trackUserBuilds: trackUserBuilds,
        trackLayouts: trackLayouts,
        trackPaints: trackPaints,
      );
      profilerStarted = true;
      await devToolsProfiler.start(
        cpu: cpu,
        heap: heap,
        timeline: timeline || perfetto,
        vmMemory: vmMemory,
        perfetto: perfetto,
        trackRebuilds: trackRebuilds,
        logs: logs,
        debug: debug,
        allocationClassIds: normalizedAllocationClassIds,
        heapSampleEvery: sampleEvery,
        timelineStreams: List<String>.unmodifiable(streams),
        streamTimeline: archive != null && canTraceTimeline,
      );
      await devToolsProfiler.beginWindow();
      profilerWindowStarted = true;
      collector.start(mode: mode);
      collectorStarted = true;
      void onFrame(CockpitPerformanceFrame frame) {
        archive?.addFrame(frame);
      }

      if (archive != null) {
        frameListener = onFrame;
        collector.addFrameListener(onFrame);
      }
      pluginCapture.beginWindow();
      pluginWindowStarted = true;
      memorySampler = memory
          ? createCockpitPerformanceMemorySampler(
              interval: sampleEvery,
              onSample: archive?.addMemory,
            )
          : null;
      memorySampler?.start();
      onStarted?.call();
      if (archive != null) {
        archiveCaptureId = archive.beginCapture(
          id: normalizedName,
          startedAt: collector.startedAt,
        );
      }
      var timelineSource = collectTimeline
          ? kIsWeb
                ? 'unavailable:web'
                : canTraceTimeline
                ? 'vm'
                : 'unavailable:vm'
          : null;
      if (archive != null && canTraceTimeline) {
        timelineTimer = Timer.periodic(
          archive.options.pollEvery,
          (_) => unawaited(pollTimeline()),
        );
      }
      try {
        if (canTraceTimeline) {
          if (archive != null) {
            final run = _trackProfileAction(action);
            await _awaitPerformanceAction(run, effectiveTimeout);
          } else {
            final integrationBinding =
                IntegrationTestWidgetsFlutterBinding.ensureInitialized();
            final traced = integrationBinding.traceTimeline(
              () => _trackProfileAction(action),
              streams: List<String>.unmodifiable(streams),
            );
            timelineData = await _awaitPerformanceAction(
              traced,
              effectiveTimeout,
            );
          }
          timelineSource = 'vm';
        } else {
          final run = _trackProfileAction(action);
          await _awaitPerformanceAction(run, effectiveTimeout);
        }
      } finally {
        timelineTimer?.cancel();
        timelineTimer = null;
        try {
          await pollTimeline();
        } on Object {
          // A disconnected VM must not prevent frame/plugin cleanup.
        }
        if (collectorStarted && collector.isRunning) {
          collector.endWindow();
        }
        if (pluginWindowStarted) {
          pluginCapture.endWindow();
        }
        if (!memorySamplerStopped) {
          memoryReport = memorySampler?.stop();
          memorySamplerStopped = true;
        }
        if (profilerWindowStarted && !profilerWindowEnded) {
          await devToolsProfiler.endWindow();
          profilerWindowEnded = true;
        }
        final parsed = archive != null && canTraceTimeline
            ? _ParsedPerformanceTimeline(
                events: retainedTimelineEvents,
                invalidEvents: timelineInvalidEvents,
                droppedEvents: timelineDroppedEvents,
                newGenGcCount: timelineNewGcCount == 0
                    ? null
                    : timelineNewGcCount,
                oldGenGcCount: timelineOldGcCount == 0
                    ? null
                    : timelineOldGcCount,
              )
            : _parsePerformanceTimeline(timelineData, maxEvents: maxEvents);
        // traceTimeline returns a potentially very large raw document. Drop
        // the source graph before DevTools finalization and report encoding so
        // those phases cannot overlap with the parser's bounded projection.
        timelineData = null;
        // An archive receives plugin events while the measured window is
        // active. Its report is still a bounded projection, but the plugin
        // projection must not inherit the VM timeline's remaining budget:
        // when the VM list is full, passing zero here used to remove every
        // plugin event from the report and falsely mark those already-archived
        // events as dropped. Keep the plugin capture's own retention policy
        // independent in streaming mode, then apply one deterministic report
        // budget after both sources are available.
        final pluginEvents = await pluginCapture.stop(
          // The final report budget is applied by [_boundPerformanceEvents]
          // after VM and plugin events are merged. Giving the plugin the
          // timeline's remaining budget here makes collection order affect
          // plugin stats (and can report false plugin drops), especially when
          // the VM timeline already filled the bound.
          maxEvents: maxEvents,
        );
        final bounded = _boundPerformanceEvents(
          timeline: parsed.events,
          plugins: pluginEvents,
          maxEvents: maxEvents,
        );
        final mergedEvents = bounded.events;
        CockpitDevToolsProfile? devTools;
        try {
          devTools = await devToolsProfiler.finish(
            cpu: cpu,
            heap: heap,
            timeline: collectTimeline,
            vmMemory: vmMemory,
            perfetto: perfetto,
            events: mergedEvents,
          );
        } finally {
          profilerFinished = true;
        }
        final report = collector.stop(
          events: mergedEvents,
          timelineSource: timelineSource,
          stepId: normalizedName,
          newGenGcCount: parsed.newGenGcCount,
          oldGenGcCount: parsed.oldGenGcCount,
          droppedEvents:
              parsed.droppedEvents +
              bounded.droppedTimelineEvents +
              bounded.droppedPluginEvents +
              pluginCapture.retentionDrops,
          invalidEvents: parsed.invalidEvents,
          memory: memoryReport,
          devTools: devTools,
          plugins: pluginCapture.stats(),
        );
        reportFinalized = true;
        var completedReport = report;
        if (archive != null && archiveCaptureId != null) {
          archive.endCapture(archiveCaptureId, report);
          await archive.flush();
          final info = archive.info;
          if (info.state == 'failed' || info.errors > 0) {
            throw StateError(
              'Performance archive "${info.manifest}" failed to export'
              '${info.reason == null ? '' : ': ${info.reason}'} '
              '(errors: ${info.errors}).',
            );
          }
          completedReport = report.copyWithArchive(info, retainSamples: false);
        }
        _performances.add(completedReport);
        final binding =
            IntegrationTestWidgetsFlutterBinding.ensureInitialized();
        final existing = binding.reportData ?? <String, dynamic>{};
        final resultPayload = completedReport.toJson();
        if (archive != null) {
          // The archive is the lossless source of truth for long captures.
          // Keep integration_test's in-memory result compact so serializing a
          // multi-hour run cannot duplicate hundreds of thousands of frames
          // and events at teardown. Callers can read the manifest/chunks or
          // use exportPerformance* for the complete data set.
          resultPayload.remove('frames');
          resultPayload.remove('events');
        }
        binding.reportData = <String, dynamic>{
          ...existing,
          'cockpit.performance.$normalizedName': resultPayload,
        };
      }
    } finally {
      // Release any unparsed trace document even when action or finalization
      // fails before the normal report path can clear it.
      timelineData = null;
      timelineTimer?.cancel();
      timelineTimer = null;
      if (!reportFinalized) {
        try {
          await pollTimeline();
        } on Object {
          // Best effort: a disconnected VM cannot be drained during teardown.
        }
        if (collectorStarted && collector.isRunning) {
          try {
            collector.endWindow();
          } on Object {
            // The collector is detached again below when possible.
          }
        }
        if (pluginWindowStarted) {
          try {
            pluginCapture.endWindow();
          } on Object {
            // Plugin cleanup below still runs even if the window was closed.
          }
        }
        if (!memorySamplerStopped) {
          try {
            memorySampler?.stop();
          } on Object {
            // A sampler failure must never mask the original test failure.
          }
          memorySamplerStopped = true;
        }
        if (profilerWindowStarted && !profilerWindowEnded) {
          try {
            await devToolsProfiler.endWindow();
          } on Object {
            // The profiler's finish/close path remains best effort.
          }
          profilerWindowEnded = true;
        }
        if (profilerStarted && !profilerFinished) {
          try {
            await devToolsProfiler.finish(
              cpu: cpu,
              heap: heap,
              timeline: collectTimeline,
              vmMemory: vmMemory,
              perfetto: perfetto,
            );
          } on Object {
            // Preserve the setup/action exception that caused teardown.
          }
          profilerFinished = true;
        }
        if (collectorStarted && collector.isRunning) {
          try {
            collector.stop(stepId: normalizedName);
          } on Object {
            // Nothing else can be safely recovered from a failed collector.
          }
        }
      }
      final listener = frameListener;
      if (listener != null) collector.removeFrameListener(listener);
      instrumentation.restore();
      if (pluginCapture.isRunning) {
        try {
          await pluginCapture.stop();
        } on Object {
          // Plugin cleanup is diagnostic and must not mask the test failure.
        }
      }
    }
    return _performances.last;
  }

  Future<bool> _hasVmService() async {
    try {
      final info = await developer.Service.getInfo();
      return info.serverUri != null;
    } catch (_) {
      return false;
    }
  }

  /// Executes a fully specified Cockpit command.
  @override
  Future<CockpitCommandExecution> execute(
    CockpitCommand command, {
    bool? check,
  }) async {
    final effectiveCommand = _withTimeout(command);
    final execution = await _executor.executeWithArtifacts(effectiveCommand);
    _results.add(execution.result);
    try {
      FlutterCockpit.binding.sessionController.recordCommandResult(
        effectiveCommand,
        execution.result,
      );
    } on StateError {
      // The command result remains available in the tester report even when
      // the application session has already closed during asynchronous work.
    }
    if (options.pumpAfterCommand) {
      await _pumpQueue.call();
    }
    if (check ?? options.failFast) {
      _checkSuccess(effectiveCommand, execution.result);
    }
    return execution;
  }

  @override
  Future<CockpitCommandExecution> tap(
    Object? target, {
    Offset? at,
    PointerDeviceKind device = PointerDeviceKind.touch,
    int buttons = kPrimaryButton,
    Duration? timeout,
    CockpitCapturePolicy capture = CockpitCapturePolicy.none,
  }) {
    _validateTargetOrPoint(target, at, 'tap');
    _validateOptionalOffset(at, 'at');
    _validateButtons(buttons);
    return _run(
      CockpitCommandType.tap,
      target: target,
      timeout: timeout,
      capturePolicy: capture,
      parameters: <String, Object?>{
        ..._pointerParameters(device: device, buttons: buttons),
        'x': ?at?.dx,
        'y': ?at?.dy,
      },
    );
  }

  /// Moves a mouse pointer into a target without pressing a button. This is
  /// useful for desktop/web hover menus, tooltips, and hover animations.
  Future<CockpitCommandExecution> hover(
    Object? target, {
    Offset? at,
    PointerDeviceKind device = PointerDeviceKind.mouse,
    Duration? timeout,
  }) {
    _validateTargetOrPoint(target, at, 'hover');
    _validateOptionalOffset(at, 'at');
    return _run(
      CockpitCommandType.hover,
      target: target,
      timeout: timeout,
      parameters: <String, Object?>{
        ..._pointerParameters(device: device),
        'x': ?at?.dx,
        'y': ?at?.dy,
      },
    );
  }

  /// Dispatches real mouse or trackpad wheel signals at a target position.
  ///
  /// [delta] is applied once per event. Use [steps] for a bounded sequence of
  /// wheel ticks; this keeps continuous scrolling deterministic without
  /// retaining an unbounded event stream.
  Future<CockpitCommandExecution> wheel({
    Object? target,
    required Offset delta,
    int steps = 1,
    Duration interval = Duration.zero,
    Offset? at,
    PointerDeviceKind device = PointerDeviceKind.mouse,
    Duration? timeout,
  }) {
    _validateMovement(delta, 'delta');
    if (steps < 1 || steps > 1000) {
      throw ArgumentError.value(steps, 'steps', 'Must be between 1 and 1000.');
    }
    if (interval < Duration.zero) {
      throw ArgumentError.value(interval, 'interval', 'Must not be negative.');
    }
    _validateOptionalOffset(at, 'at');
    return _run(
      CockpitCommandType.wheel,
      target: target,
      timeout: timeout,
      parameters: <String, Object?>{
        'dx': delta.dx,
        'dy': delta.dy,
        if (steps != 1) 'steps': steps,
        if (interval > Duration.zero) 'intervalMs': interval.inMilliseconds,
        'x': ?at?.dx,
        'y': ?at?.dy,
        'deviceKind': device.name,
      },
    );
  }

  @override
  Future<CockpitCommandExecution> type(
    String value, {
    required Object into,
    Duration? timeout,
  }) => _run(
    CockpitCommandType.enterText,
    target: into,
    timeout: timeout,
    parameters: <String, Object?>{'text': value},
  );

  @override
  Future<CockpitCommandExecution> clear(Object target, {Duration? timeout}) =>
      _run(CockpitCommandType.eraseText, target: target, timeout: timeout);

  /// Copies the selected or complete value from an editable target. When no
  /// target is supplied, Cockpit uses the currently focused text input.
  Future<CockpitCommandExecution> copy({Object? from, Duration? timeout}) =>
      _run(CockpitCommandType.copyText, target: from, timeout: timeout);

  /// Pastes the platform/in-app clipboard value into an editable target.
  Future<CockpitCommandExecution> paste(Object target, {Duration? timeout}) =>
      _run(CockpitCommandType.pasteText, target: target, timeout: timeout);

  /// Gives focus to an editable target without changing its value.
  @override
  Future<CockpitCommandExecution> focus(Object target, {Duration? timeout}) =>
      _run(CockpitCommandType.focusTextInput, target: target, timeout: timeout);

  /// Sets text, selection, and/or the IME composing range using the same
  /// editing path as the live Cockpit bridge. Omit [text] to change only
  /// selection or composing state.
  Future<CockpitCommandExecution> setTextEditingValue(
    Object target, {
    String? text,
    int? selectionBase,
    int? selectionExtent,
    int? composingBase,
    int? composingExtent,
    bool requestFocus = true,
    bool clearExisting = false,
    Duration? timeout,
  }) {
    if (text == null &&
        selectionBase == null &&
        selectionExtent == null &&
        composingBase == null &&
        composingExtent == null &&
        !clearExisting) {
      throw ArgumentError(
        'setTextEditingValue requires text, selection, or clearExisting.',
      );
    }
    if (selectionBase != null && selectionBase < 0) {
      throw ArgumentError.value(selectionBase, 'selectionBase');
    }
    if (selectionExtent != null && selectionExtent < 0) {
      throw ArgumentError.value(selectionExtent, 'selectionExtent');
    }
    if (composingBase != null && composingBase < 0) {
      throw ArgumentError.value(composingBase, 'composingBase');
    }
    if (composingExtent != null && composingExtent < 0) {
      throw ArgumentError.value(composingExtent, 'composingExtent');
    }
    return _run(
      CockpitCommandType.setTextEditingValue,
      target: target,
      timeout: timeout,
      parameters: <String, Object?>{
        'text': ?text,
        'selectionBase': ?selectionBase,
        'selectionExtent': ?selectionExtent,
        'composingBase': ?composingBase,
        'composingExtent': ?composingExtent,
        'requestFocus': requestFocus,
        if (clearExisting) 'clearExisting': true,
      },
    );
  }

  /// Selects a UTF-16 range in an editable target.
  Future<CockpitCommandExecution> selectText(
    Object target, {
    required int start,
    required int end,
    Duration? timeout,
  }) {
    if (start < 0 || end < 0) {
      throw ArgumentError('Text selection offsets must be non-negative.');
    }
    return setTextEditingValue(
      target,
      selectionBase: start,
      selectionExtent: end,
      timeout: timeout,
    );
  }

  /// Sends a key-down event to the focused Flutter focus tree.
  Future<CockpitCommandExecution> keyDown(
    String logicalKey, {
    String? physicalKey,
    String? character,
    bool allowUnhandled = false,
    Duration? timeout,
  }) => _keyEvent(
    CockpitCommandType.sendKeyDownEvent,
    logicalKey,
    physicalKey: physicalKey,
    character: character,
    allowUnhandled: allowUnhandled,
    timeout: timeout,
  );

  /// Sends a key-up event to the focused Flutter focus tree.
  Future<CockpitCommandExecution> keyUp(
    String logicalKey, {
    String? physicalKey,
    String? character,
    bool allowUnhandled = false,
    Duration? timeout,
  }) => _keyEvent(
    CockpitCommandType.sendKeyUpEvent,
    logicalKey,
    physicalKey: physicalKey,
    character: character,
    allowUnhandled: allowUnhandled,
    timeout: timeout,
  );

  /// Sends a keyboard chord while keeping modifier keys pressed.
  ///
  /// All keys except the last are sent as key-down events, the last key is
  /// sent as a complete key event, and modifiers are released in reverse
  /// order even when one step fails. This mirrors a real shortcut such as
  /// `ControlLeft+KeyS` without requiring callers to manage pressed state.
  Future<List<CockpitCommandExecution>> hotkey(
    Iterable<String> keys, {
    Duration? timeout,
  }) async {
    final normalized = keys
        .map((key) => key.trim())
        .where((key) => key.isNotEmpty)
        .toList(growable: false);
    if (normalized.length < 2) {
      throw ArgumentError.value(
        keys,
        'keys',
        'A hotkey requires at least one modifier and one key.',
      );
    }

    final results = <CockpitCommandExecution>[];
    final pressed = <String>[];
    try {
      for (final key in normalized.take(normalized.length - 1)) {
        final result = await _keyEvent(
          CockpitCommandType.sendKeyDownEvent,
          key,
          timeout: timeout,
          allowUnhandled: true,
          check: false,
        );
        results.add(result);
        if (!result.result.success) break;
        pressed.add(key);
      }
      if (pressed.length == normalized.length - 1) {
        results.add(
          await _keyEvent(
            CockpitCommandType.sendKeyEvent,
            normalized.last,
            timeout: timeout,
            check: false,
          ),
        );
      }
    } finally {
      for (final key in pressed.reversed) {
        try {
          results.add(
            await _keyEvent(
              CockpitCommandType.sendKeyUpEvent,
              key,
              timeout: timeout,
              allowUnhandled: true,
              check: false,
            ),
          );
        } on Object {
          // Keep releasing remaining modifiers; the primary hotkey failure
          // remains authoritative and cleanup errors must not mask it.
        }
      }
    }
    if (options.failFast) {
      final failed = results.where((result) => !result.result.success);
      if (failed.isNotEmpty) {
        final result = failed.first.result;
        fail(
          'Cockpit hotkey failed'
          '${result.error == null ? '' : ': ${result.error!.message}'}',
        );
      }
    }
    return List.unmodifiable(results);
  }

  Future<CockpitCommandExecution> _keyEvent(
    CockpitCommandType type,
    String logicalKey, {
    String? physicalKey,
    String? character,
    Duration? timeout,
    bool allowUnhandled = false,
    bool? check,
  }) {
    final key = logicalKey.trim();
    if (key.isEmpty) {
      throw ArgumentError.value(logicalKey, 'logicalKey');
    }
    return _run(
      type,
      timeout: timeout,
      check: check,
      parameters: <String, Object?>{
        'logicalKey': key,
        'physicalKey': ?physicalKey,
        'character': ?character,
        if (allowUnhandled) 'allowUnhandled': true,
      },
    );
  }

  /// Performs a real long-press on a resolved Flutter target.
  Future<CockpitCommandExecution> longPress(
    Object? target, {
    Duration duration = const Duration(milliseconds: 600),
    Offset? at,
    PointerDeviceKind device = PointerDeviceKind.touch,
    int buttons = kPrimaryButton,
    Duration? timeout,
  }) {
    _validateTargetOrPoint(target, at, 'longPress');
    _validateGestureDuration(duration, 'duration');
    _validateOptionalOffset(at, 'at');
    _validateButtons(buttons);
    return _run(
      CockpitCommandType.longPress,
      target: target,
      timeout: timeout,
      parameters: <String, Object?>{
        'durationMs': duration.inMilliseconds,
        ..._pointerParameters(device: device, buttons: buttons),
        'x': ?at?.dx,
        'y': ?at?.dy,
      },
    );
  }

  /// Performs a real double-tap on a resolved Flutter target.
  Future<CockpitCommandExecution> doubleTap(
    Object? target, {
    Duration interval = const Duration(milliseconds: 90),
    Offset? at,
    PointerDeviceKind device = PointerDeviceKind.touch,
    int buttons = kPrimaryButton,
    Duration? timeout,
  }) {
    _validateTargetOrPoint(target, at, 'doubleTap');
    _validateGestureDuration(interval, 'interval');
    _validateOptionalOffset(at, 'at');
    _validateButtons(buttons);
    return _run(
      CockpitCommandType.doubleTap,
      target: target,
      timeout: timeout,
      parameters: <String, Object?>{
        'intervalMs': interval.inMilliseconds,
        ..._pointerParameters(device: device, buttons: buttons),
        'x': ?at?.dx,
        'y': ?at?.dy,
      },
    );
  }

  /// Performs a real drag with hit-tested pointer events.
  Future<CockpitCommandExecution> drag({
    Object? target,
    required Offset delta,
    Offset? at,
    Duration duration = const Duration(milliseconds: 220),
    Duration? hold,
    int? moveEvents,
    PointerDeviceKind device = PointerDeviceKind.touch,
    int buttons = kPrimaryButton,
    Duration? timeout,
  }) {
    _validateTargetOrPoint(target, at, 'drag');
    _validateMovement(delta, 'delta');
    _validateOptionalOffset(at, 'at');
    _validateGestureDuration(duration, 'duration');
    if (hold != null) _validateGestureDuration(hold, 'hold');
    _validateMoveEvents(moveEvents);
    _validateButtons(buttons);
    return _run(
      CockpitCommandType.drag,
      target: target,
      timeout: timeout,
      parameters: <String, Object?>{
        'dx': delta.dx,
        'dy': delta.dy,
        'x': ?at?.dx,
        'y': ?at?.dy,
        'durationMs': duration.inMilliseconds,
        'holdDurationMs': ?hold?.inMilliseconds,
        'moveEventCount': ?moveEvents,
        ..._pointerParameters(device: device, buttons: buttons),
      },
    );
  }

  /// Drags one resolved target to another resolved target.
  ///
  /// This is intended for reorderable lists, kanban drops, and other
  /// target-to-target interactions where deriving a pixel delta in test code
  /// would be brittle. Both selectors are resolved against the same live
  /// Flutter tree; the in-app executor computes the hit-tested drop point.
  Future<CockpitCommandExecution> dragTo({
    required Object from,
    required Object to,
    String placement = 'center',
    String axis = 'auto',
    Duration duration = const Duration(milliseconds: 220),
    Duration? hold,
    int? moveEvents,
    PointerDeviceKind device = PointerDeviceKind.touch,
    int buttons = kPrimaryButton,
    Duration? timeout,
  }) {
    _validateDropPlacement(placement);
    _validateDropAxis(axis);
    _validateGestureDuration(duration, 'duration');
    if (hold != null) _validateGestureDuration(hold, 'hold');
    _validateMoveEvents(moveEvents);
    _validateButtons(buttons);
    final destination = _locator(to);
    if (destination == null) {
      throw ArgumentError.value(
        to,
        'to',
        'A destination selector is required.',
      );
    }
    return _run(
      CockpitCommandType.drag,
      target: from,
      timeout: timeout,
      parameters: <String, Object?>{
        'toLocator': destination.toJson(),
        'dropPlacement': placement,
        'dropAxis': axis,
        'durationMs': duration.inMilliseconds,
        'holdDurationMs': ?hold?.inMilliseconds,
        'moveEventCount': ?moveEvents,
        ..._pointerParameters(device: device, buttons: buttons),
      },
    );
  }

  /// Performs a fling-like drag using the requested velocity profile.
  Future<CockpitCommandExecution> fling({
    Object? target,
    required Offset delta,
    required double velocity,
    Offset? at,
    Duration? duration,
    int? moveEvents,
    PointerDeviceKind device = PointerDeviceKind.touch,
    int buttons = kPrimaryButton,
    Duration? timeout,
  }) {
    _validateTargetOrPoint(target, at, 'fling');
    _validateMovement(delta, 'delta');
    _validateOptionalOffset(at, 'at');
    if (!velocity.isFinite || velocity <= 0) {
      throw ArgumentError.value(velocity, 'velocity', 'Must be positive.');
    }
    final effectiveDuration =
        duration ??
        Duration(
          milliseconds: (delta.distance / velocity * 1000).round().clamp(
            16,
            1200,
          ),
        );
    _validateGestureDuration(effectiveDuration, 'duration');
    _validateMoveEvents(moveEvents);
    _validateButtons(buttons);
    return _run(
      CockpitCommandType.fling,
      target: target,
      timeout: timeout,
      parameters: <String, Object?>{
        'dx': delta.dx,
        'dy': delta.dy,
        'velocity': velocity,
        'x': ?at?.dx,
        'y': ?at?.dy,
        'durationMs': effectiveDuration.inMilliseconds,
        'moveEventCount': ?moveEvents,
        ..._pointerParameters(device: device, buttons: buttons),
      },
    );
  }

  /// Swipes in one direction across the selected target.
  Future<CockpitCommandExecution> swipe({
    Object? target,
    required AxisDirection direction,
    double distance = 0.82,
    Duration duration = const Duration(milliseconds: 200),
    Offset? at,
    int? moveEvents,
    PointerDeviceKind device = PointerDeviceKind.touch,
    int buttons = kPrimaryButton,
    Duration? timeout,
  }) {
    _validateTargetOrPoint(target, at, 'swipe');
    _validateOptionalOffset(at, 'at');
    if (!distance.isFinite || distance < 0.15 || distance > 0.95) {
      throw ArgumentError.value(
        distance,
        'distance',
        'Must be between 0.15 and 0.95.',
      );
    }
    _validateGestureDuration(duration, 'duration');
    _validateMoveEvents(moveEvents);
    _validateButtons(buttons);
    return _run(
      CockpitCommandType.swipe,
      target: target,
      timeout: timeout,
      parameters: <String, Object?>{
        'direction': direction.name,
        'distanceFactor': distance,
        'durationMs': duration.inMilliseconds,
        'x': ?at?.dx,
        'y': ?at?.dy,
        'moveEventCount': ?moveEvents,
        ..._pointerParameters(device: device, buttons: buttons),
      },
    );
  }

  /// Performs a two-pointer pinch or spread gesture.
  Future<CockpitCommandExecution> pinch({
    Object? target,
    required double scale,
    double startSpan = 56,
    Offset? at,
    Duration duration = const Duration(milliseconds: 220),
    int? moveEvents,
    PointerDeviceKind device = PointerDeviceKind.touch,
    Duration? timeout,
  }) {
    _validateTargetOrPoint(target, at, 'pinch');
    _validateOptionalOffset(at, 'at');
    if (!scale.isFinite || scale <= 0 || scale == 1) {
      throw ArgumentError.value(
        scale,
        'scale',
        'Must be positive and different from 1.',
      );
    }
    _validatePositiveFinite(startSpan, 'startSpan');
    _validateGestureDuration(duration, 'duration');
    _validateMoveEvents(moveEvents);
    return _run(
      CockpitCommandType.pinchZoom,
      target: target,
      timeout: timeout,
      parameters: <String, Object?>{
        'scale': scale,
        'startSpan': startSpan,
        'durationMs': duration.inMilliseconds,
        'x': ?at?.dx,
        'y': ?at?.dy,
        'moveEventCount': ?moveEvents,
        ..._pointerParameters(device: device),
      },
    );
  }

  /// Rotates a target by [radians] using two pointers.
  Future<CockpitCommandExecution> rotate({
    Object? target,
    required double radians,
    double startSpan = 56,
    Offset? at,
    Duration duration = const Duration(milliseconds: 220),
    int? moveEvents,
    PointerDeviceKind device = PointerDeviceKind.touch,
    Duration? timeout,
  }) {
    _validateTargetOrPoint(target, at, 'rotate');
    _validateOptionalOffset(at, 'at');
    if (!radians.isFinite || radians == 0) {
      throw ArgumentError.value(radians, 'radians', 'Must be non-zero.');
    }
    _validatePositiveFinite(startSpan, 'startSpan');
    _validateGestureDuration(duration, 'duration');
    _validateMoveEvents(moveEvents);
    return _run(
      CockpitCommandType.rotate,
      target: target,
      timeout: timeout,
      parameters: <String, Object?>{
        'rotationRadians': radians,
        'startSpan': startSpan,
        'durationMs': duration.inMilliseconds,
        'x': ?at?.dx,
        'y': ?at?.dy,
        'moveEventCount': ?moveEvents,
        ..._pointerParameters(device: device),
      },
    );
  }

  /// Performs a one-pointer pan, optionally combined with scale and rotation.
  Future<CockpitCommandExecution> panZoom({
    Object? target,
    Offset pan = Offset.zero,
    double scale = 1,
    double rotation = 0,
    Offset? at,
    Duration duration = const Duration(milliseconds: 180),
    int? moveEvents,
    PointerDeviceKind device = PointerDeviceKind.touch,
    Duration? timeout,
  }) {
    _validateTargetOrPoint(target, at, 'panZoom');
    _validateOptionalOffset(at, 'at');
    if (!pan.dx.isFinite || !pan.dy.isFinite) {
      throw ArgumentError.value(pan, 'pan', 'Must contain finite coordinates.');
    }
    if (!scale.isFinite || scale <= 0) {
      throw ArgumentError.value(scale, 'scale', 'Must be positive.');
    }
    if (pan == Offset.zero && scale == 1 && rotation == 0) {
      throw ArgumentError('panZoom requires pan, scale, or rotation.');
    }
    if (!rotation.isFinite) {
      throw ArgumentError.value(rotation, 'rotation', 'Must be finite.');
    }
    _validateGestureDuration(duration, 'duration');
    _validateMoveEvents(moveEvents);
    return _run(
      CockpitCommandType.panZoom,
      target: target,
      timeout: timeout,
      parameters: <String, Object?>{
        'panDx': pan.dx,
        'panDy': pan.dy,
        'scale': scale,
        'rotationRadians': rotation,
        'durationMs': duration.inMilliseconds,
        'x': ?at?.dx,
        'y': ?at?.dy,
        'moveEventCount': ?moveEvents,
        ..._pointerParameters(device: device),
      },
    );
  }

  /// Executes an explicit pointer sequence. Every pointer must be released.
  Future<CockpitCommandExecution> multiTouch(
    CockpitMultiTouchSequence sequence, {
    Object? target,
    Offset? at,
    Duration? timeout,
  }) {
    _validateTargetOrPoint(target, at, 'multiTouch');
    _validateOptionalOffset(at, 'at');
    _validateMultiTouch(sequence);
    return _run(
      CockpitCommandType.multiTouch,
      target: target,
      timeout: timeout,
      parameters: <String, Object?>{
        'sequence': sequence.toJson(),
        'x': ?at?.dx,
        'y': ?at?.dy,
      },
    );
  }

  /// Moves a slider or other incrementable control forward by one step.
  Future<CockpitCommandExecution> increase(
    Object target, {
    Duration? timeout,
  }) => _run(CockpitCommandType.increase, target: target, timeout: timeout);

  /// Moves a slider or other decrementable control backward by one step.
  Future<CockpitCommandExecution> decrease(
    Object target, {
    Duration? timeout,
  }) => _run(CockpitCommandType.decrease, target: target, timeout: timeout);

  /// Reveals a target through every mounted scrollable ancestor without
  /// invoking a mutation action.
  Future<CockpitCommandExecution> showOnScreen(
    Object target, {
    Duration? timeout,
  }) => _run(CockpitCommandType.showOnScreen, target: target, timeout: timeout);

  @override
  Future<CockpitCommandExecution> press(
    CockpitTextInputAction action, {
    Object? target,
    Duration? timeout,
  }) => _run(
    CockpitCommandType.sendTextInputAction,
    target: target,
    timeout: timeout,
    parameters: <String, Object?>{'inputAction': action.name},
  );

  @override
  Future<CockpitCommandExecution> scroll(
    Object target, {
    String? direction,
    String? align,
    double? offset,
    Object? scrollLocator,
    int? maxScrolls,
    Duration? timeout,
  }) {
    final parameters = <String, Object?>{};
    if (direction != null) parameters['direction'] = direction;
    if (align != null) parameters['revealAlignment'] = align;
    if (offset != null) parameters['revealOffsetPx'] = offset;
    if (scrollLocator != null) {
      parameters['scrollLocator'] = _locator(scrollLocator)!.toJson();
    }
    if (maxScrolls != null) parameters['maxScrolls'] = maxScrolls;
    return _run(
      CockpitCommandType.scrollUntilVisible,
      target: target,
      timeout: timeout,
      parameters: parameters,
    );
  }

  @override
  Future<CockpitCommandExecution> waitForUi({
    bool network = false,
    Duration? timeout,
  }) => _run(
    network
        ? CockpitCommandType.waitForNetworkIdle
        : CockpitCommandType.waitForUiIdle,
    timeout: timeout,
  );

  /// Waits until a target is present, or absent when [absent] is true.
  @override
  Future<CockpitCommandExecution> waitFor(
    Object target, {
    bool absent = false,
    Duration? timeout,
  }) => _run(
    CockpitCommandType.waitFor,
    target: target,
    timeout: timeout,
    parameters: <String, Object?>{if (absent) 'absent': true},
  );

  /// Waits for a named route and its route-ready targets to be mounted.
  Future<CockpitCommandExecution> waitForRoute(
    String route, {
    Duration? timeout,
  }) => _run(
    CockpitCommandType.waitFor,
    target: CockpitLocator(route: route),
    timeout: timeout,
  );

  Future<CockpitCommandExecution> back({Duration? timeout}) =>
      _run(CockpitCommandType.back, timeout: timeout);

  Future<CockpitCommandExecution> dismiss({Duration? timeout}) =>
      _run(CockpitCommandType.dismiss, timeout: timeout);

  Future<CockpitCommandExecution> dismissKeyboard({Duration? timeout}) =>
      _run(CockpitCommandType.dismissKeyboard, timeout: timeout);

  @override
  Future<CockpitCommandExecution> expectVisible(
    Object target, {
    Duration? timeout,
  }) =>
      _run(CockpitCommandType.assertVisible, target: target, timeout: timeout);

  @override
  Future<CockpitCommandExecution> expectText(
    Object target,
    Object value, {
    CockpitTextMatchMode match = CockpitTextMatchMode.exact,
    Duration? timeout,
  }) {
    final resolved = value is shared_test.CockpitLocalizedText
        ? value.resolve(locale)
        : value.toString();
    return _run(
      CockpitCommandType.assertText,
      target: target,
      timeout: timeout,
      parameters: <String, Object?>{
        'text': resolved,
        if (match != CockpitTextMatchMode.exact) 'matchMode': match.name,
      },
    );
  }

  @override
  Future<CockpitCommandExecution> screenshot({
    String name = 'integration_test',
    CockpitCaptureProfile profile = CockpitCaptureProfile.acceptance,
    bool includeSnapshot = true,
    bool allowFallback = true,
    Duration? timeout,
  }) {
    final request = CockpitScreenshotRequest(
      reason: CockpitScreenshotReason.acceptance,
      name: name,
      includeSnapshot: includeSnapshot,
      attachToStep: true,
      profile: profile,
      allowFallback: allowFallback,
    );
    return execute(
      CockpitCommand(
        commandId: _nextId('screenshot'),
        commandType: CockpitCommandType.captureScreenshot,
        timeoutMs: _timeoutMs(timeout),
        screenshotRequest: request,
      ),
    );
  }

  /// Runs a host-backed screenshot assertion against a baseline image.
  ///
  /// The configured host adapter performs capture and pixel comparison,
  /// returning actual, baseline, and diff paths as artifacts. Image bytes are
  /// never placed in the integration-test result.
  Future<CockpitCommandExecution> expectScreenshot({
    required String baseline,
    String name = 'screenshot',
    Object? target,
    double pixelTolerance = 0.1,
    double maxDifferingPixelRatio = 0.01,
    List<Map<String, Object?>>? ignoreRegions,
    String? comparisonMode,
    String? captureLayer,
    CockpitCaptureProfile profile = CockpitCaptureProfile.flutterPreferred,
    bool includeSnapshot = true,
    bool allowFallback = false,
    Duration? timeout,
  }) {
    final normalizedBaseline = baseline.trim();
    if (normalizedBaseline.isEmpty) {
      throw ArgumentError.value(baseline, 'baseline', 'Must not be empty.');
    }
    _validateRatio(pixelTolerance, 'pixelTolerance');
    _validateRatio(maxDifferingPixelRatio, 'maxDifferingPixelRatio');
    if (comparisonMode != null &&
        comparisonMode != 'exact' &&
        comparisonMode != 'perceptual') {
      throw ArgumentError.value(
        comparisonMode,
        'comparisonMode',
        'Must be exact or perceptual.',
      );
    }
    if (captureLayer != null &&
        captureLayer != 'auto' &&
        captureLayer != 'flutter' &&
        captureLayer != 'native') {
      throw ArgumentError.value(
        captureLayer,
        'captureLayer',
        'Must be auto, flutter, or native.',
      );
    }
    final locator = _locator(target);
    final request = CockpitScreenshotRequest(
      reason: CockpitScreenshotReason.baseline,
      name: name,
      includeSnapshot: includeSnapshot,
      attachToStep: true,
      profile: profile,
      allowFallback: allowFallback,
      cropLocator: locator,
    );
    return host.execute(
      CockpitCommand(
        commandId: _nextId('assert-screenshot'),
        commandType: CockpitCommandType.assertScreenshot,
        locator: locator,
        timeoutMs: _nativeTimeoutMs(timeout),
        parameters: <String, Object?>{
          'baseline': normalizedBaseline,
          'name': name,
          'pixelTolerance': pixelTolerance,
          'maxDifferingPixelRatio': maxDifferingPixelRatio,
          'ignoreRegions': ?ignoreRegions,
          'comparisonMode': ?comparisonMode,
          'captureLayer': ?captureLayer,
        },
        screenshotRequest: request,
      ),
    );
  }

  /// Replays a host/device location route through the explicit host bridge.
  Future<CockpitCommandExecution> travel(
    Iterable<CockpitTravelPoint> route, {
    Duration interval = Duration.zero,
    Duration? timeout,
  }) {
    final points = List<CockpitTravelPoint>.of(route, growable: false);
    if (points.length < 2 || points.length > 10000) {
      throw ArgumentError.value(
        points.length,
        'route',
        'Must contain between 2 and 10000 points.',
      );
    }
    if (interval < Duration.zero) {
      throw ArgumentError.value(interval, 'interval', 'Must not be negative.');
    }
    for (final point in points) {
      if (!point.latitude.isFinite ||
          point.latitude < -90 ||
          point.latitude > 90 ||
          !point.longitude.isFinite ||
          point.longitude < -180 ||
          point.longitude > 180 ||
          point.delay < Duration.zero) {
        throw ArgumentError.value(point, 'route', 'Contains invalid point.');
      }
    }
    return host.execute(
      CockpitCommand(
        commandId: _nextId('travel'),
        commandType: CockpitCommandType.travel,
        timeoutMs: _nativeTimeoutMs(timeout),
        parameters: <String, Object?>{
          'route': points
              .map((point) => point.toJson())
              .toList(growable: false),
          if (interval > Duration.zero) 'intervalMs': interval.inMilliseconds,
        },
      ),
    );
  }

  CockpitSnapshot snapshot({
    CockpitSnapshotOptions options = const CockpitSnapshotOptions(),
  }) => root.snapshot(options: options);

  /// Executes a bounded snapshot command through the same in-app executor
  /// used by the live bridge and returns the decoded snapshot.
  ///
  /// Unlike [snapshot], this records a command step for integration-test
  /// reports and failure diagnostics.
  @override
  Future<CockpitSnapshot> collectSnapshot({
    CockpitSnapshotOptions options = const CockpitSnapshotOptions.baseline(),
    Duration? timeout,
  }) async {
    final execution = await execute(
      CockpitCommand(
        commandId: _nextId('snapshot'),
        commandType: CockpitCommandType.collectSnapshot,
        timeoutMs: _timeoutMs(timeout),
        snapshotOptions: options,
      ),
      check: true,
    );
    final snapshot = execution.result.snapshot;
    if (snapshot == null) {
      throw StateError('Cockpit snapshot command returned no snapshot.');
    }
    return CockpitSnapshot.fromJson(snapshot);
  }

  @override
  Future<Map<String, Object?>> describeApp({
    List<String>? namespaces,
    Duration? timeout,
  }) async {
    final execution = await execute(
      CockpitCommand(
        commandId: _nextId('describeApp'),
        commandType: CockpitCommandType.describeApp,
        parameters: <String, Object?>{'namespaces': ?namespaces},
        timeoutMs: _timeoutMs(timeout),
      ),
      check: true,
    );
    return execution.result.appState ?? const <String, Object?>{};
  }

  /// Activates a deterministic [CockpitWorld] inside the running app.
  @override
  Future<CockpitWorldResult> applyWorld(
    CockpitWorld world, {
    bool persist = false,
  }) async {
    _worldTouched = true;
    final result = await FlutterCockpit.worldController.apply(
      world,
      persist: persist,
    );
    if (options.pumpAfterCommand) {
      await _pumpQueue.call();
    }
    return result;
  }

  /// Clears every active world transport inside the running app.
  @override
  Future<CockpitWorldResult> clearWorld({bool persist = false}) async {
    final result = await FlutterCockpit.worldController.clear(persist: persist);
    if (options.pumpAfterCommand) {
      await _pumpQueue.call();
    }
    return result;
  }

  /// Runs [action] with [world] active, restoring the previous world (or
  /// clearing it) in a `finally` block even when [action] throws.
  @override
  Future<T> withWorld<T>(
    CockpitWorld world,
    Future<T> Function() action, {
    bool persist = false,
  }) async {
    final previousWorld = FlutterCockpit.worldController.activeWorld;
    await applyWorld(world, persist: persist);
    Object? primaryError;
    StackTrace? primaryStack;
    late T value;
    try {
      value = await action();
    } on Object catch (error, stackTrace) {
      primaryError = error;
      primaryStack = stackTrace;
    }
    try {
      if (previousWorld != null) {
        await applyWorld(previousWorld, persist: false);
      } else {
        await clearWorld(persist: persist);
      }
    } on Object catch (cleanupError, cleanupStack) {
      if (primaryError != null) {
        throw shared_test.CockpitTestCleanupException(
          primaryError: primaryError,
          primaryStackTrace: primaryStack!,
          cleanupError: cleanupError,
          cleanupStackTrace: cleanupStack,
        );
      }
      rethrow;
    }
    if (primaryError != null) {
      Error.throwWithStackTrace(primaryError, primaryStack!);
    }
    return value;
  }

  /// Asserts that world rule [ruleId] (optionally scoped to [transport]) was
  /// hit between [minHits] and [maxHits] times.
  @override
  Future<void> assertWorldHits(
    String ruleId, {
    int minHits = 1,
    int? maxHits,
    String? transport,
  }) async {
    final normalizedId = ruleId.trim();
    if (normalizedId.isEmpty) {
      throw ArgumentError.value(ruleId, 'ruleId', 'Must not be empty.');
    }
    final normalizedTransport = transport?.trim();
    if (transport != null && normalizedTransport!.isEmpty) {
      throw ArgumentError.value(transport, 'transport', 'Must not be empty.');
    }
    if (minHits < 0) {
      throw ArgumentError.value(minHits, 'minHits', 'Must be non-negative.');
    }
    if (maxHits != null && maxHits < minHits) {
      throw ArgumentError.value(
        maxHits,
        'maxHits',
        'Must be greater than or equal to minHits.',
      );
    }
    final rules = FlutterCockpit.worldController.state.rules;
    CockpitWorldRuleState? match;
    for (final rule in rules) {
      if (rule.id == normalizedId &&
          (normalizedTransport == null ||
              rule.transport == normalizedTransport)) {
        match = rule;
        break;
      }
    }
    final label = normalizedTransport == null
        ? 'World rule "$normalizedId"'
        : 'World rule "$normalizedId" (transport: $normalizedTransport)';
    if (match == null) {
      fail('$label was not found in active world state.');
    }
    if (match.hits < minHits) {
      fail('$label hit count ${match.hits} is below minHits=$minHits.');
    }
    if (maxHits != null && match.hits > maxHits) {
      fail('$label hit count ${match.hits} exceeds maxHits=$maxHits.');
    }
  }

  /// Fails if the runtime observer or mounted tree reports errors.
  Future<CockpitCommandExecution> assertNoRuntimeErrors({
    bool includeWarnings = false,
    List<String> ignoreErrorPatterns = const <String>[],
    Duration? timeout,
  }) => _run(
    CockpitCommandType.assertNoRuntimeErrors,
    timeout: timeout,
    parameters: <String, Object?>{
      if (includeWarnings) 'includeWarnings': true,
      if (ignoreErrorPatterns.isNotEmpty)
        'ignoreErrorPatterns': ignoreErrorPatterns,
    },
  );

  /// Collects structured style metadata for the whole surface or [target].
  Future<CockpitStyleSnapshot> inspectStyle({
    Object? target,
    int? maxNodes,
    Duration? timeout,
  }) async {
    final execution = await _run(
      CockpitCommandType.inspectStyle,
      target: target,
      timeout: timeout,
      parameters: <String, Object?>{'maxNodes': ?maxNodes},
      check: true,
    );
    final raw = execution.result.snapshot;
    if (raw == null) {
      throw StateError('Cockpit inspectStyle command returned no snapshot.');
    }
    return CockpitStyleSnapshot.fromJson(raw);
  }

  /// Asserts declarative style expectations on [target].
  Future<CockpitCommandExecution> assertStyle(
    Object target,
    Map<String, Object?> style, {
    double tolerance = 0,
    Duration? timeout,
  }) => _run(
    CockpitCommandType.assertStyle,
    target: target,
    timeout: timeout,
    parameters: <String, Object?>{
      'style': style,
      if (tolerance != 0) 'tolerance': tolerance,
    },
  );

  /// Navigates via the registered navigation adapter or Navigator 1.0 fallback.
  Future<CockpitCommandExecution> navigate(
    String path, {
    Map<String, String> query = const <String, String>{},
    Map<String, Object?> params = const <String, Object?>{},
    CockpitNavigationMode? mode,
    Duration? timeout,
  }) => _run(
    CockpitCommandType.navigate,
    timeout: timeout,
    parameters: <String, Object?>{
      'path': path,
      if (query.isNotEmpty) 'query': query,
      if (params.isNotEmpty) 'params': params,
      if (mode != null) 'mode': mode.name,
    },
  );

  /// Dispatches a platform deep link route information message into Flutter.
  Future<CockpitCommandExecution> openDeepLink(
    String url, {
    Duration? timeout,
  }) => _run(
    CockpitCommandType.openDeepLink,
    timeout: timeout,
    parameters: <String, Object?>{'url': url},
  );

  /// Simulates an app lifecycle state (`resumed`, `inactive`, `hidden`,
  /// `paused`, `detached`, or `memoryPressure`).
  Future<CockpitCommandExecution> simulateLifecycle(
    String state, {
    Duration? timeout,
  }) => _run(
    CockpitCommandType.simulateLifecycle,
    timeout: timeout,
    parameters: <String, Object?>{'state': state},
  );

  /// Writes [text] into the deterministic in-app (and platform) clipboard.
  Future<CockpitCommandExecution> setClipboard(
    String text, {
    Duration? timeout,
  }) => _run(
    CockpitCommandType.setClipboard,
    timeout: timeout,
    parameters: <String, Object?>{'text': text},
  );

  /// Waits until runtime event [name] (optionally matching [where]) is emitted.
  Future<CockpitCommandExecution> waitForEvent(
    String name, {
    Map<String, Object?>? where,
    Duration? timeout,
  }) => _run(
    CockpitCommandType.waitFor,
    timeout: timeout,
    parameters: <String, Object?>{'name': name, 'where': ?where},
  );

  /// Asserts that [report] stays within the specified frame and memory budgets.
  void expectPerformanceBudget(
    CockpitPerformanceReport report, {
    double? p95FrameMs,
    double? p99FrameMs,
    double? jankRatio,
    double? peakHeapMb,
  }) {
    if (p95FrameMs != null && (!p95FrameMs.isFinite || p95FrameMs < 0)) {
      throw ArgumentError.value(p95FrameMs, 'p95FrameMs');
    }
    if (p99FrameMs != null && (!p99FrameMs.isFinite || p99FrameMs < 0)) {
      throw ArgumentError.value(p99FrameMs, 'p99FrameMs');
    }
    if (jankRatio != null &&
        (!jankRatio.isFinite || jankRatio < 0 || jankRatio > 1)) {
      throw ArgumentError.value(jankRatio, 'jankRatio');
    }
    if (peakHeapMb != null && (!peakHeapMb.isFinite || peakHeapMb < 0)) {
      throw ArgumentError.value(peakHeapMb, 'peakHeapMb');
    }

    final violations = <String>[];
    if (p95FrameMs != null) {
      if (report.frames.isEmpty) {
        violations.add('p95FrameMs unavailable (no frame samples)');
      } else {
        final sorted =
            report.frames.map((frame) => frame.totalUs).toList(growable: false)
              ..sort();
        final index = ((sorted.length * 0.95).ceil() - 1).clamp(
          0,
          sorted.length - 1,
        );
        final actual = sorted[index] / 1000.0;
        if (actual > p95FrameMs) {
          violations.add(
            'p95FrameMs ${actual.toStringAsFixed(2)}ms > '
            '${p95FrameMs.toStringAsFixed(2)}ms',
          );
        }
      }
    }
    if (p99FrameMs != null) {
      if (report.summary.total.sampleCount == 0) {
        violations.add('p99FrameMs unavailable (no frame samples)');
      } else {
        final actual = report.summary.total.p99Us / 1000.0;
        if (actual > p99FrameMs) {
          violations.add(
            'p99FrameMs ${actual.toStringAsFixed(2)}ms > '
            '${p99FrameMs.toStringAsFixed(2)}ms',
          );
        }
      }
    }
    if (jankRatio != null) {
      if (report.summary.frameCount == 0) {
        violations.add('jankRatio unavailable (no frame samples)');
      } else {
        final actual = report.summary.jankCount / report.summary.frameCount;
        if (actual > jankRatio) {
          violations.add(
            'jankRatio ${actual.toStringAsFixed(4)} > '
            '${jankRatio.toStringAsFixed(4)}',
          );
        }
      }
    }
    if (peakHeapMb != null) {
      final peakBytes = report.memory?.summary.processPeakBytes;
      if (peakBytes == null || peakBytes <= 0) {
        violations.add('peakHeapMb unavailable (no memory samples)');
      } else {
        final actual = peakBytes / (1024 * 1024);
        if (actual > peakHeapMb) {
          violations.add(
            'peakHeapMb ${actual.toStringAsFixed(2)}MiB > '
            '${peakHeapMb.toStringAsFixed(2)}MiB',
          );
        }
      }
    }
    if (violations.isNotEmpty) {
      fail('Performance budget exceeded: ${violations.join('; ')}.');
    }
  }

  @override
  Future<Map<String, Object?>?> appAction(
    String name, {
    Map<String, Object?>? arguments,
    Duration? timeout,
  }) async {
    final execution = await execute(
      CockpitCommand(
        commandId: _nextId('appAction'),
        commandType: CockpitCommandType.appAction,
        parameters: <String, Object?>{'action': name, 'arguments': ?arguments},
        timeoutMs: _timeoutMs(timeout),
      ),
      check: true,
    );
    return execution.result.actionResult;
  }

  /// Clears the in-app HTTP/SSE/WebSocket activity index before a flow.
  Future<CockpitCommandExecution> clearNetworkActivity({Duration? timeout}) =>
      _run(CockpitCommandType.clearNetworkActivity, timeout: timeout);

  /// Samples the mounted surface at bounded intervals and returns only
  /// compact changes. Use this for animation checkpoints and pages whose
  /// content changes over time; it never retains a full snapshot history.
  /// [maxSamples] protects long-running watches from accidentally scheduling
  /// millions of expensive tree snapshots when a very small interval is
  /// supplied.
  Future<CockpitWatchResult> watch({
    String? query,
    Duration duration = const Duration(seconds: 5),
    Duration interval = const Duration(milliseconds: 200),
    int maxChanges = 64,
    int maxSamples = 10000,
    Duration? quiet,
    Duration? timeout,
    CockpitSnapshotOptions options = const CockpitSnapshotOptions.baseline(),
  }) async {
    if (duration <= Duration.zero || interval <= Duration.zero) {
      throw ArgumentError('duration and interval must be positive.');
    }
    if (maxChanges < 1 || maxChanges > 1000) {
      throw ArgumentError.value(
        maxChanges,
        'maxChanges',
        'Must be between 1 and 1000.',
      );
    }
    if (maxSamples < 1 || maxSamples > 100000) {
      throw ArgumentError.value(
        maxSamples,
        'maxSamples',
        'Must be between 1 and 100000.',
      );
    }
    final estimatedSamples =
        (duration.inMicroseconds + interval.inMicroseconds - 1) ~/
        interval.inMicroseconds;
    if (estimatedSamples > maxSamples) {
      throw ArgumentError.value(
        interval,
        'interval',
        'The requested watch would require $estimatedSamples samples; '
            'increase interval or maxSamples (maximum 100000).',
      );
    }
    if (quiet != null && (quiet <= Duration.zero || quiet >= duration)) {
      throw ArgumentError.value(
        quiet,
        'quiet',
        'Must be positive and shorter than duration.',
      );
    }
    final effectiveTimeout = timeout ?? this.options.commandTimeout;
    _validateTimeout(effectiveTimeout, name: 'timeout');
    if (effectiveTimeout <= duration) {
      throw ArgumentError.value(
        effectiveTimeout,
        'timeout',
        'Must be greater than duration.',
      );
    }

    final normalizedQuery = query?.trim();
    final watchOptions = options.copyWith(
      profile: CockpitSnapshotProfile.baseline,
      query: normalizedQuery?.isEmpty == true ? null : normalizedQuery,
      clearQuery: normalizedQuery?.isEmpty == true,
      maxTargets: options.maxTargets.clamp(1, 160).toInt(),
      maxAncestorsPerTarget: 0,
      // A watch must see paint-only transitions (opacity, animated colors,
      // inherited text styles, and transforms) in addition to layout changes.
      // The projection keeps this bounded to compact style fields and emits
      // them only in deltas, so continuous UI monitoring remains cheap.
      includeStyleDetails: true,
      includeDiagnosticProperties: false,
      includeRebuildActivity: false,
      includeNetworkActivity: false,
      includeRuntimeActivity: false,
      includeAccessibilitySummary: false,
    );

    var logicalElapsed = Duration.zero;
    final wallClock = Stopwatch()..start();
    var samples = 1;
    var endedBy = 'duration';
    var lastChangeAt = Duration.zero;
    var hasChange = false;
    var previous = cockpitWatchProjection(root.snapshot(options: watchOptions));
    final changes = <CockpitWatchChange>[];

    while (logicalElapsed < duration) {
      final remainingTimeout = effectiveTimeout - wallClock.elapsed;
      if (remainingTimeout <= Duration.zero) {
        endedBy = 'timeout';
        break;
      }
      final remaining = duration - logicalElapsed;
      final step = interval < remaining ? interval : remaining;
      try {
        await _pumpQueue.call(step).timeout(remainingTimeout);
      } on TimeoutException {
        endedBy = 'timeout';
        break;
      }
      logicalElapsed += step;
      samples += 1;
      final current = cockpitWatchProjection(
        root.snapshot(options: watchOptions),
      );
      if (jsonEncode(previous) != jsonEncode(current)) {
        hasChange = true;
        lastChangeAt = logicalElapsed;
        changes.add(cockpitWatchChange(previous, current, at: logicalElapsed));
        if (changes.length >= maxChanges) {
          endedBy = 'eventLimit';
          break;
        }
      }
      previous = current;
      if (quiet != null &&
          hasChange &&
          logicalElapsed - lastChangeAt >= quiet) {
        endedBy = 'quiet';
        break;
      }
    }
    if (endedBy == 'duration' && logicalElapsed < duration) {
      endedBy = 'timeout';
    }

    final result = CockpitWatchResult(
      samples: samples,
      changes: List.unmodifiable(changes),
      endedBy: endedBy,
      elapsed: logicalElapsed,
    );
    _watches.add(result);
    return result;
  }

  Future<CockpitCommandExecution> _run(
    CockpitCommandType type, {
    Object? target,
    Map<String, Object?> parameters = const <String, Object?>{},
    Duration? timeout,
    CockpitCapturePolicy capturePolicy = CockpitCapturePolicy.none,
    bool? check,
  }) => execute(
    CockpitCommand(
      commandId: _nextId(type.name),
      commandType: type,
      locator: _locator(target),
      parameters: parameters,
      timeoutMs: _timeoutMs(timeout),
      capturePolicy: capturePolicy,
    ),
    check: check,
  );

  Future<CockpitCommandExecution> _executeHost(CockpitCommand command) async {
    final handler = options.hostCommand;
    if (handler == null) {
      throw StateError(
        'No host command handler is configured. Pass hostCommand in '
        'CockpitTestOptions to enable native/system-plane actions.',
      );
    }
    final effectiveCommand = command.timeoutMs == null
        ? command.copyWith(timeoutMs: _nativeTimeoutMs(null))
        : _withTimeout(command);
    final timeout = Duration(milliseconds: effectiveCommand.timeoutMs!);
    final stopwatch = Stopwatch()..start();
    final execution = await handler(effectiveCommand).timeout(
      timeout,
      onTimeout: () => CockpitCommandExecution(
        result: CockpitCommandResult(
          success: false,
          commandId: effectiveCommand.commandId,
          commandType: effectiveCommand.commandType,
          durationMs: stopwatch.elapsedMilliseconds,
          error: CockpitCommandError.timeout(
            message:
                'Host command ${effectiveCommand.commandId} exceeded its '
                '${timeout.inMilliseconds}ms timeout.',
            details: <String, Object?>{
              'commandId': effectiveCommand.commandId,
              'commandType': effectiveCommand.commandType.name,
              'timeoutMs': timeout.inMilliseconds,
            },
          ),
        ),
      ),
    );
    stopwatch.stop();
    _results.add(execution.result);
    FlutterCockpit.binding.sessionController.recordCommandResult(
      effectiveCommand,
      execution.result,
    );
    if (options.pumpAfterCommand) {
      await _pumpQueue.call();
    }
    if (options.failFast) {
      _checkSuccess(effectiveCommand, execution.result);
    }
    return execution;
  }

  CockpitCommand _withTimeout(CockpitCommand command) {
    final timeoutMs = command.timeoutMs;
    if (timeoutMs == null) {
      return command.copyWith(timeoutMs: _timeoutMs(null));
    }
    _validateTimeout(
      Duration(milliseconds: timeoutMs),
      name: 'command.timeoutMs',
    );
    return command;
  }

  CockpitLocator? _locator(Object? target) {
    if (target == null) return null;
    if (target is CockpitLocator) return target;
    if (target is String) return CockpitSelector.parse(target);
    throw ArgumentError.value(
      target,
      'target',
      'A target must be a selector String or CockpitLocator.',
    );
  }

  String _nextId(String type) => 'dart-${++_sequence}-$type';

  int _timeoutMs(Duration? timeout) {
    final effective = timeout ?? options.commandTimeout;
    _validateTimeout(effective, name: 'timeout');
    return effective.inMilliseconds;
  }

  int _nativeTimeoutMs(Duration? timeout) {
    final effective = timeout ?? options.nativeTimeout;
    _validateTimeout(effective, name: 'timeout');
    return effective.inMilliseconds;
  }

  static void _validateTimeout(Duration timeout, {required String name}) {
    if (timeout <= Duration.zero ||
        timeout > cockpitIntegrationTestMaximumTimeout) {
      throw ArgumentError.value(
        timeout,
        name,
        'Timeout must be between 1ms and '
        '${cockpitIntegrationTestMaximumTimeout.inMilliseconds}ms.',
      );
    }
  }

  void _checkSuccess(CockpitCommand command, CockpitCommandResult result) {
    if (result.success) return;
    final error = result.error;
    fail(
      'Cockpit command ${command.commandType.name} failed'
      '${error == null ? '' : ': ${error.message}'}',
    );
  }
}

/// Explicit bridge for host/device automation that cannot run inside the
/// Flutter process, such as OS dialogs, app links, and native UI actions.
final class CockpitHostTester {
  CockpitHostTester._(this._tester);

  final CockpitTester _tester;

  /// Executes a host command supplied through [CockpitTestOptions.hostCommand].
  Future<CockpitCommandExecution> execute(CockpitCommand command) =>
      _tester._executeHost(command);

  /// Runs one named system action through the configured host bridge.
  Future<CockpitCommandExecution> action(
    String name, {
    Map<String, Object?> parameters = const <String, Object?>{},
    Duration? timeout,
  }) => _tester._executeHost(
    CockpitCommand(
      commandId: _tester._nextId('system'),
      commandType: CockpitCommandType.system,
      parameters: <String, Object?>{'action': name, ...parameters},
      timeoutMs: _tester._nativeTimeoutMs(timeout),
    ),
  );
}

Map<String, Object?> _pointerParameters({
  required PointerDeviceKind device,
  int? buttons,
}) {
  final parameters = <String, Object?>{};
  if (device != PointerDeviceKind.touch) {
    parameters['deviceKind'] = device.name;
  }
  if (buttons != null && buttons != kPrimaryButton) {
    parameters['buttons'] = buttons;
  }
  return parameters;
}

void _validateTargetOrPoint(Object? target, Offset? at, String action) {
  if (target == null && at == null) {
    throw ArgumentError('$action requires a target or explicit at point.');
  }
}

void _validateButtons(int buttons) {
  if (buttons <= 0) {
    throw ArgumentError.value(buttons, 'buttons', 'Must be positive.');
  }
}

void _validateGestureDuration(Duration value, String name) {
  if (value <= Duration.zero) {
    throw ArgumentError.value(value, name, 'Must be positive.');
  }
}

void _validateMovement(Offset value, String name) {
  if (!value.dx.isFinite || !value.dy.isFinite) {
    throw ArgumentError.value(value, name, 'Must contain finite coordinates.');
  }
  if (value == Offset.zero) {
    throw ArgumentError.value(value, name, 'Must not be zero.');
  }
}

void _validateOptionalOffset(Offset? value, String name) {
  if (value != null && (!value.dx.isFinite || !value.dy.isFinite)) {
    throw ArgumentError.value(value, name, 'Must contain finite coordinates.');
  }
}

void _validatePositiveFinite(double value, String name) {
  if (!value.isFinite || value <= 0) {
    throw ArgumentError.value(value, name, 'Must be positive and finite.');
  }
}

void _validateRatio(double value, String name) {
  if (!value.isFinite || value < 0 || value > 1) {
    throw ArgumentError.value(value, name, 'Must be between 0 and 1.');
  }
}

void _validateMoveEvents(int? value) {
  if (value != null && (value < 0 || value > 10000)) {
    throw ArgumentError.value(
      value,
      'moveEvents',
      'Must be between 0 and 10000.',
    );
  }
}

void _validateDropPlacement(String value) {
  if (!const <String>{'before', 'center', 'after'}.contains(value)) {
    throw ArgumentError.value(
      value,
      'placement',
      'Must be before, center, or after.',
    );
  }
}

void _validateDropAxis(String value) {
  if (!const <String>{'auto', 'horizontal', 'vertical'}.contains(value)) {
    throw ArgumentError.value(
      value,
      'axis',
      'Must be auto, horizontal, or vertical.',
    );
  }
}

void _validateMultiTouch(CockpitMultiTouchSequence sequence) {
  if (sequence.steps.isEmpty) {
    throw ArgumentError.value(
      sequence,
      'sequence',
      'Must contain at least one step.',
    );
  }
  if (sequence.steps.length > 10000) {
    throw ArgumentError.value(
      sequence.steps.length,
      'sequence',
      'Must contain no more than 10000 steps.',
    );
  }
  final active = <int>{};
  for (final step in sequence.steps) {
    if (step.pointer <= 0) {
      throw ArgumentError.value(
        step.pointer,
        'sequence',
        'Pointer IDs must be positive.',
      );
    }
    if (step.atMs < 0 || !step.dx.isFinite || !step.dy.isFinite) {
      throw ArgumentError.value(
        step,
        'sequence',
        'Steps require non-negative timestamps and finite coordinates.',
      );
    }
    switch (step.phase) {
      case CockpitMultiTouchPhase.down:
        if (!active.add(step.pointer)) {
          throw ArgumentError.value(
            step.pointer,
            'sequence',
            'A pointer cannot go down twice without an up event.',
          );
        }
      case CockpitMultiTouchPhase.move:
        if (!active.contains(step.pointer)) {
          throw ArgumentError.value(
            step.pointer,
            'sequence',
            'A pointer must be down before it moves.',
          );
        }
      case CockpitMultiTouchPhase.up:
        if (!active.remove(step.pointer)) {
          throw ArgumentError.value(
            step.pointer,
            'sequence',
            'A pointer must be down before it is released.',
          );
        }
    }
  }
  if (active.isNotEmpty) {
    throw ArgumentError.value(
      sequence,
      'sequence',
      'Every pointer must end with an up event.',
    );
  }
}

/// Temporarily enables the same per-build/layout/paint timeline switches that
/// Flutter DevTools exposes. The switches are process-global debug state, so
/// every capture must restore the exact values it found on entry.
final class _PerformanceInstrumentation {
  final bool _builds = debugProfileBuildsEnabled;
  final bool _userBuilds = debugProfileBuildsEnabledUserWidgets;
  final bool _layouts = debugProfileLayoutsEnabled;
  final bool _paints = debugProfilePaintsEnabled;
  var _enabled = false;

  void enable({
    required bool trackBuilds,
    required bool trackUserBuilds,
    required bool trackLayouts,
    required bool trackPaints,
  }) {
    if (kReleaseMode) return;
    if (trackBuilds) debugProfileBuildsEnabled = true;
    if (trackUserBuilds) debugProfileBuildsEnabledUserWidgets = true;
    if (trackLayouts) debugProfileLayoutsEnabled = true;
    if (trackPaints) debugProfilePaintsEnabled = true;
    _enabled = trackBuilds || trackUserBuilds || trackLayouts || trackPaints;
  }

  void restore() {
    if (!_enabled) return;
    debugProfileBuildsEnabled = _builds;
    debugProfileBuildsEnabledUserWidgets = _userBuilds;
    debugProfileLayoutsEnabled = _layouts;
    debugProfilePaintsEnabled = _paints;
    _enabled = false;
  }
}

_ParsedPerformanceTimeline _parsePerformanceTimeline(
  dynamic timeline, {
  int maxEvents = 20000,
}) {
  if (timeline == null) {
    return const _ParsedPerformanceTimeline();
  }
  final Object? rawEvents;
  try {
    // VM and binding captures expose the event list as a `traceEvents` field;
    // streamed drains hand over a plain timeline document map.
    rawEvents = timeline is Map
        ? timeline['traceEvents']
        : (timeline as dynamic).traceEvents;
  } catch (_) {
    return const _ParsedPerformanceTimeline(invalidEvents: 1);
  }
  if (rawEvents == null) {
    return const _ParsedPerformanceTimeline();
  }
  if (rawEvents is! Iterable) {
    return const _ParsedPerformanceTimeline(invalidEvents: 1);
  }
  final events = <CockpitPerformanceEvent>[];
  var invalid = 0;
  var dropped = 0;
  for (final rawEvent in rawEvents) {
    final Object? json;
    try {
      json = rawEvent is Map ? rawEvent : (rawEvent as dynamic).json;
    } catch (_) {
      invalid += 1;
      continue;
    }
    if (json is! Map) {
      invalid += 1;
      continue;
    }
    final name = _timelineString(json['name']);
    final category = _timelineCategory(json['cat']);
    final timestampUs = _timelineInt(json['ts']);
    final durationUs = json['dur'] == null ? 0 : _timelineInt(json['dur']);
    final processId = json['pid'] == null ? null : _timelineInt(json['pid']);
    final threadId = json['tid'] == null ? null : _timelineInt(json['tid']);
    final eventId = _timelineId(json['id']);
    final scope = _timelineString(json['s']);
    final bindId = _timelineId(json['bind_id'] ?? json['bindId']);
    if (name == null ||
        category == null ||
        timestampUs == null ||
        durationUs == null ||
        durationUs < 0 ||
        processId == null && json['pid'] != null ||
        threadId == null && json['tid'] != null ||
        eventId == null && json['id'] != null ||
        scope == null && json['s'] != null ||
        bindId == null && (json['bind_id'] != null || json['bindId'] != null)) {
      invalid += 1;
      continue;
    }
    final args = json['args'];
    if (args is Map && !_isJsonValue(args)) {
      invalid += 1;
      continue;
    }
    if (events.length >= maxEvents) {
      dropped += 1;
      continue;
    }
    events.add(
      CockpitPerformanceEvent(
        name: name,
        category: category,
        timestampUs: timestampUs,
        durationUs: durationUs,
        phase: _timelineString(json['ph']),
        processId: processId,
        threadId: threadId,
        eventId: eventId,
        scope: scope,
        bindId: bindId,
        args: args is Map
            ? <String, Object?>{
                for (final entry in args.entries)
                  if (entry.key is String && _isJsonValue(entry.value))
                    entry.key as String: entry.value,
              }
            : const <String, Object?>{},
      ),
    );
  }
  var newGc = 0;
  var oldGc = 0;
  visitCockpitTimelineMeasurements(events, (event, _, _) {
    final kind = cockpitGcEventKind(event);
    if (kind == 'new') newGc += 1;
    if (kind == 'old') oldGc += 1;
  });
  return _ParsedPerformanceTimeline(
    events: events,
    invalidEvents: invalid,
    droppedEvents: dropped,
    newGenGcCount: newGc == 0 ? null : newGc,
    oldGenGcCount: oldGc == 0 ? null : oldGc,
  );
}

String? _timelineString(Object? value) {
  if (value is String && value.isNotEmpty) return value;
  return null;
}

String? _timelineCategory(Object? value) {
  if (value is String && value.isNotEmpty) return value;
  if (value is List) {
    final values = value.whereType<String>().where((value) => value.isNotEmpty);
    return values.isEmpty ? null : values.first;
  }
  return null;
}

int? _timelineInt(Object? value) {
  if (value is int) return value;
  if (value is num && value.isFinite && value == value.round()) {
    return value.toInt();
  }
  return null;
}

String? _timelineId(Object? value) {
  if (value is String && value.isNotEmpty) return value;
  if (value is int) return value.toString();
  if (value is num && value.isFinite && value == value.round()) {
    return value.toInt().toString();
  }
  return null;
}

bool _isJsonValue(Object? value) {
  if (value == null || value is String || value is bool) {
    return true;
  }
  if (value is num) return value.isFinite;
  if (value is List) return value.every(_isJsonValue);
  if (value is Map) {
    return value.entries.every(
      (entry) => entry.key is String && _isJsonValue(entry.value),
    );
  }
  return false;
}

/// Applies the report-wide event budget after VM and plugin events are known.
///
/// Streaming archives keep the complete accepted event stream on disk, so the
/// in-memory report can reserve space for attributable plugin events without
/// treating the projection boundary as a plugin capture failure. VM events are
/// retained in their existing chronological order; the final merge restores
/// one chronological view for callers.
_BoundedPerformanceEvents _boundPerformanceEvents({
  required List<CockpitPerformanceEvent> timeline,
  required List<CockpitPerformanceEvent> plugins,
  required int maxEvents,
}) {
  if (maxEvents < 1) {
    throw ArgumentError.value(maxEvents, 'maxEvents', 'Must be positive.');
  }
  final pluginCount = plugins.length > maxEvents ? maxEvents : plugins.length;
  final timelineBudget = maxEvents - pluginCount;
  final retainedTimeline = timeline.length <= timelineBudget
      ? timeline
      : timeline.take(timelineBudget).toList(growable: false);
  final retainedPlugins = plugins.length <= pluginCount
      ? plugins
      : plugins.take(pluginCount).toList(growable: false);
  final events = <CockpitPerformanceEvent>[
    ...retainedTimeline,
    ...retainedPlugins,
  ]..sort((left, right) => left.timestampUs.compareTo(right.timestampUs));
  return _BoundedPerformanceEvents(
    events: List<CockpitPerformanceEvent>.unmodifiable(events),
    droppedTimelineEvents: timeline.length - retainedTimeline.length,
    droppedPluginEvents: plugins.length - retainedPlugins.length,
  );
}

final class _BoundedPerformanceEvents {
  const _BoundedPerformanceEvents({
    required this.events,
    required this.droppedTimelineEvents,
    required this.droppedPluginEvents,
  });

  final List<CockpitPerformanceEvent> events;
  final int droppedTimelineEvents;
  final int droppedPluginEvents;
}

final class _ParsedPerformanceTimeline {
  const _ParsedPerformanceTimeline({
    this.events = const <CockpitPerformanceEvent>[],
    this.invalidEvents = 0,
    this.droppedEvents = 0,
    this.newGenGcCount,
    this.oldGenGcCount,
  });

  final List<CockpitPerformanceEvent> events;
  final int invalidEvents;
  final int droppedEvents;
  final int? newGenGcCount;
  final int? oldGenGcCount;
}
