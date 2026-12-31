typedef CockpitNetworkTickHandler = Future<void> Function(Duration duration);
typedef CockpitNetworkCaptureFilter = bool Function(String method, Uri uri);

/// Bounded, optionally redacted request and response body capture keyed by
/// [CockpitNetworkEntry.requestId] for `dev world capture` and Recorder 2.0.
final class CockpitCapturedNetworkBody {
  const CockpitCapturedNetworkBody({
    required this.requestId,
    this.requestBody,
    this.responseBody,
    this.requestBodyTruncated = false,
    this.responseBodyTruncated = false,
  });

  final String requestId;
  final String? requestBody;
  final String? responseBody;
  final bool requestBodyTruncated;
  final bool responseBodyTruncated;

  Map<String, Object?> toJson() => <String, Object?>{
    'requestId': requestId,
    if (requestBody != null) 'requestBody': requestBody,
    if (responseBody != null) 'responseBody': responseBody,
    if (requestBodyTruncated) 'requestBodyTruncated': true,
    if (responseBodyTruncated) 'responseBodyTruncated': true,
  };
}
