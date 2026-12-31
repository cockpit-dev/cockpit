import 'package:cockpit_protocol/cockpit_protocol.dart';

import 'cockpit_errors.dart';
import 'cockpit_locale.dart';

/// The platform-neutral behavior surface shared by every Cockpit runner.
///
/// Runner lifecycle, process ownership, installation, and cleanup stay
/// outside this interface. Implementations may expose richer platform
/// extensions, but a reusable scenario should only depend on this contract.
abstract interface class CockpitTester {
  CockpitLocaleProfile get locale;

  Future<CockpitCapabilities> describeCapabilities();

  Future<CockpitCommandExecution> execute(CockpitCommand command);

  Future<CockpitCommandExecution> tap(Object? target);

  Future<CockpitCommandExecution> type(String value, {required Object into});

  Future<CockpitCommandExecution> clear(Object target);

  Future<CockpitCommandExecution> focus(Object target);

  Future<CockpitCommandExecution> press(
    CockpitTextInputAction action, {
    Object? target,
  });

  Future<CockpitCommandExecution> scroll(Object target);

  Future<CockpitCommandExecution> waitForUi();

  /// Waits until [target] is present, or until it is gone when [absent] is
  /// true. Waiting for absence is the shared way to assert that something
  /// disappeared: every runner surfaces it as the same protocol wait.
  Future<CockpitCommandExecution> waitFor(Object target, {bool absent});

  Future<CockpitCommandExecution> expectVisible(Object target);

  /// Asserts [target]'s text matches [expected] using [match]; the localized
  /// text form resolves against the active locale first.
  Future<CockpitCommandExecution> expectText(
    Object target,
    Object expected, {
    CockpitTextMatchMode match,
  });

  /// Reads the current target tree back as a [CockpitSnapshot] so scenario
  /// code can inspect real state instead of only issuing assertions.
  Future<CockpitSnapshot> collectSnapshot({CockpitSnapshotOptions options});

  /// Reads app-authored state — whatever the application chose to expose
  /// through its app state provider, evaluated at call time. Targets without
  /// a provider answer with an unsupported-capability failure, which the
  /// runner reports as a blocked attempt.
  Future<Map<String, Object?>> describeApp();

  /// Invokes an app-registered action by [name] with optional [arguments].
  ///
  /// Only actions the application registered through its app-actions map can
  /// run; the handler's optional return value comes back normalized and
  /// redacted, and handler failures surface as command errors. Targets
  /// without registered actions answer with an unsupported-capability
  /// failure, which the runner reports as a blocked attempt.
  Future<Map<String, Object?>?> appAction(
    String name, {
    Map<String, Object?>? arguments,
  });

  Future<CockpitCommandExecution> screenshot();

  Future<CockpitPerformanceReport> profile(
    Future<void> Function() action, {
    String name,
  });
}

/// Optional deterministic world capability exposed by world-aware testers.
abstract interface class CockpitWorldTestSurface {
  Future<CockpitWorldResult> applyWorld(
    CockpitWorld world, {
    bool persist = false,
  });

  Future<CockpitWorldResult> clearWorld({bool persist = false});

  Future<T> withWorld<T>(
    CockpitWorld world,
    Future<T> Function() action, {
    bool persist = false,
  });

  Future<void> assertWorldHits(String ruleId, {int minHits = 1, int? maxHits});
}

int _paritySequence = 0;

/// Full 5.0 parity helpers shared across every [CockpitTester] implementation
/// without breaking existing classes that `implements CockpitTester`.
extension CockpitTesterV5Parity on CockpitTester {
  CockpitWorldTestSurface _requireWorldSurface() {
    final Object self = this;
    if (self is CockpitWorldTestSurface) {
      return self;
    }
    throw const CockpitTestCapabilityException('world');
  }

  Future<CockpitWorldResult> applyWorld(
    CockpitWorld world, {
    bool persist = false,
  }) => _requireWorldSurface().applyWorld(world, persist: persist);

  Future<CockpitWorldResult> clearWorld({bool persist = false}) =>
      _requireWorldSurface().clearWorld(persist: persist);

  Future<T> withWorld<T>(
    CockpitWorld world,
    Future<T> Function() action, {
    bool persist = false,
  }) => _requireWorldSurface().withWorld(world, action, persist: persist);

  Future<void> assertWorldHits(
    String ruleId, {
    int minHits = 1,
    int? maxHits,
  }) => _requireWorldSurface().assertWorldHits(
    ruleId,
    minHits: minHits,
    maxHits: maxHits,
  );

  Future<CockpitCommandExecution> assertNoRuntimeErrors({
    bool includeWarnings = false,
    List<String> ignoreErrorPatterns = const <String>[],
    Duration? timeout,
  }) => _runParity(
    CockpitCommandType.assertNoRuntimeErrors,
    timeout: timeout,
    parameters: <String, Object?>{
      if (includeWarnings) 'includeWarnings': true,
      if (ignoreErrorPatterns.isNotEmpty)
        'ignoreErrorPatterns': ignoreErrorPatterns,
    },
  );

  Future<CockpitStyleSnapshot> inspectStyle({
    Object? target,
    int? maxNodes,
    Duration? timeout,
  }) async {
    final execution = await _runParity(
      CockpitCommandType.inspectStyle,
      target: target,
      timeout: timeout,
      parameters: <String, Object?>{'maxNodes': ?maxNodes},
    );
    final raw = execution.result.snapshot;
    if (raw == null) {
      throw StateError('Cockpit inspectStyle command returned no snapshot.');
    }
    return CockpitStyleSnapshot.fromJson(raw);
  }

  Future<CockpitCommandExecution> assertStyle(
    Object target,
    Map<String, Object?> style, {
    double tolerance = 0,
    Duration? timeout,
  }) => _runParity(
    CockpitCommandType.assertStyle,
    target: target,
    timeout: timeout,
    parameters: <String, Object?>{
      'style': style,
      if (tolerance != 0) 'tolerance': tolerance,
    },
  );

  Future<CockpitCommandExecution> expectScreenshot({
    required String baseline,
    String name = 'screenshot',
    Object? target,
    double pixelTolerance = 0.1,
    double maxDifferingPixelRatio = 0.01,
    List<Map<String, num>>? ignoreRegions,
    String? comparisonMode,
    String? captureLayer,
    Duration? timeout,
  }) => _runParity(
    CockpitCommandType.assertScreenshot,
    target: target,
    timeout: timeout,
    parameters: <String, Object?>{
      'baseline': baseline,
      'name': name,
      'pixelTolerance': pixelTolerance,
      'maxDifferingPixelRatio': maxDifferingPixelRatio,
      'ignoreRegions': ?ignoreRegions,
      'comparisonMode': ?comparisonMode,
      'captureLayer': ?captureLayer,
    },
  );

  Future<CockpitCommandExecution> navigate(
    String path, {
    Map<String, String> query = const <String, String>{},
    Map<String, Object?> params = const <String, Object?>{},
    String? mode,
    Duration? timeout,
  }) {
    if (mode != null &&
        mode != 'push' &&
        mode != 'replace' &&
        mode != 'reset') {
      throw ArgumentError.value(
        mode,
        'mode',
        'Must be push, replace, or reset.',
      );
    }
    return _runParity(
      CockpitCommandType.navigate,
      timeout: timeout,
      parameters: <String, Object?>{
        'path': path,
        if (query.isNotEmpty) 'query': query,
        if (params.isNotEmpty) 'params': params,
        'mode': ?mode,
      },
    );
  }

  Future<CockpitCommandExecution> openDeepLink(
    String url, {
    Duration? timeout,
  }) => _runParity(
    CockpitCommandType.openDeepLink,
    timeout: timeout,
    parameters: <String, Object?>{'url': url},
  );

  Future<CockpitCommandExecution> simulateLifecycle(
    String state, {
    Duration? timeout,
  }) => _runParity(
    CockpitCommandType.simulateLifecycle,
    timeout: timeout,
    parameters: <String, Object?>{'state': state},
  );

  Future<CockpitCommandExecution> setClipboard(
    String text, {
    Duration? timeout,
  }) => _runParity(
    CockpitCommandType.setClipboard,
    timeout: timeout,
    parameters: <String, Object?>{'text': text},
  );

  Future<CockpitCommandExecution> waitForEvent(
    String name, {
    Map<String, Object?>? where,
    Duration? timeout,
  }) => _runParity(
    CockpitCommandType.waitFor,
    timeout: timeout,
    parameters: <String, Object?>{'name': name, 'where': ?where},
  );

  Future<Map<String, Object?>> describeAppNamespaces(
    List<String>? namespaces, {
    Duration? timeout,
  }) async {
    final execution = await _runParity(
      CockpitCommandType.describeApp,
      timeout: timeout,
      parameters: <String, Object?>{'namespaces': ?namespaces},
    );
    return execution.result.appState ?? const <String, Object?>{};
  }

  Future<CockpitCommandExecution> doubleTap(
    Object? target, {
    Duration interval = const Duration(milliseconds: 90),
    Duration? timeout,
  }) => _runParity(
    CockpitCommandType.doubleTap,
    target: target,
    timeout: timeout,
    parameters: <String, Object?>{'intervalMs': interval.inMilliseconds},
  );

  Future<CockpitCommandExecution> longPress(
    Object? target, {
    Duration duration = const Duration(milliseconds: 600),
    Duration? timeout,
  }) => _runParity(
    CockpitCommandType.longPress,
    target: target,
    timeout: timeout,
    parameters: <String, Object?>{'durationMs': duration.inMilliseconds},
  );

  Future<CockpitCommandExecution> drag(
    Object? target, {
    required double dx,
    required double dy,
    Duration duration = const Duration(milliseconds: 220),
    Duration? timeout,
  }) => _runParity(
    CockpitCommandType.drag,
    target: target,
    timeout: timeout,
    parameters: <String, Object?>{
      'dx': dx,
      'dy': dy,
      'durationMs': duration.inMilliseconds,
    },
  );

  Future<CockpitCommandExecution> fling(
    Object? target, {
    required double dx,
    required double dy,
    required double velocity,
    Duration? timeout,
  }) => _runParity(
    CockpitCommandType.fling,
    target: target,
    timeout: timeout,
    parameters: <String, Object?>{'dx': dx, 'dy': dy, 'velocity': velocity},
  );

  Future<CockpitCommandExecution> hover(Object? target, {Duration? timeout}) =>
      _runParity(CockpitCommandType.hover, target: target, timeout: timeout);

  Future<CockpitCommandExecution> wheel({
    Object? target,
    required double dx,
    required double dy,
    int steps = 1,
    Duration? timeout,
  }) => _runParity(
    CockpitCommandType.wheel,
    target: target,
    timeout: timeout,
    parameters: <String, Object?>{
      'dx': dx,
      'dy': dy,
      if (steps != 1) 'steps': steps,
    },
  );

  Future<CockpitCommandExecution> expectAbsent(Object target) =>
      waitFor(target, absent: true);

  Future<CockpitCommandExecution> waitForIdle({
    bool includeNetwork = false,
    Duration? timeout,
  }) => _runParity(
    includeNetwork
        ? CockpitCommandType.waitForNetworkIdle
        : CockpitCommandType.waitForUiIdle,
    timeout: timeout,
  );

  Future<CockpitNetworkSnapshot?> readNetwork() async {
    final snapshot = await collectSnapshot(
      options: const CockpitSnapshotOptions(includeNetworkActivity: true),
    );
    return snapshot.network;
  }

  Future<List<CockpitRuntimeEvent>> readErrors() async {
    final snapshot = await collectSnapshot(
      options: const CockpitSnapshotOptions(includeRuntimeActivity: true),
    );
    return snapshot.runtime?.entries
            .where((event) => event.isError)
            .toList(growable: false) ??
        const <CockpitRuntimeEvent>[];
  }

  Future<List<CockpitRuntimeEvent>> readLogs() async {
    final snapshot = await collectSnapshot(
      options: const CockpitSnapshotOptions(includeRuntimeActivity: true),
    );
    return snapshot.runtime?.entries ?? const <CockpitRuntimeEvent>[];
  }

  Future<CockpitCommandExecution> setViewport({
    required int width,
    required int height,
    double? devicePixelRatio,
    Duration? timeout,
  }) {
    if (width <= 0 || height <= 0) {
      throw ArgumentError('Viewport dimensions must be positive.');
    }
    if (devicePixelRatio != null &&
        (!devicePixelRatio.isFinite || devicePixelRatio <= 0)) {
      throw ArgumentError.value(
        devicePixelRatio,
        'devicePixelRatio',
        'Must be positive and finite.',
      );
    }
    return _runParity(
      CockpitCommandType.system,
      timeout: timeout,
      parameters: <String, Object?>{
        'action': 'resizeViewport',
        'width': width,
        'height': height,
        'devicePixelRatio': ?devicePixelRatio,
      },
    );
  }

  Future<CockpitCommandExecution> _runParity(
    CockpitCommandType type, {
    Object? target,
    Map<String, Object?> parameters = const <String, Object?>{},
    Duration? timeout,
  }) async {
    final command = CockpitCommand(
      commandId: 'parity-${++_paritySequence}-${type.name}',
      commandType: type,
      locator: _parityLocator(target),
      parameters: parameters,
      timeoutMs: timeout?.inMilliseconds,
    );
    final execution = await execute(command);
    if (!execution.result.success) {
      throw CockpitTestCommandException(command: command, execution: execution);
    }
    return execution;
  }
}

CockpitLocator? _parityLocator(Object? target) {
  if (target == null) return null;
  if (target is CockpitLocator) return target;
  if (target is String) return CockpitSelector.parse(target);
  throw ArgumentError.value(
    target,
    'target',
    'A target must be a selector String or CockpitLocator.',
  );
}
