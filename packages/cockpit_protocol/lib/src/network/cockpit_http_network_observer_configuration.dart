final class CockpitHttpNetworkObserverConfiguration {
  /// Creates a CockpitHttpNetworkObserverConfiguration.
  const CockpitHttpNetworkObserverConfiguration({
    this.maxRetainedEntries = 200,
    this.maxHeaderCount = 24,
    this.maxHeaderValueLength = 256,
    this.maxBodyBytes = 4096,
    this.captureHeaders = true,
    this.captureBodies = true,
    this.retainCapturedBodies = true,
    this.maxCapturedBodyBytes = defaultMaxCapturedBodyBytes,
    this.maxCapturedBodyEntries = defaultMaxCapturedBodyEntries,
    this.redact = true,
    this.maxWebSocketFrames = 24,
    this.maxWebSocketPreviewBytes = 1024,
  }) : assert(
         maxCapturedBodyBytes >= 0,
         'maxCapturedBodyBytes must be non-negative.',
       ),
       assert(
         maxCapturedBodyEntries >= 0,
         'maxCapturedBodyEntries must be non-negative.',
       );

  static const int defaultMaxCapturedBodyBytes = 1 << 20;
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
  final int maxWebSocketFrames;
  final int maxWebSocketPreviewBytes;

  /// Removes credential values from captured diagnostics by default.
  ///
  /// Set this to false only in a development-only entrypoint when the raw
  /// request and response values are required for local diagnosis.
  final bool redact;

  CockpitHttpNetworkObserverConfiguration copyWith({
    int? maxRetainedEntries,
    int? maxHeaderCount,
    int? maxHeaderValueLength,
    int? maxBodyBytes,
    bool? captureHeaders,
    bool? captureBodies,
    bool? retainCapturedBodies,
    int? maxCapturedBodyBytes,
    int? maxCapturedBodyEntries,
    bool? redact,
    int? maxWebSocketFrames,
    int? maxWebSocketPreviewBytes,
  }) {
    return CockpitHttpNetworkObserverConfiguration(
      maxRetainedEntries: maxRetainedEntries ?? this.maxRetainedEntries,
      maxHeaderCount: maxHeaderCount ?? this.maxHeaderCount,
      maxHeaderValueLength: maxHeaderValueLength ?? this.maxHeaderValueLength,
      maxBodyBytes: maxBodyBytes ?? this.maxBodyBytes,
      captureHeaders: captureHeaders ?? this.captureHeaders,
      captureBodies: captureBodies ?? this.captureBodies,
      retainCapturedBodies: retainCapturedBodies ?? this.retainCapturedBodies,
      maxCapturedBodyBytes: maxCapturedBodyBytes ?? this.maxCapturedBodyBytes,
      maxCapturedBodyEntries:
          maxCapturedBodyEntries ?? this.maxCapturedBodyEntries,
      redact: redact ?? this.redact,
      maxWebSocketFrames: maxWebSocketFrames ?? this.maxWebSocketFrames,
      maxWebSocketPreviewBytes:
          maxWebSocketPreviewBytes ?? this.maxWebSocketPreviewBytes,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitHttpNetworkObserverConfiguration &&
            other.maxRetainedEntries == maxRetainedEntries &&
            other.maxHeaderCount == maxHeaderCount &&
            other.maxHeaderValueLength == maxHeaderValueLength &&
            other.maxBodyBytes == maxBodyBytes &&
            other.captureHeaders == captureHeaders &&
            other.captureBodies == captureBodies &&
            other.retainCapturedBodies == retainCapturedBodies &&
            other.maxCapturedBodyBytes == maxCapturedBodyBytes &&
            other.maxCapturedBodyEntries == maxCapturedBodyEntries &&
            other.maxWebSocketFrames == maxWebSocketFrames &&
            other.maxWebSocketPreviewBytes == maxWebSocketPreviewBytes &&
            other.redact == redact;
  }

  @override
  int get hashCode => Object.hash(
    maxRetainedEntries,
    maxHeaderCount,
    maxHeaderValueLength,
    maxBodyBytes,
    captureHeaders,
    captureBodies,
    retainCapturedBodies,
    maxCapturedBodyBytes,
    maxCapturedBodyEntries,
    maxWebSocketFrames,
    maxWebSocketPreviewBytes,
    redact,
  );
}
