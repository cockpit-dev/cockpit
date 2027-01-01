import 'dart:async';
import 'dart:typed_data';

import 'package:cockpit_protocol/cockpit_protocol.dart';

import 'cockpit_http_world_router.dart';
import 'cockpit_http_world_transport.dart';
import 'cockpit_world_asset_store.dart';

/// Client-agnostic outbound HTTP request snapshot for evaluating
/// [CockpitHttpWorldTransport] rules outside `dart:io` (such as `package:http`
/// `BaseClient`, `cupertino_http`, `cronet_http`, or `BrowserClient`).
final class CockpitWorldHttpRequestData {
  CockpitWorldHttpRequestData({
    required String method,
    required this.uri,
    Map<String, List<String>> headers = const <String, List<String>>{},
    List<int> bodyBytes = const <int>[],
  }) : method = method.toUpperCase(),
       headers = _normalizeHeaders(headers),
       bodyBytes = Uint8List.fromList(bodyBytes);

  /// Convenience constructor accepting single-value headers (for example
  /// `package:http`'s `BaseRequest.headers`).
  factory CockpitWorldHttpRequestData.singleHeaders({
    required String method,
    required Uri uri,
    Map<String, String> headers = const <String, String>{},
    List<int> bodyBytes = const <int>[],
  }) => CockpitWorldHttpRequestData(
    method: method,
    uri: uri,
    headers: <String, List<String>>{
      for (final entry in headers.entries) entry.key: <String>[entry.value],
    },
    bodyBytes: bodyBytes,
  );

  final String method;
  final Uri uri;
  final Map<String, List<String>> headers;
  final Uint8List bodyBytes;

  /// Returns the first value for header [name] (case-insensitive), or null.
  String? headerValue(String name) {
    final values = headers[name.toLowerCase()];
    return values == null || values.isEmpty ? null : values.first;
  }

  static Map<String, List<String>> _normalizeHeaders(
    Map<String, List<String>> source,
  ) {
    final merged = <String, List<String>>{};
    for (final entry in source.entries) {
      final key = entry.key.toLowerCase();
      (merged[key] ??= <String>[]).addAll(entry.value);
    }
    return Map<String, List<String>>.unmodifiable(<String, List<String>>{
      for (final entry in merged.entries)
        entry.key: List<String>.unmodifiable(entry.value),
    });
  }
}

/// Client-agnostic synthetic HTTP response produced by
/// [CockpitWorldHttpClientBridge.send].
final class CockpitWorldHttpResponseData {
  CockpitWorldHttpResponseData({
    required this.statusCode,
    required Map<String, List<String>> headers,
    required this.bodyBytes,
    required this.worldName,
    required this.ruleId,
    required this.mode,
  }) : headers = Map<String, List<String>>.unmodifiable(<String, List<String>>{
         for (final entry in headers.entries)
           entry.key.toLowerCase(): List<String>.unmodifiable(entry.value),
       });

  final int statusCode;
  final Map<String, List<String>> headers;
  final Uint8List bodyBytes;
  final String worldName;
  final String ruleId;
  final String mode;

  /// Flattened single-value header map suitable for `package:http`
  /// `StreamedResponse`.
  Map<String, String> get singleHeaders => <String, String>{
    for (final entry in headers.entries) entry.key: entry.value.join(', '),
  };
}

/// Exception raised when a world rule aborts a request or `unmatchedPolicy`
/// blocks an unmatched request through [CockpitWorldHttpClientBridge].
final class CockpitWorldHttpClientException implements Exception {
  const CockpitWorldHttpClientException({
    required this.code,
    required this.message,
    required this.uri,
    this.ruleId,
    this.hints = const <CockpitWorldUnmatchedHint>[],
  });

  final String code;
  final String message;
  final Uri uri;
  final String? ruleId;
  final List<CockpitWorldUnmatchedHint> hints;

  @override
  String toString() => 'CockpitWorldHttpClientException($code): $message';
}

/// Zero-extra-dependency bridge that evaluates [CockpitHttpWorldTransport]
/// rules for non-`dart:io` HTTP client implementations.
final class CockpitWorldHttpClientBridge {
  const CockpitWorldHttpClientBridge({required this.transport});

  final CockpitHttpWorldTransport transport;

  /// Evaluates [request] against the active world rules.
  ///
  /// Returns null when no world is active or when the request is unmatched
  /// under [CockpitWorldUnmatchedPolicy.passthrough], allowing the caller to
  /// forward [request] to its underlying transport client.
  Future<CockpitWorldHttpResponseData?> send(
    CockpitWorldHttpRequestData request,
  ) async {
    final router = transport.router;
    if (router == null) {
      return null;
    }
    final decision = router.evaluateHead(request.method, request.uri);
    switch (decision) {
      case CockpitHttpRouteMatched(:final worldName, :final routed):
        return _fulfill(worldName, routed, request);
      case CockpitHttpRouteDeferred(:final worldName, :final candidates):
        final result = router.evaluateDeferredHeaders(
          candidates: candidates,
          headers: request.headers,
          bodyBytes: request.bodyBytes,
          contentType: request.headerValue('content-type'),
        );
        final matched = result.matched;
        if (matched != null) {
          return _fulfill(worldName, matched, request);
        }
        return _handleUnmatched(
          request.uri,
          router.unmatchedPolicy,
          result.hints,
        );
      case CockpitHttpRouteUnmatched(:final policy, :final hints):
        return _handleUnmatched(request.uri, policy, hints);
    }
  }

  CockpitWorldHttpResponseData? _handleUnmatched(
    Uri uri,
    CockpitWorldUnmatchedPolicy policy,
    List<CockpitWorldUnmatchedHint> hints,
  ) {
    switch (policy) {
      case CockpitWorldUnmatchedPolicy.passthrough:
        return null;
      case CockpitWorldUnmatchedPolicy.abort:
        throw CockpitWorldHttpClientException(
          code: 'unmatchedAbort',
          message: 'Unmatched request blocked by world unmatchedPolicy: abort',
          uri: uri,
          hints: hints,
        );
      case CockpitWorldUnmatchedPolicy.fail:
        transport.recordUnmatchedFail();
        throw CockpitWorldHttpClientException(
          code: 'unmatchedFail',
          message: 'Unmatched request blocked by world unmatchedPolicy: fail',
          uri: uri,
          hints: hints,
        );
    }
  }

  Future<CockpitWorldHttpResponseData> _fulfill(
    String worldName,
    CockpitRoutedHttpRule routed,
    CockpitWorldHttpRequestData request,
  ) async {
    final rule = routed.rule;
    final assets = transport.assets;
    final isHead = request.method == 'HEAD';
    final status = rule.status ?? CockpitWorldHttpRule.defaultStatus;
    final isNoBody = status == 204 || status == 304;
    Uint8List? preResolvedBodyBytes;
    if (rule.mode == CockpitWorldHttpMode.respond) {
      if (isNoBody) {
        preResolvedBodyBytes = Uint8List(0);
      } else if (rule.assetSha256 != null) {
        if (assets == null) {
          throw StateError(
            'World asset store is unavailable for rule "${rule.id}".',
          );
        }
        preResolvedBodyBytes = await assets.readBytes(rule.assetSha256!);
      } else if (rule.bodyFile != null) {
        throw CockpitWorldAssetException(
          code: 'assetMissing',
          message:
              'HTTP rule "${rule.id}" declares bodyFile "${rule.bodyFile}" '
              'without assetSha256.',
        );
      } else {
        preResolvedBodyBytes = routed.preEncodedBody ?? Uint8List(0);
      }
    }
    if (rule.delayMs > 0) {
      await Future<void>.delayed(Duration(milliseconds: rule.delayMs));
    }
    switch (rule.mode) {
      case CockpitWorldHttpMode.abort:
        throw CockpitWorldHttpClientException(
          code: 'ruleAborted',
          message: 'Request aborted by world rule "${rule.id}".',
          uri: request.uri,
          ruleId: rule.id,
        );
      case CockpitWorldHttpMode.respond:
        final fullBodyBytes = preResolvedBodyBytes!;
        final bodyBytes = isHead ? Uint8List(0) : fullBodyBytes;
        final headers = <String, List<String>>{
          for (final entry in rule.headers.entries)
            entry.key.toLowerCase(): List<String>.from(entry.value),
        };
        final implicitContentType = rule.assetSha256 != null
            ? 'application/octet-stream'
            : rule.implicitContentType;
        if (implicitContentType != null &&
            !headers.containsKey('content-type')) {
          headers['content-type'] = <String>[implicitContentType];
        }
        if (!isNoBody) {
          headers['content-length'] = <String>['${fullBodyBytes.length}'];
        }
        return CockpitWorldHttpResponseData(
          statusCode: status,
          headers: headers,
          bodyBytes: bodyBytes,
          worldName: worldName,
          ruleId: rule.id,
          mode: rule.mode.name,
        );
      case CockpitWorldHttpMode.patch:
      case CockpitWorldHttpMode.sse:
        throw UnsupportedError(
          'CockpitWorldHttpClientBridge does not support HTTP mode "${rule.mode.name}".',
        );
    }
  }
}
