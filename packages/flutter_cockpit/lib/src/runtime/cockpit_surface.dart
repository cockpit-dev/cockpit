import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show Tooltip;
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart';

import '../capture/cockpit_captured_screenshot.dart';
import '../capture/flutter_view_capture.dart';
import '../control/cockpit_command_type.dart';
import '../control/cockpit_locator.dart';
import '../control/cockpit_locator_resolution.dart';
import '../errors/cockpit_command_error.dart';
import '../executor/cockpit_execution_cancellation_token.dart';
import '../extensions/cockpit_app_extension.dart';
import '../extensions/cockpit_extension_registry.dart';
import '../gesture/cockpit_gesture_engine.dart';
import '../control/cockpit_screenshot_request.dart';
import '../gesture/cockpit_gesture_action.dart';
import '../gesture/cockpit_gesture_profile.dart';
import 'cockpit_discovery_engine.dart';
import 'cockpit_discovery_policy.dart';
import 'cockpit_focus_snapshot_builder.dart';
import 'cockpit_locator_scope.dart';
import 'cockpit_rebuild_tracker.dart';
import 'cockpit_reveal_alignment.dart';
import 'cockpit_tap_feedback_overlay.dart';
import 'cockpit_diagnostic_builder.dart';
import 'cockpit_runtime_tree_visibility.dart';
import 'cockpit_scroll_step_result.dart';
import 'cockpit_semantics_bridge.dart';
import 'cockpit_snapshot.dart';
import 'cockpit_snapshot_options.dart';
import 'cockpit_target_meta.dart';
import 'cockpit_target.dart';
import 'cockpit_target_geometry.dart';
import 'cockpit_target_geometry_resolver.dart';
import 'cockpit_target_hit_test_inspector.dart';
import 'cockpit_target_registry.dart';
import 'cockpit_visual_frame_driver.dart';
import 'cockpit_widget_tree_builder.dart';
import 'flutter_cockpit.dart';

// Per-element helpers (text signals, type names, locator paths) run these on
// every visited element during probes and discovery, so the patterns live at
// module level instead of being recompiled per call.
final RegExp _whitespacePattern = RegExp(r'\s+');
final RegExp _nonAlphanumericPattern = RegExp(r'[^a-z0-9]+');
final RegExp _trailingSlugDashes = RegExp(r'-+$');
final RegExp _pathCanonicalSeparators = RegExp(r'[>\[\]():\s]+');
final RegExp _pathSlashRuns = RegExp(r'/+');
final RegExp _digitsOnlyPattern = RegExp(r'^\d+$');

// Depth cap for the layer-tree walk below. Real layer trees stay far under
// this bound; the cap only stops a malformed tree from walking unbounded.
const int _layerTraversalMaxDepth = 64;

/// Whether [root]'s subtree contains a [PlatformViewLayer].
///
/// `RenderRepaintBoundary.toImage` rasterizes only Flutter-drawn layers, so a
/// platform view layer in this tree is the deterministic signal that the
/// captured image silently excludes native content. The walk is a pure
/// traversal of already-built layers: it runs on the UI thread, allocates
/// nothing but sibling links, and never waits for a frame.
bool cockpitLayerTreeHasPlatformView(Layer? root) {
  return _layerTreeHasPlatformView(root, 0);
}

bool _layerTreeHasPlatformView(Layer? layer, int depth) {
  if (layer == null || depth > _layerTraversalMaxDepth) return false;
  if (layer is PlatformViewLayer) return true;
  if (layer is! ContainerLayer) return false;
  var child = layer.firstChild;
  while (child != null) {
    if (_layerTreeHasPlatformView(child, depth + 1)) return true;
    child = child.nextSibling;
  }
  return false;
}

final class CockpitSurface extends StatefulWidget {
  const CockpitSurface({
    required this.routeName,
    required this.child,
    super.key,
    this.registry,
    this.gestureDelay,
    this.discoveryPolicy = const CockpitDiscoveryPolicy(),
    this.rebuildTracker,
    this.tapFeedbackController,
    this.extensionRegistry,
  });

  final String routeName;
  final Widget child;
  final CockpitTargetRegistry? registry;
  final CockpitGestureDelay? gestureDelay;
  final CockpitDiscoveryPolicy discoveryPolicy;
  final CockpitRebuildTracker? rebuildTracker;
  final CockpitTapFeedbackController? tapFeedbackController;
  final CockpitExtensionRegistry? extensionRegistry;

  static CockpitSurfaceState of(BuildContext context) {
    final state = maybeOf(context);
    if (state == null) {
      throw StateError('No CockpitSurface found in the current BuildContext.');
    }
    return state;
  }

  static CockpitSurfaceState? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<_CockpitSurfaceScope>()
        ?.state;
  }

  @override
  State<CockpitSurface> createState() => CockpitSurfaceState();
}

final class CockpitSurfaceState extends State<CockpitSurface> {
  final GlobalKey _boundaryKey = GlobalKey(
    debugLabel: 'CockpitSurfaceBoundary',
  );

  /// Repaint boundary wrapping the rendered application subtree.
  GlobalKey get repaintBoundaryKey => _boundaryKey;
  final FlutterViewCapture _capture = const FlutterViewCapture();
  final CockpitDiagnosticBuilder _diagnosticBuilder =
      const CockpitDiagnosticBuilder();
  final CockpitWidgetTreeBuilder _widgetTreeBuilder =
      const CockpitWidgetTreeBuilder();
  SemanticsHandle? _semanticsHandle;
  late CockpitDiscoveryEngine _discoveryEngine = CockpitDiscoveryEngine(
    policy: widget.discoveryPolicy,
  );
  late final CockpitGestureEngine _gestureEngine = CockpitGestureEngine(
    viewportGeometryProvider: _viewportGeometry,
  );
  late final CockpitTargetRegistry _registry =
      widget.registry ?? CockpitTargetRegistry(routeName: widget.routeName);
  Element? _scrollDiscoveryRoot;
  CockpitLocator? _scrollDiscoveryLocator;
  List<_CockpitScrollableCandidate> _scrollDiscoveryCandidates =
      const <_CockpitScrollableCandidate>[];
  bool _scrollDiscoveryTargetWasMounted = false;

  CockpitTargetRegistry get registry => _registry;

  CockpitSemanticActionHandler? resolveDismissAction() {
    const intent = DismissIntent();

    CockpitSemanticActionHandler? resolveFrom(BuildContext? context) {
      if (context is! Element || !context.mounted) return null;
      final action = Actions.maybeFind<Intent>(context, intent: intent);
      if (action == null || !_isDismissActionEnabled(action, context, intent)) {
        return null;
      }
      return () {
        if (!context.mounted) return;
        final current = Actions.maybeFind<Intent>(context, intent: intent);
        if (current == null ||
            !_isDismissActionEnabled(current, context, intent)) {
          return;
        }
        Actions.of(context).invokeAction(current, intent, context);
      };
    }

    final focused = resolveFrom(FocusManager.instance.primaryFocus?.context);
    if (focused != null) return focused;

    final rootContext = _boundaryKey.currentContext;
    if (rootContext is! Element) return null;
    CockpitSemanticActionHandler? resolved;

    void visit(Element element) {
      if (resolved != null || !element.mounted) return;
      final children = <Element>[];
      element.visitChildElements(children.add);
      for (final child in children.reversed) {
        visit(child);
        if (resolved != null) return;
      }
      resolved = resolveFrom(element);
    }

    visit(rootContext);
    return resolved;
  }

  bool _isDismissActionEnabled(
    Action<Intent> action,
    BuildContext context,
    DismissIntent intent,
  ) {
    return switch (action) {
      final ContextAction<Intent> contextAction => contextAction.isEnabled(
        intent,
        context,
      ),
      _ => action.isEnabled(intent),
    };
  }

  CockpitTargetResolutionResult probeVisibleLocator(
    CockpitLocator locator, {
    CockpitCommandType? requiredCommand,
  }) {
    final rootContext = _boundaryKey.currentContext;
    if (rootContext is! Element) {
      return CockpitTargetResolutionResult.failure(
        error: CockpitCommandError.targetNotFound(
          message: 'The Flutter surface is not mounted.',
        ),
      );
    }
    var needsNativeDiscoveryFallback = false;
    CockpitTargetResolutionResult? lastFailure;
    for (final candidate in _flatten(locator)) {
      final hasRole = _hasRoleSignal(candidate);
      final hasTextAncestor = _hasTextAncestor(candidate.ancestor);
      if (candidate.index != null || hasRole) {
        final resolved = _registry.resolve(
          candidate,
          requiredCommand: requiredCommand,
        );
        if (resolved.isSuccess || resolved.matches.isNotEmpty) {
          return resolved;
        }
        if (hasTextAncestor) {
          final scoped = _resolveWithTextAncestor(
            candidate,
            requiredCommand: requiredCommand,
          );
          if (scoped != null) {
            if (scoped.isSuccess || scoped.matches.isNotEmpty) {
              return scoped;
            }
            lastFailure = scoped;
            continue;
          }
        }
        lastFailure = resolved;
        if (!hasRole) {
          return resolved;
        }
        continue;
      }
      if (requiredCommand != null && _registry.registeredTargets.isNotEmpty) {
        final registryResolution = _registry.resolveRegistered(
          candidate,
          requiredCommand: requiredCommand,
        );
        final resolvedTargetSupportsCommand =
            registryResolution.target?.supportedCommands.contains(
              requiredCommand,
            ) ==
            true;
        final hasCommandMatches = registryResolution.matches.any(
          (target) => target.supportedCommands.contains(requiredCommand),
        );
        if (resolvedTargetSupportsCommand || hasCommandMatches) {
          return registryResolution;
        }
      }
      final probe = _probeForLocator(
        rootContext,
        candidate,
        visibleOnly: true,
        fallbackLocator: _stableTextKeyFallback(candidate),
      );
      if (probe.ambiguous) {
        if (requiredCommand != null &&
            !_allowsExplicitGestureFallback(candidate, requiredCommand)) {
          return _registry.resolve(locator, requiredCommand: requiredCommand);
        }
        return CockpitTargetResolutionResult.failure(
          error: CockpitCommandError.ambiguousTarget(
            message: 'Multiple visible Flutter elements matched the locator.',
            details: <String, Object?>{
              'matchedKind': candidate.kind.name,
              'matchedValue': candidate.value,
              'candidateCount': probe.matchCount,
            },
          ),
        );
      }
      final element = probe.element;
      if (element != null) {
        final targetResolution = _probeTargetForElement(
          element,
          rootContext: rootContext,
          requiredCommand: requiredCommand,
          allowGestureFallback: _allowsExplicitGestureFallback(
            candidate,
            requiredCommand,
          ),
        );
        if (!targetResolution.isSuccess) {
          return targetResolution;
        }
        return CockpitTargetResolutionResult.success(
          target: targetResolution.target!,
          locatorResolution: CockpitLocatorResolution(
            matchedKind: candidate.kind,
            matchedValue: candidate.value,
            matchedSignals: _matchedLocatorSignals(candidate),
          ),
          matches: targetResolution.matches,
        );
      }
      if (!_canFastFailDirectElementProbe(candidate, requiredCommand)) {
        needsNativeDiscoveryFallback = true;
      }
    }
    if (!needsNativeDiscoveryFallback) {
      return lastFailure ??
          CockpitTargetResolutionResult.failure(
            error: CockpitCommandError.targetNotFound(
              message: 'No visible target matched the requested locator chain.',
              details: <String, Object?>{'requestedLocator': locator.toJson()},
            ),
          );
    }
    final resolved = _registry.resolve(
      locator,
      requiredCommand: requiredCommand,
    );
    if (resolved.isSuccess || resolved.matches.isNotEmpty) {
      return resolved;
    }
    for (final candidate in _flatten(locator)) {
      if (!_hasTextAncestor(candidate.ancestor)) continue;
      final scoped = _resolveWithTextAncestor(
        candidate,
        requiredCommand: requiredCommand,
      );
      if (scoped != null && (scoped.isSuccess || scoped.matches.isNotEmpty)) {
        return scoped;
      }
      if (scoped != null) {
        lastFailure = scoped;
      }
    }
    return lastFailure ?? resolved;
  }

  bool _hasRoleSignal(CockpitLocator? locator) {
    var current = locator;
    while (current != null) {
      if (current.role != null) return true;
      current = current.ancestor;
    }
    return false;
  }

  bool _hasTextAncestor(CockpitLocator? ancestor) {
    var current = ancestor;
    while (current != null) {
      if (current.text != null) return true;
      current = current.ancestor;
    }
    return false;
  }

  CockpitTargetResolutionResult? _resolveWithTextAncestor(
    CockpitLocator locator, {
    CockpitCommandType? requiredCommand,
  }) {
    final ancestorLocator = locator.ancestor;
    if (ancestorLocator == null) return null;
    final baseLocator = CockpitLocator(
      ref: locator.ref,
      cockpitId: locator.cockpitId,
      semanticId: locator.semanticId,
      key: locator.key,
      text: locator.text,
      tooltip: locator.tooltip,
      type: locator.type,
      role: locator.role,
      route: locator.route,
      registrationId: locator.registrationId,
      path: locator.path,
      matchMode: locator.matchMode,
    );
    if (!baseLocator.hasSignals) return null;

    var baseMatches = _registry.matchingVisibleTargets(baseLocator);
    if (requiredCommand != null) {
      final commandMatches = baseMatches
          .where((target) => target.supportedCommands.contains(requiredCommand))
          .toList(growable: false);
      if (commandMatches.isNotEmpty) {
        baseMatches = commandMatches;
      }
    }
    if (baseMatches.isEmpty) return null;

    final scored = <({CockpitTarget target, int depth})>[];
    for (final target in baseMatches) {
      final element = target.diagnosticNodeProvider?.call();
      if (element is! Element || !element.mounted) continue;
      final depth = _textAncestorMatchDepth(element, ancestorLocator);
      if (depth != null) {
        scored.add((target: target, depth: depth));
      }
    }
    if (scored.isEmpty) return null;

    if (locator.index case final requestedIndex?) {
      final orderedTargets = scored
          .map((entry) => entry.target)
          .toList(growable: false);
      if (requestedIndex >= orderedTargets.length) {
        return CockpitTargetResolutionResult.failure(
          error: CockpitCommandError.targetNotFound(
            message: 'No matched target exists at the requested locator index.',
            details: <String, Object?>{
              'requestedLocator': locator.toJson(),
              'matchedCount': orderedTargets.length,
              'requestedIndex': requestedIndex,
            },
          ),
          matches: orderedTargets,
        );
      }
      return CockpitTargetResolutionResult.success(
        target: orderedTargets[requestedIndex],
        locatorResolution: CockpitLocatorResolution(
          matchedKind: locator.kind,
          matchedValue: locator.value,
          matchedSignals: _matchedLocatorSignals(locator),
        ),
        matches: orderedTargets,
      );
    }

    scored.sort((left, right) => left.depth.compareTo(right.depth));
    final minDepth = scored.first.depth;
    final closest = scored
        .takeWhile((entry) => entry.depth == minDepth)
        .map((entry) => entry.target)
        .toList(growable: false);
    if (closest.length == 1) {
      return CockpitTargetResolutionResult.success(
        target: closest.single,
        locatorResolution: CockpitLocatorResolution(
          matchedKind: locator.kind,
          matchedValue: locator.value,
          matchedSignals: _matchedLocatorSignals(locator),
        ),
        matches: closest,
      );
    }
    return CockpitTargetResolutionResult.failure(
      error: CockpitCommandError.ambiguousTarget(
        message: 'Multiple targets matched ${locator.kind.name}.',
        details: <String, Object?>{
          'matchedKind': locator.kind.name,
          'matchedValue': locator.value,
          'candidateCount': closest.length,
        },
      ),
      matches: closest,
    );
  }

  int? _textAncestorMatchDepth(Element start, CockpitLocator ancestorLocator) {
    final signals = ancestorLocator.signals.toList(growable: false);
    int? result;
    var depth = 0;
    start.visitAncestorElements((ancestor) {
      depth += 1;
      final matches = _ancestorMatchesWithDescendantText(
        ancestor,
        signals,
        ancestorLocator.matchMode,
      );
      if (matches) {
        final nested = ancestorLocator.ancestor;
        if (nested == null) {
          result = depth;
          return false;
        }
        final nestedDepth = _textAncestorMatchDepth(ancestor, nested);
        if (nestedDepth != null) {
          result = depth + nestedDepth;
          return false;
        }
      }
      return !_isAncestorScopeBoundary(ancestor.widget);
    });
    return result;
  }

  bool _ancestorMatchesWithDescendantText(
    Element ancestor,
    List<CockpitLocatorSignal> signals,
    CockpitTextMatchMode matchMode,
  ) {
    final path = signals.any((signal) => signal.kind == CockpitLocatorKind.path)
        ? _locatorPathForElement(ancestor)
        : null;
    for (final signal in signals) {
      final matched = switch (signal.kind) {
        CockpitLocatorKind.text =>
          _matchesTextSignal(
                _textPreviewForAncestor(ancestor),
                signal.value,
                matchMode,
              ) ||
              _matchesTextSignal(
                _ownTooltipForElement(ancestor.widget),
                signal.value,
                matchMode,
              ) ||
              _elementSubtreeMatchesText(ancestor, signal.value, matchMode),
        _ => _matchesElementSignal(
          ancestor,
          signal.kind,
          signal.value,
          matchMode,
          path,
        ),
      };
      if (!matched) return false;
    }
    return true;
  }

  bool _elementSubtreeMatchesText(
    Element root,
    String expected,
    CockpitTextMatchMode matchMode,
  ) {
    const maxVisited = 256;
    var visited = 0;
    var matched = false;
    void visit(Element element) {
      if (matched ||
          visited >= maxVisited ||
          !element.mounted ||
          cockpitHidesRuntimeSubtree(element) ||
          widget.discoveryPolicy.ignoresSubtree(element)) {
        return;
      }
      visited += 1;
      if (_matchesTextSignal(
            _textPreviewForAncestor(element),
            expected,
            matchMode,
          ) ||
          _matchesMetaText(element.widget, expected, matchMode) ||
          _matchesTextSignal(
            _ownTooltipForElement(element.widget),
            expected,
            matchMode,
          )) {
        matched = true;
        return;
      }
      element.visitChildElements(visit);
    }

    visit(root);
    return matched;
  }

  String? _ownTooltipForElement(Widget widget) {
    if (widget is Tooltip) {
      return _normalizeText(widget.message);
    }
    if (widget is Semantics) {
      return _normalizeText(widget.properties.tooltip);
    }
    if (widget is CockpitTargetMeta) {
      return _normalizeText(widget.hint);
    }
    return null;
  }

  bool _matchesMetaText(
    Widget widget,
    String expected,
    CockpitTextMatchMode matchMode,
  ) {
    if (widget is! CockpitTargetMeta) {
      return false;
    }
    return <String?>[
      widget.label,
      widget.value?.toString(),
      widget.hint,
      widget.id,
    ].any((value) => _matchesTextSignal(value, expected, matchMode));
  }

  bool _isAncestorScopeBoundary(Widget widget) =>
      widget is Navigator ||
      widget is Overlay ||
      widget is WidgetsApp ||
      widget is CockpitSurface ||
      widget is Scrollable ||
      widget is ListView ||
      widget is GridView ||
      widget is CustomScrollView ||
      widget is PageView;

  bool _canFastFailDirectElementProbe(
    CockpitLocator locator,
    CockpitCommandType? requiredCommand,
  ) {
    if (widget.extensionRegistry?.widgetAdapters.isNotEmpty == true) {
      return false;
    }
    if (requiredCommand != null ||
        locator.text == null ||
        locator.signalMap.length != 1 ||
        locator.matchMode != CockpitTextMatchMode.exact ||
        locator.ancestor != null ||
        locator.index != null) {
      return false;
    }
    final routeName = _registry.routeName;
    return !_registry.registeredTargets.any((target) {
      if (!target.isVisible ||
          (routeName != null &&
              routeName.isNotEmpty &&
              target.routeName != routeName)) {
        return false;
      }
      return <String?>[
        target.text,
        ...target.textParts,
        target.displayLabel,
        target.tooltip,
      ].any(
        (value) => _matchesTextSignal(
          value,
          locator.value,
          CockpitTextMatchMode.exact,
        ),
      );
    });
  }

  @override
  void initState() {
    super.initState();
    _semanticsHandle = SemanticsBinding.instance.ensureSemantics();
    _registry.discoveredTargetsProvider = _discoverNativeTargets;
    _registry.discoveredTargetsReadinessProbe = _hasDiscoveredNativeTarget;
  }

  @override
  void didUpdateWidget(covariant CockpitSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    _registry.routeName = widget.routeName;
    if (oldWidget.routeName != widget.routeName ||
        oldWidget.discoveryPolicy != widget.discoveryPolicy) {
      _clearScrollDiscoveryCache();
    }
    if (oldWidget.discoveryPolicy != widget.discoveryPolicy) {
      _discoveryEngine = CockpitDiscoveryEngine(policy: widget.discoveryPolicy);
    }
  }

  @override
  void dispose() {
    _registry.discoveredTargetsProvider = null;
    _registry.discoveredTargetsReadinessProbe = null;
    _semanticsHandle?.dispose();
    super.dispose();
  }

  CockpitSnapshot snapshot({
    CockpitSnapshotOptions options = const CockpitSnapshotOptions(),
  }) {
    var visibleTargets = options.maxTargets == 0 && options.query == null
        ? const <CockpitTarget>[]
        : _registry.visibleTargets;
    var diagnosticOptions = options;
    final query = options.query?.trim();
    if (query != null && query.isNotEmpty) {
      visibleTargets = _mountedTargetsForQuery(query);
      diagnosticOptions = options.copyWith(clearQuery: true);
    } else if (visibleTargets.isNotEmpty &&
        options.profile != CockpitSnapshotProfile.live) {
      // Orientation snapshots answer "what can I address here", so they see
      // the whole mounted surface: viewport-clipped rows and overlay-covered
      // routes included. Live snapshots stay visible-only for cheap action
      // results, and action resolution keeps using the registry's targets.
      visibleTargets = _mountedSurfaceTargets();
    }
    var snapshot = _diagnosticBuilder
        .build(
          routeName: _registry.routeName,
          visibleTargets: visibleTargets,
          options: diagnosticOptions,
        )
        .snapshot;
    final treeOptions = options.tree;
    final rootContext = _boundaryKey.currentContext;
    if (treeOptions != null && rootContext is Element) {
      final treeRoot = treeOptions.under == null
          ? rootContext
          : _resolveTreeScopeElement(rootContext, treeOptions.under!);
      snapshot = snapshot.copyWith(
        tree: _widgetTreeBuilder.build(
          root: treeRoot,
          route: _registry.routeName,
          targets: visibleTargets,
          options: treeOptions,
        ),
      );
    }
    if (!options.includeRebuildActivity || widget.rebuildTracker == null) {
      return snapshot.copyWith(focus: cockpitBuildFocusSnapshot());
    }
    return snapshot.copyWith(
      focus: cockpitBuildFocusSnapshot(),
      rebuild: widget.rebuildTracker!.snapshot(
        maxEntries: options.maxRebuildEntries,
      ),
    );
  }

  Element _resolveTreeScopeElement(Element root, CockpitLocator locator) {
    for (final candidate in _flatten(locator)) {
      final probe = _probeForLocator(root, candidate);
      if (probe.ambiguous) {
        throw StateError(
          'Widget tree scope matched multiple mounted elements for '
          '${candidate.kind.name} "${candidate.value}". '
          'Strengthen --under with a real ancestor, key, type, or index.',
        );
      }
      final element = probe.element;
      if (element != null) return element;
    }

    // Registered targets can represent custom widgets that do not expose a
    // directly discoverable element signal. Reuse their diagnostic provider,
    // but still require the resolved element to be inside this surface.
    final resolution = _registry.resolve(locator);
    final element = resolution.target?.diagnosticNodeProvider?.call();
    if (resolution.isSuccess && element is Element && element.mounted) {
      var inside = identical(element, root);
      if (!inside) {
        element.visitAncestorElements((ancestor) {
          if (identical(ancestor, root)) {
            inside = true;
            return false;
          }
          return true;
        });
      }
      if (inside) return element;
    }

    final detail = resolution.error?.message;
    throw StateError(
      'Widget tree scope did not match one mounted element'
      '${detail == null ? '.' : ': $detail'}',
    );
  }

  /// Whether the surface's current layer tree contains a platform view.
  ///
  /// This is the deterministic signal that hybrid composition is active and
  /// that a `toImage` capture of the surface boundary would silently drop the
  /// native view content. See [cockpitLayerTreeHasPlatformView].
  bool hasPlatformViewLayers() {
    final renderObject = _boundaryKey.currentContext?.findRenderObject();
    if (renderObject is! RenderRepaintBoundary) return false;
    // `layer` is @protected, but reading a repaint boundary's compositing
    // layer is the only production path to its layer tree; `debugLayer`
    // returns null outside debug builds. The read is side-effect free.
    // ignore: invalid_use_of_protected_member
    return cockpitLayerTreeHasPlatformView(renderObject.layer);
  }

  Future<CockpitCapturedScreenshot> captureScreenshot(
    CockpitScreenshotRequest request, {
    double pixelRatio = 1.0,
  }) async {
    Rect? cropRect;
    final cropLocator = request.cropLocator;
    if (cropLocator != null) {
      final resolution = _registry.resolve(cropLocator);
      final geometry = resolution.target == null
          ? null
          : CockpitTargetGeometryResolver.maybeFromTarget(resolution.target!);
      final viewport = _viewportGeometry();
      if (!resolution.isSuccess || geometry == null || viewport == null) {
        throw StateError('Screenshot crop locator has no visible geometry.');
      }
      final target = Rect.fromLTWH(
        geometry.left,
        geometry.top,
        geometry.width,
        geometry.height,
      );
      final viewportRect = Rect.fromLTWH(
        viewport.left,
        viewport.top,
        viewport.width,
        viewport.height,
      );
      final visible = target.intersect(viewportRect);
      if (visible.isEmpty) {
        throw StateError(
          'Screenshot crop locator is outside the Flutter view.',
        );
      }
      cropRect = visible.shift(Offset(-viewport.left, -viewport.top));
    }
    final screenshot = await _capture.capture(
      repaintBoundaryKey: _boundaryKey,
      request: request,
      pixelRatio: pixelRatio,
      cropRect: cropRect,
      platformViewExcluded: hasPlatformViewLayers(),
    );
    if (!request.includeSnapshot) return screenshot;

    final attachedSnapshot = snapshot(
      options: request.snapshotOptions ?? const CockpitSnapshotOptions.live(),
    );
    final degradationReason = screenshot.degradationReason;
    return CockpitCapturedScreenshot(
      artifact: screenshot.artifact,
      bytes: screenshot.bytes,
      snapshot: degradationReason == null
          ? attachedSnapshot
          : attachedSnapshot.copyWith(degradationReason: degradationReason),
      degradationReason: degradationReason,
    );
  }

  Future<void> performGesture(
    CockpitGestureAction action, {
    CockpitGestureDelay? delay,
    CockpitExecutionCancellationToken? cancellationToken,
  }) {
    widget.tapFeedbackController?.record(action);
    return _gestureEngine.perform(
      action,
      delay: delay ?? widget.gestureDelay,
      cancellationToken: cancellationToken,
    );
  }

  Future<bool> ensureLocatorVisible(
    CockpitLocator locator, {
    Duration duration = const Duration(milliseconds: 220),
    CockpitRevealAlignment alignment = CockpitRevealAlignment.nearest,
    double padding = 0,
    double offset = 0,
  }) async {
    final rootContext = _boundaryKey.currentContext;
    if (rootContext is! Element) {
      return false;
    }

    final resolution = _registry.resolve(locator);
    final resolvedNode = resolution.target?.diagnosticNodeProvider?.call();
    final match = switch (resolvedNode) {
      final Element element when resolution.isSuccess && element.mounted =>
        element,
      _ => _findMountedElementForLocator(rootContext, locator),
    };
    if (match == null) {
      return false;
    }
    final revealTarget = _revealElementForLocator(match);

    // Search steps preserve their requested pacing. Final placement is an
    // atomic jump so nested scrollables cannot leave Cockpit waiting on
    // competing animation futures after the target is already located. When
    // the caller opted into a non-zero reveal duration, apply that to the
    // final placement adjustment below; the first ensureVisible still jumps
    // so the initial traversal stays deterministic.
    const traversalDuration = Duration.zero;
    final revealRequest = _resolveRevealRequest(
      revealTarget,
      alignment: alignment,
      padding: padding,
    );
    if (revealRequest != null) {
      try {
        await Scrollable.ensureVisible(
          revealTarget,
          alignment: revealRequest.alignment,
          duration: traversalDuration,
          alignmentPolicy: revealRequest.alignmentPolicy,
        );
      } on Object catch (error, stackTrace) {
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: error,
            stack: stackTrace,
            library: 'flutter_cockpit',
            context: ErrorDescription('while revealing a Cockpit target'),
          ),
        );
      }
      await _settleAtomicRevealFrame();
    }
    await _applyRevealAdjustment(
      revealTarget,
      alignment: alignment,
      padding: padding,
      offset: offset,
      // The final placement stays atomic: `scrollUntilVisible` calls this
      // from inside a scroll-search loop, and a detached `animateTo` keeps
      // the position mid-flight while the next iteration's `jumpTo` or
      // re-resolution runs, which breaks the loop's progress detection.
      // The atomic jump is what keeps nested scrollables deterministic;
      // visual continuity is a deliberate trade-off here.
      duration: Duration.zero,
    );
    await _settleAtomicRevealFrame();
    return _locatorIsVisible(locator);
  }

  Element _revealElementForLocator(Element match) {
    // A field label can remain visible while the editable control is covered
    // by the keyboard or clipped at the viewport edge. Reveal the owning
    // field so the subsequent action-resolution pass can see its real input
    // target instead of stopping on a passive label Text element.
    Element? editableAncestor;
    match.visitAncestorElements((ancestor) {
      final typeName = ancestor.widget.runtimeType.toString();
      if (ancestor.widget is EditableText ||
          typeName == 'TextField' ||
          typeName == 'TextFormField' ||
          typeName == 'CupertinoTextField' ||
          typeName == 'CupertinoSearchTextField') {
        editableAncestor = ancestor;
        return false;
      }
      return true;
    });
    return editableAncestor ?? match;
  }

  Future<void> _settleAtomicRevealFrame() async {
    await Future<void>.microtask(() {});
    final binding = WidgetsBinding.instance;
    if (_isTestBinding(binding)) {
      return;
    }
    var producedFrame = false;
    final platform = kIsWeb ? 'web' : defaultTargetPlatform.name;
    if (cockpitSupportsSyntheticVisualFrames(platform)) {
      // The visual-frame flight is shared process-wide and joined without a
      // bound of its own, so a flight armed by unrelated op traffic can park
      // this settle on a frame an engine that stopped delivering vsync will
      // never produce. The settle must cut itself loose instead of holding
      // the surface op on that flight.
      try {
        producedFrame = await ensureCockpitVisualFrame(
          platform: platform,
          force: true,
          budget: const Duration(milliseconds: 250),
          stallTimeout: const Duration(milliseconds: 250),
        ).timeout(const Duration(milliseconds: 750));
      } on TimeoutException {
        // Callers revalidate geometry from the live tree; a wedged frame
        // pipeline must not turn one deterministic settle into an unbounded
        // wait.
      }
    }
    if (producedFrame) {
      return;
    }
    // `endOfFrame` only schedules a frame itself while armed from an idle
    // phase, so the wait is always armed with an explicit frame request and
    // stays bounded for engines that never deliver one.
    if (!binding.hasScheduledFrame &&
        binding.schedulerPhase == SchedulerPhase.idle) {
      binding.scheduleFrame();
    }
    if (!binding.hasScheduledFrame) return;
    try {
      await binding.endOfFrame.timeout(const Duration(milliseconds: 250));
    } on TimeoutException {
      // Geometry is revalidated below; a continuously animated application
      // must not turn one deterministic reveal into an unbounded wait.
    }
  }

  bool _scrollExtentExpanded(
    CockpitScrollStepResult result,
    ScrollPosition position, {
    required bool reverse,
  }) {
    const tolerance = 0.5;
    if (reverse) {
      final previousMin = result.minScrollExtent;
      return previousMin != null &&
          position.minScrollExtent < previousMin - tolerance;
    }
    final previousMax = result.maxScrollExtent;
    return previousMax != null &&
        position.maxScrollExtent > previousMax + tolerance;
  }

  CockpitScrollStepResult _mergeExpandedScrollStep(
    CockpitScrollStepResult initial,
    CockpitScrollStepResult expanded,
  ) {
    return CockpitScrollStepResult(
      didScroll: initial.didScroll || expanded.didScroll,
      strategy: expanded.didScroll
          ? '${expanded.strategy}_extentRefresh'
          : initial.strategy,
      scrollableKey: expanded.scrollableKey ?? initial.scrollableKey,
      scrollablePath: expanded.scrollablePath ?? initial.scrollablePath,
      scrollableTypeName:
          expanded.scrollableTypeName ?? initial.scrollableTypeName,
      pixelsBefore: initial.pixelsBefore ?? expanded.pixelsBefore,
      pixelsAfter: expanded.pixelsAfter ?? initial.pixelsAfter,
      nextPixels: expanded.nextPixels ?? initial.nextPixels,
      minScrollExtent: expanded.minScrollExtent ?? initial.minScrollExtent,
      maxScrollExtent: expanded.maxScrollExtent ?? initial.maxScrollExtent,
      viewportDimension:
          expanded.viewportDimension ?? initial.viewportDimension,
      acceptsUserOffset:
          expanded.acceptsUserOffset ?? initial.acceptsUserOffset,
      allowsProgrammaticScroll:
          expanded.allowsProgrammaticScroll ?? initial.allowsProgrammaticScroll,
      hadGestureTarget: initial.hadGestureTarget || expanded.hadGestureTarget,
      hadSemanticAction:
          initial.hadSemanticAction || expanded.hadSemanticAction,
      matchedRegistryTarget:
          initial.matchedRegistryTarget || expanded.matchedRegistryTarget,
    );
  }

  CockpitScrollStepResult _refreshScrollExtents(
    CockpitScrollStepResult result,
    ScrollPosition position,
  ) {
    return CockpitScrollStepResult(
      didScroll: result.didScroll,
      strategy: result.strategy,
      scrollableKey: result.scrollableKey,
      scrollablePath: result.scrollablePath,
      scrollableTypeName: result.scrollableTypeName,
      scrollableCandidateIndex: result.scrollableCandidateIndex,
      scrollableCandidateCount: result.scrollableCandidateCount,
      pixelsBefore: result.pixelsBefore,
      pixelsAfter: position.pixels,
      nextPixels: result.nextPixels,
      minScrollExtent: position.minScrollExtent,
      maxScrollExtent: position.maxScrollExtent,
      viewportDimension: position.viewportDimension,
      acceptsUserOffset: result.acceptsUserOffset,
      allowsProgrammaticScroll: result.allowsProgrammaticScroll,
      hadGestureTarget: result.hadGestureTarget,
      hadSemanticAction: result.hadSemanticAction,
      matchedRegistryTarget: result.matchedRegistryTarget,
      targetVisibilityObserved: result.targetVisibilityObserved,
      targetMounted: result.targetMounted,
      targetVisible: result.targetVisible,
    );
  }

  List<CockpitTarget> _discoverNativeTargets({
    bool includeClippedTargets = false,
    bool includeCoveredRoutes = false,
  }) {
    final rootContext = _boundaryKey.currentContext;
    if (rootContext == null) {
      return const <CockpitTarget>[];
    }

    final adapters =
        widget.extensionRegistry?.widgetAdapters ??
        const <CockpitWidgetAdapter>[];
    final adapterContext = adapters.isEmpty
        ? null
        : CockpitWidgetAdapterContext(
            events: widget.extensionRegistry!.events,
            routeName: _registry.routeName,
          );
    final discovered = _discoveryEngine.discover(
      rootContext: rootContext,
      routeName: _registry.routeName,
      explicitTargets: _registry.registeredTargets,
      includeClippedTargets: includeClippedTargets,
      includeCoveredRoutes: includeCoveredRoutes,
      widgetAdapters: adapters,
      widgetAdapterContext: adapterContext,
    );
    _syncRouteFromDiscoveredTargets(discovered);
    if (discovered.isNotEmpty ||
        _registry.routeName == null ||
        _registry.registeredTargets.any(
          (target) =>
              target.isVisible && target.routeName == _registry.routeName,
        )) {
      return discovered;
    }

    final fallbackDiscovered = _discoveryEngine.discover(
      rootContext: rootContext,
      routeName: _registry.routeName,
      explicitTargets: _registry.registeredTargets,
      allowInactiveRouteFallback: true,
      includeClippedTargets: includeClippedTargets,
      includeCoveredRoutes: includeCoveredRoutes,
      widgetAdapters: adapters,
      widgetAdapterContext: adapterContext,
    );
    _syncRouteFromDiscoveredTargets(fallbackDiscovered);
    return fallbackDiscovered;
  }

  List<CockpitTarget> _mountedTargetsForQuery(String query) {
    final discovered = _discoverNativeTargets(includeClippedTargets: true);
    final mountedRegistry = CockpitTargetRegistry(
      routeName: _registry.routeName,
    )..discoveredTargetsProvider = () => discovered;
    for (final target in _registry.registeredTargets) {
      mountedRegistry.register(target);
    }
    final mountedTargets = mountedRegistry.allTargets;
    if (CockpitSelector.isExplicit(query)) {
      try {
        final matches = mountedRegistry.matchingTargets(
          CockpitSelector.parse(query),
          includeHidden: true,
        );
        return matches.isEmpty ? const <CockpitTarget>[] : matches;
      } on FormatException catch (error) {
        throw CockpitInvalidSelector(
          'Invalid selector "$query": ${error.message}',
          details: <String, Object?>{'query': query},
        );
      }
    }
    final normalized = query.toLowerCase();
    final matches = mountedTargets
        .where((target) => _targetMatchesQuery(target, normalized))
        .toList(growable: false);
    return matches.isEmpty ? const <CockpitTarget>[] : matches;
  }

  /// Every mounted target for orientation snapshots, including rows clipped
  /// out of the current viewport and routes covered by overlays.
  ///
  /// Offscreen targets stay reachable through `dev scroll` and covered rows
  /// explain the page behind a dialog, so the surface view deliberately sees
  /// more than the hittable set action resolution uses.
  List<CockpitTarget> _mountedSurfaceTargets() {
    final discovered = _discoverNativeTargets(
      includeClippedTargets: true,
      includeCoveredRoutes: true,
    );
    final mountedRegistry = CockpitTargetRegistry(
      routeName: _registry.routeName,
    )..discoveredTargetsProvider = () => discovered;
    for (final target in _registry.registeredTargets) {
      mountedRegistry.register(target);
    }
    return mountedRegistry.allTargets;
  }

  bool _targetMatchesQuery(CockpitTarget target, String query) => <String?>[
    target.cockpitId,
    target.semanticId,
    target.keyValue,
    target.text,
    ...target.textParts,
    target.tooltip,
    target.typeName,
    target.routeName,
    target.path,
  ].any((value) => value?.toLowerCase().contains(query) ?? false);

  void _syncRouteFromDiscoveredTargets(List<CockpitTarget> targets) {
    if (targets.isEmpty) {
      return;
    }
    final routeCounts = <String, int>{};
    for (final target in targets) {
      // Overlay-covered routes never own the current route: a covered page
      // often carries more targets than the overlay above it, so counting
      // it would rewrite the route back to the page below.
      if (target.coveredByOverlay) {
        continue;
      }
      final routeName = target.routeName.trim();
      if (routeName.isEmpty || routeName == '/') {
        continue;
      }
      routeCounts[routeName] = (routeCounts[routeName] ?? 0) + 1;
    }
    if (routeCounts.isEmpty) {
      return;
    }
    var routeName = routeCounts.keys.first;
    var routeCount = routeCounts[routeName]!;
    for (final entry in routeCounts.entries.skip(1)) {
      if (entry.value > routeCount) {
        routeName = entry.key;
        routeCount = entry.value;
      }
    }
    FlutterCockpit.binding.setDiscoveredRouteName(routeName);
  }

  bool _hasDiscoveredNativeTarget({
    bool allowRouteFallback = true,
    String? routeName,
  }) {
    final rootContext = _boundaryKey.currentContext;
    if (rootContext == null) {
      return false;
    }
    final adapters =
        widget.extensionRegistry?.widgetAdapters ??
        const <CockpitWidgetAdapter>[];
    return _discoveryEngine.hasDiscoverableTarget(
      rootContext: rootContext,
      routeName: routeName ?? _registry.routeName,
      explicitTargets: _registry.registeredTargets,
      allowInactiveRouteFallback: allowRouteFallback,
      widgetAdapters: adapters,
      widgetAdapterContext: adapters.isEmpty
          ? null
          : CockpitWidgetAdapterContext(
              events: widget.extensionRegistry!.events,
              routeName: routeName ?? _registry.routeName,
            ),
    );
  }

  CockpitTargetGeometry? _viewportGeometry() {
    final rootContext = _boundaryKey.currentContext;
    if (rootContext is! Element) {
      return null;
    }
    return CockpitTargetGeometryResolver.maybeFromViewport(rootContext);
  }

  Future<CockpitScrollStepResult> scrollByViewport({
    bool reverse = false,
    double viewportFraction = 0.8,
    String? scrollableKey,
    CockpitLocator? targetLocator,
    CockpitLocator? scrollableLocator,
    Duration duration = const Duration(milliseconds: 220),
    CockpitGestureProfile gestureProfile = CockpitGestureProfile.userLike,
    bool continuous = false,
    bool postScrollEnsureVisible = true,
    bool probeDuringScroll = true,
    CockpitExecutionCancellationToken? cancellationToken,
  }) async {
    cancellationToken?.throwIfCancelled();
    final rootContext = _boundaryKey.currentContext;
    if (rootContext == null) {
      return const CockpitScrollStepResult(didScroll: false);
    }

    final rootElement = rootContext as Element;
    final search = _scrollStepSearch(
      rootElement,
      scrollableKey: scrollableKey,
      targetLocator: targetLocator,
      scrollableLocator: scrollableLocator,
    );
    if (search.earlyResult case final CockpitScrollStepResult earlyResult) {
      if (earlyResult.didScroll || earlyResult.strategy == 'alreadyVisible') {
        return earlyResult;
      }
      final adapterScroll = await _tryWidgetAdapterScrollBy(
        rootElement,
        reverse: reverse,
        viewportFraction: viewportFraction,
        targetLocator: targetLocator,
        scrollableLocator: scrollableLocator,
        cancellationToken: cancellationToken,
      );
      if (adapterScroll != null) {
        return adapterScroll;
      }
      return earlyResult;
    }
    final targetElement = search.targetElement;
    final selection = search.selection!;
    final scrollable = selection.candidate;
    final position = scrollable.state.position;

    var scrollResult = await _scrollScrollableByViewport(
      scrollable,
      scrollableRegistryTarget: search.registryTarget,
      reverse: reverse,
      viewportFraction: viewportFraction,
      duration: duration,
      gestureProfile: gestureProfile,
      continuous: continuous,
      postScrollEnsureVisible: postScrollEnsureVisible,
      preferProgrammatic: probeDuringScroll && targetLocator != null,
      cancellationToken: cancellationToken,
    );
    if (probeDuringScroll && targetLocator != null) {
      await _settleAtomicRevealFrame();
    }
    if (!scrollResult.didScroll &&
        _scrollExtentExpanded(scrollResult, position, reverse: reverse)) {
      final expandedResult = await _scrollScrollableByViewport(
        scrollable,
        scrollableRegistryTarget: search.registryTarget,
        reverse: reverse,
        viewportFraction: viewportFraction,
        duration: duration,
        gestureProfile: gestureProfile,
        continuous: continuous,
        postScrollEnsureVisible: postScrollEnsureVisible,
        preferProgrammatic: probeDuringScroll && targetLocator != null,
        cancellationToken: cancellationToken,
      );
      scrollResult = _mergeExpandedScrollStep(scrollResult, expandedResult);
      if (probeDuringScroll && targetLocator != null) {
        await _settleAtomicRevealFrame();
      }
    }
    scrollResult = _refreshScrollExtents(scrollResult, position);
    // The pre-scroll resolution stays authoritative while its element remains
    // mounted; the full-tree re-probe only runs when the scroll actually
    // evicted the resolved element (lazy list rebuild).
    final resolvedTarget = targetLocator == null
        ? targetElement
        : targetElement != null && targetElement.mounted
        ? targetElement
        : _findResolvedElementForLocator(rootElement, targetLocator);
    final targetVisible =
        resolvedTarget != null && _elementIsFullyVisible(resolvedTarget);
    return _withScrollableSelection(
      scrollResult,
      selection,
      targetLocator: targetLocator,
      targetMounted: resolvedTarget != null,
      targetVisible: targetVisible,
    );
  }

  ({
    CockpitScrollStepResult? earlyResult,
    Element? targetElement,
    _CockpitScrollableSelection? selection,
    CockpitTarget? registryTarget,
  })
  _scrollStepSearch(
    Element rootElement, {
    required String? scrollableKey,
    required CockpitLocator? targetLocator,
    required CockpitLocator? scrollableLocator,
  }) {
    // Every synchronous pre-scroll registry read in one scroll step — target
    // resolution, the no-selection visibility check, and the selected
    // scrollable's registry match — shares one discovery snapshot, so native
    // discovery runs at most once per step instead of once per read.
    return _registry.withDiscoverySnapshot(() {
      final targetElement = targetLocator == null
          ? null
          : _findResolvedElementForLocator(rootElement, targetLocator);
      final scrollables =
          _scrollableCandidatesForSearch(
                rootElement,
                targetLocator: targetLocator,
                targetElement: targetElement,
              )
              .where((candidate) {
                final position = candidate.state.position;
                if (!position.haveDimensions ||
                    position.maxScrollExtent <= position.minScrollExtent) {
                  return false;
                }
                if (targetLocator != null &&
                    !position.physics.allowUserScrolling) {
                  return false;
                }
                if (scrollableKey == null || scrollableKey.isEmpty) {
                  return true;
                }
                return candidate.keyValue == scrollableKey;
              })
              .toList(growable: false);
      if (scrollables.isEmpty) {
        return (
          earlyResult: const CockpitScrollStepResult(didScroll: false),
          targetElement: targetElement,
          selection: null,
          registryTarget: null,
        );
      }
      final selection = _selectScrollableCandidate(
        scrollables,
        targetLocator: targetLocator,
        targetElement: targetElement,
        scrollableLocator: scrollableLocator,
      );
      if (selection == null) {
        final targetMounted = targetElement != null;
        return (
          earlyResult: CockpitScrollStepResult(
            didScroll: false,
            scrollableCandidateCount: scrollables.length,
            targetVisibilityObserved: targetLocator != null,
            targetMounted: targetMounted,
            targetVisible: targetMounted && _locatorIsVisible(targetLocator),
          ),
          targetElement: targetElement,
          selection: null,
          registryTarget: null,
        );
      }
      final scrollable = selection.candidate;
      final position = scrollable.state.position;
      final targetAlreadyVisible =
          targetLocator?.kind == CockpitLocatorKind.route
          ? widget.routeName == targetLocator?.value
          : targetElement != null && _elementIsFullyVisible(targetElement);
      if (targetAlreadyVisible) {
        return (
          earlyResult: _withScrollableSelection(
            CockpitScrollStepResult(
              didScroll: false,
              strategy: 'alreadyVisible',
              scrollableKey: scrollable.keyValue,
              scrollablePath: scrollable.path,
              scrollableTypeName: scrollable.typeName,
              pixelsBefore: position.pixels,
              pixelsAfter: position.pixels,
              nextPixels: position.pixels,
              minScrollExtent: position.minScrollExtent,
              maxScrollExtent: position.maxScrollExtent,
              viewportDimension: position.viewportDimension,
              acceptsUserOffset: position.physics.shouldAcceptUserOffset(
                position,
              ),
              allowsProgrammaticScroll: position.physics.allowUserScrolling,
              targetMounted: true,
              targetVisible: true,
            ),
            selection,
            targetLocator: targetLocator,
            targetMounted: targetElement != null,
          ),
          targetElement: targetElement,
          selection: selection,
          registryTarget: null,
        );
      }
      return (
        earlyResult: null,
        targetElement: targetElement,
        selection: selection,
        registryTarget: _registryTargetForScrollableCandidate(scrollable),
      );
    });
  }

  Future<CockpitScrollStepResult?> _tryWidgetAdapterScrollBy(
    Element rootElement, {
    required bool reverse,
    required double viewportFraction,
    required CockpitLocator? targetLocator,
    required CockpitLocator? scrollableLocator,
    required CockpitExecutionCancellationToken? cancellationToken,
  }) async {
    final extensionRegistry = widget.extensionRegistry;
    if (extensionRegistry == null) {
      return null;
    }
    final adapters = extensionRegistry.widgetAdapters;
    if (adapters.isEmpty) {
      return null;
    }
    final adapterContext = CockpitWidgetAdapterContext(
      events: extensionRegistry.events,
      cancellationToken: cancellationToken,
      routeName: _registry.routeName,
    );
    final isExplicitScrollableLocator =
        scrollableLocator != null &&
        (scrollableLocator.ref != null ||
            scrollableLocator.cockpitId != null ||
            scrollableLocator.semanticId != null ||
            scrollableLocator.key != null ||
            scrollableLocator.text != null ||
            scrollableLocator.tooltip != null ||
            scrollableLocator.type != null ||
            scrollableLocator.path != null);
    final candidates = <Element>[];
    if (isExplicitScrollableLocator) {
      final explicitElement = _findResolvedElementForLocator(
        rootElement,
        scrollableLocator,
      );
      if (explicitElement != null) {
        candidates.add(explicitElement);
      }
    } else if (scrollableLocator?.index == null ||
        scrollableLocator!.index == 0) {
      void collect(Element element) {
        if (!element.mounted || !cockpitIsVisibleInRuntimeTree(element)) {
          return;
        }
        candidates.add(element);
        element.visitChildElements(collect);
      }

      collect(rootElement);
    }

    for (final element in candidates) {
      final geometry = CockpitTargetGeometryResolver.maybeFromElement(element);
      final extent = geometry?.height ?? 200.0;
      final delta = Offset(
        0,
        (reverse ? -1.0 : 1.0) * extent * viewportFraction.clamp(0.1, 0.95),
      );
      for (final adapter in adapters) {
        try {
          if (!adapter.matches(element)) {
            continue;
          }
          final result = await adapter.scrollBy(element, delta, adapterContext);
          if (result == null) {
            continue;
          }
          final resolvedTarget = targetLocator == null
              ? null
              : _findResolvedElementForLocator(rootElement, targetLocator);
          return CockpitScrollStepResult(
            didScroll: result.didScroll,
            strategy: result.strategy,
            pixelsBefore: result.pixelsBefore,
            pixelsAfter: result.pixelsAfter,
            minScrollExtent: result.minScrollExtent,
            maxScrollExtent: result.maxScrollExtent,
            viewportDimension: result.viewportDimension,
            targetVisibilityObserved: targetLocator != null,
            targetMounted: resolvedTarget != null,
            targetVisible:
                resolvedTarget != null &&
                _elementIsFullyVisible(resolvedTarget),
          );
        } on Object catch (error) {
          extensionRegistry.events.emit('extension.error', <String, Object?>{
            'component': '${adapter.id}.scrollBy',
            'code': 'widgetAdapterScrollFailed',
            'message': '$error',
          });
        }
      }
    }
    return null;
  }

  Future<CockpitScrollStepResult> _scrollScrollableByViewport(
    _CockpitScrollableCandidate scrollable, {
    required CockpitTarget? scrollableRegistryTarget,
    required bool reverse,
    required double viewportFraction,
    required Duration duration,
    required CockpitGestureProfile gestureProfile,
    required bool continuous,
    required bool postScrollEnsureVisible,
    bool preferProgrammatic = false,
    CockpitExecutionCancellationToken? cancellationToken,
  }) async {
    cancellationToken?.throwIfCancelled();
    final position = scrollable.state.position;
    final pixelsBefore = position.pixels;
    final axisSign = switch (position.axisDirection) {
      AxisDirection.down || AxisDirection.right => 1.0,
      AxisDirection.up || AxisDirection.left => -1.0,
    };
    final delta =
        position.viewportDimension * viewportFraction.clamp(0.1, 0.95);
    final directionSign = reverse ? -axisSign : axisSign;
    final nextPixels = (position.pixels + (delta * directionSign)).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    final allowsProgrammaticScroll = position.physics.allowUserScrolling;
    final acceptsUserOffset = position.physics.shouldAcceptUserOffset(position);
    final baseResult = CockpitScrollStepResult(
      didScroll: false,
      strategy: 'none',
      scrollableKey: scrollable.keyValue,
      scrollablePath: scrollable.path,
      scrollableTypeName: scrollable.typeName,
      pixelsBefore: pixelsBefore,
      pixelsAfter: position.pixels,
      nextPixels: nextPixels,
      minScrollExtent: position.minScrollExtent,
      maxScrollExtent: position.maxScrollExtent,
      viewportDimension: position.viewportDimension,
      acceptsUserOffset: acceptsUserOffset,
      allowsProgrammaticScroll: allowsProgrammaticScroll,
      hadGestureTarget: false,
      hadSemanticAction: false,
      matchedRegistryTarget: false,
    );
    if ((nextPixels - position.pixels).abs() < 0.5) {
      return baseResult;
    }

    final semanticScrollAction = cockpitResolveSemanticScrollAction(
      axisDirection: position.axisDirection,
      forward: nextPixels > position.pixels,
    );
    final hadSemanticAction =
        !preferProgrammatic && semanticScrollAction != null;
    final scrollGeometry =
        (scrollableRegistryTarget == null
            ? null
            : CockpitTargetGeometryResolver.maybeFromTarget(
                scrollableRegistryTarget,
              )) ??
        CockpitTargetGeometryResolver.maybeFromElement(scrollable.element);
    if (!preferProgrammatic && scrollGeometry != null) {
      final initialPixels = position.pixels;
      final gestureToken = CockpitExecutionCancellationToken();
      final unlinkCancellation = cancellationToken?.addListener(
        () => gestureToken.cancel(cancellationToken.reason),
      );
      var gestureTimedOut = false;
      final timeoutTimer = Timer(_scrollStepAnimationTimeout(duration), () {
        gestureTimedOut = true;
        gestureToken.cancel('Scroll gesture timed out.');
      });
      final gestureFuture = _gestureEngine.perform(
        CockpitGestureAction.drag(
          target: scrollableRegistryTarget,
          geometry: scrollGeometry,
          delta: _scrollDragDelta(
            axisDirection: position.axisDirection,
            distance: delta,
            forward: nextPixels > position.pixels,
          ),
          duration: duration,
          moveEventCount: continuous ? 24 : 0,
          profile: gestureProfile,
          touchSlopX: cockpitDefaultDragTouchSlop,
          touchSlopY: cockpitDefaultDragTouchSlop,
        ),
        delay: widget.gestureDelay,
        cancellationToken: gestureToken,
      );
      try {
        await gestureFuture;
        timeoutTimer.cancel();
        unlinkCancellation?.call();
        if (postScrollEnsureVisible) {
          await Future<void>.microtask(() {});
        }
        if ((position.pixels - initialPixels).abs() >= 0.5) {
          return CockpitScrollStepResult(
            didScroll: true,
            strategy: 'gesture',
            scrollableKey: scrollable.keyValue,
            scrollablePath: scrollable.path,
            scrollableTypeName: scrollable.typeName,
            pixelsBefore: pixelsBefore,
            pixelsAfter: position.pixels,
            nextPixels: nextPixels,
            minScrollExtent: position.minScrollExtent,
            maxScrollExtent: position.maxScrollExtent,
            viewportDimension: position.viewportDimension,
            acceptsUserOffset: acceptsUserOffset,
            allowsProgrammaticScroll: allowsProgrammaticScroll,
            hadGestureTarget: true,
            hadSemanticAction: false,
            matchedRegistryTarget: scrollableRegistryTarget != null,
          );
        }
      } on CockpitExecutionCancelledException {
        timeoutTimer.cancel();
        unlinkCancellation?.call();
        await gestureFuture
            .then<void>((_) {}, onError: (Object _, StackTrace _) {})
            .timeout(const Duration(milliseconds: 200), onTimeout: () {});
        if (cancellationToken?.isCancelled == true && !gestureTimedOut) {
          rethrow;
        }
        // Gesture timeout fell back to cooperative cancel; fall through to
        // semantics or bounded programmatic adjustment below.
      } on StateError {
        // Fall through to semantics or direct position adjustment.
      } on ArgumentError {
        // Fall through to semantics or direct position adjustment.
      } on TimeoutException {
        gestureToken.cancel('Scroll gesture timed out.');
        await gestureFuture
            .then<void>((_) {}, onError: (Object _, StackTrace _) {})
            .timeout(const Duration(milliseconds: 200), onTimeout: () {});
        // Fall through to the bounded programmatic adjustment below.
      } finally {
        timeoutTimer.cancel();
        unlinkCancellation?.call();
      }
    }
    if (!preferProgrammatic && semanticScrollAction != null) {
      final initialPixels = position.pixels;
      final semanticAction = scrollable.semanticScrollActionHandler(
        semanticScrollAction,
      );
      if (semanticAction != null) {
        semanticAction();
        await Future<void>.microtask(() {});
        if ((position.pixels - initialPixels).abs() >= 0.5) {
          return CockpitScrollStepResult(
            didScroll: true,
            strategy: 'semantics',
            scrollableKey: scrollable.keyValue,
            scrollablePath: scrollable.path,
            scrollableTypeName: scrollable.typeName,
            pixelsBefore: pixelsBefore,
            pixelsAfter: position.pixels,
            nextPixels: nextPixels,
            minScrollExtent: position.minScrollExtent,
            maxScrollExtent: position.maxScrollExtent,
            viewportDimension: position.viewportDimension,
            acceptsUserOffset: acceptsUserOffset,
            allowsProgrammaticScroll: allowsProgrammaticScroll,
            hadGestureTarget:
                scrollGeometry != null || scrollableRegistryTarget != null,
            hadSemanticAction: true,
            matchedRegistryTarget: scrollableRegistryTarget != null,
          );
        }
      }
    }

    if (allowsProgrammaticScroll) {
      final initialPixels = position.pixels;
      try {
        if (preferProgrammatic ||
            duration == Duration.zero ||
            _isTestBinding(WidgetsBinding.instance)) {
          position.jumpTo(nextPixels);
          await Future<void>.microtask(() {});
          return CockpitScrollStepResult(
            didScroll: (position.pixels - initialPixels).abs() >= 0.5,
            strategy: 'jumpTo',
            scrollableKey: scrollable.keyValue,
            scrollablePath: scrollable.path,
            scrollableTypeName: scrollable.typeName,
            pixelsBefore: pixelsBefore,
            pixelsAfter: position.pixels,
            nextPixels: nextPixels,
            minScrollExtent: position.minScrollExtent,
            maxScrollExtent: position.maxScrollExtent,
            viewportDimension: position.viewportDimension,
            acceptsUserOffset: acceptsUserOffset,
            allowsProgrammaticScroll: allowsProgrammaticScroll,
            hadGestureTarget:
                scrollGeometry != null || scrollableRegistryTarget != null,
            hadSemanticAction: hadSemanticAction,
            matchedRegistryTarget: scrollableRegistryTarget != null,
          );
        }
        var animationTimedOut = false;
        try {
          await position
              .animateTo(
                nextPixels,
                duration: duration,
                curve: Curves.easeOutCubic,
              )
              .timeout(_scrollStepAnimationTimeout(duration));
        } on TimeoutException {
          animationTimedOut = true;
          position.jumpTo(nextPixels);
        }
        await Future<void>.microtask(() {});
        if ((position.pixels - initialPixels).abs() >= 0.5) {
          return CockpitScrollStepResult(
            didScroll: true,
            strategy: animationTimedOut ? 'jumpTo_timeout' : 'animateTo',
            scrollableKey: scrollable.keyValue,
            scrollablePath: scrollable.path,
            scrollableTypeName: scrollable.typeName,
            pixelsBefore: pixelsBefore,
            pixelsAfter: position.pixels,
            nextPixels: nextPixels,
            minScrollExtent: position.minScrollExtent,
            maxScrollExtent: position.maxScrollExtent,
            viewportDimension: position.viewportDimension,
            acceptsUserOffset: acceptsUserOffset,
            allowsProgrammaticScroll: allowsProgrammaticScroll,
            hadGestureTarget:
                scrollGeometry != null || scrollableRegistryTarget != null,
            hadSemanticAction: hadSemanticAction,
            matchedRegistryTarget: scrollableRegistryTarget != null,
          );
        }
        position.jumpTo(nextPixels);
        await Future<void>.microtask(() {});
        if ((position.pixels - initialPixels).abs() >= 0.5) {
          return CockpitScrollStepResult(
            didScroll: true,
            strategy: 'jumpTo',
            scrollableKey: scrollable.keyValue,
            scrollablePath: scrollable.path,
            scrollableTypeName: scrollable.typeName,
            pixelsBefore: pixelsBefore,
            pixelsAfter: position.pixels,
            nextPixels: nextPixels,
            minScrollExtent: position.minScrollExtent,
            maxScrollExtent: position.maxScrollExtent,
            viewportDimension: position.viewportDimension,
            acceptsUserOffset: acceptsUserOffset,
            allowsProgrammaticScroll: allowsProgrammaticScroll,
            hadGestureTarget:
                scrollGeometry != null || scrollableRegistryTarget != null,
            hadSemanticAction: hadSemanticAction,
            matchedRegistryTarget: scrollableRegistryTarget != null,
          );
        }
      } on StateError {
        // Ignore and fall back to reporting the scroll failure.
      } on ArgumentError {
        // Ignore and fall back to reporting the scroll failure.
      }
    }

    return CockpitScrollStepResult(
      didScroll: false,
      strategy: 'none',
      scrollableKey: scrollable.keyValue,
      scrollablePath: scrollable.path,
      scrollableTypeName: scrollable.typeName,
      pixelsBefore: pixelsBefore,
      pixelsAfter: position.pixels,
      nextPixels: nextPixels,
      minScrollExtent: position.minScrollExtent,
      maxScrollExtent: position.maxScrollExtent,
      viewportDimension: position.viewportDimension,
      acceptsUserOffset: acceptsUserOffset,
      allowsProgrammaticScroll: allowsProgrammaticScroll,
      hadGestureTarget:
          scrollGeometry != null || scrollableRegistryTarget != null,
      hadSemanticAction: hadSemanticAction,
      matchedRegistryTarget: scrollableRegistryTarget != null,
    );
  }

  Duration _scrollStepAnimationTimeout(Duration duration) {
    return Duration(milliseconds: math.max(500, duration.inMilliseconds * 3));
  }

  CockpitScrollStepResult _withScrollableSelection(
    CockpitScrollStepResult result,
    _CockpitScrollableSelection selection, {
    required CockpitLocator? targetLocator,
    required bool targetMounted,
    bool? targetVisible,
  }) {
    return CockpitScrollStepResult(
      didScroll: result.didScroll,
      strategy: result.strategy,
      scrollableKey: result.scrollableKey,
      scrollablePath: result.scrollablePath,
      scrollableTypeName: result.scrollableTypeName,
      scrollableCandidateIndex: selection.index,
      scrollableCandidateCount: selection.count,
      pixelsBefore: result.pixelsBefore,
      pixelsAfter: result.pixelsAfter,
      nextPixels: result.nextPixels,
      minScrollExtent: result.minScrollExtent,
      maxScrollExtent: result.maxScrollExtent,
      viewportDimension: result.viewportDimension,
      acceptsUserOffset: result.acceptsUserOffset,
      allowsProgrammaticScroll: result.allowsProgrammaticScroll,
      hadGestureTarget: result.hadGestureTarget,
      hadSemanticAction: result.hadSemanticAction,
      matchedRegistryTarget: result.matchedRegistryTarget,
      targetVisibilityObserved: targetLocator != null,
      targetMounted: targetMounted || result.targetMounted,
      targetVisible: targetVisible ?? result.targetVisible,
    );
  }

  bool _locatorIsVisible(CockpitLocator? locator) {
    if (locator == null) {
      return false;
    }
    if (locator.kind == CockpitLocatorKind.route) {
      return widget.routeName == locator.value;
    }
    final rootContext = _boundaryKey.currentContext;
    if (rootContext is! Element) {
      return false;
    }
    final element = _findResolvedElementForLocator(rootContext, locator);
    if (element == null || !cockpitIsVisibleInRuntimeTree(element)) {
      return false;
    }
    final targetGeometry = CockpitTargetGeometryResolver.maybeFromElement(
      element,
    );
    final viewportGeometry = _viewportGeometry();
    if (targetGeometry == null || viewportGeometry == null) {
      return false;
    }
    final targetRect = Rect.fromLTWH(
      targetGeometry.left,
      targetGeometry.top,
      targetGeometry.width,
      targetGeometry.height,
    );
    final viewportRect = Rect.fromLTWH(
      viewportGeometry.left,
      viewportGeometry.top,
      viewportGeometry.width,
      viewportGeometry.height,
    );
    if (!_rectContainsRect(viewportRect, targetRect)) {
      return false;
    }
    return _isFullyVisibleInScrollableAncestors(element, targetRect);
  }

  Element? _findResolvedElementForLocator(
    Element rootElement,
    CockpitLocator locator,
  ) {
    final localMatch = _findMountedElementForLocator(rootElement, locator);
    if (localMatch != null) {
      return localMatch;
    }
    if (!_requiresLogicalTargetResolution(locator)) {
      return null;
    }
    final resolution = _registry.resolve(locator);
    final resolvedNode = resolution.target?.diagnosticNodeProvider?.call();
    return switch (resolvedNode) {
      final Element element when resolution.isSuccess && element.mounted =>
        element,
      _ => null,
    };
  }

  bool _requiresLogicalTargetResolution(CockpitLocator locator) {
    if (locator.signalMap.length < 2) {
      return false;
    }
    return locator.cockpitId != null ||
        locator.semanticId != null ||
        locator.key != null;
  }

  bool _isFullyVisibleInScrollableAncestors(Element element, Rect targetRect) {
    RenderObject? renderObject = element.findRenderObject();
    final visited = <RenderObject>{};
    while (renderObject != null && visited.add(renderObject)) {
      if (renderObject is RenderAbstractViewport && renderObject is RenderBox) {
        final viewport = renderObject as RenderBox;
        if (!viewport.attached || !viewport.hasSize) {
          return false;
        }
        final viewportRect =
            viewport.localToGlobal(Offset.zero) & viewport.size;
        if (!_rectContainsRect(viewportRect, targetRect)) {
          return false;
        }
      }
      renderObject = renderObject.parent;
    }
    return true;
  }

  bool _rectContainsRect(Rect viewport, Rect target) {
    const tolerance = 0.5;
    return target.left >= viewport.left - tolerance &&
        target.top >= viewport.top - tolerance &&
        target.right <= viewport.right + tolerance &&
        target.bottom <= viewport.bottom + tolerance;
  }

  CockpitTarget? _registryTargetForScrollableCandidate(
    _CockpitScrollableCandidate candidate,
  ) {
    final matches = _registry.visibleTargets
        .where((target) {
          if (!_matchesTypeSignal(target.typeName, candidate.typeName)) {
            return false;
          }
          if (candidate.keyValue != null &&
              candidate.keyValue!.isNotEmpty &&
              target.keyValue != candidate.keyValue) {
            return false;
          }
          if (!_matchesPath(target.path, candidate.path)) {
            return false;
          }
          return true;
        })
        .toList(growable: false);
    if (matches.isEmpty) {
      return null;
    }
    matches.sort((left, right) {
      final leftGeometry = left.geometryProvider?.call();
      final rightGeometry = right.geometryProvider?.call();
      final geometryCompare = (rightGeometry != null ? 1 : 0).compareTo(
        leftGeometry != null ? 1 : 0,
      );
      if (geometryCompare != 0) {
        return geometryCompare;
      }
      return (right.path ?? '').length.compareTo((left.path ?? '').length);
    });
    return matches.first;
  }

  Element? _findMountedElementForLocator(
    Element rootElement,
    CockpitLocator locator,
  ) {
    for (final candidate in _flatten(locator)) {
      final probe = _probeForLocator(
        rootElement,
        candidate,
        fallbackLocator: _stableTextKeyFallback(candidate),
      );
      if (probe.element case final element?) {
        return element;
      }
    }
    return null;
  }

  CockpitLocator? _stableTextKeyFallback(CockpitLocator locator) {
    final text = locator.text;
    if (text == null ||
        locator.signalMap.length != 1 ||
        locator.matchMode != CockpitTextMatchMode.exact) {
      return null;
    }
    return CockpitLocator(
      key: text,
      ancestor: locator.ancestor,
      index: locator.index,
    );
  }

  Iterable<CockpitLocator> _flatten(CockpitLocator locator) sync* {
    yield locator;
    for (final fallback in locator.fallbacks) {
      yield* _flatten(fallback);
    }
  }

  _CockpitMountedLocatorProbe _probeForLocator(
    Element rootElement,
    CockpitLocator locator, {
    bool visibleOnly = false,
    CockpitLocator? fallbackLocator,
  }) {
    final matchesByRenderObject = <Object, ({Element element, int score})>{};
    final fallbackMatchesByRenderObject =
        <Object, ({Element element, int score})>{};

    void recordMatch(
      Map<Object, ({Element element, int score})> matches,
      Element element,
      int score,
    ) {
      if (score < 0 || (visibleOnly && !_elementIsFullyVisible(element))) {
        return;
      }
      final identity = element.findRenderObject() ?? element;
      final current = matches[identity];
      if (current == null || score > current.score) {
        matches[identity] = (element: element, score: score);
      }
    }

    // `CockpitLocator.signals` is a sync* generator: scoring against it
    // allocates and re-enumerates the iterator for every visited element.
    // The walk instead scores against a prepared snapshot that flattens the
    // signals and per-field presence once per probe.
    final prepared = _PreparedLocator(locator);
    final preparedFallback = fallbackLocator == null
        ? null
        : _PreparedLocator(fallbackLocator);

    // A path signal derives every element's full locator path, so the walk
    // threads the path prefix down as parent-pointer nodes instead of
    // re-walking each element's ancestor chain (mirrors _discoverScrollables).
    final needsPath =
        prepared.pathSignal != null || preparedFallback?.pathSignal != null;

    void visit(Element element, _PathNode? parentPath) {
      if (!element.mounted ||
          cockpitHidesRuntimeSubtree(element) ||
          widget.discoveryPolicy.ignoresSubtree(element)) {
        return;
      }
      final pathNode = needsPath
          ? _PathNode(element, _pathSegmentForElement(element), parentPath)
          : null;
      final path = pathNode == null ? null : _locatorPathFromNode(pathNode);
      recordMatch(
        matchesByRenderObject,
        element,
        _locatorMatchScore(element, prepared, path),
      );
      if (preparedFallback != null) {
        recordMatch(
          fallbackMatchesByRenderObject,
          element,
          _locatorMatchScore(element, preparedFallback, path),
        );
      }
      if (visibleOnly) {
        element.debugVisitOnstageChildren((child) => visit(child, pathNode));
      } else {
        element.visitChildElements((child) => visit(child, pathNode));
      }
    }

    visit(rootElement, needsPath ? _ancestorPathNode(rootElement) : null);
    final primary = _resolveMountedLocatorProbe(matchesByRenderObject, locator);
    if (primary.element != null ||
        primary.ambiguous ||
        fallbackLocator == null) {
      return primary;
    }
    return _resolveMountedLocatorProbe(
      fallbackMatchesByRenderObject,
      fallbackLocator,
    );
  }

  _CockpitMountedLocatorProbe _resolveMountedLocatorProbe(
    Map<Object, ({Element element, int score})> matchesByRenderObject,
    CockpitLocator locator,
  ) {
    final matches = matchesByRenderObject.values.toList(growable: false);
    if (matches.isEmpty) return const _CockpitMountedLocatorProbe();
    final index = locator.index;
    if (index != null) {
      return _CockpitMountedLocatorProbe(
        element: index < matches.length ? matches[index].element : null,
        matchCount: matches.length,
      );
    }
    final bestScore = matches
        .map((candidate) => candidate.score)
        .reduce((left, right) => left > right ? left : right);
    final bestMatches = matches
        .where((candidate) => candidate.score == bestScore)
        .toList(growable: false);
    if (bestMatches.length == 1) {
      return _CockpitMountedLocatorProbe(
        element: bestMatches.single.element,
        matchCount: bestMatches.length,
      );
    }

    // Equal labels are common in layered UIs: a route may retain the page
    // underneath a modal, popup, or tooltip while the overlay paints above it.
    // Use a real Flutter hit test as an additional piece of evidence when it
    // identifies exactly one winner. This never guesses between two equally
    // hittable controls; those remain ambiguous and require a stronger
    // selector (key, path, ancestor, or index).
    final hitTestWinners = bestMatches
        .where((candidate) => _mountedElementHitTest(candidate.element) == true)
        .toList(growable: false);
    if (hitTestWinners.length == 1) {
      return _CockpitMountedLocatorProbe(
        element: hitTestWinners.single.element,
        matchCount: bestMatches.length,
      );
    }

    // A single logical control commonly repeats its label through a Semantics
    // container and one or more descendant Text widgets. Collapse only when
    // one matching ancestor contains every equal match. Equal matches in
    // separate controls remain ambiguous.
    for (final candidate in bestMatches) {
      final isSharedMatchingAncestor = bestMatches.every(
        (other) =>
            identical(candidate.element, other.element) ||
            _isElementAncestor(candidate.element, other.element),
      );
      if (isSharedMatchingAncestor) {
        return _CockpitMountedLocatorProbe(
          element: candidate.element,
          matchCount: bestMatches.length,
        );
      }
    }
    return _CockpitMountedLocatorProbe(
      ambiguous: true,
      matchCount: bestMatches.length,
    );
  }

  CockpitTargetResolutionResult _probeTargetForElement(
    Element element, {
    required Element rootContext,
    CockpitCommandType? requiredCommand,
    bool allowGestureFallback = false,
  }) {
    final semanticId = _elementSemanticSignal(element);
    final keyValue = _stableKeyValue(element.widget.key);
    CockpitWidgetInspection? adapterInspection;
    final extensionRegistry = widget.extensionRegistry;
    if (extensionRegistry != null) {
      final adapters = extensionRegistry.widgetAdapters;
      if (adapters.isNotEmpty) {
        final adapterContext = CockpitWidgetAdapterContext(
          events: extensionRegistry.events,
          routeName: widget.routeName,
        );
        for (final adapter in adapters) {
          try {
            if (!adapter.matches(element)) {
              continue;
            }
            adapterInspection = adapter.inspect(element, adapterContext);
            if (adapterInspection != null) {
              break;
            }
          } on Object catch (error) {
            extensionRegistry.events.emit('extension.error', <String, Object?>{
              'component': '${adapter.id}.inspect',
              'code': 'widgetAdapterInspectFailed',
              'message': '$error',
            });
          }
        }
      }
    }
    final probeCommands = <CockpitCommandType>{
      if (allowGestureFallback && requiredCommand != null) requiredCommand,
      ...?adapterInspection?.supportedCommands,
    };
    final probeTarget = CockpitTarget(
      registrationId: 'probe:${identityHashCode(element)}',
      cockpitId: semanticId ?? keyValue,
      semanticId: semanticId,
      keyValue: keyValue,
      text:
          adapterInspection?.value ??
          adapterInspection?.label ??
          _elementTextSignal(element),
      textParts: <String>{
        if (adapterInspection?.label case final label? when label.isNotEmpty)
          label,
        if (adapterInspection?.value case final value? when value.isNotEmpty)
          value,
      },
      tooltip: adapterInspection?.hint ?? _elementTooltipSignal(element),
      typeName: element.widget.runtimeType.toString(),
      role: adapterInspection?.role,
      path: _locatorPathForElement(element),
      routeName: widget.routeName,
      supportedCommands: probeCommands,
      control: adapterInspection?.control,
      locatorAncestors: _extractLocatorAncestors(element),
      diagnosticNodeProvider: () => element,
      geometryProvider: () =>
          CockpitTargetGeometryResolver.maybeFromElement(element),
    );
    if (requiredCommand == null) {
      return CockpitTargetResolutionResult.success(target: probeTarget);
    }
    if (adapterInspection != null &&
        adapterInspection.supportedCommands.contains(requiredCommand)) {
      return CockpitTargetResolutionResult.success(target: probeTarget);
    }
    final relatedTargets = _relatedActionTargets(
      element,
      rootContext: rootContext,
      requiredCommand: requiredCommand,
      includeInferredInteraction: allowGestureFallback,
    );
    if (relatedTargets.isEmpty) {
      const textInputCommands = <CockpitCommandType>{
        CockpitCommandType.enterText,
        CockpitCommandType.focusTextInput,
        CockpitCommandType.setTextEditingValue,
        CockpitCommandType.sendTextInputAction,
        CockpitCommandType.copyText,
        CockpitCommandType.eraseText,
        CockpitCommandType.pasteText,
      };
      if (!textInputCommands.contains(requiredCommand) ||
          probeTarget.supportedCommands.contains(requiredCommand)) {
        return CockpitTargetResolutionResult.success(target: probeTarget);
      }
      return CockpitTargetResolutionResult.failure(
        error: CockpitCommandError.targetNotFound(
          message:
              'The matched Flutter element does not expose ${requiredCommand.name} in the current viewport.',
          details: <String, Object?>{
            'requiredCommand': requiredCommand.name,
            'matchedType': probeTarget.typeName,
            'matchedPath': probeTarget.path,
          },
        ),
      );
    }

    final closestDistance = relatedTargets.first.distance;
    final closest = relatedTargets
        .takeWhile((candidate) => candidate.distance == closestDistance)
        .map((candidate) => candidate.target)
        .toList(growable: false);
    if (closest.length > 1) {
      return CockpitTargetResolutionResult.failure(
        error: CockpitCommandError.ambiguousTarget(
          message:
              'Multiple actionable Flutter controls are equally related to the matched element.',
          details: <String, Object?>{
            'candidateCount': closest.length,
            'candidates': closest
                .map((target) => target.registrationId)
                .toList(growable: false),
          },
        ),
        matches: closest,
      );
    }

    final actionTarget = closest.single;
    return CockpitTargetResolutionResult.success(
      target: _mergeProbeIdentity(probeTarget, actionTarget, requiredCommand),
      matches: closest,
    );
  }

  bool _allowsExplicitGestureFallback(
    CockpitLocator locator,
    CockpitCommandType? requiredCommand,
  ) {
    const inferredCommands = <CockpitCommandType>{
      CockpitCommandType.tap,
      CockpitCommandType.hover,
      CockpitCommandType.longPress,
      CockpitCommandType.doubleTap,
      CockpitCommandType.drag,
      CockpitCommandType.fling,
      CockpitCommandType.swipe,
      CockpitCommandType.pinchZoom,
      CockpitCommandType.rotate,
      CockpitCommandType.panZoom,
      CockpitCommandType.multiTouch,
      CockpitCommandType.wheel,
    };
    if (!inferredCommands.contains(requiredCommand)) {
      return false;
    }
    return locator.type != null ||
        locator.path != null ||
        locator.ancestor != null ||
        locator.cockpitId != null ||
        locator.semanticId != null ||
        locator.key != null ||
        locator.tooltip != null;
  }

  List<({CockpitTarget target, int distance})> _relatedActionTargets(
    Element element, {
    required Element rootContext,
    required CockpitCommandType requiredCommand,
    bool includeInferredInteraction = false,
  }) {
    final candidates = <({CockpitTarget target, int distance})>[];
    final seenElements = <Element>{};
    final routeName = _registry.routeName;
    final targets = <CockpitTarget>[
      ..._registry.registeredTargets,
      ..._discoveryEngine.discoverRelatedActionTargets(
        rootContext: rootContext,
        element: element,
        routeName: routeName,
        requiredCommand: requiredCommand,
        explicitTargets: _registry.registeredTargets,
        includeInferredInteraction: includeInferredInteraction,
      ),
    ];
    for (final target in targets) {
      if (!target.isVisible ||
          (routeName != null &&
              routeName.isNotEmpty &&
              target.routeName != routeName)) {
        continue;
      }
      if (!target.supportedCommands.contains(requiredCommand)) {
        continue;
      }
      final targetElement = target.diagnosticNodeProvider?.call();
      if (targetElement is! Element ||
          !targetElement.mounted ||
          !seenElements.add(targetElement)) {
        continue;
      }
      final distance = _relatedElementDistance(element, targetElement);
      if (distance != null) {
        candidates.add((target: target, distance: distance));
      }
    }
    candidates.sort((left, right) {
      final distanceCompare = left.distance.compareTo(right.distance);
      if (distanceCompare != 0) return distanceCompare;
      return left.target.registrationId.compareTo(right.target.registrationId);
    });
    return candidates;
  }

  int? _relatedElementDistance(Element matched, Element candidate) {
    if (identical(matched, candidate)) return 0;

    var distance = 0;
    int? result;
    candidate.visitAncestorElements((ancestor) {
      distance += 1;
      if (identical(ancestor, matched)) {
        result = distance;
        return false;
      }
      return true;
    });
    if (result != null) return result;

    distance = 0;
    matched.visitAncestorElements((ancestor) {
      distance += 1;
      if (identical(ancestor, candidate)) {
        result = distance;
        return false;
      }
      return true;
    });
    return result;
  }

  CockpitTarget _mergeProbeIdentity(
    CockpitTarget probe,
    CockpitTarget action,
    CockpitCommandType? requiredCommand,
  ) {
    // Hover is purely positional: the locator-matched element is the address,
    // and enclosing hover regions — for example a desktop Scrollbar's tracker
    // MouseRegion — still receive the event through hit testing. Anchoring at
    // an inferred ancestor would move the pointer to the ancestor's center,
    // which regularly lies outside the matched region and never enters it.
    final anchorAtProbe = requiredCommand == CockpitCommandType.hover;
    return CockpitTarget(
      registrationId: action.registrationId,
      cockpitId: probe.cockpitId ?? action.cockpitId,
      semanticId: probe.semanticId ?? action.semanticId,
      keyValue: probe.keyValue ?? action.keyValue,
      text: probe.text ?? action.text,
      textParts: <String>{...probe.textParts, ...action.textParts},
      tooltip: probe.tooltip ?? action.tooltip,
      typeName: probe.typeName ?? action.typeName,
      role: probe.role ?? action.role,
      path: probe.path ?? action.path,
      scrollablePath: action.scrollablePath,
      scrollableKeyValue: action.scrollableKeyValue,
      scrollableTypeName: action.scrollableTypeName,
      routeName: action.routeName,
      supportedCommands: action.supportedCommands,
      control: action.control,
      locatorAncestors: probe.locatorAncestors,
      onTap: action.onTap,
      onLongPress: action.onLongPress,
      onDoubleTap: action.onDoubleTap,
      onEnterText: action.onEnterText,
      onTextInput: action.onTextInput,
      onSemanticTap: action.onSemanticTap,
      onSemanticLongPress: action.onSemanticLongPress,
      onSemanticEnterText: action.onSemanticEnterText,
      onSemanticTextInput: action.onSemanticTextInput,
      onSemanticShowOnScreen: action.onSemanticShowOnScreen,
      onSemanticIncrease: action.onSemanticIncrease,
      onSemanticDecrease: action.onSemanticDecrease,
      onSemanticDismiss: action.onSemanticDismiss,
      diagnosticNodeProvider: anchorAtProbe
          ? probe.diagnosticNodeProvider
          : action.diagnosticNodeProvider,
      geometryProvider: anchorAtProbe
          ? probe.geometryProvider
          : action.geometryProvider,
    );
  }

  Map<String, String> _matchedLocatorSignals(CockpitLocator locator) {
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

  bool _elementIsFullyVisible(Element element) {
    if (!cockpitIsVisibleInRuntimeTree(element)) {
      return false;
    }
    final targetGeometry = CockpitTargetGeometryResolver.maybeFromElement(
      element,
    );
    final viewportGeometry = _viewportGeometry();
    if (targetGeometry == null || viewportGeometry == null) {
      return false;
    }
    final targetRect = Rect.fromLTWH(
      targetGeometry.left,
      targetGeometry.top,
      targetGeometry.width,
      targetGeometry.height,
    );
    final viewportRect = Rect.fromLTWH(
      viewportGeometry.left,
      viewportGeometry.top,
      viewportGeometry.width,
      viewportGeometry.height,
    );
    return _rectContainsRect(viewportRect, targetRect) &&
        _isFullyVisibleInScrollableAncestors(element, targetRect);
  }

  bool _isElementAncestor(Element ancestor, Element descendant) {
    var matched = false;
    descendant.visitAncestorElements((candidate) {
      if (identical(candidate, ancestor)) {
        matched = true;
        return false;
      }
      return true;
    });
    return matched;
  }

  int _locatorMatchScore(
    Element element,
    _PreparedLocator locator,
    String? path,
  ) {
    if (!_matchesElementLocator(element, locator, path)) {
      return -1;
    }

    var score = locator.signalCount * 10;
    if (locator.pathSignal case final String pathSignal) {
      score += _pathMatchPriorityScore(path, pathSignal);
    }
    final keyValue = _stableKeyValue(element.widget.key);
    if (locator.keySignal != null && keyValue != null) {
      score += 8;
    }
    if (locator.textSignal case final expectedText?) {
      score += _textMatchPriorityScore(
        _elementTextSignal(element),
        expectedText,
        locator.matchMode,
      );
    }
    if (locator.tooltipSignal case final expectedTooltip?) {
      score += _textMatchPriorityScore(
        _elementTooltipSignal(element),
        expectedTooltip,
        locator.matchMode,
      );
    }
    if (locator.semanticIdSignal case final expectedSemanticId?) {
      score += _textMatchPriorityScore(
        _elementSemanticSignal(element),
        expectedSemanticId,
        locator.matchMode,
      );
    }
    if (locator.ancestor != null) {
      score += 2;
    }
    return score;
  }

  bool _matchesElementLocator(
    Element element,
    _PreparedLocator locator,
    String? path,
  ) {
    if (!locator.hasSignals) {
      return false;
    }
    for (final signal in locator.signals) {
      if (!_matchesElementSignal(
        element,
        signal.kind,
        signal.value,
        locator.matchMode,
        path,
      )) {
        return false;
      }
    }
    final ancestor = locator.ancestor;
    if (ancestor != null &&
        !_matchesPreparedAncestorChain(
          _extractLocatorAncestors(element),
          ancestor,
        )) {
      return false;
    }
    return true;
  }

  bool _matchesElementSignal(
    Element element,
    CockpitLocatorKind kind,
    String value,
    CockpitTextMatchMode matchMode,
    String? path,
  ) {
    return switch (kind) {
      CockpitLocatorKind.ref => false,
      CockpitLocatorKind.cockpitId =>
        _stableKeyValue(element.widget.key) == value ||
            _elementMetaId(element) == value ||
            _matchesTextSignal(
              _elementSemanticSignal(element),
              value,
              CockpitTextMatchMode.exact,
            ),
      CockpitLocatorKind.semanticId =>
        _matchesTextSignal(_elementSemanticSignal(element), value, matchMode) ||
            _matchesTextSignal(_elementMetaId(element), value, matchMode),
      CockpitLocatorKind.key => _stableKeyValue(element.widget.key) == value,
      CockpitLocatorKind.text =>
        _matchesMetaText(element.widget, value, matchMode) ||
            _matchesTextSignal(_elementTextSignal(element), value, matchMode),
      CockpitLocatorKind.tooltip =>
        _matchesTextSignal(_elementTooltipSignal(element), value, matchMode) ||
            _matchesTextSignal(
              _ownTooltipForElement(element.widget),
              value,
              matchMode,
            ),
      CockpitLocatorKind.type => _matchesTypeSignal(
        element.widget.runtimeType.toString(),
        value,
      ),
      CockpitLocatorKind.role => cockpitTargetMatchesRole(
        element.widget.runtimeType.toString(),
        explicitRole: switch (element.widget) {
          CockpitTargetMeta meta => meta.role,
          _ => null,
        },
        expectedRole: value,
      ),
      CockpitLocatorKind.route => widget.routeName == value,
      CockpitLocatorKind.registrationId => false,
      CockpitLocatorKind.path => _matchesPath(path, value),
      CockpitLocatorKind.nativeId ||
      CockpitLocatorKind.testId ||
      CockpitLocatorKind.coordinate ||
      CockpitLocatorKind.visual => false,
    };
  }

  String? _elementTextSignal(Element element) {
    return _textPreviewForAncestor(element);
  }

  String? _elementMetaId(Element element) {
    final widget = element.widget;
    if (widget is CockpitTargetMeta) {
      return _normalizeText(widget.id);
    }
    return null;
  }

  String? _elementSemanticSignal(Element element) {
    final widget = element.widget;
    if (widget is! Semantics || _isExcludedFromSemantics(element)) {
      return null;
    }
    return _normalizeText(
      widget.properties.identifier ??
          widget.properties.label ??
          widget.properties.value ??
          widget.properties.hint,
    );
  }

  bool _isExcludedFromSemantics(Element element) {
    var excluded = false;
    element.visitAncestorElements((ancestor) {
      if (ancestor.widget is ExcludeSemantics) {
        excluded = true;
        return false;
      }
      return true;
    });
    return excluded;
  }

  String? _elementTooltipSignal(Element element) {
    String? fromWidget(Widget widget) {
      if (widget is Tooltip) {
        return _normalizeText(widget.message);
      }
      if (widget is Semantics) {
        return _normalizeText(widget.properties.tooltip);
      }
      return null;
    }

    final ownTooltip = fromWidget(element.widget);
    if (ownTooltip != null) {
      return ownTooltip;
    }
    String? inheritedTooltip;
    element.visitAncestorElements((ancestor) {
      inheritedTooltip = fromWidget(ancestor.widget);
      return inheritedTooltip == null;
    });
    return inheritedTooltip;
  }

  _CockpitScrollableSelection? _selectScrollableCandidate(
    List<_CockpitScrollableCandidate> candidates, {
    CockpitLocator? targetLocator,
    Element? targetElement,
    CockpitLocator? scrollableLocator,
  }) {
    final indexOnlyLocator =
        scrollableLocator != null &&
        !scrollableLocator.hasSignals &&
        scrollableLocator.index != null;
    final matchingScrollableCandidates =
        scrollableLocator == null || indexOnlyLocator
        ? candidates
        : candidates
              .where(
                (candidate) =>
                    _scrollableLocatorMatchScore(candidate, scrollableLocator) >
                    0,
              )
              .toList(growable: false);
    if (matchingScrollableCandidates.isEmpty) {
      return null;
    }

    final targetScrollableCandidates = targetElement == null
        ? const <_CockpitScrollableCandidate>[]
        : matchingScrollableCandidates
              .where(
                (candidate) =>
                    _targetScrollableDistance(targetElement, candidate) != null,
              )
              .toList(growable: false);
    final selectionPool = targetScrollableCandidates.isEmpty
        ? matchingScrollableCandidates
        : targetScrollableCandidates;
    // Sort inputs are computed once per candidate: the previous comparator
    // re-derived the target distance and the priority score per comparison,
    // and each priority score walks the candidate subtree, which made the
    // sort quadratic on large scrollable sets.
    final decorated =
        [
          for (final candidate in selectionPool)
            (
              candidate: candidate,
              distance: targetElement == null
                  ? null
                  : _targetScrollableDistance(targetElement, candidate),
              score: _scrollablePriorityScore(
                candidate,
                targetLocator: targetLocator,
                scrollableLocator: scrollableLocator,
              ),
              maxScrollExtent: candidate.state.position.maxScrollExtent,
              viewportDimension: candidate.state.position.viewportDimension,
              depth: candidate.depth,
            ),
        ]..sort((left, right) {
          if (targetElement != null) {
            final distanceCompare = (left.distance ?? 1 << 30).compareTo(
              right.distance ?? 1 << 30,
            );
            if (distanceCompare != 0) {
              return distanceCompare;
            }
          }
          final scoreCompare = right.score.compareTo(left.score);
          if (scoreCompare != 0) {
            return scoreCompare;
          }

          final maxExtentCompare = right.maxScrollExtent.compareTo(
            left.maxScrollExtent,
          );
          if (maxExtentCompare != 0) {
            return maxExtentCompare;
          }

          final viewportCompare = right.viewportDimension.compareTo(
            left.viewportDimension,
          );
          if (viewportCompare != 0) {
            return viewportCompare;
          }
          return right.depth.compareTo(left.depth);
        });
    final ordered = [for (final entry in decorated) entry.candidate];
    if (scrollableLocator?.index case final index?) {
      if (index < 0 || index >= ordered.length) {
        return null;
      }
      return _CockpitScrollableSelection(
        candidate: ordered[index],
        index: index,
        count: ordered.length,
      );
    }
    return _CockpitScrollableSelection(
      candidate: ordered.first,
      index: 0,
      count: ordered.length,
    );
  }

  int? _targetScrollableDistance(
    Element target,
    _CockpitScrollableCandidate candidate,
  ) {
    if (identical(target, candidate.element) ||
        identical(target, candidate.semanticsElement)) {
      return 0;
    }

    int? match;
    var distance = 1;
    target.visitAncestorElements((ancestor) {
      if (identical(ancestor, candidate.semanticsElement) ||
          identical(ancestor, candidate.element)) {
        match = distance;
        return false;
      }
      distance += 1;
      return true;
    });
    return match;
  }

  Offset _scrollDragDelta({
    required AxisDirection axisDirection,
    required double distance,
    required bool forward,
  }) {
    return switch ((axisDirection, forward)) {
      (AxisDirection.down, true) => Offset(0, -distance),
      (AxisDirection.down, false) => Offset(0, distance),
      (AxisDirection.up, true) => Offset(0, distance),
      (AxisDirection.up, false) => Offset(0, -distance),
      (AxisDirection.right, true) => Offset(-distance, 0),
      (AxisDirection.right, false) => Offset(distance, 0),
      (AxisDirection.left, true) => Offset(distance, 0),
      (AxisDirection.left, false) => Offset(-distance, 0),
    };
  }

  List<_CockpitScrollableCandidate> _discoverScrollables(Element rootElement) {
    final candidates = <_CockpitScrollableCandidate>[];
    final seenStates = Set<ScrollableState>.identity();
    final policy = widget.discoveryPolicy;

    // The locator path prefix is threaded down the walk instead of being
    // rebuilt from the ancestor chain per candidate, which keeps discovery
    // linear on large element trees.
    void visit(Element element, int depth, _PathNode? parentPath) {
      if (!element.mounted ||
          cockpitHidesRuntimeSubtree(element) ||
          policy.ignoresSubtree(element)) {
        return;
      }
      final path = _PathNode(
        element,
        _pathSegmentForElement(element),
        parentPath,
      );
      void addCandidate(
        ScrollableState scrollableState,
        Element semanticsElement,
      ) {
        if (!scrollableState.mounted || !seenStates.add(scrollableState)) {
          return;
        }
        final locatorBoundary = _scrollableLocatorBoundary(element);
        final boundaryPath = _pathNodeForBoundary(
          locatorBoundary,
          from: element,
          fromPath: path,
        );
        candidates.add(
          _CockpitScrollableCandidate(
            state: scrollableState,
            depth: depth,
            keyValue: _scrollableKeyValue(locatorBoundary),
            typeName: _scrollableLocatorTypeName(
              locatorBoundary,
              fallbackElement: element,
              fallbackPath: _locatorPathFromNode(path),
            ),
            path: _locatorPathFromNode(boundaryPath),
            locatorAncestors: _locatorAncestorsFromNode(boundaryPath),
            element: locatorBoundary,
            semanticsElement: semanticsElement,
          ),
        );
      }

      if (element is StatefulElement) {
        final state = element.state;
        if (state is ScrollableState) {
          addCandidate(state, element);
          if (policy.marksScrollableBoundary(element)) {
            return;
          }
        } else if (state is TwoDimensionalScrollableState) {
          final vertical = state.verticalScrollable;
          final horizontal = state.horizontalScrollable;
          addCandidate(
            vertical,
            vertical.context is Element ? vertical.context as Element : element,
          );
          addCandidate(
            horizontal,
            horizontal.context is Element
                ? horizontal.context as Element
                : element,
          );
          if (policy.marksScrollableBoundary(element)) {
            return;
          }
        }
      }
      if (policy.stopsTraversal(element)) {
        return;
      }

      element.visitChildElements((child) => visit(child, depth + 1, path));
    }

    if (cockpitIsVisibleInRuntimeTree(rootElement)) {
      visit(rootElement, 0, _ancestorPathNode(rootElement));
    }
    return candidates;
  }

  _PathNode? _ancestorPathNode(Element element) {
    final ancestors = <Element>[];
    element.visitAncestorElements((ancestor) {
      ancestors.add(ancestor);
      return true;
    });
    _PathNode? node;
    for (final ancestor in ancestors.reversed) {
      node = _PathNode(ancestor, _pathSegmentForElement(ancestor), node);
    }
    return node;
  }

  /// Resolves the path node for [boundary], which `_scrollableLocatorBoundary`
  /// derived either from [from] itself, one of its ancestors, or its subtree.
  _PathNode _pathNodeForBoundary(
    Element boundary, {
    required Element from,
    required _PathNode fromPath,
  }) {
    for (_PathNode? node = fromPath; node != null; node = node.parent) {
      if (identical(node.element, boundary)) {
        return node;
      }
    }

    _PathNode? match;
    void search(Element element, _PathNode path) {
      element.visitChildElements((child) {
        if (match != null) {
          return;
        }
        final childPath = _PathNode(child, _pathSegmentForElement(child), path);
        if (identical(child, boundary)) {
          match = childPath;
          return;
        }
        search(child, childPath);
      });
    }

    search(from, fromPath);
    return match!;
  }

  List<_CockpitScrollableCandidate> _scrollableCandidatesForSearch(
    Element rootElement, {
    required CockpitLocator? targetLocator,
    required Element? targetElement,
  }) {
    final canReuse =
        targetLocator != null &&
        identical(_scrollDiscoveryRoot, rootElement) &&
        identical(_scrollDiscoveryLocator, targetLocator) &&
        !(targetElement != null && !_scrollDiscoveryTargetWasMounted);
    if (canReuse) {
      final mountedCandidates = _scrollDiscoveryCandidates
          .where(
            (candidate) =>
                candidate.element.mounted &&
                cockpitIsVisibleInRuntimeTree(candidate.element),
          )
          .toList(growable: false);
      if (mountedCandidates.length == _scrollDiscoveryCandidates.length) {
        _scrollDiscoveryTargetWasMounted = targetElement != null;
        return mountedCandidates;
      }
    }

    final candidates = _discoverScrollables(rootElement);
    if (targetLocator == null) {
      _clearScrollDiscoveryCache();
      return candidates;
    }
    _scrollDiscoveryRoot = rootElement;
    _scrollDiscoveryLocator = targetLocator;
    _scrollDiscoveryCandidates = candidates;
    _scrollDiscoveryTargetWasMounted = targetElement != null;
    return candidates;
  }

  void _clearScrollDiscoveryCache() {
    _scrollDiscoveryRoot = null;
    _scrollDiscoveryLocator = null;
    _scrollDiscoveryCandidates = const <_CockpitScrollableCandidate>[];
    _scrollDiscoveryTargetWasMounted = false;
  }

  String? _stableKeyValue(Key? key) {
    return switch (key) {
      ValueKey<Object?>(value: final value) => _stableKeyPayload(value),
      ObjectKey(value: final value) => _stableKeyPayload(value),
      _ => null,
    };
  }

  String? _stableKeyPayload(Object? value) {
    if (value == null || value.runtimeType.toString().startsWith('_')) {
      return null;
    }
    final normalized = value.toString().trim();
    return normalized.isEmpty ? null : normalized;
  }

  String? _scrollableKeyValue(Element element) {
    return _stableKeyValue(element.widget.key);
  }

  Element _scrollableLocatorBoundary(Element element) {
    if (_isSemanticScrollableBoundary(element)) {
      return element;
    }

    Element? boundary;
    element.visitAncestorElements((ancestor) {
      if (_isSemanticScrollableBoundary(ancestor)) {
        boundary = ancestor;
        return false;
      }
      return true;
    });
    if (boundary != null) {
      return boundary!;
    }
    return _semanticScrollableBoundaryInSubtree(element) ?? element;
  }

  Element? _semanticScrollableBoundaryInSubtree(Element element) {
    if (_isSemanticScrollableBoundary(element)) {
      return element;
    }

    Element? match;

    void visit(Element candidate) {
      if (match != null || !candidate.mounted) {
        return;
      }
      if (_isSemanticScrollableBoundary(candidate)) {
        match = candidate;
        return;
      }
      candidate.visitChildElements(visit);
    }

    element.visitChildElements(visit);
    return match;
  }

  bool _isSemanticScrollableBoundary(Element element) {
    if (element.widget is TwoDimensionalScrollView ||
        widget.discoveryPolicy.marksScrollableBoundary(element)) {
      return true;
    }
    final normalizedType = _normalizeTypeName(
      element.widget.runtimeType.toString(),
    );
    return normalizedType != null &&
        _semanticScrollableTypeNames.contains(normalizedType);
  }

  String _scrollableLocatorTypeName(
    Element element, {
    required Element fallbackElement,
    String? fallbackPath,
  }) {
    final typeName = element.widget.runtimeType.toString();
    if (_isSemanticScrollableBoundary(element) && typeName != 'Scrollable') {
      return typeName;
    }
    return _scrollableTypeName(fallbackElement, fallbackPath: fallbackPath);
  }

  String _scrollableTypeName(Element element, {String? fallbackPath}) {
    final ownType = element.widget.runtimeType.toString();
    if (ownType != 'Scrollable') {
      return ownType;
    }
    final pathHint = _scrollableTypeNameFromPath(
      fallbackPath ?? _locatorPathForElement(element),
    );
    return pathHint ?? ownType;
  }

  String? _scrollableTypeNameFromPath(String? path) {
    final segments = _pathSegments(path);
    if (segments.isEmpty) {
      return null;
    }
    return switch (segments.last) {
      'customscrollview' => 'CustomScrollView',
      'gridview' => 'GridView',
      'listview' => 'ListView',
      'pageview' => 'PageView',
      'reorderablelistview' => 'ReorderableListView',
      'singlechildscrollview' => 'SingleChildScrollView',
      'tabbarview' => 'TabBarView',
      _ => null,
    };
  }

  String _locatorPathForElement(Element element) {
    final segments = <String>[];
    final chain = <Element>[element];
    element.visitAncestorElements((ancestor) {
      chain.add(ancestor);
      return true;
    });
    for (final candidate in chain.reversed) {
      final segment = _pathSegmentForElement(candidate);
      if (segment != null) {
        segments.add(segment);
      }
    }
    return _joinLocatorPath(_trimMeaningfulPathSegments(segments));
  }

  String? _pathSegmentForElement(Element element) {
    if (_shouldSkipPathElement(element)) {
      return null;
    }
    return _locatorPathSegment(element.widget.runtimeType.toString());
  }

  String _locatorPathFromNode(_PathNode node) {
    return _joinLocatorPath(_trimmedSegmentsForNode(node));
  }

  /// Trimmed path segments for [node], derived incrementally from the
  /// parent's cached segments so each node's locator path materializes in
  /// O(path window) instead of re-walking the whole ancestor chain. Matches
  /// [_trimMeaningfulPathSegments] applied to the node's full segment chain.
  List<String> _trimmedSegmentsForNode(_PathNode node) {
    final cached = node.trimmedSegments;
    if (cached != null) {
      return cached;
    }
    final parent = node.parent;
    final parentSegments = parent == null
        ? null
        : _trimmedSegmentsForNode(parent);
    final parentAnchor = parent?.trimAnchor ?? _PathNode.anchorNone;
    final segment = node.segment;
    final List<String> segments;
    var anchor = parentAnchor;
    if (segment == null) {
      segments = parentSegments ?? const <String>[];
    } else if (segment == 'scaffold') {
      segments = <String>[segment];
      anchor = _PathNode.anchorScaffold;
    } else if (_isScreenPathSegment(segment) &&
        parentAnchor != _PathNode.anchorScaffold) {
      segments = <String>[segment];
      anchor = _PathNode.anchorScreen;
    } else if (parentSegments == null) {
      segments = <String>[segment];
    } else if (parentAnchor == _PathNode.anchorNone &&
        parentSegments.length >= 8) {
      segments = <String>[...parentSegments.sublist(1), segment];
    } else {
      segments = <String>[...parentSegments, segment];
    }
    node.trimmedSegments = segments;
    node.trimAnchor = anchor;
    return segments;
  }

  List<CockpitSnapshotAncestor> _locatorAncestorsFromNode(_PathNode node) {
    // chain[0] is the nearest ancestor; the prefix walk below runs root-first
    // so each ancestor's trimmed path can be extended incrementally.
    final chain = <_PathNode>[];
    for (
      _PathNode? current = node.parent;
      current != null;
      current = current.parent
    ) {
      chain.add(current);
    }

    final segments = <String>[];
    var scaffoldIndex = -1;
    var screenIndex = -1;
    final paths = List<String>.filled(chain.length, '');
    for (var index = chain.length - 1; index >= 0; index -= 1) {
      final segment = chain[index].segment;
      if (segment != null) {
        segments.add(segment);
        final segmentIndex = segments.length - 1;
        if (segment == 'scaffold') {
          scaffoldIndex = segmentIndex;
        } else if (_isScreenPathSegment(segment)) {
          screenIndex = segmentIndex;
        }
      }
      paths[index] = _joinLocatorPath(
        _trimPathSegments(segments, scaffoldIndex, screenIndex),
      );
    }

    final ancestors = <CockpitSnapshotAncestor>[];
    for (var index = 0; index < chain.length; index += 1) {
      final ancestor = chain[index].element;
      if (_shouldSkipAncestorElement(ancestor)) {
        continue;
      }
      final meta = ancestor.widget is CockpitTargetMeta
          ? ancestor.widget as CockpitTargetMeta
          : null;
      final keyValue = _stableKeyValue(ancestor.widget.key);
      final semanticId = meta?.id?.trim().isNotEmpty == true
          ? meta!.id!.trim()
          : _semanticIdForAncestor(ancestor);
      ancestors.add(
        CockpitSnapshotAncestor(
          typeName: ancestor.widget.runtimeType.toString(),
          role: meta?.role?.trim().isNotEmpty == true
              ? meta!.role!.trim()
              : null,
          cockpitId: semanticId ?? keyValue,
          semanticId: semanticId,
          keyValue: keyValue,
          textPreview: meta?.label?.trim().isNotEmpty == true
              ? meta!.label!.trim()
              : _textPreviewForAncestor(ancestor),
          tooltip: meta?.hint?.trim().isNotEmpty == true
              ? meta!.hint!.trim()
              : _tooltipForAncestor(ancestor),
          routeName: widget.routeName,
          path: paths[index],
        ),
      );
    }
    return List<CockpitSnapshotAncestor>.unmodifiable(ancestors);
  }

  List<CockpitSnapshotAncestor> _extractLocatorAncestors(Element element) {
    final ancestors = <CockpitSnapshotAncestor>[];
    element.visitAncestorElements((ancestor) {
      if (_shouldSkipAncestorElement(ancestor)) {
        return true;
      }
      final meta = ancestor.widget is CockpitTargetMeta
          ? ancestor.widget as CockpitTargetMeta
          : null;
      final keyValue = _stableKeyValue(ancestor.widget.key);
      final semanticId = meta?.id?.trim().isNotEmpty == true
          ? meta!.id!.trim()
          : _semanticIdForAncestor(ancestor);
      ancestors.add(
        CockpitSnapshotAncestor(
          typeName: ancestor.widget.runtimeType.toString(),
          role: meta?.role?.trim().isNotEmpty == true
              ? meta!.role!.trim()
              : null,
          cockpitId: semanticId ?? keyValue,
          semanticId: semanticId,
          keyValue: keyValue,
          textPreview: meta?.label?.trim().isNotEmpty == true
              ? meta!.label!.trim()
              : _textPreviewForAncestor(ancestor),
          tooltip: meta?.hint?.trim().isNotEmpty == true
              ? meta!.hint!.trim()
              : _tooltipForAncestor(ancestor),
          routeName: widget.routeName,
          path: _locatorPathForElement(ancestor),
        ),
      );
      return true;
    });
    return List<CockpitSnapshotAncestor>.unmodifiable(ancestors);
  }

  bool _shouldSkipAncestorElement(Element ancestor) {
    final widget = ancestor.widget;
    final typeName = widget.runtimeType.toString();
    if (typeName.startsWith('_')) {
      return true;
    }
    // Positioned carries Stack parent data, yet it is a useful public scope
    // for resolving layered controls. Preserve it before the generic
    // ParentDataWidget filter removes structural wrappers.
    if (cockpitIsLocatorScopeWidget(widget)) {
      return false;
    }
    return widget is InheritedWidget ||
        widget is ParentDataWidget<ParentData> ||
        widget is Focus ||
        widget is Semantics ||
        widget is IgnorePointer ||
        widget is MouseRegion ||
        widget is ExcludeSemantics ||
        widget is MergeSemantics;
  }

  bool _shouldSkipPathElement(Element element) {
    final widget = element.widget;
    final typeName = widget.runtimeType.toString();
    if (typeName.startsWith('_')) {
      return true;
    }
    // Preserve only public branching layout scopes in compact paths. This
    // lets a selector express Stack/Overlay/custom-layout context while
    // avoiding a noisy path segment for every ordinary visual wrapper.
    if (cockpitIsLocatorScopeWidget(widget)) {
      return false;
    }
    if (_isNoisyPathTypeName(typeName)) {
      return true;
    }
    return widget is InheritedWidget ||
        widget is ParentDataWidget<ParentData> ||
        widget is Focus ||
        widget is Listener ||
        widget is IgnorePointer ||
        widget is MouseRegion ||
        widget is ExcludeSemantics ||
        widget is MergeSemantics ||
        widget is Padding ||
        widget is Align ||
        widget is Center ||
        widget is Expanded ||
        widget is Flexible ||
        widget is SizedBox ||
        widget is ColoredBox ||
        widget is DecoratedBox ||
        widget is ConstrainedBox ||
        widget is DefaultTextStyle ||
        widget is MediaQuery ||
        widget is Builder ||
        widget is RepaintBoundary ||
        widget is KeepAlive ||
        widget is AutomaticKeepAlive ||
        widget is Row ||
        widget is Column ||
        widget is Stack ||
        widget is Positioned ||
        widget is IconTheme ||
        widget is Scrollable;
  }

  String? _locatorPathSegment(String typeName) {
    if (typeName.startsWith('_')) {
      return null;
    }
    final slug = _slugify(typeName).replaceAll('-', '');
    return slug.isEmpty ? null : slug;
  }

  String _slugify(String value) {
    final buffer = StringBuffer();
    for (final codeUnit in value.toLowerCase().codeUnits) {
      final isAlphaNumeric =
          (codeUnit >= 48 && codeUnit <= 57) ||
          (codeUnit >= 97 && codeUnit <= 122);
      if (isAlphaNumeric) {
        buffer.writeCharCode(codeUnit);
      } else if (buffer.isEmpty || buffer.toString().endsWith('-')) {
        continue;
      } else {
        buffer.write('-');
      }
    }
    final slug = buffer.toString().replaceAll(_trailingSlugDashes, '');
    return slug.isEmpty ? 'value' : slug;
  }

  List<String> _trimMeaningfulPathSegments(List<String> segments) {
    if (segments.isEmpty) {
      return segments;
    }
    return _trimPathSegments(
      segments,
      segments.lastIndexOf('scaffold'),
      segments.lastIndexWhere(_isScreenPathSegment),
    );
  }

  /// Trimmed variant of [_trimMeaningfulPathSegments] for a growing segment
  /// list whose scaffold and screen indices are tracked incrementally.
  List<String> _trimPathSegments(
    List<String> segments,
    int scaffoldIndex,
    int screenIndex,
  ) {
    if (scaffoldIndex >= 0) {
      return segments.sublist(scaffoldIndex);
    }
    if (screenIndex >= 0) {
      return segments.sublist(screenIndex);
    }
    if (segments.length > 8) {
      return segments.sublist(segments.length - 8);
    }
    return segments;
  }

  bool _isScreenPathSegment(String segment) {
    return segment.endsWith('screen') ||
        segment.endsWith('page') ||
        segment.endsWith('dialog') ||
        segment.endsWith('drawer');
  }

  String _joinLocatorPath(List<String> segments) {
    if (segments.isEmpty) {
      return '/scrollable';
    }
    return '/${segments.join('/')}';
  }

  bool _isNoisyPathTypeName(String typeName) {
    return _pathNoiseTypeNames.contains(typeName) ||
        _pathNoiseTypePrefixes.any(typeName.startsWith);
  }

  String? _textPreviewForAncestor(Element element) {
    final widget = element.widget;
    if (widget is Text) {
      return _normalizeText(widget.data ?? widget.textSpan?.toPlainText());
    }
    if (widget is RichText) {
      return _normalizeText(widget.text.toPlainText());
    }
    if (widget is Semantics) {
      return _normalizeText(
        widget.properties.label ??
            widget.properties.value ??
            widget.properties.hint,
      );
    }
    if (widget is CockpitTargetMeta) {
      return _normalizeText(
        widget.label ?? widget.value?.toString() ?? widget.hint ?? widget.id,
      );
    }
    return null;
  }

  String? _semanticIdForAncestor(Element element) {
    final widget = element.widget;
    if (widget is Semantics) {
      return _normalizeText(
        widget.properties.identifier ??
            widget.properties.label ??
            widget.properties.value ??
            widget.properties.hint,
      );
    }
    return null;
  }

  String? _tooltipForAncestor(Element element) {
    final widget = element.widget;
    if (widget.runtimeType.toString() == 'Tooltip') {
      final dynamic tooltip = widget;
      return _normalizeText(tooltip.message as String?);
    }
    return null;
  }

  String? _normalizeText(String? value) {
    if (value == null) {
      return null;
    }
    final normalized = value.replaceAll(_whitespacePattern, ' ').trim();
    return normalized.isEmpty ? null : normalized;
  }

  String? _normalizeTypeName(String? value) {
    if (value == null) {
      return null;
    }
    if (_normalizedTypeNameMemo.length > 512) {
      _normalizedTypeNameMemo.clear();
    }
    return _normalizedTypeNameMemo.putIfAbsent(
      value,
      () => _normalizeTypeNameUncached(value),
    );
  }

  String? _normalizeTypeNameUncached(String value) {
    final normalized = _normalizeText(value)?.toLowerCase();
    if (normalized == null) {
      return null;
    }
    final compact = normalized.replaceAll(_nonAlphanumericPattern, '');
    return compact.isEmpty ? null : compact;
  }

  bool _scrollableMatchesLocator(
    _CockpitScrollableCandidate candidate,
    CockpitLocator locator,
  ) {
    if (!locator.hasSignals) {
      return false;
    }
    for (final signal in locator.signals) {
      final matched = switch (signal.kind) {
        CockpitLocatorKind.key => candidate.keyValue == signal.value,
        CockpitLocatorKind.type => _matchesTypeSignal(
          candidate.typeName,
          signal.value,
        ),
        CockpitLocatorKind.path => _matchesPath(candidate.path, signal.value),
        CockpitLocatorKind.route => widget.routeName == signal.value,
        CockpitLocatorKind.text => _matchesTextSignal(
          candidate.textPreview,
          signal.value,
          locator.matchMode,
        ),
        CockpitLocatorKind.cockpitId =>
          candidate.keyValue == signal.value ||
              _matchesTextSignal(
                candidate.textPreview,
                signal.value,
                CockpitTextMatchMode.exact,
              ),
        CockpitLocatorKind.ref ||
        CockpitLocatorKind.semanticId ||
        CockpitLocatorKind.tooltip ||
        CockpitLocatorKind.registrationId ||
        CockpitLocatorKind.nativeId ||
        CockpitLocatorKind.testId ||
        CockpitLocatorKind.role ||
        CockpitLocatorKind.coordinate ||
        CockpitLocatorKind.visual => false,
      };
      if (!matched) {
        return false;
      }
    }
    final ancestor = locator.ancestor;
    if (ancestor != null &&
        !_matchesAncestorChain(candidate.locatorAncestors, ancestor)) {
      return false;
    }
    return true;
  }

  int _scrollablePriorityScore(
    _CockpitScrollableCandidate candidate, {
    CockpitLocator? targetLocator,
    CockpitLocator? scrollableLocator,
  }) {
    var score = 0;
    if (scrollableLocator != null) {
      score += _scrollableLocatorMatchScore(candidate, scrollableLocator);
    }

    if (targetLocator != null) {
      score += _scrollableTargetContextScore(candidate, targetLocator);
      final targetPath = targetLocator.path;
      if (targetPath != null) {
        if (_pathContainsScrollable(candidate.path, targetPath)) {
          score += 80;
        } else {
          score += _pathMatchPriorityScore(candidate.path, targetPath);
        }
      }
      final targetAncestor = targetLocator.ancestor;
      if (targetAncestor != null &&
          (_scrollableMatchesLocator(candidate, targetAncestor) ||
              _matchesAncestorChain(
                candidate.locatorAncestors,
                targetAncestor,
              ))) {
        score += 60;
      }
    }

    if (candidate.keyValue != null && candidate.keyValue!.isNotEmpty) {
      score += 10;
    }
    return score;
  }

  int _scrollableTargetContextScore(
    _CockpitScrollableCandidate candidate,
    CockpitLocator targetLocator,
  ) {
    const maxVisitedElements = 1200;
    final flattened = _flatten(targetLocator).toList(growable: false);
    // The per-element score only derives from context-bearing signal fields,
    // so a locator without any of them (e.g. path/ancestor-only) cannot
    // score and the subtree walk is skipped entirely.
    if (!flattened.any(_locatorHasTargetContextSignals)) {
      return 0;
    }
    var visitedElements = 0;
    var bestScore = 0;

    void visit(Element element) {
      if (!element.mounted || visitedElements >= maxVisitedElements) {
        return;
      }
      visitedElements += 1;
      for (final locator in flattened) {
        bestScore = math.max(
          bestScore,
          _elementTargetContextScore(element, locator),
        );
      }
      if (bestScore < 160) {
        element.visitChildElements(visit);
      }
    }

    visit(candidate.element);
    return bestScore;
  }

  bool _locatorHasTargetContextSignals(CockpitLocator locator) {
    return locator.cockpitId != null ||
        locator.semanticId != null ||
        locator.key != null ||
        locator.text != null ||
        locator.tooltip != null ||
        locator.type != null;
  }

  int _elementTargetContextScore(Element element, CockpitLocator locator) {
    var score = 0;
    // Each signal derivation is gated on the locator fields that can consume
    // it; the semantic and tooltip derivations walk the ancestor chain, so a
    // type-only locator must not pay for them per visited element.
    final keyValue = locator.cockpitId == null && locator.key == null
        ? null
        : _stableKeyValue(element.widget.key);
    final semanticSignal =
        locator.cockpitId == null &&
            locator.semanticId == null &&
            locator.text == null
        ? null
        : _elementSemanticSignal(element);
    final textSignal = locator.cockpitId == null && locator.text == null
        ? null
        : _elementTextSignal(element);
    final tooltipSignal = locator.tooltip == null
        ? null
        : _elementTooltipSignal(element);

    if (locator.cockpitId case final expected?) {
      if (keyValue == expected ||
          _normalizedContains(semanticSignal, expected) ||
          _normalizedContains(textSignal, expected)) {
        score = math.max(score, 160);
      }
    }
    if (locator.semanticId case final expected?) {
      if (_normalizedContains(semanticSignal, expected)) {
        score = math.max(score, 160);
      }
    }
    if (locator.key case final expected?) {
      if (keyValue == expected) {
        score = math.max(score, 160);
      }
    }
    if (locator.text case final expected?) {
      score = math.max(score, _targetTextContextScore(textSignal, expected));
      score = math.max(
        score,
        _targetTextContextScore(semanticSignal, expected),
      );
    }
    if (locator.tooltip case final expected?) {
      score = math.max(score, _targetTextContextScore(tooltipSignal, expected));
    }
    if (locator.type case final expected?) {
      if (_matchesTypeSignal(element.widget.runtimeType.toString(), expected)) {
        score = math.max(score, 32);
      }
    }
    return score;
  }

  int _targetTextContextScore(String? candidate, String expected) {
    final normalizedCandidate = _normalizeText(candidate)?.toLowerCase();
    final normalizedExpected = _normalizeText(expected)?.toLowerCase();
    if (normalizedCandidate == null || normalizedExpected == null) {
      return 0;
    }
    if (normalizedCandidate == normalizedExpected) {
      return 144;
    }
    if (normalizedCandidate.contains(normalizedExpected) ||
        normalizedExpected.contains(normalizedCandidate)) {
      return 96;
    }
    return 0;
  }

  bool _normalizedContains(String? candidate, String expected) {
    final normalizedCandidate = _normalizeText(candidate)?.toLowerCase();
    final normalizedExpected = _normalizeText(expected)?.toLowerCase();
    return normalizedCandidate != null &&
        normalizedExpected != null &&
        normalizedCandidate.contains(normalizedExpected);
  }

  int _scrollableLocatorMatchScore(
    _CockpitScrollableCandidate candidate,
    CockpitLocator locator,
  ) {
    if (!locator.hasSignals) {
      return 0;
    }

    var score = 0;
    var matchedSignals = 0;
    final pathOnly =
        locator.signalMap.length == 1 &&
        locator.path != null &&
        locator.ancestor == null;

    for (final signal in locator.signals) {
      switch (signal.kind) {
        case CockpitLocatorKind.key:
          if (candidate.keyValue != signal.value) {
            return 0;
          }
          score += 80;
          matchedSignals += 1;
        case CockpitLocatorKind.type:
          if (!_matchesTypeSignal(candidate.typeName, signal.value)) {
            return 0;
          }
          score += 64;
          matchedSignals += 1;
        case CockpitLocatorKind.path:
          final pathScore = _pathMatchPriorityScore(
            candidate.path,
            signal.value,
          );
          if (pathScore <= 0 && pathOnly) {
            return 0;
          }
          if (pathScore > 0) {
            score += pathScore;
            matchedSignals += 1;
          }
        case CockpitLocatorKind.route:
          if (widget.routeName != signal.value) {
            return 0;
          }
          score += 32;
          matchedSignals += 1;
        case CockpitLocatorKind.text:
          if (!_matchesTextSignal(
            candidate.textPreview,
            signal.value,
            locator.matchMode,
          )) {
            return 0;
          }
          score += 24;
          matchedSignals += 1;
        case CockpitLocatorKind.cockpitId:
          final matched =
              candidate.keyValue == signal.value ||
              _matchesTextSignal(
                candidate.textPreview,
                signal.value,
                CockpitTextMatchMode.exact,
              );
          if (!matched) {
            return 0;
          }
          score += 24;
          matchedSignals += 1;
        case CockpitLocatorKind.ref ||
            CockpitLocatorKind.semanticId ||
            CockpitLocatorKind.tooltip ||
            CockpitLocatorKind.registrationId ||
            CockpitLocatorKind.nativeId ||
            CockpitLocatorKind.testId ||
            CockpitLocatorKind.role ||
            CockpitLocatorKind.coordinate ||
            CockpitLocatorKind.visual:
          return 0;
      }
    }

    final ancestor = locator.ancestor;
    if (ancestor != null &&
        !_matchesAncestorChain(candidate.locatorAncestors, ancestor)) {
      return 0;
    }
    if (matchedSignals == 0) {
      return 0;
    }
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

  /// [_matchesAncestorChain] against a prepared locator so the per-element
  /// probe walk never allocates the ancestor locator's signal generator.
  bool _matchesPreparedAncestorChain(
    List<CockpitSnapshotAncestor> ancestors,
    _PreparedLocator locator,
  ) {
    for (var index = 0; index < ancestors.length; index += 1) {
      if (!_matchesAncestorSignals(
        ancestors[index],
        locator.signals,
        locator.matchMode,
      )) {
        continue;
      }
      final nested = locator.ancestor;
      if (nested == null) {
        return true;
      }
      if (_matchesPreparedAncestorChain(ancestors.sublist(index + 1), nested)) {
        return true;
      }
    }
    return false;
  }

  bool _matchesAncestor(
    CockpitSnapshotAncestor ancestor,
    CockpitLocator locator,
  ) => _matchesAncestorSignals(ancestor, locator.signals, locator.matchMode);

  bool _matchesAncestorSignals(
    CockpitSnapshotAncestor ancestor,
    Iterable<CockpitLocatorSignal> signals,
    CockpitTextMatchMode matchMode,
  ) {
    for (final signal in signals) {
      final matched = switch (signal.kind) {
        CockpitLocatorKind.cockpitId => ancestor.cockpitId == signal.value,
        CockpitLocatorKind.semanticId =>
          _matchesTextSignal(ancestor.semanticId, signal.value, matchMode) ||
              _matchesTextSignal(ancestor.cockpitId, signal.value, matchMode),
        CockpitLocatorKind.key =>
          ancestor.keyValue == signal.value ||
              ancestor.cockpitId == signal.value,
        CockpitLocatorKind.text =>
          _matchesTextSignal(ancestor.textPreview, signal.value, matchMode) ||
              _matchesTextSignal(ancestor.tooltip, signal.value, matchMode),
        CockpitLocatorKind.tooltip => _matchesTextSignal(
          ancestor.tooltip,
          signal.value,
          matchMode,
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

  bool _matchesTextSignal(
    String? candidate,
    String expected,
    CockpitTextMatchMode matchMode,
  ) => candidate != null && cockpitTextMatches(candidate, expected, matchMode);

  int _textMatchPriorityScore(
    String? candidate,
    String expected,
    CockpitTextMatchMode matchMode,
  ) => candidate == null
      ? 0
      : cockpitTextMatchScore(candidate, expected, matchMode);

  bool _matchesTypeSignal(String? candidate, String expected) {
    final normalizedCandidate = _normalizeTypeName(candidate);
    final normalizedExpected = _normalizeTypeName(expected);
    if (normalizedCandidate == null || normalizedExpected == null) {
      return false;
    }
    if (normalizedCandidate == normalizedExpected) {
      return true;
    }
    // Match Flutter's official text finder across the concrete widgets used
    // by Material/Cupertino labels. A `Text["..."]` selector must still work
    // when the mounted element is represented by RichText or SelectableText.
    const textTypes = <String>{'text', 'richtext', 'selectabletext'};
    return textTypes.contains(normalizedCandidate) &&
        textTypes.contains(normalizedExpected);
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

  bool _pathContainsScrollable(String? candidate, String targetPath) {
    final candidateSegments = _pathSegments(candidate);
    final targetSegments = _pathSegments(targetPath);
    if (candidateSegments.isEmpty ||
        targetSegments.length < candidateSegments.length) {
      return false;
    }
    for (
      var candidateIndex = 0;
      candidateIndex < candidateSegments.length;
      candidateIndex += 1
    ) {
      if (candidateSegments[candidateIndex] != targetSegments[candidateIndex]) {
        return false;
      }
    }
    return true;
  }

  // Normalization is pure, so repeated path strings - the same selector on
  // every probed element, or the shared windows of a deep tree - can reuse
  // earlier results instead of re-running the segment pipeline.
  static final Map<String, String?> _normalizedPathMemo = <String, String?>{};

  // The mounted tree repeats a handful of widget type names thousands of
  // times, so per-element type matching reuses earlier normalization results.
  static final Map<String, String?> _normalizedTypeNameMemo =
      <String, String?>{};

  String? _normalizePath(String? value) {
    if (value == null) {
      return null;
    }
    if (_normalizedPathMemo.length > 512) {
      _normalizedPathMemo.clear();
    }
    return _normalizedPathMemo.putIfAbsent(
      value,
      () => _normalizePathUncached(value),
    );
  }

  String? _normalizePathUncached(String value) {
    final segments = _pathSegments(value);
    if (segments.isEmpty) {
      return null;
    }
    return '/${segments.join('/')}';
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
        .map((segment) {
          final lower = segment.trim().toLowerCase();
          if (lower.isEmpty || _digitsOnlyPattern.hasMatch(lower)) {
            return null;
          }
          final alphanumericOnly = lower.replaceAll(
            _nonAlphanumericPattern,
            '',
          );
          if (alphanumericOnly.isEmpty ||
              _pathNoiseSegments.contains(alphanumericOnly)) {
            return null;
          }
          return alphanumericOnly;
        })
        .whereType<String>()
        .toList(growable: false);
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

  static const Set<String> _semanticScrollableTypeNames = <String>{
    'customscrollview',
    'gridview',
    'listview',
    'pageview',
    'reorderablelistview',
    'singlechildscrollview',
    'tabbarview',
  };

  static const Set<String> _pathNoiseTypeNames = <String>{
    'AbsorbPointer',
    'Actions',
    'AnimatedBuilder',
    'AnimatedContainer',
    'AnimatedDefaultTextStyle',
    'AnimatedPhysicalModel',
    'AnimatedTheme',
    'AutomaticKeepAlive',
    'Banner',
    'Builder',
    'Center',
    'CheckedModeBanner',
    'ClipRect',
    'ColoredBox',
    'ConstrainedBox',
    'Container',
    'CupertinoTheme',
    'CustomPaint',
    'DecoratedBox',
    'DecoratedBoxTransition',
    'DefaultTextEditingShortcuts',
    'DefaultTextStyle',
    'Expanded',
    'Flexible',
    'FocusTraversalGroup',
    'FractionalTranslation',
    'IconTheme',
    'IndexedSemantics',
    'KeepAlive',
    'KeyedSubtree',
    'ListenableBuilder',
    'Localizations',
    'Material',
    'MaterialApp',
    'MediaQuery',
    'NotificationListener<LayoutChangedNotification>',
    'Offstage',
    'Overlay',
    'Padding',
    'PageStorage',
    'PhysicalModel',
    'Positioned',
    'RawGestureDetector',
    'RawView',
    'RepaintBoundary',
    'RestorationScope',
    'RootRestorationScope',
    'RootWidget',
    'SafeArea',
    'ScaffoldMessenger',
    'ScrollNotificationObserver',
    'Scrollbar',
    'Scrollable',
    'Semantics',
    'SharedAppData',
    'ShortcutRegistrar',
    'Shortcuts',
    'SizedBox',
    'SlideTransition',
    'Stack',
    'TapRegionSurface',
    'Theme',
    'TickerMode',
    'ValuelistenableBuilder<String>',
    'View',
    'Viewport',
    'WidgetsApp',
  };

  static const List<String> _pathNoiseTypePrefixes = <String>[
    'NotificationListener<',
    'ValueListenableBuilder<',
  ];

  bool _isTestBinding(WidgetsBinding binding) {
    return binding.runtimeType.toString().contains('TestWidgetsFlutterBinding');
  }

  Future<void> _applyRevealAdjustment(
    Element targetElement, {
    required CockpitRevealAlignment alignment,
    required double padding,
    required double offset,
    required Duration duration,
  }) async {
    final scrollableState = Scrollable.maybeOf(targetElement);
    if (scrollableState == null) {
      return;
    }
    final targetRenderObject = targetElement.findRenderObject();
    final viewportRenderObject = _resolveViewportRenderObject(
      targetRenderObject,
    );
    if (targetRenderObject is! RenderBox ||
        !targetRenderObject.hasSize ||
        viewportRenderObject is! RenderBox ||
        !viewportRenderObject.hasSize) {
      return;
    }

    final axisDirection = scrollableState.position.axisDirection;
    final axis = switch (axisDirection) {
      AxisDirection.down || AxisDirection.up => Axis.vertical,
      AxisDirection.left || AxisDirection.right => Axis.horizontal,
    };
    final viewportExtent = axis == Axis.vertical
        ? viewportRenderObject.size.height
        : viewportRenderObject.size.width;
    final targetExtent = axis == Axis.vertical
        ? targetRenderObject.size.height
        : targetRenderObject.size.width;
    final availableExtent = viewportExtent - targetExtent;
    if (availableExtent <= 0) {
      return;
    }

    final origin = targetRenderObject.localToGlobal(
      Offset.zero,
      ancestor: viewportRenderObject,
    );
    if (!origin.dx.isFinite || !origin.dy.isFinite) {
      return;
    }
    final leadingEdge = axis == Axis.vertical ? origin.dy : origin.dx;
    final trailingEdge = leadingEdge + targetExtent;
    final clampedPadding = padding.clamp(0, availableExtent).toDouble();
    final alignedLeadingEdge = switch (alignment) {
      CockpitRevealAlignment.start => clampedPadding,
      CockpitRevealAlignment.center => availableExtent / 2,
      CockpitRevealAlignment.end =>
        viewportExtent - targetExtent - clampedPadding,
      CockpitRevealAlignment.nearest =>
        leadingEdge < clampedPadding
            ? clampedPadding
            : trailingEdge > viewportExtent - clampedPadding
            ? viewportExtent - targetExtent - clampedPadding
            : leadingEdge,
    };
    final desiredLeadingEdge = (alignedLeadingEdge + offset).clamp(
      0,
      availableExtent,
    );
    final viewportDelta = leadingEdge - desiredLeadingEdge;
    if (viewportDelta.abs() < 0.5) {
      return;
    }

    final scrollSign = switch (axisDirection) {
      AxisDirection.down || AxisDirection.right => 1.0,
      AxisDirection.up || AxisDirection.left => -1.0,
    };
    final nextPixels =
        (scrollableState.position.pixels + (viewportDelta * scrollSign)).clamp(
          scrollableState.position.minScrollExtent,
          scrollableState.position.maxScrollExtent,
        );
    if ((nextPixels - scrollableState.position.pixels).abs() < 0.5) {
      return;
    }

    if (duration == Duration.zero) {
      scrollableState.position.jumpTo(nextPixels);
      return;
    }

    await scrollableState.position.animateTo(
      nextPixels,
      duration: duration,
      curve: Curves.easeOutCubic,
    );
  }

  _CockpitRevealRequest? _resolveRevealRequest(
    Element targetElement, {
    required CockpitRevealAlignment alignment,
    required double padding,
  }) {
    final scrollableState = Scrollable.maybeOf(targetElement);
    if (scrollableState == null) {
      return null;
    }
    final targetRenderObject = targetElement.findRenderObject();
    final viewportRenderObject = _resolveViewportRenderObject(
      targetRenderObject,
    );
    if (targetRenderObject is! RenderBox ||
        !targetRenderObject.hasSize ||
        viewportRenderObject is! RenderBox ||
        !viewportRenderObject.hasSize) {
      return switch (alignment) {
        CockpitRevealAlignment.nearest => const _CockpitRevealRequest(
          alignment: 1,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        ),
        CockpitRevealAlignment.start => const _CockpitRevealRequest(
          alignment: 0,
          alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
        ),
        CockpitRevealAlignment.center => const _CockpitRevealRequest(
          alignment: 0.5,
          alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
        ),
        CockpitRevealAlignment.end => const _CockpitRevealRequest(
          alignment: 1,
          alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
        ),
      };
    }

    final axis = switch (scrollableState.position.axisDirection) {
      AxisDirection.down || AxisDirection.up => Axis.vertical,
      AxisDirection.left || AxisDirection.right => Axis.horizontal,
    };
    final viewportExtent = axis == Axis.vertical
        ? viewportRenderObject.size.height
        : viewportRenderObject.size.width;
    final targetExtent = axis == Axis.vertical
        ? targetRenderObject.size.height
        : targetRenderObject.size.width;
    final availableExtent = viewportExtent - targetExtent;
    if (availableExtent <= 0) {
      return const _CockpitRevealRequest(
        alignment: 0,
        alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
      );
    }

    final clampedPadding = padding.clamp(0, availableExtent).toDouble();
    final targetOrigin = targetRenderObject.localToGlobal(
      Offset.zero,
      ancestor: viewportRenderObject,
    );
    final leadingEdge = axis == Axis.vertical
        ? targetOrigin.dy
        : targetOrigin.dx;
    final trailingEdge = leadingEdge + targetExtent;
    final paddedLeadingEdge = clampedPadding;
    final paddedTrailingEdge = viewportExtent - clampedPadding;

    return switch (alignment) {
      CockpitRevealAlignment.start => _CockpitRevealRequest(
        alignment: clampedPadding / availableExtent,
        alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
      ),
      CockpitRevealAlignment.center => const _CockpitRevealRequest(
        alignment: 0.5,
        alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
      ),
      CockpitRevealAlignment.end => _CockpitRevealRequest(
        alignment: 1 - (clampedPadding / availableExtent),
        alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
      ),
      CockpitRevealAlignment.nearest =>
        (leadingEdge >= paddedLeadingEdge &&
                trailingEdge <= paddedTrailingEdge &&
                _elementWinsHitTest(targetElement))
            ? null
            : leadingEdge >= paddedLeadingEdge &&
                  trailingEdge <= paddedTrailingEdge
            ? const _CockpitRevealRequest(
                alignment: 0.5,
                alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
              )
            : trailingEdge > paddedTrailingEdge
            ? _CockpitRevealRequest(
                alignment: 1 - (clampedPadding / availableExtent),
                alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
              )
            : _CockpitRevealRequest(
                alignment: clampedPadding / availableExtent,
                alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
              ),
    };
  }

  bool _elementWinsHitTest(Element element) {
    final result = _mountedElementHitTest(element);
    return result == null || result;
  }

  bool? _mountedElementHitTest(Element element) {
    final result = CockpitTargetHitTestInspector.inspect(
      CockpitTarget(
        registrationId: 'probe:${identityHashCode(element)}',
        routeName: widget.routeName,
        diagnosticNodeProvider: () => element,
      ),
    );
    if (result == null) {
      return null;
    }
    return result.withinTargetBounds && result.hit;
  }

  RenderObject? _resolveViewportRenderObject(RenderObject? targetRenderObject) {
    return RenderAbstractViewport.maybeOf(targetRenderObject);
  }

  @override
  Widget build(BuildContext context) {
    _registry.routeName = widget.routeName;

    return _CockpitSurfaceScope(
      state: this,
      routeName: widget.routeName,
      child: RepaintBoundary(key: _boundaryKey, child: widget.child),
    );
  }
}

final class _CockpitMountedLocatorProbe {
  const _CockpitMountedLocatorProbe({
    this.element,
    this.ambiguous = false,
    this.matchCount = 0,
  });

  final Element? element;
  final bool ambiguous;
  final int matchCount;
}

final class _CockpitRevealRequest {
  const _CockpitRevealRequest({
    required this.alignment,
    required this.alignmentPolicy,
  });

  final double alignment;
  final ScrollPositionAlignmentPolicy alignmentPolicy;
}

/// A link in the locator-path prefix threaded through scrollable discovery.
///
/// Each node holds the element's own already-filtered path segment (or null
/// when the element contributes none), so extending the prefix while walking
/// the tree is constant-time and full path strings are materialized only for
/// scrollable candidates.
final class _PathNode {
  _PathNode(this.element, this.segment, this.parent);

  static const int anchorNone = 0;
  static const int anchorScaffold = 1;
  static const int anchorScreen = 2;

  final Element element;
  final String? segment;
  final _PathNode? parent;

  // Lazily derived by CockpitSurfaceState._trimmedSegmentsForNode; nodes
  // without a segment share their parent's cached list untouched.
  List<String>? trimmedSegments;
  int trimAnchor = anchorNone;
}

/// A locator flattened once for the element-probe walk.
///
/// `CockpitLocator.signals` is a sync* generator that re-runs normalization
/// and deduplication on every iteration; a probe that scores every mounted
/// element would allocate and enumerate that iterator per element. This
/// record materializes the signals, match mode, per-field presence, and the
/// recursively prepared ancestor chain once per probe instead. Score values
/// are identical to scoring the original locator directly.
final class _PreparedLocator {
  _PreparedLocator(this.source)
    : hasSignals = source.hasSignals,
      signals = source.signals.toList(growable: false),
      matchMode = source.matchMode,
      pathSignal = source.path,
      keySignal = source.key,
      textSignal = source.text,
      tooltipSignal = source.tooltip,
      semanticIdSignal = source.semanticId,
      ancestor = source.ancestor == null
          ? null
          : _PreparedLocator(source.ancestor!);

  final CockpitLocator source;

  /// Equivalent to `source.signalMap.length`: the generator deduplicates by
  /// kind, so the flattened signal list has exactly one entry per signal.
  late final int signalCount = signals.length;
  final bool hasSignals;
  final List<CockpitLocatorSignal> signals;
  final CockpitTextMatchMode matchMode;
  final String? pathSignal;
  final String? keySignal;
  final String? textSignal;
  final String? tooltipSignal;
  final String? semanticIdSignal;
  final _PreparedLocator? ancestor;
}

final class _CockpitScrollableCandidate {
  _CockpitScrollableCandidate({
    required this.state,
    required this.depth,
    required this.keyValue,
    required this.typeName,
    required this.path,
    required this.locatorAncestors,
    required this.element,
    required this.semanticsElement,
  });

  final ScrollableState state;
  final int depth;
  final String? keyValue;
  final String typeName;
  final String path;
  final List<CockpitSnapshotAncestor> locatorAncestors;
  final Element element;
  final Element semanticsElement;
  bool _hasTextPreview = false;
  String? _textPreview;

  String? get textPreview {
    if (!_hasTextPreview) {
      _hasTextPreview = true;
      final elementInfo = cockpitResolveSemanticsTargetInfo(element);
      final elementPreview = elementInfo?.label ?? elementInfo?.hint;
      if (elementPreview != null) {
        _textPreview = elementPreview;
      } else {
        final semanticsInfo = identical(semanticsElement, element)
            ? elementInfo
            : cockpitResolveSemanticsTargetInfo(semanticsElement);
        _textPreview = semanticsInfo?.label ?? semanticsInfo?.hint;
      }
    }
    return _textPreview;
  }

  VoidCallback? semanticScrollActionHandler(SemanticsAction action) {
    return cockpitResolveSemanticsTargetInfo(
          semanticsElement,
        )?.actionHandler(action) ??
        cockpitResolveSemanticsTargetInfo(element)?.actionHandler(action);
  }
}

final class _CockpitScrollableSelection {
  const _CockpitScrollableSelection({
    required this.candidate,
    required this.index,
    required this.count,
  });

  final _CockpitScrollableCandidate candidate;
  final int index;
  final int count;
}

final class _CockpitSurfaceScope extends InheritedWidget {
  const _CockpitSurfaceScope({
    required this.state,
    required this.routeName,
    required super.child,
  });

  final CockpitSurfaceState state;
  final String routeName;

  @override
  bool updateShouldNotify(_CockpitSurfaceScope oldWidget) {
    return oldWidget.state != state || oldWidget.routeName != routeName;
  }
}

final class CockpitTargetNode extends StatefulWidget {
  const CockpitTargetNode({
    required this.registrationId,
    required this.child,
    super.key,
    this.cockpitId,
    this.semanticId,
    this.keyValue,
    this.text,
    this.tooltip,
    this.typeName,
    this.supportedCommands = const <CockpitCommandType>{},
    this.onTap,
    this.onEnterText,
  });

  final String registrationId;
  final String? cockpitId;
  final String? semanticId;
  final String? keyValue;
  final String? text;
  final String? tooltip;
  final String? typeName;
  final Set<CockpitCommandType> supportedCommands;
  final CockpitTapHandler? onTap;
  final CockpitEnterTextHandler? onEnterText;
  final Widget child;

  @override
  State<CockpitTargetNode> createState() => _CockpitTargetNodeState();
}

final class _CockpitTargetNodeState extends State<CockpitTargetNode> {
  CockpitTargetRegistry? _registry;
  String? _registeredId;
  String? _modalRouteName;
  final GlobalKey _diagnosticKey = GlobalKey(debugLabel: 'CockpitTargetNode');

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _modalRouteName = ModalRoute.of(context)?.settings.name?.trim();
    _registerTarget();
  }

  @override
  void didUpdateWidget(covariant CockpitTargetNode oldWidget) {
    super.didUpdateWidget(oldWidget);
    _registerTarget();
  }

  @override
  void dispose() {
    _unregisterCurrent();
    _registry = null;
    super.dispose();
  }

  void _unregisterCurrent() {
    final registeredId = _registeredId;
    if (registeredId != null) {
      _registry?.unregister(registeredId);
      _registeredId = null;
    }
  }

  void _registerTarget() {
    final surface = CockpitSurface.maybeOf(context);
    final registry = surface?.registry;
    if (registry == null) {
      _unregisterCurrent();
      _registry = null;
      return;
    }

    if (!identical(_registry, registry) ||
        (_registeredId != null && _registeredId != widget.registrationId)) {
      _unregisterCurrent();
      _registry = registry;
    }

    final routeName = _modalRouteName;
    final registeredRouteName =
        routeName == null ||
            routeName.isEmpty ||
            (routeName == '/' && registry.routeName != '/')
        ? registry.routeName ?? ''
        : routeName;

    registry.register(
      CockpitTarget(
        registrationId: widget.registrationId,
        cockpitId: widget.cockpitId,
        semanticId: widget.semanticId,
        keyValue: widget.keyValue,
        text: widget.text,
        tooltip: widget.tooltip,
        typeName: widget.typeName,
        routeName: registeredRouteName,
        supportedCommands: widget.supportedCommands,
        onTap: widget.onTap,
        onEnterText: widget.onEnterText,
        diagnosticNodeProvider: () => _diagnosticKey.currentContext,
      ),
    );
    _registeredId = widget.registrationId;
  }

  @override
  Widget build(BuildContext context) {
    return KeyedSubtree(key: _diagnosticKey, child: widget.child);
  }
}
