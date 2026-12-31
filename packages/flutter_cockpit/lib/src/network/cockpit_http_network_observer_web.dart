import '../world/cockpit_http_world_transport.dart';
import '../world/cockpit_ws_world_transport.dart';
import 'cockpit_http_network_observer_shared.dart';
import 'cockpit_network_observer.dart';
import 'cockpit_network_query.dart';
import 'cockpit_network_snapshot.dart';

export 'cockpit_http_network_observer_shared.dart';

/// Web/Wasm placeholder for [CockpitHttpNetworkObserver]; global
/// `HttpOverrides` interception requires `dart:io`.
final class CockpitHttpNetworkObserver implements CockpitNetworkObserver {
  CockpitHttpNetworkObserver({
    this.maxRetainedEntries = 200,
    this.maxHeaderCount = 24,
    this.maxHeaderValueLength = 256,
    this.maxBodyBytes = 4096,
    this.captureHeaders = true,
    this.captureBodies = true,
    this.retainCapturedBodies = false,
    this.maxCapturedBodyBytes = defaultMaxCapturedBodyBytes,
    this.maxCapturedBodyEntries = defaultMaxCapturedBodyEntries,
    this.redact = true,
    this.maxWebSocketFrames = 24,
    this.maxWebSocketPreviewBytes = 1024,
    this.captureFilter,
    this.wsWorld,
    CockpitNetworkTickHandler? tickHandler,
  });

  static const int defaultMaxCapturedBodyBytes = 128 * 1024;
  static const int defaultMaxCapturedBodyEntries = 64;

  final int maxRetainedEntries;
  final int maxHeaderCount;
  final int maxHeaderValueLength;
  final int maxBodyBytes;
  final bool captureHeaders;
  final bool captureBodies;
  final bool retainCapturedBodies;
  final int maxCapturedBodyBytes;
  final int maxCapturedBodyEntries;
  final bool redact;
  final int maxWebSocketFrames;
  final int maxWebSocketPreviewBytes;
  final CockpitNetworkCaptureFilter? captureFilter;

  CockpitHttpWorldTransport? world;
  CockpitWsWorldTransport? wsWorld;
  void Function(String message)? onWorldWarning;
  int? excludedLoopbackPort;

  bool get hasAttachedParentOverrides => true;

  void attachParentOverrides(Object? overrides) {}

  CockpitCapturedNetworkBody? readCapturedBody(String requestId) => null;

  @override
  CockpitNetworkSnapshot snapshot({
    int maxEntries = 10,
    CockpitNetworkQuery query = const CockpitNetworkQuery(),
  }) => CockpitNetworkSnapshot(
    totalEntryCount: 0,
    failureCount: 0,
    entries: const [],
    endpointSummaries: const [],
    capturedEntryCount: 0,
    inFlightCount: 0,
    query: query,
    truncated: false,
  );

  @override
  Future<bool> waitForIdle({
    Duration quietWindow = const Duration(milliseconds: 150),
    Duration timeout = const Duration(seconds: 2),
  }) => Future<bool>.value(true);

  @override
  void clear() {}
}
