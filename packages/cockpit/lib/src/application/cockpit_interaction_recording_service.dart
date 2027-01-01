import 'dart:convert';
import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;

import '../remote/cockpit_remote_session_client.dart';
import 'cockpit_application_service_exception.dart';
import 'cockpit_world_capture_service.dart';

/// Executes one `recorder.*` supervisor operation with the session-scoped
/// input the interaction recording service assembled.
typedef CockpitInteractionRecorderOperation =
    Future<CockpitOperationResult> Function(
      String kind,
      Map<String, Object?> input,
    );

/// Reads full captured HTTP response bytes for a supervised `network.body`
/// artifact reference when recording with `captureWorld: true`.
typedef CockpitRecorderArtifactReader =
    Future<List<int>> Function({
      required String artifactId,
      required String name,
      required String mediaType,
    });

/// Optional provider of captured HTTP exchanges for deterministic exports.
typedef CockpitRecorderHttpExchangeProvider =
    Future<List<CockpitCapturedHttpExchange>> Function();

/// Configuration forwarded to [cockpitBuildCapturedWorld] during Recorder 2.0
/// exports.
final class CockpitWorldCaptureConfig {
  const CockpitWorldCaptureConfig({
    this.excludedHosts = const <String>{},
    this.excludedPorts = const <int>{},
    this.includeBinary = false,
    this.includeAssets = false,
    this.maxInlineBodyBytes = cockpitWorldInlineBodyMaximumBytes,
    this.unmatchedPolicy = CockpitWorldUnmatchedPolicy.passthrough,
  });

  final Set<String> excludedHosts;
  final Set<int> excludedPorts;
  final bool includeBinary;
  final bool includeAssets;
  final int maxInlineBodyBytes;
  final CockpitWorldUnmatchedPolicy unmatchedPolicy;

  factory CockpitWorldCaptureConfig.fromJson(Object? value) {
    if (value is! Map<Object?, Object?>) {
      throw const FormatException('worldCaptureConfig must be an object.');
    }
    const allowed = <String>{
      'excludedHosts',
      'excludedPorts',
      'includeBinary',
      'includeAssets',
      'maxInlineBodyBytes',
      'unmatchedPolicy',
    };
    for (final key in value.keys) {
      if (key is! String || !allowed.contains(key)) {
        throw FormatException('Unknown worldCaptureConfig field "$key".');
      }
    }
    final rawHosts = value['excludedHosts'];
    final excludedHosts = rawHosts == null
        ? const <String>{}
        : rawHosts is List<Object?> && rawHosts.every((item) => item is String)
        ? rawHosts.cast<String>().toSet()
        : throw const FormatException(
            'worldCaptureConfig.excludedHosts must be a string list.',
          );
    final rawPorts = value['excludedPorts'];
    final excludedPorts = rawPorts == null
        ? const <int>{}
        : rawPorts is List<Object?> &&
              rawPorts.every((item) => item is int && item > 0 && item <= 65535)
        ? rawPorts.cast<int>().toSet()
        : throw const FormatException(
            'worldCaptureConfig.excludedPorts must be a port integer list.',
          );
    final rawIncludeBinary = value['includeBinary'];
    if (rawIncludeBinary != null && rawIncludeBinary is! bool) {
      throw const FormatException(
        'worldCaptureConfig.includeBinary must be a boolean.',
      );
    }
    final rawIncludeAssets = value['includeAssets'];
    if (rawIncludeAssets != null && rawIncludeAssets is! bool) {
      throw const FormatException(
        'worldCaptureConfig.includeAssets must be a boolean.',
      );
    }
    final rawMaxBytes = value['maxInlineBodyBytes'];
    if (rawMaxBytes != null && (rawMaxBytes is! int || rawMaxBytes < 0)) {
      throw const FormatException(
        'worldCaptureConfig.maxInlineBodyBytes must be a non-negative integer.',
      );
    }
    final rawPolicy = value['unmatchedPolicy'];
    final policy = switch (rawPolicy) {
      null => CockpitWorldUnmatchedPolicy.passthrough,
      'passthrough' => CockpitWorldUnmatchedPolicy.passthrough,
      'abort' => CockpitWorldUnmatchedPolicy.abort,
      'fail' => CockpitWorldUnmatchedPolicy.fail,
      _ => throw const FormatException(
        'worldCaptureConfig.unmatchedPolicy must be passthrough, abort, or fail.',
      ),
    };
    return CockpitWorldCaptureConfig(
      excludedHosts: excludedHosts,
      excludedPorts: excludedPorts,
      includeBinary: rawIncludeBinary as bool? ?? false,
      includeAssets: rawIncludeAssets as bool? ?? false,
      maxInlineBodyBytes:
          (rawMaxBytes as int? ?? cockpitWorldInlineBodyMaximumBytes).clamp(
            0,
            cockpitWorldInlineBodyMaximumBytes,
          ),
      unmatchedPolicy: policy,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    if (excludedHosts.isNotEmpty)
      'excludedHosts': excludedHosts.toList(growable: false),
    if (excludedPorts.isNotEmpty)
      'excludedPorts': excludedPorts.toList(growable: false),
    if (includeBinary) 'includeBinary': true,
    if (includeAssets) 'includeAssets': true,
    if (maxInlineBodyBytes != cockpitWorldInlineBodyMaximumBytes)
      'maxInlineBodyBytes': maxInlineBodyBytes,
    if (unmatchedPolicy != CockpitWorldUnmatchedPolicy.passthrough)
      'unmatchedPolicy': unmatchedPolicy.name,
  };
}

/// Result of a Recorder 2.0 export, optionally paired with a redacted
/// `cockpit.world/v1` document and auto-generated assertions.
final class CockpitRecordedExportResult {
  const CockpitRecordedExportResult({
    required this.bundle,
    this.worldCapture,
    this.worldPath,
    this.generatedAssertionCount = 0,
    this.bodyFetchErrors = const <Map<String, Object?>>[],
  });

  final CockpitRecordedFlowBundle bundle;
  final CockpitCapturedWorldResult? worldCapture;
  final String? worldPath;
  final int generatedAssertionCount;
  final List<Map<String, Object?>> bodyFetchErrors;

  CockpitWorld? get world => worldCapture?.world;
  String? get worldYaml => worldCapture?.yaml;

  Map<String, Object?> toDocument({String format = 'yaml'}) =>
      <String, Object?>{
        'format': format,
        'document': format == 'yaml' ? bundle.caseYaml : bundle.toJson(),
        if (worldPath != null) 'worldPath': worldPath,
        if (worldYaml != null) 'worldYaml': worldYaml,
        if (worldCapture != null && worldCapture!.assets.isNotEmpty)
          'worldAssets': <Object?>[
            for (final asset in worldCapture!.assets)
              <String, Object?>{
                'relativePath': asset.relativePath,
                'contentType': asset.contentType,
                'sizeBytes': asset.bytes.length,
              },
          ],
        if (generatedAssertionCount > 0)
          'generatedAssertions': generatedAssertionCount,
        if (bodyFetchErrors.isNotEmpty) 'bodyFetchErrors': bodyFetchErrors,
      };
}

/// Drives the interaction recorder on one resolved session and returns the
/// printable payload maps shared by every external surface.
///
/// Supervised sessions use the operation mode ([CockpitInteractionRecordingService.forOperations]):
/// every call executes the matching `recorder.*` supervisor operation, which
/// the workspace worker proxies to the app's recorder endpoints — the app's
/// bridge address never leaves the worker. `forBaseUri` keeps a
/// direct-connection mode for apps launched outside a managed session
/// (`cockpit record --endpoint`).
final class CockpitInteractionRecordingService {
  CockpitInteractionRecordingService.forOperations({
    required CockpitInteractionRecorderOperation execute,
    required String sessionId,
    CockpitRecorderArtifactReader? artifactReader,
    CockpitRecorderHttpExchangeProvider? httpExchangeProvider,
  }) : _execute = execute,
       _sessionId = sessionId,
       _client = null,
       _authToken = '',
       _requestTimeout = const Duration(seconds: 30),
       _artifactReader = artifactReader,
       _httpExchangeProvider = httpExchangeProvider;

  factory CockpitInteractionRecordingService.forBaseUri(
    Uri baseUri, {
    String authToken = '',
    Duration requestTimeout = const Duration(seconds: 30),
    CockpitRecorderHttpExchangeProvider? httpExchangeProvider,
  }) => CockpitInteractionRecordingService._direct(
    CockpitRemoteSessionClient(
      baseUri: baseUri,
      authToken: authToken,
      requestTimeout: requestTimeout,
    ),
    authToken: authToken,
    requestTimeout: requestTimeout,
    httpExchangeProvider: httpExchangeProvider,
  );

  CockpitInteractionRecordingService._direct(
    CockpitRemoteSessionClient client, {
    String authToken = '',
    Duration requestTimeout = const Duration(seconds: 30),
    CockpitRecorderHttpExchangeProvider? httpExchangeProvider,
  }) : _execute = null,
       _sessionId = null,
       _client = client,
       _authToken = authToken,
       _requestTimeout = requestTimeout,
       _artifactReader = null,
       _httpExchangeProvider = httpExchangeProvider;

  final CockpitInteractionRecorderOperation? _execute;
  final String? _sessionId;
  final CockpitRemoteSessionClient? _client;
  final String _authToken;
  final Duration _requestTimeout;
  final CockpitRecorderArtifactReader? _artifactReader;
  final CockpitRecorderHttpExchangeProvider? _httpExchangeProvider;

  bool _captureWorldEnabled = false;
  CockpitWorldCaptureConfig _worldCaptureConfig =
      const CockpitWorldCaptureConfig();
  Set<String> _baselineRequestIds = const <String>{};

  Future<Map<String, Object?>> start({
    String? name,
    bool captureWorld = false,
    CockpitWorldCaptureConfig? worldCaptureConfig,
  }) async {
    _captureWorldEnabled = captureWorld;
    _worldCaptureConfig =
        worldCaptureConfig ?? const CockpitWorldCaptureConfig();
    final client = _client;
    final Map<String, Object?> payload;
    if (client != null) {
      _baselineRequestIds = captureWorld
          ? await _snapshotExistingRequestIds()
          : const <String>{};
      payload = (await client.startInteractionRecording(name: name)).toJson();
    } else {
      _baselineRequestIds = captureWorld
          ? await _snapshotExistingRequestIds()
          : const <String>{};
      payload = await _invoke('recorder.start', <String, Object?>{
        'name': ?name,
        if (captureWorld) 'captureWorld': true,
        if (worldCaptureConfig != null &&
            worldCaptureConfig.toJson().isNotEmpty)
          'worldCaptureConfig': worldCaptureConfig.toJson(),
      });
      final persistedIds = _readStringSet(payload['baselineRequestIds']);
      if (persistedIds.isNotEmpty) {
        _baselineRequestIds = <String>{..._baselineRequestIds, ...persistedIds};
      }
      final persistedConfig = payload['worldCaptureConfig'];
      if (persistedConfig != null) {
        _worldCaptureConfig = CockpitWorldCaptureConfig.fromJson(
          persistedConfig,
        );
      }
    }
    if (!captureWorld) return payload;
    return <String, Object?>{...payload, 'captureWorld': true};
  }

  Future<Map<String, Object?>> pause() async {
    final client = _client;
    if (client != null) {
      return (await client.pauseInteractionRecording()).toJson();
    }
    return _invoke('recorder.pause', const <String, Object?>{});
  }

  Future<Map<String, Object?>> resume() async {
    final client = _client;
    if (client != null) {
      return (await client.resumeInteractionRecording()).toJson();
    }
    return _invoke('recorder.resume', const <String, Object?>{});
  }

  Future<Map<String, Object?>> stop() async {
    final client = _client;
    if (client != null) {
      return (await client.stopInteractionRecording()).toJson();
    }
    return _invoke('recorder.stop', const <String, Object?>{});
  }

  /// Reads the current session, or the minimal idle payload while no session
  /// has started.
  Future<Map<String, Object?>> status() async {
    final client = _client;
    if (client != null) {
      final session = await client.interactionRecordingSession();
      return session?.toJson() ?? const <String, Object?>{'phase': 'idle'};
    }
    return _invoke('recorder.get', const <String, Object?>{});
  }

  /// Reads the recorded steps after the caller's consumed-step cursor.
  Future<Map<String, Object?>> steps({int after = 0}) async {
    if (after < 0 || after > 1000000) {
      throw const FormatException(
        'Steps cursor after must be between 0 and 1000000.',
      );
    }
    final client = _client;
    if (client != null) {
      final drained = await client.interactionRecordingSteps(after: after);
      return <String, Object?>{
        'steps': <Object?>[for (final step in drained.steps) step.toJson()],
        'total': drained.total,
      };
    }
    return _invoke('recorder.steps', <String, Object?>{'after': after});
  }

  Future<CockpitRecordedFlowBundle> export() async => (await _exportRaw()).$1;

  Future<(CockpitRecordedFlowBundle, Map<String, Object?>)> _exportRaw() async {
    final client = _client;
    if (client != null) {
      final bundle = await client.exportInteractionRecording();
      return (bundle, const <String, Object?>{});
    }
    final payload = await _invoke('recorder.export', const <String, Object?>{});
    return (CockpitRecordedFlowBundle.fromJson(payload), payload);
  }

  /// Exports a Recorder 2.0 flow bundle with optional redacted world capture
  /// (`cockpit.world/v1`) and deterministic route/visibility assertions.
  Future<CockpitRecordedExportResult> exportFlow({
    bool? captureWorld,
    bool generateAssertions = false,
    String? worldPath,
    CockpitWorldCaptureConfig? worldCaptureConfig,
    List<CockpitCapturedHttpExchange>? httpExchanges,
    Map<String, List<String>>? visibleTextsAfterStep,
  }) async {
    final (bundle, rawPayload) = await _exportRaw();
    final persistedCaptureWorld = rawPayload['captureWorld'] is bool
        ? rawPayload['captureWorld']! as bool
        : null;
    final persistedConfig = rawPayload['worldCaptureConfig'] == null
        ? null
        : CockpitWorldCaptureConfig.fromJson(rawPayload['worldCaptureConfig']);
    final persistedBaselineIds = _readStringSet(
      rawPayload['baselineRequestIds'],
    );
    final effectiveBaselineIds = <String>{
      ..._baselineRequestIds,
      ...persistedBaselineIds,
    };
    final shouldCaptureWorld =
        captureWorld ?? persistedCaptureWorld ?? _captureWorldEnabled;
    if (!shouldCaptureWorld && !generateAssertions) {
      return CockpitRecordedExportResult(bundle: bundle);
    }

    var testCase = CockpitTestCase.fromJson(bundle.caseDocument, path: r'$');
    var generatedAssertionCount = 0;
    if (generateAssertions) {
      final augmented = _insertGeneratedAssertions(
        testCase: testCase,
        steps: bundle.steps,
        visibleTextsAfterStep: visibleTextsAfterStep,
      );
      testCase = augmented.testCase;
      generatedAssertionCount = augmented.insertedCount;
    }

    CockpitCapturedWorldResult? worldCapture;
    String? effectiveWorldPath;
    final bodyFetchErrors = <Map<String, Object?>>[];
    if (shouldCaptureWorld) {
      final baseConfig =
          worldCaptureConfig ?? persistedConfig ?? _worldCaptureConfig;
      final excludedPorts = <int>{
        ...baseConfig.excludedPorts,
        ...?persistedConfig?.excludedPorts,
        if (_client != null && _client.baseUri.hasPort) _client.baseUri.port,
      };
      final exchanges =
          httpExchanges ??
          await _collectCapturedExchanges(
            excludeBaseline: true,
            baselineRequestIds: effectiveBaselineIds,
            bodyFetchErrors: bodyFetchErrors,
          );
      effectiveWorldPath = _normalizeWorldPath(
        worldPath ?? '${testCase.id}.world.yaml',
      );
      worldCapture = cockpitBuildCapturedWorld(
        worldName: testCase.id,
        exchanges: exchanges,
        excludedHosts: baseConfig.excludedHosts,
        excludedPorts: excludedPorts,
        includeBinary: baseConfig.includeBinary,
        includeAssets: baseConfig.includeAssets,
        maxInlineBodyBytes: baseConfig.maxInlineBodyBytes,
        unmatchedPolicy: baseConfig.unmatchedPolicy,
      );
      testCase = _prependWorldStep(testCase, effectiveWorldPath);
    }

    final document = testCase.toJson();
    final updatedBundle = CockpitRecordedFlowBundle(
      session: bundle.session,
      steps: bundle.steps,
      caseDocument: document,
      caseYaml: const CockpitTestDocumentYamlWriter().write(document),
    );
    return CockpitRecordedExportResult(
      bundle: updatedBundle,
      worldCapture: worldCapture,
      worldPath: effectiveWorldPath,
      generatedAssertionCount: generatedAssertionCount,
      bodyFetchErrors: List<Map<String, Object?>>.unmodifiable(bodyFetchErrors),
    );
  }

  /// Shapes one exported flow document: the case YAML, or the complete flow
  /// bundle as JSON.
  Map<String, Object?> exportDocument(
    CockpitRecordedFlowBundle bundle, {
    String format = 'yaml',
  }) => <String, Object?>{
    'format': format,
    'document': format == 'yaml' ? bundle.caseYaml : bundle.toJson(),
  };

  Future<Set<String>> _snapshotExistingRequestIds() async {
    final provider = _httpExchangeProvider;
    if (provider != null) {
      return <String>{
        for (final exchange in await provider())
          if (exchange.requestId != null && exchange.requestId!.isNotEmpty)
            exchange.requestId!,
      };
    }
    final client = _client;
    if (client != null) {
      final snapshot = await client.readSnapshot(
        options: const CockpitSnapshotOptions.live().copyWith(
          includeNetworkActivity: true,
          maxNetworkEntries: 100,
        ),
      );
      return <String>{
        for (final entry in snapshot.network?.entries ?? const [])
          entry.requestId,
      };
    }
    try {
      final output = await _invoke('network.read', const <String, Object?>{
        'includeEntries': true,
        'maxEntries': 100,
      });
      final rawEntries = output['entries'];
      if (rawEntries is! List<Object?>) return const <String>{};
      return <String>{
        for (final raw in rawEntries)
          if (raw is Map<Object?, Object?> && raw['requestId'] is String)
            raw['requestId']! as String,
      };
    } on CockpitApplicationServiceException {
      return const <String>{};
    }
  }

  Future<List<CockpitCapturedHttpExchange>> _collectCapturedExchanges({
    required bool excludeBaseline,
    required Set<String> baselineRequestIds,
    required List<Map<String, Object?>> bodyFetchErrors,
  }) async {
    final provider = _httpExchangeProvider;
    if (provider != null) {
      final exchanges = await provider();
      if (!excludeBaseline || baselineRequestIds.isEmpty) return exchanges;
      return exchanges
          .where(
            (item) =>
                item.requestId == null ||
                !baselineRequestIds.contains(item.requestId),
          )
          .toList(growable: false);
    }

    final client = _client;
    if (client != null) {
      final snapshot = await client.readSnapshot(
        options: const CockpitSnapshotOptions.live().copyWith(
          includeNetworkActivity: true,
          maxNetworkEntries: 100,
        ),
      );
      final entries =
          snapshot.network?.entries ?? const <CockpitNetworkEntry>[];
      final exchanges = <CockpitCapturedHttpExchange>[];
      for (final entry in entries) {
        if (excludeBaseline && baselineRequestIds.contains(entry.requestId)) {
          continue;
        }
        if (entry.protocol != CockpitNetworkProtocol.http) continue;
        final uri = Uri.tryParse(entry.uri);
        if (uri == null) continue;
        var responseBody = entry.responseBodyPreview;
        List<int>? responseBodyBytes;
        var truncated = entry.responseBodyTruncated;
        var isBinary = false;
        if (_needsFullBody(entry, uri)) {
          final captured = await _fetchDirectCapturedBody(
            client.baseUri,
            entry.requestId,
            entryUri: uri,
            bodyFetchErrors: bodyFetchErrors,
          );
          if (captured != null) {
            responseBody = captured.text;
            responseBodyBytes = captured.bytes;
            isBinary = captured.isBinary;
            truncated = captured.truncated;
          }
        }
        exchanges.add(
          CockpitCapturedHttpExchange(
            requestId: entry.requestId,
            method: entry.method,
            uri: uri,
            statusCode: entry.statusCode,
            responseHeaders: entry.responseHeaders,
            responseBody: responseBody,
            responseBodyBytes: responseBodyBytes,
            responseBodyTruncated: truncated,
            isBinary: isBinary,
            worldAnswered: entry.world != null,
          ),
        );
      }
      return exchanges;
    }

    final output = await _invoke('network.read', const <String, Object?>{
      'includeEntries': true,
      'maxEntries': 100,
    });
    final rawEntries = output['entries'];
    if (rawEntries is! List<Object?>) {
      return const <CockpitCapturedHttpExchange>[];
    }
    final exchanges = <CockpitCapturedHttpExchange>[];
    for (final raw in rawEntries) {
      if (raw is! Map<Object?, Object?>) continue;
      final entry = CockpitNetworkEntry.fromJson(
        Map<String, Object?>.from(raw),
      );
      if (excludeBaseline && baselineRequestIds.contains(entry.requestId)) {
        continue;
      }
      if (entry.protocol != CockpitNetworkProtocol.http) continue;
      final uri = Uri.tryParse(entry.uri);
      if (uri == null) continue;
      var responseBody = entry.responseBodyPreview;
      List<int>? responseBodyBytes;
      var truncated = entry.responseBodyTruncated;
      var isBinary = false;
      if (_artifactReader != null && _needsFullBody(entry, uri)) {
        final fetched = await _fetchSupervisedBody(
          entry.requestId,
          entryUri: uri,
          bodyFetchErrors: bodyFetchErrors,
        );
        if (fetched != null) {
          responseBody = fetched.text;
          responseBodyBytes = fetched.bytes;
          isBinary = fetched.isBinary;
          truncated = fetched.truncated;
        }
      }
      exchanges.add(
        CockpitCapturedHttpExchange(
          requestId: entry.requestId,
          method: entry.method,
          uri: uri,
          statusCode: entry.statusCode,
          responseHeaders: entry.responseHeaders,
          responseBody: responseBody,
          responseBodyBytes: responseBodyBytes,
          responseBodyTruncated: truncated,
          isBinary: isBinary,
          worldAnswered: entry.world != null,
        ),
      );
    }
    return exchanges;
  }

  Future<({String? text, List<int>? bytes, bool isBinary, bool truncated})?>
  _fetchSupervisedBody(
    String requestId, {
    required Uri entryUri,
    required List<Map<String, Object?>> bodyFetchErrors,
  }) async {
    try {
      final output = await _invoke('network.body', <String, Object?>{
        'requestId': requestId,
        'body': 'response',
      });
      if (output['continuing'] == true) {
        return (text: null, bytes: null, isBinary: false, truncated: true);
      }
      final responsePart = output['response'];
      final responseMap = responsePart is Map<Object?, Object?>
          ? responsePart
          : null;
      final artifactValue = responseMap?['artifact'];
      final artifactMap = artifactValue is Map<Object?, Object?>
          ? artifactValue
          : null;
      final refValue = artifactMap?['artifactRef'];
      final ref = refValue is Map<Object?, Object?> ? refValue : null;
      final artifactId = ref?['artifactId'];
      final name = ref?['name'];
      final mediaType = ref?['mediaType'];
      if (artifactId is! String || name is! String || mediaType is! String) {
        return null;
      }
      final bytes = await _artifactReader!(
        artifactId: artifactId,
        name: name,
        mediaType: mediaType,
      );
      try {
        final decoded = utf8.decode(bytes, allowMalformed: false);
        final isBinary = decoded.contains('\u0000');
        return (
          text: decoded,
          bytes: isBinary ? bytes : null,
          isBinary: isBinary,
          truncated: false,
        );
      } on FormatException {
        return (text: null, bytes: bytes, isBinary: true, truncated: false);
      }
    } on Object catch (error) {
      bodyFetchErrors.add(<String, Object?>{
        'requestId': requestId,
        'uri': entryUri.toString(),
        'error': '$error',
      });
      return null;
    }
  }

  Future<({String? text, List<int>? bytes, bool isBinary, bool truncated})?>
  _fetchDirectCapturedBody(
    Uri baseUri,
    String requestId, {
    required Uri entryUri,
    required List<Map<String, Object?>> bodyFetchErrors,
  }) async {
    final client = HttpClient()..connectionTimeout = _requestTimeout;
    try {
      final uri = baseUri.resolveUri(
        Uri(
          path: '/network/captured-body',
          queryParameters: <String, String>{'requestId': requestId},
        ),
      );
      final request = await client.getUrl(uri).timeout(_requestTimeout);
      if (_authToken.isNotEmpty) {
        request.headers.set('x-cockpit-token', _authToken);
      }
      final response = await request.close().timeout(_requestTimeout);
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>().timeout(_requestTimeout);
        bodyFetchErrors.add(<String, Object?>{
          'requestId': requestId,
          'uri': entryUri.toString(),
          'statusCode': response.statusCode,
          'error':
              'HTTP ${response.statusCode} fetching captured response body.',
        });
        return null;
      }
      final decoded = jsonDecode(
        await utf8.decoder.bind(response).join().timeout(_requestTimeout),
      );
      if (decoded is! Map<Object?, Object?>) {
        bodyFetchErrors.add(<String, Object?>{
          'requestId': requestId,
          'uri': entryUri.toString(),
          'error': 'Captured body response was not a JSON object.',
        });
        return null;
      }
      final truncated =
          decoded['continuing'] == true ||
          decoded['truncated'] == true ||
          decoded['responseBodyTruncated'] == true;
      if (truncated) {
        return (text: null, bytes: null, isBinary: false, truncated: true);
      }
      final body = decoded['body'] ?? decoded['responseBody'];
      if (body is String) {
        final isBase64 = decoded['encoding'] == 'base64';
        if (isBase64) {
          final rawBytes = base64Decode(body);
          String? text;
          var isBinary = decoded['isBinary'] == true;
          if (!isBinary) {
            try {
              final utf8Text = utf8.decode(rawBytes, allowMalformed: false);
              if (utf8Text.contains('\u0000')) {
                isBinary = true;
              } else {
                text = utf8Text;
              }
            } on FormatException {
              isBinary = true;
            }
          }
          return (
            text: text,
            bytes: rawBytes,
            isBinary: isBinary,
            truncated: false,
          );
        }
        final isBinary = decoded['isBinary'] == true || body.contains('\u0000');
        return (
          text: body,
          bytes: isBinary ? utf8.encode(body) : null,
          isBinary: isBinary,
          truncated: false,
        );
      }
      return null;
    } on Object catch (error) {
      bodyFetchErrors.add(<String, Object?>{
        'requestId': requestId,
        'uri': entryUri.toString(),
        'error': '$error',
      });
      return null;
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String, Object?>> _invoke(
    String kind,
    Map<String, Object?> extra,
  ) async {
    final result = await _execute!(kind, <String, Object?>{
      'sessionId': _sessionId,
      ...extra,
    });
    if (result.lifecycle != CockpitOperationLifecycle.completed ||
        result.outcome != CockpitOperationOutcome.succeeded) {
      final failure = result.failure?.primary;
      throw CockpitApplicationServiceException(
        code: failure?.code ?? 'recorderOperationFailed',
        message: failure == null
            ? 'Interaction recorder operation $kind did not complete for '
                  'session $_sessionId.'
            : 'Interaction recorder operation $kind failed for session '
                  '$_sessionId: ${failure.message}',
        details: <String, Object?>{'kind': kind},
      );
    }
    return result.output ?? const <String, Object?>{};
  }
}

Set<String> _readStringSet(Object? raw) {
  if (raw is! List<Object?>) return const <String>{};
  return <String>{
    for (final item in raw)
      if (item is String && item.isNotEmpty) item,
  };
}

bool _needsFullBody(CockpitNetworkEntry entry, Uri uri) {
  final status = entry.statusCode;
  return entry.world == null &&
      status != null &&
      status >= 200 &&
      status <= 599 &&
      status != 204 &&
      status != 304 &&
      (uri.isScheme('http') || uri.isScheme('https'));
}

String _normalizeWorldPath(String raw) {
  final normalized = p.posix.normalize(raw.replaceAll('\\', '/').trim());
  if (normalized.isEmpty ||
      normalized == '.' ||
      p.posix.isAbsolute(normalized) ||
      normalized == '..' ||
      normalized.startsWith('../')) {
    throw FormatException(
      'World path "$raw" must be a relative path inside the export directory.',
    );
  }
  return normalized;
}

CockpitTestCase _prependWorldStep(
  CockpitTestCase testCase,
  String relativeWorldPath,
) {
  final usedIds = <String>{
    for (final step in testCase.setup) step.stepId,
    for (final step in testCase.steps) step.stepId,
    for (final step in testCase.finallySteps) step.stepId,
  };
  var stepId = 'world0';
  var suffix = 1;
  while (usedIds.contains(stepId)) {
    stepId = 'world$suffix';
    suffix += 1;
  }
  final worldStep = CockpitTestStepTemplate(
    stepId: stepId,
    operation: CockpitTestWorldOperationTemplate.file(
      CockpitTestTemplateValue.literal(
        relativeWorldPath,
        expectedType: CockpitTestValueType.string,
      ),
    ),
  );
  final hasSetup = testCase.setup.isNotEmpty;
  return CockpitTestCase(
    schemaVersion: testCase.schemaVersion,
    kind: testCase.kind,
    id: testCase.id,
    name: testCase.name,
    description: testCase.description,
    tags: testCase.tags,
    target: testCase.target,
    defaults: testCase.defaults,
    variables: testCase.variables,
    fragments: testCase.fragments,
    setup: hasSetup
        ? <CockpitTestStepTemplate>[worldStep, ...testCase.setup]
        : testCase.setup,
    steps: hasSetup
        ? testCase.steps
        : <CockpitTestStepTemplate>[worldStep, ...testCase.steps],
    finallySteps: testCase.finallySteps,
    extensions: testCase.extensions,
  );
}

({CockpitTestCase testCase, int insertedCount}) _insertGeneratedAssertions({
  required CockpitTestCase testCase,
  required List<CockpitInteractionStep> steps,
  Map<String, List<String>>? visibleTextsAfterStep,
}) {
  final existingRoutes = <String>{};
  final existingVisibleTexts = <String>{};
  final usedIds = <String>{
    for (final step in testCase.setup) step.stepId,
    for (final step in testCase.steps) step.stepId,
    for (final step in testCase.finallySteps) step.stepId,
  };
  void indexStep(CockpitTestStepTemplate step) {
    final op = step.operation;
    if (op is! CockpitTestActionOperationTemplate) return;
    final action = op.action;
    if (action.kind == CockpitTestActionKind.waitFor &&
        action.condition?.kind == CockpitTestConditionKind.route) {
      final value = action.condition?.route?.value;
      if (value is String && value.isNotEmpty) {
        existingRoutes.add(value);
      }
    }
    if (action.kind == CockpitTestActionKind.assertVisible) {
      final value = action.locator?.text?.value;
      if (value is String && value.isNotEmpty) {
        existingVisibleTexts.add(value);
      }
    }
  }

  for (final step in testCase.setup) {
    indexStep(step);
  }
  for (final step in testCase.steps) {
    indexStep(step);
  }

  var assertionSeq = 1;
  String nextAssertionId() {
    while (usedIds.contains('assert$assertionSeq')) {
      assertionSeq += 1;
    }
    final id = 'assert$assertionSeq';
    usedIds.add(id);
    assertionSeq += 1;
    return id;
  }

  final seenRoutes = <String>{...existingRoutes};
  final seenTexts = <String>{...existingVisibleTexts};
  final enteredValues = <String>{
    for (final step in steps)
      if (step.kind == CockpitInteractionStepKind.text &&
          step.resolvedValue != null &&
          step.resolvedValue!.isNotEmpty)
        step.resolvedValue!,
  };
  final previousObserved = <String>{};
  final emitted = <CockpitTestStepTemplate>[];
  var cursor = 0;
  var insertedCount = 0;

  bool isMatchingAction(
    CockpitInteractionStep recorded,
    CockpitTestStepTemplate candidate,
  ) {
    final op = candidate.operation;
    if (op is! CockpitTestActionOperationTemplate) return false;
    final kind = op.action.kind;
    return switch (recorded.kind) {
      CockpitInteractionStepKind.tap => kind == CockpitTestActionKind.tap,
      CockpitInteractionStepKind.longPress =>
        kind == CockpitTestActionKind.longPress,
      CockpitInteractionStepKind.text =>
        kind == CockpitTestActionKind.enterText,
      CockpitInteractionStepKind.scroll =>
        kind == CockpitTestActionKind.scrollUntilVisible,
      CockpitInteractionStepKind.back => kind == CockpitTestActionKind.back,
      CockpitInteractionStepKind.routeChange =>
        kind == CockpitTestActionKind.waitFor &&
            op.action.condition?.kind == CockpitTestConditionKind.route &&
            op.action.condition?.route?.value == recorded.routeName,
      CockpitInteractionStepKind.marker ||
      CockpitInteractionStepKind.note => false,
    };
  }

  void advanceToTrigger(CockpitInteractionStep step) {
    if (step.kind == CockpitInteractionStepKind.marker ||
        step.kind == CockpitInteractionStepKind.note) {
      return;
    }
    for (var i = cursor; i < testCase.steps.length; i += 1) {
      if (isMatchingAction(step, testCase.steps[i])) {
        while (cursor <= i) {
          emitted.add(testCase.steps[cursor]);
          cursor += 1;
        }
        return;
      }
    }
  }

  for (final step in steps) {
    if (step.segments.contains('setup')) {
      continue;
    }
    advanceToTrigger(step);
    final insertions = <CockpitTestStepTemplate>[];
    if (step.kind == CockpitInteractionStepKind.routeChange &&
        step.routeName != null &&
        step.routeName!.isNotEmpty &&
        seenRoutes.add(step.routeName!)) {
      insertions.add(
        CockpitTestStepTemplate(
          stepId: nextAssertionId(),
          operation: CockpitTestActionOperationTemplate(
            CockpitTestActionTemplate(
              kind: CockpitTestActionKind.waitFor,
              condition: CockpitTestConditionTemplate(
                kind: CockpitTestConditionKind.route,
                route: CockpitTestTemplateValue.literal(
                  step.routeName!,
                  expectedType: CockpitTestValueType.string,
                ),
              ),
            ),
          ),
        ),
      );
    }

    final observed = visibleTextsAfterStep?[step.stepId];
    if (observed != null) {
      for (final raw in observed) {
        final text = raw.trim();
        if (text.isEmpty ||
            text == CockpitNetworkRedactor.masked ||
            enteredValues.contains(text) ||
            previousObserved.contains(text)) {
          continue;
        }
        if (seenTexts.add(text)) {
          insertions.add(_assertVisibleStep(nextAssertionId(), text));
        }
      }
      previousObserved
        ..clear()
        ..addAll(observed.map((value) => value.trim()));
    } else {
      final candidateTexts = _visibleStatusTextsFromStep(
        step,
        enteredValues: enteredValues,
      );
      for (final text in candidateTexts) {
        if (seenTexts.add(text)) {
          insertions.add(_assertVisibleStep(nextAssertionId(), text));
        }
      }
    }

    if (insertions.isNotEmpty) {
      emitted.addAll(insertions);
      insertedCount += insertions.length;
    }
  }

  if (insertedCount == 0) {
    return (testCase: testCase, insertedCount: 0);
  }
  while (cursor < testCase.steps.length) {
    emitted.add(testCase.steps[cursor]);
    cursor += 1;
  }
  return (
    testCase: CockpitTestCase(
      schemaVersion: testCase.schemaVersion,
      kind: testCase.kind,
      id: testCase.id,
      name: testCase.name,
      description: testCase.description,
      tags: testCase.tags,
      target: testCase.target,
      defaults: testCase.defaults,
      variables: testCase.variables,
      fragments: testCase.fragments,
      setup: testCase.setup,
      steps: emitted,
      finallySteps: testCase.finallySteps,
      extensions: testCase.extensions,
    ),
    insertedCount: insertedCount,
  );
}

List<String> _visibleStatusTextsFromStep(
  CockpitInteractionStep step, {
  required Set<String> enteredValues,
}) {
  final annotation = step.annotation?.trim();
  if ((step.kind == CockpitInteractionStepKind.marker ||
          step.kind == CockpitInteractionStepKind.note) &&
      annotation != null &&
      annotation.startsWith('visible:')) {
    final text = annotation.substring('visible:'.length).trim();
    if (text.isNotEmpty &&
        text != CockpitNetworkRedactor.masked &&
        !enteredValues.contains(text)) {
      return <String>[text];
    }
  }
  return const <String>[];
}

CockpitTestStepTemplate _assertVisibleStep(String stepId, String text) =>
    CockpitTestStepTemplate(
      stepId: stepId,
      operation: CockpitTestActionOperationTemplate(
        CockpitTestActionTemplate(
          kind: CockpitTestActionKind.assertVisible,
          locator: CockpitTestLocatorTemplate(
            text: CockpitTestTemplateValue.literal(
              text,
              expectedType: CockpitTestValueType.string,
            ),
          ),
        ),
      ),
    );
