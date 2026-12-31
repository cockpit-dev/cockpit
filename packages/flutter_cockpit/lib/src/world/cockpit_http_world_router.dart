import 'dart:convert';
import 'dart:typed_data';

import 'package:cockpit_protocol/cockpit_protocol.dart';

/// Compiled rule entry inside [CockpitHttpWorldRouter].
final class CockpitRoutedHttpRule {
  CockpitRoutedHttpRule(this.rule)
    : _matcher = CockpitWorldGlobMatcher(rule.path),
      preEncodedBody =
          rule.mode == CockpitWorldHttpMode.respond &&
              (rule.body != null || rule.json != null)
          ? Uint8List.fromList(utf8.encode(rule.encodedBody))
          : null;

  final CockpitWorldHttpRule rule;
  final CockpitWorldGlobMatcher _matcher;

  /// Pre-encoded UTF-8 bytes for static inline `body` / `json` responses.
  final Uint8List? preEncodedBody;

  int hits = 0;

  bool get exhausted {
    final times = rule.times;
    return times != null && hits >= times;
  }

  CockpitWorldRuleState toState() => CockpitWorldRuleState(
    id: rule.id,
    transport: 'http',
    hits: hits,
    times: rule.times,
    remaining: rule.times == null
        ? null
        : (rule.times! - hits).clamp(0, rule.times!),
  );
}

/// Outcome of the head-only routing phase executed in `HttpClient.openUrl`.
sealed class CockpitHttpRouteDecision {
  const CockpitHttpRouteDecision();
}

/// Fast-path match requiring no request header or body buffering.
final class CockpitHttpRouteMatched extends CockpitHttpRouteDecision {
  const CockpitHttpRouteMatched({
    required this.worldName,
    required this.routed,
  });

  final String worldName;
  final CockpitRoutedHttpRule routed;
}

/// Deferred match required because at least one candidate rule inspects
/// `matchHeaders` or `matchBody`.
final class CockpitHttpRouteDeferred extends CockpitHttpRouteDecision {
  const CockpitHttpRouteDeferred({
    required this.worldName,
    required this.candidates,
  });

  final String worldName;
  final List<CockpitRoutedHttpRule> candidates;
}

/// No rule matched the request head (or deferred body/headers).
final class CockpitHttpRouteUnmatched extends CockpitHttpRouteDecision {
  const CockpitHttpRouteUnmatched({
    required this.worldName,
    required this.policy,
    required this.hints,
  });

  final String worldName;
  final CockpitWorldUnmatchedPolicy policy;
  final List<CockpitWorldUnmatchedHint> hints;
}

/// Two-phase HTTP router implementing linear-time glob matching, IPv6 host
/// normalization, safe query parsing, deferred header/body matching, and
/// bounded near-miss diagnostic hints.
final class CockpitHttpWorldRouter {
  CockpitHttpWorldRouter({
    required this.worldName,
    required this.unmatchedPolicy,
    required List<CockpitWorldHttpRule> rules,
  }) : _rules = <CockpitRoutedHttpRule>[
         for (final rule in rules) CockpitRoutedHttpRule(rule),
       ];

  static const int _maxUnmatchedHints = 5;

  final String worldName;
  final CockpitWorldUnmatchedPolicy unmatchedPolicy;
  final List<CockpitRoutedHttpRule> _rules;

  /// Evaluates `(method, host, port, path, query)` at `openUrl()`.
  ///
  /// When no earlier non-exhausted candidate declares `matchHeaders` or
  /// `matchBody`, returns [CockpitHttpRouteMatched] immediately and increments
  /// its hit counter. Otherwise collects every matching candidate in document
  /// order (including later non-deferred fallbacks) and returns
  /// [CockpitHttpRouteDeferred].
  CockpitHttpRouteDecision evaluateHead(String method, Uri uri) {
    final upperMethod = method.toUpperCase();
    final path = uri.path.isEmpty ? '/' : uri.path;
    final uriHost = _normalizeUriHost(uri.host);
    final uriPort = _effectivePort(uri);
    Map<String, List<String>>? parsedQuery;
    var queryParseFailed = false;

    List<CockpitRoutedHttpRule>? deferredCandidates;
    final hints = <_ScoredHint>[];

    for (final routed in _rules) {
      final rule = routed.rule;
      final hostMatches = matchesWorldHost(
        rule.host,
        rule.port,
        uriHost,
        uriPort,
      );
      final pathMatches = routed._matcher.matches(path);
      final methodMatches = rule.method == null || rule.method == upperMethod;

      bool queryMatches = true;
      if (rule.query.isNotEmpty) {
        if (!queryParseFailed && parsedQuery == null) {
          try {
            parsedQuery = uri.queryParametersAll;
          } on FormatException {
            queryParseFailed = true;
          }
        }
        if (queryParseFailed) {
          queryMatches = false;
        } else {
          for (final entry in rule.query.entries) {
            final values = parsedQuery![entry.key];
            if (values == null || !values.contains(entry.value)) {
              queryMatches = false;
              break;
            }
          }
        }
      }

      if (hostMatches && pathMatches && methodMatches && queryMatches) {
        if (routed.exhausted) {
          hints.add(
            _ScoredHint(
              score: 5,
              hint: CockpitWorldUnmatchedHint(
                ruleId: rule.id,
                mismatchField: CockpitWorldMismatchField.exhausted,
                detail: 'Rule exhausted after ${routed.hits} hit(s).',
              ),
            ),
          );
          continue;
        }
        if (deferredCandidates != null) {
          deferredCandidates.add(routed);
          continue;
        }
        if (rule.requiresDeferredMatch) {
          deferredCandidates = <CockpitRoutedHttpRule>[routed];
          continue;
        }
        routed.hits += 1;
        return CockpitHttpRouteMatched(worldName: worldName, routed: routed);
      }

      final hint = _headMismatchHint(
        rule: rule,
        hostMatches: hostMatches,
        pathMatches: pathMatches,
        methodMatches: methodMatches,
        queryMatches: queryMatches,
        requestPath: path,
        requestMethod: upperMethod,
        requestHost: uriHost,
      );
      if (hint != null) {
        hints.add(hint);
      }
    }

    if (deferredCandidates != null) {
      return CockpitHttpRouteDeferred(
        worldName: worldName,
        candidates: deferredCandidates,
      );
    }
    return CockpitHttpRouteUnmatched(
      worldName: worldName,
      policy: unmatchedPolicy,
      hints: _topHints(hints),
    );
  }

  /// Evaluates deferred candidates at `request.close()` against a lowercase
  /// multi-value [headers] map and buffered [bodyBytes].
  ///
  /// Returns the winning [CockpitRoutedHttpRule] (incrementing its hit count)
  /// or null along with ranked near-miss hints.
  ({CockpitRoutedHttpRule? matched, List<CockpitWorldUnmatchedHint> hints})
  evaluateDeferredHeaders({
    required List<CockpitRoutedHttpRule> candidates,
    required Map<String, List<String>> headers,
    required List<int> bodyBytes,
    required String? contentType,
  }) => _evaluateDeferred(
    candidates: candidates,
    headerValues: (name) => headers[name.toLowerCase()],
    bodyBytes: bodyBytes,
    contentType: contentType,
  );

  ({CockpitRoutedHttpRule? matched, List<CockpitWorldUnmatchedHint> hints})
  _evaluateDeferred({
    required List<CockpitRoutedHttpRule> candidates,
    required List<String>? Function(String name) headerValues,
    required List<int> bodyBytes,
    required String? contentType,
  }) {
    final hints = <_ScoredHint>[];
    String? utf8Body;
    Object? decodedJson;
    var jsonDecoded = false;
    var jsonFailed = false;
    Map<String, String>? formValues;
    var formFailed = false;

    for (final routed in candidates) {
      final rule = routed.rule;
      if (routed.exhausted) {
        hints.add(
          _ScoredHint(
            score: 5,
            hint: CockpitWorldUnmatchedHint(
              ruleId: rule.id,
              mismatchField: CockpitWorldMismatchField.exhausted,
              detail: 'Rule exhausted after ${routed.hits} hit(s).',
            ),
          ),
        );
        continue;
      }

      if (rule.matchHeaders.isNotEmpty) {
        final failedHeader = _firstMismatchedHeader(
          rule.matchHeaders,
          headerValues,
        );
        if (failedHeader != null) {
          hints.add(
            _ScoredHint(
              score: 3,
              hint: CockpitWorldUnmatchedHint(
                ruleId: rule.id,
                mismatchField: CockpitWorldMismatchField.headers,
                detail: 'Header "$failedHeader" did not match.',
              ),
            ),
          );
          continue;
        }
      }

      final matchBody = rule.matchBody;
      if (matchBody != null) {
        utf8Body ??= utf8.decode(bodyBytes, allowMalformed: true);
        if (matchBody.contains != null) {
          if (!utf8Body.contains(matchBody.contains!)) {
            hints.add(
              _ScoredHint(
                score: 4,
                hint: CockpitWorldUnmatchedHint(
                  ruleId: rule.id,
                  mismatchField: CockpitWorldMismatchField.body,
                  detail: 'Request body did not contain expected text.',
                ),
              ),
            );
            continue;
          }
        } else if (matchBody.jsonSubset != null) {
          if (!jsonDecoded && !jsonFailed) {
            try {
              decodedJson = jsonDecode(utf8Body);
              jsonDecoded = true;
            } on FormatException {
              jsonFailed = true;
            }
          }
          if (jsonFailed ||
              !_jsonSubsetMatches(matchBody.jsonSubset, decodedJson)) {
            hints.add(
              _ScoredHint(
                score: 4,
                hint: CockpitWorldUnmatchedHint(
                  ruleId: rule.id,
                  mismatchField: CockpitWorldMismatchField.body,
                  detail: jsonFailed
                      ? 'Request body was not valid JSON.'
                      : 'Request JSON body did not match jsonSubset.',
                ),
              ),
            );
            continue;
          }
        } else if (matchBody.formSubset != null) {
          if (formValues == null && !formFailed) {
            final isForm =
                contentType == null ||
                contentType.toLowerCase().contains(
                  'application/x-www-form-urlencoded',
                );
            if (!isForm) {
              formFailed = true;
            } else {
              try {
                formValues = Uri.splitQueryString(utf8Body);
              } on FormatException {
                formFailed = true;
              }
            }
          }
          if (formFailed ||
              !_formSubsetMatches(matchBody.formSubset!, formValues!)) {
            hints.add(
              _ScoredHint(
                score: 4,
                hint: CockpitWorldUnmatchedHint(
                  ruleId: rule.id,
                  mismatchField: CockpitWorldMismatchField.body,
                  detail: 'Request form body did not match formSubset.',
                ),
              ),
            );
            continue;
          }
        }
      }

      routed.hits += 1;
      return (matched: routed, hints: const <CockpitWorldUnmatchedHint>[]);
    }

    return (matched: null, hints: _topHints(hints));
  }

  /// Every rule with its hit count snapshot.
  List<CockpitWorldRuleState> get ruleStates =>
      List<CockpitWorldRuleState>.unmodifiable(<CockpitWorldRuleState>[
        for (final routed in _rules) routed.toState(),
      ]);

  static int _effectivePort(Uri uri) {
    if (uri.port != 0) {
      return uri.port;
    }
    return switch (uri.scheme.toLowerCase()) {
      'http' || 'ws' => 80,
      'https' || 'wss' => 443,
      _ => 0,
    };
  }

  static String _normalizeUriHost(String rawHost) =>
      normalizeWorldUriHost(rawHost);

  static String? _firstMismatchedHeader(
    Map<String, String> expected,
    List<String>? Function(String name) headerValues,
  ) {
    for (final entry in expected.entries) {
      final values = headerValues(entry.key);
      if (values == null || !values.contains(entry.value)) {
        return entry.key;
      }
    }
    return null;
  }

  static bool _jsonSubsetMatches(Object? expected, Object? actual) {
    if (expected is Map<Object?, Object?>) {
      if (actual is! Map<Object?, Object?>) {
        return false;
      }
      for (final entry in expected.entries) {
        if (!actual.containsKey(entry.key)) {
          return false;
        }
        if (!_jsonSubsetMatches(entry.value, actual[entry.key])) {
          return false;
        }
      }
      return true;
    }
    if (expected is List<Object?>) {
      if (actual is! List<Object?> || actual.length < expected.length) {
        return false;
      }
      final used = List<bool>.filled(actual.length, false);
      for (final expectedItem in expected) {
        var found = false;
        for (var i = 0; i < actual.length; i += 1) {
          if (!used[i] && _jsonSubsetMatches(expectedItem, actual[i])) {
            used[i] = true;
            found = true;
            break;
          }
        }
        if (!found) {
          return false;
        }
      }
      return true;
    }
    return expected == actual;
  }

  static bool _formSubsetMatches(
    Map<String, String> expected,
    Map<String, String> actual,
  ) {
    for (final entry in expected.entries) {
      if (actual[entry.key] != entry.value) {
        return false;
      }
    }
    return true;
  }

  static _ScoredHint? _headMismatchHint({
    required CockpitWorldHttpRule rule,
    required bool hostMatches,
    required bool pathMatches,
    required bool methodMatches,
    required bool queryMatches,
    required String requestPath,
    required String requestMethod,
    required String requestHost,
  }) {
    if (hostMatches && pathMatches && methodMatches && !queryMatches) {
      return _ScoredHint(
        score: 2,
        hint: CockpitWorldUnmatchedHint(
          ruleId: rule.id,
          mismatchField: CockpitWorldMismatchField.query,
          detail: 'Query parameters did not match rule.',
        ),
      );
    }
    if (hostMatches && pathMatches && !methodMatches) {
      return _ScoredHint(
        score: 1,
        hint: CockpitWorldUnmatchedHint(
          ruleId: rule.id,
          mismatchField: CockpitWorldMismatchField.method,
          detail: 'Expected ${rule.method}, got $requestMethod.',
        ),
      );
    }
    if (!hostMatches && pathMatches && methodMatches) {
      return _ScoredHint(
        score: 1,
        hint: CockpitWorldUnmatchedHint(
          ruleId: rule.id,
          mismatchField: CockpitWorldMismatchField.host,
          detail: 'Expected ${rule.host}, got $requestHost.',
        ),
      );
    }
    if (hostMatches &&
        methodMatches &&
        !pathMatches &&
        _sharesFirstSegment(rule.path, requestPath)) {
      return _ScoredHint(
        score: 0,
        hint: CockpitWorldUnmatchedHint(
          ruleId: rule.id,
          mismatchField: CockpitWorldMismatchField.path,
          detail: 'Expected ${rule.path}, got $requestPath.',
        ),
      );
    }
    return null;
  }

  static bool _sharesFirstSegment(String rulePath, String requestPath) {
    final a = _firstSegment(rulePath);
    final b = _firstSegment(requestPath);
    return a.isNotEmpty && a == b;
  }

  static String _firstSegment(String path) {
    final start = path.startsWith('/') ? 1 : 0;
    final slash = path.indexOf('/', start);
    final segment = slash == -1
        ? path.substring(start)
        : path.substring(start, slash);
    return segment.contains('*') ? '' : segment;
  }

  static List<CockpitWorldUnmatchedHint> _topHints(List<_ScoredHint> hints) {
    if (hints.isEmpty) {
      return const <CockpitWorldUnmatchedHint>[];
    }
    hints.sort((left, right) => right.score.compareTo(left.score));
    return List<CockpitWorldUnmatchedHint>.unmodifiable(
      <CockpitWorldUnmatchedHint>[
        for (final item in hints.take(_maxUnmatchedHints)) item.hint,
      ],
    );
  }
}

final class _ScoredHint {
  const _ScoredHint({required this.score, required this.hint});

  final int score;
  final CockpitWorldUnmatchedHint hint;
}

/// Lowercases [rawHost] and brackets bare IPv6 literals to match rule hosts.
String normalizeWorldUriHost(String rawHost) {
  final lower = rawHost.toLowerCase();
  if (lower.contains(':') && !lower.startsWith('[')) {
    return '[$lower]';
  }
  return lower;
}

/// Returns whether [uriHost] and [uriPort] satisfy an optional rule host/port.
bool matchesWorldHost(
  String? expectedHost,
  int? expectedPort,
  String uriHost,
  int uriPort,
) {
  if (expectedHost == null) {
    return true;
  }
  if (uriHost != expectedHost) {
    return false;
  }
  return expectedPort == null || uriPort == expectedPort;
}

/// Linear-time glob matcher supporting `*` (single segment, never matches `/`)
/// and `**` (cross-segment, matches zero or more of any character).
///
/// Uses chunk decomposition over `**` and segment-exact literal searches over
/// `*`, guaranteeing zero regex backtracking / ReDoS even on 2048-char patterns.
final class CockpitWorldGlobMatcher {
  factory CockpitWorldGlobMatcher(String pattern) {
    final normalized = _collapseStars(pattern);
    if (!normalized.contains('**')) {
      return CockpitWorldGlobMatcher._(normalized.split('/'), null);
    }
    final rawChunks = normalized.split('**');
    final chunks = <List<String>>[
      for (final chunk in rawChunks) chunk.split('/'),
    ];
    return CockpitWorldGlobMatcher._(null, chunks);
  }

  const CockpitWorldGlobMatcher._(this._singleChunks, this._multiChunks);

  final List<String>? _singleChunks;
  final List<List<String>>? _multiChunks;

  static String _collapseStars(String pattern) {
    final buffer = StringBuffer();
    var starRun = 0;
    for (var i = 0; i < pattern.length; i += 1) {
      final code = pattern.codeUnitAt(i);
      if (code == 0x2a /* * */ ) {
        starRun += 1;
        continue;
      }
      if (starRun > 0) {
        buffer.write(starRun >= 2 ? '**' : '*');
        starRun = 0;
      }
      buffer.writeCharCode(code);
    }
    if (starRun > 0) {
      buffer.write(starRun >= 2 ? '**' : '*');
    }
    return buffer.toString();
  }

  bool matches(String path) {
    final single = _singleChunks;
    if (single != null) {
      return _matchExactSegments(single, path);
    }
    final chunks = _multiChunks!;
    // First chunk must match at index 0 with the earliest possible end.
    final firstEnd = _matchChunkPrefix(chunks.first, path, 0);
    if (firstEnd == -1) {
      return false;
    }
    final lastCanShareLeadingSlash =
        chunks.length == 2 && _sharesBoundarySlash(chunks.first, chunks.last);
    final lastMinStart = lastCanShareLeadingSlash ? firstEnd - 1 : firstEnd;
    // Last chunk must match ending at path.length with the latest start >= lastMinStart.
    final lastStart = _matchChunkSuffix(chunks.last, path, lastMinStart);
    if (lastStart == -1) {
      return false;
    }
    var pos = firstEnd;
    for (var i = 1; i < chunks.length - 1; i += 1) {
      final chunk = chunks[i];
      final from = _sharesBoundarySlash(chunks[i - 1], chunk) ? pos - 1 : pos;
      final limit = _sharesBoundarySlash(chunk, chunks[i + 1])
          ? lastStart + 1
          : lastStart;
      final nextEnd = _findMiddleChunk(chunk, path, from, limit);
      if (nextEnd == -1) {
        return false;
      }
      pos = nextEnd;
    }
    return true;
  }

  static bool _sharesBoundarySlash(List<String> left, List<String> right) =>
      left.length > 1 &&
      left.last.isEmpty &&
      right.length > 1 &&
      right.first.isEmpty;

  static bool _matchExactSegments(List<String> segs, String path) {
    var start = 0;
    for (var i = 0; i < segs.length; i += 1) {
      final isLast = i == segs.length - 1;
      final slash = path.indexOf('/', start);
      if (isLast) {
        if (slash != -1) {
          return false;
        }
        return _matchSegmentExact(segs[i], path, start, path.length);
      }
      if (slash == -1) {
        return false;
      }
      if (!_matchSegmentExact(segs[i], path, start, slash)) {
        return false;
      }
      start = slash + 1;
    }
    return true;
  }

  static int _matchChunkPrefix(List<String> segs, String path, int start) {
    if (segs.length == 1) {
      final slash = path.indexOf('/', start);
      final end = slash == -1 ? path.length : slash;
      return _matchSegmentPrefix(segs[0], path, start, end);
    }
    var cur = start;
    for (var i = 0; i < segs.length - 1; i += 1) {
      final slash = path.indexOf('/', cur);
      if (slash == -1 || !_matchSegmentExact(segs[i], path, cur, slash)) {
        return -1;
      }
      cur = slash + 1;
    }
    final nextSlash = path.indexOf('/', cur);
    final end = nextSlash == -1 ? path.length : nextSlash;
    return _matchSegmentPrefix(segs.last, path, cur, end);
  }

  static int _matchChunkSuffix(List<String> segs, String path, int minStart) {
    if (segs.length == 1) {
      final prevSlash = _lastSlashBefore(path, path.length, minStart);
      final segStart = prevSlash == -1 ? minStart : prevSlash + 1;
      return _matchSegmentSuffix(segs[0], path, segStart, path.length);
    }
    var end = path.length;
    for (var i = segs.length - 1; i > 0; i -= 1) {
      final slash = _lastSlashBefore(path, end, minStart);
      if (slash == -1 || !_matchSegmentExact(segs[i], path, slash + 1, end)) {
        return -1;
      }
      end = slash;
    }
    final prevSlash = _lastSlashBefore(path, end, minStart);
    final segStart = prevSlash == -1 ? minStart : prevSlash + 1;
    return _matchSegmentSuffix(segs.first, path, segStart, end);
  }

  static int _findMiddleChunk(
    List<String> segs,
    String path,
    int from,
    int limit,
  ) {
    if (segs.length == 1) {
      final pat = segs[0];
      if (pat.isEmpty) {
        return from;
      }
      var segStart = from;
      while (segStart <= limit) {
        final slash = path.indexOf('/', segStart);
        final segEnd = (slash == -1 || slash > limit) ? limit : slash;
        final found = _findInSegment(pat, path, segStart, segEnd);
        if (found != -1) {
          return found;
        }
        if (slash == -1 || slash >= limit) {
          break;
        }
        segStart = slash + 1;
      }
      return -1;
    }

    final slashes = <int>[];
    for (var i = from; i < limit; i += 1) {
      if (path.codeUnitAt(i) == 0x2f /* / */ ) {
        slashes.add(i);
      }
    }
    final neededSlashes = segs.length - 1;
    if (slashes.length < neededSlashes) {
      return -1;
    }
    for (var j = 0; j <= slashes.length - neededSlashes; j += 1) {
      final firstStart = j == 0 ? from : slashes[j - 1] + 1;
      if (_matchSegmentSuffix(segs.first, path, firstStart, slashes[j]) == -1) {
        continue;
      }
      var middleOk = true;
      for (var m = 1; m < segs.length - 1; m += 1) {
        if (!_matchSegmentExact(
          segs[m],
          path,
          slashes[j + m - 1] + 1,
          slashes[j + m],
        )) {
          middleOk = false;
          break;
        }
      }
      if (!middleOk) {
        continue;
      }
      final lastStart = slashes[j + neededSlashes - 1] + 1;
      final lastEnd = j + neededSlashes < slashes.length
          ? slashes[j + neededSlashes]
          : limit;
      final endPos = _matchSegmentPrefix(segs.last, path, lastStart, lastEnd);
      if (endPos != -1) {
        return endPos;
      }
    }
    return -1;
  }

  static int _lastSlashBefore(String path, int endExclusive, int minStart) {
    if (endExclusive <= minStart) {
      return -1;
    }
    final index = path.lastIndexOf('/', endExclusive - 1);
    return index >= minStart ? index : -1;
  }

  static bool _matchSegmentExact(String pat, String text, int start, int end) {
    if (!pat.contains('*')) {
      if (end - start != pat.length) {
        return false;
      }
      return _equalsRange(pat, text, start);
    }
    final parts = pat.split('*');
    final first = parts.first;
    final last = parts.last;
    if (first.length + last.length > end - start) {
      return false;
    }
    if (!_equalsRange(first, text, start)) {
      return false;
    }
    final limit = end - last.length;
    if (!_equalsRange(last, text, limit)) {
      return false;
    }
    var pos = start + first.length;
    for (var i = 1; i < parts.length - 1; i += 1) {
      final part = parts[i];
      if (part.isEmpty) {
        continue;
      }
      if (pos + part.length > limit) {
        return false;
      }
      final idx = text.indexOf(part, pos);
      if (idx == -1 || idx + part.length > limit) {
        return false;
      }
      pos = idx + part.length;
    }
    return true;
  }

  static int _matchSegmentPrefix(String pat, String text, int start, int end) {
    if (pat.isEmpty) {
      return start;
    }
    if (!pat.contains('*')) {
      if (start + pat.length > end || !_equalsRange(pat, text, start)) {
        return -1;
      }
      return start + pat.length;
    }
    final parts = pat.split('*');
    final first = parts.first;
    if (start + first.length > end || !_equalsRange(first, text, start)) {
      return -1;
    }
    var pos = start + first.length;
    for (var i = 1; i < parts.length; i += 1) {
      final part = parts[i];
      if (part.isEmpty) {
        continue;
      }
      if (pos + part.length > end) {
        return -1;
      }
      final idx = text.indexOf(part, pos);
      if (idx == -1 || idx + part.length > end) {
        return -1;
      }
      pos = idx + part.length;
    }
    return pos;
  }

  static int _matchSegmentSuffix(String pat, String text, int start, int end) {
    if (pat.isEmpty) {
      return end;
    }
    if (!pat.contains('*')) {
      final begin = end - pat.length;
      if (begin < start || !_equalsRange(pat, text, begin)) {
        return -1;
      }
      return begin;
    }
    final parts = pat.split('*');
    final last = parts.last;
    var limit = end - last.length;
    if (limit < start || !_equalsRange(last, text, limit)) {
      return -1;
    }
    for (var i = parts.length - 2; i >= 0; i -= 1) {
      final part = parts[i];
      if (part.isEmpty) {
        continue;
      }
      final maxStart = limit - part.length;
      if (maxStart < start) {
        return -1;
      }
      final idx = text.lastIndexOf(part, maxStart);
      if (idx == -1 || idx < start) {
        return -1;
      }
      limit = idx;
    }
    return limit;
  }

  static int _findInSegment(String pat, String text, int start, int end) {
    if (!pat.contains('*')) {
      if (start + pat.length > end) {
        return -1;
      }
      final idx = text.indexOf(pat, start);
      return (idx == -1 || idx + pat.length > end) ? -1 : idx + pat.length;
    }
    final parts = pat.split('*');
    var pos = start;
    for (final part in parts) {
      if (part.isEmpty) {
        continue;
      }
      if (pos + part.length > end) {
        return -1;
      }
      final idx = text.indexOf(part, pos);
      if (idx == -1 || idx + part.length > end) {
        return -1;
      }
      pos = idx + part.length;
    }
    return pos;
  }

  static bool _equalsRange(String needle, String haystack, int offset) {
    for (var i = 0; i < needle.length; i += 1) {
      if (needle.codeUnitAt(i) != haystack.codeUnitAt(offset + i)) {
        return false;
      }
    }
    return true;
  }
}
