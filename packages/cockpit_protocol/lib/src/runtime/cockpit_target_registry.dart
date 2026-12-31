// ignore_for_file: deprecated_member_use

import 'dart:collection';

import '../control/cockpit_locator.dart';
import '../control/cockpit_locator_resolution.dart';
import '../control/cockpit_locator_role.dart';
import '../control/cockpit_command_type.dart';
import '../errors/cockpit_command_error.dart';
import 'cockpit_snapshot.dart';
import 'cockpit_target.dart';
import 'cockpit_target_ref.dart';
import 'cockpit_target_geometry.dart';

typedef CockpitDiscoveredTargetsProvider = List<CockpitTarget> Function();
typedef CockpitDiscoveredTargetsReadinessProbe =
    bool Function({bool allowRouteFallback, String? routeName});

// Matching normalizes text, type names, and locator paths for every compared
// target; module-level patterns avoid recompiling them per comparison.
final RegExp _whitespacePattern = RegExp(r'\s+');
final RegExp _nonAlphanumericPattern = RegExp(r'[^a-z0-9]+');
final RegExp _pathCanonicalSeparators = RegExp(r'[>\[\]():\s]+');
final RegExp _pathSlashRuns = RegExp(r'/+');
final RegExp _digitsOnlyPattern = RegExp(r'^\d+$');
const int _nearestCandidateLimit = 5;
const double _nearestCandidateMinScore = 0.35;
const int _maxFuzzyCandidateLength = 128;

final class CockpitTargetResolutionResult {
  const CockpitTargetResolutionResult._({
    this.target,
    this.locatorResolution,
    this.error,
    this.matches = const <CockpitTarget>[],
  });

  /// Creates a CockpitTargetResolutionResult using the named constructor `success`.
  const CockpitTargetResolutionResult.success({
    required CockpitTarget target,
    CockpitLocatorResolution? locatorResolution,
    List<CockpitTarget> matches = const <CockpitTarget>[],
  }) : this._(
         target: target,
         locatorResolution: locatorResolution,
         matches: matches,
       );

  /// Creates a CockpitTargetResolutionResult using the named constructor `failure`.
  const CockpitTargetResolutionResult.failure({
    required CockpitCommandError error,
    List<CockpitTarget> matches = const <CockpitTarget>[],
  }) : this._(error: error, matches: matches);

  final CockpitTarget? target;
  final CockpitLocatorResolution? locatorResolution;
  final CockpitCommandError? error;
  final List<CockpitTarget> matches;

  bool get isSuccess => target != null && error == null;
}

final class CockpitTargetRegistry {
  static const int liveSnapshotTargetLimit = 25;
  static const int candidateDetailLimit = 8;

  /// Creates a CockpitTargetRegistry.
  CockpitTargetRegistry({this.routeName});

  final LinkedHashMap<String, CockpitTarget> _targets =
      LinkedHashMap<String, CockpitTarget>();

  String? routeName;
  CockpitDiscoveredTargetsProvider? discoveredTargetsProvider;
  CockpitDiscoveredTargetsReadinessProbe? discoveredTargetsReadinessProbe;
  int _discoveryCacheDepth = 0;
  List<CockpitTarget>? _cachedDiscoveredTargets;

  List<CockpitTarget> get registeredTargets =>
      List.unmodifiable(_targets.values.toList(growable: false));

  List<CockpitTarget> get visibleTargets => _withDiscoveryCache(() {
    return List.unmodifiable(<CockpitTarget>[
      ..._explicitVisibleTargets(),
      ..._deduplicatedDiscoveredVisibleTargets(),
    ]);
  });

  /// Returns every current target, keeping visible targets first and adding
  /// hidden targets only when they do not duplicate a visible target.
  List<CockpitTarget> get allTargets => _withDiscoveryCache(() {
    final targets = <CockpitTarget>[...visibleTargets];
    final hiddenTargets = <CockpitTarget>[
      ..._routeScopedTargets(
        _targets.values.where((target) => !target.isVisible),
      ),
      ..._routeScopedTargets(
        _discoveredTargets().where((target) => !target.isVisible),
      ),
    ];
    for (final target in hiddenTargets) {
      if (targets.any((candidate) => _targetsOverlap(candidate, target))) {
        continue;
      }
      targets.add(target);
    }
    return List<CockpitTarget>.unmodifiable(targets);
  });

  List<CockpitTarget> get routeReadyVisibleTargets => _withDiscoveryCache(() {
    return List.unmodifiable(<CockpitTarget>[
      ..._explicitVisibleTargets(allowRouteFallback: false),
      ..._deduplicatedDiscoveredVisibleTargets(allowRouteFallback: false),
    ]);
  });

  /// Runs related reads against one lazily captured discovered-target set.
  ///
  /// Failure reporting commonly needs counts, hints, and route projections
  /// from the same UI state. Keeping those reads in one scope avoids repeated
  /// runtime-tree discovery and guarantees a consistent diagnostic snapshot.
  T withDiscoverySnapshot<T>(T Function() read) => _withDiscoveryCache(read);

  /// Returns visible targets satisfying every condition in [locator].
  ///
  /// Results use visual order. A requested locator index reduces the result to
  /// that one target, while an out-of-range index returns an empty list.
  List<CockpitTarget> matchingVisibleTargets(CockpitLocator locator) {
    return matchingTargets(locator);
  }

  /// Returns targets satisfying every condition in [locator].
  ///
  /// Hidden targets are excluded by default. Set [includeHidden] only for a
  /// bounded query that must inspect currently mounted offscreen targets.
  List<CockpitTarget> matchingTargets(
    CockpitLocator locator, {
    bool includeHidden = false,
  }) {
    return _withDiscoveryCache(() {
      final matches = _preferCurrentRouteMatches(
        (includeHidden ? allTargets : visibleTargets)
            .where((target) => _matches(target, locator))
            .toList(growable: false),
      );
      if (locator.index != null) {
        final selected = _selectIndexedMatch(matches, locator);
        return selected == null
            ? const <CockpitTarget>[]
            : <CockpitTarget>[selected];
      }
      return List<CockpitTarget>.unmodifiable(
        _orderedMatches(matches, locator),
      );
    });
  }

  bool get hasRouteReadyVisibleTargets {
    return _withDiscoveryCache(() {
      if (_explicitVisibleTargets(allowRouteFallback: false).isNotEmpty) {
        return true;
      }
      final probe = discoveredTargetsReadinessProbe;
      if (probe != null) {
        return probe(allowRouteFallback: false, routeName: routeName);
      }
      return _discoveredVisibleTargets(allowRouteFallback: false).isNotEmpty;
    });
  }

  void register(CockpitTarget target) {
    _targets[target.registrationId] = target;
  }

  Map<String, Object?> routeDiagnostics({int hintLimit = 8}) {
    return _withDiscoveryCache(() {
      final registeredTargets = _targets.values.toList(growable: false);
      final discoveredTargets = _discoveredTargets();
      final allTargets = <CockpitTarget>[
        ...registeredTargets,
        ...discoveredTargets,
      ];

      return <String, Object?>{
        'currentRouteName': routeName,
        'registeredTargetCount': registeredTargets.length,
        'discoveredTargetCount': discoveredTargets.length,
        'visibleTargetCount': visibleTargets.length,
        'routeReadyVisibleTargetCount': routeReadyVisibleTargets.length,
        'registeredRouteCounts': _routeCounts(registeredTargets),
        'discoveredRouteCounts': _routeCounts(discoveredTargets),
        'hiddenTargetCount': allTargets
            .where((target) => !target.isVisible)
            .length,
        'targetHints': _targetHintsFor(
          allTargets.where((target) => target.isVisible),
          limit: hintLimit,
        ),
      };
    });
  }

  void unregister(String registrationId) {
    _targets.remove(registrationId);
  }

  CockpitTargetResolutionResult resolve(
    CockpitLocator locator, {
    CockpitCommandType? requiredCommand,
  }) {
    return _withDiscoveryCache(() {
      return _resolveTargets(
        locator,
        targets: visibleTargets,
        fallbackDiagnosticTargets: () => <CockpitTarget>[
          ..._targets.values,
          ..._discoveredTargets(),
        ],
        requiredCommand: requiredCommand,
      );
    });
  }

  /// Resolves [locator] against explicitly registered targets only.
  ///
  /// This avoids native tree discovery when a caller needs to preserve custom
  /// registrations before attempting a cheaper framework-element probe.
  CockpitTargetResolutionResult resolveRegistered(
    CockpitLocator locator, {
    CockpitCommandType? requiredCommand,
  }) {
    return _resolveTargets(
      locator,
      targets: _explicitVisibleTargets(),
      fallbackDiagnosticTargets: () => _targets.values,
      requiredCommand: requiredCommand,
    );
  }

  CockpitTargetResolutionResult _resolveTargets(
    CockpitLocator locator, {
    required List<CockpitTarget> targets,
    required Iterable<CockpitTarget> Function() fallbackDiagnosticTargets,
    CockpitCommandType? requiredCommand,
  }) {
    for (final candidate in _flatten(locator)) {
      final locatorMatches = _preferCurrentRouteMatches(
        targets
            .where((target) => _matches(target, candidate))
            .toList(growable: false),
      );
      final commandMatches = requiredCommand == null
          ? locatorMatches
          : locatorMatches
                .where(
                  (target) =>
                      target.supportedCommands.contains(requiredCommand),
                )
                .toList(growable: false);
      final matches = commandMatches.isEmpty ? locatorMatches : commandMatches;

      if (matches.isEmpty) {
        continue;
      }

      if (candidate.index != null) {
        final indexedMatch = _selectIndexedMatch(
          matches,
          candidate,
          requiredCommand: requiredCommand,
        );
        if (indexedMatch == null) {
          final orderedMatches = _orderedMatches(
            matches,
            candidate,
            requiredCommand: requiredCommand,
          );
          return CockpitTargetResolutionResult.failure(
            error: CockpitCommandError.targetNotFound(
              message:
                  'No matched target exists at the requested locator index.',
              details: <String, Object?>{
                'requestedLocator': candidate.toJson(),
                'matchedCount': matches.length,
                'requestedIndex': candidate.index,
                'candidateCount': orderedMatches.length,
                'candidates': _candidateIdsFor(orderedMatches),
                'candidateHints': _targetHintsFor(orderedMatches),
              },
            ),
            matches: matches,
          );
        }
        return CockpitTargetResolutionResult.success(
          target: indexedMatch,
          locatorResolution: CockpitLocatorResolution(
            matchedKind: candidate.kind,
            matchedValue: candidate.value,
            matchedSignals: _matchedSignals(candidate),
          ),
          matches: matches,
        );
      }

      if (matches.length > 1) {
        final orderedMatches = _orderedMatches(
          matches,
          candidate,
          requiredCommand: requiredCommand,
        );
        final preferredMatch = _selectPreferredMatch(
          matches,
          candidate,
          requiredCommand: requiredCommand,
        );
        if (preferredMatch != null) {
          return CockpitTargetResolutionResult.success(
            target: preferredMatch,
            locatorResolution: CockpitLocatorResolution(
              matchedKind: candidate.kind,
              matchedValue: candidate.value,
              matchedSignals: _matchedSignals(candidate),
            ),
            matches: matches,
          );
        }
        return CockpitTargetResolutionResult.failure(
          error: CockpitCommandError.ambiguousTarget(
            message: 'Multiple targets matched ${candidate.kind.name}.',
            details: <String, Object?>{
              'matchedKind': candidate.kind.name,
              'matchedValue': candidate.value,
              'candidateCount': orderedMatches.length,
              'candidates': _candidateIdsFor(orderedMatches),
              'candidateHints': _targetHintsFor(orderedMatches),
            },
          ),
          matches: matches,
        );
      }

      return CockpitTargetResolutionResult.success(
        target: matches.single,
        locatorResolution: CockpitLocatorResolution(
          matchedKind: candidate.kind,
          matchedValue: candidate.value,
          matchedSignals: _matchedSignals(candidate),
        ),
        matches: matches,
      );
    }

    return CockpitTargetResolutionResult.failure(
      error: CockpitCommandError.targetNotFound(
        message: 'No visible target matched the requested locator chain.',
        details: <String, Object?>{
          'requestedLocator': locator.toJson(),
          ..._locatorFailureDetails(
            locator,
            targets,
            allCandidates: fallbackDiagnosticTargets().toList(growable: false),
          ),
        },
      ),
    );
  }

  /// Explains a locator miss without expanding the full mounted tree.
  ///
  /// Reports per-signal matches, descendant-text selector hints for compound
  /// misses, nearest fuzzy candidates, offscreen matches that need scrolling,
  /// and matches hidden behind an overlay or modal route.
  Map<String, Object?> _locatorFailureDetails(
    CockpitLocator locator,
    List<CockpitTarget> targets, {
    required List<CockpitTarget> allCandidates,
  }) {
    final signals = locator.signals.toList(growable: false);
    final signalMatches = <Map<String, Object?>>[];
    for (final signal in signals) {
      final matches = targets
          .where(
            (target) => _matchesSignal(
              target,
              signal.kind,
              signal.value,
              locator.matchMode,
            ),
          )
          .toList(growable: false);
      signalMatches.add(<String, Object?>{
        'kind': signal.kind.name,
        'value': signal.value,
        'count': matches.length,
        if (matches.isNotEmpty)
          'candidates': _targetHintsFor(matches, limit: 4),
      });
    }

    final coveredMatches = <CockpitTarget>[];
    final offscreenMatches = <CockpitTarget>[];
    final seenDiagnosticIds = <String>{};
    for (final candidate in allCandidates) {
      if (!seenDiagnosticIds.add(candidate.registrationId)) {
        continue;
      }
      if (!_matches(candidate, locator)) {
        continue;
      }
      if (candidate.coveredByOverlay) {
        coveredMatches.add(candidate);
      } else if (!candidate.isVisible || _isOutsideViewport(candidate)) {
        offscreenMatches.add(candidate);
      }
    }

    final nearestCandidates = _nearestCandidatesFor(signals, allCandidates);

    final textSignals = signals
        .where((signal) => signal.kind == CockpitLocatorKind.text)
        .toList(growable: false);
    final typeSignals = signals
        .where((signal) => signal.kind == CockpitLocatorKind.type)
        .toList(growable: false);
    final selectorHints = <Map<String, Object?>>[];
    final seenSelectorHints = <String>{};
    if (textSignals.isNotEmpty && typeSignals.isNotEmpty) {
      for (final textSignal in textSignals) {
        final textMatches = targets
            .where(
              (target) => _matchesSignal(
                target,
                CockpitLocatorKind.text,
                textSignal.value,
                locator.matchMode,
              ),
            )
            .take(4);
        for (final textTarget in textMatches) {
          for (final typeSignal in typeSignals) {
            final ancestorMatch = textTarget.locatorAncestors.any(
              (ancestor) =>
                  _matchesTypeSignal(ancestor.typeName, typeSignal.value),
            );
            if (!ancestorMatch) {
              final directSelector =
                  'Text[${_quoteSelectorValue(textSignal.value)}]';
              if (seenSelectorHints.add(directSelector)) {
                selectorHints.add(<String, Object?>{
                  'selector': directSelector,
                  'reason':
                      'text matched, but the requested type was not the same target',
                  'target': _targetHintFor(textTarget),
                });
              }
              if (selectorHints.length >= 4) {
                break;
              }
              continue;
            }
            final scopedSelector =
                '${typeSignal.value} >> Text[${_quoteSelectorValue(textSignal.value)}]';
            if (!seenSelectorHints.add(scopedSelector)) {
              continue;
            }
            selectorHints.add(<String, Object?>{
              'selector': scopedSelector,
              'reason': 'text is on a descendant Text node',
              'target': _targetHintFor(textTarget),
            });
            if (selectorHints.length >= 4) {
              break;
            }
          }
          if (selectorHints.length >= 4) {
            break;
          }
        }
        if (selectorHints.length >= 4) {
          break;
        }
      }
    }

    return <String, Object?>{
      if (signalMatches.isNotEmpty) 'signalMatches': signalMatches,
      if (selectorHints.isNotEmpty) 'selectorHints': selectorHints,
      if (nearestCandidates.isNotEmpty) 'nearestCandidates': nearestCandidates,
      if (offscreenMatches.isNotEmpty) ...<String, Object?>{
        'matchedOffscreen': true,
        'offscreenHint':
            'Matching target exists offscreen; use scrollUntilVisible to bring it into view.',
        'offscreenCandidates': _targetHintsFor(offscreenMatches, limit: 4),
      },
      if (coveredMatches.isNotEmpty) ...<String, Object?>{
        'coveredByOverlay': true,
        'overlayHint':
            'Matching target is covered by an overlay or modal route; dismiss the overlay first.',
        'coveredCandidates': _targetHintsFor(coveredMatches, limit: 4),
      },
    };
  }

  bool _isOutsideViewport(CockpitTarget target) {
    final geometry = target.geometryProvider?.call();
    if (geometry == null) {
      return false;
    }
    return geometry.right <= geometry.viewportLeft ||
        geometry.left >= geometry.viewportRight ||
        geometry.bottom <= geometry.viewportTop ||
        geometry.top >= geometry.viewportBottom;
  }

  List<Map<String, Object?>> _nearestCandidatesFor(
    List<CockpitLocatorSignal> signals,
    List<CockpitTarget> candidates,
  ) {
    final fuzzySignals = signals
        .where(
          (signal) =>
              signal.kind != CockpitLocatorKind.ref &&
              signal.kind != CockpitLocatorKind.registrationId,
        )
        .toList(growable: false);
    if (fuzzySignals.isEmpty || candidates.isEmpty) {
      return const <Map<String, Object?>>[];
    }

    final scored = <({CockpitTarget target, double score})>[];
    final seenTargets = <String>{};
    for (final candidate in candidates) {
      if (!seenTargets.add(candidate.registrationId)) {
        continue;
      }
      var bestScore = 0.0;
      for (final signal in fuzzySignals) {
        final score = _bestSignalSimilarity(candidate, signal);
        if (score > bestScore) {
          bestScore = score;
        }
      }
      if (bestScore >= _nearestCandidateMinScore) {
        scored.add((target: candidate, score: bestScore));
      }
    }

    scored.sort((left, right) {
      final scoreCompare = right.score.compareTo(left.score);
      if (scoreCompare != 0) {
        return scoreCompare;
      }
      final visibilityCompare = (right.target.isVisible ? 1 : 0).compareTo(
        left.target.isVisible ? 1 : 0,
      );
      if (visibilityCompare != 0) {
        return visibilityCompare;
      }
      final overlayCompare = (left.target.coveredByOverlay ? 1 : 0).compareTo(
        right.target.coveredByOverlay ? 1 : 0,
      );
      if (overlayCompare != 0) {
        return overlayCompare;
      }
      return left.target.registrationId.compareTo(right.target.registrationId);
    });

    final hints = <Map<String, Object?>>[];
    final seenSignatures = <String>{};
    for (final entry in scored) {
      final baseHint = _targetHintFor(entry.target);
      if (!seenSignatures.add(_targetHintSignature(baseHint))) {
        continue;
      }
      final testId =
          entry.target.cockpitId ??
          entry.target.semanticId ??
          entry.target.keyValue;
      hints.add(<String, Object?>{
        ...baseHint,
        'testId': ?testId,
        if (entry.target.role != null || entry.target.typeName != null)
          'role': entry.target.role ?? entry.target.typeName,
        'score': double.parse(entry.score.toStringAsFixed(3)),
        if (!entry.target.isVisible || _isOutsideViewport(entry.target))
          'offscreen': true,
        if (entry.target.coveredByOverlay) 'coveredByOverlay': true,
      });
      if (hints.length >= _nearestCandidateLimit) {
        break;
      }
    }
    return hints;
  }

  double _bestSignalSimilarity(
    CockpitTarget target,
    CockpitLocatorSignal signal,
  ) {
    final fields = switch (signal.kind) {
      CockpitLocatorKind.type || CockpitLocatorKind.role => <String?>[
        target.typeName,
        target.role,
        cockpitInferTargetRole(
          typeName: target.typeName,
          explicitRole: target.role,
          supportedCommands: target.supportedCommands,
          control: target.control,
        ),
      ],
      CockpitLocatorKind.route => <String?>[target.routeName],
      CockpitLocatorKind.path => <String?>[target.path],
      CockpitLocatorKind.key ||
      CockpitLocatorKind.cockpitId ||
      CockpitLocatorKind.nativeId ||
      CockpitLocatorKind.testId => <String?>[
        target.cockpitId,
        target.keyValue,
        target.semanticId,
        target.text,
        target.tooltip,
      ],
      _ => <String?>[
        target.text,
        ...target.textParts,
        target.tooltip,
        target.semanticId,
        target.cockpitId,
        target.keyValue,
      ],
    };
    var best = 0.0;
    for (final field in fields) {
      if (field == null || field.isEmpty) {
        continue;
      }
      final score = _candidateSimilarity(field, signal.value);
      if (score > best) {
        best = score;
        if (best >= 1.0) {
          break;
        }
      }
    }
    return best;
  }

  double _candidateSimilarity(String candidate, String query) {
    final normalizedCandidate = _normalizeForSimilarity(candidate);
    final normalizedQuery = _normalizeForSimilarity(query);
    if (normalizedCandidate.isEmpty || normalizedQuery.isEmpty) {
      return 0;
    }
    if (normalizedCandidate == normalizedQuery) {
      return 1;
    }
    final boundedCandidate =
        normalizedCandidate.length > _maxFuzzyCandidateLength
        ? normalizedCandidate.substring(0, _maxFuzzyCandidateLength)
        : normalizedCandidate;
    final boundedQuery = normalizedQuery.length > _maxFuzzyCandidateLength
        ? normalizedQuery.substring(0, _maxFuzzyCandidateLength)
        : normalizedQuery;
    var best = cockpitFuzzyTextSimilarity(boundedCandidate, boundedQuery);
    if (boundedCandidate.contains(boundedQuery) ||
        boundedQuery.contains(boundedCandidate)) {
      final shorter = boundedCandidate.length < boundedQuery.length
          ? boundedCandidate.length
          : boundedQuery.length;
      final longer = boundedCandidate.length > boundedQuery.length
          ? boundedCandidate.length
          : boundedQuery.length;
      final substringScore = 0.78 + (0.20 * shorter / longer);
      if (substringScore > best) {
        best = substringScore;
      }
    }
    final candidateTokens = _similarityTokens(boundedCandidate);
    final queryTokens = _similarityTokens(boundedQuery);
    if (candidateTokens.isNotEmpty && queryTokens.isNotEmpty) {
      final shared = candidateTokens.intersection(queryTokens).length;
      if (shared > 0) {
        final union = candidateTokens.length + queryTokens.length - shared;
        final tokenScore = shared / union;
        if (tokenScore > best) {
          best = tokenScore;
        }
      }
    }
    return best;
  }

  String _normalizeForSimilarity(String value) =>
      value.replaceAll(_whitespacePattern, ' ').trim().toLowerCase();

  Set<String> _similarityTokens(String normalizedValue) => normalizedValue
      .split(_nonAlphanumericPattern)
      .where((token) => token.isNotEmpty)
      .toSet();

  String _quoteSelectorValue(String value) {
    return '"${value.replaceAll(r'\\', r'\\\\').replaceAll('"', r'\\"')}"';
  }

  CockpitTargetResolutionResult resolveCommand(CockpitCommandType commandType) {
    return _withDiscoveryCache(() {
      final matches = _preferCurrentRouteMatches(
        visibleTargets
            .where((target) => target.supportedCommands.contains(commandType))
            .toList(growable: false),
      );
      if (matches.isEmpty) {
        return CockpitTargetResolutionResult.failure(
          error: CockpitCommandError.targetNotFound(
            message: 'No visible target supports ${commandType.name}.',
            details: <String, Object?>{'requiredCommand': commandType.name},
          ),
        );
      }
      if (matches.length > 1) {
        return CockpitTargetResolutionResult.failure(
          error: CockpitCommandError.ambiguousTarget(
            message: 'Multiple visible targets support ${commandType.name}.',
            details: <String, Object?>{
              'requiredCommand': commandType.name,
              'candidateCount': matches.length,
              'candidates': _candidateIdsFor(matches),
              'candidateHints': _targetHintsFor(matches),
            },
          ),
          matches: matches,
        );
      }
      return CockpitTargetResolutionResult.success(target: matches.single);
    });
  }

  CockpitSnapshot snapshot() {
    return _withDiscoveryCache(() {
      final targets = visibleTargets;
      final prioritizedTargets = _prioritizeForLiveSnapshot(targets);
      final truncatedTargets = prioritizedTargets
          .take(liveSnapshotTargetLimit)
          .map(_liveSnapshotTarget)
          .toList(growable: false);

      return CockpitSnapshot(
        routeName: routeName,
        visibleTargets: truncatedTargets,
        truncated: prioritizedTargets.length > liveSnapshotTargetLimit,
        summary: CockpitSnapshotSummary(
          visibleTargetCount: targets.length,
          targetsWithCockpitIdCount: targets
              .where((target) => target.cockpitId != null)
              .length,
          targetsWithTextCount: targets
              .where((target) => target.text != null && target.text!.isNotEmpty)
              .length,
          styleDetailsIncluded: false,
          diagnosticPropertiesIncluded: false,
          ancestorSummariesIncluded: false,
          rebuildSummaryIncluded: false,
          accessibilitySummaryIncluded: false,
        ),
      );
    });
  }

  CockpitSnapshotTarget _liveSnapshotTarget(CockpitTarget target) {
    return CockpitSnapshotTarget(
      registrationId: target.registrationId,
      cockpitId: target.cockpitId,
      semanticId: target.semanticId,
      keyValue: target.keyValue,
      text: target.text,
      textParts: target.textParts.toList(growable: false),
      tooltip: target.tooltip,
      typeName: target.typeName,
      role: target.role,
      path: target.path,
      scrollablePath: target.scrollablePath,
      scrollableKeyValue: target.scrollableKeyValue,
      scrollableTypeName: target.scrollableTypeName,
      routeName: target.routeName,
      visible: target.isVisible,
      coveredByOverlay: target.coveredByOverlay,
      supportedCommands: target.supportedCommands.toList(growable: false),
      control: target.control,
    );
  }

  T _withDiscoveryCache<T>(T Function() action) {
    _discoveryCacheDepth += 1;
    try {
      return action();
    } finally {
      _discoveryCacheDepth -= 1;
      if (_discoveryCacheDepth == 0) {
        _cachedDiscoveredTargets = null;
      }
    }
  }

  List<CockpitTarget> _discoveredTargets() {
    final provider = discoveredTargetsProvider;
    if (provider == null) {
      return const <CockpitTarget>[];
    }
    if (_discoveryCacheDepth > 0) {
      return _cachedDiscoveredTargets ??= provider().toList(growable: false);
    }
    return provider().toList(growable: false);
  }

  List<CockpitTarget> _prioritizeForLiveSnapshot(List<CockpitTarget> targets) {
    final prioritized = targets.toList(growable: false);
    prioritized.sort((left, right) {
      final commandCompare = _controlRank(right).compareTo(_controlRank(left));
      if (commandCompare != 0) {
        return commandCompare;
      }

      final leftSignalScore = _signalScore(left);
      final rightSignalScore = _signalScore(right);
      final signalCompare = rightSignalScore.compareTo(leftSignalScore);
      if (signalCompare != 0) {
        return signalCompare;
      }

      return left.registrationId.compareTo(right.registrationId);
    });
    return prioritized;
  }

  int _controlRank(CockpitTarget target) =>
      (target.control == null ? 0 : 100) + target.supportedCommands.length;

  int _signalScore(CockpitTarget target) {
    var score = 0;
    if (target.keyValue != null && target.keyValue!.isNotEmpty) {
      score += 4;
    }
    if (target.semanticId != null && target.semanticId!.isNotEmpty) {
      score += 3;
    }
    if (target.text != null && target.text!.isNotEmpty) {
      score += 2;
    }
    if (target.tooltip != null && target.tooltip!.isNotEmpty) {
      score += 1;
    }
    return score;
  }

  List<Map<String, Object?>> _targetHintsFor(
    Iterable<CockpitTarget> targets, {
    int limit = 8,
  }) {
    final hints = <Map<String, Object?>>[];
    final seen = <String>{};
    for (final target in targets) {
      final hint = _targetHintFor(target);
      if (!seen.add(_targetHintSignature(hint))) {
        continue;
      }
      hints.add(hint);
      if (hints.length >= limit) {
        break;
      }
    }
    return hints;
  }

  List<String> _candidateIdsFor(Iterable<CockpitTarget> targets) {
    return targets
        .take(candidateDetailLimit)
        .map((target) => target.registrationId)
        .toList(growable: false);
  }

  Map<String, Object?> _targetHintFor(CockpitTarget target) {
    final hint = <String, Object?>{
      if (target.cockpitId != null) 'cockpitId': target.cockpitId,
      if (target.semanticId != null) 'semanticId': target.semanticId,
      if (target.keyValue != null) 'key': target.keyValue,
      if (target.text != null) 'text': target.text,
      if (target.tooltip != null) 'tooltip': target.tooltip,
      if (target.typeName != null) 'type': target.typeName,
      if (target.role != null) 'role': target.role,
      if (target.routeName.isNotEmpty) 'route': target.routeName,
      if (target.supportedCommands.isNotEmpty)
        'supportedCommands': target.supportedCommands
            .map((command) => command.name)
            .toList(growable: false),
    };
    if (hint.isEmpty) {
      hint['registrationId'] = target.registrationId;
    }
    return hint;
  }

  String _targetHintSignature(Map<String, Object?> hint) {
    return <Object?>[
      hint['cockpitId'],
      hint['semanticId'],
      hint['key'],
      hint['text'],
      hint['tooltip'],
      hint['type'],
      hint['role'],
      hint['route'],
      hint['supportedCommands'],
    ].join('|');
  }

  Iterable<CockpitLocator> _flatten(CockpitLocator locator) sync* {
    yield locator;
    for (final fallback in locator.fallbacks) {
      yield* _flatten(fallback);
    }
  }

  bool _matches(CockpitTarget target, CockpitLocator locator) {
    if (!locator.hasSignals) {
      return false;
    }
    for (final signal in locator.signals) {
      if (!_matchesSignal(
        target,
        signal.kind,
        signal.value,
        locator.matchMode,
      )) {
        return false;
      }
    }
    final ancestor = locator.ancestor;
    if (ancestor != null && !_matchesAncestorScope(target, ancestor)) {
      return false;
    }
    return true;
  }

  bool _matchesSignal(
    CockpitTarget target,
    CockpitLocatorKind kind,
    String value,
    CockpitTextMatchMode matchMode,
  ) {
    return switch (kind) {
      CockpitLocatorKind.ref => cockpitTargetRefMatches(
        target.registrationId,
        value,
      ),
      CockpitLocatorKind.cockpitId => target.cockpitId == value,
      CockpitLocatorKind.semanticId => _matchesTextSignal(
        target.semanticId,
        value,
        matchMode,
      ),
      CockpitLocatorKind.key => target.keyValue == value,
      CockpitLocatorKind.text => _matchesTextLocator(target, value, matchMode),
      CockpitLocatorKind.tooltip => _matchesTextSignal(
        target.tooltip,
        value,
        matchMode,
      ),
      CockpitLocatorKind.type => _matchesTypeSignal(target.typeName, value),
      CockpitLocatorKind.role => _matchesRoleSignal(target, value),
      CockpitLocatorKind.route => target.routeName == value,
      CockpitLocatorKind.registrationId => target.registrationId == value,
      CockpitLocatorKind.path => _matchesPath(target.path, value),
      CockpitLocatorKind.nativeId ||
      CockpitLocatorKind.testId ||
      CockpitLocatorKind.coordinate ||
      CockpitLocatorKind.visual => false,
    };
  }

  bool _matchesRoleSignal(CockpitTarget target, String expectedRole) {
    if (cockpitTargetMatchesRole(
      target.typeName,
      explicitRole: target.role,
      supportedCommands: target.supportedCommands,
      control: target.control,
      expectedRole: expectedRole,
    )) {
      return true;
    }
    if (cockpitCanonicalRole(expectedRole) != 'tab' ||
        !target.supportedCommands.contains(CockpitCommandType.tap)) {
      return false;
    }
    final inferred = cockpitInferTargetRole(
      typeName: target.typeName,
      explicitRole: target.role,
      supportedCommands: target.supportedCommands,
      control: target.control,
    );
    if (inferred != null && inferred != 'button') {
      return false;
    }
    final baseType = _normalizeTypeName(target.typeName);
    if (baseType != null && baseType.contains('button')) {
      return false;
    }
    for (final ancestor in target.locatorAncestors) {
      if (ancestor.role != null &&
          cockpitCanonicalRole(ancestor.role!) == 'tab') {
        return true;
      }
      final typeName = ancestor.typeName;
      final genericIndex = typeName.indexOf('<');
      final base =
          (genericIndex < 0 ? typeName : typeName.substring(0, genericIndex))
              .trim()
              .toLowerCase();
      if (_tabAncestorBoundaries.contains(base)) {
        return false;
      }
      if (_tabAncestorTypes.contains(base)) {
        return true;
      }
    }
    return false;
  }

  static const Set<String> _interactiveAncestorRoles = <String>{
    'button',
    'tab',
    'input',
    'checkbox',
    'switch',
    'radio',
    'slider',
    'menu',
  };

  bool _hasInteractiveAncestor(List<CockpitSnapshotAncestor> ancestors) {
    for (final ancestor in ancestors) {
      final role = cockpitInferTargetRole(
        typeName: ancestor.typeName,
        explicitRole: ancestor.role,
      );
      if (role != null && _interactiveAncestorRoles.contains(role)) {
        return true;
      }
    }
    return false;
  }

  static const Set<String> _tabAncestorTypes = <String>{
    'tab',
    'tabbar',
    'navigationdestination',
    'navigationbar',
    'navigationraildestination',
    'navigationdrawerdestination',
    'bottomnavigationbaritem',
    'bottomnavigationbar',
    'cupertinotabbar',
  };

  static const Set<String> _tabAncestorBoundaries = <String>{
    'tabbarview',
    'scaffold',
    'navigator',
    'overlay',
  };

  bool _matchesTextLocator(
    CockpitTarget target,
    String expected,
    CockpitTextMatchMode matchMode,
  ) {
    return <String?>[
      target.text,
      ...target.textParts,
      target.displayLabel,
      target.tooltip,
    ].any((candidate) => _matchesTextSignal(candidate, expected, matchMode));
  }

  bool _matchesTextSignal(
    String? candidate,
    String expected,
    CockpitTextMatchMode matchMode,
  ) => candidate != null && cockpitTextMatches(candidate, expected, matchMode);

  bool _matchesTypeSignal(String? candidate, String expected) {
    final normalizedCandidate = _normalizeTypeName(candidate);
    final normalizedExpected = _normalizeTypeName(expected);
    if (normalizedCandidate == null || normalizedExpected == null) {
      return false;
    }
    if (normalizedCandidate == normalizedExpected) {
      return true;
    }
    // Flutter's official text finder treats Text, RichText, and
    // SelectableText as one text surface. Keep the selector grammar equally
    // useful when Material/Cupertino widgets materialize a label as RichText.
    const textTypes = <String>{'text', 'richtext', 'selectabletext'};
    return textTypes.contains(normalizedCandidate) &&
        textTypes.contains(normalizedExpected);
  }

  String? _normalizeText(String? value) {
    if (value == null) {
      return null;
    }
    final normalized = value.replaceAll(_whitespacePattern, ' ').trim();
    return normalized.isEmpty ? null : normalized;
  }

  String? _normalizeTypeName(String? value) {
    final normalized = _normalizeText(value)?.toLowerCase();
    if (normalized == null) {
      return null;
    }
    final compact = normalized.replaceAll(_nonAlphanumericPattern, '');
    return compact.isEmpty ? null : compact;
  }

  List<CockpitTarget> _explicitVisibleTargets({
    bool allowRouteFallback = true,
  }) {
    return _visibleTargetsFor(
      _targets.values,
      allowRouteFallback: allowRouteFallback,
    );
  }

  List<CockpitTarget> _discoveredVisibleTargets({
    bool allowRouteFallback = true,
  }) {
    return _visibleTargetsFor(
      _discoveredTargets(),
      allowRouteFallback: allowRouteFallback,
    );
  }

  List<CockpitTarget> _visibleTargetsFor(
    Iterable<CockpitTarget> targets, {
    bool allowRouteFallback = true,
  }) {
    return _routeScopedTargets(
      targets.where((target) => target.isVisible),
      allowRouteFallback: allowRouteFallback,
    );
  }

  List<CockpitTarget> _routeScopedTargets(
    Iterable<CockpitTarget> targets, {
    bool allowRouteFallback = true,
  }) {
    final scopedTargets = targets.toList(growable: false);
    final currentRouteName = routeName;
    if (currentRouteName == null || currentRouteName.isEmpty) {
      return scopedTargets;
    }

    final routeMatched = <CockpitTarget>[];
    final otherRouteTargets = <CockpitTarget>[];
    for (final target in scopedTargets) {
      if (target.routeName == currentRouteName) {
        routeMatched.add(target);
      } else {
        otherRouteTargets.add(target);
      }
    }
    if (routeMatched.isNotEmpty) {
      // Discovery only surfaces targets whose enclosing route is current in
      // its own navigator, so other route names belong to nested navigators
      // that are co-visible with the host route. Keep them addressable while
      // preferring host-route matches during resolution.
      if (otherRouteTargets.isEmpty) {
        return routeMatched;
      }
      return <CockpitTarget>[...routeMatched, ...otherRouteTargets];
    }
    if (!allowRouteFallback) {
      return const <CockpitTarget>[];
    }

    final unresolvedRouteTargets = scopedTargets
        .where((target) => _isUnresolvedRouteTarget(target.routeName))
        .toList(growable: false);
    if (unresolvedRouteTargets.isNotEmpty) {
      return unresolvedRouteTargets;
    }

    return scopedTargets;
  }

  Map<String, int> _routeCounts(Iterable<CockpitTarget> targets) {
    final counts = <String, int>{};
    for (final target in targets) {
      final route = target.routeName.isEmpty ? '<empty>' : target.routeName;
      counts[route] = (counts[route] ?? 0) + 1;
    }
    return counts;
  }

  bool _isUnresolvedRouteTarget(String routeName) {
    return routeName.isEmpty || routeName == '/';
  }

  List<CockpitTarget> _deduplicatedDiscoveredVisibleTargets({
    bool allowRouteFallback = true,
  }) {
    final explicitTargets = _explicitVisibleTargets(
      allowRouteFallback: allowRouteFallback,
    );
    if (explicitTargets.isEmpty) {
      return _discoveredVisibleTargets(allowRouteFallback: allowRouteFallback);
    }

    return _discoveredVisibleTargets(allowRouteFallback: allowRouteFallback)
        .where((discovered) {
          return !explicitTargets.any(
            (explicit) => _targetsOverlap(explicit, discovered),
          );
        })
        .toList(growable: false);
  }

  bool _targetsOverlap(CockpitTarget explicit, CockpitTarget discovered) {
    final explicitNode = explicit.diagnosticNodeProvider?.call();
    final discoveredNode = discovered.diagnosticNodeProvider?.call();
    if (explicitNode != null &&
        discoveredNode != null &&
        identical(explicitNode, discoveredNode)) {
      return true;
    }
    if (_sameSignal(explicit.keyValue, discovered.keyValue)) {
      return true;
    }
    if (_sameSignal(explicit.cockpitId, discovered.cockpitId)) {
      return true;
    }
    if (_sameSignal(explicit.semanticId, discovered.semanticId)) {
      return true;
    }
    if (_sameSignal(explicit.tooltip, discovered.tooltip) &&
        explicit.typeName == discovered.typeName &&
        explicit.routeName == discovered.routeName) {
      return true;
    }
    if (_sameSignal(explicit.text, discovered.text) &&
        explicit.typeName == discovered.typeName &&
        explicit.routeName == discovered.routeName) {
      return true;
    }
    return false;
  }

  bool _sameSignal(String? left, String? right) {
    return left != null &&
        right != null &&
        left.isNotEmpty &&
        right.isNotEmpty &&
        left == right;
  }

  /// Visible targets include co-visible nested-navigator routes so they stay
  /// addressable, but when a locator matches targets on the host route those
  /// must win outright instead of tying into an ambiguous-target failure.
  List<CockpitTarget> _preferCurrentRouteMatches(List<CockpitTarget> matches) {
    final currentRouteName = routeName;
    if (currentRouteName == null ||
        currentRouteName.isEmpty ||
        matches.length < 2) {
      return matches;
    }
    final routeMatched = matches
        .where((target) => target.routeName == currentRouteName)
        .toList(growable: false);
    if (routeMatched.isEmpty || routeMatched.length == matches.length) {
      return matches;
    }
    return routeMatched;
  }

  CockpitTarget? _selectPreferredMatch(
    List<CockpitTarget> matches,
    CockpitLocator locator, {
    CockpitCommandType? requiredCommand,
  }) {
    if (matches.length < 2) {
      return matches.isEmpty ? null : matches.single;
    }

    final sorted = matches.toList(growable: false)
      ..sort((left, right) {
        final scoreCompare =
            _matchPriorityScore(
              right,
              locator,
              requiredCommand: requiredCommand,
            ).compareTo(
              _matchPriorityScore(
                left,
                locator,
                requiredCommand: requiredCommand,
              ),
            );
        if (scoreCompare != 0) {
          return scoreCompare;
        }
        return left.registrationId.compareTo(right.registrationId);
      });

    final bestScore = _matchPriorityScore(
      sorted.first,
      locator,
      requiredCommand: requiredCommand,
    );
    final hasTie = sorted
        .skip(1)
        .any(
          (candidate) =>
              _matchPriorityScore(
                candidate,
                locator,
                requiredCommand: requiredCommand,
              ) ==
              bestScore,
        );
    if (hasTie || bestScore <= 0) {
      return null;
    }
    return sorted.first;
  }

  CockpitTarget? _selectIndexedMatch(
    List<CockpitTarget> matches,
    CockpitLocator locator, {
    CockpitCommandType? requiredCommand,
  }) {
    final index = locator.index;
    if (index == null) {
      return null;
    }
    if (index < 0) {
      return null;
    }
    final ordered = _orderedMatches(
      matches,
      locator,
      requiredCommand: requiredCommand,
    );
    if (index >= ordered.length) {
      return null;
    }
    return ordered[index];
  }

  List<CockpitTarget> _orderedMatches(
    List<CockpitTarget> matches,
    CockpitLocator locator, {
    CockpitCommandType? requiredCommand,
  }) {
    final ordered = matches.toList(growable: false)
      ..sort((left, right) {
        final geometryCompare = _compareGeometry(left, right);
        if (geometryCompare != 0) {
          return geometryCompare;
        }

        final scoreCompare =
            _matchPriorityScore(
              right,
              locator,
              requiredCommand: requiredCommand,
            ).compareTo(
              _matchPriorityScore(
                left,
                locator,
                requiredCommand: requiredCommand,
              ),
            );
        if (scoreCompare != 0) {
          return scoreCompare;
        }

        return left.registrationId.compareTo(right.registrationId);
      });
    return ordered;
  }

  int _compareGeometry(CockpitTarget left, CockpitTarget right) {
    final leftGeometry = left.geometryProvider?.call();
    final rightGeometry = right.geometryProvider?.call();
    if (leftGeometry == null || rightGeometry == null) {
      if (leftGeometry == null && rightGeometry == null) {
        return 0;
      }
      return leftGeometry == null ? 1 : -1;
    }

    final topCompare = leftGeometry.top.compareTo(rightGeometry.top);
    if (topCompare != 0) {
      return topCompare;
    }
    final leftCompare = leftGeometry.left.compareTo(rightGeometry.left);
    if (leftCompare != 0) {
      return leftCompare;
    }
    final areaCompare = _geometryArea(
      leftGeometry,
    ).compareTo(_geometryArea(rightGeometry));
    if (areaCompare != 0) {
      return areaCompare;
    }
    return 0;
  }

  double _geometryArea(CockpitTargetGeometry geometry) {
    return geometry.width * geometry.height;
  }

  int _matchPriorityScore(
    CockpitTarget target,
    CockpitLocator locator, {
    CockpitCommandType? requiredCommand,
  }) {
    var score = 0;
    final textSignal = locator.signalMap[CockpitLocatorKind.text.name];
    if (textSignal != null) {
      score += _textMatchPriorityScore(target, textSignal, locator.matchMode);
    }
    final tooltipSignal = locator.signalMap[CockpitLocatorKind.tooltip.name];
    if (tooltipSignal != null) {
      score += _textSignalPriorityScore(
        target.tooltip,
        tooltipSignal,
        locator.matchMode,
        sourceScore: 20,
      );
    }
    final semanticIdSignal =
        locator.signalMap[CockpitLocatorKind.semanticId.name];
    if (semanticIdSignal != null) {
      score += _textSignalPriorityScore(
        target.semanticId,
        semanticIdSignal,
        locator.matchMode,
        sourceScore: 24,
      );
    }
    final pathSignal = locator.signalMap[CockpitLocatorKind.path.name];
    if (pathSignal != null) {
      score += _pathMatchPriorityScore(target.path, pathSignal);
    }
    final roleSignal = locator.signalMap[CockpitLocatorKind.role.name];
    if (roleSignal != null) {
      final canonicalRole = cockpitCanonicalRole(roleSignal);
      if (target.role != null &&
          cockpitCanonicalRole(target.role!) == canonicalRole) {
        score += 8;
      }
      if (cockpitInferTargetRole(
            typeName: target.typeName,
            explicitRole: target.role,
          ) ==
          canonicalRole) {
        score += 6;
      }
      if (target.control != null) {
        score += 4;
      }
      if (canonicalRole == 'text') {
        if (_normalizeTypeName(target.typeName) != 'richtext') {
          score += 4;
        }
        if (target.supportedCommands.isEmpty &&
            !_hasInteractiveAncestor(target.locatorAncestors)) {
          score += 12;
        }
      }
    }
    final registrationIdSignal =
        locator.signalMap[CockpitLocatorKind.registrationId.name];
    if (registrationIdSignal != null &&
        target.registrationId == registrationIdSignal) {
      score += 40;
    }
    if (target.supportedCommands.isNotEmpty) {
      score += 8;
      // A text match often lands on a label beside its tappable control
      // (for example `Text('Wallets')` inside a `GestureDetector`); prefer
      // the control so `dev tap 'Wallets'` hits the handler rather than a
      // passive label node.
      if (target.supportedCommands.contains(CockpitCommandType.tap)) {
        score += 10;
      }
      if (target.supportedCommands.contains(CockpitCommandType.longPress)) {
        score += 2;
      }
    }
    // A command-scoped lookup (for example `dev copy 'Task title'`) must land
    // on a target that actually advertises that command. A label carrying the
    // same text still outranks a passive copy of it when only the control can
    // run the operation.
    if (requiredCommand != null &&
        target.supportedCommands.contains(requiredCommand)) {
      score += 24;
    }
    if (target.keyValue != null && target.keyValue!.isNotEmpty) {
      score += 4;
    }
    if (target.cockpitId != null && target.cockpitId!.isNotEmpty) {
      score += 3;
    }
    if (target.semanticId != null && target.semanticId!.isNotEmpty) {
      score += 2;
    }
    if (target.text != null && target.text!.isNotEmpty) {
      score += 1;
    }
    score += locator.signalMap.length * 2;
    return score;
  }

  bool _matchesAncestorChain(
    List<CockpitSnapshotAncestor> ancestors,
    CockpitLocator locator,
  ) {
    for (var index = 0; index < ancestors.length; index += 1) {
      if (!_matchesAncestor(ancestors[index], locator)) {
        continue;
      }
      final nested = locator.ancestor;
      if (nested == null) {
        return true;
      }
      if (_matchesAncestorChain(ancestors.sublist(index + 1), nested)) {
        return true;
      }
    }
    return false;
  }

  bool _matchesAncestorScope(CockpitTarget target, CockpitLocator locator) {
    if (_matchesRouteOnlyScope(target.routeName, locator)) {
      return true;
    }
    return _matchesAncestorChain(target.locatorAncestors, locator);
  }

  bool _matchesRouteOnlyScope(String routeName, CockpitLocator locator) {
    final routeSignal = locator.signalMap[CockpitLocatorKind.route.name];
    return routeSignal != null &&
        routeSignal == routeName &&
        locator.signalMap.length == 1 &&
        locator.ancestor == null;
  }

  bool _matchesAncestor(
    CockpitSnapshotAncestor ancestor,
    CockpitLocator locator,
  ) {
    for (final signal in locator.signals) {
      final matched = switch (signal.kind) {
        CockpitLocatorKind.cockpitId => ancestor.cockpitId == signal.value,
        CockpitLocatorKind.semanticId =>
          _matchesTextSignal(
                ancestor.semanticId,
                signal.value,
                locator.matchMode,
              ) ||
              _matchesTextSignal(
                ancestor.cockpitId,
                signal.value,
                locator.matchMode,
              ),
        CockpitLocatorKind.key =>
          ancestor.keyValue == signal.value ||
              ancestor.cockpitId == signal.value,
        CockpitLocatorKind.text =>
          _matchesTextSignal(
                ancestor.textPreview,
                signal.value,
                locator.matchMode,
              ) ||
              _matchesTextSignal(
                ancestor.tooltip,
                signal.value,
                locator.matchMode,
              ),
        CockpitLocatorKind.tooltip => _matchesTextSignal(
          ancestor.tooltip,
          signal.value,
          locator.matchMode,
        ),
        CockpitLocatorKind.type => _matchesTypeSignal(
          ancestor.typeName,
          signal.value,
        ),
        CockpitLocatorKind.role => cockpitAncestorMatchesRole(
          ancestor.typeName,
          explicitRole: ancestor.role,
          expectedRole: signal.value,
        ),
        CockpitLocatorKind.route => ancestor.routeName == signal.value,
        CockpitLocatorKind.path => _matchesPath(ancestor.path, signal.value),
        CockpitLocatorKind.ref ||
        CockpitLocatorKind.registrationId ||
        CockpitLocatorKind.nativeId ||
        CockpitLocatorKind.testId ||
        CockpitLocatorKind.coordinate ||
        CockpitLocatorKind.visual => false,
      };
      if (!matched) {
        return false;
      }
    }
    return true;
  }

  bool _matchesPath(String? candidate, String expected) {
    final normalizedCandidate = _normalizePath(candidate);
    final normalizedExpected = _normalizePath(expected);
    if (normalizedCandidate == null || normalizedExpected == null) {
      return false;
    }
    return normalizedCandidate == normalizedExpected ||
        normalizedCandidate.endsWith(normalizedExpected) ||
        _isPathSubsequence(
          _pathSegments(normalizedCandidate),
          _pathSegments(normalizedExpected),
        );
  }

  String? _normalizePath(String? value) {
    final segments = _pathSegments(value);
    if (segments.isEmpty) {
      return null;
    }
    return '/${segments.join('/')}';
  }

  int _pathMatchPriorityScore(String? candidate, String expected) {
    final normalizedCandidate = _normalizePath(candidate);
    final normalizedExpected = _normalizePath(expected);
    if (normalizedCandidate == null || normalizedExpected == null) {
      return 0;
    }
    if (normalizedCandidate == normalizedExpected) {
      return 30;
    }
    if (normalizedCandidate.endsWith(normalizedExpected)) {
      return 20;
    }
    if (_isPathSubsequence(
      _pathSegments(normalizedCandidate),
      _pathSegments(normalizedExpected),
    )) {
      return 10;
    }
    return 0;
  }

  Map<String, String> _matchedSignals(CockpitLocator locator) {
    if (locator.signalMap.length <= 1 &&
        locator.ancestor == null &&
        locator.index == null &&
        locator.matchMode == CockpitTextMatchMode.exact) {
      return const <String, String>{};
    }
    return <String, String>{
      ...locator.signalMap,
      if (locator.matchMode != CockpitTextMatchMode.exact)
        'matchMode': locator.matchMode.name,
      if (locator.index != null) 'index': '${locator.index}',
    };
  }

  List<String> _pathSegments(String? value) {
    final normalized = _normalizeText(value);
    if (normalized == null) {
      return const <String>[];
    }

    final canonical = normalized
        .replaceAll(_pathCanonicalSeparators, '/')
        .replaceAll('.', '/');
    return canonical
        .split(_pathSlashRuns)
        .map(_normalizePathSegment)
        .whereType<String>()
        .where((segment) => !_pathNoiseSegments.contains(segment))
        .toList(growable: false);
  }

  String? _normalizePathSegment(String value) {
    final lower = value.trim().toLowerCase();
    if (lower.isEmpty) {
      return null;
    }
    if (_digitsOnlyPattern.hasMatch(lower)) {
      return null;
    }
    final alphanumericOnly = lower.replaceAll(_nonAlphanumericPattern, '');
    return alphanumericOnly.isEmpty ? null : alphanumericOnly;
  }

  bool _isPathSubsequence(
    List<String> candidateSegments,
    List<String> expectedSegments,
  ) {
    if (candidateSegments.isEmpty || expectedSegments.isEmpty) {
      return false;
    }
    var candidateIndex = 0;
    for (final expected in expectedSegments) {
      var found = false;
      while (candidateIndex < candidateSegments.length) {
        if (candidateSegments[candidateIndex] == expected) {
          found = true;
          candidateIndex += 1;
          break;
        }
        candidateIndex += 1;
      }
      if (!found) {
        return false;
      }
    }
    return true;
  }

  static const Set<String> _pathNoiseSegments = <String>{
    'actions',
    'appbaractions',
    'body',
    'child',
    'children',
    'content',
    'destination',
    'destinations',
    'footer',
    'header',
    'items',
    'leading',
    'slivers',
    'subtitle',
    'title',
    'trailing',
  };

  int _textMatchPriorityScore(
    CockpitTarget target,
    String expected,
    CockpitTextMatchMode matchMode,
  ) {
    var bestScore = 0;
    for (final candidate in <(String?, int)>[
      (target.text, 30),
      (target.displayLabel, 20),
      (target.tooltip, 12),
    ]) {
      final score = _textSignalPriorityScore(
        candidate.$1,
        expected,
        matchMode,
        sourceScore: candidate.$2,
      );
      bestScore = bestScore < score ? score : bestScore;
    }
    return bestScore;
  }

  int _textSignalPriorityScore(
    String? candidate,
    String expected,
    CockpitTextMatchMode matchMode, {
    required int sourceScore,
  }) => candidate == null
      ? 0
      : cockpitTextMatchScore(
          candidate,
          expected,
          matchMode,
          sourceScore: sourceScore,
        );
}
