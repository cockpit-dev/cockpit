import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:ui';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'cockpit_runtime_event.dart';
import 'cockpit_runtime_observer.dart';
import 'cockpit_runtime_query.dart';
import 'cockpit_runtime_snapshot.dart';
import 'cockpit_short_id.dart';

typedef CockpitRuntimeCurrentRouteProvider = String? Function();
typedef CockpitRuntimeCriticalEventHandler =
    void Function(CockpitRuntimeEvent event);

final class CockpitFlutterRuntimeObserver implements CockpitRuntimeObserver {
  CockpitFlutterRuntimeObserver({
    required CockpitRuntimeCurrentRouteProvider routeNameProvider,
    this.onCriticalEvent,
    this.captureDebugPrint = true,
    this.capturePrint = true,
    this.maxRetainedEvents = 120,
    this.maxMessageLength = 512,
    this.maxDetailLength = 512,
    this.maxStackTraceLines = 12,
  }) : _routeNameProvider = routeNameProvider {
    _install();
  }

  final CockpitRuntimeCurrentRouteProvider _routeNameProvider;
  final CockpitRuntimeCriticalEventHandler? onCriticalEvent;
  final bool captureDebugPrint;
  final bool capturePrint;
  final int maxRetainedEvents;
  final int maxMessageLength;
  final int maxDetailLength;
  final int maxStackTraceLines;
  final ListQueue<CockpitRuntimeEvent> _events =
      ListQueue<CockpitRuntimeEvent>();
  final ListQueue<CockpitRuntimeEvent> _fatalErrors =
      ListQueue<CockpitRuntimeEvent>();
  final ListQueue<CockpitEmittedRuntimeEvent> _emittedEvents =
      ListQueue<CockpitEmittedRuntimeEvent>();

  FlutterExceptionHandler? _previousFlutterErrorHandler;
  ErrorCallback? _previousPlatformErrorHandler;
  DebugPrintCallback? _previousDebugPrint;
  bool _disposed = false;
  bool _installedDebugPrintOverride = false;
  int _suppressFlutterErrorRecordingDepth = 0;

  T runWithDiagnosticsZone<T>(
    T Function() body, {
    void Function(Object error, StackTrace stackTrace)? onError,
  }) {
    T? result;
    var completed = false;
    Object? syncError;
    StackTrace? syncStackTrace;
    runZonedGuarded(
      () {
        try {
          result = body();
          completed = true;
        } on Object catch (error, stackTrace) {
          syncError = error;
          syncStackTrace = stackTrace;
        }
      },
      (error, stackTrace) {
        recordUnhandledError(error, stackTrace, source: 'Zone');
        final handler = onError;
        if (handler != null) {
          handler(error, stackTrace);
        } else {
          _suppressFlutterErrorRecordingDepth += 1;
          try {
            FlutterError.reportError(
              FlutterErrorDetails(exception: error, stack: stackTrace),
            );
          } finally {
            _suppressFlutterErrorRecordingDepth -= 1;
          }
        }
      },
      zoneSpecification: capturePrint
          ? ZoneSpecification(
              print: (self, parent, zone, line) {
                recordDebugLog(line, source: 'print');
                parent.print(zone, line);
              },
            )
          : null,
    );
    if (!completed) {
      Error.throwWithStackTrace(syncError!, syncStackTrace!);
    }
    return result as T;
  }

  /// Summarizes all retained runtime errors, layout overflows, silent
  /// framework diagnostics, and any mounted [ErrorWidget] instances under
  /// [rootElement].
  CockpitRuntimeErrorSummary summarizeRuntimeErrors({Element? rootElement}) {
    final retained = Set<CockpitRuntimeEvent>.identity()..addAll(_events);
    final merged = <CockpitRuntimeEvent>[
      for (final event in _fatalErrors)
        if (!retained.contains(event)) event,
      ..._events,
    ];
    return _summarizeRuntimeEvents(merged, rootElement: rootElement);
  }

  @override
  CockpitRuntimeSnapshot snapshot({
    int maxEntries = 8,
    CockpitRuntimeQuery query = const CockpitRuntimeQuery(),
  }) {
    final matchingEntries = _events
        .where((entry) => _matchesQuery(entry, query))
        .toList(growable: false);
    final boundedMax = maxEntries < 0 ? 0 : maxEntries;
    final startIndex = matchingEntries.length > boundedMax
        ? matchingEntries.length - boundedMax
        : 0;
    final visibleEntries = boundedMax == 0
        ? const <CockpitRuntimeEvent>[]
        : matchingEntries.sublist(startIndex);
    return CockpitRuntimeSnapshot(
      totalEntryCount: matchingEntries.length,
      errorCount: matchingEntries.where((entry) => entry.isError).length,
      warningCount: matchingEntries.where((entry) => entry.isWarning).length,
      entries: visibleEntries,
      capturedEntryCount: _events.length,
      query: query,
      truncated: matchingEntries.length > visibleEntries.length,
    );
  }

  /// Records a structured namespaced event emitted via `CockpitEventSink`
  /// into both the typed event ring buffer (for `waitFor(runtimeEvent)`) and
  /// the general runtime activity log.
  void recordEmittedEvent(
    String name, [
    Map<String, Object?> payload = const <String, Object?>{},
  ]) {
    if (_disposed || name.trim().isEmpty) {
      return;
    }
    final recordedAt = DateTime.now().toUtc();
    final routeName = _routeNameProvider();
    final frozenPayload = Map<String, Object?>.unmodifiable(payload);
    _emittedEvents.add(
      CockpitEmittedRuntimeEvent(
        name: name,
        payload: frozenPayload,
        recordedAt: recordedAt,
        routeName: routeName,
      ),
    );
    while (_emittedEvents.length > maxRetainedEvents) {
      _emittedEvents.removeFirst();
    }
    String? encodedPayload;
    if (frozenPayload.isNotEmpty) {
      try {
        encodedPayload = jsonEncode(frozenPayload);
      } on Object {
        encodedPayload = '$frozenPayload';
      }
    }
    _record(
      CockpitRuntimeEvent(
        eventId: _nextEventId(),
        kind: CockpitRuntimeEventKind.debugLog,
        severity: CockpitRuntimeEventSeverity.info,
        message: _truncate(name, maxMessageLength),
        recordedAt: recordedAt,
        routeName: routeName,
        source: 'extension',
        details: _boundedDetails(<String, String>{
          'eventType': 'runtimeEvent',
          'eventName': name,
          'payload': ?encodedPayload,
        }),
      ),
    );
  }

  /// Returns retained emitted events matching [name] and optional JSON subset
  /// [where].
  List<CockpitEmittedRuntimeEvent> emittedEventsMatching({
    required String name,
    Map<String, Object?>? where,
  }) {
    return _emittedEvents
        .where(
          (event) =>
              event.name == name &&
              (where == null || _jsonSubsetMatches(event.payload, where)),
        )
        .toList(growable: false);
  }

  @override
  void clear() {
    _events.clear();
    _fatalErrors.clear();
    _emittedEvents.clear();
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    if (identical(FlutterError.onError, _handleFlutterError)) {
      FlutterError.onError = _previousFlutterErrorHandler;
    }
    if (identical(PlatformDispatcher.instance.onError, _handlePlatformError)) {
      PlatformDispatcher.instance.onError = _previousPlatformErrorHandler;
    }
    if (_installedDebugPrintOverride &&
        identical(debugPrint, _handleDebugPrint)) {
      debugPrint = _previousDebugPrint ?? debugPrintThrottled;
    }
    _disposed = true;
  }

  @visibleForTesting
  void recordDebugLog(
    String? message, {
    String? source,
    Map<String, String> details = const <String, String>{},
  }) {
    if (message == null || message.isEmpty) {
      return;
    }
    _record(
      CockpitRuntimeEvent(
        eventId: _nextEventId(),
        kind: CockpitRuntimeEventKind.debugLog,
        severity: CockpitRuntimeEventSeverity.info,
        message: _truncate(message, maxMessageLength),
        recordedAt: DateTime.now().toUtc(),
        routeName: _routeNameProvider(),
        source: source ?? 'debugPrint',
        details: _boundedDetails(details),
      ),
    );
  }

  /// Records a non-fatal diagnostic warning without triggering fatal error
  /// callbacks or runtime error gates.
  void recordWarning(
    String? message, {
    String? source,
    Map<String, String> details = const <String, String>{},
  }) {
    if (message == null || message.isEmpty) {
      return;
    }
    _record(
      CockpitRuntimeEvent(
        eventId: _nextEventId(),
        kind: CockpitRuntimeEventKind.debugLog,
        severity: CockpitRuntimeEventSeverity.warning,
        message: _truncate(message, maxMessageLength),
        recordedAt: DateTime.now().toUtc(),
        routeName: _routeNameProvider(),
        source: source ?? 'flutter_cockpit',
        details: _boundedDetails(details),
      ),
    );
  }

  @visibleForTesting
  void recordUnhandledError(
    Object error,
    StackTrace stackTrace, {
    String? source,
  }) {
    _recordCritical(
      CockpitRuntimeEvent(
        eventId: _nextEventId(),
        kind: CockpitRuntimeEventKind.uncaughtError,
        severity: CockpitRuntimeEventSeverity.error,
        message: _truncate(error.toString(), maxMessageLength),
        recordedAt: DateTime.now().toUtc(),
        routeName: _routeNameProvider(),
        source: source ?? 'PlatformDispatcher.onError',
        stackTracePreview: _formatStackTrace(stackTrace),
        stackTraceTruncated: _stackTraceWasTruncated(stackTrace),
      ),
    );
  }

  @visibleForTesting
  void recordFlutterFrameworkError(
    FlutterErrorDetails details, {
    String? source,
  }) {
    final exceptionMessage = details.exceptionAsString();
    final library = details.library;
    final isSilent = details.silent;
    final isLayoutOverflow = _isLayoutOverflowError(exceptionMessage);
    final event = CockpitRuntimeEvent(
      eventId: _nextEventId(),
      kind: CockpitRuntimeEventKind.flutterError,
      severity: isSilent
          ? CockpitRuntimeEventSeverity.warning
          : CockpitRuntimeEventSeverity.error,
      message: _truncate(exceptionMessage, maxMessageLength),
      recordedAt: DateTime.now().toUtc(),
      routeName: _routeNameProvider(),
      source: source ?? library ?? 'FlutterError.onError',
      details: _boundedDetails(<String, String>{
        if (library != null && library.isNotEmpty) 'library': library,
        if (details.context != null) 'context': '${details.context}',
        if (isSilent) 'silent': 'true',
        if (isLayoutOverflow) ...const <String, String>{
          'isLayoutOverflow': 'true',
          'category': 'layoutOverflow',
        },
      }),
      stackTracePreview: details.stack == null
          ? null
          : _formatStackTrace(details.stack!),
      stackTraceTruncated: details.stack == null
          ? false
          : _stackTraceWasTruncated(details.stack!),
    );
    if (isSilent) {
      _record(event);
    } else {
      _recordCritical(event);
    }
  }

  void _install() {
    _previousFlutterErrorHandler = FlutterError.onError;
    FlutterError.onError = _handleFlutterError;
    _previousPlatformErrorHandler = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = _handlePlatformError;
    if (captureDebugPrint && !_isTestWidgetsBinding()) {
      _previousDebugPrint = debugPrint;
      debugPrint = _handleDebugPrint;
      _installedDebugPrintOverride = true;
    }
  }

  void _handleFlutterError(FlutterErrorDetails details) {
    if (_suppressFlutterErrorRecordingDepth == 0) {
      recordFlutterFrameworkError(details);
    }
    _previousFlutterErrorHandler?.call(details);
  }

  bool _handlePlatformError(Object error, StackTrace stackTrace) {
    recordUnhandledError(error, stackTrace);
    return _previousPlatformErrorHandler?.call(error, stackTrace) ?? false;
  }

  void _handleDebugPrint(String? message, {int? wrapWidth}) {
    recordDebugLog(message);
    final previous = _previousDebugPrint;
    if (previous != null) {
      previous(message, wrapWidth: wrapWidth);
    }
  }

  void _recordCritical(CockpitRuntimeEvent event) {
    _record(event);
    if (!_disposed && maxRetainedEvents > 0) {
      _fatalErrors.add(event);
      while (_fatalErrors.length > maxRetainedEvents) {
        _fatalErrors.removeFirst();
      }
    }
    onCriticalEvent?.call(event);
  }

  void _record(CockpitRuntimeEvent event) {
    if (_disposed) {
      return;
    }
    _events.add(event);
    while (_events.length > maxRetainedEvents) {
      _events.removeFirst();
    }
  }

  bool _matchesQuery(CockpitRuntimeEvent event, CockpitRuntimeQuery query) {
    if (query.onlyErrors && !event.isError) {
      return false;
    }
    final messageContains = query.messageContains;
    if (messageContains != null &&
        messageContains.isNotEmpty &&
        !event.message.contains(messageContains)) {
      return false;
    }
    return true;
  }

  String _nextEventId() => cockpitShortId('e');

  Map<String, String> _boundedDetails(Map<String, String> details) {
    final bounded = <String, String>{};
    for (final entry in details.entries) {
      bounded[entry.key] = _truncate(entry.value, maxDetailLength);
    }
    return Map<String, String>.unmodifiable(bounded);
  }

  String _truncate(String value, int maxLength) {
    if (maxLength <= 0 || value.length <= maxLength) {
      return value;
    }
    return '${value.substring(0, maxLength)}...';
  }

  String _formatStackTrace(StackTrace stackTrace) {
    final lines = stackTrace
        .toString()
        .trimRight()
        .split('\n')
        .where((line) => line.trim().isNotEmpty)
        .toList(growable: false);
    final bounded =
        maxStackTraceLines <= 0 || lines.length <= maxStackTraceLines
        ? lines
        : lines.take(maxStackTraceLines).toList(growable: false);
    return bounded.join('\n');
  }

  bool _stackTraceWasTruncated(StackTrace stackTrace) {
    if (maxStackTraceLines <= 0) {
      return false;
    }
    final lines = stackTrace
        .toString()
        .trimRight()
        .split('\n')
        .where((line) => line.trim().isNotEmpty);
    return lines.length > maxStackTraceLines;
  }

  bool _isTestWidgetsBinding() {
    WidgetsBinding binding;
    try {
      binding = WidgetsBinding.instance;
    } catch (_) {
      return false;
    }
    return binding.runtimeType.toString().contains('TestWidgetsFlutterBinding');
  }
}

/// Describes a mounted [ErrorWidget] discovered in the live widget tree.
final class CockpitMountedErrorWidget {
  CockpitMountedErrorWidget({
    required this.message,
    this.bounds,
    List<String> widgetPath = const <String>[],
  }) : widgetPath = List<String>.unmodifiable(widgetPath);

  final String message;
  final Rect? bounds;
  final List<String> widgetPath;

  Map<String, Object?> toJson() => <String, Object?>{
    'message': message,
    if (bounds != null)
      'bounds': <String, Object?>{
        'left': bounds!.left,
        'top': bounds!.top,
        'width': bounds!.width,
        'height': bounds!.height,
      },
    if (widgetPath.isNotEmpty) 'widgetPath': widgetPath,
  };

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitMountedErrorWidget &&
            other.message == message &&
            other.bounds == bounds &&
            listEquals(other.widgetPath, widgetPath);
  }

  @override
  int get hashCode => Object.hash(message, bounds, Object.hashAll(widgetPath));

  @override
  String toString() =>
      'CockpitMountedErrorWidget(message: $message, bounds: $bounds, widgetPath: $widgetPath)';
}

/// Aggregated runtime error state used for runtime error gating.
final class CockpitRuntimeErrorSummary {
  CockpitRuntimeErrorSummary({
    required this.errorCount,
    required this.warningCount,
    required this.silentErrorCount,
    required this.layoutOverflowCount,
    List<CockpitMountedErrorWidget> mountedErrorWidgets =
        const <CockpitMountedErrorWidget>[],
    List<CockpitRuntimeEvent> errors = const <CockpitRuntimeEvent>[],
  }) : mountedErrorWidgets = List<CockpitMountedErrorWidget>.unmodifiable(
         mountedErrorWidgets,
       ),
       errors = List<CockpitRuntimeEvent>.unmodifiable(errors);

  final int errorCount;
  final int warningCount;
  final int silentErrorCount;
  final int layoutOverflowCount;
  final List<CockpitMountedErrorWidget> mountedErrorWidgets;
  final List<CockpitRuntimeEvent> errors;

  bool get hasFatalErrors => errorCount > 0 || mountedErrorWidgets.isNotEmpty;
  bool get hasLayoutOverflow => layoutOverflowCount > 0;

  Map<String, Object?> toJson() => <String, Object?>{
    'hasFatalErrors': hasFatalErrors,
    'errorCount': errorCount,
    'warningCount': warningCount,
    'silentErrorCount': silentErrorCount,
    'layoutOverflowCount': layoutOverflowCount,
    'mountedErrorWidgetCount': mountedErrorWidgets.length,
    if (mountedErrorWidgets.isNotEmpty)
      'mountedErrorWidgets': mountedErrorWidgets
          .map((widget) => widget.toJson())
          .toList(growable: false),
    if (errors.isNotEmpty)
      'errors': errors.map((event) => event.toJson()).toList(growable: false),
  };
}

/// Inspects the widget tree rooted at [root] and returns every mounted
/// [ErrorWidget] instance with its message, global bounds, and widget path.
List<CockpitMountedErrorWidget> inspectMountedErrorWidgets(Element? root) {
  if (root == null || !root.mounted) {
    return const <CockpitMountedErrorWidget>[];
  }
  final found = <CockpitMountedErrorWidget>[];
  final path = <String>[];

  void visit(Element element) {
    if (!element.mounted) {
      return;
    }
    final widget = element.widget;
    path.add(widget.runtimeType.toString());
    if (widget is ErrorWidget) {
      found.add(
        CockpitMountedErrorWidget(
          message: widget.message,
          bounds: _resolveElementBounds(element),
          widgetPath: List<String>.of(path),
        ),
      );
    }
    element.visitChildElements(visit);
    path.removeLast();
  }

  visit(root);
  return List<CockpitMountedErrorWidget>.unmodifiable(found);
}

/// Builds a [CockpitRuntimeErrorSummary] from an active [observer], an
/// explicit [runtimeSnapshot], and/or mounted [ErrorWidget] instances under
/// [rootElement].
CockpitRuntimeErrorSummary summarizeRuntimeErrors({
  CockpitRuntimeObserver? observer,
  CockpitRuntimeSnapshot? runtimeSnapshot,
  Element? rootElement,
}) {
  if (observer case final CockpitFlutterRuntimeObserver flutterObserver) {
    return flutterObserver.summarizeRuntimeErrors(rootElement: rootElement);
  }
  final snapshot = runtimeSnapshot ?? observer?.snapshot(maxEntries: 10000);
  return _summarizeRuntimeEvents(
    snapshot?.entries ?? const <CockpitRuntimeEvent>[],
    rootElement: rootElement,
  );
}

CockpitRuntimeErrorSummary _summarizeRuntimeEvents(
  Iterable<CockpitRuntimeEvent> events, {
  Element? rootElement,
}) {
  var errorCount = 0;
  var warningCount = 0;
  var silentErrorCount = 0;
  var layoutOverflowCount = 0;
  final fatalErrors = <CockpitRuntimeEvent>[];

  for (final event in events) {
    if (event.isError) {
      errorCount += 1;
      fatalErrors.add(event);
    } else if (event.isWarning) {
      warningCount += 1;
    }
    if (event.details['silent'] == 'true') {
      silentErrorCount += 1;
    }
    if (event.details['isLayoutOverflow'] == 'true' ||
        event.details['category'] == 'layoutOverflow') {
      layoutOverflowCount += 1;
    }
  }

  return CockpitRuntimeErrorSummary(
    errorCount: errorCount,
    warningCount: warningCount,
    silentErrorCount: silentErrorCount,
    layoutOverflowCount: layoutOverflowCount,
    mountedErrorWidgets: inspectMountedErrorWidgets(rootElement),
    errors: fatalErrors,
  );
}

bool _isLayoutOverflowError(String message) {
  return message.contains('A RenderFlex overflowed by') ||
      message.contains('RenderFlex overflowed');
}

/// Structured namespaced event emitted by a Cockpit app extension.
final class CockpitEmittedRuntimeEvent {
  CockpitEmittedRuntimeEvent({
    required this.name,
    required Map<String, Object?> payload,
    required this.recordedAt,
    this.routeName,
  }) : payload = Map<String, Object?>.unmodifiable(payload);

  final String name;
  final Map<String, Object?> payload;
  final DateTime recordedAt;
  final String? routeName;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    if (payload.isNotEmpty) 'payload': payload,
    'recordedAt': recordedAt.toUtc().toIso8601String(),
    if (routeName != null) 'routeName': routeName,
  };
}

bool _jsonSubsetMatches(Object? actual, Object? expected) {
  if (expected is Map) {
    if (actual is! Map) {
      return false;
    }
    for (final entry in expected.entries) {
      if (!actual.containsKey(entry.key) ||
          !_jsonSubsetMatches(actual[entry.key], entry.value)) {
        return false;
      }
    }
    return true;
  }
  return const DeepCollectionEquality().equals(actual, expected);
}

Rect? _resolveElementBounds(Element element) {
  final renderObject = element.renderObject;
  if (renderObject is! RenderBox ||
      !renderObject.attached ||
      !renderObject.hasSize) {
    return null;
  }
  try {
    final origin = renderObject.localToGlobal(Offset.zero);
    return origin & renderObject.size;
  } on Object {
    return null;
  }
}
